#!/usr/bin/env python3
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
"""Somebody who is signed in and does nothing but answer the server's pings (tests/db-away.sh)

    idle.py DOMAIN USER SECONDS     in the server's network, with xmpp-client.py at /c.py

Prints "in", a line for each ping, and after SECONDS "still in", or "out after N s"."""
import importlib.util, sys, time
spec = importlib.util.spec_from_file_location('c', '/c.py'); c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
domain, user, seconds = sys.argv[1], sys.argv[2], float(sys.argv[3])
s = c.Session('localhost', 5223, user + '@' + domain, 'secret-' + user)
s.s.write('<presence/>')
print('in', flush=True)
start = time.monotonic()
after = lambda: round(time.monotonic() - start)
try:
    while (left := seconds - (time.monotonic() - start)) > 0:
        e = s.s.read(left)
        if e is not None and e.tag == '{jabber:client}iq' and e.get('type') == 'get':
            s.s.write("<iq type='result' id='%s'%s/>" % (e.get('id'), " to='%s'" % e.get('from') if e.get('from') else ''))
            print('answered a ping after %d s' % after(), flush=True)
    print('still in after %d s' % after(), flush=True)
except Exception as x:
    print('out after %d s: %s %s' % (after(), type(x).__name__, x), flush=True)
