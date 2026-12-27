# scripts/env.sh's part for SERVER=prosody, read by it (its variables and functions
# are scripts/env.sh's): what this server cannot do is refused before anything is
# written, and settings.env, prosody.env and turn.env are Prosody's own.
#
#   settings.env   what is no secret (rewritten): XMPP_DOMAIN,
#                  the registration's (scripts/env.sh, registration_lines),
#                  UPLOAD_URL, ACME_URL, ACME_NAMES (the certificate's, with
#                  TLS_CERTS=acme), the PostgreSQL's SQL_*, PUBLIC_IP,
#                  ENABLE_GUESTS, GUESTS_DIFFICULTY, MUX, TACKYGRAM, DELTAGRAM,
#                  UPLOAD_QUOTA and MESSAGE_QUOTA (bytes, or unlimited),
#                  ENABLE_UPLOAD_DELETE when it is 0, FEDERATION when it is not on, MATRIGRAM=1 when the
#                  Matrix gateway is (and then MATRIX_SECRET in
#                  prosody.env), SIP=1 and SIP_SECRET likewise, RESERVED_NAMES with
#                  state/<domain>/reserved-names
#   prosody.env    0600: the secrets Prosody reads (rewritten from
#                  secrets.env, where they are kept)
#   turn.env       0600: the TURN server's settings and secret

no() { die "SERVER=prosody has no $1: $2 (docs/servers.md); SERVER=ejabberd does"; }

prosody_check() {
    [ "${ENABLE_CLUSTER:-0}" = 0 ] || no "ENABLE_CLUSTER=$ENABLE_CLUSTER" "Prosody is one process on one host"
    for v in CLUSTER_NODE CLUSTER_SEED CLUSTER_PORT UPLOAD_DIR; do
        eval "[ -z \"\${$v:-}\" ]" || no "$v" "it is a cluster's setting"
    done
    [ -z "${SQL_POOL:-}" ] || no SQL_POOL "Prosody opens one connection to PostgreSQL"
    reserved=$(own_reserved) || exit 1
    url=$(pick settings.env UPLOAD_URL "https://upload.$DOMAIN/files/")
    case $url in http://?*|https://?*) ;; *) die "UPLOAD_URL is an http or https URL, not '$url'" ;; esac
}

prosody_settings() {
    names=$(cert_names)
    printf '%s\n' '# make env: this deployment, SERVER=prosody (rewritten by every make env)' \
        "XMPP_DOMAIN=$DOMAIN" "UPLOAD_URL=$upload_url" "ACME_URL=$acme_url" "ACME_NAMES=$names" \
        "SQL_HOST=$sql_host" "SQL_PORT=$sql_port" "SQL_DATABASE=$sql_db" "SQL_USER=$sql_user" "SQL_SSL=$sql_ssl" \
        "PUBLIC_IP=$IP" \
        "MUX=${WITH_MUX:-0}" "TACKYGRAM=${WITH_TELEGRAM:-0}" "DELTAGRAM=${WITH_MAIL:-0}" > "$state/settings.env.tmp"
    { registration_lines; guests_lines; } >> "$state/settings.env.tmp"
    quota_lines >> "$state/settings.env.tmp"
    [ "$upload_delete" = 1 ] || echo "UPLOAD_DELETE=0" >> "$state/settings.env.tmp"
    # the files' content is in a store: the server gives none out itself, on no port
    ! is_on s3uploads || echo "UPLOAD_STORE=s3" >> "$state/settings.env.tmp"
    # the rooms on a part (prosody.cfg.lua: a component in place of its own muc)
    [ "$rooms" = muc ] || echo "ROOMS=$rooms" >> "$state/settings.env.tmp"
    # the Matrix gateway's component (prosody.cfg.lua), when it is on
    ! is_on matrigram || echo "MATRIGRAM=1" >> "$state/settings.env.tmp"
    ! is_on sip || echo "SIP=1" >> "$state/settings.env.tmp"
    # one sign-on's connector, when it is on
    ! is_on sso || echo "SSO=1" >> "$state/settings.env.tmp"
    # the deployment's own reserved names, in place of the image's list
    [ -z "$reserved" ] || echo "RESERVED_NAMES=$reserved" >> "$state/settings.env.tmp"
    # federation with nobody (prosody.cfg.lua); without the line, with every server
    [ "$federation" = on ] || echo "FEDERATION=$federation" >> "$state/settings.env.tmp"
    turn_secret=$(sed -n 's/^EJABBERD_MACRO_STUN_SECRET=//p' "$state/secrets.env")
    (umask 077
    printf '%s\n' '# make env: the secrets Prosody reads (rewritten by every make env)' \
        "SQL_PASSWORD=$sql_password" "TURN_SECRET=$turn_secret" "PUSH_SECRET=$secret" \
        "MUX_SECRET=$secret_mux" "TELEGRAM_SECRET=$secret_telegram" "DELTA_SECRET=$secret_delta" > "$state/prosody.env.tmp"
    ! is_on matrigram || echo "MATRIX_SECRET=$secret_matrix" >> "$state/prosody.env.tmp"
    ! is_on sip || echo "SIP_SECRET=$secret_sip" >> "$state/prosody.env.tmp"
    [ -z "${secret_email:-}" ] || ! is_on deltagram || echo "EMAIL_SECRET=$secret_email" >> "$state/prosody.env.tmp"
    ! is_on sso || echo "SSO_SECRET=$secret_sso" >> "$state/prosody.env.tmp"
    printf '%s\n' '# make env: the TURN server, eturnal (rewritten by every make env)' \
        "ETURNAL_SECRET=$turn_secret" "ETURNAL_RELAY_IPV4_ADDR=$IP" \
        ETURNAL_RELAY_MIN_PORT=49160 ETURNAL_RELAY_MAX_PORT=49199 STUN_SERVICE=false > "$state/turn.env.tmp")
    mv "$state/prosody.env.tmp" "$state/prosody.env"
    mv "$state/turn.env.tmp" "$state/turn.env"
}

prosody_compose() { # compose.env's lines
    echo "TURN_IMAGE=${TURN_IMAGE:?}"
    # where the certificate is: the operator's files, or acme.sh's volume
    echo "CERTS_FROM=$([ "$TLS_CERTS" = acme ] && echo acme || echo "./state/$DOMAIN/certs")"
}
