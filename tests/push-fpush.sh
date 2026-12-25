#!/usr/bin/env bash
# Monal's push App Server, fpush (github.com/monal-im/fpush, the commit in
# tests/fpush/Dockerfile), with a deployment make env writes, on any of the
# three servers. No push leaves the machine: Apple and Google are stand-ins.
#
#   tests/push-fpush.sh ejabberd|prosody|openfire [instead|beside]     `make test-push-fpush [SERVER=...]`
#
#   instead   fpush in apushd's place: push.<domain>, with apushd's secret,
#             and the server's stock push alone. ejabberd: make env
#             APUSHD=0; the other two, which that does not go with yet: Prosody:
#             mod_cloud_notify, "apush" cut out of prosody.cfg.lua; Openfire:
#             Ignite Realtime's pushnotification plugin put in, beside which
#             our plugin's push stays off
#   beside    the deployment as it comes, apushd and our module running, and
#             clients that name an fpush: a component here (fpush.<domain>),
#             and one of another server, reached over federation
#             (push.away.fedrig), which is how Monal's users are served
#
# Without the second word both, one after the other. IMAGE is the server's.
# FPUSH_TEST_IMAGE is built when it is not there (the first time ~10 min).
# PUSHNOTIFICATION_JAR is the plugin's file, else it is downloaded.
#
# The accounts of each place (home, away), a registration each: off (signed
# out), hib (its session held, XEP-0198, in a room), goo (signed out, Google),
# nof (no publish-options: fpush's default module), dis (enabled, then
# disabled), dead (a token Apple no longer knows); on `instead` also busy (Apple
# is down for its first push), lim (fpush's own limit on, as it comes: a push
# in 20 s and one waiting; off for the others, so that every publish is seen)
# and sec (a field before pushModule). What is counted for each: the publishes
# the server gives fpush, on the wire, and the pushes at the stand-in.
#
# Checked: one push for a message, an OMEMO message, a room's message, a call's
# propose; the same after the server is started again, with no new enable;
# after fpush was away (its name has no address, as in a deployment); on
# ejabberd's `instead` a phone with our app, registered while apushd ran:
# nothing of it reaches fpush, and with APUSHD=1 again it is pushed; none to a disabled registration; a dead token
# published once and then no more (ejabberd, our Openfire plugin); no word of a message and no sender in what
# fpush is given. Printed as `is:`, not checked: what is fpush's or a stock
# server's own.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-} way=${2:-}
case $SERVER in ejabberd|prosody|openfire) ;; *) echo "usage: $0 ejabberd|prosody|openfire [instead|beside]" >&2; exit 2 ;; esac
IMAGE=${IMAGE:?IMAGE=<the image of the server>}
if [ -z "$way" ]; then
    "$0" "$SERVER" instead || fail=1
    "$0" "$SERVER" beside || fail=1
    exit $fail
fi
case $way in instead|beside) ;; *) echo "usage: $0 ejabberd|prosody|openfire [instead|beside]" >&2; exit 2 ;; esac
COMPOSE=${COMPOSE:-$ENGINE compose}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
commit=$(sed -n 's/^ARG FPUSH_COMMIT=//p' "$here/fpush/Dockerfile")
export FPUSH_TEST_IMAGE=${FPUSH_TEST_IMAGE:-localhost/anotherim-fpush-test:${commit:0:7}}
export PODMAN_COMPOSE_WARNING_LOGS=false
DOMAIN=fp-$SERVER.fedrig IP=127.0.0.1
state=$root/state/$DOMAIN work=$root/state/$DOMAIN/rig
export RIG=$work
project anotherim-fpush-$SERVER
CLIENT=$COMPOSE_PROJECT_NAME-client
cd "$root"
"$ENGINE" image inspect "$FPUSH_TEST_IMAGE" >/dev/null 2>&1 || {
    echo "      building fpush at $commit"
    "$ENGINE" build --cpu-quota 200000 --cpu-period 100000 -t "$FPUSH_TEST_IMAGE" "$here/fpush" >/dev/null
}
off() { grep -qx APUSHD=0 "$state/settings.env"; }
compose() { COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):tests/compose.push-fpush.yaml:$RIG/server.yaml$(off || echo ":$RIG/apushd.yaml") \
    $COMPOSE --env-file "$state/compose.env" "$@"; }
