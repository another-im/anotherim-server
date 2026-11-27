#!/usr/bin/env python3
"""The Matrix side of the federation rig (tests/matrix.sh): one user of
synapse.test driven through Synapse's client API with matrix-nio.

  mx.py USER STEP...

USER is a local part on synapse.test; its password is `pw-USER`. The first
run registers the user (open registration) and logs in; the session (the
access token, the device, the sync position, the rooms named so far and
the events seen but not yet expected) is kept in /tmp/mx-USER.json, so a
later run carries on where the last one stopped. Each STEP is one of the
following, `:`-separated (the last field may hold colons); a ROOM is a
name given to a room by an earlier step (`dm`, a create's NAME, `invited`)
or a room id or alias; an EVENT is an event id, `last` (the event the
last send step made) or `seen` (the last expect's). Every step prints one line per result.

  dm:MXID                 a direct chat with MXID (is_direct invite,
                          trusted_private_chat), named `dm`
  create:NAME[:TOPIC]     a public room with the alias #NAME:synapse.test,
                          named NAME
  invite:ROOM:MXID        invite MXID
  kick:ROOM:MXID          kick MXID
  ids:ROOM                `id TYPE STATEKEY EVENTID` per state event, and
                          `version V`
  join:ROOM               join ROOM (an alias or id, through federation)
  accept:SECONDS          wait for an invite and join it; the room is named
                          `invited`; prints `joined ROOMID`
  leave:ROOM
  history:ROOM            the room's last 50 events from /messages, as a
                          client opening it fetches them (for a remote room,
                          its server backfills them over federation), kept
                          for the expect steps
  send:ROOM:BODY          an m.text; prints `sent EVENTID`
  sendn:ROOM:PREFIX:N     N m.text messages `PREFIX 1` .. `PREFIX N`
  edit:ROOM:EVENT:BODY    an m.replace of EVENT
  react:ROOM:EVENT:KEY    an m.reaction annotation
  redact:ROOM:EVENT
  typing:ROOM:on|off
  read:ROOM:EVENT         an m.read receipt
  expect:ROOM:REGEX:SECONDS
                          sync until an event of ROOM, rendered as one line
                          (below), matches REGEX; prints the line, or
                          `timeout REGEX` (the run then exits 1, after its
                          other steps); the event is then
                          `seen` as an EVENT
  count:ROOM:REGEX:N:SECONDS
                          sync until N events of ROOM match REGEX, then
                          print `count N`; on timeout print the number seen
                          and exit 1
  reject:SECONDS          wait for an invite and decline it (a leave sent
                          through the inviting server: make_leave and
                          send_leave); prints `rejected ROOMID CLASS`
  members:ROOM            `member MXID MEMBERSHIP` per member
  profile:MXID            `profile DISPLAYNAME` (over federation for a
                          remote user)
  state:ROOM:TYPE         the content of the state event TYPE (state key "")
  sleep:SECONDS

An event is rendered as `TYPE from=SENDER [body=BODY] [relates=REL:EVENT]
[key=KEY] [membership=M state_key=K] [redacts=EVENT] id=EVENT`; an
ephemeral one as `typing users=A,B` or `receipt EVENT USER`.
"""

import asyncio, json, os, re, sys, time

from nio import (AsyncClient, JoinError, LoginResponse, RegisterResponse,
                 RoomCreateResponse, RoomPreset, RoomSendResponse, RoomVisibility,
                 InviteMemberEvent)

HS = os.environ.get("MX_HOMESERVER", "http://synapse.test:8008")
SERVER = "synapse.test"


