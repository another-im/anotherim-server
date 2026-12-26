#!/usr/bin/env python3
"""names.py ZONE NEXT: the DNS of tests/mail.sh, on UDP and TCP 53. ZONE has
lines NAME TYPE DATA (A, MX, TXT, SRV, PTR); a name of one label (compose's
service names) is asked of NEXT, the network's own; every other name there is
not, so that nothing is ever asked outside, and what was asked is printed:
WHO NAME. While the file `dead` lies beside
ZONE it stays silent, as a name server without the internet does, to everybody
but the addresses in that file, for all names but those of one label."""
import os, socket, socketserver, struct, sys, threading, time

ZONE, NEXT = sys.argv[1:3]
TYPES = {"A": 1, "PTR": 12, "MX": 15, "TXT": 16, "SRV": 33}


def wname(n):
    return b"".join(bytes([len(p)]) + p.encode() for p in n.rstrip(".").split(".")) + b"\0"


def rdata(t, v):
    if t == "A":
        return socket.inet_aton(v)
    if t == "PTR":
        return wname(v)
    if t == "MX":
        p, h = v.split()
        return struct.pack("!H", int(p)) + wname(h)
    if t == "SRV":
        p, w, o, h = v.split()
        return struct.pack("!HHH", int(p), int(w), int(o)) + wname(h)
    b = v.encode()
    return b"".join(bytes([len(b[i:i + 250])]) + b[i:i + 250] for i in range(0, len(b), 250))


def answer(d, who):
    i, labels = 12, []
    while d[i]:
        labels.append(d[i + 1:i + 1 + d[i]].decode("latin1").lower())
        i += d[i] + 1
    question, typ, name = d[12:i + 5], struct.unpack("!H", d[i + 1:i + 3])[0], ".".join(labels)
    if len(labels) == 1:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.settimeout(4)
        s.sendto(d, (NEXT, 53))
        return s.recv(4096)
    print(who, name, flush=True)
    dead = os.path.join(os.path.dirname(ZONE), "dead")
    if os.path.exists(dead) and who not in open(dead).read().split():
        return None
    have = [line.split(None, 2) for line in open(ZONE) if line.strip()]
    there = any(h[0] == name for h in have)
    out = [rdata(t, v.rstrip("\n")) for n, t, v in have if n == name and TYPES[t] == typ]
    head = d[:2] + struct.pack("!HHHHH", 0x8580 | (0 if there else 3), 1, len(out), 0, 0)
    return head + question + b"".join(b"\xc0\x0c" + struct.pack("!HHIH", typ, 1, 5, len(r)) + r for r in out)


class Udp(socketserver.BaseRequestHandler):
    def handle(self):
        d, s = self.request
        if (a := answer(d, self.client_address[0])) is None:
            return
        s.sendto(a if len(a) <= 1232 else a[:2] + b"\x87\x80" + a[4:12], self.client_address)


class Tcp(socketserver.StreamRequestHandler):
    def handle(self):
        while len(n := self.rfile.read(2)) == 2:
            if (a := answer(self.rfile.read(struct.unpack("!H", n)[0]), self.client_address[0])) is None:
                return time.sleep(30)
            self.wfile.write(struct.pack("!H", len(a)) + a)


socketserver.ThreadingUDPServer.allow_reuse_address = socketserver.ThreadingTCPServer.allow_reuse_address = True
threading.Thread(target=socketserver.ThreadingUDPServer(("", 53), Udp).serve_forever, daemon=True).start()
socketserver.ThreadingTCPServer(("", 53), Tcp).serve_forever()
