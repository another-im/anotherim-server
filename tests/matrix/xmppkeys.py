#!/usr/bin/env python3
"""The XMPP side of the rig's end-to-end keys block (tests/matrix/e2ekeys.sh):
one session of a user of another.test (xmpp.py's), acting as a device of
https://ns.another.im/megolm/0 (libtacky's docs/protocol/megolm-0.md): its
keys made with vodozemac (the client image's) as libtacky makes them and
published in the account's PEP, its device id §1.2's (the bare JID, the
resource, the Ed25519 key); the gateway reads them from there.

  xmppkeys.py JID PASSWORD[/RESOURCE] STEP...

  publish:N                  a fresh Olm account: its device item (§2.1: the
                             self-signed DeviceKeys and a fallback key) and N
                             one-time keys in the pool (§4.1); prints
                             `device ID USER ed25519=KEY` and `pool N`
  signing                    the cross-signing item (§2.2: master,
                             self-signing signed by the master, user-signing),
                             the device item published again signed by the
                             self-signing key; prints `signing master=KEY`
  retract[:ID]               the device's item (or ID's) retracted; prints
                             `retracted ID`
  pool                       the device's pool items now; prints `pool N`
  query:MXID[,MXID...]       the node's items of each user (ours: her bare
                             JID; a Matrix user's: u%srv@G); per user `user
                             MXID devices=D,... [master=KEY]`, per device
                             `device MXID DEV ed25519=KEY`
  claim:MXID:DEV             §4.1's <claim/> to the user's JID; prints
                             `claimed DEV ID fallback=F` or `missing DEV`
"""

import base64, hashlib, importlib.util, json, sys, time
from xml.sax.saxutils import escape, quoteattr

import vodozemac
from Crypto.PublicKey import ECC
from Crypto.Signature import eddsa

spec = importlib.util.spec_from_file_location("xmpp", "/rig/xmpp.py")
xm = importlib.util.module_from_spec(spec)
spec.loader.exec_module(xm)
xc = xm.xc
NS = "https://ns.another.im/megolm/0"
NS_PUBSUB = "http://jabber.org/protocol/pubsub"
OTK = NS + "#otk"
HOST = "another.test"
GW = "matrix.another.test"


