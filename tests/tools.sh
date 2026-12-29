#!/usr/bin/env bash
# What a host needs for our scripts (scripts/tools.sh) is all they use: make env, dns, show, up and setup's beginning are
# run where nothing else is, on each server with every part. In place of every other program of this machine there is one
# that writes its name down and fails, so that a use is found though its complaint goes to /dev/null. Then each tool is
# taken away by itself: one line says which, and nothing is written. No container, no image. ~1 min.
#
#   tests/tools.sh       `make test-tools`
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
unset SERVERS SERVER IMAGE NEW_PARTS
tmp=$(mktemp -d)
[ -d "$tmp" ] || exit 1
on_exit 'rm -rf -- "$tmp"'
t=$tmp/t D=tools.example.org
mkdir "$t" "$tmp/had" "$tmp/others"
tar -C "$root" --exclude=./state --exclude=./.git --exclude=./dist -cf - . | tar -xf - -C "$t"
tools=$("$t/scripts/tools.sh" list) more=$("$t/scripts/tools.sh" list import)
real() { type -P "$1"; }
for w in $tools; do ln -s "$(real $w)" "$tmp/had/$w"; done
ln -s "$(real echo)" "$tmp/had/echo"        # (xargs calls it; a shell has its own, so nobody can tell that it is away)
printf '#!/bin/sh\necho "${0##*/} $*" >> "%s/used"\nexit 127\n' "$tmp" > "$tmp/other"; chmod +x "$tmp/other"
(IFS=:; for d in $PATH; do ls "$d" 2>/dev/null || :; done) | sort -u | grep -vxF "$(printf '%s\n' $tools echo make git podman docker dig drill host '[')" |
    (cd "$tmp/others" && while IFS= read -r w; do ln -s "$tmp/other" "$w"; done)
# (git is asked for the release and may be away in a tree without .git; the engine is a stand-in, with this machine's PATH)
# (what make up asks MUX for WITH_LIVEKIT=yes is answered here)
printf '#!/bin/sh\ncase "$*" in *"-matrix-gateway x") echo "-matrix-gateway: x"; exit 2 ;; esac\nPATH="%s" exec "%s/compat/engine" "$@"\n' "$PATH" "$here" > "$tmp/engine"
printf '#!/bin/sh\nexit 0\n' > "$tmp/compose"
chmod +x "$tmp/engine" "$tmp/compose"
mkdir "$tmp/fpush"; echo key > "$tmp/fpush/app.p12"
echo '{"app": {"type": "apple", "is_default_module": true, "apns": {"certFilePath": "/etc/fpush/app.p12", "certPassword": "p", "topic": "im.example"}}}' > "$tmp/fpush/modules.json"
make=$(real make) git=$(real git)
mk() { PATH=${P:-$tmp/had:$tmp/others} "$make" -C "$t" --no-print-directory -s "$@" ENGINE="$tmp/engine" COMPOSE="$tmp/compose" REGISTRY=registry.example.org/knows 2>&1; }
used() { [ ! -s "$tmp/used" ] || { sort "$tmp/used" | uniq -c | sed 's/^/      /'; return 1; }; }
clean() { ! grep -n 'not found' <<<"$out"; }

