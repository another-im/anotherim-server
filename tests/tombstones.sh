#!/usr/bin/env bash
# Deleted usernames end to end (mod_tombstones): the image with its own
# configuration and the environment `make env` writes, real clients
# registering in band behind the proof of work as the apps do.
#
#   tests/tombstones.sh [IMAGE]    `make test-tombstones`; IMAGE defaults to the Makefile's
#
# Checked: ann registers in band, removes her account (XEP-0077 <remove/>)
# and may not register the name again: a conflict saying it was used
# before. bob, registered and unregistered by ejabberdctl, may not be
# registered again in band nor by ejabberdctl register. carol, removed,
# may not come back through an invitation either (XEP-0401/0445), and the
# invitation still serves dave. ejabberdctl list_tombstones lists the
# three; remove_tombstone frees bob, who registers again, and a second
# remove says there is none. With `expire` made a few seconds
# (reload_config), ann's name is free once they are past. Exit status 0
# when every check holds; KEEP=1 leaves the container behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
DOMAIN=tomb.test
IP=192.0.2.7
NAME=anotherim-server-tombstones-test-$$
state=$root/state/$DOMAIN
fail=0
used="This username was used before and cannot be registered again"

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
has() {     # has LINE: the last output holds it
    grep -qxF "$1" <<<"$out"
}
client() {
    out=$("$ENGINE" run --rm --network "container:$NAME" -v "$here/xmpp-client.py:/c.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /c.py "$@" 2>&1 || true)
    echo "$out" | sed 's/^/      /'
}
reg() {     # reg USER [TOKEN]: in band
    client register localhost 5223 "$DOMAIN" "$1" "secret-$1" ${2:+"$2"}
}
ctl() {
    "$ENGINE" exec "$NAME" ejabberdctl "$@" 2>&1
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
"$ENGINE" exec "$NAME" ejabberdctl status >/dev/null 2>&1 || { echo "the server did not start"; "$ENGINE" logs "$NAME" | tail -20; exit 1; }

reg ann
check "ann registers in band, behind the proof of work" has "register ann: result"
client unregister localhost 5223 "ann@$DOMAIN" secret-ann
check "she removes her account (XEP-0077)" has "remove: result"
reg ann
check "her name may not be registered again: a conflict saying why" has "register ann: error conflict $used"

ctl register bob "$DOMAIN" secret-bob >/dev/null
ctl unregister bob "$DOMAIN" >/dev/null
reg bob
check "bob, unregistered by ejabberdctl, may not be registered in band" has "register bob: error conflict $used"
out=$(ctl register bob "$DOMAIN" secret-bob || true)
echo "$out" | sed 's/^/      /'
check "nor by ejabberdctl register" grep -q "Can't register user bob@$DOMAIN .*Not allowed" <<<"$out"

reg carol
client unregister localhost 5223 "carol@$DOMAIN" secret-carol
out=$(ctl generate_invite "$DOMAIN")
token=$(sed -n 's/.*preauth=\([A-Za-z0-9_-]*\).*/\1/p' <<<"$out" | head -1)
check "an invitation is made" [ -n "$token" ]
reg carol "$token"
check "carol, removed, may not come back by an invitation" has "register carol: error conflict $used"
reg dave "$token"
check "the invitation still serves dave" has "register dave: result"

out=$(ctl list_tombstones "$DOMAIN")
echo "$out" | sed 's/^/      /'
check "list_tombstones lists ann, bob and carol with the time" \
    [ "$(cut -f1 <<<"$out" | tr '\n' ,)" = "ann,bob,carol," ]
check "each with when it was deleted" [ "$(grep -cE $'\t''20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' <<<"$out")" = 3 ]
out=$(ctl remove_tombstone bob "$DOMAIN" || true)
check "remove_tombstone frees bob" [ "$out" = "Tombstone of bob@$DOMAIN removed" ]
reg bob
check "who registers again" has "register bob: result"
out=$(ctl remove_tombstone bob "$DOMAIN" || true)
check "a second remove: none" [ "$out" = "Error: not_found: No tombstone for bob@$DOMAIN" ]

"$ENGINE" exec "$NAME" sed -i -e 's/^  mod_tombstones: {}$/  mod_tombstones:\n    expire: 3/' -e 's/^  mod_tombstones:$/  mod_tombstones:\n    expire: 3/' /opt/ejabberd/conf/ejabberd.yml
ctl reload_config >/dev/null
sleep 4
reg ann
check "with expire, ann's name is free once it is past" has "register ann: result"
out=$(ctl list_tombstones "$DOMAIN")
check "and the expired ones are not listed" [ -z "$out" ]
check "no module error in the log" sh -c "! $ENGINE logs $NAME 2>&1 | grep -E 'mod_tombstones.*(error|crash)|Tombstone.*not kept|tombstones cannot'"
exit "$fail"
