#!/bin/sh
# make module-deb: this repository's ejabberd modules as Debian packages for
# an existing ejabberd installed from ProcessOne's .deb
# (/opt/ejabberd-26.09), for a server that does not run this repository's
# image. Five packages, one per concern:
#
#   ejabberd-mod-apush          mod_apush, the push plugin, with its helper
#                               mod_apush_muc (reads a room's salt for the
#                               XEP-0421 occupant ids the mentions need)
#   ejabberd-mod-component-iq   mod_component_iq, which lets a component's
#                               own iqs reach pubsub.<domain> and
#                               upload.<domain> under mod_privilege
#   ejabberd-mod-schedule       mod_schedule with its Mnesia and SQL
#                               backends, scheduled messages
#                               (urn:tacky:schedule:0)
#   ejabberd-mod-client-access  mod_client_access, XEP-0494 client access
#                               management: a user's sessions, FAST tokens
#                               and push registrations listed and revoked
#   ejabberd-mod-sip            the release's mod_sip, mod_sip_opt and
#                               mod_sip_proxy with per-account SIP credentials
#                               (independent of the SCRAM'ed XMPP passwords),
#                               an access rule, self-checking nonces, in-dialog
#                               requests on the signed Route, robust forks
#
# The beams are the image's own: the Dockerfile's build stage compiles them
# with the release's erl and runs their eunit suites, and this packs that
# stage's output, so the packages and the image cannot drift apart. They go
# beside the release's own modules (/opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin),
# which is on the code path without any configuration; each package depends
# on exactly ejabberd 26.09-1, since a beam is compiled against one release
# and its Erlang, and a newer ejabberd must not be installed under it
# unnoticed. ejabberd-mod-sip's beams replace the release's own, which the
# ejabberd package owns: its preinst diverts those three files with
# dpkg-divert (to <module>.beam.distrib, a name the code server never
# loads) and its postrm, on removal, puts them back.
# Each package's version is stamped from its own module's last
# commit, so a change to one does not renumber the other. The configuration
# each needs is in its /usr/share/doc/<package>/README.
#
# Usage: ejabberd/module-deb.sh ENGINE OUTDIR
set -eu
engine=${1:-podman}
out=${2:-dist}
here=$(cd "$(dirname "$0")/.." && pwd)
ejabberd_version=26.09-1
release_dir=/opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin
commit=$(git -C "$here" rev-parse --short HEAD 2>/dev/null || echo unknown)
tag=anotherim-modules-build:local

# version DIR...: the package version for the modules in DIR..., from their last commit
version() {
    dirty=$(git -C "$here" diff --quiet -- "$@" 2>/dev/null || echo .dirty)
    stamp=$(git -C "$here" log -1 --format=%cd --date=format:%Y%m%d -- "$@" 2>/dev/null || date +%Y%m%d)
    echo "0~${stamp}.${commit}${dirty}+ejabberd${ejabberd_version%-*}"
}
apush_version=$(version ejabberd/modules/mod_apush)
component_iq_version=$(version ejabberd/modules/mod_component_iq)
schedule_version=$(version ejabberd/modules/mod_schedule)
client_access_version=$(version ejabberd/modules/mod_client_access)
sip_version=$(version ejabberd/modules/mod_sip)

"$engine" build --target build -t "$tag" -f "$here/ejabberd/Dockerfile" "$here"
mkdir -p "$here/$out"
"$engine" run --rm -v "$here/$out:/out" -e APUSH_VERSION="$apush_version" -e COMPONENT_IQ_VERSION="$component_iq_version" \
    -e SCHEDULE_VERSION="$schedule_version" -e CLIENT_ACCESS_VERSION="$client_access_version" -e SIP_VERSION="$sip_version" \
    -e DEPENDS="ejabberd (= $ejabberd_version)" -e RELEASE_DIR="$release_dir" "$tag" sh -eu -c '
