import Foundation
import Network

extension WebProbe {
    static let github = WebProbe(label:"GitHub",url:"https://github.com/robots.txt",status:200)
    static let shieldTargets:[WebProbe] = [.apple,.youtube,.discord,.github]
    // Keep the profile limited to the tested services and their asset hosts.
    var domains:[String] {
        switch url {
        case Self.github.url: return ["github.com","githubusercontent.com","githubassets.com"]
        case Self.youtube.url: return ["youtube.com","youtu.be","ytimg.com","googlevideo.com"]
        case Self.discord.url: return ["discord.com","discord.gg","discordapp.com","discordapp.net"]
        case Self.apple.url: return ["www.apple.com"]
        default: return []
        }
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
    init(_ code:Int32,_ status:Int,_ route:ShieldRoute = .unknown,connected:Bool = false) {
        self.code = code; self.status = status; self.route = route
        self.connected = connected || status > 0
    }
    static func fetch(_ target:WebProbe,via resolver:SecureResolver? = nil) -> Self {
        fetch(target,via:resolver,head:false)
    }
    static func fetch(_ target:WebProbe,via resolver:SecureResolver? = nil,head:Bool) -> Self {
        var args = ["-q","--silent","--ipv4","--noproxy","*","--max-time","6","--max-filesize","262144",
                    "--output","/dev/null","--write-out","%{http_code} %{remote_ip}"]
        if head { args += ["--head"] }
        if let resolver {
            // Bootstrap DoH without a plaintext lookup of the resolver. curl checks both TLS certificates.
            args += ["--resolve",resolver.host+":443:"+resolver.addresses.joined(separator:","),
                     "--doh-url",resolver.endpoint]
        }
        let (code,output) = command("/usr/bin/curl",args + [target.url])
        let fields = output.split(separator:" ")
        let http = fields.first.flatMap { Int($0) } ?? 0
        guard fields.count == 2, IPv4Address(String(fields[1])) != nil else { return Self(code,http) }
        // Only inspect the kernel route to the peer of the ordinary request. Do not store the address.
        let route = resolver == nil ? ShieldRoute.classify(command("/sbin/route",["-n","get",String(fields[1])]).1) : .unknown
        return Self(code,http,route,connected:true)
    }
}

struct ShieldCheck {
    let target:WebProbe
    let system:ShieldProbe
    let secure:ShieldProbe
    let resolver:SecureResolver
    var normalOK:Bool { system.code == 0 && system.status == target.status }
    var secureOK:Bool { secure.code == 0 && secure.status == target.status }
    var dnsDifference:Bool { system.code == 6 && secureOK }
    var canRecover:Bool {
        secureOK && !target.domains.isEmpty && [6,7,28,52,56].contains(system.code)
    }
    var interrupted:Bool { [28,52,56].contains(system.code) }
    var certificateFailure:Bool { [51,60].contains(system.code) || [51,60].contains(secure.code) }
    var explanation:String {
        let path:String
        switch system.route {
        case .tunnel:
            path = L("Для адреса сайта macOS выбрала туннель. Приложение VPN само решает, куда направить запрос дальше.",
                     "macOS chose a tunnel for this address. The VPN app controls the next hop.")
        case .network:
            path = L("Для адреса сайта macOS выбрала обычный сетевой адаптер. Маршрут за пределами Mac неизвестен.",
                     "macOS chose a regular network adapter. The path beyond this Mac is unknown.")
        case .unknown:
            path = L("Не удалось определить маршрут к адресу сайта. Повтори проверку после подключения к сети.",
                     "The route could not be determined. Reconnect and check again.")
        }
        func describe(_ probe:ShieldProbe) -> String {
            if probe.code == 0 && probe.status == target.status { return L("сайт ответил","site responded") }
            if probe.code == 6 { return L("не удалось найти адрес сайта","could not resolve the site address") }
            if probe.code == 28 { return L("нет ответа за 6 секунд","no reply in 6 seconds") }
            return target.interpret(probe.code,"\(probe.status) 0").advice ?? L("Нет ответа","No response")
        }
        return [target.label,L("Обычный запрос — ","Normal request — ")+describe(system),
                resolver.rawValue+" (DoH) — "+describe(secure),path].joined(separator:"\n\n")
    }
    static func run(_ target:WebProbe,preferred:SecureResolver,fallback:Bool,
                    fetch:(WebProbe,SecureResolver?) -> ShieldProbe = ShieldProbe.fetch) -> Self {
        let normal = fetch(target,nil)
        if Task.isCancelled { return Self(target:target,system:normal,secure:ShieldProbe(-1,0),resolver:preferred) }
        var provider = preferred
        var secure = fetch(target,provider)
        // Retry the diagnostic only. Never change a user's DNS provider silently.
        if fallback && !secure.connected && [6,28].contains(secure.code) && !Task.isCancelled {
            provider = preferred == .quad9 ? .cloudflare : .quad9
            secure = fetch(target,provider)
        }
        return Self(target:target,system:normal,secure:secure,resolver:provider)
    }
}

struct ShieldResult {
    let checks:[ShieldCheck]
    let date = Date()
    enum Finding { case certificate, dns, interrupted, unreachable, partial, resolver, passed }
    var recovery:DNSPlan? { DNSPlan(checks:checks) }
    var finding:Finding {
        if checks.contains(where:{$0.certificateFailure}) { return .certificate }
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
    @Published var section = 0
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
    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self, self.lastPath != path else { return }
                if self.lastPath != nil {
                    self.networkRevision += 1
                    self.reset(keepVerification:self.verifying)
                }
                self.refreshRelay()
                self.lastPath = path
                let connected = path.status == .satisfied
                if self.online == true && !connected { self.lastDrop = Date() }
                self.online = connected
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
        }
        restored = []
        expiry?.cancel()
        work?.cancel()
        work = nil
        result = nil
        checking = false
    }
    // A successful NSWorkspace.open only means macOS opened the profile.
    // Verify the ordinary path separately, without forcing a resolver or IP.
    @MainActor func verifyAccess(_ targets:[WebProbe],delays:[UInt64] = [8,12,20,40],
                                 fetch:@escaping @Sendable (WebProbe) -> ShieldProbe = { ShieldProbe.fetch($0) }) {
        reset()
        guard !targets.isEmpty else { return }
        section = 0
        pending = targets
        verifying = true
        verification = Task {
            for delay in delays {
                do { try await Task.sleep(nanoseconds:delay*1_000_000_000) } catch { return }
                let generation = networkRevision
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
                restored = targets.filter { results[$0.url]?.code == 0 && results[$0.url]?.status == $0.status }
                pending = targets.filter { site in !restored.contains { $0.url == site.url } }
                if pending.isEmpty || results.values.contains(where:{[51,60].contains($0.code)}) { break }
            }
            verifying = false
            verification = nil
            expire()
        }
    }
    private func expire() {
        let clear = DispatchWorkItem { [weak self] in self?.reset() }
        expiry = clear
        DispatchQueue.main.asyncAfter(deadline:.now()+300,execute:clear)
    }
    @MainActor func test() {
        guard !checking else { return }
        reset()
        checking = true
        let selected = provider, retry = fallback
        work = Task { [self] in
            let targets = WebProbe.shieldTargets
            let checks = await withTaskGroup(of:(Int,ShieldCheck).self) { group in
                for (index,target) in targets.enumerated() {
                    group.addTask(priority:.utility) {
                        (index,ShieldCheck.run(target,preferred:selected,fallback:retry))
                    }
                }
                var rows = [(Int,ShieldCheck)]()
                for await row in group { rows.append(row) }
                return rows.sorted{$0.0 < $1.0}.map{$0.1}
            }
            guard !Task.isCancelled else { return }
            result = ShieldResult(checks:checks)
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
        let result = ShieldCheck.run(.apple,preferred:.quad9,fallback:retry) { _,resolver in
            calls.append(resolver)
            return resolver == .quad9 ? missing : good
        }
        precondition(calls == (retry ? [nil,.quad9,.cloudflare] : [nil,.quad9]))
        precondition(result.secureOK == retry)
    }
    let outage = ShieldCheck.run(.github,preferred:.quad9,fallback:true) { _,resolver in
        resolver == .cloudflare ? good : missing
    }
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
    let tls = ShieldCheck.run(.apple,preferred:.cloudflare,fallback:true) { _,_ in ShieldProbe(60,0) }
    precondition(tls.resolver == .cloudflare)
}
