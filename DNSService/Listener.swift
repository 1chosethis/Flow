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
private func sendTCP(_ fd:Int32,_ packet:Packet,_ deadline:TimeInterval) -> Bool {
    let framed = [UInt8(packet.count >> 8),UInt8(packet.count & 255)] + packet
    return framed.withUnsafeBytes { raw -> Bool in
        var pos = 0
        while pos < raw.count {
            guard ready(fd,Int16(POLLOUT),deadline) else { return false }
            let n = send(fd,raw.baseAddress!.advanced(by:pos),raw.count-pos,MSG_DONTWAIT)
            if n < 0 && [EINTR,EAGAIN,EWOULDBLOCK].contains(errno) { continue }
            guard n > 0 else { return false }
            pos += n
        }
        return true
    }
}
private func serveTCP(_ fd:Int32,relay:Relay,worker:Int) {
    defer { close(fd) }
    var yes:Int32 = 1
    guard setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,4) == 0 else { return }
    // DNS-over-TCP clients can reuse one stream for A/AAAA and other
    // questions, including pipelined frames. Keep the idle wait, individual
    // DNS deadline, lifetime and number of frames bounded.
    let lifetime = ProcessInfo.processInfo.systemUptime+15
    for _ in 0..<8 {
        let idle = min(lifetime,ProcessInfo.processInfo.systemUptime+2)
        guard let header = receive(fd,2,idle) else { return }
        let length = Int(header[0])*256+Int(header[1])
        let readDeadline = min(lifetime,ProcessInfo.processInfo.systemUptime+1)
        guard length >= 17,let question = receive(fd,length,readDeadline) else { return }
        let deadline = min(lifetime,ProcessInfo.processInfo.systemUptime+RelayConfig.queryBudget)
        guard let reply = relay.resolve(question,worker:worker,tcp:true,deadline:deadline) else { return }
        let sendDeadline = min(deadline+0.25,ProcessInfo.processInfo.systemUptime+0.5)
        guard sendTCP(fd,reply,sendDeadline) else { return }
    }
}

final class Listener {
    let udp:Int32
    let tcp:Int32
    let port:Int
    private let pool = DispatchSemaphore(value:12)
    // Half the upstream capacity remains available for UDP even while
    // persistent, slow or idle TCP peers occupy their allowed slots.
    private let tcpSlots = DispatchSemaphore(value:6)
    private let lock = NSLock()
    private var available = Array(0..<12)
    // UDP and TCP port allocation are independent. A random UDP port
    // can already be occupied by a TCP listener or recent TCP session.
    // Retry only address collisions, with fresh sockets and a finite cap.
    init?(firstPort:UInt16 = 0) {
        var chosen:(Int32,Int32,Int)?
        for attempt in 0..<8 {
            var local = sockaddr_in()
            local.sin_len = UInt8(addrSize)
            local.sin_family = UInt8(AF_INET)
            local.sin_addr.s_addr = loopback
            local.sin_port = (attempt == 0 ? firstPort:0).bigEndian
            var size = addrSize
            let u = socket(AF_INET,SOCK_DGRAM,0)
            let t = socket(AF_INET,SOCK_STREAM,0)
            guard u >= 0,t >= 0 else {
                if u >= 0 { close(u) }; if t >= 0 { close(t) }
                return nil
            }
            if address(&local,{ bind(u,$0,addrSize) }) == 0,
               address(&local,{ getsockname(u,$0,&size) }) == 0,
               address(&local,{ bind(t,$0,addrSize) }) == 0,listen(t,16) == 0 {
                chosen = (u,t,Int(UInt16(bigEndian:local.sin_port)))
                break
            }
            let error = errno
            close(u); close(t)
            if error != EADDRINUSE { return nil }
        }
        guard let chosen else { return nil }
        (udp,tcp,port) = chosen
    }
    // Exercise the same initialization path with an actual occupied TCP
    // port, only in the non-root loopback offline fixture.
    static func collisionFixture() -> Listener? {
        let blocker = socket(AF_INET,SOCK_STREAM,0)
        guard blocker >= 0 else { return nil }
        defer { close(blocker) }
        var local = sockaddr_in()
        local.sin_len = UInt8(addrSize)
        local.sin_family = UInt8(AF_INET)
        local.sin_addr.s_addr = loopback
        var size = addrSize
        guard address(&local,{ bind(blocker,$0,addrSize) }) == 0,
              address(&local,{ getsockname(blocker,$0,&size) }) == 0,
              listen(blocker,1) == 0 else { return nil }
        let blockedPort = UInt16(bigEndian:local.sin_port)
        guard let listener = Listener(firstPort:blockedPort),listener.port != Int(blockedPort) else { return nil }
        return listener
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
                    if peer.sin_addr.s_addr != loopback || tcpSlots.wait(timeout:.now()) != .success {
                        close(fd)
                    } else if !submit({ worker in
                        defer { self.tcpSlots.signal() }
                        serveTCP(fd,relay:relay,worker:worker)
                    }) {
                        tcpSlots.signal()
                        close(fd)
                    }
                }
            }
        }
    }
}
