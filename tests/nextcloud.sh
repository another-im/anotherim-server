#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ
# SPDX-License-Identifier: MPL-2.0
# Nextcloud beside the server (WITH_NEXTCLOUD=1), as an operator makes it: make
# env, certs-selfsigned, make up; then what its people and its operator do,
# over HTTP on the published port with the headers the TLS proxy sends.
#
#   tests/nextcloud.sh [SERVER]     `make test-nextcloud`; ejabberd unless
#                                   prosody or openfire is named. ~6 min
#   BOARD=1 tests/nextcloud.sh      the sign-in, and the one limit with the files sent in chats, alone (SERVER=ejabberd)
#   DRY=1 tests/nextcloud.sh        make env, dns and show alone; no image
#   SHORT=1 tests/nextcloud.sh ...  up, sign in, files of three sizes there and back, and no more
#   SHORT=freed tests/nextcloud.sh ...  up, sign in, a deleted account's name given to somebody else, and no more
#
# IMAGE is the server's, APUSHD_IMAGE apushd's, NEXTCLOUD_SIGNIN_IMAGE what
# make nextcloud-image built. NEXTCLOUD_PORT (32846) is the one port taken,
# on the loopback. KEEP=1 leaves it up. MEASURE=1 also prints what it takes
# with one and with ten people.
#
# Checked: a deployment without the switch has no line of it; refusals; an
# XMPP account signs in with its password, a wrong one, an unknown name, a
# bare name and another domain are refused; ten wrong tries from an address
# end that address's tries and nobody else's, and a client cannot name
# another address itself; the password is in no log and not in the database;
# an upload by WebDAV, past the quota 507, in pieces too; one account's
# quota raised, kept over a restart; what trash and versions take is
# bounded; past NEXTCLOUD_TOTAL uploads are refused and deleting is not; no
# public link, and with ENABLE_NEXTCLOUD_LINKS=1 only with a password and seven
# days; no app store, no list of accounts; an account removed on the XMPP
# server, `ctl.sh off` ends its devices and keeps its files; down and up
# keep all; WITH_NEXTCLOUD=0 and back keep all; usage shows the three numbers.
# The store of the files (RustFS): on no port, reached by Nextcloud alone,
# with no way out and no console; the files are in it and nowhere else, 1 KB,
# 5 MB and 200 MB; a deleted one is gone from it; each container started
# again; the store away; a lost store and a new Nextcloud on an old store
# refused; each container crashed, back by itself; the backup of
# docs/update-backup.md and the restore of docs/nextcloud.md, by their own
# words, over a lost store and where nothing is left; make update.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
SERVER=${1:-ejabberd}
case $SERVER in ejabberd) suffix= ;; *) suffix=-$SERVER ;; esac
IMAGE=${IMAGE:-dev.another.im/another-im/anotherim-server$suffix:latest}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
NEXTCLOUD_SIGNIN_IMAGE=${NEXTCLOUD_SIGNIN_IMAGE:-dev.another.im/another-im/nextcloud-signin:0.1}
NEXTCLOUD_PORT=${NEXTCLOUD_PORT:-32846}
export -n IMAGE APUSHD_IMAGE NEXTCLOUD_SIGNIN_IMAGE NEXTCLOUD_PORT   # make env is given them where the test says so
DOMAIN=files-$SERVER.example.org IP=192.0.2.80
H=cloud.$DOMAIN
state=$root/state/$DOMAIN
project nextcloud-test-$SERVER
cd "$root"
mkdir -p state
tmp=$(mktemp -d)
export DB_DIR=/dev/shm/$COMPOSE_PROJECT_NAME-$$     # this run's alone: a run in another tree clears its own

mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN COMPOSE="$COMPOSE" ENGINE="$ENGINE" 2>&1; }
menv() { mk env IP=$IP SERVER=$SERVER IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" "$@"; }
files() { export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):tests/compose.nextcloud-$SERVER.yaml:$1; }
files_off() { # as files, with the part off
    export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):tests/compose.nextcloud-$SERVER.yaml
    sed '/^  nextcloud/,$d' $rig > "$tmp/rig.yaml"; sed -i "s|- \./|- $root/|" "$tmp/rig.yaml"; COMPOSE_FILE=$COMPOSE_FILE:$tmp/rig.yaml
}
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
ctl() { COMPOSE="$COMPOSE" ENGINE="$ENGINE" components/nextcloud/ctl.sh "$DOMAIN" "$@" 2>&1; }
quota() { COMPOSE="$COMPOSE" ENGINE="$ENGINE" scripts/quota.sh "$DOMAIN" "$@" 2>&1; }
line() { grep -qxF "$2" "$state/$1"; }
matches() { grep -qE -- "$1" <<<"$out"; }
wipe() {
    local d
    for d in "$state" "$DB_DIR"; do [ ! -e "$d" ] || rm -rf "$d" 2>/dev/null || "$ENGINE" unshare rm -rf "$d"; done
}
cleanup() {
    [ ! -f "$tmp/info.xml" ] || cp "$tmp/info.xml" components/nextcloud/app/anotherim/appinfo/info.xml
    rm -rf "$tmp"
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: project $COMPOSE_PROJECT_NAME, $state, $DB_DIR"; return; fi
    [ "${DRY:-0}" = 1 ] || [ ! -f "$state/compose.env" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    wipe
}
[ "${DRY:-0}" = 1 ] || project_free
on_exit cleanup
exec 9> "$root/state/.nextcloud-test-lock" && flock -n 9 || { echo "another run of tests/nextcloud.sh is going on"; trap - EXIT; exit 1; }
[ "${DRY:-0}" != 1 ] || ENGINE=$here/compat/engine
wipe

# --- make env, dns, show
out=$(menv)
check "without the switch make env does not speak of it" eval '! matches "[Nn]extcloud|cloud\.$DOMAIN"'
check "without the switch no file has a word of it" eval '! grep -rqi "nextcloud\|cloud\.$DOMAIN" "$state"'
out=$(mk dns IP=$IP; COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env") $COMPOSE --env-file "$state/compose.env" config 2>&1 | sed "s#$COMPOSE_PROJECT_NAME##g; s#$root##g")     # (their names may have the word)
check "nor make dns, nor compose: no record, container, image, port or volume" eval 'matches "^_xmpp-client" && matches "ejabberd|prosody|openfire" && ! matches "[Nn]extcloud|rustfs|cloud\.$DOMAIN|^cloud"'
out=$(menv WITH_NEXTCLOUD=1 || true)
if grep -q '^awaits=' components/nextcloud/component; then
    check "WITH_NEXTCLOUD=yes alone is not available yet, and nothing is written" eval 'matches "WITH_NEXTCLOUD=yes is not available yet" && [ ! -e "$state/nextcloud" ] && ! grep -qi nextcloud "$state/compose.env"'
else
    check "WITH_NEXTCLOUD=yes alone takes the released sign-in program" line compose.env NEXTCLOUD_SIGNIN_IMAGE=dev.another.im/another-im/nextcloud-signin:0.1
fi
wipe; menv >/dev/null
on=(WITH_NEXTCLOUD=1 NEXTCLOUD_SIGNIN_IMAGE="$NEXTCLOUD_SIGNIN_IMAGE" NEXTCLOUD_PORT=$NEXTCLOUD_PORT)
for s in NEXTCLOUD_QUOTA=5G NEXTCLOUD_QUOTAS=ann=5G NEXTCLOUD_TOTAL=0 ENABLE_NEXTCLOUD_LINKS=maybe \
    NEXTCLOUD_PORT=x NEXTCLOUD_PORT=5445 TLS_CA_BUNDLE=/dev/null; do
    out=$(menv "${on[@]}" "$s" || true)
    check "$s is refused and writes nothing" eval 'matches "make env: ${s%%=*}" && [ ! -e "$state/nextcloud" ]'
done
out=$(menv "${on[@]}" WITH_WEB=1 NEXTCLOUD_PORT=5446 || true)
check "the web client's port is refused too" eval 'matches "make env: NEXTCLOUD_PORT and WEB_PORT" && [ ! -e "$state/nextcloud" ]'
mk certs-selfsigned >/dev/null
out=$(menv "${on[@]}" TLS_CA_BUNDLE="$state/ca.pem" QUOTA_FILES=10M NEXTCLOUD_TOTAL=300M NEXTCLOUD_KEEP_FREE=1G)
sed 's/^/      /' <<<"$out"
check "make env says experimental" matches 'files \(Nextcloud, experimental\)'
check "the passwords are the owner's alone" eval \
    '[ "$(cd "$state/nextcloud" && stat -c %a admin-password env db.env ../s3/nextcloud.env . | xargs)" = "600 600 600 600 700" ]'
s3key() { sed -n 's/^S3_SECRET=//p' "$state/s3/nextcloud.env"; }
s3key=$(s3key)
check "it brings the store, whose backup is the only protection" eval '[ ${#s3key} = 40 ] && matches "RustFS.*whose only protection is your backup" && grep -q "components/rustfs/compose.yaml:components/nextcloud/rustfs.yaml" "$state/compose.env"'
check "the CA file has no key" eval 'grep -q CERTIFICATE "$state/tls-ca/ca.pem" && ! grep -q PRIVATE "$state/tls-ca/ca.pem"'
admin=$(cat "$state/nextcloud/admin-password")
menv >/dev/null
check "a second make env keeps the choices and the password" eval \
    'line nextcloud/env QUOTA_FILES=10485760 && grep -q "^TLS_CA_SUM=." "$state/compose.env" && [ "$(cat "$state/nextcloud/admin-password")" = "$admin" ] && [ "$(s3key)" = "$s3key" ]'
printf 'KEYNAME\nits-secret\n' > "$tmp/key"
out=$(menv S3_ENDPOINT=https://s3.example.com NEXTCLOUD_S3_BUCKET=their-files NEXTCLOUD_S3_KEY_FILE="$tmp/key")
check "a store elsewhere: no RustFS, and its cron has a way out to it" eval '! grep -q "rustfs" "$state/compose.env" && grep -q "components/nextcloud/s3.yaml" "$state/compose.env" && line s3/nextcloud.env S3_BUCKET=their-files'
menv S3_ENDPOINT= >/dev/null; s3key=$(s3key)
menv QUOTA_FILES=unlimited >/dev/null; check "QUOTA_FILES=unlimited is no limit here too" line nextcloud/env QUOTA_FILES=none
menv QUOTA_FILES=0 >/dev/null; check "and 0 nothing at all" line nextcloud/env QUOTA_FILES=0
menv QUOTA_FILES=10M >/dev/null
out=$(mk dns IP=$IP)
check "make dns has cloud.<domain>" matches "^cloud +IN A +$IP"
out=$(mk show)
check "make show names it" matches 'NEXTCLOUD: files with Nextcloud \(experimental\)'
if [ "${DRY:-0}" = 1 ] && [ $SERVER = ejabberd ]; then      # (the others have no cluster; live: tests/nextcloud-cluster.sh)
    wipe; mkdir "$tmp/up"; here_=(ENABLE_CLUSTER=1 CLUSTER_NODE=10.0.0.1 CLUSTER_NODES="10.0.0.1 10.0.0.2" SQL_HOST=10.0.0.9 UPLOAD_DIR="$tmp/up")
    out=$(menv "${on[@]}" "${here_[@]}" || true); check "in a cluster: not with RustFS, which one host has alone" matches 'ENABLE_CLUSTER=yes: the hosts share one store'
    out=$(menv "${on[@]}" "${here_[@]}" S3_ENDPOINT=https://s3.example.com NEXTCLOUD_S3_BUCKET=their-files NEXTCLOUD_S3_KEY_FILE="$tmp/key")
    check "with a store elsewhere it runs here, and its sign-in program alone is told the nodes" eval 'grep -q "components/nextcloud/compose.yaml" "$state/compose.env" && line compose.env NEXTCLOUD_ASKS=nodes:5222 &&
        [ "$(sed -n "/^services:/,\$p" "$state/compose.nodes.yaml" | xargs)" = "services: nextcloud-signin: extra_hosts: - nodes:10.0.0.1 - nodes:10.0.0.2" ]'
    out=$(menv ENABLE_CLUSTER_PARTS=0); check "with ENABLE_CLUSTER_PARTS=0 not on this host, whose server has the board all the same" eval '! grep -q "components/nextcloud/compose.yaml" "$state/compose.env" && [ -d "$tmp/up/.board/used/cloud" ] &&
        grep -q "components/nextcloud/ejabberd.yaml:components/nextcloud/ejabberd-cluster.yaml" "$state/compose.env" && grep -qxF "FILES_BOARD=$tmp/up/.board" "$state/compose.env" && grep -q "^PARTS_ELSEWHERE=.*nextcloud" "$state/compose.env"'
    out=$(ctl usage || true); check "and ctl.sh says where" matches 'runs on another host of the cluster'
fi
if [ "${DRY:-0}" = 1 ]; then [ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"; exit $fail; fi

# --- up
case $SERVER in
ejabberd)
    register() { compose exec -T ejabberd ejabberdctl register "$1" $DOMAIN "$2" >/dev/null; }
    unregister() { compose exec -T ejabberd ejabberdctl unregister "$1" $DOMAIN >/dev/null; }
    free() { compose exec -T ejabberd ejabberdctl remove_tombstone "$1" $DOMAIN; }
    ready() { compose exec -T ejabberd ejabberdctl status >/dev/null 2>&1; } ;;
prosody)
    register() { compose exec -T prosody prosodyctl shell user create "$1@$DOMAIN" "$2" >/dev/null; }
    unregister() { compose exec -T prosody prosodyctl shell user delete "$1@$DOMAIN" >/dev/null; }
    free() { compose exec -T prosody prosodyctl shell tombstones free "$1@$DOMAIN"; }
    ready() { grep -q "$DOMAIN" <<<"$(compose exec -T prosody prosodyctl shell host list 2>/dev/null)"; } ;;
openfire)
    register() { compose exec -T openfire openfirectl register "$1" "$2" >/dev/null; }
    unregister() { compose exec -T openfire openfirectl unregister "$1" >/dev/null; }
    free() { compose exec -T openfire openfirectl free "$1"; }
    ready() { compose exec -T openfire openfirectl status >/dev/null 2>&1; } ;;
esac
mkdir -p "$DB_DIR/xmpp" "$DB_DIR/nextcloud"
rig=tests/compose.nextcloud.yaml
files $rig
# req CLIENT-ADDRESS CURL-ARG...: a request as the TLS proxy passes it on; the status in $code, the body in $tmp/body
req() {
    local from=$1; shift
    code=$(curl -s -m 300 -o "$tmp/body" -D "$tmp/head" -w '%{http_code}' -H "Host: $H" -H "X-Forwarded-For: $from" \
        -H 'X-Forwarded-Proto: https' "$@" || true)
}
U=http://127.0.0.1:$NEXTCLOUD_PORT
dav() { local u=$1 pw=$2 m=$3 p=$4; shift 4; req 203.0.113.1 -u "$u@$DOMAIN:$pw" -X "$m" "$U/remote.php/dav/files/$u@$DOMAIN/$p" "$@"; }
ocs() { local m=$1 p=$2; shift 2; req 203.0.113.1 -X "$m" -H 'OCS-APIRequest: true' "$U/ocs/v2.php/$p?format=json" "$@"; }
is() { [ "$code" = "$1" ] || { echo "      HTTP $code, not $1: $(head -c 300 "$tmp/body" | tr '\n' ' ')"; return 1; }; }
nc_ready() { req 203.0.113.1 "$U/status.php"; [ "$code" = 200 ] && grep -q '"installed":true,"maintenance":false' "$tmp/body"; }
up() {
    compose up -d >"$tmp/up" 2>&1 || { cat "$tmp/up"; exit 1; }
    wait_for 180 ready || { compose logs --tail 30 $SERVER; exit 1; }
    grep -q components/nextcloud "$state/compose.env" || return 0
    wait_for 400 nc_ready || { echo "Nextcloud did not start"; compose logs --tail 60 nextcloud nextcloud-signin; exit 1; }
}
t0=$(date +%s); up
echo "      first start: $(($(date +%s) - t0)) s"
PW='correct horse "é" 7'
register ann "$PW"; register bob "bob's own"

# --- the store of the files
ncsql() { compose exec -T nextcloud-db psql -qAt -U nextcloud nextcloud -c "$1"; }
id_of() { ncsql "select fileid from oc_filecache f join oc_storages s on s.numeric_id = f.storage where s.id = 'object::user:$1@$DOMAIN' and path = 'files/$2'"; }
in_store() { [ -n "$1" ] && compose exec -T rustfs test -e "/data/nextcloud/urn:oid:$1/xl.meta"; }
# what a program says of a person's files (state/<domain>/files): board DIRECTORY NAME prints it, with a third word is it that
board() {
    local n; n=$(printf %s "$2@$DOMAIN" | od -An -tx1 | tr -d ' \n')
    n=$(as_root readlink "$state/files/$1/$n" 2>/dev/null || echo missing)      # (a link that leads nowhere: its target is the number)
    [ $# = 3 ] || { echo "$n"; return; }
    [ "$n" = "$3" ]
}
slots() { local at=upload; [ $SERVER != openfire ] || at=httpfileupload; out=$(xmpp_client "container:$(compose ps -q $SERVER)" slots localhost 5223 "$1@$DOMAIN" "$2" $at.$DOMAIN http://localhost:5445 "${@:3}" 2>&1 || true); sed 's/^/      /' <<<"$out"; }
sizes() {
    local n id
    head -c 1024 /dev/urandom > "$tmp/1k"; head -c 5000000 /dev/urandom > "$tmp/5m"; head -c 200000000 /dev/urandom > "$tmp/200m"
    quota set ann files 400M >/dev/null
    for n in 1k 5m 200m; do
        dav ann "$PW" PUT size-$n.bin -T "$tmp/$n"; check "ann uploads $n" is 201
        dav ann "$PW" GET size-$n.bin; check "and gets it back whole" eval 'is 200 && cmp -s "$tmp/$n" "$tmp/body"'
        check "it is an object in the store" in_store "$(id_of ann size-$n.bin)"
    done
    check "and Nextcloud's own directory has no file of anybody" eval \
        '[ -z "$(compose exec -T nextcloud find /var/www/data -type f -size +100k)" ]'
}

# --- one limit with the files sent in chats (10 MiB each; lib/Board.php, mod_account_quota_board)
M=1048576
one_limit() {
    local a b n
    register uma uma-pass; register vic vic-pass
    slots uma uma-pass $((3 * M))
    check "uma sends 3 MiB in a chat" has "3145728: put 201"
    check "of which nobody is told while she has nothing in Nextcloud" board used/chat uma missing
    dav uma uma-pass PROPFIND ''; check "she signs in to Nextcloud" is 207
    check "within a minute it knows her 3 MiB" wait_for 75 board used/chat uma 3145728
    head -c $((6 * M)) /dev/urandom > "$tmp/m6"; head -c $((2 * M)) /dev/urandom > "$tmp/m2"
    dav uma uma-pass PUT six.bin -T "$tmp/m6"; check "6 MiB there fit" is 201
    check "and are told at once" board used/cloud uma 6291456
    dav uma uma-pass PUT two.bin -T "$tmp/m2"; check "2 MiB more do not: 507, though Nextcloud alone has 6 of 10" is 507
    slots uma uma-pass $((2 * M)) $M 1
    check "nor in a chat, to the byte, and it says where they are" has "1048576: put 201" \
        "2097152: error resource-constraint wait (Your storage for files on this server is full (10 MiB: chats 3 MiB, Nextcloud 6 MiB))" \
        "1: error resource-constraint wait (Your storage for files on this server is full (10 MiB: chats 4 MiB, Nextcloud 6 MiB))"
    dav uma uma-pass PUT one.txt -d x; check "full: not a byte in Nextcloud (0 is 0 there, not \"no limit\")" is 507
    out=$(quota get uma); sed 's/^/      /' <<<"$out"
    check "quota.sh has the parts" matches '"files":\{"limit":10485760,"own":false,"used":10485760,"chats":4194304,"cloud":6291456\}'
    # room made on one side is room on the other
    dav uma uma-pass DELETE six.bin; check "she deletes the 6 MiB in Nextcloud" is 204
    slots uma uma-pass $((5 * M)); check "at once there is room in a chat" has "5242880: put 201"
    out=$(quota set uma files 20M); check "a limit of her own" matches '"files":\{"limit":20971520,"own":true'
    dav uma uma-pass PUT six.bin -T "$tmp/m6"; check "holds in Nextcloud at once" is 201
    out=$(quota set uma files unlimited); check "unlimited too" board limit uma none
    dav uma uma-pass PUT more.bin -T "$tmp/m6"; check "in Nextcloud as well" is 201
    dav uma uma-pass DELETE more.bin
    slots uma uma-pass $M; out=$(quota set uma files 20M)
    check "and what came without a limit counts under the next" eval 'matches "\"chats\":10485760," && board used/chat uma 10485760'
    out=$(quota set uma files 0); dav uma uma-pass PUT one.txt -d x; check "and 0" is 507
    out=$(quota reset uma files); check "the default again" board limit uma missing
    # who may write what
    check "Nextcloud can write nothing of the server's" eval '! compose exec -T nextcloud sh -c "touch /board/used/chat/x || touch /board/limit/x || touch /board/x" 2>/dev/null'
    check "nor the server of Nextcloud's" eval '! compose exec -T $SERVER sh -c "touch /board/used/cloud/x || touch /board/x" 2>/dev/null'
    # either side away: the other goes on by its last number (uma: 10 MiB in chats, 6 in Nextcloud)
    compose stop nextcloud nextcloud-cron >/dev/null 2>&1
    slots uma uma-pass 1; check "Nextcloud away: what she has there counts on" matches "chats 10 MiB, Nextcloud 6 MiB"
    slots vic vic-pass $M; check "and others send as ever" has "1048576: put 201"
    compose start nextcloud nextcloud-cron >/dev/null 2>&1; wait_for 120 nc_ready || :
    # (Nextcloud keeps the number it shows for five minutes, and has just begun anew)
    dav uma uma-pass PROPFIND '' -H 'Depth: 0' -d '<d:propfind xmlns:d="DAV:"><d:prop><d:quota-available-bytes/></d:prop></d:propfind>'
    out=$(cat "$tmp/body"); check "it is back: her programs are shown no room" matches 'quota-available-bytes>0<'
    dav vic vic-pass PROPFIND ''; check "vic signs in" is 207
    check "his chat's 1 MiB is known" wait_for 75 board used/chat vic $M
    # (by a device's own password: the chat password asks the chat server each time)
    ocs GET core/getapppassword -u "vic@$DOMAIN:vic-pass" -H 'User-Agent: phone'; local app; app=$(grep -oE '"apppassword":"[^"]+' "$tmp/body" | cut -d'"' -f4)
    compose stop $SERVER >/dev/null 2>&1
    dav vic "$app" PUT six.bin -T "$tmp/m6"; check "the chat server away: who is signed in stores what fits" is 201
    head -c $((4 * M - 1)) /dev/urandom > "$tmp/m4"      # (Nextcloud leaves the last free byte free)
    dav vic "$app" PUT four.bin -T "$tmp/m4"; check "and no more: his chats count on" is 507
    # numbers lost or spoilt while it is away
    n=$(printf %s "vic@$DOMAIN" | od -An -tx1 | tr -d ' \n')
    as_root sh -c "ln -sfn spoilt '$state/files/used/chat/$n'; rm -f '$state/files/limit/'*"
    dav vic "$app" PUT four.bin -T "$tmp/m4"; check "what is not known refuses nobody" is 201
    dav vic "$app" DELETE four.bin
    compose start $SERVER >/dev/null 2>&1; wait_for 180 ready
    check "at its start the server puts its numbers right" wait_for 75 board used/chat vic $M
    # nor can one in Nextcloud's place hold the server up: a pipe, and a link to what never ends
    as_root sh -c "rm '$state/files/used/cloud/$n'; mkfifo '$state/files/used/cloud/$n'"; slots vic vic-pass 1
    check "a pipe in place of a number: the server does not wait at it" has "1: put 201"
    as_root sh -c "rm '$state/files/used/cloud/$n'; ln -s /dev/zero '$state/files/used/cloud/$n'"; slots vic vic-pass 1
    check "nor reads where a link leads" has "1: put 201"
    as_root sh -c "ln -sfn 5 '$state/files/used/cloud/$n'"
    compose exec -T -u www-data nextcloud php /var/www/html/cron.php >/dev/null 2>&1
    job=$(compose exec -T -u www-data nextcloud php /var/www/html/occ background-job:list --class='OCA\Anotherim\Job\Measure' --output=json | grep -oE '"id":"?[0-9]+' | grep -oE '[0-9]+')
    compose exec -T -u www-data nextcloud php /var/www/html/occ background-job:execute --force-execute "$job" >/dev/null 2>&1 || :
    check "and Nextcloud its own at each run of cron" board used/cloud vic 6291456
    # Nextcloud's list too long, then not to be read: nobody is taken for gone, nobody for new
    quota set vic files 20M >/dev/null; local d=$state/files/used/cloud
    register pia pia-pass
    as_root perl -e 'symlink 1, "$ARGV[0]/flood$_" for 1 .. 50001' "$d"; dav pia pia-pass PROPFIND ''; sleep 75
    slots vic vic-pass 1; check "50,001 names more in Nextcloud's list: chats go on" has "1: put 201"
    check "who was on the board still is, with a limit of his own" eval 'board limit vic 20971520 && ! board used/chat vic missing'
    check "and who came meanwhile is not yet" board used/chat pia missing
    check "said in the log, once" [ "$(compose logs --no-log-prefix $SERVER 2>&1 | grep -c 'Not every name')" = 1 ]
    as_root find "$d" -name 'flood*' -delete
    check "they are gone: she is told of too" wait_for 75 board used/chat pia 0
    as_root chmod 0700 "$d"; sleep 75
    slots vic vic-pass 1; check "the list not to be read at all: chats go on" has "1: put 201"
    check "and he is still there" eval 'board limit vic 20971520 && ! board used/chat vic missing'
    as_root chmod 0755 "$d"; quota reset vic files >/dev/null
    # a file in a folder she shares is hers, whoever put it there
    register wyn wyn-pass; dav wyn wyn-pass PROPFIND ''; dav wyn wyn-pass MKCOL common
    ocs POST apps/files_sharing/api/v1/shares -u "wyn@$DOMAIN:wyn-pass" -d path=/common -d shareType=0 -d "shareWith=vic@$DOMAIN" -d permissions=31
    dav vic vic-pass PUT common/two.bin -T "$tmp/m2"; check "vic puts 2 MiB into wyn's folder" is 201
    compose exec -T -u www-data nextcloud php /var/www/html/occ background-job:execute --force-execute "$job" >/dev/null 2>&1 || :
    check "they are wyn's" eval 'board used/cloud wyn 2097152 && board used/cloud vic 6291456'
    # both at once
    register xen xen-pass; dav xen xen-pass PROPFIND ''; wait_for 75 board used/chat xen 0
    dav xen xen-pass PUT six.bin -T "$tmp/m6" & a=$!
    slots xen xen-pass $((6 * M)); wait $a || :
    a=$(board used/chat xen) b=$(board used/cloud xen)
    echo "      6 MiB to both at once, of 10: $a in chats, $b in Nextcloud"
    slots xen xen-pass $((5 * M)); check "then no 5 MiB more go into a chat" matches "is full"
    head -c $((5 * M)) /dev/urandom > "$tmp/m5"; dav xen xen-pass PUT five.bin -T "$tmp/m5"; check "nor into Nextcloud" is 507
    # the operator deletes files sent in chats
    register zoe zoe-pass; dav zoe zoe-pass PROPFIND ''; slots zoe zoe-pass $((8 * M))
    dav zoe zoe-pass PUT four.bin -T "$tmp/m4"; check "zoe has 8 MiB in chats: 4 more do not fit in Nextcloud" is 507
    case $SERVER in ejabberd) up_dir=/opt/ejabberd/upload ;; prosody) up_dir=/var/lib/prosody ;; openfire) up_dir=/var/lib/openfire/uploads ;; esac
    if [ $SERVER != prosody ]; then     # (Prosody goes by its entries' time, tests/upload-quota.sh)
        compose exec -T $SERVER find $up_dir -type f -size +7M -size -9M -exec touch -d '3 days ago' {} +
        out=$(quota files zoe 2 --delete); sed 's/^/      /' <<<"$out"
        check "quota.sh files zoe 2 --delete: Nextcloud knows it at once" eval 'matches "\"deleted\":true" && board used/chat zoe 0'
        dav zoe zoe-pass PUT four.bin -T "$tmp/m4"; check "and there they fit" is 201
    fi
    # an account with files on both sides goes, and its name to somebody else
    quota set zoe files 50M >/dev/null; slots zoe zoe-pass $((2 * M)); echo "      zoe: $(quota get zoe)"
    unregister zoe; dav zoe zoe-pass PROPFIND ''
    check "an account deleted: nothing more may be stored for it" eval 'wait_for 10 board limit zoe 0 && board used/chat zoe 0'
    YES=1 ctl delete zoe >/dev/null
    check "deleted in Nextcloud too: its numbers go" eval 'board used/cloud zoe missing && wait_for 75 board used/chat zoe missing && board limit zoe missing'
    out=$(free zoe 2>&1 || true); sed 's/^/      freed: /' <<<"$out" | cut -c1-200
    register zoe new-zoe; out=$(quota get zoe); sed 's/^/      /' <<<"$out"
    check "the name is somebody else's: no file of hers counts, nor her limit" matches '"files":\{"limit":10485760,"own":false,"used":0'
    dav zoe new-zoe PROPFIND ''; check "the new zoe signs in to Nextcloud" is 207
    check "and has nothing there, in both" eval 'wait_for 75 board used/chat zoe 0 && board used/cloud zoe 0 && board limit zoe missing'
    out=$(cat "$tmp/body"); check "nor sees a file of hers" eval '! matches "four.bin"'
    # one whose files in Nextcloud were left there
    unregister uma
    check "one deleted here alone: limit 0 for who is still signed in" eval 'wait_for 10 board limit uma 0 && board used/chat uma 0'
    # the store's own limit is twice NEXTCLOUD_TOTAL
    out=$(compose exec -T rustfs sh -c 'printf "user = \"%s:%s\"\naws-sigv4 = \"aws:amz:us-east-1:s3\"\n" "$RUSTFS_ACCESS_KEY" "$RUSTFS_SECRET_KEY" | curl -s -K - http://127.0.0.1:9000/rustfs/admin/v3/quota/nextcloud')
    echo "      $out"; check "the bucket has its limit" matches '"quota":629145600'
    out=$(compose logs --no-log-prefix $SERVER nextcloud 2>&1 | grep -iE 'mod_account_quota_board|Anotherim.Board|Cannot write' | grep -v 'Not every name' || true); sed 's/^/      /' <<<"$out"
    check "no error of it in the logs" [ -z "$out" ]
}

# the web page: the sign-in form's token and cookies; the cookies go by hand,
# since they are for https alone and curl speaks plain HTTP in the proxy's place
cookies() { tr -d '\r' < "$tmp/head" | sed -n 's/^[Ss]et-[Cc]ookie: \([^;]*\).*/\1/p'; }
webin() { # webin USER PASSWORD: the form sent; where it leads in $where, the cookies in $jar
    local rt
    req 203.0.113.2 "$U/index.php/login"; jar=$(cookies | tac | sort -u -t= -k1,1 | paste -sd';' -)
    rt=$(grep -oE 'data-requesttoken="[^"]*"' "$tmp/body" | head -1 | cut -d'"' -f2)
    req 203.0.113.2 -H "Cookie: $jar" -H "Origin: https://$H" --data-urlencode "user=$1" --data-urlencode "password=$2" \
        --data-urlencode "requesttoken=$rt" "$U/index.php/login"
    jar=$( { cookies | tac; tr ';' '\n' <<<"$jar"; } | sort -s -u -t= -k1,1 | paste -sd';' -)
    where=$(tr -d '\r' < "$tmp/head" | sed -n 's/^[Ll]ocation: //p')
}

# --- a deleted account's name, freed and given to somebody else: not the files with it
freed_name() {
    [ -s "$tmp/5m" ] || { head -c 1024 /dev/urandom > "$tmp/1k"; head -c 5000000 /dev/urandom > "$tmp/5m"; }
    register una "una's own"; dav una "una's own" PUT secret.txt -T "$tmp/1k"; check "una has a file" is 201
    unas=$(id_of una secret.txt)
    given() { unregister una; wait_for 90 eval 'free una >/dev/null 2>&1' || echo "      the name is not free"; register una "$1"; }
    stores() { # (a deleted account's limit is 0 until the board's next round, a minute at most: mod_account_quota_board)
        local t=$SECONDS pw=$1 file=$2
        wait_for 75 eval 'dav una "$pw" PUT "$file" -T "$tmp/1k"; [ "$code" != 507 ]' || :; echo "      there is room after $((SECONDS - t)) s"
    }
    nothing_of_unas() { # what the new person can try; each is refused, in words, and none is a wrong password
        dav una "$1" PROPFIND ''; check "$2: refused" is 503
        check "  in words" grep -q "files of an earlier account" "$tmp/body"
        dav una "$1" GET secret.txt; check "  no file" eval 'is 503 && ! cmp -s "$tmp/1k" "$tmp/body"'
        dav una "$1" PUT secret.txt -T "$tmp/5m"; check "  nothing written over it" eval 'is 503 && in_store "$unas"'
        ocs GET core/getapppassword -u "una@$DOMAIN:$1" -H 'User-Agent: phone'; check "  no password for a device" eval '! grep -q "\"apppassword\":\"" "$tmp/body"'
        webin "una@$DOMAIN" "$1"; check "  nor by the web page, which says why" eval '[ "$code" = 503 ] && grep -q "files of an earlier account" "$tmp/body" && grep -q "Whoever runs this server" "$tmp/body"'
    }
    given "una's own"
    nothing_of_unas "una's own" "somebody new with the same password, at once"
    given "new una's"
    dav una "una's own" PROPFIND ''; check "the old password after the name was given away, at once: wrong" is 401
    nothing_of_unas "new una's" "somebody new with a password of their own"
    check "Nextcloud's log says what the operator can do" eval 'grep -q "ctl.sh DOMAIN same NAME" <<<"$(compose logs --no-log-prefix nextcloud 2>&1; compose exec -T nextcloud sh -c "cat /var/www/data/nextcloud.log 2>/dev/null")"'
    ctl same una >/dev/null; dav una "new una's" GET secret.txt; check "ctl.sh same una, the same person: the file is there" eval 'is 200 && cmp -s "$tmp/1k" "$tmp/body"'
    dav una "new una's" GET secret.txt; check "and stays so" is 200
    stores "new una's" more.txt; check "and stores more" is 201
    given "third una's"; dav una "third una's" GET secret.txt; check "same is for one time: the next one is refused" is 503
    # the deletion killed in the middle: a trigger holds it where the files' records go, after Nextcloud took una off its list
    ncsql "create function hold() returns trigger language plpgsql as 'begin perform pg_sleep(600); return null; end';
        create trigger hold before delete on oc_filecache for each statement execute function hold()" >/dev/null
    YES=1 ctl delete una >"$tmp/deleting" 2>&1 &
    wait_for 60 eval '[ "$(ncsql "select count(*) from oc_anotherim_users where uid = '"'una@$DOMAIN'"'")" = 0 ]' || { echo "      una is still on the list"; cat "$tmp/deleting"; }
    dav una "third una's" GET secret.txt; check "while una is being deleted: the new person is told to come later" eval 'is 503 && grep -q "are being deleted" "$tmp/body"'
    compose exec -T nextcloud sh -c 'for p in /proc/[0-9]*; do tr "\0" " " < $p/cmdline 2>/dev/null | grep -q "^php .*anotherim:delete" && kill -9 ${p#/proc/}; done; true'
    wait $! && echo "      the deletion was not killed: $(cat "$tmp/deleting")"
    ncsql "select pg_terminate_backend(pid) from pg_stat_activity where pid <> pg_backend_pid() and wait_event = 'PgSleep'; drop trigger hold on oc_filecache; drop function hold()" >/dev/null
    dav una "third una's" PROPFIND ''; check "the deletion killed in the middle: still so" eval 'is 503 && grep -q "are being deleted" "$tmp/body"'
    dav una "third una's" PUT mine.txt -T "$tmp/1k"; check "  nothing written among the old files" is 503
    webin "una@$DOMAIN" "third una's"; check "  nor by the web page" eval '[ "$code" = 503 ] && grep -q "are being deleted" "$tmp/body"'
    out=$(YES=1 ctl delete una); check "ctl.sh delete una again goes on with it" matches 'broke off, going on.*' ; check "  to its end" matches 'is deleted, files and all'
    check "  the old file is out of the store" eval '! in_store "$unas"'
    dav una "third una's" PROPFIND ''; check "and the new person comes in" eval 'is 207 && ! grep -q secret.txt "$tmp/body"'
    stores "third una's" mine.txt; check "and has files of their own" is 201
    out=$(YES=1 ctl delete nobody-here); check "ctl.sh delete of a name with nothing here says so" matches 'has nothing here'
    ncsql "insert into oc_preferences (userid, appid, configkey, configvalue) values ('cut-off@$DOMAIN', 'anotherim', 'account_mark', 'X')" >/dev/null
    register cut-off "cut off's"; dav cut-off "cut off's" PROPFIND ''; check "notes of a name without files, from a sign-in cut off: refused" is 503
    out=$(YES=1 ctl delete cut-off); check "  ctl.sh delete forgets them" matches 'what was noted of the name is gone'
    dav cut-off "cut off's" PROPFIND ''; check "  and the name is free" is 207
    # the rules, one sign-on's too, with stand-ins for Nextcloud's classes
    compose exec -T nextcloud sh -c 'cat > /tmp/owner.php' < tests/nextcloud-owner.php
    out=$(compose exec -T -u www-data nextcloud sh -c 'php /tmp/owner.php "$(php /var/www/html/occ app:getpath anotherim)/lib"' 2>&1 || true); sed 's/^ok   /      ok/' <<<"$out"
    check "whose files they are, by the rules (tests/nextcloud-owner.php)" eval '[ "$(grep -c "^ok" <<<"$out")" -ge 44 ] && ! grep "^FAIL" <<<"$out" >/dev/null'
    # the one command for all of it (docs/accounts.md)
    register ivo "ivo's own"; dav ivo "ivo's own" PUT his.txt -T "$tmp/1k"; check "ivo has a file" is 201
    local ivos; ivos=$(id_of ivo his.txt); unregister ivo
    out=$(COMPOSE=$COMPOSE ENGINE=$ENGINE scripts/free-name.sh "$DOMAIN" ivo --yes 2>&1) || out="$out (exit $?)"; sed 's/^/      /' <<<"$out"
    check "scripts/free-name.sh ivo: his files go" eval 'matches "ivo@$DOMAIN is deleted, files and all" && ! matches "exit [1-9]" && ! in_store "$ivos"'
    register ivo "new ivo's"; dav ivo "new ivo's" PROPFIND ''; check "  and the next ivo is in at once, with nothing of his" eval 'is 207 && ! grep -q his.txt "$tmp/body"'
    # six first sign-ins at once make one mark: every later one is let in
    register nina "nina's own"; rm -f "$tmp"/nina.*
    for i in $(seq 6); do curl -s -m 60 -o /dev/null -w '%{http_code}\n' -H "Host: $H" -H "X-Forwarded-For: 203.0.113.7$i" -H 'X-Forwarded-Proto: https' \
        -u "nina@$DOMAIN:nina's own" -X PROPFIND "$U/remote.php/dav/files/nina@$DOMAIN/" > "$tmp/nina.$i" & done; wait
    echo "      six at once: $(cat "$tmp"/nina.* | xargs)"
    dav nina "nina's own" PUT hers.txt -T "$tmp/1k"; check "six first sign-ins at once, then she stores" is 201
    dav nina "nina's own" GET hers.txt; check "and has it" is 200
    check "the marks are in the dump of docs/update-backup.md: a restore brings them back" eval \
        '[ "$(compose exec -T postgres sh -c "pg_dump -U \"\$POSTGRES_USER\" -d \"\$POSTGRES_DB\"" | grep -c "account-mark")" -ge 3 ]'
}

# --- signing in
req 203.0.113.1 "$U/index.php/login"
check "the sign-in page is there" is 200
check "with HSTS, a content policy, no sniffing" eval \
    'grep -qi "^strict-transport-security: max-age=15552000" "$tmp/head" && grep -qi "^content-security-policy:" "$tmp/head" && grep -qi "^x-content-type-options: nosniff" "$tmp/head"'
check "and no way to ask for a new password there" eval '! grep -qi "lost password\|Forgot password" "$tmp/body"'
dav ann "$PW" PROPFIND ''
check "ann signs in with her XMPP address and password" is 207
if [ "${BOARD:-0}" = 1 ]; then
    one_limit
    [ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"; exit $fail
fi
if [ "${SHORT:-0}" != 0 ]; then     # 1: the store alone; freed: a name given away alone
    if [ "$SHORT" = freed ]; then freed_name; else sizes; fi
    [ $fail = 0 ] || compose logs --tail 40 nextcloud rustfs
    [ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"; exit $fail
fi
webin "Ann@$DOMAIN" "$PW"
echo "      after the form: $code $where"
check "and on the web page, the name's case aside: on to her files" eval '[ "$code" = 303 ] && [[ $where == *apps/files* ]]'
req 203.0.113.2 -H "Cookie: $jar" "$U/index.php/apps/files/"
check "which are shown to her" eval 'is 200 && grep -q "data-user=\"ann@$DOMAIN\"" "$tmp/body"'
webin "ann@$DOMAIN" wrong
check "a wrong password on the web page goes back to the form" eval '[ "$code" = 303 ] && [[ $where == *login* ]]'
req 203.0.113.3 -u "ann@$DOMAIN:wrong" -X PROPFIND "$U/remote.php/dav/files/ann@$DOMAIN/"
check "a wrong password by WebDAV is refused" is 401
req 203.0.113.3 -u "nobody@$DOMAIN:x" -X PROPFIND "$U/remote.php/dav/files/nobody@$DOMAIN/"
check "a name nobody has is refused" is 401
req 203.0.113.3 -u "ann:$PW" -X PROPFIND "$U/remote.php/dav/files/ann@$DOMAIN/"
check "the bare name is not the address: refused" is 401
req 203.0.113.3 -u "ann@elsewhere.example.org:$PW" -X PROPFIND "$U/remote.php/dav/files/ann@$DOMAIN/"
check "another domain: refused" is 401
register o_x o-x-pass; req 203.0.113.3 -u "o+x@$DOMAIN:o-x-pass" -X PROPFIND "$U/remote.php/dav/files/o+x@$DOMAIN/"
check "a name with a character Nextcloud cannot take: refused, and its log says why" eval \
    'is 401 && grep -q "an address Nextcloud cannot take" <<<"$(compose logs --no-log-prefix nextcloud 2>&1)"'
req 203.0.113.3 -u "admin:$admin" "$U/ocs/v2.php/cloud/users/ann@$DOMAIN?format=json" -H 'OCS-APIRequest: true'
check "Nextcloud's own administrator signs in with the password of the state folder" is 200
req 203.0.113.3 -u "ann@$DOMAIN:$PW" "$U/ocs/v2.php/cloud/users?format=json" -H 'OCS-APIRequest: true'
check "ann may not list the accounts" is 403

# --- guessing: xmppcheck's count by the visitor's address (its log names it)
signin_log() { compose logs --no-log-prefix nextcloud-signin 2>&1; }
check "xmppcheck was told the visitor's address, not the proxy's" eval 'grep -q "client=203.0.113.3 " <<<"$(signin_log)"'
# Nextcloud itself slows an address down more with each wrong try (up to 25 s each)
ask() { # ask ADDRESS NAME PASSWORD ...: xmppcheck, as Nextcloud asks it; an answer a line
    compose exec -T -u www-data nextcloud php -r '
        for ($i = 1; $i < $argc; $i += 3) {
            $c = curl_init("http://xmppcheck/check");
            curl_setopt_array($c, [CURLOPT_UNIX_SOCKET_PATH => "/run/anotherim/ask/socket", CURLOPT_RETURNTRANSFER => 1, CURLOPT_POSTFIELDS =>
                implode("\t", [trim(file_get_contents("/run/anotherim/signin-token")), $argv[$i + 1], $argv[$i], $argv[$i + 2]])]);
            curl_exec($c); echo curl_getinfo($c, CURLINFO_RESPONSE_CODE), "\n";
        }' -- "$@"
}
register gus "gus's own"
for i in $(seq 10); do out=$(ask 198.51.100.7 "gus@$DOMAIN" "guess$i"); done
out=$(ask 198.51.100.7 "gus@$DOMAIN" "gus's own")
check "after ten wrong tries from an address the right password is refused there too" matches '^403$'
check "without asking the server" eval 'grep "client=198.51.100.7 " <<<"$(signin_log)" | tail -1 | grep "too many wrong tries from this address" >/dev/null'
out=$(ask 198.51.100.200 "gus@$DOMAIN" "gus's own")
check "and taken from another" matches '^200$'
# a server that counts by address too (Openfire: 100) sees one address for all of Nextcloud
register hal "hal's own"; many=()
for a in $(seq 11); do for i in $(seq 10); do many+=(192.0.2.$a "nobody$a-$i@$DOMAIN" "guess$i"); done; done
out=$(ask "${many[@]}" | sort | uniq -c | xargs); echo "      110 wrong tries from 11 addresses: $out"
out=$(ask 192.0.2.200 "hal@$DOMAIN" "hal's own")
check "110 wrong tries from 11 addresses shut nobody else out" matches '^200$'
out=$(ask 198.51.100.200 "bob@$DOMAIN" "bob's own")
check "somebody else is not held up" matches '^200$'
req '198.51.100.99, 203.0.113.44' -u "bob@$DOMAIN:no" -H 'X-Real-IP: 198.51.100.98' -X PROPFIND "$U/remote.php/dav/files/bob@$DOMAIN/"
check "a client that names an address itself is counted by its own" eval \
    'signin_log | tail -1 | grep "client=203.0.113.44 " >/dev/null'
out=$(compose exec -T -u www-data nextcloud curl -s -o /dev/null -w '%{http_code}' --unix-socket /run/anotherim/ask/socket -d 'x	y	z	w' http://xmppcheck/check)
check "xmppcheck answers nobody without the token" matches '^401$'

# an old device repeats its one wrong password: Nextcloud's own count is not to shut out who sits behind the same address
register ida "ida's own"; register jon "jon's own"
as() { req "$1" -u "$2@$DOMAIN:$3" -X PROPFIND "$U/remote.php/dav/files/$2@$DOMAIN/"; }
for i in $(seq 40); do as 203.0.113.61 ida "the old one"; done
check "a device with an old password, 40 times: refused each time, as a wrong password" is 401
as 203.0.113.61 jon "jon's own"; check "and somebody else behind its address signs in" is 207
as 203.0.113.61 ida "ida's own"; check "and so does its owner" is 207
# the chat server away: no answer is not a wrong password
register kim "kim's own"; compose stop $SERVER >/dev/null 2>&1; codes=
for i in $(seq 13); do as 203.0.113.62 kim "kim's own"; codes="$codes $code"; done
check "the chat server away: the right password is told to come later, not that it is wrong ($(xargs -n1 <<<"$codes" | sort | uniq -c | xargs))" eval '[ "$(xargs -n1 <<<"$codes" | sort -u)" = 503 ]'
webin "kim@$DOMAIN" "kim's own"; check "on the web page too" is 503
compose start $SERVER >/dev/null 2>&1; wait_for 180 ready
wait_for 60 eval 'as 203.0.113.62 kim "kim'"'"'s own"; [ "$code" = 207 ]' || :
check "it is back: she signs in, from the same address" is 207
# ejabberd with its database away says so by itself (its patch 23)
if [ "$SERVER" = ejabberd ]; then
    register mia "mia's own"; compose stop postgres >/dev/null 2>&1; compose exec -T ejabberd ejabberdctl clear_cache >/dev/null 2>&1 || true; codes=
    for i in $(seq 3); do as 203.0.113.62 mia "mia's own"; codes="$codes $code"; done
    check "ejabberd's database away: somebody new is told to come later, not that the password is wrong ($(xargs <<<"$codes"))" eval '[ "$(xargs -n1 <<<"$codes" | sort -u)" = 503 ]'
    as 203.0.113.62 kim "kim's own"; check "and so is who signed in just before: nothing is answered from memory" is 503
    compose start postgres >/dev/null 2>&1
    wait_for 120 eval 'as 203.0.113.62 mia "mia'"'"'s own"; [ "$code" = 207 ]' || :
    check "it is back: she signs in" is 207
fi
# an e-mail is what somebody wrote down, and no address of an account
ocs PUT "cloud/users/jon@$DOMAIN" -u "jon@$DOMAIN:jon's own" -d key=email -d "value=lea@$DOMAIN"
check "jon writes another's address down as his e-mail" is 200
found() { ocs GET "apps/files_sharing/api/v1/sharees" -G -d "search=$1@$DOMAIN" -d itemType=file -d shareType=0 -u "kim@$DOMAIN:kim's own"; }
found lea; check "and who looks for that address does not find him" eval 'is 200 && ! grep -q "jon@" "$tmp/body"'
found jon; check "though he is found by his own" eval 'is 200 && grep -q "jon@$DOMAIN" "$tmp/body"'

# --- files and the quota (10 MB each)
head -c 6000000 /dev/urandom > "$tmp/six"
dav ann "$PW" PUT six.bin -T "$tmp/six"; check "ann uploads 6 MB" is 201
dav ann "$PW" GET six.bin; check "and gets them back whole" eval 'is 200 && cmp -s "$tmp/six" "$tmp/body"'
dav ann "$PW" PUT more.bin -T "$tmp/six"; check "6 MB more are past her 10: 507" is 507
out=$(cat "$tmp/body"); check "with the reason" matches 'Insufficient'
dav ann "$PW" PUT unknown.bin -T - < "$tmp/six"
check "nor without saying the size: 411" is 411
pieces() { # pieces USER PASSWORD [CURL-ARG...]: twice 6 MB in pieces, then joined
    local u=$1 pw=$2 b=$U/remote.php/dav/uploads/$1@$DOMAIN/p$RANDOM; shift 2
    local a=(-u "$u@$DOMAIN:$pw" -H "Destination: https://$H/remote.php/dav/files/$u@$DOMAIN/joined.bin")
    req 203.0.113.1 "${a[@]}" "$@" -X MKCOL "$b"; codes=$code
    req 203.0.113.1 "${a[@]}" "$@" -T "$tmp/six" "$b/00001"; codes="$codes $code"
    req 203.0.113.1 "${a[@]}" "$@" -T "$tmp/six" "$b/00002"; codes="$codes $code"
    req 203.0.113.1 "${a[@]}" "$@" -X MOVE "$b/.file"; codes="$codes $code"
}
pieces ann "$PW" -H 'OC-Total-Length: 12000000'
echo "      in pieces, the size said: $codes"; check "in pieces, the size said: refused at the first" eval '[[ $codes != *20[14] ]] && [[ $codes == *507* ]]'
pieces ann "$PW"
echo "      in pieces, the size not said: $codes"; check "in pieces, the size not said: refused when joined" eval '[[ $codes == *507 ]]'
out=$(quota set ann files 30M); sed 's/^/      /' <<<"$out"
dav ann "$PW" PUT more.bin -T "$tmp/six"; check "quota.sh set ann files 30M: now they fit" is 201
compose restart nextcloud >/dev/null 2>&1; wait_for 120 nc_ready || :
out=$(ctl usage ann); check "also when Nextcloud alone is started again" matches '"files":\{"limit":31457280,"own":true' && dav ann "$PW" PROPFIND '' && is 207
dav bob "bob's own" PUT six.bin -T "$tmp/six"; dav bob "bob's own" PUT more.bin -T "$tmp/six"
check "bob's is as before" is 507
register cyd cyd-pass
quota set cyd files 0 >/dev/null; dav cyd cyd-pass PROPFIND ''
check "a limit of 0 set before the first sign-in is known within a minute" wait_for 75 board limit cyd 0
dav cyd cyd-pass PUT a.txt -d hello; check "nothing is stored then" is 507
quota reset cyd files >/dev/null; dav cyd cyd-pass PUT a.txt -d hello
check "and reset gives it back" is 201
# trash and versions
for i in 1 2 3 4; do dav bob "bob's own" DELETE six.bin; dav bob "bob's own" PUT six.bin -T "$tmp/six"; done
for i in 1 2 3 4; do head -c 5000000 /dev/urandom > "$tmp/v"; dav bob "bob's own" PUT six.bin -T "$tmp/v"; done
# Nextcloud's web side may hold a setting for three seconds: the measure too
cron() { compose exec -T -u www-data nextcloud php /var/www/html/occ background-job:execute --force-execute "$1" >/dev/null 2>&1 || echo "      (occ background-job:execute: exit $?)"; sleep 4; }
out=$(ctl usage bob); sed 's/^/      /' <<<"$out"
bobs_mb() { ncsql "select (coalesce(sum(size), 0) / 1000000)::int from oc_filecache f join oc_storages s on s.numeric_id = f.storage join oc_mimetypes m on m.id = f.mimetype where s.id = 'object::user:bob@$DOMAIN' and m.mimetype <> 'httpd/unix-directory'"; }
bobs=$(bobs_mb)
echo "      bob, with 10 MB and 8 times 5 or 6 MB written: $bobs MB in the store"
compose exec -T -u www-data nextcloud php /var/www/html/cron.php >/dev/null 2>&1
bobs=$(bobs_mb); echo "      and once cron has run: $bobs MB"
check "trash and versions do not outgrow the quota: under twice of it" eval '[ "$bobs" -lt 20 ]'
check "usage shows the archive and the uploads beside" eval 'matches "\"messages\":" && matches "\"files\":"'

one_limit

# --- everything together
head -c 60000000 /dev/zero > "$tmp/big"
quota set ann files 400M >/dev/null
for i in 1 2 3 4 5; do dav ann "$PW" PUT big$i.bin -T "$tmp/big"; done
job=$(compose exec -T -u www-data nextcloud php /var/www/html/occ background-job:list --class='OCA\Anotherim\Job\Measure' --output=json | grep -oE '"id":"?[0-9]+' | grep -oE '[0-9]+')
cron "$job"
dav ann "$PW" PUT onemore.txt -d x
check "past NEXTCLOUD_TOTAL nothing more is stored: 507" is 507
out=$(cat "$tmp/body"); check "with the reason" matches 'NEXTCLOUD_TOTAL'
out=$(ctl usage); sed 's/^/      /' <<<"$out"
check "usage says it" matches 'uploads are refused'
check "and Nextcloud's log" eval 'grep -q "uploads are refused" <<<"$(compose logs --no-log-prefix nextcloud nextcloud-cron 2>&1; compose exec -T -u www-data nextcloud php /var/www/html/occ background-job:execute --force-execute $job 2>&1)"'
for i in 1 2 3 4 5; do dav ann "$PW" DELETE big$i.bin; done
check "but deleting works" is 204
req 203.0.113.1 -u "ann@$DOMAIN:$PW" -X DELETE "$U/remote.php/dav/trashbin/ann@$DOMAIN/trash"
cron "$job"; dav ann "$PW" PUT onemore.txt -d x
check "and makes room" is 201

# --- the disk: what an upload will take is counted before it comes, with what others are bringing
# KEEP_FREE is set a gigabyte under what is free at this moment
tight() { compose exec -T -u www-data nextcloud php -r 'file_put_contents("/var/www/html/config/zzz-test.config.php", "<?php \$CONFIG = [\"anotherim\" => [\"domain\" => \"$argv[1]\", \"total\" => \"300M\", \"keep_free\" => \"" . (int)(disk_free_space("/var/www/data") - 1e9) . "\"]];");' -- $DOMAIN; }
truncate -s 900M "$tmp/huge"; truncate -s 300M "$tmp/half"
tight; dav ann "$PW" PUT small.txt -d x; check "a gigabyte above NEXTCLOUD_KEEP_FREE a small file is taken" is 201
tight; dav ann "$PW" PUT huge.bin -T "$tmp/huge"; out=$(cat "$tmp/body")
check "and one that would go below it is refused before it comes" eval 'is 507 && matches NEXTCLOUD_KEEP_FREE'
tight
curl -s -o /dev/null --limit-rate 5M -m 60 -H "Host: $H" -H 'X-Forwarded-For: 203.0.113.1' -u "ann@$DOMAIN:$PW" -T "$tmp/half" "$U/remote.php/dav/files/ann@$DOMAIN/half1.bin" & slow=$!
sleep 5; dav ann "$PW" PUT half2.bin -T "$tmp/half"; out=$(cat "$tmp/body")
check "two at once that fit alone and not together: the second is refused" eval 'is 507 && matches NEXTCLOUD_KEEP_FREE'
kill $slow; wait $slow 2>/dev/null || :
wait_for 30 eval 'tight; dav ann "$PW" PUT half3.txt -d x; [ "$code" = 201 ]' || :
check "the first broken off: its share is given back" is 201
compose exec -T nextcloud rm /var/www/html/config/zzz-test.config.php
for i in small.txt half3.txt; do dav ann "$PW" DELETE $i; done

# --- links
link() { ocs POST apps/files_sharing/api/v1/shares -u "ann@$DOMAIN:$PW" -d path=/six.bin -d shareType=3 "$@"; }
link -d 'password=Long-enough-3x'
check "no public link, ENABLE_NEXTCLOUD_LINKS being 0" eval '[ "$code" = 403 ] || [ "$code" = 404 ]'
mk env IP=$IP ENABLE_NEXTCLOUD_LINKS=1 >/dev/null; files $rig; up
link; check "ENABLE_NEXTCLOUD_LINKS=1: a link without a password is refused" eval '[ "$code" -ge 400 ]'
link -d 'password=Long-enough-3x'; check "with one it is made" is 200
until=$(grep -oE '"expiration":"[0-9-]+' "$tmp/body" | cut -d'"' -f4) ; url=$(grep -oE '"token":"[A-Za-z0-9]+' "$tmp/body" | cut -d'"' -f4)
check "for seven days" eval '[ "$until" = "$(TZ=UTC date -d "+7 days" +%F)" ] || [ "$until" = "$(TZ=UTC date -d "+8 days" +%F)" ]'; echo "      until $until"
link -d 'password=Long-enough-3x' -d expireDate=2030-01-01; check "not for longer" eval '[ "$code" -ge 400 ]'
req 203.0.113.9 "$U/public.php/dav/files/$url/"
check "the link without its password gives nothing" eval '[ "$code" = 401 ] || [ "$code" = 404 ]'
req 203.0.113.9 -u "anonymous:Long-enough-3x" -H 'X-Requested-With: XMLHttpRequest' "$U/public.php/dav/files/$url/"
check "and with it the file" eval 'is 200 && cmp -s "$tmp/six" "$tmp/body"'
dav ann "$PW" PROPFIND ''; check "the restart kept ann's files and sign-in" eval 'is 207 && grep -q six.bin "$tmp/body" && grep -q onemore "$tmp/body"'
out=$(ctl usage ann); check "and her own quota" matches '"limit":419430400,"own":true'

# --- the store: files of three sizes, who reaches it, what a deletion leaves
sizes
rustfs=$(compose ps -q rustfs)
check "the store has no port on the host" eval '[ -z "$("$ENGINE" port "$rustfs")" ]'
check "and no way out: no default route" eval '! compose exec -T rustfs grep -qE "^[^ 	]+	00000000	0*[1-9A-F]" /proc/net/route'
check "its web console is off" eval '! compose exec -T nextcloud curl -s -o /dev/null -m 5 http://rustfs:9001/'
ip=$("$ENGINE" inspect --format "{{(index .NetworkSettings.Networks \"${COMPOSE_PROJECT_NAME}_s3-nextcloud\").IPAddress}}" "$rustfs")
at() { compose exec -T "$1" sh -c 'exec 3<>"/dev/tcp/$1/9000"' sh "$ip" 2>/dev/null || compose exec -T "$1" bash -c 'exec 3<>"/dev/tcp/$1/9000"' bash "$ip" 2>/dev/null; }
check "Nextcloud reaches it" at nextcloud
check "the XMPP server does not" eval '! at $SERVER'
nets() { "$ENGINE" inspect --format '{{range $n, $_ := .NetworkSettings.Networks}}{{$n}} {{end}}' "$(compose ps -q "$1")" | tr ' ' '\n' | sed "s/^${COMPOSE_PROJECT_NAME}_//" | sort | xargs; }
echo "      networks: nextcloud: $(nets nextcloud); cron: $(nets nextcloud-cron); db: $(nets nextcloud-db); rustfs: $(nets rustfs); signin: $(nets nextcloud-signin); $SERVER: $(nets $SERVER)"
check "Nextcloud is not on the server's network, the sign-in program on no other" eval \
    '[ "$(nets nextcloud)" = "nextcloud nextcloud-inside s3-nextcloud" ] && [ "$(nets nextcloud-db)" = nextcloud-inside ] && [ "$(nets nextcloud-cron)" = "nextcloud-inside s3-nextcloud" ] && [ "$(nets rustfs)" = "rustfs s3-nextcloud" ] && [ "$(nets nextcloud-signin)" = default ]'
check "and does not know the server by its name" eval '! compose exec -T nextcloud getent hosts $SERVER'
reach() { # reach SERVICE PORT: from Nextcloud, by address
    local a; a=$("$ENGINE" inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$(compose ps -q "$1")" | xargs)
    [ -n "$a" ] && compose exec -T nextcloud timeout 5 bash -c 'exec 3<>"/dev/tcp/$1/$2"' bash "$a" "$2" 2>/dev/null
}
check "nor reach its client port or its database by address" eval '! reach $SERVER 5222 && ! reach postgres 5432'
check "(while it does reach its own database that way)" reach nextcloud-db 5432
# a stranger's form: PHP would store its files before anybody is asked who that is
truncate -s 200M "$tmp/form"; req 203.0.113.50 -F "f=@$tmp/form" "$U/index.php/login" & slow=$!
most=0; for _ in $(seq 20); do n=$(compose exec -T nextcloud du -sm /tmp 2>/dev/null | cut -f1); [ "${n:-0}" -le $most ] || most=$n; kill -0 $slow 2>/dev/null || break; done; wait $slow || :
echo "      a stranger's form of 200 MB: at most $most MB of it stored"
check "a stranger's form is not stored" eval '[ $most -le 70 ]'
s3code() { compose exec -T nextcloud curl -s -o /dev/null -w '%{http_code}' "$@" 'http://rustfs:9000/nextcloud?list-type=2'; }
check "without the key it says nothing" eval '[ "$(s3code)" = 403 ]'
check "nor with RustFS's well-known one" eval '[ "$(s3code --aws-sigv4 aws:amz:us-east-1:s3 -u rustfsadmin:rustfsadmin)" = 403 ]'
big=$(id_of ann size-200m.bin)
dav ann "$PW" DELETE size-200m.bin; check "ann deletes the 200 MB" is 204
check "they are in her trash, so in the store" in_store "$big"
req 203.0.113.1 -u "ann@$DOMAIN:$PW" -X DELETE "$U/remote.php/dav/trashbin/ann@$DOMAIN/trash"
check "her trash emptied: gone from the store" eval '! in_store "$big"'
used=$(compose exec -T rustfs du -sm /data | cut -f1); echo "      the store's volume: $used MB"
check "and their room is free again" eval '[ "$used" -lt 150 ]'

# --- each container again, and the store away
for c in rustfs nextcloud-db nextcloud-cron nextcloud nextcloud-signin; do
    compose restart $c >/dev/null 2>&1; wait_for 120 nc_ready
    wait_for 60 eval 'dav ann "$PW" GET size-5m.bin; [ "$code" = 200 ]' || :
    check "$c started again: the file is whole" eval 'is 200 && cmp -s "$tmp/5m" "$tmp/body"'
done
crash() { # crash SERVICE: its first process killed, and nobody starts it again but the engine
    local id was; id=$(compose ps -q "$1"); was=$("$ENGINE" inspect --format '{{.State.StartedAt}}' "$id")
    if [ "$ENGINE" = podman ]; then podman unshare kill -9 "$("$ENGINE" inspect --format '{{.State.Pid}}' "$id")"
    else sudo kill -9 "$("$ENGINE" inspect --format '{{.State.Pid}}' "$id")"; fi
    wait_for 60 eval '[ "$("$ENGINE" inspect --format "{{.State.Running}} {{.State.StartedAt}}" "'"$id"'")" != "true '"$was"'" ]' || :
}
for c in nextcloud-signin nextcloud rustfs nextcloud-db; do
    register new-$c new-pass; crash $c; sleep 3
    # somebody new: her own password may be in xmppcheck's memory
    wait_for 120 eval 'dav new-$c new-pass PROPFIND ""; [ "$code" = 207 ]' || :
    check "$c crashed: somebody new signs in" is 207
    wait_for 60 eval 'dav ann "$PW" GET size-5m.bin; [ "$code" = 200 ]' || :
    check "$c crashed: it is back by itself and the file is whole" eval 'is 200 && cmp -s "$tmp/5m" "$tmp/body"'
done
compose stop rustfs >/dev/null 2>&1
t0=$(date +%s); dav ann "$PW" PROPFIND ''; echo "      the store away: the list of files HTTP $code after $(($(date +%s) - t0)) s"
t0=$(date +%s); dav ann "$PW" GET size-5m.bin; got=$code; echo "      a file HTTP $code after $(($(date +%s) - t0)) s"
t0=$(date +%s); dav ann "$PW" PUT away.bin -T "$tmp/1k"; echo "      an upload HTTP $code after $(($(date +%s) - t0)) s: $(tr '\n' ' ' < "$tmp/body" | head -c 300)"
check "the store away: a file is not given and an upload not taken, both with an error" eval '[ "$got" -ge 500 ] && [ "$code" -ge 400 ]'
req 203.0.113.2 "$U/index.php/login"; echo "      the sign-in page HTTP $code"
compose start rustfs >/dev/null 2>&1; wait_for 60 eval 'dav ann "$PW" GET size-5m.bin; [ "$code" = 200 ]' || :
check "it is back: the file is whole" eval 'is 200 && cmp -s "$tmp/5m" "$tmp/body"'
dav ann "$PW" GET away.bin; check "and the upload that failed left no file" is 404
dav ann "$PW" PUT away.bin -T "$tmp/1k"; check "which can be sent again" is 201

# --- what is not asked of the world, and the password's traces
out=$(ctl occ config:system:get has_internet_connection; ctl occ config:system:get appstoreenabled; ctl occ app:list)
check "no internet, no app store, no usage survey" eval 'matches "^false" && ! grep -qE "survey_client|updatenotification|nextcloud_announcements" <<<"$(sed "/Disabled/,\$d" <<<"$out")"'
compose logs --no-log-prefix > "$tmp/logs" 2>&1
compose exec -T nextcloud-db pg_dump -U nextcloud nextcloud > "$tmp/dump"
check "the passwords and the store's key are in no log and not in Nextcloud's database" eval \
    '[ -s "$tmp/dump" ] && ! grep -qF -e "correct horse" -e "bob'"'"'s own" -e cyd-pass -e "$s3key" "$tmp/logs" "$tmp/dump"'
out=$(compose exec -T nextcloud-db psql -qAt -U nextcloud nextcloud -c "select count(*), count(password) from oc_authtoken")
echo "      sessions, and those with a (sealed) password kept: $out"
check "no session has kept one, sealed either" eval '[[ $out != 0\|* ]] && [[ $out == *\|0 ]]'

# --- a stolen password: what `off` ends stays ended after `on`
register dan "dan's own"
ocs GET core/getapppassword -u "dan@$DOMAIN:dan's own" -H 'User-Agent: thief'
app=$(grep -oE '"apppassword":"[^"]+' "$tmp/body" | cut -d'"' -f4)
webin "dan@$DOMAIN" "dan's own"; dans=$jar
dav dan "$app" PROPFIND ''; check "a device of dan's signs in with a password of its own" is 207
ctl off dan >/dev/null; ctl on dan >/dev/null; sleep 11   # Nextcloud keeps a device's password in memory for ten seconds
dav dan "$app" PROPFIND ''; check "off and on: that password is gone for good (401)" is 401
req 203.0.113.2 -H "Cookie: $dans" "$U/index.php/apps/files/"; check "and so is the browser's session" eval '[ "$code" != 200 ]'
dav dan "dan's own" PROPFIND ''; check "and dan signs in anew" is 207

# --- the account's end
ocs GET core/getapppassword -u "bob@$DOMAIN:bob's own" -H 'User-Agent: phone'
app=$(grep -oE '"apppassword":"[^"]+' "$tmp/body" | cut -d'"' -f4)
dav bob "$app" PROPFIND ''; check "bob's phone signs in with a password of its own" is 207
ocs POST apps/files_sharing/api/v1/shares -u "bob@$DOMAIN:bob's own" -d path=/six.bin -d shareType=3 -d 'password=Long-enough-3x'
url=$(grep -oE '"token":"[A-Za-z0-9]+' "$tmp/body" | cut -d'"' -f4)
get_link() { req 203.0.113.9 -u "anonymous:Long-enough-3x" -H 'X-Requested-With: XMLHttpRequest' "$U/public.php/dav/files/$url/"; }
get_link; check "and he has a link" is 200
unregister bob
dav bob "bob's own" PROPFIND ''; check "bob gone from the XMPP server: his password no longer signs in, at once" is 401
dav bob "$app" PROPFIND ''; echo "      his phone meanwhile: HTTP $code"
out=$(ctl off bob); dav bob "$app" PROPFIND ''
# 503, Account disabled, while Nextcloud has the device's password in memory (ten seconds); then it is gone: 401
echo "      his phone then: HTTP $code"
check "ctl.sh off bob: nor does his phone" eval '[ "$code" = 503 ] || [ "$code" = 401 ]'
get_link; check "and his link is shut" eval '[ "$code" = 404 ] || [ "$code" = 401 ]'
bobs=$(id_of bob six.bin)
check "his files are there" in_store "$bobs"
YES=1 ctl delete bob >/dev/null
check "ctl.sh delete bob: they are gone" eval '[ -n "$bobs" ] && ! in_store "$bobs"'

freed_name

if [ "${MEASURE:-0}" = 1 ]; then
    mem() { local c; for c in nextcloud nextcloud-cron nextcloud-db rustfs nextcloud-signin $SERVER; do
        printf '      %-18s %s\n' $c "$("$ENGINE" stats --no-stream --format '{{.MemUsage}}' "$(compose ps -q $c)")"; done; }
    compose restart nextcloud >/dev/null 2>&1; wait_for 120 nc_ready; dav ann "$PW" PROPFIND ''; sleep 60
    echo "      one person, a minute idle:"; mem
    for i in $(seq 10); do register u$i pass-$i; done
    for r in 1 2 3; do for i in $(seq 10); do dav u$i pass-$i PROPFIND '' ; dav u$i pass-$i PUT six.bin -T "$tmp/six"; done & done
    wait
    echo "      ten people, just after uploads, three requests at a time:"; mem; sleep 60; echo "      a minute later:"; mem
    # a program that sends the chat password with every request: each one asks the chat server (xmppcheck -cache 0)
    ocs GET core/getapppassword -u "ann@$DOMAIN:$PW" -H 'User-Agent: phone'; app=$(grep -oE '"apppassword":"[^"]+' "$tmp/body" | cut -d'"' -f4)
    many() { # many PASSWORD REQUESTS AT-ONCE
        seq "$2" | xargs -P "$3" -I{} curl -s -m 60 -o /dev/null -w '%{http_code} %{time_total}\n' -H "Host: $H" -H 'X-Forwarded-For: 203.0.113.80' \
            -H 'X-Forwarded-Proto: https' -u "ann@$DOMAIN:$1" -X PROPFIND -H 'Depth: 0' "$U/remote.php/dav/files/ann@$DOMAIN/" | sort -k2n > "$tmp/many"
        echo "$2 requests, $3 at once: $(cut -d' ' -f1 "$tmp/many" | sort | uniq -c | xargs), median $(sed -n "$(($2 / 2))p" "$tmp/many" | cut -d' ' -f2) s, slowest $(tail -n 1 "$tmp/many" | cut -d' ' -f2) s"
    }
    for w in "300 1" "400 8" "400 32"; do
        echo "      a device's own password: $(many "$app" $w)"
        t0=$(date +%s); echo "      the chat password:       $(many "$PW" $w), $(($(date +%s) - t0)) s in all"
        check "nobody is refused for signing in often ($w)" eval '[ "$(cut -d" " -f1 "$tmp/many" | sort -u)" = 207 ]'
    done
    echo "      the program and the empty database:"
    compose exec -T nextcloud du -shx /var/www/html; compose exec -T nextcloud-db du -sh /var/lib/postgresql/data
fi

# --- off and back, the documented way
compose down >/dev/null 2>&1
mk env IP=$IP WITH_NEXTCLOUD=0 >/dev/null
check "WITH_NEXTCLOUD=0: no file of it in compose.env" eval '! grep -qi nextcloud "$state/compose.env"'
files_off
compose up -d >/dev/null 2>&1; wait_for 180 ready
check "the server runs without it" eval 'ready && ! grep -q nextcloud <<<"$(compose ps --format "{{.Service}}")"'
compose down >/dev/null 2>&1
mk env IP=$IP WITH_NEXTCLOUD=1 NEXTCLOUD_SIGNIN_IMAGE="$NEXTCLOUD_SIGNIN_IMAGE" >/dev/null; files $rig
check "WITH_NEXTCLOUD=1 again: its settings are as before" eval \
    'line compose.env NEXTCLOUD_PORT=$NEXTCLOUD_PORT && line nextcloud/env NEXTCLOUD_LINKS=1'
up
dav ann "$PW" GET six.bin
check "ann signs in and her file is whole" eval 'is 200 && cmp -s "$tmp/six" "$tmp/body"'

# --- a newer version of our app, as a later tree has it
# ; an update cut short, which leaves the maintenance mode on; and an app that a newer tree wants off, beside one the
# administrator turned on
ctl occ app:enable dashboard >/dev/null; ctl occ app:enable photos >/dev/null
ctl occ config:app:set anotherim switched_off --value "$(ctl occ config:app:get anotherim switched_off | sed 's/ photos//')" >/dev/null
ctl occ maintenance:mode --on >/dev/null
cp components/nextcloud/app/anotherim/appinfo/info.xml "$tmp/info.xml"
sed -i 's#<version>[0-9.]*</version>#<version>0.9.9</version>#' components/nextcloud/app/anotherim/appinfo/info.xml
compose restart nextcloud >/dev/null 2>&1 || :; wait_for 200 nc_ready || :
dav ann "$PW" GET six.bin
check "a newer app of ours: Nextcloud takes it at its start and goes on" eval 'is 200 && cmp -s "$tmp/six" "$tmp/body" && [ "$(ctl occ config:app:get anotherim installed_version)" = 0.9.9 ]'
check "and out of the maintenance mode it was left in" nc_ready
out=$(ctl occ app:list --enabled); check "an app newly named to be off is off, one the administrator turned on stays" eval '! matches "photos:" && matches "dashboard:"'

# --- make update: the images by digest again
out=$(compose pull nextcloud nextcloud-cron nextcloud-db rustfs 2>&1) && rc=0 || { rc=$?; echo "$out"; }
check "make update's pull of them works" eval '[ $rc = 0 ]'
up; dav ann "$PW" GET six.bin; check "and the file is whole after it" eval 'is 200 && cmp -s "$tmp/six" "$tmp/body"'

# --- another key for the store, as docs/store.md has it
rm "$state/s3/nextcloud.env"; mk env IP=$IP >/dev/null
check "a new key is made" eval '[ ${#s3key} = 40 ] && [ "$(s3key)" != "$s3key" ]'
up; dav ann "$PW" GET six.bin; check "and the store opens with it, the file whole" eval 'is 200 && cmp -s "$tmp/six" "$tmp/body"'
s3key=$(s3key)

# --- the backup and the restore, docs/nextcloud.md's own words
said() { # said PAGE [HEADING]: the commands under it, or those at the page's head, for this deployment
    awk -v h="${2:+## $2}" 'BEGIN {on = h == ""} $0 == h {on = 1; next} on && /^## / {exit} on && /^```sh/ {c = 1; next} /^```/ {c = 0} on && c' "docs/$1" |
        sed "s#^D=.*#D=$DOMAIN#; s#^E=.*#E=$ENGINE#; s#^P=.*#P=$COMPOSE_PROJECT_NAME#; s#^B=.*#B=$work#; s#^IP=.*#IP=$IP#; s#make env DOMAIN=\$D#mk env#; s#\$E compose#$COMPOSE#; s#make down DOMAIN=\$D#mk down#; s#make up DOMAIN=\$D#up#"
}
# run_said PAGE HEADING: them in a shell of their own, as somebody pastes them, after the lines at the
# head of update-backup.md; $out and $rc. Not in a condition: there the page's `set -e` would not hold
run_said() {
    { said update-backup.md; echo "# $2"; said "$1" "$2"; } > "$tmp/said"
    [ -n "$(said "$1" "$2")" ] || { echo "the page has no commands under \"$2\""; out= rc=1; return; }
    set +e; ( set +e; . "$tmp/said" ) > "$tmp/ran" 2>&1; rc=$?; set -e
    out=$(cat "$tmp/ran"); sed 's/^/      | /' "$tmp/ran"
}
work=$tmp/backup
# what another part keeps in the same store, by the root key
other() { # other METHOD [CURL-ARG...]
    local m=$1; shift
    compose exec -T rustfs sh -c 'm=$1; shift; printf "user = \"%s:%s\"\naws-sigv4 = \"aws:amz:us-east-1:s3\"\n" "$RUSTFS_ACCESS_KEY" "$RUSTFS_SECRET_KEY" | curl -s -K - -X "$m" "$@"' sh "$m" "$@"
}
other PUT http://127.0.0.1:9000/another; other PUT -d before http://127.0.0.1:9000/another/x
mine() { # mine METHOD PATH [CURL-ARG...]: with Nextcloud's own key, from its container; the status
    local m=$1 q=$2; shift 2
    compose exec -T nextcloud sh -c 'm=$1 q=$2; shift 2; printf "user = \"%s:%s\"\naws-sigv4 = \"aws:amz:%s:s3\"\n" "$S3_KEY" "$S3_SECRET" "$S3_REGION" | curl -s -o /dev/null -w "%{http_code}" -K - -X "$m" "$@" "$S3_ENDPOINT/$q"' sh "$m" "$q" "$@"
}
check "Nextcloud's key opens its own bucket, and of another part's nothing: no list, read, write, delete" eval \
    '[ "$(mine GET "nextcloud?list-type=2") $(mine GET "another?list-type=2") $(mine GET another/x) $(mine PUT another/y -d z) $(mine DELETE another/x)" = "200 403 403 403 403" ] && [ "$(other GET http://127.0.0.1:9000/another/x)" = before ]'
run_said update-backup.md Backup
check "the commands of update-backup.md, \"Backup\", run" matches "^THE BACKUP IS WHOLE"
check "and have the files and the database of Nextcloud in it" eval \
    'matches "^rustfs: [1-9][0-9]+ files" && matches "^nextcloud-db: [1-9][0-9]+ files" && matches "^nextcloud: [1-9][0-9]+ files"'
dav ann "$PW" GET six.bin; check "and Nextcloud goes on" eval 'is 200 && cmp -s "$tmp/six" "$tmp/body"'
dav ann "$PW" PUT later.txt -d later; check "ann adds a file after the backup" is 201
project=$COMPOSE_PROJECT_NAME
compose down >/dev/null 2>&1; "$ENGINE" volume rm "${project}_rustfs" >/dev/null
says() { grep -q "$want" <<<"$(compose logs --no-log-prefix nextcloud 2>&1)"; }
compose up -d >/dev/null 2>&1 || :
want='the store of the files is not the one it filled'
check "a store lost: Nextcloud does not start and says so" wait_for 240 says
restored() { # restored WHERE: the page's restore, and what ann finds
    run_said nextcloud.md Restore
    check "the commands of nextcloud.md, \"Restore\", run $1" eval '[ $rc = 0 ] && matches "^NEXTCLOUD IS RESTORED$"'
    check "with the settings it had (the port, the certificate)" eval \
        'line compose.env NEXTCLOUD_PORT=$NEXTCLOUD_PORT && grep -q "^TLS_CA_SUM=." "$state/compose.env"'
    dav ann "$PW" GET six.bin; check "ann signs in with her XMPP password and her file is whole" eval 'is 200 && cmp -s "$tmp/six" "$tmp/body"'
    dav ann "$PW" GET size-5m.bin; check "and the other" eval 'is 200 && cmp -s "$tmp/5m" "$tmp/body"'
    dav ann "$PW" GET later.txt; check "the one after the backup is not there" is 404
    dav ann "$PW" PUT anew.bin -T "$tmp/1k"; dav ann "$PW" GET anew.bin
    check "and she stores new ones" eval '[ "$code" = 200 ] && cmp -s "$tmp/1k" "$tmp/body"'
}
restored "over the lost store"
other PUT http://127.0.0.1:9000/another; other PUT -d after http://127.0.0.1:9000/another/x
dav ann "$PW" PUT later.txt -d later; restored "over what is there"
check "and what another part keeps in the store is as it was, not as in the backup" eval '[ "$(other GET http://127.0.0.1:9000/another/x)" = after ]'
# a crash while Nextcloud writes its config.php leaves it empty
dav ann "$PW" PUT kept.txt -d kept
compose exec -T nextcloud truncate -s 0 /var/www/html/config/config.php; compose restart nextcloud >/dev/null 2>&1 || :
want="EVERYBODY'S FILES ARE STILL THERE"
check "an emptied config.php: it does not start, and says that the files are there" wait_for 120 says
run_said nextcloud.md 'A damaged config.php'
wait_for 120 nc_ready || :
dav ann "$PW" GET six.bin; check "the page's lines put it back: the file is whole" eval 'matches "^config.php IS BACK$" && is 200 && cmp -s "$tmp/six" "$tmp/body"'
dav ann "$PW" GET kept.txt; check "and what came after the backup is kept" is 200
dav ann "$PW" PUT later.txt -d later
compose down >/dev/null 2>&1
for d in nextcloud nextcloud-data nextcloud-db rustfs; do "$ENGINE" volume rm "${project}_$d" >/dev/null 2>&1 || :; done
for d in "$DB_DIR/nextcloud" "$state/nextcloud" "$state/s3"; do rm -rf "$d" 2>/dev/null || "$ENGINE" unshare rm -rf "$d"; done; mkdir -p "$DB_DIR/nextcloud"
mk env IP=$IP WITH_NEXTCLOUD=1 >/dev/null     # turned on anew, so with every setting at its default
"$ENGINE" volume create --opt type=none --opt o=bind --opt device="$DB_DIR/nextcloud" "${project}_nextcloud-db" >/dev/null   # in memory, as before
restored "where nothing of it is left"
# a new Nextcloud beside the old store
compose down >/dev/null 2>&1; "$ENGINE" volume rm "${project}_nextcloud" >/dev/null
"$ENGINE" unshare rm -rf "$DB_DIR/nextcloud" 2>/dev/null || rm -rf "$DB_DIR/nextcloud"; mkdir -p "$DB_DIR/nextcloud"
compose up -d >/dev/null 2>&1 || :
want='the store has the files of another'
check "a new Nextcloud on an old store does not start, and writes over nothing" wait_for 240 says

# --- removing it, by the page's own words, beside another part's files
other PUT http://127.0.0.1:9000/another; other PUT -d stays http://127.0.0.1:9000/another/x
compose down >/dev/null 2>&1; mk env IP=$IP WITH_NEXTCLOUD=0 >/dev/null; files_off
run_said nextcloud.md 'Removing it'
check "the commands of nextcloud.md, \"Removing it\", run" eval '[ $rc = 0 ] && matches "^NEXTCLOUD IS REMOVED$"'
check "the server runs, and nothing of Nextcloud's is left" eval 'ready && [ ! -e "$state/nextcloud" ] && [ -z "$("$ENGINE" volume ls -q | grep "^${project}_nextcloud")" ]'
"$ENGINE" unshare rm -rf "$DB_DIR/nextcloud" 2>/dev/null || rm -rf "$DB_DIR/nextcloud"; mkdir -p "$DB_DIR/nextcloud"     # (that volume lies in memory here, and outlives its removal)
compose down >/dev/null 2>&1; menv "${on[@]}" TLS_CA_BUNDLE="$state/ca.pem" >/dev/null; files $rig; up
check "what another part keeps in the store is untouched" eval '[ "$(other GET http://127.0.0.1:9000/another/x)" = stays ]'
dav ann "$PW" GET six.bin; check "turned on again it is a new one, with none of the old files" is 404
dav ann "$PW" PUT six.bin -T "$tmp/1k"; check "and takes files" is 201

[ $fail = 0 ] || compose logs --tail 40 nextcloud nextcloud-signin
[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
