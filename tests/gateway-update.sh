#!/usr/bin/env bash
# The update of a deployment with the Telegram gateway on tackygram 0.6 to
# this release and tackygram 0.7, the way docs/update-backup.md gives it: the
# newer tree, make env with the server's new image, then the command make env
# prints for the gateway that is behind, then make up.
#
#   tests/gateway-update.sh [ejabberd|prosody|openfire]    OLD_IMAGE, IMAGE
#
# It begins with the tree of OLD_TREE (2026.12-10, by its commit, unless
# given) and OLD_IMAGE, the same release's, in a directory of its own, the
# gateway OLD_TACKYGRAM (0.6.6) on its fake Telegram. Before ann links her
# account, another app of hers has made her bookmarks' node to keep one
# item. Then this tree (what is committed or in the index) in its place, as
# git checkout does, and TACKYGRAM_IMAGE (this tree's own unless given).
#
# Checked: make env says the gateway is behind and prints the command; after
# it and make up ann is linked, with the same contacts and a chat both ways;
# she is asked nothing again and gets no invitation to a group; her groups are
# among her bookmarks, beside her own one, and the node keeps more than one
# item (the gateway raised it, pubsub#owner for that node alone).
# DOMAIN and COMPOSE_PROJECT_NAME place the run; KEEP=1 leaves it running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-ejabberd}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
DOMAIN=${DOMAIN:-gwupdate-$SERVER.test} IP=192.0.2.61
project anotherim-gwupdate-$SERVER
project_free
: "${OLD_IMAGE:?the older image of the server}" "${IMAGE:?}"
OLD_TREE=${OLD_TREE:-b1069039}   # 2026.12-10
OLD_TACKYGRAM=${OLD_TACKYGRAM:-dev.another.im/another-im/tackygram:0.6.6}
registry=$(sed -n 's/^REGISTRY ?= *//p' "$root/Makefile")
NEW_TACKYGRAM=${TACKYGRAM_IMAGE:-$(sed -n 's/^TACKYGRAM_IMAGE ?= *//p' "$root/Makefile" | sed "s#\$(REGISTRY)#$registry#")}
NEW_IMAGE=$IMAGE; unset IMAGE TACKYGRAM_IMAGE
new_tree=$(git -C "$root" write-tree)
work=$(mktemp -d "${TMPDIR:-/tmp}/gwupdate-tree.XXXXXX")
state=$work/state/$DOMAIN
place() {   # place TREE: that tree's files in $work, in place of the ones there; the deployment's own (state/) stay
    (cd "$work" && { ls -A | grep -vx state || true; } | xargs -r rm -r --)
    git -C "$root" archive "$1" | tar -x -C "$work"
}
place "$OLD_TREE"
cd "$work"

mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
client() { xmpp_client "container:$(compose ps -q "$SERVER")" "$@"; }
c() { local cmd=$1; shift; client "$cmd" localhost 5223 "$@" 2>&1 || true; }
has() { grep -qx -- "$1" <<<"$out"; }
show() { sed 's/^/      /' <<<"$out" | cut -c1-240; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: $work, project $COMPOSE_PROJECT_NAME"; return; fi
    [ ! -f "$state/compose.env" ] || COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env") compose down -v --remove-orphans >/dev/null 2>&1 || true
    [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"
    cd "$root"; rm -rf -- "$work" 2>/dev/null || as_root rm -rf -- "$work"
}
on_exit cleanup
case $SERVER in
    ejabberd)
        port=5350 settings=()
        account() { compose exec -T ejabberd ejabberdctl register ann "$DOMAIN" secret-ann >/dev/null; }
        overlay=$state/rig.yaml ;;
    prosody)
        settings=(SERVER=prosody)
        account() {
            local t; t=$(compose exec -T prosody prosodyctl shell invite create_account "$DOMAIN" 2>/dev/null | sed -n 's/.*preauth=\([A-Za-z0-9_-]*\).*/\1/p')
            c invitereg "$DOMAIN" ann secret-ann "$t" >/dev/null
        }
        overlay=$root/tests/compose.prosody.yaml:$root/tests/compose.prosody-tackygram.yaml ;;
    openfire)
        settings=(SERVER=openfire)
        account() { compose exec -T openfire openfirectl register ann secret-ann >/dev/null; }
        overlay=$root/tests/compose.openfire.yaml:$root/tests/compose.openfire-tackygram.yaml ;;
    *) echo "tests/gateway-update.sh: no server is called $SERVER"; exit 2 ;;
