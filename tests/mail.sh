#!/usr/bin/env bash
# The mail side (WITH_MAIL=1), live, on a network with no way out: the
# deployment as make env and make up make it, and beside it peer.test, a mail
# server of its own with a real Delta Chat core and a mail program.
#
#   tests/mail.sh [ejabberd|prosody|openfire]     `make test-mail [SERVER=...]`
#
# IMAGE, APUSHD_IMAGE, DELTAGRAM_IMAGE, MAILHOST_IMAGE and WEBMAIL_IMAGE are
# the images; RIG_TOOLS has Python and deltachat-rpc-server (built from
# tests/mail/Dockerfile when not given: that needs the internet, the test does
# not). RIG_NET places the networks (10.254.77, and 10.251 to 10.253 with its last number), KEEP=1 leaves it all running.
#
# What is checked: the ways in and out (docs/deltagram.md): the mailbox with
# the XMPP password, a wrong one, POP3, web mail; a mail each way with another
# domain, signed; that nobody sends through us unsigned in; an invite from
# Delta Chat, a message and a file of 300 kB both ways, a group as far as a client
# without a key of its own has it; the server, the gateway, the mail server and all of them
# started again with mail under way, nothing lost and nothing twice; a stranger
# who guesses passwords over IMAP and whom he keeps out; that sign-in and mail
# between two of ours go on when no name server answers; what the mail
# server's container can reach; the certificate renewed; the backup and the
# restore by the lines of docs/update-backup.md; turned off and on again.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-ejabberd}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
DOMAIN=${DOMAIN:-mail-$SERVER.test} IP=127.0.0.1
export COMPOSE_PROJECT_NAME=anotherim-$(tr . - <<<"$DOMAIN")       # as make env names it: the backup goes by it
export RIG_NET=${RIG_NET:-10.254.77} RIG_WORK RIG_TOOLS=${RIG_TOOLS:-}
export RIG_MAIL=10.252.${RIG_NET##*.} RIG_SIGN=10.251.${RIG_NET##*.}
: "${IMAGE:?}" "${APUSHD_IMAGE:?}" "${DELTAGRAM_IMAGE:?}" "${MAILHOST_IMAGE:?}" "${WEBMAIL_IMAGE:?}"
images=(IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" DELTAGRAM_IMAGE="$DELTAGRAM_IMAGE" MAILHOST_IMAGE="$MAILHOST_IMAGE" WEBMAIL_IMAGE="$WEBMAIL_IMAGE")
unset IMAGE         # compose takes it from the environment before compose.env
state=$root/state/$DOMAIN
cd "$root"
RIG_WORK=$(mktemp -d "${RIG_TMP:-${TMPDIR:-/tmp}}/mail-rig.XXXXXX")
[ -n "$RIG_TOOLS" ] || { RIG_TOOLS=localhost/anotherim-mail-rig:1; "$ENGINE" build -q -t "$RIG_TOOLS" "$here/mail" >/dev/null; }

mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
files() { export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$RIG_WORK/server.yaml$(case $(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env") in *deltagram*) echo ":tests/compose.mail.yaml:$RIG_WORK/signin.yaml" ;; esac)$(! grep -q '^WITH_WEBMAIL=1' "$state/compose.env" || echo ":$RIG_WORK/web.yaml"); }
people() { compose exec -T people python3 /t/people.py do "$1" 2>&1; }
like() { [ "$1" = "$2" ] || [[ $1 == $2 ]]; }
is() {      # is DESCRIPTION WANTED CODE: what the people say to CODE is WANTED (or matches it as a pattern)
    local got; got=$(people "$3" || true)
    check "$1" like "$got" "$2"
    like "$got" "$2" || printf '%s\n' "$got" | tail -5 | cut -c1-400 | sed 's/^/      /'
}
wipe() { [ ! -d "$1" ] || rm -rf -- "$1" 2>/dev/null || as_root rm -rf -- "$1"; }
cleanup() {
    [ "$fail" = 0 ] || [ ! -f "$state/compose.env" ] || compose logs --no-color > "${LOG:-/dev/null}" 2>&1 || true
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN, project $COMPOSE_PROJECT_NAME, $RIG_WORK"; return; fi
    [ -z "${COMPOSE_FILE:-}" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    wipe "$state"; wipe "$RIG_WORK"
}
project_free
[ ! -e "$state" ] || { echo "$state is there: another run's; remove it first"; exit 2; }
on_exit cleanup

# --- the servers' own ways
case $SERVER in
    ejabberd) settings=(POW_DIFFICULTY=1 REGISTRATION_TIMEOUT=infinity)
        account() { compose exec -T ejabberd ejabberdctl register "$1" "$DOMAIN" "secret-$1" >/dev/null; }
        ready() { compose exec -T ejabberd ejabberdctl status 2>/dev/null | grep 'is running in that node' >/dev/null; } ;;
    prosody) settings=(SERVER=prosody REGISTRATION_TIMEOUT=infinity)
        account() {
            local t; t=$(compose exec -T prosody prosodyctl shell invite create_account "$DOMAIN" 2>/dev/null | sed -n 's/.*preauth=\([A-Za-z0-9_-]*\).*/\1/p')
            xmpp_client "container:$(compose ps -q prosody)" invitereg localhost 5223 "$DOMAIN" "$1" "secret-$1" "$t" >/dev/null
        }
        ready() { xmpp_client "container:$(compose ps -q prosody)" offer localhost 5223 "$DOMAIN" 2>/dev/null | grep '^sasl' >/dev/null; } ;;
    openfire) settings=(SERVER=openfire)
        account() { compose exec -T openfire openfirectl register "$1" "secret-$1" >/dev/null; }
        ready() { compose exec -T openfire openfirectl status 2>/dev/null | grep '^Openfire is running' >/dev/null; } ;;
    *) echo "tests/mail.sh: no server is called $SERVER"; exit 2 ;;
esac

# --- the rig: a CA, certificates, the zone
mkdir -p "$RIG_WORK/pki" "$RIG_WORK/peer" "$RIG_WORK/people"; chmod 0755 "$RIG_WORK" "$RIG_WORK/pki" "$RIG_WORK/peer"
P=$RIG_WORK/pki
openssl req -x509 -nodes -days 30 -newkey rsa:2048 -subj "/CN=mail rig CA" -addext basicConstraints=critical,CA:TRUE \
    -addext keyUsage=critical,keyCertSign,cRLSign -keyout "$P/ca.key" -out "$P/ca.pem" 2>/dev/null
cert() {    # cert FILE NAME...
    local f=$1; shift
    openssl req -nodes -newkey rsa:2048 -subj "/CN=$1" -addext "subjectAltName=$(printf 'DNS:%s\n' "$@" | paste -sd,)" -keyout "$P/$f.key" -out "$P/$f.csr" 2>/dev/null
    openssl x509 -req -days "${DAYS:-10}" -copy_extensions copy -in "$P/$f.csr" -CA "$P/ca.pem" -CAkey "$P/ca.key" -CAcreateserial -out "$P/$f.pem" 2>/dev/null
    chmod 0644 "$P/$f.key" "$P/$f.pem"
}
cert peer mail.peer.test; cp "$P/peer.pem" "$RIG_WORK/peer/fullchain.pem"; cp "$P/peer.key" "$RIG_WORK/peer/privkey.pem"
cert upload "upload.$DOMAIN"
"$ENGINE" run --rm --network none -v "$RIG_WORK:/k:z" --entrypoint postimeesd "$MAILHOST_IMAGE" dkim-keygen -o /k/peer-dkim.pem | tail -n 1 > "$RIG_WORK/peer-dkim.txt"
"$ENGINE" run --rm --network none -v "$RIG_WORK:/k:z" --entrypoint chmod "$MAILHOST_IMAGE" 0644 /k/peer-dkim.pem
# (who knows compose's service names: Podman at the network's own address, Docker inside each container)
case $("$ENGINE" --version) in [Dd]ocker*) export RIG_NEXT=127.0.0.11 ;; *) export RIG_NEXT=$RIG_NET.1 ;; esac
printf 'nameserver %s.2\noptions ndots:0\n' "$RIG_NET" > "$RIG_WORK/resolv.conf"
printf 'nameserver %s.2\noptions ndots:0\n' "$RIG_MAIL" > "$RIG_WORK/resolv-mail.conf"
{   echo "services:"; echo "  $SERVER:"; echo "    ports: !reset []"
    [ $SERVER != openfire ] || printf '    mem_limit: 1500m\n    cpus: 1.5\n'
    echo "    environment: {CERT_CHECK_EVERY: 3}"
    [ $SERVER = ejabberd ] || printf '  turn: {ports: !reset []}\n'; } > "$RIG_WORK/server.yaml"
