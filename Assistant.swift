import Foundation

struct SupportQuery {
    var service:Service
    var intent:Intent
    var retry = false

    static func resolve(_ text:String, previous:SupportQuery?, net:IntentNet) -> Self? {
        let q = Question(text)
        guard !(q.tg && q.zap) else { return nil }
        let named:Service? = q.tg ? .tg : q.zap ? .zap : nil
        let (prediction,confidence) = net.classify(q.words)
        let intent:Intent = q.words.isEmpty && named != nil ? .status : prediction
        guard intent != .other, q.words.isEmpty || confidence >= 0.45 else { return nil }
        let implied:Service?
        switch intent {
        case .strategy,.ipset,.lists,.pause: implied = .zap
        case .logs,.pool,.link,.port: implied = .tg
        default: implied = nil
        }
        // Generic words like "video" or "password" alone are not a service selection.
        if named == nil && previous != nil && intent == .status && q.words.allSatisfy({net.vocabulary[$0] == nil}) { return nil }
        if named == nil && previous == nil {
            let unique = ["ipset","ипсет","айписет","mtproto","1443","utun50","tgws","стратегий","стратегию","стратегии","стратегия","strategies","strategy","websocket","fallback"]
            guard implied != nil && !Set(unique).isDisjoint(with:q.words) else { return nil }
        }
        guard let service = named ?? implied ?? previous?.service, service != .vpn else { return nil }
        if intent == .retry, previous == nil, named != nil {
            return Self(service:service,intent:.status)
        }
        if intent == .retry {
            guard let previous, previous.service == service else { return nil }
            return Self(service:service,intent:previous.intent,retry:true)
        }
        let topic:Intent
        switch (service,intent) {
        case (.zap,.link): topic = .strategy
        case (.tg,.video): topic = .media
        case (.tg,.voice): topic = .status
        case (.zap,.media),(.zap,.video): topic = q.discord ? .status : .video
        default: topic = implied != nil && implied != service ? .status : intent
        }
        return Self(service:service,intent:topic)
    }
}

// Keep conversational detours separate from requests that can run a local check.
struct SupportDialogue {
    private(set) var previous:SupportQuery?
    private(set) var detours = 0

    mutating func route(_ text:String, net:IntentNet) -> Result {
        let q = Question(text)
        let words = Set(q.words)
        let short = text.lowercased().replacingOccurrences(of:"ё",with:"е")
            .split { !$0.isLetter && !$0.isNumber }.joined(separator:" ")
        if detours > 0, let previous,
           ["да","давай","вернемся","продолжим","продолжить","да давай","да вернемся","ок","yes","continue","resume","sure","ok"].contains(short) {
            detours = 0
            return .check(previous)
        }

        let coding = !words.isDisjoint(with:["python","питон","питоне","питона","javascript","html","программирование","калькулятор"])
            || (!words.isDisjoint(with:["скрипт","бота","код","программу","script","bot","code","program"]) &&
                !words.isDisjoint(with:["напиши","напишешь","написать","создай","сделай","сгенерируй","write","create","make","generate","build"]))
            || short.contains("hello world")
        let unrelated = !words.isDisjoint(with:["погода","погоду","погоды","анекдот","шутку","стих","стихи","рецепт","музыку","песню","weather","poem","joke","recipe","song"])
        if !coding && !unrelated, let article = Article.match(text,previous:previous?.service) {
            previous = SupportQuery(service:article.service,intent:article.intent)
            detours = 0
            return .reply(SupportAnswer(title:L("Справка · ","Guide · ") + article.service.rawValue,steps:article.steps,target:article.service))
        }
        if !coding && !unrelated, let query = SupportQuery.resolve(text,previous:previous,net:net) {
            previous = query
            detours = 0
            return .check(query)
        }

        let title:String
        if coding {
            title = L("Скрипты я не пишу. Могу помочь с подключением.", "I can’t write scripts, but I can help troubleshoot your connection.")
        } else if ["привет","здравствуй","здравствуйте","hi","hello","hey"].contains(short) {
            title = L("Привет! Помогу разобраться с подключением.", "Hi! I can help troubleshoot your connection.")
        } else if ["спасибо","спс","thanks","thank you"].contains(short) {
            return .reply(SupportAnswer(title:L("Пожалуйста!", "You’re welcome!"),steps:[]))
        } else if q.tg && q.zap && !unrelated {
            return .reply(SupportAnswer(title:L("С какого сервиса начнём?", "Which service shall we check first?"),steps:[],choices:Self.services))
        } else if !unrelated && net.classify(q.words).0 != .other {
            if q.tg || q.zap {
                let service:Service = q.tg ? .tg : .zap
                return .reply(SupportAnswer(title:Self.followUp(.status,service),steps:[],choices:[service.rawValue]))
            }
            title = L("Давай уточним, где возникла проблема.", "Let’s narrow down the connection issue.")
        } else {
            title = L("Я помогаю только с подключениями TG WS Proxy и ZapretMac.", "I only help with TG WS Proxy and ZapretMac connections.")
        }
        detours += 1
        if let last = previous {
            let prompt = Self.followUp(last.intent,last.service)
            if detours > 1 {
                return .reply(SupportAnswer(title:prompt,steps:[],choices:[Self.resume]))
            }
            return .reply(SupportAnswer(title:title,steps:[prompt],choices:[Self.resume]))
        }
        let prompt = L("Что проверим на этом Mac — Telegram, Discord или YouTube?", "What should we check on this Mac — Telegram, Discord or YouTube?")
        if detours > 1 {
            return .reply(SupportAnswer(title:L("Если есть сбой, выбери сервис или опиши, что не загружается.", "If something is wrong, select a service or tell me what won’t load."),steps:[],choices:Self.services))
        }
        return .reply(SupportAnswer(title:title,steps:[prompt],choices:Self.services))
    }

