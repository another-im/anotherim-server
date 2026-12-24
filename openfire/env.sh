# env.sh's part for SERVER=openfire, read by it (its variables and functions
# are env.sh's): what this server cannot do is refused before anything is
# written, and settings.env, openfire.env and turn.env are Openfire's own.
#
#   settings.env   what is no secret (rewritten): XMPP_DOMAIN, TURN_IP,
#                  POW_DIFFICULTY (6), REGISTRATION_TIMEOUT (600),
#                  ANONYMOUS_POW (auto), UPLOAD_URL (its path is
#                  /httpfileupload/ unless your proxy maps another to it),
#                  ACME_URL, ACME_NAMES (the certificate's, with CERTS=acme),
#                  the PostgreSQL's SQL_*, HEAP (512m, the Java heap's
#                  bound), MUX, TACKYGRAM and DELTAGRAM
#   openfire.env   0600: the secrets Openfire reads (rewritten from
#                  secrets.env, where they are kept): beside the parts',
#                  the password of the account admin, the admin API's
#                  secret and the key of what is encrypted in the database,
#                  which is lost with it
#   turn.env       0600: the TURN server's settings and secret

openfire_no() { die "SERVER=openfire has no $1: $2 (README.md); SERVER=ejabberd does"; }

openfire_check() {
    [ "${MODE:-single}" = single ] || openfire_no "MODE=$MODE" "one Openfire on one host"
    for v in NODE SEED ERL_DIST_PORT UPLOAD_DIR; do
        eval "[ -z \"\${$v:-}\" ]" || openfire_no "$v" "it is a cluster's setting"
    done
    [ -z "$MATRIX_GW" ] || openfire_no MATRIX_GW=1 "the Matrix gateway is an ejabberd module"
    [ -z "${USER_INVITES:-}" ] || die "USER_INVITES is SERVER=prosody's"
    pow=$(pick settings.env POW_DIFFICULTY 6)
    case $pow in [0-9]|[1-9][0-9]) ;; *) die "POW_DIFFICULTY is a number of hex digits, not '$pow'" ;; esac
    timeout=$(pick settings.env REGISTRATION_TIMEOUT 600)
    case $timeout in infinity) ;; ''|0*|*[!0-9]*) die "REGISTRATION_TIMEOUT is a number of seconds or infinity, not '$timeout'" ;; esac
    UPLOAD_URL=$(pick settings.env UPLOAD_URL "https://upload.$DOMAIN/httpfileupload/")
    case $UPLOAD_URL in http://?*|https://?*) ;; *) die "UPLOAD_URL is an http or https URL, not '$UPLOAD_URL'" ;; esac
    case $UPLOAD_URL in *[!A-Za-z0-9:/._~%-]*) die "UPLOAD_URL is an http or https URL, not '$UPLOAD_URL'" ;; esac
    heap=$(pick settings.env HEAP 512m)
    echo "$heap" | grep -qxE '[1-9][0-9]*[mg]' || die "HEAP is the Java heap's bound, such as 512m or 2g, not '$heap'"
}

openfire_secret() { # openfire_secret NAME: its value in secrets.env, made once
    grep -q "^OPENFIRE_$1=." "$state/secrets.env" || echo "OPENFIRE_$1=$(rand)" >> "$state/secrets.env"
    sed -n "s/^OPENFIRE_$1=//p" "$state/secrets.env"
}

openfire_settings() {
    names="$DOMAIN conference.$DOMAIN"
    [ "$public" != 1 ] || names="$names push.$DOMAIN"
    [ -z "$MUX" ] || names="$names mux.$DOMAIN"
    printf '%s\n' '# make env: this deployment, SERVER=openfire (rewritten by every make env)' \
        "XMPP_DOMAIN=$DOMAIN" "TURN_IP=$IP" "POW_DIFFICULTY=$pow" "REGISTRATION_TIMEOUT=$timeout" \
        "ANONYMOUS_POW=$anon_pow" "UPLOAD_URL=$UPLOAD_URL" "ACME_URL=$acme_url" "ACME_NAMES=$names" \
        "SQL_HOST=$sql_host" "SQL_PORT=$sql_port" "SQL_DATABASE=$sql_db" "SQL_USER=$sql_user" \
        "SQL_POOL=$sql_pool" "SQL_SSL=$sql_ssl" "HEAP=$heap" \
        "MUX=${MUX:-0}" "TACKYGRAM=${TACKYGRAM:-0}" "DELTAGRAM=${DELTAGRAM:-0}" > "$state/settings.env"
    turn_secret=$(sed -n 's/^EJABBERD_MACRO_STUN_SECRET=//p' "$state/secrets.env")
    admin_password=$(openfire_secret ADMIN_PASSWORD)
    api_secret=$(openfire_secret API_SECRET)
    property_key=$(openfire_secret PROPERTY_KEY)
    (umask 077
    printf '%s\n' '# make env: the secrets Openfire reads (rewritten by every make env)' \
        "SQL_PASSWORD=$sql_password" "ADMIN_PASSWORD=$admin_password" "API_SECRET=$api_secret" \
        "PROPERTY_KEY=$property_key" "TURN_SECRET=$turn_secret" "PUSH_SECRET=$secret" \
        "MUX_SECRET=$mux_secret" "TELEGRAM_SECRET=$tg_secret" "DELTA_SECRET=$delta_secret" > "$state/openfire.env.tmp"
    printf '%s\n' '# make env: the TURN server, eturnal (rewritten by every make env)' \
        "ETURNAL_SECRET=$turn_secret" "ETURNAL_RELAY_IPV4_ADDR=$IP" \
        ETURNAL_RELAY_MIN_PORT=49160 ETURNAL_RELAY_MAX_PORT=49199 STUN_SERVICE=false > "$state/turn.env.tmp")
    mv "$state/openfire.env.tmp" "$state/openfire.env"
    mv "$state/turn.env.tmp" "$state/turn.env"
}

openfire_files() {  # the compose files
    f=compose.openfire.yaml
    [ -z "$pg_bundled" ] || f=$f:compose.openfire-postgres.yaml
    [ "$CERTS" != acme ] || f=$f:compose.openfire-acme.yaml
    [ -z "$TACKYGRAM" ] || f=$f:compose.openfire-tackygram.yaml
    [ -z "$DELTAGRAM" ] || f=$f:compose.openfire-deltagram.yaml
    [ -z "$MUX" ] || f=$f:compose.openfire-mux.yaml
    echo "$f"
}

openfire_compose() { # compose.env's lines
    echo "TURN_IMAGE=${TURN_IMAGE:?}"
    # where the certificate is: the operator's files, or acme.sh's volume
    echo "CERTS_FROM=$([ "$CERTS" = acme ] && echo acme || echo "./state/$DOMAIN/certs")"
}
