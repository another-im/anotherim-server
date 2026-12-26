#!/usr/bin/env bash
# The move from ProcessOne's ejabberd package to the image, and back, by the
# steps of docs/move-from-package.md: its command blocks are read out of the
# page and run one after another in ONE shell, as somebody pastes them.
#
#   sudo MOVE_ON_THIS_MACHINE=1 tests/move-package.sh
#
# It is for a THROW-AWAY Debian 13 machine with systemd (a virtual one), as
# root, with ENGINE (podman or docker) installed: it installs PostgreSQL and
# the package, and leaves what it made. It stops where ejabberd is
# installed already. IMAGE is the image moved to; the page's without it.
#
# The server to be moved is a grown one: one host's SQL schema, passwords
# kept as SCRAM-SHA-1 alone, FAST tokens in Mnesia, uploads in a directory
# outside /opt/ejabberd (the page's X), a component on the loopback, with
# NODE=<name> an Erlang node of that name on a port of its own; ROWS
# (200000) more messages in the archive.
# Checked before, after the move and after the way back, ROUNDS (2) times
# over: password, FAST token, contact, archive (one's own, a room's),
# offline message, vCard, PEP, bookmark, block list, a closed room's roles,
# an upload of each server read from the other, the component. What each
# server wrote is there on the other. Also: a yml with a module the image
# has not is refused by name; both units never run at once; killed, the
# unit starts the server again. A client beside it asks for
# the stream every 0.1 s: the longest time without an answer is printed for
# each way. Exit status 0 when every check holds.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
[ "${MOVE_ON_THIS_MACHINE:-}" = 1 ] && [ "$(id -u)" = 0 ] || { echo "as root, on a machine to be thrown away, with MOVE_ON_THIS_MACHINE=1"; exit 2; }
! id ejabberd >/dev/null 2>&1 || { echo "ejabberd is on this machine already: a fresh one is needed"; exit 2; }
page=$root/docs/move-from-package.md D=chat.example.org ROWS=${ROWS:-200000}
w=$(mktemp -d); : > "$w/asked"
export DEBIAN_FRONTEND=noninteractive
cleanup() { [ -z "${asker:-}" ] || kill "$asker" 2>/dev/null || true; [ -z "${person:-}" ] || kill "$person" 2>/dev/null || true; rm -rf "$w"; }
on_exit cleanup

# --- the old server
# ProcessOne's package of the image's release (the image itself is built from source)
url=https://github.com/processone/ejabberd/releases/download/26.12/ejabberd_26.12-1_amd64.deb
sum=1f951eaed19a0eda55dd40515781bca923a587a855b75e628a6508bea588e2e1
apt-get install -y -q postgresql curl python3 openssl >/dev/null 2>&1
curl -fsSL -o "$w/ejabberd.deb" "$url"; echo "$sum  $w/ejabberd.deb" | sha256sum -c - >/dev/null
systemctl mask ejabberd >/dev/null 2>&1       # (its own first configuration asks Let's Encrypt for a certificate)
apt-get install -y -q "$w/ejabberd.deb" >/dev/null 2>&1; systemctl unmask ejabberd
sql() { su postgres -c 'psql -v ON_ERROR_STOP=1 -qAt -d ejabberd' <<<"$1"; }
su postgres -c "psql -q -c \"create role ejabberd login password 'pg-secret'\" -c 'create database ejabberd owner ejabberd encoding UTF8 template template0'"
install -d -o ejabberd -g ejabberd /srv/uploads
cd /opt/ejabberd/conf
openssl req -x509 -nodes -newkey rsa:2048 -keyout k -out c -days 30 -subj /CN=$D -addext "subjectAltName=DNS:$D,DNS:*.$D" 2>/dev/null
cat c k > own.pem; rm c k; chown ejabberd: own.pem; chmod 600 own.pem
cat > ejabberd.yml <<'Y'
hosts: [chat.example.org]
loglevel: info
certfiles: [/opt/ejabberd/conf/own.pem]
acme: {auto: false}
default_db: sql
auth_method: sql
auth_password_format: scram
auth_scram_hash: sha
disable_sasl_mechanisms: [SCRAM-SHA-256, SCRAM-SHA-256-PLUS, SCRAM-SHA-512, SCRAM-SHA-512-PLUS]
sql_type: pgsql
sql_server: localhost
sql_database: ejabberd
sql_username: ejabberd
sql_password: pg-secret
listen:
  - {port: 5222, ip: "::", module: ejabberd_c2s, starttls_required: true}
  - {port: 5223, ip: "::", module: ejabberd_c2s, tls: true}
  - {port: 5269, ip: "::", module: ejabberd_s2s_in}
  - {port: 5445, ip: "127.0.0.1", module: ejabberd_http, request_handlers: {/files: mod_http_upload}}
  - {port: 5348, ip: "127.0.0.1", module: ejabberd_service, hosts: {bridge.chat.example.org: {password: bridge-secret}}}
