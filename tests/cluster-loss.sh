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
#
#   tests/cluster-loss.sh [IMAGE]       some seven minutes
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
# Checked: LOST is 0 and never is 0 for chats, the offline and the rooms;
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
people_start
phase base; sleep "$each"
victim=$(room_on loss); victim=${victim:-3}
echo "      the room runs on ejabberd$victim"
phase stop; t=$(date +%s); stop_node "$victim"; echo "      ejabberd$victim stopped in $(($(date +%s) - t)) s"; sleep "$each"
other=$((victim % 3 + 1))
echo "      the room runs on ejabberd$(room_on loss $other)"
phase back; pushlog "apushd$victim"; start_node "$victim"; wait_for 60 three "$victim" || true; everybody_home; sleep "$each"
victim=$(room_on loss); victim=${victim:-3}
other=$((victim % 3 + 1))
echo "      the room runs on ejabberd$victim"
phase kill; kill_node "$victim"; echo "      ejabberd$victim killed"; sleep "$each"
phase new; pushlog "apushd$victim"; t=$(date +%s)
[ "$victim" != 1 ] || export SEED1=ejabberd2        # the first node has no seed of its own
new_node "$victim"
wait_for 60 three "$victim" || true
echo "      a new ejabberd$victim in the cluster after $(($(date +%s) - t)) s"; sleep "$each"
phase settled; everybody_home; sleep "$each"
people_end
wait_for 30 all_three || true
check "the cluster is whole at the end" all_three

[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
