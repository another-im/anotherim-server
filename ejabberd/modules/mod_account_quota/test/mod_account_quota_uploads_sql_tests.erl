%%% The files' quota and own limits with the limits and the archive on SQL
%%% (SQLite): mod_account_quota_uploads_tests.hrl's tests, the archive
%%% trimmed to an account's own limit, and the tables failing.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_account_quota_uploads_sql_tests).

-include("mod_account_quota_uploads_tests.hrl").

sql(Q) ->
    ejabberd_sql:sql_query(?HOST, [iolist_to_binary(Q)]).

ddl_test() ->
    [<<"CREATE TABLE", _/binary>>, One | _] = ?L:ddl(false),
    ?assertMatch({_, _}, binary:match(One, <<"(username, what)">>)),
    [_, Many | _] = ?L:ddl(true),
    ?assertMatch({_, _}, binary:match(Many, <<"(server_host, username, what)">>)).

archive(U, Rows) ->
    [{updated, 1} = sql(["insert into archive (username, server_host, timestamp, peer, bare_peer, xml, txt, kind,"
			 " nick, origin_id) values ('", U, "', '", ?HOST, "', ", integer_to_binary(TS),
			 ", 'p@example.com', 'p@example.com', '", binary:copy(<<"x">>, N), "', '', 'chat', '', '')"])
     || {TS, N} <- Rows].

mam(U) ->
    {ok, B} = mod_account_quota_sql:mam_bytes(?HOST, U),
    B.

%% ann has more than the option's 2000, joe less; each by an own limit.
trimmed() ->
    provider(),
    [archive(U, [{TS, 1000} || TS <- lists:seq(1, 5)]) || U <- [<<"ann">>, <<"bob">>, <<"joe">>]],
    ok = ?L:set(messages, <<"ann">>, ?HOST, 4000),
    ok = ?L:set(messages, <<"bob">>, ?HOST, infinity),
    ?assertEqual({ok, 2, 1 + 3, 4000}, ?M:cleanup_host(?HOST)),
    ?assertEqual([4000, 5000, 2000], [mam(U) || U <- [<<"ann">>, <<"bob">>, <<"joe">>]]),
    %% one that got its first own limit while a run was going on
    archive(<<"joe">>, [{TS, 1000} || TS <- lists:seq(11, 15)]),
    ok = ?L:set(messages, <<"joe">>, ?HOST, infinity),
    ?assertEqual({0, 0, 0}, ?M:account(?HOST, <<"joe">>, 7000, false, {0, 0, 0})),
    ?assertEqual(7000, mam(<<"joe">>)),
    ok = ?L:reset(messages, <<"joe">>, ?HOST),
    ?assertEqual({ok, 1, 5, 5000}, ?M:cleanup_host(?HOST)),
    %% an account by itself
    ok = ?L:set(messages, <<"ann">>, ?HOST, 3000),
    ?assertEqual({ok, 1, 1000}, ?M:cleanup_account(<<"ann">>, ?HOST)),
    ?assertEqual({ok, 0, 0}, ?M:cleanup_account(<<"bob">>, ?HOST)),
    [ok = ?L:reset(messages, U, ?HOST) || U <- [<<"ann">>, <<"bob">>]].

