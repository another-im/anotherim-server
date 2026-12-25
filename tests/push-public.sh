#!/usr/bin/env bash
# push.<domain> as the public App Server of other servers' accounts
# (XEP-0357 over federation, apushd's public path), end to end on the
# compose deployment `make env PUSH_SERVICE=apushd-public` writes, beside two foreign
# servers that know nothing of ours (tests/compose.push-public.yaml):
#
#   foreign-ej.test   ProcessOne's ejabberd 26.12 image, stock mod_push
#   foreign-pr.test   Prosody 13, the core mod_cloud_notify
#
# all three under a test CA made here (every certificate checked, as on the
# public network: the home server's names push.<domain>).
#
#   tests/push-public.sh        `make test-push-public`: the checks, then down (KEEP=1 keeps it)
#   tests/push-public.sh up     the rig alone, kept running, for libtacky's and
#                               apushd's tests: prints where everything is and
#                               writes it to state/home.test/rig/rig.env
#   tests/push-public.sh down   the rig's containers and volumes go
#
# IMAGE and APUSHD_IMAGE are the images to run (apushd with the public
# path: https://ns.another.im/push/register/0). SX_PORT_BASE (56000) places the
# clients' ports on the host's loopback: the home server's 5222/5223 at
# +122/+123, foreign-ej.test's at +222/+223, foreign-pr.test's at +322/+323.
# foreign-pr.test runs push-public/prosody.cfg.lua, or FOREIGN_PROSODY_CFG
# (push-public/prosody-typical.cfg.lua: the image's default modules, csi_simple
# among them, with mod_mam and a MUC service), with FOREIGN_PROSODY_MODULES
# as /etc/prosody/modules (community modules, or a core module patched);
# for the typical one PROSODY_PUSH_EXTENSIONS=1 loads
# mod_cloud_notify_extensions from there, PROSODY_SMACKS_HIBERNATION sets
# smacks_hibernation_time and PROSODY_LOG_LEVEL the log's level.
# FOREIGN_EJ_COMPOSE is one more compose file, foreign-ej.test's (tests/ejabberd-apush.sh).
#
# The checks: make env writes apushd's public path and its key; apushd is
# connected with it on. On each foreign server an account runs the
# command (its secret), enables push at push.<domain> with the secret and
# a tag, and goes offline; a message to it from its own server is one push
# of kind message, contentless (no envelope); the same account hibernated
# (XEP-0198), a receipt alone is a wake and a message a message. A frozen
# session (the socket open, nothing read: an app its phone froze) is
# pushed at ejabberd for every message once its ack_timeout has closed
# it; at Prosody 13 the first message is, the next ones are counted (a
# note, not a check: 0 until its read timeout closes the connection). A wrong
# secret, and a secret replayed from the other server, are refused:
# ejabberd drops the registration at once (a second message, no second
# publish), Prosody 13.0 never (its push error handler fails). With
# PUBLIC_PUSH_DENY naming foreign-pr.test (make env again, apushd
# restarted) its command and its publishes are refused. Contentless messages
# to one registration within 10 s are two pushes (apushd 0.5 on): the first
# at once, the rest acknowledged and one more when the 10 s end; they do not
# spend the domain's rate. Past that rate a publish is answered `wait`, the
# registration kept: a push gets through once the bucket has refilled.
# apushd never logs a message's text.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
IMAGE=${IMAGE:?IMAGE=<the image of the server>}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
export PODMAN_COMPOSE_WARNING_LOGS=false   # podman compose's banner on stderr
mode=${1:-run}
case $mode in run|up|down) ;; *) echo "usage: $0 [run|up|down]" >&2; exit 2 ;; esac
DOMAIN=home.test EJ=foreign-ej.test PR=foreign-pr.test
state=$root/state/$DOMAIN
project anotherim-home-test
[ "$mode" = down ] || project_free
base=${SX_PORT_BASE:-56000}
export RIG=$state/rig
export SX_HOME_C2S=$((base + 122)) SX_HOME_C2S_TLS=$((base + 123))
export SX_EJ_C2S=$((base + 222)) SX_EJ_C2S_TLS=$((base + 223))
export SX_PR_C2S=$((base + 322)) SX_PR_C2S_TLS=$((base + 323))
export COMPOSE_FILE=compose.yaml:compose.postgres.yaml:tests/compose.push-public.yaml${FOREIGN_EJ_COMPOSE:+:$FOREIGN_EJ_COMPOSE}
cd "$root"
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }

