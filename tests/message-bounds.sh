#!/usr/bin/env bash
# The limit on the size and structure of a message, live, on one of the three
# servers: the deployment `make env` writes beside another server
# (tests/compose.federation.yaml's friend.fedrig, a stock Prosody), under a
# test CA made here. ~2 min.
#
#   tests/message-bounds.sh [ejabberd|prosody|openfire]      `make test-message-bounds [SERVER=prosody]`
#
# IMAGE is the deployment's image. With MUX_IMAGE the rooms are MUX's
# (WITH_MUX=yes), and the most a client may send goes into a room of theirs, which
# adds its own to each copy. The databases are in memory; the servers'
# limits on a client's bytes a second are raised, for the test alone; nothing
# is published on the host. KEEP=1 leaves the rig up.
#
# Checked (tests/message-bounds.py): of a message with 4096 and 4097 elements,
# 64 and 65 levels, just under and just over 262144 bytes (from another server
# and a component 64, 8 and 4096 more), the first arrives and the second does
# not, its sender told policy-violation with nothing of the message: a client's (and its carbon), another server's, a component's, into
# a room from both; to one who is not there, who signs in and gets the first
# alone; the archives of both sides and the room's, and the room's history,
# without the second; every stream still the same at the end. A large pubsub
# event without a body passes, and what an archive sends to who asked it, with
# a hint not to keep it; what only looks like them does not, and is in no
# archive. An iq that publishes is held to twice the elements and to the
# depth, any other, and what an archive sends, to the depth alone (a client's
# answer over it goes on emptied, as an error, on Openfire). On ejabberd a
# stanza that cannot be decoded ends the stream when it is nested too deeply.
# A request for a subscription over the limit reaches nobody, there or signing
# in later, and its sender is not told.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
SERVER=${1:-ejabberd}
case $SERVER in ejabberd|prosody|openfire) ;; *) echo "usage: $0 [ejabberd|prosody|openfire]" >&2; exit 2 ;; esac
: "${IMAGE:?IMAGE=<the image of the server>}"
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
export PODMAN_COMPOSE_WARNING_LOGS=false
DOMAIN=bounds-$SERVER.fedrig IP=127.0.0.1 PEER=friend.fedrig
state=$root/state/$DOMAIN
export RIG=$state/rig
cd "$root"
mem=$(mktemp -d /dev/shm/message-bounds.XXXXXX)
compose() { COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):tests/compose.federation.yaml:tests/compose.federation-$SERVER.yaml:$RIG/bounds.yaml \
    $COMPOSE --env-file "$state/compose.env" "$@"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN, $mem"; return; fi
    [ ! -f "$state/compose.env" ] || compose down -v >/dev/null 2>&1 || true
    as_root rm -rf -- "$mem" "$state" 2>/dev/null || rm -rf -- "$mem" "$state"
}
on_exit cleanup

cert() {    # cert NAME SAN...: RIG/NAME.crt and .key under the rig's CA
    local name=$1; shift
    local sans; sans=$(printf 'DNS:%s,' "$@"); sans=${sans%,}
    openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$name" \
        -keyout "$RIG/$name.key" -out "$RIG/$name.csr" 2>/dev/null
    printf 'subjectAltName=%s\nbasicConstraints=CA:FALSE\nkeyUsage=digitalSignature\nextendedKeyUsage=serverAuth,clientAuth\n' "$sans" > "$RIG/$name.ext"
    openssl x509 -req -in "$RIG/$name.csr" -CA "$RIG/ca.pem" -CAkey "$RIG/ca.key" -CAcreateserial -days 30 \
        -extfile "$RIG/$name.ext" -out "$RIG/$name.crt" 2>/dev/null
}

make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP SERVER=$SERVER IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" \
    $([ $SERVER != ejabberd ] || echo REGISTRATION_VIA=invite,captcha CAPTCHA_DIFFICULTY=1) ${MUX_IMAGE:+WITH_MUX=yes MUX_IMAGE="$MUX_IMAGE"} REGISTRATION_INTERVAL=infinity >/dev/null
mkdir -p "$RIG/friend" "$state/certs"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj "/CN=message bounds rig CA" \
    -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign \
    -keyout "$RIG/ca.key" -out "$RIG/ca.pem" 2>/dev/null
