#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ
# SPDX-License-Identifier: MPL-2.0
# The files sent in chats and Nextcloud's in one store (UPLOAD_STORE=s3 and
# WITH_NEXTCLOUD=1), on a deployment made by make env.
#
#   tests/nextcloud-uploads.sh [ejabberd|prosody|openfire]     `make test-nextcloud-uploads [SERVER=]`
#
# IMAGE, APUSHD_IMAGE, S3UPLOADS_IMAGE, NEXTCLOUD_SIGNIN_IMAGE. Checked: a file
# ann sends in a chat is nowhere in Nextcloud: not in her folder, not in its
# database, not in what she uses; neither part's key opens the other's bucket;
# Nextcloud does not reach the program of the uploads; the backup has both;
# the restore of Nextcloud leaves the chat's files as they are, those sent since
# too, and the restore of the chat's leaves Nextcloud's, each by the pages' own
# lines; Nextcloud off and on again, the chat's files go on. No port on the
# host. KEEP=1 leaves it running. ~8 min.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-ejabberd}
export COMPOSE=${COMPOSE:-$ENGINE compose} PODMAN_COMPOSE_WARNING_LOGS=false
: "${IMAGE:?}" "${APUSHD_IMAGE:?}" "${S3UPLOADS_IMAGE:?}" "${NEXTCLOUD_SIGNIN_IMAGE:?}"
DOMAIN=both-$SERVER.test IP=192.0.2.81
# the deployment's own name for it: the pages' lines read it from compose.env
export COMPOSE_PROJECT_NAME=anotherim-$(echo "$DOMAIN" | tr . -)
state=$root/state/$DOMAIN
cd "$root"
project_free
work=$(mktemp -d)
mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN 2>&1; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
matches() { grep -qE -- "$1" <<<"$out"; }
show() { sed 's/^/      /' <<<"$out" | cut -c1-300; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || "$ENGINE" unshare rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN, project $COMPOSE_PROJECT_NAME, $work"; return; fi
    [ -z "${COMPOSE_FILE:-}" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    wipe; rm -rf "$work"
}
on_exit cleanup
wipe
service=upload.$DOMAIN volume=$SERVER
case $SERVER in
    ejabberd) volume=uploads; account() { compose exec -T ejabberd ejabberdctl register "$1" $DOMAIN "secret-$1"; } ;;
    prosody) account() { compose exec -T prosody prosodyctl shell user create "$1@$DOMAIN" "secret-$1"; } ;;
    openfire) service=httpfileupload.$DOMAIN; account() { compose exec -T openfire openfirectl register "$1" "secret-$1"; } ;;
