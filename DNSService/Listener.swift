import Darwin
import Foundation

private func address<T>(_ addr:inout sockaddr_in, _ body:(UnsafeMutablePointer<sockaddr>)->T) -> T {
    withUnsafeMutablePointer(to:&addr) { $0.withMemoryRebound(to:sockaddr.self,capacity:1,body) }
}
private let addrSize = socklen_t(MemoryLayout<sockaddr_in>.size)
private let loopback = inet_addr("127.0.0.1")
private func receive(_ fd:Int32, _ count:Int) -> Packet? {
    var data = Packet(repeating:0,count:count)
    let length = recv(fd,&data,count,MSG_WAITALL)
    return length == count ? data : nil
}
private func serveTCP(_ fd:Int32, relay:Relay,worker:Int) {
    defer { close(fd) }
    var seconds = timeval(tv_sec:3,tv_usec:0)
    var yes:Int32 = 1
    guard setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,4) == 0,
          setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&seconds,socklen_t(MemoryLayout<timeval>.size)) == 0,
          setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&seconds,socklen_t(MemoryLayout<timeval>.size)) == 0,
          let header = receive(fd,2) else { return }
    let length = Int(header[0])*256+Int(header[1])
    guard length >= 17, let question = receive(fd,length),
          let reply = relay.resolve(question,worker:worker,tcp:true) else { return }
    let framed = [UInt8(reply.count >> 8),UInt8(reply.count & 255)] + reply
    framed.withUnsafeBytes { raw in
        var pos = 0
        while pos < raw.count {
            let n = send(fd,raw.baseAddress!.advanced(by:pos),raw.count-pos,0)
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
            close(u); close(t); return nil
        }
        udp = u; tcp = t; port = Int(UInt16(bigEndian:local.sin_port))
    }
    func submit(_ work:@escaping (Int)->Void) {
        pool.wait()
        lock.lock(); let worker = available.removeLast(); lock.unlock()
        DispatchQueue.global(qos:.userInitiated).async {
            work(worker)
            self.lock.lock(); self.available.append(worker); self.lock.unlock()
            self.pool.signal()
        }
    }
    func run(_ relay:Relay) -> Never {
        var descriptors = [udp,tcp].map { pollfd(fd:$0,events:Int16(POLLIN),revents:0) }
        var buffer = Packet(repeating:0,count:65535)
        while true {
            if poll(&descriptors,2,-1) < 0 {
                if errno == EINTR { continue }
                exit(1)
            }
            if descriptors[0].revents & Int16(POLLIN) != 0 {
                var peer = sockaddr_in()
                var size = addrSize
                let n = address(&peer) { recvfrom(udp,&buffer,65535,0,$0,&size) }
                if n >= 17 && peer.sin_addr.s_addr == loopback {
                    let data = Array(buffer.prefix(n))
                    submit { [udp,peer] worker in
                        var destination = peer
                        guard let answer = relay.resolve(data,worker:worker,tcp:false) else { return }
                        _ = address(&destination) { sendto(udp,answer,answer.count,0,$0,addrSize) }
                    }
                }
            }
            if descriptors[1].revents & Int16(POLLIN) != 0 {
                var peer = sockaddr_in()
                var size = addrSize
                let fd = address(&peer) { accept(tcp,$0,&size) }
                if fd >= 0 {
                    if peer.sin_addr.s_addr == loopback { submit { serveTCP(fd,relay:relay,worker:$0) } }
                    else { close(fd) }
                }
            }
        }
    }
}
