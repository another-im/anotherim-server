#!/usr/bin/env bash
# The group rooms (MUX) inside a deployment with SERVER=prosody, as a person
# with a stock client meets them; MUX's own suites test MUX, this tests the
# deployment around it.
#
#   tests/prosody-mux.sh [side|rooms]     IMAGE, APUSHD_IMAGE, MUX_IMAGE are the images to run
#
#   side    MUX=1: mux.<domain> beside Prosody's own rooms on conference.<domain>
#   rooms   ROOMS=mux: MUX is conference.<domain>, Prosody's own rooms are not loaded
#
# The image's configuration is what runs (and this tree's mod_apush.lua over
# the image's), with SASL PLAIN allowed (the stock
# client of these checks logs in with it). Nothing is published on the host.
#
# Checked: MUX connects under the name of the mode; a room made the stock
# way (entering an address nobody has) is measured, not judged (it depends
# on the MUX version and its policy), one made by MUX's own request must
# work; a stock client speaks there and another reads the archive; in side
# mode Prosody's own rooms still work beside it. Push, measured: a phone
# hibernating (XEP-0198) inside the MUX room, registered as another.im's
# and as any app does it, for a message and a mention; and two members who
# are NOT in the room (subscribed by MUC/Sub, logged out), for a message:
# what lies in their offline store and what is pushed. A member at MUX's
# level mentions, logged out: nothing for a message, one push when named.
# Encrypted lines with a room on mentions only (the sealed wake): signed out in
# the MUX room, and held in Prosody's own. A phone signed out while a desktop
# of its account is online outside the MUX room, and while it stands in a room. MUX stopped and
# started: it connects again, the room and its archive are there. KEEP=1
# leaves it running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
MODE=${1:-side}
case $MODE in side|rooms) ;; *) echo "usage: $0 [side|rooms]" >&2; exit 2 ;; esac
IMAGE=${IMAGE:?} APUSHD_IMAGE=${APUSHD_IMAGE:?} MUX_IMAGE=${MUX_IMAGE:?}
DOMAIN=${COMBO_DOMAIN:-pmux.test} IP=192.0.2.62
state=$root/state/$DOMAIN
project anotherim-prosody-mux
project_free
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

mk env SERVER=prosody IP=$IP REGISTRATION_TIMEOUT=infinity ANONYMOUS_POW=1 MUX=1 $([ $MODE = side ] || echo ROOMS=mux) \
    IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" MUX_IMAGE="$MUX_IMAGE" 2>&1 | sed 's/^/      /'
mk certs-selfsigned >/dev/null
cfg=$state/combo.cfg.lua
cp prosody/prosody.cfg.lua "$cfg"
sed -i 's/^disable_sasl_mechanisms = { "PLAIN"; /disable_sasl_mechanisms = { /' "$cfg"
window=20       # the sealed wake's, a minute without this
echo "apush_sealed_window = $window" | cat - "$cfg" > "$cfg.new" && mv "$cfg.new" "$cfg"
printf '%s\n' 'services:' '  prosody:' '    cpus: 2' '    mem_limit: 2g' '    ports: !reset []' '    volumes:' \
    "      - $cfg:/etc/prosody/prosody.cfg.lua:ro,z" \
    "      - $root/prosody/modules/mod_apush/mod_apush.lua:/usr/local/lib/prosody/modules/mod_apush/mod_apush.lua:ro,z" \
    "  postgres: {cpus: 0.5, mem_limit: 1g, command: [postgres, -c, fsync=off, -c, synchronous_commit=off, -c, full_page_writes=off]}" '  apushd: {cpus: 0.25, mem_limit: 256m}' \
    '  turn: {cpus: 0.25, mem_limit: 256m, ports: !reset []}' '  mux: {cpus: 1, mem_limit: 1g, ports: !reset []}' > "$state/combo.yaml"
python3 - "$state/apushd/settings.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["pushModules"]["demo"] = {"type": "demo"}
json.dump(s, open(sys.argv[1], "w"), indent=2)
PY
svc=$([ $MODE = side ] && echo mux || echo conference).$DOMAIN
echo "      $MODE: MUX $MUX_IMAGE is $svc"

compose up -d >/dev/null 2>&1 || true
up() { pctl shell "server:version()" >/dev/null 2>&1; }
check "Prosody runs" wait_for 120 up
[ "$fail" = 0 ] || { compose logs --tail 40 prosody; exit 1; }
wait_for 150 logged mux "connected as $svc" || true
check "MUX is connected as $svc" logged mux "connected as $svc"
[ "$fail" = 0 ] || { compose logs --tail 30 mux; exit 1; }
for u in ann bob carol faye dave frank olga pia mona rhea sam hugo tess ulla vera wade xena yuri; do pctl register $u $DOMAIN secret-$u >/dev/null 2>&1; done

