#!/usr/bin/env bash
# The move of a 0.1.x deployment (accounts in mnesia, the archive in SQLite)
# to this line (PostgreSQL) by README's own steps, "Moving a 0.1.x
# deployment": their command blocks are read out of README.md, the names in
# <...> filled in, and run one after another in ONE shell, as somebody
# pastes them, in a clone of this repository that stands at v0.1.1 and runs
# a deployment on the 0.1.1 image with a person's data in it.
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
# Beside the steps: the files lie in a directory nobody else can enter, and
# the tree checked out in step 3 can be read by the containers; the import
# (step 6) with an empty export.sql, and with an archive.sql that lacks its
# last line, writes nothing and starts no server; the archive a second time
# is refused. A client of hers tries to log in during all of it: she may
# find no server, never one that refuses her.
# After, a line each, ARRIVED or NOT: a login with the old password, the
# contact, the archive, the room, its history, the bookmark, the upload,
# the push registration. Then README's way back, and what was there before
# is there, apushd too; then its last step takes the files away. Exit status
# 0 when every step runs and everything arrived.
# What is checked out in step 3 is this repository's HEAD: commit first.
# DOMAIN places the run; KEEP=1 leaves it running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
: "${OLD_IMAGE:?the 0.1.1 image}" "${IMAGE:?}" "${APUSHD_IMAGE:?}"
# compose takes ${IMAGE} from the environment before compose.env: the new
# image is kept under another name here, and IMAGE is not left exported
NEW_IMAGE=$IMAGE NEW_APUSHD=$APUSHD_IMAGE; unset IMAGE APUSHD_IMAGE MAKEFLAGS MAKELEVEL MFLAGS
export ENGINE COMPOSE
DOMAIN=${DOMAIN:-move01.test} IP=127.0.0.1
old=$(mktemp -d "${TMPDIR:-/tmp}/move01.XXXXXX")
tree=$old/tree state=$old/tree/state/$DOMAIN
release=$(git -C "$root" rev-parse HEAD)
[ -z "$(git -C "$root" status --porcelain --untracked-files=no)" ] || echo "      (this tree has changes that are not committed: step 3 checks out $release without them)"
git clone -q "$root" "$tree"
git -C "$tree" -c advice.detachedHead=false checkout -q v0.1.1
rig=$old/rig.yaml
printf 'services:\n  ejabberd: {ports: !reset []}\n' > "$rig"
rigged() { grep -q "^COMPOSE_FILE=.*:$rig$" "$state/compose.env" || sed -i "s|^COMPOSE_FILE=.*|&:$rig|" "$state/compose.env"; }   # no ports on this host

