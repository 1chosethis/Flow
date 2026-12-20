import AppKit

enum Verdict { case passed, failed, inactive }
struct Evidence: Identifiable {
    var name:String
    var detail:String
    var pass:Bool?
    var id:String { name }
    init(_ label:String,_ value:String,_ flag:Bool? = true) { name = label; detail = value; pass = flag }
}
struct Report {
    var verdict:Verdict
    var title:String
    var rows:[Evidence]
    var remedy:[String]
    var date = Date()
    var reading:Reading
    init(_ reading:Reading,_ verdict:Verdict,_ title:String,_ rows:[Evidence],_ remedy:[String] = []) {
        self.reading = reading; self.verdict = verdict; self.title = title; self.rows = rows; self.remedy = remedy
    }
    var label:String {
        switch verdict { case .passed: return L("Исправно", "Passed"); case .failed: return L("Ошибка", "Error"); case .inactive: return reading.state == .paused ? L("Пауза", "Paused") : reading.state == .up ? L("Нет клиента", "No client") : L("Выключено", "Off") }
    }
}

struct WebProbe {
    let label:String
    let url:String
    let status:Int
    func interpret(_ code:Int32,_ answer:String) -> (Evidence,String?) {
        let fields = answer.split(separator:" ")
        let http = Int(fields.first ?? "") ?? 0
        let ms = Int(((Double(fields.last ?? "") ?? 0)*1000).rounded())
        if code == 0 && http == status { return (Evidence(label,L("HTTP \(http) · \(ms) мс", "HTTP \(http) · \(ms) ms")),nil) }
        let reason:String, fix:String
        switch code {
        case 6:
            reason = L("DNS не нашёл адрес", "DNS lookup failed")
            fix = L("Проверь DNS в настройках текущей сети. Если имя не разрешается только с VPN, проверь DNS в Happ.", "Check DNS settings for the current network. If lookup fails only with the VPN connected, check DNS in Happ.")
        case 7:
            reason = L("Нет связи с портом 443", "Port 443 unreachable")
            fix = L("Открой \(label) в браузере в той же сети. Если другие сайты доступны, проверь маршрутизацию для этого домена.", "Open \(label) in a browser on this network. If other sites work, check the routing rules for this domain.")
        case 28:
            reason = L("Нет ответа за 5 с", "No response in 5 s")
            fix = L("Сравни с другой сетью. Если сбой только на Wi-Fi, проверь вход на страницу доступа этой сети.", "Try a different network. If the problem only affects Wi-Fi, check whether it requires a sign-in.")
        case 35,51,60:
            reason = code == 60 ? L("Сертификат отклонён", "Certificate rejected") : L("Сбой TLS", "TLS failed")
            fix = L("Проверь дату и время Mac и вход в сеть Wi-Fi. Не отключай проверку сертификатов.", "Check your Mac’s date and time and sign in to Wi-Fi. Keep certificate verification enabled.")
        case 45:
            reason = L("Туннель недоступен", "Tunnel unavailable")
            fix = L("Подключись заново в Happ и повтори тест. Система не смогла отправить запрос через выбранный интерфейс.", "Reconnect in Happ and retry. macOS couldn’t send a request through the selected interface.")
        case 56,52:
            reason = L("Соединение закрыто", "Connection closed")
            fix = L("Сервер или сеть оборвали запрос. Сравни с другой сетью и повтори проверку.", "The server or network interrupted the request. Try another network and repeat the test.")
        default:
            reason = http > 0 ? "HTTP \(http)" : L("Сетевая ошибка \(code)", "Network error \(code)")
            if http == 429 { fix = L("Сервер ограничил частоту запросов. Подожди несколько минут.", "The server is rate limiting requests. Wait a few minutes.") }
            else if (500...599).contains(http) { fix = L("Сервер вернул ошибку. Повтори позже, менять настройки сейчас не нужно.", "The server returned an error. Try again later before changing any settings.") }
            else if http == 403 { fix = L("Сервер отклонил запрос. Проверь доступ в браузере. Это само по себе не доказывает сбой приложения.", "The server rejected the request. Check access in a browser before changing the app settings.") }
            else { fix = L("Ожидался HTTP \(status). Открой \(label) в браузере и проверь, нет ли страницы авторизации Wi-Fi.", "Expected HTTP \(status). Open \(label) in a browser and check for a Wi-Fi sign-in page.") }
        }
        return (Evidence(label,reason,false),fix)
    }
    func run(interface:String? = nil) -> (Evidence,String?) {
        var args = ["-q","--silent","--ipv4","--noproxy","*","--max-time","5","--output","/dev/null","--write-out","%{http_code} %{time_total}"]
        if let interface { args += ["--interface","if!"+interface] }
        args.append(url)
        let (code,result) = command("/usr/bin/curl",args)
        return interpret(code,result)
    }
    static let apple = WebProbe(label:"Apple",url:"https://www.apple.com/library/test/success.html",status:200)
    static let discord = WebProbe(label:"Discord",url:"https://discord.com/api/v10/gateway",status:200)
    static let youtube = WebProbe(label:"YouTube",url:"https://www.youtube.com/generate_204",status:204)
}

