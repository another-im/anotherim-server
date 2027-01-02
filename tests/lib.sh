# tests/lib.sh: what the live tests share, sourced after `here` (this
# directory) is set: root, ENGINE, PYTHON_IMAGE, fail, and the helpers
# below. A script names its own IMAGE, DOMAIN, NAME and state.
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
fail=0
# a new deployment has the parts a test asks for alone; what it has by itself is tests/offered.sh's and setup.sh's
export NEW_PARTS=${NEW_PARTS-}
# the tests know the servers that are not offered yet too (the file scripts/offered); what is refused is tests/offered.sh's
export SERVERS=${SERVERS-ejabberd openfire prosody}
# the log driver of a rig's server whose log is read: under load the host's journal, Podman's own choice, drops lines
export RIG_LOG=$(case $ENGINE in *podman) echo k8s-file ;; *) echo local ;; esac)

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

# as_root COMMAND...: COMMAND as the one who owns what the containers make:
# their files on this disk, their processes. With rootless Podman the user's
# own namespace; with Docker the host's root, by sudo when this is not root.
as_root() {
    if [ "${ENGINE##*/}" = podman ]; then "$ENGINE" unshare "$@"
    elif [ "$(command id -u)" = 0 ]; then "$@"    # (a script may have an id of its own)
    else sudo -n "$@"; fi
}

# project NAME: the script's compose project, exported for compose and make:
# COMPOSE_PROJECT_NAME where it is set, else NAME, with LANE behind it where
# that is set (LANE=two: NAME-two), so that two runs stand beside each other,
# each in a tree of its own.
project() {
    export COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME:-$1${LANE:+-$LANE}}
}

# project_free [NAME]: ends the script when the project (NAME) has containers
# or volumes already, another run's or one left behind: `up` would take that
# run's containers over and `down -v` take them away. Before on_exit, whose
# cleanup is a `down -v`.
project_free() {
    local name=${1:-$COMPOSE_PROJECT_NAME} label found
    label=label=com.docker.compose.project=$name
    found=$("$ENGINE" ps -a --filter "$label" --format '{{.Names}}'; "$ENGINE" volume ls --filter "$label" --format '{{.Name}}')
    [ -n "$found" ] || return 0
    { echo "$(basename "$0"): the compose project $name is there already: $(xargs <<<"$found")"
        echo "Another run of this test: LANE=<a word> gives this one a name of its own (in a tree of its own)."
        echo "One left behind: $ENGINE rm -f its containers, $ENGINE volume rm its volumes, then again."; } >&2
    exit 2
}

# invite_line DOMAIN: what invite.sh prints for it is one line, a link and
# nothing before or behind it (a tab there and an app refuses the link);
# the link's token is in $token.
invite_line() {
    local l; l=$(ENGINE=$ENGINE COMPOSE=${COMPOSE:-} "$root/scripts/invite.sh" "$1"; echo .) || return 1
    [[ $l =~ ^xmpp:([^[:space:]]+)\?register\;preauth=([A-Za-z0-9_-]+)$'\n'\.$ ]] && [ "${BASH_REMATCH[1]}" = "$1" ] || return 1
    token=${BASH_REMATCH[2]}
}

# links CONTAINER: how many parts are connected to the server in it, the
# open connections on its component ports (5347, 5348, 5350-5354), in hex
# as the kernel writes them.
links() {
    "$ENGINE" exec "$1" cat /proc/net/tcp /proc/net/tcp6 2>/dev/null |
        awk '$4 == "01" {n = split($2, a, ":"); if (a[n] ~ /^14E[346789A]$/) k++} END {print k + 0}'
}

# wait_for SECONDS COMMAND...: until COMMAND holds, once a second.
wait_for() {
    local n=$1; shift
    for _ in $(seq "$n"); do "$@" && return 0; sleep 1; done
    return 1
}

