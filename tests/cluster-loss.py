#!/usr/bin/env python3
"""The people of tests/cluster-loss.sh: writers who number what they write
while nodes of a cluster go and come, and those they write to; at the end
the archives are read and every message is accounted for. On
xmpp-client.py (mounted as /c.py) and the standard library.

  cluster-loss.py PORT DOMAIN NODE,NODE,... RATE NAME=ROOM,... [TOKENPREFIX]   < commands

Accounts (password secret-<user>), I counting the nodes from 1: writers
wI and receivers rI, at home on node I; r1's second device on the last
node; oPwI, never online, wI's offline contact in phase P. Commands, a
line each on stdin: `phase NAME` (what is written from now on belongs to
it), `home` (everybody back to the node of their own, cleanly), `end`.

A writer sends RATE messages a second, in turn to a receiver at home on
another node, to each room and to the offline contact: XEP-0198 on, an
<r/> after every stanza. What a careful client does and no more: its
stream gone (or no answer for 10 s) it logs in anew on the next node and
sends again what no <a/> covered, same id and origin-id; a room that says
it is not in it (an error, its own unavailable presence), or that does
not reflect a message within 10 s, it joins again and sends that again.
The body carries the attempt, so the archives tell which one arrived. A
receiver pings its server and (XEP-0410) its rooms, every 5 and 10 s.
"""
import importlib.util, queue, sys, threading, time, uuid

spec = importlib.util.spec_from_file_location("c", "/c.py")
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)
q, CL, MUC = c.q, c.NS_CLIENT, c.NS_MUC
GONE = (OSError, EOFError, RuntimeError, c.Refused, c.ET.ParseError)
T0 = time.time()
KEY = c.b64(bytes(range(1, 33)))      # the phones' key: any 32 bytes for the demo module, nobody opens the envelopes

port, domain, nodes = int(sys.argv[1]), sys.argv[2], sys.argv[3].split(",")
rate = float(sys.argv[4])
rooms = dict(r.split("=", 1) for r in sys.argv[5].split(",") if r)      # kind: room
tokens = sys.argv[6] if len(sys.argv) > 6 else None                      # the offline contacts' push nodes
kind_of = {v: k for k, v in rooms.items()}
phases, homes = [("start", T0)], 0
stop, closing = threading.Event(), threading.Event()
msgs, lock = {}, threading.Lock()       # (kind, writer, number): Msg
seen = {}                               # room or "direct": {receiver: [arrival times]}
away = []                               # (phase, who, seconds without a session, to node)


def say(*a):
    print("%7.1f" % (time.time() - T0), *a, flush=True)


class Msg:
    def __init__(self, kind, writer, n, to, phase):
        self.kind, self.id, self.to, self.phase = kind, "%s-w%d-%d" % (kind, writer, n), to, phase
        self.acked, self.told, self.sent_at = [], {}, []     # attempts acked; attempt: error
        self.reflected, self.live, self.late, self.archived, self.own = False, set(), set(), [], 0
        self.ids = {}                   # attempt: the archive's id of each copy there
        self.came = {}                  # device, attempt: the stanza-id of each copy it was sent


