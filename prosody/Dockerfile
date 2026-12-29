# anotherim-server's Prosody (make image SERVER=prosody): Prosody 13's own
# release package (packages.prosody.im) on Debian trixie with Lua 5.4, our
# mod_apush beside its mod_cloud_notify, the few community modules of
# upstream.txt, one configuration for every deployment
# (prosody.cfg.lua), and lego for TLS_CERTS=acme (acme.sh, a container of its
# own from this image). The build context is the repository root (Makefile).
#
# Stock Prosody plus modules: nothing of Prosody's own is changed. Three
# community modules have patches of ours, five in all (patches/), meant for
# their repository.
#
# Pinned: the base image by digest, Prosody's package and each community
# module by SHA-256; what Debian provides comes from trixie as of the build.
#
# Prosody runs as the user prosody, uid and gid 9000 (as ejabberd in the
# other image: state/<domain>/certs is readable to it, 0644), never as
# root. /var/lib/prosody is the one volume: the uploads (http_file_share);
# all else that lasts is in PostgreSQL.
ARG DEBIAN_IMAGE
ARG GOLANG_IMAGE

# ---- the picture of CAPTCHA_ENABLED=image (captcha/): one static program, the same in each of our images
FROM ${GOLANG_IMAGE} AS captcha
ENV CGO_ENABLED=0 GOTOOLCHAIN=local GOFLAGS=-buildvcs=false HOME=/tmp
COPY captcha /src
WORKDIR /src
RUN test -z "$(gofmt -l .)" && go vet . && go test . && go build -trimpath -ldflags='-s -w -buildid=' -o /captcha-image .

FROM ${DEBIAN_IMAGE} AS modules
RUN apt-get update -q && apt-get install -y -q --no-install-recommends ca-certificates curl patch
COPY scripts/upstream.sh prosody/upstream.txt /upstream/
COPY prosody/patches/prosody-modules /patches
RUN set -eu; \
    /upstream/upstream.sh fetch /upstream/upstream.txt prosody-modules /modules; \
    /upstream/upstream.sh patch /patches /modules; \
    /upstream/upstream.sh get /upstream/upstream.txt "prosody/$(dpkg --print-architecture)" /deb/prosody.deb

