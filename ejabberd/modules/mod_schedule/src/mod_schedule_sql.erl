%%% mod_schedule's SQL backend (db_type sql): SQLite or PostgreSQL.
%%%
%%% One table, schedule, which the module makes when it is missing, not
%%% through ejabberd_sql_schema's update: with sql_schema_multihost and the
%%% users not in SQL it creates nothing (the stock tables come from the
%%% database's schema file). The server_host column is there with either
%%% schema (empty with the single-host one, whose queries never name it).
%%% The claim is one conditional UPDATE, so nodes sharing the database
%%% send each item once too.
-module(mod_schedule_sql).

-export([init/2, insert/2, items/3, get/3, count/3, change/4, delete/3,
	 remove_user/2, due/4, claim/5, set_status/7, next_wake/2, sweep/2, released/4]).

-include("logger.hrl").
-include("ejabberd_sql_pt.hrl").

-ifdef(TEST).
-compile([export_all, nowarn_export_all]).
-endif.

init(Host, _Opts) ->
    case ejabberd_sql:sql_query(
	   Host, fun(DBType, _Version) ->
			 [ejabberd_sql:sql_query_t(Q) || Q <- ddl(DBType)],
			 DBType
		 end) of
	DBType when DBType == sqlite; DBType == pgsql ->
	    ok;
	Other ->
	    ?ERROR_MSG("mod_schedule's SQL backend needs SQLite or PostgreSQL on ~ts: ~p", [Host, Other]),
	    {error, Other}
    end.

ddl(DBType) when DBType == sqlite; DBType == pgsql ->
    [<<"CREATE TABLE IF NOT EXISTS schedule ("
       " id text NOT NULL,"
       " username text NOT NULL,"
       " server_host text NOT NULL DEFAULT '',"
       " peer text NOT NULL,"
       " msgid text NOT NULL,"
       " at_us bigint NOT NULL,"
       " silent integer NOT NULL DEFAULT 0,"
       " status text NOT NULL,"
       " fail_reason text NOT NULL DEFAULT '',"
       " fail_text text NOT NULL DEFAULT '',"
       " released_us bigint NOT NULL DEFAULT 0,"
       " xml text NOT NULL,"
       " created_us bigint NOT NULL)">>,
     <<"CREATE UNIQUE INDEX IF NOT EXISTS i_schedule_sh_username_id ON schedule (server_host, username, id)">>,
     <<"CREATE INDEX IF NOT EXISTS i_schedule_sh_username_peer ON schedule (server_host, username, peer)">>,
     <<"CREATE INDEX IF NOT EXISTS i_schedule_sh_at ON schedule (server_host, at_us)">>];
ddl(_) ->
    [].

insert(LServer, #{id := Id, user := LUser, peer := Peer, msgid := MsgId, at := At,
		  silent := Silent, xml := Xml, created := Now}) ->
    S = bool_int(Silent),
    Status = <<"scheduled">>,
    Empty = <<>>,
    Zero = 0,
    one(ejabberd_sql:sql_query(
	  LServer,
	  ?SQL_INSERT("schedule",
		      ["id=%(Id)s",
		       "username=%(LUser)s",
		       "server_host=%(LServer)s",
		       "peer=%(Peer)s",
		       "msgid=%(MsgId)s",
		       "at_us=%(At)d",
		       "silent=%(S)d",
		       "status=%(Status)s",
		       "fail_reason=%(Empty)s",
		       "fail_text=%(Empty)s",
		       "released_us=%(Zero)d",
		       "xml=%(Xml)s",
		       "created_us=%(Now)d"]))).

items(LUser, LServer, all) ->
    rows(ejabberd_sql:sql_query(
	   LServer,
	   ?SQL("select @(id)s, @(peer)s, @(at_us)d, @(silent)d, @(status)s, @(fail_reason)s, "
		"@(fail_text)s, @(xml)s from schedule where username=%(LUser)s and %(LServer)H "
		"and status in ('scheduled', 'failed') order by at_us")));
items(LUser, LServer, Peer) ->
    rows(ejabberd_sql:sql_query(
	   LServer,
	   ?SQL("select @(id)s, @(peer)s, @(at_us)d, @(silent)d, @(status)s, @(fail_reason)s, "
		"@(fail_text)s, @(xml)s from schedule where username=%(LUser)s and %(LServer)H "
		"and peer=%(Peer)s and status in ('scheduled', 'failed') order by at_us"))).

get(LUser, LServer, Id) ->
    case rows(ejabberd_sql:sql_query(
		LServer,
		?SQL("select @(id)s, @(peer)s, @(at_us)d, @(silent)d, @(status)s, @(fail_reason)s, "
		     "@(fail_text)s, @(xml)s from schedule where username=%(LUser)s and %(LServer)H "
		     "and id=%(Id)s and status in ('scheduled', 'failed')"))) of
	{ok, [Row]} -> {ok, Row};
	{ok, []} -> notfound;
	Err -> Err
    end.

count(LUser, LServer, all) ->
    number(ejabberd_sql:sql_query(
	     LServer,
	     ?SQL("select @(count(*))d from schedule where username=%(LUser)s and %(LServer)H "
		  "and status<>'released'")));
count(LUser, LServer, Peer) ->
    number(ejabberd_sql:sql_query(
	     LServer,
	     ?SQL("select @(count(*))d from schedule where username=%(LUser)s and %(LServer)H "
		  "and peer=%(Peer)s and status<>'released'"))).

