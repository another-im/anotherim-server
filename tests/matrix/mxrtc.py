#!/usr/bin/env python3
"""The Matrix side of the rig's MatrixRTC block (tests/matrix/rtc.sh): one
device of a synapse.test user playing Element Call's part headlessly --
membership events (generation A, org.matrix.msc3401.call.member) and its
delayed leave (MSC4140) on Synapse, the ring (MSC4075), an OpenID token
and lk-jwt-service's /sfu/get for the LiveKit JWT, the call keys over Olm
to-device (io.element.call.encryption_keys, Element Call's per-participant
key mode), and the media itself with LiveKit's Python SDK (livekit.rtc,
LiveKit's libwebrtc underneath): a 440 Hz tone and a moving test pattern
published, everything subscribed decoded and counted, the frames encrypted
end to end with LiveKit's key provider (HKDF, key ring 256, as Element
Call keys it).

  mxrtc.py PROFILE STEP...

PROFILE is USER or USER@N as in mxdev.py (password `pw-USER`, N a second
device). The first step `up` starts the participant as a daemon of its own
(this script with --serve), registered or logged in, its nio store in
/tmp/mxrtc-PROFILE/; every later step, in this run or another, goes to the
daemon over a Unix socket and it prints one line per result. A daemon
syncs all the time, so it sees what arrives between steps. Steps are
`:`-separated, the last field may hold colons; a ROOM is a name an earlier
step gave (`dm`, `plaindm`, a `room` step's NAME, `invited`) or a room id.

  up | down | crash         start (or find) the daemon; leave politely and
                            stop; stop at once (no leave, no hang-up)
  whoami                    `whoami MXID DEVICE`
  dm:MXID | plaindm:MXID    an encrypted (or plain) direct chat, `dm`/`plaindm`
  room:NAME                 an encrypted room, named NAME
  invite:ROOM:MXID | accept:SECONDS (an invite joined, named `invited`)
  joined:ROOM:MXID:SECONDS  wait until MXID is joined to ROOM
  start:ROOM[:video|audio]  start a call: our membership (with a delayed
                            leave restarted every 5 s), the ring, the
                            token, the SFU, our media and keys
  join:ROOM[:video|audio]   join the room's call (no ring)
  leave:ROOM                our membership emptied, the delayed leave
                            cancelled, the SFU left
  ring:ROOM[:LIFETIME]      only the ring (m.rtc.notification) of our membership
  expect:ROOM:REGEX:SECONDS an event of ROOM, rendered as one line, matching
                            REGEX (the line, or `timeout REGEX`):
                            `member from=S state_key=K device=D focus=URL expires=E created=C id=ID`,
                            `leave from=S state_key=K id=ID` (empty content),
                            `ring from=S type=T notification_type=N intent=I relates=E id=ID`,
                            other types `TYPE from=S id=ID`
  flush:ROOM                forget the room's events not yet expected
  state:ROOM:TYPE           the room's current state events of TYPE from
                            Synapse: `state TYPE state_key=K from=S empty=0|1 id=ID`
  media:SECONDS:IDENTITYRE:N   wait until N decoded video frames came from a
                            participant whose identity matches: `media
                            from=ID video=V pattern=P audio=A tone=0|1
                            e2ee=STATE failures=F` (P: every tenth frame
                            checked, our own test pattern; tone: the 440 Hz)
  peers                     every remote participant's counters, as media
  e2ee                      `e2ee ID STATE failures=N` per participant
  keys                      the call keys taken (read as Element Call
                            0.29 reads them): `key from=S device=D index=I
                            room=R claimed=C via=media_key|keys v44=ok|bad
                            pad=0|1 alpha=std|url|either key=K` (v44: what
                            js-sdk v38..v44 make of the content), `clearkey
                            ...` for one that came in the clear, and
                            `refusedkey from=S device=D clear=0|1 reason=R`
                            for one Element Call would refuse
  focus:URL|default         our own focus (the JWT service we publish on),
                            else the homeserver's .well-known one; as
                            Element Call 0.28+ (multi_sfu) we publish there
                            and subscribe on every other member's focus
                            (one connection each, the keys on all)
  subs                      `sub room=R focus=URL state=S` per subscriber
                            connection
  camera:ROOM:on|off        our camera's track unpublished (off) or
                            published again: `camera on|off`
  screen:ROOM:on|off        a shared screen (a second moving pattern,
                            TrackSource SCREEN_SHARE) published or
                            unpublished: `screen on|off sid=SID`
  keyshape:current|v44      our key content from now on: Element Call
                            0.29.0's (default) or js-sdk v44's (keys alone)
  keyb64:std|unpadded|url   our next key's text: padded standard base64
                            (Element Call's, default), unpadded, URL-safe
  sentkeys                  `sentkey to=S device=D index=I` per key we sent
  ourkey                    `ourkey index=I key=B64`, the key we encrypt with
  forge:ROOM:STATE_KEY      a membership under another user's state key
  badkey:ROOM:MXID:DEVICE   our key to that device over Olm, claiming
                            another device id (claimed_device_id FORGED)
  clearkey:ROOM:MXID:DEVICE our key to that device in the clear
  spy:ROOM:SECONDS          the SFU operator's view: a participant with a
                            JWT the rig mints (devkey) and no E2EE in our
                            call's LiveKit room: `spy video=V pattern=P
                            publications=N participants=M` (V frames the
                            decoder made of the encrypted video, P of them
                            our test pattern)
  capture:ROOM:SECONDS      the raw signalling of a LiveKit join: the SFU's
                            frames as hex, one `frame DIR N HEX` line each
  event:ROOM:TYPE:JSON      a plain room event (a legacy m.call.invite)
  sleep:SECONDS
"""

import asyncio, base64, hashlib, hmac, json, math, os, re, secrets, signal, socket, struct, sys, time
import urllib.parse

import aiohttp
from nio import (AsyncClient, AsyncClientConfig, JoinError, LoginResponse, RegisterResponse,
                 RoomCreateResponse, RoomPreset, RoomVisibility, ToDeviceMessage)
from nio.crypto import olm_machine

HS = os.environ.get("MX_HOMESERVER", "http://synapse.test:8008")
SERVER = "synapse.test"
ENC = {"type": "m.room.encryption", "state_key": "",
       "content": {"algorithm": "m.megolm.v1.aes-sha2"}}
T_MEMBER = "org.matrix.msc3401.call.member"
T_NOTIFY = ("org.matrix.msc4075.rtc.notification", "m.rtc.notification",
            "org.matrix.msc4075.call.notify", "m.call.notify")
T_KEY = ("io.element.call.encryption_keys", "m.rtc.encryption_key")
# what Element puts in a room it makes: anyone may write a call membership or ring
PL = {"events": {T_MEMBER: 0, "org.matrix.msc4143.rtc.member": 0, "m.rtc.member": 0,
                 "org.matrix.msc4075.rtc.notification": 0, "m.rtc.notification": 0,
                 "org.matrix.msc4075.call.notify": 0, "m.call.notify": 0}}