# pack PACKAGE VERSION SUMMARY README-FILE BEAM...: one .deb into /out,
# with /tmp/PACKAGE.preinst and /tmp/PACKAGE.postrm as its maintainer
# scripts when they exist
pack() {
    name=$1; ver=$2; summary=$3; readme=$4; shift 4
    pkg=/tmp/pkg-$name
    rm -rf "$pkg"
    mkdir -p "$pkg/DEBIAN" "$pkg$RELEASE_DIR" "$pkg/usr/share/doc/$name"
    for beam in "$@"; do install -m 0644 "/build/out/$beam.beam" "$pkg$RELEASE_DIR/$beam.beam"; done
    install -m 0644 "$readme" "$pkg/usr/share/doc/$name/README"
    for script in preinst postrm; do
        if [ -f "/tmp/$name.$script" ]; then install -m 0755 "/tmp/$name.$script" "$pkg/DEBIAN/$script"; fi
    done
    size=$(du -sk "$pkg" | cut -f1)
    cat > "$pkg/DEBIAN/control" <<EOF
Package: $name
Version: $ver
Architecture: amd64
Maintainer: another.im <pd@narayana.im>
Depends: $DEPENDS
Installed-Size: $size
Section: net
Priority: optional
Homepage: https://dev.another.im/another-im/anotherim-server
$summary
EOF
    dpkg-deb --root-owner-group --build "$pkg" "/out/${name}_${ver}_amd64.deb"
    dpkg-deb --info "/out/${name}_${ver}_amd64.deb" | sed -n "1,12p"
    dpkg-deb --contents "/out/${name}_${ver}_amd64.deb"
}

cat > /tmp/README.apush <<EOF
mod_apush $APUSH_VERSION -- another.im push for ejabberd 26.09 (ProcessOne .deb)

A plugin for the release'"'"'s own mod_push (XEP-0357): it decides what a
device is woken for (no receipts, markers, chat states or our own messages;
muted chats and mentions-only rooms held back; a grace period after the user
read or wrote on another device; a burst in one chat held to one push and
one more after push_window), seals the summary to the device'"'"'s key,
and publishes it to the push service the client registered (apushd). It
keeps the registrations clean: a new token from the same install replaces
the old one, a registration no session enabled for stale_after days is
deleted daily, and a non-apush enable at push.<domain> is refused.
mod_apush_muc, beside it, reads a room'"'"'s occupant-id salt for the
mentions mod_apush flags; it needs no configuration of its own.

