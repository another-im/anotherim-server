#!/usr/bin/env python3
"""The XMPP client of the live tests (login.sh, push.sh), with nothing but the
standard library: direct TLS (the certificate is not checked; the test's is
self-signed) and SASL2 (XEP-0388) with Bind 2, by SCRAM-SHA-256 without
channel binding or by a FAST token (XEP-0484, HT-SHA-256-NONE).

  xmpp-client.py login HOST PORT JID PASSWORD NEWPASSWORD
      a password login asking for a FAST token, a login with the token, a
      password change (XEP-0077) from that session and then from a password
      session, and which credentials work after it. Prints one
      `<what>: <outcome>` line per step.

  xmpp-client.py services HOST PORT JID PASSWORD
      what the account is offered: the domain's disco#items, the hosts of
      the STUN/TURN services (XEP-0215; all of them unless there are four),
      the number of ad-hoc commands on the domain, the domain's entity time
      (XEP-0202, `utc <stamp>` or the error). One `<what>: <values>` line
      each.

  xmpp-client.py send HOST PORT JID PASSWORD TO BODY...
      log in and send one chat message per BODY, then wait a second so they
      are routed before the stream closes. Prints `sent`.

  xmpp-client.py pepquota HOST PORT JID PASSWORD
      fill the account's PEP (mod_pep_quota) with items of 200000 bytes
      until a publish is refused; then read the first and the last back,
      replace one with less, retract one and publish again, and a
      max_items 1 node's new item that replaces its old. Prints
      `<what>: <outcome>` lines.

  xmpp-client.py upload HOST PORT JID PASSWORD SERVICE BASE...
      a XEP-0363 slot from SERVICE, its PUT and GET URLs printed (`put
      <URL>`, `get <URL>`); the file PUT through the first BASE (an
      http(s)://host:port standing in for the URLs' own, the Host header
      theirs, as a TLS proxy would), one of the wrong size refused, then read back through each
      BASE (`get through <BASE>: <status> <same|different>`) and an
      OPTIONS's CORS header (`cors: <Access-Control-Allow-Origin>`).

  xmpp-client.py peplast HOST PORT DOMAIN
      the last PEP items a user gets as it comes online (mod_pubsub):
      dora@DOMAIN (online) has published to urn:test:pep, eli@DOMAIN (her
      contact, subscription both; caps with urn:test:pep+notify, answered
      once so that the server knows them) logs in again and is sent her
      last item, from her bare JID; fay@DOMAIN, subscribed explicitly to
      dora's open node urn:test:pep:open and not her contact, gets its
      last item from dora's bare JID too when she comes online. Every
      password is secret-<name>. Prints `<what>: <outcome>` lines.

  xmpp-client.py raw HOST PORT JID PASSWORD STANZA...
      log in and send each STANZA as written (a forgery), then wait a second
  xmpp-client.py kinds HOST PORT JID PASSWORD TO
      log in and send TO an album in the desktop's XEP-0447 form (a
      body-less announcement, two source attachments, a caption), a poll
      vote, a poll results correction, a live location's move and an
      OMEMO message with https://ns.another.im/push-hint/0's <no-push/>. Prints
      `sent`.
  xmpp-client.py quiet HOST PORT JID PASSWORD TO BODY
      as send, one chat message sent quietly: with https://ns.another.im/silent/0's
      <silent/> beside the body. Prints `sent`.

  xmpp-client.py call HOST PORT JID PASSWORD TO
      log in and call TO: a XEP-0353 <propose/> for audio, with a store
      hint, then wait a second. Prints `called`.

  xmpp-client.py subscribe HOST PORT JID PASSWORD TO TYPE NICK STATUS
      log in and send TO a presence of TYPE (subscribe, unsubscribe), with
      a XEP-0172 <nick/> NICK and a <status/> STATUS (`-`: none), then wait
      a second. Prints `sent`.

  xmpp-client.py block HOST PORT JID PASSWORD WHO
      log in and block WHO (XEP-0191). Prints the IQ's outcome.

  xmpp-client.py updist HOST PORT JID PASSWORD UP_JID SECONDS INSTANCE[:gone]...
      a UnifiedPush distributor over XMPP, as Conversations is
      (http://gultsch.de/xmpp/drafts/unified-push): log in, ask UP_JID's
      disco#info (`up feature: yes|no`), register each INSTANCE (with the
      application `app-INSTANCE`) and print `registered INSTANCE ENDPOINT
      EXPIRATION` or `refused INSTANCE <condition>`, then for SECONDS print
      each push as `push INSTANCE <base64>` (`push from <jid>` when it is
      not UP_JID's) and answer it: a result, or item-not-found for an
      INSTANCE marked `:gone` (the application unregistered).

  xmpp-client.py http METHOD URL [BODY]
      one HTTP request; BODY is `bytes:N` (N bytes 0, 1, ... 255, 0, ...)
      or text. Prints `status <code> ttl <TTL header> retry <Retry-After>`
      and, for a 200, the body.

  xmpp-client.py wsscram HOST PORT PATH JID PASSWORD FLAG
      log in over a WebSocket (RFC 7395, wss://HOST:PORT/PATH) with SASL
      SCRAM-SHA-256 and the gs2 flag FLAG (`n`: the client cannot bind,
      `y`: it can, but the server offered no -PLUS, which ejabberd refuses
      as a downgrade, a WebSocket's too). Prints `wsscram FLAG:
      success` or `wsscram FLAG: failure <condition> <text>`.

  xmpp-client.py blocked HOST PORT JID PASSWORD WHO
      log in twice (two resources, carbons on the second), block WHO
      (XEP-0191) on the first, send it a chat message and print the error
      that comes back as `error: <condition> blocked=yes|no` (blocked: the
      <blocked xmlns='urn:xmpp:blocking:errors'/> of XEP-0191), the same
      for a directed presence (`presence error: blocked=yes|no`), whether
      the second resource got a carbon of it (`carbon: yes|no`) and how
      many messages with WHO the archive holds (`archived: N`); then
      unblocks WHO.

  xmpp-client.py push HOST PORT JID PASSWORD CONTACT NAME PUSHJID NODE FIELD=VALUE...
      log in, put CONTACT in the roster as NAME, enable push (XEP-0357) at
      PUSHJID/NODE with the FIELD=VALUE publish-options (a single `-`: an
      enable with no form at all), and close the stream. Prints `enabled`, then `webpush key: yes` or `no`: whether
      PUSHJID's disco#info carries a VAPID key in its https://ns.another.im/push/webpush/0
      form, then `fcm module: NAME` (or `none`): the module its
      https://ns.another.im/push/fcm/0 form names.

  xmpp-client.py room HOST PORT JID PASSWORD ROOM NICK
      log in, join ROOM as NICK (creating it as an instant room if it is
      new), subscribe to its messages (ejabberd's MucSub), and close
      the stream. Prints `occupant id: ID`, the XEP-0421 id the room's
      self-presence carries, then `subscribed`.

  xmpp-client.py webroom HOST PORT OWNER OWNERPASSWORD JOINER JOINERPASSWORD ROOM [paste]
      OWNER makes ROOM (instant) captcha_protected; JOINER joins and is
      challenged, and solves nothing itself: the challenge is solved on its
      web page (a browser, tests/captcha/solve.mjs), which answers it, or,
      with `paste`, shows the answer, which JOINER reads from its stdin as a
      user would paste it into the form's field and answers in band.
      Prints `body url: URL` (the URL in the message's body, or `none`),
      `oob: URL` (its jabber:x:oob URL, or `none`), `fields: FIELD,...`
      and `instructions: TEXT` (the form's), with `paste` `answer: result`
      (or the error), then within 100 seconds `joined: yes` or `join
      error: CONDITION`.

  xmpp-client.py webregister HOST PORT DOMAIN USER PASSWORD
      in-band registration (XEP-0077) of a client that cannot solve the
      proof of work: prints the form's `fields: FIELD,...` and `form
      instructions: TEXT` (each), reads the answer from its stdin (as a
      user pastes what the page those instructions name shows) and submits
      it: `register USER: result` or the error.

  xmpp-client.py websub HOST PORT USER USERPASSWORD STRANGER STRANGERPASSWORD
      USER is online; STRANGER, not in USER's roster, asks for USER's
      presence; with mod_block_strangers' captcha the request is held and
      STRANGER challenged, solved on the web page as for webroom. Prints the
      challenge's `from: JID`, `body url:`, `oob:` and `fields:` lines, then
      within 100 seconds `subscribe delivered: yes` (USER got the request)
      or `subscribe delivered: no`.

  xmpp-client.py powroom HOST PORT OWNER OWNERPASSWORD JOINER JOINERPASSWORD ROOM [SUBSCRIBER SUBSCRIBERPASSWORD]
      OWNER makes ROOM (instant) and turns its captcha_protected option on;
      JOINER joins and is challenged (XEP-0158): the challenge's fields,
      the proof of work solved (hex sha256 of the form's from value and a
      counter ending with the SHA-256 field's label) and answered to the
      room with SHA-256 alone, then the join's outcome. Prints `option:
      yes` or `no`, `challenge: FIELD,...`, `answer: result` (or the
      error), `joined: yes` or `no`. With SUBSCRIBER SUBSCRIBERPASSWORD the
      room allows MUC/Sub too, and SUBSCRIBER, no member, subscribes to it
      instead of joining and solves its challenge the same way: `subscribe
      challenge: FIELD,...`, `subscribe answer: result`, `subscribed:
      result` (the subscribe's own answer, `none` within ten seconds), then
      OWNER talks in the room: `room alive: yes` when the room echoes it.
      Then the CAPTCHA grace period: JOINER's stream ends and a new one,
      on a new resource (`rejoin resource: new`), joins again: `rejoin
      challenge: none (joined)` (or `yes`); that occupant subscribes:
      `occupant subscribe challenge: none`, `occupant subscribed: result`;
      SUBSCRIBER joins from a new resource: `subscriber join challenge:
      none (joined)`; and `room alive after: yes` as above.

  xmpp-client.py groupchat HOST PORT JID PASSWORD ROOM NICK BODY [OCCUPANTID]
      log in, join ROOM as NICK, send BODY to it, with a XEP-0513 mention of
      OCCUPANTID when given, wait a second and close. Prints `sent`.

  xmpp-client.py appserver HOST PORT NAME SECRET SECONDS
      a XEP-0357 App Server as the XEP-0114 component NAME, for SECONDS:
      prints `ready` once connected, then one line per publish, answered
      with a result, `publish NODE options: F=V,... notification: F=V,...`
      (`none` for an absent form); any other iq get is answered with an
      empty disco#info.

  xmpp-client.py component HOST PORT NAME SECRET [SERVICE FIELD:VALUE]
      connect as the XEP-0114 component NAME (plain TCP) and print
      `handshake: ok` or `handshake: refused`, then one `privilege <access>:
      <type>` line per XEP-0356 permission the server grants (`privilege iq
      <namespace>: <type>` per iq namespace), or `privilege: none` when none
      is granted within three seconds. A permission of type `none` is no
      grant: with an iq grant configured, ejabberd sends every component a
      <privilege/>, all `none` for one it grants nothing. With SERVICE, then
      search the people directory there as NAME, a searcher of another
      domain, and print `find FIELD: ...` as people does; with SERVICE and
      `streamhost:`, ask the bytestreams proxy SERVICE for its streamhost
      instead and print `streamhost: ...` as proxy65 does.

  xmpp-client.py gateway HOST PORT NAME SECRET USER COUNT
      a transport (XEP-0100) as the XEP-0114 component NAME linked by USER:
      answers USER's subscribe (subscribed), asks for USER's presence
      itself, then on behalf of COUNT contacts, 1@NAME..COUNT@NAME, each
      with a nick, as a gateway does at a link; waits two seconds, closes
      and prints `asked COUNT`.

  xmpp-client.py privcomp HOST PORT NAME SECRET DOMAIN
      connect as the XEP-0114 component NAME, granted nothing by
      mod_privilege, and send what a gateway sends: two results without a
      payload (to DOMAIN and to conference.DOMAIN, as a push service
      answers a publish), then a plain disco#info get to conference.DOMAIN
      and one to DOMAIN, printing `plain iq <to>: result` (or `error
      <condition>`, or `no answer` within ten seconds) for each.

  xmpp-client.py proxy65 HOST PORT PROXY JID PASSWORD TARGET TARGETPASSWORD
      the XEP-0065 proxy PROXY: JID's disco#info of it, printed as
      `proxy: <category>/<type> <features>`, and the streamhost it gives,
      `streamhost: JID HOST PORT` (or `streamhost: error <condition>`);
      then JID and TARGET both log in and connect to that port as SOCKS5
      -- at HOST, not at the address the proxy names, which a test's
      container need not reach -- JID activates the stream for TARGET's
      full JID, `activate: result`, and sends 64 KiB through it, which
      TARGET reads back: `relayed: 65536 bytes, the same`.

  xmpp-client.py people HOST PORT JID PASSWORD SERVICE STEP...
      log in and talk to the people directory SERVICE, one line per STEP:
      `list:NAME:PHONE:CODE` (the listing iq, https://ns.another.im/directory/0; an
      empty part is left out) prints `list: result` or `list: error
      <condition>`; `find:FIELD:VALUE` (a XEP-0055 form search on name,
      phone or code) prints `find FIELD: <jid>...` (none: nothing after the
      colon), with `+ phone/code` when a result carries either, or `find
      FIELD: error <condition>`; `unlist` prints `unlist: result` or
      `unlist: error <condition>`; `info` prints `info: <category>/<type>
      <features>` from disco#info.

  xmpp-client.py schedule HOST PORT JID PASSWORD STEP...
      log in with presence and carbons, and talk to the domain's scheduler
      (https://ns.another.im/schedule/0, mod_schedule), one line per STEP; items are
      named by the test, NAME standing for the id the server gave:
      `disco` prints `disco: <feature yes|no> <limit>=<value>...`;
      `submit:NAME:TO:SECONDS:BODY[:silent]` (a chat message SECONDS from
      now, negative for the past) prints `submit NAME: result` or `submit
      NAME: error <conditions>` (the stanza's and the app's, sorted), and
      `roomsubmit:NAME:ROOM:SECONDS:BODY` the same for a groupchat message
      (`roomsubmit NAME: ...`); `list` and `list:WITH`
      print `list: <n>` and one `item NAME to=... status=... error=...
      silent=... body=...` per item (the body only with WITH); `replace:
      NAME:SECONDS[:BODY]`, `cancel:NAME` and `release:NAME` print `<step>
      NAME: result` or the error; `wait:SECONDS` reads the stream that long
      and prints, as they came since the last wait, `changed WHAT NAME
      [REASON]` for each headline, `carbon TO BODY [silent]` for each sent
      carbon, `mucsub ROOM BODY` for each MucSub message event and `message
      FROM BODY` for any other message with a body; `mam:WITH` prints `mam:
      BODY|BODY...`, the archive's messages with WITH, and `roommam:ROOM`
      `roommam: BODY|...`, the room's archive. Other test runs see the same items under `?<id>`.

  xmpp-client.py recv HOST PORT JID PASSWORD SECONDS
      log in with presence and print `message FROM BODY [silent]` for each
      message with a body that arrives within SECONDS, then catch up from
      the archive as a client does (ejabberd sends a SASL2 session that has
      MAM no offline messages) and print `archived FROM BODY [silent]` for
      each message with a body there, then `done`.

  xmpp-client.py idle HOST PORT JID PASSWORD answer|mute|mute-sm SECONDS
      log in, send presence and print `present <unix time>`; `answer` then
      answers the server's XEP-0199 pings for SECONDS (`pinged <time>`
      each) and prints `open`; `mute` reads for three seconds, prints
      `mute` and holds the connection without reading for SECONDS, then
      prints `closed by the server` or `open`; `mute-sm` the same with
      stream management and resumption asked for in Bind 2 (max 30
      seconds), printing `sm: enabled max=N` first.
  xmpp-client.py phone HOST PORT JID PASSWORD PUSHJID NODE MODE SECONDS FIELD=VALUE...
      a phone the system stops talking for: log in with XEP-0198 resumption
      asked for in Bind 2 (max 300 seconds; MODE `nosm` without), enable
      push at PUSHJID NODE with the FIELD=VALUE publish-options, send
      presence, with MODE `csi` also XEP-0352 <inactive/>, answer the
      server for three seconds, print `mute <unix time>` and then hold the
      connection without reading or writing for SECONDS, as a socket of an
      app the system froze or cut off does. MODE `sm` is the same without
      the <inactive/>, MODE `noenable` the same without the push enable
      (a session of an account whose registration another session made);
      MODE `healthy` never goes quiet: it answers the server for SECONDS,
      printing `message <unix time>` for each message, then `done`.
  xmpp-client.py register HOST PORT DOMAIN USER PASSWORD [TOKEN]
      in-band registration (XEP-0077) before authentication, as the apps
      register: ask for the form, solve the server's proof of work (the
      XEP-0158 SHA-256 field, captcha_pow: a digest of the domain and a
      nonce ending in the field's label) and submit it with USER and
      PASSWORD; with TOKEN first redeem that invitation (XEP-0401/0445
      <preauth/>). Prints `register USER: result` or `register USER:
      error <condition> <text>`.
  xmpp-client.py unregister HOST PORT JID PASSWORD
      log in and remove the account (XEP-0077 <remove/>). Prints `remove:
      result` or `remove: error <condition>`.
  xmpp-client.py cam HOST PORT JID PASSWORD OTHERJID OTHERPASSWORD
      XEP-0494 client access management (urn:xmpp:cam:0, mod_client_access)
      as JID's clients see it, each a SASL2 user agent naming its device:
      `phone` signs in asking for a FAST token with XEP-0198 resumption and
      loses its connection (hibernated), `tablet` signs in for a token and
      closes its stream, `desk` stays connected, `laptop` stays connected
      with push enabled and asks. Prints `disco: yes|no` (the account's
      disco#info lists the namespace), then for each list `list: <n>` and
      one `client DEVICE type=… connected=… auth=a,b permission=… state=…
      ip=yes|no push=<n> resource=yes|no` per client (DEVICE `-` for none);
      `revoke DEVICE: result|error <condition>` per revoke (phone, tablet,
      desk, an unknown id), `phone token: accepted|refused …`, `phone
      resume: resumed|failed|none` (a password login asking to resume the
      hibernated session), `tablet token: …`, `desk: stream error
      <condition>|open`, `other list: <outcome>` and `other revoke:
      <outcome>` (OTHERJID asking for JID's), and last `laptop token: …`
      (the asking client's own token still good).

  The foreign servers of push-public.sh (a stock ejabberd, a Prosody) are
  logged in to the RFC 6120 way, SASL PLAIN over direct TLS and a resource
  bind, since a stock server need not offer SASL2:

  xmpp-client.py pubreg HOST PORT JID PASSWORD PUSHJID FIELD=VALUE...
      log in and run the ad-hoc command https://ns.another.im/push/register/0 at
      PUSHJID with the FIELD=VALUE answers. Prints `register: completed`
      (or `register: error <condition>`), then one `FIELD: VALUE` line per
      field of the command's result form.

  xmpp-client.py fenable HOST PORT JID PASSWORD PUSHJID NODE MODE FIELD=VALUE...
      log in, enable push (XEP-0357) at PUSHJID/NODE with the FIELD=VALUE
      publish-options, and leave: MODE `offline` closes the stream (the
      account offline, its messages offline ones), MODE `hibernate` has
      XEP-0198 resumption enabled and then drops the connection without a
      word, so the session waits to be resumed and the server pushes for
      what it queues. Prints `push: result|error <condition>`, then `left`.

  xmpp-client.py fsend HOST PORT JID PASSWORD TO KIND...
      log in and send TO one stanza per KIND: `message` (a chat message
      with a body), `receipt` (a XEP-0184 <received/> alone), `chatstate`
      (a XEP-0085 <composing/> alone); a second's wait, then close. Prints
      `sent`.
  xmpp-client.py guest HOST PORT DOMAIN CONTACT ROOM MUXROOM HOLD [plain|sasl2]
      an anonymous session (SASL ANONYMOUS, RFC 4505, the RFC 6120 way and
      a resource bind, the proof of work solved; with `sasl2` over SASL2
      and Bind 2 instead, which a stock ejabberd 26.09 cannot complete and
      xmpp-sasl2-anonymous.patch makes possible, printing `sasl2:` and
      `token:` in place of `sasl1:`): the mechanisms offered (`sasl1:`), the
      proof's difficulty (`pow:`), the JID given (`guest: JID`), then what
      a guest leaves behind: a roster item for CONTACT, a PEP node (its
      nick), private storage, a vCard and a chat message to itself, each `<what>:
      <outcome>`; ROOM (an existing room of conference.DOMAIN) and MUXROOM
      (a channel of the group rooms, `-` for none) joined and a message sent
      to each, `<room> message: echoed` when the room sends it back; then
      what the fence refuses (`fence <what>: <outcome>`: a message and a
      subscription to CONTACT, messages to victim@example.org and to the
      Matrix gateway, iqs to the gateways and the directory, a push
      enable); then what an account may do and a guest should not: an invitation that
      creates an account, a roster invitation, a password change, an upload
      slot, a node on pubsub.DOMAIN, a room on conference.DOMAIN (not with
      `plain`). Prints
      `ready JID` and keeps the session HOLD seconds before it closes.

  xmpp-client.py anon HOST PORT DOMAIN pow|nopow|wrong
      one anonymous login, the proof of work solved, left out or wrong.
      Prints `anonymous: accepted` (after `pow offered: yes|no`) or
      `anonymous: refused <condition> (<text>)`.

  xmpp-client.py anon2 HOST PORT DOMAIN pow|nopow|wrong
      the same over SASL2 with Bind 2 on a stream that names no user,
      asking inline for a FAST token and a SCRAM upgrade too. Prints
      `sasl2: MECHS`, `sasl1: MECHS`, `pow offered:`, `fast offered:`, `upgrades offered:`,
      `anonymous2: accepted`, `guest: JID`, `bind2: bound`, `token:
      given|none` and `roster: <outcome>`, or `anonymous2: refused
      <condition> (<text>)`.

  xmpp-client.py nouser2 HOST PORT JID PASSWORD
      JID's SCRAM-SHA-256 login over SASL2 with Bind 2 on a stream whose
      header names no user (as Gajim's). Prints `nouser2: accepted
      FULLJID`, `bind2: bound|not bound` and `roster: <outcome>`, or
      `nouser2: refused <condition>`.

  xmpp-client.py sasl2offer HOST PORT JID
      the SASL2 mechanisms a stream whose header names JID is offered
      (`sasl2: MECHS` or `sasl2: none`); JID's account need not exist.

  xmpp-client.py anonflood HOST PORT DOMAIN COUNT
      COUNT anonymous logins in a row, each solving the proof. Prints
      `accepted A refused R` and `first refusal: ...`.

  xmpp-client.py register HOST PORT DOMAIN USER PASSWORD
      in-band registration (XEP-0077) of USER, the form's XEP-0158 proof of
      work solved. Prints `register USER: <outcome>`.

  xmpp-client.py mucroom HOST PORT JID PASSWORD ROOM NICK
      log in, create ROOM as an open, persistent instant room (or join it)
      and close the stream. Prints `room ready`.

  xmpp-client.py muxroom HOST PORT JID PASSWORD SERVICE SLUG
      log in and create the group room SLUG at SERVICE (the MUX component,
      https://ns.another.im/mux/0's <create/>), public and open to anyone.
      Prints `created ROOMJID` or the error.

"""

