# make check, read by dns.sh (its variables and functions, the parts'
# switches as the deployment has them): what the deployment needs of DNS,
# of its ports and of its certificate, against what is there.
#
#   make check DOMAIN=example.org [IP=... IP6=... NODES="..."] [UPLOAD_URL=...]
#
# IP, IP6 and NODES are as for make dns; not given, IP and IP6 are those of
# the last make dns (the first line of state/<domain>/dns.zone). What is
# needed is the zone make dns writes for the deployment as it is in
# state/<domain>/ (with the mail records when the mail side is on,
# whether WITH_DELTAGRAM=yes is given here or not), and then:
#
#   records   every A, AAAA, SRV, MX and TXT record of that zone; that there is no record a client
#             or server would follow elsewhere (_xmpps-server: the servers
#             have no direct TLS port here); what a part adds
#             (<part>_check_dns in components/<part>/dns.sh: the mail side:
#             the PTR of IP and IP6, and the mail ports' certificate)
#   ports     every TCP port of the server and the parts that are on, at IP:
#             does it take a connection. UDP cannot be seen from here.
#             And the uploads' address (UPLOAD_URL): does anything answer
#   registration   REGISTRATION as it is set, and what the server offers a stream
#             from this host, which is never one of REGISTRATION_LAN's
#   certificate   the names it must cover: in the files of
#             state/<domain>/certs (TLS_CERTS=files), where its own key must be
#             too, and as the server presents it on its ports when they answer
#
# Each line is `ok`, `WRONG` (what is there; what is needed) or `--` (not
# checkable from here, and why). The exit status is 1 when a line is WRONG.
#
# Who is asked: DNS and the deployment's own names and address, nobody
# else, but with mail on the mail server MAIL_CHECK_TO names, where it is
# given: whether its port 25 can be reached. DNS through dig, drill or host, the first there is; without any, a
# small query inside the server's image (<server>/dns.sh; ENGINE and the
# deployment's IMAGE). The zone's own name servers are asked where they
# answer, so that a fresh change is not judged by a resolver's cache, else
# the resolver of this machine; the first line says which. An outside
# checking service is never called: its address is printed for you to open.
#
# With BEFORE=1 (make setup) only the records and the files of the certificate.
#
# For tests: DNSQ, a command `DNSQ TYPE NAME [NAMESERVER]` printing the
# records' data a line each as dig +short does (exit 2: no answer from the
# server); PROBE, a command `PROBE HOST PORT HOW NAME` printing the
# certificate presented (PEM) or nothing, failing when nothing answers;
# FETCH, a command `FETCH HOST PATH` printing what https://HOST/PATH gives;
# REGFORM, a command `REGFORM HOST DOMAIN` printing the answer to the
# registration's form.
wrong=0
say() {     # say STATUS WHAT DETAIL
    printf '%-6s %-44s %s\n' "$1" "$2" "$3"
    [ "$1" != WRONG ] || wrong=1
}
low() { tr 'A-Z' 'a-z'; }

# --- IP, IP6: given, else the last make dns's
head1=$(sed -n '1s/^; make dns //p' "$state/dns.zone" 2>/dev/null || :)
[ -n "${IP:-}" ] || IP=$(echo "$head1" | sed -n 's/.* IP=\([^ ]*\).*/\1/p')
[ -n "$IP6" ] || IP6=$(echo "$head1" | sed -n 's/.* IP6=\([^ ]*\).*/\1/p')
[ -n "$IP" ] || die "IP=<the server's public address> is needed (or make dns DOMAIN=$DOMAIN IP=... first)"
[ -f "$state/compose.env" ] || die "no $state/compose.env: make env DOMAIN=$DOMAIN IP=... first"

# --- asking DNS
if [ -n "${DNSQ:-}" ]; then tool=$DNSQ how="DNSQ ($DNSQ)"
elif command -v dig >/dev/null 2>&1; then tool=dig how=dig
elif command -v drill >/dev/null 2>&1; then tool=drill how=drill
elif command -v host >/dev/null 2>&1; then tool=host how=host
else
    tool=image how="a query inside the server's image (no dig, drill or host here)"
    [ ! -f "$here/$SERVER/dns.sh" ] || . "$here/$SERVER/dns.sh"
    command -v "${SERVER}_query" >/dev/null 2>&1 && [ -n "${ENGINE:-}" ] || tool=none
