#!/usr/bin/env bash
# A cluster of three "hosts" on one machine, made as an operator makes one
# (docs/cluster.md): each host a copy of the repository with
# its own state/<domain>/ and compose project, made by the real make env
# ENABLE_CLUSTER=1 CLUSTER_NODE=... [CLUSTER_SEED=...] SQL_HOST=... UPLOAD_DIR=...; each other
# host's state directory the first's copied. Each project on its own
# network, plus one shared network standing for the private link between
# the hosts (CLUSTER_NODE: the node's address there), on which the operator's
# PostgreSQL runs (a plain postgres container, prepared by make pg-schema
# before the first node starts); one uploads directory they all mount.
#
#   tests/cluster-hosts.sh [IMAGE]    `make test-cluster-hosts`
#   STORE=/dev/shm/DIR                the nodes' database directories DIR/a, b, c there (made before, uid 9000's)
#   MUX_IMAGE=...                     MUX with it, on host A alone, connected to any node (CLUSTER_NODES)
#
# What one machine cannot do, and how it is done instead: a host's
# addresses are not this machine's, so compose/cluster.yaml's published
# ports (CLUSTER_NODE:CLUSTER_PORT, CLUSTER_NODE:5347-5348, CLUSTER_NODE:5350-5354) and
# compose/ejabberd.yaml's are reset by tests/compose.cluster-hosts.yaml, which puts
# the node on the private network at CLUSTER_NODE instead; make pg-schema's psql
# runs with --network host, which reaches no container network of a
# rootless engine, so its ENGINE is a shim that runs it on the private
# network (docs/cluster.md, lists what stays untested).
#
# Checked: make env writes the cluster's files (no bundled PostgreSQL);
# make pg-schema prepares the operator's PostgreSQL; the second and third
# join the first by CLUSTER_SEED and each lists the three (ejabberdctl and make
# status); an account registered on host A logs in on host B and chats
# with one on A; each host's apushd connects to its node and a push for a
# registration made on A, a message sent on B, goes out once; an upload
# slot of A's, PUT on B's upload listener, read through A's (the shared
# directory); a component on the private network connected to A's node
# answers a user on B; make dns NODES=...; make leave on B: B out of A's
# cluster (known there no more) and stopped for good; make up on B
# again: it joins again and serves; a host lost for good (C killed, its
# database volume gone) and a new one in its place under the same address,
# joined by CLUSTER_SEED; the first host (which has no CLUSTER_SEED) lost the same way,
# its replacement made with CLUSTER_SEED= another host; the cluster is one each
# time, never two on one database.
# Some five minutes. Exit status 0 when every check holds; KEEP=1
# leaves it all running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
DOMAIN=hosts.test
lane=${COMPOSE_PROJECT_NAME:-anotherim-hosts-$$}
unset COMPOSE_PROJECT_NAME COMPOSE_FILE
work=$(mktemp -d)
export PRIVATE_NET=$lane-private
pg=$lane-pg
sqlpw=s$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
bg_pids=()

cleanup() {
    for p in "${bg_pids[@]}"; do kill "$p" 2>/dev/null || true; done
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: $work ($lane-a, $lane-b, $pg, $PRIVATE_NET)"; return; fi
    for h in c b a; do [ -f "$work/$h/state/$DOMAIN/compose.env" ] && hc $h down -v >/dev/null 2>&1 || true; done
    "$ENGINE" ps -aq --filter "network=$PRIVATE_NET" | xargs -r "$ENGINE" rm -fv >/dev/null 2>&1 || true
    "$ENGINE" network rm "$PRIVATE_NET" >/dev/null 2>&1 || true
    as_root rm -rf "$work" 2>/dev/null || rm -rf "$work"
}
on_exit cleanup
trap 'echo "stopped by a failing command at line $LINENO"' ERR

