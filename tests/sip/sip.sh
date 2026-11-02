#!/usr/bin/env bash
# make test-sip: mod_asip end to end at the signalling level. A real
# FreeSWITCH 1.11 (docker.io/safarov/freeswitch) registers over TLS with a
# real ejabberd 26.09 running mod_asip, and romeo's two scripted XMPP devices
# call phone numbers through it and are called from FreeSWITCH, both ways,
# every outcome; checked on the devices, on FreeSWITCH's event socket and in
# both servers' logs (every SIP message mod_asip took and sent, at debug;
# FreeSWITCH's sip-trace).
#
#   - ejabberd: libtacky's rig (LIBTACKY, tests/servers/with_ejabberd.sh: the
#     stock ghcr.io/processone/ejabberd:26.09 on the host's network, the
#     domain example.local, its users, its CA), made the gateway by
#     rig-asip.sh: the six beams of this tree (beams.sh: compiled with the
#     release's erl), an ejabberd_sip TLS listener and mod_asip, mod_sip not
#     loaded;
#   - FreeSWITCH: freeswitch.xml, its gateway registering as pbx@ over TLS
#     to that listener, ejabberd's certificate checked against the rig's CA;
#   - the devices and the checks: lane.tcl (device.tcl, esl.tcl), run by
#     libtacky's dist/tackyd in its build image (tests/servers/in_image.sh),
#     the devices speaking XEP-0353 and Jingle by hand with libtacky's
#     jinglesdp, as tackysip's FreeSWITCH lane did.
#
# Ports: the rig's XMPP_PORT 6222, XMPP_HTTP_PORT 6780, XMPP_COMPONENT_PORT
# 6247 (and what with_ejabberd.sh derives from them), the SIP listener
# XMPP_SIP_PORT (XMPP_PORT + 39 = 6261); FreeSWITCH's own 5960/5961, 8121
# and RTP 23000-23100, so one FreeSWITCH lane runs at a time on this
# machine: the lock /tmp/tackysip-fs.lock (a directory; tackysip's lanes
# take the same one) is waited for, up to 20 minutes.
#
# SIP_KEEP=1 keeps the logs (the directory is printed). Exit status 0 when
# every check holds.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
here="$root/tests/sip"
LIBTACKY="${LIBTACKY:-$(cd "$root/.." && pwd)/libtacky}"
ENGINE="${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}"
IMAGE="${FS_IMAGE:-docker.io/safarov/freeswitch:latest}"
LOCK=/tmp/tackysip-fs.lock

if [ "${1-}" != --inner ]; then
    [ -x "$LIBTACKY/dist/tackyd" ] || { echo "sip.sh: no $LIBTACKY/dist/tackyd (LIBTACKY names libtacky's built checkout)" >&2; exit 1; }
    export XMPP_PORT="${XMPP_PORT:-6222}"
    export XMPP_HTTP_PORT="${XMPP_HTTP_PORT:-6780}"
    export XMPP_COMPONENT_PORT="${XMPP_COMPONENT_PORT:-6247}"
    export ASIP_PEER_PASSWORD="${ASIP_PEER_PASSWORD:-pbx-lane-secret}"
    # mod_asip's Contact: the domain and the listener's port, as by default,
    # with maddr, since sofia resolves a Contact's name by DNS only (not
    # /etc/hosts) and the rig has none: what freeswitch.xml's gateway does
    # for its proxy. A deployment whose domain resolves needs no contact.
    export ASIP_EXTRA_OPTS="${ASIP_EXTRA_OPTS-contact: \"sip:example.local:$((XMPP_PORT + 39));transport=tls;maddr=127.0.0.1\"}"
    SIP_CONF=$(mktemp -d "${TMPDIR:-/tmp}/asip-lane.XXXXXX")
    SIP_FS="asip-lane-fs-$$"
    export SIP_CONF SIP_FS ENGINE
    waited=0
    until mkdir "$LOCK" 2>/dev/null; do
        if [ "$waited" -ge 1200 ]; then echo "sip.sh: $LOCK held for 20 minutes; giving up" >&2; exit 1; fi
        [ "$waited" = 0 ] && echo ">>> waiting for the FreeSWITCH lock $LOCK"
        sleep 30; waited=$((waited + 30))
    done
    cleanup() {
        "$ENGINE" rm -f "$SIP_FS" >/dev/null 2>&1 || true
        rmdir "$LOCK" 2>/dev/null || true
        if [ -n "${SIP_KEEP-}" ]; then echo ">>> logs kept in $SIP_CONF"; else rm -rf "$SIP_CONF"; fi
    }
    trap cleanup EXIT
    "$here/beams.sh" "$SIP_CONF/beams"
    export ASIP_BEAMS="$SIP_CONF/beams"
    cd "$LIBTACKY"
    status=0
    tests/servers/with_ejabberd.sh "$here/rig-asip.sh" "$here/sip.sh" --inner || status=$?
    exit "$status"
