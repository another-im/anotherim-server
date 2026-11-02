%%%----------------------------------------------------------------------
%%% mod_asip_call: one call between a user's device and the PBX, either
%%% way: an XEP-0353 Jingle Message Initiation and an XEP-0166 Jingle
%%% session (XEP-0167 RTP audio, XEP-0176 ICE-UDP, XEP-0320 DTLS) with the
%%% device, from and to the number's full JID <number>@sip.<vhost>/sip, and
%%% one SIP dialog with the PBX, carried by esip. The descriptions are the
%%% device's and the PBX's own, converted by mod_asip_jingle and touched up
%%% by mod_asip_sdp; the media flows between the two, never through here.
%%%
%%% A port of tackysip's component/calls.tcl (v0.2.0, the behavioural
%%% specification) with the SIP user agent of its sip.tcl that esip does
%%% not do itself (Timer C, the 2xx retransmission, CANCEL after the first
%%% provisional, ACK and BYE of a 2xx that comes too late):
%%%
%%% The user calls (out: XMPP -> SIP):
%%%   device <propose/> to <number>@D   -> <ringing/>, then <proceed/> at once
%%%   device session-initiate (offer)   -> result; its candidates collected
%%%                                        for gather_ms (and up to 5 s for a
%%%                                        first one), then INVITE with them
%%%                                        written in, to every binding of
%%%                                        the PBX
%%%   180/183                           -> session-info <ringing/>, once
%%%   200 (answer)                      -> ACK; session-accept without the
%%%                                        candidates, then each as transport-info
%%%   >= 300                            -> session-terminate (busy, decline,
%%%                                        timeout, cancel, general-error)
%%%   no session-initiate in ring_timeout -> <finish/> (timeout)
%%%   no provisional in 32 s            -> timeout (Timer B); 185 s after
%%%                                        one, CANCEL (Timer C)
%%% The PBX calls (in: SIP -> XMPP):
%%%   INVITE                            -> <propose/> to the user's bare JID
%%%                                        from <number>@D/sip; 180
%%%   the first device's <proceed/>     -> session-initiate (the offer without
%%%                                        its candidates), then the candidates
%%%                                        as transport-info; a later device
%%%                                        is sent <retract/>
%%%   device <reject/>                  -> 486 (busy) or 603
%%%   device session-accept (answer)    -> result; candidates collected for
%%%                                        gather_ms; 200 with them written
%%%                                        in, again until the ACK (0.5 s,
%%%                                        doubling, 31.5 s in all, then BYE)
%%%   no answer in ring_timeout         -> <retract/>, 480
%%%   no session-accept in the rest of  -> session-terminate (timeout), 480
%%%   ring_timeout
%%%   CANCEL                            -> <retract/> (or session-terminate), 487
%%% Both: the device's session-terminate is CANCEL or BYE (or a final
%%% answer to an inbound INVITE not answered yet); the PBX's BYE is
%%% session-terminate and <finish/>. One call per user at a time: a second
%%% is busy either way. Audio only: video is refused (unsupported-
%%% applications, 488).
%%%
%%% States: proposed (in: ringing the devices), proceeded (a device took
%%% the call or placed it; its description awaited), gathering (its
%%% candidates collected), inviting (out: the INVITE out), answered (in:
%%% our 200 out, its ACK awaited), active, and closing (the user's side
%%% is done; what the SIP side still needs: the final answer to our
%%% CANCEL, the ACK to our 2xx before a BYE). Every timer is one of the
%%% statem's own timeouts, so no exit path can leave one behind.
%%%----------------------------------------------------------------------
-module(mod_asip_call).
-behaviour(gen_statem).

%% API
-export([start_link/1, start_out/5, start_in/6, jingle/6, jmi/6,
	 sip_response/3, sip_request/4, lookup/2, busy/1, stop_host/1, timers/0]).
%% esip transaction users
-export([tu_out/4, tu_in/4, tu_dialog/4]).
%% supervisor
-export([start_sup/0, init/1]).
%% gen_statem
-export([callback_mode/0, handle_event/4, terminate/3, code_change/4]).

