import SwiftUI
import ApplicationServices

struct ServiceIcon: View {
    let service: Service
    var active = true
    private var palette: [Color] {
        switch service {
        case .vpn: return [Color(red:0.42,green:0.43,blue:0.99), Color(red:0.28,green:0.22,blue:0.82)]
        case .tg: return [Color(red:0.16,green:0.72,blue:0.98), Color(red:0.02,green:0.44,blue:0.88)]
        case .zap: return [Color(red:0.79,green:0.45,blue:0.98), Color(red:0.52,green:0.22,blue:0.87)]
        }
    }
    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width,proxy.size.height)
            let shape = RoundedRectangle(cornerRadius:size*0.3,style:.continuous)
            let glyph = service == .zap && !active ? "bolt.slash.fill" : service.symbol
            ZStack {
                shape.fill(LinearGradient(colors:palette,startPoint:.topLeading,endPoint:.bottomTrailing))
                shape.strokeBorder(LinearGradient(colors:[.white.opacity(0.38),.white.opacity(0.05)],startPoint:.top,endPoint:.bottom),lineWidth:0.8)
                Image(systemName:glyph)
                    .font(.system(size:size*0.48,weight:.semibold))
                    .foregroundStyle(.white)
                    .offset(x:service == .tg ? -size*0.02 : 0,y:service == .tg ? size*0.02 : 0)
            }.frame(width:size,height:size)
        }
        .accessibilityHidden(true)
    }
}

private typealias LocalState<T> = SwiftUI.State<T>

struct ActionRow: View {
    let symbol: String
    let title: String
    var hint: String = ""
    var danger = false
    var action: () -> Void
    @Environment(\.accessibilityReduceMotion) var reduce
    @LocalState private var hover = false
    init(_ image:String,_ name:String,_ detail:String = "",danger:Bool = false,action:@escaping () -> Void) {
        symbol = image; title = name; hint = detail; self.danger = danger; self.action = action
    }
    var body: some View {
        Button(action:action) {
            HStack(spacing:9) {
                Image(systemName:symbol).frame(width:20).foregroundStyle(danger ? .red : .primary)
                Text(title).foregroundStyle(danger ? .red : .primary)
                Spacer()
                if !hint.isEmpty { Text(hint).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
            }.padding(.horizontal,14).frame(height:34).contentShape(Rectangle())
                .background(hover ? Color.primary.opacity(0.07) : .clear,in:RoundedRectangle(cornerRadius:11))
        }.buttonStyle(PressStyle()).animation(reduce ? nil:.easeOut(duration:0.14),value:hover).onHover { hover = $0 }
    }
}

// Only act on explicit requests, in the selected application's own menu.
enum TrayCommand {
    case test, settings
    var service: Service { self == .test ? .zap : .tg }
    var titles:[String] {
        switch self {
        case .test: return ["Тест стратегий","Test strategies"]
        case .settings: return ["Settings","Настройки"]
        }
    }
    func perform(pid:pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.65)
        func read(_ e:AXUIElement,_ key:String)->CFTypeRef? {
            var result:CFTypeRef?
            guard AXUIElementCopyAttributeValue(e,key as CFString,&result) == .success else { return nil }
            return result
        }
        func children(_ e:AXUIElement)->[AXUIElement] { read(e,"AXChildren") as? [AXUIElement] ?? [] }
        guard let raw = read(app,"AXExtrasMenuBar"), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return false }
        let bar = raw as! AXUIElement
        guard let item = children(bar).first else { return false }
        _ = AXUIElementPerformAction(item,"AXPress" as CFString)
        for _ in 0..<16 {
            Thread.sleep(forTimeInterval:0.08)
            guard let menu = children(item).first(where:{ read($0,"AXRole") as? String == "AXMenu" }) else { continue }
            for entry in children(menu) {
                let title = (read(entry,"AXTitle") as? String ?? "").trimmingCharacters(in:CharacterSet(charactersIn:" .…"))
                guard titles.contains(title) else { continue }
                let status = AXUIElementPerformAction(entry,"AXPress" as CFString)
                return status == .success || status == .cannotComplete
            }
            _ = AXUIElementPerformAction(menu,"AXCancel" as CFString)
            break
        }
        return false
    }
}

