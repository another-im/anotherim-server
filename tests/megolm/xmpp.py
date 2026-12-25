#!/usr/bin/env python3
"""The plain XMPP side of tests/megolm.sh's rig: one session of a user of
another.test, over tests/xmpp-client.py's stream and SASL2 (direct TLS on
another.test:5223, Bind 2 with the resource tag RESOURCE), for what
libtacky's device does not do by itself.

  xmpp.py JID PASSWORD/RESOURCE STEP...

  disco:TO              disco#info asked of TO: `disco result` or `disco error`
  claim:JID:DEVICE      megolm-0 §4.1's <claim/> of one key of DEVICE to the
                        account JID: `claimed DEVICE KEYID fallback=0|1` or
                        `missing DEVICE` or `claim refused CONDITION,...`
  named:TO              whether TO's disco#info names the claim service
                        (megolm/0#claim): `claim service named=0|1`
  plain:ROOM/NICK:BODY  joins ROOM, sends BODY there as a plain groupchat
                        message and waits 30 s for its error:
                        `refused CONDITION,...`, or `not refused`
"""

import importlib.util, sys, time, uuid
from xml.sax.saxutils import escape, quoteattr

spec = importlib.util.spec_from_file_location("xc", "/rig-xmpp-client.py")
xc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(xc)
HOST = "another.test"
NS = "https://ns.another.im/megolm/0"
MESSAGE, ERROR = xc.q(xc.NS_CLIENT, "message"), xc.q(xc.NS_CLIENT, "error")


def ask(s, payload, to):
    return xc.ask(s, payload, "k%d" % time.time_ns(), "get", to)


def step(s, line):
    cmd, _, rest = line.partition(":")
    if cmd == "disco":
        r = ask(s, "<query xmlns='http://jabber.org/protocol/disco#info'/>", rest)
        print("disco %s" % r.get("type"))
    elif cmd == "named":
        r = ask(s, "<query xmlns='http://jabber.org/protocol/disco#info'/>", rest)
        if r.get("type") != "result":
            print("disco %s" % r.get("type"))
        else:
            print("claim service named=%d" % any(f.get("var") == NS + "#claim" for f in r.iter("{http://jabber.org/protocol/disco#info}feature")))
    elif cmd == "claim":
        to, dev = rest.split(":")
        r = ask(s, "<claim xmlns='%s'><key device=%s/></claim>" % (NS, quoteattr(dev)), to)
        for k in r.find("{%s}claim" % NS) if r.get("type") == "result" else []:
            if k.tag.endswith("}key"):
                print("claimed %s %s fallback=%s" % (k.get("device"), k.get("id"), k.get("fallback")))
            else:
                print("missing %s" % k.get("device"))
        if r.get("type") == "error":
            print("claim refused %s" % ",".join(c.tag.split("}")[-1] for c in r.find(ERROR) if not c.tag.endswith("}text")))
    elif cmd == "plain":
        target, body = rest.split(":", 1)
        room = target.partition("/")[0]
        s.write("<presence to=%s><x xmlns='http://jabber.org/protocol/muc'/></presence>" % quoteattr(target))
        time.sleep(3)
        s.write("<message to=%s type='groupchat' id='plain'><body>%s</body></message>" % (quoteattr(room), escape(body)))
        deadline = time.time() + 30
        while time.time() < deadline:
            el = s.read(timeout=deadline - time.time())
            if el is None:
                break
            if el.tag == MESSAGE and el.get("type") == "error" and el.get("from", "").partition("/")[0] == room:
                print("refused %s" % ",".join(c.tag.split("}")[-1] for c in el.find(ERROR)))
                break
        else:
            el = None
        if el is None:
            print("not refused")
        s.write("<presence type='unavailable' to=%s/>" % quoteattr(target))
    else:
        raise SystemExit("unknown step %s" % line)
    sys.stdout.flush()


def main():
    jid, (password, _, resource) = sys.argv[1], sys.argv[2].partition("/")
    s, _ = xc.sasl2_password(HOST, 5223, jid, password, str(uuid.uuid5(uuid.NAMESPACE_DNS, jid + "/" + resource)))
    s.write("<presence/>")
    try:
        for line in sys.argv[3:]:
            step(s, line)
    finally:
        s.close()


main()
