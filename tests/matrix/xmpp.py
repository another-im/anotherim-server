#!/usr/bin/env python3
"""The XMPP side of the federation rig (tests/matrix.sh): one session of a
user of another.test, over tests/xmpp-client.py's stream and SASL2 (direct
TLS on another.test:5223, Bind 2 with the resource tag RESOURCE).

  xmpp.py JID PASSWORD[/RESOURCE] STEP...

The steps run in one session, in order, `:`-separated (the last field may
hold colons); every stanza received is rendered as one line (below) and
kept until an expect step takes it or the session ends.

  presence                  available presence (sent anyway at the start)
  send:TO:BODY              a chat message; prints `sent ID`
  sendn:TO:PREFIX:N         N chat messages `PREFIX 1` .. `PREFIX N`
  correct:TO:ID:BODY        a XEP-0308 correction of ID (`last`: the last sent)
  react:TO:ID:EMOJI         a XEP-0444 reaction to ID
  composing:TO / paused:TO  XEP-0085 chat states
  displayed:TO:ID           a XEP-0333 displayed marker for ID (`last-seen`:
                            the last expect's message)
  join:ROOM/NICK[:N]        a MUC join asking for the last N messages (20)
  leave:ROOM/NICK           an unavailable presence to the room
  gc:ROOM:BODY              a groupchat message
  gcn:ROOM:PREFIX:N         N groupchat messages
  vcard:NICK                the user's vCard (XEP-0054) with NICKNAME NICK
  expect:REGEX:SECONDS      read until a received line matches REGEX; prints
                            the line, or `timeout REGEX` (and the run exits
                            1 once the other steps are done)
  count:REGEX:N:SECONDS     read until N received lines match; prints
                            `count N` (or the number seen, and exits 1)
  dump:SECONDS              read for SECONDS and print every line
  sleep:SECONDS             read (and keep) for SECONDS
  upload:NAME               a small PNG (random pixels) put in the store
                            through a XEP-0363 slot of upload.another.test;
                            prints `uploaded URL SHA256 SIZE`
  share:TO:URL:NAME:MIME:SIZE
                            a XEP-0447 share (with XEP-0446 metadata and the
                            XEP-0066 fallback) of URL (`last`: the last
                            upload, with its own size); prints `sent ID`
  fetch:URL                 GET URL (`last-seen`: the oob URL of the last
                            expect's line); prints `fetched SHA256 SIZE`
  device:ID                 registers this resource as the Matrix device ID
                            with the gateway (urn:tacky:matrix-e2e:0
                            <device/>); prints `device result user=MXID` or
                            `device error COND`
  resume                    <resume/> to the gateway; prints `resume
                            device=D queued=N count=M` or `resume error COND`
  todevice:TYPE:TXN:DEVICE:MXID JSON
                            <to-device/> to the gateway, one message for
                            MXID's DEVICE (a space before the JSON); prints `to-device result` or
                            `to-device error COND`

The gateway's queue items (an iq set from matrix.another.test whose child
is in urn:tacky:matrix-e2e:0) are answered `result`, as a device answers
them once stored, and rendered `item TAG seq=N [type=T] [sender=S]
[device=D] [count=C] [id=I] [json=JSON]`; any other iq get or set is
answered service-unavailable.

Lines: `message type=T from=F id=I [body=B] [replace=ID] [reactions=ID:E,..]
[chatstate=S] [displayed=ID] [subject=S] [invite=FROM] [delay] [matrix-room=R]
[oob=URL] [sfs=MIME,NAME,SIZE]`,
`presence from=F [type=T] [affiliation=A role=R] [codes=C,..]`, `iq ...`.
"""

import hashlib, importlib.util, os, re, struct, sys, time, urllib.request, uuid, zlib
from xml.sax.saxutils import escape, quoteattr

spec = importlib.util.spec_from_file_location("xc", "/rig-xmpp-client.py")
xc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(xc)
q, NS_CLIENT = xc.q, xc.NS_CLIENT
HOST = "another.test"
NS_MUC = "http://jabber.org/protocol/muc"
NS_E2E = "urn:tacky:matrix-e2e:0"
GW = "matrix." + HOST


