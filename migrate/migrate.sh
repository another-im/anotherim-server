#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ
# SPDX-License-Identifier: MPL-2.0
#
# The import of other servers into a deployment that is being made: ejabberd's
# and Prosody's, one or several (docs/migrate.md). scripts/setup.sh runs it, with the
# words given to make setup:
#
#   IMPORT="DIR..."         the sources: each a directory export-ejabberd.sh or export-prosody.sh made,
#                           with the files people sent, if they are to come, in DIR/files
#   IMPORT_LIST=FILE        what comes from where, a line an address:
#                               keep ADDRESS [SOURCE]     (SOURCE: the name of its directory)
#                               drop ADDRESS [SOURCE]
#                           What it does not name comes. An address two sources have needs its line
#   IMPORT_ACCEPT="RISK..." the losses and risks a check has named, those that are to be, one by one
#
#   migrate.sh dry-run      IMPORT_DRY_RUN=yes: all of the check in a database of its own, and in state/<domain>.import/list
#                           a list to begin with. Nothing else is changed
#   migrate.sh import       the import, whole or not at all: check, tables, accounts, report, files
#   migrate.sh names        ROOMS_AT and ROOMS_ALSO for make env: where the sources' rooms are
#   migrate.sh undo         what an import that did not come to its end left (`import` begins with it)
#
# Its steps, for tests: migrate.sh check|tables|accounts|report|files|finish, with
#   MIGRATE_PG    a command that runs its arguments where psql, pg_restore and
#                 createdb find the database (PGHOST, PGUSER, ... set)
#   MIGRATE_NODE  a command that runs its arguments in a running node's container
#   ERLANG_COOKIE its cookie
#   IMAGE         the server's image
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
# plain: what is shown of a stranger's words, without what a terminal would obey; errs COMMAND: its complaints so
plain() { LC_ALL=C tr -d '\000-\010\013-\037\177'; }
errs() { local e rc=0; e=$(mktemp "$work/errs.XXXXXX"); "$@" 2>"$e" || rc=$?; [ ! -s "$e" ] || plain < "$e" >&2; rm -f "$e"; return "$rc"; }
die() { printf 'import: %s\n' "$*" | plain >&2; exit 1; }
. "$root/scripts/tools.sh"
no=$(no_tool $host_tools $import_tools); [ -z "$no" ] || die "$no"
# (a database that goes away while it is asked is an error like any other: bash by itself would die of the
# pipe, without a word and without taking back what is there. The commands it starts are not touched by this)
trap : PIPE
[ $# = 1 ] || { sed -n '/^# The import/,/^set -euo/s/^# \{0,1\}//p' "$0"; exit 2; }
command=$1 jobs=4
set -f; sources=(${IMPORT:-}); accepted=(${IMPORT_ACCEPT:-}); set +f
case $command in
    finish|undo) ;;
    dry-run|names|import|check|tables|accounts|report|files)
        [ "${#sources[@]}" -gt 0 ] || die "IMPORT=\"DIRECTORY...\" says from where"
        for s in "${sources[@]}"; do [ -d "$s" ] || die "there is no directory $s"; done ;;
    *) die "there is no command $command" ;;
esac
for a in ${accepted[@]+"${accepted[@]}"}; do
    case $a in table:?*|mnesia:?*|fewer:?*|files:?*|lost:?*:?*|rooms:?*|nodes:?*|admin) ;; *) die "IMPORT_ACCEPT names each risk by itself, in the words of the check, not '$a'" ;; esac
done
accept() { local a; for a in ${accepted[@]+"${accepted[@]}"}; do [ "$a" != "$1" ] || return 0; done; return 1; }
list=${IMPORT_LIST:-}
[ -z "$list" ] || [ -r "$list" ] || die "IMPORT_LIST: no file $list"

# ---- the target
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
pg_image=$(sed -n 's/^POSTGRES_IMAGE ?= //p' "$root/Makefile")
# own_pg NAME: a PostgreSQL without network and mounts, which ends with this
# script, however it ends (its input does)
own_pg() {
    local hold i
    mkfifo "$work/hold-$1"
    $ENGINE run --rm -i --name "$1" --network none -e POSTGRES_HOST_AUTH_METHOD=trust --shm-size 256m --entrypoint bash "$pg_image" \
        -c 'docker-entrypoint.sh postgres -c fsync=off -c listen_addresses=127.0.0.1 >/dev/null 2>&1 & cat >/dev/null; kill %1; wait' < "$work/hold-$1" >/dev/null 2>"$work/$1.err" &
    disown
    exec {hold}> "$work/hold-$1"
    holds[$1]=$hold
    for i in $(seq 240); do $ENGINE exec "$1" psql -qAtX -h 127.0.0.1 -U postgres -c 'SELECT 1' >/dev/null 2>&1 </dev/null && return 0; sleep 0.5; done
    die "no PostgreSQL of $pg_image: $(cat "$work/$1.err")"
}
declare -A holds=()
[ -z "${DOMAIN:-}" ] || state=$root/state/$DOMAIN
case $command in names) MIGRATE_PG=false MIGRATE_NODE=false ;; dry-run|check)
    # nothing is there yet: a database of their own, with the server's tables
    if [ -z "${MIGRATE_PG:-}" ]; then
        IMAGE=${IMAGE:-$(make -C "$root" --no-print-directory -s image-name)}
        look=migrate-look-$$-$RANDOM; own_pg "$look"
        MIGRATE_PG="$ENGINE exec -i $look env PGHOST=127.0.0.1 PGUSER=postgres PGDATABASE=postgres" look_schema=1
    fi
    MIGRATE_NODE=${MIGRATE_NODE:-false} ;;
esac
if [ "$command" = undo ] && [ ! -f "$state/importing" ]; then exit 0; fi
if [ -z "${MIGRATE_PG:-}" ] || [ -z "${MIGRATE_NODE:-}" ]; then
    [ -n "${DOMAIN:-}" ] || die "DOMAIN=<domain>, or MIGRATE_PG and MIGRATE_NODE, says where the target is"
    [ -f "$state/compose.env" ] || die "no $state/compose.env"
    IMAGE=${IMAGE:-$(sed -n 's/^IMAGE=//p' "$state/compose.env")}
    compose="${COMPOSE:-$ENGINE compose} --project-directory $root --env-file $state/compose.env"
    MIGRATE_NODE=${MIGRATE_NODE:-$compose exec -T ejabberd}
    # (the bundled PostgreSQL alone: nothing here writes to a database of somebody's own, or clears one)
    # shellcheck disable=SC2016
    [ -n "${MIGRATE_PG:-}" ] || pg() { $compose exec -T postgres sh -c 'PGUSER=$POSTGRES_USER PGDATABASE=$POSTGRES_DB exec "$@"' sh "$@"; }
