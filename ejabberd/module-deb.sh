#!/bin/sh
# make module-deb: this repository's ejabberd modules as Debian packages for
# an existing ejabberd installed from ProcessOne's .deb
# (/opt/ejabberd-26.09), for a server that does not run this repository's
# image. Four packages, one per concern:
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
#   ejabberd-patch-captcha-pow  not a module: the release's own
#                               ejabberd_captcha, mod_register_web and
#                               mod_muc_room with
#                               ejabberd/patches/ applied (a captcha-protected
#                               room's join challenge carries captcha_pow's
#                               proof of work), over the release's beams
#
# The patch package replaces three files the ejabberd package owns, so it
# moves them aside with dpkg-divert (preinst; to <file>.distrib, which the
# code loader never reads) and puts them back when it is removed (postrm).
# While the diversion stands, a reinstall of ejabberd 26.09-1 writes its own
# beams to the .distrib names and leaves the patched ones in place; another
# ejabberd release cannot go under it (Depends: exactly 26.09-1, and a new
# release has a new ebin directory anyway): remove the package first, and
# rebuild it for that release while upstream does not carry the change.
#
# The beams are the image's own: the Dockerfile's build stage compiles them
# with the release's erl and runs their eunit suites, and this packs that
# stage's output, so the packages and the image cannot drift apart. They go
# beside the release's own modules (/opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin),
# which is on the code path without any configuration; each package depends
# on exactly ejabberd 26.09-1, since a beam is compiled against one release
# and its Erlang, and a newer ejabberd must not be installed under it
# unnoticed. Each package's version is stamped from its own module's last
# commit, so a change to one does not renumber the other:
# 0~YYYYMMDD.HHMMSS.<hash>+ejabberd26.09, the date and time of that commit
# (the committer's, in the commit's own zone, as the date alone was before)
# and the short hash of the tree built. The time keeps two builds of one day
# in order: with the date alone the hash's text decided, and dpkg took
# 0~20261117.1d9f6f6, the newer, for a downgrade of 0~20261117.b4b50f2. Any
# old-style version of an earlier day sorts below the new ones; a module whose
# last commit is the same sorts by the hash as before (its beams the same).
# A tree with uncommitted changes in the module gets .dirty after the hash. The configuration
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
    stamp=$(git -C "$here" log -1 --format=%cd --date=format:%Y%m%d.%H%M%S -- "$@" 2>/dev/null || true)
    stamp=${stamp:-$(date +%Y%m%d.%H%M%S)}
    echo "0~${stamp}.${commit}${dirty}+ejabberd${ejabberd_version%-*}"
}
apush_version=$(version ejabberd/modules/mod_apush)
component_iq_version=$(version ejabberd/modules/mod_component_iq)
schedule_version=$(version ejabberd/modules/mod_schedule)
client_access_version=$(version ejabberd/modules/mod_client_access)
captcha_pow_version=$(version ejabberd/patches)

"$engine" build --target build -t "$tag" -f "$here/ejabberd/Dockerfile" "$here"
mkdir -p "$here/$out"
"$engine" run --rm -v "$here/$out:/out" -e APUSH_VERSION="$apush_version" -e COMPONENT_IQ_VERSION="$component_iq_version" \
    -e SCHEDULE_VERSION="$schedule_version" -e CLIENT_ACCESS_VERSION="$client_access_version" \
    -e CAPTCHA_POW_VERSION="$captcha_pow_version" \
    -e DEPENDS="ejabberd (= $ejabberd_version)" -e RELEASE_DIR="$release_dir" "$tag" sh -eu -c '
