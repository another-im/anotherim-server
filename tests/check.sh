#!/usr/bin/env bash
# make check against a stand-in DNS and stand-in ports: no network, no
# image, no server. ~30 s.
#
#   tests/check.sh       `make test-check`
#
# The deployment is checkrig.example.org with every part on (ejabberd), and
# one on Prosody. The stand-in resolver (DNSQ) answers from a file of
# `TYPE NAME DATA` lines, first made from the zone make dns prints, then
# spoiled a record at a time; the stand-in probe (PROBE) answers for the
# ports listed in a file and presents the certificate make certs-selfsigned
# made; the stand-in FETCH, of a part's own checks, says that it was asked.
#
# Checked: with everything as make dns says, every line ok or not
# checkable and exit 0, the zone's own name server found and named; each
# spoiled thing (an A record, a missing SRV, a second SRV target, the MX,
# SPF gone or without this host, DKIM of another key, DMARC gone, the PTR,
# a direct TLS record for servers, a closed port, no answer at the uploads' address, a certificate without a name, one
# beside another's key, no certificate file) is one WRONG line naming what is there and what is
# needed, and exit 1; a resolver that does not answer gives lines that are
# not checkable and exit 0; the mail records are checked when the gateway is
# on though WITH_DELTAGRAM=1 is not given; nothing outside is called (the stand-ins are the only
# things asked: the test runs with no dig, drill or host in PATH and no
# engine).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
D=checkrig.example.org
IP=192.0.2.9
IP6=2001:db8::9
state=$root/state/$D
tmp=$(mktemp -d)
[ -d "$tmp" ] || exit 1
cleanup() { cd "$tmp" && cd .. && rm -rf -- "$(basename "$tmp")"; cd "$root/state" && rm -rf -- $D p.$D; }
on_exit cleanup

cat > "$tmp/dnsq" <<EOF
#!/bin/sh
# DNSQ TYPE NAME [NAMESERVER]: the records of $tmp/records; "fail" there for a name: no answer
[ ! -f "$tmp/dead" ] || exit 2
echo "\$*" >> "$tmp/asked"
awk -v t="\$1" -v n="\$2" '\$1 == t && \$2 == n { \$1 = \$2 = ""; sub(/^  /, ""); print }' "$tmp/records"
EOF
cat > "$tmp/probe" <<EOF
#!/bin/sh
# PROBE HOST PORT HOW NAME: answers for the ports of $tmp/open, with the certificate of $tmp/cert.pem
echo "\$*" >> "$tmp/probed"
[ "\$1" = upload.$D ] || [ "\$1" = upload.p.$D ] && { [ ! -f "$tmp/noproxy" ]; exit; }
grep -qx "\$2" "$tmp/open" || exit 1
[ "\$3" = tcp ] || if [ "\$2" = 993 ]; then cat "$tmp/mail.pem"; else cat "$tmp/cert.pem"; fi
EOF
cat > "$tmp/fetch" <<EOF
#!/bin/sh
# FETCH HOST PATH: the answer lies in $tmp/web/HOST-PATH (slashes as _), when there is one
echo "\$*" >> "$tmp/fetched"
cat "$tmp/web/\$1-\$(echo "\$2" | tr / _)" 2>/dev/null || :
EOF
# REGFORM HOST DOMAIN: what the server answers who asks for the registration's form from this host
stream="<stream:features><mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'><mechanism>SCRAM-SHA-256</mechanism></mechanisms></stream:features>"
refusal="$stream<iq type='error' id='check'><error type='cancel'><not-allowed xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
plain="$stream<iq type='result' id='check'><query xmlns='jabber:iq:register'><username/><password/></query></iq>"
proof="$stream<iq type='result' id='check'><query xmlns='jabber:iq:register'><x xmlns='jabber:x:data'><field var='SHA-256' label='ab'/></x></query></iq>"
printf '#!/bin/sh\ncat "%s"\n' "$tmp/form" > "$tmp/regform"; chmod +x "$tmp/regform"; echo "$refusal" > "$tmp/form"
mkdir "$tmp/web"
printf '#!/bin/sh\ncat "%s"\n' "$tmp/smtp-says" > "$tmp/smtp"
printf '#!/bin/sh\ncat "%s"\n' "$tmp/outward-says" > "$tmp/outward"; echo "ok port 25 is open outwards (asked: mx.example.org)" > "$tmp/outward-says"
chmod +x "$tmp/dnsq" "$tmp/probe" "$tmp/fetch" "$tmp/smtp" "$tmp/outward"
mk() { make -C "$root" --no-print-directory -s "$@" ENGINE="$here/compat/engine" REGISTRY=registry.example.org/im; }
# make check, with nothing to ask but the stand-ins
chk() {
    local rc=0
    out=$(env PATH="$tmp/bin" DNSQ="$tmp/dnsq" PROBE="$tmp/probe" FETCH="$tmp/fetch" REGFORM="$tmp/regform" SMTP="$tmp/smtp" OUTWARD="$tmp/outward" DOMAIN=$1 ENGINE= "${@:2}" "$root/scripts/dns.sh" check 2>&1) || rc=$?
    echo "$out" | sed 's/^/      /'
    return $rc
}
# the tools dns.sh and check.sh use, and no dig, drill, host or engine
mkdir "$tmp/bin"
for t in sh sed awk grep sort tr cat rm mkdir rmdir printf head cut paste dirname basename openssl timeout env printenv ls fold; do
    ln -s "$(command -v $t)" "$tmp/bin/$t"
