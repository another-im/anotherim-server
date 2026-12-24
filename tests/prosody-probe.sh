#!/usr/bin/env bash
# Does an account exist? What a component without privileges learns from a
# Prosody, and what each question leaves behind or wakes: the measure the
# gateways' account probe stands on. Run on a deployment that
# tests/prosody-combos.sh left up (KEEP=1; its combination is the one
# measured), with the same COMPOSE_PROJECT_NAME.
#
#   KEEP=1 tests/prosody-combos.sh cloud_notify none && tests/prosody-probe.sh
#
# The component probe.<domain> asks nine addresses: an account online, two
# whose phones hibernate (XEP-0198) with push enabled (as another.im's app
# registers, and as any app does), two logged out with push enabled, one
# logged out without push, one that never logged in, one deleted, and one
# nobody has. Each gets, four seconds apart and from a sender of its own:
# a chat message with no body and no-store, one with nothing in it, one
# with store, the stock iqs (disco#info, vcard-temp, last activity, ping,
# a PEP node that is not there), a presence probe, a subscription request
# (taken back after), and last a message with a body, as the control.
# Printed: every answer; what lies in the offline store and the archive by
# sender; the roster's pending requests; the pushes apushd got, by time.
# Nothing is judged here but what the probe is meant to hold: no row, and
# an error for nobody alone. On Prosody 13.0 the first FAILS and is
# Prosody's: mod_offline stores every message for an account without a
# session, whatever its hints (round-notes of 2026-12-24, finding P1).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
DOMAIN=${COMBO_DOMAIN:-combos.test}
state=$root/state/$DOMAIN
export COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME:-anotherim-prosody-combos}
cd "$root"
compose() { COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):tests/compose.prosody.yaml:$state/combo.yaml \
    $COMPOSE --env-file "$state/compose.env" "$@"; }
pctl() { compose exec -T prosody prosodyctl "$@"; }
net="container:$(compose ps -q prosody)"
c() { local cmd=$1; shift; xmpp_client "$net" "$cmd" localhost 5223 "$@" 2>&1 || true; }
sql() { compose exec -T postgres psql -qAt -U prosody -c "$1"; }
fp() { printf '#%s' "$(printf %s "$1" | sha256sum | cut -c1-8)"; }
r=$(date +%M%S)
PUB=B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw=
targets="on$r hiba$r hibp$r offa$r offp$r out$r never$r gone$r ghost$r"
for u in on$r hiba$r hibp$r offa$r offp$r out$r never$r gone$r; do pctl register $u $DOMAIN secret-$u >/dev/null 2>&1; done
en() { c fenable $1@$DOMAIN secret-$1 push.$DOMAIN tok-$1 "$2" pushModule=demo "${@:3}" | head -1; }
echo "      hiba: $(en hiba$r hibernate "apushEncryptionPublicKey=$PUB" apushCalls=also apushRead=1), hibp: $(en hibp$r hibernate), offa: $(en offa$r offline "apushEncryptionPublicKey=$PUB" apushCalls=also apushRead=1), offp: $(en offp$r offline)"
c recv out$r@$DOMAIN secret-out$r 1 >/dev/null
c recv gone$r@$DOMAIN secret-gone$r 1 >/dev/null
pctl deluser gone$r@$DOMAIN >/dev/null 2>&1 || pctl shell "user:delete('gone$r@$DOMAIN')" >/dev/null 2>&1 || true
c idle on$r@$DOMAIN secret-on$r answer 150 > "$state/probe-on.log" 2>&1 &
wait_for 40 grep -q '^present' "$state/probe-on.log" || true
t0=$(date -u +%FT%TZ)
"$ENGINE" run --rm --network "$net" "$PYTHON_IMAGE" python3 -u -c '
import hashlib, re, socket, sys, time
domain, targets = sys.argv[1], sys.argv[2].split()
comp = "probe." + domain
s = socket.create_connection(("localhost", 5347), timeout=30)
s.sendall(("<?xml version=\"1.0\"?><stream:stream xmlns=\"jabber:component:accept\" xmlns:stream=\"http://etherx.jabber.org/streams\" to=\"%s\">" % comp).encode())
sid = re.search(r"id=.([^\"\x27]+)", s.recv(65536).decode()).group(1)
s.sendall(("<handshake>%s</handshake>" % hashlib.sha1((sid + "probe-secret").encode()).hexdigest()).encode())
s.recv(65536)
def step(name, to, xml):
    s.sendall(xml.encode())
    s.settimeout(3.5); got = b""; end = time.time() + 3.5
    while time.time() < end:
        try:
            d = s.recv(65536)
        except (socket.timeout, TimeoutError):
            break
        if not d: got += b" [stream closed]"; break
        got += d
        s.settimeout(max(0.1, end - time.time()))
    a = got.decode(errors="replace")
    a = re.sub(r" (xmlns:stream|to|id)=(\"[^\"]*\"|\x27[^\x27]*\x27)", "", a)
    print("%d %-6s %-9s -> %s" % (time.time() - 3.5, re.sub(r"\d+$", "", to.split("@")[0]), name, a[:420] or "silence"), flush=True)
