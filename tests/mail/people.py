#!/usr/bin/env python3
"""people.py serve DOMAIN SERVER: the people of tests/mail.sh, in one process
that stays: users of DOMAIN with a plain XMPP client (tests/xmpp-client.py)
and with a mail program, somebody at peer.test with the real Delta Chat core
and with a mail program, and the operator's TLS proxy for the uploads.
people.py do CODE: runs CODE there (Python, with the names below) and prints
what its last expression gives. people.py guess HOST USER COUNT [RIGHT]:
wrong passwords over IMAP from this container's address, then the right one."""
import ast, hashlib, imaplib, importlib.util, json, os, poplib, smtplib, socket, ssl, sys, threading, time, traceback
import email.message, email.utils, urllib.request
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape, quoteattr

CA = "/pki/ca.pem"
TLS = ssl.create_default_context(cafile=CA)
OOB = "{jabber:x:oob}x/{jabber:x:oob}url"


def imap(user, password, host=None):
    """`yes`, or how the sign-in was refused: `no` for a wrong password or a bound, else the words."""
    try:
        i = imaplib.IMAP4_SSL(host or HOST[user.split("@")[1]], 993, ssl_context=TLS, timeout=60)
        i.login(user, password)
        i.logout()
        return "yes"
    except imaplib.IMAP4.error as e:
        return "no" if "AUTHENTICATIONFAILED" in str(e) else "unclear: " + str(e)


def pop(user, password):
    p = poplib.POP3_SSL(HOST[user.split("@")[1]], 995, context=TLS, timeout=60)
    try:
        p.user(user), p.pass_(password)
        return "yes"
    except poplib.error_proto as e:
        return "no" if "AUTH" in str(e) else "unclear: " + str(e)


def box(user, password, subject, folder="INBOX"):
    """The mails with SUBJECT in the mailbox, whole."""
    i = imaplib.IMAP4_SSL(HOST[user.split("@")[1]], 993, ssl_context=TLS, timeout=60)
    i.login(user, password)
    if i.select(folder, readonly=True)[0] != "OK":
        return []
    found = i.search(None, 'SUBJECT "%s"' % subject)[1][0].split()
    mails = [i.fetch(n, "(BODY.PEEK[])")[1][0][1].decode("utf-8", "replace") for n in found]
    i.logout()
    return mails


def mail(user, password, to, subject, body, attach=0):
    """Sent as a mail program does: port 465, signed in."""
    m = email.message.EmailMessage()
    m["From"], m["To"], m["Subject"] = user, to, subject
    m["Date"], m["Message-ID"] = email.utils.formatdate(), email.utils.make_msgid(domain=user.split("@")[1])
    m.set_content(body)
    if attach:
        m.add_attachment(blob(attach), maintype="application", subtype="octet-stream", filename="blob.bin")
    try:
        with smtplib.SMTP_SSL(HOST[user.split("@")[1]], 465, timeout=60, context=TLS) as s:
            s.login(user, password)
            s.send_message(m)
        return "sent"
    except smtplib.SMTPException as e:
        return "%s %s" % (type(e).__name__, e)


def relay(host, sender, to):
    """Whether HOST takes a mail for a stranger on port 25, unsigned in."""
    with smtplib.SMTP(host, 25, timeout=60) as s:
        s.ehlo("mail.peer.test")
        s.mail(sender)
        return "%d" % s.rcpt(to)[0]


def forge(user, password, sender, to):
    """What becomes of a mail that names SENDER, from somebody signed in as USER."""
    try:
        with smtplib.SMTP_SSL(HOST[user.split("@")[1]], 465, timeout=60, context=TLS) as s:
            s.login(user, password)
            s.sendmail(sender, to, "From: %s\r\nTo: %s\r\nSubject: forged\r\n\r\nx" % (sender, to))
        return "taken"
    except smtplib.SMTPException as e:
        return "refused %s" % e


def at(address, gateway="delta"):
    """The JID of a mail address at the gateway's name."""
    return "%s@%s.%s" % (address.replace("@", "\\40"), gateway, DOMAIN)


def blob(n):
    return hashlib.shake_256(b"mail").digest(n)


def digest(b):
    return "%d %s" % (len(b), hashlib.sha256(b).hexdigest()[:16])


def until(f, seconds=90):
    end = time.time() + seconds
    while True:
        try:
            x = f()
        except Exception as e:
            x, last = None, e
        if x or time.time() > end:
            return x
        time.sleep(0.5)


