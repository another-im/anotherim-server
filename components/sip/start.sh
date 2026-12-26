#!/bin/sh
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# start.sh: FreeSWITCH's one configuration file made of the settings, then
# FreeSWITCH in the foreground. The settings (make env writes them into
# state/<domain>/sip/env; docs/sip.md):
#
#   SIP_DOMAIN XMPP_DOMAIN COMPONENT_SECRET XMPP_SERVER XMPP_PORT   the component
#   SIP_TRUNK=host[:port] SIP_TRANSPORT=tls|tcp|udp                 the operator or PBX
#   SIP_USER SIP_PASSWORD   the account there; no password: no registration
#   SIP_FROM="cidr ..."     more addresses its calls may come from
#   SIP_IP                  the address the sound is announced at
#   SIP_RTP_PORTS=min-max   the sound's UDP ports
#   SIP_SRTP=1              sound to the operator encrypted, or no call
#   SIP_CALLER=pai|from     where the caller's number stands: P-Asserted-Identity or From
#   SIP_DIAL=+|00|          what stands before a number's country code at the operator
#   SIP_FOLLOW=1            the operator's sound taken from wherever it comes: for a
#                           rootless engine, and a PBX behind a NAT (docs/sip.md)
#   SIP_RING                seconds an incoming call rings
#   SIP_NEAR=1              the operator is a PBX on this host or in a container beside us: its name may lead there
#   SIP_DEBUG=1             the core's log too: it has whole numbers and addresses
#
# Nothing outside the network is needed: no STUN, and an operator's name that
# does not resolve is said and asked again by FreeSWITCH itself.
set -eu
# mod_jingle's: there while the server has taken the component, and once an address of the operator is known
connected=/run/freeswitch/connected operator=/run/freeswitch/operator
if [ "${1:-}" = check ]; then   # is the component connected: it says so, and has a connection to the server's port, as the kernel writes it
    [ -e $operator ] || [ -z "${SIP_TRUNK:-}" ] || [ -n "${SIP_FROM:-}" ] || {
        echo "the operator's name ${SIP_TRUNK%:*} has no address we can take calls from: they are refused (docs/sip.md)"; exit 1; }
    [ -e $connected ] || { echo "not connected to $XMPP_SERVER"; exit 1; }
    exec awk -v p="$(printf %04X "$XMPP_PORT")" '$4 == "01" && $3 ~ ":" p "$" {n = 1} END {exit !n}' /proc/net/tcp /proc/net/tcp6
fi
say() { echo "sip: $*" >&2; }
die() { say "$*"; exit 2; }
: "${SIP_DOMAIN:?}" "${XMPP_DOMAIN:?}" "${COMPONENT_SECRET:?}" "${XMPP_SERVER:?}" "${XMPP_PORT:?}" "${SIP_IP:?}"
SIP_TRUNK=${SIP_TRUNK:-} SIP_USER=${SIP_USER:-} SIP_PASSWORD=${SIP_PASSWORD:-} SIP_TRANSPORT=${SIP_TRANSPORT:-tls}
SIP_DIAL=${SIP_DIAL-+} SIP_RTP_PORTS=${SIP_RTP_PORTS:-30400-30499} PEOPLE=${PEOPLE:-/etc/sip/people}
OWN_IP=${OWN_IP:-$(hostname -i | tr ' ' '\n' | grep -m1 -v ':' || true)}
[ -n "$OWN_IP" ] || die "the container has no IPv4 address"
RTP_MIN=${SIP_RTP_PORTS%-*} RTP_MAX=${SIP_RTP_PORTS#*-}
case $RTP_MIN$RTP_MAX in *[!0-9]*|'') die "SIP_RTP_PORTS is min-max, not '$SIP_RTP_PORTS'" ;; esac
case $SIP_TRANSPORT in tls) TLS=true ;; tcp|udp) TLS=false ;; *) die "SIP_TRANSPORT is tls, tcp or udp, not '$SIP_TRANSPORT'" ;; esac
case $SIP_DIAL in +|00|'') ;; *) die "SIP_DIAL is +, 00 or empty, not '$SIP_DIAL'" ;; esac

run=/run/freeswitch
umask 077
mkdir -p $run/db $run/tls $run/log
rm -f $connected $operator
# whom the operator's certificate may be signed by: the usual authorities, those of TLS_CA_BUNDLE, and the operator's own
cat /etc/ssl/certs/ca-certificates.crt /ca/ca.pem "$(dirname "$PEOPLE")/ca.pem" 2>/dev/null > $run/tls/cafile.pem || true
# (sofia reads that list only beside a certificate of its own: without
# agent.pem it makes tls.pem and trusts that one alone)
if [ $TLS = true ] && [ ! -s $run/tls/agent.pem ]; then
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 -subj "/CN=$SIP_DOMAIN" \
        -keyout $run/tls/key.pem -out $run/tls/cert.pem 2>/dev/null
    cat $run/tls/cert.pem $run/tls/key.pem > $run/tls/agent.pem
    rm $run/tls/key.pem $run/tls/cert.pem
fi

