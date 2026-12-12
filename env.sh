#!/bin/sh
# make env: everything a deployment is, in state/<domain>/ (README.md,
# "Configuration"). The Makefile runs it with DOMAIN, IP, CERTS, TACKYGRAM,
# DELTAGRAM, DIRECTORY, MUX, MATRIX_GW, UP_GATEWAY, ENGINE and the images; the other settings come from the environment
# (make passes those given on its command line). Everything is checked
# before anything is written. A second run keeps the secrets and keys, and
# every setting not given is as the last run wrote it, else its default;
# given empty, it is empty (CERTS, the parts and ejabberd's macros: not
# given), and PART=0 turns a part off.
#
#   settings.env     ejabberd's macros (rewritten): the PostgreSQL's
#                    (SQL_HOST, given: the operator's, which make pg-schema
#                    prepares; not given or `postgres`: the bundled one,
#                    compose.postgres.yaml; SQL_PORT 5432, SQL_DATABASE and
#                    SQL_USER ejabberd, SQL_POOL 10, SQL_SSL 0 or 1); with MUX=1 AUTH_METHOD
#                    takes anonymous logins too, for the group rooms' guests,
#                    GUEST_SERVICES names mux.<domain> beside conference.,
#                    and ANONYMOUS_POW (auto, 0 or a number of hex digits;
#                    default auto); mux/env's MUX_WEB (mux -web: the web
#                    app whose guest page takes the rooms' guests, default
#                    https://web.<domain>/, empty for none); with
#                    MATRIX_GW=1 the line MATRIX_GW=1, which turns the Matrix
#                    gateway on (ejabberd/matrix-gw.yml; compose.matrix-gw.yaml
#                    publishes its 8448)
#   postgres.env     0600, with the bundled PostgreSQL: its user, database
#                    and password (rewritten)
#   secrets.env      0600, the PostgreSQL's password (SQL_PASSWORD: given,
#                    else generated once), the STUN secret, the Matrix federation's signing
#                    key and each component listener's hosts map, every
#                    name with a secret of its own; each made once (added
#                    to an older file that lacks it)
#   compose.env      compose's variables: the project, its files, the images (rewritten)
#   apushd/          the push daemon's, each file 0640, its group 65534 as the
#                    containers see it (apushd runs as 65534:65534):
#     settings.json  rewritten: the component, one module per key there is
#                    and, with PUBLIC_PUSH=1, the public path; with
#                    UP_GATEWAY=1 the UnifiedPush gateway (up.<domain>)
#     vapid.pem      Web Push, made once
#     register-N.key with PUBLIC_PUSH=1: the keys apushd signs the secrets of
#                    other servers' registrations with (https://ns.another.im/push/register/0),
#                    register-1.key made once; the highest N signs, the
#                    others are still accepted (a rotation: add N+1, remove
#                    the old one 30 days later, make env each time)
#     up.key         with UP_GATEWAY=1: the key the UnifiedPush endpoints'
#                    tokens are sealed with, made once (a new one voids
#                    every endpoint; the apps then register again)
#     apns.p8        iOS, put there by hand; needs APNS_KEY_ID, APNS_TEAM_ID, IOS_BUNDLE
#     fcm.json       FCM, copied from FCM_KEY once checked, kept when not given
#   tackygram/       0700, with TACKYGRAM=1:
#     env            0600, rewritten: the gateway's domain, its component secret,
#                    TG_API_ID, TG_API_HASH, the calls' settings and its
#                    HTTPS listener's (TACKYGRAM_HTTPS_PORT, 5444), its
#                    plain loopback listener off (TACKYGRAM_HTTP_LISTEN):
#                    the network namespace is ejabberd's and apushd's too;
#                    TACKYGRAM_TEST_DC=1 (Telegram's test servers, for an
#                    interop stand's test accounts) when set, and every
#                    other KEY=value line added by hand kept as it is
#     key            the master key, made once, 0400 owned by the container's user
#   deltagram/       0700, with DELTAGRAM=1:
#     env            0600, rewritten: delta.<domain>, the mail domain, its
#                    component secret, LEGACY_MX and SMARTHOST
#     key            the master key, made once by the gateway's image
#                    (postimeesd keygen), 0400 owned by the container's user
#     dkim.pem       the domain's DKIM key (selector deltagram), made once the
#                    same way (postimeesd dkim-keygen)
#     dkim.txt       the TXT record dkim-keygen printed, for make dns
#   directory/       0700, with DIRECTORY=1:
#     env            0600, rewritten: people.<domain>, its component secret and port and
#                    DIRECTORY_COUNTRY_CODE   the country of a number written without
#                                             one, 1-3 digits (default none)
#                    DIRECTORY_LOCAL_ONLY     1: only this server's users search (default),
#                                             0: every federated server's too
#                    DIRECTORY_SELF_PHONE     1: users list their own phone (default),
#                                             0: a phone only from the registry import
#                    DIRECTORY_SELF_CODE      the same for the personal code
#   mux/             0700, with MUX=1:
#     env            0600, rewritten: mux.<domain>, the server's domain, the
#                    port of its own listener (5348) and its own secret
#
# MODE=single (the default) or cluster (README.md "Modes and cluster"), kept in
# compose.env. In a cluster: NODE, this host's private IPv4 address, the node
# ejabberd@<NODE>; SEED, the first node's (empty on the first node itself),
# which this one joins; ERL_DIST_PORT (4370), the distribution's one port,
# published on NODE alone; UPLOAD_DIR, the uploads' directory every node
# mounts; ERLANG_COOKIE in secrets.env (made once: copy the state directory
# to the other hosts). CERTS=acme is refused there; SQL_HOST is needed but
# on the first node, whose bundled PostgreSQL is then published on NODE.
#
# PUBLIC_PUSH=1 opens push.<domain> to the accounts of other servers (XEP-0357
# over federation: README.md "Push for other servers"), PUBLIC_PUSH=0 closes
# it; PUBLIC_PUSH_DENY lists the server domains refused there (spaces or
# commas; a domain's subdomains too).
#
# UP_GATEWAY=1 adds the UnifiedPush gateway (README.md "UnifiedPush
# gateway"): apushd's second component up.<domain>, for Conversations,
# Monocles and Cheogram as UnifiedPush distributors, and its HTTP endpoint
# on the host's loopback (UP_GATEWAY_PORT, default 8091) for the TLS proxy
# that is https://up.<domain> (UP_GATEWAY_URL says otherwise).
# UP_GATEWAY_OPEN=1 lets other servers' accounts register there (over
# federation), 0 (the default) this server's alone; UP_GATEWAY_DENY lists
# server domains refused (as PUBLIC_PUSH_DENY).
#
# TG_API_ID, TG_API_HASH, TACKYGRAM_CALL_PORTS (default 50300-50399),
# TACKYGRAM_CALL_STUN, TACKYGRAM_TEST_DC and TACKYGRAM_HTTPS_PORT are kept
# in tackygram/env; TACKYGRAM_CALL_IP is the environment's, else IP. The
# calls' range may not overlap the other UDP ports the deployment
# publishes: 3478, the TURN relay's 49160-49199 and, with MUX=1, the voice's
# 50000-50200 and 3479 (make env refuses it). LEGACY_MX (host[:port], where
# mail that is not chat goes) and SMARTHOST (host:port [user:pass], for a
# host that may not send on port 25) default to none.
set -eu
: "${DOMAIN:?}" "${IP:?}" "${ENGINE:?}" "${IMAGE:?}" "${APUSHD_IMAGE:?}" "${POSTGRES_IMAGE:?}"
state=$(cd "$(dirname "$0")" && pwd)/state/$DOMAIN
die() { echo "make env: $*" >&2; exit 1; }
saved() {   # saved FILE NAME: NAME's (or EJABBERD_MACRO_NAME's) value in state/<domain>/FILE
    grep -q "^\(EJABBERD_MACRO_\)\{0,1\}$2=" "$state/$1" 2>/dev/null &&
        sed -n "s/^\(EJABBERD_MACRO_\)\{0,1\}$2=//p" "$state/$1"
}
keep() {    # keep FILE NAME DEFAULT: the environment's (empty too), else saved, else DEFAULT
    printenv "$2" || saved "$1" "$2" || echo "$3"
}
pick() {    # pick FILE NAME DEFAULT: as keep, but an empty NAME is not given
    eval "[ -z \"\${$2:-}\" ]" || { eval "echo \"\$$2\""; return; }
    saved "$1" "$2" || echo "$3"
}
MUX=${MUX:-}
# CERTS and the parts: as given, else as before (a part is on when
# compose.env's COMPOSE_FILE has its file), else files and off; make passes
# them empty when not given, so 0 is how a part is turned off
CERTS=$(pick compose.env CERTS files)
case $CERTS in files|acme) ;; *) die "CERTS is files or acme" ;; esac
for f in TACKYGRAM DELTAGRAM DIRECTORY MUX MATRIX_GW UP_GATEWAY; do
    eval "v=\${$f:-}"
    case $v:$(saved compose.env COMPOSE_FILE || :): in
        :*:compose.$(echo $f | tr A-Z_ a-z-).yaml:*|1:*) v=1 ;;
        :*|0:*) v= ;;
        *) die "$f is 0 or 1, not '$v'" ;;
    esac
    eval "$f=\$v"