# (with the mail side: the server's fixed address where the mail server asks it)
printf 'services:\n  %s:\n    networks:\n      signin: {ipv4_address: "%s.10"}\n' "$SERVER" "$RIG_SIGN" > "$RIG_WORK/signin.yaml"
printf 'services:\n  webmail:\n    ports: !reset []\n    environment: {WEBMAIL_CA: /etc/rig-ca.pem, WEBMAIL_HTTPS: "false"}\n    volumes: ["%s/ca.pem:/etc/rig-ca.pem:ro"]\nnetworks:\n  webmail-out: {internal: true}\n' "$P" > "$RIG_WORK/web.yaml"
rows() {    # the zone file's records as names.py reads them
    grep -v '^[;$]' "$1" | awk -v d="$DOMAIN" '$2 == "IN" { n = ($1 == "@") ? d : $1 "." d; t = $3; sub(/^[^ ]+ +IN +[A-Z]+ +/, ""); if (t == "TXT") gsub(/" *"|"/, ""); if (t != "AAAA") print n, t, $0 }'
}

# --- the deployment
apply() {   # apply DESCRIPTION SETTING...: make env, make up, and the server answers
    local d=$1; shift
    out=$(mk env IP=$IP "${settings[@]}" "${images[@]}" "$@" 2>&1) || { sed 's/^/      /' <<<"$out"; check "$d: make env" false; exit 1; }
    files
    upout=$(mk up 2>&1) || { sed 's/^/      /' <<<"$upout" | tail -20; check "$d: make up" false; exit 1; }
    check "$d" wait_for 240 ready
}
health() { "$ENGINE" exec "$(compose ps -q "$1")" "${@:2}" >/dev/null 2>&1; }
mailup() { health mailhost /usr/local/bin/health && health deltagram /usr/local/bin/deltagram-health; }
connected() { compose logs --no-color deltagram 2>/dev/null | grep -c "connected as $1.$DOMAIN" || true; }

