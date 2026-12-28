#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# PostgreSQL away under a running ejabberd or Prosody: what a person who signs
# in then is told (ejabberd/patches/ejabberd/23-auth-db-failure.patch, 24 and
# ejabberd/patches/xmpp/01; prosody/modules/mod_sql_away).
#
#   tests/db-away.sh [ejabberd|prosody] [IMAGE]
#
# With PostgreSQL stopped, and again with PostgreSQL there and silent (its
# container paused): a right password, over SASL and SASL2, and a device's
# token end in temporary-auth-failure, never in not-authorized. ejabberd
# holds a login for a minute first (sql_query_timeout), and goes on with it
# if PostgreSQL is back by then. Twenty-five such tries do not shut the
# address out. PostgreSQL back: the same password and the same token sign in,
# and a wrong password is not-authorized. On Prosody PLAIN is tried too, and it
# must run on, not crash, as PostgreSQL comes back. It does one thing at a time,
# so it stands still with a PostgreSQL that is silent: there a login goes through
# once PostgreSQL answers. And with PostgreSQL's host gone, its packets dropped, idle or in the
# middle of an answer: on Prosody how long a login and a message wait until they are told to come later
# (prosody.cfg.lua, `database`), on ejabberd how long its connections to nobody are held
# (ejabberd/patches/p1_pgsql/01-bound-silence.patch), that who is signed in and does nothing stays in
# (ejabberd/patches/ejabberd/37-privacy-own-server.patch), and that all goes through again by itself; ONLY=1 is this
# alone, LONG=1200 waits as long for an image that knows no bound. Needs nft and nsenter on
# the host. KEEP=1 leaves the containers.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=ejabberd; case ${1:-} in ejabberd|prosody) SERVER=$1; shift ;; esac
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:$SERVER}}
DOMAIN=dbaway.test
IP=192.0.2.7
NAME=anotherim-server-dbaway-test-$$
state=$root/state/$DOMAIN
net=$NAME
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME $NAME-pg, network $net"; return; fi
    "$ENGINE" unpause "$NAME-pg" >/dev/null 2>&1 || true
    "$ENGINE" rm -fv "$NAME-waits" "$NAME-idle" >/dev/null 2>&1 || true     # (they are in the other's network)
    "$ENGINE" rm -fv "$NAME" "$NAME-pg" >/dev/null 2>&1 || true
    "$ENGINE" network rm "$net" >/dev/null 2>&1 || true
}
on_exit cleanup

make_env SERVER=$SERVER
certs
"$ENGINE" network create "$net" >/dev/null
# (its data in a volume of the container's own: it is stopped and started here)
"$ENGINE" run -d --name "$NAME-pg" --network "$net" --network-alias postgres --env-file "$state/postgres.env" --cpus 1 --memory 1g \
    --shm-size 256m -v "$root/ejabberd/sql:/anotherim-sql:ro,z" \
    -v "$root/ejabberd/sql/init.sh:/docker-entrypoint-initdb.d/anotherim.sh:ro,z" \
    "$POSTGRES_IMAGE" postgres -c max_connections=200 -c fsync=off >/dev/null
if [ $SERVER = prosody ]; then
    "$ENGINE" run -d --log-driver "$RIG_LOG" --name "$NAME" --network "$net" --env-file "$state/settings.env" --env-file "$state/prosody.env" --cap-drop ALL \
        -e SQL_HOST=postgres -v "$state/certs:/certs:ro,z" "$IMAGE" >/dev/null
    ctl() { [ "$1" != clear_cache ] || return 0; "$ENGINE" exec "$NAME" prosodyctl "$@"; }
    signs_in() { grep "^sasl2 PLAIN" <<<"$(client mechs localhost 5223 "nobody@$DOMAIN" x PLAIN 2>&1)" >/dev/null; }
    wait_for 90 signs_in || { echo "the server did not start"; "$ENGINE" logs "$NAME" | tail -20; exit 1; }
else
# (nobody exempt from mod_fail2ban, or the count would show nothing)
sed 's/^    access: FAIL2BAN_EXEMPT.*/    access: none/' "$root/ejabberd/ejabberd.yml" >"$state/ejabberd.yml"; chmod 644 "$state/ejabberd.yml"
"$ENGINE" run -d --log-driver "$RIG_LOG" --name "$NAME" --network "$net" --env-file "$state/settings.env" --env-file "$state/secrets.env" \
    -e EJABBERD_MACRO_SQL_HOST=postgres -v "$state/certs:/opt/ejabberd/conf/certs:ro,z" \
    -v "$state/ejabberd.yml:/opt/ejabberd/conf/ejabberd.yml:ro,z" "$IMAGE" >/dev/null
