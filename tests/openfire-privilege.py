#!/usr/bin/env python3
"""XEP-0356 on Openfire (openfire/modules/privilege/), with a stand-in gateway.

    openfire-privilege.py HOST DOMAIN GATEWAY SECRET OTHER SECRET

GATEWAY is a component's name before DOMAIN that has a grant, OTHER one that
has none; both are to be free to connect as on port 5347 (PORT). The accounts
are ann, bob and carol, each with the password secret-NAME; carol is never
logged in. What the grant leaves out (presence, disco#info) is not tried.
A line a case, ok or FAIL; the exit code is 1 after a FAIL.

It stands beside xmpp-client.py (CLIENT, its path otherwise), whose sessions
it uses."""
import hashlib
import importlib.util
import os
import socket
import sys
import time

here = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("xmpp_client", os.environ.get("CLIENT", os.path.join(here, "xmpp-client.py")))
xc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(xc)
ET = xc.ET

HOST, DOMAIN, GW, GW_SECRET, OTHER, OTHER_SECRET = sys.argv[1:7]
GW, OTHER = GW + "." + DOMAIN, OTHER + "." + DOMAIN
P = "{urn:xmpp:privilege:2}"
failed = False


def check(what, ok, seen=None):
    global failed
    failed = failed or not ok
    print("%s  %s%s" % ("ok  " if ok else "FAIL", what, "" if ok or seen is None else ": " + show(seen)), flush=True)


def show(el):
    return el if isinstance(el, str) else "nothing" if el is None else ET.tostring(el, encoding="unicode")[:600]


def bare(el):
    return el.tag.split("}")[-1]


def condition(el):
    """The error of a stanza, "" for none, "no answer" for no stanza."""
    if el is None:
        return "no answer"
    return next((bare(c) for e in el if bare(e) == "error" for c in e), "") if el.get("type") == "error" else ""


class Component:
    """CLOSED: the server may close its stream over what it sends (a core that takes a component's
    stanzas from its own addresses alone); it connects again then, and has had no answer."""
    def __init__(self, name, secret, closed=False):
        self.name, self.n, self.got, self.depth, self.again = name, 0, [], 0, closed and secret
        self.sock = socket.create_connection((HOST, int(os.environ.get("PORT", 5347))), timeout=30)
        self.parser = ET.XMLPullParser(events=("start", "end"))
        self.send("<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' "
                  "xmlns:stream='http://etherx.jabber.org/streams' to='%s'>" % name)
        self.sid = None
        while self.sid is None:
            self.pump(10)
        self.send("<handshake>%s</handshake>" % hashlib.sha1((self.sid + secret).encode()).hexdigest())
        if self.wait(lambda el: bare(el) == "handshake", 10) is None:
            raise SystemExit("%s: handshake refused" % name)

    def send(self, text):
        self.sock.sendall(text.encode())

    def pump(self, seconds):
        self.sock.settimeout(max(0.05, seconds))
        try:
            data = self.sock.recv(65536)
        except (socket.timeout, TimeoutError):
            return
        if not data:
            raise EOFError("%s: stream closed by the server" % self.name)
        self.parser.feed(data)
        for event, el in self.parser.read_events():
            self.depth += 1 if event == "start" else -1
            if event == "start" and self.depth == 1:
                self.sid = el.get("id")
            elif event == "end" and self.depth == 1:
                self.got.append(el)

    def wait(self, wanted, seconds=5):
        until = time.time() + seconds
        while True:
            for el in self.got:
                if wanted(el):
                    self.got.remove(el)
                    return el
            if time.time() >= until:
                return None
            try:
                self.pump(until - time.time())
            except (EOFError, ConnectionError):
                if not self.again:
                    raise
                # it may not let the name in again at once
                for left in range(9, -1, -1):
                    time.sleep(1)
                    try:
                        self.__init__(self.name, self.again, True)
                        return None
                    except (EOFError, ConnectionError, SystemExit):
                        if not left:
                            raise

    def ask(self, to, type_, payload, from_=None):
        self.n += 1
        id_ = "q%d" % self.n
        self.send("<iq from='%s' to='%s' type='%s' id='%s'>%s</iq>" % (from_ or self.name, to, type_, id_, payload))
        return self.wait(lambda el: bare(el) == "iq" and el.get("id") == id_)

    def ask_as(self, user, type_, payload, to="", from_=None):
        """A privileged iq; the answer inside, or the refusal."""
        answer = self.ask(user, type_, "<privileged_iq xmlns='urn:xmpp:privilege:2'><iq xmlns='jabber:client' type='%s' id='in'%s>%s</iq>"
                          "</privileged_iq>" % (type_, " to='%s'" % to if to else "", payload), from_)
        inner = None if answer is None else answer.find(P + "privilege/{urn:xmpp:forward:0}forwarded/{jabber:client}iq")
        return answer if inner is None else inner

    def write_as(self, user, to, text, from_=None):
        self.n += 1
        id_ = "m%d" % self.n
        self.send("<message from='%s' to='%s' id='%s'><privilege xmlns='urn:xmpp:privilege:2'><forwarded xmlns='urn:xmpp:forward:0'>"
                  "<message xmlns='jabber:client' type='chat' from='%s' to='%s'><body>%s</body></message></forwarded></privilege></message>"
                  % (from_ or self.name, DOMAIN, id_, user, to, text))
        return id_

    def refusal(self, id_, seconds=3):
        return condition(self.wait(lambda el: bare(el) == "message" and el.get("id") == id_, seconds))


