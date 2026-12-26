%%% mod_client_access's tests, on an ejabberd started in this node
%%% (mod_client_access_tests.yml): FAST tokens in mod_auth_fast's Mnesia
%%% store, push registrations in mod_push's, sessions in ejabberd_sm. A
%%% session here is a process of the test's playing the c2s process: it
%%% opens its ejabberd_sm session and runs the module's c2s hooks with a
%%% state map shaped like ejabberd_c2s's; what the module sends it
%%% (cam_revoke, routed stanzas, casts) it handles as ejabberd_c2s would,
%%% this module standing in for ejabberd_c2s as the state's `mod`.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_client_access_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-export([send/2, stop_async/1]).

-define(HOST, <<"example.com">>).
-define(FORGET, <<"forget.example">>).
-define(NS, <<"urn:xmpp:cam:0">>).
-define(NS_TACKY, <<"https://ns.another.im/client-access/0">>).
-define(NS_TACKY_OLD, <<"urn:tacky:client-access:0">>).	% retired: never sent
-define(M, mod_client_access).

j(S) -> jid:decode(S).

ejabberd_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 60, {Name, F}}
	      || {Name, F} <- [{"the module's options, hooks and disco", fun options/0},
			       {"a SASL2 client online, hibernated and resumed", fun sessions/0},
			       {"FAST tokens: a client's and a stranger's", fun fast/0},
			       {"push registrations: a client's and a stray one", fun push/0},
			       {"revoke ends a hibernated client and its tokens", fun revoke_hibernated/0},
			       {"revoke ends a live client and its push", fun revoke_live/0},
			       {"revoke answers before it ends the asking session", fun revoke_self/0},
			       {"revoke of strays, and the refusals", fun revoke_other/0},
			       {"a password changed by a session ends the others, not it", fun password_own/0},
			       {"changed by somebody else it ends all", fun password_admin/0},
			       {"who was signing in with the old one then is out too, with the new one not", fun password_late/0},
			       {"a push registration made as its device is ended goes too", fun push_as_it_ends/0},
			       {"a change that fails, a new account, another hash: nobody", fun password_no_change/0},
			       {"the sessions end though the registrations cannot be read", fun password_store_away/0},
			       {"only the owner", fun owner_only/0},
			       {"what is remembered, and for how long", fun remembered/0},
			       {"keep_for 0: nothing remembered, no FAST, no push", fun forget_host/0},
			       {"the caps node when the agent names no software", fun caps/0},
			       {"the session's side, odd cases", fun odd_cases/0},
			       {"the store in SQL, FAST tokens in SQL, the Mnesia table copied in", fun sql_store/0}]]
     end}.

%%--------------------------------------------------------------------
%% Sessions
%%--------------------------------------------------------------------
%% Opts: ua (the SASL2 agent id; none: legacy SASL), software, device,
%% mech, ip.
session(Full) -> session(Full, #{}).
session(Full, Opts) ->
    Parent = self(),
    Pid = spawn(fun() -> session_init(Parent, Full, Opts) end),
    receive {ready, Pid} -> Pid after 5000 -> error(no_session) end.

base_state(Full, Opts) ->
    #jid{luser = U, lserver = S, lresource = R} = JID = j(Full),
    #{mod => ?MODULE, jid => JID, user => U, server => S, lserver => S, resource => R,
      ip => maps:get(ip, Opts, {{192, 0, 2, 1}, 40000}), mgmt_state => active, lang => <<"en">>,
      sid => {erlang:timestamp(), self()}, routed => []}.

