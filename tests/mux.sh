#!/usr/bin/env bash
# The group rooms' deployment: make env MUX=1, make dns, make certs-selfsigned
# and compose config with compose.mux.yaml, for the test domain muxrig.test,
# dry (nothing runs but python3 in a container, for reading compose's
# JSON); then, when the component's image is there (MUX_IMAGE), the overlay
# up for real: the component connects, its certificate synced, the box's
# voice server started, and down again.
#
#   tests/mux.sh       `make test-mux`
#
# rename-mux:keep-begin
# Checked: the component's env (mux.<domain>, the server's domain, its own
# listener's port and its own secret, the one secrets.env's hosts map for
# mux.<domain> holds, not the other components'; the same under the old
# MUC2_* names, for the muc2 images, one release), 0600 in a 0700
# directory, rewritten and the secret kept by a second make env;
# compose.env's file list, image and public address; make env MUC2=1 read as
# MUX=1 with a warning, and a secrets.env from before the rename migrated
# (MUC2_COMPONENT -> MUX_COMPONENT, the secret kept); make env without
# MUX, or with MUX=0, dropping it all, and MUX=2 refused; make dns's A,
# AAAA and servers' SRV for mux and the A for sfu with MUX=1 given and when
# compose.env has it, and none without; the self-signed certificate naming
# mux.<domain>; compose config valid with the file, the component in
# ejabberd's network namespace with its env, the box's command (the public
# address, TURN off, LiveKit's TURN on 3479, the certificate pair), the
# volumes, the voice ports published on ejabberd and no other, the mux-tls
# sidecar with the certificates (and the database volume with CERTS=acme);
# the voice signalling published as 127.0.0.1:7880 to the component's own
# -voice-bind 0.0.0.0:7880, no relay service; with the component's image
# (MUX_IMAGE), its box's LiveKit in a container of its own answering a
# port published to the host's loopback with -voice-bind, and not without.
# With TACKYGRAM=1 beside it: the gateway's calls on 50300-50399 by
# default and no UDP port published twice, a range overlapping the voice's
# (given, or the old default kept from the gateway's env) or the TURN
# relay's refused, and TACKYGRAM_TEST_DC=1 and other lines added by hand
# to tackygram/env kept by the next make env (TACKYGRAM_TEST_DC= drops it).
# Live: the component logs connected as mux.<domain>, mux-tls copied the
# certificate, the box started livekit-server. Exit status 0 when every
# check holds.
# rename-mux:keep-end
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
out=$(menv MUX=1)
echo "$out" | sed 's/^/      /'
env=$state/mux/env
secret=$(sed -n 's/^EJABBERD_MACRO_COMPONENT_SECRET=//p' "$state/secrets.env")
check "make env MUX=1 writes the component's env: mux.<domain>" line "$env" "MUX_DOMAIN=mux.$DOMAIN"
check "the server's domain" line "$env" "MUX_SERVER=$DOMAIN"
mux_secret=$(sed -n 's/^EJABBERD_MACRO_MUX_COMPONENT={mux\.'"$DOMAIN"': {password: \([A-Za-z0-9]*\)}}$/\1/p' "$state/secrets.env")
check "secrets.env holds the group rooms' listener: mux.<domain> and a secret" [ -n "$mux_secret" ]
check "the component's secret is that one, not the others'" \
    eval '[ "$mux_secret" != "$secret" ] && line "$env" "COMPONENT_SECRET=$mux_secret"'
check "the port is its own listener's" line "$env" "MUX_PORT=5348"
# rename-mux:keep-begin
check "the same under the old names, for the muc2 images (one release)" \
    eval 'line "$env" "MUC2_DOMAIN=mux.$DOMAIN" && line "$env" "MUC2_SERVER=$DOMAIN" && line "$env" "MUC2_PORT=5348"'
# rename-mux:keep-end
check "the env is 0600, its directory 0700" \
    [ "$(stat -c %a "$env") $(stat -c %a "$state/mux")" = "600 700" ]
check "compose.env names compose.mux.yaml, the image and the public address" \
    eval 'line "$state/compose.env" COMPOSE_FILE=compose.yaml:compose.mux.yaml &&
          line "$state/compose.env" "MUX_IMAGE=$MUX_IMAGE" && line "$state/compose.env" "MUX_PUBLIC_IP=$IP"'
