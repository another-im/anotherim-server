#!/usr/bin/env bash
# docs/upstream.md against the tree: every patch has exactly one row and every
# row its file; every pin on the page is the one the build uses, and every sum,
# digest and commit the build uses is on the page.
#
#   tests/upstream.sh        (also in `make test-component`)
#
# A pin's row names in its last cell the file and the words to look for there:
# the pin must stand on a line of that file with one of those words. Sums are
# shortened on the page to twelve digits. What only the tests use is not looked
# at. No image, no network, a second. Exit status 0 when every check holds.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
page=docs/upstream.md fail=0
check() { if [ -z "$2" ]; then echo "ok    $1"; else echo "FAIL  $1:"; sed 's/^/        /' <<<"$2"; fail=1; fi; }

files=$(find ejabberd prosody openfire -name '*.patch' -o -name '*.patch.proposed' | sort)
rows=$(sed -n 's/^| \[`[^`]*`\](\.\.\/\([^)]*\.patch[a-z.]*\)) |.*/\1/p' "$page" | sort)
[ -n "$files" ] && [ -n "$rows" ] || { echo "FAIL  no patches or no rows found"; exit 1; }
check "every patch has a row ($(wc -l <<<"$files"))" "$(comm -23 <(echo "$files") <(sort -u <<<"$rows"))"
check "every row has its patch" "$(comm -13 <(echo "$files") <(sort -u <<<"$rows"))"
check "no patch has two rows" "$(uniq -d <<<"$rows")"
check "every row of a patch says what, why and its state upstream" \
    "$(grep -E '^\| \[`[^`]*`\]\(\.\./[^)]*\.patch' "$page" | awk -F' [|] ' 'NF != 4 || $2 == "" || $3 == "" || $4 !~ /^(offered, \[#|not offered yet|state unknown|taken in )/ { print substr($0, 1, 100) }')"
check "the headings count the patches" "$(
    while read -r title dirs; do title=${title//_/ }
        n=$(for d in $dirs; do ls "$d"/*.patch; done | wc -l)
        grep -q "^### $title: $n patches" "$page" || echo "$title: $n patches"
    done <<'T'
ejabberd ejabberd/patches
Prosody prosody/patches
Openfire openfire/patches
Openfire's_plugins openfire/monitoring-patches openfire/httpfileupload-patches openfire/externalservicediscovery-patches
T
)"

# the page's pins, "pin TAB file TAB word word ..."
pins=$(awk -F' [|] ' '/^\| / && NF == 5 && $5 ~ /\]\(\.\.\// && $3 ~ /`/ {
    file = $5; sub(/^[^(]*\(\.\.\//, "", file); sub(/\).*/, "", file)
    n = split($5, w, "`"); words = ""; for (i = 2; i <= n; i += 2) words = words " " w[i]
    n = split($3, p, "`"); for (i = 2; i <= n; i += 2) print p[i] "\t" file "\t" words }' "$page")
[ -n "$pins" ] || { echo "FAIL  no pins found on the page"; exit 1; }
check "every pin on the page is the build's ($(wc -l <<<"$pins"))" "$(
    while IFS=$'\t' read -r pin file words; do
        found=
        for w in $words; do grep -F -- "$w" "$file" | grep -qF -- "${pin#sha256:}" && found=1; done
        [ -n "$found" ] || echo "$pin: not in $file beside $words"
    done <<<"$pins")"

# the build's: sums and digests (64 digits), commits (40)
used=$(git ls-files -- Makefile 'compose*.yaml' components ejabberd prosody openfire ':!*/test/*' ':!*.patch' ':!*.proposed' ':!*/src/*' ':!*.lua' |
    xargs grep -HoE '\b([0-9a-f]{64}|[0-9a-f]{40})\b' | sort -u)
check "every sum, digest and commit of the build is on the page" "$(
    while IFS=: read -r file sum; do
        # the page has one line for the community modules' sums
        if [ "$file" = prosody/modules.sha256 ] && [ ${#sum} = 64 ]; then continue; fi
        [ ${#sum} = 40 ] && short=$sum || short=sha256:${sum:0:12}
        grep -qF -- "\`$short\`" "$page" || echo "$short of $file"
    done <<<"$used")"
modules=$(sed -n 's/^[0-9a-f]\{64\}  \([^/]*\)\/.*/\1/p' prosody/modules.sha256)
check "every community module is named" "$(for m in $modules; do sed -n '/^The eight are/,/^$/p' "$page" | grep -qF "\`$m\`" || echo "$m"; done)"
[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
