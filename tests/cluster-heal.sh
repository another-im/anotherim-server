#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# When the nodes of a cluster do not restart by themselves, and when a node
# starts alone (ejabberd/patches/ejabberd/31-cluster-reunite.patch), on the
# three nodes of tests/compose.cluster-test.yaml.
#
#   OLD_IMAGE=... tests/cluster-heal.sh [IMAGE]     OLD_IMAGE: 2026.12-4's
#
#   stops   a node stopped and started by hand, killed, and restarted with
#           ejabberdctl: nobody calls that apart, and no restart is counted
#   mixed   node 1 of the older release, a blip: two minutes long nobody
#           restarts, and the two say that they serve apart; node 1 updated:
#           they become one, and each node's log says who restarted, and why
#   unread  what node 2 has written down of its restarts cannot be read:
#           it does not restart; readable again: it does
#   alone   two nodes; node 3 is cut off as it restarts to join node 2: after
#           a minute it serves alone and signs people in; the wire is back:
#           both serve apart and say so, and once its ten minutes are over it
#           restarts once and they are one. Some fifteen minutes.
#   crash   a start of ejabberd that crashes ends the container
#           (32-start-crash.patch), so that it is started again
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
DOMAIN=heal.test
. "$here/cluster-rig.sh"
OLD_IMAGE=${OLD_IMAGE:?the image of the release before}
on_exit rig_cleanup
trap 'echo "stopped by a failing command at line $LINENO"' ERR
. <(sed -n '/^# in_net N/,/^reset()/p' "$here/cluster-parted.sh")
CASES=${CASES:-mixed stops unread alone crash}      # mixed first: it begins with the older node
case $CASES in *mixed*) export IMAGE1=$OLD_IMAGE ;; esac
rig_env
rig_up
accounts w1 w2 w3 r1 r2 r3 >/dev/null
well() { on "$1" status >"$work/status$1" 2>&1; }
wells() { local n; for n; do well $n || return 1; done; }
apart() { local n; for n; do ! well $n && grep "serves apart from" "$work/status$n" >/dev/null || return 1; done; }
# went N: how often node N has restarted to join others, by its own log
went() { "$ENGINE" logs "$(box $1)" 2>&1 | grep -c "ejabberd@ejabberd$1.\{0,1\} restarts, to join" || true; }
counted() { "$ENGINE" exec "$(box $1)" cat /opt/ejabberd/database/cluster_check.restarts 2>/dev/null || true; }
signs_in() { x send ejabberd$1 5223 "w$1@$DOMAIN" "secret-w$1" "r$1@$DOMAIN" hello >/dev/null 2>&1; }
steady() { wait_for "$1" wells "${@:2}" && sleep 22 && wells "${@:2}"; }

for case in $CASES; do
    echo "--- $case"
    case $case in
    mixed)
        reset 3; sleep 45
        check "mixed: nodes 2 and 3 say that they serve apart" apart 2 3
        sleep 90
        check "mixed: two minutes later nobody has restarted ($(went 2), $(went 3))" [ "$(went 2)$(went 3)" = 00 ]
        check "mixed: people sign in on each node" eval 'signs_in 1 && signs_in 2 && signs_in 3'
        stop_node 1; export IMAGE1=$IMAGE; start_node 1; t=$(date +%s)
        check "mixed: node 1 updated, they become one" steady 300 1 2 3
        echo "      after $(($(date +%s) - t)) s; restarts: node 1 $(went 1), node 2 $(went 2), node 3 $(went 3)"
        check "mixed: node 1 has it in its log who restarted" eval '"$ENGINE" logs "$(box 1)" 2>&1 | grep "ejabberd@ejabberd[23].\{0,1\} restarts, to join" >/dev/null'
        line=$("$ENGINE" logs "$(box 1)" 2>&1 | grep -A3 "restarts, to join" | head -4 | sed 's/\x1b\[[0-9;]*m//g' || true); sed 's/^/      node 1: /' <<<"$line"
        ;;
    stops)
        was="$(went 1) $(went 2) $(went 3) $(counted 1)$(counted 2)$(counted 3)"
        stop_node 2; sleep 40; check "stops: node 2 stopped by hand, the others are well" wells 1 3
        start_node 2; check "stops: started again, all are well" steady 90 1 2 3
        kill_node 3; sleep 40; check "stops: node 3 killed, the others are well" wells 1 2
        start_node 3; check "stops: started again, all are well" steady 90 1 2 3
        on 2 restart >/dev/null 2>&1 || true; sleep 5; wait_for 60 on 2 started >/dev/null 2>&1 || true
        check "stops: ejabberdctl restart on node 2, all are well" steady 90 1 2 3
        check "stops: none of it counts as a restart to join" [ "$(went 1) $(went 2) $(went 3) $(counted 1)$(counted 2)$(counted 3)" = "$was" ]
        ;;
    unread)
        for n in 2 3; do "$ENGINE" exec "$(box $n)" sh -c 'echo "[1," > /opt/ejabberd/database/cluster_check.restarts'; done
        a="$(went 2) $(went 3)"; reset 3; sleep 100
        check "unread: a file that cannot be read, nobody restarts" [ "$(went 2) $(went 3)" = "$a" ]
        check "unread: somebody says that it serves apart" eval '! wells 1 2 3'
        for n in 2 3; do "$ENGINE" exec "$(box $n)" rm /opt/ejabberd/database/cluster_check.restarts; done
        check "unread: the file gone, they become one" steady 300 1 2 3
        ;;
    alone)
        for n in 1 2 3; do "$ENGINE" exec "$(box $n)" rm -f /opt/ejabberd/database/cluster_check.restarts; done
        stop_node 1; sleep 25; check "alone: two nodes, well" wells 2 3
        a=$(went 3)
        # (the wall stands ready in node 3's network and goes up as its log says that it has stopped: it is back in 2 s)
        cat >"$work/wall.nft" <<N
