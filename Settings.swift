import SwiftUI
import ServiceManagement
import ApplicationServices
import UniformTypeIdentifiers

private typealias LocalState<Value> = SwiftUI.State<Value>

enum FlowLanguage:String {
    case system, ru, en
    static let key = "flowLanguage"
    static var saved:Self { Self(rawValue:UserDefaults.standard.string(forKey:key) ?? "") ?? .system }
    static func resolve(_ selection:Self,preferred:[String]) -> Self {
        guard selection == .system else { return selection }
        return preferred.first?.lowercased().prefix(2) == "ru" ? .ru:.en
    }
    private static let lock = NSLock()
    private static var current = resolve(saved,preferred:Locale.preferredLanguages)
    static var effective:Self {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}

func L(_ ru:String,_ en:String) -> String {
    FlowLanguage.effective == .ru ? ru:en
}

enum Preferences {
    static let intervals = [5, 15, 30, 60, 0]
    static func interval(_ value:Int?) -> Int {
        guard let value, intervals.contains(value) else { return 5 }
        return value
    }
    static var version:String {
        Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "—"
    }
    static var hardware:String {
        #if arch(arm64)
        return "Apple Silicon"
        #else
        return "Intel"
        #endif
    }
}

extension Service {
    var locationKey:String { "appLocation." + id }
    var customLocation:URL? {
        guard let path = UserDefaults.standard.string(forKey:locationKey) else { return nil }
        return URL(fileURLWithPath:path)
    }
    func matches(_ url:URL) -> Bool {
        guard !url.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" || $0.hasPrefix(".flow-update-") || $0.hasPrefix("flow-mount-") }),
              url.pathExtension.lowercased() == "app",
              let bundle = Bundle(url:url), bundle.bundleIdentifier == id,
              let exe = bundle.executableURL else { return false }
        return fm.isExecutableFile(atPath:exe.path)
    }
}

extension Model {
    var visibleServices:[Service] { Service.allCases.filter { !hidden.contains($0.id) } }
    func include(_ service:Service, _ on:Bool) {
        var ids = hidden
        if on { ids.remove(service.id) } else { ids.insert(service.id) }
        chat.clear()
        hidden = ids
        clearChecks()
        refresh()
    }
    func setApplication(_ service:Service, url:URL?) {
        if let url {
            guard service.matches(url) else {
                note = L("Выбери приложение \(service.rawValue). Идентификатор или исполняемый файл не совпадает.", "Select \(service.rawValue). The app identifier or executable didn’t match.")
                return
            }
            UserDefaults.standard.set(url.path,forKey:service.locationKey)
        } else {
            UserDefaults.standard.removeObject(forKey:service.locationKey)
        }
        clearChecks()
        chat.clear()
        locationsChanged += 1
        refresh()
    }
    func chooseApplication(_ service:Service) {
        guard let panel = NSApp.windows.first(where:{ $0 is FlowWindow && $0.isVisible }) else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.applicationBundle]
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.directoryURL = service.url?.deletingLastPathComponent() ?? URL(fileURLWithPath:"/Applications")
        picker.message = L("Выбери установленное приложение \(service.rawValue)", "Select the installed \(service.rawValue) application")
        picker.prompt = L("Выбрать", "Choose")
        picker.beginSheetModal(for:panel) { [weak self] response in
            guard response == .OK, let url = picker.url else { return }
            self?.setApplication(service,url:url)
        }
    }
    func showPreferences(tab:Int = 0) {
        guard !busy, !editing else { return }
        helpService = nil
        page = nil
        showingShield = false
        chatting = false
        settingsTab = tab
        preferences = true
        refresh()
    }
}

