#!/usr/bin/env python3
# Copyright (c) 2026 Another Foundation MTÜ
# SPDX-License-Identifier: MPL-2.0
"""Each of ejabberd/modules by itself on ProcessOne's own image
(tests/ejabberd-alone.sh, which runs this in a container of its own).

  alone.py STORAGE [MODULE...]     STORAGE: mnesia, sqlite or postgresql

A row a module. ejabberd builds it from its folder (module_install), it is
named in ejabberd.yml and loaded by reload_config, does its main thing, is
taken out (its main thing is not done then), and put back.
"""
import importlib.util, os, re, shutil, subprocess, sys, time, traceback

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("prosody_alone", os.path.join(HERE, "..", "prosody-alone", "alone.py"))
A = importlib.util.module_from_spec(spec)      # its clients, certificates and the main things that are the same
spec.loader.exec_module(A)
X, check, new, tag = A.X, A.check, A.new, A.tag

STORAGE = sys.argv[1] if len(sys.argv) > 1 else "mnesia"
HOME, DOMAIN, MODULES = "/opt/ejabberd", A.DOMAIN, os.environ.get("MODULES", "/modules")
LOG, CONF, OWN = HOME + "/logs/ejabberd.log", HOME + "/conf/ejabberd.yml", HOME + "/.ejabberd-modules"
SQL = {
    "mnesia": "",
    "sqlite": "sql_type: sqlite\nsql_database: /opt/ejabberd/database/e.db\n",
    "postgresql": "sql_type: pgsql\nsql_server: 127.0.0.1\nsql_username: postgres\nsql_password: alone\nsql_database: %s\n",
}[STORAGE]
AUTH = "mnesia" if STORAGE == "mnesia" else "sql"
CONFIG = """hosts: ["alone.test"]
loglevel: info
certfiles: [/tmp/alone/certs/alone.test.crt, /tmp/alone/certs/alone.test.key]
%(sql)s
%(top)s
listen:
  - {port: 5223, module: ejabberd_c2s, tls: true, max_stanza_size: 262144, access: c2s, shaper: none}
  - {port: 5280, module: ejabberd_http, request_handlers: {/upload: mod_http_upload, /captcha: ejabberd_captcha}}
  - {port: 5347, module: ejabberd_service, access: all, hosts: {"push.alone.test": {password: secret}}}
access_rules: {c2s: {allow: all}}
api_permissions: {"console": {from: [ejabberd_ctl], who: all, what: "*"}}
modules:
  mod_disco: {}
  mod_roster: {}
  mod_caps: {}
  mod_carboncopy: {}
  mod_offline: {}
  mod_admin_extra: {}
  mod_mam: {default: always}
  mod_pubsub: {plugins: [flat, pep]}
  mod_muc: {host: "rooms.alone.test"}
  mod_vcard: {}
  mod_last: {}
  mod_private: {}
  mod_stream_mgmt: {}
  mod_http_upload: {host: "upload.alone.test", access: c2s, docroot: /opt/ejabberd/upload, put_url: "http://alone.test:5280/upload"}
%(beside)s"""


def ctl(*words):
    r = subprocess.run(["su", "ejabberd", "-s", "/bin/sh", "-c", 'cd /opt/ejabberd; exec ejabberdctl "$0" "$@"', *words],
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=60)
    return r.stdout.strip()


def log(since=0):
    try:
        with open(LOG, errors="replace") as f:
            return f.read()[since:]
    except OSError:
        return ""


# ---- the main thing of each: raises A.Fault, or returns a line of what was seen

def tombstones():
    name = "gone" + new()
    first, _, again = ctl("register", name, DOMAIN, "x"), ctl("unregister", name, DOMAIN), ctl("register", name, DOMAIN, "x")
    check("successfully registered" in first, first)
    check("successfully registered" not in again, "a deleted name is registered again")
    listed = ctl("list_tombstones", DOMAIN)
    check(name in listed, "list_tombstones: " + listed)
    ctl("remove_tombstone", name, DOMAIN)
    freed = ctl("register", name, DOMAIN, "x")
    check("successfully registered" in freed, "a freed name: " + freed)
    return "refused (%s), and given once freed" % again.splitlines()[-1][:120]


def guests():
    s, _, pow_ = X.anonymous_login(A.H, A.TLS, DOMAIN)
    s.write("<message to='%s' type='chat' id='m'><body>x</body></message>" % A.ANN)
    said = s.read(5)
    s.close()
    check(said is not None and said.get("type") == "error", "a guest may write to an account")
    check(pow_ is not None, "no proof of work is asked")
    X.legacy_login(A.H, A.TLS, A.ANN, A.PW).close()
    return "a guest, after a proof of work; its message to an account: " + X.outcome(said)


