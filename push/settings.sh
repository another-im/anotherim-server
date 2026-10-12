#!/bin/sh
# apushd's settings for one deployment (make env runs it):
#
#   push/settings.sh state/<domain> <domain>
#
# writes state/<domain>/apushd/settings.json, the component's address and
# secret (from secrets.env) and one push module per service there are keys
# for, all in state/<domain>/apushd/:
#
#   vapid.pem    Web Push: made here the first time. The web app, the PWA and
#                Android over UnifiedPush; they find the module and its key in
#                apushd's disco, so it can be renamed freely.
#   apns.p8      iOS, with APNS_KEY_ID, APNS_TEAM_ID and IOS_BUNDLE in the
#                environment: the modules anotherimIOSprod and anotherimIOSdev
#                (alerts, production and sandbox) and anotherimIOSVoipprod and
#                anotherimIOSVoipdev (PushKit calls), the names the app asks for.
#   fcm.json     Android over FCM: the Firebase service account's key, as the
#                module anotherimAndroid. FCM_KEY=/path/to/key.json in the
#                environment copies that file here, after checking it is a
#                service account's key (its "type" and the fields apushd
#                reads; nothing of it is printed); without FCM_KEY the one
#                copied before is kept. Remove it to stop pushing through FCM.
#
# The daemon runs as nobody, so the directory and its files are readable
# by every user of the host (0755, 0644): keep the host's other users out.
set -eu
state=${1:?usage: push/settings.sh state/<domain> <domain>}
domain=${2:?usage: push/settings.sh state/<domain> <domain>}
dir=$state/apushd
mkdir -p "$dir"
chmod 0755 "$state" "$dir"
if [ -n "${FCM_KEY:-}" ]; then
    [ -f "$FCM_KEY" ] && [ -r "$FCM_KEY" ] || { echo "push/settings.sh: FCM_KEY=$FCM_KEY: no such readable file" >&2; exit 1; }
    for want in '"type"[[:space:]]*:[[:space:]]*"service_account"' '"project_id"[[:space:]]*:' \
                '"client_email"[[:space:]]*:' '"private_key"[[:space:]]*:[[:space:]]*"-----BEGIN'; do
        grep -q "$want" "$FCM_KEY" || {
            echo "push/settings.sh: FCM_KEY=$FCM_KEY is not a Firebase service account's key (a JSON file with \"type\": \"service_account\", project_id, client_email and private_key)" >&2
            exit 1
        }
    done
    cp "$FCM_KEY" "$dir/fcm.json.tmp"
    mv "$dir/fcm.json.tmp" "$dir/fcm.json"
fi
if [ ! -f "$dir/vapid.pem" ]; then
    openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt -out "$dir/vapid.pem"
fi
secret=$(sed -n 's/^EJABBERD_MACRO_COMPONENT_SECRET=//p' "$state/secrets.env")

apple() {   # apple NAME TOPIC PUSHTYPE ENVIRONMENT
    printf ',\n    "%s": {"type": "apple", "apns": {"auth": {"type": "token", "keyFilePath": "/etc/apushd/apns.p8", "keyId": "%s", "teamId": "%s"}, "topic": "%s", "pushType": "%s", "environment": "%s"}}' \
        "$1" "$APNS_KEY_ID" "$APNS_TEAM_ID" "$2" "$3" "$4"
}

{
    printf '{\n  "component": {"componentHostname": "push.%s", "componentKey": "%s",\n' "$domain" "$secret"
    printf '                "serverHostname": "127.0.0.1", "serverPort": 5347},\n'
    printf '  "pushModules": {\n'
    printf '    "anotherimWeb": {"type": "webpush", "webpush": {"vapidPrivateKeyPath": "/etc/apushd/vapid.pem", "subject": "mailto:admin@%s"}}' "$domain"
    if [ -f "$dir/apns.p8" ]; then
        : "${APNS_KEY_ID:?apns.p8 is there: APNS_KEY_ID is needed}" "${APNS_TEAM_ID:?and APNS_TEAM_ID}" "${IOS_BUNDLE:?and IOS_BUNDLE}"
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
echo "push/settings.sh: $dir/settings.json: Web Push$([ -f "$dir/apns.p8" ] && echo ", iOS ($IOS_BUNDLE)")$([ -f "$dir/fcm.json" ] && echo ", FCM")" >&2
