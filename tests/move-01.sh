#!/usr/bin/env bash
# The move of a 0.1.x deployment (accounts in mnesia, the archive in SQLite)
# to this line (PostgreSQL), by README's steps under "Images", "The 0.1 line
# is another line", word for word, on a deployment with a person's data in
# it: the tree of the tag v0.1.1 (git archive) makes and runs it on the
# 0.1.1 image; then this tree takes its state directory over.
#
#   tests/move-01.sh     OLD_IMAGE (the 0.1.1 image), IMAGE, APUSHD_IMAGE
#
# Before: two accounts, a contact, messages in the archive, a room with a
# message and a bookmark of it, an uploaded file, a push registration.
# The steps: stop the server; ejabberdctl export2sql <domain> <file> with
# the 0.1 image; this tree's make env (MOVED_FROM_01=1); make pg-schema;
# psql -f <file> into the new database; make up.
# After, a line each, ARRIVED or NOT: a login with the old password, the
# contact, the archive, the room, its history, the bookmark, the upload,
# the push registration. Then the way back: the new one down, the 0.1.1
# tree's state and image up again on the same volumes, and what was there
# before is there. Exit status 0 when every step runs and everything
# arrived; what did not arrive is the result, not a fault of the test.
# DOMAIN places the run; KEEP=1 leaves it running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
: "${OLD_IMAGE:?the 0.1.1 image}" "${IMAGE:?}" "${APUSHD_IMAGE:?}"
# compose takes ${IMAGE} from the environment before compose.env: the new
# image is kept under another name here, and IMAGE is not left exported
NEW_IMAGE=$IMAGE; unset IMAGE
DOMAIN=${DOMAIN:-move01.test} IP=127.0.0.1
old=$(mktemp -d "${TMPDIR:-/tmp}/move01.XXXXXX")
git -C "$root" archive v0.1.1 | tar -xf - -C "$old"
ostate=$old/state/$DOMAIN nstate=$root/state/$DOMAIN
rig=$old/rig.yaml
printf 'services:\n  ejabberd: {ports: !reset []}\n' > "$rig"

