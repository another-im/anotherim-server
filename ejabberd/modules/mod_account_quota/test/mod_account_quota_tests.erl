%%% mod_account_quota with mod_pubsub on Mnesia and no mod_mam
%%% (mod_account_quota_tests.hrl has the tests; mod_account_quota_sql_tests
%%% runs them with PEP and the archive on SQL).
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_account_quota_tests).

-include("mod_account_quota_tests.hrl").

store_down() ->
    ok.

%% No archive on SQL: nothing to measure, nothing trimmed.
mam() ->
    ?assertNot(mod_account_quota_sql:available(?HOST)),
    ?assertEqual({ok, 0, 0, 0}, ?M:cleanup_host(?HOST)),
    ?assertEqual({ok, 0, 0}, ?M:cleanup_account(<<"lea">>, ?HOST)),
    ?assertEqual({ok, <<"0 accounts trimmed: 0 archived messages (0 bytes) deleted">>},
		 ?M:account_quota_cleanup()).

mam_down() ->
    ok.
