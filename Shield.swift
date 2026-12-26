import Foundation
import Network

extension WebProbe {
    static let github = WebProbe(label:"GitHub",url:"https://github.com/robots.txt",status:200)
    static let shieldTargets:[WebProbe] = [.apple,.youtube,.discord,.github]
    // Keep the profile limited to the tested services and their asset hosts.
    var domains:[String] {
        return RelayConfig.publicScopesByService[label] ?? []
    }
    var homepage:URL? {
        guard let host = URL(string:url)?.host, !domains.isEmpty else { return nil }
        return URL(string:"https://"+host+"/")
    }
}

struct DNSPlan:Identifiable {
    let id = UUID()
    let primary:SecureResolver
    let allDomains:Bool
    let sites:[WebProbe]
    let assignments:[String:SecureResolver]
    let retry:[WebProbe]
    init(provider:SecureResolver,allDomains:Bool = false) {
        primary = provider
        self.allDomains = allDomains
        sites = WebProbe.shieldTargets
        assignments = [:]
        retry = []
    }
    init?(checks:[ShieldCheck]) {
        let affected = checks.filter { $0.canRecover }
        guard let first = affected.first else { return nil }
        primary = first.resolver
        allDomains = false
        // Do not set a site to a resolver that failed its test.
        let verified = checks.filter { $0.secureOK && !$0.certificateFailure && !$0.target.domains.isEmpty }
        sites = verified.map { $0.target }
        assignments = Dictionary(uniqueKeysWithValues:verified.map{ ($0.target.url,$0.resolver) })
        retry = affected.map { $0.target }
    }
    var providers:[SecureResolver] {
        SecureResolver.allCases.filter { provider in
            sites.contains { (assignments[$0.url] ?? primary) == provider }
        }
    }
    func targets(_ provider:SecureResolver) -> [WebProbe] {
        sites.filter { (assignments[$0.url] ?? primary) == provider }
    }
    var summary:String {
        if allDomains { return L("Все сайты","All sites")+" → "+primary.rawValue }
        return providers.map { provider in
            targets(provider).map{$0.label}.joined(separator:", ")+" → "+provider.rawValue
        }.joined(separator:"\n")
    }
    func profile() throws -> Data {
        let title = "Flow DNS · "+providers.map{$0.rawValue}.joined(separator:", ")
        let payloads:[[String:Any]] = try providers.map { provider in
            var dns:[String:Any] = [
                "DNSProtocol":"HTTPS","ServerURL":provider.endpoint,"ServerAddresses":provider.addresses
            ]
            if !allDomains {
                let matches = targets(provider).flatMap{$0.domains}
                guard !matches.isEmpty else { throw CocoaError(.fileWriteUnknown) }
                dns["SupplementalMatchDomains"] = matches
            }
            return [
                "PayloadType":"com.apple.dnsSettings.managed","PayloadVersion":1,
                "PayloadIdentifier":"local.flow.networkpanel.dns.settings."+provider.host,
                "PayloadUUID":UUID().uuidString,"PayloadDisplayName":"Flow DNS · "+provider.rawValue,
                "DNSSettings":dns
            ]
        }
        guard !payloads.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        let profile:[String:Any] = [
            "PayloadType":"Configuration","PayloadVersion":1,
            "PayloadIdentifier":"local.flow.networkpanel.dns",
            "PayloadUUID":"BF652900-D154-425C-8E04-4FB901285544",
            "PayloadScope":"System","PayloadRemovalDisallowed":false,
            "PayloadDisplayName":title,"PayloadContent":payloads,
            "PayloadDescription":L("DNS через HTTPS. Для отмены удали этот профиль.","DNS over HTTPS. Remove this profile to undo.")+"\n"+summary
        ]
        return try PropertyListSerialization.data(fromPropertyList:profile,format:.xml,options:0)
    }
}

enum ShieldRoute:Equatable {
    case tunnel, network, unknown
    static func classify(_ output:String) -> Self {
        guard let line = output.split(separator:"\n").first(where:{$0.trimmingCharacters(in:.whitespaces).hasPrefix("interface:")}),
              let name = line.split(separator:":").last?.trimmingCharacters(in:.whitespaces) else { return .unknown }
        if name.range(of:"^(utun|ppp|ipsec)[0-9]+$",options:.regularExpression) != nil { return .tunnel }
        if name.range(of:"^en[0-9]+$",options:.regularExpression) != nil { return .network }
        return .unknown
    }
    var title:String {
        switch self {
        case .tunnel:return L("Туннель","Tunnel")
        case .network:return L("Интерфейс сети","Network adapter")
        case .unknown:return L("Неизвестно","Unknown")
        }
    }
}

