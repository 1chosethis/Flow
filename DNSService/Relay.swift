import Foundation

typealias Packet = [UInt8]
struct Question {
    let bytes:Packet
    let name:String
    let end:Int
    let type:Int
    let payloadLimit:Int
    private let responseOPT:Packet?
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
            responseOPT = nil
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
            let opt:Packet = [0,0,41,UInt8(udp >> 8),UInt8(udp & 255),0,0,data[end+7] & 0x80,0,0,0]
            responseOPT = opt
            normalized += opt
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
        // Even a locally generated TC/SERVFAIL/REFUSED or health answer
        // must acknowledge a valid EDNS request. Do not echo client options.
        if let responseOPT {
            answer[11] = 1
            answer += responseOPT
        }
        return answer
    }
    enum ResponseDisposition { case answer, retryQuery, malformed }
    private func asciiFold(_ byte:UInt8) -> UInt8 {
        (65...90).contains(byte) ? byte+32 : byte
    }
    // Return the end of the encoded name, following compression pointers
    // only to earlier bytes. Bound the expanded name and the pointer walk;
    // pointer targets must themselves decode as complete DNS names.
    private func nameEnd(_ data:Packet,_ start:Int,_ limit:Int) -> Int? {
        var pos = start
        var ceiling = limit
        var encodedEnd:Int?
        var expanded = 1
        var jumps = 0
        while pos < ceiling {
            let length = Int(data[pos])
            if length == 0 { return encodedEnd ?? pos+1 }
            if length >= 192 {
                guard pos+1 < ceiling else { return nil }
                let pointer = (length-192)*256+Int(data[pos+1])
                guard pointer >= 12,pointer < pos,jumps < 128 else { return nil }
                if encodedEnd == nil { encodedEnd = pos+2 }
                ceiling = pos
                pos = pointer
                jumps += 1
                continue
            }
            guard length <= 63,pos+1+length <= ceiling else { return nil }
            expanded += length+1
            guard expanded <= 255 else { return nil }
            pos += length+1
        }
        return nil
    }
    private func validRData(_ data:Packet,_ type:Int,_ start:Int,_ end:Int) -> Bool {
        switch type {
        case 1:return end-start == 4
        case 28:return end-start == 16
        case 2,5,12,39:return nameEnd(data,start,end) == end
        case 15: return start+2 < end && nameEnd(data,start+2,end) == end
        case 33: return start+6 < end && nameEnd(data,start+6,end) == end
        case 6:
            guard let mname = nameEnd(data,start,end),
                  let rname = nameEnd(data,mname,end) else { return false }
            return rname+20 == end
        default: return true // Preserve other RR types, e.g. HTTPS/SVCB and DNSSEC, opaquely.
        }
    }
    func disposition(_ data:Packet) -> ResponseDisposition {
        guard data.count >= end,data.count <= 65535,data[0] == 0,data[1] == 0,
              data[2] & 0xf8 == 0x80,data[4] == 0,data[5] == 1,
              data[(end-4)..<end] == bytes[(end-4)..<end],
              zip(data[12..<(end-4)],bytes[12..<(end-4)]).allSatisfy({asciiFold($0.0)==asciiFold($0.1)})
        else { return .malformed }
        // A DNS name is case-insensitive. Label lengths and type/class still
        // match exactly; rewrite only the returned question and ID. In
        // particular, preserve complete CNAME chains, TTLs, and other data.
        var offset = end
        var extendedCode:UInt8 = 0
        var ednsVersion:UInt8 = 0
        var sawOPT = false
        for section in [6,8,10] {
            for _ in 0..<(Int(data[section])*256+Int(data[section+1])) {
                let owner = offset
                guard let fixed = nameEnd(data,offset,data.count),fixed+10 <= data.count else { return .malformed }
                let type = Int(data[fixed])*256+Int(data[fixed+1])
                let klass = Int(data[fixed+2])*256+Int(data[fixed+3])
                let start = fixed+10
                let finish = start+Int(data[fixed+8])*256+Int(data[fixed+9])
                guard finish <= data.count else { return .malformed }
                if type == 41 {
                    guard section == 10,!sawOPT,fixed == owner+1,data[owner] == 0 else { return .malformed }
                    sawOPT = true
                    extendedCode = data[fixed+4]
                    ednsVersion = data[fixed+5]
                    var option = start
                    while option < finish {
                        guard option+4 <= finish else { return .malformed }
                        option += 4+Int(data[option+2])*256+Int(data[option+3])
                        guard option <= finish else { return .malformed }
                    }
                } else if klass == 1 && !validRData(data,type,start,finish) {
                    return .malformed
                }
                offset = finish
            }
        }
        guard offset == data.count else { return .malformed }
        // Matching, well-formed SERVFAIL/REFUSED/BADVERS is specific to this
        // question. Try another provider without poisoning unrelated names.
        return data[2] & 2 == 0 && extendedCode == 0 && ednsVersion == 0 && [0,3].contains(data[3] & 15) ? .answer : .retryQuery
    }
    func restoreQuestion(_ data:Packet) -> Packet {
        var answer = data
        answer[0] = bytes[0]; answer[1] = bytes[1]
        answer.replaceSubrange(12..<end,with:bytes[12..<end])
        return answer
    }
}

