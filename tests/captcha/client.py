"""The proof of work as clients meet it, for tests/captcha.sh: the same on every server.

  client.py forms DOMAIN OWNER JOINER          the registration's form and a room's challenge, what differs from run to run
                                               replaced (ID, LABEL)
  client.py register DOMAIN USER               refused without a proof, with a wrong one, with one used up; then registered
  client.py rooms DOMAIN OWNER ONE TWO THREE   a room behind it, step by step
  client.py kept DOMAIN OWNER ROOM GUEST       ROOM is still behind it; GUEST is asked
  client.py late DOMAIN OWNER JOINER           a challenge nobody answers
  client.py invited DOMAIN INVITER ONE TWO     INVITER invites ONE, who registers and invites TWO
  client.py timeout DOMAIN USER1 USER2         two registrations of one address
  client.py guest DOMAIN OWNER                 a guest, who has solved a proof of work to come in, at a room's door
  client.py component DOMAIN SECRET OWNER      joins by somebody of push.DOMAIN, an address of no session here

Prints `ok TEXT` or `FAIL TEXT` lines (`forms`: the XML). An account's password is secret-NAME. /c.py is
tests/xmpp-client.py. The server is localhost: 5223, and 5347 for the component.
"""
import hashlib
import importlib.util
import socket
import sys
import time
import uuid
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape, quoteattr

spec = importlib.util.spec_from_file_location("c", "/c.py")
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)

X, ERR = "{jabber:x:data}", "{urn:ietf:params:xml:ns:xmpp-stanzas}"
MUC, CAPTCHA, REGISTER = "http://jabber.org/protocol/muc", "urn:xmpp:captcha", "jabber:iq:register"
OPTION = "captcha_protected"
FAILED = "The CAPTCHA verification has failed"
bad = 0


def say(ok, text, detail=""):
    global bad
    bad += not ok
    print("%s %s%s" % ("ok" if ok else "FAIL", text, " (%s)" % detail if detail and not ok else ""), flush=True)


def login(name, domain):
    s, _ = c.sasl2_password("localhost", 5223, "%s@%s" % (name, domain), "secret-" + name, str(uuid.uuid4()))
    return s


def fields(x):
    return {f.get("var"): f for f in x.iter(X + "field") if f.get("var")}


def value(x, var):
    return fields(x)[var].findtext(X + "value") or ""


def solved(prefix, label):
    return prefix + c.pow_solve(prefix, label)


def solution(x):
    return solved(value(x, "from"), fields(x)["SHA-256"].get("label"))


def submit(values):
    return "<x xmlns='jabber:x:data' type='submit'>%s</x>" % "".join(
        "<field var=%s><value>%s</value></field>" % (quoteattr(k), escape(v)) for k, v in values.items())


def error(el):
    """`condition: text` of an error, or its type."""
    err = next((e for e in el if e.tag.endswith("}error")), None)
    if err is None:
        return el.get("type") or "available"
    return "%s: %s" % (" ".join(e.tag[len(ERR):] for e in err if e.tag.startswith(ERR) and e.tag != ERR + "text"),
                       err.findtext(ERR + "text") or "")


def until(s, what, seconds=10):
    end = time.time() + seconds
    while time.time() < end:
        el = s.read(max(0.1, end - time.time()))
        if el is None:
            return None
        got = what(el)
        if got is not None:
            return got
    return None


def challenge_or_presence(room):
    """The next challenge of ROOM's (`asked`, the message), or its word on us: `in`, `out` (refused) or `left`."""
    def what(el):
        if el.get("from", "").partition("/")[0] != room:
            return None
        if el.tag.endswith("}message") and el.find("{%s}captcha" % CAPTCHA) is not None:
            return "asked", el
        if el.tag.endswith("}presence"):
            if el.get("type") == "error":
                return "out", el
            if any(st.get("code") == "110" for st in el.iter("{%s#user}status" % MUC)):
                return ("left" if el.get("type") else "in"), el
        return None
    return what


def come(s, room, nick, inner=""):
    s.write("<presence id='j-%s' to=%s><x xmlns='%s'>%s</x></presence>" % (nick, quoteattr("%s/%s" % (room, nick)), MUC, inner))
    while True:
        got = until(s, challenge_or_presence(room)) or ("nothing", None)
        if got[0] != "left":    # of the time before
            return got


