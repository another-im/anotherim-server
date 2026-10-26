%%% mod_schedule with db_type sql on SQLite: mod_schedule_tests.hrl's tests,
%%% and the SQL backend's own cases.
-module(mod_schedule_sql_tests).

-define(BACKEND, mod_schedule_sql).
-define(SCHEDULE_SQL, true).
-include("mod_schedule_tests.hrl").

backend_options() ->
    ?assertEqual(ok, mod_schedule_sql:init(?HOST, #{})),		% again: nothing to do
    ?assertMatch({error, _}, mod_schedule_sql:init(<<"nohost.example">>, #{})),
    ?assertEqual([], mod_schedule_sql:ddl(mysql)).

%% The store failing under the core: the table gone for a moment.
store_down() ->
    {updated, _} = sql(<<"alter table schedule rename to schedule_away">>),
    try
	Lang = ?LANG,
	?assertThrow({error, #stanza_error{reason = 'internal-server-error'}},
		     mod_schedule:find(<<"ann">>, ?HOST, <<"x">>, Lang)),
	?assertEqual({'internal-server-error', []}, err(ask(get, sel(<<"list">>, [], [])))),
	?assertEqual({'internal-server-error', []}, err(submit(?BOB, 60, <<"x">>))),
	?assertMatch({error, _}, mod_schedule_sql:insert(?HOST, #{id => <<"i">>, user => <<"ann">>, peer => ?BOB,
								  msgid => <<"m">>, at => 0, silent => false,
								  xml => <<"<message/>">>, created => 0})),
	?assertMatch({error, _}, mod_schedule_sql:remove_user(<<"ann">>, ?HOST)),
	?assertMatch({error, _}, mod_schedule_sql:due(?HOST, 0, 0, 1)),
	?assertMatch({error, _}, mod_schedule_sql:released(<<"ann">>, ?HOST, <<"m">>, 0)),
	?assertMatch({error, _}, mod_schedule_sql:delete(<<"ann">>, ?HOST, <<"i">>)),
	?assertEqual(none, mod_schedule_sql:next_wake(?HOST, 0)),
	?assertEqual(false, mod_schedule_sql:claim(<<"ann">>, ?HOST, <<"i">>, 0, 0)),
	?assertEqual(ok, mod_schedule:release_due(?HOST)),
	Pkt = #message{type = error, id = <<"m">>, from = j(?BOB), to = j(?ANN)},
	?assertEqual(Pkt, mod_schedule:sm_receive_packet(Pkt))
    after
	{updated, _} = sql(<<"alter table schedule_away rename to schedule">>)
    end.
