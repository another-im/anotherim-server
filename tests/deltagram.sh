#!/usr/bin/env bash
# The Delta Chat gateway's deployment, dry: make env DELTAGRAM=1, make dns
# DELTAGRAM=1 and compose config with compose.deltagram.yaml, for the test
# domain deltagram.test. Nothing runs but the containers make env runs.
#
#   tests/deltagram.sh       `make test-deltagram`
#
# The gateway's image is not needed: the test builds a stand-in,
# localhost/deltagram-standin:test, on Debian's slim base with a fake
# `postimeesd` (a shell script, below) that does what make env asks of the
# real one: `keygen -o FILE -owner UID:GID` writes a key and hands it to the
# owner, 0400; `dkim-keygen -o FILE` writes a PEM-looking file and prints a
# TXT value on stdout (an RSA-2048 one's length, so make dns has to split it
# into strings). DELTAGRAM_IMAGE=<the real image> runs the real postimeesd
# instead. No ejabberd image is needed either: make env runs only the
# gateway's.
#
# Checked: the env (delta.<domain>, the mail domain, its own component secret,
# LEGACY_MX, SMARTHOST), compose.env's file list and image; the two keys
# made once (over a half-made one), owned by 65534 and 0400, kept with the DKIM record by a second
# make env; LEGACY_MX kept when not given, replaced and cleared when given;
# a bad LEGACY_MX refused with nothing written; make dns's mail records (MX,
# SPF, the DKIM key split into strings or as dkim-keygen's whole line, a
# placeholder without it, DMARC, the PTR note) and none without DELTAGRAM;
# compose config valid with the file, ejabberd's ports keeping its own and
# adding 25 -> 2525 (with CERTS=acme's 80 too), the gateway in ejabberd's
# network namespace on its own component port (5351) with its env and both
# keys read-only. Exit status 0
# when every check holds.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
BASE_IMAGE=${BASE_IMAGE:-docker.io/library/debian:trixie-slim}
DOMAIN=deltagram.test
IP=192.0.2.25
IP6=2001:db8::25
state=$root/state/$DOMAIN

if [ -z "${DELTAGRAM_IMAGE:-}" ]; then
    DELTAGRAM_IMAGE=localhost/deltagram-standin:test
    ctx=$(mktemp -d)
    cat > "$ctx/postimeesd" <<'EOF'
#!/bin/sh
# the stand-in postimeesd of tests/deltagram.sh: keygen and dkim-keygen only
set -eu
cmd=$1; shift
out= owner=
while [ $# -gt 0 ]; do
    case $1 in -o) out=$2; shift 2 ;; -owner) owner=$2; shift 2 ;; *) echo "postimeesd: $1?" >&2; exit 2 ;; esac
done
[ -n "$out" ] && [ ! -e "$out" ] || { echo "postimeesd: -o FILE, a new one" >&2; exit 2; }
case $cmd in
keygen)
    (umask 077; head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$out")
    [ -z "$owner" ] || chown "$owner" "$out"
    chmod 0400 "$out" ;;
dkim-keygen)
    (umask 077; { echo '-----BEGIN PRIVATE KEY-----'; head -c 1200 /dev/urandom | base64; echo '-----END PRIVATE KEY-----'; } > "$out")
    printf 'v=DKIM1; k=rsa; p=%s\n' "$(head -c 294 /dev/urandom | base64 -w0)" ;;
*) echo "postimeesd: $cmd?" >&2; exit 2 ;;
esac
EOF
    printf 'FROM %s\nCOPY postimeesd /usr/local/bin/postimeesd\nRUN chmod 0755 /usr/local/bin/postimeesd\nUSER 65534:65534\n' \
        "$BASE_IMAGE" > "$ctx/Containerfile"
    "$ENGINE" build -q -t "$DELTAGRAM_IMAGE" -f "$ctx/Containerfile" "$ctx" >/dev/null
    rm -rf "$ctx"
fi

wipe() {    # the test domain's state, the keys too (owned by the container's user)
    [ -d "$state" ] || return 0
    "$ENGINE" run --rm --user 0 --entrypoint sh -v "$root/state:/s:Z" "$DELTAGRAM_IMAGE" -c "rm -rf /s/$DOMAIN"
}
cleanup() { [ "${KEEP:-0}" = 1 ] && echo "kept: $state" || wipe; }
on_exit cleanup nohup

line() {    # line FILE LINE: FILE holds LINE
    grep -qxF "$2" "$1"
}
menv() {    # menv SETTING...: make env for the test domain
    make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP ENGINE="$ENGINE" \
        DELTAGRAM_IMAGE="$DELTAGRAM_IMAGE" "$@" 2>&1
}
keys() {    # owner, mode and checksum of the two keys, as the container sees them
    "$ENGINE" run --rm --user 0 --entrypoint sh -v "$state/deltagram:/k:ro,Z" "$DELTAGRAM_IMAGE" \
        -c 'for f in key dkim.pem; do echo "$f $(stat -c "%u:%g %a" /k/$f) $(cksum < /k/$f)"; done'
}

