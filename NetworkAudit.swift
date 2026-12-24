import Foundation
import Network

struct TunnelAudit {
    static let targets:[WebProbe] = [.apple,.github]
    let samples:[ShieldProbe]
    static func valid(_ name:String) -> Bool {
        name.range(of:"^utun[0-9]{1,6}$",options:.regularExpression) != nil
    }
    static func owns(_ local:String,_ listing:String) -> Bool {
        guard IPv4Address(local) != nil else { return false }
        return listing.split(separator:"\n").contains {
            let fields = $0.split(whereSeparator:{$0.isWhitespace})
            return fields.count > 1 && fields[0] == "inet" && fields[1] == local
        }
    }
    static func device(_ id:String) -> String? {
        guard !Task.isCancelled else { return nil }
        let (code,source) = command("/usr/sbin/scutil",["--nc","status",id],timeout:3,outputLimit:64_000)
        guard code == 0, source.hasPrefix("Connected") else { return nil }
        let names = source.split(separator:"\n").compactMap { line -> String? in
            let fields = line.split(whereSeparator:{$0.isWhitespace})
            guard fields.count == 3, fields[0] == "InterfaceName", valid(String(fields[2])) else { return nil }
            return String(fields[2])
        }
        guard let name = names.first, Set(names).count == 1 else { return nil }
        let (status,listing) = command("/sbin/ifconfig",[name],timeout:3,outputLimit:64_000)
        guard status == 0, listing.contains("<UP,") else { return nil }
        return name
    }
    static func run(_ reading:Reading) -> Self {
        guard let name = device(reading.identifier) else { return Self(samples:[]) }
        var results = [ShieldProbe]()
        for target in targets {
            guard !Task.isCancelled else { return Self(samples:[]) }
            let sample = ShieldProbe.fetch(target,head:false,interface:name)
            results.append(sample)
            if sample.certificate { break }
        }
        guard device(reading.identifier) == name else { return Self(samples:[]) }
        return Self(samples:results)
    }
    static func current(_ enabled:Bool) async -> Self? {
        guard enabled else { return nil }
        return await withTaskGroup(of:Self?.self) { group in
            group.addTask(priority:.utility) {
                let reading = vpnReading()
                return reading.state == .up ? Self.run(reading) : nil
            }
            return await group.next() ?? nil
        }
    }
    var evidence:[Evidence] {
        zip(Self.targets,samples).map { target,sample in
            Evidence(target.label,sample.code == 45 ? L("Не подтверждено","Unverified") : sample.short,
                     sample.code == 0 && sample.status == target.status)
        }
    }
    var ok:Bool { samples.count == 2 && evidence.allSatisfy { $0.pass == true } }
    var certificate:Bool { samples.contains(where:{$0.certificate}) }
    var uncertain:Bool { samples.isEmpty || samples.contains(where:{!$0.certificate && ($0.code == 45 || $0.code < 0 || $0.stage == .dns || $0.stage == .unknown)}) }
    var bothFailed:Bool { !uncertain && samples.count == 2 && samples.allSatisfy(\.transportFailure) }
    var title:String {
        if certificate { return L("VPN · ошибка сертификата","VPN · certificate error") }
        if uncertain { return L("Не удалось проверить туннель Happ","Happ tunnel unverified") }
        if ok { return L("Apple и GitHub ответили по HTTPS через Happ","Apple and GitHub HTTPS responded via Happ") }
        if bothFailed { return L("Happ подключён, оба теста не прошли","Happ is connected, both checks failed") }
        return L("Happ · неожиданный ответ","Happ · unexpected response")
    }
    var help:String {
        if let problem = samples.first(where:{$0.certificate}) { return problem.guidance }
        if uncertain { return L("Не удалось подтвердить маршрут HTTPS через Happ. Системный DNS и маршрут самого запроса имён не проверяются как часть туннеля. Проверь Happ и повтори.","Couldn’t confirm the HTTPS route through Happ. The system DNS path is not verified as part of this tunnel test. Check Happ and retry.") }
        if ok { return L("HTTPS-соединения привязаны к интерфейсу Happ. DNS проверяется через системный резолвер; его туннельный маршрут не подтверждён. Другие приложения могут использовать свои маршруты.","HTTPS connections were bound to the Happ interface. DNS used the system resolver; its tunnel route is unverified. Other apps may use different routes.") }
        if bothFailed {
            if samples.allSatisfy({$0.code == 6}) { return samples[0].guidance }
            return L("Проверь, открываются ли сайты в Safari. Если тоже нет, выбери другой сервер в Happ и нажми «Повторить».","Try the sites in Safari. If they also fail, choose another Happ server and retry.")
        }
        return zip(Self.targets,samples).first(where:{ $1.code != 0 || $1.status != $0.status }).map {
            $0.label+" · "+($1.stage == .done ? L("Открой сайт в Safari и проверь вход.","Try signing in through Safari.") : $1.guidance)
        } ?? ""
    }
}

