#!/usr/bin/env bash
# The server, started, with real clients on it: mod_carboncopy_self's two
# rules and the carbons around them, end to end (the eunit suite covers the
# rules' predicates; this covers what a client receives).
#
#   tests/carbons.sh [IMAGE]          `make test-carbons`; IMAGE defaults to the Makefile's
#
# A throwaway server on the test domain carbons.test (rendered under
# state/carbons.test, a self-signed certificate, no port published), three
# accounts made with ejabberdctl, and tests/xmpp-client.py in a Python
# container sharing the server's network namespace. ann holds three
# sessions with carbons on; each case counts what each of them received:
#
#   1. an announcement (announce/online, a chat message from admin, on a
#      server with mod_announce added for the test) reaches
#      each session once, as itself -- no <received/> carbon of the copies
#      the other sessions got (2026-10-05: three on each, and a hibernated
#      session pushed every one);
#   2. a contact's message to ann's bare JID: once per session, no carbon;
#   3. ann to her own bare JID from a fourth resource: once per session, no
#      <sent/> carbon (the fork's first rule, 2026-09-28);
#   4. ann to bob from a fourth resource: each of the three gets it once, as
#      a <sent/> carbon -- carbons still work.
#
# Exit status 0 when every case holds. KEEP=1 leaves the container and the
# client's output behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
DOMAIN=carbons.test
NAME=anotherim-server-carbons-test-$$
state=$root/state/$DOMAIN
out=$(mktemp -d)
fail=0

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then
        echo "kept: container $NAME, output in $out"
    else
        "$ENGINE" rm -f "$NAME" >/dev/null 2>&1 || true
        rm -rf "$out"
    fi
}
trap cleanup EXIT

check() {   # check DESCRIPTION COMMAND...
    if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}

"$root/ejabberd/render.sh" "$DOMAIN" 1 infinity 127.0.0.1 >/dev/null
# Announcements need mod_announce, which the template does not load (the
# deployment does not run it); this throwaway server does, admin-only, to
# send the case's announcement.
printf '  mod_announce:\n    access: announce\n' >> "$state/ejabberd.yml"
grep -q '^modules:' "$state/ejabberd.yml" && [ "$(awk '/^[a-z_]+:/{k=$1} END{print k}' "$state/ejabberd.yml")" = modules: ] || {
    echo "carbons.sh: modules: is not the rendered file's last section; mod_announce cannot be appended there" >&2; exit 1; }
if [ ! -f "$state/certs/server.pem" ]; then
    make -C "$root" --no-print-directory certs-selfsigned DOMAIN=$DOMAIN >/dev/null
fi
"$ENGINE" run -d --name "$NAME" --env-file "$state/ejabberd.env" \
    -v "$state/ejabberd.yml:/opt/ejabberd/conf/ejabberd.yml:ro,Z" \
    -v "$state/certs/server.pem:/opt/ejabberd/conf/server.pem:ro,Z" \
    "$IMAGE" >/dev/null
for _ in $(seq 60); do
    "$ENGINE" exec "$NAME" ejabberdctl status >/dev/null 2>&1 && break
    sleep 1
done
"$ENGINE" exec "$NAME" ejabberdctl status >/dev/null || { echo "the server did not start"; "$ENGINE" logs "$NAME" | tail -20; exit 1; }
for u in admin ann bob; do
    "$ENGINE" exec "$NAME" ejabberdctl register "$u" "$DOMAIN" "secret-$u" >/dev/null
done

client() {
    "$ENGINE" run --rm --network "container:$NAME" -v "$here/xmpp-client.py:/c.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /c.py "$@"
}

# ann's three sessions, listening for the length of the four cases.
client recv localhost 5223 "ann@$DOMAIN" secret-ann r1,r2,r3 40 > "$out/recv.txt" 2>&1 &
recv_pid=$!
for _ in $(seq 60); do grep -q '^ready' "$out/recv.txt" 2>/dev/null && break; sleep 1; done
grep -q '^ready' "$out/recv.txt" || { echo "ann's sessions did not come up:"; cat "$out/recv.txt"; exit 1; }
sleep 2

stamp=$(date +%s)
client send localhost 5223 "admin@$DOMAIN" secret-admin console "$DOMAIN/announce/online" chat "announce $stamp" >/dev/null
client send localhost 5223 "bob@$DOMAIN" secret-bob phone "ann@$DOMAIN" chat "from bob $stamp" >/dev/null
client send localhost 5223 "ann@$DOMAIN" secret-ann r4 "ann@$DOMAIN" chat "to myself $stamp" >/dev/null
client send localhost 5223 "ann@$DOMAIN" secret-ann r4 "bob@$DOMAIN" chat "to bob $stamp" >/dev/null
wait "$recv_pid" || true

# How many lines session $1 got whose body is $2 and whose kind is $3.
count() { grep -c -- "^$1 $3 .* body=$2\$" "$out/recv.txt" || true; }
total() { grep -c -- "^$1 .* body=$2\$" "$out/recv.txt" || true; }
for r in r1 r2 r3; do
    check "$r: the announcement once, as itself ($(total $r "announce $stamp") in all)" \
        [ "$(total $r "announce $stamp")" = 1 -a "$(count $r "announce $stamp" direct)" = 1 ]
    check "$r: bob's message once, as itself ($(total $r "from bob $stamp") in all)" \
        [ "$(total $r "from bob $stamp")" = 1 -a "$(count $r "from bob $stamp" direct)" = 1 ]
    check "$r: ann's message to herself once, as itself ($(total $r "to myself $stamp") in all)" \
        [ "$(total $r "to myself $stamp")" = 1 -a "$(count $r "to myself $stamp" direct)" = 1 ]
    check "$r: ann's message to bob once, as a <sent/> carbon ($(total $r "to bob $stamp") in all)" \
        [ "$(total $r "to bob $stamp")" = 1 -a "$(count $r "to bob $stamp" sent)" = 1 ]
done
if [ "$fail" != 0 ]; then
    echo "--- what ann's sessions received:"; grep -v '^ready' "$out/recv.txt"
fi
exit "$fail"
