# The Matrix gateway's part of make dns, read by scripts/dns.sh. On one host it needs
# nothing: Matrix servers look for <domain>:8448 by themselves. In a cluster
# <domain> is every node and the gateway is on one, which this names; the
# people's ids stay @user:<domain>.
matrigram_zone() {
    [ -n "$NODES" ] || [ "$(saved compose.env ENABLE_CLUSTER || :)" = 1 ] || return 0
    echo "; Matrix (WITH_MATRIX=yes): the host with ENABLE_CLUSTER_PARTS=yes, where the gateway runs. Matrix servers check the certificate for $DOMAIN, people's apps, which fetch files there, for matrix.$DOMAIN"
    a matrix
    printf '%-30s IN SRV   0 5 8448 %s\n' _matrix-fed._tcp "matrix.$DOMAIN." _matrix._tcp "matrix.$DOMAIN."
}
