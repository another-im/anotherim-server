# The mail side's look at make up, read by scripts/up.sh before any container is
# touched. A deployment of 0.0.6 that make env has taken over to 0.1
# (state/<domain>/deltagram/old-queue): make env found that gateway's queue
# empty, or was told to drop it, and the old one has run since; so it is
# looked at again. When mails wait there now and nobody said to drop them,
# nothing is changed while the deployment runs. When it does not (a backup or
# make down took it away), it comes up all the same, chat first: the new
# gateway alone waits, since it does not start over them; and so it is at
# every make up after that, until the operator has chosen.
. "$here/components/deltagram/old-queue.sh"
deltagram_up() {
    dg_mark=$state/deltagram/old-queue
    [ -f "$dg_mark" ] || return 0
    dg_was=$(sed -n 1p "$dg_mark") dg_drop=$(sed -n 2p "$dg_mark")
    [ "${DROP_OLD_QUEUE:-}" != 1 ] || dg_drop=drop
    if ! "$ENGINE" volume inspect "${project}_deltagram" >/dev/null 2>&1; then
        die "this deployment ran $dg_was, and its volume ${project}_deltagram, with the users' store, is not here: 0.1 would start with an empty one. Restore it (docs/update-backup.md), or, if there is nothing to keep, delete $dg_mark"
    fi
    dg_new=$(saved compose.env DELTAGRAM_IMAGE)
    # the images first, while the old gateway still runs
    for dg_i in "$dg_new" "$(saved compose.env MAILHOST_IMAGE || :)" "$(saved compose.env WEBMAIL_IMAGE || :)"; do
        [ -z "$dg_i" ] || "$ENGINE" image inspect "$dg_i" >/dev/null 2>&1 || "$ENGINE" pull -q "$dg_i" >/dev/null ||
            die "the image $dg_i is not here and cannot be fetched: nothing was changed, and the old gateway goes on"
    done
    # is the old gateway's container there (the new one, waiting, has the new image)?
    dg_there=$("$ENGINE" ps -a --filter "label=com.docker.compose.project=$project" --filter "label=com.docker.compose.service=deltagram" --format '{{.Image}}' 2>/dev/null | grep -vxF "$dg_new" | head -1) || dg_there=
    if dg_queue "$project" "$dg_new" ${dg_drop:+-drop-old-queue}; then
        rm -f "$dg_mark"
        [ -z "$dg_ran" ] || [ -z "$dg_there" ] || echo "make up: mail: the old gateway ($dg_was) is stopped, its queue is empty; the new one takes its place" >&2
        return 0
    fi
    dg_ways="make up DOMAIN=$DOMAIN DROP_OLD_QUEUE=1 gives them up, once and for good, and logs each"
    if [ -n "$dg_there" ] && [ -n "$("$ENGINE" ps -q --filter "label=com.docker.compose.project=$project" --filter "label=com.docker.compose.service=$SERVER" 2>/dev/null)" ]; then
        dg_again
        [ -n "$dg_count" ] || die "the new gateway does not start on the old one's store, and nothing was changed: $(echo "$dg_said" | tail -3)"
        die "$dg_count still wait to be sent in the queue of $dg_was, and 0.1 cannot send them. Nothing was changed$([ -z "$dg_ran" ] || echo ", and the old gateway goes on sending"). Either run make up again later, when the queue is empty; or: $dg_ways"
    fi
    echo "make up: mail: WARNING: ${dg_count:-mails} still wait in the queue of $dg_was, which does not run any more. The server and everything else starts now; the new gateway waits, and Delta Chat with it, until you choose: $dg_ways; or bring back the backup from before make env, with the tree it was made with, and let the old gateway empty its queue" >&2
}
