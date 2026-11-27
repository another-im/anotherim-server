#!/usr/bin/env python3
"""The Matrix side of the rig's end-to-end block (tests/matrix/device.sh): one
device of a synapse.test user, with matrix-nio's end-to-end encryption
(Olm, Megolm, over vodozemac), against ann's libtacky device behind the
gateway fork.

  mxdev.py PROFILE STEP...

PROFILE is USER or USER@N: USER's local part on synapse.test (password
`pw-USER`), N a device of theirs (bob and bob@2 are two devices of
@bob:synapse.test). The first run registers the user (or logs in, for a
second device) and uploads the device's keys; the session -- the access
token, the device, nio's crypto store (Olm account, sessions, Megolm
sessions), the sync position, the rooms named so far and the events seen
but not yet expected -- is kept in /tmp/mxdev-PROFILE/, so a later run
carries on where the last one stopped. Steps are `:`-separated, the last
field may hold colons; a ROOM is a name an earlier step gave (`dm`, a
`room` step's NAME, `invited`) or a room id; an EVENT an event id, `last`
(the last send's) or `seen` (the last expect's).

  dm:MXID                 an ENCRYPTED direct chat with MXID (is_direct,
                          trusted_private_chat, m.room.encryption in the
                          initial state), named `dm`
  plaindm:MXID            the same without encryption, named `plaindm`
  room:NAME               an encrypted public room #NAME:synapse.test, named NAME
  invite:ROOM:MXID | kick:ROOM:MXID | leave:ROOM | join:ROOM
  accept:SECONDS          wait for an invite and join it, named `invited`
  history:ROOM            the room's last 50 events from /messages (a remote
                          room backfilled over federation), kept for expect
  send:ROOM:BODY          an m.text (Megolm in an encrypted room): `sent EVENT`
  sendn:ROOM:PREFIX:N     N of them
  event:ROOM:TYPE:JSON    a room event of TYPE with the JSON content
                          (m.call.*; Megolm in an encrypted room)
  image:ROOM:NAME         an encrypted m.image (EncryptedFile, the bytes
                          uploaded to Synapse): `uploaded MXC SHA256 SIZE`
  download:EVENT          the media of a seen event fetched and decrypted:
                          `downloaded SHA256 SIZE` (the plaintext's)
  redact:ROOM:EVENT
  expect:ROOM:REGEX:SECONDS   sync until an event of ROOM, rendered as one
                          line, matches REGEX: prints it, or `timeout REGEX`
  count:ROOM:REGEX:N:SECONDS
  sessions:ROOM:SENDER    `sessions N` the distinct Megolm session ids of
                          SENDER's events seen in ROOM so far, `session SID
                          COUNT FIRST..LAST` per session (the bodies), and
                          `most N` the most events one session carried
  keys:MXID               /keys/query for MXID through Synapse: `device ID
                          selfsigned=0|1 xsigned=0|1`, `master KEY`,
                          `self_signing KEY signed_by_master=0|1`, each
                          signature checked here
  devices:MXID            the devices nio tracks for MXID: `device ID`
  xsign                   this user's cross-signing keys made and uploaded
                          (master, self-signing), this device signed
  blacklist:MXID:DEVICE   nio stops sharing room keys with that device
  unblacklist:MXID:DEVICE
  withheld:ROOM:MXID:DEVICE   an m.room_key.withheld m.blacklisted for the
                          room's current outbound session to that device
  sas-respond:SECONDS[:mismatch]  wait for an m.key.verification.request
                          to this device and run m.sas.v1 as the responder;
                          prints `sas emoji=.. decimal=..` then `sas done
                          verified=KEYIDS` (or `sas cancelled CODE`)
  sas-request:MXID:DEVICE:SECONDS[:mismatch]  the same as the requester
  name:NAME:ROOM_ID        NAME for a room this device's user is in (joined by
                          another device of theirs)
  sleep:SECONDS

An event is rendered `TYPE from=SENDER [body=BODY] [msgtype=T]
[call_id=C] [relates=REL:EVENT] [membership=M state_key=K] [redacts=E]
[enc=megolm session=SID] [utd] [redacted] id=EVENT`; an m.room.encrypted
event nio cannot open yet is `utd` and tried again on every sync.
"""

import asyncio, base64, hashlib, json, os, re, sys, time

import aiohttp
import vodozemac
from nio import (AsyncClient, AsyncClientConfig, JoinError, LoginResponse, MegolmEvent,
                 RegisterResponse, RoomCreateResponse, RoomPreset, RoomSendResponse,
                 RoomVisibility, ToDeviceMessage, UploadResponse)
