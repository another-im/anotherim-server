#!/usr/bin/env python3
# Copyright (c) 2026 Another Foundation MTÜ
# SPDX-License-Identifier: MPL-2.0
"""Each of prosody/modules by itself on a Prosody as it is released: no image,
no patch and no other module of ours beside it (tests/prosody-alone.sh, which
runs this in a container of its own).

  alone.py STORAGE [MODULE...]     STORAGE: internal, sqlite or postgresql

A row a module: it is the only one of ours that Prosody can find. It loads
without an error in the log, does its main thing, is unloaded, loaded and
reloaded (prosodyctl shell), and does its main thing again.
"""
import base64, hashlib, importlib.util, os, re, shutil, socket, ssl, subprocess, sys, threading, time, traceback, uuid
import urllib.request, urllib.error
import xml.etree.ElementTree as ET
from xml.sax.saxutils import quoteattr

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("client", os.path.join(HERE, "..", "xmpp-client.py"))
X = importlib.util.module_from_spec(spec)
spec.loader.exec_module(X)
# a released Prosody has no SASL2: the functions of xmpp-client.py log in as RFC 6120 has it
sasl2_password = X.sasl2_password
X.sasl2_password = lambda host, port, jid, password, *a, **k: (X.legacy_login(host, port, jid, password), None)

MODULES = os.environ.get("MODULES", "/modules")
COMMUNITY = os.environ.get("COMMUNITY", "")        # prosody-modules as they are there, for what stands on SASL2
ROOT, DOMAIN = "/tmp/alone", "alone.test"
H, TLS, HTTP, COMP = "127.0.0.1", 5223, 5280, 5347
ANN, BOB = ("%s@%s" % (n, DOMAIN) for n in ("ann", "bob"))
ROOMS, UPLOAD, PUSH, PROXY = ("%s.%s" % (n, DOMAIN) for n in ("rooms", "upload", "push", "proxy"))
PW = "secret"
STOCK = """disco roster saslauth tls blocklist bookmarks carbons dialback limits pep private smacks vcard4 vcard_legacy
account_activity cloud_notify csi_simple invites invites_adhoc invites_register ping register time uptime version
admin_adhoc admin_shell""".split()          # the package's own prosody.cfg.lua


class Fault(Exception):
    pass


def run(*cmd, **k):
    return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=k.pop("timeout", 60), **k).stdout


def check(ok, what):
    if not ok:
        raise Fault(what)


