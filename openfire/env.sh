# scripts/env.sh's part for SERVER=openfire, read by it (its variables and functions
# are scripts/env.sh's): what this server cannot do is refused before anything is
# written, and settings.env, openfire.env and turn.env are Openfire's own.
#
#   settings.env   what is no secret (rewritten): XMPP_DOMAIN, TURN_IP,
#                  who may register (scripts/env.sh's registration_lines),
#                  GUESTS_ENABLED, GUESTS_DIFFICULTY, UPLOAD_URL (its path is
#                  /httpfileupload/ unless your proxy maps another to it),
#                  ACME_URL, ACME_NAMES (the certificate's, with TLS_CERTS=acme),
#                  the PostgreSQL's SQL_*, HEAP (512m, the Java heap's
#                  bound; ENV_VARS), MUX, TACKYGRAM and DELTAGRAM; MATRIGRAM and SIP when they are on;
#                  UPLOAD_QUOTA and MESSAGE_QUOTA (bytes, or unlimited),
#                  UPLOAD_DELETE when it is 0
#                  TELEGRAM_BOOKMARKS with TACKYGRAM=1 (openfire_bookmarks)
#   openfire.env   0600: the secrets Openfire reads (rewritten from
#                  secrets.env, where they are kept): beside the parts',
#                  the password of the account admin (empty after make
#                  setup: it is the administrator's own), the admin API's
#                  secret and the key of what is encrypted in the database,
#                  which is lost with it
#   turn.env       0600: the TURN server's settings and secret

openfire_no() { die "SERVER=openfire has no $1: $2 (docs/servers.md); SERVER=ejabberd does"; }

openfire_check() {
    [ "${CLUSTER_ENABLED:-0}" = 0 ] || openfire_no "CLUSTER_ENABLED=$CLUSTER_ENABLED" "one Openfire on one host"
    for v in CLUSTER_NODE CLUSTER_SEED CLUSTER_PORT UPLOAD_DIR; do
        eval "[ -z \"\${$v:-}\" ]" || openfire_no "$v" "it is a cluster's setting"
    done
    reserved=$(own_reserved) || exit 1
    UPLOAD_URL=$(pick settings.env UPLOAD_URL "https://upload.$DOMAIN/httpfileupload/")
    case $UPLOAD_URL in http://?*|https://?*) ;; *) die "UPLOAD_URL is an http or https URL, not '$UPLOAD_URL'" ;; esac
    case $UPLOAD_URL in *[!A-Za-z0-9:/._~%-]*) die "UPLOAD_URL is an http or https URL, not '$UPLOAD_URL'" ;; esac
    # the Java heap's bound, HEAP in ENV_VARS (up to 202612.2 a setting of its own, kept in settings.env; until 2027.02)
    heap=$(saved settings.env HEAP) || heap=512m
    [ "$heap" = 512m ] || saved compose.env ENV_VARS >/dev/null || env_vars_was=HEAP=$heap
    for v in $(pick compose.env ENV_VARS "${env_vars_was:-}"); do case $v in HEAP=*)
        echo "$v" | grep -qxE 'HEAP=[1-9][0-9]*[mg]' || die "ENV_VARS: HEAP is the Java heap's bound, such as 512m or 2g, not '${v#*=}'" ;; esac; done
}

openfire_secret() { # openfire_secret NAME: its value in secrets.env, made once
    grep -q "^OPENFIRE_$1=." "$state/secrets.env" || echo "OPENFIRE_$1=$(rand)" >> "$state/secrets.env"
    sed -n "s/^OPENFIRE_$1=//p" "$state/secrets.env"
}