import base64, hashlib, hmac, os, re, socket, ssl, sys, time, uuid
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape, quoteattr

NS_CLIENT = "jabber:client"
NS_SASL2 = "urn:xmpp:sasl:2"
NS_FAST = "urn:xmpp:fast:0"
NS_BIND2 = "urn:xmpp:bind:0"
NS_SM = "urn:xmpp:sm:3"
NS_PING = "urn:xmpp:ping"
NS_DISCO_INFO = "http://jabber.org/protocol/disco#info"


NS_PUSH_WEBPUSH = "https://ns.another.im/push/webpush/0"   # apushd's
NS_PUSH_FCM = "https://ns.another.im/push/fcm/0"


def q(ns, tag):
    return "{%s}%s" % (ns, tag)


class Stream:
    """One XML stream: write strings, read top-level elements one at a time."""

    def __init__(self, host, port, domain, from_=None):
        ctx = ssl.create_default_context()
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
        raw = socket.create_connection((host, port), timeout=30)
        self.sock = ctx.wrap_socket(raw, server_hostname=domain)
        self.domain = domain
        self.from_ = from_
        self.open()

    def open(self):
        self.parser = ET.XMLPullParser(events=("start", "end"))
        self.depth = 0
        self.pending = []
        self.write("<?xml version='1.0'?><stream:stream xmlns='jabber:client' "
                   "xmlns:stream='http://etherx.jabber.org/streams' version='1.0' "
                   "to=%s%s>" % (quoteattr(self.domain), " from=%s" % quoteattr(self.from_) if self.from_ else ""))

    def write(self, data):
        self.sock.sendall(data.encode())

    def read(self, timeout=30):
        """The next top-level element of the stream, or None on timeout."""
        deadline = time.time() + timeout
        while not self.pending:
            left = deadline - time.time()
            if left <= 0:
                return None
            self.sock.settimeout(left)
            try:
                data = self.sock.recv(65536)
            except (socket.timeout, TimeoutError):
                return None
            if not data:
                raise EOFError("stream closed by the server")
            self.parser.feed(data)
            for event, el in self.parser.read_events():
                if event == "start":
                    self.depth += 1
                else:
                    self.depth -= 1
                    if self.depth == 1:
                        self.pending.append(el)
        return self.pending.pop(0)

    def expect(self, tag):
        el = self.read()
        if el is None or el.tag != tag:
            raise RuntimeError("expected %s, got %s" % (tag, None if el is None else ET.tostring(el)))
        return el

    def close(self):
        try:
            self.write("</stream:stream>")
            self.sock.close()
        except OSError:
            pass


class Scram:
    """SCRAM-SHA-256 without channel binding, the client's side."""

    def __init__(self, user, password):
        self.password = password
        self.nonce = base64.b64encode(os.urandom(18)).decode()
        self.bare = "n=%s,r=%s" % (user.replace("=", "=3D").replace(",", "=2C"), self.nonce)
        self.first = "n,," + self.bare

    def final(self, server_first):
        attrs = dict(kv.split("=", 1) for kv in server_first.split(","))
        if not attrs["r"].startswith(self.nonce):
            raise RuntimeError("SCRAM: the server's nonce does not extend ours")
        salted = hashlib.pbkdf2_hmac("sha256", self.password.encode(), base64.b64decode(attrs["s"]), int(attrs["i"]))
        client_key = hmac.new(salted, b"Client Key", hashlib.sha256).digest()
        stored_key = hashlib.sha256(client_key).digest()
        without_proof = "c=%s,r=%s" % (base64.b64encode(b"n,,").decode(), attrs["r"])
        auth_message = ",".join([self.bare, server_first, without_proof]).encode()
        signature = hmac.new(stored_key, auth_message, hashlib.sha256).digest()
        proof = bytes(a ^ b for a, b in zip(client_key, signature))
        return without_proof + ",p=" + base64.b64encode(proof).decode()


def b64(s):
    return base64.b64encode(s if isinstance(s, bytes) else s.encode()).decode()


class Refused(Exception):
    pass


def sasl2(host, port, jid, mechanism, initial, respond, inline, user_agent, device=None, bind_extra="",
          name_user=True):
    """One SASL2 authentication with Bind 2 inline (BIND_EXTRA inside its
    <bind/>, e.g. an XEP-0198 <enable/>); DEVICE names the user agent's
    device; NAME_USER false leaves the stream header's 'from' out.
    Returns (stream, <success/>), or raises Refused with the <failure/>'s
    condition."""
    domain = jid.split("@", 1)[1]
    # the release offers SASL2 only to a stream that says whose it is;
    # with xmpp-sasl2-anonymous.patch to one that names nobody too
    s = Stream(host, port, domain, jid if name_user else None)
    s.expect("{http://etherx.jabber.org/streams}features")
    s.write("<authenticate xmlns='%s' mechanism='%s'><initial-response>%s</initial-response>"
            "<user-agent id='%s'><software>xmpp-client.py</software>%s</user-agent>%s"
            "<bind xmlns='%s'><tag>test</tag>%s</bind></authenticate>"
            % (NS_SASL2, mechanism, b64(initial), user_agent,
               "<device>%s</device>" % escape(device) if device else "", inline, NS_BIND2, bind_extra))
    while True:
        el = s.read()
        if el is None:
            raise RuntimeError("SASL2: no answer")
        if el.tag == q(NS_SASL2, "challenge"):
            s.write("<response xmlns='%s'>%s</response>"
                    % (NS_SASL2, b64(respond(base64.b64decode(el.text or "").decode()))))
        elif el.tag == q(NS_SASL2, "success"):
            s.bound = el.findtext(q(NS_SASL2, "authorization-identifier"))
            return s, el
        else:
            s.close()
            raise Refused(" ".join(c.tag.split("}")[1] for c in el if not c.tag.endswith("}text")) or ET.tostring(el).decode())


def sasl2_password(host, port, jid, password, user_agent, want_token=False, device=None, inline="", bind_extra="",
                   name_user=True):
    scram = Scram(jid.split("@", 1)[0], password)
    inline += "<request-token xmlns='%s' mechanism='HT-SHA-256-NONE'/>" % NS_FAST if want_token else ""
    return sasl2(host, port, jid, "SCRAM-SHA-256", scram.first, scram.final, inline, user_agent, device, bind_extra,
                 name_user)


def sasl2_token(host, port, jid, token, user_agent, device=None):
    """HT-SHA-256-NONE: the user, NUL, HMAC-SHA-256 of "Initiator" keyed with
    the token."""
    user = jid.split("@", 1)[0]
    initial = user.encode() + b"\0" + hmac.new(token.encode(), b"Initiator", hashlib.sha256).digest()
    return sasl2(host, port, jid, "HT-SHA-256-NONE", initial, None, "<fast xmlns='%s'/>" % NS_FAST, user_agent, device)


def ask(s, payload, id_, type_="get", to=""):
    """Sends an IQ and returns its answer."""
    s.write("<iq type='%s' id='%s'%s>%s</iq>" % (type_, id_, " to=%s" % quoteattr(to) if to else "", payload))
    while True:
        el = s.read()
        if el is None:
            raise RuntimeError("no answer to %s" % id_)
        if el.tag == q(NS_CLIENT, "iq") and el.get("id") == id_:
            return el


def outcome(iq):
    """`result`, or `error <condition>`."""
    if iq.get("type") == "result":
        return "result"
    stanzas = "{urn:ietf:params:xml:ns:xmpp-stanzas}"
    err = next(c for c in iq if c.tag.endswith("}error"))
    return "error " + " ".join(c.tag[len(stanzas):] for c in err
                               if c.tag.startswith(stanzas) and c.tag != stanzas + "text")


def login_steps(host, port, jid, password, new_password):
    user, domain = jid.split("@", 1)
    agent = str(uuid.uuid4())
    change = lambda s, pw, id_: outcome(ask(s, "<query xmlns='jabber:iq:register'><username>%s</username>"
                                           "<password>%s</password></query>" % (escape(user), escape(pw)),
                                           id_, "set", domain))

    def attempt(what, f):
        try:
            s, _ = f()
            s.close()
            print("%s: accepted" % what, flush=True)
        except Refused as e:
            print("%s: refused %s" % (what, e), flush=True)

    s, ok = sasl2_password(host, port, jid, password, agent, want_token=True)
    token = ok.find(q(NS_FAST, "token"))
    print("token: %s" % ("given" if token is not None and token.get("token") else "none"), flush=True)
    s.close()
    token = token.get("token")
    s, ok = sasl2_token(host, port, jid, token, agent)
    print("token login: %s" % ("bound" if ok.find(q(NS_BIND2, "bound")) is not None else "not bound"), flush=True)
    print("password change from the token's session: %s" % change(s, new_password, "pw1"), flush=True)
    s.close()
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    print("password change from a password session: %s" % change(s, new_password, "pw2"), flush=True)
    s.close()
    attempt("the old password", lambda: sasl2_password(host, port, jid, password, str(uuid.uuid4())))
    attempt("the new password", lambda: sasl2_password(host, port, jid, new_password, str(uuid.uuid4())))
    attempt("the token after the change", lambda: sasl2_token(host, port, jid, token, agent))


def services(host, port, jid, password):
    domain = jid.split("@", 1)[1]
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    items = ask(s, "<query xmlns='http://jabber.org/protocol/disco#items'/>", "d1", to=domain)
    print("items: %s" % " ".join(sorted(i.get("jid") for i in items.iter("{http://jabber.org/protocol/disco#items}item"))))
    ext = ask(s, "<services xmlns='urn:xmpp:extdisco:2'/>", "d2", to=domain)
    hosts = [x.get("host") for x in ext.iter("{urn:xmpp:extdisco:2}service")]
    print("stun/turn hosts: %s" % " ".join(sorted(set(hosts)) if len(hosts) == 4 else hosts))
    cmds = ask(s, "<query xmlns='http://jabber.org/protocol/disco#items' node='http://jabber.org/protocol/commands'/>",
               "d3", to=domain)
    print("commands: %d" % len(list(cmds.iter("{http://jabber.org/protocol/disco#items}item"))), flush=True)
    t = ask(s, "<time xmlns='urn:xmpp:time'/>", "d4", to=domain)
    utc = t.find("{urn:xmpp:time}time/{urn:xmpp:time}utc")
    print("time: %s" % ("utc " + utc.text if utc is not None and utc.text else outcome(t)), flush=True)
    s.close()


def send(host, port, jid, password, to, *bodies, extra=""):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    s.write("<presence/>")
    for body in bodies:
        s.write("<message to=%s type='chat' id=%s><body>%s</body>%s</message>"
                % (quoteattr(to), quoteattr("t%d" % time.time_ns()), escape(body), extra))
    time.sleep(1)
    s.close()
    print("sent", flush=True)


def raw(host, port, jid, password, *stanzas):
    """Sends each stanza as written (a test's forgery), after presence."""
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    s.write("<presence/>")
    for stanza in stanzas:
        s.write(stanza)
    time.sleep(1)
    s.close()
    print("sent", flush=True)


def kinds(host, port, jid, password, to):
    """An album in the desktop's XEP-0447 form (the body-less announcement,
    two source attachments, a caption), a poll's vote and results
    correction, a live location's move, an OMEMO vote with the no-push
    hint beside its envelope, and a correction, a retraction and a reaction
    with bodies: what mod_apush pushes once, as the announcement. Prints
    `sent`."""
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    s.write("<presence/>")
    url = "https://upload.example/%s.jpg"
    share = ("<file-sharing xmlns='urn:xmpp:sfs:0' id='%s'><file xmlns='urn:xmpp:file:metadata:0'>"
             "<media-type>image/jpeg</media-type><name>%s.jpg</name><size>1</size>"
             "<hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=</hash>"
             "</file></file-sharing>")
    stanzas = [
        "<store xmlns='urn:xmpp:hints'/>" + share % ("f1", "a") + share % ("f2", "b"),
    ] + [
        "<body>%s</body><x xmlns='jabber:x:oob'><url>%s</url></x>"
        "<attach-to xmlns='urn:xmpp:message-attaching:1' id='album-1'/>"
        "<sources xmlns='urn:xmpp:sfs:0' id='%s'><url-data xmlns='http://jabber.org/protocol/url-data' target='%s'/></sources>"
        "<store xmlns='urn:xmpp:hints'/>" % (url % f, url % f, f, url % f) for f in ("f1", "f2")
    ] + [
        "<body>holidays</body><attach-to xmlns='urn:xmpp:message-attaching:1' id='album-1'/>"
        "<fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:sfs:0'><body/></fallback>",
        "<vote xmlns='https://ns.another.im/poll/0' poll='poll-1'><choice>1</choice></vote><store xmlns='urn:xmpp:hints'/>",
        "<body>Lunch?\n1. Pizza: 0\n2. Ramen: 1</body><replace xmlns='urn:xmpp:message-correct:0' id='poll-1'/>"
        "<poll xmlns='https://ns.another.im/poll/0'><question>Lunch?</question><option id='0'>Pizza</option>"
        "<option id='1'>Ramen</option><results total='1'><option id='0' voters='0'/><option id='1' voters='1'/>"
        "</results></poll><fallback xmlns='urn:xmpp:fallback:0' for='https://ns.another.im/poll/0'/>",
        "<body>geo:52.5164,13.3777</body><replace xmlns='urn:xmpp:message-correct:0' id='geo-1'/>"
        "<geoloc xmlns='http://jabber.org/protocol/geoloc'><lat>52.5164</lat><lon>13.3777</lon></geoloc>"
        "<live xmlns='https://ns.another.im/live-location/0' until='2030-01-01T00:00:00Z'/>",
        # a vote under OMEMO: its elements are in the payload, the sender's
        # https://ns.another.im/push-hint/0 <no-push/> beside the envelope
        "<encrypted xmlns='eu.siacs.conversations.axolotl'><header sid='1'><key rid='2'>a2V5</key>"
        "<iv>aXZpdml2aXZpdml2</iv></header><payload>cGF5bG9hZA==</payload></encrypted>"
        "<no-push xmlns='https://ns.another.im/push-hint/0' kind='vote'/><store xmlns='urn:xmpp:hints'/>",
        # what changes a message already there: a correction, a retraction
        # with its fallback body, a reaction
        "<body>holidays!</body><replace xmlns='urn:xmpp:message-correct:0' id='album-1'/>",
        "<retract xmlns='urn:xmpp:message-retract:1' id='album-1'/><body>This message was retracted.</body>"
        "<fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:message-retract:1'/><store xmlns='urn:xmpp:hints'/>",
        "<reactions xmlns='urn:xmpp:reactions:0' id='album-1'><reaction>\U0001F44D</reaction></reactions>"
        "<body>\U0001F44D</body><store xmlns='urn:xmpp:hints'/>",
    ]
    for i, extra in enumerate(stanzas):
        s.write("<message to=%s type='chat' id=%s>%s</message>"
                % (quoteattr(to), quoteattr("album-1" if i == 0 else "k%d" % time.time_ns()), extra))
        time.sleep(0.3)
    time.sleep(1)
    s.close()
    print("sent", flush=True)


