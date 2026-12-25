%%% ../19-push-cache-order.patch in an ejabberd started in this node: a
%%% message for a user while a push registration of theirs is being written
%%% or deleted. The test holds the lock of the user's rows, so the write
%%% waits; a message then has mod_push read, and cache, the old list. The
%%% push service is a route to the test's own process.
-module(push_cache_order_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(HOST, <<"example.com">>).
-define(SERVICE, <<"push.example.net">>).
-define(USER, <<"cacheorder">>).

push_cache_order_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{"a device enabled while a message comes is pushed the next one", fun enabled/0},
	      {"a device disabled while a message comes is not", fun disabled/0}]
     end}.

enabled() ->
    with_service(
      fun() ->
	      during(fun enable/0, fun() -> ?assertEqual([], message()) end),
	      ?assertEqual([<<"node">>], message())
      end).

disabled() ->
    with_service(
      fun() ->
	      enable(),
	      ?assertEqual([<<"node">>], message()),
	      during(fun disable/0, fun() -> ?assertEqual([<<"node">>], message()) end),
	      ?assertEqual([], message())
      end).

%% CHANGE in a process of its own, its write held back until BETWEEN is over
during(Change, Between) ->
    Self = self(),
    Holder = spawn_link(
	       fun() ->
		       {atomic, ok} = mnesia:transaction(
					fun() ->
						mnesia:wread({push_session, {?USER, ?HOST}}),
						Self ! held,
						receive go -> ok end
					end)
	       end),
    receive held -> ok end,
    {Pid, Ref} = spawn_monitor(fun() -> ok = Change() end),
    wait_blocked(Pid),
    Between(),
    Holder ! go,
    receive {'DOWN', Ref, process, Pid, Reason} -> ?assertEqual(normal, Reason) end.

%% until it waits for Mnesia's lock, or to ask for it again
wait_blocked(Pid) ->
    case process_info(Pid, current_stacktrace) of
	{_, Stack} ->
	    case [F || {M, F, _, _} <- Stack, M == mnesia_locker orelse {M, F} == {mnesia_tm, restart}] of
		[_ | _] -> ok;
		[] -> timer:sleep(5), wait_blocked(Pid)
	    end;
	undefined -> error(not_held_back)
    end.

with_service(Fun) ->
    ok = ejabberd_router:register_route(?SERVICE, ?HOST),
    try Fun()
    after
	mod_push:remove_user(?USER, ?HOST),
	ejabberd_router:unregister_route(?SERVICE)
    end.

enable() ->
    phone(#push_enable{jid = jid:make(?SERVICE), node = <<"node">>, xdata = #xdata{type = submit}}).

disable() ->
    phone(#push_disable{jid = jid:make(?SERVICE), node = <<"node">>}).

%% The user's device asks for it, in a session of this process.
phone(El) ->
    JID = jid:make(?USER, ?HOST, <<"phone">>),
    SID = ejabberd_sm:make_sid(),
    ok = ejabberd_sm:open_session(SID, ?USER, ?HOST, <<"phone">>, 0, [{conn, c2s_tls}]),
    Answer = mod_push:process_iq(#iq{type = set, from = JID, to = jid:make(?USER, ?HOST), sub_els = [El]}),
    ejabberd_sm:close_session(SID, ?USER, ?HOST, <<"phone">>),
    ?assertMatch(#iq{type = result}, Answer),
    ok.

%% The nodes a message to the user, who is offline, is published for.
message() ->
    To = jid:make(?USER, ?HOST),
    Msg = #message{type = chat, from = jid:make(<<"bob">>, ?HOST), to = To, body = [#text{data = <<"hi">>}]},
    {offlined, _} = mod_push:offline_message({offlined, Msg}),
    published([]).

published(Nodes) ->
    receive
	{route, #iq{type = set, sub_els = [#pubsub{publish = #ps_publish{node = Node}}]} = IQ} ->
	    ejabberd_router:route(xmpp:make_iq_result(IQ)),
	    published([Node | Nodes])
    after 300 ->
	    Nodes
    end.