extension ShieldCheck {
    var addressNote:String { system.addressNote(secure) }
}

extension ShieldProbe {
    func addressNote(_ other:ShieldProbe) -> String {
        guard let a = endpointID, let b = other.endpointID else {
            return L("Для сравнения нужны два ответа с IP-адресами.","Both requests must reach an IP address to compare them.")
        }
        return a == b ? L("Оба подключения пришли на один IP-адрес.","Both connections reached the same IP address.") :
            L("IP-адреса разные. У сайта может быть несколько серверов. Само по себе это не доказывает подмену.","Different IPs. Sites can have multiple servers. This alone does not prove tampering.")
    }
}

extension ShieldCheck {
    var signal:Character {
        if system.certificate { return "C" }
        if normalOK { return "O" }
        switch system.stage {
        case .dns:return "D"
        case .tcp:return "T"
        case .tls:return "L"
        case .http,.done:return "H"
        case .unknown:return "X"
        }
    }
}

extension ShieldResult {
    var healthy:Bool { finding == .passed && tunnel?.ok != false }
    var tunnelContrast:String? {
        guard let tunnel else { return nil }
        let controls = checks.filter { row in TunnelAudit.targets.contains { $0.url == row.target.url } }
        guard controls.count == 2 else { return nil }
        if tunnel.bothFailed && controls.allSatisfy(\.normalOK) {
            return L("Оба сайта отвечают при обычной проверке. Через выбранный туннель ответы не получены. Проверь правила подключения в Happ.","Both sites work on the default path. Neither responded on the selected tunnel. Check routing in Happ.")
        }
        if tunnel.ok && controls.contains(where:{ !$0.normalOK }) {
            return L("Через Happ оба сайта доступны. Проверь правила выбора сайтов и DNS в Happ.","Both sites work through Happ. Check site rules and DNS in Happ.")
        }
        return nil
    }
}

// Only four fixed destinations, coarse time and diagnostic stages can leave the app by copy.
struct NetworkSample {
    let minute:Int
    let signals:[Character]
    init?(_ report:ShieldResult) {
        minute = Int(report.date.timeIntervalSince1970 / 60)
        signals = WebProbe.shieldTargets.compactMap { target in report.checks.first{$0.target.url == target.url}?.signal }
        guard signals.count == WebProbe.shieldTargets.count else { return nil }
    }
    var code:String { "FLOW1-\(minute)-"+String(signals) }
    init?(code:String,now:Date = Date()) {
        let values = code.trimmingCharacters(in:.whitespacesAndNewlines).split(separator:"-",omittingEmptySubsequences:false)
        guard values.count == 3, values[0] == "FLOW1", values[1].count == 8, let t = Int(values[1]),
              (0...15).contains(Int(now.timeIntervalSince1970 / 60)-t),
              values[2].count == 4, values[2].allSatisfy({"ODTLHCX".contains($0)}) else { return nil }
        minute = t
        signals = Array(values[2])
    }
    func compare(_ other:Self) -> String {
        let same = signals.indices.filter { signals[$0] != "O" && signals[$0] == other.signals[$0] }
        let local = signals.indices.filter { signals[$0] != "O" && other.signals[$0] == "O" }
        func names(_ indices:[Int]) -> String { indices.map{ WebProbe.shieldTargets[$0].label }.joined(separator:", ") }
        var lines = [String]()
        if !same.isEmpty { lines.append(L("Сбой на том же этапе · ","Matching failure stage · ")+names(same)) }
        if !local.isEmpty { lines.append(L("В другом отчёте работают · ","Working in other report · ")+names(local)) }
        return lines.isEmpty ? L("Общих сбоев на одном этапе нет.","No matching failures.") : lines.joined(separator:"\n")
    }
}

