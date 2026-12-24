#!/usr/bin/env bash
# mod_apush on somebody else's ejabberd that runs no apushd of its own, its
# accounts pushed through a public one: ProcessOne's 26.12-1 .deb with
# ejabberd-mod-apush added by its owner as the package's README says, on
# tests/push-public.sh's rig (foreign-ej.test, over s2s to push.home.test,
# apushd's public path). tests/prosody-apush.sh is the same for Prosody.
#
#   DEBS=DIR tests/ejabberd-apush.sh    DIR has ejabberd_26.12-1 and ejabberd-mod-apush's
#                                       .debs; IMAGE and APUSHD_IMAGE are the home server's
#
# The account's disco#info names https://ns.another.im/push/apush/0, the
# domain's does not. Two devices, hibernated in a room: carol's our app's as
# libtacky registers it at a public App Server (module, secret, tag, the
# envelope key, calls, reads, the lists), alice's any other client's
# (module, secret, tag). To each: three messages, receipts, chat states, a
# message from erin (muted by carol), a room's messages and a mention (the
# room on mentions only at carol), a call and its retract, a read elsewhere.
# Checked: carol gets sealed pushes alone, one now and one for the rest,
# named and counted, the mention flagged, the call and its end, one read
# push, nothing for the rest; alice gets what mod_push sends, a message for
# a message and a wake-up for a receipt; nothing is refused. ~5 min, KEEP=1.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
DEBS=$(cd "${DEBS:?the directory of the .debs}" && pwd); export DEBS
DEBIAN_IMAGE=$(sed -n 's/^ARG DEBIAN_IMAGE=//p' "$root/ejabberd/deb.Dockerfile"); export DEBIAN_IMAGE
export FOREIGN_EJ_COMPOSE=tests/compose.ejabberd-apush.yaml
EJ=foreign-ej.test
export RIG=$root/state/home.test/rig
cd "$root"
cleanup() { if [ "${KEEP:-0}" = 1 ]; then echo "kept: tests/push-public.sh down"; else "$here/push-public.sh" down >/dev/null; fi; }
on_exit cleanup
up=$("$here/push-public.sh" up 2>&1) || { tail -30 <<<"$up"; exit 1; }
. "$RIG/rig.env"
network=$("$ENGINE" inspect --format '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' "$SX_HOME_CONTAINER" | awk '{print $1}')
client() { xmpp_client "$network" "$@"; }
out=$("$ENGINE" exec "$SX_EJ_CONTAINER" dpkg-query -W -f '${Package} ${Version}\n' ejabberd 'ejabberd-mod-*' 2>&1 || true)
sed 's/^/      /' <<<"$out"
check "$EJ is the .deb with ejabberd-mod-apush" grep -q '^ejabberd-mod-apush ' <<<"$out"
for u in carol dave erin frank; do
    "$ENGINE" exec -u ejabberd "$SX_EJ_CONTAINER" /opt/ejabberd-26.12/bin/ejabberdctl register $u $EJ secret-$u >/dev/null 2>&1
done
FEATURE=https://ns.another.im/push/apush/0
check "carol's own account names $FEATURE" \
    grep -qxF "feature $FEATURE" <<<"$(client features $EJ 5223 carol@$EJ secret-carol carol@$EJ 2>&1 || true)"
out=$(client features $EJ 5223 carol@$EJ secret-carol $EJ 2>&1 || true)
check "the domain does not" eval 'grep -qxF "done result" <<<"$out" && ! grep -qF "$FEATURE" <<<"$out"'