struct ShieldProbe {
    let code:Int32
    let status:Int
    let route:ShieldRoute
    let connected:Bool
    var endpointID:Int?
    let times:Milestones
    init(_ code:Int32,_ status:Int,_ route:ShieldRoute = .unknown,connected:Bool = false,times:Milestones = Milestones()) {
        self.times = times
        self.code = code; self.status = status; self.route = route
        self.connected = connected || status > 0
    }
    static func fetch(_ target:WebProbe,via resolver:SecureResolver? = nil) -> Self {
        fetch(target,via:resolver,head:false)
    }
    static func fetch(_ target:WebProbe,via resolver:SecureResolver? = nil,head:Bool,ipv6:Bool = false,interface:String? = nil) -> Self {
        guard !Task.isCancelled else { return Self(-1,0) }
        var args = ["-q","--silent",ipv6 ? "--ipv6":"--ipv4","--noproxy","*","--max-time","6","--max-filesize","262144",
                    "--output","/dev/null","--write-out",Self.format + (interface == nil ? "" : "|%{local_ip}")]
        if let interface {
            guard TunnelAudit.valid(interface) else { return Self(45,0) }
            args += ["--interface","if!"+interface]
        }
        if head { args += ["--head"] }
        if let resolver {
            // Bootstrap DoH without a plaintext lookup of the resolver. curl checks both TLS certificates.
            args += ["--resolve",resolver.host+":443:"+resolver.addresses.joined(separator:","),
                     "--doh-url",resolver.endpoint]
        }
        let (code,raw) = runShieldCurl(args + [target.url])
        var output = raw
        if let interface {
            guard let separator = raw.lastIndex(of:"|") else { return Self(45,0) }
            let local = String(raw[raw.index(after:separator)...])
            output = String(raw[..<separator])
            if code == 0 || !local.isEmpty {
                let (status,listing) = command("/sbin/ifconfig",[interface],timeout:3,outputLimit:32_000)
                guard status == 0, TunnelAudit.owns(local,listing) else { return Self(45,0) }
            }
        }
        return parse(code,output) { ip in
            let family = ipv6 ? "-inet6" : "-inet"
            // Post-request routing table estimate, not proof of the socket or DNS path.
            let (status,output) = command("/sbin/route",["-n","get",family,ip],timeout:2,outputLimit:32_000)
            return status == 0 ? ShieldRoute.classify(output) : .unknown
        }
    }
}

struct ShieldCheck {
    let target:WebProbe
    let system:ShieldProbe
    let secure:ShieldProbe
    let resolver:SecureResolver
    var ipv6:ShieldProbe?
    var primaryFailure:ShieldProbe?
    var confirmed = false
    mutating func confirm(_ second:ShieldProbe) {
        guard normalOK else { return }
        if second.code == 0 && second.status == target.status {
            confirmed = true
        } else {
            self = ShieldCheck(target:target,system:second,secure:secure,resolver:resolver,ipv6:ipv6,primaryFailure:primaryFailure)
        }
    }
    var normalOK:Bool { system.code == 0 && system.status == target.status }
    var secureOK:Bool { secure.code == 0 && secure.status == target.status }
    var dnsDifference:Bool { system.code == 6 && secureOK }
    var canRecover:Bool {
        secureOK && !certificateFailure && !target.domains.isEmpty && (system.code == 6 || system.code == 7 || (system.code == 28 && !system.connected))
    }
    var interrupted:Bool { [28,52,56].contains(system.code) }
    var certificateFailure:Bool { system.certificate || secure.certificate || ipv6?.certificate == true }
    static func run(_ target:WebProbe,preferred:SecureResolver,fallback:Bool,compareIPv6:Bool = false,
                    fetch6:(WebProbe)->ShieldProbe = { fetchTarget in ShieldProbe.fetch(fetchTarget,head:false,ipv6:true) },
                    fetch:(WebProbe,SecureResolver?) -> ShieldProbe = ShieldProbe.fetch) -> Self {
        if Task.isCancelled { return Self(target:target,system:ShieldProbe(-1,0),secure:ShieldProbe(-1,0),resolver:preferred) }
        let normal = fetch(target,nil)
        if Task.isCancelled { return Self(target:target,system:normal,secure:ShieldProbe(-1,0),resolver:preferred) }
        var provider = preferred
        var secure = fetch(target,provider)
        var primary:ShieldProbe?
        // Retry the diagnostic only. Never change a user's DNS provider silently.
        if fallback && !secure.connected && [6,28].contains(secure.code) && !Task.isCancelled {
            primary = secure
            provider = preferred == .quad9 ? .cloudflare : .quad9
            secure = fetch(target,provider)
        }
        let other = compareIPv6 && normal.transportFailure && !secure.certificate && !Task.isCancelled ? fetch6(target) : nil
        return Self(target:target,system:normal,secure:secure,resolver:provider,ipv6:other,primaryFailure:primary)
    }
}