done

mk env DOMAIN=$D IP=$IP WITH_TACKYGRAM=1 WITH_DELTAGRAM=1 MAIL_ADMIN=ann MAIL_FOR_EVERYBODY=1 ROOMS=mux WITH_MATRIGRAM=1 MATRIGRAM_IMAGE=registry.example.org/im/matrigram:test >/dev/null 2>&1
mk certs-selfsigned DOMAIN=$D >/dev/null
mk dns DOMAIN=$D IP=$IP IP6=$IP6 WITH_DELTAGRAM=1 > "$tmp/zone"
sed -n '/BEGIN CERTIFICATE/,/END CERTIFICATE/p' "$state/certs/server.pem" > "$tmp/cert.pem"
# what the mail ports present: a certificate a CA signed, as other mail servers want it
mailcert() {    # mailcert NAME
    openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$1" -addext "subjectAltName=DNS:$1" -keyout "$tmp/mk" -out "$tmp/mcsr" 2>/dev/null
    openssl x509 -req -days 2 -copy_extensions copy -in "$tmp/mcsr" -CA "$tmp/ca.pem" -CAkey "$tmp/ca.key" -CAcreateserial -out "$tmp/mail.pem" 2>/dev/null
}
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 -subj "/CN=a CA" -keyout "$tmp/ca.key" -out "$tmp/ca.pem" 2>/dev/null
mailcert $D
# the zone as records: TYPE NAME DATA, the DKIM record's strings as they are
smtp() { echo "554 5.7.1 <x@example.org>: Relay access denied; you are [$1]" > "$tmp/smtp-says"; }     # (as the mail server says it)
good() {
    grep -v '^[;$]' "$tmp/zone" | awk -v d=$D '$2 == "IN" { n = ($1 == "@") ? d : $1 "." d; t = $3; sub(/^[^ ]+ +IN +[A-Z]+ +/, ""); print t, n, $0 }' > "$tmp/records"
    { echo "NS $D ns1.example.net."; echo "SOA $D ns1.example.net."
      echo "PTR 9.2.0.192.in-addr.arpa $D."; } >> "$tmp/records"
    printf '%s\n' 5222 5223 5269 5443 7777 3478 25 465 993 995 7881 5349 8448 5444 > "$tmp/open"
    rm -f "$tmp/dead" "$tmp/noproxy"
    smtp 198.51.100.7
}
count() { grep -c "^$1" <<<"$out" || :; }
# spoiled DESCRIPTION PATTERN: make check fails with exactly one WRONG line, which matches
spoiled() {
    local rc=0
    chk $D >/dev/null || rc=$?
    check "$1: one WRONG line, saying what is there and what is needed, and exit 1" \
        eval '[ $rc = 1 ] && [ "$(count WRONG)" = 1 ] && grep -qE "^WRONG .*'"$2"'" <<<"$out"'
    [ "$(count WRONG)" = 1 ] && grep -qE "^WRONG .*$2" <<<"$out" || echo "$out" | grep '^WRONG' | sed 's/^/      /'
    good
}

good
rc=0; chk $D || rc=$?
check "everything as make dns says: exit 0, no WRONG line" eval '[ $rc = 0 ] && [ "$(count WRONG)" = 0 ]'
check "the zone's own name server is found and asked" \
    eval 'grep -q "DNS asked of ns1.example.net, a name server of the zone $D" <<<"$out" && grep -q "^A $D ns1.example.net" "$tmp/asked"'
