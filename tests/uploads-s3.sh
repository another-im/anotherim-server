#!/usr/bin/env bash
# UPLOAD_STORE=s3 on a deployment made by make env, the same checks for each server:
# files from before it stay on the disk until make uploads-to-s3; new ones go to
# the store and are hollow here; everybody gets the right bytes and the headers
# as before; the quota counts and people delete as before; no port of the
# server gives out a hollow file; with the store away sending goes on, and a
# file that is there alone is 503, never zeros; UPLOAD_STORE=local is refused; the
# server's backup and its restore, the volume older than the bucket and the
# bucket older than the volume; the volume lost, and made again from the bucket.
#
#   tests/uploads-s3.sh [ejabberd|prosody|openfire]   IMAGE, APUSHD_IMAGE, S3UPLOADS_IMAGE
#
# The hour a file stays whole is 3 seconds here, the day a deleted one stays
# in the store 15, a round comes every 3. KEEP=1 leaves it running. ~4 min.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-ejabberd}
export COMPOSE=${COMPOSE:-$ENGINE compose} PODMAN_COMPOSE_WARNING_LOGS=false
DOMAIN=${DOMAIN:-s3-$SERVER.test} IP=127.0.0.1
# the deployment's own name for it: the backup page's lines read it from compose.env
export COMPOSE_PROJECT_NAME=anotherim-$(echo "$DOMAIN" | tr . -)
state=$root/state/$DOMAIN
cd "$root"
: "${IMAGE:?}" "${APUSHD_IMAGE:?}" "${S3UPLOADS_IMAGE:?}"
mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
matches() { grep -q -- "$1" <<<"$out"; }
show() { sed 's/^/      /' <<<"$out"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || "$ENGINE" unshare rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN, project $COMPOSE_PROJECT_NAME"; return; fi
    [ -z "${COMPOSE_FILE:-}" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    "$ENGINE" volume rm "${COMPOSE_PROJECT_NAME}_rustfs" >/dev/null 2>&1 || true
    wipe; rm -rf "$work"
}
project_free
work=$(mktemp -d)
on_exit cleanup
inside() { compose exec -T "$SERVER" "$@"; }
service=upload.$DOMAIN volume=$SERVER
case $SERVER in
    ejabberd) settings=(CAPTCHA_DIFFICULTY=1 REGISTRATION_INTERVAL=infinity) volume=uploads files_in=/opt/ejabberd/upload
        account() { inside ejabberdctl register "$1" $DOMAIN "secret-$1" >/dev/null; } ;;
    prosody) settings=(SERVER=prosody REGISTRATION_INTERVAL=infinity) files_in=/var/lib/prosody
        account() {
            local t; t=$(inside prosodyctl shell invite create_account $DOMAIN 2>/dev/null | sed -n 's/.*preauth=\([A-Za-z0-9_-]*\).*/\1/p')
            xmpp_client "container:$(compose ps -q prosody)" invitereg localhost 5223 $DOMAIN "$1" "secret-$1" "$t" >/dev/null
        } ;;
    openfire) settings=(SERVER=openfire) service=httpfileupload.$DOMAIN files_in=/var/lib/openfire/uploads
        account() { inside openfirectl register "$1" "secret-$1" >/dev/null; } ;;
    *) echo "tests/uploads-s3.sh: no server is called $SERVER"; exit 2 ;;
