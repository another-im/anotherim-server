#!/usr/bin/env python3
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
"""mod_jingle's own tests of a gateway whole (its tests/component.py), run on
FreeSWITCH as start.sh and conf/freeswitch.xml of this image start it; and what
is start.sh's alone: how long it waits for the operator's name, what its check
says, and which SIP_FROM it refuses.

  start.py [CASE...]
"""
import os, subprocess, sys, time

sys.path.insert(0, os.environ.get("MOD_JINGLE_TESTS", "/src/mod_jingle/tests"))
import component as c

START = "/usr/share/sip/start.sh"


class Gateway(c.Gateway):
    def __init__(self, wait=0, **more):
        self.wait = wait                # SIP_WAIT; None: as start.sh has it
        super().__init__(**more)

    def start(self):
        s = self.set
        self.env = dict(os.environ, SIP_DOMAIN=c.GW, XMPP_DOMAIN=c.DOMAIN, COMPONENT_SECRET=c.SECRET, XMPP_SERVER="127.0.0.1", XMPP_PORT="5347", SIP_IP="203.0.113.9",
                        OWN_IP="127.0.0.1", PEOPLE=c.PEOPLE, SIP_TRUNK="%s:%d" % (s["trunk"], s["port"]), SIP_TRANSPORT="udp", SIP_USER=s["user"], SIP_PASSWORD="tr&nk<pw>",
                        SIP_PORT="5060", SIP_RTP_PORTS="%d-%d" % s["rtp"], SIP_RING=str(s["ring"]), SIP_LOOKUP=str(s["seconds"]), SIP_NEAR=str(s["near"]),
                        SIP_FOLLOW=str(s["follow"]), SIP_DEBUG=str(s["debug"]))
        if self.wait is not None:
            self.env["SIP_WAIT"] = str(self.wait)
        return subprocess.Popen([START], env=self.env, stdout=self.log, stderr=self.log, stdin=subprocess.DEVNULL)

    def check(self):
        return subprocess.run([START, "check"], env=self.env, capture_output=True, text=True)

    def healthy(self):
        return self.check().returncode == 0


def case_wait(xm, op, gw):
    """start.sh waits for the operator's name, so long and no longer (gateways of its own)"""
    if gw.p.poll() is None:
        gw.stop()
    name = c.dns().name
    name(None)
    ups = xm.up
    op.seen.clear()
    g = Gateway(wait=None, trunk="company.test", seconds=1)
    try:
        time.sleep(3)
        r = g.check()
        c.ok("no address: the container is not healthy, and says why", r.returncode != 0 and "company.test has no address we can take calls from" in r.stdout, r)
        c.ok("and the log", "company.test has no address yet" in g.text(), g.text()[-300:])
        c.ok("FreeSWITCH is not started yet", not xm.wait_up(ups + 1, 5))
        name("127.0.0.1")
        c.ok("the name appears: registered within seconds", op.wait("REGISTER", 12) is not None and xm.wait_up(ups + 1), g.text()[-300:])
        g.stop()
        name(None)
        ups = xm.up
        g = Gateway(wait=2, trunk="company.test", seconds=1)
        c.ok("it waits for so long and no longer", xm.wait_up(ups + 1, 25), g.text()[-300:])
        c.ok("and is not healthy then", not g.healthy())
    finally:
        name("127.0.0.1")
        g.stop()


def case_from(xm, op, gw):
    """a SIP_FROM that would be everybody is refused before FreeSWITCH starts"""
    for bad in ("0.0.0.0", "0.0.0.0/32", "::", "10.0.0.0/0"):
        r = subprocess.run([START], env=dict(gw.env, SIP_FROM=bad), capture_output=True, text=True, timeout=20)
        c.ok("SIP_FROM=%s is refused" % bad, r.returncode == 2 and "would be everybody" in r.stderr, r)


c.Gateway = Gateway
c.case_wait, c.case_from = case_wait, case_from
c.OWN += ["wait", "from"]
c.ORDER += ["wait", "from"]
if __name__ == "__main__":
    sys.exit(c.main())
