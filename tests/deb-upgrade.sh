#!/usr/bin/env bash
# A production server moved from ejabberd 26.09 to this repository's release,
# by the steps docs/ejabberd.md gives, and back.
#
# The server is a Debian trixie with systemd: ProcessOne's 26.09-1 .deb, the
# packages production had (FROM_DEBS, a directory), PostgreSQL, a node name
# that is not localhost, /opt/ejabberd a link elsewhere. It is given
# accounts, rosters, archives, a persistent room, PEP, a push registration,
# a FAST token, a tombstone. Then: stop, mask, ejabberd.yml and
# ejabberdctl.cfg, apt with every package at once, unmask, start. Checked:
# nothing starts during apt; everything above is still there and works; no
# module logs an error. Then the way back to 26.09 (the packages and the two
# files, the database as it is), with a room's affiliation changed meanwhile
# (ejabberd/sql/migrate/muc-rollback-26.09.sql).
#
#   FROM_DEBS=DIR tests/deb-upgrade.sh   `make test-deb-upgrade` (after make module-deb)
#
# Exit status 0 when every check holds; KEEP=1 leaves the containers behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
arg() { sed -n "s/^ARG $1=//p" "$root/ejabberd/deb.Dockerfile"; }
DEBIAN_IMAGE=$(arg DEBIAN_IMAGE)
NEW_URL=$(arg EJABBERD_DEB_URL) NEW_SHA256=$(arg EJABBERD_DEB_SHA256) NEW=$(arg EJABBERD_VERSION)
OLD=26.09-1
OLD_URL=https://github.com/processone/ejabberd/releases/download/26.09/ejabberd_26.09-1_amd64.deb
OLD_SHA256=cff7b46d7a614f4c345c1cd7230b1d355a7c3e1f0062e6fbb514038177e4049c
FROM_DEBS=$(cd "${FROM_DEBS:?the directory of the 26.09 packages installed before}" && pwd)
DOMAIN=deb.test
NAME=anotherim-server-deb-upgrade-$$
NET=$NAME-net
# (the Matrix gateway's package has no successor: apt takes it away)
packages=$(cd "$FROM_DEBS" && ls ejabberd-*.deb | sed 's/_.*//' | grep -v '^ejabberd-mod-matrix-gw$' | sort)
gone=0; ! ls "$FROM_DEBS"/ejabberd-mod-matrix-gw_*.deb >/dev/null 2>&1 || gone=1
for p in $packages; do
    ls "$root"/dist/"$p"_*.deb >/dev/null 2>&1 || { echo "no $p in dist/: make module-deb first"; exit 1; }
done

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: $NAME, $NAME-pg"; return; fi
    "$ENGINE" rm -f -t 5 "$NAME" >/dev/null 2>&1 || true
    "$ENGINE" rm -f "$NAME-pg" >/dev/null 2>&1 || true
    "$ENGINE" network rm "$NET" >/dev/null 2>&1 || true
}
on_exit cleanup

box() { "$ENGINE" exec "$NAME" bash -c "$1"; }
ctl() { "$ENGINE" exec -e LANG=C.UTF-8 "$NAME" ejabberdctl "$@"; }
quiet() { "$@" >/dev/null 2>&1; }
x() { client "$1" localhost "${@:2}" 2>&1 || true; }
sql() { "$ENGINE" exec "$NAME-pg" psql -qAt -U ejabberd -d ejabberd -c "$1"; }
running() { box "systemctl is-active -q ejabberd" && quiet ctl status; }
errors() { box "grep -hE '\[(error|critical)\]|undef|badrecord|function_clause' /opt/ejabberd/logs/error.log /opt/ejabberd/logs/ejabberd.log 2>/dev/null" || true; }

"$ENGINE" network create "$NET" >/dev/null
"$ENGINE" run -d --name "$NAME-pg" --network "$NET" --tmpfs /var/lib/postgresql/data --shm-size 256m \
    -e POSTGRES_USER=ejabberd -e POSTGRES_PASSWORD=pg-secret -e POSTGRES_DB=ejabberd "$POSTGRES_IMAGE" >/dev/null
