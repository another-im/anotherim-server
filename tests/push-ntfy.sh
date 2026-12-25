#!/usr/bin/env bash
# Pushes through a deployment's own UnifiedPush server (NTFY=1), live: a
# message and a call for ann, whose phone hangs on ntfy, by the server, apushd,
# the operator's TLS proxy and ntfy (docs/ntfy.md).
#
#   tests/push-ntfy.sh [ejabberd|prosody|openfire]     `make test-push-ntfy [SERVER=]`
#
# IMAGE and APUSHD_IMAGE are the images; APUSHD_PRIVATE_IMAGE one of apushd that
# knows `privateHost` (0.6-rc3 on), for the rows of a network of one's own;
# without it they are left out. The phone is tests/push-ntfy.mjs in NODE_IMAGE.
#
# The proxy is nginx with the very block of docs/ntfy.md, its names, its
# certificate and ntfy's address changed; its certificate is of an authority
# made here, which apushd is given as its only one. No container but ntfy's has
# a way out, and ntfy's packets are watched. First the proxy's name has a
# "public" address (a range nobody uses), then a private one.
#
# Checked: the port on the host's loopback alone; an account made by the page's
# commands; the endpoint registered; a message and a call at once, by WebSocket
# and by a JSON stream; nothing of who or what in ntfy's store and log; a push
# while the phone was away; each side restarted; strangers; the limits; make
# check; no request of ntfy's own; NTFY=0 and 1 again with the account and the
# endpoint; a private address: refused, or with APUSHD_PRIVATE_IMAGE taken for
# that one name and port; started without any way out; a phone away for more
# than four days. KEEP=1 leaves the project. ~6 min.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-${SERVER:-ejabberd}}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
IMAGE=${IMAGE:?IMAGE=<the $SERVER image>}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:0.6.0-rc2}
NODE_IMAGE=${NODE_IMAGE:-docker.io/library/node:22-alpine}
NGINX_IMAGE=${NGINX_IMAGE:-docker.io/library/nginx:1.28-alpine}
NTFY_PORT=${NTFY_PORT:-15451}
project anotherim-push-ntfy-$SERVER
project_free
P=$COMPOSE_PROJECT_NAME DOMAIN=ntfy-$SERVER.test
state=$root/state/$DOMAIN host=ntfy.$DOMAIN
rig=$state/rig
cd "$root"
mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
menv() { mk env IP=192.0.2.80 SERVER=$SERVER IMAGE="$IMAGE" REGISTRATION_TIMEOUT=infinity NTFY_PORT=$NTFY_PORT APUSHD_IMAGE="$apushd" "$@" 2>&1; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
dc() { compose "$@"; }      # (docs/ntfy.md's word)
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
phones() { "$ENGINE" rm -f -t 0 "$P-ws" "$P-json" "$P-watch" >/dev/null 2>&1 || true; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: COMPOSE_FILE=$COMPOSE_FILE $COMPOSE --env-file $state/compose.env down -v; $ENGINE rm -f $P-ws $P-json $P-watch"; return; fi
    phones
    [ ! -f "$state/rig.yaml" ] || compose down -v >/dev/null 2>&1 || true
    wipe
}
on_exit cleanup
wipe
apushd=$APUSHD_IMAGE

out=$(menv NTFY=1) || { echo "$out"; exit 1; }
mkdir -p "$rig"; chmod 755 "$rig"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj "/CN=push-ntfy rig" \
    -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign -keyout "$rig/ca.key" -out "$rig/ca.pem" 2>/dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$DOMAIN" -keyout "$rig/key.pem" -out "$rig/csr" 2>/dev/null
printf 'subjectAltName=DNS:%s,DNS:*.%s\n' $DOMAIN $DOMAIN > "$rig/ext"
openssl x509 -req -in "$rig/csr" -CA "$rig/ca.pem" -CAkey "$rig/ca.key" -CAcreateserial -days 30 -extfile "$rig/ext" -out "$rig/crt.pem" 2>/dev/null
cat "$rig/crt.pem" "$rig/key.pem" > "$state/certs/server.pem"
# the page's block; the same once more on 8443 and for another name, which
# apushd may never reach on a private address
{ echo 'events {} http { access_log off; map $http_upgrade $x { default 1; }'
  sed -n '/```nginx/,/```$/p' docs/ntfy.md | grep -v '```' |
      sed "s/chat\.example\.org/$DOMAIN/; s|\(ssl_certificate  *\)[^ ;]*;|\1/rig/crt.pem;|; s|\(ssl_certificate_key  *\)[^ ;]*;|\1/rig/key.pem;|; s/127\.0\.0\.1:5451/10.213.78.5:8080/"
  echo "server { listen 8443 ssl; listen 443 ssl; server_name other.$DOMAIN; ssl_certificate /rig/crt.pem; ssl_certificate_key /rig/key.pem; location / { proxy_pass http://10.213.78.5:8080; proxy_set_header X-Forwarded-For \$remote_addr; } }"
  echo '}'; } > "$rig/nginx.conf"
chmod 644 "$rig"/*.pem "$rig/nginx.conf" "$state/certs/server.pem"
grep -q "server_name $host;" "$rig/nginx.conf" && grep -q 'proxy_pass http://10.213.78.5:8080;' "$rig/nginx.conf" || { echo "FAIL  docs/ntfy.md has no nginx block for this"; exit 1; }

# overlay WHERE [closed|off]: the rig's overlay. WHERE is the network, public
# or lan, the proxy has its names on and apushd stands in beside the
# deployment's own; closed: ntfy has no way out either; off: without ntfy and proxy
overlay() {
    { echo "services:"
      echo "  $SERVER: {ports: !reset []}"
      [ $SERVER = ejabberd ] || echo "  turn: {ports: !reset []}"
      echo "  postgres: {command: [postgres, -c, fsync=off, -c, synchronous_commit=off]}"
      echo "  apushd: {environment: {APUSHD_LOG: debug, SSL_CERT_FILE: /rig/ca.pem}, networks: [default, $1], volumes: ['$rig:/rig:ro,z'], logging: {driver: $RIG_LOG}}"
      if [ "${2:-}" != off ]; then
          # (ntfy's address stays over its restarts, as the host's loopback does)
          echo "  ntfy: {networks: {ntfy: {ipv4_address: 10.213.78.5}}}"
          echo "  front: {image: $NGINX_IMAGE, networks: {ntfy: {}, $1: {aliases: [$host, other.$DOMAIN]}}, volumes: ['$rig:/rig:ro,z'],"
          echo "    command: [nginx, -c, /rig/nginx.conf, -g, 'daemon off;'], restart: unless-stopped}"
      fi
      echo "networks:"
      echo "  default: {internal: true}"
      echo "  $1: {internal: true, ipam: {config: [{subnet: $([ "$1" = lan ] && echo 10.213.77.0/24 || echo 192.88.99.0/24)}]}}"
      [ "${2:-}" = off ] || echo "  ntfy: {internal: $([ "${2:-}" = closed ] && echo true || echo false), ipam: {config: [{subnet: 10.213.78.0/24}]}}"
    } > "$state/rig.yaml"
    export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$state/rig.yaml
}
up() { mk up >"$rig/up.log" 2>&1 || { tail -20 "$rig/up.log"; compose ps -a; exit 1; }; }
id() { compose ps -q "$1"; }
healthy() { compose exec -T ntfy wget -q -O - http://127.0.0.1:8080/v1/health 2>/dev/null | grep '"healthy":true' >/dev/null; }
connected() { compose logs apushd 2>&1 | grep 'msg=connected' >/dev/null; }
running() { grep -qi 'is running' <<<"$(mk status 2>&1)"; }
c() { local cmd=$1; shift; xmpp_client "container:$(id $SERVER)" "$cmd" localhost 5223 "$@" 2>&1; }
overlay public; net=public
up
wait_for 240 running && wait_for 60 connected && wait_for 60 healthy || { compose ps -a; compose logs --tail 20 $SERVER apushd ntfy; exit 1; }

# ntfy's packets, from here to the row that asks
"$ENGINE" run -d --name "$P-watch" --network "container:$(id ntfy)" --cap-drop ALL --cap-add NET_RAW "$PYTHON_IMAGE" python3 -uc '
import socket, struct
s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.ntohs(3)); n = 0
print("watching", flush=True)
while True:
    p, a = s.recvfrom(65535)
    if a[2] != 4 or a[0] == "lo": continue           # what goes out
    n += 1
    if n % 50 == 1: print("seen", n, flush=True)
    kind = p[12:14]
    if kind == b"\x08\x06": continue
    if kind == b"\x08\x00":
        at = 14 + (p[14] & 15) * 4
        if p[23] == 6 and p[at + 13] & 0x12 != 2: continue        # TCP, no first packet of its own
        print("OUT", p[23], socket.inet_ntoa(p[30:34]), struct.unpack("!H", p[at + 2:at + 4])[0], flush=True)
    elif kind == b"\x86\xdd" and p[20] in (6, 17): print("OUT v6", p[20], socket.inet_ntop(10, p[38:54]), flush=True)' >/dev/null

for u in ann bob; do
    case $SERVER in
        ejabberd) compose exec -T ejabberd ejabberdctl register $u $DOMAIN secret-$u ;;
        prosody) compose exec -T prosody prosodyctl register $u $DOMAIN secret-$u ;;
        openfire) compose exec -T openfire openfirectl register $u secret-$u ;;
    esac >/dev/null 2>&1 || { echo "FAIL  $u is not registered"; exit 1; }
done
out=$("$ENGINE" port "$(id ntfy)")
check "ntfy's port is on the host's loopback alone ($out)" [ "$out" = "8080/tcp -> 127.0.0.1:$NTFY_PORT" ]
check "and answers there" eval 'curl -s -m 5 "http://127.0.0.1:$NTFY_PORT/v1/health" | grep -q "\"healthy\":true"'

# --- the account, by the page's two commands (its password from the environment, not typed)
dc exec -T -e NTFY_PASSWORD=phone-secret ntfy ntfy user add ann >/dev/null 2>&1 || true
eval "$(sed -n 's/^ *\(dc exec ntfy ntfy access ann .*\)$/\1/p' docs/ntfy.md | sed 's/exec/exec -T/')" >/dev/null 2>&1 || true

# req METHOD PATH [CURL-OPTION...]: the status and body of a stranger's request through the proxy
req() {
    local m=$1 p=$2; shift 2
    "$ENGINE" run --rm --network "${P}_$net" -v "$rig:/rig:ro,z" --entrypoint curl "$NGINX_IMAGE" \
        -s -m 8 --cacert /rig/ca.pem -X "$m" -w '%{http_code}' "$@" "https://$host$p" 2>/dev/null || true
}
node() { "$ENGINE" run --rm --network none -v "$here/push-ntfy.mjs:/p.mjs:ro,z" -v "$rig:/rig:z" "$NODE_IMAGE" node /p.mjs "$@"; }
listen() {      # listen NAME ws|json USER:PASSWORD: the phone NAME hangs on ntfy, as P-NAME
    "$ENGINE" rm -f -t 0 "$P-$1" >/dev/null 2>&1 || true
    "$ENGINE" run -d --name "$P-$1" --log-driver "$RIG_LOG" --network "${P}_$net" -v "$here/push-ntfy.mjs:/p.mjs:ro,z" -v "$rig:/rig:ro,z" \
        -e NODE_EXTRA_CA_CERTS=/rig/ca.pem "$NODE_IMAGE" node /p.mjs listen "/rig/${4:-phone}" "https://$host" "$2" "$3" >/dev/null
}
heard() { "$ENGINE" logs "$P-$1" 2>&1 | grep -c "${2:-^push}" || true; }
last() { "$ENGINE" logs "$P-$1" 2>&1 | grep "^push" | tail -1; }
more() { [ "$(heard "$1" "$3")" -gt "$2" ]; }
opened() { more "$1" 0 '^open'; }
# rung WHAT PATTERN COMMAND...: COMMAND makes one push at the phone ws that has PATTERN
rung() {
    local what=$1 want=$2 n t; shift 2
    n=$(heard ws "$want"); t=$(date +%s%N)
    "$@" >/dev/null || true
    if wait_for 45 more ws "$n" "$want"; then check "$what ($(($(($(date +%s%N) - t)) / 1000000)) ms with the sending): $(last ws | cut -c1-230)" true
    else check "$what" false; "$ENGINE" logs --tail 5 "$P-ws" 2>&1 | cut -c1-300; compose logs --tail 5 apushd 2>&1 | cut -c1-300; fi
}
write() { c send bob@$DOMAIN secret-bob ann@$DOMAIN "$1"; }

read -r token seal topic < <(node new /rig/phone "https://$host"); chmod 644 "$rig/phone" 2>/dev/null || as_root chmod 644 "$rig/phone"
listen ws ws ann:phone-secret
check "her phone hangs on ntfy by WebSocket, with her account" wait_for 20 opened ws
listen json json ann:phone-secret
check "and another listener by a JSON stream" wait_for 20 opened json
enable() { c push ann@$DOMAIN secret-ann bob@$DOMAIN Bob push.$DOMAIN "$token" pushModule=anotherimWeb "apushEncryptionPublicKey=$seal" apushCalls=also; }
out=$(enable || true)
check "ann registers the UnifiedPush endpoint https://$host/up..." grep -qx enabled <<<"$out"

rung "a message is pushed to her phone" 'kind=message.*bob@' write "the very secret text"
check "  it names Bob, and has nothing of the text" eval 'grep -q "\"name\":\"Bob\"" <<<"$(last ws)" && ! grep -q "secret text" <<<"$(last ws)"'
check "  the JSON stream has it too" wait_for 10 more json 0 'kind=message.*bob@'
rung "a call is pushed to her phone" 'kind=call' c call bob@$DOMAIN secret-bob ann@$DOMAIN
compose exec -T ntfy cat /var/lib/ntfy/cache.db > "$rig/cache" 2>/dev/null || true
compose exec -T ntfy sh -c 'cat /var/lib/ntfy/cache.db-wal 2>/dev/null' 2>/dev/null >> "$rig/cache" || true
check "ntfy keeps the push ($(stat -c %s "$rig/cache") bytes of store)" grep -qa "$topic" "$rig/cache"
# (not "bob" alone: in some thousand letters of base64 any three letters are there now and then by chance)
said='bob@|"bob"|ann@|secret|"kind"|apush'
found=$(grep -oaiE ".{0,20}($said).{0,20}" "$rig/cache" | cat -v; compose logs ntfy 2>&1 | grep -iE 'bob@|"bob"|ann@|secret text|"kind"' || true)
check "  neither it nor its log says who, what or which kind" [ -z "$found" ]
[ -z "$found" ] || head -5 <<<"$found" | cut -c1-200 | sed 's/^/      /'

# --- away, and restarts
"$ENGINE" stop -t 1 "$P-ws" "$P-json" >/dev/null 2>&1
sleep 22    # the push window
write "while away" >/dev/null; sleep 4
out=$(req GET "/$topic/json?poll=1&since=all" -u ann:phone-secret)
check "pushed while the phone was away: kept, and there when it asks ($(grep -c '"event":"message"' <<<"$out") in all)" [ "$(grep -c '"event":"message"' <<<"$out")" -ge 3 ]
"$ENGINE" start "$P-ws" >/dev/null; sleep 3
for s in front apushd $SERVER ntfy; do
    n=$(heard ws '^open')
    "$ENGINE" restart -t 10 "$(id $s)" >/dev/null 2>&1
    wait_for 60 healthy; [ $s != $SERVER ] || wait_for 120 running; [ $s != apushd ] && [ $s != $SERVER ] || sleep 8
    case $s in ntfy|front) wait_for 40 more ws "$n" '^open' || true ;; esac
    sleep 20    # (the window again)
    rung "$s restarted: the next message is pushed" 'kind=message.*bob@' write "after $s"
done

# --- strangers
says() { grep -q "$1\$" <<<"$out"; }
out=$(req GET "/$topic/json?poll=1"); check "a stranger may not read her topic (403)" says 403
out=$(req GET "/upstranger1234/json?poll=1"); check "nor any other of UnifiedPush's" says 403
out=$(req GET "/$topic/json?poll=1" -u ann:wrong); check "nor with a wrong password (401)" says 401
out=$(req GET "/hello/json?poll=1")$(req POST /hello -d hi)$(req POST / -d '{"topic":"hello","message":"hi"}')
check "nor read or write any other topic (three times 403)" [ "$(grep -o '"http":403' <<<"$out" | wc -l)" = 3 ]
out=$(req POST /v1/account -d '{"username":"eve","password":"eve-eve"}'); check "no sign-up ($(printf %s "$out" | tail -c 3))" eval '! says "20[0-9]"'
out=$(req GET /)$(req GET /app); check "no web page" eval '! grep -qi "<html" <<<"$out"'
out=$(req POST "/upstranger1234?up=1" -d hi); check "what a stranger writes to a topic nobody listens to is not taken (507)" says 507
out=$(req PUT "/$topic" -H "Filename: a.bin" -d file); check "no files (400)" says 400
n=$(heard ws '^junk'); out=$(req POST "/$topic?up=1" -d spam)
check "a stranger who knew her topic could only send what her app throws away" wait_for 10 more ws "$n" '^junk'

# --- limits
head -c 4096 /dev/urandom > "$rig/4096"; head -c 4097 /dev/urandom > "$rig/4097"; chmod 644 "$rig/4096" "$rig/4097"
out=$(req POST "/$topic?up=1" --data-binary @/rig/4096); check "4096 bytes are taken" says 200
out=$(req POST "/$topic?up=1" --data-binary @/rig/4097); n=$(req GET "/$topic/json?poll=1&since=all" -u ann:phone-secret | grep -o '"message":"[^"]*"' | awk '{ n = (length($0) - 12) * 3 / 4 - gsub(/=/, ""); if (n > m) m = n } END { print m }')
check "of 4097 no more than 4096 are kept (the longest of all: $n)" [ "$n" -le 4096 ]
out=$("$ENGINE" run --rm --network "${P}_$net" -v "$rig:/rig:ro,z" --entrypoint sh "$NGINX_IMAGE" -c \
    'curl -s --cacert /rig/ca.pem -o /dev/null -w "%{http_code}\n" -d x "https://'$host/$topic'?up=1&n=[1-500]"' 2>/dev/null | sort | uniq -c | xargs || true)
check "500 pushes at once to one phone: the rest is refused 429 ($out)" grep -q ' 429' <<<"$out"

# --- make check, asked from beside the proxy
printf '#!/bin/sh\nexec "%s" run --rm --network "%s" -v "%s:/rig:ro,z" --entrypoint curl "%s" -s -i -m 8 --http1.1 --cacert /rig/ca.pem "https://$1$2" 2>/dev/null\n' \
    "$ENGINE" "${P}_$net" "$rig" "$NGINX_IMAGE" > "$rig/fetch"; printf '#!/bin/sh\nexit 2\n' > "$rig/dead"; chmod +x "$rig/fetch" "$rig/dead"
out=$(DNSQ="$rig/dead" PROBE="$rig/dead" FETCH="$rig/fetch" DOMAIN=$DOMAIN IP=192.0.2.80 ENGINE= ./dns.sh check 2>&1 || true)
check "make check: ntfy answers, and a stranger can read nothing" [ "$(grep -c "^ok     https://$host/" <<<"$out")" = 2 ]

# --- nobody outside
out=$("$ENGINE" logs "$P-watch" 2>&1)
[ -z "$(grep '^OUT' <<<"$out")" ] || grep '^OUT' <<<"$out" | sort | uniq -c | sed 's/^/      /'
check "ntfy asked nobody for anything up to its restart ($(grep -c '^seen' <<<"$out") times 50 packets, none begun by it)" \
    eval 'grep -q "^seen" <<<"$out" && ! grep -q "^OUT" <<<"$out"'
"$ENGINE" rm -f -t 0 "$P-watch" "$P-json" >/dev/null 2>&1 || true

# --- off, and on again
was=$(id $SERVER)
menv NTFY=0 >/dev/null; overlay public off; up
check "NTFY=0 and make up: its container is gone, its port closed" \
    eval '[ -z "$("$ENGINE" ps -aq --filter "label=com.docker.compose.project=$P" --filter label=com.docker.compose.service=ntfy)" ] && ! curl -s -m 3 "http://127.0.0.1:$NTFY_PORT/" >/dev/null'
check "  no line of it is left in what make env wrote" eval '! grep -qi "ntfy\|privateHost" <(sed "/^DOMAIN=\|^COMPOSE_PROJECT/d; s/$DOMAIN//g; s/ntfy-$SERVER//g" "$state/compose.env" "$state/settings.env" "$state/apushd/settings.json")'
check "  the server ran on ($SERVER's container is the same)" [ "$(id $SERVER)" = "$was" ]
menv NTFY=1 >/dev/null; overlay public; up
wait_for 60 healthy
check "NTFY=1 again: the server ran on" [ "$(id $SERVER)" = "$was" ]
listen ws ws ann:phone-secret; wait_for 30 opened ws || true
check "  her account is still good" opened ws
# (the 500 above took the phone's measure; it fills again by one a second)
sleep 25
enable >/dev/null 2>&1 || true
rung "  and with the same endpoint a message is pushed" 'kind=message.*bob@' write "on again"

# --- a network of one's own: the proxy's name has a private address
net=lan
phones; compose down >/dev/null 2>&1; overlay lan closed
up; wait_for 240 running; wait_for 60 healthy; wait_for 60 connected || true
check "started with no way out for anybody, ntfy neither" healthy
listen ws ws ann:phone-secret; wait_for 30 opened ws || true
check "her phone hangs on ntfy in the LAN" opened ws
if [ "$apushd" != "${APUSHD_PRIVATE_IMAGE:-}" ]; then
    n=$(heard ws); write "in the LAN" >/dev/null; sleep 8
    check "apushd ${apushd##*:} refuses the private address, and says so" \
        eval '[ "$(heard ws)" = "$n" ] && compose logs apushd 2>&1 | grep -q "is not a public address"'
fi
if [ -n "${APUSHD_PRIVATE_IMAGE:-}" ]; then
    apushd=$APUSHD_PRIVATE_IMAGE; menv NTFY=1 >/dev/null; overlay lan closed; up; wait_for 60 connected || true; sleep 22
    enable >/dev/null 2>&1 || true
    rung "with apushd's privateHost a message is pushed in the LAN" 'kind=message.*bob@' write "in the LAN again"
    rung "and a call" 'kind=call' c call bob@$DOMAIN secret-bob ann@$DOMAIN
    for e in "https://other.$DOMAIN" "https://$host:8443" "http://$host"; do
        read -r t2 s2 _ < <(node new /rig/other "$e")
        c push ann@$DOMAIN secret-ann bob@$DOMAIN Bob push.$DOMAIN "$t2" pushModule=anotherimWeb "apushEncryptionPublicKey=$s2" >/dev/null || true
        sleep 21; b=$(compose logs apushd 2>&1 | grep -c 'is not a public address\|endpoint must be https' || true)
        write "elsewhere" >/dev/null; sleep 6
        a=$(compose logs apushd 2>&1 | grep -c 'is not a public address\|endpoint must be https' || true)
        check "  $e, private too, is still refused" [ "$a" -gt "$b" ]
        c raw ann@$DOMAIN secret-ann "<iq type='set' id='off'><disable xmlns='urn:xmpp:push:0' jid='push.$DOMAIN' node='$t2'/></iq>" >/dev/null 2>&1 || true
    done
    # --- a phone off for more than four days: ntfy's record of its topic is made five days old
    # (registered anew: Openfire takes the endpoints above for newer ones of the same phone)
    enable >/dev/null 2>&1 || true
    phones; compose stop -t 10 ntfy >/dev/null 2>&1
    "$ENGINE" run --rm --network none -v "${P}_ntfy:/v" "$PYTHON_IMAGE" python3 -c '
import sqlite3, sys, time
for f in ("cache.db", "user.db"):
    d = sqlite3.connect("/v/" + f)
    if d.execute("select 1 from sqlite_master where name=\"topic\"").fetchone():
        old = int(time.time()) - 5 * 86400
        print(f, d.execute("update topic set first_seen_at=?, subscribed_at=? where topic=?", (old, old, sys.argv[1])).rowcount); d.commit()' "$topic" | sed 's/^/      /'
    compose start ntfy >/dev/null 2>&1; wait_for 60 healthy; sleep 21
    b=$(compose logs apushd 2>&1 | grep -c 'answered 410' || true)
    write "after five days" >/dev/null; sleep 6
    check "a phone off for five days: ntfy answers 410, and apushd ends the registration" [ "$(compose logs apushd 2>&1 | grep -c 'answered 410' || true)" -gt "$b" ]
    listen ws ws ann:phone-secret; wait_for 30 opened ws || true; sleep 21
    n=$(heard ws); write "it is on again" >/dev/null; sleep 8
    check "  on again, nothing rings before the app was opened" [ "$(heard ws)" = "$n" ]
    out=$(enable || true); sleep 21
    rung "  the app opened (it registers the same endpoint at each sign-in): pushed again" 'kind=message.*bob@' write "opened"
fi
log_clean
[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