if [ "$mode" = down ]; then
    [ -f "$state/compose.env" ] && compose down -v >/dev/null 2>&1 || true
    echo "down"
    exit 0
fi

home_env() {    # home_env [SETTING=...]: make env for the home server, apushd's demo module beside
    IP=127.0.0.1 make_env IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" PUSH_SERVICE=apushd-public "$@" 2>/dev/null
    # the demo module logs each push; no per-token bucket, so the domain's is the one seen
    python3 - "$state/apushd/settings.json" "${DOMAIN_RATE:-}" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["pushModules"]["demo"] = {"type": "demo", "ratelimit": {"enabled": False}}
if sys.argv[2]:
    s["public"]["domainRate"] = int(sys.argv[2])
json.dump(s, open(sys.argv[1], "w"), indent=2)
PY
}

# The test CA and the three servers' certificates (serverAuth and
# clientAuth: a server's certificate is its client one on s2s too).
cert() {    # cert NAME SAN...: RIG/NAME.crt and .key, and .pem with both
    local name=$1; shift
    local sans; sans=$(printf 'DNS:%s,' "$@"); sans=${sans%,}
    openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$name" \
        -keyout "$RIG/$name.key" -out "$RIG/$name.csr" 2>/dev/null
    printf 'subjectAltName=%s\nbasicConstraints=CA:FALSE\nkeyUsage=digitalSignature\nextendedKeyUsage=serverAuth,clientAuth\n' \
        "$sans" > "$RIG/$name.ext"
    openssl x509 -req -in "$RIG/$name.csr" -CA "$RIG/ca.pem" -CAkey "$RIG/ca.key" -CAcreateserial -days 30 \
        -extfile "$RIG/$name.ext" -out "$RIG/$name.crt" 2>/dev/null
    cat "$RIG/$name.crt" "$RIG/$name.key" > "$RIG/$name.pem"
    rm -f "$RIG/$name.csr" "$RIG/$name.ext"
}

[ -f "$state/compose.env" ] && compose down -v >/dev/null 2>&1 || true
home_env PUBLIC_PUSH_DENY=
check "make env PUSH_SERVICE=apushd-public writes apushd's public path" \
    python3 -c 'import json, sys; p = json.load(open(sys.argv[1]))["public"]; assert p["enabled"] and p["secretKeyPath"] == "/etc/apushd/register-1.key", p' \
    "$state/apushd/settings.json"
check "and its key, once" test -s "$state/apushd/register-1.key"
rm -rf "$RIG"
mkdir -p "$RIG" "$state/certs"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj "/CN=push-public rig CA" \
    -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign \
    -keyout "$RIG/ca.key" -out "$RIG/ca.pem" 2>/dev/null
