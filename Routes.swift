import SwiftUI
import Network
import WebKit

// Only two explicit transports. Never accept a URL carrying credentials or a subscription path.
struct SiteRoute:Equatable {
    enum Kind { case https, socks }
    let kind:Kind
    let host:String
    let port:UInt16
    var address:String { (kind == .https ? "https://" : "socks5://")+host+":"+String(port) }

    init?(_ input:String) {
        let s = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard s.utf8.count <= 300, let scheme = s.range(of:"://") else { return nil }
        let raw = String(s[scheme.upperBound...])
        let parts = raw.split(separator:":",omittingEmptySubsequences:false)
        guard parts.count <= 2, let first = parts.first, !first.isEmpty else { return nil }
        host = first.lowercased()
        let proto = String(s[..<scheme.lowerBound]).lowercased()
        if proto == "socks5" && host == "127.0.0.1" && parts.count == 2 { kind = .socks }
        else if proto == "https" && (SiteCheck.domain(host) == host || host == "127.0.0.1") { kind = .https }
        else { return nil }
        let number = parts.count == 2 ? String(parts[1]) : "443"
        guard let value = UInt16(number), value > 0, String(value) == number else { return nil }
        port = value
    }

    @available(macOS 14,*)
    func configuration() -> ProxyConfiguration {
        let endpoint = NWEndpoint.hostPort(host:NWEndpoint.Host(host),port:NWEndpoint.Port(rawValue:port)!)
        var config = kind == .socks ? ProxyConfiguration(socksv5Proxy:endpoint) :
            ProxyConfiguration(httpCONNECTProxy:endpoint,tlsOptions:NWProtocolTLS.Options())
        config.allowFailover = false
        return config
    }

    func checkArguments(_ domain:String) -> [String]? {
        guard SiteCheck.domain(domain) == domain else { return nil }
        let proxy = kind == .socks ? "socks5h://127.0.0.1:\(port)" : address
        return ["-q","--silent","--proxy",proxy,"--noproxy","","--head","--max-time","10","--output","/dev/null",
                "--write-out","%{http_connect}|%{http_code}","https://"+domain+"/"]
    }
    func check(_ domain:String) -> String {
        guard let args = checkArguments(domain) else { return L("Проверь домен","Check the domain") }
        let (code,output) = runShieldCurl(args)
        let values = output.split(separator:"|").compactMap { Int($0) }
        if values.first == 407 { return L("Прокси требует авторизацию. Используй локальный клиент.","Proxy login required. Use a local client.") }
        if code == 0, values.count == 2, values[1] > 0 {
            return "HTTP \(values[1]) · "+(values[1] < 400 ? L("сайт ответил","site responded") : L("сервер вернул ошибку","server returned an error"))
        }
        if [35,51,60,77,90,91].contains(code) { return L("Ошибка TLS. Проверь сертификаты и часы Mac.","TLS failure. Check certificates and your clock.") }
        if code == 28 { return L("Нет ответа за 10 секунд","No reply within 10 seconds") }
        return L("Проверь адрес и порт прокси","Check proxy address and port")+" · curl \(code)"
    }
    static func retryable(_ error:NSError) -> Bool {
        guard error.domain == NSURLErrorDomain else { return false }
        return [NSURLErrorTimedOut,NSURLErrorCannotFindHost,NSURLErrorCannotConnectToHost,
                NSURLErrorNetworkConnectionLost,NSURLErrorDNSLookupFailed,NSURLErrorNotConnectedToInternet].contains(error.code)
    }
    static func expectedCancellation(_ error:NSError) -> Bool {
        (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled) ||
        (error.domain == "WebKitErrorDomain" && error.code == 102)
    }
    static func permitted(_ url:URL?) -> Bool {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
              let host = url.host, SiteCheck.domain(host) == host.lowercased() else { return false }
        return true
    }
}

private typealias RouteState<Value> = SwiftUI.State<Value>