wipe() { rm -f "$state.log"; [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || "$ENGINE" unshare rm -rf "$state"; }
down() {
    "$ENGINE" rm -f -t 0 "$CLIENT" >/dev/null 2>&1 || true
    [ ! -f "$RIG/server.yaml" ] || compose down -v -t 5 >/dev/null 2>&1 || true
}
cleanup() {
    local j     # a client left in the background, and what it follows
    for j in $(jobs -p); do kill $(ps -o pid= --ppid "$j") "$j" 2>/dev/null || true; done
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN"; return; fi
    down; wipe
}
project_free
on_exit cleanup
wipe

# --- the deployment, the certificates, fpush's settings
menv() {    # menv [SETTING...]: make env, and apushd's demo module, which logs each push
    make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP SERVER=$SERVER IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" \
        REGISTRATION_TIMEOUT=infinity "$@" >/dev/null 2>"$state.log" || { cat "$state.log"; exit 1; }
python3 - "$state/apushd/settings.json" <<'EOF'
import json, sys
s = json.load(open(sys.argv[1])); s["pushModules"]["demo"] = {"type": "demo", "ratelimit": {"enabled": False}}; json.dump(s, open(sys.argv[1], "w"), indent=2)
EOF
}
mkdir -p "$root/state"
menv
mkdir -p "$RIG" "$RIG/away" "$RIG/fpush-home" "$RIG/fpush-away" "$RIG/log-home" "$RIG/log-away" "$state/certs"
chmod 0777 "$RIG/log-home" "$RIG/log-away"
ca() { openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj "/CN=$1" \
    -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign -keyout "$RIG/ca.key" -out "$RIG/ca.pem" 2>/dev/null; }
cert() {    # cert NAME SAN...: RIG/NAME.crt and .key
    local name=$1; shift
    local sans; sans=$(printf 'DNS:%s,' "$@"); sans=${sans%,}
    openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$name" -keyout "$RIG/$name.key" -out "$RIG/$name.csr" 2>/dev/null
    printf 'subjectAltName=%s\nbasicConstraints=CA:FALSE\nkeyUsage=digitalSignature\nextendedKeyUsage=serverAuth,clientAuth\n' "$sans" > "$RIG/ext"
    openssl x509 -req -in "$RIG/$name.csr" -CA "$RIG/ca.pem" -CAkey "$RIG/ca.key" -CAcreateserial -days 30 -extfile "$RIG/ext" -out "$RIG/$name.crt" 2>/dev/null
}
ca "push-fpush rig CA"
cert $DOMAIN $DOMAIN conference.$DOMAIN push.$DOMAIN fpush.$DOMAIN
cert away.fedrig away.fedrig push.away.fedrig
cert services api.push.apple.com api.development.push.apple.com fcm.googleapis.com oauth2.googleapis.com
cert im.monal.test im.monal.test      # the app's certificate, as Apple would give one
openssl pkcs12 -export -in "$RIG/im.monal.test.crt" -inkey "$RIG/im.monal.test.key" -passout pass:test -out "$RIG/apns.p12"
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$RIG/google.key" 2>/dev/null
cat "$RIG/$DOMAIN.crt" "$RIG/$DOMAIN.key" > "$state/certs/server.pem"
cp "$RIG/away.fedrig.crt" "$RIG/away.fedrig.key" "$RIG/ca.pem" "$RIG/away/"
cat > "$RIG/away.cfg.lua" <<'EOF'
-- tests/push-fpush.sh's away.fedrig: Prosody as its image is, with an fpush
admins = { }
modules_enabled = { "roster"; "saslauth"; "tls"; "dialback"; "disco"; "ping"; "posix"; "s2s_bidi"; }
daemonize = false
pidfile = "/var/run/prosody/prosody.pid"
storage = "internal"
authentication = "internal_hashed"
s2s_require_encryption = true
s2s_secure_auth = true
component_interfaces = { "*" }
unbound = { hoststxt = true }
log = { { levels = { min = "info" }, to = "console" } }
certificates = "/rig"
ssl = { cafile = "/rig/ca.pem" }
VirtualHost "away.fedrig"
Component "push.away.fedrig"
	component_secret = "awaysecret"
EOF
push_secret=$(sed -n 's/^EJABBERD_MACRO_PUSH_COMPONENT={[^:]*: {password: \([A-Za-z0-9]*\)}.*/\1/p' "$state/secrets.env")
home=fpush.$DOMAIN home_secret=fpushsecret component=5347
[ "$way" = beside ] || home=push.$DOMAIN home_secret=$push_secret
[ "$SERVER$way" != ejabberdbeside ] || component=5350
settings() {    # settings DIR NAME SECRET: fpush's settings.json and its keys
    cp "$RIG/ca.pem" "$RIG/services.crt" "$RIG/services.key" "$RIG/apns.p12" "$RIG/$1/"
    python3 - "$RIG/google.key" "$RIG/$1" "$2" "$3" <<'EOF'
import json, sys
key, out, name, secret = sys.argv[1:]
json.dump({"type": "service_account", "project_id": "test", "private_key_id": "1", "private_key": open(key).read(),
           "client_email": "test@test.iam.gserviceaccount.com", "client_id": "1", "auth_uri": "https://oauth2.googleapis.com/auth",
           "token_uri": "https://oauth2.googleapis.com/token"}, open(out + "/fcm.json", "w"))
apple = {"type": "apple", "apns": {"certFilePath": "/rig/apns.p12", "certPassword": "test", "topic": "im.monal.test"}}
json.dump({"component": {"componentHostname": name, "componentKey": secret, "serverHostname": "127.0.0.1", "serverPort": 15347},
           "pushModules": {"monalProdiOS": dict(apple, is_default_module=True, ratelimit={"enabled": False}),
                           "limited": apple,
                           "google": {"type": "google", "fcm": {"fcmSecretPath": "/rig/fcm.json"}, "ratelimit": {"enabled": False}}}},
          open(out + "/settings.json", "w"), indent=2)
EOF
}
settings fpush-home "$home" "$home_secret"
settings fpush-away push.away.fedrig awaysecret
printf '%s\n' 'services:' '  apushd:' '    environment:' '      APUSHD_LOG: debug' '    cpus: 0.1' '    mem_limit: 128m' > "$RIG/apushd.yaml"

# --- the server: the rig's CA, and the way's changes to its configuration
mounts=()
case $SERVER in
    ejabberd)
        mounts=("$RIG/ca.pem:/opt/ejabberd/conf/cacert.pem" "$RIG/ca.pem:/etc/ssl/certs/ca-certificates.crt") ;;
    prosody)
        mounts=("$RIG/ca.pem:/etc/ssl/certs/$(openssl x509 -hash -noout -in "$RIG/ca.pem").0" "$RIG/prosody.cfg.lua:/etc/prosody/prosody.cfg.lua")
        if [ "$way" = instead ]; then sed 's/"cloud_notify"; "apush";/"cloud_notify";/' prosody/prosody.cfg.lua > "$RIG/prosody.cfg.lua"
        else { cat prosody/prosody.cfg.lua; printf 'Component "%s"\n\tcomponent_secret = "%s"\n' "$home" "$home_secret"; } > "$RIG/prosody.cfg.lua"; fi ;;
    openfire)
        "$ENGINE" run --rm --user 0 --entrypoint keytool -v "$RIG:/rig:z" "$IMAGE" -importcert -noprompt -alias rig \
            -file /rig/ca.pem -keystore /rig/truststore -storepass changeit -storetype JKS >/dev/null 2>&1
        "$ENGINE" unshare chmod 0644 "$RIG/truststore" 2>/dev/null || chmod 0644 "$RIG/truststore"
        mounts=("$RIG/truststore:/opt/openfire/resources/security/truststore")
        if [ "$way" = instead ]; then
            if [ -n "${PUSHNOTIFICATION_JAR:-}" ]; then cp "$PUSHNOTIFICATION_JAR" "$RIG/pushnotification.jar"
            else curl -sfLo "$RIG/pushnotification.jar" https://www.igniterealtime.org/projects/openfire/plugins/1.1.1/pushnotification.jar; fi
            echo "4581ce24bbaa76eeaad7b19aed670be28e56ef1f296d01807f498919476ff02a  $RIG/pushnotification.jar" | sha256sum -c --quiet
            mounts+=("$RIG/pushnotification.jar:/opt/openfire/plugins/pushnotification.jar")
        fi ;;
