#!/usr/bin/env bash
# migrate.sh when the database goes away in the middle: at every step looked
# at the command must fail and must not say it is done, and the same command
# afterwards ends as if nothing had been; no file of a source is changed. One PostgreSQL and one-off
# containers of the image; no server runs.
#
#   tests/migrate-breaks.sh [IMAGE]      `make test-migrate-breaks`
#   STEPS=N   how many places in each command, spread over it (8; 0: all of them)
#   ONLY=C    this command alone (after an undisturbed `tables`)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
export IMAGE=${1:-${IMAGE:-localhost/anotherim-server:latest}} ENGINE
STEPS=${STEPS:-8}
NAME=${NAME:-migrate-breaks-$$}
PG_IMAGE=$(sed -n 's/^POSTGRES_IMAGE ?= //p' "$root/Makefile")
W=$(mktemp -d "$root/.migrate-breaks-XXXXXX")
on_exit '"$ENGINE" rm -fv -t 0 -v "$NAME" >/dev/null 2>&1; rm -rf "$W"'
cd "$W"
"$ENGINE" run -d --name "$NAME" --network none --cpus 1 --memory 1g -e POSTGRES_USER=ejabberd -e POSTGRES_PASSWORD=rig -e POSTGRES_DB=ejabberd "$PG_IMAGE" >/dev/null
q() { "$ENGINE" exec -i "$NAME" psql -qAtX -U ejabberd -v ON_ERROR_STOP=1 "$@"; }
wait_for 60 eval '"$ENGINE" exec "$NAME" psql -qAtX -h 127.0.0.1 -U ejabberd -c "SELECT 1" >/dev/null 2>&1' || { echo "no PostgreSQL"; exit 1; }

# the target's tables and a source's, the first with server_host
sql() { "$ENGINE" run --rm --network none --entrypoint sh "$IMAGE" -c "cat \$(find / -name $1 -path '*sql*' 2>/dev/null | head -1)"; }
sql pg.new.sql > new.sql; sql pg.sql > old.sql
[ -s new.sql ] && [ -s old.sql ] || { echo "no schema in $IMAGE"; exit 1; }
q < "$root/ejabberd/sql/archive-partitioned.sql" >/dev/null
"$ENGINE" exec -i "$NAME" psql -qAtX -U ejabberd < new.sql >/dev/null 2>&1 || true
q < "$root/ejabberd/sql/modules.sql" >/dev/null 2>&1
q -c "CREATE TABLE IF NOT EXISTS tombstones (username text NOT NULL, server_host text NOT NULL DEFAULT '', deleted_at bigint NOT NULL); CREATE UNIQUE INDEX IF NOT EXISTS i_t ON tombstones (server_host, username)" 2>/dev/null
# (what `clean` empties: every table that has nothing in it before the first import)
empty=$(q -c "SELECT c.oid::regclass FROM pg_class c WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r', 'p') AND NOT relispartition" |
    while read -r t; do [ "$(q -c "SELECT count(*) FROM $t" </dev/null)" != 0 ] || echo "$t"; done | paste -sd , -)
q -c 'CREATE DATABASE source'
q -d source < old.sql >/dev/null
q -d source <<'S'
INSERT INTO users (username, type, password) SELECT 'u' || i, 1, 'x' FROM generate_series(1, 9) i;
-- names that are SQL, a shell's, a list's and a JSON's trouble
INSERT INTO users (username, type, password) VALUES ('back\slash', 1, 'x'), ('quo''te', 1, 'x'), ('per%cent_', 1, 'x'), (E'line\nbreak', 1, 'x'), ('$(id)"`', 1, 'x'), ('\27\5c', 1, 'x');
INSERT INTO rostergroups (username, jid, grp) SELECT username, 'x@red.example', username || E'\\''"%\n\t;' FROM users WHERE username !~ '^u';
INSERT INTO private_storage (username, namespace, data) SELECT username, username, '<a/>' FROM users WHERE username !~ '^u';
INSERT INTO pubsub_node (host, node, plugin) SELECT username || '@red.example', username || E'\\''"%\n', 'pep' FROM users WHERE username !~ '^u';
INSERT INTO pubsub_item (nodeid, itemid, publisher, creation, modification, payload) SELECT nodeid, node, '', '1', '1', '<a/>' FROM pubsub_node;
INSERT INTO muc_room (name, host, opts) VALUES ('r''o%o\m', 'conference.red.example', '[{affiliations,[{{<<"u1">>,<<"red.example">>,<<>>},owner}]}]');
INSERT INTO archive (username, timestamp, peer, bare_peer, xml, txt, kind, nick, origin_id) SELECT username, 1600000000000000 + row_number() OVER (), 'u1@red.example', 'u1@red.example', '<message xmlns=''jabber:client''/>', '', 'chat', username, username
    FROM (SELECT username FROM users WHERE username !~ '^u' UNION ALL SELECT 'r''o%o\m@conference.red.example') x;
