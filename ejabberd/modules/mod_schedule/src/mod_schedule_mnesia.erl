%%% mod_schedule's Mnesia backend, the default (db_type mnesia).
%%%
%%% One table, schedule, made by ejabberd_mnesia as ejabberd's own modules
%%% make theirs: disc_copies on every node that runs the module, so on a
%%% cluster each node holds the whole table and sees every item (the limits
%%% are counted from it, any node's timer finds what is due). The claim of
%%% an item for its release is a transaction (scheduled and due, or
%%% releasing and stale, to releasing with this node and the time), so one
%%% node sends it however many look at once; a node that dies while it
%%% sends leaves it releasing, and another takes it again once that is
%%% older than the core's reclaim time.
%%%
%%% The items are kept in RAM on each node (disc_copies): they are few per
%%% user (mod_schedule's limits) and the timers scan the table.
-module(mod_schedule_mnesia).

-export([init/2, insert/2, items/3, get/3, count/3, change/4, delete/3,
	 remove_user/2, due/4, claim/5, set_status/7, next_wake/2, sweep/2, released/4]).

-ifdef(TEST).
-compile([export_all, nowarn_export_all]).
-endif.

-include("mod_schedule_mnesia.hrl").

init(_Host, _Opts) ->
    ejabberd_mnesia:create(?MODULE, schedule,
			   [{disc_copies, [node()]},
			    {attributes, record_info(fields, schedule)},
			    {index, [us]}]).

insert(LServer, #{id := Id, user := LUser, peer := Peer, msgid := MsgId, at := At,
		  silent := Silent, xml := Xml, created := Created}) ->
    t(fun() ->
	      mnesia:write(#schedule{key = {LUser, LServer, Id}, us = {LUser, LServer},
				     server_host = LServer, peer = Peer, msgid = MsgId, at = At,
				     silent = Silent, xml = Xml, created = Created})
      end).

