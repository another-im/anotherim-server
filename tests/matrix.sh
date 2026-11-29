#!/usr/bin/env bash
# The Matrix federation rig (make test-matrix): the server image, with our
# fork of mod_matrix_gw, as another.test, federating with a Synapse as
# synapse.test under a test CA (tests/compose.matrix.yaml), driven from a
# client container on both sides: xmpp.py logs in as ann (and her second
# resource) on another.test, mx.py (matrix-nio) as bob and carol on
# synapse.test (tests/matrix/).
#
#   tests/matrix.sh     `make test-matrix`; IMAGE is the server's image
#
# Knobs (environment, make passes them through):
#   IMAGE                 the server image under test
#   COMPOSE_PROJECT_NAME  the compose project (default anotherim-matrix-rig);
#                         rigs with different names run side by side, as
#                         nothing is published on the host
#   CLIENT_IMAGE          the drivers' image (tests/matrix/client.Dockerfile;
#                         bump its tag here when that file changes)
#   SYNAPSE_IMAGE         the Synapse under test
#   MATRIX_ONLY="2 5"     only these blocks (numbers, or `calls`, `media`, `e2e-keys`, `todevice`, `e2e`, `rooms`, `content`, `device`, `service`, `fedauth`,
#                         and `rtc`, the MatrixRTC block, which runs only when named: tests/matrix/rtc.sh, its knobs there)
#   KEEP=1                leave the project running; VERBOSE=1 the drivers' output
#   RIG_ONLY=1            bring the rig up and stop (implies KEEP)
#   TACKY_SRC             the libtacky checkout, built, whose device the device,
#                         Element and Megolm blocks run (default ../libtacky,
#                         the checkout beside this repository)
#   TACKY_EXT             its native extensions, a _build/ext of the same
#                         native code (default $TACKY_SRC/_build/ext); a tree
#                         without a built core/crypto/omemo/sqlite3 there stops
#                         the run (exit 2) before the rig comes up, and so
#                         does a tree that does not load in DEVICE_IMAGE once
#                         the rig is up (device.tcl's packages); the tree
#                         used is printed as `device: libtacky <dir> at <sha>`
#   DEVICE_IMAGE          the image it runs in (localhost/libtacky-build:linux-l1)
#   DEVICE_ONLY="1 2"     only these scenarios of the device block
#   MATRIX_ONLY=element   the Element block (run only when named; it brings the
#                         device block's container too): tests/matrix/element.sh
#   ELEMENT_IMAGE         its image (tests/matrix/element.Dockerfile; bump the tag
#                         here when that file changes)
#   ELEMENT_SHOTS         where a failing Element step leaves its screenshot
#                         (default state/another.test/element-shots)
#   ELEMENT_ONLY="1 2"    only these scenarios of the Element block
#   MATRIX_ONLY=megolm    the Megolm channels' block (tests/megolm.sh, make
#                         test-megolm; run only when named): MUX_IMAGE beside the
#                         server, tests/matrix/megolm-channels.sh; MEGOLM_ONLY="1 2"
#
# Checked, each a line (the WP1 list of matrix-e2ee-design.md §4.2):
#  1. the federation endpoints: key/v2/server signed by the configured key,
#     version naming the fork, query/profile with ann's vCard nickname
#  2. direct chats both ways: bob invites ann (is_direct) and writes, ann
#     answers, ten each way; ann writes first to bob%synapse.test@matrix.another.test,
#     the room is made and bob joins; corrections and reactions both ways
#  3. rooms: ann joins #lounge%synapse.test@matrix.another.test, gets the
#     members, the subject and the history, writes and reads, a second
#     resource of hers joins too, she leaves (Synapse sees the leave); an
#     invite from bob reaches her as a mediated MUC invite and she joins
#  4. a restart of ejabberd: the direct chat continues in the same room and
#     a room takes the next event
#  5. typing and read receipts both ways (XEP-0085, XEP-0333)
#  6. spec conformance: /send answers {"pdus": ...}, a request for another
#     destination is refused, /state and /query/directory and make_leave
#     answer, /user/devices has the spec's shape
#  7. robustness: a malformed PDU, an unknown room version, a body over the
#     limit: an error answer each, and the rooms still work
# then tests/matrix/calls.sh (MATRIX_ONLY=calls: 1:1 calls),
# tests/matrix/media.sh (block 8, MATRIX_ONLY=media too: files both ways
# through the rig's upload store, tests/matrix/store.py as store.test:9443)
# and tests/matrix/e2ekeys.sh (MATRIX_ONLY=e2e-keys: ann's devices' keys at
# the gateway, Synapse fetching and claiming them, and kay's the other way)
# and tests/matrix/todevice.sh (MATRIX_ONLY=todevice: a device's queue and
# to-device messages both ways)
# and tests/matrix/e2erooms.sh (MATRIX_ONLY=e2e: the end-to-end room events,
# an encrypted direct chat and room with a matrix-nio E2E user, <sent/>,
# <room-info/>, <encryption/>, <redact/>, <event-id/>, <not-encrypted/>)
# and tests/matrix/rooms.sh (MATRIX_ONLY=rooms: Matrix rooms as complete MUC
# rooms both ways: members, roles, admin requests, subject and name, invites,
# moderation, a room made from XMPP and its alias, typing, history)
# and tests/matrix/content.sh (block 9, MATRIX_ONLY=content too: profiles
# with avatars, a Matrix user's vCard and presence, replies, mentions,
# places, polls, stickers, receipts, msgtypes)
# and tests/matrix/device.sh (MATRIX_ONLY=device: dora's real libtacky device,
# tests/matrix/device.tcl, against nio's end-to-end encryption, the
# scenarios of matrix-e2ee-design.md §7.3 and more)
# and tests/matrix/service.sh (MATRIX_ONLY=service: a service user and its
# service room, as MUX's Megolm channels use them: tests/matrix/svc.py as a
# stand-in component, svnio with nio's encryption, a restart)
# and tests/matrix/audit2.sh (MATRIX_ONLY=audit2: the second audit's logic
# fixes a rig shows: a correction and a reaction after a restart, a
# to-device EDU held while synapse.test is down and delivered after)
# and tests/matrix/fedauth.sh (MATRIX_ONLY=fedauth, last: a hostile server
# stood in by fed.py: origins with no key, invites to refuse, a forged PDU
# content, a one-time-key claim flood)
# and tests/matrix/element.sh (MATRIX_ONLY=element, only when named: Element
# Web in headless Chromium against dora's libtacky device, encrypted rooms
# both ways, on synapse.test and hosted by us)
# Exit status 0 when every check holds; KEEP=1 leaves the project running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
IMAGE=${IMAGE:-dev.another.im/another-im/anotherim-server:latest}
SYNAPSE_IMAGE=${SYNAPSE_IMAGE:-ghcr.io/element-hq/synapse@sha256:390f5e67227378eb87c84627b57f0582cdb235fcc8159d89f371f37bf7cccfd7}
CLIENT_IMAGE=${CLIENT_IMAGE:-localhost/anotherim-matrix-rig-client:1}
DOMAIN=another.test
state=$root/state/$DOMAIN
export IMAGE SYNAPSE_IMAGE CLIENT_IMAGE STATE=$state MATRIX_CA=$state/matrix-ca
export COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME:-anotherim-matrix-rig} COMPOSE_FILE=$here/compose.matrix.yaml
# the device block's container comes up only when the block runs
if [ -z "${MATRIX_ONLY:-}" ] || [[ " $MATRIX_ONLY " == *" device "* ]]; then
    export COMPOSE_PROFILES=device
