#!/usr/bin/env bash
# docs/migrate.md by its own words: an old host with Debian's ejabberd on
# Mnesia, with two domains, a gateway's listener and uploads of each domain in
# a directory of its own, and an old host with Prosody on its files, people and
# files in both. EVERY command is one of the page's or one a tool printed, taken
# out of there and run as it stands, but for this test's names: inspect, the
# dumps, the files, rsync to the new host, the dry run, its list, make setup,
# and what is left to do afterwards. The import is broken off on the way: the
# database goes, its disk is full, make setup is killed; each time nothing of it
# may be left, and the same command goes on.
#
#   tests/migrate-page.sh [IMAGE]      `make test-migrate-page`; APUSHD_IMAGE
#
# Without S3UPLOADS_IMAGE an ejabberd's old links at port 5443 are tried. With it the new server has UPLOAD_STORE=s3 (RustFS): the files that
# came go into the store by make uploads-to-s3, and come out of it again.
# KEEP=1 leaves everything.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE_=${1:-${IMAGE:-localhost/anotherim-server:latest}} APUSHD_=${APUSHD_IMAGE:?}; unset IMAGE APUSHD_IMAGE MAKEFLAGS MAKELEVEL MFLAGS
COMPOSE=${COMPOSE:-$ENGINE compose}
project "anotherim-migrate-page"; project_free
export ENGINE COMPOSE PODMAN_COMPOSE_WARNING_LOGS=false
A=page-one.example B=page-two.example C=page-three.example NAME=migrate-page-$$
page=$root/docs/migrate.md
W=$(mktemp -d "$root/.migrate-page-XXXXXX")
tree=$W/tree state=$W/tree/state/$A
compose() { (cd "$tree" && $COMPOSE --env-file "$state/compose.env" "$@"); }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: $W, $NAME-one, $NAME-two"; return; fi
    [ ! -f "$state/compose.env" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    "$ENGINE" rm -fv -t 0 -v "$NAME-one" "$NAME-two" >/dev/null 2>&1 || true
    "$ENGINE" unshare rm -rf -- "$W" 2>/dev/null || rm -rf -- "$W"
}
on_exit cleanup
mkdir "$tree" "$W/old" "$W/move"
tar -cf - -C "$root" --exclude=./state --exclude='./.migrate-*' --exclude=./.git . | tar -xf - -C "$tree"
mkdir "$tree/state"

