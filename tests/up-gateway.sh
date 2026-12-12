#!/usr/bin/env bash
# The UnifiedPush gateway (UP_GATEWAY=1): apushd's second component
# up.<domain> and its HTTP endpoint, on the compose deployment make env
# writes, with a distributor over XMPP as Conversations is one
# (http://gultsch.de/xmpp/drafts/unified-push; tests/xmpp-client.py updist):
#
#   tests/up-gateway.sh     `make test-up-gateway`; IMAGE and APUSHD_IMAGE are
#                           the images (APUSHD_IMAGE an apushd with the gateway)
#
# Dry first: make env without UP_GATEWAY writes no gateway; UP_GATEWAY=2 and
# a UP_GATEWAY_URL that is not http(s) are refused; UP_GATEWAY=1 writes the
# gateway into apushd's settings (up.<domain>, its endpoint URL, this
# server's accounts only), makes up.key once (0640 like the rest) and adds
# compose.up-gateway.yaml; UP_GATEWAY_OPEN=1 and UP_GATEWAY_DENY open it
# to other servers but those, kept by the next make env, closed again by
# UP_GATEWAY_OPEN=0; make dns lists up's A (and AAAA) records, its
# servers' SRV only when open; compose config publishes 8091 on the host's
# loopback alone and gives apushd its volume.
# Live (tests/compose.up-gateway.yaml publishes nothing on the host): the
# component connects; ann's distributor finds the feature in its disco,
# registers two instances and gets two https://up.<domain>/push/ endpoints;
# a GET there answers the UnifiedPush discovery document; a POST of 300
# binary bytes is 201 with TTL: 0 and reaches the distributor as one push
# iq from up.<domain> carrying exactly those bytes in base64; 4097 bytes are
# 413; a token changed by one character is 404; the instance the
# distributor answers item-not-found for is 410, and stays 410; past the
# endpoint's rate (3, then 1 a minute, for the test) 429 with Retry-After;
# apushd's log names no account and no token; and after apushd restarts
# the revoked endpoint is still 410 (its volume) and the other one still
# works. Exit status 0 when every check holds; KEEP=1 leaves it running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
IMAGE=${IMAGE:-dev.another.im/another-im/anotherim-server:latest}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
DOMAIN=upgw.test
IP=127.0.0.1
IP6=2001:db8::9
state=$root/state/$DOMAIN
dist=anotherim-upgw-dist
cd "$root"
rm -rf "$state"

compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
cleanup() {
    "$ENGINE" rm -f "$dist" >/dev/null 2>&1 || true
    if [ "${KEEP:-0}" = 1 ]; then
        echo "kept: COMPOSE_FILE=${COMPOSE_FILE:-} $COMPOSE --env-file $state/compose.env down -v"
    else
        [ -f "$state/compose.env" ] && compose down -v >/dev/null 2>&1 || true
        rm -rf "$state"
    fi
}
on_exit cleanup

