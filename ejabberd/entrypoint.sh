#!/bin/sh
# The image's entry point, under tini: ejabberdctl with the container's
# arguments (foreground by default). ejabberdctl foreground runs the VM as a
# child of its own shell, which dies of the SIGTERM a container stop sends;
# tini then exits and the VM is killed with the container: no module
# stopped, the sessions never closed, mnesia's log not flushed (the last
# seconds of writes lost) and every dets table repaired at the next start.
# Here a SIGTERM (or SIGINT) of a foreground run is `ejabberdctl stop`, the
# VM's own orderly shutdown, waited for.
case "${1:-}" in
    foreground|foreground-quiet) ;;
    *) exec ejabberdctl "$@" ;;
esac
ejabberdctl "$@" &
pid=$!
stop() { ejabberdctl stop >/dev/null 2>&1 || kill -TERM "$pid" 2>/dev/null; }
trap stop TERM INT
while :; do
    wait "$pid"
    rc=$?
    kill -0 "$pid" 2>/dev/null || exit "$rc"
done
