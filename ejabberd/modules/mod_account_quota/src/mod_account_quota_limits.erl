%%% mod_account_quota_limits: the limits an account has of its own, in place
%%% of the options' (mod_account_quota's `limit` and `uploads_limit`), and
%%% whose the directories of files are that no account owns.
%%%
%%% Two things are limited, by these words in the tables; in the commands
%%% `uploads` is `files` (mod_account_quota_admin):
%%%
%%%   uploads    the files it sent (mod_account_quota_uploads)
%%%   messages   the archive and all that mod_account_quota counts with it
%%%
%%% With default_db sql, on SQLite or PostgreSQL, two tables, made here when
%%% they are missing (as mod_tombstones_sql makes its own, and for its
%%% reason): account_limit, a row a limit, bytes -1 for unlimited; and
%%% upload_owner, the uploader of a directory that is not an account's (a
%%% gateway's address), since the directory's name is only a digest of it.
%%% Else Mnesia, on disk on every node. Read through a cache of a minute,
%%% which a change empties on all nodes: a change holds at once, and after a
%%% network split within the minute.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_account_quota_limits).

-export([init/1, ready/1, own/3, all/1, set/4, reset/3, remove_user/2, owner/3, owners/1]).
-export([parse/2, human/1]).
-export([db/1, lock/1]).   % for mod_account_quota_told

-include("logger.hrl").
-include("ejabberd_sql_pt.hrl").

-ifdef(TEST).
-export([ddl/1]).
-endif.

-define(CACHE, account_limit_cache).

-type what() :: uploads | messages.
-type limit() :: non_neg_integer() | infinity.
-export_type([what/0, limit/0]).