final class Relay {
    typealias Upstream = (Int,SecureResolver,Packet,Int)->Packet
    private let lock = NSLock()
    private struct Attempt {
        let id:UInt64
        let reachableGeneration:UInt64
    }
    private var cooldown = [SecureResolver:TimeInterval]()
    private var recovering = [SecureResolver:UInt64]()
    private var reachableGenerations = [SecureResolver:UInt64]()
    private var nextAttempt:UInt64 = 0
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
    private func begin(_ provider:SecureResolver) -> Attempt? {
        lock.lock(); defer { lock.unlock() }
        if let until = cooldown[provider] {
            guard until <= now(),recovering[provider] == nil else { return nil }
        }
        nextAttempt &+= 1
        let attempt = Attempt(id:nextAttempt,reachableGeneration:reachableGenerations[provider,default:0])
        if cooldown[provider] != nil { recovering[provider] = attempt.id }
        return attempt
    }
    private func finish(_ provider:SecureResolver,_ attempt:Attempt,
                        reachable:Bool,fullBudget:Bool,answered:Bool) {
        lock.lock(); defer { lock.unlock() }
        if recovering[provider] == attempt.id { recovering[provider] = nil }
        let time = now()
        if reachable {
            // A newer result demonstrating transport reachability must not
            // be overwritten by an older in-flight timeout.
            reachableGenerations[provider,default:0] &+= 1
            cooldown[provider] = nil
            recovering[provider] = nil
        } else if fullBudget && reachableGenerations[provider,default:0] == attempt.reachableGeneration {
            // A deadline-limited attempt does not prove the provider is down.
            cooldown[provider] = time+45
        }
        if answered {
            changed = time
            marker = UInt8(SecureResolver.allCases.firstIndex(of:provider)!+1)
        }
    }
    private func unavailable() {
        lock.lock(); defer { lock.unlock() }
        changed = now()
        marker = 4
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
        let expires = deadline ?? (now()+RelayConfig.queryBudget)
        for provider in SecureResolver.allCases {
            let remaining = Int((expires-now())*1000)
            guard remaining >= 100 else { break }
            guard let attempt = begin(provider) else { continue }
            let limit = min(1400,remaining)
            let answer = upstream(worker,provider,q.upstreamBytes,limit)
            let accepted = q.disposition(answer) == .answer && now() <= expires
            // A nonempty HTTPS response demonstrates a reachable transport,
            // even when its DNS contents are unusable for this question.
            finish(provider,attempt,reachable:!answer.isEmpty,fullBudget:limit == 1400,answered:accepted)
            if accepted {
                if !tcp && answer.count > q.payloadLimit { return q.reply(answer[3] & 15,truncated:true) }
                return q.restoreQuestion(answer)
            }
        }
        unavailable()
        return q.reply(2)
    }
}
