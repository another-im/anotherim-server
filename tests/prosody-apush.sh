#!/usr/bin/env bash
# prosody/mod_apush end to end: a Prosody 13 as admins run it
# (push-public/prosody-typical.cfg.lua: the core mod_cloud_notify, smacks,
# csi_simple, mam, a MUC service) with our mod_apush beside it, publishing
# over s2s to apushd's public path (push.home.test, tests/push-public.sh's
# rig), and the python client as the device.
#
#   tests/prosody-apush.sh          `make test-prosody-apush`: the rig up, the checks, down (KEEP=1 keeps it)
#   tests/prosody-apush.sh checks   the checks on a rig already up (PROSODY_APUSH=1 tests/push-public.sh up)
#
# The same traffic goes to two devices of the server's accounts, each
# hibernated (XEP-0198) with push enabled at push.home.test:
#
#   plain   a registration as any app makes it (pushModule, secret, apushTag):
#           mod_cloud_notify's own pushes, mod_apush leaves it alone -- what an
#           account there gets without our module;
#   apush   another.im's (plus the envelope key, apushCalls, apushRead and the
#           mute lists): mod_apush decides and seals.
#
# The traffic: three messages and an OMEMO 2 one in a chat, five receipts,
# five chat states, a marker, a correction, a reaction, a retraction, three
# OMEMO 2 signals (no body), a message from a muted contact, five room
# messages and a mention in a room on mentions only, a call and its retract.
# Checked for apush: no wake-ups; the chat's first message pushed at once and
# the rest in one trailing push (count 4, the roster's name), opened with the
# device's key; the muted chat, the room's chatter and the signals nothing;
# the mention one push flagged mention; the call one voip push and its end
# a callend push. Then the chat read on another device of the account: one
# read push. Printed for both: the pushes by kind. And a frozen session (an
# app its phone froze, socket open, nothing read): each message pushed within
# seconds (apush_unacked_message), where mod_cloud_notify alone pushes the
# first after 30 s and the next ones only when the c2s read timeout closes
# the connection (tests/push-public.sh); the same after a XEP-0198
# resumption. Last, a message with an id of 4000 characters and one from a
# component's resource with a room's <x/>, and a registration apushd refuses.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
mode=${1:-run}
case $mode in run|checks) ;; *) echo "usage: $0 [run|checks]" >&2; exit 2 ;; esac
DOMAIN=home.test PR=foreign-pr.test
state=$root/state/$DOMAIN
export RIG=$state/rig
export FOREIGN_PROSODY_CFG=./tests/push-public/prosody-typical.cfg.lua PROSODY_APUSH=1
cd "$root"

if [ "$mode" = run ]; then
    "$here/push-public.sh" up >/dev/null
    cleanup() { [ "${KEEP:-0}" = 1 ] && echo "kept: tests/push-public.sh down" || "$here/push-public.sh" down >/dev/null; }
    on_exit cleanup
fi
. "$RIG/rig.env"
compose() { env $SX_COMPOSE "$@"; }
# by name now: a container made again since rig.env was written has another id
SX_PR_CONTAINER=$(compose ps -q foreign-pr) SX_APUSHD_CONTAINER=$(compose ps -q apushd)
pr() { "$ENGINE" exec "$SX_PR_CONTAINER" "$@"; }
network=$("$ENGINE" inspect --format '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' "$SX_HOME_CONTAINER" | awk '{print $1}')
client() { xmpp_client "$network" "$@"; }

check "mod_apush is loaded at $PR" sh -c "$ENGINE logs $SX_PR_CONTAINER 2>&1 | grep -q 'apush: ready'"
out=$("$ENGINE" exec -w /etc/prosody/apush/mod_apush/test "$SX_PR_CONTAINER" lua5.4 test_seal.lua .. 2>&1 || true)
check "its box against RFC 7748, NIST GCM and Python's cryptography ($(tail -1 <<<"$out"))" \
    bash -c '[[ "$0" =~ ([0-9]+)\ of\ ([0-9]+)$ ]] && [ "${BASH_REMATCH[1]}" = "${BASH_REMATCH[2]}" ]' "$(tail -1 <<<"$out")"

