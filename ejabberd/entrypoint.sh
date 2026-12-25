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
# MATRIX_GW=1 in the environment (make env MATRIX_GW=1) turns the Matrix
# gateway on: ejabberd runs on conf/matrix-gw.yml, which is ejabberd.yml
# with the gateway's listener, ACL and module added. Off (0 or unset) it
# runs on ejabberd.yml, with no mod_matrix_gw and nothing on 8448.
#
# ROOMS=mux in the environment (make env ROOMS=mux): the group rooms'
# component is the rooms' service, conference.<domain>, and ejabberd runs
# without its own mod_muc and mod_muc_admin (below, "The configuration").
#
# A foreground run waits for PostgreSQL to take connections first, and
# with NODE and SEED (a cluster) joins the seed's cluster once started.
case "${MATRIX_GW:-}" in
    1) export EJABBERD_CONFIG_PATH=/opt/ejabberd/conf/matrix-gw.yml ;;
    ''|0) ;;
    *) echo "ejabberd-entrypoint: MATRIX_GW is 0 or 1, not '$MATRIX_GW'" >&2; exit 1 ;;
esac
# One domain unless make env wrote more (MORE_DOMAINS): ejabberd.yml's hosts
# is the macro XMPP_DOMAINS, a list, made here of the one domain.
: "${EJABBERD_MACRO_XMPP_DOMAINS:=[${EJABBERD_MACRO_XMPP_DOMAIN:-}]}"
export EJABBERD_MACRO_XMPP_DOMAINS
# APUSHD=0 (make env APUSHD=0): no push server of ours beside it, mod_apush
# is off (ejabberd.yml) and push the stock mod_push's.
case "${APUSHD:-1}" in
    1) export EJABBERD_MACRO_APUSHD_ON=true ;;
    0) export EJABBERD_MACRO_APUSHD_ON=false ;;
    *) echo "ejabberd-entrypoint: APUSHD is 0 or 1, not '$APUSHD'" >&2; exit 1 ;;
esac
# The configuration ejabberd runs on. As the image has it, ejabberd.yml (or
# matrix-gw.yml), unless something asks for more; then a file made here at
# each start that includes:
#   - with ROOMS=mux or more domains, a copy of ejabberd.yml without the
#     lines marked for it: mod_muc and mod_muc_admin (ROOMS=mux), and
#     mod_http_upload (more domains);
#   - with more domains, mod_http_upload for each domain by itself
#     (append_host_config): the first domain's as ejabberd.yml has it, its
#     address and its files' place unchanged; a further domain's on the same
#     address with the domain's name after it (UPLOAD_URL/<domain>/) and its
#     files in a directory of that name under the first's. ejabberd names an
#     upload service by its address and path, so each is one of its own on
#     the one HTTP name, and an account's files go with the account;
#   - state/<domain>/quota-exempt.yml when make env mounted it, its acl alone
#     (the accounts the quota is not for; without it, everybody).
conf=/opt/ejabberd/conf/ejabberd.yml
main=${EJABBERD_CONFIG_PATH:-$conf} first= cut=
case "${ROOMS:-}" in
    ''|muc) ;;
    mux) cut="$cut -e /^\ \ ##\ ROOMS=muc:\ begin/,/^\ \ ##\ ROOMS=muc:\ end/d" ;;
    *) echo "ejabberd-entrypoint: ROOMS is muc or mux, not '$ROOMS'" >&2; exit 1 ;;
esac
case $EJABBERD_MACRO_XMPP_DOMAINS in
    *,*) cut="$cut -e /^\ \ ##\ UPLOAD:\ begin/,/^\ \ ##\ UPLOAD:\ end/d"
        first=/tmp/ejabberd-hosts.yml
        url=${EJABBERD_MACRO_UPLOAD_URL%/}
        { echo 'append_host_config:'
          for d in $(printf '%s' "$EJABBERD_MACRO_XMPP_DOMAINS" | tr -d '[]" ' | tr ',' ' '); do
              printf '%s\n' "  \"$d\":" '    modules:'
              if [ "$d" = "$EJABBERD_MACRO_XMPP_DOMAIN" ]; then
                  sed -n '/^  ## UPLOAD: begin/,/^  ## UPLOAD: end/p' "$conf" | sed 's/^/    /'
              else
                  sed -n '/^  ## UPLOAD: begin/,/^  ## UPLOAD: end/p' "$conf" | grep -v '^  ##' |
                      sed "s|^    put_url: .*|    put_url: \"$url/$d\"|; s|^    docroot: \(.*\)|    docroot: \1/$d|; s/^/    /"
              fi
          done; } > "$first"
        [ "$(grep -c '^      mod_http_upload:' "$first")" -ge 2 ] && [ -n "$url" ] ||
            { echo "ejabberd-entrypoint: more domains: ejabberd.yml has no lines marked UPLOAD to give to each domain, or there is no UPLOAD_URL" >&2; exit 1; } ;;
esac
if [ -n "$cut" ]; then
    [ "${MATRIX_GW:-}" != 1 ] || { echo "ejabberd-entrypoint: MATRIX_GW=1 is not run together with ROOMS=mux or more domains" >&2; exit 1; }
    main=/tmp/ejabberd-main.yml
    eval "sed $cut \"\$conf\"" > "$main"
    case ${ROOMS:-} in mux) ! grep -q '^  mod_muc' "$main" ||
        { echo "ejabberd-entrypoint: ROOMS=mux: ejabberd.yml has no lines marked ROOMS=muc to leave out" >&2; exit 1; } ;; esac
fi
exempt=; [ ! -s /opt/ejabberd/conf/quota-exempt.yml ] || exempt=/opt/ejabberd/conf/quota-exempt.yml
if [ "$main" != "$conf" ] || [ -n "$first$exempt" ]; then
    { echo 'include_config_file:'
      echo "  \"$main\": {}"
      [ -z "$first" ] || echo "  \"$first\": {}"
      [ -z "$exempt" ] || printf '%s\n' "  \"$exempt\":" '    allow_only: [acl]'
    } > /tmp/ejabberd-top.yml
    # matrix-gw.yml alone needs no file made here
    [ "$main" = /opt/ejabberd/conf/matrix-gw.yml ] && [ -z "$first$exempt" ] || export EJABBERD_CONFIG_PATH=/tmp/ejabberd-top.yml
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
