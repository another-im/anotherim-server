#!/usr/bin/env bash
# How long an ejabberd's archive in Mnesia takes to read, and how much memory:
# a made-up table of MESSAGES (300000) messages, read once from a backup and
# once from a stopped server's files, as migrate.sh reads them, in a
# container of 1 CPU and MEMORY (1g). The rows are counted, not kept.
#
#   MESSAGES=N tests/migrate-size.sh [IMAGE]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:latest}} N=${MESSAGES:-300000}
W=$(mktemp -d "$root/.migrate-size-XXXXXX"); chmod 777 "$W"
on_exit '"$ENGINE" unshare rm -rf -- "$W" 2>/dev/null || rm -rf -- "$W"'
# shellcheck disable=SC2016
in_vm() { "$ENGINE" run --rm --network none --cpus 1 --memory "${MEMORY:-1g}" --user 0:0 --entrypoint sh -v "$W:/big:z" -v "$root/migrate:/m:ro,z" -v "$here/migrate:/t:ro,z" "$IMAGE" -c '
    e=$(ls -d /opt/ejabberd-*/ | head -1); e=${e%/}; b=$(ls "$e"/releases/*/start_clean.boot | head -1); mkdir -p /big/w
    ERL_LIBS=$e/lib "$e"/erts-*/bin/erl ${1:+-sname "$1"} -boot "${b%.boot}" -boot_var RELEASE_LIB "$e/lib" -noshell -pa /big/w -eval "$2, halt()." ; rc=$?
    cat /sys/fs/cgroup/memory.peak > /big/peak 2>/dev/null; exit $rc' sh "$@"; }
in_vm ejabberd@localhost "{ok, _} = compile:file(\"/t/mnesia_size.erl\", [{outdir, \"/big/w\"}]), mnesia_size:make($N)" >/dev/null
echo "made: $N messages, $(du -m "$W/spool/archive_msg.DAT" | cut -f1) MiB on the disk, $(du -m "$W/mnesia.backup" | cut -f1) MiB as a backup"
printf 'host\tbig.example\t\t\nauth\tbig.example\tmnesia\t\nstore\tbig.example\tmod_mam\tmnesia\n' > "$W/found"
for kind in backup tar open; do
    # (open: the same files as a killed server leaves them, by the mark in the table's header)
    [ $kind != open ] || printf '\0\0\0\0' | dd of="$W/spool/archive_msg.DAT" bs=1 seek=8 conv=notrunc 2>/dev/null
    [ $kind = backup ] || tar -cf "$W/mnesia.tar" -C "$W/spool" .
    (cd "$W" && sha256sum found "mnesia.$([ $kind = backup ] && echo backup || echo tar)" > SHA256SUMS)
    t=$(date +%s)
    # (without a name: the reader takes the old server's)
    rows=$(in_vm '' "[{ok, _} = compile:file(F, [{outdir, \"/big/w\"}]) || F <- [\"/m/migrate_xep0227.erl\", \"/m/migrate_mnesia.erl\"]], ok = migrate_mnesia:rows(\"/big\")" | grep -c "words of")
    echo "read from the $kind: $(($(date +%s) - t)) s, at most $(($(cat "$W/peak" 2>/dev/null || echo 0) / 1048576)) MiB of memory (files the kernel keeps included)"
    check "every message of it" [ "$rows" = "$N" ]
done
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
