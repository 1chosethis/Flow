import SwiftUI
import UniformTypeIdentifiers

private typealias DeskState<T> = SwiftUI.State<T>

@MainActor final class RelayDesk:NSObject,ObservableObject,NSWindowDelegate {
    static let shared = RelayDesk()
    @Published private(set) var library = UserDefaults.standard.data(forKey:"relayLibrary1").flatMap(RelayLibrary.parse) ?? RelayLibrary()
    @Published private(set) var index = 0
    @Published private(set) var enabled = false
    @Published private(set) var busy = false
    @Published private(set) var notice = ""
    @Published private(set) var journal = [String]()
    @Published private(set) var samples = [RelaySample]()
    @Published private(set) var recommendation:RelaySlot?
    @Published private(set) var selected:RelaySlot?
    @Published private(set) var undo:RelayRule?
    @Published private(set) var primary = UserDefaults.standard.string(forKey:"relayPrimary1") ?? ""
    @Published private(set) var backup = UserDefaults.standard.string(forKey:"relayBackup1") ?? ""
    private var epoch = UUID()
    private var job:Task<Void,Never>?
    private var window:NSWindow?
    private var expires:Task<Void,Never>?
    private var lastChange = [String:TimeInterval]()
    var rule:RelayRule { library.rules[index] }
    var active:RelaySlot { selected ?? rule.slot }
    var preview:Bool { CommandLine.arguments.contains("--preview") }
    var badge:String {
        if !enabled { return L("Выкл.","Off") }
        if busy { return L("Проверка","Testing") }
        if selected != nil { return active.title }
        if recommendation != nil { return L("Есть совет","Suggestion") }
        if samples.isEmpty { return L("Готов","Ready") }
        return samples.last(where:{$0.slot == active})?.outcome == .page ? L("Есть ответ","Response") : L("См. итог","Review")
    }
    func route(_ slot:RelaySlot) -> SiteRoute? {
        switch slot {
        case .system:return nil
        case .first:return SiteRoute(primary)
        case .second:return SiteRoute(backup)
        }
    }
    func available(_ slot:RelaySlot) -> Bool {
        if slot == .system { return true }
        if #available(macOS 14,*) { return route(slot) != nil }
        return false
    }
    var choices:[RelaySlot] {
        guard available(rule.slot) else { return [] }
        if rule.mode == .manual { return [rule.slot] }
        if rule.slot == .system { return [.system] + [RelaySlot.first,.second].filter(available) }
        return [rule.slot] + [rule.slot.other].compactMap{$0}.filter(available)
    }
    func describe(_ slot:RelaySlot) -> String {
        slot.title + (route(slot).map { " · "+$0.address } ?? "")
    }
    func record(_ line:String) {
        notice = line
        journal.insert(Date().formatted(date:.omitted,time:.standard)+"  ·  "+line,at:0)
        if journal.count > 100 { journal.removeLast() }
    }
    func clearJournal() { journal = []; notice = "" }
    private func save() {
        if let data = try? JSONEncoder().encode(library) { UserDefaults.standard.set(data,forKey:"relayLibrary1") }
    }
    func reset() {
        epoch = UUID()
        job?.cancel(); job = nil; busy = false
        expires?.cancel(); expires = nil
        samples = []; recommendation = nil; selected = nil; notice = ""
    }
    func invalidate() {
        guard busy || !samples.isEmpty || selected != nil else { return }
        reset()
        record(L("Сон или смена сети. Повтори проверку.","Sleep or network change. Run the check again."))
    }
    func toggle() {
        reset()
        enabled.toggle()
        if !enabled {
            if #available(macOS 14,*) { RouteWindow.closeRelay() }
            record(L("Relay выключен. Его окно сайта закрыто.","Relay off. Its site window was closed."))
        } else { record(L("Готов. До подтверждения запросов не будет.","Ready. No probes until confirmation.")) }
    }
    func pick(_ i:Int) { reset(); index = i; undo = nil }
    func set(_ mode:RelayMode,_ slot:RelaySlot) {
        let old = rule
        reset()
        undo = old
        library.rules[index] = RelayRule(host:old.host,mode:mode,slot:slot)
        save()
        record(old.host+" · "+mode.title+" · "+slot.title)
    }
    func revert() {
        if selected != nil { reset() }
        else if let old = undo, old.host == rule.host { set(old.mode,old.slot); undo = nil }
        record(L("Прежний выбор восстановлен для следующего открытия.","Previous selection restored for the next opening."))
    }
    func add(_ text:String) -> Bool {
        guard let host = SiteCheck.domain(text), host == text.lowercased(),library.rules.count < 32 else { return false }
        if let i = library.rules.firstIndex(where:{$0.host == host}) { pick(i); return true }
        library.rules.append(RelayRule(host:host))
        pick(library.rules.count-1); save(); return true
    }
    func remove() {
        guard library.rules.count > 1 else { return }
        let i = index
        pick(0); library.rules.remove(at:i); save()
    }
    func endpoints(_ first:String,_ second:String) -> Bool {
        let a = SiteRoute(first), b = SiteRoute(second)
        guard (first.isEmpty || a != nil), (second.isEmpty || b != nil), b == nil || a != b else { return false }
        reset(); undo = nil
        primary = a?.address ?? ""; backup = b?.address ?? ""
        UserDefaults.standard.set(primary,forKey:"relayPrimary1")
        UserDefaults.standard.set(backup,forKey:"relayBackup1")
        record(L("Адреса сохранены только для Relay.","Addresses saved for Relay only."))
        return true
    }
    func merge(_ imported:RelayLibrary) {
        let existing = Set(library.rules.map(\.host))
        let fresh = imported.portable().rules.filter { !existing.contains($0.host) }
        guard !fresh.isEmpty, fresh.count + existing.count <= 32 else {
            notice = L("Нет новых сайтов или превышен лимит 32.","No new sites or the 32-site limit was exceeded."); return
        }
        if enabled { toggle() }
        library.rules.append(contentsOf:fresh)
        pick(existing.count); save()
        record(L("Добавлено вручную переключаемых профилей: ","Imported manual profiles: ")+String(fresh.count))
    }
    func compare() {
        guard enabled,!busy,!preview,!choices.isEmpty else { return }
        reset()
        let id = epoch, policy = rule, slots = choices
        busy = true
        job = Task { @MainActor in
            defer { if epoch == id { busy = false; job = nil } }
            let cautious = await RelayPolicy.cautious()
            guard epoch == id else { return }
            let canCompare = !cautious && slots.count == 2 && policy.slot != .system && policy.mode != .manual
            let sequence = canCompare ? slots+slots : cautious ? [policy.slot] : slots
            for slot in sequence {
                guard epoch == id,available(slot) else { return }
                notice = L("Проверяю · ","Checking · ")+slot.title
                let start = ProcessInfo.processInfo.systemUptime
                let outcome = await RelayHTTP.probe(policy.host,via:route(slot))
                guard epoch == id else { return }
                samples.append(RelaySample(slot:slot,outcome:outcome,ms:Int((ProcessInfo.processInfo.systemUptime-start)*1000)))
                if outcome == .trust || outcome == .unavailable { break }
                if case .http(let code) = outcome, [401,403,407,429].contains(code) { break }
            }
            let candidate = RelayPolicy.choice(policy,samples,paused:cautious)
            let firstResult = samples.last(where:{$0.slot == policy.slot})?.outcome
            let now = ProcessInfo.processInfo.systemUptime
            if let candidate {
                let paused = await RelayPolicy.cautious()
                guard epoch == id else { return }
                if paused { invalidate(); return }
                if policy.mode == .auto, now - (lastChange[policy.host] ?? -1000) >= 600 {
                    let confirmed = await RelayHTTP.probe(policy.host,via:route(candidate))
                    guard epoch == id else { return }
                    if confirmed == .page {
                        let nowPaused = await RelayPolicy.cautious()
                        guard epoch == id else { return }
                        if nowPaused { invalidate(); return }
                        selected = candidate; lastChange[policy.host] = now
                        record(policy.host+L(" · два сбоя, другой прокси ответил трижды. На 10 минут выбран: "," · two failures, three successful alternative probes. For 10 min: ")+candidate.title)
                    } else {
                        record(L("Резерв не подтвердился. Выбор не изменён. ","Alternative failed verification. No change. ")+confirmed.message)
                    }
                } else {
                    recommendation = candidate
                    record(policy.host+L(" · два сбоя. Альтернатива дважды ответила: "," · two failures. Alternative responded twice: ")+candidate.title)
                }
            } else if let stop = samples.last, stop.outcome == .trust || stop.outcome == .unavailable {
                record(stop.slot.title+" · "+stop.outcome.message)
            } else if cautious {
                record(L("VPN или неизвестный маршрут. Проверен только выбранный путь. ","VPN or unknown route. Only the chosen path tested. ")+(firstResult?.message ?? ""))
            } else {
                record(policy.host+" · "+(firstResult?.message ?? "")+L(" Выбор сохранён."," Selection unchanged."))
            }
            expires = Task { @MainActor in
                do { try await Task.sleep(nanoseconds:600_000_000_000) } catch { return }
                guard epoch == id else { return }
                reset(); record(L("Результат устарел. Повтори проверку.","Result expired. Check again."))
            }
        }
    }
    @available(macOS 14,*) func openSite() {
        guard enabled,!busy,!preview,available(active) else { return }
        let id = epoch, temporary = selected != nil
        RouteWindow.openRelay(host:rule.host,route:route(active),label:active.title) { [weak self] in
            guard let self,self.epoch == id else { return }
            self.reset()
            self.record(temporary ? L("Страница не открылась. Временный выбор отменён без повтора.","Page failed. Temporary selection reverted without a retry.") : L("Не удалось открыть страницу. Проверь выбранный путь.","Page failed. Check the chosen route."))
        }
    }
    func show() {
        (NSApp.delegate as? Delegate)?.hide()
        if window == nil {
            let w = NSWindow(contentRect:NSRect(x:0,y:0,width:640,height:580),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
            w.title = "Flow Relay · beta"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView:RelaySettings(desk:self))
            w.minSize = NSSize(width:560,height:460)
            w.delegate = self
            w.center(); window = w
        }
        NSApp.activate(ignoringOtherApps:true)
        window?.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification:Notification) {
        if busy { reset() }
        window = nil
    }
}

