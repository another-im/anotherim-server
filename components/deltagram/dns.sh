# The Delta Chat gateway's part of make dns, read by dns.sh: the domain's
# mail. The MX (this host, whose A/AAAA are above), SPF, the DKIM key make
# env made (its record as dkim-keygen printed it, a whole line or the TXT
# value alone), DMARC, and the PTR to ask the hosting provider for.
deltagram_zone() {
    echo '; mail (DELTAGRAM=1): the Delta Chat gateway on port 25 of this host'
    printf '%-30s IN MX    10 %s\n' @ "$DOMAIN."
    printf '%-30s IN TXT   "%s"\n' @ 'v=spf1 a mx -all'
    if [ -s "$state/deltagram/dkim.txt" ]; then
        if grep -q '^deltagram\._domainkey' "$state/deltagram/dkim.txt"; then cat "$state/deltagram/dkim.txt"
        else v=$(cat "$state/deltagram/dkim.txt")
            case $v in \"*) ;; *) v=$(printf %s "$v" | fold -w 250 | sed 's/.*/"&"/' | tr '\n' ' ') ;; esac
            printf '%-30s IN TXT   %s\n' deltagram._domainkey "$v"; fi
    else echo "; deltagram._domainkey IN TXT: no DKIM key yet, make env DOMAIN=$DOMAIN ... DELTAGRAM=1 first"; fi
    printf '%-30s IN TXT   "%s"\n' _dmarc 'v=DMARC1; p=reject; adkim=s; aspf=s'
    echo "; PTR: ask the hosting provider to point $IP${IP6:+ and $IP6} back at $DOMAIN. (reverse DNS; receivers check it)"
}
