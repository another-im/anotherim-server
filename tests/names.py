# Copyright (c) 2026 Another Foundation MTÜ
# SPDX-License-Identifier: MPL-2.0
# names.py: a name server that answers for the deployment's own names alone and
# writes down every other name it is asked for (tests/nextcloud-web.sh). A
# service's name goes to the engine's own name server, through this container's
# resolver. Any other name gets no answer at all, which is what a program meets
# whose internet is gone: a look-up that waits for it shows.
import socket, struct, sys, time

own = set(sys.argv[1:])
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("0.0.0.0", 53))
print("ready", flush=True)
while True:
    q, who = s.recvfrom(4096)
    try:
        labels, i = [], 12
        while q[i]:
            labels.append(q[i + 1:i + 1 + q[i]].decode("latin-1"))
            i += 1 + q[i]
        name, kind = ".".join(labels).lower(), struct.unpack(">H", q[i + 1:i + 3])[0]
        question = q[12:i + 5]
    except (IndexError, struct.error):
        continue
    if name not in own:
        print("asked", time.strftime("%H:%M:%S"), who[0], name, flush=True)
        continue
    answer = b""
    if kind == 1:
        try:
            answer = b"\xc0\x0c" + struct.pack(">HHIH", 1, 1, 1, 4) + socket.inet_aton(socket.gethostbyname(name))
        except OSError:
            pass
    s.sendto(q[:2] + b"\x81\x80" + struct.pack(">HHHH", 1, 1 if answer else 0, 0, 0) + question + answer, who)