INSERT INTO rosterusers (username, jid, nick, subscription, approved, ask, askmessage, server, subscribe, type) VALUES ('u1', 'u2@red.example', '', 'B', false, 'N', '', 'N', '', 'item');
INSERT INTO muc_room (name, host, opts) VALUES ('r', 'conference.red.example', '[{affiliations,[{{<<"u1">>,<<"red.example">>,<<>>},owner}]}]');
INSERT INTO archive (username, timestamp, peer, bare_peer, xml, txt, kind, nick, origin_id) SELECT CASE WHEN i % 5 = 0 THEN 'r@conference.red.example' ELSE 'u' || (i % 9 + 1) END,
    1700000000000000 + i * 3000000000::bigint, 'u1@red.example', 'u1@red.example', '<message xmlns=''jabber:client''><body>' || i || '</body></message>', i, 'chat', '', '' FROM generate_series(1, 500) i;
S
mkdir red
"$ENGINE" exec "$NAME" pg_dump -U ejabberd -Fc --no-owner --no-acl source > red/ejabberd.dump
echo red.example > red/domain
printf 'host\tred.example\t\t\nauth\tred.example\tsql\t\nstore\tred.example\tmod_muc\tsql\nservice\tred.example\tmod_muc\tconference.red.example\ncomponent\t-\ttelegram.red.example\t\n' > red/found
(cd red && sha256sum ejabberd.dump domain found > SHA256SUMS)
# a dump with an archive and an upload
python3 -I "$here/migrate/small_dump.py" green green.example 50
mkdir green/files; echo hello > green/files/f; echo hello > "green/files/a'b\\c%d"$'\n'e
cat > green/uploads.jsonl <<'S'
{"host":"upload.green.example","slot":"t","name":"a'b\\c%d\ne","size":6,"path":"/a'b\\c%d\ne","uploader":"ann@green.example"}
S
echo '{"host":"upload.green.example","slot":"s","name":"f.txt","size":6,"path":"/f","uploader":"ann@green.example"}' >> green/uploads.jsonl
(cd green && find . -path ./files -prune -o -type f ! -name 'SHA256SUMS*' ! -name state.json -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS)

# what migrate.sh takes for the database: counts its programs and, within a
# session, its queries; at the one of the number in `at` every connection is
# cut, and nothing connects any more
cat > pg <<'S'
#!/usr/bin/env bash
W=$(dirname "$0")
step() {
    exec 9> "$W/lock"; flock 9
    n=$(($(cat "$W/n") + 1)); echo "$n" > "$W/n"
    if [ -s "$W/at" ] && [ "$n" -ge "$(cat "$W/at")" ]; then
        "$ENGINE" exec "$NAME" psql -qAtX -U ejabberd -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE pid <> pg_backend_pid() AND backend_type = 'client backend'" >/dev/null
        exec 9>&-; return 1
    fi
    exec 9>&-
}
gone() { echo "the test took the database away" >&2; exit 2; }
run() { "$ENGINE" exec -i "$NAME" env PGUSER=ejabberd PGDATABASE=ejabberd "$@"; }
step || gone
case " $* " in
    # (when psql ends, by an error say, the session ends with it: nobody reads on and holds its pipes)
    *" -f - "*) exec 3<&0; run "$@" < <(while IFS= read -r l <&3; do case $l in '\echo '*) step || break ;; esac; printf '%s\n' "$l"; done) 3<&- && rc=0 || rc=$?
        kill $! 2>/dev/null; exit $rc ;;
    *) run "$@" ;;
