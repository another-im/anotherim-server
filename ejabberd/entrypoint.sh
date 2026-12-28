#!/bin/sh
# The image's entry point, under tini: ejabberdctl with the container's
# arguments (foreground by default). ejabberdctl foreground runs the VM as a
# child of its own shell, which dies of the SIGTERM a container stop sends;
# tini then exits and the VM is killed with the container: no module
# stopped, the sessions never closed, mnesia's log not flushed (the last
# seconds of writes lost) and every dets table repaired at the next start.
# Here a SIGTERM (or SIGINT) of a foreground run is `ejabberdctl stop`, the
# VM's own orderly shutdown, waited for.
#
# ROOMS=mux in the environment (make env ROOMS=mux): the group rooms'
# component is the rooms' service, conference.<domain>, and ejabberd runs
# without its own mod_muc and mod_muc_admin (below, "The configuration").
#
# A foreground run waits for PostgreSQL to take connections first, and
# with NODE and SEED (a cluster) joins the seed's cluster once started.
# One domain unless make env wrote more (DOMAINS): ejabberd.yml's hosts
# is the macro XMPP_DOMAINS, a list, made here of the one domain.
: "${EJABBERD_MACRO_XMPP_DOMAINS:=[${EJABBERD_MACRO_XMPP_DOMAIN:-}]}"
export EJABBERD_MACRO_XMPP_DOMAINS
# APUSHD=0 (make env PUSH_SERVICE=fpush or PUSH_ENABLED=no): no push server of ours beside
# it, mod_apush is off (ejabberd.yml) and push the stock mod_push's.
case "${APUSHD:-1}" in
    1) export EJABBERD_MACRO_APUSHD_ON=true ;;
    0) export EJABBERD_MACRO_APUSHD_ON=false ;;
    *) echo "ejabberd-entrypoint: APUSHD is yes or no, not '$APUSHD'" >&2; exit 1 ;;
esac
# Who may register (make env: REGISTRATION and what belongs to it, CAPTCHA_*,
# INVITES_ENABLED), as ejabberd.yml's macros. Without a word of it, a state
# from before them, it is as it was: by invitation and behind the CAPTCHA.
# An address of the container's own networks is never one of the operator's
# (own-networks.sh says why).
yaml_list() { l=; for w in "$@"; do l="$l${l:+, }\"$w\""; done; echo "[$l]"; }
ways=${REGISTRATION_VIA:-invite captcha} access=register asks=true invites=accounts hop=false
case ${CAPTCHA_ENABLED:-1} in
    1) EJABBERD_MACRO_POW_DIFFICULTY=${CAPTCHA_DIFFICULTY:-${EJABBERD_MACRO_POW_DIFFICULTY:-6}} ;;
    image) EJABBERD_MACRO_POW_DIFFICULTY=false ;;    # (and below the line captcha_cmd of ejabberd.yml)
    0) EJABBERD_MACRO_POW_DIFFICULTY=false asks=false ;;
    *) echo "ejabberd-entrypoint: CAPTCHA_ENABLED is 1, 0 or image, not '$CAPTCHA_ENABLED'" >&2; exit 1 ;;
esac
[ "${INVITES_ENABLED:-1}" = 1 ] || invites=admins
EJABBERD_MACRO_REGISTRATION_TIMEOUT=${REGISTRATION_INTERVAL:-${EJABBERD_MACRO_REGISTRATION_TIMEOUT:-600}}
case ${REGISTRATION:-restricted} in
    restricted) ;;
    open) ways=open asks=false EJABBERD_MACRO_REGISTRATION_TIMEOUT=infinity ;;
    closed) ways= access=none ;;
    *) echo "ejabberd-entrypoint: REGISTRATION is closed, restricted or open, not '$REGISTRATION'" >&2; exit 1 ;;
