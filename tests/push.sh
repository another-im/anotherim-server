#!/usr/bin/env bash
# A push end to end, on the compose deployment `make env` writes: ejabberd
# with mod_apush, apushd in its network namespace with the settings
# make env made plus the demo module, and real clients
# (tests/compose.push.yaml publishes nothing and has apushd log envelopes):
#
#   tests/push.sh      `make test-push`; IMAGE and APUSHD_IMAGE are the images to run
#
# make env is given a made-up Firebase key (PUSH_FCM_KEY), after one it must
# refuse, and must put the FCM module in apushd's settings and keep it there,
# every file of apushd's 0640 (no other user of the host reads them) and
# still apushd's to read, as the rest shows.
# ann puts bob in her roster as "Bob" and enables push with a device key,
# then goes offline; bob writes to her; the envelope apushd receives is
# opened with ann's key and must name Bob, and not hold the text. Then
# mod_apush's push window, set to 15 seconds for the test: three messages
# from bob at once are one push at once (counting 2) and one 15 seconds
# later (counting 4), and nothing after it. Then dave, a stranger, and bob each
# write with the XEP-0172 nick "Mom": dave's push has his address for a name and
# Mom as claimed, bob's the roster's name. Then a room: ann subscribes to
# it (MucSub) with her occupant id from its self-presence and puts it on
# mentions-only; bob's plain message there is no push, his message with a
# XEP-0513 mention of her occupant id is one, its summary saying mention;
# made quiet (apushQuiet), his plain message there is pushed flagged quiet.
# Then bob forges a carbon of a room's mention of her and a XEP-0452
# forward of his own: each pushed as his plain message, no mention.
# Then bob writes to her quietly (https://ns.another.im/hints/0's <silent/>): still one
# push, its sealed summary saying "silent": true, which the plain one before
# did not.
# Then an album in the desktop's XEP-0447 form, a poll's vote and results,
# a live location's move and OMEMO votes with the no-push hint
# (https://ns.another.im/hints/0) beside the
# envelope: one push, for the album's announcement, and none at the
# window's end.
# Then other clients' registrations, at a stand-in App Server: one with a
# secret only (Conversations) and one with no form; bob's call and message
# both reach each of them as mod_push makes the push, and ann's apush
# registration gets the message alone, sealed as before. Also
# checked: no component port is published on the host, apushd connects
# with the deployment's secret, and its Web Push key and FCM module's name
# reach the clients. Last, the read push: ann's registration asks for it
# (apushRead), bob's message is pushed, ann answers him from another
# device, and the registration gets one push of kind read for bob's chat,
# its sealed summary the chat, the account and t only; her second answer none.
# Before it, a subscription request (the user, 2026-11-18: none pushed): ann
# offline, carol (not in her roster) asks to see her presence with a nick
# and a status: one push, its sealed summary of kind subscribe naming carol,
# her nick and status, nothing in the clear; asked again: none; cancelled
# and asked again: none; dave, whom ann blocks, asks: none. Then ann links
# a gateway (a component, telegram.<domain>) that asks for her presence on
# behalf of its contacts: no push for any; a stranger after it: one.
# At the end the sealed wake: ann's phone asks for it (apushSealed), erin's does
# not, both with the room on mentions-only; bob writes there encrypted, with
# the sender's sign (https://ns.another.im/hints/0's <mention any=''/>) 1, 0
# and none.
# Last a room on every message with ann's laptop standing in it: her phone,
# with no session, is told of bob's line once, and never of her own.
# And a phone that falls asleep with a contact's presence unacknowledged, and
# a desktop that is slow to take a room's history.
# Exit status 0 when every check holds; KEEP=1 leaves the project running;
# MOUNT_CONFIG=1 runs this tree's ejabberd.yml on the image.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false   # podman compose's banner on stderr
DOMAIN=push.test
IP=127.0.0.1
state=$root/state/$DOMAIN
project anotherim-push-test
project_free
cd "$root"

push_env() {    # push_env [PUSH_FCM_KEY=...]: make env for this deployment
    make_env IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" "$@" 2>/dev/null
}
fcm_module() { grep -q '"anotherimAndroid": {"type": "google"' "$state/apushd/settings.json"; }

# A made-up Firebase key: a service account's fields around a fresh RSA key.
# apushd loads it at start and calls Google only for a push to an FCM token,
# which this test never registers.
keys=$(mktemp -d)
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$keys/rsa.pem" 2>/dev/null
python3 - "$keys" <<'PY'
import json, sys
d = sys.argv[1]
sa = {"type": "service_account", "project_id": "push-test", "private_key_id": "0",
      "private_key": open(d + "/rsa.pem").read(), "client_email": "apushd@push-test.iam.gserviceaccount.com",
      "token_uri": "https://oauth2.googleapis.com/token"}
json.dump(sa, open(d + "/fcm.json", "w"), indent=2)
json.dump(dict(sa, type="authorized_user"), open(d + "/user.json", "w"), indent=2)
PY
mkdir -p "$state/apushd"
rm -f "$state/apushd/fcm.json"
refused=no
push_env PUSH_FCM_KEY="$keys/user.json" || { [ -e "$state/apushd/fcm.json" ] || refused=yes; }
check "make env refuses an PUSH_FCM_KEY that is not a service account's" [ "$refused" = yes ]
push_env PUSH_FCM_KEY="$keys/fcm.json"
check "make env PUSH_FCM_KEY= copies the key" cmp -s "$keys/fcm.json" "$state/apushd/fcm.json"
check "apushd's settings have the FCM module anotherimAndroid" fcm_module
push_env
check "a make env without PUSH_FCM_KEY keeps the key" cmp -s "$keys/fcm.json" "$state/apushd/fcm.json"
check "and the module" fcm_module
check "apushd's files are no other user's to read (0640, the group apushd's)" \
    eval '[ -z "$(find "$state/apushd" -type f -perm /o+rwx)" ] && [ -z "$(find "$state/apushd" -type f ! -perm 0640)" ]'
rm -rf "$keys"
certs
# the demo module beside the deployment's own: it logs the envelope
python3 - "$state/apushd/settings.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["pushModules"]["demo"] = {"type": "demo"}
json.dump(s, open(sys.argv[1], "w"), indent=2)
PY
export COMPOSE_FILE=compose.yaml:compose/ejabberd.yaml:compose/postgres.yaml:tests/compose.push.yaml
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
ctl() { compose exec -T ejabberd ejabberdctl "$@"; }

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then
        echo "kept: COMPOSE_FILE=$COMPOSE_FILE $COMPOSE --env-file $state/compose.env down -v"
    else
        compose down -v >/dev/null 2>&1 || true
    fi
}
on_exit cleanup

