# UPLOAD_STORE=s3's part of make env, read by scripts/env.sh. The store, the bucket and the
# key are components/rustfs/env.sh's (state/<domain>/s3/upload.env).
#
#   compose.env    UPLOAD_STORE=s3
#   state/<domain>/s3uploads/env     rewritten: the program's settings
#   state/<domain>/s3uploads/image   the program's image, for the look below when it is off
#   state/<domain>/s3uploads/up      make up has been run with it (scripts/up.sh, the hook s3uploads_up)
#
# What the uploads' directory itself says is in .s3uploads/ there, which the
# program makes: whose files they are, and that some may be hollow. In a cluster the
# directory is every node's, so it, and nothing of one host's, decides.

# s3uploads_ask IMAGE COMMAND: the program on the uploads' directory alone, no service and no
# store. `look` prints "WHOLE BYTES HOLLOW OURS"; nothing when there is no volume yet
s3uploads_ask() {
    if [ "$(saved compose.env CLUSTER_ENABLED || echo 0)" = 1 ]; then _v=$(saved compose.env UPLOAD_DIR)
    else
        case $SERVER in ejabberd) _v=uploads ;; *) _v=$SERVER ;; esac
        _v=${COMPOSE_PROJECT_NAME:-$(saved compose.env COMPOSE_PROJECT_NAME)}_$_v && "$ENGINE" volume inspect "$_v" >/dev/null 2>&1 || return 0
    fi
    "$ENGINE" run --rm --network none --security-opt label=disable -e UPLOADS_SERVER="$SERVER" -e UPLOADS_DIR="$s3uploads_dir" -v "$_v:/uploads" "$1" "$2"
}
s3uploads_place() {     # where in the volume the server keeps them
    case $SERVER in
        ejabberd) s3uploads_dir=/uploads ;;
        openfire) s3uploads_dir=/uploads/uploads ;;
        # Prosody's own encoding of a host's name: all but letters and digits as %xx
        prosody) s3uploads_dir=/uploads/$(echo "upload.$DOMAIN" | sed 's/\./%2e/g; s/-/%2d/g')/http_file_share ;;
    esac
}

s3uploads_check() {
    s3uploads_place
    _u=$(pick settings.env UPLOAD_URL '')
    case $_u in *://*:5443/*|*://*:5443) die "UPLOAD_STORE=s3 and UPLOAD_URL=$_u: with s3 the server gives out no files itself, on 5443 neither. Your TLS proxy in front of 127.0.0.1:$upload_port is needed (docs/uploads.md)" ;; esac
    s3uploads_new=; was_on s3uploads || s3uploads_new=1
}

# the part is off: UPLOAD_STORE=local, given or as it was
s3uploads_off() {
    if [ -f "$state/s3uploads/up" ]; then       # this deployment had s3: only while no file has gone
        s3uploads_place
        _i=$(cat "$state/s3uploads/image")
        _n=$(s3uploads_ask "$_i" look 2>/dev/null) || die "UPLOAD_STORE=local: whether files have gone to the store cannot be seen (is the image $_i here?), and there is no way back once they have. Nothing was written"
        set -- $_n
        [ "${4:-0}" = 1 ] || die "UPLOAD_STORE=local: the uploads' directory has no trace of the store, though this deployment had one. Is it mounted? Nothing was written"
        [ "$3" = 0 ] || die "UPLOAD_STORE=local: the content of $3 files is in the S3 store alone, and there is no way back to the disk. UPLOAD_STORE=s3 stays. Nothing was written"
    elif [ "$(pick compose.env CLUSTER_ENABLED 0)" = 1 ] && [ -d "$(pick compose.env UPLOAD_DIR /nowhere)/.s3uploads" ]; then
        die "$s3uploads_shared. Nothing was written"
    fi
}
s3uploads_shared="the uploads' directory that the nodes share is in use with UPLOAD_STORE=s3, and this host has UPLOAD_STORE=local: people would not get their files here. Give make env UPLOAD_STORE=s3 and the store's settings on this host too (docs/cluster.md)"

