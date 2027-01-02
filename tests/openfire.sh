#!/usr/bin/env bash
# A deployment with SERVER=openfire end to end, as an operator makes it: make
# env SERVER=openfire, make certs-selfsigned, make up, status, down, with
# real clients (tests/compose.openfire.yaml publishes nothing).
#
#   tests/openfire.sh     `make test-openfire`; IMAGE, APUSHD_IMAGE, MUX_IMAGE,
#                         TACKYGRAM_IMAGE and DELTAGRAM_IMAGE are the images to run
#
# Checked: make env's refusals of what Openfire has none of, writing nothing,
# and of a change of SERVER; Openfire not root, the admin console on the
# loopback alone, no account with Openfire's default password; the
# mechanisms offered, none before TLS; registration, the old password after
# a change, FAST's tokens over SASL2 and Bind 2; the WebSocket; an offline
# message, the archive with its ids, carbons; a room, its occupant ids and
# archive; a personal node past its limit beside another account's; an
# upload; the components' secrets and the sender check; STUN and TURN with
# XEP-0215's credentials; no SOCKS5 proxy; another server without TLS; a
# new certificate served with the clients' connections left; no stanza in
# the log; everything there after make down and make up. With MUX_IMAGE,
# TACKYGRAM_IMAGE and DELTAGRAM_IMAGE present, these parts connected.
#
# With our plugin in the image: the registration's proof of work, invitations,
# a deleted name kept and freed; the first block of a session that is open;
# who has access to an account (XEP-0494); a push sealed for the device and
# opened with its key; a message taken back by a moderator; PostgreSQL away
# and back; the account quota; with MUX_IMAGE the guests: their proof, over the WebSocket too,
# their fence, their number, and none once the plugin is unloaded or when it
# cannot be loaded.
#
# A case Openfire does not pass is marked `xfail` with the reason, and fails
# the run once it passes. The cases a patch of openfire/patches/ makes pass
# are marked so on an image without it: `make image SERVER=openfire PATCHES=0
# PLUGIN=0` is stock Openfire with Ignite Realtime's own plugins, and this
# test on it says what the rest adds. KEEP=1 leaves the project running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
IMAGE=${IMAGE:?IMAGE=<the Openfire image>: make image SERVER=openfire builds it}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
MUX_IMAGE=${MUX_IMAGE:-dev.another.im/another-im/mux:0.4}
TACKYGRAM_IMAGE=${TACKYGRAM_IMAGE:-dev.another.im/another-im/tackygram:latest}
DELTAGRAM_IMAGE=${DELTAGRAM_IMAGE:-dev.another.im/another-im/deltagram:0.1} MAILHOST_IMAGE=${MAILHOST_IMAGE:-dev.another.im/another-im/deltagram-mail:0.1}
# a JDK: the one the image is built with
JAVA_IMAGE=${JAVA_IMAGE:-$("$root/scripts/upstream.sh" image openfire maven)}
# a device's key pair, for the pushes
PRIV=0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20
PUB=B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw=
DOMAIN=openfire.test IP=192.0.2.70
state=$root/state/$DOMAIN
project of-image-test
project_free
cd "$root"

mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
menv() { mk env IP=$IP IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" MUX_IMAGE="$MUX_IMAGE" TACKYGRAM_IMAGE="$TACKYGRAM_IMAGE" DELTAGRAM_IMAGE="$DELTAGRAM_IMAGE" MAILHOST_IMAGE="$MAILHOST_IMAGE" "$@" 2>&1; }
files() { export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):tests/compose.openfire.yaml:$(tests/noports.sh "$state")
    local p
    for p in mux tackygram deltagram; do case $COMPOSE_FILE in *":compose.openfire-$p.yaml"*) COMPOSE_FILE+=:tests/compose.openfire-$p.yaml ;; esac; done; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
octl() { compose exec -T openfire openfirectl "$@"; }
client() { xmpp_client "container:$(compose ps -q openfire)" "$@"; }
c() { local cmd=$1; shift; client "$cmd" localhost 5223 "$@" 2>&1 || true; }  # c COMMAND ARGS...
started() { "$ENGINE" inspect -f '{{.State.StartedAt}}' "$(compose ps -q openfire)"; }
matches() { grep -q -- "$1" <<<"$out"; }
logged() { local l; l=$(compose logs --no-log-prefix "$1" 2>&1) && grep -q -- "$2" <<<"$l"; }
show() { sed 's/^/      /' <<<"$out"; }
secret() { sed -n "s/^$1=//p" "$state/openfire.env"; }
sql() { compose exec -T postgres psql -qAt -U openfire -d openfire -c "$1"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: COMPOSE_PROJECT_NAME=$COMPOSE_PROJECT_NAME COMPOSE_FILE=$COMPOSE_FILE $COMPOSE --env-file $state/compose.env down -v"; return; fi
    [ ! -f "$state/compose.env" ] || compose down -v >/dev/null 2>&1 || true
    wipe
}
xfail() {   # xfail REASON DESCRIPTION COMMAND...: a case that is known to fail
    local why=$1; shift
    if "${@:2}"; then echo "FAIL  passes, and was expected to fail ($why): $1"; fail=1; else echo "xfail $1 ($why)"; fi
}
patched() { # patched PATCH DESCRIPTION COMMAND...: a case PATCH makes pass
    if grep -q "$1" <<<"$patches"; then check "${@:2}"; else xfail "the image has no $1" "${@:2}"; fi
}
ours() { [[ " $plugins " = *" anotherim "* ]]; }
property() { octl api POST system/properties "{\"key\":\"$1\",\"value\":\"$2\"}" >/dev/null; }
opened() {  # the envelopes apushd's demo module logged, opened with the device's key, one a line
    compose logs --no-log-prefix apushd 2>&1 | sed -n 's/.*msg="demo push envelope".*apushEncrypted="\{0,1\}\([^ "]*\).*/\1/p' |
        "$ENGINE" run --rm -i --network none --cpus 1 -v "$here/openfire-open.java:/Open.java:ro,z" "$JAVA_IMAGE" java /Open.java $PRIV 2>&1 || true
}
guest_checks() {  # what a guest may do in a room, and nowhere else
    local w guest
    out=$(c muxroom ann@$DOMAIN secret-ann conference.$DOMAIN lobby; c guest $DOMAIN ann@$DOMAIN lobby@conference.$DOMAIN - 0)
    show
    guest=$(sed -n 's/^guest: //p' <<<"$out")
    check "a guest speaks in a room and keeps nothing in an account" \
        eval 'has "lobby@conference.$DOMAIN message: echoed" && matches "^roster item: error" && matches "^pep node: error" && matches "^private storage: error" && matches "^vcard: error"'
    for w in "fence message to ann@$DOMAIN" "fence subscription to ann@$DOMAIN" "fence message to victim@example.org" \
             "fence message to bob%example.org@matrix.$DOMAIN" "fence iq to telegram.$DOMAIN" "fence iq to delta.$DOMAIN" \
             "fence push enable" "fence external services" "invite create-account" "invite roster" "password change" \
             "upload slot" "pubsub node"; do
        check "refused a guest: ${w#fence }" grep -qxF "$w: error not-allowed" <<<"$out"
    done
    check "refused a guest: a room of its own" matches "^room create: join refused .*not-allowed"
    check "the uploads were asked at their own address" matches "^upload service: httpfileupload.$DOMAIN\$"
    out=$(c recv ann@$DOMAIN secret-ann 1)
    check "nothing a guest sent reaches an account" eval '[ -n "$guest" ] && matches "^done" && ! matches spam && ! matches "$guest"'
}
on_exit cleanup
[ ! -f "$state/compose.env" ] || { files; compose down -v >/dev/null 2>&1 || true; }
wipe
patches=$("$ENGINE" run --rm --entrypoint cat "$IMAGE" /opt/openfire/patches.txt)
echo "      the image's patches: ${patches:-none}"

