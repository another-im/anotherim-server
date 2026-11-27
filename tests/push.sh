#!/usr/bin/env bash
# A push end to end, on the compose deployment `make env` writes: ejabberd
# with mod_apush, apushd in its network namespace with the settings
# make env made plus the demo module, and real clients
# (tests/compose.push.yaml publishes nothing and has apushd log envelopes):
#
#   tests/push.sh      `make test-push`; IMAGE and APUSHD_IMAGE are the images to run
#
# make env is given a made-up Firebase key (FCM_KEY), after one it must
# refuse, and must put the FCM module in apushd's settings and keep it there,
# every file of apushd's 0640 (no other user of the host reads them) and
# still apushd's to read, as the rest shows.
# ann puts bob in her roster as "Bob" and enables push with a device key,
# then goes offline; bob writes to her; the envelope apushd receives is
# opened with ann's key and must name Bob, and not hold the text. Then
# mod_apush's push window, set to 5 seconds for the test: three messages
# from bob at once are one push at once (counting 2) and one 5 seconds
# later (counting 4), and nothing after it. Then a room: ann subscribes to
# it (MucSub) with her occupant id from its self-presence and puts it on
# mentions-only; bob's plain message there is no push, his message with a
# XEP-0513 mention of her occupant id is one, its summary saying mention;
# made quiet (apushQuiet), his plain message there is pushed flagged quiet.
# Then bob forges a carbon of a room's mention of her and a XEP-0452
# forward of his own: each pushed as his plain message, no mention.
# Then bob writes to her quietly (urn:tacky:silent:0's <silent/>): still one
# push, its sealed summary saying "silent": true, which the plain one before
# did not. Then an album in the desktop's XEP-0447 form, a poll's vote and
# results, a live location's move and an OMEMO vote with the no-push hint
# (urn:tacky:push-hint:0) beside its envelope: one push, for the album's
# announcement, and none at the window's end.
# Then other clients' registrations, at a stand-in App Server: one with a
# secret only (Conversations) and one with no form; bob's call and message
# both reach each of them as mod_push makes the push, and ann's apush
# registration gets the message alone, sealed as before. Also
# checked: the component port listens on the loopback only, apushd connects
# with the deployment's secret, and its Web Push key and FCM module's name
# reach the clients. Last, the read push: ann's registration asks for it
# (apushRead), bob's message is pushed, ann answers him from another
# device, and the registration gets one push of kind read for bob's chat,
# its sealed summary the chat and the account only; her second answer none.
# Before it, a subscription request (the user, 2026-11-18: none pushed): ann
# offline, carol (not in her roster) asks to see her presence with a nick
# and a status: one push, its sealed summary of kind subscribe naming carol,
# her nick and status, nothing in the clear; asked again: none; cancelled
# and asked again: none; dave, whom ann blocks, asks: none. Then ann links
# a gateway (a component, telegram.<domain>) that asks for her presence on
# behalf of its contacts: no push for any; a stranger after it: one.
# Exit status 0 when every check holds; KEEP=1 leaves the project running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false   # podman compose's banner on stderr
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
DOMAIN=push.test
state=$root/state/$DOMAIN
fail=0
cd "$root"

check() {   # check DESCRIPTION COMMAND...
    if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}