# files H: host H's compose files, make env's and the overlay
files() {
    local f; f=$(sed -n 's/^COMPOSE_FILE=//p' "$work/$1/state/$DOMAIN/compose.env"):tests/compose.cluster-hosts.yaml
    case $f in *compose/mux-cluster.yaml*) f=$f:tests/compose.cluster-hosts-mux.yaml ;; esac
    echo "$f"
}
# hc H ARGS...: compose in host H's project
hc() {
    local h=$1; shift
    (cd "$work/$h" && STORE_DB=${STORE:+$STORE/$h} COMPOSE_PROJECT_NAME=$lane-$h COMPOSE_FILE=$(files "$h") \
        $COMPOSE --env-file "state/$DOMAIN/compose.env" "$@")
}
# mk H TARGET ARGS...: make TARGET on host H
mk() {
    local h=$1; shift
    local f=; [ ! -f "$work/$h/state/$DOMAIN/compose.env" ] || f=$(files "$h")
    STORE_DB=${STORE:+$STORE/$h} COMPOSE_PROJECT_NAME=$lane-$h COMPOSE_FILE=$f make -C "$work/$h" --no-print-directory -s \
        ENGINE="$ENGINE" COMPOSE="$COMPOSE" DOMAIN=$DOMAIN "$@"
}
on() { local h=$1; shift; hc "$h" exec -T ejabberd ejabberdctl "$@"; }
nodes_of() { on "$1" list_cluster 2>/dev/null | tr -d "'" | sort | tr '\n' ' '; }
all() { [ "$(nodes_of "$1")" = "ejabberd@$ipA ejabberd@$ipB ejabberd@$ipC " ]; }

# the hosts: a copy of the repository each (its files as they are here)
for h in a b c; do
    mkdir -p "$work/$h"
    (cd "$root" && git ls-files -co --exclude-standard -z | tar --null -T - -cf -) | tar -x -C "$work/$h"
done
# the private link, its addresses: the PostgreSQL .10, host A .11, host B .12, host C .13
"$ENGINE" network create "$PRIVATE_NET" >/dev/null
net=$PRIVATE_NET CLIENT=$lane-client     # lib.sh's x
clients_up
subnet=$("$ENGINE" network inspect -f '{{range .Subnets}}{{.Subnet}} {{end}}' "$PRIVATE_NET" | tr ' ' '\n' | grep -m1 '\.0/24$' || true)
[ -n "$subnet" ] || { echo "no /24 IPv4 subnet on $PRIVATE_NET"; exit 1; }
base=${subnet%.0/24}
ipP=$base.10 ipA=$base.11 ipB=$base.12 ipC=$base.13
echo "the private network $subnet: PostgreSQL $ipP, host A $ipA, host B $ipB, host C $ipC"
"$ENGINE" run -d --name "$pg" --network "$PRIVATE_NET" --ip "$ipP" --cpus "${PG_CPUS:-2}" --memory 1g --shm-size 256m \
    --tmpfs /var/lib/postgresql/data -e POSTGRES_USER=ejabberd -e POSTGRES_DB=ejabberd -e "POSTGRES_PASSWORD=$sqlpw" \
    "$POSTGRES_IMAGE" postgres -c max_connections=100 >/dev/null
pg_up() { "$ENGINE" exec "$pg" pg_isready -q -h 127.0.0.1 -U ejabberd >/dev/null 2>&1; }
wait_for 60 pg_up || { echo "the PostgreSQL did not start"; "$ENGINE" logs --tail 20 "$pg"; exit 1; }
uploads=$work/uploads
mkdir -p "$uploads"
as_root chown 9000:9000 "$uploads"
# make pg-schema's engine: its psql on the private network, not the
# machine's (which reaches no container network here)
cat >"$work/engine" <<EOF
#!/bin/sh
n=
for a; do
    shift
    [ "\$n" = 1 ] && [ "\$a" = host ] && a=$PRIVATE_NET
    n=; [ "\$a" = --network ] && n=1
    set -- "\$@" "\$a"
done
exec $ENGINE "\$@"
EOF
chmod +x "$work/engine"