server_up
fi
ctl register ann "$DOMAIN" secret-ann >/dev/null
token=$(client token localhost 5223 "ann@$DOMAIN" secret-ann phone | sed -n 's/^token //p')

# ann signs in by password over SASL and SASL2, and by her token
tries() {
    client mechs localhost 5223 "ann@$DOMAIN" secret-ann SCRAM-SHA-256 $([ $SERVER = ejabberd ] || echo PLAIN) 2>&1 | grep '^sasl' &
    client tokenlogin localhost 5223 "ann@$DOMAIN" "$token" phone 2>&1 | grep '^token' &
    wait
}
all() { [ "$(grep -cE "^(sasl2? (SCRAM-SHA-256|PLAIN)|token login): $1" <<<"$out")" = $([ $SERVER = ejabberd ] && echo 3 || echo 5) ]; }
away() {    # away WORD: what is said while PostgreSQL is
    ctl clear_cache >/dev/null 2>&1 || true     # (who signed in lately is let in from the server's memory)
    local t=$SECONDS
    out=$(PATIENCE=150 tries || true)
    sed 's/^/      /' <<<"$out"
    check "$1: a right password or token is told to come later, over SASL and SASL2 ($((SECONDS - t)) s)" all "refused temporary-auth-failure"
    out=$(PATIENCE=150 client atonce localhost 5223 "ann@$DOMAIN" secret-ann 25 2>&1 || true)
    sed 's/^/      /' <<<"$out"
    check "$1: so are twenty-five at once" has "at once: 25 refused temporary-auth-failure"
}
back() {
    wait_for 60 eval 'grep "^sasl2 SCRAM-SHA-256: accepted" <<<"$(client mechs localhost 5223 "ann@$DOMAIN" secret-ann SCRAM-SHA-256 2>&1)" >/dev/null' || true
    out=$(tries || true; client mechs localhost 5223 "ann@$DOMAIN" wrong SCRAM-SHA-256 2>&1 | grep '^sasl' | sed 's/^/wrong: /' || true)
    sed 's/^/      /' <<<"$out"
    check "$1: password and token sign in, the address was not shut out" all accepted
    check "$1: a wrong password is refused as ever" has "wrong: sasl SCRAM-SHA-256: refused not-authorized" "wrong: sasl2 SCRAM-SHA-256: refused not-authorized"
}
ran() { "$ENGINE" inspect -f '{{.State.StartedAt}} {{.RestartCount}} {{.State.Running}}' "$NAME"; }
since=$(ran)
# --- the host of PostgreSQL gone: nothing comes back from there, no refusal either
for u in bob eve; do ctl register $u "$DOMAIN" secret-$u >/dev/null; done
wall() {    # wall [none]: PostgreSQL's network, whose every packet is dropped
    local pid; pid=$("$ENGINE" inspect -f '{{.State.Pid}}' "$NAME-pg")
    local in=(as_root nsenter -t "$pid" -n)
    if [ "${1:-}" = none ]; then "${in[@]}" nft delete table inet gone; return; fi
    "${in[@]}" nft 'add table inet gone; add chain inet gone in { type filter hook input priority 0; policy drop; }; add chain inet gone out { type filter hook output priority 0; policy drop; }'
}
rm -f "$state/ask"; mkfifo "$state/ask"
"$ENGINE" run --rm -i --name "$NAME-waits" --network "container:$NAME" -v "$here/xmpp-client.py:/c.py:ro,z" -v "$here/db-away/dead.py:/d.py:ro,z" \
    "$PYTHON_IMAGE" python3 /d.py "$DOMAIN" < "$state/ask" > "$state/waits" 2>&1 & waits=$!