def render(el):
    tag = el.tag.split("}")[-1]
    if tag == "message":
        parts = ["message", "type=%s" % el.get("type", "normal"), "from=%s" % el.get("from"),
                 "id=%s" % el.get("id")]
        body = el.find(q(NS_CLIENT, "body"))
        if body is not None:
            parts.append("body=%s" % (body.text or ""))
        subj = el.find(q(NS_CLIENT, "subject"))
        if subj is not None:
            parts.append("subject=%s" % (subj.text or ""))
        r = el.find("{urn:xmpp:message-correct:0}replace")
        if r is not None:
            parts.append("replace=%s" % r.get("id"))
        r = el.find("{urn:xmpp:reactions:0}reactions")
        if r is not None:
            parts.append("reactions=%s:%s" % (r.get("id"), ",".join(x.text or "" for x in r)))
        for st in ("active", "composing", "paused", "inactive", "gone"):
            if el.find("{http://jabber.org/protocol/chatstates}%s" % st) is not None:
                parts.append("chatstate=%s" % st)
        r = el.find("{urn:xmpp:chat-markers:0}displayed")
        if r is not None:
            parts.append("displayed=%s" % r.get("id"))
        for inv in el.iter("{%s#user}invite" % NS_MUC):
            parts.append("invite=%s" % inv.get("from"))
        if el.find("{urn:xmpp:delay}delay") is not None:
            parts.append("delay")
        x = el.find("{p1:matrix}x")
        if x is not None:
            parts.append("matrix-room=%s" % x.get("room_id"))
        u = el.find("{jabber:x:oob}x/{jabber:x:oob}url")
        if u is not None:
            parts.append("oob=%s" % (u.text or ""))
        f = el.find("{urn:xmpp:sfs:0}file-sharing/{urn:xmpp:file:metadata:0}file")
        if f is not None:
            parts.append("sfs=%s" % ",".join(f.findtext("{urn:xmpp:file:metadata:0}%s" % k) or ""
                                             for k in ("media-type", "name", "size")))
        return " ".join(parts)
    if tag == "presence":
        parts = ["presence", "from=%s" % el.get("from")]
        if el.get("type"):
            parts.append("type=%s" % el.get("type"))
        item = el.find("{%s#user}x/{%s#user}item" % (NS_MUC, NS_MUC))
        if item is not None:
            parts.append("affiliation=%s role=%s" % (item.get("affiliation"), item.get("role")))
        codes = [s.get("code") for s in el.iter("{%s#user}status" % NS_MUC)]
        if codes:
            parts.append("codes=%s" % ",".join(codes))
        err = el.find(q(NS_CLIENT, "error"))
        if err is not None:
            parts.append("error=%s" % ",".join(c.tag.split("}")[-1] for c in err))
        return " ".join(parts)
    return "%s from=%s type=%s id=%s" % (tag, el.get("from"), el.get("type"), el.get("id"))


class Session:
    def __init__(self, jid, password, resource):
        agent = str(uuid.uuid5(uuid.NAMESPACE_DNS, jid + "/" + resource))
        self.s, _ = xc.sasl2_password(HOST, 5223, jid, password, agent)
        # an available session, as a client's: the server delivers what was
        # kept offline only after the initial presence
        self.s.write("<presence/>")
        self.jid = jid
        self.lines = []
        self.last = None
        self.seen = None
        self.seen_line = None   # the last expect's line
        self.upload = None      # the last upload's (URL, SIZE)
        self.failed = False     # an expect or count that did not hold

    def pump(self, seconds):
        deadline = time.time() + seconds
        while True:
            left = deadline - time.time()
            if left <= 0:
                return
            el = self.s.read(timeout=left)
            if el is None:
                return
            self.handle(el)

    def handle(self, el):
        if el.tag == q(NS_CLIENT, "iq") and el.get("type") in ("get", "set"):
            child = next(iter(el), None)
            if (el.get("type") == "set" and el.get("from") == GW and child is not None
                    and child.tag.startswith("{%s}" % NS_E2E)):
                # a queue item of the gateway's: taken, answered
                self.s.write("<iq type='result' id=%s to=%s/>" % (quoteattr(el.get("id") or ""), quoteattr(GW)))
                parts = ["item", child.tag.split("}")[-1]]
                for k in ("seq", "type", "sender", "message_id", "device", "algorithm", "count", "id"):
                    if child.get(k) is not None:
                        parts.append("%s=%s" % (k, child.get(k)))
                parts += ["user=%s" % u.get("id") for u in child]
                if (child.text or "").strip():
                    parts.append("json=%s" % child.text.strip())
                self.lines.append(" ".join(parts))
                return
            self.s.write("<iq type='error' id=%s to=%s><error type='cancel'>"
                         "<service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
                         % (quoteattr(el.get("id") or ""), quoteattr(el.get("from") or "")))
            return
        self.lines.append(render(el))

    def ask(self, payload, type_="set", to=GW):
        """An iq and its answer; what comes meanwhile is handled as pump does."""
        id_ = "q%d" % time.time_ns()
        self.s.write("<iq type='%s' id='%s' to=%s>%s</iq>" % (type_, id_, quoteattr(to), payload))
        deadline = time.time() + 30
        while time.time() < deadline:
            el = self.s.read(timeout=deadline - time.time())
            if el is None:
                break
            if el.tag == q(NS_CLIENT, "iq") and el.get("id") == id_:
                return el
            self.handle(el)
        raise RuntimeError("no answer to %s" % id_)

    def take(self, pat, n):
        found, keep = [], []
        for line in self.lines:
            if len(found) < n and pat.search(line):
                found.append(line)
            else:
                keep.append(line)
        self.lines = keep
        return found

    def wait(self, regex, n, seconds):
        pat = re.compile(regex)
        deadline = time.time() + seconds
        found = self.take(pat, n)
        while len(found) < n and time.time() < deadline:
            self.pump(min(1, deadline - time.time()))
            found += self.take(pat, n - len(found))
        return found

    def message(self, to, typ, inner, id_=None):
        id_ = id_ or "x%d" % time.time_ns()
        self.s.write("<message to=%s type='%s' id=%s>%s</message>" % (quoteattr(to), typ, quoteattr(id_), inner))
        return id_


