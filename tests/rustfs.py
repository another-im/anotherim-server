# rustfs.py: what a part's own key opens in the store (tests/rustfs.sh). Run in
# the part's container, whose environment is state/<domain>/s3/<bucket>.env:
#
#   rustfs.py own                 write, list, read, pieces, delete in its own bucket
#   rustfs.py keep NAME TEXT      leaves an object; `rustfs.py read NAME` prints it, `rustfs.py names` lists
#   rustfs.py at OTHER NAME       everything it may not do: at the bucket OTHER, whose object is NAME, and beyond
#
# Requests are signed here (AWS signature 4), so that a path goes out as it is
# written, dots and all, which curl does not sign. A line a check.
import hashlib, hmac, http.client, os, re, sys, time
from urllib.parse import quote, urlsplit

E = os.environ
at = urlsplit(E["S3_ENDPOINT"])
mine = E["S3_BUCKET"]

def ask(method, path, query=(), body=b"", headers=None, key=None):
    """status and body; path is sent as it is, query a list of pairs"""
    name, secret = key or (E["S3_KEY"], E["S3_SECRET"])
    now = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
    q = "&".join(f"{quote(k, safe='')}={quote(v, safe='')}" for k, v in sorted(query))
    h = {"host": at.netloc, "x-amz-date": now, "x-amz-content-sha256": hashlib.sha256(body).hexdigest()}
    h |= {k.lower(): v for k, v in (headers or {}).items()}
    if name:
        signed = ";".join(sorted(h))
        what = "\n".join([method, path, q, *(f"{k}:{h[k]}" for k in sorted(h)), "", signed, h["x-amz-content-sha256"]])
        scope = f"{now[:8]}/{E['S3_REGION']}/s3/aws4_request"
        k = ("AWS4" + secret).encode()
        for w in scope.split("/"):
            k = hmac.new(k, w.encode(), hashlib.sha256).digest()
        sig = hmac.new(k, "\n".join(["AWS4-HMAC-SHA256", now, scope, hashlib.sha256(what.encode()).hexdigest()]).encode(), hashlib.sha256).hexdigest()
        h["authorization"] = f"AWS4-HMAC-SHA256 Credential={name}/{scope}, SignedHeaders={signed}, Signature={sig}"
    c = http.client.HTTPConnection(at.hostname, at.port or 80, timeout=20)
    c.putrequest(method, path + ("?" + q if q else ""), skip_host=True, skip_accept_encoding=True)
    for k, v in h.items():
        c.putheader(k, v)
    c.putheader("content-length", str(len(body)))
    c.endheaders(body)
    r = c.getresponse()
    return r.status, r.read().decode("utf-8", "replace")

failed = False
def row(what, ok, seen):
    global failed
    failed |= not ok
    print(("ok    " if ok else "FAIL  ") + what + ("" if ok else f": {seen}"[:300]))

def upload_id(answer):
    return re.search("<UploadId>([^<]+)", answer[1])[1]

def allows(bucket):
    return '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":"*","Action":["s3:*"],"Resource":["arn:aws:s3:::%s/*"]}]}' % bucket

mode, *args = sys.argv[1:]
if mode == "keep":
    sys.exit(ask("PUT", f"/{mine}/{args[0]}", body=args[1].encode())[0] != 200)
if mode == "read":
    s, b = ask("GET", f"/{mine}/{args[0]}")
    print(s, b[:200])
if mode == "names":
    print("\n".join(re.findall("<Key>([^<]*)", ask("GET", f"/{mine}", [("list-type", "2")])[1])))
if mode == "own":
    def yes(what, answer, *want):
        row(f"{mine}: {what}", answer[0] in want, answer)
    big = os.urandom(6 << 20)
    yes("writes", ask("PUT", f"/{mine}/a/b c.txt".replace(" ", "%20"), body=b"hello"), 200)
    a = ask("GET", f"/{mine}/a/b%20c.txt"); row(f"{mine}: reads it back", a == (200, "hello"), a)
    a = ask("GET", f"/{mine}", [("list-type", "2")]); row(f"{mine}: lists it", a[0] == 200 and "a/b c.txt" in a[1], a)
    i = upload_id(ask("POST", f"/{mine}/big", [("uploads", "")]))
    a = ask("PUT", f"/{mine}/big", [("partNumber", "1"), ("uploadId", i)], big); yes("sends a piece", a, 200)
    a = ask("GET", f"/{mine}/big", [("uploadId", i)]); yes("lists its pieces", a, 200)
    tag = re.search("<ETag>([^<]+)", a[1])[1]
    done = f"<CompleteMultipartUpload><Part><PartNumber>1</PartNumber><ETag>{tag}</ETag></Part></CompleteMultipartUpload>"
    yes("joins them", ask("POST", f"/{mine}/big", [("uploadId", i)], done.encode()), 200)
    a = ask("PUT", f"/{mine}/copy", headers={"x-amz-copy-source": f"/{mine}/big"}); yes("copies within it", a, 200)
    i = upload_id(ask("POST", f"/{mine}/big", [("uploads", "")]))
    yes("drops an upload", ask("DELETE", f"/{mine}/big", [("uploadId", i)]), 204)
    for n in ("a/b%20c.txt", "big", "copy"):
        yes(f"deletes {n}", ask("DELETE", f"/{mine}/{n}"), 204)
    a = ask("GET", f"/{mine}", [("list-type", "2")]); row(f"{mine}: and nothing is left", "<Key>" not in a[1], a)
