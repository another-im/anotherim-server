#!/usr/bin/env bash
# The UnifiedPush server (WITH_NTFY=1, components/ntfy), dry: what make env, make
# dns, make show and make check write, say and refuse, and what compose makes
# of compose/ntfy.yaml. In a copy of this tree, with tests/compat/engine for
# the engine and stand-ins for DNS and the ports: no image, no container, no
# network. ~20 s. What ntfy itself does with these settings is a live row.
#
#   tests/ntfy.sh       `make test-ntfy`
#
# Checked: without NTFY no line of it anywhere; WITH_NTFY=1 with each of the three
# servers: its compose file, its image (its author's, by digest, not
# REGISTRY's), its port and access line, kept by the next make env, and its
# name in apushd's settings as the one private address allowed;
# compose config: a network of its own that no other service is on, one
# port on the loopback, no secret and no file of the state, closed to all
# but up*, nothing set that makes ntfy ask or serve anybody else, bounded and
# without capabilities; ENABLE_NTFY_ACCOUNTS; its name in make dns; make check: ok,
# no answer, an ntfy that is open to all; the refusals; another image given, kept and
# told of; PUSH_SERVICE=fpush and none; in a cluster on the host with ENABLE_CLUSTER_PARTS=1 alone; WITH_NTFY=0 leaves the
# files as they were before.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
tmp=$(mktemp -d)
[ -d "$tmp" ] || exit 1
cleanup() { cd "$tmp" && cd .. && rm -rf -- "$(basename "$tmp")"; }
on_exit cleanup
mkdir "$tmp/t" "$tmp/uploads" && tar -C "$root" --exclude=./state --exclude=./.git --exclude=./dist -cf - . | tar -xf - -C "$tmp/t"
t=$tmp/t IP=192.0.2.8 IP6=2001:db8::8
mk() { make -C "$t" --no-print-directory -s "$@" ENGINE="$here/compat/engine" REGISTRY=registry.example.org/im 2>&1; }
line() { grep -qxF "$2" "$1"; }
image=$(sed -n 's/^image_default=//p' "$root/components/ntfy/component")
config() { (cd "$t" && $COMPOSE --env-file "state/$1/compose.env" config --format json 2>/dev/null); }

check "the image is its author's, by digest" grep -qE '^docker\.io/binwiederhier/ntfy@sha256:[0-9a-f]{64}$' <<<"$image"
check "make show lists it, with every server" grep -qE 'NTFY +the UnifiedPush server \(ntfy\); with ejabberd, openfire or prosody' <<<"$(mk show)"

for s in ejabberd prosody openfire; do
    D=$s.up.example.org e=$t/state/$D/compose.env
    mk env DOMAIN=$D IP=$IP SERVER=$s >/dev/null
    check "$s: without NTFY nothing of it is written" eval '! grep -rqi "ntfy\|privateHost" "$t/state/$D" && ! grep -qi ntfy <<<"$(config $D)$(mk dns DOMAIN=$D IP=$IP)"; rm -f "$t/state/$D/dns.zone"'
    cp -a "$t/state/$D" "$tmp/before-$s"
    out=$(mk env DOMAIN=$D IP=$IP WITH_NTFY=1)
    check "$s: WITH_NTFY=1: its file, image, port and access line; a stranger reads nothing" \
        eval 'grep -q "^COMPOSE_FILE=.*:compose/ntfy.yaml\$" "$e" && line "$e" "NTFY_IMAGE=$image" && line "$e" NTFY_PORT=5451 && line "$e" ENABLE_NTFY_ACCOUNTS=1 && line "$e" "NTFY_ACCESS=*:up*:write-only"'
    check "  said, with the proxy and the accounts it wants" grep -q "UnifiedPush: https://ntfy.$D/, .*127.0.0.1:5451; each person needs an account" <<<"$out"
    check "  apushd may reach that one name on a private address" \
        python3 -c 'import json, sys; m = json.load(open(sys.argv[1]))["pushModules"]["anotherimWeb"]["webpush"]; assert m["privateHost"] == sys.argv[2] and "allowPrivateEndpoints" not in m' "$t/state/$D/apushd/settings.json" ntfy.$D
    cp "$e" "$tmp/e"; mk env DOMAIN=$D IP=$IP >/dev/null
    check "  kept by the next make env" cmp -s "$e" "$tmp/e"
    check "  compose config: alone in its network, on the loopback, closed, bounded" python3 -c '
