#!/usr/bin/env python3
"""tests/message-bounds.sh's client: a message just under and just over each
of the three bounds (4096 elements, 64 levels, 262144 bytes), from a client,
another server's account and a component, to an account that is there, into a
room, and to one that signs in later; then the archive. Plain elements, one
message at a time.

  message-bounds.py HOST PORT DOMAIN PEERHOST PEER COMPONENT SECRET

ann, bob and dan of DOMAIN and eve of PEER have the password secret-<name>;
xmpp-client.py lies beside this file. Prints a line for each message:
"<way> <kind> under|over: <what became of it>", which the script compares."""
import hashlib, importlib.util, os, socket, sys, time, uuid
import xml.etree.ElementTree as ET

spec = importlib.util.spec_from_file_location("client", os.path.join(os.path.dirname(os.path.abspath(__file__)), "xmpp-client.py"))
x = importlib.util.module_from_spec(spec)
spec.loader.exec_module(x)

CLIENT, STANZAS = "{jabber:client}", "{urn:ietf:params:xml:ns:xmpp-stanzas}"
TEXT = "The message is too large"
WAIT = 60


def say(line):
    print(line, flush=True)


def fill(kind, over, head, stamped):
    """What a message holds beside its HEAD characters (its tags and body):
    so many elements, levels or bytes; the message and its body count."""
    if kind == "elements":
        return "<a/>" * (4096 + over - 2)
    if kind == "depth":
        n = 64 + over - 1
        return "<a xmlns='urn:test'>" + "<a>" * (n - 1) + "</a>" * n
    pad = ("<a xmlns='urn:test'>", "</a>")
    # STAMPED: the server adds the sender's address, which takes it past the
    # bound; as sent it is just within a client's stream limit, the same number
    return pad[0] + "a" * ((262124 if stamped else 262300) * over + 261500 * (not over) - head - sum(map(len, pad))) + pad[1]


def message(to, type_, id_, kind, over, from_=""):
    tag = "<message to='%s' type='%s' id='%s'%s>" % (to, type_, id_, " from='%s'" % from_ if from_ else "")
    body = "<body>%s</body>" % id_
    end = "</message>"
    return tag + body + fill(kind, over, len(tag + body + end), not from_) + end


class User(x.Session):
    def __init__(self, host, port, jid, legacy=False):
        if legacy:
            self.s = x.legacy_login(host, port, jid, "secret-" + jid.split("@")[0])
            self.jid, self.domain, self.events, self.n = jid, jid.split("@")[1], [], 0
        else:
            super().__init__(host, port, jid, "secret-" + jid.split("@")[0])
        self.seen = []

    def wait(self, test, seconds=WAIT):
        """The first message, come or to come, that TEST holds for; the ones before it go to seen."""
        deadline = time.time() + seconds
        while time.time() < deadline:
            while self.events:
                el = self.events.pop(0)
                self.seen.append(el)
                if el.tag == CLIENT + "message" and test(el):
                    return el
            el = self.s.read(max(0.1, deadline - time.time()))
            if el is not None and el.tag == CLIENT + "iq" and el.get("type") == "get":    # the server's ping
                self.s.write("<iq type='result' id='%s' to='%s'/>" % (el.get("id"), el.get("from") or self.domain))
            elif el is not None:
                self.events.append(el)
        return None

    def got(self, id_):
        """Whether a message of this body has come, by itself or in a carbon."""
        return any(b.text == id_ for el in self.seen for b in el.iter(CLIENT + "body"))


def error(el):
    """An error in words; what is in it beside the <error/>, if anything."""
    if el is None:
        return "no answer"
    err = el.find(CLIENT + "error")
    if err is None:
        return "an error with no <error/>"
    words = [err.get("type")] + [c.tag[len(STANZAS):] for c in err if c.tag.startswith(STANZAS) and c.tag != STANZAS + "text"]
    if err.findtext(STANZAS + "text") != TEXT:
        words.append("text %r" % err.findtext(STANZAS + "text"))
    if len(el) != 1:
        words.append("and %d more elements" % (len(el) - 1))
    return " ".join(words)