def quiet(host, port, jid, password, to, body):
    """A message sent quietly (https://ns.another.im/silent/0, libtacky's docs/protocol/silent-0.md)."""
    send(host, port, jid, password, to, body, extra="<silent xmlns='https://ns.another.im/silent/0'/>")


NS_MUC = "http://jabber.org/protocol/muc"


def join(s, room, nick):
    """Joins ROOM as NICK; returns the self-presence."""
    s.write("<presence to=%s><x xmlns='%s'/></presence>" % (quoteattr(room + "/" + nick), NS_MUC))
    while True:
        el = s.read()
        if el is None:
            raise RuntimeError("no self-presence from %s" % room)
        if el.tag == q(NS_CLIENT, "presence") and el.get("from") == room + "/" + nick:
            if el.get("type") == "error":
                raise RuntimeError("join: %s" % ET.tostring(el).decode())
            if any(st.get("code") == "110" for st in el.iter("{%s#user}status" % NS_MUC)):
                return el


def room(host, port, jid, password, room_jid, nick):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    self_presence = join(s, room_jid, nick)
    if any(st.get("code") == "201" for st in self_presence.iter("{%s#user}status" % NS_MUC)):
        made = ask(s, "<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'/></query>" % NS_MUC,
                   "instant", "set", room_jid)
        if outcome(made) != "result":
            raise RuntimeError("instant room: %s" % outcome(made))
    ids = [o.get("id") for o in self_presence.iter("{urn:xmpp:occupant-id:0}occupant-id")]
    print("occupant id: %s" % (ids[0] if ids else "none"), flush=True)
    sub = ask(s, "<subscribe xmlns='urn:xmpp:mucsub:0' nick=%s><event node='urn:xmpp:mucsub:nodes:messages'/>"
              "</subscribe>" % quoteattr(nick), "sub", "set", room_jid)
    if outcome(sub) != "result":
        raise RuntimeError("subscribe: %s" % outcome(sub))
    print("subscribed", flush=True)
    s.close()


def pow_answer(s, form, room_jid, prefix_line):
    """Solves the XEP-0158 proof of work in the challenge FORM and answers it to the room."""
    xd = "{jabber:x:data}"
    fields = {f.get("var"): f for f in form.iter(xd + "field")}
    print("%schallenge: %s" % (prefix_line, ",".join(v for v in fields if v)), flush=True)
    value = lambda v: fields[v].findtext(xd + "value") or ""
    label = fields["SHA-256"].get("label")
    prefix = value("from")
    n = 0
    while not hashlib.sha256(("%s%d" % (prefix, n)).encode()).hexdigest().endswith(label):
        n += 1
    answer = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(v), escape(x)) for v, x in
                     [("FORM_TYPE", "urn:xmpp:captcha"), ("from", prefix), ("challenge", value("challenge")),
                      ("sid", value("sid")), ("SHA-256", "%s%d" % (prefix, n))])
    r = ask(s, "<captcha xmlns='urn:xmpp:captcha'><x xmlns='jabber:x:data' type='submit'>%s</x></captcha>" % answer,
            "pow", "set", room_jid)
    print("%sanswer: %s" % (prefix_line, outcome(r)), flush=True)


URL_RE = re.compile(r"https?://\S+")


def web_challenge(el, prefix=""):
    """Prints what a challenge message carries for a client without the proof
    of work: the URL its body names, its OOB URL, its form's fields."""
    xd = "{jabber:x:data}"
    body = el.findtext(q(NS_CLIENT, "body")) or ""
    m = URL_RE.search(body)
    oob = el.findtext("{jabber:x:oob}x/{jabber:x:oob}url")
    form = next(el.iter(xd + "x"), None)
    fields = [f.get("var") for f in form.iter(xd + "field")] if form is not None else []
    print("%sbody url: %s" % (prefix, m.group(0) if m else "none"), flush=True)
    print("%soob: %s" % (prefix, oob or "none"), flush=True)
    print("%sfields: %s" % (prefix, ",".join(v for v in fields if v)), flush=True)
    for i in (form.findall(xd + "instructions") if form is not None else []):
        print("%sinstructions: %s" % (prefix, i.text or ""), flush=True)
    return form


def webroom(host, port, owner, owner_password, joiner, joiner_password, room_jid, mode=""):
    o, _ = sasl2_password(host, port, owner, owner_password, str(uuid.uuid4()))
    join(o, room_jid, "owner")
    ask(o, "<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'/></query>" % NS_MUC,
        "instant", "set", room_jid)
    got = ask(o, "<query xmlns='%s#owner'/>" % NS_MUC, "cfg", "get", room_jid)
    names = [f.get("var") for f in got.iter("{jabber:x:data}field")]
    var = next((v for v in names if v and v.endswith("captcha_protected")), None)
    if not var:
        raise RuntimeError("no captcha_protected option")
    fs = "<field var='FORM_TYPE'><value>%s#roomconfig</value></field>" % NS_MUC
    fs += "<field var=%s><value>1</value></field>" % quoteattr(var)
    ask(o, "<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'>%s</x></query>" % (NS_MUC, fs),
        "set", "set", room_jid)
    s, _ = sasl2_password(host, port, joiner, joiner_password, str(uuid.uuid4()))
    s.write("<presence to=%s><x xmlns='%s'/></presence>" % (quoteattr(room_jid + "/joiner"), NS_MUC))
    deadline = time.time() + 100
    result = "join error: none within 100 s"
    while time.time() < deadline:
        el = s.read(max(1, deadline - time.time()))
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "message") and next(el.iter("{jabber:x:data}x"), None) is not None:
            form = web_challenge(el)
            if mode == "paste":
                xd = "{jabber:x:data}"
                fields = {f.get("var"): f for f in form.iter(xd + "field")}
                value = lambda v: fields[v].findtext(xd + "value") or ""
                pasted = sys.stdin.readline().strip()
                answer = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(v), escape(x))
                                 for v, x in [("FORM_TYPE", "urn:xmpp:captcha"), ("from", value("from")),
                                              ("challenge", value("challenge")), ("sid", value("sid")),
                                              ("SHA-256", pasted)])
                r = ask(s, "<captcha xmlns='urn:xmpp:captcha'><x xmlns='jabber:x:data' type='submit'>%s</x>"
                        "</captcha>" % answer, "pow", "set", room_jid)
                print("answer: %s" % outcome(r), flush=True)
        elif el.tag == q(NS_CLIENT, "presence") and el.get("from") == room_jid + "/joiner":
            if el.get("type") == "error":
                err = el.find(q(NS_CLIENT, "error"))
                cond = next((c.tag.split("}")[1] for c in err if c.tag.startswith("{urn:ietf:params:xml:ns:xmpp-stanzas}") and not c.tag.endswith("}text")), "?") \
                    if err is not None else "?"
                result = "join error: %s" % cond
                break
            if any(st.get("code") == "110" for st in el.iter("{%s#user}status" % NS_MUC)):
                result = "joined: yes"
                break
    print(result, flush=True)
    s.close()
    o.close()


def webregister(host, port, domain, user, password):
    s = Stream(host, port, domain)
    s.expect("{http://etherx.jabber.org/streams}features")
    form = ask(s, "<query xmlns='jabber:iq:register'/>", "g1")
    xd = "{jabber:x:data}"
    x = form.find("{jabber:iq:register}query/" + xd + "x")
    if form.get("type") != "result" or x is None:
        print("register %s: no form (%s)" % (user, outcome(form)), flush=True)
        return
    fields = {f.get("var"): f for f in x.iter(xd + "field") if f.get("var")}
    print("fields: %s" % ",".join(fields), flush=True)
    for i in x.findall(xd + "instructions"):
        print("form instructions: %s" % (i.text or ""), flush=True)
    answer = {v: fields[v].findtext(xd + "value") or "" for v in fields}
    answer.update(username=user, password=password)
    answer["SHA-256"] = sys.stdin.readline().strip()
    sub = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(k), escape(v)) for k, v in answer.items())
    r = ask(s, "<query xmlns='jabber:iq:register'><x xmlns='jabber:x:data' type='submit'>%s</x></query>" % sub,
            "r1", "set")
    print("register %s: %s" % (user, outcome(r)), flush=True)
    s.close()


def websub(host, port, user, user_password, stranger, stranger_password):
    u, _ = sasl2_password(host, port, user, user_password, str(uuid.uuid4()))
    u.write("<presence/>")
    st, _ = sasl2_password(host, port, stranger, stranger_password, str(uuid.uuid4()))
    # available: the challenge goes to the stranger's bare JID (a
    # subscription request carries it), offline storage otherwise
    st.write("<presence/>")
    st.write("<presence to=%s type='subscribe'/>" % quoteattr(user))
    while True:
        el = st.read(20)
        if el is None:
            raise RuntimeError("no challenge")
        if el.tag == q(NS_CLIENT, "message") and next(el.iter("{jabber:x:data}x"), None) is not None:
            print("from: %s" % el.get("from"), flush=True)
            web_challenge(el)
            break
    deadline = time.time() + 100
    delivered = "no"
    while time.time() < deadline:
        el = u.read(max(1, deadline - time.time()))
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "presence") and el.get("type") == "subscribe" \
                and el.get("from", "").split("/")[0] == stranger:
            delivered = "yes"
            break
    print("subscribe delivered: %s" % delivered, flush=True)
    st.close()
    u.close()


def powroom(host, port, owner, owner_password, joiner, joiner_password, room_jid,
            subscriber=None, subscriber_password=None):
    o, _ = sasl2_password(host, port, owner, owner_password, str(uuid.uuid4()))
    join(o, room_jid, "owner")
    ask(o, "<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'/></query>" % NS_MUC,
        "instant", "set", room_jid)
    got = ask(o, "<query xmlns='%s#owner'/>" % NS_MUC, "cfg", "get", room_jid)
    xd = "{jabber:x:data}"
    names = [f.get("var") for f in got.iter(xd + "field")]
    var = next((v for v in names if v and v.endswith("captcha_protected")), None)
    print("option: %s" % ("yes" if var else "no"), flush=True)
    if not var:
        return
    fs = "<field var='FORM_TYPE'><value>%s#roomconfig</value></field>" % NS_MUC
    fs += "<field var=%s><value>1</value></field>" % quoteattr(var)
    if subscriber:
        fs += "<field var='muc#roomconfig_allow_subscription'><value>1</value></field>"
    ask(o, "<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'>%s</x></query>" % (NS_MUC, fs),
        "set", "set", room_jid)
    s, _ = sasl2_password(host, port, joiner, joiner_password, str(uuid.uuid4()))
    s.write("<presence to=%s><x xmlns='%s'/></presence>" % (quoteattr(room_jid + "/joiner"), NS_MUC))
    form = None
    while form is None:
        el = s.read()
        if el is None:
            raise RuntimeError("no challenge")
        if el.tag == q(NS_CLIENT, "presence") and el.get("from") == room_jid + "/joiner":
            print("challenge: none (%s)" % (el.get("type") or "joined"), flush=True)
            return
        if el.tag == q(NS_CLIENT, "message"):
            form = next(el.iter(xd + "x"), None)
    pow_answer(s, form, room_jid, "")
    joined = "no"
    while True:
        el = s.read(10)
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "presence") and el.get("from") == room_jid + "/joiner":
            if any(st.get("code") == "110" for st in el.iter("{%s#user}status" % NS_MUC)):
                joined = "yes"
            break
    print("joined: %s" % joined, flush=True)
    if not subscriber:
        return
    # A MUC/Sub subscribe is held for the CAPTCHA as a join is; ejabberd
    # 26.09's mod_muc_room took its answer for the room's state and died.
    c, _ = sasl2_password(host, port, subscriber, subscriber_password, str(uuid.uuid4()))
    c.write("<iq type='set' id='sub' to=%s><subscribe xmlns='urn:xmpp:mucsub:0' nick='subscriber'>"
            "<event node='urn:xmpp:mucsub:nodes:messages'/></subscribe></iq>" % quoteattr(room_jid))
    form = None
    subscribed = None
    while form is None and subscribed is None:
        el = c.read(10)
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "iq") and el.get("id") == "sub":
            subscribed = outcome(el)
        elif el.tag == q(NS_CLIENT, "message"):
            form = next(el.iter(xd + "x"), None)
    if form is None:
        print("subscribe challenge: none (%s)" % (subscribed or "no answer"), flush=True)
    else:
        pow_answer(c, form, room_jid, "subscribe ")
    while subscribed is None:
        el = c.read(10)
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "iq") and el.get("id") == "sub":
            subscribed = outcome(el)
    print("subscribed: %s" % (subscribed or "none"), flush=True)
    body = "after the subscribe"
    o.write("<message to=%s type='groupchat' id='alive'><body>%s</body></message>" % (quoteattr(room_jid), body))
    alive = "no"
    while True:
        el = o.read(10)
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "message") and el.findtext(q(NS_CLIENT, "body")) == body:
            alive = "yes" if el.get("type") == "groupchat" else "no (%s)" % el.get("type")
            break
    print("room alive: %s" % alive, flush=True)
    # The grace period (processone/ejabberd#4659): JOINER, who solved the
    # join's CAPTCHA, leaves (its stream ends), comes back on a new resource
    # and joins again without a new challenge; that occupant subscribes,
    # unchallenged, and the room lives on; SUBSCRIBER, who solved it to
    # subscribe, joins from a new resource unchallenged too.
    first = jid_of(s)
    s.close()
    time.sleep(1)
    s2, _ = sasl2_password(host, port, joiner, joiner_password, str(uuid.uuid4()))
    print("rejoin resource: %s" % ("new" if jid_of(s2) != first else "same"), flush=True)
    print("rejoin challenge: %s" % join_unchallenged(s2, room_jid, "joiner"), flush=True)
    s2.write("<iq type='set' id='sub2' to=%s><subscribe xmlns='urn:xmpp:mucsub:0' nick='joiner'>"
             "<event node='urn:xmpp:mucsub:nodes:messages'/></subscribe></iq>" % quoteattr(room_jid))
    occupant_sub = None
    challenged = "none"
    while occupant_sub is None:
        el = s2.read(10)
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "iq") and el.get("id") == "sub2":
            occupant_sub = outcome(el)
        elif el.tag == q(NS_CLIENT, "message") and next(el.iter(xd + "x"), None) is not None:
            challenged = "yes"
    print("occupant subscribe challenge: %s" % challenged, flush=True)
    print("occupant subscribed: %s" % (occupant_sub or "none"), flush=True)
    c.close()
    c2, _ = sasl2_password(host, port, subscriber, subscriber_password, str(uuid.uuid4()))
    print("subscriber join challenge: %s" % join_unchallenged(c2, room_jid, "subscriber"), flush=True)
    body = "after the rejoins"
    o.write("<message to=%s type='groupchat' id='alive2'><body>%s</body></message>" % (quoteattr(room_jid), body))
    alive = "no"
    while True:
        el = o.read(10)
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "message") and el.findtext(q(NS_CLIENT, "body")) == body:
            alive = "yes" if el.get("type") == "groupchat" else "no (%s)" % el.get("type")
            break
    print("room alive after: %s" % alive, flush=True)


NS_SASL1 = "urn:ietf:params:xml:ns:xmpp-sasl"
NS_COMMANDS = "http://jabber.org/protocol/commands"


NS_POW = "https://ns.another.im/pow/0"


def pow_solve(prefix, label):
    """The registration's hashcash (mod_register_pow, captcha_pow): the
    first counter whose SHA-256(prefix counter), in lowercase hex, ends
    with label."""
    n = 0
    while not hashlib.sha256(("%s%d" % (prefix, n)).encode()).hexdigest().endswith(label):
        n += 1
    return str(n)


def pow_wrong(prefix, label):
    """A counter that does not solve it ("x" alone does once in 16 at a
    one-digit label)."""
    n = 0
    while hashlib.sha256(("%sx%d" % (prefix, n)).encode()).hexdigest().endswith(label):
        n += 1
    return "x%d" % n


def anonymous_login(host, port, domain, mode="pow"):
    """SASL ANONYMOUS the RFC 6120 way and a resource bind (a stock ejabberd
    26.09 offers SASL2 only to a stream whose `from` names a user and then
    refuses any identity but that user's; anonymous_login2 is the SASL2
    way, with xmpp-sasl2-anonymous.patch). When the features
    carry the proof of work (https://ns.another.im/pow/0: the stream's
    prefix, the suffix), the trace is pow:PREFIX:SUFFIX:COUNTER (MODE pow), or no
    trace (nopow), or a wrong counter (wrong). Returns (stream, the SASL1
    mechanisms, the pow element or None); raises Refused with the failure's
    condition and text."""
    s = Stream(host, port, domain)
    feats = s.expect("{http://etherx.jabber.org/streams}features")
    m1 = sorted(m.text for m in feats.iter(q(NS_SASL1, "mechanism")))
    pw = feats.find(q(NS_POW, "pow"))
    if "ANONYMOUS" not in m1:
        s.close()
        raise Refused("no ANONYMOUS (SASL1 %s)" % " ".join(m1))
    trace = "guest"
    if pw is not None and mode != "nopow":
        label = pw.text or ""
        counter = pow_solve(pw.get("prefix"), label) if mode == "pow" else pow_wrong(pw.get("prefix"), label)
        trace = "pow:%s:%s:%s" % (pw.get("prefix"), label, counter)
    s.write("<auth xmlns='%s' mechanism='ANONYMOUS'>%s</auth>" % (NS_SASL1, b64(trace)))
    el = s.read()
    if el is None or el.tag != q(NS_SASL1, "success"):
        s.close()
        if el is not None and el.tag == q(NS_SASL1, "failure"):
            cond = " ".join(c.tag.split("}")[1] for c in el if not c.tag.endswith("}text"))
            raise Refused("%s (%s)" % (cond, el.findtext(q(NS_SASL1, "text")) or ""))
        raise Refused("ANONYMOUS: %s" % (None if el is None else ET.tostring(el).decode()))
    s.open()
    s.expect("{http://etherx.jabber.org/streams}features")
    r = ask(s, "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><resource>guest</resource></bind>", "b1", "set")
    s.bound = r.findtext("{urn:ietf:params:xml:ns:xmpp-bind}bind/{urn:ietf:params:xml:ns:xmpp-bind}jid")
    return s, m1, pw


def anon(host, port, domain, mode):
    """One anonymous login: `pow offered: yes|no`, then `anonymous:
    accepted` or `anonymous: refused <condition> (<text>)`."""
    try:
        s, m1, pw = anonymous_login(host, port, domain, mode)
    except Refused as e:
        print("anonymous: refused %s" % e, flush=True)
        return
    print("pow offered: %s" % ("yes" if pw is not None else "no"), flush=True)
    print("anonymous: accepted", flush=True)
    s.close()


