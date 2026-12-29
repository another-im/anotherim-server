# anotherim-server's Openfire (make image SERVER=openfire): Openfire built
# from its source at a pinned commit of its main branch with the patches of
# openfire/patches/openfire/, four of Ignite Realtime's own plugins (three of them
# from their source with patches, openfire/patches/<name>/; all by upstream.txt), our
# plugins (openfire/modules/) and one configuration for every deployment
# (openfire.properties). The build context is the
# repository root (Makefile).
#
# main, not a release: 5.1.2, the newest one, has no SASL2, Bind 2, FAST nor
# SCRAM-SHA-256; main, 5.2.0 to be, has them.
#
# Pinned: the base images by digest, the source and the plugins by SHA-256;
# what Maven fetches is pinned by version alone, in Openfire's own POMs.
# PATCHES=0 builds the image without any patch, the official plugins as they
# were released; PLUGIN=0 without ours.
#
# Openfire runs as the user openfire, uid and gid 9000 (as ejabberd in the
# other image: state/<domain>/certs is readable to it, 0644), never as root.
# /var/lib/openfire is the one volume: the uploads; all else that lasts is
# in PostgreSQL.

ARG MAVEN_IMAGE
ARG ECLIPSE_TEMURIN_IMAGE
ARG GOLANG_IMAGE

# ---- the picture of CAPTCHA_ENABLED=image (captcha/): one static program, the same in each of our images
FROM ${GOLANG_IMAGE} AS captcha
ENV CGO_ENABLED=0 GOTOOLCHAIN=local GOFLAGS=-buildvcs=false HOME=/tmp
COPY captcha /src
WORKDIR /src
RUN test -z "$(gofmt -l .)" && go vet . && go test . && go build -trimpath -ldflags='-s -w -buildid=' -o /captcha-image .

FROM ${MAVEN_IMAGE} AS build
ARG PATCHES=1
WORKDIR /src
COPY scripts/upstream.sh openfire/upstream.txt /upstream/
RUN /upstream/upstream.sh fetch /upstream/upstream.txt openfire /src
COPY openfire/patches/openfire /patches
# the patches' own tests, and those of the classes they change, run here
RUN set -eu; \
    export MAVEN_OPTS=-Dmaven.repo.local=/m2; tests=; : > /patches.txt; \
    if [ "$PATCHES" = 1 ]; then \
        /upstream/upstream.sh patch /patches /src; \
        for p in /patches/*.patch; do [ -e "$p" ] || continue; \
            echo "${p##*/}" >> /patches.txt; \
            tests="$tests $(sed -n 's|^+++ b/xmppserver/src/test/java/.*/\(.*Test\)\.java.*|\1|p' "$p" | xargs)"; done; \
    fi; \
    tests=$(echo $tests | tr ' ' ,); \
    mvn -B --no-transfer-progress install \
        $([ -n "$tests" ] && echo "-Dtest=$tests -Dsurefire.failIfNoSpecifiedTests=false" || echo -Dmaven.test.skip); \
    mv distribution/target/distribution-base /openfire; mv /patches.txt /openfire/; \
    rm -rf /openfire/plugins/search.jar /openfire/documentation /openfire/bin

FROM ${MAVEN_IMAGE} AS plugins
ARG PATCHES=1
COPY scripts/upstream.sh openfire/upstream.txt /upstream/
# (a jar whose source is there too has patches: built below, and taken as released with PATCHES=0 alone)
RUN set -eu; mkdir /plugins; \
    for jar in $(sed -n 's/^\([^ ]*\.jar\) .*/\1/p' /upstream/upstream.txt); do \
        [ "$PATCHES" != 1 ] || ! grep -q "^${jar%.jar} " /upstream/upstream.txt || continue; \
        /upstream/upstream.sh get /upstream/upstream.txt "$jar" "/plugins/$jar"; \
    done

