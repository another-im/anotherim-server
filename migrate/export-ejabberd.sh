#!/bin/sh
# The dump of an ejabberd (21.12 or later) for the migration (docs/migrate.md),
# run on its host as root, this directory copied there:
#
#   export-ejabberd.sh inspect [DOMAIN...]   what there is and what cannot come along; copies nothing
#   export-ejabberd.sh DIR [DOMAIN...]       the dump, in DIR; no DOMAIN: all of them
#
# It asks ejabberd's own ejabberdctl for the configuration (dump_config) and
# for a copy of Mnesia's tables (backup), and pg_dump for the database, where
# the configuration names one. Nothing of the server is changed; it goes on
# meanwhile. For the last dump the server is stopped and the command is given
# once more on the same DIR: then a copy of Mnesia's files is taken in the
# backup's place. DIR holds password hashes, or passwords, and every message.
#
#   CONTAINER=name   ejabberd runs in this container (ENGINE=docker or podman)
#   PG_DUMP=command  pg_dump, when it is not here or not of the database's version, such as
#                    "docker exec -i -e PGPASSWORD postgres pg_dump"; the address, the user and
#                    the password are the configuration's
#   PG_HOST=name     the database's address, where it has another name for pg_dump
#   SPOOL=directory  Mnesia's files, when they are not found (stopped server)
set -eu
usage() { sed -n '2,21s/^# \{0,1\}//p' "$0"; exit 2; }
die() { echo "export-ejabberd: $*" >&2; exit 1; }
[ $# -ge 1 ] || usage
case $1 in -*|'') usage ;; esac
to=$1; shift
here=$(cd "$(dirname "$0")" && pwd)
umask 077
tab=$(printf '\t')
work=$(mktemp -d)
there=
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
user=${EJABBERD_USER:-ejabberd}
on() { if [ -n "${CONTAINER:-}" ]; then "$ENGINE" exec -i "$CONTAINER" "$@" < /dev/null; else "$@" < /dev/null; fi; }
# (only what mktemp made here)
clean() {
    [ -z "$there" ] || on rm -rf -- "${there:?}"
    there=
    rm -rf -- "${work:?}"
}
trap clean EXIT
trap 'exit 130' INT; trap 'exit 143' TERM

# ---- the configuration
# (ProcessOne's container runs as ejabberd itself, whose passwd entry may be missing)
home=$(on getent passwd "$user" 2>/dev/null | cut -d: -f6 || true)
[ -n "$home" ] || [ -z "${CONTAINER:-}" ] || home=$(on sh -c 'echo "$HOME"' 2>/dev/null || true)
[ -n "$home" ] || [ -n "${CONTAINER:-}" ] || die "no user $user here: EJABBERD_USER=name, or CONTAINER=name"
if on ejabberdctl status > "$work/status" 2>&1; then
    # (in ejabberd's home: its /tmp may be its own, and nobody else can enter this)
    there=$(on mktemp -d "$home/migrate.XXXXXX")
    [ "$(on id -u)" != 0 ] || on chown "$user" "$there"
    on ejabberdctl dump_config "$there/config.yml" >/dev/null || die "ejabberdctl dump_config failed"
    on cat "$there/config.yml" | awk -f "$here/ejabberd-config.awk" > "$work/found"
    version=$(sed -n 's/^ejabberd \([^ ]*\) is running.*/\1/p' "$work/status")
    # (how many rows each table has here, in the server that runs: the import compares what it reads with
    # that, of this dump and of the last one, whose server is stopped. What is in memory alone is not kept)
    [ "$to" = inspect ] || for t in $(on ejabberdctl mnesia_info 2>/dev/null | tr -d ' \n' | sed -n 's/.*{local_tables,\[\([^]]*\)\]}.*/\1/p' | tr ',' '\n' | grep -x '[a-z0-9_]*'); do
        on ejabberdctl mnesia_table_info "$t" 2>/dev/null | tr -d ' \n' | sed -n '/{storage_type,ram_copies}/d; s/.*{size,\([0-9]*\)}.*/count\t-\t'"$t"'\t\1/p'
        echo
    done | grep . >> "$work/found" || true
    on find "$home" -maxdepth 4 -name schema.DAT 2>/dev/null | sed 's|/schema.DAT$||' | sort -u > "$work/spool" || true