import json, sys
c = json.load(sys.stdin); s = c["services"]; n = s.pop("ntfy")
assert list(n["networks"]) == ["ntfy"] and "network_mode" not in n, n["networks"]
for k, v in s.items(): assert "ntfy" not in (v.get("networks") or {}), k
assert [(p["host_ip"], p["published"], p["target"]) for p in n["ports"]] == [("127.0.0.1", "5451", 8080)], n["ports"]
assert [(v["type"], v["source"], v["target"]) for v in n["volumes"]] == [("volume", "ntfy", "/var/lib/ntfy")], n["volumes"]
assert not n.get("depends_on")
e = n["environment"]
want = {"NTFY_AUTH_DEFAULT_ACCESS": "deny-all", "NTFY_AUTH_ACCESS": "*:up*:write-only", "NTFY_ENABLE_SIGNUP": "false",
        "NTFY_ENABLE_LOGIN": "false", "NTFY_WEB_ROOT": "disable", "NTFY_BEHIND_PROXY": "true",
        "NTFY_VISITOR_SUBSCRIBER_RATE_LIMITING": "true", "NTFY_MESSAGE_SIZE_LIMIT": "4k"}
for k, v in want.items(): assert e[k] == v, (k, e.get(k))
assert e["NTFY_AUTH_FILE"].startswith("/var/lib/ntfy/")
for k in e:
    for w in ("UPSTREAM", "BASE_URL", "ATTACHMENT", "SMTP", "TWILIO", "FIREBASE", "WEB_PUSH", "STRIPE", "METRICS", "EXEMPT"): assert w not in k, k
assert n["read_only"] and n["cap_drop"] == ["ALL"] and int(n["mem_limit"]) == 256 << 20 and n["healthcheck"]["test"] and n["restart"] == "unless-stopped"
' <<<"$(config $D)"
    mk env DOMAIN=$D IP=$IP WITH_NTFY=0 >/dev/null
    check "$s: WITH_NTFY=0: the deployment's files are as they were" \
        diff -r "$tmp/before-$s" "$t/state/$D"
done

# without apushd nothing names the private host anywhere, and it is said
mkdir "$tmp/keys"; echo x > "$tmp/keys/app.p12"
echo '{"app": {"type": "apple", "is_default_module": true, "apns": {"certFilePath": "/etc/fpush/app.p12", "certPassword": "x", "topic": "im.example"}}}' > "$tmp/keys/modules.json"
for p in PUSH_SERVICE=fpush WITH_PUSH=0; do
    D=p${p#*=}.example.org
    out=$(mk env DOMAIN=$D IP=$IP WITH_NTFY=1 $p PUSH_FPUSH_KEYS="$tmp/keys")
    check "$p with WITH_NTFY=1: ntfy is on, no privateHost anywhere, and that our app gets no push is said" \
        eval 'grep -q ":compose/ntfy.yaml" "$t/state/$D/compose.env" && ! grep -rq privateHost "$t/state/$D" && [ "$(grep -c "our app gets no push through it with ${p/=0/=no}:" <<<"$out")" = 1 ] && config $D >/dev/null'
done

D=n.example.org e=$t/state/$D/compose.env
mk env DOMAIN=$D IP=$IP WITH_NTFY=1 ENABLE_NTFY_ACCOUNTS=0 NTFY_PORT=6447 >/dev/null
check "ENABLE_NTFY_ACCOUNTS=0: whoever knows a topic reads it" line "$e" "NTFY_ACCESS=*:up*:read-write"
check "  compose passes it on" grep -q '"NTFY_AUTH_ACCESS": "\*:up\*:read-write"' <<<"$(config $D)"
mk env DOMAIN=$D IP=$IP ENABLE_NTFY_ACCOUNTS=1 >/dev/null
check "  and back; the port kept" eval 'line "$e" "NTFY_ACCESS=*:up*:write-only" && line "$e" NTFY_PORT=6447'

z=$(mk dns DOMAIN=$D IP=$IP IP6=$IP6)
check "make dns: ntfy's A and AAAA, and where the proxy leads" \
    eval 'grep -qE "^ntfy +IN A +$IP\$" <<<"$z" && grep -qE "^ntfy +IN AAAA +$IP6\$" <<<"$z" && grep -q "ntfy.$D: .*your TLS proxy" <<<"$z"'
check "  no SRV record, and not among the certificate's names" \
    eval '! grep -q "SRV.*ntfy" <<<"$z" && ! grep -q "^ntfy\|ntfy\." <<<"$(cd "$t" && DOMAIN=$D scripts/dns.sh certnames)"'
check "make dns WITH_NTFY=0 leaves it out" eval '! grep -q "^ntfy" <<<"$(mk dns DOMAIN=$D IP=$IP WITH_NTFY=0)"'

# make check: DNS and the ports answer nothing, ntfy's address as $tmp/ntfy says
printf '#!/bin/sh\nexit 2\n' > "$tmp/dead"
cat > "$tmp/fetch" <<EOS
#!/bin/sh
case \$(cat "$tmp/ntfy") in
    none) ;;
    *) case \$1\$2 in
        ntfy.$D/v1/health) printf 'HTTP/1.1 200 OK\r\n\r\n{"healthy":true,"role":"active"}\n' ;;
        *) [ "\$(cat "$tmp/ntfy")" = open ] && printf 'HTTP/1.1 200 OK\r\n\r\n' || printf 'HTTP/1.1 403 Forbidden\r\n\r\n{"code":40301}\n' ;;
    esac ;;