-include("logger.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include_lib("esip/include/esip.hrl").

-define(SUP, mod_asip_call_sup).
-define(CALLS, mod_asip_calls).	% {{LUser, LServer}, Pid, Sid}: one call per user
-define(CALLIDS, mod_asip_callids).	% {CallID, Pid}

-define(NS_JMI, <<"urn:xmpp:jingle-message:0">>).
-define(NS_JINGLE, <<"urn:xmpp:jingle:1">>).
-define(NS_RTP, <<"urn:xmpp:jingle:apps:rtp:1">>).
-define(NS_INFO, <<"urn:xmpp:jingle:apps:rtp:info:1">>).
-define(NS_ICE, <<"urn:xmpp:jingle:transports:ice-udp:1">>).
-define(NS_GROUPING, <<"urn:xmpp:jingle:apps:grouping:0">>).

-define(RESOURCE, <<"sip">>).
-define(ALLOW, [<<"INVITE">>, <<"ACK">>, <<"CANCEL">>, <<"BYE">>, <<"OPTIONS">>,
		<<"INFO">>, <<"UPDATE">>]).
%% The most candidates of a device's taken into one description, the
%% largest description passed to the PBX, the most payload types in it.
-define(MAX_CANDS, 32).
-define(MAX_SDP, 16384).
-define(MAX_PAYLOADS, 32).

-record(data, {host :: binary(),
	       service :: binary(),
	       dir :: out | in,
	       user :: jid:jid(),
	       ukey :: {binary(), binary()},
	       peer :: binary(),
	       sid :: binary(),
	       device :: jid:jid() | undefined,
	       jingle = false :: boolean(),
	       mid = <<>> :: binary(),
	       sdp,
	       cands = [] :: [binary()],
	       waited = 0 :: non_neg_integer(),
	       rang = false :: boolean(),
	       forgotten = false :: boolean(),
	       t :: map(),
	       %% SIP
	       callid :: binary() | undefined,
	       sock :: #sip_socket{} | undefined,
	       mons = #{} :: #{reference() => term()},
	       ltag :: binary() | undefined,
	       rtag = <<>> :: binary(),
	       local :: tuple() | undefined,
	       remote :: tuple() | undefined,
	       target :: #uri{} | undefined,
	       routes = [] :: [#uri{}],
	       lcseq = 1 :: non_neg_integer(),
	       dialog :: #dialog_id{} | undefined,
	       local_sdp = <<>> :: binary(),
	       remote_sdp = <<>> :: binary(),
	       %% out
	       invite :: #sip{} | undefined,
	       branches = #{} :: #{term() => #sip_socket{}},
	       failures = [] :: [#sip{}],
	       provisional = false :: boolean(),
	       cancel = false :: boolean(),
	       winner :: {binary(), binary()} | undefined,
	       ack :: #sip{} | undefined,
	       %% in
	       req :: #sip{} | undefined,
	       trid,
	       final = 0 :: non_neg_integer(),
	       ring_end = 0 :: integer(),
	       resp2xx :: #sip{} | undefined,
	       acked = false :: boolean(),
	       bye_wanted = false :: boolean()}).

%%%===================================================================
%%% API
%%%===================================================================

%% The timers, ms: tackysip's constants. The suites shorten them through
%% the persistent term {mod_asip_call, timers}.
timers() ->
    maps:merge(#{gather_max => 5000, gather_step => 250, timer_b => 32000,
		 timer_c => 185000, linger => 32000, iq_timeout => 30000,
		 retransmit => [500, 1000, 2000, 4000, 8000, 16000]},
	       persistent_term:get({?MODULE, timers}, #{})).

start_sup() ->
    supervisor:start_link({local, ?SUP}, ?MODULE, sup).

start_link(Args) ->
    gen_statem:start_link(?MODULE, Args, []).

%% The user's device From proposes a call to Number with Sid: {ok, Pid},
%% or {error, busy} when the user has a call already.
start_out(Host, User, Number, Sid, From) ->
    start({out, Host, jid:remove_resource(User), Number, Sid, From}).

%% The PBX's INVITE for Callee (a bare JID) from Caller (a number or
%% unknown): {ok, TU} for esip, or {error, Status}.
start_in(Host, Req, Sock, TrID, Callee, Caller) ->
    case start({in, Host, Req, Sock, TrID, Callee, Caller}) of
	{ok, Pid} -> {ok, {?MODULE, tu_in, [Pid]}};
	{error, _} = Err -> Err
    end.

start(Args) ->
    case supervisor:start_child(?SUP, [Args]) of
	{ok, Pid} -> {ok, Pid};
	{error, {shutdown, Why}} -> {error, Why}
    end.

%% The call of the user's (a bare or full JID) with that sid.
lookup(User, Sid) ->
    case ets:lookup(?CALLS, ukey(User)) of
	[{_, Pid, Sid}] -> {ok, Pid};
	_ -> none
    end.

busy(User) ->
    ets:member(?CALLS, ukey(User)).

%% An iq set of urn:xmpp:jingle:1 from From (allowed already) to Number's
%% JID: answered here or by the call (ok).
jingle(User, Sid, From, Number, IQ, El) ->
    case lookup(User, Sid) of
	{ok, Pid} ->
	    try gen_statem:call(Pid, {jingle, From, Number, IQ, El}, 5000)
	    catch exit:_ -> unknown_session(IQ)
	    end;
	none ->
	    unknown_session(IQ)
    end.

unknown_session(IQ) ->
    Err = xmpp:err_item_not_found(),
    ejabberd_router:route(
      xmpp:make_error(IQ, Err#stanza_error{sub_els = [#jingle_error{reason = 'unknown-session'}]})).

%% A JMI action (proceed, reject, retract, finish) of From's to Number.
jmi(User, Sid, From, Number, Action, El) ->
    case lookup(User, Sid) of
	{ok, Pid} -> gen_statem:cast(Pid, {jmi, Action, From, Number, El});
	none -> ok
    end.

%% A response no transaction took (a 2xx again after the INVITE's
%% transaction ended): to its call, if any.
sip_response(CallID, Resp, Sock) ->
    case ets:lookup(?CALLIDS, CallID) of
	[{_, Pid}] -> Pid ! {sip_response, Resp, Sock, stray};
	[] -> ok
    end.

%% A request within a dialog esip does not know (not opened, or closed):
%% the call's answer, else 481.
sip_request(CallID, Req, Sock, TrID) ->
    case ets:lookup(?CALLIDS, CallID) of
	[{_, Pid}] -> tu_dialog(Req, Sock, TrID, Pid);
	[] -> esip:make_response(Req, #sip{type = response, status = 481}, esip:make_tag())
    end.

%% The module stops at Host: its calls end.
stop_host(Host) ->
    lists:foreach(
      fun({{_, S}, Pid, _}) when S == Host -> supervisor:terminate_child(?SUP, Pid);
	 (_) -> ok
      end, ets:tab2list(?CALLS)).

%%% esip's transaction users

%% Our INVITE's client transactions: every response, or {error, _}.
tu_out(Resp, Sock, TrID, Pid) ->
    Pid ! {sip_response, Resp, Sock, TrID},
    ok.

%% The inbound INVITE's server transaction: a CANCEL (its answer is the
%% INVITE's final one, 487), an ACK of the same branch, or {error, _}.
%% (esip gives both the INVITE's connection: it matches them by the
%% INVITE's branch, which only who saw the INVITE knows.) Every request
%% of the PBX's within the dialog comes with the connection it came on:
%% the call takes it only from the PBX (from_pbx/2).
tu_in(#sip{type = request, method = <<"CANCEL">>} = Req, _Sock, _TrID, Pid) ->
    try gen_statem:call(Pid, {sip_cancel, Req}, 5000)
    catch exit:_ -> ok
    end;
tu_in(#sip{type = request, method = <<"ACK">>} = Req, Sock, _TrID, Pid) ->
    gen_statem:cast(Pid, {sip_ack, Req, Sock});
tu_in(Other, _Sock, _TrID, Pid) ->
    gen_statem:cast(Pid, {sip_error, Other}).

%% A request within the call's dialog: the ACK of our 2xx (no
%% transaction), or one answered by the call.
tu_dialog(#sip{type = request, method = <<"ACK">>} = Req, Sock, _TrID, Pid) ->
    gen_statem:cast(Pid, {sip_ack, Req, Sock});
tu_dialog(#sip{type = request} = Req, Sock, _TrID, Pid) ->
    try gen_statem:call(Pid, {sip_request, Req, Sock}, 5000)
    catch exit:_ -> esip:make_response(Req, #sip{type = response, status = 481}, esip:make_tag())
    end;
tu_dialog(_Other, _Sock, _TrID, _Pid) ->
    ok.

%%%===================================================================
%%% gen_statem
%%%===================================================================
callback_mode() ->
    handle_event_function.

%% The supervisor of the calls (it owns the tables), and a call.
init(sup) ->
    ets:new(?CALLS, [named_table, public, set]),
    ets:new(?CALLIDS, [named_table, public, set]),
    {ok, {#{strategy => simple_one_for_one, intensity => 100, period => 1},
	  [#{id => call, start => {?MODULE, start_link, []}, restart => temporary,
	     shutdown => 5000, type => worker, modules => [?MODULE]}]}};

init({out, Host, User, Number, Sid, From}) ->
    process_flag(trap_exit, true),
    D = #data{host = Host, service = mod_asip_opt:host(Host), dir = out, user = User,
	      ukey = ukey(User), peer = Number, sid = Sid, device = From, t = timers()},
    case ets:insert_new(?CALLS, {D#data.ukey, self(), Sid}) of
	false ->
	    {stop, {shutdown, busy}};
	true ->
	    %% The device's offer is needed before anything goes to the PBX,
	    %% so the call is taken at once; the PBX's ringing comes as
	    %% session-info.
	    jmi_send(From, D, <<"ringing">>, []),
	    jmi_send(From, D, <<"proceed">>, []),
	    ?INFO_MSG("mod_asip: call ~ts: ~ts calls ~ts", [log(Sid), jid:encode(User), Number]),
	    %% A device that never sends its offer would leave the user busy
	    %% for good.
	    {ok, proceeded, D, [{state_timeout, ring_ms(Host), setup}]}
    end;
init({in, Host, Req, Sock, TrID, Callee, Caller}) ->
    process_flag(trap_exit, true),
    CallID = esip:get_hdr('call-id', Req#sip.hdrs),
    Sid = binary:encode_hex(crypto:strong_rand_bytes(12), lowercase),
    D0 = #data{host = Host, service = mod_asip_opt:host(Host), dir = in, user = Callee,
	       ukey = ukey(Callee), peer = Caller, sid = Sid, t = timers(),
	       callid = CallID, sock = Sock, req = Req, trid = TrID, ltag = tag(),
	       ring_end = erlang:monotonic_time(millisecond) + ring_ms(Host)},
    Why = case Req#sip.body of
	      <<>> -> <<"no SDP offer">>;
	      Body -> sdp_check(Body)
	  end,
    case ets:insert_new(?CALLS, {D0#data.ukey, self(), Sid}) of
	false ->
	    ?INFO_MSG("mod_asip: INVITE for ~ts: busy (486)", [jid:encode(Callee)]),
	    {stop, {shutdown, 486}};
	true when Why /= ok ->
	    ets:delete_object(?CALLS, {D0#data.ukey, self(), Sid}),
	    ?INFO_MSG("mod_asip: INVITE for ~ts refused (488): ~ts", [jid:encode(Callee), log(Why)]),
	    {stop, {shutdown, 488}};
	true ->
	    ets:insert(?CALLIDS, {CallID, self()}),
	    D1 = uas_dialog(monitor_sock(Sock, dialog, D0)),
	    jmi_send(Callee, D1, <<"propose">>, [audio]),
	    D2 = respond(180, [], <<>>, D1),
	    ?INFO_MSG("mod_asip: call ~ts: ~ts calls ~ts", [Sid, Caller, jid:encode(Callee)]),
	    {ok, proposed, D2, [{state_timeout, ring_ms(Host), ring}]}
    end.

%%% --- the device: JMI ------------------------------------------------------

handle_event(cast, {jmi, _, _, Number, _}, _, #data{peer = Peer}) when Number /= Peer ->
    keep_state_and_data;
handle_event(cast, {jmi, <<"proceed">>, From, _, _}, proposed, #data{dir = in} = D) ->
    take(From, D);
handle_event(cast, {jmi, <<"proceed">>, From, _, _}, State, #data{dir = in, device = Dev} = D)
  when State /= closing ->
    %% Another device was quicker (XEP-0353 3.2): this one is told.
    case same(From, Dev) of
	true -> ok;
	false -> jmi_send(From, D, <<"retract">>, [{reason, <<"cancel">>, <<>>}])
    end,
    keep_state_and_data;
handle_event(cast, {jmi, <<"reject">>, From, _, El}, proposed, #data{dir = in} = D) ->
    Busy = [busy || #xmlel{name = <<"reason">>} = R <- El#xmlel.children,
		    #xmlel{name = <<"busy">>} <- R#xmlel.children] /= [],
    D1 = respond(case Busy of true -> 486; false -> 603 end, [], <<>>, D),
    ?INFO_MSG("mod_asip: call ~ts: declined by ~ts", [D#data.sid, jid:encode(From)]),
    {stop, normal, forget(D1)};
handle_event(cast, {jmi, Action, From, _, El}, State, #data{device = Dev} = D)
  when (Action == <<"retract">> orelse Action == <<"finish">>), Dev /= undefined, State /= closing ->
    case same(From, Dev) of
	true -> hangup(reason_of(El), D);
	false -> keep_state_and_data
    end;
handle_event(cast, {jmi, _, _, _, _}, _, _) ->
    keep_state_and_data;

%%% --- the device: Jingle ---------------------------------------------------

handle_event({call, Caller}, {jingle, From, Number, IQ, El}, State, D) ->
    gen_statem:reply(Caller, ok),
    case D of
	#data{peer = Number, device = Dev} when Dev /= undefined, State /= closing ->
	    case same(From, Dev) of
		true -> on_jingle(fxml:get_tag_attr_s(<<"action">>, El), IQ, El, State, D);
		false -> unknown_session(IQ), keep_state_and_data
	    end;
	_ ->
	    unknown_session(IQ),
	    keep_state_and_data
    end;

%% The device's answer to our session-initiate (in) or session-accept (out).
handle_event(info, {iq_reply, #iq{type = result}, _}, _, _) ->
    keep_state_and_data;
handle_event(info, {iq_reply, _, _}, closing, _) ->
    keep_state_and_data;
handle_event(info, {iq_reply, Res, Action}, _, D) ->
    Cond = case Res of
	       timeout -> timeout;
	       #iq{} -> case xmpp:get_error(Res) of
			    #stanza_error{reason = R} -> R;
			    _ -> undefined
			end
	   end,
    ?INFO_MSG("mod_asip: call ~ts: ~ts refused: ~p", [log(D#data.sid), Action, Cond]),
    D1 = pbx_end(case D#data.dir of in -> 488; out -> 0 end, D),
    case Cond of
	timeout ->
	    %% No answer at all: the device may be waiting still, so it is told.
	    end_call('connectivity-error', <<>>, D1);
	_ ->
	    %% The device refused it: it knows the session is not there.
	    next(forget(D1))
    end;

%%% --- timers ---------------------------------------------------------------

handle_event(state_timeout, setup, proceeded, D) ->
    ?INFO_MSG("mod_asip: call ~ts: the device sent no description in time", [log(D#data.sid)]),
    D1 = case D#data.dir of
	     in -> respond(480, [], <<>>, D);
	     out -> D
	 end,
    end_call(timeout, <<>>, D1);
handle_event(state_timeout, ring, proposed, D) ->
    ?INFO_MSG("mod_asip: call ~ts: nobody answered", [D#data.sid]),
    end_call(timeout, <<>>, respond(480, [], <<>>, D));
handle_event(state_timeout, gather, gathering, #data{cands = Cands, waited = W, t = T} = D) ->
    %% A description with no candidate is refused by the PBX (FreeSWITCH:
    %% 488): when gather_ms brought none, the first one is waited for a
    %% while longer, in steps, gather_max in all.
    case Cands == [] andalso W < map_get(gather_max, T) - gather_ms(D) of
	true ->
	    Step = map_get(gather_step, T),
	    {keep_state, D#data{waited = W + Step}, [{state_timeout, Step, gather}]};
	false ->
	    gathered(D)
    end;
handle_event(state_timeout, Timer, inviting, D) when Timer == timer_b; Timer == timer_c ->
    %% Timer B: no provisional in 32 s; Timer C: ringing too long after one.
    ?INFO_MSG("mod_asip: call ~ts: SIP 408 (~ts)", [log(D#data.sid), Timer]),
    end_call(timeout, <<>>, cancel_branches(D));
handle_event(state_timeout, linger, closing, _D) ->
    {stop, normal};
handle_event({timeout, retransmit}, I, _, #data{acked = false, t = T} = D) ->
    Schedule = map_get(retransmit, T),
    esip:send(D#data.sock, D#data.resp2xx),
    case I >= length(Schedule) of
	true ->
	    %% Never ACKed (RFC 3261 13.3.1.4): the call ends with a BYE.
	    ?INFO_MSG("mod_asip: call ~ts: our 2xx was never ACKed; BYE", [D#data.sid]),
	    D1 = send_bye(D#data{acked = true}),
	    case D#data.forgotten of
		true -> {stop, normal, D1};
		false -> end_call('connectivity-error', <<"The PBX never confirmed the answer.">>, D1)
	    end;
	false ->
	    {keep_state_and_data, [{{timeout, retransmit}, lists:nth(I + 1, Schedule), I + 1}]}
    end;

%%% --- SIP: our INVITE's responses (out) ------------------------------------

handle_event(info, {sip_response, #sip{status = S, method = <<"INVITE">>} = Resp, Sock, TrID}, State,
	     #data{dir = out} = D)
  when S >= 200, S < 300 ->
    Tags = {to_tag(Resp), esip:get_hdr('call-id', Resp#sip.hdrs)},
    case D of
	#data{winner = Tags} ->
	    %% A retransmitted 2xx: ACKed again.
	    esip:send(D#data.sock, D#data.ack),
	    keep_state_and_data;
	#data{winner = undefined} when State == inviting ->
	    answered(Resp, Sock, D#data{branches = maps:remove(TrID, D#data.branches)});
	_ ->
	    %% Another branch's, or one for a call given up: ACK, then BYE.
	    ack_and_bye(Resp, Sock, D),
	    after_final(TrID, State, D)
    end;
handle_event(info, {sip_response, _, _, stray}, _, _) ->
    keep_state_and_data;
handle_event(info, {sip_response, #sip{status = S}, _, _}, inviting, D) when S < 200 ->
    %% Timer B ran to the first provisional; Timer C runs from it.
    D1 = D#data{provisional = true},
    Actions = case D#data.provisional of
		  false -> [{state_timeout, map_get(timer_c, D#data.t), timer_c}];
		  true -> []
	      end,
    case S > 100 andalso not D#data.rang of
	true ->
	    request(jingle_el(<<"session-info">>, D, [], [info_ringing()]), D),
	    {keep_state, D1#data{rang = true}, Actions};
	false ->
	    {keep_state, D1, Actions}
    end;
handle_event(info, {sip_response, #sip{status = S}, _, _}, _, _) when S < 200 ->
    keep_state_and_data;
handle_event(info, {sip_response, Resp, _Sock, TrID}, State, #data{dir = out} = D) ->
    %% A final failure of a branch ({error, _}: its transport or esip's
    %% own Timer B), ACKed by esip; a 6xx ends the others.
    Failure = case Resp of
		  #sip{} -> Resp;
		  {error, Why} ->
		      {Status, Reason} = esip:error_status(Why),
		      #sip{type = response, status = Status, reason = Reason}
	      end,
    case Failure#sip.status >= 600 of
	true -> [esip:cancel(T) || T <- maps:keys(D#data.branches), T /= TrID];
	false -> ok
    end,
    after_final(TrID, State, D#data{failures = [Failure | D#data.failures]});

%%% --- SIP: the inbound INVITE's transaction and dialog ---------------------

handle_event({call, From}, {sip_cancel, Req}, State, #data{dir = in, final = 0} = D)
  when State /= closing ->
    ?INFO_MSG("mod_asip: call ~ts: the PBX gave up", [D#data.sid]),
    Resp = response(D#data.req, 487, [], <<>>, D),
    D1 = D#data{final = 487},
    {Next, D2} = end_tell(cancel, <<>>, D1),
    reply_then(From, Resp#sip{method = <<"INVITE">>}, Next, D2, Req);
handle_event({call, From}, {sip_cancel, _}, _, _) ->
    {keep_state_and_data, [{reply, From, ok}]};
handle_event(cast, {sip_ack, Req, Sock}, State, #data{dir = in, acked = false} = D)
  when D#data.final >= 200, D#data.final < 300 ->
    case esip:get_hdr('cseq', Req#sip.hdrs) == esip:get_hdr('cseq', (D#data.req)#sip.hdrs)
	andalso tags(Req) == {D#data.ltag, D#data.rtag} andalso from_pbx(Sock, D) of
	false ->
	    keep_state_and_data;
	true when D#data.bye_wanted; State == closing ->
	    {stop, normal, send_bye(D#data{acked = true})};
	true ->
	    ?INFO_MSG("mod_asip: call ~ts: up", [D#data.sid]),
	    {next_state, active, D#data{acked = true}, [{{timeout, retransmit}, cancel}]}
    end;
handle_event(cast, {sip_ack, _, _}, _, _) ->
    keep_state_and_data;
handle_event(cast, {sip_error, _}, _, _) ->
    keep_state_and_data;
handle_event({call, From}, {sip_request, Req, Sock}, State, D) ->
    %% Only from the PBX: on the dialog's own connection, or one the PBX
    %% registered over (esip finds a dialog by its tags and Call-ID alone,
    %% whoever sends them). A request found by its Call-ID alone (no
    %% dialog of esip's) is ours only with our tag and the PBX's (RFC 3261
    %% 12.2.2).
    case {from_pbx(Sock, D), tags(Req) == {D#data.ltag, D#data.rtag}} of
	{false, _} ->
	    ?INFO_MSG("mod_asip: call ~ts: a ~ts not from the PBX's connection refused",
		      [D#data.sid, log(Req#sip.method)]),
	    {keep_state_and_data,
	     [{reply, From, esip:make_response(Req, #sip{type = response, status = 403}, esip:make_tag())}]};
	{true, true} ->
	    in_dialog(From, Req, State, D);
	{true, false} ->
	    {keep_state_and_data,
	     [{reply, From, esip:make_response(Req, #sip{type = response, status = 481}, esip:make_tag())}]}
    end;

%%% --- the PBX's link -------------------------------------------------------

handle_event(info, {'DOWN', MRef, process, _, _}, State, D) ->
    case maps:take(MRef, D#data.mons) of
	error ->
	    keep_state_and_data;
	{dialog, Mons} when State == closing ->
	    {stop, normal, D#data{mons = Mons}};
	{dialog, Mons} ->
	    ?INFO_MSG("mod_asip: call ~ts: the link to the PBX dropped", [D#data.sid]),
	    end_call('connectivity-error', <<"The link to the PBX was lost.">>,
		     D#data{mons = Mons, sock = undefined});
	{{branch, TrID}, Mons} ->
	    case maps:is_key(TrID, D#data.branches) of
		true ->
		    %% A binding's connection gone before its answer.
		    Lost = #sip{type = response, status = 503, reason = <<"Connection lost">>},
		    after_final(TrID, State, D#data{mons = Mons, failures = [Lost | D#data.failures]});
		false ->
		    {keep_state, D#data{mons = Mons}}
	    end
    end;
handle_event(EventType, Event, State, _D) ->
    ?DEBUG("mod_asip_call: ~p ~p in ~p ignored", [EventType, Event, State]),
    keep_state_and_data.

terminate(_Reason, closing, D) ->
    cleanup(D);
terminate(_Reason, _State, #data{forgotten = true} = D) ->
    cleanup(D);
terminate(Reason, _State, D) ->
    %% Stopped from outside (the module or the node going): the PBX's side
    %% ends, the device is told.
    ?INFO_MSG("mod_asip: call ~ts: ended by ~p", [D#data.sid, Reason]),
    D1 = try pbx_end(480, D) catch _:_ -> D end,
    catch end_tell('connectivity-error', <<"The gateway stopped.">>, D1),
    cleanup(D1).

code_change(_OldVsn, State, D, _Extra) ->
    {ok, State, D}.

%%%===================================================================
%%% The device's Jingle
%%%===================================================================
on_jingle(<<"session-initiate">>, IQ, El, proceeded, #data{dir = out, jingle = false} = D) ->
    case jingle_to_sdp(El, true) of
	{error, Why} ->
	    ?INFO_MSG("mod_asip: call ~ts: session-initiate not converted: ~ts", [D#data.sid, log(Why)]),
	    {Next, D1} = end_tell('failed-application', <<"The description does not convert to SDP.">>, D),
	    iq_error(IQ, xmpp:err_bad_request(<<"the description does not convert to SDP">>, <<"en">>)),
	    Next(D1);
	{ok, Sdp, Parsed} ->
	    case description_ok(El, Sdp, Parsed) of
		{error, Why} ->
		    ?INFO_MSG("mod_asip: call ~ts: session-initiate refused: ~ts", [D#data.sid, log(Why)]),
		    {Next, D1} = end_tell('unsupported-applications', Why, D),
		    iq_error(IQ, xmpp:err_not_acceptable(Why, <<"en">>)),
		    Next(D1);
		ok ->
		    reply(IQ),
		    D1 = collect(candidates_in(El, D), D#data{jingle = true, sdp = Parsed, mid = mid_of(El)}),
		    %% Every candidate the device trickles within gather_ms goes
		    %% into the INVITE: the PBX does not trickle.
		    {next_state, gathering, D1, [{state_timeout, gather_ms(D), gather}]}
	    end
    end;
on_jingle(<<"session-accept">>, IQ, El, proceeded, #data{dir = in, jingle = true} = D) ->
    Sid = D#data.sid,
    case jingle_to_sdp(El, false) of
	{error, Why} ->
	    ?INFO_MSG("mod_asip: call ~ts: session-accept not converted: ~ts", [Sid, log(Why)]),
	    iq_error(IQ, xmpp:err_bad_request()),
	    end_call('failed-application', <<"The description does not convert to SDP.">>,
		     respond(488, [], <<>>, D));
	{ok, Sdp, Parsed} ->
	    case too_large(El, Sdp) of
		{error, Why} ->
		    ?INFO_MSG("mod_asip: call ~ts: session-accept refused: ~ts", [Sid, Why]),
		    iq_error(IQ, xmpp:err_not_acceptable(Why, <<"en">>)),
		    end_call('failed-application', Why, respond(488, [], <<>>, D));
		ok ->
		    case mod_asip_sdp:check(Parsed) of
			{error, CheckWhy} ->
			    ?INFO_MSG("mod_asip: call ~ts: session-accept refused: ~ts", [Sid, log(CheckWhy)]),
			    iq_error(IQ, xmpp:err_not_acceptable()),
			    end_call('unsupported-applications', CheckWhy, respond(488, [], <<>>, D));
			ok ->
			    reply(IQ),
			    D1 = collect(candidates_in(El, D), D#data{sdp = Parsed}),
			    {next_state, gathering, D1, [{state_timeout, gather_ms(D), gather}]}
		    end
	    end
    end;
on_jingle(Action, IQ, _El, _State, _D) when Action == <<"session-initiate">>;
					    Action == <<"session-accept">> ->
    iq_error(IQ, out_of_order()),
    keep_state_and_data;
on_jingle(<<"transport-info">>, IQ, El, State, D) ->
    reply(IQ),
    case State of
	gathering ->
	    {keep_state, collect(candidates_in(El, D), D)};
	_ ->
	    %% The PBX does not trickle: what comes after the description
	    %% went is of no use to it.
	    keep_state_and_data
    end;
on_jingle(<<"session-terminate">>, IQ, El, _State, D) ->
    reply(IQ),
    hangup(reason_of(El), D);
on_jingle(<<"session-info">>, IQ, _El, _State, _D) ->
    %% Hold, mute, ringing, a ping: nothing the PBX is told.
    reply(IQ),
    keep_state_and_data;
on_jingle(<<"transport-replace">>, IQ, El, _State, D) ->
    %% XEP-0166 7.2.15: acknowledged, then turned down; the call goes on
    %% over the transport it has (the PBX's description is fixed).
    reply(IQ),
    Attrs = [A || {K, _} = A <- El#xmlel.attrs, K /= <<"action">>],
    request(El#xmlel{attrs = [{<<"action">>, <<"transport-reject">>} | Attrs]}, D),
    keep_state_and_data;
on_jingle(_, IQ, _El, _State, _D) ->
    %% content-add, content-modify, description-info, security-info and the
    %% rest.
    iq_error(IQ, xmpp:err_bad_request()),
    keep_state_and_data.

%% ok, or why the device's description is not one the PBX is given.
description_ok(El, Sdp, Parsed) ->
    case too_large(El, Sdp) of
	ok ->
	    case mod_asip_sdp:check(Parsed) of
		ok -> ok;
		{error, Why} -> {error, Why}
	    end;
	Err ->
	    Err
    end.

out_of_order() ->
    Err = xmpp:err_unexpected_request(),
    Err#stanza_error{sub_els = [#jingle_error{reason = 'out-of-order'}]}.

%% A content's candidates as SDP candidate values: those SDP can carry, at
%% addresses the PBX may be sent to (not the gateway's own, nor the PBX's:
%% a device would aim the PBX's checks at them).
candidates_in(El, D) ->
    Own = own_addresses(D),
    [Line || #xmlel{name = <<"content">>} = C <- El#xmlel.children,
	     #xmlel{name = <<"transport">>} = T <- C#xmlel.children,
	     fxml:get_tag_attr_s(<<"xmlns">>, T) == ?NS_ICE,
	     #xmlel{name = <<"candidate">>} = Cand <- T#xmlel.children,
	     {ok, Line0} <- [mod_asip_jingle:candidate_to_sdp(Cand)],
	     Line <- [string:trim(Line0)],
	     mod_asip_sdp:usable_candidate(Line, Own) == ok].

%% The addresses of the PBX's connections at both ends: the listener's
%% and the PBX's.
own_addresses(#data{host = Host}) ->
    lists:usort([A || {#sip_socket{addr = {L, _}, peer = {P, _}}, _}
			  <- mod_asip_registrar:find_sockets({mod_asip_opt:peer(Host), Host}),
		      A <- [L, P]]).

collect(Cands, #data{cands = Have} = D) ->
    D#data{cands = collect(Cands, Have)};
collect([C | Rest], Have) when length(Have) < ?MAX_CANDS ->
    case lists:member(C, Have) of
	true -> collect(Rest, Have);
	false -> collect(Rest, Have ++ [C])
    end;
collect(_, Have) ->
    Have.

too_large(El, Sdp) ->
    N = length([P || #xmlel{name = <<"content">>} = C <- El#xmlel.children,
		     #xmlel{name = <<"description">>} = Desc <- C#xmlel.children,
		     fxml:get_tag_attr_s(<<"xmlns">>, Desc) == ?NS_RTP,
		     #xmlel{name = <<"payload-type">>} = P <- Desc#xmlel.children]),
    if N > ?MAX_PAYLOADS ->
	    {error, iolist_to_binary(io_lib:format("~B payload types (at most ~B)", [N, ?MAX_PAYLOADS]))};
       byte_size(Sdp) > ?MAX_SDP ->
	    {error, iolist_to_binary(io_lib:format("a description of ~B bytes (at most ~B)",
						   [byte_size(Sdp), ?MAX_SDP]))};
       true ->
	    ok
    end.

%% (Both descriptions have one: to_sdp refuses a <jingle/> without, and
%% a checked SDP has its audio m-section.)
mid_of(El) ->
    fxml:get_tag_attr_s(<<"name">>, hd([C || #xmlel{name = <<"content">>} = C <- El#xmlel.children])).

%% The device took the call from the PBX (in).
take(From, D) ->
    D1 = D#data{device = From},
    {ok, Offer} = mod_asip_sdp:parse(D#data.req#sip.body),
    Jingle = sdp_to_jingle(Offer, true),
    Initiate = set_attrs(mod_asip_jingle:without_candidates(Jingle),
			 [{<<"action">>, <<"session-initiate">>}, {<<"sid">>, D#data.sid},
			  {<<"initiator">>, number_full(D)}]),
    D2 = D1#data{jingle = true, mid = mid_of(Jingle)},
    request(Initiate, D2, <<"session-initiate">>),
    trickle(Offer, D2),
    %% What is left of the ring timer becomes the wait for the device's
    %% answer: the PBX has its final answer within ring_timeout.
    Left = max(0, D#data.ring_end - erlang:monotonic_time(millisecond)),
    {next_state, proceeded, D2, [{state_timeout, Left, setup}]}.

%% The PBX's candidates (of its parsed SDP), one transport-info each,
%% with its ICE credentials (XEP-0176 5.3), once its description went to
%% the device.
trickle(Parsed, D) ->
    Role = case D#data.dir of in -> <<"initiator">>; out -> <<"responder">> end,
    lists:foreach(
      fun({Mid, Ufrag, Pwd, Line}) ->
	      Name = case D#data.mid of <<>> -> Mid; M -> M end,
	      case mod_asip_jingle:candidate_from_sdp(Line, Ufrag, Pwd) of
		  #xmlel{} = Tr ->
		      Content = #xmlel{name = <<"content">>,
				       attrs = [{<<"creator">>, <<"initiator">>}, {<<"name">>, Name}],
				       children = [Tr]},
		      request(jingle_el(<<"transport-info">>, D, [{Role, number_full(D)}], [Content]), D);
		  error ->
		      ok
	      end
      end, mod_asip_sdp:candidates(Parsed)).

%% The device's description, its candidates in, to the PBX: the INVITE
%% (out) or the 200 (in).
gathered(#data{dir = out} = D) ->
    case mod_asip_sdp:with_candidates(D#data.sdp, D#data.cands) of
	{error, _} ->
	    %% Every candidate the device gave was one the PBX may not be
	    %% sent to, or none came: the PBX would refuse it (488).
	    end_call('general-error', <<"SIP 488 No usable ICE candidate">>, D);
	{ok, Sdp} ->
	    invite(iolist_to_binary(mod_asip_sdp:encode(Sdp)), D)
    end;
gathered(#data{dir = in} = D) ->
    case mod_asip_sdp:with_candidates(D#data.sdp, D#data.cands) of
	{error, _} ->
	    end_call('failed-application', <<"No usable ICE candidate">>, respond(488, [], <<>>, D));
	{ok, Sdp} ->
	    Body = iolist_to_binary(mod_asip_sdp:encode(Sdp)),
	    D1 = respond(200, session_timer(D#data.req), Body, D#data{local_sdp = Body}),
	    ?INFO_MSG("mod_asip: call ~ts: answered (~B candidates)", [D#data.sid, length(D#data.cands)]),
	    {next_state, answered, D1,
	     [{{timeout, retransmit}, hd(map_get(retransmit, D#data.t)), 1}]}
    end.

%%%===================================================================
%%% SIP: out
%%%===================================================================

%% The INVITE to every live binding of the PBX (a fork, as mod_sip_proxy's).
invite(Sdp, D) ->
    #data{host = Host, user = #jid{luser = LUser}, peer = Number} = D,
    CallID = <<(binary:encode_hex(crypto:strong_rand_bytes(8), lowercase))/binary, "@", Host/binary>>,
    LTag = tag(),
    CSeq = 1 + rand:uniform(1000),
    URI = #uri{user = mod_asip:sip_escape(Number), host = Host},
    Local = {esip:quote(LUser), #uri{user = mod_asip:sip_escape(LUser), host = Host}, []},
    Remote = {<<>>, URI, []},
    Invite = #sip{type = request, method = <<"INVITE">>, uri = URI,
		  hdrs = [{'max-forwards', 70},
			  {'from', with_tag(Local, LTag)},
			  {'to', Remote},
			  {'call-id', CallID},
			  {'cseq', CSeq},
			  {'allow', ?ALLOW},
			  %% No Supported: timer (RFC 4028 9): we send no
			  %% refreshes, so a PBX that runs a session timer
			  %% refreshes it itself (refresher=uas), and its
			  %% re-INVITEs and UPDATEs are answered.
			  {'content-type', {<<"application/sdp">>, []}},
			  {<<"X-XMPP-From">>, jid:encode(D#data.user)}],
		  body = Sdp},
    ets:insert(?CALLIDS, {CallID, self()}),
    D1 = D#data{callid = CallID, ltag = LTag, lcseq = CSeq, local = Local, remote = Remote,
		invite = Invite, local_sdp = Sdp},
    Peer = {mod_asip_opt:peer(Host), Host},
    TU = {?MODULE, tu_out, [self()]},
    Branches = [{TrID, Sock} || {Sock, _Contact} <- mod_asip_registrar:find_sockets(Peer),
				{ok, TrID} <- [esip:request(Sock, Invite#sip{hdrs = [{'via', [via(Sock, Host)]} | Invite#sip.hdrs]
								     ++ [{'contact', [contact(Sock, Host, LUser)]}]},
							     TU)]],
    D2 = lists:foldl(fun({TrID, Sock}, Acc) ->
			     monitor_sock(Sock, {branch, TrID},
					  Acc#data{branches = maps:put(TrID, Sock, Acc#data.branches)})
		     end, D1, Branches),
    case maps:size(D2#data.branches) of
	0 ->
	    ?INFO_MSG("mod_asip: call ~ts: the PBX cannot be reached", [D#data.sid]),
	    end_call('general-error', <<"SIP 503 The PBX cannot be reached">>, D2);
	N ->
	    ?INFO_MSG("mod_asip: call ~ts: INVITE ~ts (~B candidates, ~B bindings)",
		      [D#data.sid, Number, length(D#data.cands), N]),
	    {next_state, inviting, D2, [{state_timeout, map_get(timer_b, D#data.t), timer_b}]}
    end.

%% The PBX answered our INVITE: ACK, then session-accept and its candidates.
answered(Resp, Sock, D) ->
    D1 = cancel_branches(uac_dialog(Resp, Sock, D)),
    D2 = D1#data{remote_sdp = Resp#sip.body},
    %% A PBX that does not echo the offer's a=mid (or names it otherwise)
    %% is answered on the offer's content.
    Converted = maybe
		    {ok, Parsed} ?= mod_asip_sdp:parse(Resp#sip.body),
		    ok ?= mod_asip_sdp:check(Parsed),
		    WithMid = mod_asip_sdp:with_mid(Parsed, D#data.mid),
		    {ok, sdp_to_jingle(WithMid, false), WithMid}
		end,
    case Converted of
	{error, Why1} ->
	    ?WARNING_MSG("mod_asip: call ~ts: the PBX's answer refused: ~ts", [D#data.sid, log(Why1)]),
	    end_call('failed-application', <<"The PBX's answer cannot be bridged.">>, send_bye(D2));
	{ok, Jingle, Sdp} ->
	    Accept = set_attrs(mod_asip_jingle:without_candidates(Jingle),
			       [{<<"action">>, <<"session-accept">>}, {<<"sid">>, D#data.sid},
				{<<"responder">>, number_full(D)}]),
	    request(Accept, D2, <<"session-accept">>),
	    trickle(Sdp, D2),
	    ?INFO_MSG("mod_asip: call ~ts: answered", [D#data.sid]),
	    {next_state, active, D2}
    end.

%% The dialog of our INVITE's 2xx: ACKed at once.
uac_dialog(Resp, Sock, D) ->
    Hdrs = Resp#sip.hdrs,
    RTag = to_tag(Resp),
    Target = case esip:get_hdr('contact', Hdrs) of
		 [{_, U, _} | _] -> U;
		 _ -> D#data.invite#sip.uri
	     end,
    Routes = lists:reverse([U || {_, U, _} <- esip:get_hdrs('record-route', Hdrs)]),
    D1 = monitor_sock(Sock, dialog,
		      D#data{sock = Sock, rtag = RTag, target = Target, routes = Routes,
			     winner = {RTag, D#data.callid}}),
    Ack = in_dialog_request(<<"ACK">>, D1#data.lcseq, D1),
    esip:send(Sock, Ack),
    Sent = (D#data.invite)#sip{hdrs = [{'via', [via(Sock, D#data.host)]} | (D#data.invite)#sip.hdrs]},
    Dialog = case esip:open_dialog(Sent, Resp, uac, {?MODULE, tu_dialog, [self()]}) of
		 {ok, DialogID} -> DialogID;
		 _ -> undefined
	     end,
    D1#data{ack = Ack, dialog = Dialog}.

%% A 2xx of a branch or a call we no longer want (RFC 3261 15): ACK, BYE.
ack_and_bye(Resp, Sock, D) ->
    Hdrs = Resp#sip.hdrs,
    Target = case esip:get_hdr('contact', Hdrs) of
		 [{_, U, _} | _] -> U;
		 _ -> D#data.invite#sip.uri
	     end,
    D1 = D#data{sock = Sock, rtag = to_tag(Resp), target = Target,
		routes = lists:reverse([U || {_, U, _} <- esip:get_hdrs('record-route', Hdrs)])},
    esip:send(Sock, in_dialog_request(<<"ACK">>, D#data.lcseq, D1)),
    esip:request(Sock, in_dialog_request(<<"BYE">>, D#data.lcseq + 1, D1), undefined).

%% A branch's transaction ended (TrID): when it was the last, the call's
%% outcome is the best failure (a 6xx, else the lowest).
after_final(TrID, State, D) ->
    D1 = D#data{branches = maps:remove(TrID, D#data.branches)},
    case {maps:size(D1#data.branches), State, D1#data.winner} of
	{0, closing, _} ->
	    {stop, normal, D1};
	{0, inviting, undefined} ->
	    Sorted = lists:keysort(#sip.status, D1#data.failures),
	    Best = case [R || #sip{status = S} = R <- Sorted, S >= 600] of
		       [R | _] -> R;
		       [] -> hd(Sorted)
		   end,
	    failed(Best, D1);
	_ ->
	    {keep_state, D1}
    end.

failed(#sip{status = Status, reason = Reason}, D) ->
    Text = Reason,
    ?INFO_MSG("mod_asip: call ~ts: SIP ~B ~ts", [D#data.sid, Status, log(Text)]),
    case Status of
	S when S == 486; S == 600 -> end_call(busy, <<>>, D);
	603 -> end_call(decline, <<>>, D);
	S when S == 408; S == 480 -> end_call(timeout, <<>>, D);
	487 -> end_call(cancel, <<>>, D);
	_ -> end_call('general-error',
		      iolist_to_binary(["SIP ", integer_to_binary(Status), " ", mod_asip:xml_safe(Text)]), D)
    end.

%% Every branch without a final answer is CANCELled (esip sends it once a
%% provisional came; a 2xx after it is ACKed and BYEd).
cancel_branches(D) ->
    [esip:cancel(TrID) || TrID <- maps:keys(D#data.branches)],
    D#data{cancel = maps:size(D#data.branches) > 0}.

%%%===================================================================
%%% SIP: in
%%%===================================================================
uas_dialog(D) ->
    Req = D#data.req,
    Hdrs = Req#sip.hdrs,
    {FN, FU, FP} = esip:get_hdr('from', Hdrs),
    {TN, TU, TP} = esip:get_hdr('to', Hdrs),
    Target = case esip:get_hdr('contact', Hdrs) of
		 [{_, U, _} | _] -> U;
		 _ -> FU
	     end,
    D#data{rtag = esip:get_param(<<"tag">>, FP),
	   local = {TN, TU, lists:keydelete(<<"tag">>, 1, TP)},
	   remote = {FN, FU, lists:keydelete(<<"tag">>, 1, FP)},
	   target = Target,
	   routes = [U || {_, U, _} <- esip:get_hdrs('record-route', Hdrs)],
	   lcseq = rand:uniform(1000),
	   remote_sdp = Req#sip.body}.

%% Our response to the inbound INVITE; the dialog is opened with the
%% first one that has our tag. A final one only once.
respond(_Status, _Hdrs, _Body, #data{dir = in, final = F} = D) when F /= 0 ->
    D;
respond(Status, Hdrs, Body, #data{dir = in} = D) ->
    Resp = response(D#data.req, Status, Hdrs, Body, D),
    esip:reply(D#data.trid, Resp),
    D1 = case D#data.dialog == undefined andalso Status < 300 of
	     true ->
		 case esip:open_dialog(D#data.req, Resp, uas, {?MODULE, tu_dialog, [self()]}) of
		     {ok, DialogID} -> D#data{dialog = DialogID};
		     _ -> D
		 end;
	     false ->
		 D
	 end,
    if Status >= 300 -> D1#data{final = Status};
       Status >= 200 -> D1#data{final = Status, resp2xx = Resp};
       true -> D1
    end;
respond(_, _, _, D) ->
    D.

response(Req, Status, Hdrs, Body, D) ->
    Extra = case Status > 100 andalso Status < 300 andalso D#data.sock /= undefined of
		true -> [{'contact', [contact(D#data.sock, D#data.host, D#data.user#jid.luser)]}, {'allow', ?ALLOW}];
		false -> []
	    end,
    CT = case Body of
	     <<>> -> [];
	     _ -> [{'content-type', {<<"application/sdp">>, []}}]
	 end,
    esip:make_response(Req, #sip{type = response, status = Status, hdrs = Extra ++ Hdrs ++ CT, body = Body},
		       D#data.ltag).

%% RFC 4028 9, our answer to the PBX's INVITE, re-INVITE or UPDATE: we
%% never refresh, so the PBX does. Its session timer taken as it is with
%% the refresher it named, or uac (the PBX) when it named none; a PBX
%% that wants us to refresh (refresher=uas) is answered as by a UAS
%% without the extension, no timer (7.2: no expiry, or the PBX refreshes
%% on its own).
session_timer(Req) ->
    Hdrs = Req#sip.hdrs,
    Supported = [esip:to_lower(S) || S <- esip:get_hdrs('supported', Hdrs)],
    case esip:get_hdr('session-expires', Hdrs) of
	{Secs, Params} when is_integer(Secs) ->
	    case {lists:member(<<"timer">>, Supported),
		  esip:to_lower(esip:get_param(<<"refresher">>, Params))} of
		{_, <<"uas">>} -> [];
		{true, _} -> [{'session-expires', {Secs, [{<<"refresher">>, <<"uac">>}]}},
			      {'require', [<<"timer">>]}, {'supported', [<<"timer">>]}];
		{false, _} -> [{'supported', [<<"timer">>]}]
	    end;
	_ ->
	    [{'supported', [<<"timer">>]}]
    end.

%% A request of the PBX's within the call's dialog.
in_dialog(From, #sip{method = Method} = Req, State, D) ->
    Unsupported = [O || O <- esip:get_hdrs('require', Req#sip.hdrs), esip:to_lower(O) /= <<"timer">>],
    Answer = fun(Status, Hdrs, Body) -> response(Req, Status, Hdrs, Body, D) end,
    case Method of
	_ when Unsupported /= [] ->
	    {keep_state_and_data, [{reply, From, Answer(420, [{'unsupported', Unsupported}], <<>>)}]};
	<<"BYE">> ->
	    ?INFO_MSG("mod_asip: call ~ts: the PBX hung up", [D#data.sid]),
	    Ok = Answer(200, [], <<>>),
	    case State of
		closing ->
		    {stop_and_reply, normal, [{reply, From, Ok}], D#data{acked = true}};
		_ ->
		    %% A BYE before our final answer (RFC 3261 15.1.2): the
		    %% INVITE is 487.
		    D1 = respond(487, [], <<>>, D#data{acked = true}),
		    {Next, D2} = end_tell(success, <<>>, D1),
		    reply_then(From, Ok, Next, D2, Req)
	    end;
	<<"INVITE">> when State == active; State == answered ->
	    %% A re-INVITE (hold, a session refresh, a new offer): answered
	    %% with our description (an offer when it brought none), or
	    %% 488 when it would change what the device cannot be told.
	    R = case reoffer(Req#sip.body, D) of
		    {ok, Sdp} -> Answer(200, session_timer(Req), Sdp);
		    error -> Answer(488, [], <<>>)
		end,
	    {keep_state_and_data, [{reply, From, R}]};
	<<"INVITE">> ->
	    {keep_state_and_data, [{reply, From, Answer(491, [], <<>>)}]};
	<<"UPDATE">> ->
	    %% A session refresh is 200; an offer before our answer to the
	    %% INVITE is 491 (RFC 3311 5.2); one later as a re-INVITE's.
	    R = case {Req#sip.body, D} of
		    {<<>>, _} -> Answer(200, session_timer(Req), <<>>);
		    {_, #data{dir = in, final = 0}} -> Answer(491, [], <<>>);
		    {Body, _} ->
			case reoffer(Body, D) of
			    {ok, Sdp} -> Answer(200, session_timer(Req), Sdp);
			    error -> Answer(488, [], <<>>)
			end
		end,
	    {keep_state_and_data, [{reply, From, R}]};
	_ when Method == <<"INFO">>; Method == <<"OPTIONS">> ->
	    {keep_state_and_data, [{reply, From, Answer(200, [{'allow', ?ALLOW}], <<>>)}]};
	_ ->
	    {keep_state_and_data, [{reply, From, Answer(501, [{'allow', ?ALLOW}], <<>>)}]}
    end.

%% Our answer to the PBX's offer within the call (RFC 3264 8): our
%% description as it is, the DTLS role of the device's kept (RFC 5763 5:
%% on a call out ours was the INVITE's offer, actpass, and the device took
%% the role the PBX's answer left it); error (488) for an offer that would
%% change the ICE credentials, the media or that role, none of which the
%% device can be told. No offer: ours, as one.
reoffer(<<>>, D) ->
    {ok, D#data.local_sdp};
reoffer(Offer, D) ->
    maybe
	{ok, New} ?= mod_asip_sdp:parse(Offer),
	{ok, Old} = mod_asip_sdp:parse(D#data.remote_sdp),
	true ?= {mod_asip_sdp:ice_credentials(New), media(New)}
	    == {mod_asip_sdp:ice_credentials(Old), media(Old)},
	answer_to(setup(New), setup(Old), D)
    else
	_ -> error
    end.

answer_to(_, _, #data{dir = in} = D) ->
    %% Ours is the device's answer already.
    {ok, D#data.local_sdp};
answer_to(Offered, Answered, D) ->
    Device = case Answered of <<"passive">> -> <<"active">>; _ -> <<"passive">> end,
    case Offered == Device of
	true -> error;
	false -> {ok, binary:replace(D#data.local_sdp, <<"a=setup:actpass">>, <<"a=setup:", Device/binary>>,
				     [global])}
    end.

media(#{media := Media}) ->
    [M || #{media := M} <- Media].

%% The a=setup of an SDP's first m-section (where ours and FreeSWITCH's
%% have it).
setup(#{media := [#{lines := Lines} | _]}) ->
    esip:to_lower(mod_asip_sdp:attr(<<"setup">>, Lines)).

%%%===================================================================
%%% SIP: both
%%%===================================================================
in_dialog_request(Method, CSeq, D) ->
    {RN, RU, RP} = D#data.remote,
    #sip{type = request, method = Method, uri = D#data.target,
	 hdrs = [{'via', [via(D#data.sock, D#data.host)]}, {'max-forwards', 70}]
	 ++ [{'route', [{<<>>, U, []}]} || U <- D#data.routes]
	 ++ [{'from', with_tag(D#data.local, D#data.ltag)},
	     {'to', {RN, RU, RP ++ [{<<"tag">>, D#data.rtag}]}},
	     {'call-id', D#data.callid},
	     {'cseq', CSeq}]}.

%% BYE in the call's dialog, on its connection.
send_bye(D) ->
    CSeq = D#data.lcseq + 1,
    D1 = D#data{lcseq = CSeq},
    esip:request(D#data.sock, in_dialog_request(<<"BYE">>, CSeq, D1), undefined),
    D1.

%% The SIP side of a call the XMPP side gave up on (a final Status to an
%% inbound INVITE not answered yet, then CANCEL or BYE as reached).
pbx_end(Status, #data{dir = in, final = 0} = D) when Status /= 0 ->
    sip_hangup(respond(Status, [], <<>>, D));
pbx_end(_Status, D) ->
    sip_hangup(D).

%% We end the SIP side, whatever its state.
sip_hangup(#data{dir = out, winner = undefined} = D) ->
    cancel_branches(D);
sip_hangup(#data{dir = out} = D) ->
    send_bye(D);
sip_hangup(#data{dir = in, final = F} = D) when F == 0; F >= 300 ->
    %% Not answered (its callers answer it first), or refused: no dialog.
    D;
sip_hangup(#data{dir = in, acked = false} = D) ->
    %% Our 2xx is not ACKed yet: the BYE goes once it is, or at its
    %% timeout.
    D#data{bye_wanted = true};
sip_hangup(#data{dir = in} = D) ->
    send_bye(D).

%%%===================================================================
%%% The end of a call
%%%===================================================================

%% The user's side ended the call (Jingle condition Cond): the PBX is told
%% in the words the call has reached, and the call is forgotten.
hangup(Cond, D) ->
    D1 = case {D#data.dir, D#data.final} of
	     {in, 0} ->
		 respond(case Cond of <<"busy">> -> 486; <<"decline">> -> 603; _ -> 480 end, [], <<>>, D);
	     _ ->
		 D
	 end,
    ?INFO_MSG("mod_asip: call ~ts: ended by the user (~ts)",
	      [D#data.sid, case Cond of <<>> -> <<"success">>; _ -> log(Cond) end]),
    next(forget(sip_hangup(D1))).

%% The call ended on the PBX's side (or here, failed): the user's devices
%% are told, Jingle condition Cond, and it is forgotten.
end_call(Cond, Text, D) ->
    {Next, D1} = end_tell(Cond, Text, D),
    Next(D1).

end_tell(Cond, Text, D) ->
    #data{dir = Dir, device = Device, sid = Sid} = D,
    CondB = atom_to_binary(Cond),
    if D#data.jingle ->
	    request(jingle_el(<<"session-terminate">>, D, [], [reason_el(CondB, Text, false)]), D),
	    Finish = case lists:member(Cond, [success, busy, decline, cancel, timeout]) of
			 true -> <<"success">>;
			 false -> <<"connectivity-error">>
		     end,
	    jmi_send(Device, D, <<"finish">>, [{reason, Finish, <<>>}]);
       Dir == out ->
	    %% Taken, but the device's session-initiate has not come yet.
	    jmi_send(Device, D, <<"finish">>, [{reason, CondB, Text}]);
       true ->
	    %% Ringing every device, or taken by one before the session.
	    To = case Device of undefined -> D#data.user; _ -> Device end,
	    jmi_send(To, D, <<"retract">>,
		     [{reason, case Cond of timeout -> <<"timeout">>; _ -> <<"cancel">> end, <<>>}])
    end,
    ?DEBUG("mod_asip: call ~ts ended: ~ts", [Sid, CondB]),
    {fun next/1, forget(D)}.

%% Done with the user's side: the call stops, or lingers while the SIP
%% side needs it (our CANCEL's final answer, the ACK before our BYE).
next(#data{dir = out, cancel = true, branches = B} = D) when map_size(B) > 0 ->
    {next_state, closing, D, [{state_timeout, map_get(linger, D#data.t), linger}]};
next(#data{dir = in, bye_wanted = true} = D) ->
    {next_state, closing, D, [{state_timeout, map_get(linger, D#data.t), linger}]};
next(D) ->
    {stop, normal, D}.

reply_then(From, Reply, Next, D, _Req) ->
    case Next(D) of
	{stop, normal, D1} -> {stop_and_reply, normal, [{reply, From, Reply}], D1};
	{next_state, S, D1, A} -> {next_state, S, D1, [{reply, From, Reply} | A]}
    end.

forget(#data{forgotten = true} = D) ->
    D;
forget(D) ->
    ets:delete_object(?CALLS, {D#data.ukey, self(), D#data.sid}),
    D#data{forgotten = true}.

cleanup(D) ->
    forget(D),
    case D#data.callid of
	undefined -> ok;
	CallID -> ets:delete_object(?CALLIDS, {CallID, self()})
    end,
    case D#data.dialog of
	undefined -> ok;
	DialogID -> esip:close_dialog(DialogID)
    end,
    ok.

%%%===================================================================
%%% XMPP helpers
%%%===================================================================
number_full(D) ->
    <<(D#data.peer)/binary, "@", (D#data.service)/binary, "/", ?RESOURCE/binary>>.

number_jid(D) ->
    jid:make(D#data.peer, D#data.service, ?RESOURCE).

%% A JMI message to To from the number's full JID; Opts: audio (a
%% description), {reason, Condition, Text}.
jmi_send(To, D, Action, Opts) ->
    Children = [#xmlel{name = <<"description">>, attrs = [{<<"xmlns">>, ?NS_RTP}, {<<"media">>, <<"audio">>}]}
		|| lists:member(audio, Opts)]
	++ [reason_el(Cond, Text, true) || {reason, Cond, Text} <- Opts],
    El = #xmlel{name = Action, attrs = [{<<"xmlns">>, ?NS_JMI}, {<<"id">>, D#data.sid}], children = Children},
    ejabberd_router:route(#message{type = chat, from = number_jid(D), to = To,
				   id = p1_rand:get_string(),
				   sub_els = [El, #hint{type = store}]}).

reason_el(Cond, Text, WithNS) ->
    #xmlel{name = <<"reason">>,
	   attrs = [{<<"xmlns">>, ?NS_JINGLE} || WithNS],
	   children = [#xmlel{name = Cond}]
	   ++ [#xmlel{name = <<"text">>, children = [{xmlcdata, mod_asip:xml_safe(Text)}]} || Text /= <<>>]}.

info_ringing() ->
    #xmlel{name = <<"ringing">>, attrs = [{<<"xmlns">>, ?NS_INFO}]}.

jingle_el(Action, D, Attrs, Children) ->
    #xmlel{name = <<"jingle">>,
	   attrs = [{<<"xmlns">>, ?NS_JINGLE}, {<<"action">>, Action}, {<<"sid">>, D#data.sid} | Attrs],
	   children = Children}.

%% A Jingle request to the call's device, from the number's full JID; one
%% that carries a description is tracked (its answer comes as iq_reply).
request(El, D) ->
    ejabberd_router:route(iq_set(El, D)).

request(El, D, Action) ->
    ejabberd_router:route_iq(iq_set(El, D), Action, self(), map_get(iq_timeout, D#data.t)).

iq_set(El, D) ->
    #iq{type = set, id = p1_rand:get_string(), from = number_jid(D), to = D#data.device, sub_els = [El]}.

reply(IQ) ->
    ejabberd_router:route(xmpp:make_iq_result(IQ)).

iq_error(IQ, Err) ->
    ejabberd_router:route(xmpp:make_error(IQ, Err)).

reason_of(#xmlel{} = El) ->
    case [C || #xmlel{name = <<"reason">>} = R <- El#xmlel.children,
	       #xmlel{name = C} <- R#xmlel.children, C /= <<"text">>] of
	[C | _] -> C;
	[] -> <<>>
    end.

set_attrs(#xmlel{attrs = Attrs} = El, New) ->
    El#xmlel{attrs = [A || {K, _} = A <- Attrs, not lists:keymember(K, 1, New)] ++ New}.

%%%===================================================================
%%% mod_asip_jingle and mod_asip_sdp, as this module uses them
%%%===================================================================

%% The device's description as SDP: {ok, Binary, Parsed} | {error, Why}.
%% Initiator: whether the device is the session's initiator.
jingle_to_sdp(El, Initiator) ->
    maybe
	{ok, Sdp} ?= mod_asip_jingle:to_sdp(El, #{initiator => Initiator}),
	{ok, Parsed} ?= mod_asip_sdp:parse(Sdp),
	{ok, Sdp, Parsed}
    end.

%% The PBX's SDP (checked) as a <jingle/>; Initiator: whether the PBX
%% initiated.
sdp_to_jingle(Sdp, Initiator) ->
    {ok, J} = mod_asip_jingle:from_sdp(Sdp, #{creator => <<"initiator">>, initiator => Initiator}),
    J.

%% ok, or why the gateway cannot take an SDP.
sdp_check(Sdp) ->
    maybe
	{ok, Parsed} ?= mod_asip_sdp:parse(Sdp),
	ok ?= mod_asip_sdp:check(Parsed)
    else
	{error, Why} -> Why
    end.

log(Text) ->
    mod_asip:log_text(Text).

%%%===================================================================
%%% Small things
%%%===================================================================
ukey(#jid{luser = U, lserver = S}) -> {U, S}.

same(#jid{} = A, #jid{} = B) -> jid:tolower(A) == jid:tolower(B).

ring_ms(Host) -> mod_asip_opt:ring_timeout(Host).

gather_ms(D) -> mod_asip_opt:gather_ms(D#data.host).

%% Our tag of a dialog: random (esip's make_tag counts), so that with the
%% Call-ID it names the dialog to nobody who did not see it.
tag() ->
    binary:encode_hex(crypto:strong_rand_bytes(8), lowercase).

%% Whether a request of the call's came from the PBX: on the dialog's own
%% connection, or on one the PBX registered over (a UDP listener's process
%% is every datagram's: its peer address tells them apart).
from_pbx(#sip_socket{pid = Pid, peer = Peer}, #data{sock = #sip_socket{pid = Pid, peer = Peer}}) ->
    true;
from_pbx(#sip_socket{} = Sock, #data{host = Host}) ->
    mod_asip_registrar:is_peer_socket(Sock, {mod_asip_opt:peer(Host), Host});
from_pbx(_, _) ->
    false.

%% A request's {To tag, From tag}: ours and the PBX's, in its dialog.
tags(#sip{hdrs = Hdrs}) ->
    {_, _, TP} = esip:get_hdr('to', Hdrs),
    {_, _, FP} = esip:get_hdr('from', Hdrs),
    {esip:get_param(<<"tag">>, TP), esip:get_param(<<"tag">>, FP)}.

to_tag(#sip{hdrs = Hdrs}) ->
    {_, _, Params} = esip:get_hdr('to', Hdrs),
    esip:get_param(<<"tag">>, Params).

with_tag({N, U, P}, Tag) ->
    {N, U, P ++ [{<<"tag">>, Tag}]}.

monitor_sock(#sip_socket{pid = Pid}, What, D) when is_pid(Pid) ->
    D#data{mons = maps:put(erlang:monitor(process, Pid), What, D#data.mons)}.

transport(#sip_socket{type = tls}) -> {<<"TLS">>, <<"tls">>};
transport(#sip_socket{type = tcp}) -> {<<"TCP">>, <<"tcp">>};
transport(#sip_socket{type = udp}) -> {<<"UDP">>, <<"udp">>}.

%% Our address in Contact and Via (no user): the `contact` option when
%% set, else the host's name with the port the PBX's connection came in on
%% (the listener's) and its transport. That is what the PBX dialled to
%% register, so it can reach it and match it to the registered connection
%% (sofia sends its in-dialog requests down that connection); the socket's
%% own address may be a container's, or one behind NAT, and esip (1.0.61)
%% parses no IPv6 literal in a Via or a URI.
local_uri(#sip_socket{addr = {_, Port}} = Sock, Host) ->
    case mod_asip_opt:contact(Host) of
        undefined ->
            {_, T} = transport(Sock),
            #uri{host = Host, port = Port, params = [{<<"transport">>, T}]};
        #uri{} = URI ->
            URI#uri{user = <<>>}
    end.

via(Sock, Host) ->
    {T, _} = transport(Sock),
    #uri{host = H, port = P} = local_uri(Sock, Host),
    #via{transport = T, host = H, port = P, params = [{<<"branch">>, esip:make_branch()}, {<<"rport">>, <<>>}]}.

contact(Sock, Host, User) ->
    {<<>>, (local_uri(Sock, Host))#uri{user = mod_asip:sip_escape(User)}, []}.
