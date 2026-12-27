# The Matrix gateway's part of make env (WITH_MATRIGRAM=yes), read by scripts/env.sh.
#
#   state/<domain>/matrigram/   0700
#     config.json   0400 owned by the container's user, rewritten: the
#                   gateway's one file of configuration (its only
#                   argument). The domain, the component's secret, where
#                   the server's component listener is, and the
#                   certificate of its own listener; its store and that
#                   listener, which have no default; the server's upload
#                   service, whose links alone become files in Matrix; and
#                   this host's own address, which the gateway may connect
#                   to though it be a private one (a deployment at home or
#                   in a test: uploads are at the host). Every other key
#                   has the program's default. The secret is in this file,
#                   and no other user reads it.
#
# What lasts is in the volume `matrigram`: its store and its signing key.
# The key is the server's identity to the Matrix federation: lose it and
# the domain is a new server to every other one (docs/matrix.md).

matrigram_check() {
    mg_accounts=$(pick compose.env MATRIX_ACCOUNTS all)
    case $mg_accounts in all|known) ;; *) die "MATRIX_ACCOUNTS is all or known, not '$mg_accounts'" ;; esac
}

matrigram_compose() {   # compose.env's lines
    echo "MATRIX_ACCOUNTS=$mg_accounts"
    # the container has it as a label: when the file is another, `make up` makes the container anew, and it is read
    echo "MATRIGRAM_CONFIG=$(matrigram_config | openssl dgst -sha256 -r | cut -c1-16)"
}

matrigram_config() {    # config.json
    # NAME:PORT of the uploads' address; none for a plain http:// one, which the gateway does not read
    mg_upload=
    case $upload_url in https://*)
        mg_upload=${upload_url#https://}; mg_upload=${mg_upload%%/*}
        case $mg_upload in *:*) ;; *) mg_upload=$mg_upload:443 ;; esac ;;
    esac
    # in a cluster one gateway for all nodes: it goes over to the next when its node dies, and as <domain> is every node
    # there, its own host has a name (components/matrigram/dns.sh)
    mg_port=$(sget component_port || cget matrigram component_port) mg_public=
    mg_xmpp="\"$SERVER:$mg_port\""
    if [ "$mode" = cluster ]; then
        mg_xmpp=$(for n in $cluster; do printf '"%s:%s"\n' "$n" "$mg_port"; done | paste -sd,)
        mg_public="    \"public_url\": \"https://matrix.$DOMAIN:8448\","
    fi
    printf '%s\n' '{' \
        "  \"domain\": \"$DOMAIN\"," \
        "  \"secret\": \"$secret_matrix\"," \
        "  \"xmpp\": [$mg_xmpp]," \
        "  \"accounts\": \"$mg_accounts\"," \
        "  \"upload_hosts\": [${mg_upload:+\"$mg_upload\"}]," \
        '  "matrix": {' \
        '    "store": "/var/lib/matrigram/store",' \
        '    "listen": "0.0.0.0:8448",' \
        ${mg_public:+"$mg_public"} \
        '    "certificate": "/run/tls/cert.pem", "certificate_key": "/run/tls/key.pem",' \
        "    \"allow_networks\": [\"$IP/32\"]" \
        '  }' \
        '}'
}

matrigram_write() {
    dir=$state/matrigram
    mkdir -p "$dir"
    chmod 0700 "$dir"
    rm -f "$dir/config.json.tmp"
    (umask 077; matrigram_config > "$dir/config.json.tmp")
    # handed to the container's user through a container of the server's
    # image: the file holds the secret and nobody else reads it
    "$ENGINE" run --rm --user 0 --entrypoint sh -v "$dir:/k:Z" "$IMAGE" \
        -c 'chown 65534:65534 /k/config.json.tmp && chmod 0400 /k/config.json.tmp && mv -f /k/config.json.tmp /k/config.json'
    echo "make env: Matrix: @user:$DOMAIN to Matrix servers by matrigram, on tcp 8448; its signing key is in the volume matrigram: back it up, a lost key is a new identity" >&2
    if { [ "${ENGINE##*/}" = podman ] && [ "$(id -u)" != 0 ]; } || "$ENGINE" info 2>/dev/null | grep -x ' *rootless' >/dev/null; then
        echo "make env: Matrix: WARNING: a rootless engine hides from the gateway who connects to it: one stranger can then take all its connections, and other Matrix servers do not get through. Docker, or Podman as root, has them apart (docs/matrix.md)" >&2
    fi
}
