#!/usr/bin/env bash
# Prosody: what waits for somebody signed out is kept once, and comes once
# (mod_offline_archived), over the update from a release that kept it twice.
#
#   OLD_IMAGE=<Prosody's image of 202612.2> IMAGE=... APUSHD_IMAGE=... tests/offline-copies.sh
#
# OLD_IMAGE runs with its own tree, OLD_TREE (the commit of 202612.2), in a directory
# of its own; then this one (what is committed or in the index) takes its place.
# On OLD_IMAGE: an app that reads the archive first leaves the offline copies
# there (the fault). Then make env and make up with IMAGE: the copies go by
# themselves, the archive stays whole; an account whose program never asks the
# archive gets what waited, once, in order, and not what was had live; one
# that asks gets nothing twice. The same for new messages; over a restart;
# a line that a dead connection did not acknowledge. MANY (2500) messages are
# cleaned up while the server is used. KEEP=1 leaves the project.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
: "${OLD_IMAGE:?the older image of Prosody}" "${IMAGE:?}"
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:0.6-rc3}
MANY=${MANY:-2500}
NEW_IMAGE=$IMAGE; unset IMAGE   # compose would take it before compose.env's
project anotherim-offline-copies
project_free
DOMAIN=offline-copies.test
OLD_TREE=${OLD_TREE:-3dfc3f50813d}   # 202612.2, by its commit: the tags of old releases go
new_tree=$(git -C "$root" write-tree)
work=$(mktemp -d "${TMPDIR:-/tmp}/offline-tree.XXXXXX")
state=$work/state/$DOMAIN
place() {   # place TREE: that tree's files in $work, in place of the ones there; state/ stays
    (cd "$work" && { ls -A | grep -vx state || true; } | xargs -r rm -r --)
    git -C "$root" archive "$1" | tar -x -C "$work"
}
place "$OLD_TREE"
cd "$work"
mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: COMPOSE_PROJECT_NAME=$COMPOSE_PROJECT_NAME COMPOSE_FILE=$COMPOSE_FILE $COMPOSE --env-file $state/compose.env down -v"; return; fi
    [ ! -f "$state/rig.yaml" ] || compose down -v >/dev/null 2>&1 || true
    wipe
    cd "$root"; rmdir "$work/state" 2>/dev/null || true; rm -r -- "$work"
}
on_exit cleanup
menv() { mk env IP=192.0.2.94 SERVER=prosody APUSHD_IMAGE="$APUSHD_IMAGE" "$@" >/dev/null 2>&1; }
up() { grep -qi 'is running' <<<"$(mk status 2>&1)"; }
start() { mk up >"$state/up.log" 2>&1 || { tail -20 "$state/up.log"; exit 1; }; wait_for 120 up || { compose logs --tail 40 prosody; exit 1; }; }
menv IMAGE="$OLD_IMAGE"
{ echo "services:"
  echo "  prosody: {ports: !reset [], cpus: 1.2, mem_limit: 1500m, logging: {driver: $RIG_LOG}, networks: {default: {aliases: [$DOMAIN]}}}"
  echo "  turn: {ports: !reset []}"
  echo "  postgres: {cpus: 0.4, command: [postgres, -c, fsync=off, -c, synchronous_commit=off]}"
  echo "networks:"
  echo "  default: {internal: true}"; } > "$state/rig.yaml"
files() { export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$state/rig.yaml; }     # (after every make env: they lie elsewhere since 2026.12-5)
files
mk certs-selfsigned >/dev/null
start
for u in ann app plain mixed many con; do
    compose exec -T prosody prosodyctl register $u $DOMAIN secret-$u >/dev/null 2>&1 || { echo "FAIL  $u is not registered"; exit 1; }
done
c() { "$ENGINE" run --rm --cpus 0.5 --network "container:$(compose ps -q prosody)" -v "$here/xmpp-client.py:/c.py:ro,z" \
        -v "$here/offline/client.py:/p.py:ro,z" "$PYTHON_IMAGE" python3 /p.py "$1" $DOMAIN "${@:2}" 2>&1; }
rows() { compose exec -T postgres sh -c 'psql -qAt -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "$1"' - \
    "SELECT count(*) FROM prosodyarchive WHERE \"user\"='$1' AND store='$2'"; }   # rows NAME offline|archive
kept() { echo "$(rows $1 archive) $(rows $1 offline)"; }
is() { local got=$2; check "$1 (${got:0:200})" [ "$got" = "$3" ]; }
seq_of() { seq -f "$1-%g" -s ' ' 1 "$2"; }

echo "--- on the old image"
for u in app plain mixed; do c send ann $u was 3; done
c send ann many heap $MANY
is "a message to somebody signed out is kept twice" "$(kept app)" "3 3"
is "an app that asks the archive first gets it there" "$(c in app ask)" "$(printf 'archive: was-1 was-2 was-3\nlive: ')"
is "and the copies stay" "$(kept app)" "3 3"
c in mixed ask 3 ann live 4 >/dev/null
c send ann mixed late 2
is "a person of both: nine in the archive, five waited" "$(kept mixed)" "9 5"

echo "--- the update"
place "$new_tree"
menv IMAGE="$NEW_IMAGE"
files
start
since=$SECONDS
is "before the clean-up reached them: what waited comes to a program that does not ask, once" "$(c in plain plain)" "live: was-1 was-2 was-3"
is "and once" "$(c in plain plain)" "live: "
gone() { [ "$(rows many offline)" = 0 ] && [ "$(rows app offline)" = 0 ] && [ "$(rows mixed offline)" = 0 ]; }
check "the copies go by themselves" wait_for 240 gone
echo "      after $((SECONDS - since)) s; the log: $(compose logs --no-log-prefix prosody 2>&1 | grep 'kept twice' | tail -1 | cut -c1-200)"
is "the archive is whole" "$(kept app) $(kept mixed) $(kept many)" "3 0 9 0 $MANY 0"
is "a program that does not ask gets what waited, not what was had live" "$(c in mixed plain)" "live: was-1 was-2 was-3 late-1 late-2"
is "an app that asks gets nothing beside the archive" "$(c in app ask)" "$(printf 'archive: was-1 was-2 was-3\nlive: ')"
is "nor does a program after it" "$(c in app plain)" "live: "
out=$(c in many plain 10)
is "$MANY that waited, once each, in order" "$(sed 's/^live: //' <<<"$out" | md5sum | cut -c1-8)" "$(seq_of heap $MANY | md5sum | cut -c1-8)"

echo "--- new messages"
c send ann app new 3
is "a message to somebody signed out is kept once" "$(kept app)" "6 0"
compose restart prosody >/dev/null 2>&1; wait_for 120 up || true
is "over a restart it comes, once" "$(c in app plain)" "live: new-1 new-2 new-3"
is "once" "$(c in app plain)" "live: "
c send ann app more 2
is "an app that asks: in the archive alone" "$(c in app ask)" "$(printf 'archive: was-1 was-2 was-3 new-1 new-2 new-3 more-1 more-2\nlive: ')"
is "a line that a dead connection did not acknowledge comes to the same device, signed in anew without asking" "$(c dies con ann lost)" "live: lost-1"
out=$(compose logs --no-log-prefix prosody 2>&1 | grep -iE '(error|traceback).*' | grep -iE 'offline|mam|archive|traceback' | head -5 || true)
check "no error of it in the log${out:+ ($out)}" [ -z "$out" ]
exit $fail