else
    [ "$to" != inspect ] || die "ejabberd does not answer (ejabberdctl status). It has to run for this"
    # (no answer is not yet a stop: its VM may be starting, or have another cookie)
    if on sh -c 'for p in /proc/[0-9]*/comm; do read -r c < "$p" 2>/dev/null && [ "$c" = beam.smp ] && { [ -n "$2" ] || [ "$(stat -c %U "${p%/comm}")" = "$1" ]; } && tr "\0" " " < "${p%/comm}/cmdline" 2>/dev/null | grep -q ejabberd && exit 0; done; exit 1' sh "$user" "${CONTAINER:-}" 2>/dev/null; then
        die "ejabberd runs and does not answer (ejabberdctl status: $(head -1 "$work/status")). Let it start, or stop it whole"
    fi
    [ -f "$to/found" ] || die "ejabberd does not answer (ejabberdctl status). It has to run for the first dump; only the last one is made of a stopped server, in the first one's directory"
    # (without the passwords, which were not kept)
    cp "$to/found" "$to/spool" "$work/"
    version=$(cat "$to/version")
fi
[ -z "${SPOOL:-}" ] || echo "$SPOOL" > "$work/spool"

# (the localhost a package's configuration comes with is nobody's domain)
if [ $# = 0 ] && [ -n "$there" ] && awk -F "$tab" '$1 == "host" { n++; if ($2 == "localhost") l = 1 } END { exit !(l && n > 1) }' "$work/found" &&
        [ -z "$(on ejabberdctl registered_users localhost 2>/dev/null)" ]; then
    echo "localhost has no account and is left out (name the domains to take it)"
    set -- $(awk -F "$tab" '$1 == "host" && $2 != "localhost" { print $2 }' "$work/found")
fi
# only these domains
for h in "$@"; do
    awk -F "$tab" -v h="$h" '$1 == "host" && $2 == h { found = 1 } END { exit !found }' "$work/found" ||
        die "$h is not one of its domains:$(awk -F "$tab" '$1 == "host" { printf " %s", $2 }' "$work/found")"
done
if [ $# -gt 0 ]; then
    printf '%s\n' "$@" > "$work/only"
    awk -F "$tab" 'NR == FNR { h[$1] = 1; next } $2 in h || $2 == "-"' "$work/only" "$work/found" > "$work/f"
    mv "$work/f" "$work/found"
fi
# of KIND: the names of its lines (and sql's values), each once
of() { awk -F "$tab" -v k="$1" '$1 == k { print $3 (k == "sql" ? "\t" $4 : "") }' "$work/found" | sort -u; }
domains=$(awk -F "$tab" '$1 == "host" { print $2 }' "$work/found" | paste -sd, -)
[ -n "$domains" ] || die "the configuration names no domain"

# ---- what it cannot take
{
    awk -F "$tab" '$1 == "auth" && $3 != "mnesia" && $3 != "sql" && $3 != "anonymous" {
        print "the accounts of " $2 " are not kept by ejabberd itself (auth_method " $3 "): their passwords cannot be brought along" }' "$work/found"
    if awk -F "$tab" '$1 == "auth" && $3 == "sql" || $1 == "store" && $4 == "sql" { found = 1 } END { exit !found }' "$work/found"; then
        type=$(of sql | sed -n "s/^sql_type$tab//p")
        case $type in
            pgsql) ;;
            sqlite) echo "part of the data is in SQLite; only Mnesia and PostgreSQL can be read" ;;
            *) echo "part of the data is in a database of the type ${type:-odbc}; only Mnesia and PostgreSQL can be read" ;;
        esac
        for k in sql_server sql_port sql_database; do
            [ "$(of sql | grep -c "^$k$tab")" -le 1 ] || { echo "its domains use different databases: make a dump of each by itself (export-ejabberd.sh DIR DOMAIN)"; break; }
        done
    fi
    awk -F "$tab" '$1 == "auth" && ($3 == "mnesia" || $3 == "sql") { print "accounts\t" $3 } $1 == "store" { print $3 "\t" $4 }' "$work/found" |
        awk -F "$tab" '($1 in w) && w[$1] != $2 { print $1 " are kept in " w[$1] " for one domain and in " $2 " for another: make a dump of each by itself (export-ejabberd.sh DIR DOMAIN)" } { w[$1] = $2 }'
} | sort -u > "$work/refused"

