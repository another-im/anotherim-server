#!/bin/sh
# make module-deb: this repository's ejabberd modules as Debian packages for
# an existing ejabberd installed from ProcessOne's .deb
# (/opt/ejabberd-26.09), for a server that does not run this repository's
# image. Eleven packages, one per concern:
#
#   ejabberd-mod-apush          mod_apush, the push plugin, with its helper
#                               mod_apush_muc (reads a room's salt for the
#                               XEP-0421 occupant ids the mentions need)
#   ejabberd-mod-component-iq   mod_component_iq, which lets a component's
#                               own iqs reach pubsub.<domain> and
#                               upload.<domain> under mod_privilege
#   ejabberd-mod-schedule       mod_schedule with its Mnesia and SQL
#                               backends, scheduled messages
#                               (https://ns.another.im/schedule/0)
#   ejabberd-mod-client-access  mod_client_access, XEP-0494 client access
#                               management: a user's sessions, FAST tokens
#                               and push registrations listed and revoked
#   ejabberd-mod-guests         mod_guests, what an anonymous session (the
#                               group rooms' guests) may do: write only to
#                               itself, the domain and the rooms; proof of
#                               work before it, a rate per address and a cap;
#                               what a crash left swept at start
#   ejabberd-mod-tombstones     mod_tombstones with its Mnesia and SQL
#                               backends: a deleted account's username is
#                               never registered again
#   ejabberd-mod-asip           mod_asip, the XMPP-to-SIP phone gateway inside
#                               ejabberd (mod_asip_call, mod_asip_registrar,
#                               mod_asip_opt, mod_asip_sdp, mod_asip_jingle):
#                               numbers as <number>@sip.<domain>, the PBX
#                               registered with ejabberd as its SIP peer
#   ejabberd-mod-megolm         mod_megolm, the server's side of
#                               https://ns.another.im/megolm/0: the claim of
#                               the accounts' devices' one-time keys from
#                               their PEP pool, needed with or without the
#                               Matrix gateway (which depends on it)
#   ejabberd-mod-pep-quota      mod_pep_quota, a byte quota on what an
#                               account keeps in its PEP: a publish past it
#                               refused, nothing evicted
#   ejabberd-mod-matrix-gw      the fork of the release's Matrix gateway
#                               (mod_matrix_gw*, upstream's names), in a
#                               directory of its own that ejabberdctl.cfg puts
#                               first on the code path (-pa), so its beams
#                               shadow the release's without a file of the
#                               release's package replaced
#   ejabberd-patch-captcha-pow  not a module: the release's own
#                               ejabberd_captcha, mod_register_web,
#                               mod_muc_room, mod_muc, mod_muc_opt and
#                               mod_privilege, ejabberd_auth_anonymous,
#                               mod_register, mod_invites_register,
#                               mod_last, mod_roster, mod_pubsub,
#                               ejabberd_c2s, mod_blocking, mod_mam,
#                               mod_carboncopy, ejabberd_config
#                               and the option modules with
#                               ejabberd/patches/ applied, and its xmpp
#                               library's xmpp, xmpp_config and
#                               xmpp_sasl_anonymous and xmpp_stream_in
#                               with the xmpp-*.patch
#                               (a captcha-protected room's join challenge
#                               carries captcha_pow's proof of work; a user
#                               who solved it is let back in for
#                               captcha_grace_period; a MUC/Sub subscribe
#                               that passed it is answered; a component's
#                               plain iqs and payload-less results pass
#                               mod_privilege, processone/ejabberd#4651; a
#                               stream resumption no longer waits a second for
#                               the session it resumes, mod_stream_mgmt; a
#                               SASL ANONYMOUS user's data removed at
#                               logout, no password set by it, its name
#                               set by anonymous_username; a contact
#                               approved last hears the user's PEP events,
#                               mod_roster; a stanza to a blocked JID is
#                               refused with XEP-0191's <blocked/>, and a
#                               message to one neither archived nor
#                               carboned; captcha_pow solved on the
#                               challenge's web page; an invitation
#                               registers with no CAPTCHA; a local contact
#                               coming online gets the user's last PEP
#                               items, and an explicit subscriber gets them
#                               from the owner's JID, mod_pubsub),
#                               the
#                               release's other files that include the
#                               patched mod_muc_room.hrl (mod_mam,
#                               mod_mam_sql, mod_muc_admin, mod_muc_log,
#                               mod_muc_rtbl) rebuilt against it, and that
#                               header, over the release's own
#
# The patch package replaces files the ejabberd package owns, so it moves
# them aside with dpkg-divert (preinst; to <file>.distrib, which the code
# loader never reads) and puts them back when it is removed (postrm); a
# file an older version diverted and this one no longer carries goes back
# to the release when this one is configured (postinst).
# mod_apush_muc reads a room's #state{} and is compiled against the patched
# header, so ejabberd-mod-apush depends on a patch package with that header
# (and the patch package breaks an ejabberd-mod-apush built before the
# header's last change, whose beam reads another record): both keyed on the
# version of that change, not on either package's own (header_version below).
# While the diversion stands, a reinstall of ejabberd 26.09-1 writes its own
# beams to the .distrib names and leaves the patched ones in place; another
# ejabberd release cannot go under it (Depends: exactly 26.09-1, and a new
# release has a new ebin directory anyway): remove the package first, and
# rebuild it for that release while upstream does not carry the change.
#
# The beams are ejabberd/deb.Dockerfile's build stage's: it compiles them
# with the release's erl and runs their eunit suites, and this packs that
# stage's output. (The image, ejabberd/Dockerfile, builds the same module
# sources against upstream's master and the patches master lacks.) They go
# beside the release's own modules (/opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin),
# which is on the code path without any configuration (the Matrix gateway's
# in /opt/ejabberd-26.09/lib/anotherim-mod_matrix_gw/ebin); each package depends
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
tag=${MODULE_DEB_TAG:-anotherim-modules-build:local}

