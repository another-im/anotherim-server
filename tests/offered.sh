#!/usr/bin/env bash
# The servers a release offers (the file scripts/offered; here a list of the test's
# own, on which two are not there yet): what make says of the others, and that a deployment on one of them is left as it is, byte for
# byte. And what a new deployment has when nothing is chosen. No container
# (tests/compat/engine stands for the engine). ~20 s.
#
#   tests/offered.sh        `make test-offered`
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
unset SERVERS SERVER IMAGE NEW_PARTS
tmp=$(mktemp -d)
[ -d "$tmp" ] || exit 1
cleanup() { cd "$tmp" && cd .. && rm -rf -- "$(basename "$tmp")"; }
on_exit cleanup
mkdir "$tmp/new" "$tmp/old"
tar -C "$root" --exclude=./state --exclude=./.git --exclude=./dist -cf - . | tar -xf - -C "$tmp/new"
printf '%s\n' "ejabberd here" "prosody 2031.05-2" "openfire 2031.05-3" > "$tmp/new/scripts/offered"
git -C "$root" archive "${OLD:-3dfc3f50813d}" | tar -xf - -C "$tmp/old"      # 202612.2
cat > "$tmp/compose" <<'SH'
#!/bin/sh
echo "$*" >> "$(dirname "$0")/ran"
SH
chmod +x "$tmp/compose"
mk() { local t=$1; shift; make -C "$tmp/$t" --no-print-directory -s "$@" ENGINE="$here/compat/engine" COMPOSE="$tmp/compose" REGISTRY=registry.example.org/im 2>&1; }
# all of a directory: names, modes, times and bytes
whole() { (cd "$1" && find . -printf '%P %m %T@ %s\n' | sort; find . -type f -print0 | sort -z | xargs -0 cat) | sha256sum; }

lists() {   # what a list offers, for the words
    here_s=$(awk '!/^#/ && $2 == "here" { print $1 }' "$tmp/new/scripts/offered")
    offers=$(paste -sd, - <<<"$here_s" | sed 's/,/, /g; s/, \([^,]*\)$/ or \1/')
    titles=${offers/ or / and }
}
lists
n=0
while read -r s r; do
    n=$((n + 1)) d=$s.example.org
    out=$(mk new env DOMAIN=new.$d IP=192.0.2.8 SERVER=$s) && rc=0 || rc=$?
    echo "      $out"
    check "make env SERVER=$s: refused, it comes with $r, and nothing is written" \
        eval '[ $rc != 0 ] && grep -q "SERVER=$s comes with $r\. This release offers SERVER=$offers\." <<<"$out" && [ ! -e "$tmp/new/state/new.$d" ]'
    out=$(mk new setup DOMAIN=new.$d IP=192.0.2.8 SERVER=$s ADMIN_PASSWORD=secret-$$) && rc=0 || rc=$?
    check "make setup SERVER=$s: the same, and nothing is left of it" eval '[ $rc != 0 ] && grep -q "SERVER=$s comes with $r\." <<<"$out" && [ ! -e "$tmp/new/state/new.$d" ]'
    for t in image publish modules; do
        out=$(mk new $t SERVER=$s VERSION=2026.12-3) && rc=0 || rc=$?
        check "make $t SERVER=$s: refused the same way" eval '[ $rc != 0 ] && grep -q "SERVER=$s is not in this release: it comes with $r" <<<"$out"'
    done
    # one that 202612.2 made, with old names and a part, started
    mk old env DOMAIN=$d IP=192.0.2.8 SERVER=$s TACKYGRAM=1 TG_API_ID=1 TG_API_HASH=x TACKYGRAM_IMAGE=registry.example.org/im/tackygram:0.6 >/dev/null
    rm -f "$tmp/old/state/$d/unstarted"
    mkdir -p "$tmp/new/state"; cp -a "$tmp/old/state/$d" "$tmp/new/state/$d"
    check "(202612.2 made it, in the old names)" grep -qx TACKYGRAM=1 "$tmp/new/state/$d/settings.env"
    before=$(whole "$tmp/new/state/$d"); rm -f "$tmp/ran"
    for t in "env IP=192.0.2.8" "env IP=192.0.2.8 SERVER=$s" "env IP=192.0.2.8 SERVER=ejabberd" "env IP=192.0.2.8 SERVER=ejabberd CONVERTED=1" \
        "env IP=192.0.2.8 IMAGE=registry.example.org/im/anotherim-server:2026.12-3" up update down logs status check certs-selfsigned show; do
        out=$(mk new $t DOMAIN=$d) && rc=0 || rc=$?
        check "a deployment of 202612.2 on $s: make $t stops and says to stay" \
            eval '[ $rc != 0 ] && grep -qi "state/$d runs on $s, which comes with $r; this release is for $titles alone\. Stay on 202612\.2 until then" <<<"$out"'
    done
    out=$(mk new setup DOMAIN=$d IP=192.0.2.8 ADMIN_PASSWORD=secret-$$) && rc=0 || rc=$?
    check "a deployment of 202612.2 on $s: make setup refuses it, as there already" eval '[ $rc != 0 ] && grep -q "is there already, and setup is for a new deployment\. Nothing was changed" <<<"$out"'
    echo "      $out"
    check "and nothing of it was touched: every file, mode, time and byte as before, no engine asked" \
        eval '[ "$(whole "$tmp/new/state/$d")" = "$before" ] && [ ! -e "$tmp/ran" ]'