# --- rooms
# as a client does it: it enters an address nobody has and, told that the room is new (201), sends the settings form
out=$(c room ann@$DOMAIN secret-ann stock@$svc ann | tail -2; c groupchat ann@$DOMAIN secret-ann stock@$svc ann "made the stock way" | tail -1)
note "a room made the stock way, by entering stock@$svc and sending its form ($(sed -n 's/^MUX_POLICY_CREATE_BY_PRESENCE=/the frame set create-by-presence to /p' "$state/mux/env")): $(tr '\n' ' ' <<<"$out" | cut -c1-200)"
out=$(c mammuc bob@$DOMAIN secret-bob stock@$svc bob | tail -3)
note "and read by another: $(tr '\n' ' ' <<<"$out" | cut -c1-200)"
out=$(c muxroom ann@$DOMAIN secret-ann $svc lounge)
check "a room made by MUX's own request ($out)" matches "^created lounge@$svc"
room=lounge@$svc
out=$(c groupchat ann@$DOMAIN secret-ann $room ann "hello mux"; c mammuc bob@$DOMAIN secret-bob $room bob)
check "a stock client speaks there and another reads its archive" matches "^archived lounge@.*hello mux"
if [ $MODE = side ]; then
    out=$(c groupchat ann@$DOMAIN secret-ann own@conference.$DOMAIN ann "hello muc"; c mammuc bob@$DOMAIN secret-bob own@conference.$DOMAIN bob)
    check "Prosody's own rooms beside it: a room made by joining, its archive read" matches "^archived own@conference.*hello muc"
fi
out=$(c services ann@$DOMAIN secret-ann)
note "the domain's services: $(sed -n 's/^items: //p' <<<"$out")"

# --- push
sql() { compose exec -T postgres psql -qAt -U prosody -c "$1"; }
offline() { sql "select count(*) from prosodyarchive where \"user\" = '$1' and store = 'offline'"; }
fp() { printf '#%s' "$(printf %s "$1" | sha256sum | cut -c1-8)"; }
apushd_log() { compose logs --no-log-prefix apushd 2>&1; }
kinds() {
    local l o="" k; l=$(apushd_log | grep -F 'msg="demo push"' | grep -F "token=$(fp "$1") " || true)
    for k in message wake sealed call read callend; do o+="$k=$(grep -c " kind=$k " <<<"$l" || true) "; done
    echo "${o% }"
}
delta() {
    local o="" k x y
    for k in message wake sealed call read callend; do
        x=$(sed -n "s/.*\b$k=\([0-9]*\).*/\1/p" <<<"$1") y=$(sed -n "s/.*\b$k=\([0-9]*\).*/\1/p" <<<"$2")
        [ "$y" = "$x" ] || o+="$k+$((y - x)) "
    done
    echo "${o:-nothing}" | sed 's/ $//'
}
PUB=B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw=
apush_fields=("apushEncryptionPublicKey=$PUB" apushCalls=also apushRead=1)
enable() { c fenable $1@$DOMAIN secret-$1 push.$DOMAIN tok-$1 "$2" pushModule=demo "${@:3}"; }
step() {        # step WHAT A B: what the phones of A (apush) and B (plain) were pushed since the last step
    local a b; a=$(kinds tok-$2) b=$(kinds tok-$3)
    note "$1: apush phone [$(delta "${last[$2]}" "$a")] plain phone [$(delta "${last[$3]}" "$b")]"
    last[$2]=$a last[$3]=$b
}
declare -A last
# members who are not in the room: subscribed (MUC/Sub), then logged out with push on
for u in olga pia; do
    out=$(c room $u@$DOMAIN secret-$u $room $u | tail -2)
    note "$u subscribes to the room (MUC/Sub): $(tr '\n' ' ' <<<"$out" | cut -c1-160)"
