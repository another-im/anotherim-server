#!/usr/bin/env bash
# The module packages on the server they are for: ProcessOne's ejabberd
# 26.09-1 .deb installed with apt on Debian trixie (as production runs it,
# but with no systemd in the container: ejabberdctl starts it), then the
# three .debs `make module-deb` built in dist/, then the configuration their
# READMEs ask for added to the package's own default ejabberd.yml.
#
#   tests/module-deb.sh          `make test-module-deb` (after make module-deb)
#
# Checked: each package installs against the installed ejabberd and puts
# its beams into the release's ebin, depending on exactly 26.09-1;
# ejabberd starts with the three modules configured, each loaded
# (ejabberdctl restart_module answers 0, "restarted"); mod_schedule made its
# table in the SQLite file the README's two lines give the server, with the
# release's default single-host SQL schema (no sql_schema_multihost);
# and it works there: the domain advertises the feature, ann's message to bob
# scheduled for now is released, she is told and gets the sent carbon, and
# bob, catching up from his archive, has it from her bare JID. Without the
# SQL lines ejabberd still starts, mod_schedule logs what it needs and the
# domain does not list the feature. Exit status
# 0 when every check holds; KEEP=1 leaves the container behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
PYTHON_IMAGE=${PYTHON_IMAGE:-docker.io/library/python:3.13-slim}
# ejabberd/Dockerfile's pins
DEBIAN_IMAGE=$(sed -n 's/^ARG DEBIAN_IMAGE=//p' "$root/ejabberd/Dockerfile")
DEB_URL=$(sed -n 's/^ARG EJABBERD_DEB_URL=//p' "$root/ejabberd/Dockerfile")
DEB_SHA256=$(sed -n 's/^ARG EJABBERD_DEB_SHA256=//p' "$root/ejabberd/Dockerfile")
DOMAIN=deb.test
NAME=anotherim-server-module-deb-test-$$
fail=0

debs=("$root"/dist/ejabberd-mod-apush_*.deb "$root"/dist/ejabberd-mod-component-iq_*.deb "$root"/dist/ejabberd-mod-schedule_*.deb)
for d in "${debs[@]}"; do
    [ -f "$d" ] || { echo "no $d: make module-deb first"; exit 1; }
done

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: container $NAME"; else
        "$ENGINE" rm -f "$NAME" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

check() {   # check DESCRIPTION COMMAND...
    if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}
has() {
    grep -qxF "$1" <<<"$out"
}
in_box() {
    "$ENGINE" exec "$NAME" sh -c "$1"
}

"$ENGINE" run -d --name "$NAME" -v "$root/dist:/dist:ro,z" "$DEBIAN_IMAGE" sleep infinity >/dev/null
in_box "apt-get update -q >/dev/null && DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends ca-certificates curl >/dev/null \
    && curl -fsSL -o /tmp/ejabberd.deb '$DEB_URL' && echo '$DEB_SHA256  /tmp/ejabberd.deb' | sha256sum -c - >/dev/null \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y -q /tmp/ejabberd.deb >/dev/null 2>&1"
check "ProcessOne's ejabberd 26.09-1 installs" in_box "dpkg -s ejabberd | grep -qx 'Version: 26.09-1'"

