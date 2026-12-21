import SwiftUI

struct HelpText {
    let fact: String
    let explanation: String
    let steps: [String]
    init(_ fact: String, _ reason: String, _ steps: String...) {
        self.fact = fact
        self.explanation = reason
        self.steps = steps
    }
}
enum Observation: Equatable {
    case ordinary, notInstalled, noProfile, multipleProfiles, portTaken(Int), configMissing, missingService, missingList(String), noRoute
}

func helpFor(_ service: Service, _ value: Reading) -> HelpText {
    if value.observation == .notInstalled {
        return HelpText(value.info,L("Для работы нужен установленный клиент \(service.rawValue).", "The \(service.rawValue) app must be installed."),
                        L("Установи и один раз запусти \(service.rawValue).", "Install \(service.rawValue) and open it once."),
                        L("В настройках Flow открой «Приложения» и выбери файл .app через меню «…». Если сервис не нужен, скрой его.", "Go to Flow settings → Apps and use “…” to select the .app file. Hide any service you don’t use."))
    }
    if value.info.isEmpty {
        return HelpText(L("Flow проверяет состояние.", "Checking status."), L("Данные ещё не получены.", "Waiting for the first status update."), L("Подожди несколько секунд или повтори проверку.", "Wait a few seconds or retry."))
    }
    switch service {
    case .vpn:
        switch value.observation {
        case .noProfile:
            return HelpText(L("macOS не показывает профиль Happ.", "macOS shows no Happ profile."), L("Профиль мог ещё не создаться или его удалили.", "The profile may have been removed or never created."),
                            L("Открой Happ, выбери сервер подписки и нажми «Подключить».", "Open Happ, choose a subscription server and click Connect."),
                            L("Если macOS запросит разрешение на добавление VPN, проверь название приложения и подтверди. Вернись в Flow.", "If macOS asks to add a VPN profile, check the app name before confirming. Return to Flow."))
        case .multipleProfiles:
            return HelpText(L("В macOS найдено несколько профилей Happ.", "Multiple Happ profiles found."), L("Flow не может выбрать один профиль для отображения статуса.", "Flow can’t tell which profile to display."),
                            L("Выбери нужный сервер и подключись в самом Happ.", "Choose a server and connect in Happ."),
                            L("Открой Системные настройки → VPN. Если у Happ указано «Подключено», VPN включён, даже если Flow не смог выбрать профиль.", "Open System Settings → VPN. If Happ says Connected, your VPN is on even if Flow can’t pick a profile."))
        default: break
        }
        switch value.state {
        case .up:
            return HelpText(L("macOS показывает активное подключение Happ.", "macOS shows an active Happ connection."), L("Нажми «Проверить», чтобы узнать, открываются ли Apple и GitHub через VPN.", "Click Check to test whether Apple and GitHub open through your VPN."),
                            L("Если сайт не открывается, попробуй открыть другой сайт в Safari.", "If a site won’t load, try a second site in Safari."),
                            L("Попробуй другой сервер подписки и повтори проверку.", "Try another subscription server and repeat the check."))
        case .down:
            return HelpText(L("VPN-профиль Happ отключён.", "The Happ VPN profile is disconnected."), L("Так бывает после ручного отключения или разрыва связи. По одному статусу причину определить нельзя.", "This can happen after a manual disconnect or a dropped connection. The status alone cannot distinguish them."),
                            L("Если VPN нужен, нажми «Открыть Happ» и подключись к выбранному серверу.", "If you need the VPN, click Open Happ and connect to the desired server."),
                            L("Если подключение не удаётся, проверь интернет, срок подписки и другой сервер в Happ.", "If that fails, check internet access, subscription expiry and another server in Happ."))
        case .wait:
            return HelpText(value.info,L("macOS устанавливает или завершает соединение.", "macOS is connecting or disconnecting."),
                            L("Подожди несколько секунд и обнови статус.", "Wait a few seconds, then refresh."),
                            L("Если статус не меняется, открой Happ и проверь состояние подключения и выбранный сервер.", "If the status doesn’t change, check the connection and selected server in Happ."))
        default:
            return HelpText(value.info,L("Flow не получил однозначного ответа от macOS.", "Flow didn’t receive a clear status from macOS."),
                            L("Проверь подключение в Happ и в разделе VPN Системных настроек.", "Check the connection in Happ and System Settings → VPN."),
                            L("Вернись в Flow и обнови статус.", "Return to Flow and refresh the status."))
        }
    case .tg:
        switch value.observation {
        case .portTaken(let port):
            return HelpText(L("Другая программа заняла адрес прокси (порт \(port))", "Another app is using the proxy address (port \(port))"),
                L("Из-за этого TG WS Proxy не может принимать подключения.", "This prevents TG WS Proxy from accepting connections."),
                L("Если открыты две копии TG WS Proxy, закрой лишнюю. Оставь другие программы открытыми.", "If two copies of TG WS Proxy are open, quit the extra copy. Leave unrelated apps running."),
                L("Если ошибка осталась, открой TG WS Proxy → Настройки → MTProto. В поле «Порт» попробуй \(port == 1444 ? 1445 : 1444) и нажми «Сохранить».", "If it still fails, open TG WS Proxy → Settings → MTProto. Try \(port == 1444 ? 1445 : 1444) in Port and click Save."),
                L("Запусти прокси и нажми «Открыть в Telegram». Подтверди подключение и открой чат.", "Start the proxy, click Open in Telegram, confirm and open a chat."))
        case .configMissing:
            return HelpText(L("Flow не удалось прочитать настройки TG WS Proxy", "Flow couldn’t read the TG WS Proxy settings"),
                L("Так бывает до первого запуска приложения.", "This can happen before the first launch."),
                L("Открой TG WS Proxy. Если появится окно первого запуска, заверши настройку.", "Open TG WS Proxy and complete any first-time setup."),
                L("Вернись в Flow и повтори проверку. Если ошибка осталась, открой Настройки Flow → Версии и проверь обновления TG WS Proxy.", "Check again in Flow. If it still fails, go to Flow Settings → Updates and check for a TG WS Proxy update."))
        default: break
        }
        switch value.state {
        case .up:
            return HelpText(L("TG WS Proxy готов к подключению", "TG WS Proxy is ready"),
                L("Пока неизвестно, использует ли его Telegram.", "Flow hasn’t checked if Telegram is using it yet."),
                L("Открой чат в Telegram и нажми «Проверить» в Flow.", "Open a Telegram chat and click Check in Flow."))
        case .down:
            return HelpText(L("TG WS Proxy выключен", "TG WS Proxy is off"),
                L("Telegram не сможет подключиться через него.", "Telegram can’t use it right now."),
                L("Нажми «Запустить прокси». Подожди несколько секунд.", "Click Start proxy and wait a few seconds."),
                L("В Flow открой TG WS Proxy → «Открыть в Telegram». Подтверди подключение и открой чат.", "In Flow, choose TG WS Proxy → Open in Telegram. Confirm and open a chat."))
        default:
            return HelpText(L("TG WS Proxy пока не готов к подключению", "TG WS Proxy isn’t ready yet"),
                L("Приложение открыто, но Telegram пока не может к нему подключиться.", "The app is open but isn’t accepting connections yet."),
                L("Подожди несколько секунд и повтори проверку.", "Wait a few seconds and check again."),
                L("Если ошибка осталась, нажми «Перезапустить прокси». Затем открой Telegram и попробуй загрузить фото.", "If it still fails, click Restart proxy. Open Telegram and try loading a photo."))
        }
    case .zap:
        if value.state == .paused {
            return HelpText(L("ZapretMac на паузе из-за VPN", "ZapretMac is paused while the VPN is on"),
                L("Это нормально для ZapretMac.", "This is expected."),
                L("Пока пользуешься VPN, ничего делать не нужно.", "No action needed while using the VPN."),
                L("Когда отключишь VPN, подожди несколько секунд. Если ZapretMac не включится сам, открой его в Flow и нажми «Запустить».", "After you disconnect the VPN, wait a few seconds. If ZapretMac stays off, open its page in Flow and click Start."))
        }
        switch value.observation {
        case .missingService:
            return HelpText(L("Установка ZapretMac не завершена", "ZapretMac setup appears incomplete"),
                L("Flow не нашёл компонент, который запускает ZapretMac в фоне.", "Flow couldn’t find the component that runs ZapretMac in the background."),
                L("Открой ZapretMac. Нажми его значок в строке меню и выбери установку службы.", "Open ZapretMac. Click its menu bar icon and choose the option to install the service."),
                L("Если macOS попросит разрешение, убедись, что запрос от ZapretMac. После установки вернись в Flow и повтори проверку.", "If macOS asks for permission, check that the request is from ZapretMac. After setup, check again in Flow."))
        case .missingList(let name):
            return HelpText(L("ZapretMac не может прочитать список сайтов", "ZapretMac can’t read a website list"),
                L("Для запуска нужен файл \(name).", "The file \(name) is needed at startup."),
                L("Нажми «Открыть списки». Если файла \(name) нет и у тебя есть его копия, верни её в эту папку.", "Click Open lists. If \(name) is missing and you have a backup, put it back in this folder."),
                L("Если копии нет, обратись в поддержку ZapretMac и укажи имя файла. После восстановления запусти ZapretMac заново.", "Without a backup, contact ZapretMac support with the file name. Restart ZapretMac once it’s restored."))
        case .noRoute:
            return HelpText(L("Mac пока не подключён к сети", "Your Mac isn’t connected to a network yet"),
                L("После сна подключение может занять несколько секунд.", "Reconnecting after sleep can take a few seconds."),
                L("В строке меню нажми Wi-Fi и выбери свою сеть. Если используешь кабель, проверь, плотно ли он подключён.", "Click Wi-Fi in the menu bar and choose your network. If you use a cable, check that it’s plugged in."),
                L("Открой сайт в Safari. Когда он загрузится, повтори проверку в Flow.", "Open a website in Safari. When it loads, check again in Flow."))
        default: break
        }
        switch value.state {
        case .up:
            return HelpText(L("ZapretMac запущен", "ZapretMac is running"),
                L("Доступ к сайтам ещё не проверен.", "The sites haven’t been checked yet."),
                L("Нажми «Проверить», чтобы узнать, отвечают ли Discord и YouTube.", "Click Check to see if Discord and YouTube respond."))
        case .down:
            return HelpText(L("ZapretMac выключен", "ZapretMac is off"),
                L("Если ты выключил его сам, всё в порядке.", "This is fine if you turned it off intentionally."),
                L("Если нужен ZapretMac, открой его раздел в Flow и нажми «Запустить».", "To turn it on, open ZapretMac in Flow and click Start."),
                L("Подожди несколько секунд и открой YouTube или Discord.", "Wait a few seconds and open YouTube or Discord."))
        default:
            return HelpText(value.state == .error ? L("ZapretMac остановился при запуске","ZapretMac stopped during startup") : L("ZapretMac ещё не готов","ZapretMac isn’t ready yet"),
                L("Точную причину определить пока не удалось.", "Flow couldn’t identify the exact cause."),
                L("Открой любой сайт в Safari. Если он не загружается, подключись к другой сети Wi-Fi.", "Try a website in Safari. If it won’t load, connect to another Wi-Fi network."),
                L("Если интернет работает, открой ZapretMac в Flow и нажми «Запустить». Через несколько секунд повтори проверку.", "If the internet works, open ZapretMac in Flow and click Start. Wait a few seconds and check again."))
        }
    }
}