ocompose() { (cd "$old" && COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$ostate/compose.env"):$rig $COMPOSE --env-file "$ostate/compose.env" "$@"); }
ncompose() { (cd "$root" && COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$nstate/compose.env"):$rig $COMPOSE --env-file "$nstate/compose.env" "$@"); }
which=ocompose
client() { xmpp_client "container:$($which ps -q ejabberd)" "$@"; }
c() { local cmd=$1; shift; client "$cmd" localhost 5223 "$@" 2>&1 || true; }
matches() { grep -q -- "$1" <<<"$out"; }
show() { sed 's/^/      /' <<<"$out" | cut -c1-300; }
ready() { client offer localhost 5223 "$DOMAIN" 2>/dev/null | grep -q '^sasl'; }
arrived() { if "${@:2}"; then echo "ok    ARRIVED: $1"; else echo "FAIL  NOT arrived: $1"; fail=1; fi; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: $old, state/$DOMAIN"; return; fi
    [ ! -f "$nstate/compose.env" ] || ncompose down -v --remove-orphans >/dev/null 2>&1 || true
    [ ! -f "$ostate/compose.env" ] || ocompose down -v --remove-orphans >/dev/null 2>&1 || true
    rm -rf "$nstate" 2>/dev/null || "$ENGINE" unshare rm -rf "$nstate"
    rm -rf "$old" 2>/dev/null || "$ENGINE" unshare rm -rf "$old"
}
on_exit cleanup
[ ! -d "$nstate" ] || { echo "state/$DOMAIN is there already"; exit 1; }

# --- the 0.1.1 deployment, and a person's data in it
out=$(make -C "$old" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP IMAGE="$OLD_IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" 2>&1) || { show; exit 1; }
make -C "$old" --no-print-directory -s certs-selfsigned DOMAIN=$DOMAIN >/dev/null
ocompose up -d >/dev/null 2>&1
check "the 0.1.1 deployment is up" wait_for 240 ready
for u in ann bob; do ocompose exec -T ejabberd ejabberdctl register $u $DOMAIN secret-$u >/dev/null; done
c roster ann@$DOMAIN secret-ann bob@$DOMAIN Bob >/dev/null
c send bob@$DOMAIN secret-bob ann@$DOMAIN "the first day" >/dev/null
c groupchat ann@$DOMAIN secret-ann room@conference.$DOMAIN ann "hello room" >/dev/null
c bookmark ann@$DOMAIN secret-ann room@conference.$DOMAIN >/dev/null
out=$(client upload localhost 5223 ann@$DOMAIN secret-ann upload.$DOMAIN http://localhost:5445 2>&1 || true)
get=$(sed -n 's/^get \(https.*\)/\1/p' <<<"$out")
c push ann@$DOMAIN secret-ann bob@$DOMAIN Bob push.$DOMAIN tok-1 pushModule=demo apushCalls=also >/dev/null
have() {    # what a person has, a line each: yes or no
    local r
    r=$(c roster ann@$DOMAIN secret-ann); grep -q "^contact bob@$DOMAIN Bob" <<<"$r" && echo "login: yes" || { grep -q '^done' <<<"$r" && echo "login: yes" || echo "login: no"; }
    grep -q "^contact bob@$DOMAIN Bob" <<<"$r" && echo "contact: yes" || echo "contact: no"
    r=$(c recv ann@$DOMAIN secret-ann 1); grep -q '^archived bob@.*the first day' <<<"$r" && echo "archive: yes" || echo "archive: no"
    r=$(c info ann@$DOMAIN secret-ann room@conference.$DOMAIN); grep -q '^info: result' <<<"$r" && echo "room: yes" || echo "room: no"
    r=$(c mammuc bob@$DOMAIN secret-bob room@conference.$DOMAIN bob); grep -q '^archived room@.*hello room' <<<"$r" && echo "room history: yes" || echo "room history: no"
    r=$(c raw ann@$DOMAIN secret-ann "<iq type='get' id='bm'><pubsub xmlns='http://jabber.org/protocol/pubsub'><items node='urn:xmpp:bookmarks:1'/></pubsub></iq>" 2>&1); grep -q "room@conference.$DOMAIN" <<<"$r" && echo "bookmark: yes" || echo "bookmark: ? (not shown by the client)"
    r=$(client fetch "$get" http://localhost:5445 2>&1 || true); grep -q '^fetch: 200' <<<"$r" && echo "upload: yes" || echo "upload: no"
}
before=$(have)
sed 's/^/      before: /' <<<"$before"
check "before the move she has her login, contact, archive, room with its history and upload" \
    eval '[ "$(grep -c ": yes$" <<<"$before")" -ge 6 ]'

# --- README's steps
echo "--- step 1: stop the server; step 2: ejabberdctl export2sql <domain> <file> with the 0.1 image"
ocompose stop ejabberd >/dev/null 2>&1
out=$(ocompose run --rm --no-deps -T ejabberd export2sql $DOMAIN /opt/ejabberd/database/export.sql 2>&1 || true)
show
stopped_way=no; ocompose run --rm --no-deps -T --entrypoint sh ejabberd -c 'test -s /opt/ejabberd/database/export.sql' >/dev/null 2>&1 && stopped_way=yes
check "export2sql with the server stopped, as README's order has it, writes the file" [ $stopped_way = yes ]
if [ $stopped_way = no ]; then
    echo "      (with the server running instead)"
    ocompose start ejabberd >/dev/null 2>&1; wait_for 240 ready || true
    out=$(ocompose exec -T ejabberd ejabberdctl export2sql $DOMAIN /opt/ejabberd/database/export.sql 2>&1 || true)
    show
    check "export2sql with the server running writes the file" ocompose exec -T ejabberd test -s /opt/ejabberd/database/export.sql
    ocompose exec -T ejabberd cat /opt/ejabberd/database/export.sql > "$old/export.sql"
    ocompose stop ejabberd >/dev/null 2>&1
else
    ocompose run --rm --no-deps -T --entrypoint cat ejabberd /opt/ejabberd/database/export.sql > "$old/export.sql"
fi
echo "      the file: $(wc -l < "$old/export.sql") lines; tables written to: $(sed -n 's/^INSERT INTO \([a-z_]*\).*/\1/p' "$old/export.sql" | sort | uniq -c | xargs)"
ocompose down >/dev/null 2>&1    # the containers; the volumes stay

echo "--- step 3: this tree's make env on the same state directory (MOVED_FROM_01=1)"
cp -a "$ostate" "$nstate"
out=$(make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP IMAGE="$NEW_IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" 2>&1 || true)
check "without MOVED_FROM_01=1 make env refuses the 0.1 state directory" matches 'deployment of the 0.1 line'
out=$(make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP IMAGE="$NEW_IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" MOVED_FROM_01=1 2>&1) || true
show
check "with it make env writes the new deployment" grep -q 'compose.postgres.yaml' "$nstate/compose.env"
which=ncompose
echo "--- step 4: make pg-schema; step 5: psql -f <file> into the new database"
out=$(cd "$root" && COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$nstate/compose.env"):$rig make --no-print-directory -s pg-schema DOMAIN=$DOMAIN 2>&1 || true)
show
out=$(ncompose exec -T postgres sh -c 'psql -q -v ON_ERROR_STOP=0 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f -' < "$old/export.sql" 2>&1 || true)
echo "      psql: $(grep -c ERROR <<<"$out" || true) errors; the first: $(grep -m3 ERROR <<<"$out" | cut -c1-200 | xargs)"
check "psql -f takes the file without an error" eval '! grep -q ERROR <<<"$out"'
echo "--- step 6: make up"
export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$nstate/compose.env"):$rig
out=$(cd "$root" && make --no-print-directory -s up DOMAIN=$DOMAIN 2>&1) || { show; }
unset COMPOSE_FILE
check "make up: the server answers on the new image" wait_for 240 ready
[ "$fail" = 0 ] || ncompose logs --tail 30 ejabberd 2>&1 | tail -30 | cut -c1-250

# --- what arrived
after=$(have)
sed 's/^/      after: /' <<<"$after"
for what in login contact archive room "room history" upload; do
    arrived "$what" grep -qx "$what: yes" <<<"$after"
done
ncompose exec -T ejabberd ejabberdctl push_sessions_count 2>/dev/null | sed 's/^/      /' || true
out=$(ncompose exec -T postgres sh -c 'psql -qAt -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "select count(*) from push_session"' 2>&1 || true)
arrived "the push registration (rows in push_session: $out)" [ "${out:-0}" -ge 1 ] 2>/dev/null

# --- the way back: the 0.1.1 deployment starts again on its volumes
echo "--- the way back"
ncompose down >/dev/null 2>&1
which=ocompose
ocompose up -d >/dev/null 2>&1
check "the 0.1.1 deployment starts again on its state and volumes" wait_for 240 ready
back=$(have)
sed 's/^/      back: /' <<<"$back"
check "and has what it had" [ "$(grep -c ': yes$' <<<"$back")" = "$(grep -c ': yes$' <<<"$before")" ]
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
