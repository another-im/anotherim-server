# anotherim-server's ejabberd: upstream's release 26.12, built from source at
# its tag (with the xmpp library its rebar.lock pins) with the patches it
# lacks (ejabberd/patches/ejabberd/, by their numbers), as a release of its
# own Erlang/OTP 28 runtime on Debian trixie, with the organisation's modules
# compiled against that release with its own erl, which is the only pairing
# BEAM files are safe in. The modules are ejabberd/modules/*; where each patch
# stands upstream: its header and docs/upstream.md. What is taken from where:
# ejabberd/upstream.txt, which the Makefile (--build-arg) and scripts/upstream.sh read.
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
# itself so a mounted volume is the mnesia directory.
#
# Stages. `release` builds ejabberd; `base` is the runtime with it; `build`
# compiles the modules, runs their eunit suites and the patches' (eunit
# comes from the official erlang image of the release's OTP major; the
# release ships none) and writes a stamp; the final image copies the stamp,
# so a red test fails the build, and gets the BEAM files and nothing of the
# build's toolchain. The build context is the repository root (Makefile).
# Everything downloaded is pinned by SHA-256 or commit; the base images by
# digest.
ARG DEBIAN_IMAGE
ARG ERLANG_IMAGE
ARG GOLANG_IMAGE
ARG EJABBERD_VERSION

# ---- the picture of CAPTCHA_ENABLED=image (captcha/): one static program, the same in each of our images
FROM ${GOLANG_IMAGE} AS captcha
ENV CGO_ENABLED=0 GOTOOLCHAIN=local GOFLAGS=-buildvcs=false HOME=/tmp
COPY captcha /src
WORKDIR /src
RUN test -z "$(gofmt -l .)" && go vet . && go test . && go build -trimpath -ldflags='-s -w -buildid=' -o /captcha-image .

# ---- the Erlang/OTP 28 image: eunit, and the release's build
FROM ${ERLANG_IMAGE} AS otp

