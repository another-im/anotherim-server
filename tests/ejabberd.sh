#!/usr/bin/env bash
# A deployment on ejabberd end to end, as an operator makes it and as an
# ordinary person uses it: make env with the settings given, make
# certs-selfsigned, the deployment's own compose files up, and the stock
# client of the tests (nothing published on the host).
#
#   tests/ejabberd.sh [SETTING...]     the settings are make env's:
#   tests/ejabberd.sh                               the default of make env
#   tests/ejabberd.sh MUX=1                         the group rooms beside the server's own
#   tests/ejabberd.sh ROOMS=mux                     the group rooms in their place
#   tests/ejabberd.sh MUX=1 TACKYGRAM=1             every part that has an image, at once
#   tests/ejabberd.sh FEDERATION=off PUSH_SERVICE=  ...
#
# IMAGE, APUSHD_IMAGE, MUX_IMAGE and TACKYGRAM_IMAGE are the images to run;
# TACKYGRAM=1 is given a made-up TG_API_ID and TG_API_HASH here (the gateway
# connects to the server and to no Telegram). DOMAIN (ejabberd.test) and
# COMPOSE_PROJECT_NAME place the run, so that two stand beside each other;
# RIG_TMP (a directory, e.g. /dev/shm) takes the deployment's stores.
#
# Checked, whatever the settings: the server and apushd up, make show
# naming the choices; four accounts registered in band behind the proof of
# work, a reserved name refused; a login with SASL2, Bind 2 and a FAST
# token; the services in disco as the settings have them; a message each
# way between two people online, its carbon on a second device and the
# archive read there; a message to someone offline delivered and archived;
# a stanza-id live and the same in the archive; an upload put and read
# back; a room made by joining it (or, with ROOMS=mux, by MUX's request),
# spoken in, its archive read by another, a message moderated (the
# server's own rooms); a call offered. Push, to a registration
# of our app's kind at apushd: a message, a room's message to a member who
# is away, a call, each sealed. Then make down and make up: the accounts,
# the archive, the room and the upload still there, and a push for the
# first message after it. With MUX on: connected under its name, a room
# made by a user, spoken in by two, read back; granted no privilege; a
# guest in it. With TACKYGRAM on: connected, granted the roster, answers a
# user, and its listener closed to MUX's secret. Last, the server's log:
# every line at error or above is shown, and counted as a failure unless
# LOG_KNOWN (an extended regular expression) names it.
# KEEP=1 leaves the project running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
IMAGE=${IMAGE:?IMAGE=<the image of the server>: make image builds it, a release names it by its date tag}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
MUX_IMAGE=${MUX_IMAGE:-dev.another.im/another-im/mux:0.4.0-rc2}
TACKYGRAM_IMAGE=${TACKYGRAM_IMAGE:-dev.another.im/another-im/tackygram:latest}
DOMAIN=${DOMAIN:-ejabberd.test} IP=127.0.0.1
project anotherim-ejabberd-test
project_free
state=$root/state/$DOMAIN
settings=("$@")
set_() { case " ${settings[*]:-} " in *" $1 "*) return 0 ;; esac; return 1; }
cd "$root"

mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
ctl() { compose exec -T ejabberd ejabberdctl "$@"; }
client() { xmpp_client "container:$(compose ps -q ejabberd)" "$@"; }
c() { local cmd=$1; shift; client "$cmd" localhost 5223 "$@" 2>&1 || true; }
matches() { grep -q -- "$1" <<<"$out"; }
logged() { local l; l=$(compose logs --no-log-prefix "$1" 2>&1) && grep -- "$2" <<<"$l" >/dev/null; }
show() { sed 's/^/      /' <<<"$out"; }
mem=${RIG_TMP:+$RIG_TMP/$COMPOSE_PROJECT_NAME}
wipe() {
    [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || "$ENGINE" unshare rm -rf "$state"
    [ -z "$mem" ] || [ ! -d "$mem" ] || rm -rf "$mem" 2>/dev/null || "$ENGINE" unshare rm -rf "$mem"
}
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN, project $COMPOSE_PROJECT_NAME"; return; fi
    [ -z "${COMPOSE_FILE:-}" ] || compose down -v >/dev/null 2>&1 || true
    wipe
}
on_exit cleanup
if [ -f "$state/rig.yaml" ]; then   # a run before this one, killed
    COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$state/rig.yaml compose down -v >/dev/null 2>&1 || true
