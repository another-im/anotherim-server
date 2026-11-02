#!/usr/bin/env bash
# beams.sh OUTDIR -- mod_asip's six modules compiled with ejabberd 26.09's
# own erl into OUTDIR, for the SIP lane (tests/sip/sip.sh), which copies
# them into the rig's stock ejabberd 26.09 container. The compiler is the
# release in ejabberd/Dockerfile's `base` stage (cached after the first
# build; no eunit, no other module): the same erl as `make image`'s, so the
# lane runs the beams the image and the .deb would carry.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
out=${1:?usage: beams.sh OUTDIR}
ENGINE=${ENGINE:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}
tag=anotherim-server-base:local
mkdir -p "$out"
out=$(cd "$out" && pwd)
"$ENGINE" build -q --target base -t "$tag" -f "$root/ejabberd/Dockerfile" "$root" >/dev/null
"$ENGINE" run --rm --user "$(id -u):$(id -g)" --userns=keep-id \
    -e LANG=C.UTF-8 -v "$root/ejabberd/modules/mod_asip/src:/src:ro" -v "$out:/out" --entrypoint sh "$tag" -euc '
root=/opt/ejabberd-26.09
ebin=$(find "$root/lib" -mindepth 1 -maxdepth 1 -type d -name "ejabberd-*" -print -quit)/ebin
erl=$(find "$root" -path "*/bin/erl" -type f -print -quit)
boot=$(find "$root/releases" -name start_clean.boot -type f -print -quit)
cd "$root/bin"
"$erl" -boot "${boot%.boot}" -boot_var RELEASE_LIB ../lib -noshell -pa "$root"/lib/*/ebin -eval "
    Opts = [{i, \"$(dirname "$ebin")/include\"}, report, debug_info, {outdir, \"/out\"}],
    Ok = lists:all(fun(F) -> is_tuple(compile:file(F, Opts)) end, filelib:wildcard(\"/src/*.erl\")),
    halt(case Ok of true -> 0; false -> 1 end)."'
ls "$out"/mod_asip*.beam >/dev/null
