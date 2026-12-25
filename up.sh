#!/bin/sh
# make up's look before it starts anything: does the deployment's image
# know the settings the deployment relies on. A setting an image does not
# know is ignored by it without a word, and for one like FEDERATION=off the
# operator would believe the server closed while it is open.
#
# A server's description says how its image shows that it knows a setting:
#
#   knows=SETTING FILE WORD     the image knows SETTING when its FILE has WORD
#
# (ejabberd/server: FEDERATION, by S2S_ACCESS in its ejabberd.yml). For each
# such line whose SETTING the deployment has in compose.env or settings.env, the image is
# asked once (a container that runs grep and is gone). An image that does
# not know it: make up stops here, with the reason and the two ways out.
# With - in SETTING's place this tree needs it whatever is set.
#
# And the push service's settings of a deployment made before the parts had
# networks of their own (up to 20261225.1) name the server's address there,
# the loopback: it becomes the server's name (written into the same file,
# whose owner and mode count).
# The Makefile runs this with DOMAIN and ENGINE.
set -eu
: "${DOMAIN:?}" "${ENGINE:?}"
here=$(cd "$(dirname "$0")" && pwd)
state=$here/state/$DOMAIN
. "$here/frame.sh"
die() { echo "make up: $*" >&2; exit 1; }
SERVER=$(saved compose.env SERVER || echo ejabberd)
image=$(saved compose.env IMAGE)
getall "$here/$SERVER/server" knows | while read -r setting file word; do
    if [ "$setting" = - ]; then    # needed always, by this tree's compose files
        "$ENGINE" run --rm --entrypoint grep "$image" -q -e "$word" "$file" ||
            die "the image $image is older than this tree (its $file has no $word): the parts could not reach it. Use an image made from this tree or a later one (make env DOMAIN=$DOMAIN IP=... IMAGE=...; make image SERVER=$SERVER), or that image's own tree"
        continue
    fi
    value=$(saved compose.env "$setting" || saved settings.env "$setting") || continue
    [ ${#value} -le 40 ] || value="$(printf %.40s "$value")..."
    "$ENGINE" run --rm --entrypoint grep "$image" -q -e "$word" "$file" ||
        die "$setting=$value is set, and the image $image does not know that setting (its $file has no $word): it would run as if it were not set. Use an image made from this tree or a later one (make image${SERVER:+ SERVER=$SERVER}, or a newer one from the registry), or take the setting back ($([ "$setting" = RESERVED_NAMES ] && echo "move $state/reserved-names away, then make env" || echo "make env DOMAIN=$DOMAIN IP=... $setting=$([ "$setting" = FEDERATION ] && echo on)"))"
done
f=$state/apushd/settings.json
if grep -q '"serverHostname": "127.0.0.1"' "$f" 2>/dev/null; then
    new=$(sed "s/\"serverHostname\": \"127.0.0.1\"/\"serverHostname\": \"$SERVER\"/" "$f") && printf '%s\n' "$new" > "$f"
fi
