# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
"""tests/db-away.sh's: how long people wait while the host of PostgreSQL is gone. bob and eve
are signed in; at each line on stdin, `NAME SECONDS`, ann signs in and bob writes to eve at the
same moment, and it is said how each ended and after how long, SECONDS at most.   dead.py DOMAIN"""
import importlib.util, sys, threading, time, uuid
spec = importlib.util.spec_from_file_location("c", "/c.py"); c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
JC, domain = "{jabber:client}", sys.argv[1]
c.PATIENCE = 60
connect = c.socket.create_connection     # (a login waits as long as we do, not the client's 30 s)
c.socket.create_connection = lambda to, timeout=None: connect(to, timeout=c.PATIENCE)
def session(who): s = c.Session("localhost", 5223, "%s@%s" % (who, domain), "secret-" + who); s.s.write("<presence/>"); return s
bob, eve = session("bob"), session("eve")
def login():
    try: c.sasl2_password("localhost", 5223, "ann@" + domain, "secret-ann", str(uuid.uuid4()))[0].close(); return "accepted"
    except c.Refused as e: return "refused %s" % e
    except Exception as e: return "no answer (%s)" % type(e).__name__
def message(name, most):
    end, got = time.time() + most, None
    bob.s.write("<message to='eve@%s' type='chat' id='%s'><body>%s</body></message>" % (domain, name, name))
    while time.time() < end and not got:
        for s, what in ((eve, "delivered"), (bob, "refused")):
            s.drain(0.1)
            for e in s.events:
                if e.tag == JC + "message" and (e.findtext(JC + "body") == name and s is eve or e.get("id") == name and e.get("type") == "error"): got = what
            s.events.clear()
    return got or "no answer"
print("ready", flush=True)
for line in sys.stdin:
    name, most = line.split(); c.PATIENCE = float(most)
    def timed(what, f, *a):
        t = time.time(); r = f(*a); print("%s: %s %s after %.1f s" % (name, what, r, time.time() - t), flush=True)
    both = [threading.Thread(target=timed, args=("login", login)), threading.Thread(target=timed, args=("message", message, name, float(most)))]
    for t in both: t.start()
    for t in both: t.join()
    print("%s: done" % name, flush=True)
