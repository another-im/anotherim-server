#!/usr/bin/env bash
# The migration (migrate/, docs/migrate.md) rehearsed on made-up data: source
# servers filled with awkward accounts, their dumps imported into a cluster of
# this image, and old clients signing in there with their old passwords.
#
#   tests/migrate.sh [IMAGE]            `make test-migrate`
#   SOURCES="ejabberd:red.example files:green.example+grey.example" NODES=1 tests/migrate.sh
#
# SOURCES: KIND:DOMAIN[+DOMAIN...] each, KIND one of
#   ejabberd  ProcessOne's own image of 26.09, PostgreSQL, the single-host schema (one domain)
#   ejabberd-new      the same of 26.12
#   ejabberd-multi    26.12, the schema with server_host (several domains)
#   ejabberd-mnesia   26.12, everything in Mnesia, passwords in the clear as is its default; its last dump of the stopped server
#   ejabberd-mixed    26.12, Mnesia with the archive in PostgreSQL
#   ejabberd-debian   Debian 13's package (24.12), Mnesia, SCRAM-SHA-1 as is its default
#   ejabberd-updated  26.09, filled, then 26.12 on the same database and used again
#   ejabberd-old      Debian 12's package (23.01), PostgreSQL with the schema of its day, passwords in the clear
#   sql       Prosody 13, PostgreSQL, with leftover internal files beside it
#   sqlite    Prosody 13, SQLite
#   files     Prosody 13, its internal files
#             (Debian 13's package with PROSODY_IMAGE=debian)
# NODES: the target's (3; from three on, the cluster's own checks). BIG: messages in each source's large archive (2000).
# A domain that two sources have: the last one's archives and rooms are taken, of
# idle@ and юля@ the first one's; one1@ and one2@ are in one of them alone.
# MANY=3000: so many people more in every domain. HUGE=1000000: messages of one more, talker@, in the
# first domain of an ejabberd on PostgreSQL. How long the steps took stands at the end.
# KEEP=1 leaves the containers and $W. READS=10: so many times a client reads the large archive; RED=DIR keeps what
# there is of a reading that was not whole. LOGINS=50: so many times somebody signs in on each node of a cluster.
set -Eeuo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:latest}}
SOURCES=${SOURCES:-ejabberd:red.example sql:blue.example files:green.example+grey.example}
NODES=${NODES:-3}
BIG=${BIG:-2000}
READS=${READS:-1}
LOGINS=${LOGINS:-1}
MANY=${MANY:-0} HUGE=${HUGE:-0}
# (a large archive is on the disk, five times: the memory of the rig's containers is bounded)
in_memory='--tmpfs /var/lib/postgresql/data'; [ "$HUGE" = 0 ] || in_memory=
EJABBERD_IMAGE=${EJABBERD_IMAGE:-ghcr.io/processone/ejabberd:26.09}
EJABBERD_NEW_IMAGE=${EJABBERD_NEW_IMAGE:-ghcr.io/processone/ejabberd:26.12}
DEBIAN_IMAGE=${DEBIAN_IMAGE:-docker.io/library/debian:trixie-slim}
DEBIAN_OLD_IMAGE=${DEBIAN_OLD_IMAGE:-docker.io/library/debian:bookworm-slim}
NGINX_IMAGE=${NGINX_IMAGE:-docker.io/library/nginx:1.28-alpine}
PROSODY_IMAGE=${PROSODY_IMAGE:-docker.io/prosodyim/prosody:13.0}
rig=${RIG:-migrate-rig-$$}
W=${W:-$root/.migrate-rig-$$}        # dumps, lists, configurations; gone at the end
net=$rig
CPUS=${CPUS:-2}
run() { local name=$1; shift; "$ENGINE" run -d --log-driver "$RIG_LOG" --name "$rig-$name" --hostname "$name" --network "$net" --network-alias "$name" --cpus "$CPUS" --memory "${MEMORY:-1g}" "$@" >/dev/null; }
box() { local name=$1; shift; "$ENGINE" exec -i "$rig-$name" "$@"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: $rig-*, $W"; return; fi
    "$ENGINE" ps -aq --filter "name=^$rig-" | xargs -r "$ENGINE" rm -fv -t 0 >/dev/null 2>&1 || true
    "$ENGINE" network rm "$net" >/dev/null 2>&1 || true
    rm -rf "$state" "$state.import"
    "$ENGINE" run --rm -v "$W:/w:z" --entrypoint sh "$PROSODY_IMAGE" -c 'rm -rf /w/*' >/dev/null 2>&1 || true
    rm -rf "$W"
}
# the target's settings are make env's, of a deployment by the first domain's name
first=${SOURCES%% *}; first=${first#*:}; first=${first%%+*}
state=$root/state/$first
[ ! -e "$state" ] || { echo "$state is there already: this rig makes and removes it"; exit 1; }
on_exit cleanup
trap 'echo "stopped by a failing command at line $LINENO" >&2' ERR

# x SERVER JID PASSWORD COMMAND ARGS...: tests/migrate/client.py, in one
# container kept for the run, which takes its commands from the directory q
x() {
    local server=$1 jid=$2 password=$3 command=$4; shift 4
    client "$command" "$server" 5223 "$jid" "$password" "$@"
}
client() {
    local name at=0 size ended
    name=$(mktemp -u "$W/q/XXXXXXXXXX")
    printf '%s\0' "$@" > "$name.part"; mv "$name.part" "$name.do"
    # (its output as it comes: some wait for a word of it. It grows meanwhile, and tail ends by a broken pipe then)
    while :; do
        ended=; [ ! -e "$name.rc" ] || ended=1
        size=$(stat -c %s "$name.out" 2>/dev/null || echo 0)
        [ "$size" = "$at" ] || { { tail -c "+$((at + 1))" "$name.out" 2>/dev/null || true; } | head -c "$((size - at))"; at=$size; }
        [ -z "$ended" ] || return "$(cat "$name.rc")"
        sleep 0.1
    done
}
odd="it's \\ 100% \"odd\""      # a node's name that is trouble in SQL
pw() { echo "pw-${1%@*}-${1#*@}"; }
domains_of() { echo "${1#*:}" | tr + ' '; }
# all domains, and those but D
people=$(for s in $SOURCES; do domains_of "$s"; done | tr ' ' '\n' | awk '!s[$0]++' | paste -sd ' ')
# shared: the domains two sources have; last_of DOMAIN: the number of the last source that has it
shared=$(for s in $SOURCES; do domains_of "$s"; done | tr ' ' '\n' | sort | uniq -d | paste -sd ' ')
last_of() { local s n=0 l=0; for s in $SOURCES; do n=$((n + 1)); case " $(domains_of "$s") " in *" $1 "*) l=$n ;; esac; done; echo $l; }
others() { local o; for o in $people; do [ "$o" = "$1" ] || printf '%s ' "$o"; done | sed 's/ $//'; }
all_domains=$people

mkdir -p "$W/certs" "$W/q"; chmod 777 "$W/q"
"$ENGINE" network create "$net" >/dev/null
san=$(for d in $all_domains; do printf 'DNS:%s,DNS:conference.%s,DNS:upload.%s,' "$d" "$d" "$d"; done)
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj "/CN=$first" -addext "subjectAltName=${san%,}" \
    -keyout "$W/certs/key.pem" -out "$W/certs/crt.pem" 2>/dev/null
cat "$W/certs/crt.pem" "$W/certs/key.pem" > "$W/certs/server.pem"
chmod -R a+rX "$W/certs"