def leave(s, room, nick):
    s.write("<presence type='unavailable' to=%s/>" % quoteattr("%s/%s" % (room, nick)))
    until(s, lambda el: True if (challenge_or_presence(room)(el) or "")[:1] == ("left",) else None, 5)


def answer(s, room, message, text=None):
    x = message.find("{%s}captcha/%sx" % (CAPTCHA, X))
    values = {v: value(x, v) for v in ("FORM_TYPE", "from", "challenge", "sid")}
    values["SHA-256"] = solution(x) if text is None else text
    return error(c.ask(s, "<captcha xmlns='%s'>%s</captcha>" % (CAPTCHA, submit(values)), "a%d" % time.time_ns(), "set", room))


def config(s, room, **values):
    form = {"FORM_TYPE": MUC + "#roomconfig"}
    form.update({k.replace("_x_", "#"): v for k, v in values.items()})
    return error(c.ask(s, "<query xmlns='%s#owner'>%s</query>" % (MUC, submit(form)), "f%d" % time.time_ns(), "set", room))


def option(s, room):
    r = c.ask(s, "<query xmlns='%s#owner'/>" % MUC, "o%d" % time.time_ns(), "get", room)
    f = fields(r).get(OPTION)
    return None if f is None else {"true": "1", "false": "0"}.get(f.findtext(X + "value"), f.findtext(X + "value"))


def protect(s, room, nick="owner"):
    c.join(s, room, nick)
    config(s, room)
    return config(s, room, captcha_protected="1")


def stream(domain):
    s = c.Stream("localhost", 5223, domain)
    s.expect("{http://etherx.jabber.org/streams}features")
    return s


def reg_form(s):
    r = c.ask(s, "<query xmlns='%s'/>" % REGISTER, "sid1")
    return r, r.find(".//%sx" % X)


def reg_send(s, x, user, proof=None):
    values = {v: value(x, v) for v in fields(x)}
    values.update({"username": user, "password": "secret-" + user, "SHA-256": solution(x) if proof is None else proof})
    if proof == "":
        del values["SHA-256"]
    return error(c.ask(s, "<query xmlns='%s'>%s</query>" % (REGISTER, submit(values)), "r%d" % time.time_ns(), "set"))


def show(el, room=""):
    """EL as sorted, indented XML without its addresses' changing parts."""
    x = next(el.iter(X + "x"))
    text = ET.tostring(el, encoding="unicode")
    text = text.replace(value(x, "challenge"), "ID")
    el = ET.fromstring(text)
    fields(el)["SHA-256"].set("label", "LABEL")
    el.attrib.pop("to", None)
    for e in el.iter():
        e.attrib.pop("{http://www.w3.org/XML/1998/namespace}lang", None)
    if el.tag.endswith("}message"):
        el[:] = sorted(el, key=lambda e: e.tag)     # their order says nothing

    def walk(e, depth):
        ns, _, tag = e.tag[1:].partition("}")
        attrs = "".join(" %s=%s" % (k, quoteattr(v)) for k, v in sorted(e.attrib.items()))
        print("%s%s {%s}%s%s" % ("  " * depth, tag, ns, attrs, " " + (e.text or "").strip() if (e.text or "").strip() else ""), flush=True)
        for child in e:
            walk(child, depth + 1)
    walk(el, 0)


def forms(domain, owner, joiner):
    s = stream(domain)
    r, x = reg_form(s)
    r.attrib.pop("from", None)
    show(r)
    s.close()
    o, j = login(owner, domain), login(joiner, domain)
    room = "forms@conference." + domain
    protect(o, room)
    state, el = come(j, room, "nick")
    if state == "asked":
        show(el)
    else:
        print("no challenge: %s" % state)
    j.close()
    o.close()