access_rules:
  local: {allow: local}
acl:
  local: {user_regexp: ""}
modules:
  mod_adhoc: {}
  mod_admin_extra: {}
  mod_auth_fast: {db_type: mnesia}
  mod_blocking: {}
  mod_caps: {}
  mod_carboncopy: {}
  mod_disco: {}
  mod_http_upload: {docroot: /srv/uploads, put_url: "http://upload.@HOST@/files"}
  mod_last: {}
  mod_mam: {default: always, assume_mam_usage: true}
  mod_muc: {access_create: local, access_persistent: local, default_room_options: {persistent: true, mam: true}}
  mod_offline: {}
  mod_ping: {}
  mod_privacy: {}
  mod_private: {}
  mod_pubsub: {plugins: [flat, pep]}
  mod_push: {}
  mod_roster: {versioning: true}
  mod_stream_mgmt: {}
  mod_vcard: {}
Y
if [ -n "${NODE:-}" ]; then
    echo "127.0.1.9 $NODE" >> /etc/hosts
    printf '%s\n' "ERLANG_NODE=ejabberd@$NODE" INET_DIST_INTERFACE=127.0.1.9 ERL_DIST_PORT=5210 >> ejabberdctl.cfg
fi
cd "$root"
systemctl start ejabberd
running() { ejabberdctl status >/dev/null 2>&1; }
check "the package runs" wait_for 60 running

# --- people: a client that knows SCRAM-SHA-1 alone
sed -e 's/password, hash_="sha256"/password, hash_="sha1"/' -e 's/"SCRAM-SHA-256", scram.first/"SCRAM-SHA-1", scram.first/' -e "s/mechanism='SCRAM-SHA-256'/mechanism='SCRAM-SHA-1'/" "$here/xmpp-client.py" > "$w/client.py"
c() { local cmd=$1; shift; timeout 60 python3 "$w/client.py" "$cmd" localhost 5223 "$@" 2>&1 || true; }
for u in ann bob carol erin; do ejabberdctl register $u $D secret-$u >/dev/null 2>&1; done
c roster ann@$D secret-ann bob@$D Bob >/dev/null
c send bob@$D secret-bob ann@$D "the first day" >/dev/null
c keep ann@$D secret-ann >/dev/null
c block ann@$D secret-ann carol@$D >/dev/null
c closedroom ann@$D secret-ann closed@conference.$D bob@$D carol@$D >/dev/null
c groupchat ann@$D secret-ann room@conference.$D ann "hello room" >/dev/null
c bookmark ann@$D secret-ann room@conference.$D >/dev/null
c send bob@$D secret-bob erin@$D "waiting for erin" >/dev/null
token=$(c token bob@$D secret-bob phone | sed -n 's/^token //p')
sql "insert into archive(username, timestamp, peer, bare_peer, xml, txt, kind, nick, origin_id)
     select 'user' || n % 500, 1700000000000000 + n * 1000000::bigint, 'peer' || n % 40 || '@$D', 'peer' || n % 40 || '@$D',
            '<message from=''peer@$D'' to=''user@$D'' type=''chat''><body>' || repeat(md5(n::text), 14) || '</body></message>', repeat(md5(n::text), 14), 'chat', '', ''
     from generate_series(1, $ROWS) n; analyze archive"
