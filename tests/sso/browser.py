#!/usr/bin/env python3
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
"""A person's browser for tests/sso.sh: cookies, redirects, forms, no
scripts; the rig's CA alone is trusted. Prints JSON: what the last page says.

  browser.py visit DOMAIN USER PASSWORD             sign in on https://sso.DOMAIN
  browser.py again DOMAIN USER PASSWORD             and press "Make a new password"
  browser.py link DOMAIN USER PASSWORD FILE         an account that exists: the code is read from FILE once it is there
  browser.py replay DOMAIN USER PASSWORD            the way back from the provider, asked for a second time, with the cookie and without
  browser.py leave DOMAIN USER PASSWORD             sign in, and go away while the page is being made
  browser.py othercode DOMAIN USER PASSWORD         a code the provider gave another client
  browser.py start DOMAIN                           what /start answers, not followed
  browser.py disk DOMAIN USER PASSWORD              sign in on https://cloud.DOMAIN by its button
  browser.py diskopen DOMAIN SECONDS USER PASSWORD  the same, and ask who one is once a second until refused
"""
import base64, html, http.cookiejar, json, os, re, socket, ssl, sys, time, urllib.error, urllib.parse, urllib.request

TLS = ssl.create_default_context(cafile="/rig/ca.pem")


class Stay(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a):
        return None


class Browser:
    def __init__(self):
        self.jar = http.cookiejar.CookieJar()
        self.net = urllib.request.build_opener(urllib.request.HTTPSHandler(context=TLS), urllib.request.HTTPCookieProcessor(self.jar), Stay())
        self.way = []       # every address gone to

    def one(self, url, form=None, headers={}):
        self.way.append(url)
        q = urllib.request.Request(url, data=urllib.parse.urlencode(form).encode() if form is not None else None, headers={"User-Agent": "rig", **headers})
        try:
            r = self.net.open(q, timeout=60)
        except urllib.error.HTTPError as e:
            r = e
        return r.status, r.headers, r.read().decode("utf-8", "replace")

    def go(self, url, form=None, until=None):
        for _ in range(15):
            code, head, text = self.one(url, form)
            if code not in (301, 302, 303, 307, 308):
                return code, url, text
            url, form = urllib.parse.urljoin(url, head["Location"]), None
            if until and until in url:
                return code, url, text
        raise SystemExit("too many redirects: " + url)

    def provider(self, url, user, password, until=None):
        """From url to the provider's sign-in page (Keycloak's or Dex's), fill it in, and on."""
        code, at, text = self.go(url)
        for _ in range(4):
            f = re.search(r'<form[^>]*\baction="([^"]*)"', text)
            if not f or 'type="password"' not in text and 'name="approval"' not in text:
                break
            to = urllib.parse.urljoin(at, html.unescape(f[1]))
            hidden = dict((html.unescape(n), html.unescape(v)) for n, v in re.findall(r'<input type="hidden" name="([^"]+)" value="([^"]*)"', text))
            if 'name="approval"' in text:
                form = {**hidden, "approval": "approve"}
            else:
                form = {"username": user, "password": password} if 'name="username"' in text else {"login": user, "password": password}
            was = at
            code, at, text = self.go(to, form, until)
            if "password" in form and 'type="password"' in text:
                break       # refused: once is what a person does, more is guessing
            if until and until in at or urllib.parse.urlsplit(at).netloc != urllib.parse.urlsplit(was).netloc:
                break
        return code, at, text


def say(code, at, text, **more):
    def f(pattern):
        m = re.search(pattern, text, re.S)
        return html.unescape(m[1]).strip() if m else ""
    print(json.dumps({"code": code, "at": at.split("?")[0], "title": f(r"<h1[^>]*>(.*?)</h1>"), "text": f(r"</h1>\s*<p>(.*?)</p>"),
                      "address": f(r"Address, also.*?<code>(.*?)</code>"), "password": f(r"Password for.*?<code>(.*?)</code>"),
                      "link": f(r"<p>If <code>(.*?)</code> is yours"), "id": f(r"your identifier: (.*?)<"), **more}), flush=True)


def form(b, at, text, action, **more):
    t = re.search(r'action="%s"><input type="hidden" name="ticket" value="([^"]+)"' % action, text)
    return b.go(urllib.parse.urljoin(at, action), {"ticket": html.unescape(t[1]) if t else "", **more})


