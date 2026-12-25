#!/usr/bin/env bash
# docs/out-of-standard.md against the code: every https://ns.another.im/ name
# our code has stands on the page, and none on the page is unknown (it is in
# this repository's code, or tests/out-of-standard.names says whose it is).
#
#   tests/out-of-standard.sh                 the names
#   tests/out-of-standard.sh FILE            also the rows shared with FILE,
#                                            libtacky's docs/out-of-standard.md:
#                                            same first three cells, word for word
#
# The code is every file git knows but the docs, the CHANGELOG and the tests.
# A row of the page is shared unless it stands under "Of the server alone".
# No image, no network. Exit status 0 when every check holds.
set -uo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root" || exit 1
page=docs/out-of-standard.md fail=0
check() { if [ -z "$2" ]; then echo "ok    $1"; else echo "FAIL  $1:"; sed 's/^/        /' <<<"$2"; fail=1; fi; }
names() { grep -hoE 'https://ns\.another\.im/[a-z][a-z0-9/-]*' "$@" | sed 's|^https://ns\.another\.im/||; s|/*$||' | sort -u; }

code=$(git ls-files -z -- . ':!docs' ':!tests' ':!*/test/*' ':!*/src/test/*' ':!CHANGELOG.md' | xargs -0 grep -lI 'ns\.another\.im' | tr '\n' '\0' | xargs -0 grep -hoE 'https://ns\.another\.im/[a-z][a-z0-9/-]*' | sed 's|^https://ns\.another\.im/||; s|/*$||' | sort -u)
others=$(sed -n 's/^\([a-z][^ ]*\) .*/\1/p' tests/out-of-standard.names | sort -u)
paged=$(names "$page")
waits=$(grep -F '<!-- waits:' "$page" | names)     # names of rows whose branch is not merged
check "every name in our code is on the page ($(wc -l <<<"$code"))" "$(comm -23 <(echo "$code") <(echo "$paged"))"
check "every name on the page is known: the code's, or another repository's ($(wc -l <<<"$paged"))" \
    "$(comm -23 <(echo "$paged") <(printf '%s\n' "$code" "$others" "$waits" | sort -u))"
waiting=$(sed -n 's/.*<!-- waits: \(.*\) -->.*/\1/p' "$page" | paste -sd, - | sed 's/,/, /g')
[ -z "$waiting" ] || echo "--    rows whose branch is not here yet (take the comment away with the merge, or the row out): $waiting"
check "tests/out-of-standard.names has no name the page lacks" "$(comm -23 <(echo "$others") <(echo "$paged"))"
check "every row has its eight cells" "$(awk -F' [|] ' '/^\| / && NF != 8 { print FNR ": " substr($0, 1, 90) }' "$page")"

if [ $# -gt 0 ]; then
    # the rows, "first cell TAB second TAB third"
    rows() { awk -F' [|] ' '/^## Of the /{ alone = 1 } /^## / && !/^## Of the /{ alone = 0 } /^\| / && !/^\| Name /&& (all || !alone) { sub(/^\| /, "", $1); print $1 "\t" $2 "\t" $3 }' all="$2" "$1" | sort; }
    check "the shared rows are the same word for word in $1" \
        "$(comm -23 <(rows "$page" '') <(rows "$1" 1) | cut -f1 | sed 's/$/ (missing there, or other words)/')"
fi
[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
