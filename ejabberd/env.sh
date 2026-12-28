# scripts/env.sh's part for SERVER=ejabberd, read by it (its variables and functions
# are scripts/env.sh's).
#
#   settings.env   ejabberd's macros (rewritten), EJABBERD_MACRO_<NAME> each:
#                  XMPP_DOMAIN, TURN_IP, UPLOAD_URL, ACME_URL; who may
#                  register (scripts/env.sh's registration_lines, without the prefix); the
#                  PostgreSQL's (SQL_HOST, SQL_PORT 5432, SQL_DATABASE and
#                  SQL_USER ejabberd, SQL_POOL 10, ENABLE_SQL_TLS); AUTH_METHOD,
#                  which takes anonymous logins too with ENABLE_GUESTS=yes;
#                  GUEST_SERVICES, the main address of the rooms; ENABLE_GUESTS and
#                  GUESTS_DIFFICULTY (without the prefix); COMPONENT_LISTEN; UPLOAD_QUOTA and
#                  MESSAGE_QUOTA (bytes, or unlimited); ENABLE_UPLOAD_DELETE when
#                  it is 0; in a cluster NODE, SEED
#                  and ERL_DIST_PORT; each line a part that is on adds
#                  (settings= in its description); with
#                  FEDERATION off or a list, S2S_ACCESS and S2S_SERVERS;
#                  with state/<domain>/reserved-names, RESERVED_NAMES;
#                  ADMIN_NAME, the administrator's when it is not admin;
#                  with LEGACY_SCRAM=yes (off unless given, kept here, no turns
#                  it off) LEGACY_SCRAM and SASL1_HIDDEN: accounts brought from
#                  another server with SCRAM-SHA-1 hashes alone can sign in
#                  with old clients too (docs/accounts.md);
#                  with ROOMS_AT or ROOMS_ALSO (compose.env's) both as they are: the entry point gives mod_muc
#                  its addresses by them

ejabberd_check() {
    # read up to 202612.1: without a word its accounts would get the limit, and lose their oldest messages
    [ ! -s "$state/quota-exempt.yml" ] ||
        die "$state/quota-exempt.yml is not read any more. For each account in it: scripts/quota.sh $DOMAIN set <name> messages unlimited (docs/accounts.md, \"The quotas\"), while the deployment runs; then delete the file and run make env again. Nothing was written"
    legacy_scram=${LEGACY_SCRAM:-$(saved settings.env LEGACY_SCRAM || echo 0)}
    case $legacy_scram in 0|1) ;; *) die "LEGACY_SCRAM is yes or no, not '$legacy_scram'" ;; esac
    # the deployment's own reserved names: admin@<domain> is the
    # administrator here, so no list may give that name to a client
    reserved=$(own_reserved) || exit 1
    [ -z "$reserved" ] || case " $reserved " in *' admin '*) ;; *) die "$state/reserved-names does not reserve admin: admin@<domain> is this server's administrator, and whoever registered the name would be it" ;; esac
}