class Session:
    def __init__(self, user):
        self.user = user
        self.mxid = "@%s:%s" % (user, SERVER)
        self.path = "/tmp/mx-%s.json" % user
        try:
            with open(self.path) as f:
                self.st = json.load(f)
        except FileNotFoundError:
            self.st = {"rooms": {}, "backlog": {}, "since": None}
        self.client = AsyncClient(HS, self.mxid)
        self.failed = False     # an expect or count that did not hold

    def save(self):
        with open(self.path, "w") as f:
            json.dump(self.st, f)

    async def login(self):
        if self.st.get("token"):
            self.client.restore_login(self.mxid, self.st["device"], self.st["token"])
            return
        pw = "pw-" + self.user
        r = await self.client.register(self.user, pw)
        if not isinstance(r, RegisterResponse):
            r = await self.client.login(pw, device_name="rig")
            if not isinstance(r, LoginResponse):
                raise SystemExit("login %s: %s" % (self.mxid, r))
        self.st["token"], self.st["device"] = self.client.access_token, self.client.device_id
        self.save()

    def room(self, ref):
        return self.st["rooms"].get(ref, ref)

    def event(self, ref):
        if ref in ("last", "seen"):
            return self.st.get(ref)
        return ref

    async def sync_once(self, timeout_ms):
        r = await self.client.sync(timeout=timeout_ms, since=self.st.get("since"),
                                   sync_filter={"room": {"timeline": {"limit": 100}}})
        if not hasattr(r, "next_batch"):
            print("sync error %s" % r, file=sys.stderr)
            await asyncio.sleep(1)
            return
        self.st["since"] = r.next_batch
        for room_id, info in r.rooms.join.items():
            lines = self.st["backlog"].setdefault(room_id, [])
            for ev in info.timeline.events:
                lines.append(render(ev.source))
            for ev in info.ephemeral:
                src = getattr(ev, "source", None) or {}
                typ = src.get("type") or type(ev).__name__
                if typ in ("m.typing", "TypingNoticeEvent"):
                    lines.append("typing users=%s" % ",".join(sorted(getattr(ev, "users", []) or src.get("content", {}).get("user_ids", []))))
                elif typ in ("m.receipt", "ReceiptEvent"):
                    for rc in getattr(ev, "receipts", []):
                        lines.append("receipt %s %s %s" % (rc.event_id, rc.user_id, rc.receipt_type))
        # a room left (a kick, a ban): its last events, the leave among them
        for room_id, info in r.rooms.leave.items():
            lines = self.st["backlog"].setdefault(room_id, [])
            for ev in info.timeline.events:
                lines.append(render(ev.source))
        for room_id, info in r.rooms.invite.items():
            inv = self.st.setdefault("invites", [])
            if room_id not in inv:
                inv.append(room_id)
        self.save()

    async def expect(self, room_ref, regex, seconds, n=1):
        room_id = self.room(room_ref)
        pat = re.compile(regex)
        deadline = time.time() + seconds
        found = []
        while True:
            lines = self.st["backlog"].get(room_id, [])
            keep = []
            for line in lines:
                if len(found) < n and pat.search(line):
                    found.append(line)
                else:
                    keep.append(line)
            self.st["backlog"][room_id] = keep
            self.save()
            if len(found) >= n or time.time() >= deadline:
                return found
            await self.sync_once(int(min(5, max(0.1, deadline - time.time())) * 1000))


def render(src):
    c = src.get("content") or {}
    parts = [src.get("type", "?"), "from=%s" % src.get("sender")]
    if "body" in c:
        parts.append("body=%s" % c["body"])
    rel = c.get("m.relates_to") or {}
    if rel:
        parts.append("relates=%s:%s" % (rel.get("rel_type") or "reply", rel.get("event_id") or (rel.get("m.in_reply_to") or {}).get("event_id")))
        if rel.get("key"):
            parts.append("key=%s" % rel["key"])
    if "m.new_content" in c:
        parts.append("new=%s" % c["m.new_content"].get("body"))
    if src.get("type") == "m.room.member":
        parts.append("membership=%s state_key=%s" % (c.get("membership"), src.get("state_key")))
        if c.get("is_direct"):
            parts.append("is_direct")
    if src.get("type") == "m.room.redaction":
        parts.append("redacts=%s" % (src.get("redacts") or c.get("redacts")))
    if src.get("type") == "m.room.topic":
        parts.append("topic=%s" % c.get("topic"))
    if (src.get("unsigned") or {}).get("redacted_because"):
        parts.append("redacted")
    parts.append("id=%s" % src.get("event_id"))
    return " ".join(parts)


