#!/usr/bin/env python3
"""The XMPP client of the live tests (login.sh, push.sh), with nothing but the
standard library: direct TLS (the certificate is not checked; the test's is
self-signed) and SASL2 (XEP-0388) with Bind 2, by SCRAM-SHA-256 without
channel binding or by a FAST token (XEP-0484, HT-SHA-256-NONE).

Usage: xmpp-client.py COMMAND ARGS..., one of these (the test scripts that
call each check the `<what>: <outcome>` lines it prints):

  login HOST PORT JID PASSWORD NEWPASSWORD
  services HOST PORT JID PASSWORD
  send HOST PORT JID PASSWORD TO BODY...
  bounces HOST PORT JID PASSWORD TO COUNT SECONDS
  pepquota HOST PORT JID PASSWORD [LIMIT [PAUSE]]
  mamfill HOST PORT JID PASSWORD TO COUNT SIZE
  keep HOST PORT JID PASSWORD
  held HOST PORT JID PASSWORD
  waiting HOST PORT JID PASSWORD OTHERJID OTHERPASSWORD
  acked HOST PORT DOMAIN WRITERS READERS RATE
  publish1 HOST PORT JID PASSWORD NODE SIZE
  upload HOST PORT JID PASSWORD SERVICE BASE...
  slots HOST PORT JID PASSWORD SERVICE BASE [N*]SIZE[?|~SECONDS]...
  delfile HOST PORT JID PASSWORD OTHERJID OTHERPASSWORD SERVICE BASE SIZE
  compslots HOST PORT NAME SECRET FROM SERVICE BASE [N*]SIZE[?|~SECONDS]...
  peplast HOST PORT DOMAIN
  capslost HOST PORT JID PASSWORD
  raw HOST PORT JID PASSWORD STANZA...
  kinds HOST PORT JID PASSWORD TO
  quiet HOST PORT JID PASSWORD TO BODY
  call HOST PORT JID PASSWORD TO
  subscribe HOST PORT JID PASSWORD TO TYPE NICK STATUS
  block HOST PORT JID PASSWORD WHO
  wsscram HOST PORT PATH JID PASSWORD FLAG
  blocked HOST PORT JID PASSWORD WHO
  push HOST PORT JID PASSWORD CONTACT NAME PUSHJID NODE FIELD=VALUE...
  room HOST PORT JID PASSWORD ROOM NICK
  webroom HOST PORT OWNER OWNERPASSWORD JOINER JOINERPASSWORD ROOM [paste]
  webregister HOST PORT DOMAIN USER PASSWORD
  websub HOST PORT USER USERPASSWORD STRANGER STRANGERPASSWORD
  powroom HOST PORT OWNER OWNERPASSWORD JOINER JOINERPASSWORD ROOM [SUBSCRIBER SUBSCRIBERPASSWORD]
  roomraw HOST PORT JID PASSWORD ROOM NICK STANZA...
  groupchat HOST PORT JID PASSWORD ROOM NICK BODY [OCCUPANTID]
  appserver HOST PORT NAME SECRET SECONDS
  component HOST PORT NAME SECRET [SERVICE streamhost:]
  gateway HOST PORT NAME SECRET USER COUNT
  privcomp HOST PORT NAME SECRET DOMAIN
  proxy65 HOST PORT PROXY JID PASSWORD TARGET TARGETPASSWORD
  recv HOST PORT JID PASSWORD SECONDS
  idle HOST PORT JID PASSWORD answer|mute|mute-sm SECONDS
  phone HOST PORT JID PASSWORD PUSHJID NODE MODE SECONDS FIELD=VALUE...
  register HOST PORT DOMAIN USER PASSWORD [TOKEN]
  invitereg HOST PORT DOMAIN USER PASSWORD TOKEN|-
  unregister HOST PORT JID PASSWORD
  cam HOST PORT JID PASSWORD OTHERJID OTHERPASSWORD
  burst HOST PORT JID PASSWORD READER PASSWORD COUNT PAGE [ROOM]
  deaf HOST PORT JID PASSWORD ROOM/NICK SECONDS
  fenable HOST PORT JID PASSWORD PUSHJID NODE offline|hibernate|frozen:SECONDS|resumed:SECONDS|cut:ID FIELD=VALUE...
  fsend HOST PORT JID PASSWORD TO KIND...
  fmuc HOST PORT JID PASSWORD ROOM NICK KIND...
  fread HOST PORT JID PASSWORD CHAT marker|mds|message
  compsend HOST PORT NAME SECRET FROM TO XML
  guest HOST PORT DOMAIN CONTACT ROOM MUXROOM HOLD [plain|sasl2]
  anon HOST PORT DOMAIN pow|nopow|wrong
  anon2 HOST PORT DOMAIN pow|nopow|wrong
  anonidle HOST PORT DOMAIN SECONDS
  nouser2 HOST PORT JID PASSWORD
  sasl2offer HOST PORT JID
  anonflood HOST PORT DOMAIN COUNT
  mucroom HOST PORT JID PASSWORD ROOM NICK
  muxroom HOST PORT JID PASSWORD SERVICE SLUG
  muxlevel HOST PORT JID PASSWORD ROOM NICK all|mentions|none
  muxlink HOST PORT JID PASSWORD SERVICE SLUG JID2 PASSWORD2
  xchat PORT ALICE PASSWORD BOB PASSWORD HOSTA HOSTB HOSTC
  xmuc PORT ROOM OWNER PASSWORD HOST U2 PASSWORD HOST2 U3 PASSWORD HOST3
  mucafter PORT ROOM TAG U2 PASSWORD HOST2 U3 PASSWORD HOST3
  hold HOST PORT JID PASSWORD SECONDS STANZA|+N...
  xwebroom HOST PORT OWNER OWNERPASSWORD JOINER JOINERPASSWORD ROOM
  xwebreg FORMBASE POSTBASE DOMAIN USER PASSWORD
  info HOST PORT JID PASSWORD TO
  leaves HOST PORT JID PASSWORD OTHERJID OTHERPASSWORD BODY
  finds HOST PORT JID PASSWORD OTHERJID
  iqset HOST PORT JID PASSWORD TO XML
  features HOST PORT JID PASSWORD TO
  stubcomp HOST,HOST... PORT NAME SECRET SECONDS
  avatar HOST PORT JID PASSWORD OTHERJID OTHERPASSWORD ROUNDS
  offer HOST PORT DOMAIN [PLAINPORT]
  mechs HOST PORT JID PASSWORD MECHANISM...
  openlist HOST PORT JID PASSWORD READER READERPASSWORD
  turn HOST PORT JID PASSWORD [TURN_HOST [PEER]]
  cinvite HOST PORT JID PASSWORD
  mammuc HOST PORT JID PASSWORD ROOM NICK
  fetch URL BASE
  pclients HOST PORT JID PASSWORD
  pepput HOST PORT JID PASSWORD NODE MAXITEMS ITEM...
  pepids HOST PORT JID PASSWORD NODE
  comptry HOST PORT NAME SECRET STANZA...
  compraw HOST PORT NAME SECRET SECONDS STANZA...
  refuse HOST PORT NAME SECRET CONDITION TYPE
  fleet HOST PORT DOMAIN SECONDS USER,STATE,PUSHJID,NODE[,FIELD=VALUE...]...
  steady HOST PORT JID PASSWORD SECONDS
  s2splain HOST PORT DOMAIN FROM
  s2s HOST PORT TO FROM PEM STANZA...
  upload1 HOST PORT JID PASSWORD SERVICE BASE
  ownroom HOST PORT JID PASSWORD ROOM NICK BODY
  stanzaid HOST PORT JID PASSWORD TOJID TOPASSWORD BODY
  roomhistory HOST PORT JID PASSWORD ROOM NICK
  noproof HOST PORT DOMAIN USER PASSWORD
  firstblock HOST PORT JID PASSWORD WHO WHOPASSWORD
  moderate HOST PORT OWNER PASSWORD OTHER OTHERPASSWORD ROOM
  anonhold HOST PORT DOMAIN COUNT SECONDS
  wsguest HOST PORT PATH DOMAIN
  grants HOST PORT NAME SECRET SECONDS
  bookmark HOST PORT JID PASSWORD ROOM...
  renameroom HOST PORT JID PASSWORD ROOM NAME
  foreignroom HOST PORT JID PASSWORD OTHER OTHERPASSWORD ROOM dino|gajim|noarchive
  forgedid HOST PORT JID PASSWORD TO TOPASSWORD
  late HOST PORT JID PASSWORD SENDER SENDERPASSWORD ROUNDS [WAITING]
  handover HOST PORT JID PASSWORD SENDER SENDERPASSWORD [MANY]
  token HOST PORT JID PASSWORD DEVICE
  tokenlogin HOST PORT JID TOKEN DEVICE
  pwends HOST[,HOST,HOST] PORT JID PASSWORD NEWPASSWORD PUSHJID
  pwlate HOST PORT JID PASSWORD NEWPASSWORD
  pwbegun HOST PORT JID PASSWORD NEW NEWER
  webtoken HOST PORT wss:PATH@HOST WEBPORT JID PASSWORD
      (login, offer, mechs, cam and the others over SASL2 take wss:PATH@HOST for HOST too)
  archive HOST PORT JID PASSWORD TO
  classic HOST PORT JID PASSWORD SECONDS
  roster HOST PORT JID PASSWORD [CONTACT NAME]
  closedroom HOST PORT OWNER PASSWORD ROOM ADMIN MEMBER
  roommembers HOST PORT OWNER PASSWORD ROOM
  wrongs HOST PORT JID PASSWORD COUNT
  atonce HOST PORT JID PASSWORD COUNT
  hangup HOST PORT JID PASSWORD COUNT
  iqto HOST PORT JID PASSWORD TO get|set XML
  iqxml ...                                     the same, the answer printed as it is
  xguest PORT DOMAIN GUESTHOST ROOM MEMBER PASSWORD MEMBERHOST HOLD
  tgupdate HOST PORT link|after JID PASSWORD
  pepnodes HOST PORT NAME SECRET JID PASSWORD
      the component NAME (PORT its listener on HOST) asks pubsub things as JID (XEP-0356), whose own
      session made its OMEMO device lists and bookmarks: a line each, `allowed` (the server ran it),
      `refused` (an error) or `no answer`; the same of messages in JID's name, a made-up
      pubsub notification among them, and of NAME's own plain gets, not in JID's name; and whether
      JID was shown no such notification and the device lists are as JID left them
  xroster PORT NAME SECRET COMPONENTPORT COMPONENTHOST JID PASSWORD HOST ITEM
  cert PORT DOMAIN HOST...
"""

import base64, hashlib, hmac, os, re, socket, ssl, struct, sys, time, uuid
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape, quoteattr

NS_CLIENT = "jabber:client"
NS_SASL2 = "urn:xmpp:sasl:2"
NS_FAST = "urn:xmpp:fast:0"
NS_FRAMING = "urn:ietf:params:xml:ns:xmpp-framing"
NS_BIND2 = "urn:xmpp:bind:0"
NS_SM = "urn:xmpp:sm:3"
NS_PING = "urn:xmpp:ping"
NS_DISCO_INFO = "http://jabber.org/protocol/disco#info"


NS_PUSH_WEBPUSH = "https://ns.another.im/push/webpush/0"   # apushd's
NS_PUSH_FCM = "https://ns.another.im/push/fcm/0"


PATIENCE = float(os.environ.get("PATIENCE") or 30)     # seconds to wait for what must come


def q(ns, tag):
    return "{%s}%s" % (ns, tag)


class Stream:
    """One XML stream: write strings, read top-level elements one at a time."""

    def __init__(self, host, port, domain, from_=None):
        ctx = ssl.create_default_context()
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
        raw = socket.create_connection((host, port), timeout=30)
        self.sock = ctx.wrap_socket(raw, server_hostname=domain)
        self.domain = domain
        self.from_ = from_
        self.open()

    def open(self):
        self.parser = ET.XMLPullParser(events=("start", "end"))
        self.depth = 0
        self.pending = []
        self.write("<?xml version='1.0'?><stream:stream xmlns='jabber:client' "
                   "xmlns:stream='http://etherx.jabber.org/streams' version='1.0' "
                   "to=%s%s>" % (quoteattr(self.domain), " from=%s" % quoteattr(self.from_) if self.from_ else ""))

    def write(self, data):
        self.sock.sendall(data.encode())

    def read(self, timeout=None):
        """The next top-level element of the stream, or None on timeout."""
        deadline = time.time() + (PATIENCE if timeout is None else timeout)
        while not self.pending:
            left = deadline - time.time()
            if left <= 0:
                return None
            self.sock.settimeout(left)
            try:
                data = self.sock.recv(65536)
            except (socket.timeout, TimeoutError):
                return None
            if not data:
                raise EOFError("stream closed by the server")
            self.parser.feed(data)
            for event, el in self.parser.read_events():
                if event == "start":
                    self.depth += 1
                else:
                    self.depth -= 1
                    if self.depth == 1:
                        self.pending.append(el)
        return self.pending.pop(0)

    def expect(self, tag):
        el = self.read()
        if el is None or el.tag != tag:
            raise RuntimeError("expected %s, got %s" % (tag, None if el is None else ET.tostring(el)))
        return el

    def close(self):
        try:
            self.write("</stream:stream>")
            self.sock.close()
        except OSError:
            pass


class Scram:
    """SCRAM without channel binding, the client's side: SCRAM-SHA-256, or
    HASH's (sha1, sha512)."""

    def __init__(self, user, password, hash_="sha256"):
        self.password = password
        self.hash = hash_
        self.nonce = base64.b64encode(os.urandom(18)).decode()
        self.bare = "n=%s,r=%s" % (user.replace("=", "=3D").replace(",", "=2C"), self.nonce)
        self.first = "n,," + self.bare

    def final(self, server_first):
        attrs = dict(kv.split("=", 1) for kv in server_first.split(","))
        if not attrs["r"].startswith(self.nonce):
            raise RuntimeError("SCRAM: the server's nonce does not extend ours")
        self.server_first = attrs
        salted = hashlib.pbkdf2_hmac(self.hash, self.password.encode(), base64.b64decode(attrs["s"]), int(attrs["i"]))
        client_key = hmac.new(salted, b"Client Key", self.hash).digest()
        stored_key = hashlib.new(self.hash, client_key).digest()
        without_proof = "c=%s,r=%s" % (base64.b64encode(b"n,,").decode(), attrs["r"])
        auth_message = ",".join([self.bare, server_first, without_proof]).encode()
        signature = hmac.new(stored_key, auth_message, self.hash).digest()
        proof = bytes(a ^ b for a, b in zip(client_key, signature))
        return without_proof + ",p=" + base64.b64encode(proof).decode()


class WebStream(Stream):
    """The same over a WebSocket (RFC 7395), an element a message: HOST is
    wss:PATH@HOST, or ws:PATH@HOST without TLS."""

    def __init__(self, host, port, domain, from_=None):
        scheme, where = host.split(":", 1)
        path, host = where.split("@", 1)
        self.ws = WebSocket(host, port, path, domain, scheme == "wss")
        self.sock = self.ws.sock
        self.domain = domain
        self.from_ = from_
        self.open()

    def open(self):
        self.write("<open xmlns='%s' version='1.0' to=%s%s/>" % (
            NS_FRAMING, quoteattr(self.domain), " from=%s" % quoteattr(self.from_) if self.from_ else ""))

    def write(self, data):
        # an element without a namespace of its own is jabber:client's, which here no stream header declares
        name = re.match(r"<([a-z]+)([^>]*)", data)
        if name and name[1] in ("iq", "message", "presence") and " xmlns=" not in name[2]:
            data = "<%s xmlns='jabber:client'%s" % (name[1], data[1 + len(name[1]):])
        self.ws.send(data)

    def read(self, timeout=None):
        deadline = time.time() + (PATIENCE if timeout is None else timeout)
        while True:
            left = deadline - time.time()
            if left <= 0:
                return None
            self.sock.settimeout(left)
            try:
                el = self.ws.recv()
            except (socket.timeout, TimeoutError):
                return None
            if el.tag == q(NS_FRAMING, "close"):
                raise EOFError("stream closed by the server")
            if el.tag == "{http://etherx.jabber.org/streams}error":
                raise EOFError("stream error: %s" % " ".join(c.tag.split("}")[1] for c in el if not c.tag.endswith("}text")))
            if el.tag != q(NS_FRAMING, "open"):
                return el

    def close(self):
        try:
            self.write("<close xmlns='%s'/>" % NS_FRAMING)
            self.sock.close()
        except OSError:
            pass


class BoshStream(Stream):
    """The same over BOSH (XEP-0124, XEP-0206), enough for a login: HOST is
    bosh:PATH@HOST. A request at a time; closed without an answer, it is given
    up as by a page that is left."""

    def __init__(self, host, port, domain, from_=None):
        self.path, self.host = host.split(":", 1)[1].split("@", 1)
        self.port = port
        self.pending = []
        self.sid = self.http = None
        self.rid = int.from_bytes(os.urandom(4), "big")
        self.ask(" to=%s%s ver='1.6' wait='60' hold='1' xml:lang='en' xmpp:version='1.0' xmlns:xmpp='urn:xmpp:xbosh'"
                 % (quoteattr(domain), " from=%s" % quoteattr(from_) if from_ else ""), "", PATIENCE)

    def ask(self, attributes, data, timeout):
        import http.client
        self.rid += 1
        ctx = ssl.create_default_context()
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
        self.http = http.client.HTTPSConnection(self.host, self.port, timeout=timeout, context=ctx)
        try:
            self.http.request("POST", self.path, "<body xmlns='http://jabber.org/protocol/httpbind' rid='%d'%s%s>%s</body>" % (
                self.rid, " sid=%s" % quoteattr(self.sid) if self.sid else "", attributes, data),
                {"Content-Type": "text/xml; charset=utf-8"})
            answer = self.http.getresponse()
            text = answer.read()
        finally:
            self.http.close()
        if answer.status != 200:
            raise EOFError("BOSH: %d" % answer.status)
        body = ET.fromstring(text)
        self.sid = self.sid or body.get("sid")
        self.pending += list(body)
        if body.get("type") == "terminate" and not self.pending:
            raise EOFError("BOSH: ended, %s" % body.get("condition"))

    def write(self, data):
        self.ask("", data, PATIENCE)

    def read(self, timeout=None):
        deadline = time.time() + (PATIENCE if timeout is None else timeout)
        while not self.pending:
            left = deadline - time.time()
            if left <= 0:
                return None
            try:
                self.ask("", "", left)
            except (socket.timeout, TimeoutError):
                return None
        return self.pending.pop(0)

    def close(self):
        try:
            self.ask(" type='terminate'", "", 5)
        except (OSError, EOFError):
            pass


def stream(host, port, domain, from_=None):
    kind = BoshStream if host.startswith("bosh:") else WebStream if host.startswith(("wss:", "ws:")) else Stream
    return kind(host, port, domain, from_)


def b64(s):
    return base64.b64encode(s if isinstance(s, bytes) else s.encode()).decode()


class Refused(Exception):
    pass


def sasl2(host, port, jid, mechanism, initial, respond, inline, user_agent, device=None, bind_extra="",
          name_user=True):
    """One SASL2 authentication with Bind 2 inline (BIND_EXTRA inside its
    <bind/>, e.g. an XEP-0198 <enable/>); DEVICE names the user agent's
    device; NAME_USER false leaves the stream header's 'from' out.
    Returns (stream, <success/>), or raises Refused with the <failure/>'s
    condition."""
    domain = jid.split("@", 1)[1]
    # ejabberd before 26.12 offers SASL2 only to a stream that says whose it is
    s = stream(host, port, domain, jid if name_user else None)
    s.expect("{http://etherx.jabber.org/streams}features")
    s.write("<authenticate xmlns='%s' mechanism='%s'><initial-response>%s</initial-response>"
            "<user-agent id='%s'><software>xmpp-client.py</software>%s</user-agent>%s"
            "<bind xmlns='%s'><tag>test</tag>%s</bind></authenticate>"
            % (NS_SASL2, mechanism, b64(initial), user_agent,
               "<device>%s</device>" % escape(device) if device else "", inline, NS_BIND2, bind_extra))
    while True:
        el = s.read()
        if el is None:
            raise RuntimeError("SASL2: no answer")
        if el.tag == q(NS_SASL2, "challenge"):
            s.write("<response xmlns='%s'>%s</response>"
                    % (NS_SASL2, b64(respond(base64.b64decode(el.text or "").decode()))))
        elif el.tag == q(NS_SASL2, "success"):
            s.bound = el.findtext(q(NS_SASL2, "authorization-identifier"))
            return s, el
        elif el.tag == q(NS_CLIENT, "iq"):      # Openfire pings a WebSocket that waits for its answer
            continue
        else:
            s.close()
            raise Refused(" ".join(c.tag.split("}")[1] for c in el if not c.tag.endswith("}text")) or ET.tostring(el).decode())


def sasl2_password(host, port, jid, password, user_agent, want_token=False, device=None, inline="", bind_extra="",
                   name_user=True):
    """WANT_TOKEN: a token for HT-SHA-256-NONE, or for the mechanism it names."""
    scram = Scram(jid.split("@", 1)[0], password)
    inline += "<request-token xmlns='%s' mechanism='%s'/>" % (
        NS_FAST, "HT-SHA-256-NONE" if want_token is True else want_token) if want_token else ""
    return sasl2(host, port, jid, "SCRAM-SHA-256", scram.first, scram.final, inline, user_agent, device, bind_extra,
                 name_user)


def sasl2_token(host, port, jid, token, user_agent, device=None):
    """HT-SHA-256-NONE: the user, NUL, HMAC-SHA-256 of "Initiator" keyed with
    the token."""
    user = jid.split("@", 1)[0]
    initial = user.encode() + b"\0" + hmac.new(token.encode(), b"Initiator", hashlib.sha256).digest()
    return sasl2(host, port, jid, "HT-SHA-256-NONE", initial, None, "<fast xmlns='%s'/>" % NS_FAST, user_agent, device)


def ask(s, payload, id_, type_="get", to=""):
    """Sends an IQ and returns its answer."""
    s.write("<iq type='%s' id='%s'%s>%s</iq>" % (type_, id_, " to=%s" % quoteattr(to) if to else "", payload))
    while True:
        el = s.read()
        if el is None:
            raise RuntimeError("no answer to %s" % id_)
        if el.tag == q(NS_CLIENT, "iq") and el.get("id") == id_:
            return el


def outcome(iq):
    """`result`, or `error <condition>`."""
    if iq.get("type") == "result":
        return "result"
    stanzas = "{urn:ietf:params:xml:ns:xmpp-stanzas}"
    err = next(c for c in iq if c.tag.endswith("}error"))
    return "error " + " ".join(c.tag[len(stanzas):] for c in err
                               if c.tag.startswith(stanzas) and c.tag != stanzas + "text")


def login_steps(host, port, jid, password, new_password):
    user, domain = jid.split("@", 1)
    agent = str(uuid.uuid4())
    change = lambda s, pw, id_: outcome(ask(s, "<query xmlns='jabber:iq:register'><username>%s</username>"
                                           "<password>%s</password></query>" % (escape(user), escape(pw)),
                                           id_, "set", domain))

    def attempt(what, f):
        try:
            s, _ = f()
            s.close()
            print("%s: accepted" % what, flush=True)
        except Refused as e:
            print("%s: refused %s" % (what, e), flush=True)

    s, ok = sasl2_password(host, port, jid, password, agent, want_token=True)
    token = ok.find(q(NS_FAST, "token"))
    print("token: %s" % ("given" if token is not None and token.get("token") else "none"), flush=True)
    s.close()
    token = token.get("token")
    s, ok = sasl2_token(host, port, jid, token, agent)
    print("token login: %s" % ("bound" if ok.find(q(NS_BIND2, "bound")) is not None else "not bound"), flush=True)
    # a password changed in the second its token was made in would leave it
    # valid (mod_sasl2_fast compares whole seconds)
    time.sleep(1.1)
    by_token = change(s, new_password, "pw1")   # Prosody allows it, our ejabberd does not
    print("password change from the token's session: %s" % by_token, flush=True)
    s.close()
    s, _ = sasl2_password(host, port, jid, new_password if by_token == "result" else password, str(uuid.uuid4()))
    print("password change from a password session: %s" % change(s, new_password, "pw2"), flush=True)
    s.close()
    attempt("the old password", lambda: sasl2_password(host, port, jid, password, str(uuid.uuid4())))
    attempt("the new password", lambda: sasl2_password(host, port, jid, new_password, str(uuid.uuid4())))
    attempt("the token after the change", lambda: sasl2_token(host, port, jid, token, agent))


def services(host, port, jid, password):
    domain = jid.split("@", 1)[1]
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    items = ask(s, "<query xmlns='http://jabber.org/protocol/disco#items'/>", "d1", to=domain)
    print("items: %s" % " ".join(sorted(i.get("jid") for i in items.iter("{http://jabber.org/protocol/disco#items}item"))))
    ext = ask(s, "<services xmlns='urn:xmpp:extdisco:2'/>", "d2", to=domain)
    hosts = [x.get("host") for x in ext.iter("{urn:xmpp:extdisco:2}service")]
    print("stun/turn hosts: %s" % " ".join(sorted(set(hosts)) if len(hosts) == 4 else hosts))
    cmds = ask(s, "<query xmlns='http://jabber.org/protocol/disco#items' node='http://jabber.org/protocol/commands'/>",
               "d3", to=domain)
    print("commands: %d" % len(list(cmds.iter("{http://jabber.org/protocol/disco#items}item"))), flush=True)
    t = ask(s, "<time xmlns='urn:xmpp:time'/>", "d4", to=domain)
    utc = t.find("{urn:xmpp:time}time/{urn:xmpp:time}utc")
    print("time: %s" % ("utc " + utc.text if utc is not None and utc.text else outcome(t)), flush=True)
    info = ask(s, "<query xmlns='http://jabber.org/protocol/disco#info'/>", "d5", to=domain)
    features = [f.get("var") for f in info.iter("{http://jabber.org/protocol/disco#info}feature")]
    print("sealed-signals: %s" % ("yes" if NS_HINTS + "#sealed-signals" in features else "no"), flush=True)
    s.close()


def send(host, port, jid, password, to, *bodies, extra=""):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    s.write("<presence/>")
    print("at %.2f" % time.time(), flush=True)
    for body in bodies:
        s.write("<message to=%s type='chat' id=%s><body>%s</body>%s</message>"
                % (quoteattr(to), quoteattr("t%d" % time.time_ns()), escape(body), extra))
    time.sleep(1)
    s.close()
    print("sent", flush=True)


def raw(host, port, jid, password, *stanzas):
    """Sends each stanza as written (a test's forgery), after presence."""
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    s.write("<presence/>")
    for stanza in stanzas:
        s.write(stanza)
    time.sleep(1)
    s.close()
    print("sent", flush=True)


def kinds(host, port, jid, password, to):
    """An album in the desktop's XEP-0447 form (the body-less announcement,
    two source attachments, a caption), a poll's vote and results
    correction, a live location's move, an OMEMO vote with the no-push
    hint beside its envelope, and a correction, a retraction and a reaction
    with bodies: what mod_apush pushes once, as the announcement. Prints
    `sent`."""
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    s.write("<presence/>")
    url = "https://upload.example/%s.jpg"
    share = ("<file-sharing xmlns='urn:xmpp:sfs:0' id='%s'><file xmlns='urn:xmpp:file:metadata:0'>"
             "<media-type>image/jpeg</media-type><name>%s.jpg</name><size>1</size>"
             "<hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=</hash>"
             "</file></file-sharing>")
    stanzas = [
        "<store xmlns='urn:xmpp:hints'/>" + share % ("f1", "a") + share % ("f2", "b"),
    ] + [
        "<body>%s</body><x xmlns='jabber:x:oob'><url>%s</url></x>"
        "<attach-to xmlns='urn:xmpp:message-attaching:1' id='album-1'/>"
        "<sources xmlns='urn:xmpp:sfs:0' id='%s'><url-data xmlns='http://jabber.org/protocol/url-data' target='%s'/></sources>"
        "<store xmlns='urn:xmpp:hints'/>" % (url % f, url % f, f, url % f) for f in ("f1", "f2")
    ] + [
        "<body>holidays</body><attach-to xmlns='urn:xmpp:message-attaching:1' id='album-1'/>"
        "<fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:sfs:0'><body/></fallback>",
        "<vote xmlns='https://ns.another.im/poll/0' poll='poll-1'><choice>1</choice></vote><store xmlns='urn:xmpp:hints'/>",
        "<body>Lunch?\n1. Pizza: 0\n2. Ramen: 1</body><replace xmlns='urn:xmpp:message-correct:0' id='poll-1'/>"
        "<poll xmlns='https://ns.another.im/poll/0'><question>Lunch?</question><option id='0'>Pizza</option>"
        "<option id='1'>Ramen</option><results total='1'><option id='0' voters='0'/><option id='1' voters='1'/>"
        "</results></poll><fallback xmlns='urn:xmpp:fallback:0' for='https://ns.another.im/poll/0'/>",
        "<body>geo:52.5164,13.3777</body><replace xmlns='urn:xmpp:message-correct:0' id='geo-1'/>"
        "<geoloc xmlns='http://jabber.org/protocol/geoloc'><lat>52.5164</lat><lon>13.3777</lon></geoloc>"
        "<live xmlns='https://ns.another.im/live-location/0' until='2030-01-01T00:00:00Z'/>",
        # a vote under OMEMO: its elements are in the payload, the sender's
        # https://ns.another.im/hints/0 <no-push/> beside the envelope
        "<encrypted xmlns='eu.siacs.conversations.axolotl'><header sid='1'><key rid='2'>a2V5</key>"
        "<iv>aXZpdml2aXZpdml2</iv></header><payload>cGF5bG9hZA==</payload></encrypted>"
        "<no-push xmlns='%s' kind='vote'/><store xmlns='urn:xmpp:hints'/>" % NS_HINTS,
        # what changes a message already there: a correction, a retraction
        # with its fallback body, a reaction
        "<body>holidays!</body><replace xmlns='urn:xmpp:message-correct:0' id='album-1'/>",
        "<retract xmlns='urn:xmpp:message-retract:1' id='album-1'/><body>This message was retracted.</body>"
        "<fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:message-retract:1'/><store xmlns='urn:xmpp:hints'/>",
        "<reactions xmlns='urn:xmpp:reactions:0' id='album-1'><reaction>\U0001F44D</reaction></reactions>"
        "<body>\U0001F44D</body><store xmlns='urn:xmpp:hints'/>",
    ]
    for i, extra in enumerate(stanzas):
        s.write("<message to=%s type='chat' id=%s>%s</message>"
                % (quoteattr(to), quoteattr("album-1" if i == 0 else "k%d" % time.time_ns()), extra))
        time.sleep(0.3)
    time.sleep(1)
    s.close()
    print("sent", flush=True)


# The notification hints (libtacky's docs/protocol/hints-0.md).
NS_HINTS = "https://ns.another.im/hints/0"


def quiet(host, port, jid, password, to, body):
    """A message sent quietly (<silent/>)."""
    send(host, port, jid, password, to, body, extra="<silent xmlns='%s'/>" % NS_HINTS)


NS_MUC = "http://jabber.org/protocol/muc"


def join(s, room, nick):
    """Joins ROOM as NICK; returns the self-presence, which may have another nick (status 210: MUX gives a member its own)."""
    s.write("<presence to=%s><x xmlns='%s'/></presence>" % (quoteattr(room + "/" + nick), NS_MUC))
    while True:
        el = s.read()
        if el is None:
            raise RuntimeError("no self-presence from %s" % room)
        if el.tag == q(NS_CLIENT, "presence") and el.get("from", "").partition("/")[0] == room:
            if el.get("type") == "error":
                raise RuntimeError("join: %s" % ET.tostring(el).decode())
            if any(st.get("code") == "110" for st in el.iter("{%s#user}status" % NS_MUC)):
                return el


def room(host, port, jid, password, room_jid, nick):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    self_presence = join(s, room_jid, nick)
    if any(st.get("code") == "201" for st in self_presence.iter("{%s#user}status" % NS_MUC)):
        made = ask(s, "<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'/></query>" % NS_MUC,
                   "instant", "set", room_jid)
        if outcome(made) != "result":
            raise RuntimeError("instant room: %s" % outcome(made))
    ids = [o.get("id") for o in self_presence.iter("{urn:xmpp:occupant-id:0}occupant-id")]
    print("occupant id: %s" % (ids[0] if ids else "none"), flush=True)
    sub = ask(s, "<subscribe xmlns='urn:xmpp:mucsub:0' nick=%s><event node='urn:xmpp:mucsub:nodes:messages'/>"
              "</subscribe>" % quoteattr(nick), "sub", "set", room_jid)
    if outcome(sub) != "result":
        raise RuntimeError("subscribe: %s" % outcome(sub))
    print("subscribed", flush=True)
    s.close()


def pow_answer(s, form, room_jid, prefix_line):
    """Solves the XEP-0158 proof of work in the challenge FORM and answers it to the room."""
    xd = "{jabber:x:data}"
    fields = {f.get("var"): f for f in form.iter(xd + "field")}
    print("%schallenge: %s" % (prefix_line, ",".join(v for v in fields if v)), flush=True)
    value = lambda v: fields[v].findtext(xd + "value") or ""
    label = fields["SHA-256"].get("label")
    prefix = value("from")
    n = 0
    while not hashlib.sha256(("%s%d" % (prefix, n)).encode()).hexdigest().endswith(label):
        n += 1
    answer = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(v), escape(x)) for v, x in
                     [("FORM_TYPE", "urn:xmpp:captcha"), ("from", prefix), ("challenge", value("challenge")),
                      ("sid", value("sid")), ("SHA-256", "%s%d" % (prefix, n))])
    r = ask(s, "<captcha xmlns='urn:xmpp:captcha'><x xmlns='jabber:x:data' type='submit'>%s</x></captcha>" % answer,
            "pow", "set", room_jid)
    print("%sanswer: %s" % (prefix_line, outcome(r)), flush=True)


URL_RE = re.compile(r"https?://\S+")


def web_challenge(el, prefix=""):
    """Prints what a challenge message carries for a client without the proof
    of work: the URL its body names, its OOB URL, its form's fields."""
    xd = "{jabber:x:data}"
    body = el.findtext(q(NS_CLIENT, "body")) or ""
    m = URL_RE.search(body)
    oob = el.findtext("{jabber:x:oob}x/{jabber:x:oob}url")
    form = next(el.iter(xd + "x"), None)
    fields = [f.get("var") for f in form.iter(xd + "field")] if form is not None else []
    print("%sbody url: %s" % (prefix, m.group(0) if m else "none"), flush=True)
    print("%soob: %s" % (prefix, oob or "none"), flush=True)
    print("%sfields: %s" % (prefix, ",".join(v for v in fields if v)), flush=True)
    for i in (form.findall(xd + "instructions") if form is not None else []):
        print("%sinstructions: %s" % (prefix, i.text or ""), flush=True)
    return form


def captcha_room(host, port, owner, owner_password, room_jid):
    """OWNER's stream, in ROOM_JID made captcha_protected."""
    o, _ = sasl2_password(host, port, owner, owner_password, str(uuid.uuid4()))
    join(o, room_jid, "owner")
    ask(o, "<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'/></query>" % NS_MUC,
        "instant", "set", room_jid)
    got = ask(o, "<query xmlns='%s#owner'/>" % NS_MUC, "cfg", "get", room_jid)
    names = [f.get("var") for f in got.iter("{jabber:x:data}field")]
    var = next((v for v in names if v and v.endswith("captcha_protected")), None)
    if not var:
        raise RuntimeError("no captcha_protected option")
    fs = "<field var='FORM_TYPE'><value>%s#roomconfig</value></field>" % NS_MUC
    fs += "<field var=%s><value>1</value></field>" % quoteattr(var)
    ask(o, "<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'>%s</x></query>" % (NS_MUC, fs),
        "set", "set", room_jid)
    return o


def webroom(host, port, owner, owner_password, joiner, joiner_password, room_jid, mode=""):
    o = captcha_room(host, port, owner, owner_password, room_jid)
    s, _ = sasl2_password(host, port, joiner, joiner_password, str(uuid.uuid4()))
    s.write("<presence to=%s><x xmlns='%s'/></presence>" % (quoteattr(room_jid + "/joiner"), NS_MUC))
    deadline = time.time() + 100
    result = "join error: none within 100 s"
    while time.time() < deadline:
        el = s.read(max(1, deadline - time.time()))
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "message") and next(el.iter("{jabber:x:data}x"), None) is not None:
            form = web_challenge(el)
            if mode == "paste":
                xd = "{jabber:x:data}"
                fields = {f.get("var"): f for f in form.iter(xd + "field")}
                value = lambda v: fields[v].findtext(xd + "value") or ""
                pasted = sys.stdin.readline().strip()
                answer = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(v), escape(x))
                                 for v, x in [("FORM_TYPE", "urn:xmpp:captcha"), ("from", value("from")),
                                              ("challenge", value("challenge")), ("sid", value("sid")),
                                              ("SHA-256", pasted)])
                r = ask(s, "<captcha xmlns='urn:xmpp:captcha'><x xmlns='jabber:x:data' type='submit'>%s</x>"
                        "</captcha>" % answer, "pow", "set", room_jid)
                print("answer: %s" % outcome(r), flush=True)
        elif el.tag == q(NS_CLIENT, "presence") and el.get("from") == room_jid + "/joiner":
            if el.get("type") == "error":
                err = el.find(q(NS_CLIENT, "error"))
                cond = next((c.tag.split("}")[1] for c in err if c.tag.startswith("{urn:ietf:params:xml:ns:xmpp-stanzas}") and not c.tag.endswith("}text")), "?") \
                    if err is not None else "?"
                result = "join error: %s" % cond
                break
            if any(st.get("code") == "110" for st in el.iter("{%s#user}status" % NS_MUC)):
                result = "joined: yes"
                break
    print(result, flush=True)
    s.close()
    o.close()


