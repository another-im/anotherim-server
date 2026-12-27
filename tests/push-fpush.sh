#!/usr/bin/env bash
# Monal's push App Server, fpush (github.com/monal-im/fpush, the commit in
# tests/fpush/Dockerfile), with a deployment make env writes, on any of the
# three servers. No push leaves the machine: Apple and Google are stand-ins.
#
#   tests/push-fpush.sh ejabberd|prosody|openfire [instead|foreign]     `make test-push-fpush [SERVER=...]`
#
#   instead   PUSH_SERVICE=fpush: the frame's own part in apushd's place, with the
#             server's stock push alone, our module stepped back
#   foreign   the deployment as it comes, apushd and our module running, and
#             clients that name an App Server of their own on ANOTHER server
#             (push.away.fedrig, an fpush there), reached over federation
#             (XEP-0357): that is how Monal's users are served
#
# A deployment has one push service, so never both of them in it.
# Without the second word both, one after the other. IMAGE is the server's.
# FPUSH_TEST_IMAGE is built when it is not there (the first time ~10 min):
# components/fpush/Dockerfile's image, but for whom it trusts, and the
# stand-ins (tests/fpush/).
#
# The accounts (named -home on `instead`, -away on `foreign`), a registration each: off (signed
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
# after fpush was away (its name has no address, as in a deployment); none to a disabled registration; a dead token
# published once and then no more (ejabberd, our Openfire plugin); no word of a message and no sender in what
# fpush is given. On `instead` too: a phone with our app, registered while apushd
# ran, of which nothing reaches fpush; another server (its certificate good)
# that writes to push.<domain>, by a stream to it and over one to the domain:
# nothing of it reaches fpush; then PUSH_SERVICE=apushd by make
# env and make up, our app's phone pushed with no new enable, and PUSH_SERVICE=fpush
# again, fpush's own phone too. On `foreign`: the same with PUSH_SERVICE empty.
# Printed as `is:`, not checked: what is fpush's or a stock
# server's own.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-} way=${2:-}
case $SERVER in ejabberd|prosody|openfire) ;; *) echo "usage: $0 ejabberd|prosody|openfire [instead|foreign]" >&2; exit 2 ;; esac
IMAGE=${IMAGE:?IMAGE=<the image of the server>}
if [ -z "$way" ]; then
    "$0" "$SERVER" instead || fail=1
    "$0" "$SERVER" foreign || fail=1
    exit $fail
