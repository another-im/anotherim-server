"""Messages to somebody signed out, for tests/offline-copies.sh. An account's password is secret-NAME; the server is localhost:5223.

  client.py send DOMAIN FROM TO TAG COUNT [resume]   TAG-1 ... TAG-COUNT as chat messages
  client.py in DOMAIN NAME ask|plain [SECONDS [FROM TAG COUNT]]
        signs in; ask: reads the whole archive before its presence, as another.im's apps do. FROM writes COUNT meanwhile.
        Prints `live: ...` what came by itself, `archive: ...` what was read there, by their bodies in order
  client.py dies DOMAIN NAME FROM BODY               asks the archive, then hears nothing more; BODY is written to it; its connection is
                                                     cut and its device signs in anew at once, without asking: `live: ...`
"""
import importlib.util
import sys
import time
import uuid
from xml.sax.saxutils import escape, quoteattr

spec = importlib.util.spec_from_file_location("c", "/c.py")
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)
JC, MAM, RSM = "{jabber:client}", "urn:xmpp:mam:2", "http://jabber.org/protocol/rsm"


def login(domain, name, **more):
    return c.sasl2_password("localhost", 5223, "%s@%s" % (name, domain), "secret-" + name, more.pop("agent", str(uuid.uuid4())), **more)[0]


def send(domain, from_, to, tag, count):
    s = login(domain, from_)
    s.write("<presence/>")
    for n in range(1, int(count) + 1):
        s.write("<message to='%s@%s' type='chat' id='%s-%d'><body>%s-%d</body></message>" % (to, domain, tag, n, tag, n))
        if n % 200 == 0:
            c.ask(s, "<ping xmlns='urn:xmpp:ping'/>", "p%d" % n, "get", domain)
    c.ask(s, "<ping xmlns='urn:xmpp:ping'/>", "last", "get", domain)
    s.close()


def archive(s):
    found, after = [], ""
    while True:
        id_ = "a%d" % time.time_ns()
        s.write("<iq type='set' id='%s'><query xmlns='%s'><set xmlns='%s'><max>200</max>%s</set></query></iq>" % (id_, MAM, RSM, after))
        while True:
            el = s.read()
            if el.tag == JC + "iq" and el.get("id") == id_:
                break
            found += [m.findtext(JC + "body") for m in el.iter(JC + "message") if m is not el and m.findtext(JC + "body")]
        fin = el.find("{%s}fin" % MAM)
        last = fin.findtext("{%s}set/{%s}last" % (RSM, RSM))
        if fin.get("complete") == "true" or not last:
            return found
        after = "<after>%s</after>" % escape(last)


def live(s, seconds):
    got, until = [], time.time() + seconds
    while time.time() < until:
        el = s.read(max(0.1, until - time.time()))
        if el is not None and el.tag == JC + "message" and el.findtext(JC + "body"):
            got.append(el.findtext(JC + "body"))
            until = max(until, time.time() + 2)
        elif el is not None and el.tag.endswith("}r"):
            s.write("<a xmlns='urn:xmpp:sm:3' h='0'/>")
    return got


def sign_in(domain, name, how, seconds="4", from_="", tag="", count="0"):
    s = login(domain, name)
    if how == "ask":
        print("archive: " + " ".join(archive(s)), flush=True)
    s.write("<presence/>")
    if from_:
        time.sleep(1)
        send(domain, from_, name, tag, count)
    print("live: " + " ".join(live(s, float(seconds))), flush=True)
    s.close()


def dies(domain, name, from_, body):
    agent = str(uuid.uuid4())
    enable = "<enable xmlns='urn:xmpp:sm:3' resume='true'/>"
    s = login(domain, name, agent=agent, bind_extra=enable)
    archive(s)
    s.write("<presence/>")
    time.sleep(1)
    send(domain, from_, name, body, "1")
    s.sock.close()
    s = login(domain, name, agent=agent, bind_extra=enable)
    s.write("<presence/>")
    print("live: " + " ".join(live(s, 6)), flush=True)
    s.close()


{"send": send, "in": sign_in, "dies": dies}[sys.argv[1]](*sys.argv[2:])