func checkHapp(_ r:Reading) -> Report {
    guard r.state == .up else {
        let guide = helpFor(.vpn,r)
        return Report(r,r.state == .down ? .inactive : .failed,guide.fact,[Evidence(L("Профиль Happ", "Happ profile"),r.label,r.state == .down ? nil:false)],guide.steps)
    }
    let source = command("/usr/sbin/scutil",["--nc","status",r.identifier]).1
    let interfaces = source.split(separator:"\n").filter{$0.contains("InterfaceName")}.compactMap{$0.split(separator:" ").last.map(String.init)}
    guard let device = interfaces.first(where:{$0.range(of:"^utun[0-9]+$",options:.regularExpression) != nil}),
          command("/sbin/ifconfig",[device]).1.contains("UP") else {
        return Report(r,.failed,L("Профиль подключён, туннель не подтверждён", "Profile connected, tunnel unconfirmed"),[Evidence(L("Профиль", "Profile"),L("Подключён", "Connected")),Evidence(L("Интерфейс", "Interface"),L("Нет активного utun", "No active utun"),false)],[L("Открой Happ и переподключи текущий сервер.", "Open Happ and reconnect to the current server."),L("Если интерфейс не появился, проверь профиль Happ в Системных настройках → VPN.", "If the interface is still missing, check the Happ profile in System Settings → VPN.")])
    }
    let (answer,action) = WebProbe.apple.run(interface:device)
    let rows = [Evidence(L("Профиль Happ", "Happ profile"),L("Подключён", "Connected")),Evidence(L("Туннель", "Tunnel"),device),answer]
    if let action { return Report(r,.failed,L("Контрольный запрос через \(device) не прошёл", "Test request through \(device) failed"),rows,[action,L("Если в Happ включена выборочная маршрутизация, проверь, идёт ли apple.com через VPN. Повтори тест с другим сервером.", "If you use split tunneling in Happ, check whether apple.com goes through the VPN. Retry with another server.")]) }
    return Report(r,.passed,L("Туннель передал HTTPS-запрос", "HTTPS request passed through the tunnel"),rows,[L("Тест проверил доступ к Apple через \(device). Для проблем с отдельным сайтом проверь правила этого домена в Happ.", "Apple was reachable through \(device). If a specific site fails, check its domain rules in Happ.")])
}

