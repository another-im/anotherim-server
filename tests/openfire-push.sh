#!/usr/bin/env bash
# The pushes of a SERVER=openfire deployment as make env writes it, counted
# at apushd, and the gateways' account probe.
#
#   IMAGE=... APUSHD_IMAGE=... tests/openfire-push.sh
#
# Checked, with our plugin in the image: a phone that is away is pushed for a
# message and a call; a session held in a room for the room's message and a
# mention (counted, printed as `is:`); the same after the server is started
# again, with no new enable. And for the gateways (matrigram, deltagram): a
# component's ping to an account's bare address and its chat message with
# no body and <no-store/> leave nothing in ofOffline and push nothing, to a
# phone signed out and to one whose session is held; a message with a body
# does both. On an image without our plugin (PATCHES=0 PLUGIN=0) there is no
# push at all, and the offline store alone is looked at.
# Then a phone with no session while the account's desktop stands in the room,
# or is online outside it: a line, a mention and an encrypted one that says
# somebody is mentioned, each pushed once, one's own not at all; and a phone
# whose session sleeps and that a moderator put out: not any more. And a room's
# line in a MUC/Sub wrapper that was kept for a person with nothing online:
# pushed once as it comes, not again when a desktop signs in and gets it.
# Then the name in a push, the contact list's and no other; and a changed
# password, which ends the account's other devices and their pushes.
# The sealed wake's rows need apushd 0.6: an older one lets one wake in 15
# seconds through and drops the rest.
# The prober is a stand-in under telegram.<domain>, the gateway's own
# container not started. KEEP=1 leaves the project running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
IMAGE=${IMAGE:?IMAGE=<the Openfire image>}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
PUB=B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw=
DOMAIN=ofpush.test IP=192.0.2.71
state=$root/state/$DOMAIN
project of-push-test
project_free
cd "$root"
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
octl() { compose exec -T openfire openfirectl "$@"; }
c() { local cmd=$1; shift; xmpp_client "container:$(compose ps -q openfire)" "$cmd" localhost 5223 "$@" 2>&1 || true; }
comp() { xmpp_client "container:$(compose ps -q openfire)" comptry localhost 5347 telegram.$DOMAIN "$(sed -n 's/^TELEGRAM_SECRET=//p' "$state/openfire.env")" "$@" 2>&1 || true; }
matches() { grep -q -- "$1" <<<"$out"; }
show() { sed 's/^/      /' <<<"$out"; }
is() { echo "is:   $*"; }
sql() { compose exec -T postgres psql -qAt -U openfire -d openfire -c "$1"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: COMPOSE_PROJECT_NAME=$COMPOSE_PROJECT_NAME state/$DOMAIN"; return; fi
    "$ENGINE" rm -fv of-push-test-stand >/dev/null 2>&1 || true
    [ ! -f "$state/compose.env" ] || compose down -v >/dev/null 2>&1 || true
    wipe
}
on_exit cleanup
wipe
make --no-print-directory -s env SERVER=openfire DOMAIN=$DOMAIN IP=$IP IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" WITH_TELEGRAM=1 TACKYGRAM_IMAGE=unused \
    TELEGRAM_API_ID=1 TELEGRAM_API_HASH=x REGISTRATION_VIA=invite,captcha REGISTRATION_INTERVAL=infinity CAPTCHA_DIFFICULTY=1 >/dev/null 2>&1
python3 - "$state/apushd/settings.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1])); s["pushModules"]["demo"] = {"type": "demo"}; json.dump(s, open(sys.argv[1], "w"), indent=2)
PY
make --no-print-directory -s certs-selfsigned DOMAIN=$DOMAIN >/dev/null
# a throw-away deployment: the database in memory
printf 'services:\n  postgres:\n    volumes: !reset []\n    tmpfs: ["/var/lib/postgresql/data:size=1g"]\n    mem_limit: 1500m\n' > "$state/tmpfs.yaml"
export COMPOSE_FILE=compose.yaml:compose/openfire.yaml:compose/openfire-postgres.yaml:tests/compose.openfire.yaml:$state/tmpfs.yaml
compose up -d openfire postgres apushd >/dev/null 2>&1
up() { octl status >/dev/null 2>&1; }
wait_for 240 up || { compose logs --tail 40 openfire; exit 1; }
alog() { compose logs --no-log-prefix apushd 2>&1; }
connected() { alog | grep msg=connected >/dev/null; }
wait_for 60 connected || true
check "apushd connected as push.$DOMAIN" connected
plugins=$(compose exec -T openfire sh -c 'cd /opt/openfire/plugins; ls *.jar | sed s/.jar$//' | sort | xargs)
echo "      plugins: $plugins"
ours() { [[ " $plugins " = *" anotherim "* ]]; }
for u in ann bob carol dave erin frank; do octl register $u secret-$u >/dev/null; done
pushes() { alog | grep -c 'demo push envelope' || true; }
pushed() {  # pushed WHAT COMMAND...: $got, the envelopes at apushd the command brings
    local what=$1 n said; shift; n=$(pushes); said=$("$@" 2>&1 || true); sleep "${WAIT:-8}"; got=$(($(pushes) - n)); echo "      $what: $got at apushd"
    [ "$got" != 0 ] || sed 's/^/        said: /' <<<"$said" | cut -c1-300; }