struct StatusBulletin:Identifiable {
    enum Source:String,CaseIterable {
        case github = "GitHub", discord = "Discord"
        var host:String { self == .github ? "www.githubstatus.com" : "discordstatus.com" }
    }
    let source:Source
    let incident:Bool?
    var id:String { source.rawValue }
    let date = Date()
    struct Summary:Decodable {
        struct Status:Decodable { let indicator:String }
        struct Incident:Decodable { let status:String }
        let status:Status
        let incidents:[Incident]
    }
    static func decode(_ data:Data) -> Bool? {
        guard let summary = try? JSONDecoder().decode(Summary.self,from:data),
              ["none","minor","major","critical","maintenance"].contains(summary.status.indicator) else { return nil }
        return summary.status.indicator != "none" || summary.incidents.contains { $0.status != "resolved" }
    }
    static func fetch(_ source:Source) async -> Self {
        var incident:Bool?
        if let url = URL(string:"https://"+source.host+"/api/v2/summary.json"),
           let data = await BoundedStatusHTTP.read(URLRequest(url:url),limit:512*1024) {
            incident = decode(data)
        }
        return Self(source:source,incident:incident)
    }
}

struct NetworkEvent:Identifiable {
    let id = UUID()
    let date = Date()
    let title:String
    let detail:String
    let ok:Bool?
}

