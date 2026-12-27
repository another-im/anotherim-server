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
# for resumption when its 60 seconds (mod_stream_mgmt's ack_timeout, its
# default, which ejabberd.yml keeps on purpose: 15 s cut sessions on a
# congested uplink) are up, and offline when the 30 seconds of resumption
# are: 120 + 60 + 30 = 210 s after its presence. About four
# minutes. Exit status 0 when every check holds; KEEP=1 leaves the
# container behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
DOMAIN=ping.test
IP=192.0.2.7
NAME=anotherim-server-ping-test-$$
state=$root/state/$DOMAIN
work=$(mktemp -d)
IDLE=235    # seconds each client idles: past the mute ones' end, short of a second ping

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME $NAME-pg"; else
        "$ENGINE" rm -fv "$NAME-answer" "$NAME-mute" "$NAME-mute-sm" >/dev/null 2>&1 || true
        "$ENGINE" rm -fv "$NAME" >/dev/null 2>&1 || true
        "$ENGINE" rm -fv "$NAME-pg" >/dev/null 2>&1 || true
    fi
    rm -rf "$work"
}
on_exit cleanup

within() {  # within LOW VALUE HIGH
    [ -n "$2" ] && [ "$1" -le "$2" ] && [ "$2" -le "$3" ]
}

make_env
certs
start_server
for u in answer mute mutesm; do
    ctl register $u "$DOMAIN" secret-$u >/dev/null
done

client() {  # client NAME ARGS...: in the background, its output in $work/NAME
    local n=$1; shift
    xmpp_client --name "$NAME-$n" "container:$NAME" "$@" >"$work/$n" 2>&1 &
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
    users=$(ctl connected_users 2>/dev/null || true)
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
users=$(ctl connected_users 2>/dev/null || true)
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
# ejabberd's file, not the console: the console handler drops a line now
# and then (seen: the mute client's ping_timeout close, 1 of 79 info lines)
log=$("$ENGINE" exec "$NAME" cat /opt/ejabberd/logs/ejabberd.log 2>&1)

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
# 210 s (120 + 60 + 30), less the 2 s of polling and a little early timer
# down to 200, up to 225 (the loop watches until IDLE - 5 = 230)
check "offline two minutes, the 60 and the 30 seconds after its presence" within 200 "$t_mutesm" 225
hooks_whole "$ENGINE" exec "$NAME"
exit "$fail"