cert $DOMAIN $DOMAIN conference.$DOMAIN
cat "$RIG/$DOMAIN.crt" "$RIG/$DOMAIN.key" > "$state/certs/server.pem"
cert $PEER $PEER
cp "$RIG/$PEER.crt" "$RIG/$PEER.key" "$RIG/friend/"
cat > "$RIG/$PEER.cfg.lua" <<EOF
-- the other server: Prosody as its image is, without a limit of ours
modules_enabled = { "roster"; "saslauth"; "tls"; "disco"; "ping"; "posix"; "s2s_bidi"; "message"; "presence"; "iq"; "admin_shell"; }
daemonize = false
pidfile = "/var/run/prosody/prosody.pid"
storage = "internal"
authentication = "internal_hashed"
c2s_direct_tls_ports = { 5223 }
c2s_stanza_size_limit = 524288
s2s_require_encryption = true
s2s_secure_auth = true
unbound = { hoststxt = true }
log = { { levels = { min = "info" }, to = "console" } }
certificates = "/rig/friend"
ssl = { cafile = "/rig/ca.pem" }
VirtualHost "$PEER"
EOF

# the server's part of the rig: the test CA, the databases in memory, and
# its configuration, this tree's, with a client's bytes a second raised
volumes=()
case $SERVER in
    ejabberd)
        sed '/^  normal:$/,/burst_size/{s/rate: [0-9]*$/rate: 3000000/}' ejabberd/ejabberd.yml > "$RIG/server.yml"
        ! cmp -s ejabberd/ejabberd.yml "$RIG/server.yml"
        volumes=("$RIG/ca.pem:/opt/ejabberd/conf/cacert.pem:ro,z" "$RIG/ca.pem:/etc/ssl/certs/ca-certificates.crt:ro,z"
                 "$RIG/server.yml:/opt/ejabberd/conf/ejabberd.yml:ro,z") ;;
    prosody)
        sed 's|c2s = { rate = "[0-9]*kb/s" }|c2s = { rate = "10mb/s" }|' prosody/prosody.cfg.lua > "$RIG/server.cfg.lua"
        ! cmp -s prosody/prosody.cfg.lua "$RIG/server.cfg.lua"
        volumes=("$RIG/ca.pem:/etc/ssl/certs/$(openssl x509 -hash -noout -in "$RIG/ca.pem").0:ro,z"
                 "$RIG/server.cfg.lua:/etc/prosody/prosody.cfg.lua:ro,z") ;;
    openfire)
        "$ENGINE" run --rm --user 0 --entrypoint keytool -v "$RIG:/rig:z" "$IMAGE" -importcert -noprompt -alias rig \
            -file /rig/ca.pem -keystore /rig/truststore -storepass changeit -storetype JKS >/dev/null 2>&1
        as_root chmod 0644 "$RIG/truststore" 2>/dev/null || chmod 0644 "$RIG/truststore"
        volumes=("$RIG/truststore:/opt/openfire/resources/security/truststore:ro,z") ;;
esac
{ echo 'services:'; echo "  $SERVER:"; echo '    volumes:'; printf '      - %s\n' "${volumes[@]}"
  [ -z "${MUX_IMAGE:-}" ] || echo '  mux: {ports: !reset [], cpus: 0.5, mem_limit: 1g}'
  echo 'volumes:'
  for v in postgres; do
      mkdir -m 0777 "$mem/$v"
      echo "  $v: {driver: local, driver_opts: {type: none, o: bind, device: $mem/$v}}"
  done; } > "$RIG/bounds.yaml"
