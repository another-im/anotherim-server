#!/usr/bin/env python3
"""The XMPP side of the rig's end-to-end keys block (tests/matrix/e2ekeys.sh):
one session of a user of another.test (xmpp.py's), acting as a Matrix device
of urn:tacky:matrix-e2e:0 towards the gateway matrix.another.test, its keys
made with vodozemac (the client image's) as libtacky makes them.

  xmppkeys.py JID PASSWORD[/RESOURCE] STEP...

  register:DEVID[:REPLACES]  <device/>; prints `device ID USER STREAM_ID` or
                             `error CONDITION [APP]`
  upload:N                   a fresh Olm account's device keys (self-signed),
                             N one-time keys and a fallback key; prints
                             `count N ed25519=KEY` or the error
  tamper                     device keys whose curve25519 key was changed
                             after signing; prints the error
  signing                    master and self-signing keys (the self-signing
                             one signed by the master), the device keys
                             signed again by the self-signing key; prints
                             `signing master=KEY` or the error
  query:MXID[,MXID...]       <keys-query/>; per user `user MXID stream=S
                             fresh=F devices=D,... [master=KEY]`, and per
                             device `device MXID DEV ed25519=KEY`
  claim:MXID:DEV             <keys-claim/>; prints `claimed DEV ID fallback=F`
                             or `missing DEV`
"""

import base64, importlib.util, json, sys, time
from xml.sax.saxutils import escape, quoteattr

import vodozemac
from Crypto.PublicKey import ECC
from Crypto.Signature import eddsa

spec = importlib.util.spec_from_file_location("xmpp", "/rig/xmpp.py")
xm = importlib.util.module_from_spec(spec)
spec.loader.exec_module(xm)
xc = xm.xc
NS = "urn:tacky:matrix-e2e:0"
GW = "matrix.another.test"


