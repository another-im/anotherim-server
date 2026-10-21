#!/bin/sh
# make module-deb: mod_apush as a Debian package for an existing ejabberd
# installed from ProcessOne's .deb (/opt/ejabberd-26.09), for a server that
# does not run this repository's image. The beam is the image's own: the
# Dockerfile's build stage compiles it with the release's erl and runs its
# eunit suite, and this packs that stage's output, so the package and the
# image cannot drift apart.
#
# The beams (mod_apush, its helper mod_apush_muc, which reads a room's
# salt for the XEP-0421 occupant ids, and mod_component_iq, which lets a
# component's own iqs reach pubsub.<domain> and upload.<domain> under
# mod_privilege) go beside the release's own modules
# (/opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin), which is on the code path
# without any configuration; the package depends on exactly ejabberd
# 26.09-1, since a beam is compiled against one release and its Erlang, and
# a newer ejabberd must not be installed under it unnoticed. The
# configuration it needs is in /usr/share/doc/ejabberd-mod-apush/README.
#
# Usage: ejabberd/module-deb.sh ENGINE OUTDIR
set -eu
engine=${1:-podman}
out=${2:-dist}
here=$(cd "$(dirname "$0")/.." && pwd)
ejabberd_version=26.09-1
release_dir=/opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin
commit=$(git -C "$here" rev-parse --short HEAD 2>/dev/null || echo unknown)
dirty=$(git -C "$here" diff --quiet -- ejabberd/modules/mod_apush 2>/dev/null || echo .dirty)
stamp=$(git -C "$here" log -1 --format=%cd --date=format:%Y%m%d -- ejabberd/modules/mod_apush 2>/dev/null || date +%Y%m%d)
version="0~${stamp}.${commit}${dirty}+ejabberd${ejabberd_version%-*}"
tag=anotherim-modules-build:local

"$engine" build --target build -t "$tag" -f "$here/ejabberd/Dockerfile" "$here"
mkdir -p "$here/$out"
"$engine" run --rm -v "$here/$out:/out" -e VERSION="$version" -e DEPENDS="ejabberd (= $ejabberd_version)" \
    -e RELEASE_DIR="$release_dir" "$tag" sh -eu -c '
pkg=/tmp/pkg
mkdir -p "$pkg/DEBIAN" "$pkg$RELEASE_DIR" "$pkg/usr/share/doc/ejabberd-mod-apush"
for beam in mod_apush mod_apush_muc mod_component_iq; do
    install -m 0644 "/build/out/$beam.beam" "$pkg$RELEASE_DIR/$beam.beam"
done
cat > "$pkg/usr/share/doc/ejabberd-mod-apush/README" <<EOF
mod_apush $VERSION -- another.im push for ejabberd 26.09 (ProcessOne .deb)

A plugin for the release'"'"'s own mod_push (XEP-0357): it decides what a
device is woken for (no receipts, markers, chat states or our own messages;
muted chats and mentions-only rooms held back; a grace period after the user
read or wrote on another device; a burst in one chat held to one push and
one more after push_window), seals the summary to the device'"'"'s key,
and publishes it to the push service the client registered (apushd).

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

and, where the Telegram gateway runs under mod_privilege, so that its own
iqs to the domain'"'"'s services (an upload slot for a sticker, a pack on
pubsub.<domain>) are not dropped unanswered (ejabberd 26.09, issue #4472):

  mod_component_iq: {}

then: ejabberdctl reload_config   (or restart ejabberd)

The push service (apushd) connects as an XEP-0114 component (push.<domain>);
see anotherim-server/compose.yaml and env.sh.

This package depends on exactly ejabberd $DEPENDS: rebuild it
(anotherim-server: make module-deb) for any other ejabberd release.
EOF
chmod 0644 "$pkg/usr/share/doc/ejabberd-mod-apush/README"
size=$(du -sk "$pkg" | cut -f1)
cat > "$pkg/DEBIAN/control" <<EOF
Package: ejabberd-mod-apush
Version: $VERSION
Architecture: amd64
Maintainer: another.im <pd@narayana.im>
Depends: $DEPENDS
Installed-Size: $size
Section: net
Priority: optional
Homepage: https://dev.another.im/another-im/anotherim-server
Description: another.im push plugin for ejabberd (mod_apush)
 Decides what another.im devices are woken for and seals what they are told;
 a plugin for ejabberd'"'"'s mod_push (XEP-0357) publishing to apushd. Built
 for ProcessOne'"'"'s ejabberd 26.09-1 package (/opt/ejabberd-26.09).
EOF
dpkg-deb --root-owner-group --build "$pkg" "/out/ejabberd-mod-apush_${VERSION}_amd64.deb"
dpkg-deb --info "/out/ejabberd-mod-apush_${VERSION}_amd64.deb" | sed -n "1,12p"
dpkg-deb --contents "/out/ejabberd-mod-apush_${VERSION}_amd64.deb"
'
