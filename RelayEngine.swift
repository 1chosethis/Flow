import Foundation
import Network

// A choice describes a local slot, never a remote credential or executable.
enum RelaySlot:String, Codable, CaseIterable {
    case system, first, second
    var title:String {
        switch self {
        case .system: return L("Как в macOS","System")
        case .first: return L("Основной","Primary")
        case .second: return L("Резерв","Backup")
        }
    }
    var other:Self? { self == .system ? nil : self == .first ? .second : .first }
}
enum RelayMode:String, Codable, CaseIterable {
    case manual, suggest, auto
    var title:String {
        switch self {
        case .manual: return L("Вручную","Manual")
        case .suggest: return L("Совет","Suggest")
        case .auto: return L("Авто","Auto")
        }
    }
}
struct RelayRule:Codable, Equatable {
    var host:String
    var mode:RelayMode = .suggest
    var slot:RelaySlot = .system
}
struct RelayLibrary:Codable, Equatable {
    var schema = 1
    var rules = ["www.youtube.com","discord.com","github.com"].map { RelayRule(host:$0) }
    static func parse(_ data:Data) -> Self? {
        guard data.count <= 32768, let lib = try? JSONDecoder().decode(Self.self,from:data),
              lib.schema == 1, (1...32).contains(lib.rules.count),
              Set(lib.rules.map(\.host)).count == lib.rules.count,
              lib.rules.allSatisfy({ SiteCheck.domain($0.host) == $0.host && $0.host.utf8.count <= 253 }) else { return nil }
        return lib
    }
    // A portable profile carries neither consent nor the receiving Mac's route bindings.
    func portable() -> Self {
        Self(rules:rules.map { RelayRule(host:$0.host,mode:.manual,slot:$0.slot) })
    }
}
enum RelayOutcome:Equatable {
    case page, network, trust, http(Int), unexpected, unavailable
    var message:String {
        switch self {
        case .page: return L("Получено начало страницы","Page data received")
        case .network: return L("Нет соединения. Проверь сеть и доступность прокси.","Connection failed. Check the network and proxy.")
        case .trust: return L("Не удалось проверить TLS. Проверь часы и сертификат. Повтора нет.","TLS failed. Check the clock and certificate. No retry.")
        case .http(let code) where (300...399).contains(code): return L("HTTP \(code) · перенаправление не проверялось","HTTP \(code) · redirect not followed")
        case .http(let code) where [401,403,407].contains(code): return L("HTTP \(code) · доступ ограничен. Проверь права или вход.","HTTP \(code) · check permissions or sign-in.")
        case .http(let code): return L("HTTP \(code) · страница не подтверждена","HTTP \(code) · page not verified")
        case .unexpected: return L("Нет ожидаемого HTML. Открой сайт вручную.","Expected HTML missing. Check manually.")
        case .unavailable: return L("Проверка не завершена","Check incomplete")
        }
    }
    static func classify(_ code:Int,_ mime:String?,_ bytes:[UInt8]) -> Self {
        guard code == 200 else { return .http(code) }
        guard mime == "text/html" || mime == "application/xhtml+xml" else { return .unexpected }
        let prefix = String(decoding:bytes.prefix(4096),as:UTF8.self).lowercased()
        return ["<!doctype html","<html","<head","<body"].contains(where:prefix.contains) ? .page : .unexpected
    }
}
struct RelaySample:Identifiable {
    let id = UUID()
    let slot:RelaySlot
    let outcome:RelayOutcome
    let ms:Int
}
enum RelayPolicy {
    static func choice(_ rule:RelayRule,_ samples:[RelaySample],paused:Bool) -> RelaySlot? {
        guard !paused, rule.mode != .manual, let other = rule.slot.other,
              samples.count == 4, samples.map(\.slot) == [rule.slot,other,rule.slot,other],
              samples.map(\.outcome) == [.network,.page,.network,.page] else { return nil }
        return other
    }
    static func vpnOrUnknown(_ list:(Int32,String),_ route:(Int32,String)) -> Bool {
        guard list.0 == 0,route.0 == 0,route.1.contains("interface:") else { return true }
        let tun = route.1.split(separator:"\n").contains { $0.contains("interface: utun") || $0.contains("interface: ppp") || $0.contains("interface: ipsec") }
        let changing = list.1.split(separator:"\n").contains { $0.contains("(") && !$0.contains("(Disconnected)") && !$0.contains("network connection services") }
        return tun || changing
    }
    static func cautious() async -> Bool {
        await Task.detached(priority:.utility) {
            vpnOrUnknown(command("/usr/sbin/scutil",["--nc","list"],timeout:2),
                         command("/sbin/route",["-n","get","default"],timeout:2))
        }.value
    }
}