# --- make env
for s in ENABLE_CLUSTER=1 UPLOAD_DIR=/tmp ENV_VARS=HEAP=lots; do
    out=$(menv SERVER=openfire "$s" || true)
    check "make env SERVER=openfire $s is refused, saying why, and writes nothing" \
        eval 'matches "^make env: .*${s%%=*}" && [ ! -e "$state" ]'
done
menv SERVER=openfire REGISTRATION_VIA=invite,captcha REGISTRATION_INTERVAL=infinity CAPTCHA_DIFFICULTY=2 >/dev/null
menv >/dev/null
check "a make env without SERVER keeps openfire and its settings" \
    eval 'grep -qx SERVER=openfire "$state/compose.env" && grep -qx REGISTRATION_INTERVAL=infinity "$state/settings.env"'
# the users' bookmarks are the Telegram gateway's from tackygram 0.7 on, known by the image's tag
out=$(for i in x.test/tackygram:0.6 x.test/tackygram:0.6.6 localhost/tackygram:0.6.5-review x.test/tackygram:0.7.0-rc2 x.test:5000/tackygram:0.10 \
        x.test/tackygram@sha256:0000000000000000000000000000000000000000000000000000000000000000 localhost/mine x.test/tackygram:latest x.test/tackygram; do
    menv WITH_TELEGRAM=1 TELEGRAM_API_ID=1 TELEGRAM_API_HASH=x TACKYGRAM_IMAGE=$i >/dev/null; echo "$i $(sed -n 's/^TELEGRAM_BOOKMARKS=//p' "$state/settings.env")"; done | sed 's/^[^ ]*tackygram//')
menv WITH_TELEGRAM=0 TACKYGRAM_IMAGE="$TACKYGRAM_IMAGE" >/dev/null
check "make env: bookmarks for a Telegram gateway from 0.7 on, or by a digest or a local name ($(xargs <<<"$out" | tr -d '\n' | cut -c1-200))" \
    [ "$(awk '{print $NF}' <<<"$out" | xargs)" = "0 0 0 1 1 1 1 0 0" ]
python3 - "$state/apushd/settings.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["pushModules"]["demo"] = {"type": "demo"}
json.dump(s, open(sys.argv[1], "w"), indent=2)
PY
# once started (the mark of a deployment not yet started taken away, as make up does)
rm -f "$state/unstarted"
out=$(menv SERVER=prosody || true)
check "a deployment that has started stays Openfire's" matches 'this one has SERVER=openfire'
check "its secrets are 0600" eval '[ "$(stat -c %a "$state/openfire.env" "$state/turn.env" "$state/secrets.env" | sort -u)" = 600 ]'
out=$(mk dns IP=$IP)
check "make dns names the uploads' address" matches "https://upload.$DOMAIN/httpfileupload/"
mk certs-selfsigned >/dev/null

# --- up
files
mk up >/dev/null 2>&1 || true
up() { mk status 2>&1 | grep 'Openfire is running' >/dev/null; }
# an operator in a hurry: a name a second from the first second on. Who is told yes is there afterwards
early=; for n in $(seq 60); do out=$(octl register "early$n" secret-e 2>&1 || true); ! matches "is registered" || early="$early early$n"; ! up || break; sleep 1; done
check "make up, and make status finds Openfire running" wait_for 180 up
[ "$fail" = 0 ] || { compose logs --tail 60 openfire; exit 1; }
octl register earlyz secret-e >/dev/null 2>&1 || true; out=$(octl users)
check "who was registered while it started, and was told so, is there (${early:- nobody was}; then earlyz)" eval '(for n in $early earlyz; do grep -qx $n <<<"$out" || exit 1; done)'
for n in $early earlyz; do octl unregister $n >/dev/null 2>&1 || true; done
wait_for 60 logged apushd msg=connected || true
check "apushd connected as push.$DOMAIN" logged apushd msg=connected
plugins=$(compose exec -T openfire sh -c 'cd /opt/openfire/plugins; ls *.jar | sed s/.jar$//' | sort | xargs)
out=$(compose logs --no-log-prefix openfire 2>&1)
check "each plugin of the image is loaded ($plugins)" \
    [ "$(for p in $plugins; do grep -i "Successfully loaded plugin .$p." <<<"$out" | head -1; done | wc -l)" = "$(wc -w <<<"$plugins")" ]
