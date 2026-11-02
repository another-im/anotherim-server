%%% mod_asip's tests, on an ejabberd started in this node with
%%% mod_asip_tests.yml: the module's options and setup checks, the
%%% registrar over a real SIP listener (the PBX's digest against
%%% peer_password, HMAC nonces and stale ones, bindings, flows and their
%%% keepalive, expiry), the route of sip.<vhost> (disco, caps, jabber:iq:
%%% gateway, presence of the service and of the numbers, bounces, the
%%% access rule) with devices of mod_asip_test_lib's, and the helpers.
-module(mod_asip_tests).
-export([log/2, filter/1]).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include_lib("esip/include/esip.hrl").

-import(mod_asip_test_lib, [connect/0, recv/1, recv/2, send/2, register/3, register/4, req/9, addr/2, addr/3,
			    device/1, stop_device/1, next/1, next/2, quiet/2, flush/0, iq/3, iq_get/3,
			    send_msg/3, jmi_el/2, err_cond/1]).

-define(HOST, <<"example.com">>).
-define(OTHER, <<"other.example">>).
-define(SIP, <<"sip.example.com">>).
-define(PHONE, <<"ann@example.com/phone">>).
-define(BOB, <<"bob@example.com/desk">>).
-define(NUMBER, <<"+3725551234">>).

ejabberd_test_() ->
    {setup,
     fun() -> test_runner:start_ejabberd(?MODULE) end,
     fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 60, {Name, fun() -> try F() after flush() end end}}
	      || {Name, F} <- [{"the options and their accessors", fun options/0},
			       {"the setup checked at start and reload", fun setup_checks/0},
			       {"REGISTER: the peer's digest, nonces", fun register_auth/0},
			       {"REGISTER: bindings, expiry, flows", fun register_bindings/0},
			       {"REGISTER: more bindings, the registrar gone", fun register_more/0},
			       {"REGISTER: a flow over UDP", fun register_udp/0},
			       {"SIP requests that are no call", fun sip_misc/0},
			       {"disco and caps", fun disco/0},
			       {"jabber:iq:gateway", fun gateway/0},
			       {"other iqs, messages, the access rule", fun stanzas/0},
			       {"presence of the service and the numbers", fun presence/0},
			       {"the numbers remembered, and a new domain", fun seen/0},
			       {"numbers, addresses and log text", fun helpers/0},
			       {"the module's processes", fun module_processes/0}]]
     end}.

