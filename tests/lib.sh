# tests/lib.sh: what the live tests share, sourced after `here` (this
# directory) is set: root, ENGINE, PYTHON_IMAGE, fail, and the helpers
# below. A script names its own IMAGE, DOMAIN, NAME and state.
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
fail=0

# check DESCRIPTION COMMAND...: "ok" or "FAIL" with DESCRIPTION, a FAIL
# setting fail. With CHECK_MEASURE=1 nothing is checked ("--").
check() {
    if [ "${CHECK_MEASURE:-0}" = 1 ]; then echo "--    $1"; return; fi
    if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}

# has LINE...: $out holds each LINE, whole.
has() {
    local l
    for l; do grep -qxF "$l" <<<"$out" || return 1; done
}

# on_exit CLEANUP [nohup]: CLEANUP at the exit. A run killed (a timeout, a
# closed terminal) runs no EXIT trap of its own: it leaves through exit so
# it does, and the containers go. nohup: a hangup is left alone.
on_exit() {
    trap "$1" EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    [ "${2:-}" = nohup ] || trap 'exit 129' HUP
}

# wait_for SECONDS COMMAND...: until COMMAND holds, once a second.
wait_for() {
    local n=$1; shift
    for _ in $(seq "$n"); do "$@" && return 0; sleep 1; done
    return 1
}

# xmpp_client [--name CONTAINER] NETWORK ARGS...: tests/xmpp-client.py in
# PYTHON_IMAGE on NETWORK (container:X or a network's name); with
# CLIENT_NAMES=1 XMPP_NAMES (default old) is passed in.
xmpp_client() {
    local run=()
    if [ "$1" = --name ]; then run=(--name "$2"); shift 2; fi
    [ "${CLIENT_NAMES:-0}" = 1 ] && run+=(-e "XMPP_NAMES=${XMPP_NAMES:-old}")
    local net=$1; shift
    "$ENGINE" run --rm ${run[@]+"${run[@]}"} --network "$net" -v "$here/xmpp-client.py:/c.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /c.py "$@"
}

# client ARGS...: the client in the server's network namespace.
client() {
    xmpp_client "container:$NAME" "$@"
}

# ctl COMMAND...: ejabberdctl in the server's container.
ctl() {
    "$ENGINE" exec "$NAME" ejabberdctl "$@"
}

# make_env SETTING...: make env for DOMAIN at IP, the proof of work at its
# least and no registration timeout, SETTING... after (quiet).
make_env() {
    make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP POW_DIFFICULTY=1 \
        REGISTRATION_TIMEOUT=infinity "$@" >/dev/null
}

# certs: state/DOMAIN/certs/server.pem, made self-signed when there is none.
certs() {
    if [ ! -f "$state/certs/server.pem" ]; then
        make -C "$root" --no-print-directory certs-selfsigned DOMAIN=$DOMAIN >/dev/null
    fi
}

# server_up: until NAME's ejabberdctl answers (a minute); else its log's
# end, and the run ends.
server_up() {
    wait_for 60 ctl status >/dev/null 2>&1 || ctl status >/dev/null 2>&1 \
        || { echo "the server did not start"; "$ENGINE" logs "$NAME" | tail -20; exit 1; }
}

# start_server [RUN-OPTION...]: IMAGE as NAME with the environment make env
# wrote and the certificates, then server_up.
start_server() {
    "$ENGINE" run -d --name "$NAME" --env-file "$state/settings.env" --env-file "$state/secrets.env" \
        -v "$state/certs:/opt/ejabberd/conf/certs:ro,z" "$@" "$IMAGE" >/dev/null
    server_up
}

# compose_up: a compose deployment (the script's compose, its ctl the
# ejabberd service's) up, until ejabberdctl answers (a minute); else
# ejabberd's log's end, and the run ends.
compose_up() {
    compose up -d >/dev/null 2>&1
    wait_for 60 ctl status >/dev/null 2>&1 || ctl status >/dev/null 2>&1 \
        || { echo "the server did not start"; compose logs --tail 20 ejabberd; exit 1; }
}
