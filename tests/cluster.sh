#!/usr/bin/env bash
# mod_schedule on a cluster: two nodes of the image, ejabberd@node-a and
# ejabberd@node-b, on one podman network, joined with ejabberdctl
# join_cluster, mod_schedule on its default Mnesia backend.
#
#   tests/cluster.sh [IMAGE]     `make test-cluster`; IMAGE defaults to the Makefile's
#
# Checked: B is in A's cluster and the schedule table is on both (disc
# copies); an item submitted on A is listed on B; A stopped before its
# time, B sends it; with both nodes up an item goes once; and one due while
# the whole cluster was down goes once when both start again at the same
# time, both nodes' processes looking at once. "Once" is counted in ann's
# archive, which here is each node's own SQLite file (the image's MAM), so
# a message sent by both nodes would be there twice in all; and in bob's
# offline store, which is Mnesia and the cluster's. Exit status 0 when every check
# holds; KEEP=1 leaves the containers and the network behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
DOMAIN=cluster.test
IP=192.0.2.7
NAME=anotherim-server-cluster-test-$$
state=$root/state/$DOMAIN
cookie=$(head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')
fail=0

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME-a $NAME-b, network $NAME"; else
        "$ENGINE" rm -f "$NAME-a" "$NAME-b" >/dev/null 2>&1 || true
        "$ENGINE" network rm -f "$NAME" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

check() {   # check DESCRIPTION COMMAND...
    if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}

make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP POW_DIFFICULTY=1 \
    REGISTRATION_TIMEOUT=infinity >/dev/null
if [ ! -f "$state/certs/server.pem" ]; then
    make -C "$root" --no-print-directory certs-selfsigned DOMAIN=$DOMAIN >/dev/null
fi
"$ENGINE" network create "$NAME" >/dev/null

# node X: the container $NAME-X, host node-X, ejabberd@node-X (an
# ejabberdctl.cfg of its own, which every ejabberdctl in the container
# reads, the image's entry point's too) and the shared cookie, both written
# before the image's entry point starts ejabberd
create() {
    "$ENGINE" run -d --name "$NAME-$1" --hostname "node-$1" --network "$NAME" --network-alias "node-$1" \
        --env-file "$state/settings.env" --env-file "$state/secrets.env" \
        -e EJABBERDCTL_CONFIG_PATH=/opt/ejabberd/node.cfg \
        -v "$state/certs:/opt/ejabberd/conf/certs:ro,z" --entrypoint /bin/sh "$IMAGE" -c \
        "umask 077; echo '$cookie' > /opt/ejabberd/.erlang.cookie
         printf 'SPOOL_DIR=/opt/ejabberd/database\nERLANG_NODE=ejabberd@node-$1\n' > /opt/ejabberd/node.cfg
         exec /usr/bin/tini -- ejabberd-entrypoint foreground" >/dev/null
}
ctl() {     # ctl X COMMAND...: ejabberdctl on node X
    local n=$1; shift
    "$ENGINE" exec "$NAME-$n" ejabberdctl "$@"
}
started() {
    for _ in $(seq 90); do
        ctl "$1" started >/dev/null 2>&1 && return 0
        sleep 1
    done
    echo "node $1 did not start"; "$ENGINE" logs "$NAME-$1" 2>&1 | tail -20; return 1
}
client() {  # client X ARGS...: the test client in node X's network namespace
    local n=$1; shift
    "$ENGINE" run --rm --network "container:$NAME-$n" -v "$here/xmpp-client.py:/c.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /c.py "$@"
}
sent() {    # sent TEXT: how many times ann's archives, on both nodes, hold TEXT
    local n total=0
    for n in a b; do
        n=$(client $n schedule localhost 5223 "ann@$DOMAIN" secret-ann "mam:bob@$DOMAIN" 2>/dev/null \
            | sed -n 's/^mam: //p' | tr '|' '\n' | grep -cxF "$1" || true)
        total=$((total + n))
    done
    echo $total
}
down() {    # down X...: the containers stopped (ejabberd's own shutdown, by the entry point)
    local n
    for n in "$@"; do "$ENGINE" stop -t 30 "$NAME-$n" >/dev/null & done
    wait
}
offline() { # bob's offline messages, as node X counts them
    ctl "$1" get_offline_count bob $DOMAIN 2>/dev/null | tr -d '[:space:]'
}
wait_offline() {    # wait_offline X N SECONDS: until bob has N, at most SECONDS
    for _ in $(seq "$3"); do
        [ "$(offline "$1")" = "$2" ] && return 0
        sleep 1
    done
    return 1
}

create a
started a
create b
started b
ctl b join_cluster ejabberd@node-a >/dev/null 2>&1 || true
started b
out=$(ctl a list_cluster 2>/dev/null | tr -d "'" | sort | tr '\n' ' ')
echo "      cluster: $out"
check "node-b joined node-a's cluster" [ "$out" = "ejabberd@node-a ejabberd@node-b " ]
ctl a register ann $DOMAIN secret-ann >/dev/null
ctl a register bob $DOMAIN secret-bob >/dev/null
out=$(ctl b mnesia_table_info schedule 2>/dev/null | tr -d '\n ' | grep -o "{disc_copies,\[[^]]*\]}" || true)
echo "      schedule: $out"
check "the schedule table has a disc copy on each node" \
    [ "$(tr -d "'" <<<"$out" | grep -o 'ejabberd@node-[ab]' | sort | tr '\n' ' ')" = "ejabberd@node-a ejabberd@node-b " ]

# 1. Submitted on A, listed on B; A stopped before its time: B sends it.
out=$(client a schedule localhost 5223 "ann@$DOMAIN" secret-ann "submit:one:bob@$DOMAIN:20:sent by b" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "ann schedules on node-a" grep -qx "submit one: result" <<<"$out"
out=$(client b schedule localhost 5223 "ann@$DOMAIN" secret-ann list 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "node-b lists it" grep -q "^item ?[0-9a-f]* to=bob@$DOMAIN status=scheduled" <<<"$out"
down a
check "node-a gone, node-b sends it at its time (within its minute's look)" wait_offline b 1 90
"$ENGINE" start "$NAME-a" >/dev/null
started a
check "node-a back in the cluster" [ "$(ctl a list_cluster 2>/dev/null | tr -d "'" | sort | tr '\n' ' ')" = "ejabberd@node-a ejabberd@node-b " ]
check "and it went once" [ "$(offline a)" = 1 -a "$(sent "sent by b")" = 1 ]

# 2. Both up: once.
out=$(client a schedule localhost 5223 "ann@$DOMAIN" secret-ann "submit:two:bob@$DOMAIN:15:both up" 2>&1 || true)
echo "$out" | sed 's/^/      /'
wait_offline a 2 40 || true
sleep 65    # node-b's timer looks too, within its minute
check "with both nodes up it goes once" [ "$(offline b)" = 2 -a "$(sent "both up")" = 1 ]

# 3. Due while the whole cluster is down: once, when both start at once.
out=$(client b schedule localhost 5223 "ann@$DOMAIN" secret-ann "submit:three:bob@$DOMAIN:12:the cluster was down" 2>&1 || true)
echo "$out" | sed 's/^/      /'
down a b
sleep 15
"$ENGINE" start "$NAME-a" "$NAME-b" >/dev/null
started a
started b
check "due while the cluster was down, it goes once both are up" wait_offline a 3 30
sleep 10
check "and only once" [ "$(offline b)" = 3 -a "$(sent "the cluster was down")" = 1 ]
out=$(client a recv localhost 5223 "bob@$DOMAIN" secret-bob 3 2>&1 || true)
echo "$out" | sed 's/^/      /'
out=$(client a schedule localhost 5223 "ann@$DOMAIN" secret-ann list 2>&1 || true)
check "nothing is left held" grep -qx "list: 0" <<<"$out"
check "every stop closed Mnesia and dets cleanly (no repair at a start)" \
    sh -c "! { $ENGINE logs $NAME-a; $ENGINE logs $NAME-b; } 2>&1 | grep -q 'not properly closed'"
exit "$fail"
