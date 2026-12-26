#!/usr/bin/env bash
# A bucket that another program filled is taken over, as docs/uploads.md says
# it for an ejabberd run without our make: ejabberd's image alone with an
# ejabberd.yml of its own, external_secret, a stand-in for the program that
# stored the files (tests/uploads-s3-old.py), nginx in front; the store a
# Garage of one node behind TLS with a certificate of a private CA, region
# `garage`. Then the page's steps, while people send and read: links from
# before go on, a slot from before the change is used after it, nothing
# leaves the bucket, the files count and are deleted by who sent them.
#
#   tests/uploads-s3-take.sh     IMAGE, S3UPLOADS_IMAGE; MANY=20000: so many objects more
#
# Everything is made up. ~2 min, with MANY=20000 ~5.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
: "${IMAGE:?}" "${S3UPLOADS_IMAGE:?}"
GARAGE_IMAGE=${GARAGE_IMAGE:-docker.io/dxflrs/garage:v2.1.0} NGINX_IMAGE=${NGINX_IMAGE:-docker.io/library/nginx:1.28-alpine}
P=s3take${LANE:+-$LANE}
work=$(mktemp -d)
e() { "$ENGINE" "$@"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $P-*, $work"; return; fi
    for c in xmpp s3uploads nginx old garage; do e rm -f -t 0 $P-$c >/dev/null 2>&1 || true; done
    e volume rm $P-up >/dev/null 2>&1 || true; e network rm $P >/dev/null 2>&1 || true
    rm -rf "$work" 2>/dev/null || e unshare rm -rf "$work"
}
! e container exists $P-xmpp 2>/dev/null || { echo "$P-* are there already: LANE=<a word>"; exit 2; }
on_exit cleanup
show() { sed 's/^/      /' <<<"$out"; }
e network create $P >/dev/null
run() { local n=$1; shift; e run -d --name $P-$n --network $P --network-alias $n --cpus "${CPUS:-1}" "$@" >/dev/null; }