done
out=$(c muxlevel mona@$DOMAIN secret-mona $room mona mentions)
check "mona asks for mentions alone ($out)" has "level: mentions"
enable mona offline "${apush_fields[@]}" "apushMentionsOnly=$room mona" >/dev/null
enable olga offline "${apush_fields[@]}" >/dev/null
enable pia offline >/dev/null
out=$(enable carol hibernate "join=$room/carol" "${apush_fields[@]}")
check "the another.im phone enables push, hibernating inside the MUX room ($(head -1 <<<"$out" | cut -c1-80))" matches "^push: result"
out=$(enable faye hibernate "join=$room/faye")
check "the plain phone enables push, hibernating inside the MUX room ($(head -1 <<<"$out" | cut -c1-80))" matches "^push: result"
# (the room's notices of who came may have woken pia by now, and apushd wakes a
# device once in 15 s: the message below is to be a wake of its own)
sleep 16
for u in carol faye olga pia mona; do last[$u]=$(kinds tok-$u); done
o0=$(offline olga) p0=$(offline pia)
rung() { local u; for u; do [ "$(kinds tok-$u)" != "${last[$u]}" ] || return 1; done; }     # rung USER...: apushd has something new for each
c fmuc frank@$DOMAIN secret-frank $room frank groupchat >/dev/null
wait_for 60 rung olga pia || true       # a loaded machine takes its time
sleep 8
step "a message in the MUX room, phones inside it" carol faye
om=$(kinds tok-olga) pm=$(kinds tok-pia)
check "a member who is NOT in the room is rung for its message: another.im's registration and a plain one" \
    eval '[ "$om" != "${last[olga]}" ] && [ "$pm" != "${last[pia]}" ]'
check "a member at mentions, not in the room, is not rung for it" [ "$(kinds tok-mona)" = "${last[mona]}" ]
step "the same, members not in the room" olga pia
note "their offline stores: the apush member +$(( $(offline olga) - o0 )), the plain member +$(( $(offline pia) - p0 ))"
c fmuc frank@$DOMAIN secret-frank $room frank mention:carol mention:faye mention:olga mention:pia mention:mona >/dev/null
wait_for 60 rung olga mona || true
sleep 8
step "mentions in the MUX room, phones inside it" carol faye
out=$(delta "${last[mona]}" "$(kinds tok-mona)")
check "named there, the member at mentions is rung once ($out)" [ "$out" = "message+1" ]
step "the same, members not in the room" olga pia
out=$(c recv pia@$DOMAIN secret-pia 3 | head -5)
note "what the plain member's client gets at its next login: $(tr '\n' ' ' <<<"$out" | cut -c1-240)"

# a desktop signs in and gets the kept lines of the room: old ones, told when they came
sleep 20        # the push for the mentions' last lines, held back up to 20 s (mod_apush's window)
last[olga]=$(kinds tok-olga) o0=$(offline olga)
c hold olga@$DOMAIN secret-olga 25 +20 >/dev/null
check "a desktop signs in and takes the room's kept lines ($o0, then $(offline olga)): the phone is told of none ($(delta "${last[olga]}" "$(kinds tok-olga)"))" \
    eval '[ "$o0" -gt 0 ] && [ "$(offline olga)" = 0 ] && [ "$(kinds tok-olga)" = "${last[olga]}" ]'

sealed_line() {     # sealed_line ROOM ID CHILDREN
    echo "<message to='$1' type='groupchat' id='$2'><body>[encrypted]</body><encrypted xmlns='urn:xmpp:omemo:2'><header sid='1'/><payload>eA==</payload></encrypted>$3<store xmlns='urn:xmpp:hints'/></message>"
}
sign() { echo "<mention xmlns='https://ns.another.im/hints/0' any='$1'/>"; }
# --- a desktop online outside the room, the phone's session over: tess at level all, ulla at mentions. The desktop
# gets what the room sends to the bare address; the phone is to be told of it as with no desktop at all
c room tess@$DOMAIN secret-tess $room tess >/dev/null
c muxlevel ulla@$DOMAIN secret-ulla $room ulla mentions >/dev/null
enable tess offline "${apush_fields[@]}" >/dev/null
enable ulla offline "${apush_fields[@]}" "apushMentionsOnly=$room ulla" >/dev/null
for u in tess ulla; do c hold $u@$DOMAIN secret-$u 400 +400 > "$state/$u.log" 2>&1 & done
wait_for 60 eval 'grep -q ready "$state/tess.log" && grep -q ready "$state/ulla.log"' || true
pushed() { delta "${last[$1]}" "$(kinds tok-$1)"; }
desk() {        # desk WHAT TESS ULLA: what each phone is to be told of it
    sleep 25    # the push window, twenty seconds, over
    local t u; t=$(pushed tess) u=$(pushed ulla)
    check "a desktop online outside the room, $1: the phone at level all is told [$t], the one at mentions [$u]" [ "$t / $u" = "$2 / $3" ]
}
for u in tess ulla; do last[$u]=$(kinds tok-$u); done
c fmuc frank@$DOMAIN secret-frank $room frank groupchat >/dev/null
desk "a message" message+1 nothing
for u in tess ulla; do last[$u]=$(kinds tok-$u); done
c fmuc frank@$DOMAIN secret-frank $room frank mention:tess mention:ulla >/dev/null
desk "a mention of each" message+2 message+1     # ulla's is a message like any to tess