fi

# --- inner: under the rig, mod_asip up (rig-asip.sh's exports) ---
conf="$SIP_CONF"
mkdir -p "$conf/tls"
sed -e "s/@DOMAIN@/$SIP_DOMAIN/g" -e "s/@SIP_PORT@/$XMPP_SIP_PORT/g" -e "s/@PBX_PASSWORD@/$ASIP_PEER_PASSWORD/g" \
    "$here/freeswitch.xml" > "$conf/freeswitch.xml"
# FreeSWITCH's own profile certificate (it listens with it, nothing dials
# it) and, as its CA file, the rig's CA, which signed ejabberd's.
(cd "$LIBTACKY" && LIBTACKY_RUN_ARGS="-v $conf:$conf" docker/run.sh sh -c "
    set -e; cd '$conf/tls'
    openssl req -x509 -nodes -days 2 -newkey rsa:2048 -subj '/CN=asip lane CA' \
        -addext basicConstraints=critical,CA:TRUE -keyout ca.key -out ca.pem
    openssl req -nodes -newkey rsa:2048 -subj /CN=127.0.0.1 -addext subjectAltName=IP:127.0.0.1 \
        -addext basicConstraints=critical,CA:FALSE -keyout agent.key -out agent.csr
    openssl x509 -req -days 2 -copy_extensions copy -in agent.csr -CA ca.pem -CAkey ca.key \
        -CAcreateserial -out agent.crt
    cat agent.key agent.crt > agent.pem
    rm -f ca.key ca.srl ca.pem agent.csr agent.key agent.crt
    chmod 644 agent.pem" >/dev/null 2>&1) \
    || { echo "sip.sh: the lane's certificate could not be made"; exit 1; }
cp "$SIP_CAFILE" "$conf/tls/cafile.pem"
chmod 644 "$conf/tls/cafile.pem"
chmod 777 "$conf"
# ejabberd's log (mod_asip at debug: the SIP wire) into the directory the
# lane reads, from before FreeSWITCH's first REGISTER.
"$ENGINE" logs -f "$EJABBERD_CONTAINER" > "$conf/ejabberd.log" 2>&1 &
logpid=$!
"$ENGINE" run -d --name "$SIP_FS" --network host ${SIP_FS_ARGS-} -v "$conf:/etc/freeswitch" "$IMAGE" >/dev/null
reged=0
for _ in $(seq 1 60); do
    if "$ENGINE" exec "$SIP_FS" fs_cli -P 8121 -x "sofia status gateway ejabberd" 2>/dev/null | grep -q REGED; then
        reged=1; break
    fi
    sleep 1
done
echo ">>> FreeSWITCH $("$ENGINE" exec "$SIP_FS" fs_cli -P 8121 -x version | head -1)"
[ "$reged" = 1 ] || echo ">>> FreeSWITCH's gateway did not register in 60 s (lane.tcl says so)"
# what ejabberd says of the release's mod_sip, for the lane's checks:
# restart_module of a module not loaded is refused
"$ENGINE" exec "$EJABBERD_CONTAINER" ejabberdctl restart_module "$SIP_DOMAIN" mod_sip > "$conf/mod_sip.txt" 2>&1 || true
set +e
cd "$LIBTACKY"
LIBTACKY_RUN_ARGS="${LIBTACKY_RUN_ARGS:+$LIBTACKY_RUN_ARGS }-v $root:$root:ro -v $conf:$conf -e SIP_CONF=$conf -e SIP_CAFILE=$SIP_CAFILE -e XMPP_SIP_PORT=$XMPP_SIP_PORT -e SIP_DOMAIN=$SIP_DOMAIN -e ASIP_PEER_PASSWORD=$ASIP_PEER_PASSWORD -e SIP_ONLY=${SIP_ONLY-} -v $(dirname "$SIP_CAFILE"):$(dirname "$SIP_CAFILE"):ro" \
    tests/servers/in_image.sh dist/tackyd "$here/lane.tcl"
status=$?
set -e
kill "$logpid" 2>/dev/null || true
if [ "$status" -ne 0 ]; then
    echo ">>> FreeSWITCH's log (the last 60 lines):"
    tail -60 "$conf/freeswitch.log" 2>/dev/null || true
fi
exit "$status"
