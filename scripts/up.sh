#!/bin/sh
# make up's look before it starts anything: does the deployment's image
# know the settings the deployment relies on. A setting an image does not
# know is ignored by it without a word, and for one like ENABLE_FEDERATION=no the
# operator would believe the server closed while it is open.
#
# A server's description says how its image shows that it knows a setting:
#
#   knows=SETTING FILE WORD     the image knows SETTING when its FILE has WORD
#   knows=SETTING=VALUE FILE WORD   the same, asked when SETTING has that VALUE alone
#
# (ejabberd/server: ENABLE_FEDERATION, by S2S_ACCESS in its ejabberd.yml). For each
# such line whose SETTING the deployment has in compose.env or settings.env, the image is
# asked once (a container that runs grep and is gone). An image that does
# not know it: make up stops here, with the reason and the two ways out.
# With - in SETTING's place this tree needs it whatever is set.
#
# And a state directory from before 202612.1 is not started (frame.sh).
#
# A part says the same of its own image, for whatever version it needs:
#
#   image_has=FILE WORD WHY     its image is refused when FILE has no WORD, being WHY
#
# and may have a hook <part>_up in components/<part>/up.sh: what is to be
# looked at once more before the containers are touched.
# The Makefile runs this with DOMAIN and ENGINE.
set -eu
: "${DOMAIN:?}" "${ENGINE:?}"
here=$(cd "$(dirname "$0")/.." && pwd)
state=$here/state/$DOMAIN
. "$here/scripts/frame.sh"
die() { echo "make up: $*" >&2; exit 1; }
no=$(not_offered); [ -z "$no" ] || die "$no. Nothing was stopped"
SERVER=$(saved compose.env SERVER || echo ejabberd)
image=$(saved compose.env IMAGE)
project=${COMPOSE_PROJECT_NAME:-$(saved compose.env COMPOSE_PROJECT_NAME)}
old=$(before_202612); [ -z "$old" ] || die "$old. Nothing was stopped"
[ ! -f "$state/importing" ] || [ -f "$state/imported" ] || die "an import into $DOMAIN was broken off: the make setup command it was begun with, once more (docs/migrate.md). Nothing was started"
both=$(both_rooms); [ -z "$both" ] || die "$(both_words "$both"). Nothing was stopped"
[ "$(saved compose.env PUSH_SERVICE || :)" != apushd-public ] || die "$push_gone: make env DOMAIN=$DOMAIN IP=<its address> PUSH_SERVICE=apushd, then make up. Nothing was stopped"
back() {    # back SETTING: it given as it is by default
    case $1 in
        WITH_*) echo "$1=no" ;; ENABLE_FEDERATION) echo "$1=yes FEDERATION_DOMAINS=" ;; CAPTCHA_TYPE) echo "$1=pow" ;;
        SSO_PROVIDER) echo WITH_SSO=no ;; DOMAINS) echo "$1=$DOMAIN" ;; *) echo "$1=" ;;
    esac
}
getall "$here/$SERVER/server" knows | while read -r setting file word; do
    if [ "$setting" = - ]; then    # needed always, by this tree's compose files and settings
        rc=0; "$ENGINE" run --rm --entrypoint grep "$image" -q -e "$word" "$file" || rc=$?
        [ $rc = 0 ] || [ $rc = 1 ] || die "the image $image cannot be asked whether it goes with this tree (see above: is it here, does the registry answer?). Nothing was stopped"
        [ $rc = 0 ] ||
            die "the image $image is older than this tree (its $file has no $word): it would not do what the settings of this tree say. Use an image made from this tree or a later one (make env DOMAIN=$DOMAIN IP=... IMAGE=...; make image SERVER=$SERVER), or that image's own tree"
        continue
    fi
    only=; case $setting in *=*) only=${setting#*=} setting=${setting%%=*} ;; esac
    value=$(saved compose.env "$setting" || saved settings.env "$setting") || continue
    [ -z "$only" ] || [ "$value" = "$only" ] || continue
    case $setting in SIP) setting=WITH_SIP ;; MATRIGRAM) setting=WITH_MATRIX ;; esac      # (as they are asked for)
    [ ${#value} -le 40 ] || value="$(printf %.40s "$value")..."
    rc=0; "$ENGINE" run --rm --entrypoint grep "$image" -q -e "$word" "$file" || rc=$?
    [ $rc -le 2 ] || die "the image $image cannot be asked whether it knows $setting (see above: is it here, does the registry answer?). Nothing was stopped"
    [ $rc = 0 ] ||
        die "$setting=$(in_words "$setting" "$value") is set, and the image $image does not know that setting (its $file has no $word): it would run as if it were not set. Use an image made from this tree or a later one (make image${SERVER:+ SERVER=$SERVER}, or a newer one from the registry), or take the setting back ($([ "$setting" = RESERVED_NAMES ] && echo "move $state/reserved-names away, then make env" || echo "make env DOMAIN=$DOMAIN IP=... $(back "$setting")"))"
done
for c in $(components); do      # what a part has to look at before a start, on or not
    [ ! -f "$here/components/$c/env.sh" ] || . "$here/components/$c/env.sh"
    if was_on "$c" && ! has_word "$c" $(saved compose.env PARTS_ELSEWHERE || :); then
        pimage=$(img=$(cget "$c" image) && saved compose.env "$img") || pimage=
        [ -z "$pimage" ] || getall "$here/components/$c/component" image_has | while read -r file word why; do
            rc=0; "$ENGINE" run --rm --entrypoint grep "$pimage" -q -e "$word" "$file" || rc=$?
            [ $rc = 0 ] || [ $rc = 1 ] || [ $rc = 2 ] || die "the image $pimage cannot be asked whether it goes with this tree (see above: is it here, does the registry answer?). Nothing was stopped"
            [ $rc = 0 ] ||
                die "$(cget "$c" title): the image $pimage does not go with this tree: $why. This tree's: make env DOMAIN=$DOMAIN IP=... $(cget "$c" image)=$(part_image "$c" || echo '<image>')"
        done
        [ ! -f "$here/components/$c/up.sh" ] || . "$here/components/$c/up.sh"
    fi
    hook "${c}_up"
done