check "nothing is logged as an error at the start" eval '! matches "^[0-9: -]* ERROR"'
grep -E '^[0-9: -]* (ERROR|WARN)' <<<"$out" | cut -c1-200 | sed 's/^/      /' | head -20 || true
out=$(compose exec -T openfire sh -c 'cat /proc/[0-9]*/status | sed -n "s/^Uid:\t\([0-9]*\).*/\1/p" | sort -u; grep CapEff /proc/1/status')
check "nothing in the container is root, no capabilities" [ "$(xargs <<<"$out")" = "9000 CapEff: 0000000000000000" ]
out=$("$ENGINE" run --rm --network "${COMPOSE_PROJECT_NAME}_default" "$PYTHON_IMAGE" python3 -c "
import socket
for p in 5222, 5223, 5262, 5263, 5269, 5270, 5275, 5276, 5443, 5445, 7070, 7443, 7777, 9090, 9091:
    try: socket.create_connection(('openfire', p), 3).close(); print(p)
    except OSError: pass" | xargs)
check "from another host: the documented ports, no admin console ($out)" [ "$out" = "5222 5223 5269 5443 5445" ]
out=$(c offer $DOMAIN 5222)
show
S="SCRAM-SHA-1 SCRAM-SHA-1-PLUS SCRAM-SHA-256 SCRAM-SHA-256-PLUS SCRAM-SHA-512 SCRAM-SHA-512-PLUS"
check "SCRAM-SHA-1, -256 and -512 alone, with channel binding, over SASL2" has "sasl2: $S"
check "over SASL too" has "sasl: $S"
check "FAST's tokens" matches '^fast: .*HT-SHA-256-NONE'
check "nothing before TLS but STARTTLS" has "before TLS: starttls, no mechanisms"

# --- accounts
try() { c steady "$1@$DOMAIN" "$2" 0; }
out=$(try admin admin)
check "Openfire's default password is not admin's" eval '! matches "^ready"'
out=$(try admin "$(secret ADMIN_PASSWORD)")
check "make env's is" has ready
out=$(sql "SELECT count(*) FROM ofUser WHERE plainPassword IS NOT NULL OR encryptedPassword IS NOT NULL")
check "no password is in the database, but hashes" [ "$out" = 0 ]
out=$(for u in ann bob carol dave; do c register $DOMAIN $u secret-$u; done)
show
check "registration in band" has "register ann: result" "register dave: result"
out=$(c mechs ann@$DOMAIN secret-ann SCRAM-SHA-1 SCRAM-SHA-256 SCRAM-SHA-512 PLAIN)
show
for m in SCRAM-SHA-1 SCRAM-SHA-256 SCRAM-SHA-512; do
    check "a client that knows $m alone logs in, over SASL and SASL2" has "sasl $m: accepted" "sasl2 $m: accepted"
done
check "PLAIN is refused, over both" eval 'matches "^sasl PLAIN: refused" && matches "^sasl2 PLAIN: refused"'
check "XEP-0474's hash, where the server gives one, is the list's" eval '! matches "ANOTHER list"'
out=$(c openlist bob@$DOMAIN secret-bob carol@$DOMAIN secret-carol)
show
patched 07-pubsub-empty-collection "a device list opened as Dino does it, by the server's own form sent back: a stranger can read it" \
    has "form back: result" "a stranger reads it: result"
if ours; then
    out=$(c noproof $DOMAIN mallory secret-mallory)
    show
    check "not without the proof of work" eval '[ "$(grep -c ": error" <<<"$out")" = 2 ]'
    out=$(c register $DOMAIN postmaster secret-p; c register $DOMAIN Support secret-s)
    show
    check "nor the name of a role" eval '[ "$(grep -c "^register [^:]*: error forbidden" <<<"$out")" = 2 ]'
    out=$(octl register frank secret-frank 2>&1; octl unregister frank 2>&1; c register $DOMAIN frank secret-frank; octl tombstones 2>&1)
    show
    check "a deleted account's name is refused, and listed" eval 'matches "^register frank: error" && has frank'
    out=$(octl free frank 2>&1; octl tombstones; c register $DOMAIN frank secret-frank; octl free nobody 2>&1 || true)
    show
    check "openfirectl free gives it back" eval 'has "register frank: result" && ! has frank && matches "no deleted account was named nobody"'
    octl unregister frank >/dev/null || true
    out=$(c cinvite ann@$DOMAIN secret-ann)
    check "an account's invitation makes an account too ($out)" has "invite: account too"
    check "invite.sh prints the server's own invitation, one clean link" invite_line $DOMAIN
    out=$(c invitereg $DOMAIN dora secret-dora "$token"; c invitereg $DOMAIN mallory secret-mallory "$token")
    show
    check "it makes one account" eval 'matches "^register dora: result" && ! matches "^register mallory: result"'
    octl unregister dora >/dev/null || true
    out=$(c invitereg $DOMAIN mallory secret-mallory -)
    check "invitations are announced before the login" matches '^features: register=yes ibr-token=yes'
fi
octl unregister dave >/dev/null || true
check "openfirectl deletes an account, and lists the others" eval '[ "$(octl users | sort | xargs)" = "admin ann bob carol" ]'
octl register eve <<<'secret eve"1' >/dev/null || true
out=$(try eve 'secret eve"1')
check "and makes one, its password on stdin" has ready
out=$(compose exec -T openfire curl -s -o /dev/null -w '%{http_code}\n' -H 'Authorization: wrong-secret' http://127.0.0.1:9090/plugins/restapi/v1/users)
check "the admin API takes no wrong secret, and does not log it" eval '[ "$out" = 401 ] && ! logged openfire wrong-secret'
out=$(c login carol@$DOMAIN secret-carol secret-carol2)
show
check "SCRAM over SASL2 and Bind 2, a FAST token given and taken" has "token: given" "token login: bound"
! ours || check "a session opened with a token may not change the password" matches "^password change from the token's session: error"
check "a password change ends the old password and the old token" \
    eval 'matches "^the old password: refused" && has "the new password: accepted" && matches "^the token after the change: refused"'
out=$(client wsscram localhost 5443 /ws/ ann@$DOMAIN secret-ann n 2>&1 || true)
check "the WebSocket on 5443 ($out)" matches 'success'
# as a client in a browser signs in, by its device's token
SERVER=openfire web_tokens /ws/ ann@$DOMAIN secret-ann
# --- what a client wants to have (XEP-0115)
out=$(c capslost ann@$DOMAIN secret-ann 2>&1 || true)
show
check "the first client of a new version gets the last items of the nodes it follows" \
    has "the first of a version, an item from before: asked yes, item yes"
patched 27-caps-query "one that lost its line before it was asked is asked when it is there again, and gets what is new" \
    has "its line lost, and there again: asked yes, item yes" "its line lost with stream management, and there again: asked yes, item yes"
out=$(c avatar ann@$DOMAIN secret-ann bob@$DOMAIN secret-bob 10)
show
patched 29-avatar-before-answer "a new picture and a nickname, at its answer and without waiting for it: both are kept" \
    has "avatar, then nickname: both kept in 10 of 10" "avatar and nickname in one breath: both kept in 10 of 10"
# (the client writes the vCard back with a namespace prefix, as Python's XML library does)
patched 33-photo-namespace "a new picture is in the vCard also after one was taken away and the vCard written with a prefix" \
    eval '! matches "photo before: none"'
patched 32-avatar-deleted "so is one whose nodes a client deletes (Conversations), purges (Gajim) or whose metadata it retracts" \
    has "both nodes deleted: result result; photo before: the new one, after: none" \
        "empty metadata, the data purged: result result; photo before: the new one, after: none" \
        "the metadata retracted: result; photo before: the new one, after: none"
patched 14-disabled-avatar "a picture taken away is gone from the vCard, and stays away after a nickname" \
    has "photo in the card at the answer: none" "a nickname after that: result" "photo in the card for its owner: none" \
        "photo in the card for a contact: none" "metadata names a picture: no"

# --- a deleted account's name given to somebody else: nothing of the old one's is there, and who wrote with them keeps it
if ours; then
for way in openfirectl SQL; do
    n=heir; [ $way = openfirectl ] || n=heirtoo
    octl register $n secret-old >/dev/null
    sent=$(client upload1 localhost 5223 $n@$DOMAIN secret-old httpfileupload.$DOMAIN http://localhost:5445 2>&1 | sed -n 's/^get //p')
    out=$(c leaves $n@$DOMAIN secret-old bob@$DOMAIN secret-bob "between $n and bob"); show
    check "deleted by $way: (the account has an archive, nodes, private storage, a block list, a place on another's list)" \
        eval '[ "$(grep -c ": result$" <<<"$out")" = 5 ] && matches "^archive: .*between $n and bob"'
    pushes_of() { compose exec -T postgres psql -qAt -U openfire -d openfire -c "SELECT count(*) FROM ofAnotherimPush WHERE username = '$1'"; }
    c fenable $n@$DOMAIN secret-old push.$DOMAIN tok-$n offline pushModule=demo apushEncryptionPublicKey=$PUB >/dev/null; sleep 1
    check "deleted by $way: (and a push registration, in the database)" [ "$(pushes_of $n)" = 1 ]
    if [ $way = openfirectl ]; then octl unregister $n >/dev/null
    else compose exec -T postgres psql -qAt -U openfire -d openfire -c "DELETE FROM ofUser WHERE username = '$n'" >/dev/null; fi; t=$SECONDS
    out=$(octl free $n 2>&1); show
    check "deleted by $way: openfirectl free waits until what it left is cleared ($((SECONDS - t)) s)" matches "^$n may be registered again"
    check "deleted by $way: and says that the file it sent stays and is nobody's" eval 'matches "The 1 files it sent stay, and count for nobody" && ! matches "Error"'
    octl register $n secret-new >/dev/null
    out=$(c finds $n@$DOMAIN secret-new bob@$DOMAIN); show
    check "deleted by $way: whoever has the name next finds nothing" \
        has "arrives: []" "archive: []" "nodes: []" "items: []" "private: []" "blocked: []" "contacts: []"
    check "deleted by $way: nor a push registration" [ "$(pushes_of $n)" = 0 ]
    check "deleted by $way: and has no place on another's list" matches "^another's list: error"
    out=$(octl quota-files $n 2>&1; octl quota-list 2>&1; compose exec -T openfire curl -s -o /dev/null -w 'the link: %{http_code}\n' "http://127.0.0.1:5445${sent#https://upload.$DOMAIN:443}"); show
    check "deleted by $way: the file is not theirs, is listed as nobody's, and its link still works" eval 'matches "null" && matches "^the link: 200"'
    out=$(c finds bob@$DOMAIN secret-bob bob@$DOMAIN); show
    check "deleted by $way: bob has what he and the old one wrote" matches "^archive: .*between $n and bob.*between $n and bob"
done
fi

# --- messages, a room, personal nodes, an upload
c send bob@$DOMAIN secret-bob ann@$DOMAIN "while you were away" >/dev/null
out=$(c recv ann@$DOMAIN secret-ann 3)
show
check "a message to someone offline is delivered" matches '^message bob@.*while you were away'
check "and is in the archive" matches '^archived bob@.*while you were away'
out=$(c info ann@$DOMAIN secret-ann $DOMAIN)
xep0313=("the archive is offered by XEP-0313 alone" eval 'matches "urn:xmpp:mam:2" && ! matches "urn:xmpp:archive"')
if [ -n "$patches" ]; then check "${xep0313[@]}"; else xfail "the Monitoring plugin has no 09-xep-0313-alone" "${xep0313[@]}"; fi
out=$(client xchat 5223 ann@$DOMAIN secret-ann bob@$DOMAIN secret-bob localhost localhost localhost 2>&1 || true)
show
check "messages each way, carbons, the archive in pages" \
    eval '! matches ": no$" && matches "archive with bob through localhost: a2b b2a in"'
out=$(c stanzaid bob@$DOMAIN secret-bob ann@$DOMAIN secret-ann "with an id")
show
check "a message carries the id its archive has (XEP-0359)" has "live: yes" "archive: once, the same id"
out=$(c forgedid ann@$DOMAIN secret-ann bob@$DOMAIN secret-bob)
show
check "on every device's copy too, and a forged one is taken off" \
    has "the receiver: the archive's id" "its other device: the archive's id" "the sender's other device: the archive's id"
out=$(c private ann@$DOMAIN secret-ann bob@$DOMAIN secret-bob)
show
patched 17-private-carbons "a message marked as private is on one device of the receiver's and on no other" \
    has "plain to one device: receiver 1 1, sender's other 1" "private to one device: receiver 1 0, sender's other 0, marked" \
        "private to the account: receiver 1 0, sender's other 0, marked" "no-copy to one device: receiver 1 0, sender's other 0"
room=room@conference.$DOMAIN
out=$(c ownroom ann@$DOMAIN secret-ann $room ann "hello room")
show
check "a room: occupant ids, stanza ids" has "made: result" "echo: occupant-id yes, stanza-id yes"
roomlog() { c mammuc bob@$DOMAIN secret-bob $room bob; }
sleep 2
out=$(roomlog)
show
check "its archive read by another" matches "^archived room@.*hello room"
# what one session writes at once has one date to the millisecond: the archive gives it back by its ids, in the order it
# came (openfire/patches/monitoring/03-page-order). Accounts and a room of their own: the other cases read their first page alone
for u in walter wendy; do octl register $u secret-$u >/dev/null; done
out=$(c burst walter@$DOMAIN secret-walter wendy@$DOMAIN secret-wendy 60 20
      c burst walter@$DOMAIN secret-walter wendy@$DOMAIN secret-wendy 60 20 burst@conference.$DOMAIN)
show
burst=("60 messages written at once come back from the archive once each, in the order sent, to a person and in a room" \
    eval 'matches "^burst: 60 sent, 60 back in [0-9]* pages, in order$" && matches "^burst in a room: 60 sent, 60 back in [0-9]* pages, in order$"')
if [ -n "$patches" ]; then check "${burst[@]}"; else xfail "the Monitoring plugin has no 03-page-order" "${burst[@]}"; fi
# rooms as other clients make them: Dino never sends the settings, Gajim turns "public logging" off
for u in dina dino gail late1 late2; do octl register $u secret-$u >/dev/null; done
out=$(c foreignroom dina@$DOMAIN secret-dina dino@$DOMAIN secret-dino byd@conference.$DOMAIN dino)
show
patched 08-open-new-rooms "a room made as Dino makes it is told to be new, open to others at once, and archived" \
    eval 'matches "^made: .*201" && has "other: joined" "archived first words"'
out=$(c foreignroom gail@$DOMAIN secret-gail dino@$DOMAIN secret-dino byg@conference.$DOMAIN gajim)
show
patched 10-room-archiving-field "one made as Gajim makes it, for members, keeps its history" \
    has "configured: result" "other: joined" "archived first words" "archive: result, complete: true"
out=$(c foreignroom gail@$DOMAIN secret-gail dino@$DOMAIN secret-dino byn@conference.$DOMAIN noarchive)
show
complete=("one without an archive says so at once" eval 'has "other: joined" "archive: result, complete: true" && ! matches "^archived"')
if [ -n "$patches" ]; then check "${complete[@]}"; else xfail "the Monitoring plugin has no 05-complete" "${complete[@]}"; fi
patched 18-archive-feature "and names no archive" has "names an archive: no"
out=$(c renameroom gail@$DOMAIN secret-gail byp@conference.$DOMAIN "A new name")
show
patched 26-room-limit-option "a new room is for 200, its owner's form offers that, and changing the name as Psi does leaves it" \
    has "limit: 200, offered: yes" "renamed: result" "name: A new name, limit: 200"
# messages at the very moment their receiver signs in, with nothing and with much waiting
out=$(c late late1@$DOMAIN secret-late1 late2@$DOMAIN secret-late2 20
      c late late1@$DOMAIN secret-late1 late2@$DOMAIN secret-late2 5 60)
show
patched 09-offline-race "what is written as somebody signs in comes at once, once, in order" \
    eval '[ "$(grep -c "at once, 0 at the next login, 0 lost, 0 twice, 0 out of order$" <<<"$out")" = 2 ]'
out=$(c resets late1@$DOMAIN secret-late1 10 "$(compose exec -T openfire hostname -i | cut -d' ' -f1)")
show
patched 22-lost-connection "a phone whose line is reset resumes its session, from another address too" has "10 lines reset: 10 resumed, 10 with the message sent meanwhile"
out=$(c lastitem ann@$DOMAIN secret-ann 15)
show
patched 19-publish-order "of three writes of one item at once the last one stays" has "15 rounds, wrong in the same session: 0, in a new one: 0"
# ann's node keeps one item; bob's, of the same name, ten. What is over the
# limit goes when Openfire stops
out=$(c pepput bob@$DOMAIN secret-bob urn:test:bookmarks 10 one two three
      c pepput ann@$DOMAIN secret-ann urn:test:bookmarks 1 one two three)
check "personal nodes take items" eval '[ "$(grep -c ": result$" <<<"$out")" = 6 ]'
out=$(c bookmark bob@$DOMAIN secret-bob one@example.org two@example.org)
show
patched 11-send-last-item "bookmarks with XEP-0402's own publish-options" \
    has "bookmark one@example.org: result" "bookmark two@example.org: result"
out=$(client upload1 localhost 5223 ann@$DOMAIN secret-ann httpfileupload.$DOMAIN http://localhost:5445 2>&1 || true)
show
check "an upload's URLs are under UPLOAD_URL" matches "^get https://upload.$DOMAIN:443/httpfileupload/"
check "put through 5445, read back there, CORS" eval 'matches "^put: 20[01]" && has "get: 200 same" "cors: *"'
get=$(sed -n 's/^get \(https.*\)/\1/p' <<<"$out")

# --- what our plugin adds for a logged-in account
if ours; then
    out=$(c firstblock ann@$DOMAIN secret-ann eve@$DOMAIN 'secret eve"1')
    show
    if grep -q blocking-open-sessions <<<"$patches"; then
        check "an account's first block holds for its open session, and ends with the unblock" \
            has "before: yes" "after the block: no" "after the unblock: yes"
    else check "a block and its end are taken" has "block: result" "unblock: result"; fi
    c register $DOMAIN holly secret-holly >/dev/null
    out=$(c cam holly@$DOMAIN secret-holly bob@$DOMAIN secret-bob)
    show
    check "who has access to the account (XEP-0494): told to the account alone" \
        has "disco: yes" "list: 4" "other disco: no" "other list: error forbidden" "other revoke: error forbidden"
    check "revoked: a token, a held session, one that is online" \
        eval 'has "phone resume: failed" "laptop token: accepted" && matches "^phone token: refused" && matches "^tablet token: refused" && matches "^desk: stream error policy-violation"'
    out=$(c moderate ann@$DOMAIN secret-ann bob@$DOMAIN secret-bob moderated@conference.$DOMAIN)
    show
    check "a room's moderator takes a message back (XEP-0425), no one else" \
        eval 'matches "^other: error" && has "owner: result" "the room is told: yes" "archive: the text no, a tombstone yes"'
    out=$(c push ann@$DOMAIN secret-ann bob@$DOMAIN Bob push.$DOMAIN tok-1 pushModule=demo "apushEncryptionPublicKey=$PUB" apushCalls=also)
    show
    check "ann enables push" has enabled "webpush key: yes"
    c send bob@$DOMAIN secret-bob ann@$DOMAIN "a text to push" >/dev/null
    wait_for 20 logged apushd 'demo push envelope' || true
    out=$(opened)
    show
    check "a message is pushed, sealed; the device's key opens it: bob, as the roster names him, not the text outside it" \
        eval 'matches "\"chat\":\"bob@$DOMAIN\"" && matches "\"name\":\"Bob\"" && ! logged apushd "a text to push"'
    c call bob@$DOMAIN secret-bob ann@$DOMAIN >/dev/null
    called() { out=$(opened); matches '"kind":"call"'; }
    check "a call too" wait_for 15 called

    compose stop postgres >/dev/null 2>&1
    out=$(c register $DOMAIN greta secret-greta; c send bob@$DOMAIN secret-bob ann@$DOMAIN "without a database")
    tail -4 <<<"$out" | cut -c1-200 | sed 's/^/      /'
    check "without its database no account is made" eval '! matches "^register greta: result"'
    compose start postgres >/dev/null 2>&1
    back() { out=$(c register $DOMAIN greta secret-greta); matches '^register greta: \(result\|error conflict\)'; }
    check "with PostgreSQL back registration works" wait_for 60 back
    out=$(octl tombstones; c cam holly@$DOMAIN secret-holly bob@$DOMAIN secret-bob; c recv ann@$DOMAIN secret-ann 1)
    check "and the names, the clients' list and the archive" eval 'has dave "disco: yes" && matches "^client laptop" && matches "while you were away"'
fi

# --- components, TURN, other servers
out=$(client component localhost 5347 push.$DOMAIN wrong
      client component localhost 5347 mux.$DOMAIN "$(secret MUX_SECRET)"
      client component localhost 5347 other.$DOMAIN "$(secret PUSH_SECRET)") || true
check "a component with a wrong secret, a part that is off, an unknown name: refused" eval '! matches "handshake: ok"'
compose stop apushd >/dev/null 2>&1
msg() { echo "<message type='chat' from='$1' to='ann@$DOMAIN'><body>$2</body></message>"; }
out=$(client comptry localhost 5347 push.$DOMAIN "$(secret PUSH_SECRET)" "$(msg push.$DOMAIN "from its name")" "$(msg x@push.$DOMAIN "from its user")" \
          "$(msg x@push.$DOMAIN "to be kept" | sed "s|</message>|<store xmlns='urn:xmpp:hints'/></message>|")"
      client comptry localhost 5347 push.$DOMAIN "$(secret PUSH_SECRET)" "$(msg other.$DOMAIN "another sender")") || true
show
compose start apushd >/dev/null 2>&1
out=$(c recv ann@$DOMAIN secret-ann 3)
check "a component's messages from its own domain arrive" eval 'matches "from its name" && matches "from its user"'
kept=("what a component's user writes is in the archive once, what the component itself says is not" eval 'matches "^archived x@.*to be kept" && [ "$(grep -c "^archived x@.*from its user" <<<"$out")" = 1 ] && ! matches "^archived.*from its name"')
if [ -n "$patches" ]; then check "${kept[@]}"; else xfail "the Monitoring plugin has no 07-component-chat" "${kept[@]}"; fi
patched sender-check "and no others (the sender check)" eval '! matches "another sender"'
out=$(c turn ann@$DOMAIN secret-ann turn)     # the service turn, a container of its own
show
check "TURN over udp and tcp with XEP-0215's credentials, the relay at IP" \
    has "udp given password: relay $IP in range" "tcp given password: relay $IP in range"
check "not with a wrong password, nor to the loopback or a private network" \
    eval 'has "udp wrong password: refused 401" "udp peer 8.8.8.8: allowed" && matches "udp peer 127.0.0.1: refused" && matches "udp peer 10.0.0.1: refused"'
out=$(c services ann@$DOMAIN secret-ann)
show
check "the domain's services in disco, no SOCKS5 proxy among them" eval 'matches "conference.$DOMAIN .*httpfileupload.$DOMAIN.* pubsub.$DOMAIN" && ! matches "proxy\."'
out=$(client s2splain localhost 5269 $DOMAIN elsewhere.test 2>&1 || true)
show
check "another server without TLS is refused" has "starttls: required" "dialback without TLS: refused"

# --- a new certificate, the server and the clients' connections left as they are
fingerprint() {   # of what is served on 5223, 5222 (STARTTLS) and 5443
    "$ENGINE" run --rm --network "container:$(compose ps -q openfire)" --entrypoint sh "$IMAGE" -c "
for o in '-connect localhost:5223' '-connect localhost:5222 -starttls xmpp -xmpphost $DOMAIN' '-connect localhost:5443'; do
    openssl s_client \$o -servername $DOMAIN </dev/null 2>/dev/null | openssl x509 -noout -fingerprint -sha256 2>/dev/null; done | sort -u"
}
old=$(fingerprint) t0=$(started)
client steady localhost 5222 ann@$DOMAIN secret-ann 40 > "$state/steady-5222" 2>&1 & a=$!
client steady localhost 5223 bob@$DOMAIN secret-bob 40 > "$state/steady-5223" 2>&1 & b=$!
sleep 5
mk certs-selfsigned >/dev/null
changed() { new=$(fingerprint); [ -n "$new" ] && [ "$new" != "$old" ] && [ "$(wc -l <<<"$new")" = 1 ]; }
check "a new certificate in certs/ is served on 5222, 5223 and 5443" wait_for 90 changed
check "in the same container" [ "$(started)" = "$t0" ]
wait $a || true; wait $b || true
for p in 5222 5223; do
    out=$(cat "$state/steady-$p"); show
    patched certificate-reload "and a client connected before on $p goes on (certificate reload)" has "connection: whole"
done

# --- down and up
mk down >/dev/null 2>&1
mk up >/dev/null 2>&1
check "make down, make up" wait_for 120 up
sleep 3
out=$(c recv ann@$DOMAIN secret-ann 1; roomlog; client fetch "$get" http://localhost:5445 2>&1 || true)
check "the accounts, the archive, the room and the upload are still there" \
    eval 'matches "^archived bob@.*while you were away" && matches "^archived room@.*hello room" && matches "^fetch: 200"'
out=$(c roomhistory bob@$DOMAIN secret-bob $room bob)
show
patched instant-room "a room made with the defaults is there after the restart, with what was said in it" eval 'has joined && matches "^history room@.*hello room"'
out=$(c pepids ann@$DOMAIN secret-ann urn:test:bookmarks)
check "ann's node has its newest item ($out)" has "items: three"
out=$(c pepids bob@$DOMAIN secret-bob urn:test:bookmarks)
patched pubsub-purge "bob's has all of his ($out)" has "items: one three two"
if ours; then
    # the account quota, 4 MiB for the test in place of 128
    LIMIT=4194304
    part() { octl quota "$1" | awk -v p="$2" '$1 == p { print $2 }'; }
    property plugin.anotherim.quota.limit $LIMIT
    for u in quinn rita; do c register $DOMAIN $u secret-$u >/dev/null; done
    out=$(client pepquota localhost 5223 quinn@$DOMAIN secret-quinn $LIMIT 1 2>&1 || true)
    show
    check "the quota: personal nodes filled to the byte, more refused: resource-constraint, wait" \
        has "accepted: 20 of 200000 bytes" "the next: error resource-constraint wait" "filled to the limit: result" "one item more: error resource-constraint wait"
    check "what does not grow the account taken, a retract makes room" \
        has "a replace with one byte more: error resource-constraint wait" "a replace with less: result" "back to the limit: result" \
            "a new item in its room: result" "and one more: error resource-constraint wait"
    c keep rita@$DOMAIN secret-rita >/dev/null
    c mamfill quinn@$DOMAIN secret-quinn rita@$DOMAIN 30 200000 >/dev/null
    past() { [ "$(part rita mam)" -gt 6000000 ]; }
    check "an archive goes past it" wait_for 30 past
    # Openfire writes the 30000 bytes of her node up to 20 seconds late
    written() { [ "$(part rita pep)" -ge 30000 ]; }
    check "her node is written too" wait_for 40 written
    pep=$(part rita pep)
    out=$(octl quota-cleanup)
    show
    gone=$(sed -n "s/^rita@$DOMAIN: \([0-9]*\) archived messages .*/\1/p" <<<"$out")
    total=$(part rita total)
    check "the oldest messages go, no more than it takes ($total)" [ "$total" -le $LIMIT -a $((total + 210000)) -gt $LIMIT ]
    left="$(part quinn mam)/$(part rita pep)"
    check "all of them for the account whose nodes fill it, the nodes left ($left)" [ "$left" = "0/$pep" ]
    out=$(c held rita@$DOMAIN secret-rita)
    show
    check "the archive begins after what went; the vCard and the node are there" \
        has "mam: $((30 - ${gone:-0})) first m${gone:-0} last m29" "vcard photo: 20000" "pep k1: yes"
    # (the timer may come between the two messages and take them one by one: all its lines are counted)
    timed() { compose logs --no-log-prefix openfire 2>&1 | sed -n 's/.*quinn is past its quota: its \([0-9]*\) oldest.*/\1/p' | awk '{n += $1} END {print n + 0}'; }
    before=$(timed)
    property plugin.anotherim.quota.interval 3
    c mamfill quinn@$DOMAIN secret-quinn rita@$DOMAIN 2 200000 >/dev/null
    both() { [ "$(timed)" -ge $((before + 2)) ]; }
    check "the timer does the same" wait_for 60 both
    property plugin.anotherim.quota.interval 3600
    property plugin.anotherim.quota.limit 134217728
fi
check "no stanza is in the log" eval '! logged openfire "<body>\|<message\|while you were away"'

# --- the parts whose images are here
parts=()
! "$ENGINE" image inspect "$MUX_IMAGE" >/dev/null 2>&1 || parts+=(WITH_MUX=yes ENABLE_GUESTS=1 CONVERTED=1 ENABLE_ROOMS_BY_JOIN=1)   # the rooms of its own are left behind
! "$ENGINE" image inspect "$TACKYGRAM_IMAGE" >/dev/null 2>&1 || parts+=(WITH_TELEGRAM=1 TELEGRAM_API_ID=1 TELEGRAM_API_HASH=x)
! "$ENGINE" image inspect "$DELTAGRAM_IMAGE" "$MAILHOST_IMAGE" >/dev/null 2>&1 || parts+=(WITH_MAIL=1 MAIL_ADMIN=ann ENABLE_MAIL_FOR_STRANGERS=1)
if [ ${#parts[@]} -gt 0 ]; then
    echo "      with ${parts[*]}"
    compose down >/dev/null 2>&1
    menv "${parts[@]}" | sed 's/^/      /'
    files
    mk up >/dev/null 2>&1 || true
    check "make up with them" wait_for 120 up
fi
case " ${parts[*]:-} " in *" WITH_MUX=yes "*)
    wait_for 90 logged mux "connected as conference.$DOMAIN" || true
    check "the group rooms' component is connected, its certificate copied" logged mux "connected as conference.$DOMAIN"
    out=$(c muxroom ann@$DOMAIN secret-ann conference.$DOMAIN lounge)
    check "a user makes a room there ($out)" matches '^created lounge@conference'
    out=$(c offer $DOMAIN)
    if [[ " $plugins " = *" anotherim "* ]]; then
        check "the rooms' guests may log in ($(head -1 <<<"$out"))" matches '^sasl: ANONYMOUS '
        # the last ones: the plugin goes, and with the container it comes back
        out=$(c anon $DOMAIN nopow; c anon $DOMAIN wrong; c anon $DOMAIN pow; client wsguest localhost 5443 /ws/ $DOMAIN 2>&1 || true)
        show
        check "with a proof of work alone, over the WebSocket too" \
            eval '[ "$(grep -c "^anonymous: refused not-authorized" <<<"$out")" = 2 ] && has "anonymous: accepted" "websocket guest, nopow: failure" "websocket guest, pow: success"'
        guest_checks
        out=$(c register $DOMAIN guest-ada secret-ada; c muxlink ann@$DOMAIN secret-ann conference.$DOMAIN byinvitation guest-ada@$DOMAIN secret-ada)
        show
        # MUX before 0.4 lets no guest in by the link of an ordinary client's join, 0.4 as a guest
        check "by a MUX room's link an account comes in as a member, one named guest-ada too, a guest never" \
            eval 'has "account: affiliation member, role participant" && matches "^guest: \(affiliation none, role participant\|refused error registration-required\)$"'
        check "and a guest without the link not at all" matches '^nolink: refused '
        property plugin.anotherim.guests.max-sessions 2
        out=$(c anonhold $DOMAIN 4 0)
        check "no more guests at once than guests.max-sessions ($out)" has "held: 2 of 4"
        property plugin.anotherim.guests.max-sessions 1000
        property plugin.anotherim.guests.max-logins 1000
        c anonhold $DOMAIN 1 45 > "$state/unload" & a=$!
        wait_for 60 grep -q '^held' "$state/unload" || true
        compose exec -T openfire rm /opt/openfire/plugins/anotherim.jar
        wait $a || true
        out=$(cat "$state/unload"; c anon $DOMAIN nopow; c offer $DOMAIN)
        show
        check "the plugin unloaded: its guests' sessions end, and there are no new ones" \
            eval 'has "held: 1 of 1" "later: 0" && matches "^anonymous: refused" && ! matches "^sasl: ANONYMOUS"'
    else
        check "without our plugin the rooms take no guests" eval '! matches ANONYMOUS'
    fi ;;
esac
case " ${parts[*]:-} " in *" WITH_TELEGRAM=1 "*)
    wait_for 60 logged tackygram "connected as telegram.$DOMAIN" || true
    check "the Telegram gateway is connected" logged tackygram "connected as telegram.$DOMAIN"
    out=$(c info ann@$DOMAIN secret-ann telegram.$DOMAIN)
    check "and answers a user ($out)" matches '^info: result'
    check "it finds the uploads" eval '! logged openfire "upload\.$DOMAIN.*nable to"'
    if [[ " $plugins " = *" privilege "* ]]; then
        # stand-ins under the gateway's and the push daemon's names, the first with the gateway's grant
        compose stop tackygram apushd >/dev/null 2>&1
        for u in bob carol; do octl password $u secret-$u >/dev/null; done
        # (2026-12-25, once, on Docker: ann's requests had no answer for eleven seconds. Its threads as they stand
        # then go into its log, and the log from here on is shown when the case is red)
        since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
        for s in 5 9 13; do sleep $s; compose exec -T openfire sh -c 'kill -3 $(pidof java)' </dev/null >/dev/null 2>&1 || true; done & dumps=$!
        out=$("$ENGINE" run --rm --network "container:$(compose ps -q openfire)" -v "$here:/t:ro,z" "$PYTHON_IMAGE" \
            python3 /t/openfire-privilege.py localhost $DOMAIN telegram "$(secret TELEGRAM_SECRET)" push "$(secret PUSH_SECRET)" 2>&1 || true)
        show
        check "it acts for the users in what it was granted, no more, and a component without a grant not at all (XEP-0356)" \
            eval 'matches "^ok " && ! matches "FAIL\|Traceback"'
        wait $dumps 2>/dev/null || true
        ! matches "FAIL\|Traceback" || compose logs --no-log-prefix --since "$since" openfire 2>&1 | sed 's/^/      openfire: /'
        bookmarks=$(sed -n 's/^TELEGRAM_BOOKMARKS=//p' "$state/settings.env")
        check "the rooms' bookmarks, and their node's options, are in its grant from tackygram 0.7 on ($TACKYGRAM_IMAGE: $bookmarks)" [ "$bookmarks" = "$(sql "SELECT count(*)
            FROM ofProperty WHERE name = 'plugin.privilege.grant.telegram.$DOMAIN' AND propValue LIKE '%; iq both http://jabber.org/protocol/pubsub node urn:xmpp:bookmarks:1; iq both http://jabber.org/protocol/pubsub#owner node urn:xmpp:bookmarks:1'")" ]
        client grants localhost 5347 telegram.$DOMAIN "$(secret TELEGRAM_SECRET)" 25 > "$state/grants" 2>&1 & a=$!
        told() { [ "$(grep -c '^grant:' "$state/grants")" = "$1" ]; }
        wait_for 15 told 1 || true
        property plugin.privilege.grant.telegram.$DOMAIN "message outgoing"
        wait_for 5 told 2 || true
        property plugin.privilege.grant.telegram.$DOMAIN "message outgoing; no such thing"
        wait $a || true
        out=$(cat "$state/grants")
        show
        check "a grant changed while it is connected is told at once, one with a mistake is none" \
            [ "$out" = "$(printf 'grant: iq=namespaces message=outgoing roster=both\ngrant: message=outgoing\ngrant: ')" ]
    fi ;;
esac
case " ${parts[*]:-} " in *" WITH_MAIL=1 "*)
    wait_for 60 logged deltagram "connected as delta.$DOMAIN" || true
    check "the Delta Chat gateway is connected" logged deltagram "connected as delta.$DOMAIN"
    out=$(c info ann@$DOMAIN secret-ann delta.$DOMAIN)
    check "and answers a user ($out)" matches '^info: result'
    check "ordinary mail's component is connected too" logged deltagram "connected as email.$DOMAIN"
    greets() { compose exec -T mailhost bash -c 'exec 3<>/dev/tcp/127.0.0.1/25; read -r -t 10 l <&3; [[ $l == 220* ]]' 2>/dev/null; }
    check "its mail server answers" wait_for 120 greets
    if [[ " $plugins " = *" privilege "* ]]; then
        compose stop deltagram >/dev/null 2>&1
        out=$(client grants localhost 5347 delta.$DOMAIN "$(secret DELTA_SECRET)" 4)
        check "it has its grant ($out)" [ "$out" = "grant: iq=namespaces message=outgoing presence=roster roster=both" ]
    fi ;;
esac
if [[ " ${parts[*]:-} " = *" WITH_MUX=yes "* && " $plugins " = *" anotherim "* ]]; then
    # the parts' certificate: the sidecar writes where root alone may, and brings a new one after its restart
    leaf() { compose exec -T "$1" openssl x509 -in /tls/cert.pem -noout -fingerprint -sha256 2>/dev/null; }
    mk certs-selfsigned >/dev/null
    want=$(compose exec -T openfire sh -c 'cat /certs/*.pem | openssl x509 -noout -fingerprint -sha256' 2>/dev/null)
    for p in mux-tls tackygram-tls; do
        [ -n "$(compose ps -q $p 2>/dev/null)" ] || continue
        out=$(compose exec -T $p stat -c %u /tls 2>&1); check "$p: its volume is root's ($out)" [ "$out" = 0 ]
        compose restart $p >/dev/null 2>&1
        renewed() { [ -n "$want" ] && [ "$(leaf $p)" = "$want" ]; }
        check "$p: a certificate that was replaced is there after its restart" wait_for 60 renewed
    done
    # the last one: the plugin's jar is there, so that guests are wanted, and cannot be loaded
    compose exec -T openfire sh -c 'echo broken > /opt/openfire/plugins/anotherim.jar'
    compose restart openfire >/dev/null 2>&1
    offered() { out=$(c offer $DOMAIN); matches '^sasl: .*SCRAM-SHA-256'; }
    check "with a plugin of ours that cannot be loaded Openfire starts" wait_for 120 offered
    sleep 10   # the plugins are loaded after the ports open
    out=$(c offer $DOMAIN; c anon $DOMAIN nopow; echo "wanted: $(sql "SELECT propvalue FROM ofproperty WHERE name='plugin.anotherim.guests.on'")")
    show
    check "and offers no anonymous login, though guests are wanted" \
        eval 'has "wanted: true" && matches "^sasl: .*SCRAM-SHA-256" && matches "^anonymous: refused no ANONYMOUS" && ! matches "^sasl.*: .*ANONYMOUS"'
fi
# a hook that throws is logged and the server goes on: no row above sees it. Its database was taken away once, and a grant was written wrong
out=$(compose logs --no-log-prefix openfire 2>&1 | tests/openfire-faults.sh org.postgresql.util.PSQLException java.net.UnknownHostException "grants nothing: 'no' is not") || true
show
check "no exception of our plugins or of a class our patches change in the whole log" [ -z "$out" ]
[ "$fail" = 0 ] || compose logs --tail 60 2>&1 | tail -150
exit $fail