fi
declare -F pg >/dev/null || pg() { $MIGRATE_PG "$@"; }
[ -n "${IMAGE:-}" ] || [ "$command" = names ] || [ "$command" = undo ] || die "IMAGE=<the server's image>"
sep=$'\x1f'
# dst, src N URL: SQL on stdin, rows on stdout, columns apart by $sep
dst() { errs pg psql -qAtX -F "$sep" -v ON_ERROR_STOP=1 "$@"; }
# (a source is only read: a staged one too)
src() { errs pg env PGOPTIONS='-c default_transaction_read_only=on' psql -qAtX -F "$sep" -v ON_ERROR_STOP=1 -d "$database"; }
# ask VARIABLE dst|src SQL: the rows of one query, through a session kept open
# for the run (a container a query is seconds of downtime). A query that
# fails ends the run: an empty answer always means no rows.
declare -A asked=()
end=$'\x1e'
ask() {
    local var=$1 at=$2 sql=$3 key in answer line got=''
    key=$at; [ "$at" = dst ] || key="src $database"
    if [ -z "${asked[$key]:-}" ]; then
        in=$work/session.${#asked[@]}
        mkfifo "$in.in" "$in.out"
        # (disowned: `parallel` counts the jobs it started, not this one)
        if [ "$at" = dst ]; then pg psql -qAtX -F "$sep" -v ON_ERROR_STOP=1 -f - < "$in.in" > "$in.out" 2> "$in.err" &
        else pg env PGOPTIONS='-c default_transaction_read_only=on' psql -qAtX -F "$sep" -v ON_ERROR_STOP=1 -d "$database" -f - < "$in.in" > "$in.out" 2> "$in.err" &
        fi
        disown
        local to from
        exec {to}> "$in.in" {from}< "$in.out"
        asked[$key]="$to $from $in.err"
    fi
    read -r in answer line <<<"${asked[$key]}"
    printf '%s\n;\n\\echo %s\n' "$sql" "$end" >&"$in" 2>/dev/null || broken_off "$at" "$line"
    while IFS= read -r key <&"$answer"; do
        [ "$key" != "$end" ] || { printf -v "$var" '%s' "${got%$'\n'}"; return 0; }
        got+=$key$'\n'
    done
    broken_off "$at" "$line"
}
# (what psql said may come a moment after its end)
broken_off() {
    local i; for i in 1 2 3 4 5 6 7 8 9 10; do [ ! -s "$2" ] || break; sleep 0.2; done
    die "$1: $(cat "$2" 2>/dev/null; [ -s "$2" ] || echo "the connection to the database ended")"
}
lit() { printf "'%s'" "${1//\'/\'\'}"; }
# array WORD...: them as an SQL array
array() { local a out=''; for a; do out+=", $(lit "$a")"; done; echo "ARRAY[${out#, }]::text[]"; }
# JSON lines on stdin into the temporary table NAME (n, line), for a script to dst
lines_table() {
    printf 'CREATE TEMP TABLE %s (n bigint GENERATED ALWAYS AS IDENTITY, line text);\n' "$1"
    printf "COPY %s (line) FROM STDIN (FORMAT csv, DELIMITER E'\\\\x02', QUOTE E'\\\\x01');\n" "$1"
    cat
    printf '\\.\n'
}

# ---- the sources
kind_of() {
    if [ -f "$1/manifest.json" ]; then echo dump
    elif [ -f "$1/domain" ] && [ -f "$1/found" ]; then echo ejabberd
    else die "$1 is no dump: export-ejabberd.sh or export-prosody.sh makes one"; fi
}
# verify SOURCE: it is whole, as its maker left it
verify() {
    local kind f; kind=$(kind_of "$1")
    # (a dump is taken for a stranger's work, whoever made it. Its sums say that
    # it is whole and no more; so its files are plain ones, of the names an
    # export gives and no other)
    [ -z "$(find "$1" -path "$1/files" -prune -o ! -type f ! -type d -print -quit)" ] || die "$1 has links or devices in it: that is no dump"
    [ -s "$1/SHA256SUMS" ] || die "$1 has no SHA256SUMS: the export did not end"
    if [ "$kind" = ejabberd ]; then f='(domain|version|found|spool|mnesia\.backup|mnesia\.tar|ejabberd\.dump)'
    else f='\./(manifest\.json|(owners|extras|rooms|pubsub|uploads)\.jsonl|([A-Za-z0-9_=-][A-Za-z0-9._=-]*/)?[A-Za-z0-9_=-][A-Za-z0-9._=-]*\.xml)'; fi
    ! LC_ALL=C grep -qvE "^[0-9a-f]{64}  $f\$" "$1/SHA256SUMS" || die "$1 has files no export makes: $(LC_ALL=C grep -vE "^[0-9a-f]{64}  $f\$" "$1/SHA256SUMS" | head -1 | cut -c1-200)"
    (cd "$1" && sha256sum --quiet --strict -c SHA256SUMS) || die "$1 is not as the export left it: nothing is taken from it"
    if [ "$kind" = dump ]; then
        # every file is one the sums know: none was put in
        (cd "$1" && find . -path ./files -prune -o -type f ! -name 'SHA256SUMS*' ! -name state.json -print | LC_ALL=C sort) > "$work/files"
        sed 's/^[0-9a-f]*  //' "$1/SHA256SUMS" | LC_ALL=C sort | cmp -s - "$work/files" || die "$1 has files its export did not make, or lacks some. If it was brought here over an older one: once more with rsync -a --delete"
        # a line is one JSON object: another would end psql's COPY and be read as its commands
        for f in "$1/manifest.json" "$1"/*.jsonl; do
            ! LC_ALL=C grep -qav '^{.*}$' "$f" || die "$f is not what an export writes"
        done
        local format; ask format dst "SELECT $(lit "$(cat "$1/manifest.json")")::json ->> 'format'"
        [ "$format" = 1 ] || die "$1 is of another format"
        # (its words are shown, and some of them to be typed again: of its own hosts, and plain)
        ask format dst "WITH m AS (SELECT $(lit "$(cat "$1/manifest.json")")::jsonb AS j),
            h AS (SELECT key, value FROM m, jsonb_each(j -> 'counts') UNION ALL SELECT key, value FROM m, jsonb_each(j -> 'left')),
            k AS (SELECT h.key AS host, x.key AS kind, x.value FROM h, jsonb_each(h.value) x)
            SELECT count(*) FROM (SELECT 1 FROM (SELECT key FROM h EXCEPT SELECT jsonb_object_keys(j -> 'hosts') FROM m) x UNION ALL SELECT 1 FROM k WHERE kind !~ '^[A-Za-z0-9 _-]{1,40}\$'
                UNION ALL SELECT 1 FROM k, jsonb_object_keys(CASE jsonb_typeof(k.value) WHEN 'object' THEN k.value ELSE '{}' END) w WHERE w ~ '[[:cntrl:]]' OR length(w) > 200
                UNION ALL SELECT 1 FROM m, jsonb_each_text(j -> 'hosts') x WHERE x.value !~ '^[a-z]{1,20}\$') bad"
        [ "$format" = 0 ] || die "$1: its manifest has words no export writes"
        # (and its counts of the old server: of its own hosts, each once, whole numbers. As json, which keeps what is there
        # twice. Each part is walked once, however long it is)
        ask format dst "WITH m AS (SELECT $(lit "$(cat "$1/manifest.json")")::json AS j),
            h AS (SELECT key, value FROM m, json_each(CASE json_typeof(j -> 'own') WHEN 'object' THEN j -> 'own' ELSE '{}' END)),
            s AS (SELECT h.key AS host, x.key AS store, x.value FROM h, json_each(CASE json_typeof(h.value) WHEN 'object' THEN h.value ELSE '{}' END) x),
            n AS (SELECT host, store, y.key, y.value #>> '{}' AS n FROM s, json_each(CASE json_typeof(s.value) WHEN 'object' THEN s.value ELSE '{}' END) y),
            u AS (SELECT value FROM m, json_array_elements(CASE json_typeof(j -> 'uncounted') WHEN 'array' THEN j -> 'uncounted' ELSE '[]' END))
            SELECT count(*) FROM (SELECT 1 FROM m WHERE json_typeof(j -> 'own') <> 'object' OR json_typeof(j -> 'uncounted') <> 'array' OR EXISTS (SELECT 1 FROM json_object_keys(j) k WHERE k IN ('own', 'uncounted') GROUP BY k HAVING count(*) > 1)
                UNION ALL SELECT 1 FROM h WHERE json_typeof(value) <> 'object'
                UNION ALL SELECT 1 FROM (SELECT key FROM h EXCEPT SELECT json_object_keys(j -> 'hosts') FROM m) x
                UNION ALL SELECT 1 FROM h GROUP BY key HAVING count(*) > 1
                UNION ALL SELECT 1 FROM s WHERE json_typeof(value) <> 'object' OR store !~ '^[A-Za-z0-9_ ]{1,40}\$'
                UNION ALL SELECT 1 FROM s GROUP BY host, store HAVING count(*) > 1
                UNION ALL SELECT 1 FROM s GROUP BY host HAVING count(*) > 200
                UNION ALL SELECT 1 FROM s LEFT JOIN (SELECT host, store, string_agg(key, ' ' ORDER BY key) AS keys FROM n GROUP BY host, store) k USING (host, store) WHERE k.keys IS DISTINCT FROM 'had read'
                UNION ALL SELECT 1 FROM n WHERE n IS NULL OR n !~ '^[0-9]{1,15}\$'
                UNION ALL SELECT 1 FROM u WHERE json_typeof(value) <> 'string' OR value #>> '{}' ~ '[[:cntrl:]]' OR length(value #>> '{}') > 300
                UNION ALL SELECT 1 FROM u HAVING count(*) > 10000) bad"
        [ "$format" = 0 ] || die "$1: its counts of the old server are none an export writes"
        ask format dst "SELECT string_agg(h, ',') FROM json_object_keys($(lit "$(cat "$1/manifest.json")")::json -> 'hosts') h"
    else
        for f in domain found; do grep -q "  $f\$" "$1/SHA256SUMS" || die "$1 has no sum of its $f"; done
        [ "$(wc -l < "$1/domain")" = 1 ] || die "$1: its file domain is no line"
        format=$(cat "$1/domain")
        [ "$(tr ',' '\n' <<<"$format" | LC_ALL=C sort)" = "$(awk -F '\t' '$1 == "host" { print $2 }' "$1/found" | LC_ALL=C sort)" ] || die "$1: its domains are not those of its configuration"
        ! LC_ALL=C grep -q $'[\001-\010\013-\037\177]' "$1/found" && [ -z "$(awk -F '\t' '$1 == "module" && $3 !~ /^[A-Za-z0-9_.@-]+$/' "$1/found")" ] || die "$1: its configuration has words none has"
        # (what the old server counted: a table's name, once, and a whole number)
        LC_ALL=C awk -F '\t' '$1 == "rows" || $1 == "count" { if (NF != 4 || $2 != "-" || $3 !~ /^[a-z0-9_]+$/ || length($3) > 63 || $4 !~ /^[0-9]+$/ || length($4) > 15 || ($1, $3) in seen || ++n > 2000) exit 1; seen[$1, $3] = 1 }' "$1/found" ||
            die "$1: its counts of the old server are none an export writes"
        format+=,$(awk -F '\t' '$1 == "service" { print $4 } $1 == "component" && $3 != "any name (one password for all)" { print $3 }' "$1/found" | paste -sd, -)
    fi
    # these names go into commands: letters, digits, dots, dashes, and what is no ASCII
    ! LC_ALL=C grep -q '[^A-Za-z0-9.,_-]' <<<"$(LC_ALL=C tr -d '\200-\377' <<<"$format")" && [ -n "$format" ] || die "$1 has a domain that is none"
    echo "$1: $kind, whole"
}
# begin: our schema, the sources known, the operator's list
begin() {
    local s
    [ -z "${look_schema:-}" ] || { xep_box; server_schema public | dst >/dev/null; }
    dst < "$here/migrate.sql" >/dev/null
    # (a source is known by its directory's name)
    s=$(for s in "${sources[@]}"; do name_of "$s"; done | sort | uniq -d | head -1)
    [ -z "$s" ] || die "two sources are called $s: rename the directory of one, since a source is known by that name"
    for s in "${sources[@]}"; do
        dst <<<"INSERT INTO migrate.source (name) VALUES ($(lit "$(name_of "$s")")) ON CONFLICT DO NOTHING"
    done
    { echo "BEGIN; TRUNCATE migrate.list; COPY migrate.list FROM STDIN;"
      # (what stands behind a # is not of the line; an address may have one in it, and no space)
      [ -z "$list" ] || sed 's/\r$//; s/\\/\\\\/g' "$list" | awk '{ sub(/(^|[ \t])#.*/, "") } NF { x = ""; for (i = 4; i <= NF; i++) x = x $i; print NR "\t" $1 "\t" $2 "\t" $3 "\t" x }'
      echo '\.'; echo "COMMIT;"; } | dst
}
name_of() { basename "$(cd "$1" && pwd)"; }
# holdings [SIZES]: migrate.has: what each source has; with SIZES also since when nothing happened there, and how large it is
holdings() {
    local s
    dst <<<"TRUNCATE migrate.has"
    for s in "${sources[@]}"; do
        if [ "$(kind_of "$s")" = ejabberd ]; then
            open_ejabberd "$s"
            echo "COPY (WITH a AS (SELECT CASE WHEN username LIKE '%@%' THEN username ELSE username || '@' || server_host END AS jid, max(timestamp) AS last, sum(octet_length(xml)) AS bytes
                    FROM archive WHERE ${1:+true OR} false GROUP BY 1),
                l AS (SELECT username || '@' || server_host AS jid, max(seconds::bigint) * 1000000 AS last FROM last WHERE seconds ~ '^[0-9]{1,12}\$' GROUP BY 1)
                SELECT $(lit "$(name_of "$s")"), j.jid, j.kind, j.shut, greatest(a.last, l.last), a.bytes FROM (
                    SELECT username || '@' || server_host AS jid, 'account' AS kind, false AS shut FROM users
                    UNION SELECT username || '@' || server_host, 'account', true FROM no_password
                    UNION SELECT name || '@' || host, 'room', false FROM muc_room
                    UNION SELECT username || '@' || server_host, 'closed', false FROM tombstones
                    UNION SELECT server_host, 'service', false FROM sr_group UNION SELECT server_host, 'service', false FROM sr_user
                    UNION SELECT host, 'service', false FROM muc_registered WHERE host NOT LIKE '%@%'
                    UNION SELECT host, 'service', false FROM pubsub_node WHERE host NOT LIKE '%@%') j LEFT JOIN a USING (jid) LEFT JOIN l USING (jid)) TO STDOUT;" | src |
                dst -c 'COPY migrate.has (source, jid, kind, shut, last, bytes) FROM STDIN'
        else
            { lines_table o < "$s/owners.jsonl"; lines_table e < "$s/extras.jsonl"; lines_table p < "$s/pubsub.jsonl"
              echo "INSERT INTO migrate.has WITH l AS (SELECT (line::json ->> 'user') || '@' || (line::json ->> 'host') AS jid, max((line::json ->> 'last')::bigint * 1000000) AS last FROM e GROUP BY 1)
                    SELECT $(lit "$(name_of "$s")"), x.owner || '@' || x.host, CASE WHEN x.room THEN 'room' ELSE 'account' END, false, greatest(x.last, l.last), x.bytes
                    FROM o, LATERAL json_to_record(line::json) AS x(host text, owner text, room boolean, last bigint, bytes bigint) LEFT JOIN l ON l.jid = x.owner || '@' || x.host
                    UNION ALL SELECT DISTINCT $(lit "$(name_of "$s")"), line::json ->> 'host', 'service', false, NULL::bigint, NULL::bigint FROM p;"; } | dst
            # names no server reaches, written otherwise than an address is (Tea beside tea): they stay behind
            dst <<<"SELECT DISTINCT translate(encode(convert_to(split_part(jid, '@', 1), 'UTF8'), 'base64'), E'\\n', '') FROM migrate.has WHERE source = $(lit "$(name_of "$s")") AND kind IN ('account', 'room')" > "$work/names"
            xep_box; xep "$work" /m/migrate_xep0227.erl 'migrate_xep0227:odd("/w/names")' > "$work/odd" || die "the names were not read"
            [ ! -s "$work/odd" ] || dst -c 'CREATE TEMP TABLE o (b text)' -c 'COPY o FROM STDIN' -c "UPDATE migrate.has SET odd = true FROM o
                WHERE source = $(lit "$(name_of "$s")") AND kind IN ('account', 'room') AND translate(encode(convert_to(split_part(jid, '@', 1), 'UTF8'), 'base64'), E'\\n', '') = o.b" < "$work/odd"
        fi
    done
}
# decide VARIABLE: whose each address is (migrate.given); in VARIABLE what the list leaves open, a line each
decide() {
    local s
    # (an address whose rooms or nodes stay behind: everything under it is dropped, and the list says so)
    for s in ${accepted[@]+"${accepted[@]}"}; do
        case $s in rooms:*|nodes:*) s=$(lit "${s#*:}") ;; *) continue ;; esac
        dst <<<"CREATE TEMP TABLE x AS SELECT DISTINCT jid FROM migrate.has WHERE kind IN ('room', 'service') AND (jid = $s OR right(jid, length($s) + 1) = '@' || $s);
            DELETE FROM migrate.list WHERE jid IN (SELECT jid FROM x); INSERT INTO migrate.list SELECT 0, 'drop', jid, '', '' FROM x"
    done
    ask "$1" dst "SELECT migrate.decide()"
    for s in "${sources[@]}"; do
        [ "$(kind_of "$s")" = ejabberd ] || continue
        open_ejabberd "$s"
        staged <<<"SET client_min_messages = error; DROP TABLE IF EXISTS given; CREATE TABLE given (jid text PRIMARY KEY)"
        dst <<<"COPY (SELECT jid FROM migrate.given WHERE source = $(lit "$(name_of "$s")")) TO STDOUT" | staged -c 'COPY given FROM STDIN'
        staged <<<'ANALYZE given'
    done
}

