#!/usr/bin/env bash
# Login end to end: the image with its own configuration and the
# environment `make env` writes, a real client over SASL2.
#
#   tests/login.sh [IMAGE]       `make test-login`; IMAGE defaults to the Makefile's
#
# Checked: a password login gets a FAST token and the token logs in; a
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
# And the Telegram gateway's own HTTPS listener as compose runs it
# (TACKYGRAM=1): make env writes its port (5444), listener, certificate and
# key paths and https://<domain>:5444/tg/ as its links' base, its plain
# listener off; tls-sync.sh, with compose's two capabilities, copies the
# server's certificate and key for it (state/<domain>/certs, then one in the
# database volume's acme/live that expires later) owned by 65534, the key
# readable by it alone; and a stand-in for the gateway, as 65534 with those
# files, answers /tg/health over TLS on that port, the certificate valid
# for the domain.
# And, when the image DIRECTORY_IMAGE is there (make directory-image), the
# people directory as people.<domain> beside the server, with the env make
# env DIRECTORY=1 writes: listed in disco, found by name, phone number and
# personal code (jid only), a one-letter name and a code held by another
# refused, a searcher not of this domain's users refused until DIRECTORY_LOCAL_ONLY=0,
# a code of one's own refused under DIRECTORY_SELF_CODE=0, unlisted. Exit
# status 0 when every check holds; KEEP=1 leaves the containers behind.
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
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME $NAME-pg $NAME-directory $NAME-tg, volumes $NAME-directory $NAME-tls"; else
        # The directory first, in a call of its own: it shares the server's
        # network, and podman refuses to remove a container another depends on.
        "$ENGINE" rm -f "$NAME-directory" "$NAME-tg" >/dev/null 2>&1 || true
        "$ENGINE" rm -f "$NAME" >/dev/null 2>&1 || true
        "$ENGINE" rm -f "$NAME-pg" >/dev/null 2>&1 || true
        "$ENGINE" volume rm -f "$NAME-directory" "$NAME-tls" >/dev/null 2>&1 || true
        rm -rf "$acme"
    fi
}
on_exit cleanup

directory_env() {   # directory_env SETTING...: make env for the test domain, with the directory
    make_env DIRECTORY=1 "$@"
}
directory_env DIRECTORY_COUNTRY_CODE=372 DIRECTORY_LOCAL_ONLY=1 DIRECTORY_SELF_PHONE=1 DIRECTORY_SELF_CODE=1
certs
start_server
ctl register ann "$DOMAIN" secret-ann >/dev/null
ctl register admin "$DOMAIN" secret-admin >/dev/null