done < <(awk '!/^#/ && NF == 2 && $2 != "here"' "$tmp/new/scripts/offered")
check "two servers were refused" [ $n = 2 ]
check "this release's own list: each server of the tree, and no other" \
    [ "$(awk '!/^#/ && NF { print $1 }' "$root/scripts/offered" | sort | xargs)" = "$(cd "$root" && ls -d */server | sed 's,/server,,' | sort | xargs)" ]
# from here on this release's own list
cp "$root/scripts/offered" "$tmp/new/scripts/offered"; lists
out=$(mk new show)
for s in $here_s; do check "make show offers $s" grep -qE "^  $s +[A-Za-z]+, speaks" <<<"$out"; done
for s in $(awk '!/^#/ && NF == 2 && $2 != "here" { print $1 }' "$root/scripts/offered"); do
    check "and says when $s comes, not what it can" eval 'grep -qE "^  $s +comes with" <<<"$out" && ! grep -E "with .*$s" <<<"$(grep -v "comes with" <<<"$out")" >/dev/null'
done
check "a server nobody has is no server" grep -q "SERVER is $offers, not 'other'" <<<"$(mk new env DOMAIN=x.example.org IP=192.0.2.8 SERVER=other || true)"

# a new deployment, nothing chosen but the server, and that not on ejabberd: the same on each
for s in $here_s; do
    given=SERVER=$s; [ "$s" != ejabberd ] || given=
    mk new env DOMAIN=plain-$s.example.org IP=192.0.2.8 $given >/dev/null
    p=$tmp/new/state/plain-$s.example.org
    files=$(sed -n 's/^COMPOSE_FILE=//p' "$p/compose.env" | tr ':' ' ')
    have=$(cd "$tmp/new" && awk 'FNR == 1 { s = 0 } /^[a-z]/ { s = /^services:/ } s && /^  [a-z][a-z-]*:/ { sub(/:.*/, "", $1); print $1 }' $files | sort -u | paste -sd' ' -)
    want=$(printf '%s\n' apushd postgres web $s $([ $s = ejabberd ] || echo turn) | sort | paste -sd' ' -)
    check "$s, a plain make env: the server, its database, TURN, push and the web client, no other container ($have)" [ "$have" = "$want" ]
    check "$s: no other part is on" eval '! grep -E "^(EJABBERD_MACRO_)?(MUX|TACKYGRAM|DELTAGRAM|MATRIGRAM)=1|^WITH_[A-Z]*=1|^[A-Z0-9]*S3[A-Z]*=1" "$p/compose.env" "$p/settings.env"'
    check "$s: invitations and the CAPTCHA are on, registration goes by invitation, files and messages have no limit" \
        eval 'for l in REGISTRATION=restricted REGISTRATION_VIA=invite INVITES_ENABLED=1 CAPTCHA_ENABLED=1 UPLOAD_QUOTA=unlimited MESSAGE_QUOTA=unlimited; do grep -qE "^(EJABBERD_MACRO_)?$l\$" "$p/settings.env" || { echo "      no $l"; false; }; done'
done
# the web client: on in a new deployment, and no other gets it
for s in $here_s; do
    d=web-$s.example.org f=$tmp/new/state/web-$s.example.org/compose.env
    out=$(mk new env DOMAIN=$d IP=192.0.2.8 SERVER=$s)
    check "$s, new: the web client is on, said with its switch and what it waits for" \
        eval 'grep -q "^COMPOSE_FILE=.*:compose/web.yaml" "$f" && grep -q "a new deployment has the web client; WITH_WEB=no leaves it out" <<<"$out" &&
              grep -q "https://web.$d/ is there once you have set it up: .*docs/web.md, both to 127.0.0.1:5446" <<<"$out" && grep -q "WITH_WEB=yes" <<<"$(mk new show DOMAIN=$d)"'
    mk new env DOMAIN=$d IP=192.0.2.8 WITH_WEB=no >/dev/null; out=$(mk new env DOMAIN=$d IP=192.0.2.8)
    check "  turned off it stays off" eval '! grep -qE "compose.web|^WEB" "$f" && ! grep -q "web client" <<<"$out"'
    mk new env DOMAIN=no$d IP=192.0.2.8 SERVER=$s WITH_WEB=no >/dev/null; mk new env DOMAIN=no$d IP=192.0.2.8 >/dev/null
    check "  left out from the first on, too" eval '! grep -q compose.web "$tmp/new/state/no$d/compose.env"'
    mk old env DOMAIN=old$d IP=192.0.2.8 SERVER=$s >/dev/null; cp -a "$tmp/old/state/old$d" "$tmp/new/state/"
    out=$(mk new env DOMAIN=old$d IP=192.0.2.8)
    check "  one from 202612.2 without it gets none" eval '! grep -q compose.web "$tmp/new/state/old$d/compose.env" && [ ! -e "$tmp/new/state/old$d/web" ] && ! grep -q "web client" <<<"$out"'
done
check "make dns before there is a deployment lists web.<domain>, and without it when it is left out" \
    eval 'grep -qE "^web +IN A" <<<"$(mk new dns DOMAIN=zone.example.org IP=192.0.2.8)" && ! grep -qE "^web +IN A" <<<"$(mk new dns DOMAIN=zone.example.org IP=192.0.2.8 WITH_WEB=no)"'
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