out=$("$ENGINE" exec -w /etc/prosody/apush/mod_apush/test "$SX_PR_CONTAINER" lua5.4 test_module.lua .. 2>&1 || true)
grep -A2 '^FAIL' <<<"$out" || true
check "the module by itself: caps, odd senders, arrival times, a resumed session ($(tail -1 <<<"$out"))" \
    bash -c '[[ "$0" =~ ([0-9]+)\ of\ ([0-9]+)$ ]] && [ "${BASH_REMATCH[1]}" = "${BASH_REMATCH[2]}" ]' "$(tail -1 <<<"$out")"

# The device's X25519 key: private 01..20, public as libtacky registers it.
DEVICE_PRIV=0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20
DEVICE_PUB=B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw=

run_id=$(date +%s)
users() { for u in "$@"; do pr prosodyctl register "$u" $PR "secret-$u" >/dev/null; done; }
fp() { printf '#%s' "$(printf %s "$1" | sha256sum | cut -c1-8)"; }
log_since=$(date -u +%FT%TZ)
apushd_log() { "$ENGINE" logs --since "$log_since" "$SX_APUSHD_CONTAINER" 2>&1; }
pushes() {      # pushes TOKEN KIND: demo pushes of KIND to TOKEN
    apushd_log | grep -F 'msg="demo push"' | grep -F "token=$(fp "$1") " | grep -c " kind=$2 " || true
}
kinds() {       # kinds TOKEN: "message=N wake=N call=N read=N callend=N"
    local out="" k
    for k in message wake call read callend; do out+="$k=$(pushes "$1" $k) "; done
    echo "${out% }"
}
summaries() {   # summaries TOKEN: the sealed summaries pushed to TOKEN, opened, one JSON a line
    { apushd_log | grep -F 'msg="demo push envelope"' | grep -F "token=$(fp "$1")" \
        | sed -n 's/.*apushEncrypted="\{0,1\}\([^ "]*\).*/\1/p' | grep . || true; } \
        | "$ENGINE" exec -i "$SX_PR_CONTAINER" lua5.4 /etc/prosody/apush/mod_apush/test/open.lua $DEVICE_PRIV
}
more() { [ "$($1 "$2" "$3")" -gt "$4" ]; }
secret_of() { sed -n 's/^secret: //p' <<<"$1"; }
register() {    # register USER TOKEN: the secret
    secret_of "$(client pubreg $PR 5223 "$1@$PR" "secret-$1" "$SX_PUSH_JID" push-module=demo "node=$2" "tag=acct-$1" 2>&1 || true)"
}

r=${run_id: -5}
carol=carol$r faye=faye$r dave=dave$r erin=erin$r frank=frank$r gina=gina$r hana=hana$r iris=iris$r jane=jane$r room=room$r@conference.$PR
users $carol $faye $dave $erin $frank $gina $hana $iris $jane
# the room, made by frank first (a new room is the first occupant's)
client fmuc $PR 5223 $frank@$PR secret-$frank $room frank >/dev/null

# The two devices, hibernated in the room.
sc=$(register $carol tok-$carol)
sf=$(register $faye tok-$faye)
check "both run the register command: secrets" [ -n "$sc" -a -n "$sf" ]
out=$(client fenable $PR 5223 $carol@$PR secret-$carol $SX_PUSH_JID tok-$carol hibernate \
    "roster=$dave@$PR|Dave D." "join=$room/carol" \
    pushModule=demo "secret=$sc" apushTag=acct-$carol \
    "apushEncryptionPublicKey=$DEVICE_PUB" apushCalls=also apushRead=1 \
    "apushMuted=$erin@$PR" "apushMentionsOnly=$room carol" 2>&1 || true)
check "the apush device enables push ($(head -1 <<<"$out"))" grep -qxF "push: result" <<<"$out"
out=$(client fenable $PR 5223 $faye@$PR secret-$faye $SX_PUSH_JID tok-$faye hibernate \
    "roster=$dave@$PR|Dave D." "join=$room/faye" \
    pushModule=demo "secret=$sf" apushTag=acct-$faye 2>&1 || true)
check "the plain device enables push ($(head -1 <<<"$out"))" grep -qxF "push: result" <<<"$out"
check "$PR keeps the apush fields from the App Server: its registration carries no apush field but apushTag" \
    sh -c "$ENGINE logs $SX_PR_CONTAINER 2>&1 | grep -q 'apush registration at $SX_PUSH_JID (1 muted, 1 mentions-only, 0 quiet, key yes, calls also, read true)'"
sleep 3