def heard(session, text, seconds=3):
    """The message with that text among what the session got, copies too."""
    session.drain(seconds)
    return next((el for el in session.events if bare(el) == "message" and any(b.text == text for b in el.iter("{jabber:client}body"))), None)


ann_jid, bob_jid, carol_jid = ("%s@%s" % (u, DOMAIN) for u in ("ann", "bob", "carol"))
ann, bob = (xc.Session(HOST, 5223, j, "secret-" + j.split("@")[0]) for j in (ann_jid, bob_jid))
ann.ask("<query xmlns='jabber:iq:roster'/>")
ann.ask("<enable xmlns='urn:xmpp:carbons:2'/>", "set")
ann.s.write("<presence/>")
bob.s.write("<presence/>")
time.sleep(1)

# --- the grant is told, and to nobody else
gw, other = Component(GW, GW_SECRET), Component(OTHER, OTHER_SECRET, True)
told = gw.wait(lambda el: el.find(P + "privilege") is not None)
check("the gateway is told its privileges by the server", told is not None and told.get("from") == DOMAIN, told)
if told is None:
    sys.exit(1)
perms = {p.get("access"): p for p in told.iter(P + "perm")}
spaces = {n.get("ns"): n.get("type") for n in told.iter(P + "namespace")}
print("      roster %s, message %s, presence %s, iq %s" % (*(perms[a].get("type") for a in ("roster", "message", "presence")), spaces))
check("the other component is told of none", other.wait(lambda el: el.find(P + "privilege") is not None, 2) is None)

# --- rosters
ROSTER = "<query xmlns='jabber:iq:roster'>%s</query>"
ITEM = ROSTER % "<item jid='%s@{0}' name='Friend'%s><group>Friends</group></item>".format(GW)
r = gw.ask(ann_jid, "set", ITEM % ("7", " subscription='both'"))
check("it puts a contact into a user's roster", r is not None and r.get("type") == "result" and r.get("from") == ann_jid, r)
ann.drain(1)
check("whose client is told", any(i.get("jid") == "7@" + GW for el in ann.events for i in el.iter("{jabber:iq:roster}item")))
r = gw.ask(ann_jid, "get", ROSTER % "")
mine = {i.get("jid"): i for i in ([] if r is None else r.iter()) if bare(i) == "item"}.get("7@" + GW)
check("and reads it back, name and group", mine is not None and mine.get("name") == "Friend" and any(g.text == "Friends" for g in mine), r)
check("a subscription is the user's to give, not its own", mine is not None and mine.get("subscription") == "none", r)
r = gw.ask(carol_jid, "set", ITEM % ("8", ""))
check("so for a user who is not there", condition(r) == "" and r.get("type") == "result", r)
r = gw.ask("nobody@" + DOMAIN, "get", ROSTER % "")
check("not for one there is not", condition(r) == "forbidden", r)
for name, c, from_ in (("the other component", other, None), ("the other under the gateway's name", other, GW)):
    c.ask(ann_jid, "set", ITEM % ("66", ""), from_)
r = gw.ask(ann_jid, "get", ROSTER % "")
check("the other component changes no roster, under no name", r is not None and "66@" not in show(r), r)
check("and reads none", condition(other.ask(ann_jid, "get", ROSTER % "")) == "forbidden")