fi
# q TYPE NAME [NAMESERVER]: the records' data, a line each, lower case; fails when no server answered
q_raw() {
    case $tool in
        dig|drill)
            # the answer section: NAME TTL IN TYPE DATA
            _out=$($tool ${3:+"@$3"} "$2" "$1" $([ $tool != dig ] || echo "+noall +answer +time=3 +tries=2")) || return 2
            printf '%s\n' "$_out" | awk -v t="$1" '$1 !~ /^;/ && $3 == "IN" && $4 == t { sub(/^[^ \t]+[ \t]+[0-9]+[ \t]+IN[ \t]+[A-Z]+[ \t]+/, ""); print }' ;;
        host)
            _out=$(host -W 3 -t "$1" "$2" ${3:+"$3"} 2>&1) || case $_out in *NXDOMAIN*|*"has no"*) return 0 ;; *) return 2 ;; esac
            printf '%s\n' "$_out" | sed -n 's/.* has address //p; s/.* has IPv6 address //p; s/.* has SRV record //p; s/.* mail is handled by //p; s/.* descriptive text //p; s/.* name server //p; s/.* domain name pointer //p' ;;
        image) "${SERVER}_query" "$@" ;;
        none) return 2 ;;
        *) $tool "$@" ;;
    esac
}
q() {
    _q=$(q_raw "$@") || return 2
    [ -z "$_q" ] || printf '%s\n' "$_q" | low | sed 's/\.$//'     # a name with or without its last dot
}
# the zone's own name servers: the NS records of the domain or the nearest
# zone above it; the first that answers for the domain is asked from then on
ns= zone_of=$DOMAIN
while [ -z "$ns" ] && [ "$zone_of" != "${zone_of#*.}" ]; do
    for n in $(q NS "$zone_of" 2>/dev/null || :); do
        n=${n%.}
        if q SOA "$zone_of" "$n" >/dev/null 2>&1; then ns=$n; break; fi
    done
    [ -n "$ns" ] || zone_of=${zone_of#*.}
done
echo "make check: $DOMAIN at $IP${IP6:+ and $IP6}, as this machine sees it"
if [ $tool = none ]; then
    echo "make check: DNS cannot be asked here: no dig, drill or host, and no engine and image to ask from (ENGINE=, make env)"
elif [ -n "$ns" ]; then echo "make check: DNS asked of $ns, a name server of the zone $zone_of, with $how"
else echo "make check: DNS asked of this machine's resolver, with $how (no name server of the zone answered: a fresh change may not show yet)"; fi
ask() { q "$1" "$2" ${ns:+"$ns"}; }    # ask TYPE NAME: of the zone's name server

zdom=$DOMAIN
fqdn() {    # fqdn LABEL: the label of the zone of $zdom as a full name
    case $1 in @) echo "$zdom" ;; *.) echo "${1%.}" ;; *) echo "$1.$zdom" ;; esac
}
txt() {     # stdin: TXT data lines; each one's strings joined, quotes off
    sed 's/" *"//g; s/^"//; s/"$//'
}
# the names of the parts that work when the operator gets to them (later=1): without their records nothing is wrong
later_names=$(for c in $(components); do ! is_on "$c" || ! cget "$c" later >/dev/null || for l in $(names_of "$c" host); do echo "$l.$DOMAIN"; done; done)
# same TYPE NAME NEEDED...: the records of NAME are exactly NEEDED (lines)
same() {
    _t=$1 _n=$2; shift 2
    _need=$(printf '%s\n' "$@" | low | sed 's/\.$//' | sort -u)
    if ! _got=$(ask "$_t" "$_n"); then say -- "$_t $_n" "no answer from DNS"; return; fi
    _got=$(printf '%s\n' "$_got" | sort -u)
    if [ "$_got" = "$_need" ]; then say ok "$_t $_n" "$(echo $_need)"
    elif has_word "$_n" $later_names; then say -- "$_t $_n" "not set up yet: is $(echo ${_got:-nothing}); $(echo $_need) when you want it"
    else say WRONG "$_t $_n" "is: $(echo ${_got:-nothing}); needed: $(echo $_need)"; fi
}

# --- the records of the zone
echo "--- records"
# records: the A, AAAA, SRV and MX records of the zone on stdin, whose
# origin is $zdom, each name against what resolves; its other lines are left
# in $state/dns.recs.tmp
records() {
    grep -v '^[;$]' | awk '$2 == "IN" { n = $1; t = $3; sub(/^[^ ]+ +IN +[A-Z]+ +/, ""); print t "\t" n "\t" $0 }' > "$state/dns.recs.tmp"
    for type in A AAAA SRV MX; do
        for label in $(awk -F'\t' -v t=$type '$1 == t && !s[$2]++ { print $2 }' "$state/dns.recs.tmp"); do
            IFS='
'
            set -- $(awk -F'\t' -v t=$type -v n="$label" '$1 == t && $2 == n { print $3 }' "$state/dns.recs.tmp")
            unset IFS
            same $type "$(fqdn "$label")" "$@"
        done
    done
}
# the other domains first (DOMAINS), the deployment's own last: its
# TXT records are looked at below
for d in $more; do
    zone_more "$d" > "$state/dns.need.tmp"
    zdom=$d
    records < "$state/dns.need.tmp"
