#!/usr/bin/env python3
"""xmpp.py with the call steps of the Matrix calls block (tests/matrix/calls.sh):

  xmppcall.py JID PASSWORD[/RESOURCE] STEP...

Every xmpp.py step, and

  event:TO:TYPE:JSON      a chat message to TO carrying the gateway's
                          <event xmlns='https://ns.another.im/megolm/0' type=TYPE>
                          with JSON as its text (a call's Matrix event, as
                          a device sends it); prints `sent ID`

A message is rendered as xmpp.py renders it, with `event=TYPE
[call_id=ID] [sender=MXID]` for the gateway's <event/> and `error=COND` (the
defined condition) for an error.
"""

import json, sys
from xml.sax.saxutils import escape, quoteattr

import xmpp

NS = "https://ns.another.im/megolm/0"
_render = xmpp.render


def render(el):
    line = _render(el)
    if el.tag.split("}")[-1] != "message":
        return line
    ev = el.find("{%s}event" % NS)
    if ev is not None:
        line += " event=%s" % ev.get("type")
        try:
            c = json.loads(ev.text or "")
            if isinstance(c, dict) and "call_id" in c:
                line += " call_id=%s" % c["call_id"]
        except ValueError:
            pass
        if ev.get("sender"):
            line += " sender=%s" % ev.get("sender")
    err = el.find(xmpp.q(xmpp.NS_CLIENT, "error"))
    if err is not None:
        line += " error=%s" % ",".join(c.tag.split("}")[-1] for c in err if c.tag.split("}")[-1] != "text")
    return line


xmpp.render = render
_step = xmpp.step


def step(se, line):
    cmd, _, rest = line.partition(":")
    if cmd != "event":
        return _step(se, line)
    to, typ, content = rest.split(":", 2)
    se.last = se.message(to, "chat", "<event xmlns='%s' type=%s>%s</event><store xmlns='urn:xmpp:hints'/>"
                         % (NS, quoteattr(typ), escape(content)))
    print("sent %s" % se.last)
    sys.stdout.flush()


xmpp.step = step

if __name__ == "__main__":
    xmpp.main()
