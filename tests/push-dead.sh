#!/usr/bin/env bash
# Pushes to a phone whose connection went quiet without a goodbye, on the
# compose deployment (as tests/push.sh: ejabberd with mod_apush, apushd
# with its demo module): how long after a message its push comes.
#
#   tests/push-dead.sh      `make test-push-dead`; IMAGE and APUSHD_IMAGE are the images to run
#
# Android stops a backgrounded app's network or freezes the app: its socket
# says nothing more, and the server sees an open connection that does not
# answer. Phones enable push to apushd (sealed, the demo module); all but
# one go quiet that way (tests/xmpp-client.py phone: no more reading or
# writing), then bob writes to each:
#
#   healthy stream management, answering: its message is acknowledged at
#           once and never pushed
#   sm      stream management with resumption; a message 5 s after it went
#           quiet: pushed when not acknowledged within mod_apush's
#           unacked_message (5 s), the session still online
#   csi     the same after XEP-0352 <inactive/>; pushed once, not again
#           when its session is held for resumption later
#   idle    as sm, the message 190 s after it went quiet: mod_ping's <r/>
#           and ack_timeout held the session by then, so pushed at once
#   nosm    no stream management; a message 5 s after it went quiet, one
#           190 s after: the first goes into the dead socket and is never
#           pushed while mod_ping has not ended the session, the second, to
#           a session ended, is at once
#   split   its registration made by a session that has ended (it enabled
#           push and logged out), the phone's own session never enabling
#           push (an app's second, locked tier): pushed at once (mod_push's
#           archive hook: no online session made the registration), once
#
# Then apushd is stopped: bob's message to a push-enabled account that is
# offline must not cost it its registration (ejabberd answers the push to a
# component that is not connected with an error, and mod_push drops a
# registration on such an answer); once apushd is back, the next message is
# pushed. Each push's delay is printed (`timing <case> <seconds>`), and
# checked against the deployment's ejabberd.yml (mod_ping 120/32,
# mod_stream_mgmt ack_timeout 60 by default, mod_apush unacked_message 5). About five
# minutes. Exit status 0 when
# every check holds; KEEP=1 leaves the project running; MEASURE=1 prints
# the timings and checks nothing (for an older image; WAIT=100 then waits
# long enough for its late pushes).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
DOMAIN=pushdead.test
state=$root/state/$DOMAIN
fail=0
LATE=190     # seconds after going quiet of the idle and second nosm message
WAIT=${WAIT:-20}    # seconds waited for their pushes (more for an older configuration)
cd "$root"

check() {   # check DESCRIPTION COMMAND...
    if [ "${MEASURE:-0}" = 1 ]; then echo "--    $1"; return; fi
    if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}
within() {  # within LOW VALUE HIGH
    [ -n "$2" ] && [ "$1" -le "$2" ] && [ "$2" -le "$3" ]
}

make --no-print-directory -s env DOMAIN=$DOMAIN IP=127.0.0.1 POW_DIFFICULTY=1 REGISTRATION_TIMEOUT=infinity \
    IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" >/dev/null 2>&1
[ -f "$state/certs/server.pem" ] || make --no-print-directory -s certs-selfsigned DOMAIN=$DOMAIN >/dev/null
python3 - "$state/apushd/settings.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["pushModules"]["demo"] = {"type": "demo"}
json.dump(s, open(sys.argv[1], "w"), indent=2)
PY
export COMPOSE_FILE=compose.yaml:tests/compose.push.yaml
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
work=$(mktemp -d)
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then
        echo "kept: COMPOSE_FILE=$COMPOSE_FILE $COMPOSE --env-file $state/compose.env down -v"
    else
        for c in healthy sm csi idle nosm split; do "$ENGINE" rm -f "pushdead-$$-$c" >/dev/null 2>&1 || true; done
        compose down -v >/dev/null 2>&1 || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

compose up -d >/dev/null 2>&1
for _ in $(seq 60); do
    compose exec -T ejabberd ejabberdctl status >/dev/null 2>&1 && break
    sleep 1
done
compose exec -T ejabberd ejabberdctl status >/dev/null || { echo "the server did not start"; compose logs --tail 20 ejabberd; exit 1; }
for u in healthy sm csi idle nosm split off bob; do
    compose exec -T ejabberd ejabberdctl register "$u" "$DOMAIN" "secret-$u" >/dev/null