class Component:
    def __init__(self, host, name, secret):
        self.name = name
        self.sock = socket.create_connection((host, 5347), timeout=30)
        self.parser = ET.XMLPullParser(events=("start", "end"))
        self.depth, self.pending, sid = 0, [], None
        self.sock.sendall(("<stream:stream xmlns='jabber:component:accept' xmlns:stream='http://etherx.jabber.org/streams' to='%s'>" % name).encode())
        while sid is None:
            sid = self.read(True)
        self.sock.sendall(("<handshake>%s</handshake>" % hashlib.sha1((sid + secret).encode()).hexdigest()).encode())
        if not self.wait(lambda el: True, 30).tag.endswith("handshake"):
            raise RuntimeError("the component is refused")

    def read(self, header=False):
        data, sid = self.sock.recv(65536), None
        if not data:
            raise EOFError("the component's stream is closed by the server")
        self.parser.feed(data)
        for event, el in self.parser.read_events():
            self.depth += 1 if event == "start" else -1
            if event == "start" and self.depth == 1:
                sid = el.get("id")
            if event == "end" and self.depth == 1:
                self.pending.append(el)
        return sid

    def wait(self, test, seconds):
        deadline = time.time() + seconds
        while time.time() < deadline:
            while self.pending:
                el = self.pending.pop(0)
                if test(el):
                    return el
            self.sock.settimeout(max(0.1, deadline - time.time()))
            try:
                self.read()
            except (socket.timeout, TimeoutError):
                pass
        return None

    def answer(self, id_, seconds=30):
        el = self.wait(lambda el: el.tag.endswith("}message") and el.get("id") == id_ and el.get("type") == "error", seconds)
        if el is not None:      # the component's namespace is the client's, for error()
            el = ET.fromstring(ET.tostring(el).decode().replace("jabber:component:accept", "jabber:client"))
        return error(el)


