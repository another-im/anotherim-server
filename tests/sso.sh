#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# One sign-on, live: a deployment as an operator makes it, a browser that
# signs in at the provider's own pages, chat by ordinary SCRAM. Every network
# is closed: what passes here needs no internet.
#
#   tests/sso.sh [ejabberd|prosody|openfire] [keycloak|ldap|dex|names|disk|mail]     `make test-sso`
#
# IMAGE, APUSHD_IMAGE, SSO_IMAGE (make image-sso); MAILHOST_IMAGE, the mail
# side's server, for the mail rows of the first way (five minutes more); LDAP_IMAGE (podman build
# tests/sso/ldap) for the last two, DEX_IMAGE for the last. KEEP=1 leaves it up. LANE.
#
# keycloak   our own Keycloak: the first visit makes the account; chat with
#            its password; the same on a second visit; no registering and no
#            password change in a client; an account that was there, linked
#            by the code in chat; a new password; reserved names; the way
#            back a second time, another client's code; renamed, and made
#            anew under the old name; disabled: a session that is open, its
#            token and a new sign-in, and let back in; the operator's off and
#            on; many at once; Keycloak away; the connector killed; the
#            server killed; the key turned; AUTHENTICATION=local and back; the backup of
#            docs/update-backup.md and the restore.
# ldap       people from an OpenLDAP: the company's password; the directory
#            away shuts nobody; an entry out of it shuts; back in it: the same person.
# dex        AUTHENTICATION=oidc with a Dex and the same directory behind it, which does
#            not say who has left (500 invalid_request for one, and for all
#            while the directory is away): the same rows.
# names      the same Dex, whose identifiers are made of people's names (idAttr uid): who
#            is given the name of somebody deleted does not get the account,
#            shut or not, until the operator says so.
# disk       AUTHENTICATION=keycloak and WITH_NEXTCLOUD=1 (NEXTCLOUD_SIGNIN_IMAGE): the button on
#            Nextcloud's page signs in without a password, WebDAV with the
#            page's; a person who has left is out of a browser that is open
#            and of a device's own password, and back in when let in again;
#            another browser's state, and no state, are no way in.
# mail       AUTHENTICATION=keycloak and WITH_DELTAGRAM=yes (DELTAGRAM_IMAGE, MAILHOST_IMAGE): the
#            mail server asks the connector who is shut. The page's password for
#            the mailbox and for sending; who is shut, or has a new password, is
#            out of a mail program that is open; the connector away puts nobody out.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-ejabberd} WITH=${2:-keycloak}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
D=sso-$SERVER.test IP=192.0.2.90
project anotherim-sso-$SERVER-$WITH
state=$root/state/$D
cd "$root"; mkdir -p state
export RIG=$root/state/.rig-$D LDAP_IMAGE DEX_IMAGE
LDAP_IMAGE=${LDAP_IMAGE:-localhost/sso-ldap:test} DEX_IMAGE=${DEX_IMAGE:-ghcr.io/dexidp/dex:v2.45.1}     # (2.46.1's token endpoint hangs from the first refresh on, with its stores in memory and in SQLite)
P=$COMPOSE_PROJECT_NAME
mk() { make --no-print-directory -s "$@" DOMAIN=$D COMPOSE="$COMPOSE" ENGINE="$ENGINE" 2>&1; }
menv() { mk env IP=$IP SERVER=$SERVER IMAGE="${IMAGE:?}" APUSHD_IMAGE="${APUSHD_IMAGE:?}" "$@"; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
ctl() { COMPOSE="$COMPOSE" ENGINE="$ENGINE" components/sso/ctl.sh "$D" "$@" 2>&1; }
id() { compose ps -aq "$1"; }
wipe() { local d; for d in "$state" "$RIG"; do [ ! -e "$d" ] || rm -rf "$d" 2>/dev/null || "$ENGINE" unshare rm -rf "$d"; done; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: project $P, $state, $RIG"; return; fi
    [ ! -f "$state/compose.env" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    wipe
}
project_free
on_exit cleanup
trap 'echo "FAIL  tests/sso.sh ended at line $LINENO"' ERR
wipe; mkdir -p "$RIG"

# --- the rig's CA, the proxy's certificate and the directory's
(cd "$RIG"
 openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj "/CN=the company's CA" -addext keyUsage=critical,keyCertSign -keyout ca.key -out ca.pem
 cert() { local f=$1; shift
     openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$1" -keyout $f.key -out $f.csr
     openssl x509 -req -in $f.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 30 -out $f.pem \
         -extfile <(echo "subjectAltName=$(printf 'DNS:%s\n' "$@" | paste -sd,)"; echo "authorityKeyIdentifier=keyid"); }
 cert proxy sso.$D id.$D cloud.$D corp.$D; cert ldap ldap.$D; cert server $D conference.$D mail.$D
 echo reader-pw > ldap-secret; echo dex-client-secret > dex-secret
 cat > dex.yaml <<DEX
issuer: https://corp.$D/dex
storage: {type: memory}
web: {http: 0.0.0.0:5556}
oauth2: {skipApprovalScreen: true}
staticClients:
  - {id: chat, name: chat, secret: dex-client-secret, redirectURIs: ["https://sso.$D/back"]}
connectors:
  - type: ldap
    id: ldap
    name: directory
    config:
      host: ldap.$D:636
      rootCA: /rig/ca.pem
      bindDN: cn=reader,dc=corp,dc=test
      bindPW: reader-pw
      userSearch: {baseDN: "ou=people,dc=corp,dc=test", username: uid, idAttr: $([ "$WITH" = names ] && echo uid || echo entryUUID), emailAttr: mail, nameAttr: cn, preferredUsernameAttr: uid}
DEX
 chmod 0644 *) 2>/dev/null

case $SERVER in
ejabberd)
    printf '%s\n' 'services:' '  ejabberd: {ports: !reset [], cpus: 2}' > "$RIG/server.yaml"; overlay=$RIG/server.yaml
    account() { compose exec -T ejabberd ejabberdctl register "$1" $D "$2" >/dev/null; }
    exists() { local l; l=$(compose exec -T ejabberd ejabberdctl registered_users $D) && grep -qx "$1" <<<"$l"; }
    ready() { compose exec -T ejabberd ejabberdctl status >/dev/null 2>&1; } ;;
prosody)
    overlay=tests/compose.prosody.yaml
    account() { compose exec -T prosody prosodyctl shell user create "$1@$D" "$2" >/dev/null; }
    exists() { local l; l=$(compose exec -T prosody prosodyctl shell user list $D) && grep -qw "$1" <<<"$l"; }
    ready() { grep -q "$D" <<<"$(compose exec -T prosody prosodyctl shell host list 2>/dev/null)"; } ;;
openfire)
    overlay=tests/compose.openfire.yaml
    account() { compose exec -T openfire openfirectl register "$1" "$2" >/dev/null; }
    exists() { local l; l=$(compose exec -T openfire openfirectl users) && grep -qw "$1" <<<"$l"; }
    ready() { compose exec -T openfire openfirectl status >/dev/null 2>&1; } ;;