# ---- what there is
if [ "$to" = inspect ]; then
    echo "ejabberd $version"
    for h in $(echo "$domains" | tr , ' '); do
        echo "domain $h: $(on ejabberdctl registered_users "$h" 2>/dev/null | grep -c . || true) accounts"
        awk -F "$tab" -v h="$h" '$2 != h { next }
            $1 == "service" { print "  address " $4 " (" $3 ")" }
            $1 == "uploads" && $3 == "docroot" { print "  files its users sent: " $4 " (you copy them: docs/migrate.md, Files)" }' "$work/found"
    done
    for w in mnesia sql; do
        awk -F "$tab" -v w=$w '$1 == "auth" && $3 == w { print "accounts" } $1 == "store" && $4 == w { sub(/^mod_/, "", $3); print $3 }' "$work/found" | sort -u | paste -sd ' ' - |
            sed "/^\$/d; s/^/in $(echo $w | sed 's/mnesia/Mnesia/; s/sql/the database/'): /"
    done
    ! of sql | grep -q "^sql_server$tab" || of sql | awk -F "$tab" '{ v[$1] = $2 } END { print "the database: " v["sql_type"] ", " v["sql_database"] " at " v["sql_server"] }'
    while read -r d; do on du -sk "$d" 2>/dev/null | awk '{ print "Mnesia on the disk: " int($1 / 1024) + 1 " MiB (the dump needs as much there for a moment)" }'; done < "$work/spool"
    awk -F "$tab" '$1 == "blocked" { print "not moved: " $3 " addresses the configuration itself keeps out (acl: blocked). THESE ACCOUNTS ARE OPEN after the move: ban them (ejabberdctl ban_account)" }' "$work/found"
    awk -F "$tab" '$1 == "component" { print "not moved, it runs beside ejabberd: the component " $3 }
        $1 == "store" && $3 ~ /^mod_(mix|mix_pam|mqtt)$/ { print "not moved: what " $3 " keeps"; next }
        $1 == "store" && $4 != "mnesia" && $4 != "sql" { print "not moved: what " $3 " keeps in " $4 }' "$work/found" | sort -u
    echo "not moved: sessions, OAuth tokens"
fi
if [ -s "$work/refused" ]; then
    sed 's/^/NOT POSSIBLE: /' "$work/refused" >&2
    die "nothing was copied"
fi
[ "$to" != inspect ] || { echo "it can be moved"; exit 0; }

# ---- the dump: each file takes its place when it is whole, and what is not
# in SHA256SUMS is not of it (one of an earlier dump, say)
mkdir -p "$to"
chmod 700 "$to"
dir=$(cd "$to" && pwd)
: > "$dir/SHA256SUMS"
made='domain version found spool'
if [ -n "$there" ]; then
    echo "Mnesia's tables"
    on ejabberdctl backup "$there/mnesia.backup" >/dev/null || die "ejabberdctl backup failed"
    on cat "$there/mnesia.backup" > "$dir/part"
    [ "$(on stat -c %s "$there/mnesia.backup")" = "$(stat -c %s "$dir/part")" ] || die "the backup did not come over whole"
    mv "$dir/part" "$dir/mnesia.backup"
    made="$made mnesia.backup"
else
    [ "$(grep -c . "$work/spool")" = 1 ] || die "where are Mnesia's files? SPOOL=directory (schema.DAT is in it)"
    d=$(cat "$work/spool")
    echo "Mnesia's files, of the stopped server"
    files() { [ -n "${CONTAINER:-}" ] || ls -ln --time-style=full-iso "$d"; }
    before=$(files)
    [ -z "${CONTAINER:-}" ] || [ "$("$ENGINE" inspect -f '{{.State.Running}}' "$CONTAINER")" = false ] || die "the container $CONTAINER runs, and ejabberd in it does not answer: stop the container"
    n=0; [ -z "${CONTAINER:-}" ] || n=$("$ENGINE" inspect -f '{{.State.ExitCode}}' "$CONTAINER")
    [ "$n" = 0 ] || echo "LOOK: ejabberd in $CONTAINER did not end in order (exit code $n): \"$(basename "$ENGINE") stop\" does that to some images, \"$(basename "$ENGINE") exec $CONTAINER ejabberdctl stop\" does not. The dump is made, and the import looks at each table. Do NOT start this ejabberd again before you have a copy of $d: an older Erlang can lose most of its tables while it repairs them (docs/migrate-details.md)" >&2
    if [ -n "${CONTAINER:-}" ]; then "$ENGINE" cp "$CONTAINER:$d/." - > "$dir/part"
    else
        [ -f "$d/schema.DAT" ] || die "no schema.DAT in $d"
        tar -cf "$dir/part" -C "$d" --exclude='./queue' --exclude='*.cache' .
    fi
    [ "$(files)" = "$before" ] || die "Mnesia's files changed while they were copied: something still writes there. Stop it, and once more"
    mv "$dir/part" "$dir/mnesia.tar"
    made="$made mnesia.tar"
