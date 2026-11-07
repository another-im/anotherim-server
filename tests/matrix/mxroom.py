#!/usr/bin/env python3
"""mx.py (with mxmedia.py's steps) and the room steps of the rooms block
(tests/matrix/rooms.sh):

  mxroom.py USER STEP...

Every mx.py and mxmedia.py step, and

  power:ROOM:MXID:LEVEL   MXID's power level set in the room's power levels
  kickr:ROOM:MXID:REASON  a kick with a reason
  ban:ROOM:MXID[:REASON]  a ban
  topic:ROOM:TEXT         m.room.topic
  name:ROOM:TEXT          m.room.name
  avatar:ROOM             a small PNG uploaded and made the room's
                          m.room.avatar; prints `avatar MXC SHA1`
  displayname:NAME        the user's display name (Synapse updates her
                          m.room.member in her rooms)
  private:NAME            an invite-only room, named NAME (no alias)
  waitinvite:SECONDS      wait for an invite, not joining it; prints
                          `invited ROOMID`

An event is rendered as mx.py renders it, with `name=N` (m.room.name),
`users=U:L,...` (m.room.power_levels), `reason=R` and `displayname=D`
(m.room.member) and `alias=A` (m.room.canonical_alias) before its id.
"""

import asyncio, hashlib, sys

import aiohttp

import mx
import mxmedia
from nio import RoomCreateResponse, RoomPreset, RoomVisibility

_render = mx.render


def render(src):
    line = _render(src)
    c = src.get("content") or {}
    t = src.get("type")
    extra = []
    if t == "m.room.name":
        extra.append("name=%s" % c.get("name"))
    if t == "m.room.power_levels":
        extra.append("users=%s" % ",".join("%s:%s" % kv for kv in sorted((c.get("users") or {}).items())))
    if t == "m.room.member":
        if c.get("reason"):
            extra.append("reason=%s" % c["reason"])
        if c.get("displayname"):
            extra.append("displayname=%s" % c["displayname"])
    if t == "m.room.canonical_alias":
        extra.append("alias=%s" % c.get("alias"))
    if extra:
        head, sep, tail = line.rpartition(" id=")
        line = "%s %s%s%s" % (head, " ".join(extra), sep, tail)
    return line


mx.render = render
_step = mx.step


async def put_state(s, ref, typ, content):
    r = await s.client.room_put_state(s.room(ref), typ, content)
    print("state %s %s" % (typ, type(r).__name__))
    if not hasattr(r, "event_id"):
        s.failed = True


async def step(s, line):
    cmd, _, rest = line.partition(":")
    c = s.client
    if cmd == "power":
        ref, rest2 = rest.split(":", 1)
        mxid, level = rest2.rsplit(":", 1)
        r = await c.room_get_state_event(s.room(ref), "m.room.power_levels")
        content = dict(getattr(r, "content", None) or {})
        users = dict(content.get("users") or {})
        users[mxid] = int(level)
        content["users"] = users
        await put_state(s, ref, "m.room.power_levels", content)
    elif cmd == "kickr":
        ref, rest2 = rest.split(":", 1)
        mxid, reason = rest2.rsplit(":", 1)
        r = await c.room_kick(s.room(ref), mxid, reason=reason)
        print("kick %s" % type(r).__name__)
    elif cmd == "ban":
        ref, rest2 = rest.split(":", 1)
        parts = rest2.split(":")
        mxid, reason = ":".join(parts[:2]), ":".join(parts[2:])
        r = await c.room_ban(s.room(ref), mxid, reason=reason or None)
        print("ban %s" % type(r).__name__)
    elif cmd == "topic":
        ref, text = rest.split(":", 1)
        await put_state(s, ref, "m.room.topic", {"topic": text})
    elif cmd == "name":
        ref, text = rest.split(":", 1)
        await put_state(s, ref, "m.room.name", {"name": text})
    elif cmd == "avatar":
        data = mxmedia.png(16)
        auth = {"Authorization": "Bearer %s" % c.access_token}
        async with aiohttp.ClientSession() as http:
            async with http.post("%s/_matrix/media/v3/upload" % mx.HS, params={"filename": "avatar.png"},
                                 data=data, headers=dict(auth, **{"Content-Type": "image/png"})) as r:
                if r.status != 200:
                    raise SystemExit("upload: %s %s" % (r.status, await r.text()))
                mxc = (await r.json())["content_uri"]
        print("avatar %s %s" % (mxc, hashlib.sha1(data).hexdigest()))
        await put_state(s, rest, "m.room.avatar", {"url": mxc, "info": {"mimetype": "image/png", "size": len(data)}})
    elif cmd == "displayname":
        r = await c.set_displayname(rest)
        print("displayname %s" % type(r).__name__)
    elif cmd == "waitinvite":
        deadline = asyncio.get_event_loop().time() + float(rest)
        while not s.st.get("invites") and asyncio.get_event_loop().time() < deadline:
            await s.sync_once(2000)
        if not s.st.get("invites"):
            print("timeout invite")
            s.failed = True
        else:
            print("invited %s" % s.st["invites"].pop(0))
    elif cmd == "private":
        r = await c.room_create(visibility=RoomVisibility.private, name=rest, preset=RoomPreset.private_chat)
        if not isinstance(r, RoomCreateResponse):
            raise SystemExit("private: %s" % r)
        s.st["rooms"][rest] = r.room_id
        print("room %s" % r.room_id)
    else:
        return await _step(s, line)
    s.save()
    sys.stdout.flush()


mx.step = step

if __name__ == "__main__":
    asyncio.run(mx.main(sys.argv[1], sys.argv[2:]))
