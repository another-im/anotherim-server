%%% ../27-stop-ends-sessions.patch in an ejabberd started in this node, with a
%%% real session: what becomes of the messages in its queue when ejabberd
%%% stops. The session is held still while they come.
-module(end_sessions_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include_lib("stdlib/include/ms_transform.hrl").

-define(HOST, <<"example.com">>).

-export([offline/1]).

end_sessions_test_() ->
    {setup, fun start/0, fun stop/1,
     [{"what is in a session's queue is archived before the session ends", fun queued/0},
      {"what a session that waits to be resumed has not acknowledged is stored, and nobody is notified again", fun hibernated/0},
      {"nor do two waiting sessions of one person leave it to each other", fun two/0},
      {"who signs in meanwhile is waited for too", fun late/0},
      {"one that does not end holds nobody up for longer than is said", fun bound/0},
      {"with nobody there it is done at once", fun nobody/0}]}.

start() ->
    Dir = test_runner:start_ejabberd(?MODULE),
    ok = ejabberd_auth:try_register(<<"ann">>, ?HOST, <<"secret">>),
    Dir.

%% (the suites after this one have the same Mnesia)
stop(Dir) ->
    ejabberd_auth:remove_user(<<"ann">>, ?HOST),
    test_runner:stop_ejabberd(Dir).

queued() ->
    {Socket, Pid} = sign_in(""),
    true = erlang:suspend_process(Pid),
    [ejabberd_router:route(msg(I)) || I <- lists:seq(1, 200)],
    ?assertEqual(0, archived()),
    Ender = spawn_monitor(fun() -> ok = ejabberd_sm:end_sessions(5000) end),
    timer:sleep(100),
    true = erlang:resume_process(Pid),
    ended(Ender),
    ?assertEqual(200, archived()),
    ?assertNot(is_process_alive(Pid)),
    ?assertEqual([], ejabberd_sm:get_user_resources(<<"ann">>, ?HOST)),
    ?assert(binary:match(rest(Socket), <<"system-shutdown">>) /= nomatch).

hibernated() ->
    {Socket, Pid} = sign_in("<enable xmlns='urn:xmpp:sm:3' resume='true'/>"),
    ejabberd_router:route(msg(1)),
    timer:sleep(100),
    gen_tcp:close(Socket),
    timer:sleep(100),
    ?assert(is_process_alive(Pid)),
    register(end_sessions_tests, self()),
    ejabberd_hooks:add(offline_message_hook, ?HOST, ?MODULE, offline, 10),
    ok = ejabberd_sm:end_sessions(5000),
    ejabberd_hooks:delete(offline_message_hook, ?HOST, ?MODULE, offline, 10),
    unregister(end_sessions_tests),
    ?assertNot(is_process_alive(Pid)),
    receive offline -> error(notified) after 0 -> ok end,
    ?assertEqual(1, mod_offline:count_offline_messages(<<"ann">>, ?HOST)),
    %% a client that reads no archive gets it as it signs in
    {Socket1, Pid1} = sign_in("", "<body>hi</body>"),
    ok = ejabberd_sm:end_sessions(5000),
    gen_tcp:close(Socket1),
    ?assertNot(is_process_alive(Pid1)).

two() ->
    Enable = "<enable xmlns='urn:xmpp:sm:3' resume='true'/>",
    {Socket, Pid} = sign_in(Enable),
    {Socket1, Pid1} = sign_in(<<"r1">>, Enable, "<presence"),
    ?assertEqual(0, mod_offline:count_offline_messages(<<"ann">>, ?HOST)),
    [ejabberd_router:route((msg(I))#message{to = jid:make(<<"ann">>, ?HOST, R)}) || {I, R} <- [{1, <<"r">>}, {2, <<"r1">>}]],
    timer:sleep(100),
    gen_tcp:close(Socket), gen_tcp:close(Socket1),
    timer:sleep(100),
    %% both are told before either ends
    [true = erlang:suspend_process(P) || P <- [Pid, Pid1]],
    Ender = spawn_monitor(fun() -> ok = ejabberd_sm:end_sessions(5000) end),
    timer:sleep(100),
    [true = erlang:resume_process(P) || P <- [Pid, Pid1]],
    ended(Ender),
    ?assertEqual(2, mod_offline:count_offline_messages(<<"ann">>, ?HOST)),
    ok = mod_offline:remove_user(<<"ann">>, ?HOST).

late() ->
    {_, Pid} = sign_in(""),
    true = erlang:suspend_process(Pid),
    Ender = spawn_monitor(fun() -> ok = ejabberd_sm:end_sessions(5000) end),
    timer:sleep(100),
    {_, Pid1} = sign_in(<<"r1">>, "", "<presence"),
    true = erlang:resume_process(Pid),
    ended(Ender),
    ?assertNot(is_process_alive(Pid1)).

offline(Acc) -> end_sessions_tests ! offline, Acc.

bound() ->
    {_, Pid} = sign_in(""),
    true = erlang:suspend_process(Pid),
    {T, ok} = timer:tc(fun() -> ejabberd_sm:end_sessions(500) end),
    ?assert(T >= 500000 andalso T < 1500000),
    ?assert(is_process_alive(Pid)),
    Ref = monitor(process, Pid),
    erlang:resume_process(Pid),
    receive {'DOWN', Ref, _, _, _} -> ok after 5000 -> error(alive) end.

nobody() ->
    {T, ok} = timer:tc(fun() -> ejabberd_sm:end_sessions(5000) end),
    ?assert(T < 500000).

ended({Pid, Ref}) ->
    receive {'DOWN', Ref, process, Pid, Reason} -> ?assertEqual(normal, Reason) after 10000 -> error(not_ended) end.

msg(I) ->
    #message{type = chat, id = integer_to_binary(I), from = jid:make(<<"bob">>, ?HOST), to = jid:make(<<"ann">>, ?HOST),
	     body = [#text{data = <<"hi">>}]}.

%% how many messages ann's archive has got since it was asked last
archived() ->
    N = length(mnesia:dirty_read(archive_msg, {<<"ann">>, ?HOST})),
    mnesia:dirty_delete(archive_msg, {<<"ann">>, ?HOST}),
    N.

%% ann signs in, sends EXTRA and is there; the socket and the session's process
sign_in(Extra) -> sign_in(Extra, "<presence").
sign_in(Extra, Want) -> sign_in(<<"r">>, Extra, Want).
sign_in(Resource, Extra, Want) ->
    _ = archived(),
    {ok, Socket} = gen_tcp:connect({127, 0, 0, 1}, 15222, [binary, {active, false}]),
    Header = "<?xml version='1.0'?><stream:stream to='example.com' version='1.0' xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams'>",
    say(Socket, Header, "</stream:features>"),
    say(Socket, ["<auth xmlns='urn:ietf:params:xml:ns:xmpp-sasl' mechanism='PLAIN'>", base64:encode(<<0, "ann", 0, "secret">>), "</auth>"], "<success"),
    say(Socket, Header, "</stream:features>"),
    say(Socket, ["<iq type='set' id='b'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><resource>", Resource, "</resource></bind></iq>"], "</iq>"),
    Extra == "" orelse say(Socket, Extra, "<enabled"),
    say(Socket, "<presence/>", Want),
    {Socket, ejabberd_sm:get_session_pid(<<"ann">>, ?HOST, Resource)}.

say(Socket, Data, Want) ->
    ok = gen_tcp:send(Socket, Data),
    hear(Socket, list_to_binary(Want), <<>>).

hear(Socket, Want, Got) ->
    case binary:match(Got, Want) of
	nomatch ->
	    {ok, More} = gen_tcp:recv(Socket, 0, 5000),
	    hear(Socket, Want, <<Got/binary, More/binary>>);
	_ -> ok
    end.

rest(Socket) ->
    case gen_tcp:recv(Socket, 0, 2000) of
	{ok, More} -> <<More/binary, (rest(Socket))/binary>>;
	{error, _} -> <<>>
    end.
