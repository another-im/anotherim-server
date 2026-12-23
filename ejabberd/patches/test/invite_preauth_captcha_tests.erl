%%% The patched mod_register and mod_invites_register
%%% (../ejabberd-invite-preauth-captcha.patch) on an ejabberd started in this
%%% node with captcha_pow alone and mod_register's captcha_protected, as
%%% production has them, and mod_invites: a pre-authenticated in-band
%%% registration (XEP-0445, an XEP-0401 invitation's token) is asked no
%%% CAPTCHA. The stream is the hook chain ejabberd_c2s runs for an
%%% unauthenticated iq (c2s_unauthenticated_packet), what it sends caught at
%%% c2s_filter_send. Each case is a step of Conversations 2.21.5's
%%% registration by invitation (XmppConnection.register,
%%% RegistrationManager): the <preauth/>, the register get, which must be
%%% the plain <username/> and <password/>, and their set. One hop
%%% (anotherim-server, FR13 S9): the token of an inviter who registered
%%% through an invitation itself asks for the CAPTCHA.
-module(invite_preauth_captcha_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(HOST, <<"example.com">>).
-define(IP, {{192, 0, 2, 9}, 40000}).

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
	      || {Name, F} <- [{"the stream offers registration and the token's", fun features/0},
			       {"without a token the form asks for the proof of work", fun no_token/0},
			       {"a valid token: the plain form, then registered with no CAPTCHA",
				fun conversations/0},
			       {"the invitation's account name is filled in", fun named/0},
			       {"a data form's username and password register too", fun data_form/0},
			       {"a token used meanwhile is refused at the submit", fun used_meanwhile/0},
			       {"an expired token: refused at the preauth, and at the submit",
				fun expired/0},
			       {"an unknown token is item-not-found", fun unknown/0},
			       {"a roster invitation of an inviter who may invite to accounts stands for it",
				fun roster_allowed/0},
			       {"one of an inviter who may not: the form and the submit ask for the CAPTCHA",
				fun roster_denied/0},
			       {"a failed CAPTCHA on a used token is answered, not crashed",
				fun used_wrong_captcha/0},
			       {"one hop: an invited account's invitations ask for the CAPTCHA",
				fun one_hop/0}]]
     end}.

%% What ejabberd_c2s:send/2 would write: sent here instead.
caught({Pkt, State}) ->
    self() ! {sent, Pkt},
    {stop, {drop, State}}.

stream() ->
    #{server => ?HOST, lserver => ?HOST, lang => <<"en">>, ip => ?IP}.

%% The iq through the stream's hooks: the stream after, and what it sent.
send(State, Type, Id, El) ->
    flush(),
    IQ = #iq{type = Type, id = Id, lang = <<"en">>, sub_els = [El]},
    State1 = ejabberd_hooks:run_fold(c2s_unauthenticated_packet, ?HOST, State, [IQ]),
    receive {sent, Pkt} -> {State1, Pkt} after 1000 -> {State1, none} end.

flush() ->
    receive {sent, _} -> flush() after 0 -> ok end.

