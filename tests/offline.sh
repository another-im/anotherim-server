#!/usr/bin/env bash
# Offline delivery past mod_offline's limit (another-im/anotherim-server#3):
# the image with its own configuration and the environment `make env`
# writes, real clients over SASL2.
#
#   tests/offline.sh [IMAGE]     `make test-offline`; IMAGE defaults to the Makefile's
#
# ann sends bob, who has never logged in, more chat messages than
# max_user_offline_messages lets anyone keep offline (100). Every one is
# archived (mod_mam default always), so none may come back to ann as
# resource-constraint "offline message queue is full": the spool keeps
# archived messages as a count only (mod_offline use_mam_for_storage). bob
# signs in with Bind 2, which empties the spool, and finds all of them in
# his archive. About half a minute. Exit
# status 0 when every check holds; KEEP=1 leaves the container behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
DOMAIN=offline.test
IP=192.0.2.7
NAME=anotherim-server-offline-test-$$
state=$root/state/$DOMAIN
COUNT=110
fail=0

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: container $NAME"; else
        "$ENGINE" rm -f "$NAME" >/dev/null 2>&1 || true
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
"$ENGINE" run -d --name "$NAME" --env-file "$state/settings.env" --env-file "$state/secrets.env" \
    -v "$state/certs:/opt/ejabberd/conf/certs:ro,z" "$IMAGE" >/dev/null
for _ in $(seq 60); do
    "$ENGINE" exec "$NAME" ejabberdctl status >/dev/null 2>&1 && break
    sleep 1
done
"$ENGINE" exec "$NAME" ejabberdctl status >/dev/null 2>&1 || {
    echo "the server did not start"; "$ENGINE" logs "$NAME" | tail -20; exit 1; }
"$ENGINE" exec "$NAME" ejabberdctl register ann "$DOMAIN" secret-ann >/dev/null
"$ENGINE" exec "$NAME" ejabberdctl register bob "$DOMAIN" secret-bob >/dev/null

client() {
    "$ENGINE" run --rm --network "container:$NAME" -v "$here/xmpp-client.py:/c.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /c.py "$@"
}

out=$(client bounces localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" $COUNT 5 2>&1 || true)
echo "$out" | grep -v '^bounce b' | sed 's/^/      /'
{ grep '^bounce b' <<<"$out" || true; } | head -3 | sed 's/^/      /'
check "none of ann's $COUNT messages to offline bob comes back" grep -qx "bounces: 0" <<<"$out"
held=$("$ENGINE" exec "$NAME" ejabberdctl get_offline_count bob "$DOMAIN" 2>/dev/null || echo "?")
echo "      offline count: $held"
check "the server counts all $COUNT as waiting for him" [ "$held" = "$COUNT" ]

out=$(client recv localhost 5223 "bob@$DOMAIN" secret-bob 5 2>&1 || true)
archived=$("$ENGINE" exec "$NAME" ejabberdctl get_mam_count bob "$DOMAIN" 2>/dev/null || echo "?")
echo "      bob's archive: $archived"
check "bob's archive holds all $COUNT" [ "$archived" = "$COUNT" ]
held=$("$ENGINE" exec "$NAME" ejabberdctl get_offline_count bob "$DOMAIN" 2>/dev/null || echo "?")
check "his Bind 2 login empties the spool" [ "$held" = 0 ]

[ "$fail" = 0 ] && echo "all checks passed" || echo "some checks FAILED"
exit $fail
