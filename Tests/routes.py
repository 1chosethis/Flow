"""Local WebKit integration checks. The fixture never connects to an upstream."""
import json
import select
from pathlib import Path
import socket
import ssl
import subprocess
import tempfile
import threading

SWIFT = r"""
import SwiftUI
import Network
import WebKit
class Delegate:NSObject,NSApplicationDelegate { func hide() {} }
func runShieldCurl(_ args:[String]) -> (Int32,String) { fatalError() }
func L(_ ru:String,_ en:String) -> String { en }
"""
MAIN = r"""
extension RouteWindow {
    static func testPolicy() {
        let route = SiteRoute("socks5://127.0.0.1:1080")!
        let controller = RouteWindow(URL(string:"https://flow-check.example/")!,route)
        let committed = WKWebView(frame:.zero)
        controller.browser = committed
        controller.initial = false
        controller.failure(committed,URLError(.cancelled))
        precondition(controller.browser === committed)
        controller.failure(WKWebView(frame:.zero),URLError(.timedOut))
        precondition(controller.browser === committed)
        controller.failure(committed,URLError(.timedOut))
        precondition(controller.browser === committed)
        controller.initial = true
        controller.blockedInitial(committed)
        precondition(controller.browser == nil && controller.backup == nil)
        precondition(SiteRoute("socks5://example.org:1080") == nil)
        precondition(!SiteRoute.permitted(URL(string:"http://flow-check.example")))
        print("Cancellation, stale callbacks, committed-page preservation and policy denial passed")
        exit(0)
    }
    static func test() {
        let args = CommandLine.arguments
        open(host:"flow-check.example",primary:SiteRoute(args[1])!,backup:SiteRoute(args[2]))
        func poll() {
            guard let window = current else { exit(3) }
            if window.browser == nil {
                print(window.message.stringValue.prefix(100))
                exit(0)
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.1) { poll() }
        }
        poll()
    }
}
if CommandLine.arguments[1] == "--relay-probe" {
    Task {
        let route = SiteRoute(CommandLine.arguments[2])!
        let result = await RelayHTTP.probe("flow-check.example", via:route)
        print("Relay probe:",result)
        exit(result == .page ? 1 : 0)
    }
    dispatchMain()
}
if CommandLine.arguments[1] == "--args" {
    let args = SiteRoute(CommandLine.arguments[2])!.checkArguments("flow-check.example")!
    print(String(decoding:try JSONEncoder().encode(args),as:UTF8.self))
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
DispatchQueue.main.async {
    if CommandLine.arguments[1] == "--policy" { RouteWindow.testPolicy() }
    else { RouteWindow.test() }
}
app.run()
"""

def server(tls=None):
    listener = socket.socket()
    listener.bind(("127.0.0.1", 0))
    listener.listen()
    events = []

    def accept():
        while True:
            conn, _ = listener.accept()
            with conn:
                conn.settimeout(4)
                try:
                    if tls:
                        events.append("tls")
                        with tls.wrap_socket(conn, server_side=True) as protected:
                            events.append(protected.recv(1024))
                    else:
                        hello = conn.recv(2, socket.MSG_WAITALL)
                        if not hello or hello[0] != 5:
                            continue
                        conn.recv(hello[1], socket.MSG_WAITALL)
                        conn.sendall(b"\x05\x00")
                        head = conn.recv(5, socket.MSG_WAITALL)
                        if head[:4] != b"\x05\x01\x00\x03":
                            events.append("unexpected SOCKS request")
                            continue
                        target = conn.recv(head[4]+2, socket.MSG_WAITALL)
                        events.append(target)
                        # No upstream. Reject the CONNECT after recording its destination.
                        conn.sendall(b"\x05\x05\x00\x01" + b"\x00"*6)
                except OSError:
                    pass

    threading.Thread(target=accept, daemon=True).start()
    return ("https" if tls else "socks5")+"://127.0.0.1:"+str(listener.getsockname()[1]), events


