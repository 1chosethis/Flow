import Foundation
import SystemConfiguration

// Documentation-range test addresses only, used by selfTest and the
// explicit non-root, loopback-only --test-offline listener.
private func fixtureName(_ name:String) -> Packet {
    name.split(separator:".").flatMap { [UInt8($0.utf8.count)]+Array($0.utf8) } + [0]
}
private func fixtureQuery(_ host:String,_ type:Int,edns:Bool = false) -> Packet {
    var query:Packet = [19,42,1,0,0,1,0,0,0,0,0,edns ? 1:0]
    query += fixtureName(host)
    query += [UInt8(type >> 8),UInt8(type & 255),0,1]
    if edns { query += [0,0,41,16,0,0,0,0x80,0,0,0] }
    return query
}
private func fixturePointer(_ index:Int) -> Packet {
    precondition((12..<16384).contains(index))
    return [UInt8(192+(index >> 8)),UInt8(index & 255)]
}
private func fixtureRR(_ owner:Packet,_ type:Int,_ body:Packet) -> Packet {
    owner + [UInt8(type >> 8),UInt8(type & 255),0,1,0,0,0,60,UInt8(body.count >> 8),UInt8(body.count & 255)] + body
}
private func fixtureChain(_ q:Question) -> Packet {
    let base = q.reply(0)
    var answer = Array(base.prefix(q.end))
    let opt = Array(base.dropFirst(q.end))
    answer[7] = 4
    let first = answer.count+12
    answer += fixtureRR(fixturePointer(12),5,fixtureName("edge1.cdn.example"))
    let suffix = first+6 // Point to "cdn" in the first CNAME RDATA.
    let second = answer.count+12
    answer += fixtureRR(fixturePointer(first),5,[5]+Array("edge2".utf8)+fixturePointer(suffix))
    let third = answer.count+12
    answer += fixtureRR(fixturePointer(second),5,[5]+Array("edge3".utf8)+fixturePointer(suffix))
    let body:Packet
    switch q.type {
    case 1:body = [203,0,113,9]
    case 28:body = [0x20,1,0x0d,0xb8]+Packet(repeating:0,count:11)+[9]
    case 65:body = [0,1,0,0,1,0,3,2,104,50] // HTTPS: service-mode, target ".", alpn h2.
    case 16:
        let text = [UInt8(200)]+Packet(repeating:65,count:200)
        body = Array(repeating:text,count:7).flatMap{$0}
    default:return q.reply(0)
    }
    answer += fixtureRR(fixturePointer(third),q.type,body)
    answer += opt
    return answer
}
private func relayRegressions() {
    let apple = fixtureQuery("WwW.ApPlE.CoM",1)
    let github = fixtureQuery("github.com",1)
    let q = Question(apple)!
    var time:TimeInterval = 100
    var calls = [SecureResolver]()
    let short = Relay(now:{time}) { _,provider,data,limit in
        calls.append(provider)
        if limit < 1400 { time += Double(limit)/1000; return [] }
        return Question(data)!.reply(0,marker:9)
    }
    _ = short.resolve(apple,worker:0,tcp:false,deadline:time+0.2)
    calls = []
    _ = short.resolve(github,worker:1,tcp:false)
    precondition(calls == [.quad9]) // A shortened local deadline is not a provider outage.
    var interleaved:Relay!
    interleaved = Relay { worker,provider,data,_ in
        calls.append(provider)
        if worker == 0 && provider == .quad9 {
            _ = interleaved.resolve(github,worker:1,tcp:false)
            return [] // Older failure after a newer success.
        }
        return Question(data)!.reply(0,marker:9)
    }
    _ = interleaved.resolve(apple,worker:0,tcp:false)
    calls = []
    _ = interleaved.resolve(github,worker:2,tcp:false)
    precondition(calls == [.quad9])

    var malformed = Question(q.upstreamBytes)!.reply(0,marker:9)
    malformed[malformed.count-5] = 3
    malformed.removeLast()
    precondition(q.disposition(malformed) == .malformed)
    let invalidLength = malformed
    malformed = Question(q.upstreamBytes)!.reply(0)
    let rdataOffset = malformed.count+12
    malformed[7] = 1
    malformed += fixtureRR(fixturePointer(12),5,fixturePointer(rdataOffset))
    precondition(q.disposition(malformed) == .malformed)
    let q6 = Question(fixtureQuery("www.apple.com",28))!
    var bad6 = Question(q6.upstreamBytes)!.reply(0)
    bad6[7] = 1
    bad6 += fixtureRR(fixturePointer(12),28,Packet(repeating:0,count:15))
    precondition(q6.disposition(bad6) == .malformed)

    // A reachable but malformed per-query answer must fall back without
    // putting the provider on cooldown for the next unrelated query.
    let malformedFallback = Relay { _,provider,data,_ in
        calls.append(provider)
        if provider == .quad9 && Question(data)!.name == "www.apple.com" { return invalidLength }
        return Question(data)!.reply(0,marker:9)
    }
    calls = []
    precondition(malformedFallback.resolve(apple,worker:0,tcp:false)?.last == 9)
    precondition(calls == [.quad9,.cloudflare])
    calls = []
    _ = malformedFallback.resolve(github,worker:1,tcp:false)
    precondition(calls == [.quad9])

    var sent = [String]()
    var last = Packet()
    let chains = Relay { _,_,data,_ in
        var lower = data
        let question = Question(data)!
        sent.append(question.name)
        for i in 12..<(question.end-4) where (65...90).contains(lower[i]) { lower[i] += 32 }
        last = fixtureChain(Question(lower)!)
        return last
    }
    for type in [1,28,65] {
        let client = fixtureQuery("WwW.ApPlE.CoM",type,edns:true)
        let question = Question(client)!
        let result = chains.resolve(client,worker:0,tcp:type == 28)!
        precondition(result[0...1] == client[0...1] && result[12..<question.end] == client[12..<question.end])
        precondition(result[7] == 4 && result[11] == 1)
        // CNAME targets cross the finite registered scope but the reply's
        // records, compression offsets, TTLs and HTTPS data remain intact.
        precondition(result.dropFirst(question.end) == last.dropFirst(question.end))
    }
    precondition(sent == Array(repeating:"www.apple.com",count:3))
    precondition(chains.resolve(fixtureQuery("edge3.cdn.example",1),worker:0,tcp:false)?[3] == 133)
    precondition(sent.count == 3)

    for code:UInt8 in [0,2,5] {
        let edns = Question(fixtureQuery("health.flow-shield.test",1,edns:true))!
        let response = edns.reply(code,marker:code == 0 ? 9:nil,truncated:code == 2)
        precondition(response[11] == 1 && response.suffix(11) == edns.upstreamBytes.suffix(11))
    }
    let oversized = fixtureQuery("www.apple.com",16,edns:true)
    let bigQ = Question(oversized)!
    let udp = chains.resolve(oversized,worker:0,tcp:false)!
    let tcp = chains.resolve(oversized,worker:0,tcp:true)!
    precondition(udp[2] & 2 != 0 && udp[11] == 1 && udp.count <= bigQ.payloadLimit)
    precondition(tcp[2] & 2 == 0 && tcp[7] == 4 && tcp.count > bigQ.payloadLimit)
    precondition(tcp.dropFirst(bigQ.end) == last.dropFirst(bigQ.end))
    print("FlowDNS wire regressions passed (CNAME, A/AAAA/HTTPS, EDNS, cooldown, truncation)")
}

