#!/usr/bin/env bash
# The message archive partitioned by month (ejabberd/sql/archive-partitioned.sql,
# ejabberd/sql/migrate/): a plain archive of prod's shape migrated while a
# writer inserts, then the image on it; a fresh database; a plain archive
# ejabberd made first. postgres:17 containers capped at 2 CPUs and 2 GB,
# nothing published on the host.
#
#   tests/archive-partition.sh [IMAGE]    `make test-archive-partition`;
#                                         ROWS=1000000 the archive's rows (~1.2 GB with indexes), KEEP=1,
#                                         PLANS=DIR keeps the EXPLAIN ANALYZE outputs there
#
# Checked: ROWS rows of 300 users (some write far more than others) over
# the last 14 months, xml and txt of realistic sizes, in a plain archive
# with upstream's indexes but one; step 1 (the missing index built
# concurrently, the CHECK validated) and step 2 (the swap, timed) while
# pgbench inserts 100 rows a second with prepared statements as ejabberd
# does: no insert fails, the rows and the bytes of xml are those before
# plus the writer's, every old row in the history partition archive_old,
# rows of later months in their month, past the months in archive_default
# and moved out of it by anotherim_archive_partitions, two of whose calls
# at once make each month once. EXPLAIN of mod_mam's last page, of a page
# within a time bound and mod_account_quota's queries: the (server_host,
# username, timestamp) index, the months outside the bound pruned; their
# times are shown (EXPLAIN ANALYZE, 26 and 62 partitions). The rollback,
# on a copy made before: a plain table again with every row, its index
# names and the sequence. Then the image on the migrated database: it
# starts with no schema error, a migrated user's whole archive pages back
# over MAM, a new message is archived, account_quota_usage measures the
# archive and account_quota_cleanup_account trims it. A fresh database
# (archive-partitioned.sql by the postgres init, as the bundled one runs
# it): ejabberd's update_sql_schema leaves the partitioned table and its
# indexes alone, MAM and the quota work, and so after a restart. A plain
# archive ejabberd made (the file not applied first): steps 1 and 2 with
# ejabberd running, its messages still there and new ones archived.
# Exit status 0 when every check holds.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
PG_IMAGE=${PG_IMAGE:-docker.io/library/postgres:17}
ROWS=${ROWS:-1000000}
DOMAIN=archive.test
IP=192.0.2.7
PG=anotherim-server-archive-pg-$$
PG2=anotherim-server-archive-pg2-$$
NAME=anotherim-server-archive-test-$$
base=$NAME
state=$root/state/$DOMAIN
tmp=$(mktemp -d)
cap=(--cpus 2 --memory 2g)

cleanup() {
    touch "$tmp/stop"
    wait 2>/dev/null || true
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $PG $PG2 $base-*"; else
        # the servers first: the postgres containers hold their network namespaces
        for c in $("$ENGINE" ps -a --format '{{.Names}}' | grep -E "^$base-") $PG $PG2; do
            "$ENGINE" rm -fv -v "$c" >/dev/null 2>&1 || true
        done
    fi
    rm -rf "$tmp"
}
on_exit cleanup

# pg CONTAINER [RUN-OPTION...]: postgres as CONTAINER, until it answers
pg() {
    local c=$1; shift
    "$ENGINE" run -d --name "$c" "${cap[@]}" -e POSTGRES_USER=ejabberd -e POSTGRES_PASSWORD=pg-secret \
        -e POSTGRES_DB=ejabberd -v "$root/ejabberd/sql:/sql:ro,z" "$@" "$PG_IMAGE" \
        -c shared_buffers=256MB -c max_wal_size=4GB >/dev/null
    # the init's own server answers before the real one starts: its log's second "ready"
    wait_for 120 sh -c "$ENGINE logs $c 2>&1 | grep -c 'ready to accept connections' | grep -v '^[01]\$' >/dev/null" \
        || { echo "postgres did not start"; "$ENGINE" logs "$c" | tail; exit 1; }
}
# sql [-C CONTAINER] [-d DB] ARGS...: psql, unaligned, tuples only
sql() {
    local db=ejabberd c=$PG
    while :; do case $1 in -d) db=$2; shift 2 ;; -C) c=$2; shift 2 ;; *) break ;; esac; done
    "$ENGINE" exec -i "$c" psql -U ejabberd -d "$db" -v ON_ERROR_STOP=1 -qAt "$@"
}
ms() { echo $(( ($(date +%s%N) - $1) / 1000000 )); }

