#!/usr/bin/env python3
"""mx.py with the to-device steps of the todevice block (tests/matrix/todevice.sh):

  mxtodevice.py USER STEP...

Every mx.py step, and

  whoami                  prints `device DEVICEID` (this session's device)
  todevice:TYPE:DEVICE:MXID JSON
                          a to-device message of TYPE to MXID's DEVICE
                          (`*`: every device) through Synapse's
                          sendToDevice (a space before the JSON); prints
                          `todevice sent TXN`
  expect-todevice:REGEX:SECONDS
                          sync until a to-device event, rendered
                          `todevice TYPE from=SENDER content=JSON` (keys
                          sorted), matches REGEX; prints it, or `timeout
                          REGEX` (and the run exits 1)

The sync of expect-todevice keeps the rooms' events for mx.py's expect
steps, as mx.py's own sync does.
"""

import asyncio, json, re, sys, time, uuid

import aiohttp
import mx

_step = mx.step


async def sync_raw(s, timeout_ms):
    params = {"timeout": str(timeout_ms), "filter": json.dumps({"room": {"timeline": {"limit": 100}}})}
    if s.st.get("since"):
        params["since"] = s.st["since"]
    async with aiohttp.ClientSession() as http:
        async with http.get("%s/_matrix/client/v3/sync" % mx.HS, params=params,
                            headers={"Authorization": "Bearer %s" % s.client.access_token},
                            timeout=aiohttp.ClientTimeout(total=timeout_ms / 1000 + 30)) as r:
            if r.status != 200:
                print("sync %s" % r.status, file=sys.stderr)
                await asyncio.sleep(1)
                return []
            body = await r.json()
    s.st["since"] = body.get("next_batch", s.st.get("since"))
    for room_id, info in ((body.get("rooms") or {}).get("join") or {}).items():
        lines = s.st["backlog"].setdefault(room_id, [])
        for ev in (info.get("timeline") or {}).get("events") or []:
            lines.append(mx.render(ev))
    s.save()
    return ["todevice %s from=%s content=%s" % (ev.get("type"), ev.get("sender"),
                                               json.dumps(ev.get("content"), sort_keys=True, separators=(",", ":")))
            for ev in (body.get("to_device") or {}).get("events") or []]


async def step(s, line):
    cmd, _, rest = line.partition(":")
    if cmd == "whoami":
        print("device %s" % s.client.device_id)
    elif cmd == "todevice":
        typ, dev, more = rest.split(":", 2)
        mxid, _, js = more.partition(" ")
        txn = "rig%s" % uuid.uuid4().hex
        async with aiohttp.ClientSession() as http:
            async with http.put("%s/_matrix/client/v3/sendToDevice/%s/%s" % (mx.HS, typ, txn),
                                json={"messages": {mxid: {dev: json.loads(js)}}},
                                headers={"Authorization": "Bearer %s" % s.client.access_token}) as r:
                if r.status != 200:
                    raise SystemExit("sendToDevice: %s %s" % (r.status, await r.text()))
        print("todevice sent %s" % txn)
    elif cmd == "expect-todevice":
        regex, secs = rest.rsplit(":", 1)
        pat = re.compile(regex)
        deadline = time.time() + float(secs)
        seen = []
        while time.time() < deadline:
            lines = await sync_raw(s, int(min(5, max(0.1, deadline - time.time())) * 1000))
            seen += lines
            hit = next((l for l in lines if pat.search(l)), None)
            if hit:
                print(hit)
                break
        else:
            print("timeout %s" % regex)
            for l in seen[-10:]:
                print("  seen: %s" % l)
            s.failed = True
    else:
        return await _step(s, line)
    sys.stdout.flush()


mx.step = step

if __name__ == "__main__":
    asyncio.run(mx.main(sys.argv[1], sys.argv[2:]))