offline() { sql "SELECT count(*) FROM ofOffline WHERE username='$1'"; }
# the envelopes, opened with the device's key; JAVA_IMAGE as in tests/openfire.sh
JAVA_IMAGE=${JAVA_IMAGE:-$("$root/scripts/upstream.sh" image openfire maven)}
PRIV=0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20
envelopes() { alog | sed -n 's/.*msg="demo push envelope".*apushEncrypted="\{0,1\}\([^ "]*\).*/\1/p'; }
opened() { envelopes | tail -"$1" | "$ENGINE" run --rm -i --network none --cpus 1 -v "$here/openfire-open.java:/Open.java:ro,z" "$JAVA_IMAGE" java /Open.java $PRIV 2>&1 || true; }
F="pushModule=demo apushEncryptionPublicKey=$PUB apushCalls=also"
R=pushroom@conference.$DOMAIN

push_round() {
    out=$(c fenable ann@$DOMAIN secret-ann push.$DOMAIN tok-ann offline $F); show
    check "$1: ann enables push and signs out" matches '^push: result'
    pushed "a message to ann, signed out" c fsend bob@$DOMAIN secret-bob ann@$DOMAIN message
    check "$1: a message to a phone that is away is pushed" [ "$got" -ge 1 ]
    pushed "a call to ann, signed out" c fsend bob@$DOMAIN secret-bob ann@$DOMAIN propose
    check "$1: a call rings the phone" [ "$got" -ge 1 ]
    # the room's maker stays in it (a room all have left is made anew, locked, by the next join)
    xmpp_client "container:$(compose ps -q openfire)" hold localhost 5223 bob@$DOMAIN secret-bob 150 \
        "<presence to='$R/maker'><x xmlns='http://jabber.org/protocol/muc'/></presence>" +2 \
        "<iq type='set' id='cfg' to='$R'><query xmlns='http://jabber.org/protocol/muc#owner'><x xmlns='jabber:x:data' type='submit'/></query></iq>" > "$state/maker.log" 2>&1 & maker=$!
    sleep 6
    out=$(c fenable carol@$DOMAIN secret-carol push.$DOMAIN tok-carol hibernate join=$R/carol $F); show; sleep 3
    out=$(octl api GET sessions/carol 2>&1 | tr -d '\n' | cut -c1-400; echo; octl api GET chatrooms/pushroom/participants 2>&1 | tr -d '\n' | cut -c1-400); show
    grep -q carol <<<"$(octl api GET chatrooms/pushroom/participants 2>&1)" && is "$1: carol's session is gone from her socket and she is still in the room" || is "$1: carol is NOT in the room any more: the two room lines below say nothing"
    pushed "a room's message, carol's session held in the room" c fmuc dave@$DOMAIN secret-dave $R dave groupchat
    [ "$got" -ge 1 ] && is "$1: a room's message is pushed to a held session" || is "$1: a room's message is NOT pushed to a held session"
    pushed "the same, naming her" c fmuc dave@$DOMAIN secret-dave $R dave mention:carol
    [ "$got" -ge 1 ] && is "$1: a mention in a room is pushed to a held session" || is "$1: a mention in a room is NOT pushed to a held session"
    wait $maker 2>/dev/null || true
    echo "      the room's maker: $(xargs < "$state/maker.log" | cut -c1-200)"
}
sealed_line() { echo "<message to='$R' type='groupchat' id='$1'><body>[encrypted]</body><encrypted xmlns='urn:xmpp:omemo:2'><header sid='1'/><payload>eA==</payload></encrypted>${2:-}</message>"; }
sign() { echo "<mention xmlns='https://ns.another.im/hints/0' any='$1'/>"; }
says() { c roomraw dave@$DOMAIN secret-dave $R dave "$@"; }
sealed_round() {  # the sealed wake: a phone on "mentions only", its session held in the room, and an encrypted room
    octl api POST system/properties '{"key":"plugin.anotherim.push.sealedWindow","value":"12"}' >/dev/null
    xmpp_client "container:$(compose ps -q openfire)" hold localhost 5223 bob@$DOMAIN secret-bob 90 \
        "<presence to='$R/maker'><x xmlns='http://jabber.org/protocol/muc'/></presence>" > "$state/maker.log" 2>&1 & maker=$!
    sleep 5
    out=$(c fenable carol@$DOMAIN secret-carol push.$DOMAIN tok-carol hibernate join=$R/carol $F apushSealed=1 "apushMentionsOnly=$R carol"); show; sleep 3
    WAIT=4 pushed "an encrypted line, its sender says somebody is mentioned" says "$(sealed_line s-one "$(sign 1)")"
    out=$(opened 1); show
    check "it wakes the phone, once, saying which line and room" eval '[ "$got" = 1 ] && matches "\"kind\":\"sealed\"" && matches "\"id\":\"s-one\"" && matches "\"any\":true" && matches "\"chat\":\"$R\""'
    signed=$(envelopes | tail -1 | wc -c)
    WAIT=4 pushed "a correction with the same" says "$(sealed_line s-edit "<replace xmlns='urn:xmpp:message-correct:0' id='s-one'/>$(sign 1)")"
    check "a correction with the same wakes it too" [ "$got" = 1 ]
    WAIT=4 pushed "one that says nobody is" says "$(sealed_line s-nobody "$(sign 0)")"
    check "one that says nobody is: no wake" [ "$got" = 0 ]
    # both wakes are looked at when the window is over, by the times in them: opening one may take longer than it lasts
    WAIT=40 pushed "three with no word of it, till after the window's end" says "$(sealed_line s-first)" "$(sealed_line s-second)" "$(sealed_line s-third)"
    out=$(opened 2); show
    local first last; first=$(sed -n 1p <<<"$out") last=$(sed -n 2p <<<"$out")
    t() { sed -n 's/.*"t":\([0-9]*\).*/\1/p' <<<"$1"; }
    check "three with no word of it: one wake at once, naming no room, as long as the signed one" \
        eval 'grep -q s-first <<<"$first" && grep -q "\"any\":false" <<<"$first" && ! grep -q chat <<<"$first" && [ "$(envelopes | tail -2 | head -1 | wc -c)" = "$signed" ]'
    check "one more at the window's end, the newest line's, and no third" \
        eval '[ "$got" = 2 ] && grep -q s-third <<<"$last" && [ $(($(t "$last") - $(t "$first"))) -ge 12000 ]'
    wait $maker 2>/dev/null || true
}
sits() { grep -q "$1" <<<"$(octl api GET chatrooms/pushroom/participants 2>&1)"; }
detach() { for p in xmpp.session.detach.timeout xmpp.server.session.detach.timeout; do
    octl api POST system/properties "{\"key\":\"$p\",\"value\":\"$1\"}" >/dev/null; octl api PUT system/properties/$p "{\"key\":\"$p\",\"value\":\"$1\"}" >/dev/null 2>&1; done; }