fi
# the Megolm channels' block (tests/matrix/megolm-channels.sh, make
# test-megolm) runs only when named: MUX beside the server
# (compose.megolm.yaml), the device's and Element's containers too
MEGOLM=0
if [[ " ${MATRIX_ONLY:-} " == *" megolm "* ]]; then
    MEGOLM=1
    MUX_IMAGE=${MUX_IMAGE:-localhost/mux:mg-mx}
    export MUX_IMAGE
    COMPOSE_FILE=$COMPOSE_FILE:$here/compose.megolm.yaml
fi
# the Element block (tests/matrix/element.sh) runs only when named, with
# the device's container beside Element's
ELEMENT_IMAGE=${ELEMENT_IMAGE:-localhost/anotherim-matrix-rig-element:1}
export ELEMENT_IMAGE ELEMENT_SHOTS=${ELEMENT_SHOTS:-$state/element-shots}
if [[ " ${MATRIX_ONLY:-} " == *" element "* ]] || [ "$MEGOLM" = 1 ]; then
    export COMPOSE_PROFILES=device,element
    [ "$MEGOLM" = 1 ] && COMPOSE_PROFILES=$COMPOSE_PROFILES,megolm
    mkdir -p "$ELEMENT_SHOTS"
    "$ENGINE" image exists "$ELEMENT_IMAGE" 2>/dev/null ||
        "$ENGINE" build -q -t "$ELEMENT_IMAGE" -f "$here/matrix/element.Dockerfile" "$here/matrix" >/dev/null
