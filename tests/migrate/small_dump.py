"""A dump as an export of a Prosody makes it, whole by its sums, without a
server: small_dump.py DIR DOMAIN MESSAGES. One account, ann, password x."""
import hashlib, json, os, sys
from datetime import datetime, timezone

out, host, n = sys.argv[1], sys.argv[2], int(sys.argv[3])
os.makedirs(f"{out}/{host}")


def put(name, text):
    with open(f"{out}/{name}", "w") as f:
        f.write(text)


xml, xi = "<?xml version='1.0' encoding='UTF-8'?>\n", "xmlns='urn:xmpp:pie:0' xmlns:xi='http://www.w3.org/2001/XInclude'"
part = f"{host}/ann.mam.0001.xml"
stamps = [1672531200_000000 + i * 1000000 for i in range(10, 10 + n)]
rows = [f"<result xmlns='urn:xmpp:mam:2' id='m{i + 1}'><forwarded xmlns='urn:xmpp:forward:0'><delay xmlns='urn:xmpp:delay' "
        f"stamp='{datetime.fromtimestamp(t // 1000000, timezone.utc):%Y-%m-%dT%H:%M:%S}.000000Z'/>"
        f"<message xmlns='jabber:client' from='ann@{host}/p' to='bob@far.example'><body>{i + 1}</body></message></forwarded></result>" for i, t in enumerate(stamps)]
put("server-data.xml", f"{xml}<server-data {xi}><xi:include href='{host}.xml'/></server-data>\n")
put(f"{host}.xml", f"{xml}<host {xi} jid='{host}'><xi:include href='{host}/ann.xml'/></host>\n")
put(f"{host}/ann.xml", f"{xml}<user {xi} name='ann' password='x'>{'<xi:include href=%r/>' % 'ann.mam.0001.xml' if n else ''}</user>\n")
if n:
    put(part, f"{xml}<archive xmlns='urn:xmpp:pie:0#mam'>\n" + "\n".join(rows) + "\n</archive>\n")
put("owners.jsonl", json.dumps({"host": host, "owner": "ann", "room": False, "contacts": 0, "file": f"{host}/ann.xml", "parts": [part] if n else [], "n": n,
                                "sum": sum(t % 1000003 for t in stamps), "bytes": sum(map(len, rows)), "last": stamps[-1] if n else 0}) + "\n")
put("extras.jsonl", json.dumps({"host": host, "user": "ann"}) + "\n")
for name in ("rooms", "uploads", "pubsub"):
    put(f"{name}.jsonl", "")
put("manifest.json", json.dumps({"format": 1, "from": "a test", "time": 0, "hosts": {host: "accounts"},
                                 "counts": {host: {"accounts": 1, **({"messages": n} if n else {})}}, "left": {}}) + "\n")
names = sorted(os.path.relpath(os.path.join(d, f), out) for d, _, fs in os.walk(out) for f in fs)
put("SHA256SUMS", "".join(f"{hashlib.sha256(open(f'{out}/{f}', 'rb').read()).hexdigest()}  ./{f}\n" for f in names))
