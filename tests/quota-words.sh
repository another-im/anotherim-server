#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# A person is told when 80 and 95 per cent of the space for messages are used
# (QUOTA_MESSAGES, or a limit of the account's own): live, on each server.
#
#   IMAGE=... tests/quota-words.sh [ejabberd|prosody|openfire]      `make test-quota-words [SERVER=]`
#
# uma has 1 MiB of her own where nobody has a limit, and vic sends her messages of
# 40000 bytes and more while she is away. The hourly run is made at once:
# nothing under 80; past it one word, which waits for her; none at another run, nor after a restart; past 95 one more, on a
# session that is there; past the limit her oldest messages go and nothing is said at each run;
# with more room, then less again, she is told anew. vic, who has as much and no
# limit, hears nothing. The words themselves: that the oldest are gone and a new
# one arrives. In a cluster: tests/cluster.sh.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-${SERVER:-ejabberd}}
: "${IMAGE:?IMAGE=<the image of $SERVER>}"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false SERVER
DOMAIN=words-$SERVER.test
project anotherim-words-$SERVER
project_free
state=$root/state/$DOMAIN
cd "$root"
mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
c() { local cmd=$1; shift; xmpp_client "container:$(compose ps -q "$SERVER")" "$cmd" localhost 5223 "$@" 2>&1 || true; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN, project $COMPOSE_PROJECT_NAME"; return; fi
    [ -z "${COMPOSE_FILE:-}" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    wipe
}
on_exit cleanup
goes="are deleted from your history on the server"; [ $SERVER != openfire ] || goes="may be deleted from the server"
quota() { scripts/quota.sh $DOMAIN "$@"; }
case $SERVER in
    ejabberd)
        up() { compose exec -T ejabberd ejabberdctl started >/dev/null 2>&1; }
        account() { compose exec -T ejabberd ejabberdctl register "$1" $DOMAIN "secret-$1" >/dev/null; }
        run() { compose exec -T ejabberd ejabberdctl account_quota_cleanup >/dev/null; } ;;
    prosody)
        up() { compose exec -T prosody prosodyctl shell host list >/dev/null 2>&1; }
        account() { compose exec -T prosody prosodyctl register "$1" $DOMAIN "secret-$1" >/dev/null; }
        run() { compose exec -T prosody prosodyctl shell quota trim $DOMAIN >/dev/null; } ;;
    openfire)
        octl() { compose exec -T openfire openfirectl "$@"; }
        up() { octl status >/dev/null 2>&1; }
        account() { octl register "$1" "secret-$1" >/dev/null; }
        property() { octl api POST system/properties "{\"key\":\"plugin.anotherim.quota.$1\",\"value\":\"$2\"}" >/dev/null; }
        run() { property interval 3; sleep 12; property interval 3600; } ;;    # (each look at the clock is five seconds from the last)
    *) echo "quota-words.sh: no such server: $SERVER" >&2; exit 2 ;;
esac
used() { quota get "$1" | sed -n 's/.*"messages":{[^}]*"used":\([0-9]*\).*/\1/p'; }
# fill COUNT SIZE: vic sends uma as many, she fetches them (what waits counts too, on Openfire a second time), and they are in her archive
fill() {
    local before; before=$(used uma)
    c mamfill vic@$DOMAIN secret-vic uma@$DOMAIN "$1" "$2" >/dev/null
    arrived() { [ "$(used uma)" -ge $((before + $1 * $2)) ]; }
    wait_for 60 arrived "$1" "$2" || true
    c recv uma@$DOMAIN secret-uma 2 >/dev/null
    wait_for 60 arrived "$1" "$2" || true
    echo "      uma has $(used uma) bytes of messages"
}
# words WHERE: what the server itself said, in $got's lines WHERE (`message`: what came, `archived`)
words() { grep "^$1 $DOMAIN " <<<"$got" | cut -d' ' -f3- || true; }
# hear: what it said to uma since the last time, in $new; on ejabberd a client like this one reads what it missed in the archive
where=message; [ $SERVER != ejabberd ] || where=archived
heard=0
hear() {
    got=$(c recv uma@$DOMAIN secret-uma 3 | cut -c1-400)
    new=$(words $where)
    [ $where = message ] || { local n; n=$(grep -c . <<<"$new" || true); new=$(tail -n +$((heard + 1)) <<<"$new"); heard=$n; }
    [ -z "$new" ] || sed 's/^/      she hears: /' <<<"$new"
}
silent() { hear; [ -z "$new" ]; }
one() { [ "$(grep -c . <<<"$new")" = 1 ] && [[ "$new" == $1 ]]; }