table inet parted {
    chain in  { type filter hook input priority 0; ip saddr { $(others 3) } drop; }
    chain out { type filter hook output priority 0; ip daddr { $(others 3) } drop; }
}
N
        rm -f "$work/cut"
        "$ENGINE" logs -f --since 0s "$(box 3)" 2>&1 | in_net 3 awk -v nft="nft -f $work/wall.nft" -v mark="$work/cut" '
            /ejabberd3.? restarts, to join/ { on = 1 }
            on && index($0, "is stopped in the node") { system(nft); print > mark; exit }' &
        watcher=$!; sleep 2; reset 3
        wait_for 300 [ -s "$work/cut" ] || true; kill $watcher 2>/dev/null || true; t=$(date +%s)
        check "alone: node 3 restarts, and is cut off as it does" eval '[ -s "$work/cut" ] && [ "$(went 3)" = $((a + 1)) ]'
        sleep 20; check "alone: 20 s later it does not serve yet" eval '! on 3 status running 2>&1 | grep "is running in that node" >/dev/null'
        wait_for 120 eval 'on 3 status running 2>&1 | grep "is running in that node" >/dev/null' || true
        check "alone: it serves alone after $(($(date +%s) - t)) s, and signs people in; so does node 2" eval 'signs_in 3 && signs_in 2'
        no_wall 3; sleep 60
        check "alone: the wire is back, and they say that they serve apart" eval '! wells 2 3'
        check "alone: it does not restart again before ten minutes are over" [ "$(went 3)" = $((a + 1)) ]
        t=$(date +%s); check "alone: then they become one" steady 780 2 3
        check "alone: by one restart more ($(($(date +%s) - t)) s; $(went 3) in all, node 2 $(went 2))" [ "$(went 3)" = $((a + 2)) ]
        start_node 1; check "alone: node 1 back, all are well" steady 90 1 2 3
        ;;
    crash)
        printf 'hosts: [a.test]\nlisten: []\nmodules: {}\n' >"$work/min.yml"; chmod 644 "$work/min.yml"
        "$ENGINE" run -d --name "$COMPOSE_PROJECT_NAME-crash" --network none -v "$work/min.yml:/opt/ejabberd/conf/ejabberd.yml:ro,Z" \
            --tmpfs /opt/ejabberd/database:mode=0555 "$IMAGE" >/dev/null
        ended() { [ "$("$ENGINE" inspect -f '{{.State.Running}}' "$COMPOSE_PROJECT_NAME-crash")" = false ]; }
        wait_for 60 ended || true
        check "crash: a directory for Mnesia that cannot be written ends the container" ended
        ended || "$ENGINE" logs --tail 15 "$COMPOSE_PROJECT_NAME-crash" 2>&1 | cut -c1-200
        "$ENGINE" rm -fv "$COMPOSE_PROJECT_NAME-crash" >/dev/null 2>&1 || true
        ;;
    esac
done
hooks_whole "$ENGINE" exec "$(box 1)"
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