esac
up() {   # after make env: make up with the rig's overlays, until the gateway is granted
    export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$overlay:$("$root/tests/noports.sh" "$state")
    out=$(mk up 2>&1) || { show; return 1; }
    wait_for 240 granted
}
grants() { compose logs --no-log-prefix tackygram 2>/dev/null | grep -c "the server grants the roster" || true; }
granted() { [ "$(grants)" -ge 1 ]; }
image() { "$ENGINE" inspect -f '{{.Config.Image}}' "$(compose ps -q "$1" 2>/dev/null)" 2>/dev/null || true; }

out=$(mk env IP=$IP "${settings[@]}" IMAGE="$OLD_IMAGE" WITH_TACKYGRAM=yes TACKYGRAM_IMAGE="$OLD_TACKYGRAM" \
    TELEGRAM_API_ID=1 TELEGRAM_API_HASH=x PUSH_ENABLED=no 2>&1) || { show; exit 1; }
mk certs-selfsigned >/dev/null
[ "$SERVER" != ejabberd ] ||
    printf 'services:\n  ejabberd: {ports: !reset []}\n  tackygram:\n    command: [-data, /var/lib/tackygram, -host, ejabberd, -port, "5350", -engine-args, -fake]\n' > "$state/rig.yaml"
check "on $OLD_TREE ($OLD_IMAGE) with tackygram $OLD_TACKYGRAM: the gateway is connected and granted" up
account ann
out=$(c tgupdate link ann@$DOMAIN secret-ann)
show
check "ann's own bookmark, on a node that keeps one item; then she is linked, with contacts and a chat" \
    eval 'has "own bookmark: result" && has "link: registered" && ! has "contacts: 0" && has "chat: yes"'
was=$(grep '^contacts: ' <<<"$out" || true)

place "$new_tree"
out=$(mk env IP=$IP IMAGE="$NEW_IMAGE" 2>&1) || true
show
check "this tree's make env: the gateway is behind, and the command to update it" \
    grep -qF "runs $OLD_TACKYGRAM, this tree would take $NEW_TACKYGRAM: make env DOMAIN=$DOMAIN IP=... TACKYGRAM_IMAGE=$NEW_TACKYGRAM" <<<"$out"
out=$(mk env IP=$IP TACKYGRAM_IMAGE="$NEW_TACKYGRAM" 2>&1) || { show; false; }
[ "$SERVER" != openfire ] || check "Openfire: the gateway is given the bookmarks (TELEGRAM_BOOKMARKS=1)" grep -qx TELEGRAM_BOOKMARKS=1 "$state/settings.env"
since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
check "make up: the server and the gateway on their new images, the gateway granted" \
    eval 'up && [ "$(image "$SERVER")" = "$NEW_IMAGE" ] && [ "$(image tackygram)" = "$NEW_TACKYGRAM" ]'
sleep 10
out=$(c tgupdate after ann@$DOMAIN secret-ann)
show
check "after the update: linked, the same contacts, a chat both ways, on tackygram 0.7" \
    eval 'has "link: registered" && has "$was" && has "chat: yes" && grep -q "^version: tackygram0\.7" <<<"$out"'
check "  nothing asked again, no invitation" eval 'has "asked again: 0" && has "invitations: 0"'
check "  her groups among her bookmarks, her own kept, the node keeps more than one" \
    eval 'has "own bookmark kept: yes" && ! has "groups bookmarked: 0" && grep -q "^groups bookmarked: [0-9]" <<<"$out" && ! has "the node keeps: 1" && ! has "the node keeps: ?"'
log=$(compose logs --no-log-prefix --since "$since" tackygram 2>&1 || true)
errors=$(grep -E "^[^ ]+ (error|ERROR) |level=ERROR" <<<"$log" || true)   # (the level, not "os error 111" of a warning while the server starts)
check "  no error in the new gateway's log" [ -z "$errors" ]
[ -z "$errors" ] || head -5 <<<"$errors" | cut -c1-300 | sed 's/^/      /'
[ "$fail" = 0 ] || tail -25 <<<"$log" | cut -c1-220 | sed 's/^/      /'
exit $fail
