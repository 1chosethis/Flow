import Foundation

typealias Packet = [UInt8]
struct Question {
    let bytes:Packet
    let name:String
    let end:Int
    let type:Int
    let payloadLimit:Int
    let upstreamBytes:Packet

    init?(_ data:Packet) {
        guard data.count >= 17, data[2] & 0xf8 == 0, data[4...9] == [0,1,0,0,0,0],
              data[10] == 0, data[11] <= 1 else { return nil }
        var pos = 12
        var parts = [String]()
        while pos < data.count && data[pos] != 0 {
            let count = Int(data[pos]); pos += 1
            guard count <= 63, pos + count < data.count, pos + count - 12 < 255 else { return nil }
            let label = data[pos..<(pos+count)]
            // Do not confuse a literal dot in one wire label with a DNS suffix.
            guard label.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
            parts.append(String(decoding:label,as:UTF8.self).lowercased())
            pos += count
        }
        guard pos+5 <= data.count, data[pos+3] == 0, data[pos+4] == 1 else { return nil }
        type = Int(data[pos+1])*256 + Int(data[pos+2])
        name = parts.joined(separator:".")
        bytes = data
        end = pos+5
        var normalized = Array(data.prefix(end))
        normalized[0] = 0; normalized[1] = 0
        if data[11] == 0 {
            guard data.count == end else { return nil }
            payloadLimit = 512
        } else {
            // Accept one well-formed, version-zero OPT record. Preserve DO,
            // the original RD/CD/AD flags and a bounded UDP payload size.
            // Unknown/privacy-sensitive client options (e.g. ECS/cookies) are
            // not forwarded. TSIG and malformed extra records are rejected.
            guard end+11 <= data.count, data[end...end+2] == [0,0,41],
                  data[end+5] == 0, data[end+6] == 0 else { return nil }
            let length = Int(data[end+9])*256+Int(data[end+10])
            guard data.count == end+11+length else { return nil }
            var option = end+11
            while option < data.count {
                guard option+4 <= data.count else { return nil }
                let size = Int(data[option+2])*256+Int(data[option+3])
                option += 4+size
                guard option <= data.count else { return nil }
            }
            let advertised = Int(data[end+3])*256+Int(data[end+4])
            let udp = min(1232,max(512,advertised))
            payloadLimit = udp
            normalized += [0,0,41,UInt8(udp >> 8),UInt8(udp & 255),0,0,data[end+7] & 0x80,0,0,0]
        }
        upstreamBytes = normalized
    }
    var isMarker:Bool { name == RelayConfig.suffix || name.hasSuffix("."+RelayConfig.suffix) }
    var protected:Bool { RelayConfig.covers(name) }
    func reply(_ code:UInt8, marker:UInt8? = nil, truncated:Bool = false) -> Packet {
        var answer = Array(bytes.prefix(end))
        answer[2] = (bytes[2] & 1) | (truncated ? 0x82 : 0x80)
        answer[3] = 0x80 | (bytes[3] & 0x10) | code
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
        // Check record bounds before accepting the upstream response.
        var offset = end
        for field in [6,8,10] {
            for _ in 0..<(Int(data[field])*256+Int(data[field+1])) {
                while true {
                    guard offset < data.count else { return false }
                    let len = Int(data[offset]); offset += 1
                    if len == 0 { break }
                    if len >= 192 {
                        guard offset < data.count else { return false }
                        let pointer = (len-192)*256+Int(data[offset])
                        guard pointer >= 12, pointer < offset-1 else { return false }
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
    typealias Upstream = (Int,SecureResolver,Packet,Int)->Packet
    private let lock = NSLock()
    private var cooldown = [SecureResolver:TimeInterval]()
    private var recovering = Set<SecureResolver>()
    private var marker:UInt8 = 5
    private var changed:TimeInterval = 0
    private let upstream:Upstream
    private let now:()->TimeInterval
    convenience init(upstream:@escaping Upstream = Relay.exchange) {
        self.init(now:{ProcessInfo.processInfo.systemUptime},upstream:upstream)
    }
    init(now:@escaping ()->TimeInterval,upstream:@escaping Upstream) {
        self.upstream = upstream; self.now = now
    }
    static func exchange(_ worker:Int, _ resolver:SecureResolver, _ query:Packet, _ timeout:Int) -> Packet {
        var response = Packet(repeating:0,count:65535)
        let mapping = resolver.host+":443:"+resolver.addresses.joined(separator:",")
        let count = exchangeDNS(Int32(worker),resolver.endpoint,mapping,query,Int32(query.count),Int32(timeout),&response)
        guard count > 0, count <= response.count else { return [] }
        return Array(response.prefix(Int(count)))
    }
    private func status() -> UInt8 {
        lock.lock(); defer { lock.unlock() }
        return now() - changed > 300 ? 5 : marker
    }
    private func begin(_ provider:SecureResolver) -> Bool {
        lock.lock(); defer { lock.unlock() }
        // Fail fast during cooldown. Only one worker may test an expired
        // cooldown until that attempt completes.
        if let until = cooldown[provider] {
            guard until <= now(), !recovering.contains(provider) else { return false }
            recovering.insert(provider)
        }
        return true
    }
    private func record(_ provider:SecureResolver?, failed:Bool) {
        lock.lock(); defer { lock.unlock() }
        let time = now()
        if let provider {
            recovering.remove(provider)
            if failed { cooldown[provider] = time + 45; return }
            cooldown[provider] = nil
        }
        changed = time
        marker = provider.flatMap { SecureResolver.allCases.firstIndex(of:$0) }.map { UInt8($0+1) } ?? 4
    }
    // Cheap answers do not need a worker or an upstream. REFUSED (not
    // NXDOMAIN) for requests outside our explicitly registered scope.
    func localReply(_ q:Question) -> Packet? {
        if q.isMarker { return q.reply(0,marker:status()) }
        if !q.protected { return q.reply(5) }
        return nil
    }
    func resolve(_ bytes:Packet, worker:Int, tcp:Bool, deadline:TimeInterval? = nil) -> Packet? {
        guard let q = Question(bytes) else { return nil }
        if let answer = localReply(q) { return answer }
        let finish = deadline ?? (now()+RelayConfig.queryBudget)
        for provider in SecureResolver.allCases {
            let remaining = Int((finish-now())*1000)
            guard remaining >= 100 else { break }
            guard begin(provider) else { continue }
            let limit = min(1400,remaining)
            var answer = upstream(worker,provider,q.upstreamBytes,limit)
            if now() <= finish && q.valid(answer) {
                record(provider,failed:false)
                if !tcp && answer.count > q.payloadLimit { return q.reply(answer[3] & 15,truncated:true) }
                answer[0] = bytes[0]; answer[1] = bytes[1]
                return answer
            }
            record(provider,failed:true)
        }
        record(nil,failed:true)
        return q.reply(2)
    }
}