check "A, AAAA, SRV, MX, SPF, DKIM, DMARC and PTR are each ok" \
    eval 'for w in "A $D" "AAAA conference.$D" "SRV _xmpps-client._tcp.$D" "SRV _xmpp-server._tcp.conference.$D" "MX $D" "TXT $D (SPF)" "TXT deltagram._domainkey.$D (DKIM)" "TXT _dmarc.$D (DMARC)" "PTR $IP"; do grep -qF "ok     $w " <<<"$out" || { echo "      missing: $w"; exit 1; }; done'
check "the mail records are checked though WITH_DELTAGRAM=1 was not given" grep -q "^ok .*MX $D" <<<"$out"
check "IP and IP6 are those of the last make dns" grep -q "^make check: $D at $IP and $IP6" <<<"$out"
check "UDP ports are not checkable, TCP ones ok" \
    eval 'grep -q "^--     3478/udp" <<<"$out" && grep -q "^ok     5222/tcp" <<<"$out" && grep -q "^ok     8448/tcp" <<<"$out"'
check "a port that is a setting is probed at its value (the gateway's media links, 5444)" grep -q '^ok     5444/tcp' <<<"$out"
check "a self-signed certificate is ok for its names, and said to be self-signed" grep -q "^ok .* on 5223 .*self-signed" <<<"$out"
check "the certificate: the files and what is presented cover the domain and conference" \
    eval '[ "$(grep -c "^ok     certs/ covers" <<<"$out")" = 2 ] && grep -q "^ok     conference.$D on 5269" <<<"$out" && grep -q "^ok     $D on 5223" <<<"$out"'
check "no direct TLS record for servers: ok" grep -q "^ok     SRV _xmpps-server._tcp.$D" <<<"$out"
check "the uploads' address, upload.<domain> on 443, answers: ok" \
    eval 'grep -q "^ok     https://upload.$D/files/" <<<"$out" && grep -qx "upload.$D 443 tcp upload.$D" "$tmp/probed"'
check "nothing but the stand-ins was asked: the probes went to $IP and the uploads' address, and nothing was fetched" \
    eval '! grep -v "^$IP \|^upload.$D " "$tmp/probed" | grep . >/dev/null && [ ! -e "$tmp/fetched" ]'

sed -i "s/^A $D .*/A $D 198.51.100.1/" "$tmp/records";              spoiled "the domain's A elsewhere" "A $D .*is: 198.51.100.1; needed: $IP"
sed -i "/^SRV _xmpp-client._tcp.$D /d" "$tmp/records";              spoiled "no SRV for clients" "SRV _xmpp-client._tcp.$D .*is: nothing; needed: 0 5 5222 $D"
echo "SRV _xmpp-server._tcp.$D 0 5 5269 old.example.net." >> "$tmp/records"; spoiled "a second SRV target for servers" "SRV _xmpp-server._tcp.$D .*old.example.net"
sed -i "/^AAAA conference.$D /d" "$tmp/records";                           spoiled "conference without AAAA" "AAAA conference.$D .*is: nothing; needed: $IP6"
sed -i "s/^MX $D .*/MX $D 10 mail.example.net./" "$tmp/records";    spoiled "the MX elsewhere" "MX $D .*is: 10 mail.example.net; needed: 10 $D"
sed -i "/^TXT $D \"v=spf1/d" "$tmp/records";                        spoiled "no SPF" "SPF.*is: nothing"
sed -i "s/^TXT $D \"v=spf1.*/TXT $D \"v=spf1 include:example.net -all\"/" "$tmp/records"; spoiled "an SPF without this host" "SPF.*names this host"
sed -i "s/^\(TXT deltagram._domainkey.$D .*p=\)..../\1AAAA/" "$tmp/records"; spoiled "DKIM of another key" "TXT deltagram._domainkey.$D"
sed -i "/^TXT _dmarc/d" "$tmp/records";                             spoiled "no DMARC" "DMARC.*is: nothing"
sed -i "s/^PTR .*/PTR 9.2.0.192.in-addr.arpa host9.example.net./" "$tmp/records"; spoiled "the PTR elsewhere" "PTR $IP .*is: host9.example.net; needed: $D"
echo "SRV _xmpps-server._tcp.$D 0 5 5270 $D." >> "$tmp/records";    spoiled "a direct TLS record for servers" "_xmpps-server.*needed: none"
cp "$tmp/cert.pem" "$tmp/mail.pem";                                 spoiled "a self-signed certificate on the mail ports" "$D on 993 .*self-signed.*no Delta Chat relay delivers"
mailcert other.example.net;                                         spoiled "the mail server's certificate for another name" "$D on 993 .*does not name it"
mailcert $D
smtp 10.89.19.2;                                                    spoiled "the mail server sees an inner address in place of who connects" "$D on 25 .*does not see who connects .you are 10.89.19.2"
echo "WRONG port 25 outwards: mx.example.org does not answer. Many hosting providers block it" > "$tmp/outward-says"; spoiled "port 25 is shut outwards" "mail out .*port 25 outwards: mx.example.org does not answer"
echo "ok port 25 is open outwards (asked: mx.example.org)" > "$tmp/outward-says"
sed -i '/^7777$/d' "$tmp/open";                                     spoiled "a closed port" "7777/tcp .*nothing answers at $IP:7777"