struct RouteButton:View {
    @ObservedObject var shield:FlowShield
    let host:String
    var body:some View {
        if #available(macOS 14,*) {
            Button {
                shield.routeHost = host
                shield.focusedSite = nil
                shield.routeOrigin = shield.section
                shield.section = 6
            } label:{
                Label(L("Открыть через прокси","Open via proxy"),systemImage:"arrow.triangle.branch")
            }.buttonStyle(.bordered)
        } else {
            Text(L("Окно с прокси требует macOS 14 или новее.","Proxy window requires macOS 14 or later.")).font(.caption)
        }
    }
}

@available(macOS 14,*)
struct RoutePane:View {
    @ObservedObject var shield:FlowShield
    @RouteState private var first = UserDefaults.standard.string(forKey:"routeFirst") ?? ""
    @RouteState private var second = UserDefaults.standard.string(forKey:"routeSecond") ?? ""
    @RouteState private var saved = false
    @RouteState private var status = ""
    @RouteState private var check:Task<Void,Never>?
    private func test() {
        guard let host = SiteCheck.domain(shield.routeHost), let primary, valid, check == nil,
              !CommandLine.arguments.contains("--preview") else { return }
        let routes = [primary,backup].compactMap{$0}
        status = ""
        check = Task { @MainActor in
            let worker = Task.detached(priority:.utility) {
                routes.map { $0.check(host) }
            }
            let results = await withTaskCancellationHandler(operation:{ await worker.value },onCancel:{ worker.cancel() })
            guard !Task.isCancelled else { return }
            status = results.enumerated().map { i,message in
                (i == 0 ? L("Основной","Primary") : L("Резерв","Backup"))+" · "+message
            }.joined(separator:"\n")
            check = nil
        }
    }
    private var primary:SiteRoute? { SiteRoute(first) }
    private var backup:SiteRoute? { SiteRoute(second) }
    private var valid:Bool {
        primary != nil && (second.isEmpty || (backup != nil && backup != primary))
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            Text(L("Только для отдельного окна Flow. Основной прокси получит имя сайта. При сетевом сбое Flow попробует резервный, если он указан.","Only in a separate Flow window. The proxy receives the site name. On a network failure Flow can try the optional backup."))
            Card {
                VStack(alignment:.leading,spacing:7) {
                    field(L("Сайт","Site"),"github.com",$shield.routeHost)
                    field(L("Основной","Primary"),"https://proxy.example.org:443",$first)
                    field(L("Резерв","Backup"),"socks5://127.0.0.1:1080",$second)
                }.padding(12)
            }
            .disabled(check != nil)
            if !first.isEmpty && !valid {
                Text(L("Укажи разные адреса без логина, пароля и пути. SOCKS5 принимается только на 127.0.0.1 с портом.","Use distinct addresses without login, password or path. SOCKS5 requires 127.0.0.1 and a port.")).foregroundStyle(.orange)
            }
            HStack {
                Button(L("Открыть сайт","Open site")) {
                    guard let host = SiteCheck.domain(shield.routeHost), valid, let primary else { return }
                    shield.routeHost = host
                    RouteWindow.open(host:host,primary:primary,backup:backup)
                }.buttonStyle(.borderedProminent).disabled(!valid || SiteCheck.domain(shield.routeHost) == nil)
                Button(L("Проверить","Check"),action:test)
                    .disabled(!valid || SiteCheck.domain(shield.routeHost) == nil)
                Button(saved ? L("Сохранено","Saved") : L("Запомнить","Remember")) {
                    UserDefaults.standard.set(primary?.address,forKey:"routeFirst")
                    UserDefaults.standard.set(backup?.address,forKey:"routeSecond")
                    saved = true
                }.disabled(!valid || saved)
                Spacer()
                Button(L("Очистить","Clear")) {
                    first = ""; second = ""; shield.routeHost = ""
                    UserDefaults.standard.removeObject(forKey:"routeFirst")
                    UserDefaults.standard.removeObject(forKey:"routeSecond")
                }
            }
            .controlSize(.small).disabled(check != nil)
            if check != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(L("Проверяю прокси…","Checking proxies…"))
                    Button(L("Стоп","Stop")) { check?.cancel(); check = nil }
                }
            }
            if !status.isEmpty { Text(status).font(.callout.weight(.medium)) }
            Text(L("«Проверить» опросит оба прокси. Откроется главная страница по HTTPS. Если оба прокси недоступны, прямого повтора не будет. Используй свой HTTPS-прокси или локальный SOCKS5 с доверенным выходом. Адреса сохраняются только по кнопке «Запомнить».","Check tests both proxies. Only the HTTPS homepage opens. No direct retry when proxies fail. Use your own HTTPS proxy or local SOCKS5 with a trusted upstream. Remember saves only proxy addresses.")).foregroundStyle(.secondary)
            Text(L("Используй только внешние имена: Flow проверяет их форму, а не публичность конечного IP. Прокси сам разрешает имя. Оператор видит соединение и объём данных.","Use external hostnames only: Flow validates their syntax, not the public reachability of the final IP. The proxy resolves the hostname. Your ISP sees connection and volume.")).foregroundStyle(.secondary)
        }.font(.callout).fixedSize(horizontal:false,vertical:true)
        .onChange(of:first) { _ in saved = false; status = "" }.onChange(of:second) { _ in saved = false; status = "" }
        .onChange(of:shield.routeHost) { _ in status = "" }
        .onChange(of:shield.networkRevision) { _ in check?.cancel(); check = nil; status = "" }
        .onDisappear { check?.cancel(); shield.routeHost = "" }
    }
    func field(_ title:String,_ hint:String,_ value:Binding<String>) -> some View {
        HStack {
            Text(title).fontWeight(.medium).frame(width:76,alignment:.leading)
            TextField(hint,text:value).textFieldStyle(.roundedBorder).accessibilityLabel(title)
        }
    }
}

