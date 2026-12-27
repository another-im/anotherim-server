#!/usr/bin/env bash
# The web client (WEB_ENABLED=1) of a deployment made by make env, with a real
# browser, on networks without a way out.
#
#   tests/web.sh [ejabberd|prosody|openfire]     `make test-web [SERVER=]`
#
# IMAGE, WEB_IMAGE, APUSHD_IMAGE are the images; BROWSER_IMAGE one with node
# (20 or later) and chromium, such as anotherim-js' build image.
#
# The TLS proxy is nginx with the very blocks of docs/web.md and
# docs/uploads.md, their names and certificate paths changed. Checked: ann and
# bob open https://web.<domain>/, type address and password into the page and
# are in: it finds the server by itself; a message each way; a picture sent and
# shown; an account made by the link invite.sh prints for a browser, a used one
# refused, one with a name, a contact's (web client 1.5.0 on); the server the page is told to propose (/site.json); no error in the pages' console; a file taken out of a draft
# goes from the server and one that was sent stays (before 1.5.0 both stay); every address the
# pages ask for is the deployment's, and there is no internet for any of it
# (the networks are `internal`); without the block for
# https://<domain> the page still gets in, by /site.json (before 1.5.0 it does not); killed, the
# web client comes back by itself; turned off and on, the server's container
# is the same. KEEP=1 leaves the project, SHOTS=DIR
# takes screenshots. ~4 min.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-${SERVER:-ejabberd}}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
IMAGE=${IMAGE:?IMAGE=<the $SERVER image>}
WEB_IMAGE=${WEB_IMAGE:-dev.another.im/another-im/anotherim-js-web:1.5.0-beta1}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:0.6-rc3}
BROWSER_IMAGE=${BROWSER_IMAGE:?BROWSER_IMAGE=<an image with node and chromium>}
case $WEB_IMAGE in *anotherim-js-web:0.1[01]*) old=1 ;; *) old=0 ;; esac      # before 1.5.0
project anotherim-web-test-$SERVER
project_free
DOMAIN=web-$SERVER.test
state=$root/state/$DOMAIN
cd "$root"
mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
menv() { mk env IP=192.0.2.80 SERVER=$SERVER IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" WEB_IMAGE="$WEB_IMAGE" REGISTRATION_VIA=invite,captcha REGISTRATION_INTERVAL=infinity "$@" 2>&1; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: COMPOSE_FILE=$COMPOSE_FILE $COMPOSE --env-file $state/compose.env down -v"; return; fi
    [ ! -f "$state/rig.yaml" ] || compose down -v >/dev/null 2>&1 || true
    wipe
}
on_exit cleanup
wipe

out=$(menv WEB_ENABLED=1) || { echo "$out"; exit 1; }
check "make env says where the page will be and what the proxy needs" grep -q "https://web.$DOMAIN/ .*a certificate for it and one for $DOMAIN, .*docs/web.md, both to 127.0.0.1:" <<<"$out"
# one certificate for the server and the proxy; the browser knows it by its key
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj "/CN=$DOMAIN" \
    -addext "subjectAltName=DNS:$DOMAIN,DNS:*.$DOMAIN" -keyout "$state/key" -out "$state/crt" 2>/dev/null
cat "$state/crt" "$state/key" > "$state/certs/server.pem"; chmod 644 "$state/certs/server.pem"
spki=$(openssl x509 -in "$state/crt" -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64)
# blocks FILE: the nginx servers of a page of the documentation (not its lines for inside one)
blocks() { awk '/```nginx/ {getline; on = /server \{/} /```$/ {on = 0} on' "$1"; }
mkdir -p "$state/front"
{ echo 'pid /tmp/nginx.pid; error_log /dev/stderr warn; events {} http { access_log off; client_body_temp_path /tmp/b; proxy_temp_path /tmp/p; fastcgi_temp_path /tmp/f; uwsgi_temp_path /tmp/u; scgi_temp_path /tmp/s;'
  { blocks docs/web.md; blocks docs/uploads.md; } | sed "s/chat\.example\.org/$DOMAIN/; s|\(ssl_certificate  *\)[^ ;]*;|\1/certs/server.pem;|; s|\(ssl_certificate_key  *\)[^ ;]*;|\1/certs/server.pem;|; s/127\.0\.0\.1:5446/web:8080/"
  echo '}'; } > "$state/front/nginx.conf"
