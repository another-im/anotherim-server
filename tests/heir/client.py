# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
"""An account's life before its deletion, and what whoever gets the name next finds. Beside tests/xmpp-client.py (/c.py).
  seed HOST DOMAIN USER PASSWORD CONTACT CONTACTPASSWORD PHONE   makes all of it (PHONE -: no Telegram)
  look HOST DOMAIN USER PASSWORD                                  a line each: WHAT: what is found
  asks HOST DOMAIN USER PASSWORD OTHER                            what USER gets at OTHER's address: keys, and what is left with him
  befriend HOST DOMAIN USER PASSWORD OTHER OTHERPASSWORD          both ask, both agree; what it is at their next sign-in
  gone HOST DOMAIN USER PASSWORD                                  USER deletes the account in band while another device of theirs is on
"""
import importlib.util, sys, time
from xml.sax.saxutils import escape, quoteattr
spec = importlib.util.spec_from_file_location("c", "/c.py"); c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
JC = "{jabber:client}"; PS = "http://jabber.org/protocol/pubsub"
cmd, host, domain, user, pw = sys.argv[1:6]
me, gw, room, club = "%s@%s" % (user, domain), "telegram." + domain, "%s-room@conference.%s" % (user, domain), "club@conference." + domain
def say(what, found): print("%s: %s" % (what, found), flush=True)
def bodies(events, frm=None): return [e.findtext(JC + "body") for e in events if e.tag == JC + "message" and e.findtext(JC + "body") and (not frm or e.get("from", "").startswith(frm))]
def approve(s):     # whoever asks may see her
    for e in list(s.events):
        if e.tag == JC + "presence" and e.get("type") == "subscribe" and not e.get("done"):
            e.set("done", "1"); s.s.write("<presence to=%s type='subscribed'/>" % quoteattr(e.get("from").split("/")[0]))
def sees(s, j): return "".join(i.get("subscription") for i in s.ask("<query xmlns='jabber:iq:roster'/>", "get", s.jid).iter("{jabber:iq:roster}item") if i.get("jid") == j)
def befriended(a, b):   # one asks, the other says yes and asks back, as apps do (two who ask in the same moment: ejabberd loses one's yes at times)
    a.s.write("<presence to=%s type='subscribe'/>" % quoteattr(b.jid))
    for n in range(15):
        a.drain(1); approve(a); b.drain(1); approve(b)
        if n == 0: b.s.write("<presence to=%s type='subscribe'/>" % quoteattr(a.jid))
        if sees(a, b.jid) == sees(b, a.jid) == "both": return
def tries(what, f):
    try: say(what, f())
    except Exception as e: say(what, "?? %s" % str(e)[:160])
