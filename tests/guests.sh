#!/usr/bin/env bash
# Guests: anonymous logins on the domain itself (ENABLE_GUESTS=1), end to end on the
# image with the environment `make env` writes, a real client and the
# group rooms' component (MUX_IMAGE), whose rooms they are for.
#
#   tests/guests.sh [IMAGE]      `make test-guests`; IMAGE defaults to the Makefile's
#
# Checked: make env ENABLE_GUESTS=1 gives ejabberd the auth methods sql and
# anonymous, make env without it sql alone, and a server run so offers no
# ANONYMOUS. With it: ANONYMOUS offered beside SCRAM with the proof of work
# (https://ns.another.im/pow/0, 1 digit: CAPTCHA_DIFFICULTY=1's); a
# login with no answer or a wrong one refused not-authorized "proof of work
# required", with the answer accepted; a guest gets a random user on the
# domain, ejabberd's own random name, digits alone, 16 or more (the ACL
# anonymous is ejabberd's anonymous_user rule, by the session); it leaves data behind
# as a client would (a roster item, PEP, private storage, a vCard, an
# archived note to itself), joins a room of conference.<domain> and its
# message comes back; the fence (mod_guests) refuses it
# not-allowed a message and a subscription to ann, a message to
# victim@example.org (and no s2s connection is started), one to the Matrix
# gateway, iqs to telegram. and delta.<domain>, a push enable and
# the domain's TURN (XEP-0215), and ann's archive holds nothing of it; it
# may not create an account's invitation (the fence, by the session), change its password,
# ask for an upload slot, create a node
# on pubsub.<domain> nor a room on conference.<domain>. While it is
# connected, PostgreSQL holds its rows (the archive's too); after it leaves, none
# (upstream since #4667), its account does not exist and its
# roster invitation is gone. A guest whose server is killed (SIGKILL)
# under it leaves its rows; at the next start mod_guests' sweep removes
# them. Over SASL2 with Bind 2 (a stream that names no user is offered
# the mechanisms of SASL there): without the proof or with a wrong one refused as
# over SASL, with it a guest of that name bound inline that asked for a FAST
# token and a SCRAM upgrade and got neither, and a guest of the same rights
# that leaves nothing behind; a stream that names an account is offered its
# SCRAM as before, and one that names none crashes no hook. Last, logins
# from one address past 20 in a minute are refused
# temporary-auth-failure. The accounts as before: a password login gets
# a FAST token, the token logs in and may not change the password, a
# password session may; in-band registration with the proof of work works
# and refuses a name of the guests' kind (16 digits or more), as
# ejabberdctl register does (mod_guests' check_register_user); a name
# starting with guest- is any account's (the guests are not named so).
# Exit status 0 when every check holds; KEEP=1 leaves the containers behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
MUX_IMAGE=${MUX_IMAGE:-dev.another.im/another-im/mux:0.4-rc5}
DOMAIN=guests.test
IP=192.0.2.9
NAME=anotherim-server-guests-test-$$
state=$root/state/$DOMAIN
work=$(mktemp -d)

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME $NAME-mux $NAME-pg, $work"; else
        "$ENGINE" rm -fv "$NAME-mux" >/dev/null 2>&1 || true
        "$ENGINE" rm -fv "$NAME" >/dev/null 2>&1 || true
        "$ENGINE" rm -fv "$NAME-pg" >/dev/null 2>&1 || true
        rm -rf "$work" "$state"
    fi
}
on_exit cleanup

menv() {    # menv SETTING...: make env for the test domain
    make_env MUX_IMAGE="$MUX_IMAGE" "$@" 2>/dev/null
}
start() {   # start: the server with the environment make env wrote, afresh
    [ -z "$("$ENGINE" ps -q --filter "name=^$NAME\$")" ] || hooks_whole "$ENGINE" exec "$NAME"
    "$ENGINE" rm -fv "$NAME-mux" "$NAME" >/dev/null 2>&1 || true
    start_server
}
# the tables of PostgreSQL that hold a user's rows (ejabberd's, all made at start)
user_tables="users last rosterusers rostergroups roster_version private_storage vcard vcard_search
    privacy_list spool archive archive_prefs push_session auth_fast_tokens invite_token"
