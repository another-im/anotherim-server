%%% mod_tombstones' SQL backend (db_type sql): SQLite or PostgreSQL.
%%%
%%% One table, tombstones, which the module makes when it is missing (as
%%% mod_schedule_sql does, not through ejabberd_sql_schema: with
%%% sql_schema_multihost and the users not in SQL that creates nothing).
%%% The server_host column is there with either schema (empty with the
%%% single-host one, whose queries never name it); deleted_at is in
%%% seconds.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_tombstones_sql).

-export([init/2, store/3, lookup/2, delete/2, list/1]).

-include("logger.hrl").
-include("ejabberd_sql_pt.hrl").

-ifdef(TEST).
-compile([export_all, nowarn_export_all]).
-endif.

init(Host, _Opts) ->
    case ejabberd_sql:sql_transaction(
	   Host, fun() -> ejabberd_sql:sql_query_t(fun(DBType, _) -> [ejabberd_sql:sql_query_t(Q) || Q <- sql_lock(DBType) ++ ddl(ejabberd_sql:use_multihost_schema())], ok end) end) of
	{atomic, ok} ->
	    ok;
	Err ->
	    ?ERROR_MSG("mod_tombstones cannot make its table on ~ts: ~p", [Host, Err]),
	    {error, Err}
    end.

%% Nodes started at once on one PostgreSQL make the table one at a time (IF
%% NOT EXISTS alone races there: the later CREATE fails on pg_type), under
%% the lock ejabberd's own schema updates take (12-sql-schema-lock.patch).
sql_lock(DBType) -> [<<"SELECT pg_advisory_xact_lock(hashtext('ejabberd_sql_schema'))">> || DBType == pgsql].

%% The unique index is the one store/3's upsert names: ejabberd leaves
%% server_host out of it on a schema without (sql_schema_multihost false,
%% the default of ProcessOne's package).
ddl(Multihost) ->
    [<<"CREATE TABLE IF NOT EXISTS tombstones ("
       " username text NOT NULL,"
       " server_host text NOT NULL DEFAULT '',"
       " deleted_at bigint NOT NULL)">>,
     case Multihost of
	 true -> <<"CREATE UNIQUE INDEX IF NOT EXISTS i_tombstones_sh_username ON tombstones (server_host, username)">>;
	 false -> <<"CREATE UNIQUE INDEX IF NOT EXISTS i_tombstones_username ON tombstones (username)">>
     end].

store(LUser, LServer, Time) ->
    case ?SQL_UPSERT(LServer, "tombstones",
		     ["!username=%(LUser)s",
		      "!server_host=%(LServer)s",
		      "deleted_at=%(Time)d"]) of
	ok -> ok;
	Err -> {error, Err}
    end.

lookup(LUser, LServer) ->
    case ejabberd_sql:sql_query(
	   LServer,
	   ?SQL("select @(deleted_at)d from tombstones where username=%(LUser)s and %(LServer)H")) of
	{selected, [{Time}]} -> {ok, Time};
	{selected, []} -> none;
	Err -> {error, Err}
    end.

delete(LUser, LServer) ->
    case ejabberd_sql:sql_query(
	   LServer,
	   ?SQL("delete from tombstones where username=%(LUser)s and %(LServer)H")) of
	{updated, 0} -> notfound;
	{updated, _} -> ok;
	Err -> {error, Err}
    end.

list(LServer) ->
    case ejabberd_sql:sql_query(
	   LServer,
	   ?SQL("select @(username)s, @(deleted_at)d from tombstones where %(LServer)H")) of
	{selected, Rows} -> {ok, Rows};
	Err -> {error, Err}
    end.
