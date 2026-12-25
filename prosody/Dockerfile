# anotherim-server's Prosody (make image SERVER=prosody): Prosody 13's own
# release package (packages.prosody.im) on Debian trixie with Lua 5.4, our
# mod_apush beside its mod_cloud_notify, the few community modules of
# modules.sha256, one configuration for every deployment
# (prosody.cfg.lua), and lego for CERTS=acme (acme.sh, a container of its
# own from this image). The build context is the repository root (Makefile).
#
# Stock Prosody plus modules: nothing of Prosody's own is changed. Two
# community modules have a patch of ours (patches/), meant for their repository.
#
# Pinned: the base image by digest, Prosody's package and each community
# module by SHA-256; what Debian provides comes from trixie as of the build.
#
# Prosody runs as the user prosody, uid and gid 9000 (as ejabberd in the
# other image: state/<domain>/certs is readable to it, 0644), never as
# root. /var/lib/prosody is the one volume: the uploads (http_file_share);
# all else that lasts is in PostgreSQL.
FROM docker.io/library/debian@sha256:7792b1f7702a86946cd518db72b6a407302c3e9bc1635634368b878189e8221c AS modules
RUN apt-get update -q && apt-get install -y -q --no-install-recommends ca-certificates curl patch
COPY prosody/modules.sha256 prosody/patches/*.patch /
RUN set -eu; \
    rev=$(sed -n 's/^# REV //p' /modules.sha256); \
    mkdir /modules; cd /modules; \
    sed -n 's/^[0-9a-f]\{64\}  //p' /modules.sha256 | while read -r f; do \
        mkdir -p "${f%/*}"; \
        curl -fsSL --retry 3 -o "$f" "https://hg.prosody.im/prosody-modules/raw-file/$rev/$f"; \
    done; \
    sha256sum -c /modules.sha256; \
    for p in /*.patch; do patch -p1 --no-backup-if-mismatch < "$p"; done

FROM docker.io/library/debian@sha256:7792b1f7702a86946cd518db72b6a407302c3e9bc1635634368b878189e8221c
ARG PROSODY_VERSION=13.0.9-1~trixie2
ARG PROSODY_SHA256_amd64=d02e6ddc40c3c2914e69531d11cd0d9c2888e0d57dee379f15c80d3fd388b975
ARG PROSODY_SHA256_arm64=7d26d9fdb3044f6c53aa13e921e52d81a2deae1590c68371b28d588efeec3295
RUN set -eux; \
    apt-get update -q; \
    apt-get install -y -q --no-install-recommends ca-certificates curl; \
    arch=$(dpkg --print-architecture); \
    case $arch in amd64) sum=$PROSODY_SHA256_amd64 ;; arm64) sum=$PROSODY_SHA256_arm64 ;; \
        *) echo "no Prosody package pinned for $arch" >&2; exit 1 ;; esac; \
    curl -fsSL --retry 3 -o /tmp/prosody.deb \
        "https://packages.prosody.im/debian/pool/main/p/prosody/prosody_${PROSODY_VERSION}_$arch.deb"; \
    echo "$sum  /tmp/prosody.deb" | sha256sum -c -; \
    groupadd -g 9000 prosody; \
    useradd -u 9000 -g 9000 -d /var/lib/prosody -s /usr/sbin/nologin prosody; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
        lua5.4 lua-dbi-postgresql lua-unbound lego tini /tmp/prosody.deb; \
    apt-get purge -y -q --auto-remove curl; \
    rm -rf /tmp/prosody.deb /var/lib/apt/lists/* /etc/prosody/certs /etc/prosody/conf.* /var/log/prosody; \
    [ "$(id -u prosody)" = 9000 ]; \
    install -d -o prosody -g prosody -m 0700 /var/lib/prosody /run/prosody /acme
COPY --from=modules /modules /usr/local/lib/prosody/modules
COPY prosody/mod_apush/mod_apush.lua prosody/mod_apush/apush_seal.lib.lua /usr/local/lib/prosody/modules/mod_apush/
COPY prosody/mod_tombstones_stored /usr/local/lib/prosody/modules/mod_tombstones_stored
COPY prosody/mod_token_session /usr/local/lib/prosody/modules/mod_token_session
COPY prosody/mod_proxy65_flush /usr/local/lib/prosody/modules/mod_proxy65_flush
COPY prosody/mod_push_fence/mod_push_fence.lua /usr/local/lib/prosody/modules/mod_push_fence/
COPY prosody/mod_guests/mod_guests.lua /usr/local/lib/prosody/modules/mod_guests/
COPY prosody/mod_captcha_pow/*.lua /usr/local/lib/prosody/modules/mod_captcha_pow/
COPY prosody/mod_register_pow/mod_register_pow.lua /usr/local/lib/prosody/modules/mod_register_pow/
COPY prosody/mod_muc_captcha/mod_muc_captcha.lua /usr/local/lib/prosody/modules/mod_muc_captcha/
COPY prosody/mod_account_quota/*.lua /usr/local/lib/prosody/modules/mod_account_quota/
COPY prosody/mod_message_bounds/mod_message_bounds.lua /usr/local/lib/prosody/modules/mod_message_bounds/
COPY prosody/prosody.cfg.lua /etc/prosody/prosody.cfg.lua
COPY --chmod=0755 prosody/entrypoint.sh prosody/acme.sh /usr/local/bin/
# mod_apush's, mod_guests', the proof of work's (mod_captcha_pow/test), mod_account_quota's, mod_message_bounds' and mod_push_fence's own tests and patched mod_privilege's, on the libraries of this very image
COPY prosody/mod_apush /tmp/mod_apush
COPY prosody/mod_guests /tmp/mod_guests
COPY prosody/mod_captcha_pow /tmp/mod_captcha_pow
COPY prosody/mod_register_pow /tmp/mod_register_pow
COPY prosody/mod_muc_captcha /tmp/mod_muc_captcha
COPY prosody/mod_account_quota /tmp/mod_account_quota
COPY prosody/mod_message_bounds /tmp/mod_message_bounds
COPY prosody/mod_push_fence /tmp/mod_push_fence
COPY prosody/patches/test /tmp/patches
RUN cd /tmp/mod_apush/test && lua5.4 test_seal.lua .. && lua5.4 test_module.lua .. && rm -rf /tmp/mod_apush && \
    cd /tmp/mod_guests/test && lua5.4 test_guests.lua .. && rm -rf /tmp/mod_guests && \
    cd /tmp/mod_captcha_pow/test && lua5.4 test_captcha.lua ../.. && rm -rf /tmp/mod_captcha_pow /tmp/mod_register_pow /tmp/mod_muc_captcha && \
    cd /tmp/mod_account_quota/test && lua5.4 test_uploads.lua .. && rm -rf /tmp/mod_account_quota && \
    cd /tmp/mod_message_bounds/test && lua5.4 test_message_bounds.lua .. && rm -rf /tmp/mod_message_bounds && \
    cd /tmp/mod_push_fence/test && lua5.4 test_module.lua .. && rm -rf /tmp/mod_push_fence && \
    cd /tmp/patches && lua5.4 test_privilege.lua /usr/local/lib/prosody/modules/mod_privilege && rm -rf /tmp/patches
USER prosody
WORKDIR /var/lib/prosody
VOLUME /var/lib/prosody
EXPOSE 5222 5223 5269 5443 5445
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/entrypoint.sh"]
CMD ["prosody"]
