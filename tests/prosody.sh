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
# account's invitation makes one too, and none with ENABLE_INVITES=0; SCRAM and a
# FAST token over SASL2 and Bind 2, a password change ending the old token;
# XEP-0494's list; the WebSocket and host-meta; an offline message and the
# archive; a room, its archive and a stranger's component unable to make
# one; an upload; a bytestream through the proxy; the account's quota; the push of a message through apushd, sealed, opened with
# the device's key; two accounts on one phone, each told; components with their own secret alone; STUN and TURN with XEP-0215's credentials, no relay to
# the loopback or a private network; a new certificate served with the
# server and a client's connection left running; everything there after make
# down and make up. Then TLS_CERTS=acme on the same deployment against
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
MUX_IMAGE=${MUX_IMAGE:-dev.another.im/another-im/mux:0.4}
TACKYGRAM_IMAGE=${TACKYGRAM_IMAGE:-dev.another.im/another-im/tackygram:latest}
DELTAGRAM_IMAGE=${DELTAGRAM_IMAGE:-dev.another.im/another-im/deltagram:0.1} MAILHOST_IMAGE=${MAILHOST_IMAGE:-dev.another.im/another-im/deltagram-mail:0.1}
STEP_IMAGE=docker.io/smallstep/step-ca@sha256:a2b17872915c193259b75a5474c398326f41bd199f0842093e52cf4182bc8270
DOMAIN=prosody.test IP=192.0.2.60
state=$root/state/$DOMAIN
project anotherim-prosody-test
project_free
export STEP_VOLUME=${STEP_VOLUME:-$COMPOSE_PROJECT_NAME-step} STEP_ROOT=$state/step-root.crt
cd "$root"

mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
menv() { mk env IP=$IP IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" MUX_IMAGE="$MUX_IMAGE" TACKYGRAM_IMAGE="$TACKYGRAM_IMAGE" DELTAGRAM_IMAGE="$DELTAGRAM_IMAGE" MAILHOST_IMAGE="$MAILHOST_IMAGE" "$@" 2>&1; }
files() { export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):tests/compose.prosody.yaml:$(tests/noports.sh "$state")${1:+:$1}; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
pctl() { compose exec -T prosody prosodyctl "$@"; }
client() { xmpp_client "container:$(compose ps -q prosody)" "$@"; }
c() { local cmd=$1; shift; client "$cmd" localhost 5223 "$@" 2>&1 || true; }  # c COMMAND ARGS...
started() { "$ENGINE" inspect -f '{{.State.StartedAt}}' "$(compose ps -q prosody)"; }
matches() { grep -q -- "$1" <<<"$out"; }
logged() { grep -q -- "$2" <<<"$(compose logs --no-log-prefix "$1" 2>&1)"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: COMPOSE_FILE=$COMPOSE_FILE $COMPOSE --env-file $state/compose.env down -v"; return; fi
    [ ! -f "$state/compose.env" ] || compose down -v >/dev/null 2>&1 || true
    "$ENGINE" volume rm -f "$STEP_VOLUME" >/dev/null 2>&1 || true
    "$ENGINE" rm -fv "$COMPOSE_PROJECT_NAME-counter" >/dev/null 2>&1 || true
    wipe
}
on_exit cleanup
[ ! -f "$state/compose.env" ] || { files; compose down -v >/dev/null 2>&1 || true; }
wipe

# --- make env
for s in ENABLE_CLUSTER=1 CAPTCHA_DIFFICULTY=0 REGISTRATION=yes GUESTS_DIFFICULTY=x SQL_POOL=20 UPLOAD_DIR=/tmp ENABLE_INVITES=maybe; do
    out=$(menv SERVER=prosody "$s" || true)
    check "make env SERVER=prosody $s is refused, saying why, and writes nothing" \
        eval 'matches "^make env: .*${s%%=*}" && [ ! -e "$state" ]'
done
menv >/dev/null
check "make env without SERVER is ejabberd's" grep -Eq '^COMPOSE_FILE=(.*:)?compose/ejabberd.yaml:' "$state/compose.env"
# as a deployment from before SERVER is: no line for it, and long started
sed -i '/^SERVER=/d' "$state/compose.env"
rm -f "$state/unstarted"
out=$(menv SERVER=prosody || true)
check "and stays so: a state from before SERVER is not made Prosody's" matches 'this one has SERVER=ejabberd'
wipe
menv SERVER=prosody REGISTRATION_INTERVAL=infinity >/dev/null
menv >/dev/null
check "a make env without SERVER keeps prosody and its settings" \
    eval 'grep -qx SERVER=prosody "$state/compose.env" && grep -qx REGISTRATION_INTERVAL=infinity "$state/settings.env"'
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
out=$(compose exec -T prosody cat /proc/net/tcp /proc/net/tcp6 | awk '$4 == "0A" && $2 !~ /^0B00007F:/ {print $2}' | sort)     # (127.0.0.11 is Docker's own name server)
check "the documented ports, and none else (the components' and 5445 unpublished or on the host's loopback) ($(xargs <<<"$out"))" \
    eval '[ "$(sed "s/.*://" <<<"$out" | sort -u | while read -r p; do printf "%d " 0x$p; done | tr " " "\n" | sort -n | grep -vxE "[45][0-9]{4}" | xargs)" = "5222 5223 5269 5347 5348 5350 5351 5352 5353 5354 5443 5445 7777" ]'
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
check "an account's invitation makes an account, as on ejabberd" has "invite: account too"
out=$(client wsscram localhost 5443 /websocket ann@$DOMAIN secret-ann n 2>&1 || true)
check "the WebSocket on 5443 ($out)" matches 'success'
BOUND=1 web_tokens /websocket ann@$DOMAIN secret-ann
out=$(client pclients wss:/websocket@localhost 5443 ann@$DOMAIN secret-ann 2>&1 || true)
check "her clients on the WebSocket listed and revoked as the others" \
    eval 'has "listed: yes" "its session: closed" && matches "^its token: refused"'
# --- what a client wants to have (XEP-0115): mod_pep asks each time until it knows
out=$(c capslost ann@$DOMAIN secret-ann 2>&1 || true)
sed 's/^/      /' <<<"$out"
check "the first client of a new version gets the last items of the nodes it follows" \
    has "the first of a version, an item from before: asked yes, item yes"
check "one that lost its line before it was asked is asked when it is there again, and gets what is new" \
    has "its line lost, and there again: asked yes, item yes" "its line lost with stream management, and there again: asked yes, item yes"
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
mam() { awk '$1 == "mam" {print $2}'; }
c mamfill bob@$DOMAIN secret-bob carol@$DOMAIN 6 5000 >/dev/null
before=$(pctl shell quota usage bob@$DOMAIN | mam)
pctl shell quota trim $DOMAIN | sed 's/^/      /'
after=$(pctl shell quota usage bob@$DOMAIN | mam)
check "personal data past half the quota costs no history ($before, then $after)" eval '[ "$before" -gt 30000 ] && [ "$before" = "$after" ]'
c mamfill bob@$DOMAIN secret-bob carol@$DOMAIN 9 5000 >/dev/null
before=$(pctl shell quota usage bob@$DOMAIN | mam)
pctl shell quota trim $DOMAIN | sed 's/^/      /'
out=$(pctl shell quota usage bob@$DOMAIN)
after=$(mam <<<"$out")
check "an archive past it loses its oldest messages until it is within ($before, then $after)" \
    eval '[ "$before" -gt 60000 ] && [ "$after" -le 60000 ] && [ "$after" -gt 50000 ]'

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
opened() {  # what was pushed to that phone, or the one of TOKEN, opened: a summary a line
    local of=$both; [ -z "${1:-}" ] || of="token=#$(printf %s "$1" | sha256sum | cut -c1-8)"
    compose logs --no-log-prefix apushd 2>&1 | grep 'msg="demo push envelope"' | grep -F "$of " | sed -n 's/.*apushEncrypted="\{0,1\}\([^ "]*\).*/\1/p' |
        "$ENGINE" run --rm -i --network none --entrypoint lua5.4 -v "$root/prosody/modules/mod_apush:/etc/prosody/apush/mod_apush:ro,z" "$IMAGE" /etc/prosody/apush/mod_apush/test/open.lua $PRIV 2>&1
}
told() {    # the same as ACCOUNT CHAT TIME(ms)
    opened "$@" | python3 -c 'import json, sys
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

# a phone whose session is over: kim follows the room (MUC/Sub), as our apps do
R=room@conference.$DOMAIN
c invitereg $DOMAIN kim secret-kim "$(invite $DOMAIN)" >/dev/null
sub() { c raw kim@$DOMAIN secret-kim "<iq type='set' id='f' to='$R'><$1 xmlns='urn:xmpp:mucsub:0' nick='kim'/></iq>" >/dev/null; }
rang() { { told tok-kim || true; } | awk '$1 == "kim" && $2 ~ /^room@/' | wc -l; }
line() { c groupchat ann@$DOMAIN secret-ann $R ann "$1" >/dev/null; sleep "${2:-6}"; n=$(rang); }
phone() { c fenable kim@$DOMAIN secret-kim push.$DOMAIN tok-kim offline pushModule=demo "apushEncryptionPublicKey=$PUB" "$@" >/dev/null; }
phone; line "not followed"
check "a phone signed out is not rung for a room its person does not follow ($n)" [ "$n" = 0 ]
sub subscribe; line "hello kim"
check "nor silent for one she follows: rung once ($n)" [ "$n" = 1 ]
sleep 25; line "again"
check "and once for the next ($n)" [ "$n" = 2 ]
sleep 25; phone "apushMentionsOnly=$R kim"; line "nobody is named"
check "a room on mentions only stays silent ($n)" [ "$n" = 2 ]
line "kim: look"; m=$n
c raw ann@$DOMAIN secret-ann "<presence to='$R/ann2'><x xmlns='http://jabber.org/protocol/muc'/></presence>" \
    "<message type='groupchat' to='$R' id='mm'><body>kim: look</body><reference xmlns='urn:xmpp:reference:0' type='mention' begin='0' end='3' uri='xmpp:kim@$DOMAIN'/></message>" >/dev/null; sleep 6
n=$(rang)
check "but for a mention ($m, then $n)" [ "$n" = $((m + 1)) ]
sub unsubscribe; sleep 25; phone; line "no more"
check "followed no more, it is silent ($n)" [ "$n" = $((m + 1)) ]

# a name the sender gives themselves (XEP-0172) is no name of kim's
c roster kim@$DOMAIN secret-kim bob@$DOMAIN Bob >/dev/null
claims() {  # claims USER ID NAME CLAIMED: USER writes to kim as "Mom"; the push names NAME and CLAIMED
    c raw $1@$DOMAIN secret-$1 "<message to='kim@$DOMAIN' type='chat' id='$2'><body>it is me</body><nick xmlns='http://jabber.org/protocol/nick'>Mom</nick></message>" >/dev/null
    id=$2; wait_for 20 eval 'opened tok-kim | grep "\"$id\"" >/dev/null' || true     # (wait_for has a $2 of its own)
    said=$(opened tok-kim | grep "\"$id\"" | tail -1) || true
    python3 -c 'import json, sys
s = json.loads(sys.argv[1])
sys.exit((s.get("name"), s.get("claimed", "")) != tuple(sys.argv[2:]))' "$said" "$3" "$4"
}
check "a stranger who says he is Mom: the push names his address, Mom is only claimed" claims ivy mom-1 ivy@$DOMAIN Mom
echo "      $said"
check "a contact who says so: the roster's name alone" claims bob mom-2 Bob ""
echo "      $said"

# --- a new password: every other device is out, its push with it (a stand-in for the push service counts)
c invitereg $DOMAIN dora secret-dora "$(invite $DOMAIN)" >/dev/null
compose stop apushd >/dev/null 2>&1
counter=$COMPOSE_PROJECT_NAME-counter
"$ENGINE" run -d --rm --log-driver "$RIG_LOG" --name "$counter" --network "container:$(compose ps -q prosody)" -v "$root/tests/xmpp-client.py:/c.py:ro,z" "$PYTHON_IMAGE" \
    python3 -u /c.py appserver 127.0.0.1 5347 push.$DOMAIN "$(sed -n 's/^PUSH_SECRET=//p' "$state/prosody.env")" 300 >/dev/null
rung() { { "$ENGINE" logs "$counter" 2>&1 || true; } | sed -n 's/^publish \([a-z]*\)-node .*/\1/p' | sort | uniq -c | xargs; }
check "(the stand-in is connected)" wait_for 20 eval '"$ENGINE" logs "$counter" 2>&1 | grep -x ready >/dev/null'
out=$(c pwends dora@$DOMAIN secret-dora new-dora push.$DOMAIN)
sed 's/^/      /' <<<"$out"
check "a password change that is refused ends nobody" has "a refused change: refused" "the tablet after it: open"
check "one that is done ends the other device within a second" has "the change: result" "the tablet: stream error reset, within a second"
check "and the held one, and both their tokens" has "the phone's held session: gone" "the tablet's token: refused" "the phone's token: refused"
check "the device that changed it stays" has "the laptop: online"
sleep 2; before=$(rung)
c send bob@$DOMAIN secret-bob dora@$DOMAIN "are you there" >/dev/null
wait_for 20 eval '[ "$(rung)" != "$before" ]' || true; sleep 5
echo "      rung before the message: ${before:-none}; after it: $(rung)"
check "a message then rings the device that changed it, and no other" eval '[[ "$(rung)" == *" laptop" ]] && ! grep -E "tablet|phone" <<<"$(rung)" >/dev/null'
client classic localhost 5223 dora@$DOMAIN new-dora 120 >"$state/classic" 2>&1 & classic=$!
wait_for 90 grep -qx "bind: result" "$state/classic" || true     # (she is in before the change, however slow the machine)
t=$SECONDS before=$(rung)
printf 'third-dora\nthird-dora\n' | compose exec -T prosody prosodyctl passwd dora@$DOMAIN >"$state/passwd" 2>&1 || cat "$state/passwd"
wait "$classic" || true
sed 's/^/      /' "$state/classic" | grep -E "bind|done|Error" || true
check "a password set by the administrator ends every session: one that was in, before its time ($((SECONDS - t)) s)" \
    eval 'grep -qx "bind: result" "$state/classic" && ! grep -qx "done" "$state/classic" && [ $((SECONDS - t)) -lt 60 ]'
check "(it is set)" eval 'grep -q "^sasl2 SCRAM-SHA-256: accepted" <<<"$(c mechs dora@$DOMAIN third-dora SCRAM-SHA-256)"'
c send bob@$DOMAIN secret-bob dora@$DOMAIN "and now" >/dev/null; sleep 10
check "and rings nobody any more (${before:-none}, then $(rung))" [ "$(rung)" = "$before" ]
"$ENGINE" rm -fv "$counter" >/dev/null 2>&1 || true
# logins with the old password that had begun before the change, over TLS and over the WebSocket.
# An <authenticate/> without a mechanism is an error in mod_sasl2 itself, which Prosody logs
LOG_EXPECTED+=("mod_sasl2/mod_sasl2.lua:226: assertion failed")
begun() {   # begun WAY HOST PORT OLD NEW NEWER
    local p
    out=$(client pwbegun "$2" "$3" dora@$DOMAIN "$4" "$5" "$6" 2>&1 || true)
    sed 's/^/      /' <<<"$out"
    check "$1: a login under way with the old password while it is changed does not get in, by SASL2 nor by SASL" \
        has "SASL2, begun with the old password: refused" "SASL, signed in with the old password, binds: error not-authorized"
    for p in "one with no mechanism" "one with a token it does not have"; do
        check "$1: nor with an <authenticate/> that begins nothing in between ($p)" has "the old password, and $p in between: refused"
    done
    check "$1: nor to resume a held session, which is gone for the new password too" \
        has "the old password, to resume a held session: refused" "the same with the new one: in, a token"
    check "$1: with the new password it does, on the same stream too" \
        has "the same stream, with the new one: in, a token" "SASL2 begun after the change: in" "SASL begun after it: in" "the device that changed it: result"
}
begun TLS localhost 5223 third-dora fourth-dora fifth-dora
begun WebSocket wss:/websocket@localhost 5443 fifth-dora sixth-dora seventh-dora
compose start apushd >/dev/null 2>&1
wait_for 30 logged apushd msg=connected || true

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

# --- TLS_CERTS=acme, with the parts whose images are here
parts=()
! "$ENGINE" image inspect "$MUX_IMAGE" >/dev/null 2>&1 || parts+=(WITH_MUX=yes ENABLE_GUESTS=1 CONVERTED=1 ENABLE_ROOMS_BY_JOIN=1)   # the rooms of its own are left behind
! "$ENGINE" image inspect "$TACKYGRAM_IMAGE" >/dev/null 2>&1 || parts+=(WITH_TELEGRAM=1 TELEGRAM_API_ID=1 TELEGRAM_API_HASH=x)
! "$ENGINE" image inspect "$DELTAGRAM_IMAGE" "$MAILHOST_IMAGE" >/dev/null 2>&1 || parts+=(WITH_MAIL=1 MAIL_ADMIN=ann)
echo "      with TLS_CERTS=acme ${parts[*]:-and no optional part (their images are not here)}"
log_look
compose down >/dev/null 2>&1
menv TLS_CERTS=acme ENABLE_INVITES=0 GUESTS_DIFFICULTY=1 TLS_ACME_URL=https://localhost:9000/acme/acme/directory ${parts[@]+"${parts[@]}"} | sed 's/^/      /'
"$ENGINE" volume rm -f "$STEP_VOLUME" >/dev/null 2>&1 || true
"$ENGINE" volume create "$STEP_VOLUME" >/dev/null
"$ENGINE" run --rm -v "$STEP_VOLUME:/home/step" -e DOCKER_STEPCA_INIT_NAME=acme-test \
    -e DOCKER_STEPCA_INIT_DNS_NAMES=localhost -e DOCKER_STEPCA_INIT_ACME=true "$STEP_IMAGE" \
    step ca provisioner update acme --x509-default-dur 168h1m --x509-max-dur 168h1m \
    --ca-config /home/step/config/ca.json >/dev/null 2>&1
"$ENGINE" run --rm -v "$STEP_VOLUME:/home/step" --entrypoint cat "$STEP_IMAGE" /home/step/certs/root_ca.crt > "$STEP_ROOT"
files tests/compose.prosody-acme.yaml$(case " ${parts[*]:-} " in *" WITH_TELEGRAM=1 "*) echo :tests/compose.prosody-tackygram.yaml ;; esac)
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
check "with ENABLE_INVITES=0 an account's invitation makes a contact, no account" has "invite: contact only"
case " ${parts[*]:-} " in *" WITH_MUX=yes "*)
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
case " ${parts[*]:-} " in *" WITH_TELEGRAM=1 "*)
    wait_for 60 logged tackygram "connected as telegram.$DOMAIN" || true
    check "the Telegram gateway is connected" logged tackygram "connected as telegram.$DOMAIN"
    out=$(c info ann@$DOMAIN secret-ann telegram.$DOMAIN)
    check "and answers a user ($out)" matches '^info: result'
    compose stop tackygram ${mux:+mux} >/dev/null 2>&1
    out=$(client component localhost 5350 telegram.$DOMAIN "$(secret TELEGRAM_SECRET)" | LC_ALL=C sort)
    sed 's/^/      /' <<<"$out"
    check "its name is granted the roster, messages, the blocklist, pubsub and its bookmarks' options (XEP-0356), and nothing more" \
        [ "$out" = "$(printf '%s\n' 'handshake: ok' 'privilege iq http://jabber.org/protocol/pubsub#owner: both' 'privilege iq http://jabber.org/protocol/pubsub: both' \
            'privilege iq urn:xmpp:blocking: both' 'privilege message: outgoing' 'privilege roster: both')" ]
    out=$(client pepnodes localhost 5350 telegram.$DOMAIN "$(secret TELEGRAM_SECRET)" ann@$DOMAIN secret-ann 2>&1 || true)
    check "of pubsub it reaches ann's bookmarks and their options alone, and no OMEMO device list" pep_nodes "$out" telegram
    [ -z "${mux:-}" ] ||
        check "MUX's name is granted nothing" [ "$(client component localhost 5348 conference.$DOMAIN "$(secret MUX_SECRET)" | xargs)" = "handshake: ok privilege: none" ] ;;
