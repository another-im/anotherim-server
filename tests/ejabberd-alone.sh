#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ
# SPDX-License-Identifier: MPL-2.0
# Each of ejabberd/modules by itself on ejabberd as ProcessOne releases it:
# their image, none of our patches, no other module of ours beside it.
# ejabberd builds it from its folder (ejabberdctl module_install), loads it,
# it does its main thing, is unloaded and loaded, and does it again
# (tests/ejabberd-alone/alone.py has a row for each; a module without one
# fails the test).
#
#   tests/ejabberd-alone.sh [MODULE...]    `make test-ejabberd-alone`
#   BASE      ghcr.io/processone/ejabberd:26.12
#   STORAGE   "mnesia sqlite postgresql"
#   DRY=1     the first part alone, without an image
#   KEEP=1    shows ejabberd's log of what failed
#
# About 5 minutes a storage. First, dry: every module has a .spec as
# module_install asks for it, and a README that names each of its options.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
BASE=${BASE:-ghcr.io/processone/ejabberd:26.12} STORAGE=${STORAGE:-mnesia sqlite postgresql}
modules=$root/ejabberd/modules image=localhost/anotherim-ejabberd-alone:$(printf %s "${BASE##*/}" | tr ':/' '--')
name=anotherim-ejabberd-alone-$$ bad=0

for d in "$modules"/mod_*; do
    m=$(basename "$d")
    for f in "$m.spec" README.md "src/$m.erl"; do
        [ -s "$d/$f" ] || { echo "$m: no $f"; bad=1; }
    done
    for w in author category summary home url; do
        [ "$(grep -c "^$w: \"[^\"]*\"\$" "$d/$m.spec")" = 1 ] || { echo "$m.spec: no line $w: \"...\""; bad=1; }
    done
    [ "$(wc -l < "$d/README.md")" -le 90 ] || { echo "$m: its README is longer than a page"; bad=1; }
    grep -qF -- "ejabberdctl module_install $m" "$d/README.md" || { echo "$m: its README does not say how it is installed"; bad=1; }
    for o in $(grep -oE '^mod_opt_type\([a-z_]+\)' "$d/src/$m.erl" | sed 's/.*(\(.*\))/\1/' | sort -u); do
        grep -qF -- "| \`$o\` |" "$d/README.md" || { echo "$m: its README does not name the option $o"; bad=1; }
    done
done
[ $bad = 0 ] || { echo "FAILED, see above" >&2; exit 1; }
[ -z "${DRY:-}" ] || { echo "ok: a .spec and a README for every module"; exit 0; }

"$ENGINE" build -q -t "$image" --build-arg BASE="$BASE" -f "$here/ejabberd-alone/Containerfile" "$here/ejabberd-alone" >/dev/null
trap '"$ENGINE" rm -fv "$name" "$name-pg" >/dev/null 2>&1 || true' EXIT
for storage in $STORAGE; do
    net=()
    if [ "$storage" = postgresql ]; then
        "$ENGINE" run -d --name "$name-pg" -e POSTGRES_PASSWORD=alone docker.io/library/postgres:17-alpine -c fsync=off >/dev/null
        for _ in $(seq 60); do
            "$ENGINE" exec "$name-pg" pg_isready -h 127.0.0.1 -U postgres >/dev/null 2>&1 && break; sleep 1
        done
        "$ENGINE" exec "$name-pg" sh -c 'for d in $(seq 20); do echo "create database alone$d;"; done | psql -q -U postgres'
        net=(--network "container:$name-pg")
    fi
    "$ENGINE" run --rm --name "$name" ${net[@]+"${net[@]}"} -e "KEEP=${KEEP:-}" \
        -v "$modules:/modules:ro,z" -v "$here:/tests:ro,z" "$image" python3 /tests/ejabberd-alone/alone.py "$storage" "$@" || bad=1
done
[ $bad = 0 ] || { echo "FAILED, see above" >&2; exit 1; }
echo "ok: every module of ours by itself, on $BASE"
