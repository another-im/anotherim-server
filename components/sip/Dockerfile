# The SIP gateway's image (make sip-image): FreeSWITCH with mod_jingle, the
# endpoint by which it is the component sip.<domain>, and what of it is ours:
# start.sh, which makes the configuration of the settings.
#
# FreeSWITCH is an image of its own, https://dev.narayana.im/narayana/freeswitch,
# built from source there; /usr/share/doc/SOURCES in it says where each part is
# from. Its own configuration (/etc/freeswitch) is not read here.
#
#   target test    the module's tests of the gateway whole, with our start.sh
#                  and configuration; the image holds what that stage leaves, so it
#                  is not made without them
ARG FREESWITCH=dev.narayana.im/narayana/freeswitch:1.11.5-1
FROM ${FREESWITCH} AS gateway
COPY conf/freeswitch.xml start.sh /usr/share/sip/

# mod_jingle's tests, of the very commit that is in the image, as the user it runs
# as (they play the name server too)
FROM gateway AS test
USER root
RUN apt-get update -q && DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends git python3
RUN set -eu; sed -n 's/^mod_jingle [^:]*: \(.*\), commit \([0-9a-f]\{40\}\)$/\1 \2/p' /usr/share/doc/SOURCES > /module; read -r from commit < /module; \
    git clone -q "$from" /src/mod_jingle; git -C /src/mod_jingle -c advice.detachedHead=false checkout -q "$commit"
COPY tests /tests
RUN chmod 0666 /etc/resolv.conf && \
    setpriv --reuid 65534 --regid 65534 --clear-groups --inh-caps +net_bind_service --ambient-caps +net_bind_service python3 -B -u /tests/start.py && touch /tested

FROM gateway
COPY --from=test /tested /usr/share/sip/tested
LABEL org.opencontainers.image.source=https://dev.another.im/another-im/anotherim-server
USER 65534:65534
# until the component is connected; its stream is the one open connection to the server's port
HEALTHCHECK --interval=30s --start-period=20s CMD ["/usr/share/sip/start.sh", "check"]
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/share/sip/start.sh"]
