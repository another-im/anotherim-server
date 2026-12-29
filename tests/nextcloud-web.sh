#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ
# SPDX-License-Identifier: MPL-2.0
# Nextcloud (WITH_NEXTCLOUD=1) behind nginx with the very block of docs/nextcloud.md,
# in a LAN without the internet, and a real browser at its page.
#
#   tests/nextcloud-web.sh [ejabberd|prosody|openfire]     `make test-nextcloud-web [SERVER=]`
#
# IMAGE, APUSHD_IMAGE, NEXTCLOUD_SIGNIN_IMAGE as in tests/nextcloud.sh;
# BROWSER_IMAGE is built from tests/captcha/browser.Dockerfile when it is not
# there. FAR=1: the files in an S3 store elsewhere, by S3_ENDPOINT and no RustFS:
# Garage behind https with a certificate that TLS_CA_BUNDLE alone knows. No port on the host. KEEP=1 leaves it up, SHOTS=DIR has screenshots.
#
# No network of the deployment has a way out, and every part of Nextcloud asks
# a name server that answers for the deployment's own names alone, writes down
# the others and leaves them without an answer (tests/names.py). So, first
# start to last: whatever works here works in a LAN, and whoever asks for the
# world is named. Checked besides: a stranger's upload is not stored, neither
# by nginx nor by PHP (and with proxy_request_buffering on it is: the page's
# line does that); ann signs in at the page, uploads by its button a large file
# and many small ones, and they are whole; an app signs in as the phone's and
# the desktop's do (Login Flow v2); she gives bob a file. ~8 min.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-${SERVER:-ejabberd}}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
IMAGE=${IMAGE:?IMAGE=<the $SERVER image>}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:0.6-rc4}
NEXTCLOUD_SIGNIN_IMAGE=${NEXTCLOUD_SIGNIN_IMAGE:-dev.another.im/another-im/nextcloud-signin:0.1}
BROWSER_IMAGE=${BROWSER_IMAGE:-localhost/anotherim-captcha-browser:1}
GARAGE_IMAGE=${GARAGE_IMAGE:-docker.io/dxflrs/garage:v2.1.0}
NGINX_IMAGE=${NGINX_IMAGE:-docker.io/library/nginx:1.28-alpine}
project nextcloud-web-$SERVER
project_free
DOMAIN=lan-$SERVER.test H=cloud.lan-$SERVER.test
state=$root/state/$DOMAIN
cd "$root"
tmp=$(mktemp -d)
mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN COMPOSE="$COMPOSE" ENGINE="$ENGINE" 2>&1; }
menv() { mk env IP=192.0.2.80 SERVER=$SERVER IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" "$@"; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || "$ENGINE" unshare rm -rf "$state"; }
cleanup() {
    "$ENGINE" rm -fv -t 1 "$COMPOSE_PROJECT_NAME-stranger" >/dev/null 2>&1 || true
    rm -rf "$tmp"
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: COMPOSE_FILE=$COMPOSE_FILE $COMPOSE --env-file $state/compose.env down -v"; return; fi
    [ ! -f "$state/rig.yaml" ] || compose down -v >/dev/null 2>&1 || true
    wipe
}
on_exit cleanup
wipe
"$ENGINE" image exists "$BROWSER_IMAGE" 2>/dev/null || "$ENGINE" build -q -t "$BROWSER_IMAGE" -f "$here/captcha/browser.Dockerfile" "$here/captcha" >/dev/null

menv >/dev/null; mk certs-selfsigned >/dev/null
store=(rustfs) far=()
if [ "${FAR:-0}" = 1 ]; then
    key=GK$(openssl rand -hex 12) secret=$(openssl rand -hex 32) store=()
    printf '%s\n%s\n' "$key" "$secret" > "$tmp/key"
    far=(S3_ENDPOINT=https://far S3_REGION=garage NEXTCLOUD_S3_BUCKET=its-files NEXTCLOUD_S3_KEY_FILE="$tmp/key")
    mkdir -p "$state/far"
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj "/CN=far" -addext "subjectAltName=DNS:far" \
        -keyout "$state/far/key" -out "$state/far/crt" 2>/dev/null
    printf '%s\n' 'pid /tmp/nginx.pid; error_log /dev/stderr warn; events {} http { access_log off; client_body_temp_path /tmp/b; proxy_temp_path /tmp/p; fastcgi_temp_path /tmp/f; uwsgi_temp_path /tmp/u; scgi_temp_path /tmp/s;' \
        'server { listen 443 ssl; ssl_certificate /far/crt; ssl_certificate_key /far/key; client_max_body_size 0; proxy_request_buffering off; proxy_http_version 1.1;' \
        'location / { proxy_pass http://garage:3900; proxy_set_header Host $http_host; } } }' > "$state/far/nginx.conf"
    cat "$state/ca.pem" "$state/far/crt" > "$tmp/both.pem"
    printf '%s\n' 'metadata_dir = "/m"' 'data_dir = "/d"' 'db_engine = "sqlite"' 'replication_factor = 1' 'rpc_bind_addr = "[::]:3901"' \
        "rpc_secret = \"$(openssl rand -hex 32)\"" '[s3_api]' 's3_region = "garage"' 'api_bind_addr = "[::]:3900"' > "$state/far/garage.toml"
fi
menv "${far[@]}" WITH_NEXTCLOUD=1 NEXTCLOUD_SIGNIN_IMAGE="$NEXTCLOUD_SIGNIN_IMAGE" TLS_CA_BUNDLE="$([ -n "${far:-}" ] && echo "$tmp/both.pem" || echo "$state/ca.pem")" QUOTA_FILES=600M | sed 's/^/      /'
mkdir -p "$state/front" "$state/names/list"; chmod 0777 "$state/names/list"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj "/CN=$H" -addext "subjectAltName=DNS:$H" \
    -keyout "$state/front/key" -out "$state/front/crt" 2>/dev/null
front() { # front [SED]: nginx' configuration, the page's block with the rig's names in it
    { echo 'pid /tmp/nginx.pid; error_log /dev/stderr warn; events {} http { access_log off; client_body_temp_path /tmp/b; proxy_temp_path /tmp/p; fastcgi_temp_path /tmp/f; uwsgi_temp_path /tmp/u; scgi_temp_path /tmp/s;'
      sed -n '/```nginx/,/```$/p' docs/nextcloud.md | grep -v '```' | sed "s/cloud\.chat\.example\.org/$H/; s|\(ssl_certificate  *\)[^ ;]*;|\1/front/crt;|; s|\(ssl_certificate_key  *\)[^ ;]*;|\1/front/key;|; s/127\.0\.0\.1:5449/nextcloud:80/; ${1:-}"
      echo '}'; } > "$state/front/nginx.conf"
    chmod 755 "$state/front"; chmod 644 "$state/front/"*
}
front
check "the page has the block, with its port and names" eval '[ "$(grep -c "server_name $H\|http://nextcloud:80\|/front/crt\|/front/key" "$state/front/nginx.conf")" = 4 ]'
# the rig: no network with a way out; the parts of Nextcloud ask `names`, whose
# address in each network is known once it runs; nginx where the host's would be
inside=(nextcloud nextcloud-cron nextcloud-db "${store[@]}")
{ echo "services:"
  echo "  $SERVER: {ports: !reset []}"
  [ "$SERVER" = ejabberd ] || echo "  turn: {ports: !reset []}"
  for s in "${inside[@]}"; do echo "  $s: {$([ $s != nextcloud ] || echo 'ports: !reset [], ')volumes: ['$state/names/$([ $s = rustfs ] && echo s3-nextcloud || echo inside):/etc/resolv.conf:ro,z']}"; done
  echo "  nextcloud-signin: {volumes: ['$state/names/default:/etc/resolv.conf:ro,z']}"
  echo "  names: {image: $PYTHON_IMAGE, networks: [default, nextcloud-inside, $([ -n "${store:-}" ] && echo s3-nextcloud || echo nextcloud)], volumes: ['$here/names.py:/names.py:ro,z', '$state/names/list:/list:z'],"
  echo "    command: [sh, -c, 'exec python3 /names.py $SERVER xmppcheck nextcloud nextcloud-db rustfs far >> /list/said']}"
  [ -z "${far:-}" ] || { echo "  garage: {image: '$GARAGE_IMAGE', networks: [nextcloud], tmpfs: [/m, /d], volumes: ['$state/far/garage.toml:/etc/garage.toml:ro,z']}"
      echo "  far: {image: $NGINX_IMAGE, user: '0', tmpfs: [/tmp], depends_on: [garage], networks: [nextcloud], volumes: ['$state/far:/far:ro,z'], command: [nginx, -c, /far/nginx.conf, -g, 'daemon off;']}"; }
  echo "  front: {image: $NGINX_IMAGE, user: '0', tmpfs: ['/tmp:size=1g'], depends_on: [nextcloud], command: [nginx, -c, /front/nginx.conf, -g, 'daemon off;'],"
  echo "    networks: {nextcloud: {aliases: [$H]}}, volumes: ['$state/front:/front:ro,z']}"
  echo "networks:"
  echo "  default: {internal: true}"
  echo "  nextcloud: {internal: true}"
} > "$state/rig.yaml"
export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$state/rig.yaml
touch "$state/names/inside" "$state/names/default" "$state/names/s3-nextcloud"
compose up -d names >"$tmp/up" 2>&1 || { tail -20 "$tmp/up"; exit 1; }
for n in nextcloud-inside default $([ -z "${store:-}" ] || echo s3-nextcloud); do
    ip=$("$ENGINE" inspect --format "{{(index .NetworkSettings.Networks \"${COMPOSE_PROJECT_NAME}_$n\").IPAddress}}" "$(compose ps -q names)")
    printf 'nameserver %s\noptions timeout:3 attempts:1\n' "$ip" > "$state/names/${n#nextcloud-}"
done
if [ -n "${far:-}" ]; then
    chmod -R a+rX "$state/far"; compose up -d far >"$tmp/up" 2>&1 || { tail -20 "$tmp/up"; exit 1; }
    garage() { compose exec -T garage /garage "$@"; }
    wait_for 60 eval 'garage status >/dev/null 2>&1' || { compose logs garage far; exit 1; }
    { garage layout assign -z here -c 4G "$(garage node id -q | cut -d@ -f1)" && garage layout apply --version 1 && garage key import --yes "$key" "$secret" -n nextcloud &&
        garage bucket create its-files && garage bucket allow --read --write its-files --key "$key"; } >"$tmp/far" 2>&1 || { cat "$tmp/far"; exit 1; }
    check "the store elsewhere is there, and no RustFS" eval '! grep -q rustfs "$state/compose.env"'
fi
t0=$SECONDS
compose up -d >"$tmp/up" 2>&1 || { tail -20 "$tmp/up"; exit 1; }
net=${COMPOSE_PROJECT_NAME}_nextcloud
hand() { "$ENGINE" run --rm --network "$net" -v "$tmp:/t:z" --entrypoint curl "$CURL_IMAGE" -sk "$@"; }
CURL_IMAGE=$(sed -n 's/^  image: \(docker.io\/library\/nextcloud.*\)/\1/p' components/nextcloud/compose.yaml)
installed() { hand -m 20 "https://$H/status.php" 2>/dev/null | grep '"installed":true,"maintenance":false' >/dev/null; }
wait_for 200 installed || { echo "FAIL  Nextcloud did not start without the internet"; compose ps -a; compose logs --tail 40 nextcloud front nextcloud-signin; exit 1; }
echo "      first start without the internet: $((SECONDS - t0)) s"
for u in ann bob; do
    case $SERVER in
        ejabberd) reg=(ejabberdctl register $u $DOMAIN secret-$u) ;;
        prosody) reg=(prosodyctl shell user create $u@$DOMAIN secret-$u) ;;
        openfire) reg=(openfirectl register $u secret-$u) ;;
    esac
    wait_for 120 eval 'compose exec -T $SERVER "${reg[@]}" >/dev/null 2>&1' || { echo "FAIL  $u is not registered"; exit 1; }