echo "FROM $DEBIAN_IMAGE
RUN apt-get update -q && DEBIAN_FRONTEND=noninteractive apt-get install -y -q systemd systemd-sysv ca-certificates curl openssl patch procps iproute2" |
    "$ENGINE" build -q -t localhost/anotherim-debian-systemd - >/dev/null
"$ENGINE" run -d --name "$NAME" --systemd=always --memory 4g --ulimit nofile=1024:65536 --network "container:$NAME-pg" \
    -v "$root/dist:/new:ro,z" -v "$FROM_DEBS:/old:ro,z" localhost/anotherim-debian-systemd /sbin/init >/dev/null
wait_for 60 box "systemctl is-system-running 2>/dev/null | grep -Eq 'running|degraded'" || true
wait_for 60 quiet sql "select 1"
ip=$(box "ip -4 -o addr show scope global | awk '{split(\$4, a, \"/\"); print a[1]; exit}'")
# (a rootless container has not the capabilities the unit's sandbox needs)
box "set -e; mkdir -p /etc/systemd/system/ejabberd.service.d
    printf '%s\n' '[Service]' 'PrivateDevices=false' 'AmbientCapabilities=' > /etc/systemd/system/ejabberd.service.d/container.conf
    echo '$ip prod1.eja prod1' >> /etc/hosts; mkdir -p /srv/ejabberd; ln -s /srv/ejabberd /opt/ejabberd
    curl -fsSL -o /root/ejabberd_$OLD.deb '$OLD_URL'; echo '$OLD_SHA256  /root/ejabberd_$OLD.deb' | sha256sum -c --quiet
    curl -fsSL -o /root/ejabberd_$NEW.deb '$NEW_URL'; echo '$NEW_SHA256  /root/ejabberd_$NEW.deb' | sha256sum -c --quiet
    apt-get install -y -q /root/ejabberd_$OLD.deb >/root/apt-old.log 2>&1
    systemctl stop ejabberd; chown ejabberd: /srv/ejabberd; apt-get install -y -q /old/*.deb >>/root/apt-old.log 2>&1; systemctl is-enabled ejabberd >/dev/null"

# 26.09's configuration, with production's modules, listeners and top level
"$ENGINE" exec -i "$NAME" bash -c "cat > /opt/ejabberd/conf/ejabberd.yml" <<EOF
hosts: [$DOMAIN]
loglevel: info
ca_file: /opt/ejabberd/conf/cacert.pem
certfiles: [/opt/ejabberd/conf/server.pem]
default_db: sql
auth_method: sql
auth_password_format: scram
auth_scram_hash: sha256
sql_type: pgsql
sql_server: 127.0.0.1
sql_database: ejabberd
sql_username: ejabberd
sql_password: pg-secret
disable_sasl_mechanisms: [digest-md5, X-OAUTH2]
captcha_pow: 1
registration_timeout: infinity
anonymous_username:
  prefix: guest-
  hex: 16
host_config:
  $DOMAIN:
    auth_method: [sql, anonymous]
    anonymous_protocol: sasl_anon
append_host_config:
  $DOMAIN:
    modules:
      mod_guests:
        services: [conference.$DOMAIN]
        anonymous_pow: 1
listen:
  - {port: 5222, ip: "::", module: ejabberd_c2s, starttls_required: true, max_stanza_size: 262144, shaper: c2s_shaper}
  - {port: 5223, ip: "::", module: ejabberd_c2s, tls: true, max_stanza_size: 262144, shaper: c2s_shaper}
  - {port: 5269, ip: "::", module: ejabberd_s2s_in, max_stanza_size: 524288, shaper: s2s_shaper}
  - port: 5443
    ip: "::"
    module: ejabberd_http
    tls: true
    request_handlers: {/captcha: ejabberd_captcha, /upload: mod_http_upload, /ws: ejabberd_http_ws, /invites: mod_invites}
  - {port: 5280, ip: "127.0.0.1", module: ejabberd_http, request_handlers: {/api: mod_http_api}}
  - {port: 5478, ip: "::", transport: udp, module: ejabberd_stun}
  - {port: 5348, ip: "127.0.0.1", module: ejabberd_service, hosts: {push.$DOMAIN: {password: comp-secret}}}
  - {port: 5351, ip: "127.0.0.1", module: ejabberd_service, hosts: {telegram.$DOMAIN: {password: comp-secret}}}
  - {port: 5379, ip: "127.0.0.1", module: ejabberd_service, hosts: {mux.$DOMAIN: {password: comp-secret}}}
acl:
  local: {user_regexp: ""}
  loopback: {ip: [127.0.0.0/8, "::1/128"]}
  admin: {user: ann@$DOMAIN}
  anonymous:
    user_regexp: ["^guest-[0-9a-f]+$", "^[0-9]{16,}$"]
access_rules:
  local: {allow: local}
  announce: {allow: admin}
  configure: {allow: admin}
  accounts: [{deny: anonymous}, {allow: local}]
  muc_create: [{deny: anonymous}, {allow: local}]
  pubsub_createnode: [{deny: anonymous}, {allow: local}]
api_permissions:
  "console commands": {from: ejabberd_ctl, who: all, what: "*"}
shaper:
  normal: {rate: 30000, burst_size: 200000}
  fast: 1000000
shaper_rules:
  max_user_sessions: 10
  max_user_offline_messages: {5000: admin, 100: all}
  c2s_shaper: {none: admin, normal: all}
  s2s_shaper: fast
modules:
  mod_adhoc: {}
  mod_adhoc_api: {}
  mod_admin_extra: {}
  mod_announce: {access: announce}
  mod_avatar: {}
  mod_blocking: {}
  mod_caps: {}
  mod_carboncopy: {}
  mod_client_state: {}
  mod_configure: {}
  mod_disco: {}
  mod_http_api: {}
  mod_http_upload: {put_url: "https://@HOST@:5443/upload"}
  mod_last: {}
  mod_mam: {assume_mam_usage: true, default: always}
  mod_muc:
    access_create: muc_create
    access_persistent: muc_create
    default_room_options: {mam: true, persistent: true}
  mod_muc_admin: {}
  mod_muc_occupantid: {}
  mod_offline: {access_max_user_messages: max_user_offline_messages}
  mod_ping: {}
  mod_privacy: {}
  mod_private: {}
  mod_privilege: {}
  mod_pubsub:
    access_createnode: pubsub_createnode
    max_items_node: 10000
    plugins: [flat, pep]
  mod_account_quota: {limit: 134217728, cleanup_interval: infinity}
  mod_push: {notify_on: all, include_body: false, include_sender: false}
  mod_push_keepalive: {resume_timeout: 24h, wake_on_timeout: true}
  mod_apush: {grace_period: 0, push_window: 0}
  mod_register: {captcha_protected: true}
  mod_invites: {access_create_account: accounts}
  mod_megolm: {}
  mod_roster: {versioning: true}
  mod_shared_roster: {}
  mod_stream_mgmt: {resend_on_timeout: if_offline}
  mod_stun_disco: {}
  mod_tombstones: {access: accounts}
  mod_vcard: {}
  mod_vcard_xupdate: {}
  mod_version: {show_os: false}
  mod_client_access: {keep_for: 30days, store_ip: false}
  mod_auth_fast: {}
  mod_time: {}
EOF
box "printf '%s\n' 'ERLANG_NODE=ejabberd@prod1.eja' 'INET_DIST_INTERFACE=$ip' \
    'ERL_OPTIONS=\"+zhft 10000 -pa /opt/ejabberd-26.09/lib/anotherim-mod_matrix_gw/ebin\"' >> /opt/ejabberd/conf/ejabberdctl.cfg
    systemctl start ejabberd"
wait_for 60 running || { errors | tail -20; box "journalctl -u ejabberd --no-pager | tail -20"; exit 1; }
check "26.09 runs with production's packages and configuration" running

# the data
for u in ann bob carl dora; do ctl register $u $DOMAIN secret-$u >/dev/null; done
ctl add_rosteritem ann $DOMAIN bob $DOMAIN Bobby friends both >/dev/null
ctl add_rosteritem bob $DOMAIN ann $DOMAIN Annie friends both >/dev/null
x send 5223 ann@$DOMAIN secret-ann bob@$DOMAIN "before one" "before two" >/dev/null
x mucroom 5223 ann@$DOMAIN secret-ann lobby@conference.$DOMAIN ann >/dev/null
affiliation() { quiet ctl set_room_affiliation lobby conference.$DOMAIN "$1" $DOMAIN "$2"; }
affiliation bob admin; affiliation carl member
x groupchat 5223 bob@$DOMAIN secret-bob lobby@conference.$DOMAIN bob "room before" >/dev/null
x fenable 5223 bob@$DOMAIN secret-bob push.example.net tok-bob offline a=b >/dev/null
x publish1 5223 ann@$DOMAIN secret-ann urn:test:pep 500 >/dev/null
token=$(x token 5223 bob@$DOMAIN secret-bob phone | sed -n 's/^token //p')
quiet ctl unregister dora $DOMAIN
quiet ctl set_vcard ann $DOMAIN FN "Ann Example"
tables="users rosterusers archive muc_room push_session pubsub_item auth_fast_tokens tombstones vcard spool"
counts() { for t in $tables; do echo "$t $(sql "select count(*) from $t")"; done; }
# user and affiliation (the command's columns differ between releases)
rooms() { ctl get_room_affiliations lobby conference.$DOMAIN 2>&1 | tr '\t@' '  ' | awk '{for (i = 2; i <= NF; i++) if ($i ~ /^(owner|admin|member)$/) print $1, $i}' | sort; }
before=$(counts); rooms_before=$(rooms)
echo "$before" | sed 's/^/      /'; echo "$rooms_before" | sed 's/^/      /'
# (production's 26.09 mod_tombstones keeps none on a schema without
# server_host: "Tombstone for ... not kept" in its log; TOMB says which)
TOMB=$(sql "select count(*) from tombstones") GONE=dora
check "the data is in SQL: a row at least in each table" eval '! grep -vE "^(spool|tombstones) " <<<"$before" | grep -q " 0$"'
schema() { sql "select table_name||'.'||column_name||' '||data_type from information_schema.columns where table_schema='public' order by 1"; }
schema_before=$(schema)
check "the schema is the single-host one, as production's (users keyed by username and type, no server_host)" \
    eval '! grep -q "^users.server_host " <<<"$schema_before" && ! grep -q "^archive.server_host " <<<"$schema_before"'
archive_files() { sql "select relname||' '||relfilenode from pg_class where oid = 'archive'::regclass or oid in (select indexrelid from pg_index where indrelid = 'archive'::regclass) order by 1"; }
archive_before=$(archive_files)

# what every version of the server is asked
works() {   # works WHEN
    local out
    out=$(x archive 5223 bob@$DOMAIN secret-bob bob@$DOMAIN)
    check "$1: bob logs in with his password (SASL2), his archive is there" has "archived: before one" "archived: before two" done
    out=$(x tokenlogin 5223 bob@$DOMAIN "$token" phone)
    check "$1: and his phone with the FAST token 26.09 gave it" has "token login: accepted"
    out=$(ctl get_roster ann $DOMAIN 2>&1)
    check "$1: ann's roster" grep -q "bob@$DOMAIN.*Bobby.*both" <<<"$out"
    out=$(x archive 5223 carl@$DOMAIN secret-carl lobby@conference.$DOMAIN)
    check "$1: the room's archive" has "archived: room before"
    out=$(x groupchat 5223 carl@$DOMAIN secret-carl lobby@conference.$DOMAIN carl "room $1"; x archive 5223 carl@$DOMAIN secret-carl lobby@conference.$DOMAIN)
    check "$1: and a message in it" has "archived: room $1"
    if [ "$TOMB" = 0 ]; then echo "      $1: no tombstone to check"
    else check "$1: a deleted name is not free" eval '! quiet ctl register $GONE $DOMAIN x'; fi
    out=$(ctl get_vcard ann $DOMAIN FN 2>&1)
    check "$1: ann's vCard" has "Ann Example"
    check "$1: bob's push registration" [ "$(sql "select username||' '||service||' '||node from push_session")" = "bob push.example.net tok-bob" ]
    out=$(x anon2 5223 $DOMAIN pow)
    check "$1: a guest logs in" grep -q "^guest: .*@$DOMAIN/" <<<"$out"
    check "$1: and leaves no tombstone" wait_for 5 eval '[ "$(sql "select count(*) from tombstones")" = "$TOMB" ]'
    out=$(x privcomp 5351 telegram.$DOMAIN comp-secret $DOMAIN)
    check "$1: a component connects and is answered" has "handshake: ok" "plain iq $DOMAIN: result"
    check "$1: no iq, module or hook error in the log" eval '! errors | grep -vi tombstone | grep -E "mod_|crashed|undef|badrecord|function_clause|schema|terminating" | cut -c1-300 | sed "s/^/      /" | grep .'
}
works 26.09

# ---- the upgrade
box "systemctl stop ejabberd; systemctl is-active ejabberd | grep -qx inactive; /opt/ejabberd-26.09/erts-*/bin/epmd -kill >/dev/null 2>&1 || true
    cp -a /opt/ejabberd/conf /root/conf-26.09; cp -aL /opt/ejabberd/database /root/database-26.09; mv /opt/ejabberd/logs/*.log /root/
    systemctl mask ejabberd >/dev/null 2>&1"
box "set -e; cd /opt/ejabberd/conf
    sed -i '/^anonymous_username:/,/^  hex:/d' ejabberd.yml
    sed -i 's| -pa /opt/ejabberd-26.09/lib/anotherim-mod_matrix_gw/ebin||' ejabberdctl.cfg; ! grep -q matrix_gw ejabberdctl.cfg"
[ "${EPMD_LOOPBACK:-0}" = 1 ] || box "echo 'ERL_EPMD_ADDRESS=$ip' >> /opt/ejabberd/conf/ejabberdctl.cfg"
apt_install="DEBIAN_FRONTEND=noninteractive apt-get install -y -q -o Dpkg::Options::=--force-confold"
new=$(for p in $packages; do echo "/new/$(cd "$root/dist" && ls "$p"_*.deb)"; done | tr '\n' ' ')
out=$(box "$apt_install /root/ejabberd_$NEW.deb $new 2>&1") || { echo "$out" | tail -20; check "apt installs the new set" false; }
echo "$out" | grep -E "upgraded|DOWNGRADED|REMOVED" | sed 's/^/      /'
check "apt upgrades every package in one run, none downgraded, none removed but the Matrix gateway's" \
    grep -q "^$(($(wc -w <<<"$packages") + 1)) upgraded, 0 newly installed, $gone to remove" <<<"$out"
[ $gone = 0 ] || check "and that one is gone" box "! dpkg-query -W -f '\${Status}' ejabberd-mod-matrix-gw 2>/dev/null | grep -q 'ok installed'"
check "ejabberd did not start meanwhile" eval '! quiet box "pgrep beam.smp"'
check "dpkg --audit is clean, all at the new release" \
    box "[ -z \"\$(dpkg --audit)\" ] && ! dpkg-query -W -f '\${Status} \${Version}\n' 'ejabberd*' | grep '^install' | grep -qv ' ok installed ${NEW%-*}'"
check "the patch package diverts files of the new release only" \
    box "dpkg-divert --list ejabberd-patch-captcha-pow > /tmp/d; grep -q '/opt/ejabberd-${NEW%-*}/' /tmp/d && ! grep -v '/opt/ejabberd-${NEW%-*}/' /tmp/d | grep -q ."
check "and nothing of ejabberd-26.09 is left behind" box "! find /opt/ejabberd-26.09 -type f 2>/dev/null | grep ."
check "/opt/ejabberd is still the link" box "[ \"\$(readlink /opt/ejabberd)\" = /srv/ejabberd ]"
box "sed -i 's/^  mod_invites: {access_create_account: accounts}/  mod_invites: {access_create_account: accounts, captcha_if_inviter_invited: true}/' /opt/ejabberd/conf/ejabberd.yml
    grep -q captcha_if_inviter_invited /opt/ejabberd/conf/ejabberd.yml; systemctl unmask ejabberd >/dev/null 2>&1; systemctl start ejabberd" || true
check "ejabberd starts" wait_for 60 running
quiet running || { errors | tail -20; box "journalctl -u ejabberd --no-pager | tail -30"; exit 1; }
check "enabled at boot as before" box "systemctl is-enabled -q ejabberd"
check "it is the new release" grep -q "ejabberd ${NEW%-*}" <<<"$(ctl status 2>&1)"
check "the distribution and epmd do not listen on every address" \
    box "! ss -Hltn | awk '{print \$4}' | grep -E '^(\*|0\.0\.0\.0|\[::\]):4369\$'"
after=$(counts)
diff <(echo "$before") <(echo "$after") | sed 's/^/      /' || true
check "every row is still there (the archive and the devices' tokens only grew)" \
    [ "$(grep -vE '^(archive|auth_fast)' <<<"$after")" = "$(grep -vE '^(archive|auth_fast)' <<<"$before")" ]
diff <(echo "$schema_before") <(schema) | sed -n 's/^\([<>]\)/      \1/p' || true
check "no column of the SQL schema went or changed" eval '! comm -23 <(sort <<<"$schema_before") <(schema | sort) | grep .'
check "the archive and its indexes are the same files (nothing rewritten, whatever its size)" [ "$(archive_files)" = "$archive_before" ]
check "the room's affiliations" [ "$(rooms)" = "$rooms_before" ]
works "${NEW%-*}"
quiet ctl register emil $DOMAIN secret-emil; quiet ctl unregister emil $DOMAIN
check "a name deleted now leaves its tombstone and is not free" \
    eval '[ "$(sql "select count(*) from tombstones where username='"'emil'"'")" = 1 ] && ! quiet ctl register emil $DOMAIN x'
TOMB=$(sql "select count(*) from tombstones") GONE=emil
check "ejabberdctl reaches the module commands (API v4)" quiet ctl account_quota_usage ann $DOMAIN
affiliation carl admin
x groupchat 5223 bob@$DOMAIN secret-bob lobby@conference.$DOMAIN bob "room again" >/dev/null
check "a restart" box "systemctl restart ejabberd"
check "comes up" wait_for 60 running

# ---- and back
box "systemctl stop ejabberd; systemctl mask ejabberd >/dev/null 2>&1; mv /opt/ejabberd/logs/*.log /root/conf-26.09/ 2>/dev/null || true"
out=$(box "$apt_install --allow-downgrades /root/ejabberd_$OLD.deb /old/*.deb 2>&1") || { echo "$out" | tail -20; check "apt installs the old set" false; }
echo "$out" | grep -E "upgraded" | sed 's/^/      /'
left=$("$ENGINE" exec -i "$NAME-pg" psql -qAt -v ON_ERROR_STOP=1 -U ejabberd -d ejabberd < "$root/ejabberd/sql/migrate/muc-rollback-26.09.sql" 2>&1 || echo failed)
check "rollback: every room's affiliations are written as 26.09 reads them" [ -z "$left" ]
box "cat /root/conf-26.09/ejabberd.yml > /opt/ejabberd/conf/ejabberd.yml; cat /root/conf-26.09/ejabberdctl.cfg > /opt/ejabberd/conf/ejabberdctl.cfg
    systemctl unmask ejabberd >/dev/null 2>&1; systemctl start ejabberd" || true
check "rollback: 26.09 starts on the database and mnesia as 26.12 left them" wait_for 60 running
quiet running || { errors | tail -20; box "journalctl -u ejabberd --no-pager | tail -30"; exit 1; }
check "rollback: the room's affiliations, carl's new one too" [ "$(rooms)" = "$(sed 's/^carl member/carl admin/' <<<"$rooms_before")" ]
works "26.09 again"
exit "$fail"