// A fresh WebKit store and web view per route. Only the initial, uncommitted GET may be retried.
@available(macOS 14,*)
@MainActor final class RouteWindow:NSObject,NSWindowDelegate,WKNavigationDelegate {
    private static var current:RouteWindow?
    private static var relayWindow:RouteWindow?
    private var relayLabel:String?
    private var didFail:(()->Void)?
    static func closeRelay() { relayWindow?.window.close() }
    static func openRelay(host:String,route:SiteRoute?,label:String,failed:@escaping ()->Void) {
        guard let url = URL(string:"https://"+host+"/"),SiteRoute.permitted(url) else { return }
        closeRelay()
        let controller = RouteWindow(url,nil)
        controller.relayLabel = "Relay · beta · "+label
        controller.didFail = failed
        relayWindow = controller
        controller.window.center()
        controller.window.makeKeyAndOrderFront(nil)
        controller.load(route)
    }
    private let window = NSWindow(contentRect:NSRect(x:0,y:0,width:980,height:660),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
    private var browser:WKWebView?
    private let homepage:URL
    private var backup:SiteRoute?
    private var initial = true
    private var alternate = false
    private let message = NSTextField(wrappingLabelWithString:"")
    private var timer:Task<Void,Never>?
    private var activeNavigation:WKNavigation?
    private var label:String { relayLabel ?? (alternate ? L("Резерв","Backup") : L("Основной","Primary")) }
    static func open(host:String,primary:SiteRoute,backup:SiteRoute?) {
        guard let url = URL(string:"https://"+host+"/"), SiteRoute.permitted(url) else { return }
        current?.window.close()
        let controller = RouteWindow(url,backup)
        current = controller
        controller.window.center()
        (NSApp.delegate as? Delegate)?.hide()
        NSApp.activate(ignoringOtherApps:true)
        controller.window.makeKeyAndOrderFront(nil)
        controller.load(primary)
    }
    private init(_ url:URL,_ reserve:SiteRoute?) {
        homepage = url; backup = reserve
        super.init()
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width:440,height:300)
        message.alignment = .center
        message.font = .systemFont(ofSize:15,weight:.medium)
        message.translatesAutoresizingMaskIntoConstraints = false
        if let content = window.contentView {
            content.addSubview(message)
            NSLayoutConstraint.activate([message.centerXAnchor.constraint(equalTo:content.centerXAnchor),
                message.centerYAnchor.constraint(equalTo:content.centerYAnchor),
                message.widthAnchor.constraint(lessThanOrEqualTo:content.widthAnchor,multiplier:0.85)])
        }
    }
    private func discard() {
        activeNavigation = nil
        timer?.cancel(); timer = nil
        browser?.navigationDelegate = nil
        browser?.stopLoading()
        browser?.removeFromSuperview()
        browser = nil
    }
    func windowWillClose(_ notification:Notification) {
        discard()
        if Self.relayWindow === self { Self.relayWindow = nil }
        if Self.current === self { Self.current = nil }
    }
    private func load(_ route:SiteRoute?) {
        discard()
        window.title = "Flow · "+label+" · "+(homepage.host ?? "")
        window.titleVisibility = .visible
        message.stringValue = L("Открываю страницу…","Opening page…")
        let config = WKWebViewConfiguration()
        let store = WKWebsiteDataStore.nonPersistent()
        if let route { store.proxyConfigurations = [route.configuration()] }
        config.websiteDataStore = store
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame:window.contentView!.bounds,configuration:config)
        browser = view
        view.navigationDelegate = self
        view.autoresizingMask = [.width,.height]
        view.isHidden = true
        window.contentView?.addSubview(view)
        timer = Task { @MainActor [weak self,weak view] in
            do { try await Task.sleep(nanoseconds:15_000_000_000) } catch { return }
            guard let self, let view, self.browser === view, self.initial else { return }
            self.failure(view,URLError(.timedOut))
        }
        activeNavigation = view.load(URLRequest(url:homepage,timeoutInterval:14))
    }
    private func failure(_ view:WKWebView,_ error:Error) {
        guard browser === view else { return }
        let ns = error as NSError
        // A superseded or intentionally denied navigation is not a route
        // failure. It must not discard an already usable WebView.
        guard !SiteRoute.expectedCancellation(ns) else { return }
        if initial && SiteRoute.retryable(ns), let next = backup {
            backup = nil
            alternate = true
            load(next)
            return
        }
        let text:String
        if ns.domain == NSURLErrorDomain && (-1206 ... -1200).contains(ns.code) {
            text = L("Не удалось проверить защищённое соединение. Проверь часы Mac и сертификаты прокси и сайта. Не обходи предупреждение.","Secure connection failed. Check your clock and the proxy and site certificates. Do not bypass warnings.")
        } else {
            text = L("Проверь адрес и порт прокси. Для SOCKS5 запусти локальный клиент. Открой Flow Shield и попробуй снова.","Check the proxy address and port. Start the local client for SOCKS5. Reopen Flow Shield to retry.")
        }
        message.stringValue = label+" · "+ns.domain+" \(ns.code)\n\n"+text
        if initial { discard(); didFail?(); didFail = nil }
        else {
            // Keep committed content intact on subsequent failures; no
            // fallback or reload of a potentially state-changing request.
            window.title = "Flow · "+label+" · "+(view.url?.host ?? "")+" · "+L("Ошибка загрузки","Load failed")
            view.toolTip = text
        }
    }
    private func failure(_ view:WKWebView,navigation:WKNavigation?,error:Error) {
        guard browser === view else { return }
        let ns = error as NSError
        // Fail closed on an initial trust error, even if WebKit supplies no
        // navigation identity. Other stale callbacks must not affect the new page.
        let trust = ns.domain == NSURLErrorDomain && (-1206 ... -1200).contains(ns.code)
        guard navigation === activeNavigation || (initial && trust) else { return }
        failure(view,error)
    }
    private func blockedInitial(_ view:WKWebView) {
        guard browser === view, initial else { return }
        // A rejected redirect/download is intentional policy, not a timeout
        // eligible for backup. Keep the explicit explanation visible.
        backup = nil
        discard()
        didFail?(); didFail = nil
        message.stringValue = L("Переход отменён: требуется поддерживаемая страница по HTTPS без пользовательского порта и учётных данных.","Navigation blocked: use a supported HTTPS page without a custom port or URL credentials.")
    }
    func webView(_ webView:WKWebView,didStartProvisionalNavigation navigation:WKNavigation!) {
        guard browser === webView else { return }
        activeNavigation = navigation
    }
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) {
        failure(webView,navigation:navigation,error:error)
    }
    func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error) {
        failure(webView,navigation:navigation,error:error)
    }
    func webView(_ webView:WKWebView,didCommit navigation:WKNavigation!) {
        guard browser === webView, navigation === activeNavigation else { return }
        initial = false; backup = nil; didFail = nil
        timer?.cancel()
        window.title = "Flow · "+label+" · "+(webView.url?.host ?? "")
        webView.toolTip = nil
        webView.isHidden = false
    }
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping (WKNavigationActionPolicy)->Void) {
        guard browser === webView else { decisionHandler(.cancel); return }
        let allowed = SiteRoute.permitted(action.request.url) && action.targetFrame != nil && !action.shouldPerformDownload
        let blocked = !allowed && action.targetFrame?.isMainFrame == true && initial
        if blocked { backup = nil; timer?.cancel() }
        decisionHandler(allowed ? .allow : .cancel)
        if blocked {
            // Leave the callback before removing the web view.
            DispatchQueue.main.async { [weak self,weak webView] in
                if let webView { self?.blockedInitial(webView) }
            }
        }
    }
    func webView(_ webView:WKWebView,decidePolicyFor response:WKNavigationResponse,decisionHandler:@escaping (WKNavigationResponsePolicy)->Void) {
        guard browser === webView else { decisionHandler(.cancel); return }
        if relayLabel != nil, initial, response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 400 {
            decisionHandler(.cancel)
            didFail?(); didFail = nil
            timer?.cancel()
            message.stringValue = "HTTP \(http.statusCode) · " + L("Сайт вернул ошибку. Проверь доступ в Flow Relay.","Site error. Check access in Flow Relay.")
            return
        }
        let blocked = !response.canShowMIMEType && response.isForMainFrame && initial
        if blocked { backup = nil; timer?.cancel() }
        decisionHandler(response.canShowMIMEType ? .allow : .cancel)
        if blocked {
            DispatchQueue.main.async { [weak self,weak webView] in
                if let webView { self?.blockedInitial(webView) }
            }
        }
    }

}

