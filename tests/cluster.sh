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
#    written through ejabberd1, paged through ejabberd2. A password changed
#    on ejabberd1 ends the devices on the other two, a held one too.
#    The quota measured on the three at once: one word to the person.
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
#    trailing one at the push window's end (5 s here); a push the grace
#    period held, for a chat then read on the laptop's node, never goes;
#    a call retracted through another node than its proposal's, one
#    callend; a subscription request pushed once, asked again through
#    another node not, answered on a third and asked again pushed again;
#    a chat's count across three nodes 1, 2, 3, read on another, 1; the
#    collapse tag's secret the same on every node.
# 6. an account whose decisions are made on ejabberd2 (mod_apush's
#    owner): the count kept there alone; ejabberd2 stopped, a push still
#    goes, once, decided on another node; back, once again, decided there;
#    the three pushes carry one collapse tag. A room running on ejabberd1
#    makes that account's sealed wake: decided on ejabberd2, which does not
#    ask the room for its salt while the room waits for it.
# 7. a captcha_protected room's challenge, its web page through another
#    node than the one keeping it, its answer (the counter the page's
#    script finds) through the third, and the join done;
#    mod_register_web's form through one node, sent through another.
# 8. a component (a stub on the MUX port, which the rig's nodes listen on
#    at 0.0.0.0 as ENABLE_CLUSTER=1 has them) answers users on every node; its
#    node stopped, it connects to another and answers again; meanwhile a
#    push for a registration made through the stopped node still arrives,
#    once (the other nodes' apushd carry it).
# 9. ejabberd2 stopped (gracefully, then killed): its sessions leave the
#    cluster's session table, a message sent meanwhile reaches its user
#    through another node, and ejabberd2 started again is in the cluster
#    by itself and serves.
# 10. the load smoke on a three-node rig of its own (tests/load.sh NODES=3,
#    CLIENTS 3000, a minute of messages): numbers per node; LOAD=0 skips it.
# Some fifteen minutes. Exit status 0 when every check holds; KEEP=1 leaves the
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
work=$(mktemp -d)       # lib.sh's x: the client on the rig's network (a node is ejabberdN)
pw() { echo "secret-${1%@*}"; }
bg_pids=()

