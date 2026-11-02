%%% mod_asip_call's tests: calls both ways between devices (processes of
%%% the test's with ejabberd_sm sessions, mod_asip_test_lib) and a PBX
%%% speaking SIP over TCP to the ejabberd_sip listener of the ejabberd this
%%% suite starts (mod_asip_call_tests.yml), with the FreeSWITCH 1.11
%%% fixtures as the PBX's descriptions and Chrome's as the device's.
%%% tackysip's audits (REPORT-A/B/C, 2026-11-02) are cases here: sender
%%% binding per full JID, sid checks, the size caps, the setup deadline,
%%% every timer ended on every path, # escaped, unusable candidates
%%% dropped.
-module(mod_asip_call_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include_lib("esip/include/esip.hrl").

-import(mod_asip_test_lib, [fixture/1, pbx/0, recv/1, recv/2, silent/2, send/2, respond/3, respond/4,
			    respond/5, in_dialog/7, invite/3, invite/4, ack/3, cancel/2, expect_ack/1,
			    device/1, device/2, stop_device/1, next/1, next/2, quiet/2, flush/0,
			    next_jmi/1, next_jingle/1, send_msg/3, jmi_el/2, jmi_el/3, audio/0, jreason/1,
			    iq/3, jingle_el/3, device_jingle/3, cand/1, cand/2, transport_info/2,
			    err_cond/1, jmi/1]).

-define(HOST, <<"example.com">>).
-define(SIP, <<"sip.example.com">>).
-define(ANN, <<"ann@example.com">>).
-define(PHONE, <<"ann@example.com/phone">>).
-define(LAPTOP, <<"ann@example.com/laptop">>).
-define(NUMBER, <<"+3725551234">>).
-define(NUMBER_JID, <<"+3725551234@sip.example.com">>).

ejabberd_test_() ->
    {setup,
     fun() ->
	     %% the TLS listener's certificate (OpenSSL's defaults want RSA
	     %% 2048 and SHA-256)
	     Key = [{key, {rsa, 2048, 65537}}, {digest, sha256}],
	     #{server_config := SC} = public_key:pkix_test_data(#{server_chain => #{root => Key, peer => Key},
								  client_chain => #{root => Key, peer => Key}}),
	     {KeyType, KeyDer} = proplists:get_value(key, SC),
	     ok = file:write_file("/tmp/mod_asip_call_tests.pem",
				  public_key:pem_encode([{'Certificate', proplists:get_value(cert, SC), not_encrypted},
							 {KeyType, KeyDer, not_encrypted}])),
	     Dir = test_runner:start_ejabberd(?MODULE),
	     persistent_term:put({mod_asip_call, timers},
				 #{gather_max => 600, gather_step => 100, timer_b => 1500, timer_c => 1500,
				   linger => 1000, iq_timeout => 500, retransmit => [100, 100, 100]}),
	     [begin ejabberd_auth:remove_user(U, ?HOST), ok = ejabberd_auth:try_register(U, ?HOST, <<"pw">>) end
	      || U <- [<<"ann">>, <<"bob">>]],
	     Dir
     end,
     fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 60, {Name, fun() -> run(F) end}}
	      || {Name, F} <- [{"out: a call answered, the PBX hangs up", fun out_answered/0},
			       {"out: the PBX's failures, as Jingle reasons", fun out_failures/0},
			       {"out: hung up while ringing: CANCEL", fun out_cancel/0},
			       {"out: hung up before a provisional, a 2xx after: ACK, BYE", fun out_cancel_2xx/0},
			       {"out: Timer B and Timer C", fun out_timers/0},
			       {"out: no session-initiate in time", fun out_setup_timeout/0},
			       {"out: no usable candidate, late ones", fun out_candidates/0},
			       {"out: no PBX registered", fun out_no_pbx/0},
			       {"out: the PBX's answer cannot be bridged", fun out_bad_answer/0},
			       {"out: the device hangs up an answered call", fun out_device_bye/0},
			       {"out: a fork over two bindings", fun out_fork/0},
			       {"out: the PBX's requests in the dialog", fun out_in_dialog/0},
			       {"out: the device refuses or ignores the session-accept", fun out_accept_refused/0},
			       {"out: the PBX's connection drops", fun out_lost/0},
			       {"out: Jingle from the wrong sender, or the wrong action", fun out_jingle_checks/0},
			       {"out: JMI checks", fun out_jmi_checks/0},
			       {"out: descriptions refused", fun out_descriptions/0},
			       {"in: a call taken by the first device, the device hangs up", fun in_answered/0},
			       {"in: declined, busy, nobody answers", fun in_declined/0},
			       {"in: CANCEL, ringing or taken", fun in_cancel/0},
			       {"in: the device takes it and sends nothing", fun in_setup_timeout/0},
			       {"in: our 200 never ACKed", fun in_noack/0},
			       {"in: the device hangs up before the ACK", fun in_hangup_before_ack/0},
			       {"in: the PBX hangs up, early and answered", fun in_pbx_bye/0},
			       {"in: the device hangs up before answering", fun in_device_hangup/0},
			       {"in: the device refuses or ignores the session-initiate", fun in_initiate_refused/0},
			       {"in: the device's answer refused", fun in_bad_accept/0},
			       {"in: INVITEs refused", fun in_refused/0},
			       {"in: the PBX's requests in the dialog", fun in_in_dialog/0},
			       {"in: the PBX's connection drops", fun in_lost/0},
			       {"odd paths: dead calls, strays, events out of turn", fun odd_paths/0},
			       {"out: a 200 without Contact, requests found by Call-ID", fun out_no_contact/0},
			       {"out: esip's own Timer B", fun out_esip_timeout/0},
			       {"out: the PBX hangs up while a branch is being cancelled", fun out_fork_bye/0},
			       {"out: candidates twice, an answer that is no SDP", fun out_odd_descriptions/0},
			       {"in: an INVITE without Contact, with Record-Route", fun in_no_contact/0},
			       {"in: more of the PBX's requests, the ACK on the INVITE's branch", fun in_more/0},
			       {"in: the connection drops while the BYE waits for the ACK", fun in_closing_lost/0},
			       {"transports: TLS and IPv6", fun transports/0},
			       {"in: requests of the call from a connection not the PBX's", fun in_strangers/0},
			       {"in: the ring budget holds the device's description too", fun in_ring_budget/0},
			       {"the module stops under live calls", fun module_stop/0}]]
     end}.

%% A test, then every call over (every timer with it); whatever a failed
%% one left behind is ended for the next.
run(F) ->
    try
	F(),
	wait_until(fun() -> ets:info(mod_asip_calls, size) == 0 andalso
				supervisor:which_children(mod_asip_call_sup) == [] end)
    after
	catch [supervisor:terminate_child(mod_asip_call_sup, P)
	       || {_, P, _, _} <- supervisor:which_children(mod_asip_call_sup)],
	%% the PBX connections a failed test left open
	[gen_tcp:close(P) || P <- erlang:ports(), erlang:port_info(P, connected) == {connected, self()},
			     erlang:port_info(P, name) == {name, "tcp_inet"}],
	flush()
    end.

%% An INVITE of the PBX's to ann, not sent.
invite_req(S, Sdp) ->
    mod_asip_test_lib:req(S, <<"INVITE">>, <<"sip:ann@example.com">>,
			  mod_asip_test_lib:addr(<<"pbx">>, ?HOST, [{<<"tag">>, <<"f">>}]),
			  mod_asip_test_lib:addr(<<"ann">>, ?HOST),
			  integer_to_binary(erlang:unique_integer([positive])), 1,
			  [{'content-type', {<<"application/sdp">>, []}}], Sdp).

wait_until(F) -> wait_until(F, 100).
wait_until(F, 0) -> ?assert(F());
wait_until(F, N) ->
    case F() of
	true -> ok;
	false -> timer:sleep(50), wait_until(F, N - 1)
    end.

sid() -> integer_to_binary(erlang:unique_integer([positive])).