run client --entrypoint python3 -e PYTHONDONTWRITEBYTECODE=1 -v "$W/q:/q:z" -v "$here/migrate/client.py:/c/client.py:ro,z" -v "$here/xmpp-client.py:/c/xmpp_client.py:ro,z" "$PYTHON_IMAGE" -u /c/client.py serve /q

# ---- the sources
psql_src() { box pgsrc psql -qAtX -U postgres -v ON_ERROR_STOP=1 "$@"; }
start_sources_db() {
    run pgsrc -e POSTGRES_PASSWORD=rig $in_memory --shm-size 256m "$POSTGRES_IMAGE"
    wait_for 60 box pgsrc pg_isready -q -h 127.0.0.1 -U postgres
}
start_source() {
    local kind=${1%%:*} n=$2 domains
    domains=$(domains_of "$1")
    case $kind in
        ejabberd*)
            local db=sql archive=sql passwords=scram multihost=false
            case $kind in *-mnesia|*-debian) db=mnesia archive=mnesia ;; *-mixed) db=mnesia ;; *-multi) multihost=true ;; esac
            case $kind in *-mnesia|*-old) passwords=plain ;; esac
            psql_src -c "CREATE DATABASE ejabberd$n"
            sed "s/@DOMAINS@/$(printf '"%s"\n' $domains | paste -sd, -)/; s/@SQL@/pgsrc/; s/@DATABASE@/ejabberd$n/; s/@DB@/$db/; s/@ARCHIVE@/$archive/; s/@PASSWORDS@/$passwords/; s/@MULTIHOST@/$multihost/
                $([ "$db" = sql ] || echo '/sql_schema/d')
                $(case $kind in *-debian) echo '/mod_scram_upgrade/d' ;; *-old) echo '/mod_scram_upgrade\|mod_auth_fast\|sql_schema\|update_sql/d' ;; esac)" "$here/migrate/ejabberd.yml" > "$W/ejabberd$n.yml"
            # (its administrator puts the schema there himself)
            [ "$kind" != ejabberd-old ] || "$ENGINE" run --rm --network none --entrypoint cat "$(DEBIAN_IMAGE=$DEBIAN_OLD_IMAGE debian_image ejabberd erlang-p1-pgsql)" /usr/share/ejabberd/sql/pg.sql | psql_src -d "ejabberd$n" >/dev/null
            run_ejabberd "$n" "$(case $kind in ejabberd|ejabberd-updated) echo "$EJABBERD_IMAGE" ;; ejabberd-debian) debian_image ejabberd ;; ejabberd-old) DEBIAN_IMAGE=$DEBIAN_OLD_IMAGE debian_image ejabberd erlang-p1-pgsql ;; *) echo "$EJABBERD_NEW_IMAGE" ;; esac)" ;;
        sql|sqlite|files)
            [ "$PROSODY_IMAGE" != debian ] || PROSODY_IMAGE=$(debian_image prosody lua-dbi-postgresql lua-dbi-sqlite3)
            [ "$kind" != sql ] || psql_src -c "CREATE DATABASE prosody"
            run "src$n" -e DOMAINS="$domains" $(case $kind in sql) echo '-eSQL_HOST=pgsrc' ;; sqlite) echo '-eSQLITE=1' ;; esac) -v "$here/migrate:/rig:ro,z" -v "$root/migrate:/migrate:ro,z" -v "$W/certs:/certs:ro,z" \
                -u root --entrypoint sh "$PROSODY_IMAGE" -c '
                    mkdir -p /etc/prosody/modules /etc/prosody/conf.d; cp /rig/prosody.cfg.lua /etc/prosody/; cp /rig/prosody-hosts.cfg.lua /etc/prosody/conf.d/hosts.cfg.lua; cp /rig/mod_migrate_fill.lua /etc/prosody/modules/
                    printf "Include \"/etc/prosody/prosody.cfg.lua\"\nVirtualHost \"*\" { plugin_paths = {\"/etc/prosody/modules\"} }\n" > /etc/prosody/fill.cfg.lua
                    cp /certs/server.pem /etc/prosody/server.pem; chown -R prosody: /etc/prosody /var/lib/prosody
                    while :; do sleep 1; [ -e /tmp/up ] || continue; su -s /bin/sh prosody -c "exec prosody -F" ; rm -f /tmp/up; done'
            sleep 1 ;;
        *) echo "no source of the kind $kind"; exit 2 ;;
    esac
}
# debian_image PACKAGE...: Debian's package, as an administrator installs it
debian_image() {
    local image; image=localhost/migrate-rig-$1:$(tr -c 'a-z0-9\n' - <<<"${DEBIAN_IMAGE##*:}")debian
    "$ENGINE" image exists "$image" 2>/dev/null || printf 'FROM %s\nRUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends %s procps\n' "$DEBIAN_IMAGE" "$*" |
        "$ENGINE" build -q -t "$image" - >/dev/null
    echo "$image"
}
run_ejabberd() {
    case $2 in
        *debian) run "src$1" -e LANG=C.UTF-8 -v "$W/ejabberd$1.yml:/c.yml:ro,z" -v "$W/certs:/certs:ro,z" -v "$root/migrate:/migrate:ro,z" "$2" sh -c '
            cp /c.yml /etc/ejabberd/ejabberd.yml; chown ejabberd: /etc/ejabberd/ejabberd.yml; mkdir -p /run/ejabberd; chown ejabberd: /run/ejabberd
            ejabberdctl start; exec sleep infinity' ;;
        *) run "src$1" -v "$W/ejabberd$1.yml:/opt/ejabberd/conf/ejabberd.yml:ro,z" -v "$W/certs:/certs:ro,z" "$2"
            # (who starts first writes the cookie, and the other of the two ends with "eacces": that has to be the server)
            wait_for 60 box "src$1" sh -c '[ -s "$HOME/.erlang.cookie" ]' || true ;;
    esac
    wait_for 60 box "src$1" ejabberdctl status >/dev/null 2>&1 || { "$ENGINE" logs "$rig-src$1" | tail -20; exit 1; }
}
prosody_up() { box "src$1" touch /tmp/up; wait_for 30 box "src$1" prosodyctl status >/dev/null 2>&1; sleep 1; }
prosody_down() { box "src$1" sh -c 'rm -f /tmp/up; kill "$(cat /tmp/prosody.pid)"; while [ -e /tmp/prosody.pid ]; do sleep 0.2; done'; }

