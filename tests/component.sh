#!/usr/bin/env bash
# A part is added by adding a directory: docs/components.md's worked
# example, made in a copy of this tree and taken through make show, make
# env, make dns and make check's port list, with not one line of env.sh,
# dns.sh, frame.sh or the Makefile changed. No image, no container. ~10 s.
#
#   tests/component.sh       `make test-component`
#
# The part is components/bridge: a gateway with an image, a component
# secret, a compose file of its own in its directory, a name other servers
# reach, a port, and hooks that write its env. Checked: make show lists it
# with the servers it goes with; BRIDGE=1 adds its compose file, image
# (REGISTRY's default) and lines to compose.env, its secret to secrets.env
# once, its env with that secret, its names to make dns and to the
# certificate's names; a second make env keeps it and the secret; BRIDGE=0
# takes it out; BRIDGE=2 is refused; with SERVER=prosody, for which it has
# no compose file, it is refused with the server that has; a part asking
# for a port another has is refused; a planned part is refused as not
# available yet and passed over by PROTOCOLS; a withdrawn part is refused,
# taken out of a deployment that has it, and let through by the variable
# its description names; make up stops, before compose, on an image that
# does not know a setting the deployment relies on (FEDERATION=off), and
# goes on with one that does; in a cluster the parts run on the host
# without SEED or with PARTS_HERE=1 alone, connected to the nodes of
# CLUSTER, and make forget takes a lost node out; the tree's own scripts are
# byte for byte the repository's.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
tmp=$(mktemp -d)
[ -d "$tmp" ] || exit 1
cleanup() { cd "$tmp" && cd .. && rm -rf -- "$(basename "$tmp")"; }
on_exit cleanup
mkdir "$tmp/t" && tar -C "$root" --exclude=./state --exclude=./.git --exclude=./dist -cf - . | tar -xf - -C "$tmp/t"
t=$tmp/t D=part.example.org
mk() { make -C "$t" --no-print-directory -s "$@" ENGINE="$here/compat/engine" REGISTRY=registry.example.org/im 2>&1; }
line() { grep -qxF "$2" "$1"; }

mkdir "$t/components/bridge"
cat > "$t/components/bridge/component" <<'EOF'
title=the Example gateway
switch=BRIDGE
order=35
between=xmpp example
needs=component
image=BRIDGE_IMAGE
image_default=bridge:1.0
secret=BRIDGE_COMPONENT b bridge
compose_ejabberd=components/bridge/compose.yaml
compose_ejabberd_cluster=components/bridge/cluster.yaml
name=bridge federated the Example gateway, which other servers reach on 5269;
port=5555/tcp the Example gateway's API
EOF
cat > "$t/components/bridge/compose.yaml" <<'EOF'
services:
  bridge:
    image: ${BRIDGE_IMAGE:?}
    network_mode: service:ejabberd
    env_file:
      - state/${DOMAIN:?}/bridge/env
EOF
cat > "$t/components/bridge/env.sh" <<'EOF'
bridge_check() {
    bridge_mode=$(keep bridge/env BRIDGE_MODE fast)
    case $bridge_mode in fast|slow) ;; *) die "BRIDGE_MODE is fast or slow, not '$bridge_mode'" ;; esac
}
bridge_compose() { echo "BRIDGE_API_PORT=5555"; }
bridge_write() {
    mkdir -p "$state/bridge"
    (umask 077; printf '%s\n' "BRIDGE_DOMAIN=bridge.$DOMAIN" "COMPONENT_SECRET=$secret_bridge" "BRIDGE_MODE=$bridge_mode" > "$state/bridge/env")
    echo "make env: the Example gateway: bridge.$DOMAIN" >&2
}
EOF

mk env DOMAIN=plain.$D IP=192.0.2.8 >/dev/null
check "a deployment made with no choice given has no part on: no gateway, no MUX" \
    line "$t/state/plain.$D/compose.env" COMPOSE_FILE=compose.yaml:compose.postgres.yaml
out=$(mk show)
check "make show lists it, with the server it goes with and what it needs" \
    grep -q 'BRIDGE  *the Example gateway, between xmpp and example; with ejabberd; needs of the server: a component port' <<<"$out"
out=$(mk env DOMAIN=$D IP=192.0.2.8 BRIDGE=1 BRIDGE_MODE=slow)
s=$t/state/$D
check "BRIDGE=1: its compose file after the others, in its place among the parts" \
    line "$s/compose.env" COMPOSE_FILE=compose.yaml:compose.postgres.yaml:components/bridge/compose.yaml
check "its image, REGISTRY's default, and its own line in compose.env" \
    eval 'line "$s/compose.env" BRIDGE_IMAGE=registry.example.org/im/bridge:1.0 && line "$s/compose.env" BRIDGE_API_PORT=5555'
secret=$(sed -n "s/^EJABBERD_MACRO_BRIDGE_COMPONENT={bridge\.$D: {password: \(b[A-Za-z0-9]*\)}}\$/\1/p" "$s/secrets.env")
check "its secret in secrets.env, and in its env with its setting" \
    eval '[ -n "$secret" ] && line "$s/bridge/env" "COMPONENT_SECRET=$secret" && line "$s/bridge/env" BRIDGE_MODE=slow'
check "its summary line" grep -q "make env: the Example gateway: bridge.$D" <<<"$out"
out=$(mk dns DOMAIN=$D IP=192.0.2.8)
check "make dns: its A record and the servers' SRV" \
    eval 'grep -qE "^bridge +IN A +192.0.2.8$" <<<"$out" && grep -qE "^_xmpp-server._tcp.bridge +IN SRV +0 5 5269 $D\.$" <<<"$out"'
check "the certificate's names have it" grep -q "bridge.$D" <<<"$(DOMAIN=$D "$t/dns.sh" certnames)"
check "make show DOMAIN=: it is on" grep -q 'BRIDGE=1' <<<"$(mk show DOMAIN=$D)"
mk env DOMAIN=$D IP=192.0.2.8 >/dev/null
check "a second make env keeps it, its secret and its setting" \
    eval 'grep -q "components/bridge/compose.yaml" "$s/compose.env" && line "$s/bridge/env" "COMPONENT_SECRET=$secret" && line "$s/bridge/env" BRIDGE_MODE=slow'
check "BRIDGE_MODE=odd is refused by its own check" grep -q 'BRIDGE_MODE is fast or slow' <<<"$(mk env DOMAIN=$D IP=192.0.2.8 BRIDGE_MODE=odd || true)"
check "BRIDGE=2 is refused" grep -q 'BRIDGE is 0 or 1' <<<"$(mk env DOMAIN=$D IP=192.0.2.8 BRIDGE=2 || true)"
mk env DOMAIN=$D IP=192.0.2.8 BRIDGE=0 >/dev/null
check "BRIDGE=0 takes its file and image out of compose.env" eval '! grep -q "bridge\|BRIDGE" "$s/compose.env"'
out=$(mk env DOMAIN=p.$D IP=192.0.2.8 SERVER=prosody BRIDGE=1 || true)
echo "      $out"
check "with SERVER=prosody, no compose file for it: refused, naming the server that has" \
    eval 'grep -q "SERVER=prosody has no BRIDGE=1: there is no compose file for it with prosody yet" <<<"$out" && grep -q "SERVER=ejabberd does" <<<"$out" && [ ! -e "$t/state/p.$D" ]'
echo "port=5555/tcp another thing" >> "$t/components/mux/component"
out=$(mk env DOMAIN=$D IP=192.0.2.8 BRIDGE=1 MUX=1 || true)
echo "      $out"
check "two parts on one port: refused, naming both" grep -q 'port 5555/tcp is asked for twice' <<<"$out"
out=$(mk env DOMAIN=$D IP=192.0.2.8 SYNAPSE=1 || true)
check "a planned part is refused as not available yet, with what exists" \
    grep -q 'SYNAPSE=1 is not available yet: a Matrix homeserver of its own is not built' <<<"$out"
mk env DOMAIN=m.$D IP=192.0.2.8 'PROTOCOLS=xmpp imap' DELTAGRAM_IMAGE=x >/dev/null
check "PROTOCOLS passes the planned part over for the one that exists" \
    line "$t/state/m.$D/compose.env" COMPOSE_FILE=compose.yaml:compose.postgres.yaml:compose.deltagram.yaml
out=$(mk env DOMAIN=m.$D IP=192.0.2.8 'PROTOCOLS=xmpp matrix' || true)
echo "      $(head -1 <<<"$out")"
check "PROTOCOLS with matrix: nothing to be had, since matrigram has no released image yet" \
    grep -q 'PROTOCOLS: matrix cannot be had with SERVER=ejabberd: not available yet: matrigram, the Matrix gateway, has no released image' <<<"$out"
out=$(mk env DOMAIN=aw.$D IP=192.0.2.8 DELTAGRAM=1 || true); echo "      $out" | head -1
check "a part whose image is not released yet: refused as not available yet, naming the way with an image of one's own" \
    eval 'grep -q "DELTAGRAM=1 is not available yet: the Delta Chat gateway has no released image yet. With an image of your own: DELTAGRAM_IMAGE=" <<<"$out" && [ ! -e "$t/state/aw.$D" ]'
