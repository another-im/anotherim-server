#!/usr/bin/env bash
# A cluster on one host (tests/compose.cluster-test.yaml): three ejabberd
# nodes on the bundled PostgreSQL, the second and third joining the first
# by their SEED, an apushd in each node's namespace; the clients on the
# rig's network, each pinned to a node. Nothing published on the host.
#
#   tests/cluster.sh [IMAGE]     `make test-cluster`; IMAGE defaults to the Makefile's
#   RACE=15 tests/cluster.sh     fifteen fresh bring-ups of the rig only (below)
#
# Checked:
# 1. every node lists the three; an account registered through ejabberd1
#    logs in on ejabberd2 (and gets a FAST token there, which logs in) and
#    on ejabberd3.
# 2. ann on ejabberd1 and bob on ejabberd2 write each other; ann's second
#    device on ejabberd3 gets the carbon and bob's message; ann's archive,
#    written through ejabberd1, paged through ejabberd2.
# 3. a room made through ejabberd1, occupants on ejabberd2 and ejabberd3
#    see each other's presence and messages; the node the room runs on
#    stopped, the room's archive through another and the room back there
#    (persistent: started again from the database), a message across.
# 4. an upload slot asked through ejabberd1, the file PUT on ejabberd2's
#    upload listener and read through ejabberd3's (the shared docroot).
# 5. pushes (apushd's demo module logs the sealed envelopes, read with the
#    device's key), a registration and a sender on different nodes: one
#    push; the grace period of a laptop on another node holds the phone's
#    push and its leaving releases it; a read push for a chat read on
#    another node; a call answered on another node ends with one callend;
#    three messages through three nodes at once are one push and one
#    trailing one at the push window's end (5 s here).
# 6. a component (a stub on the MUX port, which the rig's nodes listen on
#    at 0.0.0.0 as MODE=cluster has them) answers users on every node; its
#    node stopped, it connects to another and answers again; meanwhile a
#    push for a registration made through the stopped node still arrives,
#    once (the other nodes' apushd carry it).
# 7. ejabberd2 stopped (gracefully, then killed): its sessions leave the
#    cluster's session table, a message sent meanwhile reaches its user
#    through another node, and ejabberd2 started again is in the cluster
#    by itself and serves.
# 8. the load smoke on a three-node rig of its own (tests/load.sh NODES=3,
#    CLIENTS 3000, a minute of messages): numbers per node; LOAD=0 skips it.
# Some ten minutes. Exit status 0 when every check holds; KEEP=1 leaves the
# rig running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
DOMAIN=cluster.test
IP=192.0.2.11
state=$root/state/$DOMAIN
export IMAGE APUSHD_IMAGE POSTGRES_IMAGE STATE=$state ROOT=$root
export COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME:-anotherim-cluster-test-$$} COMPOSE_FILE=$here/compose.cluster-test.yaml
net=${COMPOSE_PROJECT_NAME}_default
compose() { $COMPOSE "$@"; }
# on N COMMAND...: ejabberdctl on node N; node N's container
on() { local n=$1; shift; compose exec -T "ejabberd$n" ejabberdctl "$@"; }
box() { compose ps -q "ejabberd$1"; }
# x ARGS...: tests/xmpp-client.py on the rig's network (a node is ejabberdN)
x() { xmpp_client "$net" "$@"; }
pw() { echo "secret-${1%@*}"; }
bg_pids=()

cleanup() {
    for p in "${bg_pids[@]}"; do kill "$p" 2>/dev/null || true; done
    "$ENGINE" ps -aq --filter "network=$net" | xargs -r "$ENGINE" rm -f >/dev/null 2>&1 || true
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: COMPOSE_PROJECT_NAME=$COMPOSE_PROJECT_NAME COMPOSE_FILE=$COMPOSE_FILE $COMPOSE down -v"
    else compose down -v >/dev/null 2>&1 || true; fi
}
on_exit cleanup
trap 'echo "stopped by a failing command at line $LINENO"' ERR

