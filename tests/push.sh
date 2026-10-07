#!/usr/bin/env bash
# Push end to end: the server with mod_apush, apushd beside it, real
# clients. ann puts bob in her roster as "Bob" and enables push with a
# device key, then goes offline; bob writes to her; the envelope apushd
# receives is opened with ann's key and must name Bob.
#
#   tests/push.sh [IMAGE]       `make test-push`; IMAGE defaults to the Makefile's
#
# APUSHD_IMAGE is apushd's image (its `make image`, localhost/apushd). Also
# checked: the component port listens on the loopback only. Exit status 0
# when every check holds; KEEP=1 leaves the containers behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
APUSHD_IMAGE=${APUSHD_IMAGE:-localhost/apushd}
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
DOMAIN=push.test
NAME=anotherim-server-push-test-$$
state=$root/state/$DOMAIN
out=$(mktemp -d)
fail=0

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then
        echo "kept: containers $NAME and $NAME-apushd, files in $out"
    else
        # one at a time: apushd shares the server's network namespace
        "$ENGINE" rm -f "$NAME-apushd" >/dev/null 2>&1 || true
        "$ENGINE" rm -f "$NAME" >/dev/null 2>&1 || true
        rm -rf "$out"
    fi
}
trap cleanup EXIT

check() {   # check DESCRIPTION COMMAND...
    if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}

# The server
make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=127.0.0.1 \
    POW_DIFFICULTY=1 REGISTRATION_TIMEOUT=infinity >/dev/null
if [ ! -f "$state/certs/server.pem" ]; then
    make -C "$root" --no-print-directory certs-selfsigned DOMAIN=$DOMAIN >/dev/null
fi
"$ENGINE" run -d --name "$NAME" --env-file "$state/settings.env" --env-file "$state/secrets.env" \
    -v "$state/certs/server.pem:/opt/ejabberd/conf/server.pem:ro,Z" \
    "$IMAGE" >/dev/null
for _ in $(seq 60); do
    "$ENGINE" exec "$NAME" ejabberdctl status >/dev/null 2>&1 && break
    sleep 1
done
"$ENGINE" exec "$NAME" ejabberdctl status >/dev/null || { echo "the server did not start"; "$ENGINE" logs "$NAME" | tail -20; exit 1; }
for u in ann bob; do
    "$ENGINE" exec "$NAME" ejabberdctl register "$u" "$DOMAIN" "secret-$u" >/dev/null
done

# 5347 = 0x14E3: on 127.0.0.1 (0100007F), on no other address, not on IPv6
listeners=$("$ENGINE" exec "$NAME" sh -c 'cat /proc/net/tcp /proc/net/tcp6' | awk '$4 == "0A" && $2 ~ /:14E3$/ {print $2}')
check "the component port listens on 127.0.0.1 only ($listeners)" [ "$listeners" = 0100007F:14E3 ]

# apushd, in the server's network namespace, with the demo module
secret=$(sed -n 's/^EJABBERD_MACRO_COMPONENT_SECRET=//p' "$state/secrets.env")
cat > "$out/settings.json" <<EOF
{"component": {"componentHostname": "push.$DOMAIN", "componentKey": "$secret",
               "serverHostname": "127.0.0.1", "serverPort": 5347},
 "pushModules": {"demo": {"type": "demo"}},
 "timeout": {"xmppconnectionError": "2s"}}
EOF
chmod 644 "$out/settings.json"
"$ENGINE" run -d --name "$NAME-apushd" --network "container:$NAME" -e APUSHD_LOG=debug \
    -v "$out/settings.json:/etc/apushd/settings.json:ro,Z" "$APUSHD_IMAGE" >/dev/null
for _ in $(seq 30); do
    "$ENGINE" logs "$NAME-apushd" 2>&1 | grep -q 'msg=connected' && break
    sleep 1
done
check "apushd connected as push.$DOMAIN" sh -c "'$ENGINE' logs '$NAME-apushd' 2>&1 | grep -q 'msg=connected'"

# Erlang in the server's container: the device's key, and opening an envelope
erl() {
    "$ENGINE" exec "$NAME" sh -c 'cd /opt/ejabberd-26.09/bin && e=$(find .. -path "*/bin/erl" -type f | head -1) &&
        b=$(find ../releases -name start_clean.boot | head -1) &&
        "$e" -boot "${b%.boot}" -boot_var RELEASE_LIB ../lib -noshell -pa ../lib/*/ebin -eval "$0"' "$1"
}
read -r pub priv < <(erl '{P, S} = crypto:generate_key(ecdh, x25519),
    io:format("~s ~s~n", [base64:encode(P), base64:encode(S)]), halt().')

client() {
    "$ENGINE" run --rm --network "container:$NAME" -v "$here/xmpp-client.py:/c.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /c.py "$@"
}
client push localhost 5223 "ann@$DOMAIN" secret-ann phone "bob@$DOMAIN" Bob "push.$DOMAIN" tok-1 \
    pushModule=demo "apushEncryptionPublicKey=$pub" >/dev/null
client send localhost 5223 "bob@$DOMAIN" secret-bob laptop "ann@$DOMAIN" chat "hello ann" >/dev/null

for _ in $(seq 20); do
    "$ENGINE" logs "$NAME-apushd" 2>&1 | grep -q 'demo push envelope' && break
    sleep 1
done
envelope=$("$ENGINE" logs "$NAME-apushd" 2>&1 | sed -n 's/.*msg="demo push envelope" apushEncrypted="\{0,1\}\([A-Za-z0-9+/=]*\)"\{0,1\}$/\1/p' | tail -1)
check "apushd got a sealed push" [ -n "$envelope" ]
summary=$(erl "<<1, Eph:32/binary, N:12/binary, T:16/binary, C/binary>> = base64:decode(<<\"$envelope\">>),
    Sec = crypto:compute_key(ecdh, Eph, base64:decode(<<\"$priv\">>), x25519),
    Prk = crypto:mac(hmac, sha256, <<0:256>>, Sec),
    <<K:32/binary, _/binary>> = crypto:mac(hmac, sha256, Prk, <<\"apush-v2\", 1>>),
    io:format(\"~s~n\", [crypto:crypto_one_time_aead(aes_256_gcm, K, N, C, <<\"apush-v2\">>, T, false)]),
    halt()." 2>/dev/null || true)
echo "      the summary: $summary"
check "it is a message from bob" grep -q "\"chat\":\"bob@$DOMAIN\"" <<<"$summary"
check "it names him as ann's roster does" grep -q '"name":"Bob"' <<<"$summary"
check "it is the first from him" grep -q '"count":1' <<<"$summary"
check "it is for ann" grep -q "\"account\":\"ann@$DOMAIN\"" <<<"$summary"
check "the message's text is not in it" bash -c '! grep -q "hello ann" <<<"$0"' "$summary"
if [ "$fail" != 0 ]; then
    echo "--- apushd:"; "$ENGINE" logs "$NAME-apushd" 2>&1 | tail -20
fi
exit "$fail"
