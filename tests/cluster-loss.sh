#!/usr/bin/env bash
# What is lost when nodes of a cluster go while people write
# (tests/compose.cluster-test.yaml: three nodes on one host). A writer at
# home on each node sends numbered messages (RATE a second each) to a
# receiver on another node, into a room of the server's own and, with
# MUX_IMAGE given, one of MUX's, and to a contact that is offline with a
# phone registered; tests/cluster-loss.py is the writers, the receivers
# and the account of every message. Meanwhile, the node the server's room
# runs on each time:
#
#   stop     it is stopped (compose stop: SIGTERM, ejabberd's own shutdown)
#   back     it is started again, everybody back to their own node
#   kill     it is killed (SIGKILL)
#   new      its database volume is thrown away, a new node joins in its place
#   settled  everybody back to their own node
#   vanish   it goes off the network without a word (a host's power or
#            link): its connections stay open and silent, and the other
#            nodes know it only when Erlang's tick runs out
#   replaced a new one in its place, everybody back
#
#   tests/cluster-loss.sh [IMAGE]       some ten minutes
#
# The columns of a phase and kind: sent (messages written), again (sent
# once more after a reconnection or a refusal), acked (XEP-0198), live
# (delivered at once: the receiver, or each node's one in a room), offline
# (delivered later, with a delay), archive (in the receiver's archive or
# the room's), refused (errors that came back), LOST (attempts acked,
# nothing said against, in no archive), silent (a room's, acked and never
# reflected), double (in the archive twice), never (no attempt in the
# archive), gap (the longest a receiver heard nothing), pushed (pushes
# sent for the offline contacts, and how many of the three got one).
# Checked, over every phase but vanish, whose row only says its numbers:
# LOST is 0 for chats and the offline, never is 0 for all;
# every offline contact's phone was rung in every phase; the cluster is
# whole at the end. SECONDS_EACH (30) is a phase's length at least.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
DOMAIN=loss.test
. "$here/cluster-rig.sh"
each=${SECONDS_EACH:-30}
on_exit rig_cleanup
trap 'echo "stopped by a failing command at line $LINENO"' ERR

rig_env
rig_up
# parts_were: where MUX and the gateway are; parts_follow GONE: each is on one node that runs
declare -A at_was
names_of() { [ -z "${MUX_IMAGE:-}" ] || echo "$mux"; [ -z "${TACKYGRAM_IMAGE:-}" ] || echo "telegram.$DOMAIN"; }
parts_were() { local c; for c in $(names_of); do at_was[$c]=$(part_on "$c" "$1"); echo "      $c is on ejabberd${at_was[$c]:-?}"; done; }
parts_follow() {
    local c o=$(($1 % 3 + 1)) t; t=$(date +%s)
    for c in $(names_of); do
        there() { now=$(part_on "$c" $o); [[ "$now" =~ ^[123]$ ]] && [ "$now" != "$1" ]; }
        wait_for 60 there "$1" || true
        check "$c, which was on ejabberd${at_was[$c]}, is on ejabberd${now:-none} (seen $(($(date +%s) - t)) s after)" there "$1"
    done
}
[ -z "${TACKYGRAM_IMAGE:-}" ] || wait_for 60 eval '[ -n "$(part_on "telegram.$DOMAIN")" ]' || true
people_start
phase base; sleep "$each"
victim=$(room_on loss); victim=${victim:-3}
echo "      the room runs on ejabberd$victim"
parts_were "$victim"
phase stop; t=$(date +%s); stop_node "$victim"; echo "      ejabberd$victim stopped in $(($(date +%s) - t)) s"; parts_follow "$victim"; sleep "$each"
other=$((victim % 3 + 1))
echo "      the room runs on ejabberd$(room_on loss $other)"
phase back; pushlog "apushd$victim"; start_node "$victim"; wait_for 60 three "$victim" || true; everybody_home; sleep "$each"
victim=$(room_on loss); victim=${victim:-3}
other=$((victim % 3 + 1))
echo "      the room runs on ejabberd$victim"
parts_were "$victim"
phase kill; kill_node "$victim"; echo "      ejabberd$victim killed"; parts_follow "$victim"; sleep "$each"
phase new; pushlog "apushd$victim"; t=$(date +%s)
[ "$victim" != 1 ] || export SEED1=ejabberd2        # the first node has no seed of its own
new_node "$victim"
wait_for 60 three "$victim" || true
echo "      a new ejabberd$victim in the cluster after $(($(date +%s) - t)) s"; sleep "$each"
phase settled; everybody_home; sleep "$each"
victim=$(room_on loss); victim=${victim:-3}
echo "      the room runs on ejabberd$victim"
parts_were "$victim"
phase vanish; vanish_node "$victim"; t=$(date +%s); echo "      ejabberd$victim off the network"
other=$((victim % 3 + 1))
wait_for 120 lists "$other" 2 || true
echo "      the other nodes know it after $(($(date +%s) - t)) s"
parts_follow "$victim"; sleep "$each"
phase replaced; pushlog "apushd$victim"; kill_node "$victim"
[ "$victim" != 1 ] || export SEED1=ejabberd2
new_node "$victim"; wait_for 60 three "$victim" || true; everybody_home; sleep "$each"
people_end
wait_for 30 all_three || true
check "the cluster is whole at the end" all_three

[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
