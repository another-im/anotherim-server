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
out=$(mk env DOMAIN=aw.$D IP=192.0.2.8 MATRIGRAM=1 || true)
check "matrigram has its place: not available yet, a release of its own" grep -q 'MATRIGRAM=1 is not available yet: matrigram, the Matrix gateway, comes in a release of its own' <<<"$out"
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
check "env.sh, dns.sh, check.sh, show.sh, frame.sh and the Makefile are the repository's, unchanged" \
    eval 'for f in env.sh dns.sh check.sh show.sh frame.sh Makefile; do cmp -s "$root/$f" "$t/$f" || exit 1; done'

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