NS_UPGRADE = "urn:xmpp:sasl:upgrade:0"


def anonymous_login2(host, port, domain, mode="pow"):
    """SASL ANONYMOUS over SASL2 (XEP-0388) with Bind 2 inline, on a stream
    whose header names no user, which ejabberd offers SASL2 with the
    mechanisms of SASL (xmpp-sasl2-anonymous.patch). The proof of work as in
    anonymous_login, the trace the <initial-response/>. The <authenticate/>
    also asks, inline, for a FAST token and a SCRAM upgrade, which an
    anonymous session must not get (ejabberd-sasl2-anonymous.patch).
    Returns (stream, what the features and the <success/> held); raises
    Refused with the failure's condition and text."""
    s = Stream(host, port, domain)
    feats = s.expect("{http://etherx.jabber.org/streams}features")
    pw = feats.find(q(NS_POW, "pow"))
    auth = feats.find(q(NS_SASL2, "authentication"))
    if auth is None:
        m1 = sorted(m.text for m in feats.iter(q(NS_SASL1, "mechanism")))
        s.close()
        raise Refused("no SASL2 (SASL1 %s)" % " ".join(m1))
    info = {"mechs": sorted(m.text for m in auth.findall(q(NS_SASL2, "mechanism"))),
            "sasl1": sorted(m.text for m in feats.iter(q(NS_SASL1, "mechanism"))),
            "pow": pw,
            "fast": any(True for _ in auth.iter(q(NS_FAST, "fast"))),
            "bind2": any(True for _ in auth.iter(q(NS_BIND2, "bind"))),
            "upgrades": sorted(u.text for u in auth.iter(q(NS_UPGRADE, "upgrade")))}
    if "ANONYMOUS" not in info["mechs"]:
        s.close()
        raise Refused("no ANONYMOUS (SASL2 %s)" % " ".join(info["mechs"]))
    trace = "guest"
    if pw is not None and mode != "nopow":
        label = pw.text or ""
        counter = pow_solve(pw.get("prefix"), label) if mode == "pow" else pow_wrong(pw.get("prefix"), label)
        trace = "pow:%s:%s:%s" % (pw.get("prefix"), label, counter)
    s.write("<authenticate xmlns='%s' mechanism='ANONYMOUS'><initial-response>%s</initial-response>"
            "<user-agent id='%s'><software>xmpp-client.py</software></user-agent>"
            "<request-token xmlns='%s' mechanism='HT-SHA-256-NONE'/>"
            "<upgrade xmlns='%s'>UPGR-SCRAM-SHA-256</upgrade>"
            "<bind xmlns='%s'><tag>guest</tag></bind></authenticate>"
            % (NS_SASL2, b64(trace), uuid.uuid4(), NS_FAST, NS_UPGRADE, NS_BIND2))
    el = s.read()
    if el is None or el.tag != q(NS_SASL2, "success"):
        s.close()
        if el is not None and el.tag == q(NS_SASL2, "failure"):
            cond = " ".join(c.tag.split("}")[1] for c in el if not c.tag.endswith("}text"))
            raise Refused("%s (%s)" % (cond, el.findtext(q(NS_SASL2, "text")) or ""))
        raise Refused("SASL2 ANONYMOUS: %s" % (None if el is None else ET.tostring(el).decode()))
    s.bound = el.findtext(q(NS_SASL2, "authorization-identifier"))
    info["token"] = el.find(q(NS_FAST, "token")) is not None
    info["bound"] = el.find(q(NS_BIND2, "bound")) is not None
    return s, info


def anon2(host, port, domain, mode):
    """One anonymous login over SASL2 with Bind 2: `sasl2: MECHS`, `sasl1:
    MECHS` (the same stream's SASL mechanisms), `pow
    offered:`, `fast offered:`, `upgrades offered:`, then `anonymous2:
    accepted` with `guest: FULLJID`, `bind2: bound|not bound`, `token:
    given|none`, `roster: <outcome>` (the session works), or `anonymous2:
    refused <condition> (<text>)`."""
    try:
        s, info = anonymous_login2(host, port, domain, mode)
    except Refused as e:
        print("anonymous2: refused %s" % e, flush=True)
        return
    print("sasl2: %s" % " ".join(info["mechs"]), flush=True)
    print("sasl1: %s" % " ".join(info["sasl1"]), flush=True)
    print("pow offered: %s" % ("yes" if info["pow"] is not None else "no"), flush=True)
    print("fast offered: %s" % ("yes" if info["fast"] else "no"), flush=True)
    print("upgrades offered: %s" % (" ".join(info["upgrades"]) or "none"), flush=True)
    print("anonymous2: accepted", flush=True)
    print("guest: %s" % s.bound, flush=True)
    print("bind2: %s" % ("bound" if info["bound"] and "/" in (s.bound or "") else "not bound"), flush=True)
    print("token: %s" % ("given" if info["token"] else "none"), flush=True)
    print("roster: %s" % outcome(ask(s, "<query xmlns='jabber:iq:roster'/>", "r0")), flush=True)
    s.close()


def sasl2offer(host, port, jid):
    """The features of a stream whose header names JID (whose account need
    not exist): `sasl2: MECHS` or `sasl2: none`."""
    s = Stream(host, port, jid.split("@", 1)[1], jid)
    feats = s.expect("{http://etherx.jabber.org/streams}features")
    auth = feats.find(q(NS_SASL2, "authentication"))
    print("sasl2: %s" % (" ".join(sorted(m.text for m in auth.findall(q(NS_SASL2, "mechanism"))))
                         if auth is not None else "none"), flush=True)
    s.close()


def nouser2(host, port, jid, password):
    """An account's SCRAM-SHA-256 login over SASL2 with Bind 2 on a stream
    whose header names no user, as Gajim's: `nouser2: accepted FULLJID`,
    `bind2: bound|not bound`, `roster: <outcome>`, or `nouser2: refused
    <condition>`."""
    try:
        s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()), name_user=False)
    except Refused as e:
        print("nouser2: refused %s" % e, flush=True)
        return
    print("nouser2: accepted %s" % s.bound, flush=True)
    print("bind2: %s" % ("bound" if (s.bound or "").startswith(jid + "/") else "not bound"), flush=True)
    print("roster: %s" % outcome(ask(s, "<query xmlns='jabber:iq:roster'/>", "r0")), flush=True)
    s.close()


def anonflood(host, port, domain, count):
    """COUNT anonymous logins one after another, each solving the proof:
    `accepted A refused R`, then the first refusal."""
    acc, refused, first = 0, 0, ""
    for _ in range(int(count)):
        try:
            s, _, _ = anonymous_login(host, port, domain)
            s.close()
            acc += 1
        except Refused as e:
            refused += 1
            first = first or str(e)
    print("accepted %d refused %d" % (acc, refused), flush=True)
    print("first refusal: %s" % (first or "none"), flush=True)


def muc_echo(s, room_jid, nick, body):
    """Joins ROOM_JID as NICK, says BODY, and waits for the room to send it
    back: `echoed`, or what came instead."""
    try:
        join(s, room_jid, nick)
    except RuntimeError as e:
        return "join refused (%s)" % e
    s.write("<message to=%s type='groupchat' id='echo'><body>%s</body></message>"
            % (quoteattr(room_jid), escape(body)))
    deadline = time.time() + 15
    while time.time() < deadline:
        el = s.read(deadline - time.time())
        if el is None:
            break
        if el.tag == q(NS_CLIENT, "message") and el.get("from", "").startswith(room_jid + "/"):
            if el.get("type") == "error":
                return "error " + outcome(el)
            if el.findtext(q(NS_CLIENT, "body")) == body:
                return "echoed"
    return "no echo"


def adhoc(s, to, node, fields, id_):
    """Executes the ad-hoc command NODE at TO and, when it answers with a
    form, submits FIELDS: `completed`, or the error."""
    r = ask(s, "<command xmlns='%s' node=%s action='execute'/>" % (NS_COMMANDS, quoteattr(node)), id_ + "a", "set", to)
    if r.get("type") != "result":
        return outcome(r)
    cmd = r.find(q(NS_COMMANDS, "command"))
    if cmd.get("status") == "completed":
        return "completed"
    x = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(k), escape(v)) for k, v in fields)
    r = ask(s, "<command xmlns='%s' node=%s sessionid=%s action='complete'><x xmlns='jabber:x:data' type='submit'>%s</x></command>"
            % (NS_COMMANDS, quoteattr(node), quoteattr(cmd.get("sessionid") or ""), x), id_ + "b", "set", to)
    if r.get("type") != "result":
        return outcome(r)
    return r.find(q(NS_COMMANDS, "command")).get("status")


def guest(host, port, domain, contact, room_jid, mux_room, hold, probe="probe"):
    if probe == "sasl2":
        s, info = anonymous_login2(host, port, domain)
        pw = info["pow"]
        print("sasl2: %s" % " ".join(info["mechs"]), flush=True)
        print("token: %s" % ("given" if info["token"] else "none"), flush=True)
        probe = "probe"
    else:
        s, m1, pw = anonymous_login(host, port, domain)
        print("sasl1: %s" % " ".join(m1), flush=True)
    print("pow: %s" % ("%s digits" % len(pw.text or "") if pw is not None else "none"), flush=True)
    full = s.bound
    bare = full.split("/", 1)[0]
    user = bare.split("@", 1)[0]
    print("guest: %s" % bare, flush=True)
    s.write("<presence/>")
    say = lambda what, r: print("%s: %s" % (what, outcome(r)), flush=True)
    say("roster item", ask(s, "<query xmlns='jabber:iq:roster'><item jid=%s name='Ann'/></query>" % quoteattr(contact),
                           "r1", "set"))
    say("pep node", ask(s, "<pubsub xmlns='http://jabber.org/protocol/pubsub'><publish node='http://jabber.org/protocol/nick'>"
                           "<item><nick xmlns='http://jabber.org/protocol/nick'>guest-%s</nick></item></publish></pubsub>" % user,
                        "p1", "set"))
    say("private storage", ask(s, "<query xmlns='jabber:iq:private'><note xmlns='guest:note'>guest-%s</note></query>" % user,
                               "x1", "set"))
    say("vcard", ask(s, "<vCard xmlns='vcard-temp'><FN>guest-%s</FN></vCard>" % user, "v1", "set"))
    s.write("<message to=%s type='chat' id='c1'><body>a note to itself, guest-%s</body></message>" % (quoteattr(bare), user))
    print("chat message: sent", flush=True)
    nick = "guest-" + user[-6:]
    print("%s message: %s" % (room_jid, muc_echo(s, room_jid, nick, "guest in the room")), flush=True)
    if mux_room != "-":
        print("%s message: %s" % (mux_room, muc_echo(s, mux_room, nick, "guest in the channel")), flush=True)
    if probe == "probe":
        guest_fence(s, domain, contact)
        guest_probes(s, domain, user)
    print("ready %s" % bare, flush=True)
    time.sleep(float(hold))
    s.close()


def answer(s, id_, seconds=10):
    """The stanza whose id is ID_, or None."""
    deadline = time.time() + seconds
    while time.time() < deadline:
        el = s.read(deadline - time.time())
        if el is None:
            return None
        if el.get("id") == id_:
            return el
    return None


def fence(s, what, stanza, id_):
    """Sends STANZA and prints `fence WHAT: <outcome>`: the error that
    comes back for it, or `no answer`."""
    s.write(stanza)
    el = answer(s, id_)
    print("fence %s: %s" % (what, "no answer" if el is None else
                             outcome(el) if el.get("type") in ("error", "result") else el.get("type")), flush=True)


def guest_fence(s, domain, contact):
    """What a guest may not reach: another user, a subscription, another
    server, the Matrix gateway, the components, the domain's TURN."""
    fence(s, "message to %s" % contact,
          "<message to=%s type='chat' id='f1'><body>spam</body></message>" % quoteattr(contact), "f1")
    fence(s, "subscription to %s" % contact, "<presence to=%s type='subscribe' id='f2'/>" % quoteattr(contact), "f2")
    fence(s, "message to victim@example.org",
          "<message to='victim@example.org' type='chat' id='f3'><body>spam</body></message>", "f3")
    fence(s, "message to bob%%example.org@matrix.%s" % domain,
          "<message to=%s type='chat' id='f4'><body>spam</body></message>"
          % quoteattr("bob%%example.org@matrix.%s" % domain), "f4")
    for c, id_ in (("telegram", "f5"), ("delta", "f6"), ("people", "f7")):
        fence(s, "iq to %s.%s" % (c, domain), "<iq type='get' id='%s' to='%s.%s'><query xmlns='%s'/></iq>"
              % (id_, c, domain, NS_DISCO_INFO), id_)
    fence(s, "push enable", "<iq type='set' id='f8'><enable xmlns='urn:xmpp:push:0' jid='push.example.org' node='n'/></iq>",
          "f8")
    fence(s, "external services", "<iq type='get' id='f9' to=%s><services xmlns='urn:xmpp:extdisco:2'/></iq>"
          % quoteattr(domain), "f9")


def guest_probes(s, domain, user):
    """What an account may do and a guest should not."""
    say = lambda what, r: print("%s: %s" % (what, outcome(r)), flush=True)
    print("invite create-account: %s" % adhoc(s, domain, "urn:xmpp:invite#create-account",
                                              [("username", ""), ("roster-subscription", "0")], "i1"), flush=True)
    print("invite roster: %s" % adhoc(s, domain, "urn:xmpp:invite#invite", [], "i2"), flush=True)
    say("password change", ask(s, "<query xmlns='jabber:iq:register'><username>%s</username><password>pw-%s</password></query>"
                                  % (user, user), "w1", "set", domain))
    for what, ns, to, id_ in (("schedule", "https://ns.another.im/schedule/0", "ann@" + domain, "s1"),
                              ("schedule (retired name)", "urn:tacky:schedule:0", "victim@example.org", "s2")):
        say("%s to %s" % (what, to),
            ask(s, "<schedule xmlns='%s' at='2000-01-01T00:00:00Z'><forwarded xmlns='urn:xmpp:forward:0'>"
                   "<message xmlns='jabber:client' to=%s type='chat' id='%s'><body>spam</body>"
                   "<origin-id xmlns='urn:xmpp:sid:0' id='%s'/></message></forwarded></schedule>"
                   % (ns, quoteattr(to), id_, id_), id_, "set", domain))
    say("upload slot", ask(s, "<request xmlns='urn:xmpp:http:upload:0' filename='a.txt' size='10' content-type='text/plain'/>",
                           "u1", "get", "upload." + domain))
    say("pubsub node", ask(s, "<pubsub xmlns='http://jabber.org/protocol/pubsub'><create node='guest-%s'/></pubsub>" % user,
                           "n1", "set", "pubsub." + domain))
    print("room create: %s" % muc_echo(s, "guest-%s@conference.%s" % (user, domain), "guest", "mine"), flush=True)


def mucroom(host, port, jid, password, room_jid, nick):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    self_presence = join(s, room_jid, nick)
    if any(st.get("code") == "201" for st in self_presence.iter("{%s#user}status" % NS_MUC)):
        made = ask(s, "<query xmlns='%s#owner'><x xmlns='jabber:x:data' type='submit'/></query>" % NS_MUC,
                   "instant", "set", room_jid)
        if outcome(made) != "result":
            raise RuntimeError("instant room: %s" % outcome(made))
    print("room ready", flush=True)
    s.close()


def muxroom(host, port, jid, password, service, slug):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    fields = [("slug", slug), ("public", "1"), ("join-model", "open")]
    x = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(k), escape(v)) for k, v in fields)
    r = ask(s, "<create xmlns='https://ns.another.im/mux/0'><x xmlns='jabber:x:data' type='submit'>%s</x></create>" % x,
            "m1", "set", service)
    if r.get("type") == "result":
        made = next(r.iter("{https://ns.another.im/mux/0}created"), None)
        print("created %s" % (made.get("room") if made is not None else "?"), flush=True)
    else:
        print("create: %s" % outcome(r), flush=True)
    s.close()


def register(host, port, domain, user, password):
    """In-band registration (XEP-0077) with the form's XEP-0158 proof of
    work solved, as the clients' register.tcl does."""
    s = Stream(host, port, domain)
    s.expect("{http://etherx.jabber.org/streams}features")
    form = ask(s, "<query xmlns='jabber:iq:register'/>", "g1")
    xd = "{jabber:x:data}"
    x = form.find("{jabber:iq:register}query/" + xd + "x")
    if form.get("type") != "result" or x is None:
        print("register %s: no form (%s)" % (user, outcome(form)), flush=True)
        return
    fields = {f.get("var"): f for f in x.iter(xd + "field") if f.get("var")}
    value = lambda v: fields[v].findtext(xd + "value") or "" if v in fields else ""
    answer = {v: value(v) for v in fields}
    answer.update(username=user, password=password)
    if "SHA-256" in fields:
        label, prefix, n = fields["SHA-256"].get("label"), value("from"), 0
        while not hashlib.sha256(("%s%d" % (prefix, n)).encode()).hexdigest().endswith(label):
            n += 1
        answer["SHA-256"] = "%s%d" % (prefix, n)
    sub = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(k), escape(v)) for k, v in answer.items())
    r = ask(s, "<query xmlns='jabber:iq:register'><x xmlns='jabber:x:data' type='submit'>%s</x></query>" % sub,
            "r1", "set")
    print("register %s: %s" % (user, outcome(r)), flush=True)
    s.close()


def jid_of(s):
    """The full JID the stream was bound to (Bind 2, from the SASL2 success)."""
    return getattr(s, "bound", None)


def join_unchallenged(s, room_jid, nick):
    """Joins ROOM_JID as NICK: `none (joined)` when the self-presence comes
    with no CAPTCHA challenge first, `yes` when a challenge comes,
    `none (error ...)` or `none (no answer)` otherwise."""
    s.write("<presence to=%s><x xmlns='%s'/></presence>" % (quoteattr(room_jid + "/" + nick), NS_MUC))
    while True:
        el = s.read(10)
        if el is None:
            return "none (no answer)"
        if el.tag == q(NS_CLIENT, "message") and next(el.iter("{jabber:x:data}x"), None) is not None:
            return "yes"
        if el.tag == q(NS_CLIENT, "presence") and el.get("from") == room_jid + "/" + nick:
            if el.get("type") == "error":
                return "none (error %s)" % outcome(el)
            if any(st.get("code") == "110" for st in el.iter("{%s#user}status" % NS_MUC)):
                return "none (joined)"


def groupchat(host, port, jid, password, room_jid, nick, body, occupant_id=None):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    join(s, room_jid, nick)
    mention = ("<mention xmlns='urn:xmpp:mentions:0' occupantid=%s/>" % quoteattr(occupant_id)
               if occupant_id else "")
    s.write("<message to=%s type='groupchat' id=%s><body>%s</body>%s</message>"
            % (quoteattr(room_jid), quoteattr("g%d" % time.time_ns()), escape(body), mention))
    time.sleep(1)
    s.close()
    print("sent", flush=True)