class Person(threading.Thread):
    """One device: on its node, and on the next one when that is gone."""

    def __init__(self, user, node, sm):
        super().__init__(daemon=True)
        self.user, self.home, self.at, self.sm = user, node, node, sm
        self.jid = "%s@%s" % (user, domain)
        self.homes = 0
        self.s, self.joined, self.joining = None, set(), {}
        self.lost_at = None
        self.failure = ""

    def run(self):
        try:
            while not closing.is_set():
                try:
                    self.enter()
                    self.talk()
                    self.at = self.home     # came back on purpose
                except GONE as e:
                    if self.lost_at is None:
                        self.lost_at = time.time()
                        say(self.user, "lost", nodes[self.at], type(e).__name__, str(e)[:80])
                    self.at = (self.at + 1) % len(nodes)
                    time.sleep(0.3)
        except Exception as e:                  # a fault of this script: said, never silent
            self.failure = "%s: %r" % (self.user, e)
            say("FAULT", self.failure)
            raise

    def enter(self):
        self.joined, self.joining, self.nicks = set(), {}, {}
        self.s, _ = c.sasl2_password(nodes[self.at], port, self.jid, "secret-" + self.user, str(uuid.uuid4()),
                                     bind_extra="<enable xmlns='%s'/>" % c.NS_SM if self.sm else "")
        self.out, self.got, self.unacked, self.heard = 0, 0, [], time.time()
        if self.lost_at is not None:
            away.append((phases[-1][0], self.user, time.time() - self.lost_at, nodes[self.at]))
            say(self.user, "back on", nodes[self.at], "after %.1f s" % (time.time() - self.lost_at))
            self.lost_at = None
        self.send("<presence/>")
        for r in rooms.values():
            self.join(r)

    def send(self, xml, msg=None, attempt=None):
        self.s.write(xml + ("<r xmlns='%s'/>" % c.NS_SM if self.sm else ""))
        self.out += 1
        if self.sm:
            self.unacked.append((self.out, time.time(), msg, attempt))

    def join(self, room):
        self.joined.discard(room)
        self.joining[room] = time.time()
        self.send("<presence to='%s/%s'><x xmlns='%s'><history maxstanzas='0'/></x></presence>" % (room, self.nick(), MUC))

    def nick(self):
        return self.user

    def common(self, el):
        """What every client answers; True when it was that."""
        self.heard = time.time()
        if el.tag in (q(CL, "message"), q(CL, "presence"), q(CL, "iq")):
            self.got += 1
        if el.tag == q(c.NS_SM, "r"):
            self.s.write("<a xmlns='%s' h='%d'/>" % (c.NS_SM, self.got))
            return True
        if el.tag.endswith("streams}error"):
            raise EOFError("stream error " + " ".join(x.tag.split("}")[1] for x in el))
        if el.tag == q(CL, "iq") and el.get("type") == "get" and el.find(q(c.NS_PING, "ping")) is not None:
            self.send("<iq type='result' id=%s%s/>" % (c.quoteattr(el.get("id")),
                                                       " to=%s" % c.quoteattr(el.get("from")) if el.get("from") else ""))
            return True
        if el.tag == q(CL, "presence"):
            room, _, nick = (el.get("from") or "").partition("/")
            mine = any(x.get("code") == "110" for x in el.iter("{%s#user}status" % MUC))
            if room in kind_of and (mine or el.get("type") == "error" or nick == self.nicks.get(room)):
                self.nicks[room] = nick
                if el.get("type") == "error":
                    self.joined.discard(room)
                    self.joining[room] = time.time() - 9        # asked again in a second
                    if c.outcome(el) not in getattr(self, "why", ""):
                        self.why = c.outcome(el)
                        say(self.user, "join", kind_of[room], self.why)
                elif el.get("type") == "unavailable":
                    if room in self.joined:
                        say(self.user, "put out of", kind_of[room], *(x.get("code") for x in el.iter("{%s#user}status" % MUC)))
                    self.joined.discard(room)
                    self.joining[room] = time.time() - 9
                else:
                    self.joined.add(room)
                    self.joining.pop(room, None)
                    self.on_joined(room)
            return True
        return False

    def on_joined(self, room):
        pass

    def rejoin(self):
        for room, t in list(self.joining.items()):
            if time.time() - t > 10:
                self.join(room)

    def going_home(self):
        if self.homes == homes:
            return False
        self.homes = homes
        return self.at != self.home