# --- the desktop standing IN the room, unused, the phone's session over: the first at level all (bookmarked), the
# second at mentions and asking for sealed wakes
within() {      # within ROOM ALL ONLY WHAT
    local at=$1 a=$2 b=$3 what=$4 u t v
    c iqset $a@$DOMAIN secret-$a $a@$DOMAIN "<pubsub xmlns='http://jabber.org/protocol/pubsub'><publish node='urn:xmpp:bookmarks:1'><item id='$at'><conference xmlns='urn:xmpp:bookmarks:1' name='Team' autojoin='true'/></item></publish></pubsub>" >/dev/null
    enable $a offline "${apush_fields[@]}" >/dev/null
    enable $b offline "${apush_fields[@]}" apushSealed=1 "apushMentionsOnly=$at $b" >/dev/null
    for u in $a $b; do
        c hold $u@$DOMAIN secret-$u 420 "<presence to='$at/$u'><x xmlns='http://jabber.org/protocol/muc'/></presence>" +420 > "$state/$u.log" 2>&1 &
    done
    wait_for 60 eval 'grep -q ready "$state/'$a'.log" && grep -q ready "$state/'$b'.log"' || true
    sleep 5
    told() {    # told LINE FOR-A FOR-B: FOR-B may be `wake`, of either name
        sleep 25
        t=$(pushed $a) v=$(pushed $b)
        check "a desktop standing in $what, $1: the phone at level all is told [$t], the one at mentions [$v]" [ "$t / ${v/sealed/wake}" = "$2 / $3" ]
        for u in $a $b; do last[$u]=$(kinds tok-$u); done
    }
    for u in $a $b; do last[$u]="message=0 wake=0 sealed=0 call=0 read=0 callend=0"; done
    told "entering it, with its old lines" nothing nothing
    c fmuc frank@$DOMAIN secret-frank $at frank groupchat >/dev/null
    told "a message" message+1 nothing
    c fmuc frank@$DOMAIN secret-frank $at frank mention:$a mention:$b >/dev/null
    told "a mention of each" message+2 message+1
    c roomraw frank@$DOMAIN secret-frank $at frank "$(sealed_line $at said "$(sign 1)")" >/dev/null
    told "an encrypted line that mentions somebody" message+1 wake+1
    for u in $a $b; do c groupchat $u@$DOMAIN secret-$u $at $u "from my other device" >/dev/null; done
    sleep 100   # a push held for the desktop's own use would come within two minutes
    t=$(pushed $a) v=$(pushed $b)
    # each account's line is a message like any to the other; a person who writes there has read what was told
    # before, so the phone's older notice is withdrawn (read)
    check "a desktop standing in $what, the account's own lines from another device: none for them [$t] [$v]" [ "$t / $v" = "message+1 read+1 / read+1" ]
}
within $room vera wade "the MUX room"
[ $MODE != side ] || within own@conference.$DOMAIN xena yuri "Prosody's own room"

