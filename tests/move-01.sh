#!/usr/bin/env bash
# The move of a 0.1.x deployment (accounts in mnesia, the archive in SQLite)
# to this line (PostgreSQL), by README's steps under "Images", "The 0.1 line
# is another line", word for word, on a deployment with a person's data in
# it: the tree of the tag v0.1.1 (git archive) makes and runs it on the
# 0.1.1 image; then this tree takes its state directory over.
#
#   tests/move-01.sh     OLD_IMAGE (the 0.1.1 image), IMAGE, APUSHD_IMAGE
#
# Before: accounts (one with a non-Latin name; ACCOUNTS more, 12), a contact
# and a message with quotes and a backslash in them, messages in the
# archive (BIG more, written into the stopped server's file, when given), a
# message waiting for somebody who never logged in, a vCard with a photo, a
# PEP item, a block list, a room with a message and its XEP-0402 bookmark,
# a closed room with an owner, an admin and a member, an uploaded file, a
# push registration. MOVE_BEFORE and MOVE_AFTER are commands of the
# caller's, run before and after with NET (the server's network namespace)
# and DOMAIN: for a real client.
# The steps: README's export as it was written (stopped; then running: said,
# not held to, since ejabberdctl export2sql fails by a fault of ejabberd's
# own on that image); the same export called in the running node through
# erl_call; the archive, which the 0.1 line keeps in SQLite, as INSERTs;
# this tree's make env (MOVED_FROM_01=1); make pg-schema SERVER_TABLES=1
# (ejabberd's own tables, by a first start in a container nobody reaches);
# psql -f <file> into the new database, the sequences set after the
# imported ids (ejabberd/move-01/sequences.sql); make up, the first time
# the new server can be reached. A client of hers tries to log in during
# all of it: she may find no server, never one that refuses her.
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
odd=жанна    # a name that is no ASCII
for u in ann bob carol erin $odd $(seq -f 'u%g' 1 ${ACCOUNTS:-12}); do ocompose exec -T ejabberd ejabberdctl register $u $DOMAIN secret-$u >/dev/null; done
c roster ann@$DOMAIN secret-ann bob@$DOMAIN Bob >/dev/null
# what is trouble in SQL: quotes and a backslash, in a contact's name and in a message
c roster ann@$DOMAIN secret-ann carol@$DOMAIN "O'Hara \\ \"C\"" >/dev/null
c send bob@$DOMAIN secret-bob ann@$DOMAIN "the first day" >/dev/null
c send carol@$DOMAIN secret-carol ann@$DOMAIN "it's a \\ 'quoted' day" >/dev/null
c send bob@$DOMAIN secret-bob $odd@$DOMAIN "привет" >/dev/null
# erin never logs in: bob's message waits for her
c send bob@$DOMAIN secret-bob erin@$DOMAIN "waiting for erin" >/dev/null
c keep ann@$DOMAIN secret-ann >/dev/null                       # a vCard with a photo, a PEP item
c block ann@$DOMAIN secret-ann u1@$DOMAIN >/dev/null           # a block list
# a closed room with members: an owner, an admin, a member
out=$(c closedroom ann@$DOMAIN secret-ann closed@conference.$DOMAIN bob@$DOMAIN carol@$DOMAIN)
echo "      the closed room: $(xargs <<<"$out")"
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
    r=$(client fetch "$get" http://localhost:5445 2>&1 || true); grep -q '^fetch: 200' <<<"$r" && echo "upload: yes" || echo "upload: no"
    r=$(c roster ann@$DOMAIN secret-ann); grep -q "^contact carol@$DOMAIN O'Hara" <<<"$r" && echo "contact with quotes: yes" || echo "contact with quotes: no"
    r=$(c recv ann@$DOMAIN secret-ann 1); grep -q "^archived carol@.*it's a .* 'quoted' day" <<<"$r" && echo "message with quotes: yes" || echo "message with quotes: no"
    r=$(c recv $odd@$DOMAIN secret-$odd 1); grep -q '^archived bob@.*привет' <<<"$r" && echo "account with a non-Latin name: yes" || echo "account with a non-Latin name: no"
    r=$(c held ann@$DOMAIN secret-ann); grep -q '^vcard photo: [1-9]' <<<"$r" && echo "vcard with photo: yes" || echo "vcard with photo: no"
    grep -q '^pep k1: yes' <<<"$r" && echo "a PEP item: yes" || echo "a PEP item: no"
    r=$(c pepids ann@$DOMAIN secret-ann urn:xmpp:bookmarks:1); grep -q "^items: .*room@conference.$DOMAIN" <<<"$r" && echo "bookmark in PEP (XEP-0402): yes" || echo "bookmark in PEP (XEP-0402): no ($(tail -1 <<<"$r" | cut -c1-60))"
    r=$(c blocked ann@$DOMAIN secret-ann u1@$DOMAIN); grep -q 'blocked=yes' <<<"$r" && echo "block list: yes" || echo "block list: no"
    r=$(c roommembers ann@$DOMAIN secret-ann closed@conference.$DOMAIN | sort | xargs)
    case $r in *"admin bob@$DOMAIN"*"member carol@$DOMAIN"*"members-only: yes"*"owner ann@$DOMAIN"*) echo "closed room's members and roles: yes" ;; *) echo "closed room's members and roles: no ($(cut -c1-140 <<<"$r"))" ;; esac
}
waiting() { local r; r=$(c classic erin@$DOMAIN secret-erin 4); grep -q '^message bob@.*waiting for erin' <<<"$r"; }
before=$(have)
sed 's/^/      before: /' <<<"$before"
check "before the move everything is there ($(grep -c ': yes$' <<<"$before") of $(grep -c . <<<"$before"))" \
    eval '! grep -q ": no" <<<"$before"'
