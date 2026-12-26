# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
"""A mail filter that lets everything pass, in the place of deltagram's engine,
without which the mail side's Postfix takes no session: tests/sso.sh only
looks at who may sign in."""
import socketserver, struct


class Milter(socketserver.StreamRequestHandler):
    def handle(self):
        while len(n := self.rfile.read(4)) == 4:
            m = self.rfile.read(struct.unpack("!I", n)[0])
            if m[:1] == b"O":       # what is offered: nothing is changed, and of the steps none is wanted
                a = b"O" + struct.pack("!III", 6, 0, struct.unpack("!I", m[9:13])[0] & 0x7F)
            elif m[:1] in b"DAQK":  # macros, abort, quit: no answer
                continue
            else:
                a = b"c"
            self.wfile.write(struct.pack("!I", len(a)) + a)


socketserver.ThreadingTCPServer(("", 8890), Milter).serve_forever()
