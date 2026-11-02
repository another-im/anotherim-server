#!/usr/bin/env python3
"""The SIP client of the live tests (module-deb.sh), with nothing but the
standard library: SIP over TCP, RFC 2617 digest (MD5, qop auth).

  sip-client.py register HOST PORT USER DOMAIN PASSWORD
      a REGISTER of USER@DOMAIN without credentials, then, when challenged,
      once more with an Authorization made from PASSWORD for the challenge's
      realm. Prints `challenge: <status> realm=<realm>` and
      `register: <status>` (a REGISTER not challenged prints only
      `register: <status>`).
"""
import hashlib
import re
import socket
import sys
import uuid


def md5(s):
    return hashlib.md5(s.encode()).hexdigest()


def read_response(sock):
    data = b""
    while b"\r\n\r\n" not in data:
        chunk = sock.recv(4096)
        if not chunk:
            break
        data += chunk
    head = data.split(b"\r\n\r\n", 1)[0].decode()
    lines = head.split("\r\n")
    status = int(lines[0].split()[1])
    headers = {}
    for line in lines[1:]:
        name, _, value = line.partition(":")
        headers.setdefault(name.strip().lower(), value.strip())
    return status, headers


def register(host, port, user, domain, password):
    uri = "sip:" + domain
    aor = "sip:%s@%s" % (user, domain)
    call_id = uuid.uuid4().hex
    sock = socket.create_connection((host, int(port)), timeout=10)
    addr, lport = sock.getsockname()[:2]
    local = "%s:%d" % ("[%s]" % addr if ":" in addr else addr, lport)

    def send(cseq, extra):
        msg = ("REGISTER %s SIP/2.0\r\n"
               "Via: SIP/2.0/TCP %s;branch=z9hG4bK%s\r\n"
               "Max-Forwards: 70\r\n"
               "From: <%s>;tag=%s\r\n"
               "To: <%s>\r\n"
               "Call-ID: %s\r\n"
               "CSeq: %d REGISTER\r\n"
               "Contact: <sip:%s@%s;transport=tcp>\r\n"
               "Expires: 600\r\n"
               "%s"
               "Content-Length: 0\r\n\r\n") % (
                   uri, local, uuid.uuid4().hex, aor, uuid.uuid4().hex[:8], aor,
                   call_id, cseq, user, local, extra)
        sock.sendall(msg.encode())
        return read_response(sock)

    status, headers = send(1, "")
    if status != 401:
        print("register: %d" % status)
        return
    challenge = headers.get("www-authenticate", "")
    params = dict(re.findall(r'(\w+)="?([^",]*)"?', challenge))
    realm, nonce = params.get("realm", ""), params.get("nonce", "")
    print("challenge: %d realm=%s" % (status, realm))
    cnonce, nc = uuid.uuid4().hex[:16], "00000001"
    ha1 = md5("%s:%s:%s" % (user, realm, password))
    ha2 = md5("REGISTER:%s" % uri)
    response = md5(":".join([ha1, nonce, nc, cnonce, "auth", ha2]))
    auth = ('Authorization: Digest username="%s", realm="%s", nonce="%s", '
            'uri="%s", response="%s", algorithm=MD5, qop=auth, nc=%s, '
            'cnonce="%s"\r\n') % (user, realm, nonce, uri, response, nc, cnonce)
    status, _ = send(2, auth)
    print("register: %d" % status)


if __name__ == "__main__":
    if len(sys.argv) == 7 and sys.argv[1] == "register":
        register(*sys.argv[2:])
    else:
        sys.exit(__doc__)