def canonical(obj):
    o = {k: v for k, v in obj.items() if k not in ("signatures", "unsigned")}
    return json.dumps(o, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode()


def b64(raw):
    return base64.b64encode(raw).decode().rstrip("=")


def unb64(s):
    return base64.b64decode(s + "=" * (-len(s) % 4))


def signed(obj, user, keyid, sig):
    obj.setdefault("signatures", {}).setdefault(user, {})[keyid] = sig
    return obj


def enc(local):
    """§1.1's enc(L)."""
    keep = set(b"abcdefghijklmnopqrstuvwxyz0123456789._-/+")
    return "".join(chr(b) if b in keep else "=%02x" % b for b in local.encode())


def device_id(bare, resource, ed):
    """§1.2's id."""
    h = hashlib.sha256(b"another.im megolm 0 device\0" + bare.encode() + b"\0" + resource.encode() + b"\0" + ed)
    return base64.b32encode(h.digest()).decode()[:16]


def jid_of(mxid):
    local, _, server = mxid[1:].partition(":")
    return "%s@%s" % (local, HOST) if server == HOST else "%s%%%s@%s" % (local, server, GW)


class Keypair:
    """An Ed25519 key of its own (cross-signing), pycryptodome's."""
    def __init__(self):
        self.key = ECC.generate(curve="ed25519")
        self.pub = b64(self.key.public_key().export_key(format="raw"))

    def sign(self, obj, user):
        return signed(obj, user, "ed25519:" + self.pub, b64(eddsa.new(self.key, "rfc8032").sign(canonical(obj))))


def publish_options():
    return ("<publish-options><x xmlns='jabber:x:data' type='submit'>"
            "<field var='FORM_TYPE' type='hidden'><value>http://jabber.org/protocol/pubsub#publish-options</value></field>"
            "<field var='pubsub#access_model'><value>open</value></field>"
            "<field var='pubsub#persist_items'><value>true</value></field>"
            "<field var='pubsub#max_items'><value>1000</value></field>"
            "</x></publish-options>")


class Device:
    def __init__(self, se, bare, resource):
        self.se = se
        self.bare = bare
        self.resource = resource
        local, _, domain = bare.partition("@")
        self.user = "@%s:%s" % (enc(local), domain)
        self.dev = None
        self.acc = None
        self.ssk = None

    def ask(self, type_, payload, to):
        return xc.ask(self.se.s, payload, "k%d" % time.time_ns(), type_, to)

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
        dk["unsigned"] = {"device_display_name": "rig"}
        return dk

    def publish(self, node, item, payload):
        r = self.ask("set", "<pubsub xmlns='%s'><publish node=%s><item id=%s>%s</item></publish>%s</pubsub>"
                     % (NS_PUBSUB, quoteattr(node), quoteattr(item), payload, publish_options()), self.bare)
        if r.get("type") != "result":
            raise SystemExit("publish %s %s: %s" % (node, item, self.error(r)))

    def publish_device(self):
        fb = {"signed_curve25519:" + k: self.sign({"key": v.to_base64(), "fallback": True})
              for k, v in self.acc.fallback_key.items()}
        self.publish(NS, self.dev, "<device xmlns='%s' id=%s><keys>%s</keys><fallback>%s</fallback></device>"
                     % (NS, quoteattr(self.dev), escape(json.dumps(self.device_keys())), escape(json.dumps(fb))))

    def items(self, to, node):
        r = self.ask("get", "<pubsub xmlns='%s'><items node=%s/></pubsub>" % (NS_PUBSUB, quoteattr(node)), to)
        if r.get("type") != "result":
            return None, self.error(r)
        items = r.find("{%s}pubsub/{%s}items" % (NS_PUBSUB, NS_PUBSUB))
        return list(items) if items is not None else [], None


def step(d, line):
    cmd, _, rest = line.partition(":")
    if cmd == "publish":
        d.acc = vodozemac.Account()
        d.dev = device_id(d.bare, d.resource, unb64(d.acc.ed25519_key.to_base64()))
        d.acc.generate_one_time_keys(int(rest))
        d.acc.generate_fallback_key()
        d.publish_device()
        for k, v in d.acc.one_time_keys.items():
            kid = "signed_curve25519:" + k
            d.publish(OTK, "%s.%s" % (d.dev, kid), "<key xmlns='%s' device=%s id=%s>%s</key>"
                      % (NS, quoteattr(d.dev), quoteattr(kid), escape(json.dumps(d.sign({"key": v.to_base64()})))))
        d.acc.mark_keys_as_published()
        print("device %s %s ed25519=%s" % (d.dev, d.user, d.acc.ed25519_key.to_base64()))
        print("pool %s" % rest)
    elif cmd == "signing":
        master, d.ssk, usk = Keypair(), Keypair(), Keypair()
        m = {"user_id": d.user, "usage": ["master"], "keys": {"ed25519:" + master.pub: master.pub}}
        s = master.sign({"user_id": d.user, "usage": ["self_signing"],
                         "keys": {"ed25519:" + d.ssk.pub: d.ssk.pub}}, d.user)
        u = master.sign({"user_id": d.user, "usage": ["user_signing"],
                         "keys": {"ed25519:" + usk.pub: usk.pub}}, d.user)
        d.publish(NS, "cross-signing", "<cross-signing xmlns='%s'><master>%s</master><self-signing>%s</self-signing>"
                  "<user-signing>%s</user-signing></cross-signing>"
                  % (NS, escape(json.dumps(m)), escape(json.dumps(s)), escape(json.dumps(u))))
        d.publish_device()
        print("signing master=%s" % master.pub)
    elif cmd == "retract":
        dev = rest or d.dev
        r = d.ask("set", "<pubsub xmlns='%s'><retract node=%s notify='true'><item id=%s/></retract></pubsub>"
                  % (NS_PUBSUB, quoteattr(NS), quoteattr(dev)), d.bare)
        print("retracted %s" % dev if r.get("type") == "result" else d.error(r))
    elif cmd == "pool":
        items, err = d.items(d.bare, OTK)
        print("pool %d" % len([i for i in items or [] if (i.get("id") or "").startswith(d.dev + ".")]))
    elif cmd == "query":
        for mxid in rest.split(","):
            items, err = d.items(jid_of(mxid), NS)
            if err:
                print("user %s %s" % (mxid, err))
                continue
            devs, master = {}, None
            for it in items:
                el = next(iter(it), None)
                if el is None:
                    continue
                if el.tag == "{%s}device" % NS:
                    devs[it.get("id")] = json.loads(el.findtext("{%s}keys" % NS) or "{}")
                elif el.tag == "{%s}cross-signing" % NS:
                    mk = json.loads(el.findtext("{%s}master" % NS) or "{}")
                    master = list(mk.get("keys", {}).values())[0] if mk.get("keys") else None
            print("user %s devices=%s%s" % (mxid, ",".join(sorted(devs)) or "-",
                                            " master=%s" % master if master else ""))
            for dev, dk in sorted(devs.items()):
                print("device %s %s ed25519=%s" % (mxid, dev, dk.get("keys", {}).get("ed25519:" + dev)))
    elif cmd == "claim":
        user, dev = rest.rsplit(":", 1)
        r = d.ask("get", "<claim xmlns='%s'><key device=%s/></claim>" % (NS, quoteattr(dev)), jid_of(user))
        if r.get("type") != "result":
            print(d.error(r))
            return False
        for k in r.find("{%s}claim" % NS):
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
    resource = resource or "rig"
    se = xm.Session(jid, password, resource)
    ok = True
    try:
        # Bind 2 gives the resource the tag and a suffix: §1.2 is of the bound one
        d = Device(se, jid, (se.s.bound or "").partition("/")[2] or resource)
        for line in sys.argv[3:]:
            ok = step(d, line) is not False and ok
    finally:
        se.s.close()
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
