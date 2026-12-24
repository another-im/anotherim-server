# env.sh's part for SERVER=prosody, read by it (its variables and functions
# are env.sh's): what this server cannot do is refused before anything is
# written, and settings.env, prosody.env and turn.env are Prosody's own.
#
#   settings.env   what is no secret (rewritten): XMPP_DOMAIN,
#                  REGISTRATION_TIMEOUT (600), USER_INVITES (0; 1: every
#                  account may invite new accounts, not the admins alone),
#                  UPLOAD_URL, ACME_URL, ACME_NAMES (the certificate's, with
#                  CERTS=acme), the PostgreSQL's SQL_*, PUBLIC_IP, ANONYMOUS_POW
#                  (the guests' with MUX=1; auto is 6), MUX, TACKYGRAM, DELTAGRAM
#   prosody.env    0600: the secrets Prosody reads (rewritten from
#                  secrets.env, where they are kept)
#   turn.env       0600: the TURN server's settings and secret

ejabberd_check() {
    [ -z "${USER_INVITES:-}" ] || die "USER_INVITES is SERVER=prosody's: with ejabberd every account may invite (mod_invites)"
}
ejabberd_settings() { :; }

no() { die "SERVER=prosody has no $1: $2 (README.md \"Two servers\"); SERVER=ejabberd does"; }

prosody_check() {
    [ "${MODE:-single}" = single ] || no "MODE=$MODE" "Prosody is one process on one host"
    for v in NODE SEED ERL_DIST_PORT UPLOAD_DIR; do
        eval "[ -z \"\${$v:-}\" ]" || no "$v" "it is a cluster's setting"
    done
    [ -z "$MATRIX_GW" ] || no MATRIX_GW=1 "the Matrix gateway is an ejabberd module"
    [ -z "${POW_DIFFICULTY:-}" ] || no POW_DIFFICULTY "its registration is by invitation, with no proof of work"
    [ -z "${SQL_POOL:-}" ] || no SQL_POOL "Prosody opens one connection to PostgreSQL"
    user_invites=$(pick settings.env USER_INVITES 0)
    case $user_invites in 0|1) ;; *) die "USER_INVITES is 0 or 1, not '$user_invites'" ;; esac
    timeout=$(pick settings.env REGISTRATION_TIMEOUT 600)
    case $timeout in infinity) ;; ''|0*|*[!0-9]*) die "REGISTRATION_TIMEOUT is a number of seconds or infinity, not '$timeout'" ;; esac
    url=$(pick settings.env UPLOAD_URL "https://upload.$DOMAIN/files/")
    case $url in http://?*|https://?*) ;; *) die "UPLOAD_URL is an http or https URL, not '$url'" ;; esac
}

prosody_settings() {
    names="$DOMAIN conference.$DOMAIN"
    [ "$public" != 1 ] || names="$names push.$DOMAIN"
    [ -z "$MUX" ] || names="$names mux.$DOMAIN"
    printf '%s\n' '# make env: this deployment, SERVER=prosody (rewritten by every make env)' \
        "XMPP_DOMAIN=$DOMAIN" "REGISTRATION_TIMEOUT=$timeout" "USER_INVITES=$user_invites" \
        "UPLOAD_URL=$upload_url" "ACME_URL=$acme_url" "ACME_NAMES=$names" \
        "SQL_HOST=$sql_host" "SQL_PORT=$sql_port" "SQL_DATABASE=$sql_db" "SQL_USER=$sql_user" "SQL_SSL=$sql_ssl" \
        "PUBLIC_IP=$IP" "ANONYMOUS_POW=$([ "$anon_pow" = auto ] && echo 6 || echo "$anon_pow")" \
        "MUX=${MUX:-0}" "TACKYGRAM=${TACKYGRAM:-0}" "DELTAGRAM=${DELTAGRAM:-0}" > "$state/settings.env"
    turn_secret=$(sed -n 's/^EJABBERD_MACRO_STUN_SECRET=//p' "$state/secrets.env")
    (umask 077
    printf '%s\n' '# make env: the secrets Prosody reads (rewritten by every make env)' \
        "SQL_PASSWORD=$sql_password" "TURN_SECRET=$turn_secret" "PUSH_SECRET=$secret" \
        "MUX_SECRET=$mux_secret" "TELEGRAM_SECRET=$tg_secret" "DELTA_SECRET=$delta_secret" > "$state/prosody.env.tmp"
    printf '%s\n' '# make env: the TURN server, eturnal (rewritten by every make env)' \
        "ETURNAL_SECRET=$turn_secret" "ETURNAL_RELAY_IPV4_ADDR=$IP" \
        ETURNAL_RELAY_MIN_PORT=49160 ETURNAL_RELAY_MAX_PORT=49199 STUN_SERVICE=false > "$state/turn.env.tmp")
    mv "$state/prosody.env.tmp" "$state/prosody.env"
    mv "$state/turn.env.tmp" "$state/turn.env"
}

prosody_files() {   # the compose files
    f=compose.prosody.yaml
    [ -z "$pg_bundled" ] || f=$f:compose.prosody-postgres.yaml
    [ "$CERTS" != acme ] || f=$f:compose.prosody-acme.yaml
    [ -z "$TACKYGRAM" ] || f=$f:compose.prosody-tackygram.yaml
    [ -z "$DELTAGRAM" ] || f=$f:compose.prosody-deltagram.yaml
    [ -z "$MUX" ] || f=$f:compose.prosody-mux.yaml
    echo "$f"
}

prosody_compose() { # compose.env's lines
    echo "TURN_IMAGE=${TURN_IMAGE:?}"
    # where the certificate is: the operator's files, or acme.sh's volume
    echo "CERTS_FROM=$([ "$CERTS" = acme ] && echo acme || echo "./state/$DOMAIN/certs")"
}