struct FlowLogo: View {
    @ObservedObject var model:Model
    @LocalState private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body:some View {
        let gear = hover || model.preferences
        Button {
            if model.preferences { model.preferences = false }
            else { model.showPreferences() }
        } label: {
            ZStack {
                Image(systemName:"point.3.connected.trianglepath.dotted")
                    .font(.system(size:16,weight:.semibold))
                    .rotationEffect(.degrees(!reduce && gear ? 110:0))
                    .scaleEffect(!reduce && gear ? 0.38:1).opacity(gear ? 0:1)
                Image(systemName:"gearshape.fill")
                    .font(.system(size:18,weight:.medium))
                    .rotationEffect(.degrees(!reduce && !gear ? -135:0))
                    .scaleEffect(!reduce && !gear ? 0.38:1).opacity(gear ? 1:0)
            }.foregroundStyle(.white).frame(width:33,height:33)
            .background(accent.gradient,in:RoundedRectangle(cornerRadius:10,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(.white.opacity(gear ? 0.26:0.06),lineWidth:0.8))
            .contentShape(Rectangle())
            .animation(reduce ? nil:.spring(response:0.34,dampingFraction:0.79),value:gear)
        }.buttonStyle(PressStyle())
        .onHover { hover = $0 }
        .help(model.preferences ? L("Вернуться к подключениям", "Back to connections") : L("Настройки Flow  ⌘,", "Flow settings  ⌘,"))
        .accessibilityLabel(model.preferences ? L("Вернуться к подключениям", "Back to connections") : L("Настройки Flow", "Flow settings"))
    }
}

struct LoginOptions:View {
    @ObservedObject var model:Model
    let full:Bool
    var body:some View {
        Card {
            if !full {
                HStack(spacing:14) {
                    if model.login == .requiresApproval {
                        Button(L("Разрешить запуск","Allow login")) { SMAppService.openSystemSettingsLoginItems() }
                            .frame(maxWidth:.infinity)
                    } else {
                        Toggle(L("При входе","At login"),isOn:Binding(get:{model.login == .enabled},set:model.toggleLogin))
                            .help(L("Запускать Flow при входе в macOS","Launch Flow at login"))
                    }
                    Divider().frame(height:19)
                    Toggle(L("После сна","After sleep"),isOn:$model.wake)
                        .help(L("Показывать панель после сна","Show panel after waking"))
                }.frame(height:39).padding(.horizontal,13)
            } else {
                if model.login == .requiresApproval {
                    Button(L("Разрешить запуск при входе в настройках macOS", "Allow launch at login in System Settings")) { SMAppService.openSystemSettingsLoginItems() }.frame(height:36).padding(.horizontal,13)
                } else {
                    Toggle(isOn:Binding(get:{model.login == .enabled},set:model.toggleLogin)) {
                        Text(L("Запускать Flow при входе в macOS", "Launch Flow at login")).frame(maxWidth:.infinity,alignment:.leading)
                    }.frame(height:36).padding(.horizontal,13)
                }
                Divider().padding(.leading,13)
                Toggle(L("Открывать панель при запуске", "Show panel on launch"),isOn:$model.showOnLaunch).frame(height:36).padding(.horizontal,13)
                Divider().padding(.leading,13)
                Toggle(isOn:$model.wake) {
                    VStack(alignment:.leading,spacing:3) {
                        Text(L("Показывать панель после сна", "Show panel after waking"))
                        Text(L("Подключения останутся без изменений.", "Connections will stay as they are.")).font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.frame(height:46).padding(.horizontal,13)
            }
        }.toggleStyle(FlowSwitch()).font(.system(size:13))
    }
}

// A large NSSegmentedControl can request four times the widest translated
// label, pushing the entire settings stack past the panel's trailing edge.
struct FlowTabs: View {
    let labels:[String]
    @Binding var selection: Int
    @Namespace private var indicator

    var body: some View {
        HStack(spacing:0) {
            ForEach(labels.indices,id:\.self) { index in
                let selected = index == selection
                Button {
                    selection = index
                } label: {
                    Text(labels[index])
                        .font(.system(size:13,weight:.medium))
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .padding(.horizontal,4)
                        .frame(minWidth:0,maxWidth:.infinity)
                        .frame(height:28)
                        .background {
                            if selected {
                                Capsule().fill(accent).matchedGeometryEffect(id:"tab",in:indicator)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background(.primary.opacity(0.085),in:Capsule())
        .accessibilityElement(children:.contain)
        .accessibilityLabel(L("Раздел","Section"))
        .onMoveCommand { direction in
            switch direction {
            case .left: selection = max(0,selection-1)
            case .right: selection = min(labels.count-1,selection+1)
            default: break
            }
        }
    }
}

struct SettingsBody:View {
    @ObservedObject var model:Model
    @Environment(\.accessibilityReduceMotion) private var reduce
    @LocalState private var trusted = AXIsProcessTrusted()
    var body:some View {
        VStack(alignment:.leading,spacing:11) {
            FlowTabs(labels:[L("Запуск","Startup"),L("Приложения","Apps"),L("Доступ","Access"),L("Версии","Updates")],
                     selection:$model.settingsTab)
            ScrollView(.vertical) {
                VStack(alignment:.leading,spacing:10) {
                    switch model.settingsTab {
                    case 1: applications
                    case 2: access
                    case 3: UpdatesPane(model:model)
                    default: general
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,1).padding(.vertical,2)
            }.flowScroll().id(model.settingsTab).transition(.opacity.combined(with:.offset(y:5)))
        }
        .frame(minWidth:0,maxWidth:.infinity,alignment:.topLeading)
        .animation(reduce ? nil:.smooth(duration:0.2),value:model.settingsTab)
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            trusted = AXIsProcessTrusted()
            model.refresh()
        }
    }
    var general:some View {
        Group {
            LoginOptions(model:model,full:true)
            Card {
                HStack {
                    Text(L("Обновлять статусы", "Update status"))
                    Spacer()
                    Picker(L("Обновлять статусы", "Update status"),selection:$model.interval) {
                        ForEach(Preferences.intervals,id:\.self) { n in
                            Text(n == 0 ? L("Вручную", "Manually") : L("Раз в \(n) с", "Every \(n) s")).tag(n)
                        }
                    }.labelsHidden().fixedSize()
                }.padding(.horizontal,12).frame(height:35)
                Divider().padding(.leading,12)
                HStack {
                    Text(L("Язык Flow","Flow language"))
                    Spacer()
                    Picker(L("Язык Flow","Flow language"),selection:$model.language) {
                        Text(L("Как в macOS","Match macOS")).tag(FlowLanguage.system)
                        Text("Русский").tag(FlowLanguage.ru)
                        Text("English").tag(FlowLanguage.en)
                    }.labelsHidden().fixedSize()
                }.padding(.horizontal,12).frame(height:35)
            }
            Text(L("Flow обновляет статусы, пока открыта панель. Расписание проверок сайтов доступно в Flow Shield.", "Flow refreshes local status while the panel is open. Schedule website checks in Flow Shield.")).font(.caption).foregroundStyle(.secondary).padding(.horizontal,4)
        }
    }
    var applications:some View {
        Group {
            Card {
                ForEach(Service.allCases,id:\.self) { service in
                    if service != .vpn { Divider().padding(.leading,51) }
                    appRow(service)
                }
            }
            Text(L("Скрытые сервисы не участвуют в проверках. Нажми «…», чтобы выбрать приложение или вернуть автопоиск.", "Hidden services are excluded from checks. Click “…” to choose an app or restore automatic detection.")).font(.caption).foregroundStyle(.secondary).padding(.horizontal,4)
        }
    }
    func appRow(_ service:Service) -> some View {
        let url = service.url
        let selected = service.customLocation
        let version = model.versions[Product(service)]?.current ?? (service == .tg ? "" : url.flatMap{ Product.metadata($0)?["CFBundleShortVersionString"] as? String } ?? "")
        let found = selected == nil || selected != url ? L("Автопоиск", "Automatic") : L("Выбрано вручную", "Selected manually")
        let status = url == nil ? (selected == nil ? L("Не найдено", "Not found") : L("Файл перемещён", "File moved")) : [found,version].filter{!$0.isEmpty}.joined(separator:" · ")
        return HStack(spacing:10) {
            ServiceIcon(service:service).frame(width:27,height:27)
            VStack(alignment:.leading,spacing:2) {
                Text(service.rawValue).font(.system(size:13,weight:.semibold))
                Text(status).font(.caption).foregroundStyle(url == nil ? Color.orange:.secondary).lineLimit(1)
            }.help(url?.path ?? selected?.path ?? L("Укажи файл .app", "Select an .app file"))
            Spacer(minLength:0)
            Menu {
                Button(L("Выбрать приложение…", "Choose application…")) { model.chooseApplication(service) }
                Button(L("Вернуть автопоиск", "Restore automatic detection")) { model.setApplication(service,url:nil) }.disabled(selected == nil)
                Divider()
                Button(L("Открыть \(service.rawValue)", "Open \(service.rawValue)")) { model.open(service) }.disabled(url == nil)
                Button(L("Показать в Finder", "Show in Finder")) { if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) } }.disabled(url == nil)
            } label: {
                Image(systemName:"ellipsis.circle").font(.system(size:16)).frame(width:24,height:26)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("Путь к \(service.rawValue)", "Path to \(service.rawValue)"))
            Toggle(isOn:Binding(get:{!model.hidden.contains(service.id)},set:{model.include(service,$0)})) { EmptyView() }
                .toggleStyle(FlowSwitch()).frame(width:44).accessibilityLabel(L("Показывать \(service.rawValue)", "Show \(service.rawValue)"))
        }.frame(height:53).padding(.horizontal,12)
    }
    var access:some View {
        Group {
            Card {
                VStack(alignment:.leading,spacing:8) {
                    HStack {
                        Label(L("Универсальный доступ", "Accessibility"),systemImage:"accessibility").font(.headline)
                        Spacer()
                        Text(trusted ? L("Разрешён", "Allowed"):L("Не выдан", "Not granted")).font(.caption).foregroundStyle(trusted ? Color.green:.secondary)
                    }
                    Text(L("Нужен только для «Теста стратегий» и «Оригинальных настроек» через меню других приложений.", "Only needed to run Test strategies and Original settings from the other apps’ menus.")).font(.system(size:12)).foregroundStyle(.secondary)
                    Button(L("Открыть настройки macOS", "Open System Settings")) {
                        if !trusted {
                            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                            _ = AXIsProcessTrustedWithOptions([key:true] as CFDictionary)
                        }
                        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }.controlSize(.small)
                }.frame(maxWidth:.infinity,alignment:.leading).padding(12)
            }
            Card {
                ActionRow("person.badge.key",L("Объекты входа macOS", "Login Items")) { SMAppService.openSystemSettingsLoginItems() }
                Divider().padding(.leading,42)
                ActionRow("folder",L("Показать Flow в Finder", "Show Flow in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
            }
            Text("© 2026 1chosethis").font(.caption).foregroundStyle(.secondary).padding(.horizontal,4)
            Text(L("Flow лучше хранить в «Программах». При управлении службой ZapretMac macOS может запросить пароль администратора.", "Keep Flow in Applications. macOS may ask for an administrator password to manage the ZapretMac service.")).font(.caption).foregroundStyle(.secondary).padding(.horizontal,4)
        }
    }
}
