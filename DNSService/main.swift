import Foundation
import SystemConfiguration

func selfTest() {
    let query:Packet = [19,42,1,0,0,1,0,0,0,0,0,0, 6]+Array("github".utf8)+[3,99,111,109,0,0,1,0,1]
    var order = [SecureResolver]()
    let relay = Relay { _,provider,question in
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
    precondition(order == [.google])
    func named(_ name:String) -> Packet {
        var result = Packet(query.prefix(12))
        for label in name.split(separator:".") {
            result.append(UInt8(label.utf8.count))
            result += label.utf8
        }
        return result + [0,0,1,0,1]
    }
    for name in ["example.local","printer","1.0.168.192.in-addr.arpa","1.0.16.172.in-addr.arpa","foo.home.arpa"] {
        precondition(relay.resolve(named(name),worker:0,tcp:false)?[3] == 131)
    }
    precondition(relay.resolve(named("check."+RelayConfig.suffix),worker:0,tcp:false)?.last == 3)
    precondition(order == [.google])
    let nx = Relay { _,_,data in order.append(.quad9); return Question(data)!.reply(3) }
    precondition(nx.resolve(query,worker:0,tcp:false)?[3] == 131 && order.count == 2)
    let invalid = Relay { _,_,data in Array(Question(data)!.reply(0,marker:1).dropLast()) }
    precondition(invalid.resolve(query,worker:0,tcp:false)?[3] == 130)
    let large = Relay { _,_,data -> Packet in
        var answer = Question(data)!.reply(0)
        answer[11] = 1
        return answer + [0,0,41,16,0,0,0,0,0,2,0] + Packet(repeating:0,count:512)
    }
    precondition(large.resolve(query,worker:0,tcp:false)?[2] == 131)
    precondition(large.resolve(query,worker:0,tcp:true)!.count > 512)
    for length in 0..<query.count { precondition(Question(Array(query.prefix(length))) == nil) }
    var pointer = query; pointer[12] = 192
    precondition(Question(pointer) == nil)
    print("FlowDNS self-test passed")
}

let args = Array(CommandLine.arguments.dropFirst())
if args == ["--self-test"] { selfTest(); exit(0) }
let testing = args == ["--test-local"] || args == ["--test-backup"]
guard testing ? geteuid() != 0 : (args.isEmpty && geteuid() == 0 && getppid() == 1),
      let listener = Listener() else { exit(1) }

// The resolver belongs to this session only. Termination, crash or unregister removes it.
var session:SCDynamicStore?
if !testing {
    let settings:[String:Any] = [
        "ServerAddresses":["127.0.0.1"], "ServerPort":listener.port,
        "SupplementalMatchDomains":[""], "SupplementalMatchOrders":[1],
        "SearchOrder":1, "ServerTimeout":6
    ]
    guard let store = SCDynamicStoreCreate(nil,"Flow Shield" as CFString,nil,nil),
          SCDynamicStoreAddTemporaryValue(store,RelayConfig.key as CFString,settings as CFDictionary),
          dropPrivileges() == 1 else { exit(2) }
    session = store
}
guard prepareHTTPS() == 1 else { exit(3) }
if testing {
    alarm(45)
    print(listener.port)
    fflush(stdout)
}
let relay = Relay { worker,provider,query in
    if args == ["--test-backup"] && provider == .quad9 { return [] }
    return Relay.exchange(worker,provider,query)
}
withExtendedLifetime(session) { listener.run(relay) }
