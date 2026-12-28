"""Following a room (MUC/Sub) as a client meets it, for tests/follow.sh: the same on every server.

  client.py rooms SERVER DOMAIN    owner, ann, bob and carol, step by step
  client.py after SERVER DOMAIN    after a restart: what was followed is, what was said meanwhile comes
  client.py addresses SERVER DOMAIN    to whom a room's archive says who wrote a line (XEP-0313, 5.1.2)

Prints `ok TEXT` or `FAIL TEXT` lines. An account's password is secret-NAME. /c.py is tests/xmpp-client.py. The server is
localhost:5223. Where ejabberd differs by its own rule the text says so.
"""
import importlib.util
import re
import sys
import time
import uuid
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape, quoteattr

spec = importlib.util.spec_from_file_location("c", "/c.py")
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)

SUB, NODE = "urn:xmpp:mucsub:0", "urn:xmpp:mucsub:nodes:messages"
MUC, EVENT = "http://jabber.org/protocol/muc", "{http://jabber.org/protocol/pubsub#event}"
JC, SID, MAM = "{jabber:client}", "{urn:xmpp:sid:0}stanza-id", "urn:xmpp:mam:2"
bad = 0


def say(ok, text, detail=""):
    global bad
    bad += not ok
    print("%s %s%s" % ("ok" if ok else "FAIL", text, "" if ok else " (%s)" % (detail,)), flush=True)


class Person:
    def __init__(self, name, presence=True):
        self.name, self.jid = name, "%s@%s" % (name, domain)
        self.s, _ = c.sasl2_password("localhost", 5223, self.jid, "secret-" + name, str(uuid.uuid4()))
        self.n = 0
        if presence:
            self.s.write("<presence/>")

    def ask(self, to, payload, kind="set"):
        self.n += 1
        return c.ask(self.s, payload, "q%d" % self.n, kind, to)

    def follow(self, room, nick=None, more=""):
        return c.outcome(self.ask(room, "<subscribe xmlns='%s' nick=%s %s><event node='%s'/></subscribe>" % (SUB, quoteattr(nick or self.name), more, NODE)))

    def unfollow(self, room, more=""):
        return c.outcome(self.ask(room, "<unsubscribe xmlns='%s' %s/>" % (SUB, more)))

    def rows(self, to):
        answer = self.ask(to, "<subscriptions xmlns='%s'/>" % SUB, "get")
        if answer.get("type") == "error":
            return c.outcome(answer)
        return sorted("%s=%s" % (r.get("jid"), r.get("nick")) for r in answer.iter("{%s}subscription" % SUB))

    def write(self, room, body, id_=None):
        self.s.write("<message type='groupchat' to=%s id=%s><body>%s</body></message>" % (quoteattr(room), quoteattr(id_ or body), escape(body)))

    def hears(self, seconds=3):
        """What comes: (body, how: room, wrapped or error, the stanza)."""
        found, until = [], time.time() + seconds
        while time.time() < until:
            el = self.s.read(max(0.1, until - time.time()))
            if el is None or el.tag != JC + "message":
                continue
            inner = el.find("%sevent/%sitems/%sitem/%smessage" % (EVENT, EVENT, EVENT, JC))
            if el.get("type") == "error":
                found.append((el.get("id"), c.outcome(el), el))
            elif inner is not None and inner.find(JC + "body") is not None:
                found.append((inner.findtext(JC + "body"), "wrapped", el))
            elif el.get("type") == "groupchat" and el.find(JC + "body") is not None:
                found.append((el.findtext(JC + "body"), "room", el))
        return found

    def archive(self, room):
        """The bodies of the room's lines in one's own archive."""
        self.n += 1
        self.s.write("<iq type='set' id='a%d'><query xmlns='%s' queryid='x'><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'>"
                     "<value>%s</value></field><field var='with'><value>%s</value></field></x><set xmlns='http://jabber.org/protocol/rsm'>"
                     "<max>100</max></set></query></iq>" % (self.n, MAM, MAM, escape(room)))
        bodies = []
        while True:
            el = self.s.read()
            if el is None or el.tag == JC + "iq" and el.get("id") == "a%d" % self.n:
                return bodies
            bodies += [i.findtext(JC + "body") for i in el.iter(EVENT + "item") for i in i.iter(JC + "message")]