erl() {
    "$ENGINE" run --rm --network none --entrypoint sh "$IMAGE" -c 'cd /opt/ejabberd-[0-9]*/bin && e=$(find .. -path "*/bin/erl" -type f | head -1) &&
        b=$(find ../releases -name start_clean.boot | head -1) &&
        "$e" -boot "${b%.boot}" -boot_var RELEASE_LIB ../lib -noshell -pa ../lib/*/ebin -eval "$0"' "$1"
}
read -r pub priv < <(erl '{P, S} = crypto:generate_key(ecdh, x25519),
    io:format("~s ~s~n", [base64:encode(P), base64:encode(S)]), halt().')
fp() { printf '#%s' "$(printf %s "$1" | sha256sum | cut -c1-8)"; }
apushd_log() { "$ENGINE" logs "$SX_APUSHD_CONTAINER" 2>&1; }
pushes() { apushd_log | grep -F 'msg="demo push"' | grep -F "token=$(fp "$1") " | grep -c " kind=$2 " || true; }
kinds() { local k out=; for k in message wake call callend read; do out="$out $k=$(pushes "$1" $k)"; done; echo "$out"; }
summaries() {   # summaries TOKEN: its sealed summaries, opened, one a line
    local list
    list=$(apushd_log | grep -F 'msg="demo push envelope"' | grep -F "token=$(fp "$1") " |
        sed -n 's/.*apushEncrypted="\{0,1\}\([A-Za-z0-9+/=]\{1,\}\).*/<<"\1">>/p' | paste -sd,)
    [ -n "$list" ] || return 0
    erl "[begin <<1, Eph:32/binary, N:12/binary, T:16/binary, C/binary>> = base64:decode(E),
        Sec = crypto:compute_key(ecdh, Eph, base64:decode(<<\"$priv\">>), x25519),
        Prk = crypto:mac(hmac, sha256, <<0:256>>, Sec),
        <<K:32/binary, _/binary>> = crypto:mac(hmac, sha256, Prk, <<\"apush-v2\", 1>>),
        io:format(\"~s~n\", [crypto:crypto_one_time_aead(aes_256_gcm, K, N, C, <<\"apush-v2\">>, T, false)])
        end || E <- [$list]], halt()." 2>/dev/null || true
}

room=talk@conference.$EJ
client fmuc $EJ 5223 frank@$EJ secret-frank $room frank >/dev/null
for u in carol alice; do
    out=$(client pubreg $EJ 5223 $u@$EJ secret-$u "$SX_PUSH_JID" push-module=demo node=tok-$u tag=acct-$u 2>&1 || true)
    secret=$(sed -n 's/^secret: //p' <<<"$out")
    check "$u has a secret of $SX_PUSH_JID over federation" [ -n "$secret" ]
    form=(pushModule=demo "secret=$secret" apushTag=acct-$u)
    [ $u = alice ] || form+=("apushEncryptionPublicKey=$pub" apushCalls=also apushRead=1 "apushMuted=erin@$EJ" "apushMentionsOnly=$room carol")
    out=$(client fenable $EJ 5223 $u@$EJ secret-$u "$SX_PUSH_JID" tok-$u hibernate "roster=dave@$EJ|Dave D." "join=$room/$u" "${form[@]}" 2>&1 || true)
    check "$u's device enables push and hibernates" grep -qxF "push: result" <<<"$out"
done
sleep 2
for u in carol alice; do
    client fsend $EJ 5223 dave@$EJ secret-dave $u@$EJ message receipt chatstate message receipt message >/dev/null
    client fsend $EJ 5223 erin@$EJ secret-erin $u@$EJ message >/dev/null
    client fmuc $EJ 5223 frank@$EJ secret-frank $room frank groupchat "mention:$u" groupchat >/dev/null
done
sleep 25        # the window's trailing push
for u in carol alice; do client fsend $EJ 5223 dave@$EJ secret-dave $u@$EJ propose >/dev/null; done
sleep 3
for u in carol alice; do client fsend $EJ 5223 dave@$EJ secret-dave $u@$EJ retract >/dev/null; done
sleep 3
client fread $EJ 5223 carol@$EJ secret-carol dave@$EJ marker >/dev/null
sleep 4
echo "      our app's (mod_apush):  $(kinds tok-carol)"
echo "      another client's:       $(kinds tok-alice)"
S=$(summaries tok-carol); sed 's/^/        /' <<<"$S"
n() { grep -F "\"chat\":\"$1\"" <<<"$S" | grep -c "\"kind\":\"$2\"" || true; }
check "nothing was refused" eval '! apushd_log | grep -q "refusing a public push"'
check "carol: every push sealed" eval '[ "$(apushd_log | grep -F "msg=\"demo push\"" | grep -F "token=$(fp tok-carol) " | grep -c "sealed=true")" -ge 6 ] && ! apushd_log | grep -F "msg=\"demo push\"" | grep -F "token=$(fp tok-carol) " | grep -q "sealed=false"'
check "carol: dave's three messages are two pushes ($(n dave@$EJ message)), the second counting three, by his name in her roster" \
    eval '[ "$(n dave@$EJ message)" = 2 ] && grep -F "\"count\":3" <<<"$S" | grep -qF "\"name\":\"Dave D.\""'
check "carol: no wake-up ($(pushes tok-carol wake)), nothing from erin, whom she muted" eval '[ "$(pushes tok-carol wake)" = 0 ] && ! grep -qF "erin@" <<<"$S"'
check "carol: of the room the mention alone, flagged ($(n $room message))" eval '[ "$(n $room message)" = 1 ] && grep -F "$room" <<<"$S" | grep -qF "\"mention\":true"'
check "carol: the call, its end, and one read push" eval '[ "$(n dave@$EJ call)$(n dave@$EJ callend)$(n dave@$EJ read)" = 111 ]'
check "alice: notices for messages ($(pushes tok-alice message)), wake-ups for the rest ($(pushes tok-alice wake)), nothing sealed" \
    eval '[ "$(pushes tok-alice message)" -ge 2 ] && [ "$(pushes tok-alice wake)" -ge 1 ] && [ -z "$(summaries tok-alice)" ]'
[ "$fail" = 0 ] || "$ENGINE" logs "$SX_EJ_CONTAINER" 2>&1 | grep -vE 'Accepted|Opened|Closing' | tail -15
exit "$fail"