reason(#iq{type = error} = IQ) ->
    #stanza_error{reason = R} = xmpp:get_error(IQ),
    R;
reason(#iq{type = result}) ->
    result.

token() -> token(<<>>).
token(AccountName) ->
    Invite = mod_invites:create_account_invite(?HOST, {<<>>, ?HOST}, AccountName, false),
    element(2, Invite).

%% A user's roster invitation (urn:xmpp:invite#invite, which any account
%% may run): its URI and token.
roster_token(User) ->
    {stop, #adhoc_command{xdata = #xdata{fields = Fs}}} =
	mod_invites:adhoc_commands(empty, jid:make(User, ?HOST, <<"r">>), jid:make(?HOST),
				   #adhoc_command{node = <<"urn:xmpp:invite#invite">>,
						  action = execute, lang = <<"en">>}),
    #xdata_field{values = [URI]} = lists:keyfind(<<"uri">>, #xdata_field.var, Fs),
    {match, [Token]} = re:run(URI, "preauth=([^;]+)", [{capture, all_but_first, binary}]),
    {URI, Token}.

preauth(State, Token) ->
    send(State, set, <<"pa">>, #preauth{token = Token}).

exists(User) ->
    ejabberd_auth:user_exists(User, ?HOST).

%% The CAPTCHA form mod_register hands out (the x:data among its sub_els)
%% with the proof of work's field.
pow_form(#register{sub_els = Els}) ->
    lists:any(fun(#xdata{fields = Fs}) -> lists:keymember(<<"SHA-256">>, #xdata_field.var, Fs);
		 (_) -> false
	      end, Els).

plain(User, Password) ->
    #register{username = User, password = Password}.

features() ->
    Fs = ejabberd_hooks:run_fold(c2s_pre_auth_features, ?HOST, [], [?HOST]),
    ?assert(lists:member(#feature_register{}, Fs)),
    ?assert(lists:member(#feature_register_ibr_token{}, Fs)).

no_token() ->
    {_, Form} = send(stream(), get, <<"g0">>, #register{}),
    ?assertEqual(result, reason(Form)),
    [#register{username = undefined} = Reg] = Form#iq.sub_els,
    ?assert(pow_form(Reg)),
    %% and a plain set without one registers nobody
    {_, R} = send(stream(), set, <<"s0">>, plain(<<"nopow">>, <<"secret-nopow">>)),
    ?assertEqual('not-allowed', reason(R)),
    ?assertNot(exists(<<"nopow">>)).

conversations() ->
    Token = token(),
    {S1, P} = preauth(stream(), Token),
    ?assertEqual(result, reason(P)),
    {S2, Form} = send(S1, get, <<"g1">>, #register{}),
    ?assertEqual(result, reason(Form)),
    [#register{username = U, password = <<>>, xdata = undefined, sub_els = []}] = Form#iq.sub_els,
    ?assertEqual(<<>>, U),
    {_, R} = send(S2, set, <<"s1">>, plain(<<"ivan">>, <<"secret-ivan">>)),
    ?assertEqual(result, reason(R)),
    ?assert(ejabberd_auth:check_password(<<"ivan">>, <<>>, ?HOST, <<"secret-ivan">>)),
    %% used: another stream's preauth with it fails
    {_, P2} = preauth(stream(), Token),
    ?assertEqual('item-not-found', reason(P2)).

named() ->
    Token = token(<<"nina">>),
    {S1, _} = preauth(stream(), Token),
    {S2, Form} = send(S1, get, <<"g2">>, #register{}),
    [#register{username = <<"nina">>, xdata = undefined}] = Form#iq.sub_els,
    {_, R} = send(S2, set, <<"s2">>, plain(<<"nina">>, <<"secret-nina">>)),
    ?assertEqual(result, reason(R)),
    ?assert(exists(<<"nina">>)).

data_form() ->
    {S1, _} = preauth(stream(), token()),
    X = #xdata{type = submit,
	       fields = [#xdata_field{var = <<"FORM_TYPE">>, values = [?NS_REGISTER]},
			 #xdata_field{var = <<"username">>, values = [<<"gina">>]},
			 #xdata_field{var = <<"password">>, values = [<<"secret-gina">>]}]},
    {_, R} = send(S1, set, <<"s3">>, #register{xdata = X}),
    ?assertEqual(result, reason(R)),
    ?assert(exists(<<"gina">>)).

used_meanwhile() ->
    Token = token(),
    {A, _} = preauth(stream(), Token),
    {B, _} = preauth(stream(), Token),
    {_, RA} = send(A, set, <<"sa">>, plain(<<"anna">>, <<"secret-anna">>)),
    ?assertEqual(result, reason(RA)),
    {_, RB} = send(B, set, <<"sb">>, plain(<<"bert">>, <<"secret-bert">>)),
    ?assertEqual('not-allowed', reason(RB)),
    ?assertNot(exists(<<"bert">>)).

expired() ->
    Token = token(),
    {S1, P} = preauth(stream(), Token),
    ?assertEqual(result, reason(P)),
    mod_invites:expire_invite_by_token(?HOST, Token),
    {_, R} = send(S1, set, <<"s4">>, plain(<<"erin">>, <<"secret-erin">>)),
    ?assertEqual('not-allowed', reason(R)),
    ?assertNot(exists(<<"erin">>)),
    {_, P2} = preauth(stream(), Token),
    ?assertEqual('item-not-found', reason(P2)).

unknown() ->
    {S1, P} = preauth(stream(), <<"no-such-token">>),
    ?assertEqual('item-not-found', reason(P)),
    %% the stream holds no invitation: the form asks for the proof of work
    {_, Form} = send(S1, get, <<"g5">>, #register{}),
    [Reg] = Form#iq.sub_els,
    ?assert(pow_form(Reg)).

used_wrong_captcha() ->
    Token = token(),
    {A, _} = preauth(stream(), Token),
    {B, _} = preauth(stream(), Token),
    {_, _} = send(A, set, <<"sc">>, plain(<<"carl">>, <<"secret-carl">>)),
    X = #xdata{type = submit,
	       fields = [#xdata_field{var = <<"FORM_TYPE">>, values = [?NS_REGISTER]},
			 #xdata_field{var = <<"username">>, values = [<<"dora">>]},
			 #xdata_field{var = <<"password">>, values = [<<"secret-dora">>]},
			 #xdata_field{var = <<"challenge">>, values = [<<"0">>]},
			 #xdata_field{var = <<"SHA-256">>, values = [<<"x">>]}]},
    %% mod_invites_register's own hook, called as ejabberd_hooks would: it
    %% answers (the release's crashed on the bare error iq, case_clause)
    flush(),
    IQ = #iq{type = set, id = <<"sd">>, lang = <<"en">>, sub_els = [#register{xdata = X}]},
    ?assertMatch({stop, #{}}, mod_invites_register:c2s_unauthenticated_packet(B, IQ)),
    R = receive {sent, Pkt} -> Pkt after 1000 -> none end,
    ?assert(lists:member(reason(R), ['not-allowed', 'bad-request'])),
    [#text{data = Text}] = (xmpp:get_error(R))#stanza_error.text,
    ?assert(lists:member(Text, [<<"The CAPTCHA verification has failed">>, <<"Incorrect CAPTCHA submit">>])),
    ?assertNot(exists(<<"dora">>)).

roster_allowed() ->
    {URI, Token} = roster_token(<<"inviter">>),
    ?assertNotEqual(nomatch, binary:match(URI, <<";ibr=y">>)),
    {S1, P} = preauth(stream(), Token),
    ?assertEqual(result, reason(P)),
    {S2, Form} = send(S1, get, <<"g6">>, #register{}),
    [#register{xdata = undefined, password = <<>>}] = Form#iq.sub_els,
    {_, R} = send(S2, set, <<"s6">>, plain(<<"rosa">>, <<"secret-rosa">>)),
    ?assertEqual(result, reason(R)),
    ?assert(exists(<<"rosa">>)).

roster_denied() ->
    {URI, Token} = roster_token(<<"outsider">>),
    ?assertEqual(nomatch, binary:match(URI, <<";ibr=y">>)),
    %% (refused at the preauth since 26.12, upstream's 7b1d46528)
    {S1, P} = preauth(stream(), Token),
    ?assertEqual('item-not-found', reason(P)),
    {S2, Form} = send(S1, get, <<"g7">>, #register{}),
    [Reg] = Form#iq.sub_els,
    ?assert(pow_form(Reg)),
    {_, R} = send(S2, set, <<"s7">>, plain(<<"otto">>, <<"secret-otto">>)),
    ?assertEqual('not-allowed', reason(R)),
    ?assertNot(exists(<<"otto">>)).

%% Registered with the admin's link, ida's own invitations (an account
%% invitation, a roster one) ask for the CAPTCHA; pia, who registered
%% without one, invites with no CAPTCHA.
one_hop() ->
    {S1, _} = preauth(stream(), token()),
    {_, R1} = send(S1, set, <<"h1">>, plain(<<"ida">>, <<"secret-ida">>)),
    ?assertEqual(result, reason(R1)),
    IdaToken = element(2, mod_invites:create_account_invite(?HOST, {<<"ida">>, ?HOST}, <<>>, false)),
    {S2, P2} = preauth(stream(), IdaToken),
    ?assertEqual(result, reason(P2)),
    {S3, Form} = send(S2, get, <<"h2">>, #register{}),
    [Reg] = Form#iq.sub_els,
    ?assert(pow_form(Reg)),
    {_, R3} = send(S3, set, <<"h3">>, plain(<<"ivo">>, <<"secret-ivo">>)),
    ?assertEqual('not-allowed', reason(R3)),
    ?assertNot(exists(<<"ivo">>)),
    {_, IdaRoster} = roster_token(<<"ida">>),
    {S4, _} = preauth(stream(), IdaRoster),
    {_, R4} = send(S4, set, <<"h4">>, plain(<<"iris">>, <<"secret-iris">>)),
    ?assertEqual('not-allowed', reason(R4)),
    ?assertNot(exists(<<"iris">>)),
    ok = ejabberd_auth:try_register(<<"pia">>, ?HOST, <<"secret-pia">>),
    PiaToken = element(2, mod_invites:create_account_invite(?HOST, {<<"pia">>, ?HOST}, <<>>, false)),
    {S5, _} = preauth(stream(), PiaToken),
    {_, R5} = send(S5, set, <<"h5">>, plain(<<"pete">>, <<"secret-pete">>)),
    ?assertEqual(result, reason(R5)),
    ?assert(exists(<<"pete">>)).
