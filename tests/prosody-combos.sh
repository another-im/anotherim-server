#!/usr/bin/env bash
# A deployment with SERVER=prosody as an operator may have chosen it: which
# push modules, which of our modules, and what a person with a stock client
# gets with each. One run is one combination.
#
#   tests/prosody-combos.sh [PUSH [OURS]]     IMAGE, APUSHD_IMAGE are the images to run
#
#   PUSH   both          Prosody's mod_cloud_notify and our mod_apush (the image's own)
#          cloud_notify  mod_cloud_notify alone: what any Prosody has
#          none          neither
#          (mod_apush without mod_cloud_notify does not exist: it is a plugin
#          of it and loads it; `both` is that combination)
#   OURS   all           our modules as the image has them
#          none          none of them: apush, tombstones_stored, token_session,
#                        account_quota, proxy65_flush (guests comes with MUX=1 alone)
#          NAME          that one alone, of the five
#
# The image's own configuration is what runs (and this tree's mod_apush.lua
# over the image's), with the modules of the
# combination taken out of modules_enabled, SASL PLAIN allowed (the stock
# client of these checks logs in with it), and a component probe.<domain>
# added, the stand-in for a gateway. Nothing is published on the host.
#
# Checked, with tests/xmpp-client.py as a stock client: an offline message
# and the archive, a carbon on a second device, a room made, spoken in, read
# back and moderated, an upload; the log without an error. Push, to two
# phones whose sessions hibernate (XEP-0198) in a room, one registered as
# any app does it (plain) and one as another.im's (apush: the device's key,
# calls, read): a chat's message, a room's message, a mention (also to two
# phones whose sessions have ended), a call, the
# chat read on another device. The account probe of the gateways (a chat
# message without a body, with no-store, from a component): what it leaves
# in the offline store and the archive and pushes, to a hibernating phone and
# to one that is offline (measured here; tests/prosody-probe.sh has the rest).
# apushd stopped while a message comes and started again: the registration
# is still there for the next message. make down, make up: the same. A
# stream a half-dead phone left behind (socket open, nothing read): the
# seconds until the push.
#
# What differs between the combinations is printed (lines "--") and not
# judged; what must hold in every one is checked. KEEP=1 leaves it running;
# QUICK=1 stops after the person's checks and one push (for OURS one alone).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
PUSH=${1:-both} OURS=${2:-all}
IMAGE=${IMAGE:?} APUSHD_IMAGE=${APUSHD_IMAGE:?}
all_ours="apush tombstones_stored token_session account_quota proxy65_flush"
case $PUSH in both|cloud_notify|none) ;; *) echo "PUSH is both, cloud_notify or none" >&2; exit 2 ;; esac
case " all none $all_ours " in *" $OURS "*) ;; *) echo "OURS is all, none or one of: $all_ours" >&2; exit 2 ;; esac
DOMAIN=${COMBO_DOMAIN:-combos.test} IP=192.0.2.61
state=$root/state/$DOMAIN
export COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME:-anotherim-prosody-combos}
cd "$root"

mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):tests/compose.prosody.yaml:$state/combo.yaml \
    $COMPOSE --env-file "$state/compose.env" "$@"; }
pctl() { compose exec -T prosody prosodyctl "$@"; }
client() { xmpp_client "container:$(compose ps -q prosody)" "$@"; }
c() { local cmd=$1; shift; client "$cmd" localhost 5223 "$@" 2>&1 || true; }
matches() { grep -q -- "$1" <<<"$out"; }
logged() { grep -q -- "$2" <<<"$(compose logs --no-log-prefix "$1" 2>&1)"; }
note() { echo "--    $*"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || "$ENGINE" unshare rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN, project $COMPOSE_PROJECT_NAME"; return; fi
    [ ! -f "$state/combo.yaml" ] || compose down -v >/dev/null 2>&1 || true
    wipe
}
on_exit cleanup
[ ! -f "$state/combo.yaml" ] || compose down -v >/dev/null 2>&1 || true
wipe

