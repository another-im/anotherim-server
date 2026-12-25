#!/usr/bin/env bash
# A deployment on ejabberd with the Telegram gateway and the group rooms
# together (TACKYGRAM=1 MUX=1), as make env writes it, up for real: both
# components connect, each on its own listener with its own secret, and
# the gateway is granted its privileges. ~2 min.
#
#   tests/parts.sh       `make test-parts`
#
# IMAGE, APUSHD_IMAGE, MUX_IMAGE and TACKYGRAM_IMAGE are the images to run;
# nothing is published on the host (tests/compose.parts.yaml), and the
# compose project is COMPOSE_PROJECT_NAME (anotherim-parts-test), so that it
# stands beside any other rig. KEEP=1 leaves it up. tests/prosody.sh and
# tests/openfire.sh bring the same pair up on the other two servers.
#
# Checked: make env with both writes both parts' files and compose files;
# make show names both; ejabberd starts; apushd connects; MUX logs
# "connected as mux.<domain>" and the gateway "connected as
# telegram.<domain>"; the gateway's log says the server grants it the roster
# (XEP-0356); MUX's name and secret do not open the gateway's listener.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
IMAGE=${IMAGE:?IMAGE=<the image of the server>}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
MUX_IMAGE=${MUX_IMAGE:-dev.another.im/another-im/mux:0.3}
TACKYGRAM_IMAGE=${TACKYGRAM_IMAGE:-dev.another.im/another-im/tackygram:latest}
export PODMAN_COMPOSE_WARNING_LOGS=false
export COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME:-anotherim-parts-test}
DOMAIN=parts.test IP=127.0.0.1
state=$root/state/$DOMAIN
cd "$root"
compose() { COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):tests/compose.parts.yaml:$(tests/noports.sh "$state") $COMPOSE --env-file "$state/compose.env" "$@"; }
# a service's log, read whole before it is searched
logged() { local l; l=$(compose logs --no-log-prefix "$1" 2>&1) && grep -- "$2" <<<"$l" >/dev/null; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || "$ENGINE" unshare rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN, project $COMPOSE_PROJECT_NAME"; return; fi
    [ ! -f "$state/compose.env" ] || compose down -v >/dev/null 2>&1 || true
    wipe
}
on_exit cleanup

[ ! -f "$state/compose.env" ] || compose down -v >/dev/null 2>&1 || true
wipe
out=$(make --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP TACKYGRAM=1 TG_API_ID=1 TG_API_HASH=x MUX=1 POW_DIFFICULTY=1 \
    IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" MUX_IMAGE="$MUX_IMAGE" TACKYGRAM_IMAGE="$TACKYGRAM_IMAGE" 2>&1)
sed 's/^/      /' <<<"$out"
make --no-print-directory -s certs-selfsigned DOMAIN=$DOMAIN
check "make env with both: both parts' compose files, in their order" \
    grep -qx 'COMPOSE_FILE=compose.yaml:compose.postgres.yaml:compose.tackygram.yaml:compose.mux.yaml' "$state/compose.env"
tg=$(sed -n 's/^COMPONENT_SECRET=//p' "$state/tackygram/env") mux=$(sed -n 's/^COMPONENT_SECRET=//p' "$state/mux/env")
check "each has a secret of its own" eval '[ -n "$tg" ] && [ -n "$mux" ] && [ "$tg" != "$mux" ]'
show=$(make --no-print-directory -s show DOMAIN=$DOMAIN)
check "make show names both" grep -q 'TACKYGRAM=1 MUX=1' <<<"$show"

compose up -d >/dev/null 2>&1
ready() { compose exec -T ejabberd ejabberdctl status >/dev/null 2>&1; }
wait_for 180 ready || { echo "ejabberd did not start"; compose logs --tail 30 ejabberd; exit 1; }
check "ejabberd is up" ready
wait_for 60 logged apushd 'msg=connected' || true
check "apushd is connected" logged apushd 'msg=connected'
wait_for 90 logged mux "connected as mux.$DOMAIN" || true
check "the group rooms are connected as mux.$DOMAIN" logged mux "connected as mux.$DOMAIN"
wait_for 90 logged tackygram "connected as telegram.$DOMAIN" || true
check "the Telegram gateway is connected as telegram.$DOMAIN" logged tackygram "connected as telegram.$DOMAIN"
wait_for 30 logged tackygram 'the server grants the roster' || true
check "and is granted the roster (XEP-0356)" logged tackygram 'the server grants the roster'
net="container:$(compose ps -q ejabberd)"
out=$(xmpp_client "$net" component localhost 5350 "mux.$DOMAIN" "$mux" 2>&1 || true)
check "MUX's name and secret do not open the gateway's listener" eval 'grep -q "handshake: refused" <<<"$out" && ! grep -q "handshake: ok" <<<"$out"'
[ $fail = 0 ] || { compose ps; compose logs --tail 20 mux tackygram; }

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