    enum Result {
        case check(SupportQuery)
        case reply(SupportAnswer)
    }
    static let services = ["Telegram","Discord","YouTube"]
    static var resume:String { L("Продолжить","Resume") }
    private static func followUp(_ intent:Intent,_ service:Service) -> String {
        switch intent {
        case .port: return L("Вернёмся к порту TG WS Proxy? Могу проверить, слушает ли его прокси.", "Back to the TG WS Proxy port? I can check whether the proxy is listening.")
        case .media: return L("Вернёмся к загрузке медиа в Telegram? Могу ещё раз проверить связь с прокси.", "Back to Telegram media downloads? I can recheck the proxy connection.")
        case .voice: return L("Вернёмся к голосовой связи в Discord? Могу проверить состояние ZapretMac.", "Back to Discord voice? I can check ZapretMac’s status.")
        case .video: return L("Вернёмся к видео на YouTube? Могу проверить, запущен ли ZapretMac.", "Back to YouTube playback? I can check if ZapretMac is running.")
        case .pause: return L("Вернёмся к ZapretMac и проверим, осталась ли пауза из-за VPN?", "Back to ZapretMac? Shall we see whether it’s paused for VPN?")
        case .strategy,.ipset,.lists: return L("Продолжим разбираться с настройками ZapretMac?", "Shall we continue troubleshooting ZapretMac settings?")
        default: return service == .tg
            ? L("Проверим, подключён ли Telegram к TG WS Proxy?", "Shall we check if Telegram is connected to TG WS Proxy?")
            : L("Проверим, работает ли служба ZapretMac?", "Shall we check if the ZapretMac service is running?")
        }
    }
}

struct SupportAnswer {
    var title:String
    var steps:[String]
    var target:Service?
    var settings = false
    var choices:[String] = []
    var recovery:Recovery?
    var shieldPage:Int?

    static func inspect(_ query:SupportQuery, recent:Report?, includeVPN:Bool) -> Self {
        let s = query.service
        let snapshot = readings(s == .zap && includeVPN ? [.vpn,.zap] : [s])
        guard let r = snapshot[s] else { return Self(title:L("Нет данных о сервисе", "No service data"),steps:[],target:s) }
        if r.observation == .notInstalled { return compose(query,r,nil) }
        let report:Report?
        if s == .tg { report = checkTG(r) }
        else if let issue = zapLocalFailure(r) { report = issue }
        else if let recent, recent.reading == r, (0...120).contains(Date().timeIntervalSince(recent.date)) {
            report = recent
        } else { report = nil }
        return compose(query,r,report)
    }

