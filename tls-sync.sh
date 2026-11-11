#!/bin/sh
# The server's certificate for the Telegram gateway's own HTTPS listener
# (compose.tackygram.yaml's service tackygram-tls, as root in a container of
# the server's image). ejabberd keeps the certificate where only its own uid
# reads it: with CERTS=acme in the database volume (acme/live/<hash>, 0600,
# its chain and key in one file, renewed in place), with CERTS=files in
# state/<domain>/certs (PEM files, chain and key in one). The gateway runs
# as 65534, so this splits the newest such file into /tls/cert.pem (0444)
# and /tls/key.pem (0400), both owned by 65534, in a volume only the gateway
# mounts (read-only), replacing them only when they changed; the gateway
# re-reads them on change. Every TLS_SYNC_EVERY seconds (3600), or once
# with the argument `once`.
#
#   /database   the database volume, read-only (its acme/live)
#   /certs      state/<domain>/certs, read-only
#   /tls        the volume tackygram-tls
set -eu
owner=${TLS_OWNER:-65534:65534}

newest() {  # the newest file holding a certificate and a private key
    # shellcheck disable=SC2012
    ls -t /database/acme/live/* /certs/*.pem 2>/dev/null | while read -r f; do
        if grep -q -- '-----BEGIN CERTIFICATE-----' "$f" && grep -q -- 'PRIVATE KEY-----' "$f"; then
            echo "$f"
            break
        fi
    done
}

sync_once() {
    src=$(newest)
    if [ -z "$src" ]; then
        echo "tls-sync: no certificate with its key yet" >&2
        return 0
    fi
    umask 077
    awk '/-----BEGIN CERTIFICATE-----/ {p = 1} p {print} /-----END CERTIFICATE-----/ {p = 0}' "$src" > /tls/cert.tmp
    awk '/-----BEGIN [A-Z ]*PRIVATE KEY-----/ {p = 1} p {print} /-----END [A-Z ]*PRIVATE KEY-----/ {exit}' "$src" > /tls/key.tmp
    if [ -f /tls/cert.pem ] && [ -f /tls/key.pem ] &&
        [ "$(cat /tls/cert.tmp)" = "$(cat /tls/cert.pem)" ] && [ "$(cat /tls/key.tmp)" = "$(cat /tls/key.pem)" ]; then
        rm -f /tls/cert.tmp /tls/key.tmp
        return 0
    fi
    chown "$owner" /tls/cert.tmp /tls/key.tmp
    chmod 0444 /tls/cert.tmp
    chmod 0400 /tls/key.tmp
    mv /tls/key.tmp /tls/key.pem
    mv /tls/cert.tmp /tls/cert.pem
    echo "tls-sync: the gateway's certificate from $src" >&2
}

if [ "${1:-}" = once ]; then
    sync_once
    exit 0
fi
while :; do
    sync_once
    sleep "${TLS_SYNC_EVERY:-3600}"
done
