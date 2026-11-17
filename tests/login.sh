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
# admin's commands; and that the component telegram.<domain>, the Telegram
# gateway, and delta.<domain>, the Delta Chat gateway, are granted their
# XEP-0356 privileges and no other component is.
# And the bytestreams proxy: proxy.<domain> in the domain's items as
# proxy/bytestreams, its streamhost the deployment's IP (a TEST-NET address
# here, so it cannot be the container's own) and 7777, refused to a
# component of another domain, and a stream between two users activated and
# carried through it.
# And, when the image DIRECTORY_IMAGE is there (make directory-image), the
# people directory as people.<domain> beside the server, with the env make
# env DIRECTORY=1 writes: listed in disco, found by name, phone number and
# personal code (jid only), a one-letter name and a code held by another
# refused, a searcher of another domain refused until DIRECTORY_LOCAL_ONLY=0,
# a code of one's own refused under DIRECTORY_SELF_CODE=0, unlisted. Exit
# status 0 when every check holds; KEEP=1 leaves the containers behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
DOMAIN=login.test
IP=192.0.2.7    # make env's IP: what the bytestreams proxy names (TEST-NET-1)
NAME=anotherim-server-login-test-$$
state=$root/state/$DOMAIN
fail=0

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME $NAME-directory, volume $NAME-directory"; else
        # The directory first, in a call of its own: it shares the server's
        # network, and podman refuses to remove a container another depends on.
        "$ENGINE" rm -f "$NAME-directory" >/dev/null 2>&1 || true
        "$ENGINE" rm -f "$NAME" >/dev/null 2>&1 || true
        "$ENGINE" volume rm -f "$NAME-directory" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT
# A run killed (a timeout, a closed terminal) runs no EXIT trap of its own:
# leave through exit so it does, and the containers go.
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

check() {   # check DESCRIPTION COMMAND...
    if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}
has() {     # has LINE: the client's output holds it
    grep -qxF "$1" <<<"$out"
}

directory_env() {   # directory_env SETTING...: make env for the test domain, with the directory
    make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP POW_DIFFICULTY=1 \
        REGISTRATION_TIMEOUT=infinity DIRECTORY=1 "$@" >/dev/null
}
directory_env DIRECTORY_COUNTRY_CODE=372 DIRECTORY_LOCAL_ONLY=1 DIRECTORY_SELF_PHONE=1 DIRECTORY_SELF_CODE=1
if [ ! -f "$state/certs/server.pem" ]; then
    make -C "$root" --no-print-directory certs-selfsigned DOMAIN=$DOMAIN >/dev/null
fi
"$ENGINE" run -d --name "$NAME" --env-file "$state/settings.env" --env-file "$state/secrets.env" \
    -v "$state/certs:/opt/ejabberd/conf/certs:ro,z" "$IMAGE" >/dev/null
for _ in $(seq 60); do
    "$ENGINE" exec "$NAME" ejabberdctl status >/dev/null 2>&1 && break
    sleep 1
done
"$ENGINE" exec "$NAME" ejabberdctl status >/dev/null || { echo "the server did not start"; "$ENGINE" logs "$NAME" | tail -20; exit 1; }
"$ENGINE" exec "$NAME" ejabberdctl register ann "$DOMAIN" secret-ann >/dev/null
"$ENGINE" exec "$NAME" ejabberdctl register admin "$DOMAIN" secret-admin >/dev/null

client() {
    "$ENGINE" run --rm --network "container:$NAME" -v "$here/xmpp-client.py:/c.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /c.py "$@"
}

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
check "admin@$DOMAIN is the admin ($admin commands, ann $ann)" [ "${admin:-0}" -gt "${ann:-0}" ]

secret=$(sed -n 's/^EJABBERD_MACRO_COMPONENT_SECRET=//p' "$state/secrets.env")
out=$(client component 127.0.0.1 5347 "telegram.$DOMAIN" "$secret" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "telegram.$DOMAIN gets the gateway's privileges" \
    [ "$(grep '^privilege ' <<<"$out" | sort | tr '\n' ' ')" = "privilege iq http://jabber.org/protocol/pubsub: both privilege iq urn:xmpp:blocking: both privilege message: outgoing privilege presence: roster privilege roster: both " ]
out=$(client component 127.0.0.1 5347 "delta.$DOMAIN" "$secret" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "delta.$DOMAIN gets the Delta Chat gateway's (no blocklist)" \
    [ "$(grep '^privilege ' <<<"$out" | sort | tr '\n' ' ')" = "privilege iq http://jabber.org/protocol/pubsub: both privilege message: outgoing privilege presence: roster privilege roster: both " ]
out=$(client component 127.0.0.1 5347 "push.$DOMAIN" "$secret" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "another component gets none" has "privilege: none"

"$ENGINE" exec "$NAME" ejabberdctl register bob "$DOMAIN" secret-bob >/dev/null
out=$(client proxy65 localhost 5223 "proxy.$DOMAIN" "ann@$DOMAIN" new-secret-ann "bob@$DOMAIN" secret-bob 2>&1 || true)
out+=$'\n'$(client component 127.0.0.1 5347 elsewhere.test "$secret" "proxy.$DOMAIN" streamhost: 2>&1 | grep '^streamhost' || true)
echo "$out" | sed 's/^/      /'
check "proxy.$DOMAIN is a proxy/bytestreams" grep -q "^proxy: proxy/bytestreams .*http://jabber.org/protocol/bytestreams" <<<"$out"
check "its streamhost is the deployment's IP, port 7777" grep -q "^streamhost: proxy.$DOMAIN/[^ ]* $IP 7777\$" <<<"$out"
check "ann activates a stream to bob through it" has "activate: result"
check "and bob gets what she sends" has "relayed: 65536 bytes, the same"
check "a component of another domain may not use it" has "streamhost: error forbidden"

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
elsewhere() {   # elsewhere FIELD:VALUE: a search by the component elsewhere.test, not of this domain
    client component 127.0.0.1 5347 elsewhere.test "$secret" "people.$DOMAIN" "$1" 2>&1 | grep '^find' || true
}
directory
echo "$out" | sed 's/^/      /'
check "people.$DOMAIN is a directory/user with search, forms, the listing and commands" \
    has "info: directory/user http://jabber.org/protocol/commands http://jabber.org/protocol/disco#info http://jabber.org/protocol/disco#items jabber:iq:search jabber:x:data urn:tacky:directory:0"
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
check "a searcher of another domain is refused (DIRECTORY_LOCAL_ONLY=1)" has "find name: error forbidden"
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
