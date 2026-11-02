%%% mod_sip's tests, on an ejabberd started in this node with
%%% mod_sip_tests.yml: the digest check against the new sip_credentials
%%% (plaintext and HA1, MD5 and MD5-sess, qop auth, auth-int and none),
%%% the fallback to the XMPP password (plaintext and SCRAM'ed), the access
%%% rule on REGISTER and on a local sender's request, the options'
%%% validation, and the rest of the module as ejabberd 26.09 has it (each
%%% action answered, the registrar and the proxy reached), since the beam
%%% replaces the release's own.
-module(mod_sip_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("esip/include/esip.hrl").

-define(HOST, <<"example.com">>).
-define(PLAIN, <<"plain.example">>).

ejabberd_test_() ->
    {setup,
     fun() ->
	     Dir = test_runner:start_ejabberd(?MODULE),
	     %% afresh, stored as this configuration says (the suites before
	     %% this one share Mnesia, and have an ann@example.com)
	     [begin
		  ejabberd_auth:remove_user(U, S),
		  ok = ejabberd_auth:try_register(U, S, P)
	      end || {U, S, P} <- [{<<"tackysip">>, ?HOST, <<"xmpp-password">>},
				   {<<"ann">>, ?HOST, <<"ann-password">>},
				   {<<"carl">>, ?PLAIN, <<"carl-password">>},
				   {<<"dora">>, <<"nosip.example">>, <<"dora-password">>}]],
	     Dir
     end,
     fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 30, {Name, F}}
	      || {Name, F} <- [{"the module's options", fun options/0},
			       {"sip_credentials and access validated", fun validation/0},
			       {"an HA1 credential", fun ha1/0},
			       {"an HA1 credential, every digest variant", fun ha1_variants/0},
			       {"a plaintext credential", fun plaintext/0},
			       {"no credential: the XMPP password", fun fallback/0},
			       {"REGISTER: authenticated, then access", fun register/0},
			       {"a request routed: authenticated, then access", fun route/0},
			       {"each action answered", fun requests/0},
			       {"what comes in from the socket", fun message_in/0},
			       {"ACK, stateless", fun ack/0},
			       {"the proxy, started and not", fun relay/0}]]
     end}.

%%% Requests

%% A SIP socket as ejabberd_sip's would be, its process alive (the
%% registrar monitors it).
sock() ->
    Pid = case whereis(mod_sip_tests_conn) of
	      undefined ->
		  P = spawn(fun() -> receive stop -> ok end end),
		  register(mod_sip_tests_conn, P),
		  P;
	      P ->
		  P
	  end,
    #sip_socket{type = tls, addr = {{127,0,0,1}, 5061}, peer = {{10,0,0,1}, 40000}, pid = Pid}.

%% Method RURI From To [Header] [Body]: a request as the wire has it, decoded.
req(Method, RURI, From, To) ->
    req(Method, RURI, From, To, [], <<>>).
req(Method, RURI, From, To, Hdrs) ->
    req(Method, RURI, From, To, Hdrs, <<>>).
req(Method, RURI, From, To, Hdrs, Body) ->
    Lines = [<<Method/binary, " ", RURI/binary, " SIP/2.0">>,
	     <<"Via: SIP/2.0/TLS 10.0.0.1:40000;branch=z9hG4bK", (integer_to_binary(erlang:unique_integer([positive])))/binary>>,
	     <<"Max-Forwards: 70">>,
	     <<"From: <sip:", From/binary, ">;tag=f1">>,
	     <<"To: <sip:", To/binary, ">">>,
	     <<"Call-ID: call-", (integer_to_binary(erlang:unique_integer([positive])))/binary>>,
	     <<"CSeq: 1 ", Method/binary>>
	     | Hdrs] ++ [<<"Content-Length: ", (integer_to_binary(byte_size(Body)))/binary>>],
    {ok, Req} = esip:decode(iolist_to_binary([[L, <<"\r\n">>] || L <- Lines] ++ [<<"\r\n">>, Body])),
    Req.

hex(Data) ->
    << <<(hexdigit(N))>> || <<N:4>> <= erlang:md5(Data) >>.
hexdigit(N) when N < 10 -> $0 + N;
hexdigit(N) -> $a + N - 10.