struct ShieldResult {
    let checks:[ShieldCheck]
    let date = Date()
    var automatic = false
    var tunnel:TunnelAudit?
    enum Finding { case certificate, dns, interrupted, unreachable, partial, resolver, passed }
    var recovery:DNSPlan? { finding == .certificate ? nil : DNSPlan(checks:checks) }
    var finding:Finding {
        if tunnel?.certificate == true || checks.contains(where:{$0.certificateFailure}) { return .certificate }
        if checks.contains(where:{$0.dnsDifference}) { return .dns }
        if checks.contains(where:{$0.interrupted}) { return .interrupted }
        if !checks.contains(where:{$0.normalOK || $0.secureOK}) { return .unreachable }
        if checks.contains(where:{!$0.normalOK}) { return .partial }
        if checks.contains(where:{!$0.secureOK}) { return .resolver }
        return .passed
    }
    var title:String {
        switch finding {
        case .certificate:return L("Не удалось проверить сертификат","Certificate check failed")
        case .dns:return L("Возможен сбой DNS","Possible DNS issue")
        case .interrupted:return L("Запрос прервался или истекло время","Request interrupted or timed out")
        case .unreachable:return L("Сайты не прошли проверку","All site checks failed")
        case .partial:return L("Часть сайтов не отвечает как обычно","Some sites responded unexpectedly")
        case .resolver:return L("Проверь защищённый DNS","Check encrypted DNS")
        case .passed:return L("Все сайты ответили","All sites responded")
        }
    }
    var advice:String {
        let names = checks.filter{$0.dnsDifference}.map{$0.target.label}.joined(separator:", ")
        switch finding {
        case .certificate:return L("Проверь дату и время на Mac. Повтори тест в другой сети. Не игнорируй предупреждение браузера.",
                                    "Check your Mac’s date and time. Retry on another network. Keep browser security warnings enabled.")
        case .dns:return L("\(names) отвечает через защищённый DNS. Попробуй автозащиту или выбери профиль для этих сайтов.",
                          "\(names) responded using encrypted DNS. Try automatic protection or a profile for these sites.")
        case .interrupted:return L("Повтори проверку. Если сбой повторяется только с VPN, выбери другой сервер в Happ. Если и без VPN, попробуй другую сеть.",
                                   "Retry. If this only happens with VPN, try another Happ server. If it also happens without VPN, try a different network.")
        case .unreachable:return L("Открой сайт в Safari и проверь, нужен ли вход в Wi-Fi. Если Safari работает, повтори тест позже. По этим данным нельзя установить причину.",
                                  "Open Safari and check for a Wi-Fi sign-in screen. If browsing works, retry later. These results don’t establish a cause.")
        case .partial:return L("Открой проблемный сайт в браузере. Если он работает, настройку можно оставить. Иначе сравни результат в другой сети.",
                              "Open the affected site in a browser. If it works, keep your settings. Otherwise compare on another network.")
        case .resolver:return L("Обычные запросы прошли. Выбери другой DNS для проверки и повтори тест. Возможна проблема с доступом к серверу DNS.",
                               "Normal requests worked. Try a different test provider. The DNS server may be unreachable.")
        case .passed:return L("Обычные запросы и проверка с зашифрованным DNS прошли. Системные настройки не менялись.",
                             "Both regular and encrypted DNS tests worked. No system settings were changed.")
        }
    }
}

