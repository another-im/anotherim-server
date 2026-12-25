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
# And a state directory an older tree wrote (up to 20261225.1: the parts
# shared the server's network, and their files name the loopback) is not
# started by this one before make env has written it anew.
# The Makefile runs this with DOMAIN and ENGINE.
set -eu
: "${DOMAIN:?}" "${ENGINE:?}"
here=$(cd "$(dirname "$0")" && pwd)
state=$here/state/$DOMAIN
. "$here/frame.sh"
die() { echo "make up: $*" >&2; exit 1; }
SERVER=$(saved compose.env SERVER || echo ejabberd)
image=$(saved compose.env IMAGE)
case :$(saved compose.env COMPOSE_FILE): in
    *:compose.no-apushd.yaml:*) ;;
    *) ! grep -q '"serverHostname": "127.0.0.1"' "$state/apushd/settings.json" 2>/dev/null ||
        die "state/$DOMAIN was written by an older release's tree (up to 20261225.1), where the parts looked for the server on another address. Run make env DOMAIN=$DOMAIN IP=<its address> first: it keeps every setting. Then make up. Nothing was stopped" ;;
esac
getall "$here/$SERVER/server" knows | while read -r setting file word; do
    if [ "$setting" = - ]; then    # needed always, by this tree's compose files
        rc=0; "$ENGINE" run --rm --entrypoint grep "$image" -q -e "$word" "$file" || rc=$?
        [ $rc = 0 ] || [ $rc = 1 ] || die "the image $image cannot be asked whether it goes with this tree (see above: is it here, does the registry answer?). Nothing was stopped"
        [ $rc = 0 ] ||
            die "the image $image is older than this tree (its $file has no $word): the parts could not reach it. Use an image made from this tree or a later one (make env DOMAIN=$DOMAIN IP=... IMAGE=...; make image SERVER=$SERVER), or that image's own tree"
        continue
    fi
    value=$(saved compose.env "$setting" || saved settings.env "$setting") || continue
    [ ${#value} -le 40 ] || value="$(printf %.40s "$value")..."
    "$ENGINE" run --rm --entrypoint grep "$image" -q -e "$word" "$file" ||
        die "$setting=$value is set, and the image $image does not know that setting (its $file has no $word): it would run as if it were not set. Use an image made from this tree or a later one (make image${SERVER:+ SERVER=$SERVER}, or a newer one from the registry), or take the setting back ($([ "$setting" = RESERVED_NAMES ] && echo "move $state/reserved-names away, then make env" || echo "make env DOMAIN=$DOMAIN IP=... $setting=$([ "$setting" = FEDERATION ] && echo on)"))"
done