# --- messages
gw.write_as(ann_jid, bob_jid, "as ann")
m = heard(bob, "as ann")
check("it writes to a user as another", m is not None and m.get("from") == ann_jid, m)
m = heard(ann, "as ann", 1)
check("whose own client has a copy", m is not None and m.find("{urn:xmpp:carbons:2}sent") is not None, m)
for what, user in (("from another server", "eve@elsewhere.example"), ("as nobody's", "nobody@" + DOMAIN),
                   ("as the server", DOMAIN), ("with a resource", ann_jid + "/x")):
    check("not %s" % what, gw.refusal(gw.write_as(user, bob_jid, "no")) == "forbidden")
check("the other component does not", other.refusal(other.write_as(ann_jid, bob_jid, "no")) == "forbidden")
check("under the gateway's name either", other.refusal(other.write_as(ann_jid, bob_jid, "no", GW)) in ("forbidden", "no answer"))
check("and nothing of it arrived", heard(bob, "no", 1) is None)

# what looks like the change of a user's device list, in a message as that user
EVENT = "<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='urn:xmpp:omemo:2:devices'><item id='current'><f xmlns='urn:test:forged'/></item></items></event>"
CARBON = "<sent xmlns='urn:xmpp:carbons:2'><forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:client'>%s</message></forwarded></sent>"
for what, el in (("a made-up notification", EVENT), ("one in a carbon", CARBON % EVENT)):
    check("%s is refused" % what, gw.refusal(gw.write_as(ann_jid, bob_jid, "forged</body>%s<body xml:lang='x'>" % el)) == "forbidden")
bob.drain(1)
check("and reaches nobody", not any("urn:test:forged" in show(el) for el in bob.events))

# --- requests as the user
BLOCK, PUBSUB = "urn:xmpp:blocking", "http://jabber.org/protocol/pubsub"
if BLOCK in spaces:
    for who, jid in (("one who is there", ann_jid), ("one who is not", carol_jid)):
        r = gw.ask_as(jid, "set", "<block xmlns='%s'><item jid='9@%s'/></block>" % (BLOCK, GW))
        check("it blocks for a user, %s" % who, r is not None and r.get("type") == "result" and r.get("id") == "in", r)
        r = gw.ask_as(jid, "get", "<blocklist xmlns='%s'/>" % BLOCK)
        check("and reads the list", r is not None and "9@" + GW in show(r), r)
if PUBSUB in spaces:
    PUB = "<pubsub xmlns='%s'>%%s</pubsub>" % PUBSUB
    BOOKMARK = ("<publish node='urn:xmpp:bookmarks:1'><item id='r@%s'><conference xmlns='urn:xmpp:bookmarks:1' name='R'/>"
                "</item></publish>" % GW)
    ACCESS = ("<publish-options><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE' type='hidden'>"
              "<value>http://jabber.org/protocol/pubsub#publish-options</value></field>"
              "<field var='pubsub#access_model'><value>%s</value></field></x></publish-options>")
    for jid in (ann_jid, carol_jid):
        for what, options in (("saying nothing of who may read them", ""), ("open to all", ACCESS % "open"),
                              ("private only by a second, empty form", ACCESS % "whitelist" + "<publish-options/>"),
                              ("private only in a foreign element", "<publish-options><y xmlns='urn:y'><field xmlns='jabber:x:data' "
                               "var='pubsub#access_model'><value>whitelist</value></field></y></publish-options>")):
            r = gw.ask_as(jid, "set", PUB % (BOOKMARK + options), jid)
            check("bookmarks it may create, %s, are refused" % what, condition(r) == "forbidden", r)
        r = gw.ask_as(jid, "set", PUB % (BOOKMARK + ACCESS % "whitelist"), jid)
        check("it keeps a bookmark for %s" % jid, r is not None and r.get("type") == "result", r)
        r = gw.ask_as(jid, "get", PUB % "<items node='urn:xmpp:bookmarks:1'/>", jid)
        check("and reads it", r is not None and "r@" + GW in show(r), r)
    r = gw.ask_as(ann_jid, "set", PUB % "<publish node='urn:test:other'><item id='x'/></publish>", ann_jid)
    check("another node is refused", condition(r) == "forbidden", r)
    for node in ("eu.siacs.conversations.axolotl.devicelist", "urn:xmpp:omemo:2:devices"):
        for what, type_, el in (("read", "get", "<items node='%s'/>"), ("changed", "set", "<publish node='%s'><item id='current'/></publish>")):
            r = gw.ask_as(ann_jid, type_, PUB % (el % node), ann_jid)
            check("the OMEMO device list %s is not %s" % (node, what), condition(r) == "forbidden", r)
