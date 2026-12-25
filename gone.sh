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
_who=make
gone_parts write
