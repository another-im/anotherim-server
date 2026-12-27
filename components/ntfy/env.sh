# The UnifiedPush server's part of make env (WITH_NTFY=yes), read by scripts/env.sh. Its
# settings are compose.env's:
#
#   NTFY_PORT       its port on the host's loopback, for the TLS proxy (5451)
#   ENABLE_NTFY_ACCOUNTS   1: only people with an account of this ntfy receive
#                   (docs/ntfy.md); 0: whoever knows a topic's name does,
#                   so that strangers can use it as well
#
# What everybody may do is one line of ntfy's access list, NTFY_ACCESS;
# compose/ntfy.yaml has the rest, the same for every deployment.
ntfy_check() {
    ntfy_port=$(pick compose.env NTFY_PORT 5451)
    case $ntfy_port in 0*|*[!0-9]*) die "NTFY_PORT is a port, not '$ntfy_port'" ;; esac
    [ "$ntfy_port" -le 65535 ] || die "NTFY_PORT is a port, not '$ntfy_port'"
    [ "$ntfy_port" != "$upload_port" ] || die "NTFY_PORT=$ntfy_port is the uploads' port (UPLOAD_PORT)"
    ! is_on web || [ "$ntfy_port" != "$web_port" ] || die "NTFY_PORT=$ntfy_port is the web client's port (WEB_PORT)"
    ntfy_accounts=$(pick compose.env ENABLE_NTFY_ACCOUNTS 1)
    case $ntfy_accounts in 0|1) ;; *) die "ENABLE_NTFY_ACCOUNTS is yes or no, not '$ntfy_accounts'" ;; esac
}

ntfy_compose() {    # compose.env's lines
    echo "NTFY_PORT=$ntfy_port"
    echo "ENABLE_NTFY_ACCOUNTS=$ntfy_accounts"
    # everybody may write to up*, or a push service could not push; who may read
    echo "NTFY_ACCESS=*:up*:$([ "$ntfy_accounts" = 1 ] && echo write-only || echo read-write)"
}

ntfy_write() {
    if elsewhere ntfy; then
        echo "make env: UnifiedPush: ntfy runs on another host of the cluster (ENABLE_CLUSTER_PARTS=yes there)" >&2
        return
    fi
    echo "make env: UnifiedPush: https://ntfy.$DOMAIN/, by your TLS proxy to 127.0.0.1:$ntfy_port$([ "$ntfy_accounts" = 0 ] || echo "; each person needs an account of it") (docs/ntfy.md)" >&2
    is_on apushd || echo "make env: UnifiedPush: our app gets no push through it with $([ "$push" = none ] && echo WITH_PUSH=no || echo "PUSH_SERVICE=$push"): that needs PUSH_SERVICE=apushd" >&2
}
