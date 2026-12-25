#!/usr/bin/env bash
# An update of a running deployment: it runs on an older image of the
# server with a person's data in it, then make env names the new image and
# make up brings it up again, as `make update` does after its pull, with no
# hand needed. (On podman compose up alone ended in an error there: the
# server's container cannot be removed while apushd and the parts share its
# network. make up takes the deployment down first when the server's
# container must be made anew.)
#
#   tests/update.sh [ejabberd|prosody|openfire]    OLD_IMAGE, IMAGE, APUSHD_IMAGE
#
# Checked: on OLD_IMAGE the server answers and the day passes (a message
# each way with its carbon and the archive; a contact; a room's history);
# make env IMAGE=<new> and make up: make up says that the server's
# container is made anew, the server answers again on the new image, and
# the seconds it was away are printed; the day passes with what was there
# before; her account still logs in with SCRAM-SHA-256, and with SCRAM-SHA-1
# (Openfire at once, ejabberd once the password is set again) or, on
# Prosody, PLAIN; then make up once more with nothing changed: no line of taking
# down, the server's container not started anew; then a new image that
# does not exist: make env or make up ends with an error, nothing is taken
# down for it, the server runs on and the day passes; then the new image
# under a name that is on this machine alone, tagged :latest: it starts.
# DOMAIN and COMPOSE_PROJECT_NAME place the run; KEEP=1 leaves it running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-ejabberd}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
DOMAIN=${DOMAIN:-update-$SERVER.test} IP=127.0.0.1
export COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME:-anotherim-update-$SERVER}
state=$root/state/$DOMAIN
cd "$root"
: "${OLD_IMAGE:?the older image of the server}" "${IMAGE:?}" "${APUSHD_IMAGE:?}"
# compose takes ${IMAGE} from the environment before compose.env: the new
# image is kept under another name here, and IMAGE is not left exported
NEW_IMAGE=$IMAGE; unset IMAGE

mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
client() { xmpp_client "container:$(compose ps -q "$SERVER")" "$@"; }
c() { local cmd=$1; shift; client "$cmd" localhost 5223 "$@" 2>&1 || true; }
matches() { grep -q -- "$1" <<<"$out"; }
show() { sed 's/^/      /' <<<"$out"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || "$ENGINE" unshare rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN, project $COMPOSE_PROJECT_NAME"; return; fi
    [ -z "${COMPOSE_FILE:-}" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    wipe
    [ -z "${tagged:-}" ] || "$ENGINE" untag "$tagged" "$tagged" >/dev/null 2>&1 || true
}
on_exit cleanup
case $SERVER in
    ejabberd)
        settings=(POW_DIFFICULTY=1 REGISTRATION_TIMEOUT=infinity)
        account() { compose exec -T ejabberd ejabberdctl register "$1" "$DOMAIN" "secret-$1" >/dev/null; }
        overlay() { printf 'services:\n  ejabberd: {ports: !reset []}\n' > "$state/rig.yaml"; echo "$state/rig.yaml"; } ;;
    prosody)
        settings=(SERVER=prosody)
        account() {
            local t; t=$(compose exec -T prosody prosodyctl shell invite create_account "$DOMAIN" 2>/dev/null | sed -n 's/.*preauth=\([A-Za-z0-9_-]*\).*/\1/p')
            c invitereg "$DOMAIN" "$1" "secret-$1" "$t" >/dev/null
        }
        overlay() { echo tests/compose.prosody.yaml; } ;;
    openfire)
        settings=(SERVER=openfire)
        account() { compose exec -T openfire openfirectl register "$1" "secret-$1" >/dev/null; }
        overlay() { echo tests/compose.openfire.yaml; } ;;
    *) echo "tests/update.sh: no server is called $SERVER"; exit 2 ;;