%% An RFC 2617 digest Authorization (or Proxy-Authorization) header,
%% computed here, not by esip: Opts may give algorithm, qop, realm, user,
%% type, body (auth-int).
auth(Name, User, Password, Method, URI, Opts) ->
    Realm = proplists:get_value(realm, Opts, ?HOST),
    Algo = proplists:get_value(algorithm, Opts, <<>>),
    QOP = proplists:get_value(qop, Opts, <<"auth">>),
    Body = proplists:get_value(body, Opts, <<>>),
    Nonce = <<"n0nce">>, CNonce = <<"cn0nce">>, NC = <<"00000001">>,
    HA1 = hex([User, $:, Realm, $:, Password]),
    A1 = case Algo of
	     <<"MD5-sess">> -> hex([HA1, $:, Nonce, $:, CNonce]);
	     _ -> HA1
	 end,
    A2 = case QOP of
	     <<"auth-int">> -> [Method, $:, URI, $:, hex(Body)];
	     _ -> [Method, $:, URI]
	 end,
    Response = case QOP of
		   <<>> -> hex([A1, $:, Nonce, $:, hex(A2)]);
		   _ -> hex([A1, $:, Nonce, $:, NC, $:, CNonce, $:, QOP, $:, hex(A2)])
	       end,
    Type = proplists:get_value(type, Opts, <<"Digest">>),
    iolist_to_binary(
      [Name, <<": ">>, Type, <<" username=\"">>, proplists:get_value(user, Opts, User),
       <<"\", realm=\"">>, Realm, <<"\", nonce=\"">>, Nonce, <<"\", uri=\"">>, URI,
       <<"\", response=\"">>, Response, <<"\"">>,
       case Algo of <<>> -> []; _ -> [<<", algorithm=">>, Algo] end,
       case QOP of <<>> -> []; _ -> [<<", qop=">>, QOP, <<", nc=">>, NC, <<", cnonce=\"">>, CNonce, <<"\"">>] end]).

%% A REGISTER of User@Host with Password, its Authorization made by Opts.
register_req(User, Host, Password, Opts) ->
    URI = <<"sip:", Host/binary>>,
    AoR = <<User/binary, "@", Host/binary>>,
    req(<<"REGISTER">>, URI, AoR, AoR,
	[<<"Contact: <sip:", User/binary, "@10.0.0.1:40000;transport=tls>">>,
	 auth(<<"Authorization">>, User, Password, <<"REGISTER">>, URI, Opts ++ [{realm, Host}])]).

check(Req) ->
    mod_sip:check_auth(Req, 'authorization', sock()).

%%% The tests

