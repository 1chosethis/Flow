import AppKit
import SwiftUI
import Combine

// One lifecycle wake, two independent effects. Clicking the status item may
// suppress the cosmetic reopening, but must not suppress network resume.
final class WakeWork {
    private var panel:DispatchWorkItem?
    private var resume:DispatchWorkItem?
    func cancelPanel() { panel?.cancel(); panel = nil }
    func cancelAll() {
        cancelPanel()
        resume?.cancel()
        resume = nil
    }
    func schedule(on queue:DispatchQueue = .main,after delay:TimeInterval = 0.85,
                  resume resumeBlock:@escaping () -> Void,show panelBlock:@escaping () -> Void) {
        cancelAll()
        let wake = DispatchWorkItem(block:resumeBlock), reopen = DispatchWorkItem(block:panelBlock)
        resume = wake; panel = reopen
        queue.asyncAfter(deadline:.now()+delay,execute:wake)
        queue.asyncAfter(deadline:.now()+delay,execute:reopen)
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    let model = Model()
    var item: NSStatusItem!
    var window: FlowWindow!
    var closing = false
    var wantsPanel = false
    var lastPress = -Double.infinity
    var phase:CGFloat = 0
    var motionTime:TimeInterval = 0
    var lastFrame:CFTimeInterval = 0
    var frameLink:AnyObject?
    var stopLink:(()->Void)?
    var motionID = 0
    var timer: Timer?
    var intervalSubscription:AnyCancellable?
    var shieldSubscription:AnyCancellable?
    let wakeWork = WakeWork()
    let preview = CommandLine.arguments.contains("--preview")
    func applicationDidFinishLaunching(_ notification: Notification) {
        model.shield.relayContextChanged = {
            Task { @MainActor in RelayDesk.shared.invalidate() }
        }
        makeWindow()
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(woke),name:NSWorkspace.didWakeNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(woke),name:NSWorkspace.screensDidWakeNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(sleeping),name:NSWorkspace.screensDidSleepNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(sleeping),name:NSWorkspace.willSleepNotification,object:nil)
        if preview {
            window.appearance = NSAppearance(named:CommandLine.arguments.contains("--light") ? .aqua : .darkAqua)
            if CommandLine.arguments.contains("--english") { FlowLanguage.effective = .en }
            model.values = readings()
            if CommandLine.arguments.contains("--missing") {
                model.values = Dictionary(uniqueKeysWithValues:Service.allCases.map{ ($0,withAvailability($0,Reading(.down,"",""),installed:false)) })
            }
            model.date = Date()
            if CommandLine.arguments.contains("--chat-preview") {
                model.chatting = true
                model.chat.ask(model,text:L("Почему Запрет на паузе?", "Why is ZapretMac paused?"))
                snapshot(0)
            } else { snapshot(0) }
            return
        }
        item = NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName:"point.3.connected.trianglepath.dotted",accessibilityDescription:"Flow") ?? NSImage(systemSymbolName:"network",accessibilityDescription:"Flow")
            button.toolTip = L("Flow • Подключения", "Flow • Connections")
            button.target = self
            button.action = #selector(toggle)
            button.sendAction(on:.leftMouseDown)
        }
        intervalSubscription = model.$interval.removeDuplicates().sink { [weak self] interval in
            guard let self else { return }
            self.timer?.invalidate()
            self.timer = nil
            guard interval > 0 else { return }
            self.timer = Timer.scheduledTimer(withTimeInterval:TimeInterval(interval),repeats:true) { [weak self] _ in
                if let self, self.window.isVisible && !self.window.isMiniaturized { self.model.refresh() }
            }
        }
        installMenu()
        shieldSubscription = model.shield.$result.combineLatest(model.shield.$online,model.shield.$pending,model.shield.$verifying)
            .combineLatest(model.shield.$relay,model.shield.$relayError).sink { [weak self] diagnostics,relay,relayError in
            guard let button = self?.item?.button else { return }
            let (report,online,pending,verifying) = diagnostics
            let offline = online == false
            let dnsIssue = relayError != nil || [.scopeMismatch,.bypassed,.outage,.unconfirmed,.unremoved].contains(relay)
            let issue = dnsIssue || (report.map { !$0.healthy } ?? false) || (!verifying && !pending.isEmpty)
            let symbol = offline ? "wifi.slash" : issue ? "exclamationmark.shield" : "point.3.connected.trianglepath.dotted"
            button.image = NSImage(systemSymbolName:symbol,accessibilityDescription:"Flow")
            button.toolTip = "Flow · " + (offline ? L("Нет сети","Offline") : dnsIssue ? L("Проверь DNS в Flow Shield","Review DNS in Flow Shield") : report?.headline ?? (issue ? L("Доступ не подтверждён","Access unconfirmed") : L("Подключения","Connections")))
        }
        model.shield.start()
        Task { @MainActor in model.pollFlow() }
        NotificationCenter.default.addObserver(self,selector:#selector(localeChanged),name:NSLocale.currentLocaleDidChangeNotification,object:nil)
        if let ticket = UpdateHealthTicket.fromLaunch(CommandLine.arguments,bundle:Bundle.main.bundleURL,version:Preferences.version) {
            // Acknowledge only after the window/status item were created and
            // the new main run loop survived normal startup.
            DispatchQueue.main.asyncAfter(deadline:.now()+1.5) { [weak self] in
                guard let self, self.window != nil, self.item?.button != nil else { return }
                _ = ticket.acknowledge(pid:getpid())
                if self.model.showOnLaunch { self.firstShow() }
            }
        } else if model.showOnLaunch {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.18) { self.firstShow() }
        }
    }
    @objc func localeChanged() { if model.language == .system { model.applyLanguage() } }
    func installMenu() {
        item?.button?.toolTip = L("Flow • Подключения","Flow • Connections")
        let menu = NSMenu(), root = NSMenuItem()
        menu.addItem(root)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle:L("Настройки Flow…", "Flow Settings…"),action:#selector(settingsShortcut),keyEquivalent:",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle:L("Закрыть", "Close"),action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        appMenu.addItem(withTitle:L("Выйти из Flow", "Quit Flow"),action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        root.submenu = appMenu
        let edit = NSMenuItem()
        menu.addItem(edit)
        let sub = NSMenu(title:L("Правка", "Edit"))
        for (name,sel,key) in [(L("Вырезать", "Cut"),"cut:","x"),(L("Скопировать", "Copy"),"copy:","c"),(L("Вставить", "Paste"),"paste:","v"),(L("Выделить всё", "Select All"),"selectAll:","a")] {
            sub.addItem(withTitle:name,action:NSSelectorFromString(sel),keyEquivalent:key)
        }
        edit.submenu = sub
        NSApp.mainMenu = menu
    }
    @objc func settingsShortcut() {
        guard window.attachedSheet == nil else { return }
        model.showPreferences()
    }
    @objc func sleeping() {
        model.shield.relayContextChanged?()
        model.shield.suspend()
        model.chat.clear()
        model.chatting = false
        wakeWork.cancelAll()
        model.clearChecks()
        motionID += 1
        stopLink?()
        stopLink = nil
        frameLink = nil
        window.ignoresMouseEvents = false
        if window.attachedSheet == nil && !model.busy {
            wantsPanel = false
            closing = false
            item?.button?.highlight(false)
            window.orderOut(nil)
        } else {
            closing = false
            finishMotion()
        }
    }
    @objc func woke() {
        model.clearChecks()
        stage.renewGlass()
        wakeWork.schedule(resume:{ [weak self] in self?.model.shield.resume() },show:{ [weak self] in
            guard let self else { return }
            self.reposition()
            self.stage.renewGlass()
            guard self.model.wake else { return }
            if !self.model.busy && self.window.attachedSheet == nil && !self.model.editing { self.model.page = nil; self.model.showingShield = false; self.model.preferences = false }
            self.show()
        })
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {
        // A menu-bar click already owns this interaction. Do not let AppKit replay it.
        if !wantsPanel && !closing && !pointerOnItem && CACurrentMediaTime()-lastPress > 0.5 { show() }
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool { false }
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        guard preview || model.canQuit else {
            model.note = L("Дождись завершения операции перед выходом из Flow.","Wait for the current operation to finish before quitting Flow.")
            return .terminateCancel
        }
        return .terminateNow
    }

    func snapshot(_ index:Int) {
        if CommandLine.arguments.contains("--chat-preview") {
            if index == 1 {
                precondition(model.chat.turns.last?.answer?.target == .zap)
                model.chat.ask(model,text:L("Проверь Telegram", "Check Telegram"))
            } else if index == 2 {
                precondition(model.chat.turns.last?.answer?.target == .tg)
                sleeping()
                precondition(!model.chatting && model.chat.turns.isEmpty)
                print("Chat and sleep simulation passed")
                NSApp.terminate(nil)
                return
            }
        }
        var pages: [Service?] = [nil,.vpn,.tg,.zap,nil,nil,nil,nil]
        if CommandLine.arguments.contains("--shield-preview") { pages += [nil,nil,nil,nil] }
        guard index < pages.count else {
            guard CommandLine.arguments.contains("--test-wake"), model.wake else { NSApp.terminate(nil); return }
            window.orderOut(nil)
            precondition(!window.isVisible && model.preferences)
            NSWorkspace.shared.notificationCenter.post(name:NSWorkspace.didWakeNotification,object:NSWorkspace.shared)
            DispatchQueue.main.asyncAfter(deadline:.now()+2.2) {
                precondition(self.window.isVisible && self.model.page == nil && !self.model.preferences)
                print("Wake simulation passed")
                NSApp.terminate(nil)
            }
            return
        }
        model.page = model.chatting ? nil : pages[index]
        model.preferences = index >= 4
        model.settingsTab = max(0,index-4)
        if CommandLine.arguments.contains("--shield-preview") {
            if index > 11 { NSApp.terminate(nil); return }
            model.preferences = false
            model.page = nil
            model.shield.online = true
            model.showingShield = index > 0
            model.shield.section = [0,0,0,1,0,2,3,4,5,5,5,6][index]
            model.shield.focusedSite = nil
            if index == 11 { model.shield.routeHost = "github.com" }
            if index == 2 || (8...10).contains(index) {
                let rows = WebProbe.shieldTargets.map { target in
                    var ok = ShieldProbe(0,target.status,.tunnel)
                    ok.endpointID = 123
                    return ShieldCheck(target:target,system:target.label == "GitHub" ? ShieldProbe(6,0) : ok,
                                       secure:ok,resolver:.quad9)
                }
                model.shield.result = ShieldResult(checks:rows)
                precondition(model.shield.result?.finding == .dns)
                model.shield.remember(model.shield.result!)
                if index >= 8 {
                    model.shield.auditTab = index-8
                    model.shield.result?.tunnel = TunnelAudit(samples:[ShieldProbe(0,200),ShieldProbe(0,200)])
                }
            } else if index == 4 {
                let ok = ShieldProbe(0,200,.tunnel,times:Milestones(0.01,0.053,0.087,0.104,0.11))
                let tls = ShieldProbe(35,0,.tunnel,connected:true,times:Milestones(0.012,0.028,0,0,0.042))
                model.shield.result = ShieldResult(checks:[ShieldCheck(target:.github,system:tls,secure:ok,resolver:.cloudflare)])
                model.shield.focusedSite = "GitHub"
            } else if index == 5 {
                model.shield.reset()
                model.shield.restored = [.github]
            }
        }
        if CommandLine.arguments.contains("--update-preview") {
            if index == 0 {
                precondition(model.flowUpdate == nil)
                let parts = Preferences.version.split(separator:".").compactMap { Int($0) }
                let nextVersion = "\(parts[0]).\(parts[1]).\(parts[2]+1)"
                let release = Release(version:nextVersion,url:Product.flow.homepage,digest:"",size:0)
                model.versions[.flow] = VersionReport(path:Product.flow.installed,current:Preferences.version,release:release)
                precondition(model.flowUpdate != nil)
            } else if index == 1 {
                model.showPreferences(tab:3)
                precondition(model.settingsTab == 3 && model.preferences)
            } else {
                NSApp.terminate(nil)
                return
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+(self.model.chatting ? 1.7 : 0.45)) {
            let view = self.window.contentView!
            view.layoutSubtreeIfNeeded()
            if let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) {
                view.cacheDisplay(in:view.bounds,to:rep)
                let url = URL(fileURLWithPath:CommandLine.arguments.last!).appendingPathComponent("panel\(index).png")
                try? rep.representation(using:.png,properties:[:])?.write(to:url)
            }
            self.snapshot(index+1)
        }
    }
}

