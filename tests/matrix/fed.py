#!/usr/bin/env python3
"""A signed federation request to another.test:8448, as synapse.test: run
in the Synapse container (its signing key, its signedjson), for the rig's
checks of the gateway's endpoints themselves (tests/matrix.sh).

  fed.py METHOD PATH [BODY] [ORIGIN-OVERRIDE] [DESTINATION-OVERRIDE]
  fed.py pdu ROOM-VERSION EVENT-JSON
  fed.py pdu-forged ROOM-VERSION EVENT-JSON BODY
  fed.py times N METHOD PATH [BODY] ...

The second form makes EVENT-JSON (without hashes and signatures) an event
signed by synapse.test, as Synapse signs its own, and sends it alone in a
transaction (PUT /send): for the checks that need an event Synapse itself
would not send (one its auth rules reject now, say). pdu-forged then
replaces the signed event's content.body with BODY, as a relaying server
forging another's message would (the id and the signature still verify,
the content hash does not). `times N` sends the same request N times and
prints a line for each.

BODY is JSON (or `-` for none, or `@pad:N` for an empty transaction padded
to N bytes, beyond what a command line holds); with a DESTINATION-OVERRIDE the header
names another destination than another.test (the request is still sent
there). Prints `STATUS BODY` on one line. The certificate is verified
against the rig's CA.
"""

import http.client, json, ssl, sys

import signedjson.key, signedjson.sign

with open("/data/synapse.test.signing.key") as f:
    key = signedjson.key.read_signing_keys(f)[0]
times = 1
if sys.argv[1] == "times":
    times = int(sys.argv[2])
    sys.argv[1:] = sys.argv[3:]
forged = None
if sys.argv[1] == "pdu-forged":
    forged = sys.argv[4]
    sys.argv[1:] = ["pdu"] + sys.argv[2:4]
if sys.argv[1] == "pdu":
    from synapse.api.room_versions import KNOWN_ROOM_VERSIONS
    from synapse.crypto.event_signing import add_hashes_and_signatures
    event = json.loads(sys.argv[3])
    add_hashes_and_signatures(KNOWN_ROOM_VERSIONS[sys.argv[2]], event, "synapse.test", key)
    if forged is not None:
        event["content"] = dict(event["content"], body=forged)
    txn = {"origin": "synapse.test", "origin_server_ts": event["origin_server_ts"],
           "pdus": [event], "edus": []}
    sys.argv[1:] = ["PUT", "/_matrix/federation/v1/send/rig-pdu-%d" % event["origin_server_ts"],
                    json.dumps(txn)]
method, path = sys.argv[1], sys.argv[2]
body = sys.argv[3] if len(sys.argv) > 3 and sys.argv[3] != "-" else None
origin = sys.argv[4] if len(sys.argv) > 4 and sys.argv[4] != "-" else "synapse.test"
dest = sys.argv[5] if len(sys.argv) > 5 else "another.test"
req = {"method": method, "uri": path, "origin": origin, "destination": dest}
data = None
if body is not None:
    if body.startswith("@pad:"):
        content = {"origin": origin, "origin_server_ts": 1, "pdus": [], "edus": [],
                   "padding": "a" * int(body[5:])}
    else:
        content = json.loads(body)
    req["content"] = content
    data = json.dumps(content).encode()
signed = signedjson.sign.sign_json(req, origin, key)
sig = signed["signatures"][origin]["ed25519:" + key.version]
auth = 'X-Matrix origin="%s",destination="%s",key="ed25519:%s",sig="%s"' % (origin, dest, key.version, sig)
ctx = ssl.create_default_context(cafile="/conf/ca.crt")


def attempt():
    """One request, over http.client so that an answer the server sends
    before it has read the body (413 for a body over the limit, then it
    closes) is still read when sending the rest fails."""
    conn = http.client.HTTPSConnection("another.test", 8448, context=ctx, timeout=30)
    try:
        conn.putrequest(method, path)
        conn.putheader("Authorization", auth)
        conn.putheader("Content-Type", "application/json")
        conn.putheader("Content-Length", str(len(data) if data is not None else 0))
        conn.endheaders()
        if data is not None:
            try:
                for i in range(0, len(data), 65536):
                    conn.send(data[i:i + 65536])
            except (BrokenPipeError, ConnectionResetError, ssl.SSLError):
                pass
        resp = conn.getresponse()
        return "%d %s" % (resp.status, resp.read().decode())
    finally:
        conn.close()


# a connection the server closed mid-request without an answer is tried
# again (twice), and a request that never gets one says so: the line is
# never empty (a block 7 check once saw nothing at all)
for _ in range(times):
    out = None
    for _ in range(3):
        try:
            out = attempt()
            break
        except (OSError, http.client.HTTPException) as e:
            out = "000 %s" % e
    print(out)