esac
S
chmod +x pg
# (what of the node `uploads` needs: a directory)
printf '#!/usr/bin/env bash\nexport EJABBERD_MACRO_XMPP_DOMAIN=green.example\nexec "${@//\\/opt\\/ejabberd\\/upload/%s}"\n' "$W/store" > node; chmod +x node
export NAME MIGRATE_PG=$W/pg MIGRATE_NODE=$W/node ERLANG_COOKIE=cookie
# m COMMAND [WORD=VALUE...] SOURCE...
m() {
    local command=$1 words=(); shift
    while [[ ${1:-} == IMPORT_*=* ]]; do words+=("$1"); shift; done
    env IMPORT="$*" ${words[@]+"${words[@]}"} timeout 300 "$root/migrate/migrate.sh" "$command" > out 2>&1
}

# (the sources, every file of them)
as_it_was() { (cd "$W" && find red green -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum); }
as_it_was > sources
# broken WHAT DONE BEFORE COMMAND...: run whole once for its number of steps,
# then with the database gone at some of them. DONE: what it says when done;
# BEFORE: shell that puts back what a whole run did.
broken() {
    local what=$1 done=$2 before=$3 total at bad='' places=0 ended
    shift 3
    [ -z "${ONLY:-}" ] || [ "$ONLY" = "$what" ] || return 0
    eval "$before"; : > at; echo 0 > n
    m "$@" || { cat out; echo "FAIL  $what, undisturbed"; fail=1; return 0; }
    total=$(cat n)
    for at in $(seq "$total"); do
        [ "$STEPS" = 0 ] || [ "$total" -le "$STEPS" ] || [ "$at" = 1 ] || [ $(((at - 1) * STEPS / total)) != $(((at - 2) * STEPS / total)) ] || [ "$at" = "$total" ] || continue
        : > at; eval "$before"; echo 0 > n; echo "$at" > at
        m "$@" && ended=well || ended=not
        [ "$(cat n)" -ge "$at" ] || { echo "--    $what: ended before its step $at this time ($(cat n))"; continue; }
        places=$((places + 1))
        [ $ended = not ] || bad+=" $at(ended well)"
        # (a look has no word for its end: what it prints of each source comes before its last question)
        [ "$what" = check ] || ! grep -q "$done" out || bad+=" $at(said it was done)"
        grep -qi 'took the database\|terminat\|a part failed\|not restored\|connection' out || { bad+=" $at(did not say why)"; tail -3 out; }
        as_it_was | cmp -s sources - || bad+=" $at(a source is changed)"
        # (what a broken `tables` left is in the way of the next: setup takes it away. Else it is no hindrance)
        : > at; echo 0 > n
        [ "$what" != tables ] || eval "$before"
        m "$@" && grep -q "$done" out || { bad+=" $at(the same command again does not end well)"; tail -3 out; }
    done
    check "$what: $places of $total places$bad" [ -z "$bad" ]
}
clean() {
    q -c "SET client_min_messages = error; DROP SCHEMA IF EXISTS migrate CASCADE; TRUNCATE $empty CASCADE"
    q -c "SET client_min_messages = error" -c "DROP DATABASE IF EXISTS migrate_1 WITH (FORCE)"
}
broken check "^  green.example: " clean check red green
broken tables "tables: done" clean tables red green
[ -z "${ONLY:-}" ] || [ "$ONLY" = tables ] || { clean; : > at; echo 0 > n; m tables red green; }
broken report "everything accounted for" : report red
check "as many messages as the sources have" [ "$(q -c 'SELECT count(*) FROM archive')" = 557 ]
# ---- the awkward names, through every command
[ -n "${ONLY:-}" ] || {
    : > at; echo 0 > n
    names="'back\\slash', 'quo''te', 'per%cent_', E'line\\nbreak', '\$(id)\"\`', '\\27\\5c'"
    sum() { q ${1:+-d "$1"} -c "SELECT count(*), sum(hashtext(x)::bigint) FROM (SELECT DISTINCT username x FROM users WHERE username IN ($names) UNION ALL SELECT username || jid || grp FROM rostergroups UNION ALL SELECT username || namespace FROM private_storage
        UNION ALL SELECT host || node FROM pubsub_node UNION ALL SELECT itemid FROM pubsub_item UNION ALL SELECT name FROM muc_room UNION ALL SELECT username || nick FROM archive WHERE timestamp < 1650000000000000 AND username <> 'ann') y"; }
    check "awkward names are here as in the source" [ "$(sum)" = "$(sum source)" ]
    ! m tables red green; check "a second import into it is refused" grep -q "an import is for an empty one" out
    check "a password in the clear is three hashes here, and nowhere in the staging base" \
        [ "$(q -c "SELECT array_agg(type ORDER BY type) FROM users WHERE username = 'u1'") $(q -d migrate_1 -c "SELECT count(*) FROM users WHERE type = 1 OR password = 'x'")" = "{2,3,4} 0" ]
    # a list: two that do not come are closed, and nobody else goes
    printf '%s\n' 'drop per%cent_@red.example' 'drop u9@red.example' 'keep back\slash@red.example red' "keep quo'te@red.example" > list
    clean; m tables IMPORT_LIST=list red green || cat out
    check "who was dropped is not here, and closed" [ "$(q -c "SELECT (SELECT count(DISTINCT username) FROM users WHERE username IN ($names)), (SELECT string_agg(username, ' ' ORDER BY username) FROM tombstones)")" = "5|per%cent_ u9" ]
    check "nor is anything of them" [ "$(q -c "SELECT (SELECT count(*) FROM archive WHERE username IN ('per%cent_', 'u9')) + (SELECT count(*) FROM private_storage WHERE username = 'per%cent_') + (SELECT count(*) FROM pubsub_node WHERE host LIKE 'per\%%') + (SELECT count(*) FROM pubsub_item WHERE itemid LIKE 'per\%%')")" = 0 ]
    m report IMPORT_LIST=list red || cat out; check "the report agrees" grep -q "everything accounted for" out
    # a source's file of such a name, and its place
    clean; m check red green || cat out
    check "files of awkward names are counted" grep -q "files: 2 come" out
    # the dry run: a database of its own, and a list that can be given back
    DOMAIN=red.example DOMAINS=red.example,green.example MIGRATE_PG='' MIGRATE_NODE='' m dry-run red green || cat out
    L=$root/state/red.example.import/list
    check "the dry run says what comes, and writes a list" eval 'grep -q "nothing stands in the way" out && grep -qF "keep back\slash@red.example red" "$L" && grep -q "^1 names hold a space or a control" out'
    check "the target knows nothing of it" [ "$(q -c "SELECT count(*) FROM users")" = 0 ]
    DOMAIN=red.example DOMAINS=red.example,green.example MIGRATE_PG='' MIGRATE_NODE='' m dry-run IMPORT_LIST="$L" red green
    check "and takes its own list" grep -q "nothing stands in the way" out
    rm -r "${L%/*}"
    # several sources: what cannot be one deployment is said by name, and nothing is imported
    clashes() { q -c "SET client_min_messages = error" -c "DELETE FROM migrate.address" -c "INSERT INTO migrate.address VALUES $1" >/dev/null; q -c "SELECT migrate.clashes($2)"; }
    cp -r red red2; m check red red2 || true
    check "the same addresses in two sources" grep -q "PROBLEM: 1[0-9] addresses are in more than one source" out
    clean; m tables red red2 || true
    check "stops the import before it begins" eval 'grep -q "addresses are in more than one source" out && [ "$(q -c "SELECT count(*) FROM users")" = 0 ]'
    m check red green || true
    check "a gateway beside a source is named" grep -q "not moved, it runs beside the server: telegram.red.example (red)" out
    a="('one', 'a.example', 'accounts'), ('one', 'conference.a.example', 'rooms'), ('two', 'b.example', 'accounts'), ('two', 'muc.b.example', 'rooms')"
    check "a domain the deployment has not" grep -qF 'b.example (two) is no domain of this deployment: DOMAINS=a.example,c.example,b.example' <<<"$(clashes "$a" "ARRAY['a.example', 'c.example']")"
    check "and when it has them all, nothing" [ -z "$(clashes "$a" "ARRAY['a.example', 'b.example']")" ]
    check "an address that is a domain here and rooms there" grep -q "x.example is an address for accounts in one source and for rooms in another" <<<"$(clashes "('one', 'x.example', 'accounts'), ('two', 'x.example', 'rooms')" NULL)"
}
# (there has to be an import to finish)
imported() { clean; m tables red green || { cat out; echo "FAIL  the import before finish"; fail=1; }; }
broken finish "finish: done" imported finish
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