change(LUser, LServer, Id, #{msgid := MsgId, silent := Silent, xml := Xml, at := At}) ->
    S = bool_int(Silent),
    one(ejabberd_sql:sql_query(
	  LServer,
	  ?SQL("update schedule set msgid=%(MsgId)s, silent=%(S)d, xml=%(Xml)s, at_us=%(At)d, "
	       "status='scheduled', fail_reason='', fail_text='' "
	       "where username=%(LUser)s and %(LServer)H and id=%(Id)s "
	       "and status in ('scheduled', 'failed')")));
change(LUser, LServer, Id, #{at := At}) ->
    one(ejabberd_sql:sql_query(
	  LServer,
	  ?SQL("update schedule set at_us=%(At)d, status='scheduled', fail_reason='', fail_text='' "
	       "where username=%(LUser)s and %(LServer)H and id=%(Id)s "
	       "and status in ('scheduled', 'failed')"))).

delete(LUser, LServer, Id) ->
    one(ejabberd_sql:sql_query(
	  LServer,
	  ?SQL("delete from schedule where username=%(LUser)s and %(LServer)H "
	       "and id=%(Id)s and status in ('scheduled', 'failed')"))).

remove_user(LUser, LServer) ->
    case ejabberd_sql:sql_query(
	   LServer,
	   ?SQL("delete from schedule where username=%(LUser)s and %(LServer)H")) of
	{updated, _} -> ok;
	Err -> {error, Err}
    end.

due(LServer, Now, Stale, Limit) ->
    case ejabberd_sql:sql_query(
	   LServer,
	   ?SQL("select @(id)s, @(username)s, @(peer)s, @(xml)s from schedule "
		"where %(LServer)H and ((status='scheduled' and at_us<=%(Now)d) "
		"or (status='releasing' and released_us<%(Stale)d)) "
		"order by at_us limit %(Limit)d")) of
	{selected, Rows} -> {ok, [{Id, LUser, Peer, Xml} || {Id, LUser, Peer, Xml} <- Rows]};
	Err -> {error, Err}
    end.

claim(LUser, LServer, Id, Now, Stale) ->
    ejabberd_sql:sql_query(
      LServer,
      ?SQL("update schedule set status='releasing', released_us=%(Now)d "
	   "where username=%(LUser)s and %(LServer)H and id=%(Id)s "
	   "and ((status='scheduled' and at_us<=%(Now)d) "
	   "or (status='releasing' and released_us<%(Stale)d))")) == {updated, 1}.

%% From releasing, or also from released when From says so, to Status.
set_status(LUser, LServer, Id, From, Status, Reason, Text) ->
    case lists:member(<<"released">>, From) of
	true ->
	    one(ejabberd_sql:sql_query(
		  LServer,
		  ?SQL("update schedule set status=%(Status)s, fail_reason=%(Reason)s, fail_text=%(Text)s "
		       "where username=%(LUser)s and %(LServer)H and id=%(Id)s "
		       "and status in ('releasing', 'released')")));
	false ->
	    one(ejabberd_sql:sql_query(
		  LServer,
		  ?SQL("update schedule set status=%(Status)s, fail_reason=%(Reason)s, fail_text=%(Text)s "
		       "where username=%(LUser)s and %(LServer)H and id=%(Id)s "
		       "and status='releasing'")))
    end.

next_wake(LServer, Reclaim) ->
    Scheduled = firsts(ejabberd_sql:sql_query(
			 LServer,
			 ?SQL("select @(at_us)d from schedule where %(LServer)H and status='scheduled' "
			      "order by at_us limit 1"))),
    Releasing = firsts(ejabberd_sql:sql_query(
			 LServer,
			 ?SQL("select @(released_us)d from schedule where %(LServer)H and status='releasing' "
			      "order by released_us limit 1"))),
    case Scheduled ++ [T + Reclaim || T <- Releasing] of
	[] -> none;
	Times -> {ok, lists:min(Times)}
    end.

firsts({selected, Rows}) -> [T || {T} <- Rows];
firsts(_) -> [].

sweep(LServer, Before) ->
    ejabberd_sql:sql_query(
      LServer,
      ?SQL("delete from schedule where %(LServer)H and status='released' and released_us<%(Before)d")),
    ok.

released(LUser, LServer, MsgId, Since) ->
    case ejabberd_sql:sql_query(
	   LServer,
	   ?SQL("select @(id)s, @(peer)s from schedule where username=%(LUser)s and %(LServer)H "
		"and msgid=%(MsgId)s and status in ('releasing', 'released') and released_us>=%(Since)d")) of
	{selected, Rows} -> {ok, Rows};
	Err -> {error, Err}
    end.

%%--------------------------------------------------------------------
rows({selected, Rows}) ->
    {ok, [#{id => Id, peer => Peer, at => At, silent => Silent == 1, status => Status,
	    reason => Reason, text => Text, xml => Xml}
	  || {Id, Peer, At, Silent, Status, Reason, Text, Xml} <- Rows]};
rows(Err) ->
    {error, Err}.

number({selected, [{N}]}) -> {ok, N};
number(Err) -> {error, Err}.

one({updated, 1}) -> ok;
one({updated, 0}) -> notfound;
one(Err) -> {error, Err}.

bool_int(true) -> 1;
bool_int(false) -> 0.
