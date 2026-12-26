#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# A message on its way to somebody whose node dies, on the three nodes of
# tests/compose.cluster-test.yaml (sm_confirm_delivery,
# ejabberd/patches/ejabberd/22-sm-confirm-delivery.patch).
#
#   tests/cluster-frozen.sh [IMAGE]     ROUNDS=3
#
# What a kill does by chance is made certain: the process of bob's session on
# node 2 is held still, so that what comes for him waits in its queue; ann on
# node 1 writes twice and is told that the server has it; then
#   killed   node 2 is killed: both are in his archive, once each, all the
#            same; in the first round these are the first messages there are
#   thawed   the session goes on: both are in his archive, once each, and
#            node 1 keeps nothing more
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
DOMAIN=frozen3.test
. "$here/cluster-rig.sh"
on_exit rig_cleanup
trap 'echo "stopped by a failing command at line $LINENO"' ERR
rig_env
rig_up
accounts ann bob >/dev/null
erl() { erl_eval "$1" 2>/dev/null <<<"$2"; }
resources() { erl "$1" "length(ejabberd_sm:get_user_resources(<<\"bob\">>, <<\"$DOMAIN\">>))."; }
# hold SECONDS: bob's session takes nothing off its queue for so long
hold() { erl 2 "P = ejabberd_sm:get_session_pid(<<\"bob\">>, <<\"$DOMAIN\">>, hd(ejabberd_sm:get_user_resources(<<\"bob\">>, <<\"$DOMAIN\">>))), spawn(fun() -> erlang:suspend_process(P), receive after $1 * 1000 -> ok end end), node(P)."; }
# rows USER MARK: how many of the messages MARK are in USER's archive
rows() { sql "select count(*) from archive where username = '$1' and xml like '%$2%'"; }
kept() { erl 1 "length(ets:match(sm_handovers, {'\$1', '_', '_', '_', '_'}))."; }
for i in $(seq "${ROUNDS:-3}"); do
    for case in killed thawed; do
        mark=frz-$case-$i-
        x recv ejabberd2 5223 "bob@$DOMAIN" secret-bob 60 >"$work/recv" 2>&1 & bg_pids+=($!)
        wait_for 20 eval '[[ "$(resources 1)" == *"{ok, 1}"* ]]' || echo "bob is not there"
        [ $case = thawed ] && t=12 || t=600
        held=$(hold $t)
        x send ejabberd1 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" "${mark}a" "${mark}b" >"$work/send" 2>&1 || cat "$work/send"
        check "$case $i: bob's session on node 2 held still, two messages in ann's archive and none in his yet" \
            eval '[[ $held == *ejabberd2* || $held == *ejabberd@* ]] && [ "$(rows ann $mark)" = 2 ] && [ "$(rows bob $mark)" = 0 ]'
        if [ $case = killed ]; then
            kill_node 2
            wait_for 30 eval '[ "$(rows bob $mark)" -ge 2 ]' || true
            check "killed $i: node 2 killed, both are in bob's archive, once each ($(rows bob "$mark"))" [ "$(rows bob "$mark")" = 2 ]
            start_node 2
            wait_for 60 all_three || echo "the three are not together"
        else
            wait_for 30 eval '[ "$(rows bob $mark)" -ge 2 ]' || true
            check "thawed $i: it goes on, both are in his archive, once each ($(rows bob "$mark"))" [ "$(rows bob "$mark")" = 2 ]
            check "and node 1 keeps nothing more" eval '[[ "$(kept)" == *"{ok, 0}"* ]]'
            on 2 kick_user bob "$DOMAIN" >/dev/null 2>&1 || true
        fi
        wait_for 20 eval '[[ "$(resources 1)" == *"{ok, 0}"* ]]' || true
    done
done
hooks_whole "$ENGINE" exec "$(box 1)"
[ $fail = 0 ] && echo "all checks pass"
exit $fail
