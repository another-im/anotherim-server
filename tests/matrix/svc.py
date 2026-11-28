#!/usr/bin/env python3
"""The service block's drivers (tests/matrix/service.sh): a stand-in for
the MUX component, a service user of the gateway (XEP-0114 on the
component listener ejabberd keeps on its loopback, so it runs in
ejabberd's network namespace), or a client of another.test, both speaking
the gateway's https://ns.another.im/matrix-e2e/0:

  svc.py component DOMAIN SECRET FROM STEP...
  svc.py JID PASSWORD[/RESOURCE] STEP...

A component's every stanza is from FROM (a full JID of DOMAIN). The steps
are xmppe2e.py's (and so xmpp.py's), and

  ping:TO                  XEP-0410 self-ping (an XEP-0199 iq get to TO);
                           prints `ping result` or `ping error COND`
  joinsince:ROOM/NICK:S    a MUC join asking for the history of the last S
                           seconds (<history seconds/>)
  invite:ROOM:JID          a mediated invite (XEP-0045 §7.8.2)
  kick:ROOM:NICK           role none (XEP-0045 §8.2); prints `iq result` or
                           `iq error COND`
  hv:ROOM:VALUE            the muc#owner form submitted with the gateway's
                           history_visibility field (and a name); prints
                           `iq result` or `iq error COND`
  form:ROOM                the muc#owner form; prints `form hv=VALUE`

Each message line also has ` event=TYPE` for the gateway's <event/>
(xmppcall.py's rendering), so a groupchat <event/> is
`message type=groupchat from=ROOM/NICK ... event=m.room.encrypted ...`.
"""

import hashlib, re, socket, sys, time
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape, quoteattr

sys.path.insert(0, "/rig")
import xmpp
import xmppcall
import xmppe2e

NS = "https://ns.another.im/matrix-e2e/0"
xmppcall.NS = NS
xmppe2e.NS = NS
xmpp.NS_E2E = NS
NS_COMP = "jabber:component:accept"
NS_MUC = "http://jabber.org/protocol/muc"
HV = "{%s}history_visibility" % NS


def client_ns(el):
    """jabber:component:accept's stanzas as jabber:client's, for the
    renderers."""
    for e in el.iter():
        if e.tag.startswith("{%s}" % NS_COMP):
            e.tag = "{%s}%s" % (xmpp.NS_CLIENT, e.tag.split("}", 1)[1])
    return el


class ComponentStream:
    """An XEP-0114 stream: write strings (each stanza gets from=FROM), read
    top-level elements."""

    def __init__(self, host, port, domain, secret, from_):
        self.sock = socket.create_connection((host, port), timeout=30)
        self.from_ = from_
        self.parser = ET.XMLPullParser(events=("start", "end"))
        self.depth = 0
        self.pending = []
        self.sid = None
        self.sock.sendall(("<?xml version='1.0'?><stream:stream xmlns='%s' "
                           "xmlns:stream='http://etherx.jabber.org/streams' to=%s>"
                           % (NS_COMP, quoteattr(domain))).encode())
        deadline = time.time() + 30
        while self.sid is None and time.time() < deadline:
            self._recv(deadline - time.time())
        if self.sid is None:
            raise SystemExit("no stream header")
        digest = hashlib.sha1((self.sid + secret).encode()).hexdigest()
        self.sock.sendall(("<handshake>%s</handshake>" % digest).encode())
        el = self.read(30)
        if el is None or el.tag.split("}")[-1] != "handshake":
            raise SystemExit("handshake refused: %s" % (None if el is None else ET.tostring(el)))

    def _recv(self, timeout):
        self.sock.settimeout(max(timeout, 0.01))
        try:
            data = self.sock.recv(65536)
        except (socket.timeout, TimeoutError):
            return
        if not data:
            raise EOFError("stream closed by the server")
        self.parser.feed(data)
        for event, el in self.parser.read_events():
            if event == "start":
                if self.depth == 0:
                    self.sid = el.get("id")
                self.depth += 1
            else:
                self.depth -= 1
                if self.depth == 1:
                    self.pending.append(client_ns(el))

    def write(self, data):
        m = re.match(r"<(message|presence|iq)\b([^>]*)>", data) or re.match(r"<(message|presence|iq)\b([^>]*)/>", data)
        if m and " from=" not in m.group(2):
            data = "<%s from=%s%s" % (m.group(1), quoteattr(self.from_), data[len(m.group(1)) + 1:])
        self.sock.sendall(data.encode())

    def read(self, timeout=30):
        deadline = time.time() + timeout
        while not self.pending:
            left = deadline - time.time()
            if left <= 0:
                return None
            self._recv(left)
        return self.pending.pop(0)

    def close(self):
        try:
            self.sock.sendall(b"</stream:stream>")
            self.sock.close()
        except OSError:
            pass