    static func compose(_ q:SupportQuery,_ r:Reading,_ report:Report?) -> Self {
        let s = q.service
        if r.observation == .notInstalled {
            let h = helpFor(s,r)
            return Self(title:h.fact,steps:h.steps,target:s,settings:true)
        }
        var title = report?.title ?? helpFor(s,r).fact
        var steps = report?.remedy ?? []
        if r.state == .paused && s == .zap {
            title = L("ZapretMac на паузе из-за VPN. Это штатно.", "ZapretMac is paused for VPN. This is expected.")
            steps = [L("Перезапуск не нужен. Если Discord или YouTube сейчас недоступен, проверь соединение в VPN-клиенте.", "No restart needed. If Discord or YouTube is unreachable, check the connection in your VPN app."),
                     L("Чтобы проверить сам ZapretMac, отключи VPN, когда это будет удобно, и повтори проверку.", "To test ZapretMac itself, disconnect the VPN when convenient and run the check again.")]
        } else if report == nil && s == .zap && r.state == .up {
            title = L("ZapretMac запущен. Сайты ещё не проверены.", "ZapretMac is running. Websites haven’t been tested yet.")
            steps = [L("Нажми «Проверить». Flow попробует открыть Discord и YouTube и подскажет, что делать дальше.", "Click Check. Flow will test Discord and YouTube and suggest what to do next.")]
        }
        if s == .tg && report?.verdict == .passed && q.intent == .status {
            steps = [L("Попробуй отправить сообщение в «Избранное». Flow видит подключение, но не читает сообщения и не проверяет их доставку.", "Send a message to Saved Messages. Flow sees the connection but doesn’t read messages or check delivery."),
                     L("Если сообщение не уходит, открой TG WS Proxy в Flow и нажми «Перезапустить прокси». Затем попробуй ещё раз.", "If the message won’t send, open TG WS Proxy in Flow and click Restart proxy. Then try again.")]
        }
        let hasProblem = r.state == .paused || report?.verdict == .failed || report?.verdict == .inactive
        let symptom = [Intent.start,.voice,.media,.video,.status].contains(q.intent)
        if !(hasProblem && (symptom || q.intent == .port)), let guide = guide(q.intent,service:s) {
            steps = guide
        } else if steps.isEmpty { steps = helpFor(s,r).steps }
        if q.retry && r.state == .up && (report?.recovery == .restartProxy || !hasProblem) {
            steps = [
                L("Подключи Mac к другой сети, например к точке доступа телефона. Открой тот же чат или сайт.", "Try another network, such as your phone’s hotspot. Open the same chat or site."),
                L("Если всё заработало, вернись к своей сети и подключись к ней заново. Если нет, нажми «Проверить» и посмотри, изменилось ли сообщение.", "If it works, reconnect to your usual network. Otherwise, click Check to see if the problem has changed.")
            ]
        }
        return Self(title:title,steps:steps,target:s,recovery:hasProblem && (symptom || q.intent == .port) ? report?.recovery : nil)
    }

