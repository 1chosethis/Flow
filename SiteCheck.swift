import SwiftUI

// Only the host reaches the diagnostic. Never send a pasted path, query, credentials or a custom port.
struct SiteCheck {
    let host:String
    let system:ShieldProbe
    let secure:ShieldProbe
    let provider:SecureResolver

    static func domain(_ input:String) -> String? {
        let value = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 4096, !value.contains("\\"),
              let url = URL(string:value.contains("://") ? value : "https://"+value),
              ["https","http"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil, url.port == nil,
              var host = url.host?.lowercased() else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        let labels = host.components(separatedBy:".")
        guard labels.count >= 2, host.count <= 253,
              let suffix = labels.last, suffix.range(of:"^[a-z][a-z0-9-]+$",options:.regularExpression) != nil,
              !["local","localhost","internal","test","home","lan","onion","arpa"].contains(suffix),
              labels.allSatisfy({ $0.range(of:"^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$",options:.regularExpression) != nil })
        else { return nil }
        return host
    }
    static func run(_ host:String,provider:SecureResolver) -> Self {
        let probe = WebProbe(label:host,url:"https://"+host+"/",status:200)
        let normal = ShieldProbe.fetch(probe,head:true)
        let doh = Task.isCancelled ? ShieldProbe(-1,0) : ShieldProbe.fetch(probe,via:provider,head:true)
        return Self(host:host,system:normal,secure:doh,provider:provider)
    }
    enum Diagnosis { case certificate, dns, noAddress, web, timeout, connection, secureTest, success }
    var diagnosis:Diagnosis {
        if [51,60].contains(system.code) || [51,60].contains(secure.code) { return .certificate }
        if system.code == 6 { return secure.httpReply ? .dns : .noAddress }
        if system.code == 28 { return .timeout }
        if !system.httpReply { return .connection }
        if system.status >= 400 { return .web }
        if !secure.httpReply { return .secureTest }
        return .success
    }
    var advice:String {
        switch diagnosis {
        case .certificate: return L("Не удалось проверить сертификат. Проверь дату и время, затем повтори тест через другую сеть. Не обходи предупреждения браузера.","Certificate check failed. Check the clock and try another network. Do not bypass browser warnings.")
        case .dns: return L("Mac не нашёл адрес, но через защищённый DNS сервер ответил. Проверь защиту и настройки DNS в VPN. Это ещё не доказывает подмену.","Your Mac could not find this address, but encrypted DNS worked. Check protection and VPN DNS settings. This does not prove tampering.")
        case .noAddress: return L("Не удалось найти адрес. Проверь написание и запусти общую проверку сети. Если остальные сайты работают, возможно, проблема у владельца сайта.","Address lookup failed. Check spelling and run the network test. If other sites work, this may be a site issue.")
        case .web where system.status >= 500: return L("Сайт ответил с ошибкой. Повтори проверку позже. Если остальные сайты открываются, менять DNS не нужно.","The site returned a server error. Try again later. If other sites work, leave your DNS settings as they are.")
        case .web: return L("Сервер ответил. Возможно, нужна авторизация или сайт отклонил автоматическую проверку. Открой его в браузере.","The server responded. It may require sign-in or reject automated checks. Try your browser.")
        case .timeout: return L("Сервер не ответил за 6 секунд. Сравни с другими сайтами и попробуй другую сеть.","No answer in 6 seconds. Compare other sites and try a different network.")
        case .connection: return L("Не удалось установить защищённое соединение. Попробуй другую сеть, проверь VPN и повтори тест.","The secure connection failed. Try another network, check your VPN and retry.")
        case .secureTest: return L("Обычный запрос прошёл, но тест с выбранным DNS не удался. Попробуй другой DNS для сравнения.","The normal request succeeded but the selected DNS test failed. Compare with another provider.")
        case .success: return L("Сайт ответил по HTTPS. Если приложение не работает, проверь его собственные настройки сети и адрес нужного сервиса.","The site responded over HTTPS. If the app still fails, check its network settings and the service address.")
        }
    }
}
extension ShieldProbe {
    var httpReply:Bool { code == 0 && (100...599).contains(status) }
    var descriptionForSite:String {
        if httpReply { return "HTTP \(status)" }
        switch code {
        case 6:return L("Адрес не найден","Lookup failed")
        case 28:return L("Тайм-аут","Timed out")
        case 35,51,60:return L("Ошибка TLS","TLS error")
        case 52,56:return L("Обрыв","Interrupted")
        default:return L("Нет ответа","No response")
        }
    }
}

private typealias SiteState<Value> = SwiftUI.State<Value>
struct SiteCheckPane:View {
    @ObservedObject var shield:FlowShield
    @SiteState private var address = ""
    @SiteState private var invalid = false
    @SiteState private var running = false
    @SiteState private var report:SiteCheck?
    @SiteState private var work:Task<Void,Never>?
    @MainActor func check() {
        guard !running else { return }
        guard let host = SiteCheck.domain(address) else { invalid = true; report = nil; return }
        address = host
        invalid = false
        report = nil
        running = true
        let provider = shield.provider
        work = Task {
            let probe = Task.detached(priority:.utility) { SiteCheck.run(host,provider:provider) }
            let value = await withTaskCancellationHandler(operation:{ await probe.value },onCancel:{ probe.cancel() })
            guard !Task.isCancelled else { return }
            report = value
            running = false
        }
    }
    func clear() {
        work?.cancel()
        running = false
        report = nil
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                TextField(L("Адрес сайта или ссылка","Site address or URL"),text:$address)
                    .textFieldStyle(.roundedBorder).disabled(running).onSubmit(check)
                    .onChange(of:address) { _ in if !running { report = nil; invalid = false } }
                if running { ProgressView().controlSize(.small) }
                Button(L("Проверить","Check"),action:check).buttonStyle(.borderedProminent).disabled(running || address.isEmpty)
            }
            if invalid {
                Text(L("Укажи публичный домен, например github.com. Без логина и номера порта.","Enter a public domain such as github.com without a login or port.")).foregroundStyle(.orange)
            }
            if let report {
                Card {
                    VStack(alignment:.leading,spacing:8) {
                        Text(report.host).bold().lineLimit(1).truncationMode(.middle)
                        HStack { Text("macOS"); Spacer(); Text(report.system.descriptionForSite) }
                        HStack { Text(report.provider.rawValue+" · DoH"); Spacer(); Text(report.secure.descriptionForSite) }
                        Divider()
                        Text(report.advice).fixedSize(horizontal:false,vertical:true)
                    }.padding(12)
                }
            }
            Text(L("Проверяем только главную страницу по HTTPS. Имя сайта получат системный DNS и \(shield.provider.rawValue). Путь и параметры ссылки не отправляются.",
                   "Only the HTTPS homepage is checked. The system resolver and \(shield.provider.rawValue) receive the hostname. URL paths and parameters are discarded."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.font(.callout).onDisappear { clear(); address = "" }.onChange(of:shield.networkRevision) { _ in clear() }
    }
}