fi
case $way in instead|foreign) ;; *) echo "usage: $0 ejabberd|prosody|openfire [instead|foreign]" >&2; exit 2 ;; esac
COMPOSE=${COMPOSE:-$ENGINE compose}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
commit=$(sed -n 's/^ARG FPUSH_COMMIT=//p' "$root/components/fpush/Dockerfile")
# (named after what it is made of too, so that one of an older tree is not taken for it)
made=$(cat "$root/components/fpush/Dockerfile" "$here/fpush/Dockerfile" "$here/fpush/stand.go" | sha256sum | cut -c1-8)
export FPUSH_TEST_IMAGE=${FPUSH_TEST_IMAGE:-localhost/anotherim-fpush-test:${commit:0:7}-$made}
export PODMAN_COMPOSE_WARNING_LOGS=false
DOMAIN=fp-$SERVER.fedrig IP=127.0.0.1
state=$root/state/$DOMAIN work=$root/state/$DOMAIN/rig
export RIG=$work
project anotherim-fpush-$SERVER
CLIENT=$COMPOSE_PROJECT_NAME-client
cd "$root"
"$ENGINE" image inspect "$FPUSH_TEST_IMAGE" >/dev/null 2>&1 || {
    echo "      building fpush at $commit"
    "$ENGINE" build --cpu-quota 200000 --cpu-period 100000 --build-arg TEST_ROOTS=1 -t "$FPUSH_TEST_IMAGE-base" "$root/components/fpush" >/dev/null
    "$ENGINE" build --build-arg BASE="$FPUSH_TEST_IMAGE-base" -t "$FPUSH_TEST_IMAGE" "$here/fpush" >/dev/null
}
chosen() { case :$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"): in *:compose/fpush.yaml:*) echo fpush ;; *:compose/no-apushd.yaml:*) echo off ;; *) echo apushd ;; esac; }
files() {   # the deployment's compose files and the rig's: what PUSH_SERVICE chose, and on `foreign` the other server
    echo "$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):tests/compose.push-fpush.yaml:$RIG/server.yaml$(p=$(chosen); [ $p = off ] || echo ":$RIG/$p.yaml")$([ "$way" = instead ] || echo ":tests/compose.push-fpush-away.yaml")"
}
compose() { COMPOSE_FILE=$(files) $COMPOSE --env-file "$state/compose.env" "$@"; }
up() {      # up [SETTING...]: make env with them and make up, as an operator does it, until the server answers
    menv "$@"
    COMPOSE_FILE=$(files) make -C "$root" --no-print-directory -s up DOMAIN=$DOMAIN >"$RIG/up.log" 2>&1 || { echo "make up failed"; tail -8 "$RIG/up.log"; exit 1; }
    wait_for 300 ready || { echo "the server did not start"; compose logs --tail 40 $SERVER; exit 1; }
}
wipe() { rm -f "$state.log"; [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
down() {
    "$ENGINE" rm -fv -t 0 "$CLIENT" >/dev/null 2>&1 || true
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
        REGISTRATION_VIA=invite,captcha REGISTRATION_INTERVAL=infinity "$@" >/dev/null 2>"$state.log" || { cat "$state.log"; exit 1; }
    python3 - "$state/apushd/settings.json" <<'EOF'
import json, sys
s = json.load(open(sys.argv[1])); s["pushModules"]["demo"] = {"type": "demo", "ratelimit": {"enabled": False}}; json.dump(s, open(sys.argv[1], "w"), indent=2)
EOF
    # fpush asks the DNS for the server's name and not /etc/hosts: the look at the wire is put between them here
    [ ! -f "$state/fpush/settings.json" ] || [ "$(chosen)" != fpush ] || {
        grep -q "\"serverHostname\": \"$SERVER\", \"serverPort\": 5347" "$state/fpush/settings.json" || { echo "FAIL  fpush's settings name another server"; exit 1; }
        # (written into the file as it is: a new one would not have its group)
        local own; own=$(sed "s/\"serverHostname\": \"$SERVER\"/\"serverHostname\": \"127.0.0.1\"/" "$state/fpush/settings.json"); echo "$own" > "$state/fpush/settings.json"
    }
}
mkdir -p "$root/state"
menv
mkdir -p "$RIG" "$RIG/away" "$RIG/keys-home" "$RIG/keys-away" "$RIG/stand" "$RIG/log-home" "$RIG/log-away" "$state/certs"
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
cert $DOMAIN $DOMAIN conference.$DOMAIN push.$DOMAIN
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
cat "$RIG/away.fedrig.crt" "$RIG/away.fedrig.key" > "$RIG/away.pem"
cp "$RIG/ca.pem" "$RIG/services.crt" "$RIG/services.key" "$RIG/stand/"
# the operator's directory for PUSH_FPUSH_KEYS, and the other server's fpush with the same keys
python3 - "$RIG" <<'EOF'
import json, shutil, sys
rig = sys.argv[1]
google = {"type": "service_account", "project_id": "test", "private_key_id": "1", "private_key": open(rig + "/google.key").read(),
          "client_email": "test@test.iam.gserviceaccount.com", "client_id": "1", "auth_uri": "https://oauth2.googleapis.com/auth",
          "token_uri": "https://oauth2.googleapis.com/token"}
apple = {"type": "apple", "apns": {"certFilePath": "/etc/fpush/apns.p12", "certPassword": "test", "topic": "im.monal.test"}}
modules = {"monalProdiOS": dict(apple, is_default_module=True, ratelimit={"enabled": False}), "limited": apple,
           "google": {"type": "google", "fcm": {"fcmSecretPath": "/etc/fpush/fcm.json"}, "ratelimit": {"enabled": False}}}
for place in ("home", "away"):
    d = rig + "/keys-" + place
    json.dump(google, open(d + "/fcm.json", "w"))
    shutil.copy(rig + "/apns.p12", d)
json.dump(modules, open(rig + "/keys-home/modules.json", "w"), indent=2)
json.dump({"component": {"componentHostname": "push.away.fedrig", "componentKey": "awaysecret", "serverHostname": "127.0.0.1", "serverPort": 5347},
           "pushModules": modules}, open(rig + "/keys-away/settings.json", "w"), indent=2)
EOF
printf '%s\n' 'services:' '  apushd:' '    environment:' '      APUSHD_LOG: debug' '    cpus: 0.1' '    mem_limit: 128m' > "$RIG/apushd.yaml"
# the frame's fpush as it is, and in its container the stand-ins, through which it reaches the server too
printf '%s\n' 'services:' '  fpush:' '    environment:' "      COMPONENT: $DOMAIN:5347" '    sysctls:' '      net.ipv4.ip_unprivileged_port_start: "443"' \
    '    cpus: 0.1' '    mem_limit: 256m' '    volumes:' "      - $RIG/stand:/rig:ro,z" "      - $RIG/log-home:/log:z" \
    "      - $here/fpush/hosts:/etc/hosts:ro,z" > "$RIG/fpush.yaml"

# --- the server: the rig's CA, and the way's changes to its configuration
mounts=()
case $SERVER in
    ejabberd)
        mounts=("$RIG/ca.pem:/opt/ejabberd/conf/cacert.pem" "$RIG/ca.pem:/etc/ssl/certs/ca-certificates.crt") ;;
    prosody)
        mounts=("$RIG/ca.pem:/etc/ssl/certs/$(openssl x509 -hash -noout -in "$RIG/ca.pem").0") ;;
    openfire)
        "$ENGINE" run --rm --user 0 --entrypoint keytool -v "$RIG:/rig:z" "$IMAGE" -importcert -noprompt -alias rig \
            -file /rig/ca.pem -keystore /rig/truststore -storepass changeit -storetype JKS >/dev/null 2>&1
        as_root chmod 0644 "$RIG/truststore" 2>/dev/null || chmod 0644 "$RIG/truststore"
        mounts=("$RIG/truststore:/opt/openfire/resources/security/truststore") ;;