wipe
# what a make env that stopped half-way leaves: the next one starts over
mkdir -p "$state/deltagram" && touch "$state/deltagram/dkim.pem.tmp"
out=$(menv DELTAGRAM=1 LEGACY_MX=mx.old.test:25)
echo "$out" | sed 's/^/      /'
env=$state/deltagram/env
secret=$(sed -n "s/^EJABBERD_MACRO_DELTA_COMPONENT={delta\.$DOMAIN: {password: \([A-Za-z0-9]*\)}}\$/\1/p" "$state/secrets.env")
push=$(sed -n 's/^EJABBERD_MACRO_COMPONENT_SECRET=//p' "$state/secrets.env")
check "make env DELTAGRAM=1 writes the gateway's env" \
    line "$env" "DELTAGRAM_DOMAIN=delta.$DOMAIN"
check "the mail domain is the XMPP domain" line "$env" "MAIL_DOMAIN=$DOMAIN"
check "the component secret is delta.<domain>'s own" \
    eval '[ -n "$secret" ] && [ "$secret" != "$push" ] && line "$env" "COMPONENT_SECRET=$secret"' 
check "LEGACY_MX as given, SMARTHOST none" \
    eval 'line "$env" LEGACY_MX=mx.old.test:25 && line "$env" SMARTHOST='
check "the env is 0600, its directory 0700" \
    [ "$(stat -c %a "$env") $(stat -c %a "$state/deltagram")" = "600 700" ]
check "compose.env names compose.deltagram.yaml and the image" \
    eval 'line "$state/compose.env" COMPOSE_FILE=compose.yaml:compose.postgres.yaml:compose.deltagram.yaml &&
          line "$state/compose.env" "DELTAGRAM_IMAGE=$DELTAGRAM_IMAGE"'
first=$(keys)
echo "$first" | sed 's/^/      /'
check "the master key: 65534's, 0400" grep -q '^key 65534:65534 400 ' <<<"$first"
check "the DKIM key: 65534's, 0400" grep -q '^dkim.pem 65534:65534 400 ' <<<"$first"
check "dkim.txt is the record dkim-keygen printed" grep -q '^v=DKIM1; k=rsa; p=' "$state/deltagram/dkim.txt"
check "a half-made key left before is made again, nothing .tmp left" \
    eval '[ -z "$(ls "$state/deltagram" | grep "\.tmp$")" ]' 
dkim=$(cat "$state/deltagram/dkim.txt")

out=$(menv DELTAGRAM=1 SMARTHOST='smtp.relay.test:587 gw:pass')
check "a second make env keeps both keys" [ "$(keys)" = "$first" ]
check "and the DKIM record" [ "$(cat "$state/deltagram/dkim.txt")" = "$dkim" ]
check "LEGACY_MX kept when not given, SMARTHOST as given" \
    eval 'line "$env" LEGACY_MX=mx.old.test:25 && line "$env" "SMARTHOST=smtp.relay.test:587 gw:pass"'
out=$(menv DELTAGRAM=1 LEGACY_MX=)
check "LEGACY_MX= clears it, SMARTHOST kept" \
    eval 'line "$env" LEGACY_MX= && line "$env" "SMARTHOST=smtp.relay.test:587 gw:pass"'
before=$(cat "$env" "$state/compose.env")
if menv DELTAGRAM=1 CERTS=acme LEGACY_MX='mx.old.test 25' >/dev/null; then refused=no; else refused=yes; fi
check "a LEGACY_MX with a space is refused" [ $refused = yes ]
check "and nothing is written" [ "$(cat "$env" "$state/compose.env")" = "$before" ]

zone=$state/dns.zone
make -C "$root" --no-print-directory -s dns DOMAIN=$DOMAIN IP=$IP IP6=$IP6 DELTAGRAM=1 >/dev/null
sed 's/^/      /' "$zone"
check "make dns DELTAGRAM=1: MX 10 to the host" grep -qE '^@ +IN MX +10 deltagram\.test\.$' "$zone"
check "the host's A and AAAA it points at" \
    eval 'grep -qE "^@ +IN A +$IP\$" "$zone" && grep -qE "^@ +IN AAAA +$IP6\$" "$zone"'
