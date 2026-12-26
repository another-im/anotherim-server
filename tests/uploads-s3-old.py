"""A stand-in for a program that stores ejabberd's uploads in S3 by the
external_secret way, for tests/uploads-s3-take.sh: PUT /upload/<path>?v=HMAC
is stored under <path>, decoded; GET gives it back. The store by the
environment (S3_ENDPOINT, S3_REGION, S3_BUCKET, S3_KEY, S3_SECRET, S3_CA).

  uploads-s3-old.py SECRET        serves on 8080
  uploads-s3-old.py sum           what the store says to a file with a wrong sum, and with the right one
  uploads-s3-old.py fill N        N small and larger objects of a hundred made up accounts
"""
import concurrent.futures, datetime, hashlib, hmac, http.client, http.server, os, ssl, sys, threading, urllib.parse

E = os.environ
HOST = urllib.parse.urlsplit(E["S3_ENDPOINT"]).netloc
TLS = ssl.create_default_context(cafile=E["S3_CA"])
local = threading.local()


def s3(method, key, body=b""):
    path = "/" + E["S3_BUCKET"] + "/" + urllib.parse.quote(key, safe="/-_.~")
    now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    digest, names = hashlib.sha256(body).hexdigest(), "host;x-amz-content-sha256;x-amz-date"
    canonical = "\n".join([method, path, "", "host:" + HOST, "x-amz-content-sha256:" + digest, "x-amz-date:" + now, "", names, digest])
    scope = "%s/%s/s3/aws4_request" % (now[:8], E["S3_REGION"])
    k = ("AWS4" + E["S3_SECRET"]).encode()
    for part in (now[:8], E["S3_REGION"], "s3", "aws4_request"):
        k = hmac.new(k, part.encode(), hashlib.sha256).digest()
    sig = hmac.new(k, "\n".join(["AWS4-HMAC-SHA256", now, scope, hashlib.sha256(canonical.encode()).hexdigest()]).encode(), hashlib.sha256).hexdigest()
    if not getattr(local, "c", None):
        local.c = http.client.HTTPSConnection(HOST, context=TLS, timeout=60)
    local.c.request(method, path, body or None, {"x-amz-content-sha256": digest, "x-amz-date": now, "Content-Length": str(len(body)),
                    "Authorization": "AWS4-HMAC-SHA256 Credential=%s/%s, SignedHeaders=%s, Signature=%s" % (E["S3_KEY"], scope, names, sig)})
    r = local.c.getresponse()
    return r.status, r.read()


class Old(http.server.BaseHTTPRequestHandler):
    def answer(self, status, body=b""):
        self.send_response(status)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_PUT(self):
        u, body = urllib.parse.urlsplit(self.path), self.rfile.read(int(self.headers["Content-Length"]))
        key = urllib.parse.unquote(u.path[len("/upload/"):])
        want = hmac.new(sys.argv[1].encode(), ("%s %d" % (key, len(body))).encode(), hashlib.sha256).hexdigest()
        if urllib.parse.parse_qs(u.query).get("v") != [want]:
            return self.answer(403)
        self.answer(201 if s3("PUT", key, body)[0] == 200 else 502)

    def do_GET(self):
        self.answer(*s3("GET", urllib.parse.unquote(urllib.parse.urlsplit(self.path).path[len("/upload/"):])))

    def log_message(self, *a):
        pass


if sys.argv[1] == "sum":
    real, said = hashlib.sha256, []
    for spoil in True, False:
        hashlib.sha256 = (lambda d=b"": real(b"wrong") if d == b"content" else real(d)) if spoil else real
        said.append(str(s3("PUT", "sum/test/x", b"content")[0]))
    s3("DELETE", "sum/test/x")
    print(*said)
elif sys.argv[1] == "fill":
    def one(i):
        body = hashlib.shake_128(b"%d" % i).digest(1000 if i % 4 else 70000)
        for _ in range(5):
            try:
                assert s3("PUT", "%s/%s/f%d.png" % (hashlib.sha1(b"u%d" % (i % 100)).hexdigest(), hashlib.sha256(b"%d" % i).hexdigest()[:40], i), body)[0] == 200
                return
            except (OSError, http.client.HTTPException, AssertionError):
                local.c = None
        raise SystemExit("the store takes nothing")
    with concurrent.futures.ThreadPoolExecutor(16) as pool:
        list(pool.map(one, range(int(sys.argv[2]))))
else:
    http.server.ThreadingHTTPServer(("", 8080), Old).serve_forever()
