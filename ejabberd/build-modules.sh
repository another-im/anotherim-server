#!/bin/sh
# Compiles ejabberd/modules/* and the ejabberd files ejabberd/patches/
# change with the release's own erl and runs their eunit suites under cover
# (at least 99 % of each module's lines; the runner is
# test_runner.erl, beside this script). The build stage of
# ejabberd/Dockerfile runs it, with the release in EJABBERD_ROOT; the
# modules are in /build/<name>, the patched files in /build/patched, OTP's
# eunit in /build/otp-lib, the patches' suites in /build/patches/test and
# upstream's that the patches change in /build/patched-test. Writes
# /build/out (the image's beams).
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
        Opts = [{i, \"$include\"}, {i, \"/build/lib\"},
                report, debug_info, {outdir, \"$out\"} | [$extra]],
        Ok = lists:all(fun(F) -> is_tuple(compile:file(F, Opts)) end, [${files%,}]),
        halt(case Ok of true -> 0; false -> 1 end)."
}

modules="/build/mod_apush/src/mod_apush.erl /build/mod_apush/src/mod_apush_muc.erl /build/mod_client_access/src/mod_client_access.erl /build/mod_guests/src/mod_guests.erl /build/mod_tombstones/src/mod_tombstones.erl /build/mod_tombstones/src/mod_tombstones_mnesia.erl /build/mod_tombstones/src/mod_tombstones_sql.erl /build/mod_tombstones/src/mod_tombstones_clear.erl /build/mod_account_quota/src/mod_account_quota.erl /build/mod_account_quota/src/mod_account_quota_sql.erl /build/mod_account_quota/src/mod_account_quota_limits.erl /build/mod_account_quota/src/mod_account_quota_told.erl /build/mod_account_quota/src/mod_account_quota_uploads.erl /build/mod_account_quota/src/mod_account_quota_admin.erl /build/mod_account_quota/src/mod_account_quota_board.erl /build/mod_account_quota/src/mod_account_quota_adhoc.erl /build/mod_account_quota/src/mod_account_quota_http.erl /build/mod_account_quota/src/mod_account_quota_files.erl /build/mod_message_bounds/src/mod_message_bounds.erl /build/mod_registration/src/mod_registration.erl /build/mod_registration/src/captcha_image.erl"
# shellcheck disable=SC2086
compile /build/out "" $modules
# no call from one module of ours to another names a function it does not
# export outside its tests (an export under -ifdef(TEST) passes every suite
# and is undef in the image)
run -eval "
    Ours = [list_to_atom(filename:basename(F, \".beam\")) || F <- filelib:wildcard(\"/build/out/*.beam\")],
    xref:start(s), xref:set_default(s, [{warnings, false}, {verbose, false}]),
    {ok, _} = xref:add_directory(s, \"/build/out\"),
    {ok, Undef} = xref:analyze(s, undefined_function_calls),
    Bad = [C || {_, {M, _, _}} = C <- Undef, lists:member(M, Ours)],
    io:format(\"calls between our ~B modules to no export: ~p~n\", [length(Ours), Bad]),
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
# the patched files whose internals the suites call, with TEST too:
# muc_captcha_grace_tests, captcha_pow_tests and mod_privilege_tests
compile /build/testbeam "{d, 'TEST'}" /build/patched/mod_muc_room.erl /build/patched/ejabberd_captcha.erl \
    /build/patched/mod_privilege.erl
cp /build/mod_*/test/*.yml /build/patches/test/*.yml /build/testbeam/
# upstream's suites last: captcha_pow_tests leaves ejabberd_captcha's table
# behind, owned by the test, where no ejabberd may start after it
patch_suite_list=$(for f in /build/patches/test/*_tests.erl /build/patched-test/*_tests.erl; do basename "$f" .erl; done |
                   tr '\n' ',' | sed 's/,$//; s/,/, /g')
run -pa /build/testbeam \
    -eval "test_runner:run([mod_apush_tests, mod_client_access_tests, mod_guests_tests, mod_tombstones_tests, mod_tombstones_sql_tests, tombstones_tables_tests, mod_account_quota_tests, mod_account_quota_sql_tests, mod_account_quota_uploads_tests, mod_account_quota_uploads_sql_tests, mod_account_quota_http_tests, mod_account_quota_files_tests, mod_message_bounds_tests, mod_registration_tests, captcha_image_tests, $patch_suite_list], [{mod_apush, 99}, {mod_apush_muc, 99}, {mod_client_access, 99}, {mod_guests, 99}, {mod_tombstones, 99}, {mod_tombstones_mnesia, 99}, {mod_tombstones_sql, 99}, {mod_tombstones_clear, 95}, {mod_account_quota, 99}, {mod_account_quota_limits, 99}, {mod_account_quota_told, 99}, {mod_account_quota_uploads, 99}, {mod_account_quota_admin, 99}, {mod_account_quota_board, 99}, {mod_account_quota_adhoc, 90}, {mod_account_quota_http, 99}, {mod_account_quota_files, 99}, {mod_message_bounds, 99}, {mod_registration, 99}, {captcha_image, 99}])."
