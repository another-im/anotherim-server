# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
"""tests/db-away.sh's: ann writes to bob, who is there, to eve, who is signed out,
and in a room with bob, each EVERY a second for SECONDS, while PostgreSQL goes and
comes. In the end each line has to be in the archive of whom it was for, or ann has
been told that it was not taken.   messages.py DOMAIN SECONDS EVERY"""
import importlib.util, sys, time
from xml.sax.saxutils import quoteattr
spec = importlib.util.spec_from_file_location("c", "/c.py"); c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
JC, STANZAS = "{jabber:client}", "{urn:ietf:params:xml:ns:xmpp-stanzas}"
domain, seconds, every = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
room = "club@conference." + domain
def session(who): s = c.Session("localhost", 5223, "%s@%s" % (who, domain), "secret-" + who); s.s.write("<presence/>"); return s
ann, bob = session("ann"), session("bob")
c.join(ann.s, room, "ann")
ann.ask("<query xmlns='http://jabber.org/protocol/muc#owner'><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'><value>http://jabber.org/protocol/muc#roomconfig</value></field>"
        "<field var='muc#roomconfig_persistentroom'><value>1</value></field></x></query>", "set", room)
c.join(bob.s, room, "bob")
print("ready", flush=True)
ways = {"bob": ("bob@" + domain, "chat"), "eve": ("eve@" + domain, "chat"), "room": (room, "groupchat")}
sent, end = 0, time.time() + seconds
while time.time() < end:
    sent += 1
    for way, (to, kind) in ways.items():
        ann.s.write("<message to=%s type='%s' id='%s-%d'><body>%s-%d</body></message>" % (quoteattr(to), kind, way, sent, way, sent))
    ann.drain(1 / every / 2); bob.drain(1 / every / 2)
time.sleep(5); ann.drain(5); bob.drain(3)
told = {e.get("id"): next((x.tag.replace(STANZAS, "") for x in e.iter() if x.tag.startswith(STANZAS)), "?") for e in ann.events if e.tag == JC + "message" and e.get("type") == "error"}
seen = [e.findtext(JC + "body") for e in bob.events if e.tag == JC + "message" and e.findtext(JC + "body") and e.get("type") != "error"]
eve = session("eve"); eve.drain(5)
kept = {}
for way, asker, to in (("bob", bob, "bob@" + domain), ("eve", eve, "eve@" + domain), ("room", ann, room)):
    kept[way] = [b for b in c.mam_bodies(asker, to, page=200, most=100)[0] if b.startswith(way)]
for way in ways:
    names = ["%s-%d" % (way, n) for n in range(1, sent + 1)]
    lost = [n for n in names if n not in told and n not in kept[way]]
    twice = len(kept[way]) - len(set(kept[way]))
    print("%s: %d sent, %d kept, %d refused (%s)" % (way, sent, len(set(kept[way])), sum(n in told for n in names), ", ".join(sorted({told[n] for n in names if n in told})) or "-"), flush=True)
    print("%s: neither kept nor refused: %d %s" % (way, len(lost), " ".join(lost[:6])), flush=True)
    print("%s: refused and seen by bob all the same: %d; twice in the archive: %d" % (way, sum(n in told and n in seen for n in names), twice), flush=True)