# the operator's name; mod_jingle looks up its addresses, whose calls are taken, now and every minute
host=${SIP_TRUNK%:*}; case $SIP_TRUNK in \[*) host=${SIP_TRUNK#\[} host=${host%%\]*} ;; esac
TRUNK_HOST=$host LOOKUP=${SIP_LOOKUP:-60} NEAR=${SIP_NEAR:-0} SIP_FROM=${SIP_FROM:-}
for a in $SIP_FROM; do case $a in *[!0-9a-fA-F.:/]*) die "SIP_FROM: '$a' is no address" ;; 0.*|::|::/*|*/0) die "SIP_FROM: '$a' would be everybody" ;; esac; done
[ -n "$SIP_TRUNK" ] || say "no operator yet (SIP_TRUNK): calls in and out are refused"
# a resolver that is not there yet must not hold us for half a minute at a time
export RES_OPTIONS="timeout:2 attempts:1"
# FreeSWITCH's own SIP library remembers for ten minutes that a name has no address. After a power cut the router's DNS
# may come up after us: so its start waits for the name, but two minutes at most (it may have SRV records alone)
known() { getent ahosts "$TRUNK_HOST" | grep -v "^0\.0\.0\.0 \|^:: " >/dev/null; }
if [ -n "$TRUNK_HOST" ] && ! known; then
    until=$(($(date +%s) + ${SIP_WAIT:=120}))
    say "the operator's name $TRUNK_HOST has no address yet: waiting for it, $SIP_WAIT s at most"
    until known || [ "$(date +%s)" -ge $until ]; do sleep 2; done
fi

REGISTER=false GW_USER=${SIP_USER:-anonymous} GW_PASSWORD=${SIP_PASSWORD:-none}
[ -z "$SIP_TRUNK" ] || [ -z "$SIP_USER" ] || [ -z "$SIP_PASSWORD" ] || REGISTER=true
[ "${SIP_CALLER:-pai}" = from ] && CALLER_IN_FROM=true || CALLER_IN_FROM=false
# (the suite every SRTP has, RFC 4568; left to itself FreeSWITCH offers eleven, one of them without authentication)
SRTP_OUT= SRTP_IN= suite=AES_CM_128_HMAC_SHA1_80
[ "${SIP_SRTP:-0}" != 1 ] || SRTP_OUT=",rtp_secure_media=mandatory,rtp_secure_media_suites=$suite" \
    SRTP_IN="<action application=\"set\" data=\"rtp_secure_media=mandatory\"/><action application=\"set\" data=\"rtp_secure_media_suites=$suite\"/>"
SIP_DEBUG=${SIP_DEBUG:-0} LOGLEVEL=notice; [ "$SIP_DEBUG" != 1 ] || LOGLEVEL=debug

# a value into the file: no $ or line break (FreeSWITCH would take ${...} in
# a password for a variable), the signs of XML written out
put() {   # put NAME VALUE [raw]
    v=$2
    if [ "${3:-}" != raw ]; then
        case $v in *'$'*|*'
'*) die "$1 has a \$ or a line break in it" ;; esac
        v=$(printf %s "$v" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g')
    fi
    NAME="@$1@" VALUE=$v awk 'BEGIN {n = ENVIRON["NAME"]; v = ENVIRON["VALUE"]}
        {out = ""; while (i = index($0, n)) {out = out substr($0, 1, i - 1) v; $0 = substr($0, i + length(n))} print out $0}' \
        $run/freeswitch.xml > $run/new.xml
    mv $run/new.xml $run/freeswitch.xml
}
cp /usr/share/sip/freeswitch.xml $run/freeswitch.xml
put SRTP_IN "$SRTP_IN" raw; put SRTP_OUT "$SRTP_OUT" raw
# our own SIP port, not published: one that nobody has, since a rootless engine sends from the same port of the
# host, and what the host has a use for already never gets out
SIP_PORT=${SIP_PORT:-15060} SIP_TLS_PORT=15061
RING=${SIP_RING:-45} FIXED=true
[ "${SIP_FOLLOW:-0}" != 1 ] || FIXED=false
[ -n "$SIP_TRUNK" ] || SIP_TRUNK=none.invalid
for n in SIP_DOMAIN XMPP_DOMAIN XMPP_SERVER XMPP_PORT COMPONENT_SECRET PEOPLE SIP_USER OWN_IP SIP_IP RTP_MIN RTP_MAX GW_USER GW_PASSWORD \
    SIP_TRUNK SIP_TRANSPORT REGISTER CALLER_IN_FROM SIP_PORT SIP_TLS_PORT TLS SIP_DIAL RING FIXED TRUNK_HOST SIP_FROM LOOKUP NEAR LOGLEVEL SIP_DEBUG; do
    eval "put $n \"\$$n\""
done
unset COMPONENT_SECRET SIP_PASSWORD GW_PASSWORD v VALUE
say "$SIP_DOMAIN: trunk $SIP_TRUNK by $SIP_TRANSPORT$([ $REGISTER = false ] || echo ", registering"), sound at $SIP_IP udp $SIP_RTP_PORTS"
exec freeswitch -nf -nc -np -nonat -conf $run -log $run/log -db $run/db -run $run -certs $run/tls -temp $run -storage $run -recordings $run "$@"
