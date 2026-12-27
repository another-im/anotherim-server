#!/usr/bin/env bash
# The admin API (mod_http_api on the loopback's 5280) takes the admin's
# OAuth token alone: the image with its own configuration and the
# environment `make env` writes, requests from inside the server's network
# namespace, where the sidecars run (review R6-8).
#
#   tests/admin-api.sh [IMAGE]   `make test-admin-api`; IMAGE defaults to the Makefile's
#
# Checked: with no credentials, registered_users, status and change_password
# are refused and the password stays; the admin's right password by Basic
# auth is refused too, as is bob's; a token of the admin with the scope
# ejabberd:admin is answered, also for change_password; bob is issued no
# token at all (oauth_access: the admin alone); a token of bob with
# that scope, one of the admin with another scope (a command's name) and a
# revoked one are refused; ejabberdctl (the console) still works. About
# 30 seconds. Exit status 0 when every check holds; KEEP=1 leaves the
# container behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
DOMAIN=adminapi.test
IP=192.0.2.9
NAME=anotherim-server-admin-api-test-$$
state=$root/state/$DOMAIN

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME $NAME-pg"; else
        "$ENGINE" rm -fv "$NAME" >/dev/null 2>&1 || true
        "$ENGINE" rm -fv "$NAME-pg" >/dev/null 2>&1 || true
    fi
}
on_exit cleanup

make_env
certs
start_server
for u in admin bob; do
    ctl register $u "$DOMAIN" secret-$u >/dev/null
done

# http METHOD PATH [USER:PASSWORD|bearer:TOKEN] [JSON]: the API's answer to
# a request from the server's loopback, "<status> <body>" (or
# "unreachable <reason>")
http() {
    "$ENGINE" run --rm --network "container:$NAME" "$PYTHON_IMAGE" python3 -c '
import base64, sys, urllib.request, urllib.error
method, url = sys.argv[1], "http://127.0.0.1:5280/api/" + sys.argv[2]
auth = sys.argv[3] if len(sys.argv) > 3 else ""
data = sys.argv[4].encode() if len(sys.argv) > 4 else None
req = urllib.request.Request(url, data=data, method=method)
if data is not None:
    req.add_header("Content-Type", "application/json")
if auth.startswith("bearer:"):
    req.add_header("Authorization", "Bearer " + auth[7:])
elif auth:
    req.add_header("Authorization", "Basic " + base64.b64encode(auth.encode()).decode())
try:
    with urllib.request.urlopen(req, timeout=10) as r:
        print(r.status, r.read().decode())
except urllib.error.HTTPError as e:
    print(e.code, e.read().decode())
except Exception as e:
    print("unreachable", type(e).__name__, e)
' "$@"
}
says() {    # says PATTERN: $out matches the extended regexp PATTERN
    grep -Eq "$1" <<<"$out"
}
call() {    # call ARGS...: http ARGS..., its answer in $out and printed
    out=$(http "$@"); echo "      $out"
}
token() {   # token USER SCOPE: an OAuth token of USER@DOMAIN, an hour (master's
            # command takes the user and the host apart; 26.09's took the JID)
    ctl oauth_issue_token "$1" "$DOMAIN" 3600 "$2" | awk '{print $1; exit}'
}
users="{\"host\":\"$DOMAIN\"}"
refused='^40[13] '

call POST registered_users "" "$users"
check "no credentials: registered_users refused" says "$refused"
call GET status
check "no credentials: status refused" says "$refused"
call GET "change_password?user=admin&host=$DOMAIN&newpass=taken"
check "no credentials: change_password refused" says "$refused"
check "and the admin's password is unchanged" ctl check_password admin "$DOMAIN" secret-admin
call POST registered_users "admin@$DOMAIN:secret-admin" "$users"
check "the admin's password by Basic auth: refused" says "$refused"
call POST registered_users "bob@$DOMAIN:secret-bob" "$users"
check "bob's password by Basic auth: refused" says "$refused"

admin=$(token admin ejabberd:admin)
call POST registered_users "bearer:$admin" "$users"
check "the admin's token (ejabberd:admin): registered_users answered" says '^200 .*"bob"'
call POST change_password "bearer:$admin" \
    "{\"user\":\"bob\",\"host\":\"$DOMAIN\",\"newpass\":\"secret-bob-2\"}"
check "the admin's token: change_password answered" says '^200 '
check "and bob's password is the new one" ctl check_password bob "$DOMAIN" secret-bob-2
notoken() { ! ctl oauth_issue_token bob "$DOMAIN" 3600 ejabberd:admin 2>&1 | grep -E '^[A-Za-z0-9]{20,}([[:space:]]|$)' >/dev/null; }
check "bob is issued no token (oauth_access: the admin alone)" notoken
call POST registered_users "bearer:$(token bob ejabberd:admin)" "$users"
check "bob's token (ejabberd:admin): refused" says "$refused"
call POST registered_users "bearer:$(token admin registered_users)" "$users"
check "the admin's token scoped registered_users (not ejabberd:admin): refused" says "$refused"
call POST registered_users "bearer:not-a-token" "$users"
check "a made-up token: refused" says "$refused"
ctl oauth_revoke_token "$admin" >/dev/null
call POST registered_users "bearer:$admin" "$users"
check "the admin's token, revoked: refused" says "$refused"
console() { ctl registered_users "$DOMAIN" | grep -x bob >/dev/null; }
check "ejabberdctl (the console) still answers" console
hooks_whole "$ENGINE" exec "$NAME"

[ "$fail" = 0 ] && echo "admin API: all checks passed" || echo "admin API: some checks FAILED"
exit $fail