def webregister(host, port, domain, user, password):
    s = Stream(host, port, domain)
    s.expect("{http://etherx.jabber.org/streams}features")
    form = ask(s, "<query xmlns='jabber:iq:register'/>", "g1")
    xd = "{jabber:x:data}"
    x = form.find("{jabber:iq:register}query/" + xd + "x")
    if form.get("type") != "result" or x is None:
        print("register %s: no form (%s)" % (user, outcome(form)), flush=True)
        return
    fields = {f.get("var"): f for f in x.iter(xd + "field") if f.get("var")}
    print("fields: %s" % ",".join(fields), flush=True)
    for i in x.findall(xd + "instructions"):
        print("form instructions: %s" % (i.text or ""), flush=True)
    answer = {v: fields[v].findtext(xd + "value") or "" for v in fields}
    answer.update(username=user, password=password)
    # as Gajim does while its user is on the page
    print("ping: %s" % outcome(ask(s, "<ping xmlns='urn:xmpp:ping'/>", "p1", to=domain)), flush=True)
    answer["SHA-256"] = sys.stdin.readline().strip()
    sub = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(k), escape(v)) for k, v in answer.items())
    r = ask(s, "<query xmlns='jabber:iq:register'><x xmlns='jabber:x:data' type='submit'>%s</x></query>" % sub,
            "r1", "set")
    print("register %s: %s" % (user, outcome(r)), flush=True)
    s.close()


def websub(host, port, user, user_password, stranger, stranger_password):
    u, _ = sasl2_password(host, port, user, user_password, str(uuid.uuid4()))
    u.write("<presence/>")
    st, _ = sasl2_password(host, port, stranger, stranger_password, str(uuid.uuid4()))
    # available: the challenge goes to the stranger's bare JID (a
    # subscription request carries it), offline storage otherwise
    st.write("<presence/>")
    st.write("<presence to=%s type='subscribe'/>" % quoteattr(user))
    while True:
        el = st.read(20)
        if el is None:
            raise RuntimeError("no challenge")
        if el.tag == q(NS_CLIENT, "message") and next(el.iter("{jabber:x:data}x"), None) is not None:
            print("from: %s" % el.get("from"), flush=True)
            web_challenge(el)
            break
    deadline = time.time() + 100
    delivered = "no"
    while time.time() < deadline:
        el = u.read(max(1, deadline - time.time()))
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "presence") and el.get("type") == "subscribe" \
                and el.get("from", "").split("/")[0] == stranger:
            delivered = "yes"
            break
    print("subscribe delivered: %s" % delivered, flush=True)
    st.close()
    u.close()


def powroom(host, port, owner, owner_password, joiner, joiner_password, room_jid,
            subscriber=None, subscriber_password=None):
    o, _ = sasl2_password(host, port, owner, owner_password, str(uuid.uuid4()))
    join(o, room_jid, "owner")
    ask(o, "<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'/></query>" % NS_MUC,
        "instant", "set", room_jid)
    got = ask(o, "<query xmlns='%s#owner'/>" % NS_MUC, "cfg", "get", room_jid)
    xd = "{jabber:x:data}"
    names = [f.get("var") for f in got.iter(xd + "field")]
    var = next((v for v in names if v and v.endswith("captcha_protected")), None)
    print("option: %s" % ("yes" if var else "no"), flush=True)
    if not var:
        return
    fs = "<field var='FORM_TYPE'><value>%s#roomconfig</value></field>" % NS_MUC
    fs += "<field var=%s><value>1</value></field>" % quoteattr(var)
    if subscriber:
        fs += "<field var='muc#roomconfig_allow_subscription'><value>1</value></field>"
    ask(o, "<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'>%s</x></query>" % (NS_MUC, fs),
        "set", "set", room_jid)
    s, _ = sasl2_password(host, port, joiner, joiner_password, str(uuid.uuid4()))
    s.write("<presence to=%s><x xmlns='%s'/></presence>" % (quoteattr(room_jid + "/joiner"), NS_MUC))
    form = None
    while form is None:
        el = s.read()
        if el is None:
            raise RuntimeError("no challenge")
        if el.tag == q(NS_CLIENT, "presence") and el.get("from") == room_jid + "/joiner":
            print("challenge: none (%s)" % (el.get("type") or "joined"), flush=True)
            return
        if el.tag == q(NS_CLIENT, "message"):
            form = next(el.iter(xd + "x"), None)
    pow_answer(s, form, room_jid, "")
    joined = "no"
    while True:
        el = s.read(10)
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "presence") and el.get("from") == room_jid + "/joiner":
            if any(st.get("code") == "110" for st in el.iter("{%s#user}status" % NS_MUC)):
                joined = "yes"
            break
    print("joined: %s" % joined, flush=True)
    if not subscriber:
        return
    # A MUC/Sub subscribe is held for the CAPTCHA as a join is; ejabberd
    # 26.09's mod_muc_room took its answer for the room's state and died.
    c, _ = sasl2_password(host, port, subscriber, subscriber_password, str(uuid.uuid4()))
    c.write("<iq type='set' id='sub' to=%s><subscribe xmlns='urn:xmpp:mucsub:0' nick='subscriber'>"
            "<event node='urn:xmpp:mucsub:nodes:messages'/></subscribe></iq>" % quoteattr(room_jid))
    form = None
    subscribed = None
    while form is None and subscribed is None:
        el = c.read(10)
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "iq") and el.get("id") == "sub":
            subscribed = outcome(el)
        elif el.tag == q(NS_CLIENT, "message"):
            form = next(el.iter(xd + "x"), None)
    if form is None:
        print("subscribe challenge: none (%s)" % (subscribed or "no answer"), flush=True)
    else:
        pow_answer(c, form, room_jid, "subscribe ")
    while subscribed is None:
        el = c.read(10)
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "iq") and el.get("id") == "sub":
            subscribed = outcome(el)
    print("subscribed: %s" % (subscribed or "none"), flush=True)
    body = "after the subscribe"
    o.write("<message to=%s type='groupchat' id='alive'><body>%s</body></message>" % (quoteattr(room_jid), body))
    alive = "no"
    while True:
        el = o.read(10)
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "message") and el.findtext(q(NS_CLIENT, "body")) == body:
            alive = "yes" if el.get("type") == "groupchat" else "no (%s)" % el.get("type")
            break
    print("room alive: %s" % alive, flush=True)
    # The grace period (processone/ejabberd#4659): JOINER, who solved the
    # join's CAPTCHA, leaves (its stream ends), comes back on a new resource
    # and joins again without a new challenge; that occupant subscribes,
    # unchallenged, and the room lives on; SUBSCRIBER, who solved it to
    # subscribe, joins from a new resource unchallenged too.
    first = jid_of(s)
    s.close()
    time.sleep(1)
    s2, _ = sasl2_password(host, port, joiner, joiner_password, str(uuid.uuid4()))
    print("rejoin resource: %s" % ("new" if jid_of(s2) != first else "same"), flush=True)
    print("rejoin challenge: %s" % join_unchallenged(s2, room_jid, "joiner"), flush=True)
    s2.write("<iq type='set' id='sub2' to=%s><subscribe xmlns='urn:xmpp:mucsub:0' nick='joiner'>"
             "<event node='urn:xmpp:mucsub:nodes:messages'/></subscribe></iq>" % quoteattr(room_jid))
    occupant_sub = None
    challenged = "none"
    while occupant_sub is None:
        el = s2.read(10)
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "iq") and el.get("id") == "sub2":
            occupant_sub = outcome(el)
        elif el.tag == q(NS_CLIENT, "message") and next(el.iter(xd + "x"), None) is not None:
            challenged = "yes"
    print("occupant subscribe challenge: %s" % challenged, flush=True)
    print("occupant subscribed: %s" % (occupant_sub or "none"), flush=True)
    c.close()
    c2, _ = sasl2_password(host, port, subscriber, subscriber_password, str(uuid.uuid4()))
    print("subscriber join challenge: %s" % join_unchallenged(c2, room_jid, "subscriber"), flush=True)
    body = "after the rejoins"
    o.write("<message to=%s type='groupchat' id='alive2'><body>%s</body></message>" % (quoteattr(room_jid), body))
    alive = "no"
    while True:
        el = o.read(10)
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "message") and el.findtext(q(NS_CLIENT, "body")) == body:
            alive = "yes" if el.get("type") == "groupchat" else "no (%s)" % el.get("type")
            break
    print("room alive after: %s" % alive, flush=True)


NS_SASL1 = "urn:ietf:params:xml:ns:xmpp-sasl"
NS_COMMANDS = "http://jabber.org/protocol/commands"


NS_POW = "https://ns.another.im/pow/0"


def pow_solve(prefix, label):
    """The registration's hashcash (mod_registration, captcha_pow): the
    first counter whose SHA-256(prefix counter), in lowercase hex, ends
    with label."""
    n = 0
    while not hashlib.sha256(("%s%d" % (prefix, n)).encode()).hexdigest().endswith(label):
        n += 1
    return str(n)


def pow_wrong(prefix, label):
    """A counter that does not solve it ("x" alone does once in 16 at a
    one-digit label)."""
    n = 0
    while hashlib.sha256(("%sx%d" % (prefix, n)).encode()).hexdigest().endswith(label):
        n += 1
    return "x%d" % n


def anonymous_login(host, port, domain, mode="pow"):
    """SASL ANONYMOUS the RFC 6120 way and a resource bind (ejabberd
    26.09 offered SASL2 only to a stream whose `from` names a user and then
    refused any identity but that user's; anonymous_login2 is the SASL2
    way). When the features
    carry the proof of work (https://ns.another.im/pow/0: the stream's
    prefix, the suffix), the trace is pow:PREFIX:SUFFIX:COUNTER (MODE pow), or no
    trace (nopow), or a wrong counter (wrong). Returns (stream, the SASL1
    mechanisms, the pow element or None); raises Refused with the failure's
    condition and text."""
    s = Stream(host, port, domain)
    feats = s.expect("{http://etherx.jabber.org/streams}features")
    m1 = sorted(m.text for m in feats.iter(q(NS_SASL1, "mechanism")))
    pw = feats.find(q(NS_POW, "pow"))
    if "ANONYMOUS" not in m1:
        s.close()
        raise Refused("no ANONYMOUS (SASL1 %s)" % " ".join(m1))
    trace = "guest"
    if pw is not None and mode != "nopow":
        label = pw.text or ""
        counter = pow_solve(pw.get("prefix"), label) if mode == "pow" else pow_wrong(pw.get("prefix"), label)
        trace = "pow:%s:%s:%s" % (pw.get("prefix"), label, counter)
    s.write("<auth xmlns='%s' mechanism='ANONYMOUS'>%s</auth>" % (NS_SASL1, b64(trace)))
    el = s.read()
    if el is None or el.tag != q(NS_SASL1, "success"):
        s.close()
        if el is not None and el.tag == q(NS_SASL1, "failure"):
            cond = " ".join(c.tag.split("}")[1] for c in el if not c.tag.endswith("}text"))
            raise Refused("%s (%s)" % (cond, el.findtext(q(NS_SASL1, "text")) or ""))
        raise Refused("ANONYMOUS: %s" % (None if el is None else ET.tostring(el).decode()))
    s.open()
    s.expect("{http://etherx.jabber.org/streams}features")
    r = ask(s, "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><resource>guest</resource></bind>", "b1", "set")
    s.bound = r.findtext("{urn:ietf:params:xml:ns:xmpp-bind}bind/{urn:ietf:params:xml:ns:xmpp-bind}jid")
    return s, m1, pw


def anon(host, port, domain, mode):
    """One anonymous login: `pow offered: yes|no`, then `anonymous:
    accepted` or `anonymous: refused <condition> (<text>)`."""
    try:
        s, m1, pw = anonymous_login(host, port, domain, mode)
    except Refused as e:
        print("anonymous: refused %s" % e, flush=True)
        return
    print("pow offered: %s" % ("yes" if pw is not None else "no"), flush=True)
    print("anonymous: accepted", flush=True)
    s.close()


NS_UPGRADE = "urn:xmpp:sasl:upgrade:0"


def anonymous_login2(host, port, domain, mode="pow", bind=True):
    """SASL ANONYMOUS over SASL2 (XEP-0388) with Bind 2 inline, on a stream
    whose header names no user, which ejabberd offers SASL2 with the
    mechanisms of SASL. The proof of work as in
    anonymous_login, the trace the <initial-response/>. The <authenticate/>
    also asks, inline, for a FAST token and a SCRAM upgrade, which an
    anonymous session must not get.
    Returns (stream, what the features and the <success/> held); raises
    Refused with the failure's condition and text."""
    s = stream(host, port, domain)
    feats = s.expect("{http://etherx.jabber.org/streams}features")
    pw = feats.find(q(NS_POW, "pow"))
    auth = feats.find(q(NS_SASL2, "authentication"))
    if auth is None:
        m1 = sorted(m.text for m in feats.iter(q(NS_SASL1, "mechanism")))
        s.close()
        raise Refused("no SASL2 (SASL1 %s)" % " ".join(m1))
    info = {"mechs": sorted(m.text for m in auth.findall(q(NS_SASL2, "mechanism"))),
            "sasl1": sorted(m.text for m in feats.iter(q(NS_SASL1, "mechanism"))),
            "pow": pw,
            "fast": any(True for _ in auth.iter(q(NS_FAST, "fast"))),
            "bind2": any(True for _ in auth.iter(q(NS_BIND2, "bind"))),
            "upgrades": sorted(u.text for u in auth.iter(q(NS_UPGRADE, "upgrade")))}
    if "ANONYMOUS" not in info["mechs"]:
        s.close()
        raise Refused("no ANONYMOUS (SASL2 %s)" % " ".join(info["mechs"]))
    trace = "guest"
    if pw is not None and mode != "nopow":
        label = pw.text or ""
        counter = pow_solve(pw.get("prefix"), label) if mode == "pow" else pow_wrong(pw.get("prefix"), label)
        trace = "pow:%s:%s:%s" % (pw.get("prefix"), label, counter)
    s.write("<authenticate xmlns='%s' mechanism='ANONYMOUS'><initial-response>%s</initial-response>"
            "<user-agent id='%s'><software>xmpp-client.py</software></user-agent>"
            "<request-token xmlns='%s' mechanism='HT-SHA-256-NONE'/>"
            "<upgrade xmlns='%s'>UPGR-SCRAM-SHA-256</upgrade>"
            "%s</authenticate>"
            % (NS_SASL2, b64(trace), uuid.uuid4(), NS_FAST, NS_UPGRADE,
               "<bind xmlns='%s'><tag>guest</tag></bind>" % NS_BIND2 if bind else ""))
    el = s.read()
    if el is None or el.tag != q(NS_SASL2, "success"):
        s.close()
        if el is not None and el.tag == q(NS_SASL2, "failure"):
            cond = " ".join(c.tag.split("}")[1] for c in el if not c.tag.endswith("}text"))
            raise Refused("%s (%s)" % (cond, el.findtext(q(NS_SASL2, "text")) or ""))
        raise Refused("SASL2 ANONYMOUS: %s" % (None if el is None else ET.tostring(el).decode()))
    s.bound = el.findtext(q(NS_SASL2, "authorization-identifier"))
    info["token"] = el.find(q(NS_FAST, "token")) is not None
    info["bound"] = el.find(q(NS_BIND2, "bound")) is not None
    return s, info


def anon2(host, port, domain, mode):
    """One anonymous login over SASL2 with Bind 2: `sasl2: MECHS`, `sasl1:
    MECHS` (the same stream's SASL mechanisms), `pow
    offered:`, `fast offered:`, `upgrades offered:`, then `anonymous2:
    accepted` with `guest: FULLJID`, `bind2: bound|not bound`, `token:
    given|none`, `roster: <outcome>` (the session works), or `anonymous2:
    refused <condition> (<text>)`."""
    try:
        s, info = anonymous_login2(host, port, domain, mode)
    except Refused as e:
        print("anonymous2: refused %s" % e, flush=True)
        return
    print("sasl2: %s" % " ".join(info["mechs"]), flush=True)
    print("sasl1: %s" % " ".join(info["sasl1"]), flush=True)
    print("pow offered: %s" % ("yes" if info["pow"] is not None else "no"), flush=True)
    print("fast offered: %s" % ("yes" if info["fast"] else "no"), flush=True)
    print("upgrades offered: %s" % (" ".join(info["upgrades"]) or "none"), flush=True)
    print("anonymous2: accepted", flush=True)
    print("guest: %s" % s.bound, flush=True)
    print("bind2: %s" % ("bound" if info["bound"] and "/" in (s.bound or "") else "not bound"), flush=True)
    print("token: %s" % ("given" if info["token"] else "none"), flush=True)
    print("roster: %s" % outcome(ask(s, "<query xmlns='jabber:iq:roster'/>", "r0")), flush=True)
    s.close()


def anonidle(host, port, domain, seconds):
    """An anonymous login over SASL2, the client's id and name with it, that
    binds no resource: `idle JID`, then `closed <condition> after N s` when
    the server ends it within SECONDS, else `still open`."""
    s, _ = anonymous_login2(host, port, domain, bind=False)
    print("idle %s" % s.bound, flush=True)
    t0, seconds = time.time(), float(seconds)
    while time.time() - t0 < seconds:
        el = s.read(seconds - (time.time() - t0))
        if el is None:
            break
        if el.tag == "{http://etherx.jabber.org/streams}error":
            print("closed %s after %d s" % (el[0].tag.split("}")[1], time.time() - t0), flush=True)
            return
    print("still open", flush=True)
    s.close()


def sasl2offer(host, port, jid):
    """The features of a stream whose header names JID (whose account need
    not exist): `sasl2: MECHS` or `sasl2: none`."""
    s = Stream(host, port, jid.split("@", 1)[1], jid)
    feats = s.expect("{http://etherx.jabber.org/streams}features")
    auth = feats.find(q(NS_SASL2, "authentication"))
    print("sasl2: %s" % (" ".join(sorted(m.text for m in auth.findall(q(NS_SASL2, "mechanism"))))
                         if auth is not None else "none"), flush=True)
    s.close()


def nouser2(host, port, jid, password):
    """An account's SCRAM-SHA-256 login over SASL2 with Bind 2 on a stream
    whose header names no user, as Gajim's: `nouser2: accepted FULLJID`,
    `bind2: bound|not bound`, `roster: <outcome>`, or `nouser2: refused
    <condition>`."""
    try:
        s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()), name_user=False)
    except Refused as e:
        print("nouser2: refused %s" % e, flush=True)
        return
    print("nouser2: accepted %s" % s.bound, flush=True)
    print("bind2: %s" % ("bound" if (s.bound or "").startswith(jid + "/") else "not bound"), flush=True)
    print("roster: %s" % outcome(ask(s, "<query xmlns='jabber:iq:roster'/>", "r0")), flush=True)
    s.close()


def anonflood(host, port, domain, count):
    """COUNT anonymous logins one after another, each solving the proof:
    `accepted A refused R`, then the first refusal."""
    acc, refused, first = 0, 0, ""
    for _ in range(int(count)):
        try:
            s, _, _ = anonymous_login(host, port, domain)
            s.close()
            acc += 1
        except Refused as e:
            refused += 1
            first = first or str(e)
    print("accepted %d refused %d" % (acc, refused), flush=True)
    print("first refusal: %s" % (first or "none"), flush=True)


def muc_echo(s, room_jid, nick, body):
    """Joins ROOM_JID as NICK, says BODY, and waits for the room to send it
    back: `echoed`, or what came instead."""
    try:
        join(s, room_jid, nick)
    except RuntimeError as e:
        return "join refused (%s)" % e
    s.write("<message to=%s type='groupchat' id='echo'><body>%s</body></message>"
            % (quoteattr(room_jid), escape(body)))
    deadline = time.time() + 15
    while time.time() < deadline:
        el = s.read(deadline - time.time())
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "message") and el.get("from", "").startswith(room_jid + "/"):
            if el.get("type") == "error":
                return "error " + outcome(el)
            if el.findtext(q(NS_CLIENT, "body")) == body:
                return "echoed"
    return "no echo"


def adhoc(s, to, node, fields, id_):
    """Executes the ad-hoc command NODE at TO and, when it answers with a
    form, submits FIELDS: `completed`, or the error."""
    r = ask(s, "<command xmlns='%s' node=%s action='execute'/>" % (NS_COMMANDS, quoteattr(node)), id_ + "a", "set", to)
    if r.get("type") != "result":
        return outcome(r)
    cmd = r.find(q(NS_COMMANDS, "command"))
    if cmd.get("status") == "completed":
        return "completed"
    x = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(k), escape(v)) for k, v in fields)
    r = ask(s, "<command xmlns='%s' node=%s sessionid=%s action='complete'><x xmlns='jabber:x:data' type='submit'>%s</x></command>"
            % (NS_COMMANDS, quoteattr(node), quoteattr(cmd.get("sessionid") or ""), x), id_ + "b", "set", to)
    if r.get("type") != "result":
        return outcome(r)
    return r.find(q(NS_COMMANDS, "command")).get("status")


def guest(host, port, domain, contact, room_jid, mux_room, hold, probe="probe"):
    if probe == "sasl2":
        s, info = anonymous_login2(host, port, domain)
        pw = info["pow"]
        print("sasl2: %s" % " ".join(info["mechs"]), flush=True)
        print("token: %s" % ("given" if info["token"] else "none"), flush=True)
        probe = "probe"
    else:
        s, m1, pw = anonymous_login(host, port, domain)
        print("sasl1: %s" % " ".join(m1), flush=True)
    print("pow: %s" % ("%s digits" % len(pw.text or "") if pw is not None else "none"), flush=True)
    full = s.bound
    bare = full.split("/", 1)[0]
    user = bare.split("@", 1)[0]
    print("guest: %s" % bare, flush=True)
    s.write("<presence/>")
    say = lambda what, r: print("%s: %s" % (what, outcome(r)), flush=True)
    say("roster item", ask(s, "<query xmlns='jabber:iq:roster'><item jid=%s name='Ann'/></query>" % quoteattr(contact),
                           "r1", "set"))
    say("pep node", ask(s, "<pubsub xmlns='http://jabber.org/protocol/pubsub'><publish node='http://jabber.org/protocol/nick'>"
                           "<item><nick xmlns='http://jabber.org/protocol/nick'>guest-%s</nick></item></publish></pubsub>" % user,
                        "p1", "set"))
    say("private storage", ask(s, "<query xmlns='jabber:iq:private'><note xmlns='guest:note'>guest-%s</note></query>" % user,
                               "x1", "set"))
    say("vcard", ask(s, "<vCard xmlns='vcard-temp'><FN>guest-%s</FN></vCard>" % user, "v1", "set"))
    s.write("<message to=%s type='chat' id='c1'><body>a note to itself, guest-%s</body></message>" % (quoteattr(bare), user))
    print("chat message: sent", flush=True)
    nick = "guest-" + user[-6:]
    print("%s message: %s" % (room_jid, muc_echo(s, room_jid, nick, "guest in the room")), flush=True)
    if mux_room != "-":
        print("%s message: %s" % (mux_room, muc_echo(s, mux_room, nick, "guest in the channel")), flush=True)
    if probe == "probe":
        guest_fence(s, domain, contact)
        guest_probes(s, domain, user)
    print("ready %s" % bare, flush=True)
    time.sleep(float(hold))
    s.close()


def answer(s, id_, seconds=10):
    """The stanza whose id is ID_, or None."""
    deadline = time.time() + seconds
    while time.time() < deadline:
        el = s.read(deadline - time.time())
        if el is None:
            return None
        if el.get("id") == id_:
            return el
    return None


def fence(s, what, stanza, id_):
    """Sends STANZA and prints `fence WHAT: <outcome>`: the error that
    comes back for it, or `no answer`."""
    s.write(stanza)
    el = answer(s, id_)
    print("fence %s: %s" % (what, "no answer" if el is None else
                             outcome(el) if el.get("type") in ("error", "result") else el.get("type")), flush=True)


def guest_fence(s, domain, contact):
    """What a guest may not reach: another user, a subscription, another
    server, the Matrix gateway, the components, the domain's TURN."""
    fence(s, "message to %s" % contact,
          "<message to=%s type='chat' id='f1'><body>spam</body></message>" % quoteattr(contact), "f1")
    fence(s, "subscription to %s" % contact, "<presence to=%s type='subscribe' id='f2'/>" % quoteattr(contact), "f2")
    fence(s, "message to victim@example.org",
          "<message to='victim@example.org' type='chat' id='f3'><body>spam</body></message>", "f3")
    fence(s, "message to bob%%example.org@matrix.%s" % domain,
          "<message to=%s type='chat' id='f4'><body>spam</body></message>"
          % quoteattr("bob%%example.org@matrix.%s" % domain), "f4")
    for c, id_ in (("telegram", "f5"), ("delta", "f6")):
        fence(s, "iq to %s.%s" % (c, domain), "<iq type='get' id='%s' to='%s.%s'><query xmlns='%s'/></iq>"
              % (id_, c, domain, NS_DISCO_INFO), id_)
    fence(s, "push enable", "<iq type='set' id='f8'><enable xmlns='urn:xmpp:push:0' jid='push.example.org' node='n'/></iq>",
          "f8")
    fence(s, "external services", "<iq type='get' id='f9' to=%s><services xmlns='urn:xmpp:extdisco:2'/></iq>"
          % quoteattr(domain), "f9")


def guest_probes(s, domain, user):
    """What an account may do and a guest should not."""
    say = lambda what, r: print("%s: %s" % (what, outcome(r)), flush=True)
    print("invite create-account: %s" % adhoc(s, domain, "urn:xmpp:invite#create-account",
                                              [("username", ""), ("roster-subscription", "0")], "i1"), flush=True)
    print("invite roster: %s" % adhoc(s, domain, "urn:xmpp:invite#invite", [], "i2"), flush=True)
    say("password change", ask(s, "<query xmlns='jabber:iq:register'><username>%s</username><password>pw-%s</password></query>"
                                  % (user, user), "w1", "set", domain))
    items = ask(s, "<query xmlns='http://jabber.org/protocol/disco#items'/>", "i3", "get", domain)
    # the uploads' own address: httpfileupload.<domain> on Openfire
    upload = next((i.get("jid") for i in items.iter("{http://jabber.org/protocol/disco#items}item")
                   if "upload" in (i.get("jid") or "")), "upload." + domain) if items is not None else "upload." + domain
    print("upload service: %s" % upload, flush=True)
    say("upload slot", ask(s, "<request xmlns='urn:xmpp:http:upload:0' filename='a.txt' size='10' content-type='text/plain'/>",
                           "u1", "get", upload))
    say("pubsub node", ask(s, "<pubsub xmlns='http://jabber.org/protocol/pubsub'><create node='guest-%s'/></pubsub>" % user,
                           "n1", "set", "pubsub." + domain))
    print("room create: %s" % muc_echo(s, "guest-%s@conference.%s" % (user, domain), "guest", "mine"), flush=True)


def mucroom(host, port, jid, password, room_jid, nick):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    self_presence = join(s, room_jid, nick)
    if any(st.get("code") == "201" for st in self_presence.iter("{%s#user}status" % NS_MUC)):
        made = ask(s, "<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'/></query>" % NS_MUC,
                   "instant", "set", room_jid)
        if outcome(made) != "result":
            raise RuntimeError("instant room: %s" % outcome(made))
    print("room ready", flush=True)
    s.close()


def muxroom(host, port, jid, password, service, slug):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    fields = [("slug", slug), ("public", "1"), ("join-model", "open")]
    x = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(k), escape(v)) for k, v in fields)
    r = ask(s, "<create xmlns='https://ns.another.im/mux/0'><x xmlns='jabber:x:data' type='submit'>%s</x></create>" % x,
            "m1", "set", service)
    if r.get("type") == "result":
        made = next(r.iter("{https://ns.another.im/mux/0}created"), None)
        print("created %s" % (made.get("room") if made is not None else "?"), flush=True)
    else:
        print("create: %s" % outcome(r), flush=True)
    s.close()


def muxlevel(host, port, jid, password, room, nick, level):
    """Enters the MUX room and asks for its messages at LEVEL (all, mentions,
    none), then leaves: `level: <what the service says of the room>`."""
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    join(s, room, nick)
    r = ask(s, "<update-subscription xmlns='https://ns.another.im/mux/0'><subscribe channel=%s level=%s/></update-subscription>"
            % (quoteattr(room), quoteattr(level)), "lv", "set", room)
    got = [e.get("level") for e in r.iter() if e.tag.endswith("}subscription") and e.get("channel") == room]
    print("level: %s" % (got[0] if got else outcome(r)), flush=True)
    s.close()


def muxlink(host, port, jid, password, service, slug, other, other_password):
    """JID makes the room SLUG, by invitation only, guests welcome, with its
    invitation link. Three join it as an ordinary MUC client does: an account
    with the link, a guest with it, a guest without. Prints for each
    `WHO: affiliation A, role R`, or `WHO: refused CONDITION`."""
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    fields = [("slug", slug), ("template", "meeting"), ("public", "0"), ("join-model", "invite"), ("guests", "1")]
    x = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(k), escape(v)) for k, v in fields)
    r = ask(s, "<create xmlns='https://ns.another.im/mux/0'><x xmlns='jabber:x:data' type='submit'>%s</x></create>" % x,
            "m1", "set", service)
    if r.get("type") != "result":
        print("create: %s" % outcome(r), flush=True)
        return
    room = "%s@%s" % (slug, service)
    uri = next((el.get("uri") for el in r.iter("{https://ns.another.im/mux/0}invite") if el.get("uri")), "")
    token = uri.partition("password=")[2].partition(";")[0]
    print("link: %s" % ("given" if token else "none"), flush=True)

    def enter(who, c, word):
        c.write("<presence to=%s id='j1'><x xmlns='%s'>%s</x></presence>"
                % (quoteattr(room + "/" + who), NS_MUC, "<password>%s</password>" % escape(word) if word else ""))
        while True:
            el = c.read(20)
            if el is None:
                print("%s: no answer" % who, flush=True)
                return
            if el.tag != q(NS_CLIENT, "presence") or el.get("from", "").partition("/")[0] != room:
                continue
            if el.get("type") == "error":
                print("%s: refused %s" % (who, outcome(el)), flush=True)
                return
            if any(st.get("code") == "110" for st in el.iter("{%s#user}status" % NS_MUC)):
                item = next(el.iter("{%s#user}item" % NS_MUC))
                print("%s: affiliation %s, role %s" % (who, item.get("affiliation"), item.get("role")), flush=True)
                return
    a, _ = sasl2_password(host, port, other, other_password, str(uuid.uuid4()))
    g, _, _ = anonymous_login(host, port, jid.partition("@")[2])
    n, _, _ = anonymous_login(host, port, jid.partition("@")[2])
    enter("account", a, token)
    enter("guest", g, token)
    enter("nolink", n, "")
    for c in (a, g, n, s):
        c.close()


def jid_of(s):
    """The full JID the stream was bound to (Bind 2, from the SASL2 success)."""
    return getattr(s, "bound", None)


def join_unchallenged(s, room_jid, nick):
    """Joins ROOM_JID as NICK: `none (joined)` when the self-presence comes
    with no CAPTCHA challenge first, `yes` when a challenge comes,
    `none (error ...)` or `none (no answer)` otherwise."""
    s.write("<presence to=%s><x xmlns='%s'/></presence>" % (quoteattr(room_jid + "/" + nick), NS_MUC))
    while True:
        el = s.read(10)
        if el is None:
            return "none (no answer)"
        if el.tag == q(NS_CLIENT, "message") and next(el.iter("{jabber:x:data}x"), None) is not None:
            return "yes"
        if el.tag == q(NS_CLIENT, "presence") and el.get("from") == room_jid + "/" + nick:
            if el.get("type") == "error":
                return "none (error %s)" % outcome(el)
            if any(st.get("code") == "110" for st in el.iter("{%s#user}status" % NS_MUC)):
                return "none (joined)"


def roomraw(host, port, jid, password, room_jid, nick, *stanzas):
    """As `raw`, from an occupant of the room."""
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    join(s, room_jid, nick)
    for stanza in stanzas:
        s.write(stanza)
    time.sleep(1)
    s.close()
    print("sent", flush=True)


def groupchat(host, port, jid, password, room_jid, nick, body, occupant_id=None):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    join(s, room_jid, nick)
    mention = ("<mention xmlns='urn:xmpp:mentions:0' occupantid=%s/>" % quoteattr(occupant_id)
               if occupant_id else "")
    s.write("<message to=%s type='groupchat' id=%s><body>%s</body>%s</message>"
            % (quoteattr(room_jid), quoteattr("g%d" % time.time_ns()), escape(body), mention))
    time.sleep(1)
    s.close()
    print("sent", flush=True)


def call(host, port, jid, password, to):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    s.write("<presence/>")
    s.write("<message to=%s type='chat' id=%s><propose xmlns='urn:xmpp:jingle-message:0' id=%s>"
            "<description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/></propose>"
            "<store xmlns='urn:xmpp:hints'/></message>"
            % (quoteattr(to), quoteattr("c%d" % time.time_ns()), quoteattr(str(uuid.uuid4()))))
    time.sleep(1)
    s.close()
    print("called", flush=True)


def subscribe(host, port, jid, password, to, type_, nick, status):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    s.write("<presence to=%s type=%s>%s%s</presence>"
            % (quoteattr(to), quoteattr(type_),
               "" if status == "-" else "<status>%s</status>" % escape(status),
               "" if nick == "-" else "<nick xmlns='http://jabber.org/protocol/nick'>%s</nick>" % escape(nick)))
    time.sleep(1)
    s.close()
    print("sent", flush=True)


def block(host, port, jid, password, who):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    print(outcome(ask(s, "<block xmlns='urn:xmpp:blocking'><item jid=%s/></block>" % quoteattr(who), "block", "set")),
          flush=True)
    s.close()


def push(host, port, jid, password, contact, name, push_jid, node, *fields):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    roster = ask(s, "<query xmlns='jabber:iq:roster'><item jid=%s name=%s/></query>"
                 % (quoteattr(contact), quoteattr(name)), "roster", "set")
    if outcome(roster) != "result":
        raise RuntimeError("roster: %s" % outcome(roster))
    form = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(k), escape(v))
                   for k, v in (f.split("=", 1) for f in fields if f != "-"))
    x = ("" if list(fields) == ["-"] else
         "<x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'>"
         "<value>http://jabber.org/protocol/pubsub#publish-options</value></field>%s</x>" % form)
    enable = ask(s, "<enable xmlns='urn:xmpp:push:0' jid=%s node=%s>%s</enable>"
                 % (quoteattr(push_jid), quoteattr(node), x), "push", "set")
    if outcome(enable) != "result":
        raise RuntimeError("enable: %s" % outcome(enable))
    print("enabled", flush=True)
    info = ask(s, "<query xmlns='http://jabber.org/protocol/disco#info'/>", "info", to=push_jid)
    features = [f.get("var") for f in info.iter("{http://jabber.org/protocol/disco#info}feature")]

    def form(form_type, var):   # the values of VAR in the XEP-0128 form FORM_TYPE, if the feature is there
        return [v.text for x in info.iter("{jabber:x:data}x")
                if form_type in [v.text for f in x.iter("{jabber:x:data}field") if f.get("var") == "FORM_TYPE"
                                 for v in f.iter("{jabber:x:data}value")]
                for f in x.iter("{jabber:x:data}field") if f.get("var") == var
                for v in f.iter("{jabber:x:data}value") if v.text] if form_type in features else []
    key = form(NS_PUSH_WEBPUSH, "vapid-public-key")
    print("webpush key: %s" % ("yes" if key else "no"), flush=True)
    fcm = form(NS_PUSH_FCM, "push-module")
    print("fcm module: %s" % (fcm[0] if fcm else "none"), flush=True)
    s.close()


def appserver(host, port, name, secret, seconds):
    sock = socket.create_connection((host, port), timeout=30)
    parser = ET.XMLPullParser(events=("start", "end"))
    sock.sendall(("<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' "
                  "xmlns:stream='http://etherx.jabber.org/streams' to=%s>" % quoteattr(name)).encode())
    depth, sid, elements = 0, None, []

    def pump(timeout):
        nonlocal depth, sid
        sock.settimeout(timeout)
        try:
            data = sock.recv(65536)
        except (socket.timeout, TimeoutError):
            return
        if not data:
            raise EOFError("stream closed by the server")
        parser.feed(data)
        for event, el in parser.read_events():
            if event == "start":
                depth += 1
                if depth == 1:
                    sid = el.get("id")
            else:
                depth -= 1
                if depth == 1:
                    elements.append(el)

    def fields(x):      # `F=V,...` of a data form, `none` without one
        if x is None:
            return "none"
        return ",".join("%s=%s" % (f.get("var"), "|".join(v.text or "" for v in f.iter("{jabber:x:data}value")))
                        for f in x.iter("{jabber:x:data}field"))

    while sid is None:
        pump(30)
    sock.sendall(("<handshake>%s</handshake>" % hashlib.sha1((sid + secret).encode()).hexdigest()).encode())
    while not elements:
        pump(30)
    if not elements.pop(0).tag.endswith("handshake"):
        raise RuntimeError("handshake refused")
    print("ready", flush=True)
    deadline = time.time() + float(seconds)
    while time.time() < deadline:
        pump(max(0.1, deadline - time.time()))
        for el in elements:
            if not el.tag.endswith("}iq") or el.get("type") not in ("get", "set"):
                continue
            answer = "" if el.get("type") == "set" else "<query xmlns='http://jabber.org/protocol/disco#info'/>"
            sock.sendall(("<iq type='result' id=%s from=%s to=%s>%s</iq>"
                          % (quoteattr(el.get("id", "")), quoteattr(name), quoteattr(el.get("from", "")),
                             answer)).encode())
            publish = el.find(".//{http://jabber.org/protocol/pubsub}publish")
            if publish is None:
                continue
            options = el.find(".//{http://jabber.org/protocol/pubsub}publish-options/{jabber:x:data}x")
            notification = publish.find(".//{urn:xmpp:push:0}notification")
            summary = notification.find("{jabber:x:data}x") if notification is not None else None
            print("publish %s options: %s notification: %s"
                  % (publish.get("node"), fields(options), fields(summary)), flush=True)
        elements.clear()
    sock.close()