def success(path, context, secure):
    """A one-shot CONNECT or SOCKS5 server with a local HTTPS origin at the far end."""
    with socket.socket() as listener:
        listener.bind(("127.0.0.1",0))
        listener.listen()
        listener.settimeout(12)
        address = ("https" if secure else "socks5")+"://127.0.0.1:"+str(listener.getsockname()[1])
        args = json.loads(subprocess.check_output([str(path/"test"),"--args",address]))
        def origin(sock):
            with context.wrap_socket(sock,server_side=True) as tls:
                req = tls.recv(4096)
                assert req.startswith(b"HEAD / HTTP/")
                tls.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        def proxy():
            sock,_ = listener.accept()
            sock.settimeout(10)
            with (context.wrap_socket(sock,server_side=True) if secure else sock) as client:
                if secure:
                    assert client.recv(4096).startswith(b"CONNECT flow-check.example:443 ")
                    client.sendall(b"HTTP/1.1 200 Connection established\r\n\r\n")
                else:
                    hello = client.recv(2,socket.MSG_WAITALL)
                    client.recv(hello[1],socket.MSG_WAITALL)
                    client.sendall(b"\x05\x00")
                    head = client.recv(5,socket.MSG_WAITALL)
                    assert head[:4] == b"\x05\x01\x00\x03"
                    assert client.recv(head[4]+2,socket.MSG_WAITALL) == b"flow-check.example\x01\xbb"
                    client.sendall(b"\x05\x00\x00\x01\x7f\x00\x00\x01\x01\xbb")
                left,right = socket.socketpair()
                threading.Thread(target=origin,args=(right,),daemon=True).start()
                with left:
                    while True:
                        ready,_,_ = select.select([left,client],[],[],10)
                        if not ready:
                            return
                        for source in ready:
                            data = source.recv(65536)
                            if not data:
                                return
                            (left if source is client else client).sendall(data)
        threading.Thread(target=proxy,daemon=True).start()
        trust = ["--cacert","cert.pem"] + (["--proxy-cacert","cert.pem"] if secure else [])
        response = subprocess.check_output(["/usr/bin/curl",args[0],"--show-error"]+trust+args[1:],cwd=path,text=True)
        assert response == ("200|200" if secure else "000|200"),response
        print("HTTPS via "+("HTTPS CONNECT" if secure else "SOCKS5")+" OK",flush=True)


def run():
    root = Path(__file__).resolve().parents[1]
    routes = (root/"Routes.swift").read_text()
    site = (root/"SiteCheck.swift").read_text()
    src = SWIFT + "\nstruct SiteCheck {\n" + site[site.index("    static func domain"):site.index("    static func run")] + "}\n"
    src += routes[routes.index("struct SiteRoute:"):routes.index("private typealias RouteState")]
    engine = (root/"RelayEngine.swift").read_text()
    src += engine[engine.index("enum RelaySlot:"):engine.index("enum RelayPolicy")]
    src += engine[engine.index("final class RelayHTTP"):engine.index("func testRelayEngine")]
    src += routes[routes.index("@available(macOS 14,*)\n@MainActor final class RouteWindow"):routes.index("func testSiteRoute()")] + MAIN
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory)
        (path/"main.swift").write_text(src)
        subprocess.run(["xcrun","swiftc","-swift-version","5","-module-cache-path",str(root/".build/cache"),"main.swift","-o","test"],cwd=path,check=True)
        subprocess.run([str(path/"test"),"--policy"],cwd=path,timeout=10,check=True)
        (path/"test.cnf").write_text("[req]\ndistinguished_name=dn\nx509_extensions=ext\n[dn]\n[ext]\nsubjectAltName=DNS:flow-check.example,IP:127.0.0.1\nbasicConstraints=critical,CA:TRUE\n")
        subprocess.run(["openssl","req","-config","test.cnf","-x509","-newkey","rsa:2048","-nodes","-days","1","-subj","/CN=127.0.0.1","-keyout","key.pem","-out","cert.pem"],cwd=path,check=True,stderr=subprocess.DEVNULL)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(path/"cert.pem",path/"key.pem")
        success(path,context,True)
        success(path,context,False)
        socks,requests = server()
        secure,connections = server(context)
        for endpoint,events in ((socks,requests),(secure,connections)):
            result = subprocess.check_output([str(path/"test"),"--relay-probe",endpoint],cwd=path,timeout=15,text=True)
            print(result.strip(),flush=True)
            assert events, "Relay probe did not contact the configured local proxy"
            if endpoint == socks:
                assert b"flow-check.example\x01\xbb" in events,events
            else:
                assert "trust" in result,result
            events.clear()
        def test(a,b):
            out = subprocess.check_output([str(path/"test"),a,b],cwd=path,timeout=38,text=True)
            print(out.strip(), flush=True)
            return out
        with socket.socket() as closed:
            closed.bind(("127.0.0.1",0))
            missing = "socks5://127.0.0.1:"+str(closed.getsockname()[1])
            result = test(missing,socks)
            assert "Backup" in result and b"flow-check.example\x01\xbb" in requests, requests
        requests.clear()
        test(secure,socks)
        assert connections and all(x=="tls" for x in connections), connections
        assert not requests, "unexpected retry on certificate failure"
        print("WebKit route checks passed")


if __name__ == "__main__":
    run()