final class FlowShield:ObservableObject {
    @Published var provider = SecureResolver(rawValue:UserDefaults.standard.string(forKey:"shieldProvider") ?? "") ?? .quad9 {
        didSet { UserDefaults.standard.set(provider.rawValue,forKey:"shieldProvider"); reset() }
    }
    @Published var fallback = UserDefaults.standard.bool(forKey:"shieldRetry") {
        didSet { UserDefaults.standard.set(fallback,forKey:"shieldRetry"); reset() }
    }
    @Published var relay = RelayState.off
    @Published var relayError:String?
    @Published var changingRelay = false
    var relayProbe:Task<Void,Never>?
    var relayActivationWork:Task<Void,Never>?
    @Published var relayActivationPhase:String?
    var relayMonitorGate = RelayMonitorPolicy.Gate()
    var relayMonitorTask:Task<Void,Never>?
    var relayRecoveryProbe:Task<RelayActivationPolicy.Evidence,Never>?
    var relayMonitorBaseline:RelayActivationPolicy.Evidence?
    var relayOwnedPort:Int?
    var relayEnvironmentRevision:UInt64 = 0
    var relayActivationNetworkChanged = false
    var relayMonitorConcern = false
    @Published var relayCleaningUp = false
    @Published var relayMonitorNotice:String?
    var relayWatch:RelayNetworkWatch?
    var relayContextChanged:(()->Void)?
    var relaySimulation:Bool { simulation }
    @Published var section = 0
    @Published var auditTab = 0
    @Published var routeHost = ""
    var routeOrigin = 1
    func leaveDetail() { section = section == 6 ? routeOrigin : 0 }
    @Published var journal = [NetworkEvent]()
    @Published var comparison = ""
    @Published var profileVerification = false
    @Published var verificationWarning:String?
    var previous:ShieldResult?
    var previousRevision = 0
    @Published var compareTunnel = (UserDefaults.standard.object(forKey:"shieldHapp") as? Bool) ?? true {
        didSet { if !simulation { UserDefaults.standard.set(compareTunnel,forKey:"shieldHapp") }; reset() }
    }
    @Published var allDomains = false
    @Published var verifying = false
    @Published var restored = [WebProbe]()
    @Published var pending = [WebProbe]()
    private var verification:Task<Void,Never>?
    @Published private(set) var networkRevision = 0
    @Published var result:ShieldResult?
    @Published var checking = false
    @Published var online:Bool?
    @Published var lastDrop:Date?
    private let monitor = NWPathMonitor()
    private var lastPath:NWPath?
    private var work:Task<Void,Never>?
    private var expiry:DispatchWorkItem?
    // No traffic to the test set until the user chooses a schedule or requests a check.
    private let simulation:Bool
    init(simulation:Bool = false) {
        self.simulation = simulation
        cadence = simulation ? 0 : Self.allowedCadence(UserDefaults.standard.integer(forKey:"shieldMinutes"))
    }
    @Published private(set) var cadence:Int {
        didSet { if !simulation { UserDefaults.standard.set(cadence,forKey:"shieldMinutes") } }
    }
    @Published var compareIPv6 = UserDefaults.standard.bool(forKey:"shieldCompare6") {
        didSet { UserDefaults.standard.set(compareIPv6,forKey:"shieldCompare6"); reset() }
    }
    @Published private(set) var finishedCount = 0
    @Published private(set) var automaticRun = false
    @Published private(set) var savingData = false
    @Published private(set) var supportsIPv6 = false
    @Published private(set) var nextRun:Date?
    @Published var focusedSite:String?
    private var asleep = false
    var canVerifyRelay:Bool { !asleep && !simulation }
    private var scheduled:Task<Void,Never>?
    private var lastAutomatic:Date?
    static func allowedCadence(_ n:Int) -> Int { [5,15,30].contains(n) ? n : 0 }
    var canSchedule:Bool {
        cadence > 0 && online == true && !savingData && !asleep && !changingRelay && !CommandLine.arguments.contains("--preview")
    }
    @MainActor func changeCadence(_ n:Int) {
        cadence = Self.allowedCadence(n)
        if cadence == 0 && checking && automaticRun { reset() }
        schedule(soon:true)
    }
    func suspend() {
        guard !asleep else { return }
        asleep = true
        pauseRelayLifecycle()
        reset()
        networkRevision += 1
        schedule()
    }
    func resume() {
        guard asleep else { return }
        asleep = false
        if !simulation { relayNetworkDidChange() }
        schedule(soon:true)
    }
    func schedule(soon:Bool = false,recheck:Bool = false) {
        scheduled?.cancel()
        scheduled = nil
        nextRun = nil
        guard canSchedule else { return }
        let interval = Double(cadence*60)
        let since = max(0,Date().timeIntervalSince(lastAutomatic ?? .distantPast))
        let delay = recheck ? 20 : soon ? max(5,60-since) : interval
        nextRun = Date().addingTimeInterval(delay)
        guard !simulation else { return }
        scheduled = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds:UInt64(delay*1e9)) } catch { return }
            guard let self else { return }
            self.nextRun = nil
            guard self.canSchedule else { return }
            guard !self.checking && !self.verifying else { self.schedule(); return }
            self.test(automatic:true,confirming:recheck)
        }
    }
    func start() {
        guard !simulation else { return }
        relayWatch = RelayNetworkWatch { [weak self] event in
            self?.relayContextChanged?()
            self?.relayNetworkDidChange(external:event.external,ownRegistration:event.ownRegistration)
        }
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self, self.lastPath != path else { return }
                if self.lastPath != nil {
                    self.relayContextChanged?()
                    self.networkRevision += 1
                    self.record(path.status == .satisfied ? L("Изменение сети","Path change") : L("Связь потеряна","Connection lost"),
                                L("Следующая проверка сравнит результаты.","The next check will compare results."))
                    self.reset(keepVerification:self.verifying && path.status == .satisfied && !path.isConstrained && !path.isExpensive)
                }
                // NWPath equality can also change because the newly registered
                // DNS service changed resolver availability. Treat only a
                // substantive link/route-capability change here as an activation
                // invalidation; the dynamic-store watcher sees external DNS
                // and VPN changes independently.
                let linkChanged = self.lastPath.map { old in
                    old.status != path.status || old.supportsIPv4 != path.supportsIPv4 ||
                    old.supportsIPv6 != path.supportsIPv6 || old.isConstrained != path.isConstrained ||
                    old.isExpensive != path.isExpensive || Set(old.availableInterfaces.map(\.index)) != Set(path.availableInterfaces.map(\.index)) ||
                    [NWInterface.InterfaceType.wifi,.cellular,.wiredEthernet,.loopback,.other].contains { old.usesInterfaceType($0) != path.usesInterfaceType($0) }
                } ?? false
                self.lastPath = path
                let connected = path.status == .satisfied
                if self.online == true && !connected { self.lastDrop = Date() }
                self.online = connected
                self.supportsIPv6 = path.supportsIPv6
                self.savingData = path.isConstrained || path.isExpensive
                // New connectivity is installed before invalidating/rechecking
                // the DNS service, not after launching a stale marker worker.
                self.relayNetworkDidChange(external:linkChanged)
                self.schedule(soon:true)
            }
        }
        monitor.start(queue:DispatchQueue(label:"flow.shield.path",qos:.utility))
    }
    func reset(keepVerification:Bool = false) {
        if !keepVerification {
            verification?.cancel()
            verification = nil
            verifying = false
            pending = []
            verificationWarning = nil
        }
        restored = []
        expiry?.cancel()
        work?.cancel()
        work = nil
        result = nil
        focusedSite = nil
        finishedCount = 0
        checking = false
        automaticRun = false
    }
    // A successful NSWorkspace.open only means macOS opened the profile.
    // Verify the ordinary path separately, without forcing a resolver or IP.
    @MainActor func verifyAccess(_ targets:[WebProbe],delays:[UInt64] = [0,2,5,10],profile:Bool = false,
                                 fetch:@escaping @Sendable (WebProbe) -> ShieldProbe = { ShieldProbe.fetch($0) }) {
        reset()
        guard !targets.isEmpty else { return }
        section = 0
        pending = targets
        profileVerification = profile
        verifying = true
        verification = Task {
            var prior = Set<String>()
            var revision = networkRevision
            for delay in delays {
                do { try await Task.sleep(nanoseconds:delay*1_000_000_000) } catch { return }
                let generation = networkRevision
                if revision != generation { prior = []; revision = generation }
                let results = await withTaskGroup(of:(String,ShieldProbe).self) { group in
                    for site in targets {
                        group.addTask(priority:.utility) { (site.url,fetch(site)) }
                    }
                    var samples = [String:ShieldProbe]()
                    for await (url,probe) in group { samples[url] = probe }
                    return samples
                }
                guard !Task.isCancelled else { return }
                guard generation == networkRevision else { continue }
                let success = Set(targets.filter { results[$0.url]?.code == 0 && results[$0.url]?.status == $0.status }.map(\.url))
                restored = targets.filter { prior.contains($0.url) && success.contains($0.url) }
                prior = success
                pending = targets.filter { site in !restored.contains { $0.url == site.url } }
                if let stop = results.values.first(where:{$0.certificate}) ?? results.values.first(where:{$0.status == 429}) {
                    verificationWarning = stop.guidance
                    break
                }
                if pending.isEmpty { break }
            }
            let names = (pending.isEmpty ? restored : pending).map(\.label).joined(separator:", ")
            record(pending.isEmpty ? L("Два ответа подряд","Two consecutive replies") : L("Доступ не подтверждён","Access unconfirmed"),names,pending.isEmpty)
            verifying = false
            verification = nil
            expire()
        }
    }
    @MainActor static func testSchedule() async {
        await RelayActivationPolicy.test()
        await RelayMonitorPolicy.test()
        let shield = FlowShield(simulation:true)
        // A simulated sleep cancels marker, monitor, and pending activation
        // work, invalidates generation, and preserves only session evidence.
        shield.relay = .answering(.quad9)
        shield.relayMonitorBaseline = ["www.apple.com":1]
        let (token,_) = shield.relayMonitorGate.request(now:0)
        let marker = Task { try? await Task.sleep(nanoseconds:5_000_000_000); return () }
        let follow = Task { try? await Task.sleep(nanoseconds:5_000_000_000); return () }
        let activation = Task { try? await Task.sleep(nanoseconds:5_000_000_000); return () }
        shield.relayProbe = marker; shield.relayMonitorTask = follow; shield.relayActivationWork = activation
        shield.suspend()
        precondition(marker.isCancelled && follow.isCancelled && activation.isCancelled && shield.relayActivationNetworkChanged)
        precondition(!shield.relayMonitorGate.current(token) && shield.relay == .paused && shield.relayMonitorBaseline != nil)
        await marker.value; await follow.value; await activation.value
        shield.relayActivationWork = nil; shield.relay = .off; shield.relayMonitorBaseline = nil; shield.resume()
        let failed:Runner = { target,provider,_,v6 in
            precondition(!v6)
            return ShieldCheck(target:target,system:ShieldProbe(7,0),secure:ShieldProbe(7,0),resolver:provider)
        }
        shield.online = true
        shield.test(automatic:true,run:failed)
        precondition(shield.work == nil)
        shield.changeCadence(5)
        precondition(shield.nextRun != nil)
        shield.test(automatic:true,run:failed)
        await shield.work?.value
        precondition(shield.result?.widespread == true && shield.finishedCount == 4)
        precondition((18...21).contains(shield.nextRun!.timeIntervalSinceNow))
        shield.test(automatic:true,confirming:true,run:failed)
        await shield.work?.value
        precondition((295...301).contains(shield.nextRun!.timeIntervalSinceNow))
        shield.suspend()
        precondition(shield.result == nil && shield.nextRun == nil)
        shield.resume()
        shield.savingData = true
        shield.schedule()
        precondition(shield.nextRun == nil)
        shield.savingData = false
        shield.test(automatic:true,run:failed)
        let pending = shield.work
        shield.changeCadence(0)
        await pending?.value
        precondition(shield.result == nil && !shield.checking && shield.nextRun == nil)
        shield.test(run:{ target,provider,_,_ in
            let ok = ShieldProbe(0,target.status)
            return ShieldCheck(target:target,system:ok,secure:ok,resolver:provider)
        })
        await shield.work?.value
        precondition(shield.result?.finding == .passed && shield.nextRun == nil)
        precondition(shield.result?.checks.allSatisfy(\.confirmed) == true)
        precondition(shield.journal.count == 4 && !shield.comparison.isEmpty)
        shield.verifyAccess([.github],delays:[0],fetch:{_ in ShieldProbe(0,200)})
        await shield.verification?.value
        precondition(shield.restored.isEmpty && shield.pending.count == 1)
        shield.verifyAccess([.github],delays:[0,0],fetch:{_ in ShieldProbe(0,200)})
        await shield.verification?.value
        precondition(shield.restored.count == 1 && shield.pending.isEmpty)
        shield.verifyAccess([.github],delays:[0,0],fetch:{_ in ShieldProbe(60,0)})
        await shield.verification?.value
        precondition(shield.restored.isEmpty && shield.pending.count == 1 && shield.verificationWarning != nil)
        shield.verifyAccess([.github],delays:[1,1],fetch:{_ in ShieldProbe(0,200)})
        let running = shield.verification
        shield.suspend()
        await running?.value
        precondition(shield.restored.isEmpty && shield.pending.isEmpty && !shield.verifying)
        shield.clearHistory()
        shield.reset()
    }
    private func expire() {
        let clear = DispatchWorkItem { [weak self] in self?.reset() }
        expiry = clear
        DispatchQueue.main.asyncAfter(deadline:.now()+Double(result?.automatic == true ? max(300,60*cadence+30) : 300),execute:clear)
    }
    @MainActor func stop() {
        reset()
        schedule()
    }
    typealias Runner = @Sendable (WebProbe,SecureResolver,Bool,Bool) -> ShieldCheck
    @MainActor func test(automatic:Bool = false,confirming:Bool = false,run:Runner? = nil) {
        guard !simulation || run != nil else { return }
        guard !checking, !automatic || canSchedule else { return }
        reset()
        checking = true
        automaticRun = automatic
        if automatic { lastAutomatic = Date() }
        let v6 = !automatic && compareIPv6 && supportsIPv6
        schedule()
        let selected = provider, retry = fallback
        let recent = previous.map { Date().timeIntervalSince($0.date) < 1800 } ?? false
        let recheck = Set((previous?.failures ?? []).filter {
            $0.system.transportFailure && !$0.certificateFailure && recent
        }.map(\.target.url))
        let useTunnel = !simulation && run == nil && !automatic && compareTunnel &&
            !(UserDefaults.standard.stringArray(forKey:"hiddenServices") ?? []).contains(Service.vpn.id)
        work = Task { [self] in
            async let tunnel = TunnelAudit.current(useTunnel)
            let targets = WebProbe.shieldTargets
            let checks = await withTaskGroup(of:(Int,ShieldCheck).self) { group in
                for (index,target) in targets.enumerated() {
                    group.addTask(priority:.utility) {
                        var row = run?(target,selected,retry,v6) ?? ShieldCheck.run(target,preferred:selected,fallback:retry,compareIPv6:v6)
                        if recheck.contains(target.url) && row.normalOK && !row.certificateFailure && row.secure.status != 429 {
                            if run == nil { try? await Task.sleep(nanoseconds:1_000_000_000) }
                            if !Task.isCancelled {
                                row.confirm(run?(target,selected,retry,v6).system ?? ShieldProbe.fetch(target))
                            }
                        }
                        return (index,row)
                    }
                }
                var rows = [(Int,ShieldCheck)]()
                for await row in group {
                    guard !Task.isCancelled else { group.cancelAll(); break }
                    rows.append(row)
                    finishedCount = rows.count
                }
                return rows.sorted{$0.0 < $1.0}.map{$0.1}
            }
            guard !Task.isCancelled else { return }
            let report = await ShieldResult(checks:checks,automatic:automatic,tunnel:tunnel)
            guard !Task.isCancelled else { return }
            remember(report)
            result = report
            if automatic && !confirming && checks.contains(where:{$0.system.transportFailure}) &&
               !checks.contains(where:{$0.certificateFailure || $0.system.status == 429 || $0.secure.status == 429}) {
                schedule(recheck:true)
            }
            if !simulation { refreshRelay() }
            checking = false
            work = nil
            expire()
        }
    }
}

