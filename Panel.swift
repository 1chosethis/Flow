import SwiftUI
import ServiceManagement
private typealias ViewState<Value> = SwiftUI.State<Value>

final class HelpPresenter: ObservableObject {
    @Published var service: Service?
}
// Requests are ordered at the time of observation, not completion. A slow scan
// may update only the services for which it is still the newest observation.
struct ObservationOrder {
    private var last = [Service:UInt64]()
    mutating func accept(_ service:Service,_ sequence:UInt64) -> Bool {
        guard sequence >= (last[service] ?? 0) else { return false }
        last[service] = sequence
        return true
    }
}
struct OperationLease {
    private(set) var owner:UUID?
    mutating func begin(allowed:Bool = true) -> UUID? {
        guard allowed, owner == nil else { return nil }
        let id = UUID()
        owner = id
        return id
    }
    mutating func end(_ id:UUID) -> Bool {
        guard owner == id else { return false }
        owner = nil
        return true
    }
}
final class Model: ObservableObject {
    @Published var versions = [Product:VersionReport]()
    @Published var versionErrors = [Product:String]()
    @Published var checkingVersions = Set<Product>()
    var flowPoll:Task<Void,Never>?
    var flowTimer:Timer?
    @Published var installing:Product?
    let chat = SupportChat()
    let shield = FlowShield()
    @Published var showingShield = false
    @Published var chatting = false
    @Published var testing = Set<Service>()
    @Published var reports = [Service:Report]()
    @Published var language = FlowLanguage.saved {
        didSet {
            UserDefaults.standard.set(language.rawValue,forKey:FlowLanguage.key)
            applyLanguage()
        }
    }
    func applyLanguage() {
        let resolved = FlowLanguage.resolve(language,preferred:Locale.preferredLanguages)
        guard FlowLanguage.effective != resolved else { return }
        FlowLanguage.effective = resolved
        chat.clear()
        helpService = nil
        clearChecks()
        values = [:]
        (NSApp.delegate as? Delegate)?.installMenu()
        refresh()
    }
    @Published var preferences = false
    @Published var settingsTab = 0
    @Published var locationsChanged = 0
    @Published var hidden = Set(UserDefaults.standard.stringArray(forKey:"hiddenServices") ?? []) {
        didSet {
            UserDefaults.standard.set(Array(hidden),forKey:"hiddenServices")
            if hidden.contains(Service.vpn.id) && !oldValue.contains(Service.vpn.id) {
                shield.reset()
            }
        }
    }
    @Published var showOnLaunch = (UserDefaults.standard.object(forKey:"showOnLaunch") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(showOnLaunch,forKey:"showOnLaunch") }
    }
    @Published var interval = Preferences.interval(UserDefaults.standard.object(forKey:"refreshInterval") as? Int) {
        didSet { UserDefaults.standard.set(interval,forKey:"refreshInterval") }
    }
    var editing = false
    var checkID = 0
    private var observationSequence:UInt64 = 0
    var observationOrder = ObservationOrder()
    var scanToken:ProbeCancellation?
    var diagnosticTokens = [Service:ProbeCancellation]()
    func nextObservation() -> UInt64 {
        observationSequence += 1
        return observationSequence
    }
    let help = HelpPresenter()
    var helpService: Service? {
        get { help.service }
        set { help.service = newValue }
    }
    @Published var page: Service?
    @Published var values = [Service:Reading]()
    @Published var date: Date?
    @Published var scanning = false
    @Published private(set) var busy = false
    private var operationLease = OperationLease()
    var updateMayTerminate = false
    var canQuit:Bool { updateMayTerminate || (!busy && !shield.changingRelay) }
    // All async mutating actions must hold this lease until they have finished
    // their state transition; only the owner can clear it.
    func beginOperation() -> UUID? {
        guard let id = operationLease.begin(allowed:!busy && !shield.changingRelay) else { return nil }
        busy = true
        return id
    }
    func ownsOperation(_ id:UUID) -> Bool { operationLease.owner == id }
    func endOperation(_ id:UUID) {
        if operationLease.end(id) { busy = false }
    }
    @Published var note: String?
    @Published var login = SMAppService.mainApp.status
    @Published var wake = (UserDefaults.standard.object(forKey:"wake") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(wake,forKey:"wake") }
    }
    func refresh() {
        guard !scanning else { return }
        scanning = true
        let token = ProbeCancellation()
        scanToken = token
        let generation = checkID
        let services = visibleServices
        let sequence = nextObservation()
        DispatchQueue.global(qos:.utility).async {
            let loginStatus = SMAppService.mainApp.status
            let result = token.run { readings(services) }
            DispatchQueue.main.async {
                guard self.scanToken === token else { return }
                self.scanToken = nil
                self.scanning = false
                guard !token.cancelled, generation == self.checkID else { return }
                if self.login != loginStatus { self.login = loginStatus }
                var merged = self.values.filter { services.contains($0.key) }
                var applied = false
                for service in services {
                    guard let reading = result[service], self.observationOrder.accept(service,sequence) else { continue }
                    if let report = self.reports[service],
                       reading != report.reading || (Date().timeIntervalSince(report.date) > 120 && self.helpService != service) {
                        self.reports.removeValue(forKey:service)
                    }
                    merged[service] = reading
                    applied = true
                }
                if self.values != merged { self.values = merged }
                if applied || services.isEmpty { self.date = Date() }
            }
        }
    }
    func toggleLogin(_ on: Bool) {
        guard !busy, !shield.changingRelay else { return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { note = L("macOS не изменила автозапуск. Проверь раздел «Объекты входа» в Системных настройках.", "macOS couldn’t change startup settings. Check Login Items in System Settings.") }
        login = SMAppService.mainApp.status
    }
    func open(_ service: Service, completion:(() -> Void)? = nil) {
        guard !busy || completion != nil else { return }
        guard let url = service.url else {
            note = L("Не нашёл приложение \(service.rawValue) на этом Mac.", "Can’t find \(service.rawValue) on this Mac.")
            completion?()
            return
        }
        NSWorkspace.shared.openApplication(at:url,configuration:.init()) { _,error in
            DispatchQueue.main.async {
                if error != nil { self.note = L("Не удалось открыть \(service.rawValue).", "Couldn’t open \(service.rawValue).") }
                completion?()
                self.refresh()
            }
        }
    }
    func action(_ service: Service, perform: @escaping () -> Bool) {
        guard let operation = beginOperation() else { return }
        clearChecks()
        DispatchQueue.global(qos:.userInitiated).async {
            let ok = perform()
            DispatchQueue.main.asyncAfter(deadline:.now()+1) {
                guard self.ownsOperation(operation) else { return }
                self.endOperation(operation)
                if !ok { self.note = L("Действие отменено или недоступно. Проверь \(service.rawValue) в самом приложении.", "The action was canceled or is unavailable. Check \(service.rawValue) in the original app.") }
                self.refresh()
            }
        }
    }
}

