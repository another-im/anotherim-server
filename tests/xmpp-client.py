#!/usr/bin/env python3
"""A test client for anotherim-server with nothing but the standard library.

Direct TLS (the c2s port 5223; the certificate is not checked, the test's is
self-signed), SASL SCRAM-SHA-256 without channel binding (the server offers
no PLAIN), a resource bound, carbons (XEP-0280) enabled and available
presence sent, as a client that wants every copy would.

  xmpp-client.py recv HOST PORT JID PASSWORD RESOURCES SECONDS
      log in once per resource (comma-separated), then print every <message>
      each session receives for SECONDS, one line per stanza:
        <resource> <kind> from=<from> type=<type> body=<body>
      where kind is `direct`, `received` or `sent` (a carbon, unwrapped).
      Prints `ready` once every session is up.

  xmpp-client.py send HOST PORT JID PASSWORD RESOURCE TO TYPE BODY
      log in as RESOURCE and send one message, then wait a second so it is
      routed before the stream closes. Prints `sent`.

  xmpp-client.py push HOST PORT JID PASSWORD RESOURCE CONTACT NAME PUSHJID NODE FIELD=VALUE...
      log in as RESOURCE, put CONTACT in the roster as NAME, enable push
      (XEP-0357) at PUSHJID/NODE with the FIELD=VALUE publish-options, and
      close the stream. Prints `enabled`.

  xmpp-client.py login HOST PORT JID PASSWORD NEWPASSWORD
      SASL2 (XEP-0388): SCRAM-SHA-256 asking for a FAST token (XEP-0484),
      a login with the token, a password change (XEP-0077) from that
      session and then from a password session, and which credentials
      work after it. Prints one `<what>: <outcome>` line per step.

  xmpp-client.py services HOST PORT JID PASSWORD
      what the account is offered: the domain's disco#items, the hosts of
      the STUN/TURN services (XEP-0215), the number of ad-hoc commands on
      the domain. One `<what>: <values>` line each.
"""

import base64, hashlib, hmac, os, socket, ssl, sys, threading, time, uuid
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape, quoteattr

NS_CLIENT = "jabber:client"
NS_SASL = "urn:ietf:params:xml:ns:xmpp-sasl"
NS_SASL2 = "urn:xmpp:sasl:2"
NS_FAST = "urn:xmpp:fast:0"
NS_BIND2 = "urn:xmpp:bind:0"
NS_CARBONS = "urn:xmpp:carbons:2"
NS_FORWARD = "urn:xmpp:forward:0"


def q(ns, tag):
    return "{%s}%s" % (ns, tag)


class Stream:
    """One XML stream: write strings, read top-level elements one at a time."""

    def __init__(self, host, port, domain, from_=None):
        ctx = ssl.create_default_context()
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
        raw = socket.create_connection((host, port), timeout=30)
        self.sock = ctx.wrap_socket(raw, server_hostname=domain)
        self.domain = domain
        self.from_ = from_
        self.open()

    def open(self):
        self.parser = ET.XMLPullParser(events=("start", "end"))
        self.depth = 0
        self.pending = []
        self.write("<?xml version='1.0'?><stream:stream xmlns='jabber:client' "
                   "xmlns:stream='http://etherx.jabber.org/streams' version='1.0' "
                   "to=%s%s>" % (quoteattr(self.domain), " from=%s" % quoteattr(self.from_) if self.from_ else ""))

    def write(self, data):
        self.sock.sendall(data.encode())

    def read(self, timeout=30):
        """The next top-level element of the stream, or None on timeout."""
        deadline = time.time() + timeout
        while not self.pending:
            left = deadline - time.time()
            if left <= 0:
                return None
            self.sock.settimeout(left)
            try:
                data = self.sock.recv(65536)
            except (socket.timeout, TimeoutError):
                return None
            if not data:
                raise EOFError("stream closed by the server")
            self.parser.feed(data)
            for event, el in self.parser.read_events():
                if event == "start":
                    self.depth += 1
                else:
                    self.depth -= 1
                    if self.depth == 1:
                        self.pending.append(el)
        return self.pending.pop(0)

    def expect(self, tag):
        el = self.read()
        if el is None or el.tag != tag:
            raise RuntimeError("expected %s, got %s" % (tag, None if el is None else ET.tostring(el)))
        return el

    def close(self):
        try:
            self.write("</stream:stream>")
            self.sock.close()
        except OSError:
            pass