check "make env says so" grep -q "^make env: group rooms (MUX): mux.$DOMAIN" <<<"$out"
menv MUX=1 CERTS=acme >/dev/null
check "a second make env keeps the secret" line "$env" "COMPONENT_SECRET=$mux_secret"
check "with CERTS=acme the files come after acme's, the certificate overlay last" \
    line "$state/compose.env" COMPOSE_FILE=compose.yaml:compose.acme.yaml:compose.mux.yaml:compose.mux-acme.yaml

# rename-mux:keep-begin
# the old name, one release: MUC2=1 is MUX=1 with a warning, and a
# secrets.env from before the rename is migrated, the secret kept
out=$(menv MUC2=1)
check "make env MUC2=1 is read as MUX=1, with a warning" \
    eval 'grep -q "^make env: MUC2=1 is read as MUX=1 for this release only" <<<"$out" && line "$state/compose.env" "MUX_IMAGE=$MUX_IMAGE"'
sed -i 's/^EJABBERD_MACRO_MUX_COMPONENT={mux\./EJABBERD_MACRO_MUC2_COMPONENT={muc2./' "$state/secrets.env"
out=$(menv MUX=1)
check "a secrets.env from before the rename: MUC2_COMPONENT becomes MUX_COMPONENT, the secret kept" \
    eval 'grep -q "MUC2_COMPONENT is MUX_COMPONENT now" <<<"$out" && ! grep -q MUC2_COMPONENT "$state/secrets.env" &&
          line "$state/secrets.env" "EJABBERD_MACRO_MUX_COMPONENT={mux.$DOMAIN: {password: $mux_secret}}" && line "$env" "COMPONENT_SECRET=$mux_secret"'
# rename-mux:keep-end

zone=$(mdns)
sed 's/^/      /' "$zone"
check "make dns (compose.env has MUX): mux's A and AAAA" \
    eval 'grep -qE "^mux +IN A +$IP\$" "$zone" && grep -qE "^mux +IN AAAA +$IP6\$" "$zone"'
check "and its servers' SRV to the domain on 5269" \
    grep -qE "^_xmpp-server\._tcp\.mux +IN SRV +0 5 5269 $DOMAIN\.\$" "$zone"
check "and sfu's A and AAAA, for the voice signalling's TLS proxy" \
    eval 'grep -qE "^sfu +IN A +$IP\$" "$zone" && grep -qE "^sfu +IN AAAA +$IP6\$" "$zone"'

config() {  # compose config of the deployment as make env wrote it, as JSON
    (cd "$root" && $COMPOSE --env-file "$state/compose.env" config --format json 2>/dev/null)
}
python() {  # python ARGS...: python3 in a container, stdin passed
    "$ENGINE" run --rm -i --network none "$PYTHON_IMAGE" python3 "$@"
}
ports() {   # ejabberd's published ports, one "published:target/protocol" a line
    python -c 'import json,sys
for p in json.load(sys.stdin)["services"]["ejabberd"]["ports"]:
    print("%s:%s:%s/%s" % (p.get("host_ip", ""), p.get("published"), p["target"], p.get("protocol", "tcp")))'
}
menv MUX=1 >/dev/null
check "compose config is valid with compose.mux.yaml" config >/dev/null
cfg=$(config || true)
got=$(ports <<<"$cfg" | sort)
base=$( (cd "$root" && COMPOSE_FILE=compose.yaml $COMPOSE --env-file "$state/compose.env" config --format json 2>/dev/null) |
    ports | sort)
voice=$( { for p in $(seq 50000 50200); do echo ":$p:$p/udp"; done; echo ":7881:7881/tcp"; echo ":3479:3479/udp"; echo ":5349:5349/tcp"; echo "127.0.0.1:7880:7880/tcp"; } | sort)
check "ejabberd publishes its own ports and the voice ports, no other" \
    eval '[ -n "$base" ] && [ "$(comm -13 <(echo "$base") <(echo "$got"))" = "$voice" ] && [ -z "$(comm -23 <(echo "$base") <(echo "$got"))" ]'
check "the component: its image, ejabberd's network, its env (both names), the box's command (the guests' names too), the volumes, restarted" \
    python -c 'import json,sys
