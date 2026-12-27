#!/usr/bin/env bash
# Megolm channels with real clients (make test-megolm): the server image
# with WITH_MUX=yes (tests/compose.megolm.yaml) and libtacky's real device
# (dora, erin, frank) in MUX channels in Megolm mode (libtacky's megolm-0
# §5.2: a text channel and a voice channel's chat), on a
# server without a claim service for one-time keys. What is checked, scenario by
# scenario, is at the head of tests/megolm/channels.sh.
#
#   tests/megolm.sh     `make test-megolm`
#
# Knobs (environment, make passes them through):
#   IMAGE                 the server image (default localhost/anotherim-server:latest)
#   MUX_IMAGE             mux's image with the channel mode (default localhost/mux:megolm-0)
#   TACKY_SRC             the libtacky checkout, built, whose device runs
#                         (default ../libtacky, the checkout beside this repository);
#                         later than 1.5.0-rc2 (docs/tests.md)
#   TACKY_EXT             its native extensions, a _build/ext of the same
#                         native code (default $TACKY_SRC/_build/ext); a tree
#                         without a built core/crypto/omemo/sqlite3 there, or
#                         one that does not load in DEVICE_IMAGE, ends the run (2)
#   DEVICE_IMAGE          the image it runs in (localhost/libtacky-build:linux-l1)
#   COMPOSE_PROJECT_NAME  the compose project (default anotherim-megolm-rig);
#                         LANE=<a word> puts the word behind it, for a run beside another
#   MEGOLM_ONLY="1 2"     only these scenarios' checks
#   KEEP=1                leave the rig running; VERBOSE=1 the drivers' output
# Exit status 0 when every check holds; the rig is taken down (its own
# project only) unless KEEP=1.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
IMAGE=${IMAGE:-localhost/anotherim-server:latest}
MUX_IMAGE=${MUX_IMAGE:-localhost/mux:megolm-0}
DEVICE_IMAGE=${DEVICE_IMAGE:-localhost/libtacky-build:linux-l1}
TACKY_SRC=${TACKY_SRC:-$(cd "$root/.." && pwd)/libtacky}
TACKY_EXT=${TACKY_EXT:-$TACKY_SRC/_build/ext}
DOMAIN=another.test
state=$root/state/$DOMAIN
ca=$state/test-ca
export IMAGE MUX_IMAGE DEVICE_IMAGE TACKY_SRC TACKY_EXT PYTHON_IMAGE POSTGRES_IMAGE STATE=$state CA=$ca ROOT=$root
export PODMAN_COMPOSE_WARNING_LOGS=false
project anotherim-megolm-rig
project_free
export COMPOSE_FILE=$here/compose.megolm.yaml
for i in "$IMAGE" "$MUX_IMAGE"; do
    "$ENGINE" image inspect "$i" >/dev/null 2>&1 || { echo "no image $i (the server's: make image; mux's: its make image)"; exit 1; }
