#!/bin/sh
# Compiles ejabberd_modules/* with the release's own erl and runs their
# eunit suites, mod_apush's under cover (at least 99 % of its lines).
# The Dockerfile's build stage runs it; the modules are in /build/<name>,
# OTP's eunit in /build/otp-lib. Writes /build/out (the image's beams).
set -eu
root=/opt/ejabberd-26.09
ebin=$(find "$root/lib" -mindepth 1 -maxdepth 1 -type d -name 'ejabberd-*' -print -quit)/ebin
include=$(dirname "$ebin")/include
erl=$(find "$root" -path '*/bin/erl' -type f -print -quit)
boot=$(find "$root/releases" -name start_clean.boot -type f -print -quit)
boot=${boot%.boot}
eunit=$(ls -d /build/otp-lib/eunit-* | head -1)
mkdir -p /build/lib /build/out /build/testbeam
ln -sfn "$eunit" /build/lib/eunit

run() {
    (cd "$root/bin" && "$erl" -boot "$boot" -boot_var RELEASE_LIB ../lib -noshell \
        -pa "$root"/lib/*/ebin -pa /build/lib/eunit/ebin "$@")
}

# compile OUTDIR EXTRA-OPTIONS FILE...
compile() {
    out=$1 extra=$2
    shift 2
    files=$(printf '"%s",' "$@")
    run -eval "
        Opts = [{i, \"$include\"}, {i, \"/build/lib\"}, report, debug_info, {outdir, \"$out\"} | [$extra]],
        Ok = lists:all(fun(F) -> is_tuple(compile:file(F, Opts)) end, [${files%,}]),
        halt(case Ok of true -> 0; false -> 1 end)."
}

modules="/build/mod_apush/src/mod_apush.erl /build/mod_carboncopy_self/src/mod_carboncopy_self.erl"
# shellcheck disable=SC2086
compile /build/out "" $modules
# again with TEST (mod_apush's internals exported), and the suites
# shellcheck disable=SC2086
compile /build/testbeam "{d, 'TEST'}" $modules /build/mod_apush/test/*.erl /build/mod_carboncopy_self/test/*.erl
cp /build/mod_apush/test/ejabberd_test.yml /build/testbeam/
run -pa /build/testbeam \
    -eval "apush_test_runner:run([mod_apush_tests, mod_carboncopy_self_tests], [{mod_apush, 99}])."