rows() {    # rows USER: the tables with rows of USER (its roster, PEP, private storage, ...)
    local q="select 'pubsub_node' where exists (select 1 from pubsub_node where host = '$1@$DOMAIN')" t
    for t in $user_tables; do q="$q union select '$t' where exists (select 1 from $t where username = '$1')"; done
    sql "select coalesce(string_agg(t, ' ' order by t), '') from ($q) as x(t)"
}
invites() { # invites USER: the invitation tokens USER made
    sql "select count(*) from invite_token where username = '$1'"
}
from_guest() {  # from_guest USER GUEST: rows of USER's archive with GUEST
    sql "select count(*) from archive where username = '$1' and bare_peer like '$2@%'"
}
archived() {    # archived USER: rows of USER's own archive
    sql "select count(*) from archive where username = '$1'"
}

rm -rf "$state"
menv
check "make env without WITH_MUX=yes: the accounts' auth method alone" \
    grep -qxF "EJABBERD_MACRO_AUTH_METHOD=sql" "$state/settings.env"
make -C "$root" --no-print-directory -s certs-selfsigned DOMAIN=$DOMAIN >/dev/null
start
out=$(client guest localhost 5223 $DOMAIN "ann@$DOMAIN" "lobby@conference.$DOMAIN" - 0 plain 2>&1 || true)
check "and the server offers no ANONYMOUS" grep -q "no ANONYMOUS (SASL1 SCRAM-SHA-1 " <<<"$out"

menv WITH_MUX=yes
check "make env WITH_MUX=yes: the accounts alone, and no web app for guests" \
    eval 'grep -qxF "EJABBERD_MACRO_AUTH_METHOD=sql" "$state/settings.env" && grep -qx "MUX_WEB=" "$state/mux/env"'
menv ENABLE_GUESTS=1
check "make env ENABLE_GUESTS=1: the accounts and anonymous logins" \
    grep -qxF "EJABBERD_MACRO_AUTH_METHOD=[sql, anonymous]" "$state/settings.env"
check "and the group rooms' guests' web app for mux -web (MUX_WEB)" \
    grep -qxF "MUX_WEB=https://web.$DOMAIN/" "$state/mux/env"
start
ctl register ann "$DOMAIN" secret-ann >/dev/null
ctl register bob "$DOMAIN" secret-bob >/dev/null
# -turn off: ejabberd's TURN has 3478 in this network namespace
# a tmpfs for its store: the image's own volume is /var/lib/mux, and a
# directory it cannot make is a usage error
"$ENGINE" run -d --log-driver "$RIG_LOG" --name "$NAME-mux" --network "container:$NAME" --env-file "$state/mux/env" \
    --tmpfs /var/lib/mux:rw,mode=1777 "$MUX_IMAGE" -data /var/lib/mux -turn off >/dev/null
joined() { "$ENGINE" logs "$NAME-mux" 2>&1 | grep "connected as conference.$DOMAIN" >/dev/null; }
wait_for 30 joined || true
out=$(client muxroom localhost 5223 "ann@$DOMAIN" secret-ann "conference.$DOMAIN" lobby 2>&1 || true)
check "ann makes the room lobby on conference.$DOMAIN" has "created lobby@conference.$DOMAIN"

out=$(client anon localhost 5223 $DOMAIN nopow 2>&1 || true)
check "an anonymous login without the proof of work is refused" \
    has "anonymous: refused not-authorized (proof of work required)"
out=$(client anon localhost 5223 $DOMAIN wrong 2>&1 || true)
check "and with a wrong one" has "anonymous: refused not-authorized (proof of work required)"
out=$(client anon localhost 5223 $DOMAIN pow 2>&1 || true)
check "with it, accepted" eval 'has "pow offered: yes" && has "anonymous: accepted"'

# Whether the server's log has it. Read to the end: under pipefail grep -q,
# which leaves at the first match, fails the pipe, and `!` made that an ok.
logged() { "$ENGINE" logs "$NAME" 2>&1 | grep -F -- "$1" >/dev/null; }

client guest localhost 5223 $DOMAIN "ann@$DOMAIN" "lobby@conference.$DOMAIN" - 15 >"$work/guest.out" 2>&1 &
guest_pid=$!
for _ in $(seq 60); do grep -q '^ready \|Error\|Traceback' "$work/guest.out" && break; sleep 0.5; done
out=$(cat "$work/guest.out")
echo "$out" | sed 's/^/      /'
guest=$(sed -n "s/^ready \([^@]*\)@$DOMAIN\$/\1/p" <<<"$out")
check "ANONYMOUS is offered beside SCRAM (SASL1)" \
    grep -qx "sasl1: ANONYMOUS SCRAM-SHA-1 SCRAM-SHA-1-PLUS SCRAM-SHA-256 SCRAM-SHA-256-PLUS SCRAM-SHA-512 SCRAM-SHA-512-PLUS X-OAUTH2" <<<"$out"
