# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
"""orderly-stop.py DOMAIN RUN SECRET (tests/orderly-stop.sh): a component, a client with stream management and
two over BOSH write to three people without a pause, each asking after each message; until the server is gone. What was
confirmed and who got what, as JSON."""
import http.client, importlib.util, json, ssl, sys, threading, time, socket, hashlib
import xml.etree.ElementTree as ET
spec = importlib.util.spec_from_file_location("c", "/c.py"); c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
D, RUN, SECRET = sys.argv[1:4]
H = "openfire"; T0 = time.time(); now = lambda: round(time.time(), 4)
sent, acked, got, gone = {}, {}, {}, {}
WHO = ["live", "away", "sm"]          # signed in without XEP-0198; not signed in; signed in with it
def listen(name, sm):
    s, _ = c.sasl2_password(H, 5223, "%s@%s" % (name, D), "pw-" + name, "0000-" + name, bind_extra="<enable xmlns='urn:xmpp:sm:3'/>" if sm else "")
    s.write("<presence/>"); ready.release(); n = 0
    try:
        while True:
            e = s.read(60)
            if e is None: continue
            if e.tag == "{urn:xmpp:sm:3}r": s.write("<a xmlns='urn:xmpp:sm:3' h='%d'/>" % n); continue
            if e.tag.startswith("{jabber:client}"): n += 1
            if e.tag == "{jabber:client}iq" and e.get("type") == "get": s.write("<iq type='result' id='%s' to='%s'/>" % (e.get("id"), D))
            b = e.findtext("{jabber:client}body")
            if b and b.startswith("k%s-" % RUN): got.setdefault(b, now())
    except (EOFError, OSError, Exception) as x: gone[name] = [now(), str(x)[:80]]
ready = threading.Semaphore(0); stop = threading.Event()
for name, sm in (("live", False), ("sm", True)): threading.Thread(target=listen, args=(name, sm), daemon=True).start()
ready.acquire(); ready.acquire()
def pace(n, answered):                 # no more than 50 unanswered
    while n - answered() > 50 and not stop.is_set(): time.sleep(0.0005)
    time.sleep(0.002)
def component():
    k = socket.create_connection((H, 5347), 30); k.sendall(("<stream:stream xmlns='jabber:component:accept' xmlns:stream='http://etherx.jabber.org/streams' to='gw.%s'>" % D).encode())
    p = ET.XMLPullParser(("start", "end")); st = {"depth": 0, "last": -1, "up": False}; lock = threading.Lock()
    def w(x):
        with lock: k.sendall(x.encode())
    def reader():
        try:
            k.settimeout(None)
            while True:
                d = k.recv(65536)
                if not d: raise EOFError("closed")
                p.feed(d)
                for ev, e in p.read_events():
                    if ev == "start":
                        st["depth"] += 1
                        if st["depth"] == 1: w("<handshake>%s</handshake>" % hashlib.sha1((e.get("id") + SECRET).encode()).hexdigest())
                        continue
                    st["depth"] -= 1
                    if st["depth"] != 1: continue
                    if e.tag.endswith("handshake"): st["up"] = True
                    elif e.tag.endswith("}iq") and e.get("type") == "get":
                        q = "<query xmlns='http://jabber.org/protocol/disco#info'><identity category='gateway' type='matrix' name='gw'/><feature var='http://jabber.org/protocol/disco#info'/></query>" if e.find("{http://jabber.org/protocol/disco#info}query") is not None else ""
                        w("<iq type='result' id='%s' from='%s' to='%s'>%s</iq>" % (e.get("id"), e.get("to"), e.get("from"), q))
                    elif e.tag.endswith("}iq") and e.get("id", "").startswith("p") and e.get("type") == "result":
                        n = int(e.get("id")[1:]); st["last"] = n; acked["k%s-g-%d" % (RUN, n)] = now()
        except Exception as x: gone["component"] = [now(), str(x)[:80]]; stop.set()
    threading.Thread(target=reader, daemon=True).start()
    while not st["up"]: time.sleep(0.01)
    time.sleep(2); n = 0; go.wait()
    try:
        while not stop.is_set():
            b = "k%s-g-%d" % (RUN, n)
            w("<message type='chat' id='%s' from='p@gw.%s' to='%s@%s'><body>%s</body></message><iq type='get' id='p%d' from='gw.%s' to='%s'><ping xmlns='urn:xmpp:ping'/></iq>" % (b, D, WHO[n % 3], D, b, n, D, D))
            sent[b] = now(); n += 1; pace(n, lambda: st["last"])
    except OSError: pass
