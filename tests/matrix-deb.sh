#!/bin/sh
# make test-matrix-deb: ejabberd-mod-matrix-gw (make module-deb) on ejabberd
# 26.12 as ProcessOne's package ships it (ejabberd/deb.Dockerfile's base stage: the
# release unpacked, none of this repository's modules), configured as the
# package's README says, asked its federation version over HTTP: the fork's
# name with -pa in ejabberdctl.cfg, and the release's own without it, so the
# shadowing is what makes the difference (ejabberd-mod-megolm, which it
# depends on, installed beside it).
#
#   tests/matrix-deb.sh [DIST]     DIST holds the .deb (dist)
set -eu
engine=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
here=$(cd "$(dirname "$0")/.." && pwd)
dist=${1:-dist}
deb=$(ls "$here/$dist"/ejabberd-mod-matrix-gw_*_amd64.deb 2>/dev/null | tail -1)
[ -n "$deb" ] || { echo "no ejabberd-mod-matrix-gw .deb in $dist: make module-deb"; exit 1; }
# the gateway reads the devices' keys through mod_megolm (megolm-0), its dependency
megolm_deb=$(ls "$here/$dist"/ejabberd-mod-megolm_*_amd64.deb 2>/dev/null | tail -1)
[ -n "$megolm_deb" ] || { echo "no ejabberd-mod-megolm .deb in $dist: make module-deb"; exit 1; }
tag=anotherim-ejabberd-stock:local
"$engine" build -q --target base -t "$tag" -f "$here/ejabberd/deb.Dockerfile" "$here" >/dev/null

status=0
"$engine" run --rm --user root --entrypoint sh -v "$deb:/tmp/matrix-gw.deb:ro,z" -v "$megolm_deb:/tmp/megolm.deb:ro,z" "$tag" -eu -c '
fail=0
check() { if eval "$2"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi; }
# the release here is unpacked, not registered with dpkg: its dependency
# on ejabberd (= 26.12-1) cannot be met, the rest of the install is dpkg'"'"'s
dpkg -i --force-depends /tmp/megolm.deb /tmp/matrix-gw.deb >/dev/null 2>&1
dir=/opt/ejabberd-26.12/lib/anotherim-mod_matrix_gw/ebin
check "the package installs its beams in a directory of its own" "test -f $dir/mod_matrix_gw.beam && test -f $dir/mod_matrix_gw_store.beam"
check "and leaves the release'"'"'s own" "test -f /opt/ejabberd-26.12/lib/ejabberd-26.12.0/ebin/mod_matrix_gw.beam"
check "it depends on exactly ejabberd 26.12-1 and on its mod_megolm" "dpkg-deb -f /tmp/matrix-gw.deb Depends | grep -qx \"ejabberd (= 26.12-1), ejabberd-mod-megolm (= \$(dpkg-deb -f /tmp/megolm.deb Version))\""
check "mod_megolm is in the release'"'"'s ebin" "test -f /opt/ejabberd-26.12/lib/ejabberd-26.12.0/ebin/mod_megolm.beam"
# read from the package: the Debian image excludes /usr/share/doc from installs
check "its README says how to configure it" \
    "dpkg-deb --fsys-tarfile /tmp/matrix-gw.deb | tar -xO ./usr/share/doc/ejabberd-mod-matrix-gw/README | grep -q ERL_OPTIONS"
cat > /opt/ejabberd/conf/ejabberd.yml <<EOF
hosts: [another.test]
loglevel: info
## the gateway keeps its rows in SQL (production: PostgreSQL)
sql_type: sqlite
sql_database: /opt/ejabberd/database/matrix-gw.db
listen:
  -
    port: 8448
    ip: "127.0.0.1"
    module: ejabberd_http
    request_handlers:
      /_matrix: mod_matrix_gw
modules:
  mod_megolm: {}
  mod_matrix_gw:
    key_name: test
    key: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
EOF
chown -R ejabberd:ejabberd /opt/ejabberd
cfg=/opt/ejabberd/conf/ejabberdctl.cfg
cp $cfg /tmp/ejabberdctl.cfg.stock
ctl() { su ejabberd -s /bin/sh -c "HOME=/opt/ejabberd LANG=C.UTF-8 LC_ALL=C.UTF-8 ejabberdctl $*"; }
version() {
    # a start that fails at once (a loaded host, the epmd of the stop
    # before still going) is tried again; the answer, or none, is the check
    v=
    for _ in 1 2 3; do
        ctl start >/dev/null 2>&1 && break
        sleep 5
    done
    # condition waits, long enough for a host at load 300+ (2026-11-28: a
    # first start there answered after the old 60 s + 20 s)
    for _ in $(seq 180); do ctl status >/dev/null 2>&1 && break; sleep 1; done
    for _ in $(seq 60); do
        v=$(curl -s http://127.0.0.1:8448/_matrix/federation/v1/version || true)
        [ -n "$v" ] && break
        sleep 1
    done
    ctl stop >/dev/null 2>&1 || true; ctl stopped >/dev/null 2>&1 || sleep 5
    echo "$v"
}
echo "ERL_OPTIONS=\"-pa $dir\"" >> $cfg
v=$(version); echo "  with -pa: $v"
check "with -pa, the fork answers (its federation/v1/version, with its commit)" "echo \"\$v\" | grep -q \"mod_matrix_gw-tacky.*0.1+[0-9a-f]\""
cp /tmp/ejabberdctl.cfg.stock $cfg
v=$(version); echo "  without: $v"
check "without, the release'"'"'s own module does" "echo \"\$v\" | grep -q \"\\\"ejabberd/mod_matrix_gw\\\"\""
exit $fail
' || status=1

exit $status