# $tmp/conf-DB: the image's conf/, writable (set_opt's sed -i); an image
# still on SQLite gets ejabberd.yml on PostgreSQL here, database DB on
# 127.0.0.1 (one on PostgreSQL takes the macros server gives it)
pg_conf() {
    local d=$tmp/conf-$1
    mkdir -p "$d"
    "$ENGINE" run --rm --entrypoint tar "$IMAGE" -C /opt/ejabberd/conf -c . | tar -x -C "$d"
    sed -i -e 's/^auth_method: AUTH_METHOD$/auth_method: sql/' \
        -e "s|^sql_type: sqlite\$|sql_type: pgsql\nsql_server: 127.0.0.1\nsql_username: ejabberd\nsql_password: pg-secret|" \
        -e "s|^sql_database: /opt/ejabberd/.*|sql_database: $1|" "$d/ejabberd.yml"
    chmod -R a+rwX "$d"
    grep -q '^sql_type: pgsql$' "$d/ejabberd.yml"
}
# server PGCONTAINER DB TAG: the image as $base-TAG (NAME) in PGCONTAINER's
# network namespace on its database DB, then server_up
server() {
    pg_conf "$2"
    NAME=$base-$3
    "$ENGINE" run -d --log-driver "$RIG_LOG" --name "$NAME" --network "container:$1" "${cap[@]}" \
        --env-file "$state/settings.env" --env-file "$state/secrets.env" \
        -e EJABBERD_MACRO_SQL_HOST=127.0.0.1 -e EJABBERD_MACRO_SQL_DATABASE="$2" \
        -e EJABBERD_MACRO_SQL_USER=ejabberd -e EJABBERD_MACRO_SQL_PASSWORD=pg-secret \
        -v "$state/certs:/opt/ejabberd/conf/certs:ro,z" -v "$tmp/conf-$2:/opt/ejabberd/conf:z" "$IMAGE" >/dev/null
    server_up
}
client() {  # client ARGS...: its output in $out, and shown
    out=$(xmpp_client "container:$NAME" "$@" 2>&1 || true)
    echo "$out" | sed 's/^/      /'
}
part() { ctl account_quota_usage "$1" "$DOMAIN" | awk -v p="$2" '$1 == p { print $2 }'; }
set_opt() {  # mod_account_quota's OPTION VALUE in the running server
    "$ENGINE" exec "$NAME" sh -c "c=/opt/ejabberd/conf/ejabberd.yml
        sed -i '/^  mod_account_quota:\$/,/^  [a-z]/{/^    $1: /d}' \$c
        sed -i 's/^  mod_account_quota:\$/&\n    $1: $2/' \$c
        grep -qx '    $1: $2' \$c && ejabberdctl reload_config" >/dev/null
}
no_schema_error() {
    ! "$ENGINE" logs "$NAME" 2>&1 | grep -E "Can't update SQL schema|Failed to (create|update) table|\[error\].*(sql|archive)"
}
# quota USER: usage measured as the SQL sums it; a limit under it trims the
# oldest rows (DB the database, BYTES its rows' bytes)
quota() {
    local u=$1 db=$2 bytes
    bytes=$(sql -C "$PGC" -d "$db" -c "SELECT sum(octet_length(xml)) FROM archive WHERE server_host = '$DOMAIN' AND username = '$u'")
    check "account_quota_usage measures $u's archive: $bytes bytes" [ "$(part "$u" mam)" = "$bytes" ]
    set_opt limit $((bytes / 2))
    out=$(ctl account_quota_cleanup_account "$u" "$DOMAIN"); echo "      $out"
    check "account_quota_cleanup_account trims $u's oldest messages, to the limit" \
        sh -c "[ \"\$($ENGINE exec $NAME ejabberdctl account_quota_usage $u $DOMAIN | awk '\$1 == \"total\" { print \$2 }')\" -le $((bytes / 2)) ] && echo '$out' | grep ' [1-9][0-9]* archived messages' >/dev/null"
}

