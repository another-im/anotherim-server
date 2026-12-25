#!/usr/bin/env bash
# The pushes of the group rooms (MUX) on ejabberd: who, away from a room, is
# rung by what is said in it.
#
#   tests/push-mux.sh [ours|noapush]    IMAGE, APUSHD_IMAGE and MUX_IMAGE are the images to run
#                                       ROOMS=mux: MUX as conference.<domain>, else as mux.<domain>
#
# bob makes a public room with a second text channel (clear where the MUX
# has clear channels, else OMEMO: what is said there then carries an
# <encrypted/>). The members, none of them there when bob speaks:
#   only  as our app has a room nobody set anything for (libtacky: a room is
#         mentions-only by default): joined natively, level all in both
#         (the app sets it where nobody chose; MUX alone gives the lobby's),
#         both channels bookmarked with the nick (XEP-0402) and both
#         on the registration's apushMentionsOnly; our app's registration
#   men   the same, "Mentions" chosen in the channels' notifications: level
#         mentions at MUX in both
#   off   both channels set to every message: level all, bookmarked, on no
#         list; three registrations: our app's (`ours`: an apush one), a
#         Conversations-like one (a secret) and one with no form
#   old   an ordinary client that joined the lobby as an XEP-0045 room and
#         went offline; a Conversations-like registration
#   held  the same, hibernated (XEP-0198) in the room
# Said, each counted by itself: a message in the lobby, one mentioning each
# member there (XEP-0513, by occupant id), a message in the channel, one
# mentioning each there. Then what our app writes in an encrypted room, a
# mention with it or not: an OMEMO 2 envelope, its fallback body and nothing
# else in the clear (libtacky's BuildMessageStanza), once in an encrypted
# channel of the room and, where the server's own rooms are there, once in
# one of those (talk@conference., off and only subscribed by MUC/Sub): it
# rings who takes every message and not `only`; ejabberd's reason, when
# LOGLEVEL=debug shows it, is printed. A table of the pushes, then the checks. About five
# minutes. KEEP=1, WORK as in tests/probe.sh. LOGLEVEL=debug: ejabberd's and
# MUX's. ONLY="default" joins `only` with the room's own levels, ONLY="all
# unbookmarked" without the bookmarks.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
mode=${1:-ours}
case $mode in ours|noapush) ;; *) echo "usage: $0 [ours|noapush]" >&2; exit 2 ;; esac
IMAGE=${IMAGE:?IMAGE=<the image of the server>}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
MUX_IMAGE=${MUX_IMAGE:-dev.another.im/another-im/mux:latest}
DOMAIN=pushmux.test IP=127.0.0.1
NAME=${NAME:-anotherim-pushmux-$$}
state=$root/state/$DOMAIN
work=${WORK:-$(mktemp -d)}; mkdir -p "$work"; chmod 755 "$work"
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: $NAME, $NAME-pg, $NAME-apushd, $NAME-mux; $work"; return; fi
    local c     # one by one: a namespace's holder goes last
    for c in "$NAME-app" "$NAME-fleet" "$NAME-mux" "$NAME-apushd" "$NAME" "$NAME-pg"; do "$ENGINE" rm -f "$c" >/dev/null 2>&1 || true; done
    rm -rf "$state"
    [ -n "${WORK:-}" ] || rm -rf "$work"
}
on_exit cleanup

rm -rf "$state"
make_env IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" MUX_IMAGE="$MUX_IMAGE" MUX=1 PUSH_SERVICE=apushd-public ${ROOMS:+ROOMS=$ROOMS} 2>/dev/null
certs
service=$(sed -n 's/^MUX_DOMAIN=//p' "$state/mux/env")
conf=()
if [ "$mode" = noapush ]; then
    conf_without mod_apush >"$work/ejabberd.yml"
    conf=(-v "$work/ejabberd.yml:/opt/ejabberd/conf/ejabberd.yml:ro,z")
