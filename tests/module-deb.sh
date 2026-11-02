#!/usr/bin/env bash
# The module packages on the server they are for: ProcessOne's ejabberd
# 26.09-1 .deb installed with apt on Debian trixie (as production runs it,
# but with no systemd in the container: ejabberdctl starts it), then the
# five .debs `make module-deb` built in dist/, then the configuration their
# READMEs ask for added to the package's own default ejabberd.yml.
#
#   tests/module-deb.sh          `make test-module-deb` (after make module-deb)
#
# Checked: each package installs against the installed ejabberd and puts
# its beams into the release's ebin, depending on exactly 26.09-1;
# ejabberd starts with the five modules configured, each loaded
# (ejabberdctl restart_module answers 0, "restarted"); and mod_schedule
# works there on its default Mnesia backend with no database set up: the
# domain advertises the feature, ann's message to bob scheduled for now is
# released, she is told and gets the sent carbon, and bob, catching up from
# his archive, has it from her bare JID; and mod_client_access lists ann's
# clients to her (hibernated, FAST, push) and revokes them, a live one's
# stream ended, while bob may not ask for hers; and, with passwords
# stored SCRAM'ed and auth_method [asip, mnesia], the release's own mod_sip
# (its beam the ejabberd package's) takes REGISTERs over SIP/TCP from the
# accounts mod_asip lists (tackysip, pbx) and from no other (ann, her
# right password SCRAM'ed: 401), while tackysip's XMPP login is refused.
# Exit status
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

debs=("$root"/dist/ejabberd-mod-apush_*.deb "$root"/dist/ejabberd-mod-component-iq_*.deb "$root"/dist/ejabberd-mod-schedule_*.deb
      "$root"/dist/ejabberd-mod-client-access_*.deb "$root"/dist/ejabberd-mod-asip_*.deb)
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
for p in apush component-iq schedule client-access asip; do
    check "ejabberd-mod-$p installs beside it" has "ejabberd-mod-$p install ok installed"
done
ebin=/opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin
check "the beams are in the release's ebin" \
    in_box "test -f $ebin/mod_apush.beam -a -f $ebin/mod_apush_muc.beam -a -f $ebin/mod_component_iq.beam -a -f $ebin/mod_schedule.beam \
        -a -f $ebin/mod_schedule_mnesia.beam -a -f $ebin/mod_schedule_sql.beam -a -f $ebin/mod_client_access.beam \
        -a -f $ebin/mod_asip.beam -a -f $ebin/ejabberd_auth_asip.beam"
check "mod_sip's beams are still the ejabberd package's" \
    in_box "dpkg -S $ebin/mod_sip.beam $ebin/mod_sip_proxy.beam $ebin/mod_sip_registrar.beam | cut -d: -f1 | sort -u | grep -qx ejabberd"
check "the schedule README has the module's block and no SQL to set up" \
    in_box "dpkg-deb -x /dist/ejabberd-mod-schedule_*.deb /tmp/doc && r=/tmp/doc/usr/share/doc/ejabberd-mod-schedule/README \
        && grep -q '^  mod_schedule:' \$r && grep -q 'telegram.@HOST@' \$r && grep -q '^mod_schedule 0~' \$r \
        && ! grep -q '^  sql_type' \$r"
check "each depends on exactly ejabberd 26.09-1" \
    in_box "for d in /dist/ejabberd-mod-*.deb; do [ \"\$(dpkg-deb -f \$d Depends)\" = 'ejabberd (= 26.09-1)' ] || exit 1; done"