def linked(s): r = s.ask("<query xmlns='jabber:iq:register'/>", "get", gw); return r.get("type") == "result" and any(x.tag == "{jabber:iq:register}registered" for x in r.iter())
if cmd == "seed":
    bob, bpw, phone = sys.argv[6:9]; bobj = "%s@%s" % (bob, domain)
    a, b = c.Session(host, 5223, me, pw), c.Session(host, 5223, bobj, bpw)
    for s in (a, b): s.s.write("<presence/>")
    a.ask("<query xmlns='jabber:iq:roster'><item jid=%s name='Bob'/></query>" % quoteattr(bobj), "set", me)
    befriended(a, b)
    say("contacts before", "".join(i.get("subscription") for i in a.ask("<query xmlns='jabber:iq:roster'/>", "get", me).iter("{jabber:iq:roster}item") if i.get("jid") == bobj))
    b.s.write("<message to=%s type='chat'><body>old secret for %s</body></message>" % (quoteattr(me), user)); a.drain(1)
    for node in ("urn:xmpp:bookmarks:1", "eu.siacs.conversations.axolotl.devicelist", "urn:xmpp:avatar:metadata", "urn:xmpp:avatar:data"):
        r = a.ask("<pubsub xmlns='%s'><publish node='%s'><item id='old'><x xmlns='urn:old'>old</x></item></publish></pubsub>" % (PS, node), "set", me); say("pep " + node, c.outcome(r))
    say("vcard", c.outcome(a.ask("<vCard xmlns='vcard-temp'><FN>Old %s</FN></vCard>" % user, "set", me)))
    say("private", c.outcome(a.ask("<query xmlns='jabber:iq:private'><x xmlns='urn:old'>old</x></query>", "set", me)))
    say("block", c.outcome(a.ask("<block xmlns='urn:xmpp:blocking'><item jid='foe@example.org'/></block>", "set", me)))
    push = "<enable xmlns='urn:xmpp:push:0' jid='push.%s' node='old-%s'><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'><value>http://jabber.org/protocol/pubsub#publish-options</value></field><field var='pushModule'><value>demo</value></field><field var='apushEncryptionPublicKey'><value>AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=</value></field></x></enable>" % (domain, user)
    a.s.write("<iq type='set' id='pushed'>%s</iq>" % push)       # as the apps do: with no address
    while True:
        e = a.s.read(10)
        if e is None: say("push", "no answer"); break
        if e.tag == JC + "iq" and e.get("id") == "pushed": say("push", c.outcome(e)); break
        a.events.append(e)
    p = c.join(a.s, room, user); a.ask("<query xmlns='http://jabber.org/protocol/muc#owner'><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'><value>http://jabber.org/protocol/muc#roomconfig</value></field><field var='muc#roomconfig_membersonly'><value>1</value></field><field var='muc#roomconfig_persistentroom'><value>1</value></field></x></query>", "set", room)
    a.s.write("<message to=%s type='groupchat'><body>said in %s's own room</body></message>" % (quoteattr(room), user)); a.drain(1)
    try:    # bob's room for members, with her as one
        c.join(b.s, club, bob); b.ask("<query xmlns='http://jabber.org/protocol/muc#owner'><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'><value>http://jabber.org/protocol/muc#roomconfig</value></field><field var='muc#roomconfig_membersonly'><value>1</value></field><field var='muc#roomconfig_persistentroom'><value>1</value></field></x></query>", "set", club)
        say("member of the club", c.outcome(b.ask("<query xmlns='http://jabber.org/protocol/muc#admin'><item affiliation='member' jid=%s/></query>" % quoteattr(me), "set", club)))
        b.s.write("<message to=%s type='groupchat'><body>said among members</body></message>" % quoteattr(club)); b.drain(1)
        say("follows the club", c.outcome(a.ask("<subscribe xmlns='urn:xmpp:mucsub:0' nick=%s><event node='urn:xmpp:mucsub:nodes:messages'/></subscribe>" % quoteattr(user), "set", club)))
    except Exception as e: say("bob's club", "?? %s" % str(e)[:160])
    if phone != "-":
        a.s.write("<presence to=%s type='subscribe'/>" % quoteattr(gw)); a.drain(3); approve(a)
        a.s.write("<message to=%s type='chat'><body>phone %s</body></message>" % (quoteattr(gw), phone)); a.drain(8); approve(a)
        a.s.write("<message to=%s type='chat'><body>code 12345</body></message>" % quoteattr(gw))
        for _ in range(10): a.drain(2); approve(a)
        say("telegram linked", linked(a))
        r = a.ask("<query xmlns='jabber:iq:roster'/>", "get", me); say("telegram in the roster", [i.get("subscription") for i in r.iter("{jabber:iq:roster}item") if i.get("jid") == gw])
        say("telegram's chats", len([1 for i in r.iter("{jabber:iq:roster}item") if i.get("jid", "").endswith("@" + gw)]))
    a.s.close(); time.sleep(1)
    b.s.write("<message to=%s type='chat'><body>old line that waited</body></message>" % quoteattr(me)); b.drain(2); b.s.close()
elif cmd == "asks":
    other = "%s@%s" % (sys.argv[6], domain); b = c.Session(host, 5223, me, pw); b.s.write("<presence/>"); b.drain(2)
    r = b.ask("<pubsub xmlns='%s'><items node='eu.siacs.conversations.axolotl.devicelist'/></pubsub>" % PS, "get", other)
    say("her keys", [i.get("id") for i in r.iter("{%s}item" % PS)] or c.outcome(r))
    tries("his copy of their talk", lambda: c.mam_bodies(b, me, "<field var='with'><value>%s</value></field>" % escape(other))[0])
    say("she is in his list", ["%s (%s)" % (i.get("jid"), i.get("subscription")) for i in b.ask("<query xmlns='jabber:iq:roster'/>", "get", me).iter("{jabber:iq:roster}item") if i.get("jid") == other])
    b.s.write("<presence to=%s type='subscribe'><nick xmlns='http://jabber.org/protocol/nick'>somebody who looked for the old one</nick></presence>" % quoteattr(other)); b.drain(2); say("asked to see her", "sent")
    b.s.close()