def component(host, port, name, secret, service=None, ask_=None):
    sock = socket.create_connection((host, port), timeout=30)
    parser = ET.XMLPullParser(events=("start", "end"))
    sock.sendall(("<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' "
                  "xmlns:stream='http://etherx.jabber.org/streams' to=%s>" % quoteattr(name)).encode())
    depth, sid, elements = 0, None, []

    def pump(timeout):
        nonlocal depth, sid
        sock.settimeout(timeout)
        try:
            data = sock.recv(65536)
        except (socket.timeout, TimeoutError):
            return False
        if not data:
            raise EOFError("stream closed by the server")
        parser.feed(data)
        for event, el in parser.read_events():
            if event == "start":
                depth += 1
                if depth == 1:
                    sid = el.get("id")
            else:
                depth -= 1
                if depth == 1:
                    elements.append(el)
        return True

    while sid is None:
        pump(30)
    digest = hashlib.sha1((sid + secret).encode()).hexdigest()
    sock.sendall(("<handshake>%s</handshake>" % digest).encode())
    try:
        while not elements:
            pump(30)
    except EOFError:
        print("handshake: refused", flush=True)
        return
    if not elements.pop(0).tag.endswith("handshake"):
        print("handshake: refused", flush=True)
        return
    print("handshake: ok", flush=True)
    deadline, found = time.time() + 3, False
    while time.time() < deadline:
        for el in elements:
            for perm in el.iter():
                if perm.tag.endswith("}perm") and "privilege" in perm.tag and perm.get("type", "none") != "none":
                    print("privilege %s: %s" % (perm.get("access"), perm.get("type")), flush=True)
                    found = True
                elif perm.tag.endswith("}namespace") and "privilege" in perm.tag and perm.get("type", "none") != "none":
                    print("privilege iq %s: %s" % (perm.get("ns"), perm.get("type")), flush=True)
                    found = True
        elements.clear()
        if found:
            break
        pump(max(0.1, deadline - time.time()))
    if not found:
        print("privilege: none", flush=True)
    if service:
        if ask_ != "streamhost:":
            sys.exit("component: unknown ask %s" % ask_)
        sock.sendall(("<iq type='get' id='c1' from=%s to=%s><query xmlns='%s'/></iq>"
                      % (quoteattr(name), quoteattr(service), NS_BYTESTREAMS)).encode())
        deadline, answer = time.time() + 10, None
        while answer is None and time.time() < deadline:
            answer = next((el for el in elements if el.tag.endswith("}iq") and el.get("id") == "c1"), None)
            elements.clear()
            if answer is None:
                pump(max(0.1, deadline - time.time()))
        print(streamhost_line(answer) if answer is not None else "streamhost: no answer", flush=True)
    sock.close()


def gateway(host, port, name, secret, user, count):
    sock = socket.create_connection((host, port), timeout=30)
    parser = ET.XMLPullParser(events=("start", "end"))
    sock.sendall(("<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' "
                  "xmlns:stream='http://etherx.jabber.org/streams' to=%s>" % quoteattr(name)).encode())
    depth, sid, elements = 0, None, []
    while not elements:
        data = sock.recv(65536)
        if not data:
            raise EOFError("stream closed by the server")
        parser.feed(data)
        for event, el in parser.read_events():
            if event == "start":
                depth += 1
                if depth == 1:
                    sid = el.get("id")
                    sock.sendall(("<handshake>%s</handshake>"
                                  % hashlib.sha1((sid + secret).encode()).hexdigest()).encode())
            else:
                depth -= 1
                if depth == 1:
                    elements.append(el)
    if not elements[0].tag.endswith("handshake"):
        raise RuntimeError("handshake refused")
    sock.sendall(("<presence type='subscribed' from=%s to=%s/>" % (quoteattr(name), quoteattr(user))).encode())
    sock.sendall(("<presence type='subscribe' from=%s to=%s/>" % (quoteattr(name), quoteattr(user))).encode())
    for i in range(1, int(count) + 1):
        sock.sendall(("<presence type='subscribe' from=%s to=%s>"
                      "<nick xmlns='http://jabber.org/protocol/nick'>Contact %d</nick></presence>"
                      % (quoteattr("%d@%s" % (i, name)), quoteattr(user), i)).encode())
    time.sleep(2)
    sock.sendall(b"</stream:stream>")
    sock.close()
    print("asked %s" % count, flush=True)


def privcomp(host, port, name, secret, domain):
    sock = socket.create_connection((host, port), timeout=30)
    parser = ET.XMLPullParser(events=("start", "end"))
    sock.sendall(("<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' "
                  "xmlns:stream='http://etherx.jabber.org/streams' to=%s>" % quoteattr(name)).encode())
    depth, sid, elements = 0, None, []

    def pump(timeout):
        nonlocal depth, sid
        sock.settimeout(timeout)
        try:
            data = sock.recv(65536)
        except (socket.timeout, TimeoutError):
            return
        if not data:
            raise EOFError("stream closed by the server")
        parser.feed(data)
        for event, el in parser.read_events():
            if event == "start":
                depth += 1
                if depth == 1:
                    sid = el.get("id")
            else:
                depth -= 1
                if depth == 1:
                    elements.append(el)

    while sid is None:
        pump(30)
    sock.sendall(("<handshake>%s</handshake>" % hashlib.sha1((sid + secret).encode()).hexdigest()).encode())
    while not elements:
        pump(30)
    if not elements.pop(0).tag.endswith("handshake"):
        print("handshake: refused", flush=True)
        return
    print("handshake: ok", flush=True)
    service = "conference." + domain
    for i, to in enumerate((domain, service)):
        sock.sendall(("<iq type='result' id='r%d' from=%s to=%s/>" % (i, quoteattr(name), quoteattr(to))).encode())
    print("results sent", flush=True)
    for i, to in enumerate((service, domain)):
        sock.sendall(("<iq type='get' id='p%d' from=%s to=%s><query xmlns='%s'/></iq>"
                      % (i, quoteattr(name), quoteattr(to), NS_DISCO_INFO)).encode())
        deadline, answer = time.time() + 10, None
        while answer is None and time.time() < deadline:
            answer = next((el for el in elements if el.tag.endswith("}iq") and el.get("id") == "p%d" % i), None)
            if answer is None:
                pump(max(0.1, deadline - time.time()))
        if answer is None:
            print("plain iq %s: no answer" % to, flush=True)
        elif answer.get("type") == "result":
            print("plain iq %s: result" % to, flush=True)
        else:
            cond = next((c.tag.split("}")[-1] for e in answer if e.tag.endswith("}error") for c in e), "?")
            print("plain iq %s: error %s" % (to, cond), flush=True)
    sock.close()


NS_BYTESTREAMS = "http://jabber.org/protocol/bytestreams"


def streamhost_line(r):
    """`streamhost: JID HOST PORT` for each streamhost, or the error."""
    if r.get("type") != "result":
        return "streamhost: %s" % outcome(r)
    return "streamhost: %s" % " ".join("%s %s %s" % (h.get("jid"), h.get("host"), h.get("port"))
                                       for h in r.iter("{%s}streamhost" % NS_BYTESTREAMS))


def socks5_connect(host, port, dst):
    """A SOCKS5 CONNECT to the domain name DST (XEP-0065's hash), no auth."""
    sock = socket.create_connection((host, port), timeout=30)
    sock.sendall(b"\x05\x01\x00")
    if recv_exactly(sock, 2) != b"\x05\x00":
        raise RuntimeError("SOCKS5: no method accepted")
    sock.sendall(b"\x05\x01\x00\x03" + bytes([len(dst)]) + dst + b"\x00\x00")
    reply = recv_exactly(sock, 5)
    if reply[:2] != b"\x05\x00":
        raise RuntimeError("SOCKS5: CONNECT refused, %r" % reply)
    recv_exactly(sock, reply[4] + 2)   # the rest of the bound address, and the port
    return sock


def recv_exactly(sock, n):
    data = b""
    while len(data) < n:
        chunk = sock.recv(n - len(data))
        if not chunk:
            raise EOFError("SOCKS5: closed after %d of %d bytes" % (len(data), n))
        data += chunk
    return data


def proxy65(host, port, proxy, jid, password, target, target_password):
    s, ok = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    info = ask(s, "<query xmlns='http://jabber.org/protocol/disco#info'/>", "x1", to=proxy)
    ident = info.find(".//{http://jabber.org/protocol/disco#info}identity")
    feats = sorted(f.get("var") for f in info.iter("{http://jabber.org/protocol/disco#info}feature"))
    print("proxy: %s/%s %s" % (ident.get("category") if ident is not None else "-",
                               ident.get("type") if ident is not None else "-", " ".join(feats)), flush=True)
    r = ask(s, "<query xmlns='%s'/>" % NS_BYTESTREAMS, "x2", to=proxy)
    print(streamhost_line(r), flush=True)
    hosts = list(r.iter("{%s}streamhost" % NS_BYTESTREAMS))
    if not hosts:
        return
    proxy_jid, proxy_port = hosts[0].get("jid"), int(hosts[0].get("port"))
    t, t_ok = sasl2_password(host, port, target, target_password, str(uuid.uuid4()))
    full = ok.findtext(q(NS_SASL2, "authorization-identifier"))
    t_full = t_ok.findtext(q(NS_SASL2, "authorization-identifier"))
    sid = uuid.uuid4().hex
    dst = hashlib.sha1((sid + full + t_full).encode()).hexdigest().encode()
    t_sock = socks5_connect(host, proxy_port, dst)     # the target first, as XEP-0065 has it
    i_sock = socks5_connect(host, proxy_port, dst)
    r = ask(s, "<query xmlns='%s' sid='%s'><activate>%s</activate></query>"
            % (NS_BYTESTREAMS, sid, escape(t_full)), "x3", "set", proxy_jid)
    print("activate: %s" % outcome(r), flush=True)
    if r.get("type") == "result":
        data = os.urandom(65536 + 100)   # not a whole number of blocks
        t_sock.settimeout(15)
        i_sock.sendall(data)
        try:
            got = recv_exactly(t_sock, len(data))
        except (EOFError, OSError) as e:
            print("relayed: %s" % e, flush=True)
        else:
            print("relayed: %d bytes, %s" % (len(got), "the same" if got == data else "different"), flush=True)
    i_sock.close()
    t_sock.close()
    t.close()
    s.close()

NS_FORWARD = "urn:xmpp:forward:0"
NS_CARBONS = "urn:xmpp:carbons:2"
NS_MAM = "urn:xmpp:mam:2"


class Session:
    """A logged-in stream that keeps what arrives while waiting for an iq."""

    def __init__(self, host, port, jid, password):
        self.s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
        self.jid, self.domain = jid, jid.split("@", 1)[1]
        self.events, self.n = [], 0

    def ask(self, payload, type_="get", to=None):
        self.n += 1
        id_ = "s%d" % self.n
        self.s.write("<iq type='%s' id='%s' to=%s>%s</iq>" % (type_, id_, quoteattr(to or self.domain), payload))
        while True:
            el = self.s.read()
            if el is None:
                raise RuntimeError("no answer to %s" % id_)
            if el.tag == q(NS_CLIENT, "iq") and el.get("id") == id_:
                return el
            self.events.append(el)

    def drain(self, seconds):
        deadline = time.time() + float(seconds)
        while True:
            left = deadline - time.time()
            if left <= 0:
                return
            el = self.s.read(left)
            if el is not None:
                self.events.append(el)


def avatar(host, port, jid, password, other, other_password, rounds):
    """A picture (XEP-0084) and the vCard: ROUNDS times a new picture and, at the answer, a nickname, set as a client does
    that reads its card, changes it and sends it whole; as often the same by a client that sends the picture and asks for
    its card in one breath; then the picture taken away, and a nickname after that. What the card and the nodes hold is
    said, to its owner and to a contact."""
    s, c = Session(host, port, jid, password), Session(host, port, other, other_password)
    ps, av, bare = "http://jabber.org/protocol/pubsub", "urn:xmpp:avatar:", jid.split("/")[0]

    def publication(node, item, payload):
        return ("<pubsub xmlns='%s'><publish node='%s%s'><item id='%s'>%s</item></publish></pubsub>"
                % (ps, av, node, item, payload))

    def publish(*args):
        return outcome(s.ask(publication(*args), "set", bare))

    def picture(n, tell=publish):
        data = ("picture %s " % n).encode() * 400
        id_ = hashlib.sha1(data).hexdigest()
        said = [tell("data", id_, "<data xmlns='%sdata'>%s</data>" % (av, b64(data))),
                tell("metadata", id_, "<metadata xmlns='%smetadata'><info id='%s' type='image/png' bytes='%d'/></metadata>"
                        % (av, id_, len(data)))]
        return id_, said

    def card(who):
        v = who.ask("<vCard xmlns='vcard-temp'/>", to=bare).find("{vcard-temp}vCard")
        return v if v is not None else ET.Element("{vcard-temp}vCard")

    def photo(v):
        b = v.findtext("{vcard-temp}PHOTO/{vcard-temp}BINVAL")
        return hashlib.sha1(base64.b64decode(b)).hexdigest() if b and b.strip() else "none"

    def nickname(name, v=None):
        v = card(s) if v is None else v
        for e in v.findall("{vcard-temp}NICKNAME"):
            v.remove(e)
        ET.SubElement(v, "{vcard-temp}NICKNAME").text = name
        return outcome(s.ask(ET.tostring(v, encoding="unicode"), "set", bare))

    def items(node):
        a = s.ask("<pubsub xmlns='%s'><items node='%s%s'/></pubsub>" % (ps, av, node), to=bare)
        return [i.get("id") if len(i) and (node == "data" or len(i[0])) else "empty" for i in a.iter(q(ps, "item"))]

    def at_once(n):
        """The picture and the question for the card, without waiting for an answer; the nickname at the card."""
        sent = []
        id_, _ = picture("%s at once" % n, lambda *args: sent.append(publication(*args)))
        ids = ["p%s-%d" % (n, i) for i in range(3)]
        s.s.write("".join("<iq type='%s' id='%s' to=%s>%s</iq>" % (type_, i, quoteattr(bare), x) for i, type_, x in
                          zip(ids, ("set", "set", "get"), sent + ["<vCard xmlns='vcard-temp'/>"])))
        said, waiting = {}, []
        while not all(i in said for i in ids):
            el = waiting.pop(0) if waiting else s.s.read()
            if el is None:
                raise RuntimeError("no answer to all of %s" % ids)
            if el.tag == q(NS_CLIENT, "iq") and el.get("id") in ids:
                said[el.get("id")] = outcome(el)
                if el.get("id") == ids[2]:
                    s.events.clear()
                    said["nick"] = nickname("nick %s" % n, el.find("{vcard-temp}vCard"))
                    waiting = list(s.events)    # what came before the answer to that
        return id_, [said[i] for i in ids[:2]] + [said["nick"]]

    def rounds_of(what, set_both):
        good = 0
        for n in range(int(rounds)):
            id_, said = set_both(n)
            time.sleep(0.5)
            v = card(s)
            if said == ["result"] * 3 and photo(v) == id_ and v.findtext("{vcard-temp}NICKNAME") == "nick %s" % n:
                good += 1
        print("%s: both kept in %d of %s" % (what, good, rounds))

    def at_answer(n):
        id_, said = picture(n)
        return id_, said + [nickname("nick %s" % n)]

    rounds_of("avatar, then nickname", at_answer)
    rounds_of("avatar and nickname in one breath", at_once)
    # as clients take a picture away: Conversations deletes both nodes, Gajim publishes empty metadata and purges the data
    owner = "<pubsub xmlns='%s#owner'><%%s node='%s%%s'/></pubsub>" % (ps, av)
    empty = ("metadata", "none", "<metadata xmlns='%smetadata'/>" % av)
    for way, sent in (
            ("both nodes deleted", lambda i: [owner % ("delete", "metadata"), owner % ("delete", "data")]),
            ("empty metadata, the data purged", lambda i: [publication(*empty), owner % ("purge", "data")]),
            ("the metadata retracted", lambda i: ["<pubsub xmlns='%s'><retract node='%smetadata' notify='true'><item id='%s'/></retract></pubsub>"
                                                  % (ps, av, i)])):
        id_, told = picture(way)
        was = photo(card(s))
        answers = [outcome(s.ask(x, "set", bare)) for x in sent(id_)]
        nickname("after " + way)
        time.sleep(0.5)
        print("%s: %s; photo before: %s, after: %s" % (way, " ".join(answers), "the new one" if was == id_ else "%s, published: %s" % (was, " ".join(told)),
                                                      "none" if photo(card(c)) == "none" else "still there"))
    id_, said = picture("last")
    print("the picture is taken away: %s" % publish("metadata", "none", "<metadata xmlns='%smetadata'/>" % av))
    print("photo in the card at the answer: %s" % photo(card(s)))
    print("a nickname after that: %s" % nickname("no picture"))
    time.sleep(1)
    for name, who in ("its owner", s), ("a contact", c):
        print("photo in the card for %s: %s" % (name, photo(card(who))))
    now = items("metadata")
    print("metadata names a picture: %s" % ("yes" if [i for i in now if i != "empty"] else "no"))
    print("data: %s" % ("the last picture" if id_ in items("data") else items("data") or "none"), flush=True)


def message_line(m):
    body = m.find(q(NS_CLIENT, "body"))
    silent = " silent" if m.find(q(NS_HINTS, "silent")) is not None else ""
    return (body.text if body is not None else "") + silent


def bounces(host, port, jid, password, to, count, seconds):
    """Send COUNT chat messages to TO, then report each error that comes back."""
    c = Session(host, port, jid, password)
    c.s.write("<presence/>")
    for i in range(int(count)):
        c.s.write("<message to=%s type='chat' id='b%d'><body>offline %d</body></message>"
                  % (quoteattr(to), i, i))
    c.drain(seconds)
    n = 0
    for el in c.events:
        if el.tag == q(NS_CLIENT, "message") and el.get("type") == "error":
            err = el.find(q(NS_CLIENT, "error"))
            cond = next((x.tag.split("}")[1] for x in err if x.tag.endswith("}text") is False), "?") \
                if err is not None else "?"
            print("bounce %s %s" % (el.get("id"), cond), flush=True)
            n += 1
    print("bounces: %d" % n, flush=True)
    c.s.close()


def blocked(host, port, jid, password, who):
    one = Session(host, port, jid, password)
    one.s.write("<presence/>")
    two = Session(host, port, jid, password)
    two.s.write("<presence/>")
    two.ask("<enable xmlns='%s'/>" % NS_CARBONS, "set", jid.split("/")[0])
    one.ask("<block xmlns='urn:xmpp:blocking'><item jid=%s/></block>" % quoteattr(who), "set",
            jid.split("/")[0])
    two.drain(1)
    one.s.write("<message to=%s type='chat' id='blk1'><body>to a blocked JID</body></message>" % quoteattr(who))
    err, deadline = None, time.time() + 10
    while err is None and time.time() < deadline:
        el = one.s.read(deadline - time.time())
        if el is not None and el.tag == q(NS_CLIENT, "message") and el.get("id") == "blk1":
            err = el
    if err is None or err.get("type") != "error":
        print("error: none", flush=True)
    else:
        e = err.find(q(NS_CLIENT, "error"))
        cond = next((x.tag.split("}")[1] for x in e
                     if x.tag.startswith("{urn:ietf:params:xml:ns:xmpp-stanzas}") and not x.tag.endswith("}text")), "?")
        mark = "yes" if e.find(q("urn:xmpp:blocking:errors", "blocked")) is not None else "no"
        print("error: %s blocked=%s" % (cond, mark), flush=True)
    one.s.write("<presence to=%s id='blk2'/>" % quoteattr(who))
    perr, deadline = None, time.time() + 10
    while perr is None and time.time() < deadline:
        el = one.s.read(deadline - time.time())
        if el is not None and el.tag == q(NS_CLIENT, "presence") and el.get("id") == "blk2":
            perr = el
    e = perr.find(q(NS_CLIENT, "error")) if perr is not None else None
    print("presence error: %s" % ("none" if e is None else "blocked=%s" % (
        "yes" if e.find(q("urn:xmpp:blocking:errors", "blocked")) is not None else "no")), flush=True)
    two.drain(2)
    carbon = any(el.tag == q(NS_CLIENT, "message") and el.find(q(NS_CARBONS, "sent")) is not None
                 for el in two.events)
    print("carbon: %s" % ("yes" if carbon else "no"), flush=True)
    one.events.clear()
    r = one.ask("<query xmlns='%s' queryid='blk'><x xmlns='jabber:x:data' type='submit'>"
                "<field var='FORM_TYPE' type='hidden'><value>%s</value></field>"
                "<field var='with'><value>%s</value></field></x></query>" % (NS_MAM, NS_MAM, escape(who)),
                "set", jid.split("/")[0])
    n = sum(1 for el in one.events if el.find(q(NS_MAM, "result")) is not None)
    print("archived: %d" % n if outcome(r) == "result" else "mam: " + outcome(r), flush=True)
    one.ask("<unblock xmlns='urn:xmpp:blocking'><item jid=%s/></unblock>" % quoteattr(who), "set",
            jid.split("/")[0])
    one.s.close()
    two.s.close()


class WebSocket:
    """A client WebSocket (RFC 6455) speaking RFC 7395's framing: one XML
    element per text message."""

    def __init__(self, host, port, path, domain, tls=True):
        self.sock = socket.create_connection((host, port), timeout=30)
        if tls:
            ctx = ssl.create_default_context()
            ctx.check_hostname = False
            ctx.verify_mode = ssl.CERT_NONE
            self.sock = ctx.wrap_socket(self.sock, server_hostname=domain)
        key = base64.b64encode(os.urandom(16)).decode()
        self.sock.sendall(("GET /%s HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                           "Sec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\n"
                           "Sec-WebSocket-Protocol: xmpp\r\n\r\n" % (path.lstrip("/"), domain, key)).encode())
        head = b""
        while b"\r\n\r\n" not in head:
            data = self.sock.recv(1)
            if not data:
                raise EOFError("closed during the handshake")
            head += data
        if b" 101 " not in head.split(b"\r\n", 1)[0]:
            raise RuntimeError("WebSocket refused: %r" % head.split(b"\r\n", 1)[0])

    def send(self, text):
        payload = text.encode()
        mask = os.urandom(4)
        n = len(payload)
        head = bytes([0x81]) + (bytes([0x80 | n]) if n < 126 else bytes([0x80 | 126]) + n.to_bytes(2, "big"))
        self.sock.sendall(head + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(payload)))

    def exactly(self, n):
        data = b""
        while len(data) < n:
            chunk = self.sock.recv(n - len(data))
            if not chunk:
                raise EOFError("WebSocket closed")
            data += chunk
        return data

    def recv(self):
        """The next text message as an element (pings answered)."""
        while True:
            b0, b1 = self.exactly(2)
            n = b1 & 0x7f
            if n == 126:
                n = int.from_bytes(self.exactly(2), "big")
            elif n == 127:
                n = int.from_bytes(self.exactly(8), "big")
            payload = self.exactly(n)
            op = b0 & 0x0f
            if op == 0x9:
                self.sock.sendall(bytes([0x8a, 0x80]) + os.urandom(4))
            elif op == 0x8:
                raise EOFError("WebSocket closed by the server")
            elif op == 0x1:
                text = payload.decode()
                if "xmlns:stream=" not in text:     # Prosody's stream errors come without
                    text = re.sub(r"^<(stream:\w+)", r"<\1 xmlns:stream='http://etherx.jabber.org/streams'", text)
                return ET.fromstring(text)


def wsscram(host, port, path, jid, password, flag):
    user, domain = jid.split("@", 1)
    ws = WebSocket(host, port, path, domain)
    framing = "urn:ietf:params:xml:ns:xmpp-framing"
    sasl = "urn:ietf:params:xml:ns:xmpp-sasl"
    ws.send("<open xmlns='%s' to=%s version='1.0'/>" % (framing, quoteattr(domain)))
    while True:
        el = ws.recv()
        if el.tag == "{http://etherx.jabber.org/streams}features":
            break
    gs2 = "%s,," % flag
    scram = Scram(user, password)
    scram.first = gs2 + scram.bare
    ws.send("<auth xmlns='%s' mechanism='SCRAM-SHA-256'>%s</auth>" % (sasl, b64(scram.first)))
    while True:
        el = ws.recv()
        if el.tag == q(sasl, "challenge"):
            # Scram.final binds "n,,"; the proof covers c=, so over this gs2 header
            server_first = base64.b64decode(el.text or "").decode()
            attrs = dict(kv.split("=", 1) for kv in server_first.split(","))
            salted = hashlib.pbkdf2_hmac("sha256", password.encode(), base64.b64decode(attrs["s"]), int(attrs["i"]))
            client_key = hmac.new(salted, b"Client Key", hashlib.sha256).digest()
            stored_key = hashlib.sha256(client_key).digest()
            without_proof = "c=%s,r=%s" % (base64.b64encode(gs2.encode()).decode(), attrs["r"])
            auth_message = ",".join([scram.bare, server_first, without_proof]).encode()
            signature = hmac.new(stored_key, auth_message, hashlib.sha256).digest()
            final = without_proof + ",p=" + base64.b64encode(bytes(a ^ b for a, b in zip(client_key, signature))).decode()
            ws.send("<response xmlns='%s'>%s</response>" % (sasl, b64(final)))
        elif el.tag == q(sasl, "success"):
            print("wsscram %s: success" % flag, flush=True)
            return
        elif el.tag == q(sasl, "failure"):
            cond = " ".join(c.tag.split("}")[1] for c in el if not c.tag.endswith("}text"))
            print("wsscram %s: failure %s %s" % (flag, cond, el.findtext(q(sasl, "text")) or ""), flush=True)
            return


def recv(host, port, jid, password, seconds):
    c = Session(host, port, jid, password)
    c.s.write("<presence/>")
    c.drain(seconds)
    for el in c.events:
        if el.tag == q(NS_CLIENT, "message") and el.find(q(NS_CLIENT, "body")) is not None:
            print("message %s %s" % (el.get("from"), message_line(el)), flush=True)
    c.events.clear()
    r = c.ask("<query xmlns='%s' queryid='catchup'/>" % NS_MAM, "set", jid.split("/")[0])
    for el in c.events:
        res = el.find(q(NS_MAM, "result"))
        if res is not None and res.get("queryid") == "catchup":
            m = res.find(q(NS_FORWARD, "forwarded")).find(q(NS_CLIENT, "message"))
            if m.find(q(NS_CLIENT, "body")) is not None:
                print("archived %s %s" % (m.get("from"), message_line(m)), flush=True)
    print("done" if outcome(r) == "result" else "mam: " + outcome(r), flush=True)
    c.s.close()


def waiting(host, port, jid, password, other, other_password):
    """Two phones of JID whose connections break, so that their sessions wait
    to be resumed. OTHER writes to JID before that and after; neither phone
    acknowledges anything."""
    phones = [sasl2_password(host, port, jid, password, str(uuid.uuid4()),
                             bind_extra="<enable xmlns='%s' resume='true'/>" % NS_SM)[0] for _ in range(2)]
    for p in phones:
        p.write("<presence/>")
    w = Session(host, port, other, other_password)
    time.sleep(1)
    for when in "before", "after":
        w.s.write("<message to=%s type='chat' id='%s'><body>written %s</body></message>" % (quoteattr(jid), when, when))
        time.sleep(1)
        for p in phones:
            p.sock.close()
        time.sleep(1)
    w.s.close()
    print("waiting", flush=True)


def acked(host, port, domain, writers, readers, rate):
    """WRITERS people w0.. write RATE messages a second each to READERS people
    r0.. until the server ends their streams (every password is `secret`): a
    line `acked rN ID` for each message it has said it has (XEP-0198)."""
    import threading
    ready, lines, lock = threading.Barrier(writers + readers + 1, timeout=60), [], threading.Lock()

    def reader(i):
        s, _ = sasl2_password(host, port, "r%d@%s" % (i, domain), "secret", str(uuid.uuid4()))
        s.write("<presence/>")
        ready.wait()
        try:
            while True:
                s.read()
        except (OSError, EOFError):
            pass

    def writer(i):
        s, _ = sasl2_password(host, port, "w%d@%s" % (i, domain), "secret", str(uuid.uuid4()),
                              bind_extra="<enable xmlns='%s'/>" % NS_SM)
        s.write("<presence/>")
        over, sent, h = threading.Event(), [], [0]

        def listen():
            try:
                while True:
                    el = s.read()
                    if el is not None and el.tag == q(NS_SM, "a"):
                        h[0] = int(el.get("h"))
            except (OSError, EOFError):
                over.set()
        threading.Thread(target=listen, daemon=True).start()
        ready.wait()
        try:
            while not over.is_set():
                to, id_ = "r%d" % ((i + len(sent)) % readers), "w%d-%d" % (i, len(sent))
                sent.append((to, id_))
                s.write("<message type='chat' id='%s' to='%s@%s'><body>%s</body></message><r xmlns='%s'/>"
                        % (id_, to, domain, id_, NS_SM))
                time.sleep(1 / rate)
        except OSError:
            pass
        over.wait(30)
        with lock:      # (h counts the presence too)
            lines.extend("acked %s %s" % m for m in sent[:max(0, h[0] - 1)])

    for i in range(readers):
        threading.Thread(target=reader, args=(i,), daemon=True).start()
    threads = [threading.Thread(target=writer, args=(i,)) for i in range(writers)]
    for t in threads:
        t.start()
    ready.wait()
    print("writing", flush=True)
    for t in threads:
        t.join()
    print("\n".join(lines + ["done"]), flush=True)


def inbox(host, port, jid, password, seconds):
    """What waits for JID: the offline store's number before any presence
    (XEP-0013), then every message that comes in SECONDS after it, whole;
    the number alone with SECONDS 0."""
    c = Session(host, port, jid, password)
    r = c.ask("<query xmlns='http://jabber.org/protocol/disco#info' node='http://jabber.org/protocol/offline'/>",
              to=jid.split("/")[0])
    n = [v.text for f in r.iter("{jabber:x:data}field") if f.get("var") == "number_of_messages"
         for v in f.iter("{jabber:x:data}value")]
    print("offline: %s" % (n[0] if n else outcome(r)), flush=True)
    c.s.close()     # a session that asked for the store is not sent it at its presence (XEP-0013): another one
    if not seconds:
        return
    c = Session(host, port, jid, password)
    c.s.write("<presence/>")
    c.drain(seconds)
    for el in c.events:
        if el.tag == q(NS_CLIENT, "message"):
            print("message %s" % ET.tostring(el).decode().replace("\n", " "), flush=True)
    print("done", flush=True)
    c.s.close()


def idle(host, port, jid, password, mode, seconds):
    """A client that logs in, sends its presence and then idles: `answer`
    answers the server's pings (and, with stream management, its <r/>);
    `mute` and `mute-sm` (stream management with resumption, max 30 s) stop
    reading after three seconds and hold the connection open, as a
    connection whose other end is gone does."""
    sm = mode == "mute-sm"
    enable = "<enable xmlns='%s' resume='true' max='30'/>" % NS_SM if sm else ""
    s, ok = sasl2_password(host, port, jid, password, str(uuid.uuid4()), bind_extra=enable)
    if sm:
        en = ok.find(".//" + q(NS_SM, "enabled"))
        print("sm: %s" % ("enabled max=%s" % en.get("max") if en is not None and en.get("resume") in ("true", "1")
                          else "not enabled"), flush=True)
    s.write("<presence/>")
    print("present %d" % int(time.time()), flush=True)
    h = 0

    def answer(until):
        nonlocal h
        while True:
            left = until - time.time()
            if left <= 0:
                return
            el = s.read(left)
            if el is None:
                continue
            if el.tag in (q(NS_CLIENT, "message"), q(NS_CLIENT, "presence"), q(NS_CLIENT, "iq")):
                h += 1
            if el.tag == q(NS_SM, "r"):
                s.write("<a xmlns='%s' h='%d'/>" % (NS_SM, h))
            elif el.tag == q(NS_CLIENT, "iq") and el.get("type") == "get" and el.find(q(NS_PING, "ping")) is not None:
                s.write("<iq type='result' id=%s to=%s/>" % (quoteattr(el.get("id")), quoteattr(el.get("from"))))
                print("pinged %d" % int(time.time()), flush=True)

    if mode == "answer":
        answer(time.time() + float(seconds))
        print("open", flush=True)
        s.close()
        return
    answer(time.time() + 3)
    print("mute", flush=True)
    time.sleep(float(seconds))
    try:
        while s.read(2) is not None:
            pass
        print("open", flush=True)
    except (EOFError, OSError):
        print("closed by the server", flush=True)


def phone(host, port, jid, password, push_jid, node, mode, seconds, *fields):
    """See `phone` above: a push-enabled session whose other end goes quiet."""
    sm = mode != "nosm"
    enable = "<enable xmlns='%s' resume='true' max='300'/>" % NS_SM if sm else ""
    s, ok = sasl2_password(host, port, jid, password, str(uuid.uuid4()), bind_extra=enable)
    if sm:
        en = ok.find(".//" + q(NS_SM, "enabled"))
        print("sm: %s" % ("enabled" if en is not None and en.get("resume") in ("true", "1") else "not enabled"), flush=True)
    h = 0

    def handle(el):     # count a stanza, answer an <r/>; the element back
        nonlocal h
        if el.tag in (q(NS_CLIENT, "message"), q(NS_CLIENT, "presence"), q(NS_CLIENT, "iq")):
            h += 1
        if el.tag == q(NS_SM, "r"):
            s.write("<a xmlns='%s' h='%d'/>" % (NS_SM, h))
        return el

    form = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(k), escape(v))
                   for k, v in (f.split("=", 1) for f in fields))
    s.write("<iq type='get' id='push'><ping xmlns='urn:xmpp:ping'/></iq>" if mode == "noenable" else
            "<iq type='set' id='push'><enable xmlns='urn:xmpp:push:0' jid=%s node=%s>"
            "<x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'>"
            "<value>http://jabber.org/protocol/pubsub#publish-options</value></field>%s</x></enable></iq>"
            % (quoteattr(push_jid), quoteattr(node), form))
    while True:
        el = s.read()
        if el is None:
            raise RuntimeError("no answer to the push enable")
        handle(el)
        if el.tag == q(NS_CLIENT, "iq") and el.get("id") == "push":
            print("push: %s" % outcome(el), flush=True)
            break
    s.write("<presence/>")
    if mode == "csi":
        s.write("<inactive xmlns='urn:xmpp:csi:0'/>")
    until = time.time() + 3
    while time.time() < until:
        el = s.read(max(0.1, until - time.time()))
        if el is not None:
            handle(el)
    if sm:
        s.write("<a xmlns='%s' h='%d'/>" % (NS_SM, h))
    print("mute %d" % int(time.time()), flush=True)
    if mode == "healthy":
        until = time.time() + float(seconds)
        while time.time() < until:
            el = s.read(max(0.1, until - time.time()))
            if el is not None:
                handle(el)
                if el.tag == q(NS_CLIENT, "message"):
                    print("message %d" % int(time.time()), flush=True)
    else:
        time.sleep(float(seconds))
    print("done", flush=True)


NS_CAM = "urn:xmpp:cam:0"
NS_CAM_TACKY = "https://ns.another.im/client-access/0"


