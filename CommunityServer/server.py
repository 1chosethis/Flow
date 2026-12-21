"""Optional Flow pilot server. Loopback only. No disk state or access logs."""
import ipaddress
import json
import time
from http.server import BaseHTTPRequestHandler, HTTPServer


class Reports:
    def __init__(self):
        self.rows = {}

    def summary(self, peer, flags=None, now=None):
        now = time.monotonic() if now is None else now
        self.rows = {key: row for key, row in self.rows.items() if now - row[0] < 900}
        if flags is not None:
            if len(flags) != 4 or not set(flags) <= set(b"01"):
                raise ValueError
            # Only a process-local hash of the source. A shared IP counts once.
            key = hash(ipaddress.ip_address(peer).packed.hex())
            if len(self.rows) >= 10000 and key not in self.rows:
                raise OverflowError
            self.rows[key] = now, flags
        if len(self.rows) < 3:
            return {"count": 0, "failures": [0]*4}
        return {"count": len(self.rows),
                "failures": [sum(row[1][i] == 49 for row in self.rows.values()) for i in range(4)]}


class Handler(BaseHTTPRequestHandler):
    timeout = 3

    def log_message(self, *args):
        pass

    def do_GET(self):
        self.respond(False)

    def do_POST(self):
        self.respond(True)

    def respond(self, submit):
        if self.path != "/v1/summary":
            return self.send_error(404)
        if self.headers.get("Transfer-Encoding") or self.headers.get_all("Content-Length", []) != (["4"] if submit else []):
            return self.send_error(400)
        peer = self.client_address[0]
        if self.server.trusted_proxy:
            peer = self.headers.get("X-Real-IP", "")
        try:
            ipaddress.ip_address(peer)
            flags = self.rfile.read(4) if submit else None
            result = self.server.reports.summary(peer, flags)
        except ValueError:
            return self.send_error(400)
        except OverflowError:
            return self.send_error(503)
        body = json.dumps(result).encode("ascii")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def make_server(port, trusted_proxy=False):
    server = HTTPServer(("127.0.0.1", port), Handler)
    server.trusted_proxy = trusted_proxy
    server.reports = Reports()
    return server


if __name__ == "__main__":
    import argparse
    args = argparse.ArgumentParser()
    args.add_argument("--trusted-proxy", action="store_true")
    with make_server(8787, args.parse_args().trusted_proxy) as service:
        service.serve_forever()
