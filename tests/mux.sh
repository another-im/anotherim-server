#!/usr/bin/env bash
# The group rooms' deployment: make env WITH_MUX=yes, make dns, make certs-selfsigned
# and compose config with compose/mux.yaml, for the test domain muxrig.test,
# dry (nothing runs but python3 in a container, for reading compose's
# JSON); then, when the component's image is there (MUX_IMAGE), the overlay
# up for real: the component connects, its certificate synced, the box's
# voice server started, and down again.
#
#   tests/mux.sh       `make test-mux`
#
# Checked: the component's env (conference.<domain>, the server's domain, its own
# listener's port and its own secret, the one secrets.env's hosts map for
# conference.<domain> holds, not the other components'), 0600 in a 0700
# directory, rewritten and the secret kept by a second make env;
# compose.env's file list, image and public address; WITH_MUX=no
# dropping it all; make dns's A, AAAA and servers' SRV for conference and the
# A for sfu, also with WITH_MUX=yes given to it, and no sfu without; the
# self-signed certificate naming conference.<domain>; compose config valid with the file, the component in
# a network of its own with its env, the box's command (the public
# address, TURN off, LiveKit's TURN on 3479, the certificate pair), the
# volumes, the voice ports published on it and no other, the mux-tls
# sidecar with the certificates (and the database volume with TLS_CERTS=acme);
# the voice signalling published as 127.0.0.1:7880 to the component's own
# -voice-bind 0.0.0.0:7880, no relay service; with the component's image
# (MUX_IMAGE), its box's LiveKit in a container of its own answering a
# port published to the host's loopback with -voice-bind, and not without.
# With WITH_TELEGRAM=1 beside it: the gateway's calls on 50300-50399 by
# default and no UDP port published twice, a range overlapping the voice's
# (given, or the old default kept from the gateway's env) or the TURN
# relay's refused, and TACKYGRAM_TEST_DC=1 and other lines added by hand
# to tackygram/env kept by the next make env (TELEGRAM_TEST_DC= drops it).
# Live: the component logs connected as conference.<domain>, mux-tls copied the
# certificate, the box started livekit-server. Exit status 0 when every
# check holds.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
IMAGE=${IMAGE:-localhost/anotherim-server:ejabberd}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
MUX_IMAGE=${MUX_IMAGE:-localhost/mux-standin:test}
DOMAIN=muxrig.test
IP=192.0.2.52
IP6=2001:db8::52
state=$root/state/$DOMAIN
project anotherim-muxrig-test

cleanup() {
    if [ -f "$state/compose.env" ] && [ "${up:-0}" = 1 ]; then
        (cd "$root" && $COMPOSE --env-file "$state/compose.env" down -v >/dev/null 2>&1) || true
    fi
    [ "${KEEP:-0}" = 1 ] && echo "kept: $state" || rm -rf "$state"
}
on_exit cleanup nohup

line() {    # line FILE LINE: FILE holds LINE
    grep -qxF "$2" "$1"
}
menv() {    # menv SETTING...: make env for the test domain
    make -C "$root" --no-print-directory -s env DOMAIN=$DOMAIN IP=$IP ENGINE="$ENGINE" \
        IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" MUX_IMAGE="$MUX_IMAGE" "$@" 2>&1
}
mdns() {    # mdns SETTING...: make dns for the test domain, the zone's path
    make -C "$root" --no-print-directory -s dns DOMAIN=$DOMAIN IP=$IP IP6=$IP6 "$@" >/dev/null
    echo "$state/dns.zone"
}