for s in ejabberd prosody openfire; do
    for parts in "" "WITH_TELEGRAM=yes WITH_MAIL=yes MAIL_ADMIN=ann WITH_WEBMAIL=yes WITH_MUX=yes WITH_SIP=yes SIP_TRUNK=pbx.lan:5070 SIP_USER=u1 SIP_PASSWORD=p WITH_NTFY=yes WITH_NEXTCLOUD=yes WITH_LIVEKIT=yes UPLOAD_STORE=s3" "WITH_SSO=yes PUSH_SERVICE=fpush PUSH_FPUSH_KEYS=$tmp/fpush"; do
        d=$s${parts:+-${#parts}}.$D e=$t/state/$s${parts:+-${#parts}}.$D/compose.env
        : > "$tmp/used"
        rc=0; out=$(mk env SERVER=$s DOMAIN=$d IP=192.0.2.8 IMAGE=registry.example.org/knows:1 $parts) || rc=$?
        check "$s${parts:+, $parts}: make env" eval '[ $rc = 0 ] && clean && used' || :
        [ $rc = 0 ] || { printf '%s\n' "$out" | tail -5; continue; }
        cp "$e" "$tmp/first"
        out=$(mk env DOMAIN=$d IP=192.0.2.8) || rc=$?
        check "  once more: nothing is taken for old names" eval '[ $rc = 0 ] && clean && used && ! grep "new names" <<<"$out" && [ "$(cat "$e")" = "$(cat "$tmp/first")" ]'
        out=$(mk dns DOMAIN=$d IP=192.0.2.8 IP6=2001:db8::8) || rc=$?
        check "  make dns" eval '[ $rc = 0 ] && clean && used && grep -q "IN SRV" <<<"$out"'
        out=$(mk show DOMAIN=$d) || rc=$?
        check "  make show" eval '[ $rc = 0 ] && clean && used'
        out=$(mk up DOMAIN=$d) || rc=$?
        check "  make up, to where compose is asked; compose.env is left as it is" \
            eval '[ $rc = 0 ] && clean && used && ! grep "new names" <<<"$out" && [ "$(cat "$e")" = "$(cat "$tmp/first")" ]' || :
        [ $rc = 0 ] || printf '%s\n' "$out" | tail -5
    done
done

# one away: every command says so in one line, and does nothing
d=ejabberd.$D
sums() { (cd "$t/state" && find . -type f -exec sha256sum {} + | sort); }
sums > "$tmp/sums"
mkdir "$tmp/less"
away() {    # away TOOL COMMAND...: with TOOL away
    rm -f "$tmp"/less/*; cp -P "$tmp"/had/* "$tmp/less/"; rm -f "$tmp/less/$1"
    local w=$1; shift
    rc=0; out=$(PATH=$tmp/less "$@" 2>&1) || rc=$?
    [ $rc != 0 ] && [ "$(wc -l <<<"$out")" = 1 ] && grep -q "this host has no $w, which" <<<"$out" && [ "$(sums)" = "$(cat "$tmp/sums")" ] ||
        { echo "      without $w, rc $rc: $out"; return 1; }
}
each() { local w bad=0; for w in $tools; do away "$w" "$@" || bad=1; done; return $bad; }
P() { P=$PATH mk "$@"; }
check "each tool away by itself: make env says which in one line, and writes nothing" each P env DOMAIN=new.$D IP=192.0.2.8
check "  make up" each P up DOMAIN=$d
check "  a script that is run without make" away cksum "$t/scripts/quota.sh" $d get ann
check "  the import, by what it needs besides" eval 'for w in $more; do ln -sf "$(real $w)" "$tmp/had/$w"; done; ln -s "$(real bash)" "$tmp/had/bash"; bad=0
    for w in $more; do IMPORT=$tmp away $w "$t/migrate/migrate.sh" names || bad=1; done; [ $bad = 0 ]'
check "two away: both are said" eval 'rm -f "$tmp"/less/*; cp -P "$tmp"/had/* "$tmp/less/"; rm "$tmp/less/fold" "$tmp/less/tr"; out=$(P=$tmp/less mk dns DOMAIN=$d IP=192.0.2.8 || :); grep -q "has no fold and no tr, which" <<<"$out"'
mkdir "$t/.git"
check "a tree that came by git: git too, since it tells the release" away git P show
ln -s "$git" "$tmp/less/git"; out=$(P=$tmp/less mk show)
check "  with git: make show" clean
needs=$(sed -n '/^## What the host needs/,/^## What .make setup/p' "$root/docs/install.md")
check "the operator's page names every one of them" \
    eval 'for w in $tools $more git; do grep -q "\`$w\`" <<<"$needs" || { echo "      not $w"; false; }; done'
exit $fail