esac
case " $ways " in *' invite '*|' open ') ;; *) invites=none ;; esac
case " $ways " in *' captcha '*) hop=true ;; esac
own=$(own-networks.sh) && [ -n "$own" ] || own="0.0.0.0/0 ::/0"
# shellcheck disable=SC2086
EJABBERD_MACRO_REGISTRATION_WAYS="[$(echo $ways | sed 's/ /, /g')]" EJABBERD_MACRO_REGISTRATION_LAN=$(yaml_list ${REGISTRATION_LAN:-}) \
EJABBERD_MACRO_REGISTRATION_NOT_LAN=$(yaml_list ${REGISTRATION_NOT_LAN:-} $own) \
EJABBERD_MACRO_REGISTRATION_ACCESS=$access EJABBERD_MACRO_REGISTRATION_CAPTCHA=$asks EJABBERD_MACRO_INVITES_ACCESS=$invites EJABBERD_MACRO_INVITES_CAPTCHA=$hop
# the guests' proof of work (GUESTS_DIFFICULTY) goes by a number of its own: CAPTCHA_ENABLED=no is not for them
EJABBERD_MACRO_ANONYMOUS_POW=${GUESTS_DIFFICULTY:-${EJABBERD_MACRO_ANONYMOUS_POW:-auto}}
[ "$EJABBERD_MACRO_ANONYMOUS_POW" != auto ] || [ -z "${CAPTCHA_DIFFICULTY:-}" ] || EJABBERD_MACRO_ANONYMOUS_POW=$CAPTCHA_DIFFICULTY
for m in ANONYMOUS_POW POW_DIFFICULTY REGISTRATION_TIMEOUT REGISTRATION_WAYS REGISTRATION_LAN REGISTRATION_NOT_LAN REGISTRATION_ACCESS REGISTRATION_CAPTCHA \
    INVITES_ACCESS INVITES_CAPTCHA; do export "EJABBERD_MACRO_$m"; done
# SSO=1 (make env AUTHENTICATION=keycloak or oidc): one sign-on's connector is
# let at XEP-0133's commands, and nobody registers, invites or changes a
# password in a client: mod_register, mod_registration and mod_invites are left out.
[ "${SSO:-0}" != 1 ] || export EJABBERD_MACRO_SSO_SERVER="sso.${EJABBERD_MACRO_XMPP_DOMAIN:?}"
# The configuration ejabberd runs on. As the image has it, ejabberd.yml,
# unless something asks for more; then a file made here at
# each start that includes:
#   - with ROOMS=mux, SSO=1 or more domains, a copy of ejabberd.yml without the
#     lines marked for it: mod_muc and mod_muc_admin (ROOMS=mux), mod_register,
#     mod_registration and mod_invites (SSO=1), and mod_http_upload (more
#     domains); with GUESTS_ENABLED=yes its lines of mod_guests are in force there;
#     and with the uploads at /upload as well when UPLOAD_URL says so;
#   - with more domains, mod_http_upload for each domain by itself
#     (append_host_config): the first domain's as ejabberd.yml has it, its
#     address and its files' place unchanged; a further domain's on the same
#     address with the domain's name after it (UPLOAD_URL/<domain>/; with
#     @HOST@ in UPLOAD_URL that very address) and its
#     files in a directory of that name under the first's. ejabberd names an
#     upload service by its address and path, so each is one of its own on
#     the one HTTP name, and an account's files go with the account;
#   - with ROOMS_AT or ROOMS_ALSO, mod_muc for each domain by itself in the
#     same way, with its addresses: rooms of another server that kept theirs;
conf=/opt/ejabberd/conf/ejabberd.yml
main=${EJABBERD_CONFIG_PATH:-$conf} first= cut=
case "${ROOMS:-}" in
    ''|muc) ;;
    mux) cut="$cut -e /^\ \ ##\ ROOMS=muc:\ begin/,/^\ \ ##\ ROOMS=muc:\ end/d" ;;
    *) echo "ejabberd-entrypoint: ROOMS is muc or mux, not '$ROOMS'" >&2; exit 1 ;;
esac
# UPLOAD_URL=https://@HOST@:5443/upload/, a stock ejabberd's own, so that the
# links of one that was moved here open: the uploads are at /upload too
case ${UPLOAD_PATH:-} in
    ''|files) ;;
    upload) cut="$cut -e '/^      \\/files: /{p;s/files/upload/;}'" ;;
    *) echo "ejabberd-entrypoint: UPLOAD_URL: the uploads can be at /files/ or /upload/, not at /$UPLOAD_PATH/" >&2; exit 1 ;;