make_env
certs

echo "== a plain archive of prod's shape: $ROWS rows"
pg "$PG"
PGC=$PG
t=$(date +%s%N)
sql -v rows="$ROWS" -v dom="$DOMAIN" <<'EOF'
-- as ejabberd 26.09's pg.new.sql makes it, the origin_id index missing
CREATE TABLE archive (
    username text NOT NULL, server_host text NOT NULL, timestamp BIGINT NOT NULL,
    peer text NOT NULL, bare_peer text NOT NULL, xml text NOT NULL, txt text,
    id BIGSERIAL, kind text, nick text, origin_id text,
    created_at TIMESTAMP NOT NULL DEFAULT now());
CREATE TABLE archive_prefs (username text NOT NULL, server_host text NOT NULL, def text NOT NULL,
    always text NOT NULL, never text NOT NULL, created_at TIMESTAMP NOT NULL DEFAULT now(),
    PRIMARY KEY (server_host, username));
CREATE TABLE schema_version (module text NOT NULL, version bigint NOT NULL, PRIMARY KEY (module));
INSERT INTO schema_version VALUES ('mod_mam_sql', 2);
SET synchronous_commit = off;
-- in time order, as written; user k of 300 with a share ~ 1/sqrt(k)
INSERT INTO archive (username, server_host, timestamp, peer, bare_peer, xml, txt, kind, nick, origin_id, created_at)
SELECT 'u' || u, :'dom', ts, format('c%s@%s/phone', c, :'dom'), format('c%s@%s', c, :'dom'),
       format('<message xmlns=''jabber:client'' from=''c%s@%s/phone'' to=''u%s@%s'' type=''chat'' id=''g%s''>'
              '<origin-id xmlns=''urn:xmpp:sid:0'' id=''%s''/><body>m%s:%s</body></message>',
              c, :'dom', u, :'dom', g, oid, g, body),
       body, 'chat', '', oid, to_timestamp(ts / 1e6)
FROM (SELECT g, 1 + floor(300 * random() ^ 2)::int AS u, 1 + floor(50 * random())::int AS c,
             s0 + g * ((s1 - s0) / :rows) + floor(random() * 1000)::bigint AS ts, md5(g::text) AS oid,
             substr(repeat('Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod. ', 14),
                    1 + floor(random() * 100)::int, 40 + floor(random() * 660)::int) AS body
      FROM generate_series(1, :rows) g,
           (SELECT (extract(epoch FROM now() - interval '14 months') * 1e6)::bigint AS s0,
                   (extract(epoch FROM now()) * 1e6)::bigint - 60000000 AS s1) b) r;
CREATE INDEX i_archive_sh_username_timestamp ON archive USING btree (server_host, username, timestamp);
CREATE INDEX i_archive_sh_username_peer ON archive USING btree (server_host, username, peer);
CREATE INDEX i_archive_sh_username_bare_peer ON archive USING btree (server_host, username, bare_peer);
CREATE INDEX i_archive_sh_timestamp ON archive USING btree (server_host, timestamp);
VACUUM ANALYZE archive;
EOF
echo "      loaded in $(ms $t) ms: $(sql -c "SELECT pg_size_pretty(pg_total_relation_size('archive'))") with its indexes"
rows0=$(sql -c "SELECT count(*) FROM archive")
bytes0=$(sql -c "SELECT sum(length(xml)) FROM archive")
check "the archive has its $ROWS rows" [ "$rows0" = "$ROWS" ]
sql -d postgres -c "CREATE DATABASE copy TEMPLATE ejabberd"