up_env() { make_env IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" "$@" 2>/dev/null; }
settings=$state/apushd/settings.json
has_in() { grep -q -- "$2" "$1"; }

# --- dry: make env, make dns, compose config ---
up_env
check "make env without UP_GATEWAY: no gateway in apushd's settings" bash -c '! grep -q unifiedPush "$0"' "$settings"
check "nor compose.up-gateway.yaml" bash -c '! grep -q "^COMPOSE_FILE=.*compose.up-gateway.yaml" "$0"' "$state/compose.env"
refused=no; up_env UP_GATEWAY=2 || refused=yes
check "UP_GATEWAY=2 refused" [ "$refused" = yes ]
refused=no; up_env UP_GATEWAY=1 UP_GATEWAY_URL=ftp://up.example || refused=yes
check "a UP_GATEWAY_URL that is not http(s) refused" [ "$refused" = yes ]
up_env UP_GATEWAY=1
check "UP_GATEWAY=1: the gateway in apushd's settings as up.$DOMAIN" has_in "$settings" "\"componentHostname\": \"up.$DOMAIN\", \"listen\": \"0.0.0.0:8091\""
check "its endpoints at https://up.$DOMAIN" has_in "$settings" "\"publicUrl\": \"https://up.$DOMAIN\""
check "this server's accounts only" has_in "$settings" '"otherServers": false'
check "up.key made" [ -s "$state/apushd/up.key" ]
check "0640, like every file of apushd's" bash -c '[ -z "$(find "$0" -type f ! -perm 0640)" ]' "$state/apushd"
check "compose.up-gateway.yaml in compose.env" has_in "$state/compose.env" '^COMPOSE_FILE=.*compose.up-gateway.yaml'
key=$(cat "$state/apushd/up.key")
up_env UP_GATEWAY=1 UP_GATEWAY_OPEN=1 UP_GATEWAY_DENY="spam.example, bad.example"
check "a second make env keeps up.key" [ "$key" = "$(cat "$state/apushd/up.key")" ]
check "UP_GATEWAY_OPEN=1: other servers' accounts" has_in "$settings" '"otherServers": true'
check "UP_GATEWAY_DENY: but those" has_in "$settings" '"deniedDomains": \["spam.example", "bad.example"\]'
make -s --no-print-directory dns DOMAIN=$DOMAIN IP=192.0.2.9 IP6=$IP6 >/dev/null
check "make dns: up's A record" grep -qE '^up +IN A +192.0.2.9$' "$state/dns.zone"
check "and AAAA" grep -qE "^up +IN AAAA +$IP6\$" "$state/dns.zone"
check "and, open, its servers' SRV" grep -qE '^_xmpp-server._tcp.up +IN SRV +0 5 5269' "$state/dns.zone"
up_env UP_GATEWAY=1
check "UP_GATEWAY_OPEN kept by the next make env" has_in "$settings" '"otherServers": true'
up_env UP_GATEWAY=1 UP_GATEWAY_OPEN=0
check "UP_GATEWAY_OPEN=0 closes it" has_in "$settings" '"otherServers": false'
make -s --no-print-directory dns DOMAIN=$DOMAIN IP=192.0.2.9 >/dev/null
check "make dns, closed: the A record and no SRV" bash -c 'grep -qE "^up +IN A" "$0" && ! grep -q "_tcp.up " "$0"' "$state/dns.zone"
config=$(compose config 2>/dev/null || true)
check "compose config: 8091 published on the host's loopback alone" \
    bash -c '[ "$(grep -c "target: 8091" <<<"$0")" = 1 ] && grep -B3 "target: 8091" <<<"$0" | grep -q "host_ip: 127.0.0.1"' "$config"
check "apushd's volume for the revocations" grep -q 'target: /var/lib/apushd' <<<"$config"

# --- live ---
certs
# the test's own rate: 3 at once, then one a minute
python3 - "$settings" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["unifiedPush"].update(pushBurst=3, pushPerMinute=1)
json.dump(s, open(sys.argv[1], "w"), indent=2)
PY
export COMPOSE_FILE=compose.yaml:compose.postgres.yaml:compose.up-gateway.yaml:tests/compose.up-gateway.yaml
ctl() { compose exec -T ejabberd ejabberdctl "$@"; }
compose_up
ctl register ann "$DOMAIN" secret-ann >/dev/null
connected() { compose logs apushd 2>&1 | grep -c "msg=connected as=up.$DOMAIN" || true; }
wait_for 30 bash -c '[ "$('"$COMPOSE"' --env-file "'"$state"'/compose.env" logs apushd 2>&1 | grep -c "msg=connected as=up.'"$DOMAIN"'")" -ge 1 ]' || true
check "apushd connected as up.$DOMAIN" [ "$(connected)" -ge 1 ]
cid=$(compose ps -q ejabberd)
http() { xmpp_client "container:$cid" http "$@" 2>&1; }

log=$(mktemp)
xmpp_client --name "$dist" "container:$cid" updist localhost 5223 "ann@$DOMAIN" secret-ann "up.$DOMAIN" 120 one two:gone >"$log" 2>&1 &
wait_for 60 grep -q '^registered two ' "$log" || true
sed 's/^/      /' "$log"
check "the distributor finds the gateway's feature" grep -qx 'up feature: yes' "$log"
ep1=$(sed -n 's/^registered one \([^ ]*\) .*/\1/p' "$log")
ep2=$(sed -n 's/^registered two \([^ ]*\) .*/\1/p' "$log")
check "two endpoints at https://up.$DOMAIN/push/" bash -c '[[ $0 == https://up.'"$DOMAIN"'/push/?* && $1 == https://up.'"$DOMAIN"'/push/?* && $0 != "$1" ]]' "$ep1" "$ep2"
check "with an expiration" grep -qE '^registered one [^ ]+ 20[0-9-]{8}T[0-9:.]{12}Z$' "$log"
local1=http://127.0.0.1:8091/push/${ep1##*/}
local2=http://127.0.0.1:8091/push/${ep2##*/}

out=$(http GET "$local1")
check "GET: the UnifiedPush discovery document" has 'status 200 ttl - retry -' '{"unifiedpush":{"version":1}}'
out=$(http POST "$local1" bytes:300)
check "POST 300 bytes: 201, TTL: 0" has 'status 201 ttl 0 retry -'
want=$(python3 -c 'import base64; print(base64.b64encode(bytes(i % 256 for i in range(300))).decode())')
wait_for 10 grep -q '^push one ' "$log" || true
check "the distributor got them, exactly, as a push from up.$DOMAIN" grep -qxF "push one $want" "$log"
check "and nothing from anyone else" bash -c '! grep -q "^push from" "$0"' "$log"
out=$(http POST "$local1" bytes:4097)
check "POST 4097 bytes: 413" has 'status 413 ttl - retry -'
tok=${ep1##*/}
last=${tok: -1}; [ "$last" = A ] && swap=B || swap=A
out=$(http POST "http://127.0.0.1:8091/push/${tok%?}$swap" bytes:10)
check "a token changed by one character: 404" has 'status 404 ttl - retry -'
out=$(http POST "$local2" hello)
check "an instance the distributor says is gone: 410" has 'status 410 ttl - retry -'
out=$(http GET "$local2")
check "and its endpoint stays gone" has 'status 410 ttl - retry -'
codes=$(for _ in 1 2 3; do http POST "$local1" x | head -1; done)
check "past the endpoint's rate: 429 with Retry-After" grep -qx 'status 429 ttl - retry 60' <<<"$codes"
check "apushd's log names no account and no token" \
    bash -c '! '"$COMPOSE"' --env-file "'"$state"'/compose.env" logs apushd 2>&1 | grep -qE "ann@|${0:0:24}|${1:0:24}"' "${ep1##*/}" "${ep2##*/}"

compose restart apushd >/dev/null 2>&1
wait_for 30 bash -c '[ "$('"$COMPOSE"' --env-file "'"$state"'/compose.env" logs apushd 2>&1 | grep -c "msg=connected as=up.'"$DOMAIN"'")" -ge 2 ]' || true
out=$(http GET "$local2")
check "after apushd restarts: the revoked endpoint still 410 (its volume)" has 'status 410 ttl - retry -'
out=$(http GET "$local1")
check "and the other one still an endpoint" has 'status 200 ttl - retry -'
"$ENGINE" rm -f "$dist" >/dev/null 2>&1 || true
wait || true
rm -f "$log"
exit $fail
