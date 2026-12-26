"""What tests/uploads-s3*.sh ask of the uploads: files are sent as a client
does, and got as anybody with the link does. A file's content follows from its
name, so any run can tell the right bytes.

  put    SERVICE JID PASSWORD XMPP BASE NAME:SIZE:TYPE...   prints NAME URL a line, on stderr why not
  put-browser ...          as put, and an answer without CORS headers counts as none
  get    BASE [RANGE]      stdin: NAME:SIZE URL lines; prints NAME, the status, `right`, `WRONG` or the bytes' number
  head   BASE              the same lines; the headers that matter
  marked SERVICE JID PASSWORD XMPP BASE     sends a file with the mark of a hollow one, and asks for it: PUT <status>, GET <status>
  delete SERVICE JID PASSWORD XMPP URL
  slot   SERVICE JID PASSWORD XMPP NAME:SIZE:TYPE           prints NAME:SIZE GET PUT, a slot and nothing sent
  useslot BASE             stdin: that line; the file is sent, and printed as put does
"""
import hashlib, http.client, importlib.util, socket, ssl, sys, urllib.parse, uuid
from xml.sax.saxutils import quoteattr

spec = importlib.util.spec_from_file_location("xmpp_client", "/c.py")
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)


def content(name, size):
    head = b"\x89PNG\r\n\x1a\n" if name.endswith(".png") else b""
    return (head + hashlib.shake_128(name.encode()).digest(size))[:size]


def ask(base, method, url, body=None, headers={}):
    u, b = urllib.parse.urlsplit(url), urllib.parse.urlsplit(base)
    k = http.client.HTTPConnection(b.hostname, b.port, timeout=60)
    if b.scheme == "https":     # https://NAME@host:port: NAME is asked for
        k.sock = ssl._create_unverified_context().wrap_socket(socket.create_connection((b.hostname, b.port), timeout=60), server_hostname=b.username or b.hostname)
    path = urllib.parse.quote(u.path, safe="/%~!$&'()*+,;=:@")      # (ejabberd gives letters of any alphabet as they are)
    k.request(method, path + ("?" + u.query if u.query else ""), body=body, headers={"Host": u.netloc, **headers})
    r = k.getresponse()
    try:
        return r.status, {a.lower(): v for a, v in r.getheaders()}, r.read()
    except http.client.IncompleteRead as e:
        return r.status, {}, e.partial + b"(cut)"


def login(jid, password, xmpp):
    host, _, port = xmpp.partition(":")
    return c.sasl2_password(host, int(port), jid, password, str(uuid.uuid4()))[0]


def files():
    for line in sys.stdin:
        what, url = line.split()
        name, _, size = what.rpartition(":")
        yield name, int(size), url


cmd, args = sys.argv[1], sys.argv[2:]
if cmd in ("put", "put-browser"):
    service, jid, password, xmpp, base, *items = args
    s = login(jid, password, xmpp)
    for n, item in enumerate(items):
        name, size, kind = item.split(":")
        r = c.ask(s, "<request xmlns='%s' filename=%s size='%s' content-type=%s/>" % (c.NS_UPLOAD, quoteattr(name), size, quoteattr(kind)), "u%d" % n, "get", service)
        slot = r.find("{%s}slot" % c.NS_UPLOAD)
        if slot is None:
            print(name, c.condition(r), file=sys.stderr)
            continue
        headers = {h.get("name"): h.text for h in slot.iter("{%s}header" % c.NS_UPLOAD)}
        headers["Content-Type"] = kind
        headers["Origin"] = "https://app.example.org"
        status, h, _ = ask(base, "PUT", slot.find("{%s}put" % c.NS_UPLOAD).get("url"), content(name, int(size)), headers)
        if cmd == "put-browser" and "access-control-allow-origin" not in h:
            print(name, "PUT", status, "without CORS: no browser takes that answer", file=sys.stderr)
        elif status == 201:
            print("%s:%s %s" % (name, size, slot.find("{%s}get" % c.NS_UPLOAD).get("url")))
        else:
            print(name, "PUT", status, file=sys.stderr)
elif cmd == "slot":
    service, jid, password, xmpp, item = args
    name, size, kind = item.split(":")
    r = c.ask(login(jid, password, xmpp), "<request xmlns='%s' filename=%s size='%s' content-type=%s/>" % (c.NS_UPLOAD, quoteattr(name), size, quoteattr(kind)), "u1", "get", service)
    print("%s:%s" % (name, size), *(next(r.iter("{%s}%s" % (c.NS_UPLOAD, x))).get("url") for x in ("get", "put")))
elif cmd == "useslot":
    what, get, put = sys.stdin.read().split()
    name, _, size = what.rpartition(":")
    status = ask(args[0], "PUT", put, content(name, int(size)))[0]
    print(what, get) if status == 201 else print(name, "PUT", status, file=sys.stderr)
elif cmd == "get":
    for name, size, url in files():
        want = content(name, size)
        if len(args) > 1:
            a, b = map(int, args[1].split("-"))
            want = want[a:b + 1]
        status, _, body = ask(args[0], "GET", url, headers={"Range": "bytes=" + args[1]} if len(args) > 1 else {})
        print(name, status, "right" if body == want else "%d bytes" % len(body) if status != 200 else "WRONG")
elif cmd == "head":
    for name, size, url in files():
        status, h, _ = ask(args[0], "HEAD", url)
        print(name, status, *("%s=%s" % (k, h[k].strip('"')) for k in ("content-type", "content-length", "content-disposition", "content-security-policy",
              "access-control-allow-origin", "last-modified", "etag", "cache-control") if k in h))
elif cmd == "marked":
    service, jid, password, xmpp, base = args
    body = b"p" * 4096 + b"\0hollow, in S3\0\1" + bytes(90000)
    r = c.ask(login(jid, password, xmpp), "<request xmlns='%s' filename='m.bin' size='%d' content-type='a/b'/>" % (c.NS_UPLOAD, len(body)), "u1", "get", service)
    slot = r.find("{%s}slot" % c.NS_UPLOAD)
    headers = {h.get("name"): h.text for h in slot.iter("{%s}header" % c.NS_UPLOAD)}
    put, h, _ = ask(base, "PUT", slot.find("{%s}put" % c.NS_UPLOAD).get("url"), body, {"Content-Type": "a/b", "Origin": "https://app.example.org", **headers})
    print("PUT %d%s, GET %d" % (put, "" if "access-control-allow-origin" in h else " without CORS", ask(base, "GET", slot.find("{%s}get" % c.NS_UPLOAD).get("url"))[0]))
elif cmd == "delete":
    service, jid, password, xmpp, url = args
    print(c.condition(c.ask(login(jid, password, xmpp), "<delete xmlns='%s' url=%s/>" % (c.NS_UPLOAD_DELETE, quoteattr(url)), "d1", "set", service)))
