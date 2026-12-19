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
                            L("Проверь список VPN в Системных настройках macOS.", "Check the VPN list in System Settings."))
        default: break
        }
        switch value.state {
        case .up:
            return HelpText(L("macOS показывает активное подключение Happ.", "macOS shows an active Happ connection."), L("Чтобы проверить выход через туннель, запусти проверку HTTPS.", "Run the HTTPS check to test the tunnel."),
                            L("Если сайт не открывается, проверь другой сайт и правила маршрутизации в Happ.", "If a site won’t load, try a second site and check routing rules in Happ."),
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
            return HelpText(L("На порту \(port) уже есть другой процесс.", "Another process is using port \(port)."), L("TG WS Proxy не слушает этот порт. Два приложения могут пытаться использовать один адрес.", "TG WS Proxy isn’t listening here. Two apps may be trying to use the same address."),
                            L("Проверь, не запущена ли вторая копия прокси. Закрой лишнюю копию, если она есть.", "Check for a second copy of the proxy and close the duplicate if needed."),
                            L("При необходимости выбери свободный порт в Flow и укажи тот же порт в Telegram. Запусти прокси заново.", "Choose a free port in Flow and enter the same port in Telegram. Restart the proxy."))
        case .configMissing:
            return HelpText(L("Flow не смог прочитать порт прокси.", "Flow couldn’t read the proxy port."), L("Настройки TG WS Proxy отсутствуют, недоступны или имеют другой формат.", "The TG WS Proxy settings are missing, inaccessible or in an unexpected format."),
                            L("Открой TG WS Proxy и проверь порт в его настройках.", "Open TG WS Proxy and check the port in its settings."),
                            L("Сохрани настройки и запусти прокси. Сверь порт с настройками Telegram.", "Save and start the proxy. Compare the port with Telegram’s proxy settings."))
        default: break
        }
        switch value.state {
        case .up:
            return HelpText(L("TG WS Proxy принимает подключения на \(value.identifier).", "TG WS Proxy accepts connections on \(value.identifier)."), L("Нажми «Проверить», чтобы сверить соединения клиента и прокси.", "Click Check to compare client and proxy connections."),
                            L("Если Telegram не загружается, проверь, включён ли прокси MTProto в настройках Telegram.", "If Telegram won’t load, make sure the MTProto proxy is enabled in Telegram."),
                            L("Сверь адрес и порт с указанными выше. Если они совпадают, перезапусти TG WS Proxy.", "Compare the address and port with those above. If they match, restart TG WS Proxy."))
        case .down:
            return HelpText(value.info,L("TG WS Proxy может быть закрыт или ещё не запущен.", "TG WS Proxy may be closed or still starting."),
                            L("Если прокси нужен, нажми «Запустить прокси» в разделе TG WS Proxy.", "If you need the proxy, choose Start proxy in TG WS Proxy."),
                            L("Дождись статуса «Слушает порт» и сверь порт с настройками прокси в Telegram.", "Wait for Listening, then compare the port with Telegram’s proxy settings."))
        default:
            return HelpText(value.info,L("Прокси может ещё запускаться. Если статус не меняется, проверь настройки порта.", "The proxy may still be starting. If nothing changes, check the port settings."),
                            L("Обнови статус через несколько секунд.", "Refresh in a few seconds."),
                            L("Если порт так и не открылся, перезапусти TG WS Proxy и проверь его журнал через меню приложения.", "If the port stays closed, restart TG WS Proxy and open the logs from its menu."))
        }
    case .zap:
        if value.state == .paused {
            return HelpText(L("ZapretMac на паузе, пока активен VPN.", "ZapretMac is paused while the VPN is active."), L("VPN изменил сетевой маршрут. В такой ситуации ZapretMac может временно остановиться.", "The VPN changed the network route. ZapretMac may pause temporarily."),
                            L("Если пользуешься VPN, ничего делать не нужно.", "No action needed while you use the VPN."),
                            L("Когда отключишь VPN, подожди несколько секунд и обнови статус. Если появится «Сбой запуска», нажми на него для диагностики.", "After disconnecting the VPN, wait a few seconds and refresh. Click Startup failed for details if it appears."))
        }
        switch value.observation {
        case .missingService:
            return HelpText(L("Системная служба ZapretMac не установлена.", "The ZapretMac system service isn’t installed."), L("Flow не нашёл файл запуска службы. Одного приложения для обработки трафика недостаточно.", "Flow couldn’t find the launch file. ZapretMac needs its service to handle traffic."),
                            L("Открой ZapretMac и установи его службу через меню приложения.", "Open ZapretMac and install its service from the app menu."),
                            L("После установки вернись в Flow и обнови статус.", "Return to Flow and refresh."))
        case .missingList(let name):
            return HelpText(L("Не найден файл \(name).", "File \(name) is missing."),L("Служба проверяет наличие списков адресов при запуске. Без этого файла она может завершиться.", "The service checks address lists during startup. A missing file may cause it to exit."),
                            L("Нажми «Открыть списки» в разделе ZapretMac и проверь файл.", "Choose Open lists in ZapretMac and check for the file."),
                            L("Восстанови его из резервной копии или через ZapretMac. Затем перезапусти службу.", "Restore it from a backup or through ZapretMac, then restart the service."))
        case .noRoute:
            return HelpText(L("У Mac нет основного сетевого маршрута.", "No default route on this Mac."),L("Сеть может ещё подключаться после сна. Службе нужен доступный шлюз.", "The network may still be reconnecting after sleep. The service needs a gateway."),
                            L("Проверь подключение к Wi-Fi или Ethernet.", "Check Wi-Fi or Ethernet."),
                            L("Дождись появления интернета и обнови статус.", "Wait for internet access and refresh."))
        default: break
        }
        switch value.state {
        case .up:
            return HelpText(value.info,L("Служба работает локально. Доступность Discord и YouTube зависит также от сети, списков адресов и стратегии.", "The service is running locally. Access to Discord and YouTube also depends on the network, lists and strategy."),
                            L("Если сервис не открывается, проверь его адрес в списках ZapretMac.", "If a service won’t load, check its address in the ZapretMac lists."),
                            L("Если адрес есть, запомни текущую стратегию, выбери другую, сохрани и перезапусти службу.", "If present, note the current strategy, choose another one, save and restart the service."))
        case .down:
            return HelpText(value.info,L("Службу могли остановить вручную или отключить её автозапуск.", "The service or its automatic startup may have been turned off."),
                            L("Если хочешь включить ZapretMac, нажми «Запустить» в его разделе.", "To enable ZapretMac, click Start in its section."),
                            L("Подтверди действие в macOS и обнови статус через несколько секунд.", "Confirm the action in macOS and refresh in a few seconds."))
        case .error:
            return HelpText(value.info,L("Код завершения не указывает точную причину. Возможны смена сети или ошибка настроек службы.", "The exit code doesn’t reveal the exact cause. The network or settings may have changed."),
                            L("Проверь, что сеть подключена. После смены Wi-Fi подожди несколько секунд и обнови статус.", "Check your connection. After switching Wi-Fi networks, wait a few seconds and refresh."),
                            L("Если сбой повторяется, проверь последнюю рабочую стратегию в ZapretMac и перезапусти службу.", "If this persists, check the last working strategy and restart the service in ZapretMac."))
        default:
            return HelpText(value.info,L("Служба ещё запускается или не смогла создать виртуальный сетевой интерфейс.", "The service is still starting or couldn’t create its virtual interface."),
                            L("Подожди несколько секунд и обнови статус.", "Wait a few seconds, then refresh."),
                            L("Если интерфейс не появился, проверь подключение к сети и перезапусти службу в разделе ZapretMac.", "If the interface doesn’t appear, check the network and restart the service in ZapretMac."))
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
    var onError:(() -> Void)? = nil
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
                if let onError { onError() } else { model.helpService = bad }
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
        .help(verdict == .failed ? L("Посмотреть причину и способы исправления", "See the cause and how to fix it") : service?.scope ?? L("Проверить активные подключения. HTTPS-запросы к Apple, Discord и YouTube, локальные соединения Telegram.", "Check active connections. HTTPS requests to Apple, Discord and YouTube, local Telegram connections."))
    }
}
extension Service {
    var scope:String {
        switch self {
        case .tg: return L("Сверим порт с настройками, соединения Telegram с прокси, внешние подключения и последние ошибки в журнале.", "Compare the configured port, Telegram connections, outbound sessions and recent log errors.")
        case .vpn: return L("Проверим интерфейс Happ и отправим через него HTTPS-запрос к Apple.", "Check the Happ interface and send an HTTPS request to Apple through it.")
        case .zap: return L("Проверим службу, списки и интерфейс utun50. Если служба активна, запросим по HTTPS шлюз Discord и контрольный адрес YouTube.", "Check the service, lists and utun50. When active, test the Discord gateway and a YouTube endpoint over HTTPS.")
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
struct StatusHelp: View {
    @ObservedObject var model:Model
    let service:Service
    let close:()->Void
    @SwiftUIState var expanded = false
    @Environment(\.accessibilityReduceMotion) var reduce
    var body:some View {
        let r = model.values[service] ?? Reading()
        let report = model.reports[service]
        let checking = model.testing.contains(service)
        let help = helpFor(service,r)
        VStack(alignment:.leading,spacing:11) {
            HStack(spacing:8) {
                ServiceIcon(service:service,active:r.state == .up).frame(width:27,height:27)
                Text(service.rawValue).font(.system(size:15,weight:.bold))
                Spacer()
                Badge(value:r)
                Button(action:close) { Image(systemName:"xmark").font(.caption.bold()).frame(width:23,height:23).background(.primary.opacity(0.08),in:Circle()) }.buttonStyle(PressStyle()).accessibilityLabel(L("Закрыть", "Close"))
            }
            Divider()
            ViewThatFits(in:.vertical) {
                details(report,r,help,checking).fixedSize(horizontal:false,vertical:true)
                ScrollView { details(report,r,help,checking) }.frame(maxHeight:228)
            }
            Divider()
            HStack(spacing:9) {
                if r.observation == .notInstalled {
                    Button(L("Указать приложение", "Locate app")) { close(); model.showPreferences(tab:1) }.buttonStyle(.borderedProminent)
                } else { CheckButton(model:model,service:service) { expanded.toggle() } }
                if let report {
                    if report.verdict == .failed {
                        Button(L("Повторить", "Retry")) { model.diagnose([service]) }.disabled(model.busy)
                    }
                    Spacer(minLength:0)
                    Text(report.date,format:.dateTime.hour().minute().second()).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }.font(.system(size:12.5)).frame(width:342).padding(16)
        .animation(reduce ? nil:.smooth(duration:0.22),value:expanded)
        .animation(reduce ? nil:.smooth(duration:0.23),value:checking)
        .onChange(of:checking) { active in if active { expanded = false } }
        .onAppear { expanded = report?.verdict == .failed }
        .onChange(of:service) { _ in expanded = report?.verdict == .failed }
    }
    func details(_ report:Report?,_ r:Reading,_ help:HelpText,_ checking:Bool) -> some View {
        VStack(alignment:.leading,spacing:9) {
            if let report {
                Text(report.title).font(.headline)
                if report.verdict == .failed && expanded {
                    VStack(alignment:.leading,spacing:8) {
                        ForEach(report.rows.filter{$0.pass == false}) { row in
                            Label(row.name+" · "+row.detail,systemImage:"exclamationmark.circle").foregroundStyle(.red)
                        }
                        steps(report.remedy)
                        HStack {
                            Button(service == .vpn ? L("Открыть Happ", "Open Happ"):L("К настройкам", "Settings")) {
                                close()
                                if service == .vpn { model.open(.vpn) } else { model.page = service }
                            }
                            Spacer()
                            Button(L("Все измерения", "All results")) { expanded = false }
                        }.controlSize(.small)
                    }.transition(.offset(y:10).combined(with:.opacity))
                } else {
                    ForEach(report.rows) { row in
                        HStack {
                            Image(systemName:row.pass == nil ? "minus.circle" : row.pass == true ? "checkmark.circle.fill":"xmark.circle.fill")
                                .foregroundStyle(row.pass == nil ? Color.secondary : row.pass == true ? .green:.red)
                            Text(row.name)
                            Spacer()
                            Text(row.detail).fontWeight(.medium).multilineTextAlignment(.trailing)
                        }
                    }
                    if report.verdict == .failed {
                        Button(L("Как исправить ›", "How to fix ›")) { expanded = true }.buttonStyle(.link)
                    } else if let message = report.remedy.first { Text(message).foregroundStyle(.secondary) }
                }
            } else {
                Text(checking ? L("Проверяем подключение…", "Checking connection…") : r.state == .up && service == .tg ? L("Прокси слушает ", "Proxy listening on ") + r.identifier : r.state == .up ? r.info : help.fact).font(.headline)
                if !checking && r.state != .up {
                    Text(help.explanation).foregroundStyle(.secondary)
                    steps(help.steps)
                } else { Text(service.scope).foregroundStyle(.secondary) }
            }
        }.lineSpacing(1.5).frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true)
    }
    func steps(_ guide:[String]) -> some View {
        ForEach(guide.indices,id:\.self) { i in
            HStack(alignment:.top,spacing:7) {
                Text("\(i+1)").font(.caption.bold()).frame(width:17,height:17).background(.primary.opacity(0.09),in:Circle())
                Text(guide[i])
            }
        }
    }
}