done
asked() { sed -n 's/^asked //p' "$state/names/list/said"; }     # (a file: the engine's log may come late or lose lines)
ways_out() { local s; for s in "${inside[@]}" nextcloud-signin; do   # who has a default route
    "$ENGINE" run --rm --network "container:$(compose ps -q $s)" --entrypoint cat "$CURL_IMAGE" /proc/net/route | awk -v s=$s '$2 == "00000000" && $8 == "00000000" {print s}'; done; }
out=$(ways_out | xargs); check "nothing of it has a way out${out:+ but $out}" [ -z "$out" ]
out=$(asked); echo "      names of the world asked for so far: $(grep -c . <<<"$out" || true)"

# --- a stranger's upload
head -c 300000000 /dev/urandom > "$tmp/large"
stranger() { # stranger: 300 MB from somebody with no account, slowly; the most of it that was stored, in MB, in $most, what was sent in $sent
    # (nginx' by df on a disk of its own: it unlinks its file as soon as it has opened it, and du sees nothing)
    local n m
    "$ENGINE" run -d --log-driver "$RIG_LOG" --name "$COMPOSE_PROJECT_NAME-stranger" --network "$net" -v "$tmp:/t:ro,z" --entrypoint curl "$CURL_IMAGE" \
        -sk -m 40 --limit-rate 15M -H 'Expect:' -o /dev/null -w '%{size_upload}' -T /t/large "https://$H/remote.php/dav/files/nobody@$DOMAIN/x.bin" >/dev/null
    most=0
    for _ in $(seq 12); do
        n=$(compose exec -T front df -m /tmp 2>/dev/null | awk 'NR == 2 {print $3}'); m=$(compose exec -T nextcloud du -sm /tmp 2>/dev/null | cut -f1)
        n=$((${n:-0} + ${m:-0})); [ $n -le $most ] || most=$n
        sleep 1
    done
    "$ENGINE" wait "$COMPOSE_PROJECT_NAME-stranger" >/dev/null; sent=
    for _ in $(seq 30); do      # (the engine's log may come late)
        sent=$("$ENGINE" logs "$COMPOSE_PROJECT_NAME-stranger" 2>/dev/null | tail -n 1); [ -z "$sent" ] || break; sleep 1
    done
    sent=$((${sent:-0} / 1000000))
    "$ENGINE" rm -fv -t 1 "$COMPOSE_PROJECT_NAME-stranger" >/dev/null 2>&1 || true
}
stranger; echo "      a stranger's 300 MB behind the page's nginx: $sent MB sent, at most $most MB of it stored"
check "a stranger's upload is not stored" eval '[ $sent -ge 100 ] && [ $most -le 5 ]'
front 's/proxy_request_buffering off/proxy_request_buffering on/'; compose restart front >/dev/null 2>&1; wait_for 60 installed || true
stranger; echo "      and with proxy_request_buffering on: $most MB"
check "(it is the page's line that does it)" eval '[ $most -ge 50 ]'
front; compose restart front >/dev/null 2>&1; wait_for 60 installed || true

