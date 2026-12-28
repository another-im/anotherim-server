%%% The list of tables a deletion clears (mod_tombstones_clear) against the
%%% schemas: ejabberd's own of this release, ours in ejabberd/sql, and the
%%% tables our modules make themselves. A table with a column that names an
%%% account is in the list, or among those left alone with a reason.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(tombstones_tables_tests).

-include_lib("eunit/include/eunit.hrl").

-define(NAMES, [<<"username">>, <<"jid">>, <<"lusername">>, <<"owner">>, <<"user">>]).

schemas() ->
    [Own] = filelib:wildcard(filename:join(code:lib_dir(ejabberd), "priv/sql/pg.new.sql")),
    Ours = filelib:wildcard("/build/sql/*.sql"),
    Src = filelib:wildcard("/build/mod_*/src/*.erl"),
    ?assertNotEqual([], Ours),
    ?assertNotEqual([], Src),
    [Own | Ours ++ Src].

%% [{table, [column]}]
found() ->
    lists:usort(
      lists:append(
	[begin
	     {ok, Bin} = file:read_file(F),
	     %% (in a module it is lines of strings)
	     Text = re:replace(Bin, <<"\"|--.*">>, <<>>, [global, {return, binary}]),
	     case re:run(Text, <<"CREATE TABLE (?:IF NOT EXISTS )?(\\w+)\\s*\\((.*?)(?:\\)\\s*(?:;|>>|PARTITION)|\\z)">>, [global, dotall, {capture, all_but_first, binary}]) of
		 {match, Ms} -> [{T, columns(Body)} || [T, Body] <- Ms];
		 nomatch -> []
	     end
	 end || F <- schemas()])).

columns(Body) ->
    [hd(string:lexemes(L, " \t\n")) || L <- string:lexemes(Body, ","), string:trim(L) /= <<>>].

read_test() ->
    Found = found(),
    %% the reading itself works
    [?assertMatch({T, true}, {T, lists:any(fun({T1, Cs}) -> T1 == T andalso lists:member(<<"username">>, Cs) end, Found)})
     || T <- [<<"users">>, <<"archive">>, <<"spool">>, <<"client_access">>, <<"tombstones">>, <<"apush_sibling">>, <<"account_limit">>]],
    ?assert(lists:any(fun({T, Cs}) -> T == <<"upload_owner">> andalso lists:member(<<"owner">>, Cs) end, Found)).

every_table_test() ->
    Known = [T || {T, _, _} <- mod_tombstones_clear:tables()] ++ [T || {T, [_ | _]} <- mod_tombstones_clear:left_alone()],
    Missing = lists:usort([T || {T, Cs} <- found(), lists:any(fun(C) -> lists:member(C, ?NAMES) end, Cs), not lists:member(T, Known)]),
    ?assertEqual({"neither cleared at a deletion nor left alone with a reason (mod_tombstones_clear)", []},
		 {"neither cleared at a deletion nor left alone with a reason (mod_tombstones_clear)", Missing}).

%% And what is in the list is in a schema, with that column.
list_test() ->
    Found = found(),
    [?assertMatch({T, true}, {T, lists:any(fun({T1, Cs}) -> T1 == T andalso lists:member(C, Cs) end, Found)})
     || {T, C, _} <- mod_tombstones_clear:tables()],
    Both = [T || {T, _, _} <- mod_tombstones_clear:tables(), {T1, _} <- mod_tombstones_clear:left_alone(), T == T1],
    ?assertEqual([], Both).