from nio.crypto.attachments import decrypt_attachment
from nio.crypto.sas import Sas as NioSas

HS = os.environ.get("MX_HOMESERVER", "http://synapse.test:8008")
SERVER = "synapse.test"
ENC = {"type": "m.room.encryption", "state_key": "",
       "content": {"algorithm": "m.megolm.v1.aes-sha2"}}


def mxid_split(text):
    """'@user:server:REST' as ('@user:server', 'REST'): an MXID holds a colon."""
    parts = text.split(":")
    return ":".join(parts[:2]), ":".join(parts[2:])


def canonical(obj):
    return json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode()


def unpadded(b):
    return base64.b64encode(b).decode().rstrip("=")


def verify_sig(obj, user, keyid, pub):
    """obj's signature by USER's KEYID under the Ed25519 PUB (base64)."""
    sig = ((obj.get("signatures") or {}).get(user) or {}).get(keyid)
    if not sig or not pub:
        return False
    o = {k: v for k, v in obj.items() if k not in ("signatures", "unsigned")}
    try:
        vodozemac.Ed25519PublicKey.from_base64(pub).verify_signature(
            canonical(o), vodozemac.Ed25519Signature.from_base64(sig))
        return True
    except Exception:
        return False


class Ed:
    """An Ed25519 key of our own (the cross-signing keys), pycryptodome's."""

    def __init__(self, seed=None):
        from Crypto.PublicKey import ECC
        self.key = ECC.construct(curve="Ed25519", seed=seed) if seed else ECC.generate(curve="Ed25519")
        self.seed = self.key.seed
        self.pub = unpadded(self.key.public_key().export_key(format="raw"))

    def sign(self, obj, user):
        from Crypto.Signature import eddsa
        o = {k: v for k, v in obj.items() if k not in ("signatures", "unsigned")}
        sig = unpadded(eddsa.new(self.key, "rfc8032").sign(canonical(o)))
        obj.setdefault("signatures", {}).setdefault(user, {})["ed25519:" + self.pub] = sig
        return obj