def call(host, port, jid, password, to):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    s.write("<presence/>")
    s.write("<message to=%s type='chat' id=%s><propose xmlns='urn:xmpp:jingle-message:0' id=%s>"
            "<description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/></propose>"
            "<store xmlns='urn:xmpp:hints'/></message>"
            % (quoteattr(to), quoteattr("c%d" % time.time_ns()), quoteattr(str(uuid.uuid4()))))
    time.sleep(1)
    s.close()
    print("called", flush=True)


def subscribe(host, port, jid, password, to, type_, nick, status):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    s.write("<presence to=%s type=%s>%s%s</presence>"
            % (quoteattr(to), quoteattr(type_),
               "" if status == "-" else "<status>%s</status>" % escape(status),
               "" if nick == "-" else "<nick xmlns='http://jabber.org/protocol/nick'>%s</nick>" % escape(nick)))
    time.sleep(1)
    s.close()
    print("sent", flush=True)


def block(host, port, jid, password, who):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    print(outcome(ask(s, "<block xmlns='urn:xmpp:blocking'><item jid=%s/></block>" % quoteattr(who), "block", "set")),
          flush=True)
    s.close()


def push(host, port, jid, password, contact, name, push_jid, node, *fields):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    roster = ask(s, "<query xmlns='jabber:iq:roster'><item jid=%s name=%s/></query>"
                 % (quoteattr(contact), quoteattr(name)), "roster", "set")
    if outcome(roster) != "result":
        raise RuntimeError("roster: %s" % outcome(roster))
    form = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(k), escape(v))
                   for k, v in (f.split("=", 1) for f in fields if f != "-"))
    x = ("" if list(fields) == ["-"] else
         "<x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'>"
         "<value>http://jabber.org/protocol/pubsub#publish-options</value></field>%s</x>" % form)
    enable = ask(s, "<enable xmlns='urn:xmpp:push:0' jid=%s node=%s>%s</enable>"
                 % (quoteattr(push_jid), quoteattr(node), x), "push", "set")
    if outcome(enable) != "result":
        raise RuntimeError("enable: %s" % outcome(enable))
    print("enabled", flush=True)
    info = ask(s, "<query xmlns='http://jabber.org/protocol/disco#info'/>", "info", to=push_jid)
    features = [f.get("var") for f in info.iter("{http://jabber.org/protocol/disco#info}feature")]

    def form(form_type, var):   # the values of VAR in the XEP-0128 form FORM_TYPE, if the feature is there
        return [v.text for x in info.iter("{jabber:x:data}x")
                if form_type in [v.text for f in x.iter("{jabber:x:data}field") if f.get("var") == "FORM_TYPE"
                                 for v in f.iter("{jabber:x:data}value")]
                for f in x.iter("{jabber:x:data}field") if f.get("var") == var
                for v in f.iter("{jabber:x:data}value") if v.text] if form_type in features else []
    key = form(NS_PUSH_WEBPUSH, "vapid-public-key")
    print("webpush key: %s" % ("yes" if key else "no"), flush=True)
    fcm = form(NS_PUSH_FCM, "push-module")
    print("fcm module: %s" % (fcm[0] if fcm else "none"), flush=True)
    s.close()


def appserver(host, port, name, secret, seconds):
    sock = socket.create_connection((host, port), timeout=30)
    parser = ET.XMLPullParser(events=("start", "end"))
    sock.sendall(("<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' "
                  "xmlns:stream='http://etherx.jabber.org/streams' to=%s>" % quoteattr(name)).encode())
    depth, sid, elements = 0, None, []

    def pump(timeout):
        nonlocal depth, sid
        sock.settimeout(timeout)
        try:
            data = sock.recv(65536)
        except (socket.timeout, TimeoutError):
            return
        if not data:
            raise EOFError("stream closed by the server")
        parser.feed(data)
        for event, el in parser.read_events():
            if event == "start":
                depth += 1
                if depth == 1:
                    sid = el.get("id")
            else:
                depth -= 1
                if depth == 1:
                    elements.append(el)

    def fields(x):      # `F=V,...` of a data form, `none` without one
        if x is None:
            return "none"
        return ",".join("%s=%s" % (f.get("var"), "|".join(v.text or "" for v in f.iter("{jabber:x:data}value")))
                        for f in x.iter("{jabber:x:data}field"))

    while sid is None:
        pump(30)
    sock.sendall(("<handshake>%s</handshake>" % hashlib.sha1((sid + secret).encode()).hexdigest()).encode())
    while not elements:
        pump(30)
    if not elements.pop(0).tag.endswith("handshake"):
        raise RuntimeError("handshake refused")
    print("ready", flush=True)
    deadline = time.time() + float(seconds)
    while time.time() < deadline:
        pump(max(0.1, deadline - time.time()))
        for el in elements:
            if not el.tag.endswith("}iq") or el.get("type") not in ("get", "set"):
                continue
            answer = "" if el.get("type") == "set" else "<query xmlns='http://jabber.org/protocol/disco#info'/>"
            sock.sendall(("<iq type='result' id=%s from=%s to=%s>%s</iq>"
                          % (quoteattr(el.get("id", "")), quoteattr(name), quoteattr(el.get("from", "")),
                             answer)).encode())
            publish = el.find(".//{http://jabber.org/protocol/pubsub}publish")
            if publish is None:
                continue
            options = el.find(".//{http://jabber.org/protocol/pubsub}publish-options/{jabber:x:data}x")
            notification = publish.find(".//{urn:xmpp:push:0}notification")
            summary = notification.find("{jabber:x:data}x") if notification is not None else None
            print("publish %s options: %s notification: %s"
                  % (publish.get("node"), fields(options), fields(summary)), flush=True)
        elements.clear()
    sock.close()


def component(host, port, name, secret, service=None, search=None):
    sock = socket.create_connection((host, port), timeout=30)
    parser = ET.XMLPullParser(events=("start", "end"))
    sock.sendall(("<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' "
                  "xmlns:stream='http://etherx.jabber.org/streams' to=%s>" % quoteattr(name)).encode())
    depth, sid, elements = 0, None, []

    def pump(timeout):
        nonlocal depth, sid
        sock.settimeout(timeout)
        try:
            data = sock.recv(65536)
        except (socket.timeout, TimeoutError):
            return False
        if not data:
            raise EOFError("stream closed by the server")
        parser.feed(data)
        for event, el in parser.read_events():
            if event == "start":
                depth += 1
                if depth == 1:
                    sid = el.get("id")
            else:
                depth -= 1
                if depth == 1:
                    elements.append(el)
        return True

    while sid is None:
        pump(30)
    digest = hashlib.sha1((sid + secret).encode()).hexdigest()
    sock.sendall(("<handshake>%s</handshake>" % digest).encode())
    try:
        while not elements:
            pump(30)
    except EOFError:
        print("handshake: refused", flush=True)
        return
    if not elements.pop(0).tag.endswith("handshake"):
        print("handshake: refused", flush=True)
        return
    print("handshake: ok", flush=True)
    deadline, found = time.time() + 3, False
    while time.time() < deadline:
        for el in elements:
            for perm in el.iter():
                if perm.tag.endswith("}perm") and "privilege" in perm.tag and perm.get("type", "none") != "none":
                    print("privilege %s: %s" % (perm.get("access"), perm.get("type")), flush=True)
                    found = True
                elif perm.tag.endswith("}namespace") and "privilege" in perm.tag and perm.get("type", "none") != "none":
                    print("privilege iq %s: %s" % (perm.get("ns"), perm.get("type")), flush=True)
                    found = True
        elements.clear()
        if found:
            break
        pump(max(0.1, deadline - time.time()))
    if not found:
        print("privilege: none", flush=True)
    if service:
        field, value = search.split(":", 1)
        payload = (search_form(field, value) if field != "streamhost"
                   else "<query xmlns='%s'/>" % NS_BYTESTREAMS)
        sock.sendall(("<iq type='%s' id='c1' from=%s to=%s>%s</iq>"
                      % ("get" if field == "streamhost" else "set", quoteattr(name), quoteattr(service),
                         payload)).encode())
        deadline, answer = time.time() + 10, None
        while answer is None and time.time() < deadline:
            answer = next((el for el in elements if el.tag.endswith("}iq") and el.get("id") == "c1"), None)
            elements.clear()
            if answer is None:
                pump(max(0.1, deadline - time.time()))
        if field == "streamhost":
            print(streamhost_line(answer) if answer is not None else "streamhost: no answer", flush=True)
        else:
            print(found_line(field, answer) if answer is not None else "find %s: no answer" % field, flush=True)
    sock.close()


def gateway(host, port, name, secret, user, count):
    sock = socket.create_connection((host, port), timeout=30)
    parser = ET.XMLPullParser(events=("start", "end"))
    sock.sendall(("<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' "
                  "xmlns:stream='http://etherx.jabber.org/streams' to=%s>" % quoteattr(name)).encode())
    depth, sid, elements = 0, None, []
    while not elements:
        data = sock.recv(65536)
        if not data:
            raise EOFError("stream closed by the server")
        parser.feed(data)
        for event, el in parser.read_events():
            if event == "start":
                depth += 1
                if depth == 1:
                    sid = el.get("id")
                    sock.sendall(("<handshake>%s</handshake>"
                                  % hashlib.sha1((sid + secret).encode()).hexdigest()).encode())
            else:
                depth -= 1
                if depth == 1:
                    elements.append(el)
    if not elements[0].tag.endswith("handshake"):
        raise RuntimeError("handshake refused")
    sock.sendall(("<presence type='subscribed' from=%s to=%s/>" % (quoteattr(name), quoteattr(user))).encode())
    sock.sendall(("<presence type='subscribe' from=%s to=%s/>" % (quoteattr(name), quoteattr(user))).encode())
    for i in range(1, int(count) + 1):
        sock.sendall(("<presence type='subscribe' from=%s to=%s>"
                      "<nick xmlns='http://jabber.org/protocol/nick'>Contact %d</nick></presence>"
                      % (quoteattr("%d@%s" % (i, name)), quoteattr(user), i)).encode())
    time.sleep(2)
    sock.sendall(b"</stream:stream>")
    sock.close()
    print("asked %s" % count, flush=True)


def privcomp(host, port, name, secret, domain):
    sock = socket.create_connection((host, port), timeout=30)
    parser = ET.XMLPullParser(events=("start", "end"))
    sock.sendall(("<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' "
                  "xmlns:stream='http://etherx.jabber.org/streams' to=%s>" % quoteattr(name)).encode())
    depth, sid, elements = 0, None, []

    def pump(timeout):
        nonlocal depth, sid
        sock.settimeout(timeout)
        try:
            data = sock.recv(65536)
        except (socket.timeout, TimeoutError):
            return
        if not data:
            raise EOFError("stream closed by the server")
        parser.feed(data)
        for event, el in parser.read_events():
            if event == "start":
                depth += 1
                if depth == 1:
                    sid = el.get("id")
            else:
                depth -= 1
                if depth == 1:
                    elements.append(el)

    while sid is None:
        pump(30)
    sock.sendall(("<handshake>%s</handshake>" % hashlib.sha1((sid + secret).encode()).hexdigest()).encode())
    while not elements:
        pump(30)
    if not elements.pop(0).tag.endswith("handshake"):
        print("handshake: refused", flush=True)
        return
    print("handshake: ok", flush=True)
    service = "conference." + domain
    for i, to in enumerate((domain, service)):
        sock.sendall(("<iq type='result' id='r%d' from=%s to=%s/>" % (i, quoteattr(name), quoteattr(to))).encode())
    print("results sent", flush=True)
    for i, to in enumerate((service, domain)):
        sock.sendall(("<iq type='get' id='p%d' from=%s to=%s><query xmlns='%s'/></iq>"
                      % (i, quoteattr(name), quoteattr(to), NS_DISCO_INFO)).encode())
        deadline, answer = time.time() + 10, None
        while answer is None and time.time() < deadline:
            answer = next((el for el in elements if el.tag.endswith("}iq") and el.get("id") == "p%d" % i), None)
            if answer is None:
                pump(max(0.1, deadline - time.time()))
        if answer is None:
            print("plain iq %s: no answer" % to, flush=True)
        elif answer.get("type") == "result":
            print("plain iq %s: result" % to, flush=True)
        else:
            cond = next((c.tag.split("}")[-1] for e in answer if e.tag.endswith("}error") for c in e), "?")
            print("plain iq %s: error %s" % (to, cond), flush=True)
    sock.close()


NS_DIR = "https://ns.another.im/directory/0"
NS_SEARCH = "jabber:iq:search"
NS_DATA = "jabber:x:data"


def search_form(field, value):
    """A XEP-0055 search, a submitted form with one FIELD."""
    return ("<query xmlns='%s'><x xmlns='%s' type='submit'>"
            "<field var='FORM_TYPE'><value>%s</value></field>"
            "<field var=%s><value>%s</value></field></x></query>"
            % (NS_SEARCH, NS_DATA, NS_SEARCH, quoteattr(field), escape(value)))


def found_line(field, r):
    """`find FIELD: <jid>...`, `+ phone/code` when a row carries either, or the error."""
    if r.get("type") != "result":
        return "find %s: %s" % (field, outcome(r))
    jids, extra = [], False
    for item in r.iter("{%s}item" % NS_DATA):
        for f in item.iter("{%s}field" % NS_DATA):
            if f.get("var") == "jid":
                jids.append(f.findtext("{%s}value" % NS_DATA))
            elif f.get("var") in ("phone", "code"):
                extra = True
    return "find %s: %s%s" % (field, " ".join(jids), " + phone/code" if extra else "")


def people(host, port, jid, password, service, *steps):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    for n, step in enumerate(steps):
        id_ = "p%d" % n
        if step == "info":
            info = ask(s, "<query xmlns='http://jabber.org/protocol/disco#info'/>", id_, to=service)
            ident = info.find(".//{http://jabber.org/protocol/disco#info}identity")
            feats = sorted(f.get("var") for f in info.iter("{http://jabber.org/protocol/disco#info}feature"))
            print("info: %s/%s %s" % (ident.get("category") if ident is not None else "-",
                                      ident.get("type") if ident is not None else "-", " ".join(feats)), flush=True)
        elif step == "unlist":
            print("unlist: %s" % outcome(ask(s, "<unlist xmlns='%s'/>" % NS_DIR, id_, "set", service)), flush=True)
        elif step.startswith("list:"):
            _, name, phone, code = step.split(":", 3)
            inner = "".join("<%s>%s</%s>" % (k, escape(v), k)
                            for k, v in (("name", name), ("phone", phone), ("code", code)) if v)
            print("list: %s" % outcome(ask(s, "<listing xmlns='%s'>%s</listing>" % (NS_DIR, inner),
                                           id_, "set", service)), flush=True)
        elif step.startswith("find:"):
            _, field, value = step.split(":", 2)
            print(found_line(field, ask(s, search_form(field, value), id_, "set", service)), flush=True)
        else:
            sys.exit("people: unknown step %s" % step)
    s.close()


NS_BYTESTREAMS = "http://jabber.org/protocol/bytestreams"


def streamhost_line(r):
    """`streamhost: JID HOST PORT` for each streamhost, or the error."""
    if r.get("type") != "result":
        return "streamhost: %s" % outcome(r)
    return "streamhost: %s" % " ".join("%s %s %s" % (h.get("jid"), h.get("host"), h.get("port"))
                                       for h in r.iter("{%s}streamhost" % NS_BYTESTREAMS))


def socks5_connect(host, port, dst):
    """A SOCKS5 CONNECT to the domain name DST (XEP-0065's hash), no auth."""
    sock = socket.create_connection((host, port), timeout=30)
    sock.sendall(b"\x05\x01\x00")
    if recv_exactly(sock, 2) != b"\x05\x00":
        raise RuntimeError("SOCKS5: no method accepted")
    sock.sendall(b"\x05\x01\x00\x03" + bytes([len(dst)]) + dst + b"\x00\x00")
    reply = recv_exactly(sock, 5)
    if reply[:2] != b"\x05\x00":
        raise RuntimeError("SOCKS5: CONNECT refused, %r" % reply)
    recv_exactly(sock, reply[4] + 2)   # the rest of the bound address, and the port
    return sock


def recv_exactly(sock, n):
    data = b""
    while len(data) < n:
        chunk = sock.recv(n - len(data))
        if not chunk:
            raise EOFError("SOCKS5: closed after %d of %d bytes" % (len(data), n))
        data += chunk
    return data


def proxy65(host, port, proxy, jid, password, target, target_password):
    s, ok = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    info = ask(s, "<query xmlns='http://jabber.org/protocol/disco#info'/>", "x1", to=proxy)
    ident = info.find(".//{http://jabber.org/protocol/disco#info}identity")
    feats = sorted(f.get("var") for f in info.iter("{http://jabber.org/protocol/disco#info}feature"))
    print("proxy: %s/%s %s" % (ident.get("category") if ident is not None else "-",
                               ident.get("type") if ident is not None else "-", " ".join(feats)), flush=True)
    r = ask(s, "<query xmlns='%s'/>" % NS_BYTESTREAMS, "x2", to=proxy)
    print(streamhost_line(r), flush=True)
    hosts = list(r.iter("{%s}streamhost" % NS_BYTESTREAMS))
    if not hosts:
        return
    proxy_jid, proxy_port = hosts[0].get("jid"), int(hosts[0].get("port"))
    t, t_ok = sasl2_password(host, port, target, target_password, str(uuid.uuid4()))
    full = ok.findtext(q(NS_SASL2, "authorization-identifier"))
    t_full = t_ok.findtext(q(NS_SASL2, "authorization-identifier"))
    sid = uuid.uuid4().hex
    dst = hashlib.sha1((sid + full + t_full).encode()).hexdigest().encode()
    t_sock = socks5_connect(host, proxy_port, dst)     # the target first, as XEP-0065 has it
    i_sock = socks5_connect(host, proxy_port, dst)
    r = ask(s, "<query xmlns='%s' sid='%s'><activate>%s</activate></query>"
            % (NS_BYTESTREAMS, sid, escape(t_full)), "x3", "set", proxy_jid)
    print("activate: %s" % outcome(r), flush=True)
    if r.get("type") == "result":
        data = os.urandom(65536)
        i_sock.sendall(data)
        try:
            got = recv_exactly(t_sock, len(data))
        except (EOFError, OSError) as e:
            print("relayed: %s" % e, flush=True)
        else:
            print("relayed: %d bytes, %s" % (len(got), "the same" if got == data else "different"), flush=True)
    i_sock.close()
    t_sock.close()
    t.close()
    s.close()

NS_SCHEDULE = "https://ns.another.im/schedule/0"
NS_SILENT = "https://ns.another.im/silent/0"
NS_FORWARD = "urn:xmpp:forward:0"
NS_CARBONS = "urn:xmpp:carbons:2"
NS_MAM = "urn:xmpp:mam:2"


NS_UP = "http://gultsch.de/xmpp/drafts/unified-push"


