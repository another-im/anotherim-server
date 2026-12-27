# The mail side's part of make dns, read by scripts/dns.sh: the domain's mail. The
# MX (this host, whose A/AAAA are above), SPF, the DKIM key make env made
# (its record as dkim-keygen printed it, a whole line or the TXT value
# alone), DMARC, the names mail programs look up, and the PTR to ask the
# hosting provider for. And of make check: that the PTR, and the certificate
# of the mail ports, are the domain's.
dg_name() { saved compose.env MAIL_NAME || { [ "$(saved compose.env CLUSTER_ENABLED || :)" = 1 ] && echo "mail.$DOMAIN"; } || echo "$DOMAIN"; }
deltagram_zone() {
    dg_host=$(dg_name)
    echo "; mail (WITH_DELTAGRAM=yes): the mail server $dg_host on this host. With this MX all mail of $DOMAIN comes here."
    [ "$dg_host" = "$DOMAIN" ] || {     # (IPv4 alone, as the mail ports are)
        printf '%-30s IN A     %s\n' "${dg_host%.$DOMAIN}" "$IP"
        printf '%-30s IN TXT   "%s"\n' "${dg_host%.$DOMAIN}" 'v=spf1 a -all'; }
    printf '%-30s IN MX    10 %s\n' @ "$dg_host."
    printf '%-30s IN SRV   0 1 993 %s.\n' _imaps._tcp "$dg_host"
    printf '%-30s IN SRV   0 1 995 %s.\n' _pop3s._tcp "$dg_host"
    printf '%-30s IN SRV   0 1 465 %s.\n' _submissions._tcp "$dg_host"
    echo "; (a name has one SPF record: if $DOMAIN has one already, add mx to it)"
    printf '%-30s IN TXT   "%s"\n' @ 'v=spf1 mx -all'
    dg_smart=$(saved mailhost/env MAIL_SMARTHOST || :)
    [ -z "$dg_smart" ] || echo "; mail leaves by $dg_smart: put what its provider names for SPF before -all, mostly include:<a name>"
    if [ -s "$state/deltagram/dkim.txt" ]; then
        if grep -q '^deltagram\._domainkey' "$state/deltagram/dkim.txt"; then cat "$state/deltagram/dkim.txt"
        else v=$(sed -n '$p' "$state/deltagram/dkim.txt")
            case $v in \"*) ;; *) v=$(printf %s "$v" | fold -w 250 | sed 's/.*/"&"/' | tr '\n' ' ') ;; esac
            printf '%-30s IN TXT   %s\n' deltagram._domainkey "$v"; fi
    else echo "; deltagram._domainkey IN TXT: no DKIM key yet, make env DOMAIN=$DOMAIN ... WITH_DELTAGRAM=yes first"; fi
    # (quarantine and not reject: a mailing list breaks the signatures of what goes through it)
    printf '%-30s IN TXT   "%s"\n' _dmarc 'v=DMARC1; p=quarantine'
    if [ "$(saved compose.env WEBMAIL_ENABLED || :)" = 1 ]; then
        echo "; web mail (WEBMAIL_ENABLED=yes): https://webmail.$DOMAIN/, your TLS proxy to 127.0.0.1:$(saved compose.env WEBMAIL_PORT)"
        a webmail
    fi
    echo "; PTR: ask the hosting provider to point $IP${IP6:+ and $IP6} back at $dg_host. (reverse DNS; most mail servers refuse mail without it)"
}