done
[ -z "$TACKYGRAM" ] || : "${TACKYGRAM_IMAGE:?}"
[ -z "$DELTAGRAM" ] || : "${DELTAGRAM_IMAGE:?}"
[ -z "$DIRECTORY" ] || : "${DIRECTORY_IMAGE:?}"
[ -z "$MUX" ] || : "${MUX_IMAGE:?}"

public=$(keep compose.env PUBLIC_PUSH '')
case $public in ''|0|1) ;; *) die "PUBLIC_PUSH is 0 or 1, not '$public'" ;; esac
deny=$(keep compose.env PUBLIC_PUSH_DENY '' | tr ',' ' ')
deny=$(echo $deny)     # one space between names
for d in $deny; do
    case $d in *[!A-Za-z0-9.-]*|.*|*.|*..*) die "PUBLIC_PUSH_DENY: '$d' is not a domain" ;; esac
done
# the upload listener's port on the host's loopback, for the TLS proxy
# that is https://upload.<domain>/ (compose.yaml)
upload_port=$(keep compose.env UPLOAD_PORT 5445)
case $upload_port in ''|0*|*[!0-9]*) die "UPLOAD_PORT is a port, not '$upload_port'" ;; esac
[ "$upload_port" -le 65535 ] || die "UPLOAD_PORT is a port, not '$upload_port'"
if [ -n "$UP_GATEWAY" ]; then
    up_open=$(keep compose.env UP_GATEWAY_OPEN 0)
    case $up_open in 0|1) ;; *) die "UP_GATEWAY_OPEN is 0 or 1, not '$up_open'" ;; esac
    up_deny=$(keep compose.env UP_GATEWAY_DENY '' | tr ',' ' ')
    up_deny=$(echo $up_deny)
    for d in $up_deny; do
        case $d in *[!A-Za-z0-9.-]*|.*|*.|*..*) die "UP_GATEWAY_DENY: '$d' is not a domain" ;; esac
    done
    up_port=$(keep compose.env UP_GATEWAY_PORT 8091)
    case $up_port in ''|0*|*[!0-9]*) die "UP_GATEWAY_PORT is a port, not '$up_port'" ;; esac
    [ "$up_port" -le 65535 ] || die "UP_GATEWAY_PORT is a port, not '$up_port'"
    up_url=$(keep compose.env UP_GATEWAY_URL "https://up.$DOMAIN")
    case $up_url in
        https://*|http://*) ;;
        *) die "UP_GATEWAY_URL is the endpoint's https:// URL, not '$up_url'" ;;
    esac
    case $up_url in *[[:space:]\"\'?#]*) die "UP_GATEWAY_URL is a URL without a query, not '$up_url'" ;; esac
    up_url=${up_url%/}
fi
if [ "$public" = 1 ] && ls "$state/apushd"/register-*.key >/dev/null 2>&1; then
    ls "$state/apushd" | grep -q '^register-[1-9][0-9]*\.key$' ||
        die "$state/apushd has register-*.key files and none named register-<number>.key"
fi
if [ -n "${FCM_KEY:-}" ]; then
    [ -f "$FCM_KEY" ] && [ -r "$FCM_KEY" ] || die "FCM_KEY=$FCM_KEY: no such readable file"
    for want in '"type"[[:space:]]*:[[:space:]]*"service_account"' '"project_id"[[:space:]]*:' \
                '"client_email"[[:space:]]*:' '"private_key"[[:space:]]*:[[:space:]]*"-----BEGIN'; do
        grep -q "$want" "$FCM_KEY" || die "FCM_KEY=$FCM_KEY is not a Firebase service account's key" \
            "(a JSON file with \"type\": \"service_account\", project_id, client_email and private_key)"
    done
fi
if [ -f "$state/apushd/apns.p8" ]; then
    : "${APNS_KEY_ID:?apushd/apns.p8 is there: APNS_KEY_ID is needed}" "${APNS_TEAM_ID:?and APNS_TEAM_ID}" "${IOS_BUNDLE:?and IOS_BUNDLE}"
fi
if [ -n "$TACKYGRAM" ]; then
    api_id=$(keep tackygram/env TG_API_ID '') api_hash=$(keep tackygram/env TG_API_HASH '')
    call_ports=$(keep tackygram/env TACKYGRAM_CALL_PORTS 50300-50399)
    test_dc=$(keep tackygram/env TACKYGRAM_TEST_DC '')
    call_stun=$(keep tackygram/env TACKYGRAM_CALL_STUN "stun:$DOMAIN:3478")   # ejabberd's own
    call_ip=${TACKYGRAM_CALL_IP:-$IP}
    https_port=$(keep compose.env TACKYGRAM_HTTPS_PORT 5444)
    case $https_port in ''|0*|*[!0-9]*) die "TACKYGRAM_HTTPS_PORT is a port, not '$https_port'" ;; esac
    [ "$https_port" -le 65535 ] || die "TACKYGRAM_HTTPS_PORT is a port, not '$https_port'"
    case $call_ports in [1-9]*-[1-9]*) ;; *) die "TACKYGRAM_CALL_PORTS is a range, min-max, not '$call_ports'" ;; esac
    lo=${call_ports%-*} hi=${call_ports#*-}
    case $lo$hi in *[!0-9]*) die "TACKYGRAM_CALL_PORTS is a range, min-max, not '$call_ports'" ;; esac
    [ "$lo" -le "$hi" ] && [ "$hi" -le 65535 ] || die "TACKYGRAM_CALL_PORTS is a range, min-max, not '$call_ports'"
    # the deployment's other UDP ports (compose.yaml, compose.mux.yaml): one
    # port published twice makes compose refuse to start, or worse
    for r in 3478-3478 49160-49199 ${MUX:+50000-50200 3479-3479}; do
        [ "$hi" -lt "${r%-*}" ] || [ "$lo" -gt "${r#*-}" ] || {
            case $r in 3478-3478) what="ejabberd's STUN and TURN, 3478" ;; 49160-49199) what="ejabberd's TURN relay, $r" ;;
                50000-50200) what="the group rooms' voice (MUX=1), $r" ;; *) what="the group rooms' TURN (MUX=1), 3479" ;; esac
            die "TACKYGRAM_CALL_PORTS=$call_ports overlaps $what, on UDP: give the gateway's calls another range, such as the default 50300-50399"
        }
    done
    case $test_dc in ''|0|1) ;; *) die "TACKYGRAM_TEST_DC is 0 or 1, not '$test_dc'" ;; esac
