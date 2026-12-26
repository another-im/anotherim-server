%%% mod_registration's tests on an ejabberd started in this node
%%% (mod_registration_tests.yml: a host a choice): what a stream is offered,
%%% asked and told by each way, and which addresses count as the operator's
%%% network.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_registration_tests).
-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(OUT, {203, 0, 113, 5}).
-define(LAN, {192, 168, 1, 20}).
-define(INVITED, <<"Registration on this server is by invitation only">>).
-define(OR_LAN, <<"Registration on this server is by invitation, or from its own network">>).
-define(OWN, <<"Registration on this server is from its own network only">>).
-define(NO_INVITES, <<"Invitations make no accounts on this server">>).
-define(CLOSED, <<"Registration is closed on this server">>).

ejabberd_test_() ->
    {setup,
     fun() ->
	     Dir = test_runner:start_ejabberd(?MODULE),
	     [ejabberd_hooks:add(c2s_filter_send, H, fun caught/1, 1) || H <- ejabberd_option:hosts()],
	     Dir
     end,
     fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 60, {Name, F}}
	      || {Name, F} <- [{"the module's options", fun options/0},
			       {"by invitation only", fun invite/0},
			       {"an invitation is judged when the account is made too", fun number/0},
			       {"behind the proof of work", fun captcha/0},
			       {"from the operator's network", fun lan/0},
			       {"the addresses that count, and those that only look like it", fun addresses/0},
			       {"several ways: who has one is not asked for another", fun several/0},
			       {"open to everybody", fun open/0},
			       {"closed", fun closed/0},
			       {"a fault of ours refuses, and tells no password", fun fault/0},
			       {"what is no registration is left alone", fun others/0}]]
     end}.

caught({Pkt, State}) ->
    self() ! {sent, Pkt},
    {stop, {drop, State}}.

stream(Host, IP) ->
    #{server => Host, lserver => Host, lang => <<"en">>, ip => {IP, 40000}, owner => self(), socket => socket(gen_tcp)}.

%% As xmpp_stream_in:get_transport/1 reads it.
socket(ejabberd_http_ws = Mod) ->
    xmpp_socket:new(Mod, {http_ws, self(), {?LAN, 1}}, []);
socket(ejabberd_bosh = Mod) ->
    xmpp_socket:new(Mod, {http_bind, self(), {?LAN, 1}}, []);
socket(Mod) ->
    {ok, L} = gen_tcp:listen(0, []),
    S = xmpp_socket:new(Mod, L, []),
    gen_tcp:close(L),
    S.

send(State, Type, El) ->
    receive {sent, _} -> ok after 0 -> ok end,
    IQ = #iq{type = Type, id = <<"r">>, lang = <<"en">>, sub_els = [El]},
    State1 = ejabberd_hooks:run_fold(c2s_unauthenticated_packet, maps:get(lserver, State), State, [IQ]),
    receive {sent, Pkt} -> {State1, xmpp:decode(xmpp:encode(Pkt))} after 1000 -> {State1, none} end.

