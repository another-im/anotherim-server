#!/usr/bin/env python3
"""The Telegram gateway's own HTTPS listener, as compose runs it
(tests/login.sh): a stand-in for its /tg/ routes, and a client.

  tg-https.py backend          serve GET /tg/health -> "ok" over TLS on
                               TACKYGRAM_HTTPS_LISTEN ([host]:port) with the
                               certificate TACKYGRAM_TLS_CERT and key
                               TACKYGRAM_TLS_KEY, until killed
  tg-https.py client URL CA    GET URL (TACKYGRAM_PROXY_URL + "health") on
                               127.0.0.1 at URL's port, the certificate
                               checked against CA for URL's host: prints
                               "health: ok", or what failed
"""
import http.client
import http.server
import os
import socket
import ssl
import sys
import urllib.parse


class Gateway(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_GET(self):
        body = b"ok" if self.path == "/tg/health" else b"no"
        self.send_response(200 if body == b"ok" else 404)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def backend():
    host, _, port = os.environ["TACKYGRAM_HTTPS_LISTEN"].rpartition(":")
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(os.environ["TACKYGRAM_TLS_CERT"], os.environ["TACKYGRAM_TLS_KEY"])
    srv = http.server.ThreadingHTTPServer((host or "0.0.0.0", int(port)), Gateway)
    srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
    srv.serve_forever()


def client(url, ca):
    u = urllib.parse.urlsplit(url)
    ctx = ssl.create_default_context(cafile=ca)
    try:
        c = http.client.HTTPSConnection("127.0.0.1", u.port, timeout=15, context=ctx)
        # the name checked is the URL's, as a client of the link would
        c.sock = ctx.wrap_socket(socket.create_connection(("127.0.0.1", u.port), 15),
                                 server_hostname=u.hostname)
        c.request("GET", u.path, headers={"Host": u.netloc})
        r = c.getresponse()
        print(f"health: {r.read().decode() if r.status == 200 else r.status}")
    except Exception as e:  # noqa: BLE001 - the check prints what failed
        print(f"health: {type(e).__name__}: {e}")


if __name__ == "__main__":
    if sys.argv[1] == "backend":
        backend()
    else:
        client(sys.argv[2], sys.argv[3])
