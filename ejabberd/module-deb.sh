#!/bin/sh
# make module-deb: this repository's ejabberd modules as Debian packages for
# ProcessOne's ejabberd .deb (ejabberd_version below, the image's own release): one
# ejabberd-mod-* per module (the Matrix gateway's in a directory of its own,
# first on the code path by -pa) and ejabberd-patch-captcha-pow, the
# release's files with ejabberd/patches/ applied, put over the release's by
# dpkg-divert (docs/ejabberd.md). The beams are
# ejabberd/deb.Dockerfile's build stage's (the release's erl, eunit passed);
# each package depends on exactly that release's package. Its version is
# <release>+YYYYMMDD.HHMMSS.<hash>[.dirty], the date and time of its
# module's last commit, so builds of one day sort in order and a newer
# release's package after an older one's of the same commit (and after the
# 26.09 ones, 0~YYYYMMDD...+ejabberd26.09). The
# configuration each needs is in its /usr/share/doc/<package>/README.
#
# Usage: ejabberd/module-deb.sh ENGINE OUTDIR
set -eu
engine=${1:-podman}
out=${2:-dist}
here=$(cd "$(dirname "$0")/.." && pwd)
ejabberd_version=26.12-1
release=${ejabberd_version%-*}
release_dir=/opt/ejabberd-$release/lib/ejabberd-26.12.0/ebin
commit=$(git -C "$here" rev-parse --short HEAD 2>/dev/null || echo unknown)
tag=${MODULE_DEB_TAG:-anotherim-modules-build:local}

# version DIR...: the package version for the modules in DIR..., from their last commit
version() {
    dirty=$(git -C "$here" diff --quiet -- "$@" 2>/dev/null || echo .dirty)
    stamp=$(git -C "$here" log -1 --format=%cd --date=format:%Y%m%d.%H%M%S -- "$@" 2>/dev/null || true)
    stamp=${stamp:-$(date +%Y%m%d.%H%M%S)}
    echo "${release}+${stamp}.${commit}${dirty}"
}
apush_version=$(version ejabberd/modules/mod_apush)
client_access_version=$(version ejabberd/modules/mod_client_access)
guests_version=$(version ejabberd/modules/mod_guests)
tombstones_version=$(version ejabberd/modules/mod_tombstones)
matrix_gw_version=$(version ejabberd/modules/mod_matrix_gw)
megolm_version=$(version ejabberd/modules/mod_megolm)
account_quota_version=$(version ejabberd/modules/mod_account_quota)
message_bounds_version=$(version ejabberd/modules/mod_message_bounds)
captcha_pow_version=$(version ejabberd/patches)

# the fork's federation/v1/version names its last commit, as in the image (the Makefile's)
matrix_gw_stamp=$(git -C "$here" log -1 --format=%h -- ejabberd/modules/mod_matrix_gw 2>/dev/null || true)
matrix_gw_stamp=${matrix_gw_stamp:-unknown}$(git -C "$here" diff --quiet HEAD -- ejabberd/modules/mod_matrix_gw 2>/dev/null || echo .dirty)

"$engine" build --target build --ulimit nofile=1024:4096 --build-arg MATRIX_GW_STAMP="$matrix_gw_stamp" -t "$tag" -f "$here/ejabberd/deb.Dockerfile" "$here"
mkdir -p "$here/$out"
# the packages of an earlier build go: each build is versioned by its commit,
# and two sets in dist/ would make the test's globs ambiguous
rm -f "$here/$out"/ejabberd-mod-*.deb "$here/$out"/ejabberd-patch-*.deb
"$engine" run --rm -v "$here/$out:/out" -e APUSH_VERSION="$apush_version" \
    -e CLIENT_ACCESS_VERSION="$client_access_version" -e GUESTS_VERSION="$guests_version" -e TOMBSTONES_VERSION="$tombstones_version" \
    -e MEGOLM_VERSION="$megolm_version" -e ACCOUNT_QUOTA_VERSION="$account_quota_version" -e MESSAGE_BOUNDS_VERSION="$message_bounds_version" -e MATRIX_GW_VERSION="$matrix_gw_version" -e MATRIX_GW_DIR=/opt/ejabberd-$release/lib/anotherim-mod_matrix_gw/ebin \
    -e CAPTCHA_POW_VERSION="$captcha_pow_version" \
    -e DEPENDS="ejabberd (= $ejabberd_version)" -e RELEASE="$release" -e RELEASE_DIR="$release_dir" "$tag" sh -eu -c '
