#!/usr/bin/env bash
# The Matrix gateway beside a cluster: one instance, three nodes
# (tests/compose.cluster-test.yaml), a real Synapse. ann's sessions are on
# the nodes the gateway is not connected to. Numbered messages go both ways,
# in a chat and in a room of Synapse's, while the node it is connected to is
# killed, and again while one is stopped in order: it connects to another
# within a minute; bob's messages all reach ann, hers reach him or come back
# to her as errors, and none is anywhere twice. Synapse finds the gateway as
# in life, by the SRV record of <domain>, whose addresses are the nodes'.
#
#   MATRIGRAM_IMAGE=... MG_CLIENT_IMAGE=... tests/cluster-matrigram.sh [IMAGE]
#   MATRIGRAM_SRC   matrigram's source tree, for its test drivers (default ../matrigram)
#
# What a killed node takes with it is the cluster's (docs/cluster.md): a
# message of ann's that was on its way through it is gone without a word. The
# row says which, with their seconds from the kill; one that is gone more
# than five seconds from it fails the row.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
DOMAIN=another.test     # the drivers' domain
. "$here/cluster-rig.sh"
: "${MATRIGRAM_IMAGE:?}" "${MG_CLIENT_IMAGE:?}"
MATRIGRAM_SRC=$(cd "${MATRIGRAM_SRC:-$root/../matrigram}" && pwd)
SYNAPSE_IMAGE=${SYNAPSE_IMAGE:-$(sed -n 's/^: "${SYNAPSE_IMAGE:=\(.*\)}"$/\1/p' "$MATRIGRAM_SRC/tests/rig/images.env")}
MG_CA=$work/ca; mkdir "$MG_CA"; chmod 0755 "$work" "$MG_CA"
export DOMAIN MATRIGRAM_IMAGE MG_CLIENT_IMAGE MATRIGRAM_SRC SYNAPSE_IMAGE MG_CA
export COMPOSE_FILE=$COMPOSE_FILE:$here/compose.cluster-matrigram.yaml
[ ! -e "$state" ] || { echo "$state is there: another run in this tree"; exit 2; }
on_exit rig_cleanup
trap 'echo "stopped by a failing command at line $LINENO"' ERR
. "$here/matrix-ca.sh"
leaf server $DOMAIN "*.$DOMAIN"; leaf synapse synapse.test
# the gateway shows Matrix servers the certificate of <domain>, though they come to matrix.<domain>
leaf gateway $DOMAIN
echo "nameserver 127.0.0.1" > "$MG_CA/resolv.conf"
rig_env WITH_MATRIX=1 MATRIGRAM_IMAGE="$MATRIGRAM_IMAGE"
cat "$MG_CA/server.crt" "$MG_CA/ca.crt" "$MG_CA/server.key" > "$state/certs/server.pem"
# what make env ENABLE_CLUSTER=1 writes (tests/component.sh), with this rig's names in place of private addresses
cat > "$MG_CA/matrigram.json" <<J
{"domain": "$DOMAIN", "secret": "$(own MATRIX_COMPONENT)", "xmpp": ["ejabberd1:5352", "ejabberd2:5352", "ejabberd3:5352"],
 "matrix": {"store": "/var/lib/matrigram/store", "listen": "0.0.0.0:8448", "certificate": "/tls/gateway.crt", "certificate_key": "/tls/gateway.key",
  "allow_networks": ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"]}}
J
chmod 0644 "$MG_CA"/* "$state/certs/server.pem"
rig_up

gw=matrix.$DOMAIN bob="bob%synapse.test@$gw" hall="#hall%synapse.test@$gw"
out=$work/out; mkdir "$out"
client=$COMPOSE_PROJECT_NAME-client-1
xmpp() { local n=$1 u=$2; shift 2; "$ENGINE" exec -e XMPP_HOST=ejabberd$n "$client" python3 /rig/xmpp.py "$u@$DOMAIN" "secret-$u/r$n$RANDOM" "$@" 2>&1 || true; }
mx() { "$ENGINE" exec "$client" python3 /rig/mx.py "$@" 2>&1 || true; }
go() { "$ENGINE" exec "$client" touch "/tmp/go-$1"; }
there() { grep -E -- "$2" "$out/$1" >/dev/null 2>&1; }
at_least() { [ "$(grep -Ec -- "$3" "$out/$2" 2>/dev/null || true)" -ge "$1" ]; }
gateway() { part_on "$gw" "${1:-1}"; }
one_node() { [[ "$(gateway "${1:-1}")" =~ ^[123]$ ]]; }

accounts ann >/dev/null
wait_for 90 one_node || true
at=$(gateway)
check "one gateway connected, to one node (ejabberd${at:-?})" one_node
[ "$fail" = 0 ] || { compose logs --tail 20 matrigram; exit 1; }
for n in 1 2 3; do
    xmpp $n ann "disco:$gw" > "$out/disco$n"
    check "a user on ejabberd$n finds it" there "disco$n" "^disco $gw result"
done
check "Synapse is there" wait_for 90 eval 'mx bob create:hall:the-talk > "$out/hall"; there hall "^room "'
o1=$((at % 3 + 1))
xmpp $o1 ann "send:$bob:hello-bob" sleep:2 > "$out/first"
mx bob accept:60 history:invited "expect:invited:body=hello-bob:30" send:invited:hello-ann > "$out/accept"
check "a chat begun by ann reaches bob" there accept '^m.room.message .*body=hello-bob'
# its log can lag a moment behind; what it holds is said when the row is red
by_srv() { said=$(compose logs --no-log-prefix names 2>&1); grep "^asked _matrix-fed._tcp.$DOMAIN 33" <<<"$said" >/dev/null; }
check "Synapse came by the SRV record, to matrix.$DOMAIN, and took a certificate that names $DOMAIN alone" \
    eval 'wait_for 10 by_srv && ! openssl x509 -in "$MG_CA/gateway.crt" -noout -text | grep "matrix\." >/dev/null'
[ "$fail" = 0 ] || { echo "$said"; tail -n 5 "$out"/*; compose logs --tail 20 matrigram; exit 1; }

# judged TEXT NAME PREFIX N FILES [WORD]...: matrigram's judge of numbered messages on what the files hold
judged() {
    local text=$1 name=$2 prefix=$3 n=$4 files=$5 rc=0 line far; shift 5
    # shellcheck disable=SC2086
    line=$(cat $files | "$ENGINE" exec -i "$client" python3 /rig/judge.py numbers "$prefix" "$n" "break=$cut" "$@") || rc=$?
    echo "      $line"
    if [ "$rc" != 0 ] && [ "${gone:-}" = 1 ] && grep -q ' twice=- ' <<<"$line"; then
        far=$(sed -n 's/.* missing=\([^ ]*\) .*/\1/p' <<<"$line" | tr ',' '\n' | awk -F'[@s]' '$2 + 0 > 5 || $2 + 0 < -5' | wc -l)
        check "$text; what is missing was on its way through the node at that moment" [ "$far" = 0 ]
    else check "$text" [ "$rc" = 0 ]; fi
}
# through NAME WHAT COMMAND: the two streams each way while COMMAND takes the gateway's node away
through() {
    local name=$1 what=$2 how=$3 o1 o2 n t pids=()
    at=$(gateway "$((at % 3 + 1))"); o1=$((at % 3 + 1)) o2=$(((at + 1) % 3 + 1))
    echo "$what: the gateway is on ejabberd$at, ann on ejabberd$o1 and ejabberd$o2"
    xmpp $o1 ann carbons "follow:$name:900" > "$out/$name-ann" & pids+=($!)
    xmpp $o1 ann "join:$hall/ann:0" "expect:codes=.*110:90" "gcstream:$hall:$name-room-ann:30:1:$name-back" dump:20 > "$out/$name-room" & pids+=($!)
    wait_for 60 at_least 1 "$name-ann" '^carbons result' || true
    mx bob "follow:invited:$name:900" > "$out/$name-bob" & pids+=($!)
    mx rob join:#hall:synapse.test "follow:hall:$name:900" > "$out/$name-hall" & pids+=($!)
    wait_for 60 at_least 1 "$name-hall" '^waiting ' || true
    mx bob2 join:#hall:synapse.test "stream:hall:$name-room-bob:30:1:$name-back" > "$out/$name-from-hall" & pids+=($!)
    mx bob "stream:invited:$name-bob:30:1:$name-back" > "$out/$name-from-bob" & pids+=($!)
    xmpp $o2 ann "stream:$bob:$name-ann:30:1:$name-back" dump:20 > "$out/$name-from-ann" & pids+=($!)
    wait_for 90 eval 'at_least 8 "$name-ann" "body=$name-bob " && at_least 8 "$name-room" "^sent " && at_least 8 "$name-from-ann" "^sent "' ||
        { check "$what: messages flow before it" false; go "$name-back"; go "$name"; wait "${pids[@]}" || true; return; }
    cut=$(date +%s.%3N) t=$(date +%s)
    $how "$at"
    wait_for 60 eval 'n=$(gateway $o1); [[ "$n" =~ ^[123]$ ]] && [ "$n" != "$at" ]' || true
    n=$(gateway $o1)
    check "$what: the gateway connects to another node by itself (ejabberd${n:-?}, $(($(date +%s) - t)) s)" eval '[[ "$n" =~ ^[123]$ ]] && [ "$n" != "$at" ]'
    sleep 15; go "$name-back"; sleep 25; go "$name"
    wait "${pids[@]}" || true
    count() { grep -c '^sent ' "$out/$1" || true; }
    xmpp $o1 ann mam dump:1 > "$out/$name-archive"
    gone= judged "$what: bob's messages all reach ann, none twice" in "$name-bob" "$(count "$name-from-bob")" "$out/$name-from-bob $out/$name-ann $out/$name-archive"
    gone=1 judged "$what: ann's reach bob or come back to her, none twice" out "$name-ann" "$(count "$name-from-ann")" "$out/$name-from-ann $out/$name-bob" either
    gone= judged "$what: in the room, Matrix users' messages all reach ann" rin "$name-room-bob" "$(count "$name-from-hall")" "$out/$name-from-hall $out/$name-room"
    grep -E '^sent |type=error' "$out/$name-room" > "$out/$name-room-sent" || true
    gone=1 judged "$what: and hers reach them or come back to her" rout "$name-room-ann" "$(count "$name-room")" "$out/$name-room-sent $out/$name-hall" either
    start_node "$at"; wait_for 60 all_three || true
    xmpp "$at" ann "send:$bob:$name-again" sleep:2 > "$out/$name-again"
    mx bob "expect:invited:body=$name-again:60" "send:invited:$name-too" > "$out/$name-again-bob"
    xmpp "$at" ann sleep:4 mam dump:1 > "$out/$name-again-ann"
    check "ejabberd$at is back: its user and bob talk" eval 'there "$name-again-bob" "^m.room.message .*body=$name-again" && there "$name-again-ann" "body=$name-too"'
}
through kill "its node killed" kill_node
through stop "its node stopped" stop_node

[ "$fail" = 0 ] || { compose logs --no-log-prefix --tail 40 matrigram; tail -n 4 "$out"/*; }
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
