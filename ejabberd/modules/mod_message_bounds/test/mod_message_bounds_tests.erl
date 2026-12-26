%%% mod_message_bounds' tests on an ejabberd started in this node
%%% (mod_message_bounds_tests.yml): a message just under and just over each
%%% bound at the three ways in, what the size does not hold for, and the
%%% answer. Live, between two servers: tests/message-bounds.sh.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_message_bounds_tests).
-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(HOST, <<"example.com">>).
-define(SMALL, <<"small.example">>).
-define(OFF, <<"off.example">>).

ejabberd_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 30, {Name, F}}
	      || {Name, F} <- [{"the module's options", fun options/0},
			       {"the size", fun size/0},
			       {"the elements", fun elements/0},
			       {"the depth", fun depth/0},
			       {"0 is no limit", fun off/0},
			       {"a host's own numbers", fun small/0},
			       {"two thousand devices", fun devices/0},
			       {"a pubsub event is its content", fun event/0},
			       {"MUC/Sub's event by the message inside", fun mucsub/0},
			       {"a carbon by the message inside", fun carbon/0},
			       {"an archive's result", fun archive/0},
			       {"another server and a component have a margin", fun margin/0},
			       {"an iq that publishes", fun publish/0},
			       {"any other iq", fun iq/0},
			       {"a stanza that cannot be decoded", fun undecoded/0},
			       {"presence", fun presence/0},
			       {"attributes", fun attributes/0},
			       {"the log", fun log/0},
			       {"wrapped messages count whole", fun wrapped/0},
			       {"the answer", fun answer/0},
			       {"the client's hook", fun user_send_packet_hook/0},
			       {"other stanzas", fun others/0},
			       {"a host without the module", fun unloaded/0},
			       {"what it costs", fun cost/0}]]
     end}.

%%--------------------------------------------------------------------
el(Name, Els) -> #xmlel{name = Name, children = Els}.
el(Name, NS, Els) -> #xmlel{name = Name, attrs = [{<<"xmlns">>, NS}], children = Els}.
text(N) -> {xmlcdata, binary:copy(<<"a">>, N)}.

msg(Els) -> msg(Els, ?HOST).
msg(Els, Host) ->
    #message{type = chat, id = <<"m1">>, from = jid:make(<<"ann">>, Host, <<"phone">>),
	     to = jid:make(<<"bob">>, Host), sub_els = Els}.

bytes(Msg) -> byte_size(fxml:element_to_binary(xmpp:encode(Msg))).

%% Msg with a payload of filler (F(N) with N bytes of it) that makes it Size bytes.
sized(Size, F) ->
    Msg = F(Size - bytes(F(0))),
    ?assertEqual(Size, bytes(Msg)),
    Msg.

padded(Size) -> padded(Size, ?HOST).
padded(Size, Host) -> sized(Size, fun(N) -> msg([el(<<"pad">>, <<"test">>, [text(N)])], Host) end).

%% A message of N elements in all; one of N levels.
many(N) -> msg([el(<<"a">>, []) || _ <- lists:seq(2, N)]).
deep(N) -> msg([lists:foldl(fun(_, El) -> el(<<"a">>, [El]) end, el(<<"a">>, []), lists:seq(3, N))]).

%% pass | refused, or no_store: passed on with that hint added. A client's
%% answer goes down its stream, which a test has none of: the hook itself is
%% asked with errors, which get none (user_send_packet_hook).
way(user_send_packet, Msg) ->
    #jid{lserver = Host} = xmpp:get_from(Msg),
    case mod_message_bounds:verdict(Host, client, Msg) of refused -> refused; {pass, Msg} -> pass; {pass, _} -> no_store end;
way(Hook, Msg) ->
    judged(mod_message_bounds:Hook({Msg, st}), Msg, st).