done
connected() { compose logs apushd 2>&1 | grep -c 'msg=connected' || true; }
for _ in $(seq 30); do [ "$(connected)" -ge 1 ] && break; sleep 1; done
echo "      the configuration:"
compose exec -T ejabberd sh -c "grep -A5 -E '^  mod_(ping|stream_mgmt):' conf/ejabberd.yml" \
    | grep -E '^  mod_ping|^  mod_stream_mgmt|^    (send_pings|ping_interval|ping_ack_timeout|ack_timeout|resume_timeout):' | sed 's/^/        /'

erl() {
    compose exec -T ejabberd sh -c 'cd /opt/ejabberd-26.09/bin && e=$(find .. -path "*/bin/erl" -type f | head -1) &&
        b=$(find ../releases -name start_clean.boot | head -1) &&
        "$e" -boot "${b%.boot}" -boot_var RELEASE_LIB ../lib -noshell -pa ../lib/*/ebin -eval "$0"' "$1"
}
read -r pub priv < <(erl '{P, S} = crypto:generate_key(ecdh, x25519),
    io:format("~s ~s~n", [base64:encode(P), base64:encode(S)]), halt().')
ejabberd_ctr=$(compose ps -q ejabberd 2>/dev/null)
client() {
    "$ENGINE" run --rm --network "container:$ejabberd_ctr" -v "$here/xmpp-client.py:/c.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /c.py "$@"
}
send() {    # send TO BODY: bob writes; prints the time (s, two decimals) the message left
    client send localhost 5223 "bob@$DOMAIN" secret-bob "$1@$DOMAIN" "$2" >/dev/null
    # xmpp-client.py's send waits a second after writing
    awk -v t="$(date +%s.%N)" 'BEGIN {printf "%.2f\n", t - 1}'
}
# The pushes apushd's demo module logged: "<unix time> <account>" each,
# the summary opened with the phones' key (all share it).
pushes() {
    compose logs --no-log-prefix apushd 2>&1 |
        sed -n 's/^time=\([^ ]*\) .*msg="demo push envelope" apushEncrypted="\{0,1\}\([A-Za-z0-9+/=]*\)"\{0,1\}$/\1 \2/p' >"$work/env"
    local list
    list=$(awk '{printf "%s<<\"%s\">>", (NR > 1 ? "," : ""), $2}' "$work/env")
    [ -n "$list" ] || return 0
    paste -d' ' <(cut -d' ' -f1 "$work/env" | while read -r t; do date -d "$t" +%s.%N; done) \
        <(erl "Key = base64:decode(<<\"$priv\">>),
        [begin <<1, Eph:32/binary, N:12/binary, T:16/binary, C/binary>> = base64:decode(E),
            Sec = crypto:compute_key(ecdh, Eph, Key, x25519),
            Prk = crypto:mac(hmac, sha256, <<0:256>>, Sec),
            <<K:32/binary, _/binary>> = crypto:mac(hmac, sha256, Prk, <<\"apush-v2\", 1>>),
            J = crypto:crypto_one_time_aead(aes_256_gcm, K, N, C, <<\"apush-v2\">>, T, false),
            {match, [A]} = re:run(J, <<\"\\\"account\\\":\\\"([^\\\"@]*)@\">>, [{capture, all_but_first, binary}]),
            io:format(\"~s~n\", [A]) end || E <- [$list]], halt()." 2>/dev/null)
}
first_after() {     # first_after USER TIME: seconds from TIME to USER's first push after it, or nothing
    awk -v u="$1" -v t="$2" '$2 == u && $1 >= t - 0.5 {d = $1 - t; printf "%.0f\n", (d < 0 ? 0 : d); exit}' "$work/pushes"
}

client push localhost 5223 "split@$DOMAIN" secret-split "bob@$DOMAIN" Bob "push.$DOMAIN" tok-split \
    pushModule=demo "apushEncryptionPublicKey=$pub" >/dev/null 2>&1
for c in healthy sm csi idle nosm split; do
    mode=$c; [ $c = idle ] && mode=sm; [ $c = split ] && mode=noenable
    "$ENGINE" run --rm --name "pushdead-$$-$c" --network "container:$ejabberd_ctr" -v "$here/xmpp-client.py:/c.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /c.py phone localhost 5223 "$c@$DOMAIN" "secret-$c" "push.$DOMAIN" "tok-$c" $mode \
        $((LATE + WAIT + 60)) pushModule=demo "apushEncryptionPublicKey=$pub" >"$work/phone-$c" 2>&1 &
done
quiet=""
for _ in $(seq 60); do
    n=$(cat "$work"/phone-* 2>/dev/null | grep -c '^mute ' || true)
    [ "$n" = 6 ] && break
    sleep 1
done
for c in healthy sm csi idle nosm split; do sed "s/^/      $c: /" "$work/phone-$c"; done
quiet=$(cat "$work"/phone-* | sed -n 's/^mute //p' | sort -n | tail -1)
check "six phones logged in, five enabled push" [ "$(cat "$work"/phone-* | grep -c '^push: result')" = 6 ]

sleep $((quiet + 5 - $(date +%s) > 0 ? quiet + 5 - $(date +%s) : 0))
t_healthy=$(send healthy "hello healthy")
t_sm=$(send sm "hello sm")
t_csi=$(send csi "hello csi")
t_nosm1=$(send nosm "hello nosm")
t_split=$(send split "hello split")
sleep $((quiet + LATE - $(date +%s) > 0 ? quiet + LATE - $(date +%s) : 0))
t_idle=$(send idle "hello idle")
t_nosm2=$(send nosm "hello again nosm")
sleep "$WAIT"

# apushd away: a push to a component not connected must not drop the
# registration, and the next push after it is back must arrive.
client push localhost 5223 "off@$DOMAIN" secret-off "bob@$DOMAIN" Bob "push.$DOMAIN" tok-off \
    pushModule=demo "apushEncryptionPublicKey=$pub" >/dev/null 2>&1
compose stop apushd >/dev/null 2>&1
before=$(connected)
send off "while apushd is away" >/dev/null
sleep 3
compose start apushd >/dev/null 2>&1
for _ in $(seq 30); do [ "$(connected)" -gt "$before" ] && break; sleep 1; done
compose logs apushd 2>&1 | grep -c 'msg=connected' >/dev/null
sleep 2
t_off=$(send off "apushd is back")
sleep 5
pushes >"$work/pushes"
log=$(compose logs ejabberd 2>&1)

timing() { echo "timing $1 ${2:-none}"; }
p_healthy=$(first_after healthy "$t_healthy"); timing healthy "$p_healthy"
p_sm=$(first_after sm "$t_sm"); timing sm "$p_sm"
p_csi=$(first_after csi "$t_csi"); timing csi "$p_csi"
p_idle=$(first_after idle "$t_idle"); timing idle "$p_idle"
p_nosm1=$(awk -v u=nosm -v a="$t_nosm1" -v b="$t_nosm2" '$2 == u && $1 >= a - 0.5 && $1 < b - 0.5 {print; exit}' "$work/pushes")
timing nosm-first "$([ -n "$p_nosm1" ] && echo pushed || echo never)"
p_nosm2=$(first_after nosm "$t_nosm2"); timing nosm-second "$p_nosm2"
p_off=$(first_after off "$t_off"); timing off-back "$p_off"
p_split=$(first_after split "$t_split"); timing split "$p_split"
echo "      split pushes: $(grep -c ' split$' "$work/pushes" || true)"
grep -E "Closing c2s (connection|session) for (healthy|sm|csi|idle|nosm|split)@|disabling push" <<<"$log" | sed 's/^/      /' || true

check "healthy: the message was delivered" grep -q '^message ' "$work/phone-healthy"
check "healthy: acknowledged, never pushed" [ -z "$p_healthy" ]
check "sm: pushed when not acknowledged within 5 s" within 4 "${p_sm:-}" 8
check "csi: the same" within 4 "${p_csi:-}" 8
check "and once: not again when its session is held ($(grep -c ' csi$' "$work/pushes"))" [ "$(grep -c ' csi$' "$work/pushes")" = 1 ]
check "idle: held by then (mod_ping's <r/> and ack_timeout), pushed at once" within 0 "${p_idle:-}" 2
check "nosm: the message into the dead socket is not pushed" [ -z "$p_nosm1" ]
check "nosm: the session ended by mod_ping, the next message is pushed at once" within 0 "${p_nosm2:-}" 2
check "split: a session that did not enable push, its account's registration pushed at once" within 0 "${p_split:-}" 2
check "and once ($(grep -c ' split$' "$work/pushes"))" [ "$(grep -c ' split$' "$work/pushes")" = 1 ]
check "the push while apushd was away dropped no registration" bash -c '! grep -q "off@'$DOMAIN'.*disabling push" <<<"$0"' "$log"
check "and the next one, apushd back, arrived" within 0 "${p_off:-}" 3
exit "$fail"
