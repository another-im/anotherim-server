#!/usr/bin/env bash
# Guests: anonymous logins on the domain itself (MUC2=1), end to end on the
# image with the environment `make env` writes, a real client and, when its
# image is there, the group rooms' component beside the server.
#
#   tests/guests.sh [IMAGE]      `make test-guests`; IMAGE defaults to the Makefile's
#
# Checked: make env MUC2=1 gives ejabberd the auth methods mnesia and
# anonymous, make env without it mnesia alone, and a server run so offers no
# ANONYMOUS. With it: ANONYMOUS offered beside SCRAM; a guest gets a random
# user on the domain (digits, which the ACL anonymous matches); it leaves
# data behind as a client would (a roster item, PEP, private storage, a
# vCard, an archived chat message), joins a room of conference.<domain>
# and, with the component's image (MUC2_IMAGE), a channel of muc2.<domain>
# and its message comes back from each; it may not create an account's
# invitation, change its password, ask for an upload slot, create a node
# on pubsub.<domain> nor a room on conference.<domain>. While it is
# connected, mnesia and the archive hold its rows; after it leaves, none
# (ejabberd-sasl-anonymous.patch), its account does not exist and its
# roster invitation is gone. The accounts as before: a password login gets
# a FAST token, the token logs in and may not change the password, a
# password session may; in-band registration with the proof of work works
# and refuses a name of the anonymous users' kind (16 digits or more).
# Exit status 0 when every check holds; KEEP=1 leaves the containers behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
MUC2_IMAGE=${MUC2_IMAGE:-dev.another.im/another-im/muc2:latest}
DOMAIN=guests.test
IP=192.0.2.9
NAME=anotherim-server-guests-test-$$
state=$root/state/$DOMAIN
work=$(mktemp -d)
fail=0

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME $NAME-muc2, $work"; else
        "$ENGINE" rm -f "$NAME-muc2" >/dev/null 2>&1 || true
        "$ENGINE" rm -f "$NAME" >/dev/null 2>&1 || true
        rm -rf "$work" "$state"
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

check() {   # check DESCRIPTION COMMAND...
    if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}
has() {     # has LINE: the client's output holds it
    grep -qxF "$1" <<<"$out"
}
menv() {    # menv SETTING...: make env for the test domain
    make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP POW_DIFFICULTY=1 \
        REGISTRATION_TIMEOUT=infinity MUC2_IMAGE="$MUC2_IMAGE" "$@" >/dev/null 2>&1
}
start() {   # start: the server with the environment make env wrote
    "$ENGINE" rm -f "$NAME-muc2" "$NAME" >/dev/null 2>&1 || true
    "$ENGINE" run -d --name "$NAME" --env-file "$state/settings.env" --env-file "$state/secrets.env" \
        -v "$state/certs:/opt/ejabberd/conf/certs:ro,z" "$IMAGE" >/dev/null
    for _ in $(seq 60); do
        "$ENGINE" exec "$NAME" ejabberdctl status >/dev/null 2>&1 && return 0
        sleep 1
    done
    echo "the server did not start"; "$ENGINE" logs "$NAME" | tail -20; exit 1
}
client() {
    "$ENGINE" run --rm --network "container:$NAME" -v "$here/xmpp-client.py:/c.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /c.py "$@"
}
rows() {    # rows USER: mnesia's records keyed by USER (its roster, PEP, private storage, ...)
    "$ENGINE" exec "$NAME" ejabberdctl dump "/opt/ejabberd/database/rows.dump" >/dev/null
    "$ENGINE" exec "$NAME" cat /opt/ejabberd/database/rows.dump |
        grep -E "^\{[a-z_]+,\{?\{<<\"$1\">>" | sed 's/^{\([a-z_]*\),.*/\1/' | sort -u | tr '\n' ' '
}
invites() { # invites USER: mnesia's invitation tokens USER made
    "$ENGINE" exec "$NAME" cat /opt/ejabberd/database/rows.dump |
        awk -v u="<<\"$1\">>" '/^\{invite_token,/ {r=1; s=""} r {s=s $0} r && /\}\.$/ {if (index(s, u)) n++; r=0} END {print n+0}'
}
archived() {    # archived USER: rows of USER's own archive (SQLite, with its WAL)
    rm -rf "$work/db"; mkdir -p "$work/db"
    for f in ejabberd.sqlite ejabberd.sqlite-wal ejabberd.sqlite-shm; do
        "$ENGINE" cp "$NAME:/opt/ejabberd/database/$f" "$work/db/" 2>/dev/null || true
    done
    "$ENGINE" run --rm --network none -v "$work/db:/db:Z" "$PYTHON_IMAGE" python3 -c '
import sqlite3, sys
print(sqlite3.connect("/db/ejabberd.sqlite").execute(
    "select count(*) from archive where username = ?", (sys.argv[1],)).fetchone()[0])' "$1"
}

rm -rf "$state"
menv
check "make env without MUC2: the accounts' auth method alone" \
    grep -qxF "EJABBERD_MACRO_AUTH_METHOD=mnesia" "$state/settings.env"
make -C "$root" --no-print-directory -s certs-selfsigned DOMAIN=$DOMAIN >/dev/null
start
out=$(client guest localhost 5223 $DOMAIN "ann@$DOMAIN" "lobby@conference.$DOMAIN" - 0 plain 2>&1 || true)
check "and the server offers no ANONYMOUS" grep -q "no ANONYMOUS (SASL1 SCRAM-SHA-256 " <<<"$out"