# ---- release: ejabberd, patched, as upstream's release
FROM otp AS release
ARG EJABBERD_VERSION
RUN set -eux; \
    apt-get update -q; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
        autoconf automake make gcc g++ git curl unzip patch ca-certificates \
        libexpat1-dev libyaml-dev libssl-dev zlib1g-dev libsqlite3-dev \
        libpam0g-dev; \
    rm -rf /var/lib/apt/lists/*
COPY scripts/upstream.sh ejabberd/upstream.txt /build/upstream/
COPY ejabberd/patches/ejabberd /build/patches
COPY ejabberd/patches/xmpp /build/patches-xmpp
COPY ejabberd/patches/p1_pgsql /build/patches-p1_pgsql
# the source at the tag, ejabberd's patches applied, configured, its
# dependencies fetched (rebar.lock's), the patches of the xmpp and p1_pgsql libraries applied
RUN set -eux; \
    /build/upstream/upstream.sh fetch /build/upstream/upstream.txt ejabberd /build/src; \
    /build/upstream/upstream.sh patch /build/patches /build/src; \
    cd /build/src; \
    ./autogen.sh; \
    ./configure --with-rebar=rebar3 --enable-user=ejabberd \
        --enable-pgsql --enable-mysql --enable-sqlite --enable-redis \
        --enable-pam --enable-zlib --enable-stun --enable-sip --enable-lua; \
    grep -q "{vsn, \"$EJABBERD_VERSION\"}" vars.config; \
    make deps; \
    /build/upstream/upstream.sh patch /build/patches-xmpp _build/default/lib/xmpp; \
    /build/upstream/upstream.sh patch /build/patches-p1_pgsql _build/default/lib/p1_pgsql
# the release (upstream's `make rel`)
RUN set -eux; \
    cd /build/src; \
    make rel; \
    rm -rf /build/rel; cp -a _build/prod/rel/ejabberd /build/rel; \
    rm -f /build/rel/*.tar.gz; \
    # the patched files and the suites the patches change, for the build stage
    mkdir -p /build/patched /build/patched-test; \
    for f in $(sed -n 's|^+++ b/src/||p' /build/patches/*.patch | sort -u); do cp "src/$f" /build/patched/; done; \
    for t in $(sed -n 's|^+++ b/test/||p' /build/patches/*.patch | sort -u); do cp "test/$t" /build/patched-test/; done; \
    (cd /build/patched && ls *.erl | sed 's/\.erl$//') > /build/patched.list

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
        '# distribution, from the environment (docs/cluster.md): NODE names' \
        '# a cluster node, ejabberd@<NODE>, which listens for the other nodes on' \
        '# ERL_DIST_PORT alone (no epmd), on every address of the container (since' \
        '# 26.12 the default is 127.0.0.1); else ejabberd@localhost. +zhft: the' \
        '# halt waits 10 s at most for a peer that stopped reading. nodelay: the' \
        '# PostgreSQL driver prepares a statement in three small writes, which' \
        '# took 40 ms each time, on every connection. It is the default of every' \
        '# outgoing connection.' \
        'SPOOL_DIR=/opt/ejabberd/database' \
        'ERLANG_NODE=ejabberd@${NODE:-localhost}' \
        '[ -z "${NODE:-}" ] || { ERL_DIST_PORT=${ERL_DIST_PORT:-4370}; INET_DIST_INTERFACE=0.0.0.0; }' \
        'ERL_MAX_PORTS=${ERL_MAX_PORTS:-1048576}' \
        'ERL_PROCESSES=${ERL_PROCESSES:-2000000}' \
        'ERL_OPTIONS="+zhft 10000 +sbwt none -kernel inet_default_connect_options [{nodelay,true}] ${ERL_OPTIONS:-}"' \
        > /opt/ejabberd/conf/ejabberdctl.cfg; \
    chown -R ejabberd:ejabberd /opt/ejabberd; \
    chmod 755 /opt/ejabberd; \
    test -x "$rel/bin/ejabberdctl"

COPY --from=captcha /captcha-image /usr/local/bin/

# ---- build: the modules and the eunit suites
FROM base AS build
COPY --from=otp /usr/local/lib/erlang/lib/ /build/otp-lib/
COPY ejabberd/modules/mod_apush /build/mod_apush
COPY ejabberd/modules/mod_client_access /build/mod_client_access
COPY ejabberd/modules/mod_guests /build/mod_guests
COPY ejabberd/modules/mod_tombstones /build/mod_tombstones
COPY ejabberd/modules/mod_account_quota /build/mod_account_quota
COPY ejabberd/modules/mod_message_bounds /build/mod_message_bounds
COPY ejabberd/modules/mod_registration /build/mod_registration
COPY ejabberd/patches/ejabberd/test /build/patches/test
COPY ejabberd/sql /build/sql
COPY --from=release /build/patched /build/patched
COPY --from=release /build/patched-test /build/patched-test
COPY --from=release /build/patched.list /build/patched.list
COPY ejabberd/build-modules.sh ejabberd/test_runner.erl /build/
ARG EJABBERD_VERSION
# (the patched files are in the release: its own beams of them go into the image)
RUN EJABBERD_ROOT=/opt/ejabberd-$EJABBERD_VERSION /build/build-modules.sh \
 && echo "mod_apush, mod_client_access, mod_guests, mod_tombstones, mod_account_quota, mod_message_bounds, mod_registration and the patched ejabberd ($(tr '\n' ' ' < /build/patched.list)) eunit passed against ejabberd $EJABBERD_VERSION" > /build/eunit-passed \
 && for m in $(cat /build/patched.list); do rm /build/out/$m.beam; done

# ---- the image
FROM base
ARG EJABBERD_VERSION
COPY --from=build /build/eunit-passed /opt/ejabberd-${EJABBERD_VERSION}/eunit-passed
COPY --from=build /build/out/ /opt/ejabberd-${EJABBERD_VERSION}/lib/ejabberd-${EJABBERD_VERSION}/ebin/
# The configuration: the same for every deployment, which differ only in the
# environment's macros (ejabberd.yml's header).
COPY --chown=ejabberd:ejabberd ejabberd/ejabberd.yml /opt/ejabberd/conf/ejabberd.yml
COPY ejabberd/entrypoint.sh /usr/local/bin/ejabberd-entrypoint
COPY --chmod=0755 scripts/own-networks.sh /usr/local/bin/
RUN set -eux; \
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