class Scram:
    """SCRAM-SHA-256 without channel binding, the client's side."""

    def __init__(self, user, password):
        self.password = password
        self.nonce = base64.b64encode(os.urandom(18)).decode()
        self.bare = "n=%s,r=%s" % (user.replace("=", "=3D").replace(",", "=2C"), self.nonce)
        self.first = "n,," + self.bare

    def final(self, server_first):
        attrs = dict(kv.split("=", 1) for kv in server_first.split(","))
        if not attrs["r"].startswith(self.nonce):
            raise RuntimeError("SCRAM: the server's nonce does not extend ours")
        salted = hashlib.pbkdf2_hmac("sha256", self.password.encode(), base64.b64decode(attrs["s"]), int(attrs["i"]))
        client_key = hmac.new(salted, b"Client Key", hashlib.sha256).digest()
        stored_key = hashlib.sha256(client_key).digest()
        without_proof = "c=%s,r=%s" % (base64.b64encode(b"n,,").decode(), attrs["r"])
        auth_message = ",".join([self.bare, server_first, without_proof]).encode()
        signature = hmac.new(stored_key, auth_message, hashlib.sha256).digest()
        proof = bytes(a ^ b for a, b in zip(client_key, signature))
        return without_proof + ",p=" + base64.b64encode(proof).decode()


def b64(s):
    return base64.b64encode(s if isinstance(s, bytes) else s.encode()).decode()


def scram_sha256(stream, user, password):
    scram = Scram(user, password)
    stream.write("<auth xmlns='%s' mechanism='SCRAM-SHA-256'>%s</auth>" % (NS_SASL, b64(scram.first)))
    ch = stream.read()
    if ch is None or ch.tag != q(NS_SASL, "challenge"):
        raise RuntimeError("SCRAM: no challenge: %s" % (None if ch is None else ET.tostring(ch)))
    final = scram.final(base64.b64decode(ch.text or "").decode())
    stream.write("<response xmlns='%s'>%s</response>" % (NS_SASL, b64(final)))
    ok = stream.read()
    if ok is None or ok.tag != q(NS_SASL, "success"):
        raise RuntimeError("SCRAM refused: %s" % (None if ok is None else ET.tostring(ok)))


class Refused(Exception):
    pass


def sasl2(host, port, jid, mechanism, initial, respond, inline, user_agent):
    """One SASL2 authentication with Bind 2 inline; returns (stream,
    <success/>), or raises Refused with the <failure/>'s condition."""
    domain = jid.split("@", 1)[1]
    # ejabberd offers SASL2 to a stream that says whose it is
    s = Stream(host, port, domain, jid)
    s.expect("{http://etherx.jabber.org/streams}features")
    s.write("<authenticate xmlns='%s' mechanism='%s'><initial-response>%s</initial-response>"
            "<user-agent id='%s'><software>xmpp-client.py</software></user-agent>%s"
            "<bind xmlns='%s'><tag>test</tag></bind></authenticate>"
            % (NS_SASL2, mechanism, b64(initial), user_agent, inline, NS_BIND2))
    while True:
        el = s.read()
        if el is None:
            raise RuntimeError("SASL2: no answer")
        if el.tag == q(NS_SASL2, "challenge"):
            s.write("<response xmlns='%s'>%s</response>"
                    % (NS_SASL2, b64(respond(base64.b64decode(el.text or "").decode()))))
        elif el.tag == q(NS_SASL2, "success"):
            return s, el
        else:
            s.close()
            raise Refused(" ".join(c.tag.split("}")[1] for c in el if not c.tag.endswith("}text")) or ET.tostring(el).decode())


def sasl2_password(host, port, jid, password, user_agent, want_token=False):
    scram = Scram(jid.split("@", 1)[0], password)
    inline = "<request-token xmlns='%s' mechanism='HT-SHA-256-NONE'/>" % NS_FAST if want_token else ""
    return sasl2(host, port, jid, "SCRAM-SHA-256", scram.first, scram.final, inline, user_agent)


