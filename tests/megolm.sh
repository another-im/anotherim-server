#!/usr/bin/env bash
# Megolm channels with real clients (make test-megolm): tests/matrix.sh's
# rig with MUX beside the server (compose.megolm.yaml) and its Megolm
# channels' block alone (tests/matrix/megolm-channels.sh): libtacky's real
# device (dora, erin, frank) in MUX channels in Megolm mode (libtacky's
# megolm-0 §5.2: a text channel and a voice channel's chat), the one-time
# keys claimed through the server (mod_megolm); the gateway on as
# MATRIX_GW=1 turns it on, and no part of a channel.
#
#   tests/megolm.sh     `make test-megolm`
#
# Knobs (environment, make passes them through; tests/matrix.sh's too):
#   IMAGE                 the server image (default localhost/anotherim-server:latest)
#   MUX_IMAGE             mux's image with the channel mode (feat/megolm-0-rc9 e935abf
#                         or later; default localhost/mux:megolm-0)
#   TACKY_SRC, TACKY_EXT  the libtacky checkout, built, whose device runs, and
#                         its native extensions (tests/matrix.sh's defaults and check)
#   COMPOSE_PROJECT_NAME  the compose project (default anotherim-megolm-rig)
#   MEGOLM_ONLY="1 2"     only these scenarios' checks
#   KEEP=1, VERBOSE=1     as tests/matrix.sh has them
# Exit status 0 when every check holds; the rig is taken down (its own
# project only) unless KEEP=1.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
export IMAGE=${IMAGE:-localhost/anotherim-server:latest}
export MUX_IMAGE=${MUX_IMAGE:-localhost/mux:megolm-0}
export COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME:-anotherim-megolm-rig${LANE:+-$LANE}}
export MATRIX_ONLY=megolm
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
for i in "$IMAGE" "$MUX_IMAGE"; do
    "$ENGINE" image exists "$i" 2>/dev/null || { echo "no image $i (the server's: make image; mux's: its make image)"; exit 1; }
done
exec "$here/matrix.sh"
