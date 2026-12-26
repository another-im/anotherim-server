#!/usr/bin/env bash
# An ejabberd that keeps everything in Mnesia, with thousands of entries in each
# table, comes over whole however its server ended (docs/migrate.md): each
# table's count in the old server while it ran beside the count in the new
# database. And what a dump lacks is said and stops the import.
#
#   tests/migrate-mnesia.sh [IMAGE]      `make test-migrate-mnesia`
#   OLD="26.12 26.09"      the old server's versions
#   MANY=3000 ARCHIVE="2000 20000"   entries of each table; messages of one person
#   RUNS=1                 how often each
#   ENDS="stop order"      stop: the engine stops the container, which kills ProcessOne's; order: ejabberdctl stop
#   KEEP=DIR               the dumps stay there
#   MIGRATE=DIR            another tree's migrate/, to see it fail
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
export IMAGE=${1:-${IMAGE:-localhost/anotherim-server:latest}} ENGINE
OLD=${OLD:-26.12 26.09} MANY=${MANY:-3000} ARCHIVE=${ARCHIVE:-2000 20000} RUNS=${RUNS:-1} ENDS=${ENDS:-stop order}
MIGRATE=${MIGRATE:-$root/migrate}
NAME=${NAME:-migrate-mnesia-$$}
PG_IMAGE=$(sed -n 's/^POSTGRES_IMAGE ?= //p' "$root/Makefile")
W=$(mktemp -d "$root/.migrate-mnesia-XXXXXX")
on_exit '"$ENGINE" rm -f -t 0 -v "$NAME" "$NAME-old" >/dev/null 2>&1; rm -rf "$W"'
D=red.example
"$ENGINE" run -d --name "$NAME" --network none --shm-size 256m --tmpfs /var/lib/postgresql/data -e POSTGRES_USER=ejabberd -e POSTGRES_PASSWORD=rig -e POSTGRES_DB=ejabberd "$PG_IMAGE" >/dev/null
q() { "$ENGINE" exec -i "$NAME" psql -qAtX -U ejabberd -v ON_ERROR_STOP=1 "$@"; }
wait_for 60 eval '"$ENGINE" exec "$NAME" psql -qAtX -h 127.0.0.1 -U ejabberd -c "SELECT 1" >/dev/null 2>&1' || { echo "no PostgreSQL"; exit 1; }
"$ENGINE" run --rm --network none --entrypoint sh "$IMAGE" -c "cat \$(find / -name pg.new.sql -path '*sql*' 2>/dev/null | head -1)" > "$W/new.sql"
fresh() {
    q -c "SET client_min_messages = error" -c "DROP DATABASE IF EXISTS migrate_1 WITH (FORCE)"
    q -c "SET client_min_messages = error; DROP SCHEMA IF EXISTS migrate CASCADE; DROP SCHEMA public CASCADE; CREATE SCHEMA public"
    q < "$root/ejabberd/sql/archive-partitioned.sql" >/dev/null
    "$ENGINE" exec -i "$NAME" psql -qAtX -U ejabberd < "$W/new.sql" >/dev/null 2>&1 || true
    q < "$root/ejabberd/sql/modules.sql" >/dev/null 2>&1
    q -c "CREATE TABLE IF NOT EXISTS tombstones (username text NOT NULL, server_host text NOT NULL DEFAULT '', deleted_at bigint NOT NULL); CREATE UNIQUE INDEX IF NOT EXISTS i_t ON tombstones (server_host, username)" 2>/dev/null
}
export MIGRATE_PG="$ENGINE exec -i $NAME env PGUSER=ejabberd PGDATABASE=ejabberd" MIGRATE_NODE=false ERLANG_COOKIE=cookie
m() { env IMPORT="$W/dump" IMPORT_ACCEPT="${accept:-}" timeout 1800 "$MIGRATE/migrate.sh" "$1" > "$W/out" 2>&1; }
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj "/CN=$D" -keyout "$W/k.pem" -out "$W/c.pem" 2>/dev/null
mkdir "$W/certs"; cat "$W/c.pem" "$W/k.pem" > "$W/certs/server.pem"; chmod -R a+rX "$W/certs"; chmod a+rx "$W"
sed "s/@DOMAINS@/\"$D\"/; s/@SQL@/none/; s/@DATABASE@/none/; s/@DB@/mnesia/; s/@ARCHIVE@/mnesia/; s/@PASSWORDS@/plain/; s/@MULTIHOST@/false/; /sql_schema/d" "$here/migrate/ejabberd.yml" > "$W/ejabberd.yml"
chmod a+r "$W/ejabberd.yml"
old() { "$ENGINE" exec -i "$NAME-old" "$@"; }
call() { old sh -c 'exec "$(ls /opt/ejabberd-*/erts-*/bin/erl_call | head -1)" -sname ejabberd@localhost -c "$(cat $HOME/.erlang.cookie)" -e'; }
# source VERSION ARCHIVE END: fills an old server, dumps it while it runs and once more when it has ended; its counts in $W/had
source_() {
    "$ENGINE" rm -f -t 0 -v "$NAME-old" >/dev/null 2>&1 || true; rm -rf "$W/dump"
    "$ENGINE" run -d --name "$NAME-old" --network none --cpus 2 -v "$W/ejabberd.yml:/opt/ejabberd/conf/ejabberd.yml:ro,z" -v "$W/certs:/certs:ro,z" "ghcr.io/processone/ejabberd:$1" >/dev/null
    wait_for 60 old sh -c '[ -s "$HOME/.erlang.cookie" ]'; wait_for 60 eval 'old ejabberdctl status >/dev/null 2>&1'
    old sh -c 'cat > /tmp/fill_many.erl' < "$here/migrate/fill_many.erl"
    echo "{ok, M, B} = compile:file(\"/tmp/fill_many.erl\", [binary]), {module, M} = code:load_binary(M, \"\", B), M:run(<<\"$D\">>, $MANY, $2)." | call > "$W/filled"
    grep -q '^{ok, ok}' "$W/filled" || { cat "$W/filled"; echo "the old server could not be filled"; exit 1; }
    echo 'fill_many:count().' | call | tr -d ' \n' | grep -o '{[a-z_]*,[0-9]*}' | tr -d '{}' | tr ',' ' ' > "$W/had"
    CONTAINER="$NAME-old" "$MIGRATE/export-ejabberd.sh" "$W/dump" > "$W/said" 2>&1 || { cat "$W/said"; exit 1; }
    [ "$3" != live ] || return 0
    if [ "$3" = order ]; then old ejabberdctl stop >/dev/null 2>&1 || true; "$ENGINE" wait "$NAME-old" >/dev/null
    else "$ENGINE" stop -t 60 "$NAME-old" >/dev/null 2>&1; fi
    CONTAINER="$NAME-old" "$MIGRATE/export-ejabberd.sh" "$W/dump" > "$W/said" 2>&1 || { cat "$W/said"; exit 1; }
}
# (each table's rows in the new database, by the old server's names)
here_now() {
    q -F ' ' <<'S'
SELECT * FROM (VALUES ('archive_msg', (SELECT count(*) FROM archive)), ('archive_prefs', (SELECT count(*) FROM archive_prefs)), ('last_activity', (SELECT count(*) FROM last)),
    ('offline_msg', (SELECT count(*) FROM spool)), ('passwd', (SELECT count(DISTINCT username) FROM users)), ('privacy', (SELECT count(DISTINCT username) FROM privacy_list)),
    ('private_storage', (SELECT count(*) FROM private_storage)), ('pubsub_item', (SELECT count(*) FROM pubsub_item)), ('pubsub_node', (SELECT count(*) FROM pubsub_node)),
    ('push_session', (SELECT count(*) FROM push_session)), ('roster', (SELECT count(*) FROM rosterusers)), ('vcard', (SELECT count(*) FROM vcard))) x ORDER BY 1
S
}
echo "--- the count of an open file, on random ones"
fuzz() {
    "$ENGINE" run --rm --network none --user 0:0 --entrypoint sh -v "$MIGRATE:/m:ro,z" -v "$here/migrate:/t:ro,z" "$IMAGE" -c 'cd /tmp; e=$(ls -d /opt/ejabberd-*/ | head -1); e=${e%/}; b=$(ls "$e"/releases/*/start_clean.boot | head -1)
        ERL_LIBS=$e/lib exec "$e"/erts-*/bin/erl -boot "${b%.boot}" -boot_var RELEASE_LIB "$e/lib" -noshell -pa /tmp -eval "[{ok, _} = compile:file(F, [export_all, nowarn_export_all]) || F <- [\"/m/migrate_xep0227.erl\", \"/m/migrate_mnesia.erl\", \"/t/mnesia_fuzz.erl\"]], mnesia_fuzz:run('"$1"', 180)."' 2>&1 | grep -v "^$\|^=\|not properly closed" | cut -c1-300
}
for seed in 1 2 3 $RANDOM; do fuzz "$seed" > "$W/fuzz" || true; sed 's/^/      /' "$W/fuzz"; check "seed $seed: every row of every file is counted, and the repair is whole" grep -q ": 180 files, .* 0 wrong" "$W/fuzz"; done