def config(owner, room, **options):
    fields = {"FORM_TYPE": MUC + "#roomconfig", **{"muc#roomconfig_" + k: v for k, v in options.items()}}
    form = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(k), escape(v)) for k, v in fields.items())
    return c.outcome(owner.ask(room, "<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'>%s</x></query>" % (MUC, form)))


def admin(owner, room, **item):
    return c.outcome(owner.ask(room, "<query xmlns='%s#admin'><item %s/></query>" % (MUC, " ".join("%s=%s" % (k, quoteattr(v)) for k, v in item.items()))))


def make(owner, name, **options):
    room = "%s@conference.%s" % (name, domain)
    c.join(owner.s, room, "owner")
    owner.ask(room, "<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'/></query>" % MUC)
    done = config(owner, room, persistentroom="1", membersonly="0", **options)
    if done != "result":
        say(False, "the room %s is configured" % name, done)
    return room


def got(heard):
    return [(body, how) for body, how, _ in heard]


def rooms():
    service = "conference." + domain
    owner, ann, bob = Person("owner"), Person("ann"), Person("bob")
    hall = make(owner, "hall")
    info = "<query xmlns='http://jabber.org/protocol/disco#info'/>"
    for where in (service, hall):
        say(any(f.get("var") == SUB for f in ann.ask(where, info, "get").iter("{http://jabber.org/protocol/disco#info}feature")), "%s says it can be followed" % where)
    say(ann.follow(hall) == "result", "an open room is followed without entering it")
    say(ann.rows(service) == [hall + "=ann"], "it is in one's own list", ann.rows(service))
    say(owner.rows(hall) == [ann.jid + "=ann"], "the owner sees who follows", owner.rows(hall))
    if server != "ejabberd":
        say(ann.rows(hall) == "error forbidden", "a follower does not (ejabberd: by nicks)", ann.rows(hall))
    say(bob.follow(hall, "ann") == "error conflict", "nobody else follows under that nick")

    owner.write(hall, "one")
    heard = ann.hears()
    say(got(heard) == [("one", "wrapped")], "a line comes in a wrapper", got(heard))
    if heard:
        el = heard[0][2]
        item = next(el.iter(EVENT + "item"))
        ids = [i.get("id") for i in item.iter(SID) if i.get("by") == hall]
        say(el.get("from") == hall and ids == [item.get("id")], "from the room itself, under the id the room's archive gave it", ET.tostring(el).decode())
    say(got(owner.hears(1)) == [("one", "room")], "in the room it comes as ever")
    ann.write(hall, "two")
    say(got(ann.hears()) == [("two", "wrapped")], "a follower writes from outside and has it back")
    say(got(owner.hears(1)) == [("two", "room")], "the room hears it")
    bob.write(hall, "three")
    say([h for _, h in got(bob.hears(2))] == ["error not-acceptable"], "who neither follows nor is there does not")
    owner.hears(1)

    desk = Person("ann")
    c.join(desk.s, hall, "ann")
    desk.hears(2)   # the room's history
    owner.write(hall, "four")
    inside, others = got(desk.hears()), got(ann.hears(1))
    say(inside == [("four", "room")] and others == [], "one device in the room: no wrapper for the others", "%s, %s" % (inside, others))
    desk.s.write("<presence type='unavailable' to='%s/ann'/>" % hall)
    time.sleep(1)
    desk.s.close()

    closed = make(owner, "closed", passwordprotectedroom="1", roomsecret="sesame")
    say(ann.follow(closed) == "error not-authorized", "a room with a password asks for it")
    say(ann.follow(closed, more="password='sesame'") == "result", "with it one follows")
    if server != "ejabberd":
        config(owner, closed, passwordprotectedroom="1", roomsecret="other")
        owner.write(closed, "after")
        say(got(ann.hears(2)) == [], "a new password ends that (ejabberd: it stays)")
    config(owner, hall, membersonly="1", persistentroom="1")
    owner.write(hall, "five")
    say(got(ann.hears(2)) == [], "a room made members-only ends it for who is none")
    say(ann.follow(hall) == "error registration-required", "and refuses him")
    admin(owner, hall, jid=ann.jid, affiliation="member")
    say(ann.follow(hall) == "result", "a member follows")
    admin(owner, hall, jid=ann.jid, affiliation="outcast")
    owner.write(hall, "six")
    say(got(ann.hears(2)) == [] and ann.follow(hall) == "error forbidden", "a banned one neither hears nor follows")

    pond = make(owner, "pond")
    say(bob.follow(pond) == "result", "bob follows the pond")
    if server != "ejabberd":
        inside = Person("bob")
        c.join(inside.s, pond, "bob")
        admin(owner, pond, nick="bob", role="none")
        time.sleep(1)
        say(bob.rows(service) == [], "a moderator's kick ends it (ejabberd: it stays)", bob.rows(service))
        inside.s.close()
        bob.follow(pond)
    say(owner.unfollow(pond, "jid='%s'" % bob.jid) == "result" and bob.rows(service) == [], "the owner ends it")
    say(bob.follow(pond) == "result" and bob.unfollow(pond) == "result" and bob.rows(service) == [], "one ends it oneself")
    gone = make(owner, "gone")
    bob.follow(gone)
    owner.ask(gone, "<query xmlns='%s#owner'><destroy/></query>" % MUC)
    time.sleep(1)
    say(bob.rows(service) == [], "a room destroyed is followed by nobody", bob.rows(service))

    # for `after`: carol follows, signs out, and the room goes on
    lake = make(owner, "lake")
    carol = Person("carol")
    say(carol.follow(lake) == "result", "carol follows the lake")
    carol.s.close()
    time.sleep(2)
    for n in range(3):
        owner.write(lake, "while away %d" % n)
    owner.hears(3)
    for p in (owner, ann, bob):
        p.s.close()


