#!/usr/bin/env python3
"""xmpp.py with the steps of the content block (tests/matrix/content.sh):

  xmppcontent.py JID PASSWORD[/RESOURCE] STEP...

Every xmpp.py step, and

  raw:TO:TYPE:XML         a message of TYPE (chat, groupchat) to TO whose
                          children are XML, `{last}` in it the last sent
                          id, `{seen}` the last expect's and `{upload}` the
                          last upload's URL; prints `sent ID`
  vcardphoto:NICK         the user's vCard with NICKNAME and a PNG PHOTO;
                          prints `vcard OUTCOME SHA1`
  vcardget:JID            a vcard-temp get; prints `vcard fn=FN nick=NICK
                          photo=TYPE,SHA1` (or `vcard OUTCOME`)
  subscribe:JID           a presence subscription to JID

A message is rendered as xmpp.py renders it, with `reply=ID[,TO]`,
`fallback=FOR:START-END`, `ref=URI@BEGIN-END` per mention, `mention-room`,
`geoloc=LAT,LON[,DESC]`, `poll=TITLE|EMOJI:LABEL,..`, `poll-closed=ID|EMOJI:COUNT,..`,
`sticker`, `nick=NAME`, `receipt=ID` (XEP-0184), `mreceived=ID` (XEP-0333),
`stanza-id=ID`; a presence with `photo=HASH` (XEP-0153, `photo=` for an
empty one) and `nick=NAME`.
"""

import base64, hashlib, re, sys, time
from xml.sax.saxutils import escape, quoteattr

import xmpp

_render = xmpp.render
NICK = "{http://jabber.org/protocol/nick}nick"


def render(el):
    # a body's newlines written out, so a message stays one line
    line = _render(el).replace("\n", "\\n")
    tag = el.tag.split("}")[-1]
    extra = []
    if tag == "message":
        r = el.find("{urn:xmpp:reply:0}reply")
        if r is not None:
            extra.append("reply=%s%s" % (r.get("id"), "," + r.get("to") if r.get("to") else ""))
        for f in el.findall("{urn:xmpp:fallback:0}fallback"):
            b = f.find("{urn:xmpp:fallback:0}body")
            extra.append("fallback=%s:%s" % (f.get("for"), "%s-%s" % (b.get("start"), b.get("end")) if b is not None else "all"))
        for ref in el.findall("{urn:xmpp:reference:0}reference"):
            if ref.get("type") == "mention":
                extra.append("ref=%s@%s-%s" % (ref.get("uri"), ref.get("begin"), ref.get("end")))
        for m in el.findall("{urn:xmpp:mentions:0}mention"):
            if (m.get("mentions") or "").endswith("#channel"):
                extra.append("mention-room")
        g = el.find("{http://jabber.org/protocol/geoloc}geoloc")
        if g is not None:
            parts = [g.findtext("{http://jabber.org/protocol/geoloc}%s" % k) for k in ("lat", "lon", "description")]
            extra.append("geoloc=%s" % ",".join(p for p in parts if p))
        p = el.find("{urn:fluux:poll:0}poll")
        if p is not None:
            extra.append("poll=%s|%s" % (p.findtext("{urn:fluux:poll:0}title"),
                                         ",".join("%s:%s" % (o.get("emoji"), o.text) for o in p.findall("{urn:fluux:poll:0}option"))))
        p = el.find("{urn:fluux:poll:0}poll-closed")
        if p is not None:
            extra.append("poll-closed=%s|%s" % (p.get("message-id"),
                                                ",".join("%s:%s" % (t.get("emoji"), t.get("count")) for t in p.findall("{urn:fluux:poll:0}tally"))))
        if el.find("{urn:xmpp:stickers:0}sticker") is not None:
            extra.append("sticker")
        n = el.find(NICK)
        if n is not None:
            extra.append("nick=%s" % n.text)
        r = el.find("{urn:xmpp:receipts}received")
        if r is not None:
            extra.append("receipt=%s" % r.get("id"))
        r = el.find("{urn:xmpp:chat-markers:0}received")
        if r is not None:
            extra.append("mreceived=%s" % r.get("id"))
        for s in el.findall("{urn:xmpp:sid:0}stanza-id"):
            extra.append("stanza-id=%s" % s.get("id"))
    elif tag == "presence":
        x = el.find("{vcard-temp:x:update}x")
        if x is not None:
            ph = x.find("{vcard-temp:x:update}photo")
            extra.append("photo=%s" % ((ph.text or "") if ph is not None else "?"))
        n = el.find(NICK)
        if n is not None:
            extra.append("nick=%s" % n.text)
    return " ".join([line] + extra)


xmpp.render = render
_step = xmpp.step


def step(se, line):
    cmd, _, rest = line.partition(":")
    if cmd == "raw":
        to, typ, inner = rest.split(":", 2)
        inner = (inner.replace("{last}", se.last or "").replace("{seen}", se.seen or "")
                 .replace("{upload}", se.upload[0] if se.upload else ""))
        se.last = se.message(to, typ, inner)
        print("sent %s" % se.last)
    elif cmd == "vcardphoto":
        data = xmpp.png()
        r = xmpp.xc.ask(se.s, "<vCard xmlns='vcard-temp'><NICKNAME>%s</NICKNAME><PHOTO><TYPE>image/png</TYPE>"
                        "<BINVAL>%s</BINVAL></PHOTO></vCard>" % (escape(rest), base64.b64encode(data).decode()),
                        "vc%d" % time.time_ns(), "set")
        print("vcard %s %s" % (xmpp.xc.outcome(r), hashlib.sha1(data).hexdigest()))
    elif cmd == "vcardget":
        r = xmpp.xc.ask(se.s, "<vCard xmlns='vcard-temp'/>", "vg%d" % time.time_ns(), "get", rest)
        v = r.find("{vcard-temp}vCard")
        if r.get("type") != "result" or v is None:
            print("vcard %s" % xmpp.xc.outcome(r))
            se.failed = True
            return
        binval = v.findtext("{vcard-temp}PHOTO/{vcard-temp}BINVAL") or ""
        photo = ""
        if binval:
            photo = "%s,%s" % (v.findtext("{vcard-temp}PHOTO/{vcard-temp}TYPE"),
                               hashlib.sha1(base64.b64decode(binval)).hexdigest())
        print("vcard fn=%s nick=%s photo=%s" % (v.findtext("{vcard-temp}FN"), v.findtext("{vcard-temp}NICKNAME"), photo))
    elif cmd == "subscribe":
        se.s.write("<presence type='subscribe' to=%s/>" % quoteattr(rest))
        print("subscribing %s" % rest)
    else:
        return _step(se, line)
    sys.stdout.flush()


xmpp.step = step

if __name__ == "__main__":
    xmpp.main()
