#!/bin/sh
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# make status's and make check's second look at a cluster (ENABLE_CLUSTER=yes;
# the first is cluster.sh): does a part that may run on one host alone, MUX or
# a gateway, run on two? A host that was dead and comes back starts its old
# one again. ejabberd takes both and shares what comes between them, and
# tells neither.
#
#   scripts/once.sh STATE COMMAND...    COMMAND runs what follows it in a node's container
#
# Exit status 1, with a line for each, when a name has two.
set -eu
state=$1; shift
# the names of their listeners, but push.<domain>: apushd runs beside every node
names=$(sed -n '/^EJABBERD_MACRO_PUSH_COMPONENT=/d; s/^EJABBERD_MACRO_[A-Z]*_COMPONENT={//p' "$state/secrets.env" | grep -oE '[a-z0-9.-]+: \{password' | sed 's/:.*//' | sort -u)
[ -n "$names" ] || exit 0
ask="lists:flatten([io_lib:format(\"~s ~s;\", [D, lists:join(\" \", [atom_to_list(node(P)) || P <- Ps])]) ||
    D <- [$(for n in $names; do printf '<<"%s">>,' "$n"; done | sed 's/,$//')],
    Ps <- [[element(4, R) || R <- mnesia:dirty_read(route, D), is_pid(element(4, R))]], length(Ps) > 1])."
said=$(printf '%s\n' "$ask" | "$@" sh -c '. /opt/ejabberd/conf/ejabberdctl.cfg
    $(ls -d /opt/ejabberd-*/erts-*/bin)/erl_call -address "127.0.0.1:$ERL_DIST_PORT" -c "$(cat ~/.erlang.cookie)" -e' 2>/dev/null) || said=
case $said in
    '{ok, []}'|'{ok, ""}') echo "ok     no part that runs once is connected twice"; exit 0 ;;
    '{ok, "'*) ;;
    *) echo "       whether a part runs on two hosts cannot be seen from here: this host's node does not say"; exit 0 ;;
esac
printf '%s\n' "$said" | sed 's/^{ok, "//; s/"}$//' | tr ';' '\n' | while read -r name nodes; do
    [ -z "$name" ] || echo "WRONG  $name is connected twice, at the nodes $nodes: MUX or this gateway runs on two hosts, and each gets a share of what comes. On the host that is not to have it: make env ... ENABLE_CLUSTER_PARTS=no, make up (docs/cluster.md)"
done
exit 1
