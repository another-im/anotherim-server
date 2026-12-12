#!/usr/bin/env python3
"""The media block's upload store (tests/matrix/media.sh): a stand-in for the
TLS proxy and ejabberd's upload listener that mod_http_upload's slots
point at (their URLs are under UPLOAD_URL), run in the rig's client
container as store.test, plain HTTP on 9000 and HTTPS on 9443 under the
rig CA's certificate for store.test (UPLOAD_URL=https://store.test:9443/files/
in the rig's make env: a real client, libtacky's, refuses a slot that is
not https, as XEP-0363 asks). A PUT under /files/ keeps the bytes and their type (the
rig checks the gateway's path, not mod_http_upload's own serving, which
make test-login does), a GET or HEAD gives them back, anything else is 404.

  store.py [PORT [TLSPORT CERT KEY]]
"""

import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

objects = {}


class Store(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def key(self):
        path = urlsplit(self.path).path
        return path if path.startswith("/files/") and len(path) > len("/files/") else None

    def do_PUT(self):
        k = self.key()
        n = int(self.headers.get("Content-Length") or 0)
        data = self.rfile.read(n)
        if k is None:
            return self.answer(404)
        objects[k] = (self.headers.get("Content-Type") or "application/octet-stream", data)
        self.answer(200)

    def do_GET(self, head=False):
        k = self.key()
        if k not in objects:
            return self.answer(404)
        mime, data = objects[k]
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if not head:
            self.wfile.write(data)

    def do_HEAD(self):
        self.do_GET(head=True)

    def answer(self, code):
        self.send_response(code)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, fmt, *args):
        sys.stderr.write("store: %s\n" % (fmt % args))


if __name__ == "__main__":
    import ssl, threading
    if len(sys.argv) > 4:
        tls = ThreadingHTTPServer(("0.0.0.0", int(sys.argv[2])), Store)
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(sys.argv[3], sys.argv[4])
        tls.socket = ctx.wrap_socket(tls.socket, server_side=True)
        threading.Thread(target=tls.serve_forever, daemon=True).start()
    ThreadingHTTPServer(("0.0.0.0", int(sys.argv[1]) if len(sys.argv) > 1 else 9000), Store).serve_forever()