%% The device Dev (Full) proposes a call to Number and sends its offer:
%% the INVITE the PBX gets.
place_call(Dev, Full, Number, Sid, Cands) ->
    To = <<Number/binary, "@", ?SIP/binary>>,
    send_msg(Full, To, jmi_el(<<"propose">>, Sid, [audio()])),
    ?assertMatch({<<"ringing">>, Sid, _}, next_jmi(Dev)),
    ?assertMatch({<<"proceed">>, Sid, _}, next_jmi(Dev)),
    ?assertMatch(#iq{type = result}, iq(Full, <<To/binary, "/sip">>, device_jingle(<<"session-initiate">>, Sid, Cands))).

%%%===================================================================
%%% out
%%%===================================================================
out_answered() ->
    S = pbx(),
    Dev = device(?PHONE),
    Sid = sid(),
    place_call(Dev, ?PHONE, ?NUMBER, Sid, [cand(<<"192.0.2.10">>), cand(<<"127.0.0.1">>)]),
    %% trickled within gather_ms: taken
    ?assertMatch(#iq{type = result}, iq(?PHONE, <<?NUMBER_JID/binary, "/sip">>,
					transport_info(Sid, [cand(<<"198.51.100.7">>, <<"srflx">>)]))),
    #sip{type = request, method = <<"INVITE">>, uri = URI, body = Body} = Invite = recv(S),
    ?assertEqual(<<"sip:+3725551234@example.com">>, iolist_to_binary(esip:encode_uri(URI))),
    ?assertEqual(?ANN, esip:get_hdr(<<"x-xmpp-from">>, Invite#sip.hdrs)),
    {Display, #uri{user = <<"ann">>, host = ?HOST}, _} = esip:get_hdr('from', Invite#sip.hdrs),
    ?assertEqual(<<"\"ann\"">>, Display),
    ?assertNotEqual(nomatch, binary:match(Body, <<"192.0.2.10">>)),
    ?assertNotEqual(nomatch, binary:match(Body, <<"198.51.100.7">>)),
    ?assertEqual(nomatch, re:run(Body, <<"candidate:[^\\r]*127\\.0\\.0\\.1">>)),
    respond(S, Invite, 100),
    respond(S, Invite, 180),
    ?assertMatch({<<"session-info">>, _}, next_jingle(Dev)),
    respond(S, Invite, 183),
    Ok = respond(S, Invite, 200, fixture("freeswitch-1.11-answer.sdp")),
    expect_ack(S),
    {<<"session-accept">>, Accept} = next_jingle(Dev),
    ?assertEqual(<<?NUMBER_JID/binary, "/sip">>, fxml:get_tag_attr_s(<<"responder">>, Accept)),
    ?assertEqual([], [C || #xmlel{name = <<"content">>} = Co <- Accept#xmlel.children,
			   #xmlel{name = <<"transport">>} = T <- Co#xmlel.children,
			   #xmlel{name = <<"candidate">>} = C <- T#xmlel.children]),
    ?assertMatch({<<"transport-info">>, _}, next_jingle(Dev)),
    %% the 2xx again: ACKed again
    send(S, Ok),
    expect_ack(S),
    %% the PBX hangs up
    send(S, in_dialog(S, Invite, Ok, <<"BYE">>, 2, [], <<>>)),
    ?assertMatch(#sip{type = response, status = 200}, recv(S)),
    {<<"session-terminate">>, T} = next_jingle(Dev),
    ?assertEqual(<<"success">>, mod_asip_test_lib:reason(T)),
    ?assertMatch({<<"finish">>, Sid, <<"success">>}, next_jmi(Dev)),
    stop_device(Dev),
    gen_tcp:close(S).

%%%===================================================================
%%% in
%%%===================================================================
in_answered() ->
    S = pbx(),
    Phone = device(?PHONE),
    Laptop = device(?LAPTOP),
    Invite = invite(S, <<"ann">>, fixture("freeswitch-1.11-offer.sdp"),
		    [{<<"P-Asserted-Identity">>, <<"<sip:+3725550000@example.com>">>}]),
    #sip{status = 180} = Ringing = recv(S),
    {<<"propose">>, Sid, _} = next_jmi(Phone),
    {<<"propose">>, Sid, _} = next_jmi(Laptop),
    From = <<"+3725550000@sip.example.com/sip">>,
    send_msg(?PHONE, From, jmi_el(<<"proceed">>, Sid)),
    {<<"session-initiate">>, Init} = next_jingle(Phone),
    ?assertEqual(From, fxml:get_tag_attr_s(<<"initiator">>, Init)),
    ?assertMatch({<<"transport-info">>, _}, next_jingle(Phone)),
    ?assertMatch({<<"transport-info">>, _}, next_jingle(Phone)),
    %% the laptop too late
    send_msg(?LAPTOP, From, jmi_el(<<"proceed">>, Sid)),
    ?assertMatch({<<"retract">>, Sid, <<"cancel">>}, next_jmi(Laptop)),
    ?assertMatch(#iq{type = result},
		 iq(?PHONE, From, device_jingle(<<"session-accept">>, Sid, [cand(<<"192.0.2.10">>)]))),
    #sip{status = 200, body = Answer} = Ok = recv(S),
    ?assertNotEqual(nomatch, binary:match(Answer, <<"192.0.2.10">>)),
    ?assertEqual(esip:get_hdr('to', Ringing#sip.hdrs), esip:get_hdr('to', Ok#sip.hdrs)),
    ack(S, Invite, Ok),
    silent(S, 400),
    %% the device hangs up: BYE
    ?assertMatch(#iq{type = result}, iq(?PHONE, From, jingle_el(<<"session-terminate">>, Sid, [jreason(<<"success">>)]))),
    #sip{type = request, method = <<"BYE">>} = Bye = recv(S),
    respond(S, Bye, 200),
    stop_device(Phone), stop_device(Laptop),
    gen_tcp:close(S).

%%%===================================================================
%%% out, more
%%%===================================================================

%% A call placed and its INVITE received.
out_invite(S, Dev, Sid) ->
    place_call(Dev, ?PHONE, ?NUMBER, Sid, [cand(<<"192.0.2.10">>)]),
    #sip{method = <<"INVITE">>} = recv(S).

expect_end(Dev, Sid, Cond, Finish) ->
    {<<"session-terminate">>, T} = next_jingle(Dev),
    ?assertEqual(Cond, mod_asip_test_lib:reason(T)),
    ?assertMatch({<<"finish">>, Sid, Finish}, next_jmi(Dev)).

out_failures() ->
    S = pbx(),
    Dev = device(?PHONE),
    lists:foreach(
      fun({Status, Cond, Finish}) ->
	      Sid = sid(),
	      Invite = out_invite(S, Dev, Sid),
	      respond(S, Invite, 180),
	      ?assertMatch({<<"session-info">>, _}, next_jingle(Dev)),
	      respond(S, Invite, Status),
	      expect_ack(S),
	      expect_end(Dev, Sid, Cond, Finish),
	      wait_until(fun() -> not mod_asip_call:busy(jid:decode(?ANN)) end)
      end,
      [{486, <<"busy">>, <<"success">>}, {600, <<"busy">>, <<"success">>},
       {603, <<"decline">>, <<"success">>}, {408, <<"timeout">>, <<"success">>},
       {480, <<"timeout">>, <<"success">>}, {487, <<"cancel">>, <<"success">>},
       {500, <<"general-error">>, <<"connectivity-error">>}]),
    stop_device(Dev),
    gen_tcp:close(S).

out_cancel() ->
    S = pbx(),
    Dev = device(?PHONE),
    Sid = sid(),
    Invite = out_invite(S, Dev, Sid),
    respond(S, Invite, 180),
    ?assertMatch({<<"session-info">>, _}, next_jingle(Dev)),
    ?assertMatch(#iq{type = result},
		 iq(?PHONE, <<?NUMBER_JID/binary, "/sip">>, jingle_el(<<"session-terminate">>, Sid, [jreason(<<"success">>)]))),
    #sip{method = <<"CANCEL">>} = Cancel = recv(S),
    respond(S, Cancel, 200),
    %% the user is free at once
    wait_until(fun() -> not mod_asip_call:busy(jid:decode(?ANN)) end),
    respond(S, Invite, 487),
    expect_ack(S),
    quiet(Dev, 200),
    stop_device(Dev),
    gen_tcp:close(S).

out_cancel_2xx() ->
    S = pbx(),
    Dev = device(?PHONE),
    Sid = sid(),
    Invite = out_invite(S, Dev, Sid),
    ?assertMatch(#iq{type = result},
		 iq(?PHONE, <<?NUMBER_JID/binary, "/sip">>, jingle_el(<<"session-terminate">>, Sid, []))),
    silent(S, 200),
    %% the CANCEL waits for a provisional (RFC 3261 9.1)
    respond(S, Invite, 180),
    #sip{method = <<"CANCEL">>} = Cancel = recv(S),
    respond(S, Cancel, 200),
    %% the PBX answered all the same: ACK and BYE
    respond(S, Invite, 200, fixture("freeswitch-1.11-answer.sdp")),
    expect_ack(S),
    #sip{method = <<"BYE">>} = Bye = recv(S),
    respond(S, Bye, 200),
    quiet(Dev, 200),
    stop_device(Dev),
    gen_tcp:close(S).

out_timers() ->
    S = pbx(),
    Dev = device(?PHONE),
    %% Timer B: nothing at all
    Sid = sid(),
    _ = out_invite(S, Dev, Sid),
    expect_end(Dev, Sid, <<"timeout">>, <<"success">>),
    silent(S, 300),
    %% Timer C: a 180, then nothing: CANCEL
    Sid2 = sid(),
    Invite = out_invite(S, Dev, Sid2),
    respond(S, Invite, 180),
    ?assertMatch({<<"session-info">>, _}, next_jingle(Dev)),
    respond(S, Invite, 180),
    #sip{method = <<"CANCEL">>} = Cancel = recv(S),
    expect_end(Dev, Sid2, <<"timeout">>, <<"success">>),
    respond(S, Cancel, 200),
    respond(S, Invite, 487),
    expect_ack(S),
    stop_device(Dev),
    gen_tcp:close(S).

out_setup_timeout() ->
    Dev = device(?PHONE),
    Sid = sid(),
    send_msg(?PHONE, ?NUMBER_JID, jmi_el(<<"propose">>, Sid, [audio()])),
    ?assertMatch({<<"ringing">>, Sid, _}, next_jmi(Dev)),
    ?assertMatch({<<"proceed">>, Sid, _}, next_jmi(Dev)),
    ?assertMatch({<<"finish">>, Sid, <<"timeout">>}, next_jmi(Dev)),
    %% the user is free again
    Sid2 = sid(),
    send_msg(?PHONE, ?NUMBER_JID, jmi_el(<<"propose">>, Sid2, [audio()])),
    ?assertMatch({<<"ringing">>, Sid2, _}, next_jmi(Dev)),
    ?assertMatch({<<"proceed">>, Sid2, _}, next_jmi(Dev)),
    send_msg(?PHONE, ?NUMBER_JID, jmi_el(<<"retract">>, Sid2)),
    stop_device(Dev).

out_candidates() ->
    S = pbx(),
    Dev = device(?PHONE),
    %% only unusable ones: none after gather_max
    Sid = sid(),
    place_call(Dev, ?PHONE, ?NUMBER, Sid, [cand(<<"127.0.0.1">>), cand(<<"169.254.1.1">>)]),
    {<<"session-terminate">>, T} = next_jingle(Dev),
    ?assertEqual(<<"general-error">>, mod_asip_test_lib:reason(T)),
    ?assertMatch({<<"finish">>, Sid, <<"connectivity-error">>}, next_jmi(Dev)),
    silent(S, 200),
    %% none in the offer, one trickled after gather_ms: the INVITE goes
    Sid2 = sid(),
    place_call(Dev, ?PHONE, ?NUMBER, Sid2, []),
    timer:sleep(300),
    ?assertMatch(#iq{type = result}, iq(?PHONE, <<?NUMBER_JID/binary, "/sip">>,
					transport_info(Sid2, [cand(<<"192.0.2.20">>)]))),
    #sip{method = <<"INVITE">>, body = Body} = Invite = recv(S),
    ?assertNotEqual(nomatch, binary:match(Body, <<"192.0.2.20">>)),
    %% late ones go nowhere
    ?assertMatch(#iq{type = result}, iq(?PHONE, <<?NUMBER_JID/binary, "/sip">>,
					transport_info(Sid2, [cand(<<"192.0.2.21">>)]))),
    silent(S, 200),
    respond(S, Invite, 486),
    expect_ack(S),
    expect_end(Dev, Sid2, <<"busy">>, <<"success">>),
    stop_device(Dev),
    gen_tcp:close(S).

out_no_pbx() ->
    Dev = device(?PHONE),
    Sid = sid(),
    place_call(Dev, ?PHONE, ?NUMBER, Sid, [cand(<<"192.0.2.10">>)]),
    {<<"session-terminate">>, T} = next_jingle(Dev),
    ?assertEqual(<<"general-error">>, mod_asip_test_lib:reason(T)),
    ?assertMatch({<<"finish">>, Sid, <<"connectivity-error">>}, next_jmi(Dev)),
    stop_device(Dev).

out_bad_answer() ->
    S = pbx(),
    Dev = device(?PHONE),
    Sid = sid(),
    Invite = out_invite(S, Dev, Sid),
    Video = <<(fixture("freeswitch-1.11-answer.sdp"))/binary, "m=video 9 UDP/TLS/RTP/SAVPF 96\r\n">>,
    respond(S, Invite, 200, Video),
    expect_ack(S),
    #sip{method = <<"BYE">>} = Bye = recv(S),
    respond(S, Bye, 200),
    expect_end(Dev, Sid, <<"failed-application">>, <<"connectivity-error">>),
    stop_device(Dev),
    gen_tcp:close(S).

%% A call placed and answered: {Invite, Ok}.
out_active(S, Dev, Sid) ->
    Invite = out_invite(S, Dev, Sid),
    Ok = respond(S, Invite, 200, fixture("freeswitch-1.11-answer.sdp")),
    expect_ack(S),
    ?assertMatch({<<"session-accept">>, _}, next_jingle(Dev)),
    ?assertMatch({<<"transport-info">>, _}, next_jingle(Dev)),
    {Invite, Ok}.

out_device_bye() ->
    S = pbx(),
    Dev = device(?PHONE),
    Sid = sid(),
    {Invite, Ok} = out_active(S, Dev, Sid),
    %% hold, mute, a ping: nothing for the PBX
    ?assertMatch(#iq{type = result}, iq(?PHONE, <<?NUMBER_JID/binary, "/sip">>,
					jingle_el(<<"session-info">>, Sid, []))),
    send_msg(?PHONE, ?NUMBER_JID, jmi_el(<<"finish">>, Sid, [jreason(<<"success">>)])),
    #sip{method = <<"BYE">>} = Bye = recv(S),
    ?assertEqual(esip:get_hdr('call-id', Invite#sip.hdrs), esip:get_hdr('call-id', Bye#sip.hdrs)),
    {_, _, TP} = esip:get_hdr('to', Bye#sip.hdrs),
    {_, _, OP} = esip:get_hdr('to', Ok#sip.hdrs),
    ?assertEqual(esip:get_param(<<"tag">>, OP), esip:get_param(<<"tag">>, TP)),
    respond(S, Bye, 200),
    quiet(Dev, 200),
    stop_device(Dev),
    gen_tcp:close(S).

out_fork() ->
    S1 = pbx(), S2 = pbx(),
    Dev = device(?PHONE),
    %% one busy, the other answers
    Sid = sid(),
    place_call(Dev, ?PHONE, ?NUMBER, Sid, [cand(<<"192.0.2.10">>)]),
    #sip{method = <<"INVITE">>} = I1 = recv(S1),
    #sip{method = <<"INVITE">>} = I2 = recv(S2),
    ?assertEqual(esip:get_hdr('call-id', I1#sip.hdrs), esip:get_hdr('call-id', I2#sip.hdrs)),
    mod_asip_test_lib:respond_tag(S1, I1, 486, <<>>, <<"one">>),
    expect_ack(S1),
    mod_asip_test_lib:respond_tag(S2, I2, 180, <<>>, <<"two">>),
    ?assertMatch({<<"session-info">>, _}, next_jingle(Dev)),
    Ok = mod_asip_test_lib:respond_tag(S2, I2, 200, fixture("freeswitch-1.11-answer.sdp"), <<"two">>),
    expect_ack(S2),
    ?assertMatch({<<"session-accept">>, _}, next_jingle(Dev)),
    ?assertMatch({<<"transport-info">>, _}, next_jingle(Dev)),
    send(S2, in_dialog(S2, I2, Ok, <<"BYE">>, 5, [], <<>>)),
    ?assertMatch(#sip{status = 200}, recv(S2)),
    expect_end(Dev, Sid, <<"success">>, <<"success">>),
    %% both answer: the second is ACKed and BYEd
    Sid2 = sid(),
    place_call(Dev, ?PHONE, ?NUMBER, Sid2, [cand(<<"192.0.2.10">>)]),
    J1 = recv(S1), J2 = recv(S2),
    mod_asip_test_lib:respond_tag(S1, J1, 200, fixture("freeswitch-1.11-answer.sdp"), <<"one">>),
    expect_ack(S1),
    mod_asip_test_lib:respond_tag(S2, J2, 200, fixture("freeswitch-1.11-answer.sdp"), <<"two">>),
    expect_ack(S2),
    #sip{method = <<"BYE">>} = recv(S2),
    ?assertMatch({<<"session-accept">>, _}, next_jingle(Dev)),
    ?assertMatch({<<"transport-info">>, _}, next_jingle(Dev)),
    ?assertMatch(#iq{type = result},
		 iq(?PHONE, <<?NUMBER_JID/binary, "/sip">>, jingle_el(<<"session-terminate">>, Sid2, []))),
    #sip{method = <<"BYE">>} = recv(S1),
    %% both fail: the best answer (a 6xx before the lowest)
    Sid3 = sid(),
    place_call(Dev, ?PHONE, ?NUMBER, Sid3, [cand(<<"192.0.2.10">>)]),
    K1 = recv(S1), K2 = recv(S2),
    mod_asip_test_lib:respond_tag(S1, K1, 480, <<>>, <<"one">>),
    expect_ack(S1),
    mod_asip_test_lib:respond_tag(S2, K2, 603, <<>>, <<"two">>),
    expect_ack(S2),
    expect_end(Dev, Sid3, <<"decline">>, <<"success">>),
    %% one binding's connection gone before its answer
    Sid4 = sid(),
    place_call(Dev, ?PHONE, ?NUMBER, Sid4, [cand(<<"192.0.2.10">>)]),
    L1 = recv(S1), _ = recv(S2),
    gen_tcp:close(S2),
    timer:sleep(200),
    mod_asip_test_lib:respond_tag(S1, L1, 486, <<>>, <<"one">>),
    expect_ack(S1),
    expect_end(Dev, Sid4, <<"busy">>, <<"success">>),
    stop_device(Dev),
    gen_tcp:close(S1).

out_in_dialog() ->
    S = pbx(),
    Dev = device(?PHONE),
    Sid = sid(),
    {Invite, Ok} = out_active(S, Dev, Sid),
    %% our INVITE claims no session timer: a PBX running one refreshes
    ?assertEqual([], esip:get_hdrs('supported', Invite#sip.hdrs)),
    Ours = Invite#sip.body,
    %% our answers to the PBX's offers: the device took the passive role
    %% (FreeSWITCH answered active), and keeps it
    Passive = binary:replace(Ours, <<"a=setup:actpass">>, <<"a=setup:passive">>),
    ?assertNotEqual(Ours, Passive),
    Answer = fixture("freeswitch-1.11-answer.sdp"),
    Req = fun(Method, CSeq, Hdrs, Body) ->
		  send(S, in_dialog(S, Invite, Ok, Method, CSeq, Hdrs, Body)),
		  recv(S)
	  end,
    %% a re-INVITE (a session refresh): our description again, the timer taken
    #sip{status = 200, body = Re, hdrs = ReHdrs} =
	Req(<<"INVITE">>, 10, [{'session-expires', {1800, []}}, {'supported', [<<"timer">>]},
			       {'content-type', {<<"application/sdp">>, []}}], Answer),
    ?assertEqual(Passive, Re),
    ?assertEqual(nomatch, binary:match(Re, <<"actpass">>)),
    ?assertMatch({1800, _}, esip:get_hdr('session-expires', ReHdrs)),
    ack_reinvite(S, Invite, Ok, 10),
    ?assertMatch(#sip{status = 200, body = <<>>}, Req(<<"UPDATE">>, 11, [], <<>>)),
    ?assertMatch(#sip{status = 200, body = Passive},
		 Req(<<"UPDATE">>, 12, [{'content-type', {<<"application/sdp">>, []}}], Answer)),
    Restart = binary:replace(Answer, <<"a=ice-ufrag:pcOGfpFQbsfwgqL3">>, <<"a=ice-ufrag:other">>),
    ?assertMatch(#sip{status = 488}, Req(<<"UPDATE">>, 13, [{'content-type', {<<"application/sdp">>, []}}], Restart)),
    ?assertMatch(#sip{status = 200}, Req(<<"INFO">>, 14, [], <<>>)),
    ?assertMatch(#sip{status = 200}, Req(<<"OPTIONS">>, 15, [], <<>>)),
    ?assertMatch(#sip{status = 501}, Req(<<"MESSAGE">>, 16, [], <<>>)),
    ?assertMatch(#sip{status = 420}, Req(<<"INFO">>, 17, [{'require', [<<"100rel">>]}], <<>>)),
    %% a request of a dialog we do not have
    {N, U, _} = esip:get_hdr('from', Invite#sip.hdrs),
    Stray = in_dialog(S, Invite, Ok, <<"BYE">>, 18, [], <<>>),
    send(S, Stray#sip{hdrs = lists:keystore('to', 1, Stray#sip.hdrs, {'to', {N, U, [{<<"tag">>, <<"nosuch">>}]}})}),
    ?assertMatch(#sip{status = 481}, recv(S)),
    %% more offers: actpass (the device keeps its role), none (ours, as an
    %% offer); refused: the PBX's role turned (the device would have to
    %% turn too), new ICE credentials, video, no SDP
    SDP = [{'content-type', {<<"application/sdp">>, []}}],
    Reinvite = fun(CSeq, Body) -> R = Req(<<"INVITE">>, CSeq, SDP, Body), ack_reinvite(S, Invite, Ok, CSeq), R end,
    Setup = fun(Role) -> binary:replace(Answer, <<"a=setup:active">>, <<"a=setup:", Role/binary>>) end,
    ?assertMatch(#sip{status = 200, body = Passive}, Reinvite(20, Setup(<<"actpass">>))),
    ?assertMatch(#sip{status = 200, body = Ours}, Reinvite(21, <<>>)),
    ?assertMatch(#sip{status = 488}, Reinvite(22, Setup(<<"passive">>))),
    ?assertMatch(#sip{status = 488}, Reinvite(23, Restart)),
    ?assertMatch(#sip{status = 488}, Reinvite(24, <<Answer/binary, "m=video 9 UDP/TLS/RTP/SAVPF 96\r\n">>)),
    ?assertMatch(#sip{status = 488}, Reinvite(25, <<"no sdp">>)),
    %% session timers: the PBX refreshes (uac, named or not); asked to
    %% refresh ourselves (uas), we answer without one
    Timer = fun(CSeq, Params) ->
		    #sip{status = 200, hdrs = H} =
			Req(<<"UPDATE">>, CSeq, [{'session-expires', {90, Params}}, {'supported', [<<"timer">>]}], <<>>),
		    {esip:get_hdr('session-expires', H), esip:get_hdrs('require', H)}
	    end,
    ?assertEqual({{90, [{<<"refresher">>, <<"uac">>}]}, [<<"timer">>]}, Timer(26, [{<<"refresher">>, <<"uac">>}])),
    ?assertEqual({{90, [{<<"refresher">>, <<"uac">>}]}, [<<"timer">>]}, Timer(27, [])),
    ?assertEqual({undefined, []}, Timer(28, [{<<"refresher">>, <<"UAS">>}])),
    %% a 200 again, but of our BYE to some branch (UDP's late duplicate):
    %% no ACK, no BYE for it
    CallID = esip:get_hdr('call-id', Invite#sip.hdrs),
    mod_asip_call:sip_response(CallID, #sip{type = response, status = 200, method = <<"BYE">>,
					    hdrs = [{'to', {<<>>, U, [{<<"tag">>, <<"another">>}]}},
						    {'call-id', CallID}, {'cseq', 9}]}, sock),
    silent(S, 200),
    %% the dialog's tags and Call-ID from a connection that is not the
    %% PBX's: 403, the call goes on; from another of the PBX's: taken
    S2 = mod_asip_test_lib:connect(),
    send(S2, in_dialog(S2, Invite, Ok, <<"BYE">>, 30, [], <<>>)),
    ?assertMatch(#sip{status = 403}, recv(S2)),
    gen_tcp:close(S2),
    ?assert(mod_asip_call:busy(jid:decode(?ANN))),
    S3 = pbx(),
    send(S3, in_dialog(S3, Invite, Ok, <<"INFO">>, 31, [], <<>>)),
    ?assertMatch(#sip{status = 200}, recv(S3)),
    gen_tcp:close(S3),
    quiet(Dev, 100),
    ?assertMatch(#iq{type = result},
		 iq(?PHONE, <<?NUMBER_JID/binary, "/sip">>, jingle_el(<<"session-terminate">>, Sid, []))),
    #sip{method = <<"BYE">>} = recv(S),
    stop_device(Dev),
    gen_tcp:close(S).

ack_reinvite(S, Invite, Ok, CSeq) ->
    A = in_dialog(S, Invite, Ok, <<"ACK">>, CSeq, [], <<>>),
    send(S, A).

out_accept_refused() ->
    S = pbx(),
    %% refused: BYE, nothing more to the device
    Dev = device(?PHONE, result),
    Sid = sid(),
    Invite = out_invite(S, Dev, Sid),
    Dev ! {mode, error},
    respond(S, Invite, 200, fixture("freeswitch-1.11-answer.sdp")),
    expect_ack(S),
    ?assertMatch({<<"session-accept">>, _}, next_jingle(Dev)),
    #sip{method = <<"BYE">>} = recv(S),
    ?assertMatch({<<"transport-info">>, _}, next_jingle(Dev)),
    quiet(Dev, 200),
    %% unanswered: BYE, and the device is told
    Dev ! {mode, result},
    Sid2 = sid(),
    Invite2 = out_invite(S, Dev, Sid2),
    Dev ! {mode, noreply},
    respond(S, Invite2, 200, fixture("freeswitch-1.11-answer.sdp")),
    expect_ack(S),
    ?assertMatch({<<"session-accept">>, _}, next_jingle(Dev)),
    ?assertMatch({<<"transport-info">>, _}, next_jingle(Dev)),
    #sip{method = <<"BYE">>} = recv(S),
    expect_end(Dev, Sid2, <<"connectivity-error">>, <<"connectivity-error">>),
    stop_device(Dev),
    gen_tcp:close(S).

out_lost() ->
    S = pbx(),
    Dev = device(?PHONE),
    Sid = sid(),
    _ = out_active(S, Dev, Sid),
    gen_tcp:close(S),
    expect_end(Dev, Sid, <<"connectivity-error">>, <<"connectivity-error">>),
    stop_device(Dev).

out_jingle_checks() ->
    S = pbx(),
    Phone = device(?PHONE),
    Laptop = device(?LAPTOP),
    Sid = sid(),
    To = <<?NUMBER_JID/binary, "/sip">>,
    send_msg(?PHONE, ?NUMBER_JID, jmi_el(<<"propose">>, Sid, [audio()])),
    {<<"ringing">>, Sid, _} = next_jmi(Phone),
    {<<"proceed">>, Sid, _} = next_jmi(Phone),
    Offer = device_jingle(<<"session-initiate">>, Sid, [cand(<<"192.0.2.10">>)]),
    %% another resource of the user's, another number, another sid
    ?assertEqual('item-not-found', err_cond(iq(?LAPTOP, To, Offer))),
    ?assertEqual('item-not-found', err_cond(iq(?PHONE, <<"+3725559999@sip.example.com/sip">>, Offer))),
    ?assertEqual('item-not-found', err_cond(iq(?PHONE, To, device_jingle(<<"session-initiate">>, <<"other">>, [])))),
    ?assertEqual('item-not-found', err_cond(iq(<<"bob@example.com/x">>, To, Offer))),
    %% no action, a sid with a control character, no <jingle/>
    ?assertEqual('bad-request', err_cond(iq(?PHONE, To, #xmlel{name = <<"jingle">>,
							       attrs = [{<<"xmlns">>, <<"urn:xmpp:jingle:1">>},
									{<<"sid">>, Sid}]}))),
    ?assertEqual('bad-request', err_cond(iq(?PHONE, To, jingle_el(<<"session-info">>, <<"a", 10, "b">>, [])))),
    ?assertEqual('bad-request', err_cond(iq(?PHONE, To, #xmlel{name = <<"other">>,
							       attrs = [{<<"xmlns">>, <<"urn:xmpp:jingle:1">>}]}))),
    %% the wrong action for the call's direction or state
    ?assertEqual('unexpected-request', err_cond(iq(?PHONE, To, device_jingle(<<"session-accept">>, Sid, [])))),
    ?assertEqual('bad-request', err_cond(iq(?PHONE, To, jingle_el(<<"content-add">>, Sid, [])))),
    %% transport-replace: acknowledged, then turned down
    ?assertMatch(#iq{type = result}, iq(?PHONE, To, jingle_el(<<"transport-replace">>, Sid, []))),
    ?assertMatch({<<"transport-reject">>, _}, next_jingle(Phone)),
    %% the offer
    ?assertMatch(#iq{type = result}, iq(?PHONE, To, Offer)),
    ?assertEqual('unexpected-request', err_cond(iq(?PHONE, To, Offer))),
    Invite = recv(S),
    %% retract or finish from another resource: nothing
    send_msg(?LAPTOP, ?NUMBER_JID, jmi_el(<<"retract">>, Sid)),
    %% JMI to another number with the sid: nothing
    send_msg(?PHONE, <<"+3725559999@sip.example.com">>, jmi_el(<<"retract">>, Sid)),
    silent(S, 200),
    respond(S, Invite, 486),
    expect_ack(S),
    expect_end(Phone, Sid, <<"busy">>, <<"success">>),
    quiet(Laptop, 100),
    stop_device(Phone), stop_device(Laptop),
    gen_tcp:close(S).

out_jmi_checks() ->
    Phone = device(?PHONE),
    Laptop = device(?LAPTOP),
    %% not a number, video
    send_msg(?PHONE, <<"nobody@sip.example.com">>, jmi_el(<<"propose">>, <<"s1">>, [audio()])),
    ?assertMatch({<<"reject">>, <<"s1">>, <<"unsupported-applications">>}, next_jmi(Phone)),
    send_msg(?PHONE, <<"1@sip.example.com">>, jmi_el(<<"propose">>, <<"s2">>, [audio()])),
    ?assertMatch({<<"reject">>, <<"s2">>, <<"unsupported-applications">>}, next_jmi(Phone)),
    Video = #xmlel{name = <<"description">>, attrs = [{<<"xmlns">>, <<"urn:xmpp:jingle:apps:rtp:1">>},
						     {<<"media">>, <<"video">>}]},
    send_msg(?PHONE, ?NUMBER_JID, jmi_el(<<"propose">>, <<"s3">>, [audio(), Video])),
    ?assertMatch({<<"reject">>, <<"s3">>, <<"unsupported-applications">>}, next_jmi(Phone)),
    %% a call; the same propose again: nothing; another: busy
    Sid = sid(),
    send_msg(?PHONE, ?NUMBER_JID, jmi_el(<<"propose">>, Sid, [audio()])),
    {<<"ringing">>, Sid, _} = next_jmi(Phone),
    {<<"proceed">>, Sid, _} = next_jmi(Phone),
    send_msg(?PHONE, ?NUMBER_JID, jmi_el(<<"propose">>, Sid, [audio()])),
    quiet(Phone, 200),
    send_msg(?LAPTOP, ?NUMBER_JID, jmi_el(<<"propose">>, <<"s4">>, [audio()])),
    ?assertMatch({<<"reject">>, <<"s4">>, <<"busy">>}, next_jmi(Laptop)),
    %% ringing, accept, proceed, reject from the device: nothing; a sid
    %% too long, no resource: nothing
    [send_msg(?PHONE, ?NUMBER_JID, jmi_el(A, Sid)) || A <- [<<"ringing">>, <<"accept">>, <<"proceed">>, <<"reject">>]],
    send_msg(?PHONE, ?NUMBER_JID, jmi_el(<<"propose">>, binary:copy(<<"x">>, 129), [audio()])),
    send_msg(?ANN, ?NUMBER_JID, jmi_el(<<"propose">>, <<"s5">>, [audio()])),
    send_msg(?PHONE, ?SIP, jmi_el(<<"propose">>, <<"s6">>, [audio()])),
    quiet(Phone, 200),
    %% retract from the device: the call ends
    send_msg(?PHONE, ?NUMBER_JID, jmi_el(<<"retract">>, Sid, [jreason(<<"cancel">>)])),
    wait_until(fun() -> not mod_asip_call:busy(jid:decode(?ANN)) end),
    stop_device(Phone), stop_device(Laptop).

out_descriptions() ->
    Dev = device(?PHONE),
    To = <<?NUMBER_JID/binary, "/sip">>,
    Start = fun() ->
		    Sid = sid(),
		    send_msg(?PHONE, ?NUMBER_JID, jmi_el(<<"propose">>, Sid, [audio()])),
		    {<<"ringing">>, Sid, _} = next_jmi(Dev),
		    {<<"proceed">>, Sid, _} = next_jmi(Dev),
		    Sid
	    end,
    %% does not convert (no content)
    S1 = Start(),
    ?assertEqual('bad-request', err_cond(iq(?PHONE, To, jingle_el(<<"session-initiate">>, S1, [])))),
    ?assertMatch({<<"finish">>, S1, <<"failed-application">>}, next_jmi(Dev)),
    %% video
    S2 = Start(),
    #xmlel{children = [Content]} = Offer = device_jingle(<<"session-initiate">>, S2, []),
    VideoContent = set_media(Content, <<"video">>),
    ?assertEqual('not-acceptable', err_cond(iq(?PHONE, To, Offer#xmlel{children = [VideoContent]}))),
    ?assertMatch({<<"finish">>, S2, <<"unsupported-applications">>}, next_jmi(Dev)),
    %% 33 payload types
    S3 = Start(),
    #xmlel{children = [C3]} = O3 = device_jingle(<<"session-initiate">>, S3, []),
    ?assertEqual('not-acceptable', err_cond(iq(?PHONE, To, O3#xmlel{children = [payload_types(C3, 33)]}))),
    ?assertMatch({<<"finish">>, S3, <<"unsupported-applications">>}, next_jmi(Dev)),
    %% over 16 KiB
    S4 = Start(),
    #xmlel{children = [C4]} = O4 = device_jingle(<<"session-initiate">>, S4, []),
    ?assertEqual('not-acceptable', err_cond(iq(?PHONE, To, O4#xmlel{children = [long_names(C4)]}))),
    ?assertMatch({<<"finish">>, S4, <<"unsupported-applications">>}, next_jmi(Dev)),
    stop_device(Dev).

set_media(#xmlel{children = Cs} = Content, Media) ->
    Content#xmlel{children = [case C of
				  #xmlel{name = <<"description">>, attrs = A} ->
				      C#xmlel{attrs = lists:keystore(<<"media">>, 1, A, {<<"media">>, Media})};
				  _ -> C
			      end || C <- Cs]}.

payload_types(#xmlel{children = Cs} = Content, N) ->
    Content#xmlel{children = [case C of
				  #xmlel{name = <<"description">>} ->
				      C#xmlel{children = [#xmlel{name = <<"payload-type">>,
								 attrs = [{<<"id">>, integer_to_binary(96 + I)},
									  {<<"name">>, <<"opus">>},
									  {<<"clockrate">>, <<"48000">>}]}
							  || I <- lists:seq(1, N)]};
				  _ -> C
			      end || C <- Cs]}.

long_names(#xmlel{children = Cs} = Content) ->
    Content#xmlel{children = [case C of
				  #xmlel{name = <<"description">>} ->
				      C#xmlel{children = [#xmlel{name = <<"payload-type">>,
								 attrs = [{<<"id">>, integer_to_binary(96 + I)},
									  {<<"name">>, binary:copy(<<"x">>, 700)},
									  {<<"clockrate">>, <<"48000">>}]}
							  || I <- lists:seq(1, 30)]};
				  _ -> C
			      end || C <- Cs]}.

%%%===================================================================
%%% in, more
%%%===================================================================
-define(CALLER, <<"+3725550000@sip.example.com/sip">>).

pai() -> [{<<"P-Asserted-Identity">>, <<"<sip:+3725550000@example.com>">>}].

%% The PBX calls ann: the INVITE, its 180, the sid every device got.
in_invite(S, Devs) ->
    Invite = invite(S, <<"ann">>, fixture("freeswitch-1.11-offer.sdp"), pai()),
    #sip{status = 180} = Ringing = recv(S),
    Sids = [begin {<<"propose">>, Sid, _} = next_jmi(D), Sid end || D <- Devs],
    {Invite, Ringing, hd(Sids)}.

%% ... and the phone takes it.
in_taken(S, Phone) ->
    {Invite, Ringing, Sid} = in_invite(S, [Phone]),
    send_msg(?PHONE, ?CALLER, jmi_el(<<"proceed">>, Sid)),
    {<<"session-initiate">>, _} = next_jingle(Phone),
    %% FreeSWITCH's offer has two candidates
    {<<"transport-info">>, _} = next_jingle(Phone),
    {<<"transport-info">>, _} = next_jingle(Phone),
    {Invite, Ringing, Sid}.

%% ... and answers it: our 200.
in_accepted(S, Phone) ->
    {Invite, Ringing, Sid} = in_taken(S, Phone),
    ?assertMatch(#iq{type = result},
		 iq(?PHONE, ?CALLER, device_jingle(<<"session-accept">>, Sid, [cand(<<"192.0.2.10">>)]))),
    #sip{status = 200} = Ok = recv(S),
    {Invite, Ringing, Sid, Ok}.

in_declined() ->
    S = pbx(),
    Phone = device(?PHONE),
    %% busy
    {_, _, Sid} = in_invite(S, [Phone]),
    send_msg(?PHONE, ?CALLER, jmi_el(<<"reject">>, Sid, [jreason(<<"busy">>)])),
    ?assertMatch(#sip{status = 486}, recv(S)),
    %% declined
    {_, _, Sid2} = in_invite(S, [Phone]),
    send_msg(?PHONE, ?CALLER, jmi_el(<<"reject">>, Sid2, [jreason(<<"decline">>)])),
    ?assertMatch(#sip{status = 603}, recv(S)),
    %% nobody answers in ring_timeout
    {_, _, Sid3} = in_invite(S, [Phone]),
    ?assertMatch(#sip{status = 480}, recv(S)),
    ?assertMatch({<<"retract">>, Sid3, <<"timeout">>}, next_jmi(Phone)),
    stop_device(Phone),
    gen_tcp:close(S).

in_cancel() ->
    S = pbx(),
    Phone = device(?PHONE),
    {Invite, _, Sid} = in_invite(S, [Phone]),
    cancel(S, Invite),
    Rs = [recv(S), recv(S)],
    ?assertEqual([200, 487], lists:sort([St || #sip{status = St} <- Rs])),
    ?assertMatch({<<"retract">>, Sid, <<"cancel">>}, next_jmi(Phone)),
    %% taken: session-terminate, finish
    {Invite2, _, Sid2} = in_taken(S, Phone),
    cancel(S, Invite2),
    Rs2 = [recv(S), recv(S)],
    ?assertEqual([200, 487], lists:sort([St || #sip{status = St} <- Rs2])),
    expect_end(Phone, Sid2, <<"cancel">>, <<"success">>),
    %% a CANCEL after the final answer: 200, the call goes on
    {Invite3, _, Sid3, Ok3} = in_accepted(S, Phone),
    cancel(S, Invite3),
    ?assertMatch(#sip{status = 200}, recv(S)),
    ack(S, Invite3, Ok3),
    send(S, mod_asip_test_lib:in_dialog_in(S, Invite3, Ok3, <<"BYE">>, 102, [], <<>>)),
    ?assertMatch(#sip{status = 200}, recv(S)),
    expect_end(Phone, Sid3, <<"success">>, <<"success">>),
    stop_device(Phone),
    gen_tcp:close(S).

in_setup_timeout() ->
    S = pbx(),
    Phone = device(?PHONE),
    {_, _, Sid} = in_taken(S, Phone),
    ?assertMatch(#sip{status = 480}, recv(S)),
    expect_end(Phone, Sid, <<"timeout">>, <<"success">>),
    stop_device(Phone),
    gen_tcp:close(S).

in_noack() ->
    S = pbx(),
    Phone = device(?PHONE),
    {_, _, Sid, Ok} = in_accepted(S, Phone),
    %% again until the ACK: 3 more, then BYE
    [?assertEqual(Ok#sip.body, (recv(S))#sip.body) || _ <- [1, 2, 3]],
    #sip{method = <<"BYE">>} = recv(S),
    expect_end(Phone, Sid, <<"connectivity-error">>, <<"connectivity-error">>),
    stop_device(Phone),
    gen_tcp:close(S).

in_hangup_before_ack() ->
    S = pbx(),
    Phone = device(?PHONE),
    %% the ACK comes: then the BYE
    {Invite, _, Sid, Ok} = in_accepted(S, Phone),
    ?assertMatch(#iq{type = result}, iq(?PHONE, ?CALLER, jingle_el(<<"session-terminate">>, Sid, []))),
    wait_until(fun() -> not mod_asip_call:busy(jid:decode(?ANN)) end),
    #sip{status = 200} = recv(S),
    ack(S, Invite, Ok),
    #sip{method = <<"BYE">>} = recv(S),
    %% no ACK: the BYE after the retransmissions
    {_, _, Sid2, _} = in_accepted(S, Phone),
    ?assertMatch(#iq{type = result}, iq(?PHONE, ?CALLER, jingle_el(<<"session-terminate">>, Sid2, []))),
    [#sip{status = 200} = recv(S) || _ <- [1, 2, 3]],
    #sip{method = <<"BYE">>} = recv(S),
    %% the PBX's BYE meanwhile
    {Invite3, _, Sid3, Ok3} = in_accepted(S, Phone),
    ?assertMatch(#iq{type = result}, iq(?PHONE, ?CALLER, jingle_el(<<"session-terminate">>, Sid3, []))),
    send(S, mod_asip_test_lib:in_dialog_in(S, Invite3, Ok3, <<"BYE">>, 102, [], <<>>)),
    wait_for_status(S, 200, <<"BYE">>),
    quiet(Phone, 200),
    stop_device(Phone),
    gen_tcp:close(S).

%% The response Status to a request Method, other messages skipped.
wait_for_status(S, Status, Method) ->
    case recv(S) of
	#sip{type = response, status = Status, method = Method} = R -> R;
	#sip{} -> wait_for_status(S, Status, Method)
    end.

in_pbx_bye() ->
    S = pbx(),
    Phone = device(?PHONE),
    %% before our answer: 200, the INVITE 487
    {Invite, Ringing, Sid} = in_invite(S, [Phone]),
    send(S, mod_asip_test_lib:in_dialog_in(S, Invite, Ringing, <<"BYE">>, 102, [], <<>>)),
    Rs = [recv(S), recv(S)],
    ?assertEqual([200, 487], lists:sort([St || #sip{status = St} <- Rs])),
    ?assertMatch({<<"retract">>, Sid, <<"cancel">>}, next_jmi(Phone)),
    %% answered
    {Invite2, _, Sid2, Ok2} = in_accepted(S, Phone),
    ack(S, Invite2, Ok2),
    send(S, mod_asip_test_lib:in_dialog_in(S, Invite2, Ok2, <<"BYE">>, 102, [], <<>>)),
    ?assertMatch(#sip{status = 200}, recv(S)),
    expect_end(Phone, Sid2, <<"success">>, <<"success">>),
    stop_device(Phone),
    gen_tcp:close(S).

in_device_hangup() ->
    S = pbx(),
    Phone = device(?PHONE),
    lists:foreach(
      fun({Reason, Status}) ->
	      {_, _, Sid} = in_taken(S, Phone),
	      ?assertMatch(#iq{type = result},
			   iq(?PHONE, ?CALLER, jingle_el(<<"session-terminate">>, Sid, [jreason(Reason)]))),
	      ?assertMatch(#sip{status = Status}, recv(S))
      end, [{<<"busy">>, 486}, {<<"decline">>, 603}, {<<"success">>, 480}]),
    %% retract after taking it
    {_, _, Sid} = in_taken(S, Phone),
    send_msg(?PHONE, ?CALLER, jmi_el(<<"retract">>, Sid)),
    ?assertMatch(#sip{status = 480}, recv(S)),
    stop_device(Phone),
    gen_tcp:close(S).

in_initiate_refused() ->
    S = pbx(),
    Phone = device(?PHONE, error),
    {_, _, _} = in_taken(S, Phone),
    ?assertMatch(#sip{status = 488}, recv(S)),
    quiet(Phone, 200),
    stop_device(Phone),
    Phone2 = device(?PHONE, noreply),
    {_, _, Sid} = in_taken(S, Phone2),
    ?assertMatch(#sip{status = 488}, recv(S)),
    expect_end(Phone2, Sid, <<"connectivity-error">>, <<"connectivity-error">>),
    stop_device(Phone2),
    gen_tcp:close(S).

in_bad_accept() ->
    S = pbx(),
    Phone = device(?PHONE),
    %% does not convert
    {_, _, Sid} = in_taken(S, Phone),
    ?assertEqual('bad-request', err_cond(iq(?PHONE, ?CALLER, jingle_el(<<"session-accept">>, Sid, [])))),
    ?assertMatch(#sip{status = 488}, recv(S)),
    expect_end(Phone, Sid, <<"failed-application">>, <<"connectivity-error">>),
    %% video
    {_, _, Sid2} = in_taken(S, Phone),
    #xmlel{children = [C]} = A = device_jingle(<<"session-accept">>, Sid2, []),
    ?assertEqual('not-acceptable', err_cond(iq(?PHONE, ?CALLER, A#xmlel{children = [set_media(C, <<"video">>)]}))),
    ?assertMatch(#sip{status = 488}, recv(S)),
    expect_end(Phone, Sid2, <<"unsupported-applications">>, <<"connectivity-error">>),
    %% too many payload types
    {_, _, Sid3} = in_taken(S, Phone),
    #xmlel{children = [C3]} = A3 = device_jingle(<<"session-accept">>, Sid3, []),
    ?assertEqual('not-acceptable', err_cond(iq(?PHONE, ?CALLER, A3#xmlel{children = [payload_types(C3, 40)]}))),
    ?assertMatch(#sip{status = 488}, recv(S)),
    expect_end(Phone, Sid3, <<"failed-application">>, <<"connectivity-error">>),
    %% no usable candidate
    {_, _, Sid4} = in_taken(S, Phone),
    ?assertMatch(#iq{type = result},
		 iq(?PHONE, ?CALLER, device_jingle(<<"session-accept">>, Sid4, [cand(<<"127.0.0.1">>)]))),
    ?assertMatch(#sip{status = 488}, recv(S)),
    expect_end(Phone, Sid4, <<"failed-application">>, <<"connectivity-error">>),
    %% a session-initiate from the callee: out of order
    {_, _, Sid5} = in_taken(S, Phone),
    ?assertEqual('unexpected-request',
		 err_cond(iq(?PHONE, ?CALLER, device_jingle(<<"session-initiate">>, Sid5, [])))),
    ?assertMatch(#sip{status = 480}, recv(S)),
    expect_end(Phone, Sid5, <<"timeout">>, <<"success">>),
    stop_device(Phone),
    gen_tcp:close(S).

in_refused() ->
    S = pbx(),
    Offer = fixture("freeswitch-1.11-offer.sdp"),
    Status = fun(_) -> (recv(S))#sip.status end,
    %% no such user; X-XMPP-To of another domain; not a JID
    invite(S, <<"nobody">>, Offer), ?assertEqual(404, Status(x)),
    invite(S, <<"pbx">>, Offer, [{<<"X-XMPP-To">>, <<"ann%40elsewhere.example">>}]), ?assertEqual(403, Status(x)),
    invite(S, <<"%ZZ">>, Offer), ?assertEqual(403, Status(x)),
    %% no SDP, video, not SDP
    invite(S, <<"ann">>, <<>>), ?assertEqual(488, Status(x)),
    invite(S, <<"ann">>, <<Offer/binary, "m=video 9 UDP/TLS/RTP/SAVPF 96\r\n">>), ?assertEqual(488, Status(x)),
    R = mod_asip_test_lib:req(S, <<"INVITE">>, <<"sip:ann@example.com">>,
			      mod_asip_test_lib:addr(<<"pbx">>, ?HOST, [{<<"tag">>, <<"t">>}]),
			      mod_asip_test_lib:addr(<<"ann">>, ?HOST), <<"ct1">>, 1, [], <<"hello">>),
    send(S, R#sip{hdrs = lists:keystore('content-type', 1, R#sip.hdrs, {'content-type', {<<"text/plain">>, []}})}),
    ?assertEqual(415, Status(x)),
    %% Require, Max-Forwards 0, no From tag
    invite(S, <<"ann">>, Offer, [{'require', [<<"100rel">>]}]), ?assertEqual(420, Status(x)),
    R2 = mod_asip_test_lib:req(S, <<"INVITE">>, <<"sip:ann@example.com">>,
			       mod_asip_test_lib:addr(<<"pbx">>, ?HOST), mod_asip_test_lib:addr(<<"ann">>, ?HOST),
			       <<"notag">>, 1, [{'content-type', {<<"application/sdp">>, []}}], Offer),
    send(S, R2), ?assertEqual(400, Status(x)),
    R2b = invite_req(S, Offer),
    send(S, R2b#sip{hdrs = lists:keystore('max-forwards', 1, R2b#sip.hdrs, {'max-forwards', 0})}),
    ?assertEqual(483, Status(x)),
    %% not from the PBX's account; from a connection it did not register
    R3 = invite_req(S, Offer),
    send(S, R3#sip{hdrs = lists:keystore('from', 1, R3#sip.hdrs,
					  {'from', mod_asip_test_lib:addr(<<"bob">>, ?HOST, [{<<"tag">>, <<"b">>}])})}),
    ?assertEqual(403, Status(x)),
    S2 = mod_asip_test_lib:connect(),
    invite(S2, <<"ann">>, Offer),
    ?assertEqual(403, (recv(S2))#sip.status),
    gen_tcp:close(S2),
    %% another host's
    R4 = invite_req(S, Offer),
    send(S, R4#sip{uri = (R4#sip.uri)#uri{host = <<"elsewhere.example">>}}),
    ?assertEqual(403, Status(x)),
    %% another method, out of a dialog; a CANCEL of nothing; OPTIONS
    send(S, mod_asip_test_lib:req(S, <<"MESSAGE">>, <<"sip:ann@example.com">>,
				  mod_asip_test_lib:addr(<<"pbx">>, ?HOST, [{<<"tag">>, <<"m">>}]),
				  mod_asip_test_lib:addr(<<"ann">>, ?HOST), <<"m1">>, 1, [], <<>>)),
    ?assertEqual(501, Status(x)),
    send(S, mod_asip_test_lib:req(S, <<"OPTIONS">>, <<"sip:example.com">>,
				  mod_asip_test_lib:addr(<<"pbx">>, ?HOST, [{<<"tag">>, <<"o">>}]),
				  mod_asip_test_lib:addr(<<"pbx">>, ?HOST), <<"o1">>, 1, [], <<>>)),
    ?assertEqual(200, Status(x)),
    %% busy: ann has a call
    Phone = device(?PHONE),
    {Invite, _, Sid} = in_invite(S, [Phone]),
    invite(S, <<"ann">>, Offer), ?assertEqual(486, Status(x)),
    %% the same Call-ID again on a new branch: a loop
    send(S, Invite#sip{hdrs = lists:keystore('via', 1, Invite#sip.hdrs,
					     {'via', [#via{transport = <<"TCP">>, host = <<"127.0.0.1">>,
							   port = mod_asip_test_lib:local_port(S),
							   params = [{<<"branch">>, <<"z9hG4bKloop">>}]}]})}),
    ?assertEqual(482, Status(x)),
    send_msg(?PHONE, ?CALLER, jmi_el(<<"reject">>, Sid)),
    ?assertEqual(603, Status(x)),
    %% X-XMPP-To names the callee (the bare JID, or the user); an
    %% anonymous caller is unknown
    invite(S, <<"pbx">>, Offer, [{<<"X-XMPP-To">>, <<"ann%40example.com">>}]),
    #sip{status = 180} = recv(S),
    #message{from = From} = next(Phone),
    ?assertEqual(<<"unknown@sip.example.com/sip">>, jid:encode(From)),
    ?assertEqual(480, Status(x)),
    _ = next(Phone),
    stop_device(Phone),
    gen_tcp:close(S).

in_in_dialog() ->
    S = pbx(),
    Phone = device(?PHONE),
    {Invite, Ringing, Sid} = in_taken(S, Phone),
    Req = fun(Resp, Method, CSeq, Hdrs, Body) ->
		  send(S, mod_asip_test_lib:in_dialog_in(S, Invite, Resp, Method, CSeq, Hdrs, Body)),
		  wait_for_status_any(S, Method)
	  end,
    %% early: a re-INVITE is 491; so is an UPDATE's offer before our
    %% answer (RFC 3311 5.2)
    ?assertMatch(#sip{status = 491}, Req(Ringing, <<"INVITE">>, 102, [], <<>>)),
    ?assertMatch(#sip{status = 491}, Req(Ringing, <<"UPDATE">>, 103, [{'content-type', {<<"application/sdp">>, []}}],
					 fixture("freeswitch-1.11-offer.sdp"))),
    ?assertMatch(#iq{type = result},
		 iq(?PHONE, ?CALLER, device_jingle(<<"session-accept">>, Sid, [cand(<<"192.0.2.10">>)]))),
    #sip{status = 200, body = Ours} = Ok = recv(S),
    %% answered, not ACKed yet: the re-INVITE is answered
    #sip{status = 200, body = Re, hdrs = ReH} = Req(Ok, <<"INVITE">>, 104, [{'session-expires', {600, []}},
									    {'supported', [<<"timer">>]}], <<>>),
    ?assertEqual(Ours, Re),
    %% the PBX refreshes: refresher=uac, Require: timer
    ?assertEqual({600, [{<<"refresher">>, <<"uac">>}]}, esip:get_hdr('session-expires', ReH)),
    ?assertEqual([<<"timer">>], esip:get_hdrs('require', ReH)),
    ack(S, Invite, Ok),
    %% the PBX's offer again (its credentials, its media): our answer as
    %% it is; with new credentials: 488
    Offer = fixture("freeswitch-1.11-offer.sdp"),
    SDP = [{'content-type', {<<"application/sdp">>, []}}],
    ?assertMatch(#sip{status = 200, body = Ours}, Req(Ok, <<"UPDATE">>, 105, SDP, Offer)),
    ?assertMatch(#sip{status = 488},
		 Req(Ok, <<"UPDATE">>, 106, SDP, binary:replace(Offer, <<"zcXrjxvdCnJRnhOE">>, <<"other">>))),
    %% asked to refresh ourselves: no timer in our answer
    #sip{status = 200, hdrs = UasH} =
	Req(Ok, <<"UPDATE">>, 107, [{'session-expires', {600, [{<<"refresher">>, <<"uas">>}]}},
				    {'supported', [<<"timer">>]}], <<>>),
    ?assertEqual(undefined, esip:get_hdr('session-expires', UasH)),
    ?assertMatch(#sip{status = 200}, Req(Ok, <<"INFO">>, 108, [], <<>>)),
    ?assertMatch(#sip{status = 501}, Req(Ok, <<"NOTIFY">>, 109, [], <<>>)),
    ?assertMatch(#iq{type = result}, iq(?PHONE, ?CALLER, jingle_el(<<"session-terminate">>, Sid, []))),
    #sip{method = <<"BYE">>} = recv(S),
    stop_device(Phone),
    gen_tcp:close(S).

wait_for_status_any(S, Method) ->
    case recv(S) of
	#sip{type = response, method = Method} = R -> R;
	#sip{} -> wait_for_status_any(S, Method)
    end.

in_lost() ->
    S = pbx(),
    Phone = device(?PHONE),
    {_, _, Sid} = in_invite(S, [Phone]),
    gen_tcp:close(S),
    ?assertMatch({<<"retract">>, Sid, <<"cancel">>}, next_jmi(Phone)),
    S2 = pbx(),
    {_, _, Sid2, _} = in_accepted(S2, Phone),
    gen_tcp:close(S2),
    expect_end(Phone, Sid2, <<"connectivity-error">>, <<"connectivity-error">>),
    stop_device(Phone).

module_stop() ->
    S = pbx(),
    Phone = device(?PHONE),
    Bob = device(<<"bob@example.com/desk">>),
    %% ann rings; bob calls out
    {_, _, Sid} = in_invite(S, [Phone]),
    BSid = sid(),
    send_msg(<<"bob@example.com/desk">>, ?NUMBER_JID, jmi_el(<<"propose">>, BSid, [audio()])),
    {<<"ringing">>, BSid, _} = next_jmi(Bob),
    {<<"proceed">>, BSid, _} = next_jmi(Bob),
    ok = gen_mod:stop_module(?HOST, mod_asip),
    ?assertMatch(#sip{status = 480}, recv(S)),
    ?assertMatch({<<"retract">>, Sid, <<"cancel">>}, next_jmi(Phone)),
    ?assertMatch({<<"finish">>, BSid, <<"connectivity-error">>}, next_jmi(Bob)),
    {ok, _} = gen_mod:start_module(?HOST, mod_asip),
    stop_device(Phone), stop_device(Bob),
    gen_tcp:close(S).

%%%===================================================================
%%% odd paths
%%%===================================================================
fake_req(Method) ->
    #sip{type = request, method = Method, uri = esip:decode_uri(<<"sip:x@example.com">>),
	 hdrs = [{'via', [#via{transport = <<"TCP">>, host = <<"127.0.0.1">>, port = 1,
			       params = [{<<"branch">>, <<"z9hG4bKfake">>}]}]},
		 {'from', mod_asip_test_lib:addr(<<"pbx">>, ?HOST, [{<<"tag">>, <<"f">>}])},
		 {'to', mod_asip_test_lib:addr(<<"x">>, ?HOST, [{<<"tag">>, <<"t">>}])},
		 {'call-id', <<"fake">>}, {'cseq', 1}]}.

odd_paths() ->
    %% a call whose process is gone between its lookup and the call
    Dead = spawn(fun() -> ok end),
    wait_until(fun() -> not is_process_alive(Dead) end),
    Key = {<<"zed">>, ?HOST},
    ets:insert(mod_asip_calls, {Key, Dead, <<"s1">>}),
    Zed = jid:decode(<<"zed@example.com/r">>),
    IQ = #iq{type = set, id = <<"i">>, from = Zed, to = jid:decode(<<"123@sip.example.com/sip">>),
	     sub_els = [jingle_el(<<"session-info">>, <<"s1">>, [])]},
    ok = mod_asip_call:jingle(Zed, <<"s1">>, Zed, <<"123">>, IQ, hd(IQ#iq.sub_els)),
    ets:delete(mod_asip_calls, Key),
    ok = mod_asip_call:tu_in(fake_req(<<"CANCEL">>), sock, trid, Dead),
    ?assertMatch(#sip{status = 481}, mod_asip_call:tu_dialog(fake_req(<<"BYE">>), sock, trid, Dead)),
    ok = mod_asip_call:tu_dialog({error, closed}, sock, trid, Dead),
    %% JMI and responses of no call; another host's call at a stop
    ok = mod_asip_call:jmi(Zed, <<"nosuch">>, Zed, <<"123">>, <<"retract">>, jmi_el(<<"retract">>, <<"x">>)),
    ok = mod_asip_call:sip_response(<<"nosuch">>, #sip{type = response, status = 200}, sock),
    Other = {{<<"x">>, <<"other.example">>}, self(), <<"s">>},
    ets:insert(mod_asip_calls, Other),
    mod_asip_call:stop_host(?HOST),
    ets:delete_object(mod_asip_calls, Other),
    %% events a call in proceeded does not expect: nothing changes
    Dev = device(?PHONE),
    Sid = sid(),
    send_msg(?PHONE, ?NUMBER_JID, jmi_el(<<"propose">>, Sid, [audio()])),
    {<<"ringing">>, Sid, _} = next_jmi(Dev),
    {<<"proceed">>, Sid, _} = next_jmi(Dev),
    {ok, Pid} = mod_asip_call:lookup(jid:decode(?PHONE), Sid),
    Pid ! garbage,
    Pid ! {'DOWN', make_ref(), process, self(), gone},
    gen_statem:cast(Pid, {sip_ack, fake_req(<<"ACK">>), sock}),
    mod_asip_call:tu_in({error, timeout}, sock, trid, Pid),
    ?assertEqual(ok, gen_statem:call(Pid, {sip_cancel, fake_req(<<"CANCEL">>)})),
    %% a request of the call's with no connection at all: not the PBX's
    ?assertMatch(#sip{status = 403}, gen_statem:call(Pid, {sip_request, fake_req(<<"BYE">>), sock})),
    Pid ! {sip_response, #sip{type = response, status = 180}, sock, trid},
    ?assertEqual(proceeded, element(1, sys:get_state(Pid))),
    send_msg(?PHONE, ?NUMBER_JID, jmi_el(<<"retract">>, Sid)),
    wait_until(fun() -> not is_process_alive(Pid) end),
    %% a call in closing: the device's late answers, a stray 2xx
    S = pbx(),
    Sid2 = sid(),
    Invite = out_invite(S, Dev, Sid2),
    respond(S, Invite, 180),
    {<<"session-info">>, _} = next_jingle(Dev),
    ?assertMatch(#iq{type = result}, iq(?PHONE, <<?NUMBER_JID/binary, "/sip">>, jingle_el(<<"session-terminate">>, Sid2, []))),
    #sip{method = <<"CANCEL">>} = Cancel = recv(S),
    [{_, Pid2}] = ets:lookup(mod_asip_callids, esip:get_hdr('call-id', Invite#sip.hdrs)),
    Pid2 ! {iq_reply, timeout, <<"session-accept">>},
    mod_asip_call:sip_response(esip:get_hdr('call-id', Invite#sip.hdrs), #sip{type = response, status = 183}, sock),
    ?assertEqual(closing, element(1, sys:get_state(Pid2))),
    respond(S, Cancel, 200),
    respond(S, Invite, 487),
    expect_ack(S),
    stop_device(Dev),
    gen_tcp:close(S).

out_no_contact() ->
    S = pbx(),
    Dev = device(?PHONE),
    Sid = sid(),
    Invite = out_invite(S, Dev, Sid),
    Ok = respond(S, Invite, 200, fixture("freeswitch-1.11-answer.sdp"), [no_contact]),
    %% the ACK to the INVITE's Request-URI
    #sip{method = <<"ACK">>, uri = AckURI} = expect_ack(S),
    ?assertEqual(Invite#sip.uri, AckURI),
    {<<"session-accept">>, _} = next_jingle(Dev),
    {<<"transport-info">>, _} = next_jingle(Dev),
    %% esip has no dialog (no Contact): found by Call-ID, its tags checked
    Bad = in_dialog(S, Invite, Ok, <<"INVITE">>, 3, [], <<>>),
    {N, U, _} = esip:get_hdr('to', Bad#sip.hdrs),
    send(S, Bad#sip{hdrs = lists:keystore('to', 1, Bad#sip.hdrs, {'to', {N, U, [{<<"tag">>, <<"nosuch">>}]}})}),
    ?assertMatch(#sip{status = 481}, recv(S)),
    send(S, in_dialog(S, Invite, Ok, <<"INFO">>, 4, [], <<>>)),
    ?assertMatch(#sip{status = 200}, recv(S)),
    send(S, in_dialog(S, Invite, Ok, <<"BYE">>, 5, [], <<>>)),
    ?assertMatch(#sip{status = 200}, recv(S)),
    expect_end(Dev, Sid, <<"success">>, <<"success">>),
    stop_device(Dev),
    gen_tcp:close(S).

out_esip_timeout() ->
    S = pbx(),
    Dev = device(?PHONE),
    T1 = esip:get_config_value(timer1),
    esip:set_config_value(timer1, 15),
    try
	Sid = sid(),
	_ = out_invite(S, Dev, Sid),
	%% esip's own Timer B (64*T1, under a second) before ours: 408
	expect_end(Dev, Sid, <<"timeout">>, <<"success">>)
    after
	esip:set_config_value(timer1, T1)
    end,
    stop_device(Dev),
    gen_tcp:close(S).

out_fork_bye() ->
    S1 = pbx(), S2 = pbx(),
    Dev = device(?PHONE),
    Sid = sid(),
    place_call(Dev, ?PHONE, ?NUMBER, Sid, [cand(<<"192.0.2.10">>)]),
    I1 = recv(S1), I2 = recv(S2),
    %% the second answers (no Contact, a Record-Route) while the first has
    %% not even rung
    RR = [{'record-route', [{<<>>, #uri{host = <<"192.0.2.1">>, params = [{<<"lr">>, <<>>}]}, []}]}],
    Ok = mod_asip_test_lib:respond_tag(S2, I2, 200, fixture("freeswitch-1.11-answer.sdp"), <<"two">>),
    expect_ack(S2),
    {<<"session-accept">>, _} = next_jingle(Dev),
    {<<"transport-info">>, _} = next_jingle(Dev),
    %% the PBX hangs up: the call lingers for the first branch's answer
    send(S2, in_dialog(S2, I2, Ok, <<"BYE">>, 5, [], <<>>)),
    ?assertMatch(#sip{status = 200}, recv(S2)),
    expect_end(Dev, Sid, <<"success">>, <<"success">>),
    %% the first rings now: CANCELled; a 180 of it, and its 200 anyway:
    %% ACK, BYE along its Record-Route
    mod_asip_test_lib:respond_tag(S1, I1, 180, <<>>, <<"one">>),
    #sip{method = <<"CANCEL">>} = Cancel = recv(S1),
    respond(S1, Cancel, 200),
    put(pbx_tag, {esip:get_hdr('call-id', I1#sip.hdrs), <<"one">>}),
    respond(S1, I1, 200, fixture("freeswitch-1.11-answer.sdp"), [no_contact | RR]),
    erase(pbx_tag),
    expect_ack(S1),
    #sip{method = <<"BYE">>, hdrs = ByeHdrs} = recv(S1),
    ?assertMatch([{_, #uri{host = <<"192.0.2.1">>}, _}], esip:get_hdrs('route', ByeHdrs)),
    stop_device(Dev),
    gen_tcp:close(S1), gen_tcp:close(S2).

out_odd_descriptions() ->
    S = pbx(),
    Dev = device(?PHONE),
    %% the offer's candidate again, trickled: once in the INVITE
    Sid = sid(),
    place_call(Dev, ?PHONE, ?NUMBER, Sid, [cand(<<"192.0.2.10">>)]),
    ?assertMatch(#iq{type = result}, iq(?PHONE, <<?NUMBER_JID/binary, "/sip">>,
					transport_info(Sid, [cand(<<"192.0.2.10">>)]))),
    #sip{method = <<"INVITE">>, body = Body} = Invite = recv(S),
    ?assertEqual(1, length(binary:matches(Body, <<"a=candidate:">>))),
    %% an answer that is no SDP: ACK, BYE
    respond(S, Invite, 200, <<"no sdp at all">>),
    expect_ack(S),
    #sip{method = <<"BYE">>} = recv(S),
    expect_end(Dev, Sid, <<"failed-application">>, <<"connectivity-error">>),
    %% an INVITE whose body is no SDP: 488
    Offer = <<"v=0\r\nnot an sdp\r\n">>,
    _ = invite(S, <<"ann">>, Offer),
    ?assertMatch(#sip{status = 488}, recv(S)),
    %% the PBX's offer with a candidate that cannot be one: not sent
    Bad = <<(fixture("freeswitch-1.11-offer.sdp"))/binary>>,
    Bad1 = <<Bad/binary, "a=candidate:1 1 udp\r\n">>,
    _ = invite(S, <<"ann">>, Bad1, pai()),
    #sip{status = 180} = recv(S),
    {<<"propose">>, Sid2, _} = next_jmi(Dev),
    send_msg(?PHONE, ?CALLER, jmi_el(<<"proceed">>, Sid2)),
    {<<"session-initiate">>, _} = next_jingle(Dev),
    {<<"transport-info">>, _} = next_jingle(Dev),
    {<<"transport-info">>, _} = next_jingle(Dev),
    quiet(Dev, 200),
    ?assertMatch(#sip{status = 480}, recv(S)),
    expect_end(Dev, Sid2, <<"timeout">>, <<"success">>),
    %% the device's session-terminate refused as bare errors: nothing more
    Dev ! {mode, result},
    Sid3 = sid(),
    Invite3 = out_invite(S, Dev, Sid3),
    Dev ! {mode, bare_error},
    respond(S, Invite3, 200, fixture("freeswitch-1.11-answer.sdp")),
    expect_ack(S),
    {<<"session-accept">>, _} = next_jingle(Dev),
    #sip{method = <<"BYE">>} = recv(S),
    stop_device(Dev),
    gen_tcp:close(S).

in_no_contact() ->
    S = pbx(),
    Phone = device(?PHONE),
    RR = {'record-route', [{<<>>, #uri{host = <<"192.0.2.2">>, params = [{<<"lr">>, <<>>}]}, []}]},
    R = mod_asip_test_lib:req(S, <<"INVITE">>, <<"sip:ann@example.com">>,
			      mod_asip_test_lib:addr(<<"pbx">>, ?HOST, [{<<"tag">>, <<"nc">>}]),
			      mod_asip_test_lib:addr(<<"ann">>, ?HOST), <<"nocontact">>, 7,
			      [{'content-type', {<<"application/sdp">>, []}}, RR | pai()],
			      fixture("freeswitch-1.11-offer.sdp")),
    Invite = R#sip{hdrs = lists:keydelete('contact', 1, R#sip.hdrs)},
    send(S, Invite),
    #sip{status = 180} = recv(S),
    {<<"propose">>, Sid, _} = next_jmi(Phone),
    send_msg(?PHONE, ?CALLER, jmi_el(<<"proceed">>, Sid)),
    {<<"session-initiate">>, _} = next_jingle(Phone),
    {<<"transport-info">>, _} = next_jingle(Phone),
    {<<"transport-info">>, _} = next_jingle(Phone),
    ?assertMatch(#iq{type = result},
		 iq(?PHONE, ?CALLER, device_jingle(<<"session-accept">>, Sid, [cand(<<"192.0.2.10">>)]))),
    #sip{status = 200} = Ok = recv(S),
    %% the ACK: esip has no dialog, the module finds the call by its Call-ID
    ack(S, Invite, Ok),
    silent(S, 300),
    ?assertMatch(#iq{type = result}, iq(?PHONE, ?CALLER, jingle_el(<<"session-terminate">>, Sid, []))),
    #sip{method = <<"BYE">>, uri = ByeURI, hdrs = ByeHdrs} = recv(S),
    ?assertMatch(#uri{user = <<"pbx">>, host = ?HOST}, ByeURI),
    ?assertMatch([{_, #uri{host = <<"192.0.2.2">>}, _}], esip:get_hdrs('route', ByeHdrs)),
    stop_device(Phone),
    gen_tcp:close(S).

in_more() ->
    S = pbx(),
    Phone = device(?PHONE),
    {Invite, _, Sid} = in_taken(S, Phone),
    %% the same device proceeding again: nothing
    send_msg(?PHONE, ?CALLER, jmi_el(<<"proceed">>, Sid)),
    quiet(Phone, 200),
    ?assertMatch(#iq{type = result},
		 iq(?PHONE, ?CALLER, device_jingle(<<"session-accept">>, Sid, [cand(<<"192.0.2.10">>)]))),
    #sip{status = 200} = Ok = recv(S),
    %% an ACK of another CSeq: not ours; the ACK on the INVITE's own
    %% branch (as an RFC 2543 peer sends it): taken
    A = in_dialog_ack(S, Invite, Ok),
    send(S, A#sip{hdrs = lists:keystore('cseq', 1, A#sip.hdrs, {'cseq', 999})}),
    #sip{status = 200} = recv(S),
    send(S, A#sip{hdrs = lists:keystore('via', 1, A#sip.hdrs, {'via', esip:get_hdr('via', Invite#sip.hdrs)})}),
    silent(S, 300),
    send(S, A),
    Req = fun(Method, CSeq, Hdrs, Body) ->
		  send(S, mod_asip_test_lib:in_dialog_in(S, Invite, Ok, Method, CSeq, Hdrs, Body)),
		  wait_for_status_any(S, Method)
	  end,
    %% a session timer without Supported: timer; an UPDATE that is no SDP
    #sip{status = 200, hdrs = H} = Req(<<"INVITE">>, 110, [{'session-expires', {900, []}}], <<>>),
    ?assertEqual(undefined, esip:get_hdr('session-expires', H)),
    ?assertMatch(#sip{status = 488}, Req(<<"UPDATE">>, 111, [{'content-type', {<<"application/sdp">>, []}}],
					 <<"garbage">>)),
    send(S, mod_asip_test_lib:in_dialog_in(S, Invite, Ok, <<"BYE">>, 112, [], <<>>)),
    ?assertMatch(#sip{status = 200}, wait_for_status_any(S, <<"BYE">>)),
    expect_end(Phone, Sid, <<"success">>, <<"success">>),
    stop_device(Phone),
    gen_tcp:close(S).

in_dialog_ack(S, Invite, Ok) ->
    A = mod_asip_test_lib:in_dialog_in(S, Invite, Ok, <<"ACK">>, esip:get_hdr('cseq', Invite#sip.hdrs), [], <<>>),
    A#sip{method = <<"ACK">>}.

in_closing_lost() ->
    S = pbx(),
    Phone = device(?PHONE),
    {_, _, Sid, _} = in_accepted(S, Phone),
    ?assertMatch(#iq{type = result}, iq(?PHONE, ?CALLER, jingle_el(<<"session-terminate">>, Sid, []))),
    #sip{status = 200} = recv(S),
    gen_tcp:close(S),
    quiet(Phone, 300),
    stop_device(Phone).

transports() ->
    %% TLS: the Via and the Contact of the INVITE say so, and name the host
    %% and the listener's port (what the PBX dialled), never the socket's
    %% address
    S = mod_asip_test_lib:pbx(mod_asip_test_lib:connect_tls(15061)),
    Dev = device(?PHONE),
    Sid = sid(),
    #sip{method = <<"INVITE">>, hdrs = H} = Invite = out_invite(S, Dev, Sid),
    ?assertMatch([#via{transport = <<"TLS">>, host = ?HOST, port = 15061} | _], esip:get_hdr('via', H)),
    [{_, #uri{user = <<"ann">>, host = ?HOST, port = 15061, params = CP}, _}] = esip:get_hdr('contact', H),
    ?assertEqual(<<"tls">>, esip:get_param(<<"transport">>, CP)),
    respond(S, Invite, 486),
    expect_ack(S),
    expect_end(Dev, Sid, <<"busy">>, <<"success">>),
    mod_asip_test_lib:close(S),
    %% IPv6: the host's name, no address (esip parses no IPv6 literal)
    S6 = mod_asip_test_lib:pbx(mod_asip_test_lib:connect_to({0,0,0,0,0,0,0,1}, 15062)),
    Sid6 = sid(),
    #sip{hdrs = H6} = Invite6 = out_invite(S6, Dev, Sid6),
    ?assertMatch([#via{host = ?HOST, port = 15062} | _], esip:get_hdr('via', H6)),
    ?assertNotEqual(nomatch, binary:match(iolist_to_binary(esip:encode(Invite6)),
					  <<"Contact: <sip:ann@example.com:15062;transport=tcp>">>)),
    respond(S6, Invite6, 486),
    expect_ack(S6),
    expect_end(Dev, Sid6, <<"busy">>, <<"success">>),
    gen_tcp:close(S6),
    %% the contact option: its host, port and transport (its user dropped)
    %% in the Via and the Contact, whatever the connection
    Opts = gen_mod:get_module_opts(?HOST, mod_asip),
    true = ets:update_element(ejabberd_modules, {mod_asip, ?HOST},
			      {3, Opts#{contact => esip:decode_uri(<<"sip:x@chat.example:5070;transport=tls">>)}}),
    try
	SC = mod_asip_test_lib:pbx(mod_asip_test_lib:connect_tls(15061)),
	SidC = sid(),
	#sip{hdrs = HC} = InviteC = out_invite(SC, Dev, SidC),
	?assertMatch([#via{transport = <<"TLS">>, host = <<"chat.example">>, port = 5070} | _], esip:get_hdr('via', HC)),
	?assertNotEqual(nomatch, binary:match(iolist_to_binary(esip:encode(InviteC)),
					      <<"Contact: <sip:ann@chat.example:5070;transport=tls>">>)),
	respond(SC, InviteC, 486),
	expect_ack(SC),
	expect_end(Dev, SidC, <<"busy">>, <<"success">>),
	mod_asip_test_lib:close(SC)
    after
	true = ets:update_element(ejabberd_modules, {mod_asip, ?HOST}, {3, Opts})
    end,
    stop_device(Dev).

%% In-dialog requests carry the dialog's Call-ID and tags, which esip
%% matches whoever sends them: the call takes them only from the PBX's
%% connections (its own, or another the PBX registered over).
in_strangers() ->
    S = pbx(),
    Phone = device(?PHONE),
    {Invite, Ringing, Sid} = in_taken(S, Phone),
    S2 = mod_asip_test_lib:connect(),
    %% a BYE or an UPDATE of the early dialog: 403
    send(S2, mod_asip_test_lib:in_dialog_in(S2, Invite, Ringing, <<"BYE">>, 102, [], <<>>)),
    ?assertMatch(#sip{status = 403}, recv(S2)),
    send(S2, mod_asip_test_lib:in_dialog_in(S2, Invite, Ringing, <<"INFO">>, 103, [], <<>>)),
    ?assertMatch(#sip{status = 403}, recv(S2)),
    silent(S, 200),
    quiet(Phone, 100),
    ?assertMatch(#iq{type = result},
                 iq(?PHONE, ?CALLER, device_jingle(<<"session-accept">>, Sid, [cand(<<"192.0.2.10">>)]))),
    #sip{status = 200} = Ok = recv(S),
    %% its ACK from the stranger: not taken, our 200 goes on; the PBX's is
    send(S2, (in_dialog_ack(S2, Invite, Ok))),
    ?assertMatch(#sip{status = 200}, recv(S)),
    ack(S, Invite, Ok),
    wait_until(fun() -> {ok, P} = mod_asip_call:lookup(jid:decode(?PHONE), Sid),
                        element(1, sys:get_state(P)) == active end),
    %% the BYE of the answered call from the stranger: 403, the call goes on
    send(S2, mod_asip_test_lib:in_dialog_in(S2, Invite, Ok, <<"BYE">>, 104, [], <<>>)),
    ?assertMatch(#sip{status = 403}, recv(S2)),
    ?assert(mod_asip_call:busy(jid:decode(?ANN))),
    quiet(Phone, 100),
    gen_tcp:close(S2),
    send(S, mod_asip_test_lib:in_dialog_in(S, Invite, Ok, <<"BYE">>, 105, [], <<>>)),
    wait_for_status(S, 200, <<"BYE">>),
    expect_end(Phone, Sid, <<"success">>, <<"success">>),
    stop_device(Phone),
    gen_tcp:close(S).

%% ring_timeout (1 s here) bounds the whole wait for our final answer: a
%% device that takes the call late has what is left of it for its
%% description, not ring_timeout again.
in_ring_budget() ->
    S = pbx(),
    Phone = device(?PHONE),
    {_, _, Sid} = in_invite(S, [Phone]),
    timer:sleep(700),
    T0 = erlang:monotonic_time(millisecond),
    send_msg(?PHONE, ?CALLER, jmi_el(<<"proceed">>, Sid)),
    {<<"session-initiate">>, _} = next_jingle(Phone),
    ?assertMatch(#sip{status = 480}, recv(S)),
    ?assert(erlang:monotonic_time(millisecond) - T0 < 600),
    flush(),
    stop_device(Phone),
    gen_tcp:close(S).