// Stop at the first origin. No cookies, credentials, redirects or user requests are replayed.
final class RelayHTTP:NSObject,URLSessionTaskDelegate,@unchecked Sendable {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) { completionHandler(nil) }
    static func probe(_ host:String,via route:SiteRoute?) async -> RelayOutcome {
        guard !Task.isCancelled, SiteCheck.domain(host) == host,
              let url = URL(string:"https://"+host+"/") else { return .unavailable }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 5
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        if let route {
            guard #available(macOS 14,*) else { return .unavailable }
            config.proxyConfigurations = [route.configuration()]
        }
        let session = URLSession(configuration:config,delegate:RelayHTTP(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        do {
            var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData)
            request.setValue("text/html,application/xhtml+xml",forHTTPHeaderField:"Accept")
            let (stream,response) = try await session.bytes(for:request)
            guard let http = response as? HTTPURLResponse else { return .unexpected }
            guard http.statusCode == 200 else { return .http(http.statusCode) }
            var bytes = [UInt8]()
            for try await byte in stream {
                if Task.isCancelled { return .unavailable }
                bytes.append(byte)
                if bytes.count == 4096 { break }
            }
            return RelayOutcome.classify(http.statusCode,http.mimeType,bytes)
        } catch let e as URLError {
            if (-1206 ... -1200).contains(e.errorCode) { return .trust }
            return [.timedOut,.cannotConnectToHost,.networkConnectionLost,.cannotFindHost,.dnsLookupFailed].contains(e.code) ? .network : .unavailable
        } catch { return .unavailable }
    }
}

func testRelayEngine() throws {
    let lib = RelayLibrary()
    let encoded = try JSONEncoder().encode(lib)
    precondition(RelayLibrary.parse(encoded) == lib)
    var invalid = lib
    invalid.rules.append(lib.rules[0])
    let duplicate = try JSONEncoder().encode(invalid)
    precondition(RelayLibrary.parse(duplicate) == nil)
    precondition(RelayLibrary.parse(Data(count:32769)) == nil)
    for bad in ["127.0.0.1","https://example.org/path","test.local","test.internal","x.example:443"] {
        let bytes = try JSONEncoder().encode(RelayLibrary(rules:[RelayRule(host:bad)]))
        precondition(RelayLibrary.parse(bytes) == nil)
    }
    precondition(lib.portable().rules.allSatisfy { $0.mode == .manual })
    let html = Array("<!DOCTYPE html>".utf8)
    precondition(RelayOutcome.classify(200,"text/html",html) == .page)
    precondition(RelayOutcome.classify(200,"text/plain",html) == .unexpected)
    precondition(RelayOutcome.classify(200,"text/html",[]) == .unexpected)
    for code in [301,403,407,429,500] { precondition(RelayOutcome.classify(code,"text/html",html) == .http(code)) }
    var rule = RelayRule(host:"example.org",mode:.auto,slot:.first)
    let failed = RelaySample(slot:.first,outcome:.network,ms:2)
    let ok = RelaySample(slot:.second,outcome:.page,ms:5)
    let samples = [failed,ok,failed,ok]
    precondition(RelayPolicy.choice(rule,samples,paused:false) == .second)
    precondition(RelayPolicy.choice(rule,samples,paused:true) == nil)
    for failure in [RelayOutcome.trust,.http(403),.unavailable,.unexpected,.page] {
        let probe = RelaySample(slot:.first,outcome:failure,ms:1)
        precondition(RelayPolicy.choice(rule,[probe,ok,probe,ok],paused:false) == nil)
    }
    rule.mode = .manual
    precondition(RelayPolicy.choice(rule,samples,paused:false) == nil)
    precondition(RelayPolicy.vpnOrUnknown((0,"(Connected)"),(0,"interface: en0")))
    precondition(RelayPolicy.vpnOrUnknown((0,""),(0,"interface: utun3")))
    precondition(!RelayPolicy.vpnOrUnknown((0,"(Disconnected)"),(0,"interface: en0")))
    print("Flow Relay beta: policy, profiles and HTML fixtures passed")
}