# log_look [COMMAND...]: the errors in Prosody's log so far are remembered,
# for log_clean; before its container is made anew. Prosody logs an error
# in a hook or a timer and goes on, so no check sees it but this. COMMAND
# prints the log, else `compose logs`. Nothing with another SERVER.
# LOG_EXPECTED, an array: texts of errors the script itself brings about.
LOG_EXPECTED=() log_lines=0 log_errors=
log_look() {
    [ "${SERVER:-prosody}" = prosody ] || return 0
    [ $# -gt 0 ] || set -- compose logs prosody
    local l found; l=$("$@" 2>&1 || true)
    log_lines=$((log_lines + $(grep -cE $'[ \t]info\t' <<<"$l" || true)))
    found=$(grep -E $'[ \t]error\t' <<<"$l" || true)
    [ ${#LOG_EXPECTED[@]} = 0 ] || found=$(grep -vF "$(printf '%s\n' "${LOG_EXPECTED[@]}")" <<<"$found" || true)
    log_errors=$(printf '%s\n' "$log_errors" "$found" | grep . | sort -u || true)
}

# log_clean [COMMAND...]: at a script's end, no such error in any of them.
log_clean() {
    [ "${SERVER:-prosody}" = prosody ] || return 0
    log_look "$@"
    check "no error in Prosody's log ($log_lines lines of it read)" eval '[ -z "$log_errors" ] && [ "$log_lines" -gt 0 ]'
    head -8 <<<"$log_errors" | grep . | cut -c1-400 | sed 's/^/      /' || true
}

# xmpp_client [--name CONTAINER] NETWORK ARGS...: tests/xmpp-client.py in
# PYTHON_IMAGE on NETWORK (container:X or a network's name).
xmpp_client() {
    local run=()
    if [ "$1" = --name ]; then run=(--name "$2"); shift 2; fi
    local net=$1; shift
    "$ENGINE" run --rm ${run[@]+"${run[@]}"} --network "$net" -e "PATIENCE=${PATIENCE:-}" -v "$here/xmpp-client.py:/c.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /c.py "$@"
}

# client ARGS...: the client in the server's network namespace.
client() {
    xmpp_client "container:$NAME" "$@"
}

# web_tokens PATH JID PASSWORD: signing in by a device's token (FAST,
# XEP-0484) in a browser: over the WebSocket PATH on 5443, whose stream has
# no channel binding, and nowhere without TLS (Openfire's 5445, on the host's
# loopback for the uploads, takes a password there and no token). Prosody sees
# the TLS under the WebSocket itself and offers the bound ones too, which no
# browser can take: with BOUND=1 that is no fault. The script's `client`.
web_tokens() {
    local p
    out=$(client offer "wss:$1@localhost" 5443 "${2#*@}" 2>&1 || true)
    sed 's/^/      /' <<<"$out"
    check "the WebSocket offers SASL2 and the tokens, those without channel binding$([ "${BOUND:-0}" = 1 ] || echo " alone, and nothing with it")" \
        eval 'grep "^sasl2: .*SCRAM-SHA-256\( \|$\)" <<<"$out" >/dev/null && grep "^fast: .*HT-SHA-256-NONE" <<<"$out" >/dev/null && { [ "${BOUND:-0}" = 1 ] || ! grep -E -- "-PLUS|-(EXPR|ENDP|UNIQ)" <<<"$out" >/dev/null; }'
    out=$(client webtoken localhost 5223 "wss:$1@localhost" 5443 "$2" "$3" 2>&1 || true)
    sed 's/^/      /' <<<"$out"
    check "a token made there signs in there and over TLS, and one made over TLS there" \
        has "made on the web, used there: accepted" "made on the web, used over TLS: accepted" "made over TLS, used on the web: accepted"
    check "not from another device, and not one bound to its TLS connection" \
        eval '[ "$(grep -cE "^(by another device|a bound one on the web|a bound one on the web as if unbound): refused" <<<"$out")" = 3 ]'
    for p in 5443 5445; do
        out=$(client offer "ws:$1@localhost" "$p" "${2#*@}" 2>&1 || true)
        if [ "$p:${SERVER:-}" = 5445:openfire ]; then
            check "$p without TLS: no SASL2 and no token" eval 'grep "^sasl2: none" <<<"$out" >/dev/null && ! grep -E "HT-|ANONYMOUS" <<<"$out" >/dev/null'
            continue
        fi
        check "$p without TLS: no way to sign in ($(tail -1 <<<"$out"))" \
            eval '! grep -E "SCRAM|PLAIN|HT-|ANONYMOUS" <<<"$out" >/dev/null && grep -E "EOFError|WebSocket refused|^sasl2: none|ConnectionResetError" <<<"$out" >/dev/null'
    done
}

# ctl COMMAND...: ejabberdctl in the server's container.
ctl() {
    "$ENGINE" exec "$NAME" ejabberdctl "$@"
}

# make_env SETTING...: make env for DOMAIN at IP, the proof of work at its
# least and no registration timeout, SETTING... after (quiet).
make_env() {
    make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP REGISTRATION_VIA=invite,captcha CAPTCHA_DIFFICULTY=1 \
        REGISTRATION_INTERVAL=infinity "$@" >/dev/null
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

# empty_dir DIR: what is in DIR (a store on the memory disk, /dev/shm/...) gone, DIR itself kept.
empty_dir() {
    case $1 in /dev/shm/?*/?*) ;; *) echo "empty_dir: '$1' is not under /dev/shm"; return 1 ;; esac
    as_root find "$1" -mindepth 1 -delete
}

# POSTGRES_IMAGE: the bundled PostgreSQL's (the Makefile's)
POSTGRES_IMAGE=${POSTGRES_IMAGE:-$(sed -n 's/^POSTGRES_IMAGE ?= //p' "$root/Makefile")}

# start_postgres: NAME-pg, the PostgreSQL make env's postgres.env describes,
# its data in a tmpfs (gone with it), ejabberd/sql/ applied as the bundled
# one's first start does; it holds the network namespace NAME joins, so
# NAME can be killed and started again (guests.sh). A cleanup removes it
# after NAME (and after every container in NAME's namespace).
start_postgres() {
    "$ENGINE" rm -fv "$NAME-pg" >/dev/null 2>&1 || true
    # (the parts here share this network, where the server's name is the loopback)
    "$ENGINE" run -d --name "$NAME-pg" --add-host "${SERVER:-ejabberd}:127.0.0.1" --env-file "$state/postgres.env" --cpus 2 --memory 1g \
        --tmpfs /var/lib/postgresql/data --shm-size 256m \
        -v "$root/ejabberd/sql:/anotherim-sql:ro,z" \
        -v "$root/ejabberd/sql/init.sh:/docker-entrypoint-initdb.d/anotherim.sh:ro,z" \
        "$POSTGRES_IMAGE" postgres -c max_connections=200 >/dev/null
}

# sql QUERY: QUERY's rows from NAME-pg, unaligned, | between columns.
sql() {
    "$ENGINE" exec "$NAME-pg" sh -c 'psql -qAt -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "$1"' sh "$1"
}

# start_server [RUN-OPTION...]: start_postgres, then IMAGE as NAME in its
# network namespace with the environment make env wrote (PostgreSQL on the
# loopback) and the certificates, then server_up.
start_server() {
    start_postgres
    "$ENGINE" run -d --log-driver "$RIG_LOG" --name "$NAME" --network "container:$NAME-pg" \
        --env-file "$state/settings.env" --env-file "$state/secrets.env" -e EJABBERD_MACRO_SQL_HOST=127.0.0.1 \
        -v "$state/certs:/opt/ejabberd/conf/certs:ro,z" "$@" "$IMAGE" >/dev/null
    server_up
}

# pep_nodes OUT GATEWAY: the answers of xmpp-client.py's pepnodes for telegram
# or delta: each has its nodes of pubsub, and nothing else of it; telegram
# alone sends messages as the user, and reads and raises its bookmarks' options.
pep_nodes() {
    local line label own='openpgp key|openpgp list'
    [ "$2" = delta ] || own='message|bookmarks options|bookmarks options raised'
    while IFS= read -r line; do
        label=${line%: *}
        case $line in
            *": result" | *": yes" | "its own get of "*": answered, "*) ;;
            "bookmarks items before: allowed"*) ;;
            "bookmarks publish with options: allowed" | "bookmarks items: allowed" | "bookmarks one item: allowed" | "bookmarks retract: allowed") ;;
            *": allowed") [[ $label =~ ^($own)$ ]] || { echo "      not to be allowed: $line"; return 1; } ;;
            *": refused") ! [[ $label =~ ^($own|bookmarks items before|bookmarks publish with options|bookmarks items|bookmarks one item|bookmarks retract)$ ]] ||
                { echo "      not to be refused: $line"; return 1; } ;;
            *) echo "      $line"; return 1 ;;
        esac
    done <<<"$1"
    [ "$(wc -l <<<"$1")" = 44 ] || { echo "      $(wc -l <<<"$1") answers, not 44"; return 1; }
}