# erl_eval N: the Erlang expression on stdin evaluated in node N (erl_call
# by the distribution's port, the node's cookie)
erl_eval() {
    compose exec -T "ejabberd$1" sh -c '. /opt/ejabberd/conf/ejabberdctl.cfg
        $(ls -d /opt/ejabberd-*/erts-*/bin)/erl_call -address "127.0.0.1:$ERL_DIST_PORT" \
            -c "$(cat ~/.erlang.cookie)" -e'
}
three() { [ "$(on "$1" list_cluster 2>/dev/null | grep -c '^ejabberd@ejabberd[123]$')" = 3 ]; }
started() { wait_for 120 on "$1" started >/dev/null 2>&1; }
stop_node() { compose stop -t 30 "ejabberd$1" >/dev/null 2>&1; }
# start_node N: node N and its apushd (which lives in its namespace) again
start_node() {
    compose start "ejabberd$1" >/dev/null 2>&1
    started "$1" || { echo "ejabberd$1 did not start again"; compose logs --tail 30 "ejabberd$1"; exit 1; }
    compose restart "apushd$1" >/dev/null 2>&1 || true
}
# session_on N USER: USER has a session in the cluster's table, seen from node N
session_on() { grep -q "^$2@$DOMAIN/" <<<"$(on "$1" connected_users 2>/dev/null)"; }

