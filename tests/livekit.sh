#!/usr/bin/env bash
# LiveKit as a part of its own (WITH_LIVEKIT=yes, docs/livekit.md), beside MUX, on one server.
#
#   tests/livekit.sh [ejabberd|prosody|openfire]     `make test-livekit [SERVER=]`; ~5 min
#   DRY=1                                            the settings and compose's files alone; ~1 min, starts nothing
#
# Dry: refused without MUX; MUX alone is as it was, port by port; with both the ports are LiveKit's
# and MUX has none; make dns names sfu once; one key pair, kept, in files of 0600; the TURN closed
# to every address but ours; with DOMAINS and in a cluster.
# Live, in networks without a way out, LiveKit at its public address there: MUX uses it and starts none
# of its own; strangers, old tokens and rooms that are not there are refused; a relay reaches our
# address and no other; make status counts; killed it comes back; a new certificate starts it
# again when nobody is in a call, and with somebody in it after its patience; it asks nobody
# outside anything; WITH_LIVEKIT=no gives MUX its own back, the rooms staying.
# With TACKY_SRC, a libtacky with its libwebrtc built, and DEVICE_IMAGE: two devices in an
# encrypted voice channel hear and see each other through it, and a third is one too many.
# OLD_MUX_IMAGE, a MUX up to 0.4-rc3: make up refuses it.
# IMAGE, APUSHD_IMAGE, MUX_IMAGE as for the other tests; RIG_NET places the network (10.254.94 to
# 10.254.96 by the server); KEEP=1 leaves it running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-ejabberd}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
MUX_IMAGE=${MUX_IMAGE:-dev.another.im/another-im/mux:0.4-rc6}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:0.6-rc4}
NGINX_IMAGE=${NGINX_IMAGE:-docker.io/library/nginx@sha256:a8b39bd9cf0f83869a2162827a0caf6137ddf759d50a171451b335cecc87d236}
DOMAIN=livekit-$SERVER.test
case $SERVER in ejabberd) net=10.254.94 ;; prosody) net=10.254.95 ;; *) net=10.254.96 ;; esac
net=${RIG_NET:-$net}
IP=$net.2
state=$root/state/$DOMAIN
project anotherim-livekit-$SERVER
cd "$root"
mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
menv() { mk env IP=$IP SERVER=$SERVER ENGINE="$ENGINE" IMAGE="${IMAGE:-localhost/none}" APUSHD_IMAGE="$APUSHD_IMAGE" MUX_IMAGE="$MUX_IMAGE" "$@" 2>&1; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN, project $COMPOSE_PROJECT_NAME"; return; fi
    if [ "${live:-0}" = 1 ]; then
        "$ENGINE" rm -f "$COMPOSE_PROJECT_NAME-ears" "$COMPOSE_PROJECT_NAME-talk" >/dev/null 2>&1 || true
        compose down -v --remove-orphans >/dev/null 2>&1 || true
        # (WITH_LIVEKIT=no at the end: compose no longer knows this network)
        "$ENGINE" network rm "${COMPOSE_PROJECT_NAME}_livekit" >/dev/null 2>&1 || true
        "$ENGINE" volume rm "${COMPOSE_PROJECT_NAME}_livekit-tls" >/dev/null 2>&1 || true     # (after WITH_LIVEKIT=no no file names it)
    fi
    wipe
}
on_exit cleanup
wipe