def whoami(b, d):
    code, _, text = b.one("https://cloud.%s/ocs/v2.php/cloud/user?format=json" % d, headers={"OCS-APIRequest": "true"})
    try:
        return json.loads(text)["ocs"]["data"]["id"] if code == 200 else ""
    except (ValueError, KeyError, TypeError):
        return ""


def main(cmd, d, *a):
    b, sso = Browser(), "https://sso." + d
    if cmd == "start":
        code, head, text = b.one(sso + "/start")
        return say(code, sso, text, to=head.get("Location", ""))
    if cmd in ("disk", "diskopen"):
        if cmd == "diskopen":
            seconds, a = int(a[0]), a[1:]
        _, at, text = b.go("https://cloud.%s/index.php/login" % d)
        # (the page's own script draws the buttons, from what lies in it in base64)
        m = re.search(r'id="initial-state-core-alternativeLogins" value="([^"]*)"', text)
        there = [x["href"] for x in json.loads(base64.b64decode(m[1])) if "/apps/anotherim/sso/" in x["href"]] if m else []
        button = len(there) == 1
        code, at, text = b.provider("https://cloud.%s%s" % (d, there[0] if button else "/index.php/apps/anotherim/sso/start"), *a)
        say(code, at, text, button=button, who=whoami(b, d), error=re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", text))[-300:] if code >= 400 else "")
        if cmd == "diskopen":
            t = time.time()
            while time.time() - t < seconds and whoami(b, d):
                time.sleep(1)
            print(json.dumps({"who": whoami(b, d), "after": round(time.time() - t)}), flush=True)
        return
    if cmd == "replay":
        jar = None
        _, back, _ = b.provider(sso + "/start", *a, until=sso + "/back?")
        kept = [c for c in b.jar if c.name == "__Host-sso"][0]
        first = b.go(back)
        second = b.go(back)
        b.jar.set_cookie(kept)
        third = b.go(back)
        return say(*first, second=second[0], with_cookie=third[0], shown="Password for" in second[2] + third[2])
    if cmd == "leave":
        _, back, _ = b.provider(sso + "/start", *a, until=sso + "/back?")
        u = urllib.parse.urlsplit(back)
        c = TLS.wrap_socket(socket.create_connection((u.netloc, 443), 30), server_hostname=u.netloc)
        c.sendall(("GET %s?%s HTTP/1.1\r\nHost: %s\r\nCookie: %s\r\n\r\n" % (u.path, u.query, u.netloc,
                  "; ".join("%s=%s" % (k.name, k.value) for k in b.jar if k.domain.startswith("sso.")))).encode())
        time.sleep(.02)
        c.close()
        return print(json.dumps({"left": True}), flush=True)
    if cmd == "othercode":
        # the provider signs in to another client; its code comes back into a sign-in of ours
        code, head, _ = b.one(sso + "/start")
        state = urllib.parse.parse_qs(urllib.parse.urlsplit(head["Location"]).query)["state"][0]
        other = "https://id.%s/realms/main/protocol/openid-connect/auth?" % d + urllib.parse.urlencode(
            {"client_id": "shop", "response_type": "code", "scope": "openid", "redirect_uri": "https://shop.invalid/cb", "state": "x"})
        _, at, _ = b.provider(other, *a, until="https://shop.invalid/")
        theirs = urllib.parse.parse_qs(urllib.parse.urlsplit(at).query)["code"][0]
        return say(*b.go(sso + "/back?" + urllib.parse.urlencode({"code": theirs, "state": state})))
    code, at, text = b.provider(sso + "/start", *a[:2])
    if cmd == "again":
        was = re.search(r"Password for.*?<code>(.*?)</code>", text, re.S)
        code, at, text = form(b, at, text, "/new-password")
        return say(code, at, text, was=was[1] if was else "")
    if cmd == "link":
        say(code, at, text)
        for _ in range(60):
            if os.path.exists(a[2]) and os.path.getsize(a[2]):
                break
            time.sleep(1)
        wrong = form(b, at, text, "/link", code="00000000")
        code, at, text = form(b, wrong[1], wrong[2], "/link", code=open(a[2]).read().strip())
        return say(code, at, text, wrong=wrong[0])
    say(code, at, text, hosts=sorted({urllib.parse.urlsplit(u).netloc for u in b.way}))


try:
    main(*sys.argv[1:])
except (OSError, LookupError, TypeError) as e:      # no page to read: said in one line, as the others
    print(json.dumps({"code": 0, "failed": "%s: %s" % (type(e).__name__, e)}))