compose_up
for u in ann bob carol dave erin; do
    ctl register "$u" "$DOMAIN" "secret-$u" >/dev/null
done
# a push window of 15 seconds instead of the configuration's 20, for the throttle's case
# (5 were over before a loaded machine had counted the first push)
window=15
sealed_window=45     # and the sealed wake's, instead of 60
# MOUNT_CONFIG=1: this tree's ejabberd.yml on the image, taken by the same reload
[ "${MOUNT_CONFIG:-0}" != 1 ] || compose exec -T ejabberd sh -c 'cat >conf/ejabberd.yml' <ejabberd/ejabberd.yml
compose exec -T ejabberd sh -c "sed -i 's/^    push_window: 20\$/    push_window: $window/; s/^    sealed_window: 60\$/    sealed_window: $sealed_window/' conf/ejabberd.yml &&
    grep -qx '    push_window: $window' conf/ejabberd.yml && ejabberdctl reload_config" >/dev/null
check "mod_apush's push_window set to $window" \
    sh -c "$COMPOSE --env-file '$state/compose.env' exec -T ejabberd grep -qx '    push_window: $window' conf/ejabberd.yml"

# the component port, 5347: for this deployment's containers, on no port of the host
published=$("$ENGINE" port "$(compose ps -q ejabberd)" 2>/dev/null | grep -E '^53(4[78]|5[0-2])/' || true)
check "no component port is published on the host${published:+ ($published)}" [ -z "$published" ]
# apushd retries until ejabberd's component port is up
for _ in $(seq 30); do
    compose logs apushd 2>&1 | grep 'msg=connected' >/dev/null && break
    sleep 1
done
check "apushd connected as push.$DOMAIN" sh -c "$COMPOSE --env-file '$state/compose.env' logs apushd 2>&1 | grep 'msg=connected' >/dev/null"

