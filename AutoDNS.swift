import SwiftUI
import ServiceManagement
import SystemConfiguration
import Network

enum RelayState:Equatable {
    case off, permission, starting, scopeMismatch, bypassed, outage, idle, answering(SecureResolver)
    var requested:Bool { self != .off }
    var markerReady:Bool {
        switch self { case .idle,.answering,.outage:return true; default:return false }
    }
    var badge:Reading? {
        switch self {
        case .off:return nil
        case .permission:return Reading(.wait,L("Нужен доступ","Allow in Settings"),"")
        case .starting:return Reading(.wait,L("Жду службу","Waiting"),"")
        case .scopeMismatch:return Reading(.error,L("Проверь область DNS","Check DNS scope"),"")
        case .bypassed:return Reading(.error,L("Проверь DNS","Check DNS"),"")
        case .outage:return Reading(.error,L("Сбой DNS","DNS failed"),"")
        case .idle:return Reading(.unknown,L("Служба готова","Relay ready"),"")
        case .answering(let provider):return Reading(.up,provider.rawValue,"")
        }
    }
    var detail:String {
        switch self {
        case .off:return L("Flow защищает только DNS-зоны Apple, YouTube, Discord и GitHub. Остальные адреса остаются у DNS macOS.","Flow protects only the Apple, YouTube, Discord and GitHub DNS zones. Other names stay with macOS DNS.")
        case .permission:return L("macOS ждёт разрешения. В «Объектах входа и расширениях» разреши Flow работать в фоне и вернись сюда.","Allow Flow in the background under Login Items & Extensions, then return here.")
        case .starting:return L("Служба пока не отвечает. Проверь разрешение на работу в фоне. Если не помогло, выключи автозащиту, перенеси Flow в «Программы» и включи снова.","Waiting for the service. Check background permissions. If needed, turn this off, move Flow to Applications, then enable it again.")
        case .scopeMismatch:return L("Активная служба использует другую область DNS. Выключи и снова включи её после обновления Flow. Защита сейчас не подтверждена.","The active service has a different DNS scope. Turn it off and on after updating Flow. Protection is not confirmed.")
        case .bypassed:return L("Проверочный запрос macOS не дошёл до Flow. Проверь DNS-профили и настройки VPN. Пока защита не подтверждена.","The system lookup did not reach Flow. Check DNS profiles and VPN settings. Protection is unconfirmed.")
        case .outage:return L("Нет ответа от доступных DNS-сервисов, либо они на паузе после ошибок. Проверь Wi-Fi. Чтобы вернуть прежние настройки DNS, выключи защиту.","No available provider responded, or providers are cooling down after failures. Check Wi-Fi. Turn off protection to restore previous DNS settings.")
        case .idle:return L("Проверочный запрос macOS дошёл до Flow. Открой сайт или нажми «Проверить», чтобы проверить внешнюю связь.","The system sent the probe to Flow. Open a website or press Check to test external connectivity.")
        case .answering(let provider):
            return L("Последний ответ получен через "+provider.rawValue+".","Last reply via "+provider.rawValue+".") +
                (provider == .quad9 ? "" : L(" Сейчас используется резервный сервис."," Using a backup provider."))
        }
    }
    static func probe() -> Self {
        guard let dns = SCDynamicStoreCopyValue(nil,RelayConfig.key as CFString) as? [String:Any] else { return .starting }
        guard RelayConfig.matchesRegistration(dns) else { return .scopeMismatch }
        // Use the system resolver for a fresh local marker, but keep a hard
        // process deadline and support cancellation. The marker is never sent
        // to a public provider by this relay.
        let host = UUID().uuidString+"."+RelayConfig.suffix+"."
        let (code,output) = command("/usr/bin/dscacheutil",["-q","host","-a","name",host],timeout:4,outputLimit:4096)
        guard code == 0 else { return .bypassed }
        let markers = output.split(separator:"\n").compactMap { line -> String? in
            let fields = line.split(whereSeparator:{$0.isWhitespace})
            guard fields.count == 2, fields[0] == "ip_address:", fields[1].hasPrefix("127.42.19.") else { return nil }
            return String(fields[1])
        }
        guard markers.count == 1, let value = UInt8(markers[0].split(separator:".").last ?? "") else { return .bypassed }
        switch value {
        case 1:return .answering(.quad9)
        case 2:return .answering(.cloudflare)
        case 3:return .answering(.google)
        case 4:return .outage
        case 5:return .idle
        default:return .bypassed
        }
    }
}