def canonical(obj):
    o = {k: v for k, v in obj.items() if k not in ("signatures", "unsigned")}
    return json.dumps(o, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode()


def b64(raw):
    return base64.b64encode(raw).decode().rstrip("=")


def signed(obj, user, keyid, sig):
    obj.setdefault("signatures", {}).setdefault(user, {})[keyid] = sig
    return obj


class Keypair:
    """An Ed25519 key of its own (cross-signing), pycryptodome's."""
    def __init__(self):
        self.key = ECC.generate(curve="ed25519")
        self.pub = b64(self.key.public_key().export_key(format="raw"))

    def sign(self, obj, user):
        return signed(obj, user, "ed25519:" + self.pub, b64(eddsa.new(self.key, "rfc8032").sign(canonical(obj))))


class Device:
    def __init__(self, se):
        self.se = se
        self.user = None
        self.dev = None
        self.acc = None
        self.ssk = None

    def ask(self, type_, payload):
        return xc.ask(self.se.s, payload, "k%d" % time.time_ns(), type_, GW)

    def error(self, iq):
        err = next(c for c in iq if c.tag.endswith("}error"))
        names = [c.tag.split("}")[-1] for c in err if c.tag.split("}")[-1] != "text"]
        return "error " + " ".join(names)

    def sign(self, obj):
        return signed(obj, self.user, "ed25519:" + self.dev, self.acc.sign(canonical(obj)).to_base64())

    def device_keys(self):
        dk = {"user_id": self.user, "device_id": self.dev,
              "algorithms": ["m.olm.v1.curve25519-aes-sha2", "m.megolm.v1.aes-sha2"],
              "keys": {"curve25519:" + self.dev: self.acc.curve25519_key.to_base64(),
                       "ed25519:" + self.dev: self.acc.ed25519_key.to_base64()}}
        dk = self.sign(dk)
        if self.ssk:
            dk = self.ssk.sign(dk, self.user)
        return dk

    def upload(self, parts):
        body = "".join("<%s>%s</%s>" % (n, escape(json.dumps(j)), n) for n, j in parts)
        r = self.ask("set", "<keys-upload xmlns='%s'>%s</keys-upload>" % (NS, body))
        if r.get("type") != "result":
            return self.error(r)
        return "count %s ed25519=%s" % (r.find("{%s}keys-upload/{%s}count" % (NS, NS)).text,
                                        self.acc.ed25519_key.to_base64())


def step(d, line):
    cmd, _, rest = line.partition(":")
    if cmd == "register":
        dev, _, rep = rest.partition(":")
        r = d.ask("set", "<device xmlns='%s' id=%s name='rig'%s/>"
                  % (NS, quoteattr(dev), " replaces=%s" % quoteattr(rep) if rep else ""))
        if r.get("type") != "result":
            print(d.error(r))
            return False
        e = r.find("{%s}device" % NS)
        d.user, d.dev = e.get("user"), dev
        print("device %s %s %s" % (dev, d.user, e.get("stream_id")))
    elif cmd == "upload":
        d.acc = vodozemac.Account()
        d.acc.generate_one_time_keys(int(rest))
        d.acc.generate_fallback_key()
        otks = {"signed_curve25519:" + k: d.sign({"key": v.to_base64()}) for k, v in d.acc.one_time_keys.items()}
        fbk = {"signed_curve25519:" + k: d.sign({"key": v.to_base64(), "fallback": True})
               for k, v in d.acc.fallback_key.items()}
        d.acc.mark_keys_as_published()
        out = d.upload([("device-keys", d.device_keys()), ("one-time-keys", otks), ("fallback-keys", fbk)])
        print(out)
        return out.startswith("count")
    elif cmd == "tamper":
        dk = d.device_keys()
        dk["keys"]["curve25519:" + d.dev] = vodozemac.Account().curve25519_key.to_base64()
        print(d.upload([("device-keys", dk)]))
    elif cmd == "signing":
        master, d.ssk = Keypair(), Keypair()
        m = {"user_id": d.user, "usage": ["master"], "keys": {"ed25519:" + master.pub: master.pub}}
        s = master.sign({"user_id": d.user, "usage": ["self_signing"],
                         "keys": {"ed25519:" + d.ssk.pub: d.ssk.pub}}, d.user)
        r = d.ask("set", "<signing-keys xmlns='%s'><master>%s</master><self-signing>%s</self-signing></signing-keys>"
                  % (NS, escape(json.dumps(m)), escape(json.dumps(s))))
        if r.get("type") != "result":
            print(d.error(r))
            return False
        out = d.upload([("device-keys", d.device_keys())])
        print("signing master=%s (%s)" % (master.pub, out))
    elif cmd == "query":
        r = d.ask("get", "<keys-query xmlns='%s'>%s</keys-query>"
                  % (NS, "".join("<user id=%s/>" % quoteattr(u) for u in rest.split(","))))
        if r.get("type") != "result":
            print(d.error(r))
            return False
        for u in r.find("{%s}keys-query" % NS):
            obj = json.loads(u.text or "{}")
            dks = obj.get("device_keys", {})
            mk = obj.get("master_key")
            print("user %s stream=%s fresh=%s devices=%s%s"
                  % (u.get("id"), u.get("stream_id"), u.get("fresh"), ",".join(sorted(dks)) or "-",
                     " master=%s" % list(mk["keys"].values())[0] if mk else ""))
            for dev, dk in sorted(dks.items()):
                print("device %s %s ed25519=%s" % (u.get("id"), dev, dk["keys"].get("ed25519:" + dev)))
    elif cmd == "claim":
        user, dev = rest.rsplit(":", 1)
        r = d.ask("get", "<keys-claim xmlns='%s'><key user=%s device=%s algorithm='signed_curve25519'/></keys-claim>"
                  % (NS, quoteattr(user), quoteattr(dev)))
        if r.get("type") != "result":
            print(d.error(r))
            return False
        for k in r.find("{%s}keys-claim" % NS):
            if k.tag.endswith("}key"):
                print("claimed %s %s fallback=%s" % (k.get("device"), k.get("id"), k.get("fallback")))
            else:
                print("missing %s" % k.get("device"))
    else:
        raise SystemExit("unknown step %s" % line)
    sys.stdout.flush()
    return True


def main():
    jid, cred = sys.argv[1], sys.argv[2]
    password, _, resource = cred.partition("/")
    se = xm.Session(jid, password, resource or "rig")
    ok = True
    try:
        d = Device(se)
        for line in sys.argv[3:]:
            ok = step(d, line) is not False and ok
    finally:
        se.s.close()
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