out=$(in_box "dpkg -i $(printf '/dist/%s ' "${debs[@]##*/}") 2>&1 && dpkg-query -W -f '\${Package} \${Status}\n' 'ejabberd-mod-*'" || true)
echo "$out" | sed 's/^/      /'
for p in apush component-iq schedule; do
    check "ejabberd-mod-$p installs beside it" has "ejabberd-mod-$p install ok installed"
done
ebin=/opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin
check "the beams are in the release's ebin" \
    in_box "test -f $ebin/mod_apush.beam -a -f $ebin/mod_apush_muc.beam -a -f $ebin/mod_component_iq.beam -a -f $ebin/mod_schedule.beam"
check "the schedule README says what SQL to add" \
    in_box "dpkg-deb -x /dist/ejabberd-mod-schedule_*.deb /tmp/doc && r=/tmp/doc/usr/share/doc/ejabberd-mod-schedule/README \
        && grep -q '^  sql_type: sqlite' \$r && grep -q 'telegram.@HOST@' \$r && grep -q '^mod_schedule 0~' \$r"
check "each depends on exactly ejabberd 26.09-1" \
    in_box "for d in /dist/ejabberd-mod-*.deb; do [ \"\$(dpkg-deb -f \$d Depends)\" = 'ejabberd (= 26.09-1)' ] || exit 1; done"

# The configuration: the package's own default, its host made $DOMAIN, the
# READMEs' lines added (sql at the top level, the modules at the end of
# modules:, which is the file's last section).
in_box "set -e; c=/opt/ejabberd/conf/ejabberd.yml
    sed -i '/^hosts:/{n;s/^  - .*/  - $DOMAIN/}' \$c
    sed -i '1i sql_type: sqlite\nsql_database: /opt/ejabberd/database/ejabberd.sqlite' \$c
    sed -i 's/^  mod_push: {}/  mod_push:\n    notify_on: all\n    include_body: false\n    include_sender: false/' \$c
    printf '%s\n' '  mod_apush:' '    grace_period: 120' '    push_window: 20' '  mod_component_iq: {}' \
        '  mod_schedule:' '    max_horizon: 31536000' '    max_per_chat: 100' '    max_total: 500' \
        '    max_bytes: 262144' '    pass_through:' '      - \"telegram.@HOST@\"' >> \$c
    ! grep -q '^sql_schema_multihost' \$c"
in_box "su -s /bin/sh ejabberd -c '/opt/ejabberd-26.09/bin/ejabberdctl start' >/dev/null 2>&1 || true"
started=no
for _ in $(seq 60); do
    if in_box "su -s /bin/sh ejabberd -c '/opt/ejabberd-26.09/bin/ejabberdctl status' >/dev/null 2>&1"; then started=yes; break; fi
    sleep 1
done
check "ejabberd starts with the three modules configured" [ $started = yes ]
[ $started = yes ] || { in_box "tail -30 /opt/ejabberd/logs/ejabberd.log" || true; exit 1; }
ctl() {
    in_box "su -s /bin/sh ejabberd -c '/opt/ejabberd-26.09/bin/ejabberdctl $*'"
}
for m in mod_apush mod_component_iq mod_schedule; do
    check "$m is loaded" [ "$(ctl restart_module $DOMAIN $m 2>/dev/null | tr -d '[:space:]')" = 0 ]
done
check "no module error in the log" in_box "! grep -E '\\[(error|critical)\\].*mod_(apush|component_iq|schedule)' /opt/ejabberd/logs/ejabberd.log"
check "mod_schedule made its table in the SQLite file" \
    in_box "grep -aq 'CREATE TABLE schedule' /opt/ejabberd/database/ejabberd.sqlite"

ctl register ann $DOMAIN secret-ann >/dev/null
ctl register bob $DOMAIN secret-bob >/dev/null
client() {
    "$ENGINE" run --rm --network "container:$NAME" -v "$here/xmpp-client.py:/c.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /c.py "$@"
}
out=$(client schedule localhost 5223 "ann@$DOMAIN" secret-ann disco "submit:hi:bob@$DOMAIN:0:from the deb" \
    "submit:tg:1@telegram.$DOMAIN:60:x" wait:3 list 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "the domain is a scheduler" grep -q "^disco: yes max-horizon=31536000 " <<<"$out"
check "ann's message is taken and released" [ "$(grep -E '^(submit hi|changed)' <<<"$out" | tr '\n' ,)" = "submit hi: result,changed added hi,changed released hi," ]
check "she gets the sent carbon from her bare JID" has "carbon bob@$DOMAIN from the deb from=ann@$DOMAIN"
check "@HOST@ reached pass_through" has "submit tg: error redirect"
out=$(client recv localhost 5223 "bob@$DOMAIN" secret-bob 1 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "bob has it from ann's bare JID" has "archived ann@$DOMAIN from the deb"

# The README's warning: without the SQL lines ejabberd still starts, the
# module says so and does nothing.
in_box "sed -i '/^sql_type:/d; /^sql_database:/d' /opt/ejabberd/conf/ejabberd.yml"
ctl stop >/dev/null 2>&1 || true
ctl stopped >/dev/null 2>&1 || true	# until the node is gone, so its name is free
ctl start >/dev/null 2>&1 || true
started=no
for _ in $(seq 60); do
    if ctl status >/dev/null 2>&1; then started=yes; break; fi
    sleep 1
done
check "without SQL ejabberd still starts" [ $started = yes ]
check "and the log says what mod_schedule needs" \
    in_box "grep -aq 'mod_schedule needs sql_type sqlite or pgsql on $DOMAIN' /opt/ejabberd/logs/ejabberd.log"
out=$(client schedule localhost 5223 "ann@$DOMAIN" secret-ann disco 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "and the domain no longer lists the feature" grep -q "^disco: no" <<<"$out"
exit "$fail"
