# anotherim-server's ejabberd: upstream's master at a pinned commit
# (EJABBERD_COMMIT, with the xmpp library its rebar.lock pins), built from
# source with the patches master does not have yet (ejabberd/patches-master/,
# in the order of its series), as a release of its own Erlang/OTP 28 runtime
# on Debian trixie, with the organisation's modules compiled against that
# release with its own erl, which is the only pairing BEAM files are safe in.
# The modules are ejabberd/modules/*; which patch is in which set and where
# it stands upstream: README.md, "Patched ejabberd".
#
# The release is upstream's own (`make rel`: rebar3, the prod profile, its
# Erlang/OTP 28 runtime included), configured as ProcessOne's package is
# but for Elixir, ODBC and the debugging tools: PostgreSQL, MySQL, SQLite,
# Redis, PAM, zlib, STUN, SIP and Lua (eimp, mod_avatar's converter, with
# no image library, as in ProcessOne's package). Its dependencies are
# rebar.lock's (git commits and hex packages, which rebar3 checks), fetched
# in the build.
#
# The layout is ProcessOne's container image's: /opt/ejabberd-<version> the
# release, /opt/ejabberd the home (conf, database, logs, .erlang.cookie),
# user ejabberd with uid and gid 9000, `tini -- ejabberdctl foreground`
# (through entrypoint.sh, which makes a container stop ejabberd's own),
# ERLANG_NODE=ejabberd@localhost (ejabberd@<NODE> in a cluster), SPOOL_DIR pinned to /opt/ejabberd/database
# itself so a mounted volume is the mnesia directory. <version> is what
# upstream's configure makes of `git describe` at the commit (26.09.196:
# 26.09 and 196 commits).
#
# Stages. `release` builds ejabberd; `base` is the runtime with it; `build`
# compiles the modules, runs their eunit suites and the patches' (eunit
# comes from the official erlang image of the release's OTP major; the
# release ships none) and writes a stamp; the final image copies the stamp,
# so a red test fails the build, and gets the BEAM files and nothing of the
# build's toolchain. The build context is the repository root (Makefile).
# Everything downloaded is pinned by SHA-256 or commit; the base images by
# digest.
ARG DEBIAN_IMAGE=docker.io/library/debian@sha256:7792b1f7702a86946cd518db72b6a407302c3e9bc1635634368b878189e8221c
ARG ERLANG_IMAGE=docker.io/library/erlang@sha256:c4bccaf81286162e05f6fc6fef3d2d8d005c99a7bf16a8f6557435af75f14010
ARG EJABBERD_VERSION=26.09.196
ARG EJABBERD_COMMIT=2897ef11a90071cc0507b73f17f36cb39feeddf6

# ---- the Erlang/OTP 28 image: eunit, and the release's build
FROM ${ERLANG_IMAGE} AS otp

