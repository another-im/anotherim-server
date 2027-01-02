#!/usr/bin/env bash
# Login end to end: the image with its own configuration and the
# environment `make env` writes, a real client over SASL2.
#
#   tests/login.sh [IMAGE]       `make test-login`; IMAGE defaults to the Makefile's
#
# Checked first: every standard client can log in: SCRAM-SHA-1 (RFC 6120's
# mandatory one), -256 and -512 each by a client that knows it alone, PLAIN
# refused, three hashes and no password in the database, XEP-0474's hash of
# the offer right; an account that has no SHA-1 hash, as one from
# before 202612.1, logs in as before and gets it with its next password.
# MOUNT_CONFIG=1 runs this tree's ejabberd.yml on the image.
# The same in a browser, over the WebSocket on 5443 (web_tokens in lib.sh).
# Then: a password login gets a FAST token and the token logs in; a
# session that logged in with the token may not change the password, one
# that logged in with the password may; after the change only the new
# password works, and the token no more. And that the configuration's @DOMAIN@ keyword reached the
# services: the MUC and upload hosts in disco, the STUN/TURN hosts, the
# admin's commands, the domain's entity time (XEP-0202); and that the component telegram.<domain>, the Telegram
# gateway, and delta.<domain>, the Delta Chat gateway, are granted their
# XEP-0356 privileges and no other component is; and that each component
# listener takes its own names with their own secrets only: mux.<domain> on
# 5348 not with apushd's secret, nor its secret for another name or on 5347,
# push.<domain>'s secret not for telegram.<domain>, on 5347 or on 5350.
# And the bytestreams proxy: proxy.<domain> in the domain's items as
# proxy/bytestreams, its streamhost the deployment's IP (a TEST-NET address
# here, so it cannot be the container's own) and 7777, refused to a
# component, and a stream between two users activated and
# carried through it.
# And XEP-0363 uploads (mod_http_upload): a slot's URLs under UPLOAD_URL,
# the file put through the upload listener (5445) and read back there and
# through 5443's /files, a PUT of another size refused, CORS for any origin.
# And mod_pubsub's last PEP items: a contact with a big roster coming online
# gets them, an explicit subscriber too, both from the owner's bare JID.
# And the name a user gave a contact stays.
# And mod_caps: a client of a new version gets the last items, and is asked
# again what it can do when its line was lost before.
# And the Telegram gateway's own HTTPS listener as compose runs it
# (WITH_TELEGRAM=1): make env writes its port (5444), listener, certificate and
# key paths and https://<domain>:5444/tg/ as its links' base, its plain
# listener off; tls-sync.sh, with compose's two capabilities, copies the
# server's certificate and key for it (state/<domain>/certs, then one in the
# database volume's acme/live that expires later) owned by 65534, the key
# readable by it alone; and a stand-in for the gateway, as 65534 with those
# files, answers /tg/health over TLS on that port, the certificate valid
# for the domain.
# Exit status 0 when every check holds; KEEP=1 leaves the containers behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
DOMAIN=login.test
IP=192.0.2.7    # make env's IP: what the bytestreams proxy names (TEST-NET-1)
NAME=anotherim-server-login-test-$$
state=$root/state/$DOMAIN
acme=$(mktemp -d)

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME $NAME-pg $NAME-tg, volume $NAME-tls"; else
        # The gateway's stand-in first, in a call of its own: it shares the server's
        # network, and podman refuses to remove a container another depends on.
        "$ENGINE" rm -fv "$NAME-tg" >/dev/null 2>&1 || true
        "$ENGINE" rm -fv "$NAME" >/dev/null 2>&1 || true
        "$ENGINE" rm -fv "$NAME-pg" >/dev/null 2>&1 || true
        "$ENGINE" volume rm -f "$NAME-tls" >/dev/null 2>&1 || true
        rm -rf "$acme"
    fi
}
on_exit cleanup