held_round() {  # a sleeping phone's session: 20 seconds in place of five minutes from a push that told something, else a day
    detach 20000
    c bookmark carol@$DOMAIN secret-carol $R >/dev/null; follows carol
    xmpp_client "container:$(compose ps -q openfire)" hold localhost 5223 bob@$DOMAIN secret-bob 220 \
        "<presence to='$R/maker'><x xmlns='http://jabber.org/protocol/muc'/></presence>" > "$state/maker.log" 2>&1 & maker=$!
    sleep 5
    c fenable carol@$DOMAIN secret-carol push.$DOMAIN tok-carol hibernate join=$R/carol $F apushSealed=1 "apushMentionsOnly=$R carol" >/dev/null; sleep 3
    pushed "an encrypted line that mentions nobody" says "$(sealed_line h-nobody "$(sign 0)")"
    sleep 80
    check "a line that woke nobody does not shorten the session of a sleeping phone: it is still in the room" eval '[ "$got" = 0 ] && sits carol'
    pushed "one that mentions somebody" says "$(sealed_line h-one "$(sign 1)")"
    check "a line that mentions somebody wakes it" [ "$got" = 1 ]
    pushed "a message, which is told" c fsend bob@$DOMAIN secret-bob carol@$DOMAIN message
    sleep 80
    ! sits carol && is "after a push that told something the session ended, the phone is out of the room" || is "the session was still held 80 s after a push that told something"
    pushed "one that mentions somebody, the session ended or not" says "$(sealed_line h-two "$(sign 1)")"
    check "and still wakes it" [ "$got" = 1 ]
    wait $maker 2>/dev/null || true; detach 300000
}
follows() {  # follows NAME [unsubscribe]: MUC/Sub, as our apps do for every room they enter
    c raw $1@$DOMAIN secret-$1 "<iq type='set' id='f' to='$R'><${2:-subscribe} xmlns='urn:xmpp:mucsub:0' nick='$1'/></iq>" | sed 's/^/      /'
}
follow_round() {  # follow_round WHEN: dave follows the room, and his phone has no session any more
    pushed "$1: a room's message, dave's phone signed out" c fmuc bob@$DOMAIN secret-bob $R bob groupchat
    check "$1: a phone with no session is pushed for a room its person follows" one_for dave
}
raw_line() { echo "<message to='$R' type='groupchat' id='$1'>$2</message>"; }
one_for() { out=$(opened "$got"); show; [ "$(grep -c "\"account\":\"$1@" <<<"$out")" = "${2:-1}" ]; }     # of what was just pushed; others sit in the room too
three_lines() {  # three_lines WHERE ID: each a line of dave's, past the chat's window of 20 seconds; erin's phone has no session
    pushed "$1: a line" says "$(raw_line "$2-plain" "<body>hello all</body>")"
    check "$1: a room's line is pushed to the phone, once" one_for erin; sleep 21
    pushed "$1: a mention" says "$(raw_line "$2-names" "<body>erin: look</body><reference xmlns='urn:xmpp:reference:0' type='mention' begin='0' end='4' uri='xmpp:erin@$DOMAIN'/>")"
    check "$1: and a mention, once" eval 'one_for erin && matches "\"mention\":true"'; sleep 21
    pushed "$1: an encrypted line that mentions somebody" says "$(sealed_line "$2-sealed" "$(sign 1)")"
    check "$1: and an encrypted line, once" one_for erin
    WAIT=24 pushed "$1: after that" true
    check "$1: none comes twice" [ "$got" = 0 ]
}
desk_round() {
    c bookmark erin@$DOMAIN secret-erin $R | sed 's/^/      /'
    xmpp_client "container:$(compose ps -q openfire)" hold localhost 5223 bob@$DOMAIN secret-bob 500 \
        "<presence to='$R/maker'><x xmlns='http://jabber.org/protocol/muc'/></presence>" +400 \
        "<iq type='set' id='kick' to='$R'><query xmlns='http://jabber.org/protocol/muc#admin'><item nick='erin' role='none'/></query></iq>" > "$state/maker.log" 2>&1 & maker=$!
    local began=$SECONDS desk
    sleep 5
    out=$(c fenable erin@$DOMAIN secret-erin push.$DOMAIN tok-erin offline $F); show     # was never in the room
    xmpp_client "container:$(compose ps -q openfire)" hold localhost 5223 erin@$DOMAIN secret-erin 160 \
        "<presence to='$R/desk'><x xmlns='http://jabber.org/protocol/muc'><history maxstanzas='0'/></x></presence>" > "$state/desk.log" 2>&1 & desk=$!
    sleep 5
    three_lines "the desktop stands in the room" in
    pushed "erin's own line" c roomraw erin@$DOMAIN secret-erin $R desk2 "$(raw_line own "<body>mine</body>")"
    check "one's own line is not pushed" [ "$got" = 0 ]
    wait $desk 2>/dev/null || true
    follows erin
    out=$(c fenable erin@$DOMAIN secret-erin push.$DOMAIN tok-erin offline join=$R/erin $F); show
    xmpp_client "container:$(compose ps -q openfire)" hold localhost 5223 erin@$DOMAIN secret-erin 140 > "$state/desk.log" 2>&1 & desk=$!
    sleep 5
    three_lines "the desktop is online outside the room" out
    wait $desk 2>/dev/null || true
    out=$(c fenable erin@$DOMAIN secret-erin push.$DOMAIN tok-erin hibernate join=$R/erin $F); show
    echo "      the room's maker puts the phone out at 400 s, now it is $((SECONDS - began)) s"
    check "the phone's session sleeps in the room" sits /erin
    while [ $((SECONDS - began)) -lt 415 ]; do sleep 1; done
    check "put out of the room, the session sleeps on" eval '! sits /erin && grep -q "erin@" <<<"$(octl api GET sessions/erin 2>&1)"'
    pushed "a line then" says "$(raw_line kicked "<body>hello all</body>")"
    check "a moderator put her out: she follows the room no more, and it does not ring" one_for erin 0
    wait $maker 2>/dev/null || true
}
if ours; then
    push_round "push"; sealed_round; held_round; desk_round
    follows dave
    out=$(c fenable dave@$DOMAIN secret-dave push.$DOMAIN tok-dave offline join=$R/dave $F); show; sleep 2
    follow_round "signed out"
    follows dave unsubscribe; sleep 3
    pushed "followed no more" c fmuc bob@$DOMAIN secret-bob $R bob groupchat
    check "one that follows it no more is not" one_for dave 0
    follows dave
else c fenable ann@$DOMAIN secret-ann push.$DOMAIN tok-ann offline $F | sed 's/^/      /'; fi

# --- the gateways' account probe
probe() { out=$(comp "<iq type='get' id='p1' from='telegram.$DOMAIN' to='$1@$DOMAIN'><ping xmlns='urn:xmpp:ping'/></iq>" \
        "<message type='chat' id='p2' from='probe@telegram.$DOMAIN' to='$1@$DOMAIN'><no-store xmlns='urn:xmpp:hints'/></message>"); }
for who in ann carol; do
    case $who in ann) state_="signed out" ;; carol) state_="its session held"; ours || continue ;; esac
    o=$(offline $who) n=$(pushes) a=$(sql "SELECT count(*) FROM ofMessageArchive")
    probe $who; show; sleep "${WAIT:-8}"
    check "the probe to an account that is there ($state_): the ping is answered" matches '^got iq result'
    check "the probe ($state_) leaves nothing in the offline store" [ "$(offline $who)" = "$o" ]
    check "the probe ($state_) pushes nothing" [ "$(pushes)" = "$n" ]
    [ "$(sql "SELECT count(*) FROM ofMessageArchive")" = "$a" ] && is "the probe ($state_) is not in the archive" || is "the probe ($state_) IS in the archive"
