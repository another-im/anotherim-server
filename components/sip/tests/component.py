#!/usr/bin/env python3
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
"""The gateway alone, in one container: FreeSWITCH as start.sh configures it,
between an XMPP server and an operator that are both played here.

  component.py [CASE...]     (all cases; FreeSWITCH is started and stopped here)

The server's side is XEP-0114 by hand, so that a stanza may be anything; the
operator is a small SIP server on UDP that answers by the number called:
...01 answers, ...02 is busy, ...03 rings on, ...04 does not exist. No sound
here: tests/sip.sh of the repository measures that with real clients.
"""
import hashlib, os, re, signal, socket, subprocess, sys, threading, time, traceback
import xml.etree.ElementTree as ET

DOMAIN, GW, SECRET = "example.test", "sip.example.test", "s3cret&<\">"
ALICE, BOB = "alice@example.test", "bob@example.test"
JMI, JINGLE = "urn:xmpp:jingle-message:0", "urn:xmpp:jingle:1"
FP = "02:1A:CC:54:27:AB:EB:9C:53:3F:3E:4B:65:2E:7D:46:3F:54:42:CD:54:F1:7A:03:A2:7D:F9:B0:7F:46:19:B2"
PEOPLE = "/tmp/people"
failed = passed = 0


def ok(what, good, seen=""):
    global failed, passed
    if good:
        passed += 1
        print("ok   ", what)
    else:
        failed += 1
        print("FAIL ", what, str(seen)[:700] if seen else "")
    sys.stdout.flush()
    return good


class Server:
    """the XMPP server: one component at a time"""

    def __init__(self):
        self.listen = socket.create_server(("127.0.0.1", 5347))
        self.box, self.cv, self.conn, self.up, self.raw = [], threading.Condition(), None, 0, ""
        self.broken, self.mute, self.came = None, False, 0
        self.pings, self.held = "result", []     # how pings are answered: result, error, or held back
        threading.Thread(target=self.run, daemon=True).start()

    def run(self):
        while True:
            c, _ = self.listen.accept()
            self.came += 1
            try:
                self.session(c)
            except (OSError, ET.ParseError) as e:
                self.broken = e if isinstance(e, ET.ParseError) else self.broken
                c.close()
            with self.cv:
                self.conn = None
                self.cv.notify_all()

    def session(self, c):
        p = ET.XMLPullParser(["start", "end"])
        depth = 0
        while True:
            data = c.recv(65536)
            if not data:
                return
            if self.mute:
                continue
            self.raw += data.decode("utf-8", "replace")
            p.feed(data)
            for ev, el in p.read_events():
                if ev == "start":
                    depth += 1
                    if depth == 1:
                        c.sendall(b"<?xml version='1.0'?><stream:stream xmlns:stream='http://etherx.jabber.org/streams' xmlns='jabber:component:accept' id='s1' from='sip.example.test'>")
                    continue
                depth -= 1
                if depth == 0:
                    c.sendall(b"</stream:stream>")
                    c.close()
                    return
                if depth != 1:
                    continue
                if el.tag.endswith("}handshake"):
                    if el.text != hashlib.sha1(("s1" + SECRET).encode()).hexdigest():
                        print("FAIL  the handshake is wrong: the secret is not what was given")
                        os._exit(1)
                    c.sendall(b"<handshake/>")
                    with self.cv:
                        self.conn, self.up = c, self.up + 1
                        self.cv.notify_all()
                elif el.tag.endswith("}iq") and el.get("type") == "get" and el.find("{urn:xmpp:ping}ping") is not None:
                    if self.pings == "hold":
                        self.held.append(el.get("id"))
                    else:
                        self.pong(el.get("id"), self.pings)
                else:
                    with self.cv:
                        self.box.append(el)
                        self.cv.notify_all()

    def pong(self, id, type="result"):
        self.send("<iq type='%s' id='%s' from='%s' to='%s'>%s</iq>" % (type, id, DOMAIN, GW, "" if type == "result" else
                  "<error type='cancel'><service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error>"))

    def send(self, xml):
        self.conn.sendall(xml.encode())

    def drop(self):
        c = self.conn
        c.shutdown(socket.SHUT_RDWR)

    def wait_up(self, n=1, t=25):
        with self.cv:
            return self.cv.wait_for(lambda: self.conn is not None and self.up >= n, t)

    def take(self, pred, t=5):
        end = time.time() + t
        with self.cv:
            while True:
                for i, el in enumerate(self.box):
                    if pred(el):
                        return self.box.pop(i)
                left = end - time.time()
                if left <= 0:
                    return None
                self.cv.wait(left)

    def clear(self):
        with self.cv:
            self.box.clear()


class Operator:
    """the telephone company, on UDP 5070"""

    def __init__(self):
        self.s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.s.bind(("127.0.0.1", 5070))
        self.seen, self.invites, self.cv = [], {}, threading.Condition()
        threading.Thread(target=self.run, daemon=True).start()

    def answer(self, msg, to, status, extra="", body=""):
        head = [l for l in msg.split("\r\n\r\n")[0].split("\r\n")[1:]]
        keep = [l for l in head if re.match(r"(?i)(via|from|call-id|cseq|record-route):", l)]
        t = [l for l in head if l.lower().startswith("to:")][0]
        if "tag=" not in t and status != "100 Trying":
            t += ";tag=op1"
        out = "SIP/2.0 %s\r\n%s\r\n%s\r\nContact: <sip:op@127.0.0.1:5070>\r\n%s%sContent-Length: %d\r\n\r\n%s" % (
            status, "\r\n".join(keep), t, extra, "Content-Type: application/sdp\r\n" if body else "", len(body), body)
        self.s.sendto(out.encode(), to)

    def run(self):
        while True:
            data, addr = self.s.recvfrom(65536)
            msg = data.decode("utf-8", "replace")
            method = msg.split(" ", 1)[0]
            with self.cv:
                self.seen.append(msg)
                self.cv.notify_all()
            if method == "INVITE":
                user = re.match(r"INVITE sip:([^@]*)@", msg).group(1)
                cid = re.search(r"(?im)^call-id: *(\S+)", msg).group(1)
                self.answer(msg, addr, "100 Trying")
                if cid in self.invites:
                    continue
                self.invites[cid] = (msg, addr)
                self.answer(msg, addr, "180 Ringing") if user[-2:] in ("01", "02", "03") else None
                if user.endswith("01"):
                    self.answer(msg, addr, "200 OK", body="v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nc=IN IP4 127.0.0.1\r\nt=0 0\r\nm=audio 5080 RTP/AVP 8 101\r\na=rtpmap:101 telephone-event/8000\r\n")
                elif user.endswith("02"):
                    self.answer(msg, addr, "486 Busy Here")
                elif user.endswith("04"):
                    self.answer(msg, addr, "404 Not Found")
            elif method == "CANCEL":
                self.answer(msg, addr, "200 OK")
                cid = re.search(r"(?im)^call-id: *(\S+)", msg).group(1)
                if cid in self.invites:
                    self.answer(*self.invites[cid], "487 Request Terminated")
            elif method == "REGISTER" and not re.search(r"(?im)^authorization:", msg):
                self.answer(msg, addr, "401 Unauthorized", 'WWW-Authenticate: Digest realm="op.test", nonce="n1", algorithm=MD5, qop="auth"\r\n')
            elif method in ("BYE", "OPTIONS", "REGISTER"):
                self.answer(msg, addr, "200 OK")

    def wait(self, what, t=5):
        """the first message not taken yet that begins with WHAT"""
        end = time.time() + t
        with self.cv:
            while True:
                for i, m in enumerate(self.seen):
                    if m.startswith(what):
                        return self.seen.pop(i)
                left = end - time.time()
                if left <= 0:
                    return None
                self.cv.wait(left)

    def call(self, number, caller="+3725550009", frm=None, cid=None, to=None):
        """an INVITE of the operator's to the gateway"""
        cid = cid or "in%d" % time.time_ns()
        sdp = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nc=IN IP4 127.0.0.1\r\nt=0 0\r\nm=audio 5080 RTP/AVP 8 101\r\na=rtpmap:101 telephone-event/8000\r\n"
        s = frm or self.s
        s.sendto(("INVITE sip:%s@127.0.0.1:5060 SIP/2.0\r\nVia: SIP/2.0/UDP %s:%d;branch=z9hG4bK%s;rport\r\nMax-Forwards: 70\r\nFrom: <sip:%s@op.test>;tag=a%s\r\n"
                  "To: <sip:%s@127.0.0.1>\r\nCall-ID: %s\r\nCSeq: 1 INVITE\r\nContact: <sip:op@127.0.0.1:5070>\r\nContent-Type: application/sdp\r\nContent-Length: %d\r\n\r\n%s"
                  % ((number,) + s.getsockname() + (cid, caller, cid, to or number, cid, len(sdp), sdp))).encode(), ("127.0.0.1", 5060))
        return cid

    def cancel(self, number, cid, caller="+3725550009"):
        self.s.sendto(("CANCEL sip:%s@127.0.0.1:5060 SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:5070;branch=z9hG4bK%s;rport\r\nFrom: <sip:%s@op.test>;tag=a%s\r\n"
                       "To: <sip:%s@127.0.0.1>\r\nCall-ID: %s\r\nCSeq: 1 CANCEL\r\nContent-Length: 0\r\n\r\n" % (number, cid, caller, cid, number, cid)).encode(), ("127.0.0.1", 5060))


