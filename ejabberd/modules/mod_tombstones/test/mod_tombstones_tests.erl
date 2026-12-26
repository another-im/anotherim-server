%%% mod_tombstones with its default backend, Mnesia (mod_tombstones_tests.hrl
%%% has the tests; mod_tombstones_sql_tests runs them on SQL).
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_tombstones_tests).

-define(BACKEND, mod_tombstones_mnesia).
-include("mod_tombstones_tests.hrl").

backend_options() ->
    ?assertEqual(ok, mod_tombstones_mnesia:init(?HOST, #{})).	% again: nothing to do

store_down() ->
    ok.
