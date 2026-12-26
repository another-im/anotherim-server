#!/usr/bin/env python3
"""The plain XMPP client of the migration's rig (tests/migrate.sh): what an
old client does with the password it has always had. SASL1 SCRAM-SHA-1 over
direct TLS, no SASL2, unless a command says so. Built on tests/xmpp-client.py,
which lies beside it as xmpp_client.py.

Usage: client.py COMMAND HOST PORT JID PASSWORD ARGS..., one of

  login                      `login: accepted` or `refused CONDITION`
  roster                     a line a contact: jid name subscription ask groups
  contact JID NAME GROUP...  names a contact and puts it into groups
  archive [WHERE] [PAGE]     one's own, or a room's: every message, a page at a time: id time from body
  ids WHERE BODY             the archive id of the message with BODY
  item JID NODE [ID]         the items one is given, or the error
  offline                    the messages that come at sign-in
  blocked                    the block list
  room ROOM NICK [PASSWORD]  joins: `joined AFFILIATION ROLE`, the statuses, the subject, the history; or the error
  info JID                   its features and identities
  say TO TYPE BODY           sends one message (groupchat: joins as the user's name first)
  hear SECONDS               the messages that come
  sees SECONDS               whose presence comes
  stay ROOM NICK SECONDS     joins, and the room's new messages
  write TO N SECONDS         N numbered messages, one every SECONDS
  publish NODE ID XML MODEL  an item of PEP
  block JID
  get URL HOST               (instead of a server) `STATUS BODY` of a file, HOST in the header
  token                      SASL2 by SCRAM-SHA-1, and the FAST token given
  fast TOKEN                 signs in with it
  upgrade                    SASL2 by SCRAM-SHA-1 with the upgrade to SCRAM-SHA-256 (XEP-0480)
  login256                   SASL2 by SCRAM-SHA-256

client.py serve DIR: the commands others leave in DIR, for ever, each in a
process of its own, since a container a command is slow: NAME.do has the
arguments, a NUL after each; its output goes into NAME.out, its status at the
end into NAME.rc.
"""
import base64, hashlib, hmac, os, signal, subprocess, sys, time, traceback, urllib.error, urllib.request, uuid
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape, quoteattr
import xmpp_client as x

SASL = "urn:ietf:params:xml:ns:xmpp-sasl"
AGENT = "7e2b7c3e-7a55-4a2c-9d5e-000000000001"


class Scram1(x.Scram):
    """SCRAM-SHA-1, the client's side."""
    algo = "sha1"

    def final(self, server_first):
        a = dict(kv.split("=", 1) for kv in server_first.split(","))
        self.salted = hashlib.pbkdf2_hmac(self.algo, self.password.encode(), base64.b64decode(a["s"]), int(a["i"]))
        key = hmac.new(self.salted, b"Client Key", self.algo).digest()
        bare = "c=%s,r=%s" % (base64.b64encode(b"n,,").decode(), a["r"])
        sig = hmac.new(hashlib.new(self.algo, key).digest(), ",".join([self.bare, server_first, bare]).encode(), self.algo).digest()
        return bare + ",p=" + base64.b64encode(bytes(p ^ q for p, q in zip(key, sig))).decode()


class Client:
    def __init__(self, host, port, jid, password, presence=True, resource="old"):
        self.jid, (user, self.domain) = jid, jid.split("@", 1)
        self.s = s = x.Stream(host, int(port), self.domain)
        s.expect("{http://etherx.jabber.org/streams}features")
        scram = Scram1(user, password)
        s.write("<auth xmlns='%s' mechanism='SCRAM-SHA-1'>%s</auth>" % (SASL, x.b64(scram.first)))
        el = s.read()
        if el is not None and el.tag == x.q(SASL, "challenge"):
            s.write("<response xmlns='%s'>%s</response>" % (SASL, x.b64(scram.final(base64.b64decode(el.text).decode()))))
            el = s.read()
        if el is None or el.tag != x.q(SASL, "success"):
            raise x.Refused(" ".join(c.tag.split("}")[1] for c in el if not c.tag.endswith("}text")) if el is not None else "no answer")
        s.open()
        s.expect("{http://etherx.jabber.org/streams}features")
        self.seen = []
        self.iq("set", "", "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><resource>%s</resource></bind>" % resource)
        self.iq("set", "", "<session xmlns='urn:ietf:params:xml:ns:xmpp-session'/>")
        if presence:
            s.write("<presence/>")

    def iq(self, kind, to, payload):
        """The answer; what else comes meanwhile is kept in self.seen."""
        id_ = uuid.uuid4().hex
        self.s.write("<iq type='%s' id='%s'%s>%s</iq>" % (kind, id_, " to=%s" % quoteattr(to) if to else "", payload))
        while True:
            el = self.s.read(60)
            if el is None:
                raise RuntimeError("no answer")
            if el.tag == x.q(x.NS_CLIENT, "iq") and el.get("id") == id_:
                return el
            self.seen.append(el)

    def wait(self, seconds):
        end = time.time() + seconds
        while time.time() < end:
            el = self.s.read(max(0.1, end - time.time()))
            if el is not None:
                self.seen.append(el)
        return self.seen