class Session:
    def __init__(self, profile):
        self.profile = profile
        self.user, _, self.n = profile.partition("@")
        self.mxid = "@%s:%s" % (self.user, SERVER)
        self.dir = "/tmp/mxdev-%s" % profile.replace("@", "-")
        os.makedirs(self.dir, exist_ok=True)
        self.path = os.path.join(self.dir, "session.json")
        try:
            with open(self.path) as f:
                self.st = json.load(f)
        except FileNotFoundError:
            self.st = {"rooms": {}, "backlog": {}, "since": None, "pending": {}, "sessions": {}}
        cfg = AsyncClientConfig(encryption_enabled=True, store_sync_tokens=False)
        self.client = AsyncClient(HS, self.mxid, device_id=self.st.get("device"),
                                  store_path=self.dir, config=cfg)
        self.failed = False
        self.td = []    # to-device events not yet taken by a SAS step
        self.synced = False

    def save(self):
        with open(self.path, "w") as f:
            json.dump(self.st, f)

    async def login(self):
        c = self.client
        if self.st.get("token"):
            c.restore_login(self.mxid, self.st["device"], self.st["token"])
        else:
            pw = "pw-" + self.user
            r = await c.register(self.user, pw, device_name="rig " + self.profile) if not self.n else None
            if not isinstance(r, RegisterResponse):
                r = await c.login(pw, device_name="rig " + self.profile)
                if not isinstance(r, LoginResponse):
                    raise SystemExit("login %s: %s" % (self.profile, r))
            self.st["token"], self.st["device"] = c.access_token, c.device_id
            self.save()
        if c.should_upload_keys:
            await c.keys_upload()
        await self.sync_once(0)

    async def http(self, method, path, body=None):
        async with aiohttp.ClientSession() as h:
            async with h.request(method, HS + path, json=body,
                                 headers={"Authorization": "Bearer " + self.client.access_token}) as r:
                return r.status, await r.json(content_type=None)

    def room(self, ref):
        return self.st["rooms"].get(ref, ref)

    def event(self, ref):
        return self.st.get(ref) if ref in ("last", "seen") else ref

    def render(self, src, ev=None):
        c = src.get("content") or {}
        typ = src.get("type", "?")
        parts = [typ, "from=%s" % src.get("sender")]
        if "body" in c:
            parts.append("body=%s" % str(c["body"]).replace("\n", "\\n"))
        if c.get("msgtype") and c.get("msgtype") != "m.text":
            parts.append("msgtype=%s" % c["msgtype"])
        if c.get("call_id"):
            parts.append("call_id=%s" % c["call_id"])
        if typ.startswith("m.call.") and c.get("reason"):
            parts.append("reason=%s" % c["reason"])
        if typ == "m.call.select_answer":
            parts.append("selected=%s" % c.get("selected_party_id"))
        rel = c.get("m.relates_to") or {}
        if rel:
            parts.append("relates=%s:%s" % (rel.get("rel_type") or "reply",
                                            rel.get("event_id") or (rel.get("m.in_reply_to") or {}).get("event_id")))
            if rel.get("key"):
                parts.append("key=%s" % rel["key"])
        if "m.new_content" in c:
            parts.append("new=%s" % c["m.new_content"].get("body"))
        if typ == "m.room.member":
            parts.append("membership=%s state_key=%s" % (c.get("membership"), src.get("state_key")))
        if typ == "m.room.redaction":
            parts.append("redacts=%s" % (src.get("redacts") or c.get("redacts")))
        if c.get("file") or c.get("url"):
            parts.append("media=%s" % ((c.get("file") or {}).get("url") or c.get("url")))
        if ev is not None and getattr(ev, "decrypted", False):
            parts.append("enc=megolm session=%s" % getattr(ev, "session_id", "?"))
        if typ == "m.room.encrypted":
            parts.append("utd session=%s" % c.get("session_id"))
        if (src.get("unsigned") or {}).get("redacted_because"):
            parts.append("redacted")
        parts.append("id=%s" % src.get("event_id"))
        return " ".join(parts)

    def keep(self, room_id, src, ev):
        line = self.render(src, ev)
        self.st["backlog"].setdefault(room_id, []).append(line)
        if ev is not None and getattr(ev, "decrypted", False):
            self.st["sessions"].setdefault(room_id, []).append(
                [src.get("sender"), getattr(ev, "session_id", "?"), (src.get("content") or {}).get("body", "")])
        # the media of an event, for download
        c = src.get("content") or {}
        if c.get("file") or c.get("url"):
            self.st.setdefault("media", {})[src.get("event_id")] = c

    async def sync_once(self, timeout_ms):
        c = self.client
        # the first sync of a run asks the full state: nio keeps no rooms
        # across runs, only the crypto store, so its rooms (members,
        # encryption) are learnt again; the timeline still starts at since
        full = not self.synced
        self.synced = True
        r = await c.sync(timeout=0 if full else timeout_ms, since=self.st.get("since"), full_state=full,
                         sync_filter={"room": {"timeline": {"limit": 100}}})
        if not hasattr(r, "next_batch"):
            print("sync error %s" % r, file=sys.stderr)
            await asyncio.sleep(1)
            return
        self.st["since"] = r.next_batch
        for ev in r.to_device_events:
            src = getattr(ev, "source", None) or {}
            self.td.append(src)
        if c.should_upload_keys:
            await c.keys_upload()
        if c.should_query_keys:
            await c.keys_query()
        for room_id, info in r.rooms.join.items():
            for ev in info.timeline.events:
                if isinstance(ev, MegolmEvent):
                    self.st["pending"].setdefault(room_id, []).append(ev.source)
                    self.keep(room_id, ev.source, None)
                    continue
                src = dict(ev.source)
                if getattr(ev, "decrypted", False):
                    # the decrypted event's own type and content
                    src = dict(src)
                    dec = getattr(ev, "source", {})
                    src.update(dec)
                self.keep(room_id, src, ev)
        for room_id, info in r.rooms.invite.items():
            inv = self.st.setdefault("invites", [])
            if room_id not in inv:
                inv.append(room_id)
        # what could not be read before, tried again
        for room_id, evs in list(self.st["pending"].items()):
            left = []
            for src in evs:
                try:
                    m = MegolmEvent.from_dict(dict(src, room_id=room_id))
                    m.room_id = room_id
                    d = c.decrypt_event(m)
                except Exception:
                    d = None
                if d is None or isinstance(d, MegolmEvent) or not getattr(d, "decrypted", False):
                    left.append(src)
                else:
                    s2 = dict(src)
                    s2.update(d.source)
                    self.keep(room_id, s2, d)
            self.st["pending"][room_id] = left
        self.save()

    async def expect(self, room_ref, regex, seconds, n=1):
        room_id = self.room(room_ref)
        pat = re.compile(regex)
        deadline = time.time() + seconds
        found = []
        while True:
            keep = []
            for line in self.st["backlog"].get(room_id, []):
                if len(found) < n and pat.search(line):
                    found.append(line)
                else:
                    keep.append(line)
            self.st["backlog"][room_id] = keep
            self.save()
            if len(found) >= n or time.time() >= deadline:
                return found
            await self.sync_once(int(min(3, max(0.1, deadline - time.time())) * 1000))

    async def send(self, room_id, typ, content):
        c = self.client
        if room_id not in c.rooms:
            await self.sync_once(0)
        room = c.rooms.get(room_id)
        if room is not None and room.encrypted:
            if c.should_query_keys:
                await c.keys_query()
            if not room.members_synced:
                await c.joined_members(room_id)
        r = await c.room_send(room_id, typ, content, ignore_unverified_devices=True)
        if not isinstance(r, RoomSendResponse):
            raise SystemExit("send: %s" % r)
        self.st["last"] = r.event_id
        return r.event_id

    # ---- to-device, for SAS
    async def to_device(self, typ, mxid, device, content):
        r = await self.client.to_device(ToDeviceMessage(typ, mxid, device, content))
        return r

    async def next_td(self, types, txn, seconds):
        deadline = time.time() + seconds
        while True:
            for i, src in enumerate(self.td):
                c = src.get("content") or {}
                if src.get("type") in types and (txn is None or c.get("transaction_id") == txn):
                    del self.td[i]
                    return src
            if time.time() >= deadline:
                return None
            await self.sync_once(int(min(3, max(0.1, deadline - time.time())) * 1000))