# ---- release: ejabberd master, patched, as upstream's release
FROM otp AS release
ARG EJABBERD_VERSION
ARG EJABBERD_COMMIT
ARG EJABBERD_SRC_URL=https://github.com/processone/ejabberd/archive/${EJABBERD_COMMIT}.tar.gz
ARG EJABBERD_SRC_SHA256=85ea5959556c5db83906c88b0600e2975f95985caafcbafa42979074316ae830
RUN set -eux; \
    apt-get update -q; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
        autoconf automake make gcc g++ git curl unzip patch ca-certificates \
        libexpat1-dev libyaml-dev libssl-dev zlib1g-dev libsqlite3-dev \
        libpam0g-dev; \
    rm -rf /var/lib/apt/lists/*
COPY ejabberd/patches-master /build/patches
# the source at the commit, ejabberd's patches applied, configured, its
# dependencies fetched (rebar.lock's)
RUN set -eux; \
    series=$(grep -v '^#' /build/patches/series); \
    test "$(echo "$series" | sort)" = "$(cd /build/patches && ls *.patch | sort)"; \
    mkdir -p /build/src; cd /build/src; \
    curl -fsSL -o /build/ejabberd.tar.gz "$EJABBERD_SRC_URL"; \
    echo "$EJABBERD_SRC_SHA256  /build/ejabberd.tar.gz" | sha256sum -c -; \
    tar xzf /build/ejabberd.tar.gz --strip-components=1; rm /build/ejabberd.tar.gz; \
    # no .git here: configure's version is what `git describe` gives there
    sed -i "s/|| echo 26\.09\`/|| echo $EJABBERD_VERSION\`/" configure.ac; \
    grep -q "|| echo $EJABBERD_VERSION\`" configure.ac; \
    for p in $series; do patch -p1 --no-backup-if-mismatch -F0 < "/build/patches/$p"; done; \
    ./autogen.sh; \
    ./configure --with-rebar=rebar3 --enable-user=ejabberd \
        --enable-pgsql --enable-mysql --enable-sqlite --enable-redis \
        --enable-pam --enable-zlib --enable-stun --enable-sip --enable-lua; \
    grep -q "{vsn, \"$EJABBERD_VERSION\"}" vars.config; \
    make deps
# the release (upstream's `make rel`)
RUN set -eux; \
    cd /build/src; \
    make rel; \
    rm -rf /build/rel; cp -a _build/prod/rel/ejabberd /build/rel; \
    rm -f /build/rel/*.tar.gz; \
    # the eunit suites upstream keeps for code of ours it took, and the
    # sources whose TEST build they call (mod_muc_room for
    # muc_captcha_grace_tests, ejabberd_captcha for captcha_pow_tests)
    mkdir -p /build/upstream-test; \
    cp test/muc_captcha_grace_tests.erl test/captcha_pow_tests.erl \
        src/mod_muc_room.erl src/ejabberd_captcha.erl /build/upstream-test/
# the patched modules are the release's (a function or option each patch
# adds; ejabberd-sm-replaced-wait.patch adds none; the release's beams are
# compressed)
RUN set -eux; \
    ebin=/build/rel/lib/ejabberd-$EJABBERD_VERSION/ebin; \
    has() { gzip -dcf "$1" | grep -q "$2" || { echo "$1 has no $2" >&2; exit 1; }; }; \
    has "$ebin/ejabberd_c2s.beam" blocked_error; \
    has "$ebin/mod_blocking.beam" is_blocked; \
    has "$ebin/mod_mam.beam" is_privacy_allowed; \
    has "$ebin/mod_carboncopy.beam" is_privacy_allowed; \
    has "$ebin/mod_muc_room.beam" own_affiliation; \
    has "$ebin/ejabberd_captcha.beam" pow_page_url; \
    has "$ebin/mod_invites_register.beam" stands_for_captcha; \
    has "$ebin/mod_pubsub.beam" maybe_send_last_pep; \
    has "$ebin/mod_http_upload.beam" use_remote_slot; \
    has "$ebin/ejabberd_captcha.beam" check_captcha_here

# ---- the runtime: the release and tini
FROM ${DEBIAN_IMAGE} AS base
ARG EJABBERD_VERSION
RUN set -eux; \
    apt-get update -q; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
        ca-certificates curl tini procps \
        libexpat1 libyaml-0-2 libssl3t64 zlib1g libsqlite3-0 libpam0g \
        libtinfo6 libstdc++6; \
    rm -rf /var/lib/apt/lists/*
COPY --from=release /build/rel /opt/ejabberd-${EJABBERD_VERSION}
RUN set -eux; \
    rel=/opt/ejabberd-$EJABBERD_VERSION; \
    # every shared object of the release finds its libraries here
    ! find "$rel" -type f \( -name '*.so' -o -perm -u+x \) -exec sh -c \
        'head -c4 "$1" | grep -q ELF && ldd "$1" | grep "not found" | sed "s|^|$1: |"' _ {} \; | grep .; \
    # the release's own ejabberdctl with this home's directories, as the
    # package's /usr/sbin/ejabberdctl is
    printf '%s\n' '#!/bin/sh' \
        ': "${CONFIG_DIR:=/opt/ejabberd/conf}"' \
        ': "${LOGS_DIR:=/opt/ejabberd/logs}"' \
        'export CONFIG_DIR LOGS_DIR' \
        "exec '$rel/bin/ejabberdctl' \"\$@\"" > /usr/sbin/ejabberdctl; \
    chmod 755 /usr/sbin/ejabberdctl; \
    groupadd -g 9000 ejabberd; \
    useradd -u 9000 -g 9000 -d /opt/ejabberd -s /usr/sbin/nologin ejabberd; \
    mkdir -p /opt/ejabberd/conf /opt/ejabberd/database /opt/ejabberd/logs /opt/ejabberd/upload; \
    printf '%s\n' \
        '# ejabberdctl.cfg: the release defaults, except the mnesia directory,' \
        '# which is the mounted volume itself, the node, its limits and the' \
        '# distribution, from the environment (README.md "Modes and cluster"): NODE names' \
        '# a cluster node, ejabberd@<NODE>, which listens for the other nodes on' \
        '# ERL_DIST_PORT alone (no epmd); else ejabberd@localhost. +zhft: the' \
        '# halt waits 10 s at most for a peer that stopped reading.' \
        'SPOOL_DIR=/opt/ejabberd/database' \
        'ERLANG_NODE=ejabberd@${NODE:-localhost}' \
        '[ -z "${NODE:-}" ] || ERL_DIST_PORT=${ERL_DIST_PORT:-4370}' \
        'ERL_MAX_PORTS=${ERL_MAX_PORTS:-1048576}' \
        'ERL_PROCESSES=${ERL_PROCESSES:-2000000}' \
        'ERL_OPTIONS="+zhft 10000 +sbwt none ${ERL_OPTIONS:-}"' \
        > /opt/ejabberd/conf/ejabberdctl.cfg; \
    chown -R ejabberd:ejabberd /opt/ejabberd; \
    chmod 755 /opt/ejabberd; \
    test -x "$rel/bin/ejabberdctl"

# ---- build: the modules and the eunit suites
FROM base AS build
COPY --from=otp /usr/local/lib/erlang/lib/ /build/otp-lib/
COPY ejabberd/modules/mod_apush /build/mod_apush
COPY ejabberd/modules/mod_client_access /build/mod_client_access
COPY ejabberd/modules/mod_guests /build/mod_guests
COPY ejabberd/modules/mod_tombstones /build/mod_tombstones
COPY ejabberd/modules/mod_megolm /build/mod_megolm
COPY ejabberd/modules/mod_account_quota /build/mod_account_quota
COPY ejabberd/modules/mod_matrix_gw /build/mod_matrix_gw
# the patches' eunit suites (ejabberd/patches/test, the 26.09 set's, which
# test what master has of it too) and upstream's for what it took of ours
COPY ejabberd/patches/test /build/patches/test
# (anonymous_username_tests are the 26.09 set's option's, which master has
# not: its anonymous users are named upstream's way)
RUN rm /build/patches/test/anonymous_username_tests.*
COPY --from=release /build/upstream-test /build/upstream-test
COPY ejabberd/build-modules.sh ejabberd/test_runner.erl /build/
# the fork's last commit, for its federation/v1/version (the Makefile's)
ARG MATRIX_GW_STAMP=unknown
ARG EJABBERD_VERSION
ARG EJABBERD_COMMIT
RUN EJABBERD_ROOT=/opt/ejabberd-$EJABBERD_VERSION MATRIX_GW_STAMP=$MATRIX_GW_STAMP \
        /build/build-modules.sh \
 && echo "mod_apush, mod_client_access, mod_guests, mod_tombstones, mod_megolm, mod_account_quota, mod_matrix_gw and the patches' eunit passed against ejabberd $EJABBERD_VERSION (master $EJABBERD_COMMIT)" > /build/eunit-passed \
 && (cd /build/out && sha256sum mod_matrix_gw*.beam) > /build/matrix-gw.sha256

# ---- the image
FROM base
ARG EJABBERD_VERSION
COPY --from=build /build/eunit-passed /opt/ejabberd-${EJABBERD_VERSION}/eunit-passed
COPY --from=build /build/out/ /opt/ejabberd-${EJABBERD_VERSION}/lib/ejabberd-${EJABBERD_VERSION}/ebin/
COPY --from=build /build/matrix-gw.sha256 /opt/ejabberd-${EJABBERD_VERSION}/matrix-gw.sha256
# The configuration: the same for every deployment, which differ only in the
# environment's macros (ejabberd.yml's header).
COPY --chown=ejabberd:ejabberd ejabberd/ejabberd.yml /opt/ejabberd/conf/ejabberd.yml
# The Matrix gateway's: ejabberd.yml and the gateway, which the entry point
# runs ejabberd on with MATRIX_GW=1 (matrix-gw.yml's header).
COPY --chown=ejabberd:ejabberd ejabberd/matrix-gw.yml /opt/ejabberd/conf/matrix-gw.yml
COPY ejabberd/entrypoint.sh /usr/local/bin/ejabberd-entrypoint
RUN set -eux; \
    ebin=/opt/ejabberd-$EJABBERD_VERSION/lib/ejabberd-$EJABBERD_VERSION/ebin; \
    # the fork's beams are the ones in ebin, the release's replaced
    (cd "$ebin" && sha256sum -c --quiet /opt/ejabberd-$EJABBERD_VERSION/matrix-gw.sha256); \
    # the release's resolver configuration, which ejabberdctl names in the
    # configuration directory (ProcessOne's package has it there)
    install -o ejabberd -g ejabberd -m 644 /opt/ejabberd-$EJABBERD_VERSION/conf/inetrc /opt/ejabberd/conf/inetrc; \
    chown -R root:root /opt/ejabberd-$EJABBERD_VERSION; chmod -R a+rX /opt/ejabberd-$EJABBERD_VERSION
# The VM's filename encoding follows the locale; without one it is latin1,
# which the release warns about at every start.
ENV LANG=C.UTF-8 LC_ALL=C.UTF-8
USER ejabberd
WORKDIR /opt/ejabberd
ENTRYPOINT ["/usr/bin/tini", "--", "ejabberd-entrypoint"]
CMD ["foreground"]
