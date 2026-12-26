#!/usr/bin/env python3
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
"""tone.py FILE.wav SECONDS: the last SECONDS of a recording: `LEVEL HZ SHARE`,
the RMS (0 to 1), which of the tones of the rig is in it and how much of the
sound is that tone; `0 none 0` for silence."""
import math, struct, sys
d = open(sys.argv[1], "rb").read()
at = d.index(b"data") + 8
rate = struct.unpack("<I", d[24:28])[0]
s = struct.unpack("<%dh" % ((len(d) - at) // 2), d[at:at + (len(d) - at) // 2 * 2])[-int(float(sys.argv[2]) * rate):]
total = sum(x * x for x in s) / max(1, len(s))
if len(s) < rate // 2 or math.sqrt(total) < 30:
    print("0 none 0"); sys.exit()
def share(hz):
    # over pieces of a quarter of a second: a lost packet shifts the phase
    n, p, m = rate // 4, 0.0, 0
    for i in range(0, len(s) - n + 1, n):
        a = sum(s[i + k] * math.cos(2 * math.pi * hz * k / rate) for k in range(n))
        b = sum(s[i + k] * math.sin(2 * math.pi * hz * k / rate) for k in range(n))
        p += 2 * (a * a + b * b) / (n * n); m += 1
    return p / m / total
best = max((440, 660, 1000), key=share)
print("%.3f %d %.2f" % (math.sqrt(total) / 32768, best, share(best)))
