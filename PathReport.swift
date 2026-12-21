import Foundation
import Network

// curl reports cumulative seconds. Keep only stage durations and the type of route.
// Zero milestones on a failed request mean the stage did not complete.
struct Milestones {
    let dns, tcp, tls, firstByte, total:Double
    init(_ dns:Double = 0,_ tcp:Double = 0,_ tls:Double = 0,_ firstByte:Double = 0,_ total:Double = 0) {
        self.dns = dns; self.tcp = tcp; self.tls = tls; self.firstByte = firstByte; self.total = total
    }
    func duration(_ stage:ProbeStage) -> String? {
        let elapsed:Double
        switch stage {
        case .dns:elapsed = dns
        case .tcp:elapsed = tcp - dns
        case .tls:elapsed = tls - tcp
        case .http:elapsed = firstByte - tls
        default:elapsed = total
        }
        guard elapsed.isFinite, elapsed > 0, elapsed < 3600 else { return nil }
        return (elapsed < 0.001 ? "<1" : String(Int((1000*elapsed).rounded())))+L(" мс"," ms")
    }
}

enum ProbeStage:String,CaseIterable {
    case dns = "DNS", tcp = "TCP", tls = "TLS", http = "HTTP", done, unknown
    static let steps:[Self] = [.dns,.tcp,.tls,.http]
    var title:String {
        switch self {
        case .dns:return L("Поиск адреса","Address lookup")
        case .tcp:return L("Подключение","Connection")
        case .tls:return L("Защищённая связь","Secure handshake")
        case .http:return L("Ответ сайта","Server reply")
        case .done:return L("Сайт ответил","Site responded")
        case .unknown:return L("Этап неизвестен","Unknown stage")
        }
    }
}

extension ShieldProbe {
    static let format = "%{http_code}|%{remote_ip}|%{time_namelookup}|%{time_connect}|%{time_appconnect}|%{time_starttransfer}|%{time_total}"
    static func parse(_ code:Int32,_ output:String, inspectRoute:(String)->ShieldRoute) -> Self {
        let parts = output.trimmingCharacters(in:.whitespacesAndNewlines).components(separatedBy:"|")
        guard parts.count == 7 else { return Self(code,0) }
        let ms = parts.dropFirst(2).map { Double($0.replacingOccurrences(of:",",with:".")) ?? 0 }
        let ip = parts[1]
        let valid = IPv4Address(ip) != nil || IPv6Address(ip) != nil
        var sample = Self(code,Int(parts[0]) ?? 0,valid ? inspectRoute(ip) : .unknown,
                    connected:ms[1] > 0, times:Milestones(ms[0],ms[1],ms[2],ms[3],ms[4]))
        sample.endpointID = valid ? ip.hashValue : nil
        return sample
    }
    var certificate:Bool { [51,60,77,82,83,90,91].contains(code) }
    var stage:ProbeStage {
        if certificate || code == 35 { return .tls }
        if code == 6 { return .dns }
        if code == 7 || code == 45 { return .tcp }
        if httpReply { return status >= 400 ? .http : .done }
        if status > 0 || times.tls > 0 || code == 52 { return .http }
        if connected { return .tls }
        if times.dns > 0 { return .tcp }
        return .unknown
    }
    var short:String {
        if certificate { return L("Сертификат","Certificate") }
        if status > 0 && code == 0 { return "HTTP \(status)" }
        if code == 28 { return stage == .unknown ? L("Тайм-аут","Timeout") : stage.rawValue+" · 6 "+L("с","s") }
        if stage == .unknown { return L("Нет ответа","No reply") }
        return stage.rawValue
    }
    var guidance:String {
        if certificate {
            return L("Mac не подтвердил подлинность сайта. Проверь дату и время. Не вводи пароли и не обходи предупреждение браузера.","The certificate could not be verified. Check your clock. Do not enter passwords or bypass browser warnings.")
        }
        switch stage {
        case .dns:return L("Не удалось найти адрес. Проверь написание и повтори через другой DNS. Если остальные сайты тоже недоступны, проверь Wi-Fi.","Address not found. Check spelling and compare another DNS provider. If other sites fail too, check Wi-Fi.")
        case .tcp:return L("Адрес найден, но подключиться не удалось. Открой сайт в Safari и сравни с другой сетью. При активном VPN проверь сервер в Happ.","Address found, but the connection failed. Try Safari and another network. If using VPN, check your server in Happ.")
        case .tls:return L("Связь прервалась при установке защищённого соединения. Проверь часы на Mac, затем повтори в другой сети. Это может быть сбой сервера или фильтрация по пути.","The secure handshake failed. Check the Mac clock and retry on another network. Server issues or filtering on the path are possible.")
        case .http:
            if status == 429 { return L("Слишком много запросов. Приостанови автопроверку и повтори через несколько минут.","Too many requests. Pause scheduled checks and retry in a few minutes.") }
            if status >= 500 { return L("Сервер сообщил об ошибке. Попробуй позже. Если другие сайты работают, оставь DNS как есть.","Server error. Try again later. If other sites work, leave DNS unchanged.") }
            if code != 0 { return L("Соединение прервалось до завершения запроса. Проверь сайт в браузере и повтори тест.","The request was interrupted. Open the site in a browser and retry.") }
            return L("Сайт ответил, но мог потребовать вход или отклонить автоматическую проверку. Открой его в браузере.","The site responded but may require login or reject automated checks. Try your browser.")
        case .done:return L("Сайт ответил. Если приложение не работает, проверь его собственные настройки подключения.","Site responded. If the app still fails, check its connection settings.")
        case .unknown:return L("Ответ не получен. Открой Safari, проверь, нужен ли вход в Wi-Fi, и повтори тест.","No reply. Check Safari for a Wi-Fi login page, then retry.")
        }
    }
    var transportFailure:Bool { [6,7,28,35,52,55,56].contains(code) && status == 0 }
}