class Writer(Person):
    def __init__(self, i):
        super().__init__("w%d" % (i + 1), i, True)
        self.i, self.n, self.next = i, 0, 0
        self.outbox = []                # what waits: for the room to be joined, or to be sent again
        self.reflecting = {}            # room message sent: when, which attempt
        self.back, self.heard_room = {}, {}     # room: when its last message to come back was sent, and came
        self.cycle = ["direct"] + list(rooms) + ["direct"] + list(rooms) + ["offline"]

    def write_next(self):
        kind = self.cycle[self.n % len(self.cycle)]
        # no more into a room than it gives back: else what waits is sent again, and that waits too
        if kind in rooms and len(self.reflecting) + len(self.outbox) >= 40:
            kind = "direct"
        self.n += 1
        p = len(phases) - 1
        to = {"direct": "r%d@%s" % ((self.i + 1) % len(nodes) + 1, domain),
              "offline": "o%dw%d@%s" % (p, self.i + 1, domain)}.get(kind) or rooms[kind]
        m = Msg(kind, self.i + 1, self.n, to, p)
        with lock:
            msgs[m.id] = m
        self.outbox.append(m)

    def flush(self):
        wait = []
        for m in self.outbox:
            if m.kind in rooms and m.to not in self.joined:
                wait.append(m)
                continue
            a = len(m.sent_at)
            m.sent_at.append(time.time())
            if m.kind in rooms:
                self.reflecting[m.id] = (time.time(), a)
            # queued before it is written: a write that fails is an attempt that may have arrived
            self.unacked.append((self.out + 1, time.time(), m, a))
            self.out += 1
            self.s.write("<message to='%s' type='%s' id='%s'><body>%s %d</body><origin-id xmlns='urn:xmpp:sid:0' id='%s'/>"
                         "</message><r xmlns='%s'/>" % (m.to, "groupchat" if m.kind in rooms else "chat", m.id, m.id, a, m.id, c.NS_SM))
        self.outbox = wait

    def enter(self):
        again = [m for _, _, m, _ in getattr(self, "unacked", []) if m is not None]
        # a room's message acked and not reflected before the stream went is not known to be in the room
        again += [msgs[i] for i in self.reflecting if msgs[i] not in again]
        self.reflecting = {}
        self.outbox = [m for m in again if m not in self.outbox] + self.outbox
        self.unacked = []
        super().enter()

    def talk(self):
        while not closing.is_set():
            now = time.time()
            if len(phases) > 1 and not stop.is_set() and now >= self.next:
                self.write_next()
                self.next = max(self.next + 1 / rate, now)
            if self.outbox:
                self.flush()
            el = self.s.read(max(0.02, min(0.2, self.next - time.time())))
            now = time.time()
            if el is not None and not self.common(el):
                self.take(el)
            if self.unacked and now - self.unacked[0][1] > 10:
                raise EOFError("no answer for 10 s")
            for i, (t, a) in list(self.reflecting.items()):
                # neither reflected nor refused, while a later one was, or the room says nothing: in the room or not?
                r = msgs[i].to
                if t < self.back.get(r, 0) - 2 or now - max(t, self.heard_room.get(r, 0)) > 10:
                    m = msgs[i]
                    del self.reflecting[i]
                    say(self.user, "no reflection of", i, "attempt", a)
                    self.outbox.append(m)
                    if m.to in self.joined:
                        self.join(m.to)
            self.rejoin()
            if self.homes != homes and not self.unacked and not self.reflecting and self.going_home():
                self.s.close()
                return

    def take(self, el):
        if el.tag == q(c.NS_SM, "a"):
            h = int(el.get("h"))
            while self.unacked and self.unacked[0][0] <= h:
                _, _, m, a = self.unacked.pop(0)
                if m is not None:
                    m.acked.append(a)
        elif el.tag == q(CL, "message"):
            m = msgs.get(el.get("id") or "")
            if m is None:
                return
            if el.get("type") == "error":
                a = len(m.sent_at) - 1
                m.told[a] = c.outcome(el)
                self.reflecting.pop(m.id, None)
                if m.kind in rooms:
                    self.outbox.append(m)
                    if m.to in self.joined:
                        self.join(m.to)
            elif el.get("type") == "groupchat" and el.get("from") == "%s/%s" % (m.to, self.nicks.get(m.to)):
                m.reflected = True
                self.heard_room[m.to] = time.time()
                if m.id in self.reflecting:
                    self.back[m.to] = max(self.back.get(m.to, 0), self.reflecting.pop(m.id)[0])