private typealias SwiftUIState<Value> = SwiftUI.State<Value>
extension Verdict {
    var color: Color {
        switch self { case .passed:return .green; case .failed:return .red; case .inactive:return .secondary }
    }
}
struct CheckButton: View {
    @ObservedObject var model: Model
    let service:Service?
    @Environment(\.accessibilityReduceMotion) var reduce
    var body:some View {
        let services = service.map{[$0]} ?? model.visibleServices
        let checking = services.contains{model.testing.contains($0)}
        let reports = services.compactMap{model.reports[$0]}
        let failed = services.filter{model.reports[$0]?.verdict == .failed}
        let passed = reports.filter{$0.verdict == .passed}.count
        let finished = reports.count == services.count
        let verdict:Verdict? = checking ? nil : !failed.isEmpty ? .failed : finished ? (passed == 0 ? .inactive:.passed) : nil
        let stroke = verdict?.color ?? (checking ? .blue:.clear)
        let title = checking ? L("Проверяю…", "Checking…") : !failed.isEmpty ? (service == nil ? L("Сбои · \(failed.count)", "Failed · \(failed.count)"):L("Ошибка", "Error")) : !finished ? L("Проверить", "Check") : service == nil ? (passed == 0 ? L("Нет активных", "None active"):L("Исправно · \(passed)", "Passed · \(passed)")) : reports.first?.label ?? L("Проверить", "Check")
        Button {
            if let bad = failed.first {
                model.helpService = bad
            } else { model.diagnose(services) }
        } label: {
            HStack(spacing:6) {
                if checking { ProgressView().controlSize(.mini) }
                else {
                    Image(systemName:verdict == .failed ? "exclamationmark.triangle.fill":verdict == .passed ? "checkmark.circle.fill":"arrow.clockwise")
                        .foregroundStyle(verdict?.color ?? .primary)
                }
                Text(title).lineLimit(1)
                if verdict == .failed { Image(systemName:"chevron.down").font(.caption2) }
            }.font(.system(size:12,weight:.semibold)).padding(.horizontal,10).frame(height:29)
            .background(.primary.opacity(0.075),in:RoundedRectangle(cornerRadius:13,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:13,style:.continuous).strokeBorder(stroke,lineWidth:1.4))
            .contentShape(RoundedRectangle(cornerRadius:13,style:.continuous))
        }.buttonStyle(PressStyle()).disabled(checking || model.busy)
        .animation(reduce ? nil:.smooth(duration:0.2),value:title)
        .help(verdict == .failed ? L("Посмотреть причину и способы исправления", "See the cause and how to fix it") : service?.scope ?? L("Проверить активные подключения. HTTPS-запросы к Apple, GitHub, Discord и YouTube, локальные соединения Telegram.", "Check active connections. HTTPS requests to Apple, GitHub, Discord and YouTube, local Telegram connections."))
    }
}
extension Service {
    var scope:String {
        switch self {
        case .tg: return L("Проверим, подключён ли Telegram через TG WS Proxy и были ли недавние сбои.", "Check whether Telegram is using TG WS Proxy and look for recent errors.")
        case .vpn: return L("Проверим, открываются ли Apple и GitHub через VPN.", "Check whether Apple and GitHub open through your VPN.")
        case .zap: return L("Проверим запуск ZapretMac и доступ к Discord и YouTube.", "Check whether ZapretMac is running and Discord and YouTube respond.")
        }
    }
}