check "the features ask a proof of work of 1 hex digit" has "pow: 1 digits"
check "a guest gets a random user of 16 or more digits on the domain ($guest)" \
    eval 'grep -qxE "[0-9]{16,}" <<<"$guest" && has "guest: $guest@$DOMAIN"'
check "it keeps a roster, PEP, private storage and a vCard as a client would" \
    eval 'has "roster item: result" && has "pep node: result" && has "private storage: result" && has "vcard: result"'
check "it joins a room of conference.$DOMAIN and its message comes back" has "lobby@conference.$DOMAIN message: echoed"
check "the fence refuses its message to ann" has "fence message to ann@$DOMAIN: error not-allowed"
check "and its subscription to her" has "fence subscription to ann@$DOMAIN: error not-allowed"
check "a message to another server" has "fence message to victim@example.org: error not-allowed"
check "one to the Matrix gateway" has "fence message to bob%example.org@matrix.$DOMAIN: error not-allowed"
check "the gateways" \
    eval 'for c in telegram delta; do has "fence iq to $c.$DOMAIN: error not-allowed" || exit 1; done'
check "and a push enable" has "fence push enable: error not-allowed"
check "and TURN (the external services; by the session, not the name)" has "fence external services: error not-allowed"
check "no s2s connection was started" eval '! logged "Outbound s2s connection started"'
check "ann's archive holds nothing of the guest" [ "$(from_guest ann "$guest")" = 0 ]
check "it may not make an account's invitation (the fence, by the session)" has "invite create-account: error not-allowed"
check "nor change its password (and so become an account)" has "password change: error not-allowed"
check "nor ask for an upload slot (the fence first, then the ACL)" has "upload slot: error not-allowed"
check "nor create a node on pubsub.$DOMAIN (the same)" has "pubsub node: error not-allowed"
check "nor a room on conference.$DOMAIN" grep -q "^room create: join refused .*Guests may not create rooms" <<<"$out"
live=$(rows "$guest")
check "while it is connected PostgreSQL holds its rows ($live)" \
    eval 'for t in rosterusers private_storage vcard pubsub_node; do grep -qw $t <<<"$live" || exit 1; done'
check "and its roster invitation" [ "$(invites "$guest")" -ge 1 ]
check "and the archive its message" [ "$(archived "$guest")" -ge 1 ]
wait "$guest_pid" || true
sleep 2
check "after it leaves, PostgreSQL holds nothing of it ($(rows "$guest"))" eval '[ -z "$(rows "$guest")" ]'
check "nor its invitation" [ "$(invites "$guest")" = 0 ]
check "nor the archive" [ "$(archived "$guest")" = 0 ]
check "and its user does not exist" eval '! ctl check_account "$guest" "$DOMAIN" >/dev/null 2>&1'

# SASL2 (XEP-0388) with Bind 2 on a stream that names no
# user: the proof of work holds there too, a guest gets no FAST token nor a
# SCRAM upgrade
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
check "with the proof, a guest (16 or more digits) logs in and binds inline (Bind 2)" \
    eval 'has "anonymous2: accepted" && grep -qxE "guest: [0-9]{16,}@$DOMAIN/.+" <<<"$out" && has "bind2: bound" && has "roster: result"'
check "it asked for a FAST token and a SCRAM upgrade and got neither" has "token: none"
# the same over the WebSocket, where SASL2 is offered too
out=$(client anon2 wss:/websocket@localhost 5443 $DOMAIN nopow 2>&1 || true)
check "over the WebSocket: refused without the proof of work" \
    has "anonymous2: refused not-authorized (proof of work required)"
out=$(client anon2 wss:/websocket@localhost 5443 $DOMAIN pow 2>&1 || true)
check "with it a guest gets in, without a token" has "pow offered: yes" "fast offered: no" "anonymous2: accepted" "token: none"
client guest localhost 5223 $DOMAIN "ann@$DOMAIN" "lobby@conference.$DOMAIN" - 2 sasl2 >"$work/guest2.out" 2>&1 || true
out=$(cat "$work/guest2.out")
guest2=$(sed -n "s/^ready \([^@]*\)@$DOMAIN\$/\1/p" <<<"$out")
check "a SASL2 guest ($guest2) joins the room and its message comes back" \
    eval 'grep -qxE "[0-9]{16,}" <<<"$guest2" && has "token: none" && has "lobby@conference.$DOMAIN message: echoed"'
check "the fence holds for it" \
    eval 'has "fence message to ann@$DOMAIN: error not-allowed" && has "fence push enable: error not-allowed" && has "password change: error not-allowed"'