class Receiver(Person):
    def __init__(self, user, node, dev=""):
        super().__init__(user, node, False)
        self.dev = user + dev

    def nick(self):
        return self.dev

    def enter(self):
        super().enter()
        self.send("<iq type='set' id='cc'><enable xmlns='%s'/></iq>" % c.NS_CARBONS)
        self.pinged, self.pings, self.k = time.time(), {}, 0

    def talk(self):
        while not closing.is_set():
            el = self.s.read(0.3)
            now = time.time()
            if el is not None and not self.common(el):
                self.take(el)
            if now - self.heard > 12:
                raise EOFError("silence")
            if now - self.pinged > 5:
                self.pinged = now
                self.k += 1
                self.send("<iq type='get' id='p%d' to='%s'><ping xmlns='%s'/></iq>" % (self.k, domain, c.NS_PING))
                if self.k % 2:
                    for r in self.joined:
                        if r not in self.pings:
                            self.pings[r] = now
                            self.send("<iq type='get' id='room-%s' to='%s/%s'><ping xmlns='%s'/></iq>"
                                      % (kind_of[r], r, self.nicks.get(r), c.NS_PING))
            for r, t in list(self.pings.items()):
                if now - t > 10:
                    say(self.dev, kind_of[r], "self-ping unanswered")
                    del self.pings[r]
                    self.join(r)
            self.rejoin()
            if self.going_home():
                self.s.close()
                return

    def take(self, el):
        if el.tag == q(CL, "iq") and (el.get("id") or "").startswith("room-"):
            r = rooms[el.get("id")[5:]]
            self.pings.pop(r, None)
            # XEP-0410: these say "in the room"; anything else, not
            if el.get("type") == "error" and c.outcome(el).split()[1:2] not in (["service-unavailable"], ["feature-not-implemented"], ["item-not-found"]) \
                    and r in self.joined:
                say(self.dev, "not in", kind_of[r] + ":", c.outcome(el))
                self.join(r)
        for body in el.iter(q(CL, "body")) if el.tag == q(CL, "message") and el.get("type") != "error" else ():
            id_, _, a = (body.text or "").partition(" ")
            m = msgs.get(id_)
            if m is not None:
                if m.kind == "direct" and el.find(q(CL, "body")) is body:       # no carbon
                    m.came.setdefault((self.dev, a), []).append(next((i.get("id") for i in el.iter("{urn:xmpp:sid:0}stanza-id")), None))
                late = next(el.iter("{urn:xmpp:delay}delay"), None) is not None
                (m.late if late else m.live).add(self.dev)
                if not late:
                    seen.setdefault(m.kind, {}).setdefault(self.dev, []).append(time.time())


def session(user):
    """A Session on any node that takes it."""
    for k in range(60):
        try:
            return c.Session(nodes[k % len(nodes)], port, "%s@%s" % (user, domain), "secret-" + user)
        except GONE:
            time.sleep(1)
    raise RuntimeError("no node takes " + user)


def archive(user, of=None):
    s = session(user)
    ids = []
    bodies, _ = c.mam_bodies(s, of or "%s@%s" % (user, domain), page=200, ids=ids, most=5000)
    s.s.close()
    for b, i in zip(bodies, ids):
        id_, _, a = b.partition(" ")
        if id_ in msgs and a.isdigit():
            if not user.startswith("w") or of:
                msgs[id_].ids.setdefault(int(a), []).append(i)
            yield msgs[id_], int(a)


writers = [Writer(i) for i in range(len(nodes))]
receivers = [Receiver("r%d" % (i + 1), i) for i in range(len(nodes))] + [Receiver("r1", len(nodes) - 1, "b")]
for p in receivers + writers:
    p.start()
    time.sleep(0.2)
say("ready")
for line in sys.stdin:
    word, _, arg = line.strip().partition(" ")
    if word == "phase":
        if tokens:
            for w in writers:           # the phase's offline contacts, their phones registered, and gone
                u = "o%dw%d" % (len(phases), w.i + 1)
                s = session(u)
                s.s.write("<presence/>")    # online once: ejabberd finds the offline messages in the archive from when it left
                r = s.ask("<enable xmlns='urn:xmpp:push:0' jid='push.%s' node='%s%s'><x xmlns='jabber:x:data' type='submit'>"
                          "<field var='FORM_TYPE'><value>http://jabber.org/protocol/pubsub#publish-options</value></field>"
                          "<field var='pushModule'><value>demo</value></field>"
                          "<field var='apushEncryptionPublicKey'><value>%s</value></field></x></enable>" % (domain, tokens, u, KEY), "set", "%s@%s" % (u, domain))
                if c.outcome(r) != "result":
                    say("FAULT enable", c.outcome(r))
                s.s.close()
        phases.append((arg, time.time()))
        say("== phase", arg)
    elif word == "home":
        homes += 1
        say("== everybody home")
    elif word == "end":
        break
stop.set()
phases.append(("end", time.time()))
deadline = time.time() + 60
while time.time() < deadline and any(w.outbox or w.unacked or w.reflecting for w in writers):
    time.sleep(0.5)
left = sum(len(w.outbox) for w in writers)
time.sleep(5)
closing.set()
for p in writers + receivers:
    p.join(15)

for i in range(len(nodes)):
    for m, a in archive("r%d" % (i + 1)):
        if m.kind == "direct":
            m.archived.append(a)
    for m, a in archive("w%d" % (i + 1)):
        if m.kind not in rooms:
            m.own += 1
for r in rooms.values():
    for m, a in archive("w1", r):
        m.archived.append(a)
off = {}
for m in msgs.values():
    if m.kind == "offline":
        off.setdefault(m.to.split("@")[0], []).append(m)