make_env() {    # make_env [FCM_KEY=...]: make env for this deployment
    make --no-print-directory -s env DOMAIN=$DOMAIN IP=127.0.0.1 POW_DIFFICULTY=1 REGISTRATION_TIMEOUT=infinity \
        IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" "$@" >/dev/null 2>&1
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
make_env FCM_KEY="$keys/user.json" || { [ -e "$state/apushd/fcm.json" ] || refused=yes; }
check "make env refuses an FCM_KEY that is not a service account's" [ "$refused" = yes ]
make_env FCM_KEY="$keys/fcm.json"
check "make env FCM_KEY= copies the key" cmp -s "$keys/fcm.json" "$state/apushd/fcm.json"
check "apushd's settings have the FCM module anotherimAndroid" fcm_module
make_env
check "a make env without FCM_KEY keeps the key" cmp -s "$keys/fcm.json" "$state/apushd/fcm.json"
check "and the module" fcm_module
check "apushd's files are no other user's to read (0640, the group apushd's)" \
    eval '[ -z "$(find "$state/apushd" -type f -perm /o+rwx)" ] && [ -z "$(find "$state/apushd" -type f ! -perm 0640)" ]'
rm -rf "$keys"
[ -f "$state/certs/server.pem" ] || make --no-print-directory -s certs-selfsigned DOMAIN=$DOMAIN >/dev/null
# the demo module beside the deployment's own: it logs the envelope
python3 - "$state/apushd/settings.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["pushModules"]["demo"] = {"type": "demo"}
json.dump(s, open(sys.argv[1], "w"), indent=2)
PY
export COMPOSE_FILE=compose.yaml:tests/compose.push.yaml
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then
        echo "kept: COMPOSE_FILE=$COMPOSE_FILE $COMPOSE --env-file $state/compose.env down -v"
    else
        compose down -v >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT
# A run killed (a timeout, a closed terminal) runs no EXIT trap of its own:
# leave through exit so it does, and the containers go.
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

compose up -d >/dev/null 2>&1
for _ in $(seq 60); do
    compose exec -T ejabberd ejabberdctl status >/dev/null 2>&1 && break
    sleep 1
done
compose exec -T ejabberd ejabberdctl status >/dev/null || { echo "the server did not start"; compose logs --tail 20 ejabberd; exit 1; }
for u in ann bob carol dave erin; do
    compose exec -T ejabberd ejabberdctl register "$u" "$DOMAIN" "secret-$u" >/dev/null
done
# a push window of 5 seconds instead of the configuration's 20, for the throttle's case
window=5
compose exec -T ejabberd sh -c "sed -i 's/^    push_window: 20\$/    push_window: $window/' conf/ejabberd.yml &&
    grep -qx '    push_window: $window' conf/ejabberd.yml && ejabberdctl reload_config" >/dev/null
check "mod_apush's push_window set to $window" \
    sh -c "$COMPOSE --env-file '$state/compose.env' exec -T ejabberd grep -qx '    push_window: $window' conf/ejabberd.yml"

# 5347 = 0x14E3: on 127.0.0.1 (0100007F), on no other address, not on IPv6
listeners=$(compose exec -T ejabberd sh -c 'cat /proc/net/tcp /proc/net/tcp6' | awk '$4 == "0A" && $2 ~ /:14E3$/ {print $2}')
check "the component port listens on 127.0.0.1 only ($listeners)" [ "$listeners" = 0100007F:14E3 ]
# apushd retries until ejabberd's component port is up
for _ in $(seq 30); do
    compose logs apushd 2>&1 | grep -q 'msg=connected' && break
    sleep 1
done
check "apushd connected as push.$DOMAIN" sh -c "$COMPOSE --env-file '$state/compose.env' logs apushd 2>&1 | grep -q 'msg=connected'"

# Erlang in ejabberd's container: the device's key, and opening an envelope
erl() {
    compose exec -T ejabberd sh -c 'cd /opt/ejabberd-26.09/bin && e=$(find .. -path "*/bin/erl" -type f | head -1) &&
        b=$(find ../releases -name start_clean.boot | head -1) &&
        "$e" -boot "${b%.boot}" -boot_var RELEASE_LIB ../lib -noshell -pa ../lib/*/ebin -eval "$0"' "$1"
}
read -r pub priv < <(erl '{P, S} = crypto:generate_key(ecdh, x25519),
    io:format("~s ~s~n", [base64:encode(P), base64:encode(S)]), halt().')

client() {
    "$ENGINE" run --rm --network "container:$(compose ps -q ejabberd 2>/dev/null)" -e XMPP_NAMES="${XMPP_NAMES:-old}" -v "$here/xmpp-client.py:/c.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /c.py "$@"
}
out=$(client push localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" Bob "push.$DOMAIN" tok-1 \
    pushModule=demo "apushEncryptionPublicKey=$pub" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "ann enabled push" grep -qxF enabled <<<"$out"
check "apushd's Web Push key (urn:tacky:push:webpush:0) reaches her" grep -qxF "webpush key: yes" <<<"$out"
check "and its FCM module's name (urn:tacky:push:fcm:0)" grep -qxF "fcm module: anotherimAndroid" <<<"$out"
client send localhost 5223 "bob@$DOMAIN" secret-bob "ann@$DOMAIN" "hello ann" >/dev/null

envelopes() {   # the envelopes apushd's demo module logged, one per line
    compose logs --no-log-prefix apushd 2>&1 | sed -n 's/.*msg="demo push envelope" apushEncrypted="\{0,1\}\([A-Za-z0-9+/=]*\)"\{0,1\}$/\1/p'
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
    compose logs apushd 2>&1 | grep -q 'demo push envelope' && break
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
check "counting two" grep -q '"count":2' <<<"$(opened "$(envelopes | tail -1)")"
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
# OMEMO-wrapped vote carrying <no-push xmlns='urn:tacky:push-hint:0'/> (the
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

# The same with the namespaces' new names (https://ns.another.im/..., the
# user's ruling of 2026-11-21, libtacky 1.3's): apushd's Web Push key and
# FCM module found under them, a quiet message's silent marker read, and
# the album, votes, results, moves and the hinted OMEMO vote one push.
# libtacky 1.2.x's names (above) keep working beside them.
out=$(XMPP_NAMES=new client push localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" Bob "push.$DOMAIN" tok-1 \
    pushModule=demo "apushEncryptionPublicKey=$pub" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "new names: ann enabled push" grep -qxF enabled <<<"$out"
check "new names: apushd's Web Push key (https://ns.another.im/push/webpush/0) reaches her" grep -qxF "webpush key: yes" <<<"$out"
check "new names: and its FCM module's name (https://ns.another.im/push/fcm/0)" grep -qxF "fcm module: anotherimAndroid" <<<"$out"
sleep $((window + 1))
before=$(envelopes | wc -l)
XMPP_NAMES=new client quiet localhost 5223 "bob@$DOMAIN" secret-bob "ann@$DOMAIN" "sleep well" >/dev/null
for _ in $(seq 10); do
    [ "$(envelopes | wc -l)" -gt "$before" ] && break
    sleep 1
done
check "new names: a message sent quietly, one push ($(($(envelopes | wc -l) - before)))" \
    [ "$(($(envelopes | wc -l) - before))" = 1 ]
check "new names: flagged silent (https://ns.another.im/silent/0)" grep -q '"silent":true' <<<"$(opened "$(envelopes | tail -1)")"
sleep $((window + 1))
before=$(envelopes | wc -l)
XMPP_NAMES=new client kinds localhost 5223 "bob@$DOMAIN" secret-bob "ann@$DOMAIN" >/dev/null
for _ in $(seq 10); do
    [ "$(envelopes | wc -l)" -gt "$before" ] && break
    sleep 1
done
sleep $((window + 2))
check "new names: the album, the poll, the move, the hinted OMEMO vote...: one push ($(($(envelopes | wc -l) - before)))" \
    [ "$(($(envelopes | wc -l) - before))" = 1 ]

# Other clients' registrations are mod_push's alone: a Conversations-style
# enable (publish-options with only a secret) and one with no form at all,
# at a stand-in App Server (p2.<domain>, a component). bob calls ann, then
# writes to her: each of the two gets both pushes as mod_push makes them,
# the publish-options as sent and nothing of mod_apush's (with this
# configuration's include_body and include_sender off, mod_push's
# notification carries no form); ann's apush registration (no apushCalls)
# gets the message, sealed as before, and not the call.
secret=$(sed -n 's/^EJABBERD_MACRO_COMPONENT_SECRET=//p' "$state/secrets.env")
p2log=$(mktemp)
client appserver 127.0.0.1 5347 "p2.$DOMAIN" "$secret" 40 >"$p2log" 2>&1 &
p2=$!
for _ in $(seq 20); do grep -qxF ready "$p2log" && break; sleep 1; done
check "a stand-in App Server connected as p2.$DOMAIN" grep -qxF ready "$p2log"
out=$(client push localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" Bob "p2.$DOMAIN" conversations-1 \
    secret=s3cr3t 2>&1 || true)
check "ann enabled push at p2 with a secret only" grep -qxF enabled <<<"$out"
out=$(client push localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" Bob "p2.$DOMAIN" noform-1 - 2>&1 || true)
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
check "the secret-only registration: the call and the message ($(grep -c '^publish conversations-1 ' "$p2log"))" \
    [ "$(grep -cxF 'publish conversations-1 options: FORM_TYPE=http://jabber.org/protocol/pubsub#publish-options,secret=s3cr3t notification: none' "$p2log")" = 2 ]
check "the form-less registration: the call and the message ($(grep -c '^publish noform-1 ' "$p2log"))" \
    [ "$(grep -cxF 'publish noform-1 options: none notification: none' "$p2log")" = 2 ]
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
                                   "name": "Carol", "status": "Carol from work"}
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
secret=$(sed -n 's/^EJABBERD_MACRO_COMPONENT_SECRET=//p' "$state/secrets.env")
contacts=12
out=$(client gateway localhost 5347 "telegram.$DOMAIN" "$secret" "ann@$DOMAIN" $contacts 2>&1 || true)
check "the gateway asked for ann's presence for $contacts contacts" grep -qxF "asked $contacts" <<<"$out"
item=$(compose exec -T ejabberd ejabberdctl get_roster ann "$DOMAIN" 2>/dev/null | grep -F "telegram.$DOMAIN" | head -1 || true)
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
assert (s["kind"], s["chat"], s.get("name")) == ("subscribe", sys.argv[2], "Erin")
' "$(opened "$(envelopes | tail -1)")" "erin@$DOMAIN"

# The read push (the user, 2026-11-06: a notice on a frozen or killed phone
# stays though the chat was read elsewhere): ann's registration asks for
# read pushes (apushRead=1, as the Android app sends it); bob writes to her
# and it is pushed; ann answers him from another device (writing is
# reading): the registration gets one push of kind read for bob's chat,
# sealed, the chat and the account in it and nothing else. Her second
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
check "it is a read push for bob's chat, nothing else in it" \
    bash -c '[ "$0" = "{\"v\":2,\"kind\":\"read\",\"account\":\"ann@$2\",\"chat\":\"$1\"}" ] || python3 -c "
import json, sys
assert json.loads(sys.argv[1]) == {\"v\": 2, \"kind\": \"read\", \"account\": \"ann@\" + sys.argv[3], \"chat\": sys.argv[2]}
" "$0" "$1" "$2"' "$readpush" "bob@$DOMAIN" "$DOMAIN"
now=$(envelopes | wc -l)
client send localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" "still here" >/dev/null
sleep 3
check "her second answer: no push ($(($(envelopes | wc -l) - now)))" [ "$(envelopes | wc -l)" = "$now" ]

if [ "$fail" != 0 ]; then
    echo "--- apushd:"; compose logs --tail 20 apushd 2>&1
fi
exit "$fail"
