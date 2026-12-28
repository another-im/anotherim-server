#!/usr/bin/env bash
# docs/upstream.md, the pins and the patches hold together. The page's tables
# between `<!-- made ... -->` and `<!-- end -->` are made from the headers of the
# patches and from <server>/upstream.txt; nobody writes them by hand.
#
#   tests/upstream.sh           the checks (also in `make test-component`)
#   tests/upstream.sh --write   makes the tables anew
#   tests/upstream.sh --ask     asks GitHub what became of the pull requests named
#
# Checked: every patch is <server>/patches/<project>/NN-name.patch, no number
# twice, with a header of Subject, Why, Upstream and Applies-to; every
# upstream.txt has five words a line; the page is what they give; no sum or
# digest stands in a build's file instead; each Dockerfile gets what it asks
# for. No image, no network but for --ask, a second.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
page=docs/upstream.md fail=0
check() { if [ -z "$2" ]; then echo "ok    $1"; else echo "FAIL  $1:"; sed 's/^/        /' <<<"$2"; fail=1; fi; }

header() {  # header FILE NAME: that line of the patch's header, the lines it goes on in joined
    awk -v name="$2: " '/^$/ { exit } /^[A-Z][A-Za-z-]*: / { on = index($0, name) == 1; if (on) printf "%s", substr($0, length(name) + 1); next }
        on && /^  / { sub(/^ +/, " "); printf "%s", $0 }' "$1"
}
state() {   # an Upstream: line as the page says it
    local s=$1 out= w
    case $s in
        offered\ *) s=${s#offered }
            for w in ${s%%;*}; do out="$out${out:+ and }[#${w##*/}]($w)"; done
            echo "offered, $out$([[ $s != *\;* ]] || echo ";${s#*;}")" ;;
        taken\ *) echo "taken in ${s#taken }" ;;
        "not offered"*) echo "not offered yet${s#not offered}" ;;
        *) echo "$s" ;;
    esac
}
patches() {     # patches DIR: its table
    local p n=0 rows=
    for p in "$1"/*.patch; do
        n=$((n + 1)) name=${p##*/}
        rows+="| [\`${name%.patch}\`](../$p) | $(header "$p" Subject) | $(header "$p" Why) | $(state "$(header "$p" Upstream)") |"$'\n'
    done
    printf '%s\n\n%s\n%s\n%s' "$n $([ $n = 1 ] && echo patch || echo patches), applied in the order of the numbers." \
        '| patch | what it does | why | upstream |' '|---|---|---|---|' "$rows"
}
pins() {    # pins FILE: its table
    echo '| what | version | sum | licence | from |'; echo '|---|---|---|---|---|'
    awk '!/^#/ && NF { f = $5; gsub(/\{version\}/, $2, f); printf "| `%s` | `%s` | `sha256:%s` | %s | `%s` |\n", $1, $2, substr($3, 1, 12), $4, f }' "$1"
}
made() {    # the page, its tables made anew
    local line what arg skip=
    while IFS= read -r line; do
        case $line in
            '<!-- made '*) read -r _ _ what arg _ <<<"$line"; echo "$line"; skip=1
                case $what in patches) patches "$arg" ;; pins) pins "$arg" ;; *) echo "($what?)" ;; esac ;;
            '<!-- end -->') skip=; echo "$line" ;;
            *) [ -n "$skip" ] || echo "$line" ;;
        esac
    done < "$page"
}
files=$(find ejabberd prosody openfire -name '*.patch' | sort)
[ -n "$files" ] || { echo "FAIL  no patches found"; exit 1; }
case ${1:-} in
    --write) made > "$page.new" && cat "$page.new" > "$page"; rm "$page.new"; exit ;;
    --ask) for p in $files; do
            for u in $(header "$p" Upstream | grep -oE 'https://github\.com/[^ ;]+/pull/[0-9]+'); do
                r=${u#https://github.com/}
                s=$(curl -fsS "https://api.github.com/repos/${r/\/pull\//\/pulls\/}" | sed -n 's/^  "\(state\|merged_at\)": "\{0,1\}\([^",]*\).*/\2/p' | xargs)
                [ "$s" = "open null" ] || echo "$p: $u is: ${s:-no answer}"
            done
        done; exit ;;
esac
check "every patch is patches/<project>/NN-name.patch ($(wc -l <<<"$files"))" \
    "$(grep -vE '^(ejabberd|prosody|openfire)/patches/[a-z0-9_-]+/[0-9][0-9]-[a-z0-9-]+\.patch$' <<<"$files")"
check "no number twice in a project" "$(sed -E 's|/([0-9]+)-[^/]*$|/\1|' <<<"$files" | uniq -d)"
check "every header has Subject, Why, Upstream and Applies-to" "$(for p in $files; do
    for h in Subject Why Upstream Applies-to; do [ -n "$(header "$p" $h)" ] || echo "$p: no $h"; done
    [[ $(header "$p" Upstream) =~ ^(offered\ https://|taken\ |not\ offered|not\ for\ upstream) ]] || echo "$p: Upstream is offered URL, taken VERSION, not offered or not for upstream"
done)"
check "every line of upstream.txt has its five words, the sum among them" \
    "$(awk '!/^#/ && NF && (NF != 5 || $3 !~ /^[0-9a-f]+$/ || length($3) != 64) { print FILENAME ": " $0 }' {ejabberd,prosody,openfire}/upstream.txt)"
check "the page has a table for every project with patches and every upstream.txt" "$(
    for d in $(dirname $files | sort -u); do grep -qF "<!-- made patches $d -->" "$page" || echo "$d"; done
    for f in {ejabberd,prosody,openfire}/upstream.txt; do grep -qF "<!-- made pins $f -->" "$page" || echo "$f"; done)"
check "the page is what the patches and pins give (tests/upstream.sh --write makes it so)" "$(diff "$page" <(made) | cut -c1-160 | head -20)"
check "no sum, digest or commit in a build's file: they are in upstream.txt" "$(
    git ls-files -- '*Dockerfile' '*.sh' 'openfire/*/pom.xml' ':!tests' ':!components' | xargs grep -HnoE '\b([0-9a-f]{64}|[0-9a-f]{40})\b' | cut -c1-120)"
check "what is taken beside the servers, in the Makefile and by the parts' own Dockerfiles, is on the page" "$(
    git ls-files -- Makefile 'components/*Dockerfile' | xargs grep -HoE '\b([0-9a-f]{64}|[0-9a-f]{40})\b' | sort -u | while IFS=: read -r f s; do
        [ ${#s} = 40 ] || s=sha256:${s:0:12}
        grep -qF -- "\`$s\`" "$page" || echo "$s of $f"
    done)"
check "each Dockerfile gets what it asks for" "$(for s in ejabberd prosody openfire; do scripts/upstream.sh args $s 2>&1 >/dev/null; [ -n "$(scripts/upstream.sh args $s 2>/dev/null)" ] || echo "$s: nothing"; done)"
[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