# --- the combination's configuration
off=""
case $PUSH in cloud_notify) off="apush" ;; none) off="apush cloud_notify" ;; esac
case $OURS in all) ;; none) off="$off $all_ours" ;; *) for m in $all_ours; do [ $m = $OURS ] || off="$off $m"; done ;; esac
[ "$PUSH" != both ] || case " $off " in *" apush "*) echo "PUSH=both needs apush among OURS" >&2; exit 2 ;; esac
mk env SERVER=prosody IP=$IP REGISTRATION_TIMEOUT=infinity IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" >/dev/null 2>&1
mk certs-selfsigned >/dev/null
cfg=$state/combo.cfg.lua
cp prosody/prosody.cfg.lua "$cfg"
for m in $off; do sed -i "/^modules_enabled = {/,/^}/s/\"$m\"; *//" "$cfg"; done
sed -i 's/^disable_sasl_mechanisms = { "PLAIN"; /disable_sasl_mechanisms = { /' "$cfg"
printf '\nComponent ("probe."..domain)\n\tcomponent_secret = "probe-secret"\n' >> "$cfg"
printf '%s\n' 'services:' '  prosody:' '    cpus: 2' '    mem_limit: 2g' '    volumes:' \
    "      - $cfg:/etc/prosody/prosody.cfg.lua:ro,z" \
    "      - $root/prosody/mod_apush/mod_apush.lua:/usr/local/lib/prosody/modules/mod_apush/mod_apush.lua:ro,z" \
    "  postgres: {cpus: 0.5, mem_limit: 1g, command: [postgres, -c, fsync=off, -c, synchronous_commit=off, -c, full_page_writes=off]}" '  apushd: {cpus: 0.25, mem_limit: 256m}' \
    '  turn: {cpus: 0.25, mem_limit: 256m}' > "$state/combo.yaml"
python3 - "$state/apushd/settings.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["pushModules"]["demo"] = {"type": "demo"}
json.dump(s, open(sys.argv[1], "w"), indent=2)
PY
echo "      PUSH=$PUSH OURS=$OURS: taken out of modules_enabled: ${off:-nothing}"

compose up -d >/dev/null 2>&1 || true
up() { pctl shell "server:version()" >/dev/null 2>&1; }
check "Prosody runs with this combination" wait_for 120 up
[ "$fail" = 0 ] || { compose logs --tail 40 prosody; exit 1; }
wait_for 60 logged apushd msg=connected || true
check "apushd connected as push.$DOMAIN" logged apushd msg=connected
loaded=$(pctl shell "module:list()" 2>/dev/null | tr -d ' \r' || true)   # the domain's and the global ones
is_loaded() { grep -qx "$1" <<<"$loaded"; }
for m in cloud_notify $all_ours; do
    want=yes; case " $off " in *" $m "*) want=no ;; esac
    check "mod_$m loaded: $want" eval "if [ $want = yes ]; then is_loaded $m; else ! is_loaded $m; fi"
done

# --- a person with a stock client
for u in ann bob carol faye dave frank olga pia gina hana; do pctl register $u $DOMAIN secret-$u >/dev/null 2>&1; done
c send bob@$DOMAIN secret-bob ann@$DOMAIN "while you were away" >/dev/null
out=$(c recv ann@$DOMAIN secret-ann 3)
check "a message to someone offline is delivered, and is in the archive" \
    eval 'matches "^message bob@.*while you were away" && matches "^archived bob@.*while you were away"'