for u in off:
    s = session(u)
    s.s.write("<presence/>")
    s.ask("<ping xmlns='%s'/>" % c.NS_PING)
    s.drain(3)
    for el in s.events:
        id_ = (el.findtext(q(CL, "body")) or "").partition(" ")[0] if el.tag == q(CL, "message") else ""
        if id_ in msgs:
            msgs[id_].late.add(u)
    s.s.close()
    for m, a in archive(u):
        m.archived.append(a)

# the account: per phase and kind
print()
head = ("phase", "kind", "sent", "again", "acked", "live", "offline", "archive", "refused", "LOST", "silent", "double", "never", "gap s")
fmt = "%-10s %-8s" + " %8s" * (len(head) - 2)
print(fmt % head)
total = {}
for p, (name, since) in enumerate(phases[:-1]):
    until = phases[p + 1][1]
    for kind in ["direct"] + list(rooms) + ["offline"]:
        ms = [m for m in msgs.values() if m.phase == p and m.kind == kind]
        if not ms:
            continue
        # an attempt the server acked, said nothing against and has in no archive
        lost = sum(1 for m in ms for a in m.acked if a not in m.told and a not in m.archived)
        never = sum(1 for m in ms if not m.archived)
        double = sum(1 for m in ms if len(m.archived) > 1)
        if kind == "offline":
            live = "-"
        else:
            # a chat: any device of the receiver; a room: each node's receiver (not counting the second device)
            live = sum(1 for m in ms if (m.live if kind == "direct" else len(m.live - {"r1b"}) >= len(nodes)))
        gap = 0
        for times in seen.get(kind, {}).values():
            ts = [since] + [t for t in times if since <= t < until] + [until]
            gap = max([gap] + [b - a for a, b in zip(ts, ts[1:])])
        row = (len(ms), sum(max(0, len(m.sent_at) - 1) for m in ms), sum(1 for m in ms if m.acked), live,
               sum(1 for m in ms if m.late), sum(1 for m in ms if m.archived), sum(len(m.told) for m in ms),
               lost, sum(1 for m in ms if kind in rooms and m.acked and not m.reflected and not m.told), double, never)
        print(fmt % ((name, kind) + row + ("%.1f" % gap if kind != "offline" else "-",)), flush=True)
        t = total.setdefault(kind, [0] * len(row))
        total[kind] = [x if y == "-" else (0 if x == "-" else x) + y for x, y in zip(t, row)]
for kind, row in total.items():
    print("total %s sent %d again %d acked %d live %s offline %s archive %d refused %d lost %d silent %d double %d never %d" % ((kind,) + tuple(row)))
for kind in ["direct", "offline"]:
    ms = [m for m in msgs.values() if m.kind == kind]
    print("own archive of the writers: %s %d of %d" % (kind, sum(1 for m in ms if m.own), len(ms)))
# twice in the archive: the writer sent it again on another stream, or the server had one attempt twice
for kind in ["direct"] + list(rooms) + ["offline"]:
    ms = [m for m in msgs.values() if m.kind == kind]
    same = [i for m in ms for i in m.ids.values() if len(i) > 1]
    print("twice %s: %d sent again by the writer, %d one attempt kept twice, %d of these with one id" % (
        kind, sum(1 for m in ms if len(m.ids) > 1), len(same), sum(1 for i in same if len(set(i)) < len(i))))
came = [i for m in msgs.values() for i in m.came.values() if len(i) > 1]
print("one attempt sent twice to one device: %d, %d of these with one stanza-id" % (
    len(came), sum(1 for i in came if None not in i and len(set(i)) < len(i))))
told = {}
for m in msgs.values():
    for e in m.told.values():
        told[(m.kind, e)] = told.get((m.kind, e), 0) + 1
for (k, e), n in sorted(told.items()):
    print("refused %s: %s: %d" % (k, e, n))
for m in msgs.values():
    bad = [a for a in m.acked if a not in m.told and a not in m.archived]
    if bad:
        print("LOST %s phase %s attempt %s of %d sent at %s, live %s, archived %s"
              % (m.id, phases[m.phase][0], bad, len(m.sent_at), ["%.1f" % (m.sent_at[a] - T0) for a in bad], sorted(m.live), m.archived))
if away:
    print("sessions lost and back: %d, longest away %.1f s" % (len(away), max(a[2] for a in away)))
faults = [p.failure for p in writers + receivers if p.failure]
print("unsent at the end: %d; faults of the test: %d" % (left, len(faults)))
print("done", flush=True)
