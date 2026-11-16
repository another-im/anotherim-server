#!/usr/bin/env bash
# tls-sync.sh, the Telegram gateway's copy of the server's certificate, on
# the layouts a server keeps it in: `make test-tls-sync` (tests/tls-sync.sh
# [IMAGE]). Each case runs tls-sync.sh once as compose runs it (root with
# only CHOWN and DAC_READ_SEARCH, no network, a read-only root and a tmpfs
# /tmp) in a container of the server's image, over a stand-in for
# state/<domain>/certs and for the database volume's acme/live (its files
# 0600 of ejabberd's uid 9000), and looks at what it wrote.
#
# Checked: one file with the chain and key (make certs-selfsigned's, and
# ACME's); certbot's fullchain.pem + privkey.pem; cert.pem + chain.pem +
# privkey.pem, the chain put after the certificate up to the root (left
# out); the key of another certificate in the directory not taken; a
# certificate for another name, an expired one, and one with no key
# skipped; of two good ones the one that expires last, whatever the files'
# times; a file being rewritten is not taken half-written; no certificate
# at all is one line and nothing written; the copy is 65534's, cert 0444,
# key 0400. Exit status 0 when every check holds.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
DOMAIN=tls.test
NAME=anotherim-server-tls-sync-test-$$
tmp=$(mktemp -d)
fail=0

