# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
"""tests/token-second.sh's.
  change N       N times, each within one second of the clock: ann's old device takes a token by the
                 password, she changes the password, her new device takes a token by the new one. How
                 many of either kind sign in later
  new NAME PW    NAME, who has just been made, takes a token; whether it signs in later"""
import importlib.util, sys, time, uuid
spec = importlib.util.spec_from_file_location("c", "/c.py"); c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
domain, what = sys.argv[1:3]
def token(jid, password, agent):
    s, ok = c.sasl2_password("localhost", 5223, jid, password, agent, want_token=True); s.close()
    return ok.find(c.q(c.NS_FAST, "token")).get("token")
def signs_in(jid, tok, agent):
    try: c.sasl2_token("localhost", 5223, jid, tok, agent)[0].close(); return "accepted"
    except c.Refused as e: return "refused %s" % e
if what == "new":
    jid, agent = sys.argv[3] + "@" + domain, str(uuid.uuid4())
    tok = token(jid, sys.argv[4], agent); time.sleep(1.2)
    print("the token taken at once: %s" % signs_in(jid, tok, agent))
    sys.exit()
jid, password, ends, tries, n = "ann@" + domain, "secret-ann", {"before": [], "after": []}, 0, int(sys.argv[3])
while len(ends["after"]) < n and tries < 5 * n:
    tries += 1
    old, new, next_ = str(uuid.uuid4()), str(uuid.uuid4()), "secret-%d" % tries
    desk = c.Session("localhost", 5223, jid, password)
    time.sleep(1.02 - time.time() % 1)
    second = int(time.time())
    before = token(jid, password, old)
    r = c.outcome(desk.ask("<query xmlns='jabber:iq:register'><username>ann</username><password>%s</password></query>" % next_, "set"))
    if r != "result": sys.exit("the password is not changed: " + r)
    password = next_
    after = token(jid, password, new)
    same = int(time.time()) == second
    desk.s.close(); time.sleep(1.2)
    if same: ends["before"].append(signs_in(jid, before, old)); ends["after"].append(signs_in(jid, after, new))
for k, v in ends.items():
    print("%s: %d of %d accepted" % (k, v.count("accepted"), len(v)))
    for w in sorted(set(v) - {"accepted"}): print("  %s: %d %s" % (k, v.count(w), w))
