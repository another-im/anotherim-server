#!/bin/bash
# The image's entry point, under tini: `openfire` (the default) runs the
# server, `openfirectl ...` or anything else is run as given. Before
# Openfire starts, Setup.java waits for a certificate and for PostgreSQL and
# writes what Openfire is to read. While it runs, /certs is looked at every
# CERT_CHECK_EVERY seconds (60) and the keystore made anew when it changed;
# Openfire takes a new keystore by itself (certificate reload).
#
# HEAP is the Java heap's bound (512m; the process takes about half as much
# again beside it).
[ "${1:-openfire}" = openfire ] || exec "$@"
set -u
export HOME=/var/lib/openfire
of=/opt/openfire
java=/opt/java/openjdk/bin/java
setup() { "$java" -Xmx128m -XX:+UseSerialGC -XX:TieredStopAtLevel=1 -Dlog4j2.level=OFF -DopenfireHome=$of -cp "/opt/setup:$of/lib/*" Setup "$@"; }
signature() { cat /certs/*.pem 2>/dev/null | sha256sum; }

pid=
trap '[ -z "$pid" ] && exit 143; kill -TERM "$pid" 2>/dev/null' TERM INT
umask 077
# 0300: a file is opened by its name, and the directory never listed
mkdir -p uploads && chmod 0300 uploads
seen=$(signature)
setup & pid=$!
wait "$pid" || exit 1

"$java" -server "-Xmx${HEAP:-512m}" -XX:+ExitOnOutOfMemoryError \
    -DopenfireHome=$of -Dopenfire.lib.dir=$of/lib \
    -Dlog4j.configurationFile=$of/lib/log4j2.xml -Dlog4j2.formatMsgNoLookups=true \
    -Djava.security.properties=$of/resources/security/java.security \
    -Dcom.sun.security.enableCRLDP=true -Djdk.tls.ephemeralDHKeySize=matched \
    -Djsse.SSLEngine.acceptLargeFragments=true -Djava.net.preferIPv6Addresses=system \
    -jar $of/lib/startup.jar &
pid=$!
while kill -0 "$pid" 2>/dev/null; do
    sleep "${CERT_CHECK_EVERY:-60}" & nap=$!
    wait -n "$pid" "$nap"
    kill "$nap" 2>/dev/null
    now=$(signature)
    if [ "$now" != "$seen" ] && [ "$now" = "$(sleep 1; signature)" ] && setup certs; then
        seen=$now
        echo "entrypoint: the certificates changed: a new keystore" >&2
    fi
done
wait "$pid"