# commands STEP: the lines of the ```sh blocks under **STEP. ...
commands() { awk -v s="**$1. " '/^\*\*[0-9]\. / || /^## / { on = index($0, s) == 1 } on && /^ *```sh$/ { b = 1; next } /^ *```$/ { b = 0 } on && b' "$page"; }
# do_ STEP TEXT WITH...: the page's command of STEP that has TEXT in it, each FROM=TO put in
do_() {
    local step=$1 text=$2 line p; shift 2
    line=$(commands "$step" | sed 's/^ *//' | grep -F -- "$text" | head -1 | sed 's/ *#.*//')
    [ -n "$line" ] || { echo "the page's step $step has no command with '$text'"; exit 1; }
    for p; do line=${line//"${p%%=>*}"/"${p#*=>}"}; done
    echo "      \$ $line"
    (cd "$tree" && bash -c "$line") > "$W/out" 2>&1 && rc=0 || rc=$?
    [ "$rc" = 0 ] || sed 's/^/      /' "$W/out" | tail -n 30
    return "$rc"
}

# ---- two old hosts
debian() { "$ENGINE" image exists "localhost/migrate-page-$1:trixie-rsync" || printf 'FROM docker.io/library/debian:trixie-slim\nRUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends %s procps rsync\n' "$1" | "$ENGINE" build -q -t "localhost/migrate-page-$1:trixie-rsync" - >/dev/null; }
debian ejabberd; debian prosody
cat > "$W/one.sh" <<S
sed -i 's/^  - localhost\$/  - $A\n  - $C/; s|^modules:|&\n  mod_http_upload:\n    docroot: /var/lib/ejabberd/up/@HOST@\n    put_url: https://@HOST@:5443/upload|
    s|^listen:|&\n  -\n    port: 5347\n    ip: "127.0.0.1"\n    module: ejabberd_service\n    password: gateway|' /etc/ejabberd/ejabberd.yml
mkdir -p /run/ejabberd; chown ejabberd: /run/ejabberd; ejabberdctl start; exec sleep infinity
S
cat > "$W/two.cfg.lua" <<S
VirtualHost "$B"
Component "muc.$B" "muc"
Component "old.$B" "muc"
Component "rooms.far.example" "muc"
Component "upload.$B" "http_file_share"
	http_file_share_expires_after = "never"
S
# (a file somebody sent, as mod_http_file_share keeps it)
cat > "$W/mod_page_file.lua" <<'S'
module:set_global();
function module.command(arg)
	local sm, st, host = require "prosody.core.storagemanager", require "prosody.util.stanza", arg[1];
	prosody.hosts[host].events = require "prosody.util.events".new(); sm.initialize_host(host);
	local id = assert(assert(sm.open(host, "uploads", "archive")):append(nil, nil, st.stanza("request", { xmlns = "urn:xmpp:http:upload:0",
		filename = "b.txt", size = "4", ["content-type"] = "text/plain" }), os.time(), arg[2]));
	local f = assert(io.open(sm.olddm.getpath(id, host, "http_file_share", "bin", true), "w")); f:write("two\n"); f:close();
	return 0;
end
S
"$ENGINE" run -d --name "$NAME-one" --cpus 1 --memory 1g --network none -e LANG=C.UTF-8 -v "$W/old:/srv/move:z" -v "$W/one.sh:/one.sh:ro,z" localhost/migrate-page-ejabberd:trixie-rsync sh /one.sh >/dev/null
"$ENGINE" run -d --name "$NAME-two" --cpus 1 --memory 1g --network none -e LANG=C.UTF-8 -v "$W/old:/srv/move:z" -v "$W/two.cfg.lua:/etc/prosody/conf.d/two.cfg.lua:ro,z" -v "$W/mod_page_file.lua:/usr/lib/prosody/modules/mod_page_file.lua:ro,z" \
    localhost/migrate-page-prosody:trixie-rsync sh -c "mkdir -p /run/prosody; chown prosody: /run/prosody; exec sleep infinity" >/dev/null
one() { "$ENGINE" exec "$NAME-one" "$@"; }
two() { "$ENGINE" exec "$NAME-two" "$@"; }
wait_for 60 one ejabberdctl status >/dev/null 2>&1
one ejabberdctl register ann $A pw-ann >/dev/null; one ejabberdctl register cat $C pw-cat >/dev/null; one ejabberdctl add_rosteritem ann $A bob $B Bob '' both >/dev/null
two sh -c "for u in ann:pw-other bob:pw-bob left:pw-left; do prosodyctl register \${u%%:*} $B \${u#*:}; done; prosodyctl mod_page_file upload.$B ann@$B" >/dev/null 2>&1
slot_of() { echo "$(printf %s "$1" | sha1sum | cut -d' ' -f1)/$2"; }
slot=$(slot_of ann@$A abcdef) slot3=$(slot_of cat@$C ghijkl)
python3 -I -c 'import sys; sys.stdout.write(("the uploaded file\n" * 12000)[:200000])' > "$W/a.txt"
one mkdir -p "/var/lib/ejabberd/up/$A/$slot" "/var/lib/ejabberd/up/$C/$slot3"
"$ENGINE" cp "$W/a.txt" "$NAME-one:/var/lib/ejabberd/up/$A/$slot/a.txt" >/dev/null; one sh -c "echo three > /var/lib/ejabberd/up/$C/$slot3/c.txt; chown -R ejabberd: /var/lib/ejabberd/up"
for h in one two; do "$ENGINE" exec "$NAME-$h" mkdir -p /root/old; "$ENGINE" cp "$tree/migrate" "$NAME-$h:/root/old/" >/dev/null; done

# ---- the page
echo "--- 1: look at the old servers"
check "ejabberd's says it can be moved" eval 'do_ 1 "export-ejabberd.sh inspect" "migrate/export=>$ENGINE exec -w /root/old $NAME-one migrate/export" && grep -q "domain $A: 1 accounts" "$W/out" && grep -q "domain $C: 1 accounts" "$W/out" && grep -q "it can be moved" "$W/out"'
check "Prosody's too, by its script" eval 'do_ 1 "export-ejabberd.sh inspect" "migrate/export-ejabberd=>$ENGINE exec -w /root/old $NAME-two migrate/export-prosody" && grep -q "domain $B: 3 accounts" "$W/out" && grep -q "it can be moved" "$W/out"'
echo "--- 2: the dumps"
# printed HOST: the command the export on HOST printed for the files, as it stands
printed() {
    local line; line=$(sed -n 's/^the files people sent, beside it: //p' "$W/out")
    [ "$(grep -c "^the files people sent" "$W/out")" = 1 ] && [ -n "$line" ] || { echo "no command for the files, or more than one"; return 1; }
    echo "      \$ $line"; "$ENGINE" exec "$NAME-$1" sh -c "$line"
}
# dumps [files]: both, with the files or without; then to the new host. (There they belong to whose login it is)
dumps() {
    do_ 2 "export-ejabberd.sh /srv/move/one" "migrate/export=>$ENGINE exec -w /root/old $NAME-one migrate/export" && { [ -z "${1:-}" ] || printed one; } &&
        do_ 2 "export-ejabberd.sh /srv/move/one" "migrate/export-ejabberd=>$ENGINE exec -w /root/old $NAME-two migrate/export-prosody" "/srv/move/one=>/srv/move/two" && { [ -z "${1:-}" ] || printed two; }
    rc=$?
    open=$("$ENGINE" unshare find "$W/old" -mindepth 1 -path "$W/old/*/files" -prune -o -perm /077 -print -quit)
    for h in one two; do
        do_ 2 "rsync -a --delete" "rsync -a=>$ENGINE unshare rsync -a" "you@new.example.org:/srv/move/one/=>$W/move/$h/" " /srv/move/one/=> $W/old/$h/" || rc=$?
    done
    "$ENGINE" unshare chown -R 0:0 "$W/move"; return $rc
}
check "both" dumps
check "for their owner alone" [ -z "$open" ]
echo "--- 3: a dry run"
words=("chat.example.org=>$A" "203.0.113.7=>127.0.0.1" "IMPORT=/srv/move/one=>IMPORT='$W/move/one $W/move/two' IMAGE=$IMAGE_ APUSHD_IMAGE=$APUSHD_ TLS_ACME_URL=https://acme.invalid/")
dry() { do_ 3 "IMPORT_DRY_RUN=yes" "${words[@]}" "IMPORT_DRY_RUN=yes=>IMPORT_DRY_RUN=yes $*"; }
dry || true
sed 's/^/      /' "$W/out"
check "it says what is to be given: the second domain, the old passwords" eval 'grep -q "DOMAINS=$A,\(page-[a-z]*.example,\)*page-[a-z]*.example" "$W/out" && grep -q "LEGACY_SCRAM=yes" "$W/out"'
domains=$(grep -o "DOMAINS=[^ ]*" "$W/out" | head -n 1)
check "and no word yet of the rooms of a domain that is not here" eval '! grep -q "has rooms at" "$W/out"'
check "and that the files are not there" grep -q "files:one" "$W/out"
check "nothing was changed" eval '[ ! -e "$state" ] && [ -z "$("$ENGINE" ps -aq --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME"; "$ENGINE" volume ls -q --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME")" ]'
check "with the files: one command for the two directories of the ejabberd, one for the Prosody" dumps files
check "and all three are there" [ "$(find "$W"/move/*/files -type f | wc -l)" = 3 ]
# (what it says is to be given, as it says it)
given="$domains LEGACY_SCRAM=yes"
if [ -n "${S3UPLOADS_IMAGE:-}" ]; then given+=" UPLOAD_STORE=s3 S3UPLOADS_IMAGE=$S3UPLOADS_IMAGE"
else given+=" $(grep -o "UPLOAD_URL=https://@HOST@[^ ]*" "$root/docs/migrate-details.md" | head -n 1)"; fi
dry "$given" || true
check "an address below none of its domains" grep -q "two has rooms at rooms.far.example, which is below none of its domains. If the name is yours: ROOMS_ALSO=" "$W/out"
also=$(grep -o 'ROOMS_ALSO="[^"]*"' "$W/out" | head -n 1); given+=" ${also/<the domain whose rooms they are>/$B}"; echo "      given: $given"
check "with these nothing stands in the way" eval 'dry "$given" && grep -q "nothing stands in the way" "$W/out"'
check "it says where the rooms are, unasked" grep -q "the rooms of $B are at muc.$B, in place of conference.$B" "$W/out"
check "an ejabberd with a listener for any gateway is no worse for it" grep -q "not moved, it runs beside the server: any name" "$W/out"
check "it says that the old ejabberd ran" grep -q "WHILE THE OLD SERVER RAN" "$W/out"
# the list where it says it is; one line's keep made a drop, as one does it
list=$(sed -n 's/^the list to begin with, .*IMPORT_LIST=//p' "$W/out")
check "its list has them all" [ "$(grep -c "^keep .*@" "$list")" = 5 ]
sed -i "s/^keep left@/drop left@/" "$list"; cp "$list" "$W/list"; given+=" IMPORT_LIST=$W/list"
check "and is taken back as it is, with one who does not come" eval 'dry "$given" && grep -q "nothing stands in the way" "$W/out"'

echo "--- 4: the import, broken off"
one ejabberdctl register late $A pw-late >/dev/null
one ejabberdctl stop >/dev/null; one ejabberdctl stopped >/dev/null
check "the dumps once more, of the stopped servers" dumps files
check "nothing says now that the old server ran" eval 'dry "$given" && ! grep -q "WHILE THE OLD" "$W/out" && grep -q "the dump is of" "$W/out"'
printf '#!/bin/sh\nawk -v t="$1" -v n="$2" '"'"'$1 == t && $2 == n { $1 = $2 = ""; sub(/^  /, ""); print }'"'"' "%s"\n' "$W/records" > "$W/dnsq"
chmod +x "$W/dnsq"; export DNSQ=$W/dnsq
echo "SOA $A x" > "$W/records"
# the operator's own compose file: no ports on this machine; and with it a database's disk that is too small
mkdir -p "$state"
local_yaml() { { echo 'services:'; echo "  ejabberd: {ports: !reset [], logging: {driver: $RIG_LOG}}"; [ -z "${S3UPLOADS_IMAGE:-}" ] || echo "  s3uploads: {ports: !reset []}"; [ -z "${1:-}" ] || printf 'volumes:\n  postgres:\n    driver: local\n    driver_opts: {type: tmpfs, device: tmpfs, o: "size=%s"}\n' "$1"; } > "$state/compose.local.yaml"; }
local_yaml
setup() { do_ 4 "make setup" "${words[@]}" "ADMIN_USERNAME=boss=>ADMIN_USERNAME=boss ADMIN_PASSWORD=long-secret-word $given"; }
here_now() { "$ENGINE" ps -aq --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME"; "$ENGINE" volume ls -q --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME"; "$ENGINE" network ls -q --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME"; }
# (compose goes by COMPOSE_PROJECT_NAME, this test's, and not by the name in compose.env)
nothing_left() { [ -z "$(here_now)" ] && [ ! -e "$state/importing" ] && [ ! -e "$state/imported" ] && [ ! -e "$state/old-files" ]; }
pg_of() { "$ENGINE" ps -q --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME" --filter label=com.docker.compose.service=postgres; }
# broken_at WORD COMMAND: setup, and COMMAND when it has come to WORD
broken_at() {
    local pid at=$1; : > "$W/out"
    setup > "$W/said" 2>&1 & pid=$!
    wait_for 300 eval 'grep -q "$at" "$W/out" || ! kill -0 $pid 2>/dev/null'
    grep -q "$1" "$W/out" || { cat "$W/out"; echo "FAIL  the test: it did not come to '$1'"; fail=1; rc=0; wait $pid || rc=$?; return 0; }
    eval "$2"; rc=0; wait $pid || rc=$?
}
broken_at "== tables" '"$ENGINE" kill "$(pg_of)" >/dev/null'
check "the database goes away: it fails, and says so" eval '[ $rc != 0 ] && grep -q "nothing of it is there" "$W/out"'
check "  and nothing of it is left" nothing_left
local_yaml 300m
broken_at "== check" '"$ENGINE" exec "$(pg_of)" sh -c "cat /dev/zero > /var/lib/postgresql/data/filler" 2>/dev/null || true'
grep "import:" "$W/out" | head -n 3 | cut -c1-300 | sed 's/^/      /'
check "its disk is full: it fails" eval '[ $rc != 0 ] && grep -qi "no space left" "$W/out"'
check "  and nothing of it is left" nothing_left
local_yaml
# (all of the processes at once, as when the machine goes: nothing can take itself back)
broken_at "== accounts" 'DOMAIN=$A "$tree/migrate/migrate.sh" undo > "$W/second" 2>&1 || true; for p in $(pgrep -f "$tree/(migrate/migrate|setup)\.sh|$W/move/one"); do [ "$p" = $$ ] || [ "$p" = "$BASHPID" ] || kill -KILL "$p" 2>/dev/null || true; done'
check "a second make setup meanwhile takes nothing away" eval 'grep -q "is going on (process [0-9]*)" "$W/second"'
check "killed: it has left something, and says what is under way" eval '[ $rc != 0 ] && [ -n "$(here_now)" ] && [ -e "$state/importing" ]'
check "  and make up starts nothing on it" eval '! make -C "$tree" --no-print-directory -s up DOMAIN=$A > "$W/up" 2>&1 && grep -q "was broken off" "$W/up"'
echo "--- the same command, to its end"
rc=0; setup || rc=$?
sed 's/^/      /' "$W/out" | cut -c1-200
check "it clears up first, and the import is whole" eval 'grep -q "is taken away again" "$W/out" && grep -q "everything accounted for" "$W/out" && grep -q "import: done" "$W/out"'
check "then it stops for the DNS records, which lead to the old servers" eval '[ $rc != 0 ] && grep -q "then the same command again" "$W/out"'
awk -v d=$A '$2 == "IN" { n = $1 == "@" ? d : $1 "." d; t = $3; sub(/^[^ ]+ +IN +[A-Z]+ +/, ""); print t, n, $0 }' "$state/dns.zone" >> "$W/records"
awk '$2 == "IN" { print $3, $1, $0 }' "$state/dns.zone" | sed 's/ [^ ]* IN [A-Z]* / /' >> "$W/records"
make -C "$tree" --no-print-directory -s certs-selfsigned DOMAIN=$A >/dev/null 2>&1
# (as if the machine had gone in the moment after its end: the mark is left, and nothing may go for it)
echo "$COMPOSE_PROJECT_NAME" > "$state/importing"
DNS_CHECK=0 setup || true
cp "$W/out" "$W/done"
tail -n 20 "$W/out" | sed 's/^/      /' | cut -c1-200
check "with them it goes on to the end, and imports nothing again" eval 'grep -q "import: one two is there already" "$W/out" && grep -q "setup: done" "$W/out"'
# (these accounts have the SCRAM-SHA-1 form of their password alone: a client that takes it)
as() { "$ENGINE" run --rm --network "container:$(compose ps -q ejabberd)" -e PYTHONDONTWRITEBYTECODE=1 -v "$here/migrate/client.py:/c/client.py:ro,z" -v "$here/xmpp-client.py:/c/xmpp_client.py:ro,z" \
    "$PYTHON_IMAGE" python3 /c/client.py "$1" localhost 5223 "$2" "$3" > "$W/in" 2>&1; }
signs_in() { as login "$1" "$2"; grep -q '^login: accepted' "$W/in"; }
check "ann signs in with her password" wait_for 90 signs_in ann@$A pw-ann
check "and has her contact" eval 'as roster ann@$A pw-ann; grep -q "bob@$B" "$W/in"'
check "the other ann with hers" signs_in ann@$B pw-other
check "and not with the first one's" eval '! signs_in ann@$B pw-ann'
check "who came last signs in too" signs_in late@$A pw-late
check "and cat of the third domain" signs_in cat@$C pw-cat
check "who was dropped does not" eval '! signs_in left@$B pw-left'
check "the administrator with his" signs_in boss@$A long-secret-word
upload() { compose exec -T ejabberd sh -c "cat /opt/ejabberd/upload/$1"; }
check "the files are where the server gives them out: the first domain's, the others'" eval 'upload "$slot/a.txt" | cmp -s - "$W/a.txt" && [ "$(upload "$C/$slot3/c.txt")" = three ] && [ "$(upload "$B/$(slot_of ann@$B "*")/b.txt")" = two ]'
check "the rooms' old addresses are served, the one that was typed too, and no conference. beside them" eval 'for a in old.$B rooms.far.example; do compose exec -T ejabberd ejabberdctl muc_online_rooms $a >/dev/null || exit 1; done; compose exec -T ejabberd ejabberdctl muc_online_rooms muc.$B >/dev/null && ! compose exec -T ejabberd ejabberdctl muc_online_rooms conference.$B >/dev/null 2>&1'
# (curl's way: the name in the address, the server at hand)
fetch() { "$ENGINE" run --rm --network "container:$(compose ps -q ejabberd)" "$PYTHON_IMAGE" python3 -c 'import http.client, ssl, sys
c = http.client.HTTPSConnection("localhost", 5443, context=ssl._create_unverified_context()); c.request("GET", sys.argv[2], headers={"Host": sys.argv[1] + ":5443"})
r = c.getresponse(); sys.stdout.buffer.write(r.read()) if r.status == 200 else sys.exit("%d" % r.status)' "$@"; }
if [ -z "${S3UPLOADS_IMAGE:-}" ]; then
    echo "--- old links to an ejabberd at its own address, without a proxy"
    check "one of the first domain" eval 'fetch "$A" "/upload/$slot/a.txt" | cmp -s - "$W/a.txt"'
    check "one of the third" eval '[ "$(fetch "$C" "/upload/$slot3/c.txt")" = three ]'
fi
if [ -n "${S3UPLOADS_IMAGE:-}" ]; then
    echo "--- the files, into the store"
    check "setup says how" grep -q "make uploads-to-s3 DOMAIN=$A moves them into the store" "$W/done"
    (cd "$tree"; bash -c "$(grep -o "make uploads-to-s3 DOMAIN=[^ ]*" "$W/done" | head -n 1)") > "$W/s3" 2>&1 && rc=0 || rc=$?
    sed 's/^/      /' "$W/s3"
    check "make uploads-to-s3 moves the files that came" eval '[ $rc = 0 ] && grep -q "^done: 3 files, .* moved; 0 were deleted meanwhile" "$W/s3"'
    check "its room on the disk is free, its size stays" eval 'read -r size blocks <<<"$(compose exec -T ejabberd stat -c "%s %b" "/opt/ejabberd/upload/$slot/a.txt")" && [ "$size" = 200000 ] && [ "$blocks" -lt 100 ]'
    "$ENGINE" run --rm --network "container:$(compose ps -q ejabberd)" "$PYTHON_IMAGE" python3 -c 'import sys, urllib.request as u
sys.stdout.buffer.write(u.urlopen(u.Request("http://s3uploads:5445/files/" + sys.argv[1], headers={"Host": sys.argv[2]})).read())' "$slot/a.txt" "upload.$A" > "$W/got" 2>"$W/err" || cat "$W/err"
    check "and its link gives it out whole, from the store" cmp -s "$W/got" "$W/a.txt"
    check "the store has it" eval 'compose exec -T rustfs sh -c "find /data -name xl.meta" | grep -q "a.txt"'
fi
echo "--- the pages' other commands"
# more TEXT WITH...: the command with TEXT in it between backquotes on the page of details, or in its text
more() {
    local text=$1 line p; shift
    line=$(tr '\n' ' ' < "$root/docs/migrate-details.md" | grep -o '`[^`]*`' | tr -d '`' | grep -F -- "$text" | head -n 1); [ -n "$line" ] || { echo "no command with '$text' on the page"; return 1; }
    for p; do line=${line//"${p%%=>*}"/"${p#*=>}"}; done
    echo "      \$ $line"; (cd "$tree"; bash -c "$line") > "$W/more" 2>&1 || { sed 's/^/      /' "$W/more" | tail -n 5; return 1; }
}
ctl="ejabberdctl=>$COMPOSE --env-file $state/compose.env exec -T ejabberd ejabberdctl"
check "the name of who was dropped is closed" eval '! compose exec -T ejabberd ejabberdctl register left $B new-word >/dev/null 2>&1'
check "and is given back as the page says" eval 'more "remove_tombstone" "$ctl" "NAME DOMAIN=>left $B" && more "ejabberdctl register" "$ctl" "NAME DOMAIN PASSWORD=>left $B new-word" && signs_in left@$B new-word'
check "quota.sh lists, and gives one the limit back" eval 'more "quota.sh <domain> list" "<domain>=>$A" && more "quota.sh <domain> reset" "<domain>=>$A"'
check "make dns prints every address of the rooms" eval 'make -C "$tree" --no-print-directory -s dns DOMAIN=$A IP=127.0.0.1 > "$W/more" 2>&1 && grep -q "^old  *IN A" "$W/more" && grep -q "^rooms.far.example.  *IN A" "$W/more"'
check "another main address later: no room is lost by it" eval 'make -C "$tree" --no-print-directory -s env DOMAIN=$A IP=127.0.0.1 ROOMS_AT=old.$B ROOMS_ALSO="muc.$B rooms.far.example=$B" CONVERTED=yes > "$W/more" 2>&1 && grep -q "^ROOMS_AT=old.$B=$B$" "$state/compose.env"'
check "the dumps go" eval 'awk "/^## Afterwards/,0" "$page" | grep -qx "rm -rf /srv/move" && one sh -c "rm -rf /srv/move/*" && [ -z "$("$ENGINE" unshare ls "$W/old")" ]'
check "a second import is refused" eval '! setup && grep -q "is set up already" "$W/out"'
# (but for the command itself, which this test prints)
check "no password is in what it said" eval '! cat "$W/out" "$W/said" "$W/done" | grep -v "^ *\$ " | grep -q "pw-ann\|pw-other\|long-secret"'
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