# Erlang in ejabberd's container: the device's key, and opening an envelope
erl() {
    compose exec -T ejabberd sh -c 'cd /opt/ejabberd-[0-9]*/bin && e=$(find .. -path "*/bin/erl" -type f | head -1) &&
        b=$(find ../releases -name start_clean.boot | head -1) &&
        "$e" -boot "${b%.boot}" -boot_var RELEASE_LIB ../lib -noshell -pa ../lib/*/ebin -eval "$0"' "$1"
}
read -r pub priv < <(erl '{P, S} = crypto:generate_key(ecdh, x25519),
    io:format("~s ~s~n", [base64:encode(P), base64:encode(S)]), halt().')

client() { xmpp_client "container:$(compose ps -q ejabberd 2>/dev/null)" "$@"; }
out=$(client push localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" Bob "push.$DOMAIN" tok-1 \
    pushModule=demo "apushEncryptionPublicKey=$pub" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "ann enabled push" grep -qxF enabled <<<"$out"
check "apushd's Web Push key (https://ns.another.im/push/webpush/0) reaches her" grep -qxF "webpush key: yes" <<<"$out"
check "and its FCM module's name (https://ns.another.im/push/fcm/0)" grep -qxF "fcm module: anotherimAndroid" <<<"$out"
client send localhost 5223 "bob@$DOMAIN" secret-bob "ann@$DOMAIN" "hello ann" >/dev/null

envelopes() {   # the envelopes apushd's demo module logged, one per line
    compose logs --no-log-prefix apushd 2>&1 | sed -n 's/.*msg="demo push envelope" \(token=[^ ]* \)\{0,1\}apushEncrypted="\{0,1\}\([A-Za-z0-9+/=]*\)"\{0,1\}$/\2/p'
}
opened() {      # opened ENVELOPE: the summary in it, opened with ann's key
    erl "<<1, Eph:32/binary, N:12/binary, T:16/binary, C/binary>> = base64:decode(<<\"$1\">>),
    Sec = crypto:compute_key(ecdh, Eph, base64:decode(<<\"$priv\">>), x25519),
    Prk = crypto:mac(hmac, sha256, <<0:256>>, Sec),
    <<K:32/binary, _/binary>> = crypto:mac(hmac, sha256, Prk, <<\"apush-v2\", 1>>),
    io:format(\"~s~n\", [crypto:crypto_one_time_aead(aes_256_gcm, K, N, C, <<\"apush-v2\">>, T, false)]),
    halt()." 2>/dev/null || true
}
for _ in $(seq 20); do
    compose logs apushd 2>&1 | grep 'demo push envelope' >/dev/null && break
    sleep 1
done
envelope=$(envelopes | tail -1)
check "apushd got a sealed push" [ -n "$envelope" ]
summary=$(opened "$envelope")
echo "      the summary: $summary"
check "it is a message from bob" grep -q "\"chat\":\"bob@$DOMAIN\"" <<<"$summary"
check "it names him as ann's roster does" grep -q '"name":"Bob"' <<<"$summary"
check "it is the first from him" grep -q '"count":1' <<<"$summary"
check "it is for ann" grep -q "\"account\":\"ann@$DOMAIN\"" <<<"$summary"
check "the message's text is not in it" bash -c '! grep -q "hello ann" <<<"$0"' "$summary"
check "and it says nothing of silent" bash -c '! grep -q "\"silent\"" <<<"$0"' "$summary"

# The push window: the first message's has closed with nothing held; a
# burst of three is one push at once and the latest at the window's end.
sleep $((window + 1))
before=$(envelopes | wc -l)
client send localhost 5223 "bob@$DOMAIN" secret-bob "ann@$DOMAIN" "one" "two" "three" >/dev/null
sleep 1
now=$(envelopes | wc -l)
check "three messages at once: one push at once ($((now - before)))" [ "$((now - before))" = 1 ]
summary=$(opened "$(envelopes | tail -1)")
echo "      its summary: ${summary:-nothing could be opened}"
check "counting two" grep -q '"count":2' <<<"$summary"
for _ in $(seq $((window + 10))); do
    [ "$(envelopes | wc -l)" -gt "$now" ] && break
    sleep 1
done
sleep $((window + 1))
after=$(envelopes | wc -l)
check "and one more at the window's end, and no other ($((after - now)))" [ "$((after - now))" = 1 ]
trailing=$(opened "$(envelopes | tail -1)")
echo "      the trailing summary: $trailing"
check "the trailing push counts four" grep -q '"count":4' <<<"$trailing"

# A name the sender gives themselves (XEP-0172) is no name of ann's: dave,
# not in her roster, as "Mom"; then bob, whom she calls Bob, as "Mom" too.
claims() {      # claims USER ID [CONTENT]: USER writes to ann with the nick Mom; $said is the push's summary
    before=$(envelopes | wc -l)
    client raw localhost 5223 "$1@$DOMAIN" "secret-$1" \
        "<message to='ann@$DOMAIN' type='chat' id='$2'>${3:-<body>it is me</body>}<nick xmlns='http://jabber.org/protocol/nick'>Mom</nick></message>" >/dev/null
    for _ in $(seq 20); do
        [ "$(envelopes | wc -l)" = "$before" ] || break
        sleep 1
    done
    said=$(opened "$(envelopes | tail -1)")
    echo "      the summary: $said"
}
names() {       # names SUMMARY ID NAME CLAIMED: whether the push for the message ID says these
    python3 -c '
import json, sys
s = json.loads(sys.argv[1])
assert (s["id"], s.get("name"), s.get("claimed", "")) == tuple(sys.argv[2:])
' "$@"
}
claims dave mom-1
check "a stranger who says he is Mom: the push names his address, Mom is only claimed" names "$said" mom-1 "dave@$DOMAIN" Mom
sleep $((window + 1))
claims bob mom-2
check "a contact who says so: the roster's name alone" names "$said" mom-2 Bob ""
sleep $((window + 1))
client push localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" Bob "push.$DOMAIN" tok-1 \
    pushModule=demo "apushEncryptionPublicKey=$pub" apushCalls=also >/dev/null 2>&1
claims dave mom-3 "<propose xmlns='urn:xmpp:jingle-message:0' id='mom-call'><description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/></propose>"
check "a stranger's call: the same" names "$said" mom-call "dave@$DOMAIN" Mom

# A mentions-only room: a plain message is no push, a XEP-0513 mention of
# ann's occupant id is one, flagged.
room=talk@conference.$DOMAIN
out=$(client room localhost 5223 "ann@$DOMAIN" secret-ann "$room" Ann 2>&1 || true)
echo "$out" | sed 's/^/      /'
occupant=$(sed -n 's/^occupant id: //p' <<<"$out")
check "ann is subscribed to $room, her occupant id known" \
    bash -c '[ -n "$0" ] && [ "$0" != none ] && grep -qxF subscribed <<<"$1"' "$occupant" "$out"
client push localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" Bob "push.$DOMAIN" tok-1 \
    pushModule=demo "apushEncryptionPublicKey=$pub" "apushMentionsOnly=$room Ann" >/dev/null 2>&1
before=$(envelopes | wc -l)
client groupchat localhost 5223 "bob@$DOMAIN" secret-bob "$room" bob "nothing here" >/dev/null
sleep 3
check "a plain message in the mentions-only room: no push ($(($(envelopes | wc -l) - before)))" \
    [ "$(envelopes | wc -l)" = "$before" ]
client groupchat localhost 5223 "bob@$DOMAIN" secret-bob "$room" bob "look" "$occupant" >/dev/null
for _ in $(seq 10); do
    [ "$(envelopes | wc -l)" -gt "$before" ] && break
    sleep 1
done
check "a XEP-0513 mention of her occupant id: one push ($(($(envelopes | wc -l) - before)))" \
    [ "$(($(envelopes | wc -l) - before))" = 1 ]
mentioned=$(opened "$(envelopes | tail -1)")
echo "      the mention's summary: $mentioned"
check "it is the room's, flagged mention" \
    bash -c 'grep -q "\"chat\":\"$1\"" <<<"$0" && grep -q "\"mention\":true" <<<"$0"' "$mentioned" "$room"
check "its nick is the occupant's, nothing is claimed" python3 -c '
import json, sys
s = json.loads(sys.argv[1])
assert s["nick"] == "bob" and "claimed" not in s
' "$mentioned"

# The room made quiet (libtacky 1.3's quiet level, apushQuiet): a plain
# message is pushed, flagged quiet and silent, no mention.
client push localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" Bob "push.$DOMAIN" tok-1 \
    pushModule=demo "apushEncryptionPublicKey=$pub" "apushQuiet=$room Ann" >/dev/null 2>&1
sleep $((window + 1))
before=$(envelopes | wc -l)
client groupchat localhost 5223 "bob@$DOMAIN" secret-bob "$room" bob "quiet please" >/dev/null
for _ in $(seq 10); do
    [ "$(envelopes | wc -l)" -gt "$before" ] && break
    sleep 1
done
check "a plain message in the quiet room: one push ($(($(envelopes | wc -l) - before)))" \
    [ "$(($(envelopes | wc -l) - before))" = 1 ]
hushed=$(opened "$(envelopes | tail -1)")
echo "      the quiet room's summary: $hushed"
check "it is the room's, flagged quiet and silent, no mention" \
    bash -c 'grep -q "\"chat\":\"$1\"" <<<"$0" && grep -q "\"quiet\":true" <<<"$0" && grep -q "\"silent\":true" <<<"$0" && ! grep -q "\"mention\"" <<<"$0"' "$hushed" "$room"

# Forgeries (review RV-SRV-MUX H2, M1): bob sends ann a carbon of a room's
# message mentioning her, and a XEP-0452 forward of his own "room" message;
# each outer stanza has a body of its own. A carbon not from ann's own bare
# JID is not opened and a forward not from a room's JID is not read, so each
# is pushed as bob's plain message: his chat, no mention.
forged_mention="<message xmlns='jabber:client' from='$room/carol' to='ann@$DOMAIN' type='groupchat'><body>Ann!</body><mention xmlns='urn:xmpp:mentions:0' jid='ann@$DOMAIN'/></message>"
for forgery in \
    "<message to='ann@$DOMAIN' type='chat' id='forged-carbon'><body>carbon</body><received xmlns='urn:xmpp:carbons:2'><forwarded xmlns='urn:xmpp:forward:0'>$forged_mention</forwarded></received></message>" \
    "<message to='ann@$DOMAIN' type='chat' id='forged-mmn'><body>mmn</body><mentions xmlns='urn:xmpp:mmn:0'><forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:client' from='bob@$DOMAIN/x' type='groupchat'><body>Ann!</body></message></forwarded></mentions></message>"; do
    sleep $((window + 1))
    before=$(envelopes | wc -l)
    client raw localhost 5223 "bob@$DOMAIN" secret-bob "$forgery" >/dev/null
    for _ in $(seq 10); do
        [ "$(envelopes | wc -l)" -gt "$before" ] && break
        sleep 1
    done
    kind=$(sed -n "s/.* id='forged-\([a-z]*\)'.*/\1/p" <<<"$forgery")
    check "a forged $kind from bob: one push ($(($(envelopes | wc -l) - before)))" [ "$(($(envelopes | wc -l) - before))" = 1 ]
    forged=$(opened "$(envelopes | tail -1)")
    echo "      the forged $kind's summary: $forged"
    check "it is bob's chat, no room's, no mention" \
        bash -c 'grep -q "\"chat\":\"$1\"" <<<"$0" && ! grep -q "\"mention\"" <<<"$0"' "$forged" "bob@$DOMAIN"
done

# A message sent quietly: pushed all the same (the design of 2026-10-26:
# a quiet notification, not none), the sealed summary saying so for the
# device to post it without sound; nothing of it in the clear.
sleep $((window + 1))
before=$(envelopes | wc -l)
client quiet localhost 5223 "bob@$DOMAIN" secret-bob "ann@$DOMAIN" "good night" >/dev/null
for _ in $(seq 10); do
    [ "$(envelopes | wc -l)" -gt "$before" ] && break
    sleep 1
done
check "a message sent quietly: one push ($(($(envelopes | wc -l) - before)))" \
    [ "$(($(envelopes | wc -l) - before))" = 1 ]
quietly=$(opened "$(envelopes | tail -1)")
echo "      the quiet message's summary: $quietly"
check "it is bob's, flagged silent, without its text" \
    bash -c 'grep -q "\"chat\":\"$1\"" <<<"$0" && grep -q "\"silent\":true" <<<"$0" && ! grep -q "good night" <<<"$0"' "$quietly" "bob@$DOMAIN"
check "apushd saw nothing of it in the clear" bash -c '! grep -qi silent <<<"$0"' "$(compose logs apushd 2>&1)"

# An album (the body-less announcement, two source attachments, a caption),
# a poll's vote and results correction, a live location's move and an
# OMEMO-wrapped vote carrying <no-push xmlns='https://ns.another.im/hints/0'/> (the
# user, 2026-10-26: one push per album; votes, results and moves none),
# then a correction, a retraction and a reaction, each with a body (the
# user, 2026-11-06: "72 new messages" named after who edited): one push,
# the announcement's, and nothing held for the window's end.
sleep $((window + 1))
before=$(envelopes | wc -l)
client kinds localhost 5223 "bob@$DOMAIN" secret-bob "ann@$DOMAIN" >/dev/null
for _ in $(seq 10); do
    [ "$(envelopes | wc -l)" -gt "$before" ] && break
    sleep 1
done
sleep $((window + 2))
check "an album, a vote, poll results, a live-location move, an OMEMO vote with the hint, an edit, a retraction, a reaction: one push ($(($(envelopes | wc -l) - before)))" \
    [ "$(($(envelopes | wc -l) - before))" = 1 ]
album=$(opened "$(envelopes | sed -n "$((before + 1))p")")
echo "      the album's summary: $album"
check "it is bob's message, the announcement" \
    bash -c 'grep -q "\"chat\":\"$1\"" <<<"$0" && grep -q "\"kind\":\"message\"" <<<"$0" && grep -q "\"id\":\"album-1\"" <<<"$0"' "$album" "bob@$DOMAIN"

# Other clients' registrations are mod_push's alone: a Conversations-style
# enable (publish-options with only a secret) and one with no form at all,
# at a stand-in App Server (mux.<domain>, a component, the group rooms
# off here). bob calls ann, then
# writes to her: each of the two gets both pushes as mod_push makes them,
# the publish-options as sent and nothing of mod_apush's: for the call no
# form, for the message one with the configuration's fixed text and nothing
# else, no sender and no word of it; ann's apush registration (no apushCalls)
# gets the message, sealed as before, and not the call.
own() { sed -n "s/^EJABBERD_MACRO_$1={[^:]*: {password: \([A-Za-z0-9]*\)}.*/\1/p" "$state/secrets.env"; }
p2log=$(mktemp)
client appserver 127.0.0.1 5348 "mux.$DOMAIN" "$(own MUX_COMPONENT)" 1800 >"$p2log" 2>&1 &
p2=$!
for _ in $(seq 20); do grep -qxF ready "$p2log" && break; sleep 1; done
check "a stand-in App Server connected as mux.$DOMAIN" grep -qxF ready "$p2log"
out=$(client push localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" Bob "mux.$DOMAIN" conversations-1 \
    secret=s3cr3t 2>&1 || true)
check "ann enabled push at p2 with a secret only" grep -qxF enabled <<<"$out"
out=$(client push localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" Bob "mux.$DOMAIN" noform-1 - 2>&1 || true)
check "and with no form" grep -qxF enabled <<<"$out"
sleep $((window + 1))
before=$(envelopes | wc -l)
client call localhost 5223 "bob@$DOMAIN" secret-bob "ann@$DOMAIN" >/dev/null
client send localhost 5223 "bob@$DOMAIN" secret-bob "ann@$DOMAIN" "hello again" >/dev/null
for _ in $(seq 15); do
    [ "$(grep -c '^publish ' "$p2log")" -ge 4 ] && [ "$(envelopes | wc -l)" -gt "$before" ] && break
    sleep 1
done
sleep 2
sed 's/^/      /' "$p2log"
plainly() {     # plainly WHO: its two publishes, one with no form, one with the stand-in body alone
    [ "$(grep -c "^publish ${1%% *} " "$p2log")" = 2 ] && grep -qxF "publish $1 notification: none" "$p2log" &&
        grep -qxE "publish $1 notification: (FORM_TYPE=urn:xmpp:push:summary,)?last-message-body=New message" "$p2log"
}
check "the secret-only registration: the call and the message ($(grep -c '^publish conversations-1 ' "$p2log"))" \
    plainly "conversations-1 options: FORM_TYPE=http://jabber.org/protocol/pubsub#publish-options,secret=s3cr3t"
check "the form-less registration: the call and the message ($(grep -c '^publish noform-1 ' "$p2log"))" \
    plainly "noform-1 options: none"
check "nothing of mod_apush's reaches p2" bash -c '! grep -q apush "$0"' "$p2log"
check "the apush registration: the message only ($(($(envelopes | wc -l) - before)))" \
    [ "$(($(envelopes | wc -l) - before))" = 1 ]
again=$(opened "$(envelopes | tail -1)")
check "sealed as before, a message from bob" \
    bash -c 'grep -q "\"kind\":\"message\"" <<<"$0" && grep -q "\"chat\":\"$1\"" <<<"$0"' "$again" "bob@$DOMAIN"
kill "$p2" 2>/dev/null || true
wait "$p2" 2>/dev/null || true
rm -f "$p2log"

# A subscription request to ann, offline: one push of kind subscribe;
# the same request again, or cancelled and asked again, none; a blocked
# sender's none. Before the read push: ann writes there, and her grace
# period would hold the request.
sleep $((window + 1))
before=$(envelopes | wc -l)
client subscribe localhost 5223 "carol@$DOMAIN" secret-carol "ann@$DOMAIN" subscribe Carol "Carol from work" >/dev/null
for _ in $(seq 10); do
    [ "$(envelopes | wc -l)" -gt "$before" ] && break
    sleep 1
done
check "carol's subscription request: one push ($(($(envelopes | wc -l) - before)))" [ "$(($(envelopes | wc -l) - before))" = 1 ]
asked=$(opened "$(envelopes | tail -1)")
echo "      the request's summary: $asked"
check "kind subscribe, carol's, her nick and status" python3 -c '
import json, sys
assert json.loads(sys.argv[1]) == {"v": 2, "kind": "subscribe", "account": "ann@" + sys.argv[3], "chat": sys.argv[2],
                                   "name": sys.argv[2], "claimed": "Carol", "status": "Carol from work"}
' "$asked" "carol@$DOMAIN" "$DOMAIN"
check "apushd saw nothing of it in the clear" bash -c '! grep -q "Carol from work" <<<"$0"' "$(compose logs apushd 2>&1)"
now=$(envelopes | wc -l)
client subscribe localhost 5223 "carol@$DOMAIN" secret-carol "ann@$DOMAIN" subscribe - - >/dev/null
sleep 3
check "asked again: no push ($(($(envelopes | wc -l) - now)))" [ "$(envelopes | wc -l)" = "$now" ]
client subscribe localhost 5223 "carol@$DOMAIN" secret-carol "ann@$DOMAIN" unsubscribe - - >/dev/null
client subscribe localhost 5223 "carol@$DOMAIN" secret-carol "ann@$DOMAIN" subscribe - - >/dev/null
sleep 3
check "cancelled and asked again: no push ($(($(envelopes | wc -l) - now)))" [ "$(envelopes | wc -l)" = "$now" ]
out=$(client block localhost 5223 "ann@$DOMAIN" secret-ann "dave@$DOMAIN" 2>&1 || true)
check "ann blocks dave" grep -qxF result <<<"$out"
client subscribe localhost 5223 "dave@$DOMAIN" secret-dave "ann@$DOMAIN" subscribe Dave "let me in" >/dev/null
sleep 3
check "a blocked sender's request: no push ($(($(envelopes | wc -l) - now)))" [ "$(envelopes | wc -l)" = "$now" ]

# A gateway linked (FR-SV M1, r14): ann asks telegram.$DOMAIN, a component
# here, for its presence; it says subscribed, asks for hers, then asks on
# behalf of each of its contacts, as tackygram does at a link while the
# phone's app is killed. Her client approves those with no question
# (libtacky's TransportAsks): no push for any. A stranger after it: one.
client subscribe localhost 5223 "ann@$DOMAIN" secret-ann "telegram.$DOMAIN" subscribe - - >/dev/null
contacts=12
out=$(client gateway localhost 5350 "telegram.$DOMAIN" "$(own TELEGRAM_COMPONENT)" "ann@$DOMAIN" $contacts 2>&1 || true)
check "the gateway asked for ann's presence for $contacts contacts" grep -qxF "asked $contacts" <<<"$out"
item=$(ctl get_roster ann "$DOMAIN" 2>/dev/null | grep -F "telegram.$DOMAIN" | head -1 || true)
check "ann's roster has the gateway at to ($item)" grep -qw to <<<"$item"
sleep 3
check "the gateway's $contacts requests: no push ($(($(envelopes | wc -l) - now)))" [ "$(envelopes | wc -l)" = "$now" ]
client subscribe localhost 5223 "erin@$DOMAIN" secret-erin "ann@$DOMAIN" subscribe Erin - >/dev/null
for _ in $(seq 10); do
    [ "$(envelopes | wc -l)" -gt "$now" ] && break
    sleep 1
done
check "a stranger's request after it: one push ($(($(envelopes | wc -l) - now)))" [ "$(($(envelopes | wc -l) - now))" = 1 ]
check "kind subscribe, erin's" python3 -c '
import json, sys
s = json.loads(sys.argv[1])
assert (s["kind"], s["chat"], s.get("name"), s.get("claimed")) == ("subscribe", sys.argv[2], sys.argv[2], "Erin")
' "$(opened "$(envelopes | tail -1)")" "erin@$DOMAIN"

# The read push (the user, 2026-11-06: a notice on a frozen or killed phone
# stays though the chat was read elsewhere): ann's registration asks for
# read pushes (apushRead=1, as the Android app sends it); bob writes to her
# and it is pushed; ann answers him from another device (writing is
# reading): the registration gets one push of kind read for bob's chat,
# sealed, the chat, the account and the read's server time (t) in it and
# nothing else. Her second
# answer: none, nothing was pushed since.
out=$(client push localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" Bob "push.$DOMAIN" tok-1 \
    pushModule=demo "apushEncryptionPublicKey=$pub" apushRead=1 2>&1 || true)
check "ann enabled push asking for read pushes" grep -qxF enabled <<<"$out"
sleep $((window + 1))
before=$(envelopes | wc -l)
client send localhost 5223 "bob@$DOMAIN" secret-bob "ann@$DOMAIN" "are you there?" >/dev/null
for _ in $(seq 10); do
    [ "$(envelopes | wc -l)" -gt "$before" ] && break
    sleep 1
done
check "bob's message: one push ($(($(envelopes | wc -l) - before)))" [ "$(($(envelopes | wc -l) - before))" = 1 ]
client send localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" "yes, on the desktop" >/dev/null
for _ in $(seq 10); do
    [ "$(envelopes | wc -l)" -gt "$((before + 1))" ] && break
    sleep 1
done
check "ann answers from another device: one more push ($(($(envelopes | wc -l) - before - 1)))" \
    [ "$(($(envelopes | wc -l) - before - 1))" = 1 ]
readpush=$(opened "$(envelopes | tail -1)")
echo "      the read push's summary: $readpush"
check "it is a read push for bob's chat, the read's server time, nothing else in it" python3 -c '
import json, sys, time
s = json.loads(sys.argv[1])
t = s.pop("t")
assert isinstance(t, int) and abs(t - time.time() * 1000) < 120000, t
assert s == {"v": 2, "kind": "read", "account": "ann@" + sys.argv[3], "chat": sys.argv[2]}
' "$readpush" "bob@$DOMAIN" "$DOMAIN"
now=$(envelopes | wc -l)
client send localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" "still here" >/dev/null
sleep 3
check "her second answer: no push ($(($(envelopes | wc -l) - now)))" [ "$(envelopes | wc -l)" = "$now" ]

# The grace period between ann's devices (tests/cluster.sh has the same
# across nodes): her laptop writes bob; what he writes meanwhile is held
# while the laptop is there, and is one push, counting two, when it leaves
# (90 seconds: on a busy machine bob's client took over 30 to start).
sleep $((window + 1))
holdlog=$(mktemp)
out=$(client push localhost 5223 "dave@$DOMAIN" secret-dave "bob@$DOMAIN" Bob "push.$DOMAIN" tok-dave \
    pushModule=demo "apushEncryptionPublicKey=$pub" 2>&1 || true)
check "dave's phone enabled push" grep -qxF enabled <<<"$out"
client hold localhost 5223 "dave@$DOMAIN" secret-dave 90 \
    "<message to='bob@$DOMAIN' type='chat' id='h1'><body>on the laptop</body></message>" >"$holdlog" 2>&1 &
wait_for 30 grep -qxF ready "$holdlog" || true
before=$(envelopes | wc -l)
client send localhost 5223 "bob@$DOMAIN" secret-bob "dave@$DOMAIN" "one" "two" >/dev/null
sleep 4
check "dave's laptop is there, bob writes twice: no push ($(($(envelopes | wc -l) - before)))" \
    eval '! grep -qxF closed "$holdlog" && [ "$(envelopes | wc -l)" = "$before" ]'
wait_for 100 grep -qxF closed "$holdlog" || true
sleep $((window + 5))
check "the laptop gone: one push ($(($(envelopes | wc -l) - before)))" [ "$(($(envelopes | wc -l) - before))" = 1 ]
check "counting two" grep -q '"count":2' <<<"$(opened "$(envelopes | tail -1)")"
rm -f "$holdlog"
# three messages of three sessions of bob's at once: one push, and one at
# the window's end
sleep $((window + 1))
before=$(envelopes | wc -l)
burst=()
for n in 1 2 3; do client send localhost 5223 "bob@$DOMAIN" secret-bob "dave@$DOMAIN" "burst $n" >/dev/null & burst+=($!); done
wait "${burst[@]}" || true
sleep $((window + 6))
check "three sessions' messages at once: two pushes, the second at the window's end ($(($(envelopes | wc -l) - before)))" \
    [ "$(($(envelopes | wc -l) - before))" = 2 ]

# The sealed wake. What an encrypted line in a mentions-only room says the
# server cannot read: ann's phone, which asked for it, is woken at once when
# the sender says that somebody is mentioned (a correction too), never when he
# says nobody, and by a line with no word of it at once and once more at the
# window's end; erin's phone, which did not ask, is not.
out=$(client push localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" Bob "push.$DOMAIN" tok-1 \
    pushModule=demo "apushEncryptionPublicKey=$pub" apushSealed=1 "apushMentionsOnly=$room Ann" 2>&1 || true)
check "ann enabled push asking for sealed wakes" grep -qxF enabled <<<"$out"
client room localhost 5223 "erin@$DOMAIN" secret-erin "$room" Erin >/dev/null 2>&1
client push localhost 5223 "erin@$DOMAIN" secret-erin "bob@$DOMAIN" Bob "push.$DOMAIN" tok-erin \
    pushModule=demo "apushEncryptionPublicKey=$pub" "apushMentionsOnly=$room Erin" >/dev/null 2>&1
sealed_line() {     # sealed_line ID CHILDREN: bob's encrypted line in the room
    echo "<message to='$room' type='groupchat' id='$1'><body>[encrypted]</body><encrypted xmlns='urn:xmpp:omemo:2'><header sid='1'/><payload>eA==</payload></encrypted>$2<store xmlns='urn:xmpp:hints'/></message>"
}
sign() { echo "<mention xmlns='https://ns.another.im/hints/0' any='$1'/>"; }
says() { client roomraw localhost 5223 "bob@$DOMAIN" secret-bob "$room" bob "$@" >/dev/null; }
whose=ann
is_sealed() {       # is_sealed SUMMARY ID ANY [CHAT]: the summary, $whose, and nothing else in it
    WHOSE=$whose python3 -c '
import json, os, sys
s = json.loads(sys.argv[1])
assert isinstance(s.pop("t"), int)
want = {"v": 2, "kind": "sealed", "account": os.environ["WHOSE"] + "@" + sys.argv[2], "id": sys.argv[3], "any": sys.argv[4] == "true"}
if len(sys.argv) > 5:
    want["chat"] = sys.argv[5]
assert s == want, s
' "$1" "$DOMAIN" "${@:2}"
}
sleep $((window + 1))
before=$(envelopes | wc -l)
says "$(sealed_line s-one "$(sign 1)")"
wait_for 10 eval '[ "$(envelopes | wc -l)" -gt "$before" ]' || true
sleep 2
check "a line whose sender says somebody is mentioned: one push ($(($(envelopes | wc -l) - before)))" [ "$(($(envelopes | wc -l) - before))" = 1 ]
sealed=$(opened "$(envelopes | tail -1)")
echo "      its summary: $sealed"
check "kind sealed, the line's id, the room" is_sealed "$sealed" s-one true "$room"
signed_size=$(envelopes | tail -1 | wc -c)
check "apushd passed it on, as a wake-up or (0.6.0-rc2 on) a sealed one" grep -qE 'msg="demo push".*kind=(wake|sealed) sealed=true' <<<"$(compose logs --no-log-prefix apushd 2>&1 | grep 'msg="demo push"' | tail -1)"
before=$(envelopes | wc -l)
says "$(sealed_line s-edit "<replace xmlns='urn:xmpp:message-correct:0' id='s-one'/>$(sign 1)")"
wait_for 10 eval '[ "$(envelopes | wc -l)" -gt "$before" ]' || true
check "a correction with the same: one push ($(($(envelopes | wc -l) - before)))" [ "$(($(envelopes | wc -l) - before))" = 1 ]
before=$(envelopes | wc -l)
says "$(sealed_line s-nobody "$(sign 0)")"
sleep 3
check "a line that mentions nobody: no push ($(($(envelopes | wc -l) - before)))" [ "$(envelopes | wc -l)" = "$before" ]
says "$(sealed_line s-first "")" "$(sealed_line s-second "")" "$(sealed_line s-third "")"
wait_for 10 eval '[ "$(envelopes | wc -l)" -gt "$before" ]' || true
n=$(($(envelopes | wc -l) - before))
check "three lines with no word of it: one push at once ($n)" [ "$n" = 1 ]
first=$(envelopes | sed -n "$((before + 1))p")
check "its envelope as long as the signed one's ($signed_size)" [ "$(wc -c <<<"$first")" = "$signed_size" ]
check "the first line's, no room named" is_sealed "$(opened "$first")" s-first false
wait_for $((sealed_window + 10)) eval '[ "$(($(envelopes | wc -l) - before))" -gt 1 ]' || true
sleep $((sealed_window + 2))
n=$(($(envelopes | wc -l) - before))
check "one more at the window's end, and no other ($n)" [ "$n" = 2 ]
check "the newest line's" is_sealed "$(opened "$(envelopes | sed -n "$((before + 2))p")")" s-third false
erins=0
for e in $(envelopes | tail -4); do grep -q "\"account\":\"erin@" <<<"$(opened "$e")" && erins=$((erins + 1)); done
check "erin's phone, which did not ask: no push ($erins)" [ "$erins" = 0 ]
# while apushd is away: held, one wake when it is back
before=$(envelopes | wc -l)
compose stop -t 2 apushd >/dev/null 2>&1
says "$(sealed_line s-away-1 "$(sign 1)")" "$(sealed_line s-away-2 "$(sign 1)")"
sleep 5
compose start apushd >/dev/null 2>&1
wait_for 60 eval '[ "$(envelopes | wc -l)" -gt "$before" ]' || true
sleep 8
n=$(($(envelopes | wc -l) - before))
check "two lines signed while apushd was away: one push when it is back ($n)" [ "$n" = 1 ]
check "the newer one's" is_sealed "$(opened "$(envelopes | tail -1)")" s-away-2 true "$room"
check "the server's log does not tell a line that mentions somebody from another" \
    bash -c '! grep -qE "apushSealed|[{]sealed,(true|false)|\"any\"" <<<"$0"' "$(compose logs --tail 400 ejabberd 2>&1)"

# A desktop left on in a room (the app's emulator, 2026-12-25): a room gives a
# member no copy while any device of his is an occupant, and the phone, its
# session ended, was silent. The room in her bookmarks, on every message.
client push localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" Bob "push.$DOMAIN" tok-1 \
    pushModule=demo "apushEncryptionPublicKey=$pub" >/dev/null 2>&1
client raw localhost 5223 "ann@$DOMAIN" secret-ann "<iq type='set' id='bm'><pubsub xmlns='http://jabber.org/protocol/pubsub'><publish node='urn:xmpp:bookmarks:1'><item id='$room'><conference xmlns='urn:xmpp:bookmarks:1' name='Talk' autojoin='true'/></item></publish></pubsub></iq>" >/dev/null
holdlog=$(mktemp)
client hold localhost 5223 "ann@$DOMAIN" secret-ann 150 "<presence to='$room/Ann'><x xmlns='http://jabber.org/protocol/muc'/></presence>" +3 \
    "+90" "<message to='$room' type='groupchat' id='ann-own'><body>from the laptop</body></message>" >"$holdlog" 2>&1 &
wait_for 60 grep -qxF ready "$holdlog" || true
sleep 4
before=$(envelopes | wc -l)
says "<message to='$room' type='groupchat' id='room-line'><body>anybody there?</body></message>"
wait_for 10 eval '[ "$(envelopes | wc -l)" -gt "$before" ]' || true
sleep 2
n=$(($(envelopes | wc -l) - before))
check "ann's laptop stands in the room, bob writes: one push to her phone ($n)" eval '[ "$n" = 1 ] && ! grep -qxF closed "$holdlog"'
told=$(opened "$(envelopes | tail -1)")
echo "      its summary: $told"
check "the line's, the room by its bookmark's name" \
    bash -c 'grep -q "\"id\":\"room-line\"" <<<"$0" && grep -q "\"name\":\"Talk\"" <<<"$0"' "$told"
wait_for 160 grep -qxF sent "$holdlog" || true
sleep $((window + 3))
n=$(($(envelopes | wc -l) - before))
check "ann writes there from the laptop: no push of her own line ($n)" eval '[ "$n" = 1 ] && grep -qxF sent "$holdlog"'
rm -f "$holdlog"

# A desktop signs in and enters a room with an old mention in its history,
# and is busy: nothing is acknowledged for longer than unacked_message. The
# phone is not woken for the old line (it was, 2026-12-25); for a new one it
# is. What the server remembers of the lines told is cleared, as after ten
# minutes. (Gina, in a room of hers and bob's: ann wrote from her laptop just
# now, which holds her phone.)
whose=gina room=old@conference.$DOMAIN
node_eval() {   # an Erlang expression on stdin, in the server
    compose exec -T ejabberd sh -c '. /opt/ejabberd/conf/ejabberdctl.cfg
        $(ls -d /opt/ejabberd-*/erts-*/bin)/erl_call -sname "$ERLANG_NODE" -c "$(cat ~/.erlang.cookie)" -e' 2>&1
}
ctl register gina "$DOMAIN" secret-gina >/dev/null
client room localhost 5223 "gina@$DOMAIN" secret-gina "$room" Gina >/dev/null 2>&1 || true
client push localhost 5223 "gina@$DOMAIN" secret-gina "bob@$DOMAIN" Bob "push.$DOMAIN" tok-gina \
    pushModule=demo apushSealed=1 "apushMentionsOnly=$room Gina" "apushEncryptionPublicKey=$pub" >/dev/null 2>&1
says "$(sealed_line s-old "$(sign 1)")"
wait_for 20 eval 'is_sealed "$(opened "$(envelopes | tail -1)")" s-old true "$room"' || true
check "a mention, nobody of gina's there: her phone is woken" is_sealed "$(opened "$(envelopes | tail -1)")" s-old true "$room"
sleep $((sealed_window + 3))
echo 'ets_cache:clear(apush_told).' | node_eval >/dev/null
before=$(envelopes | wc -l)
deaflog=$(mktemp)
client deaf localhost 5223 "gina@$DOMAIN" secret-gina "$room/Gina" 40 >"$deaflog" 2>&1 &
wait_for 30 grep -qxF entered "$deaflog" || true
sleep 9
n=$(($(envelopes | wc -l) - before))
check "her desktop enters, is sent the old line and acknowledges nothing for nine seconds: no push ($n)" \
    eval '[ "$n" = 0 ] && grep -qxF "history: s-old" "$deaflog" && ! grep -qxF left "$deaflog"'
says "$(sealed_line s-new "$(sign 1)")"
wait_for 20 eval '[ "$(envelopes | wc -l)" -gt "$before" ]' || true
sleep 7
n=$(($(envelopes | wc -l) - before))
check "a new mention behind it: one push ($n)" eval '[ "$n" = 1 ] && ! grep -qxF left "$deaflog"'
check "the new line's" is_sealed "$(opened "$(envelopes | tail -1)")" s-new true "$room"
# Not checked, for 202612.2: she signs out with the history still not
# acknowledged and nobody of hers is online: a wake for the old line.
wait_for 60 grep -qxF left "$deaflog" || true
sleep 3
rm -f "$deaflog"

# A phone falling asleep with more than messages unacknowledged: carol's app
# is in the background, bob's presence and his call come (the presence waits
# for a stanza of the same contact, the app being inactive), and her
# connection goes with neither acknowledged. The call has no body, so
# mod_apush alone sees it. (With a presence there its hook crashed,
# 2026-12-25: no push of the call, and the session held five minutes.)
held_for() {    # the milliseconds carol's session waits to be resumed
    node_eval <<<"[{_, P}] = ejabberd_sm:get_session_sids(<<\"carol\">>, <<\"$DOMAIN\">>), #{mgmt_state := pending, mgmt_timeout := T} = sys:get_state(P), T."
}
sleeplog=$(mktemp)
before=$(envelopes | wc -l)
client fenable localhost 5223 "carol@$DOMAIN" secret-carol "push.$DOMAIN" tok-sleep cut:sleep-1 \
    pushModule=demo apushCalls=also "apushEncryptionPublicKey=$pub" >"$sleeplog" 2>&1 &
wait_for 60 grep -qxF frozen "$sleeplog" || true
client raw localhost 5223 "bob@$DOMAIN" secret-bob "<presence to='carol@$DOMAIN'><status>here</status></presence>" \
    "<message to='carol@$DOMAIN' type='chat' id='sleep-1'><propose xmlns='urn:xmpp:jingle-message:0' id='sleepcall'><description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/></propose></message>" >/dev/null
wait_for 40 grep -qxF left "$sleeplog" || true
check "carol's phone falls asleep with bob's presence and call unacknowledged" \
    eval 'grep -qxF "unacknowledged: presence" "$sleeplog" && grep -qxF left "$sleeplog"'
wait_for 40 eval '[ "$(envelopes | wc -l)" -gt "$before" ]' || true
sleep 3
n=$(($(envelopes | wc -l) - before))
check "the call is pushed, once ($n)" [ "$n" = 1 ]
out=$(held_for | tr -dc '0-9a-zA-Z{}, ' || true)
check "and her session is held for its day (${out:0:60})" eval '[[ "$out" =~ ok,.([0-9]+) ]] && [ "${BASH_REMATCH[1]}" -ge 3600000 ]'
client raw localhost 5223 "bob@$DOMAIN" secret-bob "<message to='carol@$DOMAIN' type='chat' id='sleep-2'><body>good night</body></message>" >/dev/null
wait_for 20 eval '[ "$(($(envelopes | wc -l) - before))" -gt 1 ]' || true
check "a message to it asleep: one more, that one" grep -q '"id":"sleep-2"' <<<"$(opened "$(envelopes | tail -1)")"
rm -f "$sleeplog"

# The push service answers one publish with an error of its own trouble, as
# one that is being restarted: hana's phone keeps its registration, and the
# next message rings. (It was dropped unsaid: silence until the app is opened.)
ctl register hana "$DOMAIN" secret-hana >/dev/null
client push localhost 5223 "hana@$DOMAIN" secret-hana "bob@$DOMAIN" Bob "push.$DOMAIN" tok-hana \
    pushModule=demo "apushEncryptionPublicKey=$pub" >/dev/null 2>&1
component=$(sed -n 's/^EJABBERD_MACRO_PUSH_COMPONENT=.*password: *"\{0,1\}\([^"} ]*\).*/\1/p' "$state/secrets.env")
compose stop -t 2 apushd >/dev/null 2>&1
refuselog=$(mktemp)
client refuse localhost 5347 "push.$DOMAIN" "$component" internal-server-error cancel >"$refuselog" 2>&1 &
wait_for 30 grep -qxF ready "$refuselog" || true
client send localhost 5223 "bob@$DOMAIN" secret-bob "hana@$DOMAIN" "lost on the way" >/dev/null
wait_for 20 grep -qxF refused "$refuselog" || true
check "the push service answers hana's push with an internal-server-error" grep -qxF refused "$refuselog"
compose start apushd >/dev/null 2>&1
sleep $((window + 5))
before=$(envelopes | wc -l)
client raw localhost 5223 "bob@$DOMAIN" secret-bob "<message to='hana@$DOMAIN' type='chat' id='after-1'><body>and now?</body></message>" >/dev/null
wait_for $((window + 10)) eval '[ "$(envelopes | wc -l)" -gt "$before" ]' || true
check "the service is back, the next message rings" grep -q '"id":"after-1"' <<<"$(opened "$(envelopes | tail -1)")"
rm -f "$refuselog"
hooks_whole compose exec -T ejabberd

if [ "$fail" != 0 ]; then
    echo "--- apushd:"; compose logs --tail 20 apushd 2>&1
fi
exit "$fail"