compose() { (cd "$tree" && $COMPOSE --env-file "$state/compose.env" "$@"); }
client() { xmpp_client "container:$(compose ps -q ejabberd)" "$@"; }
c() { local cmd=$1; shift; client "$cmd" localhost 5223 "$@" 2>&1 || true; }
matches() { grep -q -- "$1" <<<"$out"; }
show() { sed 's/^/      /' <<<"$out" | cut -c1-300; }
ready() { client offer localhost 5223 "$DOMAIN" 2>/dev/null | grep -q '^sasl'; }
arrived() { if "${@:2}"; then echo "ok    ARRIVED: $1"; else echo "FAIL  NOT arrived: $1"; fail=1; fi; }
pg() { compose exec -T postgres sh -c 'psql -qAt -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "$1"' sh "$1" 2>&1 </dev/null || true; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: $old"; return; fi
    [ ! -f "$state/compose.env" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    [ -z "${project:-}" ] || for v in $("$ENGINE" volume ls -q --filter "label=com.docker.compose.project=$project"); do "$ENGINE" volume rm "$v" >/dev/null 2>&1 || true; done
    rm -rf "$old" 2>/dev/null || "$ENGINE" unshare rm -rf "$old"
}
on_exit cleanup

# README's command blocks of the section, in their order: steps 1 to 7, then the way back (8)
block() {
    awk -v want="$1" '/^### Moving a 0.1.x deployment/ { s = 1; next } /^### / { s = 0 }
        s && /^ *```sh$/ { n++; b = 1; next } s && /^ *```$/ { b = 0 } s && b && n == want { sub(/^   /, ""); print }' "$root/README.md" |
        sed -e "s|<domain>|$DOMAIN|g; s|<project>|$project|g; s|<address>|$IP|g; s|<this release's tag>|$release|g" \
            -e "s|^E=docker .*|E=$ENGINE|; s|MOVED_FROM_01=1|& IMAGE=$NEW_IMAGE APUSHD_IMAGE=$NEW_APUSHD|"
}
# one shell for all of them, a person's: no set -e, the usual umask
mkfifo "$old/steps"
(cd "$tree" && umask 022 && exec bash --norc -c 'while read -r f <&3; do . "$f" > "$f.out" 2>&1; echo $? > "$f.tmp"; mv "$f.tmp" "$f.rc"; done' 3< "$old/steps" </dev/null) &
exec 4> "$old/steps"
ran=0
step() {    # step N: README's block N in that shell; its output in $out, its status in $rc, the seconds in $took
    ran=$((ran + 1)); local f=$old/step$ran t; t=$(date +%s)
    block "$1" > "$f"
    [ -s "$f" ] && ! grep -q '<[a-z]' "$f" || { echo "README's block $1 is empty, or has a name in <...> this test does not know:"; cat "$f"; exit 1; }
    echo "$f" >&4
    until [ -e "$f.rc" ]; do sleep 0.5; done
    rc=$(cat "$f.rc") out=$(cat "$f.out") took=$(( $(date +%s) - t ))
}

# --- the 0.1.1 deployment, and a person's data in it
out=$(make -C "$tree" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP IMAGE="$OLD_IMAGE" APUSHD_IMAGE="$NEW_APUSHD" 2>&1) || { show; exit 1; }
make -C "$tree" --no-print-directory -s certs-selfsigned DOMAIN=$DOMAIN >/dev/null
rigged
project=$(sed -n 's/^COMPOSE_PROJECT_NAME=//p' "$state/compose.env")
compose up -d >/dev/null 2>&1
check "the 0.1.1 deployment is up" wait_for 240 ready
odd=жанна    # a name that is no ASCII
for u in ann bob carol erin $odd $(seq -f 'u%g' 1 ${ACCOUNTS:-12}); do compose exec -T ejabberd ejabberdctl register $u $DOMAIN secret-$u >/dev/null; done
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
[ -z "${MOVE_BEFORE:-}" ] || { NET="container:$(compose ps -q ejabberd)" DOMAIN=$DOMAIN sh -c "$MOVE_BEFORE" 2>&1 | sed 's/^/      before, by the caller: /' || true; }

# --- README's steps
echo "--- step 1: a full copy first"
step 1; show
check "README's step 1 runs ($took s), and the 0.1.1 server is up again" eval '[ "$rc" = 0 ] && ! matches "stop here" && wait_for 240 ready'
echo "--- step 2: the export, with the server running"
step 2; show
check "step 2: ejabberd's export answers {ok, ok}, and the file has the accounts" \
    eval 'matches "{ok, ok}" && grep -qi "^insert into users" "$tree/move-files/export.sql"'
check "README's comparison: as many accounts in export.sql as on the server, and no table left out" \
    eval 'n=$(sed -n "s/^accounts on the server: *//p" <<<"$out"); [ "${n:-0}" -ge 5 ] && [ "$n" = "$(sed -n "s/^accounts in export.sql: *//p" <<<"$out")" ] && ! matches "Failed export"'
echo "      mnesia's tables in it: $(sed -n 's/^[Ii][Nn][Ss][Ee][Rr][Tt] [Ii][Nn][Tt][Oo] \([a-z_]*\).*/\1/p' "$tree/move-files/export.sql" | sort | uniq -c | xargs)"
echo "--- step 3: the 0.1 server down, this release checked out"
step 3; show
check "step 3: no server, and this release's tree" eval '[ "$rc" = 0 ] && [ -z "$(compose ps -q ejabberd 2>/dev/null)" ] && [ "$(git -C "$tree" rev-parse HEAD)" = "$release" ]'
check "every file of that tree can be read by others, as the containers' users have to" \
    eval '[ -z "$(cd "$tree" && git ls-files -z | xargs -0 stat -c "%a %n" | grep -v "^[0-7]*[4-7] ")" ]'
if [ "${BIG:-0}" != 0 ]; then   # a larger archive: BIG more messages of u1's, written into the stopped server's file
    "$ENGINE" run --rm --network none -v "${project}_database:/db" -e BIG="$BIG" -e DOMAIN=$DOMAIN "$PYTHON_IMAGE" python3 -c '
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
echo "--- step 4: the archive"
step 4; show
echo "      $(grep -c '^INSERT INTO archive(' "$tree/move-files/archive.sql" || true) messages, $(grep -c '^INSERT INTO archive_prefs' "$tree/move-files/archive.sql" || true) preferences, $took s, $(du -h "$tree/move-files/archive.sql" | cut -f1)"
check "step 4: archive.sql is whole" eval '[ "$rc" = 0 ] && [ "$(tail -n 1 "$tree/move-files/archive.sql")" = "COMMIT;" ]'
check "the five files lie in move-files, which nobody else can enter, and none beside it" \
    eval '[ "$(stat -c %a "$tree/move-files")" = 700 ] && [ "$(ls "$tree/move-files" | xargs)" = "archive.sql database.tar export.sql state.tar uploads.tar" ] && [ -z "$(git -C "$tree" status --porcelain)" ]'

echo "--- step 5: this line's deployment on the same state directory, its tables made by a first start nobody reaches"
# somebody's client tries to log in the whole time: it may find no server,
# never one that refuses her
( exec 4>&-
  while [ ! -e "$old/watch.stop" ]; do
      id=$(compose ps -q ejabberd 2>/dev/null | head -1)
      if [ -z "$id" ]; then echo "no server"
      else r=$(xmpp_client "container:$id" roster localhost 5223 ann@$DOMAIN secret-ann 2>&1 || true)
           # a login the server refuses is SASL's not-authorized; a port not yet open is no server
           if grep -q '^done' <<<"$r"; then echo "in"; elif grep -q 'not-authorized' <<<"$r"; then echo "REFUSED: $(tail -1 <<<"$r" | cut -c1-80)"; else echo "no server"; fi
      fi
      sleep 2
  done > "$old/watch.log" ) &
watcher=$!
out=$(make -C "$tree" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP IMAGE="$NEW_IMAGE" APUSHD_IMAGE="$NEW_APUSHD" 2>&1 || true)
check "without MOVED_FROM_01=1 make env refuses the 0.1 state directory" matches 'deployment of the 0.1 line'
step 5; show
check "step 5: the new deployment is written, ejabberd's tables are made and no server is left running" \
    eval '[ "$rc" = 0 ] && grep -q "compose.postgres.yaml" "$state/compose.env" && matches "made; the server is not running" && [ -z "$(compose ps -q ejabberd 2>/dev/null)" ]'
rigged

echo "--- step 6: the import"
nothing() { [ -z "$(compose ps -q ejabberd 2>/dev/null)" ] && [ "$(pg 'select (select count(*) from users) + (select count(*) from archive)')" = 0 ]; }
cd "$tree/move-files"
mv export.sql whole.sql; : > export.sql
step 6; show
check "an empty export.sql: the chain stops and says so, nothing is imported, no server opens" eval '[ "$rc" != 0 ] && matches "nothing was imported" && nothing'
mv whole.sql export.sql; mv archive.sql whole.sql; sed '$d' whole.sql > archive.sql
step 6; show
check "an archive.sql cut before its last line: the same" eval '[ "$rc" != 0 ] && matches "nothing was imported" && nothing'
mv whole.sql archive.sql
cd "$root"
step 6; show
check "step 6: both files, the sequences and make up, in one chain without an error ($took s)" eval '[ "$rc" = 0 ] && ! matches ERROR'
check "the server answers on the new image" wait_for 240 ready
rc=0; out=$(compose exec -T postgres sh -c 'psql -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f -' < "$tree/move-files/archive.sql" 2>&1) || rc=$?
check "the archive a second time is refused whole: it is never imported twice" \
    eval '[ $rc != 0 ] && grep -q "the archive already has messages" <<<"$out"'
sleep 6; : > "$old/watch.stop"; wait $watcher 2>/dev/null || true
echo "      her client, trying the whole time, in order: $(uniq -c "$old/watch.log" | xargs)"
check "nobody was refused a login at any moment of the move, and she is in at its end" \
    eval '! grep -q REFUSED "$old/watch.log" && [ "$(tail -1 "$old/watch.log")" = in ]'
[ "$fail" = 0 ] || compose logs --tail 12 ejabberd 2>&1 | tail -12 | cut -c1-250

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
[ "${BIG:-0}" = 0 ] || { out=$(pg 'select count(*) from archive')
    arrived "the larger archive ($out rows of $BIG and the few)" [ "${out:-0}" -ge "$BIG" ] 2>/dev/null; }
[ -z "${MOVE_AFTER:-}" ] || { NET="container:$(compose ps -q ejabberd)" DOMAIN=$DOMAIN sh -c "$MOVE_AFTER" 2>&1 | sed 's/^/      after, by the caller: /' || true; }
out=$(pg 'select count(*) from push_session')
arrived "the push registration (rows in push_session: $out)" [ "${out:-0}" -ge 1 ] 2>/dev/null

# --- README's way back: the 0.1.1 deployment starts again on its volumes
echo "--- the way back"
step 8; show
check "the way back runs ($took s): the 0.1.1 deployment starts again on its state and volumes" eval '[ "$rc" = 0 ] && wait_for 240 ready'
back=$(have)
sed 's/^/      back: /' <<<"$back"
check "and has what it had" [ "$(grep -c ': yes$' <<<"$back")" = "$(grep -c ': yes$' <<<"$before")" ]
check "apushd runs too: it can read its settings" \
    eval 'sleep 3; [ "$("$ENGINE" inspect -f "{{.State.Running}} {{.RestartCount}}" "$(compose ps -q apushd)")" = "true 0" ]'
echo "--- step 7: the files taken away"
step 7; show
check "step 7: move-files is gone, and the export in the old volume" \
    eval '[ "$rc" = 0 ] && [ ! -e "$tree/move-files" ] && ! compose exec -T ejabberd test -e /opt/ejabberd/database/export.sql'
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