// The activation guard observes only four fixed, documented names. It never
// changes resolver settings directly and never extends the relay's scope.
enum RelayActivationPolicy {
    static let hosts = ["www.apple.com","www.youtube.com","discord.com","github.com"]
    typealias Evidence = [String:UInt8]  // 1 = IPv4, 2 = IPv6
    typealias Lookup = @Sendable (String)->UInt8
    enum Verdict:Equatable { case keep, regression([String]), unconfirmed }

    static func families(_ output:String) -> UInt8 {
        var result:UInt8 = 0
        for line in output.split(separator:"\n") {
            let fields = line.split(whereSeparator:{$0.isWhitespace})
            guard fields.count == 2, ["ip_address:","ipv6_address:"].contains(fields[0]) else { continue }
            if IPv4Address(String(fields[1])) != nil { result |= 1 }
            if IPv6Address(String(fields[1])) != nil { result |= 2 }
        }
        return result
    }
    static func lookup(_ host:String) -> UInt8 {
        guard hosts.contains(host), !Task.isCancelled else { return 0 }
        let (code,output) = command("/usr/bin/dscacheutil",["-q","host","-a","name",host],timeout:5,outputLimit:16_384)
        return code == 0 ? families(output) : 0
    }
    static func snapshot(lookup:@escaping Lookup = { RelayActivationPolicy.lookup($0) }) async -> Evidence {
        await withTaskGroup(of:(String,UInt8).self) { group in
            for host in hosts { group.addTask(priority:.utility){ (host,lookup(host)) } }
            var evidence = Evidence()
            for await (host,result) in group { evidence[host] = result }
            return evidence
        }
    }
    static func decide(before:Evidence,first:Evidence,second:Evidence,markerReady:Bool) -> Verdict {
        guard markerReady else { return .unconfirmed }
        // Do not treat loss of one address family as a regression if the
        // same site still resolves on a family known to work beforehand.
        let missing = hosts.filter { host in
            let known = before[host] ?? 0
            return known != 0 && known & (first[host] ?? 0) == 0 && known & (second[host] ?? 0) == 0
        }
        if !missing.isEmpty { return .regression(missing) }
        guard (Array(first.values)+Array(second.values)).contains(where:{$0 != 0}) else { return .unconfirmed }
        return .keep
    }
    static func rollback(registeredHere:Bool,verdict:Verdict) -> Bool {
        registeredHere && verdict != .keep
    }
    static func test() async {
        let before = await snapshot { _ in 3 }
        let failedApple = await snapshot { $0 == "www.apple.com" ? 0:1 }
        let stillIPv6 = await snapshot { _ in 2 }
        precondition(decide(before:before,first:failedApple,second:failedApple,markerReady:true) == .regression(["www.apple.com"]))
        precondition(decide(before:before,first:failedApple,second:stillIPv6,markerReady:true) == .keep)
        precondition(decide(before:before,first:stillIPv6,second:stillIPv6,markerReady:true) == .keep)
        precondition(decide(before:[:],first:[:],second:[:],markerReady:true) == .unconfirmed)
        precondition(decide(before:before,first:before,second:before,markerReady:false) == .unconfirmed)
        precondition(!rollback(registeredHere:false,verdict:.regression(["www.apple.com"])))
        precondition(rollback(registeredHere:true,verdict:.unconfirmed))
        precondition(!rollback(registeredHere:true,verdict:.keep))
        precondition(families("ip_address: 192.0.2.1\nipv6_address: 2001:db8::1") == 3)
        precondition(families("name: www.apple.com\nip_address: invalid") == 0)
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
            let worker = Task.detached(priority:.utility) { RelayState.probe() }
            let status = await withTaskCancellationHandler(operation:{ await worker.value },onCancel:{worker.cancel()})
            guard !Task.isCancelled else { return }
            if relay != status && relay != .starting {
                record(L("Автозащита DNS","DNS protection"),status.detail,status.badge?.state == .up ? true:nil)
            }
            relay = status
            relayProbe = nil
        }
    }
    private func boundedRelayProbe() async -> RelayState {
        let worker = Task.detached(priority:.utility) { RelayState.probe() }
        return await withTaskCancellationHandler(operation:{ await worker.value },onCancel:{worker.cancel()})
    }
    @MainActor func cancelRelayActivation() { relayActivationWork?.cancel() }

    @MainActor func changeRelay(_ enable:Bool) {
        guard !changingRelay, enable != relay.requested, !CommandLine.arguments.contains("--preview"),
              (NSApp.delegate as? Delegate)?.model.busy != true else { return }
        if enable && [.enabled,.requiresApproval].contains(service.status) {
            // A stale UI must never let this operation claim an already
            // registered service as its own.
            refreshRelay()
            return
        }
        let retry = enable ? result?.failures.filter { $0.canRecover }.map(\.target) ?? [] : []
        changingRelay = true
        relayError = nil
        relayProbe?.cancel()
        relayProbe = nil
        reset()
        if !enable {
            Task {
                do { try await service.unregister() }
                catch {
                    relayError = L("Не удалось снять регистрацию. Отключи Flow в фоновых объектах macOS и повтори попытку.","Unable to unregister. Disable Flow in background items and retry.")+" "+error.localizedDescription
                }
                changingRelay = false
                schedule(soon:true)
                refreshRelay()
            }
            return
        }

        relay = .starting
        relayActivationPhase = L("Проверяю обычный DNS до включения…","Checking system DNS before activation…")
        relayActivationWork = Task { @MainActor in
            var registeredHere = false
            var verdict = RelayActivationPolicy.Verdict.unconfirmed
            var failure:String?
            do {
                let before = await RelayActivationPolicy.snapshot()
                try Task.checkCancellation()
                guard service.status == .notRegistered || service.status == .notFound else {
                    throw Failure(L("Служба уже зарегистрирована другой операцией. Flow не будет менять её.","The service is already registered by another operation. Flow will not change it."))
                }
                try service.register()
                registeredHere = true
                if service.status == .requiresApproval {
                    relay = .permission
                    relayActivationPhase = L("Разреши Flow в фоновых объектах (до 2 минут) или отмени.","Allow Flow in background items (within 2 min) or cancel.")
                    SMAppService.openSystemSettingsLoginItems()
                }
                let approvalDeadline = ProcessInfo.processInfo.systemUptime+120
                while service.status != .enabled {
                    try Task.checkCancellation()
                    guard service.status == .requiresApproval, ProcessInfo.processInfo.systemUptime < approvalDeadline else {
                        throw Failure(L("Разрешение на фоновую службу не получено вовремя.","Background service approval was not received in time."))
                    }
                    try await Task.sleep(nanoseconds:1_000_000_000)
                }
                relayActivationPhase = L("Проверяю область DNS и служебную метку…","Checking DNS scope and the local marker…")
                let markerDeadline = ProcessInfo.processInfo.systemUptime+20
                var markerReady = false
                repeat {
                    try Task.checkCancellation()
                    let status = await boundedRelayProbe()
                    try Task.checkCancellation()
                    relay = status
                    if status.markerReady { markerReady = true; break }
                    if status == .scopeMismatch || service.status != .enabled { break }
                    try await Task.sleep(nanoseconds:1_000_000_000)
                } while ProcessInfo.processInfo.systemUptime < markerDeadline
                guard markerReady else {
                    throw Failure(L("Не удалось подтвердить область новой службы DNS.","Could not confirm the new DNS service scope and marker."))
                }
                relayActivationPhase = L("Сравниваю доступность четырёх имён с прежним DNS…","Comparing four hostnames against the previous DNS…")
                let first = await RelayActivationPolicy.snapshot()
                try Task.checkCancellation()
                try await Task.sleep(nanoseconds:2_000_000_000)
                let second = await RelayActivationPolicy.snapshot()
                try Task.checkCancellation()
                guard service.status == .enabled else {
                    throw Failure(L("Служба перестала работать во время проверки.","The service stopped during verification."))
                }
                // A concurrent OS/VPN profile change can invalidate scope
                // after the first marker. Check again before accepting.
                let confirmed = await boundedRelayProbe()
                try Task.checkCancellation()
                relay = confirmed
                verdict = RelayActivationPolicy.decide(before:before,first:first,second:second,markerReady:confirmed.markerReady)
                switch verdict {
                case .keep: break
                case .regression(let hosts):
                    throw Failure(L("После включения дважды не разрешились ранее доступные имена: ","Previously available names failed twice after activation: ")+hosts.joined(separator:", "))
                case .unconfirmed: throw Failure(L("После включения новая область и доступность имён не подтверждены.","The new scope and hostname availability could not be confirmed."))
                }
            } catch {
                failure = Task.isCancelled ? L("Включение DNS-защиты отменено.","DNS protection activation was canceled.") : error.localizedDescription
                if verdict == .keep { verdict = .unconfirmed }
            }
            if RelayActivationPolicy.rollback(registeredHere:registeredHere,verdict:verdict) {
                // Cancellation of the activation itself must not cancel this
                // cleanup. This task only unregisters the service we just
                // registered; no third-party resolver/profile is edited.
                relayActivationPhase = L("Снимаю только новую регистрацию Flow…","Removing only Flow’s new registration…")
                do {
                    if [.enabled,.requiresApproval].contains(service.status) {
                        let cleanup = Task { @MainActor in try await service.unregister() }
                        try await cleanup.value
                    }
                    relayError = (failure ?? "")+" "+L("Flow отключил только что добавленную DNS-службу. Прежние резолверы macOS не изменялись. Оставь защиту выключенной и проверь обычную сеть.","Flow disabled the newly added DNS service. Previous macOS resolvers were not edited. Keep protection off and check normal connectivity.")
                } catch {
                    relayError = (failure ?? "")+" "+L("Не удалось автоматически снять новую регистрацию. Отключи только фоновую службу Flow в Системных настройках.","Could not remove the new registration automatically. Disable only Flow’s background service in System Settings.")+" "+error.localizedDescription
                }
            } else if let failure { relayError = failure }
            relayActivationPhase = nil
            relayActivationWork = nil
            changingRelay = false
            schedule(soon:true)
            refreshRelay()
            if verdict == .keep && relayError == nil && !retry.isEmpty &&
                service.status == .enabled && canVerifyRelay && !savingData && online == true && !checking && !verifying {
                verifyAccess(retry,delays:[3,3,6,12])
            }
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
                    Label(L("Защита DNS для сервисов","Service DNS protection"),systemImage:"shield.checkered").font(.headline)
                }.toggleStyle(FlowSwitch()).disabled(shield.changingRelay)
                HStack {
                    Text("Quad9 → Cloudflare → Google").font(.callout.weight(.medium))
                    Spacer(minLength:0)
                    if shield.changingRelay { ProgressView().controlSize(.small) }
                    else if let badge = shield.relay.badge { Badge(value:badge) }
                }
                Text(shield.relay.detail).fixedSize(horizontal:false,vertical:true)
                if let phase = shield.relayActivationPhase {
                    Text(phase).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    Button(L("Отменить включение","Cancel activation")) { shield.cancelRelayActivation() }
                }
                Text(RelayConfig.publicScopes.joined(separator:", ")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                if let error = shield.relayError {
                    Text(error).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
                }
                if shield.relay == .permission || shield.relay == .starting || shield.relay == .scopeMismatch || shield.relayError != nil {
                    Button(L("Открыть объекты входа","Open Login Items")) { SMAppService.openSystemSettingsLoginItems() }
                }
            }.font(.callout).padding(12).frame(maxWidth:.infinity,alignment:.leading)
        }
        .alert(L("Включить защиту DNS для сервисов?","Enable service DNS protection?"),isPresented:$confirming) {
            Button(L("Включить","Enable")) { shield.changeRelay(true) }
            Button(L("Отмена","Cancel"),role:.cancel) {}
        } message:{
            Text(L("Служба защищает только перечисленные зоны Apple, YouTube, Discord и GitHub, даже после выхода из Flow. Другие адреса остаются у DNS macOS; VPN может использовать собственные правила. Только запросы этих зон идут по HTTPS в Quad9, при сбое — в Cloudflare или Google. macOS попросит разрешение на фоновую работу. Если установлен профиль Flow DNS, сначала удали его. Перед включением и после него Flow проверит четыре фиксированных имени через системный DNS. Если доступ ухудшится или проверка не завершится, Flow снимет только свою новую регистрацию. Не закрывай приложение до результата; включение можно отменить.",
                   "The service protects only the listed Apple, YouTube, Discord and GitHub zones, even after Flow quits. Other names remain with macOS DNS; VPNs may apply their own rules. Only requests for these zones go over HTTPS to Quad9, with Cloudflare and Google as backups. macOS requires background approval. Remove any Flow DNS profile first. Flow checks four fixed names through system DNS before and after activation. If availability worsens or the check cannot finish, Flow unregisters only its newly added service. Keep Flow open until the result; you can cancel activation."))
        }
    }
}