out=$(mk env DOMAIN=aw.$D IP=192.0.2.8 'PROTOCOLS=xmpp imap' || true)
check "and PROTOCOLS with its word says the same" grep -q 'PROTOCOLS: imap cannot be had with SERVER=ejabberd: not available yet: the Delta Chat gateway has no released image' <<<"$out"
mk env DOMAIN=aw.$D IP=192.0.2.8 DELTAGRAM=1 DELTAGRAM_IMAGE=registry.example.org/own/deltagram:1 >/dev/null
mk env DOMAIN=aw.$D IP=192.0.2.8 >/dev/null
check "with an image given it is taken, and the deployment keeps that image at the next make env" \
    line "$t/state/aw.$D/compose.env" DELTAGRAM_IMAGE=registry.example.org/own/deltagram:1
# matrigram: its place on every server, taken once it has an image
for s in ejabberd prosody openfire; do
    out=$(mk env DOMAIN=mg-$s.$D IP=192.0.2.8 SERVER=$s MATRIGRAM=1 || true)
    check "MATRIGRAM=1 with SERVER=$s and no image: not available yet, nothing written" \
        eval 'grep -q "MATRIGRAM=1 is not available yet: matrigram, the Matrix gateway, has no released image yet (its first version is 0.1.0-rc1). With an image of your own: MATRIGRAM_IMAGE=" <<<"$out" && [ ! -e "$t/state/mg-$s.$D" ]'
    mk env DOMAIN=mg-$s.$D IP=192.0.2.8 SERVER=$s >/dev/null
    check "  a deployment without it has no trace of it, no secret either" \
        eval '! grep -rqi "matrigram\|MATRIX_COMPONENT\|MATRIX_SECRET" "$t/state/mg-$s.$D" && [ ! -e "$t/state/mg-$s.$D/matrigram" ]'
    mk env DOMAIN=mg-$s.$D IP=192.0.2.8 SERVER=$s MATRIGRAM=1 MATRIGRAM_IMAGE=registry.example.org/own/matrigram:1 >/dev/null
    mk env DOMAIN=mg-$s.$D IP=192.0.2.8 SERVER=$s >/dev/null
    pw=$(sed -n 's/^EJABBERD_MACRO_MATRIX_COMPONENT=.*password: \([A-Za-z0-9]*\).*/\1/p' "$t/state/mg-$s.$D/secrets.env")
    f=$([ $s = ejabberd ] && echo compose.matrigram.yaml || echo compose.$s-matrigram.yaml)
    port=$([ $s = openfire ] && echo 5347 || echo 5352)
    check "  with an image it is on and stays on: its map and secret" \
        eval 'grep -q "^EJABBERD_MACRO_MATRIX_COMPONENT={matrix.mg-$s.$D: {password: x[A-Za-z0-9]*}}$" "$t/state/mg-$s.$D/secrets.env"' &&
    check "  its compose file, its image" \
        eval 'grep -q "^COMPOSE_FILE=.*:$f" "$t/state/mg-$s.$D/compose.env" && line "$t/state/mg-$s.$D/compose.env" MATRIGRAM_IMAGE=registry.example.org/own/matrigram:1'
    check "  its one JSON file: the domain, its own secret, the server's component listener on $port" \
        eval 'python3 -c "
import json,sys
c=json.load(open(sys.argv[1]))
assert c[\"domain\"]==sys.argv[2] and c[\"secret\"]==sys.argv[3] and c[\"xmpp\"]==[sys.argv[5]+\":\"+sys.argv[4]], c
assert set(c)=={\"domain\",\"secret\",\"xmpp\",\"matrix\"}" "$t/state/mg-$s.$D/matrigram/config.json" mg-$s.$D "$pw" $port $s'
    out=$(mk show DOMAIN=mg-$s.$D)
    check "  make show: on, matrix among the protocols, whom it federates with, its image" \
        eval 'grep -q "MATRIGRAM=1" <<<"$out" && grep -q "PROTOCOLS  *xmpp matrix" <<<"$out" && grep -q "the Matrix gateway (matrigram): with every Matrix server" <<<"$out" && grep -q "own/matrigram:1" <<<"$out"'
done
check "SERVER=prosody: MATRIGRAM=1 in settings.env and the secret in prosody.env" \
    eval 'line "$t/state/mg-prosody.$D/settings.env" MATRIGRAM=1 && grep -q "^MATRIX_SECRET=x" "$t/state/mg-prosody.$D/prosody.env"'
check "SERVER=openfire: the same in its settings.env and openfire.env, the secret its own" \
    eval 'line "$t/state/mg-openfire.$D/settings.env" MATRIGRAM=1 && m=$(sed -n "s/^MATRIX_SECRET=\(x.*\)/\1/p" "$t/state/mg-openfire.$D/openfire.env") && [ -n "$m" ] && [ "$(grep -c "=$m\$" "$t/state/mg-openfire.$D/openfire.env")" = 1 ]'
check "FEDERATION=off with it is refused: Matrix federates with every server or is off" \
    grep -q 'FEDERATION=off and the Matrix gateway (matrigram): it would still federate with every Matrix server' <<<"$(mk env DOMAIN=mg-ejabberd.$D IP=192.0.2.8 FEDERATION=off || true)"
check "make up does not start an Openfire image that does not know matrix.<domain>" \
    grep -q 'make up: MATRIGRAM=1 is set, and the image .* does not know that setting' <<<"$(mk up COMPOSE="echo compose-would-run" DOMAIN=mg-openfire.$D || true)"
mk env DOMAIN=mg-ejabberd.$D IP=192.0.2.8 MATRIGRAM=0 >/dev/null
check "MATRIGRAM=0 turns it off; its file and its secret stay" \
    eval '! grep -q matrigram "$t/state/mg-ejabberd.$D/compose.env" && [ -f "$t/state/mg-ejabberd.$D/matrigram/config.json" ] && grep -q MATRIX_COMPONENT "$t/state/mg-ejabberd.$D/secrets.env"'
check "ejabberd.yml has an empty map for the listener of a deployment without it" \
    grep -q '^  MATRIX_COMPONENT: {}$' "$root/ejabberd/ejabberd.yml"
check "PROTOCOLS=xmpp turns them off again" \
    eval 'mk env DOMAIN=m.$D IP=192.0.2.8 PROTOCOLS=xmpp >/dev/null; line "$t/state/m.$D/compose.env" COMPOSE_FILE=compose.yaml:compose.postgres.yaml'
# a part that is withdrawn: refused when asked for, taken from a deployment that has it, let through for a test
sed -i '$d' "$t/components/mux/component"
mk env DOMAIN=w.$D IP=192.0.2.8 BRIDGE=1 >/dev/null
printf '%s\n' 'withdrawn=the Example gateway is being replaced' 'unless=BRIDGE_TEST' >> "$t/components/bridge/component"
out=$(mk env DOMAIN=w.$D IP=192.0.2.8 BRIDGE=1 || true)
check "a withdrawn part asked for is refused with its reason, the deployment as it was" \
    eval 'grep -q "BRIDGE=1: the Example gateway is being replaced" <<<"$out" && grep -q components/bridge "$t/state/w.$D/compose.env"'
out=$(mk env DOMAIN=w.$D IP=192.0.2.8)
check "a deployment that has it loses it at the next make env and is told so; its secret and env stay" \
    eval 'grep -q "the Example gateway is being replaced: this deployment goes on without it" <<<"$out" && ! grep -q bridge "$t/state/w.$D/compose.env" &&
          grep -q BRIDGE_COMPONENT "$t/state/w.$D/secrets.env" && [ -f "$t/state/w.$D/bridge/env" ]'
echo "serves=example" >> "$t/components/bridge/component"
out=$(mk env DOMAIN=w.$D IP=192.0.2.8 'PROTOCOLS=xmpp example' || true)
check "PROTOCOLS naming its protocol finds nothing to be had, and says why" \
    grep -q 'PROTOCOLS: example cannot be had with SERVER=ejabberd: the Example gateway is being replaced (BRIDGE=1)' <<<"$out"
mk env DOMAIN=w.$D IP=192.0.2.8 BRIDGE=1 BRIDGE_TEST=1 >/dev/null
check "with the variable its unless= names, it is on (a test rig)" grep -q components/bridge "$t/state/w.$D/compose.env"
# the web client: one file with every server, and the server's own WebSocket in host-meta
for x in ejabberd/websocket prosody/websocket openfire/ws/; do
    s=${x%%/*} d=web-${x%%/*}.$D
    mk env DOMAIN=$d IP=192.0.2.8 SERVER=$s WEB=1 >/dev/null
    check "WEB=1 with SERVER=$s: its file, its port, and host-meta names wss://<domain>:5443/${x#*/}, readable to the container" \
        eval 'grep -q "^COMPOSE_FILE=.*:compose.web.yaml$" "$t/state/$d/compose.env" && line "$t/state/$d/compose.env" WEB_PORT=5446 &&
              grep -qF "href=\"wss://$d:5443/${x#*/}\"" "$t/state/$d/web/host-meta" && python3 -c "import json,sys; assert json.load(open(sys.argv[1]))[\"links\"][0][\"href\"] == sys.argv[2]" "$t/state/$d/web/host-meta.json" "wss://$d:5443/${x#*/}" &&
              [ "$(stat -c %a "$t/state/$d/web" "$t/state/$d/web/host-meta" "$t/state/$d/web/host-meta.json" | xargs)" = "755 644 644" ]'
done
check "that path is the one ejabberd, Prosody and Openfire have it at" \
    eval 'grep -q "^      /websocket: ejabberd_http_ws" "$root/ejabberd/ejabberd.yml" && grep -q "websocket = \"/websocket\"" "$root/prosody/prosody.cfg.lua" && grep -q "WebSocket /ws/" "$root/openfire/openfire.properties"'
check "make dns gives web.<domain> an address, and the certificate need not name it" \
    eval 'grep -q "^web  *IN A  *192.0.2.8" <<<"$(mk dns DOMAIN=web-ejabberd.$D IP=192.0.2.8)" && ! grep -q "web\.web-" <<<"$(cd "$t" && DOMAIN=web-ejabberd.$D IP=192.0.2.8 ./dns.sh certnames)"'
out=$(mk env DOMAIN=web-ejabberd.$D IP=192.0.2.8 WEB_PORT=5445 || true)
check "WEB_PORT on the uploads' port is refused" grep -q "WEB_PORT=5445 is the uploads' port" <<<"$out"
mk env DOMAIN=web-ejabberd.$D IP=192.0.2.8 WEB_PORT=6446 >/dev/null; mk env DOMAIN=web-ejabberd.$D IP=192.0.2.8 >/dev/null
check "another WEB_PORT is kept" line "$t/state/web-ejabberd.$D/compose.env" WEB_PORT=6446
mk env DOMAIN=web-ejabberd.$D IP=192.0.2.8 WEB=0 >/dev/null
check "WEB=0 takes it out" eval '! grep -q "compose.web\|^WEB" "$t/state/web-ejabberd.$D/compose.env"'
# the operator's own compose file: last in the list, whatever make env is run for, on every server
for s in ejabberd prosody openfire; do
    d=own-$s.$D
    mk env DOMAIN=$d IP=192.0.2.8 SERVER=$s >/dev/null
    before=$(grep '^COMPOSE_FILE=' "$t/state/$d/compose.env")
    printf 'services:\n  %s:\n    labels: [own]\n' $s > "$t/state/$d/compose.local.yaml"; sum=$(cksum < "$t/state/$d/compose.local.yaml")
    mk env DOMAIN=$d IP=192.0.2.8 >/dev/null
    check "state/<domain>/compose.local.yaml with SERVER=$s: make env puts it last" line "$t/state/$d/compose.env" "$before:state/$d/compose.local.yaml"
    mk env DOMAIN=$d IP=192.0.2.9 WEB=1 >/dev/null; mk env DOMAIN=$d IP=192.0.2.9 >/dev/null
    check "  a part turned on, and make env once more: still last, once, the file untouched" \
        eval 'grep -q "^COMPOSE_FILE=.*:compose.web.yaml:state/$d/compose.local.yaml$" "$t/state/$d/compose.env" && [ "$(grep -o compose.local.yaml "$t/state/$d/compose.env" | wc -l)" = 1 ] && [ "$(cksum < "$t/state/$d/compose.local.yaml")" = "$sum" ]'
    rm "$t/state/$d/compose.local.yaml"; mk env DOMAIN=$d IP=192.0.2.9 WEB=0 >/dev/null
    check "  taken away: make env leaves it out" line "$t/state/$d/compose.env" "$before"
done
# make up asks the image whether it knows a setting the deployment relies on
up() { mk up COMPOSE="echo compose-would-run" "$@" || true; }
mk env DOMAIN=u.$D IP=192.0.2.8 FEDERATION=off IMAGE=registry.example.org/im/older:1 >/dev/null
out=$(up DOMAIN=u.$D)
echo "      $(head -1 <<<"$out")"
check "FEDERATION=off on an image that does not know the setting: make up stops before compose, saying why and the ways out" \
    eval 'grep -q "make up: FEDERATION=off is set, and the image registry.example.org/im/older:1 does not know that setting" <<<"$out" &&
          grep -q "make image" <<<"$out" && grep -q "FEDERATION=on" <<<"$out" && ! grep -q compose-would-run <<<"$out"'
mk env DOMAIN=u.$D IP=192.0.2.8 IMAGE=registry.example.org/im/knows:2 >/dev/null
check "on an image that knows it: make up goes on" grep -q 'compose-would-run .* up -d' <<<"$(up DOMAIN=u.$D)"
mk env DOMAIN=u.$D IP=192.0.2.8 FEDERATION=on IMAGE=registry.example.org/im/older:1 >/dev/null
check "FEDERATION=on on the older image: nothing to ask, make up goes on" grep -q 'compose-would-run .* up -d' <<<"$(up DOMAIN=u.$D)"
out=$(mk update COMPOSE="echo compose-would-run" DOMAIN=u.$D || true)
check "make update pulls the deployment's images first, then does make up" \
    eval '[ "$(sed -n "s/^compose-would-run .* \(pull\|up\)\( -d --remove-orphans\)\{0,1\}$/\1/p" <<<"$out" | xargs)" = "pull up" ]'
mk env DOMAIN=up.$D IP=192.0.2.8 SERVER=prosody FEDERATION=off IMAGE=registry.example.org/im/older-prosody:1 >/dev/null
check "the same with SERVER=prosody" grep -q 'make up: FEDERATION=off is set' <<<"$(up DOMAIN=up.$D)"
# the server's container to be made anew, and others in its network (an
# operator's own component): the images first (one that
# is here is not asked for, whatever its tag), then the taking down
cat > "$tmp/podman-stub" <<EOF
#!/bin/sh
case "\$1 \${2:-}" in
    --version*) echo "podman version 0 (stub)" ;;
    "image inspect") case \$3 in *absent*) exit 1 ;; esac ;;
    pull*) echo "podman \$*" >> "$tmp/podman.log"; exit 1 ;;
    "inspect -f") cat "$tmp/netmode" ;;
    *) exec "$here/compat/engine" "\$@" ;;