fi
[ -z "${LOGLEVEL:-}" ] || {     # ejabberd's, info by default
    [ -s "$work/ejabberd.yml" ] && [ "$mode" = noapush ] || conf_without >"$work/ejabberd.yml"
    sed -i "s/^loglevel: .*/loglevel: $LOGLEVEL/" "$work/ejabberd.yml"
    conf=(-v "$work/ejabberd.yml:/opt/ejabberd/conf/ejabberd.yml:ro,z")
}
start_server --cpus "${CPUS:-1.5}" --memory 2g ${conf[@]+"${conf[@]}"}
echo "      $mode: $IMAGE, $MUX_IMAGE as $service, ejabberd $(ctl status | sed -n 's/^ejabberd \([^ ]*\) is running.*/\1/p')"
own() { sed -n "s/^EJABBERD_MACRO_$1={[^:]*: {password: \([A-Za-z0-9]*\)}.*/\1/p" "$state/secrets.env"; }
nclient() { local n=$1; shift; xmpp_client --name "$NAME-$n" "container:$NAME-pg" "$@"; }
client() { xmpp_client "container:$NAME-pg" "$@"; }
python3 - "$state/apushd/settings.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["pushModules"]["demo"] = {"type": "demo", "ratelimit": {"enabled": False}}
json.dump(s, open(sys.argv[1], "w"), indent=2)
PY
"$ENGINE" run -d --name "$NAME-apushd" --network "container:$NAME-pg" --cpus 0.3 --memory 256m -e APUSHD_LOG=debug \
    -v "$state/apushd:/etc/apushd:ro,Z" "$APUSHD_IMAGE" >/dev/null
"$ENGINE" run -d --name "$NAME-mux" --network "container:$NAME-pg" --cpus 0.7 --memory 1g --env-file "$state/mux/env" \
    --tmpfs /var/lib/mux:rw,mode=1777 "$MUX_IMAGE" -data /var/lib/mux -turn off ${LOGLEVEL:+-log "$LOGLEVEL"} >/dev/null
apushd_log() { "$ENGINE" logs "$NAME-apushd" 2>&1; }
logged() { local l; l=$("$ENGINE" logs "$1" 2>&1); grep -q -- "$2" <<<"$l"; }
check "apushd connected" wait_for 40 logged "$NAME-apushd" msg=connected
check "MUX connected as $service" wait_for 60 logged "$NAME-mux" "connected as $service"
: >"$work/app"
nclient app appserver 127.0.0.1 5350 "telegram.$DOMAIN" "$(own TELEGRAM_COMPONENT)" 1500 >>"$work/app" 2>&1 &
check "the stand-in App Server connected" wait_for 30 grep -qxF ready "$work/app"
"$ENGINE" exec "$NAME" sh -c 'd=$1; shift; for u; do ejabberdctl register "$u" "$d" "secret-$u" >/dev/null || exit 1; done' sh \
    "$DOMAIN" bob off men only old held

M=https://ns.another.im/mux/0
lobby=hall@$service
as() { local u=$1; shift; client iqset localhost 5223 "$u@$DOMAIN" "secret-$u" "$@" 2>&1 || true; }
check "bob makes the room $lobby" grep -qxF "created $lobby" <<<"$(client muxroom localhost 5223 "bob@$DOMAIN" secret-bob "$service" hall 2>&1)"
create() {      # create REQUIRES: the second channel
    as bob "$lobby" "<create-channel xmlns='$M'><x xmlns='jabber:x:data' type='submit'><field var='slug'><value>side</value></field>\
<field var='kind'><value>text</value></field>$1</x></create-channel>"
}
sealed=
out=$(create "<field var='requires'><value>https://ns.another.im/mux/clear/0</value></field>")
grep -q "^iq: result" <<<"$out" || { sealed=1; echo "      no clear channel: $(cut -c1-120 <<<"$out")"; out=$(create ""); }
side=$(sed -n "s/.*jid=\"\(hall\.[^\"]*\)\".*/\1/p" <<<"$out"); [ -n "$side" ] || side=$(grep -o "hall\.side@[a-z.]*" <<<"$out" | head -1)
check "and its second channel, ${sealed:+OMEMO}${sealed:-clear} ($side)" [ -n "$side" ]

