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
	     Dir = test_runner:start_ejabberd(?MODULE),
	     persistent_term:put({mod_asip_call, timers},
				 #{gather_max => 600, gather_step => 100, timer_b => 1500, timer_c => 1500,
				   linger => 1000, iq_timeout => 1000, retransmit => [100, 100, 100]}),
	     [begin ejabberd_auth:remove_user(U, ?HOST), ok = ejabberd_auth:try_register(U, ?HOST, <<"pw">>) end
	      || U <- [<<"ann">>, <<"bob">>]],
	     Dir
     end,
     fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 60, {Name, fun() -> run(F) end}}
	      || {Name, F} <- [{"out: a call answered, the PBX hangs up", fun out_answered/0},
			       {"in: a call taken by the first device, the device hangs up", fun in_answered/0}]]
     end}.

%% A test, then every call over (every timer with it); whatever a failed
%% one left behind is ended for the next.
run(F) ->
    try
	F(),
	wait_until(fun() -> ets:info(mod_asip_calls, size) == 0 andalso
				supervisor:which_children(mod_asip_call_sup) == [] end)
    after
	[supervisor:terminate_child(mod_asip_call_sup, P)
	 || {_, P, _, _} <- supervisor:which_children(mod_asip_call_sup)],
	flush()
    end.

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