fi
if [ -n "$DELTAGRAM" ]; then
    legacy_mx=$(keep deltagram/env LEGACY_MX '') smarthost=$(keep deltagram/env SMARTHOST '')
    case $legacy_mx in *[[:space:]]*) die "LEGACY_MX is host[:port], not '$legacy_mx'" ;; esac
    case $smarthost in *'
'*) die "SMARTHOST is one line, host:port [user:pass]" ;; esac
fi
if [ -n "$DIRECTORY" ]; then   # libtacky's defaults (its tacky/xmpp/directory/README.md)
    country=$(keep directory/env DIRECTORY_COUNTRY_CODE '') country=${country#+}
    local_only=$(keep directory/env DIRECTORY_LOCAL_ONLY 1)
    self_phone=$(keep directory/env DIRECTORY_SELF_PHONE 1)
    self_code=$(keep directory/env DIRECTORY_SELF_CODE 1)
    case $country in ''|[1-9]|[1-9][0-9]|[1-9][0-9][0-9]) ;;
        *) die "DIRECTORY_COUNTRY_CODE is one to three digits, not '$country'" ;; esac
    for v in LOCAL_ONLY=$local_only SELF_PHONE=$self_phone SELF_CODE=$self_code; do
        case ${v#*=} in 0|1) ;; *) die "DIRECTORY_${v%%=*} is 0 or 1, not '${v#*=}'" ;; esac
    done
fi

# the PostgreSQL: SQL_HOST given, the operator's; not given (as before) or
# `postgres`, the bundled one, the compose service of that name
sql_host=$(pick settings.env SQL_HOST postgres)
sql_port=$(pick settings.env SQL_PORT 5432)
sql_db=$(pick settings.env SQL_DATABASE ejabberd)
sql_user=$(pick settings.env SQL_USER ejabberd)
sql_pool=$(pick settings.env SQL_POOL 10)
sql_ssl=$(keep compose.env SQL_SSL 0)
case $sql_host in *[!A-Za-z0-9.:_-]*|'') die "SQL_HOST is a host name or address, not '$sql_host'" ;; esac
case $sql_port in 0*|*[!0-9]*) die "SQL_PORT is a port, not '$sql_port'" ;; esac
[ "$sql_port" -le 65535 ] || die "SQL_PORT is a port, not '$sql_port'"
case $sql_pool in 0*|*[!0-9]*) die "SQL_POOL is a number of connections, not '$sql_pool'" ;; esac
for v in "SQL_DATABASE=$sql_db" "SQL_USER=$sql_user"; do
    case ${v#*=} in [A-Za-z_]*) ;; *) die "${v%%=*} is a name (letters, digits, _), not '${v#*=}'" ;; esac
    case ${v#*=} in *[!A-Za-z0-9_]*) die "${v%%=*} is a name (letters, digits, _), not '${v#*=}'" ;; esac
done
case $sql_ssl in 0) sql_ssl_macro=false ;; 1) sql_ssl_macro=true ;; *) die "SQL_SSL is 0 or 1, not '$sql_ssl'" ;; esac
# a macro is YAML: a password of these characters, and not a number, is a string
case ${SQL_PASSWORD:-} in
    '') ;;
    *[!A-Za-z0-9._~-]*|[0-9.-]*) die "SQL_PASSWORD: letters, digits and . _ ~ -, starting with a letter (ejabberd reads it as YAML)" ;;
