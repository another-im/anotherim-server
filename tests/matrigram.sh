#!/usr/bin/env bash
# The Matrix gateway in a deployment as an operator makes it (make env
# WITH_MATRIGRAM=1, make up), beside a real Synapse: a chat, a room, a file each
# way, a renewed certificate, and each container dying.
#
#   SERVER=ejabberd|prosody|openfire tests/matrigram.sh
#
#   IMAGE, APUSHD_IMAGE  the server's image and the push server's
#   MATRIGRAM_IMAGE      the gateway's
#   MATRIGRAM_SRC        matrigram's source tree, whose test drivers are used
#                        (default ../matrigram, beside this repository)
#   MG_CLIENT_IMAGE      the drivers' image: `IMAGES=only tests/rig/run.sh` there makes it
#   KEEP=1               leaves the project running
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
SERVER=${SERVER:-ejabberd}
: "${IMAGE:?the image of SERVER=$SERVER}" "${MATRIGRAM_IMAGE:?}" "${MG_CLIENT_IMAGE:?}"
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
MATRIGRAM_SRC=$(cd "${MATRIGRAM_SRC:-$root/../matrigram}" && pwd)
SYNAPSE_IMAGE=${SYNAPSE_IMAGE:-$(sed -n 's/^: "${SYNAPSE_IMAGE:=\(.*\)}"$/\1/p' "$MATRIGRAM_SRC/tests/rig/images.env")}
MG_NET=${MG_NET:-10.213.77.0/24}
MG_IP=${MG_NET%.*}.10
DOMAIN=another.test GW=matrix.another.test
state=$root/state/$DOMAIN
project matrigram-test-$SERVER
project_free
[ ! -e "$state" ] || { echo "$state is there: another run in this tree"; exit 2; }
cd "$root"
work=$(mktemp -d)
MG_CA=$work/ca; mkdir "$MG_CA"
export SERVER IMAGE APUSHD_IMAGE MATRIGRAM_IMAGE MG_CLIENT_IMAGE MATRIGRAM_SRC SYNAPSE_IMAGE MG_NET MG_IP MG_CA DOMAIN

compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
box() { compose ps -a -q "$1"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || "$ENGINE" unshare rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: project $COMPOSE_PROJECT_NAME, $state, $work"; return; fi
    [ ! -f "$state/compose.env" ] || compose down -v >/dev/null 2>&1 || true
    wipe; rm -rf "$work"
}
on_exit cleanup

