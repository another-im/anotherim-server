%%% What mod_asip's suites share: a PBX speaking SIP over TCP to the
%%% ejabberd_sip listener (REGISTER with its digest, requests and responses
%%% as esip records, read back with esip's codec), and devices: processes
%%% of the test's that open an ejabberd_sm session as a c2s process does,
%%% hand the test every stanza routed to them, and answer the gateway's iq
%%% sets as told.
-module(mod_asip_test_lib).
-compile([export_all, nowarn_export_all]).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include_lib("esip/include/esip.hrl").

-define(HOST, <<"example.com">>).
-define(SIP_PORT, 15060).

fixture(Name) ->
    {ok, B} = file:read_file(filename:join([filename:dirname(?FILE), "fixtures", Name])),
    B.

%%%===================================================================
%%% The PBX
%%%===================================================================
connect() ->
    {ok, S} = gen_tcp:connect({127,0,0,1}, ?SIP_PORT, [binary, {active, false}, {nodelay, true}]),
    put({buf, S}, <<>>),
    S.

%% A connection over TLS (Port: the suite's TLS listener) or IPv6 (Addr).
connect_tls(Port) ->
    {ok, S} = ssl:connect({127,0,0,1}, Port, [binary, {active, false}, {verify, verify_none}]),
    put({buf, S}, <<>>),
    S.

connect_to(Addr, Port) ->
    {ok, S} = gen_tcp:connect(Addr, Port, [binary, {active, false}, {nodelay, true}]),
    put({buf, S}, <<>>),
    S.

is_tls(S) -> is_tuple(S) andalso element(1, S) == sslsocket.

tr_send(S, Data) ->
    case is_tls(S) of true -> ssl:send(S, Data); false -> gen_tcp:send(S, Data) end.

tr_recv(S, Ms) ->
    case is_tls(S) of true -> ssl:recv(S, 0, Ms); false -> gen_tcp:recv(S, 0, Ms) end.

close(S) ->
    case is_tls(S) of true -> ssl:close(S); false -> gen_tcp:close(S) end.

sockname(S) ->
    case is_tls(S) of true -> ssl:sockname(S); false -> inet:sockname(S) end.

local(S) ->
    {ok, {_, Port}} = sockname(S),
    <<"127.0.0.1:", (integer_to_binary(Port))/binary>>.

local_port(S) ->
    {ok, {_, Port}} = sockname(S),
    Port.

%% The next SIP message on S that is not a 100 Trying; timeout when none
%% comes in Ms.
recv(S) -> recv(S, 5000).
recv(S, Ms) ->
    case recv_any(S, Ms) of
	#sip{type = response, status = 100} -> recv(S, Ms);
	Other -> Other
    end.

recv_any(S, Ms) ->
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
		    more(S, Ms)
	    end;
	_ ->
	    more(S, Ms)
    end.

more(S, Ms) ->
    case tr_recv(S, Ms) of
	{ok, Data} ->
	    put({buf, S}, <<(get({buf, S}))/binary, Data/binary>>),
	    recv_any(S, Ms);
	{error, Why} ->
	    Why
    end.

%% Nothing arrives on S within Ms.
silent(S, Ms) ->
    ?assertEqual(timeout, recv(S, Ms)).

send(S, #sip{} = Msg) ->
    ok = tr_send(S, esip:encode(Msg)).

hex(Data) ->
    binary:encode_hex(erlang:md5(Data), lowercase).

%% A request of the PBX's on S: its Via, From, Call-ID, CSeq, Contact.
req(S, Method, URI, From, To, CallID, CSeq, Hdrs, Body) ->
    #sip{type = request, method = Method, uri = esip:decode_uri(URI),
	 hdrs = [{'via', [#via{transport = <<"TCP">>, host = <<"127.0.0.1">>, port = local_port(S),
			       params = [{<<"branch">>, branch()}]}]},
		 {'max-forwards', 70},
		 {'from', From}, {'to', To},
		 {'call-id', CallID}, {'cseq', CSeq},
		 {'contact', [{<<>>, #uri{user = <<"pbx">>, host = <<"127.0.0.1">>, port = local_port(S),
					  params = [{<<"transport">>, <<"tcp">>}]}, []}]}
		 | Hdrs],
	 body = Body}.

