"""The CAPTCHA by a picture as clients meet it, for tests/captcha-image.sh: the same on every server.

  picture.py forms DOMAIN OWNER JOINER       the registration's form and a room's challenge, what differs replaced
  picture.py register DOMAIN USER            right, wrong, used up, small letters, many asked for
  picture.py rooms DOMAIN OWNER ONE TWO      a room behind it: in the client, a wrong text, from its page
  picture.py late DOMAIN USER                just before the end of five minutes, and after it
  picture.py hold DOMAIN OWNER JOINER ROOM   prints a challenge's page and its text, waits to be let in (the browser's)

What a person reads off the picture is looked up in /told, where the rig keeps what the program drew. /p.py is
tests/captcha/client.py, whose helpers these are.
"""
import base64
import glob
import hashlib
import http.client
import importlib.util
import socket
import ssl
import sys
import time
import xml.etree.ElementTree as ET
from urllib.parse import urlencode

spec = importlib.util.spec_from_file_location("p", "/p.py")
p = importlib.util.module_from_spec(spec)
spec.loader.exec_module(p)
say, X, FAILED, REGISTER = p.say, p.X, p.FAILED, p.REGISTER
BOB, MEDIA = "{urn:xmpp:bob}data", "{urn:xmpp:media-element}"


def picture(el):
    """The PNG that EL's field `ocr` names, found beside the form as Conversations finds it: by its cid."""
    uri = p.fields(el)["ocr"].findtext(MEDIA + "media/" + MEDIA + "uri")
    data = next(d for d in el.iter(BOB) if "cid:" + d.get("cid") == uri)
    return base64.b64decode(data.text)


def text(png):
    for name in glob.glob("/told/*"):
        with open(name, "rb") as f:
            read, _, drawn = f.read().partition(b"\n")
        if drawn == png:
            return read.decode()
    return "not told"


def web(domain, method, path, values=None):
    con = http.client.HTTPSConnection("127.0.0.1", 5443, timeout=20, context=ssl._create_unverified_context())
    con.request(method, path, urlencode(values) if values else None,
                {"Host": domain + ":5443", "Content-Type": "application/x-www-form-urlencoded"})
    r = con.getresponse()
    return r.status, r.getheader("Content-Type"), r.read()


def ask_form(s):
    r = p.c.ask(s, "<query xmlns='%s'/>" % REGISTER, "sid1")
    return r, r.find(".//%sx" % X)


def send(s, x, user, typed):
    values = {v: p.value(x, v) for v in ("FORM_TYPE", "from", "challenge", "sid")}
    values.update({"username": user, "password": "secret-" + user, "ocr": typed})
    return p.error(p.c.ask(s, "<query xmlns='%s'>%s</query>" % (REGISTER, p.submit(values)), "r%d" % time.time_ns(), "set"))


def shown(el):
    """p.show, with the picture's bytes and name replaced."""
    png = picture(el)
    say(text(png) not in ET.tostring(el, encoding="unicode"), "a picture whose text stands nowhere in the stanza", text(png))
    data = next(d for d in el.iter(BOB) if d.get("cid"))
    cid = data.get("cid")
    data.text = "PNG" if png.startswith(b"\x89PNG") and cid == "sha1+%s@bob.xmpp.org" % hashlib.sha1(png).hexdigest() else "?"
    ocr = p.fields(el)["ocr"]
    ocr[:] = sorted(ocr, key=lambda e: e.tag)       # their order says nothing
    p.show(ET.fromstring(ET.tostring(el, encoding="unicode").replace(cid, "CID")))


def forms(domain, owner, joiner):
    s = p.stream(domain)
    r, _ = ask_form(s)
    r.attrib.pop("from", None)
    shown(r)
    s.close()
    o, j = p.login(owner, domain), p.login(joiner, domain)
    room = "forms@conference." + domain
    p.protect(o, room)
    state, el = p.come(j, room, "nick")
    if state == "asked":
        shown(el)
    else:
        print("no challenge: %s" % state)
    j.close()
    o.close()


def come_from(address):
    """The streams from now on are over IPv4, from ADDRESS."""
    p.c.socket = type("Socket", (), {k: getattr(socket, k) for k in dir(socket) if not k.startswith("__")})
    p.c.socket.create_connection = staticmethod(lambda to, timeout=30, **_: socket.create_connection(("127.0.0.1", to[1]), timeout, (address, 0)))


