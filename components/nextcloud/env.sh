# Copyright (c) 2026 Another Foundation MTÜ
# SPDX-License-Identifier: MPL-2.0
# Nextcloud's part of make env (WITH_NEXTCLOUD=yes), read by scripts/env.sh. The bucket of its
# files and the key are the store's (components/rustfs/env.sh, s3/nextcloud.env).
#
#   state/<domain>/nextcloud/   0700
#     env              0600, rewritten: the settings below, each as given,
#                      else as before, else its default; the one place for them
#       QUOTA_FILES          what each person may store, in bytes, or none for
#                            no limit: the deployment's QUOTA_FILES
#       NEXTCLOUD_TOTAL      20G: everything together; uploads are refused
#                            past it, with a warning in the log from 80 %
#       NEXTCLOUD_KEEP_FREE  2G: nor with less than this free on the disk
#       ENABLE_NEXTCLOUD_LINKS      0: no public links; 1: with a password, gone
#                            after seven days
#       NEXTCLOUD_PORT       5449: on the host's loopback, for the TLS proxy
#       NEXTCLOUD_MEMORY     1g: the most Nextcloud itself may take
#                            (these two in compose.env too, for compose;
#                            kept here while the part is off)
#     db.env           0600, rewritten: its PostgreSQL's user and password
#     db-password      0600, made once
#     admin-password   0600, made once: Nextcloud's administrator, `admin`,
#                      an account of Nextcloud's own; read at the first start only
#     run/signin-token 0400 of the containers' user, made once: what
#                      Nextcloud shows xmppcheck
#     run/ask/         0700 of the containers' user: the socket xmppcheck is
#                      asked at
#