out=$(as bob "$lobby" "<create-channel xmlns='$M'><x xmlns='jabber:x:data' type='submit'><field var='slug'><value>enc</value></field>\
<field var='kind'><value>text</value></field></x></create-channel>")
enc=$(grep -o "hall\.enc@[a-z.]*" <<<"$out" | head -1)
check "and an encrypted one ($enc)" [ -n "$enc" ]
muc=
[ "$service" = "conference.$DOMAIN" ] || {      # the server's own rooms, beside
    muc=talk@conference.$DOMAIN
    client room localhost 5223 "bob@$DOMAIN" secret-bob "$muc" bob >/dev/null 2>&1 || true
    for u in off only; do
        check "$u subscribes to $muc" grep -qxF subscribed <<<"$(client room localhost 5223 "$u@$DOMAIN" "secret-$u" "$muc" $u 2>&1 || true)"
    done
}
erl() {
    "$ENGINE" exec "$NAME" sh -c 'cd /opt/ejabberd-[0-9]*/bin && e=$(find .. -path "*/bin/erl" -type f | head -1) &&
        b=$(find ../releases -name start_clean.boot | head -1) &&
        "$e" -boot "${b%.boot}" -boot_var RELEASE_LIB ../lib -noshell -pa ../lib/*/ebin -eval "$0"' "$1"
}
read -r pub priv < <(erl '{P, S} = crypto:generate_key(ecdh, x25519),
    io:format("~s ~s~n", [base64:encode(P), base64:encode(S)]), halt().')

declare -A occ
join() {        # join USER LEVEL: as our app joins, both channels at LEVEL
    local out c
    out=$(as $1 "$lobby" "<join xmlns='$M'><nick xmlns='http://jabber.org/protocol/nick'>$1</nick>\
$([ $2 = default ] || echo "<subscribe channel='$lobby' level='$2'/><subscribe channel='$side' level='$2'/><subscribe channel='$enc' level='$2'/>")</join>")
    echo "$1 $out" >>"$work/joined"
    occ[$1]=$(sed -n 's/.*:occupant-id id="\([^"]*\)".*/\1/p' <<<"$out")
    check "$1 joined, level $2 ($(grep -o 'subscription [^>]*' <<<"$out" | sed 's/.*channel="\([^@]*\)@.*level="\([a-z]*\)".*/\1:\2/' | paste -sd' '))" [ -n "${occ[$1]}" ]
    [ "${3:-}" != unbookmarked ] || return 0
    # as libtacky does with -autojoin and our nick
    for c in "$lobby" "$side" "$enc" $muc; do
        as $1 "$1@$DOMAIN" "<pubsub xmlns='http://jabber.org/protocol/pubsub'><publish node='urn:xmpp:bookmarks:1'><item id='$c'>\
<conference xmlns='urn:xmpp:bookmarks:1' autojoin='true'><nick>$1</nick></conference></item></publish><publish-options>\
<x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE' type='hidden'><value>http://jabber.org/protocol/pubsub#publish-options</value></field>\
<field var='pubsub#persist_items'><value>true</value></field><field var='pubsub#max_items'><value>max</value></field>\
<field var='pubsub#send_last_published_item'><value>never</value></field><field var='pubsub#access_model'><value>whitelist</value></field>\
</x></publish-options></pubsub>"
    done | grep -c '^iq: result' >"$work/bookmarked"
    check "$1 bookmarked them" [ "$(cat "$work/bookmarked")" = $([ -n "$muc" ] && echo 4 || echo 3) ]
}
: >"$work/joined"
join off all; join men mentions; join only ${ONLY:-all}