menv MUC2=1
check "make env MUC2=1: the accounts and anonymous logins" \
    grep -qxF "EJABBERD_MACRO_AUTH_METHOD=[mnesia, anonymous]" "$state/settings.env"
start
"$ENGINE" exec "$NAME" ejabberdctl register ann "$DOMAIN" secret-ann >/dev/null
"$ENGINE" exec "$NAME" ejabberdctl register bob "$DOMAIN" secret-bob >/dev/null
client mucroom localhost 5223 "ann@$DOMAIN" secret-ann "lobby@conference.$DOMAIN" ann >/dev/null
channel=-
if "$ENGINE" image inspect "$MUC2_IMAGE" >/dev/null 2>&1; then
    # -turn off: ejabberd's TURN has 3478 in this network namespace
    "$ENGINE" run -d --name "$NAME-muc2" --network "container:$NAME" --env-file "$state/muc2/env" \
        "$MUC2_IMAGE" -data /var/lib/muc2 -turn off >/dev/null
    for _ in $(seq 30); do
        "$ENGINE" logs "$NAME-muc2" 2>&1 | grep -q "connected as muc2.$DOMAIN" && break
        sleep 1
    done
    out=$(client muc2room localhost 5223 "ann@$DOMAIN" secret-ann "muc2.$DOMAIN" hall 2>&1 || true)
    check "ann creates the group room hall on muc2.$DOMAIN" has "created hall@muc2.$DOMAIN"
    channel=hall@muc2.$DOMAIN
else
    echo "skip  the group rooms' channel: no image $MUC2_IMAGE"
fi

client guest localhost 5223 $DOMAIN "ann@$DOMAIN" "lobby@conference.$DOMAIN" "$channel" 15 >"$work/guest.out" 2>&1 &
guest_pid=$!
for _ in $(seq 60); do grep -q '^ready \|Error\|Traceback' "$work/guest.out" && break; sleep 0.5; done
out=$(cat "$work/guest.out")
echo "$out" | sed 's/^/      /'
guest=$(sed -n "s/^ready \([0-9]*\)@$DOMAIN\$/\1/p" <<<"$out")
check "ANONYMOUS is offered beside SCRAM (SASL1)" \
    grep -qx "sasl1: ANONYMOUS SCRAM-SHA-256 SCRAM-SHA-256-PLUS SCRAM-SHA-512 SCRAM-SHA-512-PLUS X-OAUTH2" <<<"$out"
check "a guest gets a random user of 16 digits or more on the domain ($guest)" \
    eval '[ ${#guest} -ge 16 ] && has "guest: $guest@$DOMAIN"'
check "it keeps a roster, PEP, private storage and a vCard as a client would" \
    eval 'has "roster item: result" && has "pep node: result" && has "private storage: result" && has "vcard: result"'
check "it joins a room of conference.$DOMAIN and its message comes back" has "lobby@conference.$DOMAIN message: echoed"
if [ "$channel" != - ]; then
    check "it joins the channel $channel and its message comes back" has "$channel message: echoed"
fi
check "it may not make an account's invitation" has "invite create-account: error forbidden"
check "nor change its password (and so become an account)" has "password change: error not-allowed"
check "nor ask for an upload slot" has "upload slot: error forbidden"
check "nor create a node on pubsub.$DOMAIN" has "pubsub node: error forbidden"
check "nor a room on conference.$DOMAIN" grep -q "^room create: join refused .*Room creation is denied" <<<"$out"
live=$(rows "$guest")
check "while it is connected mnesia holds its rows ($live)" \
    eval 'for t in roster private_storage vcard pubsub_node; do grep -qw $t <<<"$live" || exit 1; done'
check "and its roster invitation" [ "$(invites "$guest")" -ge 1 ]
check "and the archive its message" [ "$(archived "$guest")" -ge 1 ]
wait "$guest_pid" || true
sleep 2
check "after it leaves, mnesia holds nothing of it ($(rows "$guest"))" eval '[ -z "$(rows "$guest")" ]'
check "nor its invitation" [ "$(invites "$guest")" = 0 ]
check "nor the archive" [ "$(archived "$guest")" = 0 ]
check "and its user does not exist" eval '! "$ENGINE" exec "$NAME" ejabberdctl check_account "$guest" "$DOMAIN" >/dev/null 2>&1'

out=$(client login localhost 5223 "bob@$DOMAIN" secret-bob new-secret-bob 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "an account's password login gets a FAST token, which logs in" \
    eval 'has "token: given" && has "token login: bound"'
check "the token's session may not change the password, a password session may" \
    eval 'has "password change from the token'"'"'s session: error not-allowed" && has "password change from a password session: result"'
check "only the new password works then" \
    eval 'has "the old password: refused not-authorized" && has "the new password: accepted"'
out=$(client register localhost 5223 $DOMAIN carol secret-carol 2>&1 || true)
check "in-band registration with the proof of work: carol" has "register carol: result"
out=$(client register localhost 5223 $DOMAIN 1234567890123456 secret-n 2>&1 || true)
check "not a name of the anonymous users' kind" has "register 1234567890123456: error forbidden"
out=$(client register localhost 5223 $DOMAIN 123456789012345 secret-p 2>&1 || true)
check "a shorter number registers (a phone number)" has "register 123456789012345: result"

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
