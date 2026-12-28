#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# Deleting an account, on ejabberd or Prosody, also while the database refuses,
# waits or is away: what is said, what is there afterwards, the same again, and
# the name given away.
#
#   tests/delete-account.sh [ejabberd|prosody] [IMAGE]
#
# What the database refuses is refused by a trigger, one table at a time: the
# archive, the tombstone, the account's own row (also asked for in the app).
# Then the archive's table is locked for 8 s; and PostgreSQL's host is gone in
# the middle of a deletion, its packets dropped (nft and nsenter on the host).
# KEEP=1 leaves the containers.
# ONLY=gone: the last of these alone.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=ejabberd; case ${1:-} in ejabberd|prosody) SERVER=$1; shift ;; esac
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:$SERVER}}
DOMAIN=delete.test
IP=192.0.2.8
NAME=anotherim-server-delete-test-$$
state=$root/state/$DOMAIN
net=$NAME
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME $NAME-pg, network $net"; return; fi
    "$ENGINE" unpause "$NAME-pg" >/dev/null 2>&1 || true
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

q() { "$ENGINE" exec "$NAME-pg" sh -c 'psql -qAt -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "$1"' - "$1"; }
one() { tr '\n' ' ' | cut -c1-260; }
if [ $SERVER = ejabberd ]; then
    ARCHIVE=archive BY="username" GRAVES=tombstones GRAVE= ACCOUNTS=users ACCOUNT=
    delete() { ctl unregister "$1" "$DOMAIN" 2>&1 | one || true; }
    free() { local o r=0; o=$(ctl remove_tombstone "$1" "$DOMAIN" 2>&1) || r=1; one <<<"$o"; return $r; }
    left() { q "SELECT count(*) FROM archive WHERE username='$1'"; }
    grave() { q "SELECT count(*) FROM tombstones WHERE username='$1'"; }
    again() { delete "$1"; }
    DONE='^ *$'
else
    ARCHIVE=prosodyarchive GRAVES=prosody GRAVE="WHEN (NEW.store='tombstones')" ACCOUNTS=prosody ACCOUNT="WHEN (OLD.store='accounts')"
    delete() { ctl shell user delete "$1@$DOMAIN" 2>&1 | one || true; }
    free() { local o r=0; o=$(ctl shell tombstones free "$1@$DOMAIN" parts-done 2>&1) || r=1; one <<<"$o"; return $r; }
    left() { q "SELECT count(*) FROM prosodyarchive WHERE \"user\"='$1'"; }
    grave() { q "SELECT count(*) FROM prosody WHERE store='tombstones' AND key='$1'"; }
    again() { ctl shell tombstones clear "$1@$DOMAIN" 2>&1 | one || true; }
    DONE='User deleted'
fi
registers() { ctl register "$1" "$DOMAIN" "$2" >/dev/null 2>&1 && signs "$1" "$2"; }
signs() { grep "1 accepted" <<<"$(PATIENCE=60 client atonce localhost 5223 "$1@$DOMAIN" "$2" 1 2>&1)" >/dev/null; }
reads() { PATIENCE=60 client archive localhost 5223 "$1@$DOMAIN" "$2" "$1@$DOMAIN" 2>&1 | one || true; }
somebody() { ctl register $1 "$DOMAIN" old-$1 >/dev/null; for i in 1 2; do client send localhost 5223 "bob@$DOMAIN" secret-bob "$1@$DOMAIN" "words for the old one" >/dev/null 2>&1 || true; done; [ "$(left $1)" = 2 ] || echo "      ($1's archive: $(left $1))"; }
refuse() { q "CREATE TRIGGER no BEFORE $2 ON $1 FOR EACH ROW $3 EXECUTE FUNCTION no()"; }
# hold SECONDS: the archive's table is locked, from now on
hold() {
    q "BEGIN; LOCK TABLE $ARCHIVE IN ACCESS EXCLUSIVE MODE; SELECT pg_sleep($1); COMMIT" >/dev/null &
    wait_for 10 eval '[ "$(q "SELECT count(*) FROM pg_locks WHERE relation='"'$ARCHIVE'"'::regclass AND mode='"'AccessExclusiveLock'"' AND granted")" != 0 ]'
}
allow() { q "DROP TRIGGER no ON $1"; }
whole() { signs $1 old-$1 && [ "$(left $1)" = 2 ]; }
# heir NAME: given away and taken, and nothing of the old one's is there
heir() {
    out=$(free $1) || true; echo "      freed: $out"
    registers $1 new && in=yes || in=no; n=$(left $1) r=$(reads $1 new)
    check "$2: given away then, and the next one finds nothing (in: $in, $n rows, reads: $r)" eval '[ $in = yes ] && [ "$n" = 0 ] && ! grep words <<<"$r" >/dev/null'
}
q "CREATE FUNCTION no() RETURNS trigger LANGUAGE plpgsql AS \$\$ BEGIN RAISE EXCEPTION 'no'; END \$\$"
ctl register bob "$DOMAIN" secret-bob >/dev/null
ran() { "$ENGINE" inspect -f '{{.State.StartedAt}} {{.RestartCount}} {{.State.Running}}' "$NAME"; }
since=$(ran)

