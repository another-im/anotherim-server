#!/usr/bin/env python3
"""What a stranger, and what a person in a call, gets of LiveKit (tests/livekit.sh), with nothing but the standard library.

  token KEY SECRET ROOM SECONDS     a token for ROOM, good for SECONDS (negative: one that is over)
  door HOST [TOKEN]                 the answer of http://HOST:7880/rtc/validate: its status
  turn HOST KEY SECRET PEER...      TURN on HOST:3479 as somebody in a call: a relay, then for each PEER whether it may be
                                    talked to through it: `PEER open` or `PEER refused CODE`
  heard SECONDS NET                 in the network namespace of LiveKit, as root: every address outside NET it sends
                                    a packet to, and every name it asks for; `nothing` when there is none
"""
import base64, hashlib, hmac, ipaddress, json, os, socket, struct, sys, time, urllib.error, urllib.request
b64 = lambda b: base64.urlsafe_b64encode(b).rstrip(b"=")


def token(key, secret, room, seconds):
    now = int(time.time())
    p = {"iss": key, "sub": "somebody", "nbf": now - 3600, "exp": now + int(seconds), "video": {"roomJoin": True, "room": room}}
    h = b64(b'{"alg":"HS256","typ":"JWT"}') + b"." + b64(json.dumps(p).encode())
    return (h + b"." + b64(hmac.new(secret.encode(), h, hashlib.sha256).digest())).decode()


def door(host, tok=""):
    try:
        with urllib.request.urlopen("http://%s:7880/rtc/validate%s" % (host, "?access_token=" + tok if tok else ""), timeout=8) as a: return a.status
    except urllib.error.HTTPError as e: return e.code


def base62(src):
    """github.com/jxskiss/base62, which is no usual base 62: six bits a letter from the end, five where they begin with 1111."""
    abc = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
    n, pos, out = int.from_bytes(src, "big"), len(src) * 8, ""
    end = pos
    while True:
        at = max(pos - 6, 0)
        b = (n >> (end - pos)) & ((1 << (pos - at)) - 1)
        if b & 0x1E == 0x1E:
            if at > 0 or b > 0x1F: at += 1
            b &= 0x1F
        out += abc[b]; pos = at
        if pos <= 0: return out


class Turn:
    def __init__(self, host, key, secret):
        exp, who = int(time.time()) + 300, "PA_test"
        self.user = base62(("%s|%s|%d" % (key, who, exp)).encode())
        self.pw = base62(hashlib.sha256(("%s|%s|%d" % (secret, who, exp)).encode()).digest())
        self.s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); self.s.settimeout(3); self.at = (host, 3479); self.realm = self.nonce = b""

    def ask(self, method, attrs, sign=True):
        tid = os.urandom(12)
        if sign: attrs = attrs + [(0x0006, self.user.encode()), (0x0014, self.realm), (0x0015, self.nonce)]
        body = b"".join(struct.pack("!HH", t, len(v)) + v + b"\0" * (-len(v) % 4) for t, v in attrs)
        if sign:
            k = hashlib.md5(b":".join((self.user.encode(), self.realm, self.pw.encode()))).digest()
            head = struct.pack("!HHI", method, len(body) + 24, 0x2112A442) + tid
            body += struct.pack("!HH", 0x0008, 20) + hmac.new(k, head + body, hashlib.sha1).digest()
        for _ in range(3):
            self.s.sendto(struct.pack("!HHI", method, len(body), 0x2112A442) + tid + body, self.at)
            try: d = self.s.recv(2048)
            except socket.timeout: continue
            a, i = {}, 20
            while i + 4 <= len(d):
                t, l = struct.unpack("!HH", d[i:i + 4]); a[t] = d[i + 4:i + 4 + l]; i += 4 + l + (-l % 4)
            code = a[9][2] * 100 + a[9][3] if 9 in a else 0
            return struct.unpack("!H", d[:2])[0], code, a
        return 0, 0, {}

    def allocate(self):
        udp = [(0x0019, b"\x11\0\0\0")]
        _, _, a = self.ask(0x0003, udp, sign=False)
        self.realm, self.nonce = a.get(0x14, b""), a.get(0x15, b"")
        return self.ask(0x0003, udp)

    def peer(self, ip):
        x = struct.pack("!I", int(ipaddress.ip_address(ip)) ^ 0x2112A442)
        kind, code, _ = self.ask(0x0008, [(0x0012, struct.pack("!BBH", 0, 1, 50000 ^ 0x2112) + x)])
        return "open" if kind == 0x0108 else "refused %s" % (code or "without an answer")


def heard(seconds, net):
    net = ipaddress.ip_network(net); s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(3)); s.settimeout(1)
    end, out = time.time() + float(seconds), {}
    while time.time() < end:
        try: d, (_, _, way, _, _) = s.recvfrom(4096)
        except socket.timeout: continue
        if way != 4 or d[12:14] != b"\x08\0": continue      # (what this side sends, IPv4)
        ip = d[14:]; to = ipaddress.ip_address(ip[16:20]); hl = (ip[0] & 15) * 4
        dns = ip[9] == 17 and struct.unpack("!H", ip[hl + 2:hl + 4])[0] == 53
        if dns:
            q, i, name = ip[hl + 8 + 12:], 0, []
            while i < len(q) and q[i]: name.append(q[i + 1:i + 1 + q[i]].decode("latin1")); i += 1 + q[i]
            out["asks for " + ".".join(name)] = 1
        elif to not in net and not to.is_multicast and not to.is_loopback: out["sends to %s" % to] = 1
    print("\n".join(sorted(out)) or "nothing")


if __name__ == "__main__":
    c, a = sys.argv[1], sys.argv[2:]
    if c == "token": print(token(*a))
    elif c == "door": print(door(*a))
    elif c == "heard": heard(*a)
    elif c == "turn":
        t = Turn(*a[:3]); kind, code, _ = t.allocate()
        if kind != 0x0103: sys.exit("no relay: %s" % (code or "no answer"))
        for p in a[3:]: print(p, t.peer(p))
    else: sys.exit(__doc__)