LK_KEY = os.environ.get("LIVEKIT_KEY", "devkey")
LK_SECRET = os.environ.get("LIVEKIT_SECRET", "rig-livekit-secret-0123456789abcdef0123")
DELAY_MS = 8000
RESTART_S = 5

# ---------------------------------------------------------------- the client


def sock_path(profile):
    return "/tmp/mxrtc-%s/sock" % profile.replace("@", "-")


async def remote(profile, steps):
    try:
        r, w = await asyncio.open_unix_connection(sock_path(profile))
    except OSError:
        print("down %s" % profile)
        return 1
    w.write((json.dumps(steps) + "\n").encode())
    await w.drain()
    rc = 1
    while True:
        line = await r.readline()
        if not line:
            break
        line = line.decode().rstrip("\n")
        if line.startswith("\x04 "):
            rc = int(line[2:])
            break
        print(line, flush=True)
    w.close()
    return rc


def alive(profile):
    s = socket.socket(socket.AF_UNIX)
    try:
        s.connect(sock_path(profile))
        return True
    except OSError:
        return False
    finally:
        s.close()


def client_main(profile, steps):
    d = os.path.dirname(sock_path(profile))
    os.makedirs(d, exist_ok=True)
    if steps and steps[0] == "up" and not alive(profile):
        try:
            os.unlink(sock_path(profile))
        except FileNotFoundError:
            pass
        import subprocess
        log = open(os.path.join(d, "daemon.log"), "a")
        # detached: the step's `compose exec` must not wait on its output
        subprocess.Popen([sys.executable, os.path.abspath(__file__), "--serve", profile],
                         stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)
        deadline = time.time() + 90
        while not alive(profile):
            if time.time() > deadline:
                print("up error: the daemon never listened (see %s/daemon.log)" % d)
                return 1
            time.sleep(0.2)
        log.close()
    rc = asyncio.run(remote(profile, steps))
    if any(s in ("down", "crash") for s in steps):
        deadline = time.time() + 15
        while alive(profile) and time.time() < deadline:
            time.sleep(0.2)
    return rc


# ---------------------------------------------------------------- helpers


def unpadded(b):
    return base64.b64encode(b).decode().rstrip("=")


def b64dec(s):
    """matrix-js-sdk's decodeBase64: either alphabet, padding loose."""
    s = s.replace("-", "+").replace("_", "/")
    return base64.b64decode(s + "=" * (-len(s) % 4))


def key_text(b, enc):
    """A call key as text: `std` padded standard base64, what Element Call
    writes (matrix-js-sdk RTCEncryptionManager: encodeBase64), `unpadded`,
    or `url` (unpadded URL-safe)."""
    t = base64.b64encode(b).decode()
    if enc == "unpadded":
        return t.rstrip("=")
    if enc == "url":
        return t.rstrip("=").replace("+", "-").replace("/", "_")
    return t


def js_media_key(v):
    """ToDeviceKeyTransport's parseMediaKey: an object with a non-empty
    string key and a number index (a JSON array or string is none)."""
    if not isinstance(v, dict):
        return None
    k, i = v.get("key"), v.get("index")
    if not isinstance(k, str) or k == "" or isinstance(i, bool) or not isinstance(i, (int, float)):
        return None
    return v


def js_key_content(content):
    """matrix-js-sdk ToDeviceKeyTransport.getValidEventContent as Element
    Call 0.29.0 has it (js-sdk 6c8b1b41): (media_key, member_id, claimed
    device, the field read) or (None, reason). media_key, else the
    deprecated keys object; member_id, else member.id; member.claimed_device_id
    required. (The room is matched by the caller.)"""
    if not content.get("room_id"):
        return None, "no roomId"
    mk, via = js_media_key(content.get("media_key")), "media_key"
    if mk is None:
        mk, via = js_media_key(content.get("keys")), "keys"
    if mk is None:
        return None, "Missing media key"
    member = content.get("member") if isinstance(content.get("member"), dict) else {}
    mid = content.get("member_id", member.get("id"))
    if mid is not None and not isinstance(mid, str):
        return None, "Invalid member id"
    dev = member.get("claimed_device_id")
    if not dev or not isinstance(dev, str):
        return None, "Missing claimed_device_id"
    return (mk, mid, dev, via), ""


def js44_key_content_ok(content):
    """The same reader before media_key (matrix-js-sdk v38..v44, Element Call
    up to 0.27): content.keys an object with key and a number index, and
    member.claimed_device_id."""
    k = content.get("keys")
    member = content.get("member") if isinstance(content.get("member"), dict) else {}
    return (isinstance(k, dict) and bool(k.get("key")) and isinstance(k.get("index"), int)
            and not isinstance(k.get("index"), bool) and bool(member.get("claimed_device_id")))


def member_focus(c):
    """A generation A membership's first livekit focus (its JWT service)."""
    for f in c.get("foci_preferred") or []:
        if isinstance(f, dict) and f.get("type") == "livekit" and f.get("livekit_service_url"):
            return f["livekit_service_url"]
    return None


def key_form(t):
    """pad=0|1 alpha=std|url|either of a key's text."""
    alpha = "url" if ("-" in t or "_" in t) else "std" if ("+" in t or "/" in t) else "either"
    return "pad=%d alpha=%s" % (1 if t.endswith("=") else 0, alpha)


def b64url(b):
    return base64.urlsafe_b64encode(b).decode().rstrip("=")


def mint_jwt(room, identity, ttl=600):
    """A LiveKit access token signed with the rig SFU's own key (the operator's view)."""
    now = int(time.time())
    head = {"alg": "HS256", "typ": "JWT"}
    claims = {"iss": LK_KEY, "sub": identity, "nbf": now - 5, "exp": now + ttl, "name": identity,
              "video": {"room": room, "roomJoin": True, "canSubscribe": True, "canPublish": False}}
    msg = b64url(json.dumps(head).encode()) + "." + b64url(json.dumps(claims).encode())
    sig = hmac.new(LK_SECRET.encode(), msg.encode(), hashlib.sha256).digest()
    return msg + "." + b64url(sig)


def jwt_claims(jwt):
    try:
        return json.loads(b64dec(jwt.split(".")[1].replace("-", "+").replace("_", "/")))
    except Exception:
        return {}


def i16(data):
    """DATA (an AudioFrame's buffer) as a view of int16 samples."""
    m = memoryview(data)
    return m if m.format == "h" else m.cast("B").cast("h")