# make up, before anything is started (scripts/up.sh): a last look, since files go to the store until the program is stopped
s3uploads_up() {
    if was_on s3uploads; then mkdir -p "$state/s3uploads"; : > "$state/s3uploads/up"; return; fi
    if [ -f "$state/s3uploads/up" ]; then
        s3uploads_place
        # (Podman takes an empty name for every project there is, and these are stopped)
        _p=${COMPOSE_PROJECT_NAME:-$(saved compose.env COMPOSE_PROJECT_NAME || :)}
        [ -n "$_p" ] || die "$state/compose.env has no COMPOSE_PROJECT_NAME: make env ... writes it anew. Nothing was stopped"
        _c=$("$ENGINE" ps -q --filter "label=com.docker.compose.project=$_p" --filter label=com.docker.compose.service=s3uploads) ||
            die "the engine does not say what runs. Nothing was stopped"
        [ -z "$_c" ] || "$ENGINE" stop $_c >/dev/null
        if _e=$(s3uploads_ask "$(cat "$state/s3uploads/image")" off 2>&1); then rm "$state/s3uploads/up"
        else
            [ -z "$_c" ] || "$ENGINE" start $_c >/dev/null
            die "UPLOAD_STORE=local cannot be: ${_e#s3uploads: }. make env ... UPLOAD_STORE=s3 takes it back. Nothing was changed"
        fi
    elif [ "$(saved compose.env CLUSTER_ENABLED || echo 0)" = 1 ]; then
        _r=0; "$ENGINE" run --rm --network none --security-opt label=disable --entrypoint test -v "$(saved compose.env UPLOAD_DIR):/u:ro" "$image" -d /u/.s3uploads || _r=$?
        [ $_r != 0 ] || die "$s3uploads_shared. Nothing was started"
        [ $_r = 1 ] || die "the uploads' directory $(saved compose.env UPLOAD_DIR) cannot be looked at. Nothing was started"
    fi
}

s3uploads_compose() {
    echo "UPLOAD_STORE=s3"
    echo "UPLOAD_SERVER_PORT="
}

s3uploads_files() {
    if [ "$mode" = cluster ]; then echo "components/s3uploads/ejabberd-cluster.yaml"; else echo "components/s3uploads/$SERVER.yaml"; fi
}

s3uploads_write() {
    dir=$state/s3uploads
    ca_dir; mkdir -p "$dir"; chmod 0755 "$dir"
    (umask 077; printf '%s\n' '# make env: UPLOAD_STORE=s3 (rewritten by every make env)' \
        "UPLOADS_SERVER=$SERVER" "UPLOADS_DIR=$s3uploads_dir" "UPLOADS_BACKEND=http://$SERVER:5445" \
        "UPLOAD_URL=${upload_url}" > "$dir/env.tmp")
    mv "$dir/env.tmp" "$dir/env"
    echo "$S3UPLOADS_IMAGE" > "$dir/image"
    echo "make env: uploads: new files go to the S3 store. This is one way: once files have gone, UPLOAD_STORE=local is refused (docs/uploads.md)" >&2
    [ -n "${s3uploads_new:-}" ] || return 0
    set -- $(s3uploads_ask "$S3UPLOADS_IMAGE" look 2>/dev/null || echo unknown)
    case ${1:-0} in
        0) ;;
        unknown) echo "make env: uploads: the files there are now stay on the disk; make uploads-to-s3 DOMAIN=$DOMAIN moves them, when you want it" >&2 ;;
        *) echo "make env: uploads: $1 files ($(($2 / 1048576)) MiB) that are there now stay on the disk; make uploads-to-s3 DOMAIN=$DOMAIN moves them, when you want it" >&2 ;;
    esac
}
