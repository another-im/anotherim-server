%%% mod_tombstones_clear: what the database keeps of a deleted account, table
%%% by table: ejabberd's own tables and our modules'. The list is written
%%% here, not looked up, for a table that is not in it may be anybody's; its
%%% test (tombstones_tables_tests) reads the schemas and is red when a table
%%% names an account and is neither in the list nor among those left alone.
%%%
%%% All of it is one transaction, which begins at the account's tombstone and
%%% holds its row. So it is done as a whole or not at all, and for a name with
%%% a tombstone alone.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_tombstones_clear).

-export([exists/2, clear/2, clear_and_free/2, tables/0, left_alone/0]).

-include("ejabberd_sql_pt.hrl").

-ifdef(TEST).
-export([run/5]).
-endif.

-define(TIMEOUT, 60000).

%% {table, column, what is in it}: the name (with it the domain, in the
%% column server_host, where the schema has it), the bare address, or an
%% address with or without a resource. An address has its domain in it.
-spec tables() -> [{binary(), binary(), name | bare | full}].
tables() ->
    [{T, <<"username">>, name}
     || T <- [<<"archive">>, <<"archive_prefs">>, <<"auth_fast_tokens">>, <<"invite_token">>, <<"last">>, <<"mix_pam">>,
	      <<"mqtt_pub">>, <<"privacy_default_list">>, <<"privacy_list">>, <<"private_storage">>, <<"push_session">>,
	      <<"roster_version">>, <<"rostergroups">>, <<"rosterusers">>, <<"spool">>, <<"vcard">>,
	      %% ours: mod_account_quota, mod_apush, mod_client_access
	      <<"account_limit">>, <<"apush_sibling">>, <<"client_access">>, <<"quota_told">>]]
	++ [{<<"vcard_search">>, <<"lusername">>, name},
	    {<<"muc_registered">>, <<"jid">>, bare},
	    {<<"muc_room_subscribers">>, <<"jid">>, bare},
	    {<<"oauth_token">>, <<"jid">>, bare},
	    {<<"sr_user">>, <<"jid">>, bare},
	    %% (a personal node goes with its items and subscriptions)
	    {<<"pubsub_node">>, <<"host">>, bare},
	    {<<"pubsub_node_owner">>, <<"owner">>, bare},
	    {<<"pubsub_state">>, <<"jid">>, full}].

%% The tables that name an account and are not cleared, and why.
-spec left_alone() -> [{binary(), string()}].
left_alone() ->
    [{<<"users">>, "the account itself: ejabberd_auth's"},
     {<<"tombstones">>, "what keeps the name shut"},
     {<<"sm">>, "who is connected now: ejabberd_sm's"},
     {<<"muc_online_users">>, "who is in a room now, whose server_host is the room's"},
     {<<"motd">>, "which announcement somebody has seen"},
     {<<"mix_channel">>, "the maker of a MIX channel, which is others' too"},
     {<<"mix_participant">>, "who is in a MIX channel: mod_mix's, by the channel"},
     {<<"mix_subscription">>, "who is in a MIX channel: mod_mix's, by the channel"},
     {<<"upload_owner">>, "whose the files are that stay"}].

%% Is there such an account? Asked of the database where the accounts are in it.
-spec exists(binary(), binary()) -> boolean() | {error, term()}.
exists(U, S) ->
    case lists:member(ejabberd_auth_sql, ejabberd_auth:auth_modules(S)) of
	false ->
	    ejabberd_auth:user_exists(U, S);
	true ->
	    case ejabberd_sql:sql_query(S, ?SQL("select @(count(*))d from users where username=%(U)s and %(S)H")) of
		{selected, [{0}]} -> false;
		{selected, [{_}]} -> true;
		Err -> {error, Err}
	    end
    end.

%% All cleared, the name shut as before. none: it has no tombstone, and
%% nothing was touched.
-spec clear(binary(), binary()) -> ok | none | {error, binary()}.
clear(U, S) ->
    run(U, S, <<"UPDATE tombstones SET deleted_at=deleted_at">>).

%% All cleared and the tombstone gone, at once.
-spec clear_and_free(binary(), binary()) -> ok | none | {error, binary()}.
clear_and_free(U, S) ->
    run(U, S, <<"DELETE FROM tombstones">>).

run(U, S, Tombstone) ->
    Type = ejabberd_option:sql_type(S),
    case lists:member(Type, [pgsql, sqlite]) andalso ejabberd_sql_sup:is_started(S) of
	true -> run(U, S, Tombstone, Type, gen_mod:db_mod(S, mod_tombstones) == mod_tombstones_sql);
	false -> ok
    end.

%% (tombstones in Mnesia beside other modules in the database: without its row to hold)
run(U, S, Tombstone, Type, Held) ->
    F = fun() ->
		%% a table that somebody locks is named, not waited for until the whole is given up
		Type == pgsql andalso query(<<"SET LOCAL lock_timeout='10s'">>),
		case Held andalso query([Tombstone, by_name(Type, <<"username">>, U, S)]) of
		    {updated, 0} ->
			none;
		    Tomb when Tomb == false; element(1, Tomb) == updated ->
			There = there(Type),
			[delete_from(T, where(Type, Column, What, U, S)) || {T, Column, What} <- tables(), lists:member(T, There)],
			ok;
		    _ ->
			ejabberd_sql:abort({left, <<"the table tombstones">>})
		end
	end,
    case ejabberd_sql:sql_transaction(S, F, ?TIMEOUT, 0) of
	{atomic, Res} -> Res;
	{_, {left, Where}} -> {error, Where};
	_ -> {error, <<"the database">>}
    end.

delete_from(T, Where) ->
    case query([<<"DELETE FROM ">>, T, Where]) of
	{updated, _} -> ok;
	_ -> ejabberd_sql:abort({left, <<"the table ", T/binary>>})
    end.

query(Q) ->
    %% (its caller is in a transaction, and is given the error, not a restart)
    ejabberd_sql:sql_query(<<>>, [iolist_to_binary(Q)], ?TIMEOUT).

%% Which of the tables this database has: a module that never ran has none.
there(Type) ->
    Names = lists:join(<<",">>, [[<<"'">>, T, <<"'">>] || {T, _, _} <- tables()]),
    From = case Type of
	       pgsql -> <<"SELECT relname FROM pg_class WHERE relnamespace=current_schema()::regnamespace AND relkind IN ('r','p') AND relname">>;
	       sqlite -> <<"SELECT name FROM sqlite_master WHERE type='table' AND name">>
	   end,
    case query([From, <<" IN (">>, Names, <<")">>]) of
	{selected, _, Rows} -> lists:append(Rows);
	_ -> ejabberd_sql:abort({left, <<"the database">>})
    end.

where(Type, Column, name, U, S) ->
    by_name(Type, Column, U, S);
where(Type, Column, bare, U, S) ->
    [<<" WHERE ">>, Column, <<"=">>, str(Type, <<U/binary, $@, S/binary>>)];
%% (no LIKE: a name may have its wildcards)
where(Type, Column, full, U, S) ->
    Full = <<U/binary, $@, S/binary, $/>>,
    [where(Type, Column, bare, U, S), <<" OR substr(">>, Column, <<",1,">>,
     integer_to_binary(length(unicode:characters_to_list(Full))), <<")=">>, str(Type, Full)].

by_name(Type, Column, U, S) ->
    [<<" WHERE ">>, Column, <<"=">>, str(Type, U)
     | [[<<" AND server_host=">>, str(Type, S)] || ejabberd_sql:use_multihost_schema()]].

str(Type, V) ->
    ejabberd_sql:to_string_literal(Type, V).
