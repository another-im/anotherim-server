#!/usr/bin/env python3
"""mx.py with the call steps of the Matrix calls block (tests/matrix/calls.sh):

  mxcall.py USER STEP...

Every mx.py step, and

  event:ROOM:TYPE:JSON    a room event TYPE with the content JSON (an
                          m.call.* event, unencrypted); prints `sent EVENTID`

An m.call.* event is rendered as mx.py renders any event, with
`call_id=ID` before its id.
"""

import asyncio, json, sys

import mx
from nio import RoomSendResponse

_render = mx.render


def render(src):
    line = _render(src)
    c = src.get("content") or {}
    if str(src.get("type", "")).startswith("m.call.") and "call_id" in c:
        head, sep, tail = line.rpartition(" id=")
        line = "%s call_id=%s%s%s" % (head, c["call_id"], sep, tail)
    return line


mx.render = render
_step = mx.step


async def step(s, line):
    cmd, _, rest = line.partition(":")
    if cmd != "event":
        return await _step(s, line)
    ref, typ, content = rest.split(":", 2)
    r = await s.client.room_send(s.room(ref), typ, json.loads(content), ignore_unverified_devices=True)
    if not isinstance(r, RoomSendResponse):
        raise SystemExit("event: %s" % r)
    s.st["last"] = r.event_id
    s.save()
    print("sent %s" % r.event_id)
    sys.stdout.flush()


mx.step = step

if __name__ == "__main__":
    asyncio.run(mx.main(sys.argv[1], sys.argv[2:]))