esac
pg_bundled=; [ "$sql_host" != postgres ] || pg_bundled=1

# ejabberd's descriptors (compose.yaml's ulimit)
nofile=$(keep compose.env NOFILE 524288)
case $nofile in ''|0*|*[!0-9]*) die "NOFILE is a number of descriptors, not '$nofile'" ;; esac
# single or cluster
mode=$(keep compose.env MODE single)
case $mode in
    single) node= seed= dist_port= upload_dir= ;;
    cluster)
        node=$(keep compose.env NODE '') seed=$(keep compose.env SEED '')
        dist_port=$(keep compose.env ERL_DIST_PORT 4370) upload_dir=$(keep compose.env UPLOAD_DIR '')
        is_ip() { echo "$1" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; }
        is_ip "$node" || die "MODE=cluster: NODE is this host's private IPv4 address, not '$node'"
        [ -z "$seed" ] || is_ip "$seed" || die "SEED is the first node's private IPv4 address, not '$seed'"
        [ "$seed" != "$node" ] || seed=
        case $dist_port in ''|0*|*[!0-9]*) die "ERL_DIST_PORT is a port, not '$dist_port'" ;; esac
        [ "$CERTS" != acme ] || die "MODE=cluster takes CERTS=files: ejabberd's ACME answers on one node only (README.md \"Modes and cluster\")"
        case $upload_dir in /*) ;; *) die "MODE=cluster: UPLOAD_DIR is the absolute path of the uploads' directory all nodes share, not '$upload_dir'" ;; esac
        [ -d "$upload_dir" ] || die "UPLOAD_DIR=$upload_dir: no such directory"
        [ -z "$pg_bundled" ] || [ -z "$seed" ] ||
            die "MODE=cluster: SQL_HOST is the PostgreSQL the nodes share (the first node's NODE when it runs the bundled one)"
        ;;
    *) die "MODE is single or cluster, not '$mode'" ;;
esac

# ejabberd; with MUX=1 the domain takes anonymous logins too (SASL
# ANONYMOUS beside the accounts' SCRAM and FAST): the group rooms' guests
auth=sql services="[conference.$DOMAIN]"
[ -z "$MUX" ] || { auth='[sql, anonymous]'; services="[conference.$DOMAIN, mux.$DOMAIN]"; }
anon_pow=$(pick settings.env ANONYMOUS_POW auto)
pow=$(pick settings.env POW_DIFFICULTY 6) reg=$(pick settings.env REGISTRATION_TIMEOUT 600)
upload_url=$(pick settings.env UPLOAD_URL "https://upload.$DOMAIN/files/")
acme_url=$(pick settings.env ACME_URL https://acme-v02.api.letsencrypt.org/directory)
case $anon_pow in auto|0|[1-9]|[1-9][0-9]) ;; *) die "ANONYMOUS_POW is auto or a number of hex digits, not '$anon_pow'" ;; esac
mkdir -p "$state/certs" "$state/apushd"
chmod 0700 "$state"   # no other user of the host reads certs/ (the containers see their mounts alone)
printf '%s\n' '# make env: this deployment (rewritten by every make env)' \
    "EJABBERD_MACRO_XMPP_DOMAIN=$DOMAIN" "EJABBERD_MACRO_TURN_IP=$IP" \
    "EJABBERD_MACRO_POW_DIFFICULTY=$pow" "EJABBERD_MACRO_REGISTRATION_TIMEOUT=$reg" \
    "EJABBERD_MACRO_UPLOAD_URL=$upload_url" "EJABBERD_MACRO_ACME_URL=$acme_url" \
    "EJABBERD_MACRO_AUTH_METHOD=$auth" "EJABBERD_MACRO_GUEST_SERVICES=$services" \
    "EJABBERD_MACRO_ANONYMOUS_POW=$anon_pow" \
    "EJABBERD_MACRO_SQL_HOST=$sql_host" "EJABBERD_MACRO_SQL_PORT=$sql_port" \
    "EJABBERD_MACRO_SQL_DATABASE=$sql_db" "EJABBERD_MACRO_SQL_USER=$sql_user" \
    "EJABBERD_MACRO_SQL_POOL=$sql_pool" "EJABBERD_MACRO_SQL_SSL=$sql_ssl_macro" \
    "EJABBERD_MACRO_COMPONENT_LISTEN=$([ "$mode" = cluster ] && echo 0.0.0.0 || echo 127.0.0.1)" > "$state/settings.env"
# a cluster's node: its name, the seed it joins, the distribution's port
# (the image's ejabberdctl.cfg and entry point)
[ "$mode" != cluster ] || printf '%s\n' "NODE=$node" "SEED=$seed" "ERL_DIST_PORT=$dist_port" >> "$state/settings.env"
# the Matrix gateway, off unless asked for: the image's entry point reads
# MATRIX_GW (ejabberd/matrix-gw.yml)
[ -z "$MATRIX_GW" ] || echo "MATRIX_GW=1" >> "$state/settings.env"
rand() { head -c 48 /dev/urandom | base64 | tr -d '/+=' | head -c 40; }
[ -f "$state/secrets.env" ] || (umask 077; for m in COMPONENT_SECRET STUN_SECRET; do
    echo "EJABBERD_MACRO_$m=$(rand)"
    done > "$state/secrets.env")
# the Matrix federation's ed25519 key: a 32-byte seed in base64, never
# changed once made (the federation caches it by its name, anotherim);
# made with the gateway off too, so turning it on later keeps one key
grep -q '^EJABBERD_MACRO_MATRIX_KEY=.' "$state/secrets.env" ||
    echo "EJABBERD_MACRO_MATRIX_KEY=$(head -c 32 /dev/urandom | base64)" >> "$state/secrets.env"
# the PostgreSQL's password: given, it replaces the kept one; else made once
if [ -n "${SQL_PASSWORD:-}" ]; then
    (umask 077; { grep -v '^EJABBERD_MACRO_SQL_PASSWORD=' "$state/secrets.env" || :
        echo "EJABBERD_MACRO_SQL_PASSWORD=$SQL_PASSWORD"; } > "$state/secrets.env.tmp")
    mv "$state/secrets.env.tmp" "$state/secrets.env"
fi
grep -q '^EJABBERD_MACRO_SQL_PASSWORD=.' "$state/secrets.env" ||
    echo "EJABBERD_MACRO_SQL_PASSWORD=s$(rand)" >> "$state/secrets.env"
# the Erlang cookie, the same on every node of a cluster
grep -q '^ERLANG_COOKIE=.' "$state/secrets.env" || echo "ERLANG_COOKIE=$(rand)" >> "$state/secrets.env"
sql_password=$(sed -n 's/^EJABBERD_MACRO_SQL_PASSWORD=//p' "$state/secrets.env")
# the bundled PostgreSQL's own settings: its first start makes the user and
# the database, and runs ejabberd/sql/init.sh (compose.postgres.yaml)
if [ -n "$pg_bundled" ]; then
    (umask 077; printf '%s\n' '# make env: the bundled PostgreSQL (rewritten by every make env)' \
        "POSTGRES_USER=$sql_user" "POSTGRES_DB=$sql_db" "POSTGRES_PASSWORD=$sql_password" > "$state/postgres.env.tmp")
    mv "$state/postgres.env.tmp" "$state/postgres.env"
else
    rm -f "$state/postgres.env"
fi
# each component listener's hosts map (ejabberd.yml), written once: its
# names with a secret of their own; push.<domain> and up.<domain> (apushd)
# on COMPONENT_SECRET. A part not on has its entry, and no one its secret.
component() {   # component MACRO SECRET NAME...: the map, then its secret
    m=$1 s=$2; shift 2
    grep -q "^EJABBERD_MACRO_$m=." "$state/secrets.env" ||
        echo "EJABBERD_MACRO_$m={$(for n; do printf '%s.%s: {password: %s}, ' "$n" "$DOMAIN" "$s"; done | sed 's/, $//')}" >> "$state/secrets.env"
    s=$(sed -n "s/^EJABBERD_MACRO_$m={[^:]*: {password: \([A-Za-z0-9]*\)}.*/\1/p" "$state/secrets.env")
    [ -n "$s" ] || die "$state/secrets.env: EJABBERD_MACRO_$m is not {<name>: {password: <secret>}, ...}"
    echo "$s"
}
secret=$(component PUSH_COMPONENT "$(sed -n 's/^EJABBERD_MACRO_COMPONENT_SECRET=//p' "$state/secrets.env")" push up)
mux_secret=$(component MUX_COMPONENT "m$(rand)" mux)
tg_secret=$(component TELEGRAM_COMPONENT "t$(rand)" telegram)
delta_secret=$(component DELTA_COMPONENT "d$(rand)" delta)
people_secret=$(component PEOPLE_COMPONENT "p$(rand)" people)

