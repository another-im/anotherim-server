#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# One sign-on's settings, dry: make env WITH_SSO=yes SSO_PROVIDER=keycloak and WITH_SSO=yes SSO_PROVIDER=oidc on the
# three servers, make dns, compose config, what is refused, another provider,
# off and on again. No image runs. tests/sso.sh is the live one.
#
#   tests/sso-env.sh       `make test-sso-env`
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
D=onesign.test
tmp=$(mktemp -d)
states=
cleanup() { rm -rf "$tmp"; for s in $states; do rm -rf "$root/state/$s"; done; }
on_exit cleanup
printf 'idp-secret\n' > "$tmp/secret"; printf 'bind-secret\n' > "$tmp/ldap"; printf 'two\nlines\n' > "$tmp/two"
menv() { local d=$1; shift; make -C "$root" --no-print-directory -s env DOMAIN=$d IP=192.0.2.61 ENGINE="$ENGINE" IMAGE=localhost/x:1 \
    APUSHD_IMAGE=localhost/x:1 SSO_IMAGE=localhost/sso:1 "$@" 2>&1; }
about() { grep -rqE '(^|[^a-z])(sso|SSO)([^a-zA-Z]|$)' "$@"; }     # (not ProcessOne)
reg() { line "$st/settings.env" REGISTRATION=$1 && line "$st/settings.env" INVITES_ENABLED=$2; }     # reg WORD INVITES
line() { grep -qxF -- "$2" "$1"; }
no() {      # no WHAT WORDS SETTING...: refused with WORDS, and nothing written
    local what=$1 words=$2; shift 2
    out=$(menv no.$D "$@") && { check "$what is refused" false; echo "$out"; rm -rf "$root/state/no.$D"; return; }
    check "$what is refused, and nothing written" eval 'grep -qF -- "$words" <<<"$out" && [ ! -e "$root/state/no.$D/compose.env" ]'
    grep -qF -- "$words" <<<"$out" || echo "      $out"
}
OIDC=(WITH_SSO=yes SSO_PROVIDER=oidc OIDC_ISSUER=https://login.example.com/tenant/v2.0 OIDC_CLIENT_ID=abc OIDC_CLIENT_SECRET_FILE="$tmp/secret")
LDAP=(WITH_SSO=yes SSO_PROVIDER=keycloak LDAP_URL=ldaps://ad.example.com "LDAP_BASE=OU=People,DC=example,DC=com" "LDAP_BIND=CN=reader,DC=example,DC=com" LDAP_KIND=ad LDAP_SECRET_FILE="$tmp/ldap")
states="no.$D"

for s in ejabberd prosody openfire; do
    d=$s.$D st=$root/state/$s.$D; states="$states $d"
    rm -rf "$st"
    menv $d SERVER=$s REGISTRATION_VIA=invite,captcha >/dev/null
    check "$s: without it not a word of it" eval '! about "$st"'
    out=$(menv $d "${OIDC[@]}")
    secret=$(sed -n 's/^EJABBERD_MACRO_SSO_COMPONENT={sso\.'$d': {password: \(o[A-Za-z0-9]*\)}}$/\1/p' "$st/secrets.env")
    check "$s: WITH_SSO=yes SSO_PROVIDER=oidc: the redirect address is said, the secret made and handed over" \
        eval 'grep -q "https://sso.$d/back" <<<"$out" && [ -n "$secret" ] && line "$st/sso/env" "COMPONENT_SECRET=$secret"'
    check "$s: without a rule it is said that everybody there gets in" grep -q "OIDC_ALLOW is not given, so EVERYBODY" <<<"$out"
    port=5354; [ $s != openfire ] || port=5347
    check "$s: the connector's settings, 0600" eval 'line "$st/sso/env" "SSO_SERVER=$s:$port" && line "$st/sso/env" OIDC_ISSUER=https://login.example.com/tenant/v2.0 &&
        line "$st/sso/env" OIDC_CLIENT_SECRET=idp-secret && line "$st/compose.env" SSO_PROVIDER=oidc && [ "$(stat -c %a "$st/sso/env" "$st/sso/key" "$st/sso/client-secret" | sort -u)" = 600 ]'
    case $s in ejabberd) f=settings.env ;; *) f=settings.env; check "$s: the server has the component's secret" line "$st/$s.env" "SSO_SECRET=$secret" ;; esac
    check "$s: the server is told" line "$st/$f" SSO=1
    check "$s: registration, which was open to whoever computes, is closed, and nobody invites" reg closed 0
    key=$(cat "$st/sso/key")
    menv $d >/dev/null
    check "$s: a second make env keeps it as it is" eval 'line "$st/compose.env" SSO_PROVIDER=oidc && line "$st/sso/env" OIDC_CLIENT_ID=abc && [ "$(cat "$st/sso/key")" = "$key" ] && line "$st/sso/env" "SSO_KEY=$key"'
    out=$(menv $d WITH_SSO=yes SSO_PROVIDER=keycloak || true)
    check "$s: another provider is refused until it is meant" eval 'grep -q SSO_OTHER_PROVIDER=yes <<<"$out" && line "$st/compose.env" SSO_PROVIDER=oidc'
    menv $d "${LDAP[@]}" SSO_OTHER_PROVIDER=1 >/dev/null
    check "$s: our own Keycloak, with the directory" eval 'line "$st/sso/env" OIDC_ISSUER=https://id.$d/realms/main && line "$st/sso/keycloak.env" LDAP_SECRET=bind-secret &&
        line "$st/sso/env" LDAP_SECRET=bind-secret && ! grep -q idp-secret "$st/sso/env" && grep -q "^COMPOSE_FILE=.*compose.keycloak.yaml" "$st/compose.env"'
    cfg=$(cd "$root" && $COMPOSE --env-file "$st/compose.env" config 2>&1) || echo "$cfg" | tail -5
    check "$s: compose takes it: five services of ours, two ports, on the loopback" eval '[ "$(grep -cE "^  (sso|keycloak|keycloak-db|keycloak-setup):$" <<<"$cfg")" -ge 4 ] &&
        grep -q "published: \"5447\"" <<<"$cfg" && grep -q "published: \"5448\"" <<<"$cfg" && [ "$(grep -B3 -E "published: \"544[78]\"" <<<"$cfg" | grep -c "host_ip: 127.0.0.1")" = 2 ]'
    out=$(make -C "$root" --no-print-directory -s dns DOMAIN=$d IP=192.0.2.61)
    check "$s: make dns has sso and id" eval 'grep -qE "^sso +IN A" <<<"$out" && grep -qE "^id +IN A" <<<"$out"'
    out=$(make -C "$root" --no-print-directory -s show DOMAIN=$d ENGINE="$ENGINE")
    check "$s: make show says which, and where accounts come from" eval 'grep -qE "WITH_SSO: one sign-on.*" <<<"$out" && grep -qE "SSO_PROVIDER=keycloak" <<<"$out" && grep -qE "REGISTRATION +closed: people get their accounts at https://sso.$d" <<<"$out"'
    was=$(cksum "$st/settings.env" "$st/compose.env")
    for w in REGISTRATION=restricted REGISTRATION=open "REGISTRATION_VIA=invite captcha" REGISTRATION_LAN=10.0.0.0/8 ENABLE_INVITES=1; do
        out=$(menv $d "$w" || true)
        check "$s: $w beside it is refused, nothing written" eval 'grep -q "${w%%=*}.* does not go with WITH_SSO=yes: people get their accounts at https://sso.$d" <<<"$out" && [ "$(cksum "$st/settings.env" "$st/compose.env")" = "$was" ]'
    done
    check "$s: REGISTRATION=closed beside it is what there is" menv $d REGISTRATION=closed ENABLE_INVITES=0 >/dev/null
    out=$("$root/scripts/invite.sh" $d 2>&1 || true)
    check "$s: invite.sh says where people get their accounts" grep -q "get their accounts at https://sso.$d" <<<"$out"
    out=$(menv $d WITH_SSO=no)
    check "$s: off: registration stays closed, and how to have invitations again is said" eval 'reg closed 0 && grep -q "REGISTRATION=restricted ENABLE_INVITES=yes" <<<"$out"'
    check "$s: off: nothing of it is run, its files stay" eval '! about "$st/compose.env" && ! about "$st/settings.env" && [ "$(cat "$st/sso/key")" = "$key" ]'
    menv $d WITH_SSO=yes SSO_PROVIDER=keycloak >/dev/null
    menv $d WITH_SSO=no REGISTRATION=restricted ENABLE_INVITES=1 >/dev/null; menv $d >/dev/null
    check "$s: by invitation again, kept" reg restricted 1
    menv $d WITH_SSO=yes SSO_PROVIDER=keycloak >/dev/null
    check "$s: and on again with the same key and directory" eval 'line "$st/sso/env" "SSO_KEY=$key" && line "$st/sso/env" LDAP_URL=ldaps://ad.example.com'