branch() ->
    <<"z9hG4bK", (integer_to_binary(erlang:unique_integer([positive])))/binary>>.

addr(User, Host) -> addr(User, Host, []).
addr(User, Host, Params) -> {<<>>, #uri{user = User, host = Host}, Params}.

%% A REGISTER of User's on S: unauthenticated, then, challenged, with the
%% digest of Password for the challenge. The final answer, and the
%% challenge's nonce (or none).
register(S, User, Password) ->
    register(S, User, Password, #{}).
register(S, User, Password, Opts) ->
    AoR = addr(User, maps:get(host, Opts, ?HOST)),
    CallID = maps:get(call_id, Opts, integer_to_binary(erlang:unique_integer([positive]))),
    Contact = maps:get(contact, Opts, [{<<>>, #uri{user = User, host = <<"127.0.0.1">>, port = local_port(S),
						 params = [{<<"transport">>, <<"tcp">>}]}, []}]),
    Extra = maps:get(hdrs, Opts, []),
    RURI = maps:get(ruri, Opts, <<"sip:", (maps:get(host, Opts, ?HOST))/binary>>),
    Mk = fun(CSeq, Hdrs) ->
		 R = req(S, <<"REGISTER">>, RURI, with_tag(AoR, <<"r1">>), AoR, CallID, CSeq,
			 Hdrs ++ Extra, <<>>),
		 case Contact of
		     [] -> R#sip{hdrs = lists:keydelete('contact', 1, R#sip.hdrs)};
		     _ -> R#sip{hdrs = lists:keystore('contact', 1, R#sip.hdrs, {'contact', Contact})}
		 end
	 end,
    CSeq0 = maps:get(cseq, Opts, 1),
    send(S, Mk(CSeq0, [])),
    case recv(S) of
	#sip{status = 401, hdrs = Hdrs} ->
	    {_, Params} = esip:get_hdr('www-authenticate', Hdrs),
	    Realm = esip:unquote(esip:get_param(<<"realm">>, Params)),
	    Nonce = maps:get(nonce, Opts, esip:unquote(esip:get_param(<<"nonce">>, Params))),
	    send(S, Mk(CSeq0 + 1, [{'authorization', digest(User, Realm, Nonce, Password, <<"REGISTER">>, RURI)}])),
	    {recv(S), Nonce};
	Other ->
	    {Other, none}
    end.

digest(User, Realm, Nonce, Password, Method, URI) ->
    HA1 = hex([User, $:, Realm, $:, Password]),
    HA2 = hex([Method, $:, URI]),
    Response = hex([HA1, $:, Nonce, $:, <<"00000001">>, $:, <<"c0">>, $:, <<"auth">>, $:, HA2]),
    {<<"Digest">>, [{<<"username">>, esip:quote(User)}, {<<"realm">>, esip:quote(Realm)},
		    {<<"nonce">>, esip:quote(Nonce)}, {<<"uri">>, esip:quote(URI)},
		    {<<"response">>, esip:quote(Response)}, {<<"qop">>, <<"auth">>},
		    {<<"nc">>, <<"00000001">>}, {<<"cnonce">>, esip:quote(<<"c0">>)}]}.

with_tag({N, U, P}, Tag) -> {N, U, P ++ [{<<"tag">>, Tag}]}.

%% The PBX registered: its socket.
pbx() ->
    pbx(connect()).

pbx(S) ->
    {#sip{status = 200}, _} = register(S, <<"pbx">>, <<"pbx-secret">>),
    S.

%% A response of the PBX's to Req: To tagged, Contact, Body (SDP when not
%% empty).
respond(S, Req, Status) -> respond(S, Req, Status, <<>>).
respond(S, Req, Status, Body) -> respond(S, Req, Status, Body, []).
respond(S, Req, Status, Body, Hdrs) ->
    CT = case Body of <<>> -> []; _ -> [{'content-type', {<<"application/sdp">>, []}}] end,
    Contact = case Status < 300 andalso Status > 100 andalso not lists:member(no_contact, Hdrs) of
		  true -> [{'contact', [{<<>>, #uri{user = <<"pbx">>, host = <<"127.0.0.1">>,
						    port = local_port(S),
						    params = [{<<"transport">>, <<"tcp">>}]}, []}]}];
		  false -> []
	      end,
    Resp = esip:make_response(Req, #sip{type = response, status = Status,
					hdrs = Contact ++ CT ++ (Hdrs -- [no_contact]), body = Body},
			      maps:get(tag, get_tags(Req), <<"pbxtag">>)),
    send(S, Resp),
    Resp.

