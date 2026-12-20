import AppKit

enum Verdict { case passed, failed, inactive }
struct Evidence: Identifiable {
    var name:String
    var detail:String
    var pass:Bool?
    var id:String { name }
    init(_ label:String,_ value:String,_ flag:Bool? = true) { name = label; detail = value; pass = flag }
}
enum Recovery {
    case restartProxy, startProxy, connectTelegram, openHapp, openProxy, openZap, proxyPanel, zapPanel, lists
}
struct Report {
    var verdict:Verdict
    var title:String
    var rows:[Evidence]
    var remedy:[String]
    var recovery:Recovery?
    var date = Date()
    var reading:Reading
    init(_ reading:Reading,_ verdict:Verdict,_ title:String,_ rows:[Evidence],_ remedy:[String] = [], recovery:Recovery? = nil) {
        self.recovery = recovery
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
    typealias Result = (row:Evidence, advice:String?, connectionFailure:Bool)
    func interpret(_ code:Int32,_ answer:String) -> Result {
        let fields = answer.split(separator:" ")
        let http = Int(fields.first ?? "") ?? 0
        let ms = Int(((Double(fields.last ?? "") ?? 0)*1000).rounded())
        if code == 0 && http == status { return (Evidence(label,L("HTTP \(http) · \(ms) мс", "HTTP \(http) · \(ms) ms")),nil,false) }
        let reason:String, fix:String
        switch code {
        case 6:
            reason = L("DNS не нашёл адрес", "DNS lookup failed")
            fix = L("Mac не нашёл адрес сайта. Открой в Safari другой сайт. Если он тоже не загрузится, подключись к другой сети Wi-Fi.", "Your Mac couldn’t find the website. Try another site in Safari. If that fails too, switch Wi-Fi networks.")
        case 7:
            reason = L("Нет связи с портом 443", "Port 443 unreachable")
            fix = L("Не удалось подключиться к \(label). Открой сайт в Safari. Если он загрузился, повтори проверку через минуту.", "Flow couldn’t connect to \(label). Open the site in Safari. If it loads, check again in a minute.")
        case 28:
            reason = L("Нет ответа за 5 с", "No response in 5 s")
            fix = L("Сайт не ответил за 5 секунд. Открой его в Safari. Если появится страница входа в Wi-Fi, сначала войди в сеть.", "Try a different network. If the problem only affects Wi-Fi, check whether it requires a sign-in.")
        case 35,51,60:
            reason = code == 60 ? L("Сертификат отклонён", "Certificate rejected") : L("Сбой TLS", "TLS failed")
            fix = L("Mac не смог установить безопасное соединение. В Системных настройках → Основные → Дата и время проверь часы. Не обходи предупреждения браузера.", "Check System Settings → General → Date & Time. Don’t bypass browser security warnings.")
        case 45:
            reason = L("Туннель недоступен", "Tunnel unavailable")
            fix = L("Mac не смог отправить запрос через VPN. Подключись заново в Happ и повтори проверку.", "Your Mac couldn’t use the VPN. Reconnect in Happ and check again.")
        case 56,52:
            reason = L("Соединение закрыто", "Connection closed")
            fix = L("Связь прервалась до ответа сайта. Попробуй другую сеть Wi-Fi и повтори проверку.", "The server or network interrupted the request. Try another network and repeat the test.")
        default:
            reason = http > 0 ? "HTTP \(http)" : L("Сетевая ошибка \(code)", "Network error \(code)")
            if http == 429 { fix = L("Сайт получил слишком много запросов. Подожди несколько минут и повтори проверку.", "The website received too many requests. Wait a few minutes and try again.") }
            else if (500...599).contains(http) { fix = L("Сервер вернул ошибку. Повтори позже, менять настройки сейчас не нужно.", "The server returned an error. Try again later before changing any settings.") }
            else if http == 403 { fix = L("Сайт не разрешил автоматическую проверку. Открой его в Safari. Если он работает, менять настройки не нужно.", "The server rejected the request. Check access in a browser before changing the app settings.") }
            else { fix = L("Сайт не дал ожидаемого ответа. Открой \(label) в Safari. Если появится страница входа в Wi-Fi, войди в сеть.", "The response was unexpected. Open \(label) in Safari and check for a Wi-Fi sign-in page.") }
        }
        return (Evidence(label,reason,false),fix,[6,7,28,45,52,56].contains(code))
    }
    func run(interface:String? = nil) -> Result {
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
        return Report(r,r.state == .down ? .inactive : .failed,guide.fact,[Evidence(L("Профиль Happ", "Happ profile"),r.label,r.state == .down ? nil:false)],guide.steps,recovery:.openHapp)
    }
    let source = command("/usr/sbin/scutil",["--nc","status",r.identifier]).1
    let interfaces = source.split(separator:"\n").filter{$0.contains("InterfaceName")}.compactMap{$0.split(separator:" ").last.map(String.init)}
    guard let device = interfaces.first(where:{$0.range(of:"^utun[0-9]+$",options:.regularExpression) != nil}),
          command("/sbin/ifconfig",[device]).1.contains("UP") else {
        return Report(r,.failed,L("Happ показывает подключение, но Flow пока не видит работающий VPN", "Happ shows a connection, but Flow can’t confirm the VPN is ready"),[Evidence(L("Профиль","Profile"),r.label),Evidence(L("Интерфейс","Interface"),L("Нет активного utun","No active utun"),false)],[
            L("Нажми «Открыть Happ» и подключись к выбранному серверу ещё раз.", "Click Open Happ and reconnect to the selected server."),
            L("Если через минуту ошибка осталась, выбери другой сервер в Happ и повтори проверку в Flow.", "If it still fails after a minute, choose another server in Happ and run the check again.")
        ],recovery:.openHapp)
    }
    let (answer,action,connectionFailure) = WebProbe.apple.run(interface:device)
    let rows = [Evidence(L("Профиль Happ", "Happ profile"),L("Подключён", "Connected")),Evidence(L("Туннель", "Tunnel"),device),answer]
    if let action {
        var steps = [action]
        if connectionFailure {
            steps.append(L("Если другие сайты тоже не открываются, нажми «Открыть Happ». Выбери другой сервер, подключись и повтори проверку.", "If other sites also fail, click Open Happ. Connect to a different server and check again."))
        }
        return Report(r,.failed,L("Не удалось проверить доступ к Apple через VPN", "Flow couldn’t verify access to Apple through the VPN"),rows,steps,recovery:connectionFailure ? .openHapp : nil)
    }
    return Report(r,.passed,L("Сайт Apple открылся через VPN", "The Apple website loaded through the VPN"),rows,[
        L("Если нужный сайт всё ещё не открывается, выбери другой сервер в Happ и попробуй снова.", "If a particular website still won’t open, try another server in Happ.")
    ])
}

struct TGPath {
    var port:Int
    var clients:Int
    var peers:Int
    var telegramOpen:Bool
    var fallback:Int
    var resets:Int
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
    static func observe(port:Int) -> Self {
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
        return Self(port:port,clients:linked,peers:peers,telegramOpen:open,fallback:stats.0,resets:stats.1)
    }
    func report(_ r:Reading) -> Report {
        var rows = [Evidence(L("Порт", "Port"),r.identifier),Evidence(L("Telegram → прокси", "Telegram → proxy"),clients > 0 ? L("\(clients) соедин.", "\(clients) active") : telegramOpen ? L("Нет соединения", "No connection"):L("Клиент закрыт", "Client closed"),clients > 0 ? true : telegramOpen ? false:nil), Evidence(L("Внешние TCP-связи", "External TCP sessions"),"\(peers)",peers > 0 ? true : clients > 0 ? false:nil)]
        if fallback+resets > 0 { rows.append(Evidence(L("За 2 мин", "Last 2 min"),L("Резерв \(fallback) · сбои \(resets)", "Fallbacks \(fallback) · errors \(resets)"),resets >= 3 || fallback >= 3 ? false:nil)) }
        if clients == 0 && telegramOpen {
            return Report(r,.failed,L("Telegram открыт, но не использует TG WS Proxy", "Telegram is open but isn’t using TG WS Proxy"),rows,[
                L("Нажми «Открыть в Telegram». В появившемся окне Telegram подтверди подключение.", "Click Open in Telegram, then confirm the connection in Telegram."),
                L("Открой любой чат. Вернись в Flow и запусти проверку ещё раз.", "Open any chat, then return to Flow and check again.")
            ],recovery:.connectTelegram)
        }
        if clients == 0 {
            return Report(r,.inactive,L("Открой Telegram, чтобы проверить связь", "Open Telegram to check the connection"),rows,[
                L("Пока Telegram закрыт, проверить его подключение нельзя. Открой чат и повтори проверку.", "Flow needs Telegram to be running. Open a chat and check again.")
            ])
        }
        if peers == 0 {
            return Report(r,.failed,L("Telegram подключился к прокси, но чаты могут не загружаться", "Telegram reached the proxy, but chats may not load"),rows,[
                L("Открой новый чат с фото. Если фото загрузилось, повтори проверку.", "Open a different chat with a photo. If it loads, check again."),
                L("Если фото не открывается, попробуй открыть сайт в Safari. Если сайт тоже не работает, подключись к другой сети Wi-Fi.", "If the photo won’t load, try a website in Safari. If that fails too, try another Wi-Fi network."),
                L("Если сайты работают, нажми «Перезапустить прокси» и снова открой фото.", "If websites work, click Restart proxy and try the photo again.")
            ],recovery:.restartProxy)
        }
        if resets >= 3 || fallback >= 3 {
            let title = resets >= 3
                ? L("За 2 минуты было несколько сбоев связи с Telegram", "Telegram had several connection errors in the last 2 minutes")
                : L("За 2 минуты прокси несколько раз пробовал запасное подключение", "The proxy tried a backup connection several times in the last 2 minutes")
            return Report(r,.failed,title,rows,[
                L("Открой новое фото в Telegram. Если оно загрузилось, ничего не меняй. Повтори проверку через 2 минуты.", "Open a new photo in Telegram. If it loads, leave your settings as they are and check again in 2 minutes."),
                L("Если фото не загружается, нажми «Перезапустить прокси». После короткой паузы открой фото снова.", "If the photo is stuck, click Restart proxy. Telegram will briefly disconnect. Try the photo again."),
                L("Не помогло? Попробуй другую сеть Wi-Fi, например раздай интернет с телефона.", "Still stuck? Connect your Mac to another Wi-Fi network and try again.")
            ],recovery:.restartProxy)
        }
        return Report(r,.passed,L("Telegram подключён через TG WS Proxy", "Telegram is connected through TG WS Proxy"),rows,[
            L("Чтобы проверить доставку, отправь сообщение в «Избранное». Сам Flow сообщения не отправляет.", "To test delivery, send a message to Saved Messages. Flow doesn’t send messages.")
        ])
    }
}
func checkTG(_ r:Reading) -> Report {
    if case .portTaken(let port) = r.observation {
        let names = command("/usr/sbin/lsof",["-nP","-iTCP:\(port)","-sTCP:LISTEN","-Fc"]).1.split(separator:"\n").filter{$0.hasPrefix("c")}.map{String($0.dropFirst())}.filter{$0 != "TgWsProxy"}
        let h = helpFor(.tg,r)
        return Report(r,.failed,h.fact,[Evidence(L("Программа","App"),names.first ?? L("Другая программа","Another app"),false)],h.steps,recovery:.proxyPanel)
    }
    guard let data = try? Data(contentsOf:tgPrefs), let draft = try? ProxyDraft.load(data), let port = Int(draft.port), (1...65535).contains(port) else {
        var missing = r
        missing.observation = .configMissing
        let h = helpFor(.tg,missing)
        return Report(r,.failed,h.fact,[Evidence("config.json",L("Не удалось прочитать настройки","Couldn’t read settings"),false)],h.steps,recovery:.openProxy)
    }
    guard r.state == .up else {
        let h = helpFor(.tg,r)
        return Report(r,.failed,h.fact,[Evidence("TG WS Proxy",r.label,false),Evidence(L("Ожидаемый адрес", "Expected address"),"\(draft.host):\(port)",nil)],h.steps,recovery:r.state == .down ? .startProxy : .restartProxy)
    }
    guard r.identifier.hasSuffix(":\(port)") else {
        return Report(r,.failed,L("Настройки прокси в Flow и в приложении различаются", "The proxy is still using different settings"),[Evidence(L("В настройках", "Configured"),String(port),nil),Evidence(L("Сейчас", "Active"),r.identifier,false)],[
            L("Нажми «Перезапустить прокси», чтобы применить сохранённые настройки.", "Click Restart proxy to apply the saved settings."),
            L("В Flow открой TG WS Proxy → «Открыть в Telegram». Подтверди подключение и открой чат.", "In Flow, choose TG WS Proxy → Open in Telegram. Confirm the connection and open a chat.")
        ],recovery:.restartProxy)
    }
    return TGPath.observe(port:port).report(r)
}

// A nil result means local checks passed. Only a manual check may contact websites.
func zapLocalFailure(_ r:Reading) -> Report? {
    if r.state == .paused || r.observation == .missingService || r.observation == .noRoute {
        let h = helpFor(.zap,r)
        let paused = r.state == .paused
        return Report(r,paused ? .inactive : .failed,h.fact,[Evidence("ZapretMac",r.label,paused ? nil:false)],h.steps,recovery:r.observation == .missingService ? .openZap:nil)
    }
    let cfg = ZapSettings()
    let name = strategies.first{$0[0] == cfg.strategy}?[1] ?? cfg.strategy
    if !strategies.isEmpty && !cfg.strategy.isEmpty && !strategies.contains(where:{$0[0] == cfg.strategy}) {
        return Report(r,.failed,L("В ZapretMac больше нет выбранного способа подключения", "The selected connection method is no longer available"),[Evidence(L("Стратегия","Strategy"),cfg.strategy,false)],[
            L("Открой ZapretMac в Flow. В строке «Стратегия» выбери вариант, с которым сайты открывались раньше. Если не помнишь, начни с первого в списке.", "Open ZapretMac in Flow. Under Strategy, choose a previously working option or start with the first one."),
            L("Нажми «Сохранить», затем «Запустить» или «Перезапустить». Попробуй открыть YouTube.", "Click Save, then Start or Restart. Try opening YouTube.")
        ],recovery:.zapPanel)
    }
    if !cfg.mode.isEmpty && !["any","loaded","none"].contains(cfg.mode) {
        return Report(r,.failed,L("ZapretMac не распознал настройку выбора сайтов", "ZapretMac didn’t recognize the website selection setting"),[Evidence("IPSet",cfg.mode,false)],[
            L("В Flow открой ZapretMac. Под «Стратегией» выбери «Из списка», чтобы использовать сохранённый список адресов.", "Open ZapretMac in Flow. Below Strategy, select From list to use your saved addresses."),
            L("Нажми «Сохранить», затем «Запустить» или «Перезапустить» и проверь сайт ещё раз.", "Click Save, then Start or Restart and try the website again.")
        ],recovery:.zapPanel)
    }
    if let missing = zapLists.first(where:{!fm.isReadableFile(atPath:zapPrefs.appendingPathComponent("lists/\($0).txt").path)}) {
        var issue = r
        issue.observation = .missingList(missing+".txt")
        let h = helpFor(.zap,issue)
        return Report(r,.failed,h.fact,[Evidence(L("Файл","File"),missing+".txt",false)],h.steps,recovery:.lists)
    }
    guard r.state == .up else {
        let h = helpFor(.zap,r)
        return Report(r,.failed,h.fact,[Evidence(L("Служба","Service"),r.info,false),Evidence(L("Стратегия","Strategy"),name,nil)],h.steps,recovery:.zapPanel)
    }
    return nil
}
func checkZap(_ r:Reading) -> Report {
    if let issue = zapLocalFailure(r) { return issue }
    let cfg = ZapSettings()
    let name = strategies.first{$0[0] == cfg.strategy}?[1] ?? cfg.strategy
    let (a,whyA,connectionA) = WebProbe.discord.run()
    let (b,whyB,connectionB) = WebProbe.youtube.run()
    let rows = [Evidence(L("Интерфейс", "Interface"),"utun50"),Evidence(L("Стратегия", "Strategy"),name,nil),a,b]
    if whyA == nil && whyB == nil { return Report(r,.passed,L("Discord и YouTube ответили", "Discord and YouTube responded"),rows,[L("Для проверки звука зайди в голосовой канал Discord. Для проверки видео запусти ролик на YouTube.", "Join a Discord voice channel to test audio. Play a YouTube video to check playback.")]) }
    let down = [a,b].filter{$0.pass == false}.map{$0.name}.joined(separator:L(" и ", " and "))
    var fixes = [String]()
    for why in [whyA,whyB] { if let why, !fixes.contains(why) { fixes.append(why) } }
    let suggestTest = (connectionA || whyA == nil) && (connectionB || whyB == nil)
    if suggestTest {
        fixes.append(L("Если другие сайты работают, но открыть \(down) всё ещё не получается, открой ZapretMac → «Тест стратегий». Связь может ненадолго прерваться.", "If other sites work but you still can’t open \(down), choose ZapretMac → Test strategies. This can interrupt the connection briefly."))
        fixes.append(L("В «Отчёте о тесте» найди вариант, с которым сайт открылся. Выбери его в «Стратегии», нажми «Сохранить» и «Перезапустить».", "In Test report, find an option that reached the site. Select it under Strategy, click Save, then Restart."))
    }
    return Report(r,.failed,L("Flow не смог проверить доступ к \(down)", "Flow couldn’t verify access to \(down)"),rows,fixes,recovery:suggestTest ? .zapPanel : nil)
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
