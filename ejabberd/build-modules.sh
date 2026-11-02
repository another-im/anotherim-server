#!/bin/sh
# Compiles ejabberd/modules/* with the release's own erl and runs their
# eunit suites under cover (at least 99 % of each module's lines, all of
# them for mod_asip's pure translators; the runner is test_runner.erl,
# beside this script). The Dockerfile's build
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

modules="/build/mod_apush/src/mod_apush.erl /build/mod_apush/src/mod_apush_muc.erl /build/mod_s3_upload/src/mod_s3_upload.erl /build/mod_component_iq/src/mod_component_iq.erl /build/mod_schedule/src/mod_schedule.erl /build/mod_schedule/src/mod_schedule_mnesia.erl /build/mod_schedule/src/mod_schedule_sql.erl /build/mod_client_access/src/mod_client_access.erl $(ls /build/mod_asip/src/*.erl | tr '\n' ' ')"
# shellcheck disable=SC2086
compile /build/out "" $modules
# again with TEST (the modules' internals exported), the suites and the
# runner; each suite's ejabberd configuration beside its beam
# shellcheck disable=SC2086
compile /build/testbeam "{d, 'TEST'}" $modules /build/test_runner.erl \
    /build/mod_*/test/*.erl
cp /build/mod_*/test/*.yml /build/testbeam/
# mod_asip's SDP fixtures (a browser's offer, FreeSWITCH's) beside its suites
rm -rf /build/testbeam/asip-fixtures
cp -R /build/mod_asip/test/fixtures /build/testbeam/asip-fixtures
# mod_asip's modules each at its line: the pure translators at 100,
# mod_asip_call below 99 (ejabberd/modules/mod_asip/README.md says why)
asip_covered=$(for f in /build/mod_asip/src/*.erl; do
    m=$(basename "$f" .erl)
    case $m in
        mod_asip_call) printf '{%s, 95},' "$m" ;;
        mod_asip_sdp|mod_asip_jingle) printf '{%s, 100},' "$m" ;;
        *) printf '{%s, 99},' "$m" ;;
    esac
done)
asip_covered=${asip_covered%,}
run -pa /build/testbeam \
    -eval "test_runner:run([mod_apush_tests, mod_s3_upload_tests, mod_component_iq_tests, mod_schedule_tests, mod_schedule_sql_tests, mod_client_access_tests, mod_asip_tests, mod_asip_call_tests, mod_asip_sdp_tests, mod_asip_jingle_tests], [{mod_apush, 99}, {mod_apush_muc, 99}, {mod_s3_upload, 99}, {mod_component_iq, 99}, {mod_schedule, 99}, {mod_schedule_mnesia, 99}, {mod_schedule_sql, 99}, {mod_client_access, 99}, $asip_covered])."
