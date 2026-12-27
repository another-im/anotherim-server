#!/usr/bin/env bash
# A bounded load smoke, nothing published on the host. One node (the
# default): the image (--cpus 4 --memory 4g) on a PostgreSQL of its own
# (--cpus 2 --memory 2g, its data in a volume); NODES=3: the cluster rig
# of tests/compose.cluster-test.yaml (three nodes on one PostgreSQL) with
# the nodes at the same caps (tests/compose.cluster-load.yaml). The driver
# of tests/load/ (Go, built here in a pinned golang container) beside them
# (--cpus 2 --memory 2g), its clients spread over the nodes.
#
#   tests/load.sh [IMAGE]    `make test-load`; IMAGE defaults to the Makefile's
#
# CLIENTS accounts (default 2000, at most 10000) are registered in bulk by
# ejabberd_auth:try_register through erl_call, a process per 250 accounts
# side by side in one call; the driver logs them in at RATE a second
# (100), over direct TLS (5223) with SCRAM-SHA-256, then each sends a
# message every INTERVAL seconds (10) to another for DURATION seconds (60,
# at most 300). Printed: logins/s and failures, messages
# sent/received/lost, msgs/s, the latency's p50/p95/p99/max; per node the
# VM's memory (erlang:memory(total)) before, at the peak and after, with
# the sessions at the peak, so the memory per session, and the
# container's (podman stats); PostgreSQL's connections (pg_stat_activity)
# before and at the peak. A measurement, not a gate: it fails only when
# the run itself fails (no login, a driver error, the watchdog).
# SERVER_ARGS: more options for the single node's podman run. Some three
# minutes with the defaults; everything goes at the exit; KEEP=1 leaves it.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
DOMAIN=load.test
IP=192.0.2.11
NAME=anotherim-server-load-test-$$
state=$root/state/$DOMAIN
NODES=${NODES:-1}
CLIENTS=${CLIENTS:-2000} RATE=${RATE:-100} DURATION=${DURATION:-60} INTERVAL=${INTERVAL:-10}
GO_IMAGE=${GO_IMAGE:-docker.io/library/golang@sha256:6fe2543c0b54c17b8b2f76b53fa15c6b4136bcf5bbb2f3f142546d688ca39ae8}   # 1.27-trixie
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
work=$(mktemp -d)
nodes=()                    # the nodes' containers
declare -A label            # container -> its name in the report

case $NODES in
    1)  NET=$NAME; pg=$NAME-pg
        cleanup() {
            if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME $pg $NAME-driver, network $NET, volume $pg"; else
                "$ENGINE" rm -fv "$NAME-driver" "$NAME" >/dev/null 2>&1 || true
                "$ENGINE" rm -fv "$pg" >/dev/null 2>&1 || true
                "$ENGINE" volume rm -f "$pg" >/dev/null 2>&1 || true
                "$ENGINE" network rm -f "$NET" >/dev/null 2>&1 || true
            fi
        }
        psql_in() { "$ENGINE" exec "$pg" sh -c 'psql -qAt -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "$1"' sh "$1"; } ;;
    3)  export IMAGE APUSHD_IMAGE POSTGRES_IMAGE STATE=$state ROOT=$root
        export COMPOSE_PROJECT_NAME=$NAME COMPOSE_FILE=$here/compose.cluster-test.yaml:$here/compose.cluster-load.yaml
        NET=${NAME}_default
        compose() { $COMPOSE "$@"; }
        cleanup() {
            if [ "${KEEP:-0}" = 1 ]; then echo "kept: container $NAME-driver; COMPOSE_PROJECT_NAME=$NAME COMPOSE_FILE=$COMPOSE_FILE $COMPOSE down -v"; else
                "$ENGINE" rm -fv "$NAME-driver" >/dev/null 2>&1 || true
                compose down -v >/dev/null 2>&1 || true
            fi
        }
        psql_in() { compose exec -T postgres sh -c 'psql -qAt -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "$1"' sh "$1"; } ;;
    *)  echo "NODES is 1 or 3"; exit 2 ;;