fill_source() {
    local kind=${1%%:*} n=$2 d s big=$BIG BIG
    s=$rig-src$n
    for d in $(domains_of "$1"); do
        BIG=$big; case " $shared " in *" $d "*) [ "$n" != 1 ] || BIG=$((big + 10)) ;; esac
        case $kind in
            files|sqlite) box "src$n" prosodyctl --config /etc/prosody/fill.cfg.lua mod_migrate_fill "$d" "$BIG" $(others "$d") | tail -1 ;;
            sql)
                # what the server kept before it went to SQL lies beside: another password, one who is no more
                "$ENGINE" exec -i -e SQL_HOST= "$s" sh -c 'unset SQL_HOST; prosodyctl --config /etc/prosody/fill.cfg.lua mod_migrate_fill '"$d"' 3 >/dev/null
                    f=/var/lib/prosody/'"${d//./%2e}"'/accounts/ann.dat; sed -i "s/stored_key\"\] = \"../stored_key\"] = \"ff/" $f; cp $f "${f%ann.dat}leftover.dat"'
                box "src$n" prosodyctl --config /etc/prosody/fill.cfg.lua mod_migrate_fill "$d" "$BIG" $(others "$d") | tail -1 ;;
            ejabberd*) fill_ejabberd "$n" "$d" "$kind" ;;
        esac
        more "$kind" "$n" "$d"
    done
    if [ "$kind" = ejabberd-updated ]; then
        # one room is used and stored anew, the others stay as 26.09 wrote them. In that one 26.12 writes
        # the entry it changes in its own form and leaves the others in theirs
        d=$(domains_of "$1")
        "$ENGINE" stop -t 30 "$s" >/dev/null; "$ENGINE" rm -v "$s" >/dev/null
        run_ejabberd "$n" "$EJABBERD_NEW_IMAGE"
        box "src$n" ejabberdctl set_room_affiliation members "conference.$d" admin "$d" member >/dev/null
        live "src$n" "$d"
        check "an updated base has rooms in both forms, and one with both in it" [ "$(psql_src -d "ejabberd$n" -c "SELECT count(DISTINCT opts LIKE '%{affiliation,%'), count(*) FILTER (WHERE opts LIKE '%{affiliation,member,%' AND opts LIKE '%{owner,%') FROM muc_room")" = "2|1" ]
    fi
    # through a real client as well: what the server itself makes of it
    if [ "$kind" = files ] || [ "$kind" = sql ] || [ "$kind" = sqlite ]; then
        prosody_up "$n"
        for d in $(domains_of "$1"); do live "src$n" "$d"; done
        prosody_down "$n"
    fi
}
# more KIND N DOMAIN: one<N>@, who is in this source alone, where two have the domain; and MANY more people
more() {
    local one=''; case " $shared " in *" $3 "*) one=one$2 ;; esac
    [ -n "$one" ] || [ "$MANY" != 0 ] || return 0
    case $1 in
        ejabberd-mnesia|ejabberd-mixed|ejabberd-debian) echo "no MANY and no shared domain for $1"; exit 2 ;;
        ejabberd*) psql_src -d "ejabberd$2" -v D="$3" -v MANY="$MANY" -v ONE="$one" -v HUGE="$([ "$3" = "$first" ] && echo "$HUGE" || echo 0)" < "$here/migrate/fill-many.sql" >/dev/null ;;
        *) box "src$2" prosodyctl --config /etc/prosody/fill.cfg.lua mod_migrate_fill --many "$3" "$MANY" $one | tail -1 ;;
    esac
}
# live SERVER DOMAIN: a message, an item of PEP, a blocked contact, a word in a room
live() {
    x "$1" "ann@$2" "$(pw "ann@$2")" say "bob@$2" chat "live words" >/dev/null
    x "$1" "bob@$2" "$(pw "bob@$2")" publish urn:example:live one "<v xmlns='urn:example:live'>1</v>" whitelist | grep -qx result
    x "$1" "bob@$2" "$(pw "bob@$2")" block "pest@far.example" | grep -qx result
    x "$1" "ann@$2" "$(pw "ann@$2")" say "open@conference.$2" groupchat "live in the room" | grep -qx said
}
fill_ejabberd() {
    local n=$1 d=$2 u r
    # affiliate ROOM USER DOMAIN AFFILIATION (older ones take the address whole)
    affiliate() { box "src$n" ejabberdctl set_room_affiliation "$1" "conference.$d" "$2" "$3" "$4" >/dev/null 2>&1 || c set_room_affiliation "$1" "conference.$d" "$2@$3" "$4"; }
    c() { box "src$n" ejabberdctl "$@" >/dev/null || { echo "ejabberdctl $*"; return 1; }; }
    for u in ann юля "d\\27artagnan" "per%cent_\\5c" bob gone banned idle admin; do c register "$u" "$d" "pw-$u-$d"; done
    c ban_account banned "$d" spam
    # (how ejabberdctl takes several groups changed with the versions)
    c add_rosteritem ann "$d" bob "$d" Bob '' both
    x "src$n" "ann@$d" "$(pw "ann@$d")" contact "bob@$d" 'Bob & <Co> "q"' Работа Friends | grep -qx result
    c add_rosteritem bob "$d" ann "$d" Ann '' both
    c add_rosteritem ann "$d" gone "$d" Gone '' both
    c add_rosteritem ann "$d" "юля" "$d" '' '' to
    c set_vcard bob "$d" FN 'Боб Bob'
    c private_set ann "$d" "<storage xmlns='storage:bookmarks'><conference jid='open@conference.$d' name='Open' autojoin='true'><nick>Ann</nick></conference></storage>"
    for r in open members orphan; do
        # (26.12 takes no domain there)
        box "src$n" ejabberdctl create_room "$r" "conference.$d" >/dev/null 2>&1 || c create_room "$r" "conference.$d" "$d"
    done
    c change_room_option open "conference.$d" title Открытая
    c change_room_option open "conference.$d" anonymous false
    affiliate open ann "$d" owner
    affiliate members ann "$d" owner
    affiliate members bob "$d" member
    affiliate members banned "$d" outcast
    c change_room_option members "conference.$d" members_only true
    c change_room_option members "conference.$d" public false
    c change_room_option members "conference.$d" password 'pass<w>'
    c change_room_option members "conference.$d" password_protected true
    affiliate orphan gone "$d" owner
    for u in $(others "$d"); do
        c add_rosteritem ann "$d" bob "$u" "Bob of $u" '' both
        c add_rosteritem bob "$d" ann "$u" '' '' both
        affiliate open bob "$u" member
    done
    x "src$n" "ann@$d" "$(pw "ann@$d")" publish eu.siacs.conversations.axolotl.devicelist current "<list xmlns='eu.siacs.conversations.axolotl'><device id='31337'/></list>" open | grep -qx result
    x "src$n" "ann@$d" "$(pw "ann@$d")" publish urn:xmpp:bookmarks:1 "open@conference.$d" "<conference xmlns='urn:xmpp:bookmarks:1' name='Open' autojoin='true'><extensions><notify xmlns='urn:xmpp:notification-settings:1'><on-mention/></notify></extensions></conference>" whitelist | grep -qx result
    x "src$n" "ann@$d" "$(pw "ann@$d")" publish "$odd" "i'd \\ %s \"" "<e xmlns='urn:example:e'/>" whitelist | grep -qx result
    x "src$n" "ann@$d" "$(pw "ann@$d")" block spam@far.example | grep -qx result
    x "src$n" "ann@$d" "$(pw "ann@$d")" say "bob@$d" chat "waiting 1" >/dev/null
    x "src$n" "ann@$d" "$(pw "ann@$d")" say "open@conference.$d" groupchat "first in the room" | grep -qx said
    live "src$n" "$d"
    u=$W/roots$n/$d/$(printf %s "ann@$d" | sha1sum | cut -d' ' -f1)/slot-$d; mkdir -p "$u"; echo "the uploaded file" > "$u/file.txt"
    case $3 in *-mnesia|*-mixed|*-debian)
        "$ENGINE" exec -i "$rig-src$n" sh -c 'cat > /tmp/fill_mnesia.erl' < "$here/migrate/fill_mnesia.erl"
        # shellcheck disable=SC2016
        printf '{ok, M, B} = compile:file("/tmp/fill_mnesia.erl", [binary]), {module, M} = code:load_binary(M, "", B), fill_mnesia:run(<<"%s">>, %s, %s, [%s]).\n' "$d" "$BIG" "$([ "${3#*-}" = mixed ] && echo false || echo true)" "$(for u in $(others "$d"); do echo "<<\"$u\">>"; done | paste -sd, -)" |
            "$ENGINE" exec -i "$rig-src$n" sh -c 'c=$(find / -name .erlang.cookie -not -path "/proc/*" 2>/dev/null | head -1)
                exec "$(ls /usr/bin/erl_call /opt/ejabberd-*/erts-*/bin/erl_call 2>/dev/null | head -1)" -sname ejabberd@localhost -c "$(cat "$c")" -e' | grep -q '^{ok, {atomic, ok}}\|^{ok, ok}' ;;
    esac
    case $3 in *-mnesia|*-debian) return ;; esac
    # (23.01's archive has no such column: here for the filler alone)
    [ "$3" != ejabberd-old ] || psql_src -d "ejabberd$n" -c "ALTER TABLE archive ADD origin_id text"
    psql_src -d "ejabberd$n" -v D="$d" -v BIG="$BIG" -v OTHERS="$(others "$d")" -v MIXED="$([ "${3#*-}" = mixed ] && echo t || echo f)" < "$here/migrate/fill-ejabberd.sql" >/dev/null
    [ "$3" != ejabberd-old ] || psql_src -d "ejabberd$n" -c "ALTER TABLE archive DROP origin_id"
}

