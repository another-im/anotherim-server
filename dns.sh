#!/bin/sh
# make dns and make check (docs/certificates-dns-ports.md).
#
#   dns.sh zone    state/<domain>/dns.zone: the records the domain needs, to
#                  paste into the domain's zone, and printed
#   dns.sh certnames [all]   the names the certificate is for
#   dns.sh check   those records against what resolves, the ports and the
#                  certificate (check.sh)
#
# The Makefile runs it with DOMAIN, IP, IP6, NODES, UPLOAD_URL, SERVER,
# PUBLIC_PUSH and the parts' switches as given. The zone: the host and the
# MUC service, the SRV records clients, servers and calls look up; with
# PUBLIC_PUSH=1 push.<domain>'s; each name of a part that is on (name= in
# components/<part>/component: MUX=1 gives mux.<domain>, which other
# servers look up, and sfu.<domain>); the uploads' host; and what a part's
# own dns.sh adds (components/deltagram/dns.sh: the domain's mail). With
# MORE_DOMAINS a zone for each of the other domains follows, in
# state/<domain>/dns.<other>.zone: its host, its rooms and the SRV records;
# the uploads, push and the parts stay the first domain's. A part
# is on when its switch is given as 1, else when the deployment has it
# (compose.env); a part with zone=given in its description (DELTAGRAM) adds
# its records to make dns only when its switch is given.
set -eu
: "${DOMAIN:?}"
here=$(cd "$(dirname "$0")" && pwd)
state=$here/state/$DOMAIN
. "$here/frame.sh"
SERVER=${SERVER:-$(saved compose.env SERVER || echo ejabberd)}
[ -f "$here/$SERVER/server" ] || die "no server '$SERVER'"
IP6=${IP6:-} NODES=${NODES:-}
rooms=$(saved compose.env ROOMS || echo muc)
more=$(saved compose.env MORE_DOMAINS || :)
rooms_domains=$(saved compose.env ROOMS_DOMAINS || :)
for c in $(components); do [ ! -f "$here/components/$c/dns.sh" ] || . "$here/components/$c/dns.sh"; done

# parts ALL: every part's switch 1 or empty. As given, else as the
# deployment has it; for a part with zone=given, as given alone, unless ALL
# is 1 (make check goes by the deployment).
parts() {
    for c in $(components); do
        sw=$(cget "$c" switch)
        eval "v=\${$sw:-}"
        case $v in
            1) ;;
            '') if [ "$1" != 1 ] && [ "$(cget "$c" zone || :)" = given ]; then v=; elif was_on "$c"; then v=1; fi ;;
            *) v= ;;
        esac
        eval "$sw=\$v"
    done
    public=${PUBLIC_PUSH:-$(saved compose.env PUBLIC_PUSH || :)}
}

a() {       # a LABEL: its A record, and AAAA with IP6
    printf '%-30s IN A     %s\n' "$1" "$IP"
    [ -z "$IP6" ] || printf '%-30s IN AAAA  %s\n' "$1" "$IP6"
}

zone() {
    echo "; make dns DOMAIN=$DOMAIN IP=$IP${IP6:+ IP6=$IP6}"
    echo "\$ORIGIN $DOMAIN."
    echo '$TTL 3600'
    # (a domain without a rooms' service, ROOMS_DOMAINS, has no conference name)
    for h in @ $([ -n "${noconf:-}" ] || echo conference); do
        for addr in ${NODES:-$IP}; do printf '%-30s IN A     %s\n' $h "$addr"; done
        [ -z "$IP6" ] || printf '%-30s IN AAAA  %s\n' $h "$IP6"
    done
    targets="$DOMAIN."
    if [ -n "$NODES" ]; then
        echo '; a cluster: each node by name, one SRV target each (equal priority and weight)'
        i=0 targets=
        for addr in $NODES; do
            i=$((i + 1))
            printf '%-30s IN A     %s\n' node$i "$addr"; targets="$targets node$i.$DOMAIN."
        done
    fi
    for t in $targets; do
        printf "%-30s IN SRV   0 5 %s $t\n" \
            _xmpp-client._tcp 5222 _xmpps-client._tcp 5223 \
            _xmpp-server._tcp 5269 $([ -n "${noconf:-}" ] || echo _xmpp-server._tcp.conference 5269) \
            _stun._udp 3478 _stun._tcp 3478 _turn._udp 3478 _turn._tcp 3478
    done
    if [ "$public" = 1 ]; then
        echo "; push.$DOMAIN: the App Server of other servers' accounts (PUBLIC_PUSH=1), reached on 5269;"
        echo "; its A record is for the certificate's HTTP-01 with CERTS=acme"
        a push
        printf '%-30s IN SRV   0 5 5269 %s.\n' _xmpp-server._tcp.push "$DOMAIN"
    else
        echo "; push.$DOMAIN needs no record while only this server's accounts push there (PUBLIC_PUSH=1 adds them)"
    fi
    for c in $(components); do
        is_on "$c" || continue
        part_names "$c" | while read -r label kind note; do
            echo "; $label.$DOMAIN: $note"
            [ "$kind" != federated ] || echo "; its A record is for the certificate's HTTP-01 with CERTS=acme"
            a "$label"
            [ "$kind" != federated ] || printf '%-30s IN SRV   0 5 5269 %s.\n' "_xmpp-server._tcp.$label" "$DOMAIN"
        done
    done
    echo "; proxy.$DOMAIN, the bytestreams proxy, needs no record: clients reach $IP:7777 by address;"
    echo "; to have the name resolve too: proxy IN A $IP${IP6:+ and proxy IN AAAA $IP6}"
    if [ -n "${UPLOAD_URL:-}" ]; then
        echo "; uploads: $UPLOAD_URL, your TLS proxy to 127.0.0.1:UPLOAD_PORT, 5445 by default (docs/uploads.md)"
    else
        echo "; upload.$DOMAIN: the uploads (https://upload.$DOMAIN/$(sget upload_path || echo files)/), your TLS proxy to 127.0.0.1:UPLOAD_PORT, 5445 by default (docs/uploads.md)"
        a upload
    fi
    for c in $(components); do ! is_on "$c" || hook "${c}_zone"; done
}

# zone_more DOMAIN: the zone of another domain of the deployment
# (MORE_DOMAINS): the host and its rooms, the SRV records; the uploads, push
# and the parts are the first domain's, in the first domain's zone
zone_more() {
    (first=$DOMAIN public=
     # whether it has rooms is asked while DOMAIN is still the first
     noconf=; has_rooms "$1" || noconf=1
     DOMAIN=$1
     for c in $(components); do eval "$(cget "$c" switch)="; done
     UPLOAD_URL="https://upload.$first/, the first domain's, for this one too"
     zone | sed "s/^; push\.$1 needs no record.*/; push.$first, the first domain's, serves this domain's accounts too: no record here/")
}

case ${1:-} in
zone)
    : "${IP:?}"
    parts 0
    mkdir -p "$state"
    zone > "$state/dns.zone"
    cat "$state/dns.zone"
    for d in $more; do
        zone_more "$d" > "$state/dns.$d.zone"
        echo; cat "$state/dns.$d.zone"
    done ;;
certnames)  # the certificate's names: the deployment's, or with `all` every name a part could add
    if [ "${2:-}" = all ]; then
        public=1
        for c in $(components); do eval "$(cget "$c" switch)=1"; done
    else parts 1; fi
    cert_names ;;
check)
    parts 1
    . "$here/check.sh" ;;
*) die "zone or check" ;;
esac