for t in targets:
    to = "%s@%s" % (t, domain)
    def m(name, inner):
        step(name, to, "<message type=\"chat\" id=\"%s\" from=\"%s-%s@%s\" to=\"%s\">%s</message>" % (name, name, t, comp, to, inner))
    def iq(name, inner):
        step(name, to, "<iq type=\"get\" id=\"%s\" from=\"%s-%s@%s\" to=\"%s\">%s</iq>" % (name, name, t, comp, to, inner))
    m("nostore", "<no-store xmlns=\"urn:xmpp:hints\"/>")
    m("empty", "")
    m("store", "<store xmlns=\"urn:xmpp:hints\"/>")
    iq("disco", "<query xmlns=\"http://jabber.org/protocol/disco#info\"/>")
    iq("vcard", "<vCard xmlns=\"vcard-temp\"/>")
    iq("last", "<query xmlns=\"jabber:iq:last\"/>")
    iq("ping", "<ping xmlns=\"urn:xmpp:ping\"/>")
    iq("pep", "<pubsub xmlns=\"http://jabber.org/protocol/pubsub\"><items node=\"urn:test:not-there\"/></pubsub>")
    step("pprobe", to, "<presence type=\"probe\" from=\"pprobe-%s@%s\" to=\"%s\"/>" % (t, comp, to))
    step("subscr", to, "<presence type=\"subscribe\" from=\"subscr-%s@%s\" to=\"%s\"/>" % (t, comp, to))
    print("      roster-mark %s" % t, flush=True)
    step("unsub", to, "<presence type=\"unsubscribe\" from=\"subscr-%s@%s\" to=\"%s\"/>" % (t, comp, to))
    m("body", "<body>hello</body>")
s.close()' "$DOMAIN" "$targets" 2>&1 | tee "$state/probe-answers.log" | sed 's/^/      /'
sleep 30    # mod_apush's trailing window, and the last pushes
echo "      --- rows by sender (user store sender count), offline store and archive:"
# the offline store keeps no sender beside the stanza: the sender's first word is read from it
rows=$(sql "select \"user\", store, substring(value from 'from=.([a-z]+)-'), count(*) from prosodyarchive where \"user\" like '%$r' and value like '%@probe.$DOMAIN%' group by 1,2,3 order by 1,3,2" | tr '|' ' ')
sed 's/^/      /' <<<"${rows:-none}"
echo "      --- roster rows that name the component (after the unsubscribe):"
sql "select \"user\", key, left(value, 200) from prosody where store = 'roster' and value like '%probe.$DOMAIN%' and \"user\" like '%$r'" | sed 's/^/      /'
echo "      --- pushes (apushd's demo module), by time and phone:"
log=$(compose logs --no-log-prefix --since "$t0" apushd 2>&1 | grep -F 'msg="demo push"' || true)
for u in hiba$r hibp$r offa$r offp$r; do
    while read -r t k; do
        [ -n "$t" ] || continue
        e=$(date -d "$t" +%s)
        # the step whose send was the last before this push
        what=$(awk -v e="$e" '$1 ~ /^[0-9]+$/ && $1 <= e {w = $2 " " $3} END {print w}' "$state/probe-answers.log")
        echo "      ${u%$r}: $k at $e, after the step: $what"
    done < <(grep -F "token=$(fp tok-$u) " <<<"$log" | sed -n 's/^time=\([^ ]*\).* \(kind=[a-z]*\).*/\1 \2/p')
done
check "the probe (chat, no body, no-store) left no row in the offline store or the archive of any account" \
    eval '! grep -q " nostore " <<<"$rows"'
check "and nobody alone answered it with an error" \
    eval '[ "$(grep -c " nostore *-> .*type=.error" "$state/probe-answers.log")" -ge 1 ] && ! grep -v "^[0-9]* \(ghost\|gone\) " "$state/probe-answers.log" | grep -q " nostore *-> .*error"'
wait || true
exit $fail