esac
{
    printf '%s\n' 'services:' "  $SERVER:" '    cpus: 1' '    mem_limit: 2g' '    ports: !reset []' '    networks:' '      default:' \
        "        aliases: [$DOMAIN, conference.$DOMAIN]" '    volumes:'
    printf '      - %s:ro,z\n' "${mounts[@]}"
    # another component on ejabberd: the map of a part that is off
    [ "$SERVER$way" != ejabberdbeside ] || printf '%s\n' '    environment:' "      EJABBERD_MACRO_TELEGRAM_COMPONENT: '{$home: {password: $home_secret}}'"
    printf '%s\n' '  fpush:' '    environment:' "      COMPONENT: $SERVER:$component"
} > "$RIG/server.yaml"
chmod -R a+rX "$RIG"; chmod 0644 "$state/certs/server.pem"

sctl() {
    case $SERVER in
        ejabberd) compose exec -T ejabberd ejabberdctl "$@" ;;
        prosody) compose exec -T prosody prosodyctl "$@" ;;
        openfire) compose exec -T openfire openfirectl "$@" ;;
    esac
}
ready() {
    case $SERVER in
        ejabberd) sctl status ;;
        prosody) sctl shell "server:version()" ;;
        openfire) grep -q 'is running' <<<"$(sctl status)" ;;
    esac >/dev/null 2>&1
}
handshakes() { cat "$RIG/log-$1/given" 2>/dev/null | grep -c '<handshake' || true; }
more_handshakes() { [ "$(handshakes "$1")" -gt "$2" ]; }
places=home parts="$SERVER fpush"
[ "$way" = instead ] || { places="home away"; parts="$SERVER apushd fpush away fpush-away"; }
switched=; [ "$SERVER$way" != ejabberdinstead ] || { switched=1; parts="$SERVER apushd"; }
compose up -d $parts >"$RIG/up.log" 2>&1 || { tail -5 "$RIG/up.log"; exit 1; }
wait_for 300 ready || { echo "the server did not start"; compose logs --tail 40 $SERVER; exit 1; }
[ "$SERVER$way" != openfirebeside ] || compose exec -T postgres psql -qAt -U openfire -d openfire -c \
    "INSERT INTO ofExtComponentConf (subdomain, wildcard, secret, permission) VALUES ('fpush', 0, '$home_secret', 'allowed')"