def updist(host, port, jid, password, up_jid, seconds, *instances):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    s.write("<presence/>")
    info = ask(s, "<query xmlns='http://jabber.org/protocol/disco#info'/>", "info", to=up_jid)
    feats = [f.get("var") for f in info.iter("{http://jabber.org/protocol/disco#info}feature")]
    print("up feature: %s" % ("yes" if NS_UP in feats else "no"), flush=True)
    gone = set()
    for n, spec in enumerate(instances):
        inst, _, mark = spec.partition(":")
        if mark == "gone":
            gone.add(inst)
        r = ask(s, "<register xmlns='%s' application=%s instance=%s/>"
                % (NS_UP, quoteattr("app-" + inst), quoteattr(inst)), "reg%d" % n, "set", up_jid)
        reg = r.find(q(NS_UP, "registered"))
        if r.get("type") == "result" and reg is not None:
            print("registered %s %s %s" % (inst, reg.get("endpoint"), reg.get("expiration")), flush=True)
        else:
            print("refused %s %s" % (inst, outcome(r)), flush=True)
    deadline = time.time() + float(seconds)
    while time.time() < deadline:
        el = s.read(max(0.1, deadline - time.time()))
        if el is None or el.tag != q(NS_CLIENT, "iq") or el.get("type") != "set":
            continue
        p = el.find(q(NS_UP, "push"))
        if p is None:
            continue
        inst = p.get("instance")
        if el.get("from") != up_jid:
            print("push from %s" % el.get("from"), flush=True)
        else:
            print("push %s %s" % (inst, (p.text or "").strip() or "-"), flush=True)
        if inst in gone:
            s.write("<iq type='error' id=%s to=%s><error type='cancel'>"
                    "<item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
                    % (quoteattr(el.get("id")), quoteattr(el.get("from"))))
        else:
            s.write("<iq type='result' id=%s to=%s/>" % (quoteattr(el.get("id")), quoteattr(el.get("from"))))
    s.close()


def http_request(method, url, body=None):
    import urllib.request, urllib.error
    data = None
    if body is not None:
        if body.startswith("bytes:"):
            data = bytes(i % 256 for i in range(int(body[6:])))
        else:
            data = body.encode()
    req = urllib.request.Request(url, data=data, method=method)
    try:
        resp = urllib.request.urlopen(req, timeout=30)
        code, headers, text = resp.status, resp.headers, resp.read().decode()
    except urllib.error.HTTPError as e:
        code, headers, text = e.code, e.headers, ""
    print("status %d ttl %s retry %s" % (code, headers.get("TTL", "-"), headers.get("Retry-After", "-")), flush=True)
    if code == 200:
        print(text, flush=True)


def iso(seconds):
    """XEP-0082 UTC, SECONDS from now."""
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + float(seconds)))


def error_line(iq):
    """`result`, or `error <condition> [<app condition>]`."""
    if iq.get("type") == "result":
        return "result"
    err = next(c for c in iq if c.tag.endswith("}error"))
    names = sorted(c.tag.split("}")[1] for c in err if not c.tag.endswith("}text"))
    return "error " + " ".join(names)


class Session:
    """A logged-in stream that keeps what arrives while waiting for an iq."""

    def __init__(self, host, port, jid, password):
        self.s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
        self.jid, self.domain = jid, jid.split("@", 1)[1]
        self.events, self.n = [], 0

    def ask(self, payload, type_="get", to=None):
        self.n += 1
        id_ = "s%d" % self.n
        self.s.write("<iq type='%s' id='%s' to=%s>%s</iq>" % (type_, id_, quoteattr(to or self.domain), payload))
        while True:
            el = self.s.read()
            if el is None:
                raise RuntimeError("no answer to %s" % id_)
            if el.tag == q(NS_CLIENT, "iq") and el.get("id") == id_:
                return el
            self.events.append(el)

    def drain(self, seconds):
        deadline = time.time() + float(seconds)
        while True:
            left = deadline - time.time()
            if left <= 0:
                return
            el = self.s.read(left)
            if el is not None:
                self.events.append(el)


def message_line(m):
    body = m.find(q(NS_CLIENT, "body"))
    silent = " silent" if m.find(q(NS_SILENT, "silent")) is not None else ""
    return (body.text if body is not None else "") + silent


def schedule(host, port, jid, password, *steps):
    c = Session(host, port, jid, password)
    c.s.write("<presence/>")
    c.ask("<enable xmlns='%s'/>" % NS_CARBONS, "set", jid.split("/")[0])
    names, ids = {}, {}     # name -> id, id -> name

    def name(id_):
        return ids.get(id_, "?" + id_)

    def item_line(it, with_body):
        fwd = it.find(q(NS_FORWARD, "forwarded"))
        body = ""
        if with_body and fwd is not None:
            m = fwd.find(q(NS_CLIENT, "message"))
            b = m.find(q(NS_CLIENT, "body")) if m is not None else None
            body = " body=%s from=%s" % (b.text if b is not None else "", m.get("from") if m is not None else "")
        return "item %s to=%s status=%s error=%s silent=%s%s" % (
            name(it.get("id")), it.get("to"), it.get("status", "scheduled"), it.get("error", "-"),
            it.get("silent", "false"), body)

    for step in steps:
        kind, _, rest = step.partition(":")
        if kind == "disco":
            info = c.ask("<query xmlns='http://jabber.org/protocol/disco#info'/>")
            features = [f.get("var") for f in info.iter("{http://jabber.org/protocol/disco#info}feature")]
            limits = []
            for x in info.iter("{jabber:x:data}x"):
                fields = {f.get("var"): [v.text for v in f.iter("{jabber:x:data}value")]
                          for f in x.iter("{jabber:x:data}field")}
                if fields.get("FORM_TYPE") == [NS_SCHEDULE]:
                    limits = ["%s=%s" % (k, v[0]) for k, v in fields.items() if k != "FORM_TYPE"]
            print("disco: %s %s" % ("yes" if NS_SCHEDULE in features else "no", " ".join(limits)), flush=True)
            print("sealed-signals: %s" % ("yes" if "https://ns.another.im/push/sealed-signals/0" in features else "no"), flush=True)
        elif kind in ("submit", "roomsubmit"):
            parts = rest.split(":")
            nm, to, secs = parts[:3]
            flags = ["silent"] if len(parts) > 4 and parts[-1] == "silent" else []
            body = ":".join(parts[3:len(parts) - len(flags)])
            mid = str(uuid.uuid4())
            msg = ("<message xmlns='jabber:client' to=%s type='%s' id=%s><origin-id xmlns='urn:xmpp:sid:0' id=%s/>"
                   "<body>%s</body>%s<store xmlns='urn:xmpp:hints'/></message>"
                   % (quoteattr(to), "groupchat" if kind == "roomsubmit" else "chat", quoteattr(mid),
                      quoteattr(mid), escape(body),
                      "<silent xmlns='%s'/>" % NS_SILENT if flags == ["silent"] else ""))
            r = c.ask("<schedule xmlns='%s' at='%s'><forwarded xmlns='%s'>%s</forwarded></schedule>"
                      % (NS_SCHEDULE, iso(secs), NS_FORWARD, msg), "set")
            sch = r.find(q(NS_SCHEDULE, "scheduled"))
            if sch is not None:
                names[nm], ids[sch.get("id")] = sch.get("id"), nm
            print("%s %s: %s" % (kind, nm, error_line(r)), flush=True)
        elif kind == "list":
            r = c.ask("<list xmlns='%s'%s/>" % (NS_SCHEDULE, " with=%s" % quoteattr(rest) if rest else ""))
            items = list(r.iter(q(NS_SCHEDULE, "item")))
            print("list: %d" % len(items), flush=True)
            for it in items:
                print(item_line(it, bool(rest)), flush=True)
        elif kind in ("replace", "cancel", "release"):
            nm, _, more = rest.partition(":")
            attrs = " id=%s" % quoteattr(names.get(nm, nm))
            inner = ""
            if kind == "replace":
                secs, _, body = more.partition(":")
                attrs += " at='%s'" % iso(secs)
                if body:
                    lst = c.ask("<list xmlns='%s'/>" % NS_SCHEDULE)
                    it = next(i for i in lst.iter(q(NS_SCHEDULE, "item")) if i.get("id") == names[nm])
                    full = c.ask("<list xmlns='%s' with=%s/>" % (NS_SCHEDULE, quoteattr(it.get("to"))))
                    old = next(i for i in full.iter(q(NS_SCHEDULE, "item")) if i.get("id") == names[nm])
                    m = old.find(q(NS_FORWARD, "forwarded")).find(q(NS_CLIENT, "message"))
                    m.find(q(NS_CLIENT, "body")).text = body
                    inner = "<forwarded xmlns='%s'>%s</forwarded>" % (NS_FORWARD, ET.tostring(m).decode())
            r = c.ask("<%s xmlns='%s'%s>%s</%s>" % (kind, NS_SCHEDULE, attrs, inner, kind), "set")
            print("%s %s: %s" % (kind, nm, error_line(r)), flush=True)
        elif kind == "wait":
            c.drain(rest)
            for el in c.events:
                if el.tag != q(NS_CLIENT, "message"):
                    continue
                ch = el.find(q(NS_SCHEDULE, "changed"))
                sent = el.find(q(NS_CARBONS, "sent"))
                event = el.find(".//{http://jabber.org/protocol/pubsub#event}items[@node='urn:xmpp:mucsub:nodes:messages']")
                if event is not None:
                    for m in event.iter(q(NS_CLIENT, "message")):
                        print("mucsub %s %s" % (el.get("from"), message_line(m)), flush=True)
                elif ch is not None:
                    print("changed %s %s%s" % (ch.get("what"), name(ch.get("id")),
                                               " " + ch.get("reason") if ch.get("reason") else ""), flush=True)
                elif sent is not None:
                    m = sent.find(q(NS_FORWARD, "forwarded")).find(q(NS_CLIENT, "message"))
                    print("carbon %s %s from=%s" % (m.get("to"), message_line(m), m.get("from")), flush=True)
                elif el.find(q(NS_CLIENT, "body")) is not None:
                    print("message %s %s" % (el.get("from"), message_line(el)), flush=True)
            c.events.clear()
        elif kind in ("mam", "roommam"):
            c.n += 1
            qid = "mam%d" % c.n
            with_ = ("<field var='with'><value>%s</value></field>" % escape(rest)) if kind == "mam" else ""
            r = c.ask("<query xmlns='%s' queryid='%s'><x xmlns='jabber:x:data' type='submit'>"
                      "<field var='FORM_TYPE' type='hidden'><value>%s</value></field>%s</x></query>"
                      % (NS_MAM, qid, NS_MAM, with_), "set", rest if kind == "roommam" else jid.split("/")[0])
            bodies, keep = [], []
            for el in c.events:
                res = el.find(q(NS_MAM, "result"))
                if res is not None and res.get("queryid") == qid:
                    m = res.find(q(NS_FORWARD, "forwarded")).find(q(NS_CLIENT, "message"))
                    bodies.append(message_line(m))
                else:
                    keep.append(el)
            c.events = keep
            print("%s: %s" % (kind, "|".join(bodies) if outcome(r) == "result" else outcome(r)), flush=True)
        else:
            raise RuntimeError("unknown step %s" % step)
    c.s.close()


def bounces(host, port, jid, password, to, count, seconds):
    """Send COUNT chat messages to TO, then report each error that comes back."""
    c = Session(host, port, jid, password)
    c.s.write("<presence/>")
    for i in range(int(count)):
        c.s.write("<message to=%s type='chat' id='b%d'><body>offline %d</body></message>"
                  % (quoteattr(to), i, i))
    c.drain(seconds)
    n = 0
    for el in c.events:
        if el.tag == q(NS_CLIENT, "message") and el.get("type") == "error":
            err = el.find(q(NS_CLIENT, "error"))
            cond = next((x.tag.split("}")[1] for x in err if x.tag.endswith("}text") is False), "?") \
                if err is not None else "?"
            print("bounce %s %s" % (el.get("id"), cond), flush=True)
            n += 1
    print("bounces: %d" % n, flush=True)
    c.s.close()


def blocked(host, port, jid, password, who):
    one = Session(host, port, jid, password)
    one.s.write("<presence/>")
    two = Session(host, port, jid, password)
    two.s.write("<presence/>")
    two.ask("<enable xmlns='%s'/>" % NS_CARBONS, "set", jid.split("/")[0])
    one.ask("<block xmlns='urn:xmpp:blocking'><item jid=%s/></block>" % quoteattr(who), "set",
            jid.split("/")[0])
    two.drain(1)
    one.s.write("<message to=%s type='chat' id='blk1'><body>to a blocked JID</body></message>" % quoteattr(who))
    err, deadline = None, time.time() + 10
    while err is None and time.time() < deadline:
        el = one.s.read(deadline - time.time())
        if el is not None and el.tag == q(NS_CLIENT, "message") and el.get("id") == "blk1":
            err = el
    if err is None or err.get("type") != "error":
        print("error: none", flush=True)
    else:
        e = err.find(q(NS_CLIENT, "error"))
        cond = next((x.tag.split("}")[1] for x in e
                     if x.tag.startswith("{urn:ietf:params:xml:ns:xmpp-stanzas}") and not x.tag.endswith("}text")), "?")
        mark = "yes" if e.find(q("urn:xmpp:blocking:errors", "blocked")) is not None else "no"
        print("error: %s blocked=%s" % (cond, mark), flush=True)
    one.s.write("<presence to=%s id='blk2'/>" % quoteattr(who))
    perr, deadline = None, time.time() + 10
    while perr is None and time.time() < deadline:
        el = one.s.read(deadline - time.time())
        if el is not None and el.tag == q(NS_CLIENT, "presence") and el.get("id") == "blk2":
            perr = el
    e = perr.find(q(NS_CLIENT, "error")) if perr is not None else None
    print("presence error: %s" % ("none" if e is None else "blocked=%s" % (
        "yes" if e.find(q("urn:xmpp:blocking:errors", "blocked")) is not None else "no")), flush=True)
    two.drain(2)
    carbon = any(el.tag == q(NS_CLIENT, "message") and el.find(q(NS_CARBONS, "sent")) is not None
                 for el in two.events)
    print("carbon: %s" % ("yes" if carbon else "no"), flush=True)
    one.events.clear()
    r = one.ask("<query xmlns='%s' queryid='blk'><x xmlns='jabber:x:data' type='submit'>"
                "<field var='FORM_TYPE' type='hidden'><value>%s</value></field>"
                "<field var='with'><value>%s</value></field></x></query>" % (NS_MAM, NS_MAM, escape(who)),
                "set", jid.split("/")[0])
    n = sum(1 for el in one.events if el.find(q(NS_MAM, "result")) is not None)
    print("archived: %d" % n if outcome(r) == "result" else "mam: " + outcome(r), flush=True)
    one.ask("<unblock xmlns='urn:xmpp:blocking'><item jid=%s/></unblock>" % quoteattr(who), "set",
            jid.split("/")[0])
    one.s.close()
    two.s.close()


class WebSocket:
    """A client WebSocket (RFC 6455) speaking RFC 7395's framing: one XML
    element per text message."""

    def __init__(self, host, port, path, domain):
        ctx = ssl.create_default_context()
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
        self.sock = ctx.wrap_socket(socket.create_connection((host, port), timeout=30), server_hostname=domain)
        key = base64.b64encode(os.urandom(16)).decode()
        self.sock.sendall(("GET /%s HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                           "Sec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\n"
                           "Sec-WebSocket-Protocol: xmpp\r\n\r\n" % (path.lstrip("/"), domain, key)).encode())
        head = b""
        while b"\r\n\r\n" not in head:
            data = self.sock.recv(1)
            if not data:
                raise EOFError("closed during the handshake")
            head += data
        if b" 101 " not in head.split(b"\r\n", 1)[0]:
            raise RuntimeError("WebSocket refused: %r" % head.split(b"\r\n", 1)[0])

    def send(self, text):
        payload = text.encode()
        mask = os.urandom(4)
        n = len(payload)
        head = bytes([0x81]) + (bytes([0x80 | n]) if n < 126 else bytes([0x80 | 126]) + n.to_bytes(2, "big"))
        self.sock.sendall(head + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(payload)))

    def exactly(self, n):
        data = b""
        while len(data) < n:
            chunk = self.sock.recv(n - len(data))
            if not chunk:
                raise EOFError("WebSocket closed")
            data += chunk
        return data

    def recv(self):
        """The next text message as an element (pings answered)."""
        while True:
            b0, b1 = self.exactly(2)
            n = b1 & 0x7f
            if n == 126:
                n = int.from_bytes(self.exactly(2), "big")
            elif n == 127:
                n = int.from_bytes(self.exactly(8), "big")
            payload = self.exactly(n)
            op = b0 & 0x0f
            if op == 0x9:
                self.sock.sendall(bytes([0x8a, 0x80]) + os.urandom(4))
            elif op == 0x8:
                raise EOFError("WebSocket closed by the server")
            elif op == 0x1:
                return ET.fromstring(payload.decode())


def wsscram(host, port, path, jid, password, flag):
    user, domain = jid.split("@", 1)
    ws = WebSocket(host, port, path, domain)
    framing = "urn:ietf:params:xml:ns:xmpp-framing"
    sasl = "urn:ietf:params:xml:ns:xmpp-sasl"
    ws.send("<open xmlns='%s' to=%s version='1.0'/>" % (framing, quoteattr(domain)))
    while True:
        el = ws.recv()
        if el.tag == "{http://etherx.jabber.org/streams}features":
            break
    gs2 = "%s,," % flag
    scram = Scram(user, password)
    scram.first = gs2 + scram.bare
    ws.send("<auth xmlns='%s' mechanism='SCRAM-SHA-256'>%s</auth>" % (sasl, b64(scram.first)))
    while True:
        el = ws.recv()
        if el.tag == q(sasl, "challenge"):
            # Scram.final binds "n,,"; the proof covers c=, so over this gs2 header
            server_first = base64.b64decode(el.text or "").decode()
            attrs = dict(kv.split("=", 1) for kv in server_first.split(","))
            salted = hashlib.pbkdf2_hmac("sha256", password.encode(), base64.b64decode(attrs["s"]), int(attrs["i"]))
            client_key = hmac.new(salted, b"Client Key", hashlib.sha256).digest()
            stored_key = hashlib.sha256(client_key).digest()
            without_proof = "c=%s,r=%s" % (base64.b64encode(gs2.encode()).decode(), attrs["r"])
            auth_message = ",".join([scram.bare, server_first, without_proof]).encode()
            signature = hmac.new(stored_key, auth_message, hashlib.sha256).digest()
            final = without_proof + ",p=" + base64.b64encode(bytes(a ^ b for a, b in zip(client_key, signature))).decode()
            ws.send("<response xmlns='%s'>%s</response>" % (sasl, b64(final)))
        elif el.tag == q(sasl, "success"):
            print("wsscram %s: success" % flag, flush=True)
            return
        elif el.tag == q(sasl, "failure"):
            cond = " ".join(c.tag.split("}")[1] for c in el if not c.tag.endswith("}text"))
            print("wsscram %s: failure %s %s" % (flag, cond, el.findtext(q(sasl, "text")) or ""), flush=True)
            return