esac
EOF
cat > "$tmp/recreate-stub" <<EOF
#!/bin/sh
echo "compose \$*" >> "$tmp/podman.log"
case "\$*" in
    *"config --images"*) sed -n 's/^IMAGE=//p' "\$2" ;;
    *"config --services"*) ;;
    *"ps -aq"*) echo 0123abc ;;
    *--dry-run*) echo " Container x-ejabberd-1  Recreate" ;;
    *" pull "*) ! grep -q '^IMAGE=.*\(:latest\|absent\)' "\$2" ;;    # (compose asks for a :latest that is here too)
esac
EOF
chmod +x "$tmp/podman-stub" "$tmp/recreate-stub"
pup() {     # pup IMAGE: make env with it, make up on the stand-ins; what they were asked in podman.log
    mk env DOMAIN=pu.$D IP=192.0.2.8 IMAGE=$1 >/dev/null; : > "$tmp/podman.log"
    make -C "$t" --no-print-directory -s up DOMAIN=pu.$D ENGINE="$tmp/podman-stub" COMPOSE="$tmp/recreate-stub" 2>&1
}
moves() { grep -v -e --dry-run "$tmp/podman.log" | sed -n 's/^compose .* \(down\|up\) .*/\1/p' | xargs; }
echo container:0123abc > "$tmp/netmode"
rc=0; out=$(pup registry.example.org/im/absent:1) || rc=$?
check "podman: an image that is not here and cannot be fetched: make up stops, nothing is taken down for it" \
    eval '[ $rc != 0 ] && grep -q "make up: .*nothing is stopped" <<<"$out" && [ -z "$(moves)" ]'
rc=0; out=$(pup localhost/im/own:latest) || rc=$?
check "  an image of this machine alone, called :latest: it is not asked for, and the deployment starts on it" \
    eval '[ $rc = 0 ] && [ "$(moves)" = "down up" ]'
echo bridge > "$tmp/netmode"
rc=0; out=$(pup localhost/im/own:latest) || rc=$?
check "  every container with a network of its own: nothing is taken down, make up alone" \
    eval '[ $rc = 0 ] && [ "$(moves)" = up ]'
# PUSH_SERVICE: apushd, fpush or none is push.<domain>; each one's files stay as they were while another is chosen
as=$t/state/as.$D fk=$tmp/fpush-keys
asenv() { mk env DOMAIN=as.$D IP=192.0.2.8 "$@"; }
asenv >/dev/null
check "the push service is apushd unless something else is chosen, and nothing is written of it" \
    eval '! grep -q "^PUSH\|no-apushd\|fpush" "$as/compose.env" && ! grep -q "APUSHD=" "$as/settings.env" && grep -q "^  PUSH_SERVICE *apushd: .*push.as.$D" <<<"$(mk show DOMAIN=as.$D)"'
(cd "$as/apushd" && sha256sum *) > "$tmp/apushd.sums"
check "and a push service there is not" grep -q "PUSH_SERVICE is apushd, fpush or empty (none), not 'monal'" <<<"$(asenv PUSH_SERVICE=monal || true)"
check "APUSHD= is no setting" grep -q 'APUSHD and FPUSH are no settings: PUSH_SERVICE is' <<<"$(asenv APUSHD=0 || true)"
out=$(asenv PUSH_SERVICE=)
check "PUSH_SERVICE=: the compose file that leaves apushd out, the server told, apushd's keys and settings untouched" \
    eval 'grep -q "^COMPOSE_FILE=.*:compose.no-apushd.yaml" "$as/compose.env" && line "$as/settings.env" APUSHD=0 && (cd "$as/apushd" && sha256sum --quiet -c "$tmp/apushd.sums") && grep -q "push: none here" <<<"$out"'