# --- dry
ports() { # ports SERVICE: what it publishes, a line each
    { (unset COMPOSE_FILE; compose config --format json 2>/dev/null) || echo '{"services": {}}'; } | "$ENGINE" run --rm -i --network none "$PYTHON_IMAGE" python3 -c 'import json, sys
for p in json.load(sys.stdin)["services"].get(sys.argv[1], {}).get("ports") or []: print("%s:%s:%s/%s" % (p.get("host_ip", ""), p["published"], p["target"], p.get("protocol", "tcp")))' "$1" | sort
}
range() { for p in $(seq "$1" "$2"); do echo ":$p:$p/udp"; done; }
rest() { echo ":3479:3479/udp"; echo ":7881:7881/tcp"; echo ":5349:5349/tcp"; echo "127.0.0.1:7880:7880/tcp"; }
out=$(menv WITH_LIVEKIT=yes || true)
check "WITH_LIVEKIT=yes without MUX is refused, and says why" grep -q "WITH_LIVEKIT=yes needs WITH_MUX=yes" <<<"$out"
check "and nothing was written" [ ! -e "$state/compose.env" ]
menv WITH_MUX=yes >/dev/null
own=$( { range 50000 50200; rest; } | sort)
check "MUX alone has its own LiveKit's ports, as before" eval '[ "$(ports mux)" = "$own" ] && [ -z "$(ports livekit)" ]'
out=$(menv WITH_LIVEKIT=yes)
new=$( { range 50000 50007; range 50100 50200; rest; } | sort)
check "with both LiveKit has the ports and MUX none" eval '[ "$(ports livekit)" = "$new" ] && [ -z "$(ports mux)" ]'
check "and every one of them was open for MUX's own already" [ -z "$(comm -13 <(echo "$own") <(echo "$new"))" ]
check "make env says it, once" [ "$(grep -c "^make env: group calls: at most 10 people each" <<<"$out")" = 1 ]
mk dns IP=$IP >/dev/null
check "make dns names sfu once" [ "$(grep -cE '^sfu +IN A ' "$state/dns.zone")" = 1 ]
check "its files are 0600 in a directory of 0700" [ "$(stat -c %a "$state/livekit" "$state/livekit/env" "$state/livekit/mux.env" | xargs)" = "700 600 600" ]
was=$(sha256sum < "$state/livekit/mux.env")
menv >/dev/null
check "a make env that says nothing of it keeps the part and the key" eval '[ "$(sha256sum < "$state/livekit/mux.env")" = "$was" ] && grep -q "compose/livekit.yaml" "$state/compose.env"'
key=$(sed -n 's/^MUX_LIVEKIT_SECRET=//p' "$state/livekit/mux.env")
check "the key is in no line of make env, of compose.env or make show" eval '! { echo "$out"; cat "$state/compose.env"; mk show; } | grep -F -e "$key" >/dev/null'
check "make show names the part" eval 'mk show | grep WITH_LIVEKIT >/dev/null'
size() { grep -qx "LIVEKIT_CALL_SIZE=$1" "$state/compose.env" && grep -q "\"max_participants\":$1}" "$state/livekit/env" && compose config 2>/dev/null | grep "MUX_VOICE_MAX: \"$1\"" >/dev/null; }
check "a call has 10 people at most, for LiveKit and for MUX" size 10
menv LIVEKIT_CALL_SIZE=25 >/dev/null; menv >/dev/null
check "LIVEKIT_CALL_SIZE=25 is kept, and is theirs too" size 25
bad=; for v in 1 0 251 1000 ten -3 '2 5'; do grep -q "LIVEKIT_CALL_SIZE is a number of people from 2 to 250" <<<"$(menv LIVEKIT_CALL_SIZE="$v" || true)" || bad="$bad '$v'"; done
check "what is no such number is refused${bad:+ (not:$bad)}" [ -z "$bad" ]
menv LIVEKIT_CALL_SIZE=10 >/dev/null
check "the image is by digest" grep -qE '^LIVEKIT_IMAGE=docker.io/livekit/livekit-server@sha256:[0-9a-f]{64}$' "$state/compose.env"
check "its TURN is closed to every address but ours (32 networks, and IPv6), it looks up no address, and makes no room by itself" "$ENGINE" run --rm --network none -v "$state/livekit/env:/env:ro,z" "$PYTHON_IMAGE" python3 -c 'import ipaddress, json, sys
c = json.loads([l for l in open("/env") if l.startswith("LIVEKIT_CONFIG=")][0].split("=", 1)[1]); d = [ipaddress.ip_network(n) for n in c["turn"]["deny_peer_cidrs"]]
v4 = [n for n in d if n.version == 4]
sys.exit(not (sum(n.num_addresses for n in v4) == 2**32 - 1 and not any(ipaddress.ip_address(sys.argv[1]) in n for n in v4) and ipaddress.ip_network("::/0") in d and c["rtc"]["use_external_ip"] is False and c["room"]["auto_create"] is False))' "$IP"
if [ $SERVER = ejabberd ]; then
    menv DOMAINS=$DOMAIN,b.test,c.test ROOMS_DOMAINS=$DOMAIN,b.test >/dev/null
    check "with DOMAINS the first one's MUX has it, takes the accounts of a domain without rooms for its own, and the others have no voice" \
        eval 'c=$(compose config 2>/dev/null) && grep -F -e "$DOMAIN c.test" <<<"$c" >/dev/null && [ -z "$(ports mux-b-test)" ] && [ "$(ports livekit)" = "$new" ]'
    menv DOMAINS=$DOMAIN CONVERTED=yes >/dev/null
