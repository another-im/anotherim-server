#!/usr/bin/env bash
# The proof of work a client meets on a server that takes new people: the
# registration's form, the web page that solves it for a client that cannot,
# rooms behind a CAPTCHA, invitations. One script and one set of answers for
# every server that has it, so what passes on both is the same on both.
#
#   tests/captcha.sh [ejabberd|prosody|openfire]     `make test-captcha [SERVER=openfire]`
#
# IMAGE, APUSHD_IMAGE and MUX_IMAGE are the images; BROWSER_IMAGE is made of
# tests/captcha/browser.Dockerfile when it is not there. The clients are
# tests/captcha/client.py and, in a browser, tests/captcha/solve.mjs. The
# rig's network has no way out. Checked: the registration's form and a
# room's challenge word by word, against the text below; no account without
# a proof, one a proof; the rooms, step by step (client.py rooms); the page
# in a phone's browser: its script alone, nothing asked elsewhere, the
# answer shown, pasted into the client's form (Gajim, Dino) or sent from the
# page (Conversations); its answers to what is no challenge; somebody from a
# component; an invited person is asked for none, whom they invite is; a
# challenge that runs out; the option after a restart; a guest at a
# room's door (with MUX_IMAGE on the machine, since guests come with MUX=1); one account of an
# address in ten minutes; no error in the log. KEEP=1 leaves the project. ~6 min.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-${SERVER:-ejabberd}}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
case $SERVER in ejabberd | prosody | openfire) ;; *) echo "tests/captcha.sh: $SERVER has no proof of work before a registration"; exit 2 ;; esac
# on Prosody both are off unless asked for
[ $SERVER != prosody ] || open="OPEN_REGISTRATION=1 USER_INVITES=1"
IMAGE=${IMAGE:?IMAGE=<the $SERVER image>}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:0.6.0-rc2}
MUX_IMAGE=${MUX_IMAGE:-dev.another.im/another-im/mux:0.4.0-rc2}
BROWSER_IMAGE=${BROWSER_IMAGE:-localhost/anotherim-captcha-browser:1}
project anotherim-captcha-test-$SERVER
project_free
DOMAIN=captcha-$SERVER.test
state=$root/state/$DOMAIN
cd "$root"
mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
menv() { mk env IP=192.0.2.90 SERVER=$SERVER IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" POW_DIFFICULTY=2 ${open:-} "$@" 2>&1; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || "$ENGINE" unshare rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: COMPOSE_PROJECT_NAME=$COMPOSE_PROJECT_NAME COMPOSE_FILE=$COMPOSE_FILE $COMPOSE --env-file $state/compose.env down -v"; return; fi
    [ ! -f "$state/rig.yaml" ] || compose down -v >/dev/null 2>&1 || true
    wipe
}
on_exit cleanup
wipe
"$ENGINE" image exists "$BROWSER_IMAGE" 2>/dev/null \
    || "$ENGINE" build -q -t "$BROWSER_IMAGE" -f "$here/captcha/browser.Dockerfile" "$here/captcha" >/dev/null

menv REGISTRATION_TIMEOUT=infinity >/dev/null
{ echo "services:"
  echo "  $SERVER: {ports: !reset [], cpus: 1.2, mem_limit: 1500m, logging: {driver: k8s-file}, networks: {default: {aliases: [$DOMAIN]}}}"
  [ "$SERVER" = ejabberd ] || echo "  turn: {ports: !reset []}"
  echo "  postgres: {cpus: 0.4, command: [postgres, -c, fsync=off, -c, synchronous_commit=off]}"
  echo "networks:"
  echo "  default: {internal: true}"; } > "$state/rig.yaml"
export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$state/rig.yaml
mk certs-selfsigned >/dev/null
up() { grep -qi 'is running' <<<"$(mk status 2>&1)"; }
keep_log() { compose logs --no-log-prefix $SERVER >> "$state/server.log" 2>/dev/null || true; }    # a change of a setting makes the container anew
start() { [ ! -f "$state/up.log" ] || keep_log; mk up >"$state/up.log" 2>&1 || { tail -20 "$state/up.log"; exit 1; }
    wait_for 240 up || { compose logs --tail 40 $SERVER; exit 1; }; }
