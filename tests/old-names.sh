#!/usr/bin/env bash
# Every old name of a setting (scripts/old-names), at every goal that takes settings, says and does what the new
# name does: make env, make setup, make setup with IMPORT and with IMPORT_DRY_RUN=yes, make dns. So a guard of one of
# them that reads a setting before the old names are translated is found here. Both are run, and what they say,
# whether they refuse, and the settings they write are compared. And make forget, which refuses its old name.
# No container (tests/compat/engine stands for the engine). ~2 min.
#
#   tests/old-names.sh      `make test-old-names`
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
unset SERVERS SERVER IMAGE
tmp=$(mktemp -d)
[ -d "$tmp" ] || exit 1
on_exit 'rm -rf -- "$tmp"'
mkdir "$tmp/t" "$tmp/out" "$tmp/dump"
tar -C "$root" --exclude=./state --exclude=./.git --exclude=./dist -cf - . | tar -xf - -C "$tmp/t"
printf '#!/bin/sh\n' > "$tmp/dnsq"; chmod +x "$tmp/dnsq"        # no record is there
mkdir "$tmp/bin"; printf '#!/bin/sh\n' > "$tmp/bin/sleep"; chmod +x "$tmp/bin/sleep"     # (nothing comes up here that could be waited for)
echo '{"format":1,"hosts":{}}' > "$tmp/dump/manifest.json"
echo key > "$tmp/key"
# OLD | NEW, each with what it needs beside it. Written out here, not taken from the table
cat > "$tmp/pairs" <<P
MORE_DOMAINS=b.example.org,c.example.net|DOMAINS=@D@,b.example.org,c.example.net
DOMAIN_MORE=b.example.org|DOMAINS=@D@,b.example.org
CERTS=acme|TLS_CERTS=acme
CERTS=perhaps|TLS_CERTS=perhaps
ACME_URL=https://ca.example/dir CERTS=acme|TLS_ACME_URL=https://ca.example/dir TLS_CERTS=acme
WEB=0|WITH_WEB=no
WEB_ENABLED=yes|WITH_WEB=yes
PUSH_ENABLED=no|WITH_PUSH=no
PUSH_SERVICE=none|WITH_PUSH=no
ROOMS=mux|WITH_MUX=yes
ROOMS=muc|WITH_MUX=no
MUX=1|WITH_MUX=yes
TACKYGRAM=1|WITH_TELEGRAM=yes
WITH_TACKYGRAM=yes|WITH_TELEGRAM=yes
WITH_TACKYGRAM=perhaps|WITH_TELEGRAM=perhaps
DELTAGRAM=1|WITH_MAIL=yes
WITH_DELTAGRAM=yes|WITH_MAIL=yes
WEBMAIL_ENABLED=yes WITH_DELTAGRAM=yes|WITH_WEBMAIL=yes WITH_MAIL=yes
WEBMAIL_ENABLED=yes|WITH_WEBMAIL=yes
MATRIGRAM=1|WITH_MATRIX=yes
WITH_MATRIGRAM=yes|WITH_MATRIX=yes
NTFY=1|WITH_NTFY=yes
SIP=1|WITH_SIP=yes
MAILHOST=1|WITH_MAILHOST=yes
SYNAPSE=1|WITH_SYNAPSE=yes
AUTHENTICATION=local|WITH_SSO=no
AUTHENTICATION=keycloak|WITH_SSO=yes SSO_PROVIDER=keycloak
AUTHENTICATION=oidc OIDC_ISSUER=https://login.example.com OIDC_CLIENT_ID=c OIDC_CLIENT_SECRET_FILE=$tmp/key|WITH_SSO=yes SSO_PROVIDER=oidc OIDC_ISSUER=https://login.example.com OIDC_CLIENT_ID=c OIDC_CLIENT_SECRET_FILE=$tmp/key
TG_API_ID=1 TG_API_HASH=0123456789abcdef0123456789abcdef WITH_TELEGRAM=yes|TELEGRAM_API_ID=1 TELEGRAM_API_HASH=0123456789abcdef0123456789abcdef WITH_TELEGRAM=yes
TACKYGRAM_HTTPS_PORT=5555 WITH_TELEGRAM=yes|TELEGRAM_HTTPS_PORT=5555 WITH_TELEGRAM=yes
TACKYGRAM_CALL_PORTS=50400-50499 WITH_TELEGRAM=yes|TELEGRAM_CALL_PORTS=50400-50499 WITH_TELEGRAM=yes
TACKYGRAM_CALL_IP=192.0.2.9 WITH_TELEGRAM=yes|TELEGRAM_CALL_IP=192.0.2.9 WITH_TELEGRAM=yes
TACKYGRAM_CALL_STUN=stun:s.example:3478 WITH_TELEGRAM=yes|TELEGRAM_CALL_STUN=stun:s.example:3478 WITH_TELEGRAM=yes
TACKYGRAM_TEST_DC=1 WITH_TELEGRAM=yes|ENABLE_TELEGRAM_TEST=yes WITH_TELEGRAM=yes
TELEGRAM_TEST_DC=yes WITH_TELEGRAM=yes|ENABLE_TELEGRAM_TEST=yes WITH_TELEGRAM=yes
FCM_KEY=$tmp/nothing|PUSH_FCM_KEY=$tmp/nothing
APNS_KEY_ID=ABC123 APNS_TEAM_ID=TEAM42 IOS_BUNDLE=org.example.app|PUSH_APNS_KEY_ID=ABC123 PUSH_APNS_TEAM_ID=TEAM42 PUSH_APNS_BUNDLE=org.example.app
FPUSH_KEYS=$tmp/nothing PUSH_SERVICE=fpush|PUSH_FPUSH_KEYS=$tmp/nothing PUSH_SERVICE=fpush
UPLOAD_QUOTA=2G|QUOTA_FILES=2G
MESSAGE_QUOTA=lots|QUOTA_MESSAGES=lots
UPLOAD_DELETE=no|ENABLE_UPLOAD_DELETE=no
FEDERATION=no|ENABLE_FEDERATION=no
FEDERATION=a.example,b.example|ENABLE_FEDERATION=yes FEDERATION_DOMAINS=a.example,b.example
MODE=cluster|ENABLE_CLUSTER=yes
MODE=cluster NODE=10.0.0.1 CLUSTER=10.0.0.1,10.0.0.2 SEED=10.0.0.2 ERL_DIST_PORT=5211|ENABLE_CLUSTER=yes CLUSTER_NODE=10.0.0.1 CLUSTER_NODES=10.0.0.1,10.0.0.2 CLUSTER_SEED=10.0.0.2 CLUSTER_PORT=5211
CLUSTER_ENABLED=yes|ENABLE_CLUSTER=yes
PARTS_HERE=0|ENABLE_CLUSTER_PARTS=no
CLUSTER_PARTS=no|ENABLE_CLUSTER_PARTS=no
NOFILE=65536|SERVER_NOFILE=65536
HEAP=1g SERVER=openfire|ENV_VARS=HEAP=1g SERVER=openfire
SQL_SSL=1|ENABLE_SQL_TLS=yes
CAPTCHA_ENABLED=no|ENABLE_CAPTCHA=no
CAPTCHA_ENABLED=image|ENABLE_CAPTCHA=yes CAPTCHA_TYPE=image
POW_DIFFICULTY=0|ENABLE_CAPTCHA=no
POW_DIFFICULTY=7|CAPTCHA_DIFFICULTY=7
REGISTRATION_TIMEOUT=60|REGISTRATION_INTERVAL=60
OPEN_REGISTRATION=0|REGISTRATION_VIA=invite
USER_INVITES=0|ENABLE_INVITES=no
INVITES_ENABLED=no|ENABLE_INVITES=no
GUESTS_ENABLED=yes ROOMS=mux|ENABLE_GUESTS=yes WITH_MUX=yes
GUESTS_ENABLED=yes|ENABLE_GUESTS=yes
ANONYMOUS_POW=7 GUESTS_ENABLED=yes ROOMS=mux|GUESTS_DIFFICULTY=7 ENABLE_GUESTS=yes WITH_MUX=yes
MUX_WEB=https://im.example.net/ GUESTS_ENABLED=yes ROOMS=mux|GUESTS_WEB=https://im.example.net/ ENABLE_GUESTS=yes WITH_MUX=yes
ROOMS_BY_JOIN=1|ENABLE_ROOMS_BY_JOIN=yes
MAIL_FOR_EVERYBODY=1 DELTAGRAM=1|ENABLE_MAIL_FOR_STRANGERS=yes WITH_MAIL=yes
NTFY_ACCOUNTS=1 NTFY=1|ENABLE_NTFY_ACCOUNTS=yes WITH_NTFY=yes
NEXTCLOUD_LINKS=1 WITH_NEXTCLOUD=yes|ENABLE_NEXTCLOUD_LINKS=yes WITH_NEXTCLOUD=yes
SIP_SRTP=1 SIP=1|ENABLE_SIP_SRTP=yes WITH_SIP=yes
SIP_FOLLOW=1 SIP=1|ENABLE_SIP_FOLLOW=yes WITH_SIP=yes
OIDC_QUOTA=1 AUTHENTICATION=keycloak|ENABLE_SSO_QUOTA=yes WITH_SSO=yes SSO_PROVIDER=keycloak
P
check "every old name of scripts/old-names is asked here" \
    [ -z "$(comm -23 <(grep -oE '^[A-Z][A-Z0-9_]*' "$root/scripts/old-names" | sort -u) <(cut -d'|' -f1 "$tmp/pairs" | tr ' ' '\n' | sed 's/=.*//' | sort -u) | xargs)" ]