class User(threading.Thread):
    """An account with a plain client that stays online, comes back after the
    server went away, and lets everybody be a contact who asks."""

    def __init__(self, name):
        super().__init__(daemon=True)
        self.jid, self.password = "%s@%s" % (name, DOMAIN), "secret-" + name
        self.got, self.s, self.up, self.n, self.answers = [], None, False, 0, {}
        self.since = 0      # when this client was last signed in
        self.start()

    def run(self):
        while True:
            try:
                self.s, _ = x.sasl2_password(SERVER, 5223, self.jid, self.password, "%032x" % id(self))
                self.s.write("<presence/>")
                self.up, self.since = True, time.time()
                quiet = 0
                while True:
                    el = self.s.read(20)
                    if el is None:      # a silent stream is asked, as clients do
                        quiet += 1
                        if quiet > 1:
                            raise EOFError("silent")
                        self.s.write("<iq type='get' id='ping%d'><ping xmlns='urn:xmpp:ping'/></iq>" % time.time())
                        continue
                    quiet = 0
                    self.handle(el)
            except Exception as e:
                self.up = False
                self.got.append(("gone", "", str(e), ""))
                time.sleep(1)

    def handle(self, el):
        kind, from_ = el.tag.split("}")[1], el.get("from") or ""
        bare = from_.split("/")[0]
        if kind == "presence" and el.get("type") == "subscribe":
            self.s.write("<presence type='subscribed' to=%s/><presence type='subscribe' to=%s/>" % (quoteattr(bare), quoteattr(bare)))
        elif kind == "iq" and el.get("type") in ("get", "set"):
            self.s.write("<iq type='%s' id=%s to=%s/>" % ("result", quoteattr(el.get("id") or "x"), quoteattr(from_ or DOMAIN)))
        elif kind == "iq":
            self.answers[el.get("id")] = el
        elif kind == "message":
            invite = el.find("{jabber:x:conference}x")
            if invite is None:
                invite = el.find("{http://jabber.org/protocol/muc#user}x/{http://jabber.org/protocol/muc#user}invite")
            body = el.findtext("{jabber:client}body")
            if body is not None or invite is not None or el.get("type") == "error":
                self.got.append((el.get("type") or "normal", from_, body or "", el.findtext(OOB) or (invite is not None and (invite.get("jid") or from_)) or ""))

    def write(self, xml):
        assert until(lambda: self.up, 90), "%s is not online" % self.jid
        self.s.write(xml)

    def ask(self, payload, type_="get", to=None):
        self.n += 1
        id_ = "q%d" % self.n
        self.write("<iq type='%s' id='%s'%s>%s</iq>" % (type_, id_, " to=%s" % quoteattr(to) if to else "", payload))
        return until(lambda: self.answers.get(id_), 60)

    def say(self, to, body, type_="chat", oob=False):
        self.n += 1
        self.write("<message to=%s type='%s' id='m%d-%d'><body>%s</body>%s</message>" % (
            quoteattr(to), type_, self.n, time.time(), escape(body), "<x xmlns='jabber:x:oob'><url>%s</url></x>" % escape(body) if oob else ""))
        return "said"

    def has(self, text, from_="", type_=""):
        """How often a message with TEXT in it came."""
        return sum(1 for t, f, b, u in self.got if text in b + " " + u and f.startswith(from_) and t.startswith(type_))

    def upload(self, data, name="blob.bin"):
        """A file put into the server's upload service through the proxy; its link."""
        r = self.ask("<request xmlns='urn:xmpp:http:upload:0' filename='%s' size='%d' content-type='application/octet-stream'/>" % (name, len(data)), to=UPLOAD)
        n = "{urn:xmpp:http:upload:0}"
        slot = r.find(n + "slot")
        put = slot.find(n + "put")
        q = urllib.request.Request(put.get("url"), data=data, method="PUT", headers={"Content-Type": "application/octet-stream", **{h.get("name"): h.text for h in put}})
        urllib.request.urlopen(q, timeout=60, context=TLS).read()
        return slot.find(n + "get").get("url")

    def bookmarks(self):
        r = self.ask("<pubsub xmlns='http://jabber.org/protocol/pubsub'><items node='urn:xmpp:bookmarks:1'/></pubsub>")
        return [i.get("id") for i in r.iter("{http://jabber.org/protocol/pubsub}item")]

    def came(self, text):
        """How often a message with TEXT came. One that was there before this client had signed in again comes from the
        archive, as a server that offers Bind 2 has it: there it is looked for."""
        return self.has(text) or self.archived(text, "<field var='end'><value>%s</value></field>" %
                                               time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(self.since + 1)))

    def archived(self, text, form=""):
        """How often TEXT is in the account's archive."""
        s = x.Session(SERVER, 5223, self.jid, self.password)
        bodies, _ = x.mam_bodies(s, self.jid, form, page=100)
        s.s.close()
        return sum(1 for b in bodies if text in b)


def fetch(url):
    return digest(urllib.request.urlopen(url, timeout=60, context=TLS).read())