# open_ejabberd SOURCE: $database (a staging database made of the dump), $no,
# $domains (an SQL array). What the source keeps in Mnesia is in it too, its
# schema is the newest one, and no password is in the clear.
open_ejabberd() {
    ask no dst "SELECT no FROM migrate.source WHERE name = $(lit "$(name_of "$1")")"
    domains="string_to_array($(lit "$(tr -d ' \n' < "$1/domain")"), ',')"
    database=migrate_$no
    local sum staged; sum=$(sha256sum < "$1/SHA256SUMS" | cut -d' ' -f1)
    ask staged dst "SELECT staged FROM migrate.source WHERE no = $no"
    [ "$staged" != "$sum" ] || return 0
    echo "$(name_of "$1"): restoring into the staging database $database"
    # (every step by itself: under an || or an if the shell ends for none of them)
    { pg dropdb --force --if-exists "$database" 2>/dev/null &&
      pg createdb -T template0 -E UTF8 "$database" &&
      stage "$1" &&
      dst <<<"UPDATE migrate.source SET staged = '$sum' WHERE no = $no"; } || die "$(name_of "$1"): not restored"
}
stage() {
    local mnesia domains_ services rooms domain clear kind
    mnesia=$(awk -F '\t' '$1 == "auth" && $3 == "mnesia" { print "ejabberd_auth" } $1 == "store" && $4 == "mnesia" { print $3 }' "$1/found" | sort -u) &&
    # (its services are those below its domains: what else it says it serves is another's)
    for kind in mod_pubsub mod_muc; do
        domains_=$(awk -F '\t' -v k=$kind 'BEGIN { split("", d) } $1 == "host" { d[$2] = 1 } $1 == "service" && $3 == k { s[$4] = 1 }
            END { for (x in s) for (y in d) if (length(x) > length(y) + 1 && substr(x, length(x) - length(y)) == "." y) { print x; break } }' "$1/found" | sort -u) &&
        case $kind in mod_pubsub) services=$domains_ ;; *) rooms=$domains_ ;; esac || return 1
    done &&
    # (and rooms whose address is the operator's word)
    rooms+=" $(dst <<<"SELECT address FROM migrate.address WHERE source = $(lit "$(name_of "$1")") AND kind = 'rooms' AND migrate.room_domain(source, address) IS NOT NULL" | paste -sd ' ' -)" &&
    domain=$(cat "$1/domain") &&
    case $domain in *,*) domain=NULL ;; *) domain=$(lit "$domain") ;; esac &&
    xep_box &&
    { echo 'CREATE SCHEMA fresh;'; server_schema fresh
      cat "$here/migrate-stage.sql"
      echo "SELECT fresh.shape($domain);"; } | staged >/dev/null &&
    if grep -q '  ejabberd.dump$' "$1/SHA256SUMS"; then restore "$1" "$mnesia" || return 1; fi &&
    if [ -n "$mnesia" ]; then
        { xep "$1" /m/migrate_mnesia.erl 'migrate_mnesia:rows("/dump")' || echo 'DO $$ BEGIN RAISE EXCEPTION $x$Mnesia was not read to the end$x$; END $$;'; } | staged || return 1
    fi &&
    # shellcheck disable=SC2086
    staged <<<"SELECT fresh.only($domains, $(array $services), $(array $rooms)); SELECT fresh.too_long()" >/dev/null &&
    staged <<<"SELECT fresh.empty()" >/dev/null &&
    # a password in the clear becomes its three hashes; it goes through pipes alone, and leaves the table's file
    clear=$(staged <<<"SELECT count(*) FROM public.users WHERE type = 1") &&
    if [ "$clear" != 0 ]; then
        staged <<<"COPY (SELECT username, server_host, password FROM public.users WHERE type = 1) TO STDOUT" | xep "$1" /m/migrate_mnesia.erl 'migrate_mnesia:passwords()' |
            staged -c 'COPY public.users (username, server_host, type, password, serverkey, salt, iterationcount) FROM STDIN' || return 1
    fi &&
    sign_bans "$1" &&
    past_bounds &&
    staged <<<"SELECT fresh.settle($domains); SET client_min_messages = warning; DROP SCHEMA fresh CASCADE;
        CREATE INDEX ON archive (timestamp); CREATE INDEX ON pubsub_node (nodeid); CREATE INDEX ON privacy_list (id);" >/dev/null &&
    staged <<<"SET client_min_messages = error; VACUUM FULL public.users; ANALYZE;"
}
# server_schema SCHEMA: this server's tables, as SQL that makes them there
server_schema() {
    echo "SET client_min_messages = warning; SET check_function_bodies = off; SET search_path = $1;"
    $ENGINE exec "$box" sh -c 'cat /opt/ejabberd-*/lib/ejabberd-*/priv/sql/pg.new.sql' && cat "$root/ejabberd/sql/modules.sql" &&
        echo 'CREATE TABLE IF NOT EXISTS tombstones (username text NOT NULL, server_host text NOT NULL, deleted_at bigint NOT NULL);'
}
# restore SOURCE MODULES: the rows of its PostgreSQL dump into the staging
# database, but for those of MODULES, which it keeps in Mnesia (what the
# database has of them is old). A dump's database may bring functions,
# operators, rules and programs of its own, and whatever it answers may be
# made to harm. So it is restored in a PostgreSQL of its own, a container
# without network and mounts that ends with this function, and two things
# leave that: the names of its tables and columns, which have to look like
# names, and COPY's text of the tables this server knows. A psql with -c
# takes the text: as rows of a table with our types, and never as commands.
# Everything later asks the staging database, which has nothing else in it.
restore() {
    local inbox=migrate-in-$$-$RANDOM t cols kind known mine skip extra c n i list='' full part=() old=0 rc=0 hold
    own_pg "$inbox"
    restored "$1" "$2" || rc=1
    hold=${holds[$inbox]}; exec {hold}>&-
    return "$rc"
}
restored() {
    $ENGINE exec -i "$inbox" pg_restore -h 127.0.0.1 -U postgres --section=pre-data --section=data --no-owner --no-acl --no-comments --exit-on-error -d postgres < "$1/ejabberd.dump" >/dev/null || return 1
    # asked SQL: its answer in $work/asked, of the characters names and numbers have
    asked() {
        $ENGINE exec -e PGOPTIONS='-c search_path=pg_catalog' "$inbox" psql -qAtX -F ' ' -v ON_ERROR_STOP=1 -h 127.0.0.1 -U postgres -c "$1" < /dev/null > "$work/asked" || return 1
        ! LC_ALL=C grep -qav '^[A-Za-z0-9_][A-Za-z0-9_ ,]*$' "$work/asked" || { echo "its database has tables or columns whose names no ejabberd gives" >&2; return 1; }
    }
    known=$(staged <<<"SELECT table_name || ' ' || string_agg(column_name, ',' ORDER BY ordinal_position) FROM information_schema.columns WHERE table_schema = 'fresh' GROUP BY table_name") || return 1
    mine=" $(for t in $2; do echo "SELECT unnest(fresh.tables_of($(lit "$t")));"; done | staged | paste -sd ' ' -) "
    asked "SELECT c.relname, c.relkind, string_agg(a.attname, ',' ORDER BY a.attnum) FROM pg_class c JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
        WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p') AND NOT c.relispartition GROUP BY 1, 2 ORDER BY 1" || return 1
    cp "$work/asked" "$work/source-tables"
    skip=" $(dst <<<"SELECT name FROM migrate.skipped" | paste -sd ' ' -) "
    # (which have anything in them, asked by hundreds: most have not, another program's may be a thousand, and each question is a moment)
    : > "$work/filled"
    while mapfile -t part -n 300 <&6 && [ ${#part[@]} -gt 0 ]; do
        asked "$(printf '%s\n' "${part[@]}" | sed "s/.*/SELECT '&' WHERE EXISTS (SELECT 1 FROM public.\"&\")/; \$!s/\$/ UNION ALL/")" || return 1
        cat "$work/asked" >> "$work/filled"
    done 6< <(cut -d ' ' -f 1 "$work/source-tables")
    full=" $(paste -sd ' ' - < "$work/filled") "
    while read -r t kind cols; do
        case $mine in *" $t "*) continue ;; esac
        c=$(sed -n "s/^$t //p" <<<"$known"); extra=''
        if [ -z "$c" ]; then
            # (what nobody would take is no question to the operator)
            case $skip in *" $t "*) continue ;; esac
            extra=$t
        else
            if [[ ",$c," == *,server_host,* && ",$cols," != *,server_host,* ]] && grep -q , "$1/domain"; then
                echo "its database does not say whose its accounts are (table $t has no server_host), and several domains use it" >&2; return 1
            fi
            [ "$t" != users ] || [[ ",$cols," == *,type,* ]] || old=1
            # the columns both have; one this server has not is said like a table it has not
            list+=$t$'\t'$kind$'\t'$(for n in ${cols//,/ }; do [[ ",$c," != *",$n,"* ]] || printf '"%s"\n' "$n"; done | paste -sd, -)$'\n'
            extra=$(for n in ${cols//,/ }; do [[ ",$c," == *",$n,"* ]] || echo "$t.$n"; done | paste -sd ' ' -)
        fi
        [ -n "$extra" ] && [[ $full == *" $t "* ]] || continue
        asked "SELECT count(*) FROM public.\"$t\"" || return 1
        n=$(cat "$work/asked"); [[ $n =~ ^[0-9]{1,18}$ ]] || return 1
        [ "$n" = 0 ] || for c in $extra; do staged <<<"INSERT INTO left_out VALUES ($(lit "$c"), '', $n)" || return 1; done
    done < "$work/source-tables"
    while IFS=$'\t' read -r t kind cols <&6; do
        [ -n "$t" ] || continue
        [[ $full == *" $t "* ]] || continue
        if [ "$kind" = p ]; then c="(SELECT $cols FROM public.\"$t\")"; else c="public.\"$t\" ($cols)"; fi
        $ENGINE exec -e PGOPTIONS='-c search_path=pg_catalog' "$inbox" psql -qAtX -v ON_ERROR_STOP=1 -h 127.0.0.1 -U postgres -c "COPY $c TO STDOUT" < /dev/null |
            staged -c "COPY public.\"$t\" ($cols) FROM STDIN" || return 1
    done 6<<<"$list"
    # (what the old server's database had, by its own count, beside what has come this far)
    while IFS=$'\t' read -r t n <&6; do
        [[ $t =~ ^[a-z0-9_]+$ && $n =~ ^[0-9]{1,18}$ ]] && grep -q "^$t"$'\t' <<<"$list" || continue
        staged <<<"INSERT INTO left_out SELECT $(lit "$t"), 'had $n', count(*) FROM public.\"$t\" HAVING count(*) < $n" || return 1
    done 6< <(awk -F '\t' '$1 == "rows" { print $3 "\t" $4 }' "$1/found")
    ! grep -q '^rows' "$1/found" || for t in $(cut -f 1 <<<"$list"); do
        [[ $full == *" $t "* ]] || continue
        grep -q "^rows"$'\t'"-"$'\t'"$t"$'\t' "$1/found" || staged <<<"INSERT INTO left_out SELECT $(lit "$t"), 'uncounted', count(*) FROM public.\"$t\"" || return 1
    done
    [ "$old" = 0 ] || staged <<<'SELECT fresh.kinds()' >/dev/null
}
# past_bounds: messages and items larger than this server takes from anybody
# (mod_message_bounds) stay behind, and what it could not read as a term. The rows that may be are few; Erlang judges
past_bounds() {
    staged <<<"COPY (SELECT 'archive', ctid, xml FROM public.archive WHERE fresh.large(xml) UNION ALL SELECT 'spool', ctid, xml FROM public.spool WHERE fresh.large(xml)
        UNION ALL SELECT 'pubsub_item', ctid, payload FROM public.pubsub_item WHERE fresh.large(payload)) TO STDOUT" > "$work/large" &&
    { [ ! -s "$work/large" ] || xep "$work" /m/migrate_xep0227.erl 'migrate_xep0227:past("/w/large")' > "$work/past"; } &&
    { [ ! -s "$work/large" ] || staged -c 'COPY past_rows FROM STDIN' < "$work/past"; } &&
    # what the server will read as Erlang terms, or make an atom of
    staged <<<"COPY (SELECT 'archive_prefs', ctid::text, '[' || always || ',' || never || ']' FROM public.archive_prefs UNION ALL SELECT 'muc_room_subscribers', ctid::text, nodes FROM public.muc_room_subscribers
        UNION ALL SELECT 'sr_group', ctid::text, opts FROM public.sr_group UNION ALL SELECT 'pubsub_node_option', ctid::text, val FROM public.pubsub_node_option
        UNION ALL SELECT 'atom', '', x FROM (SELECT name FROM public.pubsub_node_option UNION SELECT plugin FROM public.pubsub_node) y (x)) TO STDOUT" > "$work/large" &&
    { [ ! -s "$work/large" ] || xep "$work" /m/migrate_xep0227.erl 'migrate_xep0227:terms("/w/large")' > "$work/past"; } &&
    { [ ! -s "$work/large" ] || staged -c 'COPY past_rows FROM STDIN' < "$work/past"; } &&
    rm -f "$work/large" "$work/past" && staged <<<'SELECT fresh.leave_past()' >/dev/null
}
# sign_bans: ejabberd signs a ban with its Erlang cookie, and one signed with
# another cookie is none. So the source's bans are signed with this server's
# before anybody can reach the accounts (the cookie itself stays out of the
# staging base). A look alone (dry-run, check) has none and needs none.
sign_bans() {
    local cookie=${ERLANG_COOKIE:-}
    [ -n "$cookie" ] || [ -z "${state:-}" ] || cookie=$(sed -n 's/^ERLANG_COOKIE=//p' "$state/secrets.env" 2>/dev/null || true)
    case $command in dry-run|check) return 0 ;; esac
    [ -n "$cookie" ] || { echo "no cookie of the deployment's: the bans cannot be signed" >&2; return 1; }
    # (mod_admin_extra's get_hash_value: the external form of a binary of 32 octets, in base64)
    staged <<<"COPY (SELECT DISTINCT username, server_host FROM public.private_storage WHERE namespace = 'jabber:ejabberd:banned') TO STDOUT" |
        # (the cookie by standard input: a command's words are everybody's to see)
        { echo 'CREATE TEMP TABLE u (username text, server_host text); COPY u FROM STDIN;'; cat; echo '\.'
          printf 'CREATE TEMP TABLE c (cookie text); COPY c FROM STDIN;\n%s\n\\.\n' "${cookie//\\/\\\\}"
          echo "COPY (SELECT username, server_host, encode('\x836d00000020'::bytea || sha256(convert_to(username || server_host || cookie, 'UTF8')), 'base64') FROM u, c) TO STDOUT;"; } | dst |
        staged -c 'CREATE TEMP TABLE b (username text, server_host text, hash text)' -c 'COPY b FROM STDIN' -c "
            UPDATE public.private_storage p SET data = regexp_replace(p.data, '<hash>[^<]*</hash>', '<hash>' || b.hash || '</hash>') FROM b
                WHERE p.namespace = 'jabber:ejabberd:banned' AND (p.username, p.server_host) = (b.username, b.server_host)"
}
staged() { errs pg psql -qAtX -F "$sep" -v ON_ERROR_STOP=1 -d "$database" "$@"; }
# plan_ejabberd: migrate.sql's plan in $plan, a line a table; $unknown: a line
# a table that has rows and is neither copied nor known not to be; $sh: a
# row's domain, as SQL (the table is t)
plan_ejabberd() {
    local cols t n others
    ask cols src "SELECT json_object_agg(relname, cols) FROM (SELECT c.relname, json_agg(a.attname ORDER BY a.attnum) AS cols
        FROM pg_class c JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
        WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p') AND NOT c.relispartition GROUP BY 1) t"
    ask plan dst "SELECT name, coalesce(problem, '-'), all_sql, copy_sql, dst_cols, slice, src_print, dst_print
        FROM migrate.plan($(lit "$cols")::jsonb, $domains, $(lit "$(name_of "$1")")) ORDER BY ord"
    ask others dst "SELECT key FROM json_object_keys($(lit "$cols")::json) key EXCEPT (SELECT name FROM migrate.tables UNION SELECT name FROM migrate.skipped UNION VALUES ('left_out'), ('no_password'), ('past_bounds'), ('elsewhere'), ('given')) ORDER BY 1"
    # (and Mnesia's, which did not become tables here)
    ask unknown src "SELECT regexp_replace(name, '[^A-Za-z0-9_.]', '?', 'g') || ' ' || n FROM left_out WHERE why = '' ORDER BY 1"
    unknown=${unknown:+$unknown$'\n'}
    for t in $others; do
        ask n src "SELECT count(*) FROM public.\"${t//\"/\"\"}\""
        [ "$n" = 0 ] || unknown+="$t $n"$'\n'
    done
    ask n dst "SELECT ($(lit "$cols")::jsonb -> 'users') ? 'server_host'"
    if [ "$n" = t ]; then sh=t.server_host; else sh="($domains)[1]"; fi
}
# damaged: entries of Mnesia's nobody can read, a line a table: name, number
damaged() { ask "$1" src "SELECT regexp_replace(name, '[^A-Za-z0-9_.]', '?', 'g'), n FROM left_out WHERE why = 'an entry that is not as this ejabberd or any before wrote it' OR why = 'it cannot be read' ORDER BY 1"; }
# fewer: the tables of which less was read than the server had when it ran: name, what it had, what was read
fewer() { ask "$1" src "SELECT regexp_replace(name, '[^A-Za-z0-9_.]', '?', 'g'), substr(why, 5), n FROM left_out WHERE why ~ '^had [0-9]+\$' ORDER BY 1"; }
# uncounted: the tables with rows of which the old server's own count says nothing, though it has others
uncounted() { ask "$1" src "SELECT string_agg(regexp_replace(name, '[^A-Za-z0-9_.]', '?', 'g') || ' (' || n || ')', ', ' ORDER BY name) FROM left_out WHERE why = 'uncounted'"; }
# own_of: what a Prosody's storage has and how much of that its export read, out of the manifest in the table m
own_of() {
    echo "CREATE TEMP TABLE own AS SELECT regexp_replace(h.key, '[^A-Za-z0-9_.-]', '?', 'g') AS host, regexp_replace(s.key, '[^A-Za-z0-9_ ]', '?', 'g') AS store,
        (s.value ->> 'had')::bigint AS had, (s.value ->> 'read')::bigint AS read FROM m, json_each(line::json -> 'own') h, json_each(h.value) s;"
}
# unclosed: the tables a server left open when it ended, each read whole (else migrate_mnesia.erl ends)
unclosed() { ask "$1" src "SELECT string_agg(regexp_replace(name, '[^A-Za-z0-9_.]', '?', 'g') || ' (' || n || ')', ', ' ORDER BY name) FROM left_out WHERE why = 'unclosed'"; }
# forms: the source's rooms are in a form this server can read
forms() {
    local n; ask n src "SELECT CASE WHEN to_regclass('public.muc_room') IS NULL THEN 0 ELSE 1 END"
    [ "$n" = 1 ] || return 0
    src <<<"COPY (SELECT name, host, opts FROM public.muc_room ORDER BY 1, 2) TO STDOUT" > "$work/muc_room"
    xep_box
    xep "$work" /m/migrate_xep0227.erl 'migrate_xep0227:forms("/w/muc_room")' || die "the rooms cannot be taken as they are"
}
skipped_table() { accept "table:$1"; }

# copy TABLE COLS QUERY: QUERY's rows into the target's table, in one
# transaction. (A source that breaks off leaves no COMMIT, and so nothing.)
copy() {
    printf 'COPY (%s) TO STDOUT;\n' "$3" |
        # shellcheck disable=SC2016
        pg bash -c 'set -o pipefail; q=$(mktemp); trap "rm -f $q" EXIT; cat > "$q"
            { printf "BEGIN; SET LOCAL synchronous_commit = off;\nCOPY public.\"%s\" (%s) FROM STDIN;\n" "$1" "$2"
              PGOPTIONS="-c default_transaction_read_only=on" psql -qAtX -v ON_ERROR_STOP=1 -d "$3" -f "$q" || exit 1
              printf "\\\\.\nCOMMIT;\n"; } | psql -qAtX -v ON_ERROR_STOP=1' sh "$1" "$2" "$database"
}
# days: of lines "DAY ROWS ..." the ranges "FROM TO ROWS", up to 100000 rows each
days() {
    awk -F "$sep" 'n != "" && n + $2 > 100000 { print from, to + 1, n; n = "" } NF { if (n == "") { from = $1; n = 0 } to = $1; n += $2 } END { if (n != "") print from, to + 1, n }'
}
# parallel: waits while $jobs are running; a failed one ends the run
parallel() { while [ "$(jobs -p | wc -l)" -ge "$jobs" ]; do wait -n || die "a part failed"; done; }
# (one that failed before anybody waited is still among the jobs)
all_done() { while [ -n "$(jobs -p)" ]; do wait -n || die "a part failed"; done; }

tables_ejabberd() {
    local s=$1
    open_ejabberd "$1"
    local name problem all query cols slice sp dp from to rows t plan unknown sh there
    plan_ejabberd "$s"
    forms
    while read -r t rows; do
        [ -n "$t" ] || continue
        skipped_table "$t" || die "$(name_of "$1") has a table with $rows rows this server does not know: $t (IMPORT_ACCEPT=table:$t leaves it out)"
    done <<<"$unknown"
    while IFS="$sep" read -r name problem all query cols slice sp dp <&3; do
        if [ "$problem" != - ]; then
            ask rows src "$all"
            [ "$rows" != 0 ] || continue
            skipped_table "$name" && continue
            die "$(name_of "$1"), table $name: $problem"
        fi
        ask there src "$sp"
        if [ "$name" != archive ]; then
            [ "${there%%"$sep"*}" = 0 ] || { copy "$name" "$cols" "$query"; echo "$(name_of "$1"): $name copied"; }
            continue
        fi
        days <<<"$there" > "$work/ranges"
        [ ! -s "$work/ranges" ] || echo "$(name_of "$1"): archive, $(awk '{ n += $3 } END { print n }' "$work/ranges") rows in $(wc -l < "$work/ranges") parts"
        while read -r from to rows <&4; do
            parallel
            copy archive "$cols" "$query AND t.timestamp >= $from::bigint * 86400000000 AND t.timestamp < $to::bigint * 86400000000" &
        done 4< "$work/ranges"
        all_done
    done 3<<<"$plan"
}

# xep DIR FILE EXPRESSION [ENGINE-OPTION...]: a function of FILE's module (/m is
# this directory) with DIR as /dump, in a container of the image with no
# network and no server. The container is one for the whole run, and ends with
# it, however it ends (its input does); with options it is one of its own.
# xep_box starts it, in this shell and not in a part of a pipe.
box=
xep() {
    local dir file=$2 expression=$3; dir=$(cd "$1" && pwd); shift 3
    if [ $# = 0 ]; then
        local s i=0 at=/w
        for s in "${sources[@]}"; do i=$((i + 1)); [ "$dir" != "$(cd "$s" 2>/dev/null && pwd)" ] || at=/src$i; done
        errs $ENGINE exec -i "$box" sh -c "$erlang" sh "$file" "${expression//\/dump/$at}"
    else
        $ENGINE run --rm -i --network none --user 0:0 --entrypoint sh -v "$dir:/dump:ro,z" -v "$work:/w:z" -v "$here:/m:ro,z" "$@" "$IMAGE" -c "$erlang" sh "$file" "$expression"
    fi
}
xep_box() {
    [ -z "$box" ] || return 0
    local s n=0 mounts=() name=migrate-$$-$RANDOM hold
    for s in "${sources[@]}"; do n=$((n + 1)); [ ! -d "$s" ] || mounts+=(-v "$(cd "$s" && pwd):/src$n:ro,z"); done
    mkfifo "$work/hold"
    $ENGINE run --rm -i --name "$name" --network none --user 0:0 --entrypoint cat -v "$work:/w:z" -v "$here:/m:ro,z" ${mounts[@]+"${mounts[@]}"} "$IMAGE" < "$work/hold" >/dev/null 2>"$work/box.err" &
    disown
    exec {hold}> "$work/hold"
    local i; for i in $(seq 300); do $ENGINE exec "$name" true 2>/dev/null && break; sleep 0.5; done
    $ENGINE exec "$name" true || die "no container of $IMAGE: $(cat "$work/box.err")"
    box=$name
}
# shellcheck disable=SC2016
erlang='
    e=$(ls -d /opt/ejabberd-*/ | head -1); e=${e%/}; b=$(ls "$e"/releases/*/start_clean.boot | head -1)
    ERL_LIBS=$e/lib exec "$e"/erts-*/bin/erl -boot "${b%.boot}" -boot_var RELEASE_LIB "$e/lib" -noshell -pa /w -eval "
        [{ok, _} = compile:file(F, [{outdir, \"/w\"}]) || F <- [\"/m/migrate_xep0227.erl\", \"$1\"], not filelib:is_file(\"/w/\" ++ filename:basename(F, \".erl\") ++ \".beam\")],
        case catch $2 of
            ok -> halt(0);
            {Tag, W} when is_binary(W), Tag == error orelse Tag == failed -> io:format(standard_error, \"~ts~n\", [W]), halt(1);
            W -> io:format(standard_error, \"~P~n\", [W, 30]), halt(1)
        end."'
tables_dump() {
    local name n b
    xep_box
    name=$(lit "$(name_of "$1")")
    { echo 'BEGIN;'
      lines_table m < "$1/manifest.json"
      lines_table o < "$1/owners.jsonl"
      echo "SELECT migrate.prepare($name); COMMIT;"; } | dst >/dev/null
    # about 64 MiB of parts at a time
    dst <<<"SELECT t.host || E'\t' || t.owner || E'\t' || (CASE WHEN o.room THEN 't' ELSE 'f' END) || E'\t' || t.path FROM migrate.part t JOIN migrate.owner o USING (host, owner)
        WHERE o.source = $name AND o.taken ORDER BY t.host, t.owner, t.path" > "$work/parts"
    if [ -s "$work/parts" ]; then
        rm -f "$work"/batch.*
        (cd "$1" && cut -f 4 "$work/parts" | tr '\n' '\0' | xargs -0 stat -c %s) | paste - "$work/parts" |
            awk -F '\t' -v w="$work/batch." 'BEGIN { n = 1 } { if (size > 0 && size + $1 > 67108864) { n++; size = 0 } size += $1; print $2 "\t" $3 "\t" $4 "\t" $5 > (w n) }'
        n=$(ls "$work"/batch.* | wc -l)
        echo "$(name_of "$1"): $(wc -l < "$work/parts") parts of archives in $n goes"
        # the first alone: it compiles what the others run
        for b in $(seq "$n"); do
            [ "$b" = 1 ] || parallel
            { echo 'BEGIN; SET LOCAL synchronous_commit = off;'
              echo 'CREATE TEMP TABLE r (host text, owner text, path text, ts bigint, id text, peer text, bare text, nick text, xml text, body text, origin text, refs text, bad text) ON COMMIT DROP; COPY r FROM STDIN;'
              xep "$1" /m/migrate_xep0227.erl 'migrate_xep0227:rows("/dump", "/w/batch.'"$b"'")' || exit 1
              echo '\.'; echo 'SELECT migrate.take(); COMMIT;'; } | dst >/dev/null &
            [ "$b" != 1 ] || all_done
        done
        all_done
    fi
    ask n dst 'SELECT migrate.resolve()'
    ask n dst "SELECT count(*) FROM migrate.compare($name)"
    [ "$n" = 0 ] || die "$(name_of "$1"): archives differ from the dump (the report names them)"
}

# erl EXPRESSION: its value, evaluated in the running node (erl_call reads the cookie's file itself)
erl() {
    # shellcheck disable=SC2016
    printf '%s\n' "$1" | $MIGRATE_NODE sh -c '. /opt/ejabberd/conf/ejabberdctl.cfg
        set -- $(ls -d /opt/ejabberd-*/erts-*/bin)
        if [ -n "${ERL_DIST_PORT:-}" ]; then at="-address 127.0.0.1:$ERL_DIST_PORT"; else at="-sname $ERLANG_NODE"; fi
        exec "$1/erl_call" $at -e'
}
# in_node SOURCE MODE: migrate_import.erl on SOURCE's small files in the node; its result.jsonl in $work/result
in_node() {
    local dir answer
    # (the module by itself: what the dump has is not beside it when it is compiled)
    # shellcheck disable=SC2016
    dir=$($MIGRATE_NODE sh -c 'umask 077; d=$(mktemp -d) && mkdir "$d/dump" "$d/code" && echo "$d"') || die "no running node"
    rm -rf "${work:?}/say"; mkdir -p "$work/say/code"
    cp "$here/migrate_import.erl" "$work/say/code/"
    # (a name with a line's end in it is no name of a document's: prepare() has refused it)
    dst <<<"SELECT jid FROM migrate.given WHERE source = $(lit "$(name_of "$1")") AND jid !~ '[[:cntrl:]]'" > "$work/say/given"
    dst <<<"SELECT address FROM migrate.address WHERE source = $(lit "$(name_of "$1")") AND kind = 'rooms' AND migrate.room_domain(source, address) IS NOT NULL" > "$work/say/rooms"
    tar -cf - -C "$work/say" . | $MIGRATE_NODE tar -xf - -C "$dir" 2>/dev/null || true
    tar -cf - --exclude='*.mam.*' --exclude=state.json --exclude=./files -C "$1" . | $MIGRATE_NODE tar -xf - -C "$dir/dump" 2>/dev/null || true
    # (tar may complain of the directory's own mode; what came is counted)
    # shellcheck disable=SC2016
    [ "$($MIGRATE_NODE sh -c 'find "$1" -type f | wc -l' sh "$dir")" = "$(($(find "$work/say" -type f | wc -l) + $(find "$1" -path "$1/files" -prune -o -type f ! -name '*.mam.*' ! -name state.json -print | wc -l)))" ] ||
        die "$(name_of "$1"): it did not all arrive in the node"
    answer=$(erl "Dir = \"$dir\", Lib = code:lib_dir(ejabberd),
        {ok, M, B} = compile:file(Dir ++ \"/code/migrate_import.erl\", [binary, {i, Lib ++ \"/include\"}, {i, filename:dirname(Lib)}]),
        {module, M} = code:load_binary(M, \"migrate_import\", B), migrate_import:run(Dir, $2).")
    $MIGRATE_NODE sh -c 'cat "$1/result.jsonl"; got=$?; rm -rf "$1"; exit $got' sh "$dir" > "$work/result" 2>"$work/err" || answer+=" $(cat "$work/err")"
    [ "$answer" = "{ok, ok}" ] || { { grep -F '"what":"failed"' "$work/result"; grep -F 'this server refuses' "$work/result"; grep -F '"look"' "$work/result" | grep -vF 'this server refuses'; } | plain | sed -n 1,20p >&2 || true; die "$(name_of "$1"): $answer"; }
}

# ---- the commands

# addresses: what each source serves, remembered from run to run; then
# clashes: what stands in the way, if anything, a line each
addresses() {
    local s
    for s in "${sources[@]}"; do
        if [ "$(kind_of "$s")" = dump ]; then lines_table m < "$s/manifest.json"
        else
            echo 'CREATE TEMP TABLE m (address text, kind text); COPY m FROM STDIN;'
            awk -F '\t' 'BEGIN { k["mod_muc"] = "rooms"; k["mod_http_upload"] = "uploads"; k["mod_pubsub"] = "pubsub" }
                $1 == "host" { print $2 "\taccounts" } $1 == "service" { print $4 "\t" k[$3] } $1 == "component" { print $3 "\tcomponent" }' "$s/found"
            echo '\.'
        fi
        echo "DELETE FROM migrate.address WHERE source = $(lit "$(name_of "$s")");"
        echo "INSERT INTO migrate.address SELECT $(lit "$(name_of "$s")"), $([ "$(kind_of "$s")" = dump ] && echo "h.key, h.value FROM m, json_each_text(m.line::json -> 'hosts') h" || echo 'address, kind FROM m') ON CONFLICT DO NOTHING; DROP TABLE m;"
    done | dst
}
# ---- where the rooms are. The sources' keep their addresses
# frame WORD...: a function of the frame's (scripts/frame.sh), for this deployment
frame() { DOMAIN=$1 more=$2 here=$root ENGINE=$ENGINE state=${state:-/nowhere} sh -c '. "$here/scripts/frame.sh"; die() { echo "$*" >&2; exit 1; }; shift 2; "$@"' sh "$@"; }
# domains_here: the deployment's domains; without one, all of the sources'
domains_here() {
    if [ -n "${DOMAIN:-}" ]; then
        # (DOMAINS has them all, DOMAIN first; as given, else as make env wrote it)
        echo "$DOMAIN $(tr ', ' '\n\n' <<<"${DOMAINS:-$(sed -n 's/^DOMAINS=//p' "$state/compose.env" 2>/dev/null)}" | grep -vxF "$DOMAIN" | paste -sd ' ' -)"
    else room_places | awk '$1 == "domain" && !had[$3]++ { printf "%s ", $3 }'; fi
}
# room_places: of each source, a line a domain: `domain NO DOMAIN`, and a
# line a place its rooms are at: `rooms NO ADDRESS HOW-MANY`. (Read as text:
# what is not a plain name is passed over, and the check says it)
room_places() {
    local s n=0 h
    for s in "${sources[@]}"; do
        n=$((n + 1))
        if [ "$(kind_of "$s")" = ejabberd ]; then
            awk -F '\t' -v n=$n '$1 == "host" { print "domain", n, $2 } $1 == "service" && $3 == "mod_muc" { print "rooms", n, $4, 0 }' "$s/found"
        else
            { sed -n 's/.*"hosts": *{\([^{}]*\)}.*/\1/p' "$s/manifest.json" | grep -o '"[^" ]*": *"[a-z]*"' | sed 's/"\([^"]*\)": *"\(.*\)"/\2 \1/' || true; } > "$work/places"
            sed -n 's/^accounts /domain '$n' /p' "$work/places"
            while read -r h; do
                echo "rooms $n $h $(sed 's/.*"counts"//' "$s/manifest.json" | grep -o "\"${h//./\\.}\": *{[^{}]*}" | sed -n 's/.*"rooms": *\([0-9]\{1,9\}\).*/\1/p' | head -n 1)"
            done < <(sed -n 's/^rooms //p' "$work/places" | LC_ALL=C sort)     # (its order is by chance)
        fi
    done | awk '$3 ~ /^[a-z0-9.-]+$/ && $3 !~ /^[.-]|\.$|\.\./'
}
# room_words: ROOMS_AT and ROOMS_ALSO, a line each, "ADDRESS=DOMAIN ...": as
# the operator says; else the main address of a domain is conference.<domain>
# if a source has rooms there, or the one with most of them, or the first
room_words() {
    local d a at='' also='' typed_at typed_also all main domains taken more
    if [ -f "${state:-}/compose.env" ] && [ "$command" != names ]; then
        sed -n '/^ROOMS_A\(T\|LSO\)=/p' "$state/compose.env"; return 0
    fi
    domains=$(domains_here); d=${domains%% *} more=$(echo ${domains#"$d"})
    typed_at=$(frame "$d" "$more" rooms_words $(tr ',' ' ' <<<"${ROOMS_AT:-}")) && typed_also=$(frame "$d" "$more" rooms_words $(tr ',' ' ' <<<"${ROOMS_ALSO:-}")) || die "ROOMS_AT, ROOMS_ALSO: see above"
    # (each at the longest of its own source's domains it is below)
    room_places | awk '{ l[NR] = $0 } $1 == "domain" { d[$2, $3] = 1; own[$2] = own[$2] " " $3 } END {
        for (i = 1; i <= NR; i++) { split(l[i], x, " "); if (x[1] != "rooms") continue; best = ""; k = split(own[x[2]], o, " ")
            for (j = 1; j <= k; j++) if (length(x[3]) > length(o[j]) + 1 && substr(x[3], length(x[3]) - length(o[j])) == "." o[j] && length(o[j]) > length(best)) best = o[j]
            if (best != "") print best, x[3], x[4] + 0 } }' > "$work/rooms-at"
    for d in $domains; do
        all=
        while read -r a; do
            accept "rooms:$a" || frame "${domains%% *}" "$more" rooms_taken "$a" >/dev/null || all+=" $a"
        done < <(awk -v d="$d" '$1 == d { if (!($2 in n)) order[++k] = $2; n[$2] += $3 } END { for (i = 1; i <= k; i++) print n[order[i]], i, order[i] }' "$work/rooms-at" | sort -k1,1nr -k2,2n | cut -d ' ' -f 3)
        main=$(tr ' ' '\n' <<<"$typed_at" | sed -n "s/=${d//./\\.}\$//p")
        if [ -z "$main" ]; then
            case " $all " in *" conference.$d "*|'  ') main=conference.$d ;; *) main=${all# }; main=${main%% *} ;; esac
        fi
        [ "$main" = "conference.$d" ] || at+=" $main=$d"
        for a in $all; do case " $main $(tr '=' ' ' <<<"$typed_at $typed_also") " in *" $a "*) ;; *) also+=" $a=$d" ;; esac; done
    done
    echo "ROOMS_AT=${at# }"
    echo "ROOMS_ALSO=$(echo $also $typed_also)"
}
# rooms_here: migrate.room_host by them
rooms_here() {
    local d words at
    words=$(room_words)
    at=" $(sed -n 's/^ROOMS_AT=//p' <<<"$words") "
    { echo 'BEGIN; TRUNCATE migrate.room_host; COPY migrate.room_host FROM STDIN;'
      for d in $(domains_here); do case $at in *"=$d "*) ;; *) printf 'conference.%s\t%s\n' "$d" "$d" ;; esac; done
      sed 's/^ROOMS_A[A-Z]*=//' <<<"$words" | tr ' ' '\n' | sed '/=/!d; s/=/\t/'
      printf '\\.\nCOMMIT;\n'; } | dst
}
# clashes: what stands in the way of the sources being one deployment, each by `problem`
clashes() {
    local domains=NULL rest n address src_ why
    # shellcheck disable=SC2046
    [ -z "${DOMAIN:-}" ] || domains=$(array $(domains_here))
    ask rest dst "SELECT migrate.clashes($domains)"
    while IFS= read -r n; do [ -z "$n" ] || problem "$n"; done <<<"$rest"
    ask rest dst "SELECT address, source FROM migrate.address a WHERE kind = 'rooms' AND migrate.room_domain(source, address) IS NULL
        AND EXISTS (SELECT 1 FROM migrate.room_host r JOIN migrate.address d ON d.kind = 'accounts' AND d.address = r.domain AND d.source = a.source)
        -- (below a domain that is not here yet: that one is said, and its rooms come with it)
        AND NOT EXISTS (SELECT 1 FROM migrate.address d WHERE d.source = a.source AND d.kind = 'accounts' AND a.address LIKE '%.' || d.address AND d.address NOT IN (SELECT domain FROM migrate.room_host)) ORDER BY 1, 2"
    while IFS="$sep" read -r address src_; do
        [ -n "$address" ] || continue
        # shellcheck disable=SC2046,SC2086
        if why=$(set -- $(domains_here); d=$1; shift; frame "$d" "$*" rooms_taken "$address"); then
            problem "$src_ has rooms at $address, and this server has $why there. They cannot both be: these rooms stay behind" "rooms:$address"
        else
            problem "$src_ has rooms at $address, which is below none of its domains. If the name is yours: ROOMS_ALSO=\"$address=<the domain whose rooms they are>\". Else they stay behind" "rooms:$address"
        fi
    done <<<"$rest"
    if [ ! -f "${state:-}/compose.env" ]; then
        rest=$(room_words | sed -n 's/^ROOMS_AT=//p; ' | tr ' ' '\n' | sed '/^$/d; s/^\([^=]*\)=\(.*\)/  the rooms of \2 are at \1, in place of conference.\2: new ones are made there/'
            room_words | sed -n 's/^ROOMS_ALSO=//p' | tr ' ' '\n' | sed '/^$/d; s/^\([^=]*\)=\(.*\)/  the rooms of \2 at \1 stay there; new ones are made at its main address/')
        [ -z "$rest" ] || printf '%s\n%s\n' "$rest" "  each of these addresses needs its DNS records (make dns) and stands in the certificate"
    fi
}
# services: what else the sources serve under a name of its own
services() {
    local rest n='' address src_ s
    ask rest dst "SELECT h.jid, h.source FROM migrate.has h JOIN migrate.address a ON (a.source, a.address, a.kind) = (h.source, h.jid, 'pubsub')
        WHERE h.jid NOT IN (SELECT 'pubsub.' || d.address FROM migrate.address d WHERE d.kind = 'accounts' AND d.source = h.source) ORDER BY 1, 2"
    while IFS="$sep" read -r address src_; do
        [ -z "$address" ] || problem "$src_ has pubsub nodes at $address. Nodes come at pubsub.<domain> alone, for a domain of that source: these stay behind" "nodes:$address"
    done <<<"$rest"
    ask rest dst "SELECT address, source FROM migrate.address WHERE kind = 'uploads' ORDER BY 1, 2"
    while IFS="$sep" read -r address src_; do
        [ -n "$address" ] || continue
        # (an ejabberd says its links' address; a Prosody's is the service's name)
        for s in "${sources[@]}"; do
            [ "$(name_of "$s")" != "$src_" ] || [ "$(kind_of "$s")" != ejabberd ] || n=$(awk -F '\t' '$1 == "uploads" && $3 == "url" { print $4 }' "$s/found" | sort -u | paste -sd ' ' -)
        done
        echo "  old links to files of $src_ lead to ${n:-$address}: that name needs a DNS record to this host, a certificate and a place in your proxy (docs/migrate-details.md, \"Old links\")"; n=
    done <<<"$rest"
}
# admins VARIABLE: whether an account that comes would be the administrator here (one nobody can sign in to
# would not: setup makes the administrator then, under a name that is not closed)
admins() {
    local n who
    who=$(sed -n 's/^EJABBERD_MACRO_ADMIN_NAME=//p' "${state:-/nowhere}/settings.env" 2>/dev/null || true); who=${who:-${SETUP_ADMIN:-admin}}@${DOMAIN:-}
    printf -v "$1" ''
    [ -n "${DOMAIN:-}" ] && ! accept admin || return 0
    ask n dst "SELECT g.source FROM migrate.given g JOIN migrate.has h USING (jid, source) WHERE h.kind = 'account' AND NOT h.shut AND g.jid = $(lit "$who")"
    [ -z "$n" ] || printf -v "$1" '%s' "$who comes from $n and would be the administrator of this server, with its old password. If that is meant: IMPORT_ACCEPT=admin. If not: drop it by IMPORT_LIST, or give another ADMIN_USERNAME"
}
# only_sha1 N: so many accounts of the source have the oldest hash alone
only_sha1() {
    [ "$1" != 0 ] && [ "${LEGACY_SCRAM:-}" != 1 ] && ! grep -qsx LEGACY_SCRAM=1 "${state:-/nowhere}/settings.env" || return 0
    echo "  look: $1 accounts have the SCRAM-SHA-1 form of their password alone: without LEGACY_SCRAM=yes many clients cannot sign in to them"
}
# problem TEXT [RISK]: what ends the import, unless the RISK was accepted
problem() {
    if [ -n "${2:-}" ] && accept "$2"; then echo "  as told ($2): $1"; return 0; fi
    echo "PROBLEM: $1"; bad=1
    [ -z "${2:-}" ] || risks+=" $2"
}
# check: what the sources have and what stands in the way; $bad says whether anything does
# (never under an || or an if: the shell would then end for none of its steps)
check() {
    local s name wrong rest unknown plan sh n risks=''
    bad=0
    addresses
    rooms_here
    clashes
    ask rest dst "SELECT 'not moved, it runs beside the server: ' || address || ' (' || source || ')' FROM migrate.address WHERE kind = 'component' ORDER BY 1"
    [ -z "$rest" ] || printf '%s\n' "$rest"
    holdings ${sizes:+sizes}
    services
    decide rest
    while IFS= read -r n; do [ -z "$n" ] || problem "$n"; done <<<"$rest"
    ask rest dst "SELECT kind || ' ' || jid || ' (' || source || ')' FROM migrate.has h WHERE odd AND NOT EXISTS (SELECT 1 FROM migrate.list l WHERE l.jid = h.jid AND l.action = 'drop') ORDER BY 1 LIMIT 20"
    while IFS= read -r n; do [ -z "$n" ] || echo "  look: the $n stays behind, with its history: nobody can reach a name written so. To keep it rename it on the old server first"; done <<<"$rest"
    admins rest
    # (its word stands in its own line alone, not in the one below that is there to be copied)
    [ -z "$rest" ] || problem "$rest"
    for s in "${sources[@]}"; do
        echo "$(name_of "$s"): what it has, and what comes"
        # (a rehearsal's dump on the day would lose what was written since)
        if grep -q '  mnesia\.backup$' "$s/SHA256SUMS"; then echo "  look: this dump is of $(date -d "@$(stat -c %Y "$s/SHA256SUMS")" '+%F %H:%M'), WHILE THE OLD SERVER RAN: what was written there since is not in it"
        else echo "  the dump is of $(date -d "@$(stat -c %Y "$s/SHA256SUMS")" '+%F %H:%M')"; fi
        ask rest dst "SELECT format('  %-12s %10s %10s', h.kind || CASE h.kind WHEN 'closed' THEN ' names' ELSE 's' END, count(*), count(*) FILTER (WHERE EXISTS (SELECT 1 FROM migrate.given g WHERE (g.jid, g.source) = (h.jid, h.source))))
            FROM migrate.has h WHERE h.source = $(lit "$(name_of "$s")") GROUP BY h.kind ORDER BY h.kind"
        printf '%s\n' "$rest"
        files_of "$s"
        if [ "$(kind_of "$s")" = dump ]; then
            { lines_table m < "$s/manifest.json"
              echo "SELECT '  ' || h.key || ': ' || coalesce(string_agg(c.key || ' ' || c.value, ', ' ORDER BY c.key), 'nothing')
                  FROM m, json_each(line::json -> 'counts') h LEFT JOIN json_each_text(h.value) c ON true GROUP BY h.key ORDER BY h.key;"; } | dst
            # (what the source's own storage could not give is a loss somebody has to know of)
            rest=$({ lines_table m < "$s/manifest.json"
              echo "SELECT h.key || ':' || replace(k.key, ' ', '_') || ' ' || sum(y.value::bigint) FROM m, json_each(line::json -> 'left') h, json_each(h.value) k, json_each_text(k.value) y
                  WHERE y.key LIKE 'the storage does not give it%' OR y.key LIKE 'not text XML can hold%' GROUP BY h.key, k.key ORDER BY 1;"; } | dst)
            while read -r name n; do [ -z "$name" ] || problem "$(name_of "$s"): its own storage could not give $n of ${name#*:} (${name%%:*})" "lost:${name// /_}"; done <<<"$rest"
            rest=$({ lines_table m < "$s/manifest.json"; own_of; echo "SELECT host, store, had, read FROM own WHERE read < had ORDER BY 1, 2;"; } | dst)
            [ -z "$rest" ] || while IFS="$sep" read -r name wrong sh n; do
                problem "$(name_of "$s"): the storage of the old server has $sh in $wrong ($name), and $n of them came into this dump. Make the dump again; what it said on the old server says more" "fewer:$name:${wrong// /_}"
            done <<<"$rest"
            rest=$({ lines_table m < "$s/manifest.json"; echo "SELECT CASE WHEN line::json -> 'own' IS NULL THEN 'old' ELSE (SELECT string_agg(regexp_replace(x, '[^A-Za-z0-9_. -]', '?', 'g'), ', ') FROM json_array_elements_text(line::json -> 'uncounted') x) END FROM m;"; } | dst)
            case $rest in
                '') ;;
                old) echo "  look: this dump does not say how much the old server had, so nothing compares what was read with that: it is of an older export-prosody.sh. Make it again with this one" ;;
                *) echo "  look: nobody could count by another way what the old server has in: $rest" ;;
            esac
            # (a kind that came, and nothing says how much of it there was)
            rest=$({ lines_table m < "$s/manifest.json"; own_of; cat <<'SQL'
WITH hosts AS (SELECT key AS host, value AS is FROM m, json_each_text(line::json -> 'hosts')), nobody AS (SELECT u FROM m, json_array_elements_text(line::json -> 'uncounted') u)
SELECT string_agg(regexp_replace(c.host, '[^A-Za-z0-9_.-]', '?', 'g') || ' ' || c.kind || ' (' || c.n || ')', ', ' ORDER BY c.host, c.kind)
    FROM (SELECT h.key AS host, k.key AS kind, k.value AS n FROM m, json_each(line::json -> 'counts') h, json_each_text(h.value) k WHERE k.value <> '0') c
    JOIN (VALUES ('accounts', 'accounts'), ('roster', 'roster'), ('offline', 'offline'), ('uploads', 'uploads'), ('rooms', 'config'), ('messages', 'archive'), ('messages', 'muc_log'), ('pubsub_items', 'pep items'),
        ('pubsub_items', 'pubsub items')) v (kind, store) USING (kind) LEFT JOIN hosts USING (host)
        LEFT JOIN own ON own.host = regexp_replace(c.host, '[^A-Za-z0-9_.-]', '?', 'g') AND own.store = v.store
    WHERE (SELECT line::json -> 'own' IS NOT NULL FROM m) AND own.host IS NULL AND CASE hosts.is WHEN 'accounts' THEN v.store NOT IN ('muc_log', 'pubsub items') WHEN 'rooms' THEN v.store <> 'archive' WHEN 'pubsub' THEN v.store <> 'pep items' ELSE true END
        AND c.host || ' ' || v.store NOT IN (SELECT u FROM nobody);
SQL
            } | dst)
            [ -z "$rest" ] || echo "  look: the old server's own count says nothing of these, so nothing compares them with it, how many came in brackets: $rest"
            only_sha1 "$({ (cd "$s" && find . -path ./files -prune -o -name '*.xml' ! -name '*.mam.*' -print0 | xargs -0 grep -l SCRAM-SHA-1 | tr '\n' '\0' | xargs -0r grep -L 'SCRAM-SHA-256\|SCRAM-SHA-512'); } | wc -l)"
            continue
        fi
        open_ejabberd "$s"
        # (what a module the source runs and this server has not did for its people)
        xep_box
        $ENGINE exec "$box" sh -c 'ls /opt/ejabberd-*/lib/ejabberd-*/ebin /opt/ejabberd/.ejabberd-modules/*/ebin 2>/dev/null; true' | sed -n 's/\.beam$//p' | LC_ALL=C sort -u > "$work/modules"
        rest=$(awk -F '\t' '$1 == "module" { print $3 }' "$s/found" | LC_ALL=C sort -u | LC_ALL=C comm -23 - "$work/modules" | paste -sd ' ' -)
        [ -z "$rest" ] || echo "  look: modules of the source this server has not: $rest"
        plan_ejabberd "$s"
        ask rest src "SELECT count(*) FROM (SELECT 1 FROM users GROUP BY server_host, username HAVING max(type) = 2) t"
        only_sha1 "$rest"
        while IFS="$sep" read -r name wrong rest n <&3; do
            ask rest src "$rest"
            [ "$rest" != 0 ] || continue
            if [ "$wrong" = - ]; then
                ask n src "SELECT count(*) FROM (${n%%"$sep"*}) x"
                printf '  %-22s %10s %10s\n' "$name" "$rest" "$n"
            else problem "$(name_of "$s"), table $name with $rest rows: $wrong" "table:$name"; fi
        done 3<<<"$plan"
        ask rest src "SELECT d FROM unnest($domains) d WHERE d NOT IN (SELECT server_host FROM users)"
        for name in $rest; do echo "  look: $name has no account"; done
        forms
        while read -r name rest; do
            [ -z "$name" ] || problem "$(name_of "$s"): this server does not know the table $name, which has $rest rows" "table:$name"
        done <<<"$unknown"
        fewer rest
        [ -z "$rest" ] || while IFS="$sep" read -r name wrong n; do
            problem "$(name_of "$s"): the old server had $wrong rows in $name when they were counted, and in this dump there are $n. Of Mnesia, which is counted at the first dump, a few can be people's own doing since; of more, make the dump again" "fewer:$name"
        done <<<"$rest"
        uncounted rest
        [ -z "$rest" ] || echo "  look: the old server's own count says nothing of these tables, so nothing compares them with it, rows in brackets: $rest"
        unclosed rest
        [ -z "$rest" ] || echo "  look: the old ejabberd did not end in order and left tables open. They were read whole, rows in brackets: $rest. Do NOT start it again before you have a copy of its Mnesia directory (docs/migrate-details.md)"
        { [ -z "$(awk -F '\t' '$1 == "auth" && $3 == "mnesia" || $1 == "store" && $4 == "mnesia"' "$s/found")" ] || grep -q '^count' "$s/found"; } &&
            { ! grep -q '  ejabberd\.dump$' "$s/SHA256SUMS" || grep -q '^rows' "$s/found"; } ||
            echo "  look: this dump does not say how many rows the old server had, so nothing compares what was read with that: it is of an older export-ejabberd.sh, or the old server did not tell. Make the dump again with this one"
        damaged rest
        [ -z "$rest" ] || while IFS="$sep" read -r name n; do problem "$(name_of "$s"): $n damaged entries of $name, which stay behind" "mnesia:$name"; done <<<"$rest"
    done
    [ "$bad" = 0 ] || [ -z "$risks" ] || echo "If all of that may be: IMPORT_ACCEPT=\"$(tr ' ' '\n' <<<"${accepted[*]:-}$risks" | sed '/^$/d' | LC_ALL=C sort -u | paste -sd ' ' -)\""
}

tables() {
    # the nodes cache what they read: none may run on the tables written here
    local s others who
    ask others dst "SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND pid <> pg_backend_pid() AND backend_type = 'client backend'"
    [ "$others" = 0 ] || die "the database has $others other connections: stop every ejabberd node first"
    ask others dst "SELECT (SELECT count(*) FROM (SELECT 1 FROM public.users LIMIT 1) x) + (SELECT count(*) FROM (SELECT 1 FROM public.archive LIMIT 1) x) + (SELECT count(*) FROM (SELECT 1 FROM public.muc_room LIMIT 1) x)"
    [ "$others" = 0 ] || die "this server has accounts, messages or rooms already: an import is for an empty one"
    if [ -z "${checked:-}" ]; then
        check > "$work/checked"
        [ "$bad" = 0 ] || { grep -v '^  ' "$work/checked" >&2; die "see PROBLEM above"; }
    fi
    for s in "${sources[@]}"; do "tables_$(kind_of "$s")" "$s"; done
    # the name of an account that does not come is closed, and so is one nobody can sign in to: its place in
    # others' lists and rooms, or its history, is here. (But for the administrator's, which setup is to make)
    who=$(sed -n 's/^EJABBERD_MACRO_ADMIN_NAME=//p' "${state:-/nowhere}/settings.env" 2>/dev/null || true)
    dst <<<"BEGIN; INSERT INTO migrate.closed SELECT DISTINCT split_part(h.jid, '@', 1), split_part(h.jid, '@', 2) FROM migrate.has h LEFT JOIN migrate.given g USING (jid)
            WHERE h.kind = 'account' AND NOT h.odd AND (g.jid IS NULL OR h.shut AND g.source = h.source) AND h.jid <> $(lit "${who:-admin}@${DOMAIN:-}") AND EXISTS (SELECT 1 FROM migrate.address a WHERE a.kind = 'accounts' AND a.address = split_part(h.jid, '@', 2))
                AND NOT EXISTS (SELECT 1 FROM public.tombstones t WHERE t.username || '@' || t.server_host = h.jid) ON CONFLICT DO NOTHING;
        INSERT INTO public.tombstones (username, server_host, deleted_at) SELECT username, host, extract(epoch FROM now())::bigint FROM migrate.closed; COMMIT"
    dst <<<'VACUUM ANALYZE public.archive'
    echo "tables: done"
}

accounts() {
    local s
    for s in "${sources[@]}"; do
        [ "$(kind_of "$s")" = dump ] || continue
        in_node "$s" write
        { lines_table r < "$work/result"
          echo "SELECT $(lit "$(name_of "$s"): ") || (x ->> 'host') || ': ' || (x ->> 'kind') || ' written ' || (x ->> 'n') FROM r, LATERAL (SELECT line::json AS x) y WHERE x ->> 'what' = 'written' AND x ->> 'n' <> '0' ORDER BY n;"; } | dst
    done
    echo "accounts: done; every node is to be started anew before users come"
}

# report: a line a host and kind; WRONG ends it with an error
report() {
    local s name problem all query cols slice sp dp n t rows wrong=0 unknown plan sh there here_ skipped
    printf '%-26s %-22s %10s %10s %10s  %s\n' HOST WHAT SOURCE HERE LEFT ''
    for s in "${sources[@]}"; do
        if [ "$(kind_of "$s")" = dump ]; then report_dump "$s"; continue; fi
        open_ejabberd "$s"
        plan_ejabberd "$s"
        while IFS="$sep" read -r name problem all query cols slice sp dp <&3; do
            ask all src "$all"
            if [ "$problem" != - ]; then
                [ "$all" = 0 ] || line "$name" "$all" 0 "$all" "$(skipped_table "$name" && echo "ok: left out as told, $problem" || echo "WRONG: $problem")"
                continue
            fi
            ask there src "$sp"; ask here_ dst "$dp"
            printf '%s\n' "$there" > "$work/src"; printf '%s\n' "$here_" > "$work/dst"
            n=$(awk -F "$sep" "{ n += \$$([ "$name" = archive ] && echo 2 || echo 1) } END { print n + 0 }" "$work/dst")
            rows=$(awk -F "$sep" "{ n += \$$([ "$name" = archive ] && echo 2 || echo 1) } END { print n + 0 }" "$work/src")
            [ "$all" = 0 ] && [ "$n" = 0 ] && continue
            if ! cmp -s "$work/src" "$work/dst"; then t="WRONG: $rows to come, other rows here"
            elif [ "$rows" != "$all" ]; then t="ok; left out: $((all - rows)) of addresses that do not come from here, or that nobody has"
            else t=ok; fi
            line "$name" "$all" "$n" "$((all - rows))" "$t"
        done 3<<<"$plan"
        while read -r t rows; do
            [ -z "$t" ] || line "$t" "$rows" 0 "$rows" "$(skipped_table "$t" && echo "ok: left out as told" || echo "WRONG: a table this server does not know")"
        done <<<"$unknown"
        ask rows src "SELECT count(*) FROM no_password"
        [ "$rows" = 0 ] || line "no password" "$rows" 0 "$rows" "ok; left out: an empty password, or no proper hash of one, lets nobody in. The names are closed"
        ask there src "SELECT name, sum(n) FROM past_bounds GROUP BY name ORDER BY 1"
        [ -z "$there" ] || while IFS="$sep" read -r t n; do
            line "$t" "$n" 0 "$n" "ok; left out: larger or longer than this server or its database takes"
        done <<<"$there"
        ask there src "SELECT name, sum(n) FROM elsewhere GROUP BY name ORDER BY 1"
        [ -z "$there" ] || while IFS="$sep" read -r t n; do
            line "$t" "$n" 0 "$n" "ok; left out: of another domain or service, or from before its data went to another store"
        done <<<"$there"
        fewer there
        [ -z "$there" ] || while IFS="$sep" read -r t n rows; do
            line "$t" "$n" "$rows" "$((n - rows))" "$(accept "fewer:$t" && echo "ok: fewer than the old server had, as told" || echo "WRONG: the old server had $n rows when it ran")"
        done <<<"$there"
        damaged there
        [ -z "$there" ] || while IFS="$sep" read -r t n; do
            line "$t" "$n" 0 "$n" "$(accept "mnesia:$t" && echo "ok: damaged, left out as told" || echo "WRONG: $n damaged entries")"
        done <<<"$there"
        ask skipped dst "SELECT name, why FROM migrate.skipped ORDER BY 1"
        while IFS="$sep" read -r t problem; do
            ask rows src "SELECT CASE WHEN to_regclass('public.$t') IS NULL THEN 0 ELSE 1 END"
            [ "$rows" = 0 ] || ask rows src "SELECT count(*) FROM public.\"$t\""
            [ "$rows" = 0 ] || [ "$t" = schema_version ] || line "$t" "$rows" 0 "$rows" "ok; left out: $problem"
        done <<<"$skipped"
    done
    # contacts who did not come along; rows here that no source gives
    dst <<<"SELECT format('  look: %s roster entries name an account of %s that was left out', count(*), c.host) FROM public.rosterusers r JOIN migrate.closed c ON r.jid = c.username || '@' || c.host GROUP BY c.host ORDER BY 1"
    ask there dst "SELECT (SELECT count(*) FROM public.users WHERE username || '@' || server_host NOT IN (SELECT jid FROM migrate.given))
        + (SELECT count(*) FROM public.muc_room WHERE name || '@' || host NOT IN (SELECT jid FROM migrate.given))
        + (SELECT count(*) FROM (SELECT DISTINCT username, server_host FROM public.archive) a WHERE CASE WHEN username LIKE '%@%' THEN username ELSE username || '@' || server_host END NOT IN (SELECT jid FROM migrate.given))"
    [ "$there" = 0 ] || { echo "  WRONG: $there accounts, rooms or archives are here that no source gives"; wrong=1; }
    # all of them in a few numbers
    dst <<<"SELECT format('all: %s of %s: %s accounts, %s contacts, %s messages, %s rooms, %s items of PEP', a.address, string_agg(a.source, ' and ' ORDER BY a.source),
            (SELECT count(DISTINCT username) FROM public.users WHERE server_host = a.address), (SELECT count(*) FROM public.rosterusers WHERE server_host = a.address),
            (SELECT count(*) FROM public.archive WHERE server_host = a.address), (SELECT count(*) FROM public.muc_room WHERE server_host = a.address),
            (SELECT count(*) FROM public.pubsub_item i JOIN public.pubsub_node n USING (nodeid) WHERE split_part(split_part(n.host, '/', 1), '@', 2) = a.address))
        FROM migrate.address a WHERE a.kind = 'accounts' GROUP BY a.address ORDER BY a.address"
    [ "$wrong" = 0 ] || die "what is here is not what the sources and the list say: see WRONG above"
    echo "report: everything accounted for"
}
line() {
    printf '%-26s %-22s %10s %10s %10s  %s\n' "$(tr -d '\n' < "$s/domain" | cut -c1-26)" "$1" "$2" "$3" "$4" "$5"
    case $5 in WRONG*) wrong=1 ;; esac
}
report_dump() {
    local name; name=$(lit "$(name_of "$1")")
    in_node "$1" check
    { lines_table m < "$1/manifest.json"
      lines_table r < "$work/result"
      cat <<SQL
CREATE TEMP TABLE x AS SELECT line::json ->> 'host' AS host, line::json ->> 'kind' AS kind, line::json ->> 'what' AS what, line::json ->> 'why' AS why,
    (line::json ->> 'n')::bigint AS n, line::json ->> 'look' AS look FROM r;
-- what the export itself could not take
INSERT INTO x SELECT h.key, k.key, CASE WHEN (y.key LIKE 'the storage does not give it%' OR y.key LIKE 'not text XML can hold%') AND 'lost:' || h.key || ':' || replace(k.key, ' ', '_') <> ALL ($(array ${accepted[@]+"${accepted[@]}"})) THEN 'lost' ELSE 'gone' END, y.key, y.value::bigint FROM m, json_each(line::json -> 'left') h, json_each(h.value) k, json_each_text(k.value) y;
CREATE TEMP TABLE c AS SELECT h.key AS host, k.key AS kind, k.value::bigint AS n FROM m, json_each(line::json -> 'counts') h, json_each_text(h.value) k;
CREATE TEMP TABLE diff AS SELECT * FROM migrate.compare($name);
INSERT INTO x SELECT host, 'messages', 'same', NULL, sum(n) - (SELECT count(*) FROM migrate.bad b JOIN migrate.owner x USING (host, owner) WHERE x.source = $name AND x.taken AND b.host = o.host) FROM migrate.owner o WHERE source = $name AND taken GROUP BY host;
INSERT INTO x SELECT host, 'messages', 'left', b.why, count(*) FROM migrate.bad b JOIN migrate.owner o USING (host, owner) WHERE o.source = $name AND o.taken GROUP BY host, b.why;
INSERT INTO x SELECT host, 'messages', 'left', 'does not come from here', sum(n)
    FROM migrate.owner WHERE source = $name AND NOT taken GROUP BY host HAVING sum(n) > 0;
INSERT INTO x SELECT host, 'messages', 'differs', NULL, count(*) FROM diff GROUP BY host;
CREATE TEMP TABLE t AS
    SELECT host, kind, coalesce(c.n, 0) AS source, coalesce(x.here, 0) AS here, coalesce(x.gone, 0) AS gone, coalesce(x.differs, 0) AS differs, coalesce(x.unseen, 0) AS unseen, x.lost, x.why
    FROM c FULL JOIN (SELECT host, kind, sum(n) FILTER (WHERE what = 'same') AS here, sum(n) FILTER (WHERE what = 'left') AS gone, sum(n) FILTER (WHERE what IN ('gone', 'lost')) AS unseen, sum(n) FILTER (WHERE what = 'lost') AS lost,
        sum(n) FILTER (WHERE what IN ('differs', 'failed')) AS differs, string_agg(why || ' ' || n, ', ' ORDER BY why) FILTER (WHERE why IS NOT NULL) AS why
        FROM x WHERE look IS NULL GROUP BY 1, 2) x USING (host, kind);
SELECT format('%-26s %-22s %10s %10s %10s  %s', left(host, 26), kind, source + unseen, here, gone + unseen,
    CASE WHEN kind = 'uploads' AND lost IS NULL THEN 'the files are counted by themselves' WHEN differs > 0 THEN 'WRONG: ' || differs || ' missing or other than the source''s'
         WHEN lost > 0 THEN 'WRONG: ' || lost || ' lost: the source''s own storage could not give them (lost:' || host || ':' || kind || ')'
         WHEN kind NOT IN ('room nicks', 'room settings', 'history by default', 'room affiliations', 'component', 'archives', 'prefs addresses', 'pubsub people') AND source <> here + gone THEN 'WRONG: not all accounted for' ELSE 'ok' END
    || coalesce('; left out: ' || why, ''))
    FROM t ORDER BY host, kind;
$(own_of)
SELECT format('%-26s %-22s %10s %10s %10s  %s', left(host, 26), store, had, read, had - read, CASE WHEN 'fewer:' || host || ':' || replace(store, ' ', '_') = ANY ($(array ${accepted[@]+"${accepted[@]}"}))
    THEN 'ok: fewer than the old server had, as told' ELSE 'WRONG: the storage of the old server has ' || had END) FROM own WHERE read < had ORDER BY 1;
SELECT '  look: ' || look || ': ' || why FROM x WHERE look IS NOT NULL ORDER BY 1;
SELECT '  look: the archive of ' || owner || '@' || host || ' has ' || got || ' messages here, ' || want || ' in the dump' FROM diff ORDER BY 1 LIMIT 50;
SELECT '  look: ' || count(*) || ' messages name one that is not in the archive' FROM migrate.refs f JOIN migrate.owner o USING (host, owner) WHERE o.source = $name AND o.taken HAVING count(*) > 0;
SQL
    } | dst > "$work/report"
    cat "$work/report"
    ! grep -q 'WRONG' "$work/report" || wrong=1
}

# draft: what the check saw as a list to begin with: those two sources have first, to be decided
draft() {
    local to=$root/state/${DOMAIN:?}.import/list n
    mkdir -p "$root/state"; (umask 077; mkdir -p "${to%/*}")
    (umask 077; { echo "# IMPORT_LIST (docs/migrate.md). keep ADDRESS SOURCE, or drop ADDRESS SOURCE. A line that begins with ? is not decided. Behind the #: its last day, its messages in bytes"
        dst <<<"SELECT what || ' ' || jid || ' ' || source || E'\t# ' || CASE kind WHEN 'service' THEN 'of the address itself: shared groups, pubsub nodes, reserved nicks;' ELSE kind END
                || ' ' || coalesce(to_char(to_timestamp(nullif(last, 0) / 1000000) AT TIME ZONE 'UTC', 'YYYY-MM-DD'), 'never') || ' ' || coalesce(bytes, 0)
            FROM (SELECT h.*, count(*) OVER (PARTITION BY jid) AS among, CASE WHEN count(*) OVER (PARTITION BY jid) > 1 AND NOT EXISTS (SELECT 1 FROM migrate.list l WHERE l.jid = h.jid AND l.action <> '?') THEN '?'
                    WHEN g.source = h.source THEN 'keep' WHEN g.source IS NULL THEN 'drop' ELSE '# else' END AS what
                FROM migrate.has h LEFT JOIN migrate.given g USING (jid) WHERE h.kind <> 'closed' AND h.jid !~ '[[:cntrl:][:space:]]') x
            ORDER BY among = 1, kind, jid, source"; } > "$to.new")
    mv "$to.new" "$to"
    ask n dst "SELECT count(*) FROM migrate.has WHERE kind <> 'closed' AND jid ~ '[[:cntrl:][:space:]]'"
    [ "$n" = 0 ] || echo "$n names hold a space or a control character: no list can name them, and they come"
    echo "the list to begin with, $(grep -c '^?' "$to" || true) lines to decide: IMPORT_LIST=$to"
}

# exempt BYTES: counted as mod_account_quota counts (its DESIGN.md). Who has a
# limit of his own already keeps it.
exempt() {
    dst <<<"WITH used AS (
            SELECT username || '@' || server_host AS jid, octet_length(xml) AS n FROM public.archive WHERE username NOT LIKE '%@%'
            UNION ALL SELECT split_part(n.host, '/', 1), octet_length(i.payload) FROM public.pubsub_item i JOIN public.pubsub_node n USING (nodeid) WHERE n.host LIKE '%@%'
            UNION ALL SELECT username || '@' || server_host, octet_length(vcard) FROM public.vcard
            UNION ALL SELECT username || '@' || server_host, octet_length(data) FROM public.private_storage
            UNION ALL SELECT username || '@' || server_host, octet_length(xml) FROM public.spool),
        large AS (SELECT split_part(jid, '@', 1) AS username, split_part(jid, '@', 2) AS server_host FROM used GROUP BY jid HAVING sum(n) > $1::bigint),
        made AS (INSERT INTO public.account_limit (username, server_host, what, bytes) SELECT username, server_host, 'messages', -1 FROM large ON CONFLICT DO NOTHING RETURNING username)
        SELECT 'exempt: ' || (SELECT count(*) FROM large) || ' accounts hold more than $1 bytes; ' || (SELECT count(*) FROM made) || ' have no limit from now on'"
}

# files_of SOURCE [copy]: the files people sent, SOURCE/files, as they are to lie in
# this server's own upload directory, where it serves them and counts them for
# who sent them; counted, and with `copy` put there. An ejabberd's lie as they
# lay (files is its docroot); a Prosody's go from their slot to their sender's
# directory, and state/<domain>/old-files/HOST.map says for nginx whose a slot
# is, which an old link does not. A file of somebody who does not come from
# this source stays, and one that s3uploads would take for hollow (UPLOAD_STORE=s3
# could not begin with it: components/s3uploads/proxy, files.go).
files_of() {
    local at host slot name path size who jid first n=0 bytes=0 left=0 hollow=0 none=0 to=/opt/ejabberd/upload src_name=$(name_of "$1")
    local -A of=() not=()
    if [ ! -d "$1/files" ]; then
        if [ "$(kind_of "$1")" = ejabberd ]; then n=$(grep -c '^uploads	[^	]*	docroot	' "$1/found" || true); else n=$(wc -l < "$1/uploads.jsonl"); fi
        [ "$n" = 0 ] || [ -n "${2:-}" ] || problem "$src_name: the files people sent are not beside it, in $src_name/files, and their links will be dead (docs/migrate.md, \"The files\"; an empty directory there says that there are none)" "files:$src_name"
        return 0
    fi
    at=$(cd "$1/files" && pwd -P)
    rm -rf "$work/up" "$work/map"; mkdir -p "$work/up" "$work/map"
    printf '\0hollow, in S3\0\1' > "$work/hollow"
    # link FILE DOMAIN AS: FILE is to go there as AS, a further domain's below its name
    link() {
        local as=$3
        if cmp -s -n 16 "$1" "$work/hollow"; then hollow=$((hollow + 1)); echo "  look: a file with the mark of one whose content is in an S3 store stays behind: $(printf %s "$3" | sha256sum | cut -c1-16)"; return 0; fi
        [ "$2" = "$first" ] || as=$2/$3
        n=$((n + 1)) bytes=$((bytes + $(stat -Lc %s "$1")))
        [ -z "$copying" ] || { mkdir -p "$work/up/${as%/*}"; ln -s "$1" "$work/up/$as"; }
    }
    # (mod_http_upload's own name for an account's directory)
    digest() { printf %s "$1" | sha1sum | cut -d' ' -f1; }
    local copying=${2:-}
    first=${DOMAIN:-$(dst <<<"SELECT min(address) FROM migrate.address WHERE kind = 'accounts'")}
    local -A comes=()
    # whose a directory is, and that of somebody who does not come from here
    dst <<<"COPY (SELECT h.jid, split_part(h.jid, '@', 2), EXISTS (SELECT 1 FROM migrate.given g WHERE (g.jid, g.source) = (h.jid, h.source)) FROM migrate.has h WHERE h.kind = 'account' AND h.source = $(lit "$src_name")) TO STDOUT (DELIMITER E'\x1f')" > "$work/people"
    if [ "$(kind_of "$1")" = ejabberd ]; then
        local domains; domains=$(tr ',' ' ' < "$1/domain")
        while IFS="$sep" read -r who host jid; do
            printf -v who '%b' "$who"; slot=$(digest "$who"); of[$slot]=$host; [ "$jid" = t ] || not[$slot]=1
            # (with jid_in_url: node the directory is the name alone, and the domains share it)
            name=${who%@*}; [ "$jid" != t ] || comes[$name]=1; [ -n "${of[$name]:-}" ] || of[$name]=$host
            if [ -n "${comes[$name]:-}" ]; then not[$name]=''; else not[$name]=1; fi
        done < "$work/people"
        while IFS= read -r -d '' path; do
            slot=${path%%/*}
            if [ -n "${not[$slot]:-}" ]; then left=$((left + 1)); continue; fi
            link "$at/$path" "${of[$slot]:-${domains%% *}}" "$path"
        done < <(cd "$at" && find . -mindepth 3 -maxdepth 3 -type f -printf '%P\0')
        # (whose a file is, and its link, is in the two directories above it)
        size=$(cd "$at" && find . ! -type d -printf '%y%d\n' | grep -cvx 'f3' || true)
        [ "$size" = 0 ] || echo "  look: $size files in $src_name/files do not lie as an ejabberd's uploads do (owner/slot/name), and stay behind"
    else
        local own; own=$({ lines_table m < "$1/manifest.json"; echo "SELECT string_agg(key, ',') FROM m, json_each_text(m.line::json -> 'hosts') WHERE value = 'accounts'"; } | dst)
        while IFS="$sep" read -r who host jid; do [ "$jid" = t ] || { printf -v who '%b' "$who"; not[$who]=1; }; done < "$work/people"
        # (as COPY writes them, a backslash before what a line cannot hold)
        { lines_table u < "$1/uploads.jsonl"; echo "COPY (SELECT x.* FROM u, json_to_record(line::json) AS x(host text, slot text, name text, path text, size bigint, uploader text)) TO STDOUT (DELIMITER E'\x1f', NULL '');"; } | dst > "$work/uploads"
        while IFS="$sep" read -r host slot name path size who; do
            printf -v name '%b' "$name"; printf -v path '%b' "$path"; printf -v who '%b' "$who"
            # a client chose the name: it stays under its slot
            case $host$slot$name in */*) die "$src_name has a file whose name is a path: $(printf %q "$host/$slot/$name" | cut -c1-200)" ;; esac
            case /$host/$slot/$name/ in *//*|*/./*|*/../*) die "$src_name has a file whose name is a path: $(printf %q "$host/$slot/$name" | cut -c1-200)" ;; esac
            [[ $slot =~ ^[A-Za-z0-9_-]+$ && $host =~ ^[A-Za-z0-9.-]+$ ]] || die "$src_name has a file at an address that is none: $(printf %q "$host/$slot" | cut -c1-200)"
            if [ -n "${not[$who]:-}" ]; then left=$((left + 1)); continue; fi
            case ",$own," in *",${who#*@},"*) ;; *) who=nobody@${own%%,*} ;; esac      # (whose it is, is not known here)
            # it lies in files as it lay on the old host: below Prosody's data directory, or below the root.
            # (Nor may it lead out of files, by itself or by a link)
            jid=$at/${path#"${path%/*/*/*}"/}; [ -e "$jid" ] || jid=$at$path
            case $(realpath -e -- "$jid" 2>/dev/null || true) in
                "$at"/*) ;;
                '') none=$((none + 1)); continue ;;
                *) die "$src_name: a file leads out of $src_name/files: $(printf %q "$path" | cut -c1-200)" ;;
            esac
            [ -f "$jid" ] && [ "$(stat -Lc %s "$jid")" = "$size" ] || { none=$((none + 1)); continue; }
            [ -n "${of[$who]:-}" ] || of[$who]=$(digest "$who")
            link "$jid" "${who#*@}" "${of[$who]}/$slot/$name"
            printf '%s %s;\n' "$slot" "${of[$who]}" >> "$work/map/$host.map"
        done < "$work/uploads"
    fi
    echo "  files: $n come, $((bytes / 1048576)) MiB$([ $left = 0 ] || echo "; $left are of addresses that do not come from here")$([ $hollow = 0 ] || echo "; $hollow have their content in an S3 store")"
    [ "$none" = 0 ] || [ -n "$copying" ] || problem "$src_name: $none files it had are not in $src_name/files, or not whole" "files:$src_name"
    [ -n "$copying" ] || return 0
    [ "$n" = 0 ] || (cd "$work/up" && find . -type l -printf '%P\0' | tar -ch --null -T - -f -) | $MIGRATE_NODE tar -xf - -C "$to" || die "the files of $src_name did not all arrive"
    # shellcheck disable=SC2016
    size=$($MIGRATE_NODE sh -c 'cd "$1" && find . -type f -not -path "./.s3uploads/*" | wc -l' sh "$to")
    arrived=$((${arrived:-0} + n))
    [ "$size" = "$arrived" ] || die "$arrived files were to be in the upload directory, and $size are"
    for path in "$work"/map/*.map; do
        [ -f "$path" ] || continue
        mkdir -p "${maps:=$state/old-files}"; LC_ALL=C sort -u "$path" > "$maps/${path##*/}"; echo "  whose each old link is, for your proxy (docs/migrate.md, \"The files\"): $maps/${path##*/}"
    done
}

# a push registration lives as long after its last enable as the server
# says (mod_apush: stale_after): from today for those who came, or the
# phone of whoever does not open the app soon would fall silent
renew_pushes() {
    dst <<<"BEGIN;
        CREATE TEMP TABLE p ON COMMIT DROP AS SELECT username, server_host, timestamp AS was, (extract(epoch FROM now()) * 1000000)::bigint - row_number() OVER (ORDER BY timestamp DESC) AS new
            FROM (SELECT DISTINCT username, server_host, timestamp FROM public.push_session) t;
        UPDATE public.push_session s SET timestamp = p.new FROM p WHERE (s.username, s.server_host, s.timestamp) = (p.username, p.server_host, p.was);
        UPDATE public.apush_sibling s SET push_id = p.new FROM p WHERE (s.username, s.server_host, s.push_id) = (p.username, p.server_host, p.was);
        COMMIT"
}

finish() {
    local s db
    exempt "${QUOTA:-134217728}"
    renew_pushes
    ask s dst "SELECT 'migrate_' || no FROM migrate.source WHERE staged <> ''"
    for db in $s; do pg dropdb --force --if-exists "$db"; done
    dst <<<"SET client_min_messages = warning; DROP SCHEMA migrate CASCADE"
}

files() {
    local s
    for s in "${sources[@]}"; do echo "$(name_of "$s")"; files_of "$s" copy; done
}

# undo: what an import put there goes again: the containers, volumes and networks
# of the deployment, of which there were none before it. state/<domain>/importing
# has the project's name, the process and the database; nothing but what carries that name is touched. The
# choices of make env stay. Each step can be broken off and done again.
a_name() { [[ ${project:-} =~ ^[a-z0-9][a-z0-9_-]*$ ]]; }
# ours LIST...: the project's; never without a name, which an engine may take for any
ours() {
    a_name || exit 1
    "$ENGINE" "$@" --filter "label=com.docker.compose.project=$project"
}
# all_ours: a line for each of them; it fails when the engine does not answer to every question
all_ours() {
    local a b c
    a=$(ours ps -aq) && b=$(ours volume ls -q) && c=$(ours network ls -q) || return 1
    printf '%s\n' $a $b $c
}
undo() {
    [ -f "$state/importing" ] || return 0
    local i n left
    # (its second line is the process that imports: this one, one that is gone, or another that is at it)
    project=$(head -n 1 "$state/importing"); i=$(sed -n 2p "$state/importing")
    [ -z "$i" ] || [ "$i" = $$ ] || ! cat "/proc/$i/cmdline" 2>/dev/null | tr '\0' ' ' | grep -F migrate.sh >/dev/null || die "an import into $DOMAIN is going on (process $i): wait for its end, or end it"
    # (it had come to its end, and only the mark was left: nothing goes. Asked after the process, which writes this before it goes)
    [ ! -f "$state/imported" ] || { rm -f "$state/importing" "$state/unstarted"; return 0; }
    # (an empty one, of a disk that was full: the name it would have had)
    [ -n "$project" ] || project=${COMPOSE_PROJECT_NAME:-$(sed -n 's/^COMPOSE_PROJECT_NAME=//p' "$state/compose.env")}
    [ -n "$project" ] || die "state/$DOMAIN/importing and compose.env are empty: which containers are the import's cannot be told, and nothing was taken away. Look for yourself ($ENGINE ps -a, $ENGINE volume ls: their names begin with anotherim-$(tr . - <<<"$DOMAIN")), remove those, and state/$DOMAIN/importing"
    a_name || die "'$project' is no name of a compose project (small letters, digits, - and _): nothing was looked for, and nothing taken away"
    # (more than once: what was killed may have asked the engine for a container that comes only now)
    for n in 1 2 3 4 5 6; do
        left=$(all_ours) || die "$ENGINE does not answer: whether anything of the import is still there cannot be told. When it does, the same command again"
        [ -n "$left" ] && [ $n -lt 6 ] || break
        [ $n = 1 ] || sleep 3
        { for i in $(ours ps -aq); do "$ENGINE" rm -f -v "$i" || true; done
          for i in $(ours volume ls -q); do "$ENGINE" volume rm "$i" || true; done
          for i in $(ours network ls -q); do "$ENGINE" network rm "$i" || true; done; } >/dev/null 2>"$work/undo" || true
    done
    [ -z "$left" ] || plain < "$work/undo" >&2
    [ -z "$left" ] || die "these containers, volumes and networks of the import are still there: $(echo $left). Remove them; then the same command again"
    rm -rf "$state/old-files"; rm -f "$state/importing"
    echo "import: what it had put there is taken away again" >&2
}

# database_said: why the bundled PostgreSQL ended, if it did: a disk that is full is in its own log alone
# (its fatal lines, which have nobody's data in them)
database_said() {
    $compose logs --tail 200 postgres 2>/dev/null </dev/null | grep -E 'PANIC:|FATAL:|No space left' | grep -v 'starting up\|shutting down\|recovery mode\|role "root"' | tail -n 3 | plain | sed 's/^/import: the database said: /' >&2 || true
}

# import_: the steps in their order, into the deployment that make env has just
# written and nobody has started. The server runs meanwhile in a container that
# publishes no port, and all is stopped at the end.
import_() {
    # hidden_up, hidden_down: the server in a container that publishes no port (and deletes nothing past a quota)
    hidden_up() {
        c=$project-import-$RANDOM
        $compose run -d --name "$c" -e EJABBERD_MACRO_MESSAGE_QUOTA=unlimited ejabberd >"$work/err" 2>&1 </dev/null || die "the server did not start: $(tail -n 3 "$work/err")"
        MIGRATE_NODE="$ENGINE exec -i $c"
        for i in $(seq 180); do $MIGRATE_NODE ejabberdctl status >/dev/null 2>&1 </dev/null && break; sleep 1; done
        $MIGRATE_NODE ejabberdctl status >/dev/null 2>&1 </dev/null || die "the server did not start: $($ENGINE logs "$c" 2>&1 | tail -n 5)"
    }
    hidden_down() {
        $MIGRATE_NODE ejabberdctl stop >/dev/null 2>&1 </dev/null || true
        $ENGINE stop -t 60 "$c" >/dev/null 2>&1 || true; $ENGINE rm -f "$c" >/dev/null 2>&1 || true
        i=$($ENGINE ps -aq --filter "name=^$c\$") && [ -z "$i" ] || die "the server without ports does not stop, or $ENGINE does not answer: $c"
    }
    local s c i project what
    what=$(for s in "${sources[@]}"; do name_of "$s"; done | paste -sd ' ' -)
    if [ -f "$state/imported" ]; then
        [ "$(sed -n 's/^sources=//p' "$state/imported")" = "$what" ] || die "$DOMAIN has its import already, of $(sed -n 's/^sources=//p' "$state/imported"), and that is done once"
        echo "import: $what is there already"; return 0
    fi
    [ "$(sed -n 's/^SERVER=//p' "$state/compose.env")" = ejabberd ] || die "the import is into SERVER=ejabberd (docs/migrate.md)"
    [ "$(sed -n 's/^WITH_MUX=//p' "$state/compose.env")" != 1 ] || die "with WITH_MUX=yes there is no import yet: WITH_MUX=no takes the rooms along as the server's own"
    [ "$(sed -n 's/^ENABLE_CLUSTER=//p' "$state/compose.env")" != 1 ] || die "the import is into one server, not into a cluster (docs/migrate.md)"
    [ -f "$state/postgres.env" ] || die "the import is into the deployment's own PostgreSQL, not into one of yours (docs/migrate.md)"
    undo
    # (the name compose goes by: the environment's comes before the file's)
    project=${COMPOSE_PROJECT_NAME:-$(sed -n 's/^COMPOSE_PROJECT_NAME=//p' "$state/compose.env")}
    a_name || die "COMPOSE_PROJECT_NAME: '$project' is no name of a compose project (small letters, digits, - and _)"
    s=$(all_ours) || die "$ENGINE does not answer: whether there are containers of an earlier $DOMAIN cannot be told"
    [ -z "$s" ] || die "there are containers or volumes of an earlier $DOMAIN: $(echo $s). The import is into a new deployment. If nothing in them is to be kept: docs/install.md, \"Throwing a trial away\""
    trap 'i=$?; [ -n "${ended:-}" ] || { trap "" INT TERM HUP; database_said; if (undo); then echo "import: not done, and nothing of it is there. IMPORT_DRY_RUN=yes beside the same command says all that stands in the way, and changes nothing"; else echo "import: not done, and NOT ALL of it could be taken away again, as said above. The same command begins with that"; fi >&2; }; rm -rf "$work"; exit $i' EXIT
    trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP
    # (whole or not at all, and one alone: a link is not made over a file that is there)
    printf '%s\n' "$project" $$ "the PostgreSQL of this deployment" > "$state/importing.$$" && ln "$state/importing.$$" "$state/importing" 2>/dev/null && rm -f "$state/importing.$$" ||
        { rm -f "$state/importing.$$"; ended=1; die "another import into $DOMAIN has just begun, or $state cannot be written"; }
    make -C "$root" --no-print-directory -s pg-schema DOMAIN="$DOMAIN" ENGINE="$ENGINE" COMPOSE="${COMPOSE:-$ENGINE compose}" > "$work/out" 2>&1 || die "the database did not start: $(tail -n 5 "$work/out")"
    # (the database reads what the dumps say of themselves)
    for s in "${sources[@]}"; do verify "$s"; done
    # (what this deployment allows an account)
    s=$(sed -n 's/^EJABBERD_MACRO_MESSAGE_QUOTA=//p' "$state/settings.env")
    local quota=${s:-134217728}
    [[ $quota =~ ^[0-9]+$ ]] || quota=9000000000000000000
    echo "== the server's first start, for its tables; nobody can reach it"; hidden_up; hidden_down
    begin
    echo "== check"; check
    [ "$bad" = 0 ] || die "see PROBLEM above"
    checked=1
    echo "== tables"; tables
    echo "== accounts: the server runs, and nobody can reach it"; hidden_up; accounts
    echo "== report"; report
    echo "== files"
    files
    hidden_down
    QUOTA=$quota finish
    $compose down > "$work/out" 2>&1 || die "the database did not stop: $(tail -n 5 "$work/out")"
    trap '' INT TERM HUP
    printf '%s\n' "sources=$what" "at=$(date -u +%FT%TZ)" > "$state/imported.tmp"; mv "$state/imported.tmp" "$state/imported"
    ended=1
    rm -f "$state/importing" "$state/unstarted"      # (there is data now: what is fixed is fixed)
    echo "import: done"
}

case $command in
    dry-run)
        for s in "${sources[@]}"; do verify "$s"; done
        begin
        sizes=1; check; draft
        [ "$bad" = 0 ] && echo "dry run: nothing stands in the way. Nothing was changed" || echo "dry run: see PROBLEM above. Nothing was changed"
        exit "$bad" ;;
    import)
        [ -n "${DOMAIN:-}" ] || die "make setup DOMAIN=... IP=... IMPORT=\"DIRECTORY...\" (docs/migrate.md)"
        import_ ;;
    undo) undo ;;
    names)
        for s in "${sources[@]}"; do kind_of "$s" >/dev/null; done
        room_words ;;
    finish) finish; echo "finish: done" ;;
    check|tables|accounts|report|files)
        for s in "${sources[@]}"; do verify "$s"; done
        begin
        bad=0; "$command"
        [ "$bad" = 0 ] || die "see PROBLEM above" ;;
esac
