import SwiftUI
import ServiceManagement
import SystemConfiguration

enum RelayState:Equatable {
    case off, permission, starting, bypassed, outage, idle, answering(SecureResolver)
    var requested:Bool { self != .off }
    var badge:Reading? {
        switch self {
        case .off:return nil
        case .permission:return Reading(.wait,L("Нужен доступ","Allow in Settings"),"")
        case .starting:return Reading(.wait,L("Жду службу","Waiting"),"")
        case .bypassed:return Reading(.error,L("Проверь DNS","Check DNS"),"")
        case .outage:return Reading(.error,L("Сбой DNS","DNS failed"),"")
        case .idle:return Reading(.unknown,L("Служба готова","Relay ready"),"")
        case .answering(let provider):return Reading(.up,provider.rawValue,"")
        }
    }
    var detail:String {
        switch self {
        case .off:return L("После включения Flow будет получать адреса сайтов по HTTPS для приложений с системным DNS. Если один сервис не ответит, Flow попробует следующий.","Once enabled, Flow uses HTTPS for apps that use system DNS. If one provider fails, Flow tries the next.")
        case .permission:return L("macOS ждёт разрешения. В «Объектах входа и расширениях» разреши Flow работать в фоне и вернись сюда.","Allow Flow in the background under Login Items & Extensions, then return here.")
        case .starting:return L("Служба пока не отвечает. Проверь разрешение на работу в фоне. Если не помогло, выключи автозащиту, перенеси Flow в «Программы» и включи снова.","Waiting for the service. Check background permissions. If needed, turn this off, move Flow to Applications, then enable it again.")
        case .bypassed:return L("Проверочный запрос macOS не дошёл до Flow. Проверь DNS-профили и настройки VPN. Пока защита не подтверждена.","The system lookup did not reach Flow. Check DNS profiles and VPN settings. Protection is unconfirmed.")
        case .outage:return L("Ни один DNS-сервис не ответил на последний запрос. Проверь Wi-Fi. Чтобы вернуть прежний DNS, выключи автозащиту.","All providers failed the last lookup. Check Wi-Fi. Turn off automatic protection to restore previous DNS settings.")
        case .idle:return L("Проверочный запрос macOS дошёл до Flow. Открой сайт или нажми «Проверить», чтобы проверить внешнюю связь.","The system sent the probe to Flow. Open a website or press Check to test external connectivity.")
        case .answering(let provider):
            return L("Последний ответ получен через "+provider.rawValue+".","Last reply via "+provider.rawValue+".") +
                (provider == .quad9 ? "" : L(" Сейчас используется резервный сервис."," Using a backup provider."))
        }
    }
    static func probe() -> Self {
        guard let dns = SCDynamicStoreCopyValue(nil,RelayConfig.key as CFString) as? [String:Any],
              dns["ServerAddresses"] as? [String] == ["127.0.0.1"], dns["ServerPort"] as? Int != nil else { return .starting }
        // A unique, reserved test name cannot be satisfied by a previously cached answer.
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var list:UnsafeMutablePointer<addrinfo>?
        let host = UUID().uuidString+"."+RelayConfig.suffix+"."
        guard getaddrinfo(host,nil,&hints,&list) == 0, let first = list else { return .bypassed }
        defer { freeaddrinfo(first) }
        guard let ip = first.pointee.ai_addr?.withMemoryRebound(to:sockaddr_in.self,capacity:1,{$0.pointee.sin_addr.s_addr}) else { return .bypassed }
        let value = UInt32(bigEndian:ip)
        guard value >> 8 == 0x7f2a13 else { return .bypassed }
        switch value & 255 {
        case 1:return .answering(.quad9)
        case 2:return .answering(.cloudflare)
        case 3:return .answering(.google)
        case 4:return .outage
        case 5:return .idle
        default:return .bypassed
        }
    }
}