FROM ${DEBIAN_IMAGE}
RUN --mount=type=bind,from=modules,source=/deb,target=/mnt \
    set -eux; \
    apt-get update -q; \
    apt-get install -y -q --no-install-recommends ca-certificates curl; \
    groupadd -g 9000 prosody; \
    useradd -u 9000 -g 9000 -d /var/lib/prosody -s /usr/sbin/nologin prosody; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
        lua5.4 lua-dbi-postgresql lua-unbound lego tini /mnt/prosody.deb; \
    apt-get purge -y -q --auto-remove curl; \
    rm -rf /var/lib/apt/lists/* /etc/prosody/certs /etc/prosody/conf.* /var/log/prosody; \
    [ "$(id -u prosody)" = 9000 ]; \
    install -d -o prosody -g prosody -m 0700 /var/lib/prosody /run/prosody /acme
COPY --from=modules /modules /usr/local/lib/prosody/modules
COPY prosody/modules/mod_apush/mod_apush.lua prosody/modules/mod_apush/apush_seal.lib.lua /usr/local/lib/prosody/modules/mod_apush/
COPY prosody/modules/mod_tombstones_stored /usr/local/lib/prosody/modules/mod_tombstones_stored
COPY prosody/modules/mod_token_session /usr/local/lib/prosody/modules/mod_token_session
COPY prosody/modules/mod_proxy65_flush /usr/local/lib/prosody/modules/mod_proxy65_flush
COPY prosody/modules/mod_push_fence/mod_push_fence.lua /usr/local/lib/prosody/modules/mod_push_fence/
COPY prosody/modules/mod_password_fence/mod_password_fence.lua /usr/local/lib/prosody/modules/mod_password_fence/
COPY prosody/modules/mod_sql_away/mod_sql_away.lua /usr/local/lib/prosody/modules/mod_sql_away/
COPY prosody/modules/mod_guests/*.lua /usr/local/lib/prosody/modules/mod_guests/
COPY prosody/modules/mod_captcha_pow/*.lua /usr/local/lib/prosody/modules/mod_captcha_pow/
COPY prosody/modules/mod_registration/*.lua /usr/local/lib/prosody/modules/mod_registration/
COPY prosody/modules/mod_muc_captcha/mod_muc_captcha.lua /usr/local/lib/prosody/modules/mod_muc_captcha/
COPY prosody/modules/mod_offline_archived/mod_offline_archived.lua /usr/local/lib/prosody/modules/mod_offline_archived/
COPY prosody/modules/mod_muc_sub/mod_muc_sub.lua /usr/local/lib/prosody/modules/mod_muc_sub/
COPY prosody/modules/mod_muc_account_gone/mod_muc_account_gone.lua /usr/local/lib/prosody/modules/mod_muc_account_gone/
COPY prosody/modules/mod_account_quota/*.lua /usr/local/lib/prosody/modules/mod_account_quota/
COPY prosody/modules/mod_upload_quota/*.lua /usr/local/lib/prosody/modules/mod_upload_quota/
COPY prosody/modules/mod_upload_delete/*.lua /usr/local/lib/prosody/modules/mod_upload_delete/
COPY prosody/modules/mod_upload_content/*.lua /usr/local/lib/prosody/modules/mod_upload_content/
COPY prosody/modules/mod_message_bounds/mod_message_bounds.lua /usr/local/lib/prosody/modules/mod_message_bounds/
COPY prosody/prosody.cfg.lua /etc/prosody/prosody.cfg.lua
COPY --from=captcha /captcha-image /usr/local/bin/
COPY --chmod=0755 scripts/own-networks.sh prosody/entrypoint.sh prosody/acme.sh prosody/prosodyctl /usr/local/bin/
# mod_apush's, mod_guests', the proof of work's (mod_captcha_pow/test), mod_muc_sub's, mod_muc_account_gone's, mod_tombstones_stored's, mod_offline_archived's, mod_account_quota's, mod_upload_quota's, mod_message_bounds' mod_push_fence's, mod_password_fence's and mod_sql_away's own tests and patched mod_privilege's, on the libraries of this very image
COPY prosody/modules/mod_apush /tmp/mod_apush
COPY prosody/modules/mod_guests /tmp/mod_guests
COPY prosody/modules/mod_captcha_pow /tmp/mod_captcha_pow
COPY prosody/modules/mod_registration /tmp/mod_registration
COPY prosody/modules/mod_muc_captcha /tmp/mod_muc_captcha
COPY prosody/modules/mod_offline_archived /tmp/mod_offline_archived
COPY prosody/modules/mod_muc_sub /tmp/mod_muc_sub
COPY prosody/modules/mod_muc_account_gone /tmp/mod_muc_account_gone
COPY prosody/modules/mod_tombstones_stored /tmp/mod_tombstones_stored
COPY prosody/modules/mod_account_quota /tmp/mod_account_quota
COPY prosody/modules/mod_upload_quota /tmp/mod_upload_quota
COPY prosody/modules/mod_upload_delete /tmp/mod_upload_delete
COPY prosody/modules/mod_upload_content /tmp/mod_upload_content
COPY prosody/modules/mod_message_bounds /tmp/mod_message_bounds
COPY prosody/modules/mod_push_fence /tmp/mod_push_fence
COPY prosody/modules/mod_password_fence /tmp/mod_password_fence
COPY prosody/modules/mod_sql_away /tmp/mod_sql_away
COPY prosody/patches/prosody-modules/test /tmp/patches
RUN cd /tmp/mod_apush/test && lua5.4 test_seal.lua .. && lua5.4 test_module.lua .. && rm -rf /tmp/mod_apush && \
    cd /tmp/mod_guests/test && lua5.4 test_guests.lua .. && rm -rf /tmp/mod_guests && \
    cd /tmp/mod_captcha_pow/test && lua5.4 test_captcha.lua ../.. && rm -rf /tmp/mod_captcha_pow /tmp/mod_registration /tmp/mod_muc_captcha && \
    cd /tmp/mod_offline_archived/test && lua5.4 test_offline_archived.lua ../.. && rm -rf /tmp/mod_offline_archived && \
    cd /tmp/mod_muc_sub/test && lua5.4 test_muc_sub.lua .. && rm -rf /tmp/mod_muc_sub && \
    cd /tmp/mod_muc_account_gone/test && lua5.4 test_module.lua .. && rm -rf /tmp/mod_muc_account_gone && \
    cd /tmp/mod_tombstones_stored/test && lua5.4 test_module.lua .. && rm -rf /tmp/mod_tombstones_stored && \
    cd /tmp/mod_account_quota/test && lua5.4 test_told.lua .. && cd /tmp/mod_upload_quota/test && lua5.4 test_uploads.lua ../.. && \
    rm -rf /tmp/mod_account_quota /tmp/mod_upload_* && \
    cd /tmp/mod_message_bounds/test && lua5.4 test_message_bounds.lua .. && rm -rf /tmp/mod_message_bounds && \
    cd /tmp/mod_push_fence/test && lua5.4 test_module.lua .. && rm -rf /tmp/mod_push_fence && \
    cd /tmp/mod_password_fence/test && lua5.4 test_module.lua .. && rm -rf /tmp/mod_password_fence && \
    cd /tmp/mod_sql_away/test && lua5.4 test_module.lua .. && rm -rf /tmp/mod_sql_away && \
    cd /tmp/patches && lua5.4 test_privilege.lua /usr/local/lib/prosody/modules/mod_privilege && \
    lua5.4 test_sasl2_fast.lua /usr/local/lib/prosody/modules/mod_sasl2_fast && rm -rf /tmp/patches
USER prosody
WORKDIR /var/lib/prosody
VOLUME /var/lib/prosody
EXPOSE 5222 5223 5269 5443 5445
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/entrypoint.sh"]
CMD ["prosody"]
