# tests/cluster-rig.sh: the three nodes of tests/compose.cluster-test.yaml
# as tests/cluster-loss.sh, cluster-parts.sh and cluster-roll.sh use them;
# sourced after lib.sh, with DOMAIN set. rig_env, rig_up, and the helpers.
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
IP=192.0.2.11
state=$root/state/$DOMAIN
export IMAGE APUSHD_IMAGE POSTGRES_IMAGE STATE=$state ROOT=$root
export COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME:-anotherim-$(basename "$0" .sh)-$$}
export COMPOSE_FILE=$here/compose.cluster-test.yaml
# the parts of tests/compose.cluster-parts.yaml, when their images are given
parts=; [ -z "${MUX_IMAGE:-}" ] || parts=mux
[ -z "${TACKYGRAM_IMAGE:-}" ] || parts=${parts:+$parts,}tackygram
[ -z "${DELTAGRAM_IMAGE:-}" ] || parts=${parts:+$parts,}mail
[ -z "$parts" ] || export COMPOSE_PROFILES=$parts COMPOSE_FILE=$COMPOSE_FILE:$here/compose.cluster-parts.yaml
net=${COMPOSE_PROJECT_NAME}_default
mux=conference.$DOMAIN    # with MUX_IMAGE: WITH_MUX=yes
work=$(mktemp -d)
bg_pids=()
compose() { $COMPOSE "$@"; }
# the engine asked directly, by the container's name: compose costs seconds a call on a busy machine
box() { echo "$COMPOSE_PROJECT_NAME-ejabberd$1-1"; }
on() { local n=$1; shift; "$ENGINE" exec "$(box "$n")" ejabberdctl "$@"; }   # ejabberdctl on node N
rig_cleanup() {
    for p in "${bg_pids[@]}"; do kill "$p" 2>/dev/null || true; done
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: COMPOSE_PROJECT_NAME=$COMPOSE_PROJECT_NAME COMPOSE_FILE=$COMPOSE_FILE $COMPOSE down -v"; return; fi
    "$ENGINE" ps -aq --filter "network=$net" | xargs -r "$ENGINE" rm -fv >/dev/null 2>&1 || true
    compose down -v >/dev/null 2>&1 || true
    rm -rf "$work" "$state" 2>/dev/null || as_root rm -rf "$work" "$state"
}
# erl_eval N: the Erlang expression on stdin evaluated in node N
erl_eval() {
    "$ENGINE" exec -i "$(box "$1")" sh -c '. /opt/ejabberd/conf/ejabberdctl.cfg
        $(ls -d /opt/ejabberd-*/erts-*/bin)/erl_call -address "127.0.0.1:$ERL_DIST_PORT" \
            -c "$(cat ~/.erlang.cookie)" -e'
}
lists() { [ "$(on "$1" list_cluster 2>/dev/null | grep -c '^ejabberd@ejabberd[123]$')" = "$2" ]; }  # node N lists COUNT nodes
three() { lists "$1" 3; }
all_three() { three 1 && three 2 && three 3; }
started() { wait_for 180 on "$1" started >/dev/null 2>&1; }
stop_node() { compose stop -t 60 "ejabberd$1" >/dev/null 2>&1; }
# vanish_node N: node N off the network and still running, as a host without power or link is to the others: nothing is closed
vanish_node() { "$ENGINE" network disconnect "$net" "$(box "$1")"; }
kill_node() { "$ENGINE" kill -s KILL "$(box "$1")" >/dev/null; }
# start_node N: node N and its apushd (which lives in its namespace) again
start_node() {
    # (its apushd first: the engine removes no container whose namespace another lives in)
    "$ENGINE" rm -fv "$COMPOSE_PROJECT_NAME-apushd$1-1" >/dev/null 2>&1 || true
    compose up -d --no-deps "ejabberd$1" >"$work/up.log" 2>&1 || { echo "ejabberd$1 did not come up"; tail -5 "$work/up.log"; exit 1; }
    started "$1" || { echo "ejabberd$1 did not start"; compose logs --tail 30 "ejabberd$1"; exit 1; }
    compose up -d --no-deps --force-recreate "apushd$1" >/dev/null 2>&1 || true
}
# new_node N: node N's containers and its database volume gone, and made anew
new_node() {
    "$ENGINE" rm -fv "$COMPOSE_PROJECT_NAME-apushd$1-1" >/dev/null 2>&1 || true
    "$ENGINE" rm -fv "$(box "$1")" >/dev/null
    local d; d=$(printenv "STORE_DB$1" || true)
    if [ -n "$d" ]; then empty_dir "$d"; else "$ENGINE" volume rm "${COMPOSE_PROJECT_NAME}_db$1" >/dev/null; fi
    start_node "$1"
}
# accounts USER...: each on the domain, its password secret-USER, at once
accounts() {
    local l; l=$(printf '<<"%s">>,' "$@")
    echo "[ejabberd_auth:try_register(U, <<\"$DOMAIN\">>, <<\"secret-\", U/binary>>) || U <- [${l%,}]], ok." | erl_eval "${ON:-1}"
}
# room_on NAME [N]: the number of the node the room NAME of the server's own runs on, asked at node N
room_on() {
    echo "case mod_muc:find_online_room(<<\"$1\">>, <<\"conference.$DOMAIN\">>) of {ok, P} -> node(P); E -> E end." | erl_eval "${2:-1}" |
        sed -n "s/^{ok, *'\{0,1\}ejabberd@ejabberd\([123]\)'\{0,1\}}\$/\1/p"
}
# rig_env SETTING...: make env, the certificate, apushd's demo module (it logs each push)
rig_env() {
    make_env IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" ${MUX_IMAGE:+WITH_MUX=yes ENABLE_GUESTS=1 MUX_IMAGE="$MUX_IMAGE"} \
        ${TACKYGRAM_IMAGE:+WITH_TELEGRAM=1 TELEGRAM_API_ID=1 TELEGRAM_API_HASH=x TACKYGRAM_IMAGE="$TACKYGRAM_IMAGE"} \
        ${DELTAGRAM_IMAGE:+WITH_MAIL=1 MAIL_ADMIN=ann ENABLE_MAIL_FOR_STRANGERS=1 DELTAGRAM_IMAGE="$DELTAGRAM_IMAGE" MAILHOST_IMAGE="${MAILHOST_IMAGE:?}"} "$@" 2>"$work/env.log" ||
        { cat "$work/env.log"; exit 1; }
    certs
    if [ -n "${DELTAGRAM_IMAGE:-}" ]; then     # one certificate for both: the mail server trusts it as its own authority
        mkdir -p "$state/mail-tls"; sed -n '/BEGIN CERT/,/END CERT/p' "$state"/certs/*.pem > "$state/mail-tls/fullchain.pem"
        sed -n '/BEGIN.*KEY/,/END.*KEY/p' "$state"/certs/*.pem > "$state/mail-tls/privkey.pem"
    fi
    python3 - "$state/apushd/settings.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["pushModules"]["demo"] = {"type": "demo"}
json.dump(s, open(sys.argv[1], "w"), indent=2)
PY
}
rig_up() {
    compose up -d >"$work/up.log" 2>&1 || { echo "the rig did not come up"; tail -20 "$work/up.log"; exit 1; }
    for n in 1 2 3; do
        started $n || { echo "ejabberd$n did not start"; compose logs --tail 30 ejabberd$n; exit 1; }
    done
    wait_for 120 all_three || true
    check "the three nodes list each other" all_three
    clients_up
}

# part_on NAME [N]: the nodes the component NAME is connected to, as node N sees it
part_on() {
    echo "lists:usort([node(element(4, R)) || R <- mnesia:dirty_read(route, <<\"$1\">>), is_pid(element(4, R))])." | erl_eval "${2:-1}" |
        grep -o 'ejabberd@ejabberd[123]' | sed 's/.*ejabberd//' | tr '\n' ' ' | sed 's/ $//' || true
}
own() { sed -n "s/^EJABBERD_MACRO_$1={[^:]*: {password: \([A-Za-z0-9]*\)}.*/\1/p" "$state/secrets.env"; }
sql() { compose exec -T postgres sh -c 'psql -qAt -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "$1"' sh "$1"; }

# --- the people of tests/cluster-loss.py
people_log=$work/people.log
# sum KIND COLUMN: over the phases but `vanish`, a host gone without a word,
# whose losses are ejabberd's design (docs/cluster.md): its row says them
sum() {
    awk -v kind="$1" -v col="$2" '$1 == "phase" { for (i = 1; i <= NF; i++) if ($i == col) c = i }
        c && $2 == kind && $1 != "vanish" && $1 != "total" && NF >= 14 { n += $c } END { print n + 0 }' "$people_log"
}
# people_start: the accounts, the rooms, and everybody in them (MUX_IMAGE: MUX's)
people_start() {
    accounts w1 w2 w3 r1 r2 r3 $(for p in 1 2 3 4 5 6 7 8 9; do for w in 1 2 3; do echo "o${p}w$w"; done; done) >/dev/null
    local rooms
    if [ -z "${MUX_IMAGE:-}" ]; then
        x mucroom ejabberd1 5223 "w1@$DOMAIN" secret-w1 "loss@conference.$DOMAIN" w1 >/dev/null
        rooms=muc=loss@conference.$DOMAIN kinds=muc
    else
        # (asked of the cluster: MUX's log also tells of a connection to a node that was then started anew, to join the others)
        wait_for 60 eval '[ -n "$(part_on "$mux")" ]' || true
        local made; made=$(x muxroom ejabberd1 5223 "w1@$DOMAIN" secret-w1 "$mux" loss 2>&1 | tail -1 || true)
        check "MUX $MUX_IMAGE makes the room ($made)" grep -q "^created " <<<"$made"
        rooms=mux=loss@$mux kinds=mux
    fi
    names=
    mkfifo "$work/in"
    "$ENGINE" run --rm -i --network "$net" --cpus 0.5 -v "$here/xmpp-client.py:/c.py:ro,z" -v "$here/cluster-loss.py:/loss.py:ro,z" \
        "$PYTHON_IMAGE" python3 /loss.py 5223 "$DOMAIN" ejabberd1,ejabberd2,ejabberd3 "${RATE:-5}" "$rooms" tok- \
        <"$work/in" >"$people_log" 2>&1 & people=$!; bg_pids+=("$people")
    exec 3>"$work/in"
    wait_for 60 grep -q ready "$people_log" || { echo "the people did not start"; cat "$people_log"; exit 1; }
}
# phase NAME: what is written from now on is NAME's
phase() {
    names="$names $1"
    echo "phase $1" >&3
    wait_for 90 grep -q "== phase $1\$" "$people_log" || { echo "the people do not answer"; tail "$people_log"; exit 1; }
    echo "      $(grep "== phase $1\$" "$people_log")"
}
everybody_home() { echo home >&3; }
# pushlog APUSHD...: keep the pushes they logged, before their containers go
pushlog() { compose logs --no-log-prefix "$@" 2>&1 | grep 'msg=pushed ' >>"$work/pushes" || true; }
# people_end: the account of every message, and the checks on it
people_end() {
    local p n got w fp k name kind
    echo end >&3; exec 3>&-
    wait "$people" || true
    sed 's/^/      /' "$people_log"
    pushlog apushd1 apushd2 apushd3
    p=0
    for name in $names; do
        p=$((p + 1)) n=0 got=0
        for w in 1 2 3; do
            fp=$(printf %s "tok-o${p}w$w" | sha256sum | cut -c1-8)
            k=$(sort -u "$work/pushes" | grep -c "token=\"\{0,1\}#$fp\"\{0,1\} kind=message" || true)
            n=$((n + k)); [ "$k" = 0 ] || got=$((got + 1))
        done
        check "phase $name: the offline contacts' phones rung ($n pushes, $got of 3 phones)" [ "$got" = 3 ]
    done
    for kind in direct offline $kinds; do
        case $kind in
            # one on its way to a room at the moment its node is killed is gone, and seen by the writer's client
            muc|mux) echo "      $kind: acknowledged and gone at the first try: $(sum $kind LOST) of $(sum $kind sent)" ;;
            *) check "$kind: nothing acknowledged is lost ($(sum $kind LOST) of $(sum $kind sent))" [ "$(sum $kind LOST)" = 0 ] ;;
        esac
        check "$kind: with what got no answer or did not come back sent again, everything arrives ($(sum $kind never) do not; $(sum $kind double) twice)" [ "$(sum $kind never)" = 0 ]
    done
    check "the people ran to the end, no fault of theirs" eval 'grep -qx done "$people_log" && grep -q "^unsent at the end: 0; faults of the test: 0" "$people_log"'
}
