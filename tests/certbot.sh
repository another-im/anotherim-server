#!/usr/bin/env bash
# The compose deployment with certbot, end to end, against Pebble instead of
# Let's Encrypt (tests/compose.test.yaml):
#
#   tests/certbot.sh      `make test-certbot`; IMAGE and APUSHD_IMAGE are the images to run
#
# make env with CERTS=certbot, then compose up with no certificate in
# state/<domain>/certs. Checked: certbot gets one for the domain and
# conference, ejabberd serves it on 5223 without a restart, apushd is
# connected, and after a forced renewal ejabberd serves the new one. Exit
# status 0 when every check holds; KEEP=1 leaves the project running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false   # podman compose's banner on stderr
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
DOMAIN=certbot.test
state=$root/state/$DOMAIN
fail=0
cd "$root"

# certbot's files belong to ejabberd's uid in the container: removed from one
wipe() {
    [ -d "$state/certs" ] && "$ENGINE" run --rm -v "$state/certs:/x:z" --entrypoint sh \
        docker.io/certbot/certbot -c 'rm -rf /x/* /x/.[!.]*' >/dev/null 2>&1 || true
}
make --no-print-directory -s env DOMAIN=$DOMAIN IP=127.0.0.1 CERTS=certbot POW_DIFFICULTY=1 \
    IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" ACME_SERVER=https://127.0.0.1:14000/dir >/dev/null 2>&1
wipe
export COMPOSE_FILE=compose.yaml:compose.certbot.yaml:tests/compose.test.yaml
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then
        echo "kept: COMPOSE_FILE=$COMPOSE_FILE $COMPOSE --env-file $state/compose.env down -v"
    else
        compose down -v >/dev/null 2>&1 || true
        wipe
    fi
}
trap cleanup EXIT

check() {   # check DESCRIPTION COMMAND...
    if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}

# The SHA-256 of the certificate certbot holds, and of the one ejabberd serves
held() {
    compose exec -T certbot python3 -c "
from cryptography import x509; from cryptography.hazmat.primitives import hashes
c = x509.load_pem_x509_certificate(open('/etc/letsencrypt/live/$DOMAIN/cert.pem', 'rb').read())
print(c.fingerprint(hashes.SHA256()).hex(), ','.join(sorted(c.extensions.get_extension_for_class(x509.SubjectAlternativeName).value.get_values_for_type(x509.DNSName))))" 2>/dev/null
}
served() {
    "$ENGINE" run --rm --network "container:$(compose ps -q ejabberd)" "$PYTHON_IMAGE" python3 -c "
import hashlib, socket, ssl
ctx = ssl.create_default_context(); ctx.check_hostname = False; ctx.verify_mode = ssl.CERT_NONE
s = ctx.wrap_socket(socket.create_connection(('127.0.0.1', 5223)), server_hostname='$DOMAIN')
print(hashlib.sha256(s.getpeercert(binary_form=True)).hexdigest())" 2>/dev/null
}

compose up -d >/dev/null 2>&1
for _ in $(seq 90); do
    [ -n "$(held || true)" ] && break
    sleep 2
done
h=$(held || true)
echo "      certbot holds: ${h:-nothing}"
check "certbot got a certificate" [ -n "$h" ]
check "it names the domain and conference" [ "${h#* }" = "$DOMAIN,conference.$DOMAIN" ]
s=$(served || true)
check "ejabberd serves it, without a restart" [ -n "$s" -a "$s" = "${h%% *}" ]
# apushd retries until ejabberd's component port is up
for _ in $(seq 30); do
    compose logs apushd 2>&1 | grep -q 'msg=connected' && break
    sleep 1
done
check "apushd is connected" sh -c "$COMPOSE --env-file '$state/compose.env' logs apushd 2>&1 | grep -q 'msg=connected'"

compose exec -T certbot certbot renew --force-renewal --no-random-sleep-on-renew --no-verify-ssl >/dev/null 2>&1 || true
h2=$(held || true)
sleep 2
s2=$(served || true)
check "a renewal gives a new certificate" [ -n "$h2" -a "${h2%% *}" != "${h%% *}" ]
check "and ejabberd serves the new one" [ -n "$s2" -a "$s2" = "${h2%% *}" ]
if [ "$fail" != 0 ]; then
    compose logs --tail 30 certbot ejabberd 2>&1 | tail -40
fi
exit "$fail"
