#!/usr/bin/env python3
"""xmpp.py with the room steps of the rooms block (tests/matrix/rooms.sh):

  xmpproom.py JID PASSWORD[/RESOURCE] STEP...

Every xmpp.py step, and (ROOM a room JID, NICK an occupant's nick, which
for a Matrix user is user:server)

  kick:ROOM:NICK[:REASON]       XEP-0045 role none           } each prints
  role:ROOM:NICK:ROLE           moderator / participant      } `iq result`
  aff:ROOM:JID:AFF[:REASON]     owner/admin/member/none/outcast } or `iq error
  list:ROOM:AFF                 the affiliation list; prints `item JID AFF` per item
  subject:ROOM:TEXT             a subject change (groupchat, no body)
  config:ROOM:NAME:DESC         the muc#owner form submitted (roomname, roomdesc)
  disco:JID                     disco#info; prints `disco name=N features=F,F,...`
  roomvcard:JID                 the vCard of JID; prints `vcard fn=N photo=TYPE,BYTES`
  moderate:ROOM:ID[:REASON]     XEP-0425 1.0 of the message ID (its stanza-id;
                                `last-seen`: the last expect's stanza-id)
  invite:ROOM:JID               a mediated invite (XEP-0045 §7.8.2)
  dinvite:JID:ROOM              a direct invite (XEP-0249)
  gccomposing:ROOM / gcpaused:ROOM   chat states in the room
  gcdisplayed:ROOM:ID           a XEP-0333 displayed marker in the room (ID:
                                `last-seen`, the last expect's stanza-id)

A presence is rendered as xmpp.py renders it with `jid=J nick=N occupant-id
actor=A reason=R photo=H` when it has them; a message with `stanza-id=ID
codes=C retract=ID moderated-by=J occupant-id`; an iq answer as `iq result`
or `iq error COND`.
"""

import re, sys, time
from xml.sax.saxutils import escape, quoteattr

import xmpp

MUC = "http://jabber.org/protocol/muc"
_render = xmpp.render


def render(el):
    line = _render(el)
    tag = el.tag.split("}")[-1]
    if tag == "presence":
        item = el.find("{%s#user}x/{%s#user}item" % (MUC, MUC))
        if item is not None:
            if item.get("jid"):
                line += " jid=%s" % item.get("jid")
            a = item.find("{%s#user}actor" % MUC)
            if a is not None:
                line += " actor=%s" % (a.get("nick") or a.get("jid"))
            r = item.find("{%s#user}reason" % MUC)
            if r is not None and r.text:
                line += " reason=%s" % r.text
        n = el.find("{http://jabber.org/protocol/nick}nick")
        if n is not None:
            line += " nick=%s" % n.text
        p = el.find("{vcard-temp:x:update}x/{vcard-temp:x:update}photo")
        if p is not None:
            line += " photo=%s" % (p.text or "")
    elif tag == "message":
        s = el.find("{urn:xmpp:sid:0}stanza-id")
        if s is not None:
            line += " stanza-id=%s" % s.get("id")
        codes = [c.get("code") for c in el.iter("{%s#user}status" % MUC)]
        if codes:
            line += " codes=%s" % ",".join(codes)
        r = el.find("{urn:xmpp:message-retract:1}retract")
        if r is not None:
            line += " retract=%s" % r.get("id")
            m = r.find("{urn:xmpp:message-moderate:1}moderated")
            if m is not None:
                line += " moderated-by=%s" % m.get("by")
    if el.find("{urn:xmpp:occupant-id:0}occupant-id") is not None:
        line += " occupant-id"
    return line


xmpp.render = render
_step = xmpp.step


def ask(se, to, payload, type_):
    """An iq to TO, its answer; whatever else comes meanwhile is kept."""
    id_ = "r%d" % time.time_ns()
    se.s.write("<iq type='%s' id='%s' to=%s>%s</iq>" % (type_, id_, quoteattr(to), payload))
    deadline = time.time() + 30
    while time.time() < deadline:
        el = se.s.read(timeout=deadline - time.time())
        if el is None:
            break
        if el.tag == xmpp.q(xmpp.NS_CLIENT, "iq") and el.get("id") == id_:
            return el
        if el.tag == xmpp.q(xmpp.NS_CLIENT, "iq") and el.get("type") in ("get", "set"):
            continue
        se.lines.append(render(el))
    raise RuntimeError("no answer to %s" % id_)


def outcome(iq):
    if iq.get("type") == "result":
        return "iq result"
    err = iq.find(xmpp.q(xmpp.NS_CLIENT, "error"))
    conds = [c.tag.split("}")[-1] for c in err] if err is not None else []
    return "iq error %s" % " ".join(c for c in conds if c != "text")


def admin(se, room, item):
    r = ask(se, room, "<query xmlns='%s#admin'>%s</query>" % (MUC, item), "set")
    print(outcome(r))
    if r.get("type") != "result":
        se.failed = True


def last_seen_sid(se, id_):
    if id_ != "last-seen":
        return id_
    m = re.search(r" stanza-id=(\S+)", se.seen_line or "")
    return m.group(1) if m else ""