%% The user's items not released (nor being released), all or one chat's,
%% in at order.
items(LUser, LServer, With) ->
    {ok, lists:sort(fun(#{at := A}, #{at := B}) -> A =< B end,
		    [row(R) || #schedule{status = S, peer = P} = R <- user(LUser, LServer),
			       S /= released, S /= releasing, With == all orelse P == With])}.

get(LUser, LServer, Id) ->
    case mnesia:dirty_read(schedule, {LUser, LServer, Id}) of
	[#schedule{status = S} = R] when S == scheduled; S == failed -> {ok, row(R)};
	_ -> notfound
    end.

count(LUser, LServer, With) ->
    {ok, length([x || #schedule{status = S, peer = P} <- user(LUser, LServer),
		      S /= released, With == all orelse P == With])}.

%% An item waiting (scheduled or failed) changed: Fields of msgid, silent,
%% xml, at; it is scheduled again.
change(LUser, LServer, Id, Fields) ->
    t(fun() ->
	      case mnesia:read(schedule, {LUser, LServer, Id}, write) of
		  [#schedule{status = S} = R] when S == scheduled; S == failed ->
		      mnesia:write(R#schedule{msgid = maps:get(msgid, Fields, R#schedule.msgid),
					      silent = maps:get(silent, Fields, R#schedule.silent),
					      xml = maps:get(xml, Fields, R#schedule.xml),
					      at = maps:get(at, Fields, R#schedule.at),
					      status = scheduled, reason = <<>>, text = <<>>});
		  _ ->
		      notfound
	      end
      end).

delete(LUser, LServer, Id) ->
    t(fun() ->
	      case mnesia:read(schedule, {LUser, LServer, Id}, write) of
		  [#schedule{status = S}] when S == scheduled; S == failed ->
		      mnesia:delete({schedule, {LUser, LServer, Id}});
		  _ ->
		      notfound
	      end
      end).

remove_user(LUser, LServer) ->
    t(fun() ->
	      [mnesia:delete({schedule, K}) || #schedule{key = K} <- mnesia:index_read(schedule, {LUser, LServer}, #schedule.us)],
	      ok
      end).

%% What is due on the host: scheduled with its time come, or releasing
%% since before Stale (its node gone); in at order, Limit at most.
due(LServer, Now, Stale, Limit) ->
    Rows = mnesia:dirty_select(
	     schedule,
	     [{#schedule{server_host = LServer, status = scheduled, at = '$1', _ = '_'},
	       [{'=<', '$1', Now}], ['$_']},
	      {#schedule{server_host = LServer, status = releasing, released = '$1', _ = '_'},
	       [{'<', '$1', Stale}], ['$_']}]),
    {ok, [{Id, LUser, Peer, Xml}
	  || #schedule{key = {LUser, _, Id}, peer = Peer, xml = Xml}
		 <- lists:sublist(lists:keysort(#schedule.at, Rows), Limit)]}.

%% The item taken for its release by this node, once.
claim(LUser, LServer, Id, Now, Stale) ->
    case t(fun() ->
		   case mnesia:read(schedule, {LUser, LServer, Id}, write) of
		       [#schedule{status = scheduled, at = At} = R] when At =< Now ->
			   mnesia:write(R#schedule{status = releasing, released = Now, node = node()}),
			   true;
		       [#schedule{status = releasing, released = T} = R] when T < Stale ->
			   mnesia:write(R#schedule{status = releasing, released = Now, node = node()}),
			   true;
		       _ ->
			   false
		   end
	   end) of
	true -> true;
	_ -> false
    end.

%% From one of the statuses From to Status (released or failed).
set_status(LUser, LServer, Id, From, Status, Reason, Text) ->
    t(fun() ->
	      case mnesia:read(schedule, {LUser, LServer, Id}, write) of
		  [#schedule{status = S} = R] ->
		      case lists:member(atom_to_binary(S), From) of
			  true ->
			      mnesia:write(R#schedule{status = binary_to_existing_atom(Status),
						      reason = Reason, text = Text});
			  false ->
			      notfound
		      end;
		  [] ->
		      notfound
	      end
      end).

%% When the host's process should look next: the earliest scheduled item,
%% or the time a releasing one becomes stale.
next_wake(LServer, Reclaim) ->
    case mnesia:dirty_select(
	   schedule,
	   [{#schedule{server_host = LServer, status = scheduled, at = '$1', _ = '_'}, [], ['$1']},
	    {#schedule{server_host = LServer, status = releasing, released = '$1', _ = '_'}, [],
	     [{'+', '$1', Reclaim}]}]) of
	[] -> none;
	Times -> {ok, lists:min(Times)}
    end.

sweep(LServer, Before) ->
    [mnesia:dirty_delete(schedule, K)
     || K <- mnesia:dirty_select(
	       schedule,
	       [{#schedule{server_host = LServer, status = released, released = '$1', key = '$2', _ = '_'},
		 [{'<', '$1', Before}], ['$2']}])],
    ok.

%% The items (id, chat) of the user sent with this message id since Since.
released(LUser, LServer, MsgId, Since) ->
    {ok, [{Id, Peer} || #schedule{key = {_, _, Id}, peer = Peer, msgid = M, status = S, released = T}
			    <- user(LUser, LServer),
			M == MsgId, S == releasing orelse S == released, T >= Since]}.

%%--------------------------------------------------------------------
user(LUser, LServer) ->
    mnesia:dirty_index_read(schedule, {LUser, LServer}, #schedule.us).

row(#schedule{key = {_, _, Id}, peer = Peer, at = At, silent = Silent, status = Status,
	      reason = Reason, text = Text, xml = Xml}) ->
    #{id => Id, peer => Peer, at => At, silent => Silent, status => atom_to_binary(Status),
      reason => Reason, text => Text, xml => Xml}.

%% A transaction's result, or {error, Reason}.
t(F) ->
    case mnesia:transaction(F) of
	{atomic, Res} -> Res;
	{aborted, Reason} -> {error, Reason}
    end.