def cam(host, port, jid, password, other, other_password):
    bare = jid
    agents = {d: str(uuid.uuid4()) for d in ("phone", "tablet", "desk", "laptop")}
    tokens = {}

    def login(device, **kw):
        s, ok = sasl2_password(host, port, jid, password, agents[device], device=device, **kw)
        t = ok.find(q(NS_FAST, "token"))
        if t is not None:
            tokens[device] = t.get("token")
        return s, ok

    def token_login(device):
        try:
            s, _ = sasl2_token(host, port, jid, tokens[device], agents[device], device=device)
            s.close()
            return "accepted"
        except Refused as e:
            return "refused %s" % e

    phone, ok = login("phone", want_token=True, bind_extra="<enable xmlns='%s' resume='true'/>" % NS_SM)
    enabled = ok.find(".//" + q(NS_SM, "enabled"))
    previd = enabled.get("id") if enabled is not None else ""
    # the connection lost, no </stream>: the session waits for resumption
    phone.sock.shutdown(socket.SHUT_RDWR)
    phone.sock.close()
    tablet, _ = login("tablet", want_token=True)
    tablet.close()
    desk, _ = login("desk")
    desk.write("<presence/>")
    laptop, _ = login("laptop", want_token=True)
    laptop.write("<presence/>")
    # An apush registration (apushCalls): mod_apush refuses any other enable
    # at this server's own push service.
    push = ask(laptop, "<enable xmlns='urn:xmpp:push:0' jid='push.%s' node='laptop-node'>"
               "<x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'>"
               "<value>http://jabber.org/protocol/pubsub#publish-options</value></field>"
               "<field var='apushCalls'><value>also</value></field></x></enable>" % jid.split("@")[1],
               "push", "set")
    if outcome(push) != "result":
        raise RuntimeError("push enable: %s" % outcome(push))
    time.sleep(2)

    info = ask(laptop, "<query xmlns='http://jabber.org/protocol/disco#info'/>", "disco", to=bare)
    feats = [f.get("var") for f in info.iter("{http://jabber.org/protocol/disco#info}feature")]
    print("disco: %s" % ("yes" if NS_CAM in feats else "no"), flush=True)

    n = [0]

    def listing():
        n[0] += 1
        r = ask(laptop, "<list xmlns='%s'/>" % NS_CAM, "l%d" % n[0])
        if r.get("type") != "result":
            print("list: %s" % outcome(r), flush=True)
            return {}
        clients = list(r.iter(q(NS_CAM, "client")))
        print("list: %d" % len(clients), flush=True)
        ids = {}
        for c in clients:
            device = c.findtext("%s/%s" % (q(NS_CAM, "user-agent"), q(NS_CAM, "device"))) or "-"
            sessions = c.findall(q(NS_CAM_TACKY, "session"))
            auth = [a.tag.split("}")[1] for a in c.find(q(NS_CAM, "auth"))]
            print("client %s type=%s connected=%s auth=%s permission=%s state=%s ip=%s push=%d resource=%s"
                  % (device, c.get("type"), c.get("connected"), ",".join(auth) or "-",
                     c.find(q(NS_CAM, "permission")).get("status"),
                     ",".join(x.get("state") for x in sessions) or "-",
                     "yes" if any(x.get("ip") for x in sessions) else "no",
                     len(c.findall(q(NS_CAM_TACKY, "push"))),
                     "yes" if any(x.get("resource") for x in sessions) else "no"), flush=True)
            ids.setdefault(device, c.get("id"))
        return ids

    def revoke(name, id_):
        n[0] += 1
        r = ask(laptop, "<revoke xmlns='%s' id=%s/>" % (NS_CAM, quoteattr(id_)), "r%d" % n[0], "set")
        print("revoke %s: %s" % (name, outcome(r)), flush=True)

    ids = listing()
    revoke("phone", ids.get("phone", "none"))
    time.sleep(1)
    print("phone token: %s" % token_login("phone"), flush=True)
    try:
        s, ok = sasl2_password(host, port, jid, password, agents["phone"], device="phone",
                               inline="<resume xmlns='%s' previd=%s h='0'/>" % (NS_SM, quoteattr(previd)))
        state = ("resumed" if ok.find(".//" + q(NS_SM, "resumed")) is not None else
                 "failed" if ok.find(".//" + q(NS_SM, "failed")) is not None else "none")
        s.close()
    except Refused as e:
        state = "refused %s" % e
    print("phone resume: %s" % state, flush=True)
    revoke("tablet", ids.get("tablet", "none"))
    print("tablet token: %s" % token_login("tablet"), flush=True)
    revoke("desk", ids.get("desk", "none"))
    end = "open"
    try:
        while True:
            el = desk.read(5)
            if el is None:
                break
            if el.tag == "{http://etherx.jabber.org/streams}error":
                end = "stream error " + " ".join(c.tag.split("}")[1] for c in el if not c.tag.endswith("}text"))
                break
    except EOFError:
        end = "closed"
    print("desk: %s" % end, flush=True)
    revoke("unknown", "cnothing")
    time.sleep(1)
    listing()

    o, _ = sasl2_password(host, port, other, other_password, str(uuid.uuid4()))
    info = ask(o, "<query xmlns='http://jabber.org/protocol/disco#info'/>", "o0", to=bare)
    print("other disco: %s" % ("yes" if any(f.get("var") == NS_CAM for f in info.iter()) else "no"), flush=True)
    print("other list: %s" % outcome(ask(o, "<list xmlns='%s'/>" % NS_CAM, "o1", to=bare)), flush=True)
    print("other revoke: %s" % outcome(ask(o, "<revoke xmlns='%s' id=%s/>" % (NS_CAM, quoteattr(ids.get("laptop", "x"))),
                                         "o2", "set", to=bare)), flush=True)
    o.close()
    laptop.close()
    print("laptop token: %s" % token_login("laptop"), flush=True)

NS_REGISTER = "jabber:iq:register"
NS_XDATA = "jabber:x:data"
NS_PARS = "urn:xmpp:pars:0"


def register(host, port, domain, user, password, token=None):
    s = Stream(host, port, domain)
    s.expect("{http://etherx.jabber.org/streams}features")
    if token:
        r = ask(s, "<preauth xmlns='%s' token=%s/>" % (NS_PARS, quoteattr(token)), "pa", "set")
        if r.get("type") != "result":
            print("register %s: preauth %s" % (user, outcome(r)), flush=True)
            return
    try:
        got = ask(s, "<query xmlns='%s'/>" % NS_REGISTER, "r1")
    except EOFError:
        print("register %s: no form: the server ended the stream" % user, flush=True)
        return
    form = got.find(".//" + q(NS_XDATA, "x"))
    if form is None and got.find(".//" + q(NS_REGISTER, "username")) is not None:
        # the plain form (an invitation's: no proof of work)
        r = ask(s, "<query xmlns='%s'><username>%s</username><password>%s</password></query>"
                % (NS_REGISTER, escape(user), escape(password)), "r2", "set")
        line = outcome(r)
        if r.get("type") == "error":
            text = r.find(".//{urn:ietf:params:xml:ns:xmpp-stanzas}text")
            line += " " + (text.text if text is not None else "")
        print("register %s: %s" % (user, line), flush=True)
        s.close()
        return
    if form is None:
        print("register %s: no form: %s" % (user, outcome(got)), flush=True)
        s.close()
        return
    fields = []
    for f in form.findall(q(NS_XDATA, "field")):
        var = f.get("var")
        if var is None:
            continue
        if var == "username":
            values = [user]
        elif var == "password":
            values = [password]
        elif var == "SHA-256":
            label, n = f.get("label"), 0
            while not hashlib.sha256(("%s%d" % (domain, n)).encode()).hexdigest().endswith(label):
                n += 1
            values = ["%s%d" % (domain, n)]
        else:
            values = [v.text or "" for v in f.findall(q(NS_XDATA, "value"))]
        fields.append("<field var=%s>%s</field>" % (quoteattr(var), "".join("<value>%s</value>" % escape(v) for v in values)))
    r = ask(s, "<query xmlns='%s'><x xmlns='%s' type='submit'>%s</x></query>" % (NS_REGISTER, NS_XDATA, "".join(fields)),
            "r2", "set")
    line = outcome(r)
    if r.get("type") == "error":
        text = r.find(".//{urn:ietf:params:xml:ns:xmpp-stanzas}text")
        line += " " + (text.text if text is not None else "")
    print("register %s: %s" % (user, line), flush=True)
    s.close()


def invitereg(host, port, domain, user, password, token):
    """An invitation's in-band registration as Conversations 2.21.5 makes it
    (XmppConnection.register, RegistrationManager): with the stream feature
    <register xmlns='urn:xmpp:ibr-token:0'/>, the token in a <preauth/> set
    (item-not-found: an invalid token; another error is ignored), then the
    register get. Its answer with <username/> and <password/> is a plain
    registration, set with those two; a data form of FORM_TYPE
    jabber:iq:register or urn:xmpp:captcha without an `ocr` field is the
    client's dead end ("Missing OCR form field"). Token "-": none sent."""
    s = Stream(host, port, domain)
    features = s.expect("{http://etherx.jabber.org/streams}features")
    ibr = features.find(q("http://jabber.org/features/iq-register", "register")) is not None
    ibr_token = features.find(q("urn:xmpp:ibr-token:0", "register")) is not None
    print("features: register=%s ibr-token=%s" % ("yes" if ibr else "no", "yes" if ibr_token else "no"), flush=True)
    if token != "-" and ibr_token:
        r = ask(s, "<preauth xmlns='%s' token=%s/>" % (NS_PARS, quoteattr(token)), "pa", "set", domain)
        print("preauth: %s" % outcome(r), flush=True)
        if r.get("type") == "error" and r.find(".//{urn:ietf:params:xml:ns:xmpp-stanzas}item-not-found") is not None:
            print("register %s: invalid token" % user, flush=True)
            s.close()
            return
    g = ask(s, "<query xmlns='%s'/>" % NS_REGISTER, "g1", "get", domain)
    query = g.find(q(NS_REGISTER, "query"))
    if g.get("type") != "result" or query is None:
        print("form: %s" % outcome(g), flush=True)
        s.close()
        return
    x = query.find(q(NS_XDATA, "x"))
    if query.find(q(NS_REGISTER, "username")) is not None and query.find(q(NS_REGISTER, "password")) is not None:
        print("form: plain%s" % (" username=" + query.findtext(q(NS_REGISTER, "username"))
                                 if query.findtext(q(NS_REGISTER, "username")) else ""), flush=True)
    elif x is not None:
        vars_ = [f.get("var") for f in x.findall(q(NS_XDATA, "field")) if f.get("var")]
        print("form: data form %s%s" % (",".join(vars_), "" if "ocr" in vars_ else " (Missing OCR form field)"),
              flush=True)
        s.close()
        return
    else:
        print("form: other", flush=True)
        s.close()
        return
    r = ask(s, "<query xmlns='%s'><username>%s</username><password>%s</password></query>"
            % (NS_REGISTER, escape(user), escape(password)), "r1", "set", domain)
    line = outcome(r)
    if r.get("type") == "error":
        text = r.find(".//{urn:ietf:params:xml:ns:xmpp-stanzas}text")
        line += " " + (text.text if text is not None else "")
    print("register %s: %s" % (user, line.rstrip()), flush=True)
    s.close()


def unregister(host, port, jid, password):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    print("remove: %s" % outcome(ask(s, "<query xmlns='%s'><remove/></query>" % NS_REGISTER, "rm", "set",
                                     jid.split("@", 1)[1])), flush=True)
    end = "still open"
    try:
        el = s.read(5)
        while el is not None:
            if el.tag == q(NS_STREAMS, "error"):
                end = "ended " + " ".join(c.tag.split("}")[1] for c in el if not c.tag.endswith("}text"))
            el = s.read(5)
    except (EOFError, OSError):
        end = end if end.startswith("ended") else "ended"
    print("session: %s" % end, flush=True)
    s.close()


# The foreign servers: SASL PLAIN over direct TLS and a resource bind.
NS_STREAMS = "http://etherx.jabber.org/streams"
NS_SASL = "urn:ietf:params:xml:ns:xmpp-sasl"
NS_BIND = "urn:ietf:params:xml:ns:xmpp-bind"
NS_COMMANDS = "http://jabber.org/protocol/commands"
NS_PUSH = "urn:xmpp:push:0"


def legacy_login(host, port, jid, password, bind=True):
    """A stream on HOST:PORT (direct TLS) logged in as JID with SASL PLAIN
    (SCRAM-SHA-256, still SASL as RFC 6120 has it, where the server offers no PLAIN: our image),
    a resource bound (or not, to resume a session there)."""
    user, domain = jid.split("@", 1)
    s = stream(host, port, domain)
    offered = [m.text for m in s.expect(q(NS_STREAMS, "features")).iter(q(NS_SASL, "mechanism"))]
    if "PLAIN" in offered or "SCRAM-SHA-256" not in offered:
        s.write("<auth xmlns='%s' mechanism='PLAIN'>%s</auth>" % (NS_SASL, b64("\0%s\0%s" % (user, password))))
        el = s.read()
    else:   # a server that offers no PLAIN (our image): SCRAM-SHA-256, still SASL as RFC 6120 has it
        scram = Scram(user, password)
        s.write("<auth xmlns='%s' mechanism='SCRAM-SHA-256'>%s</auth>" % (NS_SASL, b64(scram.first)))
        el = s.read()
        if el is not None and el.tag == q(NS_SASL, "challenge"):
            s.write("<response xmlns='%s'>%s</response>"
                    % (NS_SASL, b64(scram.final(base64.b64decode(el.text or "").decode()))))
            el = s.read()
    if el is None or el.tag != q(NS_SASL, "success"):
        s.close()
        raise Refused("SASL: %s" % (None if el is None else ET.tostring(el).decode()))
    s.open()
    s.expect(q(NS_STREAMS, "features"))
    if not bind:
        return s
    bound = ask(s, "<bind xmlns='%s'><resource>test-%s</resource></bind>" % (NS_BIND, uuid.uuid4().hex[:8]),
                "bind", "set")
    if outcome(bound) != "result":
        raise RuntimeError("bind: %s" % outcome(bound))
    return s


def form_fields(x):
    """[(var, [values])] of a data form."""
    return [(f.get("var"), [v.text or "" for v in f.iter("{jabber:x:data}value")])
            for f in x.iter("{jabber:x:data}field")]


def deaf(host, port, jid, password, room, seconds):
    """A desktop with stream management that enters ROOM/NICK, takes its
    history and acknowledges nothing for SECONDS, busy as an app is with its
    catch-up."""
    s = legacy_login(host, port, jid, password)
    s.write("<enable xmlns='%s' resume='true'/>" % NS_SM)
    s.expect(q(NS_SM, "enabled"))
    s.write("<presence/><presence to=%s><x xmlns='http://jabber.org/protocol/muc'/></presence>" % quoteattr(room))
    end = time.time() + float(seconds)
    while time.time() < end:
        el = s.read(max(0.1, end - time.time()))
        if el is None or el.tag != q(NS_CLIENT, "message") or el.get("type") != "groupchat":
            continue
        old = el.find("{urn:xmpp:delay}delay") is not None
        if el.find(q(NS_CLIENT, "subject")) is not None and el.find(q(NS_CLIENT, "body")) is None:
            print("entered", flush=True)
        else:
            print("%s: %s" % ("history" if old else "line", el.get("id")), flush=True)
    s.close()
    print("left", flush=True)


def fenable(host, port, jid, password, push_jid, node, mode, *fields):
    """MODE: offline (the stream closed), hibernate (the socket dropped, no
    </stream>: the session waits to be resumed) or frozen:SECONDS (the
    socket kept open and nothing more read or written for SECONDS, as a
    phone's app frozen by its system leaves it: the server's writes are
    taken by the kernel, its <r/> never answered), or resumed:SECONDS (the
    socket dropped, the session resumed on a new one, that one frozen), or
    cut:ID (the client inactive, nothing acknowledged, and the socket
    dropped at the stanza with that id: it and those before it stay in the
    session's queue), stream management on for the last four."""
    s = legacy_login(host, port, jid, password)
    h = 0
    # roster=JID|NAME: a roster item set first (the summary's name), before
    # stream management counts anything
    for f in fields:
        if f.startswith("roster="):
            item, name = f.split("=", 1)[1].split("|", 1)
            ask(s, "<query xmlns='jabber:iq:roster'><item jid=%s name=%s/></query>" % (quoteattr(item), quoteattr(name)),
                "roster%d" % time.time_ns(), "set")
    frozen = float(mode.split(":", 1)[1]) if mode.startswith(("frozen:", "resumed:")) else None
    cut = mode.split(":", 1)[1] if mode.startswith("cut:") else None
    if mode == "hibernate" or frozen is not None or cut is not None:
        s.write("<enable xmlns='%s' resume='true'/>" % NS_SM)
        while True:
            el = s.read()
            if el is None or el.tag == q(NS_SM, "failed"):
                raise RuntimeError("stream management not enabled")
            if el.tag == q(NS_SM, "enabled"):
                previd = el.get("id")
                break
    # join=ROOM/NICK: a room joined before the enable (and kept through
    # the hibernation): not a field
    joins = [f.split("=", 1)[1] for f in fields if f.startswith("join=")]
    fields = [f for f in fields if not f.startswith("join=") and not f.startswith("roster=")]
    for room in joins:
        s.write("<presence to=%s><x xmlns='http://jabber.org/protocol/muc'><history maxstanzas='0'/></x></presence>"
                % quoteattr(room))
        while True:
            el = s.read()
            if el is None:
                raise RuntimeError("no answer to the join")
            if el.tag in (q(NS_CLIENT, "message"), q(NS_CLIENT, "presence"), q(NS_CLIENT, "iq")):
                h += 1
            if el.tag == q(NS_SM, "r"):
                s.write("<a xmlns='%s' h='%d'/>" % (NS_SM, h))
            if el.tag == q(NS_CLIENT, "presence") and el.get("from", "").lower() == room.lower():
                if el.get("type") == "error":
                    raise RuntimeError("the join was refused: %s" % ET.tostring(el).decode()[:300])
                break
    form = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(k), escape(v))
                   for k, v in (f.split("=", 1) for f in fields))
    s.write("<iq type='set' id='push'><enable xmlns='%s' jid=%s node=%s>"
            "<x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'>"
            "<value>http://jabber.org/protocol/pubsub#publish-options</value></field>%s</x></enable></iq>"
            % (NS_PUSH, quoteattr(push_jid), quoteattr(node), form))
    while True:
        el = s.read()
        if el is None:
            raise RuntimeError("no answer to the push enable")
        if el.tag in (q(NS_CLIENT, "message"), q(NS_CLIENT, "presence"), q(NS_CLIENT, "iq")):
            h += 1
        if el.tag == q(NS_SM, "r"):
            s.write("<a xmlns='%s' h='%d'/>" % (NS_SM, h))
        if el.tag == q(NS_CLIENT, "iq") and el.get("id") == "push":
            print("push: %s" % outcome(el), flush=True)
            break
    s.write("<presence/>")
    time.sleep(1)
    if mode == "hibernate":
        # everything read before the socket goes: with data unread the kernel sends a reset, Openfire takes a
        # reset for a stream error, and a session closed with an error is ended, not held
        while True:
            el = s.read(1)
            if el is None:
                break
            if el.tag in (q(NS_CLIENT, "message"), q(NS_CLIENT, "presence"), q(NS_CLIENT, "iq")):
                h += 1
            if el.tag == q(NS_SM, "r"):
                s.write("<a xmlns='%s' h='%d'/>" % (NS_SM, h))
        s.write("<a xmlns='%s' h='%d'/>" % (NS_SM, h))
        time.sleep(0.5)
        s.sock.close()      # no </stream>: the session waits to be resumed
    elif cut is not None:
        s.write("<a xmlns='%s' h='%d'/><inactive xmlns='urn:xmpp:csi:0'/>" % (NS_SM, h))
        print("frozen", flush=True)
        while True:
            el = s.read(120)
            if el is None:
                raise RuntimeError("the stanza %s did not come" % cut)
            if el.tag.startswith("{%s}" % NS_CLIENT):
                print("unacknowledged: %s" % el.tag.split("}")[1], flush=True)
            if el.get("id") == cut:
                break
        s.sock.close()
    elif frozen is not None:
        s.write("<a xmlns='%s' h='%d'/>" % (NS_SM, h))
        if mode.startswith("resumed:"):
            time.sleep(0.5)
            s.sock.close()
            s = legacy_login(host, port, jid, password, bind=False)
            s.write("<resume xmlns='%s' previd=%s h='%d'/>" % (NS_SM, quoteattr(previd), h))
            s.expect(q(NS_SM, "resumed"))
        print("frozen", flush=True)
        time.sleep(frozen)  # nothing read: the server's <r/> goes unanswered
        s.sock.close()
    else:
        s.close()
    print("left", flush=True)


# fsend's (and fmuc's) kinds: what a message carries.
OMEMO2 = ("<encrypted xmlns='urn:xmpp:omemo:2'><header sid='1'><keys jid='x@y'><key rid='2'>AAAA</key></keys></header>"
          "<payload>BBBB</payload></encrypted>")
FSEND_KINDS = {
    "message": "<body>hello from %(jid)s</body><request xmlns='urn:xmpp:receipts'/>",
    "receipt": "<received xmlns='urn:xmpp:receipts' id='m1'/>",
    "chatstate": "<composing xmlns='http://jabber.org/protocol/chatstates'/>",
    "marker": "<displayed xmlns='urn:xmpp:chat-markers:0' id='m1'/>",
    "correction": "<body>hello again</body><replace xmlns='urn:xmpp:message-correct:0' id='m1'/>",
    "reaction": "<reactions xmlns='urn:xmpp:reactions:0' id='m1'><reaction>+1</reaction></reactions>",
    "retraction": "<retract xmlns='urn:xmpp:message-retract:1' id='m1'/><body>/me retracted a message</body>",
    # OMEMO 2: a signal sealed in the envelope (no body), and a message (its fallback body)
    "omemo2": OMEMO2 + "<store xmlns='urn:xmpp:hints'/>",
    "omemo2body": OMEMO2 + "<body>I sent you an OMEMO encrypted message</body><store xmlns='urn:xmpp:hints'/>",
    "longid": "<body>hello from %(jid)s</body>",    # its id 4000 characters (fsend)
    "silent": "<body>psst</body><silent xmlns='https://ns.another.im/hints/0'/>",
    "propose": ("<propose xmlns='urn:xmpp:jingle-message:0' id='call-1'><description xmlns='urn:xmpp:jingle:apps:rtp:1' "
                "media='audio'/></propose><store xmlns='urn:xmpp:hints'/>"),
    "retract": "<retract xmlns='urn:xmpp:jingle-message:0' id='call-1'/><store xmlns='urn:xmpp:hints'/>",
}


def fmuc(host, port, jid, password, room, nick, *kinds_):
    """Joins ROOM as NICK and says KIND... there: groupchat, mention:NICK (a
    XEP-0372 reference to ROOM/NICK), chatstate, subject."""
    s = legacy_login(host, port, jid, password)
    s.write("<presence to=%s><x xmlns='http://jabber.org/protocol/muc'><history maxstanzas='0'/></x></presence>"
            % quoteattr(room + "/" + nick))
    while True:
        el = s.read()
        if el is None:
            raise RuntimeError("no answer to the join")
        if el.tag == q(NS_CLIENT, "presence") and el.get("from", "").lower() == (room + "/" + nick).lower():
            if el.get("type") == "error":
                raise RuntimeError("the join was refused: %s" % ET.tostring(el).decode()[:300])
            break
    # a new room is locked until configured: accept the default
    s.write("<iq type='set' to=%s id='cfg'><query xmlns='http://jabber.org/protocol/muc#owner'>"
            "<x xmlns='jabber:x:data' type='submit'/></query></iq>" % quoteattr(room))
    time.sleep(0.5)
    for kind in kinds_:
        id_ = quoteattr("g%d" % time.time_ns())
        if kind.startswith("mention:"):
            who = kind.split(":", 1)[1]
            body = "%s: look" % who
            inner = ("<body>%s</body><reference xmlns='urn:xmpp:reference:0' type='mention' begin='0' end='%d' "
                     "uri=%s/>" % (escape(body), len(who), quoteattr("xmpp:%s/%s" % (room, who))))
        else:
            inner = {"groupchat": "<body>chatter from %s</body>" % escape(nick),
                     "chatstate": "<active xmlns='http://jabber.org/protocol/chatstates'/>",
                     "subject": "<subject>topic</subject>"}[kind]
        s.write("<message to=%s type='groupchat' id=%s>%s</message>" % (quoteattr(room), id_, inner))
        time.sleep(0.2)
    time.sleep(1)
    s.close()
    print("said", flush=True)


def fread(host, port, jid, password, chat, how):
    """Another device of JID reads CHAT: a XEP-0333 <displayed/>, a XEP-0490
    read position, or a message written there."""
    s = legacy_login(host, port, jid, password)
    s.write("<presence/>")
    if how == "marker":
        s.write("<message to=%s type='chat' id='rd1'><displayed xmlns='urn:xmpp:chat-markers:0' id='m1'/></message>"
                % quoteattr(chat))
    elif how == "message":
        s.write("<message to=%s type='chat' id='rd1'><body>read you</body></message>" % quoteattr(chat))
    else:
        s.write("<iq type='set' id='mds'><pubsub xmlns='http://jabber.org/protocol/pubsub'>"
                "<publish node='urn:xmpp:mds:displayed:0'><item id=%s><displayed xmlns='urn:xmpp:mds:displayed:0'>"
                "<stanza-id xmlns='urn:xmpp:sid:0' id='x1' by=%s/></displayed></item></publish>"
                "<publish-options><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE' type='hidden'>"
                "<value>http://jabber.org/protocol/pubsub#publish-options</value></field>"
                "<field var='pubsub#persist_items'><value>true</value></field>"
                "<field var='pubsub#max_items'><value>max</value></field>"
                "<field var='pubsub#send_last_published_item'><value>never</value></field>"
                "<field var='pubsub#access_model'><value>whitelist</value></field></x></publish-options>"
                "</pubsub></iq>" % (quoteattr(chat), quoteattr(jid.split("/")[0])))
    time.sleep(1.5)
    s.close()
    print("read", flush=True)


def fsend(host, port, jid, password, to, *kinds_):
    s = legacy_login(host, port, jid, password)
    s.write("<presence/>")
    for kind in kinds_:
        id_ = quoteattr("f%d" % time.time_ns() + ("0" * 4000 if kind == "longid" else ""))
        inner = FSEND_KINDS[kind] % {"jid": escape(jid)}
        s.write("<message to=%s type='chat' id=%s>%s</message>" % (quoteattr(to), id_, inner))
    time.sleep(1)
    s.close()
    print("sent", flush=True)


NS_PUBSUB = "http://jabber.org/protocol/pubsub"
NS_UPLOAD = "urn:xmpp:http:upload:0"
NS_UPLOAD_DELETE = "urn:xmpp:http:upload:delete:0"   # proposed, xsf/xeps 1584
NS_STANZAS = "urn:ietf:params:xml:ns:xmpp-stanzas"


def compsend(host, port, name, secret, from_, to, xml):
    """The external component NAME (XEP-0114) sends one message, FROM TO, XML in it."""
    sock = socket.create_connection((host, port), timeout=30)
    sock.sendall(("<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' "
                  "xmlns:stream='http://etherx.jabber.org/streams' to=%s>" % quoteattr(name)).encode())
    parser = ET.XMLPullParser(events=("start", "end"))
    asked = False
    while True:
        data = sock.recv(65536)
        if not data:
            raise EOFError("stream closed by the server")
        parser.feed(data)
        events = list(parser.read_events())
        if not asked and events:
            asked = True
            digest = hashlib.sha1((events[0][1].get("id") + secret).encode()).hexdigest()
            sock.sendall(("<handshake>%s</handshake>" % digest).encode())
        if any(event == "end" and el.tag.endswith("handshake") for event, el in events):
            break
    sock.sendall(("<message type='chat' id='c%d' from=%s to=%s>%s</message></stream:stream>"
                  % (time.time_ns(), quoteattr(from_), quoteattr(to), xml)).encode())
    time.sleep(1)
    sock.close()
    print("sent", flush=True)


def put_slowly(url, base, headers, size, seconds):
    """PUT of SIZE bytes to URL's path at BASE over SECONDS: the status."""
    import http.client, urllib.parse
    u, b = urllib.parse.urlsplit(url), urllib.parse.urlsplit(base)
    c = http.client.HTTPConnection(b.hostname, b.port, timeout=120)
    c.putrequest("PUT", u.path + ("?" + u.query if u.query else ""), skip_host=True, skip_accept_encoding=True)
    for name, value in {"Host": u.netloc, "Content-Type": "application/octet-stream", "Content-Length": str(size), **headers}.items():
        c.putheader(name, value)
    c.endheaders()
    sent, begun = 0, time.monotonic()
    while sent < size:
        due = size if not seconds else min(size, int(size * (time.monotonic() - begun) / seconds) + 1)
        try:
            while sent < due:
                n = min(due - sent, 65536)
                c.sock.sendall(bytes(n))
                sent += n
        except OSError:   # refused before all of it was sent
            break
        if sent < size:
            time.sleep(1)
    try:
        status = c.getresponse().status
    except (OSError, http.client.HTTPException):
        status = 0
    c.close()
    return status


def slots_through(write, read, sender, service, base, items):
    """Each of ITEMS in turn, on a stream that WRITEs a stanza and READs one:
    `SIZE` a slot and its file, `SIZE?` a slot alone, `SIZE~S` its file sent
    over S seconds, `N*...` N slots asked at once and then their files. A line
    each: `SIZE: put 201`, `SIZE: slot`, or `SIZE: error <condition> <type>
    (<text>)`."""
    for n, item in enumerate(items):
        m = re.fullmatch(r"(?:(\d+)\*)?(\d+)(\?|~(\d+))?", item)
        size, ids = m.group(2), ["up%d-%d" % (n, i) for i in range(int(m.group(1) or 1))]
        write("".join("<iq type='get' id='%s'%s to=%s><request xmlns='%s' filename='a.bin' size='%s' content-type='application/octet-stream'/></iq>"
                      % (i, sender, quoteattr(service), NS_UPLOAD, size) for i in ids))
        answers = []
        while len(answers) < len(ids):
            el = read()
            if el is None:
                raise RuntimeError("no answer to %s" % item)
            if el.tag.endswith("}iq") and el.get("id") in ids:
                answers.append(el)
        for el in answers:
            sl = el.find("{%s}slot" % NS_UPLOAD)
            if sl is None:
                text = next((t.text for t in el.iter("{%s}text" % NS_STANZAS)), "")
                print("%s: %s (%s)" % (size, condition(el), text), flush=True)
            elif m.group(3) == "?":
                print("%s: slot" % size, flush=True)
            else:
                headers = {h.get("name"): h.text for h in sl.iter("{%s}header" % NS_UPLOAD)}
                print("%s: put %d" % (size, put_slowly(sl.find("{%s}put" % NS_UPLOAD).get("url"), base, headers, int(size),
                                                      int(m.group(4) or 0))), flush=True)


def slots(host, port, jid, password, service, base, *items):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    slots_through(s.write, s.read, "", service, base, items)
    s.close()


def delfile(host, port, jid, password, other, other_password, service, base, size):
    """JID sends a file of SIZE; OTHER asks SERVICE to delete it by its URL,
    then JID does from another client, twice, and at once asks for a slot of
    that size again."""
    import http.client, urllib.parse
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    info = ask(s, "<query xmlns='%s'/>" % NS_DISCO_INFO, "i1", "get", service)
    print("announced: %s" % ("yes" if any(f.get("var") == NS_UPLOAD_DELETE for f in info.iter("{%s}feature" % NS_DISCO_INFO)) else "no"), flush=True)
    request = "<request xmlns='%s' filename='a b.bin' size='%s' content-type='application/octet-stream'/>" % (NS_UPLOAD, size)
    r = ask(s, request, "u1", "get", service)
    sl = r.find("{%s}slot" % NS_UPLOAD)
    if sl is None:
        print("slot: %s" % condition(r), flush=True)
        return
    headers = {h.get("name"): h.text for h in sl.iter("{%s}header" % NS_UPLOAD)}
    get = sl.find("{%s}get" % NS_UPLOAD).get("url")
    put, second = sl.find("{%s}put" % NS_UPLOAD).get("url"), None
    if headers:
        # a slot that is a token (Prosody's) begins a second upload on another connection, which stays open
        u, b = urllib.parse.urlsplit(put), urllib.parse.urlsplit(base)
        second = socket.create_connection((b.hostname, b.port), timeout=30)
        second.sendall(("PUT %s HTTP/1.1\r\nHost: %s\r\nContent-Length: %s\r\n%s\r\n" % (
            u.path, u.netloc, size, "".join("%s: %s\r\n" % h for h in headers.items()))).encode() + bytes(min(int(size) - 1, 1000)))
        time.sleep(1)
    print("put: %d" % put_slowly(put, base, headers, int(size), 0), flush=True)

    def status():
        u, b = urllib.parse.urlsplit(get), urllib.parse.urlsplit(base)
        c = http.client.HTTPConnection(b.hostname, b.port, timeout=30)
        c.request("GET", u.path, headers={"Host": u.netloc})
        return c.getresponse().status

    def delete(stream):
        return condition(ask(stream, "<delete xmlns='%s' url=%s/>" % (NS_UPLOAD_DELETE, quoteattr(get)), "d%d" % time.time_ns(), "set", service))
    o, _ = sasl2_password(host, port, other, other_password, str(uuid.uuid4()))
    print("by another: %s" % delete(o), flush=True)
    print("get: %d" % status(), flush=True)
    t, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    print("by its uploader: %s" % delete(t), flush=True)
    print("a slot again: %s" % ("yes" if ask(t, request, "u2", "get", service).get("type") == "result" else "no"), flush=True)
    print("get after: %s" % ("gone" if status() in (404, 410) else "there"), flush=True)
    print("once more: %s" % delete(t), flush=True)
    # the same PUT again: a server whose slot is a token must not take it for a file that is nobody's,
    # also when the second upload has broken off meanwhile
    if second:
        second.close()
        time.sleep(1)
    again = put_slowly(put, base, headers, int(size), 0)
    print("the same upload again: %s" % ("TAKEN" if again == 201 else "refused"), flush=True)
    print("get then: %s" % ("gone" if status() in (404, 410) else "there"), flush=True)
    for x in (s, o, t):
        x.close()


def compslots(host, port, name, secret, from_, service, base, *items):
    """As slots, by the external component NAME, from an address of its own."""
    sock = socket.create_connection((host, port), timeout=30)
    sock.sendall(("<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' "
                  "xmlns:stream='http://etherx.jabber.org/streams' to=%s>" % quoteattr(name)).encode())
    parser, depth, done = ET.XMLPullParser(events=("start", "end")), [0, None], []

    def read():
        while not done:
            data = sock.recv(65536)
            if not data:
                raise EOFError("stream closed by the server")
            parser.feed(data)
            for event, el in parser.read_events():
                depth[0] += 1 if event == "start" else -1
                if event == "start" and depth[0] == 1:
                    depth[1] = el.get("id")
                    digest = hashlib.sha1((depth[1] + secret).encode()).hexdigest()
                    sock.sendall(("<handshake>%s</handshake>" % digest).encode())
                elif event == "end" and depth[0] == 1:
                    done.append(el)
        return done.pop(0)
    while not read().tag.endswith("handshake"):
        pass
    slots_through(lambda x: sock.sendall(x.encode()), read, " from=%s" % quoteattr(from_), service, base, items)
    sock.close()


def condition(iq):
    """`result`, or `error <condition> <type>`."""
    if iq.get("type") == "result":
        return "result"
    err = next(c for c in iq if c.tag.endswith("}error"))
    conds = [c.tag.split("}")[1] for c in err if c.tag.startswith("{%s}" % NS_STANZAS) and not c.tag.endswith("}text")]
    return "error %s %s" % (" ".join(conds), err.get("type"))


def publish_item(s, node, item_id, size, id_, max_items="max"):
    """A publish of SIZE bytes of payload (as serialised) into NODE, asking
    pubsub#max_items MAX_ITEMS."""
    head = "<data xmlns='urn:test:quota'>"
    tail = "</data>"
    payload = head + "A" * (size - len(head) - len(tail)) + tail
    opts = ("<publish-options><x xmlns='jabber:x:data' type='submit'>"
            "<field var='FORM_TYPE' type='hidden'><value>http://jabber.org/protocol/pubsub#publish-options</value></field>"
            "<field var='pubsub#max_items'><value>%s</value></field></x></publish-options>" % max_items)
    return ask(s, "<pubsub xmlns='%s'><publish node=%s><item id=%s>%s</item></publish>%s</pubsub>"
               % (NS_PUBSUB, quoteattr(node), quoteattr(item_id), payload, opts), id_, "set")


def pepquota(host, port, jid, password, limit=10485760, pause=0):
    """PAUSE seconds before each publish near the limit, for a server that answers one before it has stored it."""
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    node, size, n = "urn:test:quota", 200000, 0
    say = lambda what, iq: print("%s: %s" % (what, condition(iq)), flush=True)
    while n <= 100:
        r = publish_item(s, node, "i%d" % n, size, "p%d" % n)
        if condition(r) != "result":
            break
        n += 1
    print("accepted: %d of %d bytes" % (n, size), flush=True)
    say("the next", r)
    def publish(*args):
        time.sleep(float(pause))
        return publish_item(s, *args)
    say("filled to the limit", publish(node, "fill", limit - n * size, "f1"))
    say("one item more", publish(node, "over", 40, "f2"))
    for i in (0, n - 1):
        got = ask(s, "<pubsub xmlns='%s'><items node=%s><item id='i%d'/></items></pubsub>" % (NS_PUBSUB, quoteattr(node), i),
                  "g%d" % i)
        items = list(got.iter("{%s}item" % NS_PUBSUB))
        data = items[0].find("{urn:test:quota}data") if items else None
        print("item i%d readable: %s" % (i, "yes" if data is not None and len(data.text) > 0 else condition(got)), flush=True)
    say("a replace with one byte more", publish(node, "i0", size + 1, "r1"))
    say("a replace with less", publish(node, "i0", size - 100, "r2"))
    say("back to the limit", publish(node, "i0", size, "r3"))
    say("retract", ask(s, "<pubsub xmlns='%s'><retract node=%s><item id='i1'/></retract></pubsub>"
                       % (NS_PUBSUB, quoteattr(node)), "x1", "set"))
    say("a new item in its room", publish(node, "j1", size, "n1"))
    say("and one more", publish(node, "j2", size, "n2"))
    # a node of one item (the avatar's way): a new id evicts the old
    say("retract for room", ask(s, "<pubsub xmlns='%s'><retract node=%s><item id='j1'/></retract></pubsub>"
                                % (NS_PUBSUB, quoteattr(node)), "x2", "set"))
    av = "urn:test:quota:one"
    say("one-item node, first", publish(av, "a1", 150000, "o1", "1"))
    say("one-item node, a new id in its place", publish(av, "a2", 150000, "o2", "1"))
    say("one-item node, a bigger one", publish(av, "a3", 200001, "o3", "1"))
    s.close()


NS_MAM2 = "urn:xmpp:mam:2"
NS_RSM = "http://jabber.org/protocol/rsm"


def mamfill(host, port, jid, password, to, count, size):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    for i in range(int(count)):
        head = "m%d:" % i
        s.write("<message to=%s type='chat' id='f%d'><body>%s</body></message>"
                % (quoteattr(to), i, head + "a" * (int(size) - len(head))))
    ask(s, "<ping xmlns='urn:xmpp:ping'/>", "ping1", "get", jid.split("@", 1)[1])
    s.close()
    print("sent %s" % count, flush=True)