judged({Msg, State}, Msg, State) -> pass;
judged({stop, {drop, State}}, _Msg, State) -> refused;
judged({#message{sub_els = Els} = New, State}, #message{sub_els = Old} = Msg, State) ->
    ?assertEqual(Msg, New#message{sub_els = Old}),
    [?assertEqual(1, length([E || E <- (xmpp:encode(New))#xmlel.children, E == el(H, ?NS_HINTS, [])])) || H <- [<<"no-store">>, <<"no-copy">>]],
    ?assert(length(Els) =< length(Old) + 2),
    no_store.

%% A client's; and by the default numbers with no margin what a client may.
judge(Msg) ->
    way(user_send_packet, Msg).
others(Msg) ->
    [Same] = lists:usort([way(H, Msg) || H <- [s2s_receive_packet, component_send_packet]]),
    Same.

%%--------------------------------------------------------------------
options() ->
    ?assertMatch(#{desc := _, opts := [_, _, _]}, mod_message_bounds:mod_doc()),
    ?assertEqual([262144, 4096, 64],
		 [gen_mod:get_module_opt(?HOST, mod_message_bounds, O) || O <- [max_size, max_elements, max_depth]]),
    ?assertEqual([], mod_message_bounds:depends(?HOST, #{})),
    ?assertEqual(ok, mod_message_bounds:reload(?HOST, #{}, #{})),
    ?assertEqual(ok, mod_message_bounds:stop(<<"nohost.example">>)),
    %% before every other hook: another's refusal may repeat the stanza
    {ok, Hooks} = mod_message_bounds:start(?HOST, #{}),
    [?assert(element(4, H) < 0) || H <- Hooks].

size() ->
    ?assertEqual(pass, judge(padded(262144))),
    ?assertEqual(refused, judge(padded(262145))),
    %% a client's own, with no address; and text between the elements
    ?assertEqual(refused, way(user_send_packet, (padded(262200))#message{to = undefined})),
    ?assertEqual(refused, judge(msg([text(2), large()]))).

elements() ->
    ?assertEqual(pass, judge(many(4096))),
    ?assertEqual(refused, judge(many(4097))).

depth() ->
    ?assertEqual(pass, judge(deep(64))),
    ?assertEqual(refused, judge(deep(65))).

off() ->
    On = fun(#message{from = F, to = T} = M) -> M#message{from = F#jid{server = ?OFF, lserver = ?OFF}, to = T#jid{server = ?OFF, lserver = ?OFF}} end,
    [?assertEqual(pass, judge(On(M))) || M <- [padded(262200), many(4097), deep(65)]].

small() ->
    ?assertEqual(pass, judge(padded(2000, ?SMALL))),
    ?assertEqual(refused, judge(padded(2001, ?SMALL))).

%% OMEMO, a key a device: as large as an ordinary one's (132 characters).
devices() ->
    Keys = [#xmlel{name = <<"key">>, attrs = [{<<"rid">>, integer_to_binary(2147480000 + I)}], children = [text(132)]}
	    || I <- lists:seq(1, 2000)],
    Msg = msg([el(<<"encrypted">>, <<"eu.siacs.conversations.axolotl">>, [el(<<"header">>, Keys), el(<<"payload">>, [text(100)])])]),
    ?assertEqual(ok, mod_message_bounds:check(message, xmpp:encode(Msg), [infinity, {4096, 0}, 64])),
    ?debugFmt("an OMEMO message to 2000 devices: ~b bytes", [bytes(Msg)]).

event(Item) -> el(<<"event">>, ?NS_PUBSUB_EVENT, [#xmlel{name = <<"items">>, attrs = [{<<"node">>, <<"n">>}], children = [el(<<"item">>, Item)]}]).
large() -> el(<<"pack">>, <<"test">>, [text(300000)]).

%% As a client publishes it: nine elements a sticker.
pack(N) ->
    Sticker = el(<<"item">>, [el(<<"file">>, <<"urn:xmpp:file:metadata:0">>, [el(T, [text(10)]) || T <- [<<"media-type">>, <<"desc">>, <<"size">>, <<"dimensions">>, <<"hash">>]]),
			      el(<<"sources">>, <<"urn:xmpp:sfs:0">>, [el(<<"url-data">>, <<"http://jabber.org/protocol/url-data">>, [])])]),
    el(<<"pack">>, <<"urn:xmpp:stickers:0">>, lists:duplicate(N, Sticker)).

event() ->
    ?assertEqual(pass, judge(msg([event([large()])]))),
    ?assertEqual(refused, judge(msg([event([large()]), el(<<"body">>, [text(2)])]))),
    ?assertEqual(refused, judge(msg([event([large()]), el(<<"encrypted">>, <<"urn:xmpp:omemo:2">>, [])]))),
    ?assertEqual(refused, judge(msg([event([]), large()]))),
    ?assertEqual(refused, judge(msg([el(<<"event">>, <<"test">>, [large()])]))),
    %% twice the elements, a pack of 512 stickers and more: message, event, items and item, and the rest
    Many = fun(N) -> [el(<<"a">>, []) || _ <- lists:seq(1, N)] end,
    ?assertEqual(pass, judge(msg([event([pack(512)])]))),
    ?assertEqual(pass, judge(msg([event(Many(8188))]))),
    ?assertEqual(refused, judge(msg([event(Many(8189))]))),
    ?assertEqual(pass, others(msg([event(Many(8188 + 64))]))),
    ?assertEqual(refused, others(msg([event(Many(8189 + 64))]))),
    ?assertEqual(refused, judge(msg([event(Many(4200)), el(<<"body">>, [text(2)])]))),
    %% what is beside it: no more than any message has
    ?assertEqual(pass, judge(msg([event([pack(300)]) | Many(4095)]))),
    ?assertEqual(refused, judge(msg([event([]) | Many(4096)]))),
    ?assertEqual(refused, judge(msg([event([el(<<"message">>, ?NS_CLIENT, Many(4200))])]))),
    ?assertEqual(refused, judge(msg([event([hd((deep(63))#message.sub_els)])]))).

mucsub() ->
    Inner = fun(M) -> event([xmpp:encode(M, ?NS_CLIENT)]) end,
    ?assertEqual(pass, judge(msg([Inner(padded(262000))]))),
    ?assert(bytes(msg([Inner(padded(262000))])) > 262144),
    ?assertEqual(refused, judge(msg([Inner(padded(262200))]))),
    ?assertEqual(pass, judge(msg([Inner(msg([event([large()])]))]))),
    ?assertEqual(refused, judge(msg([Inner(padded(1000)), large()]))).

carbon() ->
    Carbon = fun(Name, M) -> el(Name, ?NS_CARBONS_2, [el(<<"forwarded">>, ?NS_FORWARD, [xmpp:encode(M, ?NS_CLIENT)])]) end,
    [begin
	 ?assertEqual(pass, judge(msg([Carbon(Name, padded(262000))]))),
	 ?assertEqual(refused, judge(msg([Carbon(Name, padded(262200))]))),
	 ?assertEqual(pass, judge(msg([Carbon(Name, msg([event([large()])]))]))),
	 ?assertEqual(refused, judge(msg([Carbon(Name, padded(1000)), large()])))
     end || Name <- [<<"received">>, <<"sent">>]],
    ?assertEqual(refused, judge(msg([el(<<"sent">>, ?NS_CARBONS_2, []), large()]))).

%% Not looked at: what an archive sends, a <result/> alone (or with hints not
%% to keep it) from an address without a resource to a session that is
%% there, or to another server. Past a bound it is passed on not to be kept.
archive() ->
    SID = {misc:unique_timestamp(), self()},
    ejabberd_sm:open_session(SID, <<"bob">>, ?HOST, <<"phone">>, []),
    Result = fun(Els) -> el(<<"result">>, ?NS_MAM_2, [el(<<"forwarded">>, ?NS_FORWARD, Els)]) end,
    Over = Result([xmpp:encode(many(4200), ?NS_CLIENT)]),
    Msg = (msg([Over]))#message{from = jid:make(<<"room">>, ?HOST), to = jid:make(<<"bob">>, ?HOST, <<"phone">>)},
    Hint = fun(Name) -> el(Name, ?NS_HINTS, []) end,
    ?assertEqual(no_store, others(Msg)),
    ?assertEqual(no_store, others(Msg#message{sub_els = [Over, Hint(<<"no-copy">>)]})),
    ?assertEqual(no_store, others(Msg#message{sub_els = [Over, Hint(<<"no-store">>)]})),
    ?assertEqual(pass, others(Msg#message{sub_els = [Over, Hint(<<"no-store">>), Hint(<<"no-copy">>)]})),
    ?assertEqual(no_store, others(Msg#message{to = jid:make(<<"eve">>, <<"other.example">>, <<"r">>)})),
    ejabberd_router:register_route(<<"rooms.example.com">>, ?HOST),
    ?assertEqual(refused, others(Msg#message{to = jid:make(<<"hall">>, <<"rooms.example.com">>, <<"bob">>)})),
    ejabberd_router:unregister_route(<<"rooms.example.com">>),
    ?assertEqual(pass, others(Msg#message{sub_els = [Result([xmpp:encode(many(100), ?NS_CLIENT)])]})),
    [?assertEqual(refused, others(M))
     || M <- [Msg#message{to = jid:make(<<"bob">>, ?HOST)},			% nobody asked from there
	      Msg#message{to = jid:make(<<"bob">>, ?HOST, <<"nobody">>)},	% there, but not by that resource
	      Msg#message{to = jid:make(<<"dan">>, ?HOST, <<"phone">>)},	% away
	      Msg#message{from = jid:make(<<"room">>, ?HOST, <<"x">>)},
	      Msg#message{sub_els = [Over, Hint(<<"store">>)]},
	      Msg#message{sub_els = [Over, el(<<"no-store">>, <<"test">>, [])]},
	      Msg#message{sub_els = [Over, Over]},
	      Msg#message{subject = xmpp:mk_text(<<"s">>)},
	      Msg#message{body = xmpp:mk_text(<<"b">>)},
	      Msg#message{sub_els = [el(<<"result">>, ?NS_MAM_2, []), el(<<"a">>, (many(4200))#message.sub_els)]}]],
    ?assertEqual(refused, way(user_send_packet, Msg)),
    %% but for the depth: message, result, forwarded and the message in it
    Deep = fun(N) -> Msg#message{sub_els = [Result([xmpp:encode(deep(N - 3), ?NS_CLIENT)])]} end,
    ?assertEqual(pass, others(Deep(72))),
    ?assertEqual(refused, others(Deep(73))),
    ejabberd_sm:close_session(SID, <<"bob">>, ?HOST, <<"phone">>),
    ?assertEqual(refused, others(Msg)).

%% A room service elsewhere adds its own to a line of the most a client may send.
margin() ->
    ?assertEqual(pass, others(many(4096 + 64))),
    ?assertEqual(refused, others(many(4096 + 65))),
    ?assertEqual(pass, others(deep(64 + 8))),
    ?assertEqual(refused, others(deep(64 + 9))),
    ?assertEqual(pass, others(padded(262144 + 4096))),
    ?assertEqual(refused, others(padded(262144 + 4097))).

%% It becomes a message to others: the elements and the depth, not the size.
publish() ->
    IQ = fun(Type, Els) -> #iq{type = Type, id = <<"i1">>, from = jid:make(<<"ann">>, ?HOST, <<"p">>), to = jid:make(<<"ann">>, ?HOST), sub_els = Els} end,
    Item = fun(Els) -> el(<<"item">>, Els) end,
    Pubsub = fun(Name, Els) -> el(<<"pubsub">>, ?NS_PUBSUB, [el(Name, [Item(Els)])]) end,
    Many = fun(N) -> [el(<<"a">>, []) || _ <- lists:seq(1, N)] end,
    [Deep] = (deep(64))#message.sub_els,		% 63 levels of its own
    Publish = fun(Els) -> IQ(set, [Pubsub(<<"publish">>, Els)]) end,
    ?assertEqual(pass, judge(Publish([pack(512)]))),
    ?assertEqual(pass, judge(Publish(Many(8188)))),
    ?assertEqual(refused, judge(Publish(Many(8189)))),
    ?assertEqual(refused, judge(Publish([Deep]))),
    ?assertEqual(pass, judge(Publish([large()]))),
    ?assertEqual(pass, others(Publish(Many(8188 + 64)))),
    ?assertEqual(refused, others(Publish(Many(8189 + 64)))),
    %% a component's as the user (XEP-0356)
    Inner = #xmlel{name = <<"iq">>, attrs = [{<<"xmlns">>, ?NS_CLIENT}, {<<"type">>, <<"set">>}], children = [Pubsub(<<"publish">>, Many(8300))]},
    ?assertEqual(refused, others(IQ(set, [el(<<"privileged_iq">>, <<"urn:xmpp:privilege:2">>, [Inner])]))),
    [?assertEqual(pass, judge(M)) || M <- [IQ(get, [Pubsub(<<"publish">>, Many(8300))]), IQ(set, [Pubsub(<<"retract">>, Many(8300))]),
					  IQ(set, [el(<<"query">>, <<"test">>, Many(4200))]), IQ(result, [])]],
    %% the answer
    ejabberd_router:register_route(<<"peer.example">>, ?HOST),
    Peer = jid:make(<<"eve">>, <<"peer.example">>, <<"r">>),
    {stop, {drop, st}} = mod_message_bounds:s2s_receive_packet({(Publish(Many(8300)))#iq{from = Peer}, st}),
    Err = receive {route, E} -> E after 5000 -> none end,
    ejabberd_router:unregister_route(<<"peer.example">>),
    ?assertMatch(#iq{type = error, id = <<"i1">>, to = Peer}, Err),
    ?assertMatch(#stanza_error{type = modify, reason = 'policy-violation'}, xmpp:get_error(Err)),
    ?assertMatch([_], (xmpp:encode(Err))#xmlel.children).

%% The depth alone, of every type; an answer to a request, none to an answer.
iq() ->
    ejabberd_router:register_route(<<"peer.example">>, ?HOST),
    Peer = jid:make(<<"eve">>, <<"peer.example">>, <<"r">>),
    IQ = fun(Type, Levels) ->
		 [#xmlel{children = [Els]}] = [xmpp:encode(deep(Levels))],
		 #iq{type = Type, id = <<"i1">>, from = Peer, to = jid:make(<<"bob">>, ?HOST, <<"phone">>), sub_els = [Els]}
	 end,
    [begin
	 M = IQ(Type, 64),
	 ?assertEqual({pass, M}, mod_message_bounds:verdict(?HOST, client, M)),
	 ?assertEqual(refused, mod_message_bounds:verdict(?HOST, client, IQ(Type, 65))),
	 ?assertEqual(pass, others(IQ(Type, 72))),
	 {stop, {drop, st}} = mod_message_bounds:s2s_receive_packet({IQ(Type, 73), st}),
	 Err = receive {route, E} -> E after 200 -> none end,
	 case lists:member(Type, [get, set]) of
	     true ->
		 ?assertMatch(#iq{type = error, id = <<"i1">>, to = Peer}, Err),
		 ?assertMatch(#stanza_error{type = modify, reason = 'policy-violation'}, xmpp:get_error(Err)),
		 ?assertMatch([_], (xmpp:encode(Err))#xmlel.children);
	     false ->
		 ?assertEqual(none, Err)
	 end
     end || Type <- [get, set, result, error]],
    ejabberd_router:unregister_route(<<"peer.example">>),
    ?assertEqual(pass, judge((IQ(get, 3))#iq{from = jid:make(<<"ann">>, ?HOST), sub_els = [el(<<"q">>, <<"test">>, (many(8300))#message.sub_els)]})).

%% ejabberd answers it with all that is in it before any packet's hook: past
%% the depth the stream ends instead (a send of a test's state is a badarg).
undecoded() ->
    El = fun(N) -> (xmpp:encode(deep(N)))#xmlel{name = <<"iq">>} end,
    C2S = #{lserver => ?HOST, owner => none, stream_state => established}, S2S = (maps:remove(lserver, C2S))#{server_host => ?HOST},
    [begin
	 ?assertEqual(State, mod_message_bounds:Hook(State, El(Most), {error, why})),
	 ?assertEqual(State, mod_message_bounds:Hook(State, El(Most + 1), #iq{type = get})),
	 ?assertEqual(State, mod_message_bounds:Hook(State, (El(Most + 1))#xmlel{name = <<"other">>}, {error, why})),
	 ?assertError(_, mod_message_bounds:Hook(State, El(Most + 1), {error, why})),
	 %% nor is a packet's hook asked before the session
	 Before = State#{stream_state => wait_for_bind},
	 ?assertEqual(Before, mod_message_bounds:Hook(Before, El(Most), #iq{type = get})),
	 ?assertError(_, mod_message_bounds:Hook(Before, El(Most + 1), #iq{type = get}))
     end || {Hook, State, Most} <- [{c2s_handle_recv, C2S, 64}, {s2s_in_handle_recv, S2S, 72}, {s2s_out_handle_recv, S2S, 72}]],
    Sent = mod_message_bounds:undecoded(?HOST, client, El(65), st, fun(Err) -> {sent, Err} end),
    ?assertMatch({stop, {sent, #stream_error{reason = 'policy-violation'}}}, Sent),
    ?assertEqual(st, mod_message_bounds:undecoded(<<"nohost.example">>, client, El(65), st, fun(Err) -> Err end)).

%% The same bounds, and nobody is told.
presence() ->
    ejabberd_router:register_route(<<"peer.example">>, ?HOST),
    Pres = fun(Type, Els) -> #presence{type = Type, from = jid:make(<<"eve">>, <<"peer.example">>), to = jid:make(<<"bob">>, ?HOST), sub_els = Els} end,
    [begin
	 ?assertEqual(pass, others(Pres(Type, (many(4000))#message.sub_els))),
	 ?assertEqual(refused, others(Pres(Type, (many(4200))#message.sub_els))),
	 ?assertEqual(refused, others(Pres(Type, (deep(80))#message.sub_els))),
	 ?assertEqual(refused, others(Pres(Type, [large()])))
     end || Type <- [subscribe, available]],
    receive {route, _} = R -> ?assertEqual(none, R) after 200 -> ok end,
    ejabberd_router:unregister_route(<<"peer.example">>),
    State = #{lserver => ?HOST},
    ?assertEqual({stop, {drop, State}}, mod_message_bounds:user_send_packet({Pres(available, (many(4200))#message.sub_els), State})).

%% As many attributes as elements, all together.
attributes() ->
    Attrs = fun(N) -> msg([#xmlel{name = <<"a">>, attrs = [{<<"a", (integer_to_binary(I))/binary>>, <<"1">>} || I <- lists:seq(1, N)]}]) end,
    ?assertEqual(pass, judge(Attrs(4000))),
    ?assertEqual(refused, judge(Attrs(4097))).

%% Five lines a minute, then one that says how many there were.
log() ->
    mod_message_bounds:log_line(999998),
    mod_message_bounds:log_line(999999),
    ?assertEqual([{true, 0}, {true, 0}, {true, 0}, {true, 0}, {true, 0}, false, false],
		 [mod_message_bounds:log_line(1000000) || _ <- lists:seq(1, 7)]),
    ?assertEqual({true, 2}, mod_message_bounds:log_line(1000001)),
    ?assertEqual({true, 0}, mod_message_bounds:log_line(1000002)).

wrapped() ->
    Forwarded = el(<<"forwarded">>, ?NS_FORWARD, [xmpp:encode(padded(262000), ?NS_CLIENT)]),
    ?assertEqual(refused, judge(msg([el(<<"privilege">>, ?NS_PRIVILEGE, [Forwarded])]))),
    ?assertEqual(refused, judge((padded(262150))#message{type = groupchat})).

%% <policy-violation/> to the sender with the id and nothing else of it; none
%% to an error. What is sent goes to a route of the test's own.
answer() ->
    ejabberd_router:register_route(<<"peer.example">>, ?HOST),
    Peer = jid:make(<<"eve">>, <<"peer.example">>, <<"r">>),
    Bob = jid:make(<<"bob">>, ?HOST),
    Msg = (many(4200))#message{from = Peer, to = Bob, body = xmpp:mk_text(<<"hello">>), thread = #message_thread{data = <<"t">>}},
    [begin
	 {stop, {drop, st}} = mod_message_bounds:Hook({Msg, st}),
	 Err = receive {route, E} -> E after 5000 -> none end,
	 ?assertMatch(#message{type = error, id = <<"m1">>, from = Bob, to = Peer, body = [], thread = undefined}, Err),
	 ?assertMatch([_], (xmpp:encode(Err))#xmlel.children),
	 ?assertMatch(#stanza_error{type = modify, reason = 'policy-violation', text = [#text{data = <<"The message is too large">>}]},
		      xmpp:get_error(Err)),
	 {stop, {drop, st}} = mod_message_bounds:Hook({Msg#message{type = error}, st}),
	 receive {route, _} = R -> ?assertEqual(none, R) after 200 -> ok end
     end || Hook <- [s2s_receive_packet, component_send_packet]],
    ejabberd_router:unregister_route(<<"peer.example">>),
    %% a client's message to itself, with no address
    Self = Msg#message{from = jid:make(<<"ann">>, ?HOST, <<"phone">>), to = undefined},
    #message{from = From} = mod_message_bounds:answer(Self, fun(E) -> E end, st),
    ?assertEqual(<<"ann@example.com">>, jid:encode(From)).

user_send_packet_hook() ->
    State = #{lserver => ?HOST},
    [?assertEqual(Want, judged(mod_message_bounds:user_send_packet({M#message{type = error}, State}), M#message{type = error}, State))
     || {Want, M} <- [{pass, many(4096)}, {refused, many(4097)}]].

others() ->
    Large = [large()],
    [?assertEqual({P, #{lserver => ?HOST}}, mod_message_bounds:H({P, #{lserver => ?HOST}}))
     || H <- [user_send_packet, s2s_receive_packet, component_send_packet],
	P <- [#iq{type = set, id = <<"1">>, from = jid:make(<<"ann">>, ?HOST), to = jid:make(?HOST), sub_els = Large}, #stream_error{}]].

unloaded() ->
    Msg = many(4200),
    ok = gen_mod:stop_module(?OFF, mod_message_bounds),
    Off = Msg#message{from = jid:make(<<"ann">>, ?OFF, <<"p">>), to = jid:make(<<"bob">>, ?OFF)},
    ?assertEqual(pass, judge(Off)),
    ?assertEqual(refused, way(component_send_packet, Msg)),	% the hook of every host stays
    %% an address of no host of ours is judged by the first host's numbers
    ?assertEqual(refused, way(s2s_receive_packet, Msg#message{to = jid:make(<<"nohost.example">>)})).

cost() ->
    Msg = msg([el(<<"active">>, ?NS_CHATSTATES, []), el(<<"request">>, <<"urn:xmpp:receipts">>, [])]),
    Text = Msg#message{body = xmpp:mk_text(binary:copy(<<"word ">>, 40))},
    N = 10000,
    {Us, _} = timer:tc(fun() -> [mod_message_bounds:user_send_packet({Text, #{lserver => ?HOST}}) || _ <- lists:seq(1, N)] end),
    ?debugFmt("an ordinary message of ~b bytes: ~.1f us", [bytes(Text), Us / N]).
