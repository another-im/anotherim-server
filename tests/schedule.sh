#!/usr/bin/env bash
# Scheduled messages end to end (mod_schedule, urn:tacky:schedule:0): the
# image with its own configuration and the environment `make env` writes,
# real clients over SASL2.
#
#   tests/schedule.sh [IMAGE]    `make test-schedule`; IMAGE defaults to the Makefile's
#
# Checked: the domain advertises the feature and its limits; ann schedules
# messages to bob (who is offline), lists them, changes one's time and
# text, cancels one and sends one now; a message for telegram.<domain> is
# redirected there (the configuration's @DOMAIN@ reached pass_through), one
# a year and more ahead is refused too-far; every change reaches her as a
# <changed/> headline; each release reaches her resource as a sent carbon
# from her bare JID, silent where it was submitted so, and lands in her
# archive; one to an account that does not exist comes back failed with
# the server's error and stays listed; bob, logging in, gets the released
# ones (and not the cancelled one) from ann's bare JID, catching up from
# his archive. Then a message due
# while the server is stopped goes out when it starts again. In rooms: a
# message to a room ann is a MUC/Sub subscriber of is released into it (its
# archive, her device's MucSub event), one to a room she is not subscribed
# to is refused not-allowed at once. Exit status 0
# when every check holds; KEEP=1 leaves the container behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
DOMAIN=schedule.test
IP=192.0.2.7
NAME=anotherim-server-schedule-test-$$
state=$root/state/$DOMAIN
fail=0

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: container $NAME"; else
        "$ENGINE" rm -f "$NAME" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

check() {   # check DESCRIPTION COMMAND...
    if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}
has() {     # has LINE: the client's output holds it
    grep -qxF "$1" <<<"$out"
}
lacks() {
    ! grep -qF "$1" <<<"$out"
}

make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP POW_DIFFICULTY=1 \
    REGISTRATION_TIMEOUT=infinity >/dev/null
if [ ! -f "$state/certs/server.pem" ]; then
    make -C "$root" --no-print-directory certs-selfsigned DOMAIN=$DOMAIN >/dev/null
fi
"$ENGINE" run -d --name "$NAME" --env-file "$state/settings.env" --env-file "$state/secrets.env" \
    -v "$state/certs:/opt/ejabberd/conf/certs:ro,z" "$IMAGE" >/dev/null
started() {
    for _ in $(seq 60); do
        "$ENGINE" exec "$NAME" ejabberdctl status >/dev/null 2>&1 && return 0
        sleep 1
    done
    echo "the server did not start"; "$ENGINE" logs "$NAME" | tail -20; exit 1
}
started
"$ENGINE" exec "$NAME" ejabberdctl register ann "$DOMAIN" secret-ann >/dev/null
"$ENGINE" exec "$NAME" ejabberdctl register bob "$DOMAIN" secret-bob >/dev/null

client() {
    "$ENGINE" run --rm --network "container:$NAME" -v "$here/xmpp-client.py:/c.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /c.py "$@"
}