def sasl2_token(host, port, jid, token, user_agent):
    """HT-SHA-256-NONE: the user, NUL, HMAC-SHA-256 of "Initiator" keyed with
    the token."""
    user = jid.split("@", 1)[0]
    initial = user.encode() + b"\0" + hmac.new(token.encode(), b"Initiator", hashlib.sha256).digest()
    return sasl2(host, port, jid, "HT-SHA-256-NONE", initial, None, "<fast xmlns='%s'/>" % NS_FAST, user_agent)


def ask(s, payload, id_, type_="get", to=""):
    """Sends an IQ and returns its answer."""
    s.write("<iq type='%s' id='%s'%s>%s</iq>" % (type_, id_, " to=%s" % quoteattr(to) if to else "", payload))
    while True:
        el = s.read()
        if el is None:
            raise RuntimeError("no answer to %s" % id_)
        if el.tag == q(NS_CLIENT, "iq") and el.get("id") == id_:
            return el


def outcome(iq):
    """`result`, or `error <condition>`."""
    if iq.get("type") == "result":
        return "result"
    stanzas = "{urn:ietf:params:xml:ns:xmpp-stanzas}"
    err = iq.find(q(NS_CLIENT, "error"))
    return "error " + " ".join(c.tag[len(stanzas):] for c in err
                               if c.tag.startswith(stanzas) and c.tag != stanzas + "text")


def login(host, port, jid, password, resource):
    user, domain = jid.split("@", 1)
    s = Stream(host, port, domain)
    feats = s.expect("{http://etherx.jabber.org/streams}features")
    mechs = [m.text for m in feats.iter(q(NS_SASL, "mechanism"))]
    if "SCRAM-SHA-256" not in mechs:
        raise RuntimeError("no SCRAM-SHA-256 offered: %s" % mechs)
    scram_sha256(s, user, password)
    s.open()
    s.expect("{http://etherx.jabber.org/streams}features")
    s.write("<iq type='set' id='bind'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'>"
            "<resource>%s</resource></bind></iq>" % escape(resource))
    iq = s.expect(q(NS_CLIENT, "iq"))
    if iq.get("type") != "result":
        raise RuntimeError("bind refused: %s" % ET.tostring(iq))
    s.write("<iq type='set' id='carbons'><enable xmlns='%s'/></iq>" % NS_CARBONS)
    iq = s.expect(q(NS_CLIENT, "iq"))
    if iq.get("type") != "result":
        raise RuntimeError("carbons refused: %s" % ET.tostring(iq))
    s.write("<presence/>")
    return s


def describe(resource, el):
    """One line for a received <message/>, a carbon unwrapped."""
    kind = "direct"
    msg = el
    for k in ("received", "sent"):
        c = el.find(q(NS_CARBONS, k))
        if c is not None:
            fwd = c.find(q(NS_FORWARD, "forwarded"))
            inner = fwd.find(q(NS_CLIENT, "message")) if fwd is not None else None
            if inner is not None:
                kind, msg = k, inner
    body = msg.find(q(NS_CLIENT, "body"))
    return "%s %s from=%s type=%s body=%s" % (
        resource, kind, msg.get("from", ""), msg.get("type", "normal"),
        (body.text or "").replace("\n", " ") if body is not None else "")


def recv(host, port, jid, password, resources, seconds):
    sessions = [(r, login(host, port, jid, password, r)) for r in resources.split(",")]
    print("ready", flush=True)
    lock = threading.Lock()
    deadline = time.time() + float(seconds)

    def pump(resource, s):
        while True:
            left = deadline - time.time()
            if left <= 0:
                return
            el = s.read(timeout=left)
            if el is not None and el.tag == q(NS_CLIENT, "message"):
                with lock:
                    print(describe(resource, el), flush=True)

    threads = [threading.Thread(target=pump, args=sr) for sr in sessions]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    for _, s in sessions:
        s.close()


def send(host, port, jid, password, resource, to, type_, body):
    s = login(host, port, jid, password, resource)
    s.write("<message to=%s type=%s id=%s><body>%s</body></message>"
            % (quoteattr(to), quoteattr(type_), quoteattr("t%d" % time.time_ns()), escape(body)))
    time.sleep(1)
    s.close()
    print("sent", flush=True)