make_env IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" 2>/dev/null
certs
# apushd's demo module beside the deployment's own: it logs the envelope
python3 - "$state/apushd/settings.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["pushModules"]["demo"] = {"type": "demo"}
json.dump(s, open(sys.argv[1], "w"), indent=2)
PY
# RACE=N: only N fresh bring-ups of the rig instead, each a project of its
# own on an empty database, the three nodes started at once (their tables
# made one node at a time, ejabberd-sql-schema-lock.patch): each time every
# node runs and lists the three and no log has "already exists"; torn down.
all_three() { three 1 && three 2 && three 3; }
if [ "${RACE:-0}" -gt 0 ]; then
    base=$COMPOSE_PROJECT_NAME
    for i in $(seq "$RACE"); do
        export COMPOSE_PROJECT_NAME=$base-race$i; net=${COMPOSE_PROJECT_NAME}_default
        compose up -d >/dev/null 2>&1 || true
        for n in 1 2 3; do started $n || true; done
        wait_for 120 all_three || true
        logs=$(compose logs ejabberd1 ejabberd2 ejabberd3 2>&1 || true)
        check "bring-up $i: the three nodes run, each lists the three" all_three
        check "bring-up $i: no table made twice" eval '! grep -q "already exists" <<<"$logs"'
        cleanup
    done
    [ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
    exit "$fail"
fi
compose up -d >/dev/null 2>&1 || { echo "the rig did not come up"; compose logs --tail 20; exit 1; }
for n in 1 2 3; do
    started $n || { echo "ejabberd$n did not start"; compose logs --tail 30 ejabberd$n; exit 1; }
done
wait_for 120 three 1 || true

echo "1. the cluster"
for n in 1 2 3; do
    wait_for 30 three $n || true
    check "ejabberd$n lists the three nodes ($(on $n list_cluster 2>/dev/null | tr '\n' ' '))" three $n
done
for u in ann bob carol dave fay gus henry ivy pa pc pd pe pf; do on 1 register "$u" "$DOMAIN" "$(pw $u)" >/dev/null; done
out=$(xmpp_client "container:$(box 2)" login localhost 5223 "ann@$DOMAIN" secret-ann new-secret-ann 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "ann, registered through ejabberd1, logs in on ejabberd2 and gets a FAST token there" \
    eval 'has "token: given" && has "token login: bound"'
out=$(x recv ejabberd3 5223 "fay@$DOMAIN" secret-fay 1 2>&1 || true)
check "fay, registered through ejabberd1, logs in on ejabberd3" has done

echo "2. chat across nodes"
out=$(x xchat 5223 "ann@$DOMAIN" new-secret-ann "bob@$DOMAIN" secret-bob ejabberd1 ejabberd2 ejabberd3 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "bob on ejabberd2 gets ann's message from ejabberd1" has "bob (ejabberd2) got alice's (ejabberd1) message: yes"
check "ann's device on ejabberd3 gets its carbon" has "alice's device on ejabberd3 got its carbon: yes"
check "ann on ejabberd1 gets bob's answer" has "alice (ejabberd1) got bob's message: yes"
check "and her device on ejabberd3 too" has "alice (ejabberd3) got bob's message: yes"
check "ann's archive, written through ejabberd1, paged through ejabberd2 (a result a page)" \
    grep -qE "^alice's archive with bob through ejabberd2: a2b b2a in [2-9] pages$" <<<"$out"

echo "3. a room across nodes"
room=room1@conference.$DOMAIN
out=$(x xmuc 5223 "$room" "carol@$DOMAIN" secret-carol ejabberd1 "bob@$DOMAIN" secret-bob ejabberd2 \
    "dave@$DOMAIN" secret-dave ejabberd3 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "an occupant on ejabberd2 sees one on ejabberd3 come" has "two (ejabberd2) sees three's (ejabberd3) presence: yes"
check "the owner on ejabberd1 too" has "owner (ejabberd1) sees three's presence: yes"
check "a message from ejabberd2 reaches ejabberd3" has "three gets two's message: yes"
check "and ejabberd1" has "owner gets two's message: yes"
check "and one from ejabberd3 ejabberd2" has "two gets three's message: yes"
tag=$(sed -n 's/^tag //p' <<<"$out")
host=$(echo "{ok, P} = mod_muc:find_online_room(<<\"room1\">>, <<\"conference.$DOMAIN\">>), node(P)." | erl_eval 2 |
    sed -n "s/^{ok, *'\{0,1\}ejabberd@ejabberd\([123]\)'\{0,1\}}\$/\1/p")
check "the room runs on one node (ejabberd${host:-?})" [ -n "$host" ]
if [ -n "$host" ] && [ -n "$tag" ]; then
    read -r o1 o2 <<<"$(printf '%s\n' 1 2 3 | grep -vx "$host" | tr '\n' ' ')"
    stop_node "$host"
    out=$(x mucafter 5223 "$room" "$tag" "bob@$DOMAIN" secret-bob ejabberd$o1 "dave@$DOMAIN" secret-dave ejabberd$o2 2>&1 || true)
    echo "$out" | sed 's/^/      /'
    check "ejabberd$host stopped: the room's archive through ejabberd$o1" has "the room's archive through ejabberd$o1: m2 m3"
    check "the room back on another node, a message across" has "three (ejabberd$o2) gets two's (ejabberd$o1) message: yes"
    start_node "$host"
    wait_for 60 three "$host" || true
    check "ejabberd$host back in the cluster" three "$host"
fi

echo "4. an upload across nodes"
out=$(x upload ejabberd1 5223 "fay@$DOMAIN" secret-fay "upload.$DOMAIN" http://ejabberd2:5445 http://ejabberd3:5445 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "a slot of ejabberd1's PUT on ejabberd2" has "put: 201"
check "read through ejabberd3" has "get through http://ejabberd3:5445: 200 same"

echo "5. pushes across nodes"
connected() { grep -q 'msg=connected' <<<"$(compose logs "apushd$1" 2>&1)"; }
for n in 1 2 3; do
    wait_for 60 connected $n || true
    check "apushd$n connected to ejabberd$n" connected $n
    connected $n || compose logs --tail 5 "apushd$n" 2>&1 | sed 's/^/      /'
done
window=5
for n in 1 2 3; do
    compose exec -T ejabberd$n sh -c "sed -i 's/^    push_window: 20\$/    push_window: $window/' conf/ejabberd.yml &&
        ejabberdctl reload_config" >/dev/null
done
# Erlang in ejabberd3's container: the device's key, and opening an envelope
erl() {
    compose exec -T ejabberd3 sh -c 'cd /opt/ejabberd-[0-9]*/bin && e=$(find .. -path "*/bin/erl" -type f | head -1) &&
        b=$(find ../releases -name start_clean.boot | head -1) &&
        "$e" -boot "${b%.boot}" -boot_var RELEASE_LIB ../lib -noshell -pa ../lib/*/ebin -eval "$0"' "$1"
}
read -r pub priv < <(erl '{P, S} = crypto:generate_key(ecdh, x25519),
    io:format("~s ~s~n", [base64:encode(P), base64:encode(S)]), halt().')
envelopes() {   # every envelope the three apushds' demo module logged, one per line, in time's order
    compose logs --no-log-prefix apushd1 apushd2 apushd3 2>&1 | { grep '^time=.*msg="demo push envelope"' || true; } | sort |
        sed -n 's/.*msg="demo push envelope" apushEncrypted="\{0,1\}\([A-Za-z0-9+/=]*\)"\{0,1\}$/\1/p'
}
opened() {      # opened ENVELOPE: the summary in it
    erl "<<1, Eph:32/binary, N:12/binary, T:16/binary, C/binary>> = base64:decode(<<\"$1\">>),
    Sec = crypto:compute_key(ecdh, Eph, base64:decode(<<\"$priv\">>), x25519),
    Prk = crypto:mac(hmac, sha256, <<0:256>>, Sec),
    <<K:32/binary, _/binary>> = crypto:mac(hmac, sha256, Prk, <<\"apush-v2\", 1>>),
    io:format(\"~s~n\", [crypto:crypto_one_time_aead(aes_256_gcm, K, N, C, <<\"apush-v2\">>, T, false)]),
    halt()." 2>/dev/null || true
}
summaries() {   # summaries N: the summaries of the envelopes after the first N
    envelopes | tail -n +$(($1 + 1)) | while read -r e; do opened "$e"; done
}
has_all() { local t=$1 p; shift; for p; do grep -qF "$p" <<<"$t" || { echo "      the summary: $t"; return 1; }; done; }
count() { echo $(($(envelopes | wc -l) - $1)); }
more() { wait_for "${2:-10}" eval "[ \$(count $1) -gt 0 ]" || true; }   # more N [SECONDS]: until past N envelopes
# register U N FIELD...: U's phone registers through ejabberdN and is gone
register() {
    local u=$1 n=$2; shift 2
    local r
    r=$(x push ejabberd$n 5223 "$u@$DOMAIN" "$(pw $u)" "bob@$DOMAIN" Bob "push.$DOMAIN" "tok-$u" \
        pushModule=demo "apushEncryptionPublicKey=$pub" "$@" 2>&1 || true)
    grep -qxF enabled <<<"$r" || { echo "$r" | sed 's/^/      /'; return 1; }
}

check "pa's phone registers through ejabberd1" register pa 1
before=$(envelopes | wc -l)
x send ejabberd2 5223 "bob@$DOMAIN" secret-bob "pa@$DOMAIN" "hello pa" >/dev/null
more "$before"; sleep 3
check "bob's message through ejabberd2: one push ($(count $before))" [ "$(count $before)" = 1 ]
check "of kind message, bob's chat" has_all "$(summaries $before)" '"kind":"message"' "\"chat\":\"bob@$DOMAIN\""

# grace across nodes: pc's laptop on ejabberd1 writes bob (its grace
# period); bob through ejabberd2 writes pc twice: held while the laptop is
# there, one push (counting two) when it leaves
check "pc's phone registers through ejabberd3" register pc 3
holdlog=$(mktemp)
x hold ejabberd1 5223 "pc@$DOMAIN" secret-pc 15 "<message to='bob@$DOMAIN' type='chat' id='h1'><body>on the laptop</body></message>" \
    >"$holdlog" 2>&1 & bg_pids+=($!)
wait_for 20 grep -qxF ready "$holdlog" || true
sleep 1
before=$(envelopes | wc -l)
x send ejabberd2 5223 "bob@$DOMAIN" secret-bob "pc@$DOMAIN" "one" "two" >/dev/null
sleep 4
check "pc's laptop on ejabberd1 active: no push for bob's messages through ejabberd2 ($(count $before))" [ "$(count $before)" = 0 ]
wait_for 20 grep -qxF closed "$holdlog" || true
left=$(date +%s)
more "$before" 15
took=$(( $(date +%s) - left ))
check "the laptop gone: one push within seconds ($(count $before) after $took s)" \
    eval '[ "$(count $before)" = 1 ] && [ "$took" -le 15 ]'
check "counting two" grep -q '"count":2' <<<"$(summaries $before)"
rm -f "$holdlog"

# a read push across nodes
check "pd's phone registers through ejabberd1 asking for read pushes" register pd 1 apushRead=1
before=$(envelopes | wc -l)
x send ejabberd2 5223 "bob@$DOMAIN" secret-bob "pd@$DOMAIN" "are you there?" >/dev/null
more "$before"
check "bob's message: one push ($(count $before))" [ "$(count $before)" = 1 ]
x send ejabberd3 5223 "pd@$DOMAIN" secret-pd "bob@$DOMAIN" "yes, on the laptop" >/dev/null
more $((before + 1))
sleep 2
check "pd answers from ejabberd3: one more push ($(($(count $before) - 1)))" [ "$(count $before)" = 2 ]
check "of kind read, bob's chat" has_all "$(summaries $((before + 1)))" '"kind":"read"' "\"chat\":\"bob@$DOMAIN\""

# a call answered on another node
check "pe's phone registers through ejabberd1, calls too" register pe 1 apushCalls=also
before=$(envelopes | wc -l)
call=call-$$
x raw ejabberd2 5223 "bob@$DOMAIN" secret-bob "<message to='pe@$DOMAIN' type='chat' id='c1'><propose xmlns='urn:xmpp:jingle-message:0' id='$call'><description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/></propose><store xmlns='urn:xmpp:hints'/></message>" >/dev/null
more "$before"
check "bob calls through ejabberd2: one push ($(count $before))" [ "$(count $before)" = 1 ]
check "of kind call" grep -q '"kind":"call"' <<<"$(summaries $before)"
x raw ejabberd3 5223 "pe@$DOMAIN" secret-pe "<message to='bob@$DOMAIN' type='chat' id='c2'><proceed xmlns='urn:xmpp:jingle-message:0' id='$call'/></message>" >/dev/null
more $((before + 1))
sleep 3
check "pe answers on ejabberd3: one more push ($(($(count $before) - 1)))" [ "$(count $before)" = 2 ]
check "of kind callend, answered elsewhere" has_all "$(summaries $((before + 1)))" '"kind":"callend"' '"reason":"elsewhere"'

# the push window across nodes
check "pf's phone registers through ejabberd2" register pf 2
before=$(envelopes | wc -l)
burst=()
for n in 1 2 3; do x send ejabberd$n 5223 "bob@$DOMAIN" secret-bob "pf@$DOMAIN" "burst $n" >/dev/null & burst+=($!); done
wait "${burst[@]}" || true
sleep 1
first=$(count $before)
sleep $((window + 4))
check "three messages through three nodes at once: one push at once ($first), one at the window's end ($(($(count $before) - first)))" \
    eval '[ "$first" = 1 ] && [ "$(count $before)" = 2 ]'

echo "6. a component, and a push, with a node stopped"
own() { sed -n "s/^EJABBERD_MACRO_$1={[^:]*: {password: \([A-Za-z0-9]*\)}.*/\1/p" "$state/secrets.env"; }
complog=$(mktemp)
x stubcomp ejabberd1,ejabberd2,ejabberd3 5348 "mux.$DOMAIN" "$(own MUX_COMPONENT)" 180 >"$complog" 2>&1 & bg_pids+=($!)
wait_for 20 grep -qx 'connected ejabberd1' "$complog" || true
check "a stub component connects to ejabberd1 as mux.$DOMAIN" grep -qx 'connected ejabberd1' "$complog"
for n in 1 2 3; do
    out=$(x info ejabberd$n 5223 "fay@$DOMAIN" secret-fay "mux.$DOMAIN" 2>&1 || true)
    check "a user on ejabberd$n reaches it ($out)" has "info: result ejabberd1"
done
stop_node 1
wait_for 30 grep -qx 'connected ejabberd[23]' "$complog" || true
to=$(sed -n 's/^connected \(ejabberd[23]\)$/\1/p' "$complog" | tail -1)
check "ejabberd1 stopped: the component connects to another node (${to:-none})" [ -n "$to" ]
for n in 2 3; do
    out=$(x info ejabberd$n 5223 "fay@$DOMAIN" secret-fay "mux.$DOMAIN" 2>&1 || true)
    check "a user on ejabberd$n reaches it there ($out)" has "info: result ${to:-?}"
done
sleep $((window + 1))
before=$(envelopes | wc -l)
x send ejabberd3 5223 "bob@$DOMAIN" secret-bob "pa@$DOMAIN" "hello again pa" >/dev/null
more "$before"; sleep 3
check "pa's registration, made through the stopped ejabberd1: bob's message through ejabberd3, one push ($(count $before))" \
    [ "$(count $before)" = 1 ]
start_node 1
wait_for 60 three 1 || true
check "ejabberd1 back in the cluster" three 1
rm -f "$complog"

echo "7. a node stopped and killed"
for mode in stop kill; do
    u=$([ $mode = stop ] && echo gus || echo ivy)
    holdlog=$(mktemp)
    x hold ejabberd2 5223 "$u@$DOMAIN" "$(pw $u)" 120 >"$holdlog" 2>&1 & bg_pids+=($!)
    wait_for 20 grep -qxF ready "$holdlog" || true
    check "$u on ejabberd2 is in the session table seen from ejabberd1" session_on 1 "$u"
    if [ $mode = stop ]; then stop_node 2; else "$ENGINE" kill -s KILL "$(box 2)" >/dev/null; fi
    gone() { ! session_on 1 "$u" && ! session_on 3 "$u"; }
    wait_for 30 gone || true
    check "ejabberd2 ${mode/stop/stopp}ed: $u's session leaves the table on ejabberd1 and ejabberd3" gone
    x send ejabberd1 5223 "henry@$DOMAIN" secret-henry "$u@$DOMAIN" "while you were away ($mode)" >/dev/null
    out=$(x recv ejabberd3 5223 "$u@$DOMAIN" "$(pw $u)" 2 2>&1 || true)
    check "$u back through ejabberd3 gets what was sent meanwhile" grep -q "henry@$DOMAIN.* while you were away ($mode)" <<<"$out"
    start_node 2
    wait_for 60 three 2 || true
    check "ejabberd2 started again is in the cluster by itself" three 2
    out=$(x recv ejabberd2 5223 "fay@$DOMAIN" secret-fay 1 2>&1 || true)
    check "and serves (fay logs in there)" has done
    rm -f "$holdlog"
done

if [ "${LOAD:-1}" = 1 ]; then
    echo "8. the load smoke on three nodes (a rig of its own)"
    cleanup
    trap - EXIT
    rc=0
    out=$(NODES=3 CLIENTS=${CLIENTS:-3000} DURATION=${DURATION:-60} COMPOSE_PROJECT_NAME= COMPOSE_FILE= \
        "$here/load.sh" "$IMAGE" 2>&1) || rc=$?
    echo "$out" | sed 's/^/      /'
    check "the load smoke ran on the three nodes" [ "$rc" = 0 ]
fi

[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