def body(m):
    b = m.find(x.q(x.NS_CLIENT, "body"))
    return (b.text or "").replace("\n", "\\n") if b is not None else ""


def pages(c, where, size):
    """[(id, stamp, message)] of an archive, every page asked for."""
    after, out = None, []
    while True:
        rsm = "<max>%d</max>%s" % (size, "<after>%s</after>" % escape(after) if after else "")
        c.seen = []
        r = c.iq("set", where, "<query xmlns='urn:xmpp:mam:2'><set xmlns='http://jabber.org/protocol/rsm'>%s</set></query>" % rsm)
        if r.get("type") != "result":
            raise x.Refused(x.outcome(r))
        got = []
        for el in c.seen:
            res = el.find("{urn:xmpp:mam:2}result")
            if res is not None:
                f = res.find("{urn:xmpp:forward:0}forwarded")
                got.append((res.get("id"), f.find("{urn:xmpp:delay}delay").get("stamp"), f.find(x.q(x.NS_CLIENT, "message"))))
        out += got
        fin = r.find("{urn:xmpp:mam:2}fin")
        if not got or fin.get("complete") == "true":
            return out
        after = got[-1][0]


def show_archive(c, where="", size=50):
    for id_, stamp, m in pages(c, where, int(size)):
        ref = next((e.get("id") for e in m if e.tag.split("}")[1] in ("reply", "reactions")), "")
        print("%s %s %s%s %s" % (id_, stamp, m.get("from"), " ->" + ref if ref else "", body(m)), flush=True)


def room(c, jid, nick, password=""):
    c.s.write("<presence to=%s><x xmlns='http://jabber.org/protocol/muc'>%s</x></presence>"
              % (quoteattr(jid + "/" + nick), "<password>%s</password>" % escape(password) if password else ""))
    muc = "{http://jabber.org/protocol/muc#user}"
    joined = False
    end = time.time() + 15
    lines = []
    while time.time() < end:
        el = c.s.read(max(0.1, end - time.time()))
        if el is None:
            break
        frm = el.get("from") or ""
        if not frm.startswith(jid):
            continue
        if el.tag == x.q(x.NS_CLIENT, "presence"):
            if el.get("type") == "error":
                print("refused %s" % x.outcome(el), flush=True)
                return False
            u = el.find(muc + "x")
            codes = [s.get("code") for s in u.iter(muc + "status")] if u is not None else []
            if "110" in codes:
                item = u.find(muc + "item")
                print("joined %s %s" % (item.get("affiliation"), item.get("role")))
                print("statuses %s" % " ".join(sorted(codes)))
                joined, end = True, time.time() + 3
        elif el.tag == x.q(x.NS_CLIENT, "message"):
            subject = el.find(x.q(x.NS_CLIENT, "subject"))
            if subject is not None and not body(el):
                lines.append("subject %s" % (subject.text or ""))
            else:
                lines.append("history %s %s" % (frm.split("/", 1)[-1], body(el)))
    print("\n".join(lines) if joined else "no answer", flush=True)
    return joined