done
probe nobody; show
check "the probe to an address nobody has: the ping is answered with an error" matches '^got iq error'
o=$(offline ann) n=$(pushes)
out=$(comp "<message type='chat' id='p3' from='probe@telegram.$DOMAIN' to='ann@$DOMAIN'><body>control</body></message>"); sleep "${WAIT:-8}"
check "the control, the same message with a body, waits in the offline store" [ "$(offline ann)" -gt "$o" ]
! ours || check "and is pushed" [ "$(pushes)" -gt "$n" ]

# --- the server started again
if ours; then
    c fenable frank@$DOMAIN secret-frank push.$DOMAIN tok-frank offline $F | sed 's/^/      /'
    pushed "a wrapped room's line to frank, nothing of his online" comp "<message id='k1' from='talk@telegram.$DOMAIN' to='frank@$DOMAIN'><event xmlns='http://jabber.org/protocol/pubsub#event'><items node='urn:xmpp:mucsub:nodes:messages'><item id='k1'><message xmlns='jabber:client' type='groupchat' id='k1' from='talk@telegram.$DOMAIN/bob' to='frank@$DOMAIN'><body>last night</body></message></item></items></event></message>"
    kept=$SECONDS
    check "a wrapped room's line to a person with nothing online is pushed and kept" eval '[ "$got" = 1 ] && [ "$(offline frank)" = 1 ]'
    compose restart openfire >/dev/null 2>&1; wait_for 240 up || { compose logs --tail 40 openfire; exit 1; }
    compose restart apushd >/dev/null 2>&1 || true
    back() { [ "$(alog | grep -c msg=connected || true)" -ge 2 ]; }; wait_for 60 back || true
    pushed "after the restart, no new enable: a message to ann" c fsend bob@$DOMAIN secret-bob ann@$DOMAIN message
    check "after a restart the phone is still pushed, with no new enable" [ "$got" -ge 1 ]
    sleep 2; follow_round "after a restart"
    push_round "after a restart"
    while [ $((SECONDS - kept)) -lt 310 ]; do sleep 1; done     # past what is still news, and the restart has forgotten it
    pushed "frank's desktop signs in" c fread frank@$DOMAIN secret-frank bob@$DOMAIN marker
    check "a desktop that signs in gets the line, and the phone is not rung again" eval '[ "$got" = 0 ] && [ "$(offline frank)" = 0 ]'