private struct RelayMark:View {
    var body:some View {
        Image(systemName:"point.topleft.down.to.point.bottomright.curvepath")
            .font(.system(size:17,weight:.semibold)).foregroundStyle(.white)
            .frame(width:33,height:33)
            .background(LinearGradient(colors:[.orange,Color(red:0.96,green:0.27,blue:0.12)],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(.white.opacity(0.23),lineWidth:0.7))
            .accessibilityHidden(true)
    }
}
private struct RelayBeta:View {
    var body:some View {
        Text("beta").font(.system(size:10,weight:.semibold,design:.rounded))
            .foregroundStyle(.orange).padding(.horizontal,5).padding(.vertical,1)
            .background(.orange.opacity(0.14),in:Capsule())
    }
}
struct RelayRow:View {
    @ObservedObject var desk:RelayDesk
    @DeskState private var hover = false
    var body:some View {
        HStack(spacing:6) {
            Button(action:desk.show) {
                HStack(spacing:10) {
                    RelayMark()
                    VStack(alignment:.leading,spacing:2) {
                        HStack(spacing:4) {
                            Text("Flow Relay").font(.system(size:14,weight:.semibold))
                            RelayBeta()
                        }
                        Text(L("Доступ к сервисам","Service access")).font(.system(size:12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength:1)
                    Badge(value:Reading(desk.busy ? .wait : desk.enabled ? .paused : .unknown,desk.badge,""))
                }.contentShape(Rectangle())
            }.buttonStyle(PressStyle())
            Toggle("Flow Relay",isOn:Binding(get:{desk.enabled},set:{ _ in
                if !desk.enabled { desk.show() }
                desk.toggle()
            })).toggleStyle(.switch).labelsHidden().controlSize(.small).tint(.blue)
            Button(action:desk.show) {
                Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.tertiary).frame(width:23,height:50)
            }.buttonStyle(PressStyle()).accessibilityLabel(L("Настройки Relay","Relay settings"))
        }.padding(.leading,13).frame(height:50)
        .background(hover ? accent.opacity(0.06) : .clear).onHover { hover = $0 }
    }
}
private enum RelayPrompt: String,Identifiable {
    case compare, open, merge, remove
    var id:String { rawValue }
}
private struct RelaySettings:View {
    @ObservedObject var desk:RelayDesk
    @DeskState private var tab = 0
    @DeskState private var host = ""
    @DeskState private var a = ""
    @DeskState private var b = ""
    @DeskState private var error = ""
    @DeskState private var advanced = false
    @DeskState private var prompt:RelayPrompt?
    @DeskState private var imported:RelayLibrary?
    @DeskState private var opening:RelaySlot?
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {
                RelayMark()
                VStack(alignment:.leading,spacing:1) {
                    HStack { Text("Flow Relay").font(.title2.bold()); RelayBeta() }
                    Text(L("Только окно Flow · без изменения системного DNS","Flow window only · system DNS unchanged")).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle(L("Включить","Enable"),isOn:Binding(get:{desk.enabled},set:{_ in desk.toggle()})).toggleStyle(.switch).tint(.blue)
            }
            Picker("",selection:$tab) {
                Text(L("Профили","Profiles")).tag(0)
                Text(L("Сравнение","Comparison")).tag(1)
                Text(L("Журнал","History")).tag(2)
            }.labelsHidden().pickerStyle(.segmented)
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    if dirty { Text(L("Сохрани адреса в профилях перед проверкой.","Save endpoints in Profiles before testing.")).foregroundStyle(.orange) }
                    if tab != 2 {
                        Picker(L("Сайт","Site"),selection:Binding(get:{desk.index},set:desk.pick)) {
                            ForEach(desk.library.rules.indices,id:\.self) { i in Text(desk.library.rules[i].host).tag(i) }
                        }.disabled(desk.busy)
                    }
                    switch tab {
                    case 0: profiles.disabled(desk.busy)
                    case 1: results
                    default: history
                    }
                    if !error.isEmpty { Text(error).foregroundStyle(.red) }
                }.padding(3).frame(maxWidth:.infinity,alignment:.leading)
            }
            Divider()
            if !desk.notice.isEmpty { Text(desk.notice).font(.callout).fixedSize(horizontal:false,vertical:true).textSelection(.enabled) }
            HStack {
                if desk.busy {
                    ProgressView().controlSize(.small)
                    Button(L("Стоп","Stop")) { desk.reset() }
                } else {
                    Button(L("Вернуть выбор","Undo choice")) { desk.revert() }.disabled(desk.undo == nil && desk.selected == nil)
                    Spacer()
                    Button(desk.choices.count > 1 ? L("Сравнить","Compare") : L("Проверить","Check")) { prompt = .compare }
                        .disabled(!desk.enabled || desk.choices.isEmpty || dirty)
                    if #available(macOS 14,*) {
                        Button(L("Открыть сайт","Open site")) { opening = desk.active; prompt = .open }
                            .buttonStyle(.borderedProminent).disabled(!desk.enabled || !desk.available(desk.active) || dirty)
                    }
                }
            }
        }.padding(20).frame(minWidth:530,minHeight:420).background(.ultraThinMaterial)
        .tint(accent).animation(reduced ? nil : .easeOut(duration:0.16),value:tab)
        .onAppear { a = desk.primary; b = desk.backup }
        .alert(item:$prompt) { item in confirmation(item) }
    }
    private var dirty:Bool { a != desk.primary || b != desk.backup }
    private var profiles:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                TextField(L("Добавить домен","Add domain"),text:$host).textFieldStyle(.roundedBorder)
                Button(L("Добавить","Add")) {
                    if desk.add(host) { host = ""; error = "" }
                    else { error = L("Введи только домен, например github.com. Максимум 32 сайта.","Enter a domain such as github.com. Maximum 32 sites.") }
                }
                Button(role:.destructive) { prompt = .remove } label:{ Image(systemName:"trash") }
                    .disabled(desk.library.rules.count == 1).help(L("Удалить профиль","Remove profile"))
            }
            GroupBox {
                VStack(alignment:.leading,spacing:10) {
                    Picker(L("Режим","Mode"),selection:Binding(get:{desk.rule.mode},set:{desk.set($0,desk.rule.slot)})) {
                        ForEach(RelayMode.allCases,id:\.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                    Picker(L("Путь","Route"),selection:Binding(get:{desk.rule.slot},set:{desk.set(desk.rule.mode,$0)})) {
                        ForEach(RelaySlot.allCases,id:\.self) { Text($0.title).tag($0) }
                    }
                    Text(explanation).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    if !desk.available(desk.rule.slot) { Text(L("Путь недоступен. Укажи прокси ниже или выбери macOS.","Unavailable route. Add a proxy below or select System.")).foregroundStyle(.orange) }
                }.padding(6)
            }
            if #available(macOS 14,*) {
                DisclosureGroup(L("Прокси и перенос профилей","Proxies and portable profiles"),isExpanded:$advanced) {
                    VStack(alignment:.leading,spacing:9) {
                        TextField(L("Основной · https://proxy.example.org:443","Primary · https://proxy.example.org:443"),text:$a)
                        TextField(L("Резерв · socks5://127.0.0.1:1080","Backup · socks5://127.0.0.1:1080"),text:$b)
                        Text(L("Только доверенные прокси. Без логина и пути. Адреса сохраняются на этом Mac. Удали адреса и сохрани, чтобы очистить.","Trusted proxies only. No credentials or paths. Stored on this Mac. Clear the fields and save to remove.")).font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button(L("Сохранить","Save")) {
                                if desk.endpoints(a,b) { a = desk.primary; b = desk.backup; error = "" }
                                else { error = L("Нужны разные HTTPS или локальные SOCKS5 адреса с портом.","Use distinct HTTPS or loopback SOCKS5 endpoints with ports.") }
                            }.disabled(!dirty)
                            Spacer()
                            Button(L("Импорт","Import")) { readProfiles() }
                            Button(L("Экспорт","Export")) { writeProfiles() }
                        }
                    }.padding(.vertical,6).textFieldStyle(.roundedBorder)
                }
            } else {
                Text(L("macOS 13 · доступна проверка через систему. Прокси и окно требуют macOS 14+.","macOS 13 · system check only. Proxies and browser need macOS 14+."))
                HStack { Button(L("Импорт","Import")) { readProfiles() }; Button(L("Экспорт","Export")) { writeProfiles() } }
            }
            Text(L("Включение само по себе не отправляет запросы. Проверка запускается вручную. Выключение закроет окно сайта Relay.","Enabling alone sends no requests. Checks are on demand. Disabling closes the Relay site window.")).font(.callout).foregroundStyle(.secondary)
        }
    }
    private var explanation:String {
        if desk.rule.mode == .manual { return L("Закреплён один путь. Flow не переключит его.","One pinned route. Flow will not change it.") }
        if desk.rule.slot == .system { return L("Системный путь может включать VPN. Сравнение с сохранёнными прокси без автозамены.","The system path can include VPN. Compare saved proxies without automatic changes.") }
        if desk.choices.count < 2 { return L("Для сравнения укажи два разных прокси.","Add two different proxies to compare.") }
        return desk.rule.mode == .auto ? L("После двух сбоев и трёх ответов другого прокси Relay временно выберет его для следующего открытия. При VPN выбор на паузе.","Two failures and three replies via the other proxy temporarily select it for the next opening. Paused on VPN.") : L("Flow предложит другой прокси после двух подтверждений. Решение за тобой.","Flow can recommend another proxy after two confirmations. You decide.")
    }
    private var results:some View {
        VStack(alignment:.leading,spacing:10) {
            Text(desk.describe(desk.active)).font(.headline)
            if desk.samples.isEmpty { Text(L("Для этого сайта пока нет свежих результатов.","No current results for this site.")) }
            ForEach(desk.samples) { sample in
                HStack {
                    Image(systemName:sample.outcome == .page ? "checkmark.circle.fill":"exclamationmark.circle").foregroundStyle(sample.outcome == .page ? Color.green : .orange)
                    Text(sample.slot.title).bold()
                    Text(sample.outcome.message)
                    Spacer()
                    Text("\(sample.ms) ms").monospacedDigit().foregroundStyle(.secondary)
                }.padding(10).background(.quaternary,in:RoundedRectangle(cornerRadius:12))
            }
            if let choice = desk.recommendation {
                Button(L("Закрепить · ","Pin · ")+choice.title) { desk.set(.manual,choice) }
            }
            Text(L("Проверяется начало HTML главной страницы. Вход, видео и звонки не проверяются. Результаты сбрасываются через 10 минут, после сна или смены сети.","Checks the start of the homepage HTML. Sign-in, video and calls are untested. Results expire in 10 minutes, on sleep or network changes.")).foregroundStyle(.secondary)
        }
    }
    private var history:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(L("До 100 событий в памяти до выхода из Flow","Up to 100 events in memory until Flow quits")).foregroundStyle(.secondary)
                Spacer()
                Button(L("Очистить","Clear")) { desk.clearJournal() }
            }
            ForEach(desk.journal.indices,id:\.self) { i in
                Text(desk.journal[i]).textSelection(.enabled)
                Divider()
            }
        }
    }
    private func confirmation(_ item:RelayPrompt) -> Alert {
        let text:String
        switch item {
        case .compare:
            text = desk.rule.host+"\n"+desk.choices.map(desk.describe).joined(separator:"\n")+"\n"+L("До пяти HTTPS-запросов к главной странице. Прокси получат имя сайта. При VPN или неизвестном маршруте проверим только выбранный путь.","Up to five HTTPS homepage requests. Proxies learn the hostname. With VPN or unknown routes only the chosen route is checked.")
        case .open:
            text = desk.rule.host+" · "+desk.describe(desk.active)+"\n"+L("Откроется отдельное окно с ресурсами сайта. Предыдущее окно Relay закроется. Другие приложения не изменятся.","Opens a separate window with site resources. The previous Relay window will close. Other apps stay unchanged.")
        case .merge:
            text = (imported?.rules.map(\.host).joined(separator:", ") ?? "")+"\n"+L("Добавим только новые сайты в ручном режиме. Адреса прокси остаются местными. Relay выключится.","Add new sites only, in manual mode. Proxy addresses stay local. Relay will turn off.")
        case .remove: text = L("Удалить профиль? ","Remove profile? ")+desk.rule.host
        }
        return Alert(title:Text("Flow Relay · beta"),message:Text(text),primaryButton:.default(Text(L("Продолжить","Continue"))) {
            switch item {
            case .compare: tab = 1; desk.compare()
            case .open: if #available(macOS 14,*), opening == desk.active { desk.openSite() }
            case .merge: if let imported { desk.merge(imported) }
            case .remove: desk.remove()
            }
        },secondaryButton:.cancel(Text(L("Отмена","Cancel"))))
    }
    private func readProfiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK,let url = panel.url else { return }
        do {
            let file = try FileHandle(forReadingFrom:url)
            defer { try? file.close() }
            guard let data = try file.read(upToCount:32769),let lib = RelayLibrary.parse(data) else { throw CocoaError(.fileReadCorruptFile) }
            imported = lib; prompt = .merge; error = ""
        } catch { self.error = L("Не удалось прочитать профили Relay.","Cannot read Relay profiles.") }
    }
    private func writeProfiles() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "Flow-Relay.json"
        guard panel.runModal() == .OK,let url = panel.url else { return }
        do { try JSONEncoder().encode(desk.library.portable()).write(to:url,options:.atomic); error = "" }
        catch { self.error = L("Не удалось сохранить файл.","Could not save file.") }
    }
}
