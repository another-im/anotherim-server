#!/usr/bin/env python3
"""xmppcall.py with the steps of the end-to-end rooms block
(tests/matrix/e2erooms.sh):

  xmppe2e.py JID PASSWORD[/RESOURCE] STEP...

Every xmppcall.py step (its `event:TO:TYPE:JSON` a chat message with the
gateway's <event/>), and

  gcevent:ROOM:TYPE:JSON  the same as a groupchat message to ROOM
  iq:TO:TYPE:XML          an iq of TYPE (get, set) to TO with XML as its
                          child; `{sent}` in XML is the event id of the last
                          <sent/> received, `{seen}` the event id of the last
                          expect's <event/>; prints `iq TYPE <child attrs>`
                          (each attribute `name=value`, then `member=ID:M`
                          per <member/>) or `iq error COND,...`

A message is rendered as xmppcall.py renders it, with ` eme=NAMESPACE`,
` evid=ID room=ROOM redacts=ID` of the <event/>, ` retract=ID` (and
` moderated`), ` sent=EVENTID` for the gateway's <sent/> and
` not-encrypted` in an error.
"""

import json, re, sys, time
from xml.sax.saxutils import escape, quoteattr

import xmppcall
import xmpp

NS = "https://ns.another.im/megolm/0"
_render = xmpp.render


def render(el):
    line = _render(el)
    if el.tag.split("}")[-1] != "message":
        return line
    eme = el.find("{urn:xmpp:eme:0}encryption")
    if eme is not None:
        line += " eme=%s" % eme.get("namespace")
    ev = el.find("{%s}event" % NS)
    if ev is not None:
        line += " evid=%s room=%s" % (ev.get("id"), ev.get("room"))
        if ev.get("redacts"):
            line += " redacts=%s" % ev.get("redacts")
        if (ev.text or "").strip():
            line += " json"
    r = el.find("{urn:xmpp:message-retract:1}retract")
    if r is not None:
        line += " retract=%s" % r.get("id")
        if r.find("{urn:xmpp:message-moderate:1}moderated") is not None:
            line += " moderated"
    s = el.find("{%s}sent" % NS)
    if s is not None:
        global LAST_SENT
        LAST_SENT = s.get("event") or LAST_SENT
        line += " sent=%s xmppid=%s" % (s.get("event"), s.get("id"))
    if el.find(".//{%s}not-encrypted" % NS) is not None:
        line += " not-encrypted"
    return line


xmpp.render = render
_step = xmpp.step   # xmppcall's, which takes event:


LAST_SENT = ""
LAST_ROOM = ""


def step(se, line):
    global LAST_ROOM
    cmd, _, rest = line.partition(":")
    if cmd == "gcevent":
        to, typ, content = rest.split(":", 2)
        se.last = se.message(to, "groupchat", "<event xmlns='%s' type=%s>%s</event><store xmlns='urn:xmpp:hints'/>"
                             % (NS, quoteattr(typ), escape(content)))
        print("sent %s" % se.last)
    elif cmd == "iq":
        to, typ, payload = rest.split(":", 2)
        se.pump(0.3)
        seen = re.search(r" evid=(\S+)", se.seen_line or "")
        payload = payload.replace("{sent}", LAST_SENT).replace("{seen}", seen.group(1) if seen else "")
        # {idjid}: the local part of the last <room-info/>'s room as a device
        # writes its JID, the room id as it is (!opaque%srv@G, matrix-e2e-0.md
        # "Addresses")
        if "{idjid}" in to:
            rid = LAST_ROOM.lstrip("!")
            opaque, _, srv = rid.partition(":")
            # a version 12 id has no server: the room's, by its alias, then
            to = to.replace("{idjid}", "!%s%%%s" % (opaque, srv or "synapse.test"))
        id_ = "iq%d" % time.time_ns()
        se.s.write("<iq type='%s' id=%s to=%s>%s</iq>" % (typ, quoteattr(id_), quoteattr(to), payload))
        deadline = time.time() + 30
        answer = None
        while answer is None and time.time() < deadline:
            el = se.s.read(timeout=deadline - time.time())
            if el is None:
                break
            if el.tag == xmpp.q(xmpp.NS_CLIENT, "iq") and el.get("id") == id_:
                answer = el
            else:
                se.lines.append(render(el))
        if answer is None:
            print("iq timeout")
            se.failed = True
        elif answer.get("type") == "result":
            child = next(iter(answer), None)
            parts = ["iq result"]
            if child is not None:
                if child.tag.split("}")[-1] == "room-info" and child.get("id"):
                    LAST_ROOM = child.get("id")
                parts.append(child.tag.split("}")[-1])
                parts += ["%s=%s" % kv for kv in sorted(child.attrib.items())]
                parts += ["member=%s:%s" % (m.get("id"), m.get("membership")) for m in child]
            print(" ".join(parts))
        else:
            err = answer.find(xmpp.q(xmpp.NS_CLIENT, "error"))
            conds = [c.tag.split("}")[-1] for c in (err if err is not None else []) if c.tag.split("}")[-1] != "text"]
            print("iq error %s" % ",".join(conds))
    else:
        return _step(se, line)
    sys.stdout.flush()


xmpp.step = step

if __name__ == "__main__":
    xmpp.main()
