#!/bin/sh
# Before every target of the Makefile that runs compose on a deployment
# (need_env, and check): a part this tree has no more goes out of state/<domain>/'s
# compose.env and settings.env, and the operator is told (frame.sh:
# gone_parts). Without this a deployment that had it could not even be
# stopped after an update of the tree: compose ends at a file it cannot find.
set -eu
: "${DOMAIN:?}"
here=$(cd "$(dirname "$0")/.." && pwd)
state=$here/state/$DOMAIN
. "$here/scripts/frame.sh"
no=$(not_offered); [ -z "$no" ] || { echo "make: $no. Nothing was changed" >&2; exit 1; }
_who=make
gone_parts write
# and a compose.env in the names of 202612.1 and .2 becomes one in the new names, which compose's files read,
# and one of up to 2026.12-4 names compose's files where they are now
# (one from before 202612.1 stays as it is: it is refused)
if [ -n "$_old_state" ] && [ -z "$(before_202612)" ]; then
    new_names < "$state/compose.env" > "$state/compose.env.tmp"
    grep -q '^COMPOSE_FILE=.' "$state/compose.env.tmp" ||
        { echo "make: $state/compose.env could not be written in the new names. It is as it was" >&2; exit 1; }
    mv "$state/compose.env.tmp" "$state/compose.env"
    # up to 2026.12-4 the further domains' MUX took the first one's service from a file that is elsewhere now (components/mux/env.sh)
    ! grep -q 'extends: {file: compose\.mux\.yaml' "$state/compose.rooms.yaml" 2>/dev/null ||
        sed -i '/^    ports: !reset \[\]$/d; s/^    extends: {file: compose\.mux\.yaml, service: mux}$/    image: ${MUX_IMAGE:?}\n    depends_on: [ejabberd, mux-tls]\n    environment: {MUX_HOST: ejabberd}\n    restart: unless-stopped/' "$state/compose.rooms.yaml"
    echo "make: state/$DOMAIN/compose.env has the settings' and compose files' new names now (docs/settings.md)" >&2
fi