extension FlowShield {
    func record(_ title:String,_ detail:String,_ ok:Bool? = nil) {
        journal = Array(([NetworkEvent(title:title,detail:detail,ok:ok)] + journal).prefix(30))
    }
    func remember(_ report:ShieldResult) {
        var changes = [String]()
        if let old = previous, Date().timeIntervalSince(old.date) < 1800 {
            let changed = previousRevision != networkRevision
            changes.append(changed ? L("macOS сообщила об изменении сети.","macOS reported a path change.") : L("Сравнение с прошлой проверкой.","Compared with the previous check."))
            for row in report.checks {
                guard let before = old.checks.first(where:{$0.target.url == row.target.url}) else { continue }
                if row.signal != before.signal || row.system.short != before.system.short || (!row.normalOK && changed) {
                    changes.append(row.target.label+" · "+before.system.short+" → "+row.system.short)
                }
            }
            let confirmed = report.checks.filter(\.confirmed).map { $0.target.label }
            if !confirmed.isEmpty { changes.append(L("Дважды ответили · ","Two replies · ")+confirmed.joined(separator:", ")) }
            if changes.count == 1 { changes.append(L("Результаты по этапам совпадают.","Same stages as before.")) }
        }
        comparison = changes.joined(separator:"\n")
        previous = report
        previousRevision = networkRevision
        let failures = report.checks.filter{!$0.passed}.map { row in
            row.target.label+" · "+(row.normalOK ? "DoH "+row.secure.short : row.system.short)
        }
        let restored = report.checks.filter(\.confirmed).map{$0.target.label}.joined(separator:", ")
        if !restored.isEmpty { record(L("Доступ подтверждён дважды","Access confirmed twice"),restored,true) }
        record(report.headline, (["macOS \(report.countOK)/\(report.checks.count)"]+failures+[report.tunnel?.title].compactMap{$0}).joined(separator:" · "), report.healthy)
    }
    func clearHistory() {
        previous = nil
        journal = []
        comparison = ""
    }
    func networkAnswer(_ input:String) -> SupportAnswer? {
        let q = input.lowercased()
        if ["zapret","запрет","telegram","телег","прокси","proxy","тг ","tg "].contains(where:q.contains) { return nil }
        let vpn = ["happ","хапп","vpn","впн"].contains(where:q.contains)
        let site = WebProbe.shieldTargets.first { q.contains($0.label.lowercased()) || ($0.label == "GitHub" && q.contains("гитхаб")) }
        if !vpn && !q.contains("dns") && !q.contains("днс") && (q.contains("discord") || q.contains("youtube")) { return nil }
        guard vpn || site != nil || ["dns","днс","сеть","сети","сетью","интернет","сайты","tls","shield","network","internet","сайт не"].contains(where:q.contains) else { return nil }
        if verifying { return SupportAnswer(title:L("Идёт повторная проверка","Rechecking"),steps:[L("Жду два ответа подряд.","Waiting for two consecutive replies.")],shieldPage:0) }
        if !pending.isEmpty {
            return SupportAnswer(title:L("Доступ не подтверждён","Access unconfirmed"),steps:[pending.map(\.label).joined(separator:", "),verificationWarning ?? L("Проверь сайт в Safari и повтори проверку сети.","Try Safari and repeat the network check.")],shieldPage:0)
        }
        if !restored.isEmpty && !vpn && (site == nil || restored.contains(where:{$0.label == site?.label})) {
            return SupportAnswer(title:L("Два ответа подряд","Two consecutive replies"),steps:[restored.map(\.label).joined(separator:", ")],shieldPage:0)
        }
        guard let report = result, Date().timeIntervalSince(report.date) < 900 else {
            if online == false { return SupportAnswer(title:L("Mac сейчас без сети","Mac is offline"),steps:[L("Подключись к Wi-Fi или проверь кабель. Затем открой Flow Shield и нажми «Проверить».","Connect to Wi-Fi or check your cable. Then run Flow Shield.")],shieldPage:0) }
            return SupportAnswer(title:L("Нужна свежая проверка","A fresh check is needed"),steps:[L("Открой Flow Shield и нажми «Проверить». Вернись с вопросом, когда появится результат.","Open Flow Shield, click Check and ask again when the results appear.")],shieldPage:0)
        }
        if vpn {
            return SupportAnswer(title:report.tunnel?.title ?? L("Нет отдельного теста Happ","No separate Happ test"),steps:[report.tunnel?.help ?? L("Открой Happ в Flow и нажми «Проверить».","Open Happ in Flow and click Check.")],shieldPage:report.tunnel == nil ? 3 : 5)
        }
        if let site, let row = report.checks.first(where:{$0.target.url == site.url}) {
            return SupportAnswer(title:site.label+" · "+row.system.short,steps:[row.nextStep,row.addressNote],shieldPage:0)
        }
        return SupportAnswer(title:report.headline,steps:[report.summary],shieldPage:0)
    }
}