exec 7> "$state/ask"
wait_for 60 grep -q '^ready' "$state/waits" || true
ask() { echo "$1 $2" >&7; }
said() { wait_for "$2" grep -q "^$1: done" "$state/waits" || true; grep "^$1: [lm]" "$state/waits" | sed 's/^/      /' || true; }
most() {    # most NAME SECONDS WORDS: both ended with WORDS, within SECONDS
    [ "$(awk -v n="$1:" -v m="$2" -v w="$3" '$1 == n && $0 ~ w && $(NF - 1) <= m' "$state/waits" | wc -l)" = 2 ]
}
ask there 60; said there 70
check "the host there: a login and a message" most there 5 "accepted|delivered"
if [ $SERVER = ejabberd ]; then
    # (each of its connections, SQL_POOL of them, is on its own: how many are held for good though nobody is there)
    held() { as_root nsenter -t "$("$ENGINE" inspect -f '{{.State.Pid}}' "$NAME")" -n ss -Htn state established '( dport = :5432 )' | wc -l; }
    logs_in() { ctl clear_cache >/dev/null 2>&1 || true; PATIENCE=100 client atonce localhost 5223 "ann@$DOMAIN" secret-ann "$1" 2>&1 | sed 's/^at once: //' || true; }
    look() {    # look SECONDS: twelve sign in, not from the memory of who signed in lately; how long until no dead connection is held
        local t=$SECONDS asked
        logs_in 12 > "$state/twelve" & asked=$!
        until [ "$(held)" = 0 ] || [ $((SECONDS - t)) -ge "$1" ]; do sleep 1; done
        took=$((SECONDS - t)); echo "      $(held) connections held $took s after"
        wait $asked || true; echo "      twelve who signed in as it went: $(cat "$state/twelve"), after $((SECONDS - t)) s"
    }
    heals() {   # heals NAME: how long until twelve at once sign in
        local t=$SECONDS; until out=$(logs_in 12); [[ $out = "12 accepted" ]] || [ $((SECONDS - t)) -gt "${LONG:-120}" ]; do echo "      $((SECONDS - t)) s after: $out"; sleep 2; done
        took=$((SECONDS - t))
        [[ $out = "12 accepted" ]] && echo "      $1: twelve at once sign in $took s after the host was back" || { echo "      $1: not after $took s"; took=99999; }
    }
    echo "      $(held) connections"
    wall; look "${LONG:-120}"; check "the host gone: no dead connection is held after 40 s" [ $took -le 40 ]
    wall none; heals "the host back"; check "  and it goes on by itself within 40 s" [ $took -le 40 ]
    echo "      $(held) connections"
    wall; sleep 45; n=$(held); check "gone for 45 s before anybody asks: none is held ($n)" [ "$n" = 0 ]
    wall none; heals "the host back"
    # (who is signed in and in nobody's memory: the server's ping must not wait for his privacy list, 37-privacy-own-server.patch)
    "$ENGINE" run --rm --name "$NAME-idle" --network "container:$NAME" -v "$here/xmpp-client.py:/c.py:ro,z" -v "$here/db-away/idle.py:/i.py:ro,z" \
        "$PYTHON_IMAGE" python3 /i.py "$DOMAIN" bob 330 > "$state/idle" 2>&1 &    # (not by its log: a busy host's journald leaves lines out)
    wait_for 60 grep -q "^in" "$state/idle" || true
    sleep 5; ctl clear_cache >/dev/null; wall
    wait_for 360 grep -qE "^(still in|out) " "$state/idle" || true
    out=$(cat "$state/idle"); sed 's/^/      /' <<<"$out"
    check "the host gone for five minutes: who is signed in and does nothing stays in" eval 'grep "^still in" <<<"$out" >/dev/null && [ "$(grep -c "^answered a ping" <<<"$out")" -ge 2 ]'
    wall none; heals "the host back"
    # (each connection has a question the host has taken and will never answer: nothing is under way that the kernel would send again)
    "$ENGINE" pause "$NAME-pg" >/dev/null; logs_in 12 >/dev/null & asked=$!; sleep 4; wall; "$ENGINE" unpause "$NAME-pg" >/dev/null
    "$ENGINE" kill -s KILL "$NAME-pg" >/dev/null; "$ENGINE" start "$NAME-pg" >/dev/null; wait $asked || true
    heals "gone while it was answering, another machine in its place"; check "gone while it was answering, another machine in its place: it goes on by itself within 90 s" [ $took -le 90 ]
    [ -z "${ONLY:-}" ] || exit "$fail"