echo "      $SERVER, $way: $IMAGE, fpush ${commit:0:7}"
our=(pushModule=demo apushEncryptionPublicKey=B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw= apushCalls=also)
fp() { printf '#%s' "$(printf %s "$1" | sha256sum | cut -c1-8)"; }
ours() { compose logs --no-log-prefix apushd 2>&1 | grep -F 'msg="demo push"' | grep -cF "token=$(fp ourapp) " || true; }
more_ours() { [ "$(ours)" -gt "$1" ]; }
linked() { grep -q msg=connected <<<"$(compose logs --no-log-prefix apushd 2>&1)"; }
to_our() { xmpp_client "$net" send $DOMAIN 5223 ourbob@$DOMAIN secret-ourbob "our@$DOMAIN" "$1" >/dev/null 2>&1 || echo "      (the client failed)"; }
net_of() { "$ENGINE" inspect --format '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' "$(compose ps -q $SERVER)" | awk '{print $1}'; }
if [ -n "$switched" ]; then     # our app registers while apushd runs; then apushd goes and fpush comes
    net=$(net_of)
    for u in our ourbob; do sctl register $u $DOMAIN secret-$u >/dev/null; done
    wait_for 60 linked || true
    out=$(xmpp_client "$net" fenable $DOMAIN 5223 our@$DOMAIN secret-our push.$DOMAIN ourapp offline "${our[@]}" 2>&1 || true)
    check "APUSHD=1: a phone with our app enables push" grep -q '^push: result' <<<"$out"
    to_our one; check "and is pushed by apushd" wait_for 20 more_ours 0
    compose rm -sf apushd >/dev/null 2>&1
    menv APUSHD=0
    check "APUSHD=0: the deployment has no apushd" eval '! grep -qx apushd <<<"$(compose config --services 2>/dev/null)"'
    compose up -d $SERVER fpush >"$RIG/up.log" 2>&1 || { tail -5 "$RIG/up.log"; exit 1; }
    wait_for 300 ready || { echo "the server did not start with APUSHD=0"; compose logs --tail 40 $SERVER; exit 1; }
