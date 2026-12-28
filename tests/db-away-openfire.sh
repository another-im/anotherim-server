#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# PostgreSQL away under a running Openfire: what a person who signs in then
# is told (openfire/patches/openfire/31-database-away.patch). The same as
# tests/db-away.sh for ejabberd.
#
#   IMAGE=... tests/db-away-openfire.sh      `make test-db-away SERVER=openfire`
#
# With PostgreSQL stopped: a right password, over SASL and SASL2, and a
# device's token end in temporary-auth-failure. With PostgreSQL there and
# silent (its container paused) a login may wait without an answer, for the
# database's driver has no time limit; what is answered is never
# not-authorized. Twenty-five tries shut nobody out, with a silent one also
# when the client gives them up (openfire/patches/openfire/34-abandoned-login).
# PostgreSQL back: the same password and the same token sign in, and a wrong
# password is not-authorized; ten wrong ones shut that person out as ever,
# also when the client is gone before it hears so. The tries that are given up
# come by TCP, by the WebSocket and by BOSH, for a person each.
# APUSHD_IMAGE is the push service's image. KEEP=1 leaves the containers.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
: "${IMAGE:?IMAGE=<the image of Openfire>}"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false SERVER=openfire
DOMAIN=dbaway-openfire.test
project anotherim-dbaway-openfire
project_free
state=$root/state/$DOMAIN
cd "$root"
mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
wss=wss:/ws/@localhost bosh=bosh:/http-bind/@localhost
client() { xmpp_client "container:$(compose ps -q openfire)" "$@"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN, project $COMPOSE_PROJECT_NAME"; return; fi
    "$ENGINE" unpause "$(compose ps -aq postgres)" >/dev/null 2>&1 || true
    [ -z "${COMPOSE_FILE:-}" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    wipe
}
on_exit cleanup
wipe
mk env IP=127.0.0.1 SERVER=openfire WITH_WEB=no IMAGE="$IMAGE" ${APUSHD_IMAGE:+APUSHD_IMAGE="$APUSHD_IMAGE"} >/dev/null
mk certs-selfsigned >/dev/null
export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$root/tests/compose.openfire.yaml:$("$here/noports.sh" "$state")
mk up >/dev/null 2>&1 || true
check "Openfire is up" wait_for 240 eval 'compose exec -T openfire openfirectl status >/dev/null 2>&1'
[ "$fail" = 0 ] || { compose logs --tail 60 openfire; exit 1; }
for u in ann bob web bosh eve; do compose exec -T openfire openfirectl register $u secret-$u >/dev/null; done
token=$(client token localhost 5223 "ann@$DOMAIN" secret-ann phone | sed -n 's/^token //p')

# ann signs in by password over SASL and SASL2, and by her token; bob, who has not signed in since the start, by his password
tries() {
    client mechs localhost 5223 "ann@$DOMAIN" secret-ann SCRAM-SHA-256 2>&1 | grep '^sasl' &
    client tokenlogin localhost 5223 "ann@$DOMAIN" "$token" phone 2>&1 | grep '^token' &
    client mechs localhost 5223 "bob@$DOMAIN" secret-bob SCRAM-SHA-256 2>&1 | grep '^sasl' | sed 's/^/bob: /' &
    wait
}
all() { [ "$(grep -cE "^(bob: )?(sasl2? SCRAM-SHA-256|token login): $1" <<<"$out")" = 5 ]; }
away() {    # away WORD: what is said while PostgreSQL is
    local t=$SECONDS
    out=$(PATIENCE=150 tries || true)
    sed 's/^/      /' <<<"$out"
    check "$1: a right password or token is told to come later, over SASL and SASL2 ($((SECONDS - t)) s)" all "refused temporary-auth-failure"
    out=$(PATIENCE=150 client atonce localhost 5223 "ann@$DOMAIN" secret-ann 25 2>&1 || true)
    sed 's/^/      /' <<<"$out"
    check "$1: so are twenty-five at once" has "at once: 25 refused temporary-auth-failure"
}
back() {
    local t=$SECONDS
    wait_for 60 eval 'grep "^sasl2 SCRAM-SHA-256: accepted" <<<"$(client mechs localhost 5223 "ann@$DOMAIN" secret-ann SCRAM-SHA-256 2>&1)" >/dev/null' || true
    out=$(tries || true; client mechs localhost 5223 "ann@$DOMAIN" wrong SCRAM-SHA-256 2>&1 | grep '^sasl' | sed 's/^/wrong: /' || true
        client mechs localhost 5223 "nobody@$DOMAIN" wrong SCRAM-SHA-256 2>&1 | grep '^sasl' | sed 's/^/nobody: /' || true)
    sed 's/^/      /' <<<"$out"
    check "$1: password and token sign in, nobody was shut out ($((SECONDS - t)) s)" all accepted
    check "$1: a wrong password is refused as ever, and a name nobody has in the same words" \
        has "wrong: sasl SCRAM-SHA-256: refused not-authorized" "wrong: sasl2 SCRAM-SHA-256: refused not-authorized" \
            "nobody: sasl SCRAM-SHA-256: refused not-authorized" "nobody: sasl2 SCRAM-SHA-256: refused not-authorized"
}
compose stop -t 5 postgres >/dev/null 2>&1
away "PostgreSQL stopped"
compose start postgres >/dev/null 2>&1
back "PostgreSQL started again"
# (by the engine: podman compose pauses, and does not take it back)
"$ENGINE" pause "$(compose ps -q postgres)" >/dev/null
out=$(PATIENCE=45 tries || true
    PATIENCE=45 client atonce localhost 5223 "ann@$DOMAIN" secret-ann 25 2>&1 &
    PATIENCE=45 client atonce $wss 5443 "web@$DOMAIN" secret-web 25 2>&1 | sed 's/^/WebSocket: /' &
    PATIENCE=45 client atonce $bosh 5443 "bosh@$DOMAIN" secret-bosh 25 2>&1 | sed 's/^/BOSH: /' &
    wait)
sed 's/^/      /' <<<"$out"
check "PostgreSQL silent: nobody is told that a right password or token is wrong" eval '[ -n "$out" ] && ! grep -q not-authorized <<<"$out"'
"$ENGINE" unpause "$(compose ps -aq postgres)" >/dev/null
back "PostgreSQL answers again"
t=$SECONDS
signs_in() { out=$(client atonce "$1" 5443 "$2@$DOMAIN" "secret-$2" 1 2>&1 || true); has "at once: 1 accepted"; }
check "PostgreSQL answers again: nor was who gave up twenty-five tries over the WebSocket" wait_for 20 signs_in $wss web
echo "      ($((SECONDS - t)) s; $out)"
check "PostgreSQL answers again: nor over BOSH, at the latest when the server has given up those sessions" wait_for 90 signs_in $bosh bosh
echo "      ($((SECONDS - t)) s; $out)"
for _ in $(seq 5); do client mechs localhost 5223 "bob@$DOMAIN" wrong SCRAM-SHA-256 >/dev/null 2>&1 || true; done   # two tries each
out=$(client mechs localhost 5223 "bob@$DOMAIN" secret-bob SCRAM-SHA-256 2>&1 || true)
check "ten wrong passwords shut a person out, as ever" has "sasl SCRAM-SHA-256: refused not-authorized" "sasl2 SCRAM-SHA-256: refused not-authorized"
client hangup $wss 5443 "eve@$DOMAIN" wrong 10 2>&1 | sed 's/^/      /' || true
sleep 2
check "so do ten over the WebSocket whose client is gone before it hears the answer" eval '! signs_in $wss eve && has "at once: 1 refused not-authorized"'
[ "$fail" = 0 ] || compose logs --no-log-prefix --since 6m openfire 2>&1 | grep -E ' (WARN|ERROR) ' | cut -c1-200 | awk '{k = $0; sub(/^[^ ]+ [^ ]+ /, "", k)} !n[k]++' | tail -25
exit "$fail"