esac
# (a state from before GUESTS_ENABLED: guests came with ROOMS=mux)
[ "${CAPTCHA_ENABLED:-1}" != image ] || cut="$cut -e s/^#captcha_cmd:\ /captcha_cmd:\ /"
case ${GUESTS_ENABLED:-${ROOMS:-}} in 1|mux) cut="$cut -e s/^\ \ #guests:\ /\ \ /" ;; esac
[ "${SSO:-0}" != 1 ] || cut="$cut -e /^\ \ ##\ REGISTRATION:\ begin/,/^\ \ ##\ REGISTRATION:\ end/d"
domains=$(printf '%s' "$EJABBERD_MACRO_XMPP_DOMAINS" | tr -d '[]" ' | tr ',' ' ')
case $EJABBERD_MACRO_XMPP_DOMAINS in
    *,*) cut="$cut -e /^\ \ ##\ UPLOAD:\ begin/,/^\ \ ##\ UPLOAD:\ end/d"
        first=/tmp/ejabberd-hosts.yml
        url=${EJABBERD_MACRO_UPLOAD_URL%/}
        { echo 'append_host_config:'
          for d in $domains; do
              printf '%s\n' "  \"$d\":" '    modules:'
              # (an UPLOAD_URL with @HOST@ in it is each domain's own as it is)
              case $url in *@HOST@*) at=$url ;; *) at=$url/$d ;; esac
              if [ "$d" = "$EJABBERD_MACRO_XMPP_DOMAIN" ]; then
                  sed -n '/^  ## UPLOAD: begin/,/^  ## UPLOAD: end/p' "$conf" | sed 's/^/    /'
              else
                  sed -n '/^  ## UPLOAD: begin/,/^  ## UPLOAD: end/p' "$conf" | grep -v '^  ##' |
                      sed "s|^    put_url: .*|    put_url: \"$at\"|; s|^    docroot: \(.*\)|    docroot: \1/$d|; s/^/    /"
              fi
          done; } > "$first"
        [ "$(grep -c '^      mod_http_upload:' "$first")" -ge 2 ] && [ -n "$url" ] ||
            { echo "ejabberd-entrypoint: more domains: ejabberd.yml has no lines marked UPLOAD to give to each domain, or there is no UPLOAD_URL" >&2; exit 1; } ;;
esac
# the lines of mod_muc for each domain, with its addresses: ADDRESS=DOMAIN each
if [ -n "${ROOMS_AT:-}${ROOMS_ALSO:-}" ] && [ "${ROOMS:-muc}" = muc ]; then
    cut="$cut -e /^\ \ ##\ ROOMS=muc:\ begin/,/^\ \ ##\ ROOMS=muc:\ end/{/^\ \ mod_muc_admin/!d}"
    of() { for a in $2; do [ "${a#*=}" != "$1" ] || echo "${a%%=*}"; done; }
    [ -n "$first" ] || { first=/tmp/ejabberd-hosts.yml; echo 'append_host_config:' > "$first"
        for d in $domains; do printf '%s\n' "  \"$d\":" '    modules:'; done >> "$first"; }
    for d in $domains; do
        at=$(of "$d" "${ROOMS_AT:-}") also=$(of "$d" "${ROOMS_ALSO:-}")
        { sed -n '/^  ## ROOMS=muc: begin/,/^  ## ROOMS=muc: end/p' "$conf" | grep -v '^  ##\|^  mod_muc_admin' |
              sed "s|^    hosts: .*|    hosts: [\"$(echo ${at:-conference.$d} $also | sed 's/ /", "/g')\"]|"
          # (new rooms are made at the main address alone)
          [ -z "$also" ] || { echo '    append_module_config:'; for a in $also; do printf '%s\n' "      \"$a\":" '        access_create: none'; done; }
        } | sed 's/^/    /' > /tmp/ejabberd-rooms.yml
        grep -q '^      mod_muc:' /tmp/ejabberd-rooms.yml && grep -q "^        hosts: .*\"${at:-conference.$d}\"" /tmp/ejabberd-rooms.yml ||
            { echo "ejabberd-entrypoint: ROOMS_AT, ROOMS_ALSO: ejabberd.yml has no lines marked ROOMS=muc to give to each domain" >&2; exit 1; }
        sed "/^  \"$d\":\$/{n;r /tmp/ejabberd-rooms.yml
}" "$first" > "$first.new" && mv "$first.new" "$first"
    done
fi
if [ -n "$cut" ]; then
    main=/tmp/ejabberd-main.yml
    eval "sed $cut \"\$conf\"" > "$main"
    [ "${UPLOAD_PATH:-}" != upload ] || grep -q '^      /upload: ' "$main" ||
        { echo "ejabberd-entrypoint: UPLOAD_URL ends in /upload/, and ejabberd.yml has no line /files: to put beside" >&2; exit 1; }
    case ${ROOMS:-} in mux) ! grep -q '^  mod_muc' "$main" ||
        { echo "ejabberd-entrypoint: ROOMS=mux: ejabberd.yml has no lines marked ROOMS=muc to leave out" >&2; exit 1; } ;; esac
    [ "${SSO:-0}" != 1 ] || ! grep -qE '^  mod_(register|registration|invites):' "$main" ||
        { echo "ejabberd-entrypoint: SSO=1: ejabberd.yml has no lines marked REGISTRATION to leave out" >&2; exit 1; }
