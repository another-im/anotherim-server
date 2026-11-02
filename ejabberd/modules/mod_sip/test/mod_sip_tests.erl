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
			       {"the proxy, started and not", fun relay/0},
			       {"nonces: minted here, fresh, stale", fun nonces/0},
			       {"a dialog over TCP: in-dialog requests on the signed Route", fun dialog/0},
			       {"a fork with a dead branch", fun fork/0}]]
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
%% type, body (auth-int), nonce (by default one the server minted now).
auth(Name, User, Password, Method, URI, Opts) ->
    Realm = proplists:get_value(realm, Opts, ?HOST),
    Algo = proplists:get_value(algorithm, Opts, <<>>),
    QOP = proplists:get_value(qop, Opts, <<"auth">>),
    Body = proplists:get_value(body, Opts, <<>>),
    Nonce = proplists:get_value(nonce, Opts, mod_sip:make_nonce(Realm, erlang:system_time(second))),
    CNonce = <<"cn0nce">>, NC = <<"00000001">>,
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
%% finds so later); and the proxy's callbacks with nothing to do.
relay() ->
    ?assertEqual({next_state, wait_for_request, st}, mod_sip_proxy:wait_for_request(other, st)),
    ?assertEqual({next_state, wait_for_response, st}, mod_sip_proxy:wait_for_response(other, st)),
    ?assertEqual({next_state, name, st}, mod_sip_proxy:handle_event(other, name, st)),
    ?assertEqual({reply, ok, name, st}, mod_sip_proxy:handle_sync_event(other, self(), name, st)),
    ?assertEqual({next_state, name, st}, mod_sip_proxy:handle_info(other, name, st)),
    ?assertEqual(ok, mod_sip_proxy:terminate(normal, name, st)),
    ?assertEqual({ok, name, st}, mod_sip_proxy:code_change(old, name, st, extra)),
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