done

# an authority of one's own: the connector and Keycloak have it, and are made anew with another file
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 -subj /CN=ours -keyout "$tmp/ca.key" -out "$tmp/ca.crt" 2>/dev/null
d=ca.$D st=$root/state/ca.$D states="$states ca.$D"
reads() { (cd "$root" && $COMPOSE --env-file "$st/compose.env" config --format json) | python3 -c '
import json, sys
for n, s in sorted(json.load(sys.stdin)["services"].items()):
    if any(v["target"] == "/ca" and v["source"].endswith("/tls-ca") for v in s.get("volumes", [])): print(n + "=" + s["labels"]["tls-ca"], end=" ")'; }
menv $d WITH_SSO=yes SSO_PROVIDER=keycloak >/dev/null
check "no authority of one's own: they start all the same" [ "$(reads)" = "keycloak= sso= " ]
menv $d TLS_CA_BUNDLE="$tmp/ca.crt" >/dev/null; sum=$(cksum < "$tmp/ca.crt" | cut -d' ' -f1)
check "with TLS_CA_BUNDLE both have it" eval 'cmp -s "$tmp/ca.crt" "$st/tls-ca/ca.pem" && [ "$(reads)" = "keycloak=$sum sso=$sum " ]'

# files with one sign-on: Nextcloud and the connector know each other, over a network of their own
for s in ejabberd prosody openfire; do
    d=disk-$s.$D st=$root/state/disk-$s.$D; states="$states $d"; rm -rf "$st"
    mkdir -p "$st/nextcloud/run"; : > "$st/nextcloud/run/signin-token"      # (else make env runs the image)
    out=$(menv $d SERVER=$s WITH_SSO=yes SSO_PROVIDER=keycloak WITH_NEXTCLOUD=1 NEXTCLOUD_SIGNIN_IMAGE=localhost/x:1 ENGINE="$here/compat/engine") || echo "$out"
    check "$s: with Nextcloud each is told of the other" eval 'line "$st/sso/env" "SSO_DISK=https://cloud.$d" && line "$st/sso/disk.env" "NEXTCLOUD_SSO_TOKEN=$(cat "$st/sso/disk-token")" &&
        line "$st/sso/disk.env" "NEXTCLOUD_SSO_URL=https://sso.$d" && [ "$(stat -c %a "$st/sso/disk.env")" = 600 ]'
    cfg=$(cd "$root" && $COMPOSE --env-file "$st/compose.env" config 2>&1) || echo "$cfg" | tail -5
    check "$s: compose gives it to Nextcloud and its cron alone, on a closed network" eval '[ "$(grep -c "NEXTCLOUD_SSO_TOKEN: " <<<"$cfg")" = 2 ] && grep -A3 "^  sso-disk:" <<<"$cfg" | grep "internal: true" >/dev/null'
    no_disk() { [ "$(grep -c "compose.nextcloud.yaml" "$st/compose.env")" = 0 ] && ! grep -q "^SSO_DISK=" "$st/sso/env"; }
    menv $d WITH_NEXTCLOUD=0 >/dev/null
    check "$s: without Nextcloud the connector does not name it" no_disk
    menv $d WITH_NEXTCLOUD=1 NEXTCLOUD_SIGNIN_IMAGE=localhost/x:1 ENGINE="$here/compat/engine" WITH_SSO=no >/dev/null
    check "$s: Nextcloud without one sign-on knows no connector" eval '! grep -q components/sso "$st/compose.env"'
done
no "a port of Nextcloud's" "is 5449, as NEXTCLOUD_PORT" WITH_SSO=yes SSO_PROVIDER=keycloak SSO_PORT=5449 WITH_NEXTCLOUD=1 NEXTCLOUD_SIGNIN_IMAGE=localhost/x:1 ENGINE="$here/compat/engine"

no "a provider without one sign-on" "SSO_PROVIDER is for WITH_SSO=yes" SSO_PROVIDER=oidc
no "a provider there is none of" "SSO_PROVIDER is keycloak, our own, or oidc" WITH_SSO=yes SSO_PROVIDER=ldap
no "the old name beside another word" "AUTHENTICATION=keycloak says SSO_PROVIDER=keycloak too, and SSO_PROVIDER=oidc is given" AUTHENTICATION=keycloak SSO_PROVIDER=oidc
no "oidc without an issuer" "needs OIDC_ISSUER" WITH_SSO=yes SSO_PROVIDER=oidc
no "oidc without a secret" "needs OIDC_CLIENT_SECRET_FILE" WITH_SSO=yes SSO_PROVIDER=oidc OIDC_ISSUER=https://x.example OIDC_CLIENT_ID=a
no "a plain http issuer" "https address" "${OIDC[@]}" OIDC_ISSUER=http://x.example
no "everybody's Entra" "many companies" "${OIDC[@]}" OIDC_ISSUER=https://login.microsoftonline.com/common/v2.0
no "Google without a rule" "everybody has an account there" "${OIDC[@]}" OIDC_ISSUER=https://accounts.google.com
no "a secret of two lines" "in one line" "${OIDC[@]}" OIDC_CLIENT_SECRET_FILE="$tmp/two"
no "half a rule" "claim=value" "${OIDC[@]}" OIDC_ALLOW=groups
no "a directory beside oidc" "goes with SSO_PROVIDER=keycloak" "${OIDC[@]}" LDAP_URL=ldaps://x
no "a directory of no kind" "LDAP_KIND is ad" "${LDAP[@]}" LDAP_KIND=
no "a directory without a base" "needs LDAP_BASE" "${LDAP[@]}" LDAP_BASE=
no "a client given to our own Keycloak" "go with SSO_PROVIDER=oidc" WITH_SSO=yes SSO_PROVIDER=keycloak OIDC_CLIENT_ID=x
# --- beside mail: the mail host asks the connector over a network of the two, where the mail part has one
d=mail.$D st=$root/state/mail.$D; states="$states $d"; rm -rf "$st"
mkdir -p "$st/deltagram"; for f in key dkim.pem dkim.txt; do echo x > "$st/deltagram/$f"; done      # (else make env runs the image)
mail=(WITH_MAIL=1 MAIL_ADMIN=ann ENGINE="$here/compat/engine" DELTAGRAM_IMAGE=localhost/x:1 DELTAGRAM_MAIL_IMAGE=localhost/x:1 MAILHOST_IMAGE=localhost/x:1)
if out=$(menv $d WITH_SSO=yes SSO_PROVIDER=keycloak "${mail[@]}"); then
    has=$(cd "$root" && cat $(sed -n 's/^compose_ejabberd=//p' components/deltagram/component | tr : ' ') | grep -c '^  mailhost:' || true)
    cfg=$(cd "$root" && $COMPOSE --env-file "$st/compose.env" config 2>&1) && rc=0 || { rc=$?; echo "$cfg" | tail -5; }
    check "with the mail part compose takes both (its mail host: $has)" [ $rc = 0 ]
    if [ "$has" != 0 ]; then
        check "the mail host has the address and a token of its own, on a closed network" eval 'grep -q "SSO_PEOPLE_URL: http://sso:8081/people" <<<"$cfg" && line "$st/sso/env" "SSO_MAIL_TOKEN=$(cat "$st/sso/mail-token")" && ! line "$st/sso/env" "SSO_DISK_TOKEN=$(cat "$st/sso/mail-token")" && grep -A3 "^  sso-mail:" <<<"$cfg" | grep "internal: true" >/dev/null'
    else check "without a mail host nothing asks" eval '! grep -q compose.mail.yaml "$st/compose.env" && ! grep -q SSO_MAIL_TOKEN "$st/sso/env"'; fi
else echo "$out"; check "make env takes the mail part beside one sign-on" false; fi

no "the limits asked of our own Keycloak by hand" "ENABLE_SSO_QUOTA is for SSO_PROVIDER=oidc" WITH_SSO=yes SSO_PROVIDER=keycloak ENABLE_SSO_QUOTA=1
no "a word for them" "ENABLE_SSO_QUOTA is yes or no" "${OIDC[@]}" ENABLE_SSO_QUOTA=much
menv no.$D "${OIDC[@]}" >/dev/null; cp "$root/state/no.$D/sso/env" "$tmp/oidc"; menv no.$D OIDC_QUOTA=yes >/dev/null; menv no.$D >/dev/null; cp "$root/state/no.$D/sso/env" "$tmp/oidc1"; rm -rf "$root/state/no.$D"
check "our own Keycloak says them, another provider when it is told" eval 'line "$root/state/ejabberd.$D/sso/env" OIDC_QUOTA=1 && line "$tmp/oidc" OIDC_QUOTA=0 && line "$tmp/oidc1" OIDC_QUOTA=1'

# quota.sh asks the connector first (a stand-in for compose: what the connector and ejabberd would answer)
d=ejabberd.$D
printf '%s\n' '#!/bin/sh' 'case "$*" in' '*"ctl limits ann"*) echo "{\"files\":\"5G\"}" ;;' '*"ctl limits"*) echo "{}" ;;' \
    '*ejabberdctl*) echo "$*" >> "'"$tmp"'/ran"; echo "{\"account\":\"x\"}" ;;' esac > "$tmp/compose"; chmod +x "$tmp/compose"
quota() { : > "$tmp/ran"; COMPOSE="$tmp/compose" "$root/scripts/quota.sh" $d "$@" 2>&1; }
for w in "set ann files 7G" "set ann uploads 7G" "reset ann files" "reset ann"; do
    out=$(quota $w || true); check "quota.sh $w: the provider's, said and not done" eval 'grep -q "ann.s limit of files is the provider.s (5G)" <<<"$out" && [ ! -s "$tmp/ran" ]'
done
out=$(quota get ann); check "quota.sh get ann names whose it is" eval 'grep -q "the limit of files is the provider.s: 5G" <<<"$out" && grep -q account_quota_get "$tmp/ran"'
for w in "set ann files 5G" "set ann messages 64M --yes" "set bob files 7G" "reset bob"; do
    out=$(quota $w); check "quota.sh $w: done" eval 'grep -q "account_quota_\(set\|reset\)" "$tmp/ran" && ! grep -q provider <<<"$out"'
done

# a cluster: the connector on the first host, told of every node; the others shut registration as well, by the first one's secrets
mkdir -p "$tmp/up"; states="$states cl.$D"; st=$root/state/cl.$D; rm -rf "$st"
cl=(ENABLE_CLUSTER=1 "CLUSTER_NODES=10.0.0.1 10.0.0.2" UPLOAD_DIR="$tmp/up")
out=$(menv cl.$D "${cl[@]}" CLUSTER_NODE=10.0.0.1 WITH_SSO=yes SSO_PROVIDER=keycloak) || echo "$out"
check "a cluster, the first host: the connector looks for a node that lives, and knows them all" eval 'line "$st/sso/env" SSO_SERVER=nodes:5354 && [ "$(grep -A4 "^  sso:" "$st/compose.nodes.yaml" | grep -c "nodes:10.0.0.[12]")" = 2 ]'
cfg=$(cd "$root" && $COMPOSE --env-file "$st/compose.env" config 2>&1) || echo "$cfg" | tail -5
check "its port is open on each node's own address alone" eval 'grep -B4 "published: \"5354\"" <<<"$cfg" | grep "host_ip: 10.0.0.1" >/dev/null'
other=(CLUSTER_NODE=10.0.0.2 CLUSTER_SEED=10.0.0.1 SQL_HOST=10.0.0.1)
cp -r "$st" "$tmp/cl"; sed -i '/SSO_COMPONENT/d' "$st/secrets.env"; rm -r "$st/sso"
out=$(menv cl.$D "${cl[@]}" "${other[@]}" WITH_SSO=yes SSO_PROVIDER=keycloak || true)
check "another host without the first one's secrets is refused, and told what to copy" eval 'grep -q "copy state/cl.$D/secrets.env from there" <<<"$out" && line "$st/compose.env" CLUSTER_NODE=10.0.0.1'
cp "$tmp/cl/secrets.env" "$st/secrets.env"
out=$(menv cl.$D "${cl[@]}" "${other[@]}" WITH_SSO=yes SSO_PROVIDER=keycloak) || echo "$out"
check "with them: nothing of it runs there, and the server is told all the same" eval '! grep "^COMPOSE_FILE=.*components/sso" "$st/compose.env" >/dev/null && line "$st/settings.env" SSO=1 && line "$st/settings.env" REGISTRATION=closed &&
    [ ! -e "$st/sso" ] && cmp -s "$st/secrets.env" "$tmp/cl/secrets.env" && grep -q "runs on the host with ENABLE_CLUSTER_PARTS=yes" <<<"$out"'
menv cl.$D >/dev/null; check "nor with the next make env, and no key is made there" eval '[ ! -e "$st/sso" ] && line "$st/settings.env" SSO=1 && line "$st/compose.env" SSO_PROVIDER=keycloak'
cp -r "$tmp/cl/sso" "$st/sso"; out=$(menv cl.$D)
check "a key that came along is named, to be deleted" grep -q "does not need it: .*delete it here" <<<"$out"
check "and ctl.sh says where to ask" eval 'grep -q "ask on the one with ENABLE_CLUSTER_PARTS=yes" <<<"$("$root/components/sso/ctl.sh" cl.$D list 2>&1 || true)"'
no "one port twice" "are both 5450" WITH_SSO=yes SSO_PROVIDER=keycloak SSO_PORT=5450 KEYCLOAK_PORT=5450
no "a port of another part" "is 5446, as WEB_PORT" WITH_SSO=yes SSO_PROVIDER=keycloak SSO_PORT=5446 WITH_WEB=1
menv no.$D "${OIDC[@]}" "OIDC_ALLOW=groups=chat,hd=example.com" OIDC_NAME=email >/dev/null
check "a good rule and another claim, and nothing to warn of" eval '! grep -q EVERYBODY <<<"$(menv no.$D)" && line "$root/state/no.$D/sso/env" OIDC_ALLOW=groups=chat,hd=example.com && line "$root/state/no.$D/sso/env" OIDC_NAME=email'
exit $fail
