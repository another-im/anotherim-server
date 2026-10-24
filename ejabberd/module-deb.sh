#!/bin/sh
# make module-deb: this repository's ejabberd modules as Debian packages for
# an existing ejabberd installed from ProcessOne's .deb
# (/opt/ejabberd-26.09), for a server that does not run this repository's
# image. Two packages, one per concern:
#
#   ejabberd-mod-apush          mod_apush, the push plugin, with its helper
#                               mod_apush_muc (reads a room's salt for the
#                               XEP-0421 occupant ids the mentions need)
#   ejabberd-mod-component-iq   mod_component_iq, which lets a component's
#                               own iqs reach pubsub.<domain> and
#                               upload.<domain> under mod_privilege
#
# The beams are the image's own: the Dockerfile's build stage compiles them
# with the release's erl and runs their eunit suites, and this packs that
# stage's output, so the packages and the image cannot drift apart. They go
# beside the release's own modules (/opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin),
# which is on the code path without any configuration; each package depends
# on exactly ejabberd 26.09-1, since a beam is compiled against one release
# and its Erlang, and a newer ejabberd must not be installed under it
# unnoticed. Each package's version is stamped from its own module's last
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

"$engine" build --target build -t "$tag" -f "$here/ejabberd/Dockerfile" "$here"
mkdir -p "$here/$out"
"$engine" run --rm -v "$here/$out:/out" -e APUSH_VERSION="$apush_version" -e COMPONENT_IQ_VERSION="$component_iq_version" \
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
    resume_timeout: 72h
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

pack ejabberd-mod-apush "$APUSH_VERSION" "Description: another.im push plugin for ejabberd (mod_apush, mod_apush_muc)
 Decides what another.im devices are woken for and seals what they are told;
 a plugin for ejabberd'"'"'s mod_push (XEP-0357) publishing to apushd, with
 mod_apush_muc for mentions. Built for ProcessOne'"'"'s ejabberd 26.09-1
 package (/opt/ejabberd-26.09)." /tmp/README.apush mod_apush mod_apush_muc
pack ejabberd-mod-component-iq "$COMPONENT_IQ_VERSION" "Description: a privileged component'"'"'s own iqs reach the domain'"'"'s services (mod_component_iq)
 Lets an iq a component trusted by mod_privilege sends to pubsub.<domain> or
 upload.<domain> through instead of being dropped (processone/ejabberd#4472).
 Built for ProcessOne'"'"'s ejabberd 26.09-1 package (/opt/ejabberd-26.09)." /tmp/README.component-iq mod_component_iq
'
