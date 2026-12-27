#!/usr/bin/env bash
# ENABLE_FEDERATION=yes FEDERATION_DOMAINS=, a list and off, live: the deployment `make env` writes
# beside two other servers (tests/compose.federation.yaml: friend.fedrig and
# stranger.fedrig, Prosody 13 as its image is, each with a room service), all
# under a test CA made here, every certificate checked as on the public
# network. ~4 min for ejabberd, ~2 min for Prosody.
#
#   tests/federation.sh [ejabberd|prosody|openfire]      `make test-federation [SERVER=prosody]`
#
# IMAGE is the deployment's image; this tree's ejabberd.yml (prosody.cfg.lua)
# is mounted over the image's. KEEP=1 leaves the rig up.
#
# How a direction is seen. Out, from the deployment to a peer: ejabberd
# sends a ping from an account to the peer's name (ejabberdctl send_stanza),
# Prosody is asked to ping it (prosodyctl shell, xmpp:ping), and the peer
# lists the deployment's domain among its server connections or does not
# (s2s:show). In, from a peer: the peer is asked to ping the deployment's
# domain from its own name, or from its room service's name for a
# subdomain, and a pong comes or does not. Every server is started anew for
# each setting, so no connection of an earlier one stands. The rig's names
# end in .fedrig and not in .test: Prosody's resolver (libunbound) answers
# for .test by itself, that there is no such name.
#
# Checked, with ejabberd: on, both peers both ways; with
# FEDERATION_DOMAINS=friend.fedrig, friend.fedrig both ways, its subdomain
# conference.friend.fedrig in (and out), stranger.fedrig neither way; off,
# neither peer either way; make env's refusals beside (the
# Matrix gateway without ENABLE_MATRIX_FEDERATION=yes). With Prosody: on, a peer
# both ways; off, neither way, and no listener on 5269; a list refused by
# make env. With Openfire, which has on alone: that it federates at all, TLS
# required and every certificate checked (the rig's CA in a trust store
# mounted for the test): a message each way with a stock Prosody, and with
# our ejabberd as another server (EJPEER_IMAGE, its own PostgreSQL beside
# it: tests/compose.federation-ejpeer.yaml); off and a list refused.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
SERVER=${1:-ejabberd}
case $SERVER in ejabberd) : "${IMAGE:?IMAGE=<the image of the server>}" ;;
    prosody) : "${IMAGE:?IMAGE=<the Prosody image>}" ;;
    openfire) : "${IMAGE:?IMAGE=<the Openfire image>}"
        export EJPEER_IMAGE=${EJPEER_IMAGE:?EJPEER_IMAGE=<an ejabberd image of ours, the peer>} ;;
    *) echo "usage: $0 [ejabberd|prosody|openfire]" >&2; exit 2 ;; esac
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
export PODMAN_COMPOSE_WARNING_LOGS=false
DOMAIN=$SERVER.fedrig IP=127.0.0.1
state=$root/state/$DOMAIN
project anotherim-$SERVER-fedrig
project_free
export RIG=$state/rig
cd "$root"
EJ=ejpeer.fedrig
compose() { COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):tests/compose.federation.yaml:tests/compose.federation-$SERVER.yaml:$RIG/ca.yaml$([ $SERVER != openfire ] || echo :tests/compose.federation-ejpeer.yaml) \
    $COMPOSE --env-file "$state/compose.env" "$@"; }
