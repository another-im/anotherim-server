#!/bin/sh
# make modules SERVER=prosody: our Prosody modules as one Debian package for
# a server the operator keeps himself: prosody-modules-anotherim, any
# architecture, for prosody 13 of Debian 13 or of packages.prosody.im. It
# puts them where prosody-modules puts its own and enables none
# (MODULES.md, which goes with it). Built in a container of Debian trixie by
# digest; the same commit gives the same bytes: the files' time is their
# last commit's.
#
# Usage: prosody/modules.sh ENGINE OUTDIR      (MODULES_VERSION: another version)
set -eu
engine=${1:-podman} out=${2:-dist}
root=$(cd "$(dirname "$0")/.." && pwd)
modules="mod_apush mod_account_quota mod_guests mod_token_session mod_tombstones_stored mod_proxy65_flush mod_message_bounds mod_captcha_pow mod_register_pow mod_muc_captcha"
cd "$root"
paths="prosody/modules.sh prosody/MODULES.md $(for m in $modules; do echo "prosody/$m"; done)"
# the release's tag where one is reached, 202612.1 at it and
# 202612.1+45.g1234567 forty-five commits after; before the first such
# tag the older ones (0.1.0+45.g1234567 after v0.1.0). In the package it is
# 1:202612.1: the releases before it, 20261225.0 and .1, were larger numbers
version=${MODULES_VERSION:-$({ git describe --tags --match '[0-9][0-9][0-9][0-9][0-9][0-9].[0-9]*' 2>/dev/null ||
    git describe --tags --match 'v[0-9]*.[0-9]*.[0-9]*'; } | sed 's/^v//; s/-/+/; s/-/./')}
# shellcheck disable=SC2086
git diff --quiet HEAD -- $paths || version=$version+dirty
# shellcheck disable=SC2086
epoch=$(git log -1 --format=%ct -- $paths)
mkdir -p "$out"
rm -f "$out"/prosody-modules-anotherim_*
"$engine" run --rm --network none -v "$root/prosody:/src:ro,z" -v "$(cd "$out" && pwd):/out:z" \
    -e VERSION="$version" -e SOURCE_DATE_EPOCH="$epoch" -e MODULES="$modules" \
    docker.io/library/debian@sha256:7792b1f7702a86946cd518db72b6a407302c3e9bc1635634368b878189e8221c sh -euc '
umask 022
pkg=/tmp/pkg lib=/tmp/pkg/usr/lib/prosody/modules doc=/tmp/pkg/usr/share/doc/prosody-modules-anotherim
mkdir -p $pkg/DEBIAN $lib $doc
for m in $MODULES; do
    mkdir $lib/$m
    install -m 0644 /src/$m/*.lua $lib/$m/
done
install -m 0644 /src/MODULES.md $doc/README.md
install -m 0644 /src/mod_apush/README.md $doc/mod_apush.md
cat > $doc/copyright <<END
Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/
Upstream-Name: anotherim-server
Source: https://dev.another.im/another-im/anotherim-server

Files: *
Copyright: 2026 Paavel A.
License: MIT
 The MIT License: the text is in the LICENSE of the repository and at
 https://opensource.org/license/mit. Prosody itself is under the MIT
 License too.
END
cat > $pkg/DEBIAN/control <<END
Package: prosody-modules-anotherim
Version: 1:$VERSION
Architecture: all
Maintainer: another.im <pd@narayana.im>
Installed-Size: $(du -sk --apparent-size $pkg/usr | cut -f1)
Depends: prosody (>= 13.0)
Recommends: prosody-modules
Suggests: lua-dbi-postgresql
Section: net
Priority: optional
Homepage: https://dev.another.im/another-im/anotherim-server
Description: Prosody modules of anotherim-server
 Push for the another.im apps, a storage quota per account, guests for group
 rooms, a limit on the size and structure of a message, a proof of work
 for registration and rooms, and three small ones. None is enabled by installing them: see
 /usr/share/doc/prosody-modules-anotherim/README.md.
END
(cd $pkg && find usr -type f | LC_ALL=C sort | xargs md5sum > DEBIAN/md5sums)
find $pkg -exec touch -h -d @$SOURCE_DATE_EPOCH {} +
deb=prosody-modules-anotherim_${VERSION}_all.deb
dpkg-deb --root-owner-group -Zxz -b $pkg /out/$deb >/dev/null
cd /out && sha256sum $deb | tee $deb.sha256'
