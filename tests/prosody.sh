#!/usr/bin/env bash
# A deployment with SERVER=prosody end to end, as an operator makes it: make
# env SERVER=prosody, make certs-selfsigned, make up, status, down, with
# real clients (tests/compose.prosody.yaml publishes nothing).
#
#   tests/prosody.sh      `make test-prosody`; IMAGE, APUSHD_IMAGE, MUX_IMAGE
#                         and TACKYGRAM_IMAGE are the images to run
#
# Checked: make env's refusals of what Prosody has none of, writing nothing,
# and of a change of SERVER, and that a deployment without SERVER is
# ejabberd's; Prosody not root; no password mechanism but SCRAM-SHA-256,
# none before TLS; registration without an invitation refused, with one
# done, the invitation spent, a deleted name not registered again; an
# account's invitation makes no account unless USER_INVITES=1; SCRAM and a
# FAST token over SASL2 and Bind 2, a password change ending the old token;
# XEP-0494's list; the WebSocket and host-meta; an offline message and the
# archive; a room, its archive and a stranger's component unable to make
# one; an upload; a bytestream through the proxy; the account's quota; the push of a message through apushd, sealed, opened with
# the device's key; two accounts on one phone, each told; components with their own secret alone; STUN and TURN with XEP-0215's credentials, no relay to
# the loopback or a private network; a new certificate served with the
# server and a client's connection left running; everything there after make
# down and make up. Then CERTS=acme on the same deployment against
# a test CA (step-ca): Prosody and the group rooms' certificate from the
# volume, a renewal served without a restart. With MUX_IMAGE and
# TACKYGRAM_IMAGE present, the group rooms (a room made by a user, its
# guests: proof of work, fence, rate, nothing kept) and the
# Telegram gateway on its engine's fake Telegram, both connected.
# KEEP=1 leaves the project running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
IMAGE=${IMAGE:?IMAGE=<the Prosody image: make image SERVER=prosody builds it>}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
MUX_IMAGE=${MUX_IMAGE:-dev.another.im/another-im/mux:0.4.0-rc2}
TACKYGRAM_IMAGE=${TACKYGRAM_IMAGE:-dev.another.im/another-im/tackygram:latest}
DELTAGRAM_IMAGE=${DELTAGRAM_IMAGE:-dev.another.im/another-im/deltagram:latest}
STEP_IMAGE=docker.io/smallstep/step-ca@sha256:a2b17872915c193259b75a5474c398326f41bd199f0842093e52cf4182bc8270
DOMAIN=prosody.test IP=192.0.2.60
state=$root/state/$DOMAIN
project anotherim-prosody-test
project_free
export STEP_VOLUME=${STEP_VOLUME:-$COMPOSE_PROJECT_NAME-step} STEP_ROOT=$state/step-root.crt
cd "$root"

mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
menv() { mk env IP=$IP IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" MUX_IMAGE="$MUX_IMAGE" TACKYGRAM_IMAGE="$TACKYGRAM_IMAGE" DELTAGRAM_IMAGE="$DELTAGRAM_IMAGE" "$@" 2>&1; }
files() { export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):tests/compose.prosody.yaml:$(tests/noports.sh "$state")${1:+:$1}; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
pctl() { compose exec -T prosody prosodyctl "$@"; }
client() { xmpp_client "container:$(compose ps -q prosody)" "$@"; }
c() { local cmd=$1; shift; client "$cmd" localhost 5223 "$@" 2>&1 || true; }  # c COMMAND ARGS...
started() { "$ENGINE" inspect -f '{{.State.StartedAt}}' "$(compose ps -q prosody)"; }
matches() { grep -q -- "$1" <<<"$out"; }
logged() { grep -q -- "$2" <<<"$(compose logs --no-log-prefix "$1" 2>&1)"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || "$ENGINE" unshare rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: COMPOSE_FILE=$COMPOSE_FILE $COMPOSE --env-file $state/compose.env down -v"; return; fi
    [ ! -f "$state/compose.env" ] || compose down -v >/dev/null 2>&1 || true
    "$ENGINE" volume rm -f "$STEP_VOLUME" >/dev/null 2>&1 || true
    wipe
}
on_exit cleanup
[ ! -f "$state/compose.env" ] || { files; compose down -v >/dev/null 2>&1 || true; }
wipe

# --- make env
for s in MODE=cluster POW_DIFFICULTY=0 OPEN_REGISTRATION=yes ANONYMOUS_POW=x SQL_POOL=20 UPLOAD_DIR=/tmp USER_INVITES=yes; do
    out=$(menv SERVER=prosody "$s" || true)
    check "make env SERVER=prosody $s is refused, saying why, and writes nothing" \
        eval 'matches "^make env: .*${s%%=*}" && [ ! -e "$state" ]'
done
menv >/dev/null
check "make env without SERVER is ejabberd's" grep -q '^COMPOSE_FILE=compose.yaml:' "$state/compose.env"
# as a deployment from before SERVER is: no line for it, and long started
sed -i '/^SERVER=/d' "$state/compose.env"
rm -f "$state/unstarted"
out=$(menv SERVER=prosody || true)
check "and stays so: a state from before SERVER is not made Prosody's" matches 'this one has SERVER=ejabberd'
wipe
menv SERVER=prosody REGISTRATION_TIMEOUT=infinity >/dev/null
menv >/dev/null
check "a make env without SERVER keeps prosody and its settings" \
    eval 'grep -qx SERVER=prosody "$state/compose.env" && grep -qx REGISTRATION_TIMEOUT=infinity "$state/settings.env"'
check "its secrets are 0600" eval '[ "$(stat -c %a "$state/prosody.env" "$state/turn.env" "$state/secrets.env" | sort -u)" = 600 ]'
out=$(mk pg-schema)
check "make pg-schema has nothing to do" matches 'nothing to do'
mk certs-selfsigned >/dev/null
python3 - "$state/apushd/settings.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["pushModules"]["demo"] = {"type": "demo"}
json.dump(s, open(sys.argv[1], "w"), indent=2)
PY

# --- up
files
mk up >/dev/null 2>&1 || true
up() { grep -q 'Prosody is running' <<<"$(mk status 2>&1)"; }
check "make up, and make status finds Prosody running" wait_for 90 up
[ "$fail" = 0 ] || { compose logs --tail 40 prosody; exit 1; }
wait_for 30 logged apushd msg=connected || true
check "apushd connected as push.$DOMAIN" logged apushd msg=connected
out=$(compose exec -T prosody sh -c 'id -u; cat /proc/[0-9]*/status | sed -n "s/^Uid:\t\([0-9]*\).*/\1/p" | sort -u; grep CapEff /proc/1/status')
check "nothing in the container is root, no capabilities" has 9000 "$(printf 'CapEff:\t0000000000000000')"
out=$(compose exec -T prosody cat /proc/net/tcp /proc/net/tcp6 | awk '$4 == "0A" {print $2}' | sort)
check "the documented ports, and none else (the components' and 5445 unpublished or on the host's loopback) ($(xargs <<<"$out"))" \
    eval '[ "$(sed "s/.*://" <<<"$out" | sort -u | while read -r p; do printf "%d " 0x$p; done | tr " " "\n" | sort -n | grep -vxE "[45][0-9]{4}" | xargs)" = "5222 5223 5269 5347 5348 5350 5351 5352 5443 5445 7777" ]'
out=$(c offer $DOMAIN 5222)
sed 's/^/      /' <<<"$out"
check "SCRAM-SHA-256 with channel binding, and PLAIN for clients that do not know it, over SASL and SASL2" \
    has "sasl: PLAIN SCRAM-SHA-256 SCRAM-SHA-256-PLUS" "sasl2: PLAIN SCRAM-SHA-256 SCRAM-SHA-256-PLUS"
check "FAST's tokens" matches '^fast: .*HT-SHA-256-EXPR HT-SHA-256-NONE'
check "nothing before TLS but STARTTLS" has "before TLS: starttls, no mechanisms"
check "and a password sent before TLS all the same is refused" matches "^PLAIN before TLS: \(refused\|stream closed\)"

# --- accounts
invite() { pctl shell invite create_account "$@" 2>/dev/null | sed -n 's/.*preauth=\([A-Za-z0-9_-]*\).*/\1/p'; }
out=$(c invitereg $DOMAIN mallory secret-mallory -)
check "registration without an invitation is refused" eval '! matches "^register mallory: result"'
check "invite.sh prints one clean link" invite_line $DOMAIN
out=$(c invitereg $DOMAIN ann secret-ann "$token"; c invitereg $DOMAIN mallory secret-mallory "$token")
sed 's/^/      /' <<<"$out"
check "with one it is done" has "register ann: result"
check "and the invitation is spent" eval '! matches "^register mallory: result"'
out=$(c mechs ann@$DOMAIN secret-ann SCRAM-SHA-256 PLAIN SCRAM-SHA-1; c mechs ann@$DOMAIN wrong PLAIN | sed 's/^/wrong password: /')
sed 's/^/      /' <<<"$out"
check "a client that knows PLAIN alone logs in, over SASL and SASL2, and one that knows SCRAM-SHA-256" \
    has "sasl PLAIN: accepted" "sasl2 PLAIN: accepted" "sasl SCRAM-SHA-256: accepted" "sasl2 SCRAM-SHA-256: accepted"
check "with a wrong password it does not" eval 'matches "^wrong password: sasl PLAIN: refused not-authorized" && matches "^wrong password: sasl2 PLAIN: refused not-authorized"'
check "SCRAM-SHA-1, whose hash is not kept, is not offered and refused" matches "^sasl SCRAM-SHA-1: refused .*(not offered)"
out=$(compose exec -T postgres sh -c 'pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"' 2>/dev/null)
check "no password is stored, but its hash" eval 'matches "ann.*stored_key" && ! matches "secret-ann"'
for u in bob carol dave; do c invitereg $DOMAIN $u secret-$u "$(invite $DOMAIN)" >/dev/null; done
c unregister dave@$DOMAIN secret-dave >/dev/null
out=$(c invitereg $DOMAIN dave secret-dave "$(invite $DOMAIN)")
sed 's/^/      /' <<<"$out"
check "a deleted account's name is not registered again: refused as used before, not for any other reason" matches '^register dave: error conflict'
out=$(c invitereg $DOMAIN postmaster secret-p "$(invite $DOMAIN)"; c invitereg $DOMAIN no-reply secret-n "$(invite $DOMAIN)")
sed 's/^/      /' <<<"$out"
check "nor a reserved name, with an invitation either: both refused as not acceptable, neither for want of an invitation nor for haste" \
    eval '[ "$(grep -c "^register [^:]*: error not-acceptable" <<<"$out")" = 2 ] && ! grep -qi "invitation\|wait\|resource-constraint" <<<"$out"'
# the command of docs/prosody.md for the first admin: an invitation for a name of a person's; one for `admin` could not be used
out=$(c invitereg $DOMAIN erin secret-erin "$(invite --admin erin@$DOMAIN)"; c invitereg $DOMAIN admin secret-a "$(invite --admin admin@$DOMAIN)")
sed 's/^/      /' <<<"$out"
check "an admin's invitation registers the name it gives, and admin with one is refused as a reserved name" \
    eval 'has "register erin: result" && matches "^register admin: error not-acceptable"'
out=$(c login carol@$DOMAIN secret-carol secret-carol2)
sed 's/^/      /' <<<"$out"
check "SCRAM over SASL2 and Bind 2, a FAST token given and taken" has "token: given" "token login: bound"
check "the token's session may not change the password, a password session may" \
    has "password change from the token's session: error not-allowed" "password change from a password session: result"
check "a password change ends the old password and the old token" \
    eval 'matches "^the old password: refused" && has "the new password: accepted" && matches "^the token after the change: refused"'
tok=$(c token carol@$DOMAIN secret-carol2 phone | sed -n 's/^token //p')
enable() { compose exec -T prosody prosodyctl shell user "$1" "carol@$DOMAIN" >/dev/null 2>&1 || true; }
enable disable
check "a disabled account's login token ends with it, as its password does" \
    eval '[ -n "$tok" ] && grep -q "^token login: refused" <<<"$(c tokenlogin carol@$DOMAIN "$tok" phone)" && grep -q "^sasl2 SCRAM-SHA-256: refused" <<<"$(c mechs carol@$DOMAIN secret-carol2 SCRAM-SHA-256)"'
enable enable
check "enabled again she signs in with her password" eval 'grep -q "^sasl2 SCRAM-SHA-256: accepted" <<<"$(c mechs carol@$DOMAIN secret-carol2 SCRAM-SHA-256)"'
out=$(c pclients ann@$DOMAIN secret-ann)
sed 's/^/      /' <<<"$out"
check "XEP-0494: her clients listed, one revoked: its session and its token gone" \
    eval 'has "listed: yes" "its session: closed" && matches "^its token: refused"'
out=$(c services ann@$DOMAIN secret-ann)
sed 's/^/      /' <<<"$out"
check "the domain's services in disco" has "items: conference.$DOMAIN proxy.$DOMAIN pubsub.$DOMAIN push.$DOMAIN upload.$DOMAIN"
out=$(c cinvite ann@$DOMAIN secret-ann)
check "an account's invitation makes a contact, no account" has "invite: contact only"
out=$(client wsscram localhost 5443 /websocket ann@$DOMAIN secret-ann n 2>&1 || true)
check "the WebSocket on 5443 ($out)" matches 'success'
out=$(compose exec -T prosody sh -c "(printf 'GET /.well-known/host-meta.json HTTP/1.1\r\nHost: $DOMAIN:5443\r\nConnection: close\r\n\r\n'; sleep 2) |
    openssl s_client -quiet -connect localhost:5443 -servername $DOMAIN 2>/dev/null" || true)
check "host-meta names it ($(tail -1 <<<"$out"))" matches "wss:.*$DOMAIN:5443.*websocket"

# --- messages, a room, an upload
c send bob@$DOMAIN secret-bob ann@$DOMAIN "while you were away" >/dev/null
out=$(c recv ann@$DOMAIN secret-ann 3)
sed 's/^/      /' <<<"$out"
check "a message to someone offline is delivered" matches '^message bob@.*while you were away'
check "and is in the archive" matches '^archived bob@.*while you were away'
c groupchat ann@$DOMAIN secret-ann room@conference.$DOMAIN ann "hello room" >/dev/null
roomlog() { c mammuc bob@$DOMAIN secret-bob room@conference.$DOMAIN bob; }
out=$(roomlog)
sed 's/^/      /' <<<"$out"
check "a room made by joining it, its archive read by another" matches "^archived room@.*hello room"
out=$(client upload localhost 5223 ann@$DOMAIN secret-ann upload.$DOMAIN http://localhost:5445 2>&1 || true)
sed 's/^/      /' <<<"$out"
check "an upload's URLs are under UPLOAD_URL" matches "^get https://upload.$DOMAIN/files/"
check "put through 5445, read back there, CORS" eval 'matches "^put: 201" && has "get through http://localhost:5445: 200 same" "cors: *"'
get=$(sed -n 's/^get \(https.*\)/\1/p' <<<"$out")

out=$(client proxy65 localhost 5223 proxy.$DOMAIN ann@$DOMAIN secret-ann bob@$DOMAIN secret-bob 2>&1 || true)
sed 's/^/      /' <<<"$out"
check "a bytestream through proxy.$DOMAIN at IP, to its last byte, the sender's side open" \
    has "streamhost: proxy.$DOMAIN $IP 7777" "relayed: 65636 bytes, the same"

# --- the quota (60 kB here)
out=$(for i in 1 2 3; do c publish1 bob@$DOMAIN secret-bob urn:test:quota$i 25000; done)
sed 's/^/      /' <<<"$out"
check "a publish past the account's quota is refused resource-constraint, those within it done" \
    eval '[ "$(grep -c "result$" <<<"$out")" = 2 ] && [ "$(grep -c "resource-constraint" <<<"$out")" = 1 ]'
c mamfill bob@$DOMAIN secret-bob carol@$DOMAIN 6 5000 >/dev/null
before=$(pctl shell quota usage bob@$DOMAIN | awk '$1 == "total" {print $2}')
pctl shell quota trim $DOMAIN | sed 's/^/      /'
out=$(pctl shell quota usage bob@$DOMAIN)
after=$(awk '$1 == "total" {print $2}' <<<"$out")
check "an account past it loses its oldest archived messages until it is within ($before, then $after)" \
    eval '[ "$before" -gt 60000 ] && [ "$after" -le 60000 ] && [ "$(awk "\$1 == \"mam\" {print \$2}" <<<"$out")" -gt 0 ]'

# --- push
PRIV=0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20
PUB=B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw=
out=$(c push ann@$DOMAIN secret-ann bob@$DOMAIN Bob push.$DOMAIN tok-1 pushModule=demo "apushEncryptionPublicKey=$PUB" apushCalls=also)
sed 's/^/      /' <<<"$out"
check "ann enables push, apushd's Web Push key reaches her" has enabled "webpush key: yes"
c send bob@$DOMAIN secret-bob ann@$DOMAIN "the text" >/dev/null
wait_for 20 logged apushd 'demo push envelope' || true
out=$(compose logs --no-log-prefix apushd 2>&1 | sed -n 's/.*msg="demo push envelope".*apushEncrypted="\{0,1\}\([^ "]*\).*/\1/p' |
    "$ENGINE" run --rm -i --network none --entrypoint lua5.4 -v "$root/prosody/modules/mod_apush:/etc/prosody/apush/mod_apush:ro,z" "$IMAGE" /etc/prosody/apush/mod_apush/test/open.lua $PRIV 2>&1 || true)
sed 's/^/      /' <<<"$out"
check "bob's message is pushed to the demo module, sealed; the device's key opens it: bob, as the roster names him" \
    eval 'matches "\"chat\":\"bob@$DOMAIN\"" && matches "\"name\":\"Bob\"" && ! matches "the text"'

# an iPhone's PushKit registration: a call, and nothing else (its messages
# are the other one's)
c push ann@$DOMAIN secret-ann bob@$DOMAIN Bob push.$DOMAIN tok-voip pushModule=demo "apushEncryptionPublicKey=$PUB" apushCalls=only >/dev/null
c send bob@$DOMAIN secret-bob ann@$DOMAIN "no call" >/dev/null
c call bob@$DOMAIN secret-bob ann@$DOMAIN >/dev/null
voip="token=#$(printf tok-voip | sha256sum | cut -c1-8)"
wait_for 20 logged apushd "$voip kind=call" || true
check "a call reaches her PushKit registration, sealed, and nothing else does" \
    [ "$(compose logs --no-log-prefix apushd 2>&1 | grep 'msg="demo push"' | grep -oE "$voip kind=[a-z]+ sealed=[a-z]+" | sort -u)" = "$voip kind=call sealed=true" ]

# two accounts on one phone, so one token: both in the room, both with bob as a contact
both="token=#$(printf tok-both | sha256sum | cut -c1-8)"
told() {    # what was pushed to that phone, opened: ACCOUNT CHAT TIME(ms), one a line
    compose logs --no-log-prefix apushd 2>&1 | grep 'msg="demo push envelope"' | grep -F "$both " | sed -n 's/.*apushEncrypted="\{0,1\}\([^ "]*\).*/\1/p' |
        "$ENGINE" run --rm -i --network none --entrypoint lua5.4 -v "$root/prosody/modules/mod_apush:/etc/prosody/apush/mod_apush:ro,z" "$IMAGE" /etc/prosody/apush/mod_apush/test/open.lua $PRIV 2>&1 |
        python3 -c 'import json, sys
for l in sys.stdin:
    s = json.loads(l)
    print(s["account"].split("@")[0], s["chat"], s["t"])'
}
for u in ivy jake; do
    c invitereg $DOMAIN $u secret-$u "$(invite $DOMAIN)" >/dev/null
    c fenable $u@$DOMAIN secret-$u push.$DOMAIN tok-both hibernate "join=room@conference.$DOMAIN/$u" "roster=bob@$DOMAIN|Bob" \
        pushModule=demo "apushEncryptionPublicKey=$PUB" | sed "s/^/      $u: /"
done
c groupchat ann@$DOMAIN secret-ann room@conference.$DOMAIN ann "hello both" >/dev/null
c raw bob@$DOMAIN secret-bob "<message to='ivy@$DOMAIN' type='chat' id='b1'><body>hi ivy</body></message>" \
    "<message to='jake@$DOMAIN' type='chat' id='b2'><body>hi jake</body></message>" >/dev/null
wait_for 30 eval '[ "$(told | wc -l)" -ge 4 ]' || true
out=$(told)
sed 's/^/      /' <<<"$out"
check "two accounts on one phone: a message in the room both are in is pushed for each" \
    [ "$(awk '$2 ~ /^room@/ {print $1}' <<<"$out" | sort | xargs)" = "ivy jake" ]
check "and one from a contact both have, for neither late" \
    awk '$2 ~ /^bob@/ {n[$1]++; t[$1] = $3} END {d = t["ivy"] - t["jake"]; exit !(n["ivy"] == 1 && n["jake"] == 1 && d < 5000 && d > -5000)}' <<<"$out"

# --- components, TURN
secret() { sed -n "s/^$1=//p" "$state/prosody.env"; }
out=$(client component localhost 5347 push.$DOMAIN wrong; client component localhost 5348 mux.$DOMAIN "$(secret PUSH_SECRET)")
check "a component with a wrong secret, or a part that is off, is refused" eval '! matches "handshake: ok"'
out=$(c turn ann@$DOMAIN secret-ann turn)     # the service turn, a container of its own
sed 's/^/      /' <<<"$out"
check "TURN over udp and tcp with XEP-0215's credentials, the relay at IP" \
    has "udp given password: relay $IP in range" "tcp given password: relay $IP in range"
check "not with a wrong password, nor to the loopback or a private network" \
    eval 'has "udp wrong password: refused 401" "udp peer 8.8.8.8: allowed" && matches "udp peer 127.0.0.1: refused" && matches "udp peer 10.0.0.1: refused"'

# --- a new certificate, the server and a connection left as they are
fingerprint() {   # of what NAME (default the domain) is served on 5223, 5222 (STARTTLS) and 5443
    "$ENGINE" run --rm --network "container:$(compose ps -q prosody)" --entrypoint sh "$IMAGE" -c "
for o in '-connect localhost:5223' '-connect localhost:5222 -starttls xmpp -xmpphost ${1:-$DOMAIN}' '-connect localhost:5443'; do
    openssl s_client \$o -servername ${1:-$DOMAIN} </dev/null 2>/dev/null | openssl x509 -noout -fingerprint -sha256; done | sort -u"
}
old=$(fingerprint) t0=$(started)
c hold ann@$DOMAIN secret-ann 25 +20 "<presence/>" > "$state/hold.log" &
held=$!
sleep 4
mk certs-selfsigned >/dev/null
changed() { new=$(fingerprint); [ -n "$new" ] && [ "$new" != "$old" ] && [ "$(wc -l <<<"$new")" = 1 ]; }
check "a new certificate in certs/ is served on 5222, 5223 and 5443" wait_for 15 changed
check "without a restart" [ "$(started)" = "$t0" ]
wait $held || true
sed 's/^/      /' "$state/hold.log"
check "and a client connected before goes on" [ "$(xargs < "$state/hold.log")" = "ready sent closed" ]

# --- down and up (RESTART_RUNS times, 1 unless given: a look at a push
# that falls into the start. Each run says whether apushd was connected
# when the message was sent, and a push that did not come within the 20
# seconds is waited for two minutes more, so that late and lost are told apart.)
envelopes() { compose logs --no-log-prefix apushd 2>&1 | grep -c 'demo push envelope' || true; }
pushes() { [ "$(envelopes)" -ge 1 ]; }
for run in $(seq "${RESTART_RUNS:-1}"); do
    mk down >/dev/null 2>&1
    mk up >/dev/null 2>&1
    check "make down, make up" wait_for 60 up
    out=$(c recv ann@$DOMAIN secret-ann 1; roomlog; client fetch "$get" http://localhost:5445 2>&1 || true)
    check "the accounts, the archive, the room and the upload are still there" \
        eval 'matches "^archived bob@.*while you were away" && matches "^archived room@.*hello room" && matches "^fetch: 200"'
    connected=no; ! logged apushd msg=connected || connected=yes
    sent=$(date +%s)
    c send bob@$DOMAIN secret-bob ann@$DOMAIN "after the restart" >/dev/null
    if wait_for 20 pushes; then
        check "ann's push registration too" true
        [ "${RESTART_RUNS:-1}" = 1 ] || echo "      run $run: apushd connected at the send: $connected; pushed after $(( $(date +%s) - sent )) s"
    else
        check "ann's push registration too" false
        if wait_for 120 pushes; then late="late, after $(( $(date +%s) - sent )) s"; else late="lost: none in 140 s"; fi
        echo "      run $run: apushd connected at the send: $connected; $late"
        compose logs --no-log-prefix --tail 12 apushd 2>&1 | sed 's/^/        apushd: /' | cut -c1-220
        compose logs --no-log-prefix --tail 12 prosody 2>&1 | sed 's/^/        prosody: /' | cut -c1-220
    fi
    # apushd not there for ten seconds: a message meanwhile is held for it (another chat's: erin's)
    wait_for 60 logged apushd msg=connected || true
    n0=$(envelopes)
    compose stop -t 2 apushd >/dev/null 2>&1
    c send erin@$DOMAIN secret-erin ann@$DOMAIN "while apushd was away" >/dev/null
    sleep 10
    compose start apushd >/dev/null 2>&1
    more() { [ "$(envelopes)" -gt "$n0" ]; }
    wait_for 30 more || true
    sleep 3
    check "a push made while apushd is away for ten seconds comes when it is back, once" [ "$(envelopes)" = $((n0 + 1)) ]
done

# --- CERTS=acme, with the parts whose images are here
parts=()
! "$ENGINE" image inspect "$MUX_IMAGE" >/dev/null 2>&1 || parts+=(ROOMS=mux CONVERTED=1 ROOMS_BY_JOIN=1)   # the rooms of its own are left behind
! "$ENGINE" image inspect "$TACKYGRAM_IMAGE" >/dev/null 2>&1 || parts+=(TACKYGRAM=1 TG_API_ID=1 TG_API_HASH=x)
! "$ENGINE" image inspect "$DELTAGRAM_IMAGE" >/dev/null 2>&1 || parts+=(DELTAGRAM=1)
echo "      with CERTS=acme ${parts[*]:-and no optional part (their images are not here)}"
log_look
compose down >/dev/null 2>&1
menv CERTS=acme USER_INVITES=1 ANONYMOUS_POW=1 ACME_URL=https://localhost:9000/acme/acme/directory ${parts[@]+"${parts[@]}"} | sed 's/^/      /'
"$ENGINE" volume rm -f "$STEP_VOLUME" >/dev/null 2>&1 || true
"$ENGINE" volume create "$STEP_VOLUME" >/dev/null
"$ENGINE" run --rm -v "$STEP_VOLUME:/home/step" -e DOCKER_STEPCA_INIT_NAME=acme-test \
    -e DOCKER_STEPCA_INIT_DNS_NAMES=localhost -e DOCKER_STEPCA_INIT_ACME=true "$STEP_IMAGE" \
    step ca provisioner update acme --x509-default-dur 168h1m --x509-max-dur 168h1m \
    --ca-config /home/step/config/ca.json >/dev/null 2>&1
"$ENGINE" run --rm -v "$STEP_VOLUME:/home/step" --entrypoint cat "$STEP_IMAGE" /home/step/certs/root_ca.crt > "$STEP_ROOT"
files tests/compose.prosody-acme.yaml$(case " ${parts[*]:-} " in *" TACKYGRAM=1 "*) echo :tests/compose.prosody-tackygram.yaml ;; esac)
out=$(mk up 2>&1 || true)
check "make up says who asks for the certificate" matches 'the service acme asks'
check "Prosody starts once it is there" wait_for 120 up
[ "$fail" = 0 ] || compose logs --tail 30 acme prosody
names() { "$ENGINE" run --rm --network "container:$(compose ps -q prosody)" -v "$STEP_ROOT:/r:ro,z" --entrypoint sh "$IMAGE" -c "
    for n in $*; do openssl s_client -connect localhost:5223 -servername \$n -verify_hostname \$n -verify_return_error -CAfile /r </dev/null >/dev/null 2>&1 || exit 1; done"; }
check "its certificate is valid for the domain and conference" names $DOMAIN conference.$DOMAIN
old=$(fingerprint) t0=$(started)
check "a renewed one is served" wait_for 90 changed
check "without a restart" [ "$(started)" = "$t0" ]
out=$(c cinvite ann@$DOMAIN secret-ann)
check "with USER_INVITES=1 an account's invitation makes an account" has "invite: account too"
case " ${parts[*]:-} " in *" ROOMS=mux "*)
    mux=1
    wait_for 90 logged mux "connected as conference.$DOMAIN" || true
    check "the group rooms' component is connected, its certificate copied" logged mux "connected as conference.$DOMAIN"
    out=$(c muxroom ann@$DOMAIN secret-ann conference.$DOMAIN lounge)
    check "a user makes a room there ($out)" matches '^created lounge@conference'
    out=$(c groupchat ann@$DOMAIN secret-ann lounge@conference.$DOMAIN ann "hello mux"; c mammuc bob@$DOMAIN secret-bob lounge@conference.$DOMAIN bob)
    check "and another reads its archive" matches '^archived lounge@conference.*hello mux'
    # the rooms' guests (tests/guests.sh has the same for ejabberd)
    kept() { compose exec -T postgres psql -qAt -U prosody -c "select count(*) from (select \"user\" from prosody union all select \"user\" from prosodyarchive) as x where \"user\" = '$1'"; }
    out=$(c anon $DOMAIN nopow; c anon $DOMAIN wrong; c anon $DOMAIN pow; c anon2 $DOMAIN pow)
    sed 's/^/      /' <<<"$out"
    check "an anonymous login wants the proof of work, over SASL and SASL2 (Bind 2, no token)" \
        eval '[ "$(grep -c "refused not-authorized (proof of work required)" <<<"$out")" = 2 ] &&
              has "anonymous: accepted" "anonymous2: accepted" "bind2: bound" "token: none"'
    client guest localhost 5223 $DOMAIN ann@$DOMAIN lounge@conference.$DOMAIN - 60 > "$state/guest.log" 2>&1 &
    held=$!
    wait_for 90 grep -q '^ready \|Traceback' "$state/guest.log" || true
    out=$(cat "$state/guest.log")
    sed 's/^/      /' <<<"$out"
    guest=$(sed -n "s/^ready \([^@]*\)@.*/\1/p" <<<"$out")
    check "a guest ($guest) speaks in a room" \
        eval '[[ "$guest" =~ ^[0-9]{16,}$ ]] && has "lounge@conference.$DOMAIN message: echoed"'
    check "the fence: nobody else, no other server, no gateway, push, TURN, invitation, password, upload, node, room" \
        eval '[ "$(grep -c "^fence .*: error not-allowed" <<<"$out")" = 8 ] && has "invite create-account: error not-allowed" \
              "password change: error not-allowed" "upload slot: error not-allowed" "pubsub node: error not-allowed" &&
              matches "^room create: join refused .*Guests may not create rooms"'
    check "what it stores is kept while it is there" [ "$(kept "$guest")" -gt 0 ]
    wait $held || true
    sleep 3
    check "and gone when it leaves" [ "$(kept "$guest")" = 0 ]
    client guest localhost 5223 $DOMAIN ann@$DOMAIN lounge@conference.$DOMAIN - 100 > "$state/guest.log" 2>&1 &
    held=$!
    wait_for 90 grep -q '^ready \|Traceback' "$state/guest.log" || true
    guest=$(sed -n "s/^ready \([^@]*\)@.*/\1/p" "$state/guest.log")
    compose kill -s KILL prosody >/dev/null 2>&1
    left=$(kept "$guest")
    wait $held 2>/dev/null || true
    log_look
    # down first: the containers beside share the network of the one killed
    compose down >/dev/null 2>&1 || true
    out=$(compose up -d 2>&1) || { echo "      compose up -d after the crash ended with an error:"; tail -4 <<<"$out" | cut -c1-300 | sed 's/^/        /'; }
    wait_for 90 up || true
    swept() { [ "$(kept "$guest")" = 0 ]; }
    check "after a crash the next start sweeps it ($left rows before), and keeps the accounts" \
        eval '[ "$left" -gt 0 ] && wait_for 20 swept && [ "$(kept ann)" -gt 0 ]'
    # two that log in over SASL2 and never bind: one goes at once, one stays
    idle=($(c anonidle $DOMAIN 0 | sed -n 's/^idle \([^@]*\)@.*/\1/p'))
    left=$(kept "${idle[0]:-none}")
    out=$(c anonidle $DOMAIN 90)
    sed 's/^/      /' <<<"$out"
    idle+=($(sed -n 's/^idle \([^@]*\)@.*/\1/p' <<<"$out"))
    check "a guest that binds nothing is closed after a minute" matches '^closed connection-timeout after [56][0-9] s'
    gone() { [ "$(kept "${idle[0]}")$(kept "${idle[1]}")" = 00 ]; }
    check "and what its login left is gone, as that of one that logged in and went ($left rows before)" \
        eval '[ ${#idle[@]} = 2 ] && [ "$left" -gt 0 ] && wait_for 10 gone'
    out=$(c invitereg $DOMAIN 1234567890123456 secret-n "$(invite $DOMAIN)")
    check "no account takes a guest's name" matches '^register 1234567890123456: error forbidden'
    out=$(c anonflood $DOMAIN 25)
    check "past 20 logins a minute an address is refused ($(xargs <<<"$out"))" \
        eval '! matches "refused 0" && matches "first refusal: temporary-auth-failure (too many guests from this address"' ;;
esac
case " ${parts[*]:-} " in *" TACKYGRAM=1 "*)
    wait_for 60 logged tackygram "connected as telegram.$DOMAIN" || true
    check "the Telegram gateway is connected" logged tackygram "connected as telegram.$DOMAIN"
    out=$(c info ann@$DOMAIN secret-ann telegram.$DOMAIN)
    check "and answers a user ($out)" matches '^info: result'
    compose stop tackygram ${mux:+mux} >/dev/null 2>&1
    out=$(client component localhost 5350 telegram.$DOMAIN "$(secret TELEGRAM_SECRET)" | sort)
    sed 's/^/      /' <<<"$out"
    check "its name is granted the roster, messages, the blocklist and pubsub (XEP-0356), and nothing more" \
        [ "$out" = "$(printf '%s\n' 'handshake: ok' 'privilege iq http://jabber.org/protocol/pubsub: both' \
            'privilege iq urn:xmpp:blocking: both' 'privilege message: outgoing' 'privilege roster: both')" ]
    out=$(client pepnodes localhost 5350 telegram.$DOMAIN "$(secret TELEGRAM_SECRET)" ann@$DOMAIN secret-ann 2>&1 || true)
    check "of pubsub it reaches ann's bookmarks alone, and no OMEMO device list" pep_nodes "$out" telegram
    [ -z "${mux:-}" ] ||
        check "MUX's name is granted nothing" [ "$(client component localhost 5348 conference.$DOMAIN "$(secret MUX_SECRET)" | xargs)" = "handshake: ok privilege: none" ] ;;
esac
case " ${parts[*]:-} " in *" DELTAGRAM=1 "*)
    wait_for 60 logged deltagram "connected as delta.$DOMAIN" || true
    check "the Delta Chat gateway is connected" logged deltagram "connected as delta.$DOMAIN"
    out=$(c info ann@$DOMAIN secret-ann delta.$DOMAIN)
    check "and answers a user ($out)" matches '^info: result'
    out=$(compose exec -T prosody bash -c 'exec 3<>/dev/tcp/127.0.0.1/2525; head -1 <&3; echo QUIT >&3')
    check "its SMTP server answers ($(tr -d "\r" <<<"$out"))" matches '^220 '
    compose stop deltagram >/dev/null 2>&1
    out=$(client component localhost 5351 delta.$DOMAIN "$(secret DELTA_SECRET)" | sort)
    check "its name is granted the roster, messages and pubsub, and nothing more" \
        [ "$out" = "$(printf '%s\n' 'handshake: ok' 'privilege iq http://jabber.org/protocol/pubsub: both' \
            'privilege message: outgoing' 'privilege roster: both')" ]
    out=$(client pepnodes localhost 5351 delta.$DOMAIN "$(secret DELTA_SECRET)" ann@$DOMAIN secret-ann 2>&1 || true)
    check "of pubsub it reaches ann's bookmarks and OpenPGP public keys alone" pep_nodes "$out" delta ;;
esac
log_clean
[ "$fail" = 0 ] || compose logs --tail 60 2>&1 | tail -150
exit $fail
