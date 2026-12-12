#!/usr/bin/env bash
# The module packages on the server they are for: ProcessOne's ejabberd
# 26.09-1 .deb installed with apt on Debian trixie (as production runs it,
# but with no systemd in the container: ejabberdctl starts it), then the
# seven .debs `make module-deb` built in dist/, then the configuration their
# READMEs ask for added to the package's own default ejabberd.yml.
#
#   tests/module-deb.sh          `make test-module-deb` (after make module-deb)
#
# Checked: each package installs against the installed ejabberd and puts
# its beams into the release's ebin, depending on exactly 26.09-1;
# ejabberd starts with the five modules configured, each loaded
# (ejabberdctl restart_module answers 0, "restarted"); and mod_schedule
# works there on its default Mnesia backend with no database set up: the
# domain advertises the feature (and mod_apush's sealed signals), ann's message to bob scheduled for now is
# released, she is told and gets the sent carbon, and bob, catching up from
# his archive, has it from her bare JID; and mod_client_access lists ann's
# clients to her (hibernated, FAST, push) and revokes them, a live one's
# stream ended, while bob may not ask for hers; mod_tombstones: carol,
# unregistered, may not be registered again, list_tombstones lists her,
# remove_tombstone frees the name; with passwords stored
# SCRAM'ed, mod_asip's registrar takes the PBX's REGISTER over SIP/TCP with
# the digest of peer_password (challenged for the domain's realm; a wrong
# password 401) and no other account's (ann: 403), the release's mod_sip
# not loaded; a guest logs in over SASL and over SASL2 with Bind 2 (with
# its proof of work, without a FAST token) and a SASL2 stream naming no
# account crashes no hook; ejabberd-patch-captcha-pow diverts the release's
# ejabberd_captcha, mod_register_web, mod_muc_room, mod_muc, mod_muc_opt,
# mod_privilege, mod_auth_fast, mod_scram_upgrade, mod_invites_register, mod_pubsub, xmpp_stream_in, the modules built on mod_muc_room.hrl (mod_mam, mod_mam_sql,
# mod_muc_admin, mod_muc_log, mod_muc_rtbl) and the header itself, its
# files (the image's own) survive a reinstall of ejabberd 26.09-1, and
# ejabberd-mod-apush depends on it; a captcha_pow server with no
# captcha_cmd offers rooms the captcha_protected option, a MUC/Sub
# subscribe that passes such a room's challenge is answered and the room
# lives on (the release's mod_muc_room died there), a user who solved the
# CAPTCHA rejoins from a new resource unchallenged (captcha_grace_period),
# an occupant's subscribe is not challenged, mod_muc_admin and mod_mam
# still read the room; an invitation (mod_invites) registers in band with
# no proof of work, as Conversations makes that registration; with mod_privilege loaded and no mod_component_iq,
# a component's payload-less results crash no hook and its plain iqs are
# answered (processone/ejabberd#4651); removing the packages brings the
# release's files back; an upgrade from an older patch package that
# diverted one more file gives that file back to the release and keeps no
# diversion for it; and with FROM_DEBS, the upgrade from production's
# pair each way (below). Exit status
# 0 when every check holds; KEEP=1 leaves the container behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
# ejabberd/deb.Dockerfile's pins
DEBIAN_IMAGE=$(sed -n 's/^ARG DEBIAN_IMAGE=//p' "$root/ejabberd/deb.Dockerfile")
DEB_URL=$(sed -n 's/^ARG EJABBERD_DEB_URL=//p' "$root/ejabberd/deb.Dockerfile")
DEB_SHA256=$(sed -n 's/^ARG EJABBERD_DEB_SHA256=//p' "$root/ejabberd/deb.Dockerfile")
DOMAIN=deb.test
NAME=anotherim-server-module-deb-test-$$

debs=("$root"/dist/ejabberd-mod-apush_*.deb "$root"/dist/ejabberd-mod-component-iq_*.deb "$root"/dist/ejabberd-mod-schedule_*.deb
      "$root"/dist/ejabberd-mod-client-access_*.deb "$root"/dist/ejabberd-mod-guests_*.deb "$root"/dist/ejabberd-mod-tombstones_*.deb
      "$root"/dist/ejabberd-mod-asip_*.deb "$root"/dist/ejabberd-mod-megolm_*.deb "$root"/dist/ejabberd-mod-pep-quota_*.deb
      "$root"/dist/ejabberd-patch-captcha-pow_*.deb)
for d in "${debs[@]}"; do
    [ -f "$d" ] || { echo "no $d: make module-deb first"; exit 1; }
done

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: container $NAME"; else
        "$ENGINE" rm -f "$NAME" >/dev/null 2>&1 || true
    fi
}
on_exit cleanup

in_box() {
    "$ENGINE" exec "$NAME" sh -c "$1"
}

# Bounded: on 2026-11-07 apt-get install looped on "Tried to start delayed
# item ... but failed" in this box, its RSS past 20 GB and millions of
# warnings on stderr; capped, such a loop dies at 4 GB instead (and apt walks
# no table of half a million descriptors).
"$ENGINE" run -d --name "$NAME" --memory 4g --ulimit nofile=1024:4096 -v "$root/dist:/dist:ro,z" "$DEBIAN_IMAGE" sleep infinity >/dev/null
in_box "apt-get update -q >/dev/null && DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends ca-certificates curl >/dev/null \
    && curl -fsSL -o /tmp/ejabberd.deb '$DEB_URL' && echo '$DEB_SHA256  /tmp/ejabberd.deb' | sha256sum -c - >/dev/null \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y -q /tmp/ejabberd.deb >/dev/null 2>&1"
check "ProcessOne's ejabberd 26.09-1 installs" in_box "dpkg -s ejabberd | grep -qx 'Version: 26.09-1'"

