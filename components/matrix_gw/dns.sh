# The Matrix gateway's part of make check, read by check.sh. The gateway is
# <domain>:8448, the Matrix default, so it needs no record of its own; but
# a homeserver first looks for a delegation (https://<domain>/.well-known/matrix/server,
# then the SRV records _matrix-fed._tcp and the older _matrix._tcp), and
# one that leads elsewhere takes the federation away from here.
matrix_gw_check_dns() {
    echo "--- Matrix"
    here_too() {    # here_too HOST: one of its addresses is the deployment's
        for _a in $(q A "${1%.}" 2>/dev/null || :) $(q AAAA "${1%.}" 2>/dev/null || :); do
            [ "$_a" != "$IP" ] && [ "$_a" != "$(echo "$IP6" | low)" ] || return 0
        done
        return 1
    }
    wk=$(fetch "$DOMAIN" /.well-known/matrix/server | sed -n 's/.*"m\.server"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)
    if [ -z "$wk" ]; then say ok "https://$DOMAIN/.well-known/matrix/server" "no delegation there: homeservers go on to SRV, then $DOMAIN:8448"
    elif here_too "${wk%:*}"; then say ok "https://$DOMAIN/.well-known/matrix/server" "$wk, which is this host (its port must reach the gateway's 8448)"
    else say WRONG "https://$DOMAIN/.well-known/matrix/server" "is: $wk, which is not $IP; needed: none, or a name of this host"; fi
    for s in _matrix-fed._tcp _matrix._tcp; do
        if ! got=$(ask SRV "$s.$DOMAIN"); then say -- "SRV $s.$DOMAIN" "no answer from DNS"; continue; fi
        if [ -z "$got" ]; then say ok "SRV $s.$DOMAIN" "none: homeservers use $DOMAIN:8448"; continue; fi
        set -- $got
        if here_too "${4:-}"; then say ok "SRV $s.$DOMAIN" "$(echo $got), which is this host (its port must reach the gateway's 8448)"
        else say WRONG "SRV $s.$DOMAIN" "is: $(echo $got), which is not $IP; needed: none, or a name of this host"; fi
    done
    echo "       to see it as other homeservers do, open: https://federationtester.matrix.org/#$DOMAIN"
    echo "       (make check does not call it: it asks DNS and this deployment alone)"
}