done
zone > "$state/dns.need.tmp"
zdom=$DOMAIN
records < "$state/dns.need.tmp"
rm -f "$state/dns.need.tmp"
# TXT: SPF and DMARC by what they must say, DKIM by its key
awk -F'\t' '$1 == "TXT" { print $2 "\t" $3 }' "$state/dns.recs.tmp" | while IFS='	' read -r label data; do
    name=$(fqdn "$label") need=$(printf '%s\n' "$data" | sed 's/^( *//; s/ *)$//' | txt)
    # as it is written: a key's letters are not folded to lower case
    if ! got=$(q_raw TXT "$name" ${ns:+"$ns"}); then say -- "TXT $name" "no answer from DNS"; continue; fi
    got=$(printf '%s\n' "$got" | txt)
    case $need in
        v=spf1*)
            is=$(printf '%s\n' "$got" | grep '^v=spf1' || :)
            case $is in
                '') say WRONG "TXT $name (SPF)" "is: nothing; needed: $need" ;;
                *' mx '*all|*' a '*all) case $is in *[-~]all) say ok "TXT $name (SPF)" "$is" ;; *) say WRONG "TXT $name (SPF)" "is: $is; needed: one ending in -all, as $need" ;; esac ;;
                *) say WRONG "TXT $name (SPF)" "is: $is; needed: one that names this host (a or mx), as $need" ;;
            esac ;;
        v=DMARC1*|v=dmarc1*)
            is=$(printf '%s\n' "$got" | grep -i '^v=dmarc1' || :)
            if [ -n "$is" ]; then say ok "TXT $name (DMARC)" "$is"; else say WRONG "TXT $name (DMARC)" "is: nothing; needed: $need"; fi ;;
        *)  key() { tr -d ' \t' | sed -n 's/.*p=\([^;]*\).*/\1/p'; }
            if [ -n "$(printf '%s' "$need" | key)" ] && [ "$(printf '%s' "$got" | key | head -1)" = "$(printf '%s' "$need" | key)" ]; then
                say ok "TXT $name (DKIM)" "the key of state/$DOMAIN/deltagram/dkim.txt"
            else say WRONG "TXT $name" "is: $(echo ${got:-nothing} | cut -c1-60); needed: the record make dns prints"; fi ;;
    esac
done > "$state/dns.txt.tmp"
cat "$state/dns.txt.tmp"; ! grep -q '^WRONG' "$state/dns.txt.tmp" || wrong=1
rm -f "$state/dns.txt.tmp" "$state/dns.recs.tmp"
# no direct TLS port for servers here: a record would send them to a closed door
if got=$(ask SRV "_xmpps-server._tcp.$DOMAIN"); then
    if [ -z "$got" ]; then say ok "SRV _xmpps-server._tcp.$DOMAIN" "none, as needed (servers use STARTTLS on 5269)"
    else say WRONG "SRV _xmpps-server._tcp.$DOMAIN" "is: $(echo $got); needed: none (the server has no direct TLS port for servers)"; fi
else say -- "SRV _xmpps-server._tcp.$DOMAIN" "no answer from DNS"; fi