cleanup() {
    for p in "${bg_pids[@]}"; do kill "$p" 2>/dev/null || true; done
    "$ENGINE" ps -aq --filter "network=$net" | xargs -r "$ENGINE" rm -fv >/dev/null 2>&1 || true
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
# made one node at a time, 12-sql-schema-lock.patch): each time every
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

clients_up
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

on 1 register zoe "$DOMAIN" secret-zoe >/dev/null
out=$(x pwends ejabberd1,ejabberd2,ejabberd3 5223 "zoe@$DOMAIN" secret-zoe new-zoe "push.$DOMAIN" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "a password changed on ejabberd1 ends the device on ejabberd2 within a second, and the held session on ejabberd3" \
    has "the change: result" "the tablet: stream error reset, within a second" "the phone's held session: gone" "the laptop: online"

# the word on a space for messages that fills, whichever node looks
for u in uma vic; do on 1 register "$u" "$DOMAIN" "secret-$u" >/dev/null; done
on 1 account_quota_set uma "$DOMAIN" messages 1M no >/dev/null
x mamfill ejabberd1 5223 "vic@$DOMAIN" secret-vic "uma@$DOMAIN" 9 95000 >/dev/null 2>&1 || true
full() { [ "$(on 1 account_quota_usage uma "$DOMAIN" | awk '$1 == "mam" {print $2}')" -gt 855000 ]; }
wait_for 60 full || true
x recv ejabberd2 5223 "uma@$DOMAIN" secret-uma 2 >/dev/null 2>&1 || true     # (one that waits is counted beside the archive)
looks=()
for _ in 1 2 3; do for n in 1 2 3; do on $n account_quota_cleanup >/dev/null & looks+=($!); done; done
wait "${looks[@]}" || true
out=$(x recv ejabberd2 5223 "uma@$DOMAIN" secret-uma 3 2>&1 | cut -c1-200 | grep "^archived $DOMAIN " || true)
echo "$out" | sed 's/^/      /'
check "three nodes measure at once: uma is told once that 80 per cent of her space is used" \
    eval '[ "$(grep -c "^archived $DOMAIN 8[0-9] % of your space" <<<"$out")" = 1 ] && [ "$(wc -l <<<"$out")" = 1 ]'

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
        sed -n 's/.*msg="demo push envelope" \(token=[^ ]* \)\{0,1\}apushEncrypted="\{0,1\}\([A-Za-z0-9+/=]*\)"\{0,1\}$/\2/p'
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
# there, one push (counting two) when it leaves (a minute, for a machine
# whose engine takes its time)
check "pc's phone registers through ejabberd3" register pc 3
holdlog=$(mktemp)
x hold ejabberd1 5223 "pc@$DOMAIN" secret-pc 60 "<message to='bob@$DOMAIN' type='chat' id='h1'><body>on the laptop</body></message>" \
    >"$holdlog" 2>&1 & bg_pids+=($!)
wait_for 20 grep -qxF ready "$holdlog" || true
sleep 1
before=$(envelopes | wc -l)
x send ejabberd2 5223 "bob@$DOMAIN" secret-bob "pc@$DOMAIN" "one" "two" >/dev/null
sleep 4
check "pc's laptop on ejabberd1 active: no push for bob's messages through ejabberd2 ($(count $before))" [ "$(count $before)" = 0 ]
wait_for 80 grep -qxF closed "$holdlog" || true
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

# a deferred push for a chat read on another node: pg's laptop on
# ejabberd1 writes bob (its grace period); bob through ejabberd2 writes
# pg, which the grace period holds; the laptop reads bob's chat (a
# <displayed/> marker) and leaves: nothing is pushed then (read since).
# bob's next message: one push, counting one.
on 1 register pg "$DOMAIN" "$(pw pg)" >/dev/null
check "pg's phone registers through ejabberd3" register pg 3
holdlog=$(mktemp)
x hold ejabberd1 5223 "pg@$DOMAIN" secret-pg 24 "<message to='bob@$DOMAIN' type='chat' id='g1'><body>on the laptop</body></message>" \
    +16 "<message to='bob@$DOMAIN' type='chat' id='g2'><displayed xmlns='urn:xmpp:chat-markers:0' id='x'/></message>" \
    >"$holdlog" 2>&1 & bg_pids+=($!)
wait_for 20 grep -qxF ready "$holdlog" || true
before=$(envelopes | wc -l)
x send ejabberd2 5223 "bob@$DOMAIN" secret-bob "pg@$DOMAIN" "held one" >/dev/null
wait_for 20 grep -qxF sent "$holdlog" || true
check "pg's laptop on ejabberd1 reads bob's chat after bob's message came ($(count $before) pushes meanwhile)" \
    eval 'grep -qxF sent "$holdlog" && [ "$(count $before)" = 0 ]'
wait_for 20 grep -qxF closed "$holdlog" || true
sleep 10
check "the laptop gone: no push for the message read there ($(count $before))" [ "$(count $before)" = 0 ]
rm -f "$holdlog"
x send ejabberd2 5223 "bob@$DOMAIN" secret-bob "pg@$DOMAIN" "a new one" >/dev/null
more "$before" 15; sleep 2
check "bob's next message: one push ($(count $before))" [ "$(count $before)" = 1 ]
check "counting one" grep -q '"count":1' <<<"$(summaries $before)"

# a call retracted on another node than it was proposed through
before=$(envelopes | wc -l)
call=call2-$$
x raw ejabberd2 5223 "bob@$DOMAIN" secret-bob "<message to='pe@$DOMAIN' type='chat' id='c3'><propose xmlns='urn:xmpp:jingle-message:0' id='$call'><description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/></propose><store xmlns='urn:xmpp:hints'/></message>" >/dev/null
more "$before"
check "bob calls pe again through ejabberd2: one push ($(count $before))" [ "$(count $before)" = 1 ]
x raw ejabberd1 5223 "bob@$DOMAIN" secret-bob "<message to='pe@$DOMAIN' type='chat' id='c4'><retract xmlns='urn:xmpp:jingle-message:0' id='$call'/></message>" >/dev/null
more $((before + 1))
sleep 3
check "bob retracts through ejabberd1: one more push ($(($(count $before) - 1)))" [ "$(count $before)" = 2 ]
check "of kind callend, retracted" has_all "$(summaries $((before + 1)))" '"kind":"callend"' '"reason":"retracted"'

# a subscription request answered on another node: pushed once (asked
# again through another node: not again), answered on a third, asked
# again: pushed again
on 1 register pi "$DOMAIN" "$(pw pi)" >/dev/null
check "pi's phone registers through ejabberd1" register pi 1
before=$(envelopes | wc -l)
x subscribe ejabberd2 5223 "carol@$DOMAIN" secret-carol "pi@$DOMAIN" subscribe Carol - >/dev/null
more "$before"; sleep 2
check "carol asks pi for her presence through ejabberd2: one push ($(count $before))" [ "$(count $before)" = 1 ]
check "of kind subscribe, carol's" has_all "$(summaries $before)" '"kind":"subscribe"' "\"chat\":\"carol@$DOMAIN\""
x subscribe ejabberd3 5223 "carol@$DOMAIN" secret-carol "pi@$DOMAIN" subscribe - - >/dev/null
sleep 4
check "asked again through ejabberd3: no push ($(($(count $before) - 1)))" [ "$(count $before)" = 1 ]
x subscribe ejabberd1 5223 "pi@$DOMAIN" secret-pi "carol@$DOMAIN" unsubscribed - - >/dev/null
sleep 1
x subscribe ejabberd3 5223 "carol@$DOMAIN" secret-carol "pi@$DOMAIN" subscribe - - >/dev/null
more $((before + 1)); sleep 2
check "pi's laptop on ejabberd1 says no, carol asks again through ejabberd3: one push ($(($(count $before) - 1)))" \
    [ "$(count $before)" = 2 ]

# a chat's count across nodes: bob through ejabberd1, 2, 1 (the window
# out between), counting 1, 2, 3; ph reads the chat on ejabberd3; the
# next counts 1
on 1 register ph "$DOMAIN" "$(pw ph)" >/dev/null
check "ph's phone registers through ejabberd2" register ph 2
counts=
for n in 1 2 1; do
    before=$(envelopes | wc -l)
    x send ejabberd$n 5223 "bob@$DOMAIN" secret-bob "ph@$DOMAIN" "through $n" >/dev/null
    more "$before"
    counts="$counts $(summaries $before | sed -n 's/.*"count":\([0-9]*\).*/\1/p' | tr '\n' ,)"
    sleep $((window + 1))
done
check "bob's messages through ejabberd1, 2, 1: one push each, counting 1, 2, 3 (${counts# })" [ "$counts" = " 1, 2, 3," ]
x raw ejabberd3 5223 "ph@$DOMAIN" secret-ph "<message to='bob@$DOMAIN' type='chat' id='r1'><displayed xmlns='urn:xmpp:chat-markers:0' id='x'/></message>" >/dev/null
sleep 2
before=$(envelopes | wc -l)
x send ejabberd2 5223 "bob@$DOMAIN" secret-bob "ph@$DOMAIN" "after the read" >/dev/null
more "$before" 15; sleep 2
check "read on ejabberd3, the next message through ejabberd2: one push ($(count $before)), counting one" \
    eval '[ "$(count $before)" = 1 ] && grep -q "\"count\":1" <<<"$(summaries $before)"'

# the collapse tag's secret: the same on every node (the cookie's), by its hash
secrets=$(for n in 1 2 3; do echo 'erlang:phash2(persistent_term:get({mod_apush, collapse_secret}, none)).' |
    erl_eval $n; echo; done | sort -u)
unset_one=$(echo 'erlang:phash2(none).' | erl_eval 1)
check "the collapse tag's secret is the same on the three nodes ($secrets)" \
    eval '[ "$(wc -l <<<"$secrets")" = 1 ] && grep -qx "{ok, *[0-9]*}" <<<"$secrets" && [ "$secrets" != "$unset_one" ]'

echo "6. an account's node down (mod_apush decides on one node per account)"
# the first of po1..po40 whose node (mod_apush's owner/2: the highest
# hash of the account and a running node) is ejabberd2
po=$(echo 'Ns = ejabberd_cluster:get_nodes(),
    Owner = fun(A) -> element(2, lists:max([{erlang:phash2({A, N}), N} || N <- Ns])) end,
    binary_to_list(hd([U || I <- lists:seq(1, 40), U <- [<<"po", (integer_to_binary(I))/binary>>],
                            Owner(<<U/binary, "@'"$DOMAIN"'">>) == '"'ejabberd@ejabberd2'"'])).' | erl_eval 1 |
    sed -n 's/^{ok, *"\(po[0-9]*\)"}$/\1/p')
check "an account of ejabberd2's: ${po:-none}" [ -n "$po" ]
po=${po:-po1}
on 1 register "$po" "$DOMAIN" "$(pw $po)" >/dev/null
check "$po's phone registers through ejabberd1" register "$po" 1
# held_on N: node N keeps a count of bob's chat for po
held_on() { grep -q '^{ok, *{ok' <<<"$(echo "ets_cache:lookup(apush_counts, {<<\"$po@$DOMAIN\">>, <<\"bob@$DOMAIN\">>})." | erl_eval "$1")"; }
fp=$(printf %s "tok-$po" | sha256sum | cut -c1-8)
tags() {        # the collapse tags of po's message pushes, as apushd logged them, in time's order
    compose logs --no-log-prefix apushd1 apushd2 apushd3 2>&1 | { grep "msg=pushed .*token=\"\{0,1\}#$fp\"\{0,1\} kind=message" || true; } |
        sort | sed -n 's/.* collapse=\([A-Za-z0-9_-]*\).*/\1/p'
}
before=$(envelopes | wc -l)
x send ejabberd3 5223 "bob@$DOMAIN" secret-bob "$po@$DOMAIN" "before" >/dev/null
more "$before"; sleep 2
check "bob through ejabberd3: one push ($(count $before))" [ "$(count $before)" = 1 ]
check "the chat's count is kept on ejabberd2 alone" eval 'held_on 2 && ! held_on 1 && ! held_on 3'
stop_node 2
sleep $((window + 1))
before=$(envelopes | wc -l)
x send ejabberd3 5223 "bob@$DOMAIN" secret-bob "$po@$DOMAIN" "while it is down" >/dev/null
more "$before" 15; sleep 3
check "ejabberd2 stopped: bob through ejabberd3, one push ($(count $before))" [ "$(count $before)" = 1 ]
check "the count kept on another node now" eval 'held_on 1 || held_on 3'
start_node 2
wait_for 60 three 2 || true
check "ejabberd2 back in the cluster" three 2
sleep $((window + 1))
before=$(envelopes | wc -l)
x send ejabberd1 5223 "bob@$DOMAIN" secret-bob "$po@$DOMAIN" "it is back" >/dev/null
more "$before" 15; sleep 3
check "ejabberd2 back: bob through ejabberd1, one push ($(count $before))" [ "$(count $before)" = 1 ]
check "the count on ejabberd2 again" held_on 2
t=$(tags)
check "the three pushes, decided on two nodes, carry one collapse tag ($(tr '\n' ' ' <<<"$t"))" \
    eval '[ "$(wc -l <<<"$t")" = 3 ] && [ "$(sort -u <<<"$t" | wc -l)" = 1 ] && [ -n "$(head -1 <<<"$t")" ]'

# ejabberd2 in the cluster and not ready yet, as while it starts: held there,
# without its roster module. What it would decide, and what it is only told
# (a subscription request), is done on the node that asks.
roster2() { echo "gen_mod:$1(<<\"$DOMAIN\">>, mod_roster)." | erl_eval 2 >/dev/null; }
warned() { compose logs --no-log-prefix ejabberd1 2>&1 | grep -c "cannot be asked" || true; }
sleep $((window + 1))
roster2 stop_module_keep_config
lines=$(compose logs --no-log-prefix ejabberd1 2>&1 | wc -l); asked=$(warned)
before=$(envelopes | wc -l)
x send ejabberd1 5223 "bob@$DOMAIN" secret-bob "$po@$DOMAIN" "it is starting" >/dev/null
more "$before" 15; sleep 3
check "ejabberd2 not ready: bob through ejabberd1, one push ($(count $before))" [ "$(count $before)" = 1 ]
before=$(envelopes | wc -l)
x subscribe ejabberd1 5223 "carol@$DOMAIN" secret-carol "$po@$DOMAIN" subscribe Carol - >/dev/null
more "$before" 15; sleep 2
check "carol asks for $po's presence: one push ($(count $before))" [ "$(count $before)" = 1 ]
check "of kind subscribe" has_all "$(summaries $before)" '"kind":"subscribe"'
n=$(warned); lines=$(($(compose logs --no-log-prefix ejabberd1 2>&1 | wc -l) - lines))
check "ejabberd1's log says once that it cannot be asked ($((n - asked))), in few lines ($lines)" \
    [ "$((n - asked))" = 1 -a "$lines" -lt 40 ]
roster2 start_module

# a room on ejabberd1, the account subscribed to it (MUC/Sub) and gone: the
# push is made in the room's process, which waits for ejabberd2's decision,
# and ejabberd2 needs the room's salt (whose message it is)
sroom=sealed@conference.$DOMAIN
silent() { echo "persistent_term:get({mod_apush, silent, 'ejabberd@ejabberd2'}, never)." | erl_eval 1; }
x room ejabberd1 5223 "bob@$DOMAIN" secret-bob "$sroom" bob >/dev/null 2>&1 || true
out=$(x room ejabberd1 5223 "$po@$DOMAIN" "$(pw $po)" "$sroom" Po 2>&1 || true)
check "$po is subscribed to a room" has subscribed
check "$po's phone asks for sealed wakes" register "$po" 1 apushSealed=1 "apushMentionsOnly=$sroom Po"
where=$(echo "{ok, P} = mod_muc:find_online_room(<<\"sealed\">>, <<\"conference.$DOMAIN\">>), node(P)." | erl_eval 2)
check "the room runs on ejabberd1 ($where)" grep -q ejabberd1 <<<"$where"
echo 'ets_cache:clear(apush_rooms).' | erl_eval 2 >/dev/null
before=$(envelopes | wc -l); asked=$(silent)
x roomraw ejabberd1 5223 "bob@$DOMAIN" secret-bob "$sroom" bob "<message to='$sroom' type='groupchat' id='c-sealed'><body>[encrypted]</body><encrypted xmlns='urn:xmpp:omemo:2'><header sid='1'/><payload>eA==</payload></encrypted><mention xmlns='https://ns.another.im/hints/0' any='1'/></message>" >/dev/null
more "$before" 15; sleep 3
check "a signed line there: one push ($(count $before))" [ "$(count $before)" = 1 ]
check "of kind sealed, the line's" has_all "$(summaries $before)" '"kind":"sealed"' '"id":"c-sealed"'
n=$(silent)
check "ejabberd2 was not taken for silent ($n)" [ "$n" = "$asked" ]
# a bookmark ejabberd2 remembers, set anew and then taken away through ejabberd1
key="{<<\"$po@$DOMAIN\">>, <<\"$sroom\">>}"
knows() { grep -q '^{ok, *true}$' <<<"$(echo "ets:member(apush_bookmarks, $key)." | erl_eval 2)"; }
remember() { echo "ets_cache:lookup(apush_bookmarks, $key, fun() -> {ok, {name, <<\"Old\">>}} end)." | erl_eval 2 >/dev/null; }
pep() { x raw ejabberd1 5223 "$po@$DOMAIN" "$(pw $po)" "<iq type='set' id='bm'><pubsub xmlns='http://jabber.org/protocol/pubsub'>$1</pubsub></iq>" >/dev/null; }
remember
check "ejabberd2 remembers $po's bookmark of the room" knows
pep "<publish node='urn:xmpp:bookmarks:1'><item id='$sroom'><conference xmlns='urn:xmpp:bookmarks:1' name='New'/></item></publish>"
wait_for 10 eval '! knows' || true
check "renamed through ejabberd1: ejabberd2 forgets it" eval '! knows'
remember; knows || check "ejabberd2 remembers it again" false
pep "<retract node='urn:xmpp:bookmarks:1' notify='true'><item id='$sroom'/></retract>"
wait_for 10 eval '! knows' || true
check "taken away through ejabberd1: ejabberd2 forgets it" eval '! knows'

echo "7. web captchas across nodes"
# a captcha_protected room's challenge, its page through another node
# than the one keeping it and its answer (the counter the page's script
# finds) through the third; mod_register_web's form through one node,
# sent through another
on 1 register ca1 "$DOMAIN" "$(pw ca1)" >/dev/null
on 1 register ca2 "$DOMAIN" "$(pw ca2)" >/dev/null
weblog=$(mktemp); fifo=$(mktemp -u); mkfifo "$fifo"
"$ENGINE" run --rm -i --network "$net" -v "$here/xmpp-client.py:/c.py:ro,Z" "$PYTHON_IMAGE" python3 /c.py \
    xwebroom ejabberd1 5223 "ca1@$DOMAIN" secret-ca1 "ca2@$DOMAIN" secret-ca2 "web@conference.$DOMAIN" \
    <"$fifo" >"$weblog" 2>&1 & webpid=$!; bg_pids+=($webpid)
exec 3>"$fifo"
wait_for 30 grep -q '^challenge: ' "$weblog" || true
cid=$(sed -n 's/^challenge: \([A-Za-z0-9]*\)$/\1/p' "$weblog")
keeper=
for n in 1 2 3; do
    [ -n "$cid" ] && grep -q '^{ok, *true}$' <<<"$(echo "ets:member(captcha, <<\"$cid\">>)." | erl_eval $n)" && keeper=$n
done
check "ca2's join challenged, the challenge kept on ejabberd${keeper:-?}" [ -n "$keeper" ]
read -r pn an <<<"$(printf '%s\n' 1 2 3 | grep -vx "${keeper:-1}" | tr '\n' ' ')"
echo "https://ejabberd$pn:5443 https://ejabberd$an:5443" >&3; exec 3>&-
wait "$webpid" || true
out=$(cat "$weblog"); echo "$out" | sed 's/^/      /'
check "its page through ejabberd$pn: 200, the proof of work in it" has "page through https://ejabberd$pn:5443: 200 pow=yes"
check "its answer through ejabberd$an taken" grep -q "^answer through https://ejabberd$an:5443: 200 .*valid" <<<"$out"
check "and ca2 is in the room" has "joined: yes"
rm -f "$weblog" "$fifo"
for n in 1 2 3; do
    compose exec -T ejabberd$n sh -c "sed -i 's|^      /captcha: ejabberd_captcha\$|&\n      /register: mod_register_web|' conf/ejabberd.yml &&
        ejabberdctl reload_config" >/dev/null
done
# the reload starts the listener anew
for n in 1 2 3; do wait_for 20 compose exec -T ejabberd$n curl -skfo /dev/null https://localhost:5443/register/ || true; done
out=$(x xwebreg https://ejabberd1:5443 https://ejabberd2:5443 "$DOMAIN" webreg1 secret-webreg1 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "mod_register_web's form through ejabberd1, its proof of work in it" has "form through https://ejabberd1:5443: 200 pow=yes"
check "sent through ejabberd2: registered" grep -q "^register through https://ejabberd2:5443: 200 .*successfully registered" <<<"$out"
check "the account is there (seen from ejabberd3)" on 3 check_account webreg1 "$DOMAIN"

echo "8. a component, and a push, with a node stopped"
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

echo "9. a node stopped and killed"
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

for n in 1 2 3; do hooks_whole compose exec -T "ejabberd$n"; done

if [ "${LOAD:-1}" = 1 ]; then
    echo "10. the load smoke on three nodes (a rig of its own)"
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