asenv >/dev/null
check "  kept by the next make env, as a line of its own" eval 'line "$as/settings.env" APUSHD=0 && line "$as/compose.env" PUSH_SERVICE='
check "  make show says it; make dns has no push" eval 'grep -q "^  PUSH_SERVICE *none" <<<"$(mk show DOMAIN=as.$D)" && ! mk dns DOMAIN=as.$D IP=192.0.2.8 | grep -q "^push "'
check "PUSH_SERVICE=fpush without keys is refused, and names what is missing" grep -q 'PUSH_SERVICE=fpush needs your app.s keys: FPUSH_KEYS=' <<<"$(asenv PUSH_SERVICE=fpush || true)"
mkdir -p "$fk"
check "  a directory without modules.json too" grep -q 'there is no modules.json in it' <<<"$(asenv PUSH_SERVICE=fpush FPUSH_KEYS="$fk" || true)"
echo '{"app": {"type": "apple", "is_default_module": true, "apns": {"certFilePath": "/etc/fpush/app.p12", "certPassword": "t0psecret", "topic": "im.example"}}}' > "$fk/modules.json"
check "  a key file that is not there" grep -q 'modules.json names /etc/fpush/app.p12, and .* is not there' <<<"$(asenv PUSH_SERVICE=fpush FPUSH_KEYS="$fk" || true)"
check "  nothing of fpush was written by then" eval '[ ! -e "$as/fpush" ] && line "$as/settings.env" APUSHD=0 && ! grep -q compose.fpush "$as/compose.env"'
echo not-a-key > "$fk/app.p12"
rc=0; out=$(asenv PUSH_SERVICE=fpush FPUSH_KEYS="$fk") || rc=$?
own=$(sed -n 's/^EJABBERD_MACRO_PUSH_COMPONENT={[^:]*: {password: \([A-Za-z0-9]*\)}.*/\1/p' "$as/secrets.env")
check "PUSH_SERVICE=fpush: its compose file and image, the server told, and apushd left out and untouched" \
    eval '[ $rc = 0 ] && grep -q "^COMPOSE_FILE=.*:compose.no-apushd.yaml:compose.fpush.yaml" "$as/compose.env" && line "$as/compose.env" FPUSH_IMAGE=registry.example.org/im/fpush:9c69814 && line "$as/settings.env" APUSHD=0 && (cd "$as/apushd" && sha256sum --quiet -c "$tmp/apushd.sums")'
check "  its settings are JSON: push.<domain> with the secret there was, the server's name, the operator's block" \
    python3 -c 'import json, sys; s = json.load(open(sys.argv[1])); c = s["component"]; assert (c["componentHostname"], c["componentKey"], c["serverHostname"], c["serverPort"]) == ("push.as." + sys.argv[2], sys.argv[3], "ejabberd", 5347) and s["pushModules"]["app"]["apns"]["topic"] == "im.example"' "$as/fpush/settings.json" "$D" "$own"
check "  no secret and no key is printed" eval '! grep -q "t0psecret\|not-a-key\|$own" <<<"$out"'
check "  make show says it" grep -q "^  PUSH_SERVICE *fpush: .*push.as.$D" <<<"$(mk show DOMAIN=as.$D)"
rm -r "$fk"
check "  the next make env needs no keys and changes nothing" eval 'sha256sum "$as"/fpush/* > "$tmp/fpush.sums" && asenv >/dev/null && sha256sum --quiet -c "$tmp/fpush.sums"'
for none in none off ""; do
    asenv PUSH_SERVICE=fpush >/dev/null; asenv PUSH_SERVICE=$none >/dev/null
    check "  PUSH_SERVICE=$none on it: none" eval '! grep -q compose.fpush "$as/compose.env" && line "$as/settings.env" APUSHD=0'
done
out=$(asenv PUSH_SERVICE=apushd)
check "PUSH_SERVICE=apushd: it is there again with the same keys, and fpush's are kept" \
    eval 'grep -q "push: our own apushd, for this server.s accounts" <<<"$out" && ! grep -q "no-apushd\|fpush" "$as/compose.env" && ! grep -q "APUSHD=" "$as/settings.env" && (cd "$as/apushd" && sha256sum --quiet -c "$tmp/apushd.sums") && [ -s "$as/fpush/app.p12" ]'
check "push.<domain> has no record and no name in the certificate, with it or without" \
    eval '! mk dns DOMAIN=as.$D IP=192.0.2.8 | grep -q "^push \|_tcp.push " && ! (cd "$t" && DOMAIN=as.$D ./dns.sh certnames) | grep -q push'
# a deployment of 202612.1 whose apushd served other servers too: said, and stopped until it is told to go on
sed -i '/^PUSH_SERVICE=/d' "$as/compose.env"; printf 'PUSH_SERVICE=apushd-public\nPUBLIC_PUSH_DENY=spam.example.net\n' >> "$as/compose.env"
echo a-key > "$as/apushd/register-1.key"
before=$(cat "$as/compose.env" "$as/apushd/settings.json")
rc=0; out=$(asenv) || rc=$?; echo "      $out"
check "PUSH_SERVICE=apushd-public in the state: make env says that it is gone and what to say, and changes nothing" \
    eval '[ $rc != 0 ] && grep -q "PUSH_SERVICE=apushd-public is gone: phones with accounts on other servers get no push from here any more. .*apushd#other-servers. Say PUSH_SERVICE=apushd to go on" <<<"$out" && [ "$(cat "$as/compose.env" "$as/apushd/settings.json")" = "$before" ]'
check "  given, the same" grep -q 'PUSH_SERVICE=apushd-public is gone' <<<"$(mk env DOMAIN=plain.$D IP=192.0.2.8 PUSH_SERVICE=apushd-public || true)"
check "  make up stops too, before compose" eval 'grep -q "PUSH_SERVICE=apushd-public is gone.*Nothing was stopped" <<<"$(mk up DOMAIN=as.$D COMPOSE="echo compose-would-run" || true)"'
asenv PUSH_SERVICE=apushd >/dev/null
check "  told to go on: apushd for this server alone, the signing key where it was, and nothing more to say" \
    eval 'line "$as/compose.env" PUSH_SERVICE=apushd && ! grep -q PUBLIC_PUSH "$as/compose.env" && ! grep -q "\"public\"" "$as/apushd/settings.json" && [ "$(cat "$as/apushd/register-1.key")" = a-key ] && ! grep -q "is gone" <<<"$(asenv)"'
rm "$as/apushd/register-1.key"; asenv PUSH_SERVICE= >/dev/null
for s in prosody openfire; do
    mk env DOMAIN=as-$s.$D IP=192.0.2.8 SERVER=$s PUSH_SERVICE= >/dev/null || true
    check "PUSH_SERVICE= with SERVER=$s: none, the server told" eval 'line "$t/state/as-$s.$D/settings.env" APUSHD=0 && line "$t/state/as-$s.$D/compose.env" PUSH_SERVICE= && grep -q compose.no-apushd.yaml "$t/state/as-$s.$D/compose.env"'
done
# the reserved names: one list for the servers, and a deployment's own
want=$(grep -v '^#' "$root/reserved-names" | xargs)
check "ejabberd.yml's RESERVED_NAMES is the file reserved-names, name for name" \
    eval '[ "$(sed -n "/^  RESERVED_NAMES: \[/,/\]/p" "$root/ejabberd/ejabberd.yml" | sed "s/RESERVED_NAMES://" | tr -d "[]\"," | xargs)" = "$want" ]'
check "and so is prosody.cfg.lua's list" \
    eval '[ "$(sed -n "/ENV_RESERVED_NAMES or \[\[/,/\]\]/p" "$root/prosody/prosody.cfg.lua" | sed "1d; s/\]\].*//" | xargs)" = "$want" ]'
check "a deployment without a list of its own has no line about them" \
    eval '! grep -q RESERVED "$t/state/plain.$D/settings.env"'
printf '%s\n' '# ours' admin root 'front.desk  # the shop' > "$t/state/plain.$D/reserved-names"
mk env DOMAIN=plain.$D IP=192.0.2.8 >/dev/null
check "with state/<domain>/reserved-names, ejabberd's macro is that list" \
    line "$t/state/plain.$D/settings.env" 'EJABBERD_MACRO_RESERVED_NAMES=["admin", "root", "front.desk"]'
up() { mk up COMPOSE="echo compose-would-run" "$@" || true; }
mk env DOMAIN=plain.$D IP=192.0.2.8 IMAGE=registry.example.org/im/older:1 >/dev/null
check "and make up does not start an image that does not know the setting" \
    grep -q 'make up: RESERVED_NAMES=.* is set, and the image registry.example.org/im/older:1 does not know that setting' <<<"$(up DOMAIN=plain.$D)"
printf '%s\n' root postmaster > "$t/state/plain.$D/reserved-names"
check "a list without admin is refused with ejabberd, whose administrator is that name" \
    grep -q 'reserved-names does not reserve admin' <<<"$(mk env DOMAIN=plain.$D IP=192.0.2.8 || true)"