traffic() {     # traffic TO NICK: the mix, to TO (the account), in the room for NICK
    local to=$1 nick=$2
    client fsend $PR 5223 $dave@$PR secret-$dave $to message receipt chatstate receipt chatstate message \
        receipt omemo2 chatstate receipt omemo2 chatstate receipt omemo2 marker correction reaction retraction \
        message omemo2body >/dev/null &
    client fsend $PR 5223 $erin@$PR secret-$erin $to message >/dev/null &
    client fmuc $PR 5223 $frank@$PR secret-$frank $room frank groupchat chatstate groupchat groupchat \
        "mention:$nick" groupchat groupchat >/dev/null &
    wait
}
traffic $carol@$PR carol
traffic $faye@$PR faye
# the window's trailing push (20 s)
sleep 25
client fsend $PR 5223 $dave@$PR secret-$dave $carol@$PR propose >/dev/null
client fsend $PR 5223 $dave@$PR secret-$dave $faye@$PR propose >/dev/null
sleep 3
client fsend $PR 5223 $dave@$PR secret-$dave $carol@$PR retract >/dev/null
client fsend $PR 5223 $dave@$PR secret-$dave $faye@$PR retract >/dev/null
sleep 3

echo "      plain registration (mod_cloud_notify alone): $(kinds tok-$faye)"
echo "      apush registration (mod_apush):              $(kinds tok-$carol)"
S=$(summaries tok-$carol)
sed 's/^/        /' <<<"$S"
check "apush: no wake-up for receipts, chat states, markers, corrections, reactions, signals, room chatter" \
    [ "$(pushes tok-$carol wake)" = 0 ]
check "apush: the chat's messages are two pushes, the first at once and the window's trailing one" \
    [ "$(grep -F "\"chat\":\"$dave@$PR\"" <<<"$S" | grep -cF '"kind":"message"')" = 2 ]
check "apush: every push opens with the device's key" bash -c '! grep -q unopened <<<"$0"' "$S"
check "apush: the trailing push counts the four messages and names Dave from the roster" \
    bash -c 'grep -F "\"chat\":\"$1\"" <<<"$0" | grep -F "\"count\":4" | grep -qF "\"name\":\"Dave D.\""' "$S" "$dave@$PR"
check "apush: the muted contact's message is no push" bash -c '! grep -qF "\"chat\":\"$1\"" <<<"$0"' "$S" "$erin@$PR"
check "apush: the room on mentions only pushes its mention alone, flagged" \
    bash -c '[ "$(grep -cF "\"chat\":\"$1\"" <<<"$0")" = 1 ] && grep -F "\"chat\":\"$1\"" <<<"$0" | grep -qF "\"mention\":true"' "$S" "$room"
check "apush: the call is one voip push with its id and media" \
    bash -c 'grep -F "\"kind\":\"call\"" <<<"$0" | grep -F "\"id\":\"call-1\"" | grep -qF "\"audio\""' "$S"
check "apush: its retract one callend push" bash -c 'grep -F "\"kind\":\"callend\"" <<<"$0" | grep -qF "\"reason\":\"retracted\""' "$S"
collapsed() { apushd_log | grep -F 'msg=pushed' | grep -F "token=$(fp tok-$carol)" | grep -F 'kind=message' | grep -c 'collapse=[A-Za-z0-9_-]' || true; }
check "apush: each message push has its chat's collapse tag ($(collapsed) of $(pushes tok-$carol message))" \
    [ "$(collapsed)" = "$(pushes tok-$carol message)" ]
check "plain: still pushed (mod_cloud_notify's own, contentless)" [ "$(pushes tok-$faye message)" -ge 1 ]

# Read on another device of the account: one read push to the phone.
before=$(pushes tok-$carol read)
client fread $PR 5223 $carol@$PR secret-$carol $dave@$PR marker >/dev/null
check "a marker sent from carol's desktop: one read push to her phone" wait_for 15 more pushes tok-$carol read "$before"
check "naming the chat" bash -c 'grep -F "\"kind\":\"read\"" <<<"$0" | grep -qF "\"chat\":\"$1\""' "$(summaries tok-$carol)" "$dave@$PR"
client fread $PR 5223 $carol@$PR secret-$carol $dave@$PR mds >/dev/null
sleep 3
check "read again with nothing new pushed: no second read push" [ "$(pushes tok-$carol read)" = "$((before + 1))" ]

