#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# Openfire stopped in an orderly way while a component, a client with stream
# management (XEP-0198) and two over BOSH write without a pause: what it confirmed to them, the
# answer to a ping behind each message or the count of handled ones, is in the
# archive after the start (openfire/patches/openfire/36-orderly-stop.patch, 38 for BOSH).
#
#   IMAGE=... [RUNS=5] tests/orderly-stop.sh      KEEP=1 leaves the containers
#
# They write to three people: signed in, not signed in, and signed in with
# stream management. Without the patch each stop leaves a few of the messages
# out of the archive, and some of the component's are nowhere at all.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
: "${IMAGE:?IMAGE=<the image of Openfire>}"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false SERVER=openfire
DOMAIN=orderly-stop.test
project anotherim-orderly-stop
project_free
state=$root/state/$DOMAIN
cd "$root"
mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
octl() { compose exec -T openfire openfirectl "$@"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN, project $COMPOSE_PROJECT_NAME"; return; fi
    [ -z "${COMPOSE_FILE:-}" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    wipe
}
on_exit cleanup
wipe
mk env IP=127.0.0.1 SERVER=openfire WITH_WEB=no IMAGE="$IMAGE" >/dev/null 2>&1
mk certs-selfsigned >/dev/null
printf 'services:\n  openfire: {ports: !reset []}\n  turn: {ports: !reset []}\n' > "$state/rig.yaml"    # nothing on the host
export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$state/rig.yaml
q() { compose exec -T postgres sh -c 'psql -qAt -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "$1"' sh "$1"; }
up() { octl status >/dev/null 2>&1; }
compose up -d postgres openfire >/dev/null 2>&1 || true
check "Openfire is up" wait_for 240 up
[ "$fail" = 0 ] || { compose logs --tail 40 openfire; exit 1; }
q "INSERT INTO ofExtComponentConf (subdomain, wildcard, secret, permission) VALUES ('gw', 0, 'gwsecret', 'allowed')"
for u in live away sm bob web0 web1; do octl register $u pw-$u >/dev/null; done
compose restart -t 60 openfire >/dev/null 2>&1; wait_for 120 up
net=$("$ENGINE" inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}}{{end}}' "$(compose ps -q openfire)")
mkdir -p "$state/out"; chmod 777 "$state/out"
for r in $(seq "${RUNS:-5}"); do
    "$ENGINE" run --rm --network "$net" -v "$here/xmpp-client.py:/c.py:ro,z" -v "$here/orderly-stop.py:/s.py:ro,z" -v "$state/out:/out:z" \
        "$PYTHON_IMAGE" python3 /s.py $DOMAIN $r gwsecret > "$state/out/$r.txt" 2>&1 & writing=$!
    wait_for 80 grep -q going "$state/out/$r.txt" || cat "$state/out/$r.txt"
    sleep 1.$((RANDOM % 10)); compose stop -t 60 openfire >/dev/null 2>&1
    wait $writing || true
    compose start openfire >/dev/null 2>&1; wait_for 120 up || true
    q "SELECT body FROM ofMessageArchive WHERE body LIKE 'k$r-%'" > "$state/out/$r.archive"
    out=$(python3 - "$state/out" $r <<'PY'
import json, sys
j = json.load(open("%s/run%s.json" % tuple(sys.argv[1:]))); there = set(open("%s/%s.archive" % tuple(sys.argv[1:])).read().split())
for k, who in (("g", "the component"), ("c", "the client"), ("b", "over BOSH")):
    ok = [b for b in j["acked"] if b.split("-")[1] == k]
    print("%s: %d confirmed, %d of them not in the archive" % (who, len(ok), sum(b not in there for b in ok)))
PY
    )
    sed 's/^/      /' <<<"$out"
    check "stop $r: what was confirmed is in the archive" eval '[ "$(grep -cE "[1-9][0-9]* confirmed, 0 of them" <<<"$out")" = 3 ]'
done
exit "$fail"
