# anotherim-server's ejabberd: ProcessOne's own release of ejabberd 26.09 --
# the Debian package, which carries its Erlang/OTP 28 runtime, unpacked as it
# is, no installer scripts -- on Debian trixie, with the organisation's
# modules compiled into the release with the release's own erl, which is the
# only pairing BEAM files are safe in:
#
#   mod_apush             a plugin for the release's own mod_push (XEP-0357):
#                         what a device is woken for, sealed to its key,
#                         published to apushd (ejabberd/modules/mod_apush),
#                         with mod_apush_muc reading a room's salt
#   mod_s3_upload         HTTP File Upload (XEP-0363) as presigned PUTs into
#                         an S3 bucket (ejabberd/modules/mod_s3_upload)
#   mod_component_iq      a component's own iqs to the domain's services
#                         (pubsub, upload) not dropped by mod_privilege
#                         (processone/ejabberd#4472); redundant beside
#                         ejabberd-mod-privilege.patch, kept until
#                         production has that (it changes nothing there)
#   mod_schedule          a message held and sent later as the user
#                         (urn:tacky:schedule:0), in Mnesia (or SQL), once
#                         over a cluster (ejabberd/modules/mod_schedule)
#   mod_client_access     XEP-0494 Client Access Management for the user's
#                         own account: sessions (live, hibernated), FAST
#                         tokens and push registrations listed and revoked
#                         (ejabberd/modules/mod_client_access)
#   mod_guests            what an anonymous session (the group rooms'
#                         guests) may do: write only to itself, the domain
#                         and the rooms; proof of work before it, a rate per
#                         address and a cap; what a crash left swept at start
#                         (ejabberd/modules/mod_guests)
#   mod_tombstones        a deleted account's username never registered
#                         again: a tombstone kept at its removal, in
#                         Mnesia (or SQL) (ejabberd/modules/mod_tombstones)
#   mod_asip              the XMPP-to-SIP phone gateway: numbers as
#                         <number>@sip.<domain>, the PBX registered with
#                         ejabberd as its SIP peer (ejabberd/modules/mod_asip;
#                         replaces the release's mod_sip, which stays unloaded)
#   mod_megolm            the server's side of https://ns.another.im/megolm/0:
#                         the claim of the devices' one-time keys from their
#                         PEP pool (ejabberd/modules/mod_megolm)
#   mod_matrix_gw         our fork of the release's Matrix gateway, under
#                         upstream's module names: its beams replace the
#                         release's own in ebin (ejabberd/modules/mod_matrix_gw)
#
# In-band registration behind a proof of work needs no module of ours on
# 26.09: the release's mod_register with `captcha_protected: true` and the
# top-level `captcha_pow: <difficulty>` is the XEP-0158 hashcash that was
# another-xmpp-server's mod_register_pow (processone/ejabberd#4594, ours).
# A captcha_protected room's join challenge carries the same proof of work
# only with ejabberd/patches/ejabberd-captcha-pow-challenges.patch; a room
# lets a user who solved its CAPTCHA back in without a new one for
# captcha_grace_period with ejabberd-muc-captcha-grace.patch
# (processone/ejabberd#4659); and a MUC/Sub subscribe that passed it is
# answered with ejabberd-muc-captcha-subscribe.patch. mod_privilege lets a
# component's plain iqs through to any JID and no longer crashes on its
# payload-less results with ejabberd-mod-privilege.patch (#4651). A SASL
# ANONYMOUS user (the group rooms' guests) is removed with its data when
# its session ends, and sets no password, with ejabberd-sasl-anonymous.patch
# (ejabberd_auth_anonymous, mod_register, mod_last); it is named by the
# anonymous_username option (guest-<hex> here) with
# ejabberd-anonymous-username.patch and its library half,
# xmpp-anonymous-username.patch (xmpp_sasl_anonymous, xmpp, xmpp_config of
# the xmpp library 1.13.5, whose patched beams go over the release's in
# lib/xmpp-1.13.5/ebin); it logs in over SASL2 with Bind 2 (a stream that
# names no user is offered SASL2 with the mechanisms of SASL) and gets no FAST
# token or SCRAM upgrade with xmpp-sasl2-anonymous.patch (xmpp_stream_in,
# processone/xmpp#121) and ejabberd-sasl2-anonymous.patch (mod_auth_fast,
# mod_scram_upgrade, processone/ejabberd#4671). XEP-0191: a stanza to a
# blocked JID is refused with <blocked/> (ejabberd-blocking-error.patch) and
# a message to one is neither archived nor carboned
# (ejabberd-blocked-not-archived.patch); SCRAM takes the gs2 flag y where
# there is no channel binding, a WebSocket (xmpp-scram-gs2-y.patch,
# xmpp_sasl_scram); a members-only room holds no non-member, neither by a
# role it remembered nor as a MUC/Sub subscriber
# (ejabberd-muc-membersonly.patch, mod_muc_room); a client that cannot
# solve captcha_pow in band has a web browser solve it on the challenge's
# page, and mod_register_web asks for it (ejabberd-captcha-pow-web.patch,
# ejabberd_captcha and mod_register_web); an invitation's in-band
# registration (XEP-0445) is asked no CAPTCHA while its token is valid and
# unused (ejabberd-invite-preauth-captcha.patch, mod_register and
# mod_invites_register). The build stage
# applies them to the 26.09 source in the order of ejabberd/patches/series,
# compiles the files they touch with the rest -- and every source file of
# the release that includes a header they change (#4659 adds a field to
# mod_muc_room.hrl's #state{}, so mod_mam, mod_muc_admin, ... are rebuilt
# against it: a beam of the release's would take the room's state for a
# record of another size) -- and the image carries their BEAM files over
# the release's own, and the patched headers over the release's include/.
#
# The layout is ProcessOne's container image's: /opt/ejabberd-26.09 the
# release, /opt/ejabberd the home (conf, database, logs, .erlang.cookie),
# user ejabberd with uid and gid 9000, `tini -- ejabberdctl foreground`
# (through entrypoint.sh, which makes a container stop ejabberd's own),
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
COPY ejabberd/modules/mod_apush /build/mod_apush
COPY ejabberd/modules/mod_s3_upload /build/mod_s3_upload
COPY ejabberd/modules/mod_component_iq /build/mod_component_iq
COPY ejabberd/modules/mod_schedule /build/mod_schedule
COPY ejabberd/modules/mod_client_access /build/mod_client_access
COPY ejabberd/modules/mod_guests /build/mod_guests
COPY ejabberd/modules/mod_tombstones /build/mod_tombstones
COPY ejabberd/modules/mod_asip /build/mod_asip
COPY ejabberd/modules/mod_megolm /build/mod_megolm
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
 && echo "mod_apush, mod_s3_upload, mod_component_iq, mod_schedule, mod_client_access, mod_guests, mod_tombstones, mod_megolm, mod_asip, mod_matrix_gw and the patched ejabberd ($(tr '\n' ' ' < /build/patched.list)) and xmpp ($(tr '\n' ' ' < /build/patched-xmpp.list)) eunit passed against ejabberd 26.09-1" > /build/eunit-passed \
 && (cd /build/out && sha256sum mod_matrix_gw*.beam) > /build/matrix-gw.sha256