make_env
certs
mount=()
[ "${MOUNT_CONFIG:-0}" != 1 ] || mount=(-v "$root/ejabberd/ejabberd.yml:/opt/ejabberd/conf/ejabberd.yml:ro,z")
start_server ${mount[@]+"${mount[@]}"}
ctl register ann "$DOMAIN" secret-ann >/dev/null
ctl register admin "$DOMAIN" secret-admin >/dev/null

# --- the registration form names the page that solves the proof of work, in
# its first instructions: Dino shows those alone
out=$(client webregister localhost 5223 "$DOMAIN" nobody2 secret-nobody 2>&1 || true)
echo "$out" | grep instructions | sed 's/^/      /'
check "the registration form's first instructions name the page that solves the proof of work" \
    eval 'grep "^form instructions: " <<<"$out" | head -1 | grep "https://$DOMAIN:5443/captcha/" >/dev/null'

# --- any standard client: RFC 6120's mandatory SCRAM-SHA-1 beside the stronger ones
S="SCRAM-SHA-1 SCRAM-SHA-1-PLUS SCRAM-SHA-256 SCRAM-SHA-256-PLUS SCRAM-SHA-512 SCRAM-SHA-512-PLUS X-OAUTH2"
out=$(client offer localhost 5223 "$DOMAIN" 5222 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "SCRAM-SHA-1, -256 and -512 are offered, each with channel binding, over SASL and SASL2, and no PLAIN" has "sasl: $S" "sasl2: $S"
check "nothing before TLS but STARTTLS" has "before TLS: starttls, no mechanisms"
out=$(client mechs localhost 5223 "ann@$DOMAIN" secret-ann SCRAM-SHA-1 SCRAM-SHA-256 SCRAM-SHA-512 PLAIN 2>&1 || true)
echo "$out" | sed 's/^/      /'
for m in SCRAM-SHA-1 SCRAM-SHA-256 SCRAM-SHA-512; do
    check "a client that knows $m alone logs in, over SASL and SASL2" has "sasl $m: accepted" "sasl2 $m: accepted"
done
check "XEP-0474: each stream's list is signed as it was sent" eval '[ "$(grep -c "^  h: the list as sent" <<<"$out")" = 6 ] && ! grep -q "ANOTHER" <<<"$out"'
check "PLAIN is refused, over both" eval 'grep -q "^sasl PLAIN: refused" <<<"$out" && grep -q "^sasl2 PLAIN: refused" <<<"$out"'
check "no password is stored, but three hashes" [ "$(sql "select string_agg(type::text, ',' order by type) from users where username = 'ann'")" = 2,3,4 ]
# an account from before 202612.1: the two stronger hashes alone
ctl register old "$DOMAIN" secret-old >/dev/null
sql "delete from users where username = 'old' and type = 2" >/dev/null; ctl clear_cache >/dev/null 2>&1 || true
out=$(client mechs localhost 5223 "old@$DOMAIN" secret-old SCRAM-SHA-1 SCRAM-SHA-256 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "an account without the SHA-1 hash logs in with SCRAM-SHA-256 as before" has "sasl SCRAM-SHA-256: accepted" "sasl2 SCRAM-SHA-256: accepted"
check "and not with SCRAM-SHA-1" eval 'grep -q "^sasl SCRAM-SHA-1: refused" <<<"$out"'
ctl change_password old "$DOMAIN" secret-old >/dev/null
out=$(client mechs localhost 5223 "old@$DOMAIN" secret-old SCRAM-SHA-1 2>&1 || true)
check "until its password is set again, to the same one if the person likes" has "sasl SCRAM-SHA-1: accepted" "sasl2 SCRAM-SHA-1: accepted"

out=$(client login localhost 5223 "ann@$DOMAIN" secret-ann new-secret-ann 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "a password login gets a FAST token" has "token: given"
check "the token logs in" has "token login: bound"
check "the token's session may not change the password" has "password change from the token's session: error not-allowed"
check "a password session may" has "password change from a password session: result"
check "the old password is refused" has "the old password: refused not-authorized"
check "the new password works" has "the new password: accepted"
check "the change ends the token too" has "the token after the change: refused not-authorized"

# --- in a browser: the same over the WebSocket
ctl register web "$DOMAIN" secret-web >/dev/null
web_tokens /websocket "web@$DOMAIN" secret-web
out=$(client mechs wss:/websocket@localhost 5443 "web@$DOMAIN" secret-web SCRAM-SHA-1 SCRAM-SHA-256 SCRAM-SHA-512 PLAIN 2>&1 || true)
echo "$out" | sed 's/^/      /'
for m in SCRAM-SHA-1 SCRAM-SHA-256 SCRAM-SHA-512; do
    check "the WebSocket takes $m, over SASL and SASL2" has "sasl $m: accepted" "sasl2 $m: accepted"
done
check "XEP-0474 there too" eval '[ "$(grep -c "^  h: the list as sent" <<<"$out")" = 6 ] && ! grep -q "ANOTHER" <<<"$out"'
check "and PLAIN not, over both" eval 'grep -q "^sasl PLAIN: refused" <<<"$out" && grep -q "^sasl2 PLAIN: refused" <<<"$out"'
out=$(client login wss:/websocket@localhost 5443 "web@$DOMAIN" secret-web new-secret-web 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "a token's session may not change the password there, and a new password ends the token" \
    has "token login: bound" "password change from the token's session: error not-allowed" \
        "password change from a password session: result" "the token after the change: refused not-authorized"

out=$(client services localhost 5223 "admin@$DOMAIN" secret-admin 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "disco names the MUC and upload services under the domain" \
    grep -q "^items: .*conference.$DOMAIN.* upload.$DOMAIN" <<<"$out"
check "and the bytestreams proxy, proxy.$DOMAIN" grep -q "^items: .* proxy.$DOMAIN " <<<"$out"
check "and no user directory (mod_vcard's search off)" bash -c '! grep -q "^items: .*vjud\\." <<<"$0"' "$out"
check "the STUN/TURN services are the domain's, once" has "stun/turn hosts: $DOMAIN"
admin=$(sed -n 's/^commands: //p' <<<"$out")
ann=$(client services localhost 5223 "ann@$DOMAIN" new-secret-ann 2>&1 | sed -n 's/^commands: //p')
check "the domain answers XEP-0202 entity time (mod_time) in UTC" \
    grep -qE "^time: utc [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z\$" <<<"$out"
check "admin@$DOMAIN is the admin ($admin commands, ann $ann)" [ "${admin:-0}" -gt "${ann:-0}" ]

own() { sed -n "s/^EJABBERD_MACRO_$1={[^:]*: {password: \([A-Za-z0-9]*\)}.*/\1/p" "$state/secrets.env"; }
secret=$(own PUSH_COMPONENT)
out=$(client component 127.0.0.1 5350 "telegram.$DOMAIN" "$(own TELEGRAM_COMPONENT)" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "telegram.$DOMAIN gets the gateway's privileges" \
    [ "$(grep '^privilege ' <<<"$out" | LC_ALL=C sort | tr '\n' ' ')" = "privilege iq http://jabber.org/protocol/pubsub#owner: both privilege iq http://jabber.org/protocol/pubsub: both privilege iq urn:xmpp:blocking: both privilege message: outgoing privilege presence: roster privilege roster: both " ]
out=$(client component 127.0.0.1 5351 "delta.$DOMAIN" "$(own DELTA_COMPONENT)" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "delta.$DOMAIN gets the Delta Chat gateway's: the roster and its nodes of pubsub alone" \
    [ "$(grep '^privilege ' <<<"$out" | LC_ALL=C sort | tr '\n' ' ')" = "privilege iq http://jabber.org/protocol/pubsub: both privilege roster: both " ]
# of pubsub the nodes each needs alone
for gw in "telegram 5350 TELEGRAM" "delta 5351 DELTA"; do
    read -r gw port macro <<<"$gw"
    out=$(client pepnodes 127.0.0.1 "$port" "$gw.$DOMAIN" "$(own ${macro}_COMPONENT)" "ann@$DOMAIN" new-secret-ann 2>&1 || true)
    echo "$out" | sed 's/^/      /'
    check "$gw.$DOMAIN reaches the nodes of ann's PEP it needs, and no OMEMO device list" pep_nodes "$out" "$gw"
done
out=$(client component 127.0.0.1 5347 "push.$DOMAIN" "$secret" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "another component gets none" has "privilege: none"
# each listener: its own names with their own secrets only
mux_secret=$(own MUX_COMPONENT)
handshake() { grep -qxF "handshake: ok" <<<"$(client component 127.0.0.1 "$1" "$2" "$3" 2>&1 || true)"; }
refused() { ! handshake "$@"; }
check "mux.$DOMAIN connects on 5348 with its own secret" handshake 5348 "mux.$DOMAIN" "$mux_secret"
check "and not with the others' secret" refused 5348 "mux.$DOMAIN" "$secret"
check "its secret opens no other name there (telegram.$DOMAIN)" refused 5348 "telegram.$DOMAIN" "$mux_secret"
check "nor apushd's listener (5347)" refused 5347 "telegram.$DOMAIN" "$mux_secret"
check "push.$DOMAIN's secret opens no telegram.$DOMAIN on 5347" refused 5347 "telegram.$DOMAIN" "$secret"
check "nor on the gateway's listener (5350)" refused 5350 "telegram.$DOMAIN" "$secret"
check "the gateway's secret opens it there" handshake 5350 "telegram.$DOMAIN" "$(own TELEGRAM_COMPONENT)"

ctl register bob "$DOMAIN" secret-bob >/dev/null
out=$(client proxy65 localhost 5223 "proxy.$DOMAIN" "ann@$DOMAIN" new-secret-ann "bob@$DOMAIN" secret-bob 2>&1 || true)
out+=$'\n'$(client component 127.0.0.1 5350 "telegram.$DOMAIN" "$(own TELEGRAM_COMPONENT)" "proxy.$DOMAIN" streamhost: 2>&1 | grep '^streamhost' || true)
echo "$out" | sed 's/^/      /'
check "proxy.$DOMAIN is a proxy/bytestreams" grep -q "^proxy: proxy/bytestreams .*http://jabber.org/protocol/bytestreams" <<<"$out"
check "its streamhost is the deployment's IP, port 7777" grep -q "^streamhost: proxy.$DOMAIN/[^ ]* $IP 7777\$" <<<"$out"
check "ann activates a stream to bob through it" has "activate: result"
check "and bob gets what she sends" has "relayed: 65636 bytes, the same"
check "a component may not use it" has "streamhost: error forbidden"

# XEP-0363 uploads: the release's mod_http_upload, the slot's URLs under
# UPLOAD_URL (make env's https://upload.<domain>/files/), the file put
# through the plain listener the TLS proxy reaches (5445) and read back
# there and through 5443's /files, the no-proxy way
out=$(client upload localhost 5223 "ann@$DOMAIN" new-secret-ann "upload.$DOMAIN" http://127.0.0.1:5445 https://127.0.0.1:5443 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "a slot of upload.$DOMAIN under https://upload.$DOMAIN/files/" \
    grep -qE "^put https://upload\.$DOMAIN/files/[0-9a-f]{40}/[A-Za-z0-9]{40}/a_file\.bin\$" <<<"$out"
check "its GET URL the same" grep -qE "^get https://upload\.$DOMAIN/files/[0-9a-f]{40}/[A-Za-z0-9]{40}/a_file\.bin\$" <<<"$out"
check "a PUT of another size refused, the slot's taken on 5445" has "put wrong size: 413" "put: 201"
check "the file read back on 5445 and on 5443's /files" \
    has "get through http://127.0.0.1:5445: 200 same" "get through https://127.0.0.1:5443: 200 same"
check "CORS: any origin" has "cors: *"

# mod_pubsub (upstream c1119a136 and a816495f8, in the pinned commit): eli, dora's
# contact with 500 more, comes online again and gets dora's last PEP item
# from her bare JID; fay, subscribed explicitly to dora's open node, too
for u in dora eli fay; do ctl register $u "$DOMAIN" secret-$u >/dev/null; done
ctl add_rosteritem dora "$DOMAIN" eli "$DOMAIN" eli friends both >/dev/null
ctl add_rosteritem eli "$DOMAIN" dora "$DOMAIN" dora friends both >/dev/null
fakes=$(mktemp)
{ echo '['; for i in $(seq 499); do echo "{\"pep-fake-$i\", \"$DOMAIN\", \"fakes\", \"f$i\"},"; done
  echo "{\"pep-fake-500\", \"$DOMAIN\", \"fakes\", \"f500\"}]."; } > "$fakes"
chmod 644 "$fakes"; "$ENGINE" cp "$fakes" "$NAME:/tmp/fakes.roster"; rm -f "$fakes"
ctl push_roster /tmp/fakes.roster eli "$DOMAIN" >/dev/null
out=$(client peplast localhost 5223 "$DOMAIN" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "mod_pubsub: a contact (of 501) coming online gets the last PEP item, from the owner's bare JID" \
    has "eli gets dora's last item as she comes online: yes from dora@$DOMAIN"
check "mod_pubsub: an explicit subscriber gets the node's last item from the owner's bare JID" \
    has "fay subscribes to dora's open node: result" "fay gets the open node's last item as she comes online: yes from dora@$DOMAIN"

# --- the name a user gave a contact (ejabberd/patches/ejabberd/26-roster-name.patch), in PostgreSQL
ctl add_rosteritem fay "$DOMAIN" dora "$DOMAIN" Dora friends to >/dev/null
ctl add_rosteritem fay "$DOMAIN" eli "$DOMAIN" Eli friends both >/dev/null
for w in "dora subscribe" "eli unsubscribe"; do
    client raw localhost 5223 "${w% *}@$DOMAIN" "secret-${w% *}" \
        "<presence to='fay@$DOMAIN' type='${w#* }'><nick xmlns='http://jabber.org/protocol/nick'>Mom</nick></presence>" >/dev/null
done
out=$(sql "SELECT jid, nick, subscription, ask FROM rosterusers WHERE username = 'fay' ORDER BY jid"); echo "$out" | sed 's/^/      /'
check "contacts keep the names fay gave them; what they asked for is done" \
    [ "$out" = "dora@$DOMAIN|Dora|T|I
eli@$DOMAIN|Eli|T|N" ]

# --- what a client wants to have (XEP-0115): mod_caps
out=$(client capslost localhost 5223 "admin@$DOMAIN" secret-admin 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "the first client of a new version gets the last items of the nodes it follows" \
    has "the first of a version, an item from before: asked yes, item yes"
check "one that lost its line before it was asked is asked when it is there again, and gets what is new" \
    has "its line lost, and there again: asked yes, item yes" "its line lost with stream management, and there again: asked yes, item yes"

# The gateway's HTTPS: make env WITH_TELEGRAM=1, the certificate's copy, a
# stand-in on the port
make_env WITH_TELEGRAM=1 TACKYGRAM_IMAGE=unused IMAGE="$IMAGE"
tgenv() { sed -n "s/^$1=//p" "$state/tackygram/env"; }
check "make env gives the gateway its HTTPS port, 5444" grep -qx "TELEGRAM_HTTPS_PORT=5444" "$state/compose.env"
check "and its listener, certificate, key and links' base" \
    [ "$(tgenv TACKYGRAM_HTTPS_LISTEN) $(tgenv TACKYGRAM_TLS_CERT) $(tgenv TACKYGRAM_TLS_KEY) $(tgenv TACKYGRAM_PROXY_URL)" = \
      ":5444 /run/tls/cert.pem /run/tls/key.pem https://$DOMAIN:5444/tg/" ]
check "and its plain loopback listener off, in a network namespace it shares" [ "$(tgenv TACKYGRAM_HTTP_LISTEN)" = off ]
tlssync() {     # as compose/tackygram.yaml runs it
    "$ENGINE" run --rm --user 0 --network none --read-only --tmpfs /tmp --cap-drop ALL --cap-add CHOWN \
        --cap-add DAC_READ_SEARCH -e DOMAIN=$DOMAIN -e TLS_SETTLE=1 --entrypoint /bin/sh \
        -v "$root/scripts/tls-sync.sh:/tls-sync.sh:ro,z" -v "$acme:/database:ro,z" -v "$state/certs:/certs:ro,z" \
        -v "$NAME-tls:/tls" "$IMAGE" /tls-sync.sh once 2>&1
}
out=$(tlssync); echo "$out" | sed 's/^/      /'
check "tls-sync takes state/<domain>/certs' certificate" has "tls-sync: the gateway's certificate from /certs/server.pem"
mkdir -p "$acme/acme/live"
# valid longer than make certs-selfsigned's 365 days: the one that expires last is taken
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 400 -subj "/CN=$DOMAIN" \
    -addext "subjectAltName=DNS:$DOMAIN" -keyout "$acme/k" -out "$acme/c" 2>/dev/null
cat "$acme/c" "$acme/k" > "$acme/acme/live/0123456789abcdef0123456789abcdef01234567"
chmod 0644 "$acme/acme/live/"*
out=$(tlssync; tlssync); echo "$out" | sed 's/^/      /'
check "then ACME's, which expires later, and nothing again while it is the same" \
    [ "$out" = "tls-sync: the gateway's certificate from /database/acme/live/0123456789abcdef0123456789abcdef01234567" ]
out=$("$ENGINE" run --rm --user 0 --entrypoint sh -v "$NAME-tls:/tls:ro" "$IMAGE" -c 'stat -c "%n %u:%g %a" /tls/cert.pem /tls/key.pem' 2>&1)
echo "$out" | sed 's/^/      /'
check "the copy is the gateway's: cert 0444, key 0400, owned by 65534" has "/tls/key.pem 65534:65534 400"
check "the certificate readable" has "/tls/cert.pem 65534:65534 444"
check "the key not readable to another uid" \
    "$ENGINE" run --rm --user 1000 --entrypoint sh -v "$NAME-tls:/tls:ro" "$IMAGE" -c '! cat /tls/key.pem 2>/dev/null'
"$ENGINE" run -d --rm --name "$NAME-tg" --user 65534:65534 --network "container:$NAME" \
    -e TACKYGRAM_HTTPS_LISTEN="$(tgenv TACKYGRAM_HTTPS_LISTEN)" -e TACKYGRAM_TLS_CERT=/run/tls/cert.pem \
    -e TACKYGRAM_TLS_KEY=/run/tls/key.pem -v "$NAME-tls:/run/tls:ro" -v "$here/tg-https.py:/t.py:ro,Z" \
    "$PYTHON_IMAGE" python3 /t.py backend >/dev/null
sleep 2
out=$("$ENGINE" run --rm --network "container:$NAME" -v "$acme/c:/ca.pem:ro,Z" -v "$here/tg-https.py:/t.py:ro,Z" \
    "$PYTHON_IMAGE" python3 /t.py client "$(tgenv TACKYGRAM_PROXY_URL)health" /ca.pem 2>&1 || true)
echo "$out" | sed 's/^/      /'
"$ENGINE" rm -fv "$NAME-tg" >/dev/null 2>&1 || true
check "the gateway, as 65534 with that copy, answers /tg/health over TLS on 5444 for $DOMAIN" has "health: ok"
hooks_whole "$ENGINE" exec "$NAME"

exit "$fail"
