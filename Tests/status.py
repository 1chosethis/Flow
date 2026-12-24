"""Offline response caps and redirect checks against loopback-only fixtures."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory
from subprocess import run
import threading

class Fixture(BaseHTTPRequestHandler):
    def log_message(self,*_):
        pass

    def do_GET(self):
        if self.path == "/ok":
            body = b'{"count":3,"failures":[0,1,0,2]}'
            self.send_response(200)
            self.send_header("Content-Length",str(len(body)))
        elif self.path == "/large":
            body = b"x"*16384
            self.send_response(200)
            self.send_header("Content-Length",str(len(body)))
        elif self.path == "/unknown":
            body = b"x"*16384
            self.send_response(200)  # No Content-Length; body must still be capped.
        elif self.path == "/redirect":
            body = b""
            self.send_response(302)
            self.send_header("Location","/ok")
        else:
            body = b""
            self.send_response(404)
        self.end_headers()
        try:
            self.wfile.write(body)
        except OSError:
            pass

def main():
    source = (Path(__file__).resolve().parents[1]/"Community.swift").read_text()
    helper = source[source.index("final class NoRedirect"):source.index("struct CommunityPanel")]
    fixture = r"""
import Foundation
""" + helper + r"""
@main struct Test {
    static func main() async {
        let base = CommandLine.arguments[1]
        func request(_ path:String) -> URLRequest { URLRequest(url:URL(string:base+path)!) }
        let ok = await BoundedStatusHTTP.read(request("/ok"),limit:8192)
        precondition(CommunityTotals.read(ok!)?.count == 3)
        let large = await BoundedStatusHTTP.read(request("/large"),limit:8192)
        let unknown = await BoundedStatusHTTP.read(request("/unknown"),limit:8192)
        let redirected = await BoundedStatusHTTP.read(request("/redirect"),limit:8192)
        precondition(large == nil && unknown == nil && redirected == nil)
        print("Bounded status body, missing length and denied redirect passed")
    }
}
"""
    with ThreadingHTTPServer(("127.0.0.1",0),Fixture) as server, TemporaryDirectory() as dir:
        path = Path(dir)
        (path/"Fixture.swift").write_text(fixture)
        run(["/usr/bin/swiftc","-parse-as-library","-module-cache-path",str(path/"modules"),str(path/"Fixture.swift"),"-o",str(path/"fixture")],check=True)
        threading.Thread(target=server.serve_forever,daemon=True).start()
        try:
            run([str(path/"fixture"),"http://127.0.0.1:"+str(server.server_port)],timeout=30,check=True)
        finally:
            server.shutdown()

if __name__ == "__main__":
    main()