# A frozen session: three messages 25 s apart, each pushed within seconds.
sg=$(register $gina tok-$gina)
client fenable $PR 5223 $gina@$PR secret-$gina $SX_PUSH_JID tok-$gina frozen:120 \
    pushModule=demo "secret=$sg" apushTag=acct-$gina "apushEncryptionPublicKey=$DEVICE_PUB" > "$RIG/frozen-$gina.log" 2>&1 &
check "gina holds a frozen session with apush" wait_for 30 grep -qx frozen "$RIG/frozen-$gina.log"
late=""
for i in 1 2 3; do
    n=$(pushes tok-$gina message)
    sent=$(date +%s)
    client fsend $PR 5223 $dave@$PR secret-$dave $gina@$PR message >/dev/null
    wait_for 20 more pushes tok-$gina message "$n" || true
    late+="$(( $(date +%s) - sent )) "
    [ $i = 3 ] || sleep 22
done
echo "      frozen session: each message pushed after (s): $late"
check "each of the three pushed while the session stays frozen ($(pushes tok-$gina message))" [ "$(pushes tok-$gina message)" -ge 3 ]

# A resumed session, then frozen: Prosody gives it the new connection's
# filters. The core's <r/> of the resumption times out after 30 s, so a push
# before that is ours.
si=$(register $iris tok-$iris)
client fenable $PR 5223 $iris@$PR secret-$iris $SX_PUSH_JID tok-$iris resumed:40 \
    pushModule=demo "secret=$si" apushTag=acct-$iris "apushEncryptionPublicKey=$DEVICE_PUB" > "$RIG/resumed-$iris.log" 2>&1 &
check "iris holds a session resumed, then frozen" wait_for 30 grep -qx frozen "$RIG/resumed-$iris.log"
client fsend $PR 5223 $dave@$PR secret-$dave $iris@$PR message >/dev/null
check "a message to it is pushed within seconds" wait_for 12 more pushes tok-$iris message 0

# What a sender chooses: an id of 4000 characters does not cost the summary
# (apushd leaves out an envelope past 3072), and a sender without a user part
# (a component's resource, a room's <x/> on it) is a chat like another.
sh=$(register $hana tok-$hana)
client fenable $PR 5223 $hana@$PR secret-$hana $SX_PUSH_JID tok-$hana hibernate \
    pushModule=demo "secret=$sh" apushTag=acct-$hana "apushEncryptionPublicKey=$DEVICE_PUB" >/dev/null
client fsend $PR 5223 $dave@$PR secret-$dave $hana@$PR longid >/dev/null
check "a message with an id of 4000 characters is pushed" wait_for 10 more pushes tok-$hana message 0
check "its summary there, without the id" \
    bash -c 'grep -F "\"chat\":\"$1\"" <<<"$0" | grep -qvF "\"id\""' "$(summaries tok-$hana)" "$dave@$PR"
client compsend $PR 5347 gw.$PR rig gw.$PR/desk $hana@$PR \
    "<body>hello</body><x xmlns='http://jabber.org/protocol/muc#user'/>" >/dev/null
check "a message from gw.$PR/desk with a room's <x/> is pushed" wait_for 10 more pushes tok-$hana message 1
check "as the chat gw.$PR/desk" grep -qF "\"chat\":\"gw.$PR/desk\"" <<<"$(summaries tok-$hana)"

# A registration refused for good (a secret that is not valid) is dropped at
# the first answer.
client fenable $PR 5223 $jane@$PR secret-$jane $SX_PUSH_JID tok-$jane hibernate \
    pushModule=demo secret=wrong apushTag=acct-$jane "apushEncryptionPublicKey=$DEVICE_PUB" >/dev/null
refused() { apushd_log | grep -F 'refusing a public push' | grep -c -F "token=$(fp tok-$jane)" || true; }
was_refused() { [ "$(refused)" -gt 0 ]; }
client fsend $PR 5223 $dave@$PR secret-$dave $jane@$PR message >/dev/null
check "a registration with a wrong secret: its push refused" wait_for 10 was_refused
client fsend $PR 5223 $erin@$PR secret-$erin $jane@$PR message >/dev/null
sleep 5
check "and dropped: another chat's message is no second publish ($(refused))" [ "$(refused)" = 1 ]
wait
log_clean "$ENGINE" logs "$SX_PR_CONTAINER"
exit $fail