%% The provider's word, by the ad-hoc command: the component it is for sets a
%% limit; for everybody else there is no such command, and no list has it.
provider() ->
    To = jid:make(?HOST),
    Node = <<"api-commands/account_quota_set">>,
    Ask = fun(From, X) ->
		  ejabberd_hooks:run_fold(adhoc_local_commands, ?HOST, empty,
					  [jid:decode(From), To, #adhoc_command{node = Node, action = execute, sid = <<"1">>, xdata = X}])
	  end,
    Set = fun(From, U, What, Limit) ->
		  Ask(From, #xdata{type = submit, fields = [#xdata_field{var = V, values = [B]}
							     || {V, B} <- [{<<"user">>, U}, {<<"what">>, What}, {<<"limit">>, Limit}, {<<"confirm">>, <<"no">>}]]})
	  end,
    SSO = <<"sso.example.com">>,
    #adhoc_command{status = executing, xdata = #xdata{fields = F}} = Ask(SSO, undefined),
    ?assertEqual([<<"user">>, <<"what">>, <<"limit">>, <<"confirm">>], [V || #xdata_field{var = V} <- F]),
    [begin
	 ?assertEqual(empty, Ask(From, undefined)),
	 ?assertEqual(empty, Set(From, <<"kim">>, <<"files">>, <<"9G">>))
     end || From <- [<<"kim@example.com/x">>, <<"admin@example.com/x">>, <<"kim@sso.example.com">>, <<"sso.example.com/x">>,
		     <<"telegram.example.com">>, <<"example.com">>, <<"sso.example.com.evil.example">>]],
    ?assertEqual(none, ?L:own(uploads, <<"kim">>, ?HOST)),
    ?assertMatch(#adhoc_command{status = completed}, Set(SSO, <<"kim">>, <<"files">>, <<"5G">>)),
    ?assertEqual({ok, 5 bsl 30}, ?L:own(uploads, <<"kim">>, ?HOST)),
    ?assertMatch(#adhoc_command{status = completed}, Set(SSO, <<"kim">>, <<"files">>, <<"unlimited">>)),
    ?assertEqual({ok, infinity}, ?L:own(uploads, <<"kim">>, ?HOST)),
    ?assertMatch({error, #stanza_error{reason = 'bad-request'}}, Set(SSO, <<"kim">>, <<"files">>, <<"lots">>)),
    ?assertMatch({error, #stanza_error{reason = 'item-not-found'}}, Set(SSO, <<"nobody">>, <<"files">>, <<"5G">>)),
    ?assertMatch(#adhoc_command{status = canceled},
		 ejabberd_hooks:run_fold(adhoc_local_commands, ?HOST, empty,
					 [jid:decode(SSO), To, #adhoc_command{node = Node, action = cancel, sid = <<"1">>}])),
    %% another command is somebody else's to answer
    ?assertEqual(empty, ejabberd_hooks:run_fold(adhoc_local_commands, ?HOST, empty,
						[jid:decode(SSO), To, #adhoc_command{node = <<"another">>, action = execute, sid = <<"1">>}])),
    archive(<<"kim">>, [{TS, 1048576} || TS <- [1, 2]]),
    ?assertMatch({error, #stanza_error{reason = conflict}}, Set(SSO, <<"kim">>, <<"messages">>, <<"1M">>)),
    ?assertEqual(none, ?L:own(messages, <<"kim">>, ?HOST)),
    ?assertMatch({error, #stanza_error{reason = 'bad-request'}}, Ask(SSO, #xdata{type = submit, fields = []})),
    Nodes = [N || #disco_item{node = N} <- case ejabberd_hooks:run_fold(adhoc_local_items, ?HOST, empty, [jid:decode(SSO), To, <<"en">>]) of
						{result, L} -> L; _ -> [] end],
    ?assertEqual([], [N || N <- Nodes, N == Node]),
    {updated, _} = sql(<<"delete from archive where username = 'kim'">>),
    ok = ?L:reset(uploads, <<"kim">>, ?HOST).

%% An archive that cannot be measured is not an empty one: a limit that
%% deletes is not set on it, whatever is said.
unmeasured() ->
    {updated, _} = sql(<<"alter table archive rename to archive_away">>),
    try
	[?assertMatch({error, db_failure, 1, _}, ?A:set(<<"bob">>, ?HOST, <<"messages">>, <<"1M">>, W)) || W <- [<<"no">>, <<"maybe">>]],
	?assertMatch({error, db_failure, 1, _}, ?A:reset(<<"bob">>, ?HOST, <<"messages">>, <<"no">>)),
	?assertMatch({error, db_failure, 1, _}, ?A:get(<<"bob">>, ?HOST)),
	?assertEqual(none, ?L:own(messages, <<"bob">>, ?HOST))
    after
	{updated, _} = sql(<<"alter table archive_away rename to archive">>)
    end.

%% Own limits that cannot be read: an archive is not trimmed, a file is
%% taken by the default's; nothing is said to be set.
store_down() ->
    unmeasured(),
    ok = ?L:set(messages, <<"bob">>, ?HOST, 9000),
    ets_cache:clear(account_limit_cache),
    [{updated, _} = sql(["alter table ", T, " rename to ", T, "_away"]) || T <- [<<"account_limit">>, <<"upload_owner">>]],
    try
	?assertMatch({error, _}, ?L:own(messages, <<"bob">>, ?HOST)),
	?assertMatch({error, _}, ?M:cleanup_host(?HOST)),
	?assertMatch({error, _}, ?M:cleanup_account(<<"bob">>, ?HOST)),
	?assertEqual(5000, mam(<<"bob">>)),
	?assertEqual(2000, ?M:limit(<<"bob">>, ?HOST)),
	?assertEqual(1000, ?U:limit(<<"bob">>, ?HOST)),
	?assertMatch({error, db_failure, 1, _}, ?A:set(<<"bob">>, ?HOST, <<"uploads">>, <<"5G">>, <<"no">>)),
	?assertMatch({error, db_failure, 1, _}, ?A:reset(<<"bob">>, ?HOST, <<"files">>, <<"no">>)),
	?assertMatch({error, db_failure, 1, _}, ?A:reset(<<"bob">>, ?HOST, <<"all">>, <<"yes">>)),
	?assertMatch({error, db_failure, 1, _}, ?A:list(?HOST)),
	?assertMatch({error, _}, ?U:others(?HOST)),
	?assertEqual(ok, ?L:owner(?HOST, <<"d">>, <<"o">>)),
	%% and nothing is shown that is not known
	?assertMatch({error, db_failure, 1, _}, ?A:get(<<"bob">>, ?HOST)),
	%% nor a start without them
	_ = sql(<<"drop index i_account_limit_sh_username_what">>),
	_ = sql(<<"create view account_limit as select 1">>),
	?assertMatch({error, _}, ?L:init(?HOST)),
	?assertMatch({error, _}, ?L:ready(?HOST)),
	?assertMatch({error, _}, ?L:set(uploads, <<"bob">>, ?HOST, 5)),
	%% ejabberd starts all the same
	ok = gen_mod:stop_module(?HOST, ?M),
	ok = gen_mod:start_module(?HOST, ?M),
	?assert(gen_mod:is_loaded(?HOST, ?M))
    after
	_ = sql(<<"drop view account_limit">>),
	[{updated, _} = sql(["alter table ", T, "_away rename to ", T]) || T <- [<<"account_limit">>, <<"upload_owner">>]]
    end,
    ?assertEqual(ok, ?L:ready(?HOST)),
    ?assertEqual(ok, ?L:ready(?HOST)),
    ?assertEqual({ok, 9000}, ?L:own(messages, <<"bob">>, ?HOST)),
    ok = ?L:reset(messages, <<"bob">>, ?HOST).

%% The board while the database is away: no round is made, and no limit there
%% is changed for what is not known.
board_down() ->
    ok = ?L:set(uploads, <<"mia">>, ?HOST, 800),
    cloud(<<"mia">>, <<"7">>),
    ok = ?B:publish(<<"mia">>, ?HOST, 5),
    ets_cache:clear(account_limit_cache),
    {updated, _} = sql(<<"alter table account_limit rename to account_limit_away">>),
    State = {state, ?HOST, board_dir(), 0, [], true},
    Limit = at_limit(?B:name(<<"mia">>, ?HOST)),
    try
	?assertEqual(State, ?B:tick(State, erlang:system_time(second))),
	ok = ?B:publish(<<"mia">>, ?HOST, 6),
	?assertEqual(<<"800">>, says(Limit)),
	cloud(<<"nobody">>, <<"6">>),
	ok = ?B:person(<<"nobody">>, ?HOST),
	?assertEqual(missing, says(at_limit(?B:name(<<"nobody">>, ?HOST))))
    after
	{updated, _} = sql(<<"alter table account_limit_away rename to account_limit">>)
    end,
    ok = ?L:reset(uploads, <<"mia">>, ?HOST).
