#!/bin/sh
# The image's entry point, under tini: ejabberdctl with the container's
# arguments (foreground by default). ejabberdctl foreground runs the VM as a
# child of its own shell, which dies of the SIGTERM a container stop sends;
# tini then exits and the VM is killed with the container: no module
# stopped, the sessions never closed, mnesia's log not flushed (the last
# seconds of writes lost) and every dets table repaired at the next start.
# Here a SIGTERM (or SIGINT) of a foreground run is `ejabberdctl stop`, the
# VM's own orderly shutdown, waited for.
#
# MATRIX_GW=1 in the environment (make env MATRIX_GW=1) turns the Matrix
# gateway on: ejabberd runs on conf/matrix-gw.yml, which is ejabberd.yml
# with the gateway's listener, ACL and module added. Off (0 or unset) it
# runs on ejabberd.yml, with no mod_matrix_gw and nothing on 8448.
#
# A foreground run waits for PostgreSQL to take connections first.
case "${MATRIX_GW:-}" in
    1) export EJABBERD_CONFIG_PATH=/opt/ejabberd/conf/matrix-gw.yml ;;
    ''|0) ;;
    *) echo "ejabberd-entrypoint: MATRIX_GW is 0 or 1, not '$MATRIX_GW'" >&2; exit 1 ;;
esac
case "${1:-}" in
    foreground|foreground-quiet) ;;
    *) exec ejabberdctl "$@" ;;
esac
# PostgreSQL first (ejabberd.yml's SQL_HOST and SQL_PORT): ejabberd makes
# its tables at start and would start without them. Waited for as long as
# it takes, a line every half minute.
if [ -n "${EJABBERD_MACRO_SQL_HOST:-}" ]; then
    n=0
    until timeout 2 bash -c ': > "/dev/tcp/$0/$1"' "$EJABBERD_MACRO_SQL_HOST" "${EJABBERD_MACRO_SQL_PORT:-5432}" 2>/dev/null; do
        [ $((n % 30)) != 0 ] ||
            echo "ejabberd-entrypoint: waiting for PostgreSQL at $EJABBERD_MACRO_SQL_HOST:${EJABBERD_MACRO_SQL_PORT:-5432}" >&2
        n=$((n + 1))
        sleep 1
    done
fi
ejabberdctl "$@" &
pid=$!
stop() { ejabberdctl stop >/dev/null 2>&1 || kill -TERM "$pid" 2>/dev/null; }
trap stop TERM INT
while :; do
    wait "$pid"
    rc=$?
    kill -0 "$pid" 2>/dev/null || exit "$rc"
done