rm -rf "$state"
out=$(menv WITH_MUX=yes)
echo "$out" | sed 's/^/      /'
env=$state/mux/env
secret=$(sed -n 's/^EJABBERD_MACRO_COMPONENT_SECRET=//p' "$state/secrets.env")
check "make env WITH_MUX=yes writes the component's env: conference.<domain>" line "$env" "MUX_DOMAIN=conference.$DOMAIN"
check "the server's domain" line "$env" "MUX_SERVER=$DOMAIN"
mux_secret=$(sed -n 's/^EJABBERD_MACRO_MUX_COMPONENT={conference\.'"$DOMAIN"': {password: \([A-Za-z0-9]*\)}}$/\1/p' "$state/secrets.env")
check "secrets.env holds the group rooms' listener: conference.<domain> and a secret" [ -n "$mux_secret" ]
check "the component's secret is that one, not the others'" \
    eval '[ "$mux_secret" != "$secret" ] && line "$env" "COMPONENT_SECRET=$mux_secret"'
check "the port is its own listener's" line "$env" "MUX_PORT=5348"
check "the env is 0600, its directory 0700" \
    [ "$(stat -c %a "$env") $(stat -c %a "$state/mux")" = "600 700" ]
check "compose.env names compose/mux.yaml, the image and the public address" \
    eval 'line "$state/compose.env" COMPOSE_FILE=compose.yaml:compose/ejabberd.yaml:compose/postgres.yaml:compose/mux.yaml &&
          line "$state/compose.env" "MUX_IMAGE=$MUX_IMAGE" && line "$state/compose.env" "MUX_PUBLIC_IP=$IP"'
check "make env says so" grep -q "^make env: group rooms (MUX): conference.$DOMAIN" <<<"$out"
menv TLS_CERTS=acme >/dev/null
check "a second make env keeps the secret" line "$env" "COMPONENT_SECRET=$mux_secret"
check "with TLS_CERTS=acme the files come after acme's, the certificate overlay last" \
    line "$state/compose.env" COMPOSE_FILE=compose.yaml:compose/ejabberd.yaml:compose/postgres.yaml:compose/acme.yaml:compose/mux.yaml:compose/mux-acme.yaml
# a make env given only the domain and address keeps TLS_CERTS and the parts
menv >/dev/null
check "and a make env given neither WITH_MUX nor TLS_CERTS keeps both" \
    line "$state/compose.env" COMPOSE_FILE=compose.yaml:compose/ejabberd.yaml:compose/postgres.yaml:compose/acme.yaml:compose/mux.yaml:compose/mux-acme.yaml
menv TLS_CERTS=files >/dev/null

zone=$(mdns)
sed 's/^/      /' "$zone"
check "make dns: conference's A and AAAA, its servers' SRV to the domain on 5269, and no mux" \
    eval 'grep -qE "^conference +IN A +$IP\$" "$zone" && grep -qE "^conference +IN AAAA +$IP6\$" "$zone" &&
          grep -qE "^_xmpp-server\._tcp\.conference +IN SRV +0 5 5269 $DOMAIN\.\$" "$zone" && ! grep -q "^mux " "$zone"'
check "and sfu's A and AAAA, for the voice signalling's TLS proxy" \
    eval 'grep -qE "^sfu +IN A +$IP\$" "$zone" && grep -qE "^sfu +IN AAAA +$IP6\$" "$zone"'

config() {  # compose config of the deployment as make env wrote it, as JSON
    (cd "$root" && $COMPOSE --env-file "$state/compose.env" config --format json 2>/dev/null)
}
python() {  # python ARGS...: python3 in a container, stdin passed
    "$ENGINE" run --rm -i --network none "$PYTHON_IMAGE" python3 "$@"
}
ports() {   # ports [SERVICE]: the published ports, one "published:target/protocol" a line
    python -c 'import json,sys
for n, s in json.load(sys.stdin)["services"].items():
    for p in s.get("ports", []) if sys.argv[1:] in ([], [n]) else []:
        print("%s:%s:%s/%s" % (p.get("host_ip", ""), p.get("published"), p["target"], p.get("protocol", "tcp")))' "$@"
}
menv >/dev/null
check "compose config is valid with compose/mux.yaml" config >/dev/null
cfg=$(config || true)
got=$(ports ejabberd <<<"$cfg" | sort)
base=$( (cd "$root" && COMPOSE_FILE=compose.yaml:compose/ejabberd.yaml $COMPOSE --env-file "$state/compose.env" config --format json 2>/dev/null) |
    ports ejabberd | sort)
