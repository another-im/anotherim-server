%%% mod_pep_quota with mod_pubsub on SQL (SQLite): mod_pep_quota_tests.hrl's
%%% tests, the rebuild reading the SQL node plugins.
-module(mod_pep_quota_sql_tests).

-include("mod_pep_quota_tests.hrl").

%% The pubsub tables gone for a moment: the rebuild cannot read the
%% account's nodes and says so; the ledger is left as it was.
store_down() ->
    U = <<"ivy">>,
    ?assertEqual(result, publish(U, <<"n1">>, <<"a">>, el(100))),
    Before = mod_pep_quota:ledger(U, ?HOST),
    {updated, _} = ejabberd_sql:sql_query(?HOST, [<<"alter table pubsub_node rename to pubsub_node_away">>]),
    try
	?assertEqual(error, mod_pep_quota:rebuild({U, ?HOST}, 0))
    after
	{updated, _} = ejabberd_sql:sql_query(?HOST, [<<"alter table pubsub_node_away rename to pubsub_node">>])
    end,
    ?assertEqual(Before, mod_pep_quota:ledger(U, ?HOST)).
