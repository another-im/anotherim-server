%%% The patched mod_register (../30-invite-no-wait.patch) on an ejabberd
%%% started in this node with registration_timeout, mod_register without a
%%% CAPTCHA and mod_invites: who uses an administrator's invitation up, or the
%%% server's own, does not wait for his address, everybody else does. The
%%% stream is the hook chain ejabberd_c2s runs for an unauthenticated iq, what
%%% it sends caught at c2s_filter_send.
-module(invite_no_wait_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

%% (the suites share one Mnesia, and each its accounts with the next: names of its own)
-define(HOST, <<"example.com">>).
-define(WAIT, 'resource-constraint').

ejabberd_test_() ->
    {setup,
     fun() ->
	     Dir = test_runner:start_ejabberd(?MODULE),
	     ejabberd_hooks:add(c2s_filter_send, ?HOST, fun caught/1, 1),
	     Dir
     end,
     fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 60, {Name, F}}
	      || {Name, F} <- [{"without an invitation one account an address", fun uninvited/0},
			       {"two invited from one address, then one who is not", fun two_invited/0},
			       {"an invited one after one who is not", fun after_uninvited/0},
			       {"an account's invitation waits like none", fun of_an_account/0},
			       {"an administrator's does not, while he is one", fun of_an_administrator/0},
			       {"an invited one who fails frees nobody", fun failed/0},
			       {"a used token spares nobody the wait", fun used/0},
			       {"the wait begins anew with the last account", fun anew/0},
			       {"a new password by a link starts no wait", fun reset/0}]]
     end}.

caught({Pkt, State}) ->
    self() ! {sent, Pkt},
    {stop, {drop, State}}.

stream(N) ->
    #{server => ?HOST, lserver => ?HOST, lang => <<"en">>, ip => {address(N), 40000}}.

address(N) -> {192, 0, 2, N}.

