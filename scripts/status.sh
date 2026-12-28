#!/bin/sh
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# make status's lines about the parts: what a part says of itself while it runs, beside
# compose's list of the containers. A part that has something to say has it in
# components/<name>/status.sh, a function <name>_status, which gets the compose command
# and prints a line that begins with `ok`, `WRONG` or `--`; it fails when it is WRONG.
#
#   DOMAIN=<domain> scripts/status.sh COMPOSE...
set -eu
: "${DOMAIN:?}"
here=$(cd "$(dirname "$0")/.." && pwd)
state=$here/state/$DOMAIN
. "$here/scripts/frame.sh"
rc=0
for c in $(components); do
    [ -f "$here/components/$c/status.sh" ] || continue
    was_on "$c" && ! has_word "$c" $(saved compose.env PARTS_ELSEWHERE || :) || continue
    . "$here/components/$c/status.sh"
    "${c}_status" "$@" || rc=1
done
exit $rc
