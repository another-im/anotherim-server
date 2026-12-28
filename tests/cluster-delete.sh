#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# Deleting an account on one node and giving its name away on another, during
# the deletion and after it. Two nodes of tests/compose.cluster-test.yaml, no apushd.
#
#   tests/cluster-delete.sh [IMAGE]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
DOMAIN=deltwo.test
. "$here/cluster-rig.sh"
on_exit rig_cleanup
trap 'echo "stopped by a failing command at line $LINENO"' ERR
rig_env
compose up -d postgres ejabberd1 ejabberd2 >"$work/up.log" 2>&1 || { tail -20 "$work/up.log"; exit 1; }
for n in 1 2; do started $n || { compose logs --tail 30 ejabberd$n; exit 1; }; done
two() { lists 1 2 && lists 2 2; }
wait_for 60 two || true; check "two nodes list each other" two
clients_up
one() { tr '\n' ' ' | cut -c1-240; }
rows() { sql "SELECT count(*) FROM archive WHERE username='dan'"; }
mail() { local i; for i in 1 2; do x send ejabberd$1 5223 "bob@$DOMAIN" secret-bob "dan@$DOMAIN" "$2" >/dev/null 2>&1 || true; done; }
accounts bob dan >/dev/null
mail 1 "words for the old one"; check "the old one has an archive" [ "$(rows)" = 2 ]

compose exec -T postgres sh -c 'psql -qAt -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "BEGIN; LOCK TABLE archive IN ACCESS EXCLUSIVE MODE; SELECT pg_sleep(15); COMMIT"' >/dev/null & bg_pids+=($!)
wait_for 10 eval '[ "$(sql "SELECT count(*) FROM pg_locks WHERE relation='"'archive'"'::regclass AND mode='"'AccessExclusiveLock'"' AND granted")" != 0 ]'
on 1 unregister dan "$DOMAIN" > "$work/gone" 2>&1 & deleting=$!; bg_pids+=($deleting)
sleep 4; t=$SECONDS; out=$(on 2 remove_tombstone dan "$DOMAIN" 2>&1 | one || true); echo "      $out"
check "while node 1 deletes, node 2 does not give the name away ($((SECONDS - t)) s)" eval 'grep "still going on" <<<"$out" >/dev/null && ! on 2 register dan "$DOMAIN" new >/dev/null 2>&1'
wait $deleting && rc=0 || rc=$?
check "the deletion comes to its end ($rc: $(one < "$work/gone"))" [ "$rc" = 0 ]
check "then node 2 gives it away" on 2 remove_tombstone dan "$DOMAIN"
on 2 register dan "$DOMAIN" new >/dev/null
mail 2 "words for the new one"; check "the next one has an archive, of his own words alone" [ "$(rows)" = 2 ]
# what a deletion does last, once more, on the node that did it
late=$(echo "{mod_tombstones_clear:clear(<<\"dan\">>, <<\"$DOMAIN\">>), mod_tombstones:remove_user_finish(ok, <<\"dan\">>, <<\"$DOMAIN\">>)}." | erl_eval 1 | tr -d ' '); n=$(rows)
check "node 1, late with the old deletion, touches nothing of his ($late, $n rows)" eval '[ "$late" = "{ok,{none,ok}}" ] && [ "$n" = 2 ]'
check "and he signs in, on both" eval 'grep "1 accepted" <<<"$(x atonce ejabberd1 5223 "dan@$DOMAIN" new 1 2>&1)" >/dev/null && grep "1 accepted" <<<"$(x atonce ejabberd2 5223 "dan@$DOMAIN" new 1 2>&1)" >/dev/null'
exit "$fail"