class ComponentSession(xmpp.Session):
    def __init__(self, domain, secret, from_):
        self.s = ComponentStream("127.0.0.1", 5348, domain, secret, from_)
        self.jid = from_
        self.lines = []
        self.last = None
        self.seen = None
        self.seen_line = None
        self.upload = None
        self.failed = False


def answer(se, iq_payload, to, typ):
    """An iq and its answer (what comes meanwhile is kept for expect)."""
    id_ = "sv%d" % time.time_ns()
    se.s.write("<iq type='%s' id=%s to=%s>%s</iq>" % (typ, quoteattr(id_), quoteattr(to), iq_payload))
    deadline = time.time() + 30
    while time.time() < deadline:
        el = se.s.read(timeout=deadline - time.time())
        if el is None:
            break
        if el.tag == xmpp.q(xmpp.NS_CLIENT, "iq") and el.get("id") == id_:
            return el
        se.handle(el)
    return None


def outcome(el):
    if el is None:
        return "timeout"
    if el.get("type") == "result":
        return "result"
    err = el.find(xmpp.q(xmpp.NS_CLIENT, "error"))
    return "error %s" % ",".join(c.tag.split("}")[-1] for c in (err if err is not None else [])
                                 if c.tag.split("}")[-1] != "text")


_step = xmpp.step   # xmppe2e's


def step(se, line):
    cmd, _, rest = line.partition(":")
    if cmd == "ping":
        r = answer(se, "<ping xmlns='urn:xmpp:ping'/>", rest, "get")
        print("ping %s" % outcome(r))
    elif cmd == "joinsince":
        target, _, secs = rest.rpartition(":")
        se.s.write("<presence to=%s><x xmlns='%s'><history seconds='%s'/></x></presence>"
                   % (quoteattr(target), NS_MUC, secs))
        print("joining %s" % target)
    elif cmd == "invite":
        room, _, jid = rest.partition(":")
        se.s.write("<message to=%s><x xmlns='%s#user'><invite to=%s/></x></message>"
                   % (quoteattr(room), NS_MUC, quoteattr(jid)))
        print("invited %s" % jid)
    elif cmd == "kick":
        room, _, nick = rest.partition(":")
        r = answer(se, "<query xmlns='%s#admin'><item nick=%s role='none'/></query>" % (NS_MUC, quoteattr(nick)),
                   room, "set")
        print("iq %s" % outcome(r))
    elif cmd == "hv":
        room, _, value = rest.partition(":")
        r = answer(se, "<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'>"
                       "<field var='FORM_TYPE'><value>%s#roomconfig</value></field>"
                       "<field var='muc#roomconfig_roomname'><value>Service room</value></field>"
                       "<field var=%s><value>%s</value></field></x></query>"
                   % (NS_MUC, NS_MUC, quoteattr(HV), escape(value)), room, "set")
        print("iq %s" % outcome(r))
    elif cmd == "form":
        r = answer(se, "<query xmlns='%s#owner'/>" % NS_MUC, rest, "get")
        vals = [v.text or "" for f in (r.iter("{jabber:x:data}field") if r is not None else [])
                if f.get("var") == HV for v in f.findall("{jabber:x:data}value")]
        print("form %s hv=%s" % (outcome(r), ",".join(vals)))
    else:
        return _step(se, line)
    sys.stdout.flush()


xmpp.step = step


def main():
    if sys.argv[1] == "component":
        domain, secret, from_ = sys.argv[2:5]
        se = ComponentSession(domain, secret, from_)
        steps = sys.argv[5:]
    else:
        jid, cred = sys.argv[1], sys.argv[2]
        password, _, resource = cred.partition("/")
        se = xmpp.Session(jid, password, resource or "rig")
        steps = sys.argv[3:]
    try:
        for line in steps:
            step(se, line)
    finally:
        se.pump(0.5)
        se.s.close()
    sys.exit(1 if se.failed else 0)


if __name__ == "__main__":
    main()
