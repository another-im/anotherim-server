# The group rooms' part of make env (MUX=1), read by env.sh.
#
#   state/<domain>/mux/   0700
#     env   0600, rewritten: mux.<domain> (conference.<domain> with
#           ROOMS=mux), the server's domain, the port of
#           its component listener (the server's component_port, else its
#           own, 5348), its own secret, and MUX_WEB (mux -web: the web app
#           whose guest page takes the rooms' guests, default
#           https://web.<domain>/, empty for none)
#
# Other servers reach mux.<domain> over federation, so make dns lists it
# and the certificate names it (name= in its description).

mux_compose() {     # compose.env's line
    echo "MUX_PUBLIC_IP=$IP"
}

mux_write() {
    dir=$state/mux
    MUX_WEB=$(keep mux/env MUX_WEB "https://web.$DOMAIN/")
    mkdir -p "$dir"
    chmod 0700 "$dir"
    (umask 077; printf '%s\n' '# make env: the group rooms, MUX (rewritten by every make env MUX=1)' \
        "MUX_DOMAIN=$(rooms_label mux).$DOMAIN" "MUX_SERVER=$DOMAIN" "MUX_PORT=$(sget component_port || cget mux component_port)" \
        "COMPONENT_SECRET=$secret_mux" \
        "MUX_WEB=${MUX_WEB-https://web.$DOMAIN/}" > "$dir/env.tmp")
    mv "$dir/env.tmp" "$dir/env"
    echo "make env: group rooms (MUX): $(rooms_label mux).$DOMAIN, open to other servers; make dns lists it, the certificate names it; voice on UDP 50000-50200, TCP 7881, TURN UDP 3479 and TLS 5349, announced at $IP; sfu.$DOMAIN wants your TLS proxy to 127.0.0.1:7880" >&2
}