def keep(host, port, jid, password):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    photo = base64.b64encode(os.urandom(15000)).decode()
    print("vcard: %s" % condition(ask(s, "<vCard xmlns='vcard-temp'><FN>kept</FN><PHOTO><TYPE>image/png</TYPE>"
                                         "<BINVAL>%s</BINVAL></PHOTO></vCard>" % photo, "v1", "set")), flush=True)
    print("pep: %s" % condition(publish_item(s, "urn:test:keep", "k1", 30000, "k1")), flush=True)
    s.close()


def held(host, port, jid, password):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    v = ask(s, "<vCard xmlns='vcard-temp'/>", "v2")
    binval = v.find("{vcard-temp}vCard/{vcard-temp}PHOTO/{vcard-temp}BINVAL")
    print("vcard photo: %d" % (len(binval.text) if binval is not None and binval.text else 0), flush=True)
    got = ask(s, "<pubsub xmlns='%s'><items node='urn:test:keep'><item id='k1'/></items></pubsub>" % NS_PUBSUB, "g1")
    print("pep k1: %s" % ("yes" if list(got.iter("{%s}item" % NS_PUBSUB)) else "no"), flush=True)
    bodies, after = [], None
    while True:
        rsm = "<max>100</max>" + ("<after>%s</after>" % after if after else "")
        qid = "q%d" % len(bodies)
        s.write("<iq type='set' id='%s'><query xmlns='%s' queryid='%s'><set xmlns='%s'>%s</set></query></iq>"
                % (qid, NS_MAM2, qid, NS_RSM, rsm))
        while True:
            el = s.read()
            if el is None:
                raise RuntimeError("no answer to the archive's query")
            if el.tag == q(NS_CLIENT, "message"):
                b = el.find("{%s}result/{urn:xmpp:forward:0}forwarded/{%s}message/{%s}body"
                            % (NS_MAM2, NS_CLIENT, NS_CLIENT))
                if b is not None:
                    bodies.append(b.text.split(":", 1)[0])
            elif el.tag == q(NS_CLIENT, "iq") and el.get("id") == qid:
                break
        fin = el.find("{%s}fin" % NS_MAM2)
        last = fin.find("{%s}set/{%s}last" % (NS_RSM, NS_RSM)) if fin is not None else None
        if fin is None or fin.get("complete") == "true" or last is None:
            break
        after = last.text
    print("mam: %d first %s last %s" % (len(bodies), bodies[0] if bodies else "-", bodies[-1] if bodies else "-"),
          flush=True)
    s.close()


def publish1(host, port, jid, password, node, size):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    print("publish: %s" % condition(publish_item(s, node, "one", int(size), "p1")), flush=True)
    s.close()


def upload(host, port, jid, password, service, *bases):
    import urllib.request, urllib.error, urllib.parse
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    data = os.urandom(4096)
    r = ask(s, "<request xmlns='%s' filename='a file.bin' size='%d' content-type='application/octet-stream'/>"
            % (NS_UPLOAD, len(data)), "u1", "get", service)
    s.close()
    sl = r.find("{%s}slot" % NS_UPLOAD)
    if sl is None:
        print("slot: %s" % condition(r), flush=True)
        return
    put, get = sl.find("{%s}put" % NS_UPLOAD).get("url"), sl.find("{%s}get" % NS_UPLOAD).get("url")
    # what the PUT must carry (Prosody's Authorization)
    headers = {h.get("name"): h.text for h in sl.iter("{%s}header" % NS_UPLOAD)}
    print("put %s" % put, flush=True)
    print("get %s" % get, flush=True)
    ctx = ssl.create_default_context()
    ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE

    def call(method, base, url, body=None):
        u = urllib.parse.urlsplit(url)
        req = urllib.request.Request(base.rstrip("/") + u.path + ("?" + u.query if u.query else ""),
                                     data=body, method=method)
        # the URL's own host, as the TLS proxy passes it: mod_http_upload
        # finds the slot's service by the Host header and the path
        req.add_header("Host", u.netloc)
        if body is not None:
            req.add_header("Content-Type", "application/octet-stream")
            for name, value in headers.items():
                req.add_header(name, value)
        try:
            with urllib.request.urlopen(req, timeout=30, context=ctx) as a:
                return a.status, a.read(), a.headers
        except urllib.error.HTTPError as e:
            return e.code, b"", e.headers

    print("put wrong size: %d" % call("PUT", bases[0], put, data + b"x")[0], flush=True)
    print("put: %d" % call("PUT", bases[0], put, data)[0], flush=True)
    for base in bases:
        st, body, _ = call("GET", base, get)
        print("get through %s: %d %s" % (base, st, "same" if body == data else "different"), flush=True)
    _, _, h = call("OPTIONS", bases[0], put)
    print("cors: %s" % (h.get("Access-Control-Allow-Origin") if h else None), flush=True)


NS_CAPS = "http://jabber.org/protocol/caps"
NS_PUBSUB_EVENT = "http://jabber.org/protocol/pubsub#event"


def peplast(host, port, domain):
    pw = lambda u: "secret-" + u
    node, open_node = "urn:test:pep", "urn:test:pep:open"
    feats = sorted([NS_DISCO_INFO, node + "+notify"])
    ident = ("client", "pc", "", "peplast")
    ver = base64.b64encode(hashlib.sha1(("%s/%s/%s/%s<" % ident + "".join(f + "<" for f in feats)).encode())
                           .digest()).decode()
    caps_node = "https://test.example/peplast"
    caps = "<c xmlns='%s' hash='sha-1' node='%s' ver='%s'/>" % (NS_CAPS, caps_node, ver)

    def pump(st, seconds, want=None):
        """Answers disco#info for the caps; returns the first message with
        items of node WANT (or None after SECONDS)."""
        deadline = time.time() + seconds
        while time.time() < deadline:
            el = st.read(max(0.1, deadline - time.time()))
            if el is None:
                continue
            if el.tag == q(NS_CLIENT, "iq") and el.get("type") == "get" \
                    and el.find(q(NS_DISCO_INFO, "query")) is not None:
                qn = el.find(q(NS_DISCO_INFO, "query")).get("node", "")
                st.write("<iq type='result' id=%s to=%s><query xmlns='%s' node=%s>"
                         "<identity category='%s' type='%s' name='%s'/>%s</query></iq>"
                         % (quoteattr(el.get("id", "")), quoteattr(el.get("from", "")), NS_DISCO_INFO,
                            quoteattr(qn), ident[0], ident[1], ident[3],
                            "".join("<feature var=%s/>" % quoteattr(f) for f in feats)))
            elif el.tag == q(NS_CLIENT, "message") and want:
                items = el.find("{%s}event/{%s}items" % (NS_PUBSUB_EVENT, NS_PUBSUB_EVENT))
                if items is not None and items.get("node") == want:
                    return el
        return None

    say = lambda what, iq: print("%s: %s" % (what, condition(iq)), flush=True)
    dora, _ = sasl2_password(host, port, "dora@" + domain, pw("dora"), str(uuid.uuid4()))
    dora.write("<presence/>")
    say("dora publishes", ask(dora, "<pubsub xmlns='%s'><publish node='%s'><item id='current'>"
                                    "<x xmlns='%s'>dora-1</x></item></publish></pubsub>" % (NS_PUBSUB, node, node),
                              "d1", "set"))
    say("dora publishes to an open node", ask(dora, (
        "<pubsub xmlns='%s'><publish node='%s'><item id='current'><x xmlns='%s'>open-1</x></item></publish>"
        "<publish-options><x xmlns='jabber:x:data' type='submit'>"
        "<field var='FORM_TYPE' type='hidden'><value>http://jabber.org/protocol/pubsub#publish-options</value></field>"
        "<field var='pubsub#access_model'><value>open</value></field></x></publish-options></pubsub>")
        % (NS_PUBSUB, open_node, open_node), "d2", "set"))
    # eli once, so that the server knows her caps' features
    eli, _ = sasl2_password(host, port, "eli@" + domain, pw("eli"), str(uuid.uuid4()))
    eli.write("<presence>%s</presence>" % caps)
    pump(eli, 3)
    eli.close()
    time.sleep(1)
    # and again: dora's last item, as eli comes online
    eli, _ = sasl2_password(host, port, "eli@" + domain, pw("eli"), str(uuid.uuid4()))
    eli.write("<presence>%s</presence>" % caps)
    got = pump(eli, 8, node)
    print("eli gets dora's last item as she comes online: %s" % (
        "yes from %s" % got.get("from") if got is not None else "no"), flush=True)
    eli.close()
    # fay: an explicit subscription, no roster
    fay, _ = sasl2_password(host, port, "fay@" + domain, pw("fay"), str(uuid.uuid4()))
    say("fay subscribes to dora's open node", ask(fay, "<pubsub xmlns='%s'><subscribe node='%s' jid='fay@%s'/></pubsub>"
                                                  % (NS_PUBSUB, open_node, domain), "f1", "set", "dora@" + domain))
    fay.close()
    time.sleep(1)
    fay, _ = sasl2_password(host, port, "fay@" + domain, pw("fay"), str(uuid.uuid4()))
    fay.write("<presence/>")
    got = pump(fay, 8, open_node)
    print("fay gets the open node's last item as she comes online: %s" % (
        "yes from %s" % got.get("from") if got is not None else "no"), flush=True)
    fay.close()
    dora.close()


def capslost(host, port, jid, password):
    """A client of a version the server has not met (XEP-0115): the first of it
    signs in and gets the last item of a node it wants; of another version, the
    line is lost before it answers what it can do, with stream management
    (XEP-0198) and without, and it signs in again as the same device. A line
    each: whether it was asked, and what it got."""
    node = "urn:test:caps:" + uuid.uuid4().hex
    writer, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    writer.write("<presence/>")
    count = [0]

    def publish():
        count[0] += 1
        ask(writer, "<pubsub xmlns='%s'><publish node='%s'><item id='i%d'><x xmlns='%s'/></item></publish></pubsub>"
            % (NS_PUBSUB, node, count[0], node), "w%d" % count[0], "set")
        return "i%d" % count[0]

    def sign_in(agent, feats, extra=""):
        s, _ = sasl2_password(host, port, jid, password, agent, bind_extra=extra)
        ver = b64(hashlib.sha1("".join(["client/pc//caps<"] + [f + "<" for f in feats]).encode()).digest())
        s.write("<presence><c xmlns='%s' hash='sha-1' node='https://test.example/caps' ver='%s'/></presence>" % (NS_CAPS, ver))
        return s

    def pump(s, feats, seconds, want):
        """Answers the question; (asked, whether item WANT came), at most SECONDS."""
        asked, end = False, time.time() + seconds
        while time.time() < end:
            el = s.read(max(0.1, end - time.time()))
            if el is None:
                break
            query = el.find(q(NS_DISCO_INFO, "query"))
            if el.tag == q(NS_CLIENT, "iq") and el.get("type") == "get" and query is not None:
                asked = True
                s.write("<iq type='result' id=%s to=%s><query xmlns='%s' node=%s><identity category='client' type='pc' name='caps'/>%s</query></iq>"
                        % (quoteattr(el.get("id")), quoteattr(el.get("from")), NS_DISCO_INFO, quoteattr(query.get("node", "")),
                           "".join("<feature var=%s/>" % quoteattr(f) for f in feats)))
            elif any(i.get("id") == want for i in el.iter("{%s}item" % NS_PUBSUB_EVENT)):
                return asked, True
        return asked, False

    said = lambda what, got: print("%s: asked %s, item %s" % (what, *("yes" if x else "no" for x in got)), flush=True)
    kept = publish()
    feats = sorted([NS_DISCO_INFO, node + "+notify"])
    s = sign_in(str(uuid.uuid4()), feats)
    said("the first of a version, an item from before", pump(s, feats, 8, kept))
    s.close()
    for what, extra in (("", ""), (" with stream management", "<enable xmlns='%s' resume='true'/>" % NS_SM)):
        agent = str(uuid.uuid4())
        feats = sorted([NS_DISCO_INFO, node + "+notify", "urn:test:" + agent])
        s = sign_in(agent, feats, extra)
        while (el := s.read()) is not None and el.find(q(NS_DISCO_INFO, "query")) is None:
            pass    # until the question: nothing is lost with the line but the answer
        s.sock.shutdown(socket.SHUT_RDWR)
        s.sock.close()
        s = sign_in(agent, feats, extra)
        asked, _ = pump(s, feats, 3, "none")
        said("its line lost%s, and there again" % what, (asked, pump(s, feats, 8, publish())[1]))
        s.close()
    writer.close()


# The cluster's checks (tests/cluster.sh): sessions of one test on several
# nodes at once, HOST being a node's address.

def await_el(c, pred, seconds=10):
    """The first element of Session C's stream PRED holds for, kept or
    arriving within SECONDS; None if none."""
    deadline = time.time() + seconds
    while True:
        for el in c.events:
            if pred(el):
                c.events.remove(el)
                return el
        left = deadline - time.time()
        if left <= 0:
            return None
        el = c.s.read(left)
        if el is not None:
            c.events.append(el)


def with_body(text):
    return lambda el: el.tag == q(NS_CLIENT, "message") and el.findtext(q(NS_CLIENT, "body")) == text


def carbon_of(text):
    def pred(el):
        m = el.find("%s/%s/%s" % (q(NS_CARBONS, "sent"), q(NS_FORWARD, "forwarded"), q(NS_CLIENT, "message")))
        return m is not None and m.findtext(q(NS_CLIENT, "body")) == text
    return pred


def yes(x):
    return "yes" if x is not None else "no"


def mam_bodies(c, to, form="", page=None, ids=None, most=50):
    """The bodies of an archive's query (TO's, FORM's fields), paged by
    PAGE results when given, MOST pages and one more: (bodies, pages). IDS, a
    list, gets the archive's id of each."""
    bodies, after, pages = [], None, 0
    while True:
        rsm = ("<set xmlns='%s'><max>%d</max>%s</set>" % (NS_RSM, page, "<after>%s</after>" % after if after else "")
               if page else "")
        c.events.clear()
        r = c.ask("<query xmlns='%s' queryid='q%d'><x xmlns='jabber:x:data' type='submit'>"
                  "<field var='FORM_TYPE' type='hidden'><value>%s</value></field>%s</x>%s</query>"
                  % (NS_MAM, pages, NS_MAM, form, rsm), "set", to)
        pages += 1
        for el in c.events:
            m = el.find("%s/%s/%s" % (q(NS_MAM, "result"), q(NS_FORWARD, "forwarded"), q(NS_CLIENT, "message")))
            if m is not None and m.findtext(q(NS_CLIENT, "body")):
                bodies.append(m.findtext(q(NS_CLIENT, "body")))
                if ids is not None:
                    ids.append(el.find(q(NS_MAM, "result")).get("id"))
        fin = r.find(q(NS_MAM, "fin"))
        if not page or fin is None or fin.get("complete") == "true" or pages > most:
            return bodies, pages
        after = fin.findtext("%s/%s" % (q(NS_RSM, "set"), q(NS_RSM, "last")))
        if not after:
            return bodies, pages


def xchat(port, alice, alice_pw, bob, bob_pw, host_a, host_b, host_c):
    """alice on HOST_A and on HOST_C (carbons on), bob on HOST_B: a message
    each way, the carbon, and alice's archive paged through HOST_B."""
    a1, a2 = Session(host_a, port, alice, alice_pw), Session(host_c, port, alice, alice_pw)
    b = Session(host_b, port, bob, bob_pw)
    for c in (a1, a2, b):
        c.s.write("<presence/>")
        c.ask("<ping xmlns='urn:xmpp:ping'/>")
    time.sleep(1)   # Openfire keeps a message that comes with the presence for the next login
    a2.ask("<enable xmlns='%s'/>" % NS_CARBONS, "set", alice)
    tag = uuid.uuid4().hex[:8]
    a1.s.write("<message to=%s type='chat' id='x1'><body>a2b %s</body></message>" % (quoteattr(bob), tag))
    print("bob (%s) got alice's (%s) message: %s" % (host_b, host_a, yes(await_el(b, with_body("a2b " + tag)))), flush=True)
    print("alice's device on %s got its carbon: %s" % (host_c, yes(await_el(a2, carbon_of("a2b " + tag)))), flush=True)
    b.s.write("<message to=%s type='chat' id='x2'><body>b2a %s</body></message>" % (quoteattr(alice), tag))
    print("alice (%s) got bob's message: %s" % (host_a, yes(await_el(a1, with_body("b2a " + tag)))), flush=True)
    print("alice (%s) got bob's message: %s" % (host_c, yes(await_el(a2, with_body("b2a " + tag)))), flush=True)
    for c in (a1, a2, b):
        c.s.close()
    time.sleep(1)
    m = Session(host_b, port, alice, alice_pw)
    bodies, pages = mam_bodies(m, alice, "<field var='with'><value>%s</value></field>" % escape(bob), page=1)
    ours = " ".join(x.split()[0] for x in bodies if x.endswith(tag))
    print("alice's archive with bob through %s: %s in %d pages" % (host_b, ours or "none", pages), flush=True)
    m.s.close()


def xmuc(port, room_jid, owner, owner_pw, host_o, u2, pw2, host_2, u3, pw3, host_3):
    """A room made by OWNER through HOST_O; U2 on HOST_2 and U3 on HOST_3
    join it and see each other's presence and messages."""
    o, s2, s3 = Session(host_o, port, owner, owner_pw), Session(host_2, port, u2, pw2), Session(host_3, port, u3, pw3)
    self_presence = join(o.s, room_jid, "owner")
    if any(st.get("code") == "201" for st in self_presence.iter("{%s#user}status" % NS_MUC)):
        print("room made: %s" % outcome(o.ask("<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'/></query>"
                                               % NS_MUC, "set", room_jid)), flush=True)
    join(s2.s, room_jid, "two")
    join(s3.s, room_jid, "three")
    occupant = lambda nick: lambda el: el.tag == q(NS_CLIENT, "presence") and el.get("from") == room_jid + "/" + nick
    print("two (%s) sees three's (%s) presence: %s" % (host_2, host_3, yes(await_el(s2, occupant("three")))), flush=True)
    print("owner (%s) sees three's presence: %s" % (host_o, yes(await_el(o, occupant("three")))), flush=True)
    tag = uuid.uuid4().hex[:8]

    def say(c, body):
        c.s.write("<message to=%s type='groupchat' id=%s><body>%s</body></message>"
                  % (quoteattr(room_jid), quoteattr(body.split()[0]), escape(body)))
    say(s2, "m2 " + tag)
    print("three gets two's message: %s" % yes(await_el(s3, with_body("m2 " + tag))), flush=True)
    print("owner gets two's message: %s" % yes(await_el(o, with_body("m2 " + tag))), flush=True)
    say(s3, "m3 " + tag)
    print("two gets three's message: %s" % yes(await_el(s2, with_body("m3 " + tag))), flush=True)
    for c in (o, s2, s3):
        c.s.close()
    print("tag %s" % tag, flush=True)


def mucafter(port, room_jid, tag, u2, pw2, host_2, u3, pw3, host_3):
    """The room of xmuc's TAG again, its node gone: its archive through
    HOST_2, U2 and U3 back in it through HOST_2 and HOST_3, a message across."""
    s2 = Session(host_2, port, u2, pw2)
    bodies, _ = mam_bodies(s2, room_jid)
    ours = " ".join(x.split()[0] for x in bodies if x.endswith(tag))
    print("the room's archive through %s: %s" % (host_2, ours or "none"), flush=True)
    join(s2.s, room_jid, "two")
    s3 = Session(host_3, port, u3, pw3)
    join(s3.s, room_jid, "three")
    s2.s.write("<message to=%s type='groupchat' id='m5'><body>m5 %s</body></message>" % (quoteattr(room_jid), tag))
    print("three (%s) gets two's (%s) message: %s" % (host_3, host_2, yes(await_el(s3, with_body("m5 " + tag)))),
          flush=True)
    for c in (s2, s3):
        c.s.close()


def hold(host, port, jid, password, seconds, *stanzas):
    """A session that sends STANZA... after its presence, prints `ready`,
    answers pings for SECONDS and closes its stream (`closed`). A STANZA
    of +N waits N seconds there (`ready` is printed before the first
    wait; `sent` after each stanza after it)."""
    c = Session(host, port, jid, password)
    c.s.write("<presence/>")

    def pings(until):
        while time.time() < until:
            el = c.s.read(max(0.1, until - time.time()))
            if el is not None and el.tag == q(NS_CLIENT, "iq") and el.get("type") == "get" \
                    and el.find(q(NS_PING, "ping")) is not None:
                c.s.write("<iq type='result' id=%s to=%s/>" % (quoteattr(el.get("id")), quoteattr(el.get("from"))))
    deadline = time.time() + float(seconds)
    ready = False
    for stanza in stanzas:
        if re.fullmatch(r"\+[0-9.]+", stanza):
            if not ready:
                print("ready", flush=True)
                ready = True
            pings(time.time() + float(stanza[1:]))
        else:
            c.s.write(stanza)
            if ready:
                print("sent", flush=True)
    if not ready:
        print("ready", flush=True)
    pings(deadline)
    c.s.close()
    print("closed", flush=True)


def https(url, form=None):
    """GET URL (POST FORM, a dict, when given), its certificate unchecked:
    (status, body)."""
    import urllib.error, urllib.parse, urllib.request
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    data = urllib.parse.urlencode(form).encode() if form is not None else None
    try:
        with urllib.request.urlopen(url, data=data, context=ctx, timeout=30) as r:
            return r.status, r.read().decode(errors="replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode(errors="replace")


def page_pow(body):
    """The proof of work of a captcha page (ejabberd_captcha:build_pow_html/2)
    solved: (the challenge's id field or None, the counter), or None."""
    import html
    attr = lambda n: re.search(r"""%s=["']([^"']*)["']""" % n, body)
    prefix, label = attr("data-prefix"), attr("data-label")
    if not prefix or not label:
        return None
    prefix, label = html.unescape(prefix.group(1)), label.group(1)
    n = 0
    while not hashlib.sha256(("%s%d" % (prefix, n)).encode()).hexdigest().endswith(label):
        n += 1
    m = re.search(r"""<input[^>]*name=["']id["'][^>]*>""", body)
    m = m and re.search(r"""value=["']([^"']*)["']""", m.group(0))
    return (html.unescape(m.group(1)) if m else None), str(n)


def page_text(body):
    return re.sub(r"\s+", " ", re.sub(r"<[^>]*>", " ", body)).strip()


def xwebroom(host, port, owner, owner_password, joiner, joiner_password, room_jid):
    """A captcha_protected room made through HOST, JOINER's join there
    challenged: `challenge: ID`, then a line on stdin, `PAGE ANSWER` (two
    https://node:port bases), and the challenge's page through PAGE, its
    proof of work answered through ANSWER (the counter the page's script
    would send): `page through PAGE: STATUS pow=yes|no`, `answer through
    ANSWER: STATUS TEXT`, then `joined: yes` or `join error: ...`."""
    o = captcha_room(host, port, owner, owner_password, room_jid)
    s, _ = sasl2_password(host, port, joiner, joiner_password, str(uuid.uuid4()))
    s.write("<presence to=%s><x xmlns='%s'/></presence>" % (quoteattr(room_jid + "/joiner"), NS_MUC))
    deadline = time.time() + 100
    result = "join error: none within 100 s"
    while time.time() < deadline:
        el = s.read(max(1, deadline - time.time()))
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "message") and next(el.iter("{jabber:x:data}x"), None) is not None:
            m = re.search(r"/captcha/([A-Za-z0-9]+)", el.findtext(q(NS_CLIENT, "body")) or "")
            if not m:
                result = "join error: a challenge without a page"
                break
            cid = m.group(1)
            print("challenge: %s" % cid, flush=True)
            page, answer = sys.stdin.readline().split()
            status, body = https("%s/captcha/%s" % (page, cid))
            solved = page_pow(body) if status == 200 else None
            print("page through %s: %d pow=%s" % (page, status, "yes" if solved else "no"), flush=True)
            if solved:
                status, body = https("%s/captcha/%s" % (answer, cid), {"id": cid, "counter": solved[1]})
                print("answer through %s: %d %s" % (answer, status, page_text(body)), flush=True)
        elif el.tag == q(NS_CLIENT, "presence") and el.get("from") == room_jid + "/joiner":
            if el.get("type") == "error":
                err = el.find(q(NS_CLIENT, "error"))
                cond = next((c.tag.split("}")[1] for c in err if c.tag.startswith("{urn:ietf:params:xml:ns:xmpp-stanzas}")
                             and not c.tag.endswith("}text")), "?") if err is not None else "?"
                result = "join error: %s" % cond
                break
            if any(st.get("code") == "110" for st in el.iter("{%s#user}status" % NS_MUC)):
                result = "joined: yes"
                break
    print(result, flush=True)
    s.close()
    o.close()


def xwebreg(form_base, post_base, domain, user, password):
    """mod_register_web's new-account form through FORM_BASE, sent through
    POST_BASE with its proof of work solved (the page's script's counter):
    `form through FORM_BASE: STATUS pow=yes|no`, `register through
    POST_BASE: STATUS TEXT`."""
    status, body = https("%s/register/new/" % form_base)
    solved = page_pow(body) if status == 200 else None
    print("form through %s: %d pow=%s" % (form_base, status, "yes" if solved and solved[0] else "no"), flush=True)
    if not solved or not solved[0]:
        return
    status, body = https("%s/register/new/" % post_base,
                         {"username": user, "host": domain, "password": password, "password2": password,
                          "id": solved[0], "counter": solved[1], "register": "Register"})
    print("register through %s: %d %s" % (post_base, status, page_text(body)), flush=True)


def iqset(host, port, jid, password, to, xml):
    """An iq set to TO, its whole answer: `iq: <the outcome> <xml>`."""
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    r = ask(s, xml, "q1", "set", to)
    print("iq: %s %s" % (outcome(r), ET.tostring(r).decode().replace("\n", " ")), flush=True)
    s.close()


def features(host, port, jid, password, to):
    """Every feature of TO's disco#info, a line each: `feature VAR`."""
    s = legacy_login(host, port, jid, password)
    r = ask(s, "<query xmlns='%s'/>" % NS_DISCO_INFO, "f1", "get", to)
    for f in r.iter(q(NS_DISCO_INFO, "feature")):
        print("feature %s" % f.get("var"), flush=True)
    print("done %s" % outcome(r), flush=True)
    s.close()


def leaves(host, port, jid, password, other, other_password, body):
    """JID writes OTHER and hears from them, publishes bookmarks and a list of
    keys, keeps something in private storage, blocks somebody, is given a place
    on the list of a node of OTHER's: what a deleted account leaves."""
    c, o = Session(host, port, jid, password), Session(host, port, other, other_password)
    for s, to in ((c, other), (o, jid)):
        s.s.write("<presence/>")
        s.s.write("<message to=%s type='chat'><body>%s</body></message>" % (quoteattr(to), escape(body)))
    pub = "<pubsub xmlns='%s'><publish node='%s'><item id='old'><x xmlns='urn:test:old'>old</x></item></publish></pubsub>"
    for node in ("urn:xmpp:bookmarks:1", "eu.siacs.conversations.axolotl.devicelist"):
        print("%s: %s" % (node, outcome(c.ask(pub % (NS_PUBSUB, node), "set", jid))), flush=True)
    print("private: %s" % outcome(c.ask("<query xmlns='jabber:iq:private'><x xmlns='urn:test:old'>old</x></query>", "set")), flush=True)
    print("block: %s" % outcome(c.ask("<block xmlns='urn:xmpp:blocking'><item jid='foe@example.org'/></block>", "set")), flush=True)
    o.ask(pub % (NS_PUBSUB, "urn:test:list"), "set", other)
    print("a place on a list: %s" % outcome(o.ask("<pubsub xmlns='%s#owner'><affiliations node='urn:test:list'><affiliation jid=%s affiliation='publisher'/>"
                                                  "</affiliations></pubsub>" % (NS_PUBSUB, quoteattr(jid)), "set", other)), flush=True)
    time.sleep(3)
    print("archive: %s" % mam_bodies(c, jid)[0], flush=True)
    c.s.close()
    o.s.close()


def finds(host, port, jid, password, other):
    """What JID has: its archive, its nodes and their items, private storage, the
    block list, the contacts, and whether it may write into OTHER's node."""
    c = Session(host, port, jid, password)
    c.s.write("<presence/>")
    c.drain(3)
    print("arrives: %s" % [e.findtext(q(NS_CLIENT, "body")) for e in c.events if e.tag == q(NS_CLIENT, "message") and e.findtext(q(NS_CLIENT, "body"))], flush=True)
    print("archive: %s" % mam_bodies(c, jid)[0], flush=True)
    r = c.ask("<query xmlns='http://jabber.org/protocol/disco#items'/>", "get", jid)
    print("nodes: %s" % sorted(i.get("node") for i in r.iter("{http://jabber.org/protocol/disco#items}item") if i.get("node")), flush=True)
    items = []
    for node in ("urn:xmpp:bookmarks:1", "eu.siacs.conversations.axolotl.devicelist"):
        r = c.ask("<pubsub xmlns='%s'><items node='%s'/></pubsub>" % (NS_PUBSUB, node), "get", jid)
        items += [i.get("id") for i in r.iter("{%s}item" % NS_PUBSUB)] if r.get("type") == "result" else []
    print("items: %s" % items, flush=True)
    r = c.ask("<query xmlns='jabber:iq:private'><x xmlns='urn:test:old'/></query>", "get")
    print("private: %s" % [e.text for e in r.iter("{urn:test:old}x") if e.text], flush=True)
    r = c.ask("<blocklist xmlns='urn:xmpp:blocking'/>", "get")
    print("blocked: %s" % [i.get("jid") for i in r.iter("{urn:xmpp:blocking}item")], flush=True)
    r = c.ask("<query xmlns='jabber:iq:roster'/>", "get")
    print("contacts: %s" % [i.get("jid") for i in r.iter("{jabber:iq:roster}item")], flush=True)
    r = c.ask("<pubsub xmlns='%s'><publish node='urn:test:list'><item id='mine'><x xmlns='urn:test:new'/></item></publish></pubsub>" % NS_PUBSUB, "set", other)
    print("another's list: %s" % outcome(r), flush=True)
    c.s.close()


def info(host, port, jid, password, to):
    """disco#info of TO: `info: <the outcome> <the identity's name>`, and `has:` with its features."""
    c = Session(host, port, jid, password)
    try:
        r = c.ask("<query xmlns='%s'/>" % NS_DISCO_INFO, "get", to)
        ident = r.find("%s/%s" % (q(NS_DISCO_INFO, "query"), q(NS_DISCO_INFO, "identity")))
        print("info: %s %s" % (outcome(r), ident.get("name") if ident is not None else "-"), flush=True)
        print("has: " + " ".join(sorted(f.get("var", "") for f in r.iter(q(NS_DISCO_INFO, "feature")))), flush=True)
    except RuntimeError as e:
        print("info: %s" % e, flush=True)
    c.s.close()


def offer(host, port, domain, plain_port=None):
    """What a stream is offered to authenticate with: SASL1's mechanisms,
    SASL2's, FAST's; on PLAINPORT, before STARTTLS, whether anything is."""
    s = stream(host, port, domain, "someone@" + domain)
    f = s.expect("{http://etherx.jabber.org/streams}features")
    sasl2_ = f.find(q(NS_SASL2, "authentication"))
    for what, el, tag in (("sasl", f.find("{urn:ietf:params:xml:ns:xmpp-sasl}mechanisms"), "{urn:ietf:params:xml:ns:xmpp-sasl}mechanism"),
                          ("sasl2", sasl2_, q(NS_SASL2, "mechanism")),
                          ("fast", sasl2_.find(".//" + q(NS_FAST, "fast")) if sasl2_ is not None else None, q(NS_FAST, "mechanism"))):
        print("%s: %s" % (what, " ".join(sorted(m.text for m in el.findall(tag))) if el is not None else "none"), flush=True)
    s.close()
    if plain_port:
        sock = socket.create_connection((host, plain_port), timeout=10)
        sock.sendall(("<?xml version='1.0'?><stream:stream xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams' "
                      "version='1.0' to='%s'>" % domain).encode())
        data = ""
        while "</stream:features>" not in data:
            data += sock.recv(65536).decode()
        print("before TLS: %s, %s" % ("starttls" if "<starttls" in data else "no starttls",
                                      "mechanisms" if "<mechanism" in data else "no mechanisms"), flush=True)
        # and a client that sends its password all the same: refused, unread
        sock.sendall(("<auth xmlns='%s' mechanism='PLAIN'>%s</auth>" % (NS_SASL, b64("\0someone\0secret"))).encode())
        sock.settimeout(10)
        data = ""
        try:
            while not any(t in data for t in ("</failure>", "<success", "</stream:error>")):
                more = sock.recv(65536).decode()
                if not more:
                    break
                data += more
        except OSError:
            pass
        print("PLAIN before TLS: %s" % (("refused " + (re.search(r"<([a-z-]+)[ /]", data.split("<failure", 1)[1].split(">", 1)[1]) or [0, "?"])[1])
                                        if "<failure" in data else "ACCEPTED" if "<success" in data else "stream closed"), flush=True)
        sock.close()


def turn(host, port, jid, password, turn_host=None, own=None):
    """XEP-0215's TURN credentials used at TURN_HOST (not given: HOST): 3478 by UDP and TCP: a
    binding, an allocation (its relayed address), a permission for a
    loopback peer (which must be refused); and an allocation with a wrong
    password. PEER, an address of this machine: a datagram from it to the
    relayed address comes through the relay."""
    import struct
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    ext = ask(s, "<services xmlns='urn:xmpp:extdisco:2'/>", "x1", to=jid.split("@", 1)[1])
    s.close()
    svc = {(x.get("type"), x.get("transport")): x for x in ext.iter("{urn:xmpp:extdisco:2}service")}
    print("services: %s" % " ".join(sorted("%s-%s" % k for k in svc)), flush=True)
    cookie = 0x2112A442

    def attr(t, v):
        return struct.pack("!HH", t, len(v)) + v + b"\0" * (-len(v) % 4)

    def request(sock, udp, kind, attrs, key=None):
        tid = os.urandom(12)
        if key:
            attrs += struct.pack("!HH", 8, 20) + hmac.new(
                key, struct.pack("!HHI", kind, len(attrs) + 24, cookie) + tid + attrs, hashlib.sha1).digest()
        sock.sendall(struct.pack("!HHI", kind, len(attrs), cookie) + tid + attrs)
        data = sock.recv(4096)
        while len(data) < 20 + struct.unpack("!H", data[2:4])[0]:
            data += sock.recv(4096)
        got, i, end = {}, 20, 20 + struct.unpack("!H", data[2:4])[0]
        while i < end:
            t, n = struct.unpack("!HH", data[i:i + 4])
            got[t] = data[i + 4:i + 4 + n]
            i += 4 + n + (-n % 4)
        err = got.get(9)
        return got, (err[2] * 100 + err[3] if err else 0)

    for transport in ("udp", "tcp"):
        x = svc[("turn", transport)]
        for what, secret in (("given", x.get("password")), ("wrong", "wrong")):
            udp = transport == "udp"
            sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM if udp else socket.SOCK_STREAM)
            sock.settimeout(10)
            sock.connect((turn_host or host, 3478))
            _, e = request(sock, udp, 1, b"")
            alloc = attr(0x19, b"\x11\0\0\0")
            got, e = request(sock, udp, 3, alloc)
            realm, nonce, user = got[0x14], got[0x15], x.get("username").encode()
            key = hashlib.md5(user + b":" + realm + b":" + secret.encode()).digest()
            cred = attr(6, user) + attr(0x14, realm) + attr(0x15, nonce)
            got, e = request(sock, udp, 3, alloc + cred, key)
            if e:
                print("%s %s password: refused %d" % (transport, what, e), flush=True)
                continue
            r = got[0x16]
            rport = struct.unpack("!H", r[2:4])[0] ^ (cookie >> 16)
            addr = socket.inet_ntoa(struct.pack("!I", struct.unpack("!I", r[4:8])[0] ^ cookie))
            print("%s %s password: relay %s %s" % (transport, what, addr, "in range" if 49160 <= rport <= 49199 else rport), flush=True)
            for peer in ("127.0.0.1", "10.0.0.1", "8.8.8.8"):
                p = attr(0x12, b"\0\1" + struct.pack("!HI", 9 ^ (cookie >> 16),
                                                     struct.unpack("!I", socket.inet_aton(peer))[0] ^ cookie))
                _, e = request(sock, udp, 8, p + cred, key)
                print("%s peer %s: %s" % (transport, peer, "refused %d" % e if e else "allowed"), flush=True)
            if own:
                far = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                far.bind((own, 0))
                p = attr(0x12, b"\0\1" + struct.pack("!HI", far.getsockname()[1] ^ (cookie >> 16),
                                                     struct.unpack("!I", socket.inet_aton(own))[0] ^ cookie))
                _, e = request(sock, udp, 8, p + cred, key)
                far.sendto(b"through the relay", (addr, rport))
                sock.settimeout(5)
                try:
                    data = b"" if e else sock.recv(4096)
                except socket.timeout:
                    data = b""
                print("%s relay: %s" % (transport, "comes through" if b"through the relay" in data else "refused %d" % e if e else "nothing"), flush=True)
                far.close()
            sock.close()


def cinvite(host, port, jid, password):
    """XEP-0401's contact invitation: whether it lets its guest register."""
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    r = ask(s, "<command xmlns='%s' node='urn:xmpp:invite#invite' action='execute'/>" % NS_COMMANDS, "i1", "set",
            jid.split("@", 1)[1])
    uri = next((v.text for v in r.iter("{jabber:x:data}value") if (v.text or "").startswith("xmpp:")), None)
    if uri:
        print("token: %s" % uri.split("preauth=", 1)[-1].split(";")[0])
    print("invite: %s" % (outcome(r) if uri is None else "account too" if "ibr=y" in uri else "contact only"), flush=True)
    s.close()


