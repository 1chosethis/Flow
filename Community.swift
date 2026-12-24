import SwiftUI
private typealias CommunityState<Value> = SwiftUI.State<Value>

// No device or installation identifier. Reject redirects, including HTTPS to HTTP.
final class NoRedirect:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}

// Keep user-specified status servers from materializing an unbounded body.
// All callers use an ephemeral, redirect-rejecting session; headers and body
// must complete inside the resource timeout, and the byte cap is enforced
// even when Content-Length is absent or misleading.
enum BoundedStatusHTTP {
    static func read(_ request:URLRequest,limit:Int) async -> Data? {
        guard limit > 0 else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 8
        config.timeoutIntervalForRequest = 8
        let session = URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        do {
            let (stream,response) = try await session.bytes(for:request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url == request.url, response.expectedContentLength <= Int64(limit) else { return nil }
            var body = Data()
            for try await byte in stream {
                guard !Task.isCancelled, body.count < limit else { return nil }
                body.append(byte)
            }
            return body
        } catch { return nil }
    }
}

struct CommunityTotals:Decodable {
    let count:Int
    let failures:[Int]
    static func endpoint(_ address:String) -> URL? {
        guard var parts = URLComponents(string:address), let host = parts.host, !host.isEmpty,
              parts.scheme == "https" || (parts.scheme == "http" && host == "127.0.0.1"),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              ["","/"].contains(parts.path) else { return nil }
        parts.path = "/v1/summary"
        return parts.url
    }
    static func read(_ data:Data) -> Self? {
        guard let info = try? JSONDecoder().decode(Self.self,from:data), info.failures.count == 4,
              (info.count == 0 || (3...10000).contains(info.count)), info.failures.allSatisfy({ (0...info.count).contains($0) }) else { return nil }
        return info
    }
    static func request(_ url:URL,signals:String?) async -> Self? {
        var request = URLRequest(url:url)
        if let signals {
            guard signals.count == 4 && signals.allSatisfy({"01".contains($0)}) else { return nil }
            request.httpMethod = "POST"
            request.httpBody = Data(signals.utf8)
            request.setValue("text/plain",forHTTPHeaderField:"Content-Type")
        }
        guard let data = await BoundedStatusHTTP.read(request,limit:8*1024) else { return nil }
        return read(data)
    }
}

struct CommunityPanel:View {
    @ObservedObject var shield:FlowShield
    @CommunityState private var server = ""
    @CommunityState private var message = ""
    @CommunityState private var task:Task<Void,Never>?
    @CommunityState private var confirm = false
    var body:some View {
        Card {
            VStack(alignment:.leading,spacing:8) {
                Text(L("Свой сервер сводок","Private status server")).font(.headline)
                Text(L("Нужен сервер Flow. Чтение не отправляет результаты. При отправке сервер видит IP и четыре признака сбоя за последние 15 минут. Используй только доверенный сервер.","Requires a Flow server. Reading shares no results. When submitting, the server sees your IP and four failure flags from the last 15 minutes. Use a trusted server.")).foregroundStyle(.secondary)
                TextField("https://…",text:$server).disabled(task != nil).onChange(of:server) { _ in message = "" }
                HStack {
                    Button(L("Получить","Read")) { load(send:false) }
                    Button(L("Поделиться…","Share…")) { confirm = true }.disabled(shield.result == nil)
                    if task != nil { ProgressView().controlSize(.small) }
                }.disabled(CommunityTotals.endpoint(server) == nil || task != nil)
                if !message.isEmpty { Text(message) }
            }.padding(12)
        }.alert(L("Отправить результаты?","Share results?"),isPresented:$confirm) {
            Button(L("Отправить","Send")) { load(send:true) }
            Button(L("Отмена","Cancel"),role:.cancel) {}
        } message:{ Text(server+"\nApple · YouTube · Discord · GitHub") }
        .onDisappear { task?.cancel() }
    }
    func load(send:Bool) {
        guard let url = CommunityTotals.endpoint(server), !CommandLine.arguments.contains("--preview") else { return }
        var flags:String?
        if send {
            guard let report = shield.result, let sample = NetworkSample(report),
                  NetworkSample(code:sample.code) != nil else {
                message = L("Сначала повтори проверку сети.","Run a fresh check first.")
                return
            }
            flags = sample.signals.map { $0 == "O" ? "0":"1" }.joined()
        }
        message = ""
        task = Task { @MainActor in
            defer { task = nil }
            guard let info = await CommunityTotals.request(url,signals:flags) else {
                message = L("Ответ не получен. Проверь адрес сервера.","No response. Check the server address.")
                return
            }
            message = (send ? L("Результаты приняты. ","Report accepted. ") : "") + (info.count == 0 ?
                L("Пока меньше трёх отчётов.","Fewer than three reports so far.") :
                L("Сбои за 15 минут","Failures over 15 min")+"\n"+zip(WebProbe.shieldTargets,info.failures).map {
                    $0.label+" · \($1)/\(info.count)"
                }.joined(separator:"\n"))
        }
    }
}