SAS_MACS = ["hkdf-hmac-sha256.v2", "org.matrix.msc3783.hkdf-hmac-sha256"]


async def sas_run(s, role, seconds, mismatch, peer=None, peer_dev=None):
    """m.sas.v1 to-device with ann's device, as RESPONDER or REQUESTER."""
    me, mydev = s.mxid, s.client.device_id
    if role == "responder":
        req = await s.next_td(("m.key.verification.request",), None, seconds)
        if req is None:
            print("sas timeout request")
            return False
        rc = req["content"]
        txn, peer, peer_dev = rc["transaction_id"], req["sender"], rc["from_device"]
        print("sas request from=%s device=%s methods=%s" % (peer, peer_dev, ",".join(rc.get("methods", []))))
        await s.to_device("m.key.verification.ready", peer, peer_dev,
                          {"transaction_id": txn, "from_device": mydev, "methods": ["m.sas.v1"]})
    else:
        txn = "rig%d" % int(time.time() * 1000)
        await s.to_device("m.key.verification.request", peer, peer_dev,
                          {"transaction_id": txn, "from_device": mydev, "methods": ["m.sas.v1"],
                           "timestamp": int(time.time() * 1000)})
        rd = await s.next_td(("m.key.verification.ready", "m.key.verification.cancel"), txn, seconds)
        if rd is None or rd["type"] != "m.key.verification.ready":
            print("sas no ready %s" % (rd and rd.get("content")))
            return False
        print("sas ready from=%s" % peer_dev)
    sas = vodozemac.Sas()
    ours = sas.public_key.to_base64()
    if role == "responder":
        st = await s.next_td(("m.key.verification.start", "m.key.verification.cancel"), txn, seconds)
        if st is None or st["type"] != "m.key.verification.start":
            print("sas no start %s" % (st and st.get("content")))
            return False
        sc = st["content"]
        mac = next((m for m in SAS_MACS if m in sc.get("message_authentication_codes", [])), None)
        print("sas start macs=%s" % ",".join(sc.get("message_authentication_codes", [])))
        if mac is None or "curve25519-hkdf-sha256" not in sc.get("key_agreement_protocols", []):
            await s.to_device("m.key.verification.cancel", peer, peer_dev,
                              {"transaction_id": txn, "code": "m.unknown_method", "reason": "no method"})
            print("sas cancelled m.unknown_method")
            return False
        start_canon = {k: v for k, v in sc.items()}
        commitment = unpadded(hashlib.sha256(ours.encode() + canonical(start_canon)).digest())
        await s.to_device("m.key.verification.accept", peer, peer_dev,
                          {"transaction_id": txn, "method": "m.sas.v1",
                           "key_agreement_protocol": "curve25519-hkdf-sha256", "hash": "sha256",
                           "message_authentication_code": mac, "short_authentication_string": ["decimal", "emoji"],
                           "commitment": commitment})
        k = await s.next_td(("m.key.verification.key", "m.key.verification.cancel"), txn, seconds)
        if k is None or k["type"] != "m.key.verification.key":
            print("sas no key %s" % (k and k.get("content")))
            return False
        theirs = k["content"]["key"]
        await s.to_device("m.key.verification.key", peer, peer_dev, {"transaction_id": txn, "key": ours})
        # the starter is them
        a_user, a_dev, a_key, b_user, b_dev, b_key = peer, peer_dev, theirs, me, mydev, ours
    else:
        start = {"transaction_id": txn, "from_device": mydev, "method": "m.sas.v1",
                 "key_agreement_protocols": ["curve25519-hkdf-sha256"], "hashes": ["sha256"],
                 "message_authentication_codes": SAS_MACS, "short_authentication_string": ["decimal", "emoji"]}
        await s.to_device("m.key.verification.start", peer, peer_dev, start)
        ac = await s.next_td(("m.key.verification.accept", "m.key.verification.cancel"), txn, seconds)
        if ac is None or ac["type"] != "m.key.verification.accept":
            print("sas no accept %s" % (ac and ac.get("content")))
            return False
        mac = ac["content"]["message_authentication_code"]
        commitment = ac["content"]["commitment"]
        await s.to_device("m.key.verification.key", peer, peer_dev, {"transaction_id": txn, "key": ours})
        k = await s.next_td(("m.key.verification.key", "m.key.verification.cancel"), txn, seconds)
        if k is None or k["type"] != "m.key.verification.key":
            print("sas no key %s" % (k and k.get("content")))
            return False
        theirs = k["content"]["key"]
        want = unpadded(hashlib.sha256(theirs.encode() + canonical(start)).digest())
        if want != commitment:
            print("sas commitment mismatch")
            return False
        a_user, a_dev, a_key, b_user, b_dev, b_key = me, mydev, ours, peer, peer_dev, theirs
    est = sas.diffie_hellman(vodozemac.Curve25519PublicKey.from_base64(theirs))
    info = "|".join(["MATRIX_KEY_VERIFICATION_SAS", a_user, a_dev, a_key, b_user, b_dev, b_key, txn])
    b = est.bytes(info)
    emoji = ",".join(NioSas.emoji[i][0] for i in b.emoji_indices)
    print("sas emoji=%s decimal=%s" % (emoji, ",".join(str(d) for d in b.decimals)))
    if mismatch:
        await s.to_device("m.key.verification.cancel", peer, peer_dev,
                          {"transaction_id": txn, "code": "m.mismatched_sas", "reason": "the emoji did not match"})
        print("sas cancelled m.mismatched_sas")
        return True

    def macinfo(fu, fd, tu, td, kid):
        return "MATRIX_KEY_VERIFICATION_MAC" + fu + fd + tu + td + txn + kid

    calc = est.calculate_mac if mac != "hkdf-hmac-sha256" else est.calculate_mac_invalid_base64
    our_keys = {"ed25519:" + mydev: s.client.olm.account.identity_keys["ed25519"]}
    xs = s.st.get("xsign")
    if xs:
        our_keys["ed25519:" + xs["master_pub"]] = xs["master_pub"]
    macs = {kid: calc(v, macinfo(me, mydev, peer, peer_dev, kid)) for kid, v in our_keys.items()}
    keys_mac = calc(",".join(sorted(our_keys)), macinfo(me, mydev, peer, peer_dev, "KEY_IDS"))
    await s.to_device("m.key.verification.mac", peer, peer_dev,
                      {"transaction_id": txn, "mac": macs, "keys": keys_mac})
    print("sas mac sent keys=%s" % ",".join(sorted(our_keys)))
    m = await s.next_td(("m.key.verification.mac", "m.key.verification.cancel"), txn, seconds)
    if m is None or m["type"] != "m.key.verification.mac":
        print("sas no mac %s" % (m and m.get("content")))
        if m is not None:
            print("sas cancelled %s" % m["content"].get("code"))
        return False
    mc = m["content"]
    # their keys as Synapse serves them
    st, q = await s.http("POST", "/_matrix/client/v3/keys/query", {"device_keys": {peer: []}})
    dk = ((q.get("device_keys") or {}).get(peer) or {})
    known = {}
    if peer_dev in dk:
        known["ed25519:" + peer_dev] = dk[peer_dev]["keys"].get("ed25519:" + peer_dev)
    mk = (q.get("master_keys") or {}).get(peer)
    if mk:
        for kid, v in mk.get("keys", {}).items():
            known[kid] = v
    ids = sorted(mc.get("mac", {}))
    try:
        est.verify_mac(",".join(ids), macinfo(peer, peer_dev, me, mydev, "KEY_IDS"), mc["keys"])
    except Exception:
        print("sas key list mac bad")
        return False
    verified = []
    for kid in ids:
        if kid not in known:
            continue
        try:
            est.verify_mac(known[kid], macinfo(peer, peer_dev, me, mydev, kid), mc["mac"][kid])
            verified.append(kid)
        except Exception:
            print("sas mac bad %s" % kid)
            return False
    await s.to_device("m.key.verification.done", peer, peer_dev, {"transaction_id": txn})
    d = await s.next_td(("m.key.verification.done", "m.key.verification.cancel"), txn, seconds)
    mpub = next(iter(mk["keys"].values())) if mk else ""
    print("sas done verified=%s master=%d theirs_done=%d" % (
        ",".join(verified), int(bool(mpub) and ("ed25519:" + mpub) in verified),
        int(d is not None and d["type"] == "m.key.verification.done")))
    return bool(verified)


