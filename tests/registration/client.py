"""Who may register, as a stream meets it, for tests/registration.sh: the same on every server.

  client.py ask HOST DOMAIN           `feature: yes|no` (XEP-0077's in the stream features), then `form: plain`, `form: proof`, `form: picture`
                                      or `form: refused <condition>: <text>`
  client.py ws HOST DOMAIN PATH       the form asked over the WebSocket, port 5443: `form: ...`
  client.py hold HOST DOMAIN SECONDS  a stream that stays, `ready` once it is there

/c.py is tests/xmpp-client.py (C=PATH: elsewhere). PORT (5223) and WS_PORT (5443) are the server's.
"""
import importlib.util
import os
import sys
import time

spec = importlib.util.spec_from_file_location("c", os.environ.get("C", "/c.py"))
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)

PORT, WS_PORT = int(os.environ.get("PORT", 5223)), int(os.environ.get("WS_PORT", 5443))
X, ERR = "{jabber:x:data}", "{urn:ietf:params:xml:ns:xmpp-stanzas}"
REGISTER = "{jabber:iq:register}"
FEATURES = "{http://etherx.jabber.org/streams}features"


def verdict(r):
    if r.get("type") == "error":
        e = r.find("{jabber:client}error")
        cond = next((x.tag.split("}")[1] for x in e if x.tag != ERR + "text"), "?")
        return "refused %s: %s" % (cond, e.findtext(ERR + "text") or "")
    names = [f.get("var") for f in r.iter(X + "field")]
    if "SHA-256" in names:
        return "proof"
    if "ocr" in names:
        return "picture"
    return "plain" if r.find(".//%spassword" % REGISTER) is not None else "?"


def ask(host, domain):
    s = c.Stream(host, PORT, domain)
    f = s.expect(FEATURES)
    print("feature: %s" % ("yes" if f.find("{http://jabber.org/features/iq-register}register") is not None else "no"), flush=True)
    print("form: %s" % verdict(c.ask(s, "<query xmlns='jabber:iq:register'/>", "f1", "get", domain)), flush=True)
    s.close()


def ws(host, domain, path):
    s = c.WebSocket(host, WS_PORT, path, domain)
    s.send("<open xmlns='urn:ietf:params:xml:ns:xmpp-framing' to='%s' version='1.0'/>" % domain)
    while not s.recv().tag.endswith("features"):
        pass
    s.send("<iq xmlns='jabber:client' type='get' id='f1' to='%s'><query xmlns='jabber:iq:register'/></iq>" % domain)
    print("form: %s" % verdict(s.recv()), flush=True)


def hold(host, domain, seconds):
    s = c.Stream(host, PORT, domain)
    s.expect(FEATURES)
    print("ready", flush=True)
    time.sleep(float(seconds))


globals()[sys.argv[1]](*sys.argv[2:])
