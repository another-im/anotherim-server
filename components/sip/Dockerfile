# The SIP gateway's image (make sip-image): FreeSWITCH from its own source with
# mod_jingle (https://dev.another.im/another-im/mod_jingle), the endpoint by
# which it is the component sip.<domain>.
#
# Everything SIP and media is built here, each from its release's tag checked
# against the commit; the rest is Debian trixie's as of the build. Only the
# modules of modules.conf are built. SignalWire's own packages need an account.
#
#   target test    the module's tests of the gateway whole, with our start.sh
#                  and configuration; the image holds what that stage leaves, so it
#                  is not made without them
FROM docker.io/library/debian@sha256:7792b1f7702a86946cd518db72b6a407302c3e9bc1635634368b878189e8221c AS build
RUN apt-get update -q && DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
    autoconf automake build-essential ca-certificates git libcurl4-openssl-dev libexpat1-dev libjpeg-dev \
    libminiupnpc-dev libnatpmp-dev libopus-dev libpcre2-dev libspeex-dev libspeexdsp-dev libsqlite3-dev libsrtp2-dev \
    libssl-dev libtiff-dev libtool libtool-bin pkg-config python3 uuid-dev yasm zlib1g-dev
COPY fetch.sh /
WORKDIR /src
# jobs of make; empty: a CPU each
ARG JOBS=
RUN set -eu; /fetch.sh sofia-sip https://github.com/freeswitch/sofia-sip v1.13.20 32d723dd1877f00ac8fa119b2544a97c460593e2; \
    cd sofia-sip; ./bootstrap.sh; ./configure --quiet --prefix=/usr/local --disable-static --with-glib=no --disable-stun; \
    make -s -j"${JOBS:-$(nproc)}"; make -s install
RUN set -eu; /fetch.sh spandsp https://github.com/freeswitch/spandsp v3.1.2 8a1ca58291c9d8bd2f5adf1f86f1e2d56f7b3b0d; \
    cd spandsp; ./bootstrap.sh; ./configure --quiet --prefix=/usr/local --disable-static; \
    make -s -j"${JOBS:-$(nproc)}"; make -s install
COPY modules.conf /modules.conf
RUN set -eu; ldconfig; /fetch.sh freeswitch https://github.com/signalwire/freeswitch v1.11.5 4bd5e8085484b876ef69813d75bc73bbebf660cb; \
    cd freeswitch; ./bootstrap.sh -j >/dev/null; cp /modules.conf modules.conf; \
    ./configure --quiet --prefix=/usr/local --enable-fhs --disable-core-libedit-support --disable-libvpx --disable-libyuv \
        --disable-core-odbc-support --disable-core-pgsql-support; \
    make -s -j"${JOBS:-$(nproc)}"; make -s install; ldconfig

# mod_jingle, libstrophe with the patch it needs, and its unit tests; then the
# gateway whole between a server and an operator that the module's own
# tests/component.py plays, as the user the image runs as
FROM build AS module
# another place to take it from, for work on it: --build-arg MOD_JINGLE=<repository>
ARG MOD_JINGLE=https://dev.another.im/another-im/mod_jingle
RUN /fetch.sh mod_jingle "$MOD_JINGLE" v0.1 0664394d9e81b962e8d4e6e1c7a7a63ce8f68ef9
RUN set -eu; /fetch.sh libstrophe https://github.com/strophe/libstrophe 0.14.0 7c2e78937d1f8614339bfa88bdcc21bb406deadd; \
    cd libstrophe; patch -p1 < ../mod_jingle/patches/libstrophe-component.patch; ./bootstrap.sh; \
    CFLAGS="-O2 -g -Wno-incompatible-pointer-types" ./configure --quiet --prefix=/usr/local --disable-static --without-libxml2; \
    make -s -j"${JOBS:-$(nproc)}"; make -s install; ldconfig
RUN cd mod_jingle && make test && make && make install
COPY conf/freeswitch.xml start.sh /usr/share/sip/

FROM module AS test
COPY tests /tests
# (it plays the name server too)
RUN install -d -o 65534 -g 65534 -m 0700 /run/freeswitch && chmod 0666 /etc/resolv.conf && \
    setpriv --reuid 65534 --regid 65534 --clear-groups --inh-caps +net_bind_service --ambient-caps +net_bind_service python3 -B -u /tests/start.py && touch /tested

FROM docker.io/library/debian@sha256:7792b1f7702a86946cd518db72b6a407302c3e9bc1635634368b878189e8221c
RUN apt-get update -q && DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
    ca-certificates openssl libcurl4t64 libexpat1 libjpeg62-turbo libminiupnpc18 libnatpmp1t64 libopus0 libpcre2-8-0 libspeex1 \
    libspeexdsp1 libsqlite3-0 libsrtp2-1 libtiff6 libuuid1 tini zlib1g && rm -rf /var/lib/apt/lists/*
COPY --from=test /tested /usr/share/sip/tested
COPY --from=module /usr/local/bin/freeswitch /usr/local/bin/
COPY --from=module /usr/local/lib /usr/local/lib
COPY --from=module /usr/share/sip /usr/share/sip
# the notices of what was built here (Debian's own are in /usr/share/doc)
COPY --from=build /src/freeswitch/LICENSE /usr/share/doc/freeswitch/copyright
COPY --from=build /src/sofia-sip/COPYING /usr/share/doc/sofia-sip/copyright
COPY --from=build /src/spandsp/COPYING /usr/share/doc/spandsp/copyright
COPY --from=module /src/libstrophe/MIT-LICENSE.txt /usr/share/doc/libstrophe/copyright
COPY --from=module /src/mod_jingle/LICENSE /src/mod_jingle/LICENSE-countries /src/mod_jingle/README.md /usr/share/doc/mod_jingle/
COPY --from=module /sources /usr/share/doc/SOURCES
RUN echo "how this image is made: https://dev.another.im/another-im/anotherim-server, components/sip" >> /usr/share/doc/SOURCES
LABEL org.opencontainers.image.source=https://dev.another.im/another-im/anotherim-server
RUN rm -rf /usr/local/lib/*.la /usr/local/lib/freeswitch/mod/*.la /usr/local/lib/pkgconfig && ldconfig && \
    install -d -o 65534 -g 65534 -m 0700 /run/freeswitch && ! ldd /usr/local/lib/freeswitch/mod/*.so /usr/local/bin/freeswitch | grep 'not found' && freeswitch -version
USER 65534:65534
# until the component is connected; its stream is the one open connection to the server's port
HEALTHCHECK --interval=30s --start-period=20s CMD ["/usr/share/sip/start.sh", "check"]
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/share/sip/start.sh"]