elif cmd == "befriend":
    bob, bpw = sys.argv[6:8]; bobj = "%s@%s" % (bob, domain); a, b = c.Session(host, 5223, me, pw), c.Session(host, 5223, bobj, bpw)
    for s in (a, b): s.s.write("<presence/>")
    befriended(a, b)
    a.s.close(); b.s.close(); time.sleep(1); a, b = c.Session(host, 5223, me, pw), c.Session(host, 5223, bobj, bpw)
    for s in (a, b): s.s.write("<presence/>"); s.drain(2)
    sub = lambda s, j: "".join(i.get("subscription") for i in s.ask("<query xmlns='jabber:iq:roster'/>", "get", s.jid).iter("{jabber:iq:roster}item") if i.get("jid") == j)
    x, y = sub(a, bobj), sub(b, me); say("contacts", x if x == y else "%s, %s" % (x, y)); a.s.close(); b.s.close()
elif cmd == "gone":
    a, d = c.Session(host, 5223, me, pw), c.Session(host, 5223, me, pw)
    for s in (a, d): s.s.write("<presence/>")
    d.s.write("<iq type='set' id='bye' to=%s><query xmlns='jabber:iq:register'><remove/></query></iq>" % quoteattr(domain))
    try:
        a.drain(5); say("the other device", "still on")
    except (EOFError, OSError): say("the other device", "is out")
else:
    a = c.Session(host, 5223, me, pw); a.s.write("<presence/>"); a.drain(4)
    say("arrives at the first sign-in", bodies(a.events)); n = len(a.events)
    say("asked to be seen by", [e.get("from") for e in a.events if e.tag == JC + "presence" and e.get("type") == "subscribe"])
    tries("roster", lambda: ["%s (%s)" % (i.get("jid"), i.get("subscription")) for i in a.ask("<query xmlns='jabber:iq:roster'/>", "get", me).iter("{jabber:iq:roster}item")])
    tries("archive", lambda: c.mam_bodies(a, me)[0])
    tries("pep", lambda: [i.get("node") for i in a.ask("<query xmlns='http://jabber.org/protocol/disco#items'/>", "get", me).iter("{http://jabber.org/protocol/disco#items}item")])
    def items(node): r = a.ask("<pubsub xmlns='%s'><items node='%s'/></pubsub>" % (PS, node), "get", me); return [i.get("id") for i in r.iter("{%s}item" % PS)] if r.get("type") == "result" else []
    tries("bookmarks and keys", lambda: items("urn:xmpp:bookmarks:1") + items("eu.siacs.conversations.axolotl.devicelist"))
    tries("vcard", lambda: [e.text for e in a.ask("<vCard xmlns='vcard-temp'/>", "get", me).iter("{vcard-temp}FN")])
    tries("private", lambda: [e.text for e in a.ask("<query xmlns='jabber:iq:private'><x xmlns='urn:old'/></query>", "get", me).iter("{urn:old}x") if e.text])
    tries("blocked", lambda: [i.get("jid") for i in a.ask("<blocklist xmlns='urn:xmpp:blocking'/>", "get", me).iter("{urn:xmpp:blocking}item")])
    def enter(r):
        try: p = c.join(a.s, r, user + "2")
        except RuntimeError as e: return "not let in (%s)" % ("registration-required" if "registration-required" in str(e) else str(e)[:90])
        i = next(p.iter("{http://jabber.org/protocol/muc#user}item")); return "let in as %s; its archive: %s" % (i.get("affiliation"), c.mam_bodies(a, r)[0])
    tries("the old one's own room", lambda: enter(room)); tries("the room for members", lambda: enter(club))
    tries("follows", lambda: [i.get("jid") for i in a.ask("<subscriptions xmlns='urn:xmpp:mucsub:0'/>", "get", "conference." + domain).iter("{urn:xmpp:mucsub:0}subscription")])
    if len(sys.argv) > 6:
        tries("telegram linked", lambda: linked(a)); a.s.write("<presence to=%s/><message to=%s type='chat'><body>status</body></message>" % (quoteattr(gw), quoteattr(gw))); a.drain(5); say("telegram says", bodies(a.events, gw)[-2:])
    a.s.close()