extension ShieldCheck {
    var passed:Bool { normalOK && secureOK }
    var restoredOnIPv6:Bool { !normalOK && ipv6?.code == 0 && ipv6?.status == target.status }
    var nextStep:String {
        if let rejected = [system,secure,ipv6].compactMap({$0}).first(where:{$0.certificate}) { return rejected.guidance }
        if restoredOnIPv6 {
            return L("По IPv6 сайт ответил. Проверь, разрешает ли твой VPN оба вида адресов. Flow не менял маршруты.","IPv6 worked. Check whether your VPN supports both address families. Flow did not change routes.")
        }
        if dnsDifference { return L("Mac не нашёл адрес, а через \(resolver.rawValue) сайт ответил. Проверь вкладку «Защита» и DNS в VPN.","The Mac lookup failed but \(resolver.rawValue) worked. Check DNS protection and your VPN’s DNS. This does not prove tampering.") }
        if normalOK && !secureOK {
            return L("Через macOS сайт доступен. При проверке через \(resolver.rawValue) произошёл сбой. Попробуй другой сервис для сравнения.","The site works via macOS. The check via \(resolver.rawValue) failed. Try another comparison provider.")
        }
        if system.httpReply && !normalOK && system.status < 400 {
            return L("Сайт вернул неожиданный ответ. Открой Safari и проверь, не требуется ли вход в Wi-Fi.","Unexpected response. Check Safari for a Wi-Fi login page.")
        }
        return system.guidance
    }
}

extension ShieldResult {
    var countOK:Int { checks.filter(\.normalOK).count }
    var failures:[ShieldCheck] { checks.filter{!$0.normalOK} }
    var widespread:Bool {
        checks.count >= 3 && failures.filter { $0.system.transportFailure && $0.secure.transportFailure }.count * 4 >= checks.count * 3
    }
    // A selective reset is a symptom. It provides no attribution to a carrier or filtering system.
    var selective:Bool {
        countOK >= 2 && failures.contains { row in
            [ProbeStage.tls,.tcp,.http].contains(row.system.stage) &&
            row.system.transportFailure && row.secure.transportFailure && row.system.stage == row.secure.stage
        }
    }
    var headline:String {
        if finding == .certificate { return title }
        if let tunnel, !tunnel.ok { return tunnel.title }
        if widespread { return L("Сбой на нескольких сайтах","Several sites are unreachable") }
        if let row = checks.first(where:{$0.restoredOnIPv6}) { return row.target.label+L(" отвечает по IPv6"," works via IPv6") }
        if selective { return L("Выборочный сбой соединения","Selective connection failure") }
        if failures.count == 1, let row = failures.first { return row.target.label+" · "+row.system.short }
        if finding == .resolver { return L("Сбой при сравнении с DoH","DoH comparison failed") }
        return title
    }
    var summary:String {
        if finding == .certificate { return advice }
        if let tunnel, !tunnel.ok { return tunnelContrast ?? tunnel.help }
        if widespread {
            return L("Сразу несколько сайтов недоступны обоими способами. Проверь вход в Wi-Fi и VPN, затем сравни с другой сетью. По одному Mac нельзя подтвердить аварию у провайдера.","Several sites failed both ways. Check Wi-Fi login and VPN, then compare another network. One Mac cannot confirm a provider outage.")
        }
        if let row = checks.first(where:{$0.restoredOnIPv6}) { return row.nextStep }
        if selective {
            return L("Оба запроса прерываются на одном этапе, другие сайты отвечают. Возможны неполадки сервера или фильтрация. Сравни результат с другой сетью.","Both attempts fail at the same stage while other sites respond. Server trouble or filtering is possible. Compare another network.")
        }
        if failures.count == 1 { return failures[0].nextStep }
        if finding == .dns { return L("Часть адресов нашлась только через защищённый DNS. Проверь вкладку «Защита».","Some lookups only worked via encrypted DNS. Check Protection.") }
        if finding == .resolver { return L("С обычными настройками сайты отвечают. Выбери другой DNS для сравнения в «Защите».","System requests work. Choose another comparison provider under Protection.") }
        return advice
    }
}