for version in $OLD; do for messages in $ARCHIVE; do for end in $ENDS; do for run in $(seq "$RUNS"); do
    what="$version, $messages messages, ended by $end$([ "$RUNS" = 1 ] || echo ", run $run")"
    source_ "$version" "$messages" "$end"; fresh; accept=
    mkdir -p "$W/dump/files"     # (nobody sent a file)
    m check || true; cp "$W/out" "$W/checked"
    m tables && ok=yes || ok=no
    here_now > "$W/now"
    echo "      $what: $(LC_ALL=C sort "$W/had" | LC_ALL=C join - <(LC_ALL=C sort "$W/now") | awk '{ printf "%s %s/%s  ", $1, $2, $3 }')"
    check "$what: every table whole, had/here" eval '[ $ok = yes ] && cmp -s <(LC_ALL=C sort "$W/had") <(LC_ALL=C sort "$W/now")'
    [ $ok = yes ] || tail -n 4 "$W/out" | cut -c1-400
    check "  the pictures too, to the last byte" [ "$(q -c "SELECT count(*) FROM vcard WHERE length(vcard) > 12000") $(q -c "SELECT count(*) FROM pubsub_item WHERE length(payload) > 12000")" = "$((MANY / 10)) $((MANY / 10))" ]
    if [ "$end" = stop ]; then
        check "  the export says that the server did not end in order, and what not to do" grep -q "did not end in order.*Do NOT start this ejabberd again" "$W/said"
        check "  so does the check, with the tables" grep -q "left tables open. They were read whole.*archive_msg ($messages)" "$W/checked"
    else check "  nothing is said of open tables" eval '! grep -q "left tables open\|did not end in order" "$W/checked" "$W/said"'; fi
    if [ -n "${KEEP:-}" ]; then mkdir -p "$KEEP"; cp -r "$W/dump" "$KEEP/$version-$messages-$end-$run"; cp "$W/had" "$W/now" "$W/checked" "$KEEP/$version-$messages-$end-$run/"; fi
done; done; done; done

echo "--- a dump that lacks rows the old server had"
sed -i "s/^\(count	-	archive_msg	\).*/\1999999/" "$W/dump/found"; (cd "$W/dump" && sha256sum $(awk '{ print $2 }' SHA256SUMS) > s && mv s SHA256SUMS)
fresh; m check || true
check "the check stops there, with both numbers" grep -q "PROBLEM: dump: the old server had 999999 rows in archive_msg when the first dump was made, and in this dump there are $messages" "$W/out"
fresh; m tables || true; m report || true
check "without the word the report is no \"accounted for\"" eval '! grep -q "everything accounted for" "$W/out" && grep -q "WRONG: the old server had 999999 rows" "$W/out"'
sed -i '/^count/d' "$W/dump/found"; (cd "$W/dump" && sha256sum $(awk '{ print $2 }' SHA256SUMS) > s && mv s SHA256SUMS)
fresh; m check || true
check "a dump of an older export says that nothing was compared" grep -q "does not say how many rows the old server had" "$W/out"
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