# Whether the Telegram gateway is granted the users' room bookmarks. Not up to tackygram 0.6, which takes Openfire's refusal of
# a publish for a success and loses its groups; without the grant a newer one only sends invitations. So a tag that says no
# version (latest) counts as old; a digest alone, or an image of this machine (localhost/, no registry), as new
openfire_bookmarks() {
    last=${1%%@*}; last=${last##*/}
    case $last in *:*) tag=${last#*:} ;; *) tag= ;; esac
    case $tag in 0.[0-6]|0.[0-6][.-]*|v0.[0-6]|v0.[0-6][.-]*) echo 0; return ;; [0-9]*|v[0-9]*) echo 1; return ;; esac
    case $1 in localhost/*) echo 1 ;; */*@*) [ -n "$tag" ] && echo 0 || echo 1 ;; */*) echo 0 ;; *) echo 1 ;; esac
}

openfire_settings() {
    names=$(cert_names)
    printf '%s\n' '# make env: this deployment, SERVER=openfire (rewritten by every make env)' \
        "XMPP_DOMAIN=$DOMAIN" "TURN_IP=$IP" \
        "UPLOAD_URL=$UPLOAD_URL" "ACME_URL=$acme_url" "ACME_NAMES=$names" \
        "SQL_HOST=$sql_host" "SQL_PORT=$sql_port" "SQL_DATABASE=$sql_db" "SQL_USER=$sql_user" \
        "SQL_POOL=$sql_pool" "SQL_SSL=$sql_ssl" \
        "MUX=${MUX:-0}" "TACKYGRAM=${WITH_TACKYGRAM:-0}" "DELTAGRAM=${WITH_DELTAGRAM:-0}" > "$state/settings.env.tmp"
    case " $env_vars" in *' HEAP='*) ;; *) echo "HEAP=512m" >> "$state/settings.env.tmp" ;; esac
    { registration_lines; guests_lines; } >> "$state/settings.env.tmp"
    # (never named on a deployment from before: no line for messages. Setup.java leaves the number that is in the database then)
    if [ -f "$state/settings.env" ] && [ -z "${QUOTA_MESSAGES:-}" ] && ! saved settings.env MESSAGE_QUOTA >/dev/null; then
        quota_lines | grep -v '^MESSAGE_QUOTA='
    else quota_lines; fi >> "$state/settings.env.tmp"
    [ "$upload_delete" = 1 ] || echo "UPLOAD_DELETE=false" >> "$state/settings.env.tmp"
    # the files' content is in a store: the server gives none out itself, on no port
    ! is_on s3uploads || echo "UPLOAD_STORE=s3" >> "$state/settings.env.tmp"
    # made by make setup: the administrator's name, and no password of his here. Nobody can register the name before he has it
    [ -z "$admin_name" ] || echo "ADMIN_NAME=$admin_name" >> "$state/settings.env.tmp"
    [ "${admin_name:-admin}" = admin ] || reserved="${reserved:-$(sed 's/#.*//' "$here/reserved-names" | xargs)} $admin_name"
    # the deployment's own reserved names, in place of the plugin's list
    [ -z "$reserved" ] || echo "RESERVED_NAMES=$reserved" >> "$state/settings.env.tmp"
    [ "${WITH_TACKYGRAM:-0}" = 0 ] || echo "TELEGRAM_BOOKMARKS=$(openfire_bookmarks "$TACKYGRAM_IMAGE")" >> "$state/settings.env.tmp"
    [ "${WITH_MATRIGRAM:-0}" = 0 ] || echo "MATRIGRAM=1" >> "$state/settings.env.tmp"
    # the parts' services that ask Openfire about everybody's passwords, each from its one address (openfire/patches/20)
    # (a dot behind each: the name as it is, never with a search domain of the host's resolver behind it)
    hosts=$(for c in $(components); do ! is_on "$c" || cget "$c" signs_in || :; done | sed 's/$/./' | paste -sd, -)
    [ -z "$hosts" ] || echo "SIGN_IN_HOSTS=$hosts" >> "$state/settings.env.tmp"
    ! is_on sip || echo "SIP=1" >> "$state/settings.env.tmp"
    ! is_on sso || echo "SSO=1" >> "$state/settings.env.tmp"
    # the rooms on a part (Setup.java: no service of Openfire's own, the component named conference)
    [ "$rooms" = muc ] || echo "ROOMS=$rooms" >> "$state/settings.env.tmp"
    turn_secret=$(sed -n 's/^EJABBERD_MACRO_STUN_SECRET=//p' "$state/secrets.env")
    admin_password=; [ -n "$admin_name" ] || admin_password=$(openfire_secret ADMIN_PASSWORD)
    api_secret=$(openfire_secret API_SECRET)
    property_key=$(openfire_secret PROPERTY_KEY)
    (umask 077
    printf '%s\n' '# make env: the secrets Openfire reads (rewritten by every make env)' \
        "SQL_PASSWORD=$sql_password" "ADMIN_PASSWORD=$admin_password" "API_SECRET=$api_secret" \
        "PROPERTY_KEY=$property_key" "TURN_SECRET=$turn_secret" "PUSH_SECRET=$secret" \
        "MUX_SECRET=$secret_mux" "TELEGRAM_SECRET=$secret_telegram" "DELTA_SECRET=$secret_delta" > "$state/openfire.env.tmp"
    [ "${WITH_MATRIGRAM:-0}" = 0 ] || echo "MATRIX_SECRET=$secret_matrix" >> "$state/openfire.env.tmp"
    ! is_on sip || echo "SIP_SECRET=$secret_sip" >> "$state/openfire.env.tmp"
    [ -z "${secret_email:-}" ] || ! is_on deltagram || echo "EMAIL_SECRET=$secret_email" >> "$state/openfire.env.tmp"
    ! is_on sso || echo "SSO_SECRET=$secret_sso" >> "$state/openfire.env.tmp"
    printf '%s\n' '# make env: the TURN server, eturnal (rewritten by every make env)' \
        "ETURNAL_SECRET=$turn_secret" "ETURNAL_RELAY_IPV4_ADDR=$IP" \
        ETURNAL_RELAY_MIN_PORT=49160 ETURNAL_RELAY_MAX_PORT=49199 STUN_SERVICE=false > "$state/turn.env.tmp")
    mv "$state/openfire.env.tmp" "$state/openfire.env"
    mv "$state/turn.env.tmp" "$state/turn.env"
}

openfire_compose() { # compose.env's lines
    echo "TURN_IMAGE=${TURN_IMAGE:?}"
    # where the certificate is: the operator's files, or acme.sh's volume
    echo "CERTS_FROM=$([ "$TLS_CERTS" = acme ] && echo acme || echo "./state/$DOMAIN/certs")"
}
