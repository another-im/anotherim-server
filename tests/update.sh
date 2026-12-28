#!/usr/bin/env bash
# An update of a running deployment: it runs on an older image of the
# server with a person's data in it, then make env names the new image and
# make up brings it up again, as `make update` does after its pull, with no
# hand needed.
#
#   tests/update.sh [ejabberd|prosody|openfire]    OLD_IMAGE, IMAGE, APUSHD_IMAGE
#
# It begins with the tree of OLD_TREE, a tag or commit (202612.2, the release
# before this one, unless given; OLD_IMAGE is to be the same release's), in a
# directory of its own, and puts this one (what is committed or in the index)
# in its place, as git checkout does. It ends
# with the way back: that tree and OLD_IMAGE again, with the copy of state/<domain>/ from before the update; without the copy
# that tree's make env stops, nothing is written and the server runs on. OLD_TREE= (empty): this
# tree alone, the images change. SETTINGS="ROOMS=mux ..." are more settings of make env, for parts that
# run; each is connected before and after.
# OLD_PARTS="MUX_IMAGE=..." are the parts' images beside OLD_IMAGE, where
# they are others than the environment's.
#
# Checked: on OLD_IMAGE the server answers and the day passes (a message
# each way with its carbon and the archive; a contact; a room's history);
# make env IMAGE=<new> and make up: the server answers again on the new image, and
# the seconds it was away are printed; the day passes with what was there
# before; her account still logs in with SCRAM-SHA-256, and with SCRAM-SHA-1
# or, on Prosody, PLAIN; then make up once more with nothing changed: no line of taking
# down, the server's container not started anew; then a new image that
# does not exist: make env or make up ends with an error, nothing is taken
# down for it, the server runs on and the day passes; then the new image
# under a name that is on this machine alone, tagged :latest: it starts.
# Openfire: over the way back and forward a deleted name stays refused, and one
# deleted on the older release is cleared: whoever is given it finds nothing.
# Last, with OLD_TREE=e51ab2411681 (202612.1) given and MUX_IMAGE on this machine: that release could
# run MUX beside the server's rooms. This tree stops there and touches nothing;
# ROOMS=muc given, the server's rooms go on, MUX is gone and its volume is there.
# DOMAIN and COMPOSE_PROJECT_NAME place the run; KEEP=1 leaves it running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-ejabberd}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
DOMAIN=${DOMAIN:-update-$SERVER.test} IP=127.0.0.1
project anotherim-update-$SERVER
project_free
state=$root/state/$DOMAIN
cd "$root"
: "${OLD_IMAGE:?the older image of the server}" "${IMAGE:?}" "${APUSHD_IMAGE:?}"
OLD_TREE=${OLD_TREE-3dfc3f50813d}   # 202612.2, by its commit: the tags of old releases go
work=
place() {   # place TREE: that tree's files in $work, in place of the ones there; the deployment's own (state/) stay
    (cd "$work" && { ls -A | grep -vx state || true; } | xargs -r rm -r --)
    git -C "$root" archive "$1" | tar -x -C "$work"
}
if [ -n "$OLD_TREE" ]; then
    new_tree=$(git -C "$root" write-tree)
    work=$(mktemp -d "${TMPDIR:-/tmp}/update-tree.XXXXXX")
    state=$work/state/$DOMAIN
    place "$OLD_TREE"
    cd "$work"
fi
# compose takes ${IMAGE} from the environment before compose.env: the new
# image is kept under another name here, and IMAGE is not left exported
NEW_IMAGE=$IMAGE; unset IMAGE

mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
client() { xmpp_client "container:$(compose ps -q "$SERVER")" "$@"; }
c() { local cmd=$1; shift; client "$cmd" localhost 5223 "$@" 2>&1 || true; }
matches() { grep -q -- "$1" <<<"$out"; }
show() { sed 's/^/      /' <<<"$out"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN, project $COMPOSE_PROJECT_NAME"; return; fi
    [ -z "${COMPOSE_FILE:-}" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    [ -z "${muxbox:-}" ] || "$ENGINE" volume rm "${COMPOSE_PROJECT_NAME}_mux" "${COMPOSE_PROJECT_NAME}_mux-tls" >/dev/null 2>&1 || true   # MUX's, which the last compose files do not name
    wipe
    [ -z "$work" ] || { [ ! -d "$work.copy" ] || as_root rm -r "$work.copy"; cd "$root"; rmdir "$work/state" 2>/dev/null || true; rm -r -- "$work"; }
    [ -z "${tagged:-}" ] || "$ENGINE" rmi "$tagged" >/dev/null 2>&1 || true
}
on_exit cleanup
case $SERVER in
    ejabberd)
        settings=(REGISTRATION_VIA=invite,captcha CAPTCHA_DIFFICULTY=1 REGISTRATION_INTERVAL=infinity)
        account() { compose exec -T ejabberd ejabberdctl register "$1" "$DOMAIN" "secret-$1" >/dev/null; }
        overlay() { printf 'services:\n  ejabberd: {ports: !reset []}\n' > "$state/rig.yaml"; echo "$state/rig.yaml"; } ;;
    prosody)
        settings=(SERVER=prosody)
        account() {
            local t; t=$(compose exec -T prosody prosodyctl shell invite create_account "$DOMAIN" 2>/dev/null | sed -n 's/.*preauth=\([A-Za-z0-9_-]*\).*/\1/p')
            c invitereg "$DOMAIN" "$1" "secret-$1" "$t" >/dev/null
        }
        overlay() { echo "$root/tests/compose.prosody.yaml"; } ;;
    openfire)
        settings=(SERVER=openfire)
        account() { compose exec -T openfire openfirectl register "$1" "secret-$1" >/dev/null; }
        overlay() { echo "$root/tests/compose.openfire.yaml"; } ;;
    *) echo "tests/update.sh: no server is called $SERVER"; exit 2 ;;
esac
settings+=(${SETTINGS:-})
started() { "$ENGINE" inspect -f '{{.State.StartedAt}}' "$(compose ps -q "${1:-$SERVER}" 2>/dev/null)" 2>/dev/null || true; }
# the parts that run (apushd, and those of SETTINGS) are connected
parts=1; case " ${SETTINGS:-} " in *" ROOMS=mux "*) parts=$((parts + 1)) ;; esac; case " ${SETTINGS:-} " in *" WITH_TACKYGRAM=1 "*) parts=$((parts + 1)) ;; esac
joined() { [ "$(links "$(compose ps -q "$SERVER")")" = $parts ]; }
image() { "$ENGINE" inspect -f '{{.Config.Image}}' "$(compose ps -q "$SERVER" 2>/dev/null)" 2>/dev/null || true; }
# (read whole, then looked at: piped into grep -q, which leaves at the first
# line, the client may end with an error for the lines after it)
ready() { offered=$(client offer localhost 5223 "$DOMAIN" 2>&1) || true; grep -q '^sasl' <<<"$offered"; }
apply() {   # apply IMAGE: make env with it, make up; its output in $upout, the seconds in $took
    [ -z "$(started)" ] || log_look
    out=$(mk env IP=$IP "${settings[@]}" $([ "$1" != "$OLD_IMAGE" ] || echo ${OLD_PARTS:-}) IMAGE="$1" APUSHD_IMAGE="$APUSHD_IMAGE" 2>&1) || { show; return 1; }
    export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$(overlay):$("$root/tests/noports.sh" "$state")
    local t; t=$(date +%s)
    out=$(mk up 2>&1) || { show; return 1; }
    upout=$out
    wait_for 240 ready || return 1
    took=$(( $(date +%s) - t ))
}
day() {
    check "$1: the parts are connected ($parts)" wait_for 90 joined
    out=$(client xchat 5223 ann@$DOMAIN secret-ann bob@$DOMAIN secret-bob localhost localhost localhost 2>&1 || true)
    check "$1: a message each way, its carbon, the archive" \
        eval 'matches "^bob (localhost) got alice.s (localhost) message: yes" && matches "got its carbon: yes" && matches "archive with bob through localhost: a2b b2a"'
    matches "archive with bob through localhost: a2b b2a" && ! grep -q ': no$' <<<"$out" || show
    out=$(c recv ann@$DOMAIN secret-ann 1; c mammuc bob@$DOMAIN secret-bob room@conference.$DOMAIN bob; c roster ann@$DOMAIN secret-ann)
    check "$1: the first day's message, the room's history and her contact are there" \
        eval 'matches "^archived bob@.*the first day" && matches "^archived room@.*hello room" && has "contact bob@$DOMAIN Bob"'
}