fi
wipe

# --- make env
more=()
! set_ TACKYGRAM=1 || more+=(TG_API_ID=1 TG_API_HASH=x)
out=$(mk env IP=$IP POW_DIFFICULTY=1 REGISTRATION_TIMEOUT=infinity IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" \
    MUX_IMAGE="$MUX_IMAGE" TACKYGRAM_IMAGE="$TACKYGRAM_IMAGE" ${settings[@]+"${settings[@]}"} ${more[@]+"${more[@]}"} 2>&1) || { show; echo "make env failed"; exit 1; }
show
mk certs-selfsigned >/dev/null
rooms=muc; ! grep -qx ROOMS=mux "$state/compose.env" || rooms=mux
mux=; ! grep -q 'compose.mux.yaml' "$state/compose.env" || mux=1
tg=; ! grep -q 'compose.tackygram.yaml' "$state/compose.env" || tg=1
dg=; ! grep -q 'compose.deltagram.yaml' "$state/compose.env" || dg=1
muxname=mux.$DOMAIN; [ $rooms = muc ] || muxname=conference.$DOMAIN
out=$(mk show)
check "make show names the deployment's choices (${settings[*]:-the default})" \
    eval 'matches "ejabberd" && { [ -z "$mux" ] || matches "MUX=1"; } && { [ -z "$tg" ] || matches "TACKYGRAM=1"; }'
# the demo module beside the deployment's own: it logs the envelope
python3 - "$state/apushd/settings.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["pushModules"]["demo"] = {"type": "demo"}
json.dump(s, open(sys.argv[1], "w"), indent=2)
PY
# the rig's additions: nothing published on the host, each service bounded
{ echo "services:"
  echo "  ejabberd: {cpus: 2, mem_limit: 3g, ports: !reset []}"
  echo "  postgres: {cpus: 0.5, mem_limit: 1g}"
  echo "  apushd: {cpus: 0.25, mem_limit: 256m, environment: {APUSHD_LOG: debug}}"
  [ -z "$mux" ] || echo "  mux: {ports: !reset [], cpus: 0.75, mem_limit: 1g}"
  ! grep -q 'compose.web.yaml' "$state/compose.env" || echo "  web: {ports: !reset []}"
  [ -z "$tg" ] || echo "  tackygram: {ports: !reset [], cpus: 0.5, mem_limit: 1g}"
  # RIG_TMP: the stores of this throw-away deployment in a directory there
  # (a memory disk: the databases' commits are what a loaded machine's disk
  # is slowest at); they outlast make down as the volumes they stand for do
  if [ -n "${RIG_TMP:-}" ]; then
      echo "volumes:"
      for v in database postgres ${mux:+mux} ${tg:+tackygram}; do
          mkdir -p "$mem/$v" && chmod 0777 "$mem/$v"
          echo "  $v: {driver: local, driver_opts: {type: none, o: bind, device: $mem/$v}}"
      done
  fi
} > "$state/rig.yaml"
export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$state/rig.yaml

# --- up
ready() { ctl status >/dev/null 2>&1; }
bring_up() {
    out=$(mk up 2>&1) || { show; return 1; }
    wait_for 180 ready
}
bring_up || { echo "the server did not start"; compose logs --tail 30 ejabberd; exit 1; }
check "make up: ejabberd answers" ready
wait_for 60 logged apushd msg=connected || true
check "apushd is connected as push.$DOMAIN" logged apushd msg=connected
if [ -n "$mux" ]; then
    wait_for 120 logged mux "connected as $muxname" || true
    check "the group rooms are connected as $muxname" logged mux "connected as $muxname"
fi
if [ -n "$tg" ]; then
    wait_for 120 logged tackygram "connected as telegram.$DOMAIN" || true
    check "the Telegram gateway is connected as telegram.$DOMAIN" logged tackygram "connected as telegram.$DOMAIN"
    wait_for 30 logged tackygram 'the server grants the roster' || true
    check "and is granted the roster (XEP-0356)" logged tackygram 'the server grants the roster'
fi
if grep -q 'compose.web.yaml' "$state/compose.env"; then
    page() { "$ENGINE" run --rm --network "${COMPOSE_PROJECT_NAME}_web" "$PYTHON_IMAGE" python3 -c "import urllib.request as u; print(u.urlopen('http://web:8080/', timeout=5).read().decode())" 2>/dev/null | grep -i '<html' >/dev/null; }
    check "the web client gives its page" wait_for 60 page
fi
if [ -n "$dg" ]; then
    wait_for 120 logged deltagram "connected as delta.$DOMAIN" || true
    check "the Delta Chat gateway is connected as delta.$DOMAIN" logged deltagram "connected as delta.$DOMAIN"
fi

# --- accounts
out=$(for u in ann bob carol dave; do c register $DOMAIN $u secret-$u; done; c register $DOMAIN postmaster secret-p)
show
check "four accounts register in band behind the proof of work" \
    eval '[ "$(grep -c "^register [a-z]*: result" <<<"$out")" = 4 ]'
check "a reserved name does not" eval '! matches "^register postmaster: result"'
check "invite.sh prints one clean link" invite_line $DOMAIN
out=$(c invitereg $DOMAIN erin secret-erin "$token"; c invitereg $DOMAIN mallory secret-mallory "$token")
show
check "it makes one account" eval 'matches "^register erin: result" && ! matches "^register mallory: result"'
out=$(c login dave@$DOMAIN secret-dave secret-dave2)
show
check "SASL2 and Bind 2, a FAST token given and taken" has "token: given" "token login: bound"
check "a password change ends the old password and the old token" \
    eval 'matches "^the old password: refused" && has "the new password: accepted" && matches "^the token after the change: refused"'
out=$(c services ann@$DOMAIN secret-ann)
show
want="conference.$DOMAIN"; [ -z "$mux" ] || [ $rooms = mux ] || want="$want mux.$DOMAIN"
check "disco names the rooms' service ($want), push and uploads" \
    eval 'for s in $want push.$DOMAIN upload.$DOMAIN; do grep -q "^items: .*\b$s\b" <<<"$out" || exit 1; done'
[ $rooms = muc ] || check "and no mux.$DOMAIN beside conference.$DOMAIN (ROOMS=mux)" eval '! matches "^items: .*mux\.$DOMAIN"'
[ -z "$tg" ] || check "and the Telegram gateway" matches "^items: .*telegram\.$DOMAIN"

# --- messages
out=$(client xchat 5223 ann@$DOMAIN secret-ann bob@$DOMAIN secret-bob localhost localhost localhost 2>&1 || true)
show
check "a message each way between two people online" \
    eval 'matches "^bob (localhost) got alice.s (localhost) message: yes" && [ "$(grep -c "^alice (localhost) got bob.s message: yes" <<<"$out")" = 2 ]'
check "its carbon on her second device" matches "got its carbon: yes"
check "and both in her archive, read from another session" matches "archive with bob through localhost: a2b b2a"
# to someone who has never logged in: a client of the older kind (SASL,
# resource binding, no archive query) is sent it at its presence; ours and
# every client with Bind 2 find it in the archive (ejabberd.yml, mod_offline)
c send bob@$DOMAIN secret-bob carol@$DOMAIN "while you were away" >/dev/null
out=$(c classic carol@$DOMAIN secret-carol 4)
show
check "a message to someone offline is delivered to a client of the older kind at its login" matches '^message bob@.*while you were away'
c send bob@$DOMAIN secret-bob carol@$DOMAIN "and again" >/dev/null
out=$(c recv carol@$DOMAIN secret-carol 3)
show
check "and both are in the archive, where a client with Bind 2 reads them" \
    eval 'matches "^archived bob@.*while you were away" && matches "^archived bob@.*and again"'
out=$(c classic carol@$DOMAIN secret-carol 4)
check "what was read from the archive is not sent a second time" eval '! matches "^message bob@"'
out=$(c stanzaid bob@$DOMAIN secret-bob carol@$DOMAIN secret-carol "one id")
show
check "a message's stanza-id, live and the same in the archive, once" has "live: yes" "archive: once, the same id"
out=$(client upload localhost 5223 ann@$DOMAIN secret-ann upload.$DOMAIN http://localhost:5445 2>&1 || true)
show
check "a file put and read back the same" eval 'matches "^put: 201" && matches "^get through .*: 200 same"'
get=$(sed -n 's/^get \(https.*\)/\1/p' <<<"$out")

# --- rooms
if [ $rooms = muc ]; then
    room=room@conference.$DOMAIN
    c groupchat ann@$DOMAIN secret-ann $room ann "hello room" >/dev/null
    out=$(c mammuc bob@$DOMAIN secret-bob $room bob)
    show
    check "a room made by joining it, spoken in, its archive read by another" matches "^archived room@.*hello room"
    out=$(c moderate ann@$DOMAIN secret-ann bob@$DOMAIN secret-bob mod@conference.$DOMAIN)
    show
    check "a message moderated by the owner, not by its writer, the room told, its text gone from the archive" \
        eval 'has "owner: result" "the room is told: yes" && ! matches "^other: result" && matches "^archive: the text no"'
    echo "      (a tombstone in its place: $(sed -n 's/^archive: .*a tombstone //p' <<<"$out"); ejabberd's own rooms keep none)"
    out=$(client xmuc 5223 three@conference.$DOMAIN ann@$DOMAIN secret-ann localhost bob@$DOMAIN secret-bob localhost carol@$DOMAIN secret-carol localhost 2>&1 || true)
    show
    check "three people in a room see each other and each other's messages" \
        eval '[ "$(grep -c ": yes$" <<<"$out")" -ge 5 ] && ! matches ": no$"'
else
    room=room@conference.$DOMAIN
    out=$(c groupchat ann@$DOMAIN secret-ann newroom@conference.$DOMAIN ann "hello" ; c mammuc bob@$DOMAIN secret-bob newroom@conference.$DOMAIN bob)
    show
    echo "      (ROOMS=mux: a room joined at a new address by a stock client, as above; docs/rooms.md: only our apps make rooms unless MUX's policy allows it)"
    out=$(c muxroom ann@$DOMAIN secret-ann conference.$DOMAIN room)
    check "a room made by MUX's request at conference.$DOMAIN ($out)" matches "^created room@conference"
    c groupchat ann@$DOMAIN secret-ann $room ann "hello room" >/dev/null
    out=$(c mammuc bob@$DOMAIN secret-bob $room bob)
    show
    check "spoken in by a stock client, its archive read by another" matches "^archived room@.*hello room"
fi

# --- push: our app's kind of registration at apushd
PUB=B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw=
pushes() { compose logs --no-log-prefix apushd 2>&1 | grep -c 'msg="demo push"' || true; }
kinds() { compose logs --no-log-prefix apushd 2>&1 | grep 'msg="demo push"' | grep -oE 'kind=[a-z]+ sealed=[a-z]+' | sort | uniq -c | xargs; }
more_than() { [ "$(pushes)" -gt "$1" ]; }
out=$(c push ann@$DOMAIN secret-ann bob@$DOMAIN Bob push.$DOMAIN tok-1 pushModule=demo "apushEncryptionPublicKey=$PUB" apushCalls=also)
show
check "ann enables push at push.$DOMAIN" has enabled
n=$(pushes)
c send bob@$DOMAIN secret-bob ann@$DOMAIN "ring" >/dev/null
check "a message to her locked phone is pushed" wait_for 30 more_than "$n"
if [ $rooms = muc ]; then
    out=$(c room ann@$DOMAIN secret-ann $room ann)
    check "she stays a member of the room while away (MUC/Sub)" has subscribed
    n=$(pushes)
    c groupchat bob@$DOMAIN secret-bob $room bob "ring the room" >/dev/null
    check "a room's message is pushed" wait_for 30 more_than "$n"
fi
n=$(pushes)
c call bob@$DOMAIN secret-bob ann@$DOMAIN >/dev/null
check "a call is pushed" wait_for 30 more_than "$n"
echo "      the pushes so far: $(kinds)"
check "each of them sealed" eval '! compose logs --no-log-prefix apushd 2>&1 | grep "msg=\"demo push\"" | grep -q "sealed=false"'
check "one of them a call" eval 'kinds | grep -q "kind=call sealed=true"'

# --- the parts
if [ -n "$mux" ]; then
    secret=$(sed -n 's/^COMPONENT_SECRET=//p' "$state/mux/env")
    out=$(c muxroom ann@$DOMAIN secret-ann $muxname lounge)
    check "a user makes a room at $muxname ($out)" matches "^created lounge@"
    out=$(c groupchat ann@$DOMAIN secret-ann lounge@$muxname ann "hello mux"; c groupchat bob@$DOMAIN secret-bob lounge@$muxname bob "hello ann"
          c mammuc carol@$DOMAIN secret-carol lounge@$muxname carol)
    show
    check "two speak there with a stock client and a third reads both back" \
        eval 'matches "^archived lounge@.*hello mux" && matches "^archived lounge@.*hello ann"'
    client guest localhost 5223 $DOMAIN ann@$DOMAIN ${room} lounge@$muxname 8 > "$state/guest.log" 2>&1 &
    held=$!
    wait_for 90 grep -q '^ready \|Traceback\|refused' "$state/guest.log" || true
    wait $held 2>/dev/null || true
    out=$(cat "$state/guest.log")
    show
    check "a guest logs in and speaks in a MUX room" matches "^lounge@$muxname message: echoed"
fi
if [ -n "$tg" ]; then
    out=$(c info ann@$DOMAIN secret-ann telegram.$DOMAIN)
    check "the Telegram gateway answers a user ($out)" matches '^info: result'
    if [ -n "$mux" ]; then
        out=$(client component localhost 5350 "$muxname" "$secret" 2>&1 || true)
        check "MUX's name and secret do not open the gateway's listener" eval 'matches "handshake: refused" && ! matches "handshake: ok"'
    fi
fi

# --- down and up
n0=$(pushes)
mk down >/dev/null 2>&1
check "make down, make up" bring_up
out=$(c recv carol@$DOMAIN secret-carol 1; c mammuc bob@$DOMAIN secret-bob $room bob; client fetch "$get" http://localhost:5445 2>&1 || true)
check "the accounts, the archive, the room and the upload are still there" \
    eval 'matches "^archived bob@.*while you were away" && matches "^archived room@.*hello room" && matches "^fetch: 200"'
wait_for 60 logged apushd msg=connected || true
c send bob@$DOMAIN secret-bob ann@$DOMAIN "after the restart" >/dev/null
check "ann's push registration too: the first message after it is pushed" wait_for 40 more_than 0
if [ -n "$mux" ]; then
    wait_for 120 logged mux "connected as $muxname" || true
    out=$(c mammuc carol@$DOMAIN secret-carol lounge@$muxname carol)
    check "the group rooms are back, their room and its history too" matches "^archived lounge@.*hello mux"
fi
if [ -n "$tg" ]; then
    wait_for 120 logged tackygram "connected as telegram.$DOMAIN" || true
    out=$(c info ann@$DOMAIN secret-ann telegram.$DOMAIN)
    check "the Telegram gateway is back and answers ($out)" matches '^info: result'
fi

# --- the server's log
errors=$(compose logs --no-log-prefix ejabberd 2>&1 | grep -E '\[(error|critical|alert|emergency)\]' | grep -vE "${LOG_KNOWN:-^$}" || true)
[ -z "$errors" ] || sed 's/^/      /' <<<"$errors" | cut -c1-400
check "ejabberd's log has no line at error or above that is not known ($(grep -c . <<<"$errors" || true))" [ -z "$errors" ]
hooks_whole compose exec -T ejabberd
[ "$fail" = 0 ] || compose logs --tail 40 2>&1 | tail -120
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