def recv(host, port, jid, password, seconds):
    c = Session(host, port, jid, password)
    c.s.write("<presence/>")
    c.drain(seconds)
    for el in c.events:
        if el.tag == q(NS_CLIENT, "message") and el.find(q(NS_CLIENT, "body")) is not None:
            print("message %s %s" % (el.get("from"), message_line(el)), flush=True)
    c.events.clear()
    r = c.ask("<query xmlns='%s' queryid='catchup'/>" % NS_MAM, "set", jid.split("/")[0])
    for el in c.events:
        res = el.find(q(NS_MAM, "result"))
        if res is not None and res.get("queryid") == "catchup":
            m = res.find(q(NS_FORWARD, "forwarded")).find(q(NS_CLIENT, "message"))
            if m.find(q(NS_CLIENT, "body")) is not None:
                print("archived %s %s" % (m.get("from"), message_line(m)), flush=True)
    print("done" if outcome(r) == "result" else "mam: " + outcome(r), flush=True)
    c.s.close()


def idle(host, port, jid, password, mode, seconds):
    """A client that logs in, sends its presence and then idles: `answer`
    answers the server's pings (and, with stream management, its <r/>);
    `mute` and `mute-sm` (stream management with resumption, max 30 s) stop
    reading after three seconds and hold the connection open, as a
    connection whose other end is gone does."""
    sm = mode == "mute-sm"
    enable = "<enable xmlns='%s' resume='true' max='30'/>" % NS_SM if sm else ""
    s, ok = sasl2_password(host, port, jid, password, str(uuid.uuid4()), bind_extra=enable)
    if sm:
        en = ok.find(".//" + q(NS_SM, "enabled"))
        print("sm: %s" % ("enabled max=%s" % en.get("max") if en is not None and en.get("resume") in ("true", "1")
                          else "not enabled"), flush=True)
    s.write("<presence/>")
    print("present %d" % int(time.time()), flush=True)
    h = 0

    def answer(until):
        nonlocal h
        while True:
            left = until - time.time()
            if left <= 0:
                return
            el = s.read(left)
            if el is None:
                continue
            if el.tag in (q(NS_CLIENT, "message"), q(NS_CLIENT, "presence"), q(NS_CLIENT, "iq")):
                h += 1
            if el.tag == q(NS_SM, "r"):
                s.write("<a xmlns='%s' h='%d'/>" % (NS_SM, h))
            elif el.tag == q(NS_CLIENT, "iq") and el.get("type") == "get" and el.find(q(NS_PING, "ping")) is not None:
                s.write("<iq type='result' id=%s to=%s/>" % (quoteattr(el.get("id")), quoteattr(el.get("from"))))
                print("pinged %d" % int(time.time()), flush=True)

    if mode == "answer":
        answer(time.time() + float(seconds))
        print("open", flush=True)
        s.close()
        return
    answer(time.time() + 3)
    print("mute", flush=True)
    time.sleep(float(seconds))
    try:
        while s.read(2) is not None:
            pass
        print("open", flush=True)
    except (EOFError, OSError):
        print("closed by the server", flush=True)


def phone(host, port, jid, password, push_jid, node, mode, seconds, *fields):
    """See `phone` above: a push-enabled session whose other end goes quiet."""
    sm = mode != "nosm"
    enable = "<enable xmlns='%s' resume='true' max='300'/>" % NS_SM if sm else ""
    s, ok = sasl2_password(host, port, jid, password, str(uuid.uuid4()), bind_extra=enable)
    if sm:
        en = ok.find(".//" + q(NS_SM, "enabled"))
        print("sm: %s" % ("enabled" if en is not None and en.get("resume") in ("true", "1") else "not enabled"), flush=True)
    h = 0

    def handle(el):     # count a stanza, answer an <r/>; the element back
        nonlocal h
        if el.tag in (q(NS_CLIENT, "message"), q(NS_CLIENT, "presence"), q(NS_CLIENT, "iq")):
            h += 1
        if el.tag == q(NS_SM, "r"):
            s.write("<a xmlns='%s' h='%d'/>" % (NS_SM, h))
        return el

    form = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(k), escape(v))
                   for k, v in (f.split("=", 1) for f in fields))
    s.write("<iq type='get' id='push'><ping xmlns='urn:xmpp:ping'/></iq>" if mode == "noenable" else
            "<iq type='set' id='push'><enable xmlns='urn:xmpp:push:0' jid=%s node=%s>"
            "<x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'>"
            "<value>http://jabber.org/protocol/pubsub#publish-options</value></field>%s</x></enable></iq>"
            % (quoteattr(push_jid), quoteattr(node), form))
    while True:
        el = s.read()
        if el is None:
            raise RuntimeError("no answer to the push enable")
        handle(el)
        if el.tag == q(NS_CLIENT, "iq") and el.get("id") == "push":
            print("push: %s" % outcome(el), flush=True)
            break
    s.write("<presence/>")
    if mode == "csi":
        s.write("<inactive xmlns='urn:xmpp:csi:0'/>")
    until = time.time() + 3
    while time.time() < until:
        el = s.read(max(0.1, until - time.time()))
        if el is not None:
            handle(el)
    if sm:
        s.write("<a xmlns='%s' h='%d'/>" % (NS_SM, h))
    print("mute %d" % int(time.time()), flush=True)
    if mode == "healthy":
        until = time.time() + float(seconds)
        while time.time() < until:
            el = s.read(max(0.1, until - time.time()))
            if el is not None:
                handle(el)
                if el.tag == q(NS_CLIENT, "message"):
                    print("message %d" % int(time.time()), flush=True)
    else:
        time.sleep(float(seconds))
    print("done", flush=True)


NS_CAM = "urn:xmpp:cam:0"
NS_CAM_TACKY = "https://ns.another.im/client-access/0"


def cam(host, port, jid, password, other, other_password):
    bare = jid
    agents = {d: str(uuid.uuid4()) for d in ("phone", "tablet", "desk", "laptop")}
    tokens = {}

    def login(device, **kw):
        s, ok = sasl2_password(host, port, jid, password, agents[device], device=device, **kw)
        t = ok.find(q(NS_FAST, "token"))
        if t is not None:
            tokens[device] = t.get("token")
        return s, ok

    def token_login(device):
        try:
            s, _ = sasl2_token(host, port, jid, tokens[device], agents[device], device=device)
            s.close()
            return "accepted"
        except Refused as e:
            return "refused %s" % e

    phone, ok = login("phone", want_token=True, bind_extra="<enable xmlns='%s' resume='true'/>" % NS_SM)
    enabled = ok.find(".//" + q(NS_SM, "enabled"))
    previd = enabled.get("id") if enabled is not None else ""
    # the connection lost, no </stream>: the session waits for resumption
    phone.sock.shutdown(socket.SHUT_RDWR)
    phone.sock.close()
    tablet, _ = login("tablet", want_token=True)
    tablet.close()
    desk, _ = login("desk")
    desk.write("<presence/>")
    laptop, _ = login("laptop", want_token=True)
    laptop.write("<presence/>")
    # An apush registration (apushCalls): mod_apush refuses any other enable
    # at this server's own push service.
    push = ask(laptop, "<enable xmlns='urn:xmpp:push:0' jid='push.%s' node='laptop-node'>"
               "<x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'>"
               "<value>http://jabber.org/protocol/pubsub#publish-options</value></field>"
               "<field var='apushCalls'><value>also</value></field></x></enable>" % jid.split("@")[1],
               "push", "set")
    if outcome(push) != "result":
        raise RuntimeError("push enable: %s" % outcome(push))
    time.sleep(2)

    info = ask(laptop, "<query xmlns='http://jabber.org/protocol/disco#info'/>", "disco", to=bare)
    feats = [f.get("var") for f in info.iter("{http://jabber.org/protocol/disco#info}feature")]
    print("disco: %s" % ("yes" if NS_CAM in feats else "no"), flush=True)

    n = [0]

    def listing():
        n[0] += 1
        r = ask(laptop, "<list xmlns='%s'/>" % NS_CAM, "l%d" % n[0])
        if r.get("type") != "result":
            print("list: %s" % outcome(r), flush=True)
            return {}
        clients = list(r.iter(q(NS_CAM, "client")))
        print("list: %d" % len(clients), flush=True)
        ids = {}
        for c in clients:
            device = c.findtext("%s/%s" % (q(NS_CAM, "user-agent"), q(NS_CAM, "device"))) or "-"
            sessions = c.findall(q(NS_CAM_TACKY, "session"))
            auth = [a.tag.split("}")[1] for a in c.find(q(NS_CAM, "auth"))]
            print("client %s type=%s connected=%s auth=%s permission=%s state=%s ip=%s push=%d resource=%s"
                  % (device, c.get("type"), c.get("connected"), ",".join(auth) or "-",
                     c.find(q(NS_CAM, "permission")).get("status"),
                     ",".join(x.get("state") for x in sessions) or "-",
                     "yes" if any(x.get("ip") for x in sessions) else "no",
                     len(c.findall(q(NS_CAM_TACKY, "push"))),
                     "yes" if any(x.get("resource") for x in sessions) else "no"), flush=True)
            ids.setdefault(device, c.get("id"))
        return ids

    def revoke(name, id_):
        n[0] += 1
        r = ask(laptop, "<revoke xmlns='%s' id=%s/>" % (NS_CAM, quoteattr(id_)), "r%d" % n[0], "set")
        print("revoke %s: %s" % (name, outcome(r)), flush=True)

    ids = listing()
    revoke("phone", ids.get("phone", "none"))
    time.sleep(1)
    print("phone token: %s" % token_login("phone"), flush=True)
    try:
        s, ok = sasl2_password(host, port, jid, password, agents["phone"], device="phone",
                               inline="<resume xmlns='%s' previd=%s h='0'/>" % (NS_SM, quoteattr(previd)))
        state = ("resumed" if ok.find(".//" + q(NS_SM, "resumed")) is not None else
                 "failed" if ok.find(".//" + q(NS_SM, "failed")) is not None else "none")
        s.close()
    except Refused as e:
        state = "refused %s" % e
    print("phone resume: %s" % state, flush=True)
    revoke("tablet", ids.get("tablet", "none"))
    print("tablet token: %s" % token_login("tablet"), flush=True)
    revoke("desk", ids.get("desk", "none"))
    end = "open"
    try:
        while True:
            el = desk.read(5)
            if el is None:
                break
            if el.tag == "{http://etherx.jabber.org/streams}error":
                end = "stream error " + " ".join(c.tag.split("}")[1] for c in el if not c.tag.endswith("}text"))
                break
    except EOFError:
        end = "closed"
    print("desk: %s" % end, flush=True)
    revoke("unknown", "cnothing")
    time.sleep(1)
    listing()

    o, _ = sasl2_password(host, port, other, other_password, str(uuid.uuid4()))
    print("other list: %s" % outcome(ask(o, "<list xmlns='%s'/>" % NS_CAM, "o1", to=bare)), flush=True)
    print("other revoke: %s" % outcome(ask(o, "<revoke xmlns='%s' id=%s/>" % (NS_CAM, quoteattr(ids.get("laptop", "x"))),
                                         "o2", "set", to=bare)), flush=True)
    o.close()
    laptop.close()
    print("laptop token: %s" % token_login("laptop"), flush=True)

NS_REGISTER = "jabber:iq:register"
NS_XDATA = "jabber:x:data"
NS_PARS = "urn:xmpp:pars:0"


def register(host, port, domain, user, password, token=None):
    s = Stream(host, port, domain)
    s.expect("{http://etherx.jabber.org/streams}features")
    if token:
        r = ask(s, "<preauth xmlns='%s' token=%s/>" % (NS_PARS, quoteattr(token)), "pa", "set")
        if r.get("type") != "result":
            print("register %s: preauth %s" % (user, outcome(r)), flush=True)
            return
    got = ask(s, "<query xmlns='%s'/>" % NS_REGISTER, "r1")
    form = got.find(".//" + q(NS_XDATA, "x"))
    if form is None and got.find(".//" + q(NS_REGISTER, "username")) is not None:
        # the plain form (an invitation's: no proof of work)
        r = ask(s, "<query xmlns='%s'><username>%s</username><password>%s</password></query>"
                % (NS_REGISTER, escape(user), escape(password)), "r2", "set")
        line = outcome(r)
        if r.get("type") == "error":
            text = r.find(".//{urn:ietf:params:xml:ns:xmpp-stanzas}text")
            line += " " + (text.text if text is not None else "")
        print("register %s: %s" % (user, line), flush=True)
        s.close()
        return
    fields = []
    for f in form.findall(q(NS_XDATA, "field")):
        var = f.get("var")
        if var is None:
            continue
        if var == "username":
            values = [user]
        elif var == "password":
            values = [password]
        elif var == "SHA-256":
            label, n = f.get("label"), 0
            while not hashlib.sha256(("%s%d" % (domain, n)).encode()).hexdigest().endswith(label):
                n += 1
            values = ["%s%d" % (domain, n)]
        else:
            values = [v.text or "" for v in f.findall(q(NS_XDATA, "value"))]
        fields.append("<field var=%s>%s</field>" % (quoteattr(var), "".join("<value>%s</value>" % escape(v) for v in values)))
    r = ask(s, "<query xmlns='%s'><x xmlns='%s' type='submit'>%s</x></query>" % (NS_REGISTER, NS_XDATA, "".join(fields)),
            "r2", "set")
    line = outcome(r)
    if r.get("type") == "error":
        text = r.find(".//{urn:ietf:params:xml:ns:xmpp-stanzas}text")
        line += " " + (text.text if text is not None else "")
    print("register %s: %s" % (user, line), flush=True)
    s.close()


def invitereg(host, port, domain, user, password, token):
    """An invitation's in-band registration as Conversations 2.21.5 makes it
    (XmppConnection.register, RegistrationManager): with the stream feature
    <register xmlns='urn:xmpp:ibr-token:0'/>, the token in a <preauth/> set
    (item-not-found: an invalid token; another error is ignored), then the
    register get. Its answer with <username/> and <password/> is a plain
    registration, set with those two; a data form of FORM_TYPE
    jabber:iq:register or urn:xmpp:captcha without an `ocr` field is the
    client's dead end ("Missing OCR form field"). Token "-": none sent."""
    s = Stream(host, port, domain)
    features = s.expect("{http://etherx.jabber.org/streams}features")
    ibr = features.find(q("http://jabber.org/features/iq-register", "register")) is not None
    ibr_token = features.find(q("urn:xmpp:ibr-token:0", "register")) is not None
    print("features: register=%s ibr-token=%s" % ("yes" if ibr else "no", "yes" if ibr_token else "no"), flush=True)
    if token != "-" and ibr_token:
        r = ask(s, "<preauth xmlns='%s' token=%s/>" % (NS_PARS, quoteattr(token)), "pa", "set", domain)
        print("preauth: %s" % outcome(r), flush=True)
        if r.get("type") == "error" and r.find(".//{urn:ietf:params:xml:ns:xmpp-stanzas}item-not-found") is not None:
            print("register %s: invalid token" % user, flush=True)
            s.close()
            return
    g = ask(s, "<query xmlns='%s'/>" % NS_REGISTER, "g1", "get", domain)
    query = g.find(q(NS_REGISTER, "query"))
    if g.get("type") != "result" or query is None:
        print("form: %s" % outcome(g), flush=True)
        s.close()
        return
    x = query.find(q(NS_XDATA, "x"))
    if query.find(q(NS_REGISTER, "username")) is not None and query.find(q(NS_REGISTER, "password")) is not None:
        print("form: plain%s" % (" username=" + query.findtext(q(NS_REGISTER, "username"))
                                 if query.findtext(q(NS_REGISTER, "username")) else ""), flush=True)
    elif x is not None:
        vars_ = [f.get("var") for f in x.findall(q(NS_XDATA, "field")) if f.get("var")]
        print("form: data form %s%s" % (",".join(vars_), "" if "ocr" in vars_ else " (Missing OCR form field)"),
              flush=True)
        s.close()
        return
    else:
        print("form: other", flush=True)
        s.close()
        return
    r = ask(s, "<query xmlns='%s'><username>%s</username><password>%s</password></query>"
            % (NS_REGISTER, escape(user), escape(password)), "r1", "set", domain)
    line = outcome(r)
    if r.get("type") == "error":
        text = r.find(".//{urn:ietf:params:xml:ns:xmpp-stanzas}text")
        line += " " + (text.text if text is not None else "")
    print("register %s: %s" % (user, line.rstrip()), flush=True)
    s.close()


def unregister(host, port, jid, password):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    print("remove: %s" % outcome(ask(s, "<query xmlns='%s'><remove/></query>" % NS_REGISTER, "rm", "set",
                                     jid.split("@", 1)[1])), flush=True)
    s.close()


# The foreign servers: SASL PLAIN over direct TLS and a resource bind.
NS_STREAMS = "http://etherx.jabber.org/streams"
NS_SASL = "urn:ietf:params:xml:ns:xmpp-sasl"
NS_BIND = "urn:ietf:params:xml:ns:xmpp-bind"
NS_COMMANDS = "http://jabber.org/protocol/commands"
NS_PUSH = "urn:xmpp:push:0"


def legacy_login(host, port, jid, password):
    """A stream on HOST:PORT (direct TLS) logged in as JID with SASL PLAIN,
    a resource bound."""
    user, domain = jid.split("@", 1)
    s = Stream(host, port, domain)
    s.expect(q(NS_STREAMS, "features"))
    s.write("<auth xmlns='%s' mechanism='PLAIN'>%s</auth>" % (NS_SASL, b64("\0%s\0%s" % (user, password))))
    el = s.read()
    if el is None or el.tag != q(NS_SASL, "success"):
        s.close()
        raise Refused("SASL: %s" % (None if el is None else ET.tostring(el).decode()))
    s.open()
    s.expect(q(NS_STREAMS, "features"))
    bound = ask(s, "<bind xmlns='%s'><resource>test-%s</resource></bind>" % (NS_BIND, uuid.uuid4().hex[:8]),
                "bind", "set")
    if outcome(bound) != "result":
        raise RuntimeError("bind: %s" % outcome(bound))
    return s


def form_fields(x):
    """[(var, [values])] of a data form."""
    return [(f.get("var"), [v.text or "" for v in f.iter("{jabber:x:data}value")])
            for f in x.iter("{jabber:x:data}field")]


def pubreg(host, port, jid, password, push_jid, *answers):
    s = legacy_login(host, port, jid, password)
    node = "https://ns.another.im/push/register/0"
    first = ask(s, "<command xmlns='%s' node='%s' action='execute'/>" % (NS_COMMANDS, node), "reg1", "set", push_jid)
    if outcome(first) != "result":
        print("register: %s" % outcome(first), flush=True)
        s.close()
        return
    cmd = first.find(q(NS_COMMANDS, "command"))
    if cmd.get("status") != "completed":
        form = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(k), escape(v))
                       for k, v in (a.split("=", 1) for a in answers))
        answer = ask(s, "<command xmlns='%s' node='%s' sessionid=%s action='complete'>"
                     "<x xmlns='jabber:x:data' type='submit'>%s</x></command>"
                     % (NS_COMMANDS, node, quoteattr(cmd.get("sessionid", "")), form), "reg2", "set", push_jid)
        if outcome(answer) != "result":
            print("register: %s" % outcome(answer), flush=True)
            s.close()
            return
        cmd = answer.find(q(NS_COMMANDS, "command"))
    print("register: %s" % cmd.get("status"), flush=True)
    x = cmd.find("{jabber:x:data}x")
    for var, values in (form_fields(x) if x is not None else []):
        if var != "FORM_TYPE":
            print("%s: %s" % (var, "|".join(values)), flush=True)
    for note in cmd.iter(q(NS_COMMANDS, "note")):
        print("note %s: %s" % (note.get("type", "info"), note.text or ""), flush=True)
    s.close()