# compose
files=compose.yaml
[ -n "$pg_bundled" ] && files=$files:compose.postgres.yaml
[ "$mode" = cluster ] && files=$files:compose.cluster.yaml
[ "$mode" = cluster ] && [ -n "$pg_bundled" ] && files=$files:compose.cluster-postgres.yaml
[ "$CERTS" = acme ] && files=$files:compose.acme.yaml
[ -n "$TACKYGRAM" ] && files=$files:compose.tackygram.yaml
[ -n "$TACKYGRAM" ] && [ "$CERTS" = acme ] && files=$files:compose.tackygram-acme.yaml
[ -n "$DELTAGRAM" ] && files=$files:compose.deltagram.yaml
[ -n "$DIRECTORY" ] && files=$files:compose.directory.yaml
[ -n "$MUX" ] && files=$files:compose.mux.yaml
[ -n "$MUX" ] && [ "$CERTS" = acme ] && files=$files:compose.mux-acme.yaml
[ -n "$MATRIX_GW" ] && files=$files:compose.matrix-gw.yaml
[ -n "$UP_GATEWAY" ] && files=$files:compose.up-gateway.yaml
{
    echo "# make env: compose's variables for this deployment (rewritten by every make env)"
    echo "COMPOSE_PROJECT_NAME=anotherim-$(echo "$DOMAIN" | tr . -)"
    echo "COMPOSE_FILE=$files"
    echo "DOMAIN=$DOMAIN"
    echo "CERTS=$CERTS"
    echo "IMAGE=$IMAGE"
    echo "APUSHD_IMAGE=$APUSHD_IMAGE"
    [ -z "$pg_bundled" ] || echo "POSTGRES_IMAGE=$POSTGRES_IMAGE"
    echo "SQL_SSL=$sql_ssl"
    echo "NOFILE=$nofile"
    echo "MODE=$mode"
    if [ "$mode" = cluster ]; then
        echo "NODE=$node"
        echo "SEED=$seed"
        echo "ERL_DIST_PORT=$dist_port"
        echo "UPLOAD_DIR=$upload_dir"
    fi
    echo "UPLOAD_PORT=$upload_port"
    if [ -n "$TACKYGRAM" ]; then
        echo "TACKYGRAM_IMAGE=$TACKYGRAM_IMAGE"
        echo "TACKYGRAM_CALL_PORTS=$call_ports"
        echo "TACKYGRAM_HTTPS_PORT=$https_port"
    fi
    [ -z "$DELTAGRAM" ] || echo "DELTAGRAM_IMAGE=$DELTAGRAM_IMAGE"
    [ -z "$DIRECTORY" ] || echo "DIRECTORY_IMAGE=$DIRECTORY_IMAGE"
    [ -z "$MUX" ] || { echo "MUX_IMAGE=$MUX_IMAGE"; echo "MUX_PUBLIC_IP=$IP"; }
    [ -z "$public" ] || echo "PUBLIC_PUSH=$public"
    [ -z "$deny" ] || echo "PUBLIC_PUSH_DENY=$deny"
    if [ -n "$UP_GATEWAY" ]; then
        echo "UP_GATEWAY=1"
        echo "UP_GATEWAY_PORT=$up_port"
        echo "UP_GATEWAY_URL=$up_url"
        echo "UP_GATEWAY_OPEN=$up_open"
        [ -z "$up_deny" ] || echo "UP_GATEWAY_DENY=$up_deny"
    fi
} > "$state/compose.env"

