#!/bin/sh
# noports.sh STATE: an overlay for a rig that publishes nothing on the host.
# The parts publish their own ports: it takes them off those whose compose
# files the deployment of the directory STATE names, and is written to
# STATE/noports.yaml, whose name is printed. After every make env.
set -eu
files=:$(sed -n 's/^COMPOSE_FILE=//p' "$1/compose.env"):
parts=$(for p in mux tackygram deltagram matrigram web ntfy; do
    case $files in *[:.-]$p.yaml:*) echo "  $p: {ports: !reset []}" ;; esac
done)
if [ -n "$parts" ]; then printf 'services:\n%s\n' "$parts"; else echo 'services: {}'; fi > "$1/noports.yaml"
echo "$1/noports.yaml"
