# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
"""For tests/devicepush.sh. An App Server's stand-in, a component:
    devicepush.py server HOST PORT SECRET NAME      a line for each publish: `pub NODE FIELD=VALUE...`, or `pub NODE -` for one that says nothing
Openfire's administration pages, as a browser uses them:
    devicepush.py upload|delete|reload HOST FILE|PLUGIN
    devicepush.py plugins HOST                      `NAME VERSION` each
    devicepush.py property HOST KEY=VALUE..."""
import hashlib, http.cookiejar, re, socket, sys, urllib.parse, urllib.request
import xml.etree.ElementTree as ET
from xml.sax.saxutils import quoteattr


def server(host, port, secret, name):
    k = socket.create_connection((host, int(port)), 30)
    k.sendall(("<stream:stream xmlns='jabber:component:accept' xmlns:stream='http://etherx.jabber.org/streams' to=%s>" % quoteattr(name)).encode())
    k.settimeout(None)
    p, depth = ET.XMLPullParser(("start", "end")), 0
    while True:
        data = k.recv(65536)
        if not data:
            sys.exit("closed")
        p.feed(data)
        for event, e in p.read_events():
            if event == "start":
                depth += 1
                if depth == 1:
                    k.sendall(("<handshake>%s</handshake>" % hashlib.sha1((e.get("id") + secret).encode()).hexdigest()).encode())
                continue
            depth -= 1
            if depth != 1:
                continue
            if e.tag.endswith("}handshake"):
                print("connected", flush=True)
            if e.tag.endswith("}iq") and e.get("type") in ("get", "set"):
                publish = e.find(".//{http://jabber.org/protocol/pubsub}publish")
                if publish is not None:
                    note = publish.find(".//{urn:xmpp:push:0}notification")
                    fields = ["%s=%s" % (f.get("var"), (f.findtext("{jabber:x:data}value") or "").replace(" ", "_"))
                              for f in note.iter("{jabber:x:data}field") if f.get("type") != "hidden"]
                    print("pub", publish.get("node"), *(fields or ["-"]), flush=True)
                k.sendall(("<iq type='result' id=%s from=%s to=%s/>" % (quoteattr(e.get("id")), quoteattr(e.get("to")), quoteattr(e.get("from")))).encode())


class Console:
    def __init__(self, host):
        self.base = "http://%s:9090/" % host
        self.open_ = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar())).open
        page = self.get("login.jsp")
        self.post("login.jsp", {"login": "true", "username": "admin", "password": "admin", "csrf": self.csrf(page)})

    def get(self, path):
        with self.open_(self.base + path, timeout=30) as a:
            return a.read().decode()

    def post(self, path, form, kind=None):
        data = form if kind else urllib.parse.urlencode(form).encode()
        with self.open_(urllib.request.Request(self.base + path, data, {"Content-Type": kind} if kind else {}), timeout=60) as a:
            return a.geturl()

    @staticmethod
    def csrf(page):
        return re.search(r'name="csrf" value="([^"]+)"|csrf=([^"&]+)"', page).group(1) or re.search(r'csrf=([^"&]+)"', page).group(1)


def main(what, host, *args):
    if what == "server":
        return server(host, *args)
    c = Console(host)
    if what == "property":
        for a in args:
            key, value = a.split("=", 1)
            c.post("server-properties.jsp", {"action": "save", "key": key, "value": value, "encrypt": "false", "csrf": c.csrf(c.get("server-properties.jsp"))})
        return
    page = c.get("plugin-admin.jsp")
    if what == "plugins":
        for row in re.findall(r"<tr.*?</tr>", page, re.S):
            words = re.sub(r"<[^>]+>", " ", row).split()
            version = [w for w in words if re.fullmatch(r"\d+\.\d+\.\d+.*", w)]
            if version:
                print(" ".join(words)[:60], "|", version[0])
        return
    if what == "upload":
        name = args[0].rsplit("/", 1)[-1]
        body = (b"--xxxx\r\nContent-Disposition: form-data; name=\"uploadfile\"; filename=\"%s\"\r\nContent-Type: application/java-archive\r\n\r\n"
                % name.encode()) + open(args[0], "rb").read() + b"\r\n--xxxx--\r\n"
        print(c.post("plugin-admin.jsp?uploadplugin&csrf=" + c.csrf(page), body, "multipart/form-data; boundary=xxxx"))
    else:
        print(c.post("plugin-admin.jsp", {what + "plugin": args[0], "csrf": c.csrf(page)}))


main(*sys.argv[1:])