esac
{
    printf '%s\n' 'services:' "  $SERVER:" '    cpus: 1' '    mem_limit: 2g' '    ports: !reset []' '    networks:' '      default:' \
        "        aliases: [$DOMAIN, conference.$DOMAIN]" '    volumes:'
    printf '      - %s:ro,z\n' "${mounts[@]}"
    # their TURN server is a container of its own: nothing of the rig is published on the host
    [ $SERVER = ejabberd ] || printf '%s\n' '  turn:' '    ports: !reset []'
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
[ "$way" = instead ] && places=home || places=away
up
echo "      $SERVER, $way: $IMAGE, fpush ${commit:0:7}"
register() { case $SERVER in ejabberd|prosody) sctl register "$1" $DOMAIN "secret-$1" ;; openfire) sctl register "$1" "secret-$1" ;; esac >/dev/null 2>"$RIG/register.log" || { cat "$RIG/register.log"; exit 1; }; }
our=(pushModule=demo apushEncryptionPublicKey=B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw= apushCalls=also)
fp() { printf '#%s' "$(printf %s "$1" | sha256sum | cut -c1-8)"; }
ours() { compose logs --no-log-prefix apushd 2>&1 | grep -F 'msg="demo push"' | grep -cF "token=$(fp ourapp) " || true; }
more_ours() { [ "$(ours)" -gt "$1" ]; }
linked() { grep -q msg=connected <<<"$(compose logs --no-log-prefix apushd 2>&1)"; }
to_our() { xmpp_client "$net" send $DOMAIN 5223 ourbob@$DOMAIN secret-ourbob "our@$DOMAIN" "$1" >/dev/null 2>&1 || echo "      (the client failed)"; }
net_of() { "$ENGINE" inspect --format '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' "$(compose ps -q $SERVER)" | awk '{print $1}'; }
net=$(net_of)
fpush_on() { up PUSH_SERVICE=fpush PUSH_FPUSH_KEYS="$RIG/keys-home" FPUSH_IMAGE="$FPUSH_TEST_IMAGE" "$@"; }
if [ "$way" = instead ]; then     # our app registers while apushd runs; then apushd goes and fpush comes
    for u in our ourbob; do register $u; done
    wait_for 60 linked || true
    out=$(xmpp_client "$net" fenable $DOMAIN 5223 our@$DOMAIN secret-our push.$DOMAIN ourapp offline "${our[@]}" 2>&1 || true)
    check "PUSH_SERVICE=apushd: a phone with our app enables push" grep -q '^push: result' <<<"$out"
    to_our one; check "and is pushed by apushd" wait_for 20 more_ours 0
    fpush_on
    check "PUSH_SERVICE=fpush: make up took apushd away" eval '[ -z "$(compose ps -aq apushd 2>/dev/null)" ]'
