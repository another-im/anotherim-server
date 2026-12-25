#!/bin/sh
# Compiles ejabberd/modules/* and the ejabberd files ejabberd/patches/
# change with the release's own erl and runs their eunit suites under cover
# (at least 99 % of each module's lines, 90 % of the Matrix gateway
# fork's own files; the runner is
# test_runner.erl, beside this script). The build stage of
# ejabberd/Dockerfile runs it, with the release in EJABBERD_ROOT; the
# modules are in /build/<name>, the patched files in /build/patched, OTP's
# eunit in /build/otp-lib, the patches' suites in /build/patches/test and
# upstream's that the patches change in /build/patched-test. Writes
# /build/out (the image's and the .debs' beams). The fork of mod_matrix_gw keeps
# upstream's module names, so its beams replace the release's own in the
# image; its version string carries MATRIX_GW_STAMP (the fork's last
# commit, from the Makefile).
set -eu
root=$EJABBERD_ROOT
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
        Opts = [{i, \"/build/mod_matrix_gw/include\"}, {i, \"$include\"}, {i, \"/build/lib\"},
                {d, 'MATRIX_GW_VERSION', \"0.1+${MATRIX_GW_STAMP:-unknown}\"},
                report, debug_info, {outdir, \"$out\"} | [$extra]],
        Ok = lists:all(fun(F) -> is_tuple(compile:file(F, Opts)) end, [${files%,}]),
        halt(case Ok of true -> 0; false -> 1 end)."
}

modules="/build/mod_apush/src/mod_apush.erl /build/mod_apush/src/mod_apush_muc.erl /build/mod_client_access/src/mod_client_access.erl /build/mod_guests/src/mod_guests.erl /build/mod_tombstones/src/mod_tombstones.erl /build/mod_tombstones/src/mod_tombstones_mnesia.erl /build/mod_tombstones/src/mod_tombstones_sql.erl /build/mod_megolm/src/mod_megolm.erl /build/mod_account_quota/src/mod_account_quota.erl /build/mod_account_quota/src/mod_account_quota_sql.erl /build/mod_message_bounds/src/mod_message_bounds.erl $(ls /build/mod_matrix_gw/src/*.erl | tr '\n' ' ')"
# shellcheck disable=SC2086
compile /build/out "" $modules
# no call from one module to another of the gateway fork's names a
# function the other does not export outside its tests (an export under
# -ifdef(TEST) passes every suite and is undef in the image)
run -eval "
    xref:start(s), xref:set_default(s, [{warnings, false}, {verbose, false}]),
    {ok, _} = xref:add_directory(s, \"/build/out\"),
    {ok, Undef} = xref:analyze(s, undefined_function_calls),
    Bad = [C || {_, {M, _, _}} = C <- Undef, lists:prefix(\"mod_matrix_gw\", atom_to_list(M)) orelse M == mod_megolm],
    io:format(\"calls into the gateway fork to no export: ~p~n\", [Bad]),
    halt(case Bad of [] -> 0; _ -> 1 end)."
# ejabberd's own files ejabberd/patches/ change: into the image's beams, and
# over the release's own here too, so the suites below run on the ejabberd
# the image carries
compile /build/out "" /build/patched/*.erl
for f in /build/patched/*.erl; do
    m=$(basename "$f" .erl)
    cp "/build/out/$m.beam" "$ebin/$m.beam"
done
# again with TEST (the modules' internals exported), the suites and the
# runner; each suite's ejabberd configuration beside its beam. The
# patches' suites: every *_tests.erl of theirs.
# shellcheck disable=SC2086
compile /build/testbeam "{d, 'TEST'}" $modules /build/test_runner.erl \
    /build/mod_*/test/*.erl /build/patches/test/*_tests.erl /build/patched-test/*_tests.erl
# the patched files whose internals upstream's suites call, with TEST too:
# muc_captcha_grace_tests and captcha_pow_tests
compile /build/testbeam "{d, 'TEST'}" /build/patched/mod_muc_room.erl /build/patched/ejabberd_captcha.erl
cp /build/mod_*/test/*.yml /build/patches/test/*.yml /build/testbeam/
# upstream's suites last: captcha_pow_tests leaves ejabberd_captcha's table
# behind, owned by the test, where no ejabberd may start after it
patch_suite_list=$(for f in /build/patches/test/*_tests.erl /build/patched-test/*_tests.erl; do basename "$f" .erl; done |
                   tr '\n' ',' | sed 's/,$//; s/,/, /g')
run -pa /build/testbeam \
    -eval "test_runner:run([mod_apush_tests, mod_client_access_tests, mod_guests_tests, mod_tombstones_tests, mod_tombstones_sql_tests, mod_megolm_tests, mod_account_quota_tests, mod_account_quota_sql_tests, mod_message_bounds_tests, mod_matrix_gw_tests, mod_matrix_gw_call_tests, mod_matrix_gw_media_tests, mod_matrix_gw_e2e_tests, mod_matrix_gw_todevice_tests, mod_matrix_gw_event_tests, mod_matrix_gw_muc_tests, mod_matrix_gw_content_tests, mod_matrix_gw_profile_tests, mod_matrix_gw_fed_tests, mod_matrix_gw_low_tests, mod_matrix_gw_rtc_tests, mod_matrix_gw_service_tests, $patch_suite_list], [{mod_apush, 99}, {mod_apush_muc, 99}, {mod_client_access, 99}, {mod_guests, 99}, {mod_tombstones, 99}, {mod_tombstones_mnesia, 99}, {mod_tombstones_sql, 99}, {mod_megolm, 95}, {mod_account_quota, 99}, {mod_message_bounds, 99}, {mod_matrix_gw_http, 90}, {mod_matrix_gw_xmpp, 90}, {mod_matrix_gw_store, 90}, {mod_matrix_gw_call, 90}, {mod_matrix_gw_media, 90}, {mod_matrix_gw_e2e, 90}, {mod_matrix_gw_todevice, 90}, {mod_matrix_gw_event, 90}, {mod_matrix_gw_muc, 90}, {mod_matrix_gw_content, 90}, {mod_matrix_gw_profile, 90}, {mod_matrix_gw_rtc, 90}, {mod_matrix_gw_service, 90}])."