%%%===================================================================
%%% options
%%%===================================================================
options() ->
    #{desc := [_], opts := DocOpts, example := [_ | _]} = mod_asip:mod_doc(),
    %% every option documented
    ?assertEqual(lists:sort([O || {O, _} <- mod_asip:mod_options(?HOST)] ++ [peer_password]),
		 lists:sort([O || {O, _} <- DocOpts])),
    ?assertEqual([], mod_asip:depends(?HOST, #{})),
    Defaults = mod_asip:mod_options(?HOST),
    ?assert(lists:member(peer_password, Defaults)),
    ?assertEqual({host, <<"sip.example.com">>}, lists:keyfind(host, 1, Defaults)),
    V = fun(Opt, Val) -> econf:validate(mod_asip:mod_opt_type(Opt), Val) end,
    ?assertEqual({ok, 1500}, V(gather_ms, 1500)),
    ?assertMatch({error, _, _}, V(gather_ms, 0)),
    ?assertMatch({error, _, _}, V(peer_password, <<>>)),
    ?assertEqual({ok, <<"x">>}, V(peer_password, <<"x">>)),
    ?assertEqual({ok, <<"pbx">>}, V(peer, <<"PBX">>)),
    ?assertMatch({error, _, _}, V(peer, <<"a@b">>)),
    ?assertEqual({ok, 60000}, V(ring_timeout, 60)),
    %% at most 120 s: esip's transaction of the PBX's INVITE lives 5 minutes
    ?assertEqual({ok, 120000}, V(ring_timeout, 120)),
    ?assertMatch({error, _, _}, V(ring_timeout, 121)),
    ?assertEqual({ok, true}, V(allow_udp, true)),
    ?assertMatch({error, _, _}, V(allow_udp, <<"maybe">>)),
    ?assertEqual({ok, 300000}, V(nonce_ttl, 300)),
    ?assertMatch({ok, _}, V(access, local)),
    ?assertEqual({ok, <<"Phone">>}, V(name, <<"Phone">>)),
    ?assertMatch({ok, _}, V(host, <<"sip.example.com">>)),
    ?assertMatch({ok, #uri{host = <<"chat.example">>, port = 5061}},
		 V(contact, <<"sip:chat.example:5061;transport=tls">>)),
    ?assertMatch({error, _, _}, V(contact, <<"chat.example:5061">>)),
    ?assertEqual(undefined, mod_asip_opt:contact(?HOST)),
    %% every accessor, by host and by options
    Opts = gen_mod:get_module_opts(?OTHER, mod_asip),
    [?assertEqual(mod_asip_opt:F(?OTHER), mod_asip_opt:F(Opts))
     || F <- [access, allow_udp, contact, gather_ms, host, name, nonce_ttl, peer, peer_password, ring_timeout]],
    ?assertNot(mod_asip_opt:allow_udp(?OTHER)),
    ?assert(mod_asip_opt:allow_udp(?HOST)),
    ?assertEqual(<<"phone.other.example">>, mod_asip_opt:host(?OTHER)),
    ?assertEqual(<<"freeswitch">>, mod_asip_opt:peer(?OTHER)),
    ?assertEqual(1000, mod_asip_opt:nonce_ttl(?OTHER)),
    ?assertEqual(<<"pbx">>, mod_asip_opt:peer(?HOST)).

%% The errors start and reload log for a host (caught by a logger handler
%% of this suite's); warnings/1 the warnings.
problems(Host) ->
    [T || {error, T} <- logged(Host)].

warnings(Host) ->
    [T || {warning, T} <- logged(Host)].

logged(Host) ->
    ok = logger:add_handler(mod_asip_tests, ?MODULE, #{config => self()}),
    try
	Opts = gen_mod:get_module_opts(Host, mod_asip),
	ok = mod_asip:reload(Host, Opts, Opts),
	timer:sleep(50)
    after
	logger:remove_handler(mod_asip_tests)
    end,
    collect().

collect() ->
    receive {asip_log, Level, Text} -> [{Level, Text} | collect()]
    after 0 -> []
    end.

log(#{level := Level, msg := Msg}, #{config := Pid}) when Level == error; Level == warning ->
    Pid ! {asip_log, Level, unicode:characters_to_binary(text(Msg))};
log(_, _) ->
    ok.

text({string, S}) -> S;
text({report, R}) -> io_lib:format("~p", [R]);
text({F, A}) -> io_lib:format(F, A).

setup_checks() ->
    ?assertEqual([], problems(?HOST)),
    %% the suite's listeners, TCP and UDP on the loopback: not TLS, each
    %% said; bound to one address, nothing said of that
    W = warnings(?HOST),
    ?assertMatch([_, _], [T || T <- W, binary:match(T, <<"is not TLS">>) /= nomatch]),
    ?assertMatch([_], [T || T <- W, binary:match(T, <<"refused unless allow_udp">>) /= nomatch]),
    ?assertEqual([], [T || T <- W, binary:match(T, <<"every address">>) /= nomatch]),
    %% a TLS listener on every address: firewall it
    Listen0 = ejabberd_option:listen(),
    ok = ejabberd_config:set_option(listen, [{{5061, {0,0,0,0,0,0,0,0}, tcp}, ejabberd_sip, #{tls => true}}]),
    try
	[Open] = warnings(?HOST),
	?assertNotEqual(nomatch, binary:match(Open, <<"listens on every address">>))
    after ok = ejabberd_config:set_option(listen, Listen0)
    end,
    %% no ejabberd_sip listener
    Listen = ejabberd_option:listen(),
    ok = ejabberd_config:set_option(listen, []),
    try ?assertMatch([_], problems(?HOST))
    after ok = ejabberd_config:set_option(listen, Listen)
    end,
    %% the release's mod_sip loaded too
    Fake = {ejabberd_module, {mod_sip, ?OTHER}, #{}, [], 50},
    ets:insert(ejabberd_modules, Fake),
    try
	[E] = problems(?HOST),
	?assertNotEqual(nomatch, binary:match(E, <<"mod_sip is loaded (other.example)">>))
    after
	ets:delete_object(ejabberd_modules, Fake)
    end.

%%%===================================================================
%%% the registrar
%%%===================================================================
challenge_of(#sip{status = 401, hdrs = Hdrs}) ->
    {<<"Digest">>, Params} = esip:get_hdr('www-authenticate', Hdrs),
    maps:from_list([{K, esip:unquote(V)} || {K, V} <- Params]).

register_auth() ->
    S = connect(),
    %% the challenge: the host's realm, a nonce that proves itself
    send(S, req(S, <<"REGISTER">>, <<"sip:example.com">>, addr(<<"pbx">>, ?HOST, [{<<"tag">>, <<"a">>}]),
		addr(<<"pbx">>, ?HOST), <<"c0">>, 1, [], <<>>)),
    #{<<"realm">> := ?HOST, <<"nonce">> := Nonce, <<"qop">> := <<"auth">>} = C = challenge_of(recv(S)),
    ?assertNot(maps:is_key(<<"stale">>, C)),
    ?assertMatch([_, _, _], binary:split(Nonce, <<".">>, [global])),
    %% each challenge its own nonce, in the same second too
    ?assertNotEqual(mod_asip_registrar:make_nonce(?HOST, 1), mod_asip_registrar:make_nonce(?HOST, 1)),
    ?assertEqual(true, mod_asip_registrar:check_nonce(Nonce, ?HOST)),
    ?assertEqual(false, mod_asip_registrar:check_nonce(Nonce, ?OTHER)),
    ?assertEqual(false, mod_asip_registrar:check_nonce(<<"garbage">>, ?HOST)),
    ?assertEqual(false, mod_asip_registrar:check_nonce(
			  mod_asip_registrar:make_nonce(?HOST, erlang:system_time(second) + 100), ?HOST)),
    ?assertEqual(stale, mod_asip_registrar:check_nonce(
			  mod_asip_registrar:make_nonce(?HOST, erlang:system_time(second) - 400), ?HOST)),
    %% the peer with its password; not with another
    ?assertMatch({#sip{status = 200}, _}, register(S, <<"pbx">>, <<"pbx-secret">>)),
    ?assertMatch({#sip{status = 401}, _}, register(S, <<"pbx">>, <<"wrong">>)),
    %% a nonce not minted here, one of another realm
    ?assertMatch({#sip{status = 401}, _}, register(S, <<"pbx">>, <<"pbx-secret">>, #{nonce => <<"1.abc">>})),
    OtherNonce = mod_asip_registrar:make_nonce(?OTHER, erlang:system_time(second)),
    {R1, _} = register(S, <<"pbx">>, <<"pbx-secret">>, #{nonce => OtherNonce}),
    ?assertNot(maps:is_key(<<"stale">>, challenge_of(R1))),
    %% no account but the peer, of no host but ours: 403 at once
    ?assertMatch({#sip{status = 403}, none}, register(S, <<"ann">>, <<"x">>)),
    ?assertMatch({#sip{status = 403}, none}, register(S, <<"pbx">>, <<"x">>, #{host => <<"elsewhere.example">>})),
    ?assertMatch({#sip{status = 403}, none},
		 register(S, <<"pbx">>, <<"x">>, #{ruri => <<"sip:other.example">>})),
    %% the other host's peer, its own password
    ?assertMatch({#sip{status = 200}, _}, register(S, <<"freeswitch">>, <<"fs-secret">>, #{host => ?OTHER})),
    ?assertMatch({#sip{status = 401}, _}, register(S, <<"freeswitch">>, <<"pbx-secret">>, #{host => ?OTHER})),
    %% a digest is taken once: the same REGISTER again (another
    %% connection, as a replay) is challenged; the nonce again with a
    %% higher nonce count (a client's next REGISTER) is taken
    Fresh = mod_asip_registrar:make_nonce(?HOST, erlang:system_time(second)),
    Signed = fun(Sock, NC, CSeq) ->
		     req(Sock, <<"REGISTER">>, <<"sip:example.com">>, addr(<<"pbx">>, ?HOST, [{<<"tag">>, <<"rp">>}]),
			 addr(<<"pbx">>, ?HOST), <<"replay">>, CSeq,
			 [{'authorization', digest_nc(Fresh, NC)}], <<>>)
	     end,
    send(S, Signed(S, <<"00000001">>, 1)),
    ?assertMatch(#sip{status = 200}, recv(S)),
    Eve = connect(),
    send(Eve, Signed(Eve, <<"00000001">>, 2)),
    ?assertMatch(#sip{status = 401}, recv(Eve)),
    gen_tcp:close(Eve),
    send(S, Signed(S, <<"00000002">>, 3)),
    ?assertMatch(#sip{status = 200}, recv(S)),
    send(S, Signed(S, <<"00000002">>, 4)),
    ?assertMatch(#sip{status = 401}, recv(S)),
    %% a digest without a count (no qop): once only
    Plain = mod_asip_registrar:make_nonce(?HOST, erlang:system_time(second)),
    PlainReq = fun(CSeq) ->
		       req(S, <<"REGISTER">>, <<"sip:example.com">>, addr(<<"pbx">>, ?HOST, [{<<"tag">>, <<"rq">>}]),
			   addr(<<"pbx">>, ?HOST), <<"plain">>, CSeq, [{'authorization', digest_nc(Plain, none)}], <<>>)
	       end,
    send(S, PlainReq(1)),
    ?assertMatch(#sip{status = 200}, recv(S)),
    send(S, PlainReq(2)),
    ?assertMatch(#sip{status = 401}, recv(S)),
    %% a nonce over nonce_ttl (a second there): challenged again, stale
    Old = mod_asip_registrar:make_nonce(?OTHER, erlang:system_time(second) - 5),
    {R2, _} = register(S, <<"freeswitch">>, <<"fs-secret">>, #{host => ?OTHER, nonce => Old}),
    ?assertMatch(#{<<"stale">> := <<"true">>}, challenge_of(R2)),
    gen_tcp:close(S).

%% The peer's digest for Nonce with the nonce count NC (8 hex digits).
digest_nc(Nonce, none) ->
    %% RFC 2069's, no qop, no count
    H = fun(D) -> binary:encode_hex(erlang:md5(D), lowercase) end,
    Response = H([H(<<"pbx:example.com:pbx-secret">>), $:, Nonce, $:, H(<<"REGISTER:sip:example.com">>)]),
    {<<"Digest">>, [{<<"username">>, esip:quote(<<"pbx">>)}, {<<"realm">>, esip:quote(?HOST)},
		    {<<"nonce">>, esip:quote(Nonce)}, {<<"uri">>, esip:quote(<<"sip:example.com">>)},
		    {<<"response">>, esip:quote(Response)}]};
digest_nc(Nonce, NC) ->
    H = fun(D) -> binary:encode_hex(erlang:md5(D), lowercase) end,
    HA1 = H([<<"pbx:example.com:pbx-secret">>]),
    HA2 = H([<<"REGISTER:sip:example.com">>]),
    Response = H([HA1, $:, Nonce, $:, NC, $:, <<"c0">>, $:, <<"auth">>, $:, HA2]),
    {<<"Digest">>, [{<<"username">>, esip:quote(<<"pbx">>)}, {<<"realm">>, esip:quote(?HOST)},
		    {<<"nonce">>, esip:quote(Nonce)}, {<<"uri">>, esip:quote(<<"sip:example.com">>)},
		    {<<"response">>, esip:quote(Response)}, {<<"qop">>, <<"auth">>},
		    {<<"nc">>, NC}, {<<"cnonce">>, esip:quote(<<"c0">>)}]}.

session(US) ->
    mnesia:dirty_read(asip_session, US).

register_bindings() ->
    US = {<<"pbx">>, ?HOST},
    %% the bindings of the tests before (no flow: kept to their expiry)
    {atomic, ok} = mnesia:clear_table(asip_session),
    S = connect(),
    CallID = <<"reg-1">>,
    %% registered: the binding, with its expiry
    {#sip{status = 200, hdrs = H1}, _} = register(S, <<"pbx">>, <<"pbx-secret">>,
						  #{call_id => CallID, hdrs => [{'expires', 600}]}),
    [{_, _, P1}] = esip:get_hdr('contact', H1),
    ?assertEqual(<<"600">>, esip:get_param(<<"expires">>, P1)),
    ?assertMatch([{#sip_socket{}, #uri{}}], mod_asip_registrar:find_sockets(US)),
    %% asked for the bindings (no Contact)
    {#sip{status = 200, hdrs = H2}, _} = register(S, <<"pbx">>, <<"pbx-secret">>, #{contact => [], cseq => 10}),
    ?assertMatch([_], esip:get_hdr('contact', H2)),
    %% too short, an older CSeq of the same Call-ID
    {#sip{status = 423, hdrs = H3}, _} = register(S, <<"pbx">>, <<"pbx-secret">>, #{hdrs => [{'expires', 30}]}),
    ?assertEqual(60, esip:get_hdr('min-expires', H3)),
    ?assertMatch({#sip{status = 500}, _}, register(S, <<"pbx">>, <<"pbx-secret">>, #{call_id => CallID, cseq => 0})),
    %% the same CSeq of the Call-ID again: refused too (RFC 3261 10.3 step 7)
    {#sip{status = 200}, _} = register(S, <<"pbx">>, <<"pbx-secret">>, #{call_id => CallID, cseq => 10}),
    ?assertMatch({#sip{status = 500, reason = <<"CSeq is Out of Order">>}, _},
		 register(S, <<"pbx">>, <<"pbx-secret">>, #{call_id => CallID, cseq => 10})),
    %% a Contact with its own expires
    Contact = [{<<>>, #uri{user = <<"pbx">>, host = <<"127.0.0.1">>, port = mod_asip_test_lib:local_port(S),
			   params = [{<<"transport">>, <<"tcp">>}]}, [{<<"expires">>, <<"120">>}]}],
    {#sip{status = 200}, _} = register(S, <<"pbx">>, <<"pbx-secret">>, #{call_id => CallID, cseq => 20,
									contact => Contact}),
    %% unregistered: Contact *, Expires 0; again: 404
    {#sip{status = 200}, _} = register(S, <<"pbx">>, <<"pbx-secret">>, #{contact => <<"*">>, call_id => CallID,
									cseq => 30, hdrs => [{'expires', 0}]}),
    ?assertEqual([], session(US)),
    ?assertMatch({#sip{status = 404}, _}, register(S, <<"pbx">>, <<"pbx-secret">>,
						   #{contact => <<"*">>, cseq => 40, hdrs => [{'expires', 0}]})),
    ?assertMatch({#sip{status = 404}, _}, register(S, <<"pbx">>, <<"pbx-secret">>, #{contact => [], cseq => 50})),
    %% Contact * without Expires 0: 400; an Expires 0 for nothing: 404
    ?assertMatch({#sip{status = 400}, _}, register(S, <<"pbx">>, <<"pbx-secret">>, #{contact => <<"*">>, cseq => 60})),
    ?assertMatch({#sip{status = 404}, _}, register(S, <<"pbx">>, <<"pbx-secret">>, #{hdrs => [{'expires', 0}]})),
    %% two reg-ids: 400; an RFC 5626 flow: Require outbound, Flow-Timer
    Port = mod_asip_test_lib:local_port(S),
    Flow = fun(Id) -> {<<>>, #uri{user = <<"pbx">>, host = <<"127.0.0.1">>, port = Port,
				  params = [{<<"transport">>, <<"tcp">>}]},
		       [{<<"+sip.instance">>, <<"\"<urn:uuid:1>\"">>}, {<<"reg-id">>, Id}]} end,
    ?assertMatch({#sip{status = 400}, _},
		 register(S, <<"pbx">>, <<"pbx-secret">>, #{contact => [Flow(<<"1">>), Flow(<<"2">>)],
							     hdrs => [{'supported', [<<"outbound">>]}]})),
    {#sip{status = 200, hdrs = H4}, _} =
	register(S, <<"pbx">>, <<"pbx-secret">>, #{contact => [Flow(<<"1">>)], call_id => <<"flow">>,
						   hdrs => [{'supported', [<<"outbound">>]}]}),
    ?assertEqual([<<"outbound">>], esip:get_hdrs('require', H4)),
    ?assertEqual(120, esip:get_hdr('flow-timer', H4)),
    %% the same flow again: replaced
    {#sip{status = 200}, _} =
	register(S, <<"pbx">>, <<"pbx-secret">>, #{contact => [Flow(<<"1">>)], call_id => <<"flow">>, cseq => 5,
						   hdrs => [{'supported', [<<"outbound">>]}]}),
    ?assertMatch([_], session(US)),
    %% the keepalive: a CRLF CRLF ping, a CRLF pong
    ok = gen_tcp:send(S, <<"\r\n\r\n">>),
    ?assertEqual({ok, <<"\r\n">>}, gen_tcp:recv(S, 0, 2000)),
    %% a ping on a connection with no flow: dropped
    S2 = connect(),
    ok = gen_tcp:send(S2, <<"\r\n\r\n">>),
    ?assertMatch({error, _}, gen_tcp:recv(S2, 0, 1000)),
    %% the flow's connection gone: so is the binding
    gen_tcp:close(S),
    wait(fun() -> session(US) == [] end),
    %% a binding expires; a flow's timer closes its connection
    S3 = connect(),
    {#sip{status = 200}, _} = register(S3, <<"pbx">>, <<"pbx-secret">>),
    [Sess] = session(US),
    mod_asip_registrar ! {timeout, element(9, Sess), US},
    wait(fun() -> session(US) == [] end),
    {#sip{status = 200}, _} =
	register(S3, <<"pbx">>, <<"pbx-secret">>, #{contact => [Flow(<<"1">>)], call_id => <<"flow3">>,
						    hdrs => [{'supported', [<<"outbound">>]}]}),
    [Flow3] = session(US),
    mod_asip_registrar ! {timeout, element(8, Flow3), US},
    mod_asip_registrar ! {timeout, make_ref(), US},
    wait(fun() -> session(US) == [] end),
    ?assertMatch({error, closed}, gen_tcp:recv(S3, 0, 2000)),
    %% one binding per account at other.example (max_user_sessions 1)
    S4 = connect(),
    Two = [{<<>>, #uri{user = <<"freeswitch">>, host = <<"127.0.0.1">>, port = P,
		       params = [{<<"transport">>, <<"tcp">>}]}, []} || P <- [1001, 1002]],
    ?assertMatch({#sip{status = 503}, _},
		 register(S4, <<"freeswitch">>, <<"fs-secret">>, #{host => ?OTHER, contact => Two})),
    gen_tcp:close(S4).

wait(F) -> wait(F, 100).
wait(F, 0) -> ?assert(F());
wait(F, N) ->
    case F() of
	true -> ok;
	false -> timer:sleep(50), wait(F, N - 1)
    end.

sip_misc() ->
    S = connect(),
    Status = fun(R) -> send(S, R), (recv(S))#sip.status end,
    From = addr(<<"pbx">>, ?HOST, [{<<"tag">>, <<"x">>}]),
    %% OPTIONS from anyone
    ?assertEqual(200, Status(req(S, <<"OPTIONS">>, <<"sip:example.com">>, From, addr(<<"x">>, ?HOST), <<"o">>, 1, [], <<>>))),
    %% a REGISTER with an extension we have not: 420; Max-Forwards 0: 483
    ?assertEqual(420, Status(req(S, <<"REGISTER">>, <<"sip:example.com">>, From, addr(<<"pbx">>, ?HOST),
				 <<"r">>, 1, [{'require', [<<"gruu">>]}], <<>>))),
    R = req(S, <<"REGISTER">>, <<"sip:example.com">>, From, addr(<<"pbx">>, ?HOST), <<"r2">>, 1, [], <<>>),
    ?assertEqual(483, Status(R#sip{hdrs = lists:keystore('max-forwards', 1, R#sip.hdrs, {'max-forwards', 0})})),
    %% requests from a connection the peer did not register: 403
    ?assertEqual(403, Status(req(S, <<"MESSAGE">>, <<"sip:ann@example.com">>, From, addr(<<"ann">>, ?HOST),
				 <<"m">>, 1, [], <<>>))),
    ?assertEqual(403, Status(req(S, <<"BYE">>, <<"sip:ann@127.0.0.1">>, From,
				 addr(<<"ann">>, ?HOST, [{<<"tag">>, <<"t">>}]), <<"b">>, 1, [], <<>>))),
    %% registered: a REGISTER-like request with a user part, a CANCEL of
    %% nothing (481 from esip), a BYE of no dialog (481)
    {#sip{status = 200}, _} = register(S, <<"pbx">>, <<"pbx-secret">>),
    ?assertEqual(501, Status(req(S, <<"REGISTER">>, <<"sip:pbx@example.com">>, From, addr(<<"pbx">>, ?HOST),
				 <<"r3">>, 1, [], <<>>))),
    ?assertEqual(481, Status((req(S, <<"CANCEL">>, <<"sip:ann@example.com">>, From, addr(<<"ann">>, ?HOST),
				  <<"c">>, 1, [], <<>>))#sip{method = <<"CANCEL">>})),
    ?assertEqual(481, Status(req(S, <<"BYE">>, <<"sip:ann@127.0.0.1">>, From,
				 addr(<<"ann">>, ?HOST, [{<<"tag">>, <<"t">>}]), <<"b2">>, 1, [], <<>>))),
    %% other.example's peer calls a user its access rule refuses: 403
    {#sip{status = 200}, _} = register(S, <<"freeswitch">>, <<"fs-secret">>, #{host => ?OTHER}),
    FsFrom = addr(<<"freeswitch">>, ?OTHER, [{<<"tag">>, <<"fs">>}]),
    ?assertEqual(403, Status(req(S, <<"INVITE">>, <<"sip:bob@other.example">>, FsFrom, addr(<<"bob">>, ?OTHER),
				 <<"fsi">>, 1, [{'content-type', {<<"application/sdp">>, []}}],
				 mod_asip_test_lib:fixture("freeswitch-1.11-offer.sdp")))),
    %% an ACK of nothing: nothing
    send(S, req(S, <<"ACK">>, <<"sip:ann@127.0.0.1">>, From, addr(<<"ann">>, ?HOST, [{<<"tag">>, <<"t">>}]),
		<<"a">>, 1, [], <<>>)),
    ?assertEqual(timeout, recv(S, 300)),
    %% a response no transaction takes: nothing
    send(S, esip:make_response(req(S, <<"INVITE">>, <<"sip:x@example.com">>, From, addr(<<"x">>, ?HOST),
				   <<"stray">>, 1, [], <<>>), #sip{type = response, status = 200}, <<"t">>)),
    ?assertEqual(timeout, recv(S, 300)),
    %% the callbacks esip makes of us that do nothing
    Sock = #sip_socket{type = tcp, addr = {{127,0,0,1}, 1}, peer = {{127,0,0,1}, 2}},
    ok = mod_asip:data_in(<<"x">>, Sock),
    ok = mod_asip:data_out(<<"x">>, Sock),
    ok = mod_asip:message_out(x, Sock),
    ok = mod_asip:message_in(x, Sock),
    ok = mod_asip:locate(x),
    ok = mod_asip:request(#sip{type = request, method = <<"CANCEL">>}, Sock),
    gen_tcp:close(S).

%%%===================================================================
%%% XMPP
%%%===================================================================
disco_info(Node) ->
    #xmlel{name = <<"query">>, attrs = [{<<"xmlns">>, ?NS_DISCO_INFO} | [{<<"node">>, Node} || Node /= <<>>]]}.

disco_items(Node) ->
    #xmlel{name = <<"query">>, attrs = [{<<"xmlns">>, ?NS_DISCO_ITEMS} | [{<<"node">>, Node} || Node /= <<>>]]}.

result(#iq{type = result, sub_els = [El]}) -> xmpp:decode(El);
result(Other) -> Other.

disco() ->
    %% the service
    #disco_info{identities = [#identity{category = <<"gateway">>, type = <<"sip">>, name = <<"Phone">>}],
		features = SF} = result(iq_get(?PHONE, ?SIP, disco_info(<<>>))),
    ?assert(lists:member(<<"jabber:iq:gateway">>, SF)),
    #disco_info{identities = [#identity{name = <<"Other phone">>}]} =
	result(iq_get(<<"cam@other.example/m">>, <<"phone.other.example">>, disco_info(<<>>))),
    %% only to whom may use it, and the host itself (mod_caps asks): a
    %% remote user, another host's, one the rule refuses learn nothing
    ?assertMatch(#disco_info{}, result(iq_get(?HOST, ?SIP, disco_info(<<>>)))),
    [?assertEqual('service-unavailable', err_cond(iq_get(From, To, El)))
     || {From, To} <- [{<<"eve@remote.test/m">>, ?SIP}, {<<"cam@other.example/m">>, ?SIP},
		       {?PHONE, <<"phone.other.example">>}, {<<"dan@other.example/m">>, <<"phone.other.example">>},
		       {<<"remote.test">>, ?SIP}],
	El <- [disco_info(<<>>), disco_items(<<>>), gateway_el(none)]],
    ?assertEqual('item-not-found', err_cond(iq_get(?PHONE, ?SIP, disco_info(<<"x">>)))),
    %% a number: a phone with the Jingle features, by its caps node too
    Ver = mod_asip:caps_ver(),
    Node = <<"https://dev.another.im/another-im/anotherim-server/mod_asip#", Ver/binary>>,
    #disco_info{identities = [#identity{category = <<"client">>, type = <<"phone">>}], features = NF} =
	result(iq_get(?PHONE, <<?NUMBER/binary, "@", ?SIP/binary>>, disco_info(<<>>))),
    ?assertMatch(#disco_info{node = Node}, result(iq_get(?PHONE, <<?NUMBER/binary, "@", ?SIP/binary>>, disco_info(Node)))),
    [?assert(lists:member(F, NF)) || F <- [<<"urn:xmpp:jingle:1">>, <<"urn:xmpp:jingle:apps:rtp:audio">>,
					  <<"urn:xmpp:jingle-message:0">>, <<"urn:xmpp:jingle:apps:dtls:0">>]],
    %% the ver is XEP-0115's hash of exactly that
    S = [<<"client/phone//<">> | [[F, $<] || F <- lists:usort(NF)]],
    ?assertEqual(base64:encode(crypto:hash(sha, S)), Ver),
    ?assertEqual('item-not-found', err_cond(iq_get(?PHONE, <<?NUMBER/binary, "@", ?SIP/binary>>, disco_info(<<"other#x">>)))),
    ?assertEqual('item-not-found', err_cond(iq_get(?PHONE, <<"ann@", ?SIP/binary>>, disco_info(<<>>)))),
    %% items: none, anywhere
    ?assertMatch(#disco_items{items = []}, result(iq_get(?PHONE, ?SIP, disco_items(<<>>)))),
    ?assertMatch(#disco_items{items = []}, result(iq_get(?PHONE, <<?NUMBER/binary, "@", ?SIP/binary>>, disco_items(<<>>)))),
    ?assertEqual('item-not-found', err_cond(iq_get(?PHONE, <<?NUMBER/binary, "@", ?SIP/binary>>, disco_items(<<"n">>)))),
    ?assertEqual('item-not-found', err_cond(iq_get(?PHONE, <<"ann@", ?SIP/binary>>, disco_items(<<>>)))).

gateway_el(Prompt) ->
    #xmlel{name = <<"query">>, attrs = [{<<"xmlns">>, <<"jabber:iq:gateway">>}],
	   children = [#xmlel{name = <<"prompt">>, children = [{xmlcdata, Prompt}]} || Prompt /= none]}.

gateway() ->
    #iq{type = result, sub_els = [Q]} = iq_get(?PHONE, ?SIP, gateway_el(none)),
    ?assertEqual(<<"Phone number">>, fxml:get_path_s(Q, [{elem, <<"prompt">>}, cdata])),
    ?assertNotEqual(<<>>, fxml:get_path_s(Q, [{elem, <<"desc">>}, cdata])),
    #iq{type = result, sub_els = [R]} = iq(?PHONE, ?SIP, gateway_el(<<" +372 (555) 12-34 ">>)),
    ?assertEqual(<<"+3725551234@sip.example.com">>, fxml:get_path_s(R, [{elem, <<"jid">>}, cdata])),
    ?assertEqual(<<"+3725551234@sip.example.com">>, fxml:get_path_s(R, [{elem, <<"prompt">>}, cdata])),
    ?assertEqual('not-acceptable', err_cond(iq(?PHONE, ?SIP, gateway_el(<<"call me">>)))),
    ?assertEqual('not-acceptable', err_cond(iq(?PHONE, ?SIP, gateway_el(none)))),
    %% only the host's own users, and of them those its access rule lets
    %% through: cam may use other.example's gateway; dan, of other.example
    %% too, is refused by its rule; ann, whom the rule names, and bob are of
    %% example.com and refused whatever the rule
    ?assertMatch(#iq{type = result}, iq(<<"cam@other.example/m">>, <<"phone.other.example">>, gateway_el(<<"123">>))),
    ?assertEqual('forbidden', err_cond(iq(<<"dan@other.example/m">>, <<"phone.other.example">>, gateway_el(<<"123">>)))),
    ?assertEqual('forbidden', err_cond(iq(?PHONE, <<"phone.other.example">>, gateway_el(<<"123">>)))),
    ?assertEqual('forbidden', err_cond(iq(?BOB, <<"phone.other.example">>, gateway_el(<<"123">>)))),
    %% example.com's rule is the default local, which matches other.example's
    %% users too: cam is refused there all the same, and so is a remote
    %% server's user
    ?assertEqual('forbidden', err_cond(iq(<<"cam@other.example/m">>, ?SIP, gateway_el(<<"123">>)))),
    ?assertEqual('forbidden', err_cond(iq(<<"eve@remote.test/m">>, ?SIP, gateway_el(<<"123">>)))).

stanzas() ->
    Bob = device(?BOB),
    Phone = device(?PHONE),
    %% iqs: no handler; no child, two; a result or an error to us: nothing
    ?assertEqual('service-unavailable', err_cond(iq_get(?PHONE, ?SIP, #xmlel{name = <<"vCard">>,
									     attrs = [{<<"xmlns">>, <<"vcard-temp">>}]}))),
    ?assertEqual('service-unavailable', err_cond(iq(?PHONE, ?SIP, #xmlel{name = <<"x">>,
									  attrs = [{<<"xmlns">>, <<"y">>}]}))),
    ejabberd_router:route_iq(#iq{type = get, from = jid:decode(?PHONE), to = jid:decode(?SIP), sub_els = []},
			     iq, self(), 5000),
    receive {iq_reply, R0, iq} -> ?assertEqual('bad-request', err_cond(R0)) after 5000 -> error(no_reply) end,
    ejabberd_router:route(#iq{type = result, id = <<"x">>, from = jid:decode(?PHONE), to = jid:decode(?SIP)}),
    ejabberd_router:route(#iq{type = error, id = <<"y">>, from = jid:decode(?PHONE), to = jid:decode(?SIP)}),
    %% a decoded child (as a hook may leave it) is taken too
    ejabberd_router:route_iq(#iq{type = get, from = jid:decode(?PHONE), to = jid:decode(?SIP),
				 sub_els = [#disco_info{}]}, iq, self(), 5000),
    receive {iq_reply, R1, iq} -> ?assertMatch(#iq{type = result}, R1) after 5000 -> error(no_reply) end,
    %% Jingle from someone the rule refuses
    ?assertEqual('forbidden', err_cond(iq(?BOB, <<"1234@phone.other.example/sip">>,
					  mod_asip_test_lib:jingle_el(<<"session-info">>, <<"s">>, [])))),
    %% messages: not JMI, from a user: feature-not-implemented
    send_msg(?PHONE, <<?NUMBER/binary, "@", ?SIP/binary>>, #xmlel{name = <<"body">>, children = [{xmlcdata, <<"hi">>}]}),
    #message{type = error} = E1 = next(Phone),
    ?assertMatch(#stanza_error{reason = 'feature-not-implemented'}, xmpp:get_error(E1)),
    %% from someone the rule refuses: forbidden, JMI or not
    send_msg(?BOB, <<"1234@phone.other.example">>, jmi_el(<<"propose">>, <<"s">>)),
    #message{type = error} = E2 = next(Bob),
    ?assertMatch(#stanza_error{reason = 'forbidden'}, xmpp:get_error(E2)),
    %% headline, groupchat, error, from a server: nothing
    [ejabberd_router:route(#message{type = T, from = jid:decode(F), to = jid:decode(<<?NUMBER/binary, "@", ?SIP/binary>>),
				    sub_els = [#xmlel{name = <<"body">>}]})
     || {T, F} <- [{headline, ?PHONE}, {groupchat, ?PHONE}, {error, ?PHONE}, {chat, ?HOST}]],
    quiet(Phone, 300),
    %% JMI to the service itself: nothing
    send_msg(?PHONE, ?SIP, jmi_el(<<"proceed">>, <<"s">>)),
    quiet(Phone, 200),
    %% a stanza the route cannot take: logged, nothing else
    mod_asip:route(not_a_stanza),
    stop_device(Bob), stop_device(Phone).

pres(Type, From, To) ->
    ejabberd_router:route(#presence{type = Type, from = jid:decode(From), to = jid:decode(To)}).

%% The presences routed to Dev within a moment: [{Type, From, Caps}].
presences(Dev) ->
    case next(Dev, 300) of
	timeout -> [];
	#presence{type = T, from = F} = P ->
	    Caps = case xmpp:get_subtag(P, #caps{}) of
		       #caps{version = V} -> V;
		       false -> none
		   end,
	    [{T, jid:encode(F), Caps} | presences(Dev)];
	_ ->
	    presences(Dev)
    end.

presence() ->
    persistent_term:put({?MODULE, test}, self()),
    ejabberd_hooks:add(filter_packet, ?MODULE, filter, 10),
    try presence1() after ejabberd_hooks:delete(filter_packet, ?MODULE, filter, 10) end.

presence1() ->
    Phone = device(?PHONE),
    Number = <<?NUMBER/binary, "@", ?SIP/binary>>,
    Full = <<Number/binary, "/sip">>,
    Ver = mod_asip:caps_ver(),
    %% the service (to the bare JID: the session gets it as a device would
    %% through its server)
    pres(subscribe, ?PHONE, ?SIP),
    ?assertEqual([{subscribed, ?SIP, none}, {subscribe, ?SIP, none}, {available, ?SIP, none}],
		 presences_of_bare(Phone)),
    ?assertEqual([{available, ?SIP, none}], presences(Phone)),
    pres(unsubscribe, ?PHONE, ?SIP),
    ?assertEqual([{unsubscribed, ?SIP, none}], presences_of_bare(Phone)),
    pres(probe, ?PHONE, ?SIP),
    ?assertEqual([{available, ?SIP, none}], presences_of_bare(Phone)),
    _ = presences(Phone),
    pres(available, ?PHONE, ?SIP),
    ?assertEqual([{available, ?SIP, none}], presences(Phone)),
    pres(unavailable, ?PHONE, ?SIP),
    ?assertEqual([], presences(Phone)),
    %% a number
    pres(subscribe, ?PHONE, Number),
    ?assertEqual([{subscribed, Number, none}, {subscribe, Number, none}, {available, Full, Ver}],
		 presences_of_bare(Phone)),
    ?assertEqual([{available, Full, Ver}], presences(Phone)),
    pres(subscribed, ?PHONE, Number),
    ?assertEqual([{available, Full, Ver}], presences_of_bare(Phone)),
    _ = presences(Phone),
    pres(probe, ?PHONE, Number),
    ?assertEqual([{available, Full, Ver}], presences(Phone)),
    pres(available, ?PHONE, Number),
    ?assertEqual([{available, Full, Ver}], presences(Phone)),
    pres(unsubscribe, ?PHONE, Number),
    ?assertEqual([{unsubscribed, Number, none}, {unavailable, Full, none}], presences_of_bare(Phone)),
    ?assertEqual([{unavailable, Full, none}], presences(Phone)),
    [pres(T, ?PHONE, Number) || T <- [unsubscribed, unavailable, error]],
    ?assertEqual([], presences(Phone)),
    %% not a number
    pres(subscribe, ?PHONE, <<"ann@", ?SIP/binary>>),
    ?assertEqual([{unsubscribed, <<"ann@", ?SIP/binary>>, none}], presences_of_bare(Phone)),
    ?assertEqual([], routed()),
    pres(probe, ?PHONE, <<"ann@", ?SIP/binary>>),
    ?assertEqual([], presences(Phone)),
    %% from someone the rule refuses: nothing
    Bob = device(?BOB),
    pres(subscribe, ?BOB, <<"1234@phone.other.example">>),
    ?assertEqual([], presences(Bob)),
    stop_device(Bob), stop_device(Phone).

%% Presence to a bare JID reaches a session only through the roster's
%% rules (no mod_roster here): the stanzas as the router took them, through
%% a filter_packet hook of the suite's.
presences_of_bare(_Dev) ->
    timer:sleep(200),
    routed().

routed() ->
    receive
	{routed, #presence{type = T, from = F} = P} ->
	    Caps = case xmpp:get_subtag(P, #caps{}) of
		       #caps{version = V} -> V;
		       false -> none
		   end,
	    [{T, jid:encode(F), Caps} | routed()]
    after 0 ->
	    []
    end.

filter(#presence{from = #jid{lserver = <<"sip.example.com">>}, to = #jid{lresource = <<>>}} = P) ->
    persistent_term:get({?MODULE, test}) ! {routed, P},
    P;
filter(P) ->
    P.

seen() ->
    Host = ?HOST,
    {Seen, Order} = mod_asip:seen_tabs(Host),
    Ann = jid:decode(<<"ann@example.com">>),
    clear_seen(Host),
    %% remembered once each, the oldest dropped past 4096
    U = fun(I) -> jid:decode(<<"u", (integer_to_binary(I))/binary, "@example.com">>) end,
    [mod_asip:remember(Host, U(I), <<"123">>) || I <- lists:seq(1, 4096)],
    mod_asip:remember(Host, Ann, ?NUMBER),
    mod_asip:remember(Host, Ann, ?NUMBER),
    Proc = gen_mod:get_module_proc(Host, mod_asip),
    _ = sys:get_state(Proc),
    ?assertEqual(4096, ets:info(Seen, size)),
    ?assertEqual(4096, ets:info(Order, size)),
    ?assertEqual([], ets:lookup(Seen, {{<<"u1">>, ?HOST, <<>>}, <<"123">>})),
    %% routers at the cap at once, each evicting: the module's process
    %% does it, one after the other; the two tables agree
    Self = self(),
    Racers = [spawn(fun() -> [mod_asip:remember(Host, U(I), N) || N <- [<<"456">>, <<"789">>]], Self ! {raced, self()} end)
	      || I <- [5001, 5002]],
    [receive {raced, R} -> ok end || R <- Racers],
    _ = sys:get_state(Proc),
    ?assertEqual(4096, ets:info(Seen, size)),
    ?assertEqual(4096, ets:info(Order, size)),
    ?assertEqual(lists:sort([{K, Q} || {Q, K} <- ets:tab2list(Order)]), lists:sort(ets:tab2list(Seen))),
    [?assertMatch([_], ets:lookup(Seen, {{<<"u", I/binary>>, ?HOST, <<>>}, N}))
     || I <- [<<"5001">>, <<"5002">>], N <- [<<"456">>, <<"789">>]],
    %% the tables are the module's process's to write
    ?assertError(badarg, ets:insert(Seen, {x, 1})),
    clear_seen(Host),
    %% a reload with another domain: the numbers move
    Phone = device(?PHONE),
    pres(subscribe, ?PHONE, <<?NUMBER/binary, "@", ?SIP/binary>>),
    _ = presences(Phone),
    Opts = gen_mod:get_module_opts(Host, mod_asip),
    New = Opts#{host => <<"phone.example.com">>},
    ok = mod_asip:reload(Host, New, Opts),
    ?assertEqual([{unavailable, <<?NUMBER/binary, "@", ?SIP/binary, "/sip">>, none},
		  {available, <<?NUMBER/binary, "@phone.example.com/sip">>, mod_asip:caps_ver()}],
		 presences(Phone)),
    #iq{type = result} = iq_get(?PHONE, <<"phone.example.com">>, disco_info(<<>>)),
    %% the same again: nothing moves
    ok = mod_asip:reload(Host, New, New),
    ?assertEqual([], presences(Phone)),
    ok = mod_asip:reload(Host, Opts, New),
    _ = presences(Phone),
    #iq{type = result} = iq_get(?PHONE, ?SIP, disco_info(<<>>)),
    stop_device(Phone).

%% The numbers remembered forgotten (by the process owning them).
clear_seen(Host) ->
    Proc = gen_mod:get_module_proc(Host, mod_asip),
    {Seen, _} = mod_asip:seen_tabs(Host),
    [gen_server:cast(Proc, {forget, K}) || {K, _} <- ets:tab2list(Seen)],
    _ = sys:get_state(Proc),
    ok.

helpers() ->
    [?assert(mod_asip:is_phone_number(N)) || N <- [<<"+3725551234">>, <<"112">>, <<"*21#">>, <<"##">>]],
    [?assertNot(mod_asip:is_phone_number(N))
     || N <- [<<"1">>, <<"ann">>, <<"+">>, <<"12 3">>, binary:copy(<<"1">>, 33), <<"1+2">>]],
    ?assertEqual(<<"+3725551234">>, mod_asip:normal_number(<<" +372 (555) 12.34 ">>)),
    ?assertEqual(<<>>, mod_asip:normal_number(<<"call me">>)),
    ?assertEqual(<<"*21%23">>, mod_asip:sip_escape(<<"*21#">>)),
    ?assertEqual(<<"a%20b%40c%C3%A9">>, mod_asip:sip_escape(<<"a b@c", 16#c3, 16#a9>>)),
    ?assertEqual(<<"+372_x.y!~*'()&=$,;?/-">>, mod_asip:sip_escape(<<"+372_x.y!~*'()&=$,;?/-">>)),
    ?assertEqual(<<"*21#">>, mod_asip:sip_unescape(<<"*21%23">>)),
    ?assertEqual(<<"ann@example.com">>, mod_asip:sip_unescape(<<"ann%40example.com">>)),
    ?assertEqual(<<>>, mod_asip:sip_unescape(<<"%ZZ">>)),
    ?assertEqual(<<>>, mod_asip:sip_unescape(<<"%4">>)),
    ?assertEqual(<<>>, mod_asip:sip_unescape(<<"%FF%FE">>)),
    ?assertEqual(<<"a\\nb\\r\\tc\\x1B[2J\\x85">>, mod_asip:log_text(<<"a\nb\r\tc", 27, "[2J", 16#c2, 16#85>>)),
    ?assertEqual(<<"plain">>, mod_asip:log_text(<<"plain">>)),
    ?assertEqual(<<"ab\tc">>, mod_asip:xml_safe(<<"a", 1, "b\tc", 16#ef, 16#bf, 16#be>>)),
    Invite = fun(Hdrs, FromUser) ->
		     #sip{type = request, method = <<"INVITE">>,
			  hdrs = [{'from', addr(FromUser, ?HOST, [{<<"tag">>, <<"t">>}])} | Hdrs]}
	     end,
    ?assertEqual(<<"+3725550000">>,
		 mod_asip:caller_of(Invite([{<<"P-Asserted-Identity">>, <<"\"x\" <sip:+3725550000@pbx>">>}], <<"pbx">>))),
    ?assertEqual(<<"*21#">>,
		 mod_asip:caller_of(Invite([{<<"P-Asserted-Identity">>, <<"<sip:anon@pbx>">>},
					    {<<"Remote-Party-ID">>, <<"<sip:*21%23@pbx>;party=calling">>}], <<"pbx">>))),
    ?assertEqual(<<"5550000">>, mod_asip:caller_of(Invite([], <<"5550000">>))),
    ?assertEqual(<<"unknown">>, mod_asip:caller_of(Invite([{<<"P-Asserted-Identity">>, <<"garbage">>}], <<"pbx">>))).

module_processes() ->
    %% unexpected messages: logged, nothing else
    Proc = gen_mod:get_module_proc(?HOST, mod_asip),
    gen_server:cast(Proc, unexpected),
    Proc ! unexpected,
    ?assertMatch({'EXIT', {timeout, _}}, catch gen_server:call(Proc, unexpected, 100)),
    gen_server:cast(mod_asip_registrar, unexpected),
    mod_asip_registrar ! unexpected,
    ?assertMatch({'EXIT', {timeout, _}}, catch gen_server:call(mod_asip_registrar, unexpected, 100)),
    ?assertEqual({ok, state}, mod_asip:code_change(old, state, extra)),
    ?assertEqual({ok, state}, mod_asip_registrar:code_change(old, state, extra)),
    ?assertEqual({ok, s, d}, mod_asip_call:code_change(old, s, d, extra)),
    %% the module stopped at one host: the processes stay for the other;
    %% the registrar gone meanwhile comes back at the next start
    ok = gen_mod:stop_module(?OTHER, mod_asip),
    ?assert(is_pid(whereis(mod_asip_registrar))),
    ok = supervisor:terminate_child(ejabberd_gen_mod_sup, mod_asip_registrar),
    {ok, _} = gen_mod:start_module(?OTHER, mod_asip),
    ?assert(is_pid(whereis(mod_asip_registrar))),
    ?assert(is_pid(whereis(mod_asip_call_sup))).

contact(S, Params) ->
    {<<>>, #uri{user = <<"pbx">>, host = <<"127.0.0.1">>, port = mod_asip_test_lib:local_port(S),
		params = [{<<"transport">>, <<"tcp">>}]}, Params}.

contact_at(Port, Params) ->
    {<<>>, #uri{user = <<"pbx">>, host = <<"127.0.0.1">>, port = Port, params = [{<<"transport">>, <<"tcp">>}]}, Params}.

register_more() ->
    US = {<<"pbx">>, ?HOST},
    {atomic, ok} = mnesia:clear_table(asip_session),
    S = connect(),
    Reg = fun(Opts) -> element(1, register(S, <<"pbx">>, <<"pbx-secret">>, Opts)) end,
    %% one contact, then that contact with expires 0: none left
    #sip{status = 200} = Reg(#{call_id => <<"m1">>, cseq => 1, contact => [contact(S, [])]}),
    #sip{status = 200} = Reg(#{call_id => <<"m1">>, cseq => 3, contact => [contact(S, [{<<"expires">>, <<"0">>}])]}),
    ?assertEqual([], session(US)),
    %% two, then one of them taken back: one left
    #sip{status = 200} = Reg(#{call_id => <<"m2">>, cseq => 1, contact => [contact_at(2001, []), contact_at(2002, [])]}),
    #sip{status = 200} = Reg(#{call_id => <<"m2">>, cseq => 3, contact => [contact_at(2001, [{<<"expires">>, <<"0">>}])]}),
    ?assertMatch([_], session(US)),
    %% a contact taken back that is not there, before one that is: 404
    ?assertMatch(#sip{status = 404},
		 Reg(#{call_id => <<"m3">>, contact => [contact_at(2009, [{<<"expires">>, <<"0">>}]), contact_at(2003, [])]})),
    %% Contact * of an older CSeq of a binding's Call-ID: 500
    ?assertMatch(#sip{status = 500}, Reg(#{call_id => <<"m2">>, cseq => 0, contact => <<"*">>, hdrs => [{'expires', 0}]})),
    %% another flow of the same instance; a reg-id that is no number
    Flow = fun(Id) -> contact(S, [{<<"+sip.instance">>, <<"\"<urn:uuid:2>\"">>}, {<<"reg-id">>, Id}]) end,
    Out = [{'supported', [<<"outbound">>]}],
    #sip{status = 200} = Reg(#{call_id => <<"f1">>, contact => [Flow(<<"1">>)], hdrs => Out}),
    #sip{status = 200} = Reg(#{call_id => <<"f2">>, contact => [Flow(<<"2">>)], hdrs => Out}),
    #sip{status = 200, hdrs = H} = Reg(#{call_id => <<"f3">>, contact => [Flow(<<"x">>)], hdrs => Out}),
    ?assertEqual(undefined, esip:get_hdr('flow-timer', H)),
    %% a timer of nothing there, a monitor of nothing
    Before = session(US),
    mod_asip_registrar ! {timeout, make_ref(), US},
    mod_asip_registrar ! {'DOWN', make_ref(), process, self(), gone},
    ?assertEqual(Before, session(US)),
    %% a ping on a connection with bindings but no flow of its own...
    S2 = connect(),
    #sip{status = 200} = element(1, register(S2, <<"pbx">>, <<"pbx-secret">>, #{call_id => <<"p">>})),
    ok = gen_tcp:send(S2, <<"\r\n\r\n">>),
    ?assertMatch({error, _}, gen_tcp:recv(S2, 0, 1000)),
    %% the registrar gone: no digest can be checked for a replay, so none
    %% is taken (401), and it comes back
    ok = supervisor:terminate_child(ejabberd_gen_mod_sup, mod_asip_registrar),
    try
	?assertMatch(#sip{status = 401}, Reg(#{call_id => <<"g">>})),
	%% (and a REGISTER let through just before it went: 500)
	?assertMatch(#sip{status = 500},
		     mod_asip_registrar:request(req(S, <<"REGISTER">>, <<"sip:example.com">>,
						    addr(<<"pbx">>, ?HOST, [{<<"tag">>, <<"g">>}]),
						    addr(<<"pbx">>, ?HOST), <<"g2">>, 1, [], <<>>),
						#sip_socket{type = tcp, addr = {{127,0,0,1}, 1},
							    peer = {{127,0,0,1}, 2}}))
    after {ok, _} = supervisor:restart_child(ejabberd_gen_mod_sup, mod_asip_registrar)
    end,
    gen_tcp:close(S).

%%% SIP over UDP
udp_send(U, Msg) ->
    ok = gen_udp:send(U, {127,0,0,1}, 15060, esip:encode(Msg)).

udp_recv(U) ->
    {ok, {_, _, Data}} = gen_udp:recv(U, 0, 5000),
    {ok, Msg} = esip:decode(Data),
    case Msg of
	#sip{type = response, status = 100} -> udp_recv(U);
	_ -> Msg
    end.

register_udp() ->
    US = {<<"pbx">>, ?HOST},
    {atomic, ok} = mnesia:clear_table(asip_session),
    {ok, U} = gen_udp:open(0, [binary, {active, false}, {ip, {127,0,0,1}}]),
    {ok, Port} = inet:port(U),
    AoR = addr(<<"pbx">>, ?HOST),
    Mk = fun(CSeq, Hdrs) ->
		 #sip{type = request, method = <<"REGISTER">>, uri = esip:decode_uri(<<"sip:example.com">>),
		      hdrs = [{'via', [#via{transport = <<"UDP">>, host = <<"127.0.0.1">>, port = Port,
					    params = [{<<"branch">>, mod_asip_test_lib:branch()}, {<<"rport">>, <<>>}]}]},
			      {'max-forwards', 70}, {'from', mod_asip_test_lib:with_tag(AoR, <<"u">>)}, {'to', AoR},
			      {'call-id', <<"udp">>}, {'cseq', CSeq}, {'supported', [<<"outbound">>]},
			      {'contact', [{<<>>, #uri{user = <<"pbx">>, host = <<"127.0.0.1">>, port = Port},
					    [{<<"+sip.instance">>, <<"\"<urn:uuid:3>\"">>}, {<<"reg-id">>, <<"1">>}]}]}
			      | Hdrs]}
	 end,
    udp_send(U, Mk(1, [])),
    #sip{status = 401, hdrs = H1} = udp_recv(U),
    {_, Params} = esip:get_hdr('www-authenticate', H1),
    Nonce = esip:unquote(esip:get_param(<<"nonce">>, Params)),
    udp_send(U, Mk(2, [{'authorization', mod_asip_test_lib:digest(<<"pbx">>, ?HOST, Nonce, <<"pbx-secret">>,
								 <<"REGISTER">>, <<"sip:example.com">>)}])),
    #sip{status = 200, hdrs = H2} = udp_recv(U),
    %% a flow over UDP: its keepalive is 29 s
    ?assertEqual(29, esip:get_hdr('flow-timer', H2)),
    %% a call out over it
    Dev = device(?PHONE),
    Sid = <<"udp-call">>,
    send_msg(?PHONE, <<?NUMBER/binary, "@", ?SIP/binary>>, jmi_el(<<"propose">>, Sid)),
    _ = next(Dev), _ = next(Dev),
    ?assertMatch(#iq{type = result},
		 iq(?PHONE, <<?NUMBER/binary, "@", ?SIP/binary, "/sip">>,
		    mod_asip_test_lib:device_jingle(<<"session-initiate">>, Sid, [mod_asip_test_lib:cand(<<"192.0.2.10">>)]))),
    #sip{method = <<"INVITE">>, hdrs = IH} = Invite = udp_recv(U),
    ?assertMatch([#via{transport = <<"UDP">>} | _], esip:get_hdr('via', IH)),
    udp_send(U, esip:make_response(Invite, #sip{type = response, status = 486}, <<"u">>)),
    #sip{method = <<"ACK">>} = udp_recv(U),
    wait(fun() -> not mod_asip_call:busy(jid:decode(?PHONE)) end),
    stop_device(Dev),
    [Sess] = session(US),
    mod_asip_registrar ! {timeout, element(8, Sess), US},
    wait(fun() -> session(US) == [] end),
    %% other.example takes nothing over UDP (no allow_udp): a datagram's
    %% source proves nothing; nor does a host that is no one's
    FsAoR = addr(<<"freeswitch">>, ?OTHER),
    udp_send(U, (Mk(3, []))#sip{uri = esip:decode_uri(<<"sip:other.example">>),
			       hdrs = lists:keystore('to', 1, lists:keystore('from', 1, (Mk(3, []))#sip.hdrs,
									     {'from', mod_asip_test_lib:with_tag(FsAoR, <<"u">>)}),
						     {'to', FsAoR})}),
    ?assertMatch(#sip{status = 403}, udp_recv(U)),
    udp_send(U, (Mk(4, []))#sip{method = <<"OPTIONS">>, uri = esip:decode_uri(<<"sip:elsewhere.example">>)}),
    ?assertMatch(#sip{status = 403}, udp_recv(U)),
    gen_udp:close(U).