fi
if [ "$main" != "$conf" ] || [ -n "$first" ]; then
    { echo 'include_config_file:'
      echo "  \"$main\": {}"
      [ -z "$first" ] || echo "  \"$first\": {}"
    } > /tmp/ejabberd-top.yml
    export EJABBERD_CONFIG_PATH=/tmp/ejabberd-top.yml
fi
# A cluster's nodes share ERLANG_COOKIE (make env: secrets.env); without
# it the release makes one of its own at the first start.
if [ -n "${ERLANG_COOKIE:-}" ]; then
    (umask 077; printf '%s' "$ERLANG_COOKIE" > /opt/ejabberd/.erlang.cookie.tmp) &&
        mv /opt/ejabberd/.erlang.cookie.tmp /opt/ejabberd/.erlang.cookie
    # and one shared key (the ids of ejabberd's own iqs, whose answers may
    # reach another node): since 26.12 each node makes a random one and takes
    # the cluster's only when it joins, which a node upgraded in its cluster
    # does not do again. A digest of the cookie, which env.sh makes random.
    (umask 077; printf 'ejabberd shared key %s' "$ERLANG_COOKIE" | sha256sum | cut -c1-64 | tr -d '\n' \
        > /opt/ejabberd/database/ejabberd.shared_key.txt)
fi
case "${1:-}" in
    foreground|foreground-quiet) ;;
    *) exec ejabberdctl "$@" ;;
esac
# PostgreSQL first (ejabberd.yml's SQL_HOST and SQL_PORT): ejabberd makes
# its tables at start and would start without them. Waited for as long as
# it takes, a line every half minute.
if [ -n "${EJABBERD_MACRO_SQL_HOST:-}" ]; then
    n=0
    until timeout 2 bash -c ': > "/dev/tcp/$0/$1"' "$EJABBERD_MACRO_SQL_HOST" "${EJABBERD_MACRO_SQL_PORT:-5432}" 2>/dev/null; do
        [ $((n % 30)) != 0 ] ||
            echo "ejabberd-entrypoint: waiting for PostgreSQL at $EJABBERD_MACRO_SQL_HOST:${EJABBERD_MACRO_SQL_PORT:-5432}" >&2
        n=$((n + 1))
        sleep 1
    done
fi
# in a cluster no message is lost with the node it was on its way to
[ -z "${NODE:-}" ] || export EJABBERD_MACRO_SM_CONFIRM_DELIVERY=${EJABBERD_MACRO_SM_CONFIRM_DELIVERY:-true}
# and nodes that had lost each other join again by themselves
[ -z "${NODE:-}" ] || export EJABBERD_MACRO_CLUSTER_REUNITE=${EJABBERD_MACRO_CLUSTER_REUNITE:-true}
ejabberdctl "$@" &
pid=$!
# SEED (a cluster's other nodes): once started, a node that the seed's
# cluster does not list yet joins it (ejabberdctl join_cluster: its mnesia
# copied from there), retried while the seed is away. A node that is
# clustered already, after a restart, finds it listed and does nothing; the
# seed itself never joins. list_cluster quotes a node whose name needs it
# ('ejabberd@10.0.0.1': NODE is an address).
if [ -n "${SEED:-}" ] && [ "${SEED}" != "${NODE:-}" ]; then
    (
        until ejabberdctl started >/dev/null 2>&1; do sleep 2; done
        until ejabberdctl list_cluster 2>/dev/null | tr -d "'" | grep -qxF "ejabberd@$SEED"; do
            echo "ejabberd-entrypoint: joining ejabberd@$SEED" >&2
            ejabberdctl join_cluster "ejabberd@$SEED" >&2 || sleep 10
            until ejabberdctl started >/dev/null 2>&1; do sleep 2; done
        done
    ) &
fi
stop() { ejabberdctl stop >/dev/null 2>&1 || kill -TERM "$pid" 2>/dev/null; }
trap stop TERM INT
while :; do
    wait "$pid"
    rc=$?
    kill -0 "$pid" 2>/dev/null || exit "$rc"
done
