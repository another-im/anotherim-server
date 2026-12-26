%%% mod_account_quota_sql: an account's message archive as mod_mam_sql
%%% keeps it (the table archive), measured and trimmed for
%%% mod_account_quota. SQLite, PostgreSQL or MySQL.
%%%
%%% Every query is on archive's (server_host, username, timestamp) index
%%% ((username, timestamp) with the single-host schema): an account's rows
%%% are one range of it. The bytes are the database's own count of the xml
%%% column (octet_length; on PostgreSQL that reads a TOASTed value's size
%%% without decompressing it), never the rows fetched. A room's archive
%%% (username room@service) is not an account's; the caller skips it.
%%%
%%%   mam_bytes   one account: one aggregate
%%%   mam_page    the next N accounts of the archive in the index's order,
%%%               after the last one seen, each with its bytes: one
%%%               aggregate per page (a GROUP BY over an index range)
%%%   trim        the oldest rows deleted until Need bytes are freed: a
%%%               page of (timestamp, bytes) from the range's start, then
%%%               one delete of the range up to the timestamp that frees
%%%               enough, page after page
%%%
%%% The queries are written per database here (the length function), so
%%% they are sent as text, their values quoted by ejabberd_sql.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_account_quota_sql).

-export([available/1, mam_bytes/2, mam_page/3, trim/4]).

-ifdef(TEST).
-export([len/1, oldest/3, delete_upto/3]).
-endif.

%% Whether the host's archive is mod_mam_sql's, in a database spoken here.
-spec available(binary()) -> boolean().
available(Host) ->
    gen_mod:is_loaded(Host, mod_mam) andalso gen_mod:db_mod(Host, mod_mam) == mod_mam_sql
	andalso lists:member(ejabberd_option:sql_type(Host), [sqlite, pgsql, mysql]).

-spec mam_bytes(binary(), binary()) -> {ok, non_neg_integer()} | {error, any()}.
mam_bytes(Host, User) ->
    case query(Host, fun(T) -> ["select sum(", len(T), ") from archive where ", account(T, Host, User)] end) of
	{selected, _, [[Bytes]]} -> {ok, int(Bytes)};
	Err -> {error, Err}
    end.

-spec mam_page(binary(), binary(), pos_integer()) -> {ok, [{binary(), non_neg_integer()}]} | {error, any()}.
mam_page(Host, After, N) ->
    case query(Host, fun(T) -> ["select username, sum(", len(T), ") from archive where ", sh(T, Host),
				"username > ", lit(T, After), " group by username order by username limit ",
				integer_to_binary(N)] end) of
	{selected, _, Rows} -> {ok, [{User, int(Bytes)} || [User, Bytes] <- Rows]};
	Err -> {error, Err}
    end.

%% {ok, Rows, Bytes} deleted.
-spec trim(binary(), binary(), pos_integer(), pos_integer()) ->
		  {ok, non_neg_integer(), non_neg_integer()} | {error, any()}.
trim(Host, User, Need, Batch) ->
    trim(Host, User, Need, Batch, 0, 0).

trim(Host, User, Need, Batch, Rows, Bytes) when Need > 0 ->
    case oldest(Host, User, Batch) of
	{ok, []} ->
	    {ok, Rows, Bytes};
	{ok, Page} ->
	    {Upto, Freed} = cut(Page, Need, 0),
	    case delete_upto(Host, User, Upto) of
		{ok, N} -> trim(Host, User, Need - Freed, Batch, Rows + N, Bytes + Freed);
		Err -> Err
	    end;
	Err ->
	    Err
    end;
trim(_, _, _, _, Rows, Bytes) ->
    {ok, Rows, Bytes}.

%% The timestamp up to which the page's rows free Need, or the page's
%% last, and the bytes they free.
cut([{TS, Size} | Rest], Need, Acc) when Acc + Size >= Need; Rest == [] ->
    {TS, Acc + Size};
cut([{_, Size} | Rest], Need, Acc) ->
    cut(Rest, Need, Acc + Size).

%% The account's N oldest rows: [{Timestamp, Bytes}].
oldest(Host, User, N) ->
    case query(Host, fun(T) -> ["select timestamp, ", len(T), " from archive where ", account(T, Host, User),
				" order by timestamp limit ", integer_to_binary(N)] end) of
	{selected, _, Rows} -> {ok, [{int(TS), int(Size)} || [TS, Size] <- Rows]};
	Err -> {error, Err}
    end.

delete_upto(Host, User, TS) ->
    case query(Host, fun(T) -> ["delete from archive where ", account(T, Host, User),
				" and timestamp <= ", integer_to_binary(TS)] end) of
	{updated, N} -> {ok, int(N)};
	Err -> {error, Err}
    end.

query(Host, Q) ->
    ejabberd_sql:sql_query(Host, fun(T, _) -> ejabberd_sql:sql_query_t(iolist_to_binary(Q(T))) end).

%% The bytes of the xml column, by the database's own function.
len(sqlite) -> <<"length(CAST(xml AS BLOB))">>;
len(_) -> <<"octet_length(xml)">>.

account(T, Host, User) ->
    [sh(T, Host), "username=", lit(T, User)].

sh(T, Host) ->
    [["server_host=", lit(T, Host), " and "] || ejabberd_sql:use_multihost_schema()].

lit(T, V) ->
    ejabberd_sql:to_string_literal(T, V).

int(null) -> 0; int(V) when is_integer(V) -> V; int(V) -> binary_to_integer(V).
