#!/bin/bash
# The image's entry point, under tini: `prosody` (the default) runs the
# server, anything else is a prosodyctl command. Before Prosody starts it
# waits for a certificate and for PostgreSQL; while it runs, the
# certificates are looked at every CERT_CHECK_EVERY seconds (60) and
# Prosody told of a change (SIGHUP: a reload, no connection is dropped).
#
# /certs is state/<domain>/certs, or the volume acme.sh fills (TLS_CERTS=acme):
# PEM files, a certificate with its chain and its key in one file or in
# several, as ejabberd takes them. Prosody wants each certificate as
# NAME.crt with its key as NAME.key, so that is what is made of them in
# /run/prosody/certs.
[ "${1:-prosody}" = prosody ] || exec prosodyctl "$@"
set -u
live=/run/prosody/certs

signature() { cat /certs/*.pem 2>/dev/null | sha256sum; }

# pairs DIR: every certificate of /certs whose key is there too, in DIR;
# false when there is none
pairs() {
    local k c pub n=0
    rm -rf "$1"; mkdir -m 0700 "$1"
    for c in /certs/*.pem; do
        pub=$(openssl x509 -in "$c" -noout -pubkey 2>/dev/null) || continue
        for k in "$c" /certs/*.pem; do
            [ "$(openssl pkey -in "$k" -passin pass: -pubout 2>/dev/null)" = "$pub" ] || continue
            n=$((n + 1))
            sed -n '/^-----BEGIN CERTIFICATE-----/,/^-----END CERTIFICATE-----/p' "$c" > "$1/$n.crt"
            (umask 077; openssl pkey -in "$k" -passin pass: -out "$1/$n.key")
            break
        done
    done
    [ "$n" -gt 0 ]
}

n=0
seen=$(signature)
until pairs "$live"; do
    [ $((n % 30)) != 0 ] || echo "entrypoint: waiting for a certificate with its key in /certs/*.pem" >&2
    n=$((n + 1)); sleep 1; seen=$(signature)
done
n=0
until (: < "/dev/tcp/$SQL_HOST/$SQL_PORT") 2>/dev/null; do
    [ $((n % 30)) != 0 ] || echo "entrypoint: waiting for PostgreSQL at $SQL_HOST:$SQL_PORT" >&2
    n=$((n + 1)); sleep 1
done
[ "${SQL_SSL:-0}" != 1 ] || export PGSSLMODE=require
export PGCONNECT_TIMEOUT=${PGCONNECT_TIMEOUT:-5}    # (Prosody does nothing else while it connects: not two minutes)

REGISTRATION_OWN=$(own-networks.sh) && [ -n "$REGISTRATION_OWN" ] || REGISTRATION_OWN="0.0.0.0/0 ::/0"; export REGISTRATION_OWN    # never REGISTRATION_LAN's
rm -f /run/prosody/prosody.pid
prosody -F &
pid=$!
trap 'kill -TERM "$pid" 2>/dev/null' TERM INT
while kill -0 "$pid" 2>/dev/null; do
    sleep "${CERT_CHECK_EVERY:-60}" & nap=$!
    wait -n "$pid" "$nap"
    kill "$nap" 2>/dev/null
    now=$(signature)
    if [ "$now" != "$seen" ] && pairs "$live.new" && [ "$now" = "$(signature)" ]; then
        seen=$now
        rm -rf "$live"; mv "$live.new" "$live"
        echo "entrypoint: the certificates changed: Prosody reloads them" >&2
        kill -HUP "$pid"
    fi
done
wait "$pid"