printf '%s\n' admin Root > "$t/state/plain.$D/reserved-names"
check "a name that is none is refused" grep -q "'Root' is no name to reserve" <<<"$(mk env DOMAIN=plain.$D IP=192.0.2.8 || true)"
: > "$t/state/plain.$D/reserved-names"
check "and an empty list" grep -q 'reserved-names names nobody' <<<"$(mk env DOMAIN=plain.$D IP=192.0.2.8 || true)"
mk env DOMAIN=rp.$D IP=192.0.2.8 SERVER=prosody >/dev/null
check "SERVER=prosody: no line without the file" eval '! grep -q RESERVED "$t/state/rp.$D/settings.env"'
printf '%s\n' root front.desk > "$t/state/rp.$D/reserved-names"
mk env DOMAIN=rp.$D IP=192.0.2.8 SERVER=prosody >/dev/null
check "with it, RESERVED_NAMES is that list (no admin by name there)" line "$t/state/rp.$D/settings.env" 'RESERVED_NAMES=root front.desk'
check "Openfire's anonymous logins are off at every start: the plugin turns them on once its fence is up" \
    eval 'grep -qx "xmpp.auth.anonymous = false" "$root/openfire/openfire.properties" && grep -qxF "plugin.anotherim.guests.on = \${GUESTS}" "$root/openfire/openfire.properties"'
check "the Openfire plugin's list is the file itself" cmp -s "$root/reserved-names" "$root/openfire/modules/anotherim/src/main/resources/reserved-names"
check "the proof of work's web page runs the same script on Openfire as on ejabberd" \
    cmp -s <(sed -n '/^+pow_script() ->/,/^+    >>\./s/^+      "\(.*\)\\n"$/\1/p' "$root/ejabberd/patches/ejabberd/06-captcha-pow-web.patch") "$root/openfire/modules/anotherim/src/main/resources/captcha/pow.js"
mk env DOMAIN=ro.$D IP=192.0.2.8 SERVER=openfire >/dev/null
# a part that asks the server about everybody's passwords from one address (signs_in=): Openfire's limit on failed logins leaves it alone
check "SERVER=openfire: SIGN_IN_HOSTS is not there without such a part" eval '! grep -q SIGN_IN_HOSTS "$t/state/ro.$D/settings.env"'
mkdir "$t/components/asker"; printf '%s\n' 'title=a part that signs people in' switch=ASKER signs_in=asker-check compose_openfire=components/asker/compose.yaml > "$t/components/asker/component"
mk env DOMAIN=ro.$D IP=192.0.2.8 SERVER=openfire ASKER=1 >/dev/null
check "and with one it names its service" line "$t/state/ro.$D/settings.env" SIGN_IN_HOSTS=asker-check.
check "make up stops at an image that does not know it" grep -q 'make up: SIGN_IN_HOSTS=asker-check. is set, and the image .* does not know that setting' <<<"$(mk up COMPOSE="echo compose-would-run" DOMAIN=ro.$D || true)"
mk env DOMAIN=ro.$D IP=192.0.2.8 SERVER=openfire ASKER=0 >/dev/null; rm -r "$t/components/asker"
check "SERVER=openfire: no line without the file" eval '! grep -q RESERVED "$t/state/ro.$D/settings.env"'
printf '%s\n' root front.desk > "$t/state/ro.$D/reserved-names"
mk env DOMAIN=ro.$D IP=192.0.2.8 SERVER=openfire >/dev/null
check "with it, RESERVED_NAMES is that list" line "$t/state/ro.$D/settings.env" 'RESERVED_NAMES=root front.desk'
# a cluster: what runs once (a component with a secret) runs on the hosts
# that say so; the settings of the server are the same on all
cl=(MODE=cluster SQL_HOST=10.0.0.9 UPLOAD_DIR="$tmp" IP=192.0.2.8 BRIDGE_TEST=1)
mk env DOMAIN=c1.$D "${cl[@]}" NODE=10.0.0.1 MUX=1 BRIDGE=1 >/dev/null
c1=$t/state/c1.$D
check "MODE=cluster: the parts run on the first host" \
    line "$c1/compose.env" COMPOSE_FILE=compose.yaml:compose.cluster.yaml:compose.mux-cluster.yaml:components/bridge/cluster.yaml:state/c1.$D/compose.nodes.yaml
check "with their cluster files, and one address of the nodes, its own, CLUSTER not given" \
    eval 'line "$c1/compose.env" CLUSTER=10.0.0.1 && [ "$(grep -c "nodes:" "$c1/compose.nodes.yaml")" = 2 ]'
mk env DOMAIN=c1.$D "${cl[@]}" CLUSTER="10.0.0.1 10.0.0.2,10.0.0.3" >/dev/null
check "CLUSTER: each part is given the address of every node" \
    eval 'line "$c1/compose.env" "CLUSTER=10.0.0.1 10.0.0.2 10.0.0.3" && [ "$(grep -A4 "^  mux:" "$c1/compose.nodes.yaml" | xargs)" = "mux: extra_hosts: - nodes:10.0.0.1 - nodes:10.0.0.2 - nodes:10.0.0.3" ] &&
          grep -q "^  bridge:" "$c1/compose.nodes.yaml"'
check "CLUSTER without this NODE, or with what is no address, is refused" \
    eval 'grep -q "leaves out this host.s NODE, 10.0.0.1" <<<"$(mk env DOMAIN=c1.$D "${cl[@]}" CLUSTER=10.0.0.2 || true)" &&
          grep -q ".node2. is none" <<<"$(mk env DOMAIN=c1.$D "${cl[@]}" CLUSTER="10.0.0.1 node2" || true)"'
cp "$c1/settings.env" "$tmp/settings.first"; cp "$c1/secrets.env" "$tmp/secrets.first"
out=$(mk env DOMAIN=c1.$D "${cl[@]}" NODE=10.0.0.2 SEED=10.0.0.1)
check "another host, that state copied and SEED given: none of their services, and it says so" \
    eval 'line "$c1/compose.env" COMPOSE_FILE=compose.yaml:compose.cluster.yaml && line "$c1/compose.env" PARTS_HERE=0 && grep -q "make env: .*not run on this host" <<<"$out"'
check "the server's settings and the parts' secrets are the first host's, but for NODE and SEED" \
    eval 'cmp -s <(grep -v "^NODE=\|^SEED=" "$c1/settings.env") <(grep -v "^NODE=\|^SEED=" "$tmp/settings.first") &&
          cmp -s "$c1/secrets.env" "$tmp/secrets.first" && grep -q "AUTH_METHOD=\[sql, anonymous\]" "$c1/settings.env"'
mk env DOMAIN=c1.$D "${cl[@]}" >/dev/null
check "a second make env there: the same, the guests' logins too" \
    eval 'line "$c1/compose.env" "PARTS_ELSEWHERE=mux bridge" && grep -q "AUTH_METHOD=\[sql, anonymous\]" "$c1/settings.env"'
check "make show says where they run" grep -q 'run on another host (PARTS_HERE=0)' <<<"$(mk show DOMAIN=c1.$D)"
check "make up there stops what it still ran of them; the first host's does not" \
    eval 'grep -q " up -d --remove-orphans$" <<<"$(mk up DOMAIN=c1.$D COMPOSE="echo compose-would-run")" &&
          ! grep -q remove-orphans <<<"$(mk up DOMAIN=plain.$D COMPOSE="echo compose-would-run")"'
mk env DOMAIN=c1.$D "${cl[@]}" PARTS_HERE=1 >/dev/null
mk env DOMAIN=c1.$D "${cl[@]}" >/dev/null
check "PARTS_HERE=1 moves them there, and the next make env keeps it" \
    eval 'grep -q "^COMPOSE_FILE=.*:compose.mux-cluster.yaml:" "$c1/compose.env" && line "$c1/compose.env" PARTS_HERE=1'
mk env DOMAIN=c1.$D "${cl[@]}" NODE=10.0.0.3 >/dev/null
check "that state copied to a third host: not there" line "$c1/compose.env" PARTS_HERE=0
mk env DOMAIN=c1.$D "${cl[@]}" NODE=10.0.0.1 SEED=10.0.0.2 >/dev/null
check "the first host made anew with SEED: it joins, and runs them only when told" \
    eval 'line "$c1/settings.env" SEED=10.0.0.2 && line "$c1/compose.env" PARTS_HERE=0'
check "ROOMS=mux with rooms on a further domain is refused in a cluster, and taken with the first domain's alone" \
    eval 'out=$(mk env DOMAIN=c3.$D "${cl[@]}" NODE=10.0.0.1 ROOMS=mux MORE_DOMAINS=d.$D || true); grep -q "is not built yet: ROOMS_DOMAINS=c3.$D" <<<"$out" && [ ! -e "$t/state/c3.$D" ] &&
          mk env DOMAIN=c3.$D "${cl[@]}" NODE=10.0.0.1 ROOMS=mux MORE_DOMAINS=d.$D ROOMS_DOMAINS=c3.$D >/dev/null && grep -q "compose.mux-cluster.yaml" "$t/state/c3.$D/compose.env"'
# make forget: the lost node is taken out by a running one, never a running one or this host's own
fake=$tmp/compose
cat > "$fake" <<'EOF'
#!/bin/sh
case "$*" in *list_cluster) printf "'ejabberd@10.0.0.1'\\n'ejabberd@10.0.0.2'\\n" ;; *) echo "ran: $*" ;; esac
EOF
chmod +x "$fake"
forget() { mk forget DOMAIN=c1.$D COMPOSE="$fake" "$@" || true; }
check "make forget NODE= of a lost node: ejabberdctl leave_cluster on this host's node" \
    grep -q "^ran: .*exec -T ejabberd ejabberdctl leave_cluster ejabberd@10.0.0.3$" <<<"$(forget NODE=10.0.0.3)"