[ "$SERVER" != openfire ] || sed -i 's|location /files/|location /httpfileupload/|' "$state/front/nginx.conf"
chmod 755 "$state/front"; chmod 644 "$state/front/nginx.conf"
# rig WEB: the rig's overlay, with the web client and the proxy or without
rig() {
    { echo "services:"
      echo "  $SERVER: {ports: !reset [], networks: {default: {aliases: [$DOMAIN, web.$DOMAIN, upload.$DOMAIN]}}}"
      [ "$SERVER" = ejabberd ] || echo "  turn: {ports: !reset []}"
      echo "  postgres: {command: [postgres, -c, fsync=off, -c, synchronous_commit=off]}"
      if [ "$1" = 1 ]; then
          echo "  web: {ports: !reset [], networks: [web, default]}"
          # the operator's TLS proxy, in the server's network: both answer at one address
          echo "  front: {image: $WEB_IMAGE, user: '0', network_mode: 'service:$SERVER', depends_on: [$SERVER, web], command: [nginx, -c, /front/nginx.conf, -g, 'daemon off;'],"
          echo "    volumes: ['$state/front:/front:ro,z', '$state/certs:/certs:ro,z']}"
      fi
      echo "networks:"
      echo "  default: {internal: true}"
      [ "$1" != 1 ] || echo "  web: {internal: true}"
    } > "$state/rig.yaml"
    export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$state/rig.yaml
}
rig 1
mk up >"$state/up.log" 2>&1 || { tail -20 "$state/up.log"; exit 1; }
id() { compose ps -q "$SERVER"; }
there() { "$ENGINE" run --rm --network "container:$(id)" "$PYTHON_IMAGE" python3 -c '
import ssl, urllib.request
c = ssl._create_unverified_context()
print(urllib.request.urlopen(urllib.request.Request("https://127.0.0.1/healthz", headers={"Host": "'"web.$DOMAIN"'"}), timeout=5, context=c).status)' 2>/dev/null | grep -x 200 >/dev/null; }
up() { grep -qi 'is running' <<<"$(mk status 2>&1)"; }
wait_for 240 up && wait_for 60 there || { compose ps -a; compose logs --tail 20 front web "$SERVER"; exit 1; }
# what the page proposes: this deployment, where host-meta says it is
out=$("$ENGINE" run --rm --network "container:$(id)" "$PYTHON_IMAGE" python3 -c '
import json, ssl, sys, urllib.request
def get(host, path):
    r = urllib.request.urlopen(urllib.request.Request("https://127.0.0.1" + path, headers={"Host": host}), timeout=5, context=ssl._create_unverified_context())
    return r.headers, json.loads(r.read())
h, site = get("web." + sys.argv[1], "/site.json")
_, meta = get(sys.argv[1], "/.well-known/host-meta.json")
print(h["Content-Type"], "|", h["Cache-Control"], "|", site == [{"domain": sys.argv[1], "websocket": meta["links"][0]["href"]}], site)' $DOMAIN 2>&1 | tail -1) || true
check "https://web.$DOMAIN/site.json: this server alone, at host-meta's address, as JSON, asked for anew each time ($out)" \
    grep -q '^application/json | no-cache | True ' <<<"$out"
for u in ann bob; do
    case $SERVER in
        ejabberd) compose exec -T ejabberd ejabberdctl register $u $DOMAIN secret-$u ;;
        prosody) compose exec -T prosody prosodyctl register $u $DOMAIN secret-$u ;;
        openfire) compose exec -T openfire openfirectl register $u secret-$u ;;
    esac >/dev/null 2>&1 || { echo "FAIL  $u is not registered"; exit 1; }
done