# version DIR...: the package version for the modules in DIR..., from their last commit
version() {
    dirty=$(git -C "$here" diff --quiet -- "$@" 2>/dev/null || echo .dirty)
    stamp=$(git -C "$here" log -1 --format=%cd --date=format:%Y%m%d.%H%M%S -- "$@" 2>/dev/null || true)
    stamp=${stamp:-$(date +%Y%m%d.%H%M%S)}
    echo "0~${stamp}.${commit}${dirty}+ejabberd${ejabberd_version%-*}"
}
# The patches that change a header (today only ejabberd-muc-captcha-grace.patch,
# #4659: a field added to mod_muc_room.hrl's #state{}) and the version of the
# last commit that changed one, without its hash: 0~YYYYMMDD.HHMMSS. A beam
# built on a header has to run with the patch package's beams of that same
# header, and with no other: mod_apush_muc includes mod_muc_room.hrl, so
# ejabberd-mod-apush's build changes with these patches (and not with the
# others), it depends on a patch package at least this version, and the patch
# package breaks an ejabberd-mod-apush older than it. Keyed on the header's
# change, not on the patch package's own version: a patch that changes no
# header (#4651, mod_privilege) gives a new patch package that the installed
# ejabberd-mod-apush goes on running with, and a new ejabberd-mod-apush that
# the installed patch package satisfies, so either installs alone.
header_patches=$(cd "$here" && grep -l '^+++ b/include/' ejabberd/patches/*.patch | tr '\n' ' ')
# No patch changing a header: no version at all, and neither the Breaks nor
# the Depends below (mod_apush_muc is built on the release's own header, so
# any ejabberd-mod-apush runs with any patch package). Without the guard,
# `git log -- ` with no path is the whole tree's last commit, and the Breaks
# would refuse every ejabberd-mod-apush built before it.
header_version=
if [ -n "${header_patches% }" ]; then
    # shellcheck disable=SC2086
    header_stamp=$(git -C "$here" log -1 --format=%cd --date=format:%Y%m%d.%H%M%S -- $header_patches 2>/dev/null || true)
    header_version=0~${header_stamp:-$(date +%Y%m%d.%H%M%S)}
fi
# shellcheck disable=SC2086
apush_version=$(version ejabberd/modules/mod_apush $header_patches)
component_iq_version=$(version ejabberd/modules/mod_component_iq)
schedule_version=$(version ejabberd/modules/mod_schedule)
client_access_version=$(version ejabberd/modules/mod_client_access)
guests_version=$(version ejabberd/modules/mod_guests)
tombstones_version=$(version ejabberd/modules/mod_tombstones)
asip_version=$(version ejabberd/modules/mod_asip)
matrix_gw_version=$(version ejabberd/modules/mod_matrix_gw)
megolm_version=$(version ejabberd/modules/mod_megolm)
pep_quota_version=$(version ejabberd/modules/mod_pep_quota)
captcha_pow_version=$(version ejabberd/patches)

# the fork's federation/v1/version names its last commit, as in the image (the Makefile's)
matrix_gw_stamp=$(git -C "$here" log -1 --format=%h -- ejabberd/modules/mod_matrix_gw 2>/dev/null || true)
matrix_gw_stamp=${matrix_gw_stamp:-unknown}$(git -C "$here" diff --quiet HEAD -- ejabberd/modules/mod_matrix_gw 2>/dev/null || echo .dirty)

"$engine" build --target build --ulimit nofile=1024:4096 --build-arg MATRIX_GW_STAMP="$matrix_gw_stamp" -t "$tag" -f "$here/ejabberd/deb.Dockerfile" "$here"
mkdir -p "$here/$out"
# the packages of an earlier build go: each build is versioned by its commit,
# and two sets in dist/ would make the test's globs ambiguous
rm -f "$here/$out"/ejabberd-mod-*_0~*.deb "$here/$out"/ejabberd-patch-*_0~*.deb
"$engine" run --rm -v "$here/$out:/out" -e APUSH_VERSION="$apush_version" -e COMPONENT_IQ_VERSION="$component_iq_version" \
    -e SCHEDULE_VERSION="$schedule_version" -e CLIENT_ACCESS_VERSION="$client_access_version" -e GUESTS_VERSION="$guests_version" -e TOMBSTONES_VERSION="$tombstones_version" -e ASIP_VERSION="$asip_version" \
    -e MEGOLM_VERSION="$megolm_version" -e PEP_QUOTA_VERSION="$pep_quota_version" -e MATRIX_GW_VERSION="$matrix_gw_version" -e MATRIX_GW_DIR=/opt/ejabberd-26.09/lib/anotherim-mod_matrix_gw/ebin \
    -e CAPTCHA_POW_VERSION="$captcha_pow_version" -e HEADER_VERSION="$header_version" \
    -e DEPENDS="ejabberd (= $ejabberd_version)" -e RELEASE_DIR="$release_dir" -e INCLUDE_DIR="${release_dir%/ebin}/include" \
    -e XMPP_DIR=/opt/ejabberd-26.09/lib/xmpp-1.13.5/ebin "$tag" sh -eu -c '
# pack PACKAGE VERSION SUMMARY README-FILE BEAM...: one .deb into /out, the
# beams into $dest (the release'"'"'s ebin unless set); with HEADERS, those
# of /build/patched-include into the release'"'"'s include (diverted with
# DIVERT, as the beams); with XMPP_BEAMS, those of /build/out-xmpp into the
# xmpp library'"'"'s ebin (XMPP_DIR, diverted too); MORE_DEPENDS and BREAKS
# add to the control file
dest=$RELEASE_DIR
HEADERS= XMPP_BEAMS= MORE_DEPENDS= BREAKS=
pack() {
    name=$1; ver=$2; summary=$3; readme=$4; shift 4
    pkg=/tmp/pkg-$name
    rm -rf "$pkg"
    mkdir -p "$pkg/DEBIAN" "$pkg$dest" "$pkg/usr/share/doc/$name"
    for beam in "$@"; do install -m 0644 "/build/out/$beam.beam" "$pkg$dest/$beam.beam"; done
    diverted=
    for beam in "$@"; do diverted="$diverted $RELEASE_DIR/$beam.beam"; done
    if [ -n "$HEADERS" ]; then
        mkdir -p "$pkg$INCLUDE_DIR"
        for h in $HEADERS; do
            install -m 0644 "/build/patched-include/$h" "$pkg$INCLUDE_DIR/$h"
            diverted="$diverted $INCLUDE_DIR/$h"
        done
    fi
    if [ -n "$XMPP_BEAMS" ]; then
        test -d "$XMPP_DIR"
        mkdir -p "$pkg$XMPP_DIR"
        for beam in $XMPP_BEAMS; do
            install -m 0644 "/build/out-xmpp/$beam.beam" "$pkg$XMPP_DIR/$beam.beam"
            diverted="$diverted $XMPP_DIR/$beam.beam"
        done
    fi
    install -m 0644 "$readme" "$pkg/usr/share/doc/$name/README"
    size=$(du -sk "$pkg" | cut -f1)
    cat > "$pkg/DEBIAN/control" <<EOF
Package: $name
Version: $ver
Architecture: amd64
Maintainer: another.im <pd@narayana.im>
Depends: $DEPENDS${MORE_DEPENDS:+, $MORE_DEPENDS}
${BREAKS:+Breaks: $BREAKS
}Installed-Size: $size
Section: net
Priority: optional
Homepage: https://dev.another.im/another-im/anotherim-server
$summary
EOF
    if [ -n "${DIVERT:-}" ]; then
        { echo "#!/bin/sh"; echo "set -e"
          echo "if [ \"\$1\" = install ] || [ \"\$1\" = upgrade ]; then"
          for f in $diverted; do
              echo "    dpkg-divert --package $name --add --rename --divert $f.distrib $f >/dev/null"
          done
          echo "fi"; } > "$pkg/DEBIAN/preinst"
        # postinst, configured: a file an older version diverted and this
        # one does not carry is the release file again (the older copy
        # deleted first where dpkg left it); postrm, removed: every
        # diversion the package
        # holds, any older version left included
        list=$(echo $diverted)
        held="dpkg-divert --list $name | sed -n \"s|^diversion of \\([^ ]*\\) to \\([^ ]*\\) by $name\\\$|\\1 \\2|p\""
        cat > "$pkg/DEBIAN/postinst" <<EOS
#!/bin/sh
set -e
if [ "\$1" = configure ]; then
    $held | while read -r f to; do
        case " $list " in *" \$f "*) continue ;; esac
        if [ -e "\$to" ]; then rm -f "\$f"; fi
        dpkg-divert --package $name --remove --rename --divert "\$to" "\$f" >/dev/null
    done
fi
EOS
        cat > "$pkg/DEBIAN/postrm" <<EOS
#!/bin/sh
set -e
if [ "\$1" = remove ] || [ "\$1" = abort-install ] || [ "\$1" = disappear ]; then
    $held | while read -r f to; do
        dpkg-divert --package $name --remove --rename --divert "\$to" "\$f" >/dev/null
    done
fi
EOS
        chmod 0755 "$pkg/DEBIAN/preinst" "$pkg/DEBIAN/postinst" "$pkg/DEBIAN/postrm"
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
one more after push_window), pushes a new presence subscription request
(kind subscribe, once per requester) to a device whose session is not
active, seals the summary to the device'"'"'s key,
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
    read_push: true        # false turns it off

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
the user (https://ns.another.im/schedule/0, the another.im apps'"'"' "Schedule message"):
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
    access: accounts        # who may schedule; the default (local where no
                            # access rule accounts is defined)
    max_horizon: 31536000   # seconds ahead: a year
    max_per_chat: 100
    max_total: 500
    max_bytes: 262144       # the submitted message, serialised
    pass_through:           # gateways that schedule themselves: a message
      - "telegram.@HOST@"   # for one is redirected there, never held here

pass_through names the Telegram gateway (tackygram) as it connects to this
server; keep the line even without the gateway. On a host that takes
anonymous logins, access names a rule that denies them (accounts:
- deny: anonymous, - allow: local, with an ACL anonymous matching the
guests'"'"' names), or a guest could have a message sent as itself to anyone
later. Keep mod_mam,
mod_carboncopy, mod_offline and mod_privacy (all in ProcessOne'"'"'s
default configuration): the module starts after them and releases
through them.

then ejabberdctl reload_config, or restart ejabberd (systemctl restart
ejabberd), on each node.

This package depends on exactly ejabberd $DEPENDS: rebuild it
(anotherim-server: make module-deb) for any other ejabberd release.
EOF

cat > /tmp/README.guests <<EOF
mod_guests $GUESTS_VERSION -- what anonymous sessions may do, for ejabberd 26.09 (ProcessOne .deb)

For a host that takes SASL ANONYMOUS logins beside its accounts (the
another.im group rooms'"'"' guests). Keyed on the session'"'"'s own auth_module,
never on the user'"'"'s name:

- a guest writes only to its own JIDs, the bare domain and the services
  named (the rooms); anything else, presence subscriptions, push
  enables and scheduled messages (mod_schedule) are refused not-allowed,
  so nothing goes to another user, a component or another server; of the
  domain it may ask only disco, ping, time, version, last activity, the
  server'"'"'s vCard and a roster invitation (not TURN, XEP-0215, an
  invitation that creates an account, registration or any other iq);
- where anonymous logins are on, no account of a guest'"'"'s name is
  registered by any path (in band, an invitation, ejabberdctl register,
  the admin API): none that starts with anonymous_username'"'"'s prefix
  (guest-; with an empty prefix, none of exactly its hex characters) and,
  for this release, none of the release'"'"'s guests'"'"' digits (16 or
  more);
- proof of work before the session (anonymous_pow, captcha_pow'"'"'s unit;
  auto is captcha_pow'"'"'s): a pow stream feature
  (https://ns.another.im/pow/0) solved in the ANONYMOUS trace as
  pow:LABEL:COUNTER;
- max_logins_per_ip anonymous logins per address in each login_window,
  max_sessions guests on the node at once;
- at start, the rows of guests a stop or crash left behind are removed.

Needs ejabberd-patch-captcha-pow of this release (its
ejabberd-sasl-anonymous.patch removes a guest'"'"'s data when it leaves,
and ejabberd-anonymous-username.patch names the guests). In
/opt/ejabberd/conf/ejabberd.yml, at the top level (a global option):

  anonymous_username:
    prefix: guest-
    hex: 16

and the ACL anonymous for both shapes:

  acl:
    anonymous:
      user_regexp:
        - "^guest-[0-9a-f]+$"
        - "^[0-9]{16,}$"

and, under the guests'"'"' host'"'"'s host_config (anotherim-server'"'"'s README
"Guests" has the whole recipe):

  modules:
    mod_guests:
      services: [conference.example.org, mux.example.org]
      max_logins_per_ip: 20
      login_window: 60
      max_sessions: 1000
      anonymous_pow: auto

then: ejabberdctl reload_config   (or restart ejabberd), on each node.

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

cat > /tmp/README.tombstones <<EOF
mod_tombstones $TOMBSTONES_VERSION -- deleted usernames never registered again, for ejabberd 26.09 (ProcessOne .deb)

Whoever registers the username of a deleted account inherits what the name
still owns elsewhere: a gateway'"'"'s link (the Telegram gateway'"'"'s, made
while the gateway was down), room affiliations, entries in other people'"'"'s
rosters, bookmarks, OMEMO trust. With this module the removal of an
account, by any path (XEP-0077 <remove/> from a client, ejabberdctl
unregister, the admin API, delete_old_users), leaves a tombstone for
user@host with the time, and a registration of that name is refused:

  in band (XEP-0077, with or without an invitation)
                      a <conflict/> "This username was used before and
                      cannot be registered again", after the proof of work
  ejabberdctl register, the admin API
                      "Can'"'"'t register user ...: Not allowed" (ejabberd'"'"'s
                      own text); the server'"'"'s log says it was a tombstone
  the web forms (mod_register_web, an invitation'"'"'s landing page)
                      "Not allowed"

The operator lists the tombstones and frees a name by hand:

  ejabberdctl list_tombstones <host>        the names, each with when it was deleted
  ejabberdctl remove_tombstone <user> <host>

No database to set up: the tombstones are kept in Mnesia, in one table,
"tombstone", which the module makes at its first start, on every node of
a cluster. A server that keeps its modules in SQL can keep them there with
db_type: sql (SQLite or PostgreSQL, sql_type set; the table "tombstones" is
made the same way; with another sql_type the module does not start).
Install the package on every node.

In /opt/ejabberd/conf/ejabberd.yml, under modules:

  mod_tombstones: {}

or, on a host that takes anonymous logins too (ejabberd-mod-guests), only
for the accounts, so a guest'"'"'s removal at every logout leaves no row:

  mod_tombstones:
    access: accounts         # an access rule: deny anonymous, allow local

or, for names that come back after a while,

  mod_tombstones:
    expire: 365days        # the default is infinity: never

then: systemctl restart ejabberd   (or ejabberdctl reload_config), on each
node. Accounts removed before the module ran have no tombstone.

This package depends on exactly ejabberd $DEPENDS: rebuild it
(anotherim-server: make module-deb) for any other ejabberd release.
EOF

cat > /tmp/README.asip <<EOF
mod_asip $ASIP_VERSION -- the XMPP-to-SIP phone gateway inside ejabberd 26.09 (ProcessOne .deb)

The users of a host call phone numbers as <number>@sip.<host> from any
Jingle client (XEP-0353, XEP-0166/0167/0176/0320), and the PBX calls them:
the PBX (FreeSWITCH) registers with ejabberd as the SIP account <peer>@<host>
with the digest of peer_password (never an XMPP account; the XMPP passwords
may stay SCRAM'"'"'ed), gets ordinary SIP INVITEs carrying the device'"'"'s own
WebRTC description down that connection, and sends its own up it. Media
runs between the device and the PBX; ejabberd carries signalling only.

mod_asip is esip'"'"'s callback module: the release'"'"'s mod_sip must NOT be
loaded beside it (an error is logged at start when it is).

In /opt/ejabberd/conf/ejabberd.yml, a listener (TLS with the host'"'"'s
certificate, TLS only: over UDP every request is refused unless allow_udp;
the PBX connects over IPv4: esip parses no IPv6 literal). Firewall it to
the PBX'"'"'s address (esip caps neither connections nor idle time); a
warning is logged for a listener that is not TLS or is on every address:

  listen:
    -
      port: 5061
      ip: "0.0.0.0"
      module: ejabberd_sip
      tls: true

and, under modules:

  mod_asip:
    peer: pbx                         # the PBX registers as pbx@<host>
    peer_password: "a long random secret"
    # access: local                   who of the host'"'"'s users may call and be called
    # contact: "sip:<host>:5061;transport=tls"   where the PBX sends in-dialog requests
    # host: "sip.@HOST@"              the numbers'"'"' domain
    # name: Phone, gather_ms: 1500, ring_timeout: 60 (at most 120), nonce_ttl: 300
    # allow_udp: false

then: systemctl restart ejabberd. One node: the calls and the PBX'"'"'s
registrations are the node'"'"'s own (no cluster). The configuration (and a
crash report of the module'"'"'s start) holds peer_password: keep them
private. Users of other hosts never may use the gateway, nor learn of it. The host'"'"'s name must resolve to ejabberd for the PBX (or set
contact). The PBX'"'"'s profile facing ejabberd runs auth-calls false with an
inbound ACL of ejabberd'"'"'s address, its gateway caller-id-in-from false,
and a public ext-rtp-ip for the media.

This package depends on exactly ejabberd $DEPENDS: rebuild it
(anotherim-server: make module-deb) for any other ejabberd release.
EOF

patched_beams=$(tr "\n" " " < /build/patched.list)
patched_headers=$(cd /build/patched-include && ls | tr "\n" " ")
patched_xmpp_beams=$(tr "\n" " " < /build/patched-xmpp.list)
cat > /tmp/README.captcha-pow <<EOF
ejabberd-patch-captcha-pow $CAPTCHA_POW_VERSION -- captcha_pow in room challenges, a CAPTCHA grace period, mod_privilege and SASL ANONYMOUS fixes, SASL2 for anonymous logins and a resumption without the one-second wait, for ejabberd 26.09 (ProcessOne .deb)

ejabberd'"'"'s own files with anotherim-server'"'"'s ejabberd/patches/ applied
to the 26.09 source, in this order (ejabberd/patches/series), built with the
release'"'"'s erl: the same beams anotherim-server'"'"'s image carries.

1. ejabberd-captcha-pow-challenges.patch (ejabberd_captcha,
   mod_register_web): ejabberd 26.09'"'"'s captcha_pow (XEP-0158 SHA-256
   hashcash, processone/ejabberd#4594) reaches only the registration form.
   With it a captcha-protected room'"'"'s join challenge carries the proof of
   work too (beside the image when captcha_cmd is set, alone otherwise,
   bound to the occupant JID), which the another.im clients solve by
   themselves, and with captcha_pow alone (no captcha_cmd) a room can be
   made captcha-protected at all; before, it could not, and anyone joined.
2. ejabberd-muc-captcha-grace.patch (mod_muc_room, mod_muc, mod_muc_opt,
   mod_muc_room.hrl): upstream'"'"'s processone/ejabberd#4659, "mod_muc: don'"'"'t
   re-challenge a user who just solved a CAPTCHA". A room remembers, by
   bare JID, who solved its CAPTCHA, and does not challenge them again for
   captcha_grace_period (refreshed when they leave), nor a current occupant
   or subscriber, nor anyone on the room'"'"'s captcha_whitelist. Kept in the
   room process only: a room that is unloaded, or a restart, forgets it.
3. ejabberd-muc-captcha-subscribe.patch (mod_muc_room): a MUC/Sub subscribe
   that passed the room'"'"'s CAPTCHA is answered (the release'"'"'s room took
   the answer for its state and died at its next stanza, every occupant
   with it), and its solve is noted for the grace period as a join'"'"'s is.
4. ejabberd-mod-privilege.patch (mod_privilege): upstream'"'"'s
   processone/ejabberd#4651. A component'"'"'s plain iqs (no <privileged_iq/>)
   go as they are to any JID, upload.<domain> and pubsub.<domain> too, and
   from a component granted nothing (#4472; the release dropped them, "IQ
   not forwarded: Component seems disconnected"); a component'"'"'s result
   iq without a payload no longer crashes the hook ("Hook
   component_send_packet crashed when running
   mod_privilege:component_send_packet/1", logged at error for every push
   answer and every gateway'"'"'s answer to a ping); privileges are recorded
   on every vhost that loads mod_privilege, not only those before the first
   that does not. ejabberd-mod-component-iq, the stopgap for #4472, is
   redundant beside it and harmless; it can be removed.
5. ejabberd-sm-replaced-wait.patch (mod_stream_mgmt): every XEP-0198 stream
   resumption (inline in SASL2 or after the features) waited a whole
   replaced_connection_timeout (1 s by default; 0 is refused) on the server.
   The new c2s process opens its session while the old one is still
   registered under the same resource, so ejabberd_sm tells the old process
   it is replaced and waits for it to end; ejabberd_sm answers "replaced"
   with a conflict stream error, and mod_stream_mgmt ended a pending session
   on an outgoing stream error, having no stream to carry it, but did
   nothing for a resumed one, so the wait ran its full course and the client
   saw its <success/> a second late (the phones'"'"' "Authenticating..." after
   a wake). A resumed session now ends on it as a pending one does; the
   resume answers in about 100 ms (the rest is the old process'"'"'s drain of
   late routes, which a fresh bind over a pending session pays as well).
6. ejabberd-sasl-anonymous.patch (ejabberd_auth_anonymous, mod_register,
   mod_last): ejabberd_c2s records a SASL ANONYMOUS session'"'"'s
   auth_module as anonymous, the mechanism'"'"'s name, which
   ejabberd_auth_anonymous did not take for its own: such a user was never
   known to exist and nothing it left (roster, archive, PEP, private
   storage, vCard) was removed at logout. It now is; a password change from
   an anonymous session is refused (the release'"'"'s made the guest an
   account with no registration); and mod_last stores no last activity for
   a user that no longer exists. Needed by a server with
   auth_method: [..., anonymous] (anotherim-server: MUX=1, its guests).
7. ejabberd-anonymous-username.patch (ejabberd_config, ejabberd_options,
   ejabberd_option, ejabberd_options_doc) and its library half,
   8. xmpp-anonymous-username.patch (the xmpp library'"'"'s xmpp,
   xmpp_config and xmpp_sasl_anonymous): a new top-level option names the
   SASL ANONYMOUS users, a prefix and random lower-case hex characters
   instead of the release'"'"'s digits alone:

     anonymous_username:
       prefix: guest-     # may be empty (the default)
       hex: 16            # 8 to 64, 16 by default; below 8 is refused

   gives guest-7fa598d93c1e04b2. Unset, the names are the release'"'"'s.
   ejabberd-mod-guests refuses an account whose name starts with the
   prefix (and, for this release, of 16 digits or more), and the ACL
   anonymous should match both: user_regexp ["^guest-[0-9a-f]+$",
   "^[0-9]{16,}$"].
9. ejabberd-sasl2-anonymous.patch (mod_auth_fast, mod_scram_upgrade) and
   its library half, 10. xmpp-sasl2-anonymous.patch (the xmpp library'"'"'s
   xmpp_stream_in): upstream'"'"'s processone/xmpp#121 and
   processone/ejabberd#4671. A stream whose header names no user (an
   anonymous login, the guests) is offered SASL2 (XEP-0388) with ANONYMOUS
   alone, so a guest logs in and binds inline with Bind 2 as an account
   does; without ANONYMOUS on the host nothing changes. No FAST token and
   no SCRAM upgrade is given to an anonymous session (a token would outlive
   the user, an upgrade would make it an account), and mod_scram_upgrade
   no longer crashes (an error logged) at a SASL2 stream of a user who has
   no stored password. ejabberd-mod-guests asks its proof of work on the
   SASL2 ANONYMOUS as on the SASL one.
11. ejabberd-roster-probe.patch (mod_roster): when a user approves a contact
    it is subscribed to already (to -> both), the contact'"'"'s presence came
    to the user'"'"'s sessions before, on '"'"'to'"'"', and mod_caps keeps a
    contact'"'"'s caps only from a presence on '"'"'from'"'"' or '"'"'both'"'"': so the
    user'"'"'s PEP events (avatar, nick, mood, ...) never reached that contact
    until it sent another presence. Two people adding each other at once
    hit it about every other time. The user'"'"'s server now probes the
    contact on that transition, as Prosody does, and its presence comes
    again.
12. ejabberd-blocking-error.patch (ejabberd_c2s, mod_blocking): a stanza
    the user sends to a JID it blocked (XEP-0191) is refused with
    <not-acceptable/> and, as XEP-0191 says, <blocked
    xmlns='"'"'urn:xmpp:blocking:errors'"'"'/> in it; the release sent the
    condition alone. A deny by another privacy list keeps the plain error.
13. ejabberd-blocked-not-archived.patch (mod_mam, mod_carboncopy): a
    message the privacy list or blocklist refuses was archived and copied
    to the user'"'"'s other devices (carbons) before ejabberd_c2s bounced it;
    it no longer is.
14. ejabberd-muc-membersonly.patch (mod_muc_room): a moderated room
    remembered a visitor role for a user whose affiliation was taken
    away while it was open, and once the room was members-only let the
    user in as a visitor with affiliation none; a default role of none
    (no member of a members-only room, an outcast) is now final. A room
    made members-only removes a MUC/Sub subscriber that is no member
    (a subscriber counted as a member there, kept receiving the room
    and any new session of it got in) with the room'"'"'s other non-members.
15. ejabberd-captcha-pow-web.patch (ejabberd_captcha, mod_register_web):
    a client that cannot compute captcha_pow in band has a web browser
    solve it on the challenge'"'"'s page (captcha_url/<id>; ProcessOne'"'"'s
    5443 listener serves /captcha); the message challenge names the page,
    and mod_register_web asks for the proof of work.
16. ejabberd-invite-preauth-captcha.patch (mod_register,
    mod_invites_register): an invitation'"'"'s in-band registration (XEP-0401,
    XEP-0445, mod_invites) is asked no CAPTCHA while its token is valid
    and unused: the register form is the plain username and password, as
    Conversations needs it. One hop: only while the token'"'"'s inviter did
    not register through an invitation itself.
17. ejabberd-muc-captcha-kick.patch (mod_muc_room): upstream'"'"'s 715e21bc1.
    A kick or a ban takes away the CAPTCHA pass the occupant earned, so a
    kicked user solves the CAPTCHA again to come back (it walked back in
    for captcha_grace_period).
18. ejabberd-muc-captcha-pass-bound.patch (mod_muc_room): a leave stamps a
    pass only in a captcha-protected room (it did in every room), and a
    room keeps at most 10000 passes, those that expire first going: a
    flood of fresh JIDs through a public room no longer grows its state.
19. ejabberd-muc-captcha-retry.patch (mod_muc_room, ejabberd_captcha): a
    join retried after an unanswered room challenge drops that challenge,
    whose deadline failed the retry 120 s after the first try ("The
    CAPTCHA verification has failed" while the new one was being solved).
20. ejabberd-pubsub-pep-from.patch (mod_pubsub): upstream'"'"'s a816495f8. A
    user subscribed explicitly to another user'"'"'s PEP node got its last
    item, as it came online, from the domain'"'"'s pubsub service JID; it
    comes from the node owner'"'"'s bare JID.
21. ejabberd-pubsub-pep-last-items.patch (mod_pubsub): upstream'"'"'s
    c1119a136. A user coming online sends its presence probes before its
    presence, so a local contact'"'"'s session took the probe before it knew
    the user'"'"'s caps and dropped its last PEP items (with a big roster,
    nearly always: Conversations then lacked contacts'"'"' OMEMO keys). They
    are sent when the user'"'"'s presence with caps arrives instead.
    ignore_pep_from_offline works again for local contacts (true, the
    default: the last items of a contact that comes online later are not
    sent to a user already online; false sends them, at the cost of each
    user sending its last items to all its online contacts at each login).

The new top-level option, for the guests'"'"' names (with the guests only;
unset, nothing changes):

  anonymous_username:
    prefix: guest-
    hex: 16

The new mod_muc option (ejabberd.yml, under modules: mod_muc:), optional:

  mod_muc:
    captcha_grace_period: 3600   # seconds (the default, one hour); 0
                                 # challenges every join, infinity never
                                 # re-challenges a user who passed

The second patch adds a field to the room'"'"'s #state{} record
(mod_muc_room.hrl). Every module of the release compiled with that header
reads or builds a room'"'"'s state by the record'"'"'s layout, and a beam of the
release'"'"'s would see a tuple of another size (badrecord, a failed match):
so the package carries all of them, rebuilt from the same patched tree, and
the patched header, which a module built on this server against the
release'"'"'s include directory needs as well. With the files the patches
change themselves, the package carries (each diverted):

  beams:   $patched_beams
  header:  $patched_headers
  xmpp:    $patched_xmpp_beams
           (the xmpp library'"'"'s, in $XMPP_DIR)

ejabberd-mod-apush'"'"'s mod_apush_muc reads a room'"'"'s state through that
header too: an ejabberd-mod-apush built on this header ($HEADER_VERSION or
later) works with this package, and depends on a patch package that has it;
one built before is refused (Breaks). A patch that changes no header leaves
the installed ejabberd-mod-apush be: this package installs alone over an
older one of the same header.

The release'"'"'s files are diverted (dpkg-divert) to <file>.distrib beside
them, in $RELEASE_DIR,
$INCLUDE_DIR and $XMPP_DIR, and come back when this package is
removed (with ejabberd-mod-apush, which depends on it).

captcha_pow (top level of ejabberd.yml) is what the challenges read. The
code is loaded at start: restart ejabberd after installing or removing
(systemctl restart ejabberd, or ejabberdctl restart); a reload or a module
restart is not enough, the beams must all be the new ones together.

This package depends on exactly ejabberd $DEPENDS. To move to another
ejabberd release, remove this package first (apt remove
ejabberd-patch-captcha-pow ejabberd-mod-apush), upgrade, and rebuild both
for that release (anotherim-server: make module-deb) unless upstream has
the change.
EOF

# not << this build'"'"'s ejabberd-mod-apush: the header'"'"'s last change (HEADER_VERSION,
# above), so a patch package that changes no header leaves the installed one be
DIVERT=1 HEADERS=$patched_headers XMPP_BEAMS=$patched_xmpp_beams BREAKS="${HEADER_VERSION:+ejabberd-mod-apush (<< $HEADER_VERSION)}"
pack ejabberd-patch-captcha-pow "$CAPTCHA_POW_VERSION" "Description: captcha_pow in ejabberd room challenges, a CAPTCHA grace period (patched mod_muc), a resumption without the one-second wait (mod_stream_mgmt), PEP events for a contact approved last (mod_roster), last PEP items on login (mod_pubsub), XEP-0191 fixes, mod_privilege fixes
 ejabberd 26.09'"'"'s ejabberd_captcha, mod_register_web, mod_muc and
 mod_privilege with anotherim-server'"'"'s patches: a captcha-protected room
 challenges with the XEP-0158 proof of work (captcha_pow), lets a user who
 solved it back in for captcha_grace_period (processone/ejabberd#4659), and
 answers a MUC/Sub subscribe let through the CAPTCHA instead of dying; a
 component'"'"'s plain iqs and payload-less results pass mod_privilege
 (processone/ejabberd#4651); a SASL ANONYMOUS user'"'"'s data goes at
 logout and it sets no password, and its name is anonymous_username'"'"'s
 (a prefix and random hex; the xmpp library'"'"'s xmpp_sasl_anonymous with
 it); an anonymous login gets SASL2 and Bind 2 but no FAST token or SCRAM
 upgrade (xmpp_stream_in, mod_auth_fast, mod_scram_upgrade, upstream'"'"'s
 processone/xmpp#121 and processone/ejabberd#4671); a contact approved
 last is probed, so the user'"'"'s PEP events reach it; a stanza to a
 blocked JID gets XEP-0191'"'"'s <blocked/> error and a message to one is
 neither archived nor carboned; captcha_pow can be solved on the
 challenge'"'"'s web page; an invitation registers in band with no CAPTCHA;
 the release'"'"'s modules
 built on mod_muc_room.hrl rebuilt against it. Diverts the release'"'"'s files.
 Built for ProcessOne'"'"'s ejabberd 26.09-1 package (/opt/ejabberd-26.09)." /tmp/README.captcha-pow $patched_beams
DIVERT= HEADERS= XMPP_BEAMS= BREAKS=
MORE_DEPENDS="${HEADER_VERSION:+ejabberd-patch-captcha-pow (>= $HEADER_VERSION)}"
pack ejabberd-mod-apush "$APUSH_VERSION" "Description: another.im push plugin for ejabberd (mod_apush, mod_apush_muc)
 Decides what another.im devices are woken for and seals what they are told;
 a plugin for ejabberd'"'"'s mod_push (XEP-0357) publishing to apushd, with
 mod_apush_muc for mentions. Built for ProcessOne'"'"'s ejabberd 26.09-1
 package (/opt/ejabberd-26.09)." /tmp/README.apush mod_apush mod_apush_muc
MORE_DEPENDS=
pack ejabberd-mod-component-iq "$COMPONENT_IQ_VERSION" "Description: a privileged component'"'"'s own iqs reach the domain'"'"'s services (mod_component_iq)
 Lets an iq a component trusted by mod_privilege sends to pubsub.<domain> or
 upload.<domain> through instead of being dropped (processone/ejabberd#4472).
 Built for ProcessOne'"'"'s ejabberd 26.09-1 package (/opt/ejabberd-26.09)." /tmp/README.component-iq mod_component_iq
pack ejabberd-mod-schedule "$SCHEDULE_VERSION" "Description: scheduled messages for ejabberd (mod_schedule)
 Holds a user'"'"'s message and sends it later as the user, into the archive and
 the carbons (https://ns.another.im/schedule/0, another.im); kept in Mnesia, sent once over
 a cluster. Built for ProcessOne'"'"'s ejabberd 26.09-1 package (/opt/ejabberd-26.09)." /tmp/README.schedule mod_schedule mod_schedule_mnesia mod_schedule_sql
pack ejabberd-mod-client-access "$CLIENT_ACCESS_VERSION" "Description: XEP-0494 client access management for ejabberd (mod_client_access)
 Lists a user'"'"'s sessions, hibernated sessions, FAST tokens and push
 registrations to the user, and revokes one: tokens and registrations deleted,
 sessions ended. Built for ProcessOne'"'"'s ejabberd 26.09-1 package (/opt/ejabberd-26.09)." /tmp/README.client-access mod_client_access
pack ejabberd-mod-guests "$GUESTS_VERSION" "Description: what anonymous sessions may do in ejabberd (mod_guests)
 For SASL ANONYMOUS guests beside a host'"'"'s accounts: they write only to
 themselves, the domain and the rooms; proof of work before the session, a
 rate per address and a cap; what a crash left behind swept at start.
 Built for ProcessOne'"'"'s ejabberd 26.09-1 package (/opt/ejabberd-26.09)." /tmp/README.guests mod_guests
pack ejabberd-mod-tombstones "$TOMBSTONES_VERSION" "Description: deleted usernames never registered again, for ejabberd (mod_tombstones)
 Keeps a tombstone for every account removed and refuses to register its
 username again, so nobody inherits what a deleted name still owns elsewhere;
 kept in Mnesia (or SQL). Built for ProcessOne'"'"'s ejabberd 26.09-1 package
 (/opt/ejabberd-26.09)." /tmp/README.tombstones mod_tombstones mod_tombstones_mnesia mod_tombstones_sql
pack ejabberd-mod-asip "$ASIP_VERSION" "Description: the XMPP-to-SIP phone gateway inside ejabberd (mod_asip)
 Users call phone numbers as <number>@sip.<host> from any Jingle client and
 the PBX, registered with ejabberd as its SIP peer, calls them; replaces the
 release'"'"'s mod_sip. Built for ProcessOne'"'"'s ejabberd 26.09-1 package
 (/opt/ejabberd-26.09)." /tmp/README.asip mod_asip mod_asip_call mod_asip_registrar mod_asip_opt mod_asip_sdp mod_asip_jingle
cat > /tmp/README.megolm <<EOF
mod_megolm $MEGOLM_VERSION -- the server'"'"'s side of https://ns.another.im/megolm/0 for ejabberd 26.09 (ProcessOne .deb)

Devices that speak Megolm over XMPP (libtacky'"'"'s docs/protocol/megolm-0.md)
keep their public keys in their account'"'"'s PEP and a pool of one-time
keys in the node https://ns.another.im/megolm/0#otk. PEP has no atomic
"take one", so the server hands the pool out: an iq get
<claim xmlns='"'"'https://ns.another.im/megolm/0'"'"'><key device='"'"'D'"'"'/></claim>
to an account'"'"'s bare JID, from anyone, takes one item of that device'"'"'s
pool, retracts it and answers it (one claim at a time per account); with
the pool empty the device'"'"'s fallback key (fallback='"'"'1'"'"'); with no such
device <missing/>. The feature https://ns.another.im/megolm/0#claim is in
the disco#info of the server and of every account. The module reads the
two nodes of local accounts and retracts the one pool item it hands out,
inside the server; it keeps no key and no device (rate counters only, in
memory). The Matrix gateway (ejabberd-mod-matrix-gw) uses the same claim
for the federation'"'"'s /user/keys/claim and depends on this package.

Without the module a device publishes no pool and its peers take its
fallback key (the protocol'"'"'s 4.3): Megolm works, the first message of a
new Olm session has less forward secrecy.

In /opt/ejabberd/conf/ejabberd.yml, under modules (mod_pubsub with the pep
plugin, as ProcessOne'"'"'s default configuration has it):

  mod_megolm:
    claims_per_minute: 60    # keys one bare JID may claim a minute (its domain x10)
    keys_per_minute: 100     # one-time keys of one account a minute, then the fallback

then: ejabberdctl reload_config   (or restart ejabberd), on each node.

This package depends on exactly ejabberd $DEPENDS: rebuild it
(anotherim-server: make module-deb) for any other ejabberd release.
EOF
pack ejabberd-mod-megolm "$MEGOLM_VERSION" "Description: the one-time-key claim of https://ns.another.im/megolm/0 for ejabberd (mod_megolm)
 Hands out the one-time keys a Megolm device keeps in its PEP pool, one
 claimer at a time, then its fallback key; no keys are kept by the server.
 Built for ProcessOne'"'"'s ejabberd 26.09-1 package (/opt/ejabberd-26.09)." /tmp/README.megolm mod_megolm
{ printf "%s\n\n" "mod_pep_quota $PEP_QUOTA_VERSION -- a byte quota on PEP for ejabberd 26.09 (ProcessOne .deb)"
  cat /build/mod_pep_quota/README.md
  printf "\nThis package depends on exactly ejabberd %s: rebuild it\n(anotherim-server: make module-deb) for any other ejabberd release.\n" "$DEPENDS"; } > /tmp/README.pep-quota
pack ejabberd-mod-pep-quota "$PEP_QUOTA_VERSION" "Description: a byte quota on what an account keeps in its PEP, for ejabberd (mod_pep_quota)
 Everything an account keeps in its PEP counts, as its payloads'"'"' XML; a
 publish that would pass the limit (10 MiB by default) is refused with
 <resource-constraint/>, nothing is evicted.
 Built for ProcessOne'"'"'s ejabberd 26.09-1 package (/opt/ejabberd-26.09)." /tmp/README.pep-quota mod_pep_quota
{ printf "%s\n\n" "mod_matrix_gw $MATRIX_GW_VERSION -- the Matrix gateway fork for ejabberd 26.09 (ProcessOne .deb)"
  cat /build/mod_matrix_gw/README.md; } > /tmp/README.matrix-gw
dest=$MATRIX_GW_DIR
MORE_DEPENDS="ejabberd-mod-megolm (= $MEGOLM_VERSION)"
pack ejabberd-mod-matrix-gw "$MATRIX_GW_VERSION" "Description: Matrix federation for ejabberd, another.im'"'"'s fork of mod_matrix_gw
 ProcessOne'"'"'s Matrix gateway made to federate (spec-shaped answers, EDUs,
 verified TLS, rooms kept across restarts), with files, 1:1 calls, rooms as
 complete MUC rooms, replies, mentions, polls and profiles, and end-to-end
 encryption translated for the devices (https://ns.another.im/megolm/0: keys
 from their PEP, to-device messages, room events; no key held); its
 beams shadow the release'"'"'s through -pa in ejabberdctl.cfg.
 Built for ProcessOne'"'"'s ejabberd 26.09-1 package (/opt/ejabberd-26.09)." /tmp/README.matrix-gw \
    $(cd /build/out && for b in mod_matrix_gw*.beam; do echo "${b%.beam}"; done)
'