# compose_up: a compose deployment (the script's compose, its ctl the
# ejabberd service's) up, until ejabberdctl answers (a minute); else
# ejabberd's log's end, and the run ends.
compose_up() {
    compose up -d >/dev/null 2>&1
    wait_for 60 ctl status >/dev/null 2>&1 || ctl status >/dev/null 2>&1 \
        || { echo "the server did not start"; compose logs --tail 20 ejabberd; exit 1; }
}

# x ARGS...: tests/xmpp-client.py on the network $net of a compose project,
# in one container that stays (clients_up) and takes its commands as files
# under $work/q: a container for each costs seconds on a busy machine
x() {
    local id; id=$(mktemp -u "$work/q/XXXXXXXX")
    printf '%s\0' "$@" >"$id.tmp"; mv "$id.tmp" "$id.args"
    until [ -e "$id.out" ] || [ -e "$id.rc" ]; do sleep 0.1; done
    tail -n +1 -f "$id.out" & local t=$!
    until [ -e "$id.rc" ]; do sleep 0.1; done
    sleep 0.3; kill "$t" 2>/dev/null || true; wait "$t" 2>/dev/null || true
    return "$(cat "$id.rc")"
}
clients_up() {
    mkdir -p "$work/q"
    "$ENGINE" run -d --name "${CLIENT:-$COMPOSE_PROJECT_NAME-client}" --network "$net" --init --cpus 0.5 --memory 512m \
        -v "$here/xmpp-client.py:/c.py:ro,z" -v "$work/q:/q:z" "$PYTHON_IMAGE" python3 -c '
import glob, os, subprocess, threading, time
def run(b):
    args = open(b + ".mine").read().split("\0")[:-1]
    with open(b + ".out", "w") as o:
        rc = subprocess.call(["python3", "-u", "/c.py"] + args, stdout=o, stderr=subprocess.STDOUT)
    open(b + ".end", "w").write(str(rc)); os.rename(b + ".end", b + ".rc")
while True:
    for f in glob.glob("/q/*.args"):
        os.rename(f, f[:-5] + ".mine")
        threading.Thread(target=run, args=(f[:-5],), daemon=True).start()
    time.sleep(0.05)' >/dev/null
}

