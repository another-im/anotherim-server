# anotherim-server's Openfire (make image SERVER=openfire): Openfire built
# from its source at a pinned commit of its main branch with the patches of
# openfire/patches/, four of Ignite Realtime's own plugins (plugins.sha256;
# three of them from their source with patches, patched-plugins.sha256), our
# two plugins (openfire/plugin/, openfire/privilege-plugin/) and one configuration for every deployment
# (openfire.properties). The build context is the
# repository root (Makefile).
#
# main, not a release: 5.1.2, the newest one, has no SASL2, Bind 2, FAST nor
# SCRAM-SHA-256; main, 5.2.0 to be, has them.
#
# Pinned: the base images by digest, the source and the plugins by SHA-256;
# what Maven fetches is pinned by version alone, in Openfire's own POMs.
# PATCHES=0 builds the image without any patch, the official plugins as they
# were released; PLUGIN=0 without our two.
#
# Openfire runs as the user openfire, uid and gid 9000 (as ejabberd in the
# other image: state/<domain>/certs is readable to it, 0644), never as root.
# /var/lib/openfire is the one volume: the uploads; all else that lasts is
# in PostgreSQL.

# Maven 3.9.16 on Temurin 21
FROM docker.io/library/maven@sha256:80034909d9a9f0b89d3d2c583f07f3b7650309bc4e6b886ad5b860b9e1bfa439 AS build
ARG OF_REF=0493fa90039e18242ed40f4f054ffcfde05106f1
ARG OF_SHA256=974408eb7421ca6637973486cdabfb2af230c4a6ef3b6b1709e581f07e21acb9
ARG PATCHES=1
WORKDIR /src
RUN curl -fsSL --retry 3 -o /tmp/openfire.tar.gz "https://codeload.github.com/igniterealtime/Openfire/tar.gz/$OF_REF" \
 && echo "$OF_SHA256  /tmp/openfire.tar.gz" | sha256sum -c - \
 && tar xzf /tmp/openfire.tar.gz --strip-components=1 && rm /tmp/openfire.tar.gz
COPY openfire/patches /patches
# the patches' own tests, and those of the classes they change, run here
RUN set -eu; \
    export MAVEN_OPTS=-Dmaven.repo.local=/m2; tests=; : > /patches.txt; \
    if [ "$PATCHES" = 1 ]; then \
        for p in /patches/*.patch; do [ -e "$p" ] || continue; \
            git apply --verbose "$p"; echo "${p##*/}" >> /patches.txt; \
            tests="$tests $(sed -n 's|^+++ b/xmppserver/src/test/java/.*/\(.*Test\)\.java.*|\1|p' "$p" | xargs)"; done; \
    fi; \
    tests=$(echo $tests | tr ' ' ,); \
    mvn -B --no-transfer-progress install \
        $([ -n "$tests" ] && echo "-Dtest=$tests -Dsurefire.failIfNoSpecifiedTests=false" || echo -Dmaven.test.skip); \
    mv distribution/target/distribution-base /openfire; mv /patches.txt /openfire/; \
    rm -rf /openfire/plugins/search.jar /openfire/documentation /openfire/bin

FROM docker.io/library/maven@sha256:80034909d9a9f0b89d3d2c583f07f3b7650309bc4e6b886ad5b860b9e1bfa439 AS plugins
ARG PATCHES=1
COPY openfire/plugins.sha256 /
RUN set -eu; mkdir /plugins; cd /plugins; \
    sed -n '/^[0-9a-f]\{64\} /p' /plugins.sha256 | while read -r sum file repo version patched; do \
        [ "$PATCHES$patched" != 1- ] || continue; \
        curl -fsSL --retry 3 -o "$file" \
            "https://github.com/igniterealtime/openfire-$repo-plugin/releases/download/v$version/$file"; \
        echo "$sum  $file" | sha256sum -c -; \
    done

# The plugins with patches, each from its release's source and with its own
# tests (openfire/<name>-patches/README.md)
FROM docker.io/library/maven@sha256:80034909d9a9f0b89d3d2c583f07f3b7650309bc4e6b886ad5b860b9e1bfa439 AS patched-plugins
ARG PATCHES=1
COPY openfire/patched-plugins.sha256 /in/
COPY openfire/monitoring-patches /in/monitoring-patches
COPY openfire/httpfileupload-patches /in/httpfileupload-patches
COPY openfire/externalservicediscovery-patches /in/externalservicediscovery-patches
RUN set -eu; mkdir /plugins; [ "$PATCHES" = 1 ] || exit 0; \
    sed -n '/^[0-9a-f]\{64\} /p' /in/patched-plugins.sha256 | while read -r sum name repo version; do \
        mkdir "/$name"; cd "/$name"; \
        curl -fsSL --retry 3 -o /tmp/src.tar.gz "https://github.com/igniterealtime/openfire-$repo-plugin/archive/refs/tags/v$version.tar.gz"; \
        echo "$sum  /tmp/src.tar.gz" | sha256sum -c -; tar xzf /tmp/src.tar.gz --strip-components=1; \
        for p in /in/"$name"-patches/*.patch; do git apply "$p"; done; \
        mvn -B --no-transfer-progress package < /dev/null; \
        cp "target/$name-openfire-plugin-assembly.jar" "/plugins/$name.jar"; \
    done

# Our plugins, against the Openfire just built; and Setup, the entry point's
# program, against its libraries.
FROM build AS ours
ARG PLUGIN=1
ARG PLUGIN_VERSION=0.1.0
ARG PLUGIN_DATE=2026-12-24
COPY openfire /ours
RUN set -eu; mkdir /out /setup; \
    if [ "$PLUGIN" = 1 ] && [ -f /ours/plugin/pom.xml ]; then \
        cd /ours/plugin; \
        mvn -B --no-transfer-progress -Dmaven.repo.local=/m2 -Drevision="$PLUGIN_VERSION" -Dplugin.date="$PLUGIN_DATE" package; \
        cp target/*-openfire-plugin-assembly.jar /out/anotherim.jar; \
        cd /ours/privilege-plugin; \
        mvn -B --no-transfer-progress -Dmaven.repo.local=/m2 -Drevision="$PLUGIN_VERSION" -Dplugin.date="$PLUGIN_DATE" package; \
        cp target/privilege-openfire-plugin-assembly.jar /out/privilege.jar; \
    fi; \
    javac -proc:none -Xlint:all,-classfile,-path -Werror -cp '/openfire/lib/*' -d /setup /ours/Setup.java

FROM docker.io/library/eclipse-temurin@sha256:29a28010cbba870b62ada5c495c258393aef8476c9ba886059de4901024bbd6b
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
COPY openfire/openfire.properties /opt/setup/
COPY openfire/log4j2.xml /opt/openfire/lib/log4j2.xml
COPY --chmod=0755 openfire/entrypoint.sh prosody/acme.sh /usr/local/bin/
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