*) echo "tests/sso.sh: no server is called $SERVER"; exit 2 ;;
esac
# (closed with AUTHENTICATION=local too: a network that is made anew leaves behind who was in it)
printf 'networks:\n  default: {internal: true}\n' > "$RIG/net.yaml"; overlay=$overlay:$RIG/net.yaml
printf '%s\n' 'services:' '  nextcloud: {ports: !reset [], cpus: 2}' 'networks:' '  nextcloud: {internal: true}' > "$RIG/disk.yaml"
files() {   # compose's files for the deployment as it is
    COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$overlay
    case $COMPOSE_FILE in *components/sso/compose.yaml*) COMPOSE_FILE=$COMPOSE_FILE:tests/sso/compose.yaml ;; esac
    case $COMPOSE_FILE in *compose.keycloak.yaml*) COMPOSE_FILE=$COMPOSE_FILE:tests/sso/compose.keycloak.yaml ;; esac
    case $COMPOSE_FILE:$WITH in *tests/sso/compose.yaml*:ldap) COMPOSE_FILE=$COMPOSE_FILE:tests/sso/compose.ldap.yaml ;;
        *tests/sso/compose.yaml*:dex | *tests/sso/compose.yaml*:names) COMPOSE_FILE=$COMPOSE_FILE:tests/sso/compose.ldap.yaml:tests/sso/compose.dex.yaml ;; esac
    case $WITH in disk) # (without one sign-on the rig's proxy is not there either)
            case $COMPOSE_FILE in *tests/sso/compose.yaml*) COMPOSE_FILE=$COMPOSE_FILE:tests/sso/compose.disk.yaml ;; *) COMPOSE_FILE=$COMPOSE_FILE:$RIG/disk.yaml ;; esac ;;
        mail) COMPOSE_FILE=$COMPOSE_FILE:tests/sso/compose.mailhost.yaml ;; esac
    export COMPOSE_FILE
}
up() { files; mk up > "$RIG/up.log" || { echo "make up failed"; tail -20 "$RIG/up.log"; compose ps -a; exit 1; }; }
c() { local cmd=$1; shift; timeout 120 "$ENGINE" run --rm --network "container:$(id $SERVER)" -v "$here/xmpp-client.py:/c.py:ro,z" "$PYTHON_IMAGE" python3 /c.py "$cmd" localhost 5223 "$@" 2>&1 || true; }
browse() { local cmd=$1; shift; "$ENGINE" run --rm --network "${P}_rig" -v "$here/sso/browser.py:/b.py:ro,z" -v "$RIG:/rig:ro,z" "$PYTHON_IMAGE" python3 /b.py "$cmd" $D "$@" 2>&1 || true; }
of() { python3 -c 'import json,sys
try: print(json.loads(sys.argv[2]).get(sys.argv[1], ""))
except ValueError: pass' "$1" "$(tail -n 1 <<<"$2")"; }
opens() { c mechs "$1@$D" "$2" SCRAM-SHA-256 | grep '^sasl SCRAM-SHA-256: accepted' >/dev/null; }
closed() { ! opens "$@"; }
realm() { [ "$("$ENGINE" inspect -f '{{.State.Status}} {{.State.ExitCode}}' "$(id keycloak-setup)" 2>/dev/null)" = "exited 0" ]; }    # (not by its log: journald drops lines under load)
told() { grep -q '"xmpp":true' <<<"$(ctl status)"; }
listed() { ctl list | grep -E "^$1 +$2" >/dev/null; }    # listed NAME WORDS
show() { sed 's/^/      /' <<<"$1" | cut -c1-400; }

menv REGISTRATION_VIA=invite,captcha CAPTCHA_DIFFICULTY=1 >/dev/null     # (one sign-on must shut it)
# (by the rig's CA: our library takes no self-signed one)
mkdir -p "$state/certs"; cat "$RIG/server.pem" "$RIG/server.key" > "$state/certs/server.pem"; chmod 0644 "$state/certs/server.pem"
directory=(AUTHENTICATION=keycloak LDAP_URL=ldap://ldap.$D LDAP_KIND=other "LDAP_BASE=ou=people,dc=corp,dc=test" "LDAP_BIND=cn=reader,dc=corp,dc=test" LDAP_SECRET_FILE="$RIG/ldap-secret")
case $WITH in
keycloak) settings=(AUTHENTICATION=keycloak) ;;
disk) settings=(AUTHENTICATION=keycloak WITH_NEXTCLOUD=1 NEXTCLOUD_SIGNIN_IMAGE="${NEXTCLOUD_SIGNIN_IMAGE:?}" NEXTCLOUD_KEEP_FREE=1G) ;;
mail) settings=(AUTHENTICATION=keycloak WITH_DELTAGRAM=yes MAIL_ADMIN=admin DELTAGRAM_IMAGE="${DELTAGRAM_IMAGE:?}" MAILHOST_IMAGE="${MAILHOST_IMAGE:?}") ;;
ldap) settings=("${directory[@]}") ;;
dex | names) settings=(AUTHENTICATION=oidc OIDC_ISSUER=https://corp.$D/dex OIDC_CLIENT_ID=chat OIDC_CLIENT_SECRET_FILE="$RIG/dex-secret") ;;
esac
out=$(menv "${settings[@]}" SSO_IMAGE="${SSO_IMAGE:?}" TLS_CA_BUNDLE="$RIG/ca.pem"); show "$out"
[ "$WITH" != mail ] || echo XMPP_CA=/etc/rig-ca.pem >> "$state/mailhost/env"
t=$SECONDS
up
check "the connector is connected to $SERVER" wait_for 240 told
[ "$WITH" = dex ] || [ "$WITH" = names ] || check "Keycloak has its realm" wait_for 300 realm
echo "      from make up to here: $((SECONDS - t)) s"
nets=$("$ENGINE" network ls --filter "label=com.docker.compose.project=$P" --format '{{.Name}}')
open=$(for n in $nets; do [ "$("$ENGINE" network inspect -f '{{.Internal}}' "$n")" = true ] || echo "$n"; done)
check "every network is closed${open:+ (not $open)}" [ -z "$open" ]

dir() { compose exec -T ldap "$@"; }
# entry NAME SURNAME PASSWORD, no_entry NAME...: people of the directory
entry() { printf '%s\n' "dn: uid=$1,ou=people,dc=corp,dc=test" 'objectClass: inetOrgPerson' "uid: $1" "cn: $1 $2" "givenName: $1" "sn: $2" "mail: $1@corp.test" "userPassword: $3" |
    compose exec -T ldap sh -c 'LDAPTLS_REQCERT=never ldapadd -x -D cn=root,dc=corp,dc=test -w rootpw -H ldaps://localhost' >/dev/null; }
no_entry() { local n; for n; do dir sh -c "LDAPTLS_REQCERT=never ldapdelete -x -D cn=root,dc=corp,dc=test -w rootpw -H ldaps://localhost uid=$n,ou=people,dc=corp,dc=test"; done; }

if [ "$WITH" = names ]; then
    entry zoe First zoe-pw; entry yan First yan-pw
    for u in lea max eva zoe yan; do browse visit $u $u-pw > "$RIG/$u.out"; done
    own() { of password "$(cat "$RIG/$1.out")"; }
    five() { local u; for u in lea max eva zoe yan; do [ -n "$(own $u)" ] || { echo "      not $u"; return 1; }; done; }
    check "five people have accounts" five
    check "the connector's log says that these identifiers are made of names" eval 'compose logs sso 2>&1 | grep "made of the name" >/dev/null'
    no_entry max; check "max is deleted: shut" wait_for 150 listed max "shut by the provider"
    entry max Other other-pw; sleep 5; out=$(browse visit max other-pw); show "$out"
    check "another max does not get the account" eval '[ -z "$(of password "$out")" ] && closed max "$(own max)"'
    sleep 30; check "nor does it open by itself, though the provider says yes to the name" listed max "shut by the provider"
    ctl on max; sleep 25; out=$(browse visit max other-pw)
    check "the operator opens it: it is not shut for the token of before, and max comes" eval '[ "$(of address "$out")" = "max@$D" ] && listed max open'
    no_entry eva zoe yan
    check "three of five deleted at once: nobody is shut for it, and it is said" eval 'wait_for 150 eval "grep -q believe <<<\"\$(ctl status)\"" && opens zoe "$(own zoe)"'
    entry zoe Other other-pw; sleep 25; out=$(browse visit zoe other-pw); show "$out"
    check "another zoe does not get the account that was not shut" [ -z "$(of password "$out")" ]
    check "whose chat goes on until the operator decides" opens zoe "$(own zoe)"
    check "and the list says so" listed zoe "open, but was refused"
    check "lea is none the worse" [ "$(of password "$(browse visit lea lea-pw)")" = "$(own lea)" ]
    [ $SERVER != ejabberd ] || hooks_whole compose exec -T ejabberd
    [ $fail = 0 ] && echo "all checks pass" || { echo "some checks FAILED"; show "$(ctl list)"; compose logs --tail 40 sso 2>&1 | cut -c1-300; }
    exit $fail
fi

if [ "$WITH" = ldap ] || [ "$WITH" = dex ]; then
    out=$(browse visit lea lea-pw); pw=$(of password "$out"); show "$out"
    check "lea signs in with the company's password: an account" eval '[ "$(of address "$out")" = "lea@$D" ] && [ -n "$pw" ]'
    check "and chats with the password of the page" opens lea "$pw"
    check "a wrong password is no way in" eval '[ -z "$(of password "$(browse visit lea nonsense)")" ]'
    for _ in 1 2 3 4; do browse visit lea nonsense >/dev/null & done; wait
    out=$(ctl check); check "somebody guesses at her password: her account is not shut for it" eval 'grep -q "\"shut\":0" <<<"$out" && opens lea "$pw"'
    [ "$WITH" != ldap ] || sleep 65       # Keycloak lets nobody in by that name for a minute
    out=$(browse visit lea lea-pw); check "the same password at the next visit" [ "$(of password "$out")" = "$pw" ]
    pm=$(of password "$(browse visit max max-pw)"); pe=$(of password "$(browse visit eva eva-pw)")
    check "max and eva too" eval '[ -n "$pm" ] && [ -n "$pe" ]'
    out=$(ctl check); check "all are asked about without trouble" grep -q '"trouble":""' <<<"$out"; show "$out"

    compose stop -t 2 ldap >/dev/null 2>&1; sleep 75      # past what Keycloak remembers of a person
    out=$(ctl check); show "$out"
    check "the directory away: trouble is said" eval '! grep -q "\"trouble\":\"\"" <<<"$out"'
    sleep 25
    check "and nobody is shut" eval 'grep -q "\"shut\":0" <<<"$(ctl status)" && opens lea "$pw"'
    [ "$WITH" = dex ] || show "$(compose logs --tail 400 keycloak 2>&1 | grep -E 'REFRESH_TOKEN_ERROR' | tail -1)"
    compose start ldap >/dev/null 2>&1; sleep 5
    check "it is back: no trouble any more" wait_for 90 eval 'grep -q "\"trouble\":\"\"" <<<"$(ctl check)"'

    # what max has, to be looked for afterwards
    c send "lea@$D" "$pw" "max@$D" "kept for max" >/dev/null; c roster "max@$D" "$pm" "lea@$D" Lea >/dev/null
    has_all() { grep -q '^archived .*kept for max' <<<"$(c recv "max@$D" "$1" 1)" && grep -qx "contact lea@$D Lea" <<<"$(c roster "max@$D" "$1")"; }
    check "max has a message and a contact" has_all "$pm"
    # out of where the people are, as a filter or a disabled entry would have it; and back
    move() { dir sh -c "LDAPTLS_REQCERT=never ldapmodrdn -x -D cn=root,dc=corp,dc=test -w rootpw -H ldaps://localhost -s ou=$2,dc=corp,dc=test uid=max,ou=$1,dc=corp,dc=test uid=max"; }
    move people gone; t=$SECONDS
    if wait_for 150 listed max "shut by the provider"; then check "max is out of the directory: shut ($((SECONDS - t)) s)" closed max "$pm"
    else check "max is out of the directory: shut" false; show "$(ctl status)"; show "$(compose logs --tail 5 sso 2>&1)"; fi
    [ "$WITH" != dex ] || check "the log and the list say that it was for errors alone" eval 'compose logs sso 2>&1 | grep "msg=shut account=max" | grep "only errors came" >/dev/null && ctl list | grep "^max .*errors alone" >/dev/null'
    check "the others are not" eval 'opens lea "$pw" && opens eva "$pe"'
    check "and the page does not help him" eval '[ -z "$(of password "$(browse visit max max-pw)")" ]'
    move gone people
    back() { [ "$(of password "$(browse visit max max-pw)")" = "$pm" ]; }
    check "he is back: the same person, address and password" eval 'wait_for 100 back && opens max "$pm"'
    check "with his message and his contact" has_all "$pm"

    # zoe's entry is deleted, and somebody else gets one of the same name (another entryUUID): at once, while the provider may
    # still remember her, and once it does not
    entry zoe First zoe-pw; pz=$(of password "$(browse visit zoe zoe-pw)"); check "zoe has an account" opens zoe "${pz:-none}"
    no_entry zoe; entry zoe Other other-pw; let_in=; t=$SECONDS
    while [ $((SECONDS - t)) -lt 80 ]; do
        out=$(browse visit zoe other-pw); [ -z "$(of password "$out")" ] || let_in="after $((SECONDS - t)) s: $(of address "$out")"; sleep 5
    done
    show "$out"; check "somebody else under the name of a deleted one does not get the account (80 s long)${let_in:+: $let_in}" [ -z "$let_in" ]
    check "and hers is shut" eval 'wait_for 150 listed zoe "shut by the provider" && closed zoe "$pz"'
    check "for the others nothing changes" eval 'opens lea "$pw" && opens max "$pm" && opens eva "$pe"'
    ctl forget zoe >/dev/null

    if [ "$WITH" = dex ]; then      # another provider: our own Keycloak, with the same directory
        WITH=ldap; out=$(menv "${directory[@]}" || true)
        check "another provider is refused until it is meant" grep -q SSO_OTHER_PROVIDER=yes <<<"$out"
        menv "${directory[@]}" SSO_OTHER_PROVIDER=1 >/dev/null; up; wait_for 240 told || true; wait_for 300 realm || true
        sleep 25; out=$(ctl status); show "$out"
        check "another provider: nobody of the one before is asked about or shut" eval 'grep -q "\"shut\":0" <<<"$out" && grep -q "\"before\":3" <<<"$out" && grep -q "\"trouble\":\"\"" <<<"$out" && opens lea "$pw" && opens max "$pm"'
        rm -f "$RIG/code"; (browse link lea lea-pw /rig/code > "$RIG/link.out") & linking=$!
        code() { c recv "lea@$D" "$pw" 1 | grep -aoE '[0-9]{8}' | tail -1 | grep . > "$RIG/code.tmp" && mv "$RIG/code.tmp" "$RIG/code"; }
        check "a code comes to lea in chat" wait_for 30 code
        wait $linking || true; show "$(cat "$RIG/link.out")"; n=$(of password "$(cat "$RIG/link.out")")
        check "by it her account is hers at the new one, with another password" eval '[ -n "$n" ] && opens lea "$n" && closed lea "$pw"'
        sleep 25; out=$(ctl check); show "$out"
        check "and the two who have not come yet go on" eval 'grep -q "\"shut\":0" <<<"$out" && grep -q "\"before\":2" <<<"$out" && opens max "$pm" && opens eva "$pe"'
    fi
    [ $SERVER != ejabberd ] || hooks_whole compose exec -T ejabberd
    [ $fail = 0 ] && echo "all checks pass" || { echo "some checks FAILED"; compose logs --tail 40 sso 2>&1 | cut -c1-300; }
    exit $fail
fi

# --- people, as the administrator makes them
kc() { compose exec -T keycloak /opt/keycloak/bin/kcadm.sh "$@" --config /tmp/rigadm; }
able() { kc update users/$(uid $1) -r main -s enabled=$2 >/dev/null 2>&1 || check "Keycloak sets $1 to enabled=$2" false; }
wait_for 30 kc config credentials --server http://localhost:8080 --realm master --user admin --password "$(cat "$state/sso/admin-password")" >/dev/null 2>&1 ||
    check "the administrator signs in to Keycloak" false
person() { kc create users -r main -s username=$1 -s enabled=true -s email=$1@corp.test -s firstName=$1 -s lastName=Test >/dev/null 2>&1 &&
    kc set-password -r main --username $1 --new-password "$1-pw" >/dev/null 2>&1; }
uid() { kc get users -r main -q username=$1 -q exact=true --fields id --format csv 2>/dev/null | tr -d '"\r'; }
for u in ann bob cid old admin; do person $u || check "Keycloak has $u" false; done
kc create clients -r main -s clientId=shop -s publicClient=true -s 'redirectUris=["https://shop.invalid/cb"]' >/dev/null 2>&1

if [ "$WITH" = mail ]; then
    account admin admin-password || true
    mailhost() { compose logs mailhost 2>&1; }
    silent='the sign-on service does not say who was shut out'
    said() { grep -cF "$silent" <<<"$(mailhost)" || true; }
    # post in USER PASSWORD | send USER PASSWORD TO WORD | has USER PASSWORD WORD | hold USER PASSWORD SECONDS: a mail program,
    # signed in for the mailbox and for sending, that says when it is put out
    post() { timeout 900 "$ENGINE" run --rm -i --network "${P}_mail" -v "$RIG:/rig:ro,z" "$PYTHON_IMAGE" python3 - "mail.$D" "$@" <<'PY' 2>&1 || true
import imaplib, smtplib, socket, ssl, sys, time
host, what, user, password, *more = sys.argv[1:]
tls = ssl.create_default_context(cafile="/rig/ca.pem")
bad = (imaplib.IMAP4.error, smtplib.SMTPException, OSError)
def imap():
    i = imaplib.IMAP4_SSL(host, 993, ssl_context=tls, timeout=30); i.login(user, password); i.select(); return i
def smtp():
    s = smtplib.SMTP_SSL(host, 465, context=tls, timeout=30); s.login(user, password); return s
def one(name, f):
    try: r = f(); print(name + ": OK", flush=True); return r
    except bad as e: print("%s: refused %s" % (name, e), flush=True)
if what == "in":
    one("imap", imap); one("smtp", smtp)
elif what == "send":
    s = one("smtp", smtp)
    if s: one("sent", lambda: s.sendmail(user, [more[0]], "From: %s\r\nTo: %s\r\nSubject: %s\r\n\r\nhello\r\n" % (user, more[0], more[1])))
elif what == "has":
    i = one("imap", imap)
    if i: print("found: %d" % len(i.search(None, "SUBJECT", more[0])[1][0].split()))
else:
    i, s, t, n = imap(), smtp(), time.time(), 0; print("open", flush=True)
    while time.time() - t < float(more[0]):
        time.sleep(3); n += 1
        if n % 20 == 0:     # (else the mail server ends it after five idle minutes)
            try: s.noop()
            except bad: pass
        try: i.noop()
        except bad as e:
            print("mailbox: ended after %d s: %s" % (time.time() - t, e), flush=True)
            # (the mail server decides when it is told for whom the mail is)
            try: s.mail(user); r = s.rcpt(user); print("sending: %s %s" % (r[0], r[1]))
            except bad as e: print("sending: ended %s" % e)
            sys.exit()
    try: r = s.noop()
    except bad as e: r = ("ended", e)
    print("mailbox: open all the time; sending: %s %s" % (r[0], r[1]))
PY
    }
    holds() { : > "$RIG/hold.out"; post hold "$1@$D" "$2" "$3" > "$RIG/hold.out" & held=$!; wait_for 40 grep -q '^open' "$RIG/hold.out" || check "$1 has a mail program open" false; }
    out_in() { local t=$SECONDS; wait_for "$1" grep -q '^mailbox: ended' "$RIG/hold.out" || return 1; wait $held || true; show "$(tail -n +2 "$RIG/hold.out")"; echo "      $((SECONDS - t)) s"; }
    refused() { grep -q '^imap: refused' <<<"$(post in "$1@$D" "$2")"; }
    works() { local o; o=$(post in "$1@$D" "$2"); grep -q '^imap: OK' <<<"$o" && grep -q '^smtp: OK' <<<"$o"; }
    healthy() { [ "$("$ENGINE" inspect -f '{{.State.Health.Status}}' "$(id mailhost)" 2>/dev/null)" = healthy ]; }
    check "the mail server is healthy, with one sign-on beside it" wait_for 240 healthy
    [ $fail = 0 ] || { echo "some checks FAILED"; show "$(mailhost | tail -n 15)"; exit 1; }
    pa=$(of password "$(browse visit ann ann-pw)"); pb=$(of password "$(browse visit bob bob-pw)")
    check "ann and bob have accounts" eval '[ -n "$pa" ] && [ -n "$pb" ]'
    check "the password of the page is good for the mailbox and for sending" wait_for 5 works ann "$pa"
    check "the company's is not" refused ann ann-pw
    # (bob opens his mailbox first: on a new server, where nobody has used the gateway yet, it cannot tell who else is there)
    check "bob has a mailbox" wait_for 5 works bob "$pb"
    out=$(post send ann@$D "$pa" bob@$D hello-bob); show "$out"
    came() { grep -q '^found: 1' <<<"$(post has bob@$D "$pb" hello-bob)"; }
    check "ann's mail comes to bob" eval 'grep -q "^sent: OK" <<<"$out" && wait_for 30 came'

    sleep 70; n=$(said); sleep 65       # (its first question may have come before the connector was up)
    check "the mail server hears from the connector (said $n times that not, before both were up)" [ "$(said)" = "$n" ]
    holds ann "$pa" 400; able ann false
    check "ann is disabled at Keycloak, with a mail program open: shut" wait_for 60 listed ann "shut by the provider"
    check "it is put out, and sends nothing any more" eval 'out_in 100 && grep -qE "^sending: (421|ended)" "$RIG/hold.out"'
    check "her password is refused" refused ann "$pa"
    check "bob is not put out" works bob "$pb"
    able ann true; wait_for 60 listed ann open || true
    check "let back in: her password is good again" wait_for 20 works ann "$pa"

    sleep 70; holds ann "$pa" 400; new=$(of password "$(browse again ann ann-pw)")
    check "a new password: the open mail program is put out" eval '[ -n "$new" ] && [ "$new" != "$pa" ] && out_in 100'
    check "the new one is good, the old one is not" eval 'works ann "$new" && refused ann "$pa"'
    holds ann "$new" 330; sleep 80
    check "put out once: with the new one it stays" eval '! grep -q "^mailbox:" "$RIG/hold.out"'
    n=$(said); compose stop -t 2 sso >/dev/null 2>&1; sleep 125
    check "the connector away for two minutes: said, and nobody is put out" eval '[ "$(said)" -gt "$n" ] && ! grep -q "^mailbox:" "$RIG/hold.out"'
    compose start sso >/dev/null 2>&1; wait $held || true; show "$(tail -n 1 "$RIG/hold.out")"
    check "nor when it is back" grep -q '^mailbox: open all the time; sending: 250' "$RIG/hold.out"
    holds bob "$pb" 300; able bob false
    check "and who leaves then is out" eval 'wait_for 90 listed bob "shut by the provider" && out_in 100 && refused bob "$pb"'
    [ $SERVER != ejabberd ] || hooks_whole compose exec -T ejabberd
    [ $fail = 0 ] && echo "all checks pass" || { echo "some checks FAILED"; mailhost | tail -n 40 | cut -c1-300; compose logs --tail 40 sso 2>&1 | cut -c1-300; }
    exit $fail
fi

if [ "$WITH" = disk ]; then
    occ() { compose exec -T -u www-data nextcloud php /var/www/html/occ --no-ansi "$@" 2>&1; }
    cron() { compose exec -T -u www-data nextcloud-cron php -f /var/www/html/cron.php >/dev/null 2>&1; sleep 11; }    # (Nextcloud's web server remembers a device for ten seconds)
    dav() { "$ENGINE" run --rm -i --network "${P}_rig" -v "$RIG:/rig:ro,z" "$PYTHON_IMAGE" python3 - "https://cloud.$D/remote.php/dav/files/$1@$D/$4" "$1@$D" "$2" "$3" <<'PY'
import base64, ssl, sys, urllib.request, urllib.error
url, user, password, method = sys.argv[1:]
q = urllib.request.Request(url, method=method, data=b"hello" if method == "PUT" else None, headers={"Authorization": "Basic " + base64.b64encode((user + ":" + password).encode()).decode()})
try: print(urllib.request.urlopen(q, timeout=60, context=ssl.create_default_context(cafile="/rig/ca.pem")).status)
except urllib.error.HTTPError as e: print(e.code)
PY
    }
    check "Nextcloud is up" wait_for 400 eval 'grep -q "installed: true" <<<"$(occ status)"'
    wait_for 60 eval 'grep -q "\"title\"" <<<"$(browse start)"' || true
    out=$(browse disk ann ann-pw); show "$out"
    check "the page has the button, and by it ann is in, without a password of ours, as her first visit anywhere" \
        eval '[ "$(of who "$out")" = "ann@$D" ] && [ "$(of button "$out")" = True ] && exists ann'
    pw=$(of password "$(browse visit ann ann-pw)")
    check "the password of the page is good for chat and for WebDAV" eval 'opens ann "$pw" && [ "$(dav ann "$pw" PUT a.txt)" = 201 ] && [ "$(dav ann "$pw" GET a.txt)" = 200 ]'
    check "a wrong one is not" [ "$(dav ann wrong GET a.txt)" = 401 ]
    # who has just come is left alone by cron; a new password ends what is signed in, browser and device
    pb=$(of password "$(browse visit bob bob-pw)"); dav bob "$pb" PUT b.txt >/dev/null
    theirs=$(occ user:auth-tokens:add --no-interaction "bob@$D" 2>/dev/null | tail -n 1 | tr -d '\r')
    device=$(occ user:auth-tokens:add --no-interaction "ann@$D" 2>/dev/null | tail -n 1 | tr -d '\r')
    (browse diskopen 200 ann ann-pw > "$RIG/open.out") & opened=$!
    wait_for 40 grep -q '"who": "ann@' "$RIG/open.out" || true
    cron
    check "cron leaves alone who came by the button and who came by the password" eval 'kill -0 $opened && [ "$(dav ann "$device" GET a.txt)" = 200 ] && [ "$(dav bob "$theirs" GET b.txt)" = 200 ]'
    was=$pw; pw=$(of password "$(browse again ann ann-pw)"); cron; wait $opened || true; show "$(tail -n 1 "$RIG/open.out")"
    check "a new password on the page: her open browser is out of the files, and her device" eval '[ -z "$(of who "$(cat "$RIG/open.out")")" ] && [ "$(of after "$(cat "$RIG/open.out")")" -lt 190 ] && [ "$(dav ann "$device" GET a.txt)" = 401 ]'
    check "the new one is good, and nobody else is out" eval '[ "$(dav ann "$pw" GET a.txt)" = 200 ] && [ "$(dav bob "$theirs" GET b.txt)" = 200 ]'
    ctl forget bob >/dev/null; ctl link bob "$(uid cid)"; cron
    check "forgotten and linked: the one before is out" [ "$(dav bob "$theirs" GET b.txt)" = 401 ]
    # cid has the account bob now, and not the files of who had it before: neither by the password nor by the button
    pc=$(of password "$(browse visit cid cid-pw)"); r=$(dav bob "$pc" GET b.txt)
    check "who was given the account chats with it" opens bob "$pc"
    check "and does not get the files of the one before by the password ($r)" eval '[ "$r" != 200 ] && [ "$r" != 404 ]'
    out=$(browse disk cid cid-pw); show "$out"
    check "nor by the button, and is told why" eval '[ -z "$(of who "$out")" ] && grep -q "files of an earlier account" <<<"$out"'
    compose stop -t 2 sso >/dev/null 2>&1; r=$(dav bob "$pc" GET b.txt)
    check "nor while the connector is away ($r)" eval '[ "$r" != 200 ] && [ "$r" != 404 ]'
    r=$(dav ann "$pw" GET a.txt); check "ann goes on meanwhile" [ "$r" = 200 ]
    compose start sso >/dev/null 2>&1; wait_for 60 told || true
    ctl forget bob >/dev/null; ctl link bob "$(uid bob)"; pb=$(of password "$(browse visit bob bob-pw)")
    check "given back to bob: his file is there, by both ways" eval '[ "$(dav bob "$pb" GET b.txt)" = 200 ] && [ "$(of who "$(browse disk bob bob-pw)")" = "bob@$D" ]'
    ctl forget bob >/dev/null; ctl link bob "$(uid cid)"; pc=$(of password "$(browse visit cid cid-pw)")
    YES=1 components/nextcloud/ctl.sh $D delete bob >/dev/null 2>&1 || true
    out=$(browse disk cid cid-pw); r=$(dav bob "$pc" GET b.txt); show "$out"
    check "the operator deletes those files: cid is in by both ways and finds none ($r)" eval '[ "$(of who "$out")" = "bob@$D" ] && [ "$r" = 404 ]'
    device=$(occ user:auth-tokens:add --no-interaction "ann@$D" 2>/dev/null | tail -n 1 | tr -d '\r')
    check "a device's own password works" [ "$(dav ann "$device" GET a.txt)" = 200 ]
    b=$("$ENGINE" run --rm --network "${P}_rig" "$PYTHON_IMAGE" python3 -c 'import ssl,urllib.request,urllib.error,sys
c=ssl._create_unverified_context()
for q in ("", "?state="+"a"*40+"&code="+"b"*64):
    try: print(urllib.request.urlopen("https://cloud.'$D'/index.php/apps/anotherim/sso/back"+q, context=c).status)
    except urllib.error.HTTPError as e: print(e.code)' | xargs)
    check "a way back nobody went out by is refused ($b)" [ "$b" = "403 403" ]
    (browse diskopen 200 ann ann-pw > "$RIG/open.out") & opened=$!
    wait_for 40 grep -q '"who": "ann@' "$RIG/open.out"
    able ann false
    check "ann leaves: her account is shut" wait_for 60 listed ann "shut by the provider"
    cron; wait $opened || true; show "$(tail -n 1 "$RIG/open.out")"
    check "at the next run of cron her open browser is out" eval '[ -z "$(of who "$(cat "$RIG/open.out")")" ] && [ "$(of after "$(cat "$RIG/open.out")")" -lt 190 ]'
    check "and her device's password and the page's" eval '[ "$(dav ann "$device" GET a.txt)" = 401 ] && [ "$(dav ann "$pw" GET a.txt)" != 200 ]'
    out=$(browse disk ann ann-pw); check "nor does the button help" [ -z "$(of who "$out")" ]
    able ann true
    wait_for 60 listed ann open || true; cron
    fetch() { [ "$(dav ann "$pw" GET a.txt)" = 200 ]; }       # (a password that was refused is not asked about again for a minute)
    check "let in again: her file is there; the old device must sign in anew" eval 'wait_for 70 fetch && [ "$(dav ann "$device" GET a.txt)" = 401 ]'
    components/nextcloud/ctl.sh $D off ann >/dev/null 2>&1; cron
    check "whom the operator shut out of the files stays out" eval '[ "$(dav ann "$pw" GET a.txt)" != 200 ] && [ -z "$(of who "$(browse disk ann ann-pw)")" ]'
    # ... also when it was while the provider had shut them, who then lets them in again
    components/nextcloud/ctl.sh $D on ann >/dev/null 2>&1; able ann false; wait_for 60 listed ann "shut by the provider" || true; cron
    components/nextcloud/ctl.sh $D off ann >/dev/null 2>&1; able ann true; wait_for 60 listed ann open || true; cron
    check "and does when the provider lets them in again" eval 'opens ann "$pw" && [ "$(dav ann "$pw" GET a.txt)" != 200 ]'
    compose stop -t 2 sso >/dev/null 2>&1; components/nextcloud/ctl.sh $D on ann >/dev/null 2>&1; cron
    check "the connector away: files go on with the password" wait_for 70 fetch

    # two who had files here before one sign-on was turned on, with a password of the chat server's
    for u in sam eve; do person $u || check "Keycloak has $u" false; done
    menv AUTHENTICATION=local >/dev/null; up; wait_for 180 ready || true
    near() { compose exec -T nextcloud curl -s -m 60 -o /dev/null -w '%{http_code}' -u "$1@$D:$2" -H "Host: cloud.$D" $4 "http://localhost/remote.php/dav/files/$1@$D/$3" 2>/dev/null; }
    for u in old sam eve ida; do account $u $u-password || true; done
    wait_for 200 eval 'grep -q "installed: true" <<<"$(occ status)"' || true
    check "without one sign-on: files by the chat password" eval '[ "$(near old old-password o.txt "-X PUT -d hello")" = 201 ] && [ "$(near sam sam-password s.txt "-X PUT -d hello")" = 201 ] && [ "$(near eve eve-password e.txt "-X PUT -d hello")" = 201 ] && [ "$(near ida ida-password i.txt "-X PUT -d hello")" = 201 ]'
    menv "${settings[@]}" >/dev/null; up; wait_for 240 told || true; wait_for 300 realm || true
    linked() {      # linked NAME: the account that was there is theirs by the code in chat; prints the page's password
        rm -f "$RIG/code"; (browse link $1 $1-pw /rig/code > "$RIG/link.out") & local l=$!
        their() { c recv "$1@$D" "$1-password" 1 | grep -aoE '[0-9]{8}' | tail -1 | grep . > "$RIG/code.tmp" && mv "$RIG/code.tmp" "$RIG/code"; }
        wait_for 60 their $1 || true; wait $l || true; of password "$(cat "$RIG/link.out")"
    }
    po=$(linked old); ps=$(linked sam); check "both have their accounts linked" eval '[ -n "$po" ] && [ -n "$ps" ]'
    out=$(browse disk old old-pw); show "$out"
    check "the button does not take them for the owner, and says what to do" eval '[ -z "$(of who "$out")" ] && grep -q "sign in once with your address and password" <<<"$out"'
    check "one sign-in with the password, where the file is" [ "$(dav old "$po" GET o.txt)" = 200 ]
    check "and the button works" [ "$(of who "$(browse disk old old-pw)")" = "old@$D" ]
    # eve links her account, does not come to Nextcloud, and it is given to somebody else after one run of cron
    pe=$(linked eve); check "eve has her account linked" [ -n "$pe" ]; cron
    # (Keycloak's container is another by now)
    wait_for 30 kc config credentials --server http://localhost:8080 --realm master --user admin --password "$(cat "$state/sso/admin-password")" >/dev/null 2>&1 || true
    person tom || check "Keycloak has tom" false
    ctl forget eve >/dev/null; ctl link eve "$(uid tom)"; pt=$(of password "$(browse visit tom tom-pw)"); r=$(dav eve "$pt" GET e.txt)
    check "tom has the account eve now, and not her file by the password ($r)" eval 'opens eve "$pt" && [ "$r" != 200 ] && [ "$r" != 404 ]'
    check "nor by the button" [ -z "$(of who "$(browse disk tom tom-pw)")" ]
    # ida never came to the page: nobody knows who had the account, which the operator gives to una
    person una || check "Keycloak has una" false
    out=$(ctl link ida "$(uid una)"); show "$out"; check "link says what becomes of the files" grep -q "ctl.sh $D same ida" <<<"$out"
    pu=$(of password "$(browse visit una una-pw)"); r=$(dav ida "$pu" GET i.txt); out=$(browse disk una una-pw); show "$out"
    check "una has the account, and not its files, by the password ($r) nor by the button" eval 'opens ida "$pu" && [ "$r" != 200 ] && [ "$r" != 404 ] && [ -z "$(of who "$out")" ] && grep -q "files of an earlier account" <<<"$out"'
    components/nextcloud/ctl.sh $D same ida >/dev/null 2>&1 || true
    fetched() { [ "$(dav ida "$pu" GET i.txt)" = 200 ]; }
    check "until the operator says that it is the same person" wait_for 70 fetched
    components/nextcloud/ctl.sh $D same sam >/dev/null 2>&1 || true
    check "the operator's word (ctl.sh same) does without a password: the button, and the file is there" \
        eval '[ "$(of who "$(browse disk sam sam-pw)")" = "sam@$D" ] && [ "$(dav sam "$ps" GET s.txt)" = 200 ]'

    # the connector's volume is lost: who is shut stays out of the files
    ctl off sam >/dev/null; cron; off() { grep -q "enabled: false" <<<"$(occ user:info "sam@$D")"; }
    check "sam is shut, here too" off
    compose stop -t 2 sso >/dev/null 2>&1
    "$ENGINE" run --rm -v ${P}_sso:/v docker.io/library/nginx:1.28-alpine sh -c 'find /v -mindepth 1 -delete'
    compose start sso >/dev/null 2>&1; wait_for 60 told || true; cron
    check "the connector knows nobody any more, and sam stays out" eval '! listed sam "" && off && [ "$(dav sam "$ps" GET s.txt)" != 200 ]'
    out=$(browse visit sam sam-pw); check "a sign-in on the page does not open the account either" eval '[ -z "$(of password "$out")" ] && closed sam "$ps"'
    [ $fail = 0 ] && echo "all checks pass" || { echo "some checks FAILED"; compose logs --tail 40 sso nextcloud 2>&1 | cut -c1-300; }
    exit $fail
fi

out=$(browse visit ann ann-pw); pw=$(of password "$out"); show "$out"
check "ann signs in at Keycloak and has an account" eval '[ "$(of address "$out")" = "ann@$D" ] && [ -n "$pw" ] && exists ann'
check "her browser was at two places, sso and id" eval 'grep -q "\"hosts\": \[\"id.$D\", \"sso.$D\"\]" <<<"$out"'
out=$(c mechs "ann@$D" "$pw" SCRAM-SHA-256); show "$out"
check "she chats with the password of the page (SCRAM over SASL and SASL2)" eval 'grep -q "^sasl SCRAM-SHA-256: accepted" <<<"$out" && grep -q "^sasl2 SCRAM-SHA-256: accepted" <<<"$out"'
check "her company password is no chat password" closed ann ann-pw
check "the second device: the same address and password" [ "$(of password "$(browse visit ann ann-pw)")" = "$pw" ]
out=$(c login "ann@$D" "$pw" another-password); show "$out"
check "no client changes the password" eval '! grep -q "session: result" <<<"$out" && opens ann "$pw"'
out=$(c register $D eve secret-eve); show "$out"
check "nobody registers" eval 'grep -q "^register eve: no form" <<<"$out" && exists ann && ! exists eve'
raw=$("$ENGINE" run --rm -i --network "container:$(id $SERVER)" "$PYTHON_IMAGE" python3 - $D <<'PY' 2>&1 || true
import socket, ssl, sys
s = ssl._create_unverified_context().wrap_socket(socket.create_connection(("localhost", 5223), 10), server_hostname=sys.argv[1])
s.sendall(b"<?xml version='1.0'?><stream:stream to='%s' xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams' version='1.0'><iq type='get' id='check' to='%s'><query xmlns='jabber:iq:register'/></iq>" % ((sys.argv[1].encode(),) * 2))
s.settimeout(3); out = b""
try:
    while b := s.recv(9999): out += b
except OSError: pass
print(out.decode())
PY
)
check "and make check would know the answer for a refusal" eval 'grep -E "type=.error.|<not-authorized" <<<"$raw" >/dev/null && ! grep -E "<password|var=.SHA-256" <<<"$raw" >/dev/null'
check "invite.sh says where people get their accounts" eval '! out=$(./invite.sh $D 2>&1) && grep -q "https://sso.$D" <<<"$out"'

# make check's part, its questions asked from inside the rig (no DNS here: the rest of it is tests/check.sh's)
cat > "$RIG/fetch" <<FETCH
#!/bin/sh
exec $ENGINE run --rm --network ${P}_rig -v $RIG:/rig:ro,z $PYTHON_IMAGE python3 -c 'import ssl, sys, urllib.request
print(urllib.request.urlopen("https://%s%s" % tuple(sys.argv[1:]), timeout=20, context=ssl.create_default_context(cafile="/rig/ca.pem")).read().decode())' "\$@" 2>/dev/null
FETCH
chmod 0755 "$RIG/fetch"
looks() { mk check IP=$IP DNSQ=true PROBE=false FETCH="$RIG/fetch" | sed -n '/^--- one sign-on/,/^---$/p' | sed '$d' || true; }     # (it ends with 1: no DNS)
check "make check has an answer about everybody" wait_for 40 eval 'grep -q "^ok  *who has left" <<<"$(looks)"'
out=$(looks); show "$out"
check "and finds nothing wrong with the page, the provider and the connector" eval '[ "$(grep -c "^ok" <<<"$out")" = 4 ] && ! grep -qE "^(WRONG|--) " <<<"$out"'

out=$(browse visit admin admin-pw); check "a reserved name gets no account" eval '[ -z "$(of password "$out")" ] && grep -q reserved <<<"$out"'
out=$(browse replay ann ann-pw); show "$out"
check "the way back is good once, with the cookie of before too" eval '[ "$(of code "$out")" = 200 ] && [ "$(of second "$out")" = 400 ] && [ "$(of with_cookie "$out")" = 403 ] && [ "$(of shown "$out")" = False ]'
out=$(browse othercode ann ann-pw); show "$out"
check "a code of another client is refused" eval '[ "$(of code "$out")" = 403 ] && [ -z "$(of password "$out")" ]'

# --- an account that was there
account old old-password; rm -f "$RIG/code"
check "old chats with a password of before" opens old old-password
(browse link old old-pw /rig/code > "$RIG/link.out") & linking=$!
code() { c recv "old@$D" old-password 1 | grep -aoE '[0-9]{8}' | tail -1 | grep . > "$RIG/code.tmp" && mv "$RIG/code.tmp" "$RIG/code"; }
check "a code comes to it in chat" wait_for 30 code
wait $linking || true; show "$(cat "$RIG/link.out")"
po=$(of password "$(cat "$RIG/link.out")")
check "a wrong code is refused, the right one links it" eval '[ "$(of wrong "$(cat "$RIG/link.out")")" = 403 ] && [ -n "$po" ] && opens old "$po"'
check "the password of before is gone" closed old old-password

# --- a new password, with a session open
session() { rm -f "$RIG/$1.log"; (c idle "$1@$D" "$2" answer 110 > "$RIG/$1.log"; date +%s >> "$RIG/$1.log") & wait_for 20 grep -q '^present' "$RIG/$1.log"; }
ended() { tail -n 1 "$RIG/$1.log" | grep -E '^[0-9]{10}$' >/dev/null && ! grep -q '^open' "$RIG/$1.log"; }
session ann "$pw"
tok=$(c token "ann@$D" "$pw" phone | sed -n 's/^token //p')
out=$(browse again ann ann-pw); new=$(of password "$out")
check "a new password on the page" eval '[ -n "$new" ] && [ "$new" != "$pw" ] && [ "$(of was "$out")" = "$pw" ]'
check "it is good, the old one and her phone's token are not" eval 'opens ann "$new" && closed ann "$pw" && ! grep -q "token login: accepted" <<<"$(c tokenlogin "ann@$D" "$tok" phone)"'
check "the session that was open has ended" wait_for 10 ended ann
pw=$new

# --- how much ann may keep, by the provider's word (ejabberd)
if [ $SERVER = ejabberd ]; then
    limit() { ./quota.sh $D get "$1" 2>/dev/null | sed -n "s/.*\"$2\":{\"limit\":\([0-9a-z]*\).*/\1/p"; }     # limit NAME files|messages
    has_limit() { [ "$(limit "$1" "$2")" = "$3" ]; }
    before=$(limit ann files)
    kc update users/$(uid ann) -r main -s 'attributes.quota_files=["5G"]' >/dev/null 2>&1 || check "Keycloak takes the attribute" false
    check "Keycloak says 5G of files: ann has it without a sign-in (before: $before)" wait_for 40 has_limit ann files 5368709120
    out=$(./quota.sh $D set ann files 7G 2>&1 || true); show "$out"
    check "quota.sh says whose it is and changes nothing" eval 'grep -q "is the provider" <<<"$out" && has_limit ann files 5368709120'
    for g in small:1G big:10G; do kc create groups -r main -s name=${g%:*} -s "attributes.quota_files=[\"${g#*:}\"]" >/dev/null 2>&1
        gid=$(kc get groups -r main -q search=${g%:*} --fields id --format csv 2>/dev/null | tr -d '"\r')
        kc update users/$(uid ann)/groups/$gid -r main -s realm=main -s userId=$(uid ann) -s groupId=$gid -n >/dev/null 2>&1; done
    check "in two groups: the largest" wait_for 40 has_limit ann files 10737418240
    # she tries it herself, on her account's own page
    kc create clients -r main -s clientId=page -s publicClient=true -s directAccessGrantsEnabled=true >/dev/null 2>&1
    out=$("$ENGINE" run --rm -i --network "${P}_rig" -v "$RIG:/rig:ro,z" "$PYTHON_IMAGE" python3 - $D <<'PY' 2>&1 || true
import json, ssl, sys, urllib.error, urllib.parse, urllib.request
at, tls = "https://id.%s/realms/main/" % sys.argv[1], ssl.create_default_context(cafile="/rig/ca.pem")
def ask(path, data=None, **head):
    try:
        r = urllib.request.urlopen(urllib.request.Request(at + path, data=data, headers=head), timeout=30, context=tls)
        return r.status, r.read().decode()
    except urllib.error.HTTPError as e: return e.code, e.read().decode()
code, t = ask("protocol/openid-connect/token", urllib.parse.urlencode({"grant_type": "password", "client_id": "page", "username": "ann", "password": "ann-pw", "scope": "openid"}).encode())
head = {"Authorization": "Bearer " + json.loads(t).get("access_token", ""), "Accept": "application/json", "Content-Type": "application/json"}
code, me = ask("account", **head); print("reads:", code, "quota" in me)
me = json.loads(me); a = me.setdefault("attributes", {})
me["lastName"] = "Tried"; code, _ = ask("account", json.dumps(me).encode(), **head); print("her name:", code)
a["quota_files"] = ["unlimited"]; code, text = ask("account", json.dumps(me).encode(), **head); print("her limit:", code, text[:200])
PY
); show "$out"
    now=$(kc get users/$(uid ann) -r main 2>/dev/null)
    check "ann changes her name on her account page, and not her limit, which it does not show" eval 'grep -q "^reads: 200 False" <<<"$out" && grep -q "Tried" <<<"$now" && grep -A3 quota_files <<<"$now" | grep "\"5G\"" >/dev/null && ! grep -q unlimited <<<"$now"'
    sleep 12; check "nor has the server another" has_limit ann files 10737418240
    kc update users/$(uid ann) -r main -s 'attributes.quota_files=["unlimited"]' >/dev/null 2>&1; check "unlimited" wait_for 40 has_limit ann files null
    # nobody else has the command, nor sees it
    out=$(for n in "" " node='http://jabber.org/protocol/commands'" " node='api-commands'"; do c iqxml "ann@$D" "$pw" $D get "<query xmlns='http://jabber.org/protocol/disco#items'$n/>"; done)
    check "no list has the command (and they have what there is: upload.$D)" eval 'grep -q "jid=.upload.$D" <<<"$out" && ! grep -qE "api-commands/|account_quota|API Commands" <<<"$out"'
    account admin admin-password
    for u in "ann $pw" "admin admin-password"; do
        out=$(c iqto ${u% *}@$D ${u#* } $D set "<command xmlns='http://jabber.org/protocol/commands' node='api-commands/account_quota_set' action='execute'/>"); show "$out"
        check "to ${u% *} the server has no such command" grep -q '^iq: error' <<<"$out"
    done
    # fewer messages than she keeps. (The administrator sends them: the server takes 50000 bytes a second from anybody
    # else, and the client does not wait for that)
    account_used() { compose exec -T ejabberd ejabberdctl account_quota_get ann $D 2>/dev/null | python3 -c 'import json, sys; print(json.load(sys.stdin)["messages"]["used"])' 2>/dev/null || echo 0; }
    big=$(printf '%100000s' | tr ' ' x); for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do c send "admin@$D" admin-password "ann@$D" "$big" >/dev/null; done
    check "ann keeps more than 1M" wait_for 30 eval '[ "$(account_used)" -gt 1048576 ]'
    before=$(limit ann messages)
    kc update users/$(uid ann) -r main -s 'attributes.quota_messages=["1M"]' >/dev/null 2>&1
    check "a limit under what she keeps: not set, and make check says how" wait_for 40 eval 'grep -q "^WRONG  the provider.s limits.*ann, messages: 1M was not set.*quota.sh $D set ann messages 1M --yes" <<<"$(looks)"'
    check "nothing is deleted: the limit is what it was ($before)" has_limit ann messages "$before"
    ./quota.sh $D set ann messages 1M --yes >/dev/null 2>&1; check "with the operator's yes it is" has_limit ann messages 1048576
    kc update users/$(uid ann) -r main -s 'attributes.quota_messages=["a lot"]' >/dev/null 2>&1 && check "Keycloak refuses a word that is no size" false || check "Keycloak refuses a word that is no size" true
    ./quota.sh $D set ann messages 256M >/dev/null 2>&1 || true
    kc update users/$(uid ann) -r main -s 'attributes.quota_messages=[]' -s 'attributes.quota_files=[]' >/dev/null 2>&1
fi

# --- the name
i=$(uid bob); pb=$(of password "$(browse visit bob bob-pw)")
# (Keycloak lets nobody rename, not its administrator either, until the realm allows it)
kc update realms/main -s editUsernameAllowed=true >/dev/null 2>&1 && kc update users/$i -r main -s username=robert -s email=robert@corp.test >/dev/null 2>&1 &&
    kc update realms/main -s editUsernameAllowed=false >/dev/null 2>&1 || check "bob is renamed at Keycloak" false
out=$(browse visit robert bob-pw)
check "renamed at Keycloak: the address and the password stay" eval '[ "$(of address "$out")" = "bob@$D" ] && [ "$(of password "$out")" = "$pb" ]'
person bob || check "Keycloak has another bob" false
out=$(browse visit bob bob-pw); show "$out"
check "another person with the name of before is refused, with an identifier for the operator" eval '[ -z "$(of password "$out")" ] && [ "$(of id "$out")" = "$(uid bob)" ] && opens bob "$pb"'
other=$(uid bob)
ctl link bob "$other" > "$RIG/o" || true; check "the operator cannot give it away by mistake" grep -q 'forget it first' "$RIG/o"
ctl forget bob; ctl link bob "$other"
out=$(browse visit bob bob-pw)
check "forgotten and linked it is the other's, with another password" eval '[ -n "$(of password "$out")" ] && [ "$(of password "$out")" != "$pb" ] && closed bob "$pb"'
pb=$(of password "$out")

# --- leaving
session ann "$pw"
tok=$(c token "ann@$D" "$pw" phone | sed -n 's/^token //p')
able ann false; t=$SECONDS
check "ann is disabled at Keycloak: her account is shut" wait_for 60 listed ann "shut by the provider"
echo "      after $((SECONDS - t)) s, asked every 10 s here and every 300 s outside the rig"
check "her open session has ended" wait_for 10 ended ann
check "her password and her phone's token are refused" eval 'closed ann "$pw" && ! grep -q "token login: accepted" <<<"$(c tokenlogin "ann@$D" "$tok" phone)"'
check "the others chat on" eval 'opens bob "$pb" && opens old "$po"'
check "the page does not help her" eval '[ -z "$(of password "$(browse visit ann ann-pw)")" ]'
able ann true
check "enabled again: open by itself, the same password" wait_for 60 opens ann "$pw"
ctl off old; check "the operator's off shuts, whatever Keycloak says" eval 'closed old "$po" && sleep 12 && closed old "$po" && [ -z "$(of password "$(browse visit old old-pw)")" ]'
ctl on old; check "and on opens" opens old "$po"

# --- given to another while it is shut, and back again
able old false; wait_for 60 listed old "shut by the provider" || true
ctl forget old | grep 'nobody' >/dev/null || check "forget says that it shuts nobody" false
ctl link old "$(uid cid)"
check "shut, forgotten and linked: the list says what it is" listed old "linked, to be opened"
out=$(browse visit cid cid-pw); show "$out"
check "its new holder has it open at the first visit, the one before does not" eval '[ "$(of address "$out")" = "old@$D" ] && opens old "$(of password "$out")" && closed old "$po"'
pc=$(of password "$out"); able old true; ctl forget old >/dev/null
check "forgotten alone: whoever has the password still gets in, as the page says" opens old "$pc"
ctl link old "$(uid old)"; check "linked: not any more, before anybody comes" closed old "$pc"
po=$(of password "$(browse visit old old-pw)"); check "and it is its first holder's again" eval '[ -n "$po" ] && opens old "$po"'

# --- a first visit that is broken off
person rel; person rob
browse leave rel rel-pw >/dev/null; out=$(browse visit rel rel-pw); show "$out"
check "gone from the page in the first visit: the next one has the account" eval '[ "$(of address "$out")" = "rel@$D" ] && opens rel "$(of password "$out")"'
"$ENGINE" pause "$(id $SERVER)" >/dev/null; browse leave rob rob-pw >/dev/null; sleep 24; "$ENGINE" unpause "$(id $SERVER)" >/dev/null
wait_for 60 told || true; out=$(browse visit rob rob-pw); show "$out"
check "and when the server took more than 20 s" eval '[ "$(of address "$out")" = "rob@$D" ] && opens rob "$(of password "$out")"'

# (in one stroke, as an outage does it: not while a round is under way)
compose stop -t 2 sso >/dev/null 2>&1; for u in ann old bob rel rob; do able $u false; done; compose start sso >/dev/null 2>&1
sleep 25; out=$(ctl status); show "$out"
check "all disabled at once: nobody is shut, and it is said" eval 'grep -q "\"shut\":0" <<<"$out" && grep -q "at once" <<<"$out" && opens bob "$pb"'
out=$(ctl believe); show "$out"
check "the operator believes it: shut" eval 'grep -q "\"shut\":5" <<<"$out" && closed bob "$pb"'
for u in ann old bob rel rob; do able $u true; done
check "and all back" wait_for 60 eval 'grep -q "\"shut\":0" <<<"$(ctl status)"'

# --- away, killed
compose stop -t 5 keycloak >/dev/null 2>&1; sleep 22
out=$(ctl status); show "$out"
check "Keycloak away: said, nobody shut, chat goes on" eval '! grep -q "\"trouble\":\"\"" <<<"$out" && grep -q "\"shut\":0" <<<"$out" && opens ann "$pw"'
kill -9 "$("$ENGINE" inspect -f '{{.State.Pid}}' "$(id sso)")"
check "the connector killed: chat goes on" opens ann "$pw"
check "and it is back by itself, Keycloak still away" wait_for 60 told
check "the page says that the sign-in does not answer" eval '[ "$(of code "$(browse start)")" = 502 ]'
compose start keycloak >/dev/null 2>&1
back() { [ "$(of password "$(browse visit ann ann-pw)")" = "$pw" ]; }
check "Keycloak is back: the page is, with the same password" wait_for 40 back
ctl off old
kill -9 "$("$ENGINE" inspect -f '{{.State.Pid}}' "$(id $SERVER)")"
check "the server killed: the connector is connected again" wait_for 180 told
wait_for 120 opens ann "$pw" || true
check "and who is shut stays shut" eval 'opens ann "$pw" && closed old "$po"'
ctl on old

# --- the key
YES=1 ctl new-key | tail -1
n=$(of password "$(browse visit ann ann-pw)")
check "the key turned: everybody has another password" eval '[ -n "$n" ] && [ "$n" != "$pw" ] && opens ann "$n" && closed ann "$pw" && closed bob "$pb" && [ ! -e "$state/sso/key.old" ]'
sleep 12; check "and can still be asked about" grep -q '"trouble":""' <<<"$(ctl check)"
pw=$n

# --- mail: the mail side's own server beside it, which asks the XMPP server about each password (MAILHOST_IMAGE)
if [ -n "${MAILHOST_IMAGE:-}" ]; then
    mkdir -p "$RIG/tls"; cp "$RIG/proxy.pem" "$RIG/tls/fullchain.pem"; cp "$RIG/proxy.key" "$RIG/tls/privkey.pem"
    chmod 0755 "$RIG/tls"; chmod 0644 "$RIG"/tls/*
    "$ENGINE" run -d --name $P-milter --label com.docker.compose.project=$P --network "${P}_default" --network-alias milter \
        -v "$here/sso/milter.py:/m.py:ro,z" "$PYTHON_IMAGE" python3 /m.py >/dev/null
    "$ENGINE" run -d --name $P-mail --label com.docker.compose.project=$P --network "${P}_default" --network-alias mail -e MAIL_DOMAIN=$D -e MAIL_HOSTNAME=sso.$D \
        -e MAIL_ADMIN=ann@$D -e XMPP_SERVER=$SERVER:5222 -e XMPP_CA=/rig/ca.pem -e MAIL_BLOCKLISTS=none -e MAIL_MILTER=inet:milter:8890 -v "$RIG:/rig:ro,z" -v "$RIG/tls:/etc/mailhost/tls:ro,z" "$MAILHOST_IMAGE" >/dev/null
    mail() { "$ENGINE" run --rm -i --network "${P}_default" "$PYTHON_IMAGE" python3 - "$@" <<'PY' 2>&1 || true
import imaplib, smtplib, ssl, sys, time
user, password, hold = sys.argv[1], sys.argv[2], float(sys.argv[3])
c = ssl._create_unverified_context()
try:
    i = imaplib.IMAP4_SSL("mail", 993, ssl_context=c, timeout=30); i.login(user, password); print("imap:", i.select()[0])
except (imaplib.IMAP4.error, OSError) as e: sys.exit("imap: refused %s" % e)
try:
    s = smtplib.SMTP_SSL("mail", 465, context=c, timeout=30); print("submission:", s.login(user, password)[0])
except (smtplib.SMTPException, OSError) as e: print("submission: refused %s" % e)
if hold:
    print("open", flush=True); time.sleep(hold)
    try: print("later:", i.noop()[0])
    except (imaplib.IMAP4.error, OSError) as e: print("later: ended %s" % e)
PY
    }
    wait_for 60 eval 'grep -q "^imap: OK" <<<"$(mail ann@$D "$pw" 0)"' || true
    out=$(mail ann@$D "$pw" 0); show "$out"
    check "the page's password is good for the mailbox and for sending" eval 'grep -q "^imap: OK" <<<"$out" && grep -q "^submission: 235" <<<"$out"'
    check "and the company's is not" grep -q '^imap: refused' <<<"$(mail ann@$D ann-pw 0)"
    (mail ann@$D "$pw" 40 > "$RIG/mail.out") & held=$!; wait_for 20 grep -q '^open' "$RIG/mail.out" || true
    ctl off ann; shut=$SECONDS; wait $held || true
    echo "      an IMAP connection that was open, 40 s after the account was shut: $(tail -n 1 "$RIG/mail.out")"
    gone() { grep -q '^imap: refused' <<<"$(mail ann@$D "$pw" 0)"; }
    check "a new sign-in to mail is refused within five minutes of the account's shutting" wait_for 320 gone; echo "      after $((SECONDS - shut)) s"
    ctl on ann; wait_for 60 opens ann "$pw" || true
    "$ENGINE" rm -f -t 2 $P-mail $P-milter >/dev/null
fi

# --- our own library (TACKY_SRC, a built checkout; DEVICE_IMAGE it runs in)
if [ -n "${TACKY_SRC:-}" ]; then
    at=$("$ENGINE" inspect -f "{{(index .NetworkSettings.Networks \"${P}_default\").IPAddress}}" "$(id $SERVER)")
    (PW=$pw timeout 120 "$ENGINE" run --rm --network "${P}_default" --add-host "$D:$at" -e PW -v "$TACKY_SRC:/src:ro" -v "$here/sso/device.tcl:/d.tcl:ro,z" \
        -v "$RIG/ca.pem:/ca.crt:ro,z" "${DEVICE_IMAGE:-localhost/libtacky-build:linux-l1}" tclsh9.0 /d.tcl ann@$D 60 > "$RIG/device.out" 2>&1) & device=$!
    check "our library signs in with the page's password" wait_for 40 grep -q '^connected' "$RIG/device.out"
    before=$(wc -l < "$RIG/device.out"); ctl off ann; wait $device || true
    show "$(tail -n +$((before)) "$RIG/device.out" | grep -vE 'reconnect attempt' | sed 's/^\[[^]]*\] //' | sort | uniq -c | sort -rn | head -6)"
    check "ann is shut: its session has ended and its token lets it in no more" eval 'out=$(tail -n +$((before + 1)) "$RIG/device.out"); grep -q "^disconnected" <<<"$out" && ! grep -q "^connected" <<<"$out"'
    ctl on ann; wait_for 60 opens ann "$pw" || true
fi

# --- backup, by the page's words; then everything gone, and restored
B=state/.rig-$D/backup S=$SERVER E=$ENGINE TAR=$PYTHON_IMAGE
dc() { compose "$@"; }
mkdir -p "$B"
dc exec -T postgres sh -c 'pg_dump -Fc -U "$POSTGRES_USER" -d "$POSTGRES_DB"' > $B/database.dump
V=$(dc config --volumes | grep -vE '^(postgres|logs|.*-tls)$')
check "the backup takes the persons and Keycloak's database" eval 'grep -qx sso <<<"$V" && grep -qx keycloak-db <<<"$V"'
mk down >/dev/null 2>&1
for v in sso keycloak-db; do $E run --rm -v ${P}_$v:/v:ro $TAR tar -C /v -cf - . > $B/$v.tar; done
$E run --rm -v "$PWD/state/$D:/v:ro,z" $TAR tar -C /v -cf - . > $B/state.tar
check "the key is in it" grep -qx ./sso/key <<<"$(tar -tf $B/state.tar)"
for v in sso keycloak-db; do $E run --rm -v ${P}_$v:/v $TAR sh -c 'find /v -mindepth 1 -delete'; done
for v in sso keycloak-db; do $E run --rm -i -v ${P}_$v:/v:z $TAR sh -c 'find /v -mindepth 1 -delete && tar -C /v -xpf -' < $B/$v.tar; done
up; wait_for 240 told || true
check "restored: the same people, the same password" wait_for 60 back
check "and who leaves is seen" eval 'kc config credentials --server http://localhost:8080 --realm master --user admin --password "$(cat "$state/sso/admin-password")" >/dev/null 2>&1; able bob false; wait_for 60 listed bob "shut by the provider"'

# --- off, and on again
able bob true; wait_for 60 listed bob open || true; browse visit bob bob-pw > "$RIG/bob.out"
check "bob has a password that is good" opens bob "$(of password "$(cat "$RIG/bob.out")")"
able bob false; wait_for 60 listed bob "shut by the provider" || true
menv AUTHENTICATION=local >/dev/null; up; wait_for 180 ready || true
check "AUTHENTICATION=local: ann chats with the password she has, bob stays shut" eval 'wait_for 60 opens ann "$pw" && closed bob "$(of password "$(cat "$RIG/bob.out")")"'
check "nothing of it runs" eval '[ -z "$(compose ps -aq sso 2>/dev/null)" ]'
out=$(c login "ann@$D" "$pw" "$pw-2"); show "$out"
check "and a client changes the password again" grep -q 'password session: result' <<<"$out"
menv "${settings[@]}" >/dev/null; up; wait_for 240 told || true
check "AUTHENTICATION=keycloak again: the same person; a new password puts the page and the account right" wait_for 60 eval 'n=$(of password "$(browse again ann ann-pw)") && [ -n "$n" ] && opens ann "$n"'
[ $SERVER != ejabberd ] || hooks_whole compose exec -T ejabberd
secrets=$(cat "$state/sso/key" "$state/sso/client-secret"; echo "$pw")
check "no password, key or secret is in the connector's log" eval 'l=$(compose logs sso 2>&1) && grep -q "account=ann" <<<"$l" && ! grep -qF "$secrets" <<<"$l"'
[ $fail = 0 ] && echo "all checks pass" || { echo "some checks FAILED"; compose logs --tail 60 sso 2>&1 | cut -c1-300; }
exit $fail