%% The nonce: this server's, for this realm, within five minutes; one only
%% too old is stale (the digest itself right), and is challenged again
%% with stale=true.
nonces() ->
    Now = erlang:system_time(second),
    Reg = fun(Password, Nonce) -> register_req(<<"pbx">>, ?HOST, Password, [{nonce, Nonce}]) end,
    ?assert(check(Reg(<<"pbx-secret">>, mod_sip:make_nonce(?HOST, Now - 290)))),
    ?assertEqual(stale, check(Reg(<<"pbx-secret">>, mod_sip:make_nonce(?HOST, Now - 301)))),
    ?assertNot(check(Reg(<<"wrong">>, mod_sip:make_nonce(?HOST, Now - 301)))),
    %% minted for another realm, in the future, forged, malformed, random
    ?assertNot(check(Reg(<<"pbx-secret">>, mod_sip:make_nonce(?PLAIN, Now)))),
    ?assertNot(check(Reg(<<"pbx-secret">>, mod_sip:make_nonce(?HOST, Now + 60)))),
    [TS, MAC] = binary:split(mod_sip:make_nonce(?HOST, Now), <<".">>),
    ?assertNot(check(Reg(<<"pbx-secret">>, <<(integer_to_binary(binary_to_integer(TS) - 1))/binary, ".", MAC/binary>>))),
    ?assertNot(check(Reg(<<"pbx-secret">>, <<TS/binary, ".", MAC/binary, "00">>))),
    ?assertNot(check(Reg(<<"pbx-secret">>, <<"x.", MAC/binary>>))),
    ?assertNot(check(Reg(<<"pbx-secret">>, TS))),
    ?assertNot(check(Reg(<<"pbx-secret">>, <<"0123456789abcdef0123456789abcdef01234567">>))),
    %% the HA1 credential and the XMPP password's fallback likewise
    ?assertEqual(stale, check(register_req(<<"tackysip">>, ?HOST, <<"sip-secret">>, [{nonce, mod_sip:make_nonce(?HOST, Now - 400)}]))),
    ?assertEqual(stale, check(register_req(<<"carl">>, ?PLAIN, <<"carl-password">>, [{nonce, mod_sip:make_nonce(?PLAIN, Now - 400)}]))),
    %% the challenges: a fresh nonce of the server's in each, stale=true
    %% only for a stale one
    A = fun(Req) -> mod_sip:action(Req, sock()) end,
    R = fun(Req) -> mod_sip:request(Req, sock(), undefined) end,
    StaleReg = Reg(<<"pbx-secret">>, mod_sip:make_nonce(?HOST, Now - 301)),
    ?assertEqual({auth, ?HOST, stale}, A(StaleReg)),
    #sip{status = 401, hdrs = H1} = R(StaleReg),
    {<<"Digest">>, P1} = esip:get_hdr('www-authenticate', H1),
    ?assertEqual(<<"true">>, esip:get_param(<<"stale">>, P1)),
    ?assert(fresh(esip:unquote(esip:get_param(<<"nonce">>, P1)))),
    #sip{status = 401, hdrs = H2} = R(Reg(<<"wrong">>, mod_sip:make_nonce(?HOST, Now))),
    {<<"Digest">>, P2} = esip:get_hdr('www-authenticate', H2),
    ?assertEqual(<<>>, esip:get_param(<<"stale">>, P2)),
    ?assertEqual(<<"\"example.com\"">>, esip:get_param(<<"realm">>, P2)),
    ?assert(fresh(esip:unquote(esip:get_param(<<"nonce">>, P2)))),
    Old = [{nonce, mod_sip:make_nonce(?HOST, Now - 301)}],
    StaleInvite = req(<<"INVITE">>, <<"sip:pbx@example.com">>, <<"tackysip@example.com">>, <<"pbx@example.com">>,
		      [auth(<<"Proxy-Authorization">>, <<"tackysip">>, <<"sip-secret">>, <<"INVITE">>,
			    <<"sip:pbx@example.com">>, Old)]),
    ?assertEqual({proxy_auth, ?HOST, stale}, A(StaleInvite)),
    #sip{status = 407, hdrs = H3} = R(StaleInvite),
    {<<"Digest">>, P3} = esip:get_hdr('proxy-authenticate', H3),
    ?assertEqual(<<"true">>, esip:get_param(<<"stale">>, P3)),
    %% an external sender's (a user of nosip.example)
    ?assertEqual({proxy_auth, ?HOST, stale},
		 A(req(<<"INVITE">>, <<"sip:pbx@example.com">>, <<"dora@nosip.example">>, <<"pbx@example.com">>,
		       [auth(<<"Proxy-Authorization">>, <<"dora">>, <<"dora-password">>, <<"INVITE">>,
			     <<"sip:pbx@example.com">>, [{realm, <<"nosip.example">>},
							 {nonce, mod_sip:make_nonce(<<"nosip.example">>, Now - 301)}])]))),
    %% an ACK with a stale nonce and no signed Route: dropped
    StaleAck = (StaleInvite)#sip{method = <<"ACK">>},
    ?assertEqual(error, mod_sip:request(StaleAck, sock())).

fresh(Nonce) ->
    [TS, _] = binary:split(Nonce, <<".">>),
    erlang:system_time(second) - binary_to_integer(TS) < 5 andalso
	mod_sip:make_nonce(?HOST, binary_to_integer(TS)) == Nonce.

%%% Over TCP, through the listener mod_sip_tests.yml opens: real
%%% connections, the registrar's bindings, the proxy forking and
%%% relaying.

-define(PORT, 15060).

%% A connection, its unread bytes in the process dictionary.
connect() ->
    {ok, S} = gen_tcp:connect({127,0,0,1}, ?PORT, [binary, {active, false}, {nodelay, true}]),
    put({buf, S}, <<>>),
    S.

local(S) ->
    {ok, {_, Port}} = inet:sockname(S),
    <<"127.0.0.1:", (integer_to_binary(Port))/binary>>.