def register(domain, user):
    come_from("127.0.0.1")
    s = p.stream(domain)
    r, x = ask_form(s)
    png = picture(r)
    read = text(png)
    got = send(s, x, user, read)
    say(got == "result", "who types the picture's text has an account", got)
    got = send(s, x, user + "2", read)
    say(got == "not-allowed: " + FAILED, "a picture is good for one", got)
    s = p.stream(domain)
    r, x = ask_form(s)
    read = text(picture(r))
    got = send(s, x, user + "3", "XXXXX")
    say(got == "not-allowed: " + FAILED, "a wrong text makes none", got)
    got = send(s, x, user + "3", read)
    say(got == "not-allowed: " + FAILED, "and uses the picture up", got)
    r, x = ask_form(s)
    got = send(p.stream(domain), x, user + "4", " %s " % text(picture(r)).lower())
    say(got == "result", "in small letters, with spaces, on another stream", got)
    r, x = ask_form(s)
    png, ident = picture(r), p.value(x, "challenge")
    url = p.value(x, "captcha-fallback-url")
    say(url == "https://%s:5443/captcha/%s/image" % (domain, ident), "the form names the picture's address", url)
    status, kind, body = web(domain, "GET", "/captcha/%s/image" % ident)
    say((status, kind) == (200, "image/png") and body == png, "there is the same picture", "%s %s" % (status, kind))
    say(web(domain, "GET", "/captcha/%s/image" % ident)[2] == png, "and again")
    status, _, body = web(domain, "GET", "/captcha/" + ident)
    say(status == 200 and (ident + "/image").encode() in body and b"<form" not in body and text(png).encode() not in body,
        "its page shows it and has no form: the text goes into the app", str(status))
    got = send(s, x, user + "5", text(png))
    say(got == "result", "after a look at it the account is made all the same", got)
    say(web(domain, "GET", "/captcha/%s/image" % ident)[0] == 404, "then the picture is gone")
    time.sleep(61)      # what was asked for so far no longer counts
    s, n, r = p.stream(domain), 0, None
    begun = time.time()
    while n < 70:
        r, _ = ask_form(s)
        if r.get("type") == "error":
            break
        n += 1
    say(n == 60 and p.error(r) == "resource-constraint: Too many CAPTCHA requests", "sixty pictures a minute for an address, no more",
        "%d in %.0f s, then %s" % (n, time.time() - begun, p.error(r)))
    come_from("127.0.0.9")
    r, x = ask_form(p.stream(domain))
    say(x is not None, "and another address still gets one", p.error(r))
    come_from("127.0.0.1")
    time.sleep(61)
    r, x = ask_form(p.stream(domain))
    say(x is not None, "a minute on there are new ones", p.error(r))


def typed(s, room, message, read):
    x = message.find("{%s}captcha/%sx" % (p.CAPTCHA, X))
    values = {v: p.value(x, v) for v in ("FORM_TYPE", "from", "challenge", "sid")}
    values["ocr"] = read
    return p.error(p.c.ask(s, "<captcha xmlns='%s'>%s</captcha>" % (p.CAPTCHA, p.submit(values)), "a%d" % time.time_ns(), "set", room))


def rooms(domain, owner, one, two):
    room = "pictures@conference." + domain
    o, a, b = p.login(owner, domain), p.login(one, domain), p.login(two, domain)
    p.protect(o, room)
    state, el = p.come(a, room, one)
    say(state == "asked", "a stranger is asked", state)
    got = typed(a, room, el, "XXXXXX")
    out = p.until(a, p.challenge_or_presence(room)) or ("nothing", None)
    say(got == "not-allowed: " + FAILED and out[0] == "out", "a wrong text does not let in", "%s, %s" % (got, out[0]))
    state, el = p.come(a, room, one)
    got = typed(a, room, el, text(picture(el)).lower())
    out = p.until(a, p.challenge_or_presence(room)) or ("nothing", None)
    say(got == "result" and out[0] == "in", "the right one does", "%s, %s" % (got, out[0]))
    p.leave(a, room, one)
    state, _ = p.come(a, room, one)
    say(state == "in", "and the next time she is not asked", state)
    state, el = p.come(b, room, two)
    ident = p.value(el, "challenge")
    status, _, body = web(domain, "GET", "/captcha/" + ident)
    say(status == 200 and b"name='key'" in body.replace(b'"', b"'"), "a room's page has a field", str(status))
    status = web(domain, "POST", "/captcha/" + ident, {"id": ident, "key": text(picture(el))})[0]
    out = p.until(b, p.challenge_or_presence(room)) or ("nothing", None)
    say(status == 200 and out[0] == "in", "and the text sent from there lets him in", "%s, %s" % (status, out[0]))
    say(web(domain, "POST", "/captcha/" + ident, {"id": ident, "key": "XXXXXX"})[0] == 404, "once")
    for s in (o, a, b):
        s.close()


def late(domain, user):
    s, t = p.stream(domain), p.stream(domain)
    r, x = ask_form(s)
    q, y = ask_form(t)
    begun = time.time()
    time.sleep(280)
    got = send(p.stream(domain), x, user, text(picture(r)))
    say(got == "result", "after %.0f s it is still good" % (time.time() - begun), got)
    time.sleep(max(0, 302 - (time.time() - begun)))
    got = send(p.stream(domain), y, user + "2", text(picture(q)))
    say(got == "not-allowed: " + FAILED, "after five minutes it is not", got)


def hold(domain, owner, joiner, room):
    o, j = p.login(owner, domain), p.login(joiner, domain)
    p.protect(o, room)
    _, el = p.come(j, room, joiner)
    print("page: %s" % el.findtext(".//{jabber:x:oob}url"), flush=True)
    print("text: %s" % text(picture(el)), flush=True)
    out = p.until(j, p.challenge_or_presence(room), 90) or ("nothing", None)
    print("then: %s" % out[0], flush=True)


globals()[sys.argv[1]](*sys.argv[2:])
sys.exit(1 if p.bad else 0)