# demo H: apushd's demo module beside host H's own (make env rewrites
# settings.json): it logs each push
demo() {
    python3 - "$work/$1/state/$DOMAIN/apushd/settings.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["pushModules"]["demo"] = {"type": "demo"}
json.dump(s, open(sys.argv[1], "w"), indent=2)
PY
}

echo "1. host A, the first node"
common=(ENABLE_CLUSTER=1 SQL_HOST=$ipP UPLOAD_DIR=$uploads IMAGE=$IMAGE APUSHD_IMAGE=$APUSHD_IMAGE
        REGISTRATION_VIA=invite,captcha CAPTCHA_DIFFICULTY=1 REGISTRATION_INTERVAL=infinity ${MUX_IMAGE:+WITH_MUX=yes MUX_IMAGE="$MUX_IMAGE" CLUSTER_NODES="$ipA $ipB $ipC"})
mk a env IP=192.0.2.21 CLUSTER_NODE=$ipA SQL_PASSWORD=$sqlpw "${common[@]}" >/dev/null
mk a certs-selfsigned >/dev/null
envA=$work/a/state/$DOMAIN/compose.env
check "make env ENABLE_CLUSTER=1: compose/ejabberd.yaml and compose/cluster.yaml, no bundled PostgreSQL" \
    grep -qx "COMPOSE_FILE=compose.yaml:compose/ejabberd.yaml:compose/cluster.yaml${MUX_IMAGE:+:compose/mux.yaml:compose/mux-cluster.yaml:state/$DOMAIN/compose.nodes.yaml}" "$envA"
check "the node's settings (CLUSTER_NODE, no CLUSTER_SEED, CLUSTER_PORT 4370, the components on 0.0.0.0)" \
    eval 'grep -qx "NODE=$ipA" "$work/a/state/$DOMAIN/settings.env" && grep -qx "SEED=" "$work/a/state/$DOMAIN/settings.env" &&
        grep -qx ERL_DIST_PORT=4370 "$work/a/state/$DOMAIN/settings.env" &&
        grep -qx EJABBERD_MACRO_COMPONENT_LISTEN=0.0.0.0 "$work/a/state/$DOMAIN/settings.env"'
check "the cookie in secrets.env" grep -q '^ERLANG_COOKIE=.' "$work/a/state/$DOMAIN/secrets.env"
demo a
out=$(mk a pg-schema ENGINE="$work/engine" 2>&1) || true
psql() { "$ENGINE" exec "$pg" psql -qAt -U ejabberd -d ejabberd -c "$1" 2>/dev/null; }
check "make pg-schema prepares the operator's PostgreSQL (the partitioned archive)" \
    eval '[ "$(psql "SELECT relkind FROM pg_class WHERE relname = '"'archive'"'")" = p ]'
[ "$fail" = 0 ] || echo "$out" | tail -5 | sed 's/^/      /'
mk a up >/dev/null 2>&1 || { echo "make up on host A failed"; hc a logs --tail 20 ejabberd; exit 1; }
wait_for 120 on a started >/dev/null 2>&1 || { echo "host A's node did not start"; hc a logs --tail 30 ejabberd; exit 1; }
check "host A's node is ejabberd@$ipA, alone ($(nodes_of a))" [ "$(nodes_of a)" = "ejabberd@$ipA " ]

echo "2. hosts B and C, joining by CLUSTER_SEED"
for h in b c; do
    ip=$ipB pub=192.0.2.22; [ $h = b ] || { ip=$ipC pub=192.0.2.23; }
    mkdir -p "$work/$h/state"
    cp -a "$work/a/state/$DOMAIN" "$work/$h/state/"
    mk $h env IP=$pub CLUSTER_NODE=$ip CLUSTER_SEED=$ipA "${common[@]}" >/dev/null
    demo $h
    check "host ${h^^}'s settings: its CLUSTER_NODE, A's CLUSTER_SEED, the same cookie" \
        eval 'grep -qx "NODE=$ip" "$work/$h/state/$DOMAIN/settings.env" && grep -qx "SEED=$ipA" "$work/$h/state/$DOMAIN/settings.env" &&
            cmp -s <(grep ^ERLANG_COOKIE= "$work/a/state/$DOMAIN/secrets.env") <(grep ^ERLANG_COOKIE= "$work/$h/state/$DOMAIN/secrets.env")'
    mk $h up >/dev/null 2>&1 || { echo "make up on host ${h^^} failed"; hc $h logs --tail 20 ejabberd; exit 1; }
