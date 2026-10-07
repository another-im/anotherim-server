#!/bin/sh
# certbot's service (compose.certbot.yaml): a certificate for DOMAIN and
# conference.DOMAIN over HTTP-01, then a renewal attempt twice a day.
# /etc/letsencrypt is state/<domain>/certs, which ejabberd reads too; after
# each new certificate it is handed to ejabberd's uid and ejabberd reloads
# through its API on the shared loopback.
set -eu
hook='chown -R 9000:9000 /etc/letsencrypt/live /etc/letsencrypt/archive &&
      wget -q -O /dev/null --header "Content-Type: application/json" --post-data "{}" http://127.0.0.1:5280/api/reload_config'
set -- --non-interactive --deploy-hook "$hook"
if [ -n "${ACME_SERVER:-}" ]; then set -- "$@" --server "$ACME_SERVER" --no-verify-ssl; fi

# ejabberd's API first: the hook needs it
until wget -q -O /dev/null --header "Content-Type: application/json" --post-data "{}" http://127.0.0.1:5280/api/status; do sleep 2; done

if [ -n "${CERTBOT_EMAIL:-}" ]; then email="--email $CERTBOT_EMAIL"; else email=--register-unsafely-without-email; fi
# shellcheck disable=SC2086
certbot certonly "$@" --standalone --agree-tos $email --keep-until-expiring \
    --cert-name "$DOMAIN" -d "$DOMAIN" -d "conference.$DOMAIN"
while :; do
    sleep 43200
    certbot renew "$@" || true
done
