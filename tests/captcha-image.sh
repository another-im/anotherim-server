#!/usr/bin/env bash
# CAPTCHA_ENABLED=image, live: a picture of characters before a registration
# and a room's join, on every server with the same answers.
#
#   tests/captcha-image.sh [ejabberd|prosody|openfire]     `make test-captcha-image [SERVER=openfire]`
#
# IMAGE and APUSHD_IMAGE; BROWSER_IMAGE as for tests/captcha.sh; with
# OLD_IMAGE, one of the server without the picture, that make up refuses it.
# The pictures are the image's own program's. A script in its place keeps
# what it writes, so that the client (tests/captcha/picture.py) knows what a
# person reads. Checked: the form and a room's challenge word by word; right,
# wrong, used up, small letters, after five minutes; sixty a minute; the
# address and the page, in a phone's browser too; rooms; no text and no
# argument where others could read it; make show. KEEP=1 leaves the project. ~9 min.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-${SERVER:-ejabberd}}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
IMAGE=${IMAGE:?IMAGE=<the $SERVER image>}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:0.6-rc3}
BROWSER_IMAGE=${BROWSER_IMAGE:-localhost/anotherim-captcha-browser:1}
project anotherim-captcha-image-$SERVER
project_free
DOMAIN=picture-$SERVER.test
state=$root/state/$DOMAIN
work=$(mktemp -d)
cd "$root"
mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
menv() { mk env IP=192.0.2.90 SERVER=$SERVER IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" "$@" 2>&1; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: COMPOSE_PROJECT_NAME=$COMPOSE_PROJECT_NAME COMPOSE_FILE=$COMPOSE_FILE $COMPOSE --env-file $state/compose.env down -v; $work"; return; fi
    [ ! -f "$state/rig.yaml" ] || compose down -v >/dev/null 2>&1 || true
    wipe; rm -rf "$work" 2>/dev/null || as_root rm -rf "$work"
}
on_exit cleanup
wipe
"$ENGINE" image inspect "$BROWSER_IMAGE" >/dev/null 2>&1 \
    || "$ENGINE" build -q -t "$BROWSER_IMAGE" -f "$here/captcha/browser.Dockerfile" "$here/captcha" >/dev/null

mkdir -m 0755 "$work/real"; mkdir -m 0777 "$work/told"; chmod 0755 "$work"
box=$("$ENGINE" create "$IMAGE"); "$ENGINE" cp "$box:/usr/local/bin/captcha-image" "$work/real/captcha-image"; "$ENGINE" rm "$box" >/dev/null
cat > "$work/captcha-image" <<'EOF'
#!/bin/sh
f=$(mktemp /told/XXXXXXXX) && /real/captcha-image "$@" > "$f" && chmod 644 "$f" && cat "$f"
[ $# = 0 ] || echo "$*" > /told/arguments
EOF
chmod 0755 "$work/captcha-image"

menv REGISTRATION_VIA=invite,captcha REGISTRATION_INTERVAL=infinity CAPTCHA_ENABLED=image >/dev/null
{ echo "services:"
  echo "  $SERVER:"
  echo "    ports: !reset []"
  echo "    cpus: 1.2"
  echo "    mem_limit: 1500m"
  echo "    logging: {driver: $RIG_LOG}"
  echo "    networks: {default: {aliases: [$DOMAIN]}}"
  echo "    volumes: ['$work/real:/real:ro,z', '$work/told:/told:z', '$work/captcha-image:/usr/local/bin/captcha-image:ro,z']"
  [ "$SERVER" = ejabberd ] || echo "  turn: {ports: !reset []}"
  echo "  postgres: {cpus: 0.4, command: [postgres, -c, fsync=off, -c, synchronous_commit=off]}"
  echo "networks:"
  echo "  default: {internal: true}"; } > "$state/rig.yaml"
export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$state/rig.yaml:$(tests/noports.sh "$state")
mk certs-selfsigned >/dev/null
check "make show says which it is" grep -q "CAPTCHA_ENABLED  *image: the text of a picture" <<<"$(mk show)"
if [ -n "${OLD_IMAGE:-}" ]; then
    cp "$state/compose.env" "$work/compose.env"; sed -i "s|^IMAGE=.*|IMAGE=$OLD_IMAGE|" "$state/compose.env"
    out=$(mk up 2>&1 || true); cp "$work/compose.env" "$state/compose.env"
    check "an image without the picture is not started: it would let everybody in" \
        eval 'grep -q "CAPTCHA_ENABLED=image is set, and the image .* does not know that setting" <<<"$out" && [ -z "$(compose ps -q $SERVER 2>/dev/null)" ]'
    grep "make up:" <<<"$out" | cut -c1-400 | sed 's/^/      /' || true
fi
up() { grep -qi 'is running' <<<"$(mk status 2>&1)"; }
mk up >"$state/up.log" 2>&1 || { tail -20 "$state/up.log"; exit 1; }
wait_for 240 up || { compose logs --tail 40 $SERVER; exit 1; }
id() { compose ps -q $SERVER; }
run() {
    "$ENGINE" run --rm --cpus 0.5 --network "container:$(id)" -v "$here/xmpp-client.py:/c.py:ro,z" -v "$here/captcha/client.py:/p.py:ro,z" \
        -v "$here/captcha/picture.py:/i.py:ro,z" -v "$work/told:/told:ro,z" "$PYTHON_IMAGE" python3 -u /i.py "$@" 2>&1
}
part() {  # part TITLE ARGS...: its lines are the checks
    local rc=0
    echo "--- $1"
    run "${@:2}" || rc=$?
    [ $rc = 0 ] || { [ $rc = 1 ] || echo "FAIL  $1: the client ended with $rc"; fail=1; }
}
for u in ann bob carol dave; do
    case $SERVER in
        ejabberd) compose exec -T ejabberd ejabberdctl register $u $DOMAIN secret-$u ;;
        prosody) compose exec -T prosody prosodyctl register $u $DOMAIN secret-$u ;;
        openfire) compose exec -T openfire openfirectl register $u secret-$u ;;
    esac >/dev/null 2>&1 || { echo "FAIL  $u is not registered"; exit 1; }
