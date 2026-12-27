#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# The telephone beside a cluster of three ejabberd nodes: one gateway, which
# is connected to one node and goes over to another when that one dies.
# Calls with sound out and in, for people on the gateway's node and on the
# others; the gateway's node killed in two running calls; the next calls; a
# node that vanishes without a word, as a host without power does.
#
#   tests/sip-cluster.sh [IMAGE]     APUSHD_IMAGE, SIP_IMAGE, LIBTACKY (as tests/sip.sh)
#
# The rig is tests/cluster-rig.sh's with tests/compose.cluster-sip.yaml. What
# the hosts of a real cluster have and this has not: published ports and the
# name `nodes` from make env (tests/component.sh looks at both).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
. "$here/sip/calls.sh"
DOMAIN=sip3.test
. "$here/cluster-rig.sh"
export LIBTACKY=${LIBTACKY:?a libtacky tree with dist/ and _build/ext built} SIP_IMAGE=${SIP_IMAGE:?} SUBNET=${SUBNET:-10.98.78}
export DEVICE_IMAGE=${DEVICE_IMAGE:-localhost/libtacky-build:linux} OPERATOR_IMAGE=${OPERATOR_IMAGE:-localhost/anotherim-sip-operator:1}
export COMPOSE_FILE=$COMPOSE_FILE:$here/compose.cluster-sip.yaml
id() { echo "$COMPOSE_PROJECT_NAME-$1-1"; }
"$ENGINE" image inspect "$OPERATOR_IMAGE" >/dev/null 2>&1 ||
    "$ENGINE" build --ulimit nofile=1024:4096 -t "$OPERATOR_IMAGE" -f "$here/sip/operator.Dockerfile" "$here/sip" >/dev/null
on_exit rig_cleanup
trap 'echo "stopped by a failing command at line $LINENO"' ERR

rig_env WITH_SIP=1 SIP_IMAGE="$SIP_IMAGE" SIP_IP=$SUBNET.50 SIP_TRUNK=operator SIP_USER=trunkuser SIP_PASSWORD='op3rator&<secret>' SIP_TRANSPORT=udp
echo SIP_NEAR=1 >> "$state/sip/env"      # the company played here is a container beside the gateway
authority "$state/rigca" "$DOMAIN" "DNS:$DOMAIN,DNS:conference.$DOMAIN,DNS:push.$DOMAIN,DNS:upload.$DOMAIN"
cat "$state"/rigca/cert.pem "$state"/rigca/key.pem > "$state/certs/server.pem"; chmod 0644 "$state/certs/server.pem"
printf '%s\n' "alice@$DOMAIN +37251234567 +372 2 60" "bob@$DOMAIN +37251234568 +372 1 60" > "$state/sip/table/people"
rig_up
accounts alice bob >/dev/null
# started anew once the people have accounts: it asks each person once to be a contact
compose restart -t 15 sip >/dev/null 2>&1
trap - ERR
set +e    # a step that fails is a red check, not the end

ON=1      # the node that is asked
here_now() { part_on "sip.$DOMAIN" $ON; }                             # the node(s) the gateway is connected to
one() { [[ $(here_now) =~ ^[123]$ ]]; }
moved() { local n; n=$(here_now); [[ $n =~ ^[123]$ ]] && [ "$n" != "$1" ]; }     # moved FROM
other() { local n; for n in 1 2 3; do case " $* " in *" $n "*) ;; *) echo $n; return ;; esac; done; }   # a node that is none of these
sign_in() {   # sign_in NAME USER NODE [new]: the device there; new: the gateway becomes a contact of its person
    serve "$1" "$2" "ejabberd$3" || { echo "FAIL  $1 does not sign in at node $3"; fail=1; "$ENGINE" exec "$(id device)" tail -5 "/tmp/$1.log"; }
    [ "${4:-}" != new ] || { check "$2 is asked to be a contact" wait_for 30 dev "$1" asked 1; dev "$1" approve "sip.$DOMAIN" >/dev/null; }
}
call_in() {   # call_in WHAT NAME NUMBER: the company calls, NAME answers
    dev "$2" forget >/dev/null; company_calls "$3"
    check "$1: it rings" ends "$2" Incoming 20; dev "$2" accept >/dev/null
    check "$1: the call is up" ends "$2" Active 20
}
call_out() { rings "$2" 0001; check "$1: the call is up" ends "$2" Active 30; }