send(S, #sip{} = Msg) ->
    ok = gen_tcp:send(S, esip:encode(Msg));
send(S, Bin) ->
    ok = gen_tcp:send(S, Bin).

%% The next message on S, or timeout.
recv(S) ->
    recv(S, 5000).
recv(S, Timeout) ->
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
		    {ok, Msg} = esip:decode(<<Head/binary, "\r\n\r\n", Body/binary>>),
		    Msg;
		_ ->
		    more(S, Timeout)
	    end;
	_ ->
	    more(S, Timeout)
    end.

more(S, Timeout) ->
    case gen_tcp:recv(S, 0, Timeout) of
	{ok, Data} ->
	    put({buf, S}, <<(get({buf, S}))/binary, Data/binary>>),
	    recv(S, Timeout);
	{error, Why} ->
	    Why
    end.

%% The next message on S that is not a 100 Trying.
recv_final(S) ->
    case recv(S) of
	#sip{type = response, status = 100} -> recv_final(S);
	Msg -> Msg
    end.

%% A request as text: Method RURI, From (with its tag), To (with a tag
%% when within a dialog), Call-ID, CSeq, more headers.
text(S, Method, RURI, {From, FTag}, {To, TTag}, CallID, CSeq, Hdrs) ->
    iolist_to_binary(
      [Method, " ", RURI, " SIP/2.0\r\n",
       "Via: SIP/2.0/TCP ", local(S), ";branch=z9hG4bK", integer_to_binary(erlang:unique_integer([positive])), "\r\n",
       "Max-Forwards: 70\r\n",
       "From: <sip:", From, ">;tag=", FTag, "\r\n",
       "To: <sip:", To, ">", case TTag of <<>> -> []; _ -> [";tag=", TTag] end, "\r\n",
       "Call-ID: ", CallID, "\r\n",
       "CSeq: ", integer_to_binary(CSeq), " ", Method, "\r\n",
       [[H, "\r\n"] || H <- Hdrs],
       "Content-Length: 0\r\n\r\n"]).

%% User@Host registered over S, its contact on S's local address.
register_on(S, User, Host, Password) ->
    URI = <<"sip:", Host/binary>>,
    AoR = <<User/binary, "@", Host/binary>>,
    send(S, text(S, <<"REGISTER">>, URI, {AoR, <<"r">>}, {AoR, <<>>},
		 <<"reg-", (local(S))/binary>>, 1,
		 [<<"Contact: <sip:", User/binary, "@", (local(S))/binary, ";transport=tcp>">>,
		  auth(<<"Authorization">>, User, Password, <<"REGISTER">>, URI, [{realm, Host}])])),
    #sip{type = response, status = 200} = recv_final(S).

%% UA's answer to Req: Status, its To tag, its Contact on S.
answer(S, #sip{hdrs = Hdrs} = Req, Status, Tag) ->
    {_, ToURI, ToParams} = esip:get_hdr('to', Hdrs),
    Hdrs1 = esip:set_hdr('to', {<<>>, ToURI, esip:set_param(<<"tag">>, Tag, ToParams)}, Hdrs),
    Resp = esip:make_response(Req#sip{hdrs = Hdrs1},
			      #sip{type = response, status = Status,
				   hdrs = [{'contact', [{<<>>, #uri{user = ToURI#uri.user, host = <<"127.0.0.1">>,
								   port = port(S)}, []}]}]}),
    send(S, Resp).

port(S) ->
    {ok, {_, Port}} = inet:sockname(S),
    Port.

