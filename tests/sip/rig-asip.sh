#!/usr/bin/env bash
# rig-asip.sh <command> [args...] -- run by tests/sip/sip.sh between
# libtacky's ejabberd rig (tests/servers/with_ejabberd.sh: the stock
# ghcr.io/processone/ejabberd:26.09 on the host's network, example.local,
# its users and CA) and the lane: makes that ejabberd the phone gateway.
# tackysip's tests/freeswitch/rig-sip.sh did the same for mod_sip; here:
#
#   - mod_asip's six beams (ASIP_BEAMS, a directory: tests/sip/beams.sh's)
#     copied into the container's release ebin;
#   - the rig's ejabberd.yml (found through the container's mounts, written
#     over in place: it is bind-mounted) given an ejabberd_sip TLS listener
#     on 127.0.0.1:XMPP_SIP_PORT (default XMPP_PORT + 39) with the rig's
#     certificate (example.local and 127.0.0.1, signed by the rig's CA,
#     SPOOF_SSL_CERT), and mod_asip (peer pbx, ASIP_PEER_PASSWORD, short
#     timers for the lane, the access rule its default, and the option
#     lines of ASIP_EXTRA_OPTS, separated by |) -- and no mod_sip;
#   - loglevel info, and mod_asip at debug (log_modules_fully): every SIP
#     message in and out is in the container's log, which the lane reads;
#   - the container restarted, so the release loads the beams fresh, and
#     waited for.
#
# The command then runs with XMPP_SIP_PORT, SIP_CAFILE (the rig's CA) and
# SIP_DOMAIN exported.
set -euo pipefail
ctr=$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)
c="${EJABBERD_CONTAINER:?run me under the with_ejabberd.sh of libtacky}"
beams="${ASIP_BEAMS:?ASIP_BEAMS names the directory of the mod_asip beams, made by tests/sip/beams.sh}"
conf=$("$ctr" inspect -f '{{range .Mounts}}{{if eq .Destination "/opt/ejabberd/conf/ejabberd.yml"}}{{.Source}}{{end}}{{end}}' "$c")
domain=example.local
port="${XMPP_SIP_PORT:-$((${XMPP_PORT:-5222} + 39))}"
password="${ASIP_PEER_PASSWORD:-pbx-lane-secret}"
if [ -z "$conf" ] || [ ! -w "$conf" ]; then
  echo "rig-asip: the rig's ejabberd.yml is not writable here" >&2
  exit 1
fi
if (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then
  echo "rig-asip: 127.0.0.1:$port is taken; set XMPP_SIP_PORT to a free port" >&2
  exit 1
fi
ebin=/opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin
n=0
for b in "$beams"/mod_asip*.beam; do
  "$ctr" cp "$b" "$c:$ebin/" && n=$((n + 1))
done
[ "$n" = 6 ] || { echo "rig-asip: $n of mod_asip's six beams in $beams" >&2; exit 1; }
new=$(awk -v port="$port" -v domain="$domain" -v password="$password" -v extra="${ASIP_EXTRA_OPTS-}" '
  /^loglevel:/ { print "loglevel: info"; print "log_modules_fully: [mod_asip]"; next }
  { print }
  /^listen:$/ {
    print "  -"
    print "    port: " port
    print "    ip: \"127.0.0.1\""
    print "    module: ejabberd_sip"
    print "    tls: true"
    print "    certfile: /opt/ejabberd/certs/" domain ".pem"
  }
  /^modules:$/ {
    print "  mod_asip:"
    print "    peer: pbx"
    print "    peer_password: \"" password "\""
    print "    host: \"sip.@HOST@\""
    print "    gather_ms: 500"
    print "    ring_timeout: 8"
    n = split(extra, kv, "|")
    for (i = 1; i <= n; i++) if (kv[i] != "") print "    " kv[i]
  }' "$conf")
# The file is bind-mounted: written over, not replaced.
printf '%s\n' "$new" > "$conf"
"$ctr" restart -t 20 "$c" >/dev/null
up=0
for _ in $(seq 1 60); do
  st=$(timeout 20 "$ctr" exec "$c" ejabberdctl status 2>/dev/null || true)
  if [[ $st == *"is running in that node"* ]] && (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null \
      && (exec 3<>"/dev/tcp/127.0.0.1/${XMPP_PORT:-5222}") 2>/dev/null; then
    up=1; break
  fi
  sleep 1
done
if [ "$up" != 1 ]; then
  echo "rig-asip: ejabberd with mod_asip not up (SIP listener 127.0.0.1:$port) after its restart" >&2
  "$ctr" logs "$c" 2>&1 | tail -40 >&2
  exit 1
fi
echo ">>> mod_asip in the rig: SIP over TLS on 127.0.0.1:$port, the PBX as pbx@$domain, numbers at sip.$domain"
export XMPP_SIP_PORT="$port" SIP_CAFILE="${SPOOF_SSL_CERT:?}" SIP_DOMAIN="$domain" ASIP_PEER_PASSWORD="$password"
exec "$@"