fi
for p in $places; do
    check "fpush connected as $([ $p = home ] && echo "$home" || echo push.away.fedrig)" wait_for 60 more_handshakes $p 0
done

# --- the accounts
net=$(net_of)
clients_up; touch "$RIG/maker" "$RIG/dave"
tok() { printf '%s%s%064d' "$1" "$2" 0; }     # tok USER PLACE: fpush's limit ignores a token of less than 64 characters
jid() { [ "$1" = home ] && echo "$home" || echo push.away.fedrig; }
users="off hib goo nof dis dead"
[ "$way" = beside ] || users="$users busy lim sec"
register() { case $SERVER in ejabberd|prosody) sctl register "$1" $DOMAIN "secret-$1" ;; openfire) sctl register "$1" "secret-$1" ;; esac >/dev/null 2>"$RIG/register.log" || { cat "$RIG/register.log"; exit 1; }; }
for u in bob maker dave; do register $u; done
room=talk@conference.$DOMAIN
in_room() { echo "<presence to='$room/$1'><x xmlns='http://jabber.org/protocol/muc'><history maxstanzas='0'/></x></presence>"; }
x hold $DOMAIN 5223 maker@$DOMAIN secret-maker 400 "$(in_room maker)" +2 \
    "<iq type='set' id='cfg' to='$room'><query xmlns='http://jabber.org/protocol/muc#owner'><x xmlns='jabber:x:data' type='submit'/></query></iq>" >"$RIG/maker" 2>&1 &
wait_for 30 grep -qxF sent "$RIG/maker" || true
phones=()
for p in $places; do
    for u in $users; do
        register $u-$p
        f=pushModule=monalProdiOS st=offline
        case $u in
            hib) st=hibernated f+=",join=$room/hib-$p" ;; goo) f=pushModule=google ;; nof) f= ;; lim) f=pushModule=limited ;;
            sec) f=secret=s3cr3t,$f ;;
        esac
        phones+=("$u-$p,$st,$(jid $p),$(tok $u $p)${f:+,$f}")
    done
done
if [ "$way" = beside ]; then    # our app on the same account, at apushd
    phones+=("off-home,offline,push.$DOMAIN,ourapp,$(IFS=,; echo "${our[*]}")")
fi
x fleet $DOMAIN 5223 $DOMAIN 1 "${phones[@]}" >"$RIG/fleet" 2>&1 || true
check "${#phones[@]} phones enabled push and left" eval 'grep -qxF ready "$RIG/fleet" && ! grep "^failed" "$RIG/fleet"'
for p in $places; do
    out=$(x iqset $DOMAIN 5223 dis-$p@$DOMAIN secret-dis-$p dis-$p@$DOMAIN "<disable xmlns='urn:xmpp:push:0' jid='$(jid $p)' node='$(tok dis $p)'/>" 2>&1 || true)
    check "$p: dis disables its registration" grep -q '^iq: result' <<<"$out"
done
sleep 3

# --- what is counted
given() { { grep -oE "<publish node=.$(tok $1 $2)" "$RIG/log-$2/given" 2>/dev/null || true; } | wc -l; }
pushed() { cat "$RIG/log-$2/pushes" 2>/dev/null | grep -cE "^(apns|fcm) $(tok $1 $2) " || true; }
declare -A g0 p0 g n
mark() { local p u; for p in $places; do for u in $users; do g0[$u-$p]=$(given $u $p); p0[$u-$p]=$(pushed $u $p); done; done; }
counted() {     # counted STEP USER...: publishes and pushes since the mark
    local step=$1 p u row; shift
    for p in $places; do
        row=
        for u; do
            g[$step-$u-$p]=$(($(given $u $p) - g0[$u-$p])); n[$step-$u-$p]=$(($(pushed $u $p) - p0[$u-$p]))
            row+=" $u ${g[$step-$u-$p]}/${n[$step-$u-$p]}"
        done
        echo "      $step, $p (given/pushed):$row"
    done
}
one() { [ "${g[$1-$2-$3]}" = 1 ] && [ "${n[$1-$2-$3]}" = 1 ]; }
none() { [ "${g[$1-$2-$3]}" = 0 ] && [ "${n[$1-$2-$3]}" = 0 ]; }
is() { echo "is:   $*"; }
to_all() {      # to_all XML USER...: bob sends it to each, at every place
    local xml=$1 p u all=(); shift
    for p in $places; do for u; do all+=("<message type='chat' id='m$RANDOM$RANDOM' to='$u-$p@$DOMAIN'>$xml</message>"); done; done
    x raw $DOMAIN 5223 bob@$DOMAIN secret-bob "${all[@]}" >/dev/null 2>&1 || echo "      (the client failed)"
}
step() {        # step NAME XML USER...
    local s=$1 xml=$2; shift 2
    mark; to_all "$xml" "$@"; sleep "${WAIT:-8}"; counted $s "$@"
}
words="<body>the words nobody but us may read</body>"
omemo="<encrypted xmlns='eu.siacs.conversations.axolotl'><header sid='1'><key rid='2'>AAAA</key><iv>AAAA</iv></header><payload>BBBB</payload></encrypted><store xmlns='urn:xmpp:hints'/>"
all_one() { local s=$1 what=$2 p u; shift 2; for p in $places; do for u; do check "$p: $what to $u: one push (${g[$s-$u-$p]}/${n[$s-$u-$p]})" one $s $u $p; done; done; }

