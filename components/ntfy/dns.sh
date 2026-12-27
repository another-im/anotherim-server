# make check for the UnifiedPush server (WITH_NTFY=yes): what answers at
# https://ntfy.<domain>/, and that a stranger can read nothing there.
ntfy_check_dns() {
    echo "--- the UnifiedPush server"
    _n=ntfy.$DOMAIN _to="your TLS proxy to 127.0.0.1:$(saved compose.env NTFY_PORT || echo 5451) (docs/ntfy.md)"
    if ! fetch "$_n" /v1/health | grep -q '"healthy": *true'; then
        say WRONG "https://$_n/" "no ntfy answers there, so no push reaches a phone through it; needed: $_to"
        return
    fi
    say ok "https://$_n/" "ntfy answers"
    # a topic this deployment's ntfy lets no stranger read
    if [ "$(saved compose.env ENABLE_NTFY_ACCOUNTS || :)" = 0 ]; then _t=anotherim-check _w="closed to everything but UnifiedPush"
    else _t=upanotherimcheck _w="a stranger can read nothing"; fi
    if fetch "$_n" "/$_t/json?poll=1" | grep -q '^HTTP/[0-9.]* 403'; then say ok "https://$_n/ (access)" "$_w"
    else say WRONG "https://$_n/ (access)" "a stranger can read there, or it is not this deployment's ntfy; needed: $_to"; fi
}
