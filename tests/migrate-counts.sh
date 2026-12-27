#!/usr/bin/env bash
# What an old server on PostgreSQL, and a Prosody on its files, SQLite or
# PostgreSQL, has by its own count, beside what its dump has (docs/migrate.md):
# no alarm for a whole dump, of a server that is written to meanwhile too; and
# with something taken out of any kind the import stops, with both numbers.
# (An ejabberd on Mnesia: migrate-mnesia.sh.)
#
#   tests/migrate-counts.sh [IMAGE]      `make test-migrate-counts`
#   KINDS="ejabberd files sqlite sql"    the old servers looked at
#   PROSODY_IMAGE=docker.io/prosodyim/prosody:13.0
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
export IMAGE=${1:-${IMAGE:-localhost/anotherim-server:latest}} ENGINE
KINDS=${KINDS:-ejabberd files sqlite sql}
PROSODY_IMAGE=${PROSODY_IMAGE:-docker.io/prosodyim/prosody:13.0}
EJABBERD_IMAGE=${EJABBERD_IMAGE:-ghcr.io/processone/ejabberd:26.12}
NAME=${NAME:-migrate-counts-$$}
PG_IMAGE=$(sed -n 's/^POSTGRES_IMAGE ?= //p' "$root/Makefile")
W=$(mktemp -d "$root/.migrate-counts-XXXXXX"); chmod 755 "$W"
on_exit '"$ENGINE" rm -fv -t 0 -v "$NAME-src" "$NAME-ej" >/dev/null 2>&1 || true; "$ENGINE" rm -f -t 0 -v "$NAME-pg" "$NAME" >/dev/null 2>&1 || true; "$ENGINE" unshare rm -rf -- "$W" 2>/dev/null || rm -rf -- "$W"'
D=red.example
# the target's database, and the old servers'
for n in "$NAME" "$NAME-pg"; do
    "$ENGINE" run -d --name "$n" --network none --shm-size 256m --tmpfs /var/lib/postgresql/data -e POSTGRES_USER=postgres -e POSTGRES_PASSWORD=rig "$PG_IMAGE" >/dev/null
done
for db in "$NAME" "$NAME-pg"; do wait_for 60 eval '"$ENGINE" exec "$db" psql -qAtX -h 127.0.0.1 -U postgres -c "SELECT 1" >/dev/null 2>&1' || { echo "no PostgreSQL"; exit 1; }; done
q() { "$ENGINE" exec -i "$NAME" psql -qAtX -U postgres -v ON_ERROR_STOP=1 "$@"; }
old() { "$ENGINE" exec -i "$NAME-pg" psql -qAtX -U postgres -v ON_ERROR_STOP=1 "$@"; }
export MIGRATE_PG="$ENGINE exec -i $NAME env PGUSER=postgres PGDATABASE=postgres" MIGRATE_NODE=false ERLANG_COOKIE=cookie
"$ENGINE" run --rm --network none --entrypoint sh "$IMAGE" -c "cat \$(find / -name pg.new.sql -path '*sql*' 2>/dev/null | head -1)" > "$W/new.sql"
q < "$root/ejabberd/sql/archive-partitioned.sql" >/dev/null
"$ENGINE" exec -i "$NAME" psql -qAtX -U postgres < "$W/new.sql" >/dev/null 2>&1 || true
q < "$root/ejabberd/sql/modules.sql" >/dev/null 2>&1
q -c "CREATE TABLE IF NOT EXISTS tombstones (username text NOT NULL, server_host text NOT NULL DEFAULT '', deleted_at bigint NOT NULL); CREATE UNIQUE INDEX IF NOT EXISTS i_t ON tombstones (server_host, username)" 2>/dev/null
# look DIR: what the import says of the dump
look() { mkdir -p "$1/files"; q -c "SET client_min_messages = error" -c "DROP DATABASE IF EXISTS migrate_1 WITH (FORCE)" -c "DROP SCHEMA IF EXISTS migrate CASCADE"
    env IMPORT="$1" timeout 900 "$root/migrate/migrate.sh" check > "$W/out" 2>&1 || true; }
sums() { (cd "$1" && find . -path ./files -prune -o -type f ! -name 'SHA256SUMS*' ! -name state.json -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS); }
fewer() { grep -o "fewer:[^ \"]*" "$W/out" | sort -u | xargs; }