func selfTest() {
    let query:Packet = [19,42,1,0,0,1,0,0,0,0,0,0, 6]+Array("github".utf8)+[3,99,111,109,0,0,1,0,1]
    var order = [SecureResolver]()
    let relay = Relay { _,provider,question,timeout in
        precondition((100...1400).contains(timeout))
        precondition(question.prefix(2) == [0,0])
        order.append(provider)
        switch provider {
        case .quad9:return []
        case .cloudflare:return Question(question)!.reply(2)
        case .google:return Question(question)!.reply(0,marker:1)
        }
    }
    precondition(relay.resolve(query,worker:0,tcp:false) == Question(query)!.reply(0,marker:1))
    precondition(order == SecureResolver.allCases)
    order = []
    _ = relay.resolve(query,worker:0,tcp:true)
    precondition(order == [.cloudflare,.google])
    func named(_ name:String) -> Packet {
        var result = Packet(query.prefix(12))
        for label in name.split(separator:".") {
            result.append(UInt8(label.utf8.count))
            result += label.utf8
        }
        return result + [0,0,1,0,1]
    }
    for name in ["example.local","printer","1.0.168.192.in-addr.arpa","1.0.16.172.in-addr.arpa","foo.home.arpa"] {
        precondition(relay.resolve(named(name),worker:0,tcp:false)?[3] == 133)
    }
    precondition(relay.resolve(named("check."+RelayConfig.suffix),worker:0,tcp:false)?.last == 3)
    precondition(order == [.cloudflare,.google])
    let nx = Relay { _,_,data,_ in order.append(.quad9); return Question(data)!.reply(3) }
    precondition(nx.resolve(query,worker:0,tcp:false)?[3] == 131 && order.count == 3)
    let invalid = Relay { _,_,data,_ in Array(Question(data)!.reply(0,marker:1).dropLast()) }
    precondition(invalid.resolve(query,worker:0,tcp:false)?[3] == 130)
    let large = Relay { _,_,data,_ -> Packet in
        var answer = Question(data)!.reply(0)
        let text = ([UInt8(200)]+Packet(repeating:65,count:200))
        let body = text+text+text
        answer[7] = 1
        return answer + [192,12,0,16,0,1,0,0,0,0,UInt8(body.count >> 8),UInt8(body.count & 255)] + body
    }
    precondition(large.resolve(query,worker:0,tcp:false)?[2] == 131)
    precondition(large.resolve(query,worker:0,tcp:true)!.count > 512)
    for length in 0..<query.count { precondition(Question(Array(query.prefix(length))) == nil) }
    var pointer = query; pointer[12] = 192
    precondition(Question(pointer) == nil)
    // Finite registration and refusal: no traffic to unrelated or private hostnames.
    let config = RelayConfig.registration(port:5353)
    precondition(RelayConfig.matchesRegistration(config))
    precondition(!RelayConfig.matchDomains.contains("") && RelayConfig.matchDomains.count == Set(RelayConfig.matchDomains).count)
    precondition(!RelayConfig.matchesRegistration(["ServerAddresses":["127.0.0.1"],"ServerPort":5353,"SupplementalMatchDomains":[""]]))
    precondition(RelayConfig.covers("www.youtube.com") && !RelayConfig.covers("notgithub.com"))
    let reverse6 = "1."+String(repeating:"0.",count:31)+"ip6.arpa"
    let before = order.count
    for host in [reverse6,"private.example.org","100.64.in-addr.arpa","vpn.corp.example"] {
        precondition(relay.resolve(named(host),worker:0,tcp:false)?[3] == 133)
    }
    precondition(order.count == before)
    var edns = query
    edns[3] = 0x30 // AD + CD
    edns[11] = 1
    edns += [0,0,41,16,0,0,0,0x80,0,0,11,0,8,0,7,0,1,24,0,192,0,2]
    let sanitized = Question(edns)!
    precondition(sanitized.payloadLimit == 1232 && sanitized.upstreamBytes[3] == 0x30)
    precondition(Array(sanitized.upstreamBytes.suffix(11)) == [0,0,41,4,208,0,0,0x80,0,0,0])
    precondition(Question(Array(edns.dropLast())) == nil)
    var invalidLabel = query; invalidLabel[13] = 46
    precondition(Question(invalidLabel) == nil)
    var time:TimeInterval = 100
    var failures = 0
    let offline = Relay(now:{time}) { _,_,_,limit in
        precondition(limit <= 1400); failures += 1; return []
    }
    precondition(offline.resolve(query,worker:0,tcp:false)?[3] == 130 && failures == 3)
    precondition(offline.resolve(query,worker:0,tcp:false)?[3] == 130 && failures == 3)
    time += 46
    precondition(offline.resolve(query,worker:0,tcp:false)?[3] == 130 && failures == 6)
    failures = 0
    let bounded = Relay(now:{time}) { _,_,_,limit in
        failures += 1; time += Double(limit)/1000; return []
    }
    _ = bounded.resolve(query,worker:0,tcp:false,deadline:time+0.2)
    precondition(failures == 1)
    // DNS providers may canonicalize QNAME case in their response; return
    // the client's original case and ID without modifying labels or offsets.
    let mixed = named("WwW.ApPlE.CoM")
    let casing = Relay { _,_,data,_ in
        let q = Question(data)!
        var canonical = data
        for i in 12..<(q.end-4) where (65...90).contains(canonical[i]) { canonical[i] += 32 }
        return Question(canonical)!.reply(0,marker:7)
    }
    precondition(casing.resolve(mixed,worker:0,tcp:false) == Question(mixed)!.reply(0,marker:7))
    var wrong = mixed; wrong[13] = 120
    let invalidResponse = Relay { _,_,data,_ in
        var answer = Question(wrong)!.reply(0,marker:7)
        answer[0] = data[0]; answer[1] = data[1]
        return answer
    }
    precondition(invalidResponse.resolve(mixed,worker:0,tcp:false)?[3] == 130)
    // A per-type failure cannot poison a provider for another host/family.
    var attempted = [SecureResolver]()
    let perType = Relay { _,provider,data,_ in
        let q = Question(data)!
        attempted.append(provider)
        if provider == .quad9 && q.type == 28 { return q.reply(2) }
        return q.reply(0,marker:1)
    }
    var aaaa = named("www.apple.com"); aaaa[aaaa.count-3] = 28
    _ = perType.resolve(aaaa,worker:0,tcp:false)
    precondition(attempted == [.quad9,.cloudflare])
    attempted = []
    precondition(perType.resolve(query,worker:0,tcp:false) == Question(query)!.reply(0,marker:1))
    precondition(attempted == [.quad9])
    relayRegressions()
    print("FlowDNS self-test passed")
}