func testSiteRoute() {
    let socks = SiteRoute("socks5://127.0.0.1:1080")!
    let proxy = SiteRoute("https://proxy.example.org")!
    precondition(socks.checkArguments("example.org")!.contains("socks5h://127.0.0.1:1080"))
    precondition(proxy.checkArguments("example.org/path") == nil)
    precondition(socks.kind == .socks && socks.port == 1080 && proxy.port == 443)
    for bad in ["http://proxy.example.org","https://a:b@example.org","https://example.org/token","https://example.org?a",
                "socks5://example.org:1080","socks5://127.0.0.1","socks5://127.0.0.1:0","https://example.org:99999"] {
        precondition(SiteRoute(bad) == nil)
    }
    precondition(SiteRoute.retryable(URLError(.cannotConnectToHost) as NSError))
    precondition(!SiteRoute.retryable(URLError(.serverCertificateUntrusted) as NSError))
    precondition(!SiteRoute.retryable(URLError(.cancelled) as NSError))
    precondition(SiteRoute.expectedCancellation(URLError(.cancelled) as NSError))
    precondition(!SiteRoute.expectedCancellation(URLError(.serverCertificateUntrusted) as NSError))
    precondition(!SiteRoute.permitted(URL(string:"file:///tmp")))
    precondition(!SiteRoute.permitted(URL(string:"http://example.org")))
    if #available(macOS 14,*) {
        precondition(!socks.configuration().allowFailover && !proxy.configuration().allowFailover)
    }
}