if [ "${ONLY:-}" != gone ]; then
somebody sue; out=$(delete sue)
check "no fault: deleted, nothing left, the name shut ($out)" eval 'grep "$DONE" <<<"$out" >/dev/null && [ "$(left sue)$(grave sue)" = 01 ] && ! registers sue new'
heir sue "no fault"

somebody dan; refuse $ARCHIVE DELETE ""; out=$(delete dan); echo "      $out"
check "the archive refuses: it is said, and the name is shut" eval 'grep "not all that belonged to it" <<<"$out" >/dev/null && ! signs dan old-dan && ! registers dan new'
out=$(free dan) && rc=0 || rc=$?; echo "      $out"
check "  and not given away, by its status too" eval '[ $rc = 1 ] && grep -i "not freed" <<<"$out" >/dev/null && ! registers dan new && [ "$(grave dan)" = 1 ]'
allow $ARCHIVE; heir dan "  the archive answers again"

somebody kim; refuse $GRAVES "INSERT OR UPDATE" "$GRAVE"; out=$(delete kim); echo "      $out"
check "the tombstone cannot be written: it is said, and the account is whole" eval 'grep "account is not deleted" <<<"$out" >/dev/null && whole kim'
allow $GRAVES; out=$(delete kim)
check "  the same again: deleted, nothing left, the name shut" eval '[ "$(left kim)$(grave kim)" = 01 ] && ! signs kim old-kim && ! registers kim new'

somebody lee; refuse $ACCOUNTS DELETE "$ACCOUNT"; out=$(delete lee); echo "      $out"
check "the account's row does not go: it is said, and the account is whole" eval 'grep "account is not deleted" <<<"$out" >/dev/null && whole lee'
out=$(client unregister localhost 5223 "lee@$DOMAIN" old-lee 2>&1 | one); echo "      in the app: $out"
check "  in the app too" eval 'grep "^remove: .*\(error\|unavailable\)" <<<"$out" >/dev/null && grep "session: still open" <<<"$out" >/dev/null && whole lee'
allow $ACCOUNTS; out=$(client unregister localhost 5223 "lee@$DOMAIN" old-lee 2>&1 | one)
check "  and there the same again: deleted, nothing left, the name shut ($out)" wait_for 20 eval '[ "$(left lee)$(grave lee)" = 01 ] && ! signs lee old-lee && ! registers lee new'

somebody ida; refuse $ARCHIVE DELETE ""; out=$(client unregister localhost 5223 "ida@$DOMAIN" old-ida 2>&1 | one); echo "      in the app: $out"
check "in the app, the archive refuses: the account is gone and said to be, the session ends" eval 'grep "^remove: result .*session: ended" <<<"$out" >/dev/null && ! signs ida old-ida && [ "$(left ida)$(grave ida)" = 21 ]'
out=$("$ENGINE" logs "$NAME" 2>&1 | grep "ida@$DOMAIN is deleted, but not all that belonged to it" | tail -1 | sed 's/\x1b\[[0-9;]*m//g' | cut -c1-260); echo "      $out"
check "  the server's log says so, as an error, with the name" [ -n "$out" ]
allow $ARCHIVE; out=$(again ida)
check "  the operator clears the rest, the name shut ($out)" eval '[ "$(left ida)$(grave ida)" = 01 ] && ! registers ida new'

somebody tom; hold 8
t=$SECONDS; out=$(delete tom)
check "the archive locked for 8 s: it waits, and nothing is left ($((SECONDS - t)) s)" eval 'grep "$DONE" <<<"$out" >/dev/null && [ "$(left tom)$(grave tom)" = 01 ]'

fi
wall() {    # wall [none]: PostgreSQL's network, whose every packet is dropped
    local pid; pid=$("$ENGINE" inspect -f '{{.State.Pid}}' "$NAME-pg")
    local in=(as_root nsenter -t "$pid" -n)
    if [ "${1:-}" = none ]; then "${in[@]}" nft delete table inet gone; return; fi
    "${in[@]}" nft 'add table inet gone; add chain inet gone in { type filter hook input priority 0; policy drop; }; add chain inet gone out { type filter hook output priority 0; policy drop; }'
}
somebody eve; hold 40
t=$SECONDS; delete eve > "$state/gone" 2>&1 & deleting=$!
sleep 5; wall; wait $deleting || true; echo "      after $((SECONDS - t)) s: $(cat "$state/gone")"
check "the host gone in the middle of a deletion: it is said" eval '! grep "$DONE" "$state/gone" >/dev/null'
sleep 5; wall none; wait_for 60 signs bob secret-bob || true
if signs eve old-eve; then echo "      the account is there"; check "  the account is whole" whole eve
else check "  the account is gone, and the name shut ($(left eve) left)" eval '! registers eve new && [ "$(grave eve)" = 1 ]'; fi
out=$(again eve)
check "  the same again: nothing left, the name shut ($out)" eval '[ "$(left eve)$(grave eve)" = 01 ] && ! registers eve new'
heir eve "  the host back"
check "the server ran on through all of it" [ "$(ran)" = "$since" ]
exit "$fail"