done
# the device's tree, checked before the rig comes up: without a built ext it
# would never start, and every check fail from the first step
[ -f "$TACKY_SRC/tacky/xmpp/client/client.tcl" ] || { echo "TACKY_SRC=$TACKY_SRC is no libtacky checkout" >&2; exit 2; }
for p in core crypto omemo sqlite3; do
    [ -f "$TACKY_EXT/$p/pkgIndex.tcl" ] && ls "$TACKY_EXT/$p"/*.so >/dev/null 2>&1 || {
        echo "TACKY_EXT=$TACKY_EXT has no built $p extension: build libtacky there first" \
            "(docker/run.sh make all in $TACKY_SRC) or name a built tree with TACKY_SRC/TACKY_EXT" >&2
        exit 2
    }
done
echo "device: libtacky $TACKY_SRC at $(git -C "$TACKY_SRC" rev-parse --short HEAD 2>/dev/null || echo '?'), ext $TACKY_EXT"

compose() { $COMPOSE "$@"; }
ctl() { compose exec -T ejabberd ejabberdctl "$@"; }
# has FILE REGEX: FILE (a driver's output) has a line matching REGEX, other
# than a driver's own `timeout REGEX` or `  seen: ...` lines
has() { grep -Ev '^(timeout |  seen: )' "$1" | grep -E -- "$2" >/dev/null; }
# run NAME DRIVER ARGS...: a driver's run, its output kept in $tmp/NAME
# (its errors in $tmp/NAME.err)
run() {
    local n=$1 rc=0; shift
    "$@" > "$tmp/$n" 2> "$tmp/$n.err" || rc=$?
    [ "${VERBOSE:-0}" = 1 ] && sed "s/^/  [$n] /" "$tmp/$n"
    return $rc
}
# re TEXT: TEXT as a regex of itself
re() { printf '%s' "$1" | sed 's/[]$.*+?^(){}|[\\]/\\&/g'; }

# the deployment, and a CA with the server's certificate, made once per state directory
make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=127.0.0.1 REGISTRATION_VIA=invite,captcha CAPTCHA_DIFFICULTY=1 \
    REGISTRATION_INTERVAL=infinity IMAGE="$IMAGE" WITH_MUX=yes MUX_IMAGE="$MUX_IMAGE" >/dev/null 2>&1
if [ ! -f "$ca/ca.crt" ]; then
    mkdir -p "$ca" "$state/certs"
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 \
        -subj "/CN=anotherim megolm rig CA" -addext basicConstraints=critical,CA:TRUE \
        -addext keyUsage=critical,keyCertSign,cRLSign -keyout "$ca/ca.key" -out "$ca/ca.crt" 2>/dev/null
    openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$DOMAIN" \
        -keyout "$ca/server.key" -out "$ca/server.csr" 2>/dev/null
    printf '%s\n' "subjectAltName=DNS:$DOMAIN,DNS:conference.$DOMAIN" basicConstraints=CA:FALSE \
        keyUsage=critical,digitalSignature extendedKeyUsage=serverAuth > "$ca/server.ext"
    openssl x509 -req -in "$ca/server.csr" -CA "$ca/ca.crt" -CAkey "$ca/ca.key" -CAcreateserial \
        -days 3650 -extfile "$ca/server.ext" -out "$ca/server.crt" 2>/dev/null
    cat "$ca/server.crt" "$ca/server.key" "$ca/ca.crt" > "$state/certs/server.pem"
    chmod 0644 "$ca/ca.crt" "$state/certs/server.pem"
fi

tmp=$(mktemp -d)
cleanup() {
    rm -rf -- "$tmp"
    if [ "${KEEP:-0}" = 1 ]; then
        echo "kept: COMPOSE_PROJECT_NAME=$COMPOSE_PROJECT_NAME COMPOSE_FILE=$COMPOSE_FILE $COMPOSE down -v"
    else
        compose down -v >/dev/null 2>&1 || true
    fi
}
on_exit cleanup
up_err=$(compose up -d 2>&1 >/dev/null) || { echo "the rig did not come up ($COMPOSE up -d):"; echo "$up_err" | tail -20; exit 1; }
up() { ctl status >/dev/null 2>&1; }
wait_for 60 up || { echo "ejabberd did not start"; compose logs --tail 30 ejabberd; exit 1; }
# the device's tree loads in its container as device.tcl loads it (an ext
# built for another tree or image fails here, not at the first step)
probe=$(compose exec -T device tclsh9.0 <<'EOF' 2>&1
lappend auto_path /src/tacky {*}[lsort [glob -nocomplain -type d /src/_build/ext/*]] /src/tests/client /src/tests/driver
if {[catch {package require tacky::driver; package require tacky::mockmedia; package require tacky::xmpp::client} err]} { puts "ERROR $err"; exit 1 }
puts loaded
EOF
) || true
[ "$probe" = loaded ] || { echo "the device's libtacky ($TACKY_SRC, ext $TACKY_EXT) does not load in $DEVICE_IMAGE: $probe" >&2; exit 2; }

. "$here/megolm/channels.sh"

hooks_whole compose exec -T ejabberd
[ "$fail" = 0 ] || { echo "--- ejabberd:"; compose logs --tail 40 ejabberd 2>&1; }
exit "$fail"