    static func guide(_ intent:Intent, service:Service) -> [String]? {
        switch intent {
        case .port: return [
            L("В TG WS Proxy → Настройки → MTProto проверь IP и порт. Для работы только на этом Mac используй 127.0.0.1.", "Check the address and port in TG WS Proxy → Settings → MTProto. Use 127.0.0.1 for this Mac only."),
            L("Если меняешь порт, выбери свободный, сохрани и перезапусти прокси. Нажми «Открыть в Telegram», чтобы обновить подключение.", "If changing ports, pick a free port, save and restart the proxy. Choose Open in Telegram to update the connection.")]
        case .link: return [
            L("Нажми TG WS Proxy → «Открыть в Telegram», затем подтверди локальный прокси в Telegram.", "Choose TG WS Proxy → Open in Telegram and confirm the local proxy in Telegram."),
            L("После смены ключа в «Настройки → MTProto» повтори подключение. Ссылка содержит секретный ключ, не отправляй её в чат.", "After changing the key in Settings → MTProto, connect again. The link contains your private key. Keep it out of chats.")]
        case .logs: return [
            L("Открой TG WS Proxy → «Открыть логи». Повтори действие, которое зависает, и найди запись с тем же временем.", "Choose TG WS Proxy → Open logs. Reproduce the problem and look for the matching timestamp."),
            L("Параметры журнала находятся в «Настройки → Ресурсы». Перед отправкой отчёта удали ссылки и ключи.", "Log options are in Settings → Resources. Remove links and keys before sharing a report.")]
        case .media: return [
            L("Сравни текстовое сообщение и небольшое фото в одном чате. Если зависает только фото, проверь загрузку медиа в настройках Telegram.", "Compare a text message and a small photo in one chat. If only the photo stalls, check Telegram’s media download settings."),
            L("Нажми на фото, чтобы загрузить его вручную. Если оно всё ещё не открывается, нажми TG WS Proxy → «Перезапустить прокси» и попробуй снова.", "Click the photo to download it manually. If it still won’t open, choose TG WS Proxy → Restart proxy and try again.")]
        case .pool: return [
            L("Проверь TG WS Proxy → Настройки → Ресурсы. При пуле 0 прямой маршрут WebSocket отключён.", "Check TG WS Proxy → Settings → Resources. A pool size of 0 disables direct WebSocket connections."),
            L("Если Telegram работает, оставь настройки как есть. Если чаты зависают, нажми TG WS Proxy → «Перезапустить прокси» и открой чат снова.", "If Telegram works, leave the settings alone. If chats freeze, choose TG WS Proxy → Restart proxy and try again.")]
        case .strategy: return [
            L("Универсальной стратегии нет. Запомни текущую и открой ZapretMac → «Тест стратегий» без VPN. Тест временно прерывает связь.", "Note your current strategy. Run ZapretMac → Test strategies with VPN off. The test briefly interrupts connectivity."),
            L("В «Отчёте о тесте» найди вариант для нужного сайта. Выбери его, сохрани и перезапусти службу.", "Use Test report to find a strategy for your site. Select it, save and restart the service.")]
        case .lists: return [
            L("В ZapretMac нажми «Открыть списки». Сохрани резервную копию. Проверь домен в list-general-user.txt и исключения в list-exclude-user.txt.", "Choose Open lists in ZapretMac and make a backup. Check the domain in list-general-user.txt and exclusions in list-exclude-user.txt."),
            L("После изменения списков перезапусти службу и повтори проверку.", "After editing lists, restart the service and run the check again.")]
        case .ipset: return [
            L("В ZapretMac строка IPSet задаёт охват по IP. Доступны все адреса, адреса из списка и выключенный режим.", "IPSet controls IP coverage in ZapretMac. Choose All addresses, From list or Off."),
            L("Запомни исходный режим. Изменения вступят в силу после сохранения и перезапуска службы.", "Note the original mode. Save the change and restart the service to apply it.")]
        case .voice: return [
            L("Проверка HTTPS не измеряет голосовую связь. Если вошёл в канал без звука, проверь устройства ввода и вывода в Discord и доступ к микрофону в macOS.", "HTTPS checks cannot test voice. For a silent channel, check Discord’s input and output devices and microphone access in macOS."),
            L("Если зависает RTC, сравни тот же канал с другой сетью. Это поможет отделить проблему сети от настройки звука.", "If RTC gets stuck, try the same channel on another network to distinguish a network issue from audio settings.")]
        case .video: return [
            L("Тест YouTube проверяет доступ к сайту. Скорость видео он не измеряет. Сравни один ролик на низком качестве и в обычном режиме.", "The YouTube check tests reachability. It cannot measure streaming speed. Compare the same video at low and normal quality."),
            L("Если страница открывается, а ролик зависает, сравни с другой сетью. Если это помогло, попробуй подключиться к своей сети заново.", "If the page opens but playback stalls, compare another network. If that helps, try reconnecting to your usual network.")]
        case .access: return [
            L("Для обращения к меню других приложений открой настройки Flow → «Доступ». Разрешение «Универсальный доступ» нужно для теста стратегий и оригинальных настроек.", "Open Flow settings → Access. Accessibility is needed for Test strategies and Original settings."),
            L("При управлении службой macOS может запросить пароль администратора. Не вводи пароли в чат.", "macOS may request administrator credentials for service changes. Never type passwords in chat.")]
        case .start: return [service == .tg
            ? L("В TG WS Proxy выбери «Запустить прокси» или «Перезапустить прокси». Открой Telegram и проверь связь ещё раз.", "In TG WS Proxy choose Start proxy or Restart proxy. Open Telegram and check again.")
            : L("В ZapretMac выбери «Запустить» или «Перезапустить». «Остановить» отключает и автозапуск службы.", "In ZapretMac choose Start or Restart. Stop also disables automatic startup of the service.")]
        default: return nil
        }
    }
}

