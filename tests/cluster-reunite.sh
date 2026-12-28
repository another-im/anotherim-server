#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# People write while the nodes of a cluster lose each other and join again by
# themselves (ejabberd/patches/ejabberd/31-cluster-reunite.patch), on the
# three nodes of tests/compose.cluster-test.yaml, with the people of
# tests/cluster-loss.py.
#
#   tests/cluster-reunite.sh [IMAGE]     PHASES="blip cut" (and flap)
#   MUX_IMAGE=, TACKYGRAM_IMAGE=         with these beside the nodes
#   NODES=2                              node 3 is stopped first, and node 2
#                                        is the one that is cut off
#
#   blip    the connections of node 3 to the others are reset (ss -K)
#   cut     node 3 is cut off from the other nodes for 90 s (nft), not from
#           PostgreSQL and its people
#   flap    five minutes of 20 s cut and 20 s whole
# After each it waits until every node says it is well, says how long that
# took, and that never two nodes were away at once. Between phases ten
# minutes go by, for a node does not restart twice in them. At the end every
# message is accounted for: none acknowledged is lost to a person; how many
# came twice, and how long somebody had no session, is said.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
DOMAIN=reunite.test
. "$here/cluster-rig.sh"
on_exit rig_cleanup
trap 'echo "stopped by a failing command at line $LINENO"' ERR
. <(sed -n '/^# in_net N/,/^reset()/p' "$here/cluster-parted.sh")

rig_env
rig_up
well() { on "$1" status >"$work/status$1" 2>&1; }
all="1 2 3" victim=3
all_well() { local n; for n in $all; do well $n || return 1; done; }
# whole: seconds until every node has said for 25 s that it is well; the most nodes away at once in $most
whole() {
    local n away since=0 t; t=$(date +%s); most=0
    while [ $(($(date +%s) - t)) -lt 1500 ]; do
        away=0; for n in $all; do well $n || grep "is running in that node" "$work/status$n" >/dev/null || away=$((away + 1)); done
        [ $away -le $most ] || most=$away
        if all_well; then [ $since != 0 ] || since=$(date +%s); [ $(($(date +%s) - since)) -lt 25 ] || { took=$((since - t)); return 0; }; else since=0; fi
        sleep 1
    done
    took=never; return 1
}
# seen_alike NAME: the component is on one node, the same as every node sees it
parts_there="${MUX_IMAGE:+$mux} ${TACKYGRAM_IMAGE:+telegram.$DOMAIN}"
seen_alike() { local n; where=; for n in $all; do where="$where$(part_on "$1" $n),"; done; [[ $where =~ ^([123]),(\1,)+$ ]]; }
restarted() { local n; for n in 1 2 3; do printf 'node %s: %s  ' $n "$("$ENGINE" logs "$(box $n)" 2>&1 | grep -c "ejabberd@ejabberd$n.\{0,1\} restarts, to join" || true)"; done; }
wait_for 60 all_well || true
people_start
phase base; sleep 40
if [ "${NODES:-3}" = 2 ]; then
    all="1 2" victim=2
    phase two; pushlog apushd3; stop_node 3; wait_for 60 lists 1 2 || true; sleep 20
    check "two nodes, the third stopped: they are well" all_well
fi
last=0
for p in ${PHASES:-blip cut}; do
    # (its people are nobody's loss: a restarted node may not go again before ten minutes are over)
    while [ $last != 0 ] && [ $(($(date +%s) - last)) -lt 620 ]; do sleep 5; done
    everybody_home; sleep 10
    phase $p
    case $p in
        blip) reset $victim ;;
        cut) wall $victim; sleep 90; no_wall $victim ;;
        flap) end=$(($(date +%s) + 300)); while [ "$(date +%s)" -lt $end ]; do reset $victim; wall $victim; sleep 20; no_wall $victim; sleep 20; done ;;
    esac
    # (they may think so still for two looks)
    sleep 25
    check "$p: the nodes join again by themselves" whole
    last=$(date +%s)
    echo "      whole ${took} s after the network, and 25 s more; at most $most node away; restarts so far $(restarted)"
    check "$p: never two nodes away at once" [ "$most" -le 1 ]
    for c in $parts_there; do
        wait_for 60 seen_alike "$c" || true
        check "$p: $c is connected to one node, and every node sees it there ($where)" seen_alike "$c"
    done
    sleep 30
done
phase settled; everybody_home; sleep 40
people_end
hooks_whole "$ENGINE" exec "$(box 1)"
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
