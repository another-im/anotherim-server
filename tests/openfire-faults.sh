#!/bin/bash
# Openfire's log on the standard input: the exceptions and errors in it that
# concern our plugins (im.another...) or a class one of openfire/patches
# changes, each once, but for the ones a test brings about on purpose. A hook
# that throws is logged and the server goes on, so no other row sees it.
#   compose logs --no-log-prefix openfire | tests/openfire-faults.sh [EXPECTED...]
# EXPECTED: a text in such an error's first lines, from the test that causes it.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
changed=$(sed -n 's|^+++ b/.*src/\(main/\)\{0,1\}java/\(.*\)\.java.*|\2|p' "$root"/openfire/patches/*/*.patch | sort -u | tr / . )
ours=$(cd "$root/openfire" && find modules/*/src/main -name '*.java' | sed 's|.*/||; s|\.java$||')
{ for e in "$@"; do echo "expected $e"; done; for c in $changed; do echo "class $c"; echo "logger ${c##*.}"; done; for c in $ours; do echo "logger $c"; done; echo; cat; } | awk '
    !body && /^$/ { body = 1; next }
    !body { what = $1; sub(/^[a-z]+ /, ""); if (what == "expected") expected[$0]; else if (what == "class") class[$0]; else logger[$0]; next }
    function end(   t, e, k) {
        if (!block || !bad) { block = ""; bad = 0; return }
        for (e in expected) if (index(block, e)) { block = ""; bad = 0; return }
        k = block; gsub(/[0-9]+/, "", k)
        if (!(k in seen)) { seen[k]; printf "%s", block; n++ }
        block = ""; bad = 0
    }
    # a line of the log begins with its date; what follows without one belongs to it
    /^[0-9]+-[0-9]+-[0-9]+ [0-9:]+ / {
        end(); lines = 1; dump = 0; block = substr($0, 1, 240) "\n"
        name = $4; sub(/[:\[].*/, "", name)
        if ($3 == "ERROR" && name in logger) bad = 1
        next
    }
    # the threads as they stand, asked for with kill -3 (tests/openfire.sh): no error
    /^Full thread dump/ { dump = 1 }
    dump { next }
    {
        if (++lines <= 12) block = block "    " substr($0, 1, 200) "\n"
        if ($1 == "at") {
            f = $2; sub(/\(.*/, "", f); sub(/^.*\//, "", f); sub(/\.[^.]*$/, "", f); sub(/\$.*/, "", f)
            if (f ~ /^im\.another\./ || f in class) bad = 1
        }
    }
    END { end(); exit n > 0 }'
