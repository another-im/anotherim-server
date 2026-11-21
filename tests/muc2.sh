#!/usr/bin/env bash
# The group rooms' deployment, dry: make env MUC2=1, make dns, make
# certs-selfsigned and compose config with compose.muc2.yaml, for the test
# domain muc2rig.test. Nothing runs but python3 in a container, for reading
# compose's JSON; the component's image is not needed (compose config only
# names it).
#
#   tests/muc2.sh       `make test-muc2`
#
# Checked: the component's env (muc2.<domain>, the server's domain, its own
# listener's port and its own secret, the one secrets.env's hosts map for
# muc2.<domain> holds, not the other components'), 0600 in a 0700
# directory, rewritten and the secret kept by a second make env;
# compose.env's file list and image; make env without MUC2, or with
# MUC2=0, dropping both, and MUC2=2 refused; make dns's A, AAAA and servers' SRV for muc2 with
# MUC2=1 given and when compose.env has it, and none without; the
# self-signed certificate naming muc2.<domain>; compose config valid with
# the file, the component in ejabberd's network namespace with its env, the
# volume at /var/lib/muc2, and ejabberd's ports unchanged by it. Exit
# status 0 when every check holds.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
COMPOSE=${COMPOSE:-$ENGINE compose}
MUC2_IMAGE=${MUC2_IMAGE:-localhost/muc2-standin:test}
DOMAIN=muc2rig.test
IP=192.0.2.52
IP6=2001:db8::52
state=$root/state/$DOMAIN
fail=0