# pack PACKAGE VERSION SUMMARY README-FILE BEAM...: one .deb into /out, the
# beams into $dest (the release'"'"'s ebin unless set); with DIVERT over the
# release'"'"'s files of the same names, which dpkg-divert keeps; MORE_DEPENDS
# adds to the control file
dest=$RELEASE_DIR
MORE_DEPENDS=
pack() {
    name=$1; ver=$2; summary=$3; readme=$4; shift 4
    pkg=/tmp/pkg-$name
    rm -rf "$pkg"
    mkdir -p "$pkg/DEBIAN" "$pkg$dest" "$pkg/usr/share/doc/$name"
    for beam in "$@"; do install -m 0644 "/build/out/$beam.beam" "$pkg$dest/$beam.beam"; done
    diverted=
    for beam in "$@"; do diverted="$diverted $RELEASE_DIR/$beam.beam"; done
    install -m 0644 "$readme" "$pkg/usr/share/doc/$name/README"
    # the licence: MIT for a module of ours; LICENCE names another for what
    # is ejabberd'"'"'s own code changed (its patches, the Matrix gateway'"'"'s fork)
    { echo "Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/"
      echo "Upstream-Name: $name"
      echo "Source: https://dev.another.im/another-im/anotherim-server"
      echo
      echo "Files: *"
      if [ "${LICENCE:-MIT}" = MIT ]; then
          echo "Copyright: 2026 Paavel A."
          echo "License: MIT"
          echo " The MIT License: the text is in the repository'"'"'s LICENSE and at"
          echo " https://opensource.org/license/mit. Loaded into ejabberd, which is"
          echo " under the GNU General Public License version 2 or later, with which"
          echo " the MIT License is compatible."
      else
          echo "Copyright: 2002-2026 ProcessOne"
          echo "           2026 Paavel A. (the changes)"
          echo "License: GPL-2+"
          echo " ejabberd'"'"'s own code with changes, under ejabberd'"'"'s licence, the GNU"
          echo " General Public License version 2 or (at your option) any later"
          echo " version: /usr/share/common-licenses/GPL-2 on a Debian system."
      fi
    } > "$pkg/usr/share/doc/$name/copyright"
    chmod 0644 "$pkg/usr/share/doc/$name/copyright"
    size=$(du -sk "$pkg" | cut -f1)
    cat > "$pkg/DEBIAN/control" <<EOF
Package: $name
Version: $ver
Architecture: amd64
Maintainer: another.im <pd@narayana.im>
Depends: $DEPENDS${MORE_DEPENDS:+, $MORE_DEPENDS}
Installed-Size: $size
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
mod_apush $APUSH_VERSION -- another.im push for ejabberd $RELEASE (ProcessOne .deb)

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

In /opt/ejabberd/conf/ejabberd.yml, under modules: leave the stock
\`mod_push: {}\` as it is, change the stock \`mod_push_keepalive: {}\` to
this (ejabberd refuses a module listed twice), and add mod_apush:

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

Rooms: a member who is away is pushed a room'"'"'s messages through MUC/Sub (its
app subscribes to the room), and ProcessOne'"'"'s default configuration refuses
that: such a member gets nothing from a room. To allow it, in the mod_muc
entry that is there already, beside whatever its default_room_options hold:

  mod_muc:
    default_room_options:
      allow_subscription: true

It is the default of rooms made after it; a room there already keeps its own
setting, which its owner changes in the room'"'"'s configuration, or the
administrator with:
  ejabberdctl change_room_option ROOM conference.example.org allow_subscription true

then: systemctl restart ejabberd   (a first install or an upgrade of the
module adds hooks and a process only a module start registers; a change
of the options alone takes ejabberdctl reload_config)

mod_push'"'"'s include_body keeps its default, the fixed text "New message":
with false, as this README said before, a push for another client, or for an
app of ours at a public push service without a key, does not say that a message
came, and a push service like apushd then only wakes the app, silently.

The apps push through push.another.im by themselves where the server runs no
push service of its own: it must federate with it, and there is nothing else
to set.

A push service of its own, apushd (https://dev.another.im/another-im/apushd, its
README has its settings), connects as the component push.<domain>; under
listen:

  -
    port: 5347
    ip: "127.0.0.1"
    module: ejabberd_service
    hosts:
      push.example.org:
        password: "<componentKey of its settings.json>"

While it is not connected the log says, for each message to push, "Push of a
message through push.example.org held: it is not connected (the registration
is kept)"; the latest per chat goes out if it connects within deferred_max
(120 seconds).

To remove the module: its lines out of ejabberd.yml first, restart, then
apt-get remove. ejabberd does not start with a module it cannot find.

This package depends on exactly $DEPENDS: rebuild it
(anotherim-server: make module-deb) for any other ejabberd release.
EOF

cat > /tmp/README.guests <<EOF
mod_guests $GUESTS_VERSION -- what anonymous sessions may do, for ejabberd $RELEASE (ProcessOne .deb)

For a host that takes SASL ANONYMOUS logins beside its accounts (the
another.im group rooms'"'"' guests). Keyed on the session'"'"'s own auth_module,
never on the user'"'"'s name:

- a guest writes only to its own JIDs, the bare domain and the services
  named (the rooms); anything else, presence subscriptions and push
  enables are refused not-allowed,
  so nothing goes to another user, a component or another server; of the
  domain it may ask only disco, ping, time, version, last activity, the
  server'"'"'s vCard and a roster invitation (not TURN, XEP-0215, an
  invitation that creates an account, registration or any other iq);
- where anonymous logins are on, no account of a guest'"'"'s name is
  registered by any path (in band, an invitation, ejabberdctl register,
  the admin API): none of a guest'"'"'s name, digits alone, 16 or more;
- proof of work before the session (anonymous_pow, captcha_pow'"'"'s unit;
  auto is captcha_pow'"'"'s): a pow stream feature
  (https://ns.another.im/pow/0) solved in the ANONYMOUS trace as
  pow:LABEL:COUNTER;
- max_logins_per_ip anonymous logins per address in each login_window,
  max_sessions guests on the node at once;
- at start, the rows of guests a stop or crash left behind are removed.

In /opt/ejabberd/conf/ejabberd.yml the ACL for them, by how a session
logged in, and by name for one that has left (mod_tombstones):

  acl:
    anonymous:
      anonymous_user: true
      user_regexp: "^[0-9]{16,}\$"

and, under the guests'"'"' host'"'"'s host_config (anotherim-server'"'"'s README
"Guests" has the whole recipe):

  modules:
    mod_guests:
      services: [conference.example.org, mux.example.org]
      max_logins_per_ip: 20
      login_window: 60
      max_sessions: 1000
      anonymous_pow: auto

then: systemctl restart ejabberd, on each node. (After a first install a
reload is refused: the running ejabberd does not know the module yet. A
change of its options alone takes ejabberdctl reload_config.)

To remove the module: its lines out of ejabberd.yml first, restart, then
apt-get remove. ejabberd does not start with a module it cannot find.

This package depends on exactly $DEPENDS: rebuild it
(anotherim-server: make module-deb) for any other ejabberd release.
EOF

cat > /tmp/README.client-access <<EOF
mod_client_access $CLIENT_ACCESS_VERSION -- XEP-0494 client access management for ejabberd $RELEASE (ProcessOne .deb)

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

A client is remembered in the table "client_access" (in SQL where
default_db is sql, else in Mnesia, copied to every node of a cluster) for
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

Upgrading from the packages for 26.09, which kept the clients in Mnesia only:
where default_db is sql the module copies them into SQL at its first start and
drops the Mnesia table. After a rollback to 26.09 the list then starts empty
(no login depends on it). To be able to go back with the list, add

    db_type: mnesia

before the first start; take the line out later and restart, and they are
copied then. The 26.09 module does not know the line: take it out before a
rollback.

then: systemctl restart ejabberd, on each node. (After a first install a
reload is refused: the running ejabberd does not know the module yet. A
change of its options alone takes ejabberdctl reload_config.)

To remove the module: its lines out of ejabberd.yml first, restart, then
apt-get remove. ejabberd does not start with a module it cannot find.

This package depends on exactly $DEPENDS: rebuild it
(anotherim-server: make module-deb) for any other ejabberd release.
EOF

cat > /tmp/README.tombstones <<EOF
mod_tombstones $TOMBSTONES_VERSION -- deleted usernames never registered again, for ejabberd $RELEASE (ProcessOne .deb)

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

The module also answers a client'"'"'s ping to the server between its asking
for the registration form and its answer, which ejabberd ends the stream
for: with captcha_pow Gajim pings while its user solves the proof on the
web page. negotiation_timeout (120 s) still ends the stream.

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
    access: accounts

with that access rule defined, as ejabberd-mod-guests'"'"' README has the ACL
anonymous (the rule has to be defined: named alone it is not this one):

  access_rules:
    accounts:
      - deny: anonymous
      - allow: local

or, for names that come back after a while,

  mod_tombstones:
    expire: 365days        # the default is infinity: never

then: systemctl restart ejabberd, on each node (a first install; a change of
the options alone takes ejabberdctl reload_config). Accounts removed before
the module ran have no tombstone.

To remove the module: its lines out of ejabberd.yml first, restart, then
apt-get remove. ejabberd does not start with a module it cannot find.

This package depends on exactly $DEPENDS: rebuild it
(anotherim-server: make module-deb) for any other ejabberd release.
EOF

patched_beams=$(tr "\n" " " < /build/patched.list)
cat > /tmp/README.captcha-pow <<EOF
ejabberd-patch-captcha-pow $CAPTCHA_POW_VERSION -- what ejabberd $RELEASE (ProcessOne .deb) still lacks of anotherim-server'"'"'s fixes

ejabberd'"'"'s own files with anotherim-server'"'"'s ejabberd/patches/ applied
to the $RELEASE source, in this order (ejabberd/patches/series), built with
the release'"'"'s erl: the same beams anotherim-server'"'"'s image carries.
Each patch'"'"'s own header says more.

1. ejabberd-muc-captcha-subscribe-grace.patch (mod_muc_room): a CAPTCHA
   solved for a MUC/Sub subscribe counts for captcha_grace_period, as a
   join'"'"'s does.
2. ejabberd-sm-replaced-wait.patch (mod_stream_mgmt): an XEP-0198
   resumption no longer waits replaced_connection_timeout (1 s) for the
   session it replaces.
3. ejabberd-blocking-error.patch (ejabberd_c2s, mod_blocking): a stanza to
   a JID the user blocked is refused with XEP-0191'"'"'s <blocked/> in the
   error.
4. ejabberd-blocked-not-archived.patch (mod_mam, mod_carboncopy): and is
   neither archived nor copied to the user'"'"'s other devices.
5. ejabberd-muc-membersonly.patch (mod_muc_room): a room made members-only
   keeps no non-member, subscribers included.
6. ejabberd-captcha-pow-web.patch (ejabberd_captcha, mod_register_web): a
   client that cannot compute captcha_pow in band has a web browser solve
   it on the challenge'"'"'s page (captcha_url/<id>), and mod_register_web
   asks for the proof of work where captcha_protected is set.
7. ejabberd-invite-preauth-captcha.patch (mod_register,
   mod_invites_register): an invitation registers in band with no CAPTCHA,
   while its token is valid and unused. With the new option of mod_invites
   captcha_if_inviter_invited: true (add it to ejabberd.yml; false by
   default) an inviter who was invited itself gives no such token.
8. ejabberd-muc-captcha-pass-bound.patch (mod_muc_room): a leave stamps a
   CAPTCHA pass only in a captcha-protected room, at most 10000 a room.
9. ejabberd-muc-captcha-retry.patch (mod_muc_room, ejabberd_captcha): a
   join retried is not failed by the deadline of the challenge it left.
10. ejabberd-http-upload-cluster-slot.patch (mod_http_upload): in a cluster
    a PUT is taken by any node, not only the one that gave the slot.
11. ejabberd-captcha-cluster.patch (ejabberd_captcha): in a cluster a
    challenge'"'"'s page or answer may reach any node.
12. ejabberd-sql-schema-lock.patch (ejabberd_sql_schema): nodes started at
    once on one PostgreSQL make its tables one at a time.
13. ejabberd-muc-admin-affiliations.patch (mod_muc_admin): the command
    get_room_affiliations works on rooms stored by an older release.
14. ejabberd-register-web-host.patch (mod_register_web): the page answers
    when asked for by a name that is no virtual host.

What the 26.09 package carried besides is in ejabberd $RELEASE itself, but
for the option anonymous_username, which is gone: take it out of
ejabberd.yml BEFORE starting $RELEASE, which refuses a file with an unknown
option. The guests have the release'"'"'s names (digits alone, 16 or more),
which the ACL anonymous must match.

The package carries, each diverted (dpkg-divert) to <file>.distrib beside
it in $RELEASE_DIR
and given back when the package is removed:

  $patched_beams

The code is loaded at start: restart ejabberd after installing or removing
(a reload is not enough).

This package depends on exactly $DEPENDS. To move to another ejabberd
release, stop ejabberd and give apt that release'"'"'s package and all of ours
built for it (anotherim-server: make module-deb) in one command.
EOF

LICENCE=GPL-2+
DIVERT=1
pack ejabberd-patch-captcha-pow "$CAPTCHA_POW_VERSION" "Description: anotherim-server'"'"'s fixes to ejabberd that its release lacks
 The files of ejabberd'"'"'s own that anotherim-server'"'"'s patches change: the
 proof of work (captcha_pow) in a web page, none asked of an invitation;
 room CAPTCHA, members-only, blocking (XEP-0191), stream resumption and
 cluster fixes. The README lists them. Diverts the release'"'"'s files.
 Built for ProcessOne'"'"'s ejabberd $RELEASE package (/opt/ejabberd-$RELEASE)." /tmp/README.captcha-pow $patched_beams
DIVERT=
LICENCE=MIT
pack ejabberd-mod-apush "$APUSH_VERSION" "Description: another.im push plugin for ejabberd (mod_apush, mod_apush_muc)
 Decides what another.im devices are woken for and seals what they are told;
 a plugin for ejabberd'"'"'s mod_push (XEP-0357) publishing to apushd, with
 mod_apush_muc for mentions. Built for ProcessOne'"'"'s ejabberd $RELEASE
 package (/opt/ejabberd-$RELEASE)." /tmp/README.apush mod_apush mod_apush_muc
MORE_DEPENDS=
pack ejabberd-mod-client-access "$CLIENT_ACCESS_VERSION" "Description: XEP-0494 client access management for ejabberd (mod_client_access)
 Lists a user'"'"'s sessions, hibernated sessions, FAST tokens and push
 registrations to the user, and revokes one: tokens and registrations deleted,
 sessions ended. Built for ProcessOne'"'"'s ejabberd $RELEASE package (/opt/ejabberd-$RELEASE)." /tmp/README.client-access mod_client_access
pack ejabberd-mod-guests "$GUESTS_VERSION" "Description: what anonymous sessions may do in ejabberd (mod_guests)
 For SASL ANONYMOUS guests beside a host'"'"'s accounts: they write only to
 themselves, the domain and the rooms; proof of work before the session, a
 rate per address and a cap; what a crash left behind swept at start.
 Built for ProcessOne'"'"'s ejabberd $RELEASE package (/opt/ejabberd-$RELEASE)." /tmp/README.guests mod_guests
pack ejabberd-mod-tombstones "$TOMBSTONES_VERSION" "Description: deleted usernames never registered again, for ejabberd (mod_tombstones)
 Keeps a tombstone for every account removed and refuses to register its
 username again, so nobody inherits what a deleted name still owns elsewhere;
 kept in Mnesia (or SQL). Built for ProcessOne'"'"'s ejabberd $RELEASE package
 (/opt/ejabberd-$RELEASE)." /tmp/README.tombstones mod_tombstones mod_tombstones_mnesia mod_tombstones_sql
cat > /tmp/README.megolm <<EOF
mod_megolm $MEGOLM_VERSION -- the server'"'"'s side of https://ns.another.im/megolm/0 for ejabberd $RELEASE (ProcessOne .deb)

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

then: systemctl restart ejabberd, on each node. (After a first install a
reload is refused: the running ejabberd does not know the module yet. A
change of its options alone takes ejabberdctl reload_config.)

To remove the module: its lines out of ejabberd.yml first, restart, then
apt-get remove. ejabberd does not start with a module it cannot find.

This package depends on exactly $DEPENDS: rebuild it
(anotherim-server: make module-deb) for any other ejabberd release.
EOF
pack ejabberd-mod-megolm "$MEGOLM_VERSION" "Description: the one-time-key claim of https://ns.another.im/megolm/0 for ejabberd (mod_megolm)
 Hands out the one-time keys a Megolm device keeps in its PEP pool, one
 claimer at a time, then its fallback key; no keys are kept by the server.
 Built for ProcessOne'"'"'s ejabberd $RELEASE package (/opt/ejabberd-$RELEASE)." /tmp/README.megolm mod_megolm
{ printf "%s\n\n" "mod_account_quota $ACCOUNT_QUOTA_VERSION -- one storage quota per account for ejabberd $RELEASE (ProcessOne .deb)"
  cat /build/mod_account_quota/README.md
  printf "\nThis package depends on exactly %s: rebuild it\n(anotherim-server: make module-deb) for any other ejabberd release.\n" "$DEPENDS"; } > /tmp/README.account-quota
pack ejabberd-mod-account-quota "$ACCOUNT_QUOTA_VERSION" "Description: one storage quota per account for ejabberd (mod_account_quota)
 What the server keeps for an account counts: PEP, the vCard, private
 storage, the offline spool and the message archive (mod_mam on SQL). Past
 the limit (128 MiB by default) a periodic cleanup deletes the oldest
 archived messages; a PEP publish that would take PEP, vCard and private
 storage past it is refused with <resource-constraint/>. ejabberdctl
 account_quota_usage, account_quota_cleanup, account_quota_cleanup_account.
 Built for ProcessOne'"'"'s ejabberd $RELEASE package (/opt/ejabberd-$RELEASE)." /tmp/README.account-quota mod_account_quota mod_account_quota_sql
cat > /tmp/README.message-bounds <<EOF
mod_message_bounds $MESSAGE_BOUNDS_VERSION -- a limit on the size and structure of a message, for ejabberd $RELEASE (ProcessOne .deb)

A message from a client, another server or a component that is larger than
max_size bytes, has more than max_elements elements (or as many attributes) or
is nested deeper than max_depth levels is refused: its sender gets
<policy-violation/> "The message is too large", nobody else gets it, and it is
not archived. Another server and a component may send a little more (4096
bytes, 64 elements, 8 levels). A presence is held to the same and dropped; what
is published to a node, and the event it becomes, is held to the levels and to
twice the elements.

Any other iq, and what another server'"'"'s archive sends to who asked it, is
held to the levels alone.

The stream stays, unless its own limit is reached first: a listener'"'"'s
max_stanza_size, which is for every stanza. (One nested too deeply that
ejabberd cannot decode ends it too.) From a client the smaller of the
two is what holds.

In /opt/ejabberd/conf/ejabberd.yml, under modules:

  mod_message_bounds: {}

or with other numbers than these, the defaults; 0 is no limit:

  mod_message_bounds:
    max_size: 262144
    max_elements: 4096
    max_depth: 64

then: systemctl restart ejabberd, on each node (a first install; a change of
the options alone takes ejabberdctl reload_config).

To remove the module: its lines out of ejabberd.yml first, restart, then
apt-get remove. ejabberd does not start with a module it cannot find.

This package depends on exactly $DEPENDS: rebuild it
(anotherim-server: make module-deb) for any other ejabberd release.
EOF
pack ejabberd-mod-message-bounds "$MESSAGE_BOUNDS_VERSION" "Description: a limit on the size and structure of a message for ejabberd (mod_message_bounds)
 Refuses a message that is too large, or has too many or too deeply nested
 elements, to its sender with <policy-violation/>.
 Built for ProcessOne'"'"'s ejabberd $RELEASE package (/opt/ejabberd-$RELEASE)." /tmp/README.message-bounds mod_message_bounds
{ printf "%s\n\n" "mod_matrix_gw $MATRIX_GW_VERSION -- the Matrix gateway fork for ejabberd $RELEASE (ProcessOne .deb)"
  cat /build/mod_matrix_gw/README.md; } > /tmp/README.matrix-gw
dest=$MATRIX_GW_DIR
LICENCE=GPL-2+
MORE_DEPENDS="ejabberd-mod-megolm (= $MEGOLM_VERSION)"
pack ejabberd-mod-matrix-gw "$MATRIX_GW_VERSION" "Description: Matrix federation for ejabberd, another.im'"'"'s fork of mod_matrix_gw
 ProcessOne'"'"'s Matrix gateway made to federate (spec-shaped answers, EDUs,
 verified TLS, rooms kept across restarts), with files, 1:1 calls, rooms as
 complete MUC rooms, replies, mentions, polls and profiles, and end-to-end
 encryption translated for the devices (https://ns.another.im/megolm/0: keys
 from their PEP, to-device messages, room events; no key held); its
 beams shadow the release'"'"'s through -pa in ejabberdctl.cfg.
 anotherim-server'"'"'s own deployments have this gateway switched off since
 2026-12-24 (docs/not-yet.md there); the package is for a server that keeps it.
 Built for ProcessOne'"'"'s ejabberd $RELEASE package (/opt/ejabberd-$RELEASE)." /tmp/README.matrix-gw \
    $(cd /build/out && for b in mod_matrix_gw*.beam; do echo "${b%.beam}"; done)
'
