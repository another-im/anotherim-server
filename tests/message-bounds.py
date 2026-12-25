#!/usr/bin/env python3
"""tests/message-bounds.sh's client: a message just under and just over each
of the three bounds (4096 elements, 64 levels, 262144 bytes; 64, 8 and 4096
more for another server and a component), from a client, another server's
account and a component, to an account that is there, into a room, and to one
that signs in later; the same of a presence and of an iq that publishes; then
the archive. Plain elements, one stanza at a time.

  message-bounds.py HOST PORT DOMAIN PEERHOST PEER COMPONENT SECRET [MUX]

MUX is the service of group rooms, when it is there: the most a client may
send, into a room of its.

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


def fill(kind, amount, head):
    """What makes a stanza of HEAD characters, with a body, one of AMOUNT
    elements, levels or bytes."""
    if kind == "elements":
        return "<a/>" * (amount - 2)
    if kind == "depth":
        return "<a xmlns='urn:test'>" + "<a>" * (amount - 2) + "</a>" * (amount - 1)
    pad = ("<a xmlns='urn:test'>", "</a>")
    return pad[0] + "a" * (amount - head - sum(map(len, pad))) + pad[1]


# just under and just over, a client's and the others'. A client's bytes over
# are so many that the sender's address, which the server adds, takes them past
# the bound: as sent they are just within the stream's limit, the same number.
# (what is published, and its event, may have twice the elements)
CLIENTS = {"elements": (4096, 4097), "depth": (64, 65), "size": (261500, 262124)}
OTHERS = {"elements": (4160, 4161), "depth": (72, 73), "size": (265500, 266400)}


def message(to, type_, id_, kind, amount, from_=""):
    tag = "<message to='%s' type='%s' id='%s'%s>" % (to, type_, id_, " from='%s'" % from_ if from_ else "")
    body = "<body>%s</body>" % id_
    end = "</message>"
    return tag + body + fill(kind, amount, len(tag + body + end)) + end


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


def error(el, iq=False):
    """An error in words; what is in it beside the <error/>, if anything (an
    IQ's may repeat the request's element, emptied)."""
    if iq:
        for c in [c for c in el if c.tag.endswith("}pubsub") and not len(c)]:
            el.remove(c)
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


def main(host, port, domain, peerhost, peer, component, secret, mux=None):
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

    def try_(way, sender, to, type_, readers):
        """Under and over, then a small one, after which what is not there will not come."""
        for kind, amounts in (CLIENTS if sender is ann else OTHERS).items():
            for over in (0, 1):
                id_ = "%s-%s-%s" % (way, kind, "over" if over else "under")
                if sender is comp:
                    from_ = "x@%s/r" % component
                    comp.sock.sendall(message(to, type_, id_, kind, amounts[over], from_).encode())
                    told = comp.answer(id_) if over else ""
                    comp.sock.sendall(small(to, type_, id_ + "-after").replace(" id=", " from='%s' id=" % from_).encode())
                else:
                    sender.s.write(message(to, type_, id_, kind, amounts[over]))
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
    # MUX sends each copy as a component, which meets the bound a second time, with a stanza's id, an occupant's and
    # what else MUX put in: of the margin of 64 elements a message of another server's has that much less in its rooms
    if mux:
        OTHERS["elements"] = (OTHERS["elements"][0] - 16, OTHERS["elements"][1])
    try_("room-server", eve, room, "groupchat", [bob, ann])

    # a pubsub event is not held to the size; what an archive sends to who asked, to nothing, but is kept
    # nowhere; what only looks like either is held to all
    large, many = "<a xmlns='urn:test'>%s</a>" % ("a" * 300000), "<a/>" * 4200
    event = "<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='n'><item id='i'>%s</item></items></event>" % large
    result = ("<result xmlns='urn:xmpp:mam:2' id='1'><forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:client'><body>%s-over</body>"
              + many + "</message></forwarded></result>")
    store, room_, full, bare = "<store xmlns='urn:xmpp:hints'/>", "room@" + component, bob.s.bound, "bob@" + domain
    for name, from_, to, xml in (
            ("event", component, full, event), ("event-pack", component, full, event.replace(large, "<p xmlns='urn:test'>%s</p>" % ("<a/>" * 4608))),
            ("event-many", component, full, event.replace(large, "<p xmlns='urn:test'>%s</p>" % ("<a/>" * 8300))),
            ("event-body", component, full, event + "<body>event-body-over</body>"),
            ("result", room_, full, result % "result"), ("result-resource", room_ + "/x", full, result % "result-resource"),
            ("result-bare", room_, bare, result % "result-bare"), ("result-absent", room_, bare + "/nobody", result % "result-absent"),
            ("result-away", room_, "dan@" + domain + "/phone", result % "result-away"), ("result-store", room_, full, result % "result-store" + store),
            ("result-subject", room_, full, result % "result-subject" + "<subject>s</subject>"),
            ("result-deep", room_, full, "<result xmlns='urn:xmpp:mam:2' id='1'>" + "<a>" * 71 + "</a>" * 71 + "</result>"),
            ("result-beside", component, bare, "<result xmlns='urn:xmpp:mam:2'/>" + many + store)):
        comp.sock.sendall(("<message from='%s' to='%s' type='chat' id='%s'>%s</message>" % (from_, to, name, xml)).encode())
        comp.sock.sendall(("<message from='%s' to='%s' type='headline' id='%s-after'><body>after</body></message>" % (component, full, name)).encode())
        bob.seen.clear()
        bob.wait(lambda el: el.get("id") == name + "-after")
        got = [el for el in bob.seen if el.get("id") == name]
        say("%s: %s" % (name, "delivered" + (", not to be kept" if got[0].find("{urn:xmpp:hints}no-store") is not None
                                                    and got[0].find("{urn:xmpp:hints}no-copy") is not None else "")
                        if got else "not delivered, " + comp.answer(name)))

    # an iq that publishes, which becomes a message to others: the elements and the depth; any other iq is not looked at
    def publish(kind, amount):
        head = "<pubsub xmlns='http://jabber.org/protocol/pubsub'><publish node='urn:test:bounds'><item id='i'><b xmlns='urn:test'>%s</b></item></publish></pubsub>"
        inner = "<a/>" * (amount - 5) if kind == "elements" else "<a>" * (amount - 5) + "</a>" * (amount - 5)
        r = ann.ask(head % inner, "set", "ann@" + domain)
        return "result" if x.outcome(r) == "result" else error(r, True)
    for kind, amounts in (("elements", (8192, 8193)), ("depth", CLIENTS["depth"])):
        say("publish %s: under %s, over %s" % (kind, publish(kind, amounts[0]), publish(kind, amounts[1])))
    r = ann.ask("<query xmlns='jabber:iq:private'><b xmlns='urn:test:private'>%s</b></query>" % many, "set", "ann@" + domain)
    say("another iq: %s" % x.outcome(r))

    # and to its depth: one between two users, from each way in; an answer over it is dropped, and nobody is told
    def iq(type_, id_, levels, from_=""):
        return ("<iq to='%s' type='%s' id='%s'%s><a xmlns='urn:test'>%s</a></iq>"
                % (full, type_, id_, " from='%s'" % from_ if from_ else "", "<a>" * (levels - 2) + "</a>" * (levels - 2)))
    for way, sender, most in (("client", ann, 64), ("server", eve, 72), ("component", comp, 72)):
        for type_, levels in (("get", most), ("get", most + 1), ("result", most + 1)):
            id_ = "iq-%s-%s-%d" % (way, type_, levels)
            if sender is comp:
                comp.sock.sendall(iq(type_, id_, levels, "x@%s/r" % component).encode())
                comp.sock.sendall(small(full, "chat", id_ + "-after").replace(" id=", " from='x@%s/r' id=" % component).encode())
            else:
                sender.s.write(iq(type_, id_, levels))
                sender.s.write(small(full, "chat", id_ + "-after"))
            came, deadline = False, time.time() + WAIT     # read by hand: wait() answers an iq and drops it
            while time.time() < deadline:
                el = bob.events.pop(0) if bob.events else bob.s.read(1)
                if el is None:
                    continue
                if el.get("id") == id_:
                    came = "delivered" if el.get("type") == type_ else "delivered as an error"
                if el.findtext(CLIENT + "body") == id_ + "-after":
                    break
            told = "nothing"
            if sender is comp:
                el = comp.wait(lambda el: el.tag.endswith("}iq") and el.get("id") == id_, 2)
            else:
                sender.drain(2)
                el = next((e for e in sender.events if e.tag == CLIENT + "iq" and e.get("id") == id_), None)
                sender.events = [e for e in sender.events if e is not el]
            if el is not None:
                told = " ".join(c.tag.split("}")[1] for e in el if e.tag.endswith("}error") for c in e if not c.tag.endswith("}text"))
            say("iq %s %s %d: %s, the sender is told %s" % (way, type_, levels, came or "not delivered", told))
    if os.environ.get("UNDECODED"):     # a type there is none of: ejabberd answers with all of it, unless it is nested too deeply
        other = User(host, port, "ann@" + domain)
        for levels in (64, 65):
            other.s.write(iq("bogus", "undecoded", levels))
            try:
                other.drain(3)
                got = "answered" if any(e.get("id") == "undecoded" for e in other.events) else "nothing"
            except EOFError:
                got = "the stream ends"
            say("undecoded %d: %s" % (levels, got))

    # a presence: a stranger's request for a subscription, which waits for dan
    for name, xml in (("small", "<status>hello</status>"), ("over", many)):
        comp.sock.sendall(("<presence from='%s@%s' to='dan@%s' type='subscribe' id='p-%s'>%s</presence>" % (name, component, domain, name, xml)).encode())
    # and one for bob, who is there
    comp.sock.sendall(("<presence from='there-over@%s' to='bob@%s' type='subscribe'>%s</presence>" % (component, domain, many)).encode())
    comp.sock.sendall(("<presence from='there-small@%s' to='bob@%s' type='subscribe'/>" % (component, domain)).encode())
    asks = lambda el: el.tag == CLIENT + "presence" and el.get("type") == "subscribe"
    deadline = time.time() + 20
    while time.time() < deadline and not any(asks(el) and el.get("from", "").startswith("there-small@") for el in bob.seen):
        bob.wait(lambda el: False, 1)
    told = comp.wait(lambda el: el.tag.endswith("}presence") and el.get("type") == "error", 1)
    say("asks bob: %s; the sender is told %s" % (" ".join(sorted({el.get("from").split("@")[0] for el in bob.seen if asks(el)})),
                                                 "nothing" if told is None else ET.tostring(told).decode()))

    # someone who is not there, and signs in
    for kind in ("elements", "depth"):
        for over in (0, 1):
            ann.s.write(message("dan@" + domain, "chat", "offline-%s-%s" % (kind, "over" if over else "under"), kind, CLIENTS[kind][over]))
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
    say("asks dan: " + " ".join(sorted({el.get("from").split("@")[0] for el in dan.seen + dan.events if asks(el)})))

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
    if mux:     # the room adds its own to each copy
        hall = "bounds%s@%s" % (uuid.uuid4().hex[:6], mux)
        r = x.ask(ann.s, "<create xmlns='https://ns.another.im/mux/0'><x xmlns='jabber:x:data' type='submit'>"
                  "<field var='slug'><value>%s</value></field><field var='public'><value>1</value></field>"
                  "<field var='join-model'><value>open</value></field></x></create>" % hall.split("@")[0], "mux", "set", mux)
        hall = next(r.iter("{https://ns.another.im/mux/0}created")).get("room")
        x.join(ann.s, hall, "ann")
        x.join(bob.s, hall, "bob")
        for kind, amount in (("elements", 4094), ("elements", 4095), ("elements", 4096), ("depth", 64), ("size", 261900)):    # (the short one behind it may be read with it, and ejabberd counts both)
            id_ = "mux-%s-%d" % (kind, amount)
            ann.s.write(message(hall, "groupchat", id_, kind, amount))
            ann.s.write(small(hall, "groupchat", id_ + "-after"))
            came = []
            for reader in (bob, ann):
                after = reader.wait(lambda el: any(b.text == id_ + "-after" for b in el.iter(CLIENT + "body")))
                came.append("nothing after it" if after is None else "delivered" if reader.got(id_) else "not delivered")
            say("%s %d: %s" % (kind, amount, ", ".join(sorted(set(came)))))
        say("archive of the MUX room: %d of 10" % len([i for i in archive(ann, hall) if i and i.startswith("mux-")]))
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