done
for h in b c; do
    wait_for 120 on $h started >/dev/null 2>&1 || { echo "host ${h^^}'s node did not start"; hc $h logs --tail 30 ejabberd; exit 1; }
done
wait_for 90 all b || true
wait_for 90 all c || true
for h in a b c; do check "host ${h^^} lists the three nodes ($(nodes_of $h))" all $h; done
for h in a b c; do
    out=$(mk $h status 2>&1 | tr -d "'" || true)
    check "make status on host ${h^^}: the node started, the three nodes listed" \
        eval 'grep -q "is started" <<<"$out" && for i in $ipA $ipB $ipC; do grep -qxF "ejabberd@$i" <<<"$out" || exit 1; done'
    [ "$fail" = 0 ] || echo "$out" | tail -8 | sed 's/^/      /'
done

echo "3. users on the three hosts"
for u in ann bob fay pa; do on a register $u $DOMAIN secret-$u >/dev/null; done
out=$(x xchat 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" secret-bob $ipA $ipB $ipC 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "bob on host B gets ann's message from host A" has "bob ($ipB) got alice's ($ipA) message: yes"
check "ann on host A gets bob's answer" has "alice ($ipA) got bob's message: yes"
check "and her device on host C the carbon and the answer" has "alice's device on $ipC got its carbon: yes" "alice ($ipC) got bob's message: yes"
check "ann's archive, written on A, paged on B" grep -qE "^alice's archive with bob through $ipB: a2b b2a in [1-9] pages$" <<<"$out"
connected() { grep -q 'msg=connected' <<<"$(hc "$1" logs apushd 2>&1)"; }
for h in a b c; do
    wait_for 60 connected $h || true
    check "host ${h^^}'s apushd connected to its node" connected $h
done
pushes() { for h in a b c; do hc $h logs --no-log-prefix apushd 2>&1 | grep -c 'msg="demo push"' || true; done | awk '{s += $1} END {print s + 0}'; }
key=$(head -c 32 /dev/urandom | base64)   # the device's X25519 key: any 32 bytes for the demo module
r=$(x push $ipA 5223 "pa@$DOMAIN" secret-pa "bob@$DOMAIN" Bob "push.$DOMAIN" tok-pa pushModule=demo \
    "apushEncryptionPublicKey=$key" 2>&1 || true)
check "pa's phone registers on host A" grep -qxF enabled <<<"$r"
grep -qxF enabled <<<"$r" || echo "$r" | tail -3 | sed 's/^/      /'
before=$(pushes)
x send $ipB 5223 "bob@$DOMAIN" secret-bob "pa@$DOMAIN" "hello pa" >/dev/null
wait_for 15 eval '[ "$(pushes)" -gt "$before" ]' || true
sleep 3
check "bob's message on host B: one push ($(($(pushes) - before)))" [ "$(($(pushes) - before))" = 1 ]
out=$(x upload $ipA 5223 "fay@$DOMAIN" secret-fay "upload.$DOMAIN" http://$ipB:5445 http://$ipA:5445 http://$ipC:5445 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "an upload slot of host A's, PUT on host B" has "put: 201"
check "read through host A's and C's" has "get through http://$ipA:5445: 200 same" "get through http://$ipC:5445: 200 same"
check "the file in the shared directory" eval '[ -n "$(find "$uploads" -type f -name a_file.bin)" ]'
own() { sed -n "s/^EJABBERD_MACRO_$1={[^:]*: {password: \([A-Za-z0-9]*\)}.*/\1/p" "$work/a/state/$DOMAIN/secrets.env"; }
if [ -z "${MUX_IMAGE:-}" ]; then
complog=$(mktemp)
x stubcomp $ipA 5348 "mux.$DOMAIN" "$(own MUX_COMPONENT)" 60 >"$complog" 2>&1 & bg_pids+=($!)
wait_for 20 grep -qx "connected $ipA" "$complog" || true
check "a component on the private network connects to host A's node" grep -qx "connected $ipA" "$complog"
out=$(x info $ipB 5223 "fay@$DOMAIN" secret-fay "mux.$DOMAIN" 2>&1 || true)
check "a user on host B reaches it ($out)" has "info: result $ipA"
out=$(x info $ipC 5223 "fay@$DOMAIN" secret-fay "mux.$DOMAIN" 2>&1 || true)
check "and one on host C ($out)" has "info: result $ipA"
rm -f "$complog"
else
    # MUX as an operator has it: on host A alone (B and C were made with CLUSTER_SEED)
    muxed() { [ -n "$(hc "$1" ps -q mux 2>/dev/null)" ] && grep -q "connected as conference.$DOMAIN" <<<"$(hc "$1" logs mux 2>&1)"; }
    wait_for 90 muxed a || true
    check "MUX runs on host A and is connected" muxed a
    for h in b c; do check "and none runs on host ${h^^}" [ -z "$(hc $h config --services | grep -x mux)" ]; done
    out=$(x muxroom $ipB 5223 "ann@$DOMAIN" secret-ann "conference.$DOMAIN" town 2>&1 || true)
    check "a room made by a user on host B ($out)" has "created town@conference.$DOMAIN"
    talk() { out=$(x xmuc 5223 "town@conference.$DOMAIN" "ann@$DOMAIN" secret-ann $1 "bob@$DOMAIN" secret-bob $2 "fay@$DOMAIN" secret-fay $3 2>&1 || true); has "three gets two's message: yes" "owner gets two's message: yes" "two gets three's message: yes"; }
    check "users on the three hosts in it" talk $ipA $ipB $ipC
    hc a stop -t 60 ejabberd >/dev/null 2>&1; t=$(date +%s)
    wait_for 90 talk $ipB $ipC $ipB || true
    check "host A's node stopped, MUX beside it goes on with another node ($(($(date +%s) - t)) s)" talk $ipB $ipC $ipB
    mk a up >/dev/null 2>&1 || true
    wait_for 120 on a started >/dev/null 2>&1 || true
    wait_for 90 all a || true
    check "host A's node back: users on the three hosts again" talk $ipA $ipB $ipC
fi

echo "4. make dns"
out=$(mk a dns IP=192.0.2.21 NODES="192.0.2.21 192.0.2.22 192.0.2.23" 2>&1 || true)
echo "$out" | sed 's/^/      /'
zone_has() { grep -qE "^$1 +IN $2 +$3\$" <<<"$out"; }
check "an A record for the domain per node" eval 'zone_has @ A 192.0.2.21 && zone_has @ A 192.0.2.22 && zone_has @ A 192.0.2.23'
check "each node by name" eval 'zone_has node1 A 192.0.2.21 && zone_has node2 A 192.0.2.22 && zone_has node3 A 192.0.2.23'
check "an SRV target per node for clients, direct TLS and servers, equal priority and weight" \
    eval 'for n in 1 2 3; do zone_has _xmpp-client._tcp SRV "0 5 5222 node$n.$DOMAIN." && zone_has _xmpps-client._tcp SRV "0 5 5223 node$n.$DOMAIN." &&
        zone_has _xmpp-server._tcp SRV "0 5 5269 node$n.$DOMAIN." || exit 1; done'
check "no SRV target is the domain itself" \
    eval '! grep -q "IN SRV .* $DOMAIN\.\$" <<<"$out"'

echo "5. make leave, and back"
rc=0; out=$(mk b leave 2>&1) || rc=$?
check "make leave on host B ($rc)" [ "$rc" = 0 ]
[ "$rc" = 0 ] || echo "$out" | tail -5 | sed 's/^/      /'
without_b() { [ "$(nodes_of a)" = "ejabberd@$ipA ejabberd@$ipC " ] && [ "$(nodes_of c)" = "ejabberd@$ipA ejabberd@$ipC " ]; }
wait_for 30 without_b || true
check "hosts A and C list the two of them ($(nodes_of a))" without_b
known=$(on a list_cluster_detailed 2>/dev/null | grep -c "^'*ejabberd@" || true)
check "and know no other node: B is out of the cluster ($known)" [ "$known" = 2 ]
running() { [ "$("$ENGINE" inspect -f '{{.State.Running}}' "$(hc b ps -aq ejabberd)" 2>/dev/null)" = true ]; }
sleep 10
check "host B's node stopped, and stays so ($(running && echo running || echo stopped))" eval '! running && without_b'
mk b up >/dev/null 2>&1 || true
wait_for 120 on b started >/dev/null 2>&1 || true
wait_for 90 all b || true
for h in a b c; do check "make up on host B again: it joins again, host ${h^^} lists the three ($(nodes_of $h))" all $h; done
out=$(x recv $ipB 5223 "fay@$DOMAIN" secret-fay 1 2>&1 || true)
check "and serves (fay logs in on host B)" has done

echo "6. a host lost for good, a new one in its place"
# lose H: host H's node killed, its containers and its database volume gone
# (the state directory, which the operator has a copy of, stays)
lose() {
    "$ENGINE" kill -s KILL "$(hc "$1" ps -q ejabberd)" >/dev/null
    hc "$1" down -v >/dev/null 2>&1 || true
    [ -z "${STORE:-}" ] || empty_dir "$STORE/$1"
}
lose c
two() { [ "$(nodes_of "$1")" = "ejabberd@$ipA ejabberd@$ipB " ]; }
wait_for 60 two a || true
check "host C lost: A and B go on ($(nodes_of a))" two a
rc=0; out=$(mk a forget CLUSTER_NODE=$ipB 2>&1) || rc=$?
check "make forget of a node that runs is refused" eval '[ "$rc" != 0 ] && two a'
rc=0; out=$(mk a forget CLUSTER_NODE=$ipC 2>&1) || rc=$?
known=$(on a list_cluster_detailed 2>/dev/null | grep -c "^'*ejabberd@" || true)
check "make forget CLUSTER_NODE=C on host A: C is known no more ($rc, $known known)" [ "$rc:$known" = 0:2 ]
[ "$rc" = 0 ] || echo "$out" | tail -4 | sed 's/^/      /'
mk c up >/dev/null 2>&1 || true
wait_for 120 on c started >/dev/null 2>&1 || true
wait_for 90 all c || true
for h in a b c; do check "a new host C at its address, joined by CLUSTER_SEED: host ${h^^} lists the three ($(nodes_of $h))" all $h; done
out=$(x xchat 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" secret-bob $ipA $ipC $ipB 2>&1 || true)
check "a chat across A and the new C" has "bob ($ipC) got alice's ($ipA) message: yes" "alice ($ipA) got bob's message: yes"
lose a
two() { [ "$(nodes_of "$1")" = "ejabberd@$ipB ejabberd@$ipC " ]; }
wait_for 60 two b || true
check "the first host lost: B and C go on ($(nodes_of b))" two b
mk a env IP=192.0.2.21 CLUSTER_SEED=$ipB "${common[@]}" >/dev/null
demo a
mk a up >/dev/null 2>&1 || true
wait_for 120 on a started >/dev/null 2>&1 || true
wait_for 90 all a || true
for h in a b c; do check "a new host A, CLUSTER_SEED=B given: host ${h^^} lists the three ($(nodes_of $h))" all $h; done
out=$(x xchat 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" secret-bob $ipA $ipC $ipB 2>&1 || true)
check "a chat across the new A and C" has "bob ($ipC) got alice's ($ipA) message: yes" "alice ($ipA) got bob's message: yes"

[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