get_tags(#sip{hdrs = Hdrs}) ->
    case get(pbx_tag) of
	undefined -> #{};
	{CallID, Tag} ->
	    case esip:get_hdr('call-id', Hdrs) of
		CallID -> #{tag => Tag};
		_ -> #{}
	    end
    end.

%% An in-dialog request of the PBX's for the dialog our INVITE (Invite,
%% received) and our answer to it (Resp) made: From/To swapped.
in_dialog(S, Invite, Resp, Method, CSeq, Hdrs, Body) ->
    {_, FU, FP} = esip:get_hdr('from', Invite#sip.hdrs),
    {_, TU, TP} = esip:get_hdr('to', Resp#sip.hdrs),
    CallID = esip:get_hdr('call-id', Invite#sip.hdrs),
    Target = case esip:get_hdr('contact', Invite#sip.hdrs) of
		 [{_, C, _} | _] -> esip:encode_uri(C);
		 _ -> <<"sip:x@127.0.0.1">>
	     end,
    req(S, Method, iolist_to_binary(Target), {<<>>, TU, TP}, {<<>>, FU, FP}, CallID, CSeq, Hdrs, Body).

%% The PBX's INVITE to User (a Request-URI user) with Sdp.
invite(S, RUser, Sdp) -> invite(S, RUser, Sdp, []).
invite(S, RUser, Sdp, Hdrs) ->
    CallID = integer_to_binary(erlang:unique_integer([positive])),
    CT = case Sdp of <<>> -> []; _ -> [{'content-type', {<<"application/sdp">>, []}}] end,
    R = req(S, <<"INVITE">>, <<"sip:", RUser/binary, "@example.com">>,
	    with_tag(addr(<<"pbx">>, ?HOST), <<"pbxfrom">>), addr(RUser, ?HOST),
	    CallID, 101, CT ++ Hdrs, Sdp),
    send(S, R),
    R.

%% A response of the PBX's with the To tag Tag (a fork's branches differ).
respond_tag(S, Req, Status, Body, Tag) ->
    put(pbx_tag, {esip:get_hdr('call-id', Req#sip.hdrs), Tag}),
    try respond(S, Req, Status, Body) after erase(pbx_tag) end.

%% A request of the PBX's within the dialog of its own INVITE (Invite) and
%% our answer to it (Resp).
in_dialog_in(S, Invite, Resp, Method, CSeq, Hdrs, Body) ->
    req(S, Method, <<"sip:ann@127.0.0.1">>, esip:get_hdr('from', Invite#sip.hdrs),
	esip:get_hdr('to', Resp#sip.hdrs), esip:get_hdr('call-id', Invite#sip.hdrs), CSeq, Hdrs, Body).

%% Our side's response to the PBX's request Req, after its 100.
answer(S) ->
    recv(S).

ack(S, Invite, Resp) ->
    {_, _, TP} = esip:get_hdr('to', Resp#sip.hdrs),
    {TN, TU, _} = esip:get_hdr('to', Invite#sip.hdrs),
    R = req(S, <<"ACK">>, <<"sip:ann@127.0.0.1">>, esip:get_hdr('from', Invite#sip.hdrs), {TN, TU, TP},
	    esip:get_hdr('call-id', Invite#sip.hdrs), esip:get_hdr('cseq', Invite#sip.hdrs), [], <<>>),
    send(S, R#sip{method = <<"ACK">>}).

cancel(S, Invite) ->
    #sip{hdrs = Hdrs} = Invite,
    R = #sip{type = request, method = <<"CANCEL">>, uri = Invite#sip.uri,
	     hdrs = [{'via', esip:get_hdr('via', Hdrs)}, {'max-forwards', 70},
		     {'from', esip:get_hdr('from', Hdrs)}, {'to', esip:get_hdr('to', Hdrs)},
		     {'call-id', esip:get_hdr('call-id', Hdrs)}, {'cseq', esip:get_hdr('cseq', Hdrs)}]},
    send(S, R).

%% Our ACK to a 2xx of the PBX's, or to a failure (esip's), on S.
expect_ack(S) ->
    #sip{type = request, method = <<"ACK">>} = A = recv(S),
    A.

%%%===================================================================
%%% Devices
%%%===================================================================

%% A device: Mode for the gateway's iq sets: result (the default),
%% noreply, or error.
device(Full) -> device(Full, result).
device(Full, Mode) ->
    Test = self(),
    Pid = spawn(fun() -> device_init(Test, jid:decode(Full), Mode) end),
    receive {ready, Pid} -> Pid after 5000 -> error(no_device) end.

device_init(Test, #jid{luser = U, lserver = S, lresource = R} = JID, Mode) ->
    SID = {erlang:timestamp(), self()},
    ejabberd_sm:open_session(SID, U, S, R, 0, [{ip, {{127,0,0,1}, 5222}}, {conn, c2s},
					       {auth_module, ejabberd_auth_mnesia}]),
    Test ! {ready, self()},
    device_loop(Test, JID, SID, Mode).

device_loop(Test, JID, SID, Mode) ->
    receive
	{route, #iq{type = set} = IQ} = M ->
	    case Mode of
		result -> ejabberd_router:route(xmpp:make_iq_result(IQ));
		error -> ejabberd_router:route(xmpp:make_error(IQ, xmpp:err_bad_request()));
		bare_error -> ejabberd_router:route(#iq{type = error, id = IQ#iq.id, from = IQ#iq.to,
							to = IQ#iq.from});
		noreply -> ok
	    end,
	    Test ! {dev, self(), element(2, M)},
	    device_loop(Test, JID, SID, Mode);
	{route, Pkt} ->
	    Test ! {dev, self(), Pkt},
	    device_loop(Test, JID, SID, Mode);
	{mode, M} ->
	    device_loop(Test, JID, SID, M);
	stop ->
	    #jid{luser = U, lserver = S, lresource = R} = JID,
	    ejabberd_sm:close_session(SID, U, S, R);
	_ ->
	    device_loop(Test, JID, SID, Mode)
    end.

stop_device(Pid) ->
    Ref = monitor(process, Pid),
    Pid ! stop,
    receive {'DOWN', Ref, _, _, _} -> ok after 5000 -> error(no_stop) end.

%% The next stanza routed to device Pid (Ms: how long to wait).
next(Pid) -> next(Pid, 5000).
next(Pid, Ms) ->
    receive {dev, Pid, Pkt} -> Pkt
    after Ms -> timeout
    end.

%% No stanza for Pid within Ms.
quiet(Pid, Ms) ->
    ?assertEqual(timeout, next(Pid, Ms)).

flush() ->
    receive {dev, _, _} -> flush() after 0 -> ok end.

%% The JMI child of a message, as {Action, Sid, ReasonCondition}.
jmi(#message{sub_els = Els}) ->
    [{N, fxml:get_tag_attr_s(<<"id">>, E), reason(E)}
     || #xmlel{name = N} = E <- Els, fxml:get_tag_attr_s(<<"xmlns">>, E) == <<"urn:xmpp:jingle-message:0">>];
jmi(Other) ->
    {not_a_message, Other}.

reason(#xmlel{children = Children}) ->
    case [C || #xmlel{name = <<"reason">>, children = Cs} <- Children, #xmlel{name = C} <- Cs, C /= <<"text">>] of
	[C | _] -> C;
	[] -> none
    end.

%% The jingle of an iq set: {Action, El}.
jingle(#iq{type = set, sub_els = [El]}) ->
    {fxml:get_tag_attr_s(<<"action">>, El), El};
jingle(Other) ->
    {not_an_iq, Other}.

%% The next JMI message of a device's, the others (presence) skipped.
next_jmi(Pid) ->
    case next(Pid) of
	#message{} = M -> hd(jmi(M));
	#presence{} -> next_jmi(Pid);
	Other -> Other
    end.

next_jingle(Pid) ->
    case next(Pid) of
	#iq{type = set} = IQ -> jingle(IQ);
	#presence{} -> next_jingle(Pid);
	Other -> {other, Other}
    end.

%% A message from device JID From to To with El.
send_msg(From, To, El) ->
    ejabberd_router:route(#message{type = chat, from = jid:decode(From), to = jid:decode(To),
				   id = p1_rand:get_string(), sub_els = [El]}).

jmi_el(Action, Sid) -> jmi_el(Action, Sid, []).
jmi_el(Action, Sid, Children) ->
    #xmlel{name = Action, attrs = [{<<"xmlns">>, <<"urn:xmpp:jingle-message:0">>}, {<<"id">>, Sid}],
	   children = Children}.

audio() ->
    #xmlel{name = <<"description">>, attrs = [{<<"xmlns">>, <<"urn:xmpp:jingle:apps:rtp:1">>},
					     {<<"media">>, <<"audio">>}]}.

jreason(Cond) ->
    #xmlel{name = <<"reason">>, attrs = [{<<"xmlns">>, <<"urn:xmpp:jingle:1">>}],
	   children = [#xmlel{name = Cond}]}.

%% An iq set from From to To with El; its answer, as the router gives it
%% back to a process of ours.
iq(From, To, El) ->
    ejabberd_router:route_iq(#iq{type = set, from = jid:decode(From), to = jid:decode(To), sub_els = [El]},
			     iq, self(), 5000),
    receive {iq_reply, R, iq} -> R after 6000 -> error(no_iq_reply) end.

iq_get(From, To, El) ->
    ejabberd_router:route_iq(#iq{type = get, from = jid:decode(From), to = jid:decode(To), sub_els = [El]},
			     iq, self(), 5000),
    receive {iq_reply, R, iq} -> R after 6000 -> error(no_iq_reply) end.

jingle_el(Action, Sid, Children) ->
    #xmlel{name = <<"jingle">>, attrs = [{<<"xmlns">>, <<"urn:xmpp:jingle:1">>}, {<<"action">>, Action},
					 {<<"sid">>, Sid}], children = Children}.

%% A device's offer or answer: the Chrome fixture as a <jingle/>, with
%% Cands (candidate elements) in its transport.
device_jingle(Action, Sid, Cands) ->
    {ok, J} = mod_asip_jingle:from_sdp(fixture("chrome-offer.sdp"), #{creator => <<"initiator">>, initiator => true}),
    Content = hd([C || #xmlel{name = <<"content">>} = C <- J#xmlel.children]),
    Content1 = Content#xmlel{children = [case T of
					      #xmlel{name = <<"transport">>} -> T#xmlel{children = T#xmlel.children ++ Cands};
					      _ -> T
					  end || T <- Content#xmlel.children]},
    jingle_el(Action, Sid, [Content1]).

cand(Ip) -> cand(Ip, <<"host">>).
cand(Ip, Type) ->
    #xmlel{name = <<"candidate">>,
	   attrs = [{<<"foundation">>, <<"1">>}, {<<"component">>, <<"1">>}, {<<"protocol">>, <<"udp">>},
		    {<<"priority">>, <<"2130706431">>}, {<<"ip">>, Ip}, {<<"port">>, <<"50000">>},
		    {<<"type">>, Type}, {<<"generation">>, <<"0">>}, {<<"id">>, Ip}]}.

transport_info(Sid, Cands) ->
    jingle_el(<<"transport-info">>, Sid,
	      [#xmlel{name = <<"content">>, attrs = [{<<"creator">>, <<"initiator">>}, {<<"name">>, <<"0">>}],
		      children = [#xmlel{name = <<"transport">>,
					 attrs = [{<<"xmlns">>, <<"urn:xmpp:jingle:transports:ice-udp:1">>}],
					 children = Cands}]}]).

err_cond(#iq{type = error} = IQ) ->
    #stanza_error{reason = R} = xmpp:get_error(IQ),
    R;
err_cond(#iq{type = T}) ->
    T.
