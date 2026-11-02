#!/usr/bin/env python3
"""mx.py with the file steps of the media block (tests/matrix/media.sh):

  mxmedia.py USER STEP...

Every mx.py step, and

  image:ROOM:NAME         a small PNG (random pixels) uploaded to Synapse
                          and sent as an m.image; prints `uploaded MXC
                          SHA256 SIZE` and `sent EVENTID`
  download:MXC            the file through Synapse's authenticated media
                          API (for a remote mxc Synapse fetches it over the
                          federation, /_matrix/federation/v1/media/download);
                          prints `downloaded SHA256 SIZE`, or `download
                          STATUS` (and the run exits 1)

An event with a file is rendered as mx.py renders any event, with
`msgtype=T url=MXC [mime=M] [size=N]` before its id.
"""

import asyncio, hashlib, os, struct, sys, zlib

import aiohttp
import mx
from nio import RoomSendResponse

_render = mx.render


def render(src):
    line = _render(src)
    c = src.get("content") or {}
    if isinstance(c.get("url"), str):
        info = c.get("info") or {}
        extra = "msgtype=%s url=%s" % (c.get("msgtype"), c["url"])
        if info.get("mimetype"):
            extra += " mime=%s" % info["mimetype"]
        if isinstance(info.get("size"), int):
            extra += " size=%d" % info["size"]
        head, sep, tail = line.rpartition(" id=")
        line = "%s %s%s%s" % (head, extra, sep, tail)
    return line


def png(side=8):
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    rows = b"".join(b"\0" + os.urandom(side * 3) for _ in range(side))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", side, side, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


mx.render = render
_step = mx.step


async def step(s, line):
    cmd, _, rest = line.partition(":")
    auth = {"Authorization": "Bearer %s" % s.client.access_token}
    if cmd == "image":
        ref, name = rest.split(":", 1)
        data = png()
        async with aiohttp.ClientSession() as http:
            async with http.post("%s/_matrix/media/v3/upload" % mx.HS, params={"filename": name}, data=data,
                                 headers=dict(auth, **{"Content-Type": "image/png"})) as r:
                if r.status != 200:
                    raise SystemExit("upload: %s %s" % (r.status, await r.text()))
                mxc = (await r.json())["content_uri"]
        print("uploaded %s %s %d" % (mxc, hashlib.sha256(data).hexdigest(), len(data)))
        r = await s.client.room_send(s.room(ref), "m.room.message",
                                     {"msgtype": "m.image", "body": name, "filename": name, "url": mxc,
                                      "info": {"mimetype": "image/png", "size": len(data), "w": 8, "h": 8}},
                                     ignore_unverified_devices=True)
        if not isinstance(r, RoomSendResponse):
            raise SystemExit("image: %s" % r)
        s.st["last"] = r.event_id
        s.save()
        print("sent %s" % r.event_id)
    elif cmd == "download":
        server_id = rest[len("mxc://"):] if rest.startswith("mxc://") else rest
        async with aiohttp.ClientSession() as http:
            async with http.get("%s/_matrix/client/v1/media/download/%s" % (mx.HS, server_id),
                                headers=auth, timeout=aiohttp.ClientTimeout(total=90)) as r:
                data = await r.read()
                if r.status != 200:
                    print("download %s %s" % (r.status, data[:200]))
                    s.failed = True
                else:
                    print("downloaded %s %d" % (hashlib.sha256(data).hexdigest(), len(data)))
    else:
        return await _step(s, line)
    sys.stdout.flush()


mx.step = step

if __name__ == "__main__":
    asyncio.run(mx.main(sys.argv[1], sys.argv[2:]))