voice=$( { for p in $(seq 50000 50200); do echo ":$p:$p/udp"; done; echo ":7881:7881/tcp"; echo ":3479:3479/udp"; echo ":5349:5349/tcp"; echo "127.0.0.1:7880:7880/tcp"; } | sort)
check "ejabberd publishes its own ports, the component the voice's, and no other" \
    eval '[ -n "$base" ] && [ "$got" = "$base" ] && [ "$(ports mux <<<"$cfg" | sort)" = "$voice" ] && [ "$(ports <<<"$cfg" | wc -l)" = "$(printf "%s\n" "$base" "$voice" | wc -l)" ]'
check "the component: its image, a network of its own, its env, the box's command (the guests' names too), the volumes, restarted" \
    python -c 'import json,sys
c=json.load(sys.stdin); m=c["services"]["mux"]
v={x["target"]: x for x in m["volumes"]}
assert m["image"] == sys.argv[1], m["image"]
assert "network_mode" not in m, m["network_mode"]
e=m["environment"]
assert e["MUX_HOST"] == "ejabberd"
assert e["MUX_DOMAIN"] == "conference." + sys.argv[2]
assert e["MUX_SERVER"] == sys.argv[2]
assert e["COMPONENT_SECRET"] == sys.argv[3]
assert e["MUX_PORT"] == "5348"
cmd=m["command"]
assert cmd[:2] == ["-data", "/var/lib/mux"], cmd
for k, val in (("-public-ip", sys.argv[4]), ("-voice-bind", "0.0.0.0:7880"), ("-turn", "off"), ("-voice-turn-udp", "3479"), ("-voice-turn-tls", "5349"),
               ("-turn-host", sys.argv[2]), ("-tls-cert", "/run/tls/cert.pem"), ("-tls-key", "/run/tls/key.pem")):
    assert cmd[cmd.index(k) + 1] == val, (k, cmd)
# the guests as ejabberd.yml names them ($ as compose renders it, or kept escaped)
assert cmd[cmd.index("-anonymous-users") + 1].replace("$$", "$") == "^[0-9]{16,}$", cmd
assert v["/var/lib/mux"]["type"] == "volume" and "mux" in c["volumes"]
assert v["/run/tls"]["type"] == "volume" and v["/run/tls"].get("read_only") and "mux-tls" in c["volumes"]
assert m["restart"] == "unless-stopped"
t=c["services"]["mux-tls"]
tv={x["target"]: x for x in t["volumes"]}
assert t["network_mode"] == "none" and t["entrypoint"] == ["/bin/sh", "/tls-sync.sh"]
assert tv["/certs"]["type"] == "bind" and tv["/tls"]["type"] == "volume" and "/database" not in tv
assert t["environment"]["DOMAIN"] == sys.argv[2]' \
    "$MUX_IMAGE" "$DOMAIN" "$mux_secret" "$IP" <<<"$cfg"
check "no relay service for the voice signalling (the component binds it)" \
    python -c 'import json,sys
