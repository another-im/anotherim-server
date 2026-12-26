#!/bin/bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# In Keycloak's own image, once at each make up (compose.keycloak.yaml): the
# realm `main` when there is none, then the connector's client and the
# directory, as state/<domain>/sso/keycloak.env has them. It signs in with a
# client of its own (`make-env`, made at Keycloak's first start), so the
# administrator's password can be changed at will.
set -euo pipefail
export HOME=/tmp
kc() { /opt/keycloak/bin/kcadm.sh "$@" --config /tmp/kcadm; }
# (the secret by the environment: a command line is every process's to read)
KC_CLI_CLIENT_SECRET=$KC_BOOTSTRAP_ADMIN_CLIENT_SECRET kc config credentials --server http://keycloak:8080 --realm master \
    --client "$KC_BOOTSTRAP_ADMIN_CLIENT_ID"

if ! kc get realms/main --fields realm >/dev/null 2>&1; then
    kc create realms -f /setup/realm.json
fi

# put KIND ID FILE: made, or changed to what FILE says
put() { if [ -n "$2" ]; then kc update "$1/$2" -r main -m -f "$3"; else kc create "$1" -r main -f "$3"; fi; }
first() { tr -d '"\r' | sed -n 1p; }      # (to the end: with pipefail a reader that leaves early makes the writer fail)
umask 077

cat > /tmp/client.json <<JSON
{"clientId": "anotherim", "name": "Chat, mail and files", "enabled": true, "protocol": "openid-connect",
 "publicClient": false, "secret": "$OIDC_CLIENT_SECRET", "redirectUris": ["https://sso.$SSO_DOMAIN/back"], "baseUrl": "https://sso.$SSO_DOMAIN/",
 "standardFlowEnabled": true, "implicitFlowEnabled": false, "directAccessGrantsEnabled": false, "serviceAccountsEnabled": false,
 "attributes": {"pkce.code.challenge.method": "S256"}}
JSON
id=$(kc get clients -r main -q clientId=anotherim --fields id --format csv | first)
put clients "$id" /tmp/client.json

# what the token says beside the name, each made once: one that is there may have been changed by hand
id=$(kc get clients -r main -q clientId=anotherim --fields id --format csv | first)
there=$(kc get "clients/$id/protocol-mappers/models" -r main --fields name --format csv | tr -d '"\r')
mapper() { # mapper NAME KIND CONFIG
    ! grep -qxF "$1" <<<"$there" || return 0
    printf '{"name": "%s", "protocol": "openid-connect", "protocolMapper": "%s", "config": {"claim.name": "%s", "id.token.claim": "true", "access.token.claim": "false", "userinfo.token.claim": "true", %s}}' \
        "$1" "$2" "$1" "$3" > /tmp/mapper.json
    kc create "clients/$id/protocol-mappers/models" -r main -f /tmp/mapper.json
}
mapper groups oidc-group-membership-mapper '"full.path": "false"'
# the limits of files and messages (docs/sso.md): the person's own and those of all their groups, of which the connector takes the largest
for q in quota_files quota_messages; do
    mapper $q oidc-usermodel-attribute-mapper '"user.attribute": "'$q'", "jsonType.label": "String", "multivalued": "true", "aggregate.attrs": "true"'
done
# and the two attributes in the people's profile, which the administrator alone sees and changes: whoever could write their own would give
# themselves the disk
kc get users/profile -r main > /tmp/profile.json
for q in "quota_messages:Messages: limit (256M, unlimited)" "quota_files:Files: limit (5G, unlimited)"; do
    ! grep -q "\"${q%%:*}\"" /tmp/profile.json || continue
    a='{"name": "'${q%%:*}'", "displayName": "'${q#*:}'", "multivalued": false, "permissions": {"view": ["admin"], "edit": ["admin"]}, "validations": {"pattern": {"pattern": "^(unlimited|0|[1-9][0-9]*[KMGT]?)$", "error-message": "a size such as 500M or 5G, or unlimited"}}},'
    tr -d '\n' < /tmp/profile.json | sed "s/\"attributes\" *: *\[/&$(sed 's/[&/\\]/\\&/g' <<<"$a")/" > /tmp/profile.new
    grep -q "\"${q%%:*}\"" /tmp/profile.new || { echo "keycloak-setup: the people's profile is not as expected: no ${q%%:*} there"; exit 1; }
    mv /tmp/profile.new /tmp/profile.json; changed=1
done
[ -z "${changed:-}" ] || kc update users/profile -r main -f /tmp/profile.json

id=$(kc get components -r main -q name=company-directory -q type=org.keycloak.storage.UserStorageProvider --fields id --format csv | first)
if [ -n "${LDAP_URL:-}" ]; then
    case $LDAP_KIND in
        ad) user=sAMAccountName rdn=cn uuid=objectGUID classes='person, organizationalPerson, user' ;;
        *) user=uid rdn=uid uuid=entryUUID classes='inetOrgPerson' ;;
    esac
    case $LDAP_URL in ldaps:*) starttls=false ;; *) starttls=true ;; esac
    realm=$(kc get realms/main --fields id --format csv | first)
    json() { local s=${1//\\/\\\\}; printf '%s' "${s//\"/\\\"}"; }
    # removeInvalidUsersEnabled=false: who leaves the directory is refused and
    # not forgotten, so that whoever comes back is the same person here.
    # trustEmail: the addresses there are the operator's to give, so they count as verified
    cat > /tmp/ldap.json <<JSON
{"name": "company-directory", "providerId": "ldap", "providerType": "org.keycloak.storage.UserStorageProvider", "parentId": "$realm",
 "config": {"enabled": ["true"], "priority": ["0"], "vendor": ["$LDAP_KIND"], "editMode": ["READ_ONLY"], "importEnabled": ["true"],
  "removeInvalidUsersEnabled": ["false"], "syncRegistrations": ["false"], "trustEmail": ["true"],
  "connectionUrl": ["$(json "$LDAP_URL")"], "startTls": ["$starttls"], "useTruststoreSpi": ["always"],
  "authType": ["simple"], "bindDn": ["$(json "$LDAP_BIND")"], "bindCredential": ["$(json "$LDAP_SECRET")"],
  "usersDn": ["$(json "$LDAP_BASE")"], "searchScope": ["2"], "customUserSearchFilter": ["$(json "${LDAP_FILTER:-}")"],
  "usernameLDAPAttribute": ["$user"], "rdnLDAPAttribute": ["$rdn"], "uuidLDAPAttribute": ["$uuid"], "userObjectClasses": ["$classes"],
  "connectionTimeout": ["5000"], "readTimeout": ["10000"], "pagination": ["true"],
  "cachePolicy": ["MAX_LIFESPAN"], "maxLifespan": ["60000"], "fullSyncPeriod": ["-1"], "changedSyncPeriod": ["-1"]}}
JSON
    put components "$id" /tmp/ldap.json
    echo "keycloak-setup: people come from $LDAP_URL"
elif [ -n "$id" ]; then
    kc update "components/$id" -r main -s 'config.enabled=["false"]'
    echo "keycloak-setup: the directory is off: its people cannot sign in"
fi
echo "keycloak-setup: done"