check "the gateway is connected to one node" wait_for 60 one
check "registered at the company" wait_for 60 registered
g=$(here_now); a=$(other "$g")
echo "      the gateway is at node $g, alice at node $a, bob at node $g"
sign_in phone alice "$a" new; sign_in bobs bob "$g" new

echo "--- calls across the nodes"
call_out "out, from another node" phone; both_ways "out, from another node" phone
dev phone hangup >/dev/null; over "out, from another node"
call_in "in, to the gateway's node" bobs +37251234568; both_ways "in, to the gateway's node" bobs
dev bobs hangup >/dev/null; over "in, to the gateway's node"
call_in "in, to another node" phone +37251234567; both_ways "in, to another node" phone
dev phone hangup >/dev/null; over "in, to another node"

echo "--- the gateway's node is killed in two calls"
call_in "bob on that node" bobs +37251234568
call_out "alice on another" phone
ON=$a; t=$SECONDS; kill_node "$g"
sleep 3
check "killed: she hears the company" hears phone
check "killed: the company hears her" company_hears
check "killed: the gateway is at another node within a minute" wait_for 60 moved "$g"
echo "      after $((SECONDS - t)) s, at node $(here_now)"
check "killed: her call goes on with sound" hears phone
dev phone hangup >/dev/null
check "killed: she hangs up: over for her" gone phone 10
dev bobs hangup >/dev/null
check "killed: he hangs up, and his server is dead: the company is let go within 75 s" wait_for 75 silent
b=$(other "$g" "$a"); sign_in bobs2 bob "$b"
call_out "the next call out" phone; both_ways "the next call out" phone
dev phone hangup >/dev/null; over "the next call out"
call_in "the next call in, he is at node $b now" bobs2 +37251234568; both_ways "the next call in" bobs2
dev bobs2 hangup >/dev/null; over "the next call in"
start_node "$g"; wait_for 120 all_three
check "the node is back, and the gateway is at one node" one

echo "--- its node vanishes without a word"
g=$(here_now)
phone=phone      # (another device of hers, when hers is at that node: a second start would find its store in use)
[ "$a" != "$g" ] || { a=$(other "$g"); phone=phone2; sign_in phone2 alice "$a"; }
call_out "vanished: before" $phone
ON=$a; t=$SECONDS; vanish_node "$g"
sleep 5; check "vanished: the sound goes on" hears $phone
# the company hangs up while the gateway talks to nobody: she must not be left in the call
ast "channel request hangup all" >/dev/null
check "vanished: the company hangs up in the gap: her phone is out of the call within 100 s" gone $phone 100
echo "      after $((SECONDS - t)) s"
# (the nodes wait for net_ticktime, 60 s and up to a quarter more, before they take the gateway's name in anew)
left=$((t + 100 - SECONDS)); [ $left -ge 1 ] || left=1
check "vanished: the gateway is at another node within 100 s" wait_for $left moved "$g"
echo "      after $((SECONDS - t)) s"
compose logs --no-log-prefix sip 2>&1 | tail -4 | cut -c1-150 | sed 's/^/      /'
call_out "vanished: the next call out" $phone; both_ways "vanished: the next call out" $phone
dev $phone hangup >/dev/null; over "vanished: the next call out"
check "one gateway at one node" one
echo "--- a second gateway"
twice() { "$root/scripts/once.sh" "$state" "$ENGINE" exec -i "$(box "$a")"; }
check "one gateway: once.sh says ok" eval 'twice | grep "^ok " >/dev/null'
c=$(other "$g" "$(here_now)"); x appserver "ejabberd$c" 5353 "sip.$DOMAIN" "$(own SIP_COMPONENT)" 60 >"$work/second" 2>&1 & bg_pids+=($!)
check "a second one connects at node $c: once.sh says WRONG, and which" wait_for 20 eval 'grep -q "^WRONG  sip.$DOMAIN is connected twice" <<<"$(twice)"'
[ $fail = 0 ] || { echo "      the stand-in said:"; tail -5 "$work/second" | cut -c1-200; twice; }
[ $fail = 0 ] || { echo "--- the gateway's log"; compose logs --no-log-prefix sip 2>&1 | tail -40 | cut -c1-200; }
exit $fail
