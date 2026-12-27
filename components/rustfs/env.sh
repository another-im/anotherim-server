# The store of the parts that keep files (stores= in a description): RustFS
# beside the server, or with S3_ENDPOINT an S3 elsewhere, and then no RustFS
# runs. Read by scripts/env.sh, which calls the store_ functions whether RustFS is on
# or not.
#
#   compose.env          S3_ENDPOINT, S3_REGION: the store elsewhere, kept;
#                        S3_ENDPOINT= (empty) is RustFS
#   state/<domain>/s3/   0700
#     <bucket>.env       0600: what the part <bucket> needs and no more:
#                        S3_ENDPOINT, S3_REGION, S3_BUCKET, S3_KEY, S3_SECRET.
#                        With RustFS its key is made once. Elsewhere <BUCKET>_S3_BUCKET
#                        and <BUCKET>_S3_KEY_FILE give them (NEXTCLOUD_S3_BUCKET), kept
#     rustfs.env         0600, with RustFS: its root key, made once, and the
#                        parts' (start.sh), and the most a bucket may hold,
#                        where a part gives a number (s3_<bucket>_most)
store_setting() {   # which parts store, and whether RustFS runs for them
    ! has_word rustfs $given $given_off || die "RUSTFS is no setting: $(cget rustfs title) is there when a part keeps files and S3_ENDPOINT names no store elsewhere (docs/store.md)"
    s3_endpoint=$(keep compose.env S3_ENDPOINT '') s3_region=$(pick compose.env S3_REGION us-east-1)
    case $s3_endpoint in
        '') ;;
        http://*|https://*) echo "${s3_endpoint#*://}" | grep -qxE '[A-Za-z0-9.-]+(:[0-9]{1,5})?' || die "S3_ENDPOINT is https://host or https://host:port and nothing behind it, not '$s3_endpoint'" ;;
        *) die "S3_ENDPOINT is an address such as https://s3.example.com, not '$s3_endpoint'" ;;
    esac
    echo "$s3_region" | grep -qxE '[A-Za-z0-9-]+' || die "S3_REGION is a name such as eu-central-1, not '$s3_region'"
    RUSTFS= stores=
    for _c in $(components); do ! is_on "$_c" || ! cget "$_c" stores >/dev/null || stores="$stores $_c"; done
    [ -n "$stores" ] || return 0
    [ -n "$s3_endpoint" ] || {
        [ "$(pick compose.env CLUSTER_ENABLED 0)" != 1 ] || die "CLUSTER_ENABLED=yes: the hosts share one store, which RustFS here is not: S3_ENDPOINT names one (docs/store.md)"
        RUSTFS=1
    }
    _taken=
    for _c in $stores; do
        _p=$(cget "$_c" stores)
        store_part "$_p"
        # each part takes what it does not know in its bucket for its own to delete or to replace
        eval "_b=\$s3_${_p}_bucket"
        for _t in $_taken; do [ "${_t#*:}" != "$_b" ] || die "the parts ${_t%%:*} and $_p are given one bucket, $_b: each needs one of its own (docs/store.md). Nothing was written"; done
        _taken="$_taken $_p:$_b"
    done
}
store_part() {  # store_part BUCKET: its settings into s3_BUCKET_bucket, _key, _secret; refuses what would leave its files behind
    _up=$(echo "$1" | tr a-z A-Z) _was=$(saved "s3/$1.env" S3_ENDPOINT || :)
    if [ -n "$RUSTFS" ]; then
        eval "[ -z \"\${${_up}_S3_BUCKET:-}\${${_up}_S3_KEY_FILE:-}\" ]" || die "${_up}_S3_BUCKET and ${_up}_S3_KEY_FILE go with S3_ENDPOINT, a store elsewhere: with ours the bucket and the key are made"
        _at=http://rustfs:9000 _b=$1 _k=$1 _s=
        [ "$_was" != "$_at" ] || _s=$(saved "s3/$1.env" S3_SECRET)
    else
        _at=$s3_endpoint _b=$(pick "s3/$1.env" "${_up}_S3_BUCKET" '') _k= _s=
        [ "$_was" != "$_at" ] || { [ -n "$_b" ] || _b=$(saved "s3/$1.env" S3_BUCKET); _k=$(saved "s3/$1.env" S3_KEY); _s=$(saved "s3/$1.env" S3_SECRET); }
        eval "_f=\${${_up}_S3_KEY_FILE:-}"
        if [ -n "$_f" ]; then
            [ -f "$_f" ] && [ -r "$_f" ] || die "${_up}_S3_KEY_FILE=$_f: no such readable file"
            _k=$(sed -n '1p' "$_f") _s=$(sed -n '2p' "$_f")
        fi
        echo "$_b" | grep -qxE '[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]' || die "S3_ENDPOINT needs ${_up}_S3_BUCKET: the bucket there for $1${_b:+, not '$_b'}"
        { echo "$_k" | grep -qxE '[A-Za-z0-9._~-]+' && echo "$_s" | grep -qxE '[A-Za-z0-9/+=._~-]+'; } ||
            die "S3_ENDPOINT needs ${_up}_S3_KEY_FILE: a file whose first line is the key's name and the second its secret, for that bucket alone"
    fi
    ! started || [ -z "$_was" ] || [ "${CONVERTED:-}" = 1 ] || [ "$_was $(saved "s3/$1.env" S3_BUCKET)" = "$_at $_b" ] ||
        die "the files of $1 lie in $(saved "s3/$1.env" S3_BUCKET) at $_was, and would be left behind there. If you have copied them to $_b at $_at yourself, say so once with CONVERTED=yes. Nothing was written"
    eval "s3_$1_at=\$_at s3_$1_bucket=\$_b s3_$1_key=\$_k s3_$1_secret=\$_s"
}
store_compose() {
    [ -z "$s3_endpoint" ] || echo "S3_ENDPOINT=$s3_endpoint"
    [ "$s3_region" = us-east-1 ] || echo "S3_REGION=$s3_region"
}
store_write() { # before the parts write: their <part>_write may read s3/<bucket>.env
    [ -n "$stores" ] || return 0
    mkdir -p "$state/s3"; chmod 0700 "$state/s3"
    _all= _limits=
    for _c in $stores; do
        _b=$(cget "$_c" stores)
        eval "_at=\$s3_${_b}_at _n=\$s3_${_b}_bucket _k=\$s3_${_b}_key _s=\$s3_${_b}_secret"
        [ -n "$_s" ] || _s=$(rand)
        (umask 077; printf '%s\n' "S3_ENDPOINT=$_at" "S3_REGION=$s3_region" "S3_BUCKET=$_n" "S3_KEY=$_k" "S3_SECRET=$_s" > "$state/s3/$_b.env.tmp")
        mv "$state/s3/$_b.env.tmp" "$state/s3/$_b.env"
        _all="$_all $_b:$_s"
        eval "_m=\${s3_${_b}_most:-}"; [ -z "$_m" ] || _limits="$_limits $_b:$_m"
    done
    if [ -n "$RUSTFS" ]; then
        _r=$(saved s3/rustfs.env RUSTFS_SECRET_KEY || :); [ -n "$_r" ] || _r=$(rand)
        (umask 077; printf '%s\n' "RUSTFS_ACCESS_KEY=root" "RUSTFS_SECRET_KEY=$_r" "STORE_KEYS=${_all# }" "STORE_LIMITS=${_limits# }" > "$state/s3/rustfs.env.tmp")
        mv "$state/s3/rustfs.env.tmp" "$state/s3/rustfs.env"
        echo "make env: files: in an S3 store of this deployment's own (RustFS), whose only protection is your backup (docs/store.md)" >&2
    else
        echo "make env: files: in the S3 store $s3_endpoint: $(for _c in $stores; do _b=$(cget "$_c" stores); eval "echo \"$_b in \$s3_${_b}_bucket\""; done | paste -sd, - | sed 's/,/, /g'); its backup is yours to see to (docs/store.md)" >&2
    fi
}
rustfs_compose() { echo "RUSTFS_IMAGE=${RUSTFS_IMAGE:?}"; }
rustfs_files() { for _c in $stores; do echo "components/$_c/rustfs.yaml"; done; }