c=json.load(sys.stdin); m=c["services"]["mux"]
v={x["target"]: x for x in m["volumes"]}
assert m["image"] == sys.argv[1], m["image"]
assert m["network_mode"] == "service:ejabberd", m["network_mode"]
e=m["environment"]
# rename-mux:keep-begin
assert e["MUX_DOMAIN"] == "mux." + sys.argv[2] and e["MUC2_DOMAIN"] == e["MUX_DOMAIN"]
assert e["MUX_SERVER"] == sys.argv[2] and e["MUC2_SERVER"] == sys.argv[2]
assert e["COMPONENT_SECRET"] == sys.argv[3]
assert e["MUX_PORT"] == "5348" and e["MUC2_PORT"] == "5348"
# rename-mux:keep-end
cmd=m["command"]
assert cmd[:2] == ["-data", "/var/lib/mux"], cmd
for k, val in (("-public-ip", sys.argv[4]), ("-voice-bind", "0.0.0.0:7880"), ("-turn", "off"), ("-voice-turn-udp", "3479"), ("-voice-turn-tls", "5349"),
               ("-turn-host", sys.argv[2]), ("-tls-cert", "/run/tls/cert.pem"), ("-tls-key", "/run/tls/key.pem")):
    assert cmd[cmd.index(k) + 1] == val, (k, cmd)
# the guests as ejabberd.yml names them ($ as compose renders it, or kept escaped)
assert cmd[cmd.index("-anonymous-users") + 1].replace("$$", "$") == "^guest-[0-9a-f]+$|^[0-9]{16,}$", cmd
assert v["/var/lib/mux"]["type"] == "volume" and "mux" in c["volumes"]
assert v["/run/tls"]["type"] == "volume" and v["/run/tls"].get("read_only") and "mux-tls" in c["volumes"]
assert m["restart"] == "unless-stopped"
assert "ports" not in m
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
        "$ENGINE" rm -f "$name" >/dev/null 2>&1 || true
        "$ENGINE" run -d --name "$name" -p 127.0.0.1::7880 -e COMPONENT_SECRET=rig-secret-$$ \
            -e MUX_DOMAIN=mux.$DOMAIN "$MUX_IMAGE" -data /var/lib/mux -port 9 -public-ip "$IP" \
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
    "$ENGINE" rm -f -t 1 "$sfu" "$sfu-lo" >/dev/null 2>&1 || true
else
    echo "skip  live: the component's bind, no image $MUX_IMAGE"
fi
menv MUX=1 CERTS=acme >/dev/null
check "with CERTS=acme mux-tls reads the database volume too" \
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
out=$(menv MUX=1 TACKYGRAM=1 TACKYGRAM_IMAGE=unused)
check "make env MUX=1 TACKYGRAM=1: the gateway's calls on 50300-50399 by default" \
    eval 'line "$tg" TACKYGRAM_CALL_PORTS=50300-50399 && line "$state/compose.env" TACKYGRAM_CALL_PORTS=50300-50399'
check "compose config then publishes no UDP port twice" \
    eval 'u=$(config | ports | grep /udp | cut -d: -f2); [ -n "$u" ] && [ -z "$(sort <<<"$u" | uniq -d)" ] && grep -qx 50300 <<<"$u"'
out=$(menv MUX=1 TACKYGRAM=1 TACKYGRAM_IMAGE=unused TACKYGRAM_CALL_PORTS=50100-50199 || true)
check "a range inside the voice's is refused" grep -q "TACKYGRAM_CALL_PORTS=50100-50199 overlaps the group rooms' voice" <<<"$out"
sed -i 's/^TACKYGRAM_CALL_PORTS=.*/TACKYGRAM_CALL_PORTS=50000-50099/' "$tg"
out=$(menv MUX=1 TACKYGRAM=1 TACKYGRAM_IMAGE=unused || true)
check "and so is the old default, kept from the gateway's env" \
    eval 'grep -q "TACKYGRAM_CALL_PORTS=50000-50099 overlaps the group rooms" <<<"$out" && line "$tg" TACKYGRAM_CALL_PORTS=50000-50099'
check "and one over the TURN relay, without MUX too" \
    grep -q "overlaps ejabberd's TURN relay" <<<"$(menv TACKYGRAM=1 TACKYGRAM_IMAGE=unused TACKYGRAM_CALL_PORTS=49100-49160 || true)"
check "and a range upside down" \
    grep -q "TACKYGRAM_CALL_PORTS is a range" <<<"$(menv TACKYGRAM=1 TACKYGRAM_IMAGE=unused TACKYGRAM_CALL_PORTS=50399-50300 || true)"