echo "== the migration, a writer inserting"
"$ENGINE" exec -i "$PG" sh -c 'cat > /tmp/w.sql' <<EOF
\set u random(1, 300)
INSERT INTO archive (username, server_host, timestamp, peer, bare_peer, xml, txt, kind, origin_id) VALUES ('w' || :u, '$DOMAIN', (extract(epoch FROM clock_timestamp()) * 1000000)::bigint, 'writer@$DOMAIN/w', 'writer@$DOMAIN', '<message/>', 'w', 'chat', md5(random()::text));
EOF
writer() {  # until $tmp/stop: pgbench 5 s at a time, 4 clients, 100 inserts a second
    local i=0
    while [ ! -e "$tmp/stop" ]; do
        i=$((i + 1))
        "$ENGINE" exec "$PG" pgbench -U ejabberd -n -M prepared -c 4 -R 100 -T 5 -f /tmp/w.sql \
            -l --log-prefix=/tmp/wlog ejabberd >"$tmp/writer-$i.out" 2>&1 || echo "run $i: exit $?" >>"$tmp/writer.fail"
    done
}
writer &
wpid=$!
sleep 3
t=$(date +%s%N)
sql -f /sql/migrate/archive-migrate-1.sql | sed 's/^/      /'
step1=$(ms $t)
check "step 1 built the missing index (origin_id) concurrently" \
    [ "$(sql -c "SELECT count(*) FROM pg_indexes WHERE tablename = 'archive' AND indexdef LIKE '%(server_host, username, origin_id)'")" = 1 ]
sleep 2
t=$(date +%s%N) t2=$(date +%s%6N)
sql -f /sql/migrate/archive-migrate-2.sql 2>&1 | sed -e '/^[0-9]*$/d' -e 's/^/      /'
step2=$(ms $t) t2end=$(date +%s%6N)
sleep 3
touch "$tmp/stop"
wait $wpid
echo "      step 1 (online) $step1 ms, step 2 (the swap, with the partitions after it) $step2 ms"
"$ENGINE" exec "$PG" sh -c 'cat /tmp/wlog*' >"$tmp/wlog"
written=$(sql -c "SELECT count(*) FROM archive WHERE peer = 'writer@$DOMAIN/w'")
echo "      the writer: $(wc -l <"$tmp/wlog") inserts logged, $written in the archive, the slowest" \
     "$(awk '$3 > m { m = $3 } END { printf "%.0f", m / 1000 }' "$tmp/wlog") ms" \
     "(p99 $(awk '{ print $3 }' "$tmp/wlog" | sort -n | awk '{ a[NR] = $1 } END { printf "%.1f", a[int(NR * 0.99)] / 1000 }') ms)"
# the inserts begun during step 2: latency (µs) is the log's 3rd field, the end its 5th and 6th
echo "      inserts begun during step 2: $(awk -v a="$t2" -v b="$t2end" '{ s = $5 * 1000000 + $6 - $3 }
    s >= a && s <= b { n++; if ($3 > m) m = $3 } END { printf "%d, the slowest %.0f ms", n, m / 1000 }' "$tmp/wlog")"
check "no insert of the writer failed" sh -c "[ ! -e $tmp/writer.fail ] && ! grep -il 'error\|abort' $tmp/writer-*.out"
check "every insert logged is in the archive" [ "$written" = "$(wc -l <"$tmp/wlog")" -a "$written" -gt 0 ]
check "archive is partitioned, archive_old its partition" \
    [ "$(sql -c "SELECT relkind FROM pg_class WHERE relname = 'archive'")/$(sql -c "SELECT count(*) FROM pg_inherits WHERE inhparent = 'archive'::regclass AND inhrelid = 'archive_old'::regclass")" = p/1 ]
check "the rows and the bytes of xml as before, the writer's added" \
    [ "$(sql -c "SELECT count(*), sum(length(xml)) FROM archive WHERE peer <> 'writer@$DOMAIN/w'")" = "$rows0|$bytes0" ]
check "every old row in archive_old" \
    [ "$(sql -c "SELECT count(*) FROM archive_old WHERE peer <> 'writer@$DOMAIN/w'")" = "$rows0" ]
