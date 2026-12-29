#!/usr/bin/env bash
# Following a room (ejabberd's MUC/Sub, urn:xmpp:mucsub:0): one script and one
# set of answers for the three servers.
#
#   tests/follow.sh [ejabberd|prosody|openfire]     `make test-follow [SERVER=openfire]`
#
# IMAGE and APUSHD_IMAGE are the images. Checked, by tests/follow/client.py:
# the feature, subscribing, the lists, the lines and the room's archive id on
# them, a line from outside, a device in the room, one nick for one; what ends
# it: a password, members only, a ban, a kick, the owner, oneself, the room's
# end; and over a restart: it is followed still, and what was said to somebody
# signed out is in her archive, once; whom a room's archive tells who wrote a
# line. No error in the log. The pushes are
# tests/push.sh's and tests/openfire-push.sh's. KEEP=1 leaves the project.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-${SERVER:-ejabberd}}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
case $SERVER in ejabberd | prosody | openfire) ;; *) echo "tests/follow.sh: ejabberd, prosody or openfire, not $SERVER"; exit 2 ;; esac
IMAGE=${IMAGE:?IMAGE=<the $SERVER image>}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:0.6-rc4}
project anotherim-follow-test-$SERVER
project_free
DOMAIN=follow-$SERVER.test
state=$root/state/$DOMAIN
cd "$root"
mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: COMPOSE_PROJECT_NAME=$COMPOSE_PROJECT_NAME COMPOSE_FILE=$COMPOSE_FILE $COMPOSE --env-file $state/compose.env down -v"; return; fi
    [ ! -f "$state/rig.yaml" ] || compose down -v >/dev/null 2>&1 || true
    wipe
}
on_exit cleanup
wipe
mk env IP=192.0.2.93 SERVER=$SERVER IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" >/dev/null 2>&1
{ echo "services:"
  echo "  $SERVER: {ports: !reset [], cpus: 1.2, mem_limit: 1500m, logging: {driver: $RIG_LOG}, networks: {default: {aliases: [$DOMAIN]}}}"
  [ "$SERVER" = ejabberd ] || echo "  turn: {ports: !reset []}"
  echo "  postgres: {cpus: 0.4, command: [postgres, -c, fsync=off, -c, synchronous_commit=off]}"
  echo "networks:"
  echo "  default: {internal: true}"; } > "$state/rig.yaml"
export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$state/rig.yaml
mk certs-selfsigned >/dev/null
up() { grep -qi 'is running' <<<"$(mk status 2>&1)"; }
mk up >"$state/up.log" 2>&1 || { tail -20 "$state/up.log"; exit 1; }
wait_for 240 up || { compose logs --tail 40 $SERVER; exit 1; }
for u in owner ann bob carol; do
    case $SERVER in
        ejabberd) compose exec -T ejabberd ejabberdctl register $u $DOMAIN secret-$u ;;
        prosody) compose exec -T prosody prosodyctl register $u $DOMAIN secret-$u ;;
        openfire) compose exec -T openfire openfirectl register $u secret-$u ;;
    esac >/dev/null 2>&1 || { echo "FAIL  $u is not registered"; exit 1; }
done
part() {  # part TITLE COMMAND: its lines are the checks
    local rc=0
    echo "--- $1"
    "$ENGINE" run --rm --cpus 0.5 --network "container:$(compose ps -q $SERVER)" -v "$here/xmpp-client.py:/c.py:ro,z" \
        -v "$here/follow/client.py:/p.py:ro,z" "$PYTHON_IMAGE" python3 /p.py "$2" $SERVER $DOMAIN 2>&1 || rc=$?
    [ $rc = 0 ] || { [ $rc = 1 ] || echo "FAIL  $1: the client ended with $rc"; fail=1; }
}
part "following" rooms
compose restart $SERVER >/dev/null 2>&1
wait_for 240 up || { compose logs --tail 40 $SERVER; exit 1; }
part "after a restart" after
part "who wrote it" addresses
out=$(compose logs --no-log-prefix $SERVER 2>&1 | grep -iE 'mucsub|muc_sub|offline_archived|traceback|crash' | grep -iE 'error|exception|traceback|crash' | head -5 || true)
check "no error of it in the log${out:+ ($out)}" [ -z "$out" ]
exit $fail