fi
# --- the name in a push: the contact list's; what a stranger calls himself is only claimed
if ours; then
    c fenable ann@$DOMAIN secret-ann push.$DOMAIN tok-ann offline "roster=bob@$DOMAIN|Bob" $F | sed 's/^/      /'
    nick() { c raw $1@$DOMAIN secret-$1 "<message to='ann@$DOMAIN' type='chat' id='$2'><body>it is me</body><nick xmlns='http://jabber.org/protocol/nick'>Mom</nick></message>"; }
    names() { python3 -c 'import json, sys
s = json.loads(sys.argv[1])
assert (s["id"], s.get("name"), s.get("claimed", "")) == tuple(sys.argv[2:])' "$@" 2>/dev/null; }
    pushed "erin, a stranger, who says she is Mom" nick erin mom-1; out=$(opened 1); show
    check "a stranger who says she is Mom: the push names her address, Mom is only claimed" names "$out" mom-1 "erin@$DOMAIN" Mom
    pushed "bob, whom ann calls Bob, who says the same" nick bob mom-2; out=$(opened 1); show
    check "a contact who says so: the contact list's name alone" names "$out" mom-2 Bob ""

    # --- a new password: every other device is out, its push with it. A stand-in in apushd's place counts by device
    octl register gail secret-gail >/dev/null
    compose stop apushd >/dev/null 2>&1; sleep 2
    "$ENGINE" run -d --rm --log-driver "$RIG_LOG" --name of-push-test-stand --network "container:$(compose ps -q openfire)" -v "$here/xmpp-client.py:/c.py:ro,z" \
        "$PYTHON_IMAGE" python3 -u /c.py appserver 127.0.0.1 5347 push.$DOMAIN "$(sed -n 's/^PUSH_SECRET=//p' "$state/openfire.env")" 300 >/dev/null
    stand() { "$ENGINE" logs of-push-test-stand 2>&1; }
    rung() { stand | sed -n 's/^publish \([a-z]*\)-node .*/\1/p' | sort -u | xargs; }
    wait_for 20 eval 'stand | grep -x ready >/dev/null' || true
    out=$(c pwends gail@$DOMAIN secret-gail new-gail push.$DOMAIN); show
    check "a password change that is refused ends nobody" eval 'matches "^a refused change: refused" && matches "^the tablet after it: open"'
    check "one that is done ends the other device within a second" eval 'matches "^the change: result" && matches "^the tablet: stream error reset, within a second"'
    check "and the held one, and both their tokens" eval 'matches "^the phone.s held session: gone" && matches "^the tablet.s token: refused" && matches "^the phone.s token: refused"'
    check "the device that changed it stays" matches "^the laptop: online"
    sleep 4; before=$(rung)
    c send bob@$DOMAIN secret-bob gail@$DOMAIN "are you there" >/dev/null
    wait_for 20 eval '[[ " $(rung) " == *" laptop "* ]]' || true; sleep 5
    check "a message then rings the device that changed it, and no other (rung: $(rung); before it: ${before:-none})" [ "$(rung)" = laptop ]
    octl register hank secret-hank >/dev/null
    out=$(c pwlate hank@$DOMAIN secret-hank new-hank); show
    check "who was signing in with the old password at that moment is out too" \
        eval 'matches "^the change: result" && grep -E "^the old password on a stream from before: (refused|stream error reset|closed)" <<<"$out" >/dev/null'
    check "and who signs in with the new one stays" eval 'matches "^the new password: open" && matches "^the device that changed it: open"'
    c classic gail@$DOMAIN new-gail 30 >/dev/null & classic=$!
    sleep 6; t=$SECONDS; octl password gail third-gail >/dev/null; wait $classic || true
    check "a password set by the administrator ends every session ($((SECONDS - t)) s)" [ $((SECONDS - t)) -lt 12 ]
    "$ENGINE" rm -fv of-push-test-stand >/dev/null 2>&1 || true
fi
# a hook that throws is logged and the server goes on: no row above sees it
out=$(compose logs --no-log-prefix openfire 2>&1 | tests/openfire-faults.sh) || true
show
check "no exception of our plugins or of a class our patches change in the whole log" [ -z "$out" ]
out=$(compose logs --no-log-prefix openfire 2>&1 | grep -E '^[0-9: -]* (ERROR|WARN)' | sed 's/^[0-9. :-]*//' | cut -c1-160 | sort | uniq -c | sort -rn | head -12 || true)
echo "      the server's warnings and errors, by kind:"; show
exit $fail