# MOVE_BEFORE: a command of the caller's with a real client (NET is the server's network namespace)
[ -z "${MOVE_BEFORE:-}" ] || { NET="container:$($which ps -q ejabberd)" DOMAIN=$DOMAIN sh -c "$MOVE_BEFORE" 2>&1 | sed 's/^/      before, by the caller: /' || true; }

# --- README's steps
echo "--- README's export as it was written: the server stopped, then ejabberdctl export2sql <domain> <file>"
ocompose stop ejabberd >/dev/null 2>&1
out=$(ocompose run --rm --no-deps -T ejabberd export2sql $DOMAIN /opt/ejabberd/database/export.sql 2>&1 || true)
echo "      stopped: $(grep -m1 -i 'nodedown\|error' <<<"$out" | cut -c1-160)"
ocompose start ejabberd >/dev/null 2>&1; wait_for 240 ready || true
out=$(ocompose exec -T ejabberd ejabberdctl export2sql $DOMAIN /opt/ejabberd/database/export.sql 2>&1 || true)
echo "      running: $(grep -m1 -i 'exception\|error' <<<"$out" | cut -c1-200)"
readme=no; ocompose exec -T ejabberd test -s /opt/ejabberd/database/export.sql 2>/dev/null && readme=yes
echo "      ejabberdctl export2sql writes the file: $readme (ejabberd's own fault when no: the command's host argument is a string, and the permission check takes a binary alone)"

