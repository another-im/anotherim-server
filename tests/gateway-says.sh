#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# What a gateway sends in somebody's name (XEP-0356): what a person writes or
# reads in Telegram's own app. A text, a file, a read marker and a reaction
# reach two devices of theirs, the other side and the archive, and no hook of
# the server fails over them. tests/gateway-says.py is the gateway's stand-in.
#
#   tests/gateway-says.sh [ejabberd|prosody|openfire] [IMAGE]
#
# KEEP=1 leaves the containers.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=prosody; case ${1:-} in ejabberd|prosody|openfire) SERVER=$1; shift ;; esac
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:$SERVER}}
DOMAIN=says.test
IP=192.0.2.10
NAME=anotherim-server-says-test-$$
state=$root/state/$DOMAIN
net=$NAME
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME $NAME-pg, network $net"; return; fi
    "$ENGINE" rm -fv "$NAME" "$NAME-pg" >/dev/null 2>&1 || true
    "$ENGINE" network rm "$net" >/dev/null 2>&1 || true
}
on_exit cleanup

make_env SERVER=$SERVER WITH_TELEGRAM=1 TACKYGRAM_IMAGE=unused IMAGE="$IMAGE"
certs
"$ENGINE" network create "$net" >/dev/null
"$ENGINE" run -d --name "$NAME-pg" --network "$net" --network-alias postgres --env-file "$state/postgres.env" --cpus 1 --memory 1g \
    --shm-size 256m -v "$root/ejabberd/sql:/anotherim-sql:ro,z" \
    -v "$root/ejabberd/sql/init.sh:/docker-entrypoint-initdb.d/anotherim.sh:ro,z" \
    "$POSTGRES_IMAGE" postgres -c max_connections=200 -c fsync=off >/dev/null
if [ $SERVER = prosody ]; then
    "$ENGINE" run -d --log-driver "$RIG_LOG" --name "$NAME" --network "$net" --env-file "$state/settings.env" --env-file "$state/prosody.env" --cap-drop ALL \
        -e SQL_HOST=postgres -v "$state/certs:/certs:ro,z" "$IMAGE" >/dev/null
    ctl() { [ "$1" != clear_cache ] || return 0; "$ENGINE" exec "$NAME" prosodyctl "$@"; }
    signs_in() { grep "^sasl2 PLAIN" <<<"$(client mechs localhost 5223 "nobody@$DOMAIN" x PLAIN 2>&1)" >/dev/null; }
    wait_for 90 signs_in || { echo "the server did not start"; "$ENGINE" logs "$NAME" | tail -20; exit 1; }
elif [ $SERVER = openfire ]; then
    "$ENGINE" run -d --log-driver "$RIG_LOG" --name "$NAME" --network "$net" --env-file "$state/settings.env" --env-file "$state/openfire.env" \
        -e SQL_HOST=postgres -v "$state/certs:/certs:ro,z" "$IMAGE" >/dev/null
    ctl() { if [ "$1" = register ]; then "$ENGINE" exec "$NAME" openfirectl register "$2" "$4"; else "$ENGINE" exec "$NAME" openfirectl "$@"; fi; }
    wait_for 240 eval 'ctl status >/dev/null 2>&1' || { echo "the server did not start"; "$ENGINE" logs "$NAME" | tail -20; exit 1; }
else
"$ENGINE" run -d --log-driver "$RIG_LOG" --name "$NAME" --network "$net" --env-file "$state/settings.env" --env-file "$state/secrets.env" \
    -e EJABBERD_MACRO_SQL_HOST=postgres -v "$state/certs:/opt/ejabberd/conf/certs:ro,z" "$IMAGE" >/dev/null
server_up
fi

case $SERVER in
    ejabberd) port=5350; secret=$(sed -n 's/^EJABBERD_MACRO_TELEGRAM_COMPONENT=.*password: *"\{0,1\}\([^"},]*\).*/\1/p' "$state/secrets.env") ;;
    *) port=5347; secret=$(sed -n 's/^TELEGRAM_SECRET=//p' "$state/$SERVER.env") ;;
esac
ctl register ann "$DOMAIN" secret-ann >/dev/null
out=$("$ENGINE" run --rm --network "container:$NAME" -v "$here/xmpp-client.py:/c.py:ro,z" -v "$here/gateway-says.py:/g.py:ro,z" "$PYTHON_IMAGE" python3 /g.py "$DOMAIN" "$port" "$secret" 2>&1 || true)
sed 's/^/      /' <<<"$out"
for what in text file marker reaction; do
    check "a $what: on both devices, with the other side, once in the archive" has "$what: on 2 of 2 devices, dora has it, 1 in the archive"
done
# (ejabberd looks at a block list as a client sends, not here)
[ $SERVER = ejabberd ] || check "to somebody they block: the gateway is told that it is refused" has "to somebody she blocks: not-acceptable"
out=$("$ENGINE" logs "$NAME" 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -iE "traceback|attempt to|crashed|exception|apush: .* failed" | cut -c1-300 | head -5 || true)
[ -z "$out" ] || sed 's/^/      /' <<<"$out"
check "no hook of the server failed over it" [ -z "$out" ]
exit "$fail"
