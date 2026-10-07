#!/usr/bin/env bash
# Login end to end: the image with its own configuration and the
# environment `make env` writes, a real client over SASL2.
#
#   tests/login.sh [IMAGE]       `make test-login`; IMAGE defaults to the Makefile's
#
# Checked: a password login gets a FAST token and the token logs in; a
# session that logged in with the token may not change the password, one
# that logged in with the password may; after the change only the new
# password works, and the token no more. And that the configuration's @DOMAIN@ keyword reached the
# services: the MUC and upload hosts in disco, the STUN/TURN hosts, the
# admin's commands; and that the component telegram.<domain>, the Telegram
# gateway, is granted its XEP-0356 privileges and no other component is. Exit status 0 when every check holds; KEEP=1 leaves the
# container behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
DOMAIN=login.test
NAME=anotherim-server-login-test-$$
state=$root/state/$DOMAIN
fail=0

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: container $NAME"; else "$ENGINE" rm -f "$NAME" >/dev/null 2>&1 || true; fi
}
trap cleanup EXIT

check() {   # check DESCRIPTION COMMAND...
    if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}
has() {     # has LINE: the client's output holds it
    grep -qxF "$1" <<<"$out"
}

make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=127.0.0.1 \
    POW_DIFFICULTY=1 REGISTRATION_TIMEOUT=infinity >/dev/null
if [ ! -f "$state/certs/server.pem" ]; then
    make -C "$root" --no-print-directory certs-selfsigned DOMAIN=$DOMAIN >/dev/null
fi
"$ENGINE" run -d --name "$NAME" --env-file "$state/settings.env" --env-file "$state/secrets.env" \
    -v "$state/certs:/opt/ejabberd/conf/certs:ro,z" "$IMAGE" >/dev/null
for _ in $(seq 60); do
    "$ENGINE" exec "$NAME" ejabberdctl status >/dev/null 2>&1 && break
    sleep 1
done
"$ENGINE" exec "$NAME" ejabberdctl status >/dev/null || { echo "the server did not start"; "$ENGINE" logs "$NAME" | tail -20; exit 1; }
"$ENGINE" exec "$NAME" ejabberdctl register ann "$DOMAIN" secret-ann >/dev/null
"$ENGINE" exec "$NAME" ejabberdctl register admin "$DOMAIN" secret-admin >/dev/null

client() {
    "$ENGINE" run --rm --network "container:$NAME" -v "$here/xmpp-client.py:/c.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /c.py "$@"
}

out=$(client login localhost 5223 "ann@$DOMAIN" secret-ann new-secret-ann 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "a password login gets a FAST token" has "token: given"
check "the token logs in" has "token login: bound"
check "the token's session may not change the password" has "password change from the token's session: error not-allowed"
check "a password session may" has "password change from a password session: result"
check "the old password is refused" has "the old password: refused not-authorized"
check "the new password works" has "the new password: accepted"
check "the change ends the token too" has "the token after the change: refused not-authorized"

out=$(client services localhost 5223 "admin@$DOMAIN" secret-admin 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "disco names the MUC and upload services under the domain" \
    grep -q "^items: .*conference.$DOMAIN.* upload.$DOMAIN" <<<"$out"
check "the STUN/TURN services are the domain's, once" has "stun/turn hosts: $DOMAIN"
admin=$(sed -n 's/^commands: //p' <<<"$out")
ann=$(client services localhost 5223 "ann@$DOMAIN" new-secret-ann 2>&1 | sed -n 's/^commands: //p')
check "admin@$DOMAIN is the admin ($admin commands, ann $ann)" [ "${admin:-0}" -gt "${ann:-0}" ]

secret=$(sed -n 's/^EJABBERD_MACRO_COMPONENT_SECRET=//p' "$state/secrets.env")
out=$(client component 127.0.0.1 5347 "telegram.$DOMAIN" "$secret" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "telegram.$DOMAIN gets the gateway's privileges" \
    [ "$(grep '^privilege ' <<<"$out" | sort | tr '\n' ' ')" = "privilege message: outgoing privilege presence: roster privilege roster: both " ]
out=$(client component 127.0.0.1 5347 "push.$DOMAIN" "$secret" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "another component gets none" has "privilege: none"
exit "$fail"
