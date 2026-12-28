#!/bin/sh
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# LiveKit's start in its own image (compose/livekit.yaml), for one thing it does not do: it reads
# the certificate of its TURN at the start and never again. Here it is started once the certificate
# is there, and again when that has changed and nobody is in a call. When there is always somebody,
# three days are waited (a renewal comes a week before the end or earlier); then it is started
# again all the same, and the calls end that go on at that moment.
set -u
cert=/run/tls/cert.pem key=/run/tls/key.pem
every=${LIVEKIT_LOOK_EVERY:-60} patience=${LIVEKIT_PATIENCE:-259200}
say() { echo "livekit: $*"; }
sum() { cat "$cert" "$key" 2>/dev/null | sha256sum; }
people() { # how many are in calls, by LiveKit's own count; nothing when it does not say
    wget -q -T 5 -O - http://127.0.0.1:6789/metrics 2>/dev/null | awk '/^livekit_participant_total/ { n += $NF; s = 1 } END { if (s) print n + 0 }'
}
pid=
stop() { # asked nicely it waits until the last one has gone: asked twice it goes
    [ -n "$pid" ] || return 0
    kill -TERM "$pid" 2>/dev/null; sleep 1; kill -TERM "$pid" 2>/dev/null
    for _ in 1 2 3 4 5; do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
    kill -KILL "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
}
trap 'stop; exit 0' TERM INT

said=
until [ -r "$cert" ] && [ -r "$key" ]; do
    [ -n "$said" ] || say "waits for the certificate"
    said=1; sleep 5 & wait $!
done
while :; do
    was=$(sum) since=
    /livekit-server & pid=$!
    while sleep "$every" & wait $!; do
        kill -0 "$pid" 2>/dev/null || { wait "$pid"; exit $?; }     # (the container's restart policy starts it anew)
        [ "$(sum)" != "$was" ] || { since=; continue; }
        now=$(date +%s)
        [ -n "$since" ] || { since=$now; say "the certificate is a new one: starts again when nobody is in a call"; }
        n=$(people)
        [ "$n" != 0 ] || { say "starts again, for the new certificate: nobody is in a call"; break; }
        [ $((now - since)) -lt "$patience" ] || { say "starts again, for the new certificate, with ${n:-an unknown number of} people in calls: they were waited for long enough"; break; }
    done
    stop
done