net=${COMPOSE_PROJECT_NAME}_default
browser() {   # browser FILE: web.mjs on the deployment's network
    "$ENGINE" run --rm --network "$net" --shm-size 512m -e "SPKI=$spki" -e "OLD=$old" -v "$here/web.mjs:/w/web.mjs:ro,z" -v "$here/browser.mjs:/w/browser.mjs:ro,z" -v "$state/front:/f:ro,z" \
        ${SHOTS:+-v "$SHOTS:/shots:z"} "$BROWSER_IMAGE" node --experimental-websocket --no-warnings /w/web.mjs "https://web.$DOMAIN/" ann@$DOMAIN secret-ann bob@$DOMAIN secret-bob "$1" ${SHOTS:+/shots} 2>&1
}
python3 - "$state/front/picture.png" <<'PY'
import struct, sys, zlib
w = h = 256
rows = b"".join(b"\0" + b"".join(bytes((x, y, (x ^ y) & 255)) for x in range(w)) for y in range(h))
part = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
open(sys.argv[1], "wb").write(b"\x89PNG\r\n\x1a\n" + part(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + part(b"IDAT", zlib.compress(rows)) + part(b"IEND", b""))
PY
chmod 644 "$state/front/picture.png"
out=$("$ENGINE" run --rm --network "$net" "$PYTHON_IMAGE" python3 -c '
import socket
try: socket.create_connection(("1.1.1.1", 443), 4); print("out")
except OSError: print("no way out")' 2>&1)
check "the rig's network has no way out ($out)" [ "$out" = "no way out" ]
out=$(browser /f/picture.png) || true
echo "$out"
check "two people in the web client: in, a message each way, a picture, and nobody asked but the deployment" \
    eval '[ "$(grep -c "^ok" <<<"$out")" = 8 ] && ! grep -q "^FAIL" <<<"$out"'

# an account made in the browser, by the second line of invite.sh
case $old in
1) echo "      no sign-up by an invitation's link: a web client before 1.5.0 has none" ;;
*)
    two=$(ENGINE=$ENGINE COMPOSE=$COMPOSE scripts/invite.sh $DOMAIN) || true
    unquote() { python3 -c 'import sys, urllib.parse; print(urllib.parse.unquote(sys.stdin.read().strip()))'; }
    check "invite.sh prints two lines, for an app and for a browser" \
        eval '[ "$(wc -l <<<"$two")" = 2 ] && [ "$(sed -n 2p <<<"$two" | unquote)" = "https://web.$DOMAIN/i/#$(sed -n 1p <<<"$two")" ]'
    case $SERVER in     # one that names a person: Openfire has none
        ejabberd) named=$(compose exec -T ejabberd ejabberdctl generate_invite_with_username nora $DOMAIN 2>&1) || true ;;
        prosody) named=$(compose exec -T prosody prosodyctl shell invite create_account nora@$DOMAIN 2>&1) || true ;;
        *) named= ;;
    esac
    named=$(grep -o 'xmpp:[^[:space:]]*preauth=[^[:space:]]*' <<<"$named" | head -1 | python3 -c 'import sys, urllib.parse
l = sys.stdin.read().strip(); print(l and sys.argv[1] + urllib.parse.quote(l, safe=""))' "https://web.$DOMAIN/i/#") || true
    [ "$SERVER" = openfire ] || check "one that names a person, by the server's own command" [ -n "$named" ]
    out=$("$ENGINE" run --rm --network "$net" --shm-size 512m -e "SPKI=$spki" -v "$here/web-invite.mjs:/w/web-invite.mjs:ro,z" -v "$here/browser.mjs:/w/browser.mjs:ro,z" \
        ${SHOTS:+-v "$SHOTS:/shots:z"} "$BROWSER_IMAGE" node --experimental-websocket --no-warnings /w/web-invite.mjs "https://web.$DOMAIN/" ann@$DOMAIN secret-ann "$(sed -n 2p <<<"$two")" "$named" ${SHOTS:+/shots} 2>&1) || true
    sed -E 's/(preauth(=|%3D))[A-Za-z0-9_-]+/\1.../g' <<<"$out"
    check "accounts made in the web client by a link, and a used one refused" \
        eval '[ "$(grep -c "^ok" <<<"$out")" = $([ -n "$named" ] && echo 5 || echo 4) ] && ! grep -q "^FAIL" <<<"$out"' ;;
esac

# without the block for https://<domain>
sed -i 's|location /.well-known/host-meta|location /not-there|' "$state/front/nginx.conf"
compose restart front >/dev/null 2>&1; wait_for 30 there || true
out=$(browser "") || true
if [ $old = 1 ]; then check "without the proxy's lines for https://$DOMAIN the page does not get in" grep -q "^FAIL  ann@$DOMAIN opens" <<<"$out"
else check "without the proxy's lines for https://$DOMAIN the page gets in all the same, by its site.json" grep -q "^ok    ann@$DOMAIN opens" <<<"$out"; fi
sed 's/^/      /' <<<"$out" | cut -c1-600

sed -i 's|location /not-there|location /.well-known/host-meta|' "$state/front/nginx.conf"
compose restart front >/dev/null 2>&1; wait_for 30 there || true

# (asked in its container: the rig's proxy keeps the address it had, the
# operator's goes by the port on the loopback)
pid() { "$ENGINE" inspect -f '{{.State.Pid}}' "$(compose ps -aq web)"; }
was=$(pid); as_root kill -9 "$was"
again() { [ "$(pid)" != "$was" ] && compose exec -T web wget -qO- http://127.0.0.1:8080/healthz >/dev/null 2>&1; }
check "the web client's process killed: it is there again by itself" wait_for 30 again

# off and on again on the running deployment: the server is not touched
before=$(id) since=$("$ENGINE" inspect -f '{{.State.StartedAt}}' "$(id)")
out=$(menv WEB_ENABLED=0); rig 0
mk up >"$state/up.log" 2>&1 || tail -5 "$state/up.log"
check "WEB_ENABLED=0 and make up: the web client is gone, the server runs on untouched" \
    eval '[ -z "$("$ENGINE" ps -aq --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME" --filter label=com.docker.compose.service=web)" ] &&
          [ "$(id)" = "$before" ] && [ "$("$ENGINE" inspect -f "{{.State.StartedAt}}" "$before")" = "$since" ]'
out=$(menv WEB_ENABLED=1); rig 1
mk up >"$state/up.log" 2>&1 || tail -5 "$state/up.log"
check "WEB_ENABLED=1 and make up: it is there, and the server runs on untouched" \
    eval 'wait_for 60 there && [ "$(id)" = "$before" ] && [ "$("$ENGINE" inspect -f "{{.State.StartedAt}}" "$before")" = "$since" ]'
exit $fail
