#!/usr/bin/env bash
# The quota of files on two nodes of a cluster (tests/compose.cluster-test.yaml
# without its third): what is sent through one node counts on the other,
# files asked for on both at once do not pass the limit, a limit changed on
# one node holds on the other at once, a file deleted through one makes room
# on the other, and a node stopped takes nothing of it along.
#
#   tests/upload-quota-cluster.sh [IMAGE]     APUSHD_IMAGE; KEEP=1 leaves the rig running
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
DOMAIN=files-cluster.test
. "$here/cluster-rig.sh"
on_exit rig_cleanup
service=upload.$DOMAIN M=1048576
full="error resource-constraint wait (Your storage for files on this server is full (3 MiB))"
slots() {   # slots NODE USER ITEM...: asked on NODE's stream, put to its listener
    local n=$1 u=$2; shift 2
    out=$(x slots ejabberd$n 5223 "$u@$DOMAIN" "secret-$u" $service http://ejabberd$n:5445 "$@" 2>&1 || true); sed 's/^/      /' <<<"$out"
}
get() { out=$(on "$1" account_quota_get "$2" $DOMAIN); echo "      ejabberd$1: $out"; }
used() { grep -q "\"uploads\":{\"limit\":$1,\"own\":$2,\"used\":$3}" <<<"$out"; }

rig_env UPLOAD_QUOTA=3M
compose up -d postgres ejabberd1 ejabberd2 >"$work/up.log" 2>&1 || { tail -20 "$work/up.log"; exit 1; }
for n in 1 2; do started $n || { compose logs --tail 30 ejabberd$n; exit 1; }; done
both() { lists 1 2 && lists 2 2; }
wait_for 120 both || true
check "the two nodes list each other" both
clients_up
accounts ann bob b1 b2 b3 b4 >/dev/null

slots 1 ann $((2 * M))
slots 2 ann $((M + 1)) $M
check "what went through ejabberd1 counts on ejabberd2, to the byte" has "1048577: $full" "1048576: put 201"
slots 1 ann 1
check "... and the other way" has "1: $full"

given=
for u in b1 b2 b3 b4; do
    x slots ejabberd1 5223 $u@$DOMAIN secret-$u $service http://ejabberd1:5445 "3*$((2 * M))" > "$work/one" 2>&1 & a=$!
    x slots ejabberd2 5223 $u@$DOMAIN secret-$u $service http://ejabberd2:5445 "3*$((2 * M))" > "$work/two" 2>&1 & b=$!
    wait $a || true; wait $b || true
    given="$given $(cat "$work/one" "$work/two" | grep -c 'put 201')/$(cat "$work/one" "$work/two" | grep -cF "$full")"
done
echo "      given/refused:$given"
check "six at once on two nodes, room for one: one, four times" [ "$given" = " 1/5 1/5 1/5 1/5" ]

on 1 account_quota_set ann $DOMAIN uploads 5M no >/dev/null
slots 2 ann $((2 * M))
check "a limit set on ejabberd1 holds on ejabberd2 at once" has "2097152: put 201"
get 1 ann; check "both nodes say the same (ejabberd1)" used 5242880 true 5242880
get 2 ann; check "both nodes say the same (ejabberd2)" used 5242880 true 5242880
on 2 account_quota_set ann $DOMAIN uploads 1M no >/dev/null
slots 1 ann 1
check "... and one lowered on ejabberd2 on ejabberd1" has "1: error resource-constraint wait (Your storage for files on this server is full (1 MiB))"

out=$(x delfile ejabberd2 5223 bob@$DOMAIN secret-bob b1@$DOMAIN secret-b1 $service http://ejabberd1:5445 $((3 * M)) 2>&1 || true); sed 's/^/      /' <<<"$out"
check "a file put through ejabberd1, deleted through ejabberd2" has "put: 201" "by its uploader: result" "get after: gone" "a slot again: yes"
slots 1 bob $((3 * M))
check "... and the slot just given there counts on ejabberd1" has "3145728: $full"

stop_node 1
get 2 ann; check "ejabberd1 stopped: the limit and the files are as before" used 1048576 true 5242880
slots 2 bob 1
check "... the open slot still counts" has "1: $full"
compose start ejabberd1 >/dev/null 2>&1; started 1 || true
wait_for 120 both || true
check "ejabberd1 is back in the cluster" both
get 1 ann; check "... and says the same" used 1048576 true 5242880
check "no error of the quota in the logs" eval '! { compose logs ejabberd1; compose logs ejabberd2; } 2>&1 | grep -E "\[(error|critical)\].*(quota|upload)"'
exit $fail
