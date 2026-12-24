#!/usr/bin/env bash
# The Matrix gateway on two nodes (make test-matrix-cluster;
# tests/compose.matrix-cluster.yaml): ejabberd@ejabberd1 and
# ejabberd@ejabberd2 (joining it) on one PostgreSQL, a Synapse as
# synapse.test, the drivers of tests/matrix.sh (mx.py as bob, xmpp.py as
# ann). another.test is the client container's proxy (tests/matrix/proxy.py),
# which sends Synapse's federation (8448) and ann's XMPP (5223) to the node
# the script names. Shares tests/matrix.sh's state directory
# (state/another.test, its CA): not beside it.
#
#   tests/matrix-cluster.sh     IMAGE the server image; KEEP=1 leaves the rig
#
# Checked:
#  1. both nodes list the two
#  2. bob's direct chat to ann (Synapse on ejabberd1, ann on ejabberd1): one
#     room process, on ejabberd1
#  3. Synapse now on ejabberd2 (ann still on ejabberd1): bob's next message
#     reaches ann through the room's process on ejabberd1, which is still the
#     only one; ann's answer reaches bob
#  4. ejabberd1 stopped: the room is started again on ejabberd2 (from SQL),
#     bob's message reaches ann (on ejabberd2 now), her answer goes into the
#     same room
#  5. ejabberd1 started again (it restores every room no live node has):
#     the room stays one process, on ejabberd2
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
IMAGE=${IMAGE:-dev.another.im/another-im/anotherim-server:latest}
SYNAPSE_IMAGE=${SYNAPSE_IMAGE:-ghcr.io/element-hq/synapse@sha256:390f5e67227378eb87c84627b57f0582cdb235fcc8159d89f371f37bf7cccfd7}
CLIENT_IMAGE=${CLIENT_IMAGE:-localhost/anotherim-matrix-rig-client:1}
DOMAIN=another.test
state=$root/state/$DOMAIN
ca=$state/matrix-ca
export IMAGE SYNAPSE_IMAGE CLIENT_IMAGE STATE=$state MATRIX_CA=$ca ROOT=$root POSTGRES_IMAGE
export COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME:-anotherim-matrix-cluster} COMPOSE_FILE=$here/compose.matrix-cluster.yaml
compose() { $COMPOSE "$@"; }
mx() { compose exec -T client python3 /rig/mx.py "$@"; }
xmpp() { compose exec -T client python3 /rig/xmpp.py "$@"; }
on() { local n=$1; shift; compose exec -T "ejabberd$n" ejabberdctl "$@"; }
# to PORT NODE: the proxy sends PORT (8448, 5223) to ejabberdNODE from now on
to() { compose exec -T client sh -c "echo ejabberd$2 > /tmp/target-$1"; }
# rooms N: the gateway's room processes as node N sees them, "node alive" each
rooms() {
    compose exec -T "ejabberd$1" sh -c '. /opt/ejabberd/conf/ejabberdctl.cfg
        $(ls -d /opt/ejabberd-*/erts-*/bin)/erl_call -address "127.0.0.1:$ERL_DIST_PORT" \
            -c "$(cat ~/.erlang.cookie)" -e' <<'EOF'
[{node(P), mod_matrix_gw_store:alive(P)} || {_, _, P} <- ets:tab2list(matrix_room)].
EOF
}

MATRIX_GW_TEST=1 make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=127.0.0.1 POW_DIFFICULTY=1 MATRIX_GW=1 \
    REGISTRATION_TIMEOUT=infinity IMAGE="$IMAGE" >/dev/null 2>&1