start
id() { compose ps -q $SERVER; }
run() {  # run ARGS...: tests/captcha/client.py
    "$ENGINE" run --rm --cpus 0.5 --network "container:$(id)" -v "$here/xmpp-client.py:/c.py:ro,z" -v "$here/captcha/client.py:/p.py:ro,z" "$PYTHON_IMAGE" python3 /p.py "$@" 2>&1
}
part() {  # part TITLE ARGS...: its lines are the checks
    local rc=0
    echo "--- $1"
    run "${@:2}" || rc=$?
    [ $rc = 0 ] || { [ $rc = 1 ] || echo "FAIL  $1: the client ended with $rc"; fail=1; }
}
client() { xmpp_client "container:$(id)" "$@"; }
browser() {
    "$ENGINE" run --rm --cpus 1 --network "container:$(id)" --memory 2g -e "HOSTS=MAP $DOMAIN 127.0.0.1" \
        -v "$here/captcha/solve.mjs:/opt/pw/solve.mjs:ro,z" "$BROWSER_IMAGE" node /opt/pw/solve.mjs "$@" 2>&1 || true
}
url_in() {  # url_in FILE PREFIX: the challenge page's address on FILE's line that starts with PREFIX (30 s)
    local u
    for _ in $(seq 60); do
        u=$(sed -n "s|^$2.*\\(https://[^ ]*/captcha/[A-Za-z0-9]*\\).*|\\1|p" "$1" | head -1)
        [ -n "$u" ] && { echo "$u"; return; }
        sleep 0.5
    done
    echo none
}
show() { sed 's/^/      /' <<<"$1"; }
has_in() { local t=$1 l; shift; for l; do grep -qxF "$l" <<<"$t" || return 1; done; }
for u in ann bob carol dave erin gina; do
    case $SERVER in
        ejabberd) compose exec -T ejabberd ejabberdctl register $u $DOMAIN secret-$u ;;
        prosody) compose exec -T prosody prosodyctl register $u $DOMAIN secret-$u ;;
        openfire) compose exec -T openfire openfirectl register $u secret-$u ;;
    esac >/dev/null 2>&1 || { echo "FAIL  $u is not registered"; exit 1; }
done

echo "--- the forms, word by word"
expected() { cat <<EOF
iq {jabber:client} id="sid1" type="result"
  query {jabber:iq:register}
    x {jabber:x:data} type="form"
      instructions {jabber:x:data} If your client cannot solve the proof of work, open https://$DOMAIN:5443/captcha/ID and enter the answer it shows.
      instructions {jabber:x:data} Choose a username and password to register with this server
      field {jabber:x:data} type="hidden" var="FORM_TYPE"
        value {jabber:x:data} jabber:iq:register
      field {jabber:x:data} label="User" type="text-single" var="username"
        required {jabber:x:data}
      field {jabber:x:data} label="Password" type="text-private" var="password"
        required {jabber:x:data}
      field {jabber:x:data} label="Attribute 'to' of stanza that triggered challenge" type="hidden" var="from"
        value {jabber:x:data} $DOMAIN
      field {jabber:x:data} label="Challenge ID" type="hidden" var="challenge"
        required {jabber:x:data}
        value {jabber:x:data} ID
      field {jabber:x:data} label="Stanza ID" type="hidden" var="sid"
        value {jabber:x:data} sid1
      field {jabber:x:data} label="LABEL" type="text-single" var="SHA-256"
        required {jabber:x:data}
    instructions {jabber:iq:register} You need a client that supports x:data and CAPTCHA to register
message {jabber:client} from="forms@conference.$DOMAIN" id="ID"
  body {jabber:client} Your subscription request and/or messages to forms@conference.$DOMAIN have been blocked. To unblock your subscription request, visit https://$DOMAIN:5443/captcha/ID
  x {jabber:x:oob}
    url {jabber:x:oob} https://$DOMAIN:5443/captcha/ID
  captcha {urn:xmpp:captcha}
    x {jabber:x:data} type="form"
      instructions {jabber:x:data} If your client cannot solve the proof of work, open https://$DOMAIN:5443/captcha/ID and enter the answer it shows.
      field {jabber:x:data} type="hidden" var="FORM_TYPE"
        value {jabber:x:data} urn:xmpp:captcha
      field {jabber:x:data} label="Attribute 'to' of stanza that triggered challenge" type="hidden" var="from"
        value {jabber:x:data} forms@conference.$DOMAIN/nick
      field {jabber:x:data} label="Challenge ID" type="hidden" var="challenge"
        required {jabber:x:data}
        value {jabber:x:data} ID
      field {jabber:x:data} label="Stanza ID" type="hidden" var="sid"
        value {jabber:x:data} j-nick
      field {jabber:x:data} label="LABEL" type="text-single" var="SHA-256"
        required {jabber:x:data}
  no-store {urn:xmpp:hints}
EOF
}
out=$(run forms $DOMAIN ann bob) || true
check "the registration's form and a room's challenge are what they are on every server" [ "$out" = "$(expected)" ]
diff <(expected) <(echo "$out") | sed 's/^/      /' || true

