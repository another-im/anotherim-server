%%% mod_asip's tests, on an ejabberd started in this node with
%%% mod_asip_tests.yml: passwords SCRAM'ed, auth_method [asip, mnesia], the
%%% release's own mod_sip, untouched. The backend's answers through
%%% ejabberd_auth, REGISTERs over a real SIP listener (the listed accounts
%%% pass mod_sip's digest, a SCRAM'ed XMPP account cannot), an INVITE
%%% through the proxy between the two listed accounts, XMPP logins over a
%%% real c2s listener (the listed accounts refused, ann not), the option's
%%% validation and the setup errors logged.
-module(mod_asip_tests).
-export([log/2]).

-include_lib("eunit/include/eunit.hrl").
-include_lib("esip/include/esip.hrl").

-define(HOST, <<"example.com">>).
-define(SIP_PORT, 15060).
-define(C2S_PORT, 15222).

ejabberd_test_() ->
    {setup,
     fun() ->
	     Dir = test_runner:start_ejabberd(?MODULE),
	     ejabberd_auth:remove_user(<<"ann">>, ?HOST),
	     ok = ejabberd_auth:try_register(<<"ann">>, ?HOST, <<"ann-password">>),
	     Dir
     end,
     fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 30, {Name, F}}
	      || {Name, F} <- [{"the module's options and setup checks", fun options/0},
			       {"the auth backend through ejabberd_auth", fun backend/0},
			       {"REGISTER against the release's mod_sip", fun register/0},
			       {"an INVITE between the two listed accounts", fun invite/0},
			       {"XMPP logins: listed accounts refused", fun logins/0}]]
     end}.

%%% The tests

