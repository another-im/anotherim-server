# The Matrix gateway's part of make env, read by env.sh.

# The Matrix federation's ed25519 key: a 32-byte seed in base64, never
# changed once made (the federation caches it by its name, anotherim); made
# with the gateway off too, so turning it on later keeps one key.
matrix_gw_secrets() {
    grep -q '^EJABBERD_MACRO_MATRIX_KEY=.' "$state/secrets.env" ||
        echo "EJABBERD_MACRO_MATRIX_KEY=$(head -c 32 /dev/urandom | base64)" >> "$state/secrets.env"
}
