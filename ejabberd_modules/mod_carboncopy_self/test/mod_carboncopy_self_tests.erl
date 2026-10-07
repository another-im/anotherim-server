%%% mod_carboncopy_self's tests: the rules on their own first, then the
%%% hook folds on an ejabberd started in this node (stock mod_carboncopy
%%% and mod_mam, with mod_carboncopy_self hooked in). Each session of the
%%% account is a process that hands what ejabberd_sm routes to it on to the
%%% test, so the test sees every message and carbon each session gets.
-module(mod_carboncopy_self_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(HOST, <<"example.com">>).
-define(BOB, <<"bob@example.com/home">>).

j(S) -> jid:decode(S).

msg(From, To) -> msg(From, To, []).
msg(From, To, Els) ->
    #message{id = <<"m-", (integer_to_binary(erlang:unique_integer([positive])))/binary>>,
	     type = chat, from = j(From), to = j(To), body = [#text{data = <<"hi">>}], sub_els = Els}.

private(Msg) -> xmpp:has_subtag(Msg, #carbons_private{}).

%%--------------------------------------------------------------------
%% The rules
%%--------------------------------------------------------------------
%% JIDs need stringprep's NIF, which the xmpp application loads.
rules_test_() ->
    {setup, fun() -> {ok, _} = application:ensure_all_started(xmpp) end,
     [fun note_to_self/0, fun from_own_server/0, fun marker/0]}.

note_to_self() ->
    Ann = j(<<"ann@example.com/laptop">>),
    ?assert(mod_carboncopy_self:note_to_self(Ann, j(<<"ann@example.com">>))),
    %% compared prepped, as the router does
    ?assert(mod_carboncopy_self:note_to_self(Ann, j(<<"Ann@Example.COM">>))),
    %% a full JID, its own or another resource's, is not (the fork's third rule, dropped)
    ?assertNot(mod_carboncopy_self:note_to_self(Ann, j(<<"ann@example.com/phone">>))),
    ?assertNot(mod_carboncopy_self:note_to_self(Ann, j(<<"ann@example.com/laptop">>))),
    ?assertNot(mod_carboncopy_self:note_to_self(Ann, j(<<"bob@example.com">>))),
    ?assertNot(mod_carboncopy_self:note_to_self(Ann, j(<<"ann@other.example">>))),
    ?assertNot(mod_carboncopy_self:note_to_self(Ann, undefined)).

from_own_server() ->
    Ann = j(<<"ann@example.com/phone">>),
    %% the server itself, as mod_announce sends: bare domain, or with a resource
    ?assert(mod_carboncopy_self:from_own_server(Ann, j(<<"example.com">>))),
    ?assert(mod_carboncopy_self:from_own_server(Ann, j(<<"Example.COM/announce">>))),
    %% a contact on the same server, a gateway's domain, another server
    ?assertNot(mod_carboncopy_self:from_own_server(Ann, j(<<"bob@example.com">>))),
    ?assertNot(mod_carboncopy_self:from_own_server(Ann, j(<<"telegram.example.com">>))),
    ?assertNot(mod_carboncopy_self:from_own_server(Ann, j(<<"other.example">>))),
    ?assertNot(mod_carboncopy_self:from_own_server(Ann, undefined)).

marker() ->
    M = msg(<<"ann@example.com/laptop">>, <<"ann@example.com">>),
    Marked = mod_carboncopy_self:mark_if(true, M),
    ?assert(private(Marked)),
    ?assertEqual(M, mod_carboncopy_self:mark_if(false, M)),
    ?assertEqual(M, mod_carboncopy_self:strip(Marked)),
    %% the client's own <private/>: left as it is, and not taken off
    Own = msg(<<"ann@example.com/laptop">>, ?BOB, [#carbons_private{}]),
    ?assertEqual(Own, mod_carboncopy_self:mark_if(true, Own)),
    ?assertEqual(Own, mod_carboncopy_self:strip(Own)),
    %% what is not a message passes
    P = #presence{},
    ?assertEqual({P, #{}}, mod_carboncopy_self:user_send_packet({P, #{}})),
    ?assertEqual({P, #{}}, mod_carboncopy_self:user_receive_packet({P, #{}})),
    ?assertEqual({P, #{}}, mod_carboncopy_self:unmark({P, #{}})),
    ?assertEqual(pass, mod_carboncopy_self:store_mam_message(pass, u, s, p, n, chat, send, false)).

%%--------------------------------------------------------------------
%% On a running ejabberd
%%--------------------------------------------------------------------
ejabberd_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 30, {Name, F}}
	      || {Name, F} <- [{"the module's life", fun lifecycle/0},
			       {"to a contact: <sent/> carbons as before", fun sent_to_contact/0},
			       {"a note to self: no <sent/> carbon, delivered unmarked", fun note_to_self_flow/0},
			       {"the client's own <private/>", fun client_private/0},
			       {"an announcement: no <received/> carbon", fun announcement/0},
			       {"a contact's and a component's messages: carbons", fun received_carbons/0},
			       {"the archive never sees the marker", fun archive/0}]]
     end}.

%% A fresh account for each test (eunit runs each in its own process, and
%% a session lives on in ejabberd_sm after its process is gone), its
%% sessions with carbons on. {Resource, Priority}.
account(Resources) ->
    U = <<"u", (integer_to_binary(erlang:unique_integer([positive])))/binary>>,
    Test = self(),
    [begin
	 Pid = spawn_link(fun() -> session(Test, U, R, Prio) end),
	 receive {ready, Pid} -> ok end
     end || {R, Prio} <- Resources],
    U.

%% A session: opened and carbons enabled by its own process, as
%% ejabberd_sm wants (only the owner sets its info); then what reaches it
%% goes to the test, with its resource.
session(Test, U, R, Prio) ->
    ok = ejabberd_sm:open_session({erlang:timestamp(), self()}, U, ?HOST, R, Prio, []),
    Full = jid:make(U, ?HOST, R),
    #iq{type = result} = mod_carboncopy:iq_handler(
			   #iq{type = set, from = Full, to = jid:remove_resource(Full),
			       sub_els = [#carbons_enable{}]}),
    Test ! {ready, self()},
    forward(Test, R).

forward(Test, R) ->
    receive {route, Pkt} -> Test ! {got, R, Pkt} end,
    forward(Test, R).

full(U, R) -> <<U/binary, "@example.com/", R/binary>>.
bare(U) -> <<U/binary, "@example.com">>.

%% The folds as ejabberd_c2s runs them for the session From / Res; a
%% received message has been through ejabberd_sm's sm_receive_packet first
%% (mod_mam gives it its archive id there).
send(#message{from = From} = Msg) ->
    {Out, _} = ejabberd_hooks:run_fold(user_send_packet, ?HOST, {Msg, #{jid => From}}, []),
    Out.

receive_(Res, #message{to = To} = Msg) ->
    Msg1 = ejabberd_hooks:run_fold(sm_receive_packet, ?HOST, Msg, []),
    {Out, _} = ejabberd_hooks:run_fold(user_receive_packet, ?HOST,
				       {Msg1, #{jid => jid:replace_resource(To, Res)}}, []),
    Out.

%% What reached the sessions: {kind, resource}.
collect() ->
    receive
	{got, R, #message{sub_els = Els} = M} ->
	    Kind = case Els of
		       [#carbons_sent{}] -> sent;
		       [#carbons_received{}] -> received;
		       _ -> {message, M}
		   end,
	    [{Kind, R} | collect()]
    after 300 -> []
    end.

lifecycle() ->
    ?assert(gen_mod:is_loaded(?HOST, mod_carboncopy_self)),
    ?assertEqual([{mod_carboncopy, hard}], mod_carboncopy_self:depends(?HOST, [])),
    ?assertEqual([], mod_carboncopy_self:mod_options(?HOST)),
    ?assertMatch(#{desc := [_]}, mod_carboncopy_self:mod_doc()),
    ?assertEqual(ok, mod_carboncopy_self:reload(?HOST, #{}, #{})),
    ?assertEqual(ok, mod_carboncopy_self:stop(<<"elsewhere">>)).

sent_to_contact() ->
    U = account([{<<"laptop">>, 0}, {<<"phone">>, 0}, {<<"tablet">>, 0}]),
    Out = send(msg(full(U, <<"laptop">>), ?BOB)),
    ?assertNot(private(Out)),
    ?assertEqual([{sent, <<"phone">>}, {sent, <<"tablet">>}], lists:sort(collect())).

%% The phone and the laptop at the top priority, the tablet below: the
%% router gives the note to the first two, mod_carboncopy's <received/>
%% carbon gives it to the tablet.
note_to_self_flow() ->
    U = account([{<<"laptop">>, 5}, {<<"phone">>, 5}, {<<"tablet">>, 0}]),
    Out = send(msg(full(U, <<"laptop">>), bare(U))),
    ?assertEqual([], collect()),
    ?assertNot(private(Out)),
    ?assertEqual(error, maps:find(carboncopy_self, Out#message.meta)),
    ejabberd_router:route(Out),
    Delivered = collect(),
    ?assertEqual([<<"laptop">>, <<"phone">>], lists:sort([R || {{message, _}, R} <- Delivered])),
    [?assertNot(private(receive_(R, M))) || {{message, M}, R} <- Delivered],
    ?assertEqual([{received, <<"tablet">>}], collect()).

client_private() ->
    U = account([{<<"laptop">>, 0}, {<<"phone">>, 0}]),
    Out = send(msg(full(U, <<"laptop">>), ?BOB, [#carbons_private{}])),
    ?assert(private(Out)),
    ?assertEqual([], collect()).

announcement() ->
    U = account([{<<"laptop">>, 0}, {<<"phone">>, 0}, {<<"tablet">>, 0}]),
    [?assertNot(private(receive_(<<"phone">>, msg(From, full(U, <<"phone">>)))))
     || From <- [?HOST, <<"example.com/announce">>]],
    ?assertEqual([], collect()).

received_carbons() ->
    U = account([{<<"laptop">>, 0}, {<<"phone">>, 0}, {<<"tablet">>, 0}]),
    [begin
	 ?assertNot(private(receive_(<<"phone">>, msg(From, full(U, <<"phone">>))))),
	 ?assertEqual([{received, <<"laptop">>}, {received, <<"tablet">>}], lists:sort(collect()))
     end || From <- [?BOB, <<"gateway.example.com">>]].

%% mod_mam stores at 88, between our marking and unmarking: what reaches
%% its store, caught by a hook just before it, has no marker.
archive() ->
    U = account([{<<"laptop">>, 0}, {<<"phone">>, 0}]),
    Me = self(),
    Catch = fun(Pkt, _U, _S, _Peer, _Nick, _Type, Dir, _InMuc) -> Me ! {stored, Dir, Pkt}, Pkt end,
    ejabberd_hooks:add(store_mam_message, ?HOST, Catch, 99),
    try
	send(msg(full(U, <<"laptop">>), bare(U))),
	receive_(<<"phone">>, msg(?HOST, full(U, <<"phone">>))),
	Stored = [{Dir, private(P)} || {stored, Dir, P} <- stored()],
	?assertEqual([{recv, false}, {send, false}], lists:sort(Stored))
    after
	ejabberd_hooks:delete(store_mam_message, ?HOST, Catch, 99)
    end.

stored() ->
    receive {stored, _, _} = S -> [S | stored()] after 0 -> [] end.