# conf_without MODULE...: this tree's ejabberd.yml without these modules
# (what an operator who wants them off mounts; make env has no switch).
conf_without() {
    awk -v off=" $* " '/^  [^ ]/ {drop = 0} /^  mod_[a-z0-9_]*:/ {m = $1; sub(/:.*/, "", m); drop = index(off, " " m " ") > 0} !drop' \
        "$root/ejabberd/ejabberd.yml"
}

# hooks_whole COMMAND...: COMMAND runs what follows it in ejabberd's container
# (compose exec -T ejabberd). ejabberd logs a hook that crashed and goes on
# without it, so what it did is missing and nothing else says so (mod_apush,
# 2026-12-25: a sleeping phone was not pushed). Read from ejabberd's own file,
# the rotated ones too: journald drops a container's lines under load. At the
# end of a script, before its containers go; a log not read is a failure.
hooks_whole() {
    local log crashed
    log=$("$@" sh -c 'cd /opt/ejabberd/logs && for f in ejabberd.log*; do case $f in *.gz) gzip -dc "$f" ;; *) cat "$f" ;; esac; done |
        grep -aE "Hook (subscriber )?[a-z0-9_]+ crashed when running" | grep -aoE "Hook .*" | cut -c1-160 | sort | uniq -c
        grep -acE "\[info\]" ejabberd.log | sed "s/^/lines /"' 2>/dev/null) || log=
    crashed=$(grep -v '^lines ' <<<"$log" || true)
    [ -z "$crashed" ] || sed 's/^/      /' <<<"$crashed"
    check "no hook crashed, by the server's own log" eval '[ -z "$crashed" ] && grep -q "^lines [1-9]" <<<"$log"'
}
