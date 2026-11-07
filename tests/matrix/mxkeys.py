#!/usr/bin/env python3
"""The Matrix side of the rig's end-to-end keys block (tests/matrix/e2ekeys.sh):
a user of synapse.test (mx.py's session in /tmp/mx-USER.json: run mx.py
for the user first) asking Synapse's client API for keys, which Synapse
gets from another.test over federation.

  mxkeys.py USER STEP...

  query:MXID               POST /keys/query; per device `device MXID DEV
                           ed25519=KEY`, then `devices MXID D,...` and, when
                           there is one, `master MXID KEY`
  claim:MXID:DEV           POST /keys/claim; `claimed DEV ID fallback=0|1`
                           or `missing DEV`
  upload:N                 a fresh Olm account (vodozemac) as this session's
                           device: its device keys and N one-time keys;
                           prints `uploaded DEV ed25519=KEY`
"""

import json, sys, urllib.request

import vodozemac

HS = "http://synapse.test:8008"


def canonical(obj):
    o = {k: v for k, v in obj.items() if k not in ("signatures", "unsigned")}
    return json.dumps(o, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode()


def main(user, steps):
    with open("/tmp/mx-%s.json" % user) as f:
        st = json.load(f)
    mxid, token, device = "@%s:synapse.test" % user, st["token"], st["device"]

    def post(path, body):
        req = urllib.request.Request(HS + "/_matrix/client/v3" + path, data=json.dumps(body).encode(),
                                     method="POST", headers={"Authorization": "Bearer " + token,
                                                             "Content-Type": "application/json"})
        return json.loads(urllib.request.urlopen(req, timeout=60).read())

    ok = True
    for line in steps:
        cmd, _, rest = line.partition(":")
        if cmd == "query":
            r = post("/keys/query", {"device_keys": {rest: []}, "timeout": 30000})
            dks = r.get("device_keys", {}).get(rest, {})
            for dev, dk in sorted(dks.items()):
                print("device %s %s ed25519=%s" % (rest, dev, dk["keys"].get("ed25519:" + dev)))
            print("devices %s %s" % (rest, ",".join(sorted(dks)) or "-"))
            mk = r.get("master_keys", {}).get(rest)
            if mk:
                print("master %s %s" % (rest, list(mk["keys"].values())[0]))
            if r.get("failures"):
                print("failures %s" % json.dumps(r["failures"]))
        elif cmd == "claim":
            who, dev = rest.rsplit(":", 1)
            r = post("/keys/claim", {"one_time_keys": {who: {dev: "signed_curve25519"}}, "timeout": 30000})
            keys = r.get("one_time_keys", {}).get(who, {}).get(dev, {})
            if keys:
                kid, ko = next(iter(keys.items()))
                print("claimed %s %s fallback=%d" % (dev, kid, 1 if ko.get("fallback") else 0))
            else:
                print("missing %s %s" % (dev, json.dumps(r.get("failures", {}))))
                ok = False
        elif cmd == "upload":
            acc = vodozemac.Account()
            acc.generate_one_time_keys(int(rest))

            def sign(obj):
                obj.setdefault("signatures", {}).setdefault(mxid, {})["ed25519:" + device] = \
                    acc.sign(canonical(obj)).to_base64()
                return obj
            dk = sign({"user_id": mxid, "device_id": device,
                       "algorithms": ["m.olm.v1.curve25519-aes-sha2", "m.megolm.v1.aes-sha2"],
                       "keys": {"curve25519:" + device: acc.curve25519_key.to_base64(),
                                "ed25519:" + device: acc.ed25519_key.to_base64()}})
            otks = {"signed_curve25519:" + k: sign({"key": v.to_base64()}) for k, v in acc.one_time_keys.items()}
            r = post("/keys/upload", {"device_keys": dk, "one_time_keys": otks})
            print("uploaded %s ed25519=%s counts=%s" % (device, acc.ed25519_key.to_base64(),
                                                         json.dumps(r.get("one_time_key_counts"))))
        else:
            raise SystemExit("unknown step %s" % line)
        sys.stdout.flush()
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2:])
