# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# One sign-on's part of make env (WITH_SSO=yes; SSO_PROVIDER=keycloak, the default, or oidc),
# read by scripts/env.sh.
#
#   state/<domain>/sso/   0700
#     env             0600, rewritten: what the connector reads. The settings
#                     below, each as given, else as before; given empty,
#                     without it
#       OIDC_ISSUER     with SSO_PROVIDER=oidc: the provider's address, exactly as its
#                       /.well-known/openid-configuration has it
#       OIDC_CLIENT_ID  the client made for us there
#       OIDC_ALLOW      claim=value (commas: one of several): who may sign in;
#                       not given: whoever the provider lets in
#       OIDC_NAME       the claim an address is proposed from
#                       (preferred_username; email: the part before the @)
#       ENABLE_SSO_QUOTA      1: the claims quota_files and quota_messages are heeded;
#                       0, the default: a person might be able to write them
#                       there. With our own Keycloak always 1
#       SSO_PORT        5447: on the host's loopback, for your TLS proxy
#       KEYCLOAK_PORT   5448: Keycloak's
#       LDAP_URL, LDAP_BASE, LDAP_BIND, LDAP_KIND (ad or other), LDAP_FILTER
#                       with SSO_PROVIDER=keycloak: the company's directory
#     key             0600, made once: what everybody's password is made from
#                     (ctl.sh new-key makes another; key.old is there meanwhile)
#     client-secret   0600: with oidc a copy of OIDC_CLIENT_SECRET_FILE, with
#                     keycloak made once
#     ldap-secret     0600: a copy of LDAP_SECRET_FILE
#     disk-token      0600, made once: what Nextcloud shows the connector
#     mail-token      0600, made once: what the mail host shows it, for one
#                     question alone: who is shut, whose password is another
#     mail.env        0600, rewritten: with WITH_MAIL=yes, for the mail host
#     disk.env        0600, rewritten: with WITH_NEXTCLOUD=yes, for Nextcloud
#     keycloak.env, keycloak-db.env   0600, rewritten: Keycloak's settings
#     admin-password  0600, made once: Keycloak's administrator, `admin`; read
#                     at its first start only
#     setup-secret, db-password       0600, made once