fi
menv WITH_LIVEKIT=no >/dev/null
check "LIVEKIT_CALL_SIZE without it is refused" eval 'grep -q "LIVEKIT_CALL_SIZE is for WITH_LIVEKIT=yes" <<<"$(menv LIVEKIT_CALL_SIZE=5 || true)"'
check "WITH_LIVEKIT=no gives MUX its own back, the very same" eval '[ "$(ports mux)" = "$own" ] && [ -z "$(ports livekit)" ]'
if [ $SERVER = ejabberd ]; then
    wipe
    cl() { menv WITH_MUX=yes WITH_LIVEKIT=yes ENABLE_CLUSTER=yes CLUSTER_NODE=10.0.0.1 CLUSTER_NODES="10.0.0.1 10.0.0.2" UPLOAD_DIR="$here" "$@" >/dev/null; }
    cl ENABLE_CLUSTER_PARTS=yes; check "in a cluster it runs on the parts' host, with MUX" eval '[ "$(ports livekit)" = "$new" ] && [ -z "$(ports mux)" ]'
    cl ENABLE_CLUSTER_PARTS=no; check "and on no other" eval '[ -z "$(ports livekit)$(ports mux)" ] && [ -n "$(ports ejabberd)" ]'
fi
wipe
if [ "${DRY:-0}" = 1 ]; then [ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"; exit $fail; fi

# --- live
: "${IMAGE:?IMAGE is the server image}"
project_free
settings=(WITH_MUX=yes WITH_LIVEKIT=yes)
[ -z "${TACKY_SRC:-}" ] || settings+=(LIVEKIT_CALL_SIZE=2)     # (two people talk, and a third one tries)
[ $SERVER != ejabberd ] || settings+=(REGISTRATION_VIA=invite)
menv "${settings[@]}" | sed 's/^/      /'
mk certs-selfsigned >/dev/null
# the operator's proxy: sfu.<domain>, with a certificate of its own
rig=$state/rig; mkdir -p "$rig"; chmod 755 "$rig"
key=(-newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes)
openssl req -x509 "${key[@]}" -days 30 -subj "/CN=rig" -addext basicConstraints=critical,CA:TRUE -keyout "$rig/own.key" -out "$rig/own.crt" 2>/dev/null
openssl req "${key[@]}" -subj "/CN=sfu.$DOMAIN" -keyout "$rig/sfu.key" -out "$rig/sfu.csr" 2>/dev/null
openssl x509 -req -in "$rig/sfu.csr" -CA "$rig/own.crt" -CAkey "$rig/own.key" -days 30 -extfile <(echo "subjectAltName=DNS:sfu.$DOMAIN"; echo basicConstraints=CA:FALSE) -out "$rig/sfu.crt" 2>/dev/null
trust() { cat "$state/ca.pem" "$rig/own.crt" > "$rig/ca.crt"; chmod 644 "$rig"/*; }; trust
cat > "$rig/proxy.sh" <<'N'
names=$(sed -n 's/^nameserver //p' /etc/resolv.conf | head -n 1)
cat > /etc/nginx/conf.d/default.conf <<C
map \$http_upgrade \$up { default upgrade; '' close; }
resolver $names valid=2s ipv6=off;
server {
    listen 443 ssl; ssl_certificate /rig/sfu.crt; ssl_certificate_key /rig/sfu.key;
    location / {
        set \$to http://livekit:7880; proxy_pass \$to; proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade; proxy_set_header Connection \$up; proxy_read_timeout 1h;
    }
}
C
exec nginx -g 'daemon off;'
N
chmod 644 "$rig"/*
case $SERVER in ejabberd) no="ports: !reset [], " ;; *) no= ;; esac
cat > "$rig/on.yaml" <<Y
networks:
  default: {internal: true}
  livekit: {internal: true, ipam: {config: [{subnet: $net.0/24, ip_range: $net.128/25}]}}
services:
  $SERVER: {${no}networks: {default: {aliases: [$DOMAIN]}}}
  livekit:
    ports: !reset []
    networks: !override {livekit: {ipv4_address: $IP}}
    environment: {LIVEKIT_LOOK_EVERY: "2", LIVEKIT_PATIENCE: "20"}
    logging: {driver: "$RIG_LOG"}
  livekit-tls: {environment: {TLS_SYNC_EVERY: "2"}}
  sfu:
    image: $NGINX_IMAGE
    entrypoint: ["sh", "/rig/proxy.sh"]
    volumes: ["$rig:/rig:ro,z"]
    networks: {livekit: {aliases: [sfu.$DOMAIN]}, default: {aliases: [sfu.$DOMAIN]}}
Y
printf '%s\n' 'networks: {default: {internal: true}}' 'services:' '  mux: {ports: !reset []}' "  $SERVER: {${no}networks: {default: {aliases: [$DOMAIN]}}}" > "$rig/off.yaml"
case $SERVER in prosody) more=tests/compose.prosody.yaml: ;; openfire) more=tests/compose.openfire.yaml:tests/compose.openfire-mux.yaml: ;; *) more= ;; esac
files() { export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$more$rig/$1.yaml; }
files on; live=1
if [ -n "${OLD_MUX_IMAGE:-}" ]; then
    MUX_IMAGE=$OLD_MUX_IMAGE menv >/dev/null; out=$(mk up 2>&1 || true)
    check "a MUX too old for it: make up says so and starts nothing" eval 'grep -q "is too old for WITH_LIVEKIT=yes" <<<"$out" && [ -z "$("$ENGINE" ps -aq --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME")" ]'
    menv >/dev/null
fi
mk up > "$rig/up.log" 2>&1 || { tail -20 "$rig/up.log"; echo "make up failed"; compose ps -a; exit 1; }
id() { compose ps -aq "$1"; }
ask() { "$ENGINE" run --rm --network "${COMPOSE_PROJECT_NAME}_livekit" -v "$here/livekit:/t:ro,z" "$PYTHON_IMAGE" python3 /t/ask.py "$@"; }
log() { compose logs --no-log-prefix "$1" 2>/dev/null; }
starts() { log livekit | grep -c 'starting LiveKit server' || true; }
K=$(sed -n 's/^MUX_LIVEKIT_KEY=//p' "$state/livekit/mux.env") S=$(sed -n 's/^MUX_LIVEKIT_SECRET=//p' "$state/livekit/mux.env")
door() { ask door $IP "$@"; }
own() { compose exec -T mux sh -c 'cat /proc/[0-9]*/comm' 2>/dev/null | grep livekit >/dev/null; }   # MUX's own LiveKit runs
check "LiveKit is up, with the certificate" wait_for 60 eval '[ "$(door)" = 401 ]'
check "MUX is there, and has started no LiveKit of its own" wait_for 90 eval 'log mux | grep "connected as conference.$DOMAIN" >/dev/null && ! own'
check "a stranger without a token is refused" [ "$(door)" = 401 ]
check "so is one with a key of his own" [ "$(door "$(ask token stranger strangerstrangerstrangerstranger r 60)")" = 401 ]
check "and one with a token that is over" [ "$(door "$(ask token "$K" "$S" r -60)")" = 401 ]
check "a good token opens no room that nobody made" [ "$(door "$(ask token "$K" "$S" r 60)")" = 404 ]
out=$(ask turn $IP "$K" "$S" $IP $net.3 203.0.113.9 9.9.9.9 || true)
check "through its TURN one gets to our own address and to no other" [ "$(echo $out)" = "$IP open $net.3 refused 403 203.0.113.9 refused 403 9.9.9.9 refused 403" ]
check "LiveKit does not even know the server's or the database's name" eval '! compose exec -T livekit sh -c "nslookup $SERVER || nslookup postgres" >/dev/null 2>&1'
# what it sends out from here on; it starts twice more in that time
"$ENGINE" run -d --log-driver "$RIG_LOG" --name "$COMPOSE_PROJECT_NAME-ears" --network "container:$(id livekit)" --cap-add NET_RAW -v "$here/livekit:/t:ro,z" "$PYTHON_IMAGE" python3 /t/ask.py heard "${EARS:-150}" $net.0/24 >/dev/null
said() { DOMAIN=$DOMAIN "$root/scripts/status.sh" $COMPOSE --env-file "$state/compose.env"; }
check "make status: no call now" [ "$(said)" = "ok     LiveKit: 0 calls, 0 people" ]
check "make check: sfu.<domain> answers and sends a stranger away" eval '( fetch() { "$ENGINE" run --rm --network "${COMPOSE_PROJECT_NAME}_livekit" "$PYTHON_IMAGE" python3 -c "import socket, ssl, sys
c = ssl._create_unverified_context(); s = c.wrap_socket(socket.create_connection((sys.argv[1], 443), 8), server_hostname=sys.argv[1])
s.sendall((\"GET %s HTTP/1.0\r\nHost: %s\r\n\r\n\" % (sys.argv[2], sys.argv[1])).encode()); print(s.recv(4096).decode())" "$@"; }
    say() { echo "$*"; }; . components/livekit/dns.sh; livekit_check_dns ) | grep "^ok https://sfu.$DOMAIN/ LiveKit answers" >/dev/null'

# --- two people in a call
if [ -n "${TACKY_SRC:-}" ]; then
    : "${DEVICE_IMAGE:?}"
    for p in ann bob cleo; do
        case $SERVER in
            ejabberd) compose exec -T ejabberd ejabberdctl register $p "$DOMAIN" secret-$p ;;
            prosody) compose exec -T prosody prosodyctl shell user create "$p@$DOMAIN" secret-$p ;;
            openfire) compose exec -T openfire openfirectl register $p secret-$p ;;
        esac >/dev/null 2>&1 || echo "      no account $p"
    done
    "$ENGINE" run -d --log-driver "$RIG_LOG" --name "$COMPOSE_PROJECT_NAME-talk" --network "${COMPOSE_PROJECT_NAME}_default" --network "${COMPOSE_PROJECT_NAME}_livekit" --init -e HOME=/tmp -e LANG=C.UTF-8 \
        -e TACKY_MEDIA_WEBRTC_TONE_AUDIO=440 -e TACKY_MEDIA_WEBRTC_FAKE_CAMERA=1 -v "$TACKY_SRC:/src:ro" -v "$here/livekit:/t:ro,z" -v "$rig/ca.crt:/ca.crt:ro,z" \
        "$DEVICE_IMAGE" tclsh9.0 /t/voice.tcl "$DOMAIN" "${STAY:-75}" >/dev/null
    talk() { "$ENGINE" logs "$COMPOSE_PROJECT_NAME-talk" 2>&1; }
    wait_for 120 eval 'talk | grep "^media bob\|^failed" >/dev/null' || true
    { talk | grep '^media\|^failed\|^sfu\|^out\|^third' | sort -u || talk | tail -n 12; } | sed 's/^/      /'
    check "both are in by sfu.$DOMAIN" [ "$(talk | grep -c "^sfu wss://sfu.$DOMAIN")" = 2 ]
    check "each hears and sees the other" [ "$(talk | awk '/^media/ { split($4, f, "="); split($5, l, "="); if (f[2] > 40 && l[2] > 0.005) n++ } END { print n + 0 }')" = 2 ]
    check "a third one is refused: LIVEKIT_CALL_SIZE is 2" wait_for 40 eval 'talk | grep -i "^third .*full" >/dev/null'
    check "make status counts them" [ "$(said)" = "ok     LiveKit: 1 call, 2 people" ]
    begun=$(starts); rm -f "$state"/certs/*.pem; mk certs-selfsigned >/dev/null
    check "a new certificate waits for them" wait_for 25 eval 'log livekit | grep "^livekit: the certificate is a new one" >/dev/null'
    sleep 5; check "and they go on" eval '[ "$(starts)" = "$begun" ] && ! talk | grep "^out" >/dev/null'
    check "past its patience it is taken all the same" wait_for 45 eval '[ "$(starts)" = $((begun + 1)) ] && log livekit | grep "with 2 people in calls" >/dev/null'
    wait_for 120 eval '[ "$("$ENGINE" inspect -f "{{.State.Running}}" "$COMPOSE_PROJECT_NAME-talk")" = false ]' || true
    "$ENGINE" rm -f "$COMPOSE_PROJECT_NAME-talk" >/dev/null 2>&1 || true
else echo "--    no TACKY_SRC: no two people in a call"; fi
wait_for 60 eval '[ "$(said)" = "ok     LiveKit: 0 calls, 0 people" ]' || said
begun=$(starts); rm -f "$state"/certs/*.pem; mk certs-selfsigned >/dev/null
check "a new certificate with nobody in a call is taken at once" wait_for 40 eval '[ "$(starts)" = $((begun + 1)) ] && log livekit | tail -20 | grep "nobody is in a call$" >/dev/null'
wait_for 160 eval '[ "$("$ENGINE" inspect -f "{{.State.Running}}" "$COMPOSE_PROJECT_NAME-ears")" = false ]' || true
heard=$("$ENGINE" logs "$COMPOSE_PROJECT_NAME-ears" 2>&1 || true); "$ENGINE" rm -f "$COMPOSE_PROJECT_NAME-ears" >/dev/null 2>&1 || true
check "it has sent nothing to anybody outside, nor asked for a name" [ "$heard" = nothing ]
[ "$heard" = nothing ] || sed 's/^/      /' <<<"$heard"
compose exec -T livekit sh -c 'kill -9 $(pidof livekit-server)' >/dev/null 2>&1 || true
check "its program killed, it is back by itself" wait_for 60 eval '[ "$(starts)" = $((begun + 2)) ] && [ "$(door)" = 401 ]'

[ $fail = 0 ] || { echo "      LiveKit's starts, as compose tells them:"; log livekit | grep -a '^livekit: \|starting LiveKit server\|exit requested' | cut -c1-120 | sed 's/^/      /'; }
# --- off again
menv WITH_LIVEKIT=no >/dev/null; files off
mk up > "$rig/off.log" 2>&1 || tail -n 5 "$rig/off.log"
check "WITH_LIVEKIT=no: MUX runs its own again, and LiveKit is gone" wait_for 90 eval 'own && [ -z "$("$ENGINE" ps -aq --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME" --filter label=com.docker.compose.service=livekit)" ]'
check "MUX connects with the store it had" wait_for 60 eval 'log mux | grep "connected as conference.$DOMAIN" >/dev/null'

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