def mammuc(host, port, jid, password, room_jid, nick):
    """Joins ROOM and prints the messages of its archive."""
    c = Session(host, port, jid, password)
    join(c.s, room_jid, nick)
    r = c.ask("<query xmlns='%s' queryid='room'/>" % NS_MAM, "set", room_jid)
    for el in c.events:
        m = el.find("%s/%s/%s" % (q(NS_MAM, "result"), q(NS_FORWARD, "forwarded"), q(NS_CLIENT, "message")))
        if m is not None and m.findtext(q(NS_CLIENT, "body")):
            print("archived %s %s" % (m.get("from"), message_line(m)), flush=True)
    print("mam: %s" % outcome(r), flush=True)
    c.s.close()


def pclients(host, port, jid, password):
    """Prosody's mod_client_management: a second client with a FAST token is
    listed, revoked, and its token and session gone."""
    ns = "xmpp:prosody.im/protocol/manage-clients"
    agent = str(uuid.uuid4())
    other, ok = sasl2_password(host, port, jid, password, agent, want_token=True, device="Old phone")
    token = ok.find(q(NS_FAST, "token")).get("token")
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()), device="Desk")
    r = ask(s, "<list xmlns='%s'/>" % ns, "l1")
    ids = {c.findtext("%s/%s" % (q(ns, "user-agent"), q(ns, "device"))): c.get("id") for c in r.iter(q(ns, "client"))}
    print("listed: %s" % ("yes" if "Old phone" in ids and "Desk" in ids else ids), flush=True)
    r = ask(s, "<revoke xmlns='%s' id=%s/>" % (ns, quoteattr(ids["Old phone"])), "l2", "set")
    needs = r.find(".//" + q(ns, "password-reset-required")) is not None
    print("revoked: %s%s" % (outcome(r), " password-reset-required" if needs else ""), flush=True)
    try:
        # (a loaded machine closed it later than five seconds once)
        while other.read(20) is not None:
            pass
        print("its session: open", flush=True)
    except (EOFError, OSError):
        print("its session: closed", flush=True)
    try:
        sasl2_token(host, port, jid, token, agent)
        print("its token: accepted", flush=True)
    except Refused as e:
        print("its token: refused %s" % e, flush=True)
    s.close()


def fetch(url, base):
    """GET of an upload's URL through BASE, as the TLS proxy passes it."""
    import urllib.parse, urllib.request
    u = urllib.parse.urlsplit(url)
    with urllib.request.urlopen(urllib.request.Request(base + u.path, headers={"Host": u.netloc}), timeout=30) as a:
        print("fetch: %d %d bytes" % (a.status, len(a.read())), flush=True)


class StartTlsStream(Stream):
    """A client's stream on the port of STARTTLS."""

    def __init__(self, host, port, domain, from_=None):
        ctx = ssl.create_default_context()
        ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE
        self.sock = socket.create_connection((host, port), timeout=30)
        self.domain, self.from_ = domain, None
        self.open()
        self.expect("{http://etherx.jabber.org/streams}features")
        self.write("<starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>")
        self.expect("{urn:ietf:params:xml:ns:xmpp-tls}proceed")
        self.sock = ctx.wrap_socket(self.sock, server_hostname=domain)
        self.from_ = from_
        self.open()


def pepput(host, port, jid, password, node, max_items, *items):
    """Publishes each ITEM into the account's NODE, asking pubsub#max_items MAXITEMS."""
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    for i, item in enumerate(items):
        print("publish %s: %s" % (item, outcome(publish_item(s, node, item, 64, "pp%d" % i, max_items))), flush=True)
        time.sleep(0.05)
    s.close()


def pepids(host, port, jid, password, node):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    r = ask(s, "<pubsub xmlns='%s'><items node=%s/></pubsub>" % (NS_PUBSUB, quoteattr(node)), "pi")
    ids = sorted(i.get("id") for i in r.iter("{%s}item" % NS_PUBSUB))
    print("items: %s" % (" ".join(ids) if r.get("type") == "result" else outcome(r)), flush=True)
    s.close()


def compraw(host, port, name, secret, seconds, *stanzas):
    """comptry's, each stanza that comes back within SECONDS printed whole
    (`raw <xml>`, as the server wrote it but for line ends)."""
    comptry(host, port, name, secret, *stanzas, wait=float(seconds))


def refuse(host, port, name, secret, condition, type_):
    """The component NAME, an App Server in trouble: it answers the first
    publish with an error of CONDITION and TYPE, and goes."""
    sock = socket.create_connection((host, port), timeout=60)
    sock.sendall(("<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' "
                  "xmlns:stream='http://etherx.jabber.org/streams' to='%s'>" % name).encode())
    buf = b""

    def until(pattern):
        nonlocal buf
        while True:
            found = re.search(pattern, buf, re.S)
            if found:
                return found
            data = sock.recv(65536)
            if not data:
                raise RuntimeError("the server closed the stream: %r" % buf[-300:])
            buf += data
    ident = until(rb"<stream:stream[^>]*\bid=['\"]([^'\"]*)['\"][^>]*>").group(1)
    sock.sendall(("<handshake>%s</handshake>" % hashlib.sha1(ident + secret.encode()).hexdigest()).encode())
    until(rb"<handshake\s*/>|<handshake>\s*</handshake>")
    print("ready", flush=True)
    iq = ET.fromstring(until(rb"<iq\b(?:(?!</iq>).)*<publish\b.*?</iq>").group(0))
    sock.sendall(("<iq type='error' id=%s from=%s to=%s><error type='%s'><%s xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
                  % (quoteattr(iq.get("id")), quoteattr(iq.get("to")), quoteattr(iq.get("from")), type_, condition)).encode())
    time.sleep(1)
    sock.sendall(b"</stream:stream>")
    sock.close()
    print("refused", flush=True)


def fleet(host, port, domain, seconds, *phones):
    """Many phones at once: each USER (password secret-USER) logs in with
    stream management, enables push at PUSHJID, NODE (with a form when there
    are FIELDs, a VALUE of a|b two values; a FIELD join=ROOM/NICK is a room joined first, its occupant
    id printed: `occupant USER ID`), and is left in STATE: offline (its stream closed),
    hibernated (its socket dropped, the session held), frozen (its socket
    open, nothing more read or written) or online (it reads, acknowledges
    and prints each `message USER <xml>` it gets). Prints `ready` when all
    are there, `failed USER ...` for one that is not, and stays SECONDS."""
    import threading
    until, lock, sockets = time.time() + float(seconds), threading.Lock(), []

    def say(line):
        with lock:
            print(line, flush=True)

    def one(user, state, push_jid, node, *fields):
        s, ok = sasl2_password(host, port, "%s@%s" % (user, domain), "secret-" + user, str(uuid.uuid4()),
                               bind_extra="<enable xmlns='%s' resume='true'/>" % NS_SM)
        if ok.find(".//" + q(NS_SM, "enabled")) is None:
            raise RuntimeError("stream management not enabled")
        h = 0

        def read(timeout):
            nonlocal h
            el = s.read(timeout)
            if el is not None and el.tag in (q(NS_CLIENT, "message"), q(NS_CLIENT, "presence"), q(NS_CLIENT, "iq")):
                h += 1
            if el is not None and el.tag == q(NS_SM, "r"):
                s.write("<a xmlns='%s' h='%d'/>" % (NS_SM, h))
            return el
        for room in [f[5:] for f in fields if f.startswith("join=")]:
            s.write("<presence to=%s><x xmlns='%s'><history maxstanzas='0'/></x></presence>" % (quoteattr(room), NS_MUC))
            while True:
                el = read(30)
                if el is None:
                    raise RuntimeError("no answer to the join")
                if el.tag == q(NS_CLIENT, "presence") and el.get("from") == room:
                    if el.get("type") == "error":
                        raise RuntimeError("join: " + outcome(el))
                    say("occupant %s %s" % (user, next(iter(o.get("id") for o in el.iter("{urn:xmpp:occupant-id:0}occupant-id")), "none")))
                    break
        fields = [f for f in fields if not f.startswith("join=")]
        form = "".join("<field var=%s>%s</field>" % (quoteattr(k), "".join("<value>%s</value>" % escape(x) for x in v.split("|")))
                       for k, v in (f.split("=", 1) for f in fields))
        s.write("<iq type='set' id='push'><enable xmlns='%s' jid=%s node=%s>%s</enable></iq><presence/>"
                % (NS_PUSH, quoteattr(push_jid), quoteattr(node),
                   "<x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'><value>"
                   "http://jabber.org/protocol/pubsub#publish-options</value></field>%s</x>" % form if fields else ""))
        while True:
            el = read(30)
            if el is None:
                raise RuntimeError("no answer to the push enable")
            if el.tag == q(NS_CLIENT, "iq") and el.get("id") == "push":
                if outcome(el) != "result":
                    raise RuntimeError("enable: " + outcome(el))
                break
        settle = time.time() + 2
        while time.time() < settle:
            read(max(0.1, settle - time.time()))
        s.write("<a xmlns='%s' h='%d'/>" % (NS_SM, h))
        time.sleep(0.3)
        if state == "offline":
            s.close()
        elif state == "hibernated":
            s.sock.close()
        else:
            sockets.append(s)       # kept from the collector, so open
        return (user, read) if state == "online" else None

    def run(phone, done):
        try:
            done.append(one(*phone))
        except Exception as e:
            say("failed %s %s" % (phone[0], e))

    def reads(user, read):
        while time.time() < until:
            el = read(max(0.1, until - time.time()))
            if el is not None and el.tag == q(NS_CLIENT, "message"):
                say("message %s %s" % (user, ET.tostring(el).decode()))
    phones, live = [p.split(",") for p in phones], []
    for i in range(0, len(phones), 8):      # eight logins at a time
        batch = [threading.Thread(target=run, args=(p, live)) for p in phones[i:i + 8]]
        for t in batch:
            t.start()
        for t in batch:
            t.join()
    for r in live:
        if r:
            threading.Thread(target=reads, args=r, daemon=True).start()
    say("ready")
    time.sleep(max(0, until - time.time()))


def comptry(host, port, name, secret, *stanzas, wait=None):
    """The component NAME sends each STANZA as written; what comes back in
    three seconds, and whether its stream is still open."""
    sock = socket.create_connection((host, port), timeout=30)
    sock.sendall(("<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' "
                  "xmlns:stream='http://etherx.jabber.org/streams' to=%s>" % quoteattr(name)).encode())
    parser, depth, got, sid, closed = ET.XMLPullParser(events=("start", "end")), 0, [], None, False

    def pump(until):
        nonlocal depth, sid, closed
        while not closed and time.time() < until:
            sock.settimeout(max(0.1, until - time.time()))
            try:
                data = sock.recv(65536)
            except (socket.timeout, TimeoutError):
                return
            except OSError:
                data = b""
            closed = closed or not data
            parser.feed(data)
            for event, el in parser.read_events():
                depth += 1 if event == "start" else -1
                if event == "start" and depth == 1:
                    sid = el.get("id")
                    return
                if event == "end" and depth == 1:
                    got.append(el)
                    if el.tag.endswith("}handshake"):
                        return
                if event == "end" and depth == 0:
                    closed = True
    pump(time.time() + 10)
    sock.sendall(("<handshake>%s</handshake>" % hashlib.sha1((sid + secret).encode()).hexdigest()).encode())
    pump(time.time() + 10)
    print("handshake: %s" % ("ok" if got and got.pop(0).tag.endswith("}handshake") else "refused"), flush=True)
    for stanza in stanzas:
        try:
            sock.sendall(stanza.encode())
        except OSError:
            closed = True
    pump(time.time() + (wait or 3))
    for el in got:
        if wait:
            print("raw %s" % ET.tostring(el).decode().replace("\n", " "), flush=True)
            continue
        conditions = [c.tag.split("}")[1] for c in el.iter() if "xmpp-stanzas" in c.tag or "xmpp-streams" in c.tag]
        print("got %s %s %s" % (el.tag.split("}")[1], el.get("type") or "-", " ".join(conditions) or "-"), flush=True)
    print("stream: %s" % ("closed" if closed else "open"), flush=True)
    sock.close()


def steady(host, port, jid, password, seconds):
    """A session (on 5222 with STARTTLS) that pings the server every second for SECONDS."""
    global Stream
    if port == 5222:
        Stream = StartTlsStream
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    s.write("<presence/>")
    print("ready", flush=True)
    deadline, n = time.time() + float(seconds), 0
    try:
        while time.time() < deadline:
            if outcome(ask(s, "<ping xmlns='%s'/>" % NS_PING, "st%d" % n, to=jid.split("@", 1)[1])) != "result":
                break
            n += 1
            time.sleep(1)
        else:
            print("after %d pings\nconnection: whole" % n, flush=True)
            s.close()
            return
    except (OSError, EOFError, RuntimeError, ET.ParseError) as e:
        print("after %d pings: %s" % (n, type(e).__name__), flush=True)
    print("connection: broken", flush=True)


def s2splain(host, port, domain, from_):
    """Another server's stream that does not start TLS: what it is offered, and what its dialback gets."""
    sock = socket.create_connection((host, port), timeout=10)
    sock.sendall(("<?xml version='1.0'?><stream:stream xmlns='jabber:server' xmlns:db='jabber:server:dialback' "
                  "xmlns:stream='http://etherx.jabber.org/streams' version='1.0' from='%s' to='%s'>" % (from_, domain)).encode())
    data = ""
    while "</stream:features>" not in data:
        more = sock.recv(65536).decode()
        if not more:
            break
        data += more
    print("starttls: %s" % ("required" if re.search(r"<starttls[^>]*><required", data) else "not required"), flush=True)
    data = ""
    try:
        sock.sendall(("<db:result from='%s' to='%s'>0123456789abcdef</db:result>" % (from_, domain)).encode())
        while True:
            more = sock.recv(65536).decode()
            if not more:
                break
            data += more
    except OSError:
        pass
    print("dialback without TLS: %s" % ("valid" if "type='valid'" in data or 'type="valid"' in data else "refused"), flush=True)
    sock.close()


def s2s(host, port, to, from_, pem, *stanzas):
    """Another server, FROM, by its certificate (PEM, with its key): a stream to TO over TLS, SASL EXTERNAL, then
    each STANZA as written, wherever it is addressed. Prints `s2s: authenticated` and `sent`."""
    def stream():
        sock.sendall(("<?xml version='1.0'?><stream:stream xmlns='jabber:server' xmlns:db='jabber:server:dialback' "
                      "xmlns:stream='http://etherx.jabber.org/streams' version='1.0' from='%s' to='%s'>" % (from_, to)).encode())

    def until(*words):
        data = ""
        while not any(word in data for word in words):
            more = sock.recv(65536).decode()
            if not more:
                raise EOFError("closed: " + data[-300:])
            data += more
        return data
    sock = socket.create_connection((host, port), timeout=20)
    stream()
    until("</stream:features>")
    sock.sendall(b"<starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>")
    until("<proceed")
    ctx = ssl.create_default_context()
    ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE
    ctx.load_cert_chain(pem)
    sock = ctx.wrap_socket(sock, server_hostname=to)
    stream()
    if "EXTERNAL" not in until("</stream:features>"):
        print("s2s: no EXTERNAL offered", flush=True)
        return
    sock.sendall(("<auth xmlns='urn:ietf:params:xml:ns:xmpp-sasl' mechanism='EXTERNAL'>%s</auth>"
                  % base64.b64encode(from_.encode()).decode()).encode())
    until("<success")
    stream()
    until("</stream:features>", "<stream:features/>")
    print("s2s: authenticated", flush=True)
    for stanza in stanzas:
        sock.sendall(stanza.encode())
    time.sleep(3)
    sock.sendall(b"</stream:stream>")
    sock.close()
    print("sent", flush=True)


def upload1(host, port, jid, password, service, base):
    """As upload, with one PUT for the slot: a server may take no second one."""
    import urllib.request, urllib.error, urllib.parse
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    data = os.urandom(4096)
    r = ask(s, "<request xmlns='%s' filename='a file.bin' size='%d' content-type='application/octet-stream'/>"
            % (NS_UPLOAD, len(data)), "u1", "get", service)
    s.close()
    sl = r.find("{%s}slot" % NS_UPLOAD)
    if sl is None:
        print("slot: %s" % condition(r), flush=True)
        return
    put, get = sl.find("{%s}put" % NS_UPLOAD).get("url"), sl.find("{%s}get" % NS_UPLOAD).get("url")
    print("put %s\nget %s" % (put, get), flush=True)

    def call(method, url, body=None):
        u = urllib.parse.urlsplit(url)
        req = urllib.request.Request(base + u.path, data=body, method=method, headers={"Host": u.netloc})
        if body is not None:
            req.add_header("Content-Type", "application/octet-stream")
        try:
            with urllib.request.urlopen(req, timeout=30) as a:
                return a.status, a.read(), a.headers
        except urllib.error.HTTPError as e:
            return e.code, e.read(), e.headers
    print("put: %d" % call("PUT", put, data)[0], flush=True)
    st, body, h = call("GET", get)
    print("get: %d %s" % (st, "same" if body == data else "different"), flush=True)
    print("cors: %s" % h.get("Access-Control-Allow-Origin"), flush=True)
    st, body, _ = call("PUT", get, data + b"x")
    print("a second put, larger: %d, %s" % (st, "the file as it was" if call("GET", get)[1] == data else "the file changed"), flush=True)


def ownroom(host, port, jid, password, room_jid, nick, body):
    """Makes ROOM as it comes, writes BODY there; what the room adds to it."""
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    me = join(s, room_jid, nick)
    if any(st.get("code") == "201" for st in me.iter("{%s#user}status" % NS_MUC)):
        print("made: %s" % outcome(ask(s, "<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'/></query>" % NS_MUC,
                                       "own", "set", room_jid)), flush=True)
    s.write("<message to=%s type='groupchat' id='or1'><body>%s</body></message>" % (quoteattr(room_jid), escape(body)))
    while True:
        el = s.read(10)
        if el is None:
            print("echo: none", flush=True)
            break
        if el.tag == q(NS_CLIENT, "message") and el.findtext(q(NS_CLIENT, "body")) == body:
            print("echo: occupant-id %s, stanza-id %s" % (
                yes(el.find("{urn:xmpp:occupant-id:0}occupant-id")),
                yes(next((i for i in el.iter("{urn:xmpp:sid:0}stanza-id") if i.get("by") == room_jid), None))), flush=True)
            break
    s.close()


def roomhistory(host, port, jid, password, room_jid, nick):
    """Joins ROOM and prints the messages it sends a newcomer."""
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    me = join(s, room_jid, nick)
    print("joined%s" % (" a new room" if any(st.get("code") == "201" for st in me.iter("{%s#user}status" % NS_MUC)) else ""), flush=True)
    while True:
        el = s.read(3)
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "message") and el.findtext(q(NS_CLIENT, "body")):
            print("history %s %s" % (el.get("from"), message_line(el)), flush=True)
    s.close()


def noproof(host, port, domain, user, password):
    """A registration by the plain fields, and by the form with its proof left out."""
    s = Stream(host, port, domain)
    s.expect("{http://etherx.jabber.org/streams}features")
    names = "<username>%s</username><password>%s</password>" % (escape(user), escape(password))
    print("without the form: %s" % outcome(ask(s, "<query xmlns='%s'>%s</query>" % (NS_REGISTER, names), "n1", "set")), flush=True)
    got = ask(s, "<query xmlns='%s'/>" % NS_REGISTER, "n2")
    keep = []
    for f in got.iter(q(NS_XDATA, "field")):
        value = {"username": user, "password": password}.get(f.get("var"), f.findtext(q(NS_XDATA, "value")) or "")
        if f.get("var") and f.get("var") != "SHA-256":
            keep.append("<field var=%s><value>%s</value></field>" % (quoteattr(f.get("var")), escape(value)))
    print("without the proof: %s" % outcome(ask(s, "<query xmlns='%s'><x xmlns='%s' type='submit'>%s</x></query>"
                                                % (NS_REGISTER, NS_XDATA, "".join(keep)), "n3", "set")), flush=True)
    s.close()


def heard(s, body, seconds=4):
    """Whether S gets a message with BODY."""
    end = time.time() + seconds
    while time.time() < end:
        el = s.read(max(0.1, end - time.time()))
        if el is not None and el.tag == q(NS_CLIENT, "message") and el.findtext(q(NS_CLIENT, "body")) == body:
            return "yes"
    return "no"


def firstblock(host, port, jid, password, who, who_password):
    """An account's first block, and a session of it that was open before."""
    a, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    b, _ = sasl2_password(host, port, who, who_password, str(uuid.uuid4()))
    for s in (a, b):
        s.write("<presence/>")
    time.sleep(1)
    say = lambda body: b.write("<message type='chat' to=%s><body>%s</body></message>" % (quoteattr(jid), body))
    say("before the block")
    print("before: %s" % heard(a, "before the block"), flush=True)
    for what in ("block", "unblock"):
        print("%s: %s" % (what, outcome(ask(a, "<%s xmlns='urn:xmpp:blocking'><item jid=%s/></%s>" % (what, quoteattr(who), what), what, "set"))),
              flush=True)
        say("after the " + what)
        print("after the %s: %s" % (what, heard(a, "after the " + what)), flush=True)
    a.close()
    b.close()


def moderate(host, port, owner, password, other, other_password, room_jid):
    """OTHER's message in OWNER's new ROOM taken back by OWNER (XEP-0425), not by OTHER; the archive after it."""
    a, _ = sasl2_password(host, port, owner, password, str(uuid.uuid4()))
    b, _ = sasl2_password(host, port, other, other_password, str(uuid.uuid4()))
    join(a, room_jid, "owner")
    ask(a, "<query xmlns='http://jabber.org/protocol/muc#owner'><x xmlns='jabber:x:data' type='submit'/></query>", "own", "set", room_jid)
    join(b, room_jid, "other")
    b.write("<message type='groupchat' to=%s id='bad'><body>take this back</body></message>" % quoteattr(room_jid))
    id_ = None
    while id_ is None:
        el = b.read(10)
        if el is None:
            raise RuntimeError("no echo")
        if el.findtext(q(NS_CLIENT, "body")) == "take this back":
            id_ = el.find(q("urn:xmpp:sid:0", "stanza-id")).get("id")
    what = ("<moderate xmlns='urn:xmpp:message-moderate:1' id=%s><retract xmlns='urn:xmpp:message-retract:1'/>"
            "<reason>off topic</reason></moderate>" % quoteattr(id_))
    print("other: %s" % outcome(ask(b, what, "m1", "set", room_jid)), flush=True)
    print("owner: %s" % outcome(ask(a, what, "m2", "set", room_jid)), flush=True)
    told, end = "no", time.time() + 5
    while told == "no" and time.time() < end:
        el = b.read(max(0.1, end - time.time()))
        if el is not None and el.find(q("urn:xmpp:message-retract:1", "retract")) is not None:
            told = "yes" if el.find(q("urn:xmpp:message-retract:1", "retract")).get("id") == id_ else "another"
    print("the room is told: %s" % told, flush=True)
    time.sleep(6)
    a.write("<iq type='set' id='mam' to=%s><query xmlns='%s'/></iq>" % (quoteattr(room_jid), NS_MAM))
    text = tomb = "no"
    while True:
        el = a.read(10)
        if el is None or el.get("id") == "mam":
            break
        res = el.find(q(NS_MAM, "result"))
        if res is not None:
            text = "yes" if "take this back" in "".join(res.itertext()) else text
            if res.get("id") == id_:
                # Prosody's mod_muc_moderation writes it under the older namespace
                tomb = ("yes" if res.find(".//" + q("urn:xmpp:message-retract:1", "retracted")) is not None else
                        "yes, as urn:xmpp:message-retract:0" if res.find(".//" + q("urn:xmpp:message-retract:0", "retracted")) is not None
                        else "no")
    print("archive: the text %s, a tombstone %s" % (text, tomb), flush=True)
    a.close()
    b.close()


def anonhold(host, port, domain, count, seconds):
    """COUNT guests at once: how many got in and are still there after a moment; then SECONDS more, and the same."""
    held, refused = [], 0
    for _ in range(int(count)):
        try:
            held.append(anonymous_login(host, port, domain)[0])
        except (Refused, EOFError, OSError, AttributeError):
            refused += 1

    def alive():
        n = 0
        for s in held:
            try:
                s.write("<iq type='get' id='alive' to='%s'><ping xmlns='urn:xmpp:ping'/></iq>" % domain)
                while True:
                    el = s.read(5)
                    if el is None or "error" in el.tag:
                        break
                    if el.get("id") == "alive":
                        n += 1
                        break
            except (EOFError, OSError):
                pass
        return n
    time.sleep(2)
    print("held: %d of %d" % (alive(), int(count)), flush=True)
    if float(seconds):
        time.sleep(float(seconds))
        print("later: %d" % alive(), flush=True)


def grants(host, port, name, secret, seconds):
    """The component NAME for SECONDS: each grant the server tells it (XEP-0356), a line each."""
    sock = socket.create_connection((host, port), timeout=30)
    sock.sendall(("<stream:stream xmlns='jabber:component:accept' xmlns:stream='http://etherx.jabber.org/streams' to=%s>"
                  % quoteattr(name)).encode())
    parser, depth, end = ET.XMLPullParser(events=("start", "end")), 0, time.time() + float(seconds)
    while time.time() < end:
        sock.settimeout(max(0.1, end - time.time()))
        try:
            data = sock.recv(65536)
        except (socket.timeout, TimeoutError):
            break
        if not data:
            print("closed", flush=True)
            return
        parser.feed(data)
        for event, el in parser.read_events():
            depth += 1 if event == "start" else -1
            if event == "start" and depth == 1:
                sock.sendall(("<handshake>%s</handshake>" % hashlib.sha1((el.get("id") + secret).encode()).hexdigest()).encode())
            elif event == "end" and depth == 1 and el.find("{urn:xmpp:privilege:2}privilege") is not None:
                perms = el.find("{urn:xmpp:privilege:2}privilege")
                print("grant: %s" % " ".join(sorted("%s=%s" % (p.get("access"), p.get("type") or "namespaces") for p in perms
                                                    if p.get("type") != "none")), flush=True)
    sock.close()


def bookmark(host, port, jid, password, *rooms):
    """Each ROOM put among the bookmarks with XEP-0402's own publish-options."""
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    options = "".join("<field var='pubsub#%s'><value>%s</value></field>" % o for o in (
        ("persist_items", "true"), ("max_items", "max"), ("send_last_published_item", "never"), ("access_model", "whitelist")))
    for i, r in enumerate(rooms):
        print("bookmark %s: %s" % (r, outcome(ask(
            s, "<pubsub xmlns='%s'><publish node='urn:xmpp:bookmarks:1'><item id=%s><conference xmlns='urn:xmpp:bookmarks:1' autojoin='true'/></item></publish>"
               "<publish-options><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE' type='hidden'>"
               "<value>http://jabber.org/protocol/pubsub#publish-options</value></field>%s</x></publish-options></pubsub>"
               % (NS_PUBSUB, quoteattr(r), options), "bm%d" % i, "set"))), flush=True)
    s.close()


def wsguest(host, port, path, domain):
    """A guest's login over the WebSocket: without the proof the stream features carry, and with it."""
    for mode in ("nopow", "pow"):
        ws = WebSocket(host, port, path, domain)
        ws.send("<open xmlns='urn:ietf:params:xml:ns:xmpp-framing' to=%s version='1.0'/>" % quoteattr(domain))
        el = ws.recv()
        while el.tag != "{http://etherx.jabber.org/streams}features":
            el = ws.recv()
        pw = el.find(q(NS_POW, "pow"))
        trace = "guest" if pw is None or mode == "nopow" else \
            "pow:%s:%s:%s" % (pw.get("prefix"), pw.text or "", pow_solve(pw.get("prefix"), pw.text or ""))
        ws.send("<auth xmlns='%s' mechanism='ANONYMOUS'>%s</auth>" % (NS_SASL1, b64(trace)))
        el = ws.recv()
        print("websocket guest, %s: %s" % (mode, el.tag.split("}")[1]), flush=True)
        ws.sock.close()


def stanzaid(host, port, jid, password, to, to_password, body):
    """A message JID to TO: the stanza-id TO gets with it, and the same in TO's archive."""
    a, b = Session(host, port, jid, password), Session(host, port, to, to_password)
    b.s.write("<presence/>")
    b.drain(1)
    a.s.write("<message to=%s type='chat' id='si1'><body>%s</body></message>" % (quoteattr(to), escape(body)))
    m = await_el(b, with_body(body))
    sid = next((i.get("id") for i in m.iter("{urn:xmpp:sid:0}stanza-id") if i.get("by") == to), None) if m is not None else None
    print("live: %s" % yes(sid), flush=True)
    time.sleep(2)
    b.events.clear()
    b.ask("<query xmlns='%s' queryid='si'/>" % NS_MAM, "set", to)
    ids = [r.get("id") for el in b.events for r in el.iter(q(NS_MAM, "result"))
           if any(x.text == body for x in r.iter(q(NS_CLIENT, "body")))]
    print("archive: %s" % ("once, the same id" if ids == [sid] else "%d copies" % len(ids)), flush=True)
    a.s.close()
    b.s.close()


def forgedid(host, port, jid, password, to, to_password):
    """A message JID to TO with a stanza-id forged by TO's account and by JID's: what TO's two devices, one with carbons,
    and JID's other device by its carbon get as their own account's id, and whether that is their archive's."""
    a, a2 = Session(host, port, jid, password), Session(host, port, jid, password)
    b, b2 = Session(host, port, to, to_password), Session(host, port, to, to_password)
    for c in (a2, b, b2):
        c.ask("<enable xmlns='%s'/>" % NS_CARBONS, "set", c.jid)
        come_online(c)
    come_online(a)
    b2.drain(1)
    full = b.ask("<query xmlns='jabber:iq:version'/>").get("to")
    body = "forged %d" % time.time_ns()
    a.s.write("<message to=%s type='chat' id='fi1'><body>%s</body>%s</message>" % (quoteattr(full), body, "".join(
        "<stanza-id xmlns='urn:xmpp:sid:0' id='evil' by=%s/>" % quoteattr(x) for x in (to, jid, to.upper()))))
    time.sleep(2)
    for name, c in (("the receiver", b), ("its other device", b2), ("the sender's other device", a2)):
        c.drain(0.5)
        got = [i.get("id") for el in c.events for m in el.iter(q(NS_CLIENT, "message")) if m.findtext(q(NS_CLIENT, "body")) == body
               for i in m.iter("{urn:xmpp:sid:0}stanza-id") if (i.get("by") or "").lower() == c.jid]
        c.events.clear()
        c.ask("<query xmlns='%s'><set xmlns='http://jabber.org/protocol/rsm'><max>5</max><before/></set></query>" % NS_MAM, "set", c.jid)
        kept = [r.get("id") for el in c.events for r in el.iter(q(NS_MAM, "result"))
                if any(x.text == body for x in r.iter(q(NS_CLIENT, "body")))]
        print("%s: %s" % (name, "the archive's id" if got and got == kept else "id %s, archive %s" % (got, kept)), flush=True)
    prefs = a.ask("<prefs xmlns='%s'/>" % NS_MAM, to=jid)
    print("archive preferences: %s" % outcome(prefs), flush=True)
    for c in (a, a2, b, b2):
        c.s.close()


def private(host, port, jid, password, to, to_password):
    """Messages from JID to TO's full and bare address, with <private/>, with <no-copy/> and plain: how many of the sender's
    and the receiver's two devices each, all with carbons, have it, and whether the mark is still in it."""
    a, a2 = Session(host, port, jid, password), Session(host, port, jid, password)
    b, b2 = Session(host, port, to, to_password), Session(host, port, to, to_password)
    for n, c in enumerate((a, b, a2, b2)):
        c.ask("<enable xmlns='%s'/>" % NS_CARBONS, "set", c.jid)
        come_online(c, 5 if n < 2 else 0)
    full = b.ask("<query xmlns='jabber:iq:version'/>").get("to")
    for name, mark in (("plain", ""), ("private", "<private xmlns='%s'/>" % NS_CARBONS), ("no-copy", "<no-copy xmlns='urn:xmpp:hints'/>")):
        for where, address in (("one device", full), ("the account", to)):
            body = "%s %d" % (name, time.time_ns())
            a.s.write("<message to=%s type='chat' id='pr1'><body>%s</body>%s</message>" % (quoteattr(address), body, mark))
            time.sleep(1)
            seen = []
            for c in (b, b2, a2):
                c.drain(0.5)
                seen.append([m for el in c.events for m in el.iter(q(NS_CLIENT, "message")) if m.findtext(q(NS_CLIENT, "body")) == body])
                c.events.clear()
            marked = any(m.find(q(NS_CARBONS, "private")) is not None for got in seen for m in got)
            print("%s to %s: receiver %d %d, sender's other %d%s" % (name, where, *map(len, seen), ", marked" if marked else ""), flush=True)
    for c in (a, a2, b, b2):
        c.s.close()


def resets(host, port, jid, password, rounds, other=None):
    """ROUNDS times a session whose line the client resets (no clean end), resumed two seconds later, every other time at the
    address OTHER, so that it comes from another one: how many are resumed, and how many get what was sent meanwhile."""
    resumed = got = 0
    for n in range(int(rounds)):
        def device(at, **extra):
            c = Session.__new__(Session)
            c.s, ok = sasl2_password(at, port, jid, password, "7c1f1c1e-0c4b-4a55-9e0a-2f8f0f6b7a22", **extra)
            c.jid, c.domain, c.events, c.n = jid, jid.split("@")[1], [], 0
            return c, ok
        c, ok = device(host, bind_extra="<enable xmlns='%s' resume='true'/>" % NS_SM)
        previd = ok.find(".//" + q(NS_SM, "enabled")).get("id")
        come_online(c)
        c.drain(0.5)
        c.s.sock.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
        c.s.sock.close()
        time.sleep(1)
        s = Session(host, port, jid, password)
        chat(s, jid, "reset", [n])
        time.sleep(1)
        d, ok = device(other if other and n % 2 else host, inline="<resume xmlns='%s' previd=%s h='0'/>" % (NS_SM, quoteattr(previd)))
        if ok.find(".//" + q(NS_SM, "resumed")) is not None:
            resumed += 1
            d.drain(1)
            got += n in numbers(d.events, "reset")
        d.s.close()
        s.s.close()
        time.sleep(0.5)
    print("%s lines reset: %d resumed, %d with the message sent meanwhile" % (rounds, resumed, got), flush=True)


def lastitem(host, port, jid, password, rounds):
    """One item of the account's node published three times without waiting, ROUNDS times: how often the third is not what a
    read gives, in the same session and in a new one."""
    wrong = {"the same session": 0, "a new session": 0}
    for n in range(int(rounds)):
        c, node = Session(host, port, jid, password), "urn:test:last:%d" % time.time_ns()
        for i in (1, 2, 3):
            c.s.write("<iq type='set' id='li%d'><pubsub xmlns='%s'><publish node=%s><item id='x'><v xmlns='urn:test'>%d</v></item>"
                      "</publish></pubsub></iq>" % (i, NS_PUBSUB, quoteattr(node), i))
        for name in wrong:
            r = c.ask("<pubsub xmlns='%s'><items node=%s/></pubsub>" % (NS_PUBSUB, quoteattr(node)))
            wrong[name] += [v.text for v in r.iter("{urn:test}v")] != ["3"]
            c.s.close()
            c = Session(host, port, jid, password)
        c.s.close()
    print("%s rounds, wrong in the same session: %d, in a new one: %d" % (rounds, *wrong.values()), flush=True)


def stubcomp(hosts, port, name, secret, seconds):
    """A component NAME on the first of HOSTS (a,b,...) that takes it, its
    identity's name the host it is on; when the stream goes it connects
    again, to the next host that takes it, until SECONDS have passed.
    Prints `connected HOST` each time."""
    deadline, hosts, i = time.time() + float(seconds), hosts.split(","), 0
    while time.time() < deadline:
        host = hosts[i % len(hosts)]
        i += 1
        try:
            sock = socket.create_connection((host, port), timeout=5)
        except OSError:
            time.sleep(0.5)
            continue
        parser = ET.XMLPullParser(events=("start", "end"))
        st = {"depth": 0, "sid": None}
        elements = []

        def pump(timeout):
            sock.settimeout(timeout)
            try:
                data = sock.recv(65536)
            except (socket.timeout, TimeoutError):
                return
            if not data:
                raise EOFError("closed")
            parser.feed(data)
            for event, el in parser.read_events():
                if event == "start":
                    st["depth"] += 1
                    if st["depth"] == 1:
                        st["sid"] = el.get("id")
                else:
                    st["depth"] -= 1
                    if st["depth"] == 1:
                        elements.append(el)
        try:
            sock.sendall(("<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' "
                          "xmlns:stream='http://etherx.jabber.org/streams' to=%s>" % quoteattr(name)).encode())
            while st["sid"] is None:
                pump(5)
            sock.sendall(("<handshake>%s</handshake>" % hashlib.sha1((st["sid"] + secret).encode()).hexdigest()).encode())
            while not elements:
                pump(5)
            if not elements.pop(0).tag.endswith("handshake"):
                raise EOFError("refused")
            print("connected %s" % host, flush=True)
            while time.time() < deadline:
                pump(max(0.1, min(1, deadline - time.time())))
                for el in elements:
                    if el.tag.endswith("}iq") and el.get("type") == "get":
                        sock.sendall(("<iq type='result' id=%s from=%s to=%s><query xmlns='%s'>"
                                      "<identity category='component' type='generic' name=%s/></query></iq>"
                                      % (quoteattr(el.get("id")), quoteattr(name), quoteattr(el.get("from")),
                                         NS_DISCO_INFO, quoteattr(host))).encode())
                elements.clear()
        except (EOFError, OSError):
            print("lost %s" % host, flush=True)
            time.sleep(0.5)
        finally:
            sock.close()
    print("done", flush=True)


