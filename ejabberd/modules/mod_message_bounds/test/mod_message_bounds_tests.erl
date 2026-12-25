%%% mod_message_bounds' tests on an ejabberd started in this node
%%% (mod_message_bounds_tests.yml): a message just under and just over each
%%% bound at the three ways in, what the size does not hold for, and the
%%% answer. Live, between two servers: tests/message-bounds.sh.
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

%% pass | refused, the same at every way in (what a server or a component sends).
%% A client's answer goes down its stream, which a test has none of: the hook
%% itself is asked with errors, which get none (user_send_packet_hook).
way(user_send_packet, #message{from = #jid{lserver = Host}} = Msg) ->
    case mod_message_bounds:refused(Host, client, Msg) of true -> refused; false -> pass end;
way(Hook, Msg) ->
    judged(mod_message_bounds:Hook({Msg, st}), Msg, st).

judged({Msg, State}, Msg, State) -> pass;
judged({stop, {drop, State}}, _Msg, State) -> refused.

judge(Msg) ->
    [Same] = lists:usort([way(H, Msg) || H <- [user_send_packet, s2s_receive_packet, component_send_packet]]),
    Same.

%%--------------------------------------------------------------------
options() ->
    ?assertMatch(#{desc := _, opts := [_, _, _]}, mod_message_bounds:mod_doc()),
    ?assertEqual([262144, 4096, 64],
		 [gen_mod:get_module_opt(?HOST, mod_message_bounds, O) || O <- [max_size, max_elements, max_depth]]),
    ?assertEqual([], mod_message_bounds:depends(?HOST, #{})),
    ?assertEqual(ok, mod_message_bounds:reload(?HOST, #{}, #{})),
    ?assertEqual(ok, mod_message_bounds:stop(<<"nohost.example">>)).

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
    ?assertEqual(ok, mod_message_bounds:check(xmpp:encode(Msg), infinity, 4096, 64)),
    ?debugFmt("an OMEMO message to 2000 devices: ~b bytes", [bytes(Msg)]).

event(Item) -> el(<<"event">>, ?NS_PUBSUB_EVENT, [#xmlel{name = <<"items">>, attrs = [{<<"node">>, <<"n">>}], children = [el(<<"item">>, Item)]}]).
large() -> el(<<"pack">>, <<"test">>, [text(300000)]).

event() ->
    ?assertEqual(pass, judge(msg([event([large()])]))),
    ?assertEqual(refused, judge(msg([event([large()]), el(<<"body">>, [text(2)])]))),
    ?assertEqual(refused, judge(msg([event([large()]), el(<<"encrypted">>, <<"urn:xmpp:omemo:2">>, [])]))),
    ?assertEqual(refused, judge(msg([event([]), large()]))),
    ?assertEqual(refused, judge(msg([el(<<"event">>, <<"test">>, [large()])]))),
    ?assertEqual(refused, judge(msg([event([el(<<"a">>, []) || _ <- lists:seq(1, 4096)])]))),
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

archive() ->
    Result = el(<<"result">>, ?NS_MAM_2, [el(<<"forwarded">>, ?NS_FORWARD, [xmpp:encode(many(4097), ?NS_CLIENT), large()])]),
    Room = (msg([Result]))#message{from = jid:make(<<"room">>, ?HOST)},
    ?assertEqual(pass, way(s2s_receive_packet, Room)),
    ?assertEqual(pass, way(component_send_packet, Room)),
    ?assertEqual(refused, way(user_send_packet, Room)),
    ?assertEqual(refused, judge(msg([Result]))),
    ?assertEqual(refused, way(s2s_receive_packet, Room#message{sub_els = [Result, el(<<"body">>, [])]})).

wrapped() ->
    Forwarded = el(<<"forwarded">>, ?NS_FORWARD, [xmpp:encode(padded(262000), ?NS_CLIENT)]),
    ?assertEqual(refused, judge(msg([el(<<"privilege">>, ?NS_PRIVILEGE, [Forwarded])]))),
    ?assertEqual(refused, judge((padded(262145))#message{type = groupchat})).

%% <not-acceptable/> to the sender with the id and nothing else of it; none
%% to an error. What is sent goes to a route of the test's own.
answer() ->
    ejabberd_router:register_route(<<"peer.example">>, ?HOST),
    Peer = jid:make(<<"eve">>, <<"peer.example">>, <<"r">>),
    Bob = jid:make(<<"bob">>, ?HOST),
    Msg = (many(4097))#message{from = Peer, to = Bob, body = xmpp:mk_text(<<"hello">>), thread = #message_thread{data = <<"t">>}},
    [begin
	 {stop, {drop, st}} = mod_message_bounds:Hook({Msg, st}),
	 Err = receive {route, E} -> E after 5000 -> none end,
	 ?assertMatch(#message{type = error, id = <<"m1">>, from = Bob, to = Peer, body = [], thread = undefined}, Err),
	 ?assertMatch([_], (xmpp:encode(Err))#xmlel.children),
	 ?assertMatch(#stanza_error{type = modify, reason = 'not-acceptable', text = [#text{data = <<"The message is too large">>}]},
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
	P <- [#iq{type = set, id = <<"1">>, sub_els = Large}, #presence{sub_els = Large}]].

unloaded() ->
    Msg = many(4097),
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
