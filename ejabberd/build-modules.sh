#!/bin/sh
# Compiles ejabberd/modules/* and the ejabberd files ejabberd/patches/
# change with the release's own erl and runs their eunit suites under cover
# (at least 99 % of each module's lines, all of them for mod_asip's pure
# translators, 90 % of the Matrix gateway fork's own files; the runner is
# test_runner.erl, beside this script). The build stages of
# ejabberd/Dockerfile (the image: upstream's master, built from patched
# source) and ejabberd/deb.Dockerfile (the .debs: ProcessOne's 26.09, whose
# patched files /build/patched* hold) run it, with the release in
# EJABBERD_ROOT; the modules are in /build/<name>, OTP's eunit in
# /build/otp-lib, the patches' suites in /build/patches/test (and
# /build/patched-test, /build/upstream-test: those of a patch's own and
# upstream's). Writes /build/out (the image's beams). The fork of mod_matrix_gw keeps
# upstream's module names, so its beams replace the release's own in the
# image; its version string carries MATRIX_GW_STAMP (the fork's last
# commit, from the Makefile).
set -eu
root=${EJABBERD_ROOT:-/opt/ejabberd-26.09}
ebin=$(find "$root/lib" -mindepth 1 -maxdepth 1 -type d -name 'ejabberd-*' -print -quit)/ebin
include=$(dirname "$ebin")/include
xmpp_ebin=$(find "$root/lib" -mindepth 1 -maxdepth 1 -type d -name 'xmpp-*' -print -quit)/ebin
erl=$(find "$root" -path '*/bin/erl' -type f -print -quit)
boot=$(find "$root/releases" -name start_clean.boot -type f -print -quit)
boot=${boot%.boot}
eunit=$(ls -d /build/otp-lib/eunit-* | head -1)
mkdir -p /build/lib /build/out /build/out-xmpp /build/testbeam
ln -sfn "$eunit" /build/lib/eunit
# the headers ejabberd/patches/ change (the Dockerfile patched them into
# /build/patched-include) over the release's own, before anything is
# compiled: our modules that include one (mod_apush_muc reads a room's
# #state{}) are built against the record the patched mod_muc_room keeps
# (none on master, whose release is built from the patched source)
# files PATTERN...: those that exist
files() { for f in "$@"; do [ -e "$f" ] && printf '%s\n' "$f"; done; return 0; }
for h in $(files /build/patched-include/*.hrl); do cp "$h" "$include/"; done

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

modules="/build/mod_apush/src/mod_apush.erl /build/mod_apush/src/mod_apush_muc.erl /build/mod_s3_upload/src/mod_s3_upload.erl /build/mod_component_iq/src/mod_component_iq.erl /build/mod_schedule/src/mod_schedule.erl /build/mod_schedule/src/mod_schedule_mnesia.erl /build/mod_schedule/src/mod_schedule_sql.erl /build/mod_client_access/src/mod_client_access.erl /build/mod_guests/src/mod_guests.erl /build/mod_tombstones/src/mod_tombstones.erl /build/mod_tombstones/src/mod_tombstones_mnesia.erl /build/mod_tombstones/src/mod_tombstones_sql.erl /build/mod_megolm/src/mod_megolm.erl /build/mod_pep_quota/src/mod_pep_quota.erl $(ls /build/mod_asip/src/*.erl | tr '\n' ' ') $(ls /build/mod_matrix_gw/src/*.erl | tr '\n' ' ')"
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
# ejabberd's own files ejabberd/patches/ change, and the release's files
# that include a header they change (the Dockerfile copied both, patched,
# into /build/patched): into the image's beams, and over the release's own
# here too, so the suites below run on the ejabberd the image carries
patched=$(files /build/patched/*.erl)
if [ -n "$patched" ]; then
    # shellcheck disable=SC2086
    compile /build/out "" $patched
    for f in $patched; do
        m=$(basename "$f" .erl)
        cp "/build/out/$m.beam" "$ebin/$m.beam"
    done
fi
# the xmpp library's files the xmpp-*.patch change (the Dockerfile copied
# them, patched, into /build/patched-xmpp): built with the library's own
# headers into /build/out-xmpp, and over the release's own here too
patched_xmpp=$(files /build/patched-xmpp/*.erl)
if [ -n "$patched_xmpp" ]; then
    # shellcheck disable=SC2086
    compile /build/out-xmpp "{i, \"$(dirname "$xmpp_ebin")/include\"}" $patched_xmpp
    for f in $patched_xmpp; do
        m=$(basename "$f" .erl)
        cp "/build/out-xmpp/$m.beam" "$xmpp_ebin/$m.beam"
    done
fi
# again with TEST (the modules' internals exported), the suites and the
# runner; each suite's ejabberd configuration beside its beam. The
# patches' suites: every *_tests.erl of theirs.
patch_suites=$(files /build/patches/test/*_tests.erl /build/patched-test/*_tests.erl /build/upstream-test/*_tests.erl)
# shellcheck disable=SC2086
compile /build/testbeam "{d, 'TEST'}" $modules /build/test_runner.erl \
    /build/mod_*/test/*.erl $patch_suites
# the release's files whose internals the suites call, with TEST too:
# mod_muc_room's grace period for muc_captcha_grace_tests
# (ejabberd-muc-captcha-grace.patch's on 26.09), and on master those beside
# upstream's suites (mod_muc_room, ejabberd_captcha for captcha_pow_tests)
# shellcheck disable=SC2046
compile /build/testbeam "{d, 'TEST'}" $(files /build/patched/mod_muc_room.erl /build/upstream-test/*.erl | grep -v '_tests\.erl$')
cp /build/mod_*/test/*.yml /build/patches/test/*.yml /build/testbeam/
# mod_asip's SDP fixtures (a browser's offer, FreeSWITCH's) beside its suites
rm -rf /build/testbeam/asip-fixtures
cp -R /build/mod_asip/test/fixtures /build/testbeam/asip-fixtures
# mod_asip's modules each at its line: the pure translators at 100, the
# rest at the 99 of every module here
asip_covered=$(for f in /build/mod_asip/src/*.erl; do
    m=$(basename "$f" .erl)
    case $m in
        mod_asip_sdp|mod_asip_jingle) printf '{%s, 100},' "$m" ;;
        *) printf '{%s, 99},' "$m" ;;
    esac
done)
asip_covered=${asip_covered%,}
# upstream's suites last: captcha_pow_tests leaves ejabberd_captcha's table
# behind, owned by the test, where no ejabberd may start after it
patch_suite_list=$( (for f in $patch_suites; do case $f in /build/upstream-test/*) ;; *) basename "$f" .erl ;; esac; done | sort
                     for f in $patch_suites; do case $f in /build/upstream-test/*) basename "$f" .erl ;; esac; done | sort) |
                   tr '\n' ',' | sed 's/,$//; s/,/, /g')
run -pa /build/testbeam \
    -eval "test_runner:run([mod_apush_tests, mod_s3_upload_tests, mod_component_iq_tests, mod_schedule_tests, mod_schedule_sql_tests, mod_client_access_tests, mod_guests_tests, mod_tombstones_tests, mod_tombstones_sql_tests, mod_megolm_tests, mod_pep_quota_tests, mod_pep_quota_sql_tests, mod_asip_tests, mod_asip_call_tests, mod_asip_sdp_tests, mod_asip_jingle_tests, mod_matrix_gw_tests, mod_matrix_gw_call_tests, mod_matrix_gw_media_tests, mod_matrix_gw_e2e_tests, mod_matrix_gw_todevice_tests, mod_matrix_gw_event_tests, mod_matrix_gw_muc_tests, mod_matrix_gw_content_tests, mod_matrix_gw_profile_tests, mod_matrix_gw_fed_tests, mod_matrix_gw_low_tests, mod_matrix_gw_rtc_tests, mod_matrix_gw_service_tests, $patch_suite_list], [{mod_apush, 99}, {mod_apush_muc, 99}, {mod_s3_upload, 99}, {mod_component_iq, 99}, {mod_schedule, 99}, {mod_schedule_mnesia, 99}, {mod_schedule_sql, 99}, {mod_client_access, 99}, {mod_guests, 99}, {mod_tombstones, 99}, {mod_tombstones_mnesia, 99}, {mod_tombstones_sql, 99}, {mod_megolm, 95}, {mod_pep_quota, 99}, $asip_covered, {mod_matrix_gw_http, 90}, {mod_matrix_gw_xmpp, 90}, {mod_matrix_gw_store, 90}, {mod_matrix_gw_call, 90}, {mod_matrix_gw_media, 90}, {mod_matrix_gw_e2e, 90}, {mod_matrix_gw_todevice, 90}, {mod_matrix_gw_event, 90}, {mod_matrix_gw_muc, 90}, {mod_matrix_gw_content, 90}, {mod_matrix_gw_profile, 90}, {mod_matrix_gw_rtc, 90}, {mod_matrix_gw_service, 90}])."