check "SPF a mx -all" grep -qE '^@ +IN TXT +"v=spf1 a mx -all"$' "$zone"
dkim_split() {  # the zone's DKIM record is dkim.txt's value in quoted strings of 250 at most
    local got strings
    got=$(sed -n 's/^deltagram\._domainkey  *IN TXT  *//p' "$zone")
    strings=$(grep -o '"[^"]*"' <<<"$got")
    [ "$(wc -l <<<"$strings")" -ge 2 ] && ! awk 'length > 252 { bad = 1 } END { exit !bad }' <<<"$strings" &&
        [ "$(sed 's/^"//; s/"$//' <<<"$strings" | tr -d '\n')" = "$(cat "$state/deltagram/dkim.txt")" ]
}
check "the DKIM record, in strings of 250 at most" dkim_split
check "DMARC p=reject, strict alignment" \
    grep -qE '^_dmarc +IN TXT +"v=DMARC1; p=reject; adkim=s; aspf=s"$' "$zone"
check "the PTR named for both addresses" grep -q "^; PTR: .*$IP and $IP6 back at $DOMAIN\\." "$zone"
cp "$state/deltagram/dkim.txt" "$state/deltagram/dkim.txt.keep"
echo 'deltagram._domainkey IN TXT ( "v=DKIM1; k=rsa; " "p=ABC" )' > "$state/deltagram/dkim.txt"
make -C "$root" --no-print-directory -s dns DOMAIN=$DOMAIN IP=$IP DELTAGRAM=1 >/dev/null
check "a whole zone line from dkim-keygen goes in as it is" \
    line "$zone" 'deltagram._domainkey IN TXT ( "v=DKIM1; k=rsa; " "p=ABC" )'
rm "$state/deltagram/dkim.txt"
make -C "$root" --no-print-directory -s dns DOMAIN=$DOMAIN IP=$IP DELTAGRAM=1 >/dev/null
check "without the key, a line saying to run make env" \
    grep -q '^; deltagram._domainkey IN TXT: no DKIM key yet, make env' "$zone"
mv "$state/deltagram/dkim.txt.keep" "$state/deltagram/dkim.txt"
make -C "$root" --no-print-directory -s dns DOMAIN=$DOMAIN IP=$IP >/dev/null
check "make dns without DELTAGRAM: no mail records" eval '! grep -qE "IN (MX|TXT)|_dmarc|PTR" "$zone"'

config() {  # compose config of the deployment as make env wrote it, as JSON
    (cd "$root" && $COMPOSE --env-file "$state/compose.env" config --format json 2>/dev/null)
}
python() {  # python ARGS...: python3 in a container, stdin passed
    "$ENGINE" run --rm -i --network none "$PYTHON_IMAGE" python3 "$@"
}
ports() {   # ejabberd's published ports, one "published:target/protocol" a line
    python -c 'import json,sys
for p in json.load(sys.stdin)["services"]["ejabberd"]["ports"]:
    print("%s:%s/%s" % (p.get("published"), p["target"], p.get("protocol", "tcp")))'
}
menv DELTAGRAM=1 >/dev/null
check "compose config is valid with compose.deltagram.yaml" config >/dev/null
cfg=$(config || true)
got=$(ports <<<"$cfg" | sort)
echo "$got" | tr '\n' ' ' | sed 's/^/      /'; echo
check "ejabberd publishes 25 -> 2525" grep -qx '25:2525/tcp' <<<"$got"
base=$( (cd "$root" && COMPOSE_FILE=compose.yaml $COMPOSE --env-file "$state/compose.env" config --format json 2>/dev/null) |
    ports | sort)
check "beside its own ports, all kept (${#base} bytes of them)" \
    eval '[ -n "$base" ] && [ "$(printf "%s\n25:2525/tcp\n" "$base" | sort)" = "$got" ]'
check "the gateway: its image, ejabberd's network, its port, its env, both keys read-only, the volume" \
    python -c 'import json,sys
c=json.load(sys.stdin); d=c["services"]["deltagram"]
v={x["target"]: x for x in d["volumes"]}
k, m = v["/run/credentials/gateway-key"], v["/run/credentials/dkim-key"]
assert d["image"] == sys.argv[1], d["image"]
assert d["network_mode"] == "service:ejabberd", d["network_mode"]
assert d["command"] == ["-data", "/var/lib/deltagram", "-port", "5351"], d["command"]
assert d["environment"]["CREDENTIALS_DIRECTORY"] == "/run/credentials"
assert d["environment"]["DELTAGRAM_DOMAIN"] == "delta." + sys.argv[2]
assert d["environment"]["MAIL_DOMAIN"] == sys.argv[2]
assert k["source"].endswith("/state/%s/deltagram/key" % sys.argv[2]) and k["read_only"]
assert m["source"].endswith("/state/%s/deltagram/dkim.pem" % sys.argv[2]) and m["read_only"]
assert v["/var/lib/deltagram"]["type"] == "volume" and "deltagram" in c["volumes"]' \
    "$DELTAGRAM_IMAGE" "$DOMAIN" <<<"$cfg"
menv DELTAGRAM=1 CERTS=acme >/dev/null
got=$(config | ports || true)
check "with CERTS=acme too: 80 -> 8080 and 25 -> 2525 both" \
    eval 'grep -qx 80:8080/tcp <<<"$got" && grep -qx 25:2525/tcp <<<"$got"'

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