// These regressions use only local fixtures; no service, real application,
// credentials, network or UserDefaults changes are needed.
func testArchitecture() throws {
    var order = ObservationOrder()
    precondition(order.accept(.tg,2))
    precondition(!order.accept(.tg,1))
    precondition(order.accept(.vpn,1))
    precondition(order.accept(.tg,3) && !order.accept(.tg,2))
    var lease = OperationLease()
    precondition(lease.begin(allowed:false) == nil)
    let owned = lease.begin()!
    precondition(lease.begin() == nil && !lease.end(UUID()) && lease.owner == owned)
    precondition(lease.end(owned) && lease.owner == nil)

    let queue = DispatchQueue(label:"flow.wake.fixture")
    let woke = DispatchSemaphore(value:0), opened = DispatchSemaphore(value:0)
    let wake = WakeWork()
    wake.schedule(on:queue,after:0.06,resume:{ woke.signal() },show:{ opened.signal() })
    wake.cancelPanel()
    precondition(woke.wait(timeout:.now()+1) == .success)
    precondition(opened.wait(timeout:.now()+0.15) == .timedOut)
    wake.schedule(on:queue,after:0.06,resume:{ woke.signal() },show:{ opened.signal() })
    wake.cancelAll()
    precondition(woke.wait(timeout:.now()+0.15) == .timedOut)
    precondition(opened.wait(timeout:.now()+0.15) == .timedOut)

    let reply = command("/usr/bin/printf",["%s","fixture"],timeout:1,outputLimit:128)
    precondition(reply.0 == 0 && reply.1 == "fixture")
    let start = ProcessInfo.processInfo.systemUptime
    precondition(command("/bin/sleep",["2"],timeout:0.08).0 == -1)
    precondition(ProcessInfo.processInfo.systemUptime-start < 1.5)
    precondition(command("/usr/bin/printf",["%s",String(repeating:"x",count:1024)],timeout:1,outputLimit:16).0 == -1)
    let cancel = ProbeCancellation()
    queue.asyncAfter(deadline:.now()+0.05) { cancel.cancel() }
    let cancelled = cancel.run { command("/bin/sleep",["2"],timeout:5) }
    precondition(cancelled.0 == -1 && cancel.cancelled)
    precondition(command("/usr/bin/printf",["%s","still usable"],timeout:1).1 == "still usable")

    let temporary = fm.temporaryDirectory.appendingPathComponent("flow-lifecycle-test-"+UUID().uuidString)
    try fm.createDirectory(at:temporary,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    defer { try? fm.removeItem(at:temporary) }
    let root = temporary.resolvingSymlinksInPath()
    func fixture() throws -> Placement {
        let parent = root.appendingPathComponent(UUID().uuidString)
        let dest = parent.appendingPathComponent("Flow.app"), staging = parent.appendingPathComponent(".flow-update-"+UUID().uuidString)
        let candidate = staging.appendingPathComponent("Flow.app")
        try fm.createDirectory(at:dest,withIntermediateDirectories:true)
        try fm.createDirectory(at:staging,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        try fm.createDirectory(at:candidate,withIntermediateDirectories:false)
        try Data("old".utf8).write(to:dest.appendingPathComponent("version"))
        try Data("new".utf8).write(to:candidate.appendingPathComponent("version"))
        return Placement(destination:dest,candidate:candidate,replaced:true,original:DirectoryIdentity.of(dest)!,
                         prepared:DirectoryIdentity.of(candidate)!,staging:DirectoryIdentity.of(staging)!)
    }
    let normal = try fixture()
    try normal.exchange()
    precondition(normal.installedUnchanged && readLineAt(normal.destination.appendingPathComponent("version")) == "new")
    let ticket = UpdateHealthTicket(directory:normal.directory,nonce:UUID(),version:"9.0.0")
    let launched = UpdateHealthTicket.fromLaunch(ticket.arguments,bundle:normal.destination,version:ticket.version)
    precondition(launched?.nonce == ticket.nonce && !ticket.matches(pid:123))
    precondition(UpdateHealthTicket.fromLaunch([UpdateHealthTicket.option,"../outside",ticket.nonce.uuidString,"9.0.0"],bundle:normal.destination,version:ticket.version) == nil)
    precondition(ticket.acknowledge(pid:123))
    precondition(ticket.matches(pid:123) && !ticket.matches(pid:124) && !ticket.acknowledge(pid:123))
    ticket.removeAcknowledgement(pid:123)
    try normal.rollback()
    normal.discardPrepared()
    precondition(readLineAt(normal.destination.appendingPathComponent("version")) == "old")
    precondition(!fm.fileExists(atPath:normal.directory.path))

    let stale = try fixture()
    try stale.exchange()
    let moved = stale.destination.deletingLastPathComponent().appendingPathComponent("moved-new")
    try fm.moveItem(at:stale.destination,to:moved)
    try fm.createDirectory(at:stale.destination,withIntermediateDirectories:false)
    try Data("unrelated".utf8).write(to:stale.destination.appendingPathComponent("version"))
    do { try stale.rollback(); fatalError("Stale update rolled back an unrelated bundle") } catch {}
    stale.discardPrepared()
    precondition(readLineAt(stale.destination.appendingPathComponent("version")) == "unrelated")
    precondition(readLineAt(stale.candidate.appendingPathComponent("version")) == "old")
}

func test() throws {
    precondition(FlowLanguage.resolve(.system,preferred:["ru-RU"]) == .ru)
    precondition(FlowLanguage.resolve(.system,preferred:["fr-FR"]) == .en)
    precondition(FlowLanguage.resolve(.ru,preferred:["en"]) == .ru)
    precondition(FlowLanguage.resolve(.en,preferred:["ru"]) == .en)
    precondition(Preferences.interval(nil) == 5 && Preferences.interval(-1) == 5 && Preferences.interval(0) == 0)
    precondition(readings([]).isEmpty)
    for s in Service.allCases {
        let missing = withAvailability(s,Reading(.down,"",""),installed:false)
        precondition(missing.observation == .notInstalled && !helpFor(s,missing).steps.isEmpty)
        let available = Reading(.up,"OK","OK")
        precondition(withAvailability(s,available,installed:false) == available)
    }
    precondition(!Service.tg.matches(URL(fileURLWithPath:"/System/Applications/Calculator.app")))
    let first = placePanel(button:NSRect(x:30,y:860,width:24,height:24),screen:NSRect(x:0,y:30,width:1440,height:830),size:panelSize)
    precondition(first.x == 8 && first.y == 854 - panelSize.height)
    for motion in LensMotion.allCases {
        let path = (0...240).map { motion.progress(at:motion.duration*Double($0)/240) }
        precondition(path.first == (motion == .opening ? 0:1) && path.last == (motion == .opening ? 1:0))
        precondition(zip(path,path.dropFirst()).allSatisfy { motion == .opening ? $0 < $1 : $0 > $1 })
        let other = motion == .opening ? LensMotion.closing : .opening
        for p in path {
            precondition(abs(other.progress(at:other.time(for:p))-p) < 0.00001)
        }
    }
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:dir,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:dir) }
    let f = dir.appendingPathComponent("settings.json")
    let sample = Data(#"{"port":1443,"host":"127.0.0.1","dc_ip":["4:149.154.167.220"],"pool_size":4,"cfproxy":true,"h2":true,"secret":"1234567890abcdef1234567890abcdef","preserved":"ok"}"#.utf8)
    try sample.write(to:f)
    let old = try ProxyDraft.load(sample)
    var next = old
    next.port = "2099"; next.domains = "example.com"; next.worker = true
    try next.save(previous:old,at:f)
    let changed = try ProxyDraft.load(Data(contentsOf:f))
    let link = try ProxyDraft.link(Data(contentsOf:f))
    precondition(link.scheme == "tg" && link.absoluteString.contains("port=2099") && link.absoluteString.contains("secret=dd1234"))
    precondition(changed == next && readLineAt(f).contains("preserved"))
    do { try old.save(previous:old,at:f); fatalError("stale write") } catch {}
    var bad = next; bad.port = "98765"
    do { try bad.save(previous:next,at:f); fatalError("bad port") } catch {}
    let table = parseStrategies("general\tgeneral\ninvalid\n../bad\tbad\n")
    precondition(table.count == 1)
    for name in ["selected-strategy","ipset-mode"] { try Data().write(to:dir.appendingPathComponent(name)) }
    let settings = ZapSettings(strategy:"general",mode:"any")
    try settings.save(directory:dir,available:table)
    precondition(readLineAt(dir.appendingPathComponent("ipset-mode")) == "any")
    precondition(zapReading("state = spawn scheduled\nlast exit code = 1\nstate = active",false).state == .error)
    let pause = "state = spawn scheduled\nlast exit code = 1\nstate = active"
    precondition(vpnRoute("  interface: utun6\n"))
    precondition(!vpnRoute("  interface: utun50\n"))
    precondition(!vpnRoute("  interface: en0\n"))
    precondition(zapReading(pause,false,vpnActive:true).state == .paused)
    precondition(zapReading(pause,false,vpnActive:false).state == .error)
    precondition(zapReading("",false,vpnActive:true).state == .down)
    precondition(zapReading("last exit code = 2",false,vpnActive:true).state == .error)
    precondition(zapReading("state = running",true,vpnActive:true).state == .up)
    precondition(zapReading("state = running",true).state == .up)
    precondition(zapReading("state = running",false).state != .up)
    precondition(vpnIDs("VPN (other) A0000000-0000-0000-0000-000000000000").isEmpty)
    for s in Service.allCases {
        for state in [Health.up,.down,.wait,.unknown,.paused,.error] {
            let h = helpFor(s,Reading(state,"Тест","Проверка","localhost"))
            precondition(!h.steps.isEmpty && !h.explanation.isEmpty)
        }
    }
    let paused = helpFor(.zap,zapReading(pause,false,vpnActive:true))
    precondition(paused.steps[0].contains(L("ничего делать не нужно","No action needed")))
    var tg = Reading(.wait,"Нет порта","Порт закрыт.")
    tg.observation = .portTaken(2345)
    precondition(helpFor(.tg,tg).fact.contains("2345"))
    var vpn = Reading(.unknown,"Нет профиля","Проверка")
    vpn.observation = .noProfile
    precondition(helpFor(.vpn,vpn).fact.contains(L("профиль","profile")))
    let connected = Reading(.up,"Прокси готов","Локальный прокси","127.0.0.1:1443")
    var pathTG = TGPath(port:1443,clients:2,peers:10,telegramOpen:true,fallback:0,resets:0)
    precondition(pathTG.report(connected).verdict == .passed)
    pathTG.clients = 0
    precondition(pathTG.report(connected).verdict == .failed)
    pathTG.telegramOpen = false
    precondition(pathTG.report(connected).verdict == .inactive)
    pathTG.clients = 1
    pathTG.peers = 0
    precondition(pathTG.report(connected).verdict == .failed)
    pathTG.peers = 1
    pathTG.resets = 3
    precondition(pathTG.report(connected).rows.last?.pass == false)
    let originalLanguage = FlowLanguage.effective
    for language in [FlowLanguage.ru,.en] {
        FlowLanguage.effective = language
        var path = pathTG
        path.fallback = 3
        let failure = path.report(connected)
        precondition(failure.verdict == .failed && failure.recovery == .restartProxy)
        precondition(failure.rows.last?.detail.contains("3") == true)
        precondition(failure.remedy.joined().contains(L("через 2 минуты","in 2 minutes")))
        let query = SupportQuery(service:.tg,intent:.media)
        let reply = SupportAnswer.compose(query,connected,failure)
        precondition(reply.title == failure.title && reply.steps == failure.remedy && reply.recovery == .restartProxy)
        let visible = ([reply.title]+reply.steps).joined().lowercased()
        for term in ["fallback","reset","ws pool","датацентр","логи","logs","utun","tcp"] {
            precondition(!visible.contains(term))
        }
        path.resets = 0
        precondition(path.report(connected).title != failure.title)
        path.fallback = 2
        precondition(path.report(connected).verdict == .passed)
        path.clients = 0
        path.telegramOpen = true
        precondition(path.report(connected).recovery == .connectTelegram)
        path.telegramOpen = false
        precondition(path.report(connected).recovery == nil)
        precondition(Recovery.suggested(for:.zap,reading:zapReading(pause,false,vpnActive:true)) == nil)
        precondition(Recovery.suggested(for:.tg,reading:tg) == .proxyPanel)
        precondition(Recovery.suggested(for:.vpn,reading:vpn) == .openHapp)
    }
    FlowLanguage.effective = originalLanguage
    let format = DateFormatter()
    format.locale = Locale(identifier:"en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let date = format.date(from:"2026-12-19 23:22:00")!
    let logs = "2026-12-19 23:21:59 WS unavailable fallback\n2026-12-19 23:19:00 reset\n2026-12-19 23:20:25 timed out"
    precondition(TGPath.recentLog(logs,now:date) == (1,1))
    precondition(checkZap(zapReading(pause,false,vpnActive:true)).verdict == .inactive)
    precondition(WebProbe.apple.interpret(0,"200 0.035").0.detail == L("HTTP 200 · 35 мс","HTTP 200 · 35 ms"))
    precondition(WebProbe.youtube.interpret(0,"204 0.5").0.pass == true)
    for code:Int32 in [6,7,28,35,45,60,56,0] {
        let (row,fix,connectionFailure) = WebProbe.discord.interpret(code,"403 0.2")
        precondition(connectionFailure == [6,7,28,45,56].contains(code))
        precondition(row.pass == false && fix?.isEmpty == false)
    }

    for status in [403,429,503] {
        precondition(!WebProbe.youtube.interpret(0,"\(status) 0.5").connectionFailure)
    }
    try testAssistant()
    try testDistribution()
    try testArchitecture()
    try testShield()
    testPathReport()
    testNetworkAudit()
    try testRelayEngine()
    testSiteRoute()
    print("OK")
}
if CommandLine.arguments.contains("--check") { try test() }
else if CommandLine.arguments.contains("--check-schedule") {
    Task { @MainActor in
        await FlowShield.testSchedule()
        print("Offline schedule checks passed")
        exit(0)
    }
    dispatchMain()
}
else {
    let app = NSApplication.shared
    let delegate = Delegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