func testAssistant() throws {
    guard let url = Bundle.main.url(forResource:"Assistant",withExtension:"plist") else { throw CocoaError(.fileNoSuchFile) }
    let net = try IntentNet.load(url)
    for article in Article.allCases {
        precondition(!article.steps.isEmpty && Article.match(article.title,previous:nil) == article)
    }
    precondition(Article.match("что значит слушает порт",previous:nil) == .listening)
    precondition(Article.match("а после смены ключа?",previous:.tg) == .credentials)
    precondition(Article.match("как выбрать стратегию запрета",previous:nil) == .strategy)
    precondition(Article.match("что такое ipset",previous:nil) == .ipset)
    precondition(Article.match("проблема с интернетом без VPN",previous:nil) == nil)
    let samples:[(String,Service,Intent)] = [
        ("Телега висит",.tg,.status),("почему не грузит фото в телеграме",.tg,.media),
        ("где сменить порт тг вс?",.tg,.port),("What's wrong with my Telegram connection?",.tg,.status),
        ("Запрет сам отрубился",.zap,.pause),("почему Запрет на паузе?",.zap,.pause),
        ("почему не могу зайти в дискорд",.zap,.status),("В Discord не работает голос",.zap,.voice),
        ("How do I test strategies in ZapretMac?",.zap,.strategy),("как настроить IPSet в запрете",.zap,.ipset),
        ("почему ютуб не грузит ролики?",.zap,.video),("Show me the Telegram proxy logs",.tg,.logs),
        ("как поменять ключ TG WS?",.tg,.link),("Why is ZapretMac paused?",.zap,.pause),
        ("Проверь Telegram",.tg,.status),("Check Telegram",.tg,.status)]
    for (input,service,intent) in samples {
        let q = SupportQuery.resolve(input,previous:nil,net:net)
        if q?.service != service || q?.intent != intent { throw Failure("Assistant test failed for \(input), got \(String(describing:q))") }
    }
    var dialogue = SupportDialogue()
    let script = "напиши мне скрипт вывода hello world на питоне"
    guard case .reply(let first) = dialogue.route(script,net:net),
          first.choices == SupportDialogue.services, first.target == nil, dialogue.previous == nil,
          case .check(let port) = dialogue.route("как поменять порт в тг вс",net:net), port.intent == .port,
          case .reply(let back) = dialogue.route(script,net:net), back.choices == [SupportDialogue.resume],
          back.steps.first?.contains("TG WS Proxy") == true,
          case .reply(let again) = dialogue.route("write a script for Telegram",net:net),
          again.title != back.title,
          case .check(let resumed) = dialogue.route(SupportDialogue.resume,net:net),
          resumed.service == .tg, resumed.intent == .port,
          case .reply = dialogue.route("включи музыку",net:net),
          case .check(let retry) = dialogue.route("не помогло",net:net), retry.retry, retry.intent == .port,
          case .reply = dialogue.route("tell a joke",net:net),
          case .check(let changed) = dialogue.route("почему Запрет на паузе?",net:net),
          changed.service == .zap, changed.intent == .pause,
          case .reply = dialogue.route("write me a python script",net:net),
          case .check(let zap) = dialogue.route("да",net:net), zap.intent == .pause,
          case .check = dialogue.route("скрипт запуска запрета не работает",net:net)
    else { throw Failure("Assistant conversation test failed") }
    for label in SupportDialogue.services {
        guard case .check = dialogue.route(label,net:net) else { throw Failure("Assistant shortcut failed") }
    }
    let last = SupportQuery(service:.tg,intent:.port)
    for input in ["Прогноз погоды на завтра","Расскажи анекдот","Write a poem","Happ","Telegram ZapretMac","напиши бота в telegram"] {
        precondition(SupportQuery.resolve(input,previous:nil,net:net) == nil)
    }
    for input in ["сколько будет 2+2","прогноз погоды на завтра","hello","напиши бота в telegram"] {
        precondition(SupportQuery.resolve(input,previous:last,net:net) == nil)
    }
    precondition(SupportQuery.resolve("не помогло",previous:last,net:net)?.retry == true)
    precondition(SupportQuery.resolve("а где логи?",previous:last,net:net)?.intent == .logs)
    let paused = Reading(.paused,"VPN","VPN")
    let pause = SupportAnswer.compose(SupportQuery(service:.zap,intent:.start),paused,checkZap(paused))
    precondition(pause.title.contains("VPN") && pause.steps.first!.contains(L("не нужен","No restart")))
    let sample = Reading(.error,"","port")
    let result = SupportAnswer.compose(last,sample,Report(sample,.failed,"1443",[],["change"]))
    precondition(result.title.contains("1443") && result.steps.first == "change")
    var missing = sample
    missing.observation = .notInstalled
    precondition(SupportAnswer.compose(last,missing,nil).settings)
}