out=$(client schedule localhost 5223 "ann@$DOMAIN" secret-ann \
    disco \
    "submit:soon:bob@$DOMAIN:15:good morning" \
    "submit:quiet:bob@$DOMAIN:16:shh:silent" \
    "submit:edit:bob@$DOMAIN:3600:edit me" \
    "submit:gone:bob@$DOMAIN:3601:never" \
    "submit:now:bob@$DOMAIN:3602:send me now" \
    "submit:tg:123@telegram.$DOMAIN:60:hi" \
    "submit:far:bob@$DOMAIN:40000000:next year" \
    "list:bob@$DOMAIN" \
    "replace:edit:17:edited" \
    "cancel:gone" \
    "release:now" \
    "submit:nobody:nobody@$DOMAIN:0:anyone?" \
    wait:22 \
    list \
    "mam:bob@$DOMAIN" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "the domain is a scheduler, with Telegram's limits" \
    has "disco: yes max-horizon=31536000 max-per-chat=100 max-total=500 max-bytes=262144"
check "ann schedules six messages, five to bob" \
    [ "$(grep -c '^submit [a-z]*: result$' <<<"$out")" = 6 ]
check "one for telegram.$DOMAIN is redirected to the gateway" has "submit tg: error redirect"
check "one a year and more ahead is too far" has "submit far: error not-acceptable too-far"
check "bob's chat lists the five, at in order, from ann's bare JID" \
    [ "$(sed -n '/^list: 5$/,/^replace/p' <<<"$out" | grep -o '^item [a-z]* .*silent=[a-z]* body=[^=]* from=.*' | awk '{print $2, $NF}' | tr '\n' ' ')" \
      = "soon from=ann@$DOMAIN quiet from=ann@$DOMAIN edit from=ann@$DOMAIN gone from=ann@$DOMAIN now from=ann@$DOMAIN " ]
check "the silent one is listed silent" grep -q "^item quiet .* silent=true " <<<"$out"
check "a change, a cancel and a send now are answered" \
    [ "$(grep -E '^(replace|cancel|release) ' <<<"$out" | tr '\n' ,)" = "replace edit: result,cancel gone: result,release now: result," ]
for what in "added soon" "added quiet" "changed edit" "cancelled gone" "released now" "released soon" "released quiet" "released edit"; do
    check "told: $what" has "changed $what"
done
check "each release reaches her as a sent carbon from her bare JID" \
    [ "$(grep -c "^carbon bob@$DOMAIN .* from=ann@$DOMAIN\$" <<<"$out")" = 4 ]
check "the silent one's carbon keeps its marker" has "carbon bob@$DOMAIN shh silent from=ann@$DOMAIN"
check "the edited text went, not the first" has "carbon bob@$DOMAIN edited from=ann@$DOMAIN"
check "a release to no account fails with the server's error" has "changed failed nobody service-unavailable"
check "and stays listed as failed, the rest gone" \
    [ "$(sed -n '/^changed/,$p' <<<"$out" | grep -A1 '^list: ' | tr '\n' ' ')" \
      = "list: 1 item nobody to=nobody@$DOMAIN status=failed error=service-unavailable silent=false " ]
check "her archive keeps the four" \
    [ "$(sed -n 's/^mam: //p' <<<"$out" | tr '|' '\n' | sort | tr '\n' ,)" = "edited,good morning,send me now,shh silent," ]

out=$(client recv localhost 5223 "bob@$DOMAIN" secret-bob 3 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "bob gets the four from ann's bare JID" \
    [ "$(grep -c "^archived ann@$DOMAIN " <<<"$out")" = 4 ]
check "the silent one silent" has "archived ann@$DOMAIN shh silent"
check "and not the cancelled one" lacks "never"

# Rooms: ann is a MUC/Sub subscriber of one room and not of another.
out=$(client room localhost 5223 "ann@$DOMAIN" secret-ann "room@conference.$DOMAIN" ann 2>&1 || true)
out+=$'\n'$(client room localhost 5223 "bob@$DOMAIN" secret-bob "other@conference.$DOMAIN" bob 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "ann subscribes to a room, bob makes another" [ "$(grep -c '^subscribed$' <<<"$out")" = 2 ]
out=$(client schedule localhost 5223 "ann@$DOMAIN" secret-ann \
    "roomsubmit:hello:room@conference.$DOMAIN:0:hello room" \
    "roomsubmit:theirs:other@conference.$DOMAIN:3600:not my room" \
    wait:3 \
    "roommam:room@conference.$DOMAIN" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "a room ann is subscribed to takes her scheduled message" has "roomsubmit hello: result"
check "one she is not subscribed to refuses it at once" has "roomsubmit theirs: error not-allowed"
check "it is released into the room" has "changed released hello"
check "her device sees it as the room's MucSub event" has "mucsub room@conference.$DOMAIN hello room"
check "the room's archive keeps it" grep -q "^roommam: .*hello room" <<<"$out"
check "nothing failed" lacks "changed failed hello"

# Due while the server is down: sent when it is back.
out=$(client schedule localhost 5223 "ann@$DOMAIN" secret-ann "submit:boot:bob@$DOMAIN:12:after the restart" 2>&1 || true)
echo "$out" | sed 's/^/      /'
# ejabberdctl stop, not the engine's: a SIGTERM to the container ends
# ejabberd without closing its Mnesia and dets files (the image's
# entrypoint; seen as "not properly closed" at the next start), and the
# item just written can be lost with them.
"$ENGINE" exec "$NAME" ejabberdctl stop >/dev/null 2>&1 || true
"$ENGINE" wait "$NAME" >/dev/null 2>&1 || true
sleep 15
"$ENGINE" start "$NAME" >/dev/null
started
sleep 2
out=$(client recv localhost 5223 "bob@$DOMAIN" secret-bob 3 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "a message due while the server was stopped goes when it starts" \
    has "archived ann@$DOMAIN after the restart"
out=$(client schedule localhost 5223 "ann@$DOMAIN" secret-ann list "mam:bob@$DOMAIN" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "and is in her archive, the failed one still listed" \
    [ "$(grep -E '^list:|^mam: .*after the restart$' <<<"$out" | tr '\n' ,)" = "list: 1,$(grep '^mam:' <<<"$out")," ]
exit "$fail"
