#!/bin/sh
# make status's and make check's look at a cluster (MODE=cluster): does this
# host's node see every node it knows running. Hosts that lose each other
# stay parted, each side serving on the one database, and nothing else says
# so: `ejabberdctl list_cluster` on either side lists what runs there and
# ends with 0.
#
#   cluster.sh < the output of `ejabberdctl list_cluster_detailed`
#
# That list has a line for every node this one knows, running or not: the
# node's name (in quotes when it is an address), then true or false, then
# more; a running node's entry goes on over a second line. A node taken out
# with make leave or make forget is no longer known and no longer listed.
# Exit status 1, with a line for each, when a known node does not run.
set -eu
bad=0
while read -r node runs _; do
    case $node in "'ejabberd@"*|ejabberd@*) ;; *) continue ;; esac
    node=$(printf '%s' "$node" | tr -d "'")
    case $runs in
        true) echo "ok     the node $node runs, as this host's node sees it" ;;
        false) bad=1
            echo "WRONG  the node $node is known to this host's node and does not run for it: it is stopped, or the hosts lost each other. Each side then serves alone on the one database; restart the node that stands alone" ;;
    esac
done
exit $bad