# export_source SOURCE N: its dump in $W/src$N, a Prosody's files in $W/files$N
export_source() {
    local kind=${1%%:*} n=$2
    case $kind in
        ejabberd*)
            # as its administrator does; $3 = last: once more, of the stopped server
            local export=("$root/migrate/export-ejabberd.sh" "$W/src$n")
            if [ "$kind" = ejabberd-debian ]; then
                box "src$n" sh -c '[ "$1" != last ] || { ejabberdctl stop; ejabberdctl stopped; }; /migrate/export-ejabberd.sh /srv/dump' sh "${3:-}" | tee "$W/said$n"
                rm -rf "${W:?}/src$n"; "$ENGINE" cp "$rig-src$n:/srv/dump" "$W/src$n" >/dev/null
            else
                [ "${3:-}" != last ] || "$ENGINE" stop -t 20 "$rig-src$n" >/dev/null
                # (the page's command for a server in a container, its names put to the rig's; a stopped one does not tell the password)
                local line; line=$(grep -A1 "^    CONTAINER=ejabberd " "$root/docs/migrate-details.md" | tr -d '\n\\')
                line=${line/CONTAINER=ejabberd/CONTAINER=$rig-src$n}; line=${line/docker exec/$ENGINE exec}; line=${line/ postgres pg_dump/ $rig-pgsrc pg_dump}
                line=${line/migrate\/export-ejabberd.sh \/srv\/move\/one/${export[*]}}
                [ "${3:-}" != last ] || line="PGPASSWORD=rig $line"
                echo "   \$ $line"; bash -c "$line" | tee "$W/said$n"
            fi ;;
        *)
            box "src$n" /migrate/export-prosody.sh /var/lib/dump | tee "$W/said$n" | tail -1
            rm -rf "$W/src$n"; "$ENGINE" cp "$rig-src$n:/var/lib/dump" "$W/src$n" >/dev/null
            rm -rf "${W:?}/files$n"; "$ENGINE" cp "$rig-src$n:/var/lib/prosody" "$W/files$n" >/dev/null; chmod -R u+rwX "$W/files$n" ;;
    esac
    chmod -R u+rwX "$W/src$n"
    # what people sent: by the command it printed, as it stands, where the old server's directories are
    files_beside "$n"
}

files_beside() {
    local line n=$1; line=$(sed -n 's/^the files people sent, beside it[^:]*: //p' "$W/said$n")
    [ "$(grep -c "^the files people sent" "$W/said$n")" = 1 ] || { echo "FAIL  source $n printed no command for its files, or more than one"; fail=1; return 0; }
    mkdir -p "$W/roots$n" "$W/files$n"; echo "   \$ $line"
    "$ENGINE" run --rm --network none -v "$W/roots$n:/opt/up:z" -v "$W/files$n:/var/lib/prosody:z" -v "$W/src$n:$W/src$n:z" -v "$W/src$n:/srv/dump:z" -v "$W/src$n:/var/lib/dump:z" \
        --entrypoint sh "$(debian_image rsync)" -c "$line" || { echo "FAIL  the command for the files, as printed"; fail=1; }
}

# ---- the target
export MIGRATE_PG="$ENGINE exec -i $rig-pg env PGUSER=ejabberd PGDATABASE=ejabberd"
export MIGRATE_NODE="$ENGINE exec -i $rig-node1"
export IMAGE ENGINE ERLANG_COOKIE=rigcookieoftheclusterandnobodyelse
# migrate COMMAND [WORD=VALUE...] SOURCE...
migrate() {
    local command=$1 words=(); shift
    while [[ ${1:-} == IMPORT_*=* ]]; do words+=("$1"); shift; done
    env DOMAIN="$first" IMPORT="$*" ${words[@]+"${words[@]}"} "$root/migrate/migrate.sh" "$command"
}
psql_dst() { box pg psql -qAtX -U ejabberd -v ON_ERROR_STOP=1 "$@"; }
# the framework's own settings for these domains (DOMAINS), with the rig's database and network
target_config() {
    local names; names=$(MIGRATE_PG='' DOMAINS="${all_domains// /,}" migrate names "${dumps[@]}")
    make -C "$root" --no-print-directory -s env ENGINE="$ENGINE" IMAGE="$IMAGE" DOMAIN="$first" DOMAINS="${all_domains// /,}" IP=192.0.2.1 ROOMS_AT="$(sed -n 's/^ROOMS_AT=//p' <<<"$names")" ROOMS_ALSO="$(sed -n 's/^ROOMS_ALSO=//p' <<<"$names")" \
        LEGACY_SCRAM=1 CAPTCHA_DIFFICULTY=1 REGISTRATION_INTERVAL=infinity TLS_ACME_URL=https://acme.invalid/ > "$W/out" 2>&1 || { cat "$W/out"; exit 1; }
    # one directory for the uploads of all nodes, as a cluster needs it
    mkdir -p "$W/uploads"; chmod 777 "$W/uploads"
}
start_target() {
    target_config
    run pg -e POSTGRES_USER=ejabberd -e POSTGRES_PASSWORD=rig -e POSTGRES_DB=ejabberd $in_memory --shm-size 512m \
        -v "$root/ejabberd/sql:/anotherim-sql:ro,z" -v "$root/ejabberd/sql/init.sh:/docker-entrypoint-initdb.d/anotherim.sh:ro,z" \
        "$POSTGRES_IMAGE" postgres -c max_connections=200 ${PG_OPTIONS:-}
    wait_for 60 box pg psql -qAtX -h 127.0.0.1 -U ejabberd -c 'SELECT 1' >/dev/null 2>&1
    local n
    for n in $(seq "$NODES"); do
        run "node$n" --env-file "$state/settings.env" --env-file "$state/secrets.env" -e NODE="node$n" -e SEED="$([ "$n" = 1 ] || echo node1)" \
            -e EJABBERD_MACRO_SQL_HOST=pg -e EJABBERD_MACRO_SQL_PASSWORD=rig -e EJABBERD_MACRO_SQL_POOL=5 -e ERL_DIST_PORT=4370 -e EJABBERD_MACRO_COMPONENT_LISTEN=0.0.0.0 -e ERLANG_COOKIE="$ERLANG_COOKIE" \
            -v "$root/ejabberd/ejabberd.yml:/opt/ejabberd/conf/ejabberd.yml:ro,z" -v "$root/ejabberd/entrypoint.sh:/usr/local/bin/ejabberd-entrypoint:ro,z" \
            -v "$W/certs:/opt/ejabberd/conf/certs:ro,z" -v "$W/uploads:/opt/ejabberd/upload:z" "$IMAGE"
        nodes_up "$n"
    done
}
node_answers() { box "node$1" ejabberdctl status >/dev/null 2>&1; }
# (a node beside the seed answers, and then starts its ejabberd anew to join: it is up once it has joined)
node_is_up() { node_answers "$1" && { [ "$1" = 1 ] || box "node$1" ejabberdctl list_cluster 2>/dev/null | grep "ejabberd@node1" >/dev/null; }; }
node_ends_or_is_up() { node_is_up "$1" || [ "$("$ENGINE" inspect -f '{{.State.Running}}' "$rig-node$1")" = false ]; }
nodes_up() { local n; for n; do wait_for 120 node_ends_or_is_up "$n" && [ "$("$ENGINE" inspect -f '{{.State.Running}}' "$rig-node$n")" = true ] || { echo "node$n did not start"; "$ENGINE" logs "$rig-node$n" 2>&1 | tail -30; exit 1; }; done; }
stop_nodes() { local n; for n in $(seq "$NODES"); do "$ENGINE" stop -t 40 "$rig-node$n" >/dev/null; done; }
start_nodes() { local n; for n; do "$ENGINE" start "$rig-node$n" >/dev/null; nodes_up "$n"; done; }