def registration():
    name = "new" + new()
    s = X.Stream(A.H, A.TLS, DOMAIN)
    s.expect(X.q(X.NS_STREAMS, "features"))
    refused = X.ask(s, "<query xmlns='jabber:iq:register'/>", "a")
    check(X.outcome(refused) != "result", "who has no invitation gets the form")
    link = ctl("generate_invite_with_username", name, DOMAIN)
    token = re.search(r"preauth=([\w.-]+)", link) or re.search(r"/([\w-]{8,})", link)
    check(token, "no invitation: " + link)
    r = X.ask(s, "<preauth xmlns='urn:xmpp:pars:0' token='%s'/>" % token.group(1), "b", "set")
    check(X.outcome(r) == "result", "the invitation: " + A.xml(r))
    X.ask(s, "<query xmlns='jabber:iq:register'/>", "c")
    r = X.ask(s, "<query xmlns='jabber:iq:register'><username>%s</username><password>pass</password></query>" % name, "d", "set")
    s.close()
    check(X.outcome(r) == "result", "registration by invitation: " + A.xml(r))
    return "without an invitation: %s (%s); with one: an account" % (X.outcome(refused), A.text(refused, "text"))


def client_access():
    agent = "d4565fa7-4d72-4749-b3d3-740edbf87770"
    device, ok = A.sasl2_password(A.H, A.TLS, A.ANN, A.PW, agent, True)
    token = next(e.get("token") for e in ok.iter() if tag(e) == "token")
    s = A.login(present=False)
    r = s.ask("<list xmlns='urn:xmpp:cam:0'/>", "get", A.ANN)
    check(X.outcome(r) == "result", "list: " + X.outcome(r))
    clients = [c.get("id") for c in r.iter() if tag(c) == "client"]
    r = s.ask("<revoke xmlns='urn:xmpp:cam:0' id='%s'/>" % next(c for c in clients if c.startswith("c")), "set", A.ANN)
    s.s.close()
    check(X.outcome(r) == "result", "revoke: " + X.outcome(r))
    try:
        while device.read(4) is not None:
            pass
        ended = False
    except Exception:
        ended = True
    check(ended, "the session of a revoked device goes on")
    try:
        X.sasl2_token(A.H, A.TLS, A.ANN, token, agent)
    except Exception:
        return "%d devices; one revoked: its session is ended, its token refused" % len(clients)
    raise A.Fault("the token of a revoked device is good")


def account_quota():
    s = A.login(present=False)
    big = ("<pubsub xmlns='http://jabber.org/protocol/pubsub'><publish node='urn:alone:%s'><item id='1'>"
           "<x xmlns='urn:alone'>%s</x></item></publish></pubsub>")
    node = new()
    first = X.outcome(s.ask(big % (node, "x" * 40000), "set", A.ANN))
    second = X.outcome(s.ask(big % (new(), "x" * 40000), "set", A.ANN))
    s.ask("<pubsub xmlns='http://jabber.org/protocol/pubsub#owner'><delete node='urn:alone:%s'/></pubsub>" % node, "set", A.ANN)
    s.s.close()
    check(first == "result" and second != "result", "two publishes: %s, %s" % (first, second))
    name = "files" + new()
    ctl("register", name, DOMAIN, A.PW)
    s = A.login(name + "@" + DOMAIN, present=False)
    small, large = (s.ask("<request xmlns='urn:xmpp:http:upload:0' filename='a.bin' size='%d' content-type='application/octet-stream'/>"
                          % size, "get", A.UPLOAD) for size in (1000, 50000))
    s.s.close()
    check(X.outcome(small) == "result", "a slot within the quota: " + A.xml(small))
    check(X.outcome(large) != "result", "a slot past the quota is given")
    a, b = A.login(present=False), A.login(A.BOB)
    for i in range(12):
        a.s.write("<message to='%s' type='chat' id='%d'><body>%d %s</body></message>" % (A.BOB, i, i, "y" * 8000))
    b.drain(2)
    a.s.close(), b.s.close()

    def archive():
        return int(re.search(r"mam\s+(\d+)", ctl("account_quota_usage", "bob", DOMAIN)).group(1))
    before = archive()
    ctl("account_quota_cleanup_account", "bob", DOMAIN)
    after = archive()
    check(STORAGE == "mnesia" or after <= 65536 < before, "bob's archive before and after the cleanup: %d, %d" % (before, after))
    return "a publish past it: %s; a slot: %s; the archive: %d, trimmed %d" % (second, X.outcome(large), before, after)