on=(WITH_MAIL=1 WITH_WEBMAIL=1 WEBMAIL_NET=10.253.${RIG_NET##*.} MAIL_ADMIN=ann ENABLE_MAIL_FOR_STRANGERS=1)
mk env IP=$IP "${settings[@]}" "${images[@]}" "${on[@]}" >/dev/null 2>&1
cert server $(DOMAIN=$DOMAIN scripts/dns.sh certnames)
cat "$P/server.pem" "$P/ca.pem" "$P/server.key" > "$state/certs/server.pem"; chmod 0644 "$state/certs/server.pem"
# (the rig's CA is not a public one: a line added by hand)
echo "XMPP_CA=/etc/rig-ca.pem" >> "$state/mailhost/env"
mk dns IP=$RIG_MAIL.11 WITH_MAIL=1 > "$RIG_WORK/dns.txt"
{ rows "$RIG_WORK/dns.txt" | sed -E "s/^(upload\.$DOMAIN A) .*/\1 $RIG_NET.30/"
  echo "11.$(awk -F. '{print $3"."$2"."$1}' <<<"$RIG_MAIL").in-addr.arpa PTR $DOMAIN"
  echo "20.$(awk -F. '{print $3"."$2"."$1}' <<<"$RIG_MAIL").in-addr.arpa PTR mail.peer.test"
  echo "peer.test MX 10 mail.peer.test"; echo "mail.peer.test A $RIG_MAIL.20"; echo "peer.test TXT v=spf1 mx -all"
  echo "deltagram._domainkey.peer.test TXT $(cat "$RIG_WORK/peer-dkim.txt")"; } > "$RIG_WORK/zone"
apply "the deployment is up" "${on[@]}"
for u in ann bob; do account $u; done
check "the mail server and the gateway are healthy, by the checks compose runs" wait_for 180 mailup
check "the gateway is connected under both its names" wait_for 60 eval '[ "$(connected delta)" -ge 1 ] && [ "$(connected email)" -ge 1 ]'
peers() { wait_for 120 health peer /usr/local/bin/health || true; for u in carl dora; do echo "secret-$u" | compose exec -T peer adapter user-add $u@peer.test >/dev/null; done; }
peers
# after everything was down: peer.test's accounts are new, ann's and bob's programs sign in again, and dora is the one she was
people_back() { peers; people "ann, bob, dora = User('ann'), User('bob'), Core('dora', back=True); until(lambda: ann.up)" >/dev/null; }
A=ann@$DOMAIN B=bob@$DOMAIN
people "ann, bob = User('ann'), User('bob'); until(lambda: ann.up and bob.up)" >/dev/null


echo "--- mailboxes"
is "IMAP takes the XMPP password" yes "imap('$A', 'secret-ann')"
is "and not another one" no "imap('$A', 'secret-bob')"
is "nor a name nobody has" no "imap('nobody@$DOMAIN', 'secret-ann')"
is "POP3 too" yes "pop('$A', 'secret-ann')"
out=$("$ENGINE" exec "$(compose ps -q webmail)" bash -c 'exec 3<>/dev/tcp/127.0.0.1/8080; printf "GET / HTTP/1.0\r\nHost: x\r\n\r\n" >&3; cat <&3' 2>&1 | tr -d '\r\0' || true)
check "web mail shows its sign-in page" grep -q 'rcmloginuser' <<<"$out"

echo "--- ordinary mail with another domain"
is "a mail from peer.test is sent" sent "mail('carl@peer.test', 'secret-carl', '$A', 'letter-in', 'hello from carl')"
is "it is in the mailbox, SPF and DKIM looked at and passed" "*spf=pass*" "until(lambda: box('$A', 'secret-ann', 'letter-in'), 180)[0].lower()"
is "and shows in XMPP once, from his address at email.$DOMAIN" 1 "until(lambda: ann.has('hello from carl', at('carl@peer.test', 'email')))"
is "an answer from XMPP reaches his mailbox once" 1 "ann.say(at('carl@peer.test', 'email'), 'hello from ann by xmpp') and until(lambda: len([m for m in box('carl@peer.test', 'secret-carl', '') if 'hello from ann by xmpp' in m]))"
is "a mail from ann's mail program" sent "mail('$A', 'secret-ann', 'carl@peer.test', 'letter-out', 'hello from ann by mail')"
is "reaches him, and his server finds our DKIM signature good" "*dkim=pass*" "until(lambda: box('carl@peer.test', 'secret-carl', 'letter-out'))[0].lower()"
is "between two mailboxes of ours" 1 "mail('$A', 'secret-ann', '$B', 'letter-own', 'hello bob') == 'sent' and until(lambda: len(box('$B', 'secret-bob', 'letter-own')))"
is "mail for postmaster@ goes to MAIL_ADMIN" 1 "mail('carl@peer.test', 'secret-carl', 'postmaster@$DOMAIN', 'letter-pm', 'to the postmaster') == 'sent' and until(lambda: len(box('$A', 'secret-ann', 'letter-pm')))"
limit() { compose exec -T mailhost adapter usage "$1@$DOMAIN" 2>/dev/null | sed -n 's/.*"limit": \([0-9]*\).*/\1/p'; }
check "nobody named a size: a mailbox holds 1 GiB" eval '[ "$(limit bob)" = 1073741824 ]'
q() { COMPOSE="$COMPOSE" ENGINE="$ENGINE" scripts/quota.sh "$DOMAIN" "$@"; }
out=$(q set bob messages 5G 2>&1) || true
check "quota.sh for one person: his mailbox follows, while it runs, and ann's stays" wait_for 20 eval '[ "$(limit bob)" = 5368709120 ] && [ "$(limit ann)" = 1073741824 ]'
q set bob messages unlimited >/dev/null 2>&1 || true
check "  unlimited" wait_for 20 eval '[ "$(limit bob)" = 0 ]'
q reset bob messages --yes >/dev/null 2>&1 || true
check "  and taken back" wait_for 20 eval '[ "$(limit bob)" = 1073741824 ]'
is "nobody sends through us without signing in" "5*" "relay('$DOMAIN', 'x@peer.test', 'y@elsewhere.test')"
is "ann cannot send as bob" "refused*" "forge('$A', 'secret-ann', '$B', 'carl@peer.test')"

echo "--- Delta Chat"
people "dora = Core('dora')" >/dev/null
is "the gateway gives ann an invite" 1 "ann.say('delta.$DOMAIN', 'invite') and until(lambda: ann.has('i.delta.chat', 'delta.$DOMAIN'))"
people "ann.say('delta.$DOMAIN', dora.a.get_qr_code())" >/dev/null
is "dora's invite, sent to the gateway by a client that knows nothing of it, joins the two" true "until(lambda: dora.chat('$A') is not None and ann.has('dora'), 120) and True"
is "a message from ann" 1 "ann.say(at('dora@peer.test'), 'hello dora') and until(lambda: dora.has('hello dora'), 120)"
is "and from dora" 1 "dora.chat('$A').accept(); dora.chat('$A').send_text('hello ann'); until(lambda: ann.has('hello ann', at('dora@peer.test')), 120)"
is "it is encrypted on its way" "*ncrypt*" "[m.get_info() for c, m, s in dora.messages() if s.text == 'hello dora'][0]"
people "open('/tmp/up.bin', 'wb').write(blob(300000)); dora.chat('$A').send_file('/tmp/up.bin')" >/dev/null
is "a file of 300 kB from dora, whole, through the server's uploads" true "until(lambda: any(u.startswith('https://') and fetch(u) == digest(blob(300000)) for _, f, _, u in ann.got if f.startswith(at('dora@peer.test'))), 120)"
is "and one of 250 kB from ann" true "ann.say(at('dora@peer.test'), ann.upload(blob(250000)), oob=True) and until(lambda: dora.file(250000), 120) == digest(blob(250000))"
people "g = dora.a.create_group('trio'); g.add_contact(dora.chat('$A').get_contacts()[0]); g.send_text('hello group')" >/dev/null
is "what is said in a group of dora's reaches ann, whose client has no key of its own, in the chat with dora" 1 "until(lambda: ann.has('hello group', at('dora@peer.test')), 120)"
is "an answer there goes to dora alone, and not into the group" "[1, 0]" "ann.say(at('dora@peer.test'), 'to dora alone') and until(lambda: dora.has('to dora alone'), 120); [dora.has('to dora alone'), sum(1 for m in g.get_messages() if m.get_snapshot().text == 'to dora alone')]"

echo "--- started again, one container after the other, with mail under way"
again() {   # again LABEL SERVICE: three messages to ann while it is away, three from ann just before
    local l=$1 s=$2
    people "until(lambda: ann.up); [ann.say(at('dora@peer.test'), '$l-out-%d.' % i) for i in range(3)]" >/dev/null
    is "$l: what ann wrote before is with dora once" "[1, 1, 1]" "until(lambda: all(dora.has('$l-out-%d.' % i) for i in range(3)), 180); [dora.has('$l-out-%d.' % i) for i in range(3)]"
    compose stop "$s" >/dev/null 2>&1
    people "[dora.chat('$A').send_text('$l-in-%d.' % i) for i in range(3)]" >/dev/null
    compose start "$s" >/dev/null 2>&1
    check "$l: the server answers" wait_for 240 ready
    check "$l: the mail server and the gateway are healthy again" wait_for 180 mailup
    is "$l: what dora wrote meanwhile comes to ann once" "[1, 1, 1]" "until(lambda: ann.up and all(ann.came('$l-in-%d.' % i) for i in range(3)), 420); time.sleep(5); [ann.came('$l-in-%d.' % i) for i in range(3)]"
    echo "      of these, before her client was back, so out of the archive: $(people "sum(1 for i in range(3) if not ann.has('$l-in-%d.' % i))")"
    # (Openfire takes the gateways' connections before its archive's plugin is loaded: what comes in those seconds is
    # delivered and not archived)
    if [ "$s" = openfire ]; then echo "      in the archive: $(people "[ann.archived('$l-in-%d.' % i) for i in range(3)]") (Openfire may miss those of its first seconds)"
    else is "$l: and is in her archive once" "[1, 1, 1]" "until(lambda: all(ann.archived('$l-in-%d.' % i) for i in range(3)), 60); [ann.archived('$l-in-%d.' % i) for i in range(3)]"; fi
    is "$l: and a message each way passes" "[1, 1]" "ann.say(at('dora@peer.test'), '$l-after'); dora.chat('$A').send_text('$l-then'); until(lambda: dora.has('$l-after') and ann.archived('$l-then'), 180); [dora.has('$l-after'), ann.archived('$l-then')]"
}
again "the XMPP server" $SERVER
again "the gateway" deltagram
again "the mail server" mailhost
is "the mailbox has each of dora's mails, and the letters are there" 1 "len(box('$A', 'secret-ann', 'letter-in'))"
for s in $SERVER mailhost deltagram mailhost-tls; do     # as a crash does it: nobody starts them again but the engine
    as_root kill -9 "$("$ENGINE" inspect -f '{{.State.Pid}}' "$(compose ps -q $s)")"; sleep 3
    check "$s killed: it comes back alone, all healthy" wait_for 240 eval 'ready && mailup'
done
is "after all that a message each way passes" "[1, 1]" "ann.say(at('dora@peer.test'), 'after the kill'); dora.chat('$A').send_text('and then'); until(lambda: dora.has('after the kill') and ann.archived('and then'), 180); [dora.has('after the kill'), ann.archived('and then')]"

echo "--- without the internet: no name server answers the mail side"
echo "$RIG_NET.30 $RIG_MAIL.30 $RIG_MAIL.20" > "$RIG_WORK/dead"       # (the people and peer.test are asked nothing of it)
lan() {     # lan LABEL N
    is "$1: ann signs in to her mail within 15 seconds" '["yes", true]' "t = time.time(); r = imap('$A', 'secret-ann'); [r, time.time() - t < 15]"
    is "$1: her mail to bob is in his mailbox within a minute" 1 "mail('$A', 'secret-ann', '$B', 'letter-lan-$2', 'hello in the house') == 'sent' and until(lambda: len(box('$B', 'secret-bob', 'letter-lan-$2')), 60)"
    is "$1: and her message in his chat" 1 "ann.say('$B', 'house-$2') and until(lambda: bob.has('house-$2'), 30)"
}
lan "running on" 1
people "ann.say(at('dora@peer.test'), 'written without a name server')" >/dev/null
compose stop deltagram mailhost >/dev/null 2>&1; compose start mailhost deltagram >/dev/null 2>&1
check "both started again so: healthy" wait_for 240 mailup
lan "started so" 2
rm "$RIG_WORK/dead"
is "the name server is back: what ann wrote to dora meanwhile arrives, once" 1 "until(lambda: dora.has('written without a name server'), 900)"

echo "--- a stranger guesses passwords over IMAP"
stranger() {    # stranger NAME USER COUNT [RIGHT]: from an address of his own (AT=: this one)
    "$ENGINE" run --rm ${AT:+--ip "$AT"} --name "$COMPOSE_PROJECT_NAME-$1" --hostname "$1" --network "${COMPOSE_PROJECT_NAME}_mail" -v "$here/mail:/t:ro,z" -v "$P:/pki:ro,z" \
        -v "$RIG_WORK/resolv-mail.conf:/etc/resolv.conf:ro,z" "$RIG_TOOLS" python3 /t/people.py guess "$DOMAIN" "${@:2}" 2>&1
}
# (the mail server was started again just now, and remembers nobody's places: she signs in once first)
is "ann signs in" yes "imap('$A', 'secret-ann')"
out=$(stranger guess1 $A 12 secret-ann)
check "twelve wrong passwords for ann, then the right one: his address is held off" eval 'grep -q "^then the right one: no" <<<"$out"'
for n in 2 3 4; do stranger guess$n $A 11 >/dev/null; done
is "after 45 wrong tries from four addresses ann still signs in to her mail where she always does" yes "imap('$A', 'secret-ann')"
is "and to chat" true "x.Session(SERVER, 5223, '$A', 'secret-ann').s.close() is None"
# (Openfire shuts an address out after a hundred wrong tries at any names, and all of these come from the mail server's)
for n in $(seq 11); do stranger many$n nobody$n@$DOMAIN 10 >/dev/null & done; wait
# (a fixed address: Docker gives the next container one that a guesser has just left)
out=$(AT=$RIG_MAIL.40 stranger bobnew $B 0 secret-bob); tail -n 1 <<<"$out" | cut -c1-200 | sed 's/^/      /'
check "110 wrong tries from eleven addresses, and bob signs in to his mail from an address of his own" grep -q "right one: yes" <<<"$out"

echo "--- what the mail server's container can reach"
open=$("$ENGINE" exec "$(compose ps -q mailhost)" bash -c 'for p in 25 80 443 1883 4369 4370 5222 5223 5269 5280 5281 5347 5348 5350 5351 5352 5443 5444 5445 5432 7070 7443 7777 9090 9091; do (exec 3<>/dev/tcp/'$SERVER'/$p) 2>/dev/null && printf "%s " $p; done; true' 2>/dev/null)
echo "      of $SERVER: $open"
db=$("$ENGINE" inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$(compose ps -q postgres)")
check "not the database (${db% })" eval '! "$ENGINE" exec "$(compose ps -q mailhost)" timeout 5 bash -c "exec 3<>/dev/tcp/${db%% *}/5432" 2>/dev/null'
check "and not the admin API's or the console's port of the server (5280, 5281, 9090)" eval '! grep -qwE "5280|5281|9090" <<<"$open"'

caps=$("$ENGINE" exec "$(compose ps -q mailhost)" sed -n 's/^CapBnd:[[:space:]]*0*//p' /proc/1/status)
check "it has nine capabilities and no more ($caps)" [ "$caps" = 404fb ]
# (the rig's networks have no way out at all, which closes them by itself: the option is tried on a network of its own, from a stranger's)
apart() {
    local p=$COMPOSE_PROJECT_NAME-apart rc=0
    [ "$(grep -c "driver_opts: {isolate: strict}" compose/deltagram.yaml compose/webmail.yaml | cut -d: -f2 | xargs)" = "1 1" ] || return 1
    printf 'services:\n  x: {image: "%s", init: true, command: [python3, -m, http.server, "8000"], networks: [n]}\nnetworks:\n  n: {driver_opts: {isolate: strict}}\n' "$RIG_TOOLS" > "$RIG_WORK/apart.yaml"
    env -u COMPOSE_FILE COMPOSE_PROJECT_NAME=$p $COMPOSE -f "$RIG_WORK/apart.yaml" up -d >/dev/null 2>&1
    "$ENGINE" network create $p-stranger >/dev/null
    local x; x=$("$ENGINE" inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' $p-x-1)
    local try="import socket, time; time.sleep(2); socket.create_connection(('$x', 8000), 3); print('reached')"
    # it answers its own network, and nobody of the other
    [ "$("$ENGINE" run --rm --network ${p}_n "$RIG_TOOLS" python3 -c "$try" 2>/dev/null)" = reached ] || rc=1
    [ "$("$ENGINE" run --rm --network $p-stranger "$RIG_TOOLS" python3 -c "$try" 2>/dev/null)" != reached ] || rc=1
    env -u COMPOSE_FILE COMPOSE_PROJECT_NAME=$p $COMPOSE -f "$RIG_WORK/apart.yaml" down -t 0 >/dev/null 2>&1
    "$ENGINE" network rm $p-stranger >/dev/null 2>&1 || true
    return $rc
}
check "a network made as its own and web mail's are is closed towards the host's others on Podman too" apart

echo "--- no foreign service is asked"
# (names.py prints who asked for what; .30 is the people, with Delta Chat's own core)
asked() { compose logs --no-color names 2>/dev/null | awk 'NF > 1 && $(NF-1) ~ /^[0-9.]+$/ && $(NF-1) !~ /\.30$/ { print $NF }' | sort -u; }
check "the mail server and the gateway asked the DNS (peer.test's records are there)" eval 'asked | grep -x peer.test >/dev/null'
strange() { asked | grep -vE '(^|\.)(test|in-addr\.arpa|ip6\.arpa)$' || true; }
strange | sed 's/^/      /'
check "and for no name but the two domains' own: no block list, nobody else" [ -z "$(strange)" ]

echo "--- make check asks who has the names that speak for the domain"
[ $SERVER != ejabberd ] || compose exec -T ejabberd ejabberdctl register admin "$DOMAIN" secret-admin >/dev/null
out=$(DOMAIN=$DOMAIN IP=$RIG_MAIL.11 ENGINE="$ENGINE" DNSQ=false PROBE=false scripts/dns.sh check 2>&1 || true)
if [ $SERVER = prosody ]; then check "none is there" grep -q "^ok .*admin@, webmaster@ and the like" <<<"$out"
else check "admin is there, and is named" grep -q "^-- .*accounts: admin " <<<"$out"; fi
grep 'admin' <<<"$out" | cut -c1-200 | sed 's/^/      /' || true

echo "--- a renewed certificate"
was=$(openssl x509 -in "$P/server.pem" -noout -serial)
DAYS=60 cert server $(DOMAIN=$DOMAIN scripts/dns.sh certnames)
cat "$P/server.pem" "$P/ca.pem" "$P/server.key" > "$state/certs/server.pem.new"; mv "$state/certs/server.pem.new" "$state/certs/server.pem"; chmod 0644 "$state/certs/server.pem"
new=$(openssl x509 -in "$P/server.pem" -noout -serial)
hascert() { [ "$("$ENGINE" exec "$(compose ps -q mailhost)" cat /etc/mailhost/tls/fullchain.pem 2>/dev/null | openssl x509 -noout -serial 2>/dev/null)" = "$new" ]; }
check "it reaches the mail server's container (which looks for one every hour)" eval '[ "$was" != "$new" ] && wait_for 90 hascert'

echo "--- the backup and the restore of docs/update-backup.md, by its own lines"
block() { awk -v n="$1" '/^ *```sh/ { b++; i = 1; next } /^ *```/ { i = 0 } i && b == n' docs/update-backup.md | sed "s/^D=.*/D=$DOMAIN/; /^B=backup\/2/d; /^V=uploads/d; s#docker.io/library/python:3-slim#$PYTHON_IMAGE#"; }
nth() { awk -v w="$1" '/^ *```sh/ { b++; i = 1; next } /^ *```/ { i = 0 } i && index($0, w) { print b; exit }' docs/update-backup.md; }
is "before it: ann's mails" 1 "len(box('$A', 'secret-ann', 'letter-in'))"
{ block "$(nth 'P=$(sed')"; block "$(nth 'THE BACKUP IS WHOLE')"; echo 'echo "B=$B"'; } > "$RIG_WORK/backup.sh"
out=$(bash "$RIG_WORK/backup.sh" 2>&1 || true); BK=$(sed -n 's/^B=//p' <<<"$out")
grep ' files$\|WHOLE\|rror' <<<"$out" | sed 's/^/      /' || true
check "the backup says it is whole, with the gateway's store, the queue and the mailboxes in it" eval 'grep -q "THE BACKUP IS WHOLE" <<<"$out" && [ -s "$BK/deltagram.tar" ] && [ -s "$BK/mailqueue.tar" ] && [ -s "$BK/mailboxes.tar" ]'
list=$("$ENGINE" run --rm -v "$PWD/$BK:/b:ro,z" "$PYTHON_IMAGE" tar -tf /b/state.tar 2>&1) && r=0 || r=$?
check "and the master key, in the state" grep -qx ./deltagram/key <<<"$list"
grep -qx ./deltagram/key <<<"$list" || printf '%s\n' "$list" | sed "s/^/      exit $r: /"
if grep -q "THE BACKUP IS WHOLE" <<<"$out"; then
    compose down -v >/dev/null 2>&1; wipe "$state"
    { echo "B=$BK"; block "$(nth 'mkdir -p state/$D')"; block "$(nth 'P=$(sed')"; block "$(nth 'IS RESTORED from')"
      echo 'V=$(cd $B && ls *.tar | sed "s/\.tar$//" | grep -vx state)'; block "$(nth 'v IS RESTORED')"; } > "$RIG_WORK/restore.sh"
    out=$(bash "$RIG_WORK/restore.sh" 2>&1 || true)
    grep 'RESTORED\|rror' <<<"$out" | sed 's/^/      /' | head -20 || true
    check "everything lost, volumes and state, and restored: the server answers" wait_for 240 ready
    check "  the mail side is healthy" wait_for 240 mailup
    is "  ann's mailbox is as it was" 1 "until(lambda: len(box('$A', 'secret-ann', 'letter-in')))"
    people_back
    is "  the gateway still holds her key: dora's next message is read, and ann's by dora" "[1, 1]" "until(lambda: ann.up); dora.chat('$A').send_text('after the restore'); ann.say(at('dora@peer.test'), 'and back'); until(lambda: ann.has('after the restore') and dora.has('and back'), 300); [ann.has('after the restore'), dora.has('and back')]"
    wipe "$BK"
fi

echo "--- off, and on again"
apply "WITH_MAIL=0: the server answers" WITH_MAIL=0
left=$(compose ps -a --format '{{.Service}}' 2>/dev/null | sort -u | xargs)
check "nothing of the mail side runs ($left)" eval '! grep -qE "mail|deltagram|webmail" <<<"$left"'
{ block "$(nth 'P=$(sed')"; block "$(nth 'THE BACKUP IS WHOLE')" | grep '^  V='; echo 'echo $V'; } > "$RIG_WORK/volumes.sh"
out=$(bash "$RIG_WORK/volumes.sh" 2>&1 || true)
check "a backup taken now has the mail side's volumes all the same ($(xargs <<<"$out"))" eval 'for v in deltagram mailboxes mailqueue; do grep -qw $v <<<"$out" || exit 1; done'
apply "WITH_MAIL=1 again" "${on[@]}"
check "the mail side is healthy" wait_for 240 mailup
# (Openfire answers nobody who writes to a gateway that is not connected yet)
wait_for 60 eval '[ "$(connected delta)" -ge 1 ]' || true
people_back
is "ann's mailbox is still there" 1 "until(lambda: len(box('$A', 'secret-ann', 'letter-in')))"
is "and dora, a message each way" "[1, 1]" "dora.chat('$A').send_text('still there'); ann.say(at('dora@peer.test'), 'and so am I'); until(lambda: ann.has('still there') and dora.has('and so am I'), 300); [ann.has('still there'), dora.has('and so am I')]"

echo "--- the logs"
compose logs --no-color > "$RIG_WORK/logs.txt" 2>&1 || true
check "no password and no component secret is in them" eval '! grep -qE "secret-(ann|bob)|$(sed -n "s/^\(PLAIN_\)\{0,1\}COMPONENT_SECRET=//p" "$state/deltagram/env" | paste -sd"|")" "$RIG_WORK/logs.txt"'
[ -z "${LOG:-}" ] || cp "$RIG_WORK/logs.txt" "$LOG"
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
