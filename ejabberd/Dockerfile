# anotherim-server's ejabberd: ProcessOne's own release of ejabberd 26.09 --
# the Debian package, which carries its Erlang/OTP 28 runtime, unpacked as it
# is, no installer scripts -- on Debian trixie, with the organisation's two
# modules compiled into the release with the release's own erl, which is the
# only pairing BEAM files are safe in:
#
#   mod_another_push      XEP-0357 push that knows about calls, the fork of
#                         mod_push that was mod_fpush; publishes to the
#                         another-fpush daemon (ejabberd_modules/mod_another_push)
#   mod_carboncopy_self   mod_carboncopy with one rule: no <sent/> carbon of a
#                         message to one's own bare JID
#                         (ejabberd_modules/mod_carboncopy_self)
#
# In-band registration behind a proof of work needs no module of ours on
# 26.09: the release's mod_register with `captcha_protected: true` and the
# top-level `captcha_pow: <difficulty>` is the XEP-0158 hashcash that was
# another-xmpp-server's mod_register_pow (processone/ejabberd#4594, ours).
#
# The layout is ProcessOne's container image's: /opt/ejabberd-26.09 the
# release, /opt/ejabberd the home (conf, database, logs, .erlang.cookie),
# user ejabberd with uid and gid 9000, `tini -- ejabberdctl foreground`,
# ERLANG_NODE=ejabberd@localhost, SPOOL_DIR pinned to /opt/ejabberd/database
# itself so a mounted volume is the mnesia directory.
#
# Two stages. `build` compiles the modules, runs their eunit suites (eunit
# comes from the official erlang image of the release's OTP major; the
# release ships none) and writes a stamp; the final image copies the stamp,
# so a red test fails the build, and gets the BEAM files and nothing of the
# build's toolchain. The build context is the repository root (Makefile).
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
COPY ejabberd_modules/mod_another_push/src /build/mod_another_push/src
COPY ejabberd_modules/mod_another_push/test /build/mod_another_push/test
COPY ejabberd_modules/mod_carboncopy_self/src /build/mod_carboncopy_self/src
COPY ejabberd_modules/mod_carboncopy_self/test /build/mod_carboncopy_self/test
RUN set -eux; \
    root=/opt/ejabberd-26.09; \
    ebin=$(find "$root/lib" -mindepth 1 -maxdepth 1 -type d -name 'ejabberd-*' -print -quit)/ebin; \
    include=$(dirname "$ebin")/include; \
    erl=$(find "$root" -path '*/bin/erl' -type f -print -quit); \
    boot=$(find "$root/releases" -name start_clean.boot -type f -print -quit); boot=${boot%.boot}; \
    test -d "$ebin" -a -d "$include" -a -n "$erl" -a -n "$boot"; \
    mkdir -p /build/lib /build/out /build/testbeam; ln -s "$(ls -d /build/otp-lib/eunit-* | head -1)" /build/lib/eunit; \
    # the modules, compiled with the release's erl against the release's
    # ejabberd; the eunit suites beside them
    srcs=$(ls /build/mod_another_push/src/*.erl /build/mod_carboncopy_self/src/*.erl | sed 's/^/"/;s/$/"/' | paste -sd,); \
    (cd "$root/bin" && "$erl" -boot "$boot" -boot_var RELEASE_LIB ../lib -noshell -pa "$root/lib"/*/ebin \
      -eval "Rs = [compile:file(S, [{i, \"$include\"}, report_errors, report_warnings, debug_info, {outdir, \"/build/out\"}]) || S <- [$srcs]], case lists:all(fun(R) -> is_tuple(R) andalso element(1, R) =:= ok end, Rs) of true -> halt(0); false -> io:format(\"~p~n\", [Rs]), halt(1) end."); \
    tests=$(ls /build/mod_another_push/test/*.erl /build/mod_carboncopy_self/test/*.erl | sed 's/^/"/;s/$/"/' | paste -sd,); \
    cp /build/mod_another_push/test/ejabberd_test.yml /build/testbeam/; \
    # the push module's storage tests run a second node (Mnesia clustering): epmd first
    "$(dirname "$erl")/epmd" -daemon; \
    (cd "$root/bin" && "$erl" -boot "$boot" -boot_var RELEASE_LIB ../lib -noshell -pa "$root/lib"/*/ebin -pa /build/out -pa /build/testbeam -pa /build/lib/eunit/ebin \
      -eval "Rs = [compile:file(S, [{i, \"$include\"}, {i, \"/build/mod_another_push\"}, {i, \"/build/lib\"}, report_errors, report_warnings, {outdir, \"/build/testbeam\"}]) || S <- [$tests]], true = lists:all(fun(R) -> is_tuple(R) andalso element(1, R) =:= ok end, Rs), case eunit:test([mod_another_push_tests, mod_carboncopy_self_tests], [verbose]) of ok -> halt(0); _ -> halt(1) end."); \
    echo "mod_another_push and mod_carboncopy_self eunit passed against ejabberd 26.09-1" > /build/eunit-passed

# ---- the image
FROM base
COPY --from=build /build/eunit-passed /opt/ejabberd-26.09/eunit-passed
COPY --from=build /build/out/ /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/
RUN set -eux; \
    test -f /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_another_push.beam \
         -a -f /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_another_push_keepalive.beam \
         -a -f /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_carboncopy_self.beam; \
    chown -R root:root /opt/ejabberd-26.09; chmod -R a+rX /opt/ejabberd-26.09
# The VM's filename encoding follows the locale; without one it is latin1,
# which the release warns about at every start.
ENV LANG=C.UTF-8 LC_ALL=C.UTF-8
USER ejabberd
WORKDIR /opt/ejabberd
ENTRYPOINT ["/usr/bin/tini", "--", "ejabberdctl"]
CMD ["foreground"]