send(State, El) ->
    IQ = #iq{type = set, id = <<"i">>, lang = <<"en">>, sub_els = [El]},
    State1 = ejabberd_hooks:run_fold(c2s_unauthenticated_packet, ?HOST, State, [IQ]),
    receive
	{sent, #iq{type = result}} -> {State1, result};
	{sent, #iq{type = error} = E} -> {State1, (xmpp:get_error(E))#stanza_error.reason}
    after 5000 -> {State1, none}
    end.

make(State, User) ->
    {_, Answer} = send(State, #register{username = User, password = <<"secret">>}),
    ?assertEqual(Answer == result, ejabberd_auth:user_exists(User, ?HOST) andalso Answer /= conflict),
    Answer.

token() ->
    token(<<>>).

token(Inviter) ->
    element(2, mod_invites:create_account_invite(?HOST, {Inviter, ?HOST}, <<>>, false)).

invited(N, Token) ->
    {State, result} = send(stream(N), #preauth{token = Token}),
    State.

by_invitation(N, User) ->
    make(invited(N, token()), User).

uninvited() ->
    ?assertEqual(result, make(stream(1), <<"wait-ann">>)),
    ?assertEqual(?WAIT, make(stream(1), <<"wait-bob">>)),
    ?assertEqual(result, make(stream(2), <<"wait-bob">>)),
    %% one who fails takes no turn
    ?assertEqual(conflict, make(stream(3), <<"wait-bob">>)),
    ?assertEqual(result, make(stream(3), <<"wait-carl">>)).

two_invited() ->
    ?assertEqual(result, by_invitation(10, <<"wait-i1">>)),
    ?assertEqual(result, by_invitation(10, <<"wait-i2">>)),
    ?assertEqual(?WAIT, make(stream(10), <<"wait-u1">>)).

after_uninvited() ->
    ?assertEqual(result, make(stream(11), <<"wait-u2">>)),
    ?assertEqual(result, by_invitation(11, <<"wait-i3">>)),
    ?assertEqual(?WAIT, make(stream(11), <<"wait-u3">>)).

of_an_account() ->
    ok = ejabberd_auth:try_register(<<"wait-user">>, ?HOST, <<"secret">>),
    [T1, T2] = [token(<<"wait-user">>) || _ <- [1, 2]],
    ?assertEqual(result, make(invited(17, T1), <<"wait-a1">>)),
    ?assertEqual(?WAIT, make(invited(17, T2), <<"wait-a2">>)),
    %% not used up: once the time is over it is good
    ago(17, 601),
    ?assertEqual(result, make(invited(17, T2), <<"wait-a2">>)),
    ?assertEqual(?WAIT, make(stream(17), <<"wait-a3">>)).

%% (the ACL admin of invite_no_wait_tests.yml)
of_an_administrator() ->
    ok = ejabberd_auth:try_register(<<"wait-boss">>, ?HOST, <<"secret">>),
    [T1, T2, T3] = [token(<<"wait-boss">>) || _ <- [1, 2, 3]],
    ?assertEqual(result, make(invited(18, T1), <<"wait-b1">>)),
    ?assertEqual(result, make(invited(18, T2), <<"wait-b2">>)),
    Stream = invited(18, T3),
    Admins = ets:match_object(acl, {{admin, '_'}, '_'}),
    ?assertNotEqual([], Admins),
    in_acl(fun() -> [ets:delete_object(acl, O) || O <- Admins] end),
    ?assertEqual(?WAIT, make(Stream, <<"wait-b3">>)),
    in_acl(fun() -> ets:insert(acl, Admins) end),
    ?assertEqual(result, make(Stream, <<"wait-b3">>)).

%% (only its owner writes that table)
in_acl(F) ->
    sys:replace_state(acl, fun(State) -> F(), State end).

failed() ->
    ?assertEqual(result, make(stream(12), <<"wait-u4">>)),
    Token = token(),
    ?assertEqual(conflict, make(invited(12, Token), <<"wait-u4">>)),
    ?assertEqual(?WAIT, make(stream(12), <<"wait-u5">>)),
    %% nor is the token gone, or a turn taken where there was none
    ?assertEqual(conflict, make(invited(13, Token), <<"wait-u4">>)),
    ?assertEqual(result, make(stream(13), <<"wait-u5">>)),
    ?assertEqual(result, make(invited(13, Token), <<"wait-i4">>)).

used() ->
    Token = token(),
    Other = invited(14, Token),		% shown on two streams
    ?assertEqual(result, make(invited(14, Token), <<"wait-i5">>)),
    {_, Answer} = send(Other, #register{username = <<"wait-i6">>, password = <<"secret">>}),
    ?assertNotEqual(result, Answer),
    ?assertNot(ejabberd_auth:user_exists(<<"wait-i6">>, ?HOST)),
    ?assertMatch({_, 'item-not-found'}, send(stream(14), #preauth{token = Token})),
    ?assertEqual(?WAIT, make(stream(14), <<"wait-i6">>)).

%% registration_timeout is 600 s here: the address's time is put back by hand
anew() ->
    ?assertEqual(result, make(stream(15), <<"wait-u6">>)),
    ago(15, 599),
    ?assertEqual(result, by_invitation(15, <<"wait-i7">>)),
    ago(15, 2),
    ?assertEqual(?WAIT, make(stream(15), <<"wait-u7">>)),
    ago(15, 601),
    ?assertEqual(result, make(stream(15), <<"wait-u7">>)).

ago(N, Seconds) ->
    {atomic, ok} =
	mnesia:transaction(
	  fun() ->
		  [{mod_register_ip, treap, T}] = mnesia:read(mod_register_ip, treap, write),
		  {ok, _, V} = treap:lookup(address(N), T),
		  P = -(erlang:system_time(millisecond) - 1000 * Seconds),
		  mnesia:write({mod_register_ip, treap, treap:insert(address(N), P, V, treap:delete(address(N), T))})
	  end).

reset() ->
    ok = ejabberd_auth:try_register(<<"wait-nora">>, ?HOST, <<"old">>),
    {URI, _} = mod_invites:generate_reset_token(<<"wait-nora">>, ?HOST),
    {match, [Token]} = re:run(URI, "preauth=([^;]+)", [{capture, all_but_first, binary}]),
    {_, Answer} = send(invited(16, Token), #register{username = <<"wait-nora">>, password = <<"new">>}),
    ?assertEqual(result, Answer),
    ?assertEqual(result, make(stream(16), <<"wait-u8">>)).
