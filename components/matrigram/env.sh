# The Matrix gateway's part of make env (MATRIGRAM=1), read by env.sh.
#
#   state/<domain>/matrigram/   0700
#     config.json   0400 owned by the container's user, rewritten: the
#                   gateway's one file of configuration (its only
#                   argument). The domain, the component's secret, where
#                   the server's component listener is, and the
#                   certificate of its own listener; every other key has
#                   the program's default. The secret is in this file
#                   because the program reads it nowhere else.
#
# What lasts is in the volume `matrigram`: its store and its signing key.
# The key is the server's identity to the Matrix federation: lose it and
# the domain is a new server to every other one (README.md, "Matrix").

matrigram_write() {
    dir=$state/matrigram
    mkdir -p "$dir"
    chmod 0700 "$dir"
    rm -f "$dir/config.json.tmp"
    (umask 077; printf '%s\n' '{' \
        "  \"domain\": \"$DOMAIN\"," \
        "  \"secret\": \"$secret_matrix\"," \
        "  \"xmpp\": [\"127.0.0.1:$(sget component_port || cget matrigram component_port)\"]," \
        '  "matrix": {"certificate": "/run/tls/cert.pem", "certificate_key": "/run/tls/key.pem"}' \
        '}' > "$dir/config.json.tmp")
    # handed to the container's user through a container of the server's
    # image: the file holds the secret and nobody else reads it
    "$ENGINE" run --rm --user 0 --entrypoint sh -v "$dir:/k:Z" "$IMAGE" \
        -c 'chown 65534:65534 /k/config.json.tmp && chmod 0400 /k/config.json.tmp && mv -f /k/config.json.tmp /k/config.json'
    echo "make env: Matrix: @user:$DOMAIN to Matrix servers by matrigram, on tcp 8448; its signing key is in the volume matrigram: back it up, a lost key is a new identity" >&2
}