# rule NAME JID: what an access rule of node1 says of it
rule() {
    printf 'J = jid:decode(<<"%s">>), acl:match_rule(global, %s, J).\n' "$2" "$1" | box node1 sh -c '. /opt/ejabberd/conf/ejabberdctl.cfg
        exec $(ls -d /opt/ejabberd-*/erts-*/bin)/erl_call -address "127.0.0.1:$ERL_DIST_PORT" -c "$(cat ~/.erlang.cookie)" -e'
}

# ---- the rehearsal
times=''
step() { printf '\n== %s\n' "$*"; }
log() { local t=$SECONDS rc=0; "$@" > "$W/out" 2>&1 || rc=$?; times+=" $2 $((SECONDS - t)) s"; sed 's/^/   /' "$W/out"; return $rc; }
case " $SOURCES" in *" ejabberd"*|*" sql:"*) start_sources_db ;; esac
i=0; dumps=()
for s in $SOURCES; do i=$((i + 1)); step "source $i: $s"; start_source "$s" "$i"; fill_source "$s" "$i"; dumps+=("$W/src$i"); done
i=0
for s in $SOURCES; do
    i=$((i + 1)); t=$SECONDS; export_source "$s" "$i"; times+=" dump$i $((SECONDS - t)) s"
    case $s in ejabberd-mnesia:*|ejabberd-debian:*|ejabberd-mixed:*) t=$SECONDS; export_source "$s" "$i" last; times+=" (stopped: $((SECONDS - t)) s)" ;; esac
    times+=" $(du -sm "$W/src$i" | cut -f1) MB"
done
# (the old servers stop, as on the day)
"$ENGINE" ps -q --filter "name=^$rig-src" --filter "name=^$rig-pgsrc" | xargs -r "$ENGINE" stop -t 20 >/dev/null
step "the target: $NODES nodes"
start_target
stop_nodes

has_ejabberd=; case $SOURCES in *ejabberd*:*) has_ejabberd=1 ;; esac
step "the dry run"
dry() { local t=$SECONDS; MIGRATE_PG='' MIGRATE_NODE='' migrate dry-run "$@" "${dumps[@]}" > "$W/out" 2>&1 && ok=1 || ok=; times+=" dry-run $((SECONDS - t)) s"; }
dry
sed 's/^/   /' "$W/out"
[ -z "$has_ejabberd" ] || check "a table nobody knows stops it" eval '[ -z "$ok" ] && grep -q "PROBLEM: .*does not know the table old_module, which has 2 rows" "$W/out"'
check "an admin@$first of a source would be the administrator here: refused until told" eval '[ -z "$ok" ] && grep -q "PROBLEM: admin@$first comes from .* would be the administrator" "$W/out"'
# the risks as it named them, and the list it wrote: all but gone@ everywhere
risks=$(sed -n 's/^If all of that may be: IMPORT_ACCEPT="\(.*\)"$/\1/p' "$W/out")
[ -z "$has_ejabberd" ] || check "it names the risks one by one" grep -q "table:old_module" <<<"$risks"
check "but the administrator's by itself, not in the line to be copied" eval '! grep -qw admin <<<"$risks" && grep -q "PROBLEM: admin@.*IMPORT_ACCEPT=admin" "$W/out"'
# (they are accepted below, whatever they are: this one is a loss)
check "no table has fewer rows than its old server counted" eval '! grep -q "fewer:" <<<"$risks" && ! grep -q "does not say how many rows" "$W/out"'
risks+=" admin"
drafted=$state.import/list
if [ -n "$shared" ]; then
    check "who is in two sources is to be decided, and who is in one is not" eval 'grep -q "PROBLEM: [0-9]* addresses are in more than one source" "$W/out" && (for d in $shared; do grep -q "^? ann@$d src1" "$drafted" && ! grep -q "^? one[12]@$d" "$drafted" || exit 1; done)'