In /opt/ejabberd/conf/ejabberd.yml, under modules: change the stock
entries (ProcessOne'"'"'s default config already has \`mod_push: {}\` and
\`mod_push_keepalive: {}\`; ejabberd refuses a module listed twice) to these,
and add mod_apush:

  mod_push:
    notify_on: all
    include_body: false
    include_sender: false
  mod_push_keepalive:
    resume_timeout: 24h
    wake_on_timeout: true
  mod_apush:
    grace_period: 120      # seconds; 0 turns it off
    push_window: 20        # seconds; 0 turns it off
    unacked_message: 5     # seconds; 0 turns it off
    unacked_call: 2        # seconds; 0 turns it off
    stale_after: 30        # days; 0 turns it off

then: systemctl restart ejabberd   (a first install or an upgrade of the
module adds hooks and a process only a module start registers; a change
of the options alone takes ejabberdctl reload_config)

The push service (apushd) connects as an XEP-0114 component (push.<domain>);
see anotherim-server/compose.yaml and env.sh.

This package depends on exactly ejabberd $DEPENDS: rebuild it
(anotherim-server: make module-deb) for any other ejabberd release.
EOF

cat > /tmp/README.component-iq <<EOF
mod_component_iq $COMPONENT_IQ_VERSION -- a privileged component'"'"'s own iqs, for ejabberd 26.09 (ProcessOne .deb)

ejabberd'"'"'s mod_privilege drops every iq a component it trusts (XEP-0356)
sends to a bare JID that is not a host of the server, wrapped in a
<privileged_iq/> or not (ejabberd 26.09, processone/ejabberd#4472): the
Telegram gateway'"'"'s upload slots on upload.<domain> and its sticker packs
on pubsub.<domain> among them. This module lets an iq that wraps no
<privileged_iq/> go as it is. It is only needed where mod_privilege grants a
component privileges; without mod_privilege nothing is dropped.

In /opt/ejabberd/conf/ejabberd.yml, under modules:

  mod_component_iq: {}

then: ejabberdctl reload_config   (or restart ejabberd)

This package depends on exactly ejabberd $DEPENDS: rebuild it
(anotherim-server: make module-deb) for any other ejabberd release.
EOF

cat > /tmp/README.schedule <<EOF
mod_schedule $SCHEDULE_VERSION -- scheduled messages for ejabberd 26.09 (ProcessOne .deb)

A user'"'"'s message held by the server and sent at the time they chose, as
the user (urn:tacky:schedule:0, the another.im apps'"'"' "Schedule message"):
from the user'"'"'s bare JID, into their archive (mod_mam) and as a sent carbon
to each of their devices (mod_carboncopy). Listed, changed, cancelled or
sent now from any device; every change is told to all of them. In rooms
only where the user is a MUC/Sub subscriber (mod_muc'"'"'s
allow_subscription). The domain'"'"'s disco#info lists the feature.

No database to set up: the held messages are kept in Mnesia, like
ejabberd'"'"'s own offline messages, in one table, "schedule", which the
module makes at its first start. On a cluster the table is on every node
that runs the module (disc_copies, as ejabberd'"'"'s tables are copied when
a node joins with ejabberdctl join_cluster), every node'"'"'s timer looks,
and each message is claimed in a Mnesia transaction before it is sent, so
it goes once; a node that dies while it sends one leaves it to another
after a minute, and what fell due while the whole cluster was down goes
when the first node starts. Install the package on every node.

A server that keeps its modules in SQL can keep this one there too, with
db_type: sql under mod_schedule (SQLite or PostgreSQL, sql_type set; the
table is made the same way).

Then, under modules:

  mod_schedule:
    max_horizon: 31536000   # seconds ahead: a year
    max_per_chat: 100
    max_total: 500
    max_bytes: 262144       # the submitted message, serialised
    pass_through:           # gateways that schedule themselves: a message
      - "telegram.@HOST@"   # for one is redirected there, never held here

pass_through names the Telegram gateway (tackygram) as it connects to this
server; keep the line even without the gateway. Keep mod_mam,
mod_carboncopy, mod_offline and mod_privacy (all in ProcessOne'"'"'s
default configuration): the module starts after them and releases
through them.

then ejabberdctl reload_config, or restart ejabberd (systemctl restart
ejabberd), on each node.

This package depends on exactly ejabberd $DEPENDS: rebuild it
(anotherim-server: make module-deb) for any other ejabberd release.
EOF

cat > /tmp/README.client-access <<EOF
mod_client_access $CLIENT_ACCESS_VERSION -- XEP-0494 client access management for ejabberd 26.09 (ProcessOne .deb)

A user sees what has access to their own account and ends it (XEP-0494,
urn:xmpp:cam:0; the another.im apps'"'"' "End session"): every live
session (its device and software as its SASL2 user agent named them, its
address, since when), sessions waiting for XEP-0198 resumption
("hibernated"), clients holding a FAST token (XEP-0484, mod_auth_fast) and
push registrations (XEP-0357, mod_push). Revoking one deletes its FAST
tokens and push registrations and ends its sessions, a hibernated one
without resumption, so it can come back only with the password. Only
the account'"'"'s owner is answered; the account'"'"'s disco#info lists
the feature to its owner.

A client is remembered in Mnesia (one small table, "client_access", made at
the module'"'"'s first start, copied to every node of a cluster) for
keep_for after it was last seen, so one not connected is still listed;
the address of one not connected is kept only with store_ip. A live
session'"'"'s address is ejabberd'"'"'s own session record'"'"'s and is
always listed. Install the package on every node.

In /opt/ejabberd/conf/ejabberd.yml, under modules (mod_auth_fast is not in
ProcessOne'"'"'s default configuration; without it there are no FAST
tokens to list or revoke):

  mod_auth_fast: {}
  mod_client_access:
    keep_for: 30days        # 0 remembers nothing past the session
    store_ip: false

then: ejabberdctl reload_config   (or restart ejabberd), on each node.

This package depends on exactly ejabberd $DEPENDS: rebuild it
(anotherim-server: make module-deb) for any other ejabberd release.
EOF

cat > /tmp/README.sip <<EOF
mod_sip $SIP_VERSION -- ejabberd 26.09'"'"'s SIP registrar and proxy with SIP credentials of their own (ProcessOne .deb)

The release'"'"'s mod_sip (with mod_sip_opt and mod_sip_proxy) with two
options more:

  sip_credentials  an account'"'"'s SIP digest credential, independent of its
                   XMPP password: "user@host" mapped to the SIP password in
                   plaintext or "HA1:" and the 32 hex digits of
                   MD5("user:realm:password"); the realm is the host. An
                   account not listed is authenticated against its XMPP
                   password as before, which needs that password stored in
                   plaintext: under auth_password_format: scram it cannot
                   use SIP at all.
  access           the access rule (default all) an account must match to
                   REGISTER or to send an authenticated request as a local
                   sender through the proxy; a refused one is answered 403.

and three changes without options: the digest nonce is checked (minted by
this server, the realm'"'"'s, at most five minutes old: an older one is
challenged again with stale=true), a request within a dialog set up through
the proxy that carries the Record-Route it signed (a BYE, re-INVITE, UPDATE
or INFO) needs no new Proxy-Authorization, as the ACK never did, and a fork
skips a branch whose connection is gone instead of failing whole.

This package replaces the release'"'"'s mod_sip.beam, mod_sip_opt.beam and
mod_sip_proxy.beam: it diverts them (dpkg-divert --list shows it) to *.beam.distrib, which
ejabberd never loads, and removing the package puts them back.

In /opt/ejabberd/conf/ejabberd.yml, a listener (TLS with the host'"'"'s
certificate):

  listen:
    -
      port: 5061
      ip: "::"
      module: ejabberd_sip
      tls: true

an access rule:

  acl:
    sip_users:
      user:
        - tackysip
        - pbx
  access_rules:
    sip_users:
      allow: sip_users

and, under modules (an HA1: printf %s "tackysip:example.com:PASSWORD" | md5sum):

  mod_sip:
    access: sip_users
    sip_credentials:
      "tackysip@example.com": "HA1:..."
      "pbx@example.com": "HA1:..."

then: systemctl restart ejabberd   (the module'"'"'s code is replaced; a change
of the options alone takes ejabberdctl reload_config)

This package depends on exactly ejabberd $DEPENDS: rebuild it
(anotherim-server: make module-deb) for any other ejabberd release.
EOF

# the release'"'"'s own beams, owned by the ejabberd package, out of the way
# on install and back on removal
cat > /tmp/ejabberd-mod-sip.preinst <<EOF
#!/bin/sh
set -e
if [ "\$1" = install ] || [ "\$1" = upgrade ]; then
    for beam in mod_sip mod_sip_opt mod_sip_proxy; do
        dpkg-divert --package ejabberd-mod-sip --add --rename --divert $RELEASE_DIR/\$beam.beam.distrib $RELEASE_DIR/\$beam.beam
    done
fi
EOF
cat > /tmp/ejabberd-mod-sip.postrm <<EOF
#!/bin/sh
set -e
if [ "\$1" = remove ] || [ "\$1" = abort-install ] || [ "\$1" = disappear ]; then
    for beam in mod_sip mod_sip_opt mod_sip_proxy; do
        dpkg-divert --package ejabberd-mod-sip --remove --rename --divert $RELEASE_DIR/\$beam.beam.distrib $RELEASE_DIR/\$beam.beam
    done
fi
EOF

pack ejabberd-mod-apush "$APUSH_VERSION" "Description: another.im push plugin for ejabberd (mod_apush, mod_apush_muc)
 Decides what another.im devices are woken for and seals what they are told;
 a plugin for ejabberd'"'"'s mod_push (XEP-0357) publishing to apushd, with
 mod_apush_muc for mentions. Built for ProcessOne'"'"'s ejabberd 26.09-1
 package (/opt/ejabberd-26.09)." /tmp/README.apush mod_apush mod_apush_muc
pack ejabberd-mod-component-iq "$COMPONENT_IQ_VERSION" "Description: a privileged component'"'"'s own iqs reach the domain'"'"'s services (mod_component_iq)
 Lets an iq a component trusted by mod_privilege sends to pubsub.<domain> or
 upload.<domain> through instead of being dropped (processone/ejabberd#4472).
 Built for ProcessOne'"'"'s ejabberd 26.09-1 package (/opt/ejabberd-26.09)." /tmp/README.component-iq mod_component_iq
pack ejabberd-mod-schedule "$SCHEDULE_VERSION" "Description: scheduled messages for ejabberd (mod_schedule)
 Holds a user'"'"'s message and sends it later as the user, into the archive and
 the carbons (urn:tacky:schedule:0, another.im); kept in Mnesia, sent once over
 a cluster. Built for ProcessOne'"'"'s ejabberd 26.09-1 package (/opt/ejabberd-26.09)." /tmp/README.schedule mod_schedule mod_schedule_mnesia mod_schedule_sql
pack ejabberd-mod-client-access "$CLIENT_ACCESS_VERSION" "Description: XEP-0494 client access management for ejabberd (mod_client_access)
 Lists a user'"'"'s sessions, hibernated sessions, FAST tokens and push
 registrations to the user, and revokes one: tokens and registrations deleted,
 sessions ended. Built for ProcessOne'"'"'s ejabberd 26.09-1 package (/opt/ejabberd-26.09)." /tmp/README.client-access mod_client_access
pack ejabberd-mod-sip "$SIP_VERSION" "Description: ejabberd'"'"'s SIP registrar and proxy with SIP credentials of their own (mod_sip)
 The release'"'"'s mod_sip with per-account SIP digest credentials independent of
 the XMPP passwords (which ejabberd stores SCRAM'"'"'ed) and an access rule on who
 may use SIP, checked nonces, in-dialog requests on the signed Route, robust
 forks; replaces (diverts) the release'"'"'s mod_sip, mod_sip_opt, mod_sip_proxy.
 Built for ProcessOne'"'"'s ejabberd 26.09-1 package (/opt/ejabberd-26.09)." /tmp/README.sip mod_sip mod_sip_opt mod_sip_proxy
'