cert $DOMAIN $DOMAIN conference.$DOMAIN push.$DOMAIN pubsub.$DOMAIN proxy.$DOMAIN upload.$DOMAIN
cert $EJ $EJ conference.$EJ
cert $PR $PR conference.$PR
cp "$RIG/$DOMAIN.pem" "$state/certs/server.pem"
mkdir -p "$RIG/foreign-pr"      # Prosody's certificates directory: its own alone
cp "$RIG/$PR.crt" "$RIG/$PR.key" "$RIG/foreign-pr/"
chmod 0755 "$RIG" "$RIG/foreign-pr"
chmod 0644 "$RIG"/*.* "$RIG"/foreign-pr/* "$state/certs/server.pem"

cleanup() {
    if [ "$mode" = up ] || [ "${KEEP:-0}" = 1 ]; then
        [ "$mode" = up ] || echo "kept: $0 down"
    else
        compose down -v >/dev/null 2>&1 || true
    fi
}
on_exit cleanup

compose up -d >/dev/null 2>&1
listening() {   # listening SERVICE: 5269 (0x1495) is listened on in it
    compose exec -T "$1" sh -c 'cat /proc/net/tcp /proc/net/tcp6' 2>/dev/null | awk '$4 == "0A" && $2 ~ /:1495$/ {f=1} END {exit !f}'
}
for _ in $(seq 90); do
    compose exec -T ejabberd ejabberdctl status >/dev/null 2>&1 &&
        compose exec -T foreign-ej ejabberdctl status >/dev/null 2>&1 &&
        listening foreign-pr && break
    sleep 1
done
for s in ejabberd foreign-ej foreign-pr; do
    listening $s || { echo "$s did not start"; compose logs --tail 30 $s; exit 1; }
done
compose exec -T ejabberd ejabberdctl register ann $DOMAIN secret-ann >/dev/null
for u in alice bob eve; do compose exec -T foreign-ej ejabberdctl register $u $EJ secret-$u >/dev/null; done
for u in carol dave faye; do compose exec -T foreign-pr prosodyctl register $u $PR secret-$u >/dev/null; done
connected() { compose logs apushd 2>&1 | grep -c 'msg=connected' || true; }
for _ in $(seq 30); do [ "$(connected)" -ge 1 ] && break; sleep 1; done

network=$(compose ps -q ejabberd | xargs "$ENGINE" inspect --format '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' | awk '{print $1}')
client() { xmpp_client "$network" "$@"; }

if [ "$mode" = up ]; then
    cat > "$RIG/rig.env" <<EOF
# tests/push-public.sh up: the rig (written $(date -u +%FT%TZ))
SX_COMPOSE="COMPOSE_PROJECT_NAME=$COMPOSE_PROJECT_NAME COMPOSE_FILE=$COMPOSE_FILE RIG=$RIG SX_HOME_C2S=$SX_HOME_C2S SX_HOME_C2S_TLS=$SX_HOME_C2S_TLS SX_EJ_C2S=$SX_EJ_C2S SX_EJ_C2S_TLS=$SX_EJ_C2S_TLS SX_PR_C2S=$SX_PR_C2S SX_PR_C2S_TLS=$SX_PR_C2S_TLS $COMPOSE --project-directory $root --env-file $state/compose.env"
SX_CA=$RIG/ca.pem
SX_PUSH_JID=push.$DOMAIN
SX_PUSH_MODULE=demo
SX_HOME_DOMAIN=$DOMAIN
SX_HOME_C2S=127.0.0.1:$SX_HOME_C2S
SX_HOME_C2S_TLS=127.0.0.1:$SX_HOME_C2S_TLS
SX_HOME_USERS="ann:secret-ann"
SX_EJ_DOMAIN=$EJ
SX_EJ_C2S=127.0.0.1:$SX_EJ_C2S
SX_EJ_C2S_TLS=127.0.0.1:$SX_EJ_C2S_TLS
SX_EJ_USERS="alice:secret-alice bob:secret-bob"
SX_PR_DOMAIN=$PR
SX_PR_C2S=127.0.0.1:$SX_PR_C2S
SX_PR_C2S_TLS=127.0.0.1:$SX_PR_C2S_TLS
SX_PR_USERS="carol:secret-carol dave:secret-dave"
SX_EJ_CONTAINER=$(compose ps -q foreign-ej)
SX_PR_CONTAINER=$(compose ps -q foreign-pr)
SX_HOME_CONTAINER=$(compose ps -q ejabberd)
SX_APUSHD_CONTAINER=$(compose ps -q apushd)
EOF
    cat <<EOF
push-public rig up ($COMPOSE_PROJECT_NAME), test CA $RIG/ca.pem
  $DOMAIN        clients 127.0.0.1:$SX_HOME_C2S (STARTTLS), :$SX_HOME_C2S_TLS (TLS); ann/secret-ann
  push.$DOMAIN   apushd, public path on, module "demo" (logs "demo push token=#<sha256[:4]> kind=...")
  $EJ  ProcessOne ejabberd 26.12, mod_push: 127.0.0.1:$SX_EJ_C2S / :$SX_EJ_C2S_TLS; alice, bob (secret-<name>)
  $PR  Prosody 13, mod_cloud_notify: 127.0.0.1:$SX_PR_C2S / :$SX_PR_C2S_TLS; carol, dave (secret-<name>)
  more users:  $ENGINE exec $(compose ps -q foreign-ej | cut -c1-12) ejabberdctl register U $EJ P
               $ENGINE exec $(compose ps -q foreign-pr | cut -c1-12) prosodyctl register U $PR P
  apushd log:  $ENGINE logs -f $(compose ps -q apushd | cut -c1-12)
  all of it:   $RIG/rig.env; stop with: $0 down
EOF
    exit 0
fi

check "apushd is connected" [ "$(connected)" -ge 1 ]
check "with the public path on" sh -c "$COMPOSE --env-file '$state/compose.env' logs apushd 2>&1 | grep 'msg=\"accepting pushes\"' | tail -1 | grep -q 'public=true'"

fp() { printf '#%s' "$(printf %s "$1" | sha256sum | cut -c1-8)"; }
pushes() {      # pushes TOKEN KIND: how many demo pushes of KIND apushd made to TOKEN
    compose logs --no-log-prefix apushd 2>&1 | grep -F 'msg="demo push"' | grep -F "token=$(fp "$1") " | grep -c " kind=$2 " || true
}
refusals() {    # refusals TOKEN WHY: how many public publishes for TOKEN apushd refused, WHY a word of its line
    compose logs --no-log-prefix apushd 2>&1 | grep -F 'refusing a public push' | grep -F "$2" | grep -c -F "token=$(fp "$1")" || true
}
more() { [ "$($1 "$2" "$3")" -gt "$4" ]; }    # more FUNCTION TOKEN KIND N: above N

settled() {     # settled TOKEN: until apushd holds no message for TOKEN back (10 s after its last push)
    local n
    while n=$(pushes "$1" message); sleep 13; [ "$(pushes "$1" message)" != "$n" ]; do :; done
}

secret_of() { sed -n 's/^secret: //p' <<<"$1"; }
register() {    # register SERVER PORT JID TOKEN TAG: the command's output
    client pubreg "$1" "$2" "$3" "secret-${3%%@*}" "push.$DOMAIN" push-module=demo "node=$4" "tag=$5" 2>&1 || true
}

# foreign-ej.test: alice registers, enables, goes offline; bob writes to her.
out=$(register $EJ 5223 alice@$EJ tok-alice acct-alice)
echo "$out" | sed 's/^/      /'
sa=$(secret_of "$out")
check "alice@$EJ runs the command at push.$DOMAIN over federation: a secret" \
    bash -c 'grep -qxF "register: completed" <<<"$0" && [[ "$1" =~ ^1\.[A-Za-z0-9_-]{43}$ ]]' "$out" "$sa"
out=$(client fenable $EJ 5223 alice@$EJ secret-alice push.$DOMAIN tok-alice offline \
    pushModule=demo "secret=$sa" apushTag=acct-alice 2>&1 || true)
check "she enables push at her server with it ($(head -1 <<<"$out"))" grep -qxF "push: result" <<<"$out"
client fsend $EJ 5223 bob@$EJ secret-bob alice@$EJ message >/dev/null
check "bob's message to her (offline): a push of kind message" wait_for 20 more pushes tok-alice message 0
sleep 2
check "one ($(pushes tok-alice message)), with no envelope" \
    bash -c '[ "$1" = 1 ] && grep -F "token=$2 kind=message" <<<"$0" | grep -q "sealed=false"' \
    "$(compose logs --no-log-prefix apushd 2>&1)" "$(pushes tok-alice message)" "$(fp tok-alice)"

# the tag, when this apushd's demo module logs it (tag=...)
line=$(compose logs --no-log-prefix apushd 2>&1 | grep -F 'msg="demo push"' | grep -F "token=$(fp tok-alice) " | tail -1)
if grep -q ' tag=' <<<"$line"; then
    check "the push carries her tag, acct-alice" grep -q ' tag=acct-alice\b' <<<"$line"
else
    echo "skip  the push's tag (this apushd's demo module does not log it)"
fi

# foreign-pr.test: carol the same; dave writes to her.
out=$(register $PR 5223 carol@$PR tok-carol acct-carol)
sc=$(secret_of "$out")
check "carol@$PR runs the command: a secret" bash -c '[[ "$0" =~ ^1\.[A-Za-z0-9_-]{43}$ ]]' "$sc"
check "a secret of its own (not alice's)" [ "$sc" != "$sa" ]
out=$(client fenable $PR 5223 carol@$PR secret-carol push.$DOMAIN tok-carol offline \
    pushModule=demo "secret=$sc" apushTag=acct-carol 2>&1 || true)
check "she enables push with it ($(head -1 <<<"$out"))" grep -qxF "push: result" <<<"$out"
client fsend $PR 5223 dave@$PR secret-dave carol@$PR message >/dev/null
check "dave's message to her (offline): a push of kind message" wait_for 20 more pushes tok-carol message 0

# Hibernated sessions: a receipt alone is a wake, a message a message.
for who in alice:$EJ:$sa:bob carol:$PR:$sc:dave; do
    IFS=: read -r user server secret sender <<<"$who"
    out=$(client fenable $server 5223 $user@$server secret-$user push.$DOMAIN tok-$user hibernate \
        pushModule=demo "secret=$secret" apushTag=acct-$user 2>&1 || true)
    check "$user hibernates with push enabled ($(head -1 <<<"$out"))" grep -qxF "push: result" <<<"$out"
    # the session's start may push the earlier offline message again (Prosody)
    settled tok-$user
    w=$(pushes tok-$user wake) m=$(pushes tok-$user message)
    client fsend $server 5223 $sender@$server secret-$sender $user@$server receipt >/dev/null
    wait_for 15 more pushes tok-$user wake "$w" || true
    sleep 2
    check "$sender's receipt alone: a wake ($(($(pushes tok-$user wake) - w))) and no message ($(($(pushes tok-$user message) - m)))" \
        [ "$(pushes tok-$user wake)" -gt "$w" -a "$(pushes tok-$user message)" = "$m" ]
    client fsend $server 5223 $sender@$server secret-$sender $user@$server message >/dev/null
    check "$sender's message: a message" wait_for 15 more pushes tok-$user message "$m"
done

# A frozen session: stream management on, the socket open, nothing read or
# written -- an app its phone's system froze with its stream up (Android's
# cached-app freezer). ejabberd closes the connection once its <r/> has
# gone unanswered for ack_timeout (60 s) and from then on pushes as for a
# hibernated session: what was queued by then, and every later message at
# once. Prosody 13 pushes the first message once its <r/> has gone
# unanswered for smacks_max_ack_delay (30 s), and the later ones only after
# its c2s read timeout (840 s) has closed the connection: the core
# mod_smacks fires smacks-ack-delayed once per <r/>, where the community
# module it replaced fired it again for each stanza queued while that ack
# was still owed. eve (foreign-ej.test) and faye (foreign-pr.test), each
# sent messages at 0, 45 and 90 s, counted 30 s after the last; the last
# one comes after ejabberd closed the connection and after Prosody's
# delay was reported.
for who in eve:$EJ faye:$PR; do
    IFS=: read -r user server <<<"$who"
    out=$(register $server 5223 $user@$server tok-$user acct-$user)
    client fenable $server 5223 $user@$server secret-$user push.$DOMAIN tok-$user frozen:180 \
        pushModule=demo "secret=$(secret_of "$out")" apushTag=acct-$user > "$RIG/frozen-$user.log" 2>&1 &
done
check "eve and faye hold frozen sessions with push enabled" \
    wait_for 60 eval 'grep -qx frozen "$RIG/frozen-eve.log" && grep -qx frozen "$RIG/frozen-faye.log"'
for i in 1 2 3; do
    client fsend $EJ 5223 bob@$EJ secret-bob eve@$EJ message >/dev/null & a=$!
    client fsend $PR 5223 dave@$PR secret-dave faye@$PR message >/dev/null & b=$!
    wait $a $b
    [ $i = 3 ] || sleep 45
done
sleep 30
check "$EJ: the frozen session's messages pushed, the last at once ($(pushes tok-eve message) pushes)" \
    [ "$(pushes tok-eve message)" -ge 2 ]
check "$PR: the first one pushed ($(pushes tok-faye message))" [ "$(pushes tok-faye message)" -ge 1 ]
echo "note  $PR: $(( $(pushes tok-faye message) - 1 )) of the other two pushed before the read timeout (Prosody 13.0: 0)"
wait

# A wrong secret, and alice's secret replayed from the other server: refused;
# ejabberd drops the registration at once (no second publish).
forged="1.$(head -c 32 /dev/urandom | base64 | tr '+/' '-_' | tr -d = | cut -c1-43)"
out=$(client fenable $EJ 5223 bob@$EJ secret-bob push.$DOMAIN tok-forged offline \
    pushModule=demo "secret=$forged" apushTag=acct-bob 2>&1 || true)
check "bob enables push with a made-up secret ($(head -1 <<<"$out"))" grep -qxF "push: result" <<<"$out"
client fsend $EJ 5223 alice@$EJ secret-alice bob@$EJ message >/dev/null
check "a message to him: refused, no valid secret" wait_for 15 more refusals tok-forged "no valid secret" 0
check "and not pushed" [ "$(pushes tok-forged message)$(pushes tok-forged wake)" = 00 ]
sleep 2
client fsend $EJ 5223 alice@$EJ secret-alice bob@$EJ message >/dev/null
sleep 5
check "$EJ dropped the registration: no second publish ($(refusals tok-forged "no valid secret"))" \
    [ "$(refusals tok-forged "no valid secret")" = 1 ]
out=$(client fenable $PR 5223 dave@$PR secret-dave push.$DOMAIN tok-alice offline \
    pushModule=demo "secret=$sa" apushTag=acct-alice 2>&1 || true)
check "dave@$PR enables push with alice's token, tag and secret ($(head -1 <<<"$out"))" grep -qxF "push: result" <<<"$out"
before=$(pushes tok-alice message)
client fsend $PR 5223 carol@$PR secret-carol dave@$PR message >/dev/null
check "a message to him: refused, the secret is $EJ's" wait_for 15 more refusals tok-alice "domain=$PR" 0
check "and not pushed ($(($(pushes tok-alice message) - before)))" [ "$(pushes tok-alice message)" = "$before" ]
sleep 2
client fsend $PR 5223 carol@$PR secret-carol dave@$PR message >/dev/null
sleep 5
# Prosody 13.0's mod_cloud_notify drops no registration for an error
check "$PR's second publish: refused again ($(refusals tok-alice "domain=$PR")), not pushed" \
    [ "$(refusals tok-alice "domain=$PR")" = 2 -a "$(pushes tok-alice message)" = "$before" ]
check "apushd logged no text of any message" \
    bash -c '! grep -qiE "hello from|new message" <<<"$0"' "$(compose logs --no-log-prefix apushd 2>&1)"

# A denied domain (make env PUBLIC_PUSH_DENY=..., apushd restarted): its
# command and its publishes are refused, the other server's still pushed.
home_env PUBLIC_PUSH_DENY=$PR
check "make env PUBLIC_PUSH_DENY=$PR puts it in deniedDomains" \
    python3 -c 'import json, sys; assert json.load(open(sys.argv[1]))["public"]["deniedDomains"] == [sys.argv[2]]' \
    "$state/apushd/settings.json" "$PR"
n=$(connected)
compose restart apushd >/dev/null 2>&1
wait_for 30 eval '[ "$(connected)" -gt "$n" ]' || true
out=$(register $PR 5223 carol@$PR tok-carol2 acct-carol)
check "carol's command is refused ($(head -1 <<<"$out"))" grep -qxF "register: error forbidden" <<<"$out"
client fsend $PR 5223 dave@$PR secret-dave carol@$PR message >/dev/null
check "dave's message to her: refused, a denied domain" wait_for 15 more refusals tok-carol "denied domain" 0
before=$(pushes tok-alice message)
client fsend $EJ 5223 bob@$EJ secret-bob alice@$EJ message >/dev/null
check "bob's message to alice still a push" wait_for 15 more pushes tok-alice message "$before"

# A burst to one registration: the first message at once, the rest held for
# one more push 10 s later, none of them on the domain's rate (3 a minute here).
rate() {        # rate N: the domain's rate N a minute, apushd restarted
    DOMAIN_RATE=$1 home_env PUBLIC_PUSH_DENY=
    n=$(connected)
    compose restart apushd >/dev/null 2>&1
    wait_for 30 eval '[ "$(connected)" -gt "$n" ]' || true
}
limited() { compose logs --no-log-prefix apushd 2>&1 | grep -F 'domain over its rate' | grep -c -F "domain=$EJ" || true; }
rate 3
before=$(pushes tok-alice message) waits=$(limited)
client fsend $EJ 5223 bob@$EJ secret-bob alice@$EJ message message message message message message >/dev/null
sleep 5
got=$(($(pushes tok-alice message) - before)) waits=$(($(limited) - waits))
check "six messages at once: 1 pushed ($got), the rest held, none answered wait ($waits)" [ "$got" = 1 -a "$waits" = 0 ]
check "one more push for them when the 10 s end" wait_for 15 more pushes tok-alice message $((before + 1))
sleep 5
check "and no third ($(($(pushes tok-alice message) - before)))" [ "$(pushes tok-alice message)" = $((before + 2)) ]

# A domain over its rate (1 a minute here): answered wait, and the foreign
# server keeps the registration.
rate 1
before=$(pushes tok-alice message) waits=$(limited)
client fsend $EJ 5223 bob@$EJ secret-bob alice@$EJ message message message >/dev/null
sleep 5
got=$(($(pushes tok-alice message) - before)) waits=$(($(limited) - waits))
check "three messages with a rate of 1 a minute: 1 pushed ($got), the rest answered wait ($waits)" [ "$got" = 1 -a "$waits" = 2 ]
sleep 60
before=$(pushes tok-alice message)
client fsend $EJ 5223 bob@$EJ secret-bob alice@$EJ message >/dev/null
check "the registration kept: a message a minute later is pushed" wait_for 15 more pushes tok-alice message "$before"

if [ "$fail" != 0 ]; then
    for s in apushd ejabberd foreign-ej foreign-pr; do echo "--- $s:"; compose logs --tail 25 $s 2>&1; done
fi
exit "$fail"