def fenable(host, port, jid, password, push_jid, node, mode, *fields):
    s = legacy_login(host, port, jid, password)
    h = 0
    if mode == "hibernate":
        s.write("<enable xmlns='%s' resume='true'/>" % NS_SM)
        while True:
            el = s.read()
            if el is None or el.tag == q(NS_SM, "failed"):
                raise RuntimeError("stream management not enabled")
            if el.tag == q(NS_SM, "enabled"):
                break
    form = "".join("<field var=%s><value>%s</value></field>" % (quoteattr(k), escape(v))
                   for k, v in (f.split("=", 1) for f in fields))
    s.write("<iq type='set' id='push'><enable xmlns='%s' jid=%s node=%s>"
            "<x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'>"
            "<value>http://jabber.org/protocol/pubsub#publish-options</value></field>%s</x></enable></iq>"
            % (NS_PUSH, quoteattr(push_jid), quoteattr(node), form))
    while True:
        el = s.read()
        if el is None:
            raise RuntimeError("no answer to the push enable")
        if el.tag in (q(NS_CLIENT, "message"), q(NS_CLIENT, "presence"), q(NS_CLIENT, "iq")):
            h += 1
        if el.tag == q(NS_SM, "r"):
            s.write("<a xmlns='%s' h='%d'/>" % (NS_SM, h))
        if el.tag == q(NS_CLIENT, "iq") and el.get("id") == "push":
            print("push: %s" % outcome(el), flush=True)
            break
    s.write("<presence/>")
    time.sleep(1)
    if mode == "hibernate":
        s.write("<a xmlns='%s' h='%d'/>" % (NS_SM, h))
        time.sleep(0.5)
        s.sock.close()      # no </stream>: the session waits to be resumed
    else:
        s.close()
    print("left", flush=True)


def fsend(host, port, jid, password, to, *kinds_):
    s = legacy_login(host, port, jid, password)
    s.write("<presence/>")
    for kind in kinds_:
        id_ = quoteattr("f%d" % time.time_ns())
        inner = {"message": "<body>hello from %s</body><request xmlns='urn:xmpp:receipts'/>" % escape(jid),
                 "receipt": "<received xmlns='urn:xmpp:receipts' id='m1'/>",
                 "chatstate": "<composing xmlns='http://jabber.org/protocol/chatstates'/>"}[kind]
        s.write("<message to=%s type='chat' id=%s>%s</message>" % (quoteattr(to), id_, inner))
    time.sleep(1)
    s.close()
    print("sent", flush=True)


NS_PUBSUB = "http://jabber.org/protocol/pubsub"
NS_UPLOAD = "urn:xmpp:http:upload:0"
NS_STANZAS = "urn:ietf:params:xml:ns:xmpp-stanzas"


def condition(iq):
    """`result`, or `error <condition> <type>`."""
    if iq.get("type") == "result":
        return "result"
    err = next(c for c in iq if c.tag.endswith("}error"))
    conds = [c.tag.split("}")[1] for c in err if c.tag.startswith("{%s}" % NS_STANZAS) and not c.tag.endswith("}text")]
    return "error %s %s" % (" ".join(conds), err.get("type"))


def publish_item(s, node, item_id, size, id_, max_items="max"):
    """A publish of SIZE bytes of payload (as serialised) into NODE, asking
    pubsub#max_items MAX_ITEMS."""
    head = "<data xmlns='urn:test:quota'>"
    tail = "</data>"
    payload = head + "A" * (size - len(head) - len(tail)) + tail
    opts = ("<publish-options><x xmlns='jabber:x:data' type='submit'>"
            "<field var='FORM_TYPE' type='hidden'><value>http://jabber.org/protocol/pubsub#publish-options</value></field>"
            "<field var='pubsub#max_items'><value>%s</value></field></x></publish-options>" % max_items)
    return ask(s, "<pubsub xmlns='%s'><publish node=%s><item id=%s>%s</item></publish>%s</pubsub>"
               % (NS_PUBSUB, quoteattr(node), quoteattr(item_id), payload, opts), id_, "set")


def pepquota(host, port, jid, password, limit=10485760):
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    node, size, n = "urn:test:quota", 200000, 0
    say = lambda what, iq: print("%s: %s" % (what, condition(iq)), flush=True)
    while n <= 100:
        r = publish_item(s, node, "i%d" % n, size, "p%d" % n)
        if condition(r) != "result":
            break
        n += 1
    print("accepted: %d of %d bytes" % (n, size), flush=True)
    say("the next", r)
    say("filled to the limit", publish_item(s, node, "fill", limit - n * size, "f1"))
    say("one item more", publish_item(s, node, "over", 40, "f2"))
    for i in (0, n - 1):
        got = ask(s, "<pubsub xmlns='%s'><items node=%s><item id='i%d'/></items></pubsub>" % (NS_PUBSUB, quoteattr(node), i),
                  "g%d" % i)
        items = list(got.iter("{%s}item" % NS_PUBSUB))
        data = items[0].find("{urn:test:quota}data") if items else None
        print("item i%d readable: %s" % (i, "yes" if data is not None and len(data.text) > 0 else condition(got)), flush=True)
    say("a replace with one byte more", publish_item(s, node, "i0", size + 1, "r1"))
    say("a replace with less", publish_item(s, node, "i0", size - 100, "r2"))
    say("back to the limit", publish_item(s, node, "i0", size, "r3"))
    say("retract", ask(s, "<pubsub xmlns='%s'><retract node=%s><item id='i1'/></retract></pubsub>"
                       % (NS_PUBSUB, quoteattr(node)), "x1", "set"))
    say("a new item in its room", publish_item(s, node, "j1", size, "n1"))
    say("and one more", publish_item(s, node, "j2", size, "n2"))
    # a node of one item (the avatar's way): a new id evicts the old
    say("retract for room", ask(s, "<pubsub xmlns='%s'><retract node=%s><item id='j1'/></retract></pubsub>"
                                % (NS_PUBSUB, quoteattr(node)), "x2", "set"))
    av = "urn:test:quota:one"
    say("one-item node, first", publish_item(s, av, "a1", 150000, "o1", "1"))
    say("one-item node, a new id in its place", publish_item(s, av, "a2", 150000, "o2", "1"))
    say("one-item node, a bigger one", publish_item(s, av, "a3", 200001, "o3", "1"))
    s.close()


def upload(host, port, jid, password, service, *bases):
    import urllib.request, urllib.error, urllib.parse
    s, _ = sasl2_password(host, port, jid, password, str(uuid.uuid4()))
    data = os.urandom(4096)
    r = ask(s, "<request xmlns='%s' filename='a file.bin' size='%d' content-type='application/octet-stream'/>"
            % (NS_UPLOAD, len(data)), "u1", "get", service)
    s.close()
    sl = r.find("{%s}slot" % NS_UPLOAD)
    if sl is None:
        print("slot: %s" % condition(r), flush=True)
        return
    put, get = sl.find("{%s}put" % NS_UPLOAD).get("url"), sl.find("{%s}get" % NS_UPLOAD).get("url")
    print("put %s" % put, flush=True)
    print("get %s" % get, flush=True)
    ctx = ssl.create_default_context()
    ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE

    def call(method, base, url, body=None):
        u = urllib.parse.urlsplit(url)
        req = urllib.request.Request(base.rstrip("/") + u.path + ("?" + u.query if u.query else ""),
                                     data=body, method=method)
        # the URL's own host, as the TLS proxy passes it: mod_http_upload
        # finds the slot's service by the Host header and the path
        req.add_header("Host", u.netloc)
        if body is not None:
            req.add_header("Content-Type", "application/octet-stream")
        try:
            with urllib.request.urlopen(req, timeout=30, context=ctx) as a:
                return a.status, a.read(), a.headers
        except urllib.error.HTTPError as e:
            return e.code, b"", e.headers

    print("put wrong size: %d" % call("PUT", bases[0], put, data + b"x")[0], flush=True)
    print("put: %d" % call("PUT", bases[0], put, data)[0], flush=True)
    for base in bases:
        st, body, _ = call("GET", base, get)
        print("get through %s: %d %s" % (base, st, "same" if body == data else "different"), flush=True)
    _, _, h = call("OPTIONS", bases[0], put)
    print("cors: %s" % (h.get("Access-Control-Allow-Origin") if h else None), flush=True)


NS_CAPS = "http://jabber.org/protocol/caps"
NS_PUBSUB_EVENT = "http://jabber.org/protocol/pubsub#event"


def peplast(host, port, domain):
    pw = lambda u: "secret-" + u
    node, open_node = "urn:test:pep", "urn:test:pep:open"
    feats = sorted([NS_DISCO_INFO, node + "+notify"])
    ident = ("client", "pc", "", "peplast")
    ver = base64.b64encode(hashlib.sha1(("%s/%s/%s/%s<" % ident + "".join(f + "<" for f in feats)).encode())
                           .digest()).decode()
    caps_node = "https://test.example/peplast"
    caps = "<c xmlns='%s' hash='sha-1' node='%s' ver='%s'/>" % (NS_CAPS, caps_node, ver)

    def pump(st, seconds, want=None):
        """Answers disco#info for the caps; returns the first message with
        items of node WANT (or None after SECONDS)."""
        deadline = time.time() + seconds
        while time.time() < deadline:
            el = st.read(max(0.1, deadline - time.time()))
            if el is None:
                continue
            if el.tag == q(NS_CLIENT, "iq") and el.get("type") == "get" \
                    and el.find(q(NS_DISCO_INFO, "query")) is not None:
                qn = el.find(q(NS_DISCO_INFO, "query")).get("node", "")
                st.write("<iq type='result' id=%s to=%s><query xmlns='%s' node=%s>"
                         "<identity category='%s' type='%s' name='%s'/>%s</query></iq>"
                         % (quoteattr(el.get("id", "")), quoteattr(el.get("from", "")), NS_DISCO_INFO,
                            quoteattr(qn), ident[0], ident[1], ident[3],
                            "".join("<feature var=%s/>" % quoteattr(f) for f in feats)))
            elif el.tag == q(NS_CLIENT, "message") and want:
                items = el.find("{%s}event/{%s}items" % (NS_PUBSUB_EVENT, NS_PUBSUB_EVENT))
                if items is not None and items.get("node") == want:
                    return el
        return None

    say = lambda what, iq: print("%s: %s" % (what, condition(iq)), flush=True)
    dora, _ = sasl2_password(host, port, "dora@" + domain, pw("dora"), str(uuid.uuid4()))
    dora.write("<presence/>")
    say("dora publishes", ask(dora, "<pubsub xmlns='%s'><publish node='%s'><item id='current'>"
                                    "<x xmlns='%s'>dora-1</x></item></publish></pubsub>" % (NS_PUBSUB, node, node),
                              "d1", "set"))
    say("dora publishes to an open node", ask(dora, (
        "<pubsub xmlns='%s'><publish node='%s'><item id='current'><x xmlns='%s'>open-1</x></item></publish>"
        "<publish-options><x xmlns='jabber:x:data' type='submit'>"
        "<field var='FORM_TYPE' type='hidden'><value>http://jabber.org/protocol/pubsub#publish-options</value></field>"
        "<field var='pubsub#access_model'><value>open</value></field></x></publish-options></pubsub>")
        % (NS_PUBSUB, open_node, open_node), "d2", "set"))
    # eli once, so that the server knows her caps' features
    eli, _ = sasl2_password(host, port, "eli@" + domain, pw("eli"), str(uuid.uuid4()))
    eli.write("<presence>%s</presence>" % caps)
    pump(eli, 3)
    eli.close()
    time.sleep(1)
    # and again: dora's last item, as eli comes online
    eli, _ = sasl2_password(host, port, "eli@" + domain, pw("eli"), str(uuid.uuid4()))
    eli.write("<presence>%s</presence>" % caps)
    got = pump(eli, 8, node)
    print("eli gets dora's last item as she comes online: %s" % (
        "yes from %s" % got.get("from") if got is not None else "no"), flush=True)
    eli.close()
    # fay: an explicit subscription, no roster
    fay, _ = sasl2_password(host, port, "fay@" + domain, pw("fay"), str(uuid.uuid4()))
    say("fay subscribes to dora's open node", ask(fay, "<pubsub xmlns='%s'><subscribe node='%s' jid='fay@%s'/></pubsub>"
                                                  % (NS_PUBSUB, open_node, domain), "f1", "set", "dora@" + domain))
    fay.close()
    time.sleep(1)
    fay, _ = sasl2_password(host, port, "fay@" + domain, pw("fay"), str(uuid.uuid4()))
    fay.write("<presence/>")
    got = pump(fay, 8, open_node)
    print("fay gets the open node's last item as she comes online: %s" % (
        "yes from %s" % got.get("from") if got is not None else "no"), flush=True)
    fay.close()
    dora.close()


if __name__ == "__main__":
    cmd, args = sys.argv[1], sys.argv[2:]
    if cmd == "login" and len(args) == 5:
        login_steps(args[0], int(args[1]), *args[2:])
    elif cmd == "services" and len(args) == 4:
        services(args[0], int(args[1]), *args[2:])
    elif cmd == "send" and len(args) >= 6:
        send(args[0], int(args[1]), *args[2:])
    elif cmd == "pepquota" and len(args) == 4:
        pepquota(args[0], int(args[1]), *args[2:])
    elif cmd == "peplast" and len(args) == 3:
        peplast(args[0], int(args[1]), args[2])
    elif cmd == "upload" and len(args) >= 6:
        upload(args[0], int(args[1]), *args[2:])
    elif cmd == "raw" and len(args) >= 5:
        raw(args[0], int(args[1]), *args[2:])
    elif cmd == "kinds" and len(args) == 5:
        kinds(args[0], int(args[1]), *args[2:])
    elif cmd == "quiet" and len(args) == 6:
        quiet(args[0], int(args[1]), *args[2:])
    elif cmd == "room" and len(args) == 6:
        room(args[0], int(args[1]), *args[2:])
    elif cmd == "guest" and len(args) in (7, 8):
        guest(args[0], int(args[1]), *args[2:])
    elif cmd == "anon" and len(args) == 4 and args[3] in ("pow", "nopow", "wrong"):
        anon(args[0], int(args[1]), *args[2:])
    elif cmd == "anon2" and len(args) == 4 and args[3] in ("pow", "nopow", "wrong"):
        anon2(args[0], int(args[1]), *args[2:])
    elif cmd == "nouser2" and len(args) == 4:
        nouser2(args[0], int(args[1]), *args[2:])
    elif cmd == "sasl2offer" and len(args) == 3:
        sasl2offer(args[0], int(args[1]), args[2])
    elif cmd == "anonflood" and len(args) == 4:
        anonflood(args[0], int(args[1]), *args[2:])
    elif cmd == "register" and len(args) == 5:
        register(args[0], int(args[1]), *args[2:])
    elif cmd == "mucroom" and len(args) == 6:
        mucroom(args[0], int(args[1]), *args[2:])
    elif cmd == "muxroom" and len(args) == 6:
        muxroom(args[0], int(args[1]), *args[2:])
    elif cmd == "webroom" and len(args) in (7, 8):
        webroom(args[0], int(args[1]), *args[2:])
    elif cmd == "webregister" and len(args) == 5:
        webregister(args[0], int(args[1]), *args[2:])
    elif cmd == "websub" and len(args) == 6:
        websub(args[0], int(args[1]), *args[2:])
    elif cmd == "powroom" and len(args) in (7, 9):
        powroom(args[0], int(args[1]), *args[2:])
    elif cmd == "groupchat" and len(args) in (7, 8):
        groupchat(args[0], int(args[1]), *args[2:])
    elif cmd == "component" and len(args) in (4, 6):
        component(args[0], int(args[1]), *args[2:])
    elif cmd == "gateway" and len(args) == 6:
        gateway(args[0], int(args[1]), *args[2:])
    elif cmd == "privcomp" and len(args) == 5:
        privcomp(args[0], int(args[1]), *args[2:])
    elif cmd == "proxy65" and len(args) == 7:
        proxy65(args[0], int(args[1]), *args[2:])
    elif cmd == "people" and len(args) >= 6:
        people(args[0], int(args[1]), *args[2:])
    elif cmd == "call" and len(args) == 5:
        call(args[0], int(args[1]), *args[2:])
    elif cmd == "subscribe" and len(args) == 8:
        subscribe(args[0], int(args[1]), *args[2:])
    elif cmd == "block" and len(args) == 5:
        block(args[0], int(args[1]), *args[2:])
    elif cmd == "appserver" and len(args) == 5:
        appserver(args[0], int(args[1]), *args[2:])
    elif cmd == "push" and len(args) >= 8:
        push(args[0], int(args[1]), *args[2:])
    elif cmd == "schedule" and len(args) >= 5:
        schedule(args[0], int(args[1]), *args[2:])
    elif cmd == "register" and len(args) in (5, 6):
        register(args[0], int(args[1]), *args[2:])
    elif cmd == "invitereg" and len(args) == 6:
        invitereg(args[0], int(args[1]), *args[2:])
    elif cmd == "unregister" and len(args) == 4:
        unregister(args[0], int(args[1]), *args[2:])
    elif cmd == "cam" and len(args) == 6:
        cam(args[0], int(args[1]), *args[2:])
    elif cmd == "updist" and len(args) >= 7:
        updist(args[0], int(args[1]), *args[2:])
    elif cmd == "http" and len(args) in (2, 3):
        http_request(*args)
    elif cmd == "wsscram" and len(args) == 6:
        wsscram(args[0], int(args[1]), *args[2:])
    elif cmd == "blocked" and len(args) == 5:
        blocked(args[0], int(args[1]), *args[2:])
    elif cmd == "bounces" and len(args) == 7:
        bounces(args[0], int(args[1]), *args[2:])
    elif cmd == "recv" and len(args) == 5:
        recv(args[0], int(args[1]), *args[2:])
    elif cmd == "phone" and len(args) >= 8 and args[6] in ("sm", "csi", "nosm", "noenable", "healthy"):
        phone(args[0], int(args[1]), *args[2:])
    elif cmd == "idle" and len(args) == 6 and args[4] in ("answer", "mute", "mute-sm"):
        idle(args[0], int(args[1]), *args[2:])
    elif cmd == "pubreg" and len(args) >= 5:
        pubreg(args[0], int(args[1]), *args[2:])
    elif cmd == "fenable" and len(args) >= 7 and args[6] in ("offline", "hibernate"):
        fenable(args[0], int(args[1]), *args[2:])
    elif cmd == "fsend" and len(args) >= 6:
        fsend(args[0], int(args[1]), *args[2:])
    else:
        sys.exit(__doc__)