func testNetworkAudit() {
    let good = ShieldProbe(0,200,.tunnel)
    let bad = ShieldProbe(7,0)
    let rows = WebProbe.shieldTargets.map { target -> ShieldCheck in
        let ok = ShieldProbe(0,target.status)
        return ShieldCheck(target:target,system:ok,secure:ok,resolver:.quad9)
    }
    var report = ShieldResult(checks:rows)
    precondition(TunnelAudit.valid("utun11") && !TunnelAudit.valid("en0") && !TunnelAudit.valid("utun0 foo"))
    precondition(TunnelAudit.owns("192.0.2.1","inet 192.0.2.1 --> 192.0.2.2"))
    precondition(!TunnelAudit.owns("192.0.2.2","inet 192.0.2.1 --> 192.0.2.2"))
    precondition(TunnelAudit(samples:[]).uncertain && TunnelAudit(samples:[ShieldProbe(45,0),good]).uncertain)
    precondition(TunnelAudit(samples:[ShieldProbe(6,0),ShieldProbe(6,0)]).uncertain)
    precondition(!TunnelAudit(samples:[ShieldProbe(6,0),ShieldProbe(6,0)]).bothFailed)
    report.tunnel = TunnelAudit(samples:[bad,bad])
    precondition(!report.healthy && report.tunnelContrast != nil)
    report.tunnel = TunnelAudit(samples:[good,ShieldProbe(0,403)])
    precondition(report.tunnelContrast == nil && !report.healthy && !report.tunnel!.bothFailed)
    report.tunnel = TunnelAudit(samples:[ShieldProbe(60,0)])
    precondition(report.finding == .certificate && report.recovery == nil)
    report.tunnel = TunnelAudit(samples:[good,good])
    precondition(report.healthy)
    var changed = rows
    changed[3].confirm(bad)
    precondition(!changed[3].normalOK && !changed[3].confirmed)
    var other = ShieldResult(checks:changed)
    other.tunnel = report.tunnel
    precondition(other.tunnelContrast != nil)
    let shield = FlowShield(simulation:true)
    precondition(shield.networkAnswer("почему нет интернета")?.shieldPage == 0)
    shield.result = other
    precondition(shield.networkAnswer("github")?.title.contains("TCP") == true)
    precondition(shield.networkAnswer("почему запрет на паузе при VPN") == nil)
    precondition(shield.networkAnswer("сделай hello world") == nil)
    shield.remember(report)
    shield.remember(other)
    precondition(shield.comparison.contains("GitHub"))
    for _ in 0..<36 { shield.record("test","") }
    precondition(shield.journal.count == 30)
    let same = ShieldProbe.parse(0,"200|192.0.2.1|0|0|0|0|0"){_ in .network}
    let diff = ShieldProbe.parse(0,"200|192.0.2.2|0|0|0|0|0"){_ in .network}
    precondition(same.addressNote(same) != same.addressNote(diff))
    let a = NetworkSample(report)!, b = NetworkSample(other)!
    precondition(NetworkSample(code:a.code)?.signals == Array("OOOO") && b.compare(a).contains("GitHub"))
    precondition(NetworkSample(code:a.code,now:Date().addingTimeInterval(1000)) == nil)
    precondition(NetworkSample(code:a.code+"a") == nil && NetworkSample(code:"FLOW1-00000000-OOOO") == nil)
    precondition(StatusBulletin.decode(Data(#"{"status":{"indicator":"none"},"incidents":[]}"#.utf8)) == false)
    precondition(StatusBulletin.decode(Data(#"{"status":{"indicator":"major"},"incidents":[]}"#.utf8)) == true)
    precondition(StatusBulletin.decode(Data(#"{"status":{"indicator":"none"},"incidents":[{"status":"monitoring"}]}"#.utf8)) == true)
    precondition(StatusBulletin.decode(Data("{}".utf8)) == nil)
    for badURL in ["http://example.org","https://key@host","https://host?key=1","https://host/test","file:///tmp"] {
        precondition(CommunityTotals.endpoint(badURL) == nil)
    }
    precondition(CommunityTotals.endpoint("https://example.org")?.path == "/v1/summary")
    precondition(CommunityTotals.read(Data(#"{"count":3,"failures":[3,1,0,1]}"#.utf8))?.count == 3)
    precondition(CommunityTotals.read(Data(#"{"count":2,"failures":[2,0,0,0]}"#.utf8)) == nil)
    precondition(CommunityTotals.read(Data(#"{"count":4,"failures":[0,0,0,5]}"#.utf8)) == nil)
}
