#!/bin/sh
# make env: everything a deployment is, in state/<domain>/ (README.md,
# "Configuration"). The Makefile runs it with DOMAIN, IP, CERTS, TACKYGRAM,
# ENGINE and the images; the other settings come from the environment
# (make passes those given on its command line). Everything is checked
# before anything is written, and a second run keeps the secrets and keys.
#
#   settings.env     ejabberd's macros (rewritten)
#   secrets.env      0600, the component and STUN secrets, made once; the
#                    upload store's key is added by hand
#   compose.env      compose's variables: the project, its files, the images (rewritten)
#   apushd/          the push daemon's, readable by all (it runs as nobody):
#     settings.json  rewritten: the component and one module per key there is
#     vapid.pem      Web Push, made once
#     apns.p8        iOS, put there by hand; needs APNS_KEY_ID, APNS_TEAM_ID, IOS_BUNDLE
#     fcm.json       FCM, copied from FCM_KEY once checked, kept when not given
#   tackygram/       0700, with TACKYGRAM=1:
#     env            0600, rewritten: the gateway's domain, the component secret,
#                    TG_API_ID, TG_API_HASH and the calls' settings
#     key            the master key, made once, 0400 owned by the container's user
#
# TG_API_ID, TG_API_HASH, TACKYGRAM_CALL_PORTS and TACKYGRAM_CALL_STUN are
# the environment's when given (empty too), else kept from tackygram/env,
# else their defaults; TACKYGRAM_CALL_IP is the environment's, else IP.
set -eu
: "${DOMAIN:?}" "${IP:?}" "${ENGINE:?}" "${IMAGE:?}" "${APUSHD_IMAGE:?}"
CERTS=${CERTS:-files} TACKYGRAM=${TACKYGRAM:-}
[ -z "$TACKYGRAM" ] || : "${TACKYGRAM_IMAGE:?}"
state=$(cd "$(dirname "$0")" && pwd)/state/$DOMAIN
die() { echo "make env: $*" >&2; exit 1; }
keep() {    # keep NAME DEFAULT: the environment's, else tackygram/env's, else DEFAULT
    printenv "$1" || { grep -q "^$1=" "$state/tackygram/env" 2>/dev/null &&
        sed -n "s/^$1=//p" "$state/tackygram/env"; } || echo "$2"
}

case $CERTS in files|acme) ;; *) die "CERTS is files or acme" ;; esac
if [ -n "${FCM_KEY:-}" ]; then
    [ -f "$FCM_KEY" ] && [ -r "$FCM_KEY" ] || die "FCM_KEY=$FCM_KEY: no such readable file"
    for want in '"type"[[:space:]]*:[[:space:]]*"service_account"' '"project_id"[[:space:]]*:' \
                '"client_email"[[:space:]]*:' '"private_key"[[:space:]]*:[[:space:]]*"-----BEGIN'; do
        grep -q "$want" "$FCM_KEY" || die "FCM_KEY=$FCM_KEY is not a Firebase service account's key" \
            "(a JSON file with \"type\": \"service_account\", project_id, client_email and private_key)"
    done
fi
if [ -f "$state/apushd/apns.p8" ]; then
    : "${APNS_KEY_ID:?apushd/apns.p8 is there: APNS_KEY_ID is needed}" "${APNS_TEAM_ID:?and APNS_TEAM_ID}" "${IOS_BUNDLE:?and IOS_BUNDLE}"
fi
if [ -n "$TACKYGRAM" ]; then
    api_id=$(keep TG_API_ID '') api_hash=$(keep TG_API_HASH '')
    call_ports=$(keep TACKYGRAM_CALL_PORTS 50000-50099)
    call_stun=$(keep TACKYGRAM_CALL_STUN "stun:$DOMAIN:3478")   # ejabberd's own
    call_ip=${TACKYGRAM_CALL_IP:-$IP}
    case $call_ports in [0-9]*-[0-9]*) ;; *) die "TACKYGRAM_CALL_PORTS is a range, min-max, not '$call_ports'" ;; esac
fi

# ejabberd
mkdir -p "$state/certs" "$state/apushd"
chmod 0755 "$state" "$state/apushd"
printf '%s\n' '# make env: this deployment (rewritten by every make env)' \
    "EJABBERD_MACRO_XMPP_DOMAIN=$DOMAIN" "EJABBERD_MACRO_TURN_IP=$IP" \
    "EJABBERD_MACRO_POW_DIFFICULTY=${POW_DIFFICULTY:-6}" \
    "EJABBERD_MACRO_REGISTRATION_TIMEOUT=${REGISTRATION_TIMEOUT:-600}" \
    "EJABBERD_MACRO_UPLOAD_URL=${UPLOAD_URL:-https://upload.$DOMAIN/files/}" \
    "EJABBERD_MACRO_ACME_URL=${ACME_URL:-https://acme-v02.api.letsencrypt.org/directory}" > "$state/settings.env"
[ -f "$state/secrets.env" ] || (umask 077; for m in COMPONENT_SECRET STUN_SECRET; do
    echo "EJABBERD_MACRO_$m=$(head -c 48 /dev/urandom | base64 | tr -d '/+=' | head -c 40)"
    done > "$state/secrets.env")