echo "--- the export past ejabberdctl: the same function, called in the running node"
out=$(ocompose exec -T ejabberd sh -c 'echo "ejd2sql:export(<<\"'$DOMAIN'\">>, \"/opt/ejabberd/database/export.sql\")." |
    $(ls /opt/ejabberd-*/erts-*/bin/erl_call) -n ejabberd@localhost -c "$(cat /opt/ejabberd/.erlang.cookie)" -e' 2>&1 || true)
echo "      $out"
check "ejd2sql:export through erl_call writes the file" ocompose exec -T ejabberd test -s /opt/ejabberd/database/export.sql
ocompose exec -T ejabberd cat /opt/ejabberd/database/export.sql > "$old/export.sql"
echo "      mnesia's tables in it: $(sed -n 's/^[Ii][Nn][Ss][Ee][Rr][Tt] [Ii][Nn][Tt][Oo] \([a-z_]*\).*/\1/p' "$old/export.sql" | sort | uniq -c | xargs)"
ocompose stop ejabberd >/dev/null 2>&1
# the archive is not mnesia's: the 0.1 line keeps it in SQLite, in the
# database volume; its rows as INSERTs, the columns the new table has
vol=$(sed -n 's/^COMPOSE_PROJECT_NAME=//p' "$ostate/compose.env")_database
if [ "${BIG:-0}" != 0 ]; then   # a larger archive: BIG more messages of u1's, written into the stopped server's file
    "$ENGINE" run --rm --network none -v "$vol:/db" -e BIG="$BIG" -e DOMAIN=$DOMAIN "$PYTHON_IMAGE" python3 -c '
import os, sqlite3
n, d = int(os.environ["BIG"]), os.environ["DOMAIN"]
c = sqlite3.connect("/db/ejabberd.sqlite")
t0 = 1700000000000000
c.executemany("insert into archive(username, server_host, timestamp, peer, bare_peer, xml, txt, kind, nick) values (?,?,?,?,?,?,?,?,?)",
    (("u1", d, t0 + i, "bob@%s/x" % d, "bob@%s" % d,
      "<message xmlns=\x27jabber:client\x27 from=\x27bob@%s/x\x27 to=\x27u1@%s\x27 type=\x27chat\x27><body>old %d</body></message>" % (d, d, i),
      "old %d" % i, "chat", "") for i in range(n)))
c.commit()
'
fi
t=$(date +%s)
"$ENGINE" run --rm --network none -v "$vol:/db:ro" -v "$root/ejabberd/move-01/archive.py:/archive.py:ro,Z" "$PYTHON_IMAGE" \
    python3 /archive.py /db/ejabberd.sqlite > "$old/archive.sql"
echo "      the SQLite archive by ejabberd/move-01/archive.py: $(grep -c '^INSERT INTO archive(' "$old/archive.sql" || true) messages, $(grep -c '^INSERT INTO archive_prefs' "$old/archive.sql" || true) preferences, $(( $(date +%s) - t )) s, $(du -h "$old/archive.sql" | cut -f1)"
ocompose down >/dev/null 2>&1    # the containers; the volumes stay

echo "--- step 3: this tree's make env on the same state directory (MOVED_FROM_01=1)"
mkdir -p "$root/state"     # a tree that has run no deployment yet has none
cp -a "$ostate" "$nstate"
out=$(make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP IMAGE="$NEW_IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" 2>&1 || true)
check "without MOVED_FROM_01=1 make env refuses the 0.1 state directory" matches 'deployment of the 0.1 line'
out=$(make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP IMAGE="$NEW_IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" MOVED_FROM_01=1 2>&1) || true
show
check "with it make env writes the new deployment" grep -q 'compose.postgres.yaml' "$nstate/compose.env"
which=ncompose
echo "--- make pg-schema SERVER_TABLES=1: ejabberd's own tables by a first start nobody reaches; then the import; then make up for the first time"
# somebody's client tries to log in the whole time: it may find no server,
# never one that refuses her
( while [ ! -e "$old/watch.stop" ]; do
      id=$(ncompose ps -q ejabberd 2>/dev/null | head -1)
      if [ -z "$id" ]; then echo "no server"
      else r=$(xmpp_client "container:$id" roster localhost 5223 ann@$DOMAIN secret-ann 2>&1 || true)
           # a login the server refuses is SASL's not-authorized; a port not yet open is no server
           if grep -q '^done' <<<"$r"; then echo "in"; elif grep -q 'not-authorized' <<<"$r"; then echo "REFUSED: $(tail -1 <<<"$r" | cut -c1-80)"; else echo "no server"; fi
      fi
      sleep 2
  done > "$old/watch.log" ) &
watcher=$!
out=$(cd "$root" && COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$nstate/compose.env"):$rig make --no-print-directory -s pg-schema DOMAIN=$DOMAIN SERVER_TABLES=1 2>&1) || { show; }
check "make pg-schema SERVER_TABLES=1 makes ejabberd's tables and leaves no server running" \
    eval 'matches "made; the server is not running" && [ -z "$(ncompose ps -q ejabberd 2>/dev/null)" ]'
t=$(date +%s)
# README's own lines: each file by itself, stopped at an error, the export and the sequences one transaction each
P='psql -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
rc=0; out=$(ncompose exec -T postgres sh -c "$P -1 -f -" < "$old/export.sql" 2>&1) || rc=$?
echo "      psql, the export: $(( $(date +%s) - t )) s, exit $rc; $(grep -m3 ERROR <<<"$out" | cut -c1-240 | xargs)"
check "psql takes the export whole, in one transaction, without an error" eval '[ $rc = 0 ] && ! grep -q ERROR <<<"$out"'
t=$(date +%s); rc=0; out=$(ncompose exec -T postgres sh -c "$P -f -" < "$old/archive.sql" 2>&1) || rc=$?
echo "      psql, the archive: $(( $(date +%s) - t )) s, exit $rc; $(grep -m3 ERROR <<<"$out" | cut -c1-240 | xargs)"
check "and the archive" eval '[ $rc = 0 ] && ! grep -q ERROR <<<"$out"'
rc=0; out=$(ncompose exec -T postgres sh -c "$P -f -" < "$old/archive.sql" 2>&1) || rc=$?
check "the archive a second time is refused whole: it is never imported twice" \
    eval '[ $rc != 0 ] && grep -q "the archive already has messages" <<<"$out"'
# the sequences after the imported ids (ejabberd/move-01/sequences.sql says why)
out=$(ncompose exec -T postgres sh -c "$P -1 -f -" < "$root/ejabberd/move-01/sequences.sql" 2>&1) || { show; }
check "the sequences are set after the imported ids" eval '! grep -q ERROR <<<"$out"'
export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$nstate/compose.env"):$rig
out=$(cd "$root" && make --no-print-directory -s up DOMAIN=$DOMAIN 2>&1) || { show; }
unset COMPOSE_FILE
check "make up, for the first time: the server answers on the new image, with everybody in it" wait_for 240 ready
sleep 6; : > "$old/watch.stop"; wait $watcher 2>/dev/null || true
echo "      her client, trying the whole time, in order: $(uniq -c "$old/watch.log" | xargs)"
check "nobody was refused a login at any moment of the move, and she is in at its end" \
    eval '! grep -q REFUSED "$old/watch.log" && [ "$(tail -1 "$old/watch.log")" = in ]'
[ "$fail" = 0 ] || ncompose logs --tail 12 ejabberd 2>&1 | tail -12 | cut -c1-250
[ "$fail" = 0 ] || ncompose logs --tail 12 ejabberd 2>&1 | tail -12 | cut -c1-250

# --- what arrived
after=$(have)
sed 's/^/      after: /' <<<"$after"
while IFS= read -r line; do
    what=${line%%: *}
    arrived "$what" grep -q ": yes$" <<<"$line"
done <<<"$after"
arrived "a message that waited for somebody offline" waiting
# what is made new after the move: a PEP node of an account that had none,
# and a new one of hers (the imported nodes hold the ids a fresh sequence gives)
out=$(c pepput u2@$DOMAIN secret-u2 urn:test:after-u2 1 first; c pepput ann@$DOMAIN secret-ann urn:test:after-ann 1 first)
check "after the move a new PEP node is made, by an account that had none and by one that had ($(xargs <<<"$out"))" \
    eval '[ "$(grep -c "^publish first: result" <<<"$out")" = 2 ]'
[ "${BIG:-0}" = 0 ] || { out=$(ncompose exec -T postgres sh -c 'psql -qAt -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "select count(*) from archive"' 2>&1 || true)
    arrived "the larger archive ($out rows of $BIG and the few)" [ "${out:-0}" -ge "$BIG" ] 2>/dev/null; }
[ -z "${MOVE_AFTER:-}" ] || { NET="container:$($which ps -q ejabberd)" DOMAIN=$DOMAIN sh -c "$MOVE_AFTER" 2>&1 | sed 's/^/      after, by the caller: /' || true; }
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