out=$("$ENGINE" run --rm --network "container:$(compose ps -q prosody)" -v "$here/xmpp-client.py:/c.py:ro,Z" "$PYTHON_IMAGE" python3 -c '
import importlib.util, sys, uuid
spec = importlib.util.spec_from_file_location("c", "/c.py"); c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
d = sys.argv[1]
one, two = c.Session("localhost", 5223, "ann@" + d, "secret-ann"), c.Session("localhost", 5223, "ann@" + d, "secret-ann")
one.s.write("<iq type=\"set\" id=\"cb\"><enable xmlns=\"urn:xmpp:carbons:2\"/></iq>")
print("carbons: " + c.outcome(c.await_el(one, lambda el: el.get("id") == "cb", 8)))
one.s.write("<presence/>"); two.s.write("<presence/>")
two.s.write("<message to=\"bob@%s\" type=\"chat\" id=\"cc1\"><body>from my other device</body></message>" % d)
print("carbon of the sent message: " + c.yes(c.await_el(one, c.carbon_of("from my other device"), 8)))
one.s.close(); two.s.close()' "$DOMAIN" 2>&1 || true)
sed 's/^/      /' <<<"$out"
check "a message sent from one device is a carbon on the other" has "carbons: result" "carbon of the sent message: yes"
c groupchat ann@$DOMAIN secret-ann room@conference.$DOMAIN ann "hello room" >/dev/null
out=$(c mammuc bob@$DOMAIN secret-bob room@conference.$DOMAIN bob)
check "a room made by joining it, its archive read by another" matches "^archived room@.*hello room"
out=$(c moderate ann@$DOMAIN secret-ann bob@$DOMAIN secret-bob mod@conference.$DOMAIN)
sed 's/^/      /' <<<"$out"
check "a message taken back by the room's owner alone (XEP-0425), the room told, a tombstone in its archive" \
    eval 'matches "^other: error" && has "owner: result" "the room is told: yes" && matches "^archive: the text no, a tombstone yes"'
out=$(client upload localhost 5223 ann@$DOMAIN secret-ann upload.$DOMAIN http://localhost:5445 2>&1 || true)
check "an upload put and read back" eval 'matches "^put: 201" && has "get through http://localhost:5445: 200 same"'

# --- push
sql() { compose exec -T postgres psql -qAt -U prosody -c "$1"; }
stored() {      # stored USER: "offline=N archive=N"
    echo "offline=$(sql "select count(*) from prosodyarchive where \"user\" = '$1' and store = 'offline'") archive=$(sql "select count(*) from prosodyarchive where \"user\" = '$1' and store = 'archive'")"
}
fp() { printf '#%s' "$(printf %s "$1" | sha256sum | cut -c1-8)"; }
apushd_log() { compose logs --no-log-prefix apushd 2>&1; }
pushes() { apushd_log | grep -F 'msg="demo push"' | grep -cF "token=$(fp "$1") " || true; }
kinds() {       # kinds TOKEN: "message=N wake=N call=N read=N callend=N"
    local l o="" k; l=$(apushd_log | grep -F 'msg="demo push"' | grep -F "token=$(fp "$1") " || true)
    for k in message wake call read callend; do o+="$k=$(grep -c " kind=$k " <<<"$l" || true) "; done
    echo "${o% }"
}
more() { [ "$(pushes "$1")" -gt "$2" ]; }
PUB=B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw=
room=lobby@conference.$DOMAIN
apush_fields=("apushEncryptionPublicKey=$PUB" apushCalls=also apushRead=1)
enable() {      # enable USER MODE [FIELD...]: the phone of USER, push enabled, left in MODE
    c fenable $1@$DOMAIN secret-$1 push.$DOMAIN tok-$1 "$2" "roster=dave@$DOMAIN|Dave D." pushModule=demo "${@:3}"
}
step() {        # step WHAT: what the two phones were pushed since the last step
    local a b; a=$(kinds tok-carol) b=$(kinds tok-faye)
    note "$1: apush phone [$(delta "$last_a" "$a")] plain phone [$(delta "$last_b" "$b")]"
    last_a=$a last_b=$b
}
delta() {       # delta BEFORE AFTER: the kinds that grew, "kind+N ..."; "nothing"
    local o="" k x y
    for k in message wake call read callend; do
        x=$(sed -n "s/.*\b$k=\([0-9]*\).*/\1/p" <<<"$1") y=$(sed -n "s/.*\b$k=\([0-9]*\).*/\1/p" <<<"$2")
        [ "$y" = "$x" ] || o+="$k+$((y - x)) "
    done
    echo "${o:-nothing}" | sed 's/ $//'
}

if [ "${QUICK:-0}" = 1 ]; then
    # QUICK=1: the person's checks above and one message to each phone, no more
    if [ $PUSH != none ]; then
        enable olga offline "${apush_fields[@]}" >/dev/null; enable pia offline >/dev/null
        for u in olga pia; do c send dave@$DOMAIN secret-dave $u@$DOMAIN "quick" >/dev/null; done
        wait_for 30 more tok-olga 0 || true; wait_for 30 more tok-pia 0 || true
        check "a message rings both phones" eval '[ "$(pushes tok-olga)" -ge 1 ] && [ "$(pushes tok-pia)" -ge 1 ]'
        note "kinds: apush phone [$(kinds tok-olga)] plain phone [$(kinds tok-pia)]"
    fi
elif [ $PUSH = none ]; then
    out=$(enable carol offline)
    check "without a push module the enable is refused, and the stock client is told" matches '^push: error'
    c send dave@$DOMAIN secret-dave carol@$DOMAIN "nobody rings" >/dev/null
    out=$(c recv carol@$DOMAIN secret-carol 3)
    check "the message waits and comes at the next login" matches '^message dave@.*nobody rings'
else
    c fmuc frank@$DOMAIN secret-frank $room frank >/dev/null
    out=$(enable carol hibernate "join=$room/carol" "${apush_fields[@]}")
    check "the phone registered as another.im's enables push, its session hibernating in the room" has "push: result"
    out=$(enable faye hibernate "join=$room/faye")
    check "the phone registered as any app does enables push, hibernating in the room" has "push: result"
    last_a=$(kinds tok-carol) last_b=$(kinds tok-faye)
    sleep 2
    for u in carol faye; do c fsend dave@$DOMAIN secret-dave $u@$DOMAIN message >/dev/null; done
    wait_for 20 more tok-carol 0 || true; wait_for 20 more tok-faye 0 || true
    check "a chat's message rings both phones" eval '[ "$(pushes tok-carol)" -ge 1 ] && [ "$(pushes tok-faye)" -ge 1 ]'
    sealed=$(apushd_log | grep -F 'msg="demo push"' | grep -F "token=$(fp tok-carol) " | grep -oE 'sealed=[a-z]+' | sort -u | xargs)
    note "the apush phone's pushes: $sealed; the plain phone's: $(apushd_log | grep -F 'msg="demo push"' | grep -F "token=$(fp tok-faye) " | grep -oE 'sealed=[a-z]+' | sort -u | xargs)"
    [ $PUSH != both ] || check "with mod_apush the another.im phone's push is sealed for the device" [ "$sealed" = "sealed=true" ]
    sleep 24    # mod_apush's window: a chat's later messages come in one trailing push
    step "a chat's message"
    c fmuc frank@$DOMAIN secret-frank $room frank groupchat >/dev/null; sleep 6
    step "a room's message"
    c fmuc frank@$DOMAIN secret-frank $room frank mention:carol mention:faye >/dev/null; sleep 6
    step "a mention in the room"
    # two more phones whose sessions have ENDED after they sat in the room (no hibernation: the stream closed)
    enable gina offline "join=$room/gina" "${apush_fields[@]}" >/dev/null; enable hana offline "join=$room/hana" >/dev/null
    ga=$(kinds tok-gina) ha=$(kinds tok-hana)
    c fmuc frank@$DOMAIN secret-frank $room frank groupchat mention:gina mention:hana >/dev/null; sleep 6
    note "a room's message and a mention, phones whose sessions have ended: apush phone [$(delta "$ga" "$(kinds tok-gina)")] plain phone [$(delta "$ha" "$(kinds tok-hana)")]"
    last_a=$(kinds tok-carol) last_b=$(kinds tok-faye)
    for u in carol faye; do c fsend dave@$DOMAIN secret-dave $u@$DOMAIN propose >/dev/null; done; sleep 6
    step "a call offered"
    for u in carol faye; do c fsend dave@$DOMAIN secret-dave $u@$DOMAIN retract >/dev/null; done; sleep 6
    step "the call taken back"
    c fread carol@$DOMAIN secret-carol dave@$DOMAIN marker >/dev/null
    c fread faye@$DOMAIN secret-faye dave@$DOMAIN marker >/dev/null; sleep 6
    step "the chat read on another device"

    # --- the gateways' account probe
    enable olga offline "${apush_fields[@]}" >/dev/null
    enable pia offline >/dev/null
    probe() {   # probe NAME CHILDREN: sent to the four phones and to nobody; what changed
        local u before after p0 line=""
        for u in carol faye olga pia; do
            before=$(stored $u) p0=$(pushes tok-$u)
            client compsend localhost 5347 probe.$DOMAIN probe-secret someone@probe.$DOMAIN $u@$DOMAIN "$2" >/dev/null 2>&1 || true
            sleep 4
            after=$(stored $u)
            line+="$u: [$before] -> [$after] pushes +$(( $(pushes tok-$u) - p0 )); "
        done
        note "probe $1: $line"
        eval "probe_$1=\$line"
    }
    # measured, not judged: Prosody's mod_offline stores it whatever the hint
    # (tests/prosody-probe.sh asks every kind of account, and the other signs)
    probe nostore "<no-store xmlns='urn:xmpp:hints'/>"

    # --- apushd away while a message comes
    compose stop apushd >/dev/null 2>&1
    n_o=$(pushes tok-olga) n_p=$(pushes tok-pia)
    for u in olga pia; do c send dave@$DOMAIN secret-dave $u@$DOMAIN "apushd is away" >/dev/null; done
    sleep 3
    compose start apushd >/dev/null 2>&1
    again() { [ "$(compose logs --no-log-prefix apushd 2>&1 | grep -c msg=connected)" -ge 2 ]; }
    check "apushd stopped and started connects again" wait_for 60 again
    sleep 5
    note "the message sent while apushd was away, pushed once it is back: apush phone +$(( $(pushes tok-olga) - n_o )), plain phone +$(( $(pushes tok-pia) - n_p ))"
    n_o=$(pushes tok-olga) n_p=$(pushes tok-pia)
    for u in olga pia; do c send dave@$DOMAIN secret-dave $u@$DOMAIN "apushd is back" >/dev/null; done
    wait_for 30 more tok-olga $n_o || true; wait_for 30 more tok-pia $n_p || true
    check "the registrations outlived it: the next message rings both phones" \
        eval '[ "$(pushes tok-olga)" -gt $n_o ] && [ "$(pushes tok-pia)" -gt $n_p ]'

    # --- make down, make up
    compose down >/dev/null 2>&1
    compose up -d >/dev/null 2>&1 || true
    check "down and up" wait_for 120 up
    wait_for 60 logged apushd msg=connected || true
    for u in olga pia; do c send dave@$DOMAIN secret-dave $u@$DOMAIN "after the restart" >/dev/null; done
    wait_for 40 more tok-olga 0 || true; wait_for 40 more tok-pia 0 || true
    check "after the restart a message rings both phones (the registrations are stored)" \
        eval '[ "$(pushes tok-olga)" -ge 1 ] && [ "$(pushes tok-pia)" -ge 1 ]'
    out=$(c recv olga@$DOMAIN secret-olga 2)
    check "and what came meanwhile is delivered at the login" matches '^message dave@.*apushd is away'

    # --- a half-dead phone: socket open, nothing read
    stamp() {   # stamp TOKEN N: the epoch of TOKEN's Nth demo push, from apushd's log
        local t; t=$(apushd_log | grep -F 'msg="demo push"' | grep -F "token=$(fp "$1") " | sed -n "$2p" | sed -n 's/^time=\([^ ]*\).*/\1/p')
        [ -z "$t" ] || date -d "$t" +%s
    }
    enable gina frozen:200 "${apush_fields[@]}" > "$state/gina.log" 2>&1 &
    enable hana frozen:200 > "$state/hana.log" 2>&1 &
    check "two phones hold a stream and read nothing" eval 'wait_for 40 grep -qx frozen "$state/gina.log" && wait_for 40 grep -qx frozen "$state/hana.log"'
    for i in 1 2; do
        g=$(pushes tok-gina) h=$(pushes tok-hana) sent=$(date +%s)
        for u in gina hana; do c fsend dave@$DOMAIN secret-dave $u@$DOMAIN message >/dev/null & done; wait
        sleep 75
        tg=$(stamp tok-gina $((g + 1))) th=$(stamp tok-hana $((h + 1)))
        note "half-dead stream, message $i: pushed after (s, the send took up to $(( $(date +%s) - sent - 75 ))): apush phone ${tg:+$((tg - sent))}${tg:-not in 75}, plain phone ${th:+$((th - sent))}${th:-not in 75}"
    done
    check "a message to a half-dead stream rings the phone within 75 s, both kinds" \
        eval '[ "$(pushes tok-gina)" -ge 1 ] && [ "$(pushes tok-hana)" -ge 1 ]'
    wait || true
fi

errors=$(compose logs --no-log-prefix prosody 2>&1 | grep -E '[[:space:]](error|warn)[[:space:]]' | grep -v 'apushd is away' || true)
[ -z "$errors" ] || { echo "      Prosody's errors and warnings:"; sed 's/^/        /' <<<"$errors" | cut -c1-260 | sort | uniq -c | sort -rn | head -20; }
check "Prosody's log has no error" eval '! grep -qE "[[:space:]]error[[:space:]]" <<<"$errors"'
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
