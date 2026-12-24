"""Loopback fixtures by default; --live is explicit opt-in to public DoH.
No registration, macOS DNS changes, or installed Flow helper is used."""
import argparse
from ipaddress import ip_address
from pathlib import Path
from subprocess import Popen, PIPE, run
import socket
import struct
import time


def wire_query(id, host, rtype=1, edns=False):
    name = b"".join(bytes([len(label)])+label.encode("ascii") for label in host.split("."))+b"\0"
    body = struct.pack("!6H", id, 0x100, 1, 0, 0, int(edns))+name+struct.pack("!HH", rtype, 1)
    return body + (b"\0"+struct.pack("!HHIH", 41, 4096, 0x8000, 0) if edns else b"")


def frame(body):
    return struct.pack("!H", len(body))+body


def read_exact(sock, n):
    data = b""
    while len(data) < n:
        part = sock.recv(n-len(data))
        if not part:
            raise EOFError("premature DNS TCP close")
        data += part
    return data


def read_frame(sock):
    return read_exact(sock, struct.unpack("!H", read_exact(sock, 2))[0])


def wire_name(data, start):
    labels, seen = [], set()
    pos, end = start, None
    while True:
        assert pos not in seen and pos < len(data)
        seen.add(pos)
        size = data[pos]
        if size == 0:
            return ".".join(labels), end if end is not None else pos+1
        if size >= 192:
            if end is None:
                end = pos+2
            pos = (size-192)*256+data[pos+1]
        else:
            assert size <= 63 and pos+1+size <= len(data)
            labels.append(data[pos+1:pos+1+size].decode("ascii").lower())
            pos += 1+size


def answer_records(query, response):
    reqid = struct.unpack_from("!H", query)[0]
    id, flags, questions, answers, authority, additional = struct.unpack_from("!6H", response)
    assert reqid == id and questions == 1 and flags & 0x8000 and not flags & 15
    _, qname_end = wire_name(response, 12)
    pos = qname_end+4
    # Use byte equality, not just case-insensitive comparison, for the
    # returned client question.
    assert response[12:pos] == query[12:pos]
    result = []
    for i in range(answers+authority+additional):
        owner, pos = wire_name(response, pos)
        rtype, klass, ttl, length = struct.unpack_from("!HHIH", response, pos)
        pos += 10
        rdata = response[pos:pos+length]
        assert len(rdata) == length
        if i < answers:
            if rtype == 5:
                value, end = wire_name(response, pos)
                assert end == pos+length
            elif rtype in (1, 28):
                value = str(ip_address(rdata))
            else:
                value = rdata
            assert klass == 1 and ttl == 60
            result.append((owner, rtype, value))
        if rtype == 41:
            assert i >= answers+authority and owner == "" and 512 <= klass <= 1232 and ttl & 0x8000
        pos += length
    assert pos == len(response)
    return flags, additional, result


def wire_checks(port):
    address = ("127.0.0.1", int(port))
    def udp(query):
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.settimeout(3)
            sock.sendto(query, address)
            return sock.recv(65535)

    queries = [wire_query(i+10, "WwW.ApPlE.CoM", t, True) for i,t in enumerate([1,28,65])]
    types = (1, 28, 65)
    expected = ("203.0.113.9", "2001:db8::9", bytes([0,1,0,0,1,0,3,2,104,50]))
    aliases = [("www.apple.com",5,"edge1.cdn.example"),
               ("edge1.cdn.example",5,"edge2.cdn.example"),
               ("edge2.cdn.example",5,"edge3.cdn.example")]
    for query, rtype, result in zip(queries,types,expected):
        flags, options, answers = answer_records(query, udp(query))
        assert not flags & 512 and options == 1 and answers == aliases+[("edge3.cdn.example",rtype,result)]
    # Pipeline two distinct IDs, then reuse the same connected stream.
    with socket.create_connection(address, timeout=3) as stream:
        stream.sendall(frame(queries[0])+frame(queries[1]))
        for query, rtype, result in zip(queries[:2],types[:2],expected[:2]):
            flags, options, answers = answer_records(query, read_frame(stream))
            assert not flags & 512 and options == 1 and answers == aliases+[("edge3.cdn.example",rtype,result)]
        stream.sendall(frame(queries[2]))
        flags, options, answers = answer_records(queries[2], read_frame(stream))
        assert not flags & 512 and options == 1 and answers == aliases+[("edge3.cdn.example",65,expected[2])]
        # UDP TC -> same TCP session returns full oversized answer, including OPT.
        big = wire_query(99, "www.apple.com", 16, True)
        small = udp(big)
        flags, options, answers = answer_records(big, small)
        assert flags & 512 and options == 1 and not answers and len(small) <= 1232
        stream.sendall(frame(big))
        full = read_frame(stream)
        flags, options, answers = answer_records(big, full)
        assert not flags & 512 and options == 1 and len(full) > 1232
        assert answers[:3] == aliases and answers[-1][:2] == ("edge3.cdn.example",16)
        assert len(answers[-1][2]) == 1407
        classic = wire_query(98, "www.apple.com", 16)
        small = udp(classic)
        flags, options, answers = answer_records(classic, small)
        assert flags & 512 and options == 0 and not answers and len(small) <= 512
        stream.sendall(frame(classic))
        full = read_frame(stream)
        flags, options, answers = answer_records(classic, full)
        assert not flags & 512 and options == 0 and len(full) > 512 and len(answers) == 4

    # Do not forward explicitly out-of-scope CNAME followups. The original
    # response preserved the chain, but other zones still belong to macOS.
    refused = udp(wire_query(100, "edge3.cdn.example", 1, True))
    assert refused[3] & 15 == 5 and refused[11] == 1
    marker = udp(wire_query(101, "health.flow-shield.test", 1, True))
    assert marker[3] & 15 == 0 and marker[7] == 1 and marker[11] == 1
    # A TCP peer that sends no frame must be released promptly.
    with socket.create_connection(address, timeout=4) as idle:
        idle.settimeout(4)
        assert idle.recv(1) == b""
    # The stream supports multiple messages but not unbounded occupancy.
    with socket.create_connection(address, timeout=3) as bounded:
        for id in range(110,118):
            query = wire_query(id, "health.flow-shield.test")
            bounded.sendall(frame(query))
            response = read_frame(bounded)
            assert struct.unpack_from("!H", response)[0] == id
        try:
            bounded.sendall(frame(wire_query(118, "health.flow-shield.test")))
            read_frame(bounded)
        except (EOFError, ConnectionResetError, BrokenPipeError):
            pass
        else:
            raise AssertionError("unbounded TCP session")
    print("CNAME/A/AAAA/HTTPS wire, EDNS, persistent/pipelined TCP and UDP TC→TCP passed", flush=True)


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
                wire_checks(port)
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
                    assert str(lookup("github.com")) == "127.42.19.9"
                    print("offline marker and protected UDP responsive while TCP slots occupied", flush=True)
                finally:
                    for peer in peers:
                        peer.close()
        finally:
            process.terminate()