# --- ports (not before the first start: BEFORE=1, setup.sh's, looks at the records and the certificate's files)
probe() {   # probe HOST PORT HOW NAME: the certificate presented (PEM; none for HOW=tcp); fails when nothing answers
    if [ -n "${PROBE:-}" ]; then $PROBE "$@"; return; fi
    case $3 in
        tls) _o=$(timeout 8 openssl s_client -connect "$1:$2" -servername "$4" </dev/null 2>&1) || : ;;
        starttls-server) _o=$(timeout 8 openssl s_client -connect "$1:$2" -starttls xmpp-server -xmpphost "$4" </dev/null 2>&1) || : ;;
        *) _o=$(timeout 5 openssl s_client -connect "$1:$2" </dev/null 2>&1) || : ;;
    esac
    case $_o in *CONNECTED*) ;; *) return 1 ;; esac
    printf '%s\n' "$_o" | sed -n '/-----BEGIN CERTIFICATE-----/,/-----END CERTIFICATE-----/p'
}
fetch() {   # fetch HOST PATH: what https://HOST/PATH gives, headers and all; nothing when nothing answers
    if [ -n "${FETCH:-}" ]; then $FETCH "$@"; return; fi
    printf 'GET %s HTTP/1.0\r\nHost: %s\r\n\r\n' "$2" "$1" |
        timeout 8 openssl s_client -quiet -connect "$1:443" -servername "$1" 2>/dev/null || :
}
up=
if [ "${BEFORE:-}" != 1 ]; then
echo "--- ports at $IP"
{ getall "$here/$SERVER/server" port
  for c in $(components); do ! is_on "$c" || getall "$here/components/$c/component" port; done
} > "$state/ports.tmp"
while read -r p what; do
    proto=${p#*/} p=${p%/*}
    # a port that is a setting: its value in compose.env
    case $p in [0-9]*) ;; *) p=$(saved compose.env "$p") || continue ;; esac
    if [ "$proto" = udp ]; then say -- "$p/udp" "$what: UDP cannot be seen from here"; continue; fi
    if probe "$IP" "${p%-*}" tcp "$DOMAIN" >/dev/null; then say ok "$p/tcp" "$what"; up="$up ${p%-*}"
    else say WRONG "$p/tcp" "$what: nothing answers at $IP:${p%-*} (is the deployment up, the port open?)"; fi
