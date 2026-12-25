# env.sh's part for SERVER=prosody, read by it (its variables and functions
# are env.sh's): what this server cannot do is refused before anything is
# written, and settings.env, prosody.env and turn.env are Prosody's own.
#
#   settings.env   what is no secret (rewritten): XMPP_DOMAIN,
#                  REGISTRATION_TIMEOUT (600), USER_INVITES (0; 1: every
#                  account may invite new accounts, not the admins alone),
#                  OPEN_REGISTRATION=1 when anybody may register behind a
#                  proof of work, POW_DIFFICULTY when it is not 6,
#                  UPLOAD_URL, ACME_URL, ACME_NAMES (the certificate's, with
#                  CERTS=acme), the PostgreSQL's SQL_*, PUBLIC_IP, ANONYMOUS_POW
#                  (the guests' with ROOMS=mux; auto is POW_DIFFICULTY), MUX, TACKYGRAM, DELTAGRAM,
#                  UPLOAD_QUOTA (1G) and MESSAGE_QUOTA (128M) when they are
#                  not that, UPLOAD_DELETE when it is 0, FEDERATION when it is not on, MATRIGRAM=1 when the
#                  Matrix gateway is (and then MATRIX_SECRET in
#                  prosody.env), RESERVED_NAMES with
#                  state/<domain>/reserved-names
#   prosody.env    0600: the secrets Prosody reads (rewritten from
#                  secrets.env, where they are kept)
#   turn.env       0600: the TURN server's settings and secret

no() { die "SERVER=prosody has no $1: $2 (docs/servers.md); SERVER=ejabberd does"; }

prosody_check() {
    [ "${MODE:-single}" = single ] || no "MODE=$MODE" "Prosody is one process on one host"
    for v in NODE SEED ERL_DIST_PORT UPLOAD_DIR; do
        eval "[ -z \"\${$v:-}\" ]" || no "$v" "it is a cluster's setting"
    done
    [ -z "${SQL_POOL:-}" ] || no SQL_POOL "Prosody opens one connection to PostgreSQL"
    reserved=$(own_reserved) || exit 1
    user_invites=$(pick settings.env USER_INVITES 0)
    case $user_invites in 0|1) ;; *) die "USER_INVITES is 0 or 1, not '$user_invites'" ;; esac
    open_registration=$(pick settings.env OPEN_REGISTRATION 0)
    case $open_registration in 0|1) ;; *) die "OPEN_REGISTRATION is 0 or 1, not '$open_registration'" ;; esac
    pow=$(pick settings.env POW_DIFFICULTY 6)
    case $pow in [1-9]|1[0-6]) ;; *) die "POW_DIFFICULTY is a number of hex digits, 1 to 16, not '$pow'" ;; esac
    timeout=$(pick settings.env REGISTRATION_TIMEOUT 600)
    case $timeout in infinity) ;; ''|0*|*[!0-9]*) die "REGISTRATION_TIMEOUT is a number of seconds or infinity, not '$timeout'" ;; esac
    url=$(pick settings.env UPLOAD_URL "https://upload.$DOMAIN/files/")
    case $url in http://?*|https://?*) ;; *) die "UPLOAD_URL is an http or https URL, not '$url'" ;; esac
}

prosody_settings() {
    names=$(cert_names)
    # the guests' proof of work is written as a number: one equal to the
    # registration's of the last run was auto, and follows it
    was_pow=$(saved settings.env POW_DIFFICULTY) || was_pow=6
    [ -n "${ANONYMOUS_POW:-}" ] || [ "$anon_pow" != "$was_pow" ] || anon_pow=auto
    printf '%s\n' '# make env: this deployment, SERVER=prosody (rewritten by every make env)' \
        "XMPP_DOMAIN=$DOMAIN" "REGISTRATION_TIMEOUT=$timeout" "USER_INVITES=$user_invites" \
        "UPLOAD_URL=$upload_url" "ACME_URL=$acme_url" "ACME_NAMES=$names" \
        "SQL_HOST=$sql_host" "SQL_PORT=$sql_port" "SQL_DATABASE=$sql_db" "SQL_USER=$sql_user" "SQL_SSL=$sql_ssl" \
        "PUBLIC_IP=$IP" "ANONYMOUS_POW=$([ "$anon_pow" = auto ] && echo "$pow" || echo "$anon_pow")" \
        "MUX=${MUX:-0}" "TACKYGRAM=${TACKYGRAM:-0}" "DELTAGRAM=${DELTAGRAM:-0}" > "$state/settings.env.tmp"
    [ "$open_registration" = 0 ] || echo "OPEN_REGISTRATION=1" >> "$state/settings.env.tmp"
    [ "$pow" = 6 ] || echo "POW_DIFFICULTY=$pow" >> "$state/settings.env.tmp"
    quota_lines >> "$state/settings.env.tmp"
    [ "$upload_delete" = 1 ] || echo "UPLOAD_DELETE=0" >> "$state/settings.env.tmp"
    # the rooms on a part (prosody.cfg.lua: a component in place of its own muc)
    [ "$rooms" = muc ] || echo "ROOMS=$rooms" >> "$state/settings.env.tmp"
    # the Matrix gateway's component (prosody.cfg.lua), when it is on
    ! is_on matrigram || echo "MATRIGRAM=1" >> "$state/settings.env.tmp"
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
    printf '%s\n' '# make env: the TURN server, eturnal (rewritten by every make env)' \
        "ETURNAL_SECRET=$turn_secret" "ETURNAL_RELAY_IPV4_ADDR=$IP" \
        ETURNAL_RELAY_MIN_PORT=49160 ETURNAL_RELAY_MAX_PORT=49199 STUN_SERVICE=false > "$state/turn.env.tmp")
    mv "$state/prosody.env.tmp" "$state/prosody.env"
    mv "$state/turn.env.tmp" "$state/turn.env"
}

prosody_compose() { # compose.env's lines
    echo "TURN_IMAGE=${TURN_IMAGE:?}"
    # where the certificate is: the operator's files, or acme.sh's volume
    echo "CERTS_FROM=$([ "$CERTS" = acme ] && echo acme || echo "./state/$DOMAIN/certs")"
}