cleanup() { [ "${KEEP:-0}" = 1 ] && echo "kept: $state" || rm -rf "$state"; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check() {   # check DESCRIPTION COMMAND...
    if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}
line() {    # line FILE LINE: FILE holds LINE
    grep -qxF "$2" "$1"
}
menv() {    # menv SETTING...: make env for the test domain
    make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP ENGINE="$ENGINE" \
        MUC2_IMAGE="$MUC2_IMAGE" "$@" 2>&1
}
mdns() {    # mdns SETTING...: make dns for the test domain, the zone's path
    make -C "$root" --no-print-directory -s dns DOMAIN=$DOMAIN IP=$IP IP6=$IP6 "$@" >/dev/null
    echo "$state/dns.zone"
}

rm -rf "$state"
out=$(menv MUC2=1)
echo "$out" | sed 's/^/      /'
env=$state/muc2/env
secret=$(sed -n 's/^EJABBERD_MACRO_COMPONENT_SECRET=//p' "$state/secrets.env")
check "make env MUC2=1 writes the component's env: muc2.<domain>" line "$env" "MUC2_DOMAIN=muc2.$DOMAIN"
check "the server's domain" line "$env" "MUC2_SERVER=$DOMAIN"
muc2_secret=$(sed -n 's/^EJABBERD_MACRO_MUC2_COMPONENT={muc2\.'"$DOMAIN"': {password: \([A-Za-z0-9]*\)}}$/\1/p' "$state/secrets.env")
check "secrets.env holds the group rooms' listener: muc2.<domain> and a secret" [ -n "$muc2_secret" ]
check "the component's secret is that one, not the others'" \
    eval '[ "$muc2_secret" != "$secret" ] && line "$env" "COMPONENT_SECRET=$muc2_secret"'
check "the port is its own listener's" line "$env" "MUC2_PORT=5348"
check "the env is 0600, its directory 0700" \
    [ "$(stat -c %a "$env") $(stat -c %a "$state/muc2")" = "600 700" ]
check "compose.env names compose.muc2.yaml and the image" \
    eval 'line "$state/compose.env" COMPOSE_FILE=compose.yaml:compose.muc2.yaml &&
          line "$state/compose.env" "MUC2_IMAGE=$MUC2_IMAGE"'
check "make env says so" grep -q "^make env: group rooms (MUC2): muc2.$DOMAIN" <<<"$out"
menv MUC2=1 CERTS=acme >/dev/null
check "a second make env keeps the secret" line "$env" "COMPONENT_SECRET=$muc2_secret"
check "with CERTS=acme the file comes after acme's" \
    line "$state/compose.env" COMPOSE_FILE=compose.yaml:compose.acme.yaml:compose.muc2.yaml

zone=$(mdns)
sed 's/^/      /' "$zone"
check "make dns (compose.env has MUC2): muc2's A and AAAA" \
    eval 'grep -qE "^muc2 +IN A +$IP\$" "$zone" && grep -qE "^muc2 +IN AAAA +$IP6\$" "$zone"'
check "and its servers' SRV to the domain on 5269" \
    grep -qE "^_xmpp-server\._tcp\.muc2 +IN SRV +0 5 5269 $DOMAIN\.\$" "$zone"

config() {  # compose config of the deployment as make env wrote it, as JSON
    (cd "$root" && $COMPOSE --env-file "$state/compose.env" config --format json 2>/dev/null)
}
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
python() {  # python ARGS...: python3 in a container, stdin passed
    "$ENGINE" run --rm -i --network none "$PYTHON_IMAGE" python3 "$@"
}
ports() {   # ejabberd's published ports, one "published:target/protocol" a line
    python -c 'import json,sys
for p in json.load(sys.stdin)["services"]["ejabberd"]["ports"]:
    print("%s:%s/%s" % (p.get("published"), p["target"], p.get("protocol", "tcp")))'
}
menv MUC2=1 >/dev/null
check "compose config is valid with compose.muc2.yaml" config >/dev/null
cfg=$(config || true)
got=$(ports <<<"$cfg" | sort)
base=$( (cd "$root" && COMPOSE_FILE=compose.yaml $COMPOSE --env-file "$state/compose.env" config --format json 2>/dev/null) |
    ports | sort)
check "ejabberd's ports are its own, none added" eval '[ -n "$base" ] && [ "$base" = "$got" ]'
check "the component: its image, ejabberd's network, its env, the volume, restarted" \
    python -c 'import json,sys
c=json.load(sys.stdin); m=c["services"]["muc2"]
v={x["target"]: x for x in m["volumes"]}
assert m["image"] == sys.argv[1], m["image"]
assert m["network_mode"] == "service:ejabberd", m["network_mode"]
assert m["environment"]["MUC2_DOMAIN"] == "muc2." + sys.argv[2]
assert m["environment"]["MUC2_SERVER"] == sys.argv[2]
assert m["environment"]["COMPONENT_SECRET"] == sys.argv[3]
assert m["environment"]["MUC2_PORT"] == "5348"
assert v["/var/lib/muc2"]["type"] == "volume" and "muc2" in c["volumes"]
assert m["restart"] == "unless-stopped"
assert "ports" not in m' \
    "$MUC2_IMAGE" "$DOMAIN" "$muc2_secret" <<<"$cfg"

menv >/dev/null
check "make env without MUC2: no file, no image" \
    eval '! grep -q "compose.muc2.yaml\|^MUC2_IMAGE=" "$state/compose.env"'
menv MUC2=1 >/dev/null
menv MUC2=0 >/dev/null
check "make env MUC2=0: no file, no image" \
    eval '! grep -q "compose.muc2.yaml\|^MUC2_IMAGE=" "$state/compose.env"'
check "MUC2=2 is refused" grep -q "MUC2 is 0 or 1" <<<"$(menv MUC2=2 || true)"
check "and so is DELTAGRAM=yes" grep -q "DELTAGRAM is 0 or 1" <<<"$(menv DELTAGRAM=yes || true)"
zone=$(mdns)
check "make dns then lists no muc2 record" eval '! grep -qE "^(muc2|_xmpp-server\._tcp\.muc2) " "$zone"'
zone=$(mdns MUC2=1)
check "make dns MUC2=1 lists it all the same" grep -qE "^muc2 +IN A +$IP\$" "$zone"

make -C "$root" --no-print-directory -s certs-selfsigned DOMAIN=$DOMAIN >/dev/null
check "make certs-selfsigned names muc2.<domain>" \
    eval 'openssl x509 -in "$state/certs/server.pem" -noout -checkhost "muc2.$DOMAIN" | grep -q "does match"'

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