done < "$state/ports.tmp"
rm -f "$state/ports.tmp"
# the uploads: the operator's TLS proxy, or another address (UPLOAD_URL),
# which the server hands to the clients and does not look at itself
u=${UPLOAD_URL:-$(saved settings.env UPLOAD_URL || :)}
if [ -n "$u" ]; then
    h=${u#*://}; h=${h%%/*}
    case $u in http://*) p=80 ;; *) p=443 ;; esac
    case $h in *]) ;; *:*) p=${h##*:} h=${h%:*} ;; esac      # ([2001:db8::1] is an address without a port)
    if probe "$h" "$p" tcp "$h" >/dev/null; then say ok "$u" "the uploads' address answers"
    else say WRONG "$u" "nothing answers there, so nobody can send a file or a picture; needed: your TLS proxy to 127.0.0.1:$(saved compose.env UPLOAD_PORT || echo 5445) (docs/uploads.md)"; fi
fi

# --- who may register: what a stream from this host is offered, whose address the server never takes for the operator's network
reg_form() { # the answer to the registration's form, asked over direct TLS
    if [ -n "${REGFORM:-}" ]; then $REGFORM "$IP" "$DOMAIN"; return; fi
    { printf "<?xml version='1.0'?><stream:stream to='%s' xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams' version='1.0'>" "$DOMAIN"
      sleep 2; printf "<iq type='get' id='check' to='%s'><query xmlns='jabber:iq:register'/></iq>" "$DOMAIN"; sleep 3; } |
        timeout 10 openssl s_client -quiet -connect "$IP:5223" -servername "$DOMAIN" 2>/dev/null || :
}
if registration=$(saved settings.env REGISTRATION); then
    echo "--- registration"
    ways=$(saved settings.env REGISTRATION_VIA || :)
    what="REGISTRATION=$registration${ways:+, by $ways}"
    ! has_word lan $ways || say -- "REGISTRATION_LAN" "$(saved settings.env REGISTRATION_LAN); never the container's own networks, nor $(saved settings.env REGISTRATION_NOT_LAN)"
    if ! has_word 5223 $up; then say -- "$what" "nothing answers on 5223, so it cannot be asked"
    else
        case $(reg_form | tr -d '\n') in
            *var=?SHA-256*) is=proof ;; *var=?ocr*) is=picture ;; *"<password"*) is=plain ;; *"type='error'"*|*'type="error"'*|*"<not-authorized"*) is=none ;; *) is=unknown ;;
        esac
        need=none; [ "$registration" != open ] || need=plain; ! has_word captcha $ways || need=proof
        [ "$need" != proof ] || [ "$(saved settings.env CAPTCHA_ENABLED || :)" != image ] || need=picture
        case $is/$need in
            unknown/*) say -- "$what" "the server's answer was not understood" ;;
            plain/none|plain/proof|plain/picture) say WRONG "$what" "an account is offered to this host for a name and a password alone; needed: $(case $need in proof) echo "the proof of work first" ;; picture) echo "the picture first" ;; *) echo "a refusal" ;; esac). Where clients' addresses are hidden the whole world would get the same" ;;
            "$need/$need") say ok "$what" "$(case $is in none) echo "nobody else is let in from here" ;; proof) echo "the proof of work is asked" ;; picture) echo "the text of a picture is asked" ;; plain) echo "everybody is let in" ;; esac)" ;;
            *) say WRONG "$what" "is: $is; needed: $need" ;;
        esac
    fi
fi
fi

# --- the certificate
echo "--- certificate"
# covers NAME [KEYS]: stdin, PEM certificates. 0: one of them is for NAME
# and has not run out; 3: the same, and it is self-signed, or signed by the
# CA that make certs-selfsigned made for it; 2: one is for
# NAME but has expired; 4: one is for NAME, but its public key is not among
# KEYS (given: those of the private keys there are); 1: none is for NAME
covers() {
    awk '/-----BEGIN CERTIFICATE-----/ { n++ } n { print > (d "/c" n ".pem") }' d="$state/cert.tmp"
    _r=1
    for _f in "$state"/cert.tmp/c*.pem; do
        [ -f "$_f" ] || continue
        if openssl x509 -in "$_f" -noout -checkhost "$1" 2>/dev/null | grep -q 'does match'; then
            if ! openssl x509 -in "$_f" -noout -checkend 0 >/dev/null 2>&1; then [ $_r != 1 ] || _r=2
            elif [ $# = 2 ] && case $2 in *"$(openssl x509 -in "$_f" -noout -pubkey 2>/dev/null)"*) false ;; esac; then
                case $_r in 1|2) _r=4 ;; esac
            else
                _i=$(openssl x509 -in "$_f" -noout -issuer 2>/dev/null | sed 's/^issuer=//')
                if [ "$_i" = "$(openssl x509 -in "$_f" -noout -subject 2>/dev/null | sed 's/^subject=//')" ] || [ "${_i%make certs-selfsigned}" != "$_i" ]; then
                    case $_r in 1|2|4) _r=3 ;; esac
                else _r=0; fi
            fi
        fi
        rm -f "$_f"
    done
    return $_r
}
# said WHAT NAME-OF-THE-LINE RC: the line for covers' answer
said() {
    case $3 in
        0) say ok "$1" "$2" ;;
        3) say ok "$1" "${2:+$2; }it is self-signed: clients and other servers will not trust it" ;;
        2) say WRONG "$1" "a certificate for it has expired; needed: one that is valid now" ;;
        4) say WRONG "$1" "the key in state/$DOMAIN/certs is not its key, or there is none; needed: the certificate and its own key" ;;
    esac
}
mkdir -p "$state/cert.tmp"
names=$(cert_names)
if [ "$(saved compose.env TLS_CERTS || echo files)" = files ]; then
    if cat "$state"/certs/*.pem >/dev/null 2>&1; then
        keys=$(for f in "$state"/certs/*.pem; do openssl pkey -in "$f" -passin pass: -pubout 2>/dev/null || :; done)
        for n in $names; do
            _c=0; cat "$state"/certs/*.pem | covers "$n" "$keys" || _c=$?
            if [ $_c = 1 ]; then say WRONG "certs/ covers $n" "no certificate in state/$DOMAIN/certs names it; needed: one for $(echo $names | sed 's/ /, /g')"
            else said "certs/ covers $n" "" $_c; fi
        done
    else say WRONG "certs/" "state/$DOMAIN/certs holds no readable .pem; needed: the certificate and key for $(echo $names | sed 's/ /, /g')"; fi
else say -- "certs/" "TLS_CERTS=acme: the certificate is in the server's volume; see the lines below"; fi
[ "${BEFORE:-}" = 1 ] || for n in $names; do
    # the domain as clients see it (direct TLS), the other names as servers do (STARTTLS)
    if has_word "$n" "$DOMAIN" $more; then port=5223 kind=tls; else port=5269 kind=starttls-server; fi
    has_word $port $up || { say -- "$n on $port" "nothing answers there, so the certificate presented cannot be seen"; continue; }
    pem=$(probe "$IP" $port $kind "$n") || pem=
    if [ -z "$pem" ]; then say -- "$n on $port" "no certificate was presented to this probe"
    else
        _c=0; printf '%s\n' "$pem" | covers "$n" || _c=$?
        if [ $_c = 1 ]; then say WRONG "$n on $port" "the certificate presented does not name it; needed: one that does"
        else said "$n on $port" "the certificate presented names it" $_c; fi
    fi
done
rmdir "$state/cert.tmp" 2>/dev/null || :

# --- what the parts add (each asks its part as it runs, so not before the first start: there it would be WRONG for ever)
[ "${BEFORE:-}" = 1 ] || for c in $(components); do ! is_on "$c" || hook "${c}_check_dns"; done

echo "---"
[ $wrong = 0 ] && echo "make check: nothing wrong was found" || echo "make check: see the lines marked WRONG"
exit $wrong