def main(cmd, host, port, jid, password, *args):
    if cmd == "login":
        try:
            # (a resource of its own: of two sign-ins with the same one on two nodes within a second ejabberd may close
            # the newer, since it orders sessions by the second and then by a counter each node has for itself)
            Client(host, port, jid, password, resource="login-" + uuid.uuid4().hex[:8])
            print("login: accepted")
        except x.Refused as e:
            print("login: refused %s" % e)
        return
    if cmd in ("token", "fast", "upgrade", "login256"):
        user = jid.split("@", 1)[0]
        try:
            if cmd == "fast":
                x.sasl2_token(host, int(port), jid, args[0], AGENT)
            elif cmd == "login256":
                x.sasl2_password(host, int(port), jid, password, AGENT)
            elif cmd == "token":
                scram = Scram1(user, password)
                _, ok = x.sasl2(host, int(port), jid, "SCRAM-SHA-1", scram.first, scram.final,
                                "<request-token xmlns='%s' mechanism='HT-SHA-256-NONE'/>" % x.NS_FAST, AGENT)
                print("token %s" % ok.find(x.q(x.NS_FAST, "token")).get("token"))
            else:
                upgrade(host, int(port), jid, password)
            print("login: accepted")
        except x.Refused as e:
            print("login: refused %s" % e)
        return
    c = Client(host, port, jid, password, presence=cmd in ("offline", "hear", "room", "say", "stay", "write", "sees"))
    if cmd == "roster":
        r = c.iq("get", "", "<query xmlns='jabber:iq:roster'/>")
        for i in sorted(r.iter("{jabber:iq:roster}item"), key=lambda i: i.get("jid")):
            print("%s|%s|%s|%s|%s" % (i.get("jid"), i.get("name") or "", i.get("subscription"), i.get("ask") or "",
                                      ",".join(sorted(g.text for g in i))))
    elif cmd == "contact":
        print(x.outcome(c.iq("set", "", "<query xmlns='jabber:iq:roster'><item jid=%s name=%s>%s</item></query>"
                             % (quoteattr(args[0]), quoteattr(args[1]), "".join("<group>%s</group>" % escape(g) for g in args[2:])))))
    elif cmd == "archive":
        try:
            show_archive(c, *args)
        except x.Refused as e:
            print("refused %s" % e)
    elif cmd == "ids":
        print("\n".join(i for i, _, m in pages(c, args[0], 100) if body(m) == args[1]))
    elif cmd == "item":
        r = c.iq("get", args[0], "<pubsub xmlns='http://jabber.org/protocol/pubsub'><items node=%s>%s</items></pubsub>"
                 % (quoteattr(args[1]), "<item id=%s/>" % quoteattr(args[2]) if len(args) > 2 else ""))
        if r.get("type") != "result":
            print(x.outcome(r))
        for i in r.iter("{http://jabber.org/protocol/pubsub}item"):
            print("item %s %s" % (i.get("id"), ET.tostring(i[0], encoding="unicode") if len(i) else ""))
    elif cmd == "offline":
        for m in c.wait(4):
            if m.tag == x.q(x.NS_CLIENT, "message") and body(m):
                print("message %s" % body(m))
    elif cmd == "blocked":
        r = c.iq("get", "", "<blocklist xmlns='urn:xmpp:blocking'/>")
        print("\n".join(sorted(i.get("jid") for i in r.iter("{urn:xmpp:blocking}item"))))
    elif cmd == "room":
        room(c, *args)
    elif cmd == "info":
        r = c.iq("get", args[0], "<query xmlns='http://jabber.org/protocol/disco#info'/>")
        print(x.outcome(r))
        for e in r.iter("{http://jabber.org/protocol/disco#info}feature"):
            print("feature %s" % e.get("var"))
    elif cmd == "say":
        to, kind, text = args
        if kind == "groupchat" and not room(c, to, jid.split("@")[0]):
            sys.exit(1)
        c.s.write("<message to=%s type='%s' id='%s'><body>%s</body></message>" % (quoteattr(to), kind, uuid.uuid4().hex, escape(text)))
        c.iq("get", "", "<ping xmlns='urn:xmpp:ping'/>")
        for m in c.wait(1):
            if m.get("type") == "error":
                print("error %s" % x.outcome(m))
        print("said")
    elif cmd == "hear":
        print("listening", flush=True)
        for m in c.wait(float(args[0])):
            if m.tag == x.q(x.NS_CLIENT, "message") and body(m):
                print("message %s %s" % (m.get("from"), body(m)))
    elif cmd == "sees":
        for p in c.wait(float(args[0])):
            if p.tag == x.q(x.NS_CLIENT, "presence") and not p.get("type"):
                print("presence %s" % p.get("from"))
    elif cmd == "stay":
        jid_, nick, seconds = args
        if not room(c, jid_, nick):
            sys.exit(1)
        print("listening", flush=True)
        c.seen = []
        for m in c.wait(float(seconds)):
            if m.tag == x.q(x.NS_CLIENT, "message") and body(m):
                print("message %s %s" % (m.get("from"), body(m)))
    elif cmd == "write":
        to, n, gap = args
        for i in range(int(n)):
            c.s.write("<message to=%s type='chat' id='%s'><body>number %d</body></message>" % (quoteattr(to), uuid.uuid4().hex, i))
            c.wait(float(gap))
        c.iq("get", "", "<ping xmlns='urn:xmpp:ping'/>")
        print("written", flush=True)
    elif cmd == "publish":
        node, id_, payload, model = args
        print(x.outcome(c.iq("set", "", "<pubsub xmlns='http://jabber.org/protocol/pubsub'><publish node=%s><item id=%s>%s</item></publish>"
                             "<publish-options><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE' type='hidden'>"
                             "<value>http://jabber.org/protocol/pubsub#publish-options</value></field><field var='pubsub#access_model'>"
                             "<value>%s</value></field></x></publish-options></pubsub>" % (quoteattr(node), quoteattr(id_), payload, model))))
    elif cmd == "block":
        print(x.outcome(c.iq("set", "", "<block xmlns='urn:xmpp:blocking'><item jid=%s/></block>" % quoteattr(args[0]))))
    else:
        sys.exit(__doc__)


