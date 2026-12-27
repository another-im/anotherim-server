#!/usr/bin/env bash
# The limit on failed logins (mod_fail2ban as ejabberd.yml has it), live,
# from both sides: an address outside the private ranges is shut out after
# c2s_max_auth_failures wrong passwords, for c2s_auth_ban_lifetime, and let
# in again after it; a private address (the loopback, the ranges of
# private_addresses: where a forwarder that relays in user space puts every
# client) never is. The clients are IPv4 and the listener's ip is "::", so
# the server sees them as ::ffff:a.b.c.d.
#
#   tests/fail2ban.sh [IMAGE]     IMAGE defaults to the environment's
#
# The server stands on two networks made here: one of podman's own private
# range, one with the subnet PUBLIC_NET (203.0.113.0/24, a documentation
# range, outside every private one); a client on each. Checked: the numbers
# are read from the image's ejabberd.yml (20 and 600 as shipped); from the
# private network 5 more wrong passwords than the limit, each refused as a
# wrong password, and the right one is accepted at once; from the public
# one the limit of wrong passwords, each refused, and then the right
# password is not taken (the address is shut out), while the private side
# still gets in; ejabberd's log names the public client as ::ffff:<its
# address>; after the ban's time the public client is in again. WAIT=0
# skips that last wait (ten minutes as shipped) and says so; BAN=<seconds>
# shortens the ban in the running server for the test (the file's own
# number is then not what was waited for, which the line says).
# Before that, twice one wrong password fewer than the limit and then the
# right one: accepted both times, since a login that succeeds clears the
# count. Last, the server again with the setting make env writes in a
# cluster: more wrong passwords than the limit, nobody shut out.
# MOUNT_CONFIG=1 runs this tree's ejabberd.yml on the image (not with BAN,
# which writes into the image's).
# Exit status 0 when every check holds; KEEP=1 leaves the containers.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:?the image of the server}}
DOMAIN=fail2ban.test
IP=192.0.2.21
NAME=${NAME:-anotherim-server-fail2ban-test-$$}
PUBLIC_NET=${PUBLIC_NET:-203.0.113.0/24}
state=$root/state/$DOMAIN
priv=$NAME-private pub=$NAME-public

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME, $NAME-pg, networks $priv, $pub"; return; fi
    "$ENGINE" rm -fv "$NAME" >/dev/null 2>&1 || true
    "$ENGINE" rm -fv "$NAME-pg" >/dev/null 2>&1 || true     # (second: the server is in its network)
    "$ENGINE" network rm "$priv" "$pub" >/dev/null 2>&1 || true
}
on_exit cleanup
matches() { grep -q -- "$1" <<<"$out"; }
show() { sed 's/^/      /' <<<"$out"; }

make_env
certs
mount=()
[ "${MOUNT_CONFIG:-0}" != 1 ] || mount=(-v "$root/ejabberd/ejabberd.yml:/opt/ejabberd/conf/ejabberd.yml:ro,z")
"$ENGINE" network create "$priv" >/dev/null
"$ENGINE" network create --subnet "$PUBLIC_NET" "$pub" >/dev/null
# start_postgres, on the two networks (it holds the server's network namespace)
"$ENGINE" run -d --name "$NAME-pg" --network "$priv" --network "$pub" --env-file "$state/postgres.env" --cpus 2 --memory 1g \
    --tmpfs /var/lib/postgresql/data --shm-size 256m \
    -v "$root/ejabberd/sql:/anotherim-sql:ro,z" \
    -v "$root/ejabberd/sql/init.sh:/docker-entrypoint-initdb.d/anotherim.sh:ro,z" \
    "$POSTGRES_IMAGE" postgres -c max_connections=200 >/dev/null
"$ENGINE" run -d --log-driver "$RIG_LOG" --name "$NAME" --network "container:$NAME-pg" \
    --env-file "$state/settings.env" --env-file "$state/secrets.env" -e EJABBERD_MACRO_SQL_HOST=127.0.0.1 \
    -v "$state/certs:/opt/ejabberd/conf/certs:ro,z" ${mount[@]+"${mount[@]}"} ${RUN_OPTS:-} "$IMAGE" >/dev/null
server_up
ctl register ann "$DOMAIN" secret-ann >/dev/null