check "the id sequence goes on, owned by archive" \
    [ "$(sql -c "SELECT pg_get_serial_sequence('archive', 'id')")" = public.archive_id_seq -a \
      "$(sql -c "SELECT nextval('archive_id_seq') > max(id) FROM archive")" = t ]
check "archive_old's indexes are the parent's, none built (step 1's included)" \
    [ "$(sql -c "SELECT count(*) FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid WHERE c.relname IN
        ('i_archive_sh_username_timestamp', 'i_archive_sh_username_peer', 'i_archive_sh_username_bare_peer',
         'i_archive_sh_timestamp', 'archive_old_i_archive_server_host_username_origin_id')")" = 5 ]
cut=$(sql -c "SELECT substring(pg_get_constraintdef(oid) FROM '(\d+)') FROM pg_constraint WHERE conname = 'archive_old_range'")
echo "      cut: $cut ($(date -u -d @$((cut / 1000000)) +%F))"

# a row at NOW plus SECONDS: the partition it lands in
lands() {
    sql -c "INSERT INTO archive (username, server_host, timestamp, peer, bare_peer, xml) VALUES ('n', '$DOMAIN',
        (extract(epoch FROM now() + interval '$1 seconds') * 1e6)::bigint, 'n', 'n', '<n/>')
        RETURNING tableoid::regclass"
}
month() { date -u -d "@$(( $(date +%s) + $1 ))" +archive_y%Ym%m; }
d=86400
a=$(lands 0) b=$(lands $(( (cut / 1000000 - $(date +%s)) + 3 * d ))) c=$(lands $((60 * 31 * d)))
check "new rows land in archive_old before the cut ($a), in their month after it ($b), past the months in the default ($c)" \
    [ "$a" = archive_old -a "$b" = "$(month $(( (cut / 1000000 - $(date +%s)) + 3 * d )))" -a "$c" = archive_default ]
check "no row in archive_default for a month there is" \
    [ "$(sql -c "SELECT count(*) FROM archive_default WHERE timestamp < (SELECT max(substring(pg_get_expr(relpartbound, oid) FROM 'TO \(''(\d+)')::bigint) FROM pg_class WHERE relname LIKE 'archive_y%')")" = 0 ]
sql -c "SELECT anotherim_archive_partitions(36)" >"$tmp/p1" &
sql -c "SELECT anotherim_archive_partitions(36)" >"$tmp/p2"
wait $!
check "two calls at once: each of the 12 months more made once" [ "$(( $(cat "$tmp/p1") + $(cat "$tmp/p2") ))" = 12 ]
c2=$(sql -c "SELECT tableoid::regclass FROM archive WHERE username = 'n' AND xml = '<n/>' ORDER BY timestamp DESC LIMIT 1")
sql -c "SELECT anotherim_archive_partitions(72)" >/dev/null
c3=$(sql -c "SELECT tableoid::regclass FROM archive WHERE username = 'n' AND xml = '<n/>' ORDER BY timestamp DESC LIMIT 1")
check "the default's row moved into its month when made ($c2 -> $c3)" \
    [ "$c2" = archive_default -a "$c3" = "$(month $((60 * 31 * d)))" -a "$(sql -c "SELECT count(*) FROM archive_default")" = 0 ]
# back to 24 months ahead for the plans
sql -c "DO \$\$ DECLARE r record; BEGIN FOR r IN SELECT relname FROM pg_class WHERE relname LIKE 'archive_y%' AND relkind = 'r'
    AND substring(relname FROM 10 FOR 4)::int * 12 + substring(relname FROM 15 FOR 2)::int
        > (extract(year FROM now()) * 12 + extract(month FROM now()))::int + 24 LOOP EXECUTE format('DROP TABLE %I', r.relname); END LOOP; END \$\$"
sql -c "DELETE FROM archive WHERE username = 'n'; ANALYZE archive"