# The configuration: the package's own default, its host made $DOMAIN, the
# READMEs' lines added (the modules at the end of modules:, which is the
# file's last section; the SIP listener, plain TCP here, at the top of
# listen:, and auth_method and the SCRAM'ed store, as production has it,
# after the modules); no SQL.
in_box "set -e; c=/opt/ejabberd/conf/ejabberd.yml
    sed -i '/^hosts:/{n;s/^  - .*/  - $DOMAIN/}' \$c
    sed -i 's/^listen:/listen:\n  -\n    port: 5060\n    ip: \"::\"\n    module: ejabberd_sip/' \$c
    sed -i 's/^  mod_push: {}/  mod_push:\n    notify_on: all\n    include_body: false\n    include_sender: false/' \$c
    printf '%s\n' '  mod_apush:' '    grace_period: 120' '    push_window: 20' '  mod_component_iq: {}' \
        '  mod_schedule:' '    max_horizon: 31536000' '    max_per_chat: 100' '    max_total: 500' \
        '    max_bytes: 262144' '    pass_through:' '      - \"telegram.@HOST@\"' \
        '  mod_auth_fast: {}' '  mod_client_access:' '    keep_for: 30days' '    store_ip: false' \
        '  mod_sip: {}' '  mod_asip:' '    accounts:' '      \"tackysip@$DOMAIN\": \"sip-secret\"' \
        '      \"pbx@$DOMAIN\": \"pbx-secret\"' 'auth_method: [asip, mnesia]' 'auth_password_format: scram' 'auth_stored_password_types: [scram_sha256, scram_sha512]' >> \$c
    ! grep -q '^sql_type' \$c"
in_box "su -s /bin/sh ejabberd -c '/opt/ejabberd-26.09/bin/ejabberdctl start' >/dev/null 2>&1 || true"
started=no
for _ in $(seq 60); do
    if in_box "su -s /bin/sh ejabberd -c '/opt/ejabberd-26.09/bin/ejabberdctl status' >/dev/null 2>&1"; then started=yes; break; fi
    sleep 1
done
check "ejabberd starts with the five modules configured" [ $started = yes ]
[ $started = yes ] || { in_box "tail -30 /opt/ejabberd/logs/ejabberd.log" || true; exit 1; }
ctl() {
    in_box "su -s /bin/sh ejabberd -c '/opt/ejabberd-26.09/bin/ejabberdctl $*'"
}
for m in mod_apush mod_component_iq mod_schedule mod_client_access mod_sip mod_asip; do
    check "$m is loaded" [ "$(ctl restart_module $DOMAIN $m 2>/dev/null | tr -d '[:space:]')" = 0 ]
done
check "no module error in the log" in_box "! grep -E '\\[(error|critical)\\].*mod_(apush|component_iq|schedule|client_access|asip)' /opt/ejabberd/logs/ejabberd.log"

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

out=$(client cam localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" secret-bob 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "her account offers client access management to her" has "disco: yes"
check "her four clients listed, the phone hibernated with a token" \
    has "client phone type=session connected=true auth=fast,password permission=unrestricted state=hibernated ip=yes push=0 resource=yes"
check "the phone revoked: no token, no resumption" \
    [ "$(grep -E '^(revoke phone|phone token|phone resume)' <<<"$out" | cut -d' ' -f1-3 | tr '\n' ,)" = "revoke phone: result,phone token: refused,phone resume: failed," ]
check "the desk revoked, its stream ended" has "desk: stream error policy-violation"
check "bob may not list hers" has "other list: error forbidden"
check "the laptop's token untouched" has "laptop token: accepted"

sip() {
    "$ENGINE" run --rm --network "container:$NAME" -v "$here/sip-client.py:/s.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /s.py register 127.0.0.1 5060 "$@" 2>&1 || true
}
out=$(sip tackysip $DOMAIN sip-secret); echo "$out" | sed 's/^/      /'
check "SIP: tackysip challenged for the domain's realm" has "challenge: 401 realm=$DOMAIN"
check "SIP: tackysip, listed, registers with mod_sip" has "register: 200"
out=$(sip pbx $DOMAIN pbx-secret); echo "$out" | sed 's/^/      /'
check "SIP: pbx, listed, registers" has "register: 200"
out=$(sip pbx $DOMAIN wrong); echo "$out" | sed 's/^/      /'
check "SIP: not with a wrong password" has "register: 401"
out=$(sip ann $DOMAIN secret-ann); echo "$out" | sed 's/^/      /'
check "SIP: ann, not listed, her right password SCRAM'ed: refused" has "register: 401"
out=$(client send localhost 5223 "tackysip@$DOMAIN" sip-secret "ann@$DOMAIN" hi 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "XMPP: tackysip's login refused" [ "$(grep -c '^sent' <<<"$out")" = 0 ]
check "XMPP: refused by mod_asip" in_box "grep -q 'Refusing an XMPP login of tackysip@$DOMAIN' /opt/ejabberd/logs/ejabberd.log"

exit "$fail"