# the web client: the page, and where the server is at https://<domain>
sed -i "s|^COMPOSE_FILE=.*|&:compose/web.yaml|" "$state/compose.env"
cp "$tmp/records" "$tmp/records.plain"
webgood() {
    { cat "$tmp/records.plain"; echo "A web.$D $IP"; echo "AAAA web.$D $IP6"; } > "$tmp/records"
    printf 'HTTP/1.1 200 OK\r\n\r\nok\n' > "$tmp/web/web.$D-_healthz"
    printf 'HTTP/1.1 200 OK\r\nAccess-Control-Allow-Origin: *\r\n\r\n<XRD><Link rel="urn:xmpp:alt-connections:websocket" href="wss://%s:5443/websocket"/></XRD>\n' $D > "$tmp/web/$D-_.well-known_host-meta"
}
webgood; rc=0; chk $D >/dev/null || rc=$?
check "the web client: its name, the page and the server's address at https://<domain> are ok" \
    eval '[ $rc = 0 ] && grep -q "^ok     A web.$D " <<<"$out" && grep -q "^ok     https://web.$D/" <<<"$out" && grep -q "^ok     https://$D/.well-known/host-meta .*wss://$D:5443/websocket" <<<"$out"'
rm "$tmp/web/web.$D-_healthz"; rc=0; chk $D >/dev/null || rc=$?
check "no page at web.<domain>: not set up yet, and no fault" \
    eval '[ $rc = 0 ] && grep -q "^-- *https://web.$D/ .*not set up yet: .*your TLS proxy to 127.0.0.1:5446" <<<"$out" && ! grep -q "^WRONG" <<<"$out"'
sed -i "/ web\.$D /d" "$tmp/records"; rm -f "$tmp/web/$D-_.well-known_host-meta"; rc=0; chk $D >/dev/null || rc=$?
check "nor is its missing record one, nor a <domain> without host-meta then" \
    eval '[ $rc = 0 ] && grep -q "^-- *A web.$D .*not set up yet: is nothing; $IP when you want it" <<<"$out" && ! grep -q "^WRONG" <<<"$out"'
webgood
printf 'HTTP/1.1 404 Not Found\r\n\r\n' > "$tmp/web/web.$D-_healthz"; spoiled "another page at web.<domain>" "https://web.$D/ .*something else"; webgood
rm "$tmp/web/$D-_.well-known_host-meta"; rc=0; chk $D >/dev/null || rc=$?
check "nothing at https://<domain>: a remark, for this page finds the server by itself" \
    eval '[ $rc = 0 ] && grep -q "^-- *https://$D/.well-known/host-meta .*nothing answers there, so other web clients" <<<"$out" && ! grep -q "^WRONG" <<<"$out"'; webgood