esac
started() { "$ENGINE" inspect -f '{{.State.StartedAt}}' "$(compose ps -q "$SERVER" 2>/dev/null)" 2>/dev/null || true; }
image() { "$ENGINE" inspect -f '{{.ImageName}}' "$(compose ps -q "$SERVER" 2>/dev/null)" 2>/dev/null || true; }
ready() { client offer localhost 5223 "$DOMAIN" 2>/dev/null | grep -q '^sasl'; }
apply() {   # apply IMAGE: make env with it, make up; its output in $upout, the seconds in $took
    out=$(mk env IP=$IP "${settings[@]}" IMAGE="$1" APUSHD_IMAGE="$APUSHD_IMAGE" 2>&1) || { show; return 1; }
    export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$(overlay):$(tests/noports.sh "$state")
    local t; t=$(date +%s)
    out=$(mk up 2>&1) || { show; return 1; }
    upout=$out
    wait_for 240 ready || return 1
    took=$(( $(date +%s) - t ))
}
day() {
    out=$(client xchat 5223 ann@$DOMAIN secret-ann bob@$DOMAIN secret-bob localhost localhost localhost 2>&1 || true)
    check "$1: a message each way, its carbon, the archive" \
        eval 'matches "^bob (localhost) got alice.s (localhost) message: yes" && matches "got its carbon: yes" && matches "archive with bob through localhost: a2b b2a"'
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
# (Openfire keeps a new room locked, as XEP-0045 has it, until its maker has sent its configuration)
[ $SERVER != openfire ] || c mucroom ann@$DOMAIN secret-ann room@conference.$DOMAIN ann >/dev/null
c groupchat ann@$DOMAIN secret-ann room@conference.$DOMAIN ann "hello room" >/dev/null
day "on the older image"

before=$(started)
check "the new image ($NEW_IMAGE): make env, make up, and the server answers again, no hand needed" apply "$NEW_IMAGE"
sed 's/^/      /' <<<"$upout" | grep 'make up:' | cut -c1-240 || true
check "make up said that the server's container is made anew and the deployment taken down first" \
    grep -q "^make up: .*container is made anew" <<<"$upout"
check "the server runs the new image, its container started anew" \
    eval '[ "$(started)" != "$before" ] && [ "$(image)" = "$NEW_IMAGE" ]'
echo "      from make up to the server answering again: $took s (the time it was away is within that)"
day "on the new image"

# an account made on the older image: its password's hashes are that image's
out=$(c mechs ann@$DOMAIN secret-ann SCRAM-SHA-1 SCRAM-SHA-256)
show
check "her account of the older image logs in with SCRAM-SHA-256 over SASL and SASL2, as before" has "sasl SCRAM-SHA-256: accepted" "sasl2 SCRAM-SHA-256: accepted"
case $SERVER in
    openfire) check "and with SCRAM-SHA-1: Openfire has always kept that hash too" has "sasl SCRAM-SHA-1: accepted" "sasl2 SCRAM-SHA-1: accepted" ;;
    ejabberd) compose exec -T ejabberd ejabberdctl change_password ann $DOMAIN secret-ann >/dev/null
        out=$(c mechs ann@$DOMAIN secret-ann SCRAM-SHA-1)
        check "and with SCRAM-SHA-1 once her password is set again, the same one" has "sasl SCRAM-SHA-1: accepted" "sasl2 SCRAM-SHA-1: accepted" ;;
    prosody) out=$(c mechs ann@$DOMAIN secret-ann PLAIN)
        check "and with PLAIN, inside TLS, for a client that knows no more" has "sasl PLAIN: accepted" "sasl2 PLAIN: accepted" ;;
esac

before=$(started)
check "make up once more, nothing changed: the server answers" apply "$NEW_IMAGE"
check "nothing changed: no container taken down, the server's not started anew ($took s)" \
    eval '! grep -q "made anew\|taking away" <<<"$upout" && [ "$(started)" = "$before" ]'

# an image that is not there: nothing is taken down for it
before=$(started)
missing=${MISSING_IMAGE:-localhost/anotherim-test/no-such-image:0}
out=$(mk env IP=$IP "${settings[@]}" IMAGE="$missing" APUSHD_IMAGE="$APUSHD_IMAGE" 2>&1; mk up 2>&1) && rc=0 || rc=$?
sed 's/^/      /' <<<"$out" | grep -i 'make \(env\|up\)\|error\|pull\|manifest\|not ' | head -5 | cut -c1-240 || true
check "a new image that does not exist: make env or make up ends with an error" [ "$rc" != 0 ]
check "and nothing was taken down for it: the server's container is the same, and answers" \
    eval '[ "$(started)" = "$before" ] && ready'
out=$(mk env IP=$IP "${settings[@]}" IMAGE="$NEW_IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" 2>&1) || true
day "after the image that was not there"
# an image of this machine alone, called :latest: on no registry, and not asked for there
own=localhost/anotherim-test/update-$SERVER:latest
"$ENGINE" tag "$NEW_IMAGE" "$own"; tagged=$own
before=$(started)
check "an image that is on this machine alone and called :latest: make up starts it" apply "$own"
check "the server runs it, its container started anew" eval '[ "$(started)" != "$before" ] && [ "$(image)" = "$own" ]'
day "on the image of this machine alone"
[ "$fail" = 0 ] || compose logs --tail 25 2>&1 | tail -60
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