chmod 0755 "$RIG" "$RIG/friend"
chmod 0644 "$RIG"/*.* "$RIG"/friend/* "$state/certs/server.pem"

ctl_() {
    case $SERVER in
        ejabberd) compose exec -T ejabberd ejabberdctl "$@" ;;
        prosody) compose exec -T prosody prosodyctl "$@" ;;
        openfire) compose exec -T openfire openfirectl "$@" ;;
    esac
}
ready() {
    case $SERVER in
        ejabberd) ctl_ status >/dev/null 2>&1 ;;
        prosody) ctl_ shell "server:version()" >/dev/null 2>&1 ;;
        openfire) local l; l=$(ctl_ status 2>/dev/null) && grep 'is running' <<<"$l" >/dev/null ;;
    esac
}
compose up -d $SERVER apushd friend ${MUX_IMAGE:+mux} >/dev/null 2>&1 || { compose up -d $SERVER apushd friend ${MUX_IMAGE:+mux} 2>&1 | tail -20; exit 1; }
wait_for $([ $SERVER = openfire ] && echo 300 || echo 120) ready || { echo "the server did not start"; compose logs --tail 40 $SERVER; exit 1; }
for u in ann bob dan; do
    case $SERVER in
        ejabberd) ctl_ register $u $DOMAIN secret-$u >/dev/null ;;
        prosody) ctl_ register $u $DOMAIN secret-$u >/dev/null 2>&1 ;;
        openfire) ctl_ register $u secret-$u >/dev/null ;;
    esac
done
peer_up() { compose exec -T friend prosodyctl register eve $PEER secret-eve >/dev/null 2>&1; }
wait_for 60 peer_up || { echo "the other server did not start"; compose logs --tail 30 friend; exit 1; }
if [ -n "${MUX_IMAGE:-}" ]; then
    mux_up() { local l; l=$(compose logs --no-log-prefix mux 2>&1) && grep "connected as conference.$DOMAIN" <<<"$l" >/dev/null; }
    wait_for 120 mux_up || { echo "MUX did not connect"; compose logs --tail 30 mux; exit 1; }
fi
# the component is the push service's name: apushd leaves it to the test
compose stop apushd >/dev/null 2>&1
secret=$(sed -n 's/.*"componentKey": *"\([^"]*\)".*/\1/p' "$state/apushd/settings.json" 2>/dev/null || as_root sed -n 's/.*"componentKey": *"\([^"]*\)".*/\1/p' "$state/apushd/settings.json")
out=$(timeout 900 "$ENGINE" run --rm --cpus 0.5 -e UNDECODED=$([ $SERVER != ejabberd ] || echo 1) --network "container:$(compose ps -q $SERVER)" -v "$here/xmpp-client.py:/t/xmpp-client.py:ro,z" \
    -v "$here/message-bounds.py:/t/message-bounds.py:ro,z" "$PYTHON_IMAGE" python3 /t/message-bounds.py localhost 5223 $DOMAIN $PEER $PEER push.$DOMAIN "$secret" ${MUX_IMAGE:+conference.$DOMAIN} 2>&1 | tee "$RIG/client.log" || true)
sed 's/^/      /' <<<"$out"

no="not delivered, modify policy-violation"
deep="not delivered, the sender is told nothing"
for way in client server component room room-server; do
    for kind in elements depth size; do
        check "$way: a message just under the limit ($kind) arrives" has "$way $kind under: delivered"
        check "$way: one just over it is refused to its sender alone" has "$way $kind over: $no"
    done
done
check "a large pubsub event without a body arrives" has "event: delivered"
check "one with a body does not" has "event-body: $no"
check "an event as large as a pack of 512 stickers arrives" has "event-pack: delivered"
check "one of more than twice the elements of a message does not" has "event-many: $no"
check "what an archive sends to who asked it arrives, not to be kept" has "result: delivered, not to be kept"
for w in resource bare absent away store subject deep beside; do check "what only looks like it does not ($w)" has "result-$w: $no"; done
for k in elements depth; do
    check "an iq that publishes just under the limit ($k) is taken, one just over it is not" has "publish $k: under result, over modify policy-violation"
done
check "any other iq may have as many elements as it likes" has "another iq: result"
for w in "client 64" "server 72" "component 72"; do
    n=${w#* } w=${w% *}
    check "$w: an iq to a user nested as deep as it may be arrives" has "iq $w get $n: delivered, the sender is told nothing"
    check "$w: one deeper does not, and the sender is told" has "iq $w get $((n + 1)): not delivered, the sender is told policy-violation"
    check "$w: an answer as deep is dropped, and nobody is told" has "iq $w result $((n + 1)): $([ $SERVER/$w != openfire/client ] && echo "$deep" || echo "delivered as an error, the sender is told nothing")"
done
if [ $SERVER = ejabberd ]; then
    check "a stanza that cannot be decoded is answered" has "undecoded 64: answered"
    check "and nested too deeply it ends the stream" has "undecoded 65: the stream ends"
fi
check "a request for a subscription over the limit does not reach who is there, and nobody is told" \
    has "asks bob: there-small; the sender is told nothing"
check "nor who signs in later" has "asks dan: small"
check "to someone who is not there: refused at once" has "offline over: modify policy-violation"
check "who signs in and gets the others" has "signs in: offline-after offline-depth-under offline-elements-under"
for a in ann bob bounds; do
    check "the archive of $a has messages and none that was refused" grep -qE "^archive of $a: [1-9][0-9]*, over: none\$" <<<"$out"
done
check "nor has the room's history" has "history: some, over: none"
if [ -n "${MUX_IMAGE:-}" ]; then
    for w in "elements 4094" "elements 4095" "elements 4096" "depth 64" "size 261900"; do
        check "the most a client may send reaches everybody in a MUX room ($w)" has "$w: delivered"
    done
    check "and its archive" has "archive of the MUX room: 10 of 10"
fi
for u in ann bob eve; do check "$u's stream is still there" has "$u's stream: result"; done
[ $SERVER != ejabberd ] || hooks_whole compose exec -T ejabberd
[ $fail = 0 ] || compose logs --tail 40 $SERVER
log_clean
[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
