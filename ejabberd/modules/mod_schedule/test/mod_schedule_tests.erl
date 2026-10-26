%%% mod_schedule with its default backend, Mnesia (mod_schedule_tests.hrl
%%% has the tests; mod_schedule_sql_tests runs them on SQL), and the
%%% backend's own cases: the claim, the reclaim and two nodes' worth of
%%% claims at once.
-module(mod_schedule_tests).

-define(BACKEND, mod_schedule_mnesia).
-include("mod_schedule_tests.hrl").

backend_options() ->
    ok.

%% The store failing under the core: a transaction that aborts.
store_down() ->
    ?assertEqual({error, x}, mod_schedule_mnesia:t(fun() -> mnesia:abort(x) end)).