echo "WEB_IMAGE=registry.example.org/im/anotherim-js-web:0.11-rc2" > "$tmp/webold"; webwas=$(grep '^WEB_IMAGE=' "$state/compose.env" || true); sed -i '/^WEB_IMAGE=/d' "$state/compose.env"; cat "$tmp/webold" >> "$state/compose.env"   # a page from before 1.5.0
rm "$tmp/web/$D-_.well-known_host-meta";                            spoiled "nothing at https://<domain>" "https://$D/.well-known/host-meta .*nothing answers there"; webgood
printf 'HTTP/1.1 404 Not Found\r\n\r\n<h1>no</h1>\n' > "$tmp/web/$D-_.well-known_host-meta"; spoiled "another website at https://<domain>" "https://$D/.well-known/host-meta .*names no WebSocket.*state/$D/web/host-meta"; webgood
sed -i '/^Access/d' "$tmp/web/$D-_.well-known_host-meta";           spoiled "its answer not for other sites" "https://$D/.well-known/host-meta .*Access-Control-Allow-Origin"
sed -i '/^WEB_IMAGE=/d' "$state/compose.env"; [ -z "$webwas" ] || echo "$webwas" >> "$state/compose.env"
sed -i "s|^\(COMPOSE_FILE=.*\):compose/web.yaml|\1|" "$state/compose.env"; rm -f "$tmp/web"/*; good

touch "$tmp/noproxy";                                               spoiled "no TLS proxy for the uploads" "https://upload.$D/files/ .*nothing answers there.*127.0.0.1:5445"
rc=0; chk $D UPLOAD_URL=https://files.example.net:8443/up/ >/dev/null || rc=$?
check "UPLOAD_URL names another address and port: that one is asked" grep -q "^files.example.net 8443 tcp" "$tmp/probed"
chk $D UPLOAD_URL='https://[2001:db8::9]/up/' >/dev/null || :; chk $D UPLOAD_URL='https://[2001:db8::9]:8443/up/' >/dev/null || :
check "an IPv6 address, without a port and with one" \
    eval 'grep -qF "[2001:db8::9] 443 tcp" "$tmp/probed" && grep -qF "[2001:db8::9] 8443 tcp" "$tmp/probed"'

# the certificate
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 -subj "/CN=$D" \
    -addext "subjectAltName=DNS:$D" -keyout "$tmp/k" -out "$tmp/cert.pem" 2>/dev/null
rc=0; chk $D >/dev/null || rc=$?
check "a certificate presented without conference.<domain>: WRONG for that name alone, exit 1" \
    eval '[ $rc = 1 ] && [ "$(count WRONG)" = 1 ] && grep -q "^WRONG  conference.$D on 5269" <<<"$out"'
cp "$state/certs/server.pem" "$tmp/server.pem.keep" && cat "$tmp/cert.pem" "$tmp/k" > "$state/certs/server.pem"
rc=0; chk $D >/dev/null || rc=$?
check "and in certs/: WRONG there too" grep -q "^WRONG  certs/ covers conference.$D" <<<"$out"
# a certificate that is right, beside the key of another
sed -n '/BEGIN CERTIFICATE/,/END CERTIFICATE/p' "$tmp/server.pem.keep" | cat - "$tmp/k" > "$state/certs/server.pem"
rc=0; chk $D >/dev/null || rc=$?
check "a certificate whose key is not in certs/ (another's is): WRONG, saying so" \
    eval '[ $rc = 1 ] && grep -q "^WRONG  certs/ covers $D .*the key in state/$D/certs is not its key" <<<"$out"'
# a certificate that names everything and has run out (an OpenSSL that can date one: 3.4 on)
if openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$D" \
    -addext "subjectAltName=DNS:$D,DNS:conference.$D" -not_before 20200101000000Z -not_after 20200201000000Z \
    -keyout "$tmp/k" -out "$tmp/cert.pem" 2>/dev/null; then
    cat "$tmp/cert.pem" "$tmp/k" > "$state/certs/server.pem"
    rc=0; chk $D >/dev/null || rc=$?
    check "a certificate that names every name and has expired: WRONG in certs/ and as presented, saying so" \
        eval '[ $rc = 1 ] && grep -q "^WRONG  certs/ covers $D .*has expired" <<<"$out" && grep -q "^WRONG  $D on 5223 .*has expired" <<<"$out"'
else echo "skip  this openssl cannot date a certificate: the expired case is not run"; fi
rm "$state/certs/server.pem"
rc=0; chk $D >/dev/null || rc=$?
check "no certificate file: WRONG, naming what is needed" grep -q "^WRONG  certs/ .*holds no readable .pem" <<<"$out"
cp "$tmp/server.pem.keep" "$state/certs/server.pem"; sed -n '/BEGIN CERTIFICATE/,/END CERTIFICATE/p' "$state/certs/server.pem" > "$tmp/cert.pem"

# a wildcard certificate covers the parts' names
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 -subj "/CN=$D" \
    -addext "subjectAltName=DNS:$D,DNS:*.$D" -keyout "$tmp/k" -out "$tmp/cert.pem" 2>/dev/null
rc=0; chk $D >/dev/null || rc=$?
check "a certificate for the domain and *.<domain> covers every name" eval '[ $rc = 0 ] && grep -q "^ok     conference.$D on 5269" <<<"$out"'
good; sed -n '/BEGIN CERTIFICATE/,/END CERTIFICATE/p' "$state/certs/server.pem" > "$tmp/cert.pem"

# nothing answers
: > "$tmp/open"
rc=0; chk $D >/dev/null || rc=$?
check "the deployment down: every TCP port WRONG, the presented certificate not checkable" \
    eval '[ $rc = 1 ] && grep -q "^WRONG  5222/tcp" <<<"$out" && grep -q "^--     $D on 5223" <<<"$out"'
good
touch "$tmp/dead"
rc=0; chk $D >/dev/null || rc=$?
check "a resolver that does not answer: the records not checkable, none WRONG, exit 0" \
    eval '[ $rc = 0 ] && [ "$(count WRONG)" = 0 ] && grep -q "^--     A $D  *no answer from DNS" <<<"$out"'
good
rc=0; out=$(env PATH="$tmp/bin" PROBE="$tmp/probe" FETCH="$tmp/fetch" REGFORM="$tmp/regform" SMTP="$tmp/smtp" OUTWARD="$tmp/outward" DOMAIN=$D ENGINE= "$root/scripts/dns.sh" check 2>&1) || rc=$?
check "no dig, drill or host and no engine: said so, the records not checkable, the ports still checked" \
    eval '[ $rc = 0 ] && grep -q "DNS cannot be asked here" <<<"$out" && grep -q "^ok     5222/tcp" <<<"$out"'

# IP given, another address: the records are then wrong
rc=0; chk $D IP=198.51.100.7 >/dev/null || rc=$?
check "IP given: it is what the records must be" eval '[ $rc = 1 ] && grep -q "^WRONG  A $D .*needed: 198.51.100.7" <<<"$out"'

# a plain deployment on Prosody: no mail, no Matrix
mk env DOMAIN=p.$D IP=$IP SERVER=prosody >/dev/null 2>&1
mk certs-selfsigned DOMAIN=p.$D >/dev/null
mk dns DOMAIN=p.$D IP=$IP > "$tmp/zone"
sed -n '/BEGIN CERTIFICATE/,/END CERTIFICATE/p' "$root/state/p.$D/certs/server.pem" > "$tmp/cert.pem"
D=p.$D good
rc=0; chk p.$D >/dev/null || rc=$?
check "SERVER=prosody, plain: exit 0, no mail or Matrix lines" \
    eval '[ $rc = 0 ] && ! grep -qE "MX|Matrix|PTR" <<<"$out" && grep -q "^ok     5269/tcp" <<<"$out"'
[ $rc = 0 ] || echo "$out" | sed 's/^/      /'

# who may register: asked from here, which never counts as the operator's network
reg() { # reg ANSWER LINE: make check with the server's ANSWER; LINE begins its line
    echo "$1" > "$tmp/form"; chk p.$D >/dev/null || :
    grep -q "^$2" <<<"$out" || { grep REGISTRATION <<<"$out" | sed 's/^/      /'; return 1; }
}
check "by invitation, and who has none is refused: ok" reg "$refusal" "ok     REGISTRATION=restricted, by invite "
check "a form for a name and a password is WRONG" reg "$plain" "WRONG  REGISTRATION=restricted, by invite .*needed: a refusal"
mk env DOMAIN=p.$D IP=$IP REGISTRATION_VIA="invite captcha" >/dev/null 2>&1
check "behind the proof of work: ok with it" reg "$proof" "ok     REGISTRATION=restricted, by invite captcha .*the proof of work is asked"
check "WRONG without" reg "$plain" "WRONG  .*needed: the proof of work first"
mk env DOMAIN=p.$D IP=$IP REGISTRATION=closed >/dev/null 2>&1
check "closed: ok" reg "$refusal" "ok     REGISTRATION=closed "
# (ejabberd without mod_register, as with one sign-on: nobody answers for it, and the stream is ended)
check "closed, by a server that has no registration at all: ok" reg "$stream<stream:error><not-authorized xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error>" "ok     REGISTRATION=closed "
check "an answer nobody understands is not judged" reg "" "--     REGISTRATION=closed .*not understood"

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
