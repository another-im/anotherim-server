#!/usr/bin/env bash
# No container of a deployment hangs on another: any one that dies comes
# back by its restart policy alone, and the parts are connected again,
# with nobody touching anything. With the group rooms and the Telegram
# gateway (on its fake Telegram) and the UnifiedPush server (ntfy), live, on ejabberd, Prosody or Openfire.
#
#   tests/alone.sh [ejabberd|prosody|openfire]     IMAGE, APUSHD_IMAGE, MUX_IMAGE, TACKYGRAM_IMAGE
#
# With FPUSH_IMAGE the push service is fpush in apushd's place.
#
# Checked: no service shares another's network; from a part's place in the
# deployment's network the component port answers, and the admin API of
# ejabberd and Openfire does not; the server's own process killed (SIGKILL from the host, as
# a crash or the kernel's memory killer does it), then each other
# container's: each time every part is connected within a minute and ann
# logs in; everything stopped and started by hand in three orders, as a
# host's restart may do it; the TURN server answers after each of its ways.
# "Connected" is counted in the server's container: the open connections
# on its component ports, one a part. The seconds are written behind.
# DOMAIN, COMPOSE_PROJECT_NAME place the run; KEEP=1 leaves it running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-ejabberd}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
DOMAIN=${DOMAIN:-alone-$SERVER.test} IP=127.0.0.1
project anotherim-alone-$SERVER
MUX_IMAGE=${MUX_IMAGE:-dev.another.im/another-im/mux:0.4.0-rc2}
TACKYGRAM_IMAGE=${TACKYGRAM_IMAGE:-dev.another.im/another-im/tackygram:0.7.0-rc2}
state=$root/state/$DOMAIN
cd "$root"

mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
id() { compose ps -aq "$1"; }
c() { local cmd=$1; shift; xmpp_client "container:$(id "$SERVER")" "$cmd" localhost 5223 "$@" 2>&1 || true; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || "$ENGINE" unshare rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN, project $COMPOSE_PROJECT_NAME"; return; fi
    [ -z "${COMPOSE_FILE:-}" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    wipe
}
project_free
on_exit cleanup
wipe

case $SERVER in
    ejabberd)
        settings=(POW_DIFFICULTY=1) turn=ejabberd admin=5280
        overlay=$state/rig.yaml
        account() { compose exec -T ejabberd ejabberdctl register ann "$DOMAIN" secret-ann >/dev/null; } ;;
    prosody)
        settings=(SERVER=prosody) turn=turn admin=    # (its admin shell is a socket in its container)
        overlay=tests/compose.prosody.yaml:tests/compose.prosody-tackygram.yaml
        account() {
            local t; t=$(compose exec -T prosody prosodyctl shell invite create_account "$DOMAIN" 2>/dev/null | sed -n 's/.*preauth=\([A-Za-z0-9_-]*\).*/\1/p')
            c invitereg "$DOMAIN" ann secret-ann "$t" >/dev/null
        } ;;
    openfire)
        settings=(SERVER=openfire) turn=turn admin=9090
        overlay=tests/compose.openfire.yaml:tests/compose.openfire-mux.yaml:tests/compose.openfire-tackygram.yaml
        account() { compose exec -T openfire openfirectl register ann secret-ann >/dev/null; } ;;
    *) echo "tests/alone.sh: no server is called $SERVER"; exit 2 ;;
esac

if [ -n "${FPUSH_IMAGE:-}" ]; then  # with a key of nobody's: it connects to the server, and pushes nothing here
    fk=$(mktemp -d)
    openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=im.example -keyout "$fk/key" -out "$fk/crt" 2>/dev/null
    openssl pkcs12 -export -in "$fk/crt" -inkey "$fk/key" -passout pass:x -out "$fk/app.p12"; rm "$fk/key" "$fk/crt"
    echo '{"app": {"type": "apple", "is_default_module": true, "apns": {"certFilePath": "/etc/fpush/app.p12", "certPassword": "x", "topic": "im.example"}}}' > "$fk/modules.json"
    settings+=(PUSH_SERVICE=fpush FPUSH_KEYS="$fk" FPUSH_IMAGE="$FPUSH_IMAGE")
