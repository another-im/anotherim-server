# The .debs' ejabberd (ejabberd/module-deb.sh, make module-deb): ProcessOne's
# own release of ejabberd 26.09, the one production runs -- the Debian
# package, which carries its Erlang/OTP 28 runtime, unpacked as it is, no
# installer scripts -- on Debian trixie, with the organisation's modules and
# the 26.09 set of patches (ejabberd/patches/) compiled against the release
# with its own erl, which is the only pairing BEAM files are safe in. The
# server's image is ejabberd/Dockerfile, built from upstream's master with
# the patches master lacks (ejabberd/patches-master/); this file builds no
# image of its own, its `base` stage is the stock release for
# tests/matrix-deb.sh, its `build` stage the beams module-deb.sh
# packages. The modules are ejabberd/modules/*; the build stage applies
# ejabberd/patches/ to the 26.09 source in the order of its series (the
# xmpp-*.patch to the xmpp library 1.13.5), compiles the files they touch
# -- and every source file of the release that includes a header they
# change, since a beam built on the old mod_muc_room.hrl would misread the
# room's #state{} -- and the packages carry those beams and headers over
# the release's. What each patch does: README.md, "Patched ejabberd".
#
# The layout of the base stage is ProcessOne's container image's:
# /opt/ejabberd-26.09 the release, /opt/ejabberd the home (conf, database, logs, .erlang.cookie),
# user ejabberd with uid and gid 9000, `tini -- ejabberdctl foreground`
# (through entrypoint.sh, which makes a container stop ejabberd's own),
# ERLANG_NODE=ejabberd@localhost, SPOOL_DIR pinned to /opt/ejabberd/database
# itself so a mounted volume is the mnesia directory.
#
# `build` compiles the modules, runs their eunit suites (eunit comes from
# the official erlang image of the release's OTP major; the release ships
# none) and writes a stamp, so a red test fails the build. The build
# context is the repository root.
# Everything downloaded is pinned by SHA-256; the base images by digest.
ARG DEBIAN_IMAGE=docker.io/library/debian@sha256:7792b1f7702a86946cd518db72b6a407302c3e9bc1635634368b878189e8221c
ARG ERLANG_IMAGE=docker.io/library/erlang@sha256:c4bccaf81286162e05f6fc6fef3d2d8d005c99a7bf16a8f6557435af75f14010

# ---- the Erlang/OTP 28 image: eunit, nothing else of it
FROM ${ERLANG_IMAGE} AS otp

