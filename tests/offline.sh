#!/usr/bin/env bash
# Offline delivery past mod_offline's limit (another-im/anotherim-server#3):
# the image with its own configuration and the environment `make env`
# writes, real clients over SASL2.
#
#   tests/offline.sh [IMAGE]     `make test-offline`; IMAGE defaults to the Makefile's
#
# ann sends bob, who has never logged in, more chat messages than
# max_user_offline_messages lets anyone keep offline (100). Every one is
# archived (mod_mam default always), so none may come back to ann as
# resource-constraint "offline message queue is full": the spool keeps
# archived messages as a count only (mod_offline use_mam_for_storage). bob
# signs in with Bind 2, which empties the spool, and finds all of them in
# his archive. About half a minute. Exit
# status 0 when every check holds; KEEP=1 leaves the container behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
DOMAIN=offline.test
IP=192.0.2.7
NAME=anotherim-server-offline-test-$$
state=$root/state/$DOMAIN
COUNT=110

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME $NAME-pg"; else
        "$ENGINE" rm -fv "$NAME" >/dev/null 2>&1 || true
        "$ENGINE" rm -fv "$NAME-pg" >/dev/null 2>&1 || true
    fi
}
on_exit cleanup

make_env
certs
start_server
ctl register ann "$DOMAIN" secret-ann >/dev/null
ctl register bob "$DOMAIN" secret-bob >/dev/null

out=$(client bounces localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" $COUNT 5 2>&1 || true)
echo "$out" | grep -v '^bounce b' | sed 's/^/      /'
{ grep '^bounce b' <<<"$out" || true; } | head -3 | sed 's/^/      /'
check "none of ann's $COUNT messages to offline bob comes back" grep -qx "bounces: 0" <<<"$out"
held=$(ctl get_offline_count bob "$DOMAIN" 2>/dev/null || echo "?")
echo "      offline count: $held"
check "the server counts all $COUNT as waiting for him" [ "$held" = "$COUNT" ]

out=$(client recv localhost 5223 "bob@$DOMAIN" secret-bob 5 2>&1 || true)
archived=$(ctl get_mam_count bob "$DOMAIN" 2>/dev/null || echo "?")
echo "      bob's archive: $archived"
check "bob's archive holds all $COUNT" [ "$archived" = "$COUNT" ]
held=$(ctl get_offline_count bob "$DOMAIN" 2>/dev/null || echo "?")
check "his Bind 2 login empties the spool" [ "$held" = 0 ]
hooks_whole "$ENGINE" exec "$NAME"

[ "$fail" = 0 ] && echo "all checks passed" || echo "some checks FAILED"
exit $fail
