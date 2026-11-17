#!/usr/bin/env bash
# The compose deployment with CERTS=acme, end to end, against a test ACME
# server, step-ca, instead of Let's Encrypt (tests/compose.test.yaml):
#
#   tests/acme.sh      `make test-acme`; IMAGE and APUSHD_IMAGE are the images to run
#
# make env with CERTS=acme, then make up on an empty database volume.
# Checked: make up has ejabberd ask for the certificate, which step-ca
# issues after HTTP-01 on ejabberd's own listener; ejabberd serves it on
# 5223 for the domain and conference without a restart; a second make up
# asks for nothing; apushd is connected; and ejabberd renews by itself:
# step-ca's certificates here last a week and a minute, so a minute later
# ejabberd serves a new one, with no command and no restart. Then
# PUBLIC_PUSH=1 at make env: make up asks again, for push.<domain> too, and
# ejabberd serves that name (other servers reach apushd there). Exit status 0
# when every check holds; KEEP=1 leaves the project running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false   # podman compose's banner on stderr
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
STEP_IMAGE=$(sed -n 's/^ *image: \(docker.io\/smallstep\/step-ca@.*\)/\1/p' "$here/compose.test.yaml")
DOMAIN=acme.test
state=$root/state/$DOMAIN
fail=0
cd "$root"

export COMPOSE_FILE=compose.yaml:compose.acme.yaml:tests/compose.test.yaml
export STEP_VOLUME=anotherim-acme-test-step STEP_ROOT=$state/step-root.crt
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then
        echo "kept: COMPOSE_FILE=$COMPOSE_FILE STEP_VOLUME=$STEP_VOLUME STEP_ROOT=$STEP_ROOT $COMPOSE --env-file $state/compose.env down -v"
    else
        compose down -v >/dev/null 2>&1 || true
        "$ENGINE" volume rm -f "$STEP_VOLUME" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT
# A run killed (a timeout, a closed terminal) runs no EXIT trap of its own:
# leave through exit so it does, and the containers go.
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

make --no-print-directory -s env DOMAIN=$DOMAIN IP=127.0.0.1 CERTS=acme POW_DIFFICULTY=1 PUBLIC_PUSH=0 \
    IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" ACME_URL=https://localhost:9000/acme/acme/directory >/dev/null 2>&1
[ -f "$STEP_ROOT" ] && compose down -v >/dev/null 2>&1 || true
"$ENGINE" volume rm -f "$STEP_VOLUME" >/dev/null 2>&1 || true
# A new CA with an ACME provisioner issuing for a week and a minute; its
# root is ejabberd's CA bundle and the one the checks verify against.
"$ENGINE" volume create "$STEP_VOLUME" >/dev/null
"$ENGINE" run --rm -v "$STEP_VOLUME:/home/step" -e DOCKER_STEPCA_INIT_NAME=acme-test \
    -e DOCKER_STEPCA_INIT_DNS_NAMES=localhost -e DOCKER_STEPCA_INIT_ACME=true "$STEP_IMAGE" \
    step ca provisioner update acme --x509-default-dur 168h1m --x509-max-dur 168h1m \
    --ca-config /home/step/config/ca.json >/dev/null 2>&1
"$ENGINE" run --rm -v "$STEP_VOLUME:/home/step" --entrypoint cat "$STEP_IMAGE" \
    /home/step/certs/root_ca.crt > "$STEP_ROOT"

check() {   # check DESCRIPTION COMMAND...
    if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}
has() {     # has PATTERN TEXT
    grep -q "$1" <<<"$2"
}

# The SHA-256 of the certificate ejabberd serves on 5223 when it is valid
# for both names under step-ca's root; nothing otherwise.
served() {
    "$ENGINE" run --rm --network "container:$(compose ps -q ejabberd)" \
        -v "$STEP_ROOT:/root.crt:ro,z" "$PYTHON_IMAGE" python3 -c "
import hashlib, socket, ssl
seen = set()
for name in ('$DOMAIN', 'conference.$DOMAIN'):
    ctx = ssl.create_default_context(cafile='/root.crt')
    with ctx.wrap_socket(socket.create_connection(('127.0.0.1', 5223)), server_hostname=name) as s:
        seen.add(hashlib.sha256(s.getpeercert(binary_form=True)).hexdigest())
assert len(seen) == 1
print(seen.pop())" 2>/dev/null
}

out=$(make --no-print-directory up DOMAIN=$DOMAIN 2>&1) || true
grep '^make up' <<<"$out" | sed 's/^/      /' || true
check "make up asks for the certificate" has "^make up: asking Let's Encrypt for $DOMAIN and conference.$DOMAIN" "$out"
listed=$(compose exec -T ejabberd ejabberdctl list_certificates 2>/dev/null || true)
echo "$listed" | sed 's/^/      /'
check "ejabberd holds it for the domain and conference" \
    eval 'has "^$DOMAIN[[:space:]]" "$listed" && has "^conference.$DOMAIN[[:space:]]" "$listed"'
s=$(served || true)
echo "      served: ${s:-nothing valid}"
check "ejabberd serves it for both names, without a restart" [ -n "$s" ]
out=$(make --no-print-directory up DOMAIN=$DOMAIN 2>&1) || true
check "a second make up asks for nothing" eval '! has "^make up: asking" "$out"'
for _ in $(seq 30); do
    compose logs apushd 2>&1 | grep -q 'msg=connected' && break
    sleep 1
done
check "apushd is connected" eval 'compose logs apushd 2>&1 | grep -q "msg=connected"'

# a week before the end ejabberd renews: here a minute after issuance
s2=
for _ in $(seq 40); do
    s2=$(served || true)
    [ -n "$s2" ] && [ "$s2" != "$s" ] && break
    sleep 3
done
echo "      served: ${s2:-nothing valid}"
check "ejabberd renews by itself and serves the new one" [ -n "$s2" -a "$s2" != "$s" ]

# PUBLIC_PUSH=1 newly given: push.<domain> is asked for and served
make --no-print-directory -s env DOMAIN=$DOMAIN IP=127.0.0.1 CERTS=acme POW_DIFFICULTY=1 PUBLIC_PUSH=1 \
    IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" ACME_URL=https://localhost:9000/acme/acme/directory >/dev/null 2>&1
out=$(make --no-print-directory up DOMAIN=$DOMAIN 2>&1) || true
grep '^make up' <<<"$out" | sed 's/^/      /' || true
check "with PUBLIC_PUSH=1 make up asks again, push.$DOMAIN too" \
    has "^make up: asking Let's Encrypt for $DOMAIN, conference.$DOMAIN and push.$DOMAIN" "$out"
listed=$(compose exec -T ejabberd ejabberdctl list_certificates 2>/dev/null || true)
check "ejabberd holds one for push.$DOMAIN" has "^push.$DOMAIN[[:space:]]" "$listed"
check "and serves it for that name" "$ENGINE" run --rm --network "container:$(compose ps -q ejabberd)" \
    -v "$STEP_ROOT:/root.crt:ro,z" "$PYTHON_IMAGE" python3 -c "
import socket, ssl
ctx = ssl.create_default_context(cafile='/root.crt')
ctx.wrap_socket(socket.create_connection(('127.0.0.1', 5223)), server_hostname='push.$DOMAIN').close()"
out=$(make --no-print-directory up DOMAIN=$DOMAIN 2>&1) || true
check "and a make up after it asks for nothing" eval '! has "^make up: asking" "$out"'
if [ "$fail" != 0 ]; then
    compose logs --tail 40 ejabberd step-ca 2>&1 | tail -60
fi
exit "$fail"