[ ! -f "$state/compose.env" ] || { COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env") compose down -v --remove-orphans >/dev/null 2>&1 || true; }
wipe
mk env IP=$IP "${settings[@]}" IMAGE="$OLD_IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" >/dev/null 2>&1 || true
mk certs-selfsigned >/dev/null
check "on the older image ($OLD_IMAGE): the server answers" apply "$OLD_IMAGE"
account ann; account bob
c roster ann@$DOMAIN secret-ann bob@$DOMAIN Bob >/dev/null
c send bob@$DOMAIN secret-bob ann@$DOMAIN "the first day" >/dev/null
# (a new room is locked, as XEP-0045 has it, on Openfire and in MUX until its maker has sent its configuration)
c mucroom ann@$DOMAIN secret-ann room@conference.$DOMAIN ann >/dev/null
c groupchat ann@$DOMAIN secret-ann room@conference.$DOMAIN ann "hello room" >/dev/null
day "on the older image"

before=$(started) before_push=$(started apushd)
[ -z "$work" ] || { as_root cp -a "$state" "$work.copy"; place "$new_tree"; }
check "the new image ($NEW_IMAGE): make env, make up, and the server answers again, no hand needed" apply "$NEW_IMAGE"
sed 's/^/      /' <<<"$upout" | grep 'make up:' | cut -c1-240 || true
check "the server alone is made anew: nothing is taken down, the push service's container is the same" \
    eval '! grep -q "made anew" <<<"$upout" && [ "$(started apushd)" = "$before_push" ]'
check "the server runs the new image, its container started anew" \
    eval '[ "$(started)" != "$before" ] && [ "$(image)" = "$NEW_IMAGE" ]'
echo "      from make up to the server answering again: $took s (the time it was away is within that)"
day "on the new image"

# an account made on the older image: its password's hashes are that image's
out=$(c mechs ann@$DOMAIN secret-ann SCRAM-SHA-1 SCRAM-SHA-256)
show
check "her account of the older image logs in with SCRAM-SHA-256 over SASL and SASL2, as before" has "sasl SCRAM-SHA-256: accepted" "sasl2 SCRAM-SHA-256: accepted"
case $SERVER in
    openfire|ejabberd) check "and with SCRAM-SHA-1" has "sasl SCRAM-SHA-1: accepted" "sasl2 SCRAM-SHA-1: accepted" ;;
    prosody) out=$(c mechs ann@$DOMAIN secret-ann PLAIN)
        check "and with PLAIN, inside TLS, for a client that knows no more" has "sasl PLAIN: accepted" "sasl2 PLAIN: accepted" ;;
esac

before=$(started)
check "make up once more, nothing changed: the server answers" apply "$NEW_IMAGE"
check "nothing changed: no container taken down, the server's not started anew ($took s)" \
    eval '! grep -q "made anew\|taking away" <<<"$upout" && [ "$(started)" = "$before" ]'

# an image that is not there: nothing is taken down for it
same() { echo "$(compose ps -q "$SERVER" 2>/dev/null) $(started)"; }     # the server's container and when it started
before=$(same)
missing=${MISSING_IMAGE:-localhost/anotherim-test/no-such-image:0}
out=$(mk env IP=$IP "${settings[@]}" IMAGE="$missing" APUSHD_IMAGE="$APUSHD_IMAGE" 2>&1; mk up 2>&1) && rc=0 || rc=$?
sed 's/^/      /' <<<"$out" | grep -i 'make \(env\|up\)\|error\|pull\|manifest\|not ' | head -5 | cut -c1-240 || true
check "a new image that does not exist: make env or make up ends with an error" [ "$rc" != 0 ]
after=$(same)
check "and nothing was taken down for it: the server's container is the same, started when it was" \
    eval '[ "${#before}" -gt 64 ] && [ "$after" = "$before" ]'