s=json.load(sys.stdin)["services"]
assert "mux-sfu" not in s and set(s) >= {"ejabberd", "mux", "mux-tls"}, sorted(s)' <<<"$cfg"
# The component's own bind, with its image: the box's LiveKit in a
# container of its own (no server to connect to: the box starts first),
# 7880 published to a free port of the host's loopback. With -voice-bind
# 0.0.0.0:7880 the published port reaches the signalling; without it
# LiveKit has the container's loopback alone, which the port never
# reaches (interop #57, before the option).
if "$ENGINE" image inspect "$MUX_IMAGE" >/dev/null 2>&1; then
    sfu=anotherim-test-muxbind-$$
    lk() {  # lk NAME ARGS...: the image's box, voice alone, 7880 published
        local name=$1; shift
        "$ENGINE" rm -fv "$name" >/dev/null 2>&1 || true
        "$ENGINE" run -d --log-driver "$RIG_LOG" --name "$name" -p 127.0.0.1::7880 -e COMPONENT_SECRET=rig-secret-$$ \
            -e MUX_DOMAIN=conference.$DOMAIN "$MUX_IMAGE" -data /var/lib/mux -port 9 -public-ip "$IP" \
            -voice builtin -turn off -voice-turn-udp 0 "$@" >/dev/null
        "$ENGINE" port "$name" 7880/tcp | head -1
    }
    bound=$(lk "$sfu" -voice-bind 0.0.0.0:7880)
    plain=$(lk "$sfu-lo")
    for _ in $(seq 40); do
        curl -fs -m 2 "http://$bound/" >/dev/null && break
        sleep 0.5
    done
    check "live: with -voice-bind 0.0.0.0:7880 the published port reaches the box's LiveKit" \
        eval 'curl -fs -m 5 "http://$bound/" >/dev/null'
    check "live: the box says where it listens" \
        eval '"$ENGINE" logs "$sfu" 2>&1 | grep "signalling 0.0.0.0:7880" >/dev/null'
    for _ in $(seq 20); do "$ENGINE" logs "$sfu-lo" 2>&1 | grep "signalling 127.0.0.1:7880" >/dev/null && break; sleep 0.5; done
    check "live: without it (LiveKit on the container's loopback) the published port reaches nothing" \
        eval '! curl -fs -m 5 "http://$plain/" >/dev/null'
    "$ENGINE" rm -fv -t 1 "$sfu" "$sfu-lo" >/dev/null 2>&1 || true
else
    echo "skip  live: the component's bind, no image $MUX_IMAGE"
fi
menv TLS_CERTS=acme >/dev/null
check "with TLS_CERTS=acme mux-tls reads the database volume too" \
    python -c 'import json,sys
t=json.load(sys.stdin)["services"]["mux-tls"]
tv={x["target"]: x for x in t["volumes"]}
assert tv["/database"]["type"] == "volume" and tv["/database"].get("read_only")' <<<"$(config || true)"

# With the Telegram gateway beside the rooms: its calls' default range
# clear of the voice's, an overlapping one refused, and the lines added by
# hand to its env (TACKYGRAM_TEST_DC=1 and any other) kept. The key made
# beforehand, so make env hands nothing to the container's user.
mkdir -p "$state/tackygram" && touch "$state/tackygram/key"
tg=$state/tackygram/env
out=$(menv WITH_TELEGRAM=1 TACKYGRAM_IMAGE=unused)
check "make env WITH_TELEGRAM=1 beside it: the gateway's calls on 50300-50399 by default" \
    eval 'line "$tg" TACKYGRAM_CALL_PORTS=50300-50399 && line "$state/compose.env" TELEGRAM_CALL_PORTS=50300-50399'
check "compose config then publishes no UDP port twice" \
    eval 'u=$(config | ports | grep /udp | cut -d: -f2); [ -n "$u" ] && [ -z "$(sort <<<"$u" | uniq -d)" ] && grep -qx 50300 <<<"$u"'
tgsecret=$(sed -n "s/^EJABBERD_MACRO_TELEGRAM_COMPONENT={telegram\.$DOMAIN: {password: \([A-Za-z0-9]*\)}}\$/\1/p" "$state/secrets.env")
check "the gateway on its own component listener (5350) with its own secret" \
    eval '[ -n "$tgsecret" ] && line "$tg" "COMPONENT_SECRET=$tgsecret" && python -c "import json,sys