sleep 2
check "after it leaves, nothing of it stays and its user does not exist" \
    eval '[ -z "$(rows "$guest2")" ] && [ "$(archived "$guest2")" = 0 ] && ! ctl check_account "$guest2" "$DOMAIN" >/dev/null 2>&1'
out=$(client sasl2offer localhost 5223 "ann@$DOMAIN" 2>&1 || true)
check "a stream that names an account is offered SASL2 with its SCRAM as before" grep -q "^sasl2: .*SCRAM-SHA-256" <<<"$out"
out=$(client nouser2 localhost 5223 "ann@$DOMAIN" secret-ann 2>&1 || true)
check "an account logs in over SASL2 on a stream that names no user (as Gajim), bound by Bind 2" \
    eval 'grep -qE "^nouser2: accepted ann@$DOMAIN/" <<<"$out" && has "bind2: bound" && has "roster: result"'
out=$(client nouser2 localhost 5223 "ann@$DOMAIN" wrong-ann 2>&1 || true)
check "and a wrong password is refused there" grep -q "^nouser2: refused" <<<"$out"
out=$(client sasl2offer localhost 5223 "nobody@$DOMAIN" 2>&1 || true)
check "one that names no account crashes no hook (mod_scram_upgrade)" \
    eval 'grep -q "^sasl2: " <<<"$out" && ! logged "c2s_inline_features"'

# a guest whose server is killed under it, then the sweep at the next start
client guest localhost 5223 $DOMAIN "ann@$DOMAIN" "lobby@conference.$DOMAIN" - 120 plain >"$work/crash.out" 2>&1 &
crash_pid=$!
for _ in $(seq 60); do grep -q '^ready \|Error\|Traceback' "$work/crash.out" && break; sleep 0.5; done
crashed=$(sed -n "s/^ready \([^@]*\)@$DOMAIN\$/\1/p" "$work/crash.out")
before=$(rows "$crashed")
# the group rooms' box goes first, as it would with the server's network
# namespace (PostgreSQL's here): its voice server would take 3478 meanwhile
"$ENGINE" rm -fv "$NAME-mux" >/dev/null 2>&1 || true
"$ENGINE" kill --signal KILL "$NAME" >/dev/null
wait "$crash_pid" 2>/dev/null || true
"$ENGINE" start "$NAME" >/dev/null
wait_for 60 ctl status >/dev/null 2>&1 || true
for _ in $(seq 30); do
    "$ENGINE" logs "$NAME" 2>&1 | grep "Removed [0-9]* guests of $DOMAIN" >/dev/null && break
    sleep 1
done
check "a guest killed with its server leaves rows ($before)" eval 'grep -qw rosterusers <<<"$before"'
check "the next start sweeps them" eval '"$ENGINE" logs "$NAME" 2>&1 | grep "Removed 1 guests of $DOMAIN that a stop or crash left behind" >/dev/null && [ -z "$(rows "$crashed")" ]'
echo "      $("$ENGINE" logs "$NAME" 2>&1 | grep -o "Removed [0-9]* guests.*" | xargs); rows of the guest left: $(rows "$crashed")"
check "and keeps the accounts" eval 'ctl check_account ann "$DOMAIN"'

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
out=$(client register localhost 5223 $DOMAIN guest-carol secret-g 2>&1 || true)
check "a name starting with guest- is any account's (the guests are not named so)" has "register guest-carol: result"
out=$(client register localhost 5223 $DOMAIN 1234567890123456 secret-n 2>&1 || true)
check "not a guest's name (16 digits or more)" grep -q "^register 1234567890123456: error forbidden" <<<"$out"
check "nor by hand: ejabberdctl register refuses it too (mod_guests, whatever the path)" \
    eval '! ctl register 1234567890123457 "$DOMAIN" secret-n >/dev/null 2>&1 &&
          ! ctl check_account 1234567890123457 "$DOMAIN" >/dev/null 2>&1'
out=$(client register localhost 5223 $DOMAIN guestbook secret-b 2>&1 || true)
check "guestbook registers (not the prefix)" has "register guestbook: result"
out=$(client register localhost 5223 $DOMAIN 123456789012345 secret-p 2>&1 || true)
check "a shorter number registers (a phone number)" has "register 123456789012345: result"

# last, as it uses up this address's logins for the minute: the clock's, so all of them within one
s=$(($(date +%s) % 60)); [ $s -lt 5 ] || sleep $((61 - s))
out=$(client anonflood localhost 5223 $DOMAIN 25 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "anonymous logins from one address past 20 a minute are refused" \
    eval 'grep -q "refused [1-9]" <<<"$out" && has "first refusal: temporary-auth-failure (too many guests from this address, try again later)"'
hooks_whole "$ENGINE" exec "$NAME"

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
