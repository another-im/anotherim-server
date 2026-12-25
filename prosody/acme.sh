#!/bin/sh
# CERTS=acme with SERVER=prosody (compose.prosody-acme.yaml): a Let's Encrypt
# certificate for ACME_NAMES (settings.env: the domain, conference.<domain>,
# push. with PUSH_SERVICE=apushd-public, mux. with MUX=1) from ACME_URL, by lego over
# HTTP-01 on 8080, the host's port 80. It is kept with the account key in
# the volume acme and written, with its chain and key, to server.pem there,
# where Prosody (entrypoint.sh) and tls-sync.sh read it. Renewed 30 days
# before it ends, looked at twice a day; asked for anew when the names
# change. What fails is tried again in 20 minutes (Let's Encrypt allows five
# failures an hour).
set -u
: "${ACME_NAMES:?}" "${ACME_URL:?}"
cd /acme || exit 1
first=${ACME_NAMES%% *}
lego() {
    set -- --accept-tos --server "$ACME_URL" --email "admin@$first" --path /acme/lego --key-type ec256 \
        --http --http.port :8080 --pem $(printf -- '--domains %s ' $ACME_NAMES) "$@"
    command lego "$@"
}
trap 'exit 0' TERM INT
while :; do
    if [ "$(cat names 2>/dev/null)" = "$ACME_NAMES" ]; then
        lego renew --days "${ACME_RENEW_DAYS:-30}" --no-random-sleep
    else
        lego run && echo "$ACME_NAMES" > names
    fi && pause=43200 || pause=1200
    pem=lego/certificates/$first.pem
    if [ -s "$pem" ] && ! cmp -s "$pem" server.pem; then
        (umask 077; cat "$pem" > server.tmp) && mv server.tmp server.pem
        echo "acme: a new certificate for $ACME_NAMES"
    fi
    sleep "${ACME_EVERY:-$pause}" & wait $!
done