def after():
    lake, away = "lake@conference." + domain, ["while away %d" % n for n in range(3)]
    carol = Person("carol", presence=False)
    say(carol.rows("conference." + domain) == [lake + "=carol"], "she follows it still")
    say(carol.archive(lake) == away, "what was said while she was signed out is in her own archive", carol.archive(lake))
    carol.s.write("<presence/>")
    say(got(carol.hears()) == [], "and is not sent once more to a client that has asked for it")
    owner = Person("owner")
    c.join(owner.s, lake, "owner")
    owner.write(lake, "again")
    say(got(carol.hears()) == [("again", "wrapped")], "the next line comes")


def names(person, room):
    """What the room's archive answers: each line's body and every address of a person in it, wherever in the line."""
    person.n += 1
    id_ = "n%d" % person.n
    person.s.write("<iq type='set' id='%s' to='%s'><query xmlns='%s' queryid='x'/></iq>" % (id_, room, MAM))
    lines = {}
    while True:
        el = person.s.read()
        if el is None:
            return "cut off"
        if el.tag == JC + "iq" and el.get("id") == id_:
            return c.outcome(el) if el.get("type") == "error" else lines
        for line in el.iter(JC + "message"):
            body = line.findtext(JC + "body")
            if line is not el and body:
                found = re.findall(r"[\w.-]+@[\w.-]+", ET.tostring(line).decode())
                lines[body] = " ".join(sorted({a.split("@")[0] for a in found if "@conference." not in a}))


def senders(person, room):
    """The same for Openfire, whose archive has one place for it: each line's jid in muc#user's x, whole, and "ofrom" for an
    address of the room's own beside it."""
    person.n += 1
    id_ = "s%d" % person.n
    person.s.write("<iq type='set' id='%s' to='%s'><query xmlns='%s' queryid='x'/></iq>" % (id_, room, MAM))
    lines = {}
    while True:
        el = person.s.read()
        if el is None:
            return "cut off"
        if el.tag == JC + "iq" and el.get("id") == id_:
            return c.outcome(el) if el.get("type") == "error" else lines
        for line in el.iter(JC + "message"):
            body = line.findtext(JC + "body")
            if line is not el and body:
                lines[body] = [i.get("jid") for i in line.findall("{%s#user}x/{%s#user}item" % (MUC, MUC))] + [
                    "ofrom" for a in line.iter("{http://jabber.org/protocol/address}address") if a.get("type") == "ofrom"]


