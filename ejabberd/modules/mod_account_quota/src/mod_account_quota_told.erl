%%% mod_account_quota_told: an account's person is told when its messages
%%% take 80 and 95 per cent of what it may keep (mod_account_quota's first
%%% quota), once each time the use rises to a mark: by an ordinary message
%%% from the server's own address, which waits for whoever is offline.
%%%
%%% The mark that was reached last is written down, so that neither a restart
%%% nor another node says it again. It is given up when the use is five
%%% points below it, not before: an account that moves around a mark, or is
%%% trimmed to its limit every hour, is told once.
%%%
%%% With default_db sql, on SQLite or PostgreSQL, a table made here when it is
%%% missing, quota_told; else Mnesia, on disk on every node (as
%%% mod_account_quota_limits, whose tables an older release reads too: a word
%%% it does not know there would stop it). A mark is changed only from what it
%%% was read as, and who changed it tells: of two nodes one. It is written
%%% first, so a node that dies in between has told nobody, never twice.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_account_quota_told).

-export([init/1, all/1, changes/3, tell/5, remove_user/2]).

-include_lib("xmpp/include/xmpp.hrl").
-include("logger.hrl").
-include("ejabberd_sql_pt.hrl").

-ifdef(TEST).
-export([mark/3, change/4, text/3, ddl/1]).
-endif.

-type mark() :: 0 | 80 | 95.
-export_type([mark/0]).

-record(quota_told, {us :: {binary(), binary()}, mark :: mark()}).

-spec init(binary()) -> ok | {error, any()}.
init(S) ->
    Res = make(mod_account_quota_limits:db(S), S),
    persistent_term:put({?MODULE, S}, Res == ok),
    Res.