check "of one that runs: refused" eval 'out=$(forget NODE=10.0.0.2); grep -q "ejabberd@10.0.0.2 runs" <<<"$out" && ! grep -q "^ran: .*leave_cluster" <<<"$out"'
check "of this host's own: refused" eval 'out=$(forget NODE=10.0.0.1); grep -q "own node" <<<"$out" && ! grep -q "^ran: .*leave_cluster" <<<"$out"'
check "PARTS_HERE=0 without MODE=cluster is refused" \
    grep -q 'PARTS_HERE is for MODE=cluster' <<<"$(mk env DOMAIN=c2.$D IP=192.0.2.8 PARTS_HERE=0 || true)"
# what is fixed once a deployment has started, and what stays free
fx=$t/state/fx.$D
K=IMAGE=registry.example.org/im/knows:2    # an image make up takes (it knows MORE_DOMAINS and the like)
fenv() { mk env DOMAIN=fx.$D IP=192.0.2.8 $K "$@" || true; }
start() { mk up COMPOSE="echo compose-would-run" DOMAIN=${1:-fx.$D} >/dev/null; }
snap() { (cd "$1" && find . -type f ! -name unstarted | sort | xargs cat | cksum; find . | sort | grep -v unstarted | cksum); }
mk env DOMAIN=fx.$D IP=192.0.2.8 MORE_DOMAINS="b.$D c.$D" $K >/dev/null
check "a deployment not started yet is marked so" [ -f "$fx/unstarted" ]
mk env DOMAIN=fx.$D IP=192.0.2.8 MORE_DOMAINS="b.$D" SQL_HOST=db1.example.org $K >/dev/null
check "before the first start everything may be changed: a domain taken out, another database" \
    eval 'line "$fx/compose.env" "MORE_DOMAINS=b.$D" && line "$fx/settings.env" EJABBERD_MACRO_SQL_HOST=db1.example.org && [ -f "$fx/unstarted" ]'
check "make show says that it has not started and all is still free" grep -q 'not started yet: every choice may still be changed' <<<"$(mk show DOMAIN=fx.$D)"
start
check "make up takes the mark away" [ ! -e "$fx/unstarted" ]
before=$(snap "$fx")
refused() {  # refused WHAT SETTING...: make env stops with the fixed choice's sentence, names what is left behind and the word, writes nothing
    local what=$1; shift
    out=$(fenv "$@")
    check "started: $* is refused, with what would be left behind and the way on; nothing written" \
        eval 'grep -q "is fixed once a deployment has started" <<<"$out" && grep -q "$what" <<<"$out" && grep -q "CONVERTED=1" <<<"$out" && [ "$(snap "$fx")" = "$before" ]'
}
refused "the accounts" SERVER=prosody
refused "the rooms" ROOMS=mux
refused "the accounts, rosters, history and rooms are in the database" SQL_HOST=db2.example.org
refused "are in the database" SQL_HOST=postgres
refused "are in the database" SQL_PORT=5433
refused "are in the database" SQL_DATABASE=other
refused "the accounts and rooms of b.$D" MORE_DOMAINS=
refused "the accounts and rooms of b.$D" MORE_DOMAINS="c.$D"
refused "the uploads" MODE=cluster NODE=10.0.0.1 UPLOAD_DIR="$tmp"
echo "      $(fenv SQL_HOST=db2.example.org | head -1 | cut -c1-400)"
check "the refusal ends with the other way: a new start, which loses everything" grep -q 'not that word but a new start (docs/install.md: its volumes and state directory go, and everything with them)' <<<"$(fenv SQL_HOST=db2.example.org)"
check "a procedure that is not there yet is said plainly" grep -q 'there is no procedure for it yet' <<<"$(fenv SQL_HOST=db2.example.org)"
check "the rooms' conversion: written, not released yet, and no path named" \
    eval 'out=$(fenv ROOMS=mux); grep -q "written, not released yet" <<<"$out" && ! grep -q "migrate/" <<<"$out"'
out=$(fenv MUX=1 FEDERATION=off MORE_DOMAINS="b.$D d.$D" POW_DIFFICULTY=7 UPLOAD_PORT=5446 IMAGE=registry.example.org/im/knows:3 CERTS=files SQL_POOL=20 SQL_USER=other)
check "started: what is free changes as ever: a part on, federation, a domain added, limits, a port, an image, the database's user" \
    eval 'grep -q ":compose.mux.yaml" "$fx/compose.env" && line "$fx/compose.env" FEDERATION=off && line "$fx/compose.env" "MORE_DOMAINS=b.$D d.$D" &&
          line "$fx/compose.env" IMAGE=registry.example.org/im/knows:3 && line "$fx/settings.env" EJABBERD_MACRO_POW_DIFFICULTY=7 && ! grep -q "is fixed" <<<"$out" && [ ! -e "$fx/unstarted" ]'
fenv MUX=0 FEDERATION=on PUSH_SERVICE= >/dev/null
check "  and back: the part off again, and no push service" eval '! grep -q compose.mux.yaml "$fx/compose.env" && line "$fx/compose.env" PUSH_SERVICE='
fenv SQL_HOST=db1.example.org SERVER=ejabberd ROOMS=muc MODE=single MORE_DOMAINS="d.$D b.$D" >/dev/null
check "a fixed choice given as it is, is no change" eval '! grep -q "is fixed" <<<"$(fenv SQL_HOST=db1.example.org SERVER=ejabberd ROOMS=muc MODE=single)"'
out=$(fenv SQL_HOST=db2.example.org CONVERTED=1)
check "CONVERTED=1, the one word for all: the operator moved the data, the choice is taken" line "$fx/settings.env" EJABBERD_MACRO_SQL_HOST=db2.example.org
fenv ROOMS=mux CONVERTED=1 >/dev/null
fenv FEDERATION=off PUSH_SERVICE=apushd >/dev/null; fenv FEDERATION= >/dev/null
check "FEDERATION= given empty is not given: a closed server stays closed" line "$fx/compose.env" FEDERATION=off
fenv FEDERATION=on >/dev/null
check "  and FEDERATION=on opens it" eval '! grep -q "^FEDERATION=" "$fx/compose.env"'
check "the part's own fixed choice: a domain's rooms are not taken away (ROOMS_DOMAINS)" \
    grep -q "ROOMS_DOMAINS is fixed once a deployment has started.*the rooms of b.$D" <<<"$(fenv ROOMS_DOMAINS="fx.$D d.$D")"
out=$(mk show DOMAIN=fx.$D)
check "make show lists what is fixed, with its value, and what is free" \
    eval 'grep -q "fixed  *since the first start" <<<"$out" && grep -q "SERVER=ejabberd" <<<"$out" && grep -q "SQL_HOST=db2.example.org" <<<"$out" && grep -q "free  *.*the parts on and off" <<<"$out"'
check "make show without a deployment says which choices are fixed once started" grep -q 'fixed once the deployment has started: DOMAIN, SERVER, ROOMS' <<<"$(mk show)"
# a deployment made before there was a mark has started
mk env DOMAIN=fo.$D IP=192.0.2.8 >/dev/null; rm -f "$t/state/fo.$D/unstarted"
check "a deployment without the mark, as every one made before, counts as started" \
    grep -q 'SERVER is fixed once a deployment has started' <<<"$(mk env DOMAIN=fo.$D IP=192.0.2.8 SERVER=prosody || true)"
mk env DOMAIN=fc.$D IP=192.0.2.8 MODE=cluster NODE=10.0.0.1 SQL_HOST=10.0.0.9 UPLOAD_DIR="$tmp" $K >/dev/null; start fc.$D
check "the server's own fixed choice: the uploads' directory of a cluster" \
    grep -q 'UPLOAD_DIR is fixed once a deployment has started' <<<"$(mkdir -p "$tmp/u2"; mk env DOMAIN=fc.$D IP=192.0.2.8 UPLOAD_DIR="$tmp/u2" || true)"
mk env DOMAIN=fh.$D IP=192.0.2.8 MODE=cluster NODE=10.0.0.1 UPLOAD_DIR="$tmp" MUX=1 $K >/dev/null; start fh.$D
check "a started first host with the bundled database, its state copied to another host: SQL_HOST is the first's address there, and nothing is refused" \
    eval 'out=$(mk env DOMAIN=fh.$D IP=192.0.2.8 NODE=10.0.0.2 SEED=10.0.0.1 SQL_HOST=10.0.0.1 || true); ! grep -q "is fixed" <<<"$out" && line "$t/state/fh.$D/settings.env" EJABBERD_MACRO_SQL_HOST=10.0.0.1 && line "$t/state/fh.$D/compose.env" PARTS_HERE=0'
