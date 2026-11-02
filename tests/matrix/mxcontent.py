#!/usr/bin/env python3
"""mx.py with the steps of the content block (tests/matrix/content.sh):

  mxcontent.py USER STEP...

Every mx.py step, and

  raw:ROOM:TYPE:JSON      an event of TYPE whose content is JSON, `{last}`
                          in it the last sent event and `{seen}` the last
                          expect's; prints `sent EVENTID`
  displayname:NAME        the user's display name
  avatar:NAME             a small PNG uploaded to Synapse as the user's
                          avatar; prints `avatar MXC SHA1`
  profilefull:MXID        `profile name=NAME avatar=MXC` (over federation
                          for a remote user)
  fetchmxc:MXC            the file through Synapse's authenticated media
                          API; prints `fetched SHA1 SIZE`

An event is rendered as mx.py renders it, with `msgtype=T`,
`mentions=MXID,..`, `mention-room`, `geo=URI`, `poll=QUESTION|ID:LABEL,..`,
`answers=ID,..`, `url=MXC` and `xmpp-id=ID` before its id.
"""

import asyncio, hashlib, json, sys

import aiohttp
import mx
import mxmedia
from nio import RoomSendResponse

_render = mx.render

T1767 = "org.matrix.msc1767.text"


def render(src):
    line = _render(src)
    c = src.get("content") or {}
    extra = []
    if c.get("msgtype"):
        extra.append("msgtype=%s" % c["msgtype"])
    m = c.get("m.mentions")
    if isinstance(m, dict):
        if m.get("user_ids"):
            extra.append("mentions=%s" % ",".join(m["user_ids"]))
        if m.get("room"):
            extra.append("mention-room")
    if c.get("geo_uri"):
        extra.append("geo=%s" % c["geo_uri"])
    p = c.get("org.matrix.msc3381.poll.start") or c.get("m.poll")
    if isinstance(p, dict):
        q = p.get("question") or {}
        extra.append("poll=%s|%s" % (q.get(T1767) or q.get("body"),
                                     ",".join("%s:%s" % (a.get("id"), a.get(T1767)) for a in p.get("answers", []))))
    r = c.get("org.matrix.msc3381.poll.response")
    if isinstance(r, dict):
        extra.append("answers=%s" % ",".join(r.get("answers", [])))
    if src.get("type") == "m.sticker" and c.get("url"):
        extra.append("url=%s" % c["url"])
    if c.get("net.process-one.xmpp-id"):
        extra.append("xmpp-id=%s" % c["net.process-one.xmpp-id"])
    if not extra:
        return line
    head, sep, tail = line.rpartition(" id=")
    return "%s %s%s%s" % (head, " ".join(extra), sep, tail)


mx.render = render
_step = mxmedia.step


async def step(s, line):
    cmd, _, rest = line.partition(":")
    c = s.client
    auth = {"Authorization": "Bearer %s" % c.access_token}
    if cmd == "raw":
        ref, typ, content = rest.split(":", 2)
        content = content.replace("{last}", s.st.get("last") or "").replace("{seen}", s.st.get("seen") or "")
        r = await c.room_send(s.room(ref), typ, json.loads(content), ignore_unverified_devices=True)
        if not isinstance(r, RoomSendResponse):
            raise SystemExit("raw: %s" % r)
        s.st["last"] = r.event_id
        s.save()
        print("sent %s" % r.event_id)
    elif cmd == "displayname":
        r = await c.set_displayname(rest)
        print("displayname %s" % type(r).__name__)
    elif cmd == "avatar":
        data = mxmedia.png()
        async with aiohttp.ClientSession() as http:
            async with http.post("%s/_matrix/media/v3/upload" % mx.HS, params={"filename": rest}, data=data,
                                 headers=dict(auth, **{"Content-Type": "image/png"})) as resp:
                mxc = (await resp.json())["content_uri"]
        r = await c.set_avatar(mxc)
        print("avatar %s %s %s" % (mxc, hashlib.sha1(data).hexdigest(), type(r).__name__))
    elif cmd == "profilefull":
        r = await c.get_profile(rest)
        print("profile name=%s avatar=%s" % (getattr(r, "displayname", None), getattr(r, "avatar_url", None)))
    elif cmd == "fetchmxc":
        server_id = rest[len("mxc://"):]
        async with aiohttp.ClientSession() as http:
            async with http.get("%s/_matrix/client/v1/media/download/%s" % (mx.HS, server_id), headers=auth,
                                timeout=aiohttp.ClientTimeout(total=90)) as resp:
                data = await resp.read()
                if resp.status != 200:
                    print("fetch %s" % resp.status)
                    s.failed = True
                else:
                    print("fetched %s %d" % (hashlib.sha1(data).hexdigest(), len(data)))
    else:
        return await _step(s, line)
    sys.stdout.flush()


mx.step = step

if __name__ == "__main__":
    asyncio.run(mx.main(sys.argv[1], sys.argv[2:]))
