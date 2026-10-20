#!/bin/sh
# The Telegram gateway's settings for one deployment (make env TACKYGRAM=1
# runs it):
#
#   tackygram/settings.sh state/<domain> <domain>
#
# writes into state/<domain>/tackygram/:
#
#   env    (0600, rewritten) TACKYGRAM_DOMAIN telegram.<domain>, the
#          component secret from secrets.env, and TG_API_ID and TG_API_HASH
#          (https://my.telegram.org): from the environment when given, else
#          kept from the file as it was. The same for two of the calls'
#          settings (tackygram's README, "Calls"), whose defaults are made
#          the first time: TACKYGRAM_CALL_PORTS, the UDP range compose
#          publishes one to one (50000-50099), and TACKYGRAM_CALL_STUN,
#          ejabberd's own STUN listener on the domain when
#          ejabberd/ejabberd.yml has one on udp, else none (given empty, it
#          is turned off). TACKYGRAM_CALL_IP, the address the users' devices
#          reach the gateway on, is the environment's, else $IP, the
#          server's public one, as TURN's is.
#   key    the gateway's master key, made the first time only, then handed
#          to the container's user (65534) at 0400 through a container of
#          $IMAGE, since the gateway refuses a key others can read. Back it
#          up (podman unshare cat, or root's cat with docker): without it
#          the sessions in the volume are lost.
set -eu
state=${1:?usage: tackygram/settings.sh state/<domain> <domain>}
domain=${2:?usage: tackygram/settings.sh state/<domain> <domain>}
dir=$state/tackygram
mkdir -p "$dir"
chmod 0700 "$dir"

old() {     # old NAME: its value in the env file as it was
    [ -f "$dir/env" ] && sed -n "s/^$1=//p" "$dir/env" || true
}
setting() { # setting NAME DEFAULT: the environment's (even empty), else the file's, else DEFAULT
    printenv "$1" || { [ -f "$dir/env" ] && grep -q "^$1=" "$dir/env" && old "$1"; } || printf '%s' "$2"
}
api_id=${TG_API_ID:-$(old TG_API_ID)}
api_hash=${TG_API_HASH:-$(old TG_API_HASH)}
# ejabberd's STUN on udp, from the listeners in its configuration.
stun_port=$(awk '/^listen:/ {l=1; next} l && /^[^ #]/ {l=0}
    l && /^  -/ {p=""; t="tcp"; m=""}
    l && /^    port:/ {p=$2} l && /^    transport:/ {t=$2} l && /^    module:/ {m=$2}
    l && p != "" && t == "udp" && m == "ejabberd_stun" {print p; exit}' "$(dirname "$0")/../ejabberd/ejabberd.yml")
call_ports=$(setting TACKYGRAM_CALL_PORTS 50000-50099)
call_ip=${TACKYGRAM_CALL_IP:-${IP:-}}
call_stun=$(setting TACKYGRAM_CALL_STUN "${stun_port:+stun:$domain:$stun_port}")
case $call_ports in
    [0-9]*-[0-9]*) ;;
    *) echo "tackygram/settings.sh: TACKYGRAM_CALL_PORTS is a range, min-max, not '$call_ports'" >&2; exit 1 ;;
esac
secret=$(sed -n 's/^EJABBERD_MACRO_COMPONENT_SECRET=//p' "$state/secrets.env")
(
    umask 077
    printf '%s\n' '# tackygram/settings.sh: the gateway (rewritten by every make env TACKYGRAM=1)' \
        "TACKYGRAM_DOMAIN=telegram.$domain" "COMPONENT_SECRET=$secret" \
        "TG_API_ID=$api_id" "TG_API_HASH=$api_hash" \
        "TACKYGRAM_CALL_PORTS=$call_ports" "TACKYGRAM_CALL_IP=$call_ip" \
        "TACKYGRAM_CALL_STUN=$call_stun" > "$dir/env.tmp"
)
mv "$dir/env.tmp" "$dir/env"

if [ ! -e "$dir/key" ]; then
    (umask 077; openssl rand -hex 32 > "$dir/key")
    "${ENGINE:?}" run --rm --user 0 --entrypoint sh -v "$dir:/k:Z" "${IMAGE:?}" \
        -c 'chown 65534:65534 /k/key && chmod 0400 /k/key'
fi

echo "tackygram/settings.sh: $dir: telegram.$domain, calls on udp $call_ports at ${call_ip:-no public address}$([ -n "$api_id" ] && [ -n "$api_hash" ] || echo "; no Telegram API credentials yet: make env ... TACKYGRAM=1 TG_API_ID= TG_API_HASH=")" >&2
