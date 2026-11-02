#!/bin/sh
# Compiles ejabberd/modules/* with the release's own erl and runs their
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

modules="/build/mod_apush/src/mod_apush.erl /build/mod_apush/src/mod_apush_muc.erl /build/mod_s3_upload/src/mod_s3_upload.erl /build/mod_component_iq/src/mod_component_iq.erl /build/mod_schedule/src/mod_schedule.erl /build/mod_schedule/src/mod_schedule_mnesia.erl /build/mod_schedule/src/mod_schedule_sql.erl /build/mod_client_access/src/mod_client_access.erl /build/mod_sip/src/mod_sip.erl /build/mod_sip/src/mod_sip_opt.erl /build/mod_sip/src/mod_sip_proxy.erl"
# {d, 'SIP'}: mod_sip, which replaces the release's own, compiled with SIP
# support as the release's is; the other modules do not look at it.
# shellcheck disable=SC2086
compile /build/out "{d, 'SIP'}" $modules
# again with TEST (the modules' internals exported), the suites and the
# runner; each suite's ejabberd configuration beside its beam. mod_sip_proxy
# is the release's with two changes (ejabberd/modules/mod_sip): those are
# covered whole, the rest of the file (transaction timeouts, a caller's
# CANCEL, a branch's transport error after it was sent) only as far as a
# dialog, a fork and a refused relay take it, so its bar is 84 %.
# shellcheck disable=SC2086
compile /build/testbeam "{d, 'TEST'}, {d, 'SIP'}" $modules /build/test_runner.erl \
    /build/mod_*/test/*.erl
cp /build/mod_*/test/*.yml /build/testbeam/
run -pa /build/testbeam \
    -eval "test_runner:run([mod_apush_tests, mod_s3_upload_tests, mod_component_iq_tests, mod_schedule_tests, mod_schedule_sql_tests, mod_client_access_tests, mod_sip_tests], [{mod_apush, 99}, {mod_apush_muc, 99}, {mod_s3_upload, 99}, {mod_component_iq, 99}, {mod_schedule, 99}, {mod_schedule_mnesia, 99}, {mod_schedule_sql, 99}, {mod_client_access, 99}, {mod_sip, 99}, {mod_sip_opt, 99}, {mod_sip_proxy, 84}])."