let accent = Color(red:0.23,green:0.37,blue:0.91)
extension Service {
    var tint: Color { switch self { case .vpn: return .indigo; case .tg: return Color(red:0.04,green:0.56,blue:0.85); case .zap: return Color(red:0.63,green:0.32,blue:0.86) } }
}
struct Mark: View {
    var item: Service
    var active = true
    var body: some View {
        ServiceIcon(service:item,active:active).frame(width:33,height:33)
    }
}
struct Badge: View {
    var value: Reading
    var color: Color {
        switch value.state { case .up: return Color(red:0.05,green:0.63,blue:0.43); case .down,.unknown,.paused: return .secondary; case .error: return .orange; case .wait: return .blue }
    }
    var body: some View {
        HStack(spacing:6) {
            Circle().fill(color).frame(width:7,height:7)
            Text(value.label).font(.system(size:12,weight:.medium))
        }.padding(.horizontal,10).padding(.vertical,6).background(color.opacity(0.15),in:Capsule())
    }
}
struct LensSurface: View {
    @Environment(\.colorScheme) var scheme
    @Environment(\.accessibilityReduceTransparency) var solid
    @Environment(\.colorSchemeContrast) var contrast
    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius:28,style:.continuous)
        let tones = dark ? [Color.black.opacity(0.31),
                            Color(red:0.035,green:0.008,blue:0.125).opacity(0.18),
                            Color(red:0.006,green:0.012,blue:0.08).opacity(0.26)] :
                           [Color.white.opacity(0.50),Color.white.opacity(0.40),Color.white.opacity(0.52)]
        ZStack {
            if solid || contrast == .increased {
                shape.fill(Color(nsColor:.windowBackgroundColor))
            } else {
                shape.fill(LinearGradient(colors:tones,startPoint:.topLeading,endPoint:.bottomTrailing))
                if dark {
                    shape.strokeBorder(AngularGradient(colors:[
                        Color(red:0.42,green:0.53,blue:1).opacity(0.20),
                        .white.opacity(0.12), .white.opacity(0.025),
                        Color(red:0.68,green:0.36,blue:1).opacity(0.22),
                        .white.opacity(0.19), .white.opacity(0.04),
                        Color(red:0.42,green:0.53,blue:1).opacity(0.20)
                    ],center:.center),lineWidth:0.8)
                } else {
                    shape.strokeBorder(LinearGradient(stops:[
                    .init(color:.white.opacity(0.42),location:0),
                    .init(color:.white.opacity(0.06),location:0.24),
                    .init(color:.white.opacity(0.018),location:0.54),
                    .init(color:.white.opacity(0.18),location:0.89),
                    .init(color:.white.opacity(0.29),location:1)
                    ],startPoint:.topLeading,endPoint:.bottomTrailing),lineWidth:0.85)
                }
            }
        }
    }
}
struct Card<Content: View>: View {
    @Environment(\.colorScheme) var scheme
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing:0,content:content).frame(maxWidth:.infinity,alignment:.leading)
            .background {
                let shape = RoundedRectangle(cornerRadius:18,style:.continuous)
                shape.fill(.ultraThinMaterial).opacity(scheme == .dark ? 0.21 : 0.48)
                shape.fill(scheme == .dark ? Color.black.opacity(0.23) : Color.white.opacity(0.19))
            }
            .overlay(RoundedRectangle(cornerRadius:18,style:.continuous).strokeBorder(.primary.opacity(0.09),lineWidth:0.8))
    }
}
struct FlowSwitch: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        let blue = Color(red:0.035,green:0.49,blue:1.0)
        let gray = scheme == .dark ? Color(white:0.29) : Color(white:0.75)
        return Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing:10) {
                configuration.label
                Spacer(minLength:0)
                Capsule()
                    .fill(on ? blue : gray)
                    .frame(width:44,height:20)
                    .overlay {
                        Capsule().fill(.white).frame(width:26,height:16)
                            .shadow(color:.black.opacity(0.18),radius:1,y:1)
                            .offset(x:on ? 7 : -7)
                    }
                    .animation(reduceMotion ? nil : .smooth(duration:0.18),value:on)
                    .opacity(enabled ? 1 : 0.52)
            }.contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityRepresentation {
            Toggle(isOn:configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}
let panelSize = NSSize(width:426,height:463)
struct PressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var reduce
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.72:1)
            .scaleEffect(configuration.isPressed && !reduce ? 0.97:1)
            .animation(reduce ? nil:.snappy(duration:0.16),value:configuration.isPressed)
    }
}
struct Panel: View {
    @ObservedObject var model: Model
    @ViewState private var hovered: Service?
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        VStack(alignment:.leading,spacing:11) {
            ZStack(alignment:.topLeading) {
                if model.chatting {
                    ChatPane(model:model,chat:model.chat).transition(.offset(y:18).combined(with:.opacity))
                } else if model.showingShield {
                    ShieldPane(model:model,shield:model.shield)
                        .transition(.offset(x:65).combined(with:.opacity))
                } else if let page = model.page {
                    VStack(spacing:11) {
                        HStack(spacing:9) {
                            Button { model.page = nil } label: {
                                Image(systemName:"chevron.left").font(.headline).frame(width:22,height:32).contentShape(Rectangle())
                            }.buttonStyle(PressStyle()).help(L("Назад", "Back"))
                            Mark(item:page,active:model.values[page]?.state == .up)
                            Text(page.rawValue).font(.system(size:18,weight:.bold))
                            Spacer(minLength:0)
                            StatusButton(model:model,service:page)
                        }.frame(height:36)
                        ScrollView {
                            detail(page,model.values[page] ?? Reading()).padding(.vertical,2).padding(.horizontal,1)
                        }.flowScroll()
                    }.id(page).transition(.offset(x:65).combined(with:.opacity))
                } else {
                    VStack(alignment:.leading,spacing:12) {
                        HStack(spacing:10) {
                            FlowLogo(model:model)
                            Text(model.preferences ? L("Настройки", "Settings"):"Flow").font(.system(size:22,weight:.bold,design:.rounded))
                            Spacer()
                            if model.preferences {
                                Button(L("Готово", "Done")) { model.preferences = false }.buttonStyle(.borderedProminent)
                            } else if !model.visibleServices.isEmpty {
                                if let date = model.date { Text(date,format:.dateTime.hour().minute().second()).monospacedDigit().font(.caption).foregroundStyle(.secondary) }
                                CheckButton(model:model,service:nil)
                            }
                            if !model.preferences, let release = model.flowUpdate {
                                let version = release.version + (release.preview ? " β" : "")
                                let label = L("Доступно обновление Flow \(version)", "Flow \(version) update available")
                                Button { model.showPreferences(tab:3) } label: {
                                    Image(systemName:"arrow.down.circle.fill")
                                        .font(.system(size:21,weight:.medium))
                                        .symbolRenderingMode(.palette).foregroundStyle(.white,Color.blue)
                                        .frame(width:30,height:30)
                                        .background(Color.blue.opacity(0.14),in:Circle())
                                        .contentShape(Circle())
                                }.buttonStyle(PressStyle()).disabled(model.busy || model.editing)
                                    .help(label).accessibilityLabel(Text(label))
                                    .accessibilityHint(Text(L("Открыть раздел «Версии»", "Open Versions")))
                                    .transition(reduce ? .opacity : .scale.combined(with:.opacity))
                            }
                        }.frame(height:36)
                        .animation(reduce ? nil : .smooth(duration:0.22),value:model.flowUpdate?.version)
                        if model.preferences {
                            SettingsBody(model:model).transition(.offset(y:8).combined(with:.opacity))
                        } else { overview.transition(.opacity) }
                    }.animation(reduce ? nil:.smooth(duration:0.22),value:model.preferences)
                    .transition(.offset(x:-40).combined(with:.opacity))
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .animation(reduce ? nil:.smooth(duration:0.24),value:model.page)
            .animation(reduce ? nil:.smooth(duration:0.24),value:model.showingShield)
            .animation(reduce ? nil:.smooth(duration:0.22),value:model.chatting)
            if !model.chatting {
            HStack {
                if model.busy { ProgressView().controlSize(.small); Text(L("Выполняю…", "Working…")) }
                else if model.preferences { Text("Flow \(Preferences.version)  ·  \(Preferences.hardware)") }
                else if model.page == nil {
                    Button(L("Настройки  ⌘,", "Settings  ⌘,")) { model.showPreferences() }.buttonStyle(PressStyle())
                    if !model.showingShield && !model.visibleServices.isEmpty { Text(L("·  Нажми на статус для проверки", "·  Click a status to run a check")).lineLimit(1) }
                }
                else { Text(model.interval == 0 ? L("Проверка вручную", "Manual checks") : L("Обновление статуса раз в \(model.interval) с", "Status updates every \(model.interval) s")) }
                Spacer()
                Button(L("Выйти из Flow", "Quit Flow")) { NSApp.terminate(nil) }.buttonStyle(PressStyle()).disabled(!model.canQuit)
            }.font(.system(size:11.5)).foregroundStyle(.secondary)
            }
        }.padding(.horizontal,17).padding(.top,15).padding(.bottom,14)
        .frame(width:panelSize.width,height:panelSize.height,alignment:.topLeading)
        .background { LensSurface() }
        .tint(accent)
        .overlay { HelpOverlay(presenter:model.help,model:model) }.clipShape(RoundedRectangle(cornerRadius:28,style:.continuous))
        .environment(\.locale,Locale(identifier:FlowLanguage.effective.rawValue))
        .alert("Flow",isPresented:Binding(get:{model.note != nil},set:{if !$0 { model.note = nil }})) { Button(L("Понятно", "OK")) { model.note = nil } } message: { Text(model.note ?? "") }
    }
    var overview: some View {
        VStack(alignment:.leading,spacing:9) {
            Card {
                if model.visibleServices.isEmpty {
                    VStack(spacing:9) {
                        Image(systemName:"square.grid.2x2").font(.title2).foregroundStyle(.secondary)
                        Text(L("Все сервисы скрыты", "All services are hidden")).font(.headline)
                        Button(L("Выбрать приложения", "Choose apps")) { model.showPreferences(tab:1) }
                    }.frame(maxWidth:.infinity).frame(height:148)
                }
                ForEach(model.visibleServices,id:\.self) { service in
                    if service != model.visibleServices.first { Divider().padding(.leading,56) }
                    HStack(spacing:0) {
                        Button { select(service) } label: {
                            HStack(spacing:10) {
                                Mark(item:service,active:model.values[service]?.state == .up)
                                VStack(alignment:.leading,spacing:2) {
                                    Text(service.rawValue).font(.system(size:14,weight:.semibold))
                                    Text(service.subtitle).font(.system(size:12)).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }.padding(.leading,13).frame(height:50).contentShape(Rectangle())
                        }.buttonStyle(PressStyle())
                        if model.values[service]?.observation == .notInstalled {
                            InstallButton(model:model,product:Product(service))
                        } else { StatusButton(model:model,service:service) }
                        Button { select(service) } label: {
                            Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                                .frame(width:29,height:50).contentShape(Rectangle())
                        }.buttonStyle(PressStyle()).accessibilityLabel(L("Настройки \(service.rawValue)", "\(service.rawValue) settings"))
                    }.background(hovered == service ? accent.opacity(0.06) : .clear)
                    .animation(reduce ? nil:.easeOut(duration:0.16),value:hovered)
                    .onHover { hovered = $0 ? service : nil }
                }
                Divider().padding(.leading,56)
                ShieldRow(shield:model.shield) {
                    model.shield.section = 0
                    model.shield.focusedSite = nil
                    model.showingShield = true
                }
                Divider().padding(.leading,56)
                RelayRow(desk:RelayDesk.shared)
            }.clipShape(RoundedRectangle(cornerRadius:18,style:.continuous))
            LoginOptions(model:model,full:false)
            AskBar(chat:model.chat,model:model)
        }
    }
    func select(_ service:Service) {
        if model.values[service]?.observation == .notInstalled { model.showPreferences(tab:1) }
        else { model.page = service }
    }
    @ViewBuilder func detail(_ page: Service,_ r: Reading) -> some View {
        VStack(alignment:.leading,spacing:11) {
            switch page {
            case .vpn:
                Card {
                    VStack(alignment:.leading,spacing:12) {
                        Text(r.info).font(.headline)
                        Text(L("Серверы, подписка и правила подключения настраиваются в Happ.", "Manage servers, subscriptions and connection rules in Happ.")).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        Button(L("Открыть Happ", "Open Happ")) { model.open(.vpn) }.buttonStyle(.borderedProminent).controlSize(.large)
                    }.padding(18)
                }
            case .tg: TGPane(model:model,r:r)
            case .zap: ZapPane(model:model)
            }
        }.disabled(model.busy)
    }
}

extension View {
    @ViewBuilder func flowScroll() -> some View {
        if #available(macOS 13.3, *) { scrollBounceBehavior(.basedOnSize) }
        else { self }
    }
}