fi
# the MatrixRTC block (tests/matrix/rtc.sh) runs only when named
# (MATRIX_ONLY=rtc): its services are compose.matrixrtc.yaml's
RTC=0
if [[ " ${MATRIX_ONLY:-} " == *" rtc "* ]]; then
    RTC=1
    COMPOSE_FILE=$COMPOSE_FILE:$here/compose.matrixrtc.yaml
fi
# the libtacky device (the device and Element blocks, test-megolm,
# test-matrix-deb): TACKY_SRC, a libtacky checkout, by default the one
# beside this repository (../libtacky), and TACKY_EXT, its build's native
# extensions (by default its own _build/ext). Checked before the rig comes
# up: a tree without a built ext would give a device that never starts
# and a block of FAILs from its first step.
TACKY_SRC=${TACKY_SRC:-$(cd "$root/.." && pwd)/libtacky}
TACKY_EXT=${TACKY_EXT:-$TACKY_SRC/_build/ext}
export TACKY_SRC TACKY_EXT
if [[ ",${COMPOSE_PROFILES:-}," == *,device,* ]]; then
    [ -f "$TACKY_SRC/tacky/xmpp/client/client.tcl" ] || {
        echo "TACKY_SRC=$TACKY_SRC is no libtacky checkout (the device's tree; see tests/matrix.sh's knobs)" >&2
        exit 2
    }
    for p in core crypto omemo sqlite3; do
        [ -f "$TACKY_EXT/$p/pkgIndex.tcl" ] && ls "$TACKY_EXT/$p"/*.so >/dev/null 2>&1 || {
            echo "TACKY_EXT=$TACKY_EXT has no built $p extension: build libtacky there first" \
                "(docker/run.sh make all in $TACKY_SRC) or name a built tree with TACKY_SRC/TACKY_EXT" >&2
            exit 2
        }
    done
    echo "device: libtacky $TACKY_SRC at $(git -C "$TACKY_SRC" rev-parse --short HEAD 2>/dev/null || echo '?')," \
        "ext $TACKY_EXT"
    # a tree behind its own origin/develop (local refs, no fetch) is likely
    # stale, ../libtacky above all; a warning, never a failure
    git -C "$TACKY_SRC" merge-base --is-ancestor origin/develop HEAD 2>/dev/null ||
        echo "WARNING: $TACKY_SRC's HEAD does not contain its origin/develop (stale tree? name a current one with TACKY_SRC)" >&2
fi
cd "$here"

compose() { $COMPOSE "$@"; }
# mx USER STEP...: the Matrix driver; xmpp JID PASSWORD STEP...: the XMPP one
mx() { compose exec -T client python3 /rig/mx.py "$@"; }
xmpp() { compose exec -T client python3 /rig/xmpp.py "$@"; }
ctl() { compose exec -T ejabberd ejabberdctl "$@"; }
# fed METHOD PATH [JSON]: a signed federation request to another.test, as synapse.test
fed() { compose exec -T synapse python3 /conf/fed.py "$@"; }

# the deployment and the CA, made once per state directory
# (MATRIX_GW=1: the gateway, off in the image's default configuration)
make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=127.0.0.1 POW_DIFFICULTY=1 MATRIX_GW=1 \
    REGISTRATION_TIMEOUT=infinity UPLOAD_URL=https://store.test:9443/files/ IMAGE="$IMAGE" \
    $([ "$MEGOLM" = 1 ] && echo MUX=1 MUX_IMAGE="$MUX_IMAGE") >/dev/null 2>&1
leaf() {    # leaf NAME SAN...
    openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$2" \
        -keyout "$ca/$1.key" -out "$ca/$1.csr" 2>/dev/null
    # what a strict verifier (Python's, Go's) wants of a leaf
    printf '%s\n' "subjectAltName=$(printf 'DNS:%s,' "${@:2}" | sed 's/,$//')" \
        basicConstraints=CA:FALSE keyUsage=critical,digitalSignature extendedKeyUsage=serverAuth,clientAuth \
        subjectKeyIdentifier=hash authorityKeyIdentifier=keyid > "$ca/$1.ext"
    openssl x509 -req -in "$ca/$1.csr" -CA "$ca/ca.crt" -CAkey "$ca/ca.key" -CAcreateserial \
        -days 3650 -extfile "$ca/$1.ext" -out "$ca/$1.crt" 2>/dev/null
    rm -f "$ca/$1.csr" "$ca/$1.ext"
}
ca=$MATRIX_CA
if [ ! -f "$ca/ca.crt" ]; then
    mkdir -p "$ca"
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 \
        -subj "/CN=anotherim matrix rig CA" -addext basicConstraints=critical,CA:TRUE \
        -addext keyUsage=critical,keyCertSign,cRLSign -keyout "$ca/ca.key" -out "$ca/ca.crt" 2>/dev/null
    leaf another another.test conference.another.test matrix.another.test
    leaf synapse synapse.test
    chmod 0644 "$ca"/*
fi
# the upload store's https (store.py), made apart for state made before it
if [ ! -f "$ca/store.crt" ]; then
    leaf store store.test
    chmod 0644 "$ca"/store.*
fi
mkdir -p "$state/certs"
cat "$ca/another.crt" "$ca/another.key" "$ca/ca.crt" > "$state/certs/server.pem"
chmod 0644 "$state/certs/server.pem"
cp "$here/matrix/homeserver.yaml" "$here/matrix/fed.py" "$ca/"
[ "$RTC" = 1 ] && . "$here/matrix/rtc-setup.sh"
[ "$MEGOLM" = 1 ] && . "$here/matrix/megolm-setup.sh"

"$ENGINE" image exists "$CLIENT_IMAGE" 2>/dev/null ||
    "$ENGINE" build -q -t "$CLIENT_IMAGE" -f "$here/matrix/client.Dockerfile" "$here/matrix" >/dev/null

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then
        echo "kept: COMPOSE_PROJECT_NAME=$COMPOSE_PROJECT_NAME COMPOSE_FILE=$COMPOSE_FILE $COMPOSE down -v"
    else
        compose down -v >/dev/null 2>&1 || true
    fi
}
on_exit cleanup

compose down -v >/dev/null 2>&1 || true
up_err=$(compose up -d 2>&1 >/dev/null) || {
    echo "the rig did not come up ($COMPOSE up -d):"; echo "$up_err" | tail -20; exit 1
}
for _ in $(seq 60); do
    ctl status >/dev/null 2>&1 && break
    sleep 1
done
ctl status >/dev/null || { echo "ejabberd did not start"; compose logs --tail 30 ejabberd; exit 1; }
for _ in $(seq 60); do
    compose exec -T client python3 -c 'import urllib.request; urllib.request.urlopen("http://synapse.test:8008/health")' \
        >/dev/null 2>&1 && break
    sleep 1
done
for u in ann; do ctl register "$u" "$DOMAIN" "secret-$u" >/dev/null; done
# the device's tree loads in its container as device.tcl loads it (an ext
# built for another tree or image fails here, not at the first device step)
if [[ ",${COMPOSE_PROFILES:-}," == *,device,* ]]; then
    probe=$(compose exec -T device tclsh9.0 <<'EOF' 2>&1
lappend auto_path /src/tacky {*}[lsort [glob -nocomplain -type d /src/_build/ext/*]] /src/tests/client /src/tests/driver
if {[catch {package require tacky::driver; package require tacky::mockmedia; package require tacky::xmpp::client} err]} { puts "ERROR $err"; exit 1 }
puts loaded
EOF
    ) || true
    [ "$probe" = loaded ] || {
        echo "the device's libtacky ($TACKY_SRC, ext $TACKY_EXT) does not load in ${DEVICE_IMAGE:-localhost/libtacky-build:linux-l1}: $probe" >&2
        exit 2
    }
fi

[ "${RIG_ONLY:-0}" = 1 ] && { KEEP=1; echo "rig up"; exit 0; }

. "$here/matrix/scenarios.sh"
. "$here/matrix/calls.sh"
. "$here/matrix/media.sh"
. "$here/matrix/e2ekeys.sh"
. "$here/matrix/todevice.sh"
. "$here/matrix/e2erooms.sh"
. "$here/matrix/rooms.sh"
. "$here/matrix/content.sh"
. "$here/matrix/device.sh"
. "$here/matrix/service.sh"
. "$here/matrix/audit2.sh"
. "$here/matrix/fedauth.sh"
. "$here/matrix/rtc.sh"
. "$here/matrix/element.sh"
. "$here/matrix/megolm-channels.sh"

if [ "$fail" != 0 ]; then
    echo "--- ejabberd:"; compose logs --tail 40 ejabberd 2>&1
    echo "--- synapse:"; compose logs --tail 40 synapse 2>&1
fi
exit "$fail"