%% Every account that was told, with its mark.
-spec all(binary()) -> {ok, #{binary() => mark()}} | {error, any()}.
all(S) ->
    case ready(S) of
	ok -> read(mod_account_quota_limits:db(S), S);
	Err -> Err
    end.

%% Tried again when the start could not make the table.
ready(S) ->
    case persistent_term:get({?MODULE, S}, false) of
	true -> ok;
	false -> init(S)
    end.

make(mnesia, _S) ->
    ejabberd_mnesia:create(?MODULE, quota_told, [{disc_copies, [node()]}, {attributes, record_info(fields, quota_told)}]),
    ok;
make(sql, S) ->
    F = fun() ->
		ejabberd_sql:sql_query_t(
		  fun(Type, _) ->
			  [ejabberd_sql:sql_query_t(Q)
			   || Q <- mod_account_quota_limits:lock(Type) ++ ddl(ejabberd_sql:use_multihost_schema())],
			  ok
		  end)
	end,
    case ejabberd_sql:sql_transaction(S, F) of
	{atomic, ok} -> ok;
	Err -> {error, Err}
    end.

ddl(Multihost) ->
    Sh = case Multihost of true -> <<"server_host, ">>; false -> <<>> end,
    [<<"CREATE TABLE IF NOT EXISTS quota_told ("
       " username text NOT NULL,"
       " server_host text NOT NULL DEFAULT '',"
       " mark integer NOT NULL)">>,
     <<"CREATE UNIQUE INDEX IF NOT EXISTS i_quota_told_sh_username ON quota_told (", Sh/binary, "username)">>].

read(mnesia, S) ->
    {ok, maps:from_list(mnesia:dirty_select(quota_told, [{#quota_told{us = {'$1', S}, mark = '$2'}, [], [{{'$1', '$2'}}]}]))};
read(sql, S) ->
    case ejabberd_sql:sql_query(S, ?SQL("select @(username)s, @(mark)d from quota_told where %(S)H")) of
	{selected, Rows} -> {ok, maps:from_list(Rows)};
	Err -> {error, Err}
    end.

%% The account uses Use bytes of Limit; Old is the mark it was read with.
-spec tell(binary(), binary(), mark(), non_neg_integer(), mod_account_quota_limits:limit()) -> ok.
tell(U, S, Old, Use, Limit) ->
    case mark(Old, Use, Limit) of
	Old ->
	    ok;
	New ->
	    case (New < Old orelse ejabberd_auth:user_exists(U, S)) andalso change(U, S, Old, New) of
		true when New > Old ->
		    ejabberd_router:route(#message{type = chat, id = p1_rand:get_string(), lang = <<"en">>,
						   from = jid:make(S), to = jid:make(U, S),
						   body = [#text{data = text(S, Use, Limit)}]});
		{error, Reason} ->
		    ?WARNING_MSG("~ts is not told how much of its quota is used: ~p", [jid:encode(jid:make(U, S)), Reason]);
		_ ->
		    ok
	    end
    end.

%% Whether tell/5 would do anything.
-spec changes(mark(), non_neg_integer(), mod_account_quota_limits:limit()) -> boolean().
changes(Old, Use, Limit) ->
    mark(Old, Use, Limit) /= Old.

%% The mark after Old, five points below which it is given up.
-spec mark(mark(), non_neg_integer(), mod_account_quota_limits:limit()) -> mark().
mark(_, _, infinity) -> 0;
mark(Old, Use, Limit) ->
    P = Use * 100,
    if P >= Limit * 95; Old == 95, P >= Limit * 90 -> 95;
       P >= Limit * 80; Old > 0, P >= Limit * 75 -> 80;
       true -> 0
    end.

text(S, Use, Limit) ->
    Human = fun mod_account_quota_limits:human/1,
    First = if Use > Limit ->
		    ["Your space for messages and personal data on ", S, " is full (", Human(Limit), "). Your"];
	       true ->
		    [integer_to_binary(Use * 100 div Limit), " % of your space for messages and personal data on ", S,
		     " is used (", Human(Use), " of ", Human(Limit), "). When it is full, your"]
	    end,
    iolist_to_binary([First, " oldest messages are deleted from your history on the server; new ones still arrive."]).

%% Whether this node changed it from Old.
-spec change(binary(), binary(), mark(), mark()) -> boolean() | {error, any()}.
change(U, S, Old, New) ->
    change(mod_account_quota_limits:db(S), U, S, Old, New).

change(mnesia, U, S, Old, New) ->
    F = fun() ->
		Now = case mnesia:read(quota_told, {U, S}, write) of
			  [#quota_told{mark = M}] -> M;
			  [] -> 0
		      end,
		_ = if Now /= Old -> ok;
		       New == 0 -> mnesia:delete({quota_told, {U, S}});
		       true -> mnesia:write(#quota_told{us = {U, S}, mark = New})
		    end,
		Now == Old
	end,
    case mnesia:transaction(F) of
	{atomic, Res} -> Res;
	{aborted, Reason} -> {error, Reason}
    end;
change(sql, U, S, 0, New) ->
    Q = fun(T, _) ->
		ejabberd_sql:sql_query_t(
		  iolist_to_binary(["insert into quota_told (username, server_host, mark) values (",
				    ejabberd_sql:to_string_literal(T, U), ", ", ejabberd_sql:to_string_literal(T, S), ", ",
				    integer_to_binary(New), ") on conflict do nothing"]))
	end,
    changed(ejabberd_sql:sql_query(S, Q));
change(sql, U, S, Old, 0) ->
    changed(ejabberd_sql:sql_query(S, ?SQL("delete from quota_told where username=%(U)s and mark=%(Old)d and %(S)H")));
change(sql, U, S, Old, New) ->
    changed(ejabberd_sql:sql_query(S, ?SQL("update quota_told set mark=%(New)d where username=%(U)s and mark=%(Old)d and %(S)H"))).

changed({updated, N}) -> N == 1;
changed(Err) -> {error, Err}.

%% A removed account's mark goes with it.
-spec remove_user(binary(), binary()) -> ok | {error, any()}.
remove_user(U, S) ->
    case ready(S) == ok andalso mod_account_quota_limits:db(S) of
	false -> ok;
	mnesia -> mnesia:dirty_delete(quota_told, {U, S});
	sql ->
	    case ejabberd_sql:sql_query(S, ?SQL("delete from quota_told where username=%(U)s and %(S)H")) of
		{updated, _} -> ok;
		Err -> {error, Err}
	    end
    end.