# module: its options, what else of ejabberd's own it needs, other lines of ejabberd.yml, the main thing
ROWS = {
    "mod_account_quota": dict(options="{limit: 65536, uploads_limit: 20000}", main=account_quota),
    "mod_apush": dict(beside="  mod_push: {}\n", main=lambda: A.apush(None)),
    "mod_client_access": dict(beside="  mod_auth_fast: {}\n  mod_push: {}\n", main=client_access),
    "mod_guests": dict(options="{services: [rooms.alone.test], anonymous_pow: 4}", auth="[%s, anonymous]" % AUTH,
                       top="anonymous_protocol: sasl_anon\n", main=guests),
    "mod_message_bounds": dict(options="{max_size: 2000}", main=lambda: A.message_bounds(None)),
    "mod_registration": dict(options="{ways: [invite]}", beside="  mod_register: {ip_access: all}\n  mod_invites: {}\n",
                             top="registration_timeout: infinity\n", main=registration),
    "mod_tombstones": dict(main=tombstones, says="has no hooks before and after an account's removal"),
}


def row(n, module):
    r = ROWS[module]
    failed = []

    def step(what, do):
        try:
            print("  ok   %-10s %s: %s" % (STORAGE, what, do()), flush=True)
            return True
        except Exception as e:
            failed.append(what)
            why = str(e) if isinstance(e, A.Fault) else " | ".join(traceback.format_exc(limit=-3).splitlines())
            print("  FAIL %-10s %s: %s" % (STORAGE, what, why[:1000]), flush=True)
            return False

    def configure(with_it):
        top = "auth_method: %s\n" % r.get("auth", AUTH) + r.get("top", "")
        if SQL:
            top += "default_db: sql\nupdate_sql_schema: true\n"
        with open(CONF, "w") as f:
            f.write(CONFIG % dict(sql=SQL.replace("%s", "alone%d" % n), top=top, beside=r.get("beside", "")
                                  + ("  %s: %s\n" % (module, r.get("options", "{}")) if with_it else "")))

    def errors(since):
        return [line[:400] for line in log(since).splitlines() if re.search(r"\[(error|critical)\]", line) and "certificate" not in line]

    def install():
        said = ctl("module_install", module)
        check(os.path.exists("%s/%s/ebin/%s.beam" % (OWN, module, module)), "module_install: %s %s" % (said, log()[-600:]))
        return "built by ejabberd from its folder"

    def put(with_it):
        since = len(log())
        configure(with_it)
        said = ctl("reload_config")
        time.sleep(1.5)
        bad = errors(since)
        check(not said and not bad, said[:300] + " // ".join(bad))
        if with_it and "says" in r:
            check(r["says"] in log(since), "it does not say in the log: " + r["says"])
        return "yes"

    print("== " + module, flush=True)
    for d in (HOME + "/database", HOME + "/logs", HOME + "/upload", OWN):
        shutil.rmtree(d, ignore_errors=True)
        os.makedirs(d)
    configure(False)
    shutil.copytree(os.path.join(MODULES, module), OWN + "/sources/" + module)
    subprocess.run(["chown", "-R", "ejabberd", HOME + "/"])
    ejabberd = subprocess.Popen(["su", "ejabberd", "-s", "/bin/sh", "-c", "cd /opt/ejabberd; exec ejabberdctl foreground"],
                                stdout=open("/tmp/out", "w"), stderr=subprocess.STDOUT)
    for _ in range(60):
        time.sleep(1)
        if "is started" in ctl("status") and "Start accepting TLS connections" in log():
            break
    for name in ("ann", "bob"):
        ctl("register", name, DOMAIN, A.PW)
    since = len(log())
    if step("installs", install) and step("loads", lambda: put(True)):
        step("does", r["main"])
        step("unloads", lambda: put(False))
        try:
            seen = r["main"]()
        except Exception as e:
            print("  ok   %-10s without it: %s" % (STORAGE, str(e)[:200]), flush=True)
        else:
            step("without it", lambda: check(False, "all is as with it: " + seen))
        step("loads again", lambda: put(True))
        step("does then", r["main"])
        crashes = [e for e in errors(since) if re.search(r"crash|undef|badmatch|function_clause", e)]
        if crashes:
            step("its log", lambda: check(False, " // ".join(crashes)[:900]))
    if failed and os.environ.get("KEEP"):
        print("\n".join("     | " + line[:300] for line in log().splitlines()[-40:]))
    ctl("stop")
    ejabberd.wait(60)
    return failed


def main():
    there = sorted(m for m in os.listdir(MODULES) if m.startswith("mod_"))
    missing = [m for m in there if m not in ROWS]
    check(not missing, "no row for " + " ".join(missing))
    shutil.rmtree(A.ROOT, ignore_errors=True)
    os.makedirs(A.ROOT)
    A.certificates()
    with open("/etc/hosts", "a") as f:
        f.write("127.0.0.1 alone.test rooms.alone.test upload.alone.test push.alone.test\n")
    failed = {m: f for n, m in enumerate(sys.argv[2:] or there, 1) for f in [row(n, m)] if f}
    print("%s: %s" % (STORAGE, "FAILED: " + "; ".join("%s (%s)" % (m, ", ".join(f)) for m, f in failed.items())
                      if failed else "every module by itself"))
    sys.exit(bool(failed))


if __name__ == "__main__":
    main()