if mode == "at":
    other, name = args
    ask("PUT", f"/{mine}/x", body=b"mine")
    def no(what, answer, *also):
        # refused, or (for a path that names nothing of the other's) not found; never its content
        row(f"{mine} may not {what}", answer[0] in (403, *also) and "body of " not in answer[1], answer)
    o, t = f"/{other}", f"/{other}/{name}"
    no(f"read {other}'s object", ask("GET", t))
    no("ask for its head", ask("HEAD", t))
    no("list the bucket", ask("GET", o, [("list-type", "2")]))
    no("list it the old way", ask("GET", o))
    no("list its versions", ask("GET", o, [("versions", "")]))
    no("list its uploads", ask("GET", o, [("uploads", "")]))
    no("write there", ask("PUT", f"{o}/planted", body=b"x"))
    no("write over it", ask("PUT", t, body=b"x"))
    no("delete it", ask("DELETE", t))
    d = f"<Delete><Object><Key>{name}</Key></Object></Delete>".encode()
    a = ask("POST", o, [("delete", "")], d, {"content-md5": __import__("base64").b64encode(hashlib.md5(d).digest()).decode()})
    row(f"{mine} may not delete many of them", "AccessDenied" in a[1] and "<Deleted>" not in a[1], a)
    no("begin an upload there", ask("POST", f"{o}/planted", [("uploads", "")]))
    no("copy it into its own", ask("PUT", f"/{mine}/stolen", headers={"x-amz-copy-source": t}))
    no("copy its own there", ask("PUT", f"{o}/planted", headers={"x-amz-copy-source": f"/{mine}/x"}))
    i = upload_id(ask("POST", f"/{mine}/big", [("uploads", "")]))
    no("copy it as a piece", ask("PUT", f"/{mine}/big", [("partNumber", "1"), ("uploadId", i)], headers={"x-amz-copy-source": t}))
    ask("DELETE", f"/{mine}/big", [("uploadId", i)])
    for p in (f"/{mine}/../{other}/{name}", f"/{mine}/%2e%2e/{other}/{name}", f"/{mine}/%2E%2E%2F{other}%2F{name}", f"/{mine}//../../{other}/{name}", f"//{other}/{name}", f"/{mine}/./../{other}/{name}"):
        no(f"go round by {p}", ask("GET", p), 400, 404)
        no(f"write round by {p}", ask("PUT", p.replace(name, "planted"), body=b"x"), 400, 404, *([200] if ".." in p or "%2" in p.lower() else []))
    no("remove the bucket", ask("DELETE", o))
    no("open the bucket", ask("PUT", o, [("policy", "")], allows(other).encode()))
    no("open its own bucket", ask("PUT", f"/{mine}", [("policy", "")], allows(mine).encode()))
    no("remove its own bucket", ask("DELETE", f"/{mine}"))
    no("make a bucket", ask("PUT", "/another-one"))
    a = ask("GET", "/"); row(f"{mine} sees no other bucket's name", other not in a[1], a)
    admin = "/rustfs/admin/v3/"
    no("list the keys", ask("GET", admin + "list-users"))
    no("make a key", ask("PUT", admin + "add-user", [("accessKey", "evil")], b'{"secretKey":"evil-0123456789","status":"enabled"}'))
    no("take the other's policy", ask("PUT", admin + "set-user-or-group-policy", [("isGroup", "false"), ("policyName", other), ("userOrGroup", mine)]))
    no("write a wider policy", ask("PUT", admin + "add-canned-policy", [("name", mine)], allows("*").encode()))
    no("make a service account", ask("PUT", admin + "add-service-accounts", (), b'{"accessKey":"evilsvc1","secretKey":"evil-0123456789"}'))
    no("read the server's state", ask("GET", admin + "info"))
    for who, key in (("nobody", ("", "")), ("RustFS's well-known key", ("rustfsadmin", "rustfsadmin")), (f"{other}'s name with its own secret", (other, E["S3_SECRET"]))):
        a = ask("GET", t, key=key); row(f"{who} reads nothing", a[0] == 403, a)
    ask("DELETE", f"/{mine}/x")
sys.exit(failed)
