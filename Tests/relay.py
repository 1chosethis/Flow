"""Loopback fixtures by default; --live is explicit opt-in to public DoH.
No registration, macOS DNS changes, or installed Flow helper is used."""
import argparse
from ipaddress import ip_address
from pathlib import Path
from subprocess import Popen, PIPE, run
import socket
import time

parser = argparse.ArgumentParser()
parser.add_argument("app", nargs="?", default="build/Flow.app")
parser.add_argument("--binary", help="A freshly built helper in a private test directory")
parser.add_argument("--live", action="store_true", help="Opt-in to public provider requests")
args = parser.parse_args()
binary = Path(args.binary) if args.binary else Path(args.app) / "Contents/MacOS/FlowDNS"

for mode in (["--test-local", "--test-backup"] if args.live else ["--test-offline"]):
    with Popen([str(binary.resolve()), mode], stdout=PIPE, text=True) as process:
        try:
            port = process.stdout.readline().strip()
            assert port.isdigit()

            def lookup(host, tcp=False):
                result = run(["/usr/bin/dig", "@127.0.0.1", "-p", port, host, "A", "+short",
                              "+tries=1", "+time=8", "+tcp" if tcp else "+notcp"],
                             check=True, capture_output=True, text=True, timeout=10)
                return ip_address(result.stdout.strip().splitlines()[-1])

            assert str(lookup("start.flow-shield.test")) == "127.42.19.5"
            for tcp in [False, True]:
                address = lookup("github.com", tcp)
                provider = str(lookup("after.flow-shield.test", tcp))
                if args.live:
                    assert address.is_global
                    assert provider in ["127.42.19.1", "127.42.19.2", "127.42.19.3"]
                    if mode == "--test-backup":
                        assert provider != "127.42.19.1"
                else:
                    assert str(address) == "127.42.19.9"
                    assert provider == "127.42.19.2"
                print(mode, "tcp" if tcp else "udp", provider, flush=True)
            if not args.live:
                peers = []
                try:
                    for _ in range(12):
                        peers.append(socket.create_connection(("127.0.0.1", int(port)), timeout=1))
                    # Slow local peers occupy the stream workers. The marker
                    # remains independent of the worker pool.
                    time.sleep(0.08)
                    start = time.monotonic()
                    assert str(lookup("load.flow-shield.test")) == "127.42.19.2"
                    assert time.monotonic() - start < 0.9
                    print("offline marker responsive while TCP slots occupied", flush=True)
                finally:
                    for peer in peers:
                        peer.close()
        finally:
            process.terminate()