let args = Array(CommandLine.arguments.dropFirst())
if args == ["--self-test"] { selfTest(); exit(0) }
let offlineTest = args == ["--test-offline"]
let testing = offlineTest || args == ["--test-local"] || args == ["--test-backup"]
guard testing ? geteuid() != 0 : (args.isEmpty && geteuid() == 0 && getppid() == 1),
      let listener = (offlineTest ? Listener.collisionFixture() : Listener()) else { exit(1) }

// Initialize the HTTPS transport before advertising a resolver. This
// allocates curl state/headers only; no network request is made as root.
// Failure cannot leave a newly registered resolver with no transport.
guard offlineTest || prepareHTTPS() == 1 else { exit(3) }

// The resolver belongs to this session only. Termination, crash or unregister removes it.
var session:SCDynamicStore?
if !testing {
    let settings = RelayConfig.registration(port:listener.port)
    guard let store = SCDynamicStoreCreate(nil,"Flow Shield" as CFString,nil,nil),
          SCDynamicStoreAddTemporaryValue(store,RelayConfig.key as CFString,settings as CFDictionary),
          dropPrivileges() == 1 else { exit(2) }
    session = store
}
if testing {
    alarm(45)
    print(listener.port)
    fflush(stdout)
}
let relay = Relay { worker,provider,query,timeout in
    if offlineTest {
        guard provider != .quad9,let question = Question(query) else { return [] }
        if question.name == "www.apple.com" { return fixtureChain(question) }
        return question.reply(0,marker:9)
    }
    if args == ["--test-backup"] && provider == .quad9 { return [] }
    return Relay.exchange(worker,provider,query,timeout)
}
withExtendedLifetime(session) { listener.run(relay) }