# The plugins with patches, each from its release's source and with its own
# tests (openfire/patches/<name>/)
FROM ${MAVEN_IMAGE} AS patched-plugins
ARG PATCHES=1
COPY scripts/upstream.sh openfire/upstream.txt /upstream/
COPY openfire/patches /patches
RUN set -eu; mkdir /plugins; [ "$PATCHES" = 1 ] || exit 0; \
    for name in $(ls /patches | grep -vx openfire); do \
        /upstream/upstream.sh fetch /upstream/upstream.txt "$name" "/$name"; \
        /upstream/upstream.sh patch "/patches/$name" "/$name"; cd "/$name"; \
        mvn -B --no-transfer-progress package < /dev/null; \
        cp "target/$name-openfire-plugin-assembly.jar" "/plugins/$name.jar"; \
    done

# Our plugins, against the Openfire just built, but devicepush: that is for a released one too, and against it; and Setup, the entry point's
# program, against its libraries.
FROM build AS ours
ARG PLUGIN=1
ARG PLUGIN_VERSION=0.2.0
ARG PLUGIN_DATE=2026-12-24
COPY openfire /ours
RUN set -eu; mkdir /out /setup; \
    if [ "$PLUGIN" = 1 ] && [ -f /ours/modules/anotherim/pom.xml ]; then \
        cd /ours/modules/devicepush; \
        mvn -B --no-transfer-progress -Dmaven.repo.local=/m2 -Dplugin.date="$PLUGIN_DATE" package; \
        cp target/devicepush-openfire-plugin-assembly.jar /out/devicepush.jar; \
        cd /ours/modules/anotherim; \
        mvn -B --no-transfer-progress -Dmaven.repo.local=/m2 -Drevision="$PLUGIN_VERSION" -Dplugin.date="$PLUGIN_DATE" package; \
        cp target/*-openfire-plugin-assembly.jar /out/anotherim.jar; \
        cd /ours/modules/privilege; \
        mvn -B --no-transfer-progress -Dmaven.repo.local=/m2 -Drevision="$PLUGIN_VERSION" -Dplugin.date="$PLUGIN_DATE" package; \
        cp target/privilege-openfire-plugin-assembly.jar /out/privilege.jar; \
    fi; \
    javac -proc:none -Xlint:all,-classfile,-path -Werror -cp '/openfire/lib/*' -d /setup /ours/Setup.java

FROM ${ECLIPSE_TEMURIN_IMAGE}
RUN set -eux; \
    apt-get update -q; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends tini lego; \
    rm -rf /var/lib/apt/lists/*; \
    groupadd -g 9000 openfire; \
    useradd -u 9000 -g 9000 -d /var/lib/openfire -s /usr/sbin/nologin openfire; \
    install -d -o openfire -g openfire -m 0700 /var/lib/openfire /acme
COPY --from=build /openfire /opt/openfire
COPY --from=plugins /plugins /opt/openfire/plugins
COPY --from=patched-plugins /plugins /opt/openfire/plugins
COPY --from=ours /out /opt/openfire/plugins
COPY --from=ours /setup /opt/setup
COPY --from=captcha /captcha-image /usr/local/bin/
COPY openfire/openfire.properties /opt/setup/
COPY openfire/log4j2.xml /opt/openfire/lib/log4j2.xml
COPY --chmod=0755 scripts/own-networks.sh openfire/entrypoint.sh prosody/acme.sh /usr/local/bin/
COPY --chmod=0755 openfire/openfirectl /usr/local/bin/
# what Openfire writes in its own tree: its two configuration files, the
# keystore, the unpacked plugins; made anew by every start (entrypoint.sh).
# It does not run with a home it could not write to; its code stays root's.
RUN set -eu; cd /opt/openfire; rm -rf conf/*; mkdir -p logs monitoring; \
    chown openfire:openfire .; \
    chown -R openfire:openfire conf logs monitoring plugins resources/security; chmod 0700 conf resources/security
USER openfire
WORKDIR /var/lib/openfire
VOLUME /var/lib/openfire
EXPOSE 5222 5223 5269 5443 5445
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/entrypoint.sh"]
CMD ["openfire"]
