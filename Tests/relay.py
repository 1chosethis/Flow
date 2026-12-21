"""Opt-in integration check. No registration or changes to macOS DNS."""
from ipaddress import ip_address
from pathlib import Path
from subprocess import Popen, PIPE, run
import sys

binary = Path(sys.argv[1] if len(sys.argv) > 1 else "build/Flow.app") / "Contents/MacOS/FlowDNS"
for mode in ["--test-local", "--test-backup"]:
    with Popen([str(binary), mode], stdout=PIPE, text=True) as process:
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
                assert lookup("github.com", tcp).is_global
                provider = str(lookup("after.flow-shield.test",tcp))
                assert provider in ["127.42.19.1", "127.42.19.2", "127.42.19.3"]
                if mode == "--test-backup":
                    assert provider != "127.42.19.1"
                print(mode, "tcp" if tcp else "udp", provider, flush=True)
        finally:
            process.terminate()
