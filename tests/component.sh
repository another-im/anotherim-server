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
# goes on with one that does; the tree's own scripts are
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
check "PROTOCOLS with matrix: nothing to be had; it says that the gateway is switched off and what replaces it is not there yet" \
    grep -q 'PROTOCOLS: matrix cannot be had with SERVER=ejabberd: the Matrix gateway mod_matrix_gw is switched off, and what replaces it (matrigram) is not available yet' <<<"$out"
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
        eval 'grep -q "MATRIGRAM=1 is not available yet: matrigram, the Matrix gateway, has no released image yet. With an image of your own: MATRIGRAM_IMAGE=" <<<"$out" && [ ! -e "$t/state/mg-$s.$D" ]'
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
assert c[\"domain\"]==sys.argv[2] and c[\"secret\"]==sys.argv[3] and c[\"xmpp\"]==[\"127.0.0.1:\"+sys.argv[4]], c
assert set(c)=={\"domain\",\"secret\",\"xmpp\",\"matrix\"}" "$t/state/mg-$s.$D/matrigram/config.json" mg-$s.$D "$pw" $port'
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
    eval '[ "$(sed -n "s/^compose-would-run .* \(pull\|up\)\( -d\)\{0,1\}$/\1/p" <<<"$out" | xargs)" = "pull up" ]'
mk env DOMAIN=up.$D IP=192.0.2.8 SERVER=prosody FEDERATION=off IMAGE=registry.example.org/im/older-prosody:1 >/dev/null
check "the same with SERVER=prosody" grep -q 'make up: FEDERATION=off is set' <<<"$(up DOMAIN=up.$D)"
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
check "the Openfire plugin's list is the file itself" cmp -s "$root/reserved-names" "$root/openfire/plugin/src/main/resources/reserved-names"
mk env DOMAIN=ro.$D IP=192.0.2.8 SERVER=openfire >/dev/null
check "SERVER=openfire: no line without the file" eval '! grep -q RESERVED "$t/state/ro.$D/settings.env"'
printf '%s\n' root front.desk > "$t/state/ro.$D/reserved-names"
mk env DOMAIN=ro.$D IP=192.0.2.8 SERVER=openfire >/dev/null
check "with it, RESERVED_NAMES is that list" line "$t/state/ro.$D/settings.env" 'RESERVED_NAMES=root front.desk'
check "env.sh, dns.sh, check.sh, show.sh, frame.sh and the Makefile are the repository's, unchanged" \
    eval 'for f in env.sh dns.sh check.sh show.sh frame.sh Makefile; do cmp -s "$root/$f" "$t/$f" || exit 1; done'

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
