#!/usr/bin/env bash
# Megolm channels with real clients (make test-megolm): tests/matrix.sh's
# federation rig with MUX beside the server (compose.megolm.yaml) and its
# Megolm channels' block alone (tests/matrix/megolm-channels.sh): libtacky's
# real device (dora, erin, frank), matrix-nio with E2EE (nina, otto, paul)
# and Element Web in headless Chromium (elle) in a MUX channel whose traffic
# is Megolm in a Matrix room the gateway hosts (mux-megolm-0).
#
#   tests/megolm.sh     `make test-megolm`
#
# Knobs (environment, make passes them through; tests/matrix.sh's too):
#   IMAGE                 the server image, with the gateway's service users
#                         (default localhost/anotherim-server:mg-sv)
#   MUX_IMAGE             mux's image, with -matrix-gateway (default localhost/mux:mg-mx)
#   TACKY_SRC, TACKY_EXT  the libtacky checkout, built, whose device runs, and
#                         its native extensions (default /data/another-im/wt-lt-mgm)
#   COMPOSE_PROJECT_NAME  the compose project (default anotherim-megolm-rig)
#   MEGOLM_ONLY="1 2"     only these scenarios' checks
#   KEEP=1, VERBOSE=1, ELEMENT_SHOTS   as tests/matrix.sh has them
# Exit status 0 when every check holds; the rig is taken down (its own
# project only) unless KEEP=1.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
export IMAGE=${IMAGE:-localhost/anotherim-server:mg-sv}
export MUX_IMAGE=${MUX_IMAGE:-localhost/mux:mg-mx}
export TACKY_SRC=${TACKY_SRC:-/data/another-im/wt-lt-mgm}
export TACKY_EXT=${TACKY_EXT:-$TACKY_SRC/_build/ext}
export COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME:-anotherim-megolm-rig}
export MATRIX_ONLY=megolm
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
for i in "$IMAGE" "$MUX_IMAGE"; do
    "$ENGINE" image exists "$i" 2>/dev/null || { echo "no image $i (the server's: make image; mux's: its make image)"; exit 1; }
done
[ -d "$TACKY_EXT" ] || { echo "no built libtacky at $TACKY_SRC ($TACKY_EXT missing)"; exit 1; }
exec "$here/matrix.sh"