async def xsign(s):
    """Our cross-signing: master and self-signing made, uploaded, our device signed."""
    me = s.mxid
    master, ssk = Ed(), Ed()
    mk = {"user_id": me, "usage": ["master"], "keys": {"ed25519:" + master.pub: master.pub}}
    master.sign(mk, me)
    sk = {"user_id": me, "usage": ["self_signing"], "keys": {"ed25519:" + ssk.pub: ssk.pub}}
    master.sign(sk, me)
    body = {"master_key": mk, "self_signing_key": sk}
    st, r = await s.http("POST", "/_matrix/client/v3/keys/device_signing/upload", body)
    if st == 401:
        body["auth"] = {"type": "m.login.password", "session": r.get("session"),
                        "identifier": {"type": "m.id.user", "user": s.user}, "password": "pw-" + s.user}
        st, r = await s.http("POST", "/_matrix/client/v3/keys/device_signing/upload", body)
    print("device_signing %d" % st)
    st2, q = await s.http("POST", "/_matrix/client/v3/keys/query", {"device_keys": {me: [s.client.device_id]}})
    dk = q["device_keys"][me][s.client.device_id]
    dk.pop("unsigned", None)
    sigs = {k: v for k, v in dk.get("signatures", {}).items()}
    dk["signatures"] = {}
    ssk.sign(dk, me)
    sig = dk["signatures"][me]
    dk["signatures"] = sigs
    dk["signatures"].setdefault(me, {}).update(sig)
    st3, r3 = await s.http("POST", "/_matrix/client/v3/keys/signatures/upload", {me: {s.client.device_id: dk}})
    print("signatures %d %s" % (st3, json.dumps(r3.get("failures") or {})))
    s.st["xsign"] = {"master_pub": master.pub, "ssk_pub": ssk.pub,
                     "master": base64.b64encode(master.seed).decode(), "ssk": base64.b64encode(ssk.seed).decode()}
    s.save()
    print("xsign master=%s" % master.pub)