part "registration" register $DOMAIN rita
part "a room behind it" rooms $DOMAIN ann bob carol dave
if [ $SERVER = ejabberd ]; then
    echo "--- a subscription to a room behind it (MUC/Sub, ejabberd's alone)"
    out=$(client powroom localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" secret-bob "sub@conference.$DOMAIN" "carol@$DOMAIN" secret-carol 2>&1) || true
    show "$out"
    check "a stranger's subscription is asked the same proof, and taken once it is solved" \
        has_in "$out" "subscribe challenge: FORM_TYPE,from,challenge,sid,SHA-256" "subscribe answer: result" "subscribed: result" "room alive: yes"
    check "who is in the room subscribes unasked, and who subscribed comes in unasked" \
        has_in "$out" "occupant subscribe challenge: none" "occupant subscribed: result" "subscriber join challenge: none (joined)" "room alive after: yes"
fi
# a part's name with nobody behind it here; on ejabberd push.<domain> hears this server's accounts alone, and no room
if [ $SERVER = ejabberd ]; then
    part "somebody of a component" component $DOMAIN telegram 5350 \
        "$(sed -n 's/^EJABBERD_MACRO_TELEGRAM_COMPONENT=.*password: \([A-Za-z0-9]*\).*/\1/p' "$state/secrets.env")" ann
else
    compose stop apushd >/dev/null 2>&1   # its name is taken by the test
    part "somebody of a component" component $DOMAIN push 5347 "$(sed -n 's/^PUSH_SECRET=//p' "$state/$SERVER.env")" ann
    compose start apushd >/dev/null 2>&1
fi
part "invitations" invited $DOMAIN rita ivan ines

echo "--- the web page, at the difficulty people meet (6)"
menv POW_DIFFICULTY=6 >/dev/null; export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$state/rig.yaml
start
part "the option after a restart" kept $DOMAIN ann forms@conference.$DOMAIN erin
work=$(mktemp -d); mkfifo "$work/in"
client webroom localhost 5223 "ann@$DOMAIN" secret-ann "dave@$DOMAIN" secret-dave "web@conference.$DOMAIN" >"$work/out" 2>&1 & pid=$!
url=$(url_in "$work/out" "body url: ")
out=$(browser page "$url" phone send); wait $pid || true; out2=$(cat "$work/out")
show "$out"; show "$out2"
check "a phone's browser solves a room's challenge by the page's script alone, nothing refused by the policy" \
    has_in "$out" "secure context: yes" "status: Your browser is solving a proof of work. Keep this page open." "send button: yes" "csp violations: 0"
check "sent from the page it lets the person in, whose client shows no form" \
    eval 'grep -q "^answer: 200 The CAPTCHA is valid" <<<"$out" && has_in "$out2" "joined: yes"'
http() {  # http METHOD URL [BODY]: the status (by python: Prosody's image has no curl)
    "$ENGINE" run --rm --network "container:$(id)" "$PYTHON_IMAGE" python3 -c '
import http.client, ssl, sys
method, url, body = (sys.argv[1:] + [""])[:3]
host, path = url[len("https://"):].split("/", 1)
c = http.client.HTTPSConnection("127.0.0.1", 5443, timeout=20, context=ssl._create_unverified_context())
c.request(method, "/" + path, body or None, {"Host": host, "Content-Type": "application/x-www-form-urlencoded"})
print(c.getresponse().status)' "$@"
}
counter=$(sed -n 's/^posted: counter=//p' <<<"$out")
check "the same answer again finds nothing (404)" [ "$(http POST "$url" "counter=$counter")" = 404 ]
check "an address that is no challenge's: 404" [ "$(http GET "https://$DOMAIN:5443/captcha/%3Cscript%3E")" = 404 ]
paste() {  # paste PREFIX ARGS...: the client's page solved in the browser, its answer pasted into the client
    "$ENGINE" run --rm -i --network "container:$(id)" -v "$here/xmpp-client.py:/c.py:ro,z" "$PYTHON_IMAGE" python3 /c.py "${@:2}" <"$work/in" >"$work/out" 2>&1 & pid=$!
    exec 3>"$work/in"
    url=$(url_in "$work/out" "$1")
    out=$(browser page "$url")
    sed -n 's/^shown: //p' <<<"$out" >&3; exec 3>&-
    wait $pid || true; out2=$(cat "$work/out")
    show "$out"; show "$out2"
}
paste "instructions: " webroom localhost 5223 "ann@$DOMAIN" secret-ann "gina@$DOMAIN" secret-gina "web2@conference.$DOMAIN" paste
check "the answer shown, pasted into a room's form, lets the person in (Gajim)" has_in "$out2" "answer: result" "joined: yes"
paste "form instructions: " webregister localhost 5223 $DOMAIN hank secret-hank
check "and into the registration's form, makes the account (Gajim, Dino); that page sends nothing" \
    eval 'has_in "$out" "send button: no" "csp violations: 0" && has_in "$out2" "ping: result" "register hank: result"'
client webroom localhost 5223 "ann@$DOMAIN" secret-ann "carol@$DOMAIN" secret-carol "web3@conference.$DOMAIN" >"$work/out" 2>&1 & pid=$!
url=$(url_in "$work/out" "body url: ")
check "a wrong answer to the page: 401" [ "$(http POST "$url" counter=1)" = 401 ]
wait $pid || true
check "and the join is refused with it" has_in "$(cat "$work/out")" "join error: not-authorized"
rm -rf "$work"

part "a challenge that runs out" late $DOMAIN ann erin
# guests come with MUX=1 alone
"$ENGINE" image exists "$MUX_IMAGE" 2>/dev/null && mux=1 || mux=0
menv REGISTRATION_TIMEOUT=600 POW_DIFFICULTY=2 MUX=$mux MUX_IMAGE="$MUX_IMAGE" >/dev/null
export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$state/rig.yaml:$(tests/noports.sh "$state")
start
if [ $mux = 1 ]; then part "a guest" guest $DOMAIN ann; else echo "--    a guest: not tried, $MUX_IMAGE is not on this machine"; fi
part "one account of an address in ten minutes" timeout $DOMAIN otto olga

keep_log; log=$(cat "$state/server.log")
errors=$(case $SERVER in
    openfire) grep -E -A3 '^[0-9: .-]* ERROR|Exception' <<<"$log" ;;
    prosody) grep -E $'[ \t]error\t' <<<"$log" ;;
    *) grep -E '\[(error|critical)\]' <<<"$log" ;; esac || true)
check "no error in the server's log ($(wc -l <<<"$log") lines)" [ -z "$errors" ]
head -20 <<<"$errors" | cut -c1-300 | sed 's/^/      /'
check "no password in it" eval '! grep -q "secret-" <<<"$log"'
[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