fi
for p in $places; do
    check "fpush connected as $([ $p = home ] && echo push.$DOMAIN || echo push.away.fedrig)" wait_for 60 more_handshakes $p 0
done

# --- the accounts
net=$(net_of)
clients_up; touch "$RIG/maker" "$RIG/dave"
tok() { printf '%s%s%064d' "$1" "$2" 0; }     # tok USER PLACE: fpush's limit ignores a token of less than 64 characters
jid() { [ "$1" = home ] && echo push.$DOMAIN || echo push.away.fedrig; }
users="off hib goo nof dis dead"
[ "$way" = foreign ] || users="$users busy lim sec"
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
if [ "$way" = foreign ]; then    # our app on the same account, at apushd
    phones+=("off-away,offline,push.$DOMAIN,ourapp,$(IFS=,; echo "${our[*]}")")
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
[ "$way" = foreign ] || to_our two
[ "$way" = instead ] || check "our app on the same account: one push at apushd ($(($(ours) - o)))" [ $(($(ours) - o)) = 1 ]
step again "$words" $users
all_one again "a second message" off hib goo nof
for p in $places; do
    check "$p: a disabled registration gets nothing" eval "none message dis $p && none again dis $p"
    # by whom the registration is kept: ejabberd's mod_push and our Openfire plugin drop it at the first refusal,
    # Prosody's mod_cloud_notify after push_max_errors (16) in a row
    case $SERVER$way in
        ejabberd*|openfireforeign)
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
[ "$way" = foreign ] || h=$(handshakes home)
compose restart $SERVER >/dev/null 2>&1
wait_for 300 ready || { echo "the server did not start again"; exit 1; }
[ "$way" = foreign ] || check "after the restart fpush is connected again" wait_for 90 more_handshakes home "$h"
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

# --- another server at push.<domain>, and the changes of PUSH_SERVICE
if [ "$way" = instead ]; then
    check "nothing of our app's registration was given to fpush" eval '! grep -q ourapp "$RIG/log-home/given"'
    cp "$RIG/away.pem" "$RIG/q/away.pem"
    foe() {     # foe STREAM-TO TOKEN: away.fedrig publishes at push.<domain>, and somebody there writes to off
        mark
        out=$(x s2s $DOMAIN 5269 "$1" away.fedrig /q/away.pem "<iq type='set' id='$2' from='away.fedrig' to='push.$DOMAIN'><pubsub xmlns='http://jabber.org/protocol/pubsub'><publish node='$(tok $2 home)'><item><notification xmlns='urn:xmpp:push:0'/></item></publish></pubsub></iq>" \
            "<message type='chat' id='m-$2' from='eve@away.fedrig' to='off-home@$DOMAIN'>$words</message>" 2>&1 || true)
        sleep 5; counted "$2" off
        echo "      away.fedrig, its stream to $1: $(xargs <<<"$out" | cut -c1-160); of its own push given to fpush: $(given $2 home)"
    }
    foe push.$DOMAIN foea
    check "another server's push to push.<domain> does not reach fpush" [ "$(given foea home)" = 0 ]
    foe $DOMAIN foeb
    check "nor over a stream to the domain itself" [ "$(given foeb home)" = 0 ]
    check "  on which a message to an account did come, and is pushed" one foeb off home
    up PUSH_SERVICE=apushd
    check "PUSH_SERVICE=apushd again: make up took fpush away" eval '[ -z "$(compose ps -aq fpush 2>/dev/null)" ]'
    wait_for 60 linked || true
    n0=$(ours); to_our three
    check "our app's phone is pushed, with no new enable" wait_for 20 more_ours "$n0"
    h=$(handshakes home)
    up PUSH_SERVICE=fpush FPUSH_IMAGE="$FPUSH_TEST_IMAGE"
    check "PUSH_SERVICE=fpush again, without giving the keys: it is connected" wait_for 60 more_handshakes home "$h"
    step fpush-again "$words" off
    all_one fpush-again "and back on fpush a message" off
else
    up PUSH_ENABLED=0
    check "PUSH_SERVICE empty: no apushd" eval '[ -z "$(compose ps -aq apushd 2>/dev/null)" ]'
    step push-off "$words" off hib
    all_one push-off "with no push service here a message, to the client's own service," off hib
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
    for s in $SERVER $([ "$way" = instead ] && echo fpush || echo "away fpush-away"); do compose logs --no-log-prefix $s >"$LOGS/$SERVER-$way/$s.log" 2>&1 || true; done; }
log_clean
[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