# one GOAL SETTINGS DOMAIN FILE: what it says and writes, the domain and what is random taken out
one() {
    local goal=$1 d=$3 f=$4 g rc=0; local -a s
    read -ra s <<<"${2//@D@/$d}"
    case $goal in import) g="setup IMPORT=$tmp/dump" ;; dry-run) g="setup IMPORT=$tmp/dump IMPORT_DRY_RUN=yes" ;; *) g=$goal ;; esac
    setsid -w env PATH="$tmp/bin:$PATH" DNSQ="$tmp/dnsq" make -C "$tmp/t" --no-print-directory -s $g DOMAIN="$d" IP=192.0.2.8 ADMIN_PASSWORD=long-secret-word UP_WAIT=0 \
        ENGINE="$here/compat/engine" COMPOSE="echo compose-would-run" REGISTRY=registry.example.org/im "${s[@]}" > "$f.raw" 2>&1 </dev/null || rc=$?
    { echo "ended with $rc"; grep -v 'the old name is understood until' "$f.raw" || :
      for x in compose.env settings.env; do [ ! -f "$tmp/t/state/$d/$x" ] || sed "s/^/$x: /" "$tmp/t/state/$d/$x"; done
      if [ -d "$tmp/t/state/$d" ]; then (cd "$tmp/t/state/$d" && find . -type f | sort); else echo "nothing written"; fi
    } | sed -E "s/$d/@D@/g; s/(MATRIGRAM_CONFIG=)[0-9a-f]{16}$/\\1a sum over the domain and its secret/" > "$f"
}
export -f one; export tmp here
n=0
for goal in env setup import dry-run dns; do
    n=0
    while IFS='|' read -r a b; do
        n=$((n + 1))
        # (domains of one length: a table's columns are the same)
        printf '%s\0%s\0%s\0%s\0' "$goal" "$a" "o$((n + 100)).example.org" "$tmp/out/$goal.$n.old" "$goal" "$b" "n$((n + 100)).example.org" "$tmp/out/$goal.$n.new"
    done < "$tmp/pairs" | xargs -0 -n 4 -P "${JOBS:-$(nproc)}" bash -c 'one "$@"' one
    n=0
    while IFS='|' read -r a b; do
        n=$((n + 1)) o=$tmp/out/$goal.$n.old
        if diff "$o" "${o%.old}.new" > "$tmp/diff" && grep -q "${a%%=*}.* is .* now; the old name is understood" "$o.raw"; then echo "ok    make $goal ${a%% OIDC_ISSUER*}: as ${b%% OIDC_ISSUER*}, and said"
        else fail=1; echo "FAIL  make $goal $a: as $b, and said"; head -8 "$tmp/diff" | cut -c1-260; fi
    done < "$tmp/pairs"
    for x in "$tmp"/t/state/*; do rm -rf -- "$x"; done
done
# the guards were reached: some were refused by each goal, and a sign-on was, by the import's own words
for goal in env setup import dry-run; do check "make $goal refused something by itself" grep -qlE '^make (env|setup): ' $(grep -lx 'nothing written' "$tmp/out/$goal".*.old); done
for goal in import dry-run; do check "make setup with IMPORT ($goal) and AUTHENTICATION=keycloak: refused in the import's words" \
    grep -q "with WITH_SSO=yes they sign on elsewhere" "$tmp/out/$goal.$(grep -n '^AUTHENTICATION=keycloak' "$tmp/pairs" | cut -d: -f1).old"; done
mkdir -p "$tmp/t/state/f.example.org"; printf 'SERVER=ejabberd\nENABLE_CLUSTER=1\nCLUSTER_NODE=10.0.0.1\n' > "$tmp/t/state/f.example.org/compose.env"
for w in NODE=10.0.0.3 "NODE=10.0.0.3 CLUSTER_NODE=10.0.0.2"; do
    out=$(make -C "$tmp/t" --no-print-directory -s forget DOMAIN=f.example.org COMPOSE="echo compose-would-run" $w 2>&1) && rc=0 || rc=$?
    check "make forget $w: refused with the new name, and nothing done" eval '[ $rc != 0 ] && grep -q "NODE is .*old name" <<<"$out" && ! grep -q compose-would-run <<<"$out"'
done
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