# apushd: the component, Web Push always, iOS and FCM when their keys are there
dir=$state/apushd
if [ -n "${FCM_KEY:-}" ]; then
    (umask 077; cp "$FCM_KEY" "$dir/fcm.json.tmp") && mv "$dir/fcm.json.tmp" "$dir/fcm.json"
fi
[ -f "$dir/vapid.pem" ] ||
    (umask 077; openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt -out "$dir/vapid.pem")
if [ "$public" = 1 ]; then
    ls "$dir"/register-*.key >/dev/null 2>&1 ||
        (umask 077; head -c 32 /dev/urandom | base64 > "$dir/register-1.key")
    keys=$(ls "$dir" | sed -n 's/^register-\([1-9][0-9]*\)\.key$/\1/p' | sort -n)
    signer=$(echo "$keys" | tail -1)
fi
if [ -n "$UP_GATEWAY" ] && [ ! -f "$dir/up.key" ]; then
    (umask 077; head -c 32 /dev/urandom | base64 > "$dir/up.key")
fi
apple() {   # apple NAME TOPIC PUSHTYPE ENVIRONMENT
    printf ',\n    "%s": {"type": "apple", "apns": {"auth": {"type": "token", "keyFilePath": "/etc/apushd/apns.p8", "keyId": "%s", "teamId": "%s"}, "topic": "%s", "pushType": "%s", "environment": "%s"}}' \
        "$1" "$APNS_KEY_ID" "$APNS_TEAM_ID" "$2" "$3" "$4"
}
(umask 077; {
    printf '{\n  "component": {"componentHostname": "push.%s", "componentKey": "%s",\n' "$DOMAIN" "$secret"
    printf '                "serverHostname": "127.0.0.1", "serverPort": 5347},\n'
    printf '  "pushModules": {\n'
    printf '    "anotherimWeb": {"type": "webpush", "webpush": {"vapidPrivateKeyPath": "/etc/apushd/vapid.pem", "subject": "mailto:admin@%s"}}' "$DOMAIN"
    if [ -f "$dir/apns.p8" ]; then
        apple anotherimIOSprod "$IOS_BUNDLE" alert production
        apple anotherimIOSdev "$IOS_BUNDLE" alert sandbox
        apple anotherimIOSVoipprod "$IOS_BUNDLE.voip" voip production
        apple anotherimIOSVoipdev "$IOS_BUNDLE.voip" voip sandbox
    fi
    if [ -f "$dir/fcm.json" ]; then
        printf ',\n    "anotherimAndroid": {"type": "google", "fcm": {"fcmSecretPath": "/etc/apushd/fcm.json"}}'
    fi
    printf '\n  }'
    if [ "$public" = 1 ]; then
        # the highest N of register-N.key signs, the others are still accepted
        printf ',\n  "public": {"enabled": true, "secretKeyId": "%s", "secretKeyPath": "/etc/apushd/register-%s.key",\n' "$signer" "$signer"
        printf '             "oldSecretKeys": {%s},\n' "$(for n in $keys; do [ "$n" = "$signer" ] ||
            printf '"%s": "/etc/apushd/register-%s.key"\n' "$n" "$n"; done | paste -sd, - | sed 's/,/, /g')"
        printf '             "deniedDomains": [%s]}' "$(for d in $deny; do printf '"%s"\n' "$d"; done | paste -sd, - | sed 's/,/, /g')"
    fi
    if [ -n "$UP_GATEWAY" ]; then
        # the UnifiedPush gateway: its component on push.<domain>'s secret, its
        # endpoint on every address of the namespace (a published port
        # arrives at the container's address, not its loopback), the
        # revocations in the apushd-up volume
        printf ',\n  "unifiedPush": {"enabled": true, "componentHostname": "up.%s", "listen": "0.0.0.0:8091",\n' "$DOMAIN"
        printf '                  "publicUrl": "%s", "tokenKeyPath": "/etc/apushd/up.key",\n' "$up_url"
        printf '                  "statePath": "/var/lib/apushd/up-revoked.json", "otherServers": %s,\n' \
            "$([ "$up_open" = 1 ] && echo true || echo false)"
        printf '                  "deniedDomains": [%s]}' "$(for d in $up_deny; do printf '"%s"\n' "$d"; done | paste -sd, - | sed 's/,/, /g')"
    fi
    printf '\n}\n'
} > "$dir/settings.json.tmp")
mv "$dir/settings.json.tmp" "$dir/settings.json"
# Every file there is a secret but for its name: 0640, the owner kept and
# the group apushd's, 65534 as its container sees it. As root, that group;
# with rootless podman, the one podman unshare maps it to (a subordinate
# id of the user); else (docker, not root) through a container of the
# server's image.
chmod 0755 "$dir"
apushd_group='chgrp 65534 -- "$@" && chmod 0640 -- "$@"'
if [ "$(id -u)" = 0 ]; then
    sh -c "$apushd_group" sh "$dir"/*
elif [ "${ENGINE##*/}" = podman ]; then
    "$ENGINE" unshare sh -c "$apushd_group" sh "$dir"/*
else
    "$ENGINE" run --rm --user 0 --entrypoint sh -v "$dir:/k:Z" "$IMAGE" \
        -c 'cd /k && chown "$(stat -c %u settings.json):65534" -- * && chmod 0640 -- *'
fi || die "$dir: cannot give its files to apushd's group 65534"
services="Web Push"
[ -f "$dir/apns.p8" ] && services="$services, iOS ($IOS_BUNDLE)"
[ -f "$dir/fcm.json" ] && services="$services, FCM"
[ "$public" = 1 ] && services="$services; open to other servers' accounts (key $signer${deny:+, refusing $deny})"
echo "make env: push: $services" >&2
[ -z "$UP_GATEWAY" ] || echo "make env: UnifiedPush gateway: up.$DOMAIN, endpoints $up_url/push/..., for $([ "$up_open" = 1 ] &&
    echo "every server's accounts${up_deny:+ but $up_deny}" || echo "this server's accounts"); $up_url wants your TLS proxy to 127.0.0.1:$up_port" >&2

# tackygram: its env, and its key handed to the container's user through a
# container of the server's image (the gateway refuses a key others can read)
if [ -n "$TACKYGRAM" ]; then
    dir=$state/tackygram
    mkdir -p "$dir"
    chmod 0700 "$dir"
    # the lines make env writes, then every other KEY=value line of the
    # file as it was (settings added by hand), in their order
    own=$(echo TACKYGRAM_DOMAIN COMPONENT_SECRET TG_API_ID TG_API_HASH TACKYGRAM_CALL_PORTS TACKYGRAM_CALL_IP \
        TACKYGRAM_CALL_STUN TACKYGRAM_TEST_DC TACKYGRAM_HTTP_LISTEN TACKYGRAM_HTTPS_LISTEN \
        TACKYGRAM_TLS_CERT TACKYGRAM_TLS_KEY TACKYGRAM_PROXY_URL)
    (umask 077; { printf '%s\n' '# make env: the Telegram gateway (rewritten by every make env TACKYGRAM=1;' \
        '# other KEY=value lines added by hand are kept, after these)' \
        "TACKYGRAM_DOMAIN=telegram.$DOMAIN" "COMPONENT_SECRET=$tg_secret" \
        "TG_API_ID=$api_id" "TG_API_HASH=$api_hash" \
        "TACKYGRAM_CALL_PORTS=$call_ports" "TACKYGRAM_CALL_IP=$call_ip" \
        "TACKYGRAM_CALL_STUN=$call_stun" \
        "TACKYGRAM_HTTP_LISTEN=off" "TACKYGRAM_HTTPS_LISTEN=:$https_port" \
        "TACKYGRAM_TLS_CERT=/run/tls/cert.pem" "TACKYGRAM_TLS_KEY=/run/tls/key.pem" \
        "TACKYGRAM_PROXY_URL=https://$DOMAIN:$https_port/tg/"
        [ -z "$test_dc" ] || echo "TACKYGRAM_TEST_DC=$test_dc"
        [ ! -f "$dir/env" ] || grep -E '^[A-Za-z_][A-Za-z0-9_]*=' "$dir/env" | while IFS= read -r l; do
            case " $own " in *" ${l%%=*} "*) ;; *) printf '%s\n' "$l" ;; esac
        done; } > "$dir/env.tmp")
    mv "$dir/env.tmp" "$dir/env"
    if [ ! -e "$dir/key" ]; then
        rm -f "$dir/key.tmp"; (umask 077; openssl rand -hex 32 > "$dir/key.tmp")
        "$ENGINE" run --rm --user 0 --entrypoint sh -v "$dir:/k:Z" "$IMAGE" \
            -c 'chown 65534:65534 /k/key.tmp && chmod 0400 /k/key.tmp && mv /k/key.tmp /k/key'
    fi
    echo "make env: Telegram: telegram.$DOMAIN$([ "$test_dc" != 1 ] || echo " on Telegram's test servers"), calls on udp $call_ports at $call_ip, media links on https://$DOMAIN:$https_port/tg/$([ -n "$api_id" ] && [ -n "$api_hash" ] ||
        echo "; no Telegram API credentials yet: make env ... TACKYGRAM=1 TG_API_ID= TG_API_HASH=")" >&2
fi

# deltagram: its env, and its two keys made by the gateway's own postimeesd
# as root in a container of its image (the state directory is the host
# user's), handed to the container's user, 0400 (the engine refuses a key
# others can read); dkim-keygen's stdout is the DNS record, kept for make dns
if [ -n "$DELTAGRAM" ]; then
    dir=$state/deltagram
    mkdir -p "$dir"
    chmod 0700 "$dir"
    (umask 077; printf '%s\n' '# make env: the Delta Chat gateway (rewritten by every make env DELTAGRAM=1)' \
        "DELTAGRAM_DOMAIN=delta.$DOMAIN" "MAIL_DOMAIN=$DOMAIN" "COMPONENT_SECRET=$delta_secret" \
        "LEGACY_MX=$legacy_mx" "SMARTHOST=$smarthost" > "$dir/env.tmp")
    mv "$dir/env.tmp" "$dir/env"
    postimeesd() {   # postimeesd ARGS...: the gateway's engine, as root, the state directory at /k
        "$ENGINE" run --rm --user 0 --entrypoint postimeesd -v "$dir:/k:Z" "$DELTAGRAM_IMAGE" "$@"
    }
    if [ ! -e "$dir/key" ]; then
        postimeesd keygen -o /k/key -owner 65534:65534 ||
            die "the master key: postimeesd keygen in $DELTAGRAM_IMAGE failed"
    fi
    if [ ! -e "$dir/dkim.pem" ]; then
        rm -f "$dir/dkim.pem.tmp"
        postimeesd dkim-keygen -o /k/dkim.pem.tmp > "$dir/dkim.txt.tmp" ||
            { rm -f "$dir/dkim.txt.tmp"; die "the DKIM key: postimeesd dkim-keygen in $DELTAGRAM_IMAGE failed"; }
        "$ENGINE" run --rm --user 0 --entrypoint sh -v "$dir:/k:Z" "$DELTAGRAM_IMAGE" \
            -c 'chown 65534:65534 /k/dkim.pem.tmp && chmod 0400 /k/dkim.pem.tmp && mv /k/dkim.pem.tmp /k/dkim.pem'
        mv "$dir/dkim.txt.tmp" "$dir/dkim.txt"
    fi
    echo "make env: Delta Chat: delta.$DOMAIN, mail for @$DOMAIN on port 25${legacy_mx:+, the rest to $legacy_mx}${smarthost:+, out through ${smarthost%% *}}" >&2
fi

# the people directory: its env
if [ -n "$DIRECTORY" ]; then
    dir=$state/directory
    mkdir -p "$dir"
    chmod 0700 "$dir"
    (umask 077; printf '%s\n' '# make env: the people directory (rewritten by every make env DIRECTORY=1)' \
        "DIRECTORY_DOMAIN=people.$DOMAIN" "COMPONENT_SECRET=$people_secret" "DIRECTORY_PORT=5352" \
        "DIRECTORY_COUNTRY_CODE=$country" "DIRECTORY_LOCAL_ONLY=$local_only" \
        "DIRECTORY_SELF_PHONE=$self_phone" "DIRECTORY_SELF_CODE=$self_code" > "$dir/env.tmp")
    mv "$dir/env.tmp" "$dir/env"
    echo "make env: people directory: people.$DOMAIN, country code ${country:-none}," \
        "local only $local_only, self phone $self_phone, self code $self_code" >&2
fi

# the group rooms (MUX): its env; other servers reach mux.<domain> over
# federation, so make dns lists it and the certificate names it
if [ -n "$MUX" ]; then
    dir=$state/mux
    MUX_WEB=$(keep mux/env MUX_WEB "https://web.$DOMAIN/")
    mkdir -p "$dir"
    chmod 0700 "$dir"
    (umask 077; printf '%s\n' '# make env: the group rooms, MUX (rewritten by every make env MUX=1)' \
        "MUX_DOMAIN=mux.$DOMAIN" "MUX_SERVER=$DOMAIN" "MUX_PORT=5348" "COMPONENT_SECRET=$mux_secret" \
        "MUX_WEB=${MUX_WEB-https://web.$DOMAIN/}" > "$dir/env.tmp")
    mv "$dir/env.tmp" "$dir/env"
    echo "make env: group rooms (MUX): mux.$DOMAIN, open to other servers; make dns lists it, the certificate names it; voice on UDP 50000-50200, TCP 7881, TURN UDP 3479 and TLS 5349, announced at $IP; sfu.$DOMAIN wants your TLS proxy to 127.0.0.1:7880" >&2
fi