%% plain, proof, or the refusal's text
asked(State) ->
    {_, Reply} = send(State, get, #register{}),
    case Reply of
	#iq{type = result} ->
	    #register{username = U, xdata = X} = xmpp:get_subtag(Reply, #register{}),
	    case X of
		undefined when is_binary(U) -> plain;
		#xdata{fields = Fs} -> true = lists:keymember(<<"SHA-256">>, #xdata_field.var, Fs), proof
	    end;
	_ -> why(Reply)
    end.

why(#iq{type = error} = Reply) ->
    #stanza_error{reason = Reason} = E = xmpp:get_error(Reply),
    case xmpp:get_text(E#stanza_error.text) of <<>> -> Reason; Text -> Text end;
why(#iq{type = result}) ->
    ok.

submit(State, User) ->
    {_, Reply} = send(State, set, #register{username = User, password = <<"secret-pass">>}),
    ?assertEqual(nomatch, binary:match(fxml:element_to_binary(xmpp:encode(Reply)), <<"secret-pass">>)),
    why(Reply).

token(Host) ->
    token(Host, {<<>>, Host}).
token(Host, Inviter) ->
    element(2, mod_invites:create_account_invite(Host, Inviter, <<>>, false)).	% #invite_token.token

with_token(State, Token) ->
    {State1, #iq{type = Type}} = send(State, set, #preauth{token = Token}),
    {State1, Type}.

%% the invitation USER's app asks the server for
asked_for(User, Host) ->
    {stop, #adhoc_command{xdata = X}} =
	mod_invites:adhoc_commands(empty, jid:make(User, Host, <<"app">>), jid:make(Host),
				   #adhoc_command{node = <<"urn:xmpp:invite#invite">>, action = execute}),
    [URI | _] = [V || #xdata_field{values = Vs} <- X#xdata.fields, <<"xmpp:", _/binary>> = V <- Vs],
    [_, Rest] = binary:split(URI, <<"preauth=">>),
    hd(binary:split(Rest, <<";">>)).

preauth(State, Token) ->
    {_, Reply} = send(State, set, #preauth{token = Token}),
    why(Reply).

announced(Host) ->
    Fs = ejabberd_hooks:run_fold(c2s_pre_auth_features, Host, [], [Host]),
    {lists:any(fun(F) -> is_record(F, feature_register) end, Fs),
     lists:any(fun(F) -> is_record(F, feature_register_ibr_token) end, Fs)}.

options() ->
    ?assertMatch(#{desc := _, opts := [_, _, _]}, mod_registration:mod_doc()),
    ?assertEqual([{mod_register, hard}], mod_registration:depends(<<"x">>, #{})),
    ?assertEqual(ok, mod_registration:reload(<<"x">>, #{}, #{})),
    ?assertEqual(ok, mod_registration:stop(<<"x">>)),
    ?assertEqual([invite], gen_mod:get_module_opt(<<"invite.example">>, mod_registration, ways)).

invite() ->
    H = <<"invite.example">>,
    ?assertEqual({true, true}, announced(H)),
    S = stream(H, ?OUT),
    ?assertEqual(?INVITED, asked(S)),
    ?assertEqual(?INVITED, submit(S, <<"mallory">>)),
    ?assertNot(ejabberd_auth:user_exists(<<"mallory">>, H)),
    {S1, result} = with_token(S, token(H)),
    ?assertEqual(plain, asked(S1)),
    ?assertEqual(ok, submit(S1, <<"ann">>)),
    ?assert(ejabberd_auth:user_exists(<<"ann">>, H)),
    %% an invited account's own invitation counts: there is no proof to ask
    {S2, result} = with_token(S, token(H, {<<"ann">>, H})),
    ?assertEqual(plain, asked(S2)),
    ?assertEqual(ok, submit(S2, <<"bob">>)),
    ?assertEqual(<<"The token provided is either invalid or expired.">>, preauth(S, <<"nonsense">>)).

%% INVITER's number (two here) counts when the account is made too: three
%% streams have shown their invitation before the first registers
number() ->
    H = <<"invite.example">>,
    ?assertEqual(ok, ejabberd_auth:try_register(<<"eve">>, H, <<"x">>)),
    Streams = [begin
		   {S, result} = with_token(stream(H, ?OUT), asked_for(<<"eve">>, H)), S
	       end || _ <- [1, 2, 3]],
    ?assertEqual([ok, ok, ?INVITED], [submit(S, U) || {S, U} <- lists:zip(Streams, [<<"e1">>, <<"e2">>, <<"e3">>])]),
    ?assertNot(ejabberd_auth:user_exists(<<"e3">>, H)),
    ?assertEqual(?INVITED, asked(lists:last(Streams))),
    %% used meanwhile on another stream
    T = token(H),
    [{A, result}, {B, result}] = [with_token(stream(H, ?OUT), T) || _ <- [1, 2]],
    ?assertEqual([ok, ?INVITED], [submit(A, <<"f1">>), submit(B, <<"f2">>)]),
    %% taken back
    T1 = token(H),
    {C, result} = with_token(stream(H, ?OUT), T1),
    mod_invites:delete_invite_by_token(H, T1),
    ?assertEqual(?INVITED, asked(C)).

captcha() ->
    H = <<"captcha.example">>,
    ?assertEqual({true, false}, announced(H)),
    S = stream(H, ?OUT),
    ?assertEqual(proof, asked(S)),
    ?assertNotEqual(ok, submit(S, <<"mallory">>)),
    ?assertNot(ejabberd_auth:user_exists(<<"mallory">>, H)),
    ?assertEqual(?NO_INVITES, preauth(S, token(H))).

lan() ->
    H = <<"lan.example">>,
    S = stream(H, ?LAN),
    ?assertEqual(plain, asked(S)),
    ?assertEqual(ok, submit(S, <<"ann">>)),
    ?assert(ejabberd_auth:user_exists(<<"ann">>, H)),
    ?assertEqual(<<"User already exists">>, submit(S, <<"ann">>)),
    ?assertNotEqual(ok, submit(S, <<"root">>)),
    ?assertEqual('bad-request', begin {_, R} = send(S, set, #register{}), why(R) end),
    ?assertEqual('bad-request', begin {_, R1} = send(S, set, #register{remove = true}), why(R1) end),
    ?assertEqual(?OWN, asked(stream(H, ?OUT))),
    ?assertEqual(?OWN, submit(stream(H, ?OUT), <<"mallory">>)).

addresses() ->
    H = <<"lan.example">>,
    [?assertEqual({A, plain}, {A, asked(stream(H, A))})
     || A <- [?LAN, {0, 0, 0, 0, 0, 16#ffff, 16#c0a8, 16#0115}, {10, 1, 2, 3}, {16#fd00, 7, 0, 0, 0, 0, 0, 9}]],
    [?assertEqual({A, ?OWN}, {A, asked(stream(H, A))})
     || A <- [?OUT, {16#2001, 16#db8, 0, 0, 0, 0, 0, 5}, {10, 89, 0, 1}, {0, 0, 0, 0, 0, 16#ffff, 16#0a59, 7},
	      {16#fd00, 16#89, 0, 0, 0, 0, 0, 1}, {127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}, {169, 254, 3, 4},
	      {16#fe80, 0, 0, 0, 0, 0, 0, 1}, {192, 168, 1, 1}, {192, 168, 1, 5}, {16#fd00, 1, 0, 0, 0, 0, 0, 1}]],
    [?assertEqual({M, ?OWN}, {M, asked((stream(H, ?LAN))#{socket => socket(M)})}) || M <- [ejabberd_http_ws, ejabberd_bosh]].

several() ->
    H = <<"both.example">>,
    ?assertEqual({true, true}, announced(H)),
    ?assertEqual(plain, asked(stream(H, ?LAN))),
    ?assertEqual(proof, asked(stream(H, ?OUT))),
    {S1, result} = with_token(stream(H, ?OUT), token(H)),
    ?assertEqual(plain, asked(S1)),
    ?assertEqual(ok, submit(S1, <<"ann">>)),
    {S2, result} = with_token(stream(H, ?OUT), token(H, {<<"ann">>, H})),
    ?assertEqual(proof, asked(S2)),
    %% a name an invitation keeps is nobody else's
    mod_invites:create_account_invite(H, {<<>>, H}, <<"kept">>, false),
    ?assertNotEqual(ok, submit(stream(H, ?LAN), <<"kept">>)),
    ?assertEqual(?OR_LAN, mod_registration:refusal([invite, lan])).

open() ->
    H = <<"open.example">>,
    S = stream(H, ?OUT),
    ?assertEqual(plain, asked(S)),
    ?assertEqual(ok, submit(S, <<"ann">>)).

closed() ->
    H = <<"closed.example">>,
    ?assertEqual({false, false}, announced(H)),
    S = stream(H, ?OUT),
    ?assertEqual(?CLOSED, asked(S)),
    ?assertEqual(?CLOSED, submit(S, <<"mallory">>)),
    ?assertEqual(?NO_INVITES, preauth(S, token(H))),
    ?assertNot(ejabberd_auth:user_exists(<<"mallory">>, H)).

fault() ->
    H = <<"lan.example">>,
    S = maps:remove(socket, stream(H, ?LAN)),
    ?assertEqual('internal-server-error', asked(S)),
    ?assertEqual('internal-server-error', submit(S, <<"mallory">>)),
    ?assertEqual([2, 1], [mod_registration:arity({m, f, A, []}) || A <- [[x, <<"secret">>], 1]]).

others() ->
    S = stream(<<"invite.example">>, ?OUT),
    ?assertEqual(S, mod_registration:c2s_unauthenticated_packet(S, #iq{type = get, id = <<"p">>, sub_els = [#ping{}]})),
    ?assertEqual(S, mod_registration:c2s_unauthenticated_packet(S, #presence{})),
    Bad = #iq{type = set, id = <<"b">>, sub_els = [#xmlel{name = <<"query">>, attrs = [{<<"xmlns">>, ?NS_REGISTER}],
							   children = [#xmlel{name = <<"x">>, attrs = [{<<"xmlns">>, ?NS_XDATA}, {<<"type">>, <<"none">>}]}]}]},
    ?assertEqual(S, mod_registration:c2s_unauthenticated_packet(S, Bad)).