# --- a person at the page
mkdir -p "$tmp/files"; mv "$tmp/large" "$tmp/files/large.bin"
for i in $(seq 30); do head -c 20000 /dev/urandom > "$tmp/files/small-$i.bin"; done
chmod -R a+rX "$tmp"
browser() { "$ENGINE" run --rm --network "$net" --cpus 2 --shm-size 512m -v "$here/nextcloud-web.mjs:/w.mjs:ro,z" -v "$tmp/files:/files:ro,z" \
    ${SHOTS:+-v "$SHOTS:/shots:z" -e SHOTS=/shots} "$BROWSER_IMAGE" node /w.mjs "$@" 2>&1 || true; }
out=$(browser files "https://$H/" "ann@$DOMAIN" secret-ann /files); echo "$out"
check "ann at the page: in, her files sent, nobody asked but $H" eval '[ "$(grep -c "^ok" <<<"$out")" = 8 ] && ! grep -q "^FAIL" <<<"$out"'
dav() { local u=$1 pw=$2 p=$3; shift 3; hand -m 120 -u "$u@$DOMAIN:$pw" "$@" "https://$H/remote.php/dav/files/$u@$DOMAIN/$p"; }
whole=0; for f in "$tmp"/files/*; do dav ann secret-ann "${f##*/}" -o /t/back; ! cmp -s "$f" "$tmp/back" || whole=$((whole + 1)); done
check "all 31 are whole ($whole)" [ $whole = 31 ]
# --- an app, as the phone's and the desktop's
flow=$(hand -m 30 -A 'Mozilla/5.0 (Linux) mirall/4.0' -X POST "https://$H/index.php/login/v2")
field() { python3 -c 'import json, sys; d = json.load(sys.stdin)
for k in sys.argv[1:]: d = d[k]
print(d)' "$@"; }
out=$(browser grant "$(field login <<<"$flow")" "ann@$DOMAIN" secret-ann); echo "$out"
got=$(hand -m 30 -X POST -d "token=$(field poll token <<<"$flow")" "$(field poll endpoint <<<"$flow")")
check "the app gets the address and a password of its own" eval '[ "$(field loginName <<<"$got")" = "ann@$DOMAIN" ] && [ "$(field server <<<"$got")" = "https://$H" ]'
dav ann "$(field appPassword <<<"$got")" small-1.bin -o /t/back
check "and reads her files with it" cmp -s "$tmp/files/small-1.bin" "$tmp/back"
# --- a file given to somebody
share() { hand -m 30 -u "ann@$DOMAIN:secret-ann" -H 'OCS-APIRequest: true' -d path=/small-2.bin -d shareType=0 -d "shareWith=bob@$DOMAIN" \
    -o /t/share -w '%{http_code}' "https://$H/ocs/v2.php/apps/files_sharing/api/v1/shares?format=json"; }
echo "      a share to bob, who has never signed in: HTTP $(share)"
dav bob secret-bob '' -X PROPFIND -o /dev/null
check "ann gives bob a file" eval '[ "$(share)" = 200 ]'
dav bob secret-bob small-2.bin -o /t/back
check "and he has it" cmp -s "$tmp/files/small-2.bin" "$tmp/back"

if [ -n "${far:-}" ]; then
    out=$(garage bucket info its-files 2>&1); check "her files lie in the store elsewhere" eval '[ "$(sed -n "s/^Objects: *\([0-9]*\).*/\1/p" <<<"$out")" -ge 32 ]'
fi
# --- a link in a text: nobody makes this server fetch it, a stranger neither
for who in "" "-u ann@$DOMAIN:secret-ann"; do
    hand -m 30 $who -H 'OCS-APIRequest: true' -o /dev/null -d 'text=see http://preview.example.com/page' -d resolve=true -d sharingToken=none -d limit=1 \
        "https://$H/ocs/v2.php/references/extract$([ -n "$who" ] || echo Public)?format=json" || true
done
check "a link in a text is fetched for nobody" eval '! grep -q preview.example.com <<<"$(asked)"'

# --- the jobs, a restart, and who asked for the world
for _ in 1 2 3; do compose exec -T -u www-data nextcloud-cron php /var/www/html/cron.php >/dev/null 2>&1 || true; done
t0=$SECONDS; compose restart nextcloud-signin nextcloud-db "${store[@]}" nextcloud nextcloud-cron >/dev/null 2>&1
compose restart front >/dev/null 2>&1      # (it keeps the address it found; the operator's goes to a port of the host)
wait_for 200 installed || true
dav ann secret-ann small-3.bin -o /t/back
check "all started again without the internet: ann has her file ($((SECONDS - t0)) s)" cmp -s "$tmp/files/small-3.bin" "$tmp/back"
sleep 20
out=$(asked)
[ -z "$out" ] || sed 's/^/      asked: /' <<<"$out" | sort -k5 | uniq -c -f4 | head -20
check "nobody of Nextcloud's asked for a name of the world, from the first start on" [ -z "$out" ]
written() { # a program in each asks for a name of the world: does the list have it?
    said=$(compose exec -T nextcloud getent hosts control.example.com 2>&1 || true
        compose exec -T ${store:-nextcloud-cron} curl -sS -m 4 http://control2.example.com/ 2>&1 || true)
    out=$(asked); grep -q " control.example.com$" <<<"$out" && grep -q " control2.example.com$" <<<"$out"
}
check "(who does is written down)" eval 'wait_for 5 written || { echo "      the list: $(tail -n 5 <<<"$out")"; echo "      they said: $said"; false; }'

[ $fail = 0 ] || compose logs --tail 40 nextcloud nextcloud-signin front
[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