fi
if [ $SERVER = prosody ]; then
    wall; ask gone ${LONG:-120}; said gone $((${LONG:-120} + 20))
    check "the host gone: whoever signs in or writes then is told to come later within 40 s" most gone 40 "refused"
    ask still 60; said still 70
    check "  and from then on within 15 s" most still 15 "refused"
    wall none; t=$SECONDS
    wait_for 60 eval 'grep "^sasl2 SCRAM-SHA-256: accepted" <<<"$(client mechs localhost 5223 "ann@$DOMAIN" secret-ann SCRAM-SHA-256 2>&1)" >/dev/null' || true
    echo "      a login went through $((SECONDS - t)) s after the host was back"
    ask again 60; said again 70; check "  the host back: both go through again, by itself" most again 5 "accepted|delivered"
    wall; sleep 45; ask idle ${LONG:-120}; said idle $((${LONG:-120} + 20))
    check "gone for 45 s before anybody asks: told within 15 s" most idle 15 "refused"
    wall none; sleep 12; ask mended 60; said mended 70; check "  the host back" most mended 5 "accepted|delivered"
    "$ENGINE" pause "$NAME-pg" >/dev/null; ask asked ${LONG:-120}; sleep 3; wall; "$ENGINE" unpause "$NAME-pg" >/dev/null; said asked $((${LONG:-120} + 20))
    check "gone while it was answering: told within 40 s" most asked 40 "refused"
    wall none; sleep 12
    ask last 60; said last 70; check "  the host back: both go through, by itself" most last 5 "accepted|delivered"
    exec 7>&-; wait $waits || true
    check "Prosody ran on" [ "$(ran)" = "$since" ]
    [ -z "${ONLY:-}" ] || exit "$fail"
fi
"$ENGINE" stop -t 5 "$NAME-pg" >/dev/null
away "PostgreSQL stopped"
"$ENGINE" start "$NAME-pg" >/dev/null
back "PostgreSQL started again"
"$ENGINE" pause "$NAME-pg" >/dev/null
if [ $SERVER = prosody ]; then
    (sleep 20; "$ENGINE" unpause "$NAME-pg" >/dev/null) &
    out=$(PATIENCE=60 tries || true); wait
    sed 's/^/      /' <<<"$out"
    check "PostgreSQL silent for 20 s: the logins wait, and go through" all accepted
    for _ in 1 2 3 4 5; do      # (it crashed as PostgreSQL came back, more often than not)
        "$ENGINE" stop -t 5 "$NAME-pg" >/dev/null; tries >/dev/null 2>&1 || true
        "$ENGINE" start "$NAME-pg" >/dev/null
        wait_for 30 eval 'grep "^sasl2 PLAIN: accepted" <<<"$(client mechs localhost 5223 "ann@$DOMAIN" secret-ann PLAIN 2>&1)" >/dev/null' || true
        client atonce localhost 5223 "ann@$DOMAIN" secret-ann 25 >/dev/null 2>&1 || true
    done
    # --- messages while it goes and comes: kept, or the sender is told
    "$ENGINE" run --rm --network "container:$NAME" -v "$here/xmpp-client.py:/c.py:ro,z" -v "$here/db-away/messages.py:/m.py:ro,z" \
        "$PYTHON_IMAGE" python3 /m.py "$DOMAIN" 50 10 > "$state/messages" 2>&1 & messages=$!
    wait_for 60 grep -q '^ready' "$state/messages" || true
    for _ in 1 2 3; do
        sleep 5; "$ENGINE" stop -t 5 "$NAME-pg" >/dev/null; sleep 4; "$ENGINE" start "$NAME-pg" >/dev/null
    done
    wait $messages || true
    out=$(cat "$state/messages"); sed 's/^/      /' <<<"$out"
    for w in bob eve room; do
        check "$w: each line is kept, or its sender told" eval 'grep "^$w: neither kept nor refused: 0 " <<<"$out" >/dev/null && grep "^$w: .* sent, [1-9].* kept, [1-9].* refused" <<<"$out" >/dev/null'
        check "$w: none is refused and seen all the same, none twice" has "$w: refused and seen by bob all the same: 0; twice in the archive: 0"
    done
    check "Prosody ran on through all of it, five more times too" [ "$(ran)" = "$since" ]
    exit "$fail"
fi
away "PostgreSQL silent"
"$ENGINE" unpause "$NAME-pg" >/dev/null
back "PostgreSQL answers again"
hooks_whole "$ENGINE" exec "$NAME"
exit "$fail"