# ---- an ejabberd on PostgreSQL
ejabberd() {
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj "/CN=$D" -keyout "$W/k.pem" -out "$W/c.pem" 2>/dev/null
    mkdir -p "$W/certs"; cat "$W/c.pem" "$W/k.pem" > "$W/certs/server.pem"; chmod -R a+rX "$W/certs"
    sed "s/@DOMAINS@/\"$D\"/; s/@SQL@/127.0.0.1/; s/@DATABASE@/ejabberd/; s/@DB@/sql/; s/@ARCHIVE@/sql/; s/@PASSWORDS@/scram/; s/@MULTIHOST@/true/" "$here/migrate/ejabberd.yml" > "$W/ejabberd.yml"; chmod a+r "$W/ejabberd.yml"
    old -c "CREATE DATABASE ejabberd" >/dev/null
    "$ENGINE" run -d --name "$NAME-ej" --network "container:$NAME-pg" -v "$W/ejabberd.yml:/opt/ejabberd/conf/ejabberd.yml:ro,z" -v "$W/certs:/certs:ro,z" "$EJABBERD_IMAGE" >/dev/null
    c() { "$ENGINE" exec "$NAME-ej" ejabberdctl "$@" >/dev/null; }
    wait_for 60 "$ENGINE" exec "$NAME-ej" sh -c '[ -s "$HOME/.erlang.cookie" ]'; wait_for 60 eval 'c status 2>/dev/null'
    for u in ann bob idle; do c register $u $D pw; done
    c add_rosteritem ann $D bob $D Bob '' both; c set_vcard bob $D FN Bob; c create_room open conference.$D; c change_room_option open conference.$D persistent true
    c private_set ann $D "<storage xmlns='storage:bookmarks'/>"; c send_message chat ann@$D bob@$D '' waiting
    old -d ejabberd -c "INSERT INTO archive (username, server_host, timestamp, peer, bare_peer, xml, txt, kind, nick, origin_id) SELECT 'idle', '$D', 1690000000000000 + i, 'ann@$D', 'ann@$D', '<message xmlns=''jabber:client''><body>' || i || '</body></message>', i, 'chat', '', '' FROM generate_series(1, 200000) i;
        CREATE TABLE beside (a int); INSERT INTO beside VALUES (1)" >/dev/null
    export CONTAINER="$NAME-ej" PG_HOST=127.0.0.1 PG_DUMP="$ENGINE exec -i -e PGPASSWORD $NAME-pg pg_dump"
    echo "--- ejabberd on PostgreSQL, and people write"
    ( while [ ! -e "$W/enough" ]; do old -d ejabberd -c "INSERT INTO archive (username, server_host, timestamp, peer, bare_peer, xml, txt, kind, nick, origin_id) SELECT 'ann', '$D', (extract(epoch FROM clock_timestamp()) * 1000000)::bigint + i, 'x', 'x', '<message xmlns=''jabber:client''/>', '', 'chat', '', '' FROM generate_series(1, 50) i;
        DELETE FROM archive WHERE ctid = ANY (ARRAY(SELECT ctid FROM archive WHERE username = 'idle' LIMIT 70))" >/dev/null; echo x >> "$W/wrote"; done ) & writer=$!
    wait_for 30 [ -s "$W/wrote" ]
    "$root/migrate/export-ejabberd.sh" "$W/ej" > "$W/said" 2>&1 || cat "$W/said"
    touch "$W/enough"; wait $writer || true
    echo "      $(grep -c . "$W/wrote") times written meanwhile; $(grep "^rows" "$W/ej/found" | awk -F '\t' '$4 != 0 { printf "%s %s  ", $3, $4 }')"
    look "$W/ej"
    check "each table is counted, and nothing is missing in a dump of a server that is written to" eval 'grep -q "^rows	-	archive	[1-9]" "$W/ej/found" && [ -z "$(fewer)" ] && grep -q "^  archive " "$W/out" && ! grep -q "does not say how many rows\|says nothing of" "$W/out"'
    mkdir "$W/bad"; cp -r "$W/ej/." "$W/bad/"
    old -c "CREATE DATABASE bad" >/dev/null; "$ENGINE" exec -i "$NAME-pg" pg_restore -U postgres --no-owner -d bad < "$W/ej/ejabberd.dump"
    want=
    for t in archive muc_room private_storage rosterusers spool users vcard; do
        n=$(old -d bad -c "SELECT count(*) FROM $t"); [ "$n" != 0 ] || { echo "the rig has nothing in $t"; fail=1; }
        old -d bad -c "DELETE FROM $t WHERE ctid = (SELECT ctid FROM $t LIMIT 1)"; want+="$t:$n:$((n - 1)) "
    done
    "$ENGINE" exec "$NAME-pg" pg_dump -U postgres -Fc --no-owner --no-acl bad > "$W/bad/ejabberd.dump"; (cd "$W/bad" && sha256sum $(awk '{ print $2 }' "$W/ej/SHA256SUMS") > SHA256SUMS)
    look "$W/bad"
    for t in $want; do IFS=: read -r t n less <<<"$t"
        check "one row taken out of $t: both numbers" grep -q "PROBLEM: bad: the old server had $n rows in $t when they were counted, and in this dump there are $less" "$W/out"; done
    check "and nothing else is" [ "$(fewer | wc -w)" = "$(wc -w <<<"$want")" ]
    # (what no export writes; more of it, and harmful: migrate-hostile.sh)
    esums() { (cd "$W/odd" && sha256sum $(awk '{ print $2 }' "$W/ej/SHA256SUMS") > SHA256SUMS); }
    for l in 'rows\t-\tspool\t-1' 'rows\t-\tspool\tmany' 'rows\t-\tspool' 'rows\t-\tspool\t1\nrows\t-\tspool\t1'; do
        rm -rf "$W/odd"; cp -r "$W/ej" "$W/odd"; sed -i '/^rows	-	spool	/d' "$W/odd/found"; printf "$l\n" >> "$W/odd/found"; esums; look "$W/odd"
        check "a count that is none is refused: $l" grep -q "its counts of the old server are none an export writes" "$W/out"
    done
    rm -rf "$W/odd"; cp -r "$W/ej" "$W/odd"; sed -i '/^rows	-	spool	/d' "$W/odd/found"; esums; look "$W/odd"
    check "one that is missing is said" eval 'grep -q "own count says nothing of these tables.*: spool (1)" "$W/out" && [ -z "$(fewer)" ]'
    old -d ejabberd -c "DO \$\$ BEGIN FOR i IN 1..1200 LOOP EXECUTE format('CREATE TABLE another_%s (a int)', i); END LOOP; END \$\$" >/dev/null
    "$root/migrate/export-ejabberd.sh" "$W/shared" > "$W/said" 2>&1 || cat "$W/said"; look "$W/shared"
    check "a database shared with 1200 tables of another program: said, and it goes in" eval 'grep -q "^LOOK: the database has 12[0-9]* tables" "$W/said" && ! grep -q "are none an export writes" "$W/out" && grep -q "own count says nothing of these tables.*users (3)" "$W/out" && [ -z "$(fewer)" ]'
    old -d ejabberd -c "DO \$\$ BEGIN FOR i IN 1..1200 LOOP EXECUTE format('DROP TABLE another_%s', i); END LOOP; END \$\$" >/dev/null
    sed -i '/^rows/d' "$W/ej/found"; (cd "$W/ej" && sha256sum $(awk '{ print $2 }' SHA256SUMS) > s && mv s SHA256SUMS); look "$W/ej"
    check "a dump of an older export says that nothing was compared" grep -q "does not say how many rows the old server had" "$W/out"
    printf '#!/bin/sh\nexec %s exec -i -e PGPASSWORD %s pg_dump "$@"\n' "$ENGINE" "$NAME-pg" > "$W/pg_dump"; chmod +x "$W/pg_dump"
    PG_DUMP="$W/pg_dump" "$root/migrate/export-ejabberd.sh" "$W/ej" > "$W/said" 2>&1 || cat "$W/said"
    check "without psql there is a dump, and a word that it is not counted" eval 'grep -q "^LOOK: the rows of the database could not be counted" "$W/said" && grep -q "^done: " "$W/said" && ! grep -q "^rows" "$W/ej/found"'
}

# ---- a Prosody, with its storage of KIND
prosody() {
    local kind=$1 how=()
    case $kind in sql) how=(-e SQL_HOST=127.0.0.1); old -c "CREATE DATABASE prosody" >/dev/null ;; sqlite) how=(-e SQLITE=1) ;; esac
    "$ENGINE" rm -fv -t 0 -v "$NAME-src" >/dev/null 2>&1 || true
    rm -rf "$W/m"; cp -r "$root/migrate" "$W/m"; chmod -R a+rX "$W/m"
    "$ENGINE" run -d --name "$NAME-src" --network "container:$NAME-pg" -e DOMAINS="$D" ${how[@]+"${how[@]}"} -v "$here/migrate:/rig:ro,z" -v "$W/m:/migrate:ro,z" -u root --entrypoint sh "$PROSODY_IMAGE" -c '
        mkdir -p /etc/prosody/modules /etc/prosody/conf.d; cp /rig/prosody.cfg.lua /etc/prosody/; cp /rig/prosody-hosts.cfg.lua /etc/prosody/conf.d/hosts.cfg.lua; cp /rig/mod_migrate_fill.lua /etc/prosody/modules/
        printf "Include \"/etc/prosody/prosody.cfg.lua\"\nVirtualHost \"*\" { plugin_paths = {\"/etc/prosody/modules\"} }\n" > /etc/prosody/fill.cfg.lua
        : > /etc/prosody/server.pem; chown -R prosody: /etc/prosody /var/lib/prosody; touch /ready; exec sleep infinity' >/dev/null
    b() { "$ENGINE" exec -i "$NAME-src" "$@"; }
    wait_for 30 b test -e /ready
    b prosodyctl --config /etc/prosody/fill.cfg.lua mod_migrate_fill "$D" 60 > "$W/said" 2>&1 || { cat "$W/said"; fail=1; return 0; }
    # out NAME: a dump into $W/NAME
    out() { b rm -rf "/var/lib/prosody/$1"; b /migrate/export-prosody.sh "/var/lib/prosody/$1" > "$W/said" 2>&1 || { grep -v "^\s" "$W/said" | tail -n 8; echo "FAIL  the export ended"; exit 1; }
        rm -rf "${W:?}/$1"; "$ENGINE" cp "$NAME-src:/var/lib/prosody/$1" "$W/$1" >/dev/null; chmod -R u+rwX "$W/$1"; }
    echo "--- a Prosody on $kind"
    out whole; look "$W/whole"
    own=$(python3 -I -c 'import json, sys
m = json.load(open(sys.argv[1])); print(*("%s:%d/%d" % (s.replace(" ", "_"), o["read"], o["had"]) for h, x in sorted(m["own"].items()) if not h.startswith("quiet") for s, o in sorted(x.items()) if o["had"])); print(len(m["uncounted"]))' "$W/whole/manifest.json")
    echo "      ${own%$'\n'*}"
    check "$kind: whole, everything is counted, and nothing is missing" eval '[ "${own##*$'"'\n'"'}" = 0 ] && [ -z "$(fewer)" ] && ! grep -q "nobody could count\|says nothing of\|does not say how much\|^LOOK" "$W/out" "$W/said" && [ "$(wc -w <<<"$own")" -gt 14 ]'
    # (what no export writes; more of it, and harmful: migrate-hostile.sh)
    if [ "$kind" = files ]; then
        for c in 'o["archive"]["had"] = -1' 'o["archive"]["had"] = "many"' 'del o["archive"]["read"]' 'o["it is; not"] = o["archive"]' 'm["own"]["other.example"] = o' 'm["own"] = []'; do
            rm -rf "$W/odd"; cp -r "$W/whole" "$W/odd"
            python3 -I -c 'import json, sys
m = json.load(open(sys.argv[1])); o = m["own"]["red.example"]; exec(sys.argv[2]); open(sys.argv[1], "w").write(json.dumps(m) + "\n")' "$W/odd/manifest.json" "$c"
            sums "$W/odd"; look "$W/odd"; check "$kind: a count that is none is refused: $c" grep -q "its counts of the old server are none an export writes" "$W/out"
        done
        rm -rf "$W/odd"; cp -r "$W/whole" "$W/odd"; python3 -I -c 'import json, sys
m = json.load(open(sys.argv[1])); m["own"]["red.example"] = {"s%d" % i: {"had": 1, "read": 1} for i in range(200000)}; open(sys.argv[1], "w").write(json.dumps(m) + "\n")' "$W/odd/manifest.json"; sums "$W/odd"
        began=$SECONDS; look "$W/odd"; began=$((SECONDS - began))
        check "$kind: 200,000 of them are refused, and soon ($began s)" eval 'grep -q "its counts of the old server are none an export writes" "$W/out" && [ $began -lt 60 ]'
        rm -rf "$W/odd"; cp -r "$W/whole" "$W/odd"; python3 -I -c 'import json, sys
m = json.load(open(sys.argv[1])); del m["own"]["red.example"]["archive"]; open(sys.argv[1], "w").write(json.dumps(m) + "\n")' "$W/odd/manifest.json"; sums "$W/odd"; look "$W/odd"
        check "$kind: one that is missing is said" eval 'grep -q "own count says nothing of these.*: red.example messages (70)$" "$W/out" && [ -z "$(fewer)" ]'
    fi
    # a reading that passes over the second entry of every archive and list, and the storage says nothing of it
    python3 -I - "$W/m/mod_migrate_export.lua" "$root/migrate/mod_migrate_export.lua" <<'P'
import sys
s = open(sys.argv[2]).read(); a = "-- the same of a whole archive that is no message archive"; assert s.count(a) == 1
open(sys.argv[1], "w").write(s.replace(a, """local whole = messages;
messages = function (...)
	local it, n = whole(...), 0;
	return function ()
		n = n + 1;
		local k, a, b, c = it();
		if n == 2 and k then return it(); end
		return k, a, b, c;
	end;
end
total_of = function () return nil; end
""" + a))
P
    out short; look "$W/short"; echo "      $(fewer)"
    check "$kind: entries passed over in archives and lists: every one is seen" eval '(for s in archive offline muc_log pep_items; do grep -q "fewer:[a-z.]*$D:$s\b" "$W/out" || exit 1; done) && grep -q "PROBLEM: short: the storage of the old server has [0-9]* in archive ($D), and [0-9]* of them came" "$W/out"'
    check "$kind: and the export had said so" grep -q "^LOOK: the storage of $D has .* in archive, and .* of them were read" "$W/said"
    # a storage that says of ann there is nothing, and does not name idle
    python3 -I - "$W/m/mod_migrate_export.lua" "$root/migrate/mod_migrate_export.lua" <<'P'
import sys
s = open(sys.argv[2]).read()
for a, b in (("pcall(store.get, store, user)", "pcall(function () if user == 'ann' and kind ~= 'accounts' then return nil; end return store:get(user); end)"),
             ("for user in stores.accounts:users() do users", "for user in stores.accounts:users() do if user ~= 'idle' then users"),
             ("if there then there[user] = nil; end end", "if there then there[user] = nil; end end end")):
    assert s.count(a) == 1, a
    s = s.replace(a, b)
open(sys.argv[1], "w").write(s)
P
    out silent; look "$W/silent"; echo "      $(fewer)"
    check "$kind: an account nobody named, and the lists of one the storage is silent of" eval '(for s in accounts roster private blocklist account_activity cloud_notify pep; do grep -q "fewer:$D:$s\b" "$W/out" || exit 1; done)'
    cp "$root/migrate/mod_migrate_export.lua" "$W/m/"
    # taken out by hand, with the sums made anew: the numbers of the dump itself say it
    f=$(cd "$W/whole" && grep -l "message 60<" -r . | head -n 1); sed -i '/message 60</d' "$W/whole/$f"; sums "$W/whole"
    q -c "SET client_min_messages = error" -c "DROP DATABASE IF EXISTS migrate_1 WITH (FORCE)" -c "DROP SCHEMA IF EXISTS migrate CASCADE" -c "TRUNCATE archive"
    env IMPORT="$W/whole" IMPORT_ACCEPT="files:whole" timeout 900 "$root/migrate/migrate.sh" tables > "$W/out" 2>&1 && ended=well || ended=not
    tail -n 3 "$W/out" | cut -c1-200 | sed 's/^/      /'
    check "$kind: a message taken out of the dump by hand: it does not go in" eval '[ $ended = not ] && ! grep -q "see PROBLEM above" "$W/out"'
    if [ "$kind" = files ]; then
        # an entry nobody can read is a loss with a name, and no second alarm
        b sh -c 'cd /var/lib/prosody/red%2eexample/archive && awk "/^item/ && ++n == 30 { sub(/^item../, \"item({{{\"); d = 1 } 1; END { exit !d }" idle.list > x && cat x > idle.list && rm -f x idle.lidx && grep -c "^item({{{" idle.list' >/dev/null || { echo "FAIL  the rig damaged nothing"; fail=1; }
        out hurt; look "$W/hurt"; echo "      $(grep -o 'lost:[^ "]*' "$W/out" | sort -u | xargs) $(fewer)"
        check "$kind: a damaged entry is named as lost, and not a second time as missing" eval 'grep -q "lost:$D:messages" "$W/out" && [ -z "$(fewer)" ]'
    fi
}
for k in $KINDS; do if [ "$k" = ejabberd ]; then ejabberd; else prosody "$k"; fi; done
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