extension Model {
    func menuCommand(_ command: TrayCommand) {
        let target = command.service
        guard !busy, !shield.changingRelay else { return }
        if command == .test && zapTestRunning() { note = L("Тест ZapretMac уже выполняется.","ZapretMac is already testing."); return }
        guard AXIsProcessTrusted() else {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key:true] as CFDictionary)
            note = L("Для команды «\(command.titles.last ?? "")» через меню \(target.rawValue) разреши Flow универсальный доступ в настройках конфиденциальности macOS. Затем повтори команду. Можно вызвать её и из значка \(target.rawValue).", "To run “\(command.titles.last ?? "")” from the \(target.rawValue) menu, allow Flow in System Settings → Privacy & Security → Accessibility. Try again or use the \(target.rawValue) menu bar icon.")
            return
        }
        guard let operation = beginOperation() else { return }
        clearChecks()
        var awaitingLaunch = false
        func fail(_ message:String) {
            guard ownsOperation(operation) else { return }
            endOperation(operation)
            note = message
            refresh()
        }
        func send(_ app:NSRunningApplication) {
            guard ownsOperation(operation) else { return }
            awaitingLaunch = false
            guard app.bundleIdentifier == target.id, !app.isTerminated else {
                fail(L("Приложение уже закрыто.","The app has already quit.")); return
            }
            if command == .test && zapTestRunning() {
                fail(L("Тест ZapretMac уже выполняется.","ZapretMac is already testing.")); return
            }
            let pid = app.processIdentifier
            DispatchQueue.global(qos:.userInitiated).async {
                let ok = command.perform(pid:pid)
                DispatchQueue.main.async {
                    guard self.ownsOperation(operation) else { return }
                    self.endOperation(operation)
                    if !ok { self.note = L("Меню \(target.rawValue) недоступно. Выбери «\(command.titles.last ?? "")» под его значком в строке меню.", "The \(target.rawValue) menu is unavailable. Choose “\(command.titles.last ?? "")” from its menu bar icon.") }
                    self.refresh()
                }
            }
        }
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier:target.id).first { send(app) }
        else if let url = target.url {
            awaitingLaunch = true
            NSWorkspace.shared.openApplication(at:url,configuration:.init()) { app,_ in
                DispatchQueue.main.asyncAfter(deadline:.now()+1.3) {
                    guard self.ownsOperation(operation) else { return }
                    if let app { send(app) } else { fail(L("Не удалось открыть \(target.rawValue).", "Couldn’t open \(target.rawValue).")) }
                }
            }
            // Bound the wait for LaunchServices before invoking any command.
            // The first callback owns the next phase; a later callback cannot
            // act after the operation has ended.
            DispatchQueue.main.asyncAfter(deadline:.now()+18) {
                if self.ownsOperation(operation) && awaitingLaunch {
                    fail(L("Приложение не открылось вовремя.","The app did not open in time."))
                }
            }
        } else { fail(L("Не найдено приложение \(target.rawValue).", "Couldn’t find \(target.rawValue).")) }
    }
    func showFile(_ url:URL) {
        guard fm.fileExists(atPath:url.path), NSWorkspace.shared.open(url) else { note = L("Файл или папка пока недоступны.", "File or folder unavailable."); return }
    }
    func exitTray(_ service:Service) {
        if service == .zap && zapTestRunning() { note = L("Дождись завершения теста ZapretMac.","Wait for the ZapretMac test to finish."); return }
        guard let operation = beginOperation() else { return }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier:service.id)
        guard apps.count == 1, apps[0].terminate() else {
            endOperation(operation)
            note = L("Приложение закрыто или не отвечает. Если значок виден, выбери «Выход» в его меню.", "The app is closed or unresponsive. If its icon is visible, choose Quit from its menu.")
            return
        }
        clearChecks()
        func wait(_ remaining:Int) {
            guard ownsOperation(operation) else { return }
            if apps[0].isTerminated || remaining == 0 {
                endOperation(operation)
                if !apps[0].isTerminated { note = L("Приложение не завершилось вовремя.","The app did not quit in time.") }
                refresh()
                return
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.15) { wait(remaining-1) }
        }
        wait(40)
    }
}
struct ZapPane: View {
    @ObservedObject var model:Model
    @LocalState private var saved = ZapSettings(strategy:"",mode:"")
    @LocalState private var config = ZapSettings(strategy:"",mode:"")
    @LocalState private var confirmStop = false
    @LocalState private var confirmTest = false
    @LocalState private var version = ""
    @LocalState private var runningTest = false
    private func checkTest() -> Bool {
        runningTest = zapTestRunning()
        if runningTest { model.note = L("Дождись завершения теста ZapretMac.","Wait for the ZapretMac test to finish.") }
        return !runningTest
    }
    var body: some View {
        let state = model.values[.zap]?.state
        VStack(alignment:.leading,spacing:9) {
            HStack(spacing:8) {
                Button(state == .up ? L("Перезапустить", "Restart") : L("Запустить", "Start")) {
                    if checkTest() { model.action(.zap) { zapAction(.restart) } }
                }.buttonStyle(.borderedProminent).disabled(config != saved || runningTest)
                Button(L("Остановить…", "Stop…")) { if checkTest() { confirmStop = true } }.disabled(runningTest || state == .down)
                Spacer()
                Button("ZapretMac ↗") { model.open(.zap) }
            }.controlSize(.regular)
            Card {
                VStack(spacing:9) {
                    HStack {
                        Text(L("Стратегия", "Strategy"))
                        Spacer()
                        Picker(L("Стратегия", "Strategy"),selection:$config.strategy) {
                            if !strategies.contains(where:{$0[0] == config.strategy}) { Text(L("Выбери стратегию", "Choose a strategy")).tag(config.strategy) }
                            ForEach(strategies,id:\.[0]) { row in Text(row[1]).tag(row[0]) }
                        }.labelsHidden().frame(width:248)
                    }
                    Picker("IPSet",selection:$config.mode) {
                        Text(L("Все адреса", "All addresses")).tag("any")
                        Text(L("Из списка", "From list")).tag("loaded")
                        Text(L("Выкл.", "Off")).tag("none")
                    }.pickerStyle(.segmented)
                    HStack {
                        Text(config == saved ? L("Используются настройки ZapretMac", "Using ZapretMac settings") : L("Применить при следующем запуске", "Apply at next launch")).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(L("Сохранить", "Save")) {
                            guard checkTest(), !model.busy else { return }
                            do {
                                guard saved == ZapSettings() else { throw Failure(L("Настройки изменились в ZapretMac. Открой раздел заново.", "Settings have changed in ZapretMac. Reopen this section.")) }
                                try config.save()
                                model.clearChecks()
                                saved = config
                                model.note = L("Настройки сохранены. Чтобы применить их сейчас, запусти или перезапусти службу.", "Settings saved. Start or restart the service to apply them now.")
                            } catch { model.note = error.localizedDescription }
                        }.disabled(config == saved)
                    }
                }.padding(11).disabled(runningTest)
            }
            Card {
                ActionRow("speedometer",L("Тест стратегий", "Test strategies"),runningTest ? L("Идёт тест", "Testing") : L("Через ZapretMac", "Via ZapretMac")) { if checkTest() { confirmTest = true } }.disabled(runningTest || config != saved)
                ActionRow("doc.text",L("Отчёт о тесте", "Test report")) { model.showFile(zapPrefs.appendingPathComponent("strategy-test.txt")) }
                ActionRow("folder",L("Открыть списки", "Open lists")) { model.showFile(zapPrefs.appendingPathComponent("lists")) }
                ActionRow("power",L("Выйти из ZapretMac", "Quit ZapretMac"),L("Версия ", "Version ")+version,danger:true) { model.exitTray(.zap) }.disabled(runningTest)
            }
            if state == .paused {
                Text(L("Пауза при VPN. Перезапуск не требуется.", "Paused while VPN is active. No restart needed.")).font(.caption).foregroundStyle(.secondary)
            }
        }.onAppear {
            saved = ZapSettings(); config = saved
            runningTest = zapTestRunning()
            version = Service.zap.url.flatMap{ Bundle(url:$0)?.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String } ?? "—"
        }.onReceive(model.$date) { _ in
            runningTest = zapTestRunning()
            if config == saved && !runningTest { saved = ZapSettings(); config = saved }
        }.onReceive(Timer.publish(every:1,on:.main,in:.common).autoconnect()) { _ in
            let next = zapTestRunning()
            if next != runningTest { runningTest = next }
        }
        .alert(L("Остановить ZapretMac?", "Stop ZapretMac?"),isPresented:$confirmStop) {
            Button(L("Остановить", "Stop"),role:.destructive) { if checkTest() { model.action(.zap) { zapAction(.stop) } } }
            Button(L("Отмена", "Cancel"),role:.cancel) {}
        } message: { Text(L("Служба и её автозапуск будут выключены. Для восстановления нажми «Запустить».", "This turns off the service and automatic startup. Choose Start to turn it back on.")) }
        .alert(L("Запустить тест стратегий?", "Test strategies?"),isPresented:$confirmTest) {
            Button(L("Запустить тест", "Run test")) { if checkTest() { model.menuCommand(.test) } }
            Button(L("Отмена", "Cancel"),role:.cancel) {}
        } message: { Text(L("ZapretMac временно переключает стратегии и перезапускает службу. На время теста связь может прерваться. Для чистого результата отключи VPN. Для выбора команды в меню нужен универсальный доступ.", "ZapretMac will switch strategies and restart the service. Connections may drop during the test. Disconnect the VPN for a clearer result. This menu command requires Accessibility access.")) }
    }
}
