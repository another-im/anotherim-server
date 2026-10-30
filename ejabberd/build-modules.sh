#!/bin/sh
# Compiles ejabberd/modules/* and the ejabberd files ejabberd/patches/
# change with the release's own erl and runs their
# eunit suites under cover (at least 99 % of each module's lines; the
# runner is test_runner.erl, beside this script). The Dockerfile's build
# stage runs it; the modules are in /build/<name>, OTP's eunit in
# /build/otp-lib. Writes /build/out (the image's beams).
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

modules="/build/mod_apush/src/mod_apush.erl /build/mod_apush/src/mod_apush_muc.erl /build/mod_s3_upload/src/mod_s3_upload.erl /build/mod_component_iq/src/mod_component_iq.erl /build/mod_schedule/src/mod_schedule.erl /build/mod_schedule/src/mod_schedule_mnesia.erl /build/mod_schedule/src/mod_schedule_sql.erl /build/mod_client_access/src/mod_client_access.erl"
# shellcheck disable=SC2086
compile /build/out "" $modules
# ejabberd's own files ejabberd/patches/ change (the Dockerfile patched them
# into /build/patched): into the image's beams, and over the release's own
# here too, so the suites below run on the ejabberd the image carries
compile /build/out "" /build/patched/*.erl
for f in /build/patched/*.erl; do
    m=$(basename "$f" .erl)
    cp "/build/out/$m.beam" "$ebin/$m.beam"
done
# again with TEST (the modules' internals exported), the suites and the
# runner; each suite's ejabberd configuration beside its beam
# shellcheck disable=SC2086
compile /build/testbeam "{d, 'TEST'}" $modules /build/test_runner.erl \
    /build/mod_*/test/*.erl /build/patches/test/*.erl
cp /build/mod_*/test/*.yml /build/patches/test/*.yml /build/testbeam/
run -pa /build/testbeam \
    -eval "test_runner:run([mod_apush_tests, mod_s3_upload_tests, mod_component_iq_tests, mod_schedule_tests, mod_schedule_sql_tests, mod_client_access_tests, ejabberd_captcha_pow_tests], [{mod_apush, 99}, {mod_apush_muc, 99}, {mod_s3_upload, 99}, {mod_component_iq, 99}, {mod_schedule, 99}, {mod_schedule_mnesia, 99}, {mod_schedule_sql, 99}, {mod_client_access, 99}])."