options() ->
    ?assertMatch(#{desc := [_ | _], opts := [_ | _], example := [_ | _]}, mod_sip:mod_doc()),
    Opts = mod_sip:mod_options(?HOST),
    ?assertEqual(all, proplists:get_value(access, Opts)),
    ?assertEqual(#{}, proplists:get_value(sip_credentials, Opts)),
    ?assertEqual([], mod_sip:depends(?HOST, #{})),
    ?assertEqual(ok, mod_sip:reload(?HOST, #{}, #{})),
    ?assertEqual(ok, mod_sip:stop(<<"nowhere.example">>)),
    ?assertEqual(ok, mod_sip:locate(req(<<"OPTIONS">>, <<"sip:example.com">>, <<"ann@example.com">>, <<"example.com">>))),
    ?assertEqual(sip_users, mod_sip_opt:access(?HOST)),
    ?assertEqual(all, mod_sip_opt:access(?PLAIN)),
    ?assertEqual(all, mod_sip_opt:access(gen_mod:get_module_opts(?PLAIN, mod_sip))),
    Creds = mod_sip_opt:sip_credentials(?HOST),
    ?assertEqual(Creds, mod_sip_opt:sip_credentials(gen_mod:get_module_opts(?HOST, mod_sip))),
    ?assertEqual(#{{<<"tackysip">>, ?HOST} => {ha1, <<"3550baf729fb8e7c5812265d39bee2a7">>},
		   {<<"pbx">>, ?HOST} => {password, <<"pbx-secret">>},
		   {<<"eve">>, ?HOST} => {password, <<"eve-secret">>},
		   {<<"carl">>, ?PLAIN} => {password, <<"not-this-one">>}}, Creds),
    ?assertEqual(#{}, mod_sip_opt:sip_credentials(?PLAIN)),
    %% the release's own options, as before
    ?assert(mod_sip_opt:always_record_route(?HOST)),
    ?assertEqual(timer:seconds(120), mod_sip_opt:flow_timeout_tcp(?HOST)),
    ?assertEqual(timer:seconds(29), mod_sip_opt:flow_timeout_udp(?HOST)),
    ?assertMatch(#uri{host = ?HOST}, mod_sip_opt:record_route(?HOST)),
    ?assertMatch([#uri{host = ?HOST}], mod_sip_opt:routes(?HOST)),
    ?assertEqual([], mod_sip_opt:via(?HOST)),
    M = gen_mod:get_module_opts(?HOST, mod_sip),
    ?assert(mod_sip_opt:always_record_route(M)),
    ?assertEqual(timer:seconds(120), mod_sip_opt:flow_timeout_tcp(M)),
    ?assertEqual(timer:seconds(29), mod_sip_opt:flow_timeout_udp(M)),
    ?assertMatch(#uri{}, mod_sip_opt:record_route(M)),
    ?assertMatch([#uri{}], mod_sip_opt:routes(M)),
    ?assertEqual([], mod_sip_opt:via(M)).

valid(Opt, Yaml) ->
    econf:validate(mod_sip:mod_opt_type(Opt), Yaml).

validation() ->
    ?assertEqual({ok, #{{<<"a">>, <<"example.com">>} => {ha1, <<"0123456789abcdef0123456789abcdef">>},
			{<<"b">>, <<"example.com">>} => {password, <<"HA1 is not a prefix here">>}}},
		 valid(sip_credentials, [{<<"A@Example.com">>, <<"HA1:0123456789ABCDEF0123456789abcdef">>},
					 {<<"b@example.com">>, <<"HA1 is not a prefix here">>}])),
    ?assertEqual({ok, #{}}, valid(sip_credentials, [])),
    %% a malformed HA1 is refused, never taken for a password
    ?assertMatch({error, _, _}, valid(sip_credentials, [{<<"a@example.com">>, <<"HA1:0123">>}])),
    ?assertMatch({error, _, _}, valid(sip_credentials, [{<<"a@example.com">>, <<"HA1:0123456789abcdef0123456789abcdeg">>}])),
    ?assertMatch({error, _, _}, valid(sip_credentials, [{<<"a@example.com">>, <<"">>}])),
    %% the key an account's bare JID
    ?assertMatch({error, _, _}, valid(sip_credentials, [{<<"example.com">>, <<"pw">>}])),
    ?assertMatch({error, _, _}, valid(sip_credentials, [{<<"a@example.com/phone">>, <<"pw">>}])),
    ?assertMatch({error, _, _}, valid(sip_credentials, [{<<"a@b@c">>, <<"pw">>}])),
    ?assertMatch({error, _, _}, valid(sip_credentials, [{<<"a@example.com">>, <<"x">>}, {<<"A@example.com">>, <<"y">>}])),
    ?assertMatch({error, _, _}, valid(sip_credentials, <<"a@example.com">>)),
    ?assertEqual({ok, sip_users}, valid(access, <<"sip_users">>)),
    ?assertEqual({ok, all}, valid(access, <<"all">>)),
    %% the release's options validate as before
    ?assertEqual({ok, false}, valid(always_record_route, false)),
    ?assertEqual({ok, 60000}, valid(flow_timeout_tcp, <<"1 min">>)),
    ?assertEqual({ok, 30000}, valid(flow_timeout_udp, 30)),
    ?assertMatch({ok, #uri{host = <<"example.com">>}}, valid(record_route, <<"sip:example.com;lr">>)),
    ?assertMatch({ok, [#uri{}]}, valid(routes, [<<"sip:example.com;lr">>])),
    ?assertEqual({ok, [{tls, {<<"sip.example.com">>, 5061}}, {udp, {<<"sip.example.com">>, 5060}}]},
		 valid(via, [<<"tls://sip.example.com:5061">>,
			     [{<<"type">>, <<"udp">>}, {<<"host">>, <<"sip.example.com">>}, {<<"port">>, 5060}]])).

%% tackysip@example.com: the HA1 of "sip-secret" (configured in capitals,
%% under TackySIP), not its XMPP password.
ha1() ->
    ?assert(check(register_req(<<"tackysip">>, ?HOST, <<"sip-secret">>, []))),
    ?assertNot(check(register_req(<<"tackysip">>, ?HOST, <<"xmpp-password">>, []))),
    ?assertNot(check(register_req(<<"tackysip">>, ?HOST, <<"wrong">>, []))),
    %% a realm other than the host: no Authorization of the account at all
    ?assertNot(check(register_req(<<"tackysip">>, ?HOST, <<"sip-secret">>, [{realm, <<"other.example">>}]))),
    %% the username another account's
    ?assertNot(check(register_req(<<"tackysip">>, ?HOST, <<"sip-secret">>, [{user, <<"pbx">>}]))),
    %% no Authorization
    ?assertNot(check(req(<<"REGISTER">>, <<"sip:example.com">>, <<"tackysip@example.com">>, <<"tackysip@example.com">>))).

ha1_variants() ->
    Ok = fun(Opts) -> check(register_req(<<"tackysip">>, ?HOST, <<"sip-secret">>, Opts)) end,
    ?assert(Ok([{algorithm, <<"MD5">>}])),
    ?assert(Ok([{algorithm, <<"md5">>}])),
    ?assert(Ok([{algorithm, <<"MD5-sess">>}])),
    ?assert(Ok([{qop, <<>>}])),
    ?assert(Ok([{qop, <<"auth-int">>}])),
    ?assert(Ok([{type, <<"digest">>}])),
    ?assertNot(Ok([{algorithm, <<"SHA-256">>}])),
    ?assertNot(Ok([{type, <<"Basic">>}])),
    %% auth-int over a body
    Body = <<"v=0\r\n">>,
    URI = <<"sip:pbx@example.com">>,
    Invite = req(<<"INVITE">>, URI, <<"tackysip@example.com">>, <<"pbx@example.com">>,
		 [<<"Content-Type: application/sdp">>,
		  auth(<<"Proxy-Authorization">>, <<"tackysip">>, <<"sip-secret">>, <<"INVITE">>, URI,
		       [{qop, <<"auth-int">>}, {body, Body}])], Body),
    ?assert(mod_sip:check_auth(Invite, 'proxy-authorization', sock())),
    %% an ACK is checked as its INVITE
    Ack = req(<<"ACK">>, URI, <<"tackysip@example.com">>, <<"pbx@example.com">>,
	      [auth(<<"Proxy-Authorization">>, <<"tackysip">>, <<"sip-secret">>, <<"INVITE">>, URI, [])]),
    ?assert(mod_sip:check_auth(Ack, 'proxy-authorization', sock())).

%% pbx@example.com: its plaintext SIP password; it has no XMPP account.
plaintext() ->
    ?assert(check(register_req(<<"pbx">>, ?HOST, <<"pbx-secret">>, []))),
    ?assert(check(register_req(<<"pbx">>, ?HOST, <<"pbx-secret">>, [{algorithm, <<"MD5-sess">>}]))),
    ?assertNot(check(register_req(<<"pbx">>, ?HOST, <<"wrong">>, []))).

%% Not listed: the XMPP password, usable only when stored in plaintext.
fallback() ->
    %% ann@example.com, SCRAM'ed: not even the right password
    ?assertNot(check(register_req(<<"ann">>, ?HOST, <<"ann-password">>, []))),
    %% carl@plain.example: his XMPP password; example.com's entry for him
    %% is not plain.example's
    ?assert(check(register_req(<<"carl">>, ?PLAIN, <<"carl-password">>, []))),
    ?assertNot(check(register_req(<<"carl">>, ?PLAIN, <<"not-this-one">>, []))),
    %% no such account
    ?assertNot(check(register_req(<<"nobody">>, ?PLAIN, <<"x">>, []))),
    %% a CANCEL is never challenged
    ?assert(check(req(<<"CANCEL">>, <<"sip:pbx@example.com">>, <<"ann@example.com">>, <<"pbx@example.com">>))).

register() ->
    A = fun(Req) -> mod_sip:action(Req, sock()) end,
    ?assertEqual(register, A(register_req(<<"tackysip">>, ?HOST, <<"sip-secret">>, []))),
    ?assertEqual(register, A(register_req(<<"pbx">>, ?HOST, <<"pbx-secret">>, []))),
    ?assertEqual(register, A(register_req(<<"carl">>, ?PLAIN, <<"carl-password">>, []))),
    %% eve: her credential is right, but she is not in sip_users
    ?assertEqual(deny, A(register_req(<<"eve">>, ?HOST, <<"eve-secret">>, []))),
    %% unauthenticated: challenged
    ?assertEqual({auth, ?HOST}, A(register_req(<<"tackysip">>, ?HOST, <<"wrong">>, []))),
    ?assertEqual({auth, ?HOST}, A(register_req(<<"ann">>, ?HOST, <<"ann-password">>, []))),
    ?assertEqual({auth, ?HOST}, A(register_req(<<"eve">>, ?HOST, <<"wrong">>, []))),
    %% not ours
    ?assertEqual(deny, A(req(<<"REGISTER">>, <<"sip:elsewhere.example">>, <<"a@elsewhere.example">>, <<"a@elsewhere.example">>))),
    ?assertEqual(deny, A(req(<<"REGISTER">>, <<"sip:example.com">>, <<"a@elsewhere.example">>, <<"a@elsewhere.example">>))),
    ?assertEqual({unsupported, [<<"gruu">>]},
		 A(req(<<"REGISTER">>, <<"sip:example.com">>, <<"pbx@example.com">>, <<"pbx@example.com">>,
		       [<<"Require: gruu">>]))).

%% Proxy-Authorization of From for URI, a request From -> To.
invite(From, Password, To) ->
    invite(From, Password, To, []).
invite(From, Password, To, Hdrs) ->
    URI = <<"sip:", To/binary>>,
    [User, Host] = binary:split(From, <<"@">>),
    req(<<"INVITE">>, URI, From, To,
	[auth(<<"Proxy-Authorization">>, User, Password, <<"INVITE">>, URI, [{realm, Host}]) | Hdrs]).

route() ->
    A = fun(Req) -> mod_sip:action(Req, sock()) end,
    %% pbx registered, then tackysip's INVITE goes to it, and pbx's
    %% to the unregistered tackysip finds no one
    Resp = mod_sip:request(register_req(<<"pbx">>, ?HOST, <<"pbx-secret">>, []), sock(), undefined),
    ?assertMatch(#sip{type = response, status = 200}, Resp),
    ?assertMatch([_], mod_sip_registrar:find_sockets(<<"pbx">>, ?HOST)),
    ?assertEqual({relay, ?HOST}, A(invite(<<"tackysip@example.com">>, <<"sip-secret">>, <<"pbx@example.com">>))),
    ?assertEqual(not_found, A(invite(<<"pbx@example.com">>, <<"pbx-secret">>, <<"tackysip@example.com">>))),
    ?assertEqual(to_me, A(invite(<<"pbx@example.com">>, <<"pbx-secret">>, <<"example.com">>))),
    %% out of the domain
    ?assertEqual({relay, ?HOST}, A(invite(<<"pbx@example.com">>, <<"pbx-secret">>, <<"x@elsewhere.example">>))),
    %% eve authenticates and is refused; unauthenticated she is challenged
    ?assertEqual(deny, A(invite(<<"eve@example.com">>, <<"eve-secret">>, <<"pbx@example.com">>))),
    ?assertEqual({proxy_auth, ?HOST}, A(invite(<<"eve@example.com">>, <<"wrong">>, <<"pbx@example.com">>))),
    ?assertEqual({proxy_auth, ?HOST}, A(invite(<<"ann@example.com">>, <<"ann-password">>, <<"pbx@example.com">>))),
    %% plain.example lets everyone
    ?assertEqual(not_found, A(invite(<<"carl@plain.example">>, <<"carl-password">>, <<"dora@plain.example">>))),
    %% a CANCEL is not challenged, but the access rule holds
    Cancel = fun(From) -> A(req(<<"CANCEL">>, <<"sip:pbx@example.com">>, From, <<"pbx@example.com">>)) end,
    ?assertEqual({relay, ?HOST}, Cancel(<<"tackysip@example.com">>)),
    ?assertEqual(deny, Cancel(<<"eve@example.com">>)),
    %% a From whose user is no JID's
    ?assertEqual(deny, mod_sip:action_route(#uri{user = <<"a b">>, host = ?HOST}, #uri{user = <<"pbx">>, host = ?HOST},
					    req(<<"CANCEL">>, <<"sip:pbx@example.com">>, <<"x@example.com">>, <<"pbx@example.com">>),
					    sock())),
    %% an external sender: challenged for a local recipient, let through
    %% only authenticated (here a user of a host of this server's that does
    %% not run mod_sip), never to another domain
    ?assertEqual({relay, ?HOST}, A(invite(<<"dora@nosip.example">>, <<"dora-password">>, <<"pbx@example.com">>))),
    ?assertEqual({proxy_auth, ?HOST}, A(invite(<<"dora@nosip.example">>, <<"wrong">>, <<"pbx@example.com">>))),
    ?assertEqual({proxy_auth, ?HOST}, A(invite(<<"mallory@elsewhere.example">>, <<"x">>, <<"pbx@example.com">>))),
    ?assertEqual({proxy_auth, ?HOST}, A(req(<<"INVITE">>, <<"sip:pbx@example.com">>, <<"mallory@elsewhere.example">>, <<"pbx@example.com">>))),
    ?assertEqual(deny, A(req(<<"INVITE">>, <<"sip:x@elsewhere.example">>, <<"m@elsewhere.example">>, <<"x@elsewhere.example">>))),
    %% the header checks before any of it
    ?assertEqual({unsupported, [<<"foo">>]},
		 A(invite(<<"pbx@example.com">>, <<"pbx-secret">>, <<"x@example.com">>, [<<"Proxy-Require: foo">>]))),
    ?assertEqual(malformed, A(invite(<<"pbx@example.com">>, <<"pbx-secret">>, <<"x@example.com">>, [<<"To: <sip:y@example.com>">>]))),
    MaxFwd0 = fun(M) -> (req(M, <<"sip:example.com">>, <<"pbx@example.com">>, <<"example.com">>))#sip{} end,
    ?assertEqual(to_me, A(zero(MaxFwd0(<<"OPTIONS">>)))),
    ?assertEqual(loop, A(zero(MaxFwd0(<<"INVITE">>)))).

zero(#sip{hdrs = Hdrs} = Req) ->
    Req#sip{hdrs = lists:keyreplace('max-forwards', 1, Hdrs, {'max-forwards', 0})}.

%% Each action through request/3, as the transaction layer calls it.
requests() ->
    R = fun(Req) -> mod_sip:request(Req, sock(), undefined) end,
    Pbx = fun(Method, To, Hdrs) ->
		  URI = <<"sip:", To/binary>>,
		  req(Method, URI, <<"pbx@example.com">>, To,
		      [auth(<<"Proxy-Authorization">>, <<"pbx">>, <<"pbx-secret">>, Method, URI, []) | Hdrs])
	  end,
    %% to the domain itself: OPTIONS answered, REGISTER and the rest not
    ?assertMatch(#sip{status = 200}, R(Pbx(<<"OPTIONS">>, ?HOST, []))),
    ?assertMatch(#sip{status = 400}, R((Pbx(<<"REGISTER">>, ?HOST, []))#sip{uri = #uri{user = <<"pbx">>, host = ?HOST}})),
    ?assertMatch(#sip{status = 405}, R(Pbx(<<"INFO">>, ?HOST, []))),
    ?assertMatch(#sip{status = 483}, R(zero(Pbx(<<"INFO">>, ?HOST, [])))),
    ?assertMatch(#sip{status = 420}, R(Pbx(<<"INFO">>, ?HOST, [<<"Proxy-Require: foo">>]))),
    ?assertMatch(#sip{status = 407}, R(invite(<<"pbx@example.com">>, <<"wrong">>, <<"x@example.com">>))),
    ?assertMatch(#sip{status = 401}, R(register_req(<<"pbx">>, ?HOST, <<"wrong">>, []))),
    ?assertMatch(#sip{status = 480}, R(invite(<<"pbx@example.com">>, <<"pbx-secret">>, <<"nobody@example.com">>))),
    ?assertMatch(#sip{status = 400}, R(Pbx(<<"INFO">>, <<"x@example.com">>, [<<"To: <sip:y@example.com>">>]))),
    %% refused by access: 403, a REGISTER and a request alike
    ?assertMatch(#sip{status = 403}, R(register_req(<<"eve">>, ?HOST, <<"eve-secret">>, []))),
    ?assertMatch(#sip{status = 403}, R(invite(<<"eve@example.com">>, <<"eve-secret">>, <<"pbx@example.com">>))),
    ?assertMatch(#sip{status = 401}, R(register_req(<<"eve">>, ?HOST, <<"wrong">>, []))),
    ?assertEqual(ok, mod_sip:request(Pbx(<<"INFO">>, ?HOST, []), sock())),
    ?assertEqual(ok, mod_sip:message_out(Pbx(<<"INFO">>, ?HOST, []), sock())),
    ?assertEqual(ok, mod_sip:response(Pbx(<<"INFO">>, ?HOST, []), sock())),
    ?assertEqual(ok, mod_sip:data_in(<<"x">>, sock())),
    ?assertEqual(ok, mod_sip:data_out(<<"x">>, sock())).

message_in() ->
    Opts = req(<<"OPTIONS">>, <<"sip:example.com">>, <<"pbx@example.com">>, <<"example.com">>),
    ?assertMatch(#sip{status = 200}, mod_sip:message_in(zero(Opts), sock())),
    %% one to relay is left to the transaction layer
    ?assertEqual(ok, mod_sip:message_in(invite(<<"tackysip@example.com">>, <<"sip-secret">>, <<"pbx@example.com">>), sock())),
    ?assertEqual(ok, mod_sip:message_in(Opts#sip{method = <<"ACK">>}, sock())),
    ?assertEqual(ok, mod_sip:message_in(#sip{type = response}, sock())),
    _ = mod_sip:message_in(ping, sock()).

ack() ->
    Ack = fun(From, Password, To) ->
		  URI = <<"sip:", To/binary>>,
		  [User, Host] = binary:split(From, <<"@">>),
		  req(<<"ACK">>, URI, From, To,
		      [auth(<<"Proxy-Authorization">>, User, Password, <<"INVITE">>, URI, [{realm, Host}])])
	  end,
    %% authenticated, out of the domain to a port refusing: routed
    %% statelessly, nowhere
    ?assertEqual(error, mod_sip:request(Ack(<<"pbx@example.com">>, <<"pbx-secret">>, <<"x@127.0.0.1:1;transport=tcp">>), sock())),
    %% to no one registered
    ?assertEqual(ok, mod_sip:request(Ack(<<"pbx@example.com">>, <<"pbx-secret">>, <<"nobody@example.com">>), sock())),
    %% unauthenticated, no Route of ours: dropped
    _ = mod_sip:request(Ack(<<"pbx@example.com">>, <<"wrong">>, <<"nobody@example.com">>), sock()),
    %% refused
    ?assertEqual(ok, mod_sip:request(Ack(<<"eve@example.com">>, <<"eve-secret">>, <<"pbx@example.com">>), sock())).

%% Out of the domain, to a port refusing (the proxy, a process of its own,
%% finds so later).
relay() ->
    Req = invite(<<"tackysip@example.com">>, <<"sip-secret">>, <<"x@127.0.0.1:1;transport=tcp">>),
    ?assertMatch({mod_sip_proxy, route, [Pid]} when is_pid(Pid),
		 mod_sip:request(Req, sock(), undefined)),
    %% the proxy does not start: the supervisor (here a stand-in for it)
    %% refuses
    ok = supervisor:terminate_child(ejabberd_gen_mod_sup, mod_sip_proxy_sup),
    Refuser = spawn(fun() -> receive {'$gen_call', From, {start_child, _}} -> gen:reply(From, {error, refused}) end end),
    true = register(mod_sip_proxy_sup, Refuser),
    try
	?assertEqual({error, refused}, mod_sip:request(Req, sock(), undefined))
    after
	catch unregister(mod_sip_proxy_sup),
	{ok, _} = supervisor:restart_child(ejabberd_gen_mod_sup, mod_sip_proxy_sup)
    end.
