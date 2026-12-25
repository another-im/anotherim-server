%%% The files' quota and own limits with the limits and the archive on SQL
%%% (SQLite): mod_account_quota_uploads_tests.hrl's tests, the archive
%%% trimmed to an account's own limit, and the tables failing.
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
	?assertMatch({error, db_failure, 1, _}, ?A:reset(<<"bob">>, ?HOST, <<"uploads">>, <<"no">>)),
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
