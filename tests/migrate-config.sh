#!/usr/bin/env bash
# migrate/export-ejabberd.sh with a made-up ejabberdctl and pg_dump: what it
# reads of a configuration, what it refuses and that it copies nothing then,
# what it leaves behind. No container, no server.
#
#   tests/migrate-config.sh      `make test-migrate-config`
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
W=$(mktemp -d)
on_exit 'rm -rf -- "$W"'
mkdir "$W/bin" "$W/home" "$W/home/db"
touch "$W/home/db/schema.DAT"
cat > "$W/bin/ejabberdctl" <<S
#!/bin/sh
case \$1 in
    status) [ ! -e "$W/stopped" ] || exit 3; echo "The node ejabberd@localhost is started with status: started"; echo "ejabberd 24.12 is running in that node" ;;
    dump_config) cp "$W/config.yml" "\$2" ;;
    backup) echo tables > "\$2" ;;
    registered_users) [ "\$2" = localhost ] || printf 'ann\nbob\n' ;;
esac
S
cat > "$W/bin/pg_dump" <<S
#!/bin/sh
echo "\$* PGPASSWORD=\$PGPASSWORD" > "$W/pg_dump.args"; echo dump
S
printf '#!/bin/sh\n[ "$1" = passwd ] && echo "ejabberd:x:1:1::%s:/bin/sh"\n' "$W/home" > "$W/bin/getent"
printf '#!/bin/sh\necho 0\n' > "$W/bin/id"
printf '#!/bin/sh\n' > "$W/bin/chown"
chmod +x "$W"/bin/*
export PATH=$W/bin:$PATH
run() { CONTAINER='' "$root/migrate/export-ejabberd.sh" "$@" > "$W/out" 2>&1; }
# config LINE...: the usual one, with these in place of its lines of the same key
config() {
    local l
    printf '%s\n' 'hosts: ' '  - "one.example"' '  - "two.example"' 'loglevel: info' "$@" 'listen: ' '  - ' '    port: 5222' '    module: ejabberd_c2s' \
        '  - ' '    hosts: ' '      telegram.one.example: ' '        password: SECRET-1' '    port: 5347' '    module: ejabberd_service' > "$W/config.yml"
    [ -n "${MODULES:-}" ] || MODULES=$'  mod_roster: []\n  mod_mam: \n    db_type: sql\n  mod_muc: \n    hosts: \n      - "rooms.@HOST@"\n  mod_vcard: []\n  mod_http_upload: \n    docroot: "/srv/@HOST@/up"\n    put_url: "https://@HOST@:5443/upload"'
    printf 'modules: \n%s\n' "$MODULES" >> "$W/config.yml"
}
sql=('sql_type: pgsql' 'sql_server: "db.example"' 'sql_port: 5433' 'sql_database: xmpp' 'sql_username: "ej"' 'sql_password: "SECRET \"2\" \\"')

config "${sql[@]}"
check "a usual one can be moved" run inspect
check "each domain with its addresses and files" eval 'grep -qx "domain two.example: 2 accounts" "$W/out" && grep -q "address rooms.two.example" "$W/out" && grep -q "/srv/one.example/up" "$W/out"'
check "what is in Mnesia, the default, and what in the database" eval 'grep -qx "in Mnesia: accounts muc roster vcard" "$W/out" && grep -qx "in the database: mam" "$W/out"'
check "the component is named as one that does not come along" grep -q "not moved.*telegram.one.example" "$W/out"
check "no secret is said" eval '! grep -q SECRET "$W/out"'
check "nothing is left behind there" [ "$(ls "$W/home")" = db ]
mkdir -m 755 "$W/d"
check "the dump" run "$W/d"
check "of the configuration's database" [ "$(cat "$W/pg_dump.args")" = "-Fc -Z1 --no-owner --no-acl -p 5433 -h db.example -U ej xmpp PGPASSWORD=SECRET \"2\" \\" ]
check "for its owner alone, whole, without a secret" eval '[ "$(stat -c %a "$W/d") $(stat -c %a "$W/d/mnesia.backup")" = "700 600" ] && (cd "$W/d" && sha256sum --quiet -c SHA256SUMS) && ! grep -rq SECRET "$W/d"'
check "nothing is left behind there" [ "$(ls "$W/home")" = db ]
sed -i 's/^  - "two.example"/&\n  - "localhost"/' "$W/config.yml"
check "a package's own localhost, with nobody in it, is left out and said" eval 'run "$W/d0" && grep -q "localhost has no account" "$W/out" && [ "$(cat "$W/d0/domain")" = one.example,two.example ]'
check "named, it is taken" eval 'run "$W/d5" localhost && [ "$(cat "$W/d5/domain")" = localhost ]'
config "${sql[@]}"
touch "$W/stopped"
check "stopped, once more: Mnesia's files in the backup's place" eval 'PGPASSWORD=x run "$W/d" && grep -q "  mnesia.tar$" "$W/d/SHA256SUMS" && ! grep -q "  mnesia.backup$" "$W/d/SHA256SUMS"'
check "stopped, and never dumped: said" eval '! run "$W/d1" && grep -q "It has to run for the first dump" "$W/out" && [ ! -e "$W/d1" ]'
rm "$W/stopped"
check "one domain alone" eval 'run "$W/d2" two.example && [ "$(cat "$W/d2/domain")" = two.example ] && ! grep -v "^component" "$W/d2/found" | grep -q one.example'
check "a domain it does not have" eval '! run "$W/d3" three.example && grep -q "not one of its domains: one.example two.example" "$W/out"'

# refused WORDS NAME: no dump, and the reason
refused() { local why=$1; check "$2" eval '! run "$W/no" && grep -q "NOT POSSIBLE.*$why" "$W/out" && grep -q "nothing was copied" "$W/out" && [ ! -e "$W/no" ] && ! run inspect && grep -q "NOT POSSIBLE.*$why" "$W/out"'; }
config 'auth_method: ' '  - ldap'; MODULES=
refused "accounts of one.example.*ldap" "accounts in LDAP are refused"
config 'auth_method: ' '  - external' '  - anonymous'
refused "external" "and those of an external program"
config 'sql_type: mysql' 'sql_server: "db"'
refused "of the type mysql" "a MySQL is refused"
config 'sql_type: sqlite'
refused "SQLite" "an SQLite too"
config "${sql[@]}" 'host_config: ' '  two.example: ' '    sql_server: "other.example"'
refused "different databases" "two databases need a dump each"
check "and one domain by itself is taken" run "$W/d4" two.example
check "from its own" grep -q -- "-h other.example" "$W/pg_dump.args"
config "${sql[@]}" 'host_config: ' '  two.example: ' '    auth_method: ' '      - sql'
refused "accounts are kept in mnesia for one domain and in sql for another" "so does what is kept here and there"
MODULES='  mod_roster: []' config 'default_db: sql' "${sql[@]}"
check "default_db is for the accounts too" eval 'run inspect && grep -qx "in the database: accounts roster" "$W/out"'
MODULES=''; config "${sql[@]}"; rm -rf "$W/both"
check "uploads in a directory for each domain: one command brings both" eval 'run "$W/both" && [ "$(grep -c "^the files people sent" "$W/out")" = 1 ] && grep -qF "beside it: rsync -a --delete '"'/srv/one.example/up/' '/srv/two.example/up/'"' '"'"'$W/both/files/'"'"'" "$W/out"'
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