echo "== the queries (EXPLAIN ANALYZE)"
u=$(sql -c "SELECT username FROM archive_old WHERE username LIKE 'u%' GROUP BY username ORDER BY count(*) DESC LIMIT 1")
t1=$(sql -c "SELECT (extract(epoch FROM now() - interval '200 days') * 1e6)::bigint")
t2=$(sql -c "SELECT (extract(epoch FROM now() - interval '190 days') * 1e6)::bigint")
where="username = '$u' AND server_host = '$DOMAIN'"
declare -A q=(
    [last]="SELECT timestamp, xml, peer, kind, nick FROM (SELECT timestamp, xml, peer, kind, nick FROM archive WHERE $where ORDER BY timestamp DESC LIMIT 51) AS t ORDER BY timestamp ASC"
    [bound]="SELECT timestamp, xml, peer, kind, nick FROM archive WHERE $where AND timestamp >= $t1 AND timestamp <= $t2 ORDER BY timestamp ASC LIMIT 51"
    [count]="SELECT COUNT(*) FROM archive WHERE $where"
    [with]="SELECT timestamp, xml, peer, kind, nick FROM (SELECT timestamp, xml, peer, kind, nick FROM archive WHERE $where AND bare_peer = 'c7@$DOMAIN' ORDER BY timestamp DESC LIMIT 51) AS t ORDER BY timestamp ASC"
    [retract]="SELECT 1 FROM archive WHERE $where AND bare_peer = 'c7@$DOMAIN' AND origin_id = 'none'"
    [quota_bytes]="SELECT sum(octet_length(xml)) FROM archive WHERE server_host = '$DOMAIN' AND username = '$u'"
    [quota_page]="SELECT username, sum(octet_length(xml)) FROM archive WHERE server_host = '$DOMAIN' AND username > '' GROUP BY username ORDER BY username LIMIT 10"
    [quota_oldest]="SELECT timestamp, octet_length(xml) FROM archive WHERE server_host = '$DOMAIN' AND username = '$u' ORDER BY timestamp LIMIT 100"
    [ids]="SELECT COUNT(*) FROM archive WHERE timestamp IN ($t1, $t2)"
)
explain() {  # explain NAME [DB]: the plan in $tmp/plan-NAME (the second run in a session, as ejabberd's are), its times shown
    sql -d "${2:-ejabberd}" -c "EXPLAIN (ANALYZE) ${q[$1]}" -c '\echo ----' -c "EXPLAIN (ANALYZE, BUFFERS) ${q[$1]}" | sed '1,/^----$/d' >"$tmp/plan-$1"
    printf '      %-13s %s, %s\n' "$1" "$(grep 'Planning Time' "$tmp/plan-$1" | sed 's/ *Planning Time: /planning /')" \
        "$(grep 'Execution Time' "$tmp/plan-$1" | sed 's/ *Execution Time: /execution /')"
}
echo "      $u: $(sql -c "SELECT count(*) FROM archive WHERE $where") rows; $(sql -c "SELECT count(*) FROM pg_inherits WHERE inhparent = 'archive'::regclass") partitions"
for n in last bound count with retract quota_bytes quota_page quota_oldest ids; do explain $n; done
check "the last page: the (server_host, username, timestamp) index, backward, stopped at the LIMIT" \
    sh -c "grep -q 'Index Scan Backward using .*username_timestamp' $tmp/plan-last && grep -q 'Limit' $tmp/plan-last"
check "a page within a time bound: one month read, the others pruned" \
    sh -c "grep -q 'username_timestamp' $tmp/plan-bound && [ \$(grep -c 'on archive_' $tmp/plan-bound) = 1 ]"
check "the quota's: an account's bytes on an index of (server_host, username, ...), its oldest on (..., timestamp)" \
    sh -c "grep -Eq 'Scan.* (using|on) [a-z0-9_]*username' $tmp/plan-quota_bytes && grep -q 'Index Scan using .*username_timestamp' $tmp/plan-quota_oldest"
