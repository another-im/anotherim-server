#!/usr/bin/env python3
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
"""src/countries.h made anew from libphonenumber's metadata: for each country
code how many digits a number has behind it, and whether a 0 may be the first;
and the ranges that cost more than an ordinary call.

  countries.py PhoneNumberMetadata.xml VERSION > src/countries.h

The file is resources/PhoneNumberMetadata.xml of
https://github.com/google/libphonenumber (Apache-2.0) at the tag VERSION.
"""
import re, sys
import re._parser as sre
import xml.etree.ElementTree as ET

ORDINARY = ("fixedLine", "mobile")
COSTLY = ("premiumRate", "sharedCost", "personalNumber")
ALL = ORDINARY + COSTLY + ("tollFree", "voip", "uan", "pager", "voicemail")


def lengths(text):
    for part in text.split(","):
        m = re.match(r"\[(\d+)-(\d+)\]$", part)
        yield from range(int(m[1]), int(m[2]) + 1) if m else [int(part)]


def step(seq, d):
    """what may follow in a pattern (a tuple of sre's nodes) once the digit d is read"""
    if not seq:
        return []
    (op, av), rest = seq[0], seq[1:]
    name = str(op)
    if name == "LITERAL":
        return [rest] if av == ord(d) else []
    if name == "IN":
        fits = any(str(o) == "LITERAL" and a == ord(d) or str(o) == "RANGE" and a[0] <= ord(d) <= a[1] or str(o) == "CATEGORY" for o, a in av)
        return [rest] if fits else []
    if name == "SUBPATTERN":
        return step(tuple(av[3]) + rest, d)
    if name == "BRANCH":
        return [x for b in av[1] for x in step(tuple(b) + rest, d)]
    if name in ("MAX_REPEAT", "MIN_REPEAT"):
        low, high, inside = av
        return (step(rest, d) if low == 0 else []) + (step(tuple(inside) + ((op, (max(low - 1, 0), high - 1, inside)),) + rest, d) if high else [])
    sys.exit("countries.py: %s in a pattern" % name)


def ends(seq):
    """how many digits may still follow: a set"""
    out = {0}
    for op, av in seq:
        name = str(op)
        if name in ("LITERAL", "IN"):
            one = {1}
        elif name == "SUBPATTERN":
            one = ends(av[3])
        elif name == "BRANCH":
            one = set().union(*(ends(b) for b in av[1]))
        else:
            low, high, inside = av
            inner, one, total = ends(inside), set(), {0}
            for n in range(min(high, 20) + 1):
                if n >= low:
                    one |= total
                total = {a + b for a in total for b in inner if a + b <= 20}
        out = {a + b for a in out for b in one if a + b <= 20}
    return out


def after(patterns, d):
    """patterns, each with the lengths its numbers have, once the digit d is read"""
    return [(x, lens) for seq, lens in patterns for x in step(seq, d)]


def left(patterns, read):
    """the whole lengths of the numbers that can still come, READ digits being read"""
    return set().union(*({n + read for n in ends(seq)} & lens for seq, lens in patterns)) if patterns else set()


def ranges(costly, ordinary, prefix="", unsure=frozenset(range(21))):
    """(beginning, the lengths at which an ordinary number begins so too): the
    costly numbers begin so and are of another length. Where both have the
    same length more digits are looked at, seven at most"""
    n = len(prefix)
    dear, plain = left(costly, n) & unsure, left(ordinary, n)
    out = [(prefix, plain)] if prefix and dear - plain else []
    if (dear & plain or not prefix) and n < 7:
        for d in "0123456789":
            out += ranges(after(costly, d), after(ordinary, d), prefix + d, dear & plain if prefix else dear)
    return out


codes = {}
for t in ET.parse(sys.argv[1]).getroot().iter("territory"):
    c = codes.setdefault(t.get("countryCode"), {"min": 99, "max": 0, "ordinary": [], "costly": []})
    for kind in ALL:
        e = t.find(kind)
        if e is None or e.find("possibleLengths") is None:
            continue
        n = list(lengths(e.find("possibleLengths").get("national")))
        if n == [-1]:
            continue
        c["max"] = max(c["max"], *n)
        if kind in ORDINARY or t.get("id") == "001":
            c["min"] = min(c["min"], *n)
        if kind in ORDINARY + COSTLY:
            c["costly" if kind in COSTLY else "ordinary"].append((tuple(sre.parse(re.sub(r"\s", "", e.findtext("nationalNumberPattern")))), set(n)))
print("""/*
 * countries.h -- how long a number is behind its country code. Made by
 * tools/countries.py from the metadata of libphonenumber %s
 * (https://github.com/google/libphonenumber, Copyright The Libphonenumber
 * Authors, Apache License 2.0: ../LICENSE-countries); not written by hand.
 *
 * code, the fewest digits of an ordinary number (a telephone at home, a
 * mobile), the most of any, and whether a 0 may stand first
 */
static const struct { const char *code; unsigned char min, max, zero; } countries[] = {""" % sys.argv[2])


def table(items):
    line = "\t"
    for item in items:
        if len(line + item) > 130:
            print(line.rstrip())
            line = "\t"
        line += item + " "
    print(line.rstrip().rstrip(",") + "\n};")


table('{ "%s", %d, %d, %d },' % (code, c["min"], c["max"], bool(left(after(c["ordinary"], "0"), 1))) for code, c in sorted(codes.items()))
print("""
/*
 * premium, shared-cost and personal numbers: how they begin, and the lengths,
 * a bit each, at which an ordinary number begins so too (0: none does)
 */
static const struct { const char *begin; unsigned int ordinary; } premium[] = {""")
table('{ "%s%s", %s },' % (code, r, hex(sum(1 << n + len(code) for n in plain)) if plain else "0")
      for code, c in sorted(codes.items()) if c["costly"] for r, plain in ranges(c["costly"], c["ordinary"]))