[ "$way" = instead ] || o=$(ours)
step message "$words" $users
all_one message "a message" off hib goo nof
[ -z "$switched" ] || to_our two
[ "$way" = instead ] || check "our app on the same account: one push at apushd ($(($(ours) - o)))" [ $(($(ours) - o)) = 1 ]
step again "$words" $users
all_one again "a second message" off hib goo nof
for p in $places; do
    check "$p: a disabled registration gets nothing" eval "none message dis $p && none again dis $p"
    # by whom the registration is kept: ejabberd's mod_push and our Openfire plugin drop it at the first refusal,
    # Prosody's mod_cloud_notify after push_max_errors (16) in a row
    case $SERVER$way in
        ejabberd*|openfirebeside)
            check "$p: a dead token is published once (${g[message-dead-$p]}) and then no more (${g[again-dead-$p]})" \
                [ "${g[message-dead-$p]}/${g[again-dead-$p]}" = 1/0 ] ;;
        *) is "$p: a dead token: ${g[message-dead-$p]}, then ${g[again-dead-$p]} more published (${n[again-dead-$p]} at Apple)" ;;
    esac
done
if [ "$way" = instead ]; then
    is "Apple down for one push: the next message is $(one again busy home && echo pushed || echo "NOT pushed: the registration is gone")"
    is "a field before pushModule: $(one message sec home && echo pushed || echo "given to fpush ${g[message-sec-home]}, pushed ${n[message-sec-home]}")"
fi
step encrypted "<body>I sent you an OMEMO encrypted message</body>$omemo" off hib
all_one encrypted "an OMEMO message" off hib
step sealed "$omemo" off hib
for p in $places; do is "$p: an OMEMO message without a body: off ${n[sealed-off-$p]}, hib ${n[sealed-hib-$p]}"; done
step receipt "<received xmlns='urn:xmpp:receipts' id='m1'/>" off hib
for p in $places; do is "$p: a receipt: off ${n[receipt-off-$p]}, hib ${n[receipt-hib-$p]} (fpush shows any publish as a message)"; done
# dave is in the room before he is counted: his coming is a stanza too
mark
x hold $DOMAIN 5223 dave@$DOMAIN secret-dave 30 "$(in_room dave)" +10 "<message type='groupchat' id='r1' to='$room'>$words</message>" >"$RIG/dave" 2>&1 &
dave=$!
wait_for 30 grep -qxF ready "$RIG/dave" || true
sleep 7; counted join hib; mark
wait_for 20 grep -qxF sent "$RIG/dave" || true
sleep "${WAIT:-8}"; counted room hib
for p in $places; do is "$p: somebody entering the room: ${n[join-hib-$p]} pushes"; done
all_one room "a room's message" hib
mark; wait $dave || true
sleep "${WAIT:-8}"; counted leave hib     # his going is one more, not the call's
step call "<propose xmlns='urn:xmpp:jingle-message:0' id='call-1'><description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/></propose><store xmlns='urn:xmpp:hints'/>" off hib
if [ "$SERVER$way" = openfireinstead ]; then is "the stock plugin and a call: off ${n[call-off-home]}, hib ${n[call-hib-home]} pushes"
elif [ $SERVER = prosody ]; then
    # mod_cloud_notify publishes a call at once from the archive, and again a second later from the held session's queue
    all_one call "a call" off
    for p in $places; do
        check "$p: a call to hib is pushed (${n[call-hib-$p]})" [ "${n[call-hib-$p]}" -ge 1 ]
        is "$p: Prosody publishes a call to a held session ${g[call-hib-$p]} times"
    done