options() ->
    ?assertMatch(#{desc := [_], opts := [_], example := [_ | _]}, mod_asip:mod_doc()),
    ?assertEqual([{accounts, #{}}], mod_asip:mod_options(?HOST)),
    ?assertEqual([{mod_sip, soft}], mod_asip:depends(?HOST, #{})),
    ?assertEqual(#{{<<"tackysip">>, ?HOST} => <<"sip-secret">>, {<<"pbx">>, ?HOST} => <<"pbx-secret">>},
		 mod_asip:accounts(?HOST)),
    ?assertEqual(#{}, mod_asip:accounts(<<"nowhere.example">>)),
    ?assert(gen_mod:is_loaded(?HOST, mod_sip)),
    V = fun(Y) -> econf:validate(mod_asip:mod_opt_type(accounts), Y) end,
    ?assertEqual({ok, #{{<<"a">>, <<"example.com">>} => <<"pw">>}}, V([{<<"A@Example.com">>, <<"pw">>}])),
    ?assertMatch({error, _, _}, V([{<<"example.com">>, <<"pw">>}])),
    ?assertMatch({error, _, _}, V([{<<"a@example.com/r">>, <<"pw">>}])),
    ?assertMatch({error, _, _}, V([{<<"a@example.com">>, <<"">>}])),
    ?assertMatch({error, _, _}, V([{<<"a@example.com">>, <<"x">>}, {<<"A@example.com">>, <<"y">>}])),
    %% the setup checked again, as at a reload: on example.com all is there;
    %% on bare.example neither mod_sip nor asip; with no SIP listener
    Opts = gen_mod:get_module_opts(?HOST, mod_asip),
    ?assertEqual([], mod_asip_problems(?HOST)),
    ?assertEqual(2, length(mod_asip_problems(<<"bare.example">>))),
    ?assertEqual(ok, mod_asip:reload(?HOST, Opts, Opts)),
    Listen = ejabberd_option:listen(),
    ok = ejabberd_config:set_option(listen, []),
    try
	?assertEqual(1, length(mod_asip_problems(?HOST)))
    after
	ok = ejabberd_config:set_option(listen, Listen)
    end,
    %% oauth_access letting the listed accounts have tokens: one error each
    ok = ejabberd_config:set_option({oauth_access, ?HOST}, all),
    try
	Errors = mod_asip_problems(?HOST),
	?assertEqual(2, length(Errors)),
	?assert(lists:all(fun(E) -> binary:match(E, <<"oauth_access: [deny: sip_accounts, allow: all]">>) /= nomatch end,
			  Errors))
    after
	ok = ejabberd_config:set_option({oauth_access, ?HOST}, none)
    end,
    %% asip after mnesia
    ok = ejabberd_config:set_option({auth_method, ?HOST}, [mnesia, asip]),
    try
	?assertEqual(1, length(mod_asip_problems(?HOST)))
    after
	ok = ejabberd_config:set_option({auth_method, ?HOST}, [asip, mnesia])
    end,
    %% a listed account that is also another backend's: logged
    ok = ejabberd_auth:try_register(<<"dup">>, ?HOST, <<"x">>),
    ?assertEqual(ok, mod_asip:reload(?HOST, Opts#{accounts => #{{<<"dup">>, ?HOST} => <<"d">>}}, Opts)),
    ejabberd_auth:remove_user(<<"dup">>, ?HOST),
    %% a backend that cannot be asked (as mnesia's table before it is made,
    %% at a first start): not counted
    ok = ejabberd_config:set_option({auth_method, ?HOST}, [asip, nosuch]),
    try
	?assertEqual(ok, mod_asip:reload(?HOST, Opts, Opts))
    after
	ok = ejabberd_config:set_option({auth_method, ?HOST}, [asip, mnesia])
    end.

%% mod_asip's problems with a host, as start/2 and reload/3 log them
%% (caught by a logger handler of this suite's).
mod_asip_problems(Host) ->
    ok = logger:add_handler(mod_asip_tests, ?MODULE, #{config => self()}),
    try
	ok = mod_asip:reload(Host, gen_mod:get_module_opts(Host, mod_asip), #{})
    after
	logger:remove_handler(mod_asip_tests)
    end,
    collect(<<"mod_asip at ", Host/binary, ": ">>).

collect(Prefix) ->
    receive
	{asip_error, Text} ->
	    case binary:match(Text, Prefix) of
		nomatch -> collect(Prefix);
		_ -> [Text | collect(Prefix)]
	    end
    after 0 ->
	    []
    end.

log(#{level := error, msg := Msg}, #{config := Pid}) ->
    Pid ! {asip_error, unicode:characters_to_binary(text(Msg))};
log(_, _) ->
    ok.

text({string, S}) -> S;
text({report, R}) -> io_lib:format("~p", [R]);
text({F, A}) -> io_lib:format(F, A).

backend() ->
    %% mod_sip's call: the listed account's password in plaintext, a
    %% SCRAM'ed account's not, no one's for a name not there
    ?assertEqual(<<"sip-secret">>, ejabberd_auth:get_password_s(<<"tackysip">>, ?HOST)),
    ?assertNotMatch(<<_/binary>>, ejabberd_auth:get_password_s(<<"ann">>, ?HOST)),
    ?assertEqual(<<>>, ejabberd_auth:get_password_s(<<"nobody">>, ?HOST)),
    ?assertEqual({[<<"pbx-secret">>], ejabberd_auth_asip},
		 ejabberd_auth:get_password_with_authmodule(<<"pbx">>, ?HOST)),
    %% the name taken: not registered again; a password set for it lands
    %% in mnesia (ejabberd_auth's way with any name), behind asip, and
    %% changes nothing for SIP; removed, the mnesia row goes, asip's stays
    ?assert(ejabberd_auth:user_exists(<<"tackysip">>, ?HOST)),
    ?assertEqual({error, exists}, ejabberd_auth:try_register(<<"tackysip">>, ?HOST, <<"x">>)),
    ok = ejabberd_auth:set_password(<<"tackysip">>, ?HOST, <<"x">>),
    ?assertEqual(<<"sip-secret">>, ejabberd_auth:get_password_s(<<"tackysip">>, ?HOST)),
    ok = ejabberd_auth:remove_user(<<"tackysip">>, ?HOST),
    ?assertEqual(<<"sip-secret">>, ejabberd_auth:get_password_s(<<"tackysip">>, ?HOST)),
    ?assertNot(ejabberd_auth:user_exists_in_other_modules(ejabberd_auth_asip, <<"tackysip">>, ?HOST)),
    %% another host's entry, and a host with asip not in auth_method
    ?assertEqual(<<>>, ejabberd_auth:get_password_s(<<"x">>, <<"bare.example">>)),
    ?assertEqual(<<>>, ejabberd_auth:get_password_s(<<"y">>, <<"bare.example">>)),
    %% ann's own backend still hers: her password changed and checked
    ok = ejabberd_auth:set_password(<<"ann">>, ?HOST, <<"ann-password">>),
    ?assert(ejabberd_auth:check_password(<<"ann">>, <<>>, ?HOST, <<"ann-password">>)),
    ?assertEqual(scram, ejabberd_auth:store_type(?HOST)),
    ?assertNot(ejabberd_auth_asip:plain_password_required(?HOST)),
    ?assert(lists:member({<<"pbx">>, ?HOST}, ejabberd_auth:get_users(?HOST))),
    %% the callbacks themselves
    M = ejabberd_auth_asip,
    ?assertEqual(ok, M:start(?HOST)), ?assertEqual(ok, M:reload(?HOST)), ?assertEqual(ok, M:stop(?HOST)),
    ?assertEqual(plain, M:store_type(?HOST)),
    ?assertNot(M:use_cache(?HOST)),
    ?assertEqual({nocache, true}, M:user_exists(<<"pbx">>, ?HOST)),
    ?assertEqual({nocache, false}, M:user_exists(<<"ann">>, ?HOST)),
    ?assertEqual({nocache, true}, M:check_password(<<"pbx">>, <<>>, ?HOST, <<"pbx-secret">>)),
    ?assertEqual({nocache, false}, M:check_password(<<"pbx">>, <<>>, ?HOST, <<"wrong">>)),
    ?assertEqual({nocache, {error, not_allowed}}, M:try_register(<<"z">>, ?HOST, <<"x">>)),
    ?assertEqual({nocache, {error, not_allowed}}, M:set_password(<<"pbx">>, ?HOST, <<"x">>)),
    ?assertEqual({error, not_allowed}, M:remove_user(<<"pbx">>, ?HOST)),
    ?assertEqual(2, M:count_users(?HOST, [])),
    ?assertEqual(0, M:count_users(<<"nowhere.example">>, [])).

%%% SIP over TCP

connect(Port) ->
    {ok, S} = gen_tcp:connect({127,0,0,1}, Port, [binary, {active, false}, {nodelay, true}]),
    put({buf, S}, <<>>),
    S.

local(S) ->
    {ok, {_, Port}} = inet:sockname(S),
    <<"127.0.0.1:", (integer_to_binary(Port))/binary>>.

%% The next SIP message on S that is not a 100 Trying.
recv(S) ->
    Buf = get({buf, S}),
    case binary:split(Buf, <<"\r\n\r\n">>) of
	[Head, Rest] ->
	    Len = case re:run(Head, <<"(?im)^(?:content-length|l)\\s*:\\s*(\\d+)">>,
			      [{capture, all_but_first, binary}]) of
		      {match, [L]} -> binary_to_integer(L);
		      nomatch -> 0
		  end,
	    case Rest of
		<<Body:Len/binary, More/binary>> ->
		    put({buf, S}, More),
		    case esip:decode(<<Head/binary, "\r\n\r\n", Body/binary>>) of
			{ok, #sip{type = response, status = 100}} -> recv(S);
			{ok, Msg} -> Msg
		    end;
		_ ->
		    more(S)
	    end;
	_ ->
	    more(S)
    end.

more(S) ->
    case gen_tcp:recv(S, 0, 5000) of
	{ok, Data} ->
	    put({buf, S}, <<(get({buf, S}))/binary, Data/binary>>),
	    recv(S);
	{error, Why} ->
	    Why
    end.

hex(Data) ->
    binary:encode_hex(erlang:md5(Data), lowercase).

%% A request of From's to To on S: unauthenticated, then, challenged,
%% with the digest of Password for the challenge (Authorization for a
%% REGISTER, Proxy-Authorization for the rest). The final answer.
request(S, Method, RURI, From, To, Password) ->
    [User, _] = binary:split(From, <<"@">>),
    CallID = integer_to_binary(erlang:unique_integer([positive])),
    Send = fun(CSeq, Hdrs) ->
		   ok = gen_tcp:send(
			  S, [Method, " ", RURI, " SIP/2.0\r\n",
			      "Via: SIP/2.0/TCP ", local(S), ";branch=z9hG4bK", CallID, integer_to_binary(CSeq), "\r\n",
			      "Max-Forwards: 70\r\n",
			      "From: <sip:", From, ">;tag=f", CallID, "\r\n",
			      "To: <sip:", To, ">\r\n",
			      "Call-ID: ", CallID, "\r\n",
			      "CSeq: ", integer_to_binary(CSeq), " ", Method, "\r\n",
			      "Contact: <sip:", User, "@", local(S), ";transport=tcp>\r\n",
			      [[H, "\r\n"] || H <- Hdrs],
			      "Content-Length: 0\r\n\r\n"]),
		   recv(S)
	   end,
    case Send(1, []) of
	#sip{status = Status, hdrs = Hdrs} when Status == 401; Status == 407 ->
	    {Challenge, Answer} = case Status of
				      401 -> {'www-authenticate', <<"Authorization">>};
				      407 -> {'proxy-authenticate', <<"Proxy-Authorization">>}
				  end,
	    {_, Params} = esip:get_hdr(Challenge, Hdrs),
	    Realm = esip:unquote(esip:get_param(<<"realm">>, Params)),
	    Nonce = esip:unquote(esip:get_param(<<"nonce">>, Params)),
	    HA1 = hex([User, $:, Realm, $:, Password]),
	    HA2 = hex([Method, $:, RURI]),
	    Response = hex([HA1, $:, Nonce, $:, <<"00000001">>, $:, <<"c0">>, $:, <<"auth">>, $:, HA2]),
	    Send(2, [[Answer, ": Digest username=\"", User, "\", realm=\"", Realm, "\", nonce=\"", Nonce,
		      "\", uri=\"", RURI, "\", response=\"", Response, "\", qop=auth, nc=00000001, cnonce=\"c0\""]]);
	Other ->
	    Other
    end.

register_as(S, User, Password) ->
    AoR = <<User/binary, "@example.com">>,
    request(S, <<"REGISTER">>, <<"sip:example.com">>, AoR, AoR, Password).

register() ->
    S = connect(?SIP_PORT),
    ?assertMatch(#sip{status = 200}, register_as(S, <<"tackysip">>, <<"sip-secret">>)),
    ?assertMatch(#sip{status = 200}, register_as(S, <<"pbx">>, <<"pbx-secret">>)),
    ?assertMatch(#sip{status = 401}, register_as(S, <<"pbx">>, <<"wrong">>)),
    %% ann's XMPP password is right, but stored SCRAM'ed: mod_sip cannot
    %% use it, as before
    ?assertMatch(#sip{status = 401}, register_as(S, <<"ann">>, <<"ann-password">>)),
    ?assertMatch(#sip{status = 401}, register_as(S, <<"nobody">>, <<"x">>)),
    gen_tcp:close(S).

invite() ->
    T = connect(?SIP_PORT), P = connect(?SIP_PORT),
    ?assertMatch(#sip{status = 200}, register_as(T, <<"tackysip">>, <<"sip-secret">>)),
    ?assertMatch(#sip{status = 200}, register_as(P, <<"pbx">>, <<"pbx-secret">>)),
    Caller = self(),
    TBuf = get({buf, T}),
    spawn_link(fun() ->
		       put({buf, T}, TBuf),
		       Caller ! {answer, request(T, <<"INVITE">>, <<"sip:pbx@example.com">>,
						 <<"tackysip@example.com">>, <<"pbx@example.com">>, <<"sip-secret">>)}
	       end),
    #sip{type = request, method = <<"INVITE">>} = Invite = recv(P),
    ok = gen_tcp:send(P, esip:encode(esip:make_response(Invite, #sip{type = response, status = 486}, <<"pt">>))),
    receive {answer, Answer} -> ?assertMatch(#sip{status = 486}, Answer)
    after 5000 -> error(no_answer)
    end,
    gen_tcp:close(T), gen_tcp:close(P).

%%% XMPP over TCP: SASL PLAIN, the stream not encrypted (a test listener)

login(User, Password) ->
    S = connect(?C2S_PORT),
    ok = gen_tcp:send(S, <<"<?xml version='1.0'?><stream:stream to='example.com' xmlns='jabber:client' "
			   "xmlns:stream='http://etherx.jabber.org/streams' version='1.0'>">>),
    read_until(S, <<"</stream:features>">>),
    put({buf, S}, <<>>),
    Auth = base64:encode(<<0, User/binary, 0, Password/binary>>),
    ok = gen_tcp:send(S, <<"<auth xmlns='urn:ietf:params:xml:ns:xmpp-sasl' mechanism='PLAIN'>", Auth/binary, "</auth>">>),
    Reply = read_until(S, <<"(success|failure|stream:error)">>),
    gen_tcp:close(S),
    Reply.

read_until(S, Re) ->
    Buf = get({buf, S}),
    case re:run(Buf, Re) of
	{match, _} ->
	    timer:sleep(200),
	    case gen_tcp:recv(S, 0, 100) of
		{ok, More} -> <<Buf/binary, More/binary>>;
		_ -> Buf
	    end;
	nomatch ->
	    {ok, Data} = gen_tcp:recv(S, 0, 5000),
	    put({buf, S}, <<Buf/binary, Data/binary>>),
	    read_until(S, Re)
    end.

logins() ->
    %% ann logs in
    ?assertMatch({_, _}, binary:match(login(<<"ann">>, <<"ann-password">>), <<"<success">>)),
    %% tackysip, with its right password: not-authorized, no success
    R = login(<<"tackysip">>, <<"sip-secret">>),
    ?assertEqual(nomatch, binary:match(R, <<"<success">>)),
    ?assertMatch({_, _}, binary:match(R, <<"not-authorized">>)),
    %% the hook is what refuses it: without it the password logs in
    ok = mod_asip:stop(?HOST),
    try
	?assertMatch({_, _}, binary:match(login(<<"tackysip">>, <<"sip-secret">>), <<"<success">>))
    after
	ok = mod_asip:start(?HOST, gen_mod:get_module_opts(?HOST, mod_asip))
    end,
    ?assertEqual(nomatch, binary:match(login(<<"tackysip">>, <<"sip-secret">>), <<"<success">>)),
    %% with a wrong one, the usual failure
    ?assertMatch({_, _}, binary:match(login(<<"pbx">>, <<"wrong">>), <<"<failure">>)),
    %% the hook alone on a failure: the state as it was
    ?assertEqual(state, mod_asip:c2s_auth_result(state, {false, <<"x">>}, <<"pbx">>)).