check "and on that host it is fixed again" grep -q 'SQL_HOST is fixed' <<<"$(mk env DOMAIN=fh.$D IP=192.0.2.8 SQL_HOST=10.0.0.9 || true)"
mk env DOMAIN=fj.$D IP=192.0.2.8 MODE=cluster NODE=10.0.0.1 UPLOAD_DIR="$tmp" $K >/dev/null; start fj.$D
before=$(snap "$t/state/fj.$D")
check "a first host's copied state given another NODE and no SEED would be a second first node: refused, nothing written" \
    eval 'grep -q "NODE=10.0.0.2 is another host than the one this state was made for (10.0.0.1), and no SEED" <<<"$(mk env DOMAIN=fj.$D IP=192.0.2.8 NODE=10.0.0.2 SQL_HOST=10.0.0.1 || true)" && [ "$(snap "$t/state/fj.$D")" = "$before" ]'
check "  and it says what to do when it is this same host whose address changed" \
    grep -q "If it is this same host and its address changed: make down, empty its .database. volume" <<<"$(mk env DOMAIN=fj.$D IP=192.0.2.8 NODE=10.0.0.2 SQL_HOST=10.0.0.1 || true)"
mk env DOMAIN=fk.$D IP=192.0.2.8 MODE=cluster NODE=10.0.0.1 UPLOAD_DIR="$tmp" $K >/dev/null; start fk.$D
check "  with CONVERTED=1 it is taken: the first host under its new address, still the one that runs the parts" \
    eval 'mk env DOMAIN=fk.$D IP=192.0.2.8 NODE=10.0.0.2 CLUSTER="10.0.0.2 10.0.0.3" CONVERTED=1 >/dev/null; line "$t/state/fk.$D/compose.env" NODE=10.0.0.2 && line "$t/state/fk.$D/compose.env" PARTS_HERE=1 && line "$t/state/fk.$D/compose.env" "CLUSTER=10.0.0.2 10.0.0.3"'
check "  and another host is given the first one's new address with CONVERTED=1 (without it, refused)" \
    eval 'e() { mk env DOMAIN=fl.$D IP=192.0.2.8 SQL_HOST=10.0.0.9 SEED=10.0.0.9 CLUSTER="10.0.0.9 10.0.0.3" "$@" || true; }
          mk env DOMAIN=fl.$D IP=192.0.2.8 MODE=cluster NODE=10.0.0.3 SEED=10.0.0.1 SQL_HOST=10.0.0.1 UPLOAD_DIR="$tmp" $K >/dev/null; start fl.$D
          grep -q "SQL_HOST is fixed" <<<"$(e)" && e CONVERTED=1 >/dev/null && line "$t/state/fl.$D/settings.env" EJABBERD_MACRO_SQL_HOST=10.0.0.9 && line "$t/state/fl.$D/settings.env" SEED=10.0.0.9 && line "$t/state/fl.$D/compose.env" PARTS_HERE=0'
check "  with a PostgreSQL of one's own the first host joins the others under its new address, and PARTS_HERE=1 keeps the parts there" \
    eval 'mk env DOMAIN=fm.$D IP=192.0.2.8 MODE=cluster NODE=10.0.0.1 SQL_HOST=10.0.0.50 UPLOAD_DIR="$tmp" $K >/dev/null; start fm.$D
          mk env DOMAIN=fm.$D IP=192.0.2.8 NODE=10.0.0.9 SEED=10.0.0.2 CLUSTER="10.0.0.9 10.0.0.2" PARTS_HERE=1 >/dev/null; line "$t/state/fm.$D/compose.env" NODE=10.0.0.9 && line "$t/state/fm.$D/compose.env" PARTS_HERE=1'
check "another NODE beside a database that is not the first host's is still refused" \
    grep -q 'SQL_HOST is fixed' <<<"$(mk env DOMAIN=fj.$D IP=192.0.2.8 NODE=10.0.0.2 SEED=10.0.0.1 SQL_HOST=10.0.0.9 || true)"
# a cluster whose hosts lost each other: make status and make check say so and fail (cluster.sh, on ejabberdctl's list)
T=$(printf '\t')
whole="ejabberd@ejabberd1${T}true${T}The node ejabberd@ejabberd1 is started. Status: started
ejabberd 26.12 is running in that node${T}0${T}373${T}356${T}none
'ejabberd@10.0.0.2'${T}true${T}The node is started
ejabberd 26.12 is running in that node${T}0${T}1${T}1${T}none"
parted="ejabberd@ejabberd1${T}true${T}The node ejabberd@ejabberd1 is started. Status: started
ejabberd 26.12 is running in that node${T}0${T}373${T}356${T}none
ejabberd@ejabberd2${T}false${T}[]${T}-1${T}-1${T}-1${T}unknown
'ejabberd@10.0.0.3'${T}false${T}[]${T}-1${T}-1${T}-1${T}unknown"
check "a cluster whose node sees every node it knows running: ok, exit 0" \
    eval 'out=$(printf "%s\n" "$whole" | "$root/cluster.sh") && [ "$(grep -c "^ok " <<<"$out")" = 2 ] && grep -q "10.0.0.2 runs" <<<"$out"'
check "a known node that does not run: a WRONG line for each, naming it and both readings, exit 1" \
    eval 'rc=0; out=$(printf "%s\n" "$parted" | "$root/cluster.sh") || rc=$?; [ $rc = 1 ] && [ "$(grep -c "^WRONG " <<<"$out")" = 2 ] &&
          grep -q "the node ejabberd@10.0.0.3 is known .* it is stopped, or the hosts lost each other" <<<"$out"'
mk env DOMAIN=cs.$D IP=192.0.2.8 MODE=cluster NODE=10.0.0.1 SQL_HOST=10.0.0.9 UPLOAD_DIR="$tmp" >/dev/null
printf '#!/bin/sh\ncase "$*" in *list_cluster_detailed*) cat "%s/parted" ;; *) echo "compose $*" ;; esac\n' "$tmp" > "$tmp/compose-stub"; chmod +x "$tmp/compose-stub"
printf '%s\n' "$parted" > "$tmp/parted"
check "make status on such a cluster ends with an error and the line" \
    eval 'rc=0; out=$(mk status DOMAIN=cs.$D COMPOSE="$tmp/compose-stub") || rc=$?; [ $rc != 0 ] && grep -q "^WRONG  the node ejabberd@ejabberd2" <<<"$out"'
printf '#!/bin/sh\n' > "$tmp/no-records"; chmod +x "$tmp/no-records"     # a resolver with no record: DNS is WRONG
check "make check too, and also when DNS is WRONG before it" \
    eval 'rc=0; out=$(DNSQ="$tmp/no-records" PROBE=false FETCH=true mk check DOMAIN=cs.$D IP=192.0.2.8 COMPOSE="$tmp/compose-stub") || rc=$?
          [ $rc != 0 ] && grep -q "^WRONG  A cs" <<<"$out" && [ "$(grep -c "^WRONG  the node" <<<"$out")" = 2 ]'
check "a node that does not answer (an empty list) is WRONG, not ok" \
    eval 'rc=0; out=$("$root/cluster.sh" </dev/null) || rc=$?; [ $rc = 1 ] && grep -q "^WRONG  this host.s node" <<<"$out"'
# failed logins are limited (ejabberd.yml: mod_fail2ban), never for the loopback and the private ranges
check "ejabberd.yml limits failed logins: 20 an address, ten minutes, but for the access rule never_banned (the macro FAIL2BAN_EXEMPT)" \
    eval 'sed -n "/^  mod_fail2ban:/,/^  mod_host_meta:/p" "$root/ejabberd/ejabberd.yml" | tr -s " \n" " " | grep -q "mod_fail2ban: access: FAIL2BAN_EXEMPT c2s_max_auth_failures: 20 c2s_auth_ban_lifetime: 600 " && line "$root/ejabberd/ejabberd.yml" "  FAIL2BAN_EXEMPT: never_banned"'
check "in a cluster everybody is exempt (a balancer gives all clients one address), on a single server not" \
    eval 'line "$t/state/cs.$D/settings.env" EJABBERD_MACRO_FAIL2BAN_EXEMPT=all && ! grep -q FAIL2BAN_EXEMPT "$t/state/plain.$D/settings.env"'
check "the addresses never banned are the loopback and the private ranges; an IPv4 client seen as ::ffff:a.b.c.d falls under its IPv4 range, a public one under none" \
    python3 -c '
import ipaddress, re, sys
t = open(sys.argv[1]).read()
nets = [ipaddress.ip_network(n) for n in re.findall(r"^      - (\S+)$", t[t.index("  private_addresses:"):t.index("## The administrator")], re.M)]
def exempt(a):      # as ejabberd matches: an IPv4 address in IPv6 dress against the IPv4 ranges
    a = ipaddress.ip_address(a); a = getattr(a, "ipv4_mapped", None) or a
    return any(a.version == n.version and a in n for n in nets)
assert len(nets) == 7, nets
for a in "127.0.0.1 ::1 10.89.0.5 ::ffff:10.89.0.5 172.20.1.1 192.168.1.9 ::ffff:192.168.1.9 100.64.3.3 fd00::5".split(): assert exempt(a), a
for a in "203.0.113.7 ::ffff:203.0.113.7 2001:db8::7 172.32.0.1 100.128.0.1 8.8.8.8".split(): assert not exempt(a), a
' "$root/ejabberd/ejabberd.yml"
# DOMAIN and IP are looked at before anything is made of them
for bad in ../x 'Chat.example.org' 'a..example.org' '.example.org' 'example.org.' 'a b.example.org'; do
    check "DOMAIN='$bad' is refused, and no directory is made for it" \
        eval 'grep -q "DOMAIN is a domain in small letters" <<<"$(mk env DOMAIN="$bad" IP=192.0.2.8 || true)" && [ ! -e "$t/state/$bad" ] && [ ! -e "$t/x" ]'