cleanup() {
    "$ENGINE" rm -f "$NAME-bg" >/dev/null 2>&1 || true
    "$ENGINE" volume rm -f "$NAME" >/dev/null 2>&1 || true
    # the stand-ins' files belong to subordinate uids under rootless podman
    "$ENGINE" unshare rm -rf "$tmp" 2>/dev/null || rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check() {   # check DESCRIPTION COMMAND...
    if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}
has() { local l; for l; do grep -qxF "$l" <<<"$out" || return 1; done; }   # has LINE...

# A test CA (root, intermediate) and leaves, made with the image's openssl.
mk() {
    "$ENGINE" run --rm --user 0 -v "$tmp:/w:z" --entrypoint sh "$IMAGE" -c "$1"
}
mk '
set -e; cd /w; o() { openssl "$@" 2>/dev/null; }
o req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj /CN=root -keyout root.key -out root.crt
o req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj /CN=inter -keyout inter.key -out inter.csr
printf "basicConstraints=critical,CA:true\n" > ca.ext
o x509 -req -in inter.csr -CA root.crt -CAkey root.key -days 30 -extfile ca.ext -out inter.crt
leaf() {  # leaf NAME DAYS SAN [START]
    o req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$1" -keyout "$1.key" -out "$1.csr"
    printf "subjectAltName=%s\n" "$3" > "$1.ext"
    o x509 -req -in "$1.csr" -CA inter.crt -CAkey inter.key ${4:+-not_before $4} -days "$2" -extfile "$1.ext" -out "$1.crt"
}
leaf short 10 DNS:tls.test,DNS:conference.tls.test
leaf long 20 DNS:tls.test
leaf longest 25 DNS:tls.test
leaf other 28 DNS:other.test
leaf wild 27 DNS:*.tls.test
leaf old 1 DNS:tls.test 20200101000000Z
'
for f in root inter short long longest other wild old; do
    [ -s "$tmp/$f.crt" ] || { echo "the test certificates were not made ($f)"; exit 1; }
done
fp() { "$ENGINE" run --rm -v "$1:/f:ro,z" --entrypoint openssl "$IMAGE" x509 -in /f -noout -fingerprint -sha256 2>/dev/null; }
for f in short long longest other; do eval "fp_$f='$(fp "$tmp/$f.crt")'"; done

# case NAME: an empty certs/ and acme/live/ of their own
case_dir() { c=$tmp/case-$1; mkdir -p "$c/certs" "$c/database/acme/live"; echo "$c"; }
sync() {    # sync CASE: tls-sync.sh once into a fresh volume; its stderr
    "$ENGINE" volume rm -f "$NAME" >/dev/null 2>&1 || true
    "$ENGINE" unshare chown -R 9000:9000 "$1/database" 2>/dev/null || true
    "$ENGINE" run --rm --user 0 --network none --read-only --tmpfs /tmp --cap-drop ALL \
        --cap-add CHOWN --cap-add DAC_READ_SEARCH -e DOMAIN=$DOMAIN -e TLS_SETTLE="${TLS_SETTLE:-1}" \
        --entrypoint /bin/sh -v "$root/tls-sync.sh:/tls-sync.sh:ro,z" -v "$1/database:/database:ro,z" \
        -v "$1/certs:/certs:ro,z" -v "$NAME:/tls" "$IMAGE" /tls-sync.sh once 2>&1 || echo "tls-sync failed: $?"
}
installed() {   # the fingerprint of the copy's leaf; "chain N" its count; "key ok" when the key is the leaf's
    "$ENGINE" run --rm --user 0 -v "$NAME:/tls:ro" --entrypoint sh "$IMAGE" -c '
        [ -f /tls/cert.pem ] || exit 0
        openssl x509 -in /tls/cert.pem -noout -fingerprint -sha256 2>/dev/null
        echo "chain $(grep -c "BEGIN CERTIFICATE" /tls/cert.pem)"
        [ "$(openssl x509 -in /tls/cert.pem -noout -pubkey)" = "$(openssl pkey -in /tls/key.pem -pubout)" ] && echo "key ok"
        stat -c "%n %u:%g %a" /tls/cert.pem /tls/key.pem' 2>/dev/null || true
}
acme_file() {   # acme_file CASE NAME LEAF: ejabberd's way, the chain and the key in one 0600 file
    cat "$tmp/$3.crt" "$tmp/inter.crt" "$tmp/$3.key" > "$1/database/acme/live/$2"
    chmod 0600 "$1/database/acme/live/$2"
}

c=$(case_dir one)
cat "$tmp/short.crt" "$tmp/inter.crt" "$tmp/short.key" > "$c/certs/server.pem"
out=$(sync "$c"); echo "$out" | sed 's/^/      /'
check "one file with the chain and key is taken" has "tls-sync: the gateway's certificate from /certs/server.pem"
out=$(installed); echo "$out" | sed 's/^/      /'
check "its certificate, its chain without the root, its key" \
    has "$fp_short" "chain 2" "key ok"
check "the copy is the gateway's: cert 0444, key 0400, owned by 65534" \
    has "/tls/cert.pem 65534:65534 444" "/tls/key.pem 65534:65534 400"

c=$(case_dir certbot)
cat "$tmp/long.crt" "$tmp/inter.crt" > "$c/certs/fullchain.pem"
cp "$tmp/long.key" "$c/certs/privkey.pem"
cp "$tmp/other.key" "$c/certs/another-key.pem"
out=$(sync "$c"); echo "$out" | sed 's/^/      /'
check "certbot's fullchain.pem + privkey.pem: the certificate with its own key" \
    has "tls-sync: the gateway's certificate from /certs/fullchain.pem, its key from /certs/privkey.pem"
out=$(installed)
check "the leaf, the intermediate, the matching key" has "$fp_long" "chain 2" "key ok"

c=$(case_dir three)
cp "$tmp/long.crt" "$c/certs/cert.pem"; cp "$tmp/inter.crt" "$c/certs/chain.pem"
cp "$tmp/root.crt" "$c/certs/root.pem"; cp "$tmp/long.key" "$c/certs/privkey.pem"
out=$(sync "$c"); echo "$out" | sed 's/^/      /'
check "cert.pem + chain.pem + privkey.pem: the chain built from the other files, the root left out" \
    has "tls-sync: the gateway's certificate from /certs/cert.pem, its key from /certs/privkey.pem"
out=$(installed)
check "two certificates in the copy, the key the leaf's" has "$fp_long" "chain 2" "key ok"

c=$(case_dir skip)
cat "$tmp/other.crt" "$tmp/other.key" > "$c/certs/a-other.pem"     # another name, expires last
cat "$tmp/wild.crt" "$tmp/wild.key" > "$c/certs/b-wild.pem"        # *.tls.test is not tls.test
cat "$tmp/old.crt" "$tmp/old.key" > "$c/certs/c-old.pem"           # expired
cp "$tmp/longest.crt" "$c/certs/d-nokey.pem"                       # no key anywhere
cat "$tmp/short.crt" "$tmp/short.key" > "$c/certs/e-short.pem"
out=$(sync "$c"); echo "$out" | sed 's/^/      /'
check "another name, a wildcard one level down, an expired one and one without its key are skipped" \
    has "tls-sync: the gateway's certificate from /certs/e-short.pem"
out=$(installed)
check "so the copy is the only good one" has "$fp_short"

c=$(case_dir expiry)
acme_file "$c" 0123456789abcdef0123456789abcdef01234567 longest
cat "$tmp/short.crt" "$tmp/short.key" > "$c/certs/server.pem"
touch -d '2020-01-01' "$c/database/acme/live/"*
out=$(sync "$c"); echo "$out" | sed 's/^/      /'
check "of two good ones the one that expires last, though its file is older (ACME's, 0600 of uid 9000)" \
    has "tls-sync: the gateway's certificate from /database/acme/live/0123456789abcdef0123456789abcdef01234567"
out=$(installed)
check "ACME's certificate in the copy" has "$fp_longest" "key ok"
out=$(sync "$c" 2>&1; "$ENGINE" run --rm --user 0 --network none --read-only --tmpfs /tmp --cap-drop ALL \
    --cap-add CHOWN --cap-add DAC_READ_SEARCH -e DOMAIN=$DOMAIN -e TLS_SETTLE=0 --entrypoint /bin/sh \
    -v "$root/tls-sync.sh:/tls-sync.sh:ro,z" -v "$c/database:/database:ro,z" -v "$c/certs:/certs:ro,z" \
    -v "$NAME:/tls" "$IMAGE" /tls-sync.sh once 2>&1)
check "and nothing again while it is the same" \
    [ "$out" = "tls-sync: the gateway's certificate from /database/acme/live/0123456789abcdef0123456789abcdef01234567" ]

c=$(case_dir rewrite)
cat "$tmp/short.crt" "$tmp/short.key" > "$c/certs/server.pem"
"$ENGINE" unshare chown -R 9000:9000 "$c/database" 2>/dev/null || true
# a writer that rewrites the ACME file in place every half second, the key
# last, for ten seconds: its half-written form has the certificate and no key
"$ENGINE" run -d --rm --name "$NAME-bg" --user 0 -v "$c/database:/database:z" -v "$tmp:/w:ro,z" \
    --entrypoint sh "$IMAGE" -c '
        f=/database/acme/live/0123456789abcdef0123456789abcdef01234567
        for i in $(seq 20); do cat /w/longest.crt /w/inter.crt > $f; sleep 0.25; cat /w/longest.key >> $f; sleep 0.25; done' >/dev/null
sleep 0.4
out=$(TLS_SETTLE=1 sync "$c" 2>&1); echo "$out" | sed 's/^/      /'
"$ENGINE" wait "$NAME-bg" >/dev/null 2>&1 || true
check "a file rewritten in place is not taken while it changes" \
    has "tls-sync: the certificate files keep changing; again at the next round"
out=$(TLS_SETTLE=1 sync "$c" 2>&1); echo "$out" | sed 's/^/      /'
check "and taken whole once it is still" \
    has "tls-sync: the gateway's certificate from /database/acme/live/0123456789abcdef0123456789abcdef01234567"
out=$(installed)
check "with its key" has "$fp_longest" "key ok"

c=$(case_dir none)
cp "$tmp/longest.crt" "$c/certs/cert.pem"
out=$(sync "$c"); echo "$out" | sed 's/^/      /'
check "no certificate with its key: one line" [ "$out" = "tls-sync: no certificate for $DOMAIN with its key yet" ]
out=$(installed)
check "and nothing written" [ -z "$out" ]

exit $fail
