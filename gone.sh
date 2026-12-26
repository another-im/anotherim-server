#!/bin/sh
# Before every target of the Makefile that runs compose on a deployment
# (need_env, and check): a part this tree has no more goes out of state/<domain>/'s
# compose.env and settings.env, and the operator is told (frame.sh:
# gone_parts). Without this a deployment that had it could not even be
# stopped after an update of the tree: compose ends at a file it cannot find.
set -eu
: "${DOMAIN:?}"
here=$(cd "$(dirname "$0")" && pwd)
state=$here/state/$DOMAIN
. "$here/frame.sh"
no=$(not_offered); [ -z "$no" ] || { echo "make: $no. Nothing was changed" >&2; exit 1; }
_who=make
gone_parts write
# and a compose.env in the names of 202612.1 and .2 becomes one in the new names, which compose's files read
# (one from before 202612.1 stays as it is: it is refused)
if [ -n "$_old_state" ] && [ -z "$(before_202612)" ]; then
    new_names < "$state/compose.env" > "$state/compose.env.tmp"
    mv "$state/compose.env.tmp" "$state/compose.env"
    echo "make: state/$DOMAIN/compose.env has the settings' new names now (docs/settings.md)" >&2
fi