upload() { c upload ann@$D secret-ann upload.$D http://localhost:5445 | sed -n 's/^get \(http.*\)/\1/p'; }
echo "old-server $(upload)" > "$w/files"
echo "      the database: $(sql 'select pg_size_pretty(pg_database_size(current_database()))'), $(sql 'select count(*) from archive') archived messages; hashes: $(sql 'select distinct type from users' | xargs)"

# a gateway: a component that comes back by itself every two seconds
cat > "$w/bridge.py" <<'P'
import hashlib, re, socket, time
while True:
    try:
        s = socket.create_connection(("127.0.0.1", 5348), 5)
        s.sendall(b"<stream:stream xmlns='jabber:component:accept' xmlns:stream='http://etherx.jabber.org/streams' to='bridge.chat.example.org'>")
        i = re.search(rb"id=['\"]([^'\"]+)", s.recv(4096)).group(1).decode()
        s.sendall(("<handshake>%s</handshake>" % hashlib.sha1((i + "bridge-secret").encode()).hexdigest()).encode())
        s.settimeout(None)
        while s.recv(4096): pass
    except Exception: pass
    time.sleep(2)
P
python3 "$w/bridge.py" & person=$!
# somebody who asks for the stream all the time: `down SECONDS` whenever an answer comes after a pause
cat > "$w/ask.py" <<'P'
import socket, sys, time
last = time.time()
while True:
    try:
        s = socket.create_connection(("127.0.0.1", 5222), 1); s.settimeout(1)
        s.sendall(b"<stream:stream xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams' to='chat.example.org' version='1.0'>")
        got = b""
        while b"starttls" not in got:
            d = s.recv(4096)
            if not d: raise OSError
            got += d
        s.close(); now = time.time()
        if now - last > 0.7: print("down %.1f" % (now - last), flush=True)
        last = now
    except OSError: pass
    time.sleep(0.1)
P
python3 "$w/ask.py" >> "$w/asked" & asker=$!
pause() { sleep 1; sed -n 's/^down //p' "$w/asked" | sort -n | tail -1; : > "$w/asked"; }

have() {    # what people have, a line each: yes or no
    local r u
    say() { if grep -q -- "$2" <<<"$r"; then echo "$1: yes"; else echo "$1: no ($(tail -1 <<<"$r" | cut -c1-100))"; fi; }
    r=$(c roster ann@$D secret-ann); say "password and contact" "^contact bob@$D Bob"
    r=$(c tokenlogin bob@$D "$token" phone); say "a phone's token, no password" "^token login: accepted"
    r=$(c archive bob@$D secret-bob bob@$D); say "archive" "archived: the first day"
    r=$(c mammuc bob@$D secret-bob room@conference.$D bob); say "a room's history" "^archived room@.*hello room"
    r=$(c held ann@$D secret-ann); say "vCard with a photo" '^vcard photo: [1-9]'; say "a PEP item" '^pep k1: yes'
    r=$(c pepids ann@$D secret-ann urn:xmpp:bookmarks:1); say "bookmark" "^items: .*room@conference.$D"
    r=$(c blocked ann@$D secret-ann carol@$D); say "block list" '^error: .* blocked='     # (blocked=yes on the image alone: a patch)
    r=$(c roommembers ann@$D secret-ann closed@conference.$D | sort | xargs); say "a closed room's roles" "admin bob@$D.*member carol@$D.*owner ann@$D"
    while read -r u; do r=$(python3 "$w/client.py" fetch "${u#* }" http://localhost:5445 2>&1 || true); say "a file sent to the ${u%% *}" '^fetch: 200'; done < "$w/files"
    r=$(ss -Htn state established '( sport = :5348 )'); say "the gateway is connected" 5348
}
all_there() {   # all_there WHEN
    local out; wait_for 20 eval 'ss -Htn state established "( sport = :5348 )" | grep 5348 >/dev/null' || true
    out=$(have); check "$1: $(grep -c ': yes$' <<<"$out") of $(grep -c . <<<"$out") are there" eval '! grep -q ": no" <<<"$out"'; grep ': no' <<<"$out" | sed 's/^/      /' || true
}
all_there "before"

# --- the page's blocks, in its order: 1 the variables, then the steps, the way back the last
ENGINE_=${ENGINE##*/}
block() {
    awk -v want="$1" '/^ *```sh$/ { n++; b = 1; next } /^ *```$/ { b = 0 } b && n == want { print }' "$page" |
        sed -E 's/^   ? ?//' | sed -e "s|^E=podman .*|E=$ENGINE_|" ${IMAGE:+-e "s|^IMAGE=.*|IMAGE=$IMAGE|"} \
            -e 's|^X="" .*|X="-v /srv/uploads:/srv/uploads"|' ${IMAGE:+-e "s|^\$E pull .*|:|"}
}
number() { awk -v text="$1" '/^ *```sh$/ { n++ } index($0, text) { print n; exit }' "$page"; }    # the block TEXT stands in
start_shell() {
    ran=0; rm -rf "$w/steps"; mkdir "$w/steps"; mkfifo "$w/steps/in"
    (cd / && exec bash --norc -c 'while read -r f <&3; do . "$f" > "$f.out" 2>&1; echo $? > "$f.tmp"; mv "$f.tmp" "$f.rc"; done' 3< "$w/steps/in" </dev/null) &
    exec 4> "$w/steps/in"
}
step() {    # step TEXT: the page's block with TEXT in it; its output in $out, the seconds in $took
    ran=$((ran + 1)); local f=$w/steps/$ran t; t=$(date +%s)
    block "$(number "$1")" > "$f"; [ -s "$f" ] || { echo "the page has no block with: $1"; exit 1; }
    echo "$f" >&4; until [ -e "$f.rc" ]; do sleep 0.1; done
    out=$(cat "$f.out") took=$(($(date +%s) - t))
}
says() { check "$1 ($took s)" grep -qE -- "$2" <<<"$out"; grep -qE -- "$2" <<<"$out" || tail -15 <<<"$out" | cut -c1-300 | sed 's/^/      /'; }
silent() { check "$1 ($took s)" [ -z "$out" ]; [ -z "$out" ] || head -15 <<<"$out" | cut -c1-300 | sed 's/^/      /'; }

for round in $(seq "${ROUNDS:-2}"); do
    echo "--- round $round: there"
    rm -f /etc/systemd/system/chat-image.service; systemctl daemon-reload
    start_shell
    step 'H=$(readlink'; says "the variables: $(tail -1 <<<"$out")" "^home /opt/ejabberd, user [0-9]+:[0-9]+, Mnesia /opt/ejabberd/database/ejabberd@"
    step 'ejabberdctl status        #'; says "1: the version" "ejabberd 26\.12.* is running"
    step 'grep -rlE'; silent "2: nobody else calls it"
    step 'grep -nE'; says "3: the uploads' directory is named" "/srv/uploads"; says "3: and the ports" ":5223"
    step 'X=""'
    step 'THE CHECK ITSELF'; says "4: the image takes the file" "^THE IMAGE TAKES THE FILE: [0-9]+ modules"
    if [ $round = 1 ]; then
        cp -p /opt/ejabberd/conf/ejabberd.yml "$w/yml"; echo '  mod_nothere: {}' >> /opt/ejabberd/conf/ejabberd.yml
        step 'THE CHECK ITSELF'; says "4: with a module it has not: refused by its name" "^REFUSED: .*unknown ejabberd module: mod_nothere"
        cat "$w/yml" > /opt/ejabberd/conf/ejabberd.yml
    fi
    step 'cat > /etc/systemd/system/chat-image.service'; says "5: the unit, with the uploads in it" "^ExecStart=.*-v /srv/uploads:/srv/uploads.*SPOOL_DIR=/opt/ejabberd/database/"
    step 'cat > $B/counts.sql'; says "6: the numbers and the dump" "^[3-9][0-9]$"; says "6: the gateway is counted, the database's connections are not" "^ +1 127\.0\.0\.1:5348$"; check "6: nothing else is" [ "$(wc -l < /srv/chat/backup/parts)" = 1 ]
    echo "      the dump: $(du -h /srv/chat/backup/database.dump | cut -f1)"
    check "until here nothing was interrupted" eval '[ -z "$(pause)" ]'
    step 'systemctl stop ejabberd; systemctl is-active'; says "7: the old server is stopped" "^inactive"; check "7: and nothing of it runs" eval '! pgrep -u ejabberd beam.smp'
    rm -rf /srv/chat/backup/mnesia; step 'cp -a "$M"'; silent "8: the copy of Mnesia"
    step 'systemctl start chat-image'; says "9: the new one answers" "ejabberd 26\.12 is running"
    echo "      without an answer for $(pause) s"
    check "it is the image that runs" eval '[ -n "$($ENGINE ps -q --filter name=chat-image)" ] && [ "$(systemctl is-active ejabberd)" != active ]'
    all_there "after the move"
    step 'diff $B/ports -'; says "10: ports and numbers as before, no error" "^$|^[0-9,]+[acd][0-9,]+$|^[<>] push"
    check "the log is in the journal, each line once" eval '[ "$(journalctl -u chat-image --no-pager -o cat | grep -c "Start accepting TLS connections at \[::\]:5223")" = 1 ] || { [ $round != 1 ] && [ "$(journalctl -u chat-image --no-pager -o cat | grep -c "Start accepting TLS connections at \[::\]:5223")" -ge 2 ]; }'
    c send bob@$D secret-bob ann@$D "written on the image $round" >/dev/null
    echo "image $(upload)" >> "$w/files"
    if [ $round = 1 ]; then
        r=$(c classic erin@$D secret-erin 4); check "the message that waited for her since the old server is delivered" grep -q 'waiting for erin' <<<"$r"
        step 'systemctl enable chat-image'; says "13: it starts with the machine, the package is held" "set on hold"
        pause >/dev/null; pkill -KILL beam.smp; check "killed, it comes back by itself" eval 'sleep 2; wait_for 60 running'; echo "      after $(pause) s"
        systemctl unmask ejabberd >/dev/null 2>&1; systemctl start ejabberd; sleep 2
        check "somebody starts the old one: the new one stops, never both" eval '[ "$(systemctl is-active chat-image)" != active ] && [ "$(pgrep -c beam.smp)" = 1 ]'
        systemctl stop ejabberd; systemctl mask ejabberd >/dev/null 2>&1; systemctl start chat-image; wait_for 60 running; pause >/dev/null
    fi
    echo "--- round $round: back"
    step 'systemctl disable --now chat-image'; says "the way back: the old server answers" "ejabberd 26\.12.* is running|is started"
    wait_for 30 running || true; echo "      without an answer for $(pause) s"
    check "it is the package that runs" eval '[ "$(systemctl is-active ejabberd)" = active ] && [ -z "$($ENGINE ps -q --filter name=chat-image)" ]'
    r=$(c archive ann@$D secret-ann ann@$D); check "what was written on the image is in the archive" grep -q "written on the image $round" <<<"$r"
    all_there "after the way back"
    apt-mark unhold ejabberd >/dev/null 2>&1 || true
    exec 4>&-
done
errors=$(grep -E '\[(error|critical)\]' /opt/ejabberd/logs/ejabberd.log | cut -c1-250 | sort -u -k4 || true)
[ -z "$errors" ] || { echo "      errors in the log:"; head -20 <<<"$errors" | sed 's/^/      /'; }
exit "$fail"
