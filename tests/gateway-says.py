#!/usr/bin/env python3
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
"""What a gateway sends in ann's name (XEP-0356), as when she writes in Telegram's own app (tests/gateway-says.sh)

    gateway-says.py DOMAIN PORT SECRET     in the server's network, with xmpp-client.py at /c.py

A stand-in for the gateway telegram.DOMAIN sends as ann to dora, who is behind it: a text, a file, a read marker, a
reaction. A line for each: on how many of ann's two devices, both signed in before, a copy arrived, whether dora's side
has it, and how often it is in ann's archive. Then a text to somebody ann blocks: what the gateway is told."""
import hashlib, importlib.util, socket, sys, time
spec = importlib.util.spec_from_file_location('c', '/c.py'); c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
ET = c.ET
domain, port, secret = sys.argv[1:4]
gateway, ann = 'telegram.' + domain, 'ann@' + domain
dora, eve = 'dora@' + gateway, 'eve@' + gateway


class Component:
    def __init__(self):
        self.sock, self.parser, self.depth, self.got, self.sid = socket.create_connection(('localhost', int(port)), timeout=30), ET.XMLPullParser(events=('start', 'end')), 0, [], None
        self.send("<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' xmlns:stream='http://etherx.jabber.org/streams' to='%s'>" % gateway)
        self.until(lambda: self.sid)
        self.send('<handshake>%s</handshake>' % hashlib.sha1((self.sid + secret).encode()).hexdigest())
        assert self.until(lambda: any(e.tag.endswith('}handshake') for e in self.got)), 'the handshake is refused'

    def send(self, text): self.sock.sendall(text.encode())

    def until(self, wanted, seconds=10):
        end = time.time() + seconds
        while not wanted() and time.time() < end:
            self.sock.settimeout(max(0.05, end - time.time()))
            try: data = self.sock.recv(65536)
            except TimeoutError: break
            if not data: raise EOFError('the component is shut out')
            self.parser.feed(data)
            for event, el in self.parser.read_events():
                self.depth += 1 if event == 'start' else -1
                if event == 'start' and self.depth == 1: self.sid = el.get('id')
                if event == 'end' and self.depth == 1: self.got.append(el)
        return wanted()

    def says(self, id_, to, inner):
        self.send("<message from='%s' to='%s' id='o-%s'><privilege xmlns='urn:xmpp:privilege:2'><forwarded xmlns='urn:xmpp:forward:0'>"
                  "<message xmlns='jabber:client' type='chat' id='%s' from='%s' to='%s'>%s</message></forwarded></privilege></message>"
                  % (gateway, domain, id_, id_, ann, to, inner))


def copies(events, id_):    # the message, itself or in a copy or an archive's result
    return [e for e in events if e.tag.endswith('}message') and any(m.tag.endswith('}message') and m.get('id') == id_ for m in e.iter())]


devices = [c.Session('localhost', 5223, ann, 'secret-ann') for _ in range(2)]
for d in devices:
    d.ask("<enable xmlns='urn:xmpp:carbons:2'/>", 'set', ann); d.s.write('<presence/>')
g = Component()
time.sleep(1)
STORE = "<store xmlns='urn:xmpp:hints'/>"
URL = 'https://uploads.example/a.jpg'
for what, inner in (
        ('text', '<body>hi</body>'),
        ('file', "<body>%s</body><x xmlns='jabber:x:oob'><url>%s</url></x>" % (URL, URL)),
        ('marker', "<displayed xmlns='urn:xmpp:chat-markers:0' id='x1'/>" + STORE),
        ('reaction', "<reactions xmlns='urn:xmpp:reactions:0' id='x1'><reaction>+</reaction></reactions>" + STORE)):
    g.says(what, dora, inner)
    there = g.until(lambda: any(e.get('id') == what and e.get('to', '').startswith(dora) for e in g.got), 5)
    seen = 0
    for d in devices:
        end = time.time() + 5
        while not copies(d.events, what) and time.time() < end: d.drain(0.2)
        seen += bool(copies(d.events, what))
    d = devices[0]
    for _ in range(10):     # (an archive may be written a moment later)
        d.events.clear()
        d.ask("<query xmlns='urn:xmpp:mam:2' queryid='q'><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE' type='hidden'>"
              "<value>urn:xmpp:mam:2</value></field><field var='with'><value>%s</value></field></x></query>" % dora, 'set', ann)
        kept = len(copies(d.events, what))
        if kept: break
        time.sleep(1)
    print('%s: on %d of 2 devices, dora %s, %d in the archive' % (what, seen, 'has it' if there else 'has nothing', kept), flush=True)
devices[0].ask("<block xmlns='urn:xmpp:blocking'><item jid='%s'/></block>" % eve, 'set', ann)
g.says('blocked', eve, '<body>hi</body>')
g.until(lambda: any(e.get('id') == 'o-blocked' for e in g.got), 5)
told = next((e for e in g.got if e.get('id') == 'o-blocked'), None)
print('to somebody she blocks: %s' % ('not told' if told is None else next((x.tag.split('}')[1] for e in told if e.tag.endswith('}error') for x in e), told.get('type'))), flush=True)