fi
mk env IP=$IP "${settings[@]}" IMAGE="${IMAGE:?}" APUSHD_IMAGE="${APUSHD_IMAGE:?}" ROOMS=mux MUX_IMAGE="$MUX_IMAGE" \
    TACKYGRAM=1 TG_API_ID=1 TG_API_HASH=x TACKYGRAM_IMAGE="$TACKYGRAM_IMAGE" NTFY=1 2>&1 | sed 's/^/      /'
[ -z "${fk:-}" ] || rm -r "$fk"
mk certs-selfsigned >/dev/null
[ $SERVER != ejabberd ] || printf '%s\n' 'services:' '  ejabberd: {ports: !reset []}' '  tackygram:' \
    '    command: [-data, /var/lib/tackygram, -host, ejabberd, -port, "5350", -engine-args, -fake]' > "$state/rig.yaml"
export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$overlay:$(tests/noports.sh "$state")
mk up >/dev/null 2>&1 || { echo "make up failed"; compose ps -a; exit 1; }

connected() { [ "$(links "$(id "$SERVER")")" = 3 ]; }
login() { c mechs "ann@$DOMAIN" secret-ann SCRAM-SHA-256 | grep '^sasl SCRAM-SHA-256: accepted' >/dev/null; }
# a STUN binding request to the TURN server's name, from the deployment's network
beside() { "$ENGINE" run --rm --network "${COMPOSE_PROJECT_NAME}_default" "$PYTHON_IMAGE" python3 -c "$@"; }
stun() {
    beside 'import socket, sys
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.settimeout(3)
s.sendto(bytes.fromhex("000100002112a442") + b"anotherim-02", (sys.argv[1], 3478))
sys.exit(s.recv(500)[:2] != b"\x01\x01")' "$turn" 2>/dev/null
}
# ntfy has nothing of the server's: it answers by itself, in a network of its own
ntfy() { compose exec -T ntfy wget -q -O - http://127.0.0.1:8080/v1/health 2>/dev/null | grep '"healthy":true' >/dev/null; }
whole() {   # whole WHAT: within a minute the parts are connected, ann logs in, TURN answers
    local t=$SECONDS
    if wait_for 60 connected; then t=$((SECONDS - t)); check "$1: the three parts are connected again ($t s)" true
    else check "$1: the three parts are connected again" false; compose ps -a --format '{{.Service}} {{.State}}' | xargs; fi
    check "$1: ann logs in" wait_for 30 login
    check "$1: the TURN server answers" wait_for 30 stun
    check "$1: ntfy answers" wait_for 30 ntfy
}

wait_for 240 connected || { echo "FAIL  the parts did not connect at first"; compose ps -a; for s in $SERVER $([ -n "${FPUSH_IMAGE:-}" ] && echo fpush || echo apushd) mux tackygram; do compose logs --tail 8 $s 2>&1 | cut -c1-200; done; exit 1; }
wait_for 60 account || true
check "ann logs in" login
check "the TURN server answers" wait_for 30 stun

shares=$(for s in $(compose ps -a --format '{{.Service}}'); do "$ENGINE" inspect -f "$s {{.HostConfig.NetworkMode}}" "$(id "$s")"; done | grep ' container:' || true)
check "no container is in another's network${shares:+ ($shares)}" [ -z "$shares" ]
try() { beside 'import socket, sys; socket.create_connection((sys.argv[1], int(sys.argv[2])), 3)' "$SERVER" "$1" >/dev/null 2>&1; }
check "from a part's place the component port answers" try 5347
[ -z "$admin" ] || check "and the server's admin API ($admin) does not" eval '! try $admin'

check "ntfy is not in the server's network" eval '! beside "import socket; socket.create_connection((\"ntfy\", 8080), 3)" >/dev/null 2>&1'

others=$(compose ps -a --format '{{.Service}}' | sort -u | grep -vx "$SERVER" | xargs)
for s in $SERVER $others; do
    kill -9 "$("$ENGINE" inspect -f '{{.State.Pid}}' "$(id $s)")"
    sleep 3
    whole "$s killed"
done

ids() { for s in "$@"; do id "$s"; done; }
for order in "$SERVER $others" "$others $SERVER" "$(printf '%s\n' $others $SERVER | sort -r | xargs)"; do
    "$ENGINE" stop -t 20 $(ids $SERVER $others) >/dev/null 2>&1
    for i in $(ids $order); do "$ENGINE" start "$i" >/dev/null 2>&1 || echo "      start: $i was refused"; done
    whole "stopped, and started in the order $order"
done
log_clean
exit $fail