fi
for d in $shared; do
    # two people of the first one, by hand; the rest from the last one by the page's command
    sed -i "s/^? \(\(idle\|юля\)@$d src1\t\)/keep \1/; /^? \(idle\|юля\)@$d /d" "$drafted"
    line=$(grep "^sed -i 's/^? " "$root/docs/migrate.md"); line=${line//one\\.example\\.org/${d//./\\.}}; line=${line/ two\\t/ src$(last_of "$d")\\t}; line=${line/%LIST/$drafted}
    echo "   \$ $line"; bash -c "$line"
done
check "nobody is left to be decided" eval '! grep -q "^?" "$drafted"'
{ grep -v ' gone@' "$drafted"; for d in $people; do echo "drop gone@$d"; done; } > "$W/list"
opts=(IMPORT_LIST="$W/list" IMPORT_ACCEPT="$risks")
dry "${opts[@]}"
grep PROBLEM "$W/out" || true
check "with the list and the risks nothing stands in the way" grep -q "nothing stands in the way" "$W/out"
rm -rf "$state.import"

step "a dump that is not as it was left"
cp -r "$W/src1" "$W/bad"
f=$(cd "$W/bad" && ls domain owners.jsonl 2>/dev/null | head -1 || true)
printf 'x' >> "$W/bad/$f"
check "is refused" eval '! migrate tables "${opts[@]}" "$W/bad" > "$W/out" 2>&1 && grep -q "is not as the export left it" "$W/out"'
rm -rf "$W/bad"

step "tables"
log migrate tables "${opts[@]}" "${dumps[@]}"
check "a second time is refused" eval '! migrate tables "${opts[@]}" "${dumps[@]}" > "$W/out" 2>&1 && grep -q "an import is for an empty one" "$W/out"'

step "accounts"
start_nodes 1
check "a running node stops tables" eval '! migrate tables "${opts[@]}" "${dumps[@]}" > "$W/out" 2>&1 && grep -q "stop every ejabberd node" "$W/out"'
# a stranger's dump whose rooms and nodes are to go to a domain of this deployment
python3 -I "$here/migrate/small_dump.py" "$W/evil" evil.example 0
python3 -I - "$W/evil" "$first" <<'P'
import hashlib, json, sys
d, first = sys.argv[1:]
m = json.load(open(d + "/manifest.json")); m["hosts"]["pubsub." + first] = "pubsub"
open(d + "/manifest.json", "w").write(json.dumps(m) + "\n")
open(d + "/pubsub.jsonl", "w").write(json.dumps({"host": "pubsub." + first, "owner": "<pubsub/>", "data": "<pubsub/>", "times": {}}) + "\n")
l = [x.split("  ") for x in open(d + "/SHA256SUMS").read().splitlines()]
open(d + "/SHA256SUMS", "w").write("".join("%s  %s\n" % (hashlib.sha256(open(d + "/" + f, "rb").read()).hexdigest(), f) for _, f in l))
P
nodes_of() { psql_dst -c "SELECT count(*) FROM pubsub_node WHERE host = 'pubsub.$first'"; }
MIGRATE_PG='' MIGRATE_NODE='' DOMAINS="${all_domains// /,},evil.example" migrate dry-run "$W/evil" > "$W/out" 2>&1 || true
check "a dump with nodes for a service of another's domain: the check asks" grep -q "PROBLEM: evil has pubsub nodes at pubsub.$first" "$W/out"
before=$(nodes_of)
migrate accounts "${opts[@]}" "$W/evil" > "$W/out" 2>&1 || true
check "and none of them comes, whatever is said" [ "$(nodes_of)" = "$before" ]
log migrate accounts "${opts[@]}" "${dumps[@]}"

for d in $people; do check "banned@$d is banned before the end is said" grep -q refused <<<"$(x node1 "banned@$d" "$(pw "banned@$d")" login)"; done

step "report"
t=$SECONDS; migrate report "${opts[@]}" "${dumps[@]}" > "$W/report" 2>&1 && ok=1 || ok=; times+=" report $((SECONDS - t)) s"
sed 's/^/   /' "$W/report"
check "everything is accounted for" [ -n "$ok" ]
step "files"
log migrate files "${opts[@]}" "${dumps[@]}"
QUOTA=$((BIG * 100)) migrate finish >/dev/null
i=0 links=
for s in $SOURCES; do
    i=$((i + 1))
    [ -d "$W/src$i/files" ] || continue
    for d in $(domains_of "$s"); do
        [ "$(last_of "$d")" = "$i" ] || continue      # (ann@ comes from there, and her file)
        case $s in
            ejabberd*) url=http://nginx/$(printf %s "ann@$d" | sha1sum | cut -d' ' -f1)/slot-$d/file.txt ;;
            *) url=http://nginx/file_share/$(python3 -I -c 'import json,sys
print(next(o["slot"] for o in map(json.loads, open(sys.argv[1])) if o["host"] == sys.argv[2]))' "$W/src$i/uploads.jsonl" "upload.$d")/a%20file%20%C3%BC.txt ;;
        esac
        links+="$url upload.$d ann@$d"$'\n'
        # the page's nginx for it, on plain HTTP, its names put to the rig's
        case $s in ejabberd*) k=1 ;; *) k=2 ;; esac
        awk -v k=$k '/^```nginx$/ { n++; b = 1; next } /^```$/ { b = 0 } b && n == k' "$root/docs/migrate-details.md" |
            sed "s/listen .* ssl;/listen 80;/; s/upload\.\(one\|two\)\.example\.org/upload.$d/g; s|/path/to/old-files|/maps|; s|127.0.0.1:5445|node1:5445|; s/<first domain>/$first/; s/old_\(slot\|owner\)/old_\1_${#links}/g
                $([ "$d" = "$first" ] || echo "s|/files/|/files/$d/|")" >> "$W/nginx.conf"
    done
done
if [ -n "$links" ]; then
    chmod -R a+rX "$state/old-files" "$W/nginx.conf" 2>/dev/null || mkdir -p "$state/old-files"
    run nginx -v "$W/nginx.conf:/etc/nginx/conf.d/default.conf:ro,z" -v "$state/old-files:/maps:ro,z" "$NGINX_IMAGE"; sleep 2
    while read -r url host who; do
        check "an old link opens: a file $who sent, at $host" [ "$(client get "$url" "$host")" = "200 the uploaded file" ]
        check "and it lies in the sender's own directory" eval 'box node1 sh -c "find /opt/ejabberd/upload -type f" </dev/null | grep -q "/$(printf %s "$who" | sha1sum | cut -d" " -f1)/"'
    done <<<"${links%$'\n'}"
fi
stop_nodes
start_nodes $(seq "$NODES")
for d in $people; do
    check "idle@$d, who came with more than the quota, keeps it all, and bob@$d has the usual limit" \
        [ "$(for u in idle bob; do box node1 ejabberdctl account_quota_get $u "$d" </dev/null | grep -o '"messages":{[^}]*}' | grep -o '"own":[a-z]*'; done | xargs)" = "own:true own:false" ]
done