sso_plain() {   # sso_plain NAME VALUE: a value that stands in an env file as it is
    case $2 in *'
'*|*\'*|*\"*|*\\*|*\$*|' '*|*' ') die "$1 has a character that cannot stand there: a quote, a backslash, a dollar sign, a line's end or a space at an end" ;; esac
}
sso_file() {    # sso_file NAME KEPT: the file NAME= gives is there and has one line, or one is kept
    eval "_f=\${$1:-}"
    if [ -n "$_f" ]; then
        [ -f "$_f" ] && [ -r "$_f" ] || die "$1=$_f: no such readable file"
        [ "$(grep -c . "$_f")" = 1 ] || die "$1=$_f must hold the secret alone, in one line"
        sso_plain "$1" "$(cat "$_f")"
    else [ -s "$state/sso/$2" ] || die "SSO_PROVIDER=$SSO_PROVIDER needs $1=<a file with the secret>"; fi
}
sso_check() {
    sso_away=
    SSO_PROVIDER=$(pick compose.env SSO_PROVIDER keycloak)
    case $SSO_PROVIDER in keycloak|oidc) ;; *) die "SSO_PROVIDER is keycloak, our own, or oidc, your company's, not '$SSO_PROVIDER'" ;; esac
    if [ "$(pick compose.env ENABLE_CLUSTER 0)" = 1 ]; then
        # whether it runs on another host, as scripts/env.sh finds it further down for every part
        _n=$(keep compose.env CLUSTER_NODE '')
        _p=$(printenv ENABLE_CLUSTER_PARTS || { [ "$(saved compose.env CLUSTER_NODE)" = "$_n" ] && saved compose.env ENABLE_CLUSTER_PARTS; } || { [ -z "$(keep compose.env CLUSTER_SEED '')" ] && echo 1 || echo 0; })
        if [ "$_p" = 0 ]; then
            sso_away=1
            # the connector must get in at this node too: by the secret the first host made. Nothing else of it is needed here
            grep -q '^EJABBERD_MACRO_SSO_COMPONENT=' "$state/secrets.env" 2>/dev/null ||
                die "WITH_SSO=yes: first turn it on on the host that runs the parts (ENABLE_CLUSTER_PARTS=yes), then copy state/$DOMAIN/secrets.env from there to here, and make env again (docs/cluster.md). Nothing was written"
            return 0
        fi
    fi
    # the connector's own names for what differs between the two
    sso_was=$(saved compose.env SSO_PROVIDER || :)
    sso_port=$(pick sso/env SSO_PORT 5447)
    kc_port=$(pick sso/env KEYCLOAK_PORT 5448)
    for p in "$sso_port" "$kc_port"; do
        case $p in ''|0*|*[!0-9]*) die "SSO_PORT and KEYCLOAK_PORT are ports, not '$p'" ;; esac
        [ "$p" -le 65535 ] || die "SSO_PORT and KEYCLOAK_PORT are ports, not '$p'"
        for o in "UPLOAD_PORT=$upload_port" "WEB_PORT=${web_port:-}" "NTFY_PORT=${ntfy_port:-}" "NEXTCLOUD_PORT=${nc_port:-}"; do
            [ "$p" != "${o#*=}" ] || die "SSO_PORT or KEYCLOAK_PORT is $p, as ${o%%=*}"
        done
    done
    [ "$sso_port" != "$kc_port" ] || die "SSO_PORT and KEYCLOAK_PORT are both $sso_port"
    sso_allow=$(keep sso/env OIDC_ALLOW '')
    sso_name=$(pick sso/env OIDC_NAME preferred_username)
    sso_quota=$(pick sso/env ENABLE_SSO_QUOTA 0 OIDC_QUOTA)
    if [ "$SSO_PROVIDER" = keycloak ]; then
        [ -z "${ENABLE_SSO_QUOTA:-}" ] || die "ENABLE_SSO_QUOTA is for SSO_PROVIDER=oidc: our own Keycloak says it, and only its administrator can write it"
        sso_quota=1
    elif [ "$sso_was" = keycloak ] && [ -z "${ENABLE_SSO_QUOTA:-}" ]; then sso_quota=0; fi
    case ,$sso_allow, in ,,) ;; *,,*) die "OIDC_ALLOW is claim=value, several with commas, not '$sso_allow'" ;; esac
    echo "$sso_allow" | tr ',' '\n' | grep -vqE '^ *[^= ]+=[^=]+$|^$' && die "OIDC_ALLOW is claim=value, such as groups=chat, not '$sso_allow'"
    case $sso_name in *[!A-Za-z0-9_.:/-]*) die "OIDC_NAME is a claim's name, not '$sso_name'" ;; esac
    sso_plain OIDC_ALLOW "$sso_allow"
    ldap_url= ldap_base= ldap_bind= ldap_kind= ldap_filter=
    if [ "$SSO_PROVIDER" = oidc ]; then
        [ -z "${LDAP_URL:-}" ] || die "LDAP_URL goes with SSO_PROVIDER=keycloak: our own Keycloak reads the directory (docs/sso.md)"
        # what was our own Keycloak's is no company's
        [ "$sso_was" != keycloak ] || { : "${OIDC_ISSUER:=}" "${OIDC_CLIENT_ID:=}"; [ -n "$OIDC_ISSUER" ] && [ -n "$OIDC_CLIENT_ID" ] && [ -n "${OIDC_CLIENT_SECRET_FILE:-}" ] ||
            die "from SSO_PROVIDER=keycloak to SSO_PROVIDER=oidc: OIDC_ISSUER, OIDC_CLIENT_ID and OIDC_CLIENT_SECRET_FILE are needed"; }
        sso_issuer=$(pick sso/env OIDC_ISSUER '')
        sso_client=$(pick sso/env OIDC_CLIENT_ID '')
        case $sso_issuer in
            '') die "SSO_PROVIDER=oidc needs OIDC_ISSUER=<the provider's address>, OIDC_CLIENT_ID and OIDC_CLIENT_SECRET_FILE (docs/sso.md says where each provider shows them)" ;;
            https://?*) ;;
            *) die "OIDC_ISSUER is the provider's https address, not '$sso_issuer'" ;;
        esac
        case $sso_issuer in *'{'*|*/common/*|*/organizations/*|*/consumers/*) die "OIDC_ISSUER=$sso_issuer is an address for many companies: it must have your own tenant's ID in it" ;; esac
        [ -n "$sso_client" ] || die "SSO_PROVIDER=oidc needs OIDC_CLIENT_ID=<the client made for this server at the provider>"
        sso_plain OIDC_ISSUER "$sso_issuer"; sso_plain OIDC_CLIENT_ID "$sso_client"
        [ "$sso_issuer" != https://accounts.google.com ] || [ -n "$sso_allow" ] ||
            die "with Google OIDC_ALLOW is needed, such as OIDC_ALLOW=hd=example.com: everybody has an account there"
        sso_file OIDC_CLIENT_SECRET_FILE client-secret
    else
        [ -z "${OIDC_ISSUER:-}${OIDC_CLIENT_ID:-}${OIDC_CLIENT_SECRET_FILE:-}" ] || die "OIDC_ISSUER, OIDC_CLIENT_ID and OIDC_CLIENT_SECRET_FILE go with SSO_PROVIDER=oidc, the company's own provider; SSO_PROVIDER=keycloak makes them itself"
        sso_issuer=https://id.$DOMAIN/realms/main sso_client=anotherim
        ldap_url=$(keep sso/env LDAP_URL '')
        if [ -n "$ldap_url" ]; then
            ldap_base=$(pick sso/env LDAP_BASE '') ldap_bind=$(pick sso/env LDAP_BIND '')
            ldap_kind=$(pick sso/env LDAP_KIND '') ldap_filter=$(keep sso/env LDAP_FILTER '')
            case $ldap_url in ldaps://?*|ldap://?*) ;; *) die "LDAP_URL is ldaps://host or ldap://host (then with StartTLS), not '$ldap_url'" ;; esac
            case $ldap_kind in ad|other) ;; *) die "LDAP_KIND is ad (Active Directory) or other (OpenLDAP and the like), not '$ldap_kind'" ;; esac
            [ -n "$ldap_base" ] && [ -n "$ldap_bind" ] || die "LDAP_URL needs LDAP_BASE=<where the people are> and LDAP_BIND=<an account that may read them>"
            case $ldap_filter in ''|'('*')') ;; *) die "LDAP_FILTER is an LDAP filter in parentheses, not '$ldap_filter'" ;; esac
            for v in "$ldap_url" "$ldap_base" "$ldap_bind" "$ldap_filter"; do sso_plain "one of LDAP_*" "$v"; done
            sso_file LDAP_SECRET_FILE ldap-secret
        fi
    fi
    # whose the accounts are goes by the provider: another one knows nobody of them
    sso_old=$(saved sso/env OIDC_ISSUER || :)
    [ -z "$sso_old" ] || [ "$sso_old" = "$sso_issuer" ] || [ "${SSO_OTHER_PROVIDER:-}" = 1 ] ||
        die "this deployment's people are those of $sso_old. At $sso_issuer each is a stranger, whose account must be linked anew (docs/sso.md, \"Another provider\"). If that is meant: SSO_OTHER_PROVIDER=yes. Nothing was written"
}
sso_compose() {
    echo "SSO_PROVIDER=$SSO_PROVIDER"
    [ -z "$sso_away" ] || return 0
    echo "SSO_PORT=$sso_port"
    [ "$SSO_PROVIDER" != keycloak ] || printf '%s\n' "KEYCLOAK_PORT=$kc_port" "KEYCLOAK_DB_IMAGE=$POSTGRES_IMAGE"
}
# the mail host asks who is shut, where the mail part has one
sso_mail() { [ "${WITH_MAIL:-0}" = 1 ] && (cd "$here" && cat $(cget deltagram "compose_$SERVER" | tr : ' ') 2>/dev/null | grep '^  mailhost:' >/dev/null); }
sso_files() {
    [ "$SSO_PROVIDER" != keycloak ] || echo components/sso/compose.keycloak.yaml
    ! sso_mail || echo components/sso/compose.mail.yaml
    [ "${WITH_NEXTCLOUD:-0}" != 1 ] || echo components/sso/compose.nextcloud.yaml
}
sso_write() {
    dir=$state/sso
    if [ -n "$sso_away" ]; then
        echo "make env: one sign-on runs on the host with ENABLE_CLUSTER_PARTS=yes; here registration, invitations and changing the password in an app are off as there" >&2
        [ ! -s "$dir/key" ] || echo "make env: state/$DOMAIN/sso/ holds the key that makes everybody's password, and this host does not need it: once the host that runs one sign-on has it, delete it here (rm -r state/$DOMAIN/sso)" >&2
        return
    fi
    ca_dir; mkdir -p "$dir"; chmod 0700 "$dir"
    for f in key disk-token mail-token $([ "$SSO_PROVIDER" != keycloak ] || echo admin-password setup-secret db-password); do
        [ -s "$dir/$f" ] || (umask 077; rand > "$dir/$f")
    done
    (umask 077
        if [ "$SSO_PROVIDER" = oidc ]; then
            [ -z "${OIDC_CLIENT_SECRET_FILE:-}" ] || cat "$OIDC_CLIENT_SECRET_FILE" > "$dir/client-secret"
        elif [ ! -s "$dir/client-secret" ] || [ "$sso_was" = oidc ]; then rand > "$dir/client-secret"; fi
        [ -z "$ldap_url" ] || [ -z "${LDAP_SECRET_FILE:-}" ] || cat "$LDAP_SECRET_FILE" > "$dir/ldap-secret"
        # the names that are nobody's: the deployment's own list, or the tree's
        reserved_names=$(own_reserved); [ -n "$reserved_names" ] || reserved_names=$(sed 's/#.*//' "$here/reserved-names" | xargs)
        # the administrator of make setup, by the name it was given
        [ "${admin_name:-admin}" = admin ] || reserved_names="$reserved_names $admin_name"
        { printf '%s\n' '# make env: one sign-on (rewritten by every make env with WITH_SSO=yes)' \
            "SSO_DOMAIN=$DOMAIN" "SSO_URL=https://sso.$DOMAIN" \
            "SSO_SERVER=$([ "$mode" = cluster ] && echo nodes || echo "$SERVER"):$(sget component_port || cget sso component_port)" "COMPONENT_SECRET=$secret_sso" \
            "OIDC_ISSUER=$sso_issuer" "OIDC_CLIENT_ID=$sso_client" "OIDC_CLIENT_SECRET=$(cat "$dir/client-secret")" \
            "OIDC_ALLOW=$sso_allow" "OIDC_NAME=$sso_name" "OIDC_QUOTA=$sso_quota" "SSO_KEY=$(cat "$dir/key")" "SSO_RESERVED=$reserved_names" \
            "SSO_PORT=$sso_port" "KEYCLOAK_PORT=$kc_port" "SSO_DISK_TOKEN=$(cat "$dir/disk-token")"
          ! sso_mail || echo "SSO_MAIL_TOKEN=$(cat "$dir/mail-token")"
          [ ! -s "$dir/key.old" ] || echo "SSO_KEY_OLD=$(cat "$dir/key.old")"
          [ "$SSO_PROVIDER" != keycloak ] || echo "OIDC_DISCOVERY=http://keycloak:8080/realms/main"
          [ -z "$ldap_url" ] || printf '%s\n' "LDAP_URL=$ldap_url" "LDAP_BASE=$ldap_base" "LDAP_BIND=$ldap_bind" \
              "LDAP_KIND=$ldap_kind" "LDAP_FILTER=$ldap_filter" "LDAP_SECRET=$(cat "$dir/ldap-secret")"
          # what the page says beside chat
          [ "${WITH_MAIL:-0}" != 1 ] || echo "SSO_MAIL=$(saved compose.env MAIL_NAME || echo "$DOMAIN")"
          [ "${WITH_NEXTCLOUD:-0}" != 1 ] || echo "SSO_DISK=https://cloud.$DOMAIN"
        } > "$dir/env.tmp"
        ! sso_mail || printf '%s\n' '# make env: where the mail host asks who is shut (rewritten)' \
            "SSO_PEOPLE_URL=http://sso:8081/people" "SSO_PEOPLE_TOKEN=$(cat "$dir/mail-token")" > "$dir/mail.env"
        [ "${WITH_NEXTCLOUD:-0}" != 1 ] || printf '%s\n' '# make env: what Nextcloud knows of the connector (rewritten)' \
            "NEXTCLOUD_SSO_URL=https://sso.$DOMAIN" "NEXTCLOUD_SSO_TOKEN=$(cat "$dir/disk-token")" > "$dir/disk.env"
        if [ "$SSO_PROVIDER" = keycloak ]; then
            printf '%s\n' '# make env: Keycloak (rewritten)' "KC_DB_PASSWORD=$(cat "$dir/db-password")" \
                KC_BOOTSTRAP_ADMIN_USERNAME=admin "KC_BOOTSTRAP_ADMIN_PASSWORD=$(cat "$dir/admin-password")" \
                KC_BOOTSTRAP_ADMIN_CLIENT_ID=make-env "KC_BOOTSTRAP_ADMIN_CLIENT_SECRET=$(cat "$dir/setup-secret")" \
                "SSO_DOMAIN=$DOMAIN" "OIDC_CLIENT_SECRET=$(cat "$dir/client-secret")" "LDAP_URL=$ldap_url" "LDAP_BASE=$ldap_base" \
                "LDAP_BIND=$ldap_bind" "LDAP_KIND=$ldap_kind" "LDAP_FILTER=$ldap_filter" \
                "LDAP_SECRET=$([ -z "$ldap_url" ] || cat "$dir/ldap-secret")" > "$dir/keycloak.env.tmp"
            printf '%s\n' POSTGRES_DB=keycloak POSTGRES_USER=keycloak "POSTGRES_PASSWORD=$(cat "$dir/db-password")" > "$dir/keycloak-db.env.tmp"
            mv "$dir/keycloak.env.tmp" "$dir/keycloak.env"; mv "$dir/keycloak-db.env.tmp" "$dir/keycloak-db.env"
        fi)
    mv "$dir/env.tmp" "$dir/env"
    if [ "$SSO_PROVIDER" = keycloak ]; then
        echo "make env: one sign-on by our own Keycloak: https://id.$DOMAIN by your TLS proxy to 127.0.0.1:$kc_port (its administrator is admin, the password in state/$DOMAIN/sso/admin-password), https://sso.$DOMAIN to 127.0.0.1:$sso_port; people come from $([ -n "$ldap_url" ] && echo "$ldap_url" || echo "the realm main, where you make them") (docs/sso.md)" >&2
    else
        echo "make env: one sign-on by $sso_issuer: https://sso.$DOMAIN by your TLS proxy to 127.0.0.1:$sso_port. At the provider the client's one redirect address is https://sso.$DOMAIN/back (docs/sso.md)" >&2
        [ -n "$sso_allow" ] || echo "make env: one sign-on: OIDC_ALLOW is not given, so EVERYBODY with an account at $sso_issuer gets one here. Where anybody can make one there, that is the whole world: OIDC_ALLOW=groups=chat, for instance (docs/sso.md)" >&2
    fi
    echo "make env: one sign-on: registration, invitations and changing the password in an app are off; accounts that exist go on. state/$DOMAIN/sso/key makes everybody's password: keep it and the backup as you would keep those" >&2
}