nextcloud_size() {  # nextcloud_size WHAT VALUE
    echo "$2" | grep -qxE '0|[1-9][0-9]{0,5}[MGT]' || die "$1 is 0 or a size such as 500M, 5G or 1T, not '$2'"
}
nextcloud_check() {
    for nc_v in NEXTCLOUD_QUOTA NEXTCLOUD_QUOTAS; do
        eval "[ -z \"\${$nc_v:-}\" ]" || die "$nc_v is no setting: QUOTA_FILES is everybody's, and scripts/quota.sh DOMAIN set NAME files SIZE one person's"
    done
    nc_total=$(pick nextcloud/env NEXTCLOUD_TOTAL 20G)
    nc_free=$(pick nextcloud/env NEXTCLOUD_KEEP_FREE 2G)
    nc_links=$(pick nextcloud/env ENABLE_NEXTCLOUD_LINKS 0 NEXTCLOUD_LINKS)
    nc_port=$(pick nextcloud/env NEXTCLOUD_PORT 5449)
    nc_memory=$(pick nextcloud/env NEXTCLOUD_MEMORY 1g)
    nextcloud_size NEXTCLOUD_TOTAL "$nc_total"
    [ "$nc_total" != 0 ] || die "NEXTCLOUD_TOTAL is the most all files together may take, not 0"
    # the store's own limit, a net for the disk, at twice that: past NEXTCLOUD_TOTAL Nextcloud refuses by itself. Not less:
    # RustFS counts a file that comes in pieces twice while it joins them, and what it refuses is a bare error 500
    s3_nextcloud_most=$(($(quota_bytes NEXTCLOUD_TOTAL "$nc_total" 1) * 2))
    nextcloud_size NEXTCLOUD_KEEP_FREE "$nc_free"
    case $nc_links in 0|1) ;; *) die "ENABLE_NEXTCLOUD_LINKS is yes or no, not '$nc_links'" ;; esac
    case $nc_port in ''|0*|*[!0-9]*) die "NEXTCLOUD_PORT is a port, not '$nc_port'" ;; esac
    [ "$nc_port" -le 65535 ] || die "NEXTCLOUD_PORT is a port, not '$nc_port'"
    [ "$nc_port" != "$upload_port" ] || die "NEXTCLOUD_PORT and UPLOAD_PORT are both $nc_port"
    [ "$nc_port" != "${web_port:-}" ] || die "NEXTCLOUD_PORT and WEB_PORT are both $nc_port"
    [ "$nc_port" != "${ntfy_port:-}" ] || die "NEXTCLOUD_PORT and NTFY_PORT are both $nc_port"
    echo "$nc_memory" | grep -qxE '[1-9][0-9]*[mg]' || die "NEXTCLOUD_MEMORY is a size such as 768m or 1g, not '$nc_memory'"
}
nextcloud_files() {
    [ -z "$s3_endpoint" ] || echo components/nextcloud/s3.yaml
}
# the board, where the programs that keep people's files tell each other how much (docs/accounts.md, "The quotas"): in
# a cluster in the directory of the uploads, which every host has
nextcloud_board() { [ "$mode" = cluster ] && echo "$upload_dir/.board" || echo "./state/$DOMAIN/files"; }
nextcloud_compose() {
    echo "FILES_BOARD=$(nextcloud_board)"
    echo "NEXTCLOUD_PORT=$nc_port"
    echo "NEXTCLOUD_ASKS=$([ "$mode" = cluster ] && echo nodes || echo "$SERVER"):5222"
    echo "NEXTCLOUD_MEMORY=$nc_memory"
    echo "NEXTCLOUD_DB_IMAGE=$POSTGRES_IMAGE"
}
nextcloud_write() {
    case $upload_quota in       # QUOTA_FILES, by scripts/env.sh
        unlimited) nc_quota=none nc_each="no limit" ;;
        *) nc_quota=$upload_quota nc_each=$((upload_quota >> 20))M ;;
    esac
    dir=$state/nextcloud
    ca_dir
    mkdir -p "$dir/run"
    chmod 0700 "$dir"; chmod 0755 "$dir/run"
    for f in db-password admin-password; do
        [ -s "$dir/$f" ] || (umask 077; rand > "$dir/$f")
    done
    (umask 077
        printf '%s\n' '# make env: Nextcloud (rewritten by every make env with WITH_NEXTCLOUD=yes)' \
            "NEXTCLOUD_XMPP_DOMAIN=$DOMAIN" "NEXTCLOUD_HOST=cloud.$DOMAIN" \
            "QUOTA_FILES=$nc_quota" "NEXTCLOUD_TOTAL=$nc_total" \
            "NEXTCLOUD_KEEP_FREE=$nc_free" "NEXTCLOUD_LINKS=$nc_links" \
            "NEXTCLOUD_PORT=$nc_port" "NEXTCLOUD_MEMORY=$nc_memory" \
            POSTGRES_HOST=nextcloud-db POSTGRES_DB=nextcloud POSTGRES_USER=nextcloud \
            "POSTGRES_PASSWORD=$(cat "$dir/db-password")" > "$dir/env.tmp"
        printf '%s\n' POSTGRES_DB=nextcloud POSTGRES_USER=nextcloud \
            "POSTGRES_PASSWORD=$(cat "$dir/db-password")" > "$dir/db.env.tmp")
    mv "$dir/env.tmp" "$dir/env"; mv "$dir/db.env.tmp" "$dir/db.env"
    if [ ! -e "$dir/run/signin-token" ]; then
        (umask 077; rand > "$dir/run/signin-token.tmp")
        "$ENGINE" run --rm --user 0 --entrypoint sh -v "$dir/run:/k:Z" "$IMAGE" \
            -c 'mkdir -p /k/ask && chown 33:33 /k/ask /k/signin-token.tmp && chmod 0700 /k/ask && chmod 0400 /k/signin-token.tmp && mv /k/signin-token.tmp /k/signin-token'
    fi
    # Its directories are their writers' alone, each mounted read-only in the others: the chat server's (9000) and
    # Nextcloud's (33). In a cluster it is made as 9000, the one user who can write there for certain (NFS)
    if [ "$mode" = cluster ]; then
        mkdir -p "$state/files"      # empty: ejabberd-cluster.yaml
        "$ENGINE" run --rm --user 9000:9000 --entrypoint sh -v "$upload_dir:/k:z" "$IMAGE" \
            -c 'umask 022; [ -d /k/.board/used/cloud ] || { mkdir -p /k/.board/limit /k/.board/used/chat /k/.board/used/cloud && chmod 1777 /k/.board/used/cloud; }' ||
            die "UPLOAD_DIR=$upload_dir: the servers' user, 9000, cannot write there (docs/cluster.md)"
    elif [ ! -d "$state/files/used/cloud" ] || [ "$(stat -c %u "$state/files/used/cloud")" = "$(id -u)" ]; then
        (umask 022; mkdir -p "$state/files/limit" "$state/files/used/chat" "$state/files/used/cloud")
        "$ENGINE" run --rm --user 0 --entrypoint sh -v "$state/files:/k:z" "$IMAGE" \
            -c 'chown 9000:9000 /k/limit /k/used/chat && chown 33:33 /k/used/cloud'
    fi
    echo "make env: files (Nextcloud, experimental): https://cloud.$DOMAIN by your TLS proxy to 127.0.0.1:$nc_port; $nc_each a person, with the files sent in chats (QUOTA_FILES), $nc_total in all (docs/nextcloud.md); public links $([ "$nc_links" = 1 ] && echo "with a password, for seven days" || echo off); its administrator is admin, the password in state/$DOMAIN/nextcloud/admin-password" >&2
}
