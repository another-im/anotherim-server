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
#                  bound), MUX, TACKYGRAM and DELTAGRAM; MATRIGRAM when it is on;
#                  UPLOAD_QUOTA (1G) and MESSAGE_QUOTA (128M) when they are not that,
#                  UPLOAD_DELETE when it is 0
#                  TELEGRAM_BOOKMARKS with TACKYGRAM=1 (openfire_bookmarks)
#   openfire.env   0600: the secrets Openfire reads (rewritten from
#                  secrets.env, where they are kept): beside the parts',
#                  the password of the account admin, the admin API's
#                  secret and the key of what is encrypted in the database,
#                  which is lost with it
#   turn.env       0600: the TURN server's settings and secret

openfire_no() { die "SERVER=openfire has no $1: $2 (docs/servers.md); SERVER=ejabberd does"; }

openfire_check() {
    [ "${MODE:-single}" = single ] || openfire_no "MODE=$MODE" "one Openfire on one host"
    for v in NODE SEED ERL_DIST_PORT UPLOAD_DIR; do
        eval "[ -z \"\${$v:-}\" ]" || openfire_no "$v" "it is a cluster's setting"
    done
    [ -z "${OPEN_REGISTRATION:-}" ] || die "OPEN_REGISTRATION is SERVER=prosody's: with openfire registration is open"
    [ -z "${USER_INVITES:-}" ] || die "USER_INVITES is SERVER=prosody's"
    reserved=$(own_reserved) || exit 1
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
        "XMPP_DOMAIN=$DOMAIN" "TURN_IP=$IP" "POW_DIFFICULTY=$pow" "REGISTRATION_TIMEOUT=$timeout" \
        "ANONYMOUS_POW=$anon_pow" "UPLOAD_URL=$UPLOAD_URL" "ACME_URL=$acme_url" "ACME_NAMES=$names" \
        "SQL_HOST=$sql_host" "SQL_PORT=$sql_port" "SQL_DATABASE=$sql_db" "SQL_USER=$sql_user" \
        "SQL_POOL=$sql_pool" "SQL_SSL=$sql_ssl" "HEAP=$heap" \
        "MUX=${MUX:-0}" "TACKYGRAM=${TACKYGRAM:-0}" "DELTAGRAM=${DELTAGRAM:-0}" > "$state/settings.env.tmp"
    quota_lines >> "$state/settings.env.tmp"
    [ "$upload_delete" = 1 ] || echo "UPLOAD_DELETE=false" >> "$state/settings.env.tmp"
    # once it was given it is always written: without it Setup.java leaves the number that is in the database
    [ "$message_quota" != 134217728 ] || { [ -z "${MESSAGE_QUOTA:-}" ] && ! saved settings.env MESSAGE_QUOTA >/dev/null; } ||
        echo "MESSAGE_QUOTA=$message_quota" >> "$state/settings.env.tmp"
    # the deployment's own reserved names, in place of the plugin's list
    [ -z "$reserved" ] || echo "RESERVED_NAMES=$reserved" >> "$state/settings.env.tmp"
    [ "${TACKYGRAM:-0}" = 0 ] || echo "TELEGRAM_BOOKMARKS=$(openfire_bookmarks "$TACKYGRAM_IMAGE")" >> "$state/settings.env.tmp"
    [ "${MATRIGRAM:-0}" = 0 ] || echo "MATRIGRAM=1" >> "$state/settings.env.tmp"
    # the parts' services that ask Openfire about everybody's passwords, each from its one address (openfire/patches/20)
    # (a dot behind each: the name as it is, never with a search domain of the host's resolver behind it)
    hosts=$(for c in $(components); do ! is_on "$c" || cget "$c" signs_in || :; done | sed 's/$/./' | paste -sd, -)
    [ -z "$hosts" ] || echo "SIGN_IN_HOSTS=$hosts" >> "$state/settings.env.tmp"
    # the rooms on a part (Setup.java: no service of Openfire's own, the component named conference)
    [ "$rooms" = muc ] || echo "ROOMS=$rooms" >> "$state/settings.env.tmp"
    turn_secret=$(sed -n 's/^EJABBERD_MACRO_STUN_SECRET=//p' "$state/secrets.env")
    admin_password=$(openfire_secret ADMIN_PASSWORD)
    api_secret=$(openfire_secret API_SECRET)
    property_key=$(openfire_secret PROPERTY_KEY)
    (umask 077
    printf '%s\n' '# make env: the secrets Openfire reads (rewritten by every make env)' \
        "SQL_PASSWORD=$sql_password" "ADMIN_PASSWORD=$admin_password" "API_SECRET=$api_secret" \
        "PROPERTY_KEY=$property_key" "TURN_SECRET=$turn_secret" "PUSH_SECRET=$secret" \
        "MUX_SECRET=$secret_mux" "TELEGRAM_SECRET=$secret_telegram" "DELTA_SECRET=$secret_delta" > "$state/openfire.env.tmp"
    [ "${MATRIGRAM:-0}" = 0 ] || echo "MATRIX_SECRET=$secret_matrix" >> "$state/openfire.env.tmp"
    printf '%s\n' '# make env: the TURN server, eturnal (rewritten by every make env)' \
        "ETURNAL_SECRET=$turn_secret" "ETURNAL_RELAY_IPV4_ADDR=$IP" \
        ETURNAL_RELAY_MIN_PORT=49160 ETURNAL_RELAY_MAX_PORT=49199 STUN_SERVICE=false > "$state/turn.env.tmp")
    mv "$state/openfire.env.tmp" "$state/openfire.env"
    mv "$state/turn.env.tmp" "$state/turn.env"
}

openfire_compose() { # compose.env's lines
    echo "TURN_IMAGE=${TURN_IMAGE:?}"
    # where the certificate is: the operator's files, or acme.sh's volume
    echo "CERTS_FROM=$([ "$CERTS" = acme ] && echo acme || echo "./state/$DOMAIN/certs")"
}
