import Darwin
import Foundation

private func address<T>(_ addr:inout sockaddr_in, _ body:(UnsafeMutablePointer<sockaddr>)->T) -> T {
    withUnsafeMutablePointer(to:&addr) { $0.withMemoryRebound(to:sockaddr.self,capacity:1,body) }
}
private let addrSize = socklen_t(MemoryLayout<sockaddr_in>.size)
private let loopback = inet_addr("127.0.0.1")
private func timeLeft(_ deadline:TimeInterval) -> Int32 {
    Int32(min(5000,max(0,(deadline-ProcessInfo.processInfo.systemUptime)*1000)))
}
private func ready(_ fd:Int32,_ event:Int16,_ deadline:TimeInterval) -> Bool {
    while timeLeft(deadline) > 0 {
        var desc = pollfd(fd:fd,events:event,revents:0)
        let result = poll(&desc,1,timeLeft(deadline))
        if result < 0 && errno == EINTR { continue }
        return result > 0 && desc.revents & event != 0
    }
    return false
}
private func receive(_ fd:Int32,_ count:Int,_ deadline:TimeInterval) -> Packet? {
    var data = Packet(repeating:0,count:count)
    return data.withUnsafeMutableBytes { raw -> Bool in
        var offset = 0
        while offset < count {
            guard ready(fd,Int16(POLLIN),deadline) else { return false }
            let n = recv(fd,raw.baseAddress!.advanced(by:offset),count-offset,MSG_DONTWAIT)
            if n < 0 && [EINTR,EAGAIN,EWOULDBLOCK].contains(errno) { continue }
            guard n > 0 else { return false }
            offset += n
        }
        return true
    } ? data : nil
}
private func serveTCP(_ fd:Int32, relay:Relay,worker:Int,deadline:TimeInterval) {
    defer { close(fd) }
    var yes:Int32 = 1
    let readDeadline = min(deadline,ProcessInfo.processInfo.systemUptime+1)
    guard setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,4) == 0,
          let header = receive(fd,2,readDeadline) else { return }
    let length = Int(header[0])*256+Int(header[1])
    guard length >= 17, let question = receive(fd,length,readDeadline),
          let reply = relay.resolve(question,worker:worker,tcp:true,deadline:deadline) else { return }
    let framed = [UInt8(reply.count >> 8),UInt8(reply.count & 255)] + reply
    let sendDeadline = min(deadline+0.25,ProcessInfo.processInfo.systemUptime+0.5)
    framed.withUnsafeBytes { raw in
        var pos = 0
        while pos < raw.count {
            guard ready(fd,Int16(POLLOUT),sendDeadline) else { break }
            let n = send(fd,raw.baseAddress!.advanced(by:pos),raw.count-pos,MSG_DONTWAIT)
            if n < 0 && [EINTR,EAGAIN,EWOULDBLOCK].contains(errno) { continue }
            if n <= 0 { break }
            pos += n
        }
    }
}

final class Listener {
    let udp:Int32
    let tcp:Int32
    let port:Int
    private let pool = DispatchSemaphore(value:12)
    private let lock = NSLock()
    private var available = Array(0..<12)
    init?() {
        var local = sockaddr_in()
        local.sin_len = UInt8(addrSize)
        local.sin_family = UInt8(AF_INET)
        local.sin_addr.s_addr = loopback
        var size = addrSize
        let u = socket(AF_INET,SOCK_DGRAM,0)
        let t = socket(AF_INET,SOCK_STREAM,0)
        guard u >= 0, t >= 0, address(&local,{ bind(u,$0,addrSize) }) == 0,
              address(&local,{ getsockname(u,$0,&size) }) == 0,
              address(&local,{ bind(t,$0,addrSize) }) == 0, listen(t,16) == 0 else {
            if u >= 0 { close(u) }; if t >= 0 { close(t) }; return nil
        }
        udp = u; tcp = t; port = Int(UInt16(bigEndian:local.sin_port))
    }
    // Never wait for an upstream worker in the UDP/TCP receive loop.
    // Overload returns a quick SERVFAIL (or closes an unframed TCP peer).
    func submit(_ work:@escaping (Int)->Void) -> Bool {
        guard pool.wait(timeout:.now()) == .success else { return false }
        lock.lock(); let worker = available.removeLast(); lock.unlock()
        DispatchQueue.global(qos:.userInitiated).async {
            defer {
                self.lock.lock(); self.available.append(worker); self.lock.unlock()
                self.pool.signal()
            }
            work(worker)
        }
        return true
    }
    func run(_ relay:Relay) -> Never {
        var descriptors = [udp,tcp].map { pollfd(fd:$0,events:Int16(POLLIN),revents:0) }
        var buffer = Packet(repeating:0,count:65535)
        while true {
            if poll(&descriptors,2,-1) < 0 {
                if errno == EINTR { continue }
                exit(1)
            }
            if descriptors.contains(where:{$0.revents & Int16(POLLERR|POLLHUP|POLLNVAL) != 0}) { exit(1) }
            if descriptors[0].revents & Int16(POLLIN) != 0 {
                var peer = sockaddr_in()
                var size = addrSize
                let n = address(&peer) { recvfrom(udp,&buffer,65535,MSG_DONTWAIT,$0,&size) }
                if n >= 17 && peer.sin_addr.s_addr == loopback, let question = Question(Array(buffer.prefix(n))) {
                    let data = question.bytes
                    if let reply = relay.localReply(question) {
                        _ = address(&peer) { sendto(udp,reply,reply.count,MSG_DONTWAIT,$0,addrSize) }
                    } else {
                        let deadline = ProcessInfo.processInfo.systemUptime+RelayConfig.queryBudget
                        if !submit({ [udp,peer] worker in
                            var destination = peer
                            guard let answer = relay.resolve(data,worker:worker,tcp:false,deadline:deadline) else { return }
                            _ = address(&destination) { sendto(udp,answer,answer.count,MSG_DONTWAIT,$0,addrSize) }
                        }) {
                            let answer = question.reply(2)
                            _ = address(&peer) { sendto(udp,answer,answer.count,MSG_DONTWAIT,$0,addrSize) }
                        }
                    }
                }
            }
            if descriptors[1].revents & Int16(POLLIN) != 0 {
                var peer = sockaddr_in()
                var size = addrSize
                let fd = address(&peer) { accept(tcp,$0,&size) }
                if fd >= 0 {
                    let deadline = ProcessInfo.processInfo.systemUptime+RelayConfig.queryBudget
                    if peer.sin_addr.s_addr != loopback || !submit({ serveTCP(fd,relay:relay,worker:$0,deadline:deadline) }) {
                        close(fd)
                    }
                }
            }
        }
    }
}