def register(domain, user):
    s = stream(domain)
    r = c.ask(s, "<query xmlns='%s'><username>%s</username><password>x</password></query>" % (REGISTER, user), "p", "set")
    say(error(r).startswith("not-allowed"), "no account without the form", error(r))
    _, x = reg_form(s)
    got = reg_send(s, x, user, "")
    say(got.startswith("bad-request"), "nor by the form without its proof", got)
    _, x = reg_form(s)
    got = reg_send(s, x, user, value(x, "from") + c.pow_wrong(value(x, "from"), fields(x)["SHA-256"].get("label")))
    say(got == "not-allowed: " + FAILED, "nor with a wrong one", got)
    got = reg_send(s, x, user)
    say(got == "not-allowed: " + FAILED, "which used the challenge up: its right answer comes too late", got)
    other = stream(domain)
    _, x = reg_form(other)
    got = reg_send(other, x, user)
    say(got == "result", "with the proof the account is made", got)
    got = reg_send(other, x, user + "2")
    say(got.startswith("not-allowed"), "one proof is good for one account", got)


def rooms(domain, owner, one, two, three):
    room = "steps@conference." + domain
    o, a, b, d = (login(n, domain) for n in (owner, one, two, three))
    c.join(o, room, "owner")
    config(o, room)
    say(option(o, room) == "0", "the owner's form has the option, off", str(option(o, room)))
    state, _ = come(d, room, "early")
    say(state == "in", "without it nobody is asked", state)
    leave(d, room, "early")
    got = config(o, room, captcha_protected="1")
    say(got == "result" and option(o, room) == "1", "it is turned on, and the form says so", got)

    state, asked = come(a, room, "one")
    say(state == "asked", "a stranger to the room is asked", state)
    a.write("<message type='groupchat' to=%s><body>before the answer</body></message>" % quoteattr(room))
    seen = until(o, lambda el: el if "one" in el.get("from", "") or "before the answer" in ET.tostring(el, encoding="unicode") else None, 2)
    say(seen is None, "and until the answer the room hears nothing of them")
    got = answer(a, room, asked)
    say(got == "result", "the answer is taken", got)
    state, _ = until(a, challenge_or_presence(room)) or ("nothing", None)
    say(state == "in", "and the join goes on by itself", state)
    seen = until(o, lambda el: el if el.get("from") == room + "/one" else None, 5)
    say(seen is not None, "the room sees them come")
    a2 = login(one, domain)
    state, _ = come(a2, room, "one-too")
    say(state == "in", "their second device is not asked", state)
    a2.close()
    a.close()
    time.sleep(1)
    a = login(one, domain)
    state, _ = come(a, room, "one")
    say(state == "in", "nor are they when they come again", state)

    state, el = come(b, room, "one")
    say(state == "out" and error(el).startswith("conflict"), "a nick that is taken is refused before anything is asked", state)
    state, asked = come(b, room, "two")
    got = answer(b, room, asked, "nonsense")
    say(got == "not-allowed: " + FAILED, "a wrong answer is refused", got)
    state, el = until(b, challenge_or_presence(room)) or ("nothing", None)
    say(state == "out" and error(el) == "not-authorized: " + FAILED and el.get("from") == room + "/two", "and the join with it",
        "%s %s" % (state, error(el) if el is not None else ""))
    got = answer(b, room, asked)
    say(got == "not-allowed: " + FAILED, "after which the right one is too late", got)
    _, first = come(b, room, "two")
    _, second = come(b, room, "two")
    got = answer(b, room, first)
    say(got == "not-allowed: " + FAILED, "of two tries the first one's challenge is gone", got)
    got = answer(b, room, second)
    state, _ = until(b, challenge_or_presence(room)) or ("nothing", None)
    say(got == "result" and state == "in", "and the second one's lets them in", "%s, %s" % (got, state))
    got = error(c.ask(o, "<query xmlns='%s#admin'><item nick='two' role='none'/></query>" % MUC, "k1", "set", room))
    state, _ = until(b, challenge_or_presence(room)) or ("nothing", None)
    say(got == "result" and state == "left", "put out of the room", "%s, %s" % (got, state))
    state, asked = come(b, room, "two")
    say(state == "asked", "they are asked again", state)

    def affiliation(name, what):
        return error(c.ask(o, "<query xmlns='%s#admin'><item jid='%s@%s' affiliation='%s'/></query>" % (MUC, name, domain, what),
                           "m%d" % time.time_ns(), "set", room))
    affiliation(three, "member")
    state, _ = come(d, room, "three")
    say(state == "in", "a member is not asked", state)
    leave(d, room, "three")
    affiliation(three, "outcast")
    state, el = come(d, room, "three")
    say(state == "out" and error(el).startswith("forbidden"), "who is banned is refused, not asked", state)
    affiliation(three, "none")

    config(o, room, muc_x_roomconfig_passwordprotectedroom="1", muc_x_roomconfig_roomsecret="word")
    state, el = come(d, room, "three")
    say(state == "out" and error(el).startswith("not-authorized"), "a room with a password asks for that instead", state)
    state, _ = come(d, room, "three", "<password>word</password>")
    say(state == "in", "and lets in who has it", state)
    leave(d, room, "three")
    config(o, room, muc_x_roomconfig_passwordprotectedroom="0", muc_x_roomconfig_roomsecret="", captcha_protected="0")
    b2 = login(two, domain)
    state, _ = come(b2, room, "two")
    say(state == "in" and option(o, room) == "0", "turned off again nobody is asked", state)
    r = c.ask(o, "<captcha xmlns='%s'>%s</captcha>" % (CAPTCHA, submit({"FORM_TYPE": CAPTCHA})), "e1", "set", room)
    say(error(r) == "bad-request: Incorrect CAPTCHA submit", "an answer that is none", error(r))