keep() { [ -z "${PLANS:-}" ] || for f in "$tmp"/plan-*; do cp "$f" "$PLANS/$1-${f##*/plan-}"; done; }
keep 26
sql -c "SELECT anotherim_archive_partitions(60)" >/dev/null
sql -c "ANALYZE archive"
echo "      with $(sql -c "SELECT count(*) FROM pg_inherits WHERE inhparent = 'archive'::regclass") partitions:"
for n in last bound count; do explain $n; done
keep 62

echo "== the rollback, on the copy made before"
echo "      the same queries on the copy, still plain:"
for n in last bound count quota_bytes quota_oldest; do explain $n copy; done
sql -d copy -f /sql/migrate/archive-migrate-1.sql >/dev/null
sql -d copy -f /sql/migrate/archive-migrate-2.sql >/dev/null
sql -d copy -c "INSERT INTO archive (username, server_host, timestamp, peer, bare_peer, xml) VALUES
    ('n', '$DOMAIN', (extract(epoch FROM now() + interval '60 days') * 1e6)::bigint, 'n', 'n', '<n/>'),
    ('n', '$DOMAIN', (extract(epoch FROM now() + interval '9 years') * 1e6)::bigint, 'n', 'n', '<n/>')"
t=$(date +%s%N)
sql -d copy -f /sql/migrate/archive-rollback.sql 2>&1 | sed 's/^/      /'
echo "      rollback $(ms $t) ms"
check "the copy's archive a plain table again, no partition left" \
    [ "$(sql -d copy -c "SELECT relkind FROM pg_class WHERE relname = 'archive'")/$(sql -d copy -c "SELECT count(*) FROM pg_class WHERE relname ~ '^archive_(y|default|old)'")" = r/0 ]
check "every row there: the old ones (bytes too) and the two of the months" \
    [ "$(sql -d copy -c "SELECT count(*), sum(length(xml)) FROM archive WHERE username <> 'n'")/$(sql -d copy -c "SELECT count(*) FROM archive WHERE username = 'n'")" = "$rows0|$bytes0/2" ]
check "its indexes under their names, the origin_id one step 1 made, the sequence its own" \
    [ "$(sql -d copy -c "SELECT string_agg(indexname, ' ' ORDER BY indexname) FROM pg_indexes WHERE tablename = 'archive'")/$(sql -d copy -c "SELECT pg_get_serial_sequence('archive', 'id')")" = \
      "i_archive_server_host_username_origin_id i_archive_sh_timestamp i_archive_sh_username_bare_peer i_archive_sh_username_peer i_archive_sh_username_timestamp/public.archive_id_seq" ]
sql -d postgres -c "DROP DATABASE copy"

echo "== the image on the migrated archive"
u=$(sql -c "SELECT username FROM archive_old WHERE username LIKE 'u%' GROUP BY username ORDER BY count(*) LIMIT 1")
where="username = '$u' AND server_host = '$DOMAIN'"
n=$(sql -c "SELECT count(*) FROM archive WHERE $where")
first=$(sql -c "SELECT substring(xml FROM '<body>(m[0-9]+):') FROM archive WHERE $where ORDER BY timestamp LIMIT 1")
last=$(sql -c "SELECT substring(xml FROM '<body>(m[0-9]+):') FROM archive WHERE $where ORDER BY timestamp DESC LIMIT 1")
server "$PG" ejabberd migrated
check "ejabberd starts on it, no schema error" no_schema_error
check "the archive still partitioned, nothing added to it" \
    [ "$(sql -c "SELECT relkind FROM pg_class WHERE relname = 'archive'")/$(sql -c "SELECT count(*) FROM pg_indexes WHERE tablename = 'archive'")" = p/5 ]
ctl register "$u" "$DOMAIN" "secret-$u" >/dev/null
ctl register admin "$DOMAIN" secret-admin >/dev/null
client held localhost 5223 "$u@$DOMAIN" "secret-$u"
check "$u's archive pages back over MAM: $n messages, $first to $last" has "mam: $n first $first last $last"
client mamfill localhost 5223 "admin@$DOMAIN" secret-admin "$u@$DOMAIN" 1 300
check "a new message to $u archived" \
    wait_for 10 sh -c "[ \"\$($ENGINE exec $PG psql -U ejabberd -qAt -c \"SELECT count(*) FROM archive WHERE $where\")\" = $((n + 1)) ]"