esac
menv() { mk env IP=$IP SERVER=$SERVER IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" "$@"; }
overlay() {
    { echo "services:"; echo "  $SERVER: {ports: !reset []}"; [ $SERVER = ejabberd ] || echo "  turn: {ports: !reset []}"
      # an hour is 3 seconds; what is missing stays in the store longer than this takes
      echo "  s3uploads: {ports: !reset [], environment: {UPLOADS_KEEP: 3s, UPLOADS_GONE: 60m, UPLOADS_ROUND: 3s}}"
      ! grep -q components/nextcloud "$state/compose.env" || echo "  nextcloud: {ports: !reset []}"
    } > "$state/rig.yaml"
    export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$state/rig.yaml
}
cloud() { # cloud METHOD PATH [CURL-ARG...]: ann at Nextcloud, from its own container: the body, then a line with the status
    local m=$1 p=$2; shift 2
    compose exec -T nextcloud curl -s -m 60 -w '\n%{http_code}' -H "Host: cloud.$DOMAIN" -H 'X-Forwarded-Proto: https' -X "$m" -u "ann@$DOMAIN:secret-ann" "$@" \
        "http://localhost/remote.php/dav/files/ann@$DOMAIN/$p" 2>/dev/null || true
}
puts() { [[ $(cloud PUT "$1" -d "$2" | tail -n 1) = 20[14] ]]; }
holds() { [ "$(cloud GET "$1")" = "$2"$'\n200' ]; }
lacks() { [ "$(cloud GET "$1" | tail -n 1)" = 404 ]; }
nc_ready() { compose exec -T nextcloud curl -s -m 10 -H "Host: cloud.$DOMAIN" http://localhost/status.php 2>/dev/null | grep '"installed":true,"maintenance":false' >/dev/null; }
# the uploads' client, beside the server (tests/uploads-s3.py)
files() { "$ENGINE" run --rm -i --network "container:$(compose ps -q "$SERVER")" -v "$here/uploads-s3.py:/s3.py:ro,z" -v "$here/xmpp-client.py:/c.py:ro,z" "$PYTHON_IMAGE" python3 /s3.py "$@"; }
front=http://s3uploads:5445
send() { files put $service "ann@$DOMAIN" secret-ann localhost:5223 $front "$@"; }
right() { [ "$(files get $front < "$1" | grep -c ' 200 right$')" = "$(wc -l < "$1")" ]; }
hollow() { { mk uploads-status || true; } | grep -E "^$1 files are in the store" >/dev/null; }
key() { sed -n "s/^$2=//p" "$state/s3/$1.env"; }
as() { # as BUCKET METHOD PATH [CURL-ARG...]: a request with that part's own key; the status
    local b=$1 m=$2 p=$3; shift 3
    printf 'user = "%s:%s"\naws-sigv4 = "aws:amz:us-east-1:s3"\n' "$(key "$b" S3_KEY)" "$(key "$b" S3_SECRET)" |
        compose exec -T rustfs curl -s -m 20 -o /dev/null -w '%{http_code}' -K - -X "$m" "$@" "http://127.0.0.1:9000/$p"
}
# page PAGE HEADING [NAME=VALUE...]: the commands under it, run as somebody who pastes them
page() {
    local f=docs/$1 h=$2 e=(); shift 2; for v; do e+=(-e "s|^${v%%=*}=.*|$v|"); done
    { sed -n '/^D=chat/,/^dc()/p; /^dc()/q' docs/update-backup.md | sed "s/^D=.*/D=$DOMAIN/; s|^TAR=.*|TAR=$PYTHON_IMAGE|"
      awk -v h="## $h" '$0 == h {on = 1; next} on && /^## / {exit} on && /^```sh/ {c = 1; next} /^```/ {c = 0} on && c' "$f" | sed -e "s|^B=.*|B=$work/backup|" "${e[@]}"
    } > "$work/run.sh"
    out=$(B=$work/backup bash "$work/run.sh" 2>&1) && rc=0 || rc=$?; show
}

menv >/dev/null; mk certs-selfsigned >/dev/null
out=$(menv UPLOAD_STORE=s3 S3UPLOADS_IMAGE="$S3UPLOADS_IMAGE" WITH_NEXTCLOUD=1 NEXTCLOUD_SIGNIN_IMAGE="$NEXTCLOUD_SIGNIN_IMAGE" TLS_CA_BUNDLE="$state/ca.pem"); show
check "one store for both, a bucket and a key each" eval \
    '[ "$(sed -n "s/^COMPOSE_FILE=//p" "$state/compose.env" | tr : "\n" | grep -c "^components/rustfs/")" = 1 ] && [ -n "$(key upload S3_SECRET)" ] && [ "$(key upload S3_SECRET)" != "$(key nextcloud S3_SECRET)" ]'
overlay
out=$(mk up) || { show; exit 1; }
wait_for 300 nc_ready || { compose logs --tail 40 nextcloud rustfs; exit 1; }
wait_for 120 eval 'account ann >/dev/null 2>&1' || { echo "FAIL  ann is not registered"; exit 1; }
wait_for 60 puts mine.txt "a file of ann's" || true
check "ann stores a file in Nextcloud" holds mine.txt "a file of ann's"
send holiday-photo.png:2000000:image/png secret-letter.bin:1000000:application/octet-stream > "$work/sent"
check "and sends two in a chat" [ "$(wc -l < "$work/sent")" = 2 ]
wait_for 60 hollow 2 || true
check "which lie in the store, and are right" eval 'hollow 2 && right "$work/sent"'

# --- the chat's files are not to be seen in Nextcloud
compose exec -T -u www-data nextcloud php /var/www/html/cron.php >/dev/null 2>&1 || true
out=$(cloud PROPFIND '' -H 'Depth: infinity')
check "her folder in Nextcloud has her file and no other" eval 'matches "mine.txt" && [ "$(grep -o "<d:href>[^<]*[^/<]</d:href>" <<<"$out" | wc -l)" = 1 ] && ! matches "holiday|secret-letter"'
out=$(compose exec -T nextcloud-db pg_dump --data-only -U nextcloud nextcloud)
check "nor has its database a word of them" eval 'matches "mine.txt" && ! matches "holiday|secret-letter"'
out=$(components/nextcloud/ctl.sh $DOMAIN occ files:scan --all 2>&1) || true
out=$(cloud PROPFIND '' -H 'Depth: infinity'); check "nor when it looks for files anew" eval 'matches "mine.txt" && ! matches "holiday|secret-letter"'
object=$(compose exec -T rustfs sh -c 'cd /data/upload && find . -name xl.meta | head -n 1' | sed 's|^\./||; s|/xl.meta$||')
theirs=$(compose exec -T rustfs sh -c 'cd /data/nextcloud && find . -name xl.meta | grep urn | head -n 1' | sed 's|^\./||; s|/xl.meta$||')
object=${object//%/%25} theirs=${theirs//%/%25}     # Prosody's names have a % in them: 01a2%2da0df.bin
out="$(as nextcloud GET 'upload?list-type=2') $(as nextcloud GET "upload/$object") $(as nextcloud PUT upload/planted -d x) $(as nextcloud DELETE "upload/$object")"
check "Nextcloud's key at the chat's bucket: no list, read, write, delete ($out)" eval '[ -n "$object" ] && [ "$out" = "403 403 403 403" ] && [ "$(as upload GET "upload/$object")" = 200 ]'
out="$(as upload GET 'nextcloud?list-type=2') $(as upload GET "nextcloud/$theirs") $(as upload PUT nextcloud/planted -d x) $(as upload DELETE "nextcloud/$theirs")"
check "and the other way round ($out)" eval '[ -n "$theirs" ] && [ "$out" = "403 403 403 403" ] && [ "$(as nextcloud GET "nextcloud/$theirs")" = 200 ]'
reach() { # reach SERVICE PORT: from Nextcloud, by any of its addresses
    local a; for a in $("$ENGINE" inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$(compose ps -q "$1")"); do
        compose exec -T nextcloud timeout 5 bash -c 'exec 3<>"/dev/tcp/$1/$2"' bash "$a" "$2" 2>/dev/null && return 0; done; return 1
}
check "Nextcloud does not reach the uploads' program (and does reach the store)" eval '! reach s3uploads 5445 && reach rustfs 9000'

# --- the backup, and each restore beside the other
page update-backup.md Backup
check "the backup has both" eval 'matches "^THE BACKUP IS WHOLE" && matches "^rustfs: [1-9]" && matches "^nextcloud-db: [1-9]" && matches "^$volume: [1-9]"'
wait_for 300 nc_ready || true
wait_for 60 puts later.txt "after the backup" || true
send later.bin:1500000:application/octet-stream > "$work/later"; cat "$work/sent" "$work/later" > "$work/all"
wait_for 60 hollow 3 || true; check "since then a file more in each" eval 'holds later.txt "after the backup" && hollow 3'
page nextcloud.md Restore "IP=$IP"
check "Nextcloud's restore, by its page" matches '^NEXTCLOUD IS RESTORED$'
wait_for 300 nc_ready || true; wait_for 60 holds mine.txt "a file of ann's" || true
check "Nextcloud is as at the backup" eval 'holds mine.txt "a file of ann'"'"'s" && lacks later.txt'
wait_for 60 right "$work/all" || true
check "and the chat's files are as they were, the one sent since too" eval 'right "$work/all" && hollow 3'
puts third.txt "after the restore" || true
page update-backup.md "Restoring volumes" "V=$volume"
check "the volume of the chat's files, by the page" matches "^$volume IS RESTORED\$"
page update-backup.md "Restoring one part's files in RustFS"
check "and their bucket" matches '^THE FILES IN upload ARE RESTORED$'
wait_for 300 nc_ready || true; wait_for 60 right "$work/sent" || true
check "the chat's files are as at the backup: those of then right, the one since gone" eval 'right "$work/sent" && out=$(files get $front < "$work/later") && matches "^later.bin 4[0-9][0-9] "'
check "and Nextcloud's are as they were" eval 'holds mine.txt "a file of ann'"'"'s" && holds third.txt "after the restore"'

# --- one off, the other goes on
menv WITH_NEXTCLOUD=0 >/dev/null; mk down >/dev/null 2>&1 || true; overlay; out=$(mk up) || show
wait_for 120 right "$work/sent" || true
check "Nextcloud off: the store runs on for the chat's files" eval 'right "$work/sent" && ! grep -q nextcloud <<<"$(compose ps --format "{{.Service}}")"'
menv WITH_NEXTCLOUD=1 NEXTCLOUD_SIGNIN_IMAGE="$NEXTCLOUD_SIGNIN_IMAGE" >/dev/null; overlay; out=$(mk up) || show
wait_for 300 nc_ready || true
check "on again: her files are there" eval 'holds mine.txt "a file of ann'"'"'s" && holds third.txt "after the restore"'
[ $fail = 0 ] || compose logs --tail 30 nextcloud rustfs s3uploads
[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
