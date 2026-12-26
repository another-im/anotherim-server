#!/usr/bin/env bash
# make setup as an operator runs it, live: a new deployment from the choices
# to the server with its administrator (setup.sh). The DNS is a stand-in
# (DNSQ), and nothing is published on this host, so make check's ports are WRONG.
#
#   tests/setup.sh [ejabberd|prosody|openfire] [ann|admin]    `make test-setup SERVER= ADMIN_USERNAME=`
#
# With ann the password is made by setup and read off a terminal; with admin
# it is given as ADMIN_PASSWORD. Checked: it stops at the missing records, and at a
# server that does not answer in time, and the same command goes on each
# time; the password is shown once, and is in no process's arguments, no
# file of state/ and no container's log; the administrator signs in with it and is
# this server's administrator, after a later make env, make up and restart
# too; a second setup is refused and changes nothing. IMAGE,
# APUSHD_IMAGE; KEEP=1 leaves it running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
unset NEW_PARTS      # a new deployment as it comes
SERVER=${1:-${SERVER:-ejabberd}} admin=${2:-ann}; unset MAKEFLAGS MAKELEVEL MFLAGS
: "${IMAGE:?}" "${APUSHD_IMAGE:?}"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
DOMAIN=setup-$SERVER.test IP=192.0.2.61
state=$root/state/$DOMAIN
project "anotherim-setup-$SERVER"
project_free
cd "$root"
tmp=$(mktemp -d)
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
sctl() { compose exec -T "$SERVER" "${SERVER}ctl" "$@"; }
cleanup() {
    touch "$tmp/stop"
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: COMPOSE_PROJECT_NAME=$COMPOSE_PROJECT_NAME, $state, $tmp"; return; fi
    [ ! -f "$state/compose.env" ] || compose down -v >/dev/null 2>&1 || true
    [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"
    rm -rf -- "$tmp"
}
on_exit cleanup
[ ! -e "$state" ] || { echo "$state is there already"; exit 1; }

printf '#!/bin/sh\nawk -v t="$1" -v n="$2" '"'"'$1 == t && $2 == n { $1 = $2 = ""; sub(/^  /, ""); print }'"'"' "%s"\n' "$tmp/records" > "$tmp/dnsq"
chmod +x "$tmp/dnsq"; export DNSQ=$tmp/dnsq
echo "SOA $DOMAIN x" > "$tmp/records"
# the operator's own compose file: no ports on this machine, and logs that are kept whole
mkdir -p "$state"
{ echo 'services:'; echo "  $SERVER: {ports: !reset [], logging: {driver: $RIG_LOG}}"; [ "$SERVER" = ejabberd ] || echo '  turn: {ports: !reset []}'; echo '  web: {ports: !reset []}'; } > "$state/compose.local.yaml"
# setup SETTING...: make setup on a terminal of its own; what it showed is in $out, its status in $rc
setup() {
    local given=(); [ "$admin" != admin ] || given=(ADMIN_PASSWORD="$password")
    rc=0
    env ${given[@]+"${given[@]}"} python3 -I -c 'import pty, sys, os
sys.exit(os.waitstatus_to_exitcode(pty.spawn(sys.argv[1:], lambda fd: os.read(fd, 65536))))' \
        make --no-print-directory -s setup DOMAIN=$DOMAIN IP=$IP SERVER="$SERVER" ADMIN_USERNAME="$admin" IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" \
        ENGINE="$ENGINE" COMPOSE="$COMPOSE" "$@" > "$tmp/out" 2>&1 </dev/null || rc=$?
    out=$(tr -d '\r' < "$tmp/out"); sed 's/^/      /; s/\(the password: *\).*/\1.../' <<<"$out" | grep -v "IN SRV\|IN A \|^      ;" | cut -c1-220
}
password=Typed-$(head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n')'"\-pw'
# every process's arguments on this machine while setup runs
(while [ ! -e "$tmp/stop" ]; do cat /proc/[0-9]*/cmdline 2>/dev/null | tr '\0' '\n' | sort -u >> "$tmp/all" || true; sleep 0.2; done) &

echo "--- the first run: no DNS yet"
setup
check "it stops, prints the records and says how to go on" eval '[ $rc != 0 ] && grep -q "IN A .*$IP" <<<"$out" && grep -q "then the same command again" <<<"$out"'
check "and has started nothing" [ -z "$("$ENGINE" ps -aq --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME")" ]
awk -v d=$DOMAIN '$2 == "IN" { n = $1 == "@" ? d : $1 "." d; t = $3; sub(/^[^ ]+ +IN +[A-Z]+ +/, ""); print t, n, $0 }' "$state/dns.zone" >> "$tmp/records"
make --no-print-directory -s certs-selfsigned DOMAIN=$DOMAIN >/dev/null

echo "--- the second: broken off before the server answers"
printf '#!/bin/sh\ncase " $* " in *" exec "*) exit 1 ;; esac\nexec %s "$@"\n' "$COMPOSE" > "$tmp/deaf"; chmod +x "$tmp/deaf"
UP_WAIT=0 setup COMPOSE="$tmp/deaf"
check "the server was started" [ -n "$("$ENGINE" ps -q --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME")" ]
check "it stops at the server that does not answer yet, and no password is shown" eval '[ $rc != 0 ] && grep -q "does not answer after" <<<"$out" && ! grep -q "the password:" <<<"$out"'
check "the mark says that it goes on" grep -qx going "$state/setup"

echo "--- the third: to the end"
setup
check "it ends well, and make check ran" eval '[ $rc = 0 ] && grep -q "^make check: " <<<"$out" && grep -q "setup: done" <<<"$out"'
check "the administrator is made: $admin@$DOMAIN" grep -q "the administrator is made: $admin@$DOMAIN" <<<"$out"
if [ "$admin" = admin ]; then check "a password that was given is not shown" eval '! grep -qF "$password" <<<"$out"'
else
    password=$(sed -n 's/^ *the password: *//p' <<<"$out")
    check "the password is shown, once" [ "$(grep -cF -- "${password:-none}" <<<"$out")" = 1 ]
fi
touch "$tmp/stop"; wait
check "the arguments of the processes were read (podman's or docker's own are among them)" grep -q -- "--env-file" "$tmp/all"
check "  and the password is in none" eval '! grep -qF -- "$password" "$tmp/all"'
check "nor in a file of state/" eval 'as_root grep -rq "$DOMAIN" "$state" && ! as_root grep -rqF -- "$password" "$state"'
compose logs > "$tmp/logs" 2>&1 || true
check "nor in a container's log" eval '[ -s "$tmp/logs" ] && ! grep -qF -- "$password" "$tmp/logs"'

# the client, in the server's network
c() { xmpp_client "container:$(compose ps -q "$SERVER")" "$@" 2>&1 || true; }
signs_in() { grep "sasl SCRAM-SHA-256: accepted" <<<"$(c mechs localhost 5223 "$1@$DOMAIN" "$2" SCRAM-SHA-256)" >/dev/null; }
# is NAME the administrator, as the server itself sees it
is_admin() {
    case $SERVER in
        ejabberd) grep -Eq '^[A-Za-z0-9]{20,}([[:space:]]|$)' <<<"$(sctl oauth_issue_token "$1" $DOMAIN 3600 ejabberd:admin 2>&1)" ;;
        prosody) grep -q 'prosody:admin' <<<"$(sctl shell "user:role('$1@$DOMAIN')" 2>&1)" ;;
        openfire) grep -q "\"$1@$DOMAIN\"" <<<"$(sctl api GET system/properties/admin.authorizedJIDs 2>&1)" ;;
    esac
}
rights() {  # rights WHEN
    check "$1: $admin signs in with that password" signs_in "$admin" "$password"
    check "  with another one not" eval '! signs_in "$admin" wrong-one'
    check "  and is the server's administrator" is_admin "$admin"
    check "  carl, an ordinary account, is not" eval 'signs_in carl secret-carl && ! is_admin carl'
}
case $SERVER in ejabberd) sctl register carl $DOMAIN secret-carl ;; prosody) sctl register carl $DOMAIN secret-carl ;; openfire) sctl register carl secret-carl ;; esac >/dev/null 2>&1
rights "after setup"
echo "--- a make env, a make up and a restart later"
make --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP CAPTCHA_DIFFICULTY=7 >/dev/null 2>&1
make --no-print-directory -s up DOMAIN=$DOMAIN COMPOSE="$COMPOSE" ENGINE="$ENGINE" >/dev/null 2>&1
compose restart "$SERVER" >/dev/null 2>&1; sleep 3
wait_for 180 sctl status >/dev/null 2>&1 || true
rights "then"

echo "--- once more"
sum() { (cd "$state" && as_root find . -type f | sort | as_root xargs cat | cksum); }
before=$(sum) ran=$("$ENGINE" inspect -f '{{.State.StartedAt}}' "$(compose ps -q "$SERVER")")
setup
check "a second setup is refused, names make env and make up, and changes nothing" \
    eval '[ $rc != 0 ] && grep -q "is set up already.*make env.*make up" <<<"$out" && [ "$(sum)" = "$before" ] && [ "$("$ENGINE" inspect -f "{{.State.StartedAt}}" "$(compose ps -q "$SERVER")")" = "$ran" ]'
[ "$fail" = 0 ] && echo "all checks pass" || { echo "some checks FAILED"; [ "${KEEP:-0}" = 1 ] || compose logs --tail 15 "$SERVER" 2>&1 | cut -c1-200; }
exit "$fail"