quota "$u" ejabberd
"$ENGINE" rm -fv -v "$NAME" >/dev/null

echo "== a fresh database: archive-partitioned.sql by the postgres init"
pg "$PG2" -v "$root/ejabberd/sql:/docker-entrypoint-initdb.d:ro,z"
PGC=$PG2
server "$PG2" ejabberd fresh
check "ejabberd starts, no schema error" no_schema_error
fresh() {
    [ "$(sql -C "$PG2" -c "SELECT relkind FROM pg_class WHERE relname = 'archive'")" = p ] &&
    [ "$(sql -C "$PG2" -c "SELECT count(*) FROM pg_indexes WHERE tablename = 'archive'")" = 5 ] &&
    [ "$(sql -C "$PG2" -c "SELECT count(*) FROM pg_indexes WHERE tablename = 'archive_prefs'")" = 1 ] &&
    [ "$(sql -C "$PG2" -c "SELECT version FROM schema_version WHERE module = 'mod_mam_sql'")" = 2 ]
}
check "update_sql_schema left it partitioned, its 5 indexes alone, archive_prefs one key" fresh
ctl register bob "$DOMAIN" secret-bob >/dev/null
ctl register admin "$DOMAIN" secret-admin >/dev/null
client mamfill localhost 5223 "admin@$DOMAIN" secret-admin "bob@$DOMAIN" 30 2000
client held localhost 5223 "bob@$DOMAIN" secret-bob
check "bob's 30 messages archived and paged back" has "mam: 30 first m0 last m29"
check "in this month's partition" [ "$(sql -C "$PG2" -c "SELECT DISTINCT tableoid::regclass FROM archive WHERE username = 'bob'")" = "$(month 0)" ]
quota bob ejabberd
"$ENGINE" restart "$NAME" >/dev/null
server_up
check "after a restart: no schema error" no_schema_error
check "the archive still partitioned, 5 indexes" fresh
"$ENGINE" rm -fv -v "$NAME" >/dev/null

echo "== a plain archive ejabberd made first, migrated with ejabberd running"
sql -C "$PG2" -d postgres -c "CREATE DATABASE plain"
server "$PG2" plain plain
check "ejabberd made a plain archive" [ "$(sql -C "$PG2" -d plain -c "SELECT relkind FROM pg_class WHERE relname = 'archive'")" = r ]
sql -C "$PG2" -d plain -c '\d schema_version' >"$tmp/sv"
sql -C "$PG2" -c '\d schema_version' >"$tmp/sv-ours"
check "its schema_version is ours to the column and the key" diff "$tmp/sv" "$tmp/sv-ours"
ctl register carol "$DOMAIN" secret-carol >/dev/null
ctl register admin "$DOMAIN" secret-admin >/dev/null
client mamfill localhost 5223 "admin@$DOMAIN" secret-admin "carol@$DOMAIN" 10 2000
sql -C "$PG2" -d plain -f /sql/migrate/archive-migrate-1.sql | sed 's/^/      /'
sql -C "$PG2" -d plain -f /sql/migrate/archive-migrate-2.sql 2>&1 | sed -e '/^[0-9]*$/d' -e 's/^/      /'
check "the archive partitioned, 5 indexes" \
    [ "$(sql -C "$PG2" -d plain -c "SELECT relkind FROM pg_class WHERE relname = 'archive'")/$(sql -C "$PG2" -d plain -c "SELECT count(*) FROM pg_indexes WHERE tablename = 'archive'")" = p/5 ]
client mamfill localhost 5223 "admin@$DOMAIN" secret-admin "carol@$DOMAIN" 5 2000
client held localhost 5223 "carol@$DOMAIN" secret-carol
check "carol's 10 messages from before and the 5 since paged back" has "mam: 15 first m0 last m4"
"$ENGINE" restart "$NAME" >/dev/null
server_up
check "after a restart, no schema error" no_schema_error

exit $fail
