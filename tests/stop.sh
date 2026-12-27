#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# ejabberd stopped in order under load, as `make down` and `docker stop` do:
# it ends by itself within the time compose/ejabberd.yaml gives it, every message it
# had said it has is in the reader's archive once when it is back, and people
# sign in as before. And with two phones of one person waiting to be resumed
# (ejabberd/patches/ejabberd/27-stop-ends-sessions.patch): what neither has
# acknowledged is there after the start, for an app that reads no archive.
#
#   tests/stop.sh [IMAGE]
#
# TIMES=2: how often; RATE=30: messages a second of each of the ten writers.
# KEEP=1 leaves the containers.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
DOMAIN=stop.test
IP=192.0.2.9
NAME=anotherim-server-stop-test-$$
state=$root/state/$DOMAIN
work=$(mktemp -d)
cleanup() {
    rm -rf "${work:?}"
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME $NAME-pg"; return; fi
    "$ENGINE" rm -fv "$NAME" >/dev/null 2>&1 || true
    "$ENGINE" rm -fv "$NAME-pg" >/dev/null 2>&1 || true
}
on_exit cleanup
grace=$(sed -n 's/^ *stop_grace_period: \([0-9]*\)s$/\1/p' "$root/compose/ejabberd.yaml")
[ -n "$grace" ] || { echo "compose/ejabberd.yaml has no stop_grace_period in seconds"; exit 1; }

make_env
certs
start_server
for i in 0 1 2 3 4 5 6 7 8 9; do
    ctl register "w$i" "$DOMAIN" secret >/dev/null
    ctl register "r$i" "$DOMAIN" secret >/dev/null
done
for k in $(seq "${TIMES:-2}"); do
    sql "delete from archive" >/dev/null
    client acked localhost 5223 "$DOMAIN" 10 10 "${RATE:-30}" >"$work/acked" 2>&1 & load=$!
    wait_for 60 grep -qx writing "$work/acked" || { cat "$work/acked"; echo "nobody writes"; exit 1; }
    sleep 12
    t=$SECONDS
    "$ENGINE" stop -t "$grace" "$NAME" >/dev/null 2>&1
    t=$((SECONDS - t)) code=$("$ENGINE" inspect -f '{{.State.ExitCode}}' "$NAME")
    wait "$load" || true
    check "stop $k: under load it ends by itself within its $grace seconds ($t s, exit code $code)" test "$code" != 137
    "$ENGINE" start "$NAME" >/dev/null
    server_up
    sed -n 's/^acked //p' "$work/acked" | sort >"$work/taken"
    sql "select username || ' ' || txt from archive where username like 'r%'" | sort >"$work/kept"
    n=$(wc -l <"$work/taken") lost=$(comm -23 "$work/taken" <(uniq "$work/kept") | wc -l) twice=$(uniq -d "$work/kept" | wc -l)
    check "stop $k: people wrote, and the load ran to its end ($n messages taken)" eval '[ "$n" -gt 100 ] && grep -qx done "$work/acked"'
    check "stop $k: every one of them is in the reader's archive ($lost are not)" test "$lost" = 0
    check "stop $k: and none twice ($twice are)" test "$twice" = 0
    out=$(client send localhost 5223 "w0@$DOMAIN" secret "r0@$DOMAIN" again 2>&1 || true)
    check "stop $k: people sign in as before" grep -qx sent <<<"$out"
done

for u in ann bob; do ctl register "$u" "$DOMAIN" "secret-$u" >/dev/null; done
client waiting localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" secret-bob
check "two sessions of ann wait to be resumed" test "$(ctl user_resources ann "$DOMAIN" | wc -l)" = 2
check "nothing of hers is in the offline store" test "$(sql "select count(*) from spool where username = 'ann'")" = 0
"$ENGINE" stop -t "$grace" "$NAME" >/dev/null
"$ENGINE" start "$NAME" >/dev/null
server_up
# (an app with Bind 2 reads the archive: the store is emptied as it signs in)
out=$(client classic localhost 5223 "ann@$DOMAIN" secret-ann 5 2>&1 || true)
sed 's/^/      /' <<<"$out"
for when in before after; do
    # (twice where both sessions put it into the store at one moment: the patch says so)
    n=$(grep -c "written $when" <<<"$out" || true)
    check "what was written $when the phones' connections broke comes as she signs in ($n times)" eval '[ "$n" = 1 ] || [ "$n" = 2 ]'
done
hooks_whole "$ENGINE" exec "$NAME"
exit "$fail"