esac
EOS
chmod +x "$tmp/dead" "$tmp/fetch"
chk() { echo "$1" > "$tmp/ntfy"; env DNSQ="$tmp/dead" PROBE="$tmp/dead" FETCH="$tmp/fetch" DOMAIN=$D IP=$IP ENGINE= "$t/scripts/dns.sh" check 2>&1 || :; }
check "make check: ntfy answers, and is closed" eval 'out=$(chk closed); [ "$(grep -c "^ok     https://ntfy.$D/" <<<"$out")" = 2 ]'
check "  nothing answers: WRONG, with the proxy's address" grep -q "^WRONG  https://ntfy.$D/ .*127.0.0.1:6447" <<<"$(chk none)"
check "  one that lets everybody read: WRONG" grep -q "^WRONG  https://ntfy.$D/ (access)" <<<"$(chk open)"

cp "$e" "$tmp/e"
no() {      # no PATTERN SETTING...: refused with PATTERN, nothing written
    local p=$1 rc=0; shift
    out=$(mk env DOMAIN=$D IP=$IP "$@") || rc=$?
    check "refused: $*" eval '[ $rc != 0 ] && grep -q "$p" <<<"$out" && cmp -s "$e" "$tmp/e"'
}
no 'NTFY is yes or no' NTFY=perhaps
no 'ENABLE_NTFY_ACCOUNTS is yes or no' ENABLE_NTFY_ACCOUNTS=perhaps
no 'NTFY_PORT is a port' NTFY_PORT=http
no "is the uploads' port" NTFY_PORT=5445
no "is the web client's port" NTFY_PORT=5446 WITH_WEB=1

mk env DOMAIN=$D IP=$IP NTFY_IMAGE=registry.example.org/ntfy:mine >/dev/null
check "NTFY_IMAGE: another image, kept" eval 'mk env DOMAIN=$D IP=$IP >/dev/null; line "$e" NTFY_IMAGE=registry.example.org/ntfy:mine'
check "  make show names it, and the one this tree would take" \
    eval 'out=$(mk show DOMAIN=$D); grep -q "images .*registry.example.org/ntfy:mine" <<<"$out" && grep -qF "NTFY_IMAGE=$image" <<<"$out"'

C=c.example.org
mk env DOMAIN=$C IP=$IP ENABLE_CLUSTER=1 CLUSTER_NODE=10.0.0.1 UPLOAD_DIR="$tmp/uploads" WITH_NTFY=1 >/dev/null
check "ENABLE_CLUSTER=1: on the first host" eval 'grep -q "^COMPOSE_FILE=.*compose/ntfy.yaml" "$t/state/$C/compose.env" && config $C >/dev/null'
out=$(mk env DOMAIN=$C IP=$IP CLUSTER_NODE=10.0.0.2 CLUSTER_SEED=10.0.0.1 SQL_HOST=10.0.0.1)
check "  and on no other: there it is known, and not run" \
    eval '! grep -q "^COMPOSE_FILE=.*ntfy" "$t/state/$C/compose.env" && grep -q "^PARTS_ELSEWHERE=.*ntfy" "$t/state/$C/compose.env" && grep -q "runs on another host" <<<"$out"'

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