esac
on_exit 'cleanup; [ -z "${sampler:-}" ] || kill "$sampler" 2>/dev/null || true; rm -rf "$work"'

# erl_eval CONTAINER: the Erlang expression on stdin evaluated in the
# container's ejabberd node (erl_call with the node's own cookie; by its
# port when the node has no epmd, a cluster node)
erl_eval() {
    "$ENGINE" exec -i "$1" sh -c '. /opt/ejabberd/conf/ejabberdctl.cfg
        case ${ERLANG_NODE#*@} in *.*) at="-name $ERLANG_NODE" ;; *) at="-sname $ERLANG_NODE" ;; esac
        [ -z "${ERL_DIST_PORT:-}" ] || at="-address 127.0.0.1:$ERL_DIST_PORT"
        $(ls -d /opt/ejabberd-*/erts-*/bin)/erl_call $at -c "$(cat ~/.erlang.cookie)" -e'
}
# vm_mem CONTAINER: the VM's memory in bytes
vm_mem() { echo 'erlang:memory(total).' | erl_eval "$1" | sed -n 's/^{ok, *\([0-9]*\)}$/\1/p'; }
sessions() { "$ENGINE" exec "$1" ejabberdctl stats onlineusersnode; }
cmem() { "$ENGINE" stats --no-stream --format '{{.MemUsage}}' "$1" | cut -d/ -f1 | tr -d ' '; }
pgconns() { psql_in "SELECT count(*) FROM pg_stat_activity WHERE datname = current_database()"; }
mib() { awk -v b="$1" 'BEGIN { printf "%.1f", b / 1048576 }'; }

echo "building the driver"
"$ENGINE" run --rm --cpus 2 --memory 2g -v "$here/load:/src:ro,Z" -v "$work:/out:Z" -w /src \
    -e CGO_ENABLED=0 -e GOCACHE=/tmp/gocache -e GOFLAGS=-buildvcs=false "$GO_IMAGE" \
    go build -trimpath -o /out/load-driver . || exit 1

make_env IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" 2>/dev/null
certs
if [ "$NODES" = 1 ]; then
    "$ENGINE" network create "$NET" >/dev/null
    "$ENGINE" run -d --name "$pg" --network "$NET" --env-file "$state/postgres.env" --cpus 2 --memory 2g \
        --shm-size 256m -v "$pg:/var/lib/postgresql/data" \
        -v "$root/ejabberd/sql:/anotherim-sql:ro,z" -v "$root/ejabberd/sql/init.sh:/docker-entrypoint-initdb.d/anotherim.sh:ro,z" \
        "$POSTGRES_IMAGE" postgres -c max_connections=200 >/dev/null
    wait_for 60 psql_in 'SELECT 1' >/dev/null 2>&1 || { echo "PostgreSQL did not start"; "$ENGINE" logs "$pg" | tail; exit 1; }
    "$ENGINE" run -d --log-driver "$RIG_LOG" --name "$NAME" --network "$NET" --env-file "$state/settings.env" --env-file "$state/secrets.env" \
        -e EJABBERD_MACRO_SQL_HOST="$pg" -v "$state/certs:/opt/ejabberd/conf/certs:ro,z" \
        --cpus 4 --memory 4g --ulimit nofile=262144:262144 ${SERVER_ARGS:-} "$IMAGE" >/dev/null
    server_up
    nodes=("$NAME"); label[$NAME]=node; targets=$NAME:5223
else
    compose up -d postgres ejabberd1 ejabberd2 ejabberd3 >/dev/null 2>&1 || { echo "the rig did not come up"; compose logs --tail 20; exit 1; }
    targets=
    for n in 1 2 3; do
        c=$(compose ps -q "ejabberd$n"); nodes+=("$c"); label[$c]=ejabberd$n; targets+=${targets:+,}ejabberd$n:5223
        wait_for 120 "$ENGINE" exec "$c" ejabberdctl started >/dev/null 2>&1 || { echo "ejabberd$n did not start"; exit 1; }
    done
    three() { [ "$("$ENGINE" exec "${nodes[2]}" ejabberdctl list_cluster 2>/dev/null | grep -c '^ejabberd@')" = 3 ]; }
    wait_for 120 three || { echo "the three nodes did not join"; exit 1; }
fi

echo "registering $CLIENTS accounts"
t0=$(date +%s)
# a process per 250 accounts, side by side, in one call
printf 'S = self(), F = fun(B) -> [ok = ejabberd_auth:try_register(<<"load", (integer_to_binary(I))/binary>>, <<"%s">>, <<"pw", (integer_to_binary(I))/binary>>) || I <- lists:seq(B, min(B + 249, %d))], S ! done end, Bs = lists:seq(1, %d, 250), [spawn(fun() -> F(B) end) || B <- Bs], [receive done -> ok after 300000 -> timeout end || _ <- Bs].\n' \
    "$DOMAIN" "$CLIENTS" "$CLIENTS" | erl_eval "${nodes[0]}" >/dev/null
registered=$("$ENGINE" exec "${nodes[0]}" ejabberdctl stats registeredusers)
echo "registered $registered in $(( $(date +%s) - t0 )) s"
[ "$registered" -ge "$CLIENTS" ] || { echo "registration failed"; exit 1; }

declare -A before
for n in "${nodes[@]}"; do before[$n]=$(vm_mem "$n"); done
pg_before=$(pgconns)
# the peak: sampled every two seconds while the driver runs
( while :; do
    for n in "${nodes[@]}"; do echo "$n $(vm_mem "$n") $(sessions "$n") $(cmem "$n")"; done
    echo "pg $(pgconns)"
    sleep 2
  done ) > "$work/samples" 2>/dev/null &
sampler=$!

echo "driver: $CLIENTS clients at $RATE/s over $targets, a message every $INTERVAL s for $DURATION s"
rc=0
timeout $((CLIENTS / RATE + DURATION + 240)) "$ENGINE" run --name "$NAME-driver" --network "$NET" \
    --cpus 2 --memory 2g --ulimit nofile=65536:65536 -v "$work/load-driver:/load-driver:ro,Z" "$GO_IMAGE" \
    /load-driver -targets "$targets" -domain "$DOMAIN" -n "$CLIENTS" -rate "$RATE" \
    -duration "${DURATION}s" -interval "${INTERVAL}s" || rc=$?
kill "$sampler" 2>/dev/null || true; sampler=
sleep 2

echo "per node (VM memory = erlang:memory(total); container = podman stats)"
for n in "${nodes[@]}"; do
    read -r pm ps pc < <(awk -v n="$n" '$1 == n && $2 > m { m = $2; s = $3; c = $4 } END { print m + 0, s + 0, c }' "$work/samples")
    ms=$(awk -v n="$n" '$1 == n && $3 > m { m = $3 } END { print m + 0 }' "$work/samples")
    after=$(vm_mem "$n")
    per=$([ "$ms" -gt 0 ] && awk -v a="$pm" -v b="${before[$n]}" -v s="$ps" 'BEGIN { printf "%.1f", (a - b) / (s > 0 ? s : 1) / 1024 }' || echo -)
    echo "  ${label[$n]}: VM before $(mib "${before[$n]}") MiB, peak $(mib "$pm") MiB at $ps sessions (most sessions $ms), after $(mib "$after") MiB; ${per} KiB per session; container peak $pc"
done
echo "PostgreSQL connections: $pg_before before, $(awk '$1 == "pg" && $2 > m { m = $2 } END { print m + 0 }' "$work/samples") at the peak"
[ "$rc" = 0 ] || { echo "the driver failed ($rc)"; exit 1; }
