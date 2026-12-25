# env.sh's part for SERVER=ejabberd, read by it (its variables and functions
# are env.sh's).
#
#   settings.env   ejabberd's macros (rewritten), EJABBERD_MACRO_<NAME> each:
#                  XMPP_DOMAIN, TURN_IP, POW_DIFFICULTY (6),
#                  REGISTRATION_TIMEOUT (600), UPLOAD_URL, ACME_URL; the
#                  PostgreSQL's (SQL_HOST, SQL_PORT 5432, SQL_DATABASE and
#                  SQL_USER ejabberd, SQL_POOL 10, SQL_SSL); AUTH_METHOD,
#                  which takes anonymous logins too when a part that is on
#                  has guests (MUX=1: the group rooms'), GUEST_SERVICES,
#                  which then names that part beside conference.<domain>,
#                  and ANONYMOUS_POW (auto, 0 or a number of hex digits;
#                  default auto); COMPONENT_LISTEN; UPLOAD_QUOTA (1G) and
#                  MESSAGE_QUOTA (128M) when they are not that, UPLOAD_DELETE when
#                  it is 0; in a cluster NODE, SEED
#                  and ERL_DIST_PORT; each line a part that is on adds
#                  (settings= in its description); with
#                  FEDERATION off or a list, S2S_ACCESS and S2S_SERVERS;
#                  with state/<domain>/reserved-names, RESERVED_NAMES

ejabberd_check() {
    # A state directory of the 0.1 line: its accounts are in mnesia, and this
    # make env would write PostgreSQL settings over it without a word.
    ! grep -q '^EJABBERD_MACRO_AUTH_METHOD=.*mnesia' "$state/settings.env" 2>/dev/null || [ "${MOVED_FROM_01:-}" = 1 ] ||
        die "$state is a deployment of the 0.1 line, whose accounts are in mnesia, and this make env would write PostgreSQL settings over it: keep it on its own line, with IMAGE=<name>:0.1 and that line's make env, where it goes on working, or move it by the steps of docs/move-from-0.1.md, one of which is this make env with MOVED_FROM_01=1. Nothing was written"
    # read up to 202612.1: without a word its accounts would get the limit, and lose their oldest messages
    [ ! -s "$state/quota-exempt.yml" ] ||
        die "$state/quota-exempt.yml is not read any more. For each account in it: ./quota.sh $DOMAIN set <name> messages unlimited (docs/accounts.md, \"The quotas\"), while the deployment runs; then delete the file and run make env again. Nothing was written"
    [ -z "${USER_INVITES:-}" ] || die "USER_INVITES is SERVER=prosody's: with ejabberd every account may invite (mod_invites)"
    # the deployment's own reserved names: admin@<domain> is the
    # administrator here, so no list may give that name to a client
    reserved=$(own_reserved) || exit 1
    [ -z "$reserved" ] || case " $reserved " in *' admin '*) ;; *) die "$state/reserved-names does not reserve admin: admin@<domain> is this server's administrator, and whoever registered the name would be it" ;; esac
}