else all_one call "a call" off hib; fi
if [ "$way" = instead ]; then
    mark; for _ in 1 2 3; do to_all "$words" lim; done; sleep 28; counted three lim
    is "fpush's limit as it comes, three messages at once: given ${g[three-lim-home]}, pushed ${n[three-lim-home]}"
fi

# --- the server started again; whoever was connected comes back by itself
h=$(handshakes home)
compose restart $SERVER >/dev/null 2>&1
wait_for 300 ready || { echo "the server did not start again"; exit 1; }
check "after the restart fpush is connected again" wait_for 90 more_handshakes home "$h"
sleep 3
step restart "$words" off hib goo nof dis
all_one restart "after the restart a message" off hib goo nof
for p in $places; do check "$p: the disabled registration stays so" none restart dis $p; done

# --- fpush away for a while, a message meanwhile
for p in $places; do
    s=fpush; [ $p = home ] || s=fpush-away
    compose stop -t 2 $s >/dev/null 2>&1
done
sleep 2; to_all "$words" off hib; sleep 8
for p in $places; do
    s=fpush; [ $p = home ] || s=fpush-away
    h=$(handshakes $p); compose start $s >/dev/null 2>&1
    wait_for 60 more_handshakes $p "$h" || echo "      ($s did not come back)"
done
sleep 3
step back "$words" off hib
all_one back "after fpush was away for one message, the next" off hib

# --- apushd on again, fpush gone: our app's registration was kept, and fpush never heard of it
if [ -n "$switched" ]; then
    check "nothing of our app's registration was given to fpush" eval '! grep -q ourapp "$RIG/log-home/given"'
    [ -z "${LOGS:-}" ] || { mkdir -p "$LOGS/$SERVER-$way"; compose logs --no-log-prefix $SERVER >"$LOGS/$SERVER-$way/$SERVER-off.log" 2>&1 || true; }
    compose rm -sf fpush >/dev/null 2>&1
    menv APUSHD=1
    compose up -d $SERVER apushd >"$RIG/up.log" 2>&1 || { tail -5 "$RIG/up.log"; exit 1; }
    wait_for 300 ready || { echo "the server did not start with APUSHD=1"; exit 1; }
    wait_for 60 linked || true
    n0=$(ours); to_our three
    check "APUSHD=1 again: our app's phone is pushed, with no new enable" wait_for 20 more_ours "$n0"
fi

# --- what fpush was given
for p in $places; do
    check "$p: what the server gives fpush has no word of a message, no sender, no room" \
        eval '[ -s "$RIG/log-$p/given" ] && ! grep -oiE "nobody but us|OMEMO encrypted|bob@|dave|talk@" "$RIG/log-$p/given"'
    echo "      a publish: $(grep -m1 "<publish node=.$(tok off $p)" "$RIG/log-$p/given" | sed 's/00000*/0…/g' | cut -c1-900)"
    echo "      a push:    $(grep -m1 "^apns $(tok off $p) " "$RIG/log-$p/pushes" | sed 's/00000*/0…/g')"
    echo "      fpush's refusals: $(grep "type=.error." "$RIG/log-$p/answered" | grep -oE "<(policy-violation|bad-request|[a-z-]+) xmlns=.urn:ietf:params:xml:ns:xmpp-stanzas" | cut -d' ' -f1 | tr -d '<' | grep -v '^text$' | sort | uniq -c | xargs)"
done
[ -z "${LOGS:-}" ] || { mkdir -p "$LOGS/$SERVER-$way" && cp -r "$RIG"/log-* "$RIG/fleet" "$LOGS/$SERVER-$way/"
    for s in $parts; do compose logs --no-log-prefix $s >"$LOGS/$SERVER-$way/$s.log" 2>&1 || true; done; }
[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