dg_inner() { case $1 in 127.*|10.*|192.168.*|169.254.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*|100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*) ;; *) return 1 ;; esac; }
dg_sees() {     # dg_sees ADDRESS: what its port 25 says to a mail for a stranger's domain, which it refuses
    if [ -n "${SMTP:-}" ]; then $SMTP "$1"; return; fi
    for _l in "EHLO check.invalid" "MAIL FROM:<>" "RCPT TO:<x@example.org>" QUIT; do sleep 1; printf '%s\r\n' "$_l"; done |
        timeout 20 openssl s_client -quiet -connect "$1:25" -starttls smtp 2>/dev/null || :
}
deltagram_check_dns() {
    dg_host=$(dg_name)
    # the address must point back at the domain
    for addr in $IP $IP6; do
        # the reverse name of an IPv4 address; an IPv6 one's is left to dig, drill and host
        case $addr in
            *:*) case $tool in dig|drill) got=$($tool -x "$addr" $([ $tool != dig ] || echo +short) 2>/dev/null | awk '!/^;/ && NF { print $NF }' | low | sed 's/\.$//') || got= ;;
                host) got=$(host -W 3 "$addr" 2>/dev/null | sed -n 's/.* domain name pointer //p' | low | sed 's/\.$//') || got= ;;
                *) got=unasked ;; esac ;;
            *) got=$(q PTR "$(echo "$addr" | awk -F. '{ print $4 "." $3 "." $2 "." $1 ".in-addr.arpa" }')") || got=unasked ;;
        esac
        case $got in
            unasked) say -- "PTR $addr" "the reverse name could not be asked ($how)" ;;
            "$dg_host") say ok "PTR $addr" "$got" ;;
            *) say WRONG "PTR $addr" "is: ${got:-nothing}; needed: $dg_host. (ask the hosting provider; most mail servers refuse mail without it)" ;;
        esac
    done
    # the mail ports' certificate: Delta Chat's relays deliver to no other than one a public CA signed
    pem=
    ! has_word 993 $up || pem=$(probe "$IP" 993 tls "$dg_host") || pem=
    if [ -z "$pem" ]; then say -- "$dg_host on 993" "the mail server's certificate cannot be seen"
    else
        mkdir -p "$state/cert.tmp"
        _c=0; printf '%s\n' "$pem" | covers "$dg_host" || _c=$?
        rmdir "$state/cert.tmp" 2>/dev/null || :
        case $_c in
            0) say ok "$dg_host on 993" "the mail server's certificate names it" ;;
            1) say WRONG "$dg_host on 993" "the mail server's certificate does not name it; needed: one that does" ;;
            3) say WRONG "$dg_host on 993" "the mail server's certificate is self-signed; needed: one from a public CA, or no Delta Chat relay delivers here" ;;
            *) said "$dg_host on 993" "" $_c ;;
        esac
    fi
    # whom the mail server sees when we connect: it says so as it refuses a mail for somebody elsewhere. An engine
    # that hides the clients (rootless Podman) shows it an address of its own network for the whole world
    if has_word 25 $up; then
        _y=$(dg_sees "$IP" | sed -n 's/.*you are \[\([^]]*\)\].*/\1/p' | sed -n 1p)
        if [ -z "$_y" ]; then say -- "$dg_host on 25" "whether the mail server sees who connects cannot be told: it did not say"
        elif ! dg_inner "$_y"; then say ok "$dg_host on 25" "the mail server sees who connects (you: $_y)"
        elif dg_inner "$IP"; then say -- "$dg_host on 25" "whether the mail server sees who connects can be told at a public address alone"
        else say WRONG "$dg_host on 25" "the mail server does not see who connects (you are $_y to it), so SPF and the block lists do nothing, and one stranger who guesses passwords can keep new mail programs out for everybody; needed: Docker, or Podman as root. (Run from this host itself it may look so for nothing: ask from another one.)"
        fi
    fi
    # the names whose reader can get a certificate for the domain, or speaks for it
    i=$([ -z "${ENGINE:-}" ] || "$ENGINE" ps -q --filter "label=com.docker.compose.project=${COMPOSE_PROJECT_NAME:-$(saved compose.env COMPOSE_PROJECT_NAME)}" --filter "label=com.docker.compose.service=$SERVER" 2>/dev/null | sed -n 1p) || i=
    if [ -z "$i" ]; then say -- "admin@, webmaster@ and the like" "whether these accounts exist cannot be asked: no running server here"
    else
        there=
        for n in admin administrator webmaster hostmaster postmaster abuse; do
            case $SERVER in
                ejabberd) "$ENGINE" exec "$i" ejabberdctl check_account "$n" "$DOMAIN" >/dev/null 2>&1 ;;
                prosody) "$ENGINE" exec "$i" prosodyctl shell user list "$DOMAIN" 2>/dev/null | grep -qx "$n\(@$DOMAIN\)\{0,1\}" ;;
                openfire) "$ENGINE" exec "$i" openfirectl users 2>/dev/null | grep -qx "$n" ;;
                *) false ;;
            esac && there="$there $n" || :
        done
        if [ -z "$there" ]; then say ok "admin@, webmaster@ and the like" "no account has such a name"
        else say -- "accounts:$there" "whoever reads their mail can get a certificate for $DOMAIN: make sure they are yours"; fi
    fi
    # can mail leave? The mail server is asked: how its smarthost stands, and what waits. Whether port 25 is open
    # outwards only somebody's port 25 can tell, so it is tried where MAIL_CHECK_TO names one, and nobody else is asked
    i=$([ -z "${ENGINE:-}" ] || "$ENGINE" ps -q --filter "label=com.docker.compose.project=${COMPOSE_PROJECT_NAME:-$(saved compose.env COMPOSE_PROJECT_NAME)}" --filter "label=com.docker.compose.service=mailhost" 2>/dev/null | sed -n 1p) || i=
    _o=$(if [ -n "${OUTWARD:-}" ]; then $OUTWARD "${MAIL_CHECK_TO:-}"; elif [ -n "$i" ]; then "$ENGINE" exec "$i" outward ${MAIL_CHECK_TO:+"$MAIL_CHECK_TO"} 2>/dev/null; fi) || :
    if [ -z "$_o" ]; then say -- "mail out" "whether mail can leave cannot be asked: no running mail server here"
    else
        while read -r _a _b; do [ -z "$_a" ] || say "$_a" "mail out" "$_b"; done <<EOF
$_o
EOF
    fi
    dg_smart=$(saved mailhost/env MAIL_SMARTHOST || :)
    if [ -n "$dg_smart" ] && _s=$(ask TXT "$DOMAIN" | txt | grep '^v=spf1'); then
        case " $_s " in *' include:'*|*' ip4:'*|*' ip6:'*|*' a:'*|*' redirect='*) ;;
            *) say WRONG "SPF for $dg_smart" "is: $_s; needed: also that server's own addresses, as its provider says, mostly an include:" ;; esac
    fi
}