. "$here/matrix-ca.sh"
leaf server $DOMAIN "*.$DOMAIN"; leaf synapse synapse.test; leaf upload upload.$DOMAIN
cat > "$MG_CA/nginx.conf" <<N
events {}
http {
    access_log off;
    resolver $(case $ENGINE in *docker) echo 127.0.0.11 ;; *) echo "${MG_NET%.*}.1" ;; esac);
    server {
        listen 443 ssl;
        server_name upload.$DOMAIN;
        ssl_certificate /tls/upload.crt;
        ssl_certificate_key /tls/upload.key;
        client_max_body_size 101m;
        location / { set \$at $SERVER; proxy_pass http://\$at:5445; proxy_set_header Host \$host; proxy_request_buffering off; }
    }
}
N
chmod 0755 "$work" "$MG_CA"; chmod 0644 "$MG_CA"/*

mk env IP=$MG_IP SERVER=$SERVER WITH_MATRIGRAM=1 MATRIGRAM_IMAGE="$MATRIGRAM_IMAGE" IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" REGISTRATION_INTERVAL=infinity > "$work/env" 2>&1 ||
    { cat "$work/env"; exit 1; }
served() { cat "$MG_CA/$1.crt" "$MG_CA/ca.crt" "$MG_CA/$1.key" > "$state/certs/new.tmp" && chmod 0644 "$state/certs/new.tmp" && mv "$state/certs/new.tmp" "$state/certs/server.pem"; }
served server
export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$(tests/noports.sh "$state"):tests/compose.matrigram.yaml
printf '  %s: {ports: !reset []}\n' "$SERVER" >> "$state/noports.yaml"
[ $SERVER = ejabberd ] || printf '  turn: {ports: !reset []}\n' >> "$state/noports.yaml"
mk up > "$work/up" 2>&1 || { tail -20 "$work/up"; compose ps -a; }

register() {
    case $SERVER in
        ejabberd) compose exec -T ejabberd ejabberdctl register "$1" $DOMAIN "secret-$1" ;;
        prosody) compose exec -T prosody prosodyctl register "$1" $DOMAIN "secret-$1" ;;
        openfire) compose exec -T openfire openfirectl register "$1" "secret-$1" ;;
    esac
}
xmpp() { local u=$1; shift; compose exec -T client python3 /rig/xmpp.py "$u@$DOMAIN" "secret-$u" "$@" 2>&1 || true; }
mx() { compose exec -T client python3 /rig/mx.py "$@" 2>&1 || true; }
state_of() { "$ENGINE" inspect -f "$1" "$(box "$2")" 2>/dev/null; }
logged() { compose logs --no-log-prefix matrigram 2>&1 | grep -E -- "$1" >/dev/null; }
times() { compose logs --no-log-prefix matrigram 2>&1 | grep -Ec -- "$1" || true; }
there() { grep -E -- "$2" "$work/$1" >/dev/null; }
word() { sed -n "s/^.*$2\([^ ]*\).*/\1/p" "$work/$1" | head -1; }
gateway() { xmpp ann "disco:$GW" | grep "^disco $GW result" >/dev/null; }
ann() { register ann >/dev/null 2>&1; xmpp ann | grep '^online ' >/dev/null; }
# the certificate at <domain>:8448, as another Matrix server is shown it
shown() { compose exec -T client python3 -c "
import hashlib, socket, ssl
c = ssl.create_default_context(cafile='/ca.crt').wrap_socket(socket.create_connection(('$DOMAIN', 8448), 5), server_hostname='$DOMAIN')
print(hashlib.sha256(c.getpeercert(True)).hexdigest())" 2>/dev/null; }
print_of() { openssl x509 -in "$MG_CA/$1.crt" -outform DER | sha256sum | cut -d' ' -f1; }
is_shown() { [ "$(shown)" = "$(print_of "$1")" ]; }

check "make up: $SERVER lets ann log in" wait_for 180 ann
check "matrigram is connected: disco#info at $GW" wait_for 60 gateway
[ $fail = 0 ] || { compose ps -a; compose logs --tail 30 matrigram matrigram-tls $SERVER; exit 1; }
check "it runs as nobody, from its first start or after waiting for the certificate ($(state_of '{{.RestartCount}}' matrigram) starts more)" [ "$(state_of '{{.Config.User}}' matrigram)" = 65534:65534 ]
check "8448 of $DOMAIN has the deployment's certificate" is_shown server
check "Synapse is there" wait_for 60 eval 'mx bob >/dev/null; mx bob create:hall:the-talk send:hall:before-ann > "$work/hall"; there hall "^sent "'

bob="bob%synapse.test@$GW" hall="#hall%synapse.test@$GW"
xmpp ann "send:$bob:hello-bob" sleep:2 dump:1 > "$work/first"
mx bob accept:40 history:invited "expect:invited:body=hello-bob:30" send:invited:hello-ann > "$work/accept"
check "a chat begun by ann reaches bob of synapse.test" there accept '^m.room.message .*body=hello-bob'
xmpp ann sleep:4 mam dump:2 > "$work/answer"
check "and his answer her" there answer 'body=hello-ann'

xmpp ann "join:$hall/ann:20" "expect:codes=.*110:90" sleep:2 "gc:$hall:hello-hall" sleep:3 dump:1 > "$work/room" &
mx bob "expect:hall:body=hello-hall:120" send:hall:from-bob > "$work/room-bob"
wait
check "ann joins a room, with what was written before" there room 'body=before-ann'
check "what she writes is in Matrix" there room-bob 'body=hello-hall'

xmpp ann upload:pic.png:200 "sendfile:$bob" upload:doc.pdf:70000 "join:$hall/ann:0" "expect:codes=.*110:90" "sendfile:$hall:groupchat" sleep:3 dump:0 > "$work/up-files"
# the N-th file ann put up, as a download says it
put() { sed -n 's/^uploaded .*\(size=[0-9]* sha256=[0-9a-f]*\).*/\1/p' "$work/up-files" | sed -n "$1p"; }
mx bob "expect:invited:msgtype=m.image:40" download:invited:seen "expect:hall:msgtype=m.file:40" download:hall:seen > "$work/bob-files"
check "ann's picture reaches bob, the same bytes" there bob-files "^downloaded $(put 1)\$"
check "and her file the room" there bob-files "^downloaded $(put 2)\$"
xmpp ann "expect:oob=:60" fetch:last-oob > "$work/ann-file" &
sleep 5; mx bob upload:invited:back.png:250 > "$work/bob-up"; wait
check "bob's file reaches ann, the same bytes" there ann-file "^fetched 200 .*sha256=$(sed -n 's/^sent .*sha256=\(.*\)/\1/p' "$work/bob-up")\$"

# a renewed certificate: the frame hands it over, the gateway takes it as it runs
leaf again $DOMAIN "*.$DOMAIN"; chmod 0644 "$MG_CA"/*
began=$(state_of '{{.State.StartedAt}}' matrigram)
served again
check "a renewed certificate is at 8448 within two minutes" wait_for 60 eval 'sleep 1; is_shown again'
check "without a new start" [ "$began" = "$(state_of '{{.State.StartedAt}}' matrigram)" ]

# a new setting is read: make up makes the gateway's container anew, and nobody else's
was=$(box matrigram) others=$(box $SERVER)
mk env IP=$MG_IP MATRIX_ACCOUNTS=known > "$work/env2" 2>&1 || true
mk up > "$work/up2" 2>&1 || true
check "MATRIX_ACCOUNTS=known, make up: the gateway's container is another, $SERVER's is not" eval '[ -n "$(box matrigram)" ] && [ "$(box matrigram)" != "$was" ] && [ "$(box $SERVER)" = "$others" ]'
check "and it is back" wait_for 90 gateway

# each dies and is back by itself; nothing it had is lost
talks() { # talks WORD: a message each way arrives
    xmpp ann "send:$bob:$1-out" sleep:2 >/dev/null
    mx bob "expect:invited:body=$1-out:60" "send:invited:$1-in" > "$work/$1"
    xmpp ann sleep:4 mam dump:1 > "$work/$1-ann"
    there "$1" "^m.room.message .*body=$1-out" && there "$1-ann" "body=$1-in"
}
dies() { "$ENGINE" kill -s KILL "$(box "$1")" >/dev/null; "$ENGINE" start "$(box "$1")" >/dev/null 2>&1 || true; }
dies matrigram
check "matrigram killed: it is back" wait_for 90 gateway
check "and the chat goes on" talks after-gateway
dies $SERVER
check "$SERVER killed: it is back, and matrigram with it" wait_for 180 gateway
check "and the chat goes on" talks after-server
compose down >/dev/null 2>&1; mk up >/dev/null 2>&1 || true
check "make down, make up: the chat goes on, by the same key" eval 'wait_for 180 gateway && talks after-down'
check "no line of its log names the component's secret" eval '! logged "$(sed -n "s/^EJABBERD_MACRO_MATRIX_COMPONENT=.*password: \([A-Za-z0-9]*\).*/\1/p" "$state/secrets.env")"'
[ $fail = 0 ] || { compose logs --tail 60 matrigram; for f in "$work"/*; do [ ! -f "$f" ] || { echo "== $f"; tail -5 "$f"; }; done; }
exit $fail
