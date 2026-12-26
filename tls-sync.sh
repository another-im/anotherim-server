#!/bin/sh
# The server's certificate for the Telegram gateway's own HTTPS listener
# (compose.tackygram.yaml's service tackygram-tls, as root with only the
# capabilities CHOWN and DAC_READ_SEARCH, in a container of the server's
# image with no network and a read-only root). ejabberd keeps the
# certificate where only its own uid reads it: with TLS_CERTS=acme in the
# database volume (acme/live/<hash>, 0600, its chain and key in one file,
# renewed in place), with TLS_CERTS=files in state/<domain>/certs (PEM files,
# the certificate, its chain and its key in one file or several, as
# certbot's fullchain.pem and privkey.pem). The gateway runs as 65534, so
# this writes the certificate for DOMAIN with its chain to /tls/cert.pem
# (0444) and its key to /tls/key.pem (0400), both owned by 65534, in a
# volume only the gateway mounts (read-only), replacing them only when they
# changed; the gateway re-reads them on change.
#
# Which certificate: every certificate in those files that is valid now, is
# for DOMAIN (openssl's host check: its DNS names, a wildcard covering one
# label) and has its private key in one of them (the key whose public key
# is the certificate's, from the same file or another); of those the one
# that expires last. Its chain is the certificates of the same files that
# issued it, one after the other up to a self-signed one. The files are
# read into a copy first and looked at again after TLS_SETTLE seconds (2)
# until none has changed (its bytes and its time), at most five times, so a
# file ejabberd is rewriting is not taken half-written.
# Every TLS_SYNC_EVERY seconds (3600; every 10 until there is one), or once
# with the argument `once`.
#
#   /database   the database volume, read-only (its acme/live), TLS_CERTS=acme
#   /certs      state/<domain>/certs, read-only
#   /tls        the volume tackygram-tls
#   /tmp        a tmpfs: the copy, keys included, never on a disk
set -eu
: "${DOMAIN:?tls-sync: DOMAIN is the certificate's name}"
owner=${TLS_OWNER:-65534:65534}
# the two files' names in /tls (the mail host reads fullchain.pem and privkey.pem)
certname=${TLS_CERT_NAME:-cert.pem} keyname=${TLS_KEY_NAME:-key.pem}
settle=${TLS_SETTLE:-2}

sources() {  # every file that may hold a certificate or a key, one a line
    for f in /database/acme/live/* /certs/*.pem; do
        [ -f "$f" ] && printf '%s\n' "$f"
    done
    return 0
}

snapshot() {  # snapshot DIR: copy the sources under DIR until two reads agree
    tries=0
    while :; do
        rm -rf "$1"; mkdir -p "$1"
        sources > "$1.list"
        while read -r f; do cp --parents --preserve=timestamps "$f" "$1" 2>/dev/null || :; done < "$1.list"
        sleep "$settle"
        same=1
        sources | cmp -s - "$1.list" || same=0
        while [ "$same" = 1 ] && read -r f; do
            # the same bytes and the same time: a rewrite to the same
            # bytes mid-way (the certificate again, its key not yet) shows
            [ "$(stat -c %y "$f" 2>/dev/null)" = "$(stat -c %y "$1$f" 2>/dev/null)" ] && cmp -s "$f" "$1$f" || same=0
        done < "$1.list"
        [ "$same" = 1 ] && return 0
        tries=$((tries + 1))
        [ "$tries" -lt 5 ] || return 1
    done
}

split() {  # split SNAP OUT: every certificate and key block in its own file
    mkdir -p "$2/c" "$2/k"
    find "$1" -type f | sort > "$2/files"
    [ -s "$2/files" ] || return 0
    # shellcheck disable=SC2046
    awk -v out="$2" -v snap="$1" '
        FNR == 1 { src = substr(FILENAME, length(snap) + 1) }
        /^-----BEGIN CERTIFICATE-----/ { nc++; f = sprintf("%s/c/%05d", out, nc); print f "\t" src > (out "/c.index"); p = 1 }
        /^-----BEGIN [A-Z ]*PRIVATE KEY-----/ { nk++; f = sprintf("%s/k/%05d", out, nk); print f "\t" src > (out "/k.index"); p = 1 }
        p { print > f }
        /^-----END (CERTIFICATE|[A-Z ]*PRIVATE KEY)-----/ { if (p) close(f); p = 0 }
    ' $(cat "$2/files")
}

pubkey() {  # the public key of a certificate (c) or a private key (k)
    case $1 in
        c) openssl x509 -in "$2" -noout -pubkey 2>/dev/null ;;
        k) openssl pkey -in "$2" -passin pass: -pubout 2>/dev/null ;;
    esac
}

name() {  # name subject|issuer CERT: the name alone, without openssl's "subject="
    openssl x509 -in "$2" -noout "-$1" -nameopt RFC2253 2>/dev/null | sed 's/^[a-z]*= *//'
}

