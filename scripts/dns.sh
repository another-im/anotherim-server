#!/bin/sh
# make dns and make check (docs/certificates-dns-ports.md).
#
#   scripts/dns.sh zone    state/<domain>/dns.zone: the records the domain needs, to
#                  paste into the domain's zone, and printed
#   scripts/dns.sh certnames [all]   the names the certificate is for
#   scripts/dns.sh check   those records against what resolves, the ports and the
#                  certificate (check.sh)
#
# The Makefile runs it with DOMAIN, IP, IP6, NODES, UPLOAD_URL, SERVER,
# WITH_PUSH, PUSH_SERVICE and the parts' switches as given. The zone: the host and the
# MUC service, the SRV records clients, servers and calls look up; each name of a part that is on (name= in
# components/<part>/component: WITH_MUX=yes gives sfu.<domain>); the uploads' host; and what a part's
# own dns.sh adds (components/deltagram/dns.sh: the domain's mail). With
# DOMAINS a zone for each of the other domains follows, in
# state/<domain>/dns.<other>.zone: its host, its rooms and the SRV records;
# the uploads, push and the parts stay the first domain's. A part
# is on when its switch is given as 1, else when the deployment has it
# (compose.env); a part with zone=given in its description (WITH_MAIL) adds
# its records to make dns only when its switch is given.
set -eu
: "${DOMAIN:?}"
here=$(cd "$(dirname "$0")/.." && pwd)
state=$here/state/$DOMAIN
. "$here/scripts/frame.sh"
_who=make
old_names
switches_given
SERVER=${SERVER:-$(saved compose.env SERVER || echo ejabberd)}
[ -f "$here/$SERVER/server" ] || die "no server '$SERVER'"
IP6=${IP6:-} NODES=$(echo ${NODES:-} | tr ',' ' ')
new_parts
rooms=$(rooms_kept)     # what serves them: as the switch of a part with rooms_as= is given, else as they are
for c in $(components); do
    cget "$c" rooms_as >/dev/null || continue
    eval "v=\${$(cget "$c" switch):-}"
    case $v in 1) rooms=$c ;; 0) [ "$rooms" != "$c" ] || rooms=muc ;; esac
done
more=$(others)
rooms_domains=$(saved compose.env ROOMS_DOMAINS || :)
for c in $(components); do [ ! -f "$here/components/$c/dns.sh" ] || . "$here/components/$c/dns.sh"; done

# parts ALL: every part's switch 1 or empty. As given, else as the
# deployment has it; for a part with zone=given, as given alone, unless ALL
# is 1 (make check goes by the deployment).
parts() {
    push_setting
    uploads_setting
    for c in $(components); do
        sw=$(cget "$c" switch)
        eval "v=\${$sw:-}"
        if cget "$c" rooms_as >/dev/null; then [ "$rooms" = "$c" ] && v=1 || v=0; fi
        case $v in
            1) ;;
            '') if [ "$1" != 1 ] && [ "$(cget "$c" zone || :)" = given ]; then v=; elif was_on "$c"; then v=1; fi ;;
            *) v= ;;
        esac
        eval "$sw=\$v"
    done
}

a() {       # a LABEL: its A record, and AAAA with IP6
    printf '%-30s IN A     %s\n' "$1" "$IP"
    [ -z "$IP6" ] || printf '%-30s IN AAAA  %s\n' "$1" "$IP6"
}

zone() {
    echo "; make dns DOMAIN=$DOMAIN IP=$IP${IP6:+ IP6=$IP6}"
    echo "\$ORIGIN $DOMAIN."
    echo '$TTL 3600'
    # (a domain without a rooms' service, ROOMS_DOMAINS, has none at the rooms' address)
    at=
    [ -n "${noconf:-}" ] || for h in $(rooms_main "$DOMAIN") $(rooms_further "$DOMAIN"); do
        case $h in *".$DOMAIN") at="$at ${h%".$DOMAIN"}" ;; *) at="$at $h."; echo "; $h is in another zone: its records go there" ;; esac
    done
    for h in @ $at; do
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
            _xmpp-server._tcp 5269 $(for l in $at; do echo "_xmpp-server._tcp.$l 5269"; done) \
            _stun._udp 3478 _stun._tcp 3478 _turn._udp 3478 _turn._tcp 3478
    done
    echo "; push.$DOMAIN needs no record: only this server's accounts push there"
    for c in $(components); do
        is_on "$c" || continue
        getall "$here/components/$c/component" name | while read -r label kind note; do
            echo "; $label.$DOMAIN: $note"
            [ "$kind" != federated ] || echo "; its A record is for the certificate's HTTP-01 with TLS_CERTS=acme"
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
# (DOMAINS): the host and its rooms, the SRV records; the uploads, push
# and the parts are the first domain's, in the first domain's zone
zone_more() {
    (first=$DOMAIN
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
        for c in $(components); do eval "$(cget "$c" switch)=1"; done
    else parts 1; fi
    cert_names ;;
check)
    parts 1
    . "$here/scripts/check.sh" ;;
*) die "zone or check" ;;
esac