menv TACKYGRAM=1 TACKYGRAM_IMAGE=unused >/dev/null
check "without MUX the old default stands" line "$tg" TACKYGRAM_CALL_PORTS=50000-50099
printf '%s\n' 'TACKYGRAM_TEST_DC=1' 'TACKYGRAM_LOG=debug' '# a note' "TACKYGRAM_EXTRA=a b='c'" >> "$tg"
out=$(menv MUX=1 TACKYGRAM=1 TACKYGRAM_IMAGE=unused TACKYGRAM_CALL_PORTS=50300-50399)
check "a later make env keeps TACKYGRAM_TEST_DC=1 added by hand, once" \
    eval '[ "$(grep -c "^TACKYGRAM_TEST_DC=" "$tg")" = 1 ] && line "$tg" TACKYGRAM_TEST_DC=1'
kept() { line "$tg" TACKYGRAM_LOG=debug && line "$tg" "TACKYGRAM_EXTRA=a b='c'" &&
    [ "$(grep -c "^TACKYGRAM_" "$tg")" = 12 ] && [ "$(grep -c "^COMPONENT_SECRET=" "$tg")" = 1 ]; }
check "and the other KEY=value lines as they were, once each" kept
check "its own lines rewritten (the new range), the env still 0600" \
    eval 'line "$tg" TACKYGRAM_CALL_PORTS=50300-50399 && [ "$(stat -c %a "$tg")" = 600 ]'
check "make env says the gateway is on Telegram's test servers" grep -q "telegram.$DOMAIN on Telegram's test servers" <<<"$out"
menv MUX=1 TACKYGRAM=1 TACKYGRAM_IMAGE=unused TACKYGRAM_TEST_DC= >/dev/null
check "TACKYGRAM_TEST_DC= at make env drops it, the other lines kept" \
    eval '! grep -q "^TACKYGRAM_TEST_DC=" "$tg" && line "$tg" TACKYGRAM_LOG=debug'
check "TACKYGRAM_TEST_DC=yes is refused" \
    grep -q "TACKYGRAM_TEST_DC is 0 or 1" <<<"$(menv MUX=1 TACKYGRAM=1 TACKYGRAM_IMAGE=unused TACKYGRAM_TEST_DC=yes || true)"

menv >/dev/null
check "make env without MUX: no file, no image, no address" \
    eval '! grep -q "compose.mux.yaml\|^MUX_IMAGE=\|^MUX_PUBLIC_IP=" "$state/compose.env"'
menv MUX=1 >/dev/null
menv MUX=0 >/dev/null
check "make env MUX=0: no file, no image" \
    eval '! grep -q "compose.mux.yaml\|^MUX_IMAGE=" "$state/compose.env"'
check "MUX=2 is refused" grep -q "MUX is 0 or 1" <<<"$(menv MUX=2 || true)"
check "and so is DELTAGRAM=yes" grep -q "DELTAGRAM is 0 or 1" <<<"$(menv DELTAGRAM=yes || true)"
zone=$(mdns)
check "make dns then lists no mux or sfu record" eval '! grep -qE "^(mux|sfu|_xmpp-server\._tcp\.mux) " "$zone"'
zone=$(mdns MUX=1)
check "make dns MUX=1 lists it all the same" grep -qE "^mux +IN A +$IP\$" "$zone"

make -C "$root" --no-print-directory -s certs-selfsigned DOMAIN=$DOMAIN >/dev/null
check "make certs-selfsigned names mux.<domain>" \
    eval 'openssl x509 -in "$state/certs/server.pem" -noout -checkhost "mux.$DOMAIN" | grep -q "does match"'

# Live, with the component's image: the overlay up, the component
# connected, its certificate synced, the box's voice server started.
if "$ENGINE" image inspect "$MUX_IMAGE" >/dev/null 2>&1; then
    menv MUX=1 >/dev/null
    up=1
    upout=$(cd "$root" && $COMPOSE --env-file "$state/compose.env" up -d 2>&1) || echo "$upout" | tail -8 | sed 's/^/      up: /'
    logs() { (cd "$root" && $COMPOSE --env-file "$state/compose.env" logs --no-log-prefix "$1" 2>/dev/null); }
    for _ in $(seq 90); do
        logs mux | grep "connected as mux.$DOMAIN" >/dev/null && break
        sleep 1
    done
    logs mux | tail -8 | sed 's/^/      mux: /'
    check "live: the component connects as mux.$DOMAIN" eval 'logs mux | grep "connected as mux.$DOMAIN" >/dev/null'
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
