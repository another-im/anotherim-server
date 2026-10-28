#!/usr/bin/env bash
# Server pings (mod_ping) end to end: the image with its own configuration
# and the environment `make env` writes, real clients over SASL2.
#
#   tests/ping.sh [IMAGE]        `make test-ping`; IMAGE defaults to the Makefile's
#
# Three clients log in, send their presence and idle: one answers the
# server's pings, two stop reading and hold their connections open, as a
# connection whose other end is gone does, one of them with stream
# management and resumption (30 seconds, asked for in Bind 2). Checked: the
# server pings the first two minutes after its presence and keeps it; the
# mute client without stream management is offline two minutes and the
# ping's 32 seconds after its presence; the mute one with it, asked for an
# acknowledgement (<r/>) in place of the ping, is still listed then, held
# for resumption when its 15 seconds (mod_stream_mgmt's ack_timeout) are
# up, and offline when the 30 seconds of resumption are. About four
# minutes. Exit status 0 when every check holds; KEEP=1 leaves the
# container behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
DOMAIN=ping.test
IP=192.0.2.7
NAME=anotherim-server-ping-test-$$
state=$root/state/$DOMAIN
work=$(mktemp -d)
fail=0
IDLE=235    # seconds each client idles: past the mute ones' end, short of a second ping

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: container $NAME"; else
        "$ENGINE" rm -f "$NAME-answer" "$NAME-mute" "$NAME-mute-sm" >/dev/null 2>&1 || true
        "$ENGINE" rm -f "$NAME" >/dev/null 2>&1 || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

check() {   # check DESCRIPTION COMMAND...
    if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}
within() {  # within LOW VALUE HIGH
    [ -n "$2" ] && [ "$1" -le "$2" ] && [ "$2" -le "$3" ]
}

make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP POW_DIFFICULTY=1 \
    REGISTRATION_TIMEOUT=infinity >/dev/null
if [ ! -f "$state/certs/server.pem" ]; then
    make -C "$root" --no-print-directory certs-selfsigned DOMAIN=$DOMAIN >/dev/null
fi
"$ENGINE" run -d --name "$NAME" --env-file "$state/settings.env" --env-file "$state/secrets.env" \
    -v "$state/certs:/opt/ejabberd/conf/certs:ro,z" "$IMAGE" >/dev/null
for _ in $(seq 60); do
    "$ENGINE" exec "$NAME" ejabberdctl status >/dev/null 2>&1 && break
    sleep 1
done
"$ENGINE" exec "$NAME" ejabberdctl status >/dev/null || { echo "the server did not start"; "$ENGINE" logs "$NAME" | tail -20; exit 1; }
for u in answer mute mutesm; do
    "$ENGINE" exec "$NAME" ejabberdctl register $u "$DOMAIN" secret-$u >/dev/null
done

client() {  # client NAME ARGS...: in the background, its output in $work/NAME
    local n=$1; shift
    "$ENGINE" run --rm --name "$NAME-$n" --network "container:$NAME" -v "$here/xmpp-client.py:/c.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /c.py "$@" >"$work/$n" 2>&1 &
}
client answer idle localhost 5223 "answer@$DOMAIN" secret-answer answer $IDLE
client mute idle localhost 5223 "mute@$DOMAIN" secret-mute mute $IDLE
client mute-sm idle localhost 5223 "mutesm@$DOMAIN" secret-mutesm mute-sm $IDLE

# Who is connected, every two seconds: the first time each is missing.
declare -A gone=()
listed_mutesm_at_mute_gone=""
start=$(date +%s)
while [ $(( $(date +%s) - start )) -lt $((IDLE - 5)) ]; do
    now=$(date +%s)
    users=$("$ENGINE" exec "$NAME" ejabberdctl connected_users 2>/dev/null || true)
    for u in answer mute mutesm; do
        if [ -z "${gone[$u]:-}" ] && grep -q "^$u@$DOMAIN/" <<<"$users"; then
            gone[$u]=0    # seen: from now on its absence counts
        elif [ "${gone[$u]:-}" = 0 ] && ! grep -q "^$u@$DOMAIN/" <<<"$users"; then
            gone[$u]=$now
            [ $u = mute ] && listed_mutesm_at_mute_gone=$(grep -c "^mutesm@$DOMAIN/" <<<"$users" || true)
        fi
    done
    sleep 2
done
users=$("$ENGINE" exec "$NAME" ejabberdctl connected_users 2>/dev/null || true)
wait
for n in answer mute mute-sm; do sed "s/^/      $n: /" "$work/$n"; done

present() { sed -n 's/^present //p' "$work/$1"; }
after() {   # after USER CLIENT: seconds from the client's presence to the user's absence
    local g=${gone[$1]:-} p
    p=$(present "$2")
    if [ -n "$g" ] && [ "$g" != 0 ] && [ -n "$p" ]; then echo $((g - p)); fi
}
t_mute=$(after mute mute)
t_mutesm=$(after mutesm mute-sm)
echo "      mute offline after ${t_mute:-?} s, mutesm after ${t_mutesm:-?} s"
log=$("$ENGINE" logs "$NAME" 2>&1)

pinged=$(sed -n 's/^pinged //p' "$work/answer" | head -1)
p=$(present answer)
t_ping=$([ -n "$pinged" ] && [ -n "$p" ] && echo $((pinged - p)) || true)
check "the answering client is pinged two minutes after its presence" within 115 "$t_ping" 130
check "and stays online" grep -q "^answer@$DOMAIN/" <<<"$users"
check "the mute client is offline after two minutes and the ping's 32 seconds" within 145 "$t_mute" 170
check "its connection was closed for the ping's timeout" grep -q "Closing c2s session for mute@$DOMAIN/.*[Pp]ing" <<<"$log"
check "the mute client with stream management enabled resumption" grep -qx "sm: enabled max=30" "$work/mute-sm"
check "still listed when the one without stream management was gone" [ "${listed_mutesm_at_mute_gone:-0}" -ge 1 ]
check "held for resumption when its acknowledgement did not come" \
    grep -q "Closing c2s connection for mutesm@$DOMAIN/.*Timed out waiting for stream acknowledgement; waiting 30 seconds for stream resumption" <<<"$log"
check "offline two minutes, the 15 and the 30 seconds after its presence" within 160 "$t_mutesm" 180
exit "$fail"
