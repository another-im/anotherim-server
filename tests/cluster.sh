#!/usr/bin/env bash
# A cluster on one host (tests/compose.cluster-test.yaml): three ejabberd
# nodes on the bundled PostgreSQL, the second and third joining the first
# by their SEED. A smoke for now (lane W4 grows it into make test-cluster).
#
#   tests/cluster.sh [IMAGE]     `make test-cluster`; IMAGE defaults to the Makefile's
#
# Checked: every node lists the three (ejabberdctl list_cluster); an
# account registered through ejabberd1 logs in on ejabberd2 (and gets a
# FAST token there, which logs in). Exit status 0 when every check holds;
# KEEP=1 leaves the rig running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
DOMAIN=cluster.test
IP=192.0.2.11
state=$root/state/$DOMAIN
export IMAGE APUSHD_IMAGE POSTGRES_IMAGE STATE=$state ROOT=$root
export COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME:-anotherim-cluster-test-$$} COMPOSE_FILE=$here/compose.cluster-test.yaml
compose() { $COMPOSE "$@"; }
# on N COMMAND...: ejabberdctl on node N; node N's container
on() { local n=$1; shift; compose exec -T "ejabberd$n" ejabberdctl "$@"; }
box() { compose ps -q "ejabberd$1"; }

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: COMPOSE_PROJECT_NAME=$COMPOSE_PROJECT_NAME COMPOSE_FILE=$COMPOSE_FILE $COMPOSE down -v"
    else compose down -v >/dev/null 2>&1 || true; fi
}
on_exit cleanup

make_env IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" 2>/dev/null
certs
compose up -d >/dev/null 2>&1 || { echo "the rig did not come up"; compose logs --tail 20; exit 1; }
for n in 1 2 3; do
    wait_for 120 on $n started >/dev/null 2>&1 || { echo "ejabberd$n did not start"; compose logs --tail 30 ejabberd$n; exit 1; }
done
three() { [ "$(on "$1" list_cluster 2>/dev/null | grep -c '^ejabberd@ejabberd[123]$')" = 3 ]; }
wait_for 120 three 1 || true
for n in 1 2 3; do
    wait_for 30 three $n || true
    check "ejabberd$n lists the three nodes ($(on $n list_cluster 2>/dev/null | tr '\n' ' '))" three $n
done

on 1 register ann "$DOMAIN" secret-ann >/dev/null
out=$(xmpp_client "container:$(box 2)" login localhost 5223 "ann@$DOMAIN" secret-ann new-secret-ann 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "ann, registered through ejabberd1, logs in on ejabberd2 and gets a FAST token there" \
    eval 'has "token: given" && has "token login: bound"'

[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