last=node$NODES
i=0
for s in $SOURCES; do
    i=$((i + 1))
    for d in $(domains_of "$s"); do
        [ "$(last_of "$d")" = "$i" ] || continue
        step "$d on $last ($s)"
        check "ann signs in with the old password" [ "$(x $last "ann@$d" "$(pw "ann@$d")" login)" = "login: accepted" ]
        check "not with another domain's" grep -q refused <<<"$(x $last "ann@$d" "pw-ann-other" login)"
        check "a non-ASCII name and an escaped one too" eval '[ "$(x $last "юля@$d" "pw-юля-$d" login)" = "login: accepted" ] && [ "$(x $last "d\\27artagnan@$d" "pw-d\\27artagnan-$d" login)" = "login: accepted" ]'
        check "names that are trouble in SQL: an account's, a node's and its item's" eval '[ "$(x $last "per%cent_\\5c@$d" "pw-per%cent_\\5c-$d" login)" = "login: accepted" ] && x $last "ann@$d" "$(pw "ann@$d")" item "ann@$d" "$odd" | grep -qF "item i'"'"'d \\ %s \" "'
        check "an account named admin came along" [ "$(x $last "admin@$d" "$(pw "admin@$d")" login)" = "login: accepted" ]
        [ "$d" = "$first" ] || check "and has no rights by its name" [ "$(rule configure "admin@$d")" = "{ok, deny}" ]
        check "a disabled account does not sign in" grep -q refused <<<"$(x $last "banned@$d" "$(pw "banned@$d")" login)"
        check "who was left out does not either, and the name is closed" eval 'grep -q refused <<<"$(x $last "gone@$d" "$(pw "gone@$d")" login)" && ! box node1 ejabberdctl register gone "$d" x >/dev/null 2>&1'
        out=$(x $last "ann@$d" "$(pw "ann@$d")" roster)
        check "the roster, its names and groups" has "bob@$d|Bob & <Co> \"q\"|both||Friends,Работа" "gone@$d|Gone|both||"
        out=$(x $last "ann@$d" "$(pw "ann@$d")" archive "" 3)
        check "the archive, three a page, awkward text whole" eval 'grep -q "строка.nс \"кавычками\"" <<<"$out" && grep -q "live words" <<<"$out"'
        n=$BIG; case " $shared " in *" $d "*) n=$((BIG + 10)) ;; esac       # (the first source's: fill_source)
        there=$(psql_dst -c "SELECT count(*) FROM archive WHERE username = 'idle' AND server_host = '$d'"); got=
        for _ in $(seq "$READS"); do
            out=$(x $last "idle@$d" "$(pw "idle@$d")" archive "" 500)
            whole=yes; [ "$(wc -l <<<"$out")" = $n ] && [ "$(sed "s/.* //" <<<"$out")" = "$(seq $n)" ] && [ -z "$(cut -d" " -f1 <<<"$out" | sort | uniq -d)" ] || whole=no
            got+=" $(grep -c "message [0-9]*$" <<<"$out")$([ $whole = yes ] || echo "(not whole)")"
            # (a red one is kept: what the client got, the table, the logs)
            [ $whole = yes ] || [ -z "${RED:-}" ] || [ -e "$RED/$d.out" ] || { mkdir -p "$RED"; printf '%s\n' "$out" > "$RED/$d.out"
                box pg pg_dump -U ejabberd -Fc ejabberd > "$RED/$d.dump"; for m in $(seq "$NODES"); do "$ENGINE" logs "$rig-node$m" > "$RED/$d.node$m.log" 2>&1; done; }
        done
        echo "      idle@$d: sent $n, in the database $there, a client got$got"
        check "the large archive: all of it, in order, no id twice" eval '[ "$there" = $n ] && ! grep -q "not whole" <<<"$got"'
        out=$(x $last "bob@$d" "$(pw "bob@$d")" offline)
        check "messages that waited" grep -q "message waiting 1" <<<"$out"
        check "the block list" grep -qx "spam@far.example" <<<"$(x $last "ann@$d" "$(pw "ann@$d")" blocked)"
        check "OMEMO's device list, to a contact" grep -q 31337 <<<"$(x $last "bob@$d" "$(pw "bob@$d")" item "ann@$d" eu.siacs.conversations.axolotl.devicelist)"
        check "bookmarks, to nobody else" eval 'grep -q "error" <<<"$(x $last "bob@$d" "$(pw "bob@$d")" item "ann@$d" urn:xmpp:bookmarks:1)" && grep -q "item open@conference.$d" <<<"$(x $last "ann@$d" "$(pw "ann@$d")" item "ann@$d" urn:xmpp:bookmarks:1)"'
        check "a bookmark with its notification setting" grep -q "notification-settings:1.*autojoin=.true.*on-mention" <<<"$(x $last "ann@$d" "$(pw "ann@$d")" item "ann@$d" urn:xmpp:bookmarks:1)"
        out=$(x $last "bob@$d" "$(pw "bob@$d")" room "open@conference.$d" Bob)
        check "the open room: joined" grep -q "^joined" <<<"$out"
        out=$(x $last "bob@$d" "$(pw "bob@$d")" archive "open@conference.$d" 2)
        check "its history, paged" eval 'grep -q "first in the room" <<<"$out" && grep -q "live in the room" <<<"$out"'
        check "the members' room lets a member in with its password" grep -q "^joined member" <<<"$(x $last "bob@$d" "$(pw "bob@$d")" room "members@conference.$d" Bob 'pass<w>')"
        [ "${s%%:*}" != ejabberd-updated ] || check "so it does with who came to it after the update, and the owner from before is its owner" \
            [ "$(for u in admin ann; do box node1 ejabberdctl get_room_affiliation members "conference.$d" "$u" "$d" </dev/null; done | xargs)" = "member owner" ]
        check "and nobody else" grep -q "refused" <<<"$(x $last "idle@$d" "$(pw "idle@$d")" room "members@conference.$d" Idle 'pass<w>')"
        out=$(x $last "idle@$d" "$(pw "idle@$d")" info "members@conference.$d")
        check "it is members-only and hidden as before" eval 'grep -qx "feature muc_membersonly" <<<"$out" && grep -qx "feature muc_hidden" <<<"$out"'
        if [ "$(cut -c1-8 <<<"$s")" != ejabberd ]; then
            check "nobody can take the name of an account whose password was not there, and read its history" eval '! box node1 ejabberdctl register hollow "$d" x >/dev/null 2>&1 </dev/null'
            out=$(x $last "bob@$d" "$(pw "bob@$d")" archive "open@conference.$d" 50)
            one=$(awk '/first in the room/ { print $1 }' <<<"$out")
            check "a room called Open has not taken the place of open" grep -q "Открытая" <<<"$(box node1 ejabberdctl get_room_options open "conference.$d" </dev/null)"
            check "the rooms of the second address are there, and as quiet as they were" eval 'grep -q "^joined" <<<"$(x $last "ann@$d" "$(pw "ann@$d")" room "still@quiet.$d" Ann)" && box node1 ejabberdctl get_room_options still "quiet.$d" </dev/null | grep "^mam[[:space:]]" | grep -q false'
            check "nobody makes a new one there, and at the main address people do" eval 'grep -q refused <<<"$(x $last "ann@$d" "$(pw "ann@$d")" room "new@quiet.$d" Ann)" && grep -q "^joined" <<<"$(x $last "ann@$d" "$(pw "ann@$d")" room "new@conference.$d" Ann)"'
            check "a reply and a reaction name the first message by its new id" [ "$(grep -c -- "->$one" <<<"$out")" = 2 ]
            read=$(x $last "ann@$d" "$(pw "ann@$d")" archive "" 50 | awk '/кавычками/ { print $1 }')
            check "the read position names its message by the new id" grep -q "id=\"$read\"" <<<"$(x $last "ann@$d" "$(pw "ann@$d")" item "ann@$d" urn:xmpp:mds:displayed:0)"
        fi
        # (rows of the server's own: their numbers are not those that came)
        check "who had no PEP node makes one" eval '[ "$(x $last "idle@$d" "$(pw "idle@$d")" publish urn:example:new one "<n xmlns='"'"'urn:example:n'"'"'/>" open)" = result ] && x $last "bob@$d" "$(pw "bob@$d")" item "idle@$d" urn:example:new | grep -q "^item one"'
        check "and one who had blocked nobody blocks one" eval '[ "$(x $last "idle@$d" "$(pw "idle@$d")" block "new@far.example")" = result ] && [ "$(x $last "idle@$d" "$(pw "idle@$d")" blocked)" = new@far.example ]'
        check "the upgrade to SCRAM-SHA-256, and a sign-in by it" eval '[ "$(x $last "idle@$d" "$(pw "idle@$d")" upgrade)" = "login: accepted" ] && [ "$(x $last "idle@$d" "$(pw "idle@$d")" login256)" = "login: accepted" ]'
    done
done
for d in $shared; do
    step "$d, of two sources"
    check "who is in one of them alone is here, from each" eval '[ "$(x $last "one1@$d" pw login)" = "login: accepted" ] && [ "$(x $last "one$(last_of "$d")@$d" pw login)" = "login: accepted" ]'
    check "nobody's name is closed because the other source's was not taken" [ "$(psql_dst -c "SELECT count(*) FROM tombstones t JOIN users u USING (username, server_host)")" = 0 ]
done
for d in $people; do
    [ "$MANY" != 0 ] || continue
    check "the $MANY more of $d are here, and one of them signs in" eval '[ "$(psql_dst -c "SELECT count(DISTINCT username) FROM users WHERE server_host = \$\$$d\$\$ AND username LIKE \$\$many%\$\$")" = "$MANY" ] && [ "$(x $last "many7@$d" pw login)" = "login: accepted" ]'
done
[ "$HUGE" = 0 ] || check "the archive of $HUGE messages" [ "$(psql_dst -c "SELECT count(*) FROM archive WHERE username = 'talker' AND server_host = '$first'")" = "$HUGE" ]
check "no invitation and no sign-in token came along" [ "$(psql_dst -c "SELECT (SELECT count(*) FROM invite_token) + (SELECT count(*) FROM auth_fast_tokens)")" = 0 ]
check "the first domain's admin is the administrator" [ "$(rule configure "admin@$first")" = "{ok, allow}" ]
step "between the domains"
# (people of two servers were contacts over federation; now both are here)
for d in $people; do
    for o in $(others "$d"); do
        x node1 "bob@$o" "$(pw "bob@$o")" hear 25 > "$W/heard" & hearing=$!
        wait_for 60 grep -q listening "$W/heard"
        out=$(x "$last" "ann@$d" "$(pw "ann@$d")" sees 4)
        check "ann@$d sees her contact bob@$o online" grep -q "^presence bob@$o/" <<<"$out"
        x "$last" "ann@$d" "$(pw "ann@$d")" say "bob@$o" chat "after the move, to $o" >/dev/null
        wait "$hearing" || true
        check "and a message of hers comes to him, once" [ "$(grep -c "^message ann@$d/old after the move, to $o" "$W/heard")" = 1 ]
        check "both archives have what was said before and after" eval '(for who in "ann@$d" "bob@$o"; do [ "$(x $last "$who" "$(pw "$who")" archive "" 100 | grep -c "ann@$d/.*\(before\|after\) the move, to $o")" = 2 ] || exit 1; done)'
        check "he reads her OMEMO devices" grep -q 31337 <<<"$(x "$last" "bob@$o" "$(pw "bob@$o")" item "ann@$d" eu.siacs.conversations.axolotl.devicelist)"
        check "he is a member of her server's room, and reads its history" eval 'grep -q "^joined member" <<<"$(x $last "bob@$o" "$(pw "bob@$o")" room "open@conference.$d" "Bob of $o")" && grep -q "first in the room" <<<"$(x $last "bob@$o" "$(pw "bob@$o")" archive "open@conference.$d" 50)"'
    done
done
if [ "$NODES" -ge 3 ]; then
    step "the cluster: $NODES nodes"
    cluster_has() { [ "$(box "node$1" ejabberdctl list_cluster 2>/dev/null | grep -c ejabberd@)" = "$2" ]; }
    for n in $(seq "$NODES"); do check "node$n lists all $NODES" cluster_has "$n" "$NODES"; done
    for d in $people; do
        bad=0
        for k in $(seq "$LOGINS"); do for n in $(seq "$NODES"); do
            out=$(x "node$n" "ann@$d" "$(pw "ann@$d")" login 2>&1) || true
            [ "$out" = "login: accepted" ] || { bad=$((bad + 1)); echo "      $(date -u +%T) sign-in $k of ann@$d on node$n: ${out:-no word}"; "$ENGINE" logs --since 90s "$rig-node$n" 2>&1 | grep -v "Accepted c2s\|Closing" | sed -n '1,30s/^/        /p' | cut -c1-250 || true; }
        done; done
        check "ann@$d signs in on every node ($((LOGINS * NODES)) times, $bad not)" [ "$bad" = 0 ]
        for who in "idle@$d" "ann@$d"; do
            x node1 "$who" "$(pw "$who")" archive "" 100 > "$W/of1"
            check "the archive of $who is the same from every node" eval '[ -s "$W/of1" ] && (for n in $(seq 2 "$NODES"); do x "node$n" "$who" "$(pw "$who")" archive "" 100 | cmp -s - "$W/of1" || exit 1; done)'
        done
        x node1 "bob@$d" "$(pw "bob@$d")" archive "open@conference.$d" 50 > "$W/of1"
        check "the room's too" eval '[ -s "$W/of1" ] && (for n in $(seq 2 "$NODES"); do x "node$n" "bob@$d" "$(pw "bob@$d")" archive "open@conference.$d" 50 | cmp -s - "$W/of1" || exit 1; done)'
        # three people of a room on three nodes
        x node2 "bob@$d" "$(pw "bob@$d")" stay "open@conference.$d" Bob 25 > "$W/r2" & x node3 "idle@$d" "$(pw "idle@$d")" stay "open@conference.$d" Idle 25 > "$W/r3" &
        wait_for 60 eval 'grep -q listening "$W/r2" && grep -q listening "$W/r3"' || true
        x node1 "ann@$d" "$(pw "ann@$d")" say "open@conference.$d" groupchat "over three nodes" >/dev/null || true
        wait
        check "a room with people of $d on three nodes: each hears the first" eval 'grep -q "over three nodes" "$W/r2" && grep -q "over three nodes" "$W/r3"'
        up=$(client plain upload node1 5223 "idle@$d" "$(pw "idle@$d")" "upload.$d" http://node2:5445 http://node3:5445 http://node1:5445 2>&1 || true)
        check "a file sent through node2 comes from every node" [ "$(grep -c "get through.*200 same" <<<"$up")" = 3 ]
    done
    # each domain's ann writes from one node to the next domain's bob on the next
    set -- $people
    n=0
    for d in $people; do
        n=$((n + 1)); from=$(((n - 1) % NODES + 1)); to=$((n % NODES + 1)); shift; other=${1:-$first}
        x "node$to" "bob@$other" "$(pw "bob@$other")" hear 25 > "$W/heard" & wait_for 60 grep -q listening "$W/heard" || true
        x "node$from" "ann@$d" "$(pw "ann@$d")" say "bob@$other" chat "node$from to node$to" >/dev/null || true
        wait
        check "ann@$d on node$from writes to bob@$other on node$to" grep -q "node$from to node$to" "$W/heard"
    done
    # a node goes and comes back while people write
    other=$(set -- $people; echo "${2:-$1}")
    x node3 "bob@$other" "$(pw "bob@$other")" hear 150 > "$W/heard" & hearing=$!; wait_for 60 grep -q listening "$W/heard" || true
    x node1 "ann@$first" "$(pw "ann@$first")" write "bob@$other" 100 1 > "$W/written" & writing=$!
    sleep 5; "$ENGINE" stop -t 40 "$rig-node2" >/dev/null; "$ENGINE" start "$rig-node2" >/dev/null
    nodes_up 2
    check "node2 stopped and started while ann on node1 writes to bob on node3: back in the cluster" wait_for 60 cluster_has 2 "$NODES"
    wait "$writing" || true; wait "$hearing" || true
    numbers() { grep -o 'number [0-9]*$' | sort | uniq -c | awk '{ print $1 }' | sort | uniq -c | xargs; }
    check "every message came, once" [ "$(numbers < "$W/heard")" = "100 1" ]
    check "and node2 has them all in the archive, once" [ "$(x node2 "bob@$other" "$(pw "bob@$other")" archive "" 100 | numbers)" = "100 1" ]
fi

# (one is none: with several domains mod_muc_mnesia, ejabberd's own, subscribes a supervisor to Mnesia's events, which
# logs what it does not know. The module's worker hears them too, and clears a lost node's rooms of every domain)
logged() { for n in $(seq "$NODES"); do "$ENGINE" logs "$rig-node$n" 2>&1 | grep -A4 '\[error\]' | grep -v 'Supervisor received unexpected message: {mnesia_system_event' || true; done; }
logged > "$W/errors"; errors=$(grep -c '\[error\]' "$W/errors" || true)
check "no error in the nodes' logs" [ "$errors" = 0 ]
[ "$errors" = 0 ] || sed -n 1,40p "$W/errors"

echo "took:$times; $(psql_dst -c "SELECT (SELECT count(DISTINCT (username, server_host)) FROM users) || ' accounts, ' || (SELECT count(*) FROM archive) || ' messages, ' || pg_size_pretty(pg_database_size(current_database()))")"
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