assert json.load(sys.stdin)[\"services\"][\"tackygram\"][\"command\"][-2:] == [\"-port\", \"5350\"]" <<<"$(config)"'
out=$(menv WITH_TELEGRAM=1 TACKYGRAM_IMAGE=unused TELEGRAM_CALL_PORTS=50100-50199 || true)
check "a range inside the voice's is refused" grep -q "TELEGRAM_CALL_PORTS=50100-50199 overlaps the group rooms' voice" <<<"$out"
sed -i 's/^TACKYGRAM_CALL_PORTS=.*/TACKYGRAM_CALL_PORTS=50000-50099/' "$tg"
out=$(menv WITH_TELEGRAM=1 TACKYGRAM_IMAGE=unused || true)
check "and so is the old default, kept from the gateway's env" \
    eval 'grep -q "TELEGRAM_CALL_PORTS=50000-50099 overlaps the group rooms" <<<"$out" && line "$tg" TACKYGRAM_CALL_PORTS=50000-50099'
check "and one over the TURN relay" \
    grep -q "overlaps ejabberd's TURN relay" <<<"$(menv WITH_TELEGRAM=1 TACKYGRAM_IMAGE=unused TELEGRAM_CALL_PORTS=49100-49160 || true)"
check "and a range upside down" \
    grep -q "TELEGRAM_CALL_PORTS is a range" <<<"$(menv WITH_TELEGRAM=1 TACKYGRAM_IMAGE=unused TELEGRAM_CALL_PORTS=50399-50300 || true)"
menv WITH_MUX=no CONVERTED=1 WITH_TELEGRAM=1 TACKYGRAM_IMAGE=unused >/dev/null
check "without MUX the old default stands" line "$tg" TACKYGRAM_CALL_PORTS=50000-50099
printf '%s\n' 'TACKYGRAM_TEST_DC=1' 'TACKYGRAM_LOG=debug' '# a note' "TACKYGRAM_EXTRA=a b='c'" >> "$tg"
out=$(menv WITH_MUX=yes CONVERTED=1 WITH_TELEGRAM=1 TACKYGRAM_IMAGE=unused TELEGRAM_CALL_PORTS=50300-50399)
check "a later make env keeps TACKYGRAM_TEST_DC=1 added by hand, once" \
    eval '[ "$(grep -c "^TACKYGRAM_TEST_DC=" "$tg")" = 1 ] && line "$tg" TACKYGRAM_TEST_DC=1'
kept() { line "$tg" TACKYGRAM_LOG=debug && line "$tg" "TACKYGRAM_EXTRA=a b='c'" &&
    [ "$(grep -c "^TACKYGRAM_" "$tg")" = 12 ] && [ "$(grep -c "^COMPONENT_SECRET=" "$tg")" = 1 ]; }
check "and the other KEY=value lines as they were, once each" kept
check "its own lines rewritten (the new range), the env still 0600" \
    eval 'line "$tg" TACKYGRAM_CALL_PORTS=50300-50399 && [ "$(stat -c %a "$tg")" = 600 ]'
check "make env says the gateway is on Telegram's test servers" grep -q "telegram.$DOMAIN on Telegram's test servers" <<<"$out"
menv WITH_TELEGRAM=1 TACKYGRAM_IMAGE=unused ENABLE_TELEGRAM_TEST= >/dev/null
check "ENABLE_TELEGRAM_TEST= at make env drops it, the other lines kept" \
    eval '! grep -q "^TACKYGRAM_TEST_DC=" "$tg" && line "$tg" TACKYGRAM_LOG=debug'
check "ENABLE_TELEGRAM_TEST=yes is refused" \
    grep -q "ENABLE_TELEGRAM_TEST is yes or no" <<<"$(menv WITH_TELEGRAM=1 TACKYGRAM_IMAGE=unused ENABLE_TELEGRAM_TEST=perhaps || true)"

menv WITH_TELEGRAM=0 TLS_CERTS=files >/dev/null
check "make env without WITH_MUX keeps it, WITH_TELEGRAM=0 drops the gateway" \
    eval 'grep -q "compose/mux.yaml" "$state/compose.env" && ! grep -q "compose/tackygram\|^TACKYGRAM_" "$state/compose.env"'
menv WITH_MUX=no CONVERTED=1 >/dev/null
check "make env WITH_MUX=no: no file, no image, no address" \
    eval '! grep -q "compose/mux.yaml\|^MUX_IMAGE=\|^MUX_PUBLIC_IP=" "$state/compose.env"'
check "WITH_MAIL=perhaps is refused" grep -q "WITH_MAIL is yes or no" <<<"$(menv WITH_MAIL=perhaps || true)"
zone=$(mdns)
check "make dns then lists no sfu" eval '! grep -q "^sfu " "$zone"'
zone=$(mdns WITH_MUX=yes)
check "make dns WITH_MUX=yes lists it all the same" grep -qE "^sfu +IN A +$IP\$" "$zone"
check "and the old MUX=1 is understood there too" grep -q "MUX is WITH_MUX now" <<<"$(make -C "$root" --no-print-directory -s dns DOMAIN=$DOMAIN IP=$IP MUX=1 2>&1 || true)"

make -C "$root" --no-print-directory -s certs-selfsigned DOMAIN=$DOMAIN >/dev/null
check "make certs-selfsigned names conference.<domain>" \
    eval 'openssl x509 -in "$state/certs/server.pem" -noout -checkhost "conference.$DOMAIN" | grep "does match" >/dev/null'
check "it is no CA itself, state/<domain>/ca.pem vouches for it, and that CA's key is not kept" \
    eval 'openssl verify -x509_strict -purpose sslserver -verify_hostname "$DOMAIN" -CAfile "$state/ca.pem" "$state/certs/server.pem" >/dev/null 2>&1 &&
          openssl x509 -in "$state/certs/server.pem" -noout -text | grep "CA:FALSE" >/dev/null && [ "$(cat "$state"/certs/* "$state"/ca* | grep -c "BEGIN.*PRIVATE KEY")" = 1 ]'
check "and state/<domain> is 0700, the key no other host user's" [ "$(stat -c %a "$state")" = 700 ]

# Live, with the component's image: the overlay up, the component
# connected, its certificate synced, the box's voice server started.
if "$ENGINE" image inspect "$MUX_IMAGE" >/dev/null 2>&1; then
    project_free
    menv WITH_MUX=yes CONVERTED=1 >/dev/null
    up=1
    upout=$(cd "$root" && $COMPOSE --env-file "$state/compose.env" up -d 2>&1) || echo "$upout" | tail -8 | sed 's/^/      up: /'
    logs() { (cd "$root" && $COMPOSE --env-file "$state/compose.env" logs --no-log-prefix "$1" 2>/dev/null); }
    for _ in $(seq 90); do
        logs mux | grep "connected as conference.$DOMAIN" >/dev/null && break
        sleep 1
    done
    logs mux | tail -8 | sed 's/^/      mux: /'
    check "live: the component connects as conference.$DOMAIN" eval 'logs mux | grep "connected as conference.$DOMAIN" >/dev/null'
    check "live: mux-tls copied the server's certificate for it" eval 'logs mux-tls | grep "tls-sync: the gateway.s certificate from" >/dev/null'
    check "live: the box started its voice server (LiveKit)" eval 'logs mux | grep -i "livekit" >/dev/null'
    # The signalling where the host's TLS proxy looks for it: the host's
    # loopback 7880, published into ejabberd's namespace, where -voice-bind
    # has LiveKit listen (interop #57; mux 0.1 needed the mux-sfu relay).
    for _ in $(seq 30); do curl -fs -m 2 http://127.0.0.1:7880/ >/dev/null && break; sleep 1; done
    check "live: the host's 127.0.0.1:7880 reaches the box's LiveKit (-voice-bind, no relay)" \
        eval 'curl -fs -m 5 http://127.0.0.1:7880/ >/dev/null'
    # (The first starts may say "cannot read /run/tls/cert.pem": mux-tls
    # copies the certificate after the component starts, which restarts
    # until it is there; the connect check above is the outcome.)
    check "live: no usage error from the box's options" eval '! logs mux | grep -i "usage" >/dev/null'
    (cd "$root" && $COMPOSE --env-file "$state/compose.env" down -v >/dev/null 2>&1) || true
    up=0
else
    echo "skip  live: no image $MUX_IMAGE (make test-mux MUX_IMAGE=... runs the overlay)"
fi

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
