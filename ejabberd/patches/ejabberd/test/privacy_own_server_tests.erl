%%% Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
%%% ../37-privacy-own-server.patch in an ejabberd started in this node, whose
%%% privacy lists are in SQLite and not cached. Ann's list denies everything
%%% from and to everybody. With the database's one worker suspended, so that no
%%% list is to be had:
%%%  - what no list can block passes at once: between her and her own server,
%%%    and between her and her own bare JID;
%%%  - everything else waits for the list, and is denied once it is there: also
%%%    from whoever only looks like her server (a component, another domain of
%%%    this ejabberd, her other device, another person here).
%%% Both with the default list and with one that is active in the session, and
%%% for a caller that has no session but only her JID.
-module(privacy_own_server_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("mod_privacy.hrl").

-define(HOST, <<"example.com">>).
-define(ME, <<"ann@example.com/phone">>).

privacy_own_server_test_() ->
    {setup,
     fun() ->
	     State = test_runner:start_ejabberd(?MODULE),
	     Deny = [#listitem{type = none, value = none, action = deny, order = 1, match_all = true}],
	     ok = mod_privacy:set_list(<<"ann">>, ?HOST, <<"nobody">>, Deny),
	     ok = mod_privacy:set_default_list(<<"ann">>, ?HOST, <<"nobody">>),
	     State
     end,
     fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{Who ++ ": " ++ What, {timeout, 30, fun() -> Test(Session) end}}
	      || {Who, Session} <- sessions(),
		 {What, Test} <- [{"her own server and bare JID pass without the list", fun passes/1},
				  {"the rest waits for the list and is denied", fun waits/1}]]
     end}.

sessions() ->
    Me = jid:decode(?ME),
    C2S = #{jid => Me, lserver => ?HOST, user => <<"ann">>, server => ?HOST},
    [{"default list", C2S},
     {"active list", C2S#{privacy_active_list => <<"nobody">>}},
     {"active list that is not there", C2S#{privacy_active_list => <<"gone">>}},
     {"JID alone", Me}].

%% {Dir, From, To}
always() ->
    [{in, <<"example.com">>, ?ME},
     {in, <<"example.com">>, <<"ann@example.com">>},
     {in, <<"ann@example.com">>, ?ME},
     {out, ?ME, <<"example.com">>},
     {out, ?ME, <<"ann@example.com">>}].

never() ->
    [{in, <<"pubsub.example.com">>, ?ME},
     {in, <<"other.example">>, ?ME},
     {in, <<"ann@example.com/tablet">>, ?ME},
     {in, <<"bob@example.com">>, ?ME},
     {in, <<"ann@other.example">>, ?ME},
     {in, <<"eve@evil.example/x">>, ?ME},
     {out, ?ME, <<"pubsub.example.com">>},
     {out, ?ME, <<"other.example">>},
     {out, ?ME, <<"ann@example.com/tablet">>},
     {out, ?ME, <<"bob@example.com">>},
     {out, ?ME, <<"ann@other.example">>},
     {out, ?ME, <<"eve@evil.example/x">>}].

%% An IQ on its way in is what a ping is; out, lists know presence alone,
%% but a list for everything (match_all) denies whatever it is.
packet({_, From, To}) ->
    #iq{type = get, id = <<"1">>, from = jid:decode(From), to = jid:decode(To), sub_els = [#ping{}]}.

%% the hook ejabberd_c2s asks, in a process of its own: it may wait
ask(Session, {Dir, _, _} = Case) ->
    Self = self(),
    Pid = spawn_link(
	    fun() ->
		    Self ! {self(), ejabberd_hooks:run_fold(privacy_check_packet, ?HOST, allow,
							    [Session, packet(Case), Dir])}
	    end),
    {Pid, Case}.

answer({Pid, Case}, Timeout) ->
    receive {Pid, Answer} -> {Case, Answer} after Timeout -> {Case, waits} end.

without_database(Fun) ->
    Worker = whereis('ejabberd_sql_example.com_1'),
    ok = sys:suspend(Worker),
    try Fun() after ok = sys:resume(Worker) end.

passes(Session) ->
    without_database(
      fun() ->
	      ?assertEqual([{C, allow} || C <- always()],
			   [answer(ask(Session, C), 2000) || C <- always()])
      end),
    ?assertEqual([{C, allow} || C <- always()],
		 [answer(ask(Session, C), 5000) || C <- always()]).

waits(Session) ->
    Asked = without_database(
	      fun() ->
		      Asked = [ask(Session, C) || C <- never()],
		      timer:sleep(500),
		      ?assertEqual([{C, waits} || C <- never()], [answer(A, 0) || A <- Asked]),
		      Asked
	      end),
    ?assertEqual([{C, deny} || C <- never()], [answer(A, 5000) || A <- Asked]).
