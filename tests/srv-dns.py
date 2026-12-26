"""A name server for one test (tests/cluster-matrigram.sh), in the network of the container that asks it.

  srv-dns.py DOMAIN TARGET PORT [NAME...]

It answers the SRV records of a Matrix server, _matrix-fed._tcp.DOMAIN and _matrix._tcp.DOMAIN: TARGET at PORT. TARGET and
each NAME are asked of the network's own resolver; no other name exists, DOMAIN neither, so nothing is asked outside.
Every question is printed.
"""
import socket, struct, sys

domain, target, port, names = sys.argv[1], sys.argv[2], int(sys.argv[3]), set(sys.argv[2:3] + sys.argv[4:])


def upstream():
    """Docker's resolver, or with Podman the one at the gateway."""
    for line in open("/proc/net/route").read().splitlines()[1:]:
        f = line.split()
        if f[1] == "00000000":
            return [socket.inet_ntoa(struct.pack("<L", int(f[2], 16))), "127.0.0.11"]
    return ["127.0.0.11"]


def asked(data):
    labels, i = [], 12
    while data[i]:
        labels.append(data[i + 1:i + 1 + data[i]].decode("ascii", "replace"))
        i += 1 + data[i]
    return ".".join(labels).lower(), struct.unpack(">H", data[i + 1:i + 3])[0], data[12:i + 5]


def forwarded(data):
    for at in upstream():
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.settimeout(2)
            try:
                s.sendto(data, (at, 53))
                return s.recv(4096)
            except OSError:
                pass
    return None


def reply(data, question, answers=b"", n=0, code=0):
    return data[:2] + struct.pack(">HHHHH", 0x8180 | code, 1, n, 0, 0) + question + answers


s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", 53))
while True:
    data, who = s.recvfrom(4096)
    name, kind, question = asked(data)
    if name in ("_matrix-fed._tcp." + domain, "_matrix._tcp." + domain) and kind == 33:
        to = b"".join(bytes([len(p)]) + p.encode() for p in target.split(".")) + b"\0"
        out = reply(data, question, b"\xc0\x0c" + struct.pack(">HHIHHHH", 33, 1, 60, 6 + len(to), 0, 5, port) + to, 1)
    elif name in names:
        out = forwarded(data) or reply(data, question, code=2)
    else:
        out = reply(data, question, code=3)
    print("asked %s %d" % (name, kind), flush=True)
    s.sendto(out, who)