esac
ready() {
    if [ $SERVER = openfire ]; then inside openfirectl status 2>/dev/null | grep '^Openfire is running' >/dev/null
    else xmpp_client "container:$(compose ps -q "$SERVER")" offer localhost 5223 $DOMAIN 2>/dev/null | grep '^sasl' >/dev/null; fi
}
overlay() {
    { echo "services:"; echo "  $SERVER: {ports: !reset []}"; [ $SERVER = ejabberd ] || echo "  turn: {ports: !reset []}"
      ! grep -q s3uploads "$state/compose.env" || echo "  s3uploads: {ports: !reset [], environment: {UPLOADS_KEEP: 3s, UPLOADS_GONE: ${GONE:-15s}, UPLOADS_ROUND: 3s}}"
    } > "$state/rig.yaml"
    export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$state/rig.yaml
}
up() { overlay; out=$(mk up 2>&1) || { show; check "make up" false; exit 1; }; wait_for 240 ready; }
# the files' client, beside the server: it reaches the proxy by its name
files() { "$ENGINE" run --rm -i --network "container:$(compose ps -q "$SERVER")" -v "$here/uploads-s3.py:/s3.py:ro,z" -v "$here/xmpp-client.py:/c.py:ro,z" "$PYTHON_IMAGE" python3 /s3.py "$@"; }
front=http://s3uploads:5445 direct=http://localhost:5445 tls=https://$DOMAIN@localhost:5443
send() { files put-browser $service "ann@$DOMAIN" secret-ann localhost:5223 "$@"; }
get() { out=$(files get "$@"); show; }
right() { [ "$(grep -c ' 200 right$' <<<"$out")" = "$1" ] && [ "$(wc -l <<<"$out")" = "$1" ]; }
quota() { out=$("$root/scripts/quota.sh" $DOMAIN get ann 2>&1) || true; show; }
used() { matches "\"used\":$1}"; }
status() { out=$(mk uploads-status 2>&1) && rc=0 || rc=$?; }
says() { status; matches "$1"; }
objects() { compose exec -T rustfs sh -c 'find /data/upload -name xl.meta | wc -l'; }
E1=png.png:2000000:image/png E2=c.bin:3000000:application/octet-stream E3=t.txt:60:text/plain