def step(se, line):
    cmd, _, rest = line.partition(":")
    if cmd == "kick":
        # a nick is user:server, one colon of its own
        room, rest2 = rest.split(":", 1)
        parts = rest2.split(":", 2)
        nick, reason = ":".join(parts[:2]), (parts[2] if len(parts) > 2 else "")
        r = ask(se, room, "<query xmlns='%s#admin'><item nick=%s role='none'>%s</item></query>"
                % (MUC, quoteattr(nick), "<reason>%s</reason>" % escape(reason) if reason else ""), "set")
        print(outcome(r))
    elif cmd == "role":
        room, rest2 = rest.split(":", 1)
        nick, role = rest2.rsplit(":", 1)
        r = ask(se, room, "<query xmlns='%s#admin'><item nick=%s role=%s/></query>"
                % (MUC, quoteattr(nick), quoteattr(role)), "set")
        print(outcome(r))
    elif cmd == "aff":
        room, jid, aff, reason = (rest.split(":", 3) + [""])[:4]
        r = ask(se, room, "<query xmlns='%s#admin'><item jid=%s affiliation=%s>%s</item></query>"
                % (MUC, quoteattr(jid), quoteattr(aff), "<reason>%s</reason>" % escape(reason) if reason else ""),
                "set")
        print(outcome(r))
    elif cmd == "list":
        room, aff = rest.split(":", 1)
        r = ask(se, room, "<query xmlns='%s#admin'><item affiliation=%s/></query>" % (MUC, quoteattr(aff)), "get")
        print(outcome(r))
        for it in r.iter("{%s#admin}item" % MUC):
            print("item %s %s" % (it.get("jid"), it.get("affiliation")))
    elif cmd == "subject":
        room, _, text = rest.partition(":")
        se.message(room, "groupchat", "<subject>%s</subject>" % escape(text))
        print("sent subject")
    elif cmd == "config":
        room, name, desc = rest.split(":", 2)
        form = ("<x xmlns='jabber:x:data' type='submit'>"
                "<field var='FORM_TYPE'><value>http://jabber.org/protocol/muc#roomconfig</value></field>"
                "<field var='muc#roomconfig_roomname'><value>%s</value></field>"
                "<field var='muc#roomconfig_roomdesc'><value>%s</value></field></x>" % (escape(name), escape(desc)))
        r = ask(se, room, "<query xmlns='%s#owner'>%s</query>" % (MUC, form), "set")
        print(outcome(r))
    elif cmd == "disco":
        r = ask(se, rest, "<query xmlns='http://jabber.org/protocol/disco#info'/>", "get")
        ident = r.find("{http://jabber.org/protocol/disco#info}query/{http://jabber.org/protocol/disco#info}identity")
        feats = [f.get("var") for f in r.iter("{http://jabber.org/protocol/disco#info}feature")]
        print("disco name=%s features=%s" % (ident.get("name") if ident is not None else "", ",".join(sorted(feats))))
    elif cmd == "roomvcard":
        r = ask(se, rest, "<vCard xmlns='vcard-temp'/>", "get")
        v = r.find("{vcard-temp}vCard")
        if v is None:
            print("vcard %s" % outcome(r))
            return
        bin_ = v.findtext("{vcard-temp}PHOTO/{vcard-temp}BINVAL") or ""
        print("vcard fn=%s photo=%s,%d" % (v.findtext("{vcard-temp}FN") or "",
                                           v.findtext("{vcard-temp}PHOTO/{vcard-temp}TYPE") or "",
                                           len(bin_.strip())))
    elif cmd == "moderate":
        room, id_, reason = (rest.split(":", 2) + [""])[:3]
        id_ = last_seen_sid(se, id_)
        r = ask(se, room, "<moderate xmlns='urn:xmpp:message-moderate:1' id=%s>"
                "<retract xmlns='urn:xmpp:message-retract:1'/>%s</moderate>"
                % (quoteattr(id_), "<reason>%s</reason>" % escape(reason) if reason else ""), "set")
        print(outcome(r))
    elif cmd == "invite":
        room, jid = rest.split(":", 1)
        se.message(room, "normal", "<x xmlns='%s#user'><invite to=%s/></x>" % (MUC, quoteattr(jid)))
        print("sent invite")
    elif cmd == "dinvite":
        jid, room = rest.split(":", 1)
        se.message(jid, "normal", "<x xmlns='jabber:x:conference' jid=%s/>" % quoteattr(room))
        print("sent dinvite")
    elif cmd in ("gccomposing", "gcpaused"):
        se.message(rest, "groupchat", "<%s xmlns='http://jabber.org/protocol/chatstates'/>" % cmd[2:])
        print("sent %s" % cmd)
    elif cmd == "gcdisplayed":
        room, id_ = rest.split(":", 1)
        id_ = last_seen_sid(se, id_)
        se.message(room, "groupchat", "<displayed xmlns='urn:xmpp:chat-markers:0' id=%s/>" % quoteattr(id_))
        print("sent displayed %s" % id_)
    else:
        return _step(se, line)
    sys.stdout.flush()


xmpp.step = step

if __name__ == "__main__":
    xmpp.main()