done
for bad in 192.0.2 192.0.2.8.9 2001:db8::7 chat.example.org 300.1.1.1; do
    check "IP=$bad is refused: the public IPv4 address" \
        eval 'grep -q "IP is the server.s public IPv4 address" <<<"$(mk env DOMAIN=ipbad.$D IP=$bad || true)" && [ ! -e "$t/state/ipbad.$D" ]'
done
# the server's image: named by the release's tag, never :latest; kept until another is given
for s in ejabberd prosody openfire; do
    n=anotherim-server$([ $s = ejabberd ] || echo -$s)
    mk env DOMAIN=im-$s.$D IP=192.0.2.8 SERVER=$s >/dev/null
    check "a new deployment with SERVER=$s names the server's image by this tree's version, not :latest" \
        eval 'grep -qE "^IMAGE=registry.example.org/im/$n:(dev|[0-9]{6}\.[0-9]+.*)$" "$t/state/im-$s.$D/compose.env" && ! grep -q "^IMAGE=.*:latest" "$t/state/im-$s.$D/compose.env"'
done
mk env DOMAIN=im-ejabberd.$D IP=192.0.2.8 IMAGE=registry.example.org/im/anotherim-server:20261224.1 >/dev/null
mk env DOMAIN=im-ejabberd.$D IP=192.0.2.8 >/dev/null
check "a deployment keeps the image it names until another is given" line "$t/state/im-ejabberd.$D/compose.env" IMAGE=registry.example.org/im/anotherim-server:20261224.1
out=$(mk env DOMAIN=im-ejabberd.$D IP=192.0.2.8)
check "and make env from a tree of another release says so in a line, with the way to update" \
    grep -q "make env: this tree is registry.example.org/im/anotherim-server:.*, the deployment runs registry.example.org/im/anotherim-server:20261224.1: make env DOMAIN=im-ejabberd.$D IP=... IMAGE=.* and make up DOMAIN=im-ejabberd.$D update it" <<<"$out"
check "make show says the same" grep -q "this tree is .*, the deployment runs registry.example.org/im/anotherim-server:20261224.1: make env" <<<"$(mk show DOMAIN=im-ejabberd.$D)"
# the parts' images and apushd's the same way: kept as named, and said when this tree would take another
mk env DOMAIN=old.$D IP=192.0.2.8 MUX=1 TACKYGRAM=1 MUX_IMAGE=registry.example.org/im/mux:0.2 TACKYGRAM_IMAGE=registry.example.org/im/tackygram:0.6.4 APUSHD_IMAGE=registry.example.org/im/apushd:0.5.2 >/dev/null
out=$(mk env DOMAIN=old.$D IP=192.0.2.8)
check "a deployment keeps the images of MUX, the Telegram gateway and apushd that it names" \
    eval 'line "$t/state/old.$D/compose.env" MUX_IMAGE=registry.example.org/im/mux:0.2 && line "$t/state/old.$D/compose.env" TACKYGRAM_IMAGE=registry.example.org/im/tackygram:0.6.4 && line "$t/state/old.$D/compose.env" APUSHD_IMAGE=registry.example.org/im/apushd:0.5.2'
check "and make env says for each which image this tree would take, with the way to it (a newer one may be a security release)" \
    eval 'grep -q "the group rooms (MUX): the deployment runs registry.example.org/im/mux:0.2, this tree would take registry.example.org/im/mux:0.4.0-rc2: make env DOMAIN=old.$D IP=... MUX_IMAGE=registry.example.org/im/mux:0.4.0-rc2 and make up DOMAIN=old.$D update it" <<<"$out" &&
          grep -q "the Telegram gateway: the deployment runs registry.example.org/im/tackygram:0.6.4, this tree would take registry.example.org/im/tackygram:0.7.0-rc2" <<<"$out" &&
          grep -q "apushd: the deployment runs registry.example.org/im/apushd:0.5.2, this tree would take registry.example.org/im/apushd:0.6.0-rc2" <<<"$out"'
check "make show says the same three" eval 'out=$(mk show DOMAIN=old.$D); [ "$(grep -c "the deployment runs .*, this tree would take" <<<"$out")" = 3 ]'
mk env DOMAIN=old.$D IP=192.0.2.8 MUX_IMAGE=registry.example.org/im/mux:0.4.0-rc2 >/dev/null
check "given the tree's image, the line for it is gone" eval '! grep -q "mux:0.2" <<<"$(mk env DOMAIN=old.$D IP=192.0.2.8)"'
check "a deployment on the tree's own image is told nothing of it" eval '! grep -q "this tree is" <<<"$(mk env DOMAIN=im-prosody.$D IP=192.0.2.8 SERVER=prosody; mk show DOMAIN=im-prosody.$D)"'
# Docker writes its containers' logs without a bound unless told otherwise
printf '#!/bin/sh\n[ "$1" != info ] || { cat "%s"; exit 0; }\nexec "%s" "$@"\n' "$tmp/driver" "$here/compat/engine" > "$tmp/docker-stub"; chmod +x "$tmp/docker-stub"
logs_of() { echo "$1" > "$tmp/driver"; make -C "$t" --no-print-directory -s env DOMAIN=old.$D IP=192.0.2.8 ENGINE="$tmp/docker-stub" >/dev/null 2>&1; cat "$t/state/old.$D/compose.logs.yaml" 2>/dev/null; }
check "on a Docker with its own log, json-file, each service's is \`local\`, which has a bound" \
    eval 'out=$(logs_of json-file); for s in ejabberd apushd postgres mux mux-tls tackygram; do grep -qxF "  $s: {logging: {driver: local}}" <<<"$out" || exit 1; done
          grep -q "^COMPOSE_FILE=compose.yaml:state/old.$D/compose.logs.yaml:" "$t/state/old.$D/compose.env"'
check "another one is left, and the file goes" eval '[ -z "$(logs_of journald)" ] && ! grep -q compose.logs "$t/state/old.$D/compose.env"'
pub() { make -C "$t" --no-print-directory -s publish ENGINE="echo engine-would-run" REGISTRY=registry.example.org/im "$@" 2>&1; }
check "make publish away from a release tag pushes nothing, and says that :latest is not moved" \
    eval 'out=$(pub VERSION=20261224.1-3-gabc || true); grep -q "not at a release tag" <<<"$out" && ! grep -q engine-would-run <<<"$out"'
check "at a release tag it pushes that one name" \
    eval '[ "$(pub VERSION=20261224.1)" = "engine-would-run push registry.example.org/im/anotherim-server:20261224.1" ]'
# Prosody: registration open behind a proof of work, off unless asked for
mk env DOMAIN=pw.$D IP=192.0.2.8 SERVER=prosody MUX=1 >/dev/null
check "SERVER=prosody: no line of the open registration or the proof of work unless given; the guests' is 6" \
    eval '! grep -q "OPEN_REGISTRATION\|POW_DIFFICULTY" "$t/state/pw.$D/settings.env" && line "$t/state/pw.$D/settings.env" ANONYMOUS_POW=6'
mk env DOMAIN=pw.$D IP=192.0.2.8 OPEN_REGISTRATION=1 POW_DIFFICULTY=5 >/dev/null
mk env DOMAIN=pw.$D IP=192.0.2.8 >/dev/null
check "given they are written and kept, and the guests' follows" \
    eval 'line "$t/state/pw.$D/settings.env" OPEN_REGISTRATION=1 && line "$t/state/pw.$D/settings.env" POW_DIFFICULTY=5 && line "$t/state/pw.$D/settings.env" ANONYMOUS_POW=5'
for bad in POW_DIFFICULTY=0 POW_DIFFICULTY=17 OPEN_REGISTRATION=yes; do
    check "$bad is refused there" grep -q "make env: ${bad%%=*} is" <<<"$(mk env DOMAIN=pw.$D IP=192.0.2.8 $bad || true)"
done
for s in ejabberd openfire; do
    check "OPEN_REGISTRATION with SERVER=$s: refused, it is open there" \
        grep -q "OPEN_REGISTRATION is SERVER=prosody's" <<<"$(mk env DOMAIN=pwx.$D IP=192.0.2.8 SERVER=$s OPEN_REGISTRATION=1 || true)"
done
check "the script of the proof of work's page is ejabberd's, byte for byte" python3 - "$root" <<'PY'
import ast, re, sys
patch = open(sys.argv[1] + "/ejabberd/patches/ejabberd/06-captcha-pow-web.patch").read()
lines = re.search(r"\+pow_script\(\) ->\n\+    <<\n(.*?)\+    >>\.\n", patch, re.S).group(1).splitlines()
page = open(sys.argv[1] + "/prosody/modules/mod_captcha_pow/page.lib.lua").read()
sys.exit("".join(ast.literal_eval(l[1:].strip()) for l in lines) != page.split("[==[\n")[1].split("]==]")[0])
PY
check "env.sh, dns.sh, check.sh, show.sh, frame.sh and the Makefile are the repository's, unchanged" \
    eval 'for f in env.sh dns.sh check.sh show.sh frame.sh Makefile; do cmp -s "$root/$f" "$t/$f" || exit 1; done'

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