class Core:
    """Delta Chat's core, signed in at peer.test's mail server from address and
    password; with back=True the one of that name that was here before this
    container (its store is the rig's, on the host)."""

    def __init__(self, name, back=False):
        global rpc, dc
        os.environ["DELTACHAT_AUTORELAY"], os.environ["DELTACHAT_TEST_RELAY_SET"] = "0", "peer.test"
        from deltachat_rpc_client import DeltaChat, Rpc
        if "dc" not in globals():
            rpc = Rpc(accounts_dir="/acc/store")
            rpc.__enter__()
            dc = DeltaChat(rpc)
        self.events = []
        self.a = next(a for a in dc.get_all_accounts() if a.get_config("displayname") == name) if back else dc.add_account()
        threading.Thread(target=self.pump, daemon=True).start()
        if back:
            return self.a.start_io()
        self.a.set_config("displayname", name)
        self.a.add_transport_from_qr("dclogin:%s%%40peer.test?p=secret-%s&v=1&ih=mail.peer.test&ip=993&is=ssl&sh=mail.peer.test&sp=465&ss=ssl&ic=3" % (name, name))
        self.a.start_io()

    def pump(self):
        while True:
            self.events.append(dict(self.a.wait_for_event()))

    def messages(self):
        return [(c, m, m.get_snapshot()) for c in self.a.get_chatlist() for m in c.get_messages()]

    def has(self, text):
        return sum(1 for _, _, s in self.messages() if text in (s.text or ""))

    def chat(self, address):
        """The one-to-one chat with ADDRESS."""
        for c in self.a.get_chatlist(no_specials=True):
            if "Single" in str(c.get_full_snapshot().chat_type) and address in [k.get_snapshot().address for k in c.get_contacts()]:
                return c

    def file(self, size):
        """The digest of a file of that size that came."""
        for _, _, s in self.messages():
            if s.get("file") and s.get("file_bytes") == size:
                return digest(open(s.file, "rb").read())


def proxy():
    """The operator's TLS proxy: https://upload.DOMAIN to the server's plain upload port."""
    c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    c.load_cert_chain("/pki/upload.pem", "/pki/upload.key")
    l = socket.create_server(("", 443))

    def pipe(a, b):
        try:
            while d := a.recv(65536):
                b.sendall(d)
        except OSError:
            pass
        for s in (a, b):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

    def one(s):
        try:
            s = c.wrap_socket(s, server_side=True)
            u = socket.create_connection((SERVER, 5445), timeout=30)
        except OSError:
            return s.close()
        threading.Thread(target=pipe, args=(u, s), daemon=True).start()
        pipe(s, u)
    while True:
        threading.Thread(target=one, args=(l.accept()[0],), daemon=True).start()


def reach(host, ports):
    """The ports of HOST that take a connection from here."""
    out = []
    for p in ports:
        try:
            socket.create_connection((host, p), timeout=3).close()
            out.append(p)
        except OSError:
            pass
    return out


def run(src, env):
    tree = ast.parse(src)
    last = tree.body.pop() if tree.body and isinstance(tree.body[-1], ast.Expr) else None
    exec(compile(tree, "do", "exec"), env)
    return eval(compile(ast.Expression(last.value), "do", "eval"), env) if last else None


def serve(c, env):
    with c:
        d = b""
        while not d.endswith(b"\0"):
            b = c.recv(65536)
            if not b:
                return
            d += b
        try:
            r = run(d[:-1].decode(), env)
            r = r if isinstance(r, str) else json.dumps(r, default=str, ensure_ascii=False)
        except Exception:
            r = "ERROR " + traceback.format_exc()
        c.sendall(r.encode())


what = sys.argv[1]
if what == "guess":
    host, user, count = sys.argv[2:5]
    HOST = {user.split("@")[1]: host}
    print(" ".join(imap(user, "wrong-%s-%d" % (socket.gethostname(), n)) for n in range(int(count))), flush=True)
    if len(sys.argv) > 5:
        print("then the right one: " + imap(user, sys.argv[5]), flush=True)
elif what == "do":
    s = socket.create_connection(("127.0.0.1", 7777))
    s.sendall(sys.argv[2].encode() + b"\0")
    out = b""
    while b := s.recv(65536):
        out += b
    print(out.decode())
else:
    DOMAIN, SERVER = sys.argv[2:4]
    HOST = {DOMAIN: DOMAIN, "peer.test": "mail.peer.test"}
    UPLOAD = ("httpfileupload." if SERVER == "openfire" else "upload.") + DOMAIN
    spec = importlib.util.spec_from_file_location("x", "/c.py")
    x = importlib.util.module_from_spec(spec)
    argv, sys.argv = sys.argv, ["x"]
    try:
        spec.loader.exec_module(x)
    except SystemExit:
        pass
    threading.Thread(target=proxy, daemon=True).start()
    l = socket.create_server(("127.0.0.1", 7777))
    env = dict(globals())
    print("ready", flush=True)
    while True:
        threading.Thread(target=serve, args=(l.accept()[0], env), daemon=True).start()