ejabberd_settings() {
    # with ENABLE_GUESTS=yes the domain takes anonymous
    # logins too (SASL ANONYMOUS beside the accounts' SCRAM and FAST)
    auth=sql; [ "$guests" = 0 ] || auth='[sql, anonymous]'
    # with more domains the guests are the first domain's alone: anonymous
    # logins go into its host_config, and the other domains have accounts only
    host_config=
    if [ -n "$more" ] && [ "$auth" != sql ]; then
        host_config="{\"$DOMAIN\": {auth_method: $auth}}" auth=sql
    fi
    printf '%s\n' '# make env: this deployment (rewritten by every make env)' \
        "EJABBERD_MACRO_XMPP_DOMAIN=$DOMAIN" "EJABBERD_MACRO_TURN_IP=$IP" \
        "EJABBERD_MACRO_UPLOAD_URL=$upload_url" "EJABBERD_MACRO_ACME_URL=$acme_url" \
        "EJABBERD_MACRO_AUTH_METHOD=$auth" "EJABBERD_MACRO_GUEST_SERVICES=[$(rooms_main "$DOMAIN")]" \
        "EJABBERD_MACRO_SQL_HOST=$sql_host" "EJABBERD_MACRO_SQL_PORT=$sql_port" \
        "EJABBERD_MACRO_SQL_DATABASE=$sql_db" "EJABBERD_MACRO_SQL_USER=$sql_user" \
        "EJABBERD_MACRO_SQL_POOL=$sql_pool" "EJABBERD_MACRO_SQL_SSL=$sql_ssl_macro" \
        "EJABBERD_MACRO_COMPONENT_LISTEN=$([ "$mode" = cluster ] && echo 0.0.0.0 || echo 127.0.0.1)" > "$state/settings.env.tmp"
    { registration_lines; guests_lines; } >> "$state/settings.env.tmp"
    quota_lines EJABBERD_MACRO_ >> "$state/settings.env.tmp"
    [ "$upload_delete" = 1 ] || echo "EJABBERD_MACRO_UPLOAD_DELETE=false" >> "$state/settings.env.tmp"
    # the files' content is in a store: the server gives none out itself, on no port
    ! is_on s3uploads || echo "EJABBERD_MACRO_UPLOAD_HANDLER=mod_account_quota_http" >> "$state/settings.env.tmp"
    # a cluster's node: its name, the seed it joins, the distribution's port
    # (the image's ejabberdctl.cfg and entry point); no limit on failed
    # logins, since a balancer in front gives all clients one address
    [ "$mode" != cluster ] || printf '%s\n' "NODE=$node" "SEED=$seed" "ERL_DIST_PORT=$dist_port" "EJABBERD_MACRO_FAIL2BAN_EXEMPT=all" \
        "EJABBERD_MACRO_CLUSTER_REUNITE=$([ "$reunite" = 1 ] && echo true || echo false)" >> "$state/settings.env.tmp"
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
    # the administrator make setup made, when it is not admin@<domain>
    [ "${admin_name:-admin}" = admin ] || echo "EJABBERD_MACRO_ADMIN_NAME=$admin_name" >> "$state/settings.env.tmp"
    # the rooms on a part: the image's entry point then leaves mod_muc out
    [ "$rooms" = muc ] || echo "ROOMS=$rooms" >> "$state/settings.env.tmp"
    # which keep things by an address: a deleted account's name is freed by scripts/free-name.sh then (mod_tombstones)
    by_address=$(for c in mux tackygram deltagram; do ! is_on $c || echo $c; done | paste -sd, -)
    [ -z "$by_address" ] || echo "EJABBERD_MACRO_BY_ADDRESS=[$by_address]" >> "$state/settings.env.tmp"
    # uploads at a stock ejabberd's own path, for the links of one that was moved here: ejabberd serves /upload/ too.
    # Any other path but /files/ is the operator's own, whose proxy leads it to /files/
    [ "$(printf '%s' "$upload_url" | sed 's|^[a-z]*://[^/]*/*||; s|/*$||')" != upload ] || echo "UPLOAD_PATH=upload" >> "$state/settings.env.tmp"
    # one of 202612.1 or .2 (its settings.env, still there, has no REGISTRATION) with such an address and several domains
    if [ -n "$more" ] && [ -f "$state/settings.env" ] && ! grep -q '^REGISTRATION=' "$state/settings.env" &&
        grep -q '^EJABBERD_MACRO_XMPP_DOMAINS=.*,' "$state/settings.env" && grep -q '^EJABBERD_MACRO_UPLOAD_URL=.*@HOST@' "$state/settings.env"; then
        echo "make env: uploads: with @HOST@ in UPLOAD_URL each domain beside $DOMAIN has its files at that very address now, without its name behind it: links its people sent before this update open no more. The files stay on the disk, new links work, and $DOMAIN's are as they were" >&2
    fi
    # rooms that are not at conference.<domain> alone
    [ -z "$rooms_at$rooms_also" ] || printf '%s\n' "ROOMS_AT=$rooms_at" "ROOMS_ALSO=$rooms_also" >> "$state/settings.env.tmp"
    # accounts that came with SCRAM-SHA-1's hash alone: old clients are offered no other
    [ "$legacy_scram" = 0 ] || printf '%s\n' "LEGACY_SCRAM=1" \
        "EJABBERD_MACRO_SASL1_HIDDEN=[scram_sha256, scram_sha512]" >> "$state/settings.env.tmp"
    # federation, when it is not with everybody (ejabberd.yml: s2s_access;
    # without these lines its defaults, every server)
    case $federation in
        on) ;;
        off) echo "EJABBERD_MACRO_S2S_ACCESS=none" >> "$state/settings.env.tmp" ;;
        *)  printf '%s\n' "EJABBERD_MACRO_S2S_ACCESS=federation" \
                "EJABBERD_MACRO_S2S_SERVERS=[$(for d in $federation; do printf '"%s"\n"*.%s"\n' "$d" "$d"; done | paste -sd, - | sed 's/,/, /g')]" >> "$state/settings.env.tmp" ;;
    esac
}