# pack PACKAGE VERSION SUMMARY README-FILE BEAM...: one .deb into /out
pack() {
    name=$1; ver=$2; summary=$3; readme=$4; shift 4
    pkg=/tmp/pkg-$name
    rm -rf "$pkg"
    mkdir -p "$pkg/DEBIAN" "$pkg$RELEASE_DIR" "$pkg/usr/share/doc/$name"
    for beam in "$@"; do install -m 0644 "/build/out/$beam.beam" "$pkg$RELEASE_DIR/$beam.beam"; done
    install -m 0644 "$readme" "$pkg/usr/share/doc/$name/README"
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
    if [ -n "${DIVERT:-}" ]; then
        { echo "#!/bin/sh"; echo "set -e"
          echo "if [ \"\$1\" = install ] || [ \"\$1\" = upgrade ]; then"
          for beam in "$@"; do
              echo "    dpkg-divert --package $name --add --rename --divert $RELEASE_DIR/$beam.beam.distrib $RELEASE_DIR/$beam.beam >/dev/null"
          done
          echo "fi"; } > "$pkg/DEBIAN/preinst"
        { echo "#!/bin/sh"; echo "set -e"
          echo "if [ \"\$1\" = remove ] || [ \"\$1\" = abort-install ] || [ \"\$1\" = disappear ]; then"
          for beam in "$@"; do
              echo "    dpkg-divert --package $name --remove --rename --divert $RELEASE_DIR/$beam.beam.distrib $RELEASE_DIR/$beam.beam >/dev/null"
          done
          echo "fi"; } > "$pkg/DEBIAN/postrm"
        chmod 0755 "$pkg/DEBIAN/preinst" "$pkg/DEBIAN/postrm"
    fi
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
and publishes it to the push service the client registered (apushd).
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

then: ejabberdctl reload_config   (or restart ejabberd)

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

cat > /tmp/README.captcha-pow <<EOF
ejabberd-patch-captcha-pow $CAPTCHA_POW_VERSION -- captcha_pow in room join challenges, for ejabberd 26.09 (ProcessOne .deb)

ejabberd 26.09'"'"'s captcha_pow (XEP-0158 SHA-256 hashcash, processone/ejabberd#4594)
reaches only the registration form. With this package a captcha-protected
room'"'"'s join challenge carries the proof of work too (beside the image when
captcha_cmd is set, alone otherwise, bound to the occupant JID), which the
another.im clients solve by themselves, and with captcha_pow alone (no
captcha_cmd) a room can be made captcha-protected at all; before, it could
not, and anyone joined. It is ejabberd'"'"'s own ejabberd_captcha and
mod_register_web with anotherim-server'"'"'s ejabberd/patches/ applied, built
with the release'"'"'s erl: the same beams anotherim-server'"'"'s image carries.
Its mod_muc_room answers a MUC/Sub subscribe that passed the room'"'"'s CAPTCHA;
the release'"'"'s took the answer for the room'"'"'s state and the room died at its
next stanza, every occupant with it.

The release'"'"'s three beams are diverted (dpkg-divert) to
$RELEASE_DIR/<name>.beam.distrib
and come back when this package is removed.

No configuration: captcha_pow (top level of ejabberd.yml) is what it reads.
The code is loaded at start: restart ejabberd after installing or removing
(systemctl restart ejabberd, or ejabberdctl restart).

This package depends on exactly ejabberd $DEPENDS. To move to another
ejabberd release, remove this package first (apt remove
ejabberd-patch-captcha-pow), upgrade, and rebuild it for that release
(anotherim-server: make module-deb) unless upstream has the change.
EOF

DIVERT=1
pack ejabberd-patch-captcha-pow "$CAPTCHA_POW_VERSION" "Description: captcha_pow in ejabberd room join challenges (patched ejabberd_captcha)
 ejabberd 26.09'"'"'s ejabberd_captcha and mod_register_web with anotherim-server'"'"'s
 patch: a captcha-protected room challenges with the XEP-0158 proof of work
 (captcha_pow); mod_muc_room answers a MUC/Sub subscribe let through the
 CAPTCHA instead of dying. Diverts the release'"'"'s three beams. Built for
 ProcessOne'"'"'s ejabberd 26.09-1 package (/opt/ejabberd-26.09)." /tmp/README.captcha-pow ejabberd_captcha mod_register_web mod_muc_room
DIVERT=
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
'