[ "$after" = "$before" ] || echo "      before: $before; after: $after"
check "and it answers, at the first asking" ready || true
grep -q '^sasl' <<<"$offered" || { echo "      it said: $offered"; compose logs --tail 15 "$SERVER" 2>&1 | cut -c1-200 | sed 's/^/      /'; }
out=$(mk env IP=$IP "${settings[@]}" IMAGE="$NEW_IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" 2>&1) || true
day "after the image that was not there"
# an image of this machine alone, called :latest: on no registry, and not asked for there
own=localhost/anotherim-test/update-$SERVER:latest
"$ENGINE" tag "$NEW_IMAGE" "$own"; tagged=$own
before=$(started)
check "an image that is on this machine alone and called :latest: make up starts it" apply "$own"
check "the server runs it, its container started anew" eval '[ "$(started)" != "$before" ] && [ "$(image)" = "$own" ]'
day "on the image of this machine alone"
octl() { compose exec -T openfire openfirectl "$@" 2>&1 </dev/null || true; }
if [ -n "$work" ]; then
    if [ $SERVER = openfire ]; then     # one deleted here, one on the older release below
        account xena; octl unregister xena >/dev/null
    fi
    place "$OLD_TREE"
    # (a tree from 2026.12-5 on has compose's files where ours are, and takes the state as it is; one before it refuses)
    if ! git -C "$root" cat-file -e "$OLD_TREE:compose" 2>/dev/null; then
        before=$(same) sum=$(cksum < "$state/compose.env")
        out=$(mk env IP=$IP "${settings[@]}" IMAGE="$OLD_IMAGE" ${OLD_PARTS:-} APUSHD_IMAGE="$APUSHD_IMAGE" 2>&1) && rc=0 || rc=$?
        check "and back, without the copy of state/: that tree's make env stops and says what to do, and the server runs on" \
            eval '[ $rc != 0 ] && matches "nothing is written: .*put back your copy" && [ "$(cksum < "$state/compose.env")" = "$sum" ] && [ "$(same)" = "$before" ]'
        as_root rm -r "$state"; as_root cp -a "$work.copy" "$state"
    fi
    check "and back: that tree ($OLD_TREE) and its image, make env, make up: the server answers" apply "$OLD_IMAGE"
    day "back on the older tree"
    if [ $SERVER = openfire ]; then
        out=$(octl register xena secret-xena; echo; octl tombstones); show     # (the refusal may end without a line break)
        check "back on the older tree: a name deleted on the new one is kept" eval 'has xena && ! matches "xena is registered"'
        account zoe
        out=$(c leaves zoe@$DOMAIN secret-zoe bob@$DOMAIN secret-bob "between zoe and bob"); show
        check "back on the older tree: (zoe has an archive and data of her own, and is deleted)" \
            eval 'matches "^archive: .*between zoe and bob" && [ "$(octl unregister zoe)" = "zoe is deleted" ]'
    fi
    place "$new_tree"
    check "and forward once more" apply "$NEW_IMAGE"
    day "forward once more"
    if [ $SERVER = openfire ]; then
        out=$(octl free zoe; octl free xena); show
        check "forward once more: both names may be given away" eval 'matches "^zoe may be registered again" && matches "^xena may be registered again"'
        account zoe
        out=$(c finds zoe@$DOMAIN secret-zoe bob@$DOMAIN); show
        check "whoever has the name of one deleted on the older release finds nothing" \
            has "arrives: []" "archive: []" "nodes: []" "items: []" "private: []" "blocked: []" "contacts: []"
        out=$(c finds bob@$DOMAIN secret-bob bob@$DOMAIN)
        check "and bob has what they wrote" matches "^archive: .*between zoe and bob"
    fi
fi
MUX_IMAGE=${MUX_IMAGE:-dev.another.im/another-im/mux:0.4-rc4}
if [ -n "$OLD_TREE" ] && [ "$(git -C "$root" rev-parse "$OLD_TREE^{commit}")" = e51ab2411681150aa3e9f09e25b588955921346a ] && [ -z "${SETTINGS:-}" ] && "$ENGINE" image inspect "$MUX_IMAGE" >/dev/null 2>&1; then
    place "$OLD_TREE"
    alone=("${settings[@]}") settings+=(MUX=1 MUX_IMAGE="$MUX_IMAGE") parts=2
    check "the older tree with MUX=1 beside the server's rooms: the server answers" apply "$OLD_IMAGE"
    day "rooms twice, on the older tree"
    place "$new_tree"
    before="$(same) $(started mux)"
    settings=("${alone[@]}")
    out=$(mk env IP=$IP "${settings[@]}" IMAGE="$NEW_IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" 2>&1) && rc=0 || rc=$?
    check "this tree: make env stops there and says what to choose" eval '[ $rc != 0 ] && matches "has rooms twice.*ROOMS=muc given.*Or stay on 202612.1"'
    out=$(mk up 2>&1) && rc=0 || rc=$?
    check "and so does make up" eval '[ $rc != 0 ] && matches "has rooms twice"'
    check "both containers run on, not started anew" eval '[ "${#before}" -gt 90 ] && [ "$(same) $(started mux)" = "$before" ]'
    muxbox=$(compose ps -q mux)
    settings=("${alone[@]}" ROOMS=muc) parts=1
    check "with ROOMS=muc: make env, make up, and the server answers" apply "$NEW_IMAGE"
    check "MUX's container is gone, its volume is there" \
        eval '[ -n "$muxbox" ] && ! "$ENGINE" container inspect "$muxbox" >/dev/null 2>&1 && "$ENGINE" volume inspect "${COMPOSE_PROJECT_NAME}_mux" >/dev/null 2>&1'
    day "the server's rooms alone"
fi
[ "$fail" = 0 ] || compose logs --tail 25 2>&1 | tail -60
log_clean
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