def device_id(device):
    """The same id for the same DEVICE in each run; of version 4, as XEP-0388 wants it and Openfire insists."""
    return str(uuid.UUID(bytes=uuid.uuid5(uuid.NAMESPACE_DNS, device).bytes, version=4))


def token(host, port, jid, password, device):
    """DEVICE's FAST token (XEP-0484), for tokenlogin in a later run."""
    s, ok = sasl2_password(host, port, jid, password, device_id(device), want_token=True)
    print("token %s" % ok.find(q(NS_FAST, "token")).get("token"), flush=True)
    s.close()


def tokenlogin(host, port, jid, tok, device):
    try:
        s, _ = sasl2_token(host, port, jid, tok, device_id(device))
        s.close()
        print("token login: accepted", flush=True)
    except Refused as e:
        print("token login: refused %s" % e, flush=True)


def webtoken(host, port, web, webport, jid, password):
    """A device's token on the WebSocket WEB (wss:PATH@HOST) and on direct TLS
    (HOST PORT): one made on either, used on the other; one that is bound to
    its TLS connection, which a browser has nothing to prove, on the
    WebSocket, by its own mechanism and by the one without binding."""
    tls = (host, port)
    ws = (web, webport)

    def made(where, mech):
        agent = str(uuid.uuid4())
        s, ok = sasl2_password(*where, jid, password, agent, want_token=mech)
        s.close()
        return ok.find(q(NS_FAST, "token")).get("token"), agent

    def used(what, where, tok, agent, mech="HT-SHA-256-NONE"):
        initial = jid.split("@", 1)[0].encode() + b"\0" + hmac.new(tok.encode(), b"Initiator", hashlib.sha256).digest()
        try:
            s, _ = sasl2(*where, jid, mech, initial, None, "<fast xmlns='%s'/>" % NS_FAST, agent)
            s.close()
            print("%s: accepted" % what, flush=True)
        except (Refused, EOFError) as e:
            print("%s: refused %s" % (what, e), flush=True)

    t = made(ws, "HT-SHA-256-NONE")
    used("made on the web, used there", ws, *t)
    used("made on the web, used over TLS", tls, *t)
    used("by another device", ws, t[0], str(uuid.uuid4()))
    used("made over TLS, used on the web", ws, *made(tls, "HT-SHA-256-NONE"))
    # by the exporter, or by the certificate where the server has that alone (Openfire)
    f = stream(*tls, jid.split("@", 1)[1], jid).expect(q(NS_STREAMS, "features"))
    offered = [m.text for m in f.iter(q(NS_FAST, "mechanism"))]
    bound = next(m for m in ("HT-SHA-256-EXPR", "HT-SHA-256-ENDP") if m in offered)
    t = made(tls, bound)
    used("a bound one on the web", ws, *t, bound)
    used("a bound one on the web as if unbound", ws, *t)


def pwends(host, port, jid, password, new, push_jid):
    """A password changed on one device (XEP-0077) ends the others: the laptop
    changes it; the tablet is online, the phone's line is lost and its session
    held (XEP-0198), both with tokens; all three have a push registration at
    PUSH_JID, nodes laptop-node, tablet-node, phone-node. A change that is
    refused comes first. A line each; at the end the laptop signs out.
    HOST: one, or one each for laptop, tablet and phone, commas between."""
    domain = jid.split("@")[1]
    agents, tokens, streams = {}, {}, {}
    at = dict(zip(("laptop", "tablet", "phone"), host.split(",") * 3))
    for d in ("laptop", "tablet", "phone"):
        agents[d] = str(uuid.uuid4())
        s, ok = sasl2_password(at[d], port, jid, password, agents[d], want_token=True, device=d,
                               bind_extra="<enable xmlns='%s' resume='true'/>" % NS_SM)
        streams[d], tokens[d] = s, ok.find(q(NS_FAST, "token")).get("token")
        if d == "phone":
            previd = ok.find(".//" + q(NS_SM, "enabled")).get("id")
        s.write("<presence/>")
        r = ask(s, "<enable xmlns='urn:xmpp:push:0' jid=%s node='%s-node'><x xmlns='jabber:x:data' type='submit'>"
                "<field var='FORM_TYPE'><value>http://jabber.org/protocol/pubsub#publish-options</value></field>"
                "<field var='apushCalls'><value>also</value></field></x></enable>" % (quoteattr(push_jid), d), "push", "set")
        if outcome(r) != "result":
            raise RuntimeError("push enable: %s" % outcome(r))
    streams["phone"].sock.shutdown(socket.SHUT_RDWR)
    streams["phone"].sock.close()
    time.sleep(2)
    laptop, tablet = streams["laptop"], streams["tablet"]
    change = lambda pw, id_: outcome(ask(laptop, "<query xmlns='jabber:iq:register'><username>%s</username><password>%s</password></query>"
                                         % (escape(jid.split("@")[0]), escape(pw)), id_, "set", domain))

    def end_of(s, seconds):
        """How the stream ended, or `open`."""
        end = time.time() + seconds
        try:
            while time.time() < end:
                el = s.read(max(0.05, end - time.time()))
                if el is not None and el.tag == "{http://etherx.jabber.org/streams}error":
                    return "stream error " + " ".join(c.tag.split("}")[1] for c in el if not c.tag.endswith("}text"))
        except (EOFError, OSError):
            return "closed"
        return "open"
    print("a refused change: %s" % ("refused" if change("", "p0") != "result" else "done"), flush=True)
    print("the tablet after it: %s" % end_of(tablet, 2), flush=True)
    t = time.time()
    print("the change: %s" % change(new, "p1"), flush=True)
    end = end_of(tablet, 10)
    print("the tablet: %s, %s" % (end, "within a second" if time.time() - t < 1 else "after %.1f s" % (time.time() - t)), flush=True)
    for d in ("tablet", "phone"):
        try:
            sasl2_token(at[d], port, jid, tokens[d], agents[d], device=d)[0].close()
            print("the %s's token: accepted" % d, flush=True)
        except Refused:
            print("the %s's token: refused" % d, flush=True)
    s, ok = sasl2_password(at["phone"], port, jid, new, str(uuid.uuid4()),
                           inline="<resume xmlns='%s' previd=%s h='0'/>" % (NS_SM, quoteattr(previd)))
    print("the phone's held session: %s" % ("resumed" if ok.find(".//" + q(NS_SM, "resumed")) is not None else "gone"), flush=True)
    s.close()
    info = ask(laptop, "<query xmlns='http://jabber.org/protocol/disco#info'/>", "alive", to=domain)
    print("the laptop: %s" % ("online" if outcome(info) == "result" else outcome(info)), flush=True)
    laptop.close()


def pwlate(host, port, jid, password, new):
    """Who signs in at the moment of a change: a stream open before it signs in
    after it with the old password and asks for a token; one that signed in
    before it, with a token, binds a resource four seconds after it; another
    device signs in with the new password. How each fares: `refused`, `open`
    or how its stream ended; and whether a token of the first two is good."""
    user, domain = jid.split("@", 1)
    one, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    late = stream(host, port, domain, jid)
    late.expect(q(NS_STREAMS, "features"))
    agents = {"late": str(uuid.uuid4()), "unbound": str(uuid.uuid4())}
    tokens = {}

    def authenticate(s, agent, extra=""):
        """The answer to a login with the old password, a token asked for."""
        scram = Scram(user, password)
        s.write("<authenticate xmlns='%s' mechanism='SCRAM-SHA-256'><initial-response>%s</initial-response><user-agent id='%s'/>"
                "<request-token xmlns='%s' mechanism='HT-SHA-256-NONE'/>%s</authenticate>"
                % (NS_SASL2, b64(scram.first), agents[agent], NS_FAST, extra))
        el = s.read()
        if el is not None and el.tag == q(NS_SASL2, "challenge"):
            s.write("<response xmlns='%s'>%s</response>" % (NS_SASL2, b64(scram.final(base64.b64decode(el.text).decode()))))
            el = s.read()
        t = el.find(q(NS_FAST, "token")) if el is not None else None
        if t is not None:
            tokens[agent] = t.get("token")
        return el
    unbound = stream(host, port, domain, jid)
    unbound.expect(q(NS_STREAMS, "features"))
    if authenticate(unbound, "unbound").tag != q(NS_SASL2, "success"):
        raise RuntimeError("the login before the change")
    r = ask(one, "<query xmlns='jabber:iq:register'><username>%s</username><password>%s</password></query>"
            % (escape(user), escape(new)), "p1", "set", domain)
    print("the change: %s" % outcome(r), flush=True)
    el = authenticate(late, "late", "<bind xmlns='%s'><tag>late</tag></bind>" % NS_BIND2)
    inside = el is not None and el.tag == q(NS_SASL2, "success")
    other, _ = sasl2_password(host, port, jid, new, str(uuid.uuid4()))
    time.sleep(4)
    try:
        unbound.write("<iq type='set' id='b1'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><resource>unbound</resource></bind></iq>")
    except OSError:
        pass
    time.sleep(2)

    def fares(s):
        try:
            while (el := s.read(0.5)) is not None:
                if el.tag == q(NS_STREAMS, "error"):
                    return "stream error " + " ".join(c.tag.split("}")[1] for c in el if not c.tag.endswith("}text"))
        except (EOFError, OSError):
            return "closed"
        return "open"
    print("the old password on a stream from before: %s" % (fares(late) if inside else "refused"), flush=True)
    print("signed in before, bound after: %s" % fares(unbound), flush=True)
    for agent, token in sorted(tokens.items()):
        try:
            sasl2_token(host, port, jid, token, agents[agent])[0].close()
            print("the %s one's token: accepted" % agent, flush=True)
        except (Refused, EOFError):
            print("the %s one's token: refused" % agent, flush=True)
    print("the new password: %s" % fares(other), flush=True)
    print("the device that changed it: %s" % fares(one), flush=True)
def pwbegun(host, port, jid, password, new, newer):
    """Logins under way while the password is changed on another device
    (from PASSWORD to NEW, on by way of others, at the end NEWER), a line
    each: SASL2 between SCRAM's two steps, with a FAST token asked for, and
    the same stream once more with the new password; the same with an
    <authenticate/> in between that begins nothing, and with a held session
    (XEP-0198) to be resumed; SASL signed in with no resource bound yet; and
    one of each whose login began after the change."""
    user, domain = jid.split("@")
    desk, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    desk.write("<presence/>")
    now, count = password, 0

    def change(pw):
        nonlocal now, count
        count += 1
        got = outcome(ask(desk, "<query xmlns='jabber:iq:register'><username>%s</username><password>%s</password></query>"
                          % (escape(user), escape(pw)), "p%d" % count, "set", domain))
        if got != "result":
            raise RuntimeError("the password is not changed: %s" % got)
        now = pw

    def step1(s, pw, inline=""):
        scram = Scram(user, pw)
        s.write("<authenticate xmlns='%s' mechanism='SCRAM-SHA-256'><initial-response>%s</initial-response><user-agent id='%s'/>"
                "<request-token xmlns='%s' mechanism='HT-SHA-256-NONE'/>%s<bind xmlns='%s'><tag>late</tag></bind></authenticate>"
                % (NS_SASL2, b64(scram.first), uuid.uuid4(), NS_FAST, inline, NS_BIND2))
        return scram, s.expect(q(NS_SASL2, "challenge"))

    def step2(s, scram, challenge):
        s.write("<response xmlns='%s'>%s</response>" % (NS_SASL2, b64(scram.final(base64.b64decode(challenge.text).decode()))))
        el = s.read()
        if el is None or el.tag != q(NS_SASL2, "success"):
            return "refused"
        return "in, %s token%s" % ("a" if el.find(q(NS_FAST, "token")) is not None else "no",
                                   ", resumed" if el.find(".//" + q(NS_SM, "resumed")) is not None else "")

    def opened():
        s = stream(host, port, domain, jid)
        s.expect("{http://etherx.jabber.org/streams}features")
        return s

    def bound(s):
        return outcome(ask(s, "<bind xmlns='%s'><resource>late-%s</resource></bind>" % (NS_BIND, uuid.uuid4().hex[:8]), "bind", "set"))
    s = opened()
    begun = step1(s, password)
    unbound = legacy_login(host, port, jid, password, bind=False)
    change(new)
    got = step2(s, *begun)
    print("SASL2, begun with the old password: %s" % got, flush=True)
    if got == "refused":
        print("the same stream, with the new one: %s" % step2(s, *step1(s, new)), flush=True)
    print("SASL, signed in with the old password, binds: %s" % bound(unbound), flush=True)

    for what, between, answer in (
            ("one with no mechanism", "<authenticate xmlns='%s'/>" % NS_SASL2, False),
            ("one with a token it does not have", "<authenticate xmlns='%s' mechanism='HT-SHA-256-NONE'><fast xmlns='%s'/></authenticate>"
             % (NS_SASL2, NS_FAST), True)):
        s = opened()
        begun = step1(s, now)
        change("%s-%d" % (new, count))
        s.write(between)
        if answer:
            s.expect(q(NS_SASL2, "failure"))
        print("the old password, and %s in between: %s" % (what, step2(s, *begun)), flush=True)

    held, ok = sasl2_password(host, port, jid, now, str(uuid.uuid4()), bind_extra="<enable xmlns='%s' resume='true'/>" % NS_SM)
    resume = "<resume xmlns='%s' previd=%s h='0'/>" % (NS_SM, quoteattr(ok.find(".//" + q(NS_SM, "enabled")).get("id")))
    held.sock.shutdown(socket.SHUT_RDWR)
    held.sock.close()
    time.sleep(1)
    s = opened()
    begun = step1(s, now, resume)
    change(newer)
    got = step2(s, *begun)
    print("the old password, to resume a held session: %s" % got, flush=True)
    if got == "refused":
        print("the same with the new one: %s" % step2(s, *step1(s, newer, resume)), flush=True)

    sasl2_password(host, port, jid, newer, str(uuid.uuid4()))[0].close()
    print("SASL2 begun after the change: in", flush=True)
    legacy_login(host, port, jid, newer).close()
    print("SASL begun after it: in", flush=True)
    print("the device that changed it: %s" % outcome(ask(desk, "<query xmlns='http://jabber.org/protocol/disco#info'/>", "alive", to=domain)), flush=True)
    desk.close()


def order_of(sent, back):
    """How BACK, bodies in the archive's order, compares with SENT."""
    if back == sent:
        return "in order"
    for i, body in enumerate(back):
        if body in back[:i]:
            return "%r twice" % body
    missing = [b for b in sent if b not in back]
    if missing:
        return "%d missing, %r the first" % (len(missing), missing[0])
    at = next(i for i, (b, s) in enumerate(zip(back, sent)) if b != s)
    return "out of order at %d: %r where %r was sent" % (at + 1, back[at], sent[at])


def burst(host, port, jid, password, reader, reader_password, count, page, room=None):
    """COUNT messages written at once by JID to READER (or in ROOM, which
    JID makes); then a new session of READER pages the archive, PAGE at a
    time: `burst: COUNT sent, N back in P pages, in order`, or what is not."""
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    if room:
        join(s, room, "burst")
        ask(s, "<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'/></query>" % NS_MUC, "own", "set", room)
    tag = uuid.uuid4().hex[:8]
    sent = ["%s %d" % (tag, i) for i in range(1, int(count) + 1)]
    s.write("".join("<message to=%s type='%s' id='%s-%d'><body>%s</body></message>"
                    % (quoteattr(room or reader), "groupchat" if room else "chat", tag, i, body) for i, body in enumerate(sent)))
    ask(s, "<ping xmlns='urn:xmpp:ping'/>", "written", "get", jid.split("@", 1)[1])
    c = Session(host, port, reader, reader_password)
    if room:
        join(c.s, room, "reader")
    form = "" if room else "<field var='with'><value>%s</value></field>" % escape(jid)
    until = time.time() + 20
    while True:     # a server may write its archive some time after the messages
        bodies, pages = mam_bodies(c, room or reader, form, page=int(page))
        back = [b for b in bodies if b.startswith(tag)]
        if len(back) >= len(sent) or time.time() > until:
            break
        time.sleep(1)
    print("burst%s: %d sent, %d back in %d pages, %s" % (" in a room" if room else "", len(sent), len(back), pages, order_of(sent, back)), flush=True)
    s.close()
    c.s.close()


def archive(host, port, jid, password, to):
    """Every body in TO's archive (the user's own bare JID, or a room)."""
    c = Session(host, port, jid, password)
    for body in mam_bodies(c, to, page=50)[0]:
        print("archived: %s" % body, flush=True)
    c.s.close()
    print("done", flush=True)


def iqto(host, port, jid, password, to, type_, xml, whole=False):
    """One iq to TO: its outcome and what is in the answer; or the answer itself."""
    c = Session(host, port, jid, password)
    try:
        r = c.ask(xml, type_, to)
        if whole:
            print("iq: %s\n%s" % (outcome(r), ET.tostring(r, "unicode")), flush=True)
            return
        print("iq: %s %s" % (outcome(r), " ".join(e.tag.split("}")[-1] for e in r.iter() if e is not r)[:300]), flush=True)
    except RuntimeError as e:
        print("iq: %s" % e, flush=True)
    c.s.close()


def xguest(port, domain, host_g, room_jid, member, password, host_m, hold_):
    """A guest (anonymous login) on HOST_G and MEMBER on HOST_M in one room:
    each hears the other; the guest stays HOLD seconds."""
    m = Session(host_m, port, member, password)
    m.s.write("<presence/>")
    join(m.s, room_jid, "member")
    g, _, _ = anonymous_login(host_g, port, domain)
    print("guest: %s" % g.bound.split("/")[0], flush=True)
    g.write("<presence/>")
    ask(g, "<query xmlns='jabber:iq:private'><note xmlns='guest:note'>mine</note></query>", "x1", "set")
    ask(g, "<vCard xmlns='vcard-temp'><FN>a guest</FN></vCard>", "v1", "set")
    tag = uuid.uuid4().hex[:8]
    print("guest (%s) in the room: %s" % (host_g, muc_echo(g, room_jid, "visitor", "from the guest " + tag)), flush=True)
    print("member (%s) hears the guest: %s" % (host_m, yes(await_el(m, with_body("from the guest " + tag)))), flush=True)
    m.s.write("<message to=%s type='groupchat' id='mm'><body>to the guest %s</body></message>" % (quoteattr(room_jid), tag))
    heard_ = "no"
    deadline = time.time() + 10
    while heard_ == "no" and time.time() < deadline:
        el = g.read(deadline - time.time())
        if el is not None and with_body("to the guest " + tag)(el):
            heard_ = "yes"
    print("guest hears the member: %s" % heard_, flush=True)
    print("ready", flush=True)
    time.sleep(float(hold_))
    for c in (g, m.s):
        c.close()
    print("closed", flush=True)


def xroster(port, name, secret, component_port, component_host, jid, password, host, item):
    """The component NAME on COMPONENT_HOST sets a roster item of JID, whose
    session is on HOST, by its privilege (XEP-0356): the server's answer, and
    whether the session got the roster push."""
    c = Session(host, port, jid, password)
    c.ask("<query xmlns='jabber:iq:roster'/>")
    c.s.write("<presence/>")
    sock = socket.create_connection((component_host, component_port), timeout=30)
    parser = ET.XMLPullParser(events=("start", "end"))
    st = {"depth": 0, "sid": None}
    elements = []

    def until(pred):
        while not pred():
            data = sock.recv(65536)
            if not data:
                raise EOFError("closed")
            parser.feed(data)
            for event, el in parser.read_events():
                st["depth"] += 1 if event == "start" else -1
                if event == "start" and st["depth"] == 1:
                    st["sid"] = el.get("id")
                elif event == "end" and st["depth"] == 1:
                    elements.append(el)
    sock.sendall(("<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' "
                  "xmlns:stream='http://etherx.jabber.org/streams' to=%s>" % quoteattr(name)).encode())
    until(lambda: st["sid"] is not None)
    sock.sendall(("<handshake>%s</handshake>" % hashlib.sha1((st["sid"] + secret).encode()).hexdigest()).encode())
    until(lambda: any(e.tag.endswith("handshake") for e in elements))
    # told what it may do (a moment after the handshake), as a gateway waits to be
    until(lambda: any(x.tag.endswith("}privilege") for e in elements for x in e))
    sock.sendall(("<iq type='set' id='ro1' from=%s to=%s><query xmlns='jabber:iq:roster'>"
                  "<item jid=%s name='From the gateway' subscription='both'/></query></iq>"
                  % (quoteattr(name), quoteattr(jid), quoteattr(item))).encode())
    until(lambda: any(e.get("id") == "ro1" for e in elements))
    print("roster set by the component: %s" % outcome(next(e for e in elements if e.get("id") == "ro1")), flush=True)
    got = await_el(c, lambda el: any(i.get("jid") == item for i in el.iter("{jabber:iq:roster}item")))
    print("the session on %s got the roster push: %s" % (host, yes(got)), flush=True)
    sock.close()
    c.s.close()


def tgupdate(host, port, step, jid, password):
    """The person's side of tests/gateway-update.sh, with the Telegram gateway on its fake Telegram. link: a bookmarks
    node of her own first, made by another app to keep one item, then linked; after: what there is after the update.
    Subscriptions the gateway asks for are approved."""
    dom = jid.split("@", 1)[1]
    gw, own = "telegram." + dom, "own@conference." + dom
    c = Session(host, port, jid, password)
    c.s.write("<presence/>")
    got = []

    def until(pred, seconds):
        end = time.time() + seconds
        while time.time() < end:
            c.ask("<ping xmlns='urn:xmpp:ping'/>")
            for el in c.events:
                got.append(el)
                if el.tag.endswith("}presence") and el.get("type") == "subscribe":
                    c.s.write("<presence type='subscribed' to=%s/>" % quoteattr(el.get("from")))
            c.events.clear()
            if any(pred(el) for el in got):
                return
            time.sleep(1)

    def body(el):
        b = el.find(q(NS_CLIENT, "body"))
        return b.text if b is not None and b.text else ""

    def linked():
        r = c.ask("<query xmlns='jabber:iq:register'/>", to=gw)
        return "registered" if any(e.tag.endswith("}registered") for e in r.iter()) else "not registered"

    def contacts():
        r = c.ask("<query xmlns='jabber:iq:roster'/>", to=jid)
        return len([i for i in r.iter("{jabber:iq:roster}item") if i.get("jid", "").split("@")[-1] == gw])

    def marks():
        r = c.ask("<pubsub xmlns='%s'><items node='urn:xmpp:bookmarks:1'/></pubsub>" % NS_PUBSUB, to=jid)
        return sorted(i.get("id") for i in r.iter() if i.tag.endswith("}item"))

    if step == "link":
        r = c.ask("<pubsub xmlns='%s'><publish node='urn:xmpp:bookmarks:1'><item id=%s><conference xmlns='urn:xmpp:bookmarks:1' "
                  "name='Own'/></item></publish><publish-options><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE' "
                  "type='hidden'><value>%s#publish-options</value></field><field var='pubsub#persist_items'><value>true</value></field>"
                  "<field var='pubsub#access_model'><value>whitelist</value></field><field var='pubsub#max_items'><value>1</value>"
                  "</field></x></publish-options></pubsub>" % (NS_PUBSUB, quoteattr(own), NS_PUBSUB), "set", jid)
        print("own bookmark:", outcome(r))
        c.s.write("<message type='chat' to=%s><body>phone +15550000000</body></message>" % quoteattr(gw))
        until(lambda e: "login code" in body(e), 60)
        c.s.write("<message type='chat' to=%s><body>code 12345</body></message>" % quoteattr(gw))
        until(lambda e: "Linked" in body(e), 60)
        until(lambda e: False, 15)
        c.s.write("<message type='chat' id='m1' to='1001@%s'><body>before the update</body></message>" % gw)
        until(lambda e: "echo" in body(e), 30)
        print("link:", linked())
        print("contacts:", contacts())
        print("chat:", yes(any("echo" in body(e) for e in got)))
        print("groups bookmarked:", len([i for i in marks() if i != own]))
    else:
        until(lambda e: False, 20)
        print("link:", linked())
        print("contacts:", contacts())
        print("invitations:", len([e for e in got if e.find("{jabber:x:conference}x") is not None]))
        print("asked again:", len([e for e in got if e.tag.endswith("}presence") and e.get("type") == "subscribe"]))
        c.s.write("<message type='chat' id='m2' to='1001@%s'><body>after the update</body></message>" % gw)
        until(lambda e: "echo" in body(e) and "after" in body(e), 30)
        print("chat:", yes(any("echo" in body(e) and "after" in body(e) for e in got)))
        r = c.ask("<query xmlns='jabber:iq:version'/>", to=gw)
        print("version:", "".join(r.itertext()))
        m = marks()
        print("own bookmark kept:", yes(own in m))
        print("groups bookmarked:", len([i for i in m if i != own]))
        r = c.ask("<pubsub xmlns='%s#owner'><configure node='urn:xmpp:bookmarks:1'/></pubsub>" % NS_PUBSUB, to=jid)
        kept = [f.findtext("{jabber:x:data}value") for f in r.iter("{jabber:x:data}field") if f.get("var") == "pubsub#max_items"]
        print("the node keeps:", kept[0] if kept else "?")
    c.s.close()


def pepnodes(host, port, name, secret, jid, password):
    """What the component NAME may ask of JID's PEP by its privilege (XEP-0356), a line each."""
    keys, fpr = "urn:xmpp:openpgp:0:public-keys", "0123456789ABCDEF0123456789ABCDEF01234567"
    lists = ("eu.siacs.conversations.axolotl.devicelist", "urn:xmpp:omemo:2:devices")
    item = "<item id='current'><x xmlns='urn:test:%s'/></item>"
    options = ("<publish-options><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE' type='hidden'>"
               "<value>http://jabber.org/protocol/pubsub#publish-options</value></field>"
               "<field var='pubsub#access_model'><value>%s</value></field></x></publish-options>")
    c = Session(host, 5223, jid, password)
    for node in lists:
        print("%s makes %s: %s" % (jid, node, outcome(c.ask(
            "<pubsub xmlns='%s'><publish node='%s'>%s</publish></pubsub>" % (NS_PUBSUB, node, item % "own"), "set", jid))), flush=True)

    c.s.write("<presence/>")

    def publish(node, more=""):
        return "set", "<publish node='%s'>%s</publish>%s" % (node, item % "gateway", more)
    bookmark_ = ("<publish node='urn:xmpp:bookmarks:1'><item id='room@rooms.test'><conference xmlns='urn:xmpp:bookmarks:1'/></item></publish>")
    # on an account's first run the bookmarks' node is not there yet: an error, but of the user's own server
    asks = [("bookmarks items before", "get", "<items node='urn:xmpp:bookmarks:1'/>"),
            ("bookmarks made open", "set", bookmark_ + options % "open"),
            ("bookmarks without options", "set", bookmark_),
            ("bookmarks with empty options behind", "set", bookmark_ + options % "whitelist" + "<publish-options/>"),
            ("bookmarks private in a foreign element", "set", bookmark_ + "<publish-options><y xmlns='urn:y'><field xmlns='jabber:x:data' "
             "var='pubsub#access_model'><value>whitelist</value></field></y></publish-options>"),
            ("bookmarks publish with options", "set", bookmark_ + options % "whitelist"),
            ("bookmarks items", "get", "<items node='urn:xmpp:bookmarks:1'/>"),
            ("bookmarks one item", "get", "<items node='urn:xmpp:bookmarks:1'><item id='room@rooms.test'/></items>"),
            ("bookmarks retract", "set", "<retract node='urn:xmpp:bookmarks:1' notify='true'><item id='room@rooms.test'/></retract>"),
            ("bookmarks subscribe", "set", "<subscribe node='urn:xmpp:bookmarks:1' jid='%s'/>" % jid),
            ("openpgp key",) + publish("%s:%s" % (keys, fpr), options % "open"),
            ("openpgp list",) + publish(keys, options % "open"),
            ("openpgp list items", "get", "<items node='%s'/>" % keys),
            ("openpgp secret key",) + publish("urn:xmpp:openpgp:0:secret-key"),
            ("avatar",) + publish("urn:xmpp:avatar:metadata"),
            ("create", "set", "<create node='urn:test:node'/>"),
            ("no node", "get", "<items/>"),
            ("bookmarks and device list", "set", bookmark_ + publish(lists[1])[1])]
    for node in lists:
        asks += [("%s items" % node, "get", "<items node='%s'/>" % node), ("%s publish" % node,) + publish(node),
                 ("%s retract" % node, "set", "<retract node='%s'><item id='current'/></retract>" % node)]
    asks = [(label, type_, "<pubsub xmlns='%s'>%s</pubsub>" % (NS_PUBSUB, els), jid) for label, type_, els in asks]
    owner = "<pubsub xmlns='%s#owner'>%%s</pubsub>" % NS_PUBSUB
    form = ("<configure node='%s'><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE' type='hidden'>"
            "<value>http://jabber.org/protocol/pubsub#node_config</value></field>%s</x></configure>")
    asks += [("bookmarks options", "get", owner % "<configure node='urn:xmpp:bookmarks:1'/>", jid),
             ("bookmarks options raised", "set", owner % form % ("urn:xmpp:bookmarks:1", "<field var='pubsub#max_items'><value>max</value></field>"), jid),
             ("bookmarks options opened", "set", owner % form % ("urn:xmpp:bookmarks:1", "<field var='pubsub#access_model'><value>open</value></field>"), jid),
             ("device list options", "get", owner % ("<configure node='%s'/>" % lists[1]), jid)]
    asks += [("bookmarks delete", "set", "<pubsub xmlns='%s#owner'><delete node='urn:xmpp:bookmarks:1'/></pubsub>" % NS_PUBSUB, jid),
             ("device list delete", "set", "<pubsub xmlns='%s#owner'><delete node='%s'/></pubsub>" % (NS_PUBSUB, lists[0]), jid),
             ("another's bookmarks", "get", "<pubsub xmlns='%s'><items node='urn:xmpp:bookmarks:1'/></pubsub>" % NS_PUBSUB,
              "bob@" + jid.split("@", 1)[1])]

    sock = socket.create_connection((host, port), timeout=30)
    parser = ET.XMLPullParser(events=("start", "end"))
    st, answers, told = {"depth": 0, "sid": None}, {}, []

    def until(pred, seconds=30):
        end = time.time() + seconds
        while not pred() and time.time() < end:
            sock.settimeout(max(0.1, end - time.time()))
            try:
                data = sock.recv(65536)
            except (socket.timeout, TimeoutError):
                return
            if not data:
                raise EOFError("closed")
            parser.feed(data)
            for event, el in parser.read_events():
                st["depth"] += 1 if event == "start" else -1
                if event == "start" and st["depth"] == 1:
                    st["sid"] = el.get("id")
                elif event == "end" and st["depth"] == 1:
                    if el.get("id"):
                        answers[el.get("id")] = el
                    if any(x.tag.endswith("}privilege") for x in el) and el.tag.endswith("}message"):
                        told.append(el)
    sock.sendall(("<stream:stream xmlns='jabber:component:accept' xmlns:stream='http://etherx.jabber.org/streams' to=%s>"
                  % quoteattr(name)).encode())
    until(lambda: st["sid"] is not None)
    sock.sendall(("<handshake>%s</handshake>" % hashlib.sha1((st["sid"] + secret).encode()).hexdigest()).encode())
    until(lambda: told)
    for i, (label, type_, payload, to) in enumerate(asks):
        sock.sendall(("<iq type='%s' id='p%d' from=%s to=%s><privileged_iq xmlns='urn:xmpp:privilege:2'>"
                      "<iq xmlns='jabber:client' type='%s' id='in%d' from=%s to=%s>%s</iq></privileged_iq></iq>"
                      % (type_, i, quoteattr(name), quoteattr(jid), type_, i, quoteattr(jid), quoteattr(to), payload)).encode())
        # one after the other, as a gateway does
        until(lambda: "p%d" % i in answers, 2)
    for i, (label, _, _, _) in enumerate(asks):
        el = answers.get("p%d" % i)
        ran = el is not None and any(x.tag.endswith("}forwarded") for x in el.iter())
        inner = next((x for x in el.iter() if x.tag == q(NS_CLIENT, "iq")), None) if ran else None
        print("%s: %s" % (label, "allowed" + ("" if inner is None or inner.get("type") == "result" else " (error)") if ran
                         else "no answer" if el is None else "refused"), flush=True)
    # messages in JID's name: an ordinary one, and what looks like the change of a device list
    event = "<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='%s'>%s</items></event>" % (lists[1], item % "forged")
    for label, payload in (("message", "<body>as the user</body>"), ("message, a notification", event),
                           ("message, a notification in a carbon", "<sent xmlns='urn:xmpp:carbons:2'><forwarded xmlns='urn:xmpp:forward:0'>"
                            "<message xmlns='jabber:client' from=%s to=%s>%s</message></forwarded></sent>" % (quoteattr(jid), quoteattr(jid), event))):
        id_ = "m-" + label
        sock.sendall(("<message id=%s from=%s to=%s><privilege xmlns='urn:xmpp:privilege:2'><forwarded xmlns='urn:xmpp:forward:0'>"
                      "<message xmlns='jabber:client' type='headline' from=%s to=%s>%s</message></forwarded></privilege></message>"
                      % (quoteattr(id_), quoteattr(name), quoteattr(jid.split("@", 1)[1]), quoteattr(jid), quoteattr(jid), payload)).encode())
        until(lambda: id_ in answers, 2)
        print("%s: %s" % (label, "refused" if id_ in answers and answers[id_].get("type") == "error" else "allowed"), flush=True)
    c.drain(2)
    seen = [ET.tostring(e, "unicode") for e in c.events]
    print("%s got the message: %s" % (jid, yes(any("as the user" in e for e in seen))), flush=True)
    print("%s was shown no made-up notification: %s" % (jid, yes(not any("urn:test:forged" in e for e in seen))), flush=True)
    # NAME's own requests, not in JID's name: whatever the service says, they reach it
    for i, (node, to) in enumerate((("http://jabber.org/protocol/nick", jid), ("urn:xmpp:avatar:metadata", jid), ("urn:xmpp:avatar:data", jid),
                                    ("urn:xmpp:stickers:0", "pubsub." + jid.split("@", 1)[1]))):
        sock.sendall(("<iq type='get' id='own%d' from=%s to=%s><pubsub xmlns='%s'><items node='%s'/></pubsub></iq>"
                      % (i, quoteattr(name), quoteattr(to), NS_PUBSUB, node)).encode())
        until(lambda: "own%d" % i in answers, 5)
        el = answers.get("own%d" % i)
        # an error that names no refusal by the privilege: item-not-found where there is no such node
        print("its own get of %s: %s" % (node, "no answer" if el is None else "answered, " + outcome(el)), flush=True)
    sock.close()
    for node in lists:
        el = c.ask("<pubsub xmlns='%s'><items node='%s'/></pubsub>" % (NS_PUBSUB, node), "get", jid)
        print("%s is as %s left it: %s" % (node, jid, yes([x.tag for x in el.iter(q(NS_PUBSUB, "item")) for x in x] == ["{urn:test:own}x"])), flush=True)
    c.s.close()


def cert(port, domain, *hosts):
    """The SHA-256 of the certificate each of HOSTS serves for DOMAIN."""
    for host in hosts:
        s = Stream(host, port, domain)
        print("%s %s" % (host, hashlib.sha256(s.sock.getpeercert(True)).hexdigest()[:16]), flush=True)
        s.close()


HASHES = {"SCRAM-SHA-1": "sha1", "SCRAM-SHA-256": "sha256", "SCRAM-SHA-512": "sha512"}


def mechs(host, port, jid, password, *wanted):
    """A login with each mechanism of WANTED (SCRAM-SHA-1, -256, -512, PLAIN),
    as a client that knows it alone, whether it is offered or not: over SASL
    (RFC 6120), then over SASL2. A line each: `sasl MECH: accepted` or
    `sasl MECH: refused CONDITION`, `(not offered)` behind it when it is
    not; `sasl2 MECH: ...` the same. After an accepted SCRAM whose first
    server message has XEP-0474's h=: `  h: the list as sent`, or `  h:
    ANOTHER list` when it is not the hash of this stream's own mechanisms
    and channel bindings."""
    user, domain = jid.split("@", 1)
    for ns, what in ((NS_SASL, "sasl"), (NS_SASL2, "sasl2")):
        for mech in wanted:
            s = stream(host, port, domain, jid if ns == NS_SASL2 else None)
            feats = s.expect(q(NS_STREAMS, "features"))
            offered = [m.text for m in feats.iter(q(ns, "mechanism"))]
            cbs = [c.get("type") for c in feats.iter("{urn:xmpp:sasl-cb:0}channel-binding")]
            scram = Scram(user, password, HASHES[mech]) if mech in HASHES else None
            first = scram.first if scram else "\0%s\0%s" % (user, password)
            if ns == NS_SASL:
                s.write("<auth xmlns='%s' mechanism='%s'>%s</auth>" % (ns, mech, b64(first)))
            else:
                s.write("<authenticate xmlns='%s' mechanism='%s'><initial-response>%s</initial-response>"
                        "<user-agent id='%s'><software>xmpp-client.py</software></user-agent></authenticate>"
                        % (ns, mech, b64(first), uuid.uuid4()))
            try:
                el = s.read()
                if el is not None and scram and el.tag == q(ns, "challenge"):
                    s.write("<response xmlns='%s'>%s</response>"
                            % (ns, b64(scram.final(base64.b64decode(el.text or "").decode()))))
                    el = s.read()
            except (OSError, EOFError):
                el = None
            if el is not None and el.tag == q(ns, "success"):
                end = "accepted"
            elif el is None:
                end = "refused stream closed"
            else:
                end = "refused " + " ".join(c.tag.split("}")[1] for c in el if not c.tag.endswith("}text"))
            print("%s %s: %s%s" % (what, mech, end, "" if mech in offered else " (not offered)"), flush=True)
            h = scram.server_first.get("h") if scram and end == "accepted" else None
            if h:
                text = "\x1e".join(sorted(offered)) + ("\x1f" + "\x1e".join(sorted(cbs)) if cbs else "")
                mine = b64(hashlib.new(scram.hash, text.encode()).digest())
                print("  h: %s" % ("the list as sent" if h == mine else "ANOTHER list"), flush=True)
            s.close()