leaf() {    # leaf NAME SAN... (as tests/matrix.sh makes them)
    openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$2" \
        -keyout "$ca/$1.key" -out "$ca/$1.csr" 2>/dev/null
    printf '%s\n' "subjectAltName=$(printf 'DNS:%s,' "${@:2}" | sed 's/,$//')" \
        basicConstraints=CA:FALSE keyUsage=critical,digitalSignature extendedKeyUsage=serverAuth,clientAuth \
        subjectKeyIdentifier=hash authorityKeyIdentifier=keyid > "$ca/$1.ext"
    openssl x509 -req -in "$ca/$1.csr" -CA "$ca/ca.crt" -CAkey "$ca/ca.key" -CAcreateserial \
        -days 3650 -extfile "$ca/$1.ext" -out "$ca/$1.crt" 2>/dev/null
    rm -f "$ca/$1.csr" "$ca/$1.ext"
}
if [ ! -f "$ca/ca.crt" ]; then
    mkdir -p "$ca"
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 \
        -subj "/CN=anotherim matrix rig CA" -addext basicConstraints=critical,CA:TRUE \
        -addext keyUsage=critical,keyCertSign,cRLSign -keyout "$ca/ca.key" -out "$ca/ca.crt" 2>/dev/null
    leaf another another.test conference.another.test matrix.another.test
    leaf synapse synapse.test
    chmod 0644 "$ca"/*
fi
mkdir -p "$state/certs"
cat "$ca/another.crt" "$ca/another.key" "$ca/ca.crt" > "$state/certs/server.pem"
chmod 0644 "$state/certs/server.pem"
cp "$here/matrix/homeserver.yaml" "$here/matrix/fed.py" "$ca/"
"$ENGINE" image exists "$CLIENT_IMAGE" 2>/dev/null ||
    "$ENGINE" build -q -t "$CLIENT_IMAGE" -f "$here/matrix/client.Dockerfile" "$here/matrix" >/dev/null

tmp=$(mktemp -d)
cleanup() {
    rm -rf "$tmp"
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: COMPOSE_PROJECT_NAME=$COMPOSE_PROJECT_NAME COMPOSE_FILE=$COMPOSE_FILE $COMPOSE down -v"
    else compose down -v >/dev/null 2>&1 || true; fi
}
on_exit cleanup
compose down -v >/dev/null 2>&1 || true
compose up -d >/dev/null 2>&1 || { echo "the rig did not come up"; compose logs --tail 30; exit 1; }
two() { [ "$(on "$1" list_cluster 2>/dev/null | grep -c '^ejabberd@ejabberd[12]$')" = 2 ]; }
for n in 1 2; do wait_for 180 on $n started >/dev/null 2>&1 || { echo "ejabberd$n did not start"; compose logs --tail 30 ejabberd$n; exit 1; }; done
wait_for 120 two 2 || true
wait_for 60 compose exec -T client python3 -c 'import urllib.request; urllib.request.urlopen("http://synapse.test:8008/health")' >/dev/null 2>&1
on 1 register ann $DOMAIN secret-ann >/dev/null

set +e
ANN="ann@another.test secret-ann"
BOB=bob%synapse.test@matrix.another.test
seen() { grep -Ev '^(timeout |  seen: )' "$1" | grep -Eq -- "$2"; }
# rx NAME STEP...: ann online in the background (through the proxy's 5223 node)
rx() { local n=$1; shift; xmpp $ANN "$@" > "$tmp/$n" 2>&1 & sleep 3; }

echo "1. the cluster"
for n in 1 2; do check "ejabberd$n lists both nodes" two $n; done

echo "2. a direct chat through ejabberd1"
rx a1 "expect:type=chat from=$BOB/?.* body=hello-1:60"
mx bob dm:@ann:another.test send:dm:hello-1 > "$tmp/b1" 2>&1
wait
check "bob's direct chat reaches ann (Synapse and ann on ejabberd1)" seen "$tmp/a1" "body=hello-1"
r=$(rooms 2); echo "      rooms seen from ejabberd2: $r"
check "one room process, on ejabberd1, seen from ejabberd2" test "$r" = "{ok, [{ejabberd@ejabberd1, true}]}"

echo "3. Synapse on ejabberd2, the room on ejabberd1"
to 8448 2
rx a2 "expect:type=chat from=$BOB/?.* body=hello-2:60" sleep:2 "send:$BOB:answer-2"
mx bob send:dm:hello-2 "expect:dm:body=answer-2:60" > "$tmp/b2" 2>&1
wait
check "bob's message through ejabberd2 reaches ann on ejabberd1" seen "$tmp/a2" "body=hello-2"
check "ann's answer reaches bob" seen "$tmp/b2" "body=answer-2"
r=$(rooms 1); echo "      rooms seen from ejabberd1: $r"
check "still one room process, on ejabberd1" test "$r" = "{ok, [{ejabberd@ejabberd1, true}]}"

echo "4. ejabberd1 stopped"
to 5223 2
compose stop -t 30 ejabberd1 >/dev/null 2>&1
sleep 5
r=$(rooms 2); echo "      rooms seen from ejabberd2: $r"
check "the room is started again on ejabberd2" test "$r" = "{ok, [{ejabberd@ejabberd2, true}]}"
rx a3 "expect:type=chat from=$BOB/?.* body=hello-3:60" sleep:2 "send:$BOB:answer-3"
mx bob send:dm:hello-3 "expect:dm:body=answer-3:60" > "$tmp/b3" 2>&1
wait
check "bob's message reaches ann on ejabberd2" seen "$tmp/a3" "body=hello-3"
check "ann's answer goes into the same room" seen "$tmp/b3" "body=answer-3"

echo "5. ejabberd1 back"
compose start ejabberd1 >/dev/null 2>&1
wait_for 180 on 1 started >/dev/null 2>&1
wait_for 120 two 1 || true
sleep 5
check "ejabberd1 is in the cluster again" two 1
r=$(rooms 1); echo "      rooms seen from ejabberd1: $r"
check "the room is still one process, on ejabberd2" test "$r" = "{ok, [{ejabberd@ejabberd2, true}]}"

if [ "$fail" != 0 ]; then
    for s in ejabberd1 ejabberd2; do echo "--- $s:"; compose logs --tail 30 $s 2>&1; done
    [ "${VERBOSE:-0}" = 1 ] && for f in "$tmp"/*; do sed "s|^|  [${f##*/}] |" "$f"; done
fi
exit "$fail"