OWNER = PUBSUB + "#owner"
if OWNER in spaces:
    CONF = "<pubsub xmlns='%s'>%%s</pubsub>" % OWNER
    FORM = ("<configure node='%s'><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE' type='hidden'>"
            "<value>http://jabber.org/protocol/pubsub#node_config</value></field>%s</x></configure>")
    r = gw.ask_as(ann_jid, "get", CONF % "<configure node='urn:xmpp:bookmarks:1'/>", ann_jid)
    check("it reads the options of ann's bookmarks", r is not None and r.get("type") == "result", r)
    r = gw.ask_as(ann_jid, "set", CONF % FORM % ("urn:xmpp:bookmarks:1", "<field var='pubsub#max_items'><value>max</value></field>"
                                                "<field var='pubsub#persist_items'><value>true</value></field>"), ann_jid)
    check("and raises them", r is not None and r.get("type") == "result", r)
    for what, type_, el in (("opening them", "set", FORM % ("urn:xmpp:bookmarks:1", "<field var='pubsub#access_model'><value>open</value></field>")),
                            ("fewer items", "set", FORM % ("urn:xmpp:bookmarks:1", "<field var='pubsub#max_items'><value>1</value></field>")),
                            ("deleting them", "set", "<delete node='urn:xmpp:bookmarks:1'/>"),
                            ("another node's options", "get", "<configure node='urn:xmpp:omemo:2:devices'/>")):
        r = gw.ask_as(ann_jid, type_, CONF % el, ann_jid)
        check("%s is refused" % what, condition(r) == "forbidden", r)
    r = gw.ask_as(ann_jid, "get", CONF % "<configure node='urn:xmpp:bookmarks:1'/>", bob_jid)
    check("and another's bookmarks' options", condition(r) == "forbidden", r)
if "http://jabber.org/protocol/disco#info" in spaces:
    r = gw.ask_as(carol_jid, "get", "<query xmlns='http://jabber.org/protocol/disco#info'/>", "conference." + DOMAIN)
    check("an answer that comes from elsewhere finds its way", r is not None and r.get("type") == "result" and r.get("from") == "conference." + DOMAIN
          and r.get("to") == carol_jid, r)
VCARD = "<vCard xmlns='vcard-temp'/>"
check("a namespace not granted is refused", condition(gw.ask_as(ann_jid, "get", VCARD)) == "forbidden")
LIST = "<blocklist xmlns='%s'/>" % BLOCK
check("a user of another server", condition(gw.ask_as("eve@elsewhere.example", "get", LIST)) == "forbidden")
check("the other component", condition(other.ask_as(ann_jid, "get", LIST)) == "forbidden")
check("the other under the gateway's name", condition(other.ask_as(ann_jid, "get", LIST, from_=GW)) in ("forbidden", "no answer"))
r = ann.ask("<privileged_iq xmlns='urn:xmpp:privilege:2'><iq xmlns='jabber:client' type='get' id='in'>%s</iq></privileged_iq>" % LIST, to=bob_jid)
check("a client", condition(r) == "forbidden", r)
ann.events.clear()
ann.s.write("<message to='%s' id='cm'><privilege xmlns='urn:xmpp:privilege:2'><forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:client' "
            "from='%s' to='%s'><body>no</body></message></forwarded></privilege></message>" % (DOMAIN, bob_jid, ann_jid))
ann.drain(2)
check("and its message", any(el.get("id") == "cm" and condition(el) == "forbidden" for el in ann.events) and heard(ann, "no", 0) is None)

# --- presence
if perms["presence"].get("type") != "none":
    def seen(jid, type_=None):
        return gw.wait(lambda el: bare(el) == "presence" and el.get("from", "").startswith(jid + "/") and el.get("type") == type_, 3)
    check("it was told who is there", seen(ann_jid) is not None and seen(bob_jid) is not None)
    bob.s.close()
    check("and is told who goes", seen(bob_jid, "unavailable") is not None)
    check("the other component is not", other.wait(lambda el: bare(el) == "presence", 1) is None)

gw.sock.close()
time.sleep(1)
gw = Component(GW, GW_SECRET)
check("told again on a new connection", gw.wait(lambda el: el.find(P + "privilege") is not None) is not None)
sys.exit(1 if failed else 0)