done

echo "--- the forms, word by word"
fields() { cat <<EOF
      field {jabber:x:data} label="Attribute 'to' of stanza that triggered challenge" type="hidden" var="from"
        value {jabber:x:data} $1
      field {jabber:x:data} label="Challenge ID" type="hidden" var="challenge"
        required {jabber:x:data}
        value {jabber:x:data} ID
      field {jabber:x:data} label="Stanza ID" type="hidden" var="sid"
        value {jabber:x:data} $2
      field {jabber:x:data} type="fixed" var="captcha-fallback-text"
        value {jabber:x:data} If you don't see the CAPTCHA image here, visit the web page.
      field {jabber:x:data} label="CAPTCHA web page" type="text-single" var="captcha-fallback-url"
        value {jabber:x:data} https://$DOMAIN:5443/captcha/ID/image
      field {jabber:x:data} label="Enter the text you see" type="text-single" var="ocr"
        required {jabber:x:data}
        media {urn:xmpp:media-element}
          uri {urn:xmpp:media-element} type="image/png" cid:CID
EOF
}
expected() { cat <<EOF
ok a picture whose text stands nowhere in the stanza
iq {jabber:client} id="sid1" type="result"
  query {jabber:iq:register}
    x {jabber:x:data} type="form"
      instructions {jabber:x:data} Choose a username and password to register with this server
      field {jabber:x:data} type="hidden" var="FORM_TYPE"
        value {jabber:x:data} jabber:iq:register
      field {jabber:x:data} label="User" type="text-single" var="username"
        required {jabber:x:data}
      field {jabber:x:data} label="Password" type="text-private" var="password"
        required {jabber:x:data}
$(fields $DOMAIN sid1)
    data {urn:xmpp:bob} cid="CID" max-age="0" type="image/png" PNG
    instructions {jabber:iq:register} You need a client that supports x:data and CAPTCHA to register
ok a picture whose text stands nowhere in the stanza
message {jabber:client} from="forms@conference.$DOMAIN" id="ID"
  body {jabber:client} Your subscription request and/or messages to forms@conference.$DOMAIN have been blocked. To unblock your subscription request, visit https://$DOMAIN:5443/captcha/ID
  x {jabber:x:oob}
    url {jabber:x:oob} https://$DOMAIN:5443/captcha/ID
  data {urn:xmpp:bob} cid="CID" max-age="0" type="image/png" PNG
  captcha {urn:xmpp:captcha}
    x {jabber:x:data} type="form"
      field {jabber:x:data} type="hidden" var="FORM_TYPE"
        value {jabber:x:data} urn:xmpp:captcha
$(fields forms@conference.$DOMAIN/nick j-nick)
  no-store {urn:xmpp:hints}
EOF
}
out=$(run forms $DOMAIN ann bob) || true
check "the registration's form and a room's challenge are what they are on every server" [ "$out" = "$(expected)" ]
diff <(expected) <(echo "$out") | sed 's/^/      /' || true

run late $DOMAIN rosa > "$work/late" 2>&1 & late=$!
part "registration" register $DOMAIN rita
part "rooms" rooms $DOMAIN ann bob carol
echo "--- the page in a phone's browser"
run hold $DOMAIN ann dave "web@conference.$DOMAIN" > "$work/hold" & pid=$!
wait_for 30 grep -q '^text: ' "$work/hold" || true
out=$("$ENGINE" run --rm --cpus 1 --network "container:$(id)" --memory 2g -e "HOSTS=MAP $DOMAIN 127.0.0.1" -v "$here/captcha/picture.mjs:/opt/pw/picture.mjs:ro,z" \
    ${SHOTS:+-e SHOT=/shots/$SERVER.png -v "$SHOTS:/shots:z"} "$BROWSER_IMAGE" node /opt/pw/picture.mjs "$(sed -n 's/^page: //p' "$work/hold")" "$(sed -n 's/^text: //p' "$work/hold" | tr A-Z a-z)" 2>&1 || true)
wait $pid || true; sed 's/^/      /' <<<"$out"
check "it draws the picture, asks nobody else and lets the person in" \
    eval 'grep -qx "picture: 300x90" <<<"$out" && grep -q "^answer: 200 The CAPTCHA is valid" <<<"$out" && grep -qx "asked elsewhere: 0, csp violations: 0" <<<"$out" && grep -qx "then: in" "$work/hold"'
echo "--- five minutes"
wait $late || fail=1; cat "$work/late"

log=$(compose logs --no-log-prefix $SERVER 2>/dev/null)
texts=$(for f in "$work"/told/*; do head -n 1 "$f"; done | sort -u)
check "the program was given nothing to read ($(wc -l <<<"$texts") pictures)" [ ! -e "$work/told/arguments" ]
check "no text of a picture is in the server's log ($(wc -l <<<"$log") lines)" eval '! grep -qFf <(echo "$texts") <<<"$log"'
errors=$(case $SERVER in
    openfire) grep -E -A3 '^[0-9: .-]* ERROR|Exception' <<<"$log" ;;
    prosody) grep -E $'[ \t]error\t' <<<"$log" ;;
    *) grep -E '\[(error|critical)\]' <<<"$log" ;; esac || true)
check "no error in it" [ -z "$errors" ]
head -10 <<<"$errors" | cut -c1-300 | sed 's/^/      /'
[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