fi
if awk -F "$tab" '$1 == "auth" && $3 == "sql" || $1 == "store" && $4 == "sql" { found = 1 } END { exit !found }' "$work/found"; then
    echo "the database"
    set --
    while IFS="$tab" read -r k v; do
        case $k in
            sql_server) set -- "$@" -h "${PG_HOST:-$v}" ;;
            sql_port) set -- "$@" -p "$v" ;;
            sql_username) set -- "$@" -U "$v" ;;
            sql_password) PGPASSWORD=${PGPASSWORD:-$v}; export PGPASSWORD ;;
            sql_database) base=$v ;;
        esac
    done <<EOF
$(of sql)
EOF
    # (the rows of each table, counted in the very moment the dump is of: a session holds that snapshot, and
    # pg_dump takes it. The server may go on; the import compares what it reads with these numbers)
    grep -v "^rows$tab" "$work/found" > "$work/f" || true; mv "$work/f" "$work/found"
    psql=$(printf %s "${PG_DUMP:-pg_dump}" | sed 's/pg_dump$/psql/') snapshot=
    mkfifo "$work/hold"
    $psql -qAtX -F "$tab" -v ON_ERROR_STOP=1 "$@" "${base:-ejabberd}" < "$work/hold" > "$work/rows" 2> "$work/rows.err" &
    session=$!
    trap '' PIPE
    exec 3> "$work/hold"
    cat >&3 2>/dev/null <<'SQL' || true
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SELECT 'snapshot', pg_export_snapshot();
SELECT 'many', count(*) FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r', 'p') AND NOT relispartition AND relname ~ '^[a-z0-9_]+$' HAVING count(*) > 1000;
SELECT format('SELECT ''rows'', ''-'', %L, count(*) FROM public.%I', relname, relname) FROM pg_class
    WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r', 'p') AND NOT relispartition AND relname ~ '^[a-z0-9_]+$' ORDER BY relname LIMIT 1000 \gexec
\echo counted
SQL
    while kill -0 "$session" 2>/dev/null; do
        snapshot=$(sed -n "s/^snapshot$tab\([0-9A-F-]*\)$/\1/p" "$work/rows"); [ -z "$snapshot" ] || break
        sleep 0.2
    done
    ${PG_DUMP:-pg_dump} -Fc -Z1 --no-owner --no-acl ${snapshot:+"--snapshot=$snapshot"} "$@" "${base:-ejabberd}" < /dev/null 3>&- > "$dir/part" ||
        die "pg_dump failed. PG_DUMP and PG_HOST: see the top of this script; the password of a stopped server's database: PGPASSWORD=..."
    while kill -0 "$session" 2>/dev/null && ! grep -qx counted "$work/rows"; do sleep 0.2; done
    if [ -n "$snapshot" ] && grep -qx counted "$work/rows"; then
        grep "^rows$tab" "$work/rows" >> "$work/found" || true
        ! grep -q "^many$tab" "$work/rows" || echo "LOOK: the database has $(sed -n "s/^many$tab//p" "$work/rows") tables, more than an ejabberd's alone: the first 1000 by name are counted, and the import names those of ejabberd's that are not" >&2
    else echo "LOOK: the rows of the database could not be counted ($(head -n 1 "$work/rows.err")): the import will have nothing to compare the dump with" >&2; fi
    exec 3>&-
    wait "$session" 2>/dev/null || true
    mv "$dir/part" "$dir/ejabberd.dump"
    made="$made ejabberd.dump"
fi
echo "$domains" > "$dir/domain"
echo "$version" > "$dir/version"
awk -F "$tab" '!($1 == "sql" && $3 == "sql_password")' "$work/found" > "$dir/found"
cp "$work/spool" "$dir/spool"
# shellcheck disable=SC2086
(cd "$dir" && sha256sum $made > "$work/sums")
cp "$work/sums" "$dir/SHA256SUMS"
echo "done: $dir ($(cd "$dir" && du -ch $made | tail -n 1 | cut -f1))"
# (one command for all of them: with --delete the second would take away what the first brought)
q() { printf "'%s' " "$(printf %s "$1" | sed "s/'/'\\\\''/g")"; }
files=$(awk -F "$tab" '$1 == "uploads" && $3 == "docroot" { print $4 }' "$dir/found" | sort -u | while read -r d; do q "$(printf %s "$d" | sed "s|@HOME@|$home|")/"; done)
[ -z "$files" ] || echo "the files people sent, beside it${CONTAINER:+, out of the container $CONTAINER}: rsync -a --delete $files$(q "$dir/files/")"
