#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# Nodes of a cluster that lose sight of each other, on the three nodes of
# tests/compose.cluster-test.yaml (28-route-owner.patch, 29-cluster-check.patch
# in ejabberd/patches/ejabberd/).
#
#   tests/cluster-parted.sh [IMAGE]     CASES="blip 5 90"
#
# In the network of node 3's container what goes to and comes from the other
# nodes is dropped (nft), all else goes on:
#   blip     nothing is dropped, but the connections are reset (ss -K)
#   5, 90    so many seconds
# After each, on every node: it has the routes to its own domain, its people
# sign in, nobody asked federation for the domain, and what `ejabberdctl
# status` says is true: "well" only where people on every two nodes reach each
# other. A node that says it is parted is started anew, as it says; then all
# are well, and messages and a room go from each node to each.
# Needs nft, ss and nsenter on the host.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
DOMAIN=parted.test
. "$here/cluster-rig.sh"
on_exit rig_cleanup
trap 'echo "stopped by a failing command at line $LINENO"' ERR
rig_env
rig_up
accounts w1 w2 w3 r1 r2 r3 >/dev/null

# in_net N COMMAND...: in the network of node N's container
in_net() {
    local pid; pid=$("$ENGINE" inspect -f '{{.State.Pid}}' "$(box "$1")"); shift
    if [ "$(id -u)" != 0 ] && [[ $ENGINE == *podman ]]; then "$ENGINE" unshare nsenter -t "$pid" -n "$@"; else as_root nsenter -t "$pid" -n "$@"; fi
}
address() { "$ENGINE" inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$(box "$1")"; }
others() { local n; for n in 1 2 3; do [ $n = "$1" ] || address $n; done | paste -sd,; }
# wall N: node N and the others, each way
wall() {
    in_net "$1" nft -f - <<N
table inet parted {
    chain in  { type filter hook input priority 0; ip saddr { $(others "$1") } drop; }
    chain out { type filter hook output priority 0; ip daddr { $(others "$1") } drop; }
}
N
}
no_wall() { in_net "$1" nft delete table inet parted; }
reset() { in_net "$1" ss -K -tn '( dport = :4370 or sport = :4370 )' >/dev/null; }

ask() { erl_eval "$1" 2>/dev/null; }
own_route() { grep -q true <<<"$(echo "lists:any(fun(R) -> is_pid(element(4, R)) andalso node(element(4, R)) == node() end, mnesia:dirty_read(route, <<\"$DOMAIN\">>))." | ask "$1")"; }
running() { echo "lists:sort([lists:last(atom_to_list(N)) || N <- mnesia:system_info(running_db_nodes)])." | ask "$1" | tr -dc 123; }
well() { on "$1" status >"$work/status$1" 2>&1; }
all_well() { local n; for n in 1 2 3; do well $n || return 1; done; }
# reach: who on node J was reached by a writer on node I, as "IJ ..."
reach() {
    local i j round=$1 pids=()
    for j in 1 2 3; do
        x recv ejabberd$j 5223 "r$j@$DOMAIN" "secret-r$j" 40 >"$work/r$j" 2>&1 & pids+=($!)
    done
    sleep 5
    for i in 1 2 3; do for j in 1 2 3; do
        x send ejabberd$i 5223 "w$i@$DOMAIN" "secret-w$i" "r$j@$DOMAIN" "$round-$i$j" >/dev/null 2>&1 || true
    done; done
    wait "${pids[@]}" || true
    for i in 1 2 3; do for j in 1 2 3; do ! grep "^message .*$round-$i$j" "$work/r$j" >/dev/null || printf '%s ' $i$j; done; done
}
everybody="11 12 13 21 22 23 31 32 33 "
in_a_room() {
    out=$(x xmuc 5223 "$1@conference.$DOMAIN" "w1@$DOMAIN" secret-w1 ejabberd1 "w2@$DOMAIN" secret-w2 ejabberd2 "w3@$DOMAIN" secret-w3 ejabberd3 2>&1 || true)
    has "three gets two's message: yes" "owner gets two's message: yes" "two gets three's message: yes"
}
asked_outside() { local n; for n in 1 2 3; do "$ENGINE" logs "$(box $n)" 2>&1 | grep -E "s2s .*-> ($DOMAIN|(conference|pubsub|upload)\.$DOMAIN)" || true; done; }

wait_for 60 all_well || true
check "before: every node says it is well" all_well
got=$(reach before); check "before: each node's people reach each other's ($got)" [ "$got" = "$everybody" ]
for case in ${CASES:-blip 5 90}; do
    echo "--- $case"
    if [ "$case" = blip ]; then
        reset 3
    else
        wall 3; sleep "$case"
        echo "      while it is cut: node 1 counts [$(running 1)], node 2 [$(running 2)], node 3 [$(running 3)]"
        [ "$case" -lt 60 ] || check "$case: the nodes on both sides sign people in meanwhile" \
            eval 'x send ejabberd1 5223 "w1@$DOMAIN" secret-w1 "r1@$DOMAIN" cut >/dev/null 2>&1 && x send ejabberd3 5223 "w3@$DOMAIN" secret-w3 "r3@$DOMAIN" cut >/dev/null 2>&1'
        no_wall 3
    fi
    # (the nodes see each other again when one has something for the other; two looks, ten seconds apart)
    sleep 45
    echo "      healed: node 1 counts [$(running 1)], node 2 [$(running 2)], node 3 [$(running 3)]"
    for n in 1 2 3; do check "$case: node $n has the route to its own domain" own_route $n; done
    got=$(reach "$case"); echo "      reached: $got"
    check "$case: on every node its own people sign in and reach each other" eval '[[ $got == *11* && $got == *22* && $got == *33* ]]'
    if [ "$got" = "$everybody" ]; then
        check "$case: people on all nodes reach each other, and every node says it is well" all_well
    else
        sick=; for n in 1 2 3; do well $n || sick="$sick $n"; done
        check "$case: nodes serve apart, and say so:$sick" [ -n "$sick" ]
        sed 's/^/      /' "$work"/status[123] | sort -u | grep "serves apart" || true
        # as it says: all that say so but one, at once; one alone itself
        anew=${sick# }; [[ $anew != *" "* ]] || anew=${anew#* }
        for n in $anew; do stop_node $n; done
        for n in $anew; do start_node $n; done
        sleep 25
        wait_for 60 all_well || true
        check "$case: started anew as they say, all are well" all_well
        got=$(reach "$case-after"); check "$case: and people on all nodes reach each other ($got)" [ "$got" = "$everybody" ]
    fi
    check "$case: and in a room" in_a_room "room$case"
    out=$(asked_outside); check "$case: nobody asked federation for the domain" [ -z "$out" ]
done
hooks_whole "$ENGINE" exec "$(box 1)"
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