max=$("$ENGINE" exec "$NAME" sed -n 's/^    c2s_max_auth_failures: *\([0-9]*\).*/\1/p' /opt/ejabberd/conf/ejabberd.yml)
life=$("$ENGINE" exec "$NAME" sed -n 's/^    c2s_auth_ban_lifetime: *\([0-9]*\).*/\1/p' /opt/ejabberd/conf/ejabberd.yml)
check "the image's ejabberd.yml: $max failed logins, $life seconds (20 and 600 as shipped)" [ "$max:$life" = 20:600 ]
# (asked by its own command, which reads its table. Not by restart_module:
# that leaves the module without the table, and the limit is off until the
# server is started again: ejabberd's own fault, 26.12)
check "ejabberd started with it: mod_fail2ban is loaded and has its table" \
    [ "$(ctl unban_ip 192.0.2.99 2>/dev/null | tr -d '[:space:]')" = 0 ]
if [ -n "${BAN:-}" ]; then
    "$ENGINE" exec "$NAME" sh -c "sed -i 's/^    c2s_auth_ban_lifetime: .*/    c2s_auth_ban_lifetime: $BAN/' conf/ejabberd.yml && ejabberdctl reload_config" >/dev/null
    echo "      the ban shortened to $BAN s in the running server, for this test"
    life=$BAN
fi
addr() { "$ENGINE" inspect -f "{{(index .NetworkSettings.Networks \"$1\").IPAddress}}" "$NAME-pg"; }
from() {    # from NETWORK COUNT: COUNT wrong passwords and the right one, from a client on NETWORK
    xmpp_client "$1" wrongs "$(addr "$1")" 5223 "ann@$DOMAIN" secret-ann "$2" 2>&1 || true
}

# --- a private address: never shut out
out=$(from "$priv" $((max + 5)))
show
check "from a private address $((max + 5)) wrong passwords are each refused as wrong, none shut out" has "wrong: $((max + 5)) refused, 0 shut out"
check "and the right password is accepted at once" has "right password: accepted"

# --- an address outside the private ranges: a login that succeeds clears what was counted
for n in first second; do
    out=$(from "$pub" $((max - 1)))
    show
    check "from a public address $((max - 1)) wrong passwords and the right one, the $n time: accepted (it counts failures in a row)" \
        has "wrong: $((max - 1)) refused, 0 shut out" "right password: accepted"
done

# --- shut out at the limit
out=$(from "$pub" "$max")
show
check "from a public address $max wrong passwords are each refused as wrong" has "wrong: $max refused, 0 shut out"
check "and then the right password is not taken: the address is shut out" eval '! has "right password: accepted" && matches "^right password: "'
banned_at=$(date +%s)
out=$(from "$priv" 0)
check "the private side still gets in meanwhile" has "right password: accepted"
log=$("$ENGINE" logs "$NAME" 2>&1 | sed 's/\x1b\[[0-9;]*m//g')
client_ip=$(grep -o "::ffff:${PUBLIC_NET%.*}\.[0-9]*" <<<"$log" | sort -u | head -1)
echo "      ejabberd saw the public client as: ${client_ip:-nothing of ${PUBLIC_NET%.*}.x}"
check "ejabberd's log names the public client as ::ffff:<its IPv4 address>" [ -n "$client_ip" ]
grep -i 'fail2ban\|banned\|too many' <<<"$log" | tail -3 | cut -c1-220 | sed 's/^/      /' || true

# --- after the ban's time: in again
if [ "${WAIT:-1}" = 0 ]; then
    echo "      (WAIT=0: the $life seconds of the ban are not waited for; that the address is let in again is NOT checked)"
else
    left=$(( life + 15 - ($(date +%s) - banned_at) ))
    echo "      waiting $left s, the rest of the ban's $life"
    [ "$left" -le 0 ] || sleep "$left"
    out=$(from "$pub" 0)
    show
    check "after the ban's $life seconds the public address is in again with the right password" has "right password: accepted"
fi

# --- with what make env gives a cluster's node: nobody is counted
"$ENGINE" rm -fv "$NAME" >/dev/null
"$ENGINE" run -d --log-driver "$RIG_LOG" --name "$NAME" --network "container:$NAME-pg" \
    --env-file "$state/settings.env" --env-file "$state/secrets.env" -e EJABBERD_MACRO_SQL_HOST=127.0.0.1 -e EJABBERD_MACRO_FAIL2BAN_EXEMPT=all \
    -v "$state/certs:/opt/ejabberd/conf/certs:ro,z" ${mount[@]+"${mount[@]}"} ${RUN_OPTS:-} "$IMAGE" >/dev/null
server_up
out=$(from "$pub" $((max + 5)))
show
check "with FAIL2BAN_EXEMPT=all, as in a cluster: $((max + 5)) wrong passwords from a public address, none shut out, and the right one is accepted" \
    has "wrong: $((max + 5)) refused, 0 shut out" "right password: accepted"
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