def client():
    s, _ = c.sasl2_password(H, 5223, "bob@" + D, "pw-bob", "0000-bob", bind_extra="<enable xmlns='urn:xmpp:sm:3'/>")
    st = {"h": 0}; order = []; lock = threading.Lock()
    def w(x):
        with lock: s.write(x)
    def reader():
        n = 0
        try:
            while True:
                try: e = s.read(60)
                except BlockingIOError: continue        # the writer is at the same TLS socket
                if e is None: continue
                if e.tag == "{urn:xmpp:sm:3}a":
                    h = int(e.get("h"))
                    for b in order[st["h"]:h]:
                        if b: acked[b] = now()
                    st["h"] = max(h, st["h"])
                elif e.tag == "{urn:xmpp:sm:3}r": w("<a xmlns='urn:xmpp:sm:3' h='%d'/>" % n)
                elif e.tag.startswith("{jabber:client}"): n += 1
        except Exception as x: gone["client"] = [now(), str(x)[:80]]; stopc.set()
    stopc = threading.Event(); order.append(None); w("<presence/>"); threading.Thread(target=reader, daemon=True).start()
    n = 0; go.wait()
    try:
        while not stopc.is_set():
            b = "k%s-c-%d" % (RUN, n); order.append(b)
            w("<message type='chat' id='%s' to='%s@%s'><body>%s</body></message><r xmlns='urn:xmpp:sm:3'/>" % (b, WHO[n % 3], D, b))
            sent[b] = now(); n += 1
            while n - st["h"] > 50 and not stopc.is_set(): time.sleep(0.0005)
            time.sleep(0.002)
    except OSError: pass
def bosh(k):                          # a request at a time, on one connection; the answer to the ping in it confirms
    ctx = ssl.create_default_context(); ctx.check_hostname = False; ctx.verify_mode = ssl.CERT_NONE
    for _ in range(30):                # its port may open a moment late
        try: s = c.sasl1_password("bosh:/http-bind/@" + H, 5443, "web%d@%s" % (k, D), "pw-web%d" % k); break
        except OSError: time.sleep(1)
    h = http.client.HTTPSConnection(H, 5443, timeout=60, context=ctx); n = 0
    def ask(data, attrs=""):
        s.rid += 1
        h.request("POST", "/http-bind/", "<body xmlns='http://jabber.org/protocol/httpbind' rid='%d' sid='%s' %s>%s</body>" % (s.rid, s.sid, attrs, data), {"Content-Type": "text/xml; charset=utf-8"})
        a = h.getresponse(); t = a.read()
        if a.status != 200: raise EOFError("HTTP %d" % a.status)
        return ET.fromstring(t)
    def until(data, name, attrs=""):
        body = ask(data, attrs)
        while not any(e.tag.endswith("}" + name) for e in body): body = ask("")
    until("", "features", "to='%s' xml:lang='en' xmpp:restart='true' xmlns:xmpp='urn:xmpp:xbosh'" % D)
    until("<iq xmlns='jabber:client' type='set' id='bind'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><resource>w</resource></bind></iq>", "iq")
    ask("<presence xmlns='jabber:client'/>"); boshed.release(); go.wait()
    try:
        while True:
            b = "k%s-b-%d" % (RUN, 3 * (2 * n + k) + n % 3); sent[b] = now()
            data = "<message xmlns='jabber:client' type='chat' id='%s' to='%s@%s'><body>%s</body></message><iq xmlns='jabber:client' type='get' id='p%d' to='%s'><ping xmlns='urn:xmpp:ping'/></iq>" % (b, WHO[n % 3], D, b, n, D)
            while b not in acked:
                body = ask(data); data = ""
                for e in body:
                    if e.tag.endswith("}iq") and e.get("id") == "p%d" % n and e.get("type") == "result": acked[b] = now()
                    elif e.tag.endswith("}iq") and e.get("type") == "get": data += "<iq xmlns='jabber:client' type='result' id='%s' to='%s'/>" % (e.get("id"), D)
                if body.get("type") == "terminate": raise EOFError("terminate %s" % body.get("condition"))
            n += 1
    except Exception as x: gone["bosh%d" % k] = [now(), repr(x)[:80]]
boshed = threading.Semaphore(0); go = threading.Event()
ts = [threading.Thread(target=f, args=a, daemon=True) for f, a in ((component, ()), (client, ()), (bosh, (0,)), (bosh, (1,)))]
[t.start() for t in ts]; [boshed.acquire(timeout=40) for _ in range(2)]; time.sleep(4); go.set(); print("going", flush=True)
[t.join(90) for t in ts]; time.sleep(1.5)
json.dump({"sent": sent, "acked": acked, "got": got, "gone": gone}, open("/out/run%s.json" % RUN, "w")); print("over", flush=True)
