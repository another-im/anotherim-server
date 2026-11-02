#!/usr/bin/env python3
"""mx.py with end-to-end encryption on (matrix-nio's Olm/Megolm), for the
end-to-end rooms block (tests/matrix/e2erooms.sh):

  mxe2e.py USER STEP...

The session is mx.py's, with nio's crypto store in /tmp/mx-USER-store (the
device's Olm account, uploaded at the first login). Every mx.py step, and

  encdm:MXID              a direct chat with MXID whose first state has
                          m.room.encryption (Megolm), named `dm`
  enccreate:NAME          a public room #NAME:synapse.test, encrypted from
                          its start, named NAME
  esend:ROOM:BODY         an m.text, Megolm-encrypted (the room key shared
                          to whatever devices the members have, unverified
                          ones included: ann's may be none); prints
                          `sent EVENTID`
  get:ROOM:EVENT          the event as the server serves it now: `event
                          TYPE content=JSON [redacted]`
  mark:NAME               the last expect's event, named NAME as an EVENT

Encrypted events are rendered as mx.py renders any (their type
m.room.encrypted when nio cannot open them).
"""

import asyncio, json, os, sys

import mx
from nio import AsyncClient, AsyncClientConfig, RoomCreateResponse, RoomPreset, RoomSendResponse, RoomVisibility

ENC_STATE = {"type": "m.room.encryption", "state_key": "",
             "content": {"algorithm": "m.megolm.v1.aes-sha2"}}

_init = mx.Session.__init__
_login = mx.Session.login


def init(self, user):
    _init(self, user)
    store = "/tmp/mx-%s-store" % user
    os.makedirs(store, exist_ok=True)
    self.client = AsyncClient(mx.HS, self.mxid, store_path=store,
                              config=AsyncClientConfig(encryption_enabled=True,
                                                       store_sync_tokens=False))


async def login(self):
    await _login(self)
    if self.client.olm is None:
        self.client.load_store()
    if self.client.should_upload_keys:
        await self.client.keys_upload()


_event = mx.Session.event


def event(self, ref):
    """`seen`, `last`, a name a mark step gave, or an event id."""
    return self.st.get("marks", {}).get(ref) or _event(self, ref)


mx.Session.__init__ = init
mx.Session.login = login
mx.Session.event = event
_step = mx.step


async def known(s, room_id, seconds=30):
    """Syncs until nio has the room's state (its encryption, its members)."""
    loop = asyncio.get_event_loop()
    deadline = loop.time() + seconds
    if room_id not in s.client.rooms:
        # nio keeps no room state across runs: a full sync (not the
        # session's own position, whose events stay for the expect steps)
        await s.client.sync(timeout=0, full_state=True,
                            sync_filter={"room": {"timeline": {"limit": 1}}})
    while room_id not in s.client.rooms and loop.time() < deadline:
        await s.sync_once(1000)
    return s.client.rooms.get(room_id)


async def step(s, line):
    cmd, _, rest = line.partition(":")
    c = s.client
    if cmd in ("encdm", "enccreate"):
        if cmd == "encdm":
            r = await c.room_create(is_direct=True, invite=[rest], preset=RoomPreset.trusted_private_chat,
                                    initial_state=[ENC_STATE])
            name = "dm"
        else:
            r = await c.room_create(visibility=RoomVisibility.public, alias=rest, name=rest,
                                    preset=RoomPreset.public_chat, initial_state=[ENC_STATE])
            name = rest
        if not isinstance(r, RoomCreateResponse):
            raise SystemExit("%s: %s" % (cmd, r))
        s.st["rooms"][name] = r.room_id
        s.save()
        print("room %s" % r.room_id)
    elif cmd == "esend":
        ref, _, body = rest.partition(":")
        room_id = s.room(ref)
        await known(s, room_id)
        if c.should_query_keys:
            await c.keys_query()
        r = await c.room_send(room_id, "m.room.message", {"msgtype": "m.text", "body": body},
                              ignore_unverified_devices=True)
        if not isinstance(r, RoomSendResponse):
            raise SystemExit("esend: %s" % r)
        s.st["last"] = r.event_id
        s.save()
        print("sent %s" % r.event_id)
    elif cmd == "mark":
        s.st.setdefault("marks", {})[rest] = s.st.get("seen")
        s.save()
        print("mark %s %s" % (rest, s.st.get("seen")))
    elif cmd == "get":
        ref, _, ev = rest.partition(":")
        r = await c.room_get_event(s.room(ref), s.event(ev))
        src = getattr(getattr(r, "event", None), "source", None)
        if src is None:
            print("get error %s" % r)
            s.failed = True
        else:
            print("event %s content=%s%s" % (src.get("type"), json.dumps(src.get("content"), sort_keys=True),
                                            " redacted" if (src.get("unsigned") or {}).get("redacted_because")
                                            else ""))
    else:
        return await _step(s, line)
    sys.stdout.flush()


mx.step = step

if __name__ == "__main__":
    asyncio.run(mx.main(sys.argv[1], sys.argv[2:]))
