# anotherim-server's ejabberd, for the image and for the .debs alike:
# ProcessOne's own release of ejabberd 26.12 -- the Debian package, which
# carries its Erlang/OTP 28 runtime, unpacked as it is, no installer scripts
# -- on Debian trixie, with the organisation's modules (ejabberd/modules/*)
# and the patches 26.12 lacks (ejabberd/patches/) compiled against that
# release with its own erl, which is the only pairing BEAM files are safe in.
# Which patches and where each stands upstream: README.md, "Patched ejabberd".
#
# Stages. `base` is the release as ProcessOne ships it (tests/matrix-deb.sh
# runs it too); `build` applies the patches to the 26.12 source, compiles
# the files they touch and the modules, runs every eunit suite (eunit comes
# from the official erlang image of the release's OTP major; the release
# ships none) and writes a stamp; ejabberd/module-deb.sh packages its beams
# as .debs for a server running ProcessOne's package; the final image is
# `base` with the same beams and the configuration. A red test fails the
# build. The build context is the repository root (Makefile). Everything
# downloaded is pinned by SHA-256; the base images by digest.
#
# The layout is ProcessOne's container image's: /opt/ejabberd-26.12 the
# release, /opt/ejabberd the home (conf, database, logs, .erlang.cookie),
# user ejabberd with uid and gid 9000, `tini -- ejabberdctl foreground`
# (through entrypoint.sh, which makes a container stop ejabberd's own),
# ERLANG_NODE=ejabberd@localhost (ejabberd@<NODE> in a cluster), SPOOL_DIR
# pinned to /opt/ejabberd/database itself so a mounted volume is the mnesia
# directory.
ARG DEBIAN_IMAGE=docker.io/library/debian@sha256:7792b1f7702a86946cd518db72b6a407302c3e9bc1635634368b878189e8221c
ARG ERLANG_IMAGE=docker.io/library/erlang@sha256:c4bccaf81286162e05f6fc6fef3d2d8d005c99a7bf16a8f6557435af75f14010
ARG EJABBERD_VERSION=26.12-1

# ---- the Erlang/OTP 28 image: eunit, nothing else of it
FROM ${ERLANG_IMAGE} AS otp

# ---- the runtime: the release and tini
FROM ${DEBIAN_IMAGE} AS base
ARG EJABBERD_VERSION
ARG EJABBERD_DEB_URL=https://github.com/processone/ejabberd/releases/download/26.12/ejabberd_26.12-1_amd64.deb
ARG EJABBERD_DEB_SHA256=1f951eaed19a0eda55dd40515781bca923a587a855b75e628a6508bea588e2e1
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
    mkdir -p /opt/ejabberd/conf /opt/ejabberd/database /opt/ejabberd/logs /opt/ejabberd/upload; \
    printf '%s\n' \
        '# ejabberdctl.cfg: the release defaults, except the mnesia directory,' \
        '# which is the mounted volume itself, the node, its limits and the' \
        '# distribution, from the environment (README.md "Modes and cluster"): NODE names' \
        '# a cluster node, ejabberd@<NODE>, which listens for the other nodes on' \
        '# ERL_DIST_PORT alone (no epmd), on every address of the container (since' \
        '# 26.12 the default is 127.0.0.1); else ejabberd@localhost. +zhft: the' \
        '# halt waits 10 s at most for a peer that stopped reading.' \
        'SPOOL_DIR=/opt/ejabberd/database' \
        'ERLANG_NODE=ejabberd@${NODE:-localhost}' \
        '[ -z "${NODE:-}" ] || { ERL_DIST_PORT=${ERL_DIST_PORT:-4370}; INET_DIST_INTERFACE=0.0.0.0; }' \
        'ERL_MAX_PORTS=${ERL_MAX_PORTS:-1048576}' \
        'ERL_PROCESSES=${ERL_PROCESSES:-2000000}' \
        'ERL_OPTIONS="+zhft 10000 +sbwt none ${ERL_OPTIONS:-}"' \
        > /opt/ejabberd/conf/ejabberdctl.cfg; \
    chown -R ejabberd:ejabberd /opt/ejabberd; \
    chmod 755 /opt/ejabberd; \
    test -x "/opt/ejabberd-${EJABBERD_VERSION%-*}/bin/ejabberdctl"