async def step(s, line):
    cmd, _, rest = line.partition(":")
    c = s.client
    if cmd in ("dm", "plaindm"):
        r = await c.room_create(is_direct=True, invite=[rest], preset=RoomPreset.trusted_private_chat,
                                initial_state=[ENC] if cmd == "dm" else [])
        if not isinstance(r, RoomCreateResponse):
            raise SystemExit("%s: %s" % (cmd, r))
        s.st["rooms"][cmd] = r.room_id
        print("room %s" % r.room_id)
    elif cmd == "room":
        r = await c.room_create(visibility=RoomVisibility.public, alias=rest, name=rest,
                                preset=RoomPreset.public_chat, initial_state=[ENC])
        if not isinstance(r, RoomCreateResponse):
            raise SystemExit("room: %s" % r)
        s.st["rooms"][rest] = r.room_id
        print("room %s" % r.room_id)
    elif cmd in ("invite", "kick"):
        ref, _, mxid = rest.partition(":")
        r = await (c.room_invite if cmd == "invite" else c.room_kick)(s.room(ref), mxid)
        print("%s %s" % (cmd, type(r).__name__))
    elif cmd == "join":
        r = await c.join(s.room(rest))
        if isinstance(r, JoinError):
            print("join error %s" % r.message)
            s.failed = True
            return
        s.st["rooms"].setdefault(rest, r.room_id)
        # an invite to the room joined here (by its alias) is no longer
        # pending: a later accept takes the next one, not this one
        if r.room_id in s.st.get("invites", []):
            s.st["invites"].remove(r.room_id)
        print("joined %s" % r.room_id)
    elif cmd == "leave":
        r = await c.room_leave(s.room(rest))
        print("left %s" % type(r).__name__)
    elif cmd == "accept":
        deadline = time.time() + float(rest)
        while not s.st.get("invites") and time.time() < deadline:
            await s.sync_once(2000)
        if not s.st.get("invites"):
            print("timeout invite")
            s.failed = True
            return
        room_id = s.st["invites"].pop(0)
        for _ in range(10):
            r = await c.join(room_id)
            if not isinstance(r, JoinError):
                break
            await asyncio.sleep(1)
        s.st["rooms"]["invited"] = room_id
        print("joined %s" % room_id)
    elif cmd == "history":
        room_id = s.room(rest)
        r = await c.room_messages(room_id, limit=50)
        chunk = getattr(r, "chunk", None)
        if chunk is None:
            print("history error %s" % r)
            s.failed = True
            return
        have = set(s.st["backlog"].get(room_id, []))
        for ev in reversed(chunk):
            if isinstance(ev, MegolmEvent):
                try:
                    d = c.decrypt_event(ev)
                except Exception:
                    d = None
                if d is not None and getattr(d, "decrypted", False):
                    ev = d
                else:
                    s.st["pending"].setdefault(room_id, []).append(ev.source)
            src = dict(ev.source)
            line = s.render(src, ev if getattr(ev, "decrypted", False) else None)
            if line not in have:
                s.keep(room_id, src, ev if getattr(ev, "decrypted", False) else None)
        s.save()
        print("history %d" % len(chunk))
    elif cmd in ("send", "sendn"):
        if cmd == "send":
            ref, _, body = rest.partition(":")
            bodies = [body]
        else:
            ref, prefix, n = rest.split(":", 2)
            bodies = ["%s %d" % (prefix, i) for i in range(1, int(n) + 1)]
        for body in bodies:
            ev = await s.send(s.room(ref), "m.room.message", {"msgtype": "m.text", "body": body})
            print("sent %s" % ev)
    elif cmd == "event":
        ref, typ, js = rest.split(":", 2)
        ev = await s.send(s.room(ref), typ, json.loads(js))
        print("sent %s" % ev)
    elif cmd == "image":
        ref, _, name = rest.partition(":")
        data = bytes(range(256)) * 40 + name.encode()
        r, keys = await c.upload(lambda *a: data, content_type="image/png", filename=name,
                                 encrypt=True, filesize=len(data))
        if not isinstance(r, UploadResponse):
            raise SystemExit("upload: %s" % r)
        f = dict(keys)
        f["url"] = r.content_uri
        content = {"msgtype": "m.image", "body": name, "file": f,
                   "info": {"mimetype": "image/png", "size": len(data), "w": 16, "h": 16}}
        ev = await s.send(s.room(ref), "m.room.message", content)
        print("uploaded %s %s %d" % (r.content_uri, hashlib.sha256(data).hexdigest(), len(data)))
        print("sent %s" % ev)
    elif cmd == "download":
        evid = s.event(rest)
        content = (s.st.get("media") or {}).get(evid)
        if not content:
            print("download error no media for %s" % evid)
            s.failed = True
            return
        f = content.get("file")
        url = f["url"] if f else content["url"]
        server, mid = url[len("mxc://"):].split("/", 1)
        st, data = None, None
        async with aiohttp.ClientSession() as h:
            async with h.get("%s/_matrix/client/v1/media/download/%s/%s" % (HS, server, mid),
                             headers={"Authorization": "Bearer " + c.access_token}) as r:
                st, data = r.status, await r.read()
        if st != 200:
            print("download error %s %s" % (st, data[:200]))
            s.failed = True
            return
        if f:
            try:
                data = decrypt_attachment(data, f["key"]["k"], f["hashes"]["sha256"], f["iv"])
            except Exception as e:
                print("download error decrypt %s" % e)
                s.failed = True
                return
        print("downloaded %s %d" % (hashlib.sha256(data).hexdigest(), len(data)))
    elif cmd == "redact":
        ref, ev = rest.split(":", 1)
        r = await c.room_redact(s.room(ref), s.event(ev), reason="rig")
        print("redacted %s" % type(r).__name__)
    elif cmd in ("expect", "count"):
        ref, rest2 = rest.split(":", 1)
        if cmd == "expect":
            regex, secs = rest2.rsplit(":", 1)
            n = 1
        else:
            regex, n, secs = rest2.rsplit(":", 2)
            n = int(n)
        found = await s.expect(ref, regex, float(secs), n)
        if cmd == "expect":
            if found:
                m = re.search(r" id=(\S+)$", found[0])
                if m:
                    s.st["seen"] = m.group(1)
                print(found[0])
            else:
                print("timeout %s" % regex)
                for l in s.st["backlog"].get(s.room(ref), [])[-5:]:
                    print("  seen: %s" % l)
                s.failed = True
        else:
            print("count %d" % len(found))
            if len(found) < n:
                s.failed = True
        s.save()
    elif cmd == "sessions":
        ref, _, sender = rest.partition(":")
        rows = [x for x in s.st["sessions"].get(s.room(ref), []) if x[0] == sender]
        order = []
        for _, sid, body in rows:
            if sid not in order:
                order.append(sid)
        print("sessions %d" % len(order))
        most = 0
        for sid in order:
            bodies = [b for _, x, b in rows if x == sid]
            most = max(most, len(bodies))
            print("session %s %d %s..%s" % (sid, len(bodies), bodies[0].replace(" ", "_"), bodies[-1].replace(" ", "_")))
        print("most %d" % most)
    elif cmd == "keys":
        st, q = await s.http("POST", "/_matrix/client/v3/keys/query", {"device_keys": {rest: []}})
        if st != 200:
            print("keys error %s %s" % (st, q))
            s.failed = True
            return
        dk = (q.get("device_keys") or {}).get(rest) or {}
        mk = (q.get("master_keys") or {}).get(rest)
        sk = (q.get("self_signing_keys") or {}).get(rest)
        mpub = next(iter(mk["keys"].values())) if mk else None
        spub = next(iter(sk["keys"].values())) if sk else None
        if mk:
            print("master %s selfsigned=%d" % (mpub, int(verify_sig(mk, rest, "ed25519:" + mpub, mpub))))
        if sk:
            print("self_signing %s signed_by_master=%d" % (spub, int(bool(mpub) and verify_sig(sk, rest, "ed25519:" + mpub, mpub))))
        for dev, d in sorted(dk.items()):
            ed = d.get("keys", {}).get("ed25519:" + dev)
            print("device %s selfsigned=%d xsigned=%d" % (
                dev, int(verify_sig(d, rest, "ed25519:" + dev, ed)),
                int(bool(spub) and verify_sig(d, rest, "ed25519:" + spub, spub))))
        if not dk:
            print("no devices %s" % json.dumps(q.get("failures") or {}))
    elif cmd == "devices":
        await s.sync_once(0)
        if c.should_query_keys:
            await c.keys_query()
        for d in c.device_store.active_user_devices(rest):
            print("device %s" % d.id)
    elif cmd == "xsign":
        await xsign(s)
    elif cmd == "blacklist":
        mxid, dev = mxid_split(rest)
        await s.sync_once(0)
        if c.should_query_keys:
            await c.keys_query()
        d = c.device_store[mxid].get(dev) if mxid in c.device_store.users else None
        if d is None:
            print("blacklist error no device %s" % dev)
            s.failed = True
            return
        c.blacklist_device(d)
        print("blacklisted %s" % dev)
    elif cmd == "unblacklist":
        mxid, dev = mxid_split(rest)
        d = c.device_store[mxid].get(dev) if mxid in c.device_store.users else None
        if d is not None:
            c.unblacklist_device(d)
        print("unblacklisted %s" % dev)
    elif cmd == "withheld":
        ref, _, more = rest.partition(":")
        mxid, dev = mxid_split(more)
        room_id = s.room(ref)
        sess = c.olm.outbound_group_sessions.get(room_id)
        if sess is None:
            print("withheld error no outbound session")
            s.failed = True
            return
        r = await s.to_device("m.room_key.withheld", mxid, dev, {
            "algorithm": "m.megolm.v1.aes-sha2", "room_id": room_id, "session_id": sess.id,
            "sender_key": c.olm.account.identity_keys["curve25519"], "code": "m.blacklisted",
            "reason": "You have been blocked by the user"})
        print("withheld %s %s" % (sess.id, type(r).__name__))
    elif cmd == "sas-respond":
        parts = rest.split(":")
        ok = await sas_run(s, "responder", float(parts[0]), len(parts) > 1 and parts[1] == "mismatch")
        if not ok:
            s.failed = True
    elif cmd == "sas-request":
        peer, more = mxid_split(rest)
        parts = more.split(":")
        ok = await sas_run(s, "requester", float(parts[1]), len(parts) > 2 and parts[2] == "mismatch",
                           peer=peer, peer_dev=parts[0])
        if not ok:
            s.failed = True
    elif cmd == "name":
        # a name for a room id this device did not join by a step of its own
        # (another device of the user's did): name:NAME:ROOMID
        name, _, room_id = rest.partition(":")
        s.st["rooms"][name] = room_id
        s.save()
        print("named %s %s" % (name, room_id))
    elif cmd == "sleep":
        await asyncio.sleep(float(rest))
    else:
        raise SystemExit("unknown step %s" % line)
    sys.stdout.flush()


async def main(profile, steps):
    s = Session(profile)
    try:
        await s.login()
        for line in steps:
            await step(s, line)
    finally:
        s.save()
        await s.client.close()
    if s.failed:
        raise SystemExit(1)


if __name__ == "__main__":
    asyncio.run(main(sys.argv[1], sys.argv[2:]))