def step(se, line):
    cmd, _, rest = line.partition(":")
    if cmd == "presence":
        se.s.write("<presence/>")
    elif cmd in ("send", "sendn"):
        if cmd == "send":
            to, _, body = rest.partition(":")
            bodies = [body]
        else:
            to, prefix, n = rest.split(":", 2)
            bodies = ["%s %d" % (prefix, i) for i in range(1, int(n) + 1)]
        for body in bodies:
            se.last = se.message(to, "chat", "<body>%s</body><markable xmlns='urn:xmpp:chat-markers:0'/>"
                                 "<active xmlns='http://jabber.org/protocol/chatstates'/>" % escape(body))
            print("sent %s" % se.last)
    elif cmd == "correct":
        to, id_, body = rest.split(":", 2)
        id_ = se.last if id_ == "last" else id_
        print("sent %s" % se.message(to, "chat", "<body>%s</body><replace xmlns='urn:xmpp:message-correct:0' id=%s/>"
                                      % (escape(body), quoteattr(id_))))
    elif cmd == "react":
        to, id_, emoji = rest.split(":", 2)
        id_ = se.last if id_ == "last" else id_
        print("sent %s" % se.message(to, "chat", "<reactions xmlns='urn:xmpp:reactions:0' id=%s><reaction>%s</reaction>"
                                      "</reactions><store xmlns='urn:xmpp:hints'/>" % (quoteattr(id_), escape(emoji))))
    elif cmd in ("composing", "paused"):
        se.message(rest, "chat", "<%s xmlns='http://jabber.org/protocol/chatstates'/>" % cmd)
        print("sent %s" % cmd)
    elif cmd == "displayed":
        to, id_ = rest.split(":", 1)
        id_ = se.seen if id_ == "last-seen" else id_
        se.message(to, "chat", "<displayed xmlns='urn:xmpp:chat-markers:0' id=%s/>" % quoteattr(id_))
        print("sent displayed")
    elif cmd == "join":
        target, _, n = rest.partition(":")
        se.s.write("<presence to=%s><x xmlns='%s'><history maxstanzas='%s'/></x></presence>"
                   % (quoteattr(target), NS_MUC, n or "20"))
        print("joining %s" % target)
    elif cmd == "leave":
        se.s.write("<presence type='unavailable' to=%s/>" % quoteattr(rest))
        print("leaving %s" % rest)
    elif cmd in ("gc", "gcn"):
        if cmd == "gc":
            to, _, body = rest.partition(":")
            bodies = [body]
        else:
            to, prefix, n = rest.split(":", 2)
            bodies = ["%s %d" % (prefix, i) for i in range(1, int(n) + 1)]
        for body in bodies:
            se.last = se.message(to, "groupchat", "<body>%s</body>" % escape(body))
            print("sent %s" % se.last)
    elif cmd == "vcard":
        r = xc.ask(se.s, "<vCard xmlns='vcard-temp'><NICKNAME>%s</NICKNAME></vCard>" % escape(rest),
                   "vc%d" % time.time_ns(), "set")
        print("vcard %s" % xc.outcome(r))
    elif cmd in ("expect", "count"):
        if cmd == "expect":
            regex, secs = rest.rsplit(":", 1)
            n = 1
        else:
            regex, n, secs = rest.rsplit(":", 2)
            n = int(n)
        found = se.wait(regex, n, float(secs))
        if cmd == "expect":
            if not found:
                print("timeout %s" % regex)
                for l in se.lines[-15:]:
                    print("  seen: %s" % l)
                se.failed = True
                return
            m = re.search(r" id=(\S+)", found[0])
            se.seen = m.group(1) if m else None
            se.seen_line = found[0]
            print(found[0])
        else:
            print("count %d" % len(found))
            if len(found) < n:
                se.failed = True
    elif cmd == "dump":
        se.pump(float(rest))
        for l in se.lines:
            print(l)
        se.lines = []
    elif cmd == "sleep":
        se.pump(float(rest))
    elif cmd == "upload":
        data = png()
        r = xc.ask(se.s, "<request xmlns='urn:xmpp:http:upload:0' filename=%s size='%d' content-type='image/png'/>"
                   % (quoteattr(rest), len(data)), "up%d" % time.time_ns(), "get", "upload." + HOST)
        slot = r.find("{urn:xmpp:http:upload:0}slot")
        if slot is None:
            print("upload %s" % xc.outcome(r))
            se.failed = True
            return
        put = slot.find("{urn:xmpp:http:upload:0}put")
        get = slot.find("{urn:xmpp:http:upload:0}get").get("url")
        req = urllib.request.Request(put.get("url"), data=data, method="PUT",
                                     headers=dict([("Content-Type", "image/png")] +
                                                  [(h.get("name"), h.text or "") for h in put]))
        urllib.request.urlopen(req, timeout=30).read()
        se.upload = (get, len(data))
        print("uploaded %s %s %d" % (get, hashlib.sha256(data).hexdigest(), len(data)))
    elif cmd == "share":
        to, more = rest.split(":", 1)
        url, name, mime, size = more.rsplit(":", 3)
        if url == "last":
            url, size = se.upload[0], str(se.upload[1])
        meta = "".join("<%s>%s</%s>" % (k, escape(v), k) for k, v in
                       (("media-type", mime), ("name", name), ("size", size)))
        se.last = se.message(to, "chat", "<body>%s</body><file-sharing xmlns='urn:xmpp:sfs:0'>"
                             "<file xmlns='urn:xmpp:file:metadata:0'>%s</file><sources>"
                             "<url-data xmlns='http://jabber.org/protocol/url-data' target=%s/></sources>"
                             "</file-sharing><x xmlns='jabber:x:oob'><url>%s</url></x>"
                             % (escape(url), meta, quoteattr(url), escape(url)))
        print("sent %s" % se.last)
    elif cmd == "fetch":
        url = rest
        if url == "last-seen":
            m = re.search(r" oob=(\S+)", se.seen_line or "")
            url = m.group(1) if m else ""
        try:
            data = urllib.request.urlopen(url, timeout=30).read()
            print("fetched %s %d" % (hashlib.sha256(data).hexdigest(), len(data)))
        except Exception as e:
            print("fetch %s: %s" % (url, e))
            se.failed = True
    elif cmd == "device":
        r = se.ask("<device xmlns='%s' id=%s name='rig'/>" % (NS_E2E, quoteattr(rest)))
        d = r.find("{%s}device" % NS_E2E)
        out = xc.outcome(r)
        print("device %s%s" % (out, " user=%s" % d.get("user") if d is not None else ""))
        if out != "result":
            se.failed = True
    elif cmd == "resume":
        r = se.ask("<resume xmlns='%s'/>" % NS_E2E)
        d = r.find("{%s}resume" % NS_E2E)
        if d is None:
            print("resume %s" % xc.outcome(r))
            se.failed = True
        else:
            print("resume device=%s queued=%s count=%s" % (d.get("device"), d.get("queued"), d.get("count")))
    elif cmd == "todevice":
        typ, txn, dev, more = rest.split(":", 3)
        mxid, _, js = more.partition(" ")
        r = se.ask("<to-device xmlns='%s' type=%s txn=%s><user id=%s><device id=%s>%s</device></user></to-device>"
                   % (NS_E2E, quoteattr(typ), quoteattr(txn), quoteattr(mxid), quoteattr(dev), escape(js)))
        out = xc.outcome(r)
        print("to-device %s" % out)
        if out != "result":
            se.failed = True
    else:
        raise SystemExit("unknown step %s" % line)
    sys.stdout.flush()


def png(side=8):
    """A small PNG of random pixels, a real image for the servers that look."""
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    rows = b"".join(b"\0" + os.urandom(side * 3) for _ in range(side))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", side, side, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def main():
    jid, cred = sys.argv[1], sys.argv[2]
    password, _, resource = cred.partition("/")
    se = Session(jid, password, resource or "rig")
    try:
        for line in sys.argv[3:]:
            step(se, line)
    finally:
        se.pump(0.5)
        se.s.close()
    # the steps after a failed expect still run (each is a check of its
    # own); the exit status says one failed
    sys.exit(1 if se.failed else 0)


if __name__ == "__main__":
    main()
