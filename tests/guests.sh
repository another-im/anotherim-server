#!/usr/bin/env bash
# Guests: anonymous logins on the domain itself (MUX=1), end to end on the
# image with the environment `make env` writes, a real client and, when its
# image is there, the group rooms' component beside the server.
#
#   tests/guests.sh [IMAGE]      `make test-guests`; IMAGE defaults to the Makefile's
#
# Checked: make env MUX=1 gives ejabberd the auth methods mnesia and
# anonymous, make env without it mnesia alone, and a server run so offers no
# ANONYMOUS. With it: ANONYMOUS offered beside SCRAM with the proof of work
# (https://ns.another.im/pow/0, 2 digits: POW_DIFFICULTY=1 and one); a
# login with no answer or a wrong one refused not-authorized "proof of work
# required", with the answer accepted; a guest gets a random user on the
# domain, guest-<16 hex> (anonymous_username; the ACL anonymous matches
# it); it leaves data behind
# as a client would (a roster item, PEP, private storage, a vCard, an
# archived note to itself), joins a room of conference.<domain> and, with
# the component's image (MUX_IMAGE), a channel of mux.<domain> and its
# message comes back from each; the fence (mod_guests) refuses it
# not-allowed a message and a subscription to ann, a message to
# victim@example.org (and no s2s connection is started), one to the Matrix
# gateway, iqs to telegram., delta. and people.<domain>, a push enable and
# the domain's TURN (XEP-0215), and ann's archive holds nothing of it; it
# may not create an account's invitation (the fence, by the session), change its password,
# schedule a message (mod_schedule, either namespace), ask for an upload slot, create a node
# on pubsub.<domain> nor a room on conference.<domain>. While it is
# connected, mnesia and the archive hold its rows; after it leaves, none
# (ejabberd-sasl-anonymous.patch), its account does not exist and its
# roster invitation is gone. A guest whose server is killed (SIGKILL)
# under it leaves its rows; at the next start mod_guests' sweep removes
# them. Over SASL2 with Bind 2 (a stream that names no user is offered
# the mechanisms of SASL there): without the proof or with a wrong one refused as
# over SASL, with it a guest-<16 hex> bound inline that asked for a FAST
# token and a SCRAM upgrade and got neither, and a guest of the same rights
# that leaves nothing behind; a stream that names an account is offered its
# SCRAM as before, and one that names none crashes no hook. Last, logins
# from one address past 20 in a minute are refused
# temporary-auth-failure. The accounts as before: a password login gets
# a FAST token, the token logs in and may not change the password, a
# password session may; in-band registration with the proof of work works
# and refuses a name starting with guest- (a guest's, or any other) and one
# of the release's guests' kind (16 digits or more), as ejabberdctl
# register does (mod_guests' check_register_user).
# Exit status 0 when every check holds; KEEP=1 leaves the containers behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
MUX_IMAGE=${MUX_IMAGE:-dev.another.im/another-im/mux:latest}
DOMAIN=guests.test
IP=192.0.2.9
NAME=anotherim-server-guests-test-$$
state=$root/state/$DOMAIN
work=$(mktemp -d)
fail=0

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME $NAME-mux, $work"; else
        "$ENGINE" rm -f "$NAME-mux" >/dev/null 2>&1 || true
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
        REGISTRATION_TIMEOUT=infinity MUX_IMAGE="$MUX_IMAGE" "$@" >/dev/null 2>&1
}
start() {   # start: the server with the environment make env wrote
    "$ENGINE" rm -f "$NAME-mux" "$NAME" >/dev/null 2>&1 || true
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
from_guest() {  # from_guest USER GUEST: rows of USER's archive with GUEST
    rm -rf "$work/db"; mkdir -p "$work/db"
    for f in ejabberd.sqlite ejabberd.sqlite-wal ejabberd.sqlite-shm; do
        "$ENGINE" cp "$NAME:/opt/ejabberd/database/$f" "$work/db/" 2>/dev/null || true
    done
    "$ENGINE" run --rm --network none -v "$work/db:/db:Z" "$PYTHON_IMAGE" python3 -c '
import sqlite3, sys
print(sqlite3.connect("/db/ejabberd.sqlite").execute(
    "select count(*) from archive where username = ? and bare_peer like ?", (sys.argv[1], sys.argv[2] + "@%")).fetchone()[0])' "$1" "$2"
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
check "make env without MUX: the accounts' auth method alone" \
    grep -qxF "EJABBERD_MACRO_AUTH_METHOD=mnesia" "$state/settings.env"
make -C "$root" --no-print-directory -s certs-selfsigned DOMAIN=$DOMAIN >/dev/null
start
out=$(client guest localhost 5223 $DOMAIN "ann@$DOMAIN" "lobby@conference.$DOMAIN" - 0 plain 2>&1 || true)
check "and the server offers no ANONYMOUS" grep -q "no ANONYMOUS (SASL1 SCRAM-SHA-256 " <<<"$out"

menv MUX=1
check "make env MUX=1: the accounts and anonymous logins" \
    grep -qxF "EJABBERD_MACRO_AUTH_METHOD=[mnesia, anonymous]" "$state/settings.env"
check "and the group rooms' guests' web app for mux -web (MUX_WEB)" \
    grep -qxF "MUX_WEB=https://web.$DOMAIN/" "$state/mux/env"
start
"$ENGINE" exec "$NAME" ejabberdctl register ann "$DOMAIN" secret-ann >/dev/null
"$ENGINE" exec "$NAME" ejabberdctl register bob "$DOMAIN" secret-bob >/dev/null
client mucroom localhost 5223 "ann@$DOMAIN" secret-ann "lobby@conference.$DOMAIN" ann >/dev/null
channel=-
if "$ENGINE" image inspect "$MUX_IMAGE" >/dev/null 2>&1; then
    # -turn off: ejabberd's TURN has 3478 in this network namespace
    # a tmpfs for its store: the image's own volume is /var/lib/mux (the muc2
    # images' /var/lib/muc2), and a directory it cannot make is a usage error
    "$ENGINE" run -d --name "$NAME-mux" --network "container:$NAME" --env-file "$state/mux/env" \
        --tmpfs /var/lib/mux:rw,mode=1777 "$MUX_IMAGE" -data /var/lib/mux -turn off >/dev/null
    for _ in $(seq 30); do
        "$ENGINE" logs "$NAME-mux" 2>&1 | grep -q "connected as mux.$DOMAIN" && break
        sleep 1
    done
    out=$(client muxroom localhost 5223 "ann@$DOMAIN" secret-ann "mux.$DOMAIN" hall 2>&1 || true)
    check "ann creates the group room hall on mux.$DOMAIN" has "created hall@mux.$DOMAIN"
    channel=hall@mux.$DOMAIN
else
    echo "skip  the group rooms' channel: no image $MUX_IMAGE"
fi

out=$(client anon localhost 5223 $DOMAIN nopow 2>&1 || true)
check "an anonymous login without the proof of work is refused" \
    has "anonymous: refused not-authorized (proof of work required)"
out=$(client anon localhost 5223 $DOMAIN wrong 2>&1 || true)
check "and with a wrong one" has "anonymous: refused not-authorized (proof of work required)"
out=$(client anon localhost 5223 $DOMAIN pow 2>&1 || true)
check "with it, accepted" eval 'has "pow offered: yes" && has "anonymous: accepted"'

client guest localhost 5223 $DOMAIN "ann@$DOMAIN" "lobby@conference.$DOMAIN" "$channel" 15 >"$work/guest.out" 2>&1 &
guest_pid=$!
for _ in $(seq 60); do grep -q '^ready \|Error\|Traceback' "$work/guest.out" && break; sleep 0.5; done
out=$(cat "$work/guest.out")
echo "$out" | sed 's/^/      /'
guest=$(sed -n "s/^ready \([^@]*\)@$DOMAIN\$/\1/p" <<<"$out")
check "ANONYMOUS is offered beside SCRAM (SASL1)" \
    grep -qx "sasl1: ANONYMOUS SCRAM-SHA-256 SCRAM-SHA-256-PLUS SCRAM-SHA-512 SCRAM-SHA-512-PLUS X-OAUTH2" <<<"$out"
check "the features ask a proof of work of 2 hex digits" has "pow: 2 digits"
check "a guest gets a random user guest-<16 hex> on the domain ($guest)" \
    eval 'grep -qxE "guest-[0-9a-f]{16}" <<<"$guest" && has "guest: $guest@$DOMAIN"'
check "it keeps a roster, PEP, private storage and a vCard as a client would" \
    eval 'has "roster item: result" && has "pep node: result" && has "private storage: result" && has "vcard: result"'
check "it joins a room of conference.$DOMAIN and its message comes back" has "lobby@conference.$DOMAIN message: echoed"
if [ "$channel" != - ]; then
    check "it joins the channel $channel and its message comes back" has "$channel message: echoed"
fi
check "the fence refuses its message to ann" has "fence message to ann@$DOMAIN: error not-allowed"
check "and its subscription to her" has "fence subscription to ann@$DOMAIN: error not-allowed"
check "a message to another server" has "fence message to victim@example.org: error not-allowed"
check "one to the Matrix gateway" has "fence message to bob%example.org@matrix.$DOMAIN: error not-allowed"
check "the gateways and the directory" \
    eval 'for c in telegram delta people; do has "fence iq to $c.$DOMAIN: error not-allowed" || exit 1; done'
check "and a push enable" has "fence push enable: error not-allowed"
check "and TURN (the external services; by the session, not the name)" has "fence external services: error not-allowed"
check "no s2s connection was started" eval '! "$ENGINE" logs "$NAME" 2>&1 | grep -q "Outbound s2s connection started"'
check "ann's archive holds nothing of the guest" [ "$(from_guest ann "$guest")" = 0 ]
check "it may not make an account's invitation (the fence, by the session)" has "invite create-account: error not-allowed"
check "nor change its password (and so become an account)" has "password change: error not-allowed"
check "nor schedule a message (sent later as it, to anyone), in either namespace" \
    eval 'has "schedule to ann@$DOMAIN: error not-allowed" && has "schedule (old namespace) to victim@example.org: error not-allowed"'
check "nor ask for an upload slot (the fence first, then the ACL)" has "upload slot: error not-allowed"
check "nor create a node on pubsub.$DOMAIN (the same)" has "pubsub node: error not-allowed"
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

# SASL2 (XEP-0388) with Bind 2 on a stream that names no user
# (xmpp-sasl2-anonymous.patch): the proof of work holds there too, a guest
# gets no FAST token nor a SCRAM upgrade (ejabberd-sasl2-anonymous.patch)
out=$(client anon2 localhost 5223 $DOMAIN nopow 2>&1 || true)
check "SASL2: an anonymous login without the proof of work is refused" \
    has "anonymous2: refused not-authorized (proof of work required)"
out=$(client anon2 localhost 5223 $DOMAIN wrong 2>&1 || true)
check "and with a wrong one" has "anonymous2: refused not-authorized (proof of work required)"
out=$(client anon2 localhost 5223 $DOMAIN pow 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "a stream that names no user is offered SASL2 with the mechanisms of SASL, ANONYMOUS and SCRAM among them, the proof of work beside it" \
    eval 'sasl2=$(sed -n "s/^sasl2: //p" <<<"$out"); [ -n "$sasl2" ] && has "sasl1: $sasl2" && grep -qw ANONYMOUS <<<"$sasl2" && grep -qw SCRAM-SHA-256 <<<"$sasl2" && has "pow offered: yes"'
check "and no FAST nor SCRAM upgrade" eval 'has "fast offered: no" && has "upgrades offered: none"'
check "with the proof, a guest guest-<16 hex> logs in and binds inline (Bind 2)" \
    eval 'has "anonymous2: accepted" && grep -qxE "guest: guest-[0-9a-f]{16}@$DOMAIN/.+" <<<"$out" && has "bind2: bound" && has "roster: result"'
check "it asked for a FAST token and a SCRAM upgrade and got neither" has "token: none"
client guest localhost 5223 $DOMAIN "ann@$DOMAIN" "lobby@conference.$DOMAIN" - 2 sasl2 >"$work/guest2.out" 2>&1 || true
out=$(cat "$work/guest2.out")
guest2=$(sed -n "s/^ready \([^@]*\)@$DOMAIN\$/\1/p" <<<"$out")
check "a SASL2 guest ($guest2) joins the room and its message comes back" \
    eval 'grep -qxE "guest-[0-9a-f]{16}" <<<"$guest2" && has "token: none" && has "lobby@conference.$DOMAIN message: echoed"'
check "the fence holds for it" \
    eval 'has "fence message to ann@$DOMAIN: error not-allowed" && has "fence push enable: error not-allowed" && has "password change: error not-allowed"'
sleep 2
check "after it leaves, nothing of it stays and its user does not exist" \
    eval '[ -z "$(rows "$guest2")" ] && [ "$(archived "$guest2")" = 0 ] && ! "$ENGINE" exec "$NAME" ejabberdctl check_account "$guest2" "$DOMAIN" >/dev/null 2>&1'
out=$(client sasl2offer localhost 5223 "ann@$DOMAIN" 2>&1 || true)
check "a stream that names an account is offered SASL2 with its SCRAM as before" grep -q "^sasl2: .*SCRAM-SHA-256" <<<"$out"
out=$(client nouser2 localhost 5223 "ann@$DOMAIN" secret-ann 2>&1 || true)
check "an account logs in over SASL2 on a stream that names no user (as Gajim), bound by Bind 2" \
    eval 'grep -qE "^nouser2: accepted ann@$DOMAIN/" <<<"$out" && has "bind2: bound" && has "roster: result"'
out=$(client nouser2 localhost 5223 "ann@$DOMAIN" wrong-ann 2>&1 || true)
check "and a wrong password is refused there" grep -q "^nouser2: refused" <<<"$out"
out=$(client sasl2offer localhost 5223 "nobody@$DOMAIN" 2>&1 || true)
check "one that names no account crashes no hook (mod_scram_upgrade)" \
    eval 'grep -q "^sasl2: " <<<"$out" && ! "$ENGINE" logs "$NAME" 2>&1 | grep -q "c2s_inline_features"'

# a guest whose server is killed under it, then the sweep at the next start
client guest localhost 5223 $DOMAIN "ann@$DOMAIN" "lobby@conference.$DOMAIN" - 120 plain >"$work/crash.out" 2>&1 &
crash_pid=$!
for _ in $(seq 60); do grep -q '^ready \|Error\|Traceback' "$work/crash.out" && break; sleep 0.5; done
crashed=$(sed -n "s/^ready \([^@]*\)@$DOMAIN\$/\1/p" "$work/crash.out")
before=$(rows "$crashed")
"$ENGINE" kill --signal KILL "$NAME" >/dev/null
wait "$crash_pid" 2>/dev/null || true
"$ENGINE" start "$NAME" >/dev/null
for _ in $(seq 60); do "$ENGINE" exec "$NAME" ejabberdctl status >/dev/null 2>&1 && break; sleep 1; done
for _ in $(seq 30); do
    "$ENGINE" logs "$NAME" 2>&1 | grep -q "Removed [0-9]* guests of $DOMAIN" && break
    sleep 1
done
check "a guest killed with its server leaves rows ($before)" eval 'grep -qw roster <<<"$before"'
check "the next start sweeps them" eval '"$ENGINE" logs "$NAME" 2>&1 | grep -q "Removed 1 guests of $DOMAIN that a stop or crash left behind" && [ -z "$(rows "$crashed")" ]'
check "and keeps the accounts" eval '"$ENGINE" exec "$NAME" ejabberdctl check_account ann "$DOMAIN"'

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
out=$(client register localhost 5223 $DOMAIN guest-7fa598d93c1e04b2 secret-g 2>&1 || true)
check "not a guest's name" grep -q "^register guest-7fa598d93c1e04b2: error forbidden" <<<"$out"
out=$(client register localhost 5223 $DOMAIN guest-carol secret-g 2>&1 || true)
check "nor any other starting with guest-" grep -q "^register guest-carol: error forbidden" <<<"$out"
check "nor by hand: ejabberdctl register refuses them too (mod_guests, whatever the path)" \
    eval '! "$ENGINE" exec "$NAME" ejabberdctl register guest-0123456789abcdef "$DOMAIN" secret-g >/dev/null 2>&1 &&
          ! "$ENGINE" exec "$NAME" ejabberdctl check_account guest-0123456789abcdef "$DOMAIN" >/dev/null 2>&1 &&
          ! "$ENGINE" exec "$NAME" ejabberdctl register guest-dave "$DOMAIN" secret-g >/dev/null 2>&1'
out=$(client register localhost 5223 $DOMAIN 1234567890123456 secret-n 2>&1 || true)
check "nor a name of the release's guests' kind (16 digits)" grep -q "^register 1234567890123456: error forbidden" <<<"$out"
check "nor by hand" \
    eval '! "$ENGINE" exec "$NAME" ejabberdctl register 1234567890123457 "$DOMAIN" secret-n >/dev/null 2>&1 &&
          ! "$ENGINE" exec "$NAME" ejabberdctl check_account 1234567890123457 "$DOMAIN" >/dev/null 2>&1'
out=$(client register localhost 5223 $DOMAIN guestbook secret-b 2>&1 || true)
check "guestbook registers (not the prefix)" has "register guestbook: result"
out=$(client register localhost 5223 $DOMAIN 123456789012345 secret-p 2>&1 || true)
check "a shorter number registers (a phone number)" has "register 123456789012345: result"

# last, as it uses up this address's logins for the minute
out=$(client anonflood localhost 5223 $DOMAIN 25 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "anonymous logins from one address past 20 a minute are refused" \
    eval 'grep -q "refused [1-9]" <<<"$out" && has "first refusal: temporary-auth-failure (too many guests from this address, try again later)"'

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
