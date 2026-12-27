#!/bin/sh
# noports.sh STATE: an overlay for a rig that publishes nothing on the host.
# The parts publish their own ports: it takes them off those whose compose
# files the deployment of the directory STATE names, and is written to
# STATE/noports.yaml, whose name is printed. After every make env.
set -eu
files=:$(sed -n 's/^COMPOSE_FILE=//p' "$1/compose.env"):
mail=; case $files in *[:./-]deltagram.yaml:*) mail="mailhost$(case $files in *:compose/webmail.yaml:*) echo ' webmail' ;; esac)" ;; esac
parts=$(for p in $mail; do echo "  $p: {ports: !reset []}"; done
for p in mux tackygram matrigram web ntfy s3uploads sip nextcloud sso; do
    case $files in *[:./-]$p.yaml:*|*/$p/compose.yaml:*) echo "  $p: {ports: !reset []}" ;; esac
done)
if [ -n "$parts" ]; then printf 'services:\n%s\n' "$parts"; else echo 'services: {}'; fi > "$1/noports.yaml"
echo "$1/noports.yaml"
