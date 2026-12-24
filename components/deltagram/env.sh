# The Delta Chat gateway's part of make env (DELTAGRAM=1), read by env.sh.
#
#   state/<domain>/deltagram/   0700
#     env        0600, rewritten: delta.<domain>, the mail domain, its
#                component secret, LEGACY_MX and SMARTHOST
#     key        the master key, made once by the gateway's image
#                (postimeesd keygen), 0400 owned by the container's user
#     dkim.pem   the domain's DKIM key (selector deltagram), made once the
#                same way (postimeesd dkim-keygen)
#     dkim.txt   the TXT record dkim-keygen printed, for make dns
#
# LEGACY_MX (host[:port], where mail that is not chat goes) and SMARTHOST
# (host:port [user:pass], for a host that may not send on port 25) default
# to none and are kept.

deltagram_check() {
    dg_legacy_mx=$(keep deltagram/env LEGACY_MX '') dg_smarthost=$(keep deltagram/env SMARTHOST '')
    case $dg_legacy_mx in *[[:space:]]*) die "LEGACY_MX is host[:port], not '$dg_legacy_mx'" ;; esac
    case $dg_smarthost in *'
'*) die "SMARTHOST is one line, host:port [user:pass]" ;; esac
}

# its env, and its two keys made by the gateway's own postimeesd as root in
# a container of its image (the state directory is the host user's), handed
# to the container's user, 0400 (the engine refuses a key others can read);
# dkim-keygen's stdout is the DNS record, kept for make dns
deltagram_write() {
    dir=$state/deltagram
    mkdir -p "$dir"
    chmod 0700 "$dir"
    (umask 077; printf '%s\n' '# make env: the Delta Chat gateway (rewritten by every make env DELTAGRAM=1)' \
        "DELTAGRAM_DOMAIN=delta.$DOMAIN" "MAIL_DOMAIN=$DOMAIN" "COMPONENT_SECRET=$secret_delta" \
        "LEGACY_MX=$dg_legacy_mx" "SMARTHOST=$dg_smarthost" > "$dir/env.tmp")
    mv "$dir/env.tmp" "$dir/env"
    postimeesd() {   # postimeesd ARGS...: the gateway's engine, as root, the state directory at /k
        "$ENGINE" run --rm --user 0 --entrypoint postimeesd -v "$dir:/k:Z" "$DELTAGRAM_IMAGE" "$@"
    }
    if [ ! -e "$dir/key" ]; then
        postimeesd keygen -o /k/key -owner 65534:65534 ||
            die "the master key: postimeesd keygen in $DELTAGRAM_IMAGE failed"
    fi
    if [ ! -e "$dir/dkim.pem" ]; then
        rm -f "$dir/dkim.pem.tmp"
        postimeesd dkim-keygen -o /k/dkim.pem.tmp > "$dir/dkim.txt.tmp" ||
            { rm -f "$dir/dkim.txt.tmp"; die "the DKIM key: postimeesd dkim-keygen in $DELTAGRAM_IMAGE failed"; }
        "$ENGINE" run --rm --user 0 --entrypoint sh -v "$dir:/k:Z" "$DELTAGRAM_IMAGE" \
            -c 'chown 65534:65534 /k/dkim.pem.tmp && chmod 0400 /k/dkim.pem.tmp && mv /k/dkim.pem.tmp /k/dkim.pem'
        mv "$dir/dkim.txt.tmp" "$dir/dkim.txt"
    fi
    echo "make env: Delta Chat: delta.$DOMAIN, mail for @$DOMAIN on port 25${dg_legacy_mx:+, the rest to $dg_legacy_mx}${dg_smarthost:+, out through ${dg_smarthost%% *}}" >&2
}