secret=$(sed -n 's/^EJABBERD_MACRO_COMPONENT_SECRET=//p' "$state/secrets.env")

# compose
files=compose.yaml
[ "$CERTS" = acme ] && files=$files:compose.acme.yaml
[ -n "$TACKYGRAM" ] && files=$files:compose.tackygram.yaml
{
    echo "# make env: compose's variables for this deployment (rewritten by every make env)"
    echo "COMPOSE_PROJECT_NAME=anotherim-$(echo "$DOMAIN" | tr . -)"
    echo "COMPOSE_FILE=$files"
    echo "DOMAIN=$DOMAIN"
    echo "CERTS=$CERTS"
    echo "IMAGE=$IMAGE"
    echo "APUSHD_IMAGE=$APUSHD_IMAGE"
    if [ -n "$TACKYGRAM" ]; then
        echo "TACKYGRAM_IMAGE=$TACKYGRAM_IMAGE"
        echo "TACKYGRAM_CALL_PORTS=$call_ports"
    fi
} > "$state/compose.env"

# apushd: the component, Web Push always, iOS and FCM when their keys are there
dir=$state/apushd
if [ -n "${FCM_KEY:-}" ]; then
    cp "$FCM_KEY" "$dir/fcm.json.tmp" && mv "$dir/fcm.json.tmp" "$dir/fcm.json"
fi
[ -f "$dir/vapid.pem" ] ||
    openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt -out "$dir/vapid.pem"
apple() {   # apple NAME TOPIC PUSHTYPE ENVIRONMENT
    printf ',\n    "%s": {"type": "apple", "apns": {"auth": {"type": "token", "keyFilePath": "/etc/apushd/apns.p8", "keyId": "%s", "teamId": "%s"}, "topic": "%s", "pushType": "%s", "environment": "%s"}}' \
        "$1" "$APNS_KEY_ID" "$APNS_TEAM_ID" "$2" "$3" "$4"
}
{
    printf '{\n  "component": {"componentHostname": "push.%s", "componentKey": "%s",\n' "$DOMAIN" "$secret"
    printf '                "serverHostname": "127.0.0.1", "serverPort": 5347},\n'
    printf '  "pushModules": {\n'
    printf '    "anotherimWeb": {"type": "webpush", "webpush": {"vapidPrivateKeyPath": "/etc/apushd/vapid.pem", "subject": "mailto:admin@%s"}}' "$DOMAIN"
    if [ -f "$dir/apns.p8" ]; then
        apple anotherimIOSprod "$IOS_BUNDLE" alert production
        apple anotherimIOSdev "$IOS_BUNDLE" alert sandbox
        apple anotherimIOSVoipprod "$IOS_BUNDLE.voip" voip production
        apple anotherimIOSVoipdev "$IOS_BUNDLE.voip" voip sandbox
    fi
    if [ -f "$dir/fcm.json" ]; then
        printf ',\n    "anotherimAndroid": {"type": "google", "fcm": {"fcmSecretPath": "/etc/apushd/fcm.json"}}'
    fi
    printf '\n  }\n}\n'
} > "$dir/settings.json.tmp"
mv "$dir/settings.json.tmp" "$dir/settings.json"
chmod 0644 "$dir"/*
services="Web Push"
[ -f "$dir/apns.p8" ] && services="$services, iOS ($IOS_BUNDLE)"
[ -f "$dir/fcm.json" ] && services="$services, FCM"
echo "make env: push: $services" >&2

# tackygram: its env, and its key handed to the container's user through a
# container of the server's image (the gateway refuses a key others can read)
if [ -n "$TACKYGRAM" ]; then
    dir=$state/tackygram
    mkdir -p "$dir"
    chmod 0700 "$dir"
    (umask 077; printf '%s\n' '# make env: the Telegram gateway (rewritten by every make env TACKYGRAM=1)' \
        "TACKYGRAM_DOMAIN=telegram.$DOMAIN" "COMPONENT_SECRET=$secret" \
        "TG_API_ID=$api_id" "TG_API_HASH=$api_hash" \
        "TACKYGRAM_CALL_PORTS=$call_ports" "TACKYGRAM_CALL_IP=$call_ip" \
        "TACKYGRAM_CALL_STUN=$call_stun" > "$dir/env.tmp")
    mv "$dir/env.tmp" "$dir/env"
    if [ ! -e "$dir/key" ]; then
        (umask 077; openssl rand -hex 32 > "$dir/key")
        "$ENGINE" run --rm --user 0 --entrypoint sh -v "$dir:/k:Z" "$IMAGE" \
            -c 'chown 65534:65534 /k/key && chmod 0400 /k/key'
    fi
    echo "make env: Telegram: telegram.$DOMAIN, calls on udp $call_ports at $call_ip$([ -n "$api_id" ] && [ -n "$api_hash" ] ||
        echo "; no Telegram API credentials yet: make env ... TACKYGRAM=1 TG_API_ID= TG_API_HASH=")" >&2
fi

grep -q '^EJABBERD_MACRO_S3_SECRET=.' "$state/secrets.env" ||
    echo "make env: no uploads until $state/secrets.env has EJABBERD_MACRO_S3_ACCESS_KEY= and EJABBERD_MACRO_S3_SECRET= (the store's key)" >&2