def main(host, port, domain, peerhost, peer, component, secret):
    port = int(port)
    ann, bob, ann2 = User(host, port, "ann@" + domain), User(host, port, "bob@" + domain), User(host, port, "ann@" + domain)
    ann2.ask("<enable xmlns='urn:xmpp:carbons:2'/>", "set", "ann@" + domain)
    eve = User(peerhost, 5223, "eve@" + peer, True)
    for u in (ann, ann2, bob, eve):
        u.s.write("<presence/>")
    comp = Component(host, component, secret)
    room = "bounds%s@conference.%s" % (uuid.uuid4().hex[:6], domain)
    x.join(ann.s, room, "ann")
    x.ask(ann.s, "<query xmlns='http://jabber.org/protocol/muc#owner'><x xmlns='jabber:x:data' type='submit'/></query>", "instant", "set", room)
    x.join(bob.s, room, "bob")
    x.join(eve.s, room, "eve")
    small = lambda to, type_, id_: "<message to='%s' type='%s' id='%s'><body>%s</body></message>" % (to, type_, id_, id_)

    def try_(way, sender, to, type_, readers, kinds=("elements", "depth", "size")):
        """Under and over, then a small one, after which what is not there will not come."""
        for kind in kinds:
            for over in (0, 1):
                id_ = "%s-%s-%s" % (way, kind, "over" if over else "under")
                if sender is comp:
                    from_ = "x@%s/r" % component
                    comp.sock.sendall(message(to, type_, id_, kind, over, from_).encode())
                    told = comp.answer(id_) if over else ""
                    comp.sock.sendall(small(to, type_, id_ + "-after").replace(" id=", " from='%s' id=" % from_).encode())
                else:
                    sender.s.write(message(to, type_, id_, kind, over))
                    # the answer first: ejabberd counts what it reads after a stanza as that stanza's
                    told = error(sender.wait(lambda el: el.get("type") == "error" and el.get("id") == id_)) if over else ""
                    sender.s.write(small(to, type_, id_ + "-after"))
                came = []
                for reader in readers:
                    after = reader.wait(lambda el: any(b.text == id_ + "-after" for b in el.iter(CLIENT + "body")))
                    came.append("nothing after it" if after is None else "delivered" if reader.got(id_) else "not delivered")
                say("%s %s %s: %s" % (way, kind, "over" if over else "under", ", ".join(sorted(set(came)) + ([told] if told else []))))

    try_("client", ann, "bob@" + domain, "chat", [bob, ann2])   # ann2: the carbon
    try_("server", eve, "bob@" + domain, "chat", [bob])
    try_("component", comp, "bob@" + domain, "chat", [bob])
    try_("room", ann, room, "groupchat", [bob, eve])
    try_("room-server", eve, room, "groupchat", [bob, ann])

    # what the size, or nothing, is held against
    large = "<a xmlns='urn:test'>%s</a>" % ("a" * 300000)
    event = "<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='n'><item id='i'>%s</item></items></event>" % large
    result = "<result xmlns='urn:xmpp:mam:2' id='1'><forwarded xmlns='urn:xmpp:forward:0'>%s</forwarded></result>" % large
    for name, from_, xml in (("event", component, event), ("event-body", component, event + "<body>event-body</body>"),
                             ("result", "room@" + component, result), ("result-resource", "room@%s/x" % component, result)):
        comp.sock.sendall(("<message from='%s' to='%s' type='headline' id='%s'>%s</message>" % (from_, bob.s.bound, name, xml)).encode())
        comp.sock.sendall(("<message from='%s' to='%s' type='headline' id='%s-after'><body>after</body></message>" % (component, bob.s.bound, name)).encode())
        bob.seen.clear()
        bob.wait(lambda el: el.get("id") == name + "-after", 60)
        say("%s: %s" % (name, "delivered" if any(el.get("id") == name for el in bob.seen) else "not delivered, " + comp.answer(name)))
    # an iq of more elements than a message may have
    r = ann.ask("<pubsub xmlns='http://jabber.org/protocol/pubsub'><publish node='urn:test:bounds'><item id='i'><b xmlns='urn:test'>%s</b></item>"
                "</publish></pubsub>" % ("<a/>" * 4200), "set", "ann@" + domain)
    say("iq: %s" % x.outcome(r))

    # someone who is not there, and signs in
    for kind in ("elements", "depth"):
        for over in (0, 1):
            ann.s.write(message("dan@" + domain, "chat", "offline-%s-%s" % (kind, "over" if over else "under"), kind, over))
    ann.s.write(small("dan@" + domain, "chat", "offline-after"))
    told = [error(ann.wait(lambda el: el.get("type") == "error" and el.get("id") == "offline-%s-over" % kind, 30)) for kind in ("elements", "depth")]
    say("offline over: " + ", ".join(sorted(set(told))))
    time.sleep(2)
    dan = User(host, port, "dan@" + domain)
    dan.s.write("<presence/>")
    dan.drain(4)
    dan.wait(lambda el: False, 0.2)
    waiting = {b.text for el in dan.seen + dan.events for b in el.iter(CLIENT + "body")} | archive(dan, "dan@" + domain)
    say("signs in: " + " ".join(sorted(waiting)))

    # the archives, and the room's history to a newcomer
    for who, of in ((bob, "bob@" + domain), (ann, "ann@" + domain), (ann, room)):
        ids = archive(who, of)
        say("archive of %s: %d, over: %s" % (of.split("@")[0].rstrip("0123456789abcdef") if of == room else of.split("@")[0], len(ids),
                                             " ".join(sorted(i for i in ids if i.endswith("-over"))) or "none"))
    dan.events.clear()
    dan.seen.clear()
    dan.s.write("<presence to='%s/dan'><x xmlns='http://jabber.org/protocol/muc'/></presence>" % room)
    dan.wait(lambda el: el.find(CLIENT + "subject") is not None, 20)
    old = {b.text for el in dan.seen for b in el.iter(CLIENT + "body")}
    say("history: %s, over: %s" % ("some" if old else "none", " ".join(sorted(i for i in old if i and i.endswith("-over"))) or "none"))
    # every stream is the one it was
    for name, u in (("ann", ann), ("bob", bob), ("eve", eve)):
        say("%s's stream: %s" % (name, x.outcome(u.ask("<ping xmlns='urn:xmpp:ping'/>"))))


def archive(who, of):
    """The bodies of an archive, page by page."""
    found, after = set(), ""
    while True:
        who.events, before = [], len(found)
        q = uuid.uuid4().hex[:6]
        r = who.ask("<query xmlns='urn:xmpp:mam:2' queryid='%s'><set xmlns='http://jabber.org/protocol/rsm'><max>20</max>%s</set></query>"
                    % (q, "<after>%s</after>" % after if after else ""), "set", of)
        if x.outcome(r) != "result":
            raise RuntimeError("archive of %s: %s" % (of, x.outcome(r)))
        for el in who.events:
            found |= {b.text for res in el.iter("{urn:xmpp:mam:2}result") for b in res.iter(CLIENT + "body")}
        fin = r.find("{urn:xmpp:mam:2}fin")
        after = r.findtext(".//{http://jabber.org/protocol/rsm}last")
        if fin is None or fin.get("complete") == "true" or not after:
            return found


main(*sys.argv[1:])