out=$(in_box "dpkg -i $(printf '/dist/%s ' "${debs[@]##*/}") 2>&1 && dpkg-query -W -f '\${Package} \${Status}\n' 'ejabberd-mod-*' 'ejabberd-patch-*'" || true)
echo "$out" | sed 's/^/      /'
for p in apush component-iq schedule client-access guests tombstones asip megolm pep-quota; do
    check "ejabberd-mod-$p installs beside it" has "ejabberd-mod-$p install ok installed"
done
ebin=/opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin
check "ejabberd-patch-captcha-pow installs over it" has "ejabberd-patch-captcha-pow install ok installed"
patch_deb=$(ls "$root"/dist/ejabberd-patch-captcha-pow_*.deb); patch_deb=/dist/${patch_deb##*/}
patch_files="ejabberd_captcha mod_register_web mod_muc_room mod_muc mod_muc_opt mod_privilege ejabberd_auth_anonymous mod_register mod_last mod_mam mod_mam_sql mod_muc_admin mod_muc_log mod_muc_rtbl mod_stream_mgmt ejabberd_config ejabberd_option ejabberd_options ejabberd_options_doc mod_auth_fast mod_scram_upgrade mod_roster ejabberd_c2s mod_blocking mod_carboncopy mod_invites_register mod_pubsub"
xmpp_ebin=/opt/ejabberd-26.09/lib/xmpp-1.13.5/ebin
xmpp_files="xmpp xmpp_config xmpp_sasl_anonymous xmpp_stream_in"
check "the patch package carries the twenty-seven beams, the header and the xmpp library's four" \
    in_box "c=\$(dpkg-deb -c $patch_deb | grep -E '\\.(beam|hrl)\$' | sed 's|.*/||' | sort | tr '\\n' ' '); \
        [ \"\$c\" = \"\$({ for m in $patch_files $xmpp_files; do echo \$m.beam; done; echo mod_muc_room.hrl; } | sort | tr '\\n' ' ')\" ] \
        && dpkg-deb -c $patch_deb | grep -q ' \\.$xmpp_ebin/xmpp_sasl_anonymous\\.beam\$'"
check "the release's thirty-two files are diverted to .distrib" \
    in_box "[ \"\$(dpkg-divert --list ejabberd-patch-captcha-pow | grep -c '\\.distrib by ejabberd-patch-captcha-pow')\" = 32 ] \
        && for m in $patch_files; do test -f $ebin/\$m.beam.distrib || exit 1; done \
        && for m in $xmpp_files; do test -f $xmpp_ebin/\$m.beam.distrib || exit 1; done \
        && test -f ${ebin%/ebin}/include/mod_muc_room.hrl.distrib && grep -q captcha_passed ${ebin%/ebin}/include/mod_muc_room.hrl"
check "ejabberd-mod-apush depends on it, it breaks an older one" \
    in_box "dpkg-deb -f /dist/ejabberd-mod-apush_*.deb Depends | grep -q 'ejabberd-patch-captcha-pow (>= ' \
        && dpkg-deb -f $patch_deb Breaks | grep -q '^ejabberd-mod-apush (<< '"
# Both keyed on the last change of the header (#4659's #state{}, the build
# 0~20261118.091648), not on either package's version: production's pair
# (patch 0~20261118.091648.7bd3e7f, apush 0~20261118.141515.7bd3e7f) takes
# either new package alone, while the apush of before #4659 (075657) is
# still refused.
check "the Breaks and the Depends name the header's change, which production's pair passes" \
    in_box "b=\$(dpkg-deb -f $patch_deb Breaks | sed -n 's/^ejabberd-mod-apush (<< \\(.*\\))\$/\\1/p') \
        && d=\$(dpkg-deb -f /dist/ejabberd-mod-apush_*.deb Depends | sed -n 's/.*ejabberd-patch-captcha-pow (>= \\([^)]*\\)).*/\\1/p') \
        && [ \"\$b\" = \"\$d\" ] && dpkg --compare-versions \"\$b\" ge 0~20261118.091648 \
        && dpkg --compare-versions 0~20261118.141515.7bd3e7f+ejabberd26.09 ge \"\$b\" \
        && dpkg --compare-versions 0~20261118.091648.7bd3e7f+ejabberd26.09 ge \"\$d\" \
        && dpkg --compare-versions 0~20261118.075657.ae9f194+ejabberd26.09 lt \"\$b\""
patched() {   # the patched ejabberd_captcha and mod_muc_room are the ones in the ebin
    in_box "grep -q 'solve the proof of work' $ebin/ejabberd_captcha.beam \
        && ! cmp -s $ebin/mod_muc_room.beam $ebin/mod_muc_room.beam.distrib"
}
check "the patched ejabberd_captcha and mod_muc_room are in place" patched
in_box "DEBIAN_FRONTEND=noninteractive apt-get install -y -q --reinstall /tmp/ejabberd.deb >/dev/null 2>&1"
check "a reinstall of ejabberd 26.09-1 leaves it in place" patched
check "the beams are in the release's ebin" \
    in_box "test -f $ebin/mod_apush.beam -a -f $ebin/mod_apush_muc.beam -a -f $ebin/mod_component_iq.beam -a -f $ebin/mod_schedule.beam \
        -a -f $ebin/mod_schedule_mnesia.beam -a -f $ebin/mod_schedule_sql.beam -a -f $ebin/mod_client_access.beam -a -f $ebin/mod_guests.beam \
        -a -f $ebin/mod_tombstones.beam -a -f $ebin/mod_tombstones_mnesia.beam -a -f $ebin/mod_tombstones_sql.beam \
        -a -f $ebin/mod_asip.beam -a -f $ebin/mod_asip_call.beam -a -f $ebin/mod_asip_registrar.beam \
        -a -f $ebin/mod_asip_opt.beam -a -f $ebin/mod_asip_sdp.beam -a -f $ebin/mod_asip_jingle.beam \
        -a -f $ebin/mod_megolm.beam -a -f $ebin/mod_pep_quota.beam"
check "mod_sip's beams are still the ejabberd package's" \
    in_box "dpkg -S $ebin/mod_sip.beam $ebin/mod_sip_proxy.beam $ebin/mod_sip_registrar.beam | cut -d: -f1 | sort -u | grep -qx ejabberd"
check "the schedule README has the module's block and no SQL to set up" \
    in_box "dpkg-deb -x /dist/ejabberd-mod-schedule_*.deb /tmp/doc && r=/tmp/doc/usr/share/doc/ejabberd-mod-schedule/README \
        && grep -q '^  mod_schedule:' \$r && grep -q 'telegram.@HOST@' \$r && grep -q '^mod_schedule 0~' \$r \
        && ! grep -q '^  sql_type' \$r"
check "each depends on exactly ejabberd 26.09-1" \
    in_box "for d in /dist/ejabberd-mod-*.deb /dist/ejabberd-patch-*.deb; do dpkg-deb -f \$d Depends | grep -Eqx 'ejabberd \\(= 26\\.09-1\\)(, ejabberd-patch-captcha-pow \\(>= [^)]+\\)|, ejabberd-mod-megolm \\(= [^)]+\\))?' || exit 1; done"
# The version: the module's last commit's date and time, then the hash, so
# two builds of one day sort by time and not by the hash's text (production
# has ejabberd-patch-captcha-pow 0~20261117.1d9f6f6, which the new form passes).
check "each version is 0~date.time.hash+ejabberd26.09, a later time sorting after" \
    in_box "for d in $(printf '/dist/%s ' "${debs[@]##*/}"); do dpkg-deb -f \$d Version | grep -Eqx '0~[0-9]{8}\.[0-9]{6}\.[0-9a-f]{7,}(\.dirty)?\+ejabberd26\.09' || exit 1; done \
        && dpkg --compare-versions 0~20261117.045805.1d9f6f6+ejabberd26.09 gt 0~20261117.043901.b4b50f2+ejabberd26.09 \
        && dpkg --compare-versions 0~20261117.000001.fffffff+ejabberd26.09 gt 0~20261116.235959.1111111+ejabberd26.09 \
        && dpkg --compare-versions \$(dpkg-deb -f /dist/ejabberd-patch-captcha-pow_*.deb Version) gt 0~20261117.1d9f6f6+ejabberd26.09"

# The configuration: the package's own default, its host made $DOMAIN, the
# READMEs' lines added (the modules at the end of modules:, which is the
# file's last section; the SIP listener, plain TCP here, at the top of
# listen:, and auth_method and the SCRAM'ed store, as production has it,
# after the modules); no SQL.
in_box "set -e; c=/opt/ejabberd/conf/ejabberd.yml
    sed -i '/^hosts:/{n;s/^  - .*/  - $DOMAIN/}' \$c
    sed -i 's/^listen:/listen:\n  -\n    port: 5060\n    ip: \"::\"\n    module: ejabberd_sip/' \$c
    grep -qx '      /captcha: ejabberd_captcha' \$c
    sed -i 's|^      /captcha: ejabberd_captcha\$|&\n      /register: mod_register_web|' \$c
    sed -i 's/^  mod_push: {}/  mod_push:\n    notify_on: all\n    include_body: false\n    include_sender: false/' \$c
    printf '%s\n' '  mod_apush:' '    grace_period: 120' '    push_window: 20' '  mod_component_iq: {}' \
        '  mod_schedule:' '    max_horizon: 31536000' '    max_per_chat: 100' '    max_total: 500' \
        '    max_bytes: 262144' '    pass_through:' '      - \"telegram.@HOST@\"' \
        '  mod_auth_fast: {}' '  mod_scram_upgrade: {}' '  mod_client_access:' '    keep_for: 30days' '    store_ip: false' \
        '  mod_guests:' '    services: [conference.@HOST@]' '  mod_tombstones: {}' \
        '  mod_asip:' '    peer_password: \"pbx-secret\"' '  mod_megolm: {}' '  mod_pep_quota: {}' '  mod_register_web: {}' \
        'auth_password_format: scram' 'auth_stored_password_types: [scram_sha256, scram_sha512]' >> \$c
    printf '%s\n' 'captcha_pow: 1' 'auth_method: [mnesia, anonymous]' 'anonymous_protocol: sasl_anon' \
        'anonymous_username:' '  prefix: guest-' '  hex: 16' >> \$c
    ! grep -q '^sql_type' \$c"
in_box "su -s /bin/sh ejabberd -c '/opt/ejabberd-26.09/bin/ejabberdctl start' >/dev/null 2>&1 || true"
started=no
for _ in $(seq 60); do
    if in_box "su -s /bin/sh ejabberd -c '/opt/ejabberd-26.09/bin/ejabberdctl status' >/dev/null 2>&1"; then started=yes; break; fi
    sleep 1
done
check "ejabberd starts with the seven modules configured" [ $started = yes ]
[ $started = yes ] || { in_box "tail -30 /opt/ejabberd/logs/ejabberd.log" || true; exit 1; }
ctl() {
    in_box "su -s /bin/sh ejabberd -c '/opt/ejabberd-26.09/bin/ejabberdctl $*'"
}
for m in mod_apush mod_component_iq mod_schedule mod_client_access mod_guests mod_tombstones mod_asip mod_megolm mod_pep_quota; do
    check "$m is loaded" [ "$(ctl restart_module $DOMAIN $m 2>/dev/null | tr -d '[:space:]')" = 0 ]
done
check "no module error in the log" in_box "! grep -E '\\[(error|critical)\\].*mod_(apush|component_iq|schedule|client_access|guests|tombstones|asip|megolm|pep_quota)' /opt/ejabberd/logs/ejabberd.log"

ctl register ann $DOMAIN secret-ann >/dev/null
ctl register bob $DOMAIN secret-bob >/dev/null
ctl register carl $DOMAIN secret-carl >/dev/null
# the guests' names (anonymous_username, the patch package's xmpp library
# half) and mod_guests refusing an account of that prefix
client mucroom localhost 5223 "ann@$DOMAIN" secret-ann "lobby@conference.$DOMAIN" ann >/dev/null 2>&1 || true
out=$(client guest localhost 5223 $DOMAIN "ann@$DOMAIN" "lobby@conference.$DOMAIN" - 0 plain 2>&1 || true)
echo "$out" | grep -E '^(sasl1|pow|guest|anonymous):' | sed 's/^/      /'
check "a guest (SASL ANONYMOUS, its proof of work) gets guest-<16 hex>" grep -qE "^guest: guest-[0-9a-f]{16}@$DOMAIN\$" <<<"$out"
out=$(client anon2 localhost 5223 $DOMAIN nopow 2>&1 || true)
check "over SASL2 (xmpp_stream_in of the patch package) no guest without the proof of work" \
    has "anonymous2: refused not-authorized (proof of work required)"
out=$(client anon2 localhost 5223 $DOMAIN pow 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "with it a guest-<16 hex> logs in over SASL2 (offered the mechanisms of SASL), bound by Bind 2, and gets no FAST token" \
    eval 'sasl2=$(sed -n "s/^sasl2: //p" <<<"$out"); [ -n "$sasl2" ] && has "sasl1: $sasl2" && grep -qw ANONYMOUS <<<"$sasl2" && has "fast offered: no" && grep -qE "^guest: guest-[0-9a-f]{16}@$DOMAIN/" <<<"$out" && has "bind2: bound" && has "token: none"'
out=$(client nouser2 localhost 5223 "ann@$DOMAIN" secret-ann 2>&1 || true)
check "an account logs in over SASL2 on a stream that names no user (as Gajim)" \
    eval 'grep -qE "^nouser2: accepted ann@$DOMAIN/" <<<"$out" && has "bind2: bound"'
out=$(client nouser2 localhost 5223 "ann@$DOMAIN" wrong-ann 2>&1 || true)
check "and a wrong password is refused there" grep -q "^nouser2: refused" <<<"$out"
out=$(client sasl2offer localhost 5223 "nobody@$DOMAIN" 2>&1 || true)
check "a SASL2 stream naming no account crashes no hook (mod_scram_upgrade)" \
    eval 'grep -q "^sasl2: " <<<"$out" && in_box "! grep -h c2s_inline_features /opt/ejabberd/logs/error.log /opt/ejabberd/logs/ejabberd.log"'
check "ejabberdctl register refuses a guest- name (mod_guests)" \
    eval '! ctl register guest-dave $DOMAIN secret-g >/dev/null 2>&1 && ! ctl check_account guest-dave $DOMAIN >/dev/null 2>&1' 
out=$(client schedule localhost 5223 "ann@$DOMAIN" secret-ann disco "submit:hi:bob@$DOMAIN:0:from the deb" \
    "submit:tg:1@telegram.$DOMAIN:60:x" wait:3 list 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "the domain is a scheduler" grep -q "^disco: yes max-horizon=31536000 " <<<"$out"
check "the domain names mod_apush's sealed signals" grep -q "^sealed-signals: yes$" <<<"$out"
check "ann's message is taken and released" [ "$(grep -E '^(submit hi|changed)' <<<"$out" | tr '\n' ,)" = "submit hi: result,changed added hi,changed released hi," ]
check "she gets the sent carbon from her bare JID" has "carbon bob@$DOMAIN from the deb from=ann@$DOMAIN"
check "@HOST@ reached pass_through" has "submit tg: error redirect"
out=$(client recv localhost 5223 "bob@$DOMAIN" secret-bob 1 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "bob has it from ann's bare JID" has "archived ann@$DOMAIN from the deb"
# XEP-0191 (ejabberd-blocking-error.patch, ejabberd-blocked-not-archived.patch)
out=$(client blocked localhost 5223 "carl@$DOMAIN" secret-carl "eve@$DOMAIN" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "a message and a presence to a blocked JID bounce with XEP-0191's <blocked/>" \
    eval 'has "error: not-acceptable blocked=yes" && has "presence error: blocked=yes"'
check "and is neither carboned to the other device nor archived" eval 'has "carbon: no" && has "archived: 0"'
# SCRAM over the WebSocket of ProcessOne's configuration (/ws on 5443),
# which offers no channel binding: the gs2 flag n logs in, y (the client
# can bind) is refused as a downgrade there too, as the release does on
# every listener. Taking y there let a man in the middle that strips -PLUS
# on 5222 bridge the exchange to the WebSocket (processone/xmpp#123), and
# xmpp-scram-gs2-y.patch, which did, was dropped on 2026-11-30.
out=$( (client wsscram localhost 5443 ws "ann@$DOMAIN" secret-ann n; client wsscram localhost 5443 ws "ann@$DOMAIN" secret-ann y) 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "SCRAM over a WebSocket takes the gs2 flag n and refuses y (no downgrade bridge)" \
    eval 'has "wsscram n: success" && grep -q "^wsscram y: failure " <<<"$out"'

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

ctl register carol $DOMAIN secret-carol >/dev/null
ctl unregister carol $DOMAIN >/dev/null
out=$(ctl register carol $DOMAIN secret-carol 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "carol, unregistered, may not be registered again" grep -q "Can't register user carol@$DOMAIN .*Not allowed" <<<"$out"
out=$(ctl list_tombstones $DOMAIN 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "list_tombstones lists her" grep -qE "^carol"$'\t'"20[0-9-]{8}T" <<<"$out"
out=$(ctl remove_tombstone carol $DOMAIN 2>&1 || true)
check "remove_tombstone frees the name" grep -qxF "Tombstone of carol@$DOMAIN removed" <<<"$out"
out=$(ctl register carol $DOMAIN secret-carol 2>&1 || true)
check "and she registers again" grep -q "successfully registered" <<<"$out"

sip() {
    "$ENGINE" run --rm --network "container:$NAME" -v "$here/sip-client.py:/s.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /s.py register 127.0.0.1 5060 "$@" 2>&1 || true
}
out=$(sip pbx $DOMAIN pbx-secret); echo "$out" | sed 's/^/      /'
check "SIP: the PBX challenged for the domain's realm" has "challenge: 401 realm=$DOMAIN"
check "SIP: the PBX registers with mod_asip" has "register: 200"
out=$(sip pbx $DOMAIN wrong); echo "$out" | sed 's/^/      /'
check "SIP: not with a wrong password" has "register: 401"
out=$(sip ann $DOMAIN secret-ann); echo "$out" | sed 's/^/      /'
check "SIP: ann, an XMPP account and not the peer: refused" has "register: 403"
check "mod_sip is not loaded" [ "$(ctl restart_module $DOMAIN mod_sip 2>/dev/null | tr -d '[:space:]')" != 0 ]
# captcha_pow alone (the package's own default config has no captcha_cmd):
# ann makes a captcha-protected room, bob's join is challenged with the
# proof of work alone, solved and answered to the room, and he is in; carl,
# no member, subscribes (MUC/Sub) instead, is challenged the same way and
# answered, and the room still echoes ann afterwards
out=$(client powroom localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" secret-bob "pow@conference.$DOMAIN" \
    "carl@$DOMAIN" secret-carl 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "with captcha_pow alone a room can be made captcha-protected" has "option: yes"
check "a join is challenged with the proof of work alone" has "challenge: FORM_TYPE,from,challenge,sid,SHA-256"
check "the solved proof is accepted by the room" has "answer: result"
check "and bob is in" has "joined: yes"
check "a subscribe is challenged with the proof of work too" has "subscribe challenge: FORM_TYPE,from,challenge,sid,SHA-256"
check "the subscribe's solved proof is accepted" has "subscribe answer: result"
check "the subscribe is answered once it passed" has "subscribed: result"
check "and the room lives on" has "room alive: yes"
check "the joiner comes back on a new resource" has "rejoin resource: new"
check "and rejoins with no new challenge (captcha_grace_period)" has "rejoin challenge: none (joined)"
check "an occupant's subscribe is not challenged" has "occupant subscribe challenge: none"
check "and is answered" has "occupant subscribed: result"
check "the subscriber joins from a new resource unchallenged" has "subscriber join challenge: none (joined)"
check "and the room lives on after them" has "room alive after: yes"
out=$(ctl get_room_occupants_number pow conference.$DOMAIN 2>&1 || true)
echo "$out" | sed 's/^/      occupants: /'
check "mod_muc_admin (rebuilt on the header) reads the room's state: its occupants counted" grep -Eqx '[0-9]+' <<<"$(tail -1 <<<"$out" | tr -d '[:space:]')"
out=$(ctl get_room_options pow conference.$DOMAIN 2>&1 || true)
echo "$out" | sed 's/^/      options: /'
check "and its options" grep -q 'captcha_protected.*true' <<<"$out"
# (a room emptied stops with an [info] "Stopping MUC room": the guests' lobby above)
check "no room crash in the log" in_box "! grep -h 'mod_muc_room.*terminat\|function_clause\|badrecord' /opt/ejabberd/logs/error.log /opt/ejabberd/logs/ejabberd.log | grep -qv 'Stopping MUC room'"

# The proof of work solved in a web browser (ejabberd-captcha-pow-web.patch),
# at production's difficulty (6 hex digits): the challenge's page on
# ProcessOne's own 5443 listener (/captcha: ejabberd_captcha, the auto URL),
# opened by Playwright's Chromium (tests/captcha/), whose only solver is the
# page's script. Two ways through a captcha-protected room: dave's client
# shows no form (Conversations, Dino: the body's link), the page sends the
# answer and he is in; gina's shows the form (Gajim: its instructions'
# link), she pastes the answer the page shows and her client answers in
# band. The counter sent again is refused, as is a wrong one (and carl's
# join with it). In-band registration: hank's client shows the form and
# its instructions' link, pastes the page's answer and is registered.
# mod_register_web with captcha_pow alone registers erin2 through its
# page's proof of work and refuses a POST without one. Then
# mod_block_strangers with its CAPTCHA: frank, a stranger to ann, asks for
# her presence; the request reaches her once frank's page is solved.
BROWSER_IMAGE=${BROWSER_IMAGE:-localhost/anotherim-captcha-browser:1}
has_in() {   # has_in TEXT LINE...: TEXT holds each LINE, whole
    local t=$1 l; shift
    for l; do grep -qxF "$l" <<<"$t" || return 1; done
}
"$ENGINE" image exists "$BROWSER_IMAGE" 2>/dev/null \
    || "$ENGINE" build -q -t "$BROWSER_IMAGE" -f "$here/captcha/browser.Dockerfile" "$here/captcha" >/dev/null
browser() {
    "$ENGINE" run --rm --network "container:$NAME" --memory 2g -e "HOSTS=MAP $DOMAIN 127.0.0.1" \
        -v "$here/captcha/solve.mjs:/opt/pw/solve.mjs:ro,Z" "$BROWSER_IMAGE" node /opt/pw/solve.mjs "$@" 2>&1 || true
}
# url_in FILE PREFIX: the challenge page's URL on FILE's line starting with PREFIX (30 s)
url_in() {
    local u
    for _ in $(seq 60); do
        u=$(sed -n "s|^$2.*\\(https://[^ ]*/captcha/[A-Za-z0-9]*\\).*|\\1|p" "$1" | head -1)
        [ -n "$u" ] && { echo "$u"; return; }
        sleep 0.5
    done
    echo none
}
post_counter() {   # post_counter URL COUNTER: the HTTP status of the counter sent to URL
    in_box "curl -sk -o /dev/null -w '%{http_code}' --resolve $DOMAIN:5443:127.0.0.1 --data-urlencode counter=$2 '$1'"
}
# stdin_client OUT FIFO ARGS...: xmpp-client.py ARGS... in the background, its
# stdin read from FIFO (opened for writing as fd 3 here), its output in OUT
stdin_client() {
    local o=$1 f=$2; shift 2
    "$ENGINE" run --rm -i --network "container:$NAME" -v "$here/xmpp-client.py:/c.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /c.py "$@" <"$f" >"$o" 2>&1 &
    cpid=$!
    exec 3>"$f"
}
in_box "set -e; c=/opt/ejabberd/conf/ejabberd.yml; sed -i 's/^captcha_pow: 1\$/captcha_pow: 6/' \$c
    grep -qx '    ip_access: trusted_network' \$c
    sed -i 's/^    ip_access: trusted_network\$/&\n    captcha_protected: true/' \$c
    echo 'registration_timeout: infinity' >> \$c"
ctl reload_config >/dev/null
for u in dave frank gina; do ctl register $u $DOMAIN secret-$u >/dev/null; done
web=$(mktemp); fifo=$(mktemp -u); mkfifo "$fifo"
client webroom localhost 5223 "ann@$DOMAIN" secret-ann "dave@$DOMAIN" secret-dave "web@conference.$DOMAIN" >"$web" 2>&1 &
cpid=$!
url=$(url_in "$web" "body url: ")
out=$(browser page "$url" phone send); echo "$out" | sed 's/^/      /'
wait $cpid || true
out2=$(cat "$web"); echo "$out2" | sed 's/^/      /'
check "the room's challenge with captcha_pow alone names its page: body, OOB and the form's instructions" \
    eval 'grep -qE "^body url: https://$DOMAIN:5443/captcha/[A-Za-z0-9]+\$" <<<"$out2" && has_in "$out2" "oob: $url" "fields: FORM_TYPE,from,challenge,sid,SHA-256" && grep -q "^instructions: .*$url" <<<"$out2"'
check "a phone's browser runs the page's script, in a secure context with WebCrypto, nothing refused by the policy" \
    eval 'has "secure context: yes" "webcrypto: yes" "csp violations: 0" && ! grep -q "needs JavaScript" <<<"$out"'
check "the page shows the answer (the occupant JID and the counter) and offers to send it" \
    eval 'grep -qE "^shown: web@conference\\.$DOMAIN/joiner[0-9]+\$" <<<"$out" && has "send button: yes"'
check "sent from the page, the counter is taken (a client that shows no form: Conversations, Dino)" \
    eval 'grep -qE "^posted: counter=[0-9]+\$" <<<"$out" && grep -q "^answer: 200 The CAPTCHA is valid" <<<"$out"'
check "and dave is in the room" has_in "$out2" "joined: yes"
counter=$(sed -n 's/^posted: counter=//p' <<<"$out")
check "the same counter again is refused: the challenge is gone (404)" [ "$(post_counter "$url" "$counter")" = 404 ]
stdin_client "$web" "$fifo" webroom localhost 5223 "ann@$DOMAIN" secret-ann "gina@$DOMAIN" secret-gina "web3@conference.$DOMAIN" paste
url=$(url_in "$web" "instructions: ")
out=$(browser page "$url"); echo "$out" | sed 's/^/      /'
sed -n 's/^shown: //p' <<<"$out" >&3; exec 3>&-
wait $cpid || true
out2=$(cat "$web"); echo "$out2" | sed 's/^/      /'
check "the answer shown on the page of the form's instructions, pasted into the form, answers in band (Gajim)" \
    eval 'grep -qE "^shown: web3@conference\\.$DOMAIN/joiner[0-9]+\$" <<<"$out" && has_in "$out2" "answer: result" "joined: yes"'
client webroom localhost 5223 "ann@$DOMAIN" secret-ann "carl@$DOMAIN" secret-carl "web2@conference.$DOMAIN" >"$web" 2>&1 &
cpid=$!
url=$(url_in "$web" "body url: ")
check "a wrong counter is refused (401)" [ "$(post_counter "$url" 1)" = 401 ]
wait $cpid || true
check "and carl's join with it, not-authorized" has_in "$(cat "$web")" "join error: not-authorized"
check "after which the page is gone (404)" [ "$(post_counter "$url" 1)" = 404 ]
stdin_client "$web" "$fifo" webregister localhost 5223 $DOMAIN hank secret-hank-pw
url=$(url_in "$web" "form instructions: ")
out=$(browser page "$url"); echo "$out" | sed 's/^/      /'
sed -n 's/^shown: //p' <<<"$out" >&3; exec 3>&-
wait $cpid || true
out2=$(cat "$web"); echo "$out2" | sed 's/^/      /'
check "the in-band registration form names the page in its instructions, which shows the answer and sends nothing" \
    eval 'grep -q "^form instructions: .*https://$DOMAIN:5443/captcha/" <<<"$out2" && grep -qE "^shown: $DOMAIN[0-9]+\$" <<<"$out" && has "send button: no"'
check "the answer pasted into the form registers hank (Gajim, Dino)" \
    eval 'has_in "$out2" "register hank: result" && ctl check_account hank $DOMAIN'
out=$(browser register "https://$DOMAIN:5443/register/new/" erin2 secret-erin2-pw); echo "$out" | sed 's/^/      /'
check "mod_register_web with captcha_pow alone: the form waits for its proof of work and registers" \
    eval 'grep -qE "^posted: counter=[0-9]+\$" <<<"$out" && has "register: 200 Your XMPP account was successfully registered." "csp violations: 0"'
check "erin2 exists" ctl check_account erin2 $DOMAIN
check "a POST without the proof of work registers nobody" \
    eval '[ "$(in_box "curl -sk -o /dev/null -w %{http_code} --resolve $DOMAIN:5443:127.0.0.1 --data username=nopow --data host=$DOMAIN --data password=secret-nopow --data password2=secret-nopow https://$DOMAIN:5443/register/new/")" = 404 ] && ! ctl check_account nopow $DOMAIN >/dev/null 2>&1'
# Invitations (XEP-0401, XEP-0445) with the same captcha_pow 6 and
# captcha_protected (ejabberd-invite-preauth-captcha.patch): the release's
# mod_invites, an invitation made with ejabberdctl generate_invite, and
# the registration Conversations 2.21.5 makes with it (xmpp-client.py
# invitereg): the token in a <preauth/>, the register get, which must be
# the plain <username/> and <password/> (the client gives up on any data
# form without an ocr field), their set. The token then used is refused;
# without one the form still asks for the proof of work.
in_box "sed -i 's/^modules:\$/modules:\n  mod_invites:\n    access_create_account: local/' /opt/ejabberd/conf/ejabberd.yml"
ctl reload_config >/dev/null
check "mod_invites is loaded" [ "$(ctl restart_module $DOMAIN mod_invites 2>/dev/null | tr -d '[:space:]')" = 0 ]
token=$(ctl generate_invite $DOMAIN 2>/dev/null | sed -n 's/.*preauth=\([A-Za-z0-9_-]*\).*/\1/p' | head -1)
check "ejabberdctl generate_invite makes an invitation" [ -n "$token" ]
out=$(client invitereg localhost 5223 $DOMAIN ivan secret-ivan-pw "$token" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "the stream offers in-band registration and the invitation's (urn:xmpp:ibr-token:0)" \
    has "features: register=yes ibr-token=yes"
check "the token is taken and the register form is the plain one, no proof of work (Conversations)" \
    has "preauth: result" "form: plain"
check "the plain set registers ivan" eval 'has "register ivan: result" && ctl check_account ivan $DOMAIN'
out=$(client invitereg localhost 5223 $DOMAIN ivan2 secret-ivan-pw "$token" 2>&1 || true)
check "the used token is refused (item-not-found)" has "register ivan2: invalid token"
out=$(client invitereg localhost 5223 $DOMAIN ivan3 secret-ivan-pw - 2>&1 || true)
check "without a token the form still asks for the proof of work" \
    has "form: data form FORM_TYPE,username,password,from,challenge,sid,SHA-256 (Missing OCR form field)"
token=$(ctl generate_invite_with_username nina $DOMAIN 2>/dev/null | sed -n 's/.*preauth=\([A-Za-z0-9_-]*\).*/\1/p' | head -1)
out=$(client invitereg localhost 5223 $DOMAIN nina secret-nina-pw "$token" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "an invitation for a name fills it in and registers it" \
    eval 'has "form: plain username=nina" "register nina: result" && ctl check_account nina $DOMAIN'
check "no error of the invitations in the log" \
    in_box "! grep -hE '\\[(error|critical)\\].*(mod_invites|mod_register)' /opt/ejabberd/logs/error.log /opt/ejabberd/logs/ejabberd.log"
in_box "cp /opt/ejabberd/conf/ejabberd.yml /tmp/ejabberd.yml.before-strangers && sed -i 's/^modules:\$/modules:\n  mod_block_strangers:\n    drop: true\n    captcha: true\n    allow_local_users: false\n    access:\n      allow:\n        - user: ann/' /opt/ejabberd/conf/ejabberd.yml"
ctl reload_config 2>&1 | sed 's/^/      reload: /'
check "mod_block_strangers is loaded, with its CAPTCHA" [ "$(ctl restart_module $DOMAIN mod_block_strangers 2>/dev/null | tr -d '[:space:]')" = 0 ]
client websub localhost 5223 "ann@$DOMAIN" secret-ann "frank@$DOMAIN" secret-frank >"$web" 2>&1 &
cpid=$!
url=$(url_in "$web" "body url: ")
out=$(browser page "$url" send); echo "$out" | sed 's/^/      /'
wait $cpid || true
out2=$(cat "$web"); echo "$out2" | sed 's/^/      /'
check "mod_block_strangers challenges frank's subscription from ann, naming the page" \
    eval 'has_in "$out2" "from: ann@$DOMAIN" "oob: $url" && grep -qE "^body url: https://$DOMAIN:5443/captcha/" <<<"$out2"'
check "the page's counter is taken and the subscription request reaches ann" \
    eval 'grep -q "^answer: 200 The CAPTCHA is valid" <<<"$out" && has_in "$out2" "subscribe delivered: yes"'
in_box "set -e; c=/opt/ejabberd/conf/ejabberd.yml; cp /tmp/ejabberd.yml.before-strangers \$c
    sed -i 's/^captcha_pow: 6\$/captcha_pow: 1/; /^    captcha_protected: true\$/d; /^registration_timeout: infinity\$/d' \$c"
ctl reload_config >/dev/null
rm -f "$web" "$fifo"
check "no error of the web CAPTCHA in the log" \
    in_box "! grep -hE '\\[(error|critical)\\].*(ejabberd_captcha|mod_register_web|mod_block_strangers)' /opt/ejabberd/logs/error.log /opt/ejabberd/logs/ejabberd.log"

# mod_privilege (ejabberd-mod-privilege.patch, processone/ejabberd#4651), as
# production runs it: loaded, granting nothing, and no mod_component_iq,
# whose hook (ahead of mod_privilege's) would let the plain iqs through
# itself and keep the results from mod_privilege. A component sends two
# results without a payload, as tackygram and a push service answer (the
# release's hook crashed on each: "Hook component_send_packet crashed when
# running mod_privilege:component_send_packet/1"), then plain iqs to
# conference.<domain> and to the domain (the release dropped both: "IQ not
# forwarded: Component seems disconnected", #4472).
in_box "set -e; c=/opt/ejabberd/conf/ejabberd.yml
    sed -i 's/^  mod_component_iq: {}\$/  mod_privilege: {}/' \$c
    sed -i 's/^listen:/listen:\n  -\n    port: 5347\n    ip: \"::\"\n    module: ejabberd_service\n    hosts:\n      privcomp.$DOMAIN:\n        password: comp-secret/' \$c
    grep -qx '  mod_privilege: {}' \$c && ! grep -q mod_component_iq \$c"
ctl stop >/dev/null 2>&1 || true
# the node itself down (ejabberdctl stopped), not only the application, or
# the start finds it still there and does nothing
in_box "timeout 60 su -s /bin/sh ejabberd -c '/opt/ejabberd-26.09/bin/ejabberdctl stopped' >/dev/null 2>&1" || true
in_box "su -s /bin/sh ejabberd -c '/opt/ejabberd-26.09/bin/ejabberdctl start' >/dev/null 2>&1 || true"
started=no
for _ in $(seq 60); do
    if in_box "su -s /bin/sh ejabberd -c '/opt/ejabberd-26.09/bin/ejabberdctl status' >/dev/null 2>&1"; then started=yes; break; fi
    sleep 1
done
check "ejabberd restarts with mod_privilege and no mod_component_iq" [ $started = yes ]
[ $started = yes ] || in_box "tail -20 /opt/ejabberd/logs/ejabberd.log; tail -20 /opt/ejabberd/logs/error.log" | sed 's/^/      /' || true
check "mod_privilege is loaded" [ "$(ctl restart_module $DOMAIN mod_privilege 2>/dev/null | tr -d '[:space:]')" = 0 ]
check "mod_component_iq is not" [ "$(ctl restart_module $DOMAIN mod_component_iq 2>/dev/null | tr -d '[:space:]')" != 0 ]
out=$(client privcomp localhost 5347 "privcomp.$DOMAIN" comp-secret "$DOMAIN" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "the component connects" has "handshake: ok"
check "its plain iq to conference.$DOMAIN passes mod_privilege (#4472)" has "plain iq conference.$DOMAIN: result"
check "and its plain iq to $DOMAIN" has "plain iq $DOMAIN: result"
sleep 1
check "its payload-less results crash no hook" \
    in_box "! grep -h 'component_send_packet crashed' /opt/ejabberd/logs/error.log /opt/ejabberd/logs/ejabberd.log"
check "and mod_privilege dropped nothing" in_box "! grep -h 'IQ not forwarded' /opt/ejabberd/logs/ejabberd.log"

# mod_pubsub (ejabberd-pubsub-pep-last-items.patch, upstream c1119a136, and
# ejabberd-pubsub-pep-from.patch, upstream a816495f8): dora online with an
# item on her PEP node, eli (her contact both ways) comes online again with
# caps the server already knows and is sent that last item, from dora's
# bare JID (the release dropped it: the probe ran before eli's presence
# told dora's session her caps); fay, subscribed explicitly to dora's open
# node, comes online and gets its last item from dora's bare JID, not from
# the domain.
for u in dora eli fay; do ctl register $u $DOMAIN secret-$u >/dev/null; done
ctl add_rosteritem dora $DOMAIN eli $DOMAIN eli friends both >/dev/null
ctl add_rosteritem eli $DOMAIN dora $DOMAIN dora friends both >/dev/null
# eli's 500 more contacts (both ways, no such accounts), as upstream's
# test has them: her probes go out before her presence, so dora's session
# takes the probe well before it learns eli's caps
fakes=$(mktemp)
{ echo '['; for i in $(seq 499); do echo "{\"pep-fake-$i\", \"$DOMAIN\", \"fakes\", \"f$i\"},"; done
  echo "{\"pep-fake-500\", \"$DOMAIN\", \"fakes\", \"f500\"}]."; } > "$fakes"
"$ENGINE" cp "$fakes" "$NAME:/tmp/fakes.roster"; rm -f "$fakes"
in_box "chmod 644 /tmp/fakes.roster"
ctl push_roster /tmp/fakes.roster eli $DOMAIN >/dev/null
check "eli has 501 contacts" [ "$(ctl get_roster_count eli $DOMAIN 2>/dev/null | tr -d '[:space:]')" = 501 ]
out=$(client peplast localhost 5223 $DOMAIN 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "mod_pubsub: a contact coming online gets the last PEP item, from the owner's bare JID" \
    has "eli gets dora's last item as she comes online: yes from dora@$DOMAIN"
check "mod_pubsub: an explicit subscriber gets the node's last item from the owner's bare JID" \
    has "fay subscribes to dora's open node: result" "fay gets the open node's last item as she comes online: yes from dora@$DOMAIN"

ctl stop >/dev/null 2>&1 || true
check "the patch package is not removed under ejabberd-mod-apush" in_box "! dpkg -r ejabberd-patch-captcha-pow >/dev/null 2>&1"
in_box "dpkg -r ejabberd-mod-apush ejabberd-patch-captcha-pow >/dev/null"
check "removing the packages brings the release's files back" \
    in_box "! grep -q 'solve the proof of work' $ebin/ejabberd_captcha.beam && ! grep -q captcha_passed ${ebin%/ebin}/include/mod_muc_room.hrl \
        && for m in $patch_files; do test -f $ebin/\$m.beam && ! test -e $ebin/\$m.beam.distrib || exit 1; done \
        && for m in $xmpp_files; do test -f $xmpp_ebin/\$m.beam && ! test -e $xmpp_ebin/\$m.beam.distrib || exit 1; done \
        && ! grep -q random_hex $xmpp_ebin/xmpp_sasl_anonymous.beam \
        && ! test -e ${ebin%/ebin}/include/mod_muc_room.hrl.distrib && ! dpkg-divert --list ejabberd-patch-captcha-pow | grep -q ."

# An upgrade from a patch package that diverted one more file (a patch
# dropped from the series since): an older build of this package that also
# carries mod_ping, then this one over it. The release's mod_ping is back
# in place and no longer diverted, the thirty-two others still are; removed,
# nothing is left diverted.
in_box "set -e; rm -rf /tmp/older; dpkg-deb -R $patch_deb /tmp/older; rm -f /tmp/older/DEBIAN/md5sums
    sha256sum $ebin/mod_ping.beam > /tmp/mod_ping.sha256
    { cat $ebin/mod_ping.beam; echo older; } > /tmp/older$ebin/mod_ping.beam
    sed -i 's|^fi\$|    dpkg-divert --package ejabberd-patch-captcha-pow --add --rename --divert $ebin/mod_ping.beam.distrib $ebin/mod_ping.beam >/dev/null\nfi|' /tmp/older/DEBIAN/preinst
    sed -i 's|^\(        case \" \)|\\1$ebin/mod_ping.beam |' /tmp/older/DEBIAN/postinst
    sed -i 's/^Version: .*/Version: 0~20000101.000000.older+ejabberd26.09/' /tmp/older/DEBIAN/control
    dpkg-deb --root-owner-group --build /tmp/older /tmp/older.deb >/dev/null
    dpkg -i /tmp/older.deb >/dev/null"
check "deb upgrade: an older patch package diverting one more file (mod_ping) installs" \
    in_box "[ \"\$(dpkg-divert --list ejabberd-patch-captcha-pow | grep -c '\\.distrib by ejabberd-patch-captcha-pow')\" = 33 ] \
        && test -f $ebin/mod_ping.beam.distrib && grep -q older $ebin/mod_ping.beam"
out=$(in_box "dpkg -i $patch_deb 2>&1" || true)
check "deb upgrade: this one over it, configured, dpkg --audit clean" \
    in_box "dpkg-query -W -f '\${Status}' ejabberd-patch-captcha-pow | grep -qx 'install ok installed' && [ -z \"\$(dpkg --audit)\" ]"
check "deb upgrade: the release's mod_ping is back and no longer diverted, the thirty-two others still are" \
    in_box "sha256sum -c /tmp/mod_ping.sha256 >/dev/null && ! test -e $ebin/mod_ping.beam.distrib \
        && ! dpkg-divert --list $ebin/mod_ping.beam | grep -q . \
        && [ \"\$(dpkg-divert --list ejabberd-patch-captcha-pow | grep -c '\\.distrib by ejabberd-patch-captcha-pow')\" = 32 ]"
in_box "dpkg -r ejabberd-patch-captcha-pow >/dev/null"
check "deb upgrade: removed, nothing is left diverted and the release's files are back" \
    in_box "! dpkg-divert --list ejabberd-patch-captcha-pow | grep -q . && sha256sum -c /tmp/mod_ping.sha256 >/dev/null \
        && for m in $patch_files; do test -f $ebin/\$m.beam && ! test -e $ebin/\$m.beam.distrib || exit 1; done"


# The upgrade from production's pair (FROM_DEBS: the directory with that
# ejabberd-patch-captcha-pow and ejabberd-mod-apush; since 2026-11-23 the
# a2d824a pair of /data/another-releases/server-2026-11-23, before it
# 091648.7bd3e7f and 141515.7bd3e7f; each diverts what it carries) to dist/'s, each way an administrator may take it, each on
# a fresh copy of ejabberd 26.09-1 with that pair installed: the new patch
# package alone with apt and with dpkg -i (the installed ejabberd-mod-apush
# stays and is not broken), both with one apt install, and both with two
# dpkg -i in either order. After each: everything configured, dpkg --audit
# clean, the release's thirty-two files diverted, the patched mod_privilege and
# header in place, and the xmpp library's xmpp_sasl_scram the release's own
# and not diverted (a pair before 2026-11-30 diverted it for
# xmpp-scram-gs2-y.patch: the new postinst gives it back).
if [ -n "${FROM_DEBS:-}" ]; then
    from_patch=$(ls "$FROM_DEBS"/ejabberd-patch-captcha-pow_*.deb); from_apush=$(ls "$FROM_DEBS"/ejabberd-mod-apush_*.deb)
    new_patch=$(ls "$root"/dist/ejabberd-patch-captcha-pow_*.deb); new_apush=$(ls "$root"/dist/ejabberd-mod-apush_*.deb)
    v() { dpkg-deb -f "$1" Version 2>/dev/null || "$ENGINE" run --rm -v "$1:/x.deb:ro" "$DEBIAN_IMAGE" dpkg-deb -f /x.deb Version; }
    from_apush_v=$(v "$from_apush"); new_patch_v=$(v "$new_patch"); new_apush_v=$(v "$new_apush")
    echo "      from: $(v "$from_patch") + $from_apush_v; to: $new_patch_v + $new_apush_v"
    FROM_IMAGE=localhost/anotherim-module-deb-from-$$
    "$ENGINE" rm -f "$NAME" >/dev/null 2>&1 || true
    "$ENGINE" run -d --name "$NAME" --memory 4g --ulimit nofile=1024:4096 -v "$FROM_DEBS:/from:ro,z" "$DEBIAN_IMAGE" sleep infinity >/dev/null
    in_box "apt-get update -q >/dev/null && DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends ca-certificates curl >/dev/null \
        && curl -fsSL -o /tmp/ejabberd.deb '$DEB_URL' && echo '$DEB_SHA256  /tmp/ejabberd.deb' | sha256sum -c - >/dev/null \
        && DEBIAN_FRONTEND=noninteractive apt-get install -y -q /tmp/ejabberd.deb >/dev/null 2>&1 \
        && dpkg -i /from/${from_patch##*/} /from/${from_apush##*/} >/dev/null"
    check "upgrade: production's pair installs" \
        in_box "[ \"\$(dpkg-divert --list ejabberd-patch-captcha-pow | grep -c '\\.distrib by ')\" = \"\$(dpkg-deb -c /from/${from_patch##*/} | grep -cE '\\.(beam|hrl)\$')\" ] && dpkg --audit | grep -c . | grep -qx 0"
    "$ENGINE" commit "$NAME" "$FROM_IMAGE" >/dev/null
    "$ENGINE" rm -f "$NAME" >/dev/null
    trap 'cleanup; "$ENGINE" rmi -f "$FROM_IMAGE" >/dev/null 2>&1 || true' EXIT
    upgraded() {   # upgraded APUSH-VERSION: the state after an upgrade in $NAME
        in_box "set -e
            [ \"\$(dpkg-query -W -f '\${Version} \${Status}' ejabberd-patch-captcha-pow)\" = '$new_patch_v install ok installed' ]
            [ \"\$(dpkg-query -W -f '\${Version} \${Status}' ejabberd-mod-apush)\" = '$1 install ok installed' ]
            [ -z \"\$(dpkg --audit)\" ]
            [ \"\$(dpkg-divert --list ejabberd-patch-captcha-pow | grep -c '\\.distrib by ejabberd-patch-captcha-pow')\" = 32 ]
            [ -z \"\$(dpkg-divert --list $xmpp_ebin/xmpp_sasl_scram.beam)\" ]
            test ! -e $xmpp_ebin/xmpp_sasl_scram.beam.distrib
            cd /
            grep ' ${xmpp_ebin#/}/xmpp_sasl_scram\.beam\$' /var/lib/dpkg/info/ejabberd.md5sums | md5sum -c --quiet -
            test -f $ebin/mod_privilege.beam.distrib
            if cmp -s $ebin/mod_privilege.beam $ebin/mod_privilege.beam.distrib; then exit 1; fi
            grep -q captcha_passed ${ebin%/ebin}/include/mod_muc_room.hrl"
    }
    scenario() {   # scenario DESCRIPTION APUSH-VERSION COMMAND
        "$ENGINE" run -d --name "$NAME" --memory 4g -v "$root/dist:/dist:ro,z" "$FROM_IMAGE" sleep infinity >/dev/null
        rc=0; out=$(in_box "DEBIAN_FRONTEND=noninteractive; export DEBIAN_FRONTEND; $3" 2>&1) || rc=$?
        [ $rc = 0 ] || echo "$out" | tail -5 | sed 's/^/      /'
        check "upgrade: $1" bash -c "[ $rc = 0 ]"
        check "upgrade: $1: both configured, thirty-two diversions, xmpp_sasl_scram the release's" upgraded "$2"
        "$ENGINE" rm -f -t 0 "$NAME" >/dev/null
    }
    p=/dist/${new_patch##*/} a=/dist/${new_apush##*/}
    scenario "apt install the patch package alone" "$from_apush_v" "apt-get install -y -q $p"
    scenario "dpkg -i the patch package alone" "$from_apush_v" "dpkg -i $p"
    scenario "apt install both at once" "$new_apush_v" "apt-get install -y -q $p $a"
    scenario "dpkg -i the patch package, then ejabberd-mod-apush" "$new_apush_v" "dpkg -i $p && dpkg -i $a"
    scenario "dpkg -i ejabberd-mod-apush, then the patch package" "$new_apush_v" "dpkg -i $a && dpkg -i $p"
    scenario "dpkg -i both at once" "$new_apush_v" "dpkg -i $p $a"
else
    echo "skip  the upgrade from production's pair (FROM_DEBS=<directory of its two .debs>)"
fi

exit "$fail"