struct TGPath {
    var port:Int
    var clients:Int
    var peers:Int
    var telegramOpen:Bool
    var fallback:Int
    var resets:Int
    var pool:Int
    static func recentLog(_ text:String,now:Date) -> (Int,Int) {
        let date = DateFormatter()
        date.locale = Locale(identifier:"en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var fallback = 0, resets = 0
        for line in text.split(separator:"\n").suffix(280) {
            let l = line.lowercased()
            guard l.contains("fallback") || l.contains("reset") || l.contains("timed out") else { continue }
            guard let time = date.date(from:String(line.prefix(19))), (0...120).contains(now.timeIntervalSince(time)) else { continue }
            if l.contains("unavailable") && l.contains("fallback") { fallback += 1 }
            if l.contains("reset") || l.contains("timed out") { resets += 1 }
        }
        return (fallback,resets)
    }
    static func observe(port:Int,pool:Int) -> Self {
        let channels = command("/usr/sbin/lsof",["-nP","-a","-c","TgWsProxy","-iTCP","-sTCP:ESTABLISHED","-Fcn"]).1
        let pairs = channels.split(separator:"\n").filter{$0.hasPrefix("n")}.map{String($0.dropFirst()).components(separatedBy:"->")}.filter{$0.count == 2}
        let clients = Set(pairs.filter{$0[0].hasSuffix(":\(port)")}.map{$0[1]+"->"+$0[0]})
        let peers = pairs.filter{!$0[0].hasSuffix(":\(port)") && !$0[1].hasPrefix("127.") && !$0[1].hasPrefix("[::1]")}.count
        let tg = command("/usr/sbin/lsof",["-nP","-a","-c","Telegram","-iTCP:\(port)","-sTCP:ESTABLISHED","-Fcn"]).1
        let linked = tg.split(separator:"\n").filter{$0.hasPrefix("n") && clients.contains(String($0.dropFirst()))}.count
        let open = ["ru.keepcoder.Telegram","org.telegram.desktop","org.telegram.Telegram"].contains{!NSRunningApplication.runningApplications(withBundleIdentifier:$0).isEmpty}
        var stats = (0,0)
        if let log = try? FileHandle(forReadingFrom:support.appendingPathComponent("TgWsProxy/proxy.log")) {
            defer { try? log.close() }
            if let length = try? log.seekToEnd() {
                try? log.seek(toOffset:length > 49152 ? length-49152:0)
                if let data = try? log.read(upToCount:49152) { stats = recentLog(String(decoding:data,as:UTF8.self),now:Date()) }
            }
        }
        return Self(port:port,clients:linked,peers:peers,telegramOpen:open,fallback:stats.0,resets:stats.1,pool:pool)
    }
    func report(_ r:Reading) -> Report {
        var rows = [Evidence(L("Порт", "Port"),r.identifier),Evidence(L("Telegram → прокси", "Telegram → proxy"),clients > 0 ? L("\(clients) соедин.", "\(clients) active") : telegramOpen ? L("Нет соединения", "No connection"):L("Клиент закрыт", "Client closed"),clients > 0 ? true : telegramOpen ? false:nil), Evidence(L("Внешние TCP-связи", "External TCP sessions"),"\(peers)",peers > 0 ? true : clients > 0 ? false:nil)]
        if fallback+resets > 0 { rows.append(Evidence(L("За 2 мин", "Last 2 min"),L("Резерв \(fallback) · сбои \(resets)", "Fallbacks \(fallback) · errors \(resets)"),resets >= 3 || fallback >= 3 ? false:nil)) }
        if clients == 0 && telegramOpen {
            return Report(r,.failed,L("Telegram не подключён к этому порту", "Telegram isn’t connected to this port"),rows,[L("В Flow открой TG WS Proxy → «Открыть в Telegram». Подтверди подключение к \(r.identifier) в Telegram.", "Choose TG WS Proxy → Open in Telegram in Flow. Confirm the connection to \(r.identifier) in Telegram."),L("Если выбран другой прокси, переключись на локальный. Открой чат и повтори тест.", "If another proxy is selected, switch to the local one. Open a chat and retry.")])
        }
        if clients == 0 {
            return Report(r,.inactive,L("Порт открыт, но Telegram не запущен", "Port open, Telegram closed"),rows,[L("Открой Telegram, загрузи чат и повтори тест. Без клиента нельзя подтвердить связь через прокси.", "Open Telegram, load a chat and retry. The client must be running to verify the proxy connection.")])
        }
        if peers == 0 {
            return Report(r,.failed,L("Telegram подключился, но у прокси нет выхода", "Telegram connected, no outgoing proxy sessions"),rows,[L("Открой чат и повтори тест. Если внешних соединений всё ещё 0, в TG WS Proxy открой логи и найди последнюю ошибку подключения.", "Open a chat and retry. If the external connection count stays at zero, open the TG WS Proxy logs and check the latest connection error."), pool == 0 ? L("Пул WebSocket отключён. Для прямого маршрута верни 4 в «Ресурсы» и перезапусти прокси.", "The WebSocket pool is off. To use the direct route, set it to 4 in Resources and restart the proxy.") : L("В «Оригинальных настройках» проверь доступность датацентров и Cloudflare, затем перезапусти прокси.", "Test data centers and Cloudflare in Original settings, then restart the proxy.")])
        }
        if resets >= 3 || fallback >= 3 {
            return Report(r,.failed,L("Прокси подключён, но связь нестабильна", "Proxy connected, connection unstable"),rows,[L("В TG WS Proxy нажми «Открыть логи». Проверь строки WS pool и fallback за последние 2 минуты.", "Choose Open logs in TG WS Proxy. Check WS pool and fallback entries from the last two minutes."),L("Если чаты зависают, проверь датацентры в «Оригинальных настройках». Если всё загружается, повтори тест через 2 минуты.", "If chats freeze, test data centers in Original settings. If everything loads, retry in two minutes.")])
        }
        return Report(r,.passed,L("Telegram использует локальный прокси", "Telegram is using the local proxy"),rows,[L("Telegram подключён к этому прокси. У прокси есть внешние соединения. Тест не отправляет сообщения и не проверяет их доставку.", "Telegram is connected to this proxy and the proxy has outbound connections. No messages were sent or checked for delivery.")])
    }
}
func checkTG(_ r:Reading) -> Report {
    if case .portTaken(let port) = r.observation {
        let names = command("/usr/sbin/lsof",["-nP","-iTCP:\(port)","-sTCP:LISTEN","-Fc"]).1.split(separator:"\n").filter{$0.hasPrefix("c")}.map{String($0.dropFirst())}.filter{$0 != "TgWsProxy"}
        return Report(r,.failed,L("Порт \(port) занят", "Port \(port) is busy"),[Evidence(L("Слушатель", "Listener"),names.first ?? L("Другой процесс", "Another process"),false)],[L("Проверь, нет ли второй копии прокси. Либо выбери свободный порт в «Настройки → MTProto».", "Check for a second proxy instance or choose a free port in Settings → MTProto."),L("Сохрани изменения и нажми «Открыть в Telegram», чтобы обновить порт там.", "Save the changes and choose Open in Telegram to update its port.")])
    }
    guard let data = try? Data(contentsOf:tgPrefs), let draft = try? ProxyDraft.load(data), let port = Int(draft.port), (1...65535).contains(port) else {
        return Report(r,.failed,L("Параметры прокси не читаются", "Can’t read proxy settings"),[Evidence("config.json",L("Нет адреса или порта", "Missing address or port"),false)],[L("Открой TG WS Proxy → Оригинальные настройки, укажи IP и порт и сохрани изменения.", "Choose TG WS Proxy → Original settings, enter the IP address and port, then save.")])
    }
    guard r.state == .up else {
        return Report(r,.failed,L("Прокси не слушает порт \(port)", "Proxy isn’t listening on port \(port)"),[Evidence("TG WS Proxy",r.label,false),Evidence(L("Ожидаемый адрес", "Expected address"),"\(draft.host):\(port)",nil)],[L("В разделе TG WS Proxy нажми «\(r.state == .down ? L("Запустить прокси", "Start proxy"):L("Перезапустить прокси", "Restart proxy"))».", "Choose “\(r.state == .down ? L("Запустить прокси", "Start proxy"):L("Перезапустить прокси", "Restart proxy"))” in TG WS Proxy."),L("Если порт не появится, открой логи. При ошибке привязки адреса для локальной работы укажи 127.0.0.1.", "If the port is still missing, open the logs. For a local address binding error, try 127.0.0.1.")])
    }
    guard r.identifier.hasSuffix(":\(port)") else {
        return Report(r,.failed,L("Порт в файле и у процесса различается", "Configured port differs from the active port"),[Evidence(L("В настройках", "Configured"),String(port),nil),Evidence(L("У процесса", "Active"),r.identifier,false)],[L("Перезапусти TG WS Proxy для применения порта \(port). Затем открой ссылку в Telegram из Flow.", "Restart TG WS Proxy to apply port \(port). Then open the Telegram link from Flow.")])
    }
    return TGPath.observe(port:port,pool:Int(draft.pool) ?? 0).report(r)
}

// A nil result means local checks passed. Only a manual check may contact websites.
func zapLocalFailure(_ r:Reading) -> Report? {
    if r.state == .paused { return Report(r,.inactive,L("Пауза при активном VPN", "Paused while VPN is active"),[Evidence(L("Маршрут", "Route"),L("Через VPN", "Via VPN"),nil),Evidence("ZapretMac",L("На паузе", "Paused"),nil)],[L("Это штатно. Чтобы проверить именно ZapretMac, отключи VPN в его клиенте, дождись запуска службы и повтори проверку.", "This is expected. To test ZapretMac, disconnect the VPN in its client, wait for the service to start, then retry.")]) }
    if r.observation == .missingService || r.observation == .noRoute {
        let h = helpFor(.zap,r)
        return Report(r,.failed,h.fact,[Evidence(r.observation == .missingService ? L("Служба", "Service"):L("Сеть", "Network"),r.observation == .missingService ? L("Нет файла запуска", "Missing launch file"):L("Нет маршрута", "No route"),false)],h.steps)
    }
    let cfg = ZapSettings()
    let name = strategies.first{$0[0] == cfg.strategy}?[1] ?? cfg.strategy
    if !strategies.isEmpty && !cfg.strategy.isEmpty && !strategies.contains(where:{$0[0] == cfg.strategy}) {
        return Report(r,.failed,L("Сохранённой стратегии нет в установленной версии", "The saved strategy is unavailable in this version"),[Evidence(L("Стратегия", "Strategy"),cfg.strategy,false)],[L("В разделе ZapretMac выбери доступную стратегию и нажми «Сохранить».", "Choose an available strategy in ZapretMac and click Save."),L("Запусти службу заново и повтори проверку.", "Restart the service and retry.")])
    }
    if !cfg.mode.isEmpty && !["any","loaded","none"].contains(cfg.mode) {
        return Report(r,.failed,L("Неизвестный режим IPSet", "Unknown IPSet mode"),[Evidence("IPSet",cfg.mode,false)],[L("В разделе ZapretMac выбери режим IPSet и сохрани выбор. Затем перезапусти службу.", "Select an IPSet mode in ZapretMac, save it and restart the service.")])
    }
    let required = zapLists
    if let missing = required.first(where:{!fm.isReadableFile(atPath:zapPrefs.appendingPathComponent("lists/\($0).txt").path)}) {
        return Report(r,.failed,L("Службе недоступен список", "The service can’t read a list"),[Evidence(L("Файл", "File"),missing+".txt",false)],[L("Нажми «Открыть списки» в ZapretMac. Восстанови \(missing).txt из своей копии или через оригинальное приложение.", "Choose Open lists in ZapretMac. Restore \(missing).txt from your backup or through the original app."),L("После восстановления запусти службу и повтори проверку.", "Start the service and retry after restoring the list.")])
    }
    guard r.state == .up else {
        let h = helpFor(.zap,r)
        return Report(r,.failed,h.fact,[Evidence(L("Служба", "Service"),r.label,false),Evidence(L("Стратегия", "Strategy"),name,nil)],h.steps)
    }
    return nil
}
func checkZap(_ r:Reading) -> Report {
    if let issue = zapLocalFailure(r) { return issue }
    let cfg = ZapSettings()
    let name = strategies.first{$0[0] == cfg.strategy}?[1] ?? cfg.strategy
    let (a,whyA) = WebProbe.discord.run()
    let (b,whyB) = WebProbe.youtube.run()
    let rows = [Evidence(L("Интерфейс", "Interface"),"utun50"),Evidence(L("Стратегия", "Strategy"),name,nil),a,b]
    if whyA == nil && whyB == nil { return Report(r,.passed,L("Оба сайта ответили по HTTPS", "Both HTTPS endpoints responded"),rows,[L("Проверены шлюз Discord и контрольный адрес YouTube. Голосовую связь и скорость видео эти запросы не измеряют.", "Tested the Discord gateway and a YouTube endpoint. Voice calls and video speed weren’t tested.")]) }
    let down = [a,b].filter{$0.pass == false}.map{$0.name}.joined(separator:L(" и ", " and "))
    var fixes = [String]()
    for why in [whyA,whyB] { if let why, !fixes.contains(why) { fixes.append(why) } }
    if a.pass != b.pass { fixes.append(L("Вторая проверка прошла. Проверь исключения для \(down) в списках ZapretMac. Если их нет, сравни стратегии через «Тест стратегий».", "The other test passed. Check the ZapretMac exclusion lists for \(down). If it isn’t listed, run Test strategies.")) }
    else { fixes.append(L("Если другие сайты доступны, сравни текущую стратегию \(name) с результатами «Теста стратегий» в ZapretMac.", "If other sites work, compare the current strategy \(name) with the results of Test strategies in ZapretMac.")) }
    return Report(r,.failed,L("Не прошла проверка \(down)", "\(down) check failed"),rows,fixes)
}

extension Model {
    func diagnose(_ services:[Service]) {
        let requested = Set(services).intersection(visibleServices).subtracting(testing)
        guard !requested.isEmpty && !busy else { return }
        let generation = checkID
        testing.formUnion(requested)
        for service in requested { reports.removeValue(forKey:service) }
        let start = ProcessInfo.processInfo.systemUptime
        let queue = DispatchQueue.global(qos:.userInitiated)
        queue.async {
            let snapshot = readings(Array(requested))
            for service in requested {
                guard let fresh = snapshot[service] else { continue }
                queue.async {
                    let output:Report
                    if fresh.observation == .notInstalled {
                        let hint = helpFor(service,fresh)
                        output = Report(fresh,.inactive,hint.fact,[Evidence(L("Приложение", "Application"),L("Не найдено", "Not found"),nil)],hint.steps)
                    } else {
                    switch service {
                    case .tg: output = checkTG(fresh)
                    case .vpn: output = checkHapp(fresh)
                    case .zap: output = checkZap(fresh)
                    }
                    }
                    let delay = max(0,0.52-(ProcessInfo.processInfo.systemUptime-start))
                    DispatchQueue.main.asyncAfter(deadline:.now()+delay) {
                        guard self.checkID == generation else { return }
                        self.testing.remove(service)
                        // Never overwrite a newer connection state with a slow HTTPS result.
                        if self.lastScanStart > start && self.values[service] != fresh { return }
                        self.reports[service] = output
                        self.values[service] = fresh
                        self.date = Date()
                    }
                }
            }
        }
    }
    func clearChecks() {
        checkID += 1
        reports.removeAll()
        testing.removeAll()
    }
}