def is_pattern(frame):
    """Whether a decoded video frame is our test pattern: a red bar on black
    (pattern() below), as the encoder's losses leave it."""
    from livekit import rtc
    try:
        f = frame.convert(rtc.VideoBufferType.RGBA)
    except Exception:
        return False
    w, h, d = f.width, f.height, bytes(f.data)
    red = black = n = 0
    for y in range(4, h, max(1, h // 12)):
        for x in range(0, w, 4):
            o = (y * w + x) * 4
            r, g, b = d[o], d[o + 1], d[o + 2]
            n += 1
            if r > 180 and g < 130 and b < 130:
                red += 1
            elif r < 60 and g < 60 and b < 60:
                black += 1
    return n > 0 and red >= n * 0.05 and red + black >= n * 0.85


def goertzel(samples, rate, freq):
    """The relative power of FREQ in SAMPLES (int16s)."""
    n = len(samples)
    if n == 0:
        return 0.0
    k = int(0.5 + n * freq / rate)
    w = 2 * math.pi * k / n
    c = 2 * math.cos(w)
    s1 = s2 = 0.0
    for x in samples:
        s0 = x + c * s1 - s2
        s2, s1 = s1, s0
    p = s1 * s1 + s2 * s2 - c * s1 * s2
    e = sum(x * x for x in samples) or 1.0
    return p / (e * n / 2)


# Olm to-device payloads nio does not handle itself (the call keys): kept
# here with the sender's verified keys, instead of logged and dropped.
CAUGHT = []
_orig_handle = olm_machine.Olm._handle_olm_event


def _handle(self, sender, sender_key, payload):
    if payload.get("type") in T_KEY:
        CAUGHT.append((sender, sender_key, payload))
        return None
    return _orig_handle(self, sender, sender_key, payload)


olm_machine.Olm._handle_olm_event = _handle

# ---------------------------------------------------------------- the daemon


class Peer:
    def __init__(self, identity):
        self.identity = identity
        self.video = 0
        self.pattern = 0
        self.audio = 0
        self.tone = 0.0
        self.bytes = 0
        self.e2ee = "new"
        self.failures = 0


class Daemon:
    def __init__(self, profile):
        self.profile = profile
        self.user, _, self.n = profile.partition("@")
        self.mxid = "@%s:%s" % (self.user, SERVER)
        self.dir = os.path.dirname(sock_path(profile))
        self.path = os.path.join(self.dir, "session.json")
        try:
            with open(self.path) as f:
                self.st = json.load(f)
        except FileNotFoundError:
            self.st = {"rooms": {}}
        cfg = AsyncClientConfig(encryption_enabled=True, store_sync_tokens=False)
        self.client = AsyncClient(HS, self.mxid, device_id=self.st.get("device"), store_path=self.dir, config=cfg)
        self.backlog = {}       # room_id -> [line]
        self.invites = []
        self.joined = set()
        self.keys = []          # (sender, device, index, room, claimed, b64, clear, via, v44)
        self.badkeys = []       # (sender, device, clear, reason)
        self.key_shape = "current"  # what our key content looks like: current | v44
        self.focus = None           # our own focus (focus:URL), else the homeserver's
        self.member_foci = {}
        self.key_enc = "std"        # our key's text: std (padded) | unpadded | url
        self.sent = []          # (to, device, index)
        self.calls = {}         # room_id -> call dict
        self.peers = {}         # identity -> Peer
        self.out = None
        self.since = None
        self.stop = asyncio.Event()

    def save(self):
        with open(self.path, "w") as f:
            json.dump(self.st, f)

    def say(self, line):
        print("%s %s: %s" % (time.strftime("%H:%M:%S"), self.profile, line), file=sys.stderr, flush=True)
        if self.out is not None:
            try:
                self.out.write((line.replace("\n", "\\n") + "\n").encode())
            except Exception:
                pass

    # ---- Matrix
    async def login(self):
        c = self.client
        if self.st.get("token"):
            c.restore_login(self.mxid, self.st["device"], self.st["token"])
        else:
            pw = "pw-" + self.user
            r = await c.register(self.user, pw, device_name="rtc " + self.profile) if not self.n else None
            if not isinstance(r, RegisterResponse):
                r = await c.login(pw, device_name="rtc " + self.profile)
                if not isinstance(r, LoginResponse):
                    raise SystemExit("login %s: %s" % (self.profile, r))
            self.st["token"], self.st["device"] = c.access_token, c.device_id
            self.save()
        if c.should_upload_keys:
            await c.keys_upload()

    async def http(self, method, path, body=None, auth=True, base=HS):
        hdr = {"Authorization": "Bearer " + self.client.access_token} if auth else {}
        async with aiohttp.ClientSession() as h:
            async with h.request(method, base + path, json=body, headers=hdr) as r:
                try:
                    j = await r.json(content_type=None)
                except Exception:
                    j = None
                return r.status, j

    def room(self, ref):
        return self.st["rooms"].get(ref, ref)

    def render(self, src):
        c = src.get("content") or {}
        typ = src.get("type", "?")
        sender = src.get("sender")
        eid = src.get("event_id")
        if typ == T_MEMBER:
            if not c:
                return "leave from=%s state_key=%s id=%s" % (sender, src.get("state_key"), eid)
            foci = c.get("foci_preferred") or [{}]
            return "member from=%s state_key=%s device=%s focus=%s expires=%s created=%s id=%s" % (
                sender, src.get("state_key"), c.get("device_id"), foci[0].get("livekit_service_url"),
                c.get("expires"), c.get("created_ts"), eid)
        if typ in T_NOTIFY:
            rel = (c.get("m.relates_to") or {}).get("event_id")
            return "ring from=%s type=%s notification_type=%s intent=%s relates=%s id=%s" % (
                sender, typ, c.get("notification_type") or c.get("notify_type"),
                c.get("call_intent") or c.get("m.call.intent"), rel, eid)
        if typ == "m.room.member":
            return "m.room.member from=%s membership=%s state_key=%s id=%s" % (
                sender, c.get("membership"), src.get("state_key"), eid)
        if typ.startswith("m.call."):
            return "%s from=%s call_id=%s reason=%s id=%s" % (typ, sender, c.get("call_id"), c.get("reason"), eid)
        return "%s from=%s id=%s" % (typ, sender, eid)

    async def sync_loop(self):
        import traceback
        self.first = True
        while not self.stop.is_set():
            try:
                await self.sync_once()
            except Exception:
                self.say_log("sync error: %s" % traceback.format_exc())
                await asyncio.sleep(1)

    async def sync_once(self):
        c = self.client
        if True:
            r = await c.sync(timeout=0 if self.first else 2000, since=self.since, full_state=self.first,
                             sync_filter={"room": {"timeline": {"limit": 100}}})
            if not hasattr(r, "next_batch"):
                await asyncio.sleep(1)
                return
            self.first = False
            self.since = r.next_batch
            if c.should_upload_keys:
                await c.keys_upload()
            if c.should_query_keys:
                await c.keys_query()
            for room_id, info in r.rooms.join.items():
                if info.timeline.limited:
                    self.say_log("gappy sync in %s" % room_id)
                for ev in info.timeline.events:
                    src = dict(getattr(ev, "source", {}) or {})
                    self.backlog.setdefault(room_id, []).append(self.render(src))
                    if src.get("type") == T_MEMBER:
                        self.on_member(room_id, src)
            self.joined.update(r.rooms.join.keys())
            for room_id in r.rooms.invite:
                if room_id not in self.invites:
                    self.invites.append(room_id)
            # an invite already taken (by an earlier daemon) is no invite
            self.invites = [i for i in self.invites if i not in self.joined]
            for ev in r.to_device_events:
                src = getattr(ev, "source", None) or {}
                if src.get("type") in T_KEY:
                    self.take_key(src["sender"], None, src.get("content") or {}, clear=True)
            while CAUGHT:
                sender, sender_key, payload = CAUGHT.pop(0)
                dev = None
                for d in c.device_store.active_user_devices(sender):
                    if d.curve25519 == sender_key:
                        dev = d.id
                self.take_key(sender, dev, payload.get("content") or {}, clear=False)

    def say_log(self, line):
        print("%s %s: %s" % (time.strftime("%H:%M:%S"), self.profile, line), file=sys.stderr, flush=True)

    # ---- keys
    def take_key(self, sender, dev, content, clear):
        got, why = js_key_content(content)
        if got is None:
            self.badkeys.append((sender, dev, clear, why))
            self.say_log("key from %s %s refused as Element Call refuses it: %s" % (sender, dev, why))
            return
        mk, _mid, claimed, via = got
        index = int(mk["index"])
        key = mk["key"]
        v44 = "ok" if js44_key_content_ok(content) else "bad"
        self.keys.append((sender, dev, index, content.get("room_id"), claimed, key, clear, via, v44))
        self.say_log("key from %s %s idx %s clear=%s claimed=%s via=%s v44=%s" % (sender, dev, index, clear, claimed, via, v44))
        if clear or dev is None or claimed != dev:
            return
        call = self.calls.get(content.get("room_id"))
        if call is None or not key:
            return
        identity = "%s:%s" % (sender, claimed)
        call.setdefault("their", {})[identity] = (index, key)
        for lk in [call.get("lk")] + list(call.get("subs", {}).values()):
            if lk is not None and lk != "connecting":
                lk.e2ee_manager.key_provider.set_key(identity, b64dec(key), index)

    async def olm_send(self, mxid, device, typ, content):
        c = self.client
        c.olm.add_changed_users({mxid})
        await c.keys_query()
        dev = c.device_store[mxid].get(device) if mxid in c.device_store.users else None
        if dev is None:
            return "no device %s %s" % (mxid, device)
        sess = c.olm.session_store.get(dev.curve25519)
        if sess is None:
            await c.keys_claim({mxid: [device]})
            sess = c.olm.session_store.get(dev.curve25519)
        if sess is None:
            return "no olm session with %s %s" % (mxid, device)
        payload = c.olm._olm_encrypt(sess, dev, typ, content)
        r = await c.to_device(ToDeviceMessage("m.room.encrypted", mxid, device, payload))
        return "" if not hasattr(r, "status_code") else str(r)

    def key_content(self, room_id, call, index, key, claimed=None):
        """io.element.call.encryption_keys as Element Call writes it: 0.29.0
        (matrix-js-sdk 6c8b1b41 ToDeviceKeyTransport.sendKey; `current`) or
        before media_key (js-sdk v38..v44; `v44`)."""
        dev = self.client.device_id
        k = {"index": index, "key": key}
        member_id = "%s:%s" % (self.mxid, dev)
        if self.key_shape == "v44":
            return {"keys": k, "room_id": room_id,
                    "member": {"claimed_device_id": claimed or dev, "id": member_id},
                    "session": {"call_id": "", "application": "m.call", "scope": "m.room"},
                    "sent_ts": int(time.time() * 1000)}
        return {"room_id": room_id, "member_id": member_id, "media_key": k, "keys": k,
                "member": {"claimed_device_id": claimed or dev, "id": member_id}}

    async def send_key_to(self, room_id, call, mxid, device):
        idx, key = call["index"], call["key"]
        err = await self.olm_send(mxid, device, T_KEY[0], self.key_content(room_id, call, idx, key))
        if not err:
            self.sent.append((mxid, device, idx))
            call.setdefault("keyed", set()).add((mxid, device))
        else:
            self.say_log("key to %s %s: %s" % (mxid, device, err))

    # ---- membership
    def live_members(self, room_id):
        call = self.calls.get(room_id)
        return dict((call or {}).get("members", {}))

    def on_member(self, room_id, src):
        call = self.calls.get(room_id)
        if call is None:
            return
        c = src.get("content") or {}
        sk = src.get("state_key") or ""
        if src.get("sender") == self.mxid and c.get("device_id") == self.client.device_id:
            return
        if not c:
            gone = call["members"].pop(sk, None)
            if gone is not None:
                asyncio.ensure_future(self.on_leave(room_id, gone))
            return
        # the owner check Element does: the state key's user is the sender
        if not sk.startswith("_" + src.get("sender", "") + "_"):
            self.say_log("forged membership %s by %s dropped" % (sk, src.get("sender")))
            return
        new = sk not in call["members"]
        call["members"][sk] = (src.get("sender"), c.get("device_id"))
        f = member_focus(c)
        if f:
            call.setdefault("foci", {})[sk] = f
        if new and call.get("lk") is not None:
            asyncio.ensure_future(self.send_key_to(room_id, call, src.get("sender"), c.get("device_id")))
        if call.get("lk") is not None and f and f != call["focus"] and f not in call.get("subs", {}):
            asyncio.ensure_future(self.subscribe_foci(room_id, call))

    async def on_leave(self, room_id, who):
        """A leave rotates our key at once (index + 1), used after 1 s."""
        call = self.calls.get(room_id)
        if call is None or call.get("lk") is None:
            return
        call["index"] = (call["index"] + 1) % 256
        call["key"] = key_text(secrets.token_bytes(32), self.key_enc)
        lk = call["lk"]
        me = lk.local_participant.identity
        lk.e2ee_manager.key_provider.set_key(me, b64dec(call["key"]), call["index"])
        for _sk, (mxid, dev) in list(call["members"].items()):
            await self.send_key_to(room_id, call, mxid, dev)
        await asyncio.sleep(1)
        for fc in lk.e2ee_manager.frame_cryptors():
            if fc.participant_identity == me:
                fc.set_key_index(call["index"])
        self.say_log("rotated to key %d after %s left" % (call["index"], who))

    async def read_members(self, room_id):
        st, j = await self.http("GET", "/_matrix/client/v3/rooms/%s/state" % urllib.parse.quote(room_id))
        out = {}
        foci = {}
        oldest = None
        for ev in (j or []) if st == 200 else []:
            if ev.get("type") != T_MEMBER or not ev.get("content"):
                continue
            c = ev["content"]
            if c.get("device_id") == self.client.device_id and ev.get("sender") == self.mxid:
                continue
            if not ev.get("state_key", "").startswith("_" + ev.get("sender", "") + "_"):
                continue
            if int(c.get("created_ts") or ev.get("origin_server_ts", 0)) + int(c.get("expires") or 14400000) < time.time() * 1000:
                continue
            out[ev["state_key"]] = (ev["sender"], c.get("device_id"))
            ts = int(c.get("created_ts") or ev.get("origin_server_ts", 0))
            f = member_focus(c)
            if f:
                foci[ev["state_key"]] = f
            if oldest is None or ts < oldest[0]:
                oldest = (ts, f)
        self.member_foci = foci
        return out, (oldest[1] if oldest else None)

    async def our_focus(self):
        if self.focus:
            return self.focus
        st, j = await self.http("GET", "/.well-known/matrix/client", auth=False)
        foci = (j or {}).get("org.matrix.msc4143.rtc_foci") or []
        for f in foci:
            if f.get("type") == "livekit":
                return f.get("livekit_service_url")
        return None

    def membership(self, room_id, call, intent):
        dev = self.client.device_id
        return {"application": "m.call", "call_id": "", "scope": "m.room", "device_id": dev,
                "membershipID": "%s:%s" % (self.mxid, dev), "created_ts": call["created"],
                "expires": call.get("expires", 14400000),
                "focus_active": {"type": "livekit", "focus_selection": "multi_sfu"},
                "foci_preferred": [{"type": "livekit", "livekit_service_url": call["focus"]}],
                "m.call.intent": intent}

    def state_key(self):
        return "_%s_%s" % (self.mxid, self.client.device_id)

    async def put_member(self, room_id, content, delay=None):
        q = "?org.matrix.msc4140.delay=%d" % delay if delay else ""
        base = "/_matrix/client/unstable" if delay else "/_matrix/client/v3"
        st, j = await self.http("PUT", "%s/rooms/%s/state/%s/%s%s" % (
            base, urllib.parse.quote(room_id), T_MEMBER, urllib.parse.quote(self.state_key()), q), content)
        return st, j

    async def restarter(self, room_id, call):
        while room_id in self.calls and call.get("delay_id"):
            await asyncio.sleep(RESTART_S)
            if call.get("delay_id"):
                st, _ = await self.http("POST", "/_matrix/client/unstable/org.matrix.msc4140/delayed_events/%s/restart"
                                        % call["delay_id"], {})
                if st != 200:
                    self.say_log("restart %s: %s" % (call["delay_id"], st))

    async def call_join(self, room_id, intent, ring):
        if room_id in self.calls:
            return "already in the call"
        members, _oldest = await self.read_members(room_id)
        # Element Call 0.28+ (multi_sfu): we publish on our own focus and
        # subscribe on every other member's (subscribe_foci)
        focus = await self.our_focus()
        if not focus:
            return "no focus"
        call = {"focus": focus, "created": int(time.time() * 1000), "members": members,
                "foci": dict(self.member_foci), "subs": {},
                "member_id": secrets.token_urlsafe(12), "index": 0,
                "key": key_text(secrets.token_bytes(32), self.key_enc), "lk": None, "their": {}}
        self.calls[room_id] = call
        st, j = await self.put_member(room_id, {}, delay=DELAY_MS)
        if st == 200:
            call["delay_id"] = (j or {}).get("delay_id")
            call["restarter"] = asyncio.ensure_future(self.restarter(room_id, call))
        st, j = await self.put_member(room_id, self.membership(room_id, call, intent))
        if st != 200:
            return "membership refused %s %s" % (st, j)
        call["event"] = j.get("event_id")
        if ring:
            await self.ring(room_id, 30000)
        # the token
        st, oid = await self.http("POST", "/_matrix/client/v3/user/%s/openid/request_token"
                                  % urllib.parse.quote(self.mxid), {})
        if st != 200:
            return "openid %s %s" % (st, oid)
        st, sfu = await self.http("POST", focus.rstrip("/") + "/sfu/get",
                                  {"room": room_id, "openid_token": oid, "device_id": self.client.device_id},
                                  auth=False, base="")
        if st != 200:
            return "sfu/get %s %s" % (st, sfu)
        call["sfu"], call["jwt"] = sfu["url"], sfu["jwt"]
        call["oid"] = oid
        await self.lk_connect(room_id, call, intent == "video")
        for _sk, (mxid, dev) in list(call["members"].items()):
            await self.send_key_to(room_id, call, mxid, dev)
        await self.subscribe_foci(room_id, call)
        return "joined room=%s sfu=%s identity=%s lkroom=%s" % (
            room_id, call["sfu"], call["lk"].local_participant.identity, call["lk"].name)

    async def ring(self, room_id, lifetime):
        call = self.calls.get(room_id) or {}
        content = {"sender_ts": int(time.time() * 1000), "lifetime": lifetime,
                   "m.mentions": {"user_ids": [], "room": True}, "notification_type": "ring",
                   "call_intent": "video"}
        if call.get("event"):
            content["m.relates_to"] = {"rel_type": "m.reference", "event_id": call["event"]}
        st, j = await self.http("PUT", "/_matrix/client/v3/rooms/%s/send/%s/%s" % (
            urllib.parse.quote(room_id), T_NOTIFY[0], secrets.token_hex(8)), content)
        return st

    async def call_leave(self, room_id):
        call = self.calls.pop(room_id, None)
        if call is None:
            return "not in a call"
        if call.get("restarter"):
            call["restarter"].cancel()
        await self.put_member(room_id, {})
        if call.get("delay_id"):
            await self.http("POST", "/_matrix/client/unstable/org.matrix.msc4140/delayed_events/%s/cancel"
                            % call["delay_id"], {})
        for t in call.get("tasks", []):
            t.cancel()
        if call.get("lk") is not None:
            await call["lk"].disconnect()
        for sub in call.get("subs", {}).values():
            if sub != "connecting":
                await sub.disconnect()
        return "left"

    # ---- LiveKit
    async def subscribe_foci(self, room_id, call):
        """One subscriber connection per other member's focus that is not
        ours (Element Call's ConnectionMap): its JWT from that focus's
        /sfu/get with our OpenID token, auto-subscribe, the members' keys
        set on it as on the publisher's."""
        from livekit import rtc
        from livekit.rtc._proto import e2ee_pb2
        for f in sorted(set(call.get("foci", {}).values())):
            if f == call["focus"] or f in call["subs"]:
                continue
            call["subs"][f] = "connecting"
            st, oid = await self.http("POST", "/_matrix/client/v3/user/%s/openid/request_token"
                                      % urllib.parse.quote(self.mxid), {})
            st2, sfu = (await self.http("POST", f.rstrip("/") + "/sfu/get",
                                        {"room": room_id, "openid_token": oid, "device_id": self.client.device_id},
                                        auth=False, base="")) if st == 200 else (st, oid)
            if st2 != 200:
                self.say_log("subscribe %s: %s %s" % (f, st2, sfu))
                call["subs"].pop(f, None)
                continue
            kpo = rtc.KeyProviderOptions(shared_key=None, ratchet_window_size=8, key_ring_size=256,
                                         key_derivation_function=e2ee_pb2.KeyDerivationFunction.HKDF)
            e2ee = rtc.E2EEOptions(key_provider_options=kpo, encryption_type=e2ee_pb2.EncryptionType.GCM)
            sub = rtc.Room()
            sub.on("track_subscribed", lambda track, pub, p: call["tasks"].append(
                asyncio.ensure_future(self.consume(track, p.identity))))
            sub.on("e2ee_state_changed", lambda p, state: self.on_e2ee(p.identity, state))
            await sub.connect(sfu["url"], sfu["jwt"], rtc.RoomOptions(auto_subscribe=True, encryption=e2ee))
            for identity, (idx, key) in call["their"].items():
                sub.e2ee_manager.key_provider.set_key(identity, b64dec(key), idx)
            call["subs"][f] = sub
            self.say_log("subscribed on %s (%s, room %s)" % (f, sfu["url"], sub.name))

    async def lk_connect(self, room_id, call, video):
        from livekit import rtc
        from livekit.rtc._proto import e2ee_pb2
        kpo = rtc.KeyProviderOptions(shared_key=None, ratchet_window_size=8, key_ring_size=256,
                                     key_derivation_function=e2ee_pb2.KeyDerivationFunction.HKDF)
        e2ee = rtc.E2EEOptions(key_provider_options=kpo, encryption_type=e2ee_pb2.EncryptionType.GCM)
        lk = rtc.Room()
        call["lk"] = lk
        self.peers = {}     # this call's counters only
        call["tasks"] = []
        lk.on("track_subscribed", lambda track, pub, p: call["tasks"].append(
            asyncio.ensure_future(self.consume(track, p.identity))))
        lk.on("e2ee_state_changed", lambda p, state: self.on_e2ee(p.identity, state))
        await lk.connect(call["sfu"], call["jwt"], rtc.RoomOptions(auto_subscribe=True, encryption=e2ee))
        me = lk.local_participant.identity
        lk.e2ee_manager.key_provider.set_key(me, b64dec(call["key"]), call["index"])
        for identity, (idx, key) in call["their"].items():
            lk.e2ee_manager.key_provider.set_key(identity, b64dec(key), idx)
        asrc = rtc.AudioSource(48000, 1)
        atrack = rtc.LocalAudioTrack.create_audio_track("mic", asrc)
        await lk.local_participant.publish_track(atrack, rtc.TrackPublishOptions(source=rtc.TrackSource.SOURCE_MICROPHONE))
        call["tasks"].append(asyncio.ensure_future(self.tone(asrc)))
        if video:
            await self.publish_video(call, "camera")

    async def publish_video(self, call, kind):
        """Our camera, or a shared screen (TrackSource SCREEN_SHARE): a
        moving pattern on a track of its own, kept in call[kind] as
        (publication, task)."""
        from livekit import rtc
        vsrc = rtc.VideoSource(320, 240)
        vtrack = rtc.LocalVideoTrack.create_video_track("cam" if kind == "camera" else "screen", vsrc)
        # the SDK's enum names it SOURCE_SCREENSHARE (protocol SCREEN_SHARE)
        source = rtc.TrackSource.SOURCE_CAMERA if kind == "camera" else rtc.TrackSource.SOURCE_SCREENSHARE
        pub = await call["lk"].local_participant.publish_track(vtrack, rtc.TrackPublishOptions(
            source=source, video_codec=rtc.VideoCodec.VP8))
        task = asyncio.ensure_future(self.pattern(vsrc))
        call["tasks"].append(task)
        call[kind] = (pub, task)
        return pub.sid

    async def unpublish_video(self, call, kind):
        pub, task = call.pop(kind, (None, None))
        if pub is None:
            return ""
        task.cancel()
        await call["lk"].local_participant.unpublish_track(pub.sid)
        return pub.sid

    def on_e2ee(self, identity, state):
        from livekit.rtc._proto import e2ee_pb2
        name = e2ee_pb2.EncryptionState.Name(state).lower()
        p = self.peers.setdefault(identity, Peer(identity))
        p.e2ee = name
        if "fail" in name or "missing" in name:
            p.failures += 1
        self.say_log("e2ee %s %s" % (identity, name))

    async def tone(self, src):
        from livekit import rtc
        n = 480
        t = 0
        while True:
            frame = rtc.AudioFrame.create(48000, 1, n)
            buf = i16(frame.data)
            for i in range(n):
                buf[i] = int(8000 * math.sin(2 * math.pi * 440 * (t + i) / 48000))
            t += n
            await src.capture_frame(frame)
            await asyncio.sleep(0.005)

    async def pattern(self, src):
        from livekit import rtc
        w, h = 320, 240
        i = 0
        while True:
            buf = bytearray(w * h * 4)
            x0 = (i * 8) % w
            for y in range(0, h, 4):
                row = y * w * 4
                for x in range(x0, min(x0 + 40, w)):
                    o = row + x * 4
                    buf[o:o + 4] = b"\xff\x40\x40\xff"
            src.capture_frame(rtc.VideoFrame(w, h, rtc.VideoBufferType.RGBA, bytes(buf)))
            i += 1
            await asyncio.sleep(1 / 15)

    async def consume(self, track, identity):
        from livekit import rtc
        p = self.peers.setdefault(identity, Peer(identity))
        if track.kind == rtc.TrackKind.KIND_VIDEO:
            async for ev in rtc.VideoStream(track):
                p.video += 1
                if p.video % 10 == 1 and is_pattern(ev.frame):
                    p.pattern += 1
        else:
            window = []
            async for ev in rtc.AudioStream(track, sample_rate=48000, num_channels=1):
                p.audio += 1
                data = i16(ev.frame.data)
                window.extend(data[:480])
                if len(window) >= 4800:
                    p.tone = max(p.tone, goertzel(window[:4800], 48000, 440))
                    window = []

    def peer_line(self, p):
        return "media from=%s video=%d pattern=%d audio=%d tone=%d e2ee=%s failures=%d" % (
            p.identity, p.video, p.pattern, p.audio, 1 if p.tone > 0.5 else 0, p.e2ee, p.failures)

    async def spy(self, room_id, seconds):
        from livekit import rtc
        call = self.calls.get(room_id)
        if call is None or call.get("lk") is None:
            return "spy error: not in that call"
        lkroom = call["lk"].name
        spy = rtc.Room()
        frames = {"video": 0, "pattern": 0}
        tasks = []

        async def count(track):
            async for ev in rtc.VideoStream(track):
                frames["video"] += 1
                if is_pattern(ev.frame):
                    frames["pattern"] += 1

        spy.on("track_subscribed", lambda track, pub, p: tasks.append(asyncio.ensure_future(count(track)))
               if track.kind == rtc.TrackKind.KIND_VIDEO else None)
        await spy.connect(call["sfu"], mint_jwt(lkroom, "rig-spy"), rtc.RoomOptions(auto_subscribe=True))
        await asyncio.sleep(seconds)
        subs = sum(len(p.track_publications) for p in spy.remote_participants.values())
        for t in tasks:
            t.cancel()
        await spy.disconnect()
        return "spy video=%d pattern=%d publications=%d participants=%d" % (
            frames["video"], frames["pattern"], subs, len(spy.remote_participants))

    async def capture(self, room_id, seconds):
        """The SFU's first frames of a join, raw: JoinResponse, the subscriber's offer, ..."""
        import websockets
        call = self.calls.get(room_id)
        st, oid = await self.http("POST", "/_matrix/client/v3/user/%s/openid/request_token"
                                  % urllib.parse.quote(self.mxid), {})
        focus = (call or {}).get("focus") or await self.our_focus()
        st, sfu = await self.http("POST", focus.rstrip("/") + "/sfu/get",
                                  {"room": room_id, "openid_token": oid, "device_id": self.client.device_id + "CAP"},
                                  auth=False, base="")
        if st != 200:
            return ["capture error sfu/get %s %s" % (st, sfu)]
        url = sfu["url"].rstrip("/") + "/rtc?" + urllib.parse.urlencode(
            {"access_token": sfu["jwt"], "protocol": "17", "sdk": "rig", "version": "1", "auto_subscribe": "1"})
        lines = []
        n = 0
        async with websockets.connect(url, max_size=1 << 20) as ws:
            end = time.time() + seconds
            while time.time() < end:
                try:
                    m = await asyncio.wait_for(ws.recv(), timeout=max(0.1, end - time.time()))
                except asyncio.TimeoutError:
                    break
                if isinstance(m, bytes):
                    n += 1
                    lines.append("frame in %d %s" % (n, m.hex()))
        return lines

    # ---- steps
    async def step(self, line):
        cmd, _, rest = line.partition(":")
        c = self.client
        if cmd == "up":
            await self.ready.wait()
            self.say("up mxid=%s device=%s" % (self.mxid, c.device_id))
            return True
        if cmd == "whoami":
            self.say("whoami %s %s" % (self.mxid, c.device_id))
            return True
        if cmd in ("down", "crash"):
            if cmd == "down":
                for room_id in list(self.calls):
                    await self.call_leave(room_id)
            self.say(cmd)
            asyncio.get_running_loop().call_later(0.3, lambda: os._exit(0))
            return True
        if cmd in ("dm", "plaindm"):
            enc = cmd == "dm"
            r = await c.room_create(visibility=RoomVisibility.private, is_direct=True, invite=[rest],
                                    preset=RoomPreset.trusted_private_chat, initial_state=[ENC] if enc else [],
                                    power_level_override=PL)
            if not isinstance(r, RoomCreateResponse):
                self.say("dm error %s" % r)
                return False
            self.st["rooms"][cmd] = r.room_id
            self.save()
            self.say("room %s" % r.room_id)
            return True
        if cmd == "room":
            r = await c.room_create(visibility=RoomVisibility.private, name=rest, initial_state=[ENC],
                                    preset=RoomPreset.private_chat, power_level_override=PL)
            if not isinstance(r, RoomCreateResponse):
                self.say("room error %s" % r)
                return False
            self.st["rooms"][rest] = r.room_id
            self.save()
            self.say("room %s" % r.room_id)
            return True
        if cmd == "invite":
            ref, _, who = rest.partition(":")
            r = await c.room_invite(self.room(ref), who)
            self.say("invite %s" % ("ok" if not hasattr(r, "status_code") else r))
            return True
        if cmd == "accept":
            deadline = time.time() + float(rest or 30)
            while not self.invites and time.time() < deadline:
                await asyncio.sleep(0.3)
            if not self.invites:
                self.say("timeout invite")
                return False
            room_id = self.invites.pop(0)
            r = await c.join(room_id)
            if isinstance(r, JoinError):
                self.say("accept error %s" % r)
                return False
            self.st["rooms"]["invited"] = room_id
            self.save()
            self.say("joined %s" % room_id)
            return True
        if cmd == "joined":
            ref, who, secs = rest.split(":")[0], ":".join(rest.split(":")[1:3]), rest.split(":")[3]
            room_id = self.room(ref)
            deadline = time.time() + float(secs)
            while time.time() < deadline:
                st, j = await self.http("GET", "/_matrix/client/v3/rooms/%s/joined_members" % urllib.parse.quote(room_id))
                if st == 200 and who in (j or {}).get("joined", {}):
                    self.say("joined %s %s" % (room_id, who))
                    return True
                await asyncio.sleep(1)
            self.say("timeout joined %s" % who)
            return False
        if cmd in ("start", "join"):
            ref, _, kind = rest.partition(":")
            r = await self.call_join(self.room(ref), kind or "video", cmd == "start")
            self.say("%s %s" % (cmd, r))
            return r.startswith("joined")
        if cmd == "leave":
            r = await self.call_leave(self.room(rest))
            self.say("leave %s" % r)
            return r == "left"
        if cmd == "ring":
            ref, _, life = rest.partition(":")
            st = await self.ring(self.room(ref), int(life or 30000))
            self.say("ring %s" % st)
            return st == 200
        if cmd == "expect":
            parts = rest.split(":")
            ref, secs = parts[0], float(parts[-1])
            pat = re.compile(":".join(parts[1:-1]))
            room_id = self.room(ref)
            deadline = time.time() + secs
            while True:
                lines = self.backlog.get(room_id, [])
                for i, l in enumerate(lines):
                    if pat.search(l):
                        del lines[i]
                        self.say(l)
                        return True
                if time.time() >= deadline:
                    self.say("timeout %s" % pat.pattern)
                    for l in lines[-8:]:
                        self.say("  seen: %s" % l)
                    return False
                await asyncio.sleep(0.3)
        if cmd == "flush":
            self.backlog[self.room(rest)] = []
            self.say("flushed")
            return True
        if cmd == "state":
            ref, _, typ = rest.rpartition(":")
            st, j = await self.http("GET", "/_matrix/client/v3/rooms/%s/state" % urllib.parse.quote(self.room(ref)))
            for ev in (j or []) if st == 200 else []:
                if ev.get("type") == typ:
                    self.say("state %s state_key=%s from=%s empty=%d id=%s" % (
                        typ, ev.get("state_key"), ev.get("sender"), 0 if ev.get("content") else 1, ev.get("event_id")))
            return st == 200
        if cmd == "media":
            parts = rest.split(":")
            secs, pat, n = float(parts[0]), re.compile(":".join(parts[1:-1])), int(parts[-1])
            deadline = time.time() + secs
            while True:
                for p in list(self.peers.values()):
                    if pat.search(p.identity) and p.video >= n:
                        self.say(self.peer_line(p))
                        return True
                if time.time() >= deadline:
                    self.say("timeout media %s" % pat.pattern)
                    for p in self.peers.values():
                        self.say("  seen: " + self.peer_line(p))
                    return False
                await asyncio.sleep(0.5)
        if cmd == "peers":
            for p in self.peers.values():
                self.say(self.peer_line(p))
            return True
        if cmd == "e2ee":
            for p in self.peers.values():
                self.say("e2ee %s %s failures=%d" % (p.identity, p.e2ee, p.failures))
            return True
        if cmd == "keys":
            for sender, dev, idx, room, claimed, key, clear, via, v44 in self.keys:
                self.say("%s from=%s device=%s index=%s room=%s claimed=%s via=%s v44=%s %s key=%s" % (
                    "clearkey" if clear else "key", sender, dev, idx, room, claimed, via, v44, key_form(key), key))
            for sender, dev, clear, why in self.badkeys:
                self.say("refusedkey from=%s device=%s clear=%d reason=%s" % (sender, dev, clear, why.replace(" ", "_")))
            return True
        if cmd == "focus":
            self.focus = None if rest in ("", "default") else rest
            self.say("focus %s" % (self.focus or "default"))
            return True
        if cmd == "subs":
            for room_id, call in self.calls.items():
                for f, sub in call.get("subs", {}).items():
                    self.say("sub room=%s focus=%s state=%s" % (room_id, f, "connecting" if sub == "connecting" else "connected"))
            return True
        if cmd in ("camera", "screen"):
            ref, _, on = rest.rpartition(":")
            call = self.calls.get(self.room(ref))
            if call is None or call.get("lk") is None:
                self.say("%s error not in a call" % cmd)
                return False
            if on == "on":
                sid = call[cmd][0].sid if cmd in call else await self.publish_video(call, cmd)
            else:
                sid = await self.unpublish_video(call, cmd)
            self.say("%s %s sid=%s" % (cmd, on, sid))
            return True
        if cmd == "keyshape":
            if rest not in ("current", "v44"):
                self.say("keyshape error %s" % rest)
                return False
            self.key_shape = rest
            self.say("keyshape %s" % rest)
            return True
        if cmd == "keyb64":
            if rest not in ("std", "unpadded", "url"):
                self.say("keyb64 error %s" % rest)
                return False
            self.key_enc = rest
            self.say("keyb64 %s" % rest)
            return True
        if cmd == "sentkeys":
            for to, dev, idx in self.sent:
                self.say("sentkey to=%s device=%s index=%s" % (to, dev, idx))
            return True
        if cmd == "ourkey":
            for room_id, call in self.calls.items():
                self.say("ourkey room=%s index=%s key=%s" % (room_id, call["index"], call["key"]))
            return True
        if cmd == "forge":
            ref, _, sk = rest.partition(":")
            room_id = self.room(ref)
            content = {"application": "m.call", "call_id": "", "scope": "m.room", "device_id": "FORGEDDEV",
                       "created_ts": int(time.time() * 1000), "expires": 14400000,
                       "focus_active": {"type": "livekit", "focus_selection": "oldest_membership"},
                       "foci_preferred": [{"type": "livekit", "livekit_service_url": "https://evil.test/jwt"}]}
            st, j = await self.http("PUT", "/_matrix/client/v3/rooms/%s/state/%s/%s" % (
                urllib.parse.quote(room_id), T_MEMBER, urllib.parse.quote(sk)), content)
            self.say("forge %s %s" % (st, (j or {}).get("event_id") or j))
            return st == 200
        if cmd in ("badkey", "clearkey"):
            parts = rest.split(":")
            ref, mxid, dev = parts[0], ":".join(parts[1:3]), parts[3]
            room_id = self.room(ref)
            call = self.calls.get(room_id) or {"member_id": "x", "index": 0}
            key = key_text(secrets.token_bytes(32), self.key_enc)
            if cmd == "badkey":
                err = await self.olm_send(mxid, dev, T_KEY[0], self.key_content(room_id, call, 7, key, claimed="FORGED"))
            else:
                r = await c.to_device(ToDeviceMessage(T_KEY[0], mxid, dev, self.key_content(room_id, call, 7, key)))
                err = "" if not hasattr(r, "status_code") else str(r)
            self.say("%s %s key=%s" % (cmd, err or "sent", key))
            return not err
        if cmd == "spy":
            ref, _, secs = rest.partition(":")
            r = await self.spy(self.room(ref), float(secs or 10))
            self.say(r)
            return r.startswith("spy video")
        if cmd == "capture":
            ref, _, secs = rest.partition(":")
            for l in await self.capture(self.room(ref), float(secs or 5)):
                self.say(l)
            return True
        if cmd == "event":
            parts = rest.split(":")
            room_id, typ, body = self.room(parts[0]), parts[1], ":".join(parts[2:])
            st, j = await self.http("PUT", "/_matrix/client/v3/rooms/%s/send/%s/%s" % (
                urllib.parse.quote(room_id), typ, secrets.token_hex(8)), json.loads(body))
            self.say("event %s %s" % (st, (j or {}).get("event_id") or j))
            return st == 200
        if cmd == "sleep":
            await asyncio.sleep(float(rest))
            return True
        self.say("unknown step %s" % line)
        return False

    async def serve_conn(self, r, w):
        try:
            steps = json.loads((await r.readline()).decode())
        except Exception:
            w.close()
            return
        self.out = w
        rc = 0
        for s in steps:
            try:
                ok = await self.step(s)
            except Exception as e:
                self.say("%s error %r" % (s.partition(":")[0], e))
                ok = False
            if not ok:
                rc = 1
        try:
            w.write(("\x04 %d\n" % rc).encode())
            await w.drain()
            w.close()
        except Exception:
            pass
        self.out = None

    async def run(self):
        self.ready = asyncio.Event()
        try:
            os.unlink(sock_path(self.profile))
        except FileNotFoundError:
            pass
        server = await asyncio.start_unix_server(self.serve_conn, sock_path(self.profile))
        await self.login()
        asyncio.ensure_future(self.sync_loop())
        # the first sync's devices, then the steps
        await asyncio.sleep(1)
        self.ready.set()
        async with server:
            await self.stop.wait()


def main():
    if len(sys.argv) >= 3 and sys.argv[1] == "--serve":
        d = Daemon(sys.argv[2])
        sys.stderr = open(os.path.join(d.dir, "daemon.log"), "a", buffering=1)
        asyncio.run(d.run())
        return 0
    if len(sys.argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    return client_main(sys.argv[1], sys.argv[2:])


if __name__ == "__main__":
    sys.exit(main())