wipe
mk env IP=127.0.0.1 SERVER=$SERVER WITH_WEB=no IMAGE="$IMAGE" ${APUSHD_IMAGE:+APUSHD_IMAGE="$APUSHD_IMAGE"} >/dev/null
mk certs-selfsigned >/dev/null
{ echo "services:"; echo "  $SERVER: {ports: !reset []}"; [ $SERVER = ejabberd ] || echo "  turn: {ports: !reset []}"; } > "$state/rig.yaml"    # nothing on the host
export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$("$here/noports.sh" "$state"):$state/rig.yaml
mk up >/dev/null 2>&1 || true
check "$SERVER is up" wait_for 240 up
[ "$fail" = 0 ] || { compose logs --tail 60 "$SERVER"; exit 1; }
for u in uma vic; do account $u; done
quota set uma messages 1M >/dev/null

fill 20 40000
run
check "under 80 per cent nothing is said" silent
fill 1 45000
run
hear
check "past 80 one word waited for her" one "8[0-4] % of your space for *"
check "... of the bytes and the limit, and what comes when it is full" \
    eval '[[ "$new" == *" on '$DOMAIN' is used ("*" of 1 MiB). When it is full, your oldest messages $goes; new ones still arrive." ]]'
run
check "another run says nothing" silent
compose restart "$SERVER" >/dev/null 2>&1
check "$SERVER is back" wait_for 240 up
run
check "nor after a restart" silent

fill 3 52000
live=$(mktemp)
c recv uma@$DOMAIN secret-uma 40 >"$live" & hearing=$!
sleep 4; run; wait $hearing || true
got=$(cut -c1-400 "$live"); rm -f "$live"
new=$(words message); sed 's/^/      she hears: /' <<<"$new"
check "past 95, while she is there: one word at once" one "9[5-9] % *"
hear

first=$(c held uma@$DOMAIN secret-uma | grep '^mam: ')
for _ in 1 2; do fill 3 60000; run; done
check "past the limit nothing is said at each run" silent
last=$(c held uma@$DOMAIN secret-uma | grep '^mam: ')
echo "      before: $first; after: $last"
check "it is as the words said: her oldest messages are gone, the space holds" \
    eval '[ "$(used uma)" -le 1048576 ] && { [ $SERVER = openfire ] || [ "$(sed "s/^mam: \([0-9]*\) .*/\1/" <<<"$last")" -lt $(($(sed "s/^mam: \([0-9]*\) .*/\1/" <<<"$first") + 6)) ]; }'
c send vic@$DOMAIN secret-vic uma@$DOMAIN "a new one" >/dev/null
hear
check "... and a new one arrives" grep -qxE "(message|archived) vic@$DOMAIN/.* a new one" <<<"$got"

quota set uma messages unlimited >/dev/null
run
quota set uma messages 1200K --yes >/dev/null
run
hear
check "with no limit, then one again, she is told anew" one "8? % *"
got=$(c recv vic@$DOMAIN secret-vic 3 | cut -c1-400)
check "vic has no limit and hears nothing" [ -z "$(words message; words archived)" ]
check "no error of the quota in the log" eval '! compose logs --no-log-prefix "$SERVER" 2>&1 | grep -iE "(error|warn).*(quota|is not told)"'
exit "$fail"