choose() {  # choose OUT: "<cert block> <key block> <source>" of the best, or nothing
    best='' best_end=0
    [ -f "$1/c.index" ] && [ -f "$1/k.index" ] || return 0
    for k in $(cut -f1 "$1/k.index"); do
        pubkey k "$k" > "$k.pub" || rm -f "$k.pub"
    done
    while IFS="$(printf '\t')" read -r c src; do
        openssl x509 -in "$c" -noout -checkend 0 >/dev/null 2>&1 || continue
        openssl x509 -in "$c" -noout -checkhost "$DOMAIN" 2>/dev/null | grep -q 'does match' || continue
        pubkey c "$c" > "$c.pub" || continue
        key=''
        for k in $(cut -f1 "$1/k.index"); do
            if [ -f "$k.pub" ] && cmp -s "$k.pub" "$c.pub"; then key=$k; break; fi
        done
        [ -n "$key" ] || continue
        end=$(date -d "$(openssl x509 -in "$c" -noout -enddate | sed 's/^notAfter=//')" +%s) || continue
        if [ "$end" -gt "$best_end" ]; then best="$c $key $src" best_end=$end; fi
    done < "$1/c.index"
    [ -z "$best" ] || echo "$best"
}

chain() {  # chain OUT LEAF: the leaf, then each issuer found among the blocks
    cur=$2 n=0
    cat "$cur"
    while [ "$n" -lt 8 ]; do
        iss=$(name issuer "$cur")
        [ "$iss" != "$(name subject "$cur")" ] || return 0
        next=''
        for c in $(cut -f1 "$1/c.index"); do
            [ "$c" != "$cur" ] && [ "$(name subject "$c")" = "$iss" ] || continue
            pubkey c "$c" > /dev/null || continue
            next=$c; break
        done
        [ -n "$next" ] || return 0
        # a root is the client's to have, not ours to send
        [ "$(name subject "$next")" != "$(name issuer "$next")" ] || return 0
        cat "$next"
        cur=$next n=$((n + 1))
    done
}

sync_once() {
    umask 077
    work=$(mktemp -d /tmp/tls-sync.XXXXXX)
    if ! snapshot "$work/snap"; then
        echo "tls-sync: the certificate files keep changing; again at the next round" >&2
        rm -rf "$work"; return 0
    fi
    split "$work/snap" "$work/b"
    set -- $(choose "$work/b")
    if [ $# -lt 3 ]; then
        echo "tls-sync: no certificate for $DOMAIN with its key yet" >&2
        rm -rf "$work"; return 0
    fi
    cert=$1 key=$2; shift 2; src=$*
    chain "$work/b" "$cert" > /tls/cert.tmp
    cat "$key" > /tls/key.tmp
    if [ -f "/tls/$certname" ] && [ -f "/tls/$keyname" ] &&
        cmp -s /tls/cert.tmp "/tls/$certname" && cmp -s /tls/key.tmp "/tls/$keyname"; then
        rm -f /tls/cert.tmp /tls/key.tmp; rm -rf "$work"
        return 0
    fi
    keysrc=$(awk -F '\t' -v k="$key" '$1 == k {print $2}' "$work/b/k.index")
    rm -rf "$work"
    chmod 0444 /tls/cert.tmp
    chmod 0400 /tls/key.tmp
    chown "$owner" /tls/cert.tmp /tls/key.tmp
    mv /tls/key.tmp "/tls/$keyname"
    mv /tls/cert.tmp "/tls/$certname"
    if [ "$keysrc" = "$src" ]; then
        echo "tls-sync: the gateway's certificate from $src" >&2
    else
        echo "tls-sync: the gateway's certificate from $src, its key from $keysrc" >&2
    fi
}

if [ "${1:-}" = once ]; then
    sync_once
    exit 0
fi
while :; do
    sync_once
    # the first one (TLS_CERTS=acme) may come minutes after the start
    if [ -f "/tls/$certname" ]; then sleep "${TLS_SYNC_EVERY:-3600}"; else sleep 10; fi
done
