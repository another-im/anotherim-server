#!/usr/bin/env bash
# The compose deployment with TLS_CERTS=acme, end to end, against a test ACME
# server, step-ca, instead of Let's Encrypt (tests/compose.test.yaml):
#
#   tests/acme.sh      `make test-acme`; IMAGE and APUSHD_IMAGE are the images to run
#
# make env with TLS_CERTS=acme, then make up on an empty database volume.
# Checked: make up has ejabberd ask for the certificate, which step-ca
# issues after HTTP-01 on ejabberd's own listener; ejabberd serves it on
# 5223 for the domain and conference without a restart; a second make up
# asks for nothing; apushd is connected; and ejabberd renews by itself:
# step-ca's certificates here last a week and a minute, so a minute later
# ejabberd serves a new one, with no command and no restart. Then
# WITH_MUX=yes from nothing: conference.<domain> is MUX's name then, which
# ejabberd serves once MUX has connected, and make up asks until it has it.
# With DELTAGRAM_IMAGE and MAILHOST_IMAGE given, last, the mail side: the mail
# server presents ejabberd's certificate on 993.
# MUX_IMAGE is the group rooms' image. Exit status 0
# when every check holds; KEEP=1 leaves the project running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false   # podman compose's banner on stderr
STEP_IMAGE=$(sed -n 's/^ *image: \(docker.io\/smallstep\/step-ca@.*\)/\1/p' "$here/compose.test.yaml")
MUX_IMAGE=${MUX_IMAGE:-dev.another.im/another-im/mux:0.4-rc5}
DOMAIN=acme.test
state=$root/state/$DOMAIN
project anotherim-acme-test
project_free
cd "$root"

export COMPOSE_FILE=compose.yaml:compose/ejabberd.yaml:compose/postgres.yaml:compose/acme.yaml:tests/compose.test.yaml
export STEP_VOLUME=$COMPOSE_PROJECT_NAME-step STEP_ROOT=$state/step-root.crt
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then
        echo "kept: COMPOSE_FILE=$COMPOSE_FILE STEP_VOLUME=$STEP_VOLUME STEP_ROOT=$STEP_ROOT $COMPOSE --env-file $state/compose.env down -v"
    else
        compose down -v >/dev/null 2>&1 || true
        "$ENGINE" volume rm -f "$STEP_VOLUME" >/dev/null 2>&1 || true
    fi
}
on_exit cleanup

[ ! -d "$state" ] || as_root rm -rf "$state"     # an earlier run's: its MUX=1 would be kept
make --no-print-directory -s env DOMAIN=$DOMAIN IP=127.0.0.1 TLS_CERTS=acme REGISTRATION_VIA=invite,captcha CAPTCHA_DIFFICULTY=1 PUSH_SERVICE=apushd \
    IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" TLS_ACME_URL=https://localhost:9000/acme/acme/directory >/dev/null 2>&1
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

matches() { # matches PATTERN TEXT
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
check "make up asks for the certificate" matches "^make up: asking Let's Encrypt for $DOMAIN and conference.$DOMAIN" "$out"
listed=$(compose exec -T ejabberd ejabberdctl list_certificates 2>/dev/null || true)
echo "$listed" | sed 's/^/      /'
check "ejabberd holds it for the domain and conference" \
    eval 'matches "^$DOMAIN[[:space:]]" "$listed" && matches "^conference.$DOMAIN[[:space:]]" "$listed"'
s=$(served || true)
echo "      served: ${s:-nothing valid}"
check "ejabberd serves it for both names, without a restart" [ -n "$s" ]
out=$(make --no-print-directory up DOMAIN=$DOMAIN 2>&1) || true
check "a second make up asks for nothing" eval '! matches "^make up: asking" "$out"'
for _ in $(seq 30); do
    compose logs apushd 2>&1 | grep 'msg=connected' >/dev/null && break
    sleep 1
done
check "apushd is connected" eval 'compose logs apushd 2>&1 | grep "msg=connected" >/dev/null'

# a week before the end ejabberd renews: here a minute after issuance
s2=
for _ in $(seq 40); do
    s2=$(served || true)
    [ -n "$s2" ] && [ "$s2" != "$s" ] && break
    sleep 3
done
echo "      served: ${s2:-nothing valid}"
check "ejabberd renews by itself and serves the new one" [ -n "$s2" -a "$s2" != "$s" ]

# from nothing with WITH_MUX=yes: MUX is not connected yet when ejabberd is asked, and has no certificate to start with
compose down -v >/dev/null 2>&1
rm -f "$state/compose.env" "$state/settings.env"
make --no-print-directory -s env DOMAIN=$DOMAIN IP=127.0.0.1 TLS_CERTS=acme REGISTRATION_VIA=invite,captcha CAPTCHA_DIFFICULTY=1 WITH_MUX=yes MUX_IMAGE="$MUX_IMAGE" \
    IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" TLS_ACME_URL=https://localhost:9000/acme/acme/directory >/dev/null 2>&1
COMPOSE_FILE=$COMPOSE_FILE:compose/mux.yaml:compose/mux-acme.yaml:$(tests/noports.sh "$state")
out=$(make --no-print-directory up DOMAIN=$DOMAIN 2>&1) || { echo "      make up ended with an error"; tail -5 <<<"$out"; }
grep '^make up' <<<"$out" | sed 's/^/      /' || true
check "a new deployment with WITH_MUX=yes: make up asks for conference.$DOMAIN" \
    matches "^make up: asking Let's Encrypt for $DOMAIN and conference.$DOMAIN" "$out"
check "ejabberd holds one for it" matches "^conference.$DOMAIN[[:space:]]" "$(compose exec -T ejabberd ejabberdctl list_certificates 2>/dev/null || true)"
s=$(served || true)
check "and serves it for both names" [ -n "$s" ]

# WITH_MAIL=1: ejabberd's certificate, from its volume to the mail server
if [ -n "${DELTAGRAM_IMAGE:-}" ] && [ -n "${MAILHOST_IMAGE:-}" ]; then
    make --no-print-directory -s env DOMAIN=$DOMAIN IP=127.0.0.1 IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" WITH_MAIL=1 MAIL_ADMIN=ann ENABLE_MAIL_FOR_STRANGERS=1 \
        DELTAGRAM_IMAGE="$DELTAGRAM_IMAGE" MAILHOST_IMAGE="$MAILHOST_IMAGE" >/dev/null 2>&1
    export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):tests/compose.test.yaml:$(tests/noports.sh "$state")
    make --no-print-directory up DOMAIN=$DOMAIN >/dev/null 2>&1 || true
    mailcert() {
        "$ENGINE" run --rm --network "container:$(compose ps -q mailhost)" -v "$STEP_ROOT:/root.crt:ro,z" "$PYTHON_IMAGE" python3 -c "
import socket, ssl
ctx = ssl.create_default_context(cafile='/root.crt')
ctx.wrap_socket(socket.create_connection(('127.0.0.1', 993)), server_hostname='$DOMAIN').close()" 2>/dev/null
    }
    check "with WITH_MAIL=1 the mail server presents it on 993, with nobody touching anything" wait_for 120 mailcert
fi
if [ "$fail" != 0 ]; then
    compose logs --tail 40 ejabberd step-ca 2>&1 | tail -60
fi
exit "$fail"