# ---- the image
FROM base
COPY --from=build /build/eunit-passed /opt/ejabberd-26.09/eunit-passed
COPY --from=build /build/out/ /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/
COPY --from=build /build/patched-include/ /opt/ejabberd-26.09/lib/ejabberd-26.9.0/include/
COPY --from=build /build/out-xmpp/ /opt/ejabberd-26.09/lib/xmpp-1.13.5/ebin/
COPY --from=build /build/matrix-gw.sha256 /opt/ejabberd-26.09/matrix-gw.sha256
# The configuration: the same for every deployment, which differ only in the
# environment's macros (ejabberd.yml's header).
COPY --chown=ejabberd:ejabberd ejabberd/ejabberd.yml /opt/ejabberd/conf/ejabberd.yml
# The Matrix gateway's: ejabberd.yml and the gateway, which the entry point
# runs ejabberd on with MATRIX_GW=1 (matrix-gw.yml's header).
COPY --chown=ejabberd:ejabberd ejabberd/matrix-gw.yml /opt/ejabberd/conf/matrix-gw.yml
COPY ejabberd/entrypoint.sh /usr/local/bin/ejabberd-entrypoint
RUN set -eux; \
    test -f /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_apush.beam; \
    test -f /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_apush_muc.beam; \
    test -f /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_s3_upload.beam; \
    test -f /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_component_iq.beam; \
    test -f /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_schedule.beam; \
    test -f /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_schedule_mnesia.beam; \
    test -f /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_schedule_sql.beam; \
    test -f /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_client_access.beam; \
    test -f /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_guests.beam; \
    test -f /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_tombstones.beam; \
    test -f /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_tombstones_mnesia.beam; \
    test -f /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_tombstones_sql.beam; \
    test -f /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_megolm.beam; \
    for m in mod_asip mod_asip_call mod_asip_registrar mod_asip_opt mod_asip_sdp mod_asip_jingle; do \
        test -f /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/$m.beam; done; \
    # the fork's beams are the ones in ebin, the release's replaced
    (cd /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin && sha256sum -c --quiet /opt/ejabberd-26.09/matrix-gw.sha256); \
    grep -q 'solve the proof of work' /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/ejabberd_captcha.beam; \
    grep -q pow-counter /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/ejabberd_captcha.beam; \
    grep -q captcha_needed /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_invites_register.beam; \
    grep -q captcha_grace_period /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_muc_opt.beam; \
    grep -q captcha_passed /opt/ejabberd-26.09/lib/ejabberd-26.9.0/include/mod_muc_room.hrl; \
    grep -q is_anonymous_auth_module /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_register.beam; \
    grep -q anonymous_username /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/ejabberd_options.beam; \
    grep -q random_hex /opt/ejabberd-26.09/lib/xmpp-1.13.5/ebin/xmpp_sasl_anonymous.beam; \
    grep -q ejabberd_auth_anonymous /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_auth_fast.beam; \
    grep -q ejabberd_auth_anonymous /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin/mod_scram_upgrade.beam; \
    test -f /opt/ejabberd-26.09/lib/xmpp-1.13.5/ebin/xmpp_stream_in.beam; \
    chown -R root:root /opt/ejabberd-26.09; chmod -R a+rX /opt/ejabberd-26.09
# The VM's filename encoding follows the locale; without one it is latin1,
# which the release warns about at every start.
ENV LANG=C.UTF-8 LC_ALL=C.UTF-8
USER ejabberd
WORKDIR /opt/ejabberd
ENTRYPOINT ["/usr/bin/tini", "--", "ejabberd-entrypoint"]
CMD ["foreground"]