menv() { make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP SERVER=$SERVER IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" \
    $([ $SERVER != ejabberd ] || echo REGISTRATION_VIA=invite,captcha CAPTCHA_DIFFICULTY=1) REGISTRATION_INTERVAL=infinity "$@" 2>&1; }
down() { [ ! -f "$state/compose.env" ] || compose down -v >/dev/null 2>&1 || true; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN"; return; fi
    down
    cd "$root/state" && rm -rf -- "$DOMAIN" "$EJ"
}
on_exit cleanup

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

down
menv >/dev/null
mkdir -p "$RIG" "$state/certs"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj "/CN=federation rig CA" \
    -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign \
    -keyout "$RIG/ca.key" -out "$RIG/ca.pem" 2>/dev/null
cert $DOMAIN $DOMAIN conference.$DOMAIN
# the test CA for the deployment's server: ejabberd's ca_file and the
# system's bundle; for Prosody a file in /etc/ssl/certs under the name
# OpenSSL looks a CA up by
if [ $SERVER = openfire ]; then
    # Openfire's trust store with the rig's CA alone, made with the image's
    # keytool; and our ejabberd as another server, by its own make env
    "$ENGINE" run --rm --user 0 --entrypoint keytool -v "$RIG:/rig:Z" "$IMAGE" -importcert -noprompt -alias rig \
        -file /rig/ca.pem -keystore /rig/truststore -storepass changeit -storetype JKS >/dev/null 2>&1
    as_root chmod 0644 "$RIG/truststore" 2>/dev/null || chmod 0644 "$RIG/truststore"
    printf '%s\n' 'services:' '  openfire:' '    volumes:' \
        "      - $RIG/truststore:/opt/openfire/resources/security/truststore:ro,z" > "$RIG/ca.yaml"
    make -C "$root" --no-print-directory -s env DOMAIN=$EJ IP=$IP SERVER=ejabberd IMAGE="$EJPEER_IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" \
        SQL_HOST=ejpeer-pg SQL_PASSWORD=peerSecret1 REGISTRATION_VIA=invite,captcha CAPTCHA_DIFFICULTY=1 >/dev/null 2>&1
    cert $EJ $EJ conference.$EJ
    cp "$RIG/$EJ.pem" "$root/state/$EJ/certs/server.pem"; chmod 0644 "$root/state/$EJ/certs/server.pem"
elif [ $SERVER = ejabberd ]; then
    printf '%s\n' 'services:' '  ejabberd:' '    volumes:' \
        "      - $RIG/ca.pem:/opt/ejabberd/conf/cacert.pem:ro,z" "      - $RIG/ca.pem:/etc/ssl/certs/ca-certificates.crt:ro,z" > "$RIG/ca.yaml"
else
    printf '%s\n' 'services:' '  prosody:' '    volumes:' \
        "      - $RIG/ca.pem:/etc/ssl/certs/$(openssl x509 -hash -noout -in "$RIG/ca.pem").0:ro,z" > "$RIG/ca.yaml"
fi
cp "$RIG/$DOMAIN.pem" "$state/certs/server.pem"
for p in friend.fedrig stranger.fedrig; do
    cert $p $p conference.$p
    mkdir -p "$RIG/${p%.fedrig}" && cp "$RIG/$p.crt" "$RIG/$p.key" "$RIG/${p%.fedrig}/"   # Prosody's certificates directory: its own alone
    cat > "$RIG/$p.cfg.lua" <<EOF
-- tests/federation.sh's $p: Prosody as its image is, federating by
-- certificates under the rig's test CA, with a room service
admins = { }
modules_enabled = { "roster"; "saslauth"; "tls"; "dialback"; "disco"; "ping"; "posix"; "s2s_bidi"; "admin_shell"; }
daemonize = false
pidfile = "/var/run/prosody/prosody.pid"
storage = "internal"
authentication = "internal_hashed"
s2s_require_encryption = true
s2s_secure_auth = true
unbound = { hoststxt = true }
log = { { levels = { min = "info" }, to = "console" } }
certificates = "/rig/${p%.fedrig}"
ssl = { cafile = "/rig/ca.pem" }
VirtualHost "$p"
Component "conference.$p" "muc"
EOF
done
chmod 0755 "$RIG" "$RIG/friend" "$RIG/stranger"
chmod 0644 "$RIG"/*.* "$RIG"/friend/* "$RIG"/stranger/* "$state/certs/server.pem"

listening() {   # listening SERVICE: 5269 (0x1495) is listened on in it
    compose exec -T "$1" sh -c 'cat /proc/net/tcp /proc/net/tcp6' 2>/dev/null | awk '$4 == "0A" && $2 ~ /:1495$/ {f=1} END {exit !f}'
}
home_ready() {
    if [ $SERVER = ejabberd ]; then compose exec -T ejabberd ejabberdctl status >/dev/null 2>&1
    elif [ $SERVER = openfire ]; then
        local l; l=$(compose exec -T openfire openfirectl status 2>/dev/null) && grep 'is running' <<<"$l" >/dev/null &&
            compose exec -T ejpeer ejabberdctl status >/dev/null 2>&1
    else compose exec -T prosody prosodyctl shell "server:version()" >/dev/null 2>&1; fi
}
# start SETTING...: make env with it, and every server anew
start() {
    [ ! -f "$state/compose.env" ] || log_look
    menv "$@" >/dev/null
    compose down >/dev/null 2>&1 || true
    compose up -d >/dev/null 2>&1
    wait_for $([ $SERVER = openfire ] && echo 300 || echo 120) home_ready || { echo "the deployment's server did not start"; compose logs --tail 40 $SERVER; exit 1; }
    for p in friend stranger; do
        wait_for 60 listening $p || { echo "$p did not start"; compose logs --tail 30 $p; exit 1; }
    done
    [ $SERVER != ejabberd ] || compose exec -T ejabberd ejabberdctl register ann $DOMAIN secret-ann >/dev/null 2>&1 || true
    if [ $SERVER = openfire ]; then
        compose exec -T openfire openfirectl register ann secret-ann >/dev/null 2>&1 || true
        compose exec -T ejpeer ejabberdctl register bob $EJ secret-bob >/dev/null 2>&1 || true
    fi
    sleep 2
}
shell() {   # shell SERVICE COMMAND: prosodyctl shell there
    compose exec -T "$1" timeout 50 prosodyctl shell "$2" 2>&1 || true
}
# in FROM: FROM (a peer's name, or its room service's) pings the deployment's domain and gets a pong
in_() {
    local peer=${1#conference.}; peer=${peer%.fedrig}
    shell "$peer" "xmpp:ping('$1', '$DOMAIN')" | grep -i 'pong' >/dev/null
}
# out PEER: the deployment reaches PEER.test: the peer then lists a connection with the deployment's domain
out() {
    if [ $SERVER = ejabberd ]; then
        compose exec -T ejabberd ejabberdctl send_stanza "ann@$DOMAIN/t" "$1.fedrig" \
            '<iq type="get" id="fed1"><ping xmlns="urn:xmpp:ping"/></iq>' >/dev/null 2>&1 || true
    elif [ $SERVER = openfire ]; then
        # an account's client writes to an address there
        xmpp_client "container:$(compose ps -q openfire)" send localhost 5223 "ann@$DOMAIN" secret-ann "nobody@$1.fedrig" "to $1" >/dev/null 2>&1 || true
    else
        shell prosody "xmpp:ping('$DOMAIN', '$1.fedrig')" >/dev/null
    fi
    for _ in 1 2 3 4 5 6 7 8; do
        shell "$1" "s2s:show()" | grep "$DOMAIN" >/dev/null && return 0
        sleep 1
    done
    return 1
}
no() { ! "$@"; }

if [ $SERVER = openfire ]; then
    echo "--- Openfire federates (on is all it has)"
    start
    check "out to friend.fedrig, a stock Prosody: it lists the connection" out friend
    check "in from friend.fedrig: its ping is answered" in_ friend.fedrig
    peer() { compose exec -T ejpeer ejabberdctl "$@"; }
    n0=$(peer get_offline_count bob $EJ)
    xmpp_client "container:$(compose ps -q openfire)" send localhost 5223 "ann@$DOMAIN" secret-ann "bob@$EJ" "to our ejabberd" >/dev/null 2>&1 || true
    arrived() { [ "$(peer get_offline_count bob $EJ)" -gt "$n0" ]; }
    check "a message from Openfire's account reaches an account of our ejabberd" wait_for 30 arrived
    peer send_message chat "bob@$EJ" "ann@$DOMAIN" "" "from our ejabberd" >/dev/null 2>&1 || true
    got() { local o; o=$(xmpp_client "container:$(compose ps -q openfire)" recv localhost 5223 "ann@$DOMAIN" secret-ann 3 2>&1 || true); grep "from our ejabberd" <<<"$o" >/dev/null; }
    check "and one from our ejabberd reaches Openfire's account" wait_for 30 got
    out=$(menv ENABLE_FEDERATION=no || true)
    check "ENABLE_FEDERATION=no is refused by make env: Openfire has yes alone" grep -q 'SERVER=openfire cannot turn federation off; it has yes alone' <<<"$out"
    out=$(menv FEDERATION_DOMAINS=friend.fedrig || true)
    check "and a list" grep -q 'SERVER=openfire cannot limit federation to a list of domains' <<<"$out"
    [ $fail = 0 ] || { compose logs --tail 40 openfire; compose logs --tail 15 ejpeer; }
    [ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
    exit $fail
fi

echo "--- ENABLE_FEDERATION=yes FEDERATION_DOMAINS="
start ENABLE_FEDERATION=yes FEDERATION_DOMAINS=
check "nothing of federation in settings.env: the image's defaults" eval '! grep -q "S2S\|FEDERATION" "$state/settings.env"'
check "out to friend.fedrig" out friend
check "in from friend.fedrig" in_ friend.fedrig
check "in from its subdomain conference.friend.fedrig" in_ conference.friend.fedrig
check "out to stranger.fedrig" out stranger
check "in from stranger.fedrig" in_ stranger.fedrig

if [ $SERVER = ejabberd ]; then
    echo "--- FEDERATION_DOMAINS=friend.fedrig"
    start FEDERATION_DOMAINS=friend.fedrig
    check "out to friend.fedrig" out friend
    check "in from friend.fedrig" in_ friend.fedrig
    check "in from its subdomain conference.friend.fedrig" in_ conference.friend.fedrig
    check "not out to stranger.fedrig" no out stranger
    check "not in from stranger.fedrig" no in_ stranger.fedrig
    check "not in from its subdomain either" no in_ conference.stranger.fedrig
    out=$(menv WITH_MATRIX=1 MATRIGRAM_IMAGE=registry.example.org/unused/matrigram:0 || true)
    check "the Matrix gateway beside a list is refused unless ENABLE_MATRIX_FEDERATION=yes says it is meant" \
        grep -q 'ENABLE_MATRIX_FEDERATION=yes says that is meant' <<<"$out"
else
    out=$(menv FEDERATION_DOMAINS=friend.fedrig || true)
    echo "      $out"
    check "a list is refused by make env: Prosody here has none" grep -q 'SERVER=prosody cannot limit federation to a list of domains; it has yes and no. SERVER=ejabberd can.' <<<"$out"
fi

echo "--- ENABLE_FEDERATION=no"
start ENABLE_FEDERATION=no
check "not out to friend.fedrig" no out friend
check "not in from friend.fedrig" no in_ friend.fedrig
check "not in from conference.friend.fedrig" no in_ conference.friend.fedrig
check "not out to stranger.fedrig" no out stranger
check "not in from stranger.fedrig" no in_ stranger.fedrig
[ $SERVER != prosody ] || check "nothing listens on 5269" no listening prosody
menv ENABLE_FEDERATION=yes FEDERATION_DOMAINS= >/dev/null
check "ENABLE_FEDERATION=yes FEDERATION_DOMAINS= again takes the line out of compose.env" eval '! grep -q FEDERATION "$state/compose.env"'

log_clean
[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
