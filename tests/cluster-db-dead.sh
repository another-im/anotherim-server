#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# Three nodes, and the host of their PostgreSQL gone without a word: every
# packet to it and from it is dropped, first one node's alone, then all.
#
#   tests/cluster-db-dead.sh [IMAGE]    MINUTES=4 is how long it is gone for all
#
# Checked: no node takes itself for cut off or restarts for it, by cluster_check's
# judgement (ejabberd/patches/ejabberd/29, 31) or otherwise; the three go on listing each
# other; the connections to the dead host are not held (patches/p1_pgsql/01); the
# host back, each node signs people in again by itself; and who is signed in and does nothing stays in.
# Needs nft, ss and nsenter on the host.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
DOMAIN=dbdead.test
. "$here/cluster-rig.sh"
on_exit rig_cleanup
trap 'echo "stopped by a failing command at line $LINENO"' ERR
rig_env
rig_up
accounts w1 w2 w3 >/dev/null
nodes="1 2 3"
in_net() {  # in_net CONTAINER COMMAND...: in its network
    local pid; pid=$("$ENGINE" inspect -f '{{.State.Pid}}' "$1"); shift
    as_root nsenter -t "$pid" -n "$@"
}
wall() { in_net "$1" nft 'add table inet gone; add chain inet gone in { type filter hook input priority 0; tcp sport 5432 drop; tcp dport 5432 drop; }; add chain inet gone out { type filter hook output priority 0; tcp sport 5432 drop; tcp dport 5432 drop; }'; }
no_wall() { in_net "$1" nft delete table inet gone; }
held() { in_net "$(box "$1")" ss -Htn state established '( dport = :5432 )' | wc -l; }
none_held() { local n; for n in $1; do [ "$(held $n)" = 0 ] || return 1; done; }
pg=$(compose ps -q postgres)
ran() { local n; for n in $nodes; do "$ENGINE" inspect -f '{{.State.StartedAt}} {{.RestartCount}}' "$(box $n)"; done; }
vm() { local n; for n in $nodes; do echo "erlang:system_info(creation)." | erl_eval $n; echo; done; }     # (a restart inside the container)
said() { local n; for n in $nodes; do "$ENGINE" logs "$(box $n)" 2>&1 | grep -E "@ejabberd_cluster_check:" | sed "s/^/ejabberd$n: /" || true; done; }
signs_in() {    # signs_in N: at node N, with nobody in its memory
    on $1 clear_cache >/dev/null 2>&1 || true
    grep "^at once: 12 accepted" <<<"$(x atonce ejabberd$1 5223 "w$1@$DOMAIN" secret-w$1 12 2>&1)" >/dev/null
}
together() {    # how many of those signed in, one at each node, the first node knows
    local n; for n in $nodes; do echo "length(ejabberd_sm:get_user_resources(<<\"p$n\">>, <<\"$DOMAIN\">>))." | erl_eval 1; echo; done | grep -c '{ok, 1}' || true
}
whole() {   # whole WHAT
    check "$1: the three nodes list each other" all_three
    check "$1: no node has restarted" [ "$(ran; vm)" = "$since" ]
    out=$(said); [ -z "$out" ] || sed 's/^/      /' <<<"$out"
    check "$1: no node takes itself for cut off" [ -z "$out" ]
}
accounts p1 p2 p3 >/dev/null
for n in $nodes; do
    "$ENGINE" run -d --name "$COMPOSE_PROJECT_NAME-p$n" --network "$net" -v "$here/xmpp-client.py:/c.py:ro,z" "$PYTHON_IMAGE" python3 -c "
import importlib.util, time
spec = importlib.util.spec_from_file_location('c', '/c.py'); c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
s = c.Session('ejabberd$n', 5223, 'p$n@$DOMAIN', 'secret-p$n'); s.s.write('<presence/>')
while True:     # (who does not answer the server's pings is put out)
    e = s.s.read(3600)
    if e is not None and e.tag == '{jabber:client}iq' and e.get('type') == 'get': s.s.write('<iq type=\\'result\\' id=\\'%s\\' to=\\'%s\\'/>' % (e.get('id'), e.get('from')))" >/dev/null
done
wait_for 60 eval '[ "$(together)" = 3 ]' || true
check "one signed in at each node, seen from the first" [ "$(together)" = 3 ]
since=$(ran; vm)

wall "$(box 3)"
check "the database gone for node 3 alone: it holds none of its dead connections after 60 s ($(held 3) before)" wait_for 60 none_held 3
sleep 60
whole "gone for node 3 alone"
check "  the others sign people in" eval 'signs_in 1 && signs_in 2'
no_wall "$(box 3)"; t=$SECONDS
check "  back: node 3 signs people in by itself" wait_for 60 signs_in 3
echo "      after $((SECONDS - t)) s"

wall "$pg"
asked=; for n in $nodes; do x atonce ejabberd$n 5223 "w$n@$DOMAIN" secret-w$n 12 >/dev/null 2>&1 & asked="$asked $!"; done; wait $asked || true
check "the host of the database gone: no node holds a dead connection after 60 s" wait_for 60 none_held "$nodes"
sleep $((${MINUTES:-4} * 60))
whole "gone for ${MINUTES:-4} minutes"
# (signs_in has emptied the servers' memory: the server's ping must not wait for a privacy list, 37-privacy-own-server.patch)
n=$(together); check "  who is signed in and does nothing stays in: $n of three" [ "$n" = 3 ]
no_wall "$pg"; t=$SECONDS
for n in $nodes; do check "  back: node $n signs people in by itself" wait_for 60 signs_in $n; done
echo "      after $((SECONDS - t)) s"
whole "afterwards"
exit "$fail"