async def step(s, line):
    cmd, _, rest = line.partition(":")
    c = s.client
    if cmd == "dm":
        r = await c.room_create(is_direct=True, invite=[rest], preset=RoomPreset.trusted_private_chat)
        if not isinstance(r, RoomCreateResponse):
            raise SystemExit("dm: %s" % r)
        s.st["rooms"]["dm"] = r.room_id
        print("room %s" % r.room_id)
    elif cmd == "create":
        name, _, topic = rest.partition(":")
        r = await c.room_create(visibility=RoomVisibility.public, alias=name, name=name,
                                topic=topic or None, preset=RoomPreset.public_chat)
        if not isinstance(r, RoomCreateResponse):
            raise SystemExit("create: %s" % r)
        s.st["rooms"][name] = r.room_id
        print("room %s" % r.room_id)
    elif cmd == "invite":
        ref, _, mxid = rest.partition(":")
        r = await c.room_invite(s.room(ref), mxid)
        print("invite %s" % type(r).__name__)
    elif cmd == "kick":
        ref, _, mxid = rest.partition(":")
        r = await c.room_kick(s.room(ref), mxid)
        print("kick %s" % type(r).__name__)
    elif cmd == "ids":
        r = await c.room_get_state(s.room(rest))
        for ev in getattr(r, "events", []):
            print("id %s %s %s" % (ev.get("type"), ev.get("state_key") or "-", ev.get("event_id")))
            if ev.get("type") == "m.room.create":
                print("version %s" % ev.get("content", {}).get("room_version", "1"))
    elif cmd == "join":
        r = await c.join(s.room(rest))
        if isinstance(r, JoinError):
            print("join error %s" % r.message)
            raise SystemExit(1)
        s.st["rooms"].setdefault(rest, r.room_id)
        print("joined %s" % r.room_id)
    elif cmd == "accept":
        deadline = time.time() + float(rest)
        while not s.st.get("invites") and time.time() < deadline:
            await s.sync_once(2000)
        if not s.st.get("invites"):
            print("timeout invite")
            raise SystemExit(1)
        room_id = s.st["invites"].pop(0)
        for _ in range(10):
            r = await c.join(room_id)
            if not isinstance(r, JoinError):
                break
            await asyncio.sleep(1)
        if isinstance(r, JoinError):
            print("join error %s" % r.message)
            raise SystemExit(1)
        s.st["rooms"]["invited"] = room_id
        print("joined %s" % room_id)
    elif cmd == "history":
        room_id = s.room(rest)
        r = await c.room_messages(room_id, limit=50)
        chunk = getattr(r, "chunk", None)
        if chunk is None:
            print("history error %s" % r)
            raise SystemExit(1)
        lines = s.st["backlog"].setdefault(room_id, [])
        for ev in reversed(chunk):
            line = render(ev.source)
            if line not in lines:
                lines.append(line)
        s.save()
        print("history %d" % len(chunk))
    elif cmd == "leave":
        r = await c.room_leave(s.room(rest))
        print("left %s" % type(r).__name__)
    elif cmd in ("send", "sendn"):
        if cmd == "send":
            ref, _, body = rest.partition(":")
            bodies = [body]
        else:
            ref, prefix, n = rest.split(":", 2)
            bodies = ["%s %d" % (prefix, i) for i in range(1, int(n) + 1)]
        for body in bodies:
            r = await c.room_send(s.room(ref), "m.room.message", {"msgtype": "m.text", "body": body},
                                  ignore_unverified_devices=True)
            if not isinstance(r, RoomSendResponse):
                raise SystemExit("send: %s" % r)
            s.st["last"] = r.event_id
            print("sent %s" % r.event_id)
    elif cmd == "edit":
        ref, ev, body = rest.split(":", 2)
        r = await c.room_send(s.room(ref), "m.room.message",
                              {"msgtype": "m.text", "body": "* " + body,
                               "m.new_content": {"msgtype": "m.text", "body": body},
                               "m.relates_to": {"rel_type": "m.replace", "event_id": s.event(ev)}})
        print("sent %s" % r.event_id)
    elif cmd == "react":
        ref, ev, key = rest.split(":", 2)
        r = await c.room_send(s.room(ref), "m.reaction",
                              {"m.relates_to": {"rel_type": "m.annotation", "event_id": s.event(ev), "key": key}})
        print("sent %s" % r.event_id)
    elif cmd == "redact":
        ref, ev = rest.split(":", 1)
        r = await c.room_redact(s.room(ref), s.event(ev))
        print("redacted %s" % type(r).__name__)
    elif cmd == "typing":
        ref, state = rest.split(":", 1)
        r = await c.room_typing(s.room(ref), state == "on", timeout=30000)
        print("typing %s" % type(r).__name__)
    elif cmd == "read":
        ref, ev = rest.split(":", 1)
        r = await c.room_read_markers(s.room(ref), s.event(ev), s.event(ev))
        print("read %s" % type(r).__name__)
    elif cmd in ("expect", "count"):
        if cmd == "expect":
            ref, rest2 = rest.split(":", 1)
            regex, secs = rest2.rsplit(":", 1)
            n = 1
        else:
            ref, rest2 = rest.split(":", 1)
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
                s.failed = True
        else:
            print("count %d" % len(found))
            if len(found) < n:
                s.failed = True
    elif cmd == "reject":
        deadline = time.time() + float(rest)
        while not s.st.get("invites") and time.time() < deadline:
            await s.sync_once(2000)
        if not s.st.get("invites"):
            print("timeout invite")
            raise SystemExit(1)
        room_id = s.st["invites"].pop(0)
        r = await c.room_leave(room_id)
        print("rejected %s %s" % (room_id, type(r).__name__))
    elif cmd == "profile":
        r = await c.get_displayname(rest)
        print("profile %s" % (getattr(r, "displayname", None) or r))
    elif cmd == "members":
        r = await c.joined_members(s.room(rest))
        for m in getattr(r, "members", []):
            print("member %s join" % m.user_id)
    elif cmd == "state":
        ref, typ = rest.split(":", 1)
        r = await c.room_get_state_event(s.room(ref), typ)
        print("state %s %s" % (typ, json.dumps(getattr(r, "content", None) or str(r), sort_keys=True)))
    elif cmd == "sleep":
        await asyncio.sleep(float(rest))
    else:
        raise SystemExit("unknown step %s" % line)
    sys.stdout.flush()


async def main(user, steps):
    s = Session(user)
    try:
        await s.login()
        for line in steps:
            await step(s, line)
    finally:
        s.save()
        await s.client.close()
    # the steps after a failed expect still run; the status says one failed
    if s.failed:
        raise SystemExit(1)


if __name__ == "__main__":
    asyncio.run(main(sys.argv[1], sys.argv[2:]))