# ---- the runtime: the release and tini
FROM ${DEBIAN_IMAGE} AS base
ARG EJABBERD_VERSION=26.09-1
ARG EJABBERD_DEB_URL=https://github.com/processone/ejabberd/releases/download/26.09/ejabberd_26.09-1_amd64.deb
ARG EJABBERD_DEB_SHA256=cff7b46d7a614f4c345c1cd7230b1d355a7c3e1f0062e6fbb514038177e4049c
RUN set -eux; \
    apt-get update -q; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
        ca-certificates curl tini procps; \
    rm -rf /var/lib/apt/lists/*; \
    mkdir -p /tmp/debs; cd /tmp/debs; \
    curl -fsSL -o ejabberd.deb "$EJABBERD_DEB_URL"; \
    echo "$EJABBERD_DEB_SHA256  ejabberd.deb" | sha256sum -c -; \
    test "$(dpkg-deb -f ejabberd.deb Package)" = ejabberd; \
    test "$(dpkg-deb -f ejabberd.deb Version)" = "$EJABBERD_VERSION"; \
    # unpack, no maintainer scripts (they want systemd, an fqdn certificate
    # and adduser); into a staging directory and then the trees wanted, never
    # onto / directly: the package carries ./lib/systemd/, which over
    # Debian's merged-usr /lib would replace the symlink with a directory
    dpkg-deb -x ejabberd.deb /tmp/debs/ej; \
    cp -a /tmp/debs/ej/opt/. /opt/; \
    cp -a /tmp/debs/ej/usr/sbin/. /usr/sbin/; \
    rm -rf /tmp/debs; \
    test -L /lib -a -e /lib/x86_64-linux-gnu/libc.so.6; \
    groupadd -g 9000 ejabberd; \
    useradd -u 9000 -g 9000 -d /opt/ejabberd -s /usr/sbin/nologin ejabberd; \
    mkdir -p /opt/ejabberd/conf /opt/ejabberd/database /opt/ejabberd/logs; \
    printf '%s\n' \
        '# ejabberdctl.cfg: the release defaults, except the mnesia directory,' \
        '# which is the mounted volume itself.' \
        'SPOOL_DIR=/opt/ejabberd/database' \
        'ERLANG_NODE=ejabberd@localhost' \
        > /opt/ejabberd/conf/ejabberdctl.cfg; \
    chown -R ejabberd:ejabberd /opt/ejabberd; \
    chmod 755 /opt/ejabberd; \
    test -x /opt/ejabberd-26.09/bin/ejabberdctl

# ---- build: the modules and their eunit suites
FROM base AS build
COPY --from=otp /usr/local/lib/erlang/lib/ /build/otp-lib/
COPY ejabberd/modules/mod_apush /build/mod_apush
COPY ejabberd/modules/mod_client_access /build/mod_client_access
COPY ejabberd/modules/mod_guests /build/mod_guests
COPY ejabberd/modules/mod_tombstones /build/mod_tombstones
COPY ejabberd/modules/mod_megolm /build/mod_megolm
COPY ejabberd/modules/mod_account_quota /build/mod_account_quota
COPY ejabberd/modules/mod_matrix_gw /build/mod_matrix_gw
# ejabberd's own source of the release, for the files ejabberd/patches/
# change: those files, patched, into /build/patched; and the source of its
# xmpp library (1.13.5, the hex package the release was built from), for the
# files the patches named xmpp-*.patch change: into /build/patched-xmpp
ARG EJABBERD_SRC_URL=https://github.com/processone/ejabberd/archive/refs/tags/26.09.tar.gz
ARG EJABBERD_SRC_SHA256=2853a0ccafc0343ba47a3a848267fd9971c521d594a29c4caa8114bc511f10ab
ARG XMPP_SRC_URL=https://repo.hex.pm/tarballs/xmpp-1.13.5.tar
ARG XMPP_SRC_SHA256=aa963277baa96b7759e0952dd937f10bc2d44fe1043ca033de801314cafabc5d
COPY ejabberd/patches /build/patches
RUN set -eux; \
    apt-get update -q; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends patch; \
    rm -rf /var/lib/apt/lists/*; \
    mkdir -p /build/src /build/patched /build/xmpp-src /build/patched-xmpp; \
    cd /build/xmpp-src; \
    curl -fsSL -o xmpp.tar "$XMPP_SRC_URL"; \
    echo "$XMPP_SRC_SHA256  xmpp.tar" | sha256sum -c -; \
    tar xf xmpp.tar contents.tar.gz; tar xzf contents.tar.gz; rm xmpp.tar contents.tar.gz; \
    cd /build/src; \
    curl -fsSL -o ejabberd.tar.gz "$EJABBERD_SRC_URL"; \
    echo "$EJABBERD_SRC_SHA256  ejabberd.tar.gz" | sha256sum -c -; \
    tar xzf ejabberd.tar.gz --strip-components=1; \
    series=$(grep -v '^#' /build/patches/series); \
    test "$(echo "$series" | sort)" = "$(cd /build/patches && ls *.patch | sort)"; \
    for p in $series; do \
        case $p in \
            xmpp-*) (cd /build/xmpp-src && patch -p1 --no-backup-if-mismatch -F0 < "/build/patches/$p") ;; \
            *) patch -p1 --no-backup-if-mismatch -F0 < "/build/patches/$p" ;; \
        esac; \
    done; \
    ejabberd_patches=$(ls /build/patches/*.patch | grep -v '/xmpp-'); \
    mkdir -p /build/patched-include /build/patched-test; \
    for f in $(sed -n 's|^+++ b/src/||p' $ejabberd_patches | sort -u); do \
        cp "src/$f" /build/patched/; \
    done; \
    for h in $(sed -n 's|^+++ b/include/||p' $ejabberd_patches | sort -u); do \
        cp "include/$h" /build/patched-include/; \
        for f in $(grep -l "^-include(\"$h\")" src/*.erl); do cp "$f" /build/patched/; done; \
    done; \
    for t in $(sed -n 's|^+++ b/test/||p' $ejabberd_patches | sort -u); do \
        cp "test/$t" /build/patched-test/; \
    done; \
    for f in $(sed -n 's|^+++ b/src/||p' /build/patches/xmpp-*.patch | sort -u); do \
        cp "/build/xmpp-src/src/$f" /build/patched-xmpp/; \
    done; \
    ls /build/patched/*.erl /build/patched-include /build/patched-test /build/patched-xmpp; \
    (cd /build/patched && ls *.erl | sed 's/\.erl$//') > /build/patched.list; \
    (cd /build/patched-xmpp && ls *.erl | sed 's/\.erl$//') > /build/patched-xmpp.list
COPY ejabberd/build-modules.sh ejabberd/test_runner.erl /build/
# the fork's last commit, for its federation/v1/version (the Makefile's)
ARG MATRIX_GW_STAMP=unknown
RUN MATRIX_GW_STAMP=$MATRIX_GW_STAMP /build/build-modules.sh \
 && echo "mod_apush, mod_client_access, mod_guests, mod_tombstones, mod_megolm, mod_account_quota, mod_matrix_gw and the patched ejabberd ($(tr '\n' ' ' < /build/patched.list)) and xmpp ($(tr '\n' ' ' < /build/patched-xmpp.list)) eunit passed against ejabberd 26.09-1" > /build/eunit-passed \
 && (cd /build/out && sha256sum mod_matrix_gw*.beam) > /build/matrix-gw.sha256