ejabberd_settings() {
    # with a part that has guests the domain takes anonymous logins too (SASL
    # ANONYMOUS beside the accounts' SCRAM and FAST)
    auth=sql services="conference.$DOMAIN"
    for c in $(components); do
        is_on "$c" && cget "$c" guests >/dev/null || continue
        auth='[sql, anonymous]'
        # the part's own name, unless it is the rooms' service: conference.<domain> is named already
        [ "$rooms" = "$c" ] || services="$services, $(cget "$c" guests).$DOMAIN"
    done
    # with more domains the guests are the first domain's alone: anonymous
    # logins go into its host_config, and the other domains have accounts only
    host_config=
    if [ -n "$more" ] && [ "$auth" != sql ]; then
        host_config="{\"$DOMAIN\": {auth_method: $auth}}" auth=sql
    fi
    printf '%s\n' '# make env: this deployment (rewritten by every make env)' \
        "EJABBERD_MACRO_XMPP_DOMAIN=$DOMAIN" "EJABBERD_MACRO_TURN_IP=$IP" \
        "EJABBERD_MACRO_POW_DIFFICULTY=$pow" "EJABBERD_MACRO_REGISTRATION_TIMEOUT=$reg" \
        "EJABBERD_MACRO_UPLOAD_URL=$upload_url" "EJABBERD_MACRO_ACME_URL=$acme_url" \
        "EJABBERD_MACRO_AUTH_METHOD=$auth" "EJABBERD_MACRO_GUEST_SERVICES=[$services]" \
        "EJABBERD_MACRO_ANONYMOUS_POW=$anon_pow" \
        "EJABBERD_MACRO_SQL_HOST=$sql_host" "EJABBERD_MACRO_SQL_PORT=$sql_port" \
        "EJABBERD_MACRO_SQL_DATABASE=$sql_db" "EJABBERD_MACRO_SQL_USER=$sql_user" \
        "EJABBERD_MACRO_SQL_POOL=$sql_pool" "EJABBERD_MACRO_SQL_SSL=$sql_ssl_macro" \
        "EJABBERD_MACRO_COMPONENT_LISTEN=$([ "$mode" = cluster ] && echo 0.0.0.0 || echo 127.0.0.1)" > "$state/settings.env.tmp"
    quota_lines EJABBERD_MACRO_ >> "$state/settings.env.tmp"
    [ "$upload_delete" = 1 ] || echo "EJABBERD_MACRO_UPLOAD_DELETE=false" >> "$state/settings.env.tmp"
    # a cluster's node: its name, the seed it joins, the distribution's port
    # (the image's ejabberdctl.cfg and entry point); no limit on failed
    # logins, since a balancer in front gives all clients one address
    [ "$mode" != cluster ] || printf '%s\n' "NODE=$node" "SEED=$seed" "ERL_DIST_PORT=$dist_port" "EJABBERD_MACRO_FAIL2BAN_EXEMPT=all" >> "$state/settings.env.tmp"
    # what the parts that are on ask of the image's entry point
    for c in $(components); do
        ! is_on "$c" || getall "$here/components/$c/component" settings >> "$state/settings.env.tmp"
    done
    # more domains: the hosts, push.<first> in each one's service discovery
    # (the clients look their push service up there), the first's guests
    if [ -n "$more" ]; then
        printf '%s\n' "EJABBERD_MACRO_XMPP_DOMAINS=[$(for d in $DOMAIN $more; do printf '"%s"\n' "$d"; done | paste -sd, - | sed 's/,/, /g')]" \
            "EJABBERD_MACRO_DISCO_EXTRA=[\"push.$DOMAIN\"]" >> "$state/settings.env.tmp"
        [ -z "$host_config" ] || echo "EJABBERD_MACRO_HOST_CONFIG=$host_config" >> "$state/settings.env.tmp"
    fi
    # the deployment's own reserved names, in place of the image's list
    [ -z "$reserved" ] || echo "EJABBERD_MACRO_RESERVED_NAMES=[$(printf '"%s"\n' $reserved | paste -sd, - | sed 's/,/, /g')]" >> "$state/settings.env.tmp"
    # the rooms on a part: the image's entry point then leaves mod_muc out
    [ "$rooms" = muc ] || echo "ROOMS=$rooms" >> "$state/settings.env.tmp"
    # federation, when it is not with everybody (ejabberd.yml: s2s_access;
    # without these lines its defaults, every server)
    case $federation in
        on) ;;
        off) echo "EJABBERD_MACRO_S2S_ACCESS=none" >> "$state/settings.env.tmp" ;;
        *)  printf '%s\n' "EJABBERD_MACRO_S2S_ACCESS=federation" \
                "EJABBERD_MACRO_S2S_SERVERS=[$(for d in $federation; do printf '"%s"\n"*.%s"\n' "$d" "$d"; done | paste -sd, - | sed 's/,/, /g')]" >> "$state/settings.env.tmp" ;;
    esac
}