esac
case " ${parts[*]:-} " in *" WITH_MAIL=1 "*)
    wait_for 60 logged deltagram "connected as delta.$DOMAIN" || true
    check "the Delta Chat gateway is connected" logged deltagram "connected as delta.$DOMAIN"
    out=$(c info ann@$DOMAIN secret-ann delta.$DOMAIN)
    check "and answers a user ($out)" matches '^info: result'
    check "ordinary mail's component is connected too" logged deltagram "connected as email.$DOMAIN"
    mailcert() { "$ENGINE" run --rm --network "container:$(compose ps -q mailhost)" -v "$STEP_ROOT:/r:ro,z" "$PYTHON_IMAGE" python3 -c "
import socket, ssl
s = ssl.create_default_context(cafile='/r').wrap_socket(socket.create_connection(('127.0.0.1', 993)), server_hostname='$DOMAIN')
assert all(not n.startswith('mail.') for _, n in s.getpeercert()['subjectAltName']), s.getpeercert()" 2>/dev/null; }
    check "the mail server has the server's certificate, for $DOMAIN, and none for a name of its own" wait_for 180 mailcert
    compose stop deltagram >/dev/null 2>&1
    out=$(client component localhost 5351 delta.$DOMAIN "$(secret DELTA_SECRET)" | sort)
    check "its name is granted the roster and pubsub, and nothing more" \
        [ "$out" = "$(printf '%s\n' 'handshake: ok' 'privilege iq http://jabber.org/protocol/pubsub: both' \
            'privilege roster: both')" ]
    out=$(client pepnodes localhost 5351 delta.$DOMAIN "$(secret DELTA_SECRET)" ann@$DOMAIN secret-ann 2>&1 || true)
    check "of pubsub it reaches ann's bookmarks and OpenPGP public keys alone" pep_nodes "$out" delta ;;
esac
log_clean
[ "$fail" = 0 ] || compose logs --tail 60 2>&1 | tail -150
exit $fail