[ ! -f "$state/compose.env" ] || { COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env") compose down -v --remove-orphans >/dev/null 2>&1 || true; }
wipe
base=(IP=$IP IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE")
mk env "${base[@]}" "${settings[@]}" >/dev/null 2>&1
check "without UPLOAD_STORE there is no word of it" eval '! grep -q "s3uploads\|rustfs\|UPLOAD_STORE=\|S3_" "$state/compose.env" "$state/settings.env"'
mk certs-selfsigned >/dev/null
up
account ann
send $direct $E1 $E2 $E3 > "$work/old" 
check "three files sent with the server alone" [ "$(wc -l < "$work/old")" = 3 ]
files head $direct < "$work/old" > "$work/old.head"
# the guard, without any store: a file with the mark of one whose content is elsewhere is given out by no port, and only that one
send $direct mark.bin:100001:application/octet-stream > "$work/mark"
inside perl -e 'my @f = grep { -s $_ == 100001 } split /\0/, `find $ARGV[0] -type f -size +90k -print0`; @f == 1 or die "files: @f"; open F, "+<", $f[0] or die; binmode F; seek F, 4096, 0; print F "\0hollow, in S3\0\1", "\0" x (100001 - 4112); close F' "$files_in"
for way in $direct $tls; do
    get $way < <(cat "$work/old" "$work/mark")
    check "UPLOAD_STORE=local, at ${way##*:}: a hollow file is 503, whole ones are right" eval '[ "$(grep -c " 200 right$" <<<"$out")" = 3 ] && matches "^mark.bin 503"'
done
out=$(files get $direct 5000-5999 < "$work/mark"); show; check "... a part of it neither" matches "^mark.bin 503"
check "... HEAD goes on" eval 'files head $direct < "$work/mark" | grep "^mark.bin 200 .*content-length=100001" >/dev/null'
marked() { out=$(files marked $service "ann@$DOMAIN" secret-ann localhost:5223 $1 2>&1) || true; show; matches "^PUT 403, GET 4\(04\|10\)$"; }       # (Prosody knows that there was one: 410)
check "... nobody can send one with that mark" marked $direct

# --- turned on
for s in UPLOAD_STORE=S3 S3UPLOADS=1 "UPLOAD_STORE=s3 UPLOAD_URL=https://$DOMAIN:5443/files/"; do
    out=$(mk env "${base[@]}" $s 2>&1 || true)
    check "make env $s is refused" eval 'matches "^make env: .*\(UPLOAD_STORE is local or s3\|the server gives out no files\)" && ! grep -q s3uploads "$state/compose.env"'
done
mk down >/dev/null 2>&1
out=$(mk env "${base[@]}" UPLOAD_STORE=s3 S3UPLOADS_IMAGE="$S3UPLOADS_IMAGE" 2>&1); show
check "make env UPLOAD_STORE=s3 says what stays here, how it is moved, and that it is one way" eval 'matches "3 files (4 MiB) that are there now stay on the disk; make uploads-to-s3" && matches "This is one way"'
check "the store's key is in no file but its own" [ -z "$(grep -rl "$(sed -n 's/^S3_SECRET=//p' "$state/s3/upload.env")" "$state" | grep -v '/s3/')" ]
up
# the file with a mark from above, as one sent in an older release: S3 does not begin over it unasked
wait_for 60 says "^WRONG: 1 files here are hollow" || true; show; check "a file with a mark, and an empty bucket: it says so and copies nothing" matches "somebody uploaded them so: .pass."
out=$(mk uploads-pass 2>&1) && rc=0 || rc=$?; show; check "make uploads-pass says how many, and changes nothing" eval '[ $rc != 0 ] && matches "COUNT=1" && ! says "passed over"'
out=$(mk uploads-pass COUNT=1 2>&1) && rc=0 || rc=$?; show; check "with their number it passes them over" [ $rc = 0 ]
wait_for 60 says "passed over, and given out" || true; show; check "S3 begins" eval '[ $rc = 0 ] && says "^1 were uploaded with"'
get $front < "$work/mark"; check "the file is given out to nobody" matches "^mark.bin 503"
files delete $service "ann@$DOMAIN" secret-ann localhost:5223 "$(cut -d' ' -f2 "$work/mark")" >/dev/null
check "nobody can send one now either" marked $front
wait_for 60 says "3 of them are from before" || true; show
send $front new.png:2500000:image/png $'d.txt:80:text/plain' > "$work/new"
check "two more sent through it" [ "$(wc -l < "$work/new")" = 2 ]
files head $front < "$work/new" > "$work/new.head"
wait_for 60 says "^1 files are in the store and hollow" || true; show
check "the new one is hollow here, the small one and the three from before are not" eval 'matches "^1 files are in the store" && matches "^4 files are whole" && matches "^3 of them are from before" && [ $rc = 0 ]'
cat "$work/old" "$work/new" > "$work/all"
get $front < "$work/all"
check "everybody gets the right bytes" right 5
# (Prosody by itself gives another Last-Modified after its restart: the slot's time, not the file's;
# Openfire names no type when it cannot tell, and ours then says that it is any file)
plain() { sed 's/ last-modified=[^=]*GMT//; s/ content-type=application.octet-stream//' "$@"; }
check "with the headers as before" eval '[ "$(files head $front < "$work/new")" = "$(cat "$work/new.head")" ] && diff <(files head $front < "$work/old" | plain) <(plain "$work/old.head") >&2'
out=$(files get $front 1000000-1000999 < <(grep '^new' "$work/new")); show
check "a part of it" [ "$out" = "new.png 206 right" ]
for way in $direct $tls; do
    get $way < "$work/all"
    check "the server itself gives out none, at ${way##*:}" [ "$(grep -c ' 503 ' <<<"$out")" = 5 ]
done
[ $SERVER != ejabberd ] || check "but says what it is, as before" [ "$(files head $direct < "$work/new")" = "$(cat "$work/new.head")" ]
quota; check "all of them count" used 7500140
# the store holds a file to its sum (else a copy spoiled on its way is only found when it is compared, an hour later)
out=$(compose exec -T rustfs sh -c 'echo right > /tmp/x; for s in $(printf wrong | sha256sum | cut -c1-64) $(sha256sum < /tmp/x | cut -c1-64); do
    curl -s -o /dev/null -w "%{http_code} " -T /tmp/x -H "x-amz-content-sha256: $s" --aws-sigv4 aws:amz:us-east-1:s3 -u "$1:$2" http://127.0.0.1:9000/upload/sum-test; done
    curl -s -X DELETE --aws-sigv4 aws:amz:us-east-1:s3 -u "$1:$2" http://127.0.0.1:9000/upload/sum-test' sh "$(sed -n 's/^S3_KEY=//p' "$state/s3/upload.env")" "$(sed -n 's/^S3_SECRET=//p' "$state/s3/upload.env")"); show
check "RustFS refuses a file with a wrong sum, and takes the right one" matches "^400 200"
"$ENGINE" port "$(compose ps -q rustfs)" > "$work/ports"; check "the store has no port" [ ! -s "$work/ports" ]

# --- deleted by who sent it
send $front gone.bin:1000000:application/octet-stream > "$work/gone"
wait_for 60 says "^2 files are in the store" || true
n=$(objects)
out=$(files delete $service "ann@$DOMAIN" secret-ann localhost:5223 "$(cut -d' ' -f2 "$work/gone")"); show
check "a hollow file is deleted by who sent it" [ "$out" = result ]
get $front < "$work/gone"; check "its link is dead at once" eval 'matches " 40[4]\| 410"'
quota; check "and its room free" used 7500140
wait_for 60 eval '[ "$(objects)" = $((n - 1)) ]' || true
check "a while later it is gone from the store, and nothing else" [ "$(objects)" = $((n - 1)) ]

# --- the files from before, by the command
out=$(mk uploads-to-s3 RATE=100 2>&1) && rc=0 || rc=$?; show
check "make uploads-to-s3 says how much, and that all is there" eval '[ $rc = 0 ] && matches "^3 files, .* go to the store" && matches "^done: 3 files, .* moved; 0 were deleted meanwhile; the store has 3 of them"'
wait_for 60 says "^3 files are in the store" || true; show
check "they are hollow, none is left from before" eval 'matches "^3 files are in the store" && matches "^0 of them are from before"'
get $front < "$work/all"; check "the right bytes" right 5
quota; check "the same sum" used 7500140
out=$(mk uploads-to-s3 2>&1); show; check "once more: nothing to do" matches "^0 files"

# --- the store away
compose stop rustfs >/dev/null 2>&1
send $front away.png:1500000:image/png > "$work/away"
check "with the store away a file is taken" [ "$(wc -l < "$work/away")" = 1 ]
cat "$work/all" "$work/away" > "$work/more"
get $front < "$work/more"
check "what is on the disk is given out, the rest is 503, and no zeros" eval '[ "$(grep -c " 200 right$" <<<"$out")" = 3 ] && [ "$(grep -c " 503 " <<<"$out")" = 3 ]'
sleep 4; status; show; check "make uploads-status says it" eval '[ $rc != 0 ] && matches "^WRONG: the store does not answer"'
compose start rustfs >/dev/null 2>&1
wait_for 90 says "^4 files are in the store" || true
get $front < "$work/more"; check "it is back: the file that waited went too, all are right" right 6

"$ENGINE" kill -s KILL "$(compose ps -q s3uploads)" >/dev/null; "$ENGINE" start "$(compose ps -aq s3uploads)" >/dev/null
wait_for 60 says "^4 files are in the store" || true
get $front < "$work/more"; check "the program killed and started again: all is as it was" right 6

# --- no way back
for s in UPLOAD_STORE=local "S3_ENDPOINT=https://s3.example.com UPLOAD_S3_BUCKET=other UPLOAD_S3_KEY_FILE=$work/key"; do
    printf 'name\nsecret\n' > "$work/key"; before=$(cat "$state/compose.env" "$state/s3/upload.env")
    out=$(mk env "${base[@]}" $s 2>&1 || true); show
    check "make env ${s%% *} is refused, and nothing written" eval 'matches "there is no way back\|would be left behind" && [ "$before" = "$(cat "$state/compose.env" "$state/s3/upload.env")" ]'
done

# --- backup and restore, by the page's own lines
block() { awk -v h="$1" '$0 == h { on = 1 } on && /^```$/ { exit } on && inside { print } on && /^```sh$/ { inside = 1 }' docs/update-backup.md; }
( echo 'set -e'; sed -n '/^D=chat/,/^dc()/p; /^dc()/q' docs/update-backup.md | sed "s/^D=.*/D=$DOMAIN/; s|^TAR=.*|TAR=$PYTHON_IMAGE|" ) > "$work/head"
page() { # page BLOCK [NAME=VALUE...]: a block of the page, run as somebody who pastes it
    local h=$1; shift
    { cat "$work/head"; block "$h" | { if [ $# -gt 0 ]; then sed "$@"; else cat; fi; }; } > "$work/run.sh"
    bash "$work/run.sh"
}
GONE=10m; overlay     # what is missing after a restore stays a day, longer than the rig needs
out=$(page "## Backup" 2>&1) || true; show
B=$(sed -n 's/^THE BACKUP IS WHOLE: //p' <<<"$out" | tail -1)
check "the page's backup is whole, the bucket with it" eval '[ -n "$B" ] && [ -s "$B/$volume.tar" ] && [ -s "$B/rustfs.tar" ]'
[ -z "$B" ] || on_exit cleanup_backup
cleanup_backup() { rm -rf "$root/${B:?}"; cleanup; }
size=$(stat -c %s "$B/$volume.tar"); echo "      $volume.tar: $size bytes"
check "the hollow files take little room in it" [ "$size" -lt 4000000 ]
wait_for 240 ready
send $front after.png:1700000:image/png > "$work/after"
wait_for 60 says "^5 files are in the store" || true
restore() { out=$(page "## Restoring volumes" "s/^V=.*/V=$1/; s|^( set|B=$B\n( set|" 2>&1) || true; show; matches "$1 IS RESTORED"; }
check "the volume of the backup put back, the bucket newer" restore $volume
wait_for 240 ready; sleep 8
get $front < "$work/more"; check "all of the backup's files are right" right 6
get $front < "$work/after"; check "the newer one is not known, and no zeros" eval 'matches " 404 \| 410 "'
sleep 4; out=$(mk uploads-take 2>&1); show
[ $SERVER != ejabberd ] || { get $front < "$work/after"; check "make uploads-take brings it back" right 1; }
send $front late.png:1800000:image/png > "$work/late"
wait_for 60 says "^\([67]\) files are in the store" || true; show
check "the bucket of the backup put back, the volume newer" restore rustfs
wait_for 240 ready; sleep 8
get $front < "$work/more"; check "all of the backup's files are right" right 6
get $front < "$work/late"; check "the one the bucket had not yet is 503, no zeros" matches " 503 "
status; show; check "and make uploads-status says that something is lost" eval '[ $rc != 0 ] && matches "WRONG: .* hollow files are not in the store"'

# --- the volume lost
n=$(objects)
compose stop s3uploads $SERVER >/dev/null 2>&1
"$ENGINE" run --rm -v "${COMPOSE_PROJECT_NAME}_$volume:/v" "$PYTHON_IMAGE" sh -c 'find /v -mindepth 1 -delete'
GONE=15s; up; sleep 20
status; show; [ $rc = 0 ] || matches "^WRONG" || { compose ps -a; compose logs --tail 20 s3uploads; }
check "an empty volume: nothing goes from the store, and it says what to do" eval '[ $rc != 0 ] && matches "WRONG: .*take" && [ "$(objects)" = $n ]'
out=$(mk uploads-take 2>&1) && rc=0 || rc=$?; show; check "make uploads-take" [ $rc = 0 ]
get $front < "$work/more"; check "all are there again" right 6
wait_for 30 says "^WRONG" || true; quota; check "and count as before" used 9000140
sleep 18; check "and nothing was deleted" [ "$(objects)" -ge $n ]
# --- the store lost for good, and no backup
send $front small.txt:90:text/plain > "$work/small"
wait_for 60 eval '[ "$(objects)" -gt "$n" ]' || true
compose stop rustfs >/dev/null 2>&1
out=$(mk uploads-anew LOST=1 2>&1) && rc=0 || rc=$?; show
check "the store away: make uploads-anew gives up nothing" eval '[ $rc != 0 ] && matches "NOT DONE: the store does not answer"'
mk down >/dev/null 2>&1; "$ENGINE" volume rm "${COMPOSE_PROJECT_NAME}_rustfs" >/dev/null; up; sleep 8
status; show; check "an empty store in its place: it says so, and names the ways out" eval '[ $rc != 0 ] && matches "WRONG: .*not the one these files went to.*anew"'
out=$(mk uploads-anew 2>&1) && rc=0 || rc=$?; show; lost=$(sed -n 's/.*LOST=\([0-9]*\).*/\1/p' <<<"$out")
get $front < "$work/more"
check "make uploads-anew says how many are lost, and changes nothing" eval '[ $rc != 0 ] && [ "${lost:-0}" -ge 4 ] && [ "$(grep -c " 503 " <<<"$out")" = 4 ]'
out=$(mk uploads-anew LOST=$lost 2>&1) && rc=0 || rc=$?; show; check "with their number it begins anew" eval '[ $rc = 0 ] && matches "^done: $lost files given up"'
get $front < "$work/more"
check "the lost ones are gone, no zeros; what was whole here is right" eval '[ "$(grep -c " 40[4]\| 410" <<<"$out")" = 4 ] && [ "$(grep -c " 200 right$" <<<"$out")" = 2 ]'
send $front anew.png:1900000:image/png > "$work/anew"
wait_for 60 says "^1 files are in the store" || true; show
get $front < "$work/anew"; check "new files go to the new store" eval 'right 1 && says "^1 files are in the store"'
out=$(compose logs s3uploads 2>&1 | grep -F -e "$(cut -d/ -f5- "$work/new" | head -1)" -e png -e "$DOMAIN/files" || true)
check "no file's name or address in its log" [ -z "$out" ]
exit $fail