func testShield() throws {
    precondition(SiteCheck.domain("https://GitHub.com/org/repo?private=yes#secret") == "github.com")
    for invalid in ["http://user:pass@example.com","localhost","x.local","fe80::1","127.0.0.1","example.com:8080","a..com","file:///test"] {
        precondition(SiteCheck.domain(invalid) == nil)
    }
    func diagnosis(_ code:Int32,_ status:Int) -> SiteCheck.Diagnosis {
        SiteCheck(host:"github.com",system:ShieldProbe(code,status),secure:ShieldProbe(0,200),provider:.quad9).diagnosis
    }
    precondition(diagnosis(6,0) == .dns && diagnosis(60,0) == .certificate && diagnosis(0,403) == .web)
    precondition(diagnosis(28,0) == .timeout && diagnosis(0,200) == .success && diagnosis(7,0) == .connection)
    for provider in SecureResolver.allCases {
        let data = try DNSPlan(provider:provider).profile()
        let root = try PropertyListSerialization.propertyList(from:data,format:nil) as! [String:Any]
        let payload = root["PayloadContent"] as! [[String:Any]]
        precondition(root["PayloadType"] as? String == "Configuration" && root["PayloadRemovalDisallowed"] as? Bool == false)
        precondition(payload.count == 1 && payload[0]["PayloadType"] as? String == "com.apple.dnsSettings.managed")
        let dns = payload[0]["DNSSettings"] as! [String:Any]
        precondition(dns["DNSProtocol"] as? String == "HTTPS" && dns["ServerURL"] as? String == provider.endpoint)
        precondition(dns["ServerAddresses"] as? [String] == provider.addresses)
    }
    let expectedHosts = ["www.apple.com","www.youtube.com","discord.com","github.com"]
    precondition(WebProbe.shieldTargets.compactMap { $0.homepage?.host } == expectedHosts)
    let scoped = try DNSPlan(provider:.quad9).profile()
    func settings(_ data:Data) throws -> [[String:Any]] {
        let root = try PropertyListSerialization.propertyList(from:data,format:nil) as! [String:Any]
        return (root["PayloadContent"] as! [[String:Any]]).map { $0["DNSSettings"] as! [String:Any] }
    }
    let domains = try settings(scoped)[0]["SupplementalMatchDomains"] as! [String]
    for host in expectedHosts + ["api.github.com","raw.githubusercontent.com","assets.githubassets.com"] {
        precondition(domains.contains { host == $0 || host.hasSuffix("."+$0) })
    }
    precondition(!domains.contains("") && !domains.contains("com") && domains.count == Set(domains).count)
    let global = try settings(DNSPlan(provider:.cloudflare,allDomains:true).profile())
    precondition(global[0]["SupplementalMatchDomains"] == nil)
    precondition(ShieldRoute.classify("  interface: utun5\n flags: UP") == .tunnel)
    precondition(ShieldRoute.classify("interface: en0") == .network)
    precondition(ShieldRoute.classify("interface: bridge0") == .unknown)
    precondition(ShieldRoute.classify("") == .unknown)
    let good = ShieldProbe(0,200,.network), missing = ShieldProbe(6,0)
    func finding(_ normal:ShieldProbe,_ doh:ShieldProbe) -> ShieldResult.Finding {
        ShieldResult(checks:[ShieldCheck(target:.apple,system:normal,secure:doh,resolver:.quad9)]).finding
    }
    precondition(finding(good,good) == .passed)
    precondition(finding(missing,good) == .dns)
    precondition(finding(missing,missing) == .unreachable)
    precondition(finding(ShieldProbe(60,0),good) == .certificate)
    precondition(finding(ShieldProbe(28,0),good) == .interrupted)
    precondition(finding(ShieldProbe(0,403),good) == .partial)
    precondition(finding(good,missing) == .resolver)
    for retry in [false,true] {
        var calls = [SecureResolver?]()
        let result = ShieldCheck.run(.apple,preferred:.quad9,fallback:retry,fetch:{ _,resolver in
            calls.append(resolver)
            return resolver == .quad9 ? missing : good
        })
        precondition(calls == (retry ? [nil,.quad9,.cloudflare] : [nil,.quad9]))
        precondition(result.secureOK == retry)
    }
    let outage = ShieldCheck.run(.github,preferred:.quad9,fallback:true,fetch:{ _,resolver in
        resolver == .cloudflare ? good : missing
    })
    let healthy = ShieldCheck(target:.apple,system:good,secure:good,resolver:.quad9)
    let blocked = ShieldCheck(target:.discord,system:missing,secure:missing,resolver:.google)
    let badTLS = ShieldCheck(target:.github,system:ShieldProbe(60,0),secure:good,resolver:.quad9)
    precondition(DNSPlan(checks:[healthy,blocked,badTLS]) == nil)
    let fix = DNSPlan(checks:[outage,healthy,blocked])!
    precondition(fix.retry.map{$0.label} == ["GitHub"])
    let payloads = try settings(fix.profile())
    precondition(payloads.count == 2)
    for payload in payloads {
        let names = payload["SupplementalMatchDomains"] as! [String]
        precondition(!names.contains("discord.com"))
        if names.contains("github.com") {
            precondition(payload["ServerURL"] as? String == SecureResolver.cloudflare.endpoint)
        } else { precondition(names == ["www.apple.com"]) }
    }
    let tls = ShieldCheck.run(.apple,preferred:.cloudflare,fallback:true,fetch:{ _,_ in ShieldProbe(60,0) })
    precondition(tls.resolver == .cloudflare)
}
