#!/usr/bin/env python3
"""A signed federation request to another.test:8448, as synapse.test: run
in the Synapse container (its signing key, its signedjson), for the rig's
checks of the gateway's endpoints themselves (tests/matrix.sh).

  fed.py METHOD PATH [BODY] [ORIGIN-OVERRIDE] [DESTINATION-OVERRIDE]
  fed.py pdu ROOM-VERSION EVENT-JSON

The second form makes EVENT-JSON (without hashes and signatures) an event
signed by synapse.test, as Synapse signs its own, and sends it alone in a
transaction (PUT /send): for the checks that need an event Synapse itself
would not send (one its auth rules reject now, say).

BODY is JSON (or `-` for none, or `@pad:N` for an empty transaction padded
to N bytes, beyond what a command line holds); with a DESTINATION-OVERRIDE the header
names another destination than another.test (the request is still sent
there). Prints `STATUS BODY` on one line. The certificate is verified
against the rig's CA.
"""

import json, ssl, sys, urllib.error, urllib.request

import signedjson.key, signedjson.sign

with open("/data/synapse.test.signing.key") as f:
    key = signedjson.key.read_signing_keys(f)[0]
if sys.argv[1] == "pdu":
    from synapse.api.room_versions import KNOWN_ROOM_VERSIONS
    from synapse.crypto.event_signing import add_hashes_and_signatures
    event = json.loads(sys.argv[3])
    add_hashes_and_signatures(KNOWN_ROOM_VERSIONS[sys.argv[2]], event, "synapse.test", key)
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
r = urllib.request.Request("https://another.test:8448" + path, data=data, method=method,
                           headers={"Authorization": auth, "Content-Type": "application/json"})
try:
    with urllib.request.urlopen(r, context=ctx, timeout=30) as resp:
        print(resp.status, resp.read().decode())
except urllib.error.HTTPError as e:
    print(e.code, e.read().decode())