struct StatusButton: View {
    @ObservedObject var model: Model
    let service: Service
    @SwiftUIState private var hover = false
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        let report = model.reports[service]
        let r = model.values[service] ?? Reading()
        let checking = model.testing.contains(service)
        let failed = report?.verdict == .failed || (report == nil && !checking && (r.state == .error || (r.observation != .ordinary && r.observation != .notInstalled)))
        let stroke = failed ? Color.red : report?.verdict.color ?? (hover ? .secondary:.clear)
        Button { model.helpService = service } label: {
            HStack(spacing:6) {
                if checking { ProgressView().controlSize(.mini) }
                else if failed { Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.red) }
                else { Circle().fill(Badge(value:r).color).frame(width:7,height:7) }
                Text(checking ? L("Проверяю…", "Checking…") : failed ? L("Ошибка", "Error") : r.label).font(.system(size:12,weight:.medium)).lineLimit(1)
            }.padding(.horizontal,10).frame(height:26)
            .background((failed ? Color.red:Badge(value:r).color).opacity(hover ? 0.23:0.14),in:RoundedRectangle(cornerRadius:10,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:10,style:.continuous).strokeBorder(stroke.opacity(0.8),lineWidth:1.1))
            .padding(.vertical,4).contentShape(Rectangle())
        }.buttonStyle(PressStyle()).onHover { hover = $0 }
        .animation(reduce ? nil:.smooth(duration:0.18),value:hover)
        .animation(reduce ? nil:.smooth(duration:0.21),value:checking)
        .help(report?.title ?? L("Посмотреть состояние и проверить подключение", "View status and test the connection"))
        .accessibilityLabel(L("\(service.rawValue), \(report?.title ?? r.label). Подробнее", "\(service.rawValue), \(report?.title ?? r.label). Details"))
    }
}
struct HelpOverlay: View {
    @ObservedObject var presenter: HelpPresenter
    let model: Model
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        ZStack {
            if let service = presenter.service {
                Color.black.opacity(0.24).contentShape(Rectangle()).onTapGesture { presenter.service = nil }.transition(.opacity)
                StatusHelp(model:model,service:service) { presenter.service = nil }
                    .background(.thickMaterial,in:RoundedRectangle(cornerRadius:22))
                    .overlay(RoundedRectangle(cornerRadius:22).strokeBorder(.primary.opacity(0.12)))
                    .shadow(color:.black.opacity(0.22),radius:16,y:5)
                    .transition(.scale(scale:0.93,anchor:.topTrailing).combined(with:.offset(y:9)).combined(with:.opacity))
                    .onExitCommand { presenter.service = nil }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .allowsHitTesting(presenter.service != nil)
        .animation(reduce ? nil:.snappy(duration:0.24),value:presenter.service)
    }
}
extension Recovery {
    var title:String {
        switch self {
        case .restartProxy: return L("Перезапустить прокси","Restart proxy")
        case .startProxy: return L("Запустить прокси","Start proxy")
        case .connectTelegram: return L("Открыть в Telegram","Open in Telegram")
        case .openHapp: return L("Открыть Happ","Open Happ")
        case .openProxy: return L("Открыть TG WS Proxy","Open TG WS Proxy")
        case .openZap: return L("Открыть ZapretMac","Open ZapretMac")
        case .proxyPanel: return L("К TG WS Proxy","Go to TG WS Proxy")
        case .zapPanel: return L("К ZapretMac","Go to ZapretMac")
        case .lists: return L("Открыть списки","Open lists")
        }
    }
    static func suggested(for service:Service, reading:Reading) -> Recovery? {
        guard reading.observation != .notInstalled, reading.state != .up, reading.state != .paused else { return nil }
        switch service {
        case .vpn: return .openHapp
        case .tg:
            if case .portTaken = reading.observation { return .proxyPanel }
            if reading.observation == .configMissing { return .openProxy }
            return reading.state == .down ? .startProxy : .restartProxy
        case .zap:
            if reading.observation == .missingService { return .openZap }
            if case .missingList = reading.observation { return .lists }
            return reading.observation == .noRoute ? nil : .zapPanel
        }
    }
    func perform(_ model:Model) {
        guard !model.busy, !model.editing else { return }
        model.helpService = nil
        switch self {
        case .restartProxy: model.restartProxy()
        case .startProxy, .openProxy: model.open(.tg)
        case .connectTelegram: model.proxyLink(copy:false)
        case .openHapp: model.open(.vpn)
        case .openZap: model.open(.zap)
        case .lists: model.showFile(zapPrefs.appendingPathComponent("lists"))
        case .proxyPanel,.zapPanel:
            model.chatting = false
            model.showingShield = false
            model.preferences = false
            model.page = self == .proxyPanel ? .tg : .zap
        }
    }
}

struct StatusHelp: View {
    @ObservedObject var model:Model
    let service:Service
    let close:()->Void
    @SwiftUIState private var measurements = false
    @Environment(\.accessibilityReduceMotion) var reduce
    var body:some View {
        let r = model.values[service] ?? Reading()
        let report = model.reports[service]
        let checking = model.testing.contains(service)
        let help = helpFor(service,r)
        let failed = report?.verdict == .failed
        let action = report?.recovery ?? Recovery.suggested(for:service,reading:r)
        VStack(alignment:.leading,spacing:11) {
            HStack(spacing:8) {
                ServiceIcon(service:service,active:r.state == .up).frame(width:27,height:27)
                Text(service.rawValue).font(.system(size:15,weight:.bold))
                Spacer()
                if failed {
                    Label(L("Сбой","Failed"),systemImage:"exclamationmark.triangle.fill")
                        .font(.caption.bold()).foregroundStyle(.red)
                } else if !checking && report?.verdict != .inactive { Badge(value:r) }
                Button(action:close) { Image(systemName:"xmark").font(.caption.bold()).frame(width:23,height:23).background(.primary.opacity(0.08),in:Circle()) }.buttonStyle(PressStyle()).accessibilityLabel(L("Закрыть", "Close"))
            }
            Divider()
            ViewThatFits(in:.vertical) {
                details(report,help,checking).fixedSize(horizontal:false,vertical:true)
                ScrollView { details(report,help,checking) }.frame(maxHeight:216)
            }.id(measurements)
            if report != nil {
                HStack {
                    Button(measurements ? (failed ? L("Как исправить","How to fix") : L("Назад","Back")) : L("Все измерения","All results")) {
                        measurements.toggle()
                    }.buttonStyle(.link)
                    Spacer()
                    if let report { Text(report.date,format:.dateTime.hour().minute().second()).monospacedDigit().foregroundStyle(.secondary) }
                }.font(.caption)
            }
            Divider()
            HStack(spacing:8) {
                if r.observation == .notInstalled {
                    Button(L("Указать приложение", "Locate app")) { close(); model.showPreferences(tab:1) }.buttonStyle(.borderedProminent)
                } else {
                    if !checking, let action {
                        Button(action.title) { action.perform(model) }.buttonStyle(.borderedProminent)
                            .disabled(model.busy || model.editing)
                    }
                    if report != nil {
                        Button(L("Повторить", "Retry")) { model.diagnose([service]) }.disabled(model.busy)
                    } else {
                        CheckButton(model:model,service:service)
                    }
                }
            }
        }.font(.system(size:12.5)).frame(width:342).padding(16)
        .animation(reduce ? nil:.smooth(duration:0.22),value:measurements)
        .animation(reduce ? nil:.smooth(duration:0.23),value:checking)
        .onChange(of:checking) { _ in measurements = false }
        .onChange(of:service) { _ in measurements = false }
        .onChange(of:report?.date) { _ in measurements = false }
    }
    func details(_ report:Report?,_ help:HelpText,_ checking:Bool) -> some View {
        VStack(alignment:.leading,spacing:9) {
            if checking {
                Text(L("Проверяем подключение…","Checking connection…")).font(.headline)
                Text(service.scope).foregroundStyle(.secondary)
            } else if let report {
                Text(report.title).font(.headline)
                if measurements {
                    ForEach(report.rows) { row in
                        HStack {
                            Image(systemName:row.pass == nil ? "minus.circle" : row.pass == true ? "checkmark.circle.fill":"xmark.circle.fill")
                                .foregroundStyle(row.pass == nil ? Color.secondary : row.pass == true ? .green:.red)
                            Text(row.name)
                            Spacer()
                            Text(row.detail).fontWeight(.medium).multilineTextAlignment(.trailing)
                        }
                    }
                } else { steps(report.remedy) }
            } else {
                Text(help.fact).font(.headline)
                Text(help.explanation).foregroundStyle(.secondary)
                steps(help.steps)
            }
        }.lineSpacing(1.5).frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true)
    }
    func steps(_ guide:[String]) -> some View {
        ForEach(guide.indices,id:\.self) { i in
            HStack(alignment:.top,spacing:7) {
                if guide.count > 1 {
                    Text("\(i+1)").font(.caption.bold()).frame(width:17,height:17).background(.primary.opacity(0.09),in:Circle())
                }
                Text(guide[i])
            }
        }
    }
}