def openlist(host, port, jid, password, reader, reader_password):
    """An OMEMO device list opened to everybody as Dino does it: published,
    the node's configuration form asked for and the whole of it sent back
    with the access model `open`: `form back: <outcome>`. Then READER, who
    is no contact, asks for the list: `a stranger reads it: <outcome>`."""
    node, owner = "eu.siacs.conversations.axolotl.devicelist", "http://jabber.org/protocol/pubsub#owner"
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    print("publish: %s" % outcome(ask(s, "<pubsub xmlns='http://jabber.org/protocol/pubsub'><publish node='%s'><item id='current'>"
                                      "<list xmlns='eu.siacs.conversations.axolotl'><device id='1'/></list></item></publish></pubsub>" % node, "l1", "set")), flush=True)
    form = ask(s, "<pubsub xmlns='%s'><configure node='%s'/></pubsub>" % (owner, node), "l2")
    x = next(form.iter("{jabber:x:data}x"))
    fields = "".join("<field var=%s>%s</field>" % (quoteattr(f.get("var")), "".join("<value>%s</value>" % escape(v) for v in
                     (["open"] if f.get("var") == "pubsub#access_model" else [v.text or "" for v in f.findall("{jabber:x:data}value")])))
                     for f in x.findall("{jabber:x:data}field"))
    print("form back: %s" % outcome(ask(s, "<pubsub xmlns='%s'><configure node='%s'><x xmlns='jabber:x:data' type='submit'>%s</x></configure></pubsub>"
                                        % (owner, node, fields), "l3", "set")), flush=True)
    s.close()
    s, _ = sasl2_password(host, port, reader, reader_password, str(uuid.uuid4()))
    print("a stranger reads it: %s" % outcome(ask(s, "<pubsub xmlns='http://jabber.org/protocol/pubsub'><items node='%s'/></pubsub>" % node, "l4", to=jid)), flush=True)
    s.close()


def classic(host, port, jid, password, seconds):
    """A client of the older kind: SASL (RFC 6120) with SCRAM-SHA-256, a
    stream restart, resource binding, a presence; no SASL2, no Bind 2, no
    archive query. Prints the mechanisms offered and each message with a
    body that comes within SECONDS, with `delayed` when it carries XEP-0203."""
    user, domain = jid.split("@", 1)
    ns_sasl, ns_bind = "urn:ietf:params:xml:ns:xmpp-sasl", "urn:ietf:params:xml:ns:xmpp-bind"
    s = Stream(host, port, domain)
    feats = s.expect("{http://etherx.jabber.org/streams}features")
    print("sasl: %s" % " ".join(sorted(m.text for m in feats.iter(q(ns_sasl, "mechanism")))), flush=True)
    scram = Scram(user, password)
    s.write("<auth xmlns='%s' mechanism='SCRAM-SHA-256'>%s</auth>" % (ns_sasl, b64(scram.first)))
    while True:
        el = s.read()
        if el is not None and el.tag == q(ns_sasl, "challenge"):
            s.write("<response xmlns='%s'>%s</response>" % (ns_sasl, b64(scram.final(base64.b64decode(el.text).decode()))))
        elif el is not None and el.tag == q(ns_sasl, "success"):
            break
        else:
            print("login: refused", flush=True)
            return
    s.open()
    s.expect("{http://etherx.jabber.org/streams}features")
    r = ask(s, "<bind xmlns='%s'><resource>classic</resource></bind>" % ns_bind, "b1", "set")
    print("bind: %s" % outcome(r), flush=True)
    s.write("<presence/>")
    deadline = time.time() + float(seconds)
    while time.time() < deadline:
        el = s.read(max(0.1, deadline - time.time()))
        if el is not None and el.tag == q(NS_CLIENT, "message") and el.find(q(NS_CLIENT, "body")) is not None:
            print("message %s %s%s" % (el.get("from"), message_line(el),
                                       " delayed" if el.find("{urn:xmpp:delay}delay") is not None else ""), flush=True)
    s.close()
    print("done", flush=True)


def roster(host, port, jid, password, contact=None, name=None):
    """The roster, a `contact JID NAME` line each; CONTACT is put into it
    as NAME first."""
    c = Session(host, port, jid, password)
    if contact:
        print("set: %s" % outcome(c.ask("<query xmlns='jabber:iq:roster'><item jid=%s name=%s/></query>"
                                         % (quoteattr(contact), quoteattr(name or "")), "set", jid)), flush=True)
    r = c.ask("<query xmlns='jabber:iq:roster'/>", "get", jid)
    for item in r.iter("{jabber:iq:roster}item"):
        print("contact %s %s" % (item.get("jid"), item.get("name") or ""), flush=True)
    c.s.close()
    print("done", flush=True)


def closedroom(host, port, owner, password, room_jid, admin, member):
    """OWNER makes ROOM members-only and persistent, ADMIN an admin of it and
    MEMBER a member."""
    c = Session(host, port, owner, password)
    join(c.s, room_jid, "owner")
    form = ("<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'>"
            "<field var='FORM_TYPE'><value>http://jabber.org/protocol/muc#roomconfig</value></field>"
            "<field var='muc#roomconfig_membersonly'><value>1</value></field>"
            "<field var='muc#roomconfig_persistentroom'><value>1</value></field></x></query>" % NS_MUC)
    print("configured: %s" % outcome(c.ask(form, "set", room_jid)), flush=True)
    items = "".join("<item affiliation='%s' jid=%s/>" % (a, quoteattr(j)) for a, j in (("admin", admin), ("member", member)))
    print("members: %s" % outcome(c.ask("<query xmlns='%s#admin'>%s</query>" % (NS_MUC, items), "set", room_jid)), flush=True)
    c.s.close()


def roommembers(host, port, owner, password, room_jid):
    """ROOM's owners, admins and members as its owner is told them, `AFFILIATION JID` a line each."""
    c = Session(host, port, owner, password)
    for a in ("owner", "admin", "member"):
        r = c.ask("<query xmlns='%s#admin'><item affiliation='%s'/></query>" % (NS_MUC, a), "get", room_jid)
        if r.get("type") != "result":
            print("%s: %s" % (a, outcome(r)), flush=True)
        for item in r.iter("{%s#admin}item" % NS_MUC):
            print("%s %s" % (item.get("affiliation"), item.get("jid")), flush=True)
    info = c.ask("<query xmlns='%s'/>" % NS_DISCO_INFO, "get", room_jid)
    feats = [f.get("var") for f in info.iter("{%s}feature" % NS_DISCO_INFO)]
    print("members-only: %s" % ("yes" if "muc_membersonly" in feats else "no"), flush=True)
    c.s.close()


def wrongs(host, port, jid, password, count):
    """COUNT logins with a wrong password, one connection each, then one with
    PASSWORD: how each wrong one ended (`wrong: N refused, M shut out`: the
    server's not-authorized, or no login offered at all) and the right one
    (`right password: accepted`, `refused CONDITION` or `shut out WHY`)."""
    def attempt(pw):
        try:
            s, _ = sasl2_password(host, port, jid, pw, str(uuid.uuid4()))
            s.close()
            return "accepted"
        except Refused as e:
            return "refused %s" % e
        except Exception as e:      # the stream closed or refused before any login
            return "shut out %s" % (str(e)[:80] or type(e).__name__)
    ends = [attempt("wrong-%d" % i) for i in range(int(count))]
    print("wrong: %d refused, %d shut out" % (sum(e.startswith("refused") for e in ends),
                                              sum(e.startswith("shut out") for e in ends)), flush=True)
    first = next((i for i, e in enumerate(ends) if e.startswith("shut out")), None)
    if first is not None:
        print("first shut out at try %d: %s" % (first + 1, ends[first]), flush=True)
    print("right password: %s" % attempt(password), flush=True)


def hangup(host, port, jid, password, count):
    """COUNT logins with PASSWORD over SASL2, one after another, each gone as
    soon as it has sent its proof: it does not wait for the verdict."""
    for _ in range(int(count)):
        scram = Scram(jid.split("@", 1)[0], password)
        s = stream(host, port, jid.split("@", 1)[1], jid)
        s.expect("{http://etherx.jabber.org/streams}features")
        s.write("<authenticate xmlns='%s' mechanism='SCRAM-SHA-256'><initial-response>%s</initial-response></authenticate>"
                % (NS_SASL2, b64(scram.first)))
        el = s.expect(q(NS_SASL2, "challenge"))
        s.write("<response xmlns='%s'>%s</response>" % (NS_SASL2, b64(scram.final(base64.b64decode(el.text or "").decode()))))
        s.sock.close()
    print("hung up: %s" % count, flush=True)


def sasl1_password(host, port, jid, password):
    """A login over SASL (RFC 6120), as sasl2_password; nothing is bound."""
    user, domain = jid.split("@", 1)
    scram = Scram(user, password)
    s = stream(host, port, domain)
    s.expect("{http://etherx.jabber.org/streams}features")
    s.write("<auth xmlns='%s' mechanism='SCRAM-SHA-256'>%s</auth>" % (NS_SASL, b64(scram.first)))
    el = s.read()
    if el is not None and el.tag == q(NS_SASL, "challenge"):
        s.write("<response xmlns='%s'>%s</response>" % (NS_SASL, b64(scram.final(base64.b64decode(el.text or "").decode()))))
        el = s.read()
    if el is None:
        raise RuntimeError("SASL: no answer")
    if el.tag != q(NS_SASL, "success"):
        s.close()
        raise Refused(" ".join(c.tag.split("}")[1] for c in el if not c.tag.endswith("}text")))
    return s


def atonce(host, port, jid, password, count):
    """COUNT logins at once over SASL2, each a device of its own: how many
    ended how (`accepted`, `refused CONDITION`, `no answer`). BOSH: over SASL,
    for Openfire offers SASL2 there and does not answer it."""
    import collections, threading
    ends = collections.Counter()

    def one():
        try:
            if host.startswith("bosh:"):
                sasl1_password(host, port, jid, password).close()
            else:
                sasl2_password(host, port, jid, password, str(uuid.uuid4()))[0].close()
            end = "accepted"
        except Refused as e:
            end = "refused %s" % e
        except Exception:
            end = "no answer"
        ends[end] += 1
    threads = [threading.Thread(target=one) for _ in range(int(count))]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    for end, n in sorted(ends.items()):
        print("at once: %d %s" % (n, end), flush=True)


# --- rooms as other clients make them, and messages at the moment of a login (tests/openfire.sh)

# Gajim 2.1's settings for a private room (get_default_muc_config): it sets those the server's form offers, and no other
GAJIM_ROOM = {"muc#roomconfig_allowinvites": "1", "muc#roomconfig_allowpm": "anyone", "muc#roomconfig_changesubject": "0",
              "muc#roomconfig_enablelogging": "0", "muc#roomconfig_membersonly": "1", "muc#roomconfig_moderatedroom": "0",
              "muc#roomconfig_passwordprotectedroom": "0", "muc#roomconfig_persistentroom": "1", "muc#roomconfig_publicroom": "0",
              "muc#roomconfig_whois": "moderators", "allow_voice_requests": "0", "public_list": "0", "mam": "1",
              "{http://prosody.im/protocol/muc}roomconfig_allowmemberinvites": "0", "muc#roomconfig_enablearchiving": "1"}


def foreignroom(host, port, jid, password, other, other_password, room_jid, kind):
    """A room made as another client makes it, spoken in at once, then read by OTHER (a member) and by its archive:
    `dino` never touches the settings; `gajim` sends the server's form back with its own; `noarchive` turns the archive off."""
    c = Session(host, port, jid, password)
    me = join(c.s, room_jid, "maker")
    print("made: %s" % " ".join(sorted(st.get("code") for st in me.iter("{%s#user}status" % NS_MUC))), flush=True)
    if kind != "dino":
        form = c.ask("<query xmlns='%s#owner'/>" % NS_MUC, "get", room_jid).find(".//{jabber:x:data}x")
        ours = GAJIM_ROOM if kind == "gajim" else {"muc#roomconfig_enablearchiving": "0", "muc#roomconfig_enablelogging": "0"}
        fields = ""
        for f in form.iter("{jabber:x:data}field"):
            var, values = f.get("var"), [v.text or "" for v in f.iter("{jabber:x:data}value")]
            if var:
                values = [ours[var]] if var in ours else values
                fields += "<field var=%s>%s</field>" % (quoteattr(var), "".join("<value>%s</value>" % escape(v) for v in values))
        print("configured: %s" % outcome(c.ask("<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'>%s</x></query>"
                                               % (NS_MUC, fields), "set", room_jid)), flush=True)
        c.ask("<query xmlns='%s#admin'><item affiliation='member' jid=%s/></query>" % (NS_MUC, quoteattr(other)), "set", room_jid)
    c.s.write("<message to=%s type='groupchat' id='fr1'><body>first words</body></message>" % quoteattr(room_jid))
    c.drain(1)
    o = Session(host, port, other, other_password)
    try:
        join(o.s, room_jid, "other")
        print("other: joined", flush=True)
        r = o.ask("<query xmlns='%s' queryid='fr'><set xmlns='http://jabber.org/protocol/rsm'><max>20</max></set></query>" % NS_MAM,
                  "set", room_jid)
        for el in o.events:
            m = el.find("%s/%s/%s" % (q(NS_MAM, "result"), q(NS_FORWARD, "forwarded"), q(NS_CLIENT, "message")))
            if m is not None and m.findtext(q(NS_CLIENT, "body")):
                print("archived %s" % message_line(m), flush=True)
        info = o.ask("<query xmlns='http://jabber.org/protocol/disco#info'/>", to=room_jid)
        print("names an archive: %s" % ("yes" if any(f.get("var") == NS_MAM for f in info.iter("{http://jabber.org/protocol/disco#info}feature"))
                                        else "no"), flush=True)
        fin = r.find(q(NS_MAM, "fin"))
        print("archive: %s, complete: %s" % (outcome(r), fin.get("complete") if fin is not None else "?"), flush=True)
    except RuntimeError as e:
        print("other: %s" % e, flush=True)
    o.s.close()
    c.s.close()


def renameroom(host, port, jid, password, room_jid, name):
    """A new room of JID's given NAME and nothing else, as Psi does it: the whole form goes back, and a list whose value
    is not among its choices shows, and sends, the first of them."""
    c = Session(host, port, jid, password)
    join(c.s, room_jid, "maker")
    x = "{jabber:x:data}"

    def form():
        got = c.ask("<query xmlns='%s#owner'/>" % NS_MUC, "get", room_jid).find(".//" + x + "x")
        return {f.get("var"): f for f in got.iter(x + "field") if f.get("var")}

    def values(f):
        return [v.text or "" for v in f.findall(x + "value")]
    fields, sent = form(), ""
    for var, f in fields.items():
        v, choices = values(f), [o.findtext(x + "value") for o in f.findall(x + "option")]
        if var == "muc#roomconfig_maxusers":
            print("limit: %s, offered: %s" % (v[0], "yes" if v[0] in choices else "no"), flush=True)
        if f.get("type") == "list-single" and v and v[0] not in choices:
            v = choices[:1]
        if var == "muc#roomconfig_roomname":
            v = [name]
        sent += "<field var=%s>%s</field>" % (quoteattr(var), "".join("<value>%s</value>" % escape(i) for i in v))
    print("renamed: %s" % outcome(c.ask("<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'>%s</x></query>"
                                        % (NS_MUC, sent), "set", room_jid)), flush=True)
    fields = form()
    print("name: %s, limit: %s" % (values(fields["muc#roomconfig_roomname"])[0], values(fields["muc#roomconfig_maxusers"])[0]), flush=True)
    c.s.close()


def numbers(events, tag):
    """The numbers of the messages `TAG n` among EVENTS, in the order they came."""
    out = []
    for el in events:
        body = (el.findtext(q(NS_CLIENT, "body")) or "") if el.tag == q(NS_CLIENT, "message") else ""
        if body.startswith(tag + " "):
            out.append(int(body.split()[1]))
    return out


def come_online(c, priority=None):
    c.s.write("<presence>%s</presence>" % ("" if priority is None else "<priority>%d</priority>" % priority))


def chat(c, to, tag, ns, pad=0):
    c.s.write("".join("<message to=%s type='chat' id='%s-%d'><body>%s %d%s</body></message>"
                      % (quoteattr(to), tag, n, tag, n, " " + "x" * pad if pad else "") for n in ns))


def stored(host, port, jid, password):
    """How many messages the server keeps for JID, asked as XEP-0013 has it (and with no presence nothing is handed over)."""
    c = Session(host, port, jid, password)
    r = c.ask("<query xmlns='http://jabber.org/protocol/disco#info' node='http://jabber.org/protocol/offline'/>", to=jid)
    c.s.close()
    return next((int(v.text) for f in r.iter("{jabber:x:data}field") if f.get("var") == "number_of_messages"
                 for v in f.iter("{jabber:x:data}value")), None)


def late(host, port, jid, password, sender, sender_password, rounds, before=0):
    """ROUNDS times: BEFORE messages wait for JID, who comes online while SENDER writes four more at that very moment."""
    s = Session(host, port, sender, sender_password)
    come_online(s)
    s.drain(1)
    first = next_login = lost = kept = twice = disorder = 0
    rounds, before = int(rounds), int(before)
    for i in range(rounds):
        tag = "late%d-%d" % (i, before)
        if before:
            chat(s, jid, tag, range(before), 400)
            s.ask("<ping xmlns='urn:xmpp:ping'/>")
        want = set(range(before + 4))
        r = Session(host, port, jid, password)
        come_online(r)
        for n in range(before, before + 4):
            chat(s, jid, tag, [n])
            time.sleep((i % 5) * 0.003)
        end = time.time() + (6 if before < 100 else 20)
        while time.time() < end and set(numbers(r.events, tag)) != want:
            r.drain(0.2)
        r.drain(0.3)
        r.s.close()
        got = numbers(r.events, tag)
        again = Session(host, port, jid, password)
        come_online(again)
        again.drain(1)
        after = numbers(again.events, tag)
        gone = want - set(got) - set(after)
        if gone:
            print("not come in round %d: %s" % (i, sorted(gone)), flush=True)
            again.events.clear()
            again.ask("<query xmlns='%s'><set xmlns='http://jabber.org/protocol/rsm'><max>500</max><before/></set></query>" % NS_MAM, "set", jid)
            kept += len(gone & set(numbers([m for el in again.events for m in el.iter(q(NS_CLIENT, "message")) if m is not el], tag)))
        again.s.close()
        time.sleep(1)   # the server has seen its end: without stream management what is written into a line just closed is lost
        first += len(set(got))
        next_login += len(set(after) - set(got))
        lost += len(gone)
        twice += len(got + after) - len(set(got + after))
        disorder += sum(a > b for a, b in zip(got, got[1:]))
        s.drain(0)
    s.s.close()
    print("late: %d written, %d at once, %d at the next login, %d lost, %d twice, %d out of order"
          % (rounds * (before + 4), first, next_login, lost, twice, disorder), flush=True)
    if lost:
        print("of the lost, in the archive: %d" % kept, flush=True)


def handover(host, port, jid, password, sender, sender_password, many=1000):
    """Who gets what waits for JID: nobody with a negative priority; a client that asks for it itself (XEP-0013) is not sent
    it; two devices that come at once share it; a device cut off while it is handed over gets the rest as it resumes; MANY."""
    s = Session(host, port, sender, sender_password)
    come_online(s)

    def leave(tag, n):
        time.sleep(1)   # the server has seen the last session's end
        chat(s, jid, tag, range(n), 100)
        s.ask("<ping xmlns='urn:xmpp:ping'/>")

    leave("neg", 3)
    c = Session(host, port, jid, password)
    come_online(c, -1)
    c.drain(1.5)
    print("negative priority: got %d, kept %s" % (len(numbers(c.events, "neg")), stored(host, port, jid, password)), flush=True)
    come_online(c, 0)
    c.drain(1.5)
    print("then zero: got %s" % numbers(c.events, "neg"), flush=True)
    c.s.close()

    leave("own", 3)
    c = Session(host, port, jid, password)
    n = next(v.text for f in c.ask("<query xmlns='http://jabber.org/protocol/disco#info' node='http://jabber.org/protocol/offline'/>", to=jid)
             .iter("{jabber:x:data}field") if f.get("var") == "number_of_messages" for v in f.iter("{jabber:x:data}value"))
    print("asks for them itself: %s wait" % n, flush=True)
    come_online(c)
    c.drain(1)
    chat(s, jid, "live", [0])
    c.drain(1.5)
    print("asks for them itself: sent %d of the store, live %d, kept %s" % (
        len(numbers(c.events, "own")), len(numbers(c.events, "live")), stored(host, port, jid, password)), flush=True)
    c.s.close()
    time.sleep(1)
    c = Session(host, port, jid, password)
    come_online(c)
    c.drain(1.5)
    print("the next one: got %s" % numbers(c.events, "own"), flush=True)
    c.s.close()

    twice = lost = 0
    for i in range(10):
        tag = "two%d" % i
        leave(tag, 20)
        a, b = Session(host, port, jid, password), Session(host, port, jid, password)
        come_online(a)
        come_online(b)
        a.drain(1)
        b.drain(0.5)
        both = numbers(a.events, tag) + numbers(b.events, tag)
        twice += len(both) - len(set(both))
        lost += 20 - len(set(both))
        a.s.close()
        b.s.close()
    print("two devices at once: 200 waited, %d lost, %d twice" % (lost, twice), flush=True)

    leave("cut", 300)
    def device(**extra):
        c = Session.__new__(Session)
        c.s, ok = sasl2_password(host, port, jid, password, "6d1f1c1e-0c4b-4a55-9e0a-2f8f0f6b7a11", **extra)
        c.jid, c.domain, c.events, c.n = jid, jid.split("@")[1], [], 0
        return c, ok

    c, ok = device(bind_extra="<enable xmlns='%s' resume='true'/>" % NS_SM)
    previd = ok.find(".//" + q(NS_SM, "enabled")).get("id")
    come_online(c)
    c.s.sock.close()
    time.sleep(2)
    d, ok = device(inline="<resume xmlns='%s' previd=%s h='0'/>" % (NS_SM, quoteattr(previd)))
    resumed = ok.find(".//" + q(NS_SM, "resumed")) is not None
    if not resumed:
        come_online(d)
    d.drain(4)
    got = numbers(d.events, "cut")
    print("cut off, then %s: got %d of 300, %d twice, in order %s, kept %s" % ("resumed" if resumed else "a new session",
          len(set(got)), len(got) - len(set(got)), yes(got == sorted(got) or None), stored(host, port, jid, password)), flush=True)
    d.s.close()

    # a device that reads nothing: a megabyte handed over to it, six more on the way; it holds up nobody's messages to another
    leave("full", 700)
    chat(s, jid, "full", range(700, 701), 100)
    dead = Session(host, port, jid, password)
    come_online(dead)
    time.sleep(0.5)
    for n in range(12):
        chat(s, jid, "flood", range(n * 100, n * 100 + 100), 5000)
    c = Session(host, port, jid, password)
    start = time.time()
    come_online(c)
    other = Session(host, port, sender, sender_password)
    chat(other, jid, "past", [0])
    while not numbers(c.events[-1:], "past"):
        el = c.s.read(20)
        if el is None:
            break
        c.events.append(el)
    print("beside a device that reads nothing: %s after %.2f s" % (numbers(c.events[-1:], "past") or "nothing", time.time() - start), flush=True)
    dead.s.sock.close()
    other.s.close()
    c.drain(3)
    c.s.close()
    time.sleep(1)
    c = Session(host, port, jid, password)
    come_online(c)
    c.drain(3)
    c.s.close()

    many = int(many)
    leave("many", many)
    c = Session(host, port, jid, password)
    start = time.time()
    come_online(c)
    while len(numbers(c.events[-1:], "many")) == 0 or numbers(c.events[-1:], "many")[0] != many - 1:
        el = c.s.read(30)
        if el is None:
            break
        c.events.append(el)
    got = numbers(c.events, "many")
    print("%d waited: got %d, %d twice, in order %s, in %.2f s, kept %s" % (many, len(set(got)), len(got) - len(set(got)),
          yes(got == sorted(got) or None), time.time() - start, stored(host, port, jid, password)), flush=True)
    c.s.close()
    s.s.close()


if __name__ == "__main__":
    cmd, args = sys.argv[1], sys.argv[2:]
    if cmd == "mechs" and len(args) >= 5:
        mechs(args[0], int(args[1]), *args[2:])
    elif cmd in ("foreignroom", "late", "handover", "forgedid", "private", "lastitem", "resets") and len(args) in (5, 6, 7, 8):
        globals()[cmd](args[0], int(args[1]), *args[2:])
    elif cmd == "openlist" and len(args) == 6:
        openlist(args[0], int(args[1]), *args[2:])
    elif cmd == "offer" and len(args) in (3, 4):
        offer(args[0], int(args[1]), args[2], *map(int, args[3:]))
    elif cmd in ("cinvite", "pclients", "mammuc") and len(args) == (6 if cmd == "mammuc" else 4):
        globals()[cmd](args[0], int(args[1]), *args[2:])
    elif cmd in ("pepput", "comptry", "bookmark", "compraw", "fleet") and len(args) >= (7 if cmd == "pepput" else 5) or \
            (cmd, len(args)) in (("refuse", 6), ("pepids", 5), ("steady", 5), ("s2splain", 4), ("upload1", 6), ("ownroom", 7), ("stanzaid", 7), ("roomhistory", 6),
                                 ("noproof", 5), ("firstblock", 6), ("moderate", 7), ("anonhold", 5), ("wsguest", 4), ("grants", 5)):
        globals()[cmd](args[0], int(args[1]), *args[2:])
    elif cmd == "s2s" and len(args) >= 6:
        s2s(args[0], int(args[1]), *args[2:])
    elif cmd == "fetch" and len(args) == 2:
        fetch(*args)
    elif cmd == "turn" and len(args) in (4, 5, 6):
        turn(args[0], int(args[1]), *args[2:])
    elif cmd == "login" and len(args) == 5:
        login_steps(args[0], int(args[1]), *args[2:])
    elif cmd == "pwlate" and len(args) == 5:
        pwlate(args[0], int(args[1]), *args[2:])
    elif cmd == "pwends" and len(args) == 6:
        pwends(args[0], int(args[1]), *args[2:])
    elif cmd == "pwbegun" and len(args) == 6:
        pwbegun(args[0], int(args[1]), *args[2:])
    elif cmd == "webtoken" and len(args) == 6:
        webtoken(args[0], int(args[1]), args[2], int(args[3]), *args[4:])
    elif cmd in ("token", "tokenlogin", "archive") and len(args) == 5:
        {"token": token, "tokenlogin": tokenlogin, "archive": archive}[cmd](args[0], int(args[1]), *args[2:])
    elif cmd == "services" and len(args) == 4:
        services(args[0], int(args[1]), *args[2:])
    elif cmd == "burst" and len(args) in (8, 9):
        burst(args[0], int(args[1]), *args[2:])
    elif cmd == "send" and len(args) >= 6:
        send(args[0], int(args[1]), *args[2:])
    elif cmd == "mamfill" and len(args) == 7:
        mamfill(args[0], int(args[1]), *args[2:])
    elif cmd == "keep" and len(args) == 4:
        keep(args[0], int(args[1]), *args[2:])
    elif cmd == "held" and len(args) == 4:
        held(args[0], int(args[1]), *args[2:])
    elif cmd == "publish1" and len(args) == 6:
        publish1(args[0], int(args[1]), *args[2:])
    elif cmd == "pepquota" and len(args) in (4, 5, 6):
        pepquota(args[0], int(args[1]), *args[2:4], *[int(a) for a in args[4:]])
    elif cmd == "capslost" and len(args) == 4:
        capslost(args[0], int(args[1]), *args[2:])
    elif cmd == "peplast" and len(args) == 3:
        peplast(args[0], int(args[1]), args[2])
    elif cmd == "upload" and len(args) >= 6:
        upload(args[0], int(args[1]), *args[2:])
    elif cmd == "slots" and len(args) >= 7:
        slots(args[0], int(args[1]), *args[2:])
    elif cmd == "delfile" and len(args) == 9:
        delfile(args[0], int(args[1]), *args[2:])
    elif cmd == "compslots" and len(args) >= 8:
        compslots(args[0], int(args[1]), *args[2:])
    elif cmd == "raw" and len(args) >= 5:
        raw(args[0], int(args[1]), *args[2:])
    elif cmd == "kinds" and len(args) == 5:
        kinds(args[0], int(args[1]), *args[2:])
    elif cmd == "quiet" and len(args) == 6:
        quiet(args[0], int(args[1]), *args[2:])
    elif cmd == "room" and len(args) == 6:
        room(args[0], int(args[1]), *args[2:])
    elif cmd == "guest" and len(args) in (7, 8):
        guest(args[0], int(args[1]), *args[2:])
    elif cmd == "anon" and len(args) == 4 and args[3] in ("pow", "nopow", "wrong"):
        anon(args[0], int(args[1]), *args[2:])
    elif cmd == "anonidle" and len(args) == 4:
        anonidle(args[0], int(args[1]), *args[2:])
    elif cmd == "anon2" and len(args) == 4 and args[3] in ("pow", "nopow", "wrong"):
        anon2(args[0], int(args[1]), *args[2:])
    elif cmd == "nouser2" and len(args) == 4:
        nouser2(args[0], int(args[1]), *args[2:])
    elif cmd == "sasl2offer" and len(args) == 3:
        sasl2offer(args[0], int(args[1]), args[2])
    elif cmd == "anonflood" and len(args) == 4:
        anonflood(args[0], int(args[1]), *args[2:])
    elif cmd == "mucroom" and len(args) == 6:
        mucroom(args[0], int(args[1]), *args[2:])
    elif cmd == "muxlevel" and len(args) == 7:
        muxlevel(args[0], int(args[1]), *args[2:])
    elif cmd == "muxroom" and len(args) == 6:
        muxroom(args[0], int(args[1]), *args[2:])
    elif cmd == "muxlink" and len(args) == 8:
        muxlink(args[0], int(args[1]), *args[2:])
    elif cmd == "renameroom" and len(args) == 6:
        renameroom(args[0], int(args[1]), *args[2:])
    elif cmd == "webroom" and len(args) in (7, 8):
        webroom(args[0], int(args[1]), *args[2:])
    elif cmd == "webregister" and len(args) == 5:
        webregister(args[0], int(args[1]), *args[2:])
    elif cmd == "websub" and len(args) == 6:
        websub(args[0], int(args[1]), *args[2:])
    elif cmd == "powroom" and len(args) in (7, 9):
        powroom(args[0], int(args[1]), *args[2:])
    elif cmd == "roomraw" and len(args) >= 7:
        roomraw(args[0], int(args[1]), *args[2:])
    elif cmd == "groupchat" and len(args) in (7, 8):
        groupchat(args[0], int(args[1]), *args[2:])
    elif cmd == "component" and len(args) in (4, 6):
        component(args[0], int(args[1]), *args[2:])
    elif cmd == "gateway" and len(args) == 6:
        gateway(args[0], int(args[1]), *args[2:])
    elif cmd == "privcomp" and len(args) == 5:
        privcomp(args[0], int(args[1]), *args[2:])
    elif cmd == "proxy65" and len(args) == 7:
        proxy65(args[0], int(args[1]), *args[2:])
    elif cmd == "call" and len(args) == 5:
        call(args[0], int(args[1]), *args[2:])
    elif cmd == "subscribe" and len(args) == 8:
        subscribe(args[0], int(args[1]), *args[2:])
    elif cmd == "block" and len(args) == 5:
        block(args[0], int(args[1]), *args[2:])
    elif cmd == "appserver" and len(args) == 5:
        appserver(args[0], int(args[1]), *args[2:])
    elif cmd == "push" and len(args) >= 8:
        push(args[0], int(args[1]), *args[2:])
    elif cmd == "register" and len(args) in (5, 6):
        register(args[0], int(args[1]), *args[2:])
    elif cmd == "invitereg" and len(args) == 6:
        invitereg(args[0], int(args[1]), *args[2:])
    elif cmd == "unregister" and len(args) == 4:
        unregister(args[0], int(args[1]), *args[2:])
    elif cmd == "cam" and len(args) == 6:
        cam(args[0], int(args[1]), *args[2:])
    elif cmd == "wsscram" and len(args) == 6:
        wsscram(args[0], int(args[1]), *args[2:])
    elif cmd == "blocked" and len(args) == 5:
        blocked(args[0], int(args[1]), *args[2:])
    elif cmd == "bounces" and len(args) == 7:
        bounces(args[0], int(args[1]), *args[2:])
    elif (cmd, len(args)) in (("closedroom", 7), ("roommembers", 5)):
        globals()[cmd](args[0], int(args[1]), *args[2:])
    elif cmd == "atonce" and len(args) == 5:
        atonce(args[0], int(args[1]), *args[2:])
    elif cmd == "hangup" and len(args) == 5:
        hangup(args[0], int(args[1]), *args[2:])
    elif cmd == "wrongs" and len(args) == 5:
        wrongs(args[0], int(args[1]), *args[2:])
    elif cmd == "roster" and len(args) in (4, 6):
        roster(args[0], int(args[1]), *args[2:])
    elif cmd == "classic" and len(args) == 5:
        classic(args[0], int(args[1]), *args[2:])
    elif cmd == "inbox" and len(args) == 5:
        inbox(args[0], int(args[1]), args[2], args[3], float(args[4]))
    elif cmd == "recv" and len(args) == 5:
        recv(args[0], int(args[1]), *args[2:])
    elif cmd == "phone" and len(args) >= 8 and args[6] in ("sm", "csi", "nosm", "noenable", "healthy"):
        phone(args[0], int(args[1]), *args[2:])
    elif cmd == "idle" and len(args) == 6 and args[4] in ("answer", "mute", "mute-sm"):
        idle(args[0], int(args[1]), *args[2:])
    elif cmd == "deaf" and len(args) == 6:
        deaf(args[0], int(args[1]), *args[2:])
    elif cmd == "fenable" and len(args) >= 7 and (args[6] in ("offline", "hibernate") or args[6].startswith(("frozen:", "resumed:", "cut:"))):
        fenable(args[0], int(args[1]), *args[2:])
    elif cmd == "fsend" and len(args) >= 6:
        fsend(args[0], int(args[1]), *args[2:])
    elif cmd == "compsend" and len(args) == 7:
        compsend(args[0], int(args[1]), *args[2:])
    elif cmd == "fmuc" and len(args) >= 6:
        fmuc(args[0], int(args[1]), *args[2:])
    elif cmd == "fread" and len(args) == 6:
        fread(args[0], int(args[1]), *args[2:])
    elif cmd == "xchat" and len(args) == 8:
        xchat(int(args[0]), *args[1:])
    elif cmd == "xmuc" and len(args) == 11:
        xmuc(int(args[0]), *args[1:])
    elif cmd == "mucafter" and len(args) == 9:
        mucafter(int(args[0]), *args[1:])
    elif cmd == "waiting" and len(args) == 6:
        waiting(args[0], int(args[1]), *args[2:])
    elif cmd == "acked" and len(args) == 6:
        acked(args[0], int(args[1]), args[2], int(args[3]), int(args[4]), float(args[5]))
    elif cmd == "hold" and len(args) >= 5:
        hold(args[0], int(args[1]), *args[2:])
    elif cmd == "xwebroom" and len(args) == 7:
        xwebroom(args[0], int(args[1]), *args[2:])
    elif cmd == "xwebreg" and len(args) == 5:
        xwebreg(*args)
    elif cmd == "iqto" and len(args) == 7:
        iqto(args[0], int(args[1]), *args[2:])
    elif cmd == "iqxml" and len(args) == 7:
        iqto(args[0], int(args[1]), *args[2:], whole=True)
    elif cmd == "xguest" and len(args) == 8:
        xguest(int(args[0]), *args[1:])
    elif cmd == "xroster" and len(args) == 9:
        xroster(int(args[0]), args[1], args[2], int(args[3]), *args[4:])
    elif cmd == "tgupdate" and len(args) == 5:
        tgupdate(args[0], int(args[1]), *args[2:])
    elif cmd == "pepnodes" and len(args) == 6:
        pepnodes(args[0], int(args[1]), *args[2:])
    elif cmd == "cert" and len(args) >= 3:
        cert(int(args[0]), *args[1:])
    elif cmd == "iqset" and len(args) == 6:
        iqset(args[0], int(args[1]), *args[2:])
    elif cmd == "features" and len(args) == 5:
        features(args[0], int(args[1]), *args[2:])
    elif cmd == "leaves" and len(args) == 7:
        leaves(args[0], int(args[1]), *args[2:])
    elif cmd == "finds" and len(args) == 5:
        finds(args[0], int(args[1]), *args[2:])
    elif cmd == "info" and len(args) == 5:
        info(args[0], int(args[1]), *args[2:])
    elif cmd == "avatar" and len(args) == 7:
        avatar(args[0], int(args[1]), *args[2:])
    elif cmd == "stubcomp" and len(args) == 5:
        stubcomp(args[0], int(args[1]), *args[2:])
    else:
        sys.exit(__doc__)