-record(account_limit, {us :: {binary(), binary()}, limits :: #{what() => limit()}}).
-record(upload_owner, {key :: {binary(), binary()}, owner :: binary()}).

-spec init(binary()) -> ok | {error, any()}.
init(Host) ->
    ets_cache:new(?CACHE, [{max_size, 100000}, {life_time, timer:minutes(1)}]),
    Res = make(Host),
    persistent_term:put({?MODULE, Host}, Res == ok),
    Res.

%% Tried again when the start could not make the tables (the database away, a
%% user that makes none): own limits are not to be had until then, and
%% ejabberd runs.
-spec ready(binary()) -> ok | {error, any()}.
ready(Host) ->
    case persistent_term:get({?MODULE, Host}, false) of
	true -> ok;
	false -> init(Host)
    end.

make(Host) ->
    case db(Host) of
	mnesia ->
	    [ejabberd_mnesia:create(?MODULE, Table, [{disc_copies, [node()]}, {attributes, Fields}])
	     || {Table, Fields} <- [{account_limit, record_info(fields, account_limit)},
				    {upload_owner, record_info(fields, upload_owner)}]],
	    ok;
	sql ->
	    F = fun() ->
			ejabberd_sql:sql_query_t(
			  fun(Type, _) ->
				  [ejabberd_sql:sql_query_t(Q)
				   || Q <- lock(Type) ++ ddl(ejabberd_sql:use_multihost_schema())],
				  ok
			  end)
		end,
	    case ejabberd_sql:sql_transaction(Host, F) of
		{atomic, ok} -> ok;
		Err ->
		    ?ERROR_MSG("mod_account_quota cannot make its tables on ~ts, and tries again hourly; until then "
			       "no account has a limit of its own, and no archive is trimmed: ~p", [Host, Err]),
		    {error, Err}
	    end
    end.

db(Host) ->
    case ejabberd_option:default_db(Host) == sql
	andalso lists:member(ejabberd_option:sql_type(Host), [sqlite, pgsql]) of
	true -> sql;
	false -> mnesia
    end.

%% One node at a time (mod_tombstones_sql says why).
lock(Type) -> [<<"SELECT pg_advisory_xact_lock(hashtext('ejabberd_sql_schema'))">> || Type == pgsql].

ddl(Multihost) ->
    Sh = case Multihost of true -> <<"server_host, ">>; false -> <<>> end,
    [<<"CREATE TABLE IF NOT EXISTS account_limit ("
       " username text NOT NULL,"
       " server_host text NOT NULL DEFAULT '',"
       " what text NOT NULL,"
       " bytes bigint NOT NULL)">>,
     <<"CREATE UNIQUE INDEX IF NOT EXISTS i_account_limit_sh_username_what ON account_limit (", Sh/binary,
       "username, what)">>,
     <<"CREATE TABLE IF NOT EXISTS upload_owner ("
       " dir text NOT NULL,"
       " server_host text NOT NULL DEFAULT '',"
       " owner text NOT NULL)">>,
     <<"CREATE UNIQUE INDEX IF NOT EXISTS i_upload_owner_sh_dir ON upload_owner (", Sh/binary, "dir)">>].

%%--------------------------------------------------------------------
%% The limits
%%--------------------------------------------------------------------

%% The account's own limit, or none; an error when the database cannot say.
-spec own(what(), binary(), binary()) -> {ok, limit()} | none | {error, any()}.
own(What, U, S) ->
    case ets_cache:lookup(?CACHE, {U, S}, fun() -> read(db(S), U, S) end) of
	{ok, #{What := Limit}} -> {ok, Limit};
	{ok, _} -> none;
	Err -> Err
    end.

read(mnesia, U, S) ->
    case mnesia:dirty_read(account_limit, {U, S}) of
	[#account_limit{limits = L}] -> {ok, L};
	[] -> {ok, #{}}
    end;
read(sql, U, S) ->
    case ejabberd_sql:sql_query(
	   S, ?SQL("select @(what)s, @(bytes)d from account_limit where username=%(U)s and %(S)H")) of
	{selected, Rows} -> {ok, maps:from_list([{what(W), limit(B)} || {W, B} <- Rows])};
	Err -> {error, Err}
    end.

%% Every account with a limit of its own.
-spec all(binary()) -> {ok, #{binary() => #{what() => limit()}}} | {error, any()}.
all(S) ->
    case db(S) of
	mnesia ->
	    {ok, maps:from_list(mnesia:dirty_select(
				  account_limit, [{#account_limit{us = {'$1', S}, limits = '$2'}, [], [{{'$1', '$2'}}]}]))};
	sql ->
	    case ejabberd_sql:sql_query(
		   S, ?SQL("select @(username)s, @(what)s, @(bytes)d from account_limit where %(S)H")) of
		{selected, Rows} ->
		    {ok, lists:foldl(fun({U, W, B}, Acc) ->
					     Acc#{U => (maps:get(U, Acc, #{}))#{what(W) => limit(B)}}
				     end, #{}, Rows)};
		Err -> {error, Err}
	    end
    end.

-spec set(what(), binary(), binary(), limit()) -> ok | {error, any()}.
set(What, U, S, Limit) ->
    case ready(S) of
	ok -> changed(U, S, set(db(S), What, U, S, Limit));
	Err -> Err
    end.

set(mnesia, What, U, S, Limit) ->
    {ok, L} = read(mnesia, U, S),
    mnesia:dirty_write(#account_limit{us = {U, S}, limits = L#{What => Limit}});
set(sql, What, U, S, Limit) ->
    W = atom_to_binary(What),
    B = case Limit of infinity -> -1; _ -> Limit end,
    case ?SQL_UPSERT(S, "account_limit", ["!username=%(U)s", "!server_host=%(S)s", "!what=%(W)s", "bytes=%(B)d"]) of
	ok -> ok;
	Err -> {error, Err}
    end.

-spec reset(what(), binary(), binary()) -> ok | {error, any()}.
reset(What, U, S) ->
    changed(U, S, reset(db(S), What, U, S)).

reset(mnesia, What, U, S) ->
    {ok, L} = read(mnesia, U, S),
    case maps:remove(What, L) of
	Rest when Rest == #{} -> mnesia:dirty_delete(account_limit, {U, S});
	Rest -> mnesia:dirty_write(#account_limit{us = {U, S}, limits = Rest})
    end;
reset(sql, What, U, S) ->
    W = atom_to_binary(What),
    done(ejabberd_sql:sql_query(
	   S, ?SQL("delete from account_limit where username=%(U)s and what=%(W)s and %(S)H"))).

%% A removed account's limits go with it.
-spec remove_user(binary(), binary()) -> ok | {error, any()}.
remove_user(U, S) ->
    changed(U, S, case db(S) of
		      mnesia -> mnesia:dirty_delete(account_limit, {U, S});
		      sql -> done(ejabberd_sql:sql_query(
				    S, ?SQL("delete from account_limit where username=%(U)s and %(S)H")))
		  end).

done({updated, _}) -> ok;
done(Err) -> {error, Err}.

changed(U, S, Res) ->
    ets_cache:delete(?CACHE, {U, S}, ejabberd_cluster:get_nodes()),
    Res.

what(<<"uploads">>) -> uploads;
what(<<"messages">>) -> messages.

limit(-1) -> infinity;
limit(B) -> B.

%%--------------------------------------------------------------------
%% The directories of others than accounts
%%--------------------------------------------------------------------

%% Dir is the directory of Owner's files: written down once.
-spec owner(binary(), binary(), binary()) -> ok | any().
owner(S, Dir, Owner) ->
    _ = ets_cache:lookup(
	  ?CACHE, {upload_owner, S, Dir},
	  fun() ->
		  case db(S) of
		      mnesia ->
			  mnesia:dirty_write(#upload_owner{key = {S, Dir}, owner = Owner}),
			  {ok, Owner};
		      sql ->
			  case ?SQL_UPSERT(S, "upload_owner", ["!dir=%(Dir)s", "!server_host=%(S)s", "owner=%(Owner)s"]) of
			      ok -> {ok, Owner};
			      Err -> {error, Err}
			  end
		  end
	  end),
    ok.

-spec owners(binary()) -> {ok, [{binary(), binary()}]} | {error, any()}.
owners(S) ->
    case db(S) of
	mnesia ->
	    {ok, mnesia:dirty_select(upload_owner, [{#upload_owner{key = {S, '$1'}, owner = '$2'}, [], [{{'$1', '$2'}}]}])};
	sql ->
	    case ejabberd_sql:sql_query(S, ?SQL("select @(dir)s, @(owner)s from upload_owner where %(S)H")) of
		{selected, Rows} -> {ok, Rows};
		Err -> {error, Err}
	    end
    end.

%%--------------------------------------------------------------------
%% The words for a size
%%--------------------------------------------------------------------

%% `5G`, `500M`, `64K`, `1T`, a number of bytes, `unlimited`; 0 for uploads
%% alone, where it is no uploads. A limit on messages deletes what is past
%% it, so one under 1M is taken for a slip.
-spec parse(what(), binary()) -> {ok, limit()} | {error, binary()}.
parse(_, <<"unlimited">>) ->
    {ok, infinity};
parse(What, Text) ->
    case re:run(Text, <<"^(0|[1-9][0-9]{0,15})([KMGT]?)$">>, [{capture, all_but_first, binary}, dollar_endonly]) of
	{match, [N, Unit]} ->
	    case binary_to_integer(N) bsl shift(Unit) of
		B when B > 16#1fffffffffffff ->
		    {error, <<"a limit this large is `unlimited`">>};
		B when What == messages, B < 1048576 ->
		    {error, <<"a limit on messages is 1M or more: the oldest messages past it are deleted">>};
		B -> {ok, B}
	    end;
	_ ->
	    {error, <<"a limit is a size such as 500M or 5G, a number of bytes, or `unlimited`">>}
    end.

shift(<<>>) -> 0; shift(<<"K">>) -> 10; shift(<<"M">>) -> 20; shift(<<"G">>) -> 30; shift(<<"T">>) -> 40.

%% A number of bytes for people: `1 GiB`, `1.5 GiB`, `300 bytes`.
-spec human(non_neg_integer()) -> binary().
human(B) ->
    human(B, [{40, "TiB"}, {30, "GiB"}, {20, "MiB"}, {10, "KiB"}]).

human(B, [{Shift, Unit} | _]) when B >= 1 bsl Shift ->
    Tenths = B * 10 div (1 bsl Shift),
    iolist_to_binary([integer_to_list(Tenths div 10), [[$., $0 + Tenths rem 10] || Tenths rem 10 > 0], " ", Unit]);
human(B, [_ | Units]) ->
    human(B, Units);
human(B, []) ->
    <<(integer_to_binary(B))/binary, " bytes">>.
