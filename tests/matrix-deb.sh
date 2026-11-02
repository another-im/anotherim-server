#!/bin/sh
# make test-matrix-deb: ejabberd-mod-matrix-gw (make module-deb) on ejabberd
# 26.09 as ProcessOne's package ships it (the Dockerfile's base stage: the
# release unpacked, none of this repository's modules), configured as the
# package's README says, asked its federation version over HTTP: the fork's
# name with -pa in ejabberdctl.cfg, and the release's own without it, so the
# shadowing is what makes the difference.
#
#   tests/matrix-deb.sh [DIST]     DIST holds the .deb (dist)
set -eu
engine=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
here=$(cd "$(dirname "$0")/.." && pwd)
dist=${1:-dist}
deb=$(ls "$here/$dist"/ejabberd-mod-matrix-gw_*_amd64.deb 2>/dev/null | tail -1)
[ -n "$deb" ] || { echo "no ejabberd-mod-matrix-gw .deb in $dist: make module-deb"; exit 1; }
tag=anotherim-ejabberd-stock:local
"$engine" build -q --target base -t "$tag" -f "$here/ejabberd/Dockerfile" "$here" >/dev/null

"$engine" run --rm --user root --entrypoint sh -v "$deb:/tmp/matrix-gw.deb:ro,z" "$tag" -eu -c '
fail=0
check() { if eval "$2"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi; }
# the release here is unpacked, not registered with dpkg: its dependency
# on ejabberd (= 26.09-1) cannot be met, the rest of the install is dpkg'"'"'s
dpkg -i --force-depends /tmp/matrix-gw.deb >/dev/null 2>&1
dir=/opt/ejabberd-26.09/lib/anotherim-mod_matrix_gw/ebin
check "the package installs its beams in a directory of its own" "test -f $dir/mod_matrix_gw.beam && test -f $dir/mod_matrix_gw_store.beam"
check "and leaves the release'"'"'s own" "test -f /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_matrix_gw.beam"
check "it depends on exactly ejabberd 26.09-1" "dpkg-deb -f /tmp/matrix-gw.deb Depends | grep -qx \"ejabberd (= 26.09-1)\""
# read from the package: the Debian image excludes /usr/share/doc from installs
check "its README says how to configure it" \
    "dpkg-deb --fsys-tarfile /tmp/matrix-gw.deb | tar -xO ./usr/share/doc/ejabberd-mod-matrix-gw/README | grep -q ERL_OPTIONS"
cat > /opt/ejabberd/conf/ejabberd.yml <<EOF
hosts: [another.test]
loglevel: info
listen:
  -
    port: 8448
    ip: "127.0.0.1"
    module: ejabberd_http
    request_handlers:
      /_matrix: mod_matrix_gw
modules:
  mod_matrix_gw:
    key_name: test
    key: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
EOF
chown -R ejabberd:ejabberd /opt/ejabberd
cfg=/opt/ejabberd/conf/ejabberdctl.cfg
cp $cfg /tmp/ejabberdctl.cfg.stock
ctl() { su ejabberd -s /bin/sh -c "HOME=/opt/ejabberd LANG=C.UTF-8 LC_ALL=C.UTF-8 ejabberdctl $*"; }
version() {
    ctl start >/dev/null
    for _ in $(seq 60); do ctl status >/dev/null 2>&1 && break; sleep 1; done
    for _ in $(seq 20); do
        v=$(curl -s http://127.0.0.1:8448/_matrix/federation/v1/version) && [ -n "$v" ] && break
        sleep 1
    done
    ctl stop >/dev/null; ctl stopped >/dev/null 2>&1 || sleep 5
    echo "$v"
}
echo "ERL_OPTIONS=\"-pa $dir\"" >> $cfg
v=$(version); echo "  with -pa: $v"
check "with -pa, the fork answers (its federation/v1/version, with its commit)" "echo \"\$v\" | grep -q \"mod_matrix_gw-tacky.*0.1+[0-9a-f]\""
cp /tmp/ejabberdctl.cfg.stock $cfg
v=$(version); echo "  without: $v"
check "without, the release'"'"'s own module does" "echo \"\$v\" | grep -q \"\\\"ejabberd/mod_matrix_gw\\\"\""
exit $fail
'