extension FlowShield {
    private var service:SMAppService { .daemon(plistName:RelayConfig.plist) }
    func refreshRelay() {
        guard !changingRelay, !CommandLine.arguments.contains("--preview") else { return }
        let state = service.status
        guard state == .enabled else {
            relayProbe?.cancel()
            relayProbe = nil
            relay = state == .requiresApproval ? .permission : .off
            return
        }
        guard relayProbe == nil else { return }
        if !relay.requested || relay == .permission { relay = .starting }
        relayProbe = Task { @MainActor in
            let status = await Task.detached(priority:.utility) { RelayState.probe() }.value
            guard !Task.isCancelled else { return }
            if relay != status && relay != .starting {
                record(L("Автозащита DNS","DNS protection"),status.detail,status.badge?.state == .up ? true:nil)
            }
            relay = status
            relayProbe = nil
        }
    }
    @MainActor func changeRelay(_ enable:Bool) {
        guard !changingRelay, enable != relay.requested, !CommandLine.arguments.contains("--preview") else { return }
        let retry = enable ? result?.failures.filter { $0.canRecover }.map(\.target) ?? [] : []
        changingRelay = true
        relayError = nil
        relayProbe?.cancel()
        relayProbe = nil
        reset()
        Task {
            do {
                if enable { try service.register() }
                else { try await service.unregister() }
            } catch {
                let reason = (error as NSError).localizedDescription
                relayError = (enable
                    ? L("macOS не запустила службу. Проверь разрешение в «Объектах входа». Если Flow уже в «Программах», попробуй DNS-профиль ниже.","macOS could not start the service. Check Login Items. If Flow is already in Applications, try the DNS profile below.")
                    : L("Не удалось снять регистрацию. Отключи Flow в фоновых объектах macOS и повтори попытку.","Unable to unregister. Disable Flow in background items and retry."))+" "+reason
            }
            changingRelay = false
            schedule(soon:true)
            refreshRelay()
            if enable && relayError == nil && service.status == .enabled && !retry.isEmpty &&
                canVerifyRelay && !savingData && online == true && !checking && !verifying {
                verifyAccess(retry,delays:[3,3,6,12])
            }
            if enable && relay == .permission { SMAppService.openSystemSettingsLoginItems() }
        }
    }
}

private typealias RelayViewState<Value> = SwiftUI.State<Value>
struct RelayCard:View {
    @ObservedObject var shield:FlowShield
    @RelayViewState private var confirming = false
    var body:some View {
        Card {
            VStack(alignment:.leading,spacing:8) {
                Toggle(isOn:Binding(get:{shield.relay.requested},set:{ enable in
                    if enable { confirming = true } else { shield.changeRelay(false) }
                })) {
                    Label(L("Автозащита DNS","Automatic DNS protection"),systemImage:"shield.checkered").font(.headline)
                }.toggleStyle(FlowSwitch()).disabled(shield.changingRelay)
                HStack {
                    Text("Quad9 → Cloudflare → Google").font(.callout.weight(.medium))
                    Spacer(minLength:0)
                    if shield.changingRelay { ProgressView().controlSize(.small) }
                    else if let badge = shield.relay.badge { Badge(value:badge) }
                }
                Text(shield.relay.detail).fixedSize(horizontal:false,vertical:true)
                if let error = shield.relayError {
                    Text(error).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
                }
                if shield.relay == .permission || shield.relay == .starting || shield.relayError != nil {
                    Button(L("Открыть объекты входа","Open Login Items")) { SMAppService.openSystemSettingsLoginItems() }
                }
            }.font(.callout).padding(12).frame(maxWidth:.infinity,alignment:.leading)
        }
        .alert(L("Включить автозащиту DNS?","Enable automatic DNS protection?"),isPresented:$confirming) {
            Button(L("Включить","Enable")) { shield.changeRelay(true) }
            Button(L("Отмена","Cancel"),role:.cancel) {}
        } message:{
            Text(L("Служба работает для всего Mac даже после выхода из Flow. Имена сайтов отправляются по HTTPS в Quad9, при сбое — в Cloudflare или Google. macOS попросит разрешение на фоновую работу. Выключить службу можно здесь. Если установлен профиль Flow DNS, сначала удали его. После запуска Flow перепроверит сайты с выявленным сбоем DNS до четырёх раз.",
                   "The service runs for the whole Mac even after Flow quits. Hostnames go over HTTPS to Quad9, with Cloudflare and Google as backups. macOS requires background approval. Turn it off here. Remove any Flow DNS profile first. After activation Flow may retry affected sites up to four times."))
        }
    }
}