%% tackysip calls pbx: the INVITE authenticated, every in-dialog request
%% after it on the Route the proxy signed, from either side, with no
%% Proxy-Authorization; a Route signed for another dialog is challenged.
dialog() ->
    %% the bindings the tests before left, over no real connection, gone
    {atomic, ok} = mnesia:clear_table(sip_session),
    T = connect(), P = connect(),
    register_on(T, <<"tackysip">>, ?HOST, <<"sip-secret">>),
    register_on(P, <<"pbx">>, ?HOST, <<"pbx-secret">>),
    CallID = <<"call-dialog">>,
    Tack = <<"tackysip@example.com">>, Pbx = <<"pbx@example.com">>,
    PbxURI = <<"sip:pbx@example.com">>,
    send(T, text(T, <<"INVITE">>, PbxURI, {Tack, <<"tt">>}, {Pbx, <<>>}, CallID, 1,
		 [<<"Contact: <sip:tackysip@", (local(T))/binary, ";transport=tcp>">>,
		  auth(<<"Proxy-Authorization">>, <<"tackysip">>, <<"sip-secret">>, <<"INVITE">>, PbxURI, [])])),
    #sip{type = request, method = <<"INVITE">>} = Invite = recv_final(P),
    %% the proxy's own Record-Route, signed, and our Proxy-Authorization gone
    [{_, RR, _}] = esip:get_hdrs('record-route', Invite#sip.hdrs),
    ?assertMatch(#uri{host = ?HOST, user = <<_, _/binary>>}, RR),
    ?assertEqual([], esip:get_hdrs('proxy-authorization', Invite#sip.hdrs)),
    answer(P, Invite, 180, <<"pt">>),
    #sip{type = response, status = 180} = recv_final(T),
    answer(P, Invite, 200, <<"pt">>),
    #sip{type = response, status = 200, hdrs = OkHdrs} = recv_final(T),
    ?assertMatch([{_, RR, _}], esip:get_hdrs('record-route', OkHdrs)),
    Route = <<"Route: <", (iolist_to_binary(esip:encode_uri(RR)))/binary, ">">>,
    InDialog = fun(S, Method, {From, FTag}, {To, TTag}, CSeq, Hdrs) ->
		       send(S, text(S, Method, <<"sip:", To/binary>>, {From, FTag}, {To, TTag}, CallID, CSeq,
				    [Route | Hdrs]))
	       end,
    %% the caller's ACK
    InDialog(T, <<"ACK">>, {Tack, <<"tt">>}, {Pbx, <<"pt">>}, 1, []),
    #sip{type = request, method = <<"ACK">>} = recv(P),
    %% the caller's INFO and re-INVITE, the callee's UPDATE and BYE: no
    %% Proxy-Authorization, each relayed and answered
    lists:foreach(
      fun({From, To, Method, CSeq}) ->
	      {S, Other} = case From of
			       {Tack, _} -> {T, P};
			       _ -> {P, T}
			   end,
	      InDialog(S, Method, From, To, CSeq, []),
	      #sip{type = request, method = Method} = Req = recv_final(Other),
	      {_, _, ToParams} = esip:get_hdr('to', Req#sip.hdrs),
	      answer(Other, Req, 200, esip:get_param(<<"tag">>, ToParams)),
	      ?assertMatch(#sip{type = response, status = 200}, recv_final(S))
      end,
      [{{Tack, <<"tt">>}, {Pbx, <<"pt">>}, <<"INFO">>, 2},
       {{Tack, <<"tt">>}, {Pbx, <<"pt">>}, <<"INVITE">>, 3},
       {{Pbx, <<"pt">>}, {Tack, <<"tt">>}, <<"UPDATE">>, 1},
       {{Pbx, <<"pt">>}, {Tack, <<"tt">>}, <<"BYE">>, 2}]),
    %% the same Route on another Call-ID, and on no dialog at all (no To
    %% tag): challenged
    send(T, text(T, <<"INFO">>, PbxURI, {Tack, <<"tt">>}, {Pbx, <<"pt">>}, <<"call-other">>, 1, [Route])),
    ?assertMatch(#sip{type = response, status = 407}, recv_final(T)),
    send(T, text(T, <<"INFO">>, PbxURI, {Tack, <<"tt">>}, {Pbx, <<>>}, CallID, 4, [Route])),
    ?assertMatch(#sip{type = response, status = 407}, recv_final(T)),
    %% a Route of another host's, one of ours not signed, none
    send(T, text(T, <<"INFO">>, PbxURI, {Tack, <<"tt">>}, {Pbx, <<"pt">>}, CallID, 5,
		 [<<"Route: <sip:", (RR#uri.user)/binary, "@elsewhere.example;lr>">>])),
    ?assertMatch(#sip{type = response, status = 407}, recv_final(T)),
    send(T, text(T, <<"INFO">>, PbxURI, {Tack, <<"tt">>}, {Pbx, <<"pt">>}, CallID, 6,
		 [<<"Route: <sip:garbage@example.com;lr>">>])),
    ?assertMatch(#sip{type = response, status = 407}, recv_final(T)),
    send(T, text(T, <<"INFO">>, PbxURI, {Tack, <<"tt">>}, {Pbx, <<"pt">>}, CallID, 7, [])),
    ?assertMatch(#sip{type = response, status = 407}, recv_final(T)),
    %% an ACK outside the dialog (no To tag): the proxy's own check of the
    %% signature lets it through, statelessly, as before; unsigned or not
    %% our Route, dropped
    send(T, text(T, <<"ACK">>, PbxURI, {Tack, <<"tt">>}, {Pbx, <<>>}, CallID, 1, [Route])),
    #sip{type = request, method = <<"ACK">>} = recv(P),
    Ack = fun(R) -> mod_sip:request(req(<<"ACK">>, PbxURI, Tack, Pbx, [R]), sock()) end,
    ?assertEqual(error, Ack(<<"Route: <sip:garbage@example.com;lr>">>)),
    ?assertEqual(error, Ack(<<"Route: <sip:x@elsewhere.example;lr>">>)),
    gen_tcp:close(T), gen_tcp:close(P).

%% pbx registered twice, one connection since gone: the INVITE reaches
%% the live one; carl's only binding gone: the INVITE fails.
fork() ->
    T = connect(), P = connect(), P2 = connect(), C = connect(),
    register_on(T, <<"tackysip">>, ?HOST, <<"sip-secret">>),
    register_on(P, <<"pbx">>, ?HOST, <<"pbx-secret">>),
    register_on(P2, <<"pbx">>, ?HOST, <<"pbx-secret">>),
    %% and a third binding of pbx's over UDP
    {ok, U} = gen_udp:open(0, [binary, {active, false}, {ip, {127,0,0,1}}]),
    {ok, UPort} = inet:port(U),
    ULocal = <<"127.0.0.1:", (integer_to_binary(UPort))/binary>>,
    UReg = binary:replace(
	     binary:replace(text(T, <<"REGISTER">>, <<"sip:example.com">>, {<<"pbx@example.com">>, <<"u">>},
				 {<<"pbx@example.com">>, <<>>}, <<"reg-udp">>, 1,
				 [<<"Contact: <sip:pbx@", ULocal/binary, ";transport=udp">>,
				  auth(<<"Authorization">>, <<"pbx">>, <<"pbx-secret">>, <<"REGISTER">>,
				       <<"sip:example.com">>, [])]),
	       <<"SIP/2.0/TCP ", (local(T))/binary>>, <<"SIP/2.0/UDP ", ULocal/binary>>),
	     <<"pbx@", (local(T))/binary>>, <<"pbx@", ULocal/binary>>),
    ok = gen_udp:send(U, {127,0,0,1}, ?PORT, UReg),
    ?assertMatch(#sip{type = response, status = 200}, udp_recv(U)),
    register_on(C, <<"carl">>, ?PLAIN, <<"carl-password">>),
    close(P2),
    close(C),
    ?assert(length(mod_sip_registrar:find_sockets(<<"pbx">>, ?HOST)) >= 2),
    Tack = <<"tackysip@example.com">>,
    Invite = fun(To, CallID) ->
		     URI = <<"sip:", To/binary>>,
		     send(T, text(T, <<"INVITE">>, URI, {Tack, <<"tf">>}, {To, <<>>}, CallID, 1,
				  [<<"Contact: <sip:tackysip@", (local(T))/binary, ";transport=tcp>">>,
				   auth(<<"Proxy-Authorization">>, <<"tackysip">>, <<"sip-secret">>, <<"INVITE">>, URI, [])]))
	     end,
    Invite(<<"pbx@example.com">>, <<"call-fork">>),
    #sip{type = request, method = <<"INVITE">>} = Req = recv_final(P),
    #sip{type = request, method = <<"INVITE">>} = UReq = udp_recv(U),
    answer(P, Req, 486, <<"pf">>),
    ok = gen_udp:send(U, {127,0,0,1}, ?PORT,
		      esip:encode(esip:make_response(UReq, #sip{type = response, status = 603}, <<"uf">>))),
    ?assertMatch(#sip{type = response, status = 603}, recv_final(T)),
    #sip{type = request, method = <<"ACK">>} = recv(P),
    gen_udp:close(U),
    Invite(<<"carl@plain.example">>, <<"call-dead">>),
    #sip{type = response, status = Status} = recv_final(T),
    ?assert(Status >= 500),
    gen_tcp:close(T), gen_tcp:close(P).

%% S closed, and its connection's process on the server gone.
close(S) ->
    Port = port(S),
    gen_tcp:close(S),
    wait_gone(Port, 50).

wait_gone(Port, 0) ->
    error({still_there, Port});
wait_gone(Port, N) ->
    Alive = [Pid || #sip_socket{peer = {_, P}, pid = Pid} <- all_sockets(), P == Port, is_process_alive(Pid)],
    case Alive of
	[] -> ok;
	_ -> timer:sleep(100), wait_gone(Port, N - 1)
    end.

all_sockets() ->
    [Sock || {Sock, _} <- mod_sip_registrar:find_sockets(<<"pbx">>, ?HOST)
		 ++ mod_sip_registrar:find_sockets(<<"carl">>, ?PLAIN)].

udp_recv(U) ->
    {ok, {_, _, Data}} = gen_udp:recv(U, 0, 5000),
    {ok, Msg} = esip:decode(Data),
    case Msg of
	#sip{type = response, status = 100} -> udp_recv(U);
	_ -> Msg
    end.
