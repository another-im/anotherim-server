#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ
# SPDX-License-Identifier: MPL-2.0
# Each of prosody/modules by itself on Prosody as prosody.im releases it: not
# our image, no patch, no other module of ours beside it but the one its
# README names. It loads, does its main thing, is unloaded, loaded and
# reloaded, and does it again (tests/prosody-alone/alone.py has a row for
# each; a module without one fails the test).
#
#   tests/prosody-alone.sh [MODULE...]    `make test-prosody-alone`
#   BASE      docker.io/library/debian:13; also debian:12, ubuntu:24.04
#   STORAGE   "internal sqlite postgresql"
#   KEEP=1    shows Prosody's log of what failed
#
# About 4 minutes a storage. First, dry: every module has a README that names
# each option the code reads, and files that two modules share are the same.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
BASE=${BASE:-docker.io/library/debian:13} STORAGE=${STORAGE:-internal sqlite postgresql}
modules=$root/prosody/modules image=localhost/anotherim-prosody-alone:$(printf %s "${BASE##*/}" | tr ':/' '--')
name=anotherim-prosody-alone-$$ bad=0

for m in "$modules"/mod_*; do
    [ -s "$m/README.md" ] || { echo "$(basename "$m"): no README.md"; bad=1; continue; }
    for o in $(cat "$m"/*.lua | grep -oE 'get_option[a-z_]*\(\s*"[a-z0-9_]+"' | sed 's/.*"\(.*\)"/\1/' | sort -u); do
        grep -qF -- "$o" "$m/README.md" || { echo "$(basename "$m"): its README does not name the option $o"; bad=1; }
    done
done
for m in mod_guests mod_registration; do
    cmp "$modules/mod_captcha_pow/hashcash.lib.lua" "$modules/$m/hashcash.lib.lua" || bad=1
done
for f in mod_account_quota/limits mod_account_quota/human mod_upload_delete/files; do
    cmp "$modules/$f.lib.lua" "$modules/mod_upload_quota/${f#*/}.lib.lua" || bad=1
done
[ $bad = 0 ] || { echo "FAILED, see above" >&2; exit 1; }

"$ENGINE" build -q -t "$image" --build-arg BASE="$BASE" -f "$here/prosody-alone/Containerfile" "$root" >/dev/null
trap '"$ENGINE" rm -fv "$name" "$name-pg" >/dev/null 2>&1 || true' EXIT
for storage in $STORAGE; do
    net=()
    if [ "$storage" = postgresql ]; then
        "$ENGINE" run -d --name "$name-pg" -e POSTGRES_PASSWORD=alone docker.io/library/postgres:17-alpine -c fsync=off >/dev/null
        for _ in $(seq 60); do
            "$ENGINE" exec "$name-pg" pg_isready -h 127.0.0.1 -U postgres >/dev/null 2>&1 && break; sleep 1
        done
        "$ENGINE" exec "$name-pg" sh -c 'for d in $(seq 40); do echo "create database alone$d;"; done | psql -q -U postgres'
        net=(--network "container:$name-pg" -e PGHOST=127.0.0.1)
    fi
    "$ENGINE" run --rm --name "$name" ${net[@]+"${net[@]}"} -e "KEEP=${KEEP:-}" -e COMMUNITY=/community \
        -v "$modules:/modules:ro,z" -v "$here:/tests:ro,z" "$image" python3 /tests/prosody-alone/alone.py "$storage" "$@" || bad=1
done
[ $bad = 0 ] || { echo "FAILED, see above" >&2; exit 1; }
echo "ok: every module of ours by itself, on $BASE"
