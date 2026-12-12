#!/usr/bin/env bash
# A bounded load smoke: the image on one node (ejabberd --cpus 4 --memory
# 4g), the driver of tests/load/ (Go, built here in a pinned golang
# container) beside it on a network of its own (--cpus 2 --memory 2g),
# nothing published on the host.
#
#   tests/load.sh [IMAGE]    `make test-load`; IMAGE defaults to the Makefile's
#
# CLIENTS accounts (default 2000, at most 10000) are registered in bulk by
# ejabberd_auth:try_register through erl_call, a process per 250 accounts
# side by side in one call; the driver logs them in at RATE a second (100), over
# direct TLS (5223) with SCRAM-SHA-256, then each sends a message every
# INTERVAL seconds (10) to another for DURATION seconds (60, at most 300). Printed: logins/s and
# failures, messages sent/received/lost, msgs/s, the latency's
# p50/p95/p99/max, and per node the VM's memory (erlang:memory(total))
# before, at the peak and after with the sessions at the peak, so the
# memory per session, and the container's (podman stats). A measurement,
# not a gate: it fails only when the run itself fails (no login, a
# driver error, the watchdog). SERVER_ARGS: more options for the nodes'
# podman run (--tmpfs /opt/ejabberd/database:mode=1777 takes the disk out). Some three minutes with the defaults; the
# containers and the network go at the exit; KEEP=1 leaves them.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
DOMAIN=load.test
IP=192.0.2.11
NAME=anotherim-server-load-test-$$
NET=$NAME
state=$root/state/$DOMAIN
CLIENTS=${CLIENTS:-2000} RATE=${RATE:-100} DURATION=${DURATION:-60} INTERVAL=${INTERVAL:-10}
GO_IMAGE=${GO_IMAGE:-docker.io/library/golang@sha256:6fe2543c0b54c17b8b2f76b53fa15c6b4136bcf5bbb2f3f142546d688ca39ae8}   # 1.27-trixie
work=$(mktemp -d)
nodes=("$NAME")

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers ${nodes[*]} $NAME-driver, network $NET"; else
        "$ENGINE" rm -f "$NAME-driver" >/dev/null 2>&1 || true
        "$ENGINE" rm -f "${nodes[@]}" >/dev/null 2>&1 || true
        "$ENGINE" network rm -f "$NET" >/dev/null 2>&1 || true
    fi
    [ -z "${sampler:-}" ] || kill "$sampler" 2>/dev/null || true
    rm -rf "$work"
}
on_exit cleanup

# erl_eval CONTAINER: the Erlang expression on stdin evaluated in the
# container's ejabberd node (erl_call, the node's own cookie)
erl_eval() {
    "$ENGINE" exec -i "$1" sh -c 'cfg=/opt/ejabberd/conf/ejabberdctl.cfg
        node=${ERLANG_NODE:-$(sed -n "s/^ERLANG_NODE=//p" $cfg)}
        case ${node#*@} in *.*) n=-name ;; *) n=-sname ;; esac
        $(ls -d /opt/ejabberd-*/erts-*/bin)/erl_call $n "$node" -c "$(cat ~/.erlang.cookie)" -e'
}
# vm_mem CONTAINER: the VM's memory in bytes
vm_mem() { echo 'erlang:memory(total).' | erl_eval "$1" | sed -n 's/^{ok, *\([0-9]*\)}$/\1/p'; }
sessions() { "$ENGINE" exec "$1" ejabberdctl stats onlineusersnode; }
cmem() { "$ENGINE" stats --no-stream --format '{{.MemUsage}}' "$1" | cut -d/ -f1 | tr -d ' '; }
mib() { awk -v b="$1" 'BEGIN { printf "%.1f", b / 1048576 }'; }

echo "building the driver"
"$ENGINE" run --rm --cpus 2 --memory 2g -v "$here/load:/src:ro,Z" -v "$work:/out:Z" -w /src \
    -e CGO_ENABLED=0 -e GOCACHE=/tmp/gocache -e GOFLAGS=-buildvcs=false "$GO_IMAGE" \
    go build -trimpath -o /out/load-driver . || exit 1

make_env
certs
"$ENGINE" network create "$NET" >/dev/null
start_server --network "$NET" --cpus 4 --memory 4g --ulimit nofile=262144:262144 ${SERVER_ARGS:-}
targets=$(printf '%s:5223,' "${nodes[@]}"); targets=${targets%,}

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
# the peak: sampled every two seconds while the driver runs
( while :; do
    for n in "${nodes[@]}"; do echo "$n $(vm_mem "$n") $(sessions "$n") $(cmem "$n")"; done
    sleep 2
  done ) > "$work/samples" 2>/dev/null &
sampler=$!

echo "driver: $CLIENTS clients at $RATE/s, a message every $INTERVAL s for $DURATION s"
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
    echo "  $n: VM before $(mib "${before[$n]}") MiB, peak $(mib "$pm") MiB at $ps sessions (most sessions $ms), after $(mib "$after") MiB; ${per} KiB per session; container peak $pc"
done
echo "PostgreSQL connections: n/a (this image keeps its data in mnesia/SQLite)"
[ "$rc" = 0 ] || { echo "the driver failed ($rc)"; exit 1; }