def history(person, room):
    """The lines of the room's history as PERSON, who joins and leaves, is given it."""
    person.s.write("<presence to='%s/%s'><x xmlns='%s'><history maxstanzas='20'/></x></presence>" % (room, person.name, MUC))
    lines = {body: " ".join(sorted({a.split("@")[0] for a in re.findall(r"[\w.-]+@[\w.-]+", ET.tostring(el).decode())} & {"ann", "bob"}))
             for body, how, el in person.hears(3) if how == "room"}
    person.s.write("<presence type='unavailable' to='%s/%s'/>" % (room, person.name))
    person.hears(1)
    return lines


def addresses():
    """Bob writes from outside, ann inside; both claim to be mallory."""
    claim = "<x xmlns='http://jabber.org/protocol/muc#user'><item jid='mallory@example.org' affiliation='owner'/></x>"
    owner, ann, bob, carol = Person("owner"), Person("ann"), Person("bob"), Person("carol")
    glass = make(owner, "glass", whois="anyone")
    c.join(ann.s, glass, "ann")
    say(bob.follow(glass) == "result", "bob follows a room that shows addresses")
    for person, body in ((bob, "outside"), (ann, "inside")):
        person.s.write("<message type='groupchat' to='%s' id='%s'><body>%s</body>%s</message>" % (glass, body, body, claim))
        person.hears(1)
    both = {"outside": "bob", "inside": "ann"}
    # ejabberd shows one his own
    hidden = {"outside": "", "inside": "ann" if server == "ejabberd" else ""}
    # Prosody writes them down for a room that shows them, and gives them while it does, not to moderators
    moderator = both if server != "prosody" else {"outside": "", "inside": ""}

    def asks(person, want, text):
        found = names(person, glass)
        say(found == want, text, found)

    asks(ann, both, "its archive says who wrote each line, inside or outside, and nobody's claim")
    stranger = {"prosody": "error forbidden", "ejabberd": both, "openfire": {"outside": "", "inside": ""}}[server]
    asks(carol, stranger, "a stranger is not told (ejabberd: is)")
    config(owner, glass, persistentroom="1", whois="moderators")
    asks(ann, hidden, "the room hides addresses now: the old lines too")
    found = history(carol, glass)
    say(found == {"outside": "", "inside": ""}, "the history at a join says what the archive says", found)
    asks(owner, moderator, "but to a moderator (Prosody: to nobody)")
    admin(owner, glass, nick="ann", role="moderator")
    ann.hears(1)
    asks(ann, moderator, "ann made a moderator is told (Prosody: is not)")
    admin(owner, glass, nick="ann", role="participant")
    ann.hears(1)
    asks(ann, hidden, "and lowered again is not")
    bob.write(glass, "later")
    bob.hears(1)
    asks(ann, {**hidden, "later": ""}, "nor of a line written since")
    if server == "openfire":
        nobody = {"outside": [], "inside": [], "later": []}
        found, second = senders(owner, glass), senders(Person("owner"), glass)
        say(isinstance(found, dict) and sorted(found) == sorted(nobody) and all(
            len(v) == 1 and v[0].startswith("%s@%s/" % (who, domain)) for who, v in ((w, found[b]) for w, b in
            (("bob", "outside"), ("ann", "inside"), ("bob", "later")))),
            "the owner is told each writer's whole address, once, of the line written since too", found)
        say(second == found, "and so is his device that is not in the room", second)
        found = senders(ann, glass)
        say(found == nobody, "ann finds no address in any place", found)
        ann.s.close()
        found = senders(owner, glass)
        say(isinstance(found, dict) and [x.split("/")[0] for x in found.get("inside", [])] == ["ann@" + domain], "who has left is named still", found)
        config(owner, glass, persistentroom="1", whois="anyone")
        found = senders(carol, glass)
        say(found == nobody, "the room shows addresses again: a stranger still is not told", found)
    for p in (owner, ann, bob, carol):
        p.s.close()


cmd, server, domain = sys.argv[1:4]
{"rooms": rooms, "after": after, "addresses": addresses}[cmd]()
sys.exit(1 if bad else 0)