def push(host, port, jid, password, resource, contact, name, push_jid, node, *fields):
    s = login(host, port, jid, password, resource)
    s.write("<iq type='set' id='roster'><query xmlns='jabber:iq:roster'><item jid=%s name=%s/></query></iq>"
            % (quoteattr(contact), quoteattr(name)))
    form = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(k), escape(v))
                   for k, v in (f.split("=", 1) for f in fields))
    s.write("<iq type='set' id='push'><enable xmlns='urn:xmpp:push:0' jid=%s node=%s>"
            "<x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'>"
            "<value>http://jabber.org/protocol/pubsub#publish-options</value></field>%s</x></enable></iq>"
            % (quoteattr(push_jid), quoteattr(node), form))
    while True:
        el = s.read()
        if el is None:
            raise RuntimeError("the stream ended before the enable was answered")
        if el.tag == q(NS_CLIENT, "iq") and el.get("id") == "push":
            if el.get("type") != "result":
                raise RuntimeError("enable refused: %s" % ET.tostring(el))
            break
    s.close()
    print("enabled", flush=True)


def login_steps(host, port, jid, password, new_password):
    user, domain = jid.split("@", 1)
    agent = str(uuid.uuid4())
    change = lambda s, pw, id_: outcome(ask(s, "<query xmlns='jabber:iq:register'><username>%s</username>"
                                           "<password>%s</password></query>" % (escape(user), escape(pw)),
                                           id_, "set", domain))

    def attempt(what, f):
        try:
            s, _ = f()
            s.close()
            print("%s: accepted" % what, flush=True)
        except Refused as e:
            print("%s: refused %s" % (what, e), flush=True)

    s, ok = sasl2_password(host, port, jid, password, agent, want_token=True)
    token = ok.find(q(NS_FAST, "token"))
    print("token: %s" % ("given" if token is not None and token.get("token") else "none"), flush=True)
    s.close()
    token = token.get("token")
    s, ok = sasl2_token(host, port, jid, token, agent)
    print("token login: %s" % ("bound" if ok.find(q(NS_BIND2, "bound")) is not None else "not bound"), flush=True)
    print("password change from the token's session: %s" % change(s, new_password, "pw1"), flush=True)
    s.close()
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    print("password change from a password session: %s" % change(s, new_password, "pw2"), flush=True)
    s.close()
    attempt("the old password", lambda: sasl2_password(host, port, jid, password, str(uuid.uuid4())))
    attempt("the new password", lambda: sasl2_password(host, port, jid, new_password, str(uuid.uuid4())))
    attempt("the token after the change", lambda: sasl2_token(host, port, jid, token, agent))


def services(host, port, jid, password):
    domain = jid.split("@", 1)[1]
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    items = ask(s, "<query xmlns='http://jabber.org/protocol/disco#items'/>", "d1", to=domain)
    print("items: %s" % " ".join(sorted(i.get("jid") for i in items.iter("{http://jabber.org/protocol/disco#items}item"))))
    ext = ask(s, "<services xmlns='urn:xmpp:extdisco:2'/>", "d2", to=domain)
    hosts = [x.get("host") for x in ext.iter("{urn:xmpp:extdisco:2}service")]
    print("stun/turn hosts: %s" % " ".join(sorted(set(hosts)) if len(hosts) == 4 else hosts))
    cmds = ask(s, "<query xmlns='http://jabber.org/protocol/disco#items' node='http://jabber.org/protocol/commands'/>",
               "d3", to=domain)
    print("commands: %d" % len(list(cmds.iter("{http://jabber.org/protocol/disco#items}item"))), flush=True)
    s.close()


if __name__ == "__main__":
    cmd, args = sys.argv[1], sys.argv[2:]
    if cmd == "recv" and len(args) == 6:
        recv(args[0], int(args[1]), *args[2:])
    elif cmd == "send" and len(args) == 8:
        send(args[0], int(args[1]), *args[2:])
    elif cmd == "push" and len(args) >= 9:
        push(args[0], int(args[1]), *args[2:])
    elif cmd == "login" and len(args) == 5:
        login_steps(args[0], int(args[1]), *args[2:])
    elif cmd == "services" and len(args) == 4:
        services(args[0], int(args[1]), *args[2:])
    else:
        sys.exit(__doc__)