out=$(client login localhost 5223 "ann@$DOMAIN" secret-ann new-secret-ann 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "a password login gets a FAST token" has "token: given"
check "the token logs in" has "token login: bound"
check "the token's session may not change the password" has "password change from the token's session: error not-allowed"
check "a password session may" has "password change from a password session: result"
check "the old password is refused" has "the old password: refused not-authorized"
check "the new password works" has "the new password: accepted"
check "the change ends the token too" has "the token after the change: refused not-authorized"

out=$(client services localhost 5223 "admin@$DOMAIN" secret-admin 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "disco names the MUC and upload services under the domain" \
    grep -q "^items: .*conference.$DOMAIN.* upload.$DOMAIN" <<<"$out"
check "and the bytestreams proxy, proxy.$DOMAIN" grep -q "^items: .* proxy.$DOMAIN " <<<"$out"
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
    [ "$(grep '^privilege ' <<<"$out" | sort | tr '\n' ' ')" = "privilege iq http://jabber.org/protocol/pubsub: both privilege iq urn:xmpp:blocking: both privilege message: outgoing privilege presence: roster privilege roster: both " ]
out=$(client component 127.0.0.1 5351 "delta.$DOMAIN" "$(own DELTA_COMPONENT)" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "delta.$DOMAIN gets the Delta Chat gateway's (no blocklist)" \
    [ "$(grep '^privilege ' <<<"$out" | sort | tr '\n' ' ')" = "privilege iq http://jabber.org/protocol/pubsub: both privilege message: outgoing privilege presence: roster privilege roster: both " ]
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
out+=$'\n'$(client component 127.0.0.1 5347 "push.$DOMAIN" "$secret" "proxy.$DOMAIN" streamhost: 2>&1 | grep '^streamhost' || true)
echo "$out" | sed 's/^/      /'
check "proxy.$DOMAIN is a proxy/bytestreams" grep -q "^proxy: proxy/bytestreams .*http://jabber.org/protocol/bytestreams" <<<"$out"
check "its streamhost is the deployment's IP, port 7777" grep -q "^streamhost: proxy.$DOMAIN/[^ ]* $IP 7777\$" <<<"$out"
check "ann activates a stream to bob through it" has "activate: result"
check "and bob gets what she sends" has "relayed: 65536 bytes, the same"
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

# The gateway's HTTPS: make env TACKYGRAM=1, the certificate's copy, a
# stand-in on the port
make_env TACKYGRAM=1 TACKYGRAM_IMAGE=unused IMAGE="$IMAGE"
tgenv() { sed -n "s/^$1=//p" "$state/tackygram/env"; }
check "make env gives the gateway its HTTPS port, 5444" grep -qx "TACKYGRAM_HTTPS_PORT=5444" "$state/compose.env"
check "and its listener, certificate, key and links' base" \
    [ "$(tgenv TACKYGRAM_HTTPS_LISTEN) $(tgenv TACKYGRAM_TLS_CERT) $(tgenv TACKYGRAM_TLS_KEY) $(tgenv TACKYGRAM_PROXY_URL)" = \
      ":5444 /run/tls/cert.pem /run/tls/key.pem https://$DOMAIN:5444/tg/" ]
check "and its plain loopback listener off, in a network namespace it shares" [ "$(tgenv TACKYGRAM_HTTP_LISTEN)" = off ]
tlssync() {     # as compose.tackygram.yaml runs it
    "$ENGINE" run --rm --user 0 --network none --read-only --tmpfs /tmp --cap-drop ALL --cap-add CHOWN \
        --cap-add DAC_READ_SEARCH -e DOMAIN=$DOMAIN -e TLS_SETTLE=1 --entrypoint /bin/sh \
        -v "$root/tls-sync.sh:/tls-sync.sh:ro,z" -v "$acme:/database:ro,z" -v "$state/certs:/certs:ro,z" \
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
"$ENGINE" rm -f "$NAME-tg" >/dev/null 2>&1 || true
check "the gateway, as 65534 with that copy, answers /tg/health over TLS on 5444 for $DOMAIN" has "health: ok"

DIRECTORY_IMAGE=${DIRECTORY_IMAGE:-dev.another.im/another-im/people-directory:latest}
if ! "$ENGINE" image inspect "$DIRECTORY_IMAGE" >/dev/null 2>&1; then
    echo "skip  the people directory: no image $DIRECTORY_IMAGE (make directory-image)"
    exit "$fail"
fi
directory() {   # (re)start the directory with state/<domain>/directory/env, its store kept
    "$ENGINE" rm -f "$NAME-directory" >/dev/null 2>&1 || true
    "$ENGINE" run -d --name "$NAME-directory" --network "container:$NAME" \
        --env-file "$state/directory/env" -v "$NAME-directory:/var/lib/directory" "$DIRECTORY_IMAGE" >/dev/null
    for _ in $(seq 20); do
        out=$(people "bob@$DOMAIN" secret-bob info)
        grep -q '^info: directory/user' <<<"$out" && break
        sleep 1
    done
}
people() {      # people JID PASSWORD STEP...
    client people localhost 5223 "$1" "$2" "people.$DOMAIN" "${@:3}" 2>&1 || true
}
elsewhere() {   # elsewhere FIELD:VALUE: a search by the component push.<domain>, none of this domain's users
    client component 127.0.0.1 5347 "push.$DOMAIN" "$secret" "people.$DOMAIN" "$1" 2>&1 | grep '^find' || true
}
directory
echo "$out" | sed 's/^/      /'
check "people.$DOMAIN is a directory/user with search, forms, the listing and commands" \
    has "info: directory/user http://jabber.org/protocol/commands http://jabber.org/protocol/disco#info http://jabber.org/protocol/disco#items jabber:iq:register jabber:iq:search jabber:x:data"
out=$(client services localhost 5223 "bob@$DOMAIN" secret-bob 2>&1 || true)
check "disco names people.$DOMAIN under the domain" grep -q "^items: .*people.$DOMAIN" <<<"$out"
out=$(people "ann@$DOMAIN" new-secret-ann "list:Ann Example:+372 5123 4567:38001011234")
out+=$'\n'$(people "bob@$DOMAIN" secret-bob "find:name:ann" "find:phone:5123 4567" "find:code:38001011234" \
    "find:name:a" "list:Bob:+37250000000:38001011234")
out+=$'\n'$(elsewhere name:ann)
echo "$out" | sed 's/^/      /'
check "ann lists herself" has "list: result"
check "bob finds her by name, phone (without its country code) and code, jid only" \
    [ "$(grep -c "^find [a-z]*: ann@$DOMAIN\$" <<<"$out")" = 3 ]
check "a one-letter name is not searched" has "find name: error not-acceptable"
check "bob's listing with her code is refused" has "list: error conflict"
check "a searcher not of this domain's users is refused (DIRECTORY_LOCAL_ONLY=1)" has "find name: error forbidden"
directory_env DIRECTORY_LOCAL_ONLY=0 DIRECTORY_SELF_CODE=0
directory
out=$(elsewhere name:ann)
out+=$'\n'$(people "bob@$DOMAIN" secret-bob "list:Bob::49001011234" "list:Bob Example::")
out+=$'\n'$(people "ann@$DOMAIN" new-secret-ann unlist)
out+=$'\n'$(people "bob@$DOMAIN" secret-bob "find:name:ann")
echo "$out" | sed 's/^/      /'
check "with DIRECTORY_LOCAL_ONLY=0 it finds her, the store kept" has "find name: ann@$DOMAIN"
check "with DIRECTORY_SELF_CODE=0 bob's own code is refused, his name listed" \
    [ "$(grep '^list: ' <<<"$out" | tr '\n' ,)" = "list: error not-allowed,list: result," ]
check "ann unlists herself" has "unlist: result"
check "and nobody finds her" has "find name: "
exit "$fail"