def certificates():
    d = ROOT + "/certs"
    os.makedirs(d, exist_ok=True)
    run("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "30", "-subj", "/CN=alone CA",
        "-keyout", d + "/ca.key", "-out", d + "/ca.pem")
    for name in (DOMAIN, "other.test"):
        ext = "%s/%s.ext" % (d, name)
        with open(ext, "w") as f:
            f.write("subjectAltName=DNS:%s,DNS:*.%s\nextendedKeyUsage=serverAuth,clientAuth\n" % (name, name))
        base = "%s/%s" % (d, name)
        run("openssl", "req", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=" + name, "-keyout", base + ".key", "-out", base + ".csr")
        run("openssl", "x509", "-req", "-in", base + ".csr", "-CA", d + "/ca.pem", "-CAkey", d + "/ca.key", "-CAcreateserial",
            "-days", "30", "-extfile", ext, "-out", base + ".crt")
    run("chmod", "-R", "a+rX", d)
    run("chmod", "a+r", *(os.path.join(d, f) for f in os.listdir(d)))


class Relay:
    """A way to PostgreSQL that can be cut."""

    def __init__(self, to):
        self.to, self.pairs, self.listener = to, [], None
        self.open()

    def open(self):
        self.listener = socket.socket()
        self.listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.listener.bind((H, 6432))
        self.listener.listen(20)
        threading.Thread(target=self.serve, args=(self.listener,), daemon=True).start()

    def serve(self, listener):
        while True:
            try:
                a, _ = listener.accept()
                b = socket.create_connection(self.to)
            except OSError:
                return
            self.pairs += [a, b]
            for x, y in ((a, b), (b, a)):
                threading.Thread(target=self.pump, args=(x, y), daemon=True).start()

    def pump(self, x, y):
        try:
            while True:
                data = x.recv(65536)
                if not data:
                    break
                y.sendall(data)
        except OSError:
            pass
        for s in (x, y):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

    def cut(self):
        for s in [self.listener] + self.pairs:
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            s.close()
        self.pairs = []


class Prosody:
    n = 0

    def __init__(self, storage, modules, where="host", options="", enabled=(), beside=(), without=(), host="", extra="", needs=()):
        """MODULES: of ours, the ones that can be found; ENABLED: module names to enable where WHERE says."""
        Prosody.n += 1
        self.dir = "%s/%d" % (ROOT, Prosody.n)
        self.storage, self.relay = storage, None
        plugins = self.dir + "/modules"
        os.makedirs(plugins)
        for m in modules:
            os.symlink(os.path.join(MODULES, m), os.path.join(plugins, m))
        for m in needs:
            os.symlink(os.path.join(COMMUNITY, m), os.path.join(plugins, m))
        os.makedirs(self.dir + "/data")
        self.log = self.dir + "/prosody.log"
        store = 'storage = "internal"'
        if storage == "sqlite":
            store = 'storage = "sql"\nsql = { driver = "SQLite3"; database = "prosody.sqlite" }'
        elif storage == "postgresql":
            self.relay = Relay((os.environ["PGHOST"], 5432))
            store = ('storage = "sql"\nsql = { driver = "PostgreSQL"; host = "%s"; port = 6432; database = "alone%d"; username = "postgres"; '
                     'password = "alone" }' % (H, Prosody.n))
        inside = "\n\tmodules_enabled = { %s }\n" % " ".join('"%s";' % m for m in enabled)
        on = {w: inside if w == where else "" for w in ("muc", "upload", "component", "proxy")}
        listed = [m for m in STOCK if m not in without] + list(beside) + (list(enabled) if where == "host" else [])
        with open(self.dir + "/prosody.cfg.lua", "w") as f:
            f.write("""
pidfile = "%(d)s/prosody.pid"
data_path = "%(d)s/data"
log = { info = "%(d)s/prosody.log" }
plugin_paths = { "%(d)s/modules" }
modules_enabled = { %(listed)s }
authentication = "internal_hashed"
%(store)s
c2s_ports = { 5222 }
c2s_direct_tls_ports = { 5223 }
s2s_ports = { 5269 }
https_ports = { }
http_ports = { 5280 }
http_interfaces = { "*" }
component_ports = { 5347 }
certificates = "%(r)s/certs"
ssl = { certificate = "%(r)s/certs/alone.test.crt"; key = "%(r)s/certs/alone.test.key"; cafile = "%(r)s/certs/ca.pem" }
%(options)s
VirtualHost "alone.test"
%(host)s
Component "rooms.alone.test" "muc"%(muc)s
Component "upload.alone.test" "http_file_share"%(upload)s
Component "proxy.alone.test" "proxy65"%(proxy)s
Component "push.alone.test"
	component_secret = "secret"%(component)s
%(extra)s
""" % dict(on, d=self.dir, r=ROOT, listed=" ".join('"%s";' % m for m in listed), store=store, options=options, host=host, extra=extra))
        run("chown", "-R", "prosody:prosody", self.dir)
        shutil.copy(self.dir + "/prosody.cfg.lua", "/etc/prosody/prosody.cfg.lua")
        self.process = subprocess.Popen(["runuser", "-u", "prosody", "--", "prosody", "-F"],
                                        stdout=open(self.dir + "/stdout", "w"), stderr=subprocess.STDOUT)
        for _ in range(100):
            if self.process.poll() is not None:
                raise Fault("Prosody ended: " + open(self.dir + "/stdout").read()[-400:])
            try:
                socket.create_connection((H, TLS), 1).close()
                break
            except OSError:
                time.sleep(0.2)
        else:
            raise Fault("Prosody does not listen: " + self.said()[-600:])
        for _ in range(20):        # the shell's socket comes a moment later
            if "13." in self.shell("server", "version"):
                break
            time.sleep(0.3)
        for jid in (ANN, BOB):
            out = self.shell("user", "create", jid, PW)
            check("OK" in out or "created" in out.lower(), "user create: " + out)

    def shell(self, *words):
        return run("prosodyctl", "shell", *words, stdin=subprocess.DEVNULL).strip()

    def said(self):
        with open(self.log) as f:
            return f.read()

    def bad(self, since=0):
        """The warnings and errors of the log."""
        return [re.sub(r"^\w+ \d+ [\d:]+ ", "", line).replace("\t", " ") for line in self.said()[since:].splitlines()
                if re.search(r"\t(warn|error)\t", line)]

    def stop(self):
        self.process.terminate()          # runuser hands it on
        try:
            self.process.wait(20)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait(20)
        if self.relay:
            self.relay.cut()


class Component:
    def __init__(self, name=PUSH, secret="secret"):
        self.name, self.got = name, []
        self.sock = socket.create_connection((H, COMP), 10)
        self.parser = ET.XMLPullParser(events=("start", "end"))
        self.depth, self.sid = 0, None
        self.write("<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' "
                   "xmlns:stream='http://etherx.jabber.org/streams' to='%s'>" % name)
        while self.sid is None:
            self.pump(10)
        self.write("<handshake>%s</handshake>" % hashlib.sha1((self.sid + secret).encode()).hexdigest())
        while not self.got:
            self.pump(10)
        check(self.got.pop(0).tag.endswith("handshake"), "the component's handshake is refused")

    def write(self, words):
        self.sock.sendall(words.encode())

    def pump(self, seconds):
        self.sock.settimeout(seconds)
        try:
            data = self.sock.recv(65536)
        except (socket.timeout, TimeoutError):
            return
        if not data:
            raise EOFError("the component's stream is closed")
        self.parser.feed(data)
        for event, el in self.parser.read_events():
            if event == "start":
                self.depth += 1
                if self.depth == 1:
                    self.sid = el.get("id")
            else:
                self.depth -= 1
                if self.depth == 1:
                    self.got.append(el)

    def wait(self, test, seconds):
        """The first stanza that is TEST's; an iq is answered."""
        end = time.time() + seconds
        while True:
            while self.got:
                el = self.got.pop(0)
                if el.tag.endswith("}iq") and el.get("type") in ("get", "set"):
                    self.write("<iq type='result' id=%s from=%s to=%s/>" % tuple(
                        quoteattr(v) for v in (el.get("id", ""), el.get("to", self.name), el.get("from", ""))))
                if test(el):
                    return el
            if time.time() > end:
                return None
            self.pump(max(0.05, end - time.time()))

    def close(self):
        self.sock.close()


class Server(X.Stream):
    """other.test's stream to us: its certificate is its word (SASL EXTERNAL), and answers come back on it (XEP-0288)."""

    def __init__(self):
        self.sock = socket.create_connection((H, 5269), 10)
        self.domain, self.from_ = DOMAIN, "other.test"
        self.open()
        self.expect(X.q(X.NS_STREAMS, "features"))
        self.write("<starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>")
        self.expect("{urn:ietf:params:xml:ns:xmpp-tls}proceed")
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE
        ctx.load_cert_chain(ROOT + "/certs/other.test.crt", ROOT + "/certs/other.test.key")
        self.sock = ctx.wrap_socket(self.sock, server_hostname=DOMAIN)
        self.open()
        features = self.expect(X.q(X.NS_STREAMS, "features"))
        check(any(m.text == "EXTERNAL" for m in features.iter(X.q(X.NS_SASL, "mechanism"))), "no SASL EXTERNAL for another server")
        if features.find("{urn:xmpp:features:bidi}bidi") is not None:
            self.write("<bidi xmlns='urn:xmpp:bidi'/>")
        self.write("<auth xmlns='%s' mechanism='EXTERNAL'>%s</auth>" % (X.NS_SASL, X.b64("other.test")))
        self.expect(X.q(X.NS_SASL, "success"))
        self.open()
        self.expect(X.q(X.NS_STREAMS, "features"))

    def open(self):
        self.parser = ET.XMLPullParser(events=("start", "end"))
        self.depth, self.pending = 0, []
        self.write("<?xml version='1.0'?><stream:stream xmlns='jabber:server' xmlns:db='jabber:server:dialback' "
                   "xmlns:stream='http://etherx.jabber.org/streams' version='1.0' from='other.test' to='%s'>" % DOMAIN)


def login(jid=ANN, present=True):
    s = X.Session(H, TLS, jid, PW)
    if present:
        s.s.write("<presence/>")
        s.drain(0.5)
    return s


def tag(el):
    return el.tag.split("}")[1]


def text(el, name):
    return next((c.text or "" for c in el.iter() if tag(c) == name), None)


def xml(el):
    return ET.tostring(el).decode()


def new():
    return uuid.uuid4().hex[:8]


# ---- the main thing of each: raises Fault, or returns a line of what was seen

def account_quota(p):
    s = login(present=False)
    big = ("<pubsub xmlns='http://jabber.org/protocol/pubsub'><publish node='urn:alone:%s'><item id='1'>"
           "<x xmlns='urn:alone'>%s</x></item></publish></pubsub>")
    first = X.outcome(s.ask(big % ("a", "x" * 40000), "set", ANN))
    second = X.outcome(s.ask(big % ("b", "x" * 40000), "set", ANN))
    s.s.close()
    check(first == "result", "the first publish: " + first)
    if any("does nothing" in line for line in p.bad()):
        check(p.storage != "postgresql", "it does nothing on PostgreSQL")
        check(second == "result", "the second publish: " + second)
        return "says that it does nothing here"
    check("resource-constraint" in second, "a publish past the quota: " + second)
    # what is over it is deleted, the oldest first
    a, b = login(present=False), login(BOB)
    for i in range(12):
        a.s.write("<message to='%s' type='chat' id='%d'><body>%d %s</body></message>" % (BOB, i, i, "y" * 8000))
    b.drain(2)
    before = p.shell("quota", "usage", BOB)
    p.shell("quota", "trim", DOMAIN)
    after = p.shell("quota", "usage", BOB)
    a.s.close(), b.s.close()
    return "a publish past it is refused; before and after trim: %s" % " | ".join(" ".join(t.split())[-110:] for t in (before, after))


def upload_quota(p):
    name = "files%s@%s" % (new(), DOMAIN)
    p.shell("user", "create", name, PW)
    s = login(name, present=False)

    def ask(size):
        return s.ask("<request xmlns='urn:xmpp:http:upload:0' filename='a%s.bin' size='%d' content-type='application/octet-stream'/>"
                     % (new(), size), "get", UPLOAD)
    small, big = ask(1000), ask(50000)
    check(X.outcome(small) == "result", "a slot within the quota: " + xml(small))
    check(X.outcome(big) != "result", "a slot past the quota is given")
    said = p.shell("quota", "files_limit", name, "100K")
    check('"limit":102400,"own":true' in said, "a limit of its own: " + said)
    more = ask(50000)
    s.s.close()
    check(X.outcome(more) == "result", "a slot within its own limit: " + xml(more))
    return "a slot past it: %s; with a limit of its own it is given" % X.outcome(big)


class File:
    """One that NAME sent."""

    def __init__(self, p, body, name=ANN):
        s = login(name, present=False)
        r = s.ask("<request xmlns='urn:xmpp:http:upload:0' filename='a%s.bin' size='%d' content-type='application/octet-stream'/>"
                  % (new(), len(body)), "get", UPLOAD)
        s.s.close()
        put = next((e for e in r.iter() if tag(e) == "put"), None)
        check(put is not None, "no slot: " + xml(r))
        self.token = {h.get("name"): h.text for h in put}
        self.put_url, self.body = put.get("url"), body
        self.url = next(e.get("url") for e in r.iter() if tag(e) == "get")
        check(self.put() == 201, "PUT is not taken")
        slot = re.sub("[^A-Za-z0-9]", lambda m: "%%%02x" % ord(m.group()), self.url.split("/")[-2])
        self.path = next(os.path.join(d, f) for d, _, names in os.walk(p.dir + "/data") for f in names if f == slot + ".bin")

    def ask(self, method, url, body=None, headers=()):
        where = re.sub("^https?://[^/]+", "http://%s:%d" % (H, HTTP), url)
        r = urllib.request.Request(where, data=body, method=method, headers=dict(headers, Host=UPLOAD))
        try:
            with urllib.request.urlopen(r, timeout=20) as answer:
                self.got = answer.read()
                return answer.status
        except urllib.error.HTTPError as e:
            return e.code

    def put(self):
        return self.ask("PUT", self.put_url, self.body, dict(self.token, **{"Content-Type": "application/octet-stream"}))

    def get(self):
        return self.ask("GET", self.url)


def upload_delete(p):
    f = File(p, b"x" * 5000)
    check(f.get() == 200 and f.got == f.body, "the file is not given out")

    def delete(who):
        s = login(who, present=False)
        r = s.ask("<delete xmlns='urn:xmpp:http:upload:delete:0' url=%s/>" % quoteattr(f.url), "set", UPLOAD)
        s.s.close()
        return X.outcome(r)
    other, own = delete(BOB), delete(ANN)
    check("forbidden" in other, "somebody else's: " + other)
    check(own == "result", "one's own: " + own)
    gone, again = f.get(), f.put()
    check(gone in (404, 410), "GET of a deleted file: %d" % gone)
    check(again != 201 and f.get() in (404, 410), "the same token puts it there again: %d" % again)
    bar = f.path + "~"          # what is in the token's way goes after its time, over a restart too
    check(os.path.isdir(bar), "nothing is in the token's way")
    os.utime(bar, (time.time() - 700,) * 2)
    p.shell("module", "reload", "upload_delete", UPLOAD)
    check(not os.path.exists(bar), "what was in the token's way stays")
    return "another's: %s; one's own: gone (%d), the token again: %d" % (other, gone, again)


def upload_content(p):
    f = File(p, b"x" * 300000)
    check(f.get() == 200 and f.got == f.body, "the file is not given out")
    with open(f.path, "r+b") as disk:       # as the store's program leaves it
        disk.seek(4096)
        disk.write(b"\0hollow, in S3\0\1" + b"\0" * 100)
    hollow = f.get()
    check(hollow == 503, "a hollow file is given out: %d" % hollow)
    return "a file of 300000 bytes comes and goes, a hollow one: %d" % hollow


KEY = base64.b64encode(bytes.fromhex("8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a")).decode()   # RFC 7748's


def apush(p):
    c = Component()
    node = new()
    bob = X.Session(H, TLS, BOB, PW)
    features = [f.get("var") for f in bob.ask("<query xmlns='http://jabber.org/protocol/disco#info'/>", to=BOB).iter() if tag(f) == "feature"]
    check("https://ns.another.im/push/apush/0" in features, "disco#info does not name it: %s" % features)
    field = "<field var='%s'><value>%s</value></field>"
    r = bob.ask("<enable xmlns='urn:xmpp:push:0' jid='%s' node='%s'><x xmlns='jabber:x:data' type='submit'>%s</x></enable>" % (
        PUSH, node, "".join(field % f for f in (("FORM_TYPE", "http://jabber.org/protocol/pubsub#publish-options"), ("secret", "s"),
                                               ("apushEncryptionPublicKey", KEY)))), "set", BOB)
    check(X.outcome(r) == "result", "enable: " + X.outcome(r))
    bob.s.write("<presence/>")
    bob.drain(1)
    bob.s.close()
    a = login()
    a.s.write("<message to='%s' type='chat' id='%s'><body>hello</body></message>" % (BOB, new()))
    got = c.wait(lambda el: el.find(".//{http://jabber.org/protocol/pubsub}publish") is not None, 15)
    a.s.close(), c.close()
    check(got is not None, "no push")
    names = sorted(set(re.findall(r"var=\"([^\"]+)\"", xml(got))))
    check("apushEncrypted" in names and "apushEncryptionPublicKey" not in names, "a push without the sealed summary: " + xml(got))
    return "a push: " + " ".join(names)


def captcha_pow(p):
    """It is a library with a web page: only that the page is there."""
    try:
        code, body = 200, urllib.request.urlopen("http://%s:%d/captcha/%s" % (DOMAIN, HTTP, new()), timeout=10).read().decode()
    except urllib.error.HTTPError as e:
        code, body = e.code, e.read().decode()
    check("Unknown host" not in body, "the page: %d %s" % (code, body[:300]))
    return "its page answers %d for a challenge that is not there" % code


def registration(p):
    name = "new" + new()
    s = X.Stream(H, TLS, DOMAIN)
    s.expect(X.q(X.NS_STREAMS, "features"))
    refused = X.outcome(X.ask(s, "<query xmlns='jabber:iq:register'/>", "g"))
    check("not-allowed" in refused, "whoever has no invitation: " + refused)
    link = p.shell("invite", "create_account", name + "@" + DOMAIN)
    m = re.search(r"preauth=([\w-]+)", link)
    check(m, "no invitation: " + link)
    r = X.ask(s, "<preauth xmlns='urn:xmpp:pars:0' token='%s'/>" % m.group(1), "p", "set")
    check(X.outcome(r) == "result", "preauth: " + X.outcome(r))
    X.ask(s, "<query xmlns='jabber:iq:register'/>", "g2")
    r = X.ask(s, "<query xmlns='jabber:iq:register'><username>%s</username><password>pass</password></query>" % name, "r", "set")
    s.close()
    check(X.outcome(r) == "result", "registration by invitation: " + xml(r))
    return "without an invitation: %s; with one: an account" % refused


def guests(p):
    s, offered, pow_ = X.anonymous_login(H, TLS, DOMAIN)
    check(pow_ is not None, "no proof of work asked")
    s.write("<message to='%s' type='chat' id='m'><body>x</body></message>" % ANN)
    el = s.read(5)
    s.close()
    check(el is not None and el.get("type") == "error", "a guest may write to an account")
    X.legacy_login(H, TLS, ANN, PW).close()          # and accounts sign in as before
    return "a guest %s...; its message to an account: %s" % (s.bound[:4], X.outcome(el))


def message_bounds(p):
    s, b = login(), login(BOB)
    s.s.write("<message to='%s' type='chat' id='big'><body>%s</body></message>" % (BOB, "x" * 3000))
    s.s.write("<message to='%s' type='chat' id='small'><body>small</body></message>" % BOB)
    s.drain(1), b.drain(1)
    s.s.close(), b.s.close()
    back = [e for e in s.events if e.get("id") == "big" and e.get("type") == "error"]
    check(back and "policy-violation" in xml(back[0]), "a message past the bound is not refused")
    ids = [e.get("id") for e in b.events if tag(e) == "message" and text(e, "body")]
    check(ids == ["small"], "bob has " + str(ids))
    return "past the bound: policy-violation; the next one comes"


def own_room(s, room, *config):
    X.join(s.s, room, "ann")
    r = s.ask("<query xmlns='http://jabber.org/protocol/muc#owner'><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'>"
              "<value>http://jabber.org/protocol/muc#roomconfig</value></field><field var='muc#roomconfig_persistentroom'><value>1</value></field>%s</x></query>"
              % "".join("<field var='%s'><value>%s</value></field>" % c for c in config), "set", room)
    check(X.outcome(r) == "result", "the room's form: " + X.outcome(r))


def muc_account_gone(p):
    room, name = "r%s@%s" % (new(), ROOMS), "gone" + new()
    p.shell("user", "create", name + "@" + DOMAIN, PW)
    s = login()
    own_room(s, room)
    admin = "<query xmlns='http://jabber.org/protocol/muc#admin'>%s</query>"
    r = s.ask(admin % ("<item affiliation='member' jid='%s@%s'/>" % (name, DOMAIN)), "set", room)
    check(X.outcome(r) == "result", "member: " + X.outcome(r))

    def members():
        return [i.get("jid") for i in s.ask(admin % "<item affiliation='member'/>", "get", room).iter() if tag(i) == "item"]
    check(members() == ["%s@%s" % (name, DOMAIN)], "members: %s" % members())
    p.shell("user", "delete", name + "@" + DOMAIN)
    left = members()
    for _ in range(20):
        if not left:
            break
        time.sleep(0.5)
        left = members()
    s.s.close()
    check(not left, "the deleted account is still a member")
    return "a deleted account is a member no more"


def muc_captcha(p):
    room = "r%s@%s" % (new(), ROOMS)
    s = login()
    own_room(s, room, ("captcha_protected", "1"))
    b = login(BOB)
    b.s.write("<presence to='%s/bob'><x xmlns='http://jabber.org/protocol/muc'/></presence>" % room)
    b.drain(1.5)
    form = next((e for e in b.events if tag(e) == "message" and any(tag(f) == "field" and f.get("var") == "SHA-256" for f in e.iter())), None)
    check(form is not None, "no challenge: %s" % [xml(e)[:300] for e in b.events][-2:])
    page = X.URL_RE.search(text(form, "body") or "")
    check(page, "the challenge names no page")
    try:
        body = urllib.request.urlopen(re.sub(r"^https?://[^/]+", "http://%s:%d" % (DOMAIN, HTTP), page.group(0)), timeout=10).read()
    except urllib.error.HTTPError as e:
        raise Fault("its page: %d" % e.code)
    b.events.clear()
    X.pow_answer(b.s, next(form.iter("{jabber:x:data}x")), room, "       ")
    b.drain(1.5)
    inside = any(st.get("code") == "110" for e in b.events for st in e.iter() if tag(st) == "status")
    s.s.close(), b.s.close()
    check(inside, "not in the room after the proof")
    return "a challenge with a page (%d bytes), and in once it is solved" % len(body)


def muc_captcha_says(p):
    check(any("has no mod_captcha_pow" in line for line in p.bad()), "it needs mod_captcha_pow and does not say so")
    return "says that it needs mod_captcha_pow"


def muc_sub(p):
    room = "r%s@%s" % (new(), ROOMS)
    s, b = login(), login(BOB)
    own_room(s, room)
    # to subscribe is to come in: an open room
    r = b.ask("<subscribe xmlns='urn:xmpp:mucsub:0' nick='bob'><event node='urn:xmpp:mucsub:nodes:messages'/></subscribe>", "set", room)
    check(X.outcome(r) == "result", "subscribe: " + xml(r))
    b.events.clear()
    s.s.write("<message to='%s' type='groupchat' id='g'><body>to followers</body></message>" % room)
    b.drain(1.5)
    s.s.close(), b.s.close()
    check(any("to followers" in xml(e) for e in b.events), "the follower got nothing")
    return "a follower who is not in the room has its line"


def offline_archived(p):
    word, name = new(), "away%s@%s" % (new(), DOMAIN)
    p.shell("user", "create", name, PW)
    s = login()

    def write(body):
        s.s.write("<message to='%s' type='chat' id='%s'><body>%s</body></message>" % (name, new(), body))
        s.ask("<ping xmlns='urn:xmpp:ping'/>")      # its answer comes when the message is dealt with
        s.drain(1)

    def comes(body, ask=False):
        a = login(name, present=False)
        if ask:
            a.ask("<query xmlns='urn:xmpp:mam:2'/>", "set", name)
            a.events.clear()
        a.s.write("<presence/>")
        a.ask("<ping xmlns='urn:xmpp:ping'/>")
        a.drain(1.5)
        a.s.close()
        return sum(body in xml(e) for e in a.events)
    write(word)
    first, again = comes(word), comes(word)
    # who has read the archive has it: it is not sent again, now or later
    write("second" + word)
    asked, later = comes("second" + word, ask=True), comes("second" + word)
    s.s.close()
    check((first, again) == (1, 0), "it comes %d times, and %d at the next login" % (first, again))
    check((asked, later) == (0, 0), "to who has read the archive it comes %d times more, and %d at the next login" % (asked, later))
    return "once, and not again to who has read the archive"


def password_fence(p):
    s = X.stream(H, TLS, DOMAIN)
    s.expect(X.q(X.NS_STREAMS, "features"))
    name = "fence" + new()
    p.shell("user", "create", name + "@" + DOMAIN, PW)
    s.write("<auth xmlns='%s' mechanism='PLAIN'>%s</auth>" % (X.NS_SASL, X.b64("\0%s\0%s" % (name, PW))))
    s.expect(X.q(X.NS_SASL, "success"))
    p.shell("user", "password", name + "@" + DOMAIN, "another")
    s.open()
    s.expect(X.q(X.NS_STREAMS, "features"))
    r = X.ask(s, "<bind xmlns='%s'/>" % X.NS_BIND, "b", "set")
    s.close()
    check(X.outcome(r) != "result", "a login from before the change binds a resource")
    X.legacy_login(H, TLS, name + "@" + DOMAIN, "another").close()
    return "a login from before the change: %s; with the new password: in" % X.outcome(r)


def proxy65_flush(p):
    a, b = login(), login(BOB)
    r = a.ask("<query xmlns='%s'/>" % X.NS_BYTESTREAMS, "get", PROXY)
    host = next((e for e in r.iter() if tag(e) == "streamhost"), None)
    check(host is not None, "no proxy: " + xml(r))
    me, you = (s.ask("<query xmlns='jabber:iq:version'/>").get("to") for s in (a, b))
    sid = new()
    dst = hashlib.sha1((sid + me + you).encode()).hexdigest().encode()
    t, i = X.socks5_connect(H, int(host.get("port")), dst), X.socks5_connect(H, int(host.get("port")), dst)
    r = a.ask("<query xmlns='%s' sid='%s'><activate>%s</activate></query>" % (X.NS_BYTESTREAMS, sid, you), "set", PROXY)
    check(X.outcome(r) == "result", "activate: " + X.outcome(r))
    data = os.urandom(8192)          # two of Prosody's reads, one of LuaSocket's: the second is held
    t.settimeout(6)
    i.sendall(data)
    try:
        got = X.recv_exactly(t, len(data))
    except (EOFError, OSError) as e:
        raise Fault("a file's last block does not come: %s" % e)
    finally:
        i.close(), t.close(), a.s.close(), b.s.close()
    check(got == data, "other bytes")
    return "8192 bytes, the last block at once"


def push_fence(p):
    c, o, ours = Component(), Server(), login()
    word = new()
    o.write("<iq type='get' id='far' from='x@other.test/r' to='%s'><query xmlns='jabber:iq:version'/></iq>" % PUSH)
    ours.s.write("<iq type='get' id='near%s' to='%s'><query xmlns='jabber:iq:version'/></iq>" % (word, PUSH))
    ids = []
    near = c.wait(lambda el: ids.append(el.get("id")) or el.get("id", "").endswith("near" + word), 5)
    c.wait(lambda el: ids.append(el.get("id")), 1)
    back = o.read(5)
    o.close(), c.close(), ours.s.close()
    check(near is not None, "this server's own does not come through: %s" % ids)
    check("far" not in ids, "another server's comes through")
    check(back is not None and "forbidden" in xml(back), "another server has no answer")
    return "another server: forbidden; its own: through"


def sql_away(p):
    if p.storage != "postgresql":
        X.legacy_login(H, TLS, ANN, PW).close()
        return "nothing to be away here; a login goes on"
    p.relay.cut()
    try:
        X.legacy_login(H, TLS, ANN, PW).close()
        raise Fault("a login with PostgreSQL gone")
    except X.Refused as e:
        said = str(e)
    finally:
        p.relay.open()
    check("temporary-auth-failure" in said, "a login while PostgreSQL is away: " + said)
    for _ in range(20):
        time.sleep(1)
        try:
            X.legacy_login(H, TLS, ANN, PW).close()
            return "away: temporary-auth-failure; back: a login"
        except (X.Refused, OSError, EOFError):
            pass
    raise Fault("no login once PostgreSQL is back")


def tombstones_stored(p):
    name = "gone" + new() + "@" + DOMAIN
    p.shell("user", "create", name, PW)
    p.shell("user", "delete", name)
    out = p.shell("user", "create", name, PW)
    check("OK" not in out and "created" not in out.lower(), "a deleted name is given again: " + out)
    listed = p.shell("tombstones", "list", DOMAIN)
    check(name.split("@")[0] in listed, "tombstones list: " + listed)
    p.shell("tombstones", "free", name)
    out2 = p.shell("user", "create", name, PW)
    check("OK" in out2 or "created" in out2.lower(), "a freed name: " + out2)
    return "refused (%s), and given once freed" % " ".join(out.split())[-90:]


def token_session(p):
    if not COMMUNITY:
        check(any("needs mod_sasl2_fast" in line for line in p.bad()), "it does nothing without mod_sasl2_fast and does not say so")
        return "says that it does nothing without mod_sasl2_fast"
    device = str(uuid.uuid4())
    change = "<query xmlns='jabber:iq:register'><username>ann</username><password>%s</password></query>" % PW
    s, ok = sasl2_password(H, TLS, ANN, PW, device, want_token=True)
    token = next((e.get("token") for e in ok.iter() if tag(e) == "token"), None)
    check(token, "no token: " + xml(ok))
    s.close()
    s, _ = X.sasl2_token(H, TLS, ANN, token, device)
    r = X.ask(s, change, "c", "set", DOMAIN)
    s.close()
    check("not-allowed" in X.outcome(r), "a token's session changes the password: " + X.outcome(r))
    return "a token's session: " + X.outcome(r)


# module: where it is enabled (and `on`, where it loads itself), its options, what else of Prosody's is enabled, the main thing
ROWS = {
    "mod_account_quota": dict(options="account_quota = 65536", beside=["mam"], proof=False, main=account_quota),
    # an upload service that still names it, as until 2026.12-8
    "mod_account_quota + files": dict(where="upload", ours=["mod_upload_quota", "mod_upload_content", "mod_upload_delete"],
                                      host="\tmodules_enabled = { \"account_quota\" }", options="upload_quota = 20000", proof=False, main=upload_quota),
    "mod_apush": dict(beside=["mam"], main=apush),
    "mod_captcha_pow": dict(proof=False, main=captcha_pow),
    "mod_guests": dict(options="guests_pow = 3\nguests_services = { \"rooms.alone.test\" }", main=guests),
    "mod_message_bounds": dict(on="*", options="message_max_size = 2000", main=message_bounds),
    "mod_muc_account_gone": dict(where="muc", main=muc_account_gone),
    "mod_muc_captcha": dict(where="muc", proof=False, main=muc_captcha_says),
    "mod_muc_captcha + mod_captcha_pow": dict(where="muc", ours=["mod_captcha_pow"], host="\tmodules_enabled = { \"captcha_pow\" }",
                                              options="captcha_pow = 3", main=muc_captcha),
    "mod_muc_sub": dict(where="muc", main=muc_sub),
    "mod_offline_archived": dict(main=offline_archived),
    "mod_password_fence": dict(main=password_fence),
    "mod_proxy65_flush": dict(on="*", main=proxy65_flush),
    "mod_push_fence": dict(where="component", beside=["s2s_bidi"], main=push_fence),
    "mod_registration": dict(options="registration_interval = 0", main=registration),
    "mod_sql_away": dict(proof=False, main=sql_away),
    "mod_token_session": dict(needs=("mod_sasl2", "mod_sasl2_bind2", "mod_sasl2_fast"), beside=["sasl2", "sasl2_bind2", "sasl2_fast"],
                              options='password_hash = "SHA-256"',
                              proof=bool(COMMUNITY), main=token_session),
    "mod_tombstones_stored": dict(main=tombstones_stored),
    "mod_upload_content": dict(where="upload", main=upload_content),
    "mod_upload_delete": dict(where="upload", main=upload_delete),
    "mod_upload_quota": dict(where="upload", options="upload_quota = 20000", main=upload_quota),
}
HOSTS = {"host": DOMAIN, "muc": ROOMS, "upload": UPLOAD, "component": PUSH}


def row(storage, title):
    r = dict(ROWS[title])
    main_thing, r_without = r.pop("main"), r.pop("proof", True)
    module = title.split()[0]
    name = module[4:]
    host = r.pop("on", HOSTS[r.get("where", "host")])
    if r.get("needs") and not COMMUNITY:
        r["needs"], r["beside"] = (), []
    failed, p = [], None

    def line(word, what, seen):
        print("  %-4s %-10s %s: %s" % (word, storage, what, seen), flush=True)

    def step(what, do):
        try:
            line("ok", what, do())
            return True
        except Exception as e:
            line("FAIL", what, str(e) if isinstance(e, Fault) else traceback.format_exc(limit=-2).replace("\n", " | "))
            failed.append(what)
            return False

    def there():
        return "Loaded" in p.shell("module", "info", name, host)

    def loads():
        bad = [b for b in p.bad() if not re.search(r"certmanager|portmanager|No certificate", b)]
        check(any("does nothing" in b for b in bad) or not any(re.search(r"Error|Unable|Failed", b) for b in bad), " // ".join(bad)[:900])
        check(there(), "it is not there: " + " // ".join(bad))
        return "yes" + ("; its log: " + " // ".join(bad) if bad else "")

    def again():
        since, before = len(p.said()), p.bad()
        for word in ("unload", "load", "reload"):
            said = p.shell("module", word, name, host)
            check("OK" in said and "rror" not in said, "%s: %s" % (word, said))
            if word == "unload":
                check(not there(), "still there after unload")
                if r_without:       # the row's own proof: what it says of the module is not so without it
                    try:
                        without = main_thing(p)
                    except Exception as e:
                        line("ok", "without it", str(e)[:200])
                    else:
                        raise Fault("unloaded, and all is as with it: " + without)
        bad = [b for b in p.bad(since) if "rror" in b and b not in before]
        check(not bad, " // ".join(bad)[:900])
        return "unload, load, reload"

    print("== %s" % title, flush=True)
    try:
        p = Prosody(storage, [module] + r.pop("ours", []), enabled=[name], **r)
        if step("loads", loads):
            step("does", lambda: main_thing(p))
            step("again", again)
            step("does then", lambda: main_thing(p))
            bad = [b for b in p.bad() if re.search(r"raceback|attempt to|Error executing", b)]
            if bad:
                line("FAIL", "its log", " // ".join(bad)[:900])
                failed.append("log")
    except Exception as e:
        line("FAIL", "starts", str(e) if isinstance(e, Fault) else traceback.format_exc(limit=-3))
        failed.append("starts")
    finally:
        if p:
            p.stop()
            if failed and os.environ.get("KEEP"):
                print("\n".join("       | " + s for s in p.said().splitlines()[-25:]), flush=True)
    return failed


def main():
    storage, wanted = sys.argv[1], sys.argv[2:]
    shutil.rmtree(ROOT, ignore_errors=True)
    os.makedirs(ROOT)
    os.chmod(ROOT, 0o755)
    certificates()
    with open("/etc/hosts", "a") as f:
        f.write("127.0.0.1 %s\n" % " ".join((DOMAIN, ROOMS, UPLOAD, PUSH, PROXY)))
    os.makedirs("/var/run/prosody", exist_ok=True)
    run("chown", "prosody", "/var/run/prosody")
    print("# " + " ".join(" ".join(s.split()) for s in run("prosodyctl", "about").splitlines() if s.startswith(("Prosody ", "Lua version"))), flush=True)
    there = {d for d in os.listdir(MODULES) if d.startswith("mod_")}
    failed = ["%s has no row here" % m for m in sorted(there - {t.split()[0] for t in ROWS})]
    for title in ROWS:
        if not wanted or title.split()[0] in wanted:
            failed += ["%s (%s)" % (title, ", ".join(f)) for f in [row(storage, title)] if f]
    print("%s: %s" % (storage, "FAILED: " + "; ".join(failed) if failed else "every module by itself"), flush=True)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
