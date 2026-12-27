%%% ../22-sm-confirm-delivery.patch in an ejabberd started in this node: what
%%% becomes of a message for a session on another node that dies. The other
%%% node is a name in the session's pid; what would reach it is lost, as it
%%% is with a node just killed. tests/cluster-frozen.sh does it with real ones.
-module(sm_confirm_delivery_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("ejabberd_sm.hrl").

-define(HOST, <<"example.com">>).
-define(NODE, 'gone@example.invalid').

-export([offline/1]).

sm_confirm_delivery_test_() ->
    {setup, fun start/0, fun stop/1,
     {foreach, fun() -> empty(), session(<<"phone">>), confirms(?NODE) end,
      fun(_) -> [ejabberd_sm_mnesia:delete_session(S) || S <- ejabberd_sm_mnesia:get_sessions()] end,
      [{"a message the dead node had not dealt with goes to the offline storage", fun lost/0},
       {"in the order they came", fun order/0},
       {"to a full address too", fun full/0},
       {"one it had dealt with does not", fun confirmed/0},
       {"one its session gives back is confirmed too", fun given_back/0},
       {"another node's end is no matter", fun other_node/0},
       {"a node of an older version is sent its messages as ever", fun older/0},
       {"nodes tell each other that they confirm", fun greeting/0},
       {"while ejabberd stops a message is sent as ever", fun stopping/0},
       {"no more than a hundred thousand are kept", fun bound/0},
       {"nor more than 128 MiB of them", fun bytes/0},
      {"another session gets it", fun other_session/0},
       {"no stanza but a chat message is kept", fun not_kept/0},
       {"nor a copy", fun copies/0},
       {"nor anything with the option off", fun off/0},
       {"what could not be sent is routed again by the check", fun not_sent/0},
       {"what is too old is forgotten", fun forgotten/0}]}}.

start() ->
    Dir = test_runner:start_ejabberd(?MODULE),
    ok = ejabberd_auth:try_register(<<"ann">>, ?HOST, <<"secret">>),
    register(sm_confirm_delivery, spawn(fun() -> keep([]) end)),
    ejabberd_hooks:add(offline_message_hook, ?HOST, ?MODULE, offline, 10),
    Dir.

%% (the suites after this one have the same Mnesia)
stop(Dir) ->
    ejabberd_auth:remove_user(<<"ann">>, ?HOST),
    test_runner:stop_ejabberd(Dir).

lost() ->
    ejabberd_router:route(msg(<<"1">>)),
    sent(),
    ?assertEqual([], stored()),
    ?assertEqual(1, kept()),
    down(?NODE),
    ?assertEqual([<<"1">>], stored()),
    ?assertEqual(0, kept()).

order() ->
    Ids = [integer_to_binary(I) || I <- lists:seq(1, 50)],
    [ejabberd_router:route(msg(Id)) || Id <- Ids],
    sent(),
    down(?NODE),
    ?assertEqual(Ids, stored()).

full() ->
    ejabberd_router:route((msg(<<"1">>))#message{to = jid:make(<<"ann">>, ?HOST, <<"phone">>)}),
    down(?NODE),
    ?assertEqual([<<"1">>], stored()).

confirmed() ->
    ejabberd_router:route(msg(<<"1">>)),
    ejabberd_router:route(msg(<<"2">>)),
    [{_, Ref} | _] = lists:sort([{xmpp:get_id(M), R} || {R, _, _, _, M, _} <- entries()]),
    %% as the c2s of the other node does with the stanza it got
    ejabberd_sm:handed_over(xmpp:put_meta(msg(<<"1">>), handover, {node(), Ref})),
    ok = ejabberd_sm:handed_over(msg(<<"3">>)),
    down(?NODE),
    ?assertEqual([<<"2">>], stored()).

given_back() ->
    ejabberd_router:route(msg(<<"1">>)),
    [{Ref, _, _, _, M, _}] = entries(),
    clear(),
    self() ! {route, xmpp:put_meta(M, handover, {node(), Ref})},
    SID = {erlang:timestamp(), self()},
    ejabberd_c2s:bounce_message_queue(SID, jid:make(<<"ann">>, ?HOST, <<"phone">>)),
    ?assertEqual([<<"1">>], stored()),
    ?assertEqual(0, kept()).

other_node() ->
    ejabberd_router:route(msg(<<"1">>)),
    ejabberd_sm:node_left('another@example.invalid'),
    settled(),
    ?assertEqual([], stored()),
    ?assertEqual(1, kept()).

older() ->
    down(?NODE),
    session(<<"phone">>),
    ?assertMatch([{route, #message{meta = M}}] when not is_map_key(handover, M),
		 sent_to(fun() -> ejabberd_router:route(msg(<<"1">>)) end)),
    ?assertEqual(0, kept()),
    down(?NODE),
    ?assertEqual([], stored()).

%% nodes tell each other
greeting() ->
    down(?NODE),
    ?assertNot(ets:member(sm_handovers, {confirms, ?NODE})),
    Told = sent_by(whereis(ejabberd_sm), fun() -> ejabberd_sm ! {confirms, ?NODE, true}, settled() end),
    ?assertEqual([[{ejabberd_sm, ?NODE}, {confirms, node(), false}]], Told),
    ?assert(ets:member(sm_handovers, {confirms, ?NODE})),
    ?assertEqual([], sent_by(whereis(ejabberd_sm), fun() -> confirms(?NODE) end)),
    ?assertEqual([[{ejabberd_sm, ?NODE}, {confirms, node(), true}]],
		 sent_by(whereis(ejabberd_sm_mnesia),
			 fun() -> ejabberd_sm_mnesia ! {mnesia_system_event, {mnesia_up, ?NODE}},
				  _ = sys:get_state(ejabberd_sm_mnesia) end)).

%% ejabberd stops ejabberd_sm first, and then the sessions
stopping() ->
    ok = supervisor:terminate_child(ejabberd_sup, ejabberd_sm),
    try
	?assertEqual(undefined, ets:info(sm_handovers)),
	?assertMatch([{route, #message{id = <<"1">>}}],
		     sent_to(fun() -> ?assertEqual(ok, ejabberd_sm:route(msg(<<"1">>))) end)),
	?assertEqual(ok, ejabberd_sm:node_left(?NODE)),
	%% nor does a session here say that it has dealt with one, or route it
	Got = xmpp:put_meta(msg(<<"2">>), handover, {node(), make_ref()}),
	End = fun() ->
		      ok = ejabberd_sm:handed_over(Got),
		      self() ! {route, Got},
		      ok = ejabberd_c2s:bounce_message_queue({erlang:timestamp(), self()}, jid:make(<<"ann">>, ?HOST, <<"desk">>))
	      end,
	?assertEqual([], calls_in({ejabberd_cluster, send, 2}, End)),
	?assertEqual([], calls_in({ejabberd_router, route, 1}, End)),
	ejabberd_sm_mnesia ! {mnesia_system_event, {mnesia_down, 'another@example.invalid'}},
	?assertMatch({state}, sys:get_state(ejabberd_sm_mnesia))    % runs on
    after
	%% (it starts its backend itself, and not one that runs)
	ok = supervisor:terminate_child(ejabberd_backend_sup, ejabberd_sm_mnesia),
	ok = supervisor:delete_child(ejabberd_backend_sup, ejabberd_sm_mnesia),
	{ok, _} = supervisor:restart_child(ejabberd_sup, ejabberd_sm)
    end.

%% not without bound
bound() ->
    ets:insert(sm_handovers, [{I, ?NODE, erlang:monotonic_time(microsecond), true, none, 1} || I <- lists:seq(1, 100000)]),
    ?assertMatch([{route, _}], sent_to(fun() -> ejabberd_router:route(msg(<<"1">>)) end)),
    check(),
    ?assertEqual(100000, kept()),
    empty().

%% nor by their size: 128 MiB, and what is dealt with makes room again
bytes() ->
    ?assertEqual(0, held()),
    Big = binary:copy(<<"x">>, 8 * 1048576),
    [ejabberd_router:route((msg(<<"1">>))#message{body = [#text{data = Big}]}) || _ <- lists:seq(1, 20)],
    ?assertEqual(16, kept()),
    [Ref | _] = [R || {R, _, _, _, _, _} <- entries()],
    ejabberd_sm ! {handed_over, Ref},
    ejabberd_sm ! {handed_over, Ref},
    ?assertEqual(15, kept()),
    ?assertEqual(lists:sum([S || {_, _, _, _, _, S} <- entries()]), held()),
    ejabberd_router:route(msg(<<"2">>)),
    ?assertEqual(16, kept()),
    down(?NODE),
    ?assertEqual({0, 0}, {kept(), held()}).

%% the bytes that ejabberd_sm counts
held() -> counters:get(ets:lookup_element(sm_handovers, bytes, 2), 1).

%% no message and no node, as after the start
empty() ->
    counters:put(ets:lookup_element(sm_handovers, bytes, 2), 1, 0),
    ets:select_delete(sm_handovers, [{'$1', [{'=/=', {element, 1, '$1'}, bytes}], [true]}]).

other_session() ->
    ejabberd_router:route(msg(<<"1">>)),
    SID = ejabberd_sm:make_sid(),
    ok = ejabberd_sm:open_session(SID, <<"ann">>, ?HOST, <<"desk">>, 0, [{conn, c2s_tls}]),
    down(?NODE),
    receive {route, #message{id = Id}} -> ?assertEqual(<<"1">>, Id)
    after 1000 -> ?assert(false)
    end,
    ?assertEqual([], stored()),
    ejabberd_sm:close_session(SID, <<"ann">>, ?HOST, <<"desk">>).

not_kept() ->
    To = jid:make(<<"ann">>, ?HOST, <<"phone">>),
    [ejabberd_router:route(P)
     || P <- [(msg(<<"1">>))#message{type = headline, to = To},
	      (msg(<<"2">>))#message{type = groupchat, to = To},
	      #iq{type = result, id = <<"3">>, from = jid:make(<<"bob">>, ?HOST), to = To},
	      #presence{from = jid:make(<<"bob">>, ?HOST), to = To}]],
    ?assertEqual(0, kept()).

copies() ->
    To = jid:make(<<"ann">>, ?HOST, <<"phone">>),
    ejabberd_router:route(xmpp:put_meta((msg(<<"1">>))#message{to = To}, carbon_copy, true)),
    ?assertEqual(0, kept()),
    session(<<"tablet">>),
    ejabberd_router:route(msg(<<"2">>)),
    ?assertEqual(1, kept()).

off() ->
    ejabberd_config:set_option({sm_confirm_delivery, global}, false),
    try
	ejabberd_router:route(msg(<<"1">>)),
	?assertEqual(0, kept())
    after
	ejabberd_config:set_option({sm_confirm_delivery, global}, true)
    end.

not_sent() ->
    ejabberd_router:route(msg(<<"1">>)),
    check(),
    ?assertEqual([], stored()),
    age(6),
    clear(),
    check(),
    ?assertEqual([<<"1">>], stored()).

forgotten() ->
    ejabberd_router:route(msg(<<"1">>)),
    [{Ref, _, _, _, _, _}] = entries(),
    ets:update_element(sm_handovers, Ref, [{2, node()}, {4, true}]),
    check(),
    ?assertEqual(1, kept()),
    age(301),
    check(),
    ?assertEqual(0, kept()),
    ?assertEqual([], stored()).

%% As if the messages had got to the other node, which is not there
sent() -> sent([Ref || {Ref, _, _, _, _, _} <- entries()]).
sent(Refs) -> [ets:update_element(sm_handovers, Ref, {4, true}) || Ref <- Refs].

confirms(Node) ->
    ejabberd_sm ! {confirms, Node, false},
    _ = sys:get_state(ejabberd_sm).

%% What the sessions are sent by FUN, run in a process of its own
sent_to(Fun) -> [Term || [_Pid, Term] <- calls_in({ejabberd_c2s, route, 2}, Fun)].

calls_in(MFA, Fun) ->
    Self = self(),
    Pid = spawn_link(fun() -> receive go -> Fun(), Self ! {done, self()}, receive stop -> ok end end end),
    Calls = calls(Pid, MFA, fun() -> Pid ! go, receive {done, Pid} -> ok end end),
    Pid ! stop,
    Calls.
sent_by(Pid, Fun) -> calls(Pid, {ejabberd_cluster, send, 2}, Fun).

calls(Pid, MFA, Fun) ->
    1 = erlang:trace_pattern(MFA, true, []),
    erlang:trace(Pid, true, [call]),
    Fun(),
    erlang:trace(Pid, false, [call]),
    erlang:trace_pattern(MFA, false, []),
    traced().
traced() ->
    receive {trace, _, call, {_, _, Args}} -> [Args | traced()] after 100 -> [] end.

%% ann's session on RESOURCE, on the other node
session(Resource) ->
    clear(),
    SID = {erlang:timestamp(), foreign_pid()},
    ejabberd_sm_mnesia:set_session(
      #session{sid = SID, usr = {<<"ann">>, ?HOST, Resource}, us = {<<"ann">>, ?HOST}, priority = 0, info = []}).

clear() ->
    [mnesia:dirty_delete_object(S) || S <- ejabberd_sm_mnesia:get_sessions(), node(element(2, S#session.sid)) == ?NODE],
    _ = stored(),
    ok.

%% a pid of ?NODE's (the external term format's NEW_PID_EXT)
foreign_pid() ->
    Pid = binary_to_term(<<131, 88, (binary:part(term_to_binary(?NODE), 1, byte_size(term_to_binary(?NODE)) - 1))/binary,
			   (erlang:unique_integer([positive])):32, 0:32, 1:32>>),
    ?assertEqual(?NODE, node(Pid)),
    Pid.

down(Node) ->
    ejabberd_sm_mnesia ! {mnesia_system_event, {mnesia_down, Node}},
    _ = sys:get_state(ejabberd_sm_mnesia),
    settled().

check() ->
    ejabberd_sm ! check_handovers,
    settled().

age(Seconds) ->
    [ets:update_element(sm_handovers, Ref, {3, Time - Seconds * 1000000}) || {Ref, _, Time, _, _, _} <- entries()].

%% (what is routed again is routed by a process of its own)
settled() ->
    _ = sys:get_state(ejabberd_sm),
    timer:sleep(200).

kept() ->
    _ = sys:get_state(ejabberd_sm),
    length(ets:match(sm_handovers, {'$1', '_', '_', '_', '_', '_'})).

entries() -> ets:match_object(sm_handovers, {'_', '_', '_', '_', '_', '_'}).

msg(Id) ->
    #message{type = chat, id = Id, from = jid:make(<<"bob">>, ?HOST), to = jid:make(<<"ann">>, ?HOST), body = [#text{data = <<"hi">>}]}.

%% What came for the offline storage, by id
offline({_, #message{id = Id}}) ->
    sm_confirm_delivery ! {stored, Id},
    {stop, {offlined, #message{}}}.

stored() ->
    sm_confirm_delivery ! {give, self()},
    receive {ids, Ids} -> Ids end.

keep(Ids) ->
    receive
	{stored, Id} -> keep([Id | Ids]);
	{give, Pid} -> Pid ! {ids, lists:reverse(Ids)}, keep([])
    end.
