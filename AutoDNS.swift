import SwiftUI
import ServiceManagement
import SystemConfiguration
import Network

enum RelayState:Equatable {
    case off, permission, starting, rechecking, paused, unconfirmed, unremoved, scopeMismatch, bypassed, outage, idle, answering(SecureResolver)
    var requested:Bool { self != .off }
    var markerReady:Bool {
        switch self { case .idle,.answering,.outage:return true; default:return false }
    }
    var badge:Reading? {
        switch self {
        case .off:return nil
        case .permission:return Reading(.wait,L("Нужен доступ","Allow in Settings"),"")
        case .starting:return Reading(.wait,L("Жду службу","Waiting"),"")
        case .rechecking:return Reading(.wait,L("Проверяю сеть","Rechecking network"),"")
        case .paused:return Reading(.unknown,L("Проверка на паузе","Check paused"),"")
        case .unconfirmed:return Reading(.unknown,L("Не подтверждено","Unconfirmed"),"")
        case .unremoved:return Reading(.error,L("Остался DNS-ключ","DNS key remains"),"")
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
        case .rechecking:return L("Сеть изменилась. Предыдущий ответ больше не подтверждает состояние DNS. Жду повторной проверки.","The network changed. The previous answer no longer confirms DNS state. Waiting for a new check.")
        case .paused:return L("Проверка приостановлена: сон, нет сети или экономия трафика. Сама фоновая служба может оставаться включённой.","Checks are paused: sleep, offline or metered path. The background service itself may remain enabled.")
        case .unconfirmed:return L("Проверка доступности DNS после смены сети не завершилась успешно. Служебная метка сама по себе не подтверждает доступ к сайтам.","DNS availability after a network change is unconfirmed. The local marker alone does not verify access to websites.")
        case .unremoved:return L("macOS не показывает активную службу, но DNS-ключ Flow ещё остался. Снятие регистрации не подтверждено. Проверь фоновые объекты Flow; не меняй чужие DNS-профили.","macOS does not report an active service, but Flow’s DNS key remains. Removal is unconfirmed. Check Flow’s background items; leave other DNS profiles alone.")
        case .scopeMismatch:return L("Активная служба использует другую область DNS. Выключи и снова включи её после обновления Flow. Защита сейчас не подтверждена.","The active service has a different DNS scope. Turn it off and on after updating Flow. Protection is not confirmed.")
        case .bypassed:return L("Проверочный запрос macOS не дошёл до Flow. Проверь DNS-профили и настройки VPN. Пока защита не подтверждена.","The system lookup did not reach Flow. Check DNS profiles and VPN settings. Protection is unconfirmed.")
        case .outage:return L("Последняя зарегистрированная попытка службы завершилась без ответа либо провайдер был на паузе. Это не доказывает новый сбой. Проверь обычный доступ; при проблеме выключи защиту.","The service’s last recorded attempt had no reply or a provider was cooling down. This is not proof of a new failure. Check ordinary connectivity; disable protection if it fails.")
        case .idle:return L("Проверочный запрос macOS дошёл до Flow. Открой сайт или нажми «Проверить», чтобы проверить внешнюю связь.","The system sent the probe to Flow. Open a website or press Check to test external connectivity.")
        case .answering(let provider):
            return L("Проверочная метка дошла до Flow. Последний ответ службы: "+provider.rawValue+". Это не подтверждает маршрут сайтов или свежесть их DNS-ответов.","The local marker reached Flow. Last service reply: "+provider.rawValue+". This does not verify site routing or fresh DNS answers.") +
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
        let (code,output) = command("/usr/bin/dscacheutil",["-q","host","-a","name",host+"."],timeout:5,outputLimit:16_384)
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
        guard before.values.contains(where:{$0 != 0}) else { return .unconfirmed }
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
        precondition(decide(before:[:],first:before,second:before,markerReady:true) == .unconfirmed)
        precondition(decide(before:before,first:before,second:before,markerReady:false) == .unconfirmed)
        precondition(!rollback(registeredHere:false,verdict:.regression(["www.apple.com"])))
        precondition(rollback(registeredHere:true,verdict:.unconfirmed))
        precondition(!rollback(registeredHere:true,verdict:.keep))
        precondition(families("ip_address: 192.0.2.1\nipv6_address: 2001:db8::1") == 3)
        precondition(families("name: www.apple.com\nip_address: invalid") == 0)
    }
}

// All observations are session-local. No network identifiers, DNS profiles,
// addresses or baseline receipts are persisted; only four fixed public names
// are looked up by the guard. A restart is deliberately not proof of ownership.
enum RelayMonitorPolicy {
    typealias Evidence = RelayActivationPolicy.Evidence
    struct Gate {
        private(set) var generation:UInt64 = 0
        private var firstEvent:TimeInterval?
        mutating func request(now:TimeInterval) -> (UInt64,TimeInterval) {
            generation &+= 1
            let start = firstEvent ?? now
            firstEvent = start
            // A flurry coalesces for at most 12 seconds. A newer event still
            // invalidates an in-flight sample, so instability cannot commit it.
            return (generation,min(3,max(0,12-(now-start))))
        }
        mutating func begin(_ token:UInt64) -> Bool {
            guard generation == token else { return false }
            firstEvent = nil
            return true
        }
        mutating func invalidate() { generation &+= 1; firstEvent = nil }
        func current(_ token:UInt64) -> Bool { generation == token }
    }
    struct Sample {
        let marker:RelayState
        let hosts:Evidence
    }
    enum Verdict:Equatable { case keep, regression([String]), unconfirmed }
    static func baseline(_ first:Evidence,_ second:Evidence) -> Evidence {
        // Learn only two successful observations; never erase an earlier
        // known-good name on a failed or inconclusive single sample.
        Dictionary(uniqueKeysWithValues:RelayActivationPolicy.hosts.compactMap { host in
            let a = first[host] ?? 0, b = second[host] ?? 0
            return a != 0 && b != 0 ? (host,a | b) : nil
        })
    }
    static func activationBasis(before:Evidence,first:Evidence,second:Evidence) -> Evidence {
        // A known-before host that passed one post sample was not disproven by
        // the activation guard. Keep it in the runtime regression baseline;
        // add new names only after two positive post-activation observations.
        before.filter { $0.value != 0 }.merging(baseline(first,second)) { $0 | $1 }
    }
    static func verdict(baseline:Evidence,first:Sample,second:Sample) -> Verdict {
        guard !baseline.isEmpty, first.marker.markerReady, second.marker.markerReady else { return .unconfirmed }
        let missing = RelayActivationPolicy.hosts.filter { host in
            // A real network change can replace IPv4 with IPv6. Resolution
            // to any valid family counts; this is availability evidence, not
            // proof that the earlier and current networks are interchangeable.
            (baseline[host] ?? 0) != 0 && (first.hosts[host] ?? 0) == 0 && (second.hosts[host] ?? 0) == 0
        }
        if !missing.isEmpty { return .regression(missing) }
        guard second.marker != .outage, (Array(first.hosts.values)+Array(second.hosts.values)).contains(where:{$0 != 0}) else { return .unconfirmed }
        return .keep
    }
    static func shouldRollback(owned:Bool,current:Bool,exactScope:Bool,verdict:Verdict) -> Bool {
        guard owned && current && exactScope else { return false }
        switch verdict { case .regression:return true; case .keep,.unconfirmed:return false }
    }
    static func removalConfirmed(registered:Bool,keyPresent:Bool) -> Bool { !registered && !keyPresent }
    @MainActor static func test() async {
        var gate = Gate()
        let (one,delay1) = gate.request(now:10)
        let (two,delay2) = gate.request(now:21)
        let (three,delay3) = gate.request(now:22)
        precondition(delay1 == 3 && delay2 == 1 && delay3 == 0)
        precondition(!gate.current(one) && !gate.begin(two) && gate.begin(three))
        gate.invalidate(); precondition(!gate.current(three))
        let (four,delay4) = gate.request(now:50); precondition(delay4 == 3 && gate.current(four))

        let known:[String:UInt8] = Dictionary(uniqueKeysWithValues:RelayActivationPolicy.hosts.map{($0,1)})
        let v6:[String:UInt8] = Dictionary(uniqueKeysWithValues:RelayActivationPolicy.hosts.map{($0,2)})
        let partial = known.filter{$0.key != "www.apple.com"}
        let first = Sample(marker:.answering(.quad9),hosts:known)
        let second = Sample(marker:.idle,hosts:v6)
        let missing = Sample(marker:.answering(.cloudflare),hosts:partial)
        let lastFailed = Sample(marker:.outage,hosts:known)
        let invalid = Sample(marker:.bypassed,hosts:partial)
        precondition(baseline(known,v6) == Dictionary(uniqueKeysWithValues:RelayActivationPolicy.hosts.map{($0,3)}))
        precondition(baseline(known,partial)["www.apple.com"] == nil)
        precondition(activationBasis(before:known,first:known,second:partial)["www.apple.com"] == 1)
        precondition(activationBasis(before:partial,first:known,second:partial)["www.apple.com"] == nil)
        precondition(verdict(baseline:known,first:first,second:second) == .keep)
        precondition(verdict(baseline:known,first:missing,second:second) == .keep)
        precondition(verdict(baseline:known,first:missing,second:missing) == .regression(["www.apple.com"]))
        precondition(verdict(baseline:known,first:invalid,second:missing) == .unconfirmed)
        precondition(verdict(baseline:known,first:lastFailed,second:lastFailed) == .unconfirmed)
        let outageAndLoss = Sample(marker:.outage,hosts:partial)
        precondition(verdict(baseline:known,first:outageAndLoss,second:outageAndLoss) == .regression(["www.apple.com"]))
        precondition(verdict(baseline:[:],first:missing,second:missing) == .unconfirmed)
        let regression = Verdict.regression(["www.apple.com"])
        precondition(shouldRollback(owned:true,current:true,exactScope:true,verdict:regression))
        precondition(!shouldRollback(owned:false,current:true,exactScope:true,verdict:regression))
        precondition(!shouldRollback(owned:true,current:false,exactScope:true,verdict:regression))
        precondition(!shouldRollback(owned:true,current:true,exactScope:false,verdict:regression))
        precondition(!shouldRollback(owned:true,current:true,exactScope:true,verdict:.unconfirmed))
        precondition(removalConfirmed(registered:false,keyPresent:false))
        precondition(!removalConfirmed(registered:false,keyPresent:true) && !removalConfirmed(registered:true,keyPresent:false))
        precondition(RelayNetworkWatch.classify([]) == nil)
        precondition(RelayNetworkWatch.classify([RelayConfig.key]) == .init(ownRegistration:true,external:false))
        precondition(RelayNetworkWatch.classify([RelayConfig.key,"State:/Network/Global/DNS"]) == .init(ownRegistration:true,external:true))
        precondition(RelayNetworkWatch.classify(["State:/Network/Global/DNS"]) == .init(ownRegistration:false,external:true))
        precondition(RelayNetworkWatch.classify([RelayConfig.key,"State:/Network/Global/IPv4"]) == .init(ownRegistration:true,external:true))
        var config = RelayConfig.registration(port:12345)
        precondition(RelayConfig.matchesRegistration(config))
        config["SearchOrder"] = 1; precondition(!RelayConfig.matchesRegistration(config))
        config = RelayConfig.registration(port:12345); config["SupplementalMatchDomainsNoSearch"] = false
        precondition(!RelayConfig.matchesRegistration(config))
        config = RelayConfig.registration(port:12345); config["SupplementalMatchOrders"] = [RelayConfig.matchOrder]
        precondition(!RelayConfig.matchesRegistration(config))
        config = RelayConfig.registration(port:12345); config["SupplementalMatchDomains"] = RelayConfig.matchDomains+[RelayConfig.suffix]
        precondition(!RelayConfig.matchesRegistration(config))
        config = RelayConfig.registration(port:12345); config["ServerTimeout"] = 600
        precondition(!RelayConfig.matchesRegistration(config))
        let bytes = try! PropertyListSerialization.data(fromPropertyList:RelayConfig.registration(port:12345),format:.binary,options:0)
        let bridged = try! PropertyListSerialization.propertyList(from:bytes,options:[],format:nil) as! [String:Any]
        precondition(RelayConfig.matchesRegistration(bridged))
        // Injected observations, with no live service, DNS or network calls.
        var count = 0, live = true
        let observed = await observe(probe:{ count += 1; return .idle },snapshot:{ count += 1; return known },pause:{},current:{ live })
        precondition(observed != nil && count == 4)
        count = 0
        let stale = await observe(probe:{ count += 1; return .idle },snapshot:{ count += 1; live = false; return known },pause:{ preconditionFailure("stale observation must stop before the second sample") },current:{ live })
        precondition(stale == nil && count == 2)
        live = true; count = 0
        let staleFinal = await observe(probe:{ count += 1; if count == 4 { live = false }; return .idle },snapshot:{count += 1; return known},pause:{},current:{live})
        precondition(staleFinal == nil && count == 4)
        let cancelled = await observe(probe:{ .idle },snapshot:{known},pause:{throw CancellationError()},current:{true})
        precondition(cancelled == nil)
    }
    // Unlike the local marker, the system name lookups may be cached. Never
    // claim a fresh upstream response, successful HTTPS, or a VPN route.
    @MainActor static func observe(probe:() async -> RelayState,snapshot:() async -> Evidence,
                                   pause:() async throws -> Void,current:() -> Bool) async -> (Sample,Sample)? {
        guard current(), !Task.isCancelled else { return nil }
        let marker1 = await probe()
        guard current(), !Task.isCancelled else { return nil }
        let first = await snapshot()
        guard current(), !Task.isCancelled else { return nil }
        do { try await pause() } catch { return nil }
        guard current(), !Task.isCancelled else { return nil }
        let second = await snapshot()
        guard current(), !Task.isCancelled else { return nil }
        let marker2 = await probe()
        guard current(), !Task.isCancelled else { return nil }
        return (Sample(marker:marker1,hosts:first),Sample(marker:marker2,hosts:second))
    }
}

// NWPath alone may miss a VPN/DNS-only change. Observe the relevant dynamic
// store key *names*, never read, persist or log their private contents. The
// relay's own temporary resolver key is known and excluded from cancellation
// during registration; unrelated changes remain conservative invalidations.
final class RelayNetworkWatch {
    struct Event:Equatable { let ownRegistration:Bool; let external:Bool }
    static func classify(_ keys:[String]) -> Event? {
        guard !keys.isEmpty else { return nil }
        let own = keys.contains(RelayConfig.key)
        // Even a coalesced Global/DNS change is ambiguous: it may be an
        // independent VPN/DNS change. Prefer a conservative cancelled
        // activation to accepting a baseline from another resolver state.
        let external = keys.contains { $0 != RelayConfig.key }
        return Event(ownRegistration:own,external:external)
    }
    private final class Callback {
        let changed:(Event)->Void
        init(_ changed:@escaping (Event)->Void) { self.changed = changed }
    }
    private let store:SCDynamicStore
    init?(changed:@escaping (Event)->Void) {
        let callback = Callback(changed)
        var context = SCDynamicStoreContext(version:0,info:Unmanaged.passUnretained(callback).toOpaque(),retain:{ p in
            _ = Unmanaged<Callback>.fromOpaque(p).retain()
            return p
        },release:{ p in
            Unmanaged<Callback>.fromOpaque(p).release()
        },copyDescription:nil)
        guard let store = SCDynamicStoreCreate(nil,"Flow DNS lifecycle" as CFString,{ _,keys,info in
            guard let info, let event = RelayNetworkWatch.classify(keys as? [String] ?? []) else { return }
            Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue().changed(event)
        },&context) else { return nil }
        let patterns = ["State:/Network/Global/(DNS|IPv4|IPv6)$",
                        "State:/Network/Service/[^/]+/(DNS|IPv4|IPv6|Interface|PPP|IPSec|VPN)$"]
        guard SCDynamicStoreSetNotificationKeys(store,nil,patterns as CFArray),
              SCDynamicStoreSetDispatchQueue(store,DispatchQueue.main) else { return nil }
        self.store = store
    }
    deinit { SCDynamicStoreSetDispatchQueue(store,nil) }
}

extension FlowShield {
    private var service:SMAppService { .daemon(plistName:RelayConfig.plist) }
    private var matchingRelayPort:Int? {
        guard let dns = SCDynamicStoreCopyValue(nil,RelayConfig.key as CFString) as? [String:Any],
              RelayConfig.matchesRegistration(dns) else { return nil }
        return dns["ServerPort"] as? Int
    }
    private var ownsCurrentRelayScope:Bool {
        guard let port = relayOwnedPort else { return false }
        return matchingRelayPort == port
    }
    private var mayReadRelayNetwork:Bool { canVerifyRelay && online == true && !savingData }
    var relayMonitorSummary:String? {
        guard relay.requested && !changingRelay else { return nil }
        if relayMonitorBaseline == nil {
            return L("Flow не может подтвердить, что добавил эту регистрацию в текущем запуске. Автоматическое снятие не выполняется: при необходимости выключи службу вручную и включи заново после проверки сети.","Flow cannot confirm that it added this registration during the current session. Automatic removal is not performed; if needed, disable it manually and enable again after checking the network.")
        }
        return L("Контроль при смене сети и после сна действует только пока открыт Flow. Системные ответы могут быть из кэша; маршрут VPN и доступ к сайтам этим не подтверждаются.","Rechecks after network changes and sleep work only while Flow is running. System answers may be cached; VPN routing and website access are not confirmed by this check.")
    }
    func cancelRelayObservations(clearBaseline:Bool = false) {
        relayMonitorGate.invalidate()
        relayMonitorTask?.cancel(); relayMonitorTask = nil
        relayProbe?.cancel(); relayProbe = nil
        if clearBaseline { relayMonitorBaseline = nil; relayOwnedPort = nil; relayMonitorConcern = false }
        relayMonitorNotice = nil
    }
    func pauseRelayLifecycle() {
        relayEnvironmentRevision &+= 1
        if relayActivationWork != nil { relayActivationNetworkChanged = true; relayActivationWork?.cancel() }
        relayRecoveryProbe?.cancel()
        // Cleanup already started is deliberately not cancelled. It is only
        // unregistering Flow's own explicitly added service.
        guard !changingRelay else { return }
        cancelRelayObservations()
        if relay.requested { relay = .paused }
    }
    func relayNetworkDidChange(external:Bool = true,ownRegistration:Bool = false) {
        guard canVerifyRelay else { return }
        if external {
            relayEnvironmentRevision &+= 1
            relayRecoveryProbe?.cancel()
            if relayActivationWork != nil { relayActivationNetworkChanged = true; relayActivationWork?.cancel() }
        }
        // Own register/unregister notifications during our operation are
        // expected. Outside that operation, a replacement/removal of the
        // temporary key invalidates our claim to this exact registration.
        guard !changingRelay else { return }
        if ownRegistration && !ownsCurrentRelayScope {
            relayMonitorBaseline = nil; relayOwnedPort = nil; relayMonitorConcern = false
        }
        startRelayRecheck()
    }
    func refreshRelay() {
        guard !changingRelay, !relaySimulation, !CommandLine.arguments.contains("--preview") else { return }
        let state = service.status
        guard state == .enabled else {
            cancelRelayObservations(clearBaseline:true)
            relay = state == .requiresApproval ? .permission :
                SCDynamicStoreCopyValue(nil,RelayConfig.key as CFString) != nil ? .unremoved : .off
            return
        }
        guard mayReadRelayNetwork else {
            cancelRelayObservations()
            relay = .paused
            return
        }
        guard relayMonitorTask == nil, relayProbe == nil else { return }
        if !relay.requested || relay == .permission || relay == .paused { relay = .rechecking }
        let token = relayMonitorGate.generation
        relayProbe = Task { @MainActor [weak self] in
            guard let self else { return }
            let status = await self.boundedRelayProbe()
            guard !Task.isCancelled, self.relayMonitorGate.current(token), self.mayReadRelayNetwork else { return }
            self.relayProbe = nil
            guard self.service.status == .enabled else { self.refreshRelay(); return }
            if status == .scopeMismatch || status == .starting || (self.relayMonitorBaseline != nil && !self.ownsCurrentRelayScope) {
                self.relayMonitorBaseline = nil; self.relayOwnedPort = nil; self.relayMonitorConcern = false
            }
            let display = self.relayMonitorConcern && status.markerReady && status != .outage ? RelayState.unconfirmed : status
            if self.relay != display && self.relay != .rechecking && self.relay != .starting {
                self.record(L("Автозащита DNS","DNS protection"),display.detail,display.badge?.state == .up ? true:nil)
            }
            self.relay = display
        }
    }
    // Coalesce changes. A stale callback must neither publish a status nor
    // unregister a daemon. Unowned/previous-session services get marker-only
    // inspection and explicit manual recovery, never automatic mutation.
    func startRelayRecheck() {
        guard !changingRelay, !relaySimulation, !CommandLine.arguments.contains("--preview") else { return }
        guard service.status == .enabled else { refreshRelay(); return }
        relayMonitorTask?.cancel(); relayMonitorTask = nil
        relayProbe?.cancel(); relayProbe = nil
        guard mayReadRelayNetwork else {
            cancelRelayObservations()
            relay = .paused
            return
        }
        let (token,delay) = relayMonitorGate.request(now:ProcessInfo.processInfo.systemUptime)
        relay = .rechecking
        relayMonitorNotice = nil
        relayMonitorTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.relayMonitorGate.current(token) {
                    self.relayMonitorTask = nil
                    if self.relay == .rechecking { self.refreshRelay() }
                }
            }
            do { try await Task.sleep(nanoseconds:UInt64(delay*1e9)) } catch { return }
            guard self.relayMonitorGate.begin(token), self.currentRelayRecheck(token) else { return }
            guard let baseline = self.relayMonitorBaseline, self.ownsCurrentRelayScope else {
                self.relayMonitorBaseline = nil; self.relayOwnedPort = nil; self.relayMonitorConcern = false
                let status = await self.boundedRelayProbe()
                guard self.currentRelayRecheck(token) else { return }
                self.relay = status
                return
            }
            let observation = await RelayMonitorPolicy.observe(probe:{ await self.boundedRelayProbe() },snapshot:{ await RelayActivationPolicy.snapshot() },
                pause:{ try await Task.sleep(nanoseconds:2_000_000_000) },current:{ self.currentRelayRecheck(token) })
            guard let (first,second) = observation, self.currentRelayRecheck(token) else { return }
            self.relay = second.marker
            guard self.ownsCurrentRelayScope else {
                self.relayMonitorBaseline = nil; self.relayOwnedPort = nil; self.relayMonitorConcern = false
                self.relay = .unconfirmed
                self.relayMonitorNotice = L("Регистрация изменилась во время проверки. Flow не будет снимать её автоматически.","The registration changed during verification. Flow will not remove it automatically.")
                return
            }
            let verdict = RelayMonitorPolicy.verdict(baseline:baseline,first:first,second:second)
            switch verdict {
            case .keep:
                self.relayMonitorConcern = false
                self.relayMonitorBaseline = baseline.merging(RelayMonitorPolicy.baseline(first.hosts,second.hosts)) { $0 | $1 }
                self.relayMonitorNotice = L("Повторная DNS-проверка завершена: двойной потери ранее доступного имени нет.","DNS recheck completed: no repeated loss of a previously available name.")
                self.record(L("DNS после смены сети","DNS after network change"),self.relayMonitorNotice!,nil)
            case .unconfirmed:
                self.relayMonitorConcern = true
                if second.marker.markerReady && second.marker != .outage { self.relay = .unconfirmed }
                if second.marker == .scopeMismatch || second.marker == .starting || !self.ownsCurrentRelayScope {
                    self.relayMonitorBaseline = nil; self.relayOwnedPort = nil
                }
                self.relayMonitorNotice = L("Работа DNS после смены сети не подтверждена. Flow не менял службу. Проверь обычный доступ; при сбое выключи защиту.","DNS after the network change is unconfirmed. Flow has not changed the service. Check ordinary access; disable protection if it fails.")
                self.record(L("DNS не подтверждён","DNS unconfirmed"),self.relayMonitorNotice!,nil)
            case .regression(let names):
                let reason = L("После смены сети дважды не разрешились ранее доступные имена: ","After a network change, previously available names failed to resolve twice: ")+names.joined(separator:", ")
                guard let expectedPort = self.relayOwnedPort,
                      RelayMonitorPolicy.shouldRollback(owned:self.relayMonitorBaseline != nil,current:self.currentRelayRecheck(token),exactScope:self.ownsCurrentRelayScope,verdict:verdict),
                      (NSApp.delegate as? Delegate)?.model.busy != true else {
                    self.relayMonitorConcern = true
                    if self.relay.markerReady && self.relay != .outage { self.relay = .unconfirmed }
                    self.relayMonitorNotice = reason+" "+L("Автоматическое снятие регистрации не подтверждено. Выключи защиту вручную в Flow.","Automatic removal is not confirmed. Disable protection manually in Flow.")
                    return
                }
                // Claim the operation before yielding; events cannot cancel
                // cleanup or start a concurrent registration/unregistration.
                self.changingRelay = true
                self.relayMonitorTask = nil
                self.relayMonitorGate.invalidate()
                self.relayMonitorBaseline = nil
                self.relayOwnedPort = nil
                self.relayMonitorConcern = false
                self.relayMonitorNotice = L("Снимаю только регистрацию Flow…","Removing only Flow’s registration…")
                self.reset()
                await self.removeOwnedRegistration(reason:reason,baseline:baseline,expectedPort:expectedPort)
                self.changingRelay = false
                self.schedule(soon:true)
                self.refreshRelay()
            }
        }
    }
    private func currentRelayRecheck(_ token:UInt64) -> Bool {
        !Task.isCancelled && relayMonitorGate.current(token) && !changingRelay && mayReadRelayNetwork && service.status == .enabled
    }
    private func unregisterAndConfirm(expectedPort:Int? = nil) async throws {
        // The automatic monitor already checked ownership before scheduling
        // this task; repeat it immediately before invoking the OS API.
        if let expectedPort {
            guard service.status == .enabled, matchingRelayPort == expectedPort else {
                throw Failure(L("Регистрация изменилась до автоматического снятия. Flow не менял её.","The registration changed before automatic removal. Flow did not change it."))
            }
        }
        if [.enabled,.requiresApproval].contains(service.status) { try await service.unregister() }
        let end = ProcessInfo.processInfo.systemUptime+8
        repeat {
            if RelayMonitorPolicy.removalConfirmed(registered:[.enabled,.requiresApproval].contains(service.status),keyPresent:SCDynamicStoreCopyValue(nil,RelayConfig.key as CFString) != nil) { return }
            try await Task.sleep(nanoseconds:250_000_000)
        } while ProcessInfo.processInfo.systemUptime < end
        throw Failure(L("macOS ещё показывает регистрацию или DNS-ключ Flow.","macOS still reports the Flow registration or DNS key."))
    }
    private func removeOwnedRegistration(reason:String,baseline:RelayActivationPolicy.Evidence,expectedPort:Int? = nil,verifyRestoration:Bool = true) async {
        // This task is deliberately not a child of the cancelled verification.
        let cleanup = Task { @MainActor in try await self.unregisterAndConfirm(expectedPort:expectedPort) }
        do {
            try await cleanup.value
            let revision = relayEnvironmentRevision
            var evidence = L("Обычное разрешение имён после снятия службы не проверено.","Ordinary name resolution after removing the service was not verified.")
            if verifyRestoration && mayReadRelayNetwork && !baseline.isEmpty {
                let check = Task { await RelayActivationPolicy.snapshot() }
                relayRecoveryProbe = check
                let after = await check.value
                relayRecoveryProbe = nil
                if revision == relayEnvironmentRevision && mayReadRelayNetwork {
                    let missing = RelayActivationPolicy.hosts.filter { (baseline[$0] ?? 0) != 0 && (after[$0] ?? 0) == 0 }
                    evidence = missing.isEmpty ? L("Ранее доступные имена снова вернули адреса через системный DNS; HTTPS и свежесть ответов не проверены.","Previously available names returned addresses through system DNS again; HTTPS and freshness are unverified.") :
                        L("Обычный DNS всё ещё не подтвердил: ","Ordinary DNS still did not confirm: ")+missing.joined(separator:", ")
                }
            }
            relayError = reason+" "+L("Flow снял только собственную регистрацию; чужие DNS-профили не менялись. Оставь защиту выключенной и проверь обычную сеть.","Flow removed only its own registration; other DNS profiles were not edited. Keep protection off and check ordinary connectivity.")+" "+evidence
            relay = .off
            record(L("DNS-защита отключена","DNS protection removed"),relayError!,nil)
        } catch {
            relayError = reason+" "+L("Не удалось подтвердить снятие регистрации. Отключи только фоновую службу Flow в Системных настройках и проверь сеть.","Could not confirm removal. Disable only Flow’s background service in System Settings and check connectivity.")+" "+error.localizedDescription
            record(L("Снятие DNS не подтверждено","DNS removal unconfirmed"),relayError!,nil)
        }
        relayMonitorNotice = nil
    }
    private func boundedRelayProbe() async -> RelayState {
        let worker = Task.detached(priority:.utility) { RelayState.probe() }
        return await withTaskCancellationHandler(operation:{ await worker.value },onCancel:{worker.cancel()})
    }
    @MainActor func cancelRelayActivation() { if !relayCleaningUp { relayActivationWork?.cancel() } }

    @MainActor func changeRelay(_ enable:Bool) {
        guard !changingRelay, enable != relay.requested, !relaySimulation, !CommandLine.arguments.contains("--preview"),
              (NSApp.delegate as? Delegate)?.model.busy != true else { return }
        if enable && [.enabled,.requiresApproval].contains(service.status) {
            // A stale UI must never let this operation claim an already
            // registered service as its own.
            refreshRelay()
            return
        }
        guard !enable || mayReadRelayNetwork else {
            relayError = L("Для проверки перед включением нужна стабильная сеть без режима экономии трафика. Служба не включена.","Activation needs a stable network without metered/Low Data Mode. The service was not enabled.")
            return
        }
        let retry = enable ? result?.failures.filter { $0.canRecover }.map(\.target) ?? [] : []
        changingRelay = true
        relayError = nil
        cancelRelayObservations(clearBaseline:true)
        reset()
        if !enable {
            Task { @MainActor in
                do { try await unregisterAndConfirm() }
                catch {
                    relayError = L("Не удалось подтвердить снятие регистрации. Отключи только Flow в фоновых объектах macOS и повтори попытку.","Could not confirm unregistration. Disable only Flow in macOS background items and retry.")+" "+error.localizedDescription
                }
                changingRelay = false
                schedule(soon:true)
                refreshRelay()
            }
            return
        }
        relay = .starting
        relayActivationNetworkChanged = false
        let revision = relayEnvironmentRevision
        relayActivationPhase = L("Проверяю обычный DNS до включения…","Checking system DNS before activation…")
        relayActivationWork = Task { @MainActor in
            var registeredHere = false
            var enabledHere = false
            var verdict = RelayActivationPolicy.Verdict.unconfirmed
            var failure:String?
            var before = RelayActivationPolicy.Evidence()
            var monitoringBasis = RelayActivationPolicy.Evidence()
            var ownershipPort:Int?
            func stillValid() throws {
                try Task.checkCancellation()
                guard revision == relayEnvironmentRevision, mayReadRelayNetwork else {
                    throw Failure(L("Сеть изменилась во время включения. Повтори проверку в стабильной сети.","The network changed during activation. Retry on a stable network."))
                }
            }
            do {
                before = await RelayActivationPolicy.snapshot()
                try stillValid()
                guard before.values.contains(where:{$0 != 0}) else {
                    throw Failure(L("Обычный DNS не подтвердил ни одного из четырёх имён. Flow не может безопасно сравнить результат и не регистрирует службу.","Ordinary DNS did not confirm any of the four names. Flow cannot make a safe comparison and will not register the service."))
                }
                guard (service.status == .notRegistered || service.status == .notFound),
                      SCDynamicStoreCopyValue(nil,RelayConfig.key as CFString) == nil else {
                    throw Failure(L("Служба уже зарегистрирована или её DNS-ключ ещё не снят. Flow не будет менять её.","The service is already registered or its DNS key remains. Flow will not change it."))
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
                    try stillValid()
                    guard service.status == .requiresApproval, ProcessInfo.processInfo.systemUptime < approvalDeadline else {
                        throw Failure(L("Разрешение на фоновую службу не получено вовремя.","Background service approval was not received in time."))
                    }
                    try await Task.sleep(nanoseconds:1_000_000_000)
                }
                enabledHere = true
                try stillValid()
                relayActivationPhase = L("Проверяю область DNS и служебную метку…","Checking DNS scope and the local marker…")
                let markerDeadline = ProcessInfo.processInfo.systemUptime+20
                var markerReady = false
                var markerPort:Int?
                repeat {
                    try stillValid()
                    let status = await boundedRelayProbe()
                    try stillValid()
                    relay = status
                    if status.markerReady, let port = matchingRelayPort { markerReady = true; markerPort = port; break }
                    if status == .scopeMismatch || service.status != .enabled { break }
                    try await Task.sleep(nanoseconds:1_000_000_000)
                } while ProcessInfo.processInfo.systemUptime < markerDeadline
                guard markerReady else {
                    throw Failure(L("Не удалось подтвердить область новой службы DNS.","Could not confirm the new DNS service scope and marker."))
                }
                relayActivationPhase = L("Сравниваю доступность четырёх имён с прежним DNS…","Comparing four hostnames against the previous DNS…")
                let first = await RelayActivationPolicy.snapshot()
                try stillValid()
                try await Task.sleep(nanoseconds:2_000_000_000)
                let second = await RelayActivationPolicy.snapshot()
                try stillValid()
                guard service.status == .enabled else {
                    throw Failure(L("Служба перестала работать во время проверки.","The service stopped during verification."))
                }
                // DNS marker and exact scoped registration are separate from
                // site availability; positive system names can be cached.
                let confirmed = await boundedRelayProbe()
                try stillValid()
                relay = confirmed
                verdict = RelayActivationPolicy.decide(before:before,first:first,second:second,markerReady:confirmed.markerReady && confirmed != .outage)
                let stablePost = RelayMonitorPolicy.baseline(first,second)
                monitoringBasis = RelayMonitorPolicy.activationBasis(before:before,first:first,second:second)
                ownershipPort = matchingRelayPort
                if verdict == .keep && (stablePost.isEmpty || ownershipPort == nil || ownershipPort != markerPort) { verdict = .unconfirmed }
                switch verdict {
                case .keep: break
                case .regression(let hosts):
                    throw Failure(L("После включения дважды не разрешились ранее доступные имена: ","Previously available names failed twice after activation: ")+hosts.joined(separator:", "))
                case .unconfirmed: throw Failure(L("После включения новая область и доступность имён не подтверждены.","The new scope and hostname availability could not be confirmed."))
                }
                try stillValid()
            } catch {
                failure = relayActivationNetworkChanged || revision != relayEnvironmentRevision ? L("Сеть/DNS изменилась или Mac уснул во время включения. Повтори вручную в стабильной сети.","Network/DNS changed or Mac slept during activation. Retry manually on a stable network.") :
                    Task.isCancelled ? L("Включение DNS-защиты отменено.","DNS protection activation was canceled.") : error.localizedDescription
                if verdict == .keep { verdict = .unconfirmed }
            }
            if RelayActivationPolicy.rollback(registeredHere:registeredHere,verdict:verdict) {
                relayActivationPhase = L("Снимаю только новую регистрацию Flow…","Removing only Flow’s new registration…")
                relayCleaningUp = true
                await removeOwnedRegistration(reason:failure ?? L("Проверка включения не завершилась.","Activation verification did not finish."),baseline:before,
                                              verifyRestoration:enabledHere && !Task.isCancelled && revision == relayEnvironmentRevision)
                relayCleaningUp = false
            } else if let failure { relayError = failure }
            else if verdict == .keep && registeredHere {
                // Session-only proof of the registration we just added.
                relayMonitorBaseline = monitoringBasis
                relayOwnedPort = ownershipPort
            }
            relayActivationPhase = nil
            relayActivationWork = nil
            changingRelay = false
            schedule(soon:true)
            refreshRelay()
            if verdict == .keep && relayError == nil && !retry.isEmpty &&
                service.status == .enabled && mayReadRelayNetwork && !checking && !verifying {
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
                    if shield.relayActivationWork != nil && !shield.relayCleaningUp { Button(L("Отменить включение","Cancel activation")) { shield.cancelRelayActivation() } }
                }
                Text(RelayConfig.publicScopes.joined(separator:", ")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                if let summary = shield.relayMonitorSummary { Text(summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) }
                if let notice = shield.relayMonitorNotice { Text(notice).fixedSize(horizontal:false,vertical:true) }
                if shield.relay.requested && !shield.changingRelay && shield.relay != .permission {
                    Button(L("Проверить службу DNS","Check DNS service")) { shield.startRelayRecheck() }
                        .disabled(shield.relay == .rechecking || shield.relay == .paused)
                }
                if shield.relay.requested && shield.relayWatch == nil {
                    Text(L("События DNS/VPN недоступны; проверка смены сети ограничена событиями подключения и сна.","DNS/VPN events are unavailable; network-change checks are limited to connection and wake events.")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                if let error = shield.relayError {
                    Text(error).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
                    if shield.relay == .off { Button(L("Закрыть сообщение","Dismiss message")) { shield.relayError = nil } }
                }
                if shield.relay == .permission || shield.relay == .starting || shield.relay == .scopeMismatch || shield.relay == .unremoved || shield.relayError != nil {
                    Button(L("Открыть объекты входа","Open Login Items")) { SMAppService.openSystemSettingsLoginItems() }
                }
            }.font(.callout).padding(12).frame(maxWidth:.infinity,alignment:.leading)
        }
        .alert(L("Включить защиту DNS для сервисов?","Enable service DNS protection?"),isPresented:$confirming) {
            Button(L("Включить","Enable")) { shield.changeRelay(true) }
            Button(L("Отмена","Cancel"),role:.cancel) {}
        } message:{
            Text(L("Служба защищает только перечисленные зоны Apple, YouTube, Discord и GitHub, даже после выхода из Flow. Другие адреса остаются у DNS macOS; VPN может использовать собственные правила. Только запросы этих зон идут по HTTPS в Quad9, при сбое — в Cloudflare или Google. macOS попросит разрешение на фоновую работу. Если установлен профиль Flow DNS, сначала удали его. Перед включением и после него Flow проверит четыре фиксированных имени через системный DNS. Если доступ ухудшится или проверка не завершится, Flow попытается снять только свою новую регистрацию. Не закрывай приложение до результата; включение можно отменить. Пока Flow открыт, после смены сети/сна выполняются повторные проверки этих четырёх имён. При двойной потере ранее доступного имени Flow может снять только собственную регистрацию текущего запуска. Системный DNS может ответить из кэша; это не проверка HTTPS или маршрута VPN.",
                   "The service protects only the listed Apple, YouTube, Discord and GitHub zones, even after Flow quits. Other names remain with macOS DNS; VPNs may apply their own rules. Only requests for these zones go over HTTPS to Quad9, with Cloudflare and Google as backups. macOS requires background approval. Remove any Flow DNS profile first. Flow checks four fixed names through system DNS before and after activation. If availability worsens or the check cannot finish, Flow attempts to unregister only its newly added service. Keep Flow open until the result; you can cancel activation. While Flow is running, the four names are rechecked after network changes/wake. If a previously available name fails twice, Flow may remove only its own registration from this session. System DNS may return cached answers; this does not verify HTTPS or VPN routing."))
        }
    }
}