def upgrade(host, port, jid, password):
    """XEP-0480: signs in with SHA-1 and gives the server the SHA-256 form."""
    ns, up = x.NS_SASL2, "urn:xmpp:scram-upgrade:0"
    scram = Scram1(jid.split("@", 1)[0], password)
    s = x.Stream(host, port, jid.split("@", 1)[1], jid)
    s.expect("{http://etherx.jabber.org/streams}features")
    s.write("<authenticate xmlns='%s' mechanism='SCRAM-SHA-1'><initial-response>%s</initial-response>"
            "<upgrade xmlns='urn:xmpp:sasl:upgrade:0'>UPGR-SCRAM-SHA-256</upgrade></authenticate>" % (ns, x.b64(scram.first)))
    while True:
        el = s.read()
        if el.tag == x.q(ns, "challenge"):
            s.write("<response xmlns='%s'>%s</response>" % (ns, x.b64(scram.final(base64.b64decode(el.text).decode()))))
        elif el.tag == x.q(ns, "continue"):
            s.write("<next xmlns='%s' task='UPGR-SCRAM-SHA-256'/>" % ns)
        elif el.tag == x.q(ns, "task-data"):
            salt = el.find("{%s}salt" % up)
            salted = hashlib.pbkdf2_hmac("sha256", password.encode(), base64.b64decode(salt.text), int(salt.get("iterations")))
            s.write("<task-data xmlns='%s'><hash xmlns='%s'>%s</hash></task-data>" % (ns, up, x.b64(salted)))
        elif el.tag == x.q(ns, "success"):
            return
        else:
            raise x.Refused(ET.tostring(el).decode())


def serve(where):
    signal.signal(signal.SIGCHLD, signal.SIG_IGN)
    while True:
        for f in os.listdir(where):
            if not f.endswith(".do"):
                continue
            name = os.path.join(where, f[:-3])
            with open(name + ".do", encoding="utf-8") as g:
                args = g.read().split("\0")[:-1]
            os.remove(name + ".do")
            if os.fork():
                continue
            rc = 1
            try:
                out = os.open(name + ".out", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644)
                os.dup2(out, 1)
                os.dup2(out, 2)
                if args[0] == "get":
                    try:
                        with urllib.request.urlopen(urllib.request.Request(args[1], headers={"Host": args[2]}), timeout=30) as r:
                            print(r.status, r.read().decode().rstrip("\n"))
                    except urllib.error.HTTPError as e:
                        print(e.code)
                    sys.exit(0)
                rc = subprocess.call([sys.executable, "/c/xmpp_client.py"] + args[1:]) if args[0] == "plain" else main(*args) or 0
            except SystemExit as e:
                rc = e.code if isinstance(e.code, int) else 1
            except BaseException:
                traceback.print_exc()
            finally:
                sys.stdout.flush()
                with open(name + ".tmp", "w") as g:
                    g.write(str(rc))
                os.rename(name + ".tmp", name + ".rc")
                os._exit(0)
        time.sleep(0.05)


if __name__ == "__main__":
    if sys.argv[1:2] == ["serve"]:
        serve(sys.argv[2])
    if len(sys.argv) < 6:
        sys.exit(__doc__)
    main(*sys.argv[1:])
