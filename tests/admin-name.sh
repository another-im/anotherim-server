#!/usr/bin/env bash
# The administrator's name is not for the taking: the image with its own
# configuration and the environment `make env` writes, real clients
# registering in band behind the proof of work as the apps do.
#
#   tests/admin-name.sh [IMAGE]    `make test-admin-name`; IMAGE defaults to the Makefile's
#
# The administrator is admin@<domain> (the ACL admin), an account the
# operator makes with ejabberdctl register. Before 0.1.1 the ACL was the
# name alone and nothing refused it to a client, so whoever registered
# `admin` first on a fresh server was its administrator (XEP-0133: every
# account's password, the node's shutdown).
#
# Checked: a client may not register admin in band, nor administrator,
# root, postmaster, abuse or the other names of a role, nor through an
# invitation; an ordinary name still registers, in band and by the
# invitation; ejabberdctl register makes admin; that account is the
# administrator (it is issued an OAuth token for the admin API and the API
# answers it; an ordinary account is issued none); the ad-hoc admin
# commands are offered to admin and not to the ordinary account. Exit
# status 0 when every check holds; KEEP=1 leaves the container behind.
# MOUNT_CONFIG=1 runs this tree's ejabberd.yml and entry point on the image, for a look at
# the configuration before an image is built from it; RUN_OPTS are more
# options of the server's container (--cpus 2).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
DOMAIN=adminname.test
IP=192.0.2.11
NAME=anotherim-server-admin-name-test-$$
state=$root/state/$DOMAIN

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: container $NAME"; else
        "$ENGINE" rm -fv "$NAME" >/dev/null 2>&1 || true
        "$ENGINE" rm -fv "$NAME-pg" >/dev/null 2>&1 || true
    fi
}
on_exit cleanup

client() {  # client ARGS...: its output in $out, and shown
    out=$(xmpp_client "container:$NAME" "$@" 2>&1 || true)
    echo "$out" | sed 's/^/      /'
}
reg() {     # reg USER [TOKEN]: in band
    client register localhost 5223 "$DOMAIN" "$1" "secret-$1" ${2:+"$2"}
}
exists() { ctl check_account "$1" "$DOMAIN" >/dev/null 2>&1; }

make_env
certs
mount=()
[ "${MOUNT_CONFIG:-0}" != 1 ] || mount=(-v "$root/ejabberd/ejabberd.yml:/opt/ejabberd/conf/ejabberd.yml:ro,z" -v "$root/ejabberd/entrypoint.sh:/usr/local/bin/ejabberd-entrypoint:ro,z")
start_server ${mount[@]+"${mount[@]}"} ${RUN_OPTS:-}

# the names of 0.1.1 and a few of each kind from the wider list (reserved-names)
for name in admin administrator root postmaster abuse security support hostmaster webmaster noc sysadmin sysop \
    info no-reply tech.support moderator conference null; do
    reg $name
    check "a client may not register $name in band" eval '! has "register '$name': result" && ! exists '$name
done
reg Admin
check "nor in capitals" eval '! exists admin'
reg ann
check "an ordinary name registers" eval 'has "register ann: result" && exists ann'
reg admin2
check "and one that only begins like a role's" eval 'has "register admin2: result" && exists admin2'
gen=$(ctl generate_invite "$DOMAIN" 2>&1)
token=$(sed -n 's/.*preauth=\([A-Za-z0-9_-]*\).*/\1/p' <<<"$gen" | head -1)
check "an invitation is made" [ -n "$token" ]
reg admin "$token"
check "an invitation does not register admin either" eval '! has "register admin: result" && ! exists admin'
reg bob "$token"
check "and still serves bob" has "register bob: result"

check "ejabberdctl register makes admin" ctl register admin "$DOMAIN" secret-admin
issued() { local t; t=$(ctl oauth_issue_token "$1" "$DOMAIN" 3600 ejabberd:admin 2>&1 || true); grep -Eq '^[A-Za-z0-9]{20,}([[:space:]]|$)' <<<"$t"; }
check "admin@<domain> is the administrator: it is issued a token for the admin API" issued admin
check "an ordinary account is issued none" eval '! issued ann'
check "nor one whose name begins like it" eval '! issued admin2'
admin=$(ctl oauth_issue_token admin "$DOMAIN" 3600 ejabberd:admin | awk '{print $1; exit}')
out=$("$ENGINE" run --rm --network "container:$NAME" "$PYTHON_IMAGE" python3 -c '
import sys, urllib.request, urllib.error
req = urllib.request.Request("http://127.0.0.1:5280/api/registered_users", data=sys.argv[2].encode(), method="POST")
req.add_header("Content-Type", "application/json"); req.add_header("Authorization", "Bearer " + sys.argv[1])
try:
    with urllib.request.urlopen(req, timeout=10) as r: print(r.status, r.read().decode())
except urllib.error.HTTPError as e: print(e.code, e.read().decode())
' "$admin" "{\"host\":\"$DOMAIN\"}" 2>&1 || true)
echo "      $out"
check "and the admin API answers its token" grep -Eq '^200 .*"ann"' <<<"$out"
# the ad-hoc admin commands (XEP-0133): offered to admin, not to ann
cmds() {    # cmds USER: how many ad-hoc commands of the admin namespace the server offers USER
    "$ENGINE" run --rm --network "container:$NAME" -v "$here/xmpp-client.py:/c.py:ro,Z" "$PYTHON_IMAGE" python3 -c '
import importlib.util, sys, uuid
spec = importlib.util.spec_from_file_location("c", "/c.py"); c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
s, _ = c.sasl2_password("localhost", 5223, sys.argv[1], sys.argv[2], str(uuid.uuid4()))
r = c.ask(s, "<query xmlns=\"http://jabber.org/protocol/disco#items\" node=\"http://jabber.org/protocol/commands\"/>", "d1", "get", sys.argv[3])
print(sum(1 for i in r.iter("{http://jabber.org/protocol/disco#items}item") if "protocol/admin#" in (i.get("node") or "")))
s.close()' "$1@$DOMAIN" "secret-$1" "$DOMAIN" 2>&1 | tail -1
}
n=$(cmds admin); echo "      admin is offered $n admin commands"
check "admin is offered the ad-hoc admin commands" [ "${n:-0}" -ge 10 ]
n=$(cmds ann); echo "      ann is offered $n"
check "an ordinary account is offered none" [ "${n:-x}" = 0 ]

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