phones=()
app() {         # app USER [FIELD...]: our app's registration
    local u=$1 f secret; shift
    if [ "$mode" = ours ]; then f=("apushEncryptionPublicKey=$pub" apushCalls=also "$@")
    else
        secret=$(client pubreg localhost 5223 "$u@$DOMAIN" "secret-$u" "push.$DOMAIN" push-module=demo "node=app-$u" "tag=$u" 2>&1 | sed -n 's/^secret: //p')
        f=("secret=$secret" "apushTag=$u")
    fi
    phones+=("$u,offline,push.$DOMAIN,app-$u,pushModule=demo,$(IFS=,; echo "${f[*]}")")
}
app off; app men "apushMentionsOnly=$lobby men|$side men|$enc men"; app only "apushMentionsOnly=$lobby only|$side only|$enc only${muc:+|$muc only}"
phones+=("off,offline,telegram.$DOMAIN,conv-off,secret=s3cr3t" "off,offline,telegram.$DOMAIN,noform-off")
phones+=("old,offline,telegram.$DOMAIN,conv-old,secret=s3cr3t,join=$lobby/old" "held,hibernated,telegram.$DOMAIN,conv-held,secret=s3cr3t,join=$lobby/held")
nclient fleet fleet localhost 5223 "$DOMAIN" 1 "${phones[@]}" >"$work/fleet" 2>&1 || true
check "${#phones[@]} phones enabled push and left" bash -c 'grep -qxF ready "$0" && ! grep -q "^failed" "$0"' "$work/fleet"
grep '^failed' "$work/fleet" | sed 's/^/      /' || true
for u in old held; do occ[$u]=$(sed -n "s/^occupant $u //p" "$work/fleet" | head -1); done