# ---- build: the patched files, the modules and the eunit suites
FROM base AS build
COPY --from=otp /usr/local/lib/erlang/lib/ /build/otp-lib/
# ejabberd's own source of the release, the patches applied: the files they
# change into /build/patched, their eunit suites into /build/patched-test
ARG EJABBERD_SRC_URL=https://github.com/processone/ejabberd/archive/refs/tags/26.12.tar.gz
ARG EJABBERD_SRC_SHA256=9944fa2dcecbd6802ccd775d624292bfb0941be397984e7c41c21fdb5ff1eb62
COPY ejabberd/patches /build/patches
RUN set -eux; \
    apt-get update -q; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends patch; \
    rm -rf /var/lib/apt/lists/*; \
    mkdir -p /build/src /build/patched /build/patched-test; \
    cd /build/src; \
    curl -fsSL -o ejabberd.tar.gz "$EJABBERD_SRC_URL"; \
    echo "$EJABBERD_SRC_SHA256  ejabberd.tar.gz" | sha256sum -c -; \
    tar xzf ejabberd.tar.gz --strip-components=1; \
    series=$(grep -v '^#' /build/patches/series); \
    test "$(echo "$series" | sort)" = "$(cd /build/patches && ls *.patch | sort)"; \
    # src/ and test/ alone: a changed header would need every file of the
    # release that includes it rebuilt
    ! sed -n 's|^+++ b/||p' /build/patches/*.patch | grep -v '^src/[a-z0-9_]*\.erl$\|^test/[a-z0-9_]*\.erl$'; \
    for p in $series; do patch -p1 --no-backup-if-mismatch -F0 < "/build/patches/$p"; done; \
    for f in $(sed -n 's|^+++ b/src/||p' /build/patches/*.patch | sort -u); do cp "src/$f" /build/patched/; done; \
    for t in $(sed -n 's|^+++ b/test/||p' /build/patches/*.patch | sort -u); do cp "test/$t" /build/patched-test/; done; \
    (cd /build/patched && ls *.erl | sed 's/\.erl$//') > /build/patched.list
COPY ejabberd/modules/mod_apush /build/mod_apush
COPY ejabberd/modules/mod_client_access /build/mod_client_access
COPY ejabberd/modules/mod_guests /build/mod_guests
COPY ejabberd/modules/mod_tombstones /build/mod_tombstones
COPY ejabberd/modules/mod_megolm /build/mod_megolm
COPY ejabberd/modules/mod_account_quota /build/mod_account_quota
COPY ejabberd/modules/mod_matrix_gw /build/mod_matrix_gw
COPY ejabberd/build-modules.sh ejabberd/test_runner.erl /build/
# the fork's last commit, for its federation/v1/version (the Makefile's)
ARG MATRIX_GW_STAMP=unknown
ARG EJABBERD_VERSION
RUN EJABBERD_ROOT=/opt/ejabberd-${EJABBERD_VERSION%-*} MATRIX_GW_STAMP=$MATRIX_GW_STAMP /build/build-modules.sh \
 && echo "mod_apush, mod_client_access, mod_guests, mod_tombstones, mod_megolm, mod_account_quota, mod_matrix_gw and the patched ejabberd ($(tr '\n' ' ' < /build/patched.list)) eunit passed against ejabberd $EJABBERD_VERSION" > /build/eunit-passed \
 && (cd /build/out && sha256sum mod_matrix_gw*.beam) > /build/matrix-gw.sha256

# ---- the image
FROM base
ARG EJABBERD_VERSION
COPY --from=build /build/eunit-passed /build/matrix-gw.sha256 /build/out/ /tmp/out/
# The configuration: the same for every deployment, which differ only in the
# environment's macros (ejabberd.yml's header).
COPY --chown=ejabberd:ejabberd ejabberd/ejabberd.yml /opt/ejabberd/conf/ejabberd.yml
# The Matrix gateway's: ejabberd.yml and the gateway, which the entry point
# runs ejabberd on with MATRIX_GW=1 (matrix-gw.yml's header).
COPY --chown=ejabberd:ejabberd ejabberd/matrix-gw.yml /opt/ejabberd/conf/matrix-gw.yml
COPY ejabberd/entrypoint.sh /usr/local/bin/ejabberd-entrypoint
RUN set -eux; \
    root=/opt/ejabberd-${EJABBERD_VERSION%-*}; \
    ebin=$(echo "$root"/lib/ejabberd-*/ebin); test -d "$ebin"; \
    # over the release's own: the patched files, and the Matrix gateway
    # fork, which keeps upstream's module names
    mv /tmp/out/eunit-passed /tmp/out/matrix-gw.sha256 "$root/"; \
    mv /tmp/out/*.beam "$ebin/"; rmdir /tmp/out; \
    (cd "$ebin" && sha256sum -c --quiet "$root/matrix-gw.sha256"); \
    chown -R root:root "$root"; chmod -R a+rX "$root"
# The VM's filename encoding follows the locale; without one it is latin1,
# which the release warns about at every start.
ENV LANG=C.UTF-8 LC_ALL=C.UTF-8
USER ejabberd
WORKDIR /opt/ejabberd
ENTRYPOINT ["/usr/bin/tini", "--", "ejabberd-entrypoint"]
CMD ["foreground"]