# --- certificates of a private CA, the store, its key and bucket
( cd "$work"; mkdir tls; chmod 755 . tls
  openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=the rig's CA" -addext keyUsage=critical,keyCertSign,cRLSign -keyout ca.key -out tls/ca.pem
  openssl req -newkey rsa:2048 -nodes -subj /CN=s3.test -keyout tls/key.pem -out c.csr
  openssl x509 -req -in c.csr -CA tls/ca.pem -CAkey ca.key -CAcreateserial -days 2 -extfile <(printf "%s\n" subjectAltName=DNS:s3.test,DNS:files.test,DNS:chat.test authorityKeyIdentifier=keyid) -out tls/cert.pem
  cat tls/cert.pem tls/key.pem > tls/server.pem; chmod 644 tls/* ) >/dev/null 2>&1
cat > "$work/garage.toml" <<'T'
metadata_dir = "/meta"
data_dir = "/data"
db_engine = "lmdb"
replication_factor = 1
rpc_bind_addr = "127.0.0.1:3901"
rpc_secret = "1111111111111111111111111111111111111111111111111111111111111111"
[s3_api]
s3_region = "garage"
api_bind_addr = "[::]:3900"
T
run garage --tmpfs /meta --tmpfs /data -v "$work/garage.toml:/etc/garage.toml:ro,z" "$GARAGE_IMAGE"
g() { e exec $P-garage /garage "$@" 2>/dev/null; }
wait_for 30 g status >/dev/null
g layout assign -z a -c 5G "$(g node id -q | cut -d@ -f1)" >/dev/null; g layout apply --version 1 >/dev/null
out=$(g key create chat); key=$(sed -n 's/^Key ID: *//p' <<<"$out") secret=$(sed -n 's/^Secret key: *//p' <<<"$out")
g bucket create xmpp-files >/dev/null; g bucket allow --read --write xmpp-files --key "$key" >/dev/null
printf '%s\n' S3_ENDPOINT=https://s3.test S3_REGION=garage S3_BUCKET=xmpp-files S3_KEY=$key S3_SECRET=$secret S3_CA=/ca.pem > "$work/s3.env"

# --- the old way: ejabberd with external_secret, the old program, nginx
yml() { cat <<Y
hosts: [chat.test]
loglevel: info
certfiles: [/tls/server.pem]
acl: {local: {user_regexp: ""}}
access_rules: {local: {allow: local}}
listen:
  - {port: 5223, ip: "::", module: ejabberd_c2s, tls: true}
$1
modules:
  mod_disco: {}
  mod_roster: {}
  mod_account_quota: {uploads_limit: 1073741824}
  mod_http_upload:
    hosts: [upload.chat.test]
    max_size: 104857600
    put_url: https://files.test/upload
$2
Y
}
yml "" '    get_url: https://files.test/upload
    external_secret: made-up' > "$work/ejabberd.yml"
e volume create $P-up >/dev/null
CPUS=2 run xmpp --hostname xmpp -v "$work/tls:/tls:ro,z" -v "$work/ejabberd.yml:/conf/ejabberd.yml:ro,z" -v $P-up:/opt/ejabberd/upload \
    -e EJABBERD_CONFIG_PATH=/conf/ejabberd.yml --entrypoint /usr/bin/tini "$IMAGE" -- ejabberdctl foreground
nginx() {    # nginx LINES: the page's block with the names of the rig
    { echo 'events {} http { resolver 127.0.0.11 valid=1s; client_max_body_size 101m;'
      echo 'server { listen 443 ssl; server_name s3.test; ssl_certificate /tls/cert.pem; ssl_certificate_key /tls/key.pem; location / { proxy_pass http://garage:3900; proxy_set_header Host $host; proxy_request_buffering off; proxy_buffering off; } }'
      echo 'server { listen 443 ssl; server_name files.test; ssl_certificate /tls/cert.pem; ssl_certificate_key /tls/key.pem;'
      printf '%s\n' "$1" '} }'; } > "$work/nginx.conf"
}
old_only='location /upload/ { proxy_request_buffering off; proxy_set_header Host $host; proxy_pass http://old:8080; }'
page=$(awk '/^   ```nginx$/ { on = 1; b = ""; next } on && /^   ```$/ { on = 0; if (b ~ /@old/) printf "%s", b } on { b = b $0 "\n" }' "$root/docs/uploads.md" | sed 's/127.0.0.1:5452/s3uploads:5445/; s/127.0.0.1:8080/old:8080/')
new_only=$(grep -v 'proxy_intercept\|error_page\|arg_v\|@old' <<<"$page")
check "the page has the nginx lines" eval 'grep -q "@old" <<<"$page" && grep -q "s3uploads:5445" <<<"$new_only"'
nginx "$old_only"
run old -v "$here/uploads-s3-old.py:/old.py:ro,z" -v "$work/tls/ca.pem:/ca.pem:ro,z" --env-file "$work/s3.env" "$PYTHON_IMAGE" python3 /old.py made-up
# (nginx wants to find every name at its start)
run s3uploads "$PYTHON_IMAGE" sleep 1000
run nginx --network-alias s3.test --network-alias files.test -v "$work/tls:/tls:ro,z" -v "$work/nginx.conf:/etc/nginx/nginx.conf:ro,z" "$NGINX_IMAGE"
ctl() { e exec $P-xmpp ejabberdctl "$@"; }
wait_for 90 ctl status >/dev/null || { e logs --tail 20 $P-xmpp; exit 1; }
for u in ann bob; do ctl register $u chat.test secret-$u >/dev/null; done
files() { e run --rm -i --network $P -v "$here/uploads-s3.py:/s3.py:ro,z" -v "$here/xmpp-client.py:/c.py:ro,z" "$PYTHON_IMAGE" python3 /s3.py "$@"; }
send() { files put upload.chat.test ann@chat.test secret-ann xmpp:5223 https://files.test:443 "$@"; }
get() { out=$(files get https://files.test:443); show; }
right() { [ "$(grep -c ' 200 right$' <<<"$out")" = "$1" ] && [ "$(wc -l <<<"$out")" = "$1" ]; }
objects() { g bucket info xmpp-files | sed -n 's/^Objects: *\([0-9]*\).*/\1/p'; }
wait_for 30 eval 'send "probe.txt:10:text/plain" 2>/dev/null | grep probe >/dev/null' || { echo "nothing can be sent"; send probe.txt:10:text/plain; e logs --tail 5 $P-old; exit 1; }
send "Übersicht_1.png:900000:image/png" "a_b.bin:120000:application/octet-stream" "small.txt:500:text/plain" "page.svg:70000:image/svg+xml" "x.html:66000:text/html" > "$work/old"
check "five files go the old way into the bucket" [ "$(wc -l < "$work/old")" = 5 ]
out=$(e run --rm --network $P -v "$here/uploads-s3-old.py:/old.py:ro,z" -v "$work/tls/ca.pem:/ca.pem:ro,z" --env-file "$work/s3.env" "$PYTHON_IMAGE" python3 /old.py sum); show
check "Garage refuses a file with a wrong sum, and takes the right one" grep -q "^400 200" <<<"$out"
if [ -n "${MANY:-}" ]; then
    e run --rm --network $P -v "$here/uploads-s3-old.py:/old.py:ro,z" -v "$work/tls/ca.pem:/ca.pem:ro,z" --env-file "$work/s3.env" "$PYTHON_IMAGE" python3 /old.py fill "$MANY"
fi
e exec $P-xmpp sh -c '[ -z "$(ls -A /opt/ejabberd/upload)" ]' && ok=0 || ok=1; check "ejabberd has none of them" [ $ok = 0 ]
n=$(objects); echo "      $n objects"

# --- 1. the program starts beside
e rm -f -t 0 $P-s3uploads >/dev/null
run s3uploads --read-only --tmpfs /tmp:mode=1777 --cap-drop all --security-opt no-new-privileges --env-file "$work/s3.env" -v "$work/tls/ca.pem:/ca.pem:ro,z" -v $P-up:/uploads \
    -e UPLOADS_SERVER=ejabberd -e UPLOADS_DIR=/uploads -e UPLOADS_BACKEND=http://xmpp:5445 -e UPLOAD_URL=https://files.test/upload/ \
    -e UPLOADS_KEEP=4s -e UPLOADS_GONE=8s -e UPLOADS_ROUND=3s "$S3UPLOADS_IMAGE"
s3() { e exec $P-s3uploads /s3uploads "$@"; }
sleep 12; out=$(s3 status 2>&1 || true); show
check "it says that take is wanted, and touches nothing" eval 'grep -q "^WRONG: .*take" <<<"$out" && [ "$(objects)" = "$n" ]'
# --- 2. nginx sends each to its own
nginx "$page"; e exec $P-nginx nginx -s reload >/dev/null 2>&1; sleep 1
get < "$work/old"; check "links from before go on" right 5
send "between1.png:200000:image/png" > "$work/more"; check "and sending" [ -s "$work/more" ]
slot=$(files slot upload.chat.test ann@chat.test secret-ann xmpp:5223 "late.png:300000:image/png")
# --- 3. ejabberd's own way
yml '  - {port: 5445, ip: "::", module: ejabberd_http, request_handlers: {/upload: mod_account_quota_http}}' '    docroot: /opt/ejabberd/upload
    allow_delete: true' > "$work/ejabberd.yml"
ctl reload_config >/dev/null || true
wait_for 20 eval 'send "after1.png:210000:image/png" 2>/dev/null > "$work/after"; [ -s "$work/after" ] && ! grep -q "v=" "$work/after"' || true
get < "$work/old"; check "ejabberd changed over: links from before go on" right 5
files useslot https://files.test:443 <<<"$slot" >> "$work/more"; check "a slot from before is used after" [ "$(wc -l < "$work/more")" = 2 ]
get < "$work/more"; check "and read" right 2
get < "$work/after"; check "what came the new way too" right 1
# --- 4. taken over
t=$(date +%s%N); out=$(s3 take 2>&1) && rc=0 || rc=$?; show
echo "      take: $((($(date +%s%N) - t) / 1000000)) ms; memory $(e stats --no-stream --format '{{.MemUsage}}' $P-s3uploads)"
check "take: every object has its file, nothing went" eval '[ $rc = 0 ] && [ "$(objects)" -ge "$n" ]'
nginx "$new_only"; e exec $P-nginx nginx -s reload >/dev/null 2>&1; sleep 1
cat "$work/old" "$work/more" "$work/after" > "$work/all"
get < "$work/all"; check "without the old program every link is right" right 8
out=$(ctl account_quota_get ann chat.test); show; check "they count" grep -q '"used":18665[01]0\|"used":1866510' <<<"$out"
out=$(files head https://files.test:443 < "$work/old"); show
check "types go by the name; HTML and SVG run nothing" eval '[ "$(grep -c "sandbox" <<<"$out")" = 5 ] && grep -q "^a_b.bin.*attachment" <<<"$out"'
m=$(objects)     # (before: on a slow machine it is gone by the next line)
out=$(files delete upload.chat.test ann@chat.test secret-ann xmpp:5223 "$(sed -n 's/^a_b[^ ]* //p' "$work/old")"); check "one is deleted by who sent it" [ "$out" = result ]
get < <(grep '^a_b' "$work/old"); check "its link is dead" grep -q ' 404 ' <<<"$out"
wait_for 60 eval '[ "$(objects)" -lt "$m" ]' || true; sleep 12
echo "      objects: $m, now $(objects)"
check "it leaves the bucket, and it alone" [ "$(objects)" = $((m - 1)) ]
t=$(date +%s%N); out=$(s3 take 2>&1) && rc=0 || rc=$?; show; echo "      once more: $((($(date +%s%N) - t) / 1000000)) ms"
check "take once more: nothing new" eval '[ $rc = 0 ] && grep -q "^0 files made" <<<"$out"'
out=$(s3 status 2>&1) && rc=0 || rc=$?; show; check "all is well" [ $rc = 0 ]
exit $fail