class Dns:
    """the name server of the case `address`: company.test has the address it is given; None: it answers nothing at all"""

    def __init__(self):
        with open("/etc/resolv.conf", "w") as f:
            f.write("nameserver 127.0.0.1\n")
        self.ip = None
        self.s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.s.bind(("127.0.0.1", 53))
        threading.Thread(target=self.run, daemon=True).start()

    def name(self, ip):
        self.ip = ip

    def run(self):
        while True:
            q, addr = self.s.recvfrom(4096)
            if self.ip is None:
                continue
            end = 12
            while q[end]:
                end += q[end] + 1
            end += 5
            mine = q[12:end - 4].lower() == b"\x07company\x04test\x00"
            a = mine and q[end - 4:end - 2] == b"\0\1"
            # (another type of its name: no such record; another name: no such name)
            self.s.sendto(q[:2] + (b"\x81\x80" if mine else b"\x81\x83") + b"\0\1" + (b"\0\1" if a else b"\0\0") + b"\0\0\0\0" + q[12:end]
                          + (b"\xc0\x0c\0\1\0\1\0\0\0\1\0\4" + socket.inet_aton(self.ip) if a else b""), addr)


class Gateway:
    def __init__(self, **more):
        self.log = open("/tmp/gateway.log", "ab")
        self.at = self.log.tell()
        env = dict(os.environ, SIP_DOMAIN=GW, XMPP_DOMAIN=DOMAIN, COMPONENT_SECRET=SECRET, XMPP_SERVER="127.0.0.1", XMPP_PORT="5347", SIP_IP="203.0.113.9",
                   SIP_TRUNK="127.0.0.1:5070", SIP_TRANSPORT="udp", SIP_USER="trunkuser", SIP_PORT="5060", SIP_PASSWORD="tr&nk<pw>", OWN_IP="127.0.0.1", PEOPLE=PEOPLE, SIP_RING="4", SIP_NEAR="1")     # (the operator played here is on the loopback)
        env.update(more)
        self.env = env
        self.p = subprocess.Popen(["/usr/share/sip/start.sh"], env=env, stdout=self.log, stderr=self.log, stdin=subprocess.DEVNULL)

    def text(self):
        with open("/tmp/gateway.log", "rb") as f:
            f.seek(self.at)
            return f.read().decode("utf-8", "replace")

    def healthy(self):
        return subprocess.run(["/usr/share/sip/start.sh", "check"], env=self.env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0

    def stop(self, t=20):
        self.p.send_signal(signal.SIGTERM)
        try:
            return self.p.wait(t)
        except subprocess.TimeoutExpired:
            self.p.kill()
            return None


def people(text):
    with open(PEOPLE + ".new", "w") as f:
        f.write(text)
    os.rename(PEOPLE + ".new", PEOPLE)


TABLE = "%s +37251234567 +372 2 60\n%s +37251234568 - 1 60\n" % (ALICE, BOB)
n = 0


def sid():
    global n
    n += 1
    return "sid%d" % n


def local(tag):
    return tag.rsplit("}", 1)[-1]


def jmi(el, what, s):
    x = el.find("{%s}%s" % (JMI, what))
    return local(el.tag) == "message" and x is not None and x.get("id") == s


def jin(el, action, s):
    x = el.find("{%s}jingle" % JINGLE)
    return x is not None and x.get("action") == action and x.get("sid") == s


def propose(xm, who, number, s, to=None):
    xm.send("<message type='chat' id='m%s' from='%s' to='%s'><propose xmlns='%s' id='%s'><description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/></propose></message>"
            % (s, who, to or "%s@%s" % (number, GW), JMI, s))


def description(candidates=True):
    return ("<content creator='initiator' name='0' senders='both'><description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'>"
            "<payload-type id='111' name='opus' clockrate='48000' channels='2'><parameter name='useinbandfec' value='1'/></payload-type><payload-type id='8' name='PCMA' clockrate='8000'/>"
            "<payload-type id='110' name='telephone-event' clockrate='48000'/><rtcp-mux/></description><transport xmlns='urn:xmpp:jingle:transports:ice-udp:1' ufrag='8hhy' pwd='asd88fgpdd777uzjYhagZg'>"
            "<fingerprint xmlns='urn:xmpp:jingle:apps:dtls:0' hash='sha-256' setup='%s'>%s</fingerprint>%s</transport></content>"
            % ("actpass" if candidates else "active", FP, CAND if candidates else ""))


CAND = "<candidate component='1' foundation='1' generation='0' id='c' ip='192.0.2.33' network='1' port='45664' priority='2130706431' protocol='udp' type='host'/>"


def jingle(xm, who, to, action, s, inside="", iq=None):
    iq = iq or "q%s%d" % (s, time.time_ns())
    xm.send("<iq type='set' id='%s' from='%s' to='%s'><jingle xmlns='%s' action='%s' sid='%s'>%s</jingle></iq>" % (iq, who, to, JINGLE, action, s, inside))
    return xm.take(lambda e: e.get("id") == iq and e.get("type") in ("result", "error"))


def condition(el):
    if el is None:
        return "no answer"
    if el.get("type") == "result":
        return "result"
    return " ".join(local(x.tag) for x in el.find("{*}error"))


def reason(el):
    r = el.find("{%s}jingle/{%s}reason" % (JINGLE, JINGLE)) if el is not None else None
    return local(r[0].tag) if r is not None else None


def call_out(xm, who, number, s):
    """propose, proceed, session-initiate; the answer's condition"""
    propose(xm, who, number, s)
    p = xm.take(lambda e: jmi(e, "proceed", s))
    if p is None:
        return "no proceed"
    return condition(jingle(xm, who, p.get("from"), "session-initiate", s, description()))


# ---- the cases ----

def case_strangers(xm, op, gw):
    """nobody of another server gets as far as proceed, a call, or an answer that there is a gateway"""
    s = sid()
    propose(xm, "mallory@evil.example/x", "+3725550001", s)
    ok("a stranger's propose is answered by nothing", xm.take(lambda e: e.get("to", "").startswith("mallory"), 2) is None)
    r = jingle(xm, "mallory@evil.example/x", "+3725550001@%s/sip" % GW, "session-initiate", s, description())
    ok("a stranger's session-initiate: service-unavailable", condition(r) == "service-unavailable", condition(r))
    xm.send("<iq type='get' id='d1' from='mallory@evil.example/x' to='%s'><query xmlns='http://jabber.org/protocol/disco#info'/></iq>" % GW)
    ok("a stranger's disco: service-unavailable", condition(xm.take(lambda e: e.get("id") == "d1")) == "service-unavailable")
    xm.send("<presence type='subscribe' from='mallory@evil.example' to='+3725550001@%s'/>" % GW)
    r = xm.take(lambda e: e.get("to") == "mallory@evil.example")
    ok("a stranger's subscription is refused", r is not None and r.get("type") == "unsubscribed")
    ok("and the operator heard of nothing", op.wait("INVITE", 1) is None)


def case_sender(xm, op, gw):
    """a call is ended and answered by its own device alone, whoever knows its session id"""
    s, me = sid(), ALICE + "/phone"
    ok("alice calls", call_out(xm, me, "+3725550003", s) == "result")
    ok("the operator rings", op.wait("INVITE") is not None)
    end = "<reason><success/></reason>"
    for who in ("mallory@evil.example/x", BOB + "/phone", ALICE + "/laptop"):
        jingle(xm, who, "+3725550003@%s/sip" % GW, "session-terminate", s, end)
        ok("session-terminate from %s ends nothing" % who, op.wait("CANCEL", 1.5) is None)
    xm.send("<message type='chat' from='%s/laptop' to='+3725550003@%s'><retract xmlns='%s' id='%s'/></message>" % (BOB, GW, JMI, s))
    ok("retract from bob ends nothing", op.wait("CANCEL", 1.5) is None)
    r = jingle(xm, me, "+3725550003@%s/sip" % GW, "session-terminate", s, "<reason><cancel/></reason>")
    ok("from her own device it does", condition(r) == "result" and op.wait("CANCEL") is not None, condition(r))


def case_takeover(xm, op, gw):
    """a call to alice is taken by alice's devices alone, and by one of them"""
    op.call("+37251234567")
    p = xm.take(lambda e: e.get("to") == ALICE and e.find("{%s}propose" % JMI) is not None)
    if not ok("alice's devices are rung", p is not None):
        return
    s, frm = p.find("{%s}propose" % JMI).get("id"), p.get("from")
    ok("from the caller's number", frm == "+3725550009@%s/sip" % GW, frm)
    go = "<message type='chat' from='%s' to='%s'><proceed xmlns='" + JMI + "' id='" + s + "'/></message>"
    xm.send(go % ("mallory@evil.example/x", frm))
    xm.send(go % (BOB + "/phone", frm))
    ok("a stranger's proceed gets no session", xm.take(lambda e: jin(e, "session-initiate", s), 1.5) is None)
    xm.send(go % (ALICE + "/phone", frm))
    i = xm.take(lambda e: jin(e, "session-initiate", s))
    ok("her phone gets it", i is not None and i.get("to") == ALICE + "/phone")
    t = i.find(".//{urn:xmpp:jingle:transports:ice-udp:1}transport") if i is not None else None
    ok("with DTLS, ICE and the outside address", t is not None and t.find("{urn:xmpp:jingle:apps:dtls:0}fingerprint") is not None
       and [c.get("ip") for c in t if local(c.tag) == "candidate"][:1] == ["203.0.113.9"], ET.tostring(i) if i is not None else "")
    xm.send(go % (ALICE + "/laptop", frm))
    r = xm.take(lambda e: jmi(e, "retract", s))
    ok("her laptop, later, is told to stop", r is not None and r.get("to") == ALICE + "/laptop")
    r = jingle(xm, BOB + "/phone", frm, "session-accept", s, description())
    ok("bob cannot accept it", condition(r) == "item-not-found unknown-session", condition(r))
    r = jingle(xm, ALICE + "/laptop", frm, "session-accept", s, description())
    ok("nor her laptop", condition(r) == "item-not-found unknown-session", condition(r))
    r = jingle(xm, ALICE + "/phone", frm, "session-terminate", s, "<reason><busy/></reason>")
    ok("her phone is busy: the operator is told", condition(r) == "result" and op.wait("SIP/2.0 486") is not None)


def case_out(xm, op, gw):
    """calls out: every end a call may have, with its reason"""
    me = ALICE + "/phone"
    s = sid()
    ok("a call that is answered", call_out(xm, me, "+3725550001", s) == "result")
    inv = op.wait("INVITE") or ""
    ok("the number with its +", inv.startswith("INVITE sip:+3725550001@"), inv[:80])
    ok("the call is confirmed every 5 minutes, or the operator ends it", re.search(r"(?im)^(session-expires|x): *300", inv) is not None, inv)
    ok("the caller's number in P-Asserted-Identity", "+37251234567@" in "".join(re.findall(r"(?im)^p-asserted-identity:.*$", inv)), inv)
    ok("no address of hers goes to the operator", "alice" not in inv and "example.test" not in inv.replace("sip.example.test", ""), inv)
    ok("ringing", xm.take(lambda e: jin(e, "session-info", s)) is not None)
    a = xm.take(lambda e: jin(e, "session-accept", s))
    c = [x.get("ip") for x in a.iter() if local(x.tag) == "candidate"] if a is not None else []
    ok("session-accept, at the outside address alone", bool(c) and set(c) == {"203.0.113.9"}, c)
    ok("she hangs up: the operator gets BYE", condition(jingle(xm, me, "+3725550001@%s/sip" % GW, "session-terminate", s, "<reason><success/></reason>")) == "result" and op.wait("BYE") is not None)
    for number, want in (("+3725550002", "busy"), ("+3725550004", "gone")):
        s = sid()
        call_out(xm, me, number, s)
        t = xm.take(lambda e: jin(e, "session-terminate", s))
        ok("%s: %s" % (number, want), reason(t) == want, reason(t))
    s = sid()
    op.seen.clear()
    call_out(xm, me, "+3725550003", s)
    op.wait("INVITE")
    ok("she gives up while it rings: CANCEL", condition(jingle(xm, me, "+3725550003@%s/sip" % GW, "session-terminate", s, "<reason><cancel/></reason>")) == "result" and op.wait("CANCEL") is not None)
    s = sid()
    r = jingle(xm, me, "+3725550002@%s" % GW, "session-initiate", s, description())
    ok("a client without XEP-0353 calls the number itself", condition(r) == "result" and op.wait("INVITE") is not None, condition(r))
    xm.take(lambda e: jin(e, "session-terminate", s))
    ok("the log has the call, and no whole number", "0001" not in gw.text() and "+3725...01" in gw.text(), gw.text()[-500:])


def case_refusals(xm, op, gw):
    """who may not, and that they are told why"""
    op.seen.clear()
    for who, number, words in ((ALICE, "112", "Emergency numbers do not work"), (ALICE, "+4930123456", "may not call this number"), (ALICE, "+37290012345", "costs more"),
                               (ALICE, "+372090012345", "no 0 behind it"), (ALICE, "+3721182", "Only full international numbers"),
                               (BOB, "+3725550001", "may not call"), ("carol@example.test", "+3725550001", "may not make telephone calls")):
        s = sid()
        propose(xm, who + "/phone", number, s)
        r = xm.take(lambda e: jmi(e, "reject", s))
        ok("%s to %s: reject" % (who, number), r is not None)
        m = xm.take(lambda e: local(e.tag) == "message" and e.find("{*}body") is not None and e.get("to") == who)
        ok("and told: %s" % words, m is not None and words in m.find("{*}body").text, ET.tostring(m) if m is not None else "")
        r = jingle(xm, who + "/phone", "%s@%s/sip" % (number, GW), "session-initiate", s, description())
        t = xm.take(lambda e: jin(e, "session-terminate", s))
        ok("without propose the same", condition(r) == "result" and reason(t) == "decline", condition(r))
        xm.take(lambda e: local(e.tag) == "message" and e.find("{*}body") is not None, 1)
    ok("the operator heard of none of it", op.wait("INVITE", 1) is None)
    ok("the log says which range the line would have to name", "+37290" in gw.text())
    people(TABLE.replace("2 60", "1 60"))
    time.sleep(2.2)
    a, b = sid(), sid()
    ok("one call at once: the first", call_out(xm, ALICE + "/phone", "+3725550003", a) == "result")
    propose(xm, ALICE + "/laptop", "+3725550003", b)
    r = xm.take(lambda e: jmi(e, "reject", b))
    ok("the second is busy", r is not None and r.find(".//{%s}busy" % JINGLE) is not None)
    r = jingle(xm, ALICE + "/laptop", "+3725550003@%s/sip" % GW, "session-initiate", b, description())
    ok("also without asking first", reason(xm.take(lambda e: jin(e, "session-terminate", b))) == "busy")
    jingle(xm, ALICE + "/phone", "+3725550003@%s/sip" % GW, "session-terminate", a, "<reason><cancel/></reason>")
    people(TABLE)
    time.sleep(2.2)


def case_in(xm, op, gw):
    """calls in: refused, busy, given up, nobody there, nobody's number, an odd caller"""
    rung = lambda e: e.find("{%s}propose" % JMI) is not None
    for what, want in (("<reject xmlns='%s' id='%s'/>", "SIP/2.0 603"), ("<reject xmlns='%s' id='%s'><reason xmlns='urn:xmpp:jingle:1'><busy/></reason></reject>", "SIP/2.0 486")):
        op.seen.clear()
        op.call("37251234567")
        p = xm.take(rung)
        ok("rung, and the caller hears it ring", p is not None and op.wait("SIP/2.0 180") is not None)
        if p is None:
            return
        s = p.find("{%s}propose" % JMI).get("id")
        xm.send("<message type='chat' from='%s/phone' to='%s'>%s</message>" % (ALICE, p.get("from"), what % (JMI, s)))
        ok("refused: %s" % want, op.wait(want) is not None, op.seen)
    op.seen.clear()
    cid = op.call("+37251234567")
    p = xm.take(rung)
    s = p.find("{%s}propose" % JMI).get("id")
    op.cancel("+37251234567", cid)
    ok("the caller gives up: retract to all her devices", (lambda r: r is not None and r.get("to") == ALICE)(xm.take(lambda e: jmi(e, "retract", s))))
    op.seen.clear()
    op.call("+37251234567")
    p = xm.take(rung)
    s = p.find("{%s}propose" % JMI).get("id")
    ok("no app of hers says a word (as one that lets no stranger ring): her caller hears it ring, then no answer (480)", op.wait("SIP/2.0 480", 9) is not None, op.seen)
    ok("and the operator of the gateway reads that no device rang", "no device rang" in gw.text())
    ok("and it stops ringing", xm.take(lambda e: jmi(e, "retract", s)) is not None)
    op.call("+37251230000")
    ok("nobody's number: 404", op.wait("SIP/2.0 404") is not None, op.seen)
    ok("and nobody is rung", xm.take(rung, 1) is None)
    for caller in ("anonymous", "%3Cb%3E%0Aevil", "1" * 200, "alice%40example.test"):
        op.call("+37251234567", caller)
        p = xm.take(rung)
        ok("caller %.20s is anonymous" % caller, p is not None and p.get("from") == "anonymous@%s/sip" % GW, p.get("from") if p is not None else "not rung")
        if p is not None:
            xm.send("<message type='chat' from='%s/phone' to='%s'><reject xmlns='%s' id='%s'/></message>" % (ALICE, p.get("from"), JMI, p.find("{%s}propose" % JMI).get("id")))
            op.wait("SIP/2.0 603")
    ok("the log has nothing of it", "evil" not in gw.text())
    other = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    other.bind(("127.0.0.77", 0))
    other.settimeout(4)
    op.call("+37251234567", frm=other)
    got = ""
    try:
        while not re.match(r"SIP/2.0 [3-6]", got):
            got = other.recvfrom(65536)[0].decode()
    except OSError:
        pass
    ok("an INVITE that is not the operator's: 403", got.startswith("SIP/2.0 403"), got[:60])
    ok("and nobody is rung", xm.take(rung, 1) is None)


def case_presence(xm, op, gw):
    """a number as a contact, and typed in"""
    xm.send("<presence type='subscribe' from='%s' to='+3725550001@%s'/>" % (ALICE, GW))
    r = xm.take(lambda e: local(e.tag) == "presence" and e.get("type") == "subscribed")
    p = xm.take(lambda e: local(e.tag) == "presence" and e.get("type") is None)
    ok("a number accepts, and is there", r is not None and p is not None and p.get("from") == "+3725550001@%s/sip" % GW)
    ver = p.find("{http://jabber.org/protocol/caps}c").get("ver")
    xm.send("<iq type='get' id='d2' from='%s/phone' to='+3725550001@%s/sip'><query xmlns='http://jabber.org/protocol/disco#info' node='n#%s'/></iq>" % (ALICE, GW, ver))
    q = xm.take(lambda e: e.get("id") == "d2").find("{http://jabber.org/protocol/disco#info}query")
    ids = ["%s/%s//%s<" % (i.get("category"), i.get("type"), i.get("name")) for i in q if local(i.tag) == "identity"]
    fs = sorted(f.get("var") for f in q if local(f.tag) == "feature")
    import base64
    ok("its caps are what it says", base64.b64encode(hashlib.sha1(("".join(ids) + "".join(f + "<" for f in fs)).encode()).digest()).decode() == ver, (ids, fs, ver))
    ok("a client finds there what shows the call button", {"urn:xmpp:jingle:1", "urn:xmpp:jingle-message:0", "urn:xmpp:jingle:apps:rtp:audio", "urn:xmpp:jingle:apps:dtls:0", "urn:xmpp:jingle:transports:ice-udp:1"} <= set(fs))
    xm.send("<presence type='subscribe' from='%s' to='112@%s'/>" % (ALICE, GW))
    r = xm.take(lambda e: local(e.tag) == "presence" and e.get("from") == "112@" + GW)
    m = xm.take(lambda e: local(e.tag) == "message")
    ok("112 is no contact, and she is told", r is not None and r.get("type") == "unsubscribed" and m is not None and "Emergency" in m.find("{*}body").text)
    xm.send("<iq type='set' id='g1' from='%s/phone' to='%s'><query xmlns='jabber:iq:gateway'><prompt>+372 555-0001</prompt></query></iq>" % (ALICE, GW))
    r = xm.take(lambda e: e.get("id") == "g1")
    ok("a number typed in becomes its address", r is not None and r.findtext(".//{jabber:iq:gateway}jid") == "+3725550001@" + GW, ET.tostring(r) if r is not None else "")
    xm.send("<iq type='set' id='g2' from='%s/phone' to='%s'><query xmlns='jabber:iq:gateway'><prompt>112</prompt></query></iq>" % (ALICE, GW))
    ok("112 does not", condition(xm.take(lambda e: e.get("id") == "g2")) == "not-acceptable")
    xm.send("<iq type='get' id='d3' from='%s/phone' to='%s'><query xmlns='http://jabber.org/protocol/disco#info'/></iq>" % (ALICE, GW))
    i = xm.take(lambda e: e.get("id") == "d3").find(".//{http://jabber.org/protocol/disco#info}identity")
    ok("the gateway is gateway/pstn", i.get("category") + "/" + i.get("type") == "gateway/pstn")


def case_ask(xm, op, gw):
    """the gateway asks to be a contact, each person once, so that callers nobody knows ring"""
    asks = lambda who: xm.take(lambda e: local(e.tag) == "presence" and e.get("type") == "subscribe" and e.get("to") == who, 4)
    people(TABLE + "dora@example.test +37251234569 - 1 60\n")
    p = asks("dora@example.test")
    ok("a new line: she is asked, by the gateway, with its name", p is not None and p.get("from") == GW and p.findtext("{http://jabber.org/protocol/nick}nick") == "Telephone", ET.tostring(p) if p is not None else "")
    ok("and told what for", p is not None and "ring here" in p.findtext("{*}status"))
    xm.send("<presence type='subscribed' from='dora@example.test' to='%s'/>" % GW)
    r = xm.take(lambda e: local(e.tag) == "presence" and e.get("to") == "dora@example.test" and e.get("type") is None)
    ok("she accepts: the gateway is there", r is not None and r.get("from") == GW)
    xm.send("<presence type='subscribe' from='dora@example.test' to='%s'/>" % GW)
    r = xm.take(lambda e: local(e.tag) == "presence" and e.get("to") == "dora@example.test" and e.get("type") == "subscribed")
    ok("she asks back: accepted", r is not None and r.get("from") == GW)
    people(TABLE)
    time.sleep(2.2)
    people(TABLE + "dora@example.test +37251234569 - 2 60\n")
    ok("the table changes: she is not asked again", asks("dora@example.test") is None)
    people(TABLE)
    time.sleep(1.2)


def case_malformed(xm, op, gw):
    """what a broken client sends is answered, and FreeSWITCH stands"""
    me, to = ALICE + "/phone", "+3725550003@%s/sip" % GW
    good = description()
    for what, bad in (("no content", ""), ("no transport", re.sub("<transport.*</transport>", "", good)), ("a line break in the content's name", good.replace("name='0'", "name='0&#10;a=x'")),
                      ("no fingerprint", re.sub("<fingerprint.*</fingerprint>", "", good)), ("another hash", good.replace("sha-256", "sha-1")), ("video alone", good.replace("media='audio'", "media='video'")),
                      ("no codec", re.sub("<payload-type.*<rtcp-mux/>", "", good)), ("a line break in the ufrag", good.replace("8hhy", "8hhy&#13;&#10;a=x:1"))):
        r = jingle(xm, me, to, "session-initiate", sid(), bad)
        ok("%s: bad-request" % what, condition(r).startswith("bad-request"), condition(r))
    r = jingle(xm, me, to, "session-initiate", "x" * 129, good)
    ok("a session id too long: bad-request", condition(r) == "bad-request", condition(r))
    s = sid()
    ok("a call", call_out(xm, me, "+3725550003", s) == "result")
    ok("the same id again: conflict", condition(jingle(xm, me, to, "session-initiate", s, good)) == "conflict")
    for action in ("content-add", "transport-replace", "description-info", "nonsense"):
        r = jingle(xm, me, to, action, s, good)
        ok("%s: not implemented, and the call goes on" % action, condition(r) == "feature-not-implemented", condition(r))
    r = jingle(xm, me, to, "session-accept", s, good)
    ok("an accept of her own call: out of order", "unexpected-request" in condition(r), condition(r))
    many = good.replace("</transport>", "".join("<candidate component='1' ip='198.51.100.%d' port='%d' priority='1' type='host'/>" % (i % 250 + 1, i + 1) for i in range(2000)) + "</transport>")
    r = jingle(xm, me, to, "transport-info", s, many)
    ok("two thousand candidates", condition(r) == "result", condition(r))
    # the most a server lets through: 512 KiB from another server's client, 72 levels deep
    big = good.replace("</transport>", ("<candidate component='1' ip='198.51.100.7' port='7' priority='1' type='host'/>" * 6700) + "</transport>")
    r = jingle(xm, me, to, "transport-info", s, big)
    ok("half a megabyte (%d KiB)" % (len(big) // 1024), condition(r) == "result", condition(r))
    r = jingle(xm, me, to, "transport-info", s, "<content name='0'>" + "<a>" * 70 + "</a>" * 70 + "</content>")
    ok("72 levels", condition(r) == "result", condition(r))
    xm.send("<message type='chat' from='%s' to='%s'><proceed xmlns='%s'/></message><message from='%s' to='%s'/><iq from='%s' to='%s' id='e' type='error'/><presence from='%s' to='%s'/>"
            % (me, to, JMI, me, to, me, to, me, to))
    op.seen.clear()
    r = jingle(xm, me, to, "session-terminate", s)
    ok("a terminate without a reason", condition(r) == "result" and op.wait("CANCEL") is not None)
    ok("FreeSWITCH stands", gw.p.poll() is None)


def case_long(xm, op, gw):
    """an address that does not fit is refused whole: cut, it could end inside a letter, and the server closes a stream with such bytes"""
    to, ups = "x" * 100 + "@" + GW + "/" + "\u00e9" * 511, xm.up
    for who in (ALICE, "carol@example.test"):
        s = sid()
        propose(xm, who + "/phone", "", s, to)
        r = jingle(xm, who + "/phone", to, "session-initiate", s, description())
        ok("%s: refused, in whole letters" % who, condition(r) == "item-not-found", condition(r))
        time.sleep(0.5)
    ok("the stream stands", xm.up == ups and xm.broken is None, (xm.up - ups, xm.broken))
    xm.wait_up()


def case_errors(xm, op, gw):
    """a device answers our requests with an error: "it rings" ends nothing, our answer ends the call at the operator too"""
    me, s = ALICE + "/phone", sid()
    fail = lambda el: xm.send("<iq type='error' id='%s' from='%s' to='%s'><error type='cancel'><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
                              % (el.get("id"), el.get("to"), el.get("from")))
    op.seen.clear()
    call_out(xm, me, "+3725550003", s)
    r = xm.take(lambda e: jin(e, "session-info", s))
    fail(r)
    ok("an error to session-info: the call goes on", op.wait("CANCEL", 2) is None and xm.take(lambda e: jin(e, "session-terminate", s), 0.5) is None)
    jingle(xm, me, "+3725550003@%s/sip" % GW, "session-terminate", s, "<reason><cancel/></reason>")
    s = sid()
    op.seen.clear()
    call_out(xm, me, "+3725550001", s)
    a = xm.take(lambda e: jin(e, "session-accept", s))
    time.sleep(0.5)
    fail(a)
    ok("an error to session-accept: BYE", op.wait("BYE", 4) is not None)
    jingle(xm, me, "+3725550001@%s/sip" % GW, "session-terminate", s, "<reason><success/></reason>")
    # a call in: the device refuses the session itself
    op.call("+37251234567")
    p = xm.take(lambda e: e.find("{%s}propose" % JMI) is not None)
    s = p.find("{%s}propose" % JMI).get("id")
    xm.send("<message type='chat' from='%s' to='%s'><proceed xmlns='%s' id='%s'/></message>" % (me, p.get("from"), JMI, s))
    fail(xm.take(lambda e: jin(e, "session-initiate", s)))
    ok("an error to session-initiate: the caller hears of it before the time is up", op.wait("SIP/2.0 4", 2) is not None or op.wait("SIP/2.0 5", 0.1) is not None, op.seen)


def case_minutes(xm, op, gw):
    """the day's minutes end a call, and she is told; a line taken out ends its call"""
    me = ALICE + "/phone"
    people(TABLE.replace("2 60", "2 0"))
    time.sleep(2.2)
    s = sid()
    propose(xm, me, "+3725550001", s)
    m = xm.take(lambda e: local(e.tag) == "message" and e.find("{*}body") is not None)
    ok("no minutes: refused with the reason", m is not None and "minutes" in m.find("{*}body").text)
    people(TABLE)
    time.sleep(2.2)
    s = sid()
    op.seen.clear()
    ok("a call that is answered", call_out(xm, me, "+3725550001", s) == "result" and xm.take(lambda e: jin(e, "session-accept", s)) is not None)
    people(TABLE.replace("2 60", "2 0"))
    t = xm.take(lambda e: jin(e, "session-terminate", s), 6)
    ok("the minutes are up: it ends, on both sides", reason(t) == "expired" and op.wait("BYE") is not None, reason(t))
    ok("with the words", t is not None and "minutes" in (t.findtext(".//{%s}text" % JINGLE) or ""))
    m = xm.take(lambda e: local(e.tag) == "message" and e.find("{*}body") is not None)
    ok("and a message", m is not None and "minutes" in m.find("{*}body").text)
    people(TABLE)
    time.sleep(2.2)


def case_server_gone(xm, op, gw):
    """the XMPP server goes away in a call: the call's end is told when it is back"""
    me, s = ALICE + "/phone", sid()
    op.seen.clear()
    ok("a call that is answered", call_out(xm, me, "+3725550001", s) == "result" and xm.take(lambda e: jin(e, "session-accept", s)) is not None)
    inv = op.wait("INVITE")
    ups = xm.up
    xm.drop()
    time.sleep(0.5)
    # the operator hangs up meanwhile
    get = lambda h: re.search(r"(?im)^%s: *(.*)$" % h, inv).group(1).strip()
    op.s.sendto(("BYE %s SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:5070;branch=z9hG4bKbye;rport\r\nFrom: %s;tag=op1\r\nTo: %s\r\nCall-ID: %s\r\nCSeq: 7 BYE\r\nContent-Length: 0\r\n\r\n"
                 % (re.search(r"<(.*?)>", get("contact")).group(1), get("to"), get("from"), get("call-id"))).encode(), ("127.0.0.1", 5060))
    ok("the operator's BYE is taken", op.wait("SIP/2.0 200") is not None, op.seen[-2:])
    ok("connected again", xm.wait_up(ups + 1))
    ok("and her phone hears of the end", xm.take(lambda e: jin(e, "session-terminate", s), 8) is not None)
    ok("the next call works", call_out(xm, me, "+3725550002", sid()) == "result")
    time.sleep(1)


def case_lost_end(xm, op, gw):
    """the server falls silent in a call, and the call's end goes into nothing: it is sent once more to the next connection"""
    me, s = ALICE + "/phone", sid()
    op.seen.clear()
    ok("a call that is answered", call_out(xm, me, "+3725550001", s) == "result" and xm.take(lambda e: jin(e, "session-accept", s)) is not None)
    inv = op.wait("INVITE")
    ups = xm.up
    xm.mute = True
    get = lambda h: re.search(r"(?im)^%s: *(.*)$" % h, inv).group(1).strip()
    op.s.sendto(("BYE %s SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:5070;branch=z9hG4bKbye2;rport\r\nFrom: %s;tag=op1\r\nTo: %s\r\nCall-ID: %s\r\nCSeq: 7 BYE\r\nContent-Length: 0\r\n\r\n"
                 % (re.search(r"<(.*?)>", get("contact")).group(1), get("to"), get("from"), get("call-id"))).encode(), ("127.0.0.1", 5060))
    ok("the operator's BYE is taken", op.wait("SIP/2.0 200") is not None, op.seen[-2:])
    time.sleep(2)
    # (the connection it falls silent on stays deaf; the next one hears)
    came = xm.came
    end = time.time() + 45
    while xm.came == came and time.time() < end:
        time.sleep(0.2)
        xm.mute = xm.came == came
    ok("the silent server is left after some 30 s", xm.wait_up(ups + 1, 40))
    t = xm.take(lambda e: jin(e, "session-terminate", s), 8)
    ok("her phone hears of the end", t is not None and t.get("to") == me)
    ok("once", xm.take(lambda e: jin(e, "session-terminate", s), 2) is None)
    time.sleep(12)     # (a ping is answered)
    ups = xm.up
    xm.drop()
    ok("connected again", xm.wait_up(ups + 1))
    ok("what the server has had is not sent again", xm.take(lambda e: jin(e, "session-terminate", s), 3) is None)


def case_pings(xm, op, gw):
    """which ends of calls the server has had: those before the ping it answers, not those after; an error is an answer too"""
    me = ALICE + "/phone"

    def end_of_a_call():
        s = sid()
        op.seen.clear()
        call_out(xm, me, "+3725550002", s)
        return s if xm.take(lambda e: jin(e, "session-terminate", s)) is not None else None

    def again(s):
        ups = xm.up
        xm.drop()
        return xm.wait_up(ups + 1) and xm.take(lambda e: jin(e, "session-terminate", s), 3) is not None

    def held(n, t=25):
        end = time.time() + t
        while len(xm.held) < n and time.time() < end:
            time.sleep(0.1)
        return len(xm.held) >= n

    xm.held.clear()
    xm.pings = "hold"
    ok("a ping, a call's end, a ping", held(1) and (s := end_of_a_call()) is not None and held(2))
    xm.pong(xm.held[0])
    time.sleep(0.5)
    ok("the first alone is answered: the end is sent once more", again(s))
    xm.held.clear()
    s = end_of_a_call()
    held(1)
    xm.pings = "error"
    xm.pong(xm.held[-1], "error")
    time.sleep(0.5)
    ok("the ping behind it is answered with an error: it is not", s is not None and not again(s))
    xm.pings = "result"


def case_stop(xm, op, gw):
    """stopped as compose stops it, in a call: both sides hear of it"""
    me, s = ALICE + "/phone", sid()
    op.seen.clear()
    ok("a call that is answered", call_out(xm, me, "+3725550001", s) == "result" and xm.take(lambda e: jin(e, "session-accept", s)) is not None)
    t0 = time.time()
    rc = gw.stop()
    ok("it stops by itself in 10 s", rc is not None and time.time() - t0 < 10, "%s after %.1f s" % (rc, time.time() - t0))
    ok("the operator got BYE", op.wait("BYE", 1) is not None)
    ok("her phone got session-terminate", xm.take(lambda e: jin(e, "session-terminate", s), 1) is not None)
    out = gw.text()
    ok("no secret in the log", SECRET not in out and "tr&nk" not in out and "s3cret" not in out)


def case_account(xm, op, gw):
    """our account at the operator is itself somebody's number: a call for another number is not that person's (a gateway of its own)"""
    gw.stop()
    ups = xm.up
    g = Gateway(SIP_USER="37251234568")
    xm.wait_up(ups + 1)
    time.sleep(1)
    xm.clear()
    rung = lambda e: e.find("{%s}propose" % JMI) is not None
    for to, who in (("+37251234567", ALICE), ("37251234568", BOB), ("51234567", ALICE), ("+37251230000", BOB)):
        op.seen.clear()
        op.call("37251234568", to=to)
        p = xm.take(rung)
        ok("sent to the account, To %s: %s rings" % (to, who), p is not None and p.get("to") == who, p.get("to") if p is not None else "nobody")
        if p is not None:
            xm.send("<message type='chat' from='%s/phone' to='%s'><reject xmlns='%s' id='%s'/></message>" % (p.get("to"), p.get("from"), JMI, p.find("{%s}propose" % JMI).get("id")))
            op.wait("SIP/2.0 603")
    g.stop()


def case_address(xm, op, gw):
    """the operator's name: it has no address at the start, gets one, gets another; calls are taken from where it is (a gateway of its own)"""
    if gw.p.poll() is None:
        gw.stop()
    dns = Dns()
    name = dns.name
    other = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    other.bind(("127.0.0.77", 5070))
    other.settimeout(3)
    rung = lambda e: e.find("{%s}propose" % JMI) is not None

    def taken(frm=None):
        """a call in from there: is alice rung"""
        xm.clear()
        op.seen.clear()
        op.call("+37251234567", frm=frm)
        p = xm.take(rung, 3)
        if p is not None:
            xm.send("<message type='chat' from='%s/phone' to='%s'><reject xmlns='%s' id='%s'/></message>" % (ALICE, p.get("from"), JMI, p.find("{%s}propose" % JMI).get("id")))
            time.sleep(0.3)
        return p is not None

    def until(what, t):
        end = time.time() + t
        while not what() and time.time() < end:
            time.sleep(0.2)
        return what()

    try:
        # the name server is not there yet
        ups = xm.up
        g = Gateway(SIP_TRUNK="company.test:5070", SIP_LOOKUP="1")
        time.sleep(3)
        r = subprocess.run(["/usr/share/sip/start.sh", "check"], env=g.env, capture_output=True, text=True)
        ok("no address: the container is not healthy, and says why", r.returncode != 0 and "company.test has no address we can take calls from" in r.stdout, r)
        ok("and the log", "company.test has no address yet" in g.text(), g.text()[-300:])
        op.seen.clear()
        name("127.0.0.1")
        ok("the name appears: registered within seconds", op.wait("REGISTER", 12) is not None and xm.wait_up(ups + 1), g.text()[-300:])
        ok("and healthy", until(g.healthy, 5), g.text()[-300:])
        ok("a call in is taken", taken(), g.text()[-300:])
        ok("one from elsewhere is not", not taken(other))
        s, me = sid(), ALICE + "/phone"
        op.seen.clear()
        ok("a call out", call_out(xm, me, "+3725550001", s) == "result" and xm.take(lambda e: jin(e, "session-accept", s), 8) is not None, g.text()[-300:])
        name("127.0.0.77")
        ok("the company moves: a call from the new address is taken", until(lambda: "127.0.0.77" in g.text(), 5) and taken(other), g.text()[-300:])
        time.sleep(7)
        ok("one from the old address is refused after a few looks", not taken() and op.wait("SIP/2.0 403", 1) is not None, g.text()[-300:])
        ok("the call that ran goes on", op.wait("BYE", 0.5) is None and xm.take(lambda e: jin(e, "session-terminate", s), 0.5) is None)
        jingle(xm, me, "+3725550001@%s/sip" % GW, "session-terminate", s, "<reason><success/></reason>")
        ok("until she hangs up", op.wait("BYE", 4) is not None)
        name(None)
        time.sleep(9)
        ok("no name server for a while: what was known stays", g.healthy() and taken(other), g.text()[-300:])
        g.stop()
        # it goes on without the name in the end, and finds it later
        ups = xm.up
        g = Gateway(SIP_TRUNK="company.test:5070", SIP_LOOKUP="1", SIP_WAIT="2")
        ok("it waits for so long and no longer", xm.wait_up(ups + 1, 25), g.text()[-300:])
        time.sleep(1)
        ok("calls are refused then", not taken() and op.wait("SIP/2.0 403", 1) is not None and not g.healthy(), g.text()[-300:])
        name("127.0.0.1")
        ok("until the name is there", until(g.healthy, 12) and taken(), g.text()[-300:])
        ok("and it registers at once", op.wait("REGISTER", 12) is not None, g.text()[-300:])
        g.stop()
        # a name that leads nowhere an operator can be: a DNS filter's 0.0.0.0, which FreeSWITCH would take for everybody
        for ip, near in (("0.0.0.0", "1"), ("255.255.255.255", "1"), ("127.0.0.1", "0")):
            name(ip)
            ups = xm.up
            g = Gateway(SIP_TRUNK="company.test:5070", SIP_LOOKUP="1", SIP_WAIT="1", SIP_NEAR=near)
            xm.wait_up(ups + 1, 25)
            time.sleep(1.5)
            ok("%s: nobody rings, neither from there nor from elsewhere" % ip, not taken(other) and not taken(), g.text()[-300:])
            ok("%s: not healthy, and the log says where the name leads" % ip, not g.healthy() and "leads to " + ip in g.text(), g.text()[-300:])
            g.stop()
        name("0.0.0.0")
        for bad in ("0.0.0.0", "0.0.0.0/32", "::", "10.0.0.0/0"):
            r = subprocess.run(["/usr/share/sip/start.sh"], env=dict(g.env, SIP_FROM=bad), capture_output=True, text=True, timeout=20)
            ok("SIP_FROM=%s is refused" % bad, r.returncode == 2 and "would be everybody" in r.stderr, r)
    finally:
        name("127.0.0.1")
        other.close()
        g.stop()


def case_silent(xm, op, gw):
    """a server that takes the connection and says nothing is left after 10 s, and the container is not healthy meanwhile (a gateway of its own)"""
    if gw.p.poll() is None:
        gw.stop()
    xm.mute, came = True, xm.came
    g = Gateway()
    end = time.time() + 40
    healthy = 0
    while xm.came < came + 2 and time.time() < end:
        healthy += g.healthy()
        time.sleep(1)
    ok("it tries anew", xm.came >= came + 2, xm.came - came)
    ok("and is not healthy", healthy == 0, "%d times healthy" % healthy)
    xm.mute, ups = False, xm.up
    ok("the server answers again: connected", xm.wait_up(ups + 1, 40))
    time.sleep(1)
    ok("and healthy", g.healthy())
    g.p.kill()
    g.p.wait()


def case_many(xm, op, gw):
    """more than 32 calls: a device that answers without a candidate does not hold its call for ever (a gateway of its own)"""
    if gw.p.poll() is None:
        gw.stop()
    people("%s +37251234567 +372 100 60\n%s +37251234568 - 1 60\n" % (ALICE, BOB))
    ups = xm.up
    g = Gateway(SIP_RTP_PORTS="30400-30699", SIP_RING="60")
    xm.wait_up(ups + 1)
    time.sleep(2)
    xm.clear()
    out = []
    for i in range(40):
        out.append(sid())
        call_out(xm, ALICE + "/phone", "+3725550003", out[-1])
        time.sleep(0.15)     # (sessions-per-second: 20 channels, two a call)
    rings = sum(xm.take(lambda e: jin(e, "session-info", s), 2) is not None for s in out)
    waiting = []
    for i in range(8):
        op.call("+37251234568")
        p = xm.take(lambda e: e.find("{%s}propose" % JMI) is not None)
        if p is None:
            break
        s, frm = p.find("{%s}propose" % JMI).get("id"), p.get("from")
        xm.send("<message type='chat' from='%s/phone' to='%s'><proceed xmlns='%s' id='%s'/></message>" % (BOB, frm, JMI, s))
        xm.take(lambda e: jin(e, "session-initiate", s))
        jingle(xm, BOB + "/phone", frm, "session-accept", s, description(False))
        waiting.append(s)
    ok("40 calls ring and 8 wait for a candidate", rings == 40 and len(waiting) == 8, (rings, len(waiting)))
    time.sleep(8)
    ended = [s for s in waiting if xm.take(lambda e: jin(e, "session-terminate", s), 0.1) is not None]
    ok("each of the 8 ends", len(ended) == len(waiting), "%d of %d" % (len(ended), len(waiting)))
    g.p.kill()
    g.p.wait()
    people(TABLE)


def case_ports(xm, op, gw):
    """how many calls the sound's ports carry, and that one more is refused, not broken (a gateway of its own, with 20 ports)"""
    gw.stop()
    ups = xm.up
    people("%s +37251234567 +372 100 60\n" % ALICE)
    small = Gateway(SIP_RTP_PORTS="30400-30419")
    ok("up with 20 ports", xm.wait_up(ups + 1))
    op.seen.clear()
    op.wait("REGISTER", 10)
    time.sleep(1)
    up = 0
    for i in range(7):
        s = sid()
        call_out(xm, ALICE + "/phone", "+3725550001", s)
        if xm.take(lambda e: jin(e, "session-accept", s), 4) is None:
            t = xm.take(lambda e: jin(e, "session-terminate", s), 4)
            print("     ", small.text().splitlines()[-1])
            ok("the call that finds no port ends with a reason", reason(t) is not None, reason(t))
            break
        up += 1
    ok("20 ports carry 5 calls: four a call", up == 5, up)
    small.stop()
    people(TABLE)


def case_sound(xm, op, gw):
    """a stranger who sends sound into a running call does not become its other end (two gateways of its own)"""
    if gw.p.poll() is None:
        gw.stop()
    theirs, stranger = (socket.socket(socket.AF_INET, socket.SOCK_DGRAM) for _ in "ab")
    theirs.bind(("127.0.0.1", 5080))
    stranger.bind(("127.0.0.77", 5090))
    for follow in ("0", "1"):
        ups = xm.up
        op.seen.clear()
        g = Gateway(SIP_DEBUG="1", SIP_FOLLOW=follow)
        xm.wait_up(ups + 1)
        op.wait("REGISTER", 10)
        time.sleep(1)
        s = sid()
        call_out(xm, ALICE + "/phone", "+3725550001", s)
        port = int(re.search(r"m=audio (\d+)", op.wait("INVITE") or "m=audio 9").group(1))
        up = xm.take(lambda e: jin(e, "session-accept", s)) is not None
        for i in range(60):
            stranger.sendto(b"\x80\x08" + i.to_bytes(2, "big") + (i * 160).to_bytes(4, "big") + b"evil" + b"\xd5" * 160, ("127.0.0.1", port))
            time.sleep(0.02)
        time.sleep(1)
        if follow == "0":
            ok("SIP_DEBUG=1 shows the operator's password and the component's secret to nobody", not re.search(r"tr&(amp;)?nk|s3cret", g.text()),
               [l[:200] for l in g.text().splitlines() if re.search(r"tr&(amp;)?nk|s3cret", l)][:3])
        moved = "127.0.0.77" in "".join(l for l in g.text().splitlines() if "Auto Changing" in l)
        ok("the call's sound goes on to the operator's own address" if follow == "0" else "with SIP_FOLLOW=1 it follows whoever sends, as the documentation warns", up and moved == (follow == "1"), (up, moved, port))
        g.stop()


ORDER = ["strangers", "sender", "takeover", "out", "refusals", "in", "presence", "ask", "malformed", "long", "errors", "minutes", "server_gone", "lost_end", "pings", "stop", "account", "address", "silent", "many", "ports", "sound"]


def main():
    names = sys.argv[1:] or ORDER
    people(TABLE)
    xm, op = Server(), Operator()
    gw = Gateway()
    if not xm.wait_up():
        print("FAIL  no component connected\n" + gw.text()[-3000:])
        return 1
    asked = [xm.take(lambda e: local(e.tag) == "presence" and e.get("type") == "subscribe" and e.get("to") == who) for who in (ALICE, BOB)]
    ok("at the start each person is asked for a contact", all(a is not None for a in asked))
    reg = op.wait("REGISTER", 10)
    ok("registered at the operator", reg is not None and "trunkuser" in reg)
    op.wait("REGISTER", 10)     # (again, with the password's answer)
    time.sleep(1)
    for name in names:
        print("--", globals()["case_" + name].__doc__)
        xm.clear()
        try:
            globals()["case_" + name](xm, op, gw)
        except Exception:
            ok("the case ran to its end", False, traceback.format_exc()[-600:])
        if gw.p.poll() is not None and name not in ("stop", "account", "address", "silent", "many", "ports", "sound"):
            ok("FreeSWITCH is still there", False, gw.text()[-1500:])
            break
    if gw.p.poll() is None:
        gw.stop()
    print("component: %d checks, %d failed" % (passed + failed, failed))
    return 1 if failed else 0


sys.exit(main())
