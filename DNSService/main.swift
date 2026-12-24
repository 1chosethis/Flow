import Foundation
import SystemConfiguration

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
        answer[11] = 1
        return answer + [0,0,41,16,0,0,0,0,0,2,0] + Packet(repeating:0,count:512)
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
    print("FlowDNS self-test passed")
}

let args = Array(CommandLine.arguments.dropFirst())
if args == ["--self-test"] { selfTest(); exit(0) }
let offlineTest = args == ["--test-offline"]
let testing = offlineTest || args == ["--test-local"] || args == ["--test-backup"]
guard testing ? geteuid() != 0 : (args.isEmpty && geteuid() == 0 && getppid() == 1),
      let listener = Listener() else { exit(1) }

// The resolver belongs to this session only. Termination, crash or unregister removes it.
var session:SCDynamicStore?
if !testing {
    let settings = RelayConfig.registration(port:listener.port)
    guard let store = SCDynamicStoreCreate(nil,"Flow Shield" as CFString,nil,nil),
          SCDynamicStoreAddTemporaryValue(store,RelayConfig.key as CFString,settings as CFDictionary),
          dropPrivileges() == 1 else { exit(2) }
    session = store
}
guard offlineTest || prepareHTTPS() == 1 else { exit(3) }
if testing {
    alarm(45)
    print(listener.port)
    fflush(stdout)
}
let relay = Relay { worker,provider,query,timeout in
    if offlineTest {
        return provider == .quad9 ? [] : (Question(query)?.reply(0,marker:9) ?? [])
    }
    if args == ["--test-backup"] && provider == .quad9 { return [] }
    return Relay.exchange(worker,provider,query,timeout)
}
withExtendedLifetime(session) { listener.run(relay) }