fp() { printf '#%s' "$(printf %s "$1" | sha256sum | cut -c1-8)"; }
got() {
    case $1 in app-*) apushd_log | grep -F 'msg="demo push"' | grep -c -F "token=$(fp "$1") " || true ;;
        *) grep -c "^publish $1 " "$work/app" || true ;; esac
}
summary() {     # summary USER: the app's latest push's, opened
    local e
    [ "$mode" = ours ] || return 0
    e=$(apushd_log | grep -F 'msg="demo push envelope"' | grep -F "token=$(fp "app-$1") " | sed -n 's/.*apushEncrypted="\{0,1\}\([A-Za-z0-9+/=]*\).*/\1/p' | tail -1)
    [ -n "$e" ] || return 0
    erl "<<1, Eph:32/binary, N:12/binary, T:16/binary, C/binary>> = base64:decode(<<\"$e\">>),
        Sec = crypto:compute_key(ecdh, Eph, base64:decode(<<\"$priv\">>), x25519),
        Prk = crypto:mac(hmac, sha256, <<0:256>>, Sec),
        <<K:32/binary, _/binary>> = crypto:mac(hmac, sha256, Prk, <<\"apush-v2\", 1>>),
        io:format(\"~s~n\", [crypto:crypto_one_time_aead(aes_256_gcm, K, N, C, <<\"apush-v2\">>, T, false)]), halt()." 2>/dev/null || true
}
regs="app-off conv-off noform-off app-men app-only conv-old conv-held"
declare -A was n
say() {         # say CHANNEL BODY [USER...]: bob, mentioning each USER
    local ch=$1 body=$2 inner= u; shift 2
    for u; do inner="$inner<mention xmlns='urn:xmpp:mentions:0' occupantid='${occ[$u]}'/>"; done
    [ "$ch" != "$side" ] || [ -z "$sealed" ] || inner="$inner<encrypted xmlns='eu.siacs.conversations.axolotl'><header sid='1'><key rid='2'>MwohBQ==</key><iv>MTIzNDU2Nzg5MDEy</iv></header><payload>c2VhbGVk</payload></encrypted><encryption xmlns='urn:xmpp:eme:0' namespace='eu.siacs.conversations.axolotl'/><store xmlns='urn:xmpp:hints'/>"
    client raw localhost 5223 "bob@$DOMAIN" secret-bob "<presence to='$ch/bob'><x xmlns='http://jabber.org/protocol/muc'/></presence>" \
        "<message to='$ch' type='groupchat' id='s$RANDOM$RANDOM'><body>$body</body>$inner</message>" >/dev/null 2>&1
}
step() {        # step NAME WAIT say's arguments
    local r row= name=$1 wait=$2; shift 2
    for r in $regs; do was[$r]=$(got $r); done
    ${said:-say} "$@"; sleep "$wait"
    for r in $regs; do n[$name-$r]=$(($(got $r) - was[$r])); row="$row | ${n[$name-$r]}"; done
    echo "      $name$row" | tee -a "$work/table"
}
for u in off men only old held; do echo "      occupant $u ${occ[$u]}"; done
echo "      step | $(sed 's/ / | /g' <<<"$regs")" | tee "$work/table"
step lobby 24 "$lobby" "to all"
step lobby-mention 24 "$lobby" "you all" off men only old held
for u in off men only; do s=$(summary $u); echo "      $u: $s"; echo "lobby $u $s" >>"$work/summaries"; done
step side 24 "$side" "in the side channel"
step side-mention 24 "$side" "you there" off men only old held
for u in off men only; do s=$(summary $u); echo "      $u: $s"; echo "side $u $s" >>"$work/summaries"; done
envelope() {    # envelope ROOM: bob's, as libtacky writes an OMEMO 2 message to a room
    local id=e$RANDOM$RANDOM
    client raw localhost 5223 "bob@$DOMAIN" secret-bob "<presence to='$1/bob'><x xmlns='http://jabber.org/protocol/muc'/></presence>" \
        "<message to='$1' type='groupchat' id='$id'><origin-id xmlns='urn:xmpp:sid:0' id='$id'/>\
<encrypted xmlns='urn:xmpp:omemo:2'><header sid='1'><keys jid='only@$DOMAIN'><key rid='2'>MwohBQ==</key></keys></header><payload>c2VhbGVk</payload></encrypted>\
<body>I sent you an OMEMO encrypted message but your client doesn't support OMEMO.</body>\
<encryption xmlns='urn:xmpp:eme:0' namespace='urn:xmpp:omemo:2'/><store xmlns='urn:xmpp:hints'/></message>" >/dev/null 2>&1
}
reasons() { "$ENGINE" logs "$NAME" 2>&1 | grep -a 'No push to only@' | sed 's/\x1b\[[0-9;]*m//g' || true; }
sealedstep() {  # sealedstep NAME ROOM: an envelope there, counted, ejabberd's words for `only` after it
    local before; before=$(reasons | wc -l)
    said=envelope step $1 24 "$2"
    reasons | tail -n +$((before + 1)) | sed 's/^/      ejabberd: /'
}
sealedstep enc "$enc"
[ -z "$muc" ] || sealedstep muc "$muc"
is() { [ "${n[$1]}" = "$2" ]; }
for c in lobby side; do
    for r in app-off conv-off noform-off; do check "$c: level all, a message rings $r once (${n[$c-$r]})" is $c-$r 1; done
    for r in app-off conv-off noform-off app-men app-only; do check "$c: a mention rings $r once (${n[$c-mention-$r]})" is $c-mention-$r 1; done
    check "$c: level mentions, a plain message rings nobody (${n[$c-app-men]})" is $c-app-men 0
    [ "$mode" != ours ] || check "$c: mentions-only at the registration, a plain message rings nobody (${n[$c-app-only]})" is $c-app-only 0
    [ "$mode" != ours ] || for u in off men only; do
        check "$c: $u's mention is flagged in the summary" eval '[ "${n[$c-mention-app-$u]}" -ge 1 ] && grep "^$c $u " "$work/summaries" | grep -q "\"mention\":true"'
    done
done
for c in enc ${muc:+muc}; do
    check "$c: an envelope with nothing else in the clear rings who takes every message once (${n[$c-app-off]})" is $c-app-off 1
    [ "$mode" != ours ] || check "$c: and not the mentions-only member (${n[$c-app-only]})" is $c-app-only 0
done
check "an ordinary client hibernated in the lobby is rung by its messages (${n[lobby-conv-held]}, ${n[lobby-mention-conv-held]})" \
    [ "${n[lobby-conv-held]}" -ge 1 -a "${n[lobby-mention-conv-held]}" -ge 1 ]
echo "note  an ordinary client that left the lobby offline: ${n[lobby-conv-old]} by a message, ${n[lobby-mention-conv-old]} by a mention"
"$ENGINE" logs "$NAME" >"$work/ejabberd.log" 2>&1; apushd_log >"$work/apushd.log"; "$ENGINE" logs "$NAME-mux" >"$work/mux.log" 2>&1
grep -E '\[(error|critical)\]' "$work/ejabberd.log" | head -5 | sed 's/^/      /' || true
grep -iE 'error|level=warn' "$work/mux.log" | head -5 | cut -c1-250 | sed 's/^/      mux: /' || true
hooks_whole "$ENGINE" exec "$NAME"
exit "$fail"