def kept(domain, owner, room, guest):
    o, g = login(owner, domain), login(guest, domain)
    c.join(o, room, "owner")
    say(option(o, room) == "1", "the option is still on", str(option(o, room)))
    state, _ = come(g, room, "guest")
    say(state == "asked", "and strangers are asked", state)


def late(domain, owner, joiner):
    room = "late@conference." + domain
    o, j = login(owner, domain), login(joiner, domain)
    protect(o, room)
    state, asked = come(j, room, "late")
    t = time.time()
    while time.time() < t + 105:    # a server ends a stream that says nothing
        for s in (o, j):
            c.ask(s, "<ping xmlns='urn:xmpp:ping'/>", "p%d" % time.time_ns(), "get", domain)
        time.sleep(10)
    state, el = until(j, challenge_or_presence(room), 30) or ("nothing", None)
    took = time.time() - t
    say(state == "out" and error(el) == "not-authorized: " + FAILED and 115 < took < 130, "a challenge nobody answers fails the join after two minutes",
        "%s after %d s" % (state, took))
    got = answer(j, room, asked)
    say(got == "not-allowed: " + FAILED, "and is gone", got)


def token(s, domain):
    r = c.ask(s, "<command xmlns='http://jabber.org/protocol/commands' node='urn:xmpp:invite#invite' action='execute'/>", "i1", "set", domain)
    uri = next((v.text for v in r.iter(X + "value") if (v.text or "").startswith("xmpp:")), "")
    return uri.partition("preauth=")[2].partition(";")[0]


def by_token(domain, code):
    s = stream(domain)
    r = c.ask(s, "<preauth xmlns='urn:xmpp:pars:0' token=%s/>" % quoteattr(code), "pa", "set")
    say(r.get("type") == "result", "the invitation is taken", error(r))
    return s, reg_form(s)


def invited(domain, inviter, one, two):
    s, (r, x) = by_token(domain, token(login(inviter, domain), domain))
    say((x is None or "SHA-256" not in fields(x)) and r.find(".//{%s}username" % REGISTER) is not None,    # (Prosody's answer has a form as well)
        "who is invited is asked for a name and a password alone")
    r = c.ask(s, "<query xmlns='%s'><username>%s</username><password>secret-%s</password></query>" % (REGISTER, one, one), "r1", "set")
    say(error(r) == "result", "and registers", error(r))
    s, (r, x) = by_token(domain, token(login(one, domain), domain))
    say(x is not None and "SHA-256" in fields(x), "whom they invite in turn is asked for the proof of work once")
    got = error(c.ask(s, "<query xmlns='%s'><username>%s</username><password>x</password></query>" % (REGISTER, two), "r2", "set"))
    say(got.startswith("not-allowed"), "and cannot leave it out", got)
    got = reg_send(s, x, two) if x is not None else "no form"
    say(got == "result", "and registers with it", got)


def timeout(domain, user1, user2):
    s = stream(domain)
    _, x = reg_form(s)
    say(reg_send(s, x, user1, "nonsense").startswith("not-allowed"), "a try without the proof")
    s = stream(domain)
    _, x = reg_form(s)
    got = reg_send(s, x, user1)
    say(got == "result", "is not counted: the first account of the address is made", got)
    s = stream(domain)
    _, x = reg_form(s)
    got = reg_send(s, x, user2)
    say(got == "resource-constraint: Users are not allowed to register accounts so quickly", "the second is not, solved proof or no", got)