# --- the sealed wake: encrypted lines in a room on mentions only. rhea is signed out, in the MUX room; hugo's
# session is held, in Prosody's own (side mode); both phones asked for it (apushSealed). sam's, as rhea's, did not.
PRIV=0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20
gap=16      # an apushd that does not know apushSealed lets one wake-up through per 15 seconds and phone
summaries() {       # summaries TOKEN: what was pushed to it, opened, one JSON a line
    { apushd_log | grep -F 'msg="demo push envelope"' | grep -F "token=$(fp "$1") " | sed -n 's/.*apushEncrypted="\{0,1\}\([^ "]*\).*/\1/p'; } |
        "$ENGINE" run --rm -i --network none --entrypoint lua5.4 -v "$root/prosody/modules/mod_apush:/etc/prosody/apush/mod_apush:ro,z" "$IMAGE" /etc/prosody/apush/mod_apush/test/open.lua $PRIV 2>&1 || true
}
ids() { summaries "$1" | sed -n 's/.*"id":"\([^"]*\)".*/\1/p' | xargs; }
sealed_row() {      # sealed_row WHO ROOM WHAT
    local who=$1 at=$2 got
    says() { c roomraw frank@$DOMAIN secret-frank $at frank "$@" >/dev/null; }
    says "$(sealed_line $at one "$(sign 1)")"
    sleep $gap
    says "$(sealed_line $at edit "<replace xmlns='urn:xmpp:message-correct:0' id='one'/>$(sign 1)")"
    says "$(sealed_line $at nobody "$(sign 0)")"
    wait_for 10 eval '[ "$(ids tok-'$who')" = "one edit" ]' || true
    sleep 3
    got=$(ids tok-$who)
    check "$3: a line whose sender says somebody is mentioned wakes the phone, a correction too, one with nobody does not ($got)" [ "$got" = "one edit" ]
    out=$(summaries tok-$who | head -1)
    check "$3: the wake names the room, not the sender ($(cut -c1-200 <<<"$out"))" \
        eval 'matches "\"kind\":\"sealed\"" && matches "\"any\":true" && matches "\"chat\":\"$at\"" && ! matches frank'
    sleep $gap
    says "$(sealed_line $at first "")" "$(sealed_line $at second "")" "$(sealed_line $at third "")"
    sleep $((window * 2 + 5))
    got=$(ids tok-$who)
    out=$(summaries tok-$who | python3 -c 'import json, sys
t = {s["id"]: s["t"] for s in map(json.loads, sys.stdin)}
print(round((t.get("third", 0) - t.get("first", 0)) / 1000))' 2>/dev/null || echo 0)
    check "$3: of three lines with no word of it the first wakes at once and the last when the window ends, no more ($got, $out s apart)" \
        eval '[ "$got" = "one edit first third" ] && [ "$out" -ge $((window - 1)) ] && [ "$out" -le $((window + 3)) ]'
    out=$(apushd_log | grep -F 'msg="demo push envelope"' | grep -F "token=$(fp tok-$who) " | sed -n 's/.*apushEncrypted="\{0,1\}\([^ "]*\).*/\1/p' | awk '{print length($0)}' | sort -u | xargs)
    check "$3: all are of one length, signed or not ($out)" [ "$out" = 1448 ]
    out=$(kinds tok-$who)
    check "$3: apushd took each for a wake-up ($out)" grep -qE '^message=0 (wake=4 sealed=0|wake=0 sealed=4) call=0 ' <<<"$out"
}
for u in rhea sam; do c room $u@$DOMAIN secret-$u $room $u >/dev/null; done
enable rhea offline "${apush_fields[@]}" apushSealed=1 "apushMentionsOnly=$room rhea" >/dev/null
enable sam offline "${apush_fields[@]}" "apushMentionsOnly=$room sam" >/dev/null
sealed_row rhea $room "a member of the MUX room, signed out"
check "the phone that did not ask gets none of them ($(kinds tok-sam))" [ "$(kinds tok-sam)" = "message=0 wake=0 sealed=0 call=0 read=0 callend=0" ]
if [ $MODE = side ]; then
    out=$(enable hugo hibernate "join=own@conference.$DOMAIN/hugo" "${apush_fields[@]}" apushSealed=1 "apushMentionsOnly=own@conference.$DOMAIN hugo")
    check "a phone held in Prosody's own room enables push" matches "^push: result"
    sealed_row hugo own@conference.$DOMAIN "a held session in Prosody's own room"
fi

# --- MUX away and back
compose stop mux >/dev/null 2>&1
compose start mux >/dev/null 2>&1
again() { [ "$(compose logs --no-log-prefix mux 2>&1 | grep -c "connected as $svc")" -ge 2 ]; }
check "MUX stopped and started connects again" wait_for 150 again
out=$(c mammuc bob@$DOMAIN secret-bob $room bob)
check "the room and its archive are still there" matches "^archived lounge@.*hello mux"

errors=$(compose logs --no-log-prefix prosody 2>&1 | grep -E '[[:space:]](error|warn)[[:space:]]' || true)
[ -z "$errors" ] || { echo "      Prosody's errors and warnings:"; sed 's/^/        /' <<<"$errors" | cut -c1-260 | sort | uniq -c | sort -rn | head -20; }
muxerr=$(compose logs --no-log-prefix mux 2>&1 | grep -i -E 'error|panic|traceback' | head -10 || true)
[ -z "$muxerr" ] || { echo "      MUX's lines with an error:"; sed 's/^/        /' <<<"$muxerr" | cut -c1-260; }
log_clean
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
