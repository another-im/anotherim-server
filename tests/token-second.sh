#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# A login token and the password within one second: one given just before a
# password change is refused afterwards, one given just after it is good, and so
# is the one an app takes at once when somebody has signed up.
#
#   tests/token-second.sh [ejabberd|prosody|openfire] [IMAGE]
#
# KEEP=1 leaves the containers.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=prosody; case ${1:-} in ejabberd|prosody|openfire) SERVER=$1; shift ;; esac
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:$SERVER}}
DOMAIN=token.test
IP=192.0.2.9
NAME=anotherim-server-token-test-$$
state=$root/state/$DOMAIN
net=$NAME
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME $NAME-pg, network $net"; return; fi
    "$ENGINE" unpause "$NAME-pg" >/dev/null 2>&1 || true
    "$ENGINE" rm -fv "$NAME" "$NAME-pg" >/dev/null 2>&1 || true
    "$ENGINE" network rm "$net" >/dev/null 2>&1 || true
}
on_exit cleanup

make_env SERVER=$SERVER
certs
"$ENGINE" network create "$net" >/dev/null
# (its data in a volume of the container's own: it is stopped and started here)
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
# (nobody exempt from mod_fail2ban, or the count would show nothing)
sed 's/^    access: FAIL2BAN_EXEMPT.*/    access: none/' "$root/ejabberd/ejabberd.yml" >"$state/ejabberd.yml"; chmod 644 "$state/ejabberd.yml"
"$ENGINE" run -d --log-driver "$RIG_LOG" --name "$NAME" --network "$net" --env-file "$state/settings.env" --env-file "$state/secrets.env" \
    -e EJABBERD_MACRO_SQL_HOST=postgres -v "$state/certs:/opt/ejabberd/conf/certs:ro,z" \
    -v "$state/ejabberd.yml:/opt/ejabberd/conf/ejabberd.yml:ro,z" "$IMAGE" >/dev/null
server_up
fi

run() { "$ENGINE" run --rm --network "container:$NAME" -v "$here/xmpp-client.py:/c.py:ro,z" -v "$here/token-second.py:/t.py:ro,z" "$PYTHON_IMAGE" python3 /t.py "$DOMAIN" "$@" 2>&1; }
ctl register ann "$DOMAIN" secret-ann >/dev/null
out=$(run change 12); sed 's/^/      /' <<<"$out"
check "given before a password change, in its second: refused, all of them" has "before: 0 of 12 accepted"
check "given after it, in the same second: good, all of them" has "after: 12 of 12 accepted"
good=0
for i in $(seq 12); do
    ctl register new$i "$DOMAIN" secret-new >/dev/null
    out=$(run new new$i secret-new); [ "$out" != "the token taken at once: accepted" ] || good=$((good + 1))
done
check "twelve who sign up, each with a token at once: good later ($good of 12)" [ $good = 12 ]
exit "$fail"