func testPathReport() {
    let local = runShieldCurl(["-q","--silent","--output","/dev/null","--write-out",ShieldProbe.format,"file:///dev/null"])
    precondition(local.0 == 0 && local.1.components(separatedBy:"|").count == 7)
    func sample(_ code:Int32,_ text:String) -> ShieldProbe {
        ShieldProbe.parse(code,text,inspectRoute:{ _ in .tunnel })
    }
    let good = sample(0,"200|192.0.2.1|0.011|0.031|0.085|0.101|0.103")
    let tcp = sample(28,"000||0.023|0|0|0|6.000")
    let tls = sample(56,"000|192.0.2.1|0.01|0.03|0|0|0.034")
    let noHTTP = sample(28,"000|192.0.2.1|0.01|0.03|0.05|0|6")
    precondition(tcp.stage == .tcp && tls.stage == .tls && noHTTP.stage == .http)
    precondition(sample(28,"000||0|0|0|0|6").stage == .unknown)
    precondition(good.route == .tunnel && good.times.duration(.tcp) == L("20 мс","20 ms"))
    precondition(ShieldProbe(0,403).stage == .http && ShieldProbe(60,0).certificate)
    precondition(sample(0,"invalid").stage == .unknown)
    precondition(sample(0,"200|2001:db8::1|0.01|0.02|0.03|0.04|0.05").route == .tunnel)
    let rows = WebProbe.shieldTargets.map { target in
        let probe = target.label == "GitHub" ? tls : ShieldProbe(0,target.status)
        return ShieldCheck(target:target,system:probe,secure:probe,resolver:.quad9)
    }
    let selective = ShieldResult(checks:rows)
    precondition(selective.selective && !selective.widespread && selective.recovery == nil)
    let broad = ShieldResult(checks:WebProbe.shieldTargets.map { ShieldCheck(target:$0,system:tcp,secure:tcp,resolver:.quad9) })
    precondition(!broad.selective && broad.widespread)
    var other = 0
    for code:Int32 in [0,60,7] {
        let result = ShieldCheck.run(.github,preferred:.quad9,fallback:true,compareIPv6:true,
            fetch6:{ _ in other += 1; return good },fetch:{ _,_ in code == 0 ? good:ShieldProbe(code,0) })
        precondition(result.restoredOnIPv6 == (code == 7))
    }
    precondition(other == 1)
    precondition(FlowShield.allowedCadence(5) == 5 && FlowShield.allowedCadence(1) == 0)
}

// Keep the response body out of the pipe. Only curl's fixed-size write-out is read.
// Stop in-flight requests as well as queued comparisons on cancellation.
func runShieldCurl(_ args:[String]) -> (Int32,String) {
    guard !Task.isCancelled else { return (-1,"") }
    let task = Process(), pipe = Pipe(), done = DispatchSemaphore(value:0)
    task.executableURL = URL(fileURLWithPath:"/usr/bin/curl")
    task.arguments = args
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    task.terminationHandler = { _ in done.signal() }
    do { try task.run() } catch { return (-1,"") }
    while done.wait(timeout:.now()+0.15) == .timedOut {
        if Task.isCancelled {
            if task.isRunning { task.terminate() }
            return (-1,"")
        }
    }
    return (task.terminationStatus,String(decoding:pipe.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self))
}