def guest(domain, owner):
    room = "guests@conference." + domain
    o = login(owner, domain)
    protect(o, room)
    try:
        g, _, proof = c.anonymous_login("localhost", 5223, domain)
    except c.Refused as e:
        return say(False, "a guest is let in", str(e))
    say(proof is not None, "a guest has solved a proof of work to come in")
    state, asked = come(g, room, "guest")
    say(state == "asked", "and is asked at the room's door like anybody else", state)
    if state == "asked":
        got = answer(g, room, asked)
        state, _ = until(g, challenge_or_presence(room)) or ("nothing", None)
        say(got == "result" and state == "in", "and comes in with the answer", "%s %s" % (got, state))


class Component:
    """The component NAME's stream (XEP-0114), read as c.Stream is."""

    def __init__(self, name, port, secret):
        self.sock = socket.create_connection(("localhost", port), timeout=30)
        self.parser = ET.XMLPullParser(events=("start", "end"))
        self.depth, self.ready = 0, []
        self.write("<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' "
                   "xmlns:stream='http://etherx.jabber.org/streams' to='%s'>" % name)
        self.id = None
        while self.id is None:
            self.feed(30)
        self.write("<handshake>%s</handshake>" % hashlib.sha1((self.id + secret).encode()).hexdigest())
        if not self.read(30).tag.endswith("handshake"):
            raise RuntimeError("no handshake")

    def write(self, data):
        self.sock.sendall(data.encode())

    def feed(self, seconds):
        self.sock.settimeout(seconds)
        data = self.sock.recv(65536)
        if not data:
            raise EOFError("the component's stream is closed")
        self.parser.feed(data)
        for event, el in self.parser.read_events():
            if event == "start":
                self.depth += 1
                if self.depth == 1:
                    self.id = el.get("id")
            else:
                self.depth -= 1
                if self.depth == 1:
                    self.ready.append(el)

    def read(self, seconds=30):
        while not self.ready:
            try:
                self.feed(seconds)
            except TimeoutError:
                return None
        return self.ready.pop(0)


def component(domain, part, port, secret, owner):
    room = "far@conference." + domain
    o = login(owner, domain)
    protect(o, room)
    p = Component("%s.%s" % (part, domain), int(port), secret)
    me = "somebody@%s.%s/r" % (part, domain)

    def go(nick):
        p.write("<presence id='j' from='%s' to='%s/%s'><x xmlns='%s'/></presence>" % (me, room, nick, MUC))
        return until(p, challenge_or_presence(room)) or ("nothing", None)

    def reply(message, text=None):
        x = message.find("{%s}captcha/%sx" % (CAPTCHA, X))
        values = {v: value(x, v) for v in ("FORM_TYPE", "from", "challenge", "sid")}
        values["SHA-256"] = solution(x) if text is None else text
        p.write("<iq type='set' id='a' from='%s' to='%s'><captcha xmlns='%s'>%s</captcha></iq>" % (me, room, CAPTCHA, submit(values)))
        el = until(p, lambda el: el if el.tag.endswith("}iq") and el.get("id") == "a" else None)
        return "nothing" if el is None else error(el)

    state, el = go("owner")
    say(state == "out" and error(el).startswith("conflict"), "a taken nick is refused to somebody without a session here too", state)
    state, asked = go("far")
    say(state == "asked", "they are asked", state)
    got = reply(asked, "nonsense")
    state, el = until(p, challenge_or_presence(room)) or ("nothing", None)
    say(got.startswith("not-allowed") and state == "out" and error(el).startswith("not-authorized"), "a wrong answer refuses them", "%s %s" % (got, state))
    state, asked = go("far")
    got = reply(asked) if state == "asked" else state
    state, _ = until(p, challenge_or_presence(room)) or ("nothing", None)
    say(got == "result" and state == "in", "the right one lets them in", "%s %s" % (got, state))


if __name__ == "__main__":
    {f.__name__: f for f in (forms, register, rooms, kept, late, invited, timeout, guest, component)}[sys.argv[1]](*sys.argv[2:])
    sys.exit(1 if bad else 0)
