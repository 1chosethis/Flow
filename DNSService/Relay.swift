import Foundation

typealias Packet = [UInt8]
struct Question {
    let bytes:Packet
    let name:String
    let end:Int
    let type:Int
    init?(_ data:Packet) {
        guard data.count >= 17, data[2] & 0xf8 == 0, data[4...7] == [0,1,0,0] else { return nil }
        var pos = 12
        var parts = [String]()
        while pos < data.count && data[pos] != 0 {
            let count = Int(data[pos])
            pos += 1
            guard count <= 63, pos + count < data.count, pos + count <= 266 else { return nil }
            parts.append(String(decoding:data[pos..<(pos+count)],as:UTF8.self).lowercased())
            pos += count
        }
        guard pos+5 <= data.count, data[pos+3] == 0, data[pos+4] == 1 else { return nil }
        type = Int(data[pos+1])*256 + Int(data[pos+2])
        name = parts.joined(separator:".")
        bytes = data
        end = pos+5
    }
    // Keep LAN hostnames and reverse lookups for private addresses off public resolvers.
    var local:Bool {
        if !name.contains(".") { return true }
        let zones = ["local","localhost","lan","internal","home.arpa","test","onion","invalid",
                     "10.in-addr.arpa","127.in-addr.arpa","168.192.in-addr.arpa","254.169.in-addr.arpa",
                     "d.f.ip6.arpa","c.f.ip6.arpa","8.e.f.ip6.arpa","9.e.f.ip6.arpa","a.e.f.ip6.arpa","b.e.f.ip6.arpa"]
        if zones.contains(where:{ name == $0 || name.hasSuffix("."+$0) }) { return true }
        if name.hasSuffix(".172.in-addr.arpa"), let part = name.split(separator:".").dropLast(3).last,
           let n = Int(part), (16...31).contains(n) { return true }
        return false
    }
    func reply(_ code:UInt8, marker:UInt8? = nil, truncated:Bool = false) -> Packet {
        var answer = Array(bytes.prefix(end))
        answer[2] = (bytes[2] & 1) | (truncated ? 0x82 : 0x80)
        answer[3] = 0x80 | code
        for i in 6..<12 { answer[i] = 0 }
        if let marker, type == 1 {
            answer[7] = 1
            answer += [192,12,0,1,0,1,0,0,0,0,0,4,127,42,19,marker]
        }
        return answer
    }
    func valid(_ data:Packet) -> Bool {
        guard data.count >= end, data[0] == 0, data[1] == 0,
              data[2] & 0xfa == 0x80, [0,3].contains(data[3] & 15),
              data[4] == 0, data[5] == 1, data[12..<end] == bytes[12..<end] else { return false }
        // A truncated or malformed record must never be treated as a successful lookup.
        var offset = end
        for field in [6,8,10] {
            for _ in 0..<(Int(data[field])*256+Int(data[field+1])) {
                while true {
                    guard offset < data.count else { return false }
                    let len = Int(data[offset])
                    offset += 1
                    if len == 0 { break }
                    if len >= 192 {
                        guard offset < data.count, (len-192)*256+Int(data[offset]) < offset-1 else { return false }
                        offset += 1
                        break
                    }
                    guard len <= 63 else { return false }
                    offset += len
                }
                guard offset + 10 <= data.count else { return false }
                offset += 10 + Int(data[offset+8])*256 + Int(data[offset+9])
            }
        }
        return offset == data.count
    }
}

final class Relay {
    private let lock = NSLock()
    private var cooldown = [SecureResolver:TimeInterval]()
    private var marker:UInt8 = 5
    private var changed:TimeInterval = 0
    private let upstream:(Int,SecureResolver,Packet)->Packet
    init(upstream:@escaping (Int,SecureResolver,Packet)->Packet = Relay.exchange) {
        self.upstream = upstream
    }
    static func exchange(_ worker:Int, _ resolver:SecureResolver, _ query:Packet) -> Packet {
        var response = Packet(repeating:0,count:65535)
        let mapping = resolver.host+":443:"+resolver.addresses.joined(separator:",")
        let count = exchangeDNS(Int32(worker),resolver.endpoint,mapping,query,Int32(query.count),&response)
        return Array(response.prefix(Int(count)))
    }
    private func status() -> UInt8 {
        lock.lock(); defer { lock.unlock() }
        return ProcessInfo.processInfo.systemUptime - changed > 300 ? 5 : marker
    }
    private func record(_ provider:SecureResolver?, failed:Bool) {
        lock.lock(); defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        if let provider {
            if failed { cooldown[provider] = now + 45; return }
            cooldown[provider] = nil
        }
        changed = now
        marker = provider.flatMap { SecureResolver.allCases.firstIndex(of:$0) }.map { UInt8($0+1) } ?? 4
    }
    private func candidates() -> [SecureResolver] {
        lock.lock(); defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        let all = SecureResolver.allCases
        // Try the preferred service again after cooldown. Never give up on a recovered network.
        return all.filter { (cooldown[$0] ?? 0) <= now } + all.filter { (cooldown[$0] ?? 0) > now }
    }
    func resolve(_ bytes:Packet, worker:Int, tcp:Bool) -> Packet? {
        guard let q = Question(bytes) else { return nil }
        if q.name.hasSuffix("."+RelayConfig.suffix) { return q.reply(0,marker:status()) }
        if q.local { return q.reply(3) }
        var query = bytes
        query[0] = 0; query[1] = 0
        for provider in candidates() {
            var answer = upstream(worker,provider,query)
            if q.valid(answer) {
                record(provider,failed:false)
                if !tcp && answer.count > 512 { return q.reply(0,truncated:true) }
                answer[0] = bytes[0]; answer[1] = bytes[1]
                return answer
            }
            record(provider,failed:true)
        }
        record(nil,failed:true)
        return q.reply(2)
    }
}
