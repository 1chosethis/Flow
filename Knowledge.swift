import Foundation

// Offline reference. The app never treats these articles as a measurement.
// https://github.com/Flowseal/tg-ws-proxy
// https://github.com/Flowseal/zapret-mac-discord-youtube
enum Article:String, CaseIterable {
    case connect, listening, credentials, conflict, fallback, media, logs
    case pause, strategy, ipset, lists, voice, video, startup

    var service:Service {
        switch self {
        case .connect,.listening,.credentials,.conflict,.fallback,.media,.logs: return .tg
        default: return .zap
        }
    }
    var intent:Intent {
        switch self {
        case .connect,.credentials: return .link
        case .listening: return .status
        case .conflict: return .port
        case .fallback: return .pool
        case .media: return .media
        case .logs: return .logs
        case .pause: return .pause
        case .strategy: return .strategy
        case .ipset: return .ipset
        case .lists: return .lists
        case .voice: return .voice
        case .video: return .video
        case .startup: return .start
        }
    }
    var title:String {
        switch self {
        case .connect: return L("Как подключить Telegram?", "How do I connect Telegram?")
        case .listening: return L("Что значит «Слушает порт»?", "What does listening mean?")
        case .credentials: return L("Что делать после смены ключа?", "What if my proxy key changed?")
        case .conflict: return L("Что делать, если порт занят?", "What if the port is busy?")
        case .fallback: return L("Что значит fallback в логах?", "What does fallback mean?")
        case .media: return L("Как проверить загрузку фото?", "How do I test photo downloads?")
        case .logs: return L("Где журнал TG WS Proxy?", "Where are TG WS Proxy logs?")
        case .pause: return L("Как связаны VPN и пауза ZapretMac?", "How does VPN affect ZapretMac?")
        case .strategy: return L("Как выбрать стратегию?", "How do I choose a strategy?")
        case .ipset: return L("Что такое IPSet?", "What is IPSet?")
        case .lists: return L("Как применить изменения списков?", "How do I apply list changes?")
        case .voice: return L("Как проверить голос в Discord?", "How do I check Discord voice?")
        case .video: return L("Как проверить видео на YouTube?", "How do I test YouTube playback?")
        case .startup: return L("Почему пропал автозапуск ZapretMac?", "Why did ZapretMac stop starting automatically?")
        }
    }
    var steps:[String] {
        switch self {
        case .connect:
            return [L("Открой Telegram и запусти TG WS Proxy. В Flow выбери TG WS Proxy → «Открыть в Telegram» и подтверди подключение.","Open Telegram and start TG WS Proxy. In Flow choose TG WS Proxy → Open in Telegram and confirm."),
                    L("Открой чат в Telegram, вернись в Flow и нажми «Проверить». Если Telegram не открылся, попробуй ту же команду в меню самого прокси.","Open a chat, return to Flow and click Check. If Telegram didn’t open, try the same command in the proxy’s own menu.")]
        case .listening:
            return [L("Прокси готов принимать подключения на Mac. Telegram может всё ещё работать напрямую.","The proxy is ready on this Mac. Telegram may still be connecting directly."),
                    L("Открой чат в Telegram и нажми «Проверить» здесь. Если Telegram не использует прокси, нажми «Открыть в Telegram» и подтверди подключение.","Open a Telegram chat and click Check here. If Telegram isn’t using the proxy, click Open in Telegram and confirm.")]
        case .credentials:
            return [L("После смены адреса, порта или ключа старая ссылка может перестать работать. Сохрани изменения и перезапусти прокси, если он ещё работает со старыми настройками.","After an address, port or key change, the old link may stop working. Save and restart the proxy if it still uses the old settings."),
                    L("Нажми «Открыть в Telegram» и подтверди новое подключение. Ссылка содержит секретный ключ. Не присылай её в чат.","Click Open in Telegram and confirm the new connection. The link contains a private key. Keep it out of chat.")]
        case .conflict:
            return [L("Убедись, что запущена только одна копия TG WS Proxy. Если ошибка осталась, открой TG WS Proxy → Настройки → MTProto.","Check for a second copy of TG WS Proxy. If the problem persists, open TG WS Proxy → Settings → MTProto."),
                    L("Выбери другой свободный порт, сохрани и перезапусти прокси. Обнови подключение через «Открыть в Telegram».","Choose another available port, save and restart the proxy. Use Open in Telegram to refresh the connection.")]
        case .fallback:
            return [L("Прокси попробовал запасной способ подключения. Одна такая запись не означает, что связь пропала.","The proxy tried a backup connection. A single entry does not prove an outage."),
                    L("Открой новое фото в чате. Если оно загрузилось, менять настройки не нужно. Если зависло, нажми «Проверить» в Flow.","Open a new photo in a chat. If it loads, leave settings alone. Otherwise click Check in Flow.")]
        case .pause:
            return [L("При активном VPN ZapretMac может автоматически приостановиться. Если сайты открываются, оставь всё как есть.","ZapretMac can pause automatically while a VPN is active. If sites work, leave things as they are."),
                    L("Когда выключишь VPN, обнови статус в Flow. Если пауза осталась, открой ZapretMac, нажми «Запустить» и повтори проверку.","Once you turn off the VPN, refresh Flow. If still paused, open ZapretMac, click Start and check again.")]
        case .startup:
            return [L("Команда «Остановить» в Flow отключает и автозапуск службы ZapretMac. У автозапуска самого Flow отдельная настройка.","Stop in Flow also disables automatic startup of the ZapretMac service. Flow’s own login option is separate."),
                    L("Проверь, нет ли паузы из-за VPN. Если служба остановлена и нужна, выбери ZapretMac → «Запустить» и проверь статус.","Check for a VPN pause. If the service is stopped and you need it, choose ZapretMac → Start and check its status.")]
        case .lists:
            return [L("Открой ZapretMac → «Открыть списки». Сохрани копию файла перед правкой и проверь, нет ли нужного сайта в исключениях.","Choose ZapretMac → Open lists. Back up the file and check whether the site is excluded."),
                    L("Сохрани файл и перезапусти ZapretMac, когда VPN выключен. Проверь сайт в браузере. Если стало хуже, верни копию файла и перезапусти службу.","Save the file and restart ZapretMac when the VPN is off. Test the site. If needed, restore the backup and restart the service.")]
        default: return SupportAnswer.guide(intent,service:service) ?? []
        }
    }
    static func match(_ input:String,previous:Service?) -> Article? {
        if let exact = allCases.first(where:{$0.title.lowercased() == input.lowercased()}) { return exact }
        let q = Question(input)
        guard !(q.tg && q.zap) else { return nil }
        let t = input.lowercased().replacingOccurrences(of:"ё",with:"е")
        func has(_ parts:[String]) -> Bool { parts.contains { t.contains($0) } }
        let scope:Service? = q.tg ? .tg : q.zap ? .zap : previous
        if scope != .zap {
            if has(["слушает порт","слушает на порт","proxy listening","listening on"]) { return .listening }
            if has(["fallback","фолбэк","фолбек","запасной способ"]) { return .fallback }
            if has(["порт занят","занят порт","address already in use","port is busy","port in use"]) { return .conflict }
            if scope == .tg || has(["mtproto"]) {
                if has(["смен","измен","поменя","новый","changed","updated"]) && has(["ключ","порт","адрес","key","port","address"]) && !has(["как поменять","как сменить","как изменить"]) { return .credentials }
                if has(["как подключить","первый запуск","how to connect","как настроить"]) && !has(["порт","port","ключ","ресурс"]) { return .connect }
            }
        }
        if scope != .tg {
            if has(["ipset","ипсет","айписет"]) { return .ipset }
            if scope == .zap {
                if has(["автозапуск","при входе","automatically","startup"]) { return .startup }
                if has(["списк","исключени","lists","exclude"]) { return .lists }
                if has(["стратег","strateg"]) && has(["выбр","лучш","подобр","best","choose"]) { return .strategy }
            }
        }
        return nil
    }
}