session_init(Parent, Full, Opts) ->
    St0 = base_state(Full, Opts),
    UA = maps:get(ua, Opts, undefined),
    St1 = case UA of
	      undefined -> St0;
	      _ ->
		  Auth = #sasl2_authenticate{mechanism = <<"SCRAM-SHA-256">>,
					     user_agent = #sasl2_user_agent{id = UA,
									    software = maps:get(software, Opts, undefined),
									    device = maps:get(device, Opts, undefined)}},
		  ?M:c2s_handle_recv(St0, el, Auth)
	  end,
    St2 = ?M:c2s_auth_result((maps:merge(St1, maps:from_list([{cam_stream, T} || #{stream := T} <- [Opts]])))#{sasl_mech => maps:get(mech, Opts, <<"SCRAM-SHA-256">>),
				  sasl2_ua_id => UA}, true, maps:get(user, St0)),
    St3 = open(St2),
    St4 = ?M:c2s_session_opened(maps:merge(maps:without([sasl_mech, sasl2_ua_id], St3),
					   maps:from_list([{cam_stream, T} || #{bound := T} <- [Opts]]))),
    Parent ! {ready, self()},
    loop(Parent, St4).

open(#{sid := SID, user := U, server := S, resource := R, ip := IP} = St) ->
    ejabberd_sm:open_session(SID, U, S, R, 0, [{ip, IP}, {conn, c2s_tls}, {auth_module, ejabberd_auth_mnesia}]),
    St.

loop(Parent, St) ->
    receive
	{call, From, F} ->
	    {Reply, St1} = F(St),
	    From ! {reply, self(), Reply},
	    loop(Parent, St1);
	{'$gen_cast', Msg} ->
	    St1 = ?M:c2s_handle_cast(St, Msg),
	    {stop, St2} = mod_push:c2s_handle_cast(St1, Msg),
	    loop(Parent, St2);
	{route, Pkt} ->
	    loop(Parent, St#{routed => maps:get(routed, St) ++ [Pkt]});
	Msg when element(1, Msg) == cam_revoke; Msg == cam_password_changed ->
	    {stop, St1} = ?M:c2s_handle_info(St, Msg),
	    Parent ! {revoked, self(), St1},
	    finish(St1);
	{stop, Reason} ->
	    finish(St#{stop => Reason});
	_ ->
	    loop(Parent, St)
    end.

%% The end of the process, as ejabberd_c2s's: the hook, then the session.
finish(#{sid := SID, user := U, server := S, resource := R} = St) ->
    ?M:c2s_terminated(St, normal),
    ejabberd_sm:close_session(SID, U, S, R).

%% ejabberd_c2s's, for the module's revoke
send(State, Pkt) -> State#{sent => Pkt}.
stop_async(Pid) -> Pid ! stop_async_called, ok.

call(Pid, F) ->
    Pid ! {call, self(), F},
    receive {reply, Pid, R} -> R after 5000 -> error(no_reply) end.

state(Pid) -> call(Pid, fun(St) -> {St, St} end).

stop(Pid) -> stop(Pid, normal).
stop(Pid, Reason) ->
    Ref = monitor(process, Pid),
    Pid ! {stop, Reason},
    receive {'DOWN', Ref, _, _, _} -> ok after 5000 -> error(no_stop) end.

%% XEP-0198: the socket gone, the session waiting for resumption.
hibernate(Pid) ->
    call(Pid, fun(St) -> St1 = St#{mgmt_state => pending}, {ok, ?M:c2s_session_pending(St1)} end).

%% A new process takes the session over, as mod_stream_mgmt's resumption
%% does, and the old one ends.
resume(Old, Full) ->
    OldSt = state(Old),
    Parent = self(),
    New = spawn(fun() ->
			St0 = base_state(Full, #{ip => maps:get(ip, OldSt)}),
			St1 = ?M:c2s_copy_session(St0, OldSt),
			St2 = mod_push:c2s_copy_session(St1, OldSt),
			St3 = open(St2),
			St4 = ?M:c2s_session_resumed(St3),
			Parent ! {ready, self()},
			loop(Parent, St4)
		end),
    receive {ready, New} -> ok after 5000 -> error(no_resume) end,
    call(Old, fun(St) -> {ok, St#{mgmt_state => resumed}} end),
    stop(Old),
    New.

enable_push(Pid, Full, Node) ->
    call(Pid, fun(St) ->
		      IQ = #iq{type = set, id = <<"push">>, from = j(Full), to = jid:remove_resource(j(Full)),
			       sub_els = [#push_enable{jid = j(<<"push.example.com">>), node = Node}]},
		      {mod_push:process_iq(IQ), St}
	      end),
    %% the cast mod_push sends the session
    call(Pid, fun(St) -> {ok, St} end).

%%--------------------------------------------------------------------
%% Asking
%%--------------------------------------------------------------------
iq(From, To, Type, El) ->
    ?M:process_iq(#iq{type = Type, id = <<"q">>, from = j(From), to = j(To), lang = <<"en">>, sub_els = [El]}).

cam(Name, Attrs) -> #xmlel{name = Name, attrs = [{<<"xmlns">>, ?NS} | Attrs]}.

list(Full) ->
    #iq{type = result, sub_els = [#xmlel{name = <<"clients">>} = Clients]} =
	iq(Full, bare(Full), get, cam(<<"list">>, [])),
    ?assertEqual(?NS, fxml:get_tag_attr_s(<<"xmlns">>, Clients)),
    [parse(C) || #xmlel{name = <<"client">>} = C <- Clients#xmlel.children].

bare(Full) -> jid:encode(jid:remove_resource(j(Full))).

revoke(Full, Id) ->
    iq(Full, bare(Full), set, cam(<<"revoke">>, [{<<"id">>, Id}])).

%% Each client's extension elements are in https://ns.another.im/client-access/0
%% alone: none in libtacky 1.2.x's retired urn:tacky name.
parse(C) ->
    ?assertEqual([], [E || #xmlel{} = E <- C#xmlel.children,
			   fxml:get_tag_attr_s(<<"xmlns">>, E) == ?NS_TACKY_OLD]),
    parse(C, ?NS_TACKY).

parse(C, NsTacky) ->
    Text = fun(Path) -> case fxml:get_path_s(C, Path) of <<>> -> none; V -> V end end,
    [Auth] = [A || #xmlel{name = <<"auth">>} = A <- C#xmlel.children],
    #{id => fxml:get_tag_attr_s(<<"id">>, C),
      type => fxml:get_tag_attr_s(<<"type">>, C),
      connected => fxml:get_tag_attr_s(<<"connected">>, C),
      first => Text([{elem, <<"first-seen">>}, cdata]),
      last => Text([{elem, <<"last-seen">>}, cdata]),
      auth => [N || #xmlel{name = N} <- Auth#xmlel.children],
      permission => fxml:get_path_s(C, [{elem, <<"permission">>}, {attr, <<"status">>}]),
      software => Text([{elem, <<"user-agent">>}, {elem, <<"software">>}, cdata]),
      device => Text([{elem, <<"user-agent">>}, {elem, <<"device">>}, cdata]),
      uri => Text([{elem, <<"user-agent">>}, {elem, <<"uri">>}, cdata]),
      sessions => [maps:from_list([{K, V} || {K, V} <- E#xmlel.attrs, K /= <<"xmlns">>])
		   || #xmlel{name = <<"session">>} = E <- C#xmlel.children,
		      fxml:get_tag_attr_s(<<"xmlns">>, E) == NsTacky],
      push => [fxml:get_tag_attr_s(<<"service">>, E)
	       || #xmlel{name = <<"push">>} = E <- C#xmlel.children,
		  fxml:get_tag_attr_s(<<"xmlns">>, E) == NsTacky],
      address => [fxml:get_tag_attr_s(<<"ip">>, E)
		  || #xmlel{name = <<"last-address">>} = E <- C#xmlel.children,
		     fxml:get_tag_attr_s(<<"xmlns">>, E) == NsTacky]}.

by_device(Device, Clients) ->
    [C] = [C || #{device := D} = C <- Clients, D == Device],
    C.

by_id(Id, Clients) ->
    [C || #{id := I} = C <- Clients, I == Id].

sha(UA) -> crypto:hash(sha256, UA).

set_token(U, S, UA, Expires) ->
    ok = mod_auth_fast_mnesia:set_token(S, U, <<"N", (sha(UA))/binary>>, current, <<"tok-", UA/binary>>,
					 erlang:system_time(second) + Expires).

has_token(U, S, UA) ->
    mod_auth_fast_mnesia:get_tokens(S, U, <<"N", (sha(UA))/binary>>) /= [].

recent(Stamp) ->
    {ok, T} = {ok, calendar:rfc3339_to_system_time(binary_to_list(Stamp))},
    abs(erlang:system_time(second) - T) < 30.

reset(U, S) ->
    [stop(Pid) || {_, Info} <- ejabberd_sm:get_user_info(U, S),
		  Pid <- [proplists:get_value(pid, Info)], is_process_alive(Pid)],
    [ejabberd_sm:close_session({Ts, Pid}, U, S, R)
     || {R, Info} <- ejabberd_sm:get_user_info(U, S),
	{Ts, Pid} <- [{proplists:get_value(ts, Info), proplists:get_value(pid, Info)}]],
    mod_auth_fast_mnesia:del_tokens(S, U),
    gen_mod:is_loaded(S, mod_push) andalso mod_push:remove_user(U, S),
    ?M:remove_user(U, S),
    ok.

%%--------------------------------------------------------------------
%% The tests
%%--------------------------------------------------------------------
options() ->
    ?assertMatch(#{desc := [_], opts := [_, _, _]}, ?M:mod_doc()),
    ?assertEqual([{keep_for, 2592000000}, {store_ip, false}, {db_type, mnesia}], ?M:mod_options(?HOST)),
    ?assert(is_function(?M:mod_opt_type(db_type))),
    ?assertEqual([{mod_auth_fast, soft}, {mod_push, soft}], ?M:depends(?HOST, [])),
    ?assertEqual(ok, ?M:reload(?HOST, #{}, #{})),
    ?assert(gen_mod:is_loaded(?HOST, ?M)),
    ?assertEqual(true, ?M:store_ip(?HOST)),
    ?assertEqual(2592000, ?M:keep_for(?HOST)),
    ?assertEqual(0, ?M:keep_for(?FORGET)),
    %% the account's disco#info, for its owner only
    Ann = j(<<"ann@example.com/laptop">>), AnnBare = j(<<"ann@example.com">>),
    Bob = j(<<"bob@example.com/home">>),
    ?assertEqual({result, [?NS, <<"x">>]}, ?M:disco_sm_features({result, [<<"x">>]}, Ann, AnnBare, <<>>, <<"en">>)),
    ?assertEqual({result, [?NS]}, ?M:disco_sm_features(empty, Ann, AnnBare, <<>>, <<"en">>)),
    ?assertEqual(empty, ?M:disco_sm_features(empty, Bob, AnnBare, <<>>, <<"en">>)),
    ?assertEqual(empty, ?M:disco_sm_features(empty, Ann, AnnBare, <<"node">>, <<"en">>)),
    ?assertEqual({error, x}, ?M:disco_sm_features({error, x}, Ann, AnnBare, <<>>, <<"en">>)),
    %% through mod_disco's own hook run
    {result, Features} = ejabberd_hooks:run_fold(disco_sm_features, ?HOST, empty, [Ann, AnnBare, <<>>, <<"en">>]),
    ?assert(lists:member(?NS, Features)),
    %% the request element is handed through as it is
    El = cam(<<"list">>, []),
    ?assertEqual(El, ?M:decode_iq_subel(El)),
    %% registered on the account's bare JID
    ?assertMatch([{_, ?M, process_iq}], ets:lookup(ejabberd_sm, {?HOST, ?NS})).

sessions() ->
    reset(<<"ann">>, ?HOST),
    Laptop = session(<<"ann@example.com/laptop">>,
		     #{ua => <<"ua-laptop">>, software => <<"another.im">>, device => <<"Ann's laptop">>}),
    [C] = list(<<"ann@example.com/laptop">>),
    ?assertMatch(#{type := <<"session">>, connected := <<"true">>, auth := [<<"password">>],
		   permission := <<"unrestricted">>, software := <<"another.im">>,
		   device := <<"Ann's laptop">>, uri := none, push := [], address := []}, C),
    ?assertEqual($c, binary:first(maps:get(id, C))),
    ?assertEqual(?M:client_id(<<"ann">>, ?HOST, sha(<<"ua-laptop">>)), maps:get(id, C)),
    ?assert(recent(maps:get(first, C))),
    ?assert(recent(maps:get(last, C))),
    [S] = maps:get(sessions, C),
    ?assertMatch(#{<<"resource">> := <<"laptop">>, <<"ip">> := <<"192.0.2.1">>, <<"state">> := <<"online">>,
		   <<"conn">> := <<"c2s_tls">>}, S),
    ?assert(recent(maps:get(<<"since">>, S))),
    %% a phone from an IPv4-mapped address, signed in by FAST
    Phone = session(<<"ann@example.com/phone">>,
		    #{ua => <<"ua-phone">>, device => <<"Pixel">>, mech => <<"HT-SHA-256-NONE">>,
		      ip => {{0, 0, 0, 0, 0, 16#ffff, 16#c000, 16#0202}, 5000}}),
    P = by_device(<<"Pixel">>, list(<<"ann@example.com/laptop">>)),
    ?assertMatch(#{software := none, auth := [], permission := <<"unrestricted">>,
		   sessions := [#{<<"ip">> := <<"192.0.2.2">>, <<"state">> := <<"online">>}]}, P),
    %% hibernated: still connected (XEP-0494's "active"), its state said
    hibernate(Phone),
    P2 = by_device(<<"Pixel">>, list(<<"ann@example.com/laptop">>)),
    ?assertMatch(#{type := <<"session">>, connected := <<"true">>,
		   sessions := [#{<<"state">> := <<"hibernated">>}]}, P2),
    ?assert(recent(maps:get(last, P2))),
    %% resumed in a new process: the same client, online again
    Phone2 = resume(Phone, <<"ann@example.com/phone">>),
    P3 = by_device(<<"Pixel">>, list(<<"ann@example.com/laptop">>)),
    ?assertEqual(maps:get(id, P), maps:get(id, P3)),
    ?assertMatch(#{sessions := [#{<<"state">> := <<"online">>}]}, P3),
    ?assertEqual(2, length(list(<<"ann@example.com/laptop">>))),
    stop(Phone2),
    %% one agent bound twice (two resources): one client, two sessions
    Twin1 = session(<<"ann@example.com/twin1">>, #{ua => <<"ua-twin">>, device => <<"Twin">>}),
    Twin2 = session(<<"ann@example.com/twin2">>, #{ua => <<"ua-twin">>, device => <<"Twin">>}),
    T = by_device(<<"Twin">>, list(<<"ann@example.com/laptop">>)),
    ?assertEqual([<<"twin1">>, <<"twin2">>], lists:sort([maps:get(<<"resource">>, X) || X <- maps:get(sessions, T)])),
    stop(Twin1), stop(Twin2),
    mod_client_access:forget(<<"ann">>, ?HOST, maps:get(id, T)),
    stop(Laptop),
    %% both gone: remembered, not connected, the address kept (store_ip)
    Offline = list(<<"ann@example.com/other">>),
    ?assertEqual(2, length(Offline)),
    [?assertMatch(#{type := <<"access">>, connected := <<"false">>, sessions := []}, O) || O <- Offline],
    ?assertMatch(#{address := [<<"192.0.2.2">>]}, by_device(<<"Pixel">>, Offline)),
    ?assertMatch(#{auth := [<<"password">>], software := <<"another.im">>},
		 by_device(<<"Ann's laptop">>, Offline)).

fast() ->
    reset(<<"ann">>, ?HOST),
    Phone = session(<<"ann@example.com/phone">>, #{ua => <<"ua-phone">>, device => <<"Pixel">>}),
    set_token(<<"ann">>, ?HOST, <<"ua-phone">>, 3600),
    ?assertMatch(#{auth := [<<"fast">>, <<"password">>]}, by_device(<<"Pixel">>, list(<<"ann@example.com/phone">>))),
    stop(Phone),
    [P] = list(<<"ann@example.com/x">>),
    ?assertMatch(#{type := <<"access">>, connected := <<"false">>, auth := [<<"fast">>, <<"password">>],
		   permission := <<"unrestricted">>}, P),
    %% tokens of an agent never seen here (before the module ran), and an
    %% expired one, which is not access
    set_token(<<"ann">>, ?HOST, <<"ua-old">>, 3600),
    set_token(<<"ann">>, ?HOST, <<"ua-gone">>, -10),
    ok = mod_auth_fast_mnesia:set_token(?HOST, <<"ann">>, <<"N", (sha(<<"ua-old">>))/binary>>, next,
					<<"tok-next">>, erlang:system_time(second) + 3600),
    Clients = list(<<"ann@example.com/x">>),
    ?assertEqual(2, length(Clients)),
    [Old] = by_id(?M:client_id(<<"ann">>, ?HOST, sha(<<"ua-old">>)), Clients),
    ?assertMatch(#{type := <<"access">>, connected := <<"false">>, auth := [<<"fast">>],
		   permission := <<"unrestricted">>, software := none, device := none, last := none}, Old),
    ?assert(recent(maps:get(first, Old))),
    ?assertEqual([], by_id(?M:client_id(<<"ann">>, ?HOST, sha(<<"ua-gone">>)), Clients)).

push() ->
    reset(<<"ann">>, ?HOST),
    Laptop = session(<<"ann@example.com/laptop">>, #{ua => <<"ua-laptop">>, device => <<"Laptop">>}),
    enable_push(Laptop, <<"ann@example.com/laptop">>, <<"node-laptop">>),
    ?assertMatch(#{push := [<<"push.example.com">>]}, by_device(<<"Laptop">>, list(<<"ann@example.com/laptop">>))),
    stop(Laptop),
    %% remembered with its registration
    ?assertMatch([#{device := <<"Laptop">>, push := [<<"push.example.com">>]}], list(<<"ann@example.com/x">>)),
    %% a legacy client (no SASL2 agent) registers and goes: its
    %% registration is a client of its own
    Old = session(<<"ann@example.com/old">>),
    [OldC] = [C || #{device := none} = C <- list(<<"ann@example.com/x">>)],
    ?assertEqual($s, binary:first(maps:get(id, OldC))),
    enable_push(Old, <<"ann@example.com/old">>, <<"node-old">>),
    stop(Old),
    Clients = list(<<"ann@example.com/x">>),
    ?assertEqual(2, length(Clients)),
    [Stray] = [C || #{device := none} = C <- Clients],
    ?assertEqual($p, binary:first(maps:get(id, Stray))),
    ?assertMatch(#{type := <<"access">>, connected := <<"false">>, auth := [], permission := <<"restricted">>,
		   push := [<<"push.example.com">>], last := none}, Stray),
    ?assert(recent(maps:get(first, Stray))).

revoke_hibernated() ->
    reset(<<"ann">>, ?HOST),
    Laptop = session(<<"ann@example.com/laptop">>, #{ua => <<"ua-laptop">>, device => <<"Laptop">>}),
    Phone = session(<<"ann@example.com/phone">>, #{ua => <<"ua-phone">>, device => <<"Pixel">>}),
    set_token(<<"ann">>, ?HOST, <<"ua-phone">>, 3600),
    set_token(<<"ann">>, ?HOST, <<"ua-laptop">>, 3600),
    hibernate(Phone),
    #{id := Id} = by_device(<<"Pixel">>, list(<<"ann@example.com/laptop">>)),
    ?assertMatch(#iq{type = result, sub_els = []}, revoke_routed(<<"ann@example.com/laptop">>, Laptop, Id)),
    St = receive {revoked, Phone, S} -> S after 5000 -> error(not_revoked) end,
    %% ended as a resumption that timed out: not resumable
    ?assertMatch(#{mgmt_state := timeout, cam_revoked := true,
		   stop_reason := {stream, {out, #stream_error{reason = 'policy-violation'}}}}, St),
    wait_down(Phone),
    ?assertNot(has_token(<<"ann">>, ?HOST, <<"ua-phone">>)),
    ?assert(has_token(<<"ann">>, ?HOST, <<"ua-laptop">>)),
    ?assertMatch([#{device := <<"Laptop">>}], list(<<"ann@example.com/laptop">>)),
    ?assertEqual(offline, ejabberd_sm:get_user_info(<<"ann">>, ?HOST, <<"phone">>)),
    stop(Laptop).

%% The revoke as a session's own iq: the answer routed to it.
revoke_routed(Full, Pid, Id) ->
    ?assertEqual(ignore, revoke(Full, Id)),
    #{routed := Routed} = state(Pid),
    [R] = [I || #iq{id = <<"q">>} = I <- Routed],
    R.

wait_down(Pid) ->
    Ref = monitor(process, Pid),
    receive {'DOWN', Ref, _, _, _} -> ok after 5000 -> error(still_up) end.

revoke_live() ->
    reset(<<"ann">>, ?HOST),
    Laptop = session(<<"ann@example.com/laptop">>, #{ua => <<"ua-laptop">>, device => <<"Laptop">>}),
    Tablet = session(<<"ann@example.com/tablet">>, #{ua => <<"ua-tablet">>, device => <<"Tablet">>}),
    enable_push(Tablet, <<"ann@example.com/tablet">>, <<"node-tablet">>),
    enable_push(Laptop, <<"ann@example.com/laptop">>, <<"node-laptop">>),
    #{id := Id} = by_device(<<"Tablet">>, list(<<"ann@example.com/laptop">>)),
    ?assertMatch(#iq{type = result}, revoke_routed(<<"ann@example.com/laptop">>, Laptop, Id)),
    St = receive {revoked, Tablet, S} -> S after 5000 -> error(not_revoked) end,
    ?assertMatch(#{sent := #stream_error{reason = 'policy-violation'}, mgmt_state := active}, St),
    wait_down(Tablet),
    %% its registration gone, the laptop's kept; and not remembered again
    %% by its session's end
    {ok, Pushes} = mod_push_mnesia:lookup_sessions(<<"ann">>, ?HOST),
    ?assertEqual([<<"node-laptop">>], [N || {_, _, N, _} <- Pushes]),
    ?assertMatch([#{device := <<"Laptop">>, push := [<<"push.example.com">>]}], list(<<"ann@example.com/laptop">>)),
    ?assertEqual([], by_id(Id, list(<<"ann@example.com/laptop">>))),
    stop(Laptop).

password_own() ->
    account(<<"ann">>, ?HOST),
    [Laptop, Phone, Tablet] =
	[session(<<"ann@example.com/", R/binary>>, #{ua => <<"ua-", R/binary>>, device => R}) || R <- [<<"laptop">>, <<"phone">>, <<"tablet">>]],
    Old = session(<<"ann@example.com/old">>),
    [enable_push(P, <<"ann@example.com/", R/binary>>, <<"node-", R/binary>>)
     || {P, R} <- [{Laptop, <<"laptop">>}, {Phone, <<"phone">>}, {Tablet, <<"tablet">>}, {Old, <<"old">>}]],
    [set_token(<<"ann">>, ?HOST, UA, 3600) || UA <- [<<"ua-laptop">>, <<"ua-phone">>, <<"ua-gone">>]],
    hibernate(Phone),
    ok = call(Laptop, fun(St) -> {ejabberd_auth:set_password(<<"ann">>, ?HOST, <<"new">>), St} end),
    Ended = fun(P) -> receive {revoked, P, S} -> S after 5000 -> error(not_ended) end end,
    ?assertMatch(#{mgmt_state := timeout, stop_reason := {stream, {out, #stream_error{reason = 'reset'}}}}, Ended(Phone)),
    [?assertMatch(#{mgmt_state := active, sent := #stream_error{reason = 'reset'}}, Ended(P)) || P <- [Tablet, Old]],
    [wait_down(P) || P <- [Phone, Tablet, Old]],
    ?assertNot(is_map_key(sent, state(Laptop))),
    {ok, Pushes} = mod_push_mnesia:lookup_sessions(<<"ann">>, ?HOST),
    ?assertEqual([<<"node-laptop">>], [N || {_, _, N, _} <- Pushes]),
    ?assertMatch([#{device := <<"laptop">>, connected := <<"true">>, auth := [<<"password">>],
		    push := [<<"push.example.com">>]}], list(<<"ann@example.com/laptop">>)),
    stop(Laptop).

password_admin() ->
    account(<<"ann">>, ?HOST),
    account(<<"bob">>, ?HOST),
    Laptop = session(<<"ann@example.com/laptop">>, #{ua => <<"ua-laptop">>, device => <<"Laptop">>}),
    Bob = session(<<"bob@example.com/x">>, #{ua => <<"ua-bob">>, device => <<"Bob">>}),
    enable_push(Laptop, <<"ann@example.com/laptop">>, <<"node-laptop">>),
    %% bob's session is no session of ann's
    ok = call(Bob, fun(St) -> {ejabberd_auth:set_password(<<"ann">>, ?HOST, <<"new">>), St} end),
    receive {revoked, Laptop, _} -> ok after 5000 -> error(not_ended) end,
    wait_down(Laptop),
    ?assertEqual([], list(<<"ann@example.com/x">>)),
    ?assertMatch([#{device := <<"Bob">>}], list(<<"bob@example.com/x">>)),
    stop(Bob),
    reset(<<"bob">>, ?HOST).

password_late() ->
    account(<<"ann">>, ?HOST),
    Began = fun() -> maps:get(cam_stream, ?M:c2s_stream_started(#{}, #stream_start{})) end,
    ?assertEqual(#{stream_authenticated => true}, ?M:c2s_stream_started(#{stream_authenticated => true}, #stream_start{})),
    Before = Began(),
    St = #{mod => ?MODULE, user => <<"ann">>, lserver => ?HOST, mgmt_state => active, sasl_mech => <<"SCRAM-SHA-256">>, sasl2_ua_id => <<"ua-late">>},
    Laptop = session(<<"ann@example.com/laptop">>, #{ua => <<"ua-laptop">>, device => <<"Laptop">>, stream => Before}),
    ?assertNot(is_map_key(sent, ?M:c2s_auth_result(St#{cam_stream => Before}, true, <<"ann">>))),
    timer:sleep(5),
    ok = call(Laptop, fun(L) -> {ejabberd_auth:set_password(<<"ann">>, ?HOST, <<"new">>), L} end),
    timer:sleep(5),
    After = Began(),
    %% signs in on a stream from before: sent away, on a later one not
    ?assertMatch(#{sent := #stream_error{reason = 'reset'}}, ?M:c2s_auth_result(St#{cam_stream => Before}, true, <<"ann">>)),
    ?assertNot(is_map_key(sent, ?M:c2s_auth_result(St#{cam_stream => After}, true, <<"ann">>))),
    ?assertNot(is_map_key(sent, ?M:c2s_auth_result(St#{cam_stream => Before}, true, <<"bob">>))),
    %% had signed in, is given a token only now
    Inline = fun(T) -> set_token(<<"ann">>, ?HOST, <<"ua-late">>, 3600),
		       Acc = {St#{cam_stream => T}, [], []},
		       ?assertEqual(Acc, ?M:c2s_handle_sasl2_inline(Acc)),
		       has_token(<<"ann">>, ?HOST, <<"ua-late">>)
	     end,
    ?assertNot(Inline(Before)),
    ?assert(Inline(After)),
    ?assertEqual({#{}, [], []}, ?M:c2s_handle_sasl2_inline({#{}, [], []})),
    %% had signed in, binds only now, however late
    Late = session(<<"ann@example.com/late">>, #{ua => <<"ua-late">>, device => <<"Late">>, bound => Before}),
    receive {revoked, Late, _} -> ok after 5000 -> error(not_ended) end,
    New = session(<<"ann@example.com/new">>, #{ua => <<"ua-new">>, device => <<"New">>, stream => After}),
    %% the session that made the change stays, with its next stream too
    hibernate(Laptop),
    Laptop1 = resume(Laptop, <<"ann@example.com/laptop">>),
    receive {revoked, _, _} -> error(another_ended) after 300 -> ok end,
    [stop(P) || P <- [Laptop1, New]].

%% a registration made as the end is on its way
push_as_it_ends() ->
    account(<<"ann">>, ?HOST),
    Old = session(<<"ann@example.com/old">>),
    enable_push(Old, <<"ann@example.com/old">>, <<"node-one">>),
    call(Old, fun(St) ->
		      ejabberd_cluster:send(self(), cam_password_changed),
		      IQ = #iq{type = set, id = <<"push">>, from = j(<<"ann@example.com/old">>), to = j(<<"ann@example.com">>),
			       sub_els = [#push_enable{jid = j(<<"push.example.com">>), node = <<"node-two">>}]},
		      {mod_push:process_iq(IQ), St}
	      end),
    receive {revoked, Old, _} -> ok after 5000 -> error(not_ended) end,
    wait_down(Old),
    ?assertEqual({ok, []}, mod_push_mnesia:lookup_sessions(<<"ann">>, ?HOST)).

password_no_change() ->
    account(<<"ann">>, ?HOST),
    Laptop = session(<<"ann@example.com/laptop">>, #{ua => <<"ua-laptop">>, device => <<"Laptop">>}),
    ?assertMatch({error, _}, ejabberd_auth:set_password(<<"ann">>, ?HOST, <<>>)),
    ?assertMatch({error, _}, ejabberd_auth:try_register(<<"ann">>, ?HOST, <<"other">>)),
    _ = ejabberd_auth:set_password_instance(<<"ann">>, ?HOST, <<"secret">>),
    receive {revoked, Laptop, _} -> error(ended) after 300 -> ok end,
    ?assertMatch([#{device := <<"Laptop">>}], list(<<"ann@example.com/laptop">>)),
    stop(Laptop).

password_store_away() ->
    account(<<"ann">>, <<"sql.example">>),
    Laptop = session(<<"ann@sql.example/laptop">>, #{ua => <<"ua-laptop">>, device => <<"Laptop">>}),
    Rename = fun(A, B) -> {updated, _} = ejabberd_sql:sql_query(<<"sql.example">>, [<<"alter table ", A/binary, " rename to ", B/binary>>]) end,
    Rename(<<"client_access">>, <<"away">>),
    try
	ok = ejabberd_auth:set_password(<<"ann">>, <<"sql.example">>, <<"new">>),
	receive {revoked, Laptop, _} -> ok after 5000 -> error(not_ended) end
    after
	Rename(<<"away">>, <<"client_access">>)
    end,
    wait_down(Laptop).

%% USER anew, with a password
account(User, Host) ->
    ejabberd_auth:remove_user(User, Host),
    ok = ejabberd_auth:try_register(User, Host, <<"secret">>),
    Host /= ?HOST orelse reset(User, Host).

revoke_self() ->
    reset(<<"ann">>, ?HOST),
    Laptop = session(<<"ann@example.com/laptop">>, #{ua => <<"ua-laptop">>, device => <<"Laptop">>}),
    #{id := Id} = by_device(<<"Laptop">>, list(<<"ann@example.com/laptop">>)),
    ?assertEqual(ignore, revoke(<<"ann@example.com/laptop">>, Id)),
    St = receive {revoked, Laptop, S} -> S after 5000 -> error(not_revoked) end,
    %% the answer reached the session before the end did
    ?assertMatch([#iq{type = result, id = <<"q">>}], maps:get(routed, St)),
    wait_down(Laptop),
    ?assertEqual([], list(<<"ann@example.com/x">>)).

revoke_other() ->
    reset(<<"ann">>, ?HOST),
    set_token(<<"ann">>, ?HOST, <<"ua-old">>, 3600),
    Old = session(<<"ann@example.com/old">>),
    enable_push(Old, <<"ann@example.com/old">>, <<"node-old">>),
    stop(Old),
    Clients = list(<<"ann@example.com/x">>),
    ?assertEqual(2, length(Clients)),
    [?assertEqual(ignore, revoke(<<"ann@example.com/x">>, Id)) || #{id := Id} <- Clients],
    ?assertEqual([], list(<<"ann@example.com/x">>)),
    ?assertNot(has_token(<<"ann">>, ?HOST, <<"ua-old">>)),
    ?assertEqual({ok, []}, mod_push_mnesia:lookup_sessions(<<"ann">>, ?HOST)),
    %% refusals
    Err = fun(#iq{type = error} = IQ) -> (xmpp:get_error(IQ))#stanza_error.reason end,
    ?assertEqual('item-not-found', Err(revoke(<<"ann@example.com/x">>, <<"cnope">>))),
    ?assertEqual('bad-request', Err(iq(<<"ann@example.com/x">>, <<"ann@example.com">>, set, cam(<<"revoke">>, [])))),
    ?assertEqual('bad-request', Err(iq(<<"ann@example.com/x">>, <<"ann@example.com">>, get, cam(<<"revoke">>, [{<<"id">>, <<"c">>}])))),
    ?assertEqual('bad-request', Err(iq(<<"ann@example.com/x">>, <<"ann@example.com">>, set, cam(<<"list">>, [])))),
    ?assertEqual('bad-request', Err(iq(<<"ann@example.com/x">>, <<"ann@example.com">>, get, cam(<<"other">>, [])))).

owner_only() ->
    reset(<<"ann">>, ?HOST),
    Laptop = session(<<"ann@example.com/laptop">>, #{ua => <<"ua-laptop">>, device => <<"Laptop">>}),
    [#{id := Id}] = list(<<"ann@example.com/laptop">>),
    Err = fun(#iq{type = error} = IQ) -> (xmpp:get_error(IQ))#stanza_error.reason end,
    ?assertEqual(forbidden, Err(iq(<<"bob@example.com/home">>, <<"ann@example.com">>, get, cam(<<"list">>, [])))),
    ?assertEqual(forbidden, Err(iq(<<"bob@example.com/home">>, <<"ann@example.com">>, set,
				  cam(<<"revoke">>, [{<<"id">>, Id}])))),
    ?assertEqual(forbidden, Err(iq(<<"ann@forget.example/x">>, <<"ann@example.com">>, get, cam(<<"list">>, [])))),
    ?assertEqual(forbidden, Err(iq(<<"example.com">>, <<"ann@example.com">>, get, cam(<<"list">>, [])))),
    %% bob's list is bob's
    ?assertEqual([], list(<<"bob@example.com/home">>)),
    ?assertMatch([#{id := Id}], list(<<"ann@example.com/laptop">>)),
    stop(Laptop).

remembered() ->
    reset(<<"ann">>, ?HOST),
    Now = erlang:system_time(second),
    Old = #{ua => sha(<<"ua-ancient">>), device => <<"Ancient">>, first => Now - 90 * 86400,
	    last => Now - 31 * 86400, auth => [password]},
    Recent = #{ua => sha(<<"ua-recent">>), device => <<"Recent">>, first => Now - 10 * 86400,
	       last => Now - 86400, auth => [password, grant]},
    Grant = #{ua => sha(<<"ua-grant">>), device => <<"Grant">>, first => Now, last => Now, auth => [grant]},
    Bare = #{first => Now, last => Now, auth => []},
    mnesia:dirty_write({client_access, {<<"ann">>, ?HOST},
			#{<<"cold">> => Old, <<"crecent">> => Recent, <<"cgrant">> => Grant, <<"cbare">> => Bare}}),
    Clients = list(<<"ann@example.com/x">>),
    %% past keep_for (30 days): not listed
    ?assertEqual([<<"cbare">>, <<"cgrant">>, <<"crecent">>], [I || #{id := I} <- Clients]),
    ?assertMatch([#{permission := <<"unrestricted">>, auth := [<<"password">>, <<"grant">>]}],
		 by_id(<<"crecent">>, Clients)),
    ?assertMatch([#{permission := <<"normal">>, auth := [<<"grant">>]}], by_id(<<"cgrant">>, Clients)),
    ?assertMatch([#{permission := <<"unrestricted">>, auth := []}], by_id(<<"cbare">>, Clients)),
    %% and dropped at the next write
    S = session(<<"ann@example.com/new">>, #{ua => <<"ua-new">>, device => <<"New">>,
					      mech => <<"OAUTHBEARER">>}),
    {client_access, _, Stored} = hd(mnesia:dirty_read(client_access, {<<"ann">>, ?HOST})),
    ?assertNot(maps:is_key(<<"cold">>, Stored)),
    ?assertMatch(#{auth := [<<"grant">>], permission := <<"unrestricted">>}, by_device(<<"New">>, list(<<"ann@example.com/new">>))),
    stop(S),
    ?assertMatch(#{auth := [<<"grant">>], permission := <<"normal">>}, by_device(<<"New">>, list(<<"ann@example.com/x">>))),
    %% the account removed: nothing remembered
    ?assertEqual(ok, ?M:remove_user(<<"ann">>, ?HOST)),
    ?assertEqual([], mnesia:dirty_read(client_access, {<<"ann">>, ?HOST})),
    %% a store that fails is said, not raised
    ?assertMatch({error, _}, ?M:change(<<"ann">>, ?HOST, fun(_) -> mnesia:abort(broken) end)).

forget_host() ->
    reset(<<"ann">>, ?FORGET),
    Phone = session(<<"ann@forget.example/phone">>, #{ua => <<"ua-phone">>, device => <<"Pixel">>}),
    [C] = list(<<"ann@forget.example/phone">>),
    ?assertMatch(#{type := <<"session">>, device := <<"Pixel">>, auth := [<<"password">>]}, C),
    Other = session(<<"ann@forget.example/other">>, #{ua => <<"ua-other">>, device => <<"Other">>}),
    stop(Other),
    %% the one gone is not remembered
    ?assertMatch([#{device := <<"Pixel">>}], list(<<"ann@forget.example/phone">>)),
    ?assertEqual([], mnesia:dirty_read(client_access, {<<"ann">>, ?FORGET})),
    ?assertEqual(#{}, ?M:stored(<<"ann">>, ?FORGET, erlang:system_time(second))),
    ?assertEqual(ok, ?M:change(<<"ann">>, ?FORGET, fun(_) -> error(not_called) end)),
    %% no FAST, no push on this host
    ?assertNot(?M:has_fast(<<"ann">>, ?FORGET, sha(<<"ua-phone">>))),
    ?assertEqual([], ?M:fast_orphans(<<"ann">>, ?FORGET, 0)),
    ?assertEqual([], ?M:pushes(<<"ann">>, ?FORGET)),
    ?assertEqual(ignore, revoke(<<"ann@forget.example/x">>, maps:get(id, C))),
    receive {revoked, Phone, _} -> ok after 5000 -> error(not_revoked) end,
    wait_down(Phone),
    ?assertEqual([], list(<<"ann@forget.example/x">>)).

caps() ->
    reset(<<"ann">>, ?HOST),
    Gajim = session(<<"ann@example.com/gajim">>, #{ua => <<"ua-gajim">>, device => <<"Desk">>}),
    Presence = fun(Els) ->
		       call(Gajim, fun(St) ->
					   {P, St1} = ?M:c2s_self_presence({#presence{sub_els = Els}, St}),
					   {P, St1}
				   end)
	       end,
    Presence([]),
    ?assertMatch(#{uri := none}, by_device(<<"Desk">>, list(<<"ann@example.com/gajim">>))),
    Presence([#caps{node = <<"https://gajim.org">>, version = <<"v">>, hash = <<"sha-1">>}]),
    ?assertMatch(#{uri := <<"https://gajim.org">>}, by_device(<<"Desk">>, list(<<"ann@example.com/gajim">>))),
    %% the first is kept
    Presence([#caps{node = <<"https://other.example">>, version = <<"v">>, hash = <<"sha-1">>}]),
    ?assertMatch(#{uri := <<"https://gajim.org">>}, by_device(<<"Desk">>, list(<<"ann@example.com/gajim">>))),
    stop(Gajim),
    ?assertMatch([#{uri := <<"https://gajim.org">>}], list(<<"ann@example.com/x">>)),
    %% a caps node with no node
    Legacy = session(<<"ann@example.com/legacy">>),
    call(Legacy, fun(St) -> {ok, element(2, ?M:c2s_self_presence({#presence{sub_els = [#caps{node = <<>>}]}, St}))} end),
    ?assertMatch([#{uri := none}], [C || #{sessions := [_]} = C <- list(<<"ann@example.com/legacy">>)]),
    stop(Legacy).

odd_cases() ->
    St = #{lserver => ?HOST},
    %% hooks on a state that is not (or no longer) one of the module's
    ?assertEqual(St, ?M:c2s_handle_recv(St, el, #iq{})),
    ?assertEqual(St, ?M:c2s_auth_result(St, {false, bad}, <<"ann">>)),
    ?assertEqual(St, ?M:c2s_session_opened(St)),
    ?assertEqual(St, ?M:c2s_copy_session(St, #{})),
    ?assertEqual(St, ?M:c2s_session_resumed(St)),
    ?assertEqual(St, ?M:c2s_session_pending(St)),
    ?assertEqual({p, St}, ?M:c2s_self_presence({p, St})),
    ?assertEqual(St, ?M:c2s_handle_cast(St, {push_enable, x})),
    ?assertEqual(St, ?M:c2s_handle_info(St, other)),
    ?assertEqual(St, ?M:c2s_terminated(St, normal)),
    ?assertEqual(#{cam_revoked => true}, ?M:c2s_terminated(#{cam_revoked => true}, normal)),
    %% how a session signed in
    ?assertEqual([password], ?M:auth_kind(<<"SCRAM-SHA-1">>)),
    ?assertEqual([password], ?M:auth_kind(<<"PLAIN">>)),
    ?assertEqual([], ?M:auth_kind(<<"HT-SHA-256-ENDP">>)),
    ?assertEqual([grant], ?M:auth_kind(<<"X-OAUTH2">>)),
    ?assertEqual([], ?M:auth_kind(<<"EXTERNAL">>)),
    ?assertEqual([], ?M:auth_kind(<<"ANONYMOUS">>)),
    ?assertEqual([], ?M:auth_kind(<<>>)),
    ?assertEqual(undefined, ?M:nonempty(<<>>)),
    %% addresses
    ?assertEqual(<<"2001:db8::1">>, ?M:ip({{16#2001, 16#db8, 0, 0, 0, 0, 0, 1}, 1})),
    ?assertEqual(undefined, ?M:ip(undefined)),
    ?assertEqual(undefined, ?M:ip({local, 0})),
    ?assertEqual(1000001, ?M:ts_s({1, 1, 5})),
    %% bringing up to date a client no longer remembered writes nothing
    ?assertEqual(ok, ?M:update(<<"dave">>, ?HOST, <<"cnone">>, fun(_) -> error(not_called) end)),
    ?assertEqual([], mnesia:dirty_read(client_access, {<<"dave">>, ?HOST})),
    ?assert(?M:ts_s(undefined) >= erlang:system_time(second) - 1),
    %% a session opened before the module ran: listed by its resource
    reset(<<"carol">>, ?HOST),
    SID = {erlang:timestamp(), self()},
    ejabberd_sm:open_session(SID, <<"carol">>, ?HOST, <<"old">>, 0, [{ip, {{198, 51, 100, 1}, 1}}]),
    [C] = list(<<"carol@example.com/old">>),
    ?assertMatch(#{type := <<"session">>, auth := [], sessions := [#{<<"resource">> := <<"old">>,
								  <<"ip">> := <<"198.51.100.1">>}]}, C),
    ?assertEqual($s, binary:first(maps:get(id, C))),
    ejabberd_sm:close_session(SID, <<"carol">>, ?HOST, <<"old">>).

%% sql.example: the clients in SQL, a row each, a change writing only its
%% own; FAST tokens in mod_auth_fast's SQL store, a stranger's found there
%% too. An old Mnesia table's records of the host are copied in once and
%% deleted there; the table goes with its last record when no host keeps
%% it in Mnesia.
-define(SQL, <<"sql.example">>).
sql_store() ->
    reset(<<"ann">>, ?SQL),
    Phone = session(<<"ann@sql.example/phone">>, #{ua => <<"ua-phone">>, device => <<"Pixel">>}),
    Exp = erlang:system_time(second) + 3600,
    ok = mod_auth_fast_sql:set_token(?SQL, <<"ann">>, <<"N", (sha(<<"ua-phone">>))/binary>>, current, <<"t1">>, Exp),
    ok = mod_auth_fast_sql:set_token(?SQL, <<"ann">>, <<"U", (sha(<<"ua-old">>))/binary>>, current, <<"t2">>, Exp),
    Clients = list(<<"ann@sql.example/phone">>),
    ?assertMatch(#{auth := [<<"fast">>, <<"password">>]}, by_device(<<"Pixel">>, Clients)),
    [Old] = by_id(?M:client_id(<<"ann">>, ?SQL, sha(<<"ua-old">>)), Clients),
    ?assertMatch(#{auth := [<<"fast">>], connected := <<"false">>}, Old),
    ?assert(recent(maps:get(first, Old))),
    stop(Phone),
    Id = ?M:client_id(<<"ann">>, ?SQL, sha(<<"ua-phone">>)),
    ?assertMatch(#{Id := #{device := <<"Pixel">>}}, ?M:stored(<<"ann">>, ?SQL, erlang:system_time(second))),
    %% a change of one client leaves the other's row alone
    ok = ?M:upsert(<<"ann">>, ?SQL, <<"cother">>, fun(C) -> C#{last => erlang:system_time(second)} end),
    ok = ?M:forget(<<"ann">>, ?SQL, Id),
    ?assertEqual([<<"cother">>], maps:keys(?M:stored(<<"ann">>, ?SQL, erlang:system_time(second)))),
    ?assertMatch({error, _}, ?M:change(<<"ann">>, ?SQL, fun(_) -> error(broken) end)),
    ?assertEqual(ok, ?M:remove_user(<<"ann">>, ?SQL)),
    ?assertEqual(#{}, ?M:stored(<<"ann">>, ?SQL, erlang:system_time(second))),
    %% the Mnesia table of before: the host's records copied, twice is once
    Now = erlang:system_time(second),
    Rec = #{first => Now, last => Now, auth => [password]},
    ok = mnesia:dirty_write({client_access, {<<"bob">>, ?SQL}, #{<<"cbob">> => Rec}}),
    ?assertEqual(ok, ?M:init_store(?SQL, sql)),
    ok = mnesia:dirty_write({client_access, {<<"bob">>, ?SQL}, #{<<"cbob">> => Rec}}),
    ?assertEqual(ok, ?M:init_store(?SQL, sql)),
    ?assertEqual(#{<<"cbob">> => Rec}, ?M:stored(<<"bob">>, ?SQL, Now)),
    ?assertEqual([], mnesia:dirty_read(client_access, {<<"bob">>, ?SQL})),
    ?assertEqual(ok, ?M:drop_table([?HOST])),
    {atomic, ok} = mnesia:clear_table(client_access),
    ?assertEqual(ok, ?M:drop_table([])),
    ?assertNot(lists:member(client_access, mnesia:system_info(tables))),
    {atomic, ok} = mnesia:create_table(client_access, [{disc_copies, [node()]}, {attributes, [us, clients]}]),
    ?assertEqual(ok, ?M:remove_user(<<"bob">>, ?SQL)).
