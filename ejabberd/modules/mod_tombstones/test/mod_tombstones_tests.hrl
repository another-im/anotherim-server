%%% mod_tombstones' tests, shared by mod_tombstones_tests (the Mnesia
%%% backend, the default) and mod_tombstones_sql_tests (db_type sql,
%%% SQLite), each on an ejabberd started in this node with its own
%%% configuration: example.com with tombstones kept forever and the
%%% release's mod_register (no proof of work), expire.example with an
%%% hour's expire, nosql.example (sql_type odbc) without the module.
%%% example.com keeps tombstones for the accounts alone (access accounts: the
%%% ACL anonymous, 16 digits or more, denied), expire.example for all.
%%% A c2s listener on 127.0.0.1:5222, for the pings before authentication.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(HOST, <<"example.com">>).
-define(EXPIRE, <<"expire.example">>).
-define(TEXT, <<"This username was used before and cannot be registered again">>).

register(U) -> register(U, ?HOST).
register(U, H) -> ejabberd_auth:try_register(U, H, <<"secret">>).

%% A registration's answer as mod_register gives it to a client's stream
%% (in-band, before authentication), and as that stream sends it.
inband(U) ->
    IQ = #iq{type = set, id = <<"r">>, lang = <<"en">>, from = jid:make(<<>>), to = jid:make(?HOST),
	     sub_els = [#register{username = U, password = <<"secret">>}]},
    Res = mod_register:process_iq(IQ),
    {Sent, _} = mod_tombstones:c2s_filter_send({Res, #{}}),
    Sent.

err(#iq{type = error} = IQ) ->
    #stanza_error{reason = R, text = Text} = xmpp:get_error(IQ),
    {R, xmpp:get_text(Text)};
err(#iq{type = result}) ->
    result.

names(Host) -> [U || {U, _} <- mod_tombstones:list_tombstones(Host)].

%%--------------------------------------------------------------------
%% The suite
%%--------------------------------------------------------------------
ejabberd_test_() ->
    {setup, fun start_ejabberd/0, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 30, {Name, fun() -> fresh(), F() end}}
	      || {Name, F} <- [{"the module's options", fun options/0},
			       {"an ejabberd without the hooks around a removal", fun() -> ok = mod_tombstones:says_which(?HOST, false) end},
			       {"a removed account's name is refused", fun removed/0},
			       {"every removal keeps one", fun removals/0},
			       {"not a guest's: access", fun guests/0},
			       {"in band: a conflict that says why", fun inband/0},
			       {"what the stream sends otherwise", fun filter/0},
			       {"refused in another process (an SQL worker)", fun elsewhere/0},
			       {"a ping while the registration form is open", fun form_ping/0},
			       {"a ping without one", fun no_form_ping/0},
			       {"pings do not outlast negotiation_timeout", fun form_ping_timeout/0},
			       {"expire", fun expire/0},
			       {"the commands", fun commands/0},
			       {"no SQLite or PostgreSQL: no start", fun no_sql/0},
			       {"the store failing", fun store_down/0}]]
     end}.

start_ejabberd() ->
    test_runner:start_ejabberd(?MODULE).

%% Each test with no accounts and no tombstones.
fresh() ->
    [ejabberd_auth:remove_user(U, H) || H <- [?HOST, ?EXPIRE], {U, _} <- ejabberd_auth:get_users(H)],
    [mod_tombstones:remove_tombstone_parts_done(U, H) || H <- [?HOST, ?EXPIRE], {U, _} <- mod_tombstones:list_tombstones(H)],
    erase(mod_tombstones_refused), erase(mod_tombstones_pending),
    catch ets:delete_all_objects(mod_tombstones_refused_names),
    ok.

%%--------------------------------------------------------------------
%% The tests
%%--------------------------------------------------------------------
options() ->
    ?assertMatch(#{desc := _, opts := [_, _, _, _]}, mod_tombstones:mod_doc()),
    ?assertEqual(accounts, gen_mod:get_module_opt(?HOST, mod_tombstones, access)),
    ?assertEqual(all, gen_mod:get_module_opt(?EXPIRE, mod_tombstones, access)),
    ?assertEqual(infinity, gen_mod:get_module_opt(?HOST, mod_tombstones, expire)),
    ?assertEqual(3600000, gen_mod:get_module_opt(?EXPIRE, mod_tombstones, expire)),
    ?assertEqual(?BACKEND, gen_mod:db_mod(?HOST, mod_tombstones)),
    ?assertEqual([], mod_tombstones:depends(?HOST, #{})),
    ?assertEqual(ok, mod_tombstones:reload(?HOST, #{}, #{})),
    ?assertEqual(ok, mod_tombstones:stop(<<"nohost.example">>)),
    backend_options().

%% A guest's removal (an anonymous user, named by digits alone, 16 or
%% more, removed at every logout) leaves no tombstone where `access`
%% denies it, and the name registers again; a shorter number (a phone
%% number's) is an account's and gets one; a host whose rule is `all`
%% keeps every one.
guests() ->
    Guest = <<"12345678901234567890">>,
    ok = register(Guest),
    ok = ejabberd_auth:remove_user(Guest, ?HOST),
    ?assertEqual([], names(?HOST)),
    ?assertEqual(ok, register(Guest)),
    ok = register(<<"372555123456">>),
    ok = ejabberd_auth:remove_user(<<"372555123456">>, ?HOST),
    ?assertEqual([<<"372555123456">>], names(?HOST)),
    ok = register(Guest, ?EXPIRE),
    ok = ejabberd_auth:remove_user(Guest, ?EXPIRE),
    ?assertEqual([Guest], names(?EXPIRE)),
    ?assertEqual({error, not_allowed}, register(Guest, ?EXPIRE)),
    erase(mod_tombstones_refused).

removed() ->
    ok = register(<<"ann">>),
    ok = register(<<"bob">>),
    ok = ejabberd_auth:remove_user(<<"ann">>, ?HOST),
    ?assertEqual([<<"ann">>], names(?HOST)),
    ?assertEqual({error, not_allowed}, register(<<"ann">>)),
    ?assertEqual({error, not_allowed}, register(<<"Ann">>)),	% the same name, nodeprep'd
    ?assertEqual(true, erase(mod_tombstones_refused)),
    ?assertEqual(false, ejabberd_auth:user_exists(<<"ann">>, ?HOST)),
    ?assertEqual(ok, register(<<"carol">>)),
    ?assertEqual(undefined, get(mod_tombstones_refused)),
    ?assertEqual({error, exists}, register(<<"bob">>)),
    ?assertEqual(false, mod_tombstones:check_register_user(false, <<"dave">>, ?HOST, <<>>)),
    ?assertEqual([], names(?EXPIRE)),				% per host
    ?assertEqual(ok, register(<<"ann">>, ?EXPIRE)).

%% XEP-0077's <remove/> from another stream (with the password), and a
%% removal of an account that was never there.
removals() ->
    ok = register(<<"ann">>),
    ok = ejabberd_auth:remove_user(<<"ann">>, ?HOST, <<"secret">>),
    ok = ejabberd_auth:remove_user(<<"nobody">>, ?HOST),
    ?assertEqual([<<"ann">>, <<"nobody">>], names(?HOST)),
    ?assertEqual({error, not_allowed}, register(<<"nobody">>)).

inband() ->
    ok = register(<<"ann">>),
    ok = ejabberd_auth:remove_user(<<"ann">>, ?HOST),
    ?assertEqual({'conflict', ?TEXT}, err(inband(<<"ann">>))),
    ?assertEqual(undefined, get(mod_tombstones_refused)),
    ?assertEqual(result, err(inband(<<"bob">>))),
    ?assertEqual({'conflict', <<"User already exists">>}, err(inband(<<"bob">>))).

filter() ->
    IQ = #iq{type = set, id = <<"x">>, lang = <<"en">>},
    NotAllowed = xmpp:make_error(IQ, xmpp:err_not_allowed()),
    ?assertEqual({NotAllowed, s}, mod_tombstones:c2s_filter_send({NotAllowed, s})),	% no mark
    [begin
	 put(mod_tombstones_refused, true),
	 ?assertEqual({Pkt, s}, mod_tombstones:c2s_filter_send({Pkt, s})),
	 ?assertEqual(undefined, get(mod_tombstones_refused))
     end || Pkt <- [#message{}, xmpp:make_iq_result(IQ)]],
    %% the invitation's answer (mod_invites_register)
    put(mod_tombstones_refused, true),
    {Sent, s} = mod_tombstones:c2s_filter_send({xmpp:make_error(IQ, xmpp:err_internal_server_error()), s}),
    ?assertEqual({'conflict', ?TEXT}, err(Sent)).

%% An invitation's registration on SQL: refused in an SQL worker (here
%% another process), the stream's name noted before (mod_invites' hook).
elsewhere() ->
    ok = register(<<"ann">>),
    ok = ejabberd_auth:remove_user(<<"ann">>, ?HOST),
    S = #{server => ?HOST},
    Reg = fun(U) -> #iq{type = set, id = <<"r">>, lang = <<"en">>,
			sub_els = [#register{username = U, password = <<"secret">>}]} end,
    NotAllowed = fun(U) -> xmpp:make_error(Reg(U), xmpp:err_not_allowed()) end,
    Self = self(),
    Elsewhere = fun(U) -> spawn(fun() -> Self ! {done, register(U)} end),
			  receive {done, R} -> R end end,
    ?assertEqual(S, mod_tombstones:c2s_unauthenticated_packet(S, Reg(<<"Ann">>))),
    ?assertEqual({error, not_allowed}, Elsewhere(<<"ann">>)),
    ?assertEqual(undefined, get(mod_tombstones_refused)),
    {Sent, S} = mod_tombstones:c2s_filter_send({NotAllowed(<<"ann">>), S}),
    ?assertEqual({'conflict', ?TEXT}, err(Sent)),
    %% once: the next error is the release's
    ?assertEqual({NotAllowed(<<"ann">>), S}, mod_tombstones:c2s_filter_send({NotAllowed(<<"ann">>), S})),
    %% refused for another reason (a CAPTCHA): not a conflict
    S = mod_tombstones:c2s_unauthenticated_packet(S, Reg(<<"bob">>)),
    ?assertEqual({NotAllowed(<<"bob">>), S}, mod_tombstones:c2s_filter_send({NotAllowed(<<"bob">>), S})),
    %% the name in the CAPTCHA form
    X = #xdata{type = submit, fields = [#xdata_field{var = <<"username">>, values = [<<"ann">>]}]},
    S = mod_tombstones:c2s_unauthenticated_packet(S, #iq{type = set, sub_els = [#register{xdata = X}]}),
    ?assertEqual({error, not_allowed}, Elsewhere(<<"ann">>)),
    {Sent2, S} = mod_tombstones:c2s_filter_send({NotAllowed(<<"ann">>), S}),
    ?assertEqual({'conflict', ?TEXT}, err(Sent2)),
    %% no name: nothing noted
    [?assertEqual(S, mod_tombstones:c2s_unauthenticated_packet(S, Pkt))
     || Pkt <- [#iq{type = set, sub_els = [#register{}]}, #iq{type = set, sub_els = [#ping{}]}]],
    ?assertEqual(undefined, get(mod_tombstones_pending)).

%% A client's stream before authentication, over TCP to the c2s listener
%% (Gajim pings it while its user solves the captcha_pow of the form;
%% anotherim-server issue #6).
form_ping() ->
    C = stream(),
    form(C),
    ?assertMatch(#iq{type = result, id = <<"p1">>, sub_els = []}, ask(C, ping(<<"p1">>, <<" to='example.com'">>))),
    ?assertMatch(#iq{type = result, id = <<"p2">>, sub_els = []}, ask(C, ping(<<"p2">>, <<>>))),
    ?assertMatch(#iq{type = result, id = <<"r">>},
		 ask(C, <<"<iq type='set' id='r'><query xmlns='jabber:iq:register'><username>gajim</username>"
			  "<password>secret</password></query></iq>">>)),
    ?assert(ejabberd_auth:user_exists(<<"gajim">>, ?HOST)),
    close(C).

%% The stream still ends, not-authorized: a ping with no form asked for,
%% and with one a ping to anyone but the server and any other stanza.
no_form_ping() ->
    [begin
	 C = stream(),
	 Form andalso form(C),
	 ?assertMatch(#stream_error{reason = 'not-authorized'}, ask(C, Pkt)),
	 ?assertEqual(closed, recv(C)),
	 close(C)
     end || {Form, Pkt} <- [{false, ping(<<"p">>, <<>>)},
			    {true, ping(<<"p">>, <<" to='ann@example.com'">>)},
			    {true, ping(<<"p">>, <<" to='expire.example'">>)},
			    {true, <<"<iq type='get' id='v'><query xmlns='jabber:iq:version'/></iq>">>},
			    {true, <<"<message to='ann@example.com'><body>hi</body></message>">>}]].

%% negotiation_timeout (3 s here) counts from the connection, pings or not.
form_ping_timeout() ->
    Start = erlang:monotonic_time(millisecond),
    C = stream(),
    form(C),
    ?assertNotMatch(#stream_error{reason = 'not-authorized'}, ping_until_end(C)),
    Took = erlang:monotonic_time(millisecond) - Start,
    ?assert(Took >= 2500 andalso Took < 6000),
    close(C).

%% A ping each 200 ms until the server ends the stream (closed when the
%% ping crossed its error).
ping_until_end(C) ->
    case recv(C, 200) of
	timeout ->
	    case ask(C, ping(<<"p">>, <<>>)) of
		#iq{type = result} -> ping_until_end(C);
		End -> End
	    end;
	End ->
	    End
    end.

ping(Id, To) -> <<"<iq type='get' id='", Id/binary, "'", To/binary, "><ping xmlns='urn:xmpp:ping'/></iq>">>.

form(C) ->
    ?assertMatch(#iq{type = result, sub_els = [#register{}]},
		 ask(C, <<"<iq type='get' id='g'><query xmlns='jabber:iq:register'/></iq>">>)).

stream() ->
    {ok, Sock} = gen_tcp:connect({127, 0, 0, 1}, 5222, [binary, {active, false}]),
    C = {Sock, fxml_stream:new(self(), infinity, [no_gen_server])},
    put(C, element(2, C)),
    #stream_features{} = ask(C, <<"<stream:stream xmlns='jabber:client' to='example.com' version='1.0' "
				  "xmlns:stream='http://etherx.jabber.org/streams'>">>),
    C.

%% (a stream the server ended meanwhile: what it sent last)
ask({Sock, _} = C, Data) ->
    _ = gen_tcp:send(Sock, Data),
    recv(C).

%% The next element the server sends (an iq's sub-elements decoded); closed
%% once it has ended the stream and all it sent is read.
recv(C) -> recv(C, 10000).
recv({Sock, _} = C, Timeout) ->
    receive
	{xmlstreamelement, El} ->
	    case xmpp:decode(El, ?NS_CLIENT, []) of
		#iq{} = IQ -> xmpp:decode_els(IQ);
		Pkt -> Pkt
	    end;
	{xmlstreamstart, _, _} -> recv(C, Timeout);
	{xmlstreamend, _} -> recv(C, Timeout)
    after 0 ->
	    case gen_tcp:recv(Sock, 0, Timeout) of
		{ok, Data} -> put(C, fxml_stream:parse(get(C), Data)), recv(C, Timeout);
		{error, Reason} -> Reason
	    end
    end.

close({Sock, _} = C) ->
    gen_tcp:close(Sock),
    catch fxml_stream:close(erase(C)),
    ok.

expire() ->
    Now = erlang:system_time(second),
    ok = ?BACKEND:store(<<"old">>, ?EXPIRE, Now - 3601),
    ok = ?BACKEND:store(<<"new">>, ?EXPIRE, Now - 3500),
    ?assertEqual([<<"new">>], names(?EXPIRE)),		% the old one not listed
    ?assertEqual(ok, register(<<"old">>, ?EXPIRE)),
    ?assertEqual(none, ?BACKEND:lookup(<<"old">>, ?EXPIRE)),
    ?assertEqual({error, not_allowed}, register(<<"new">>, ?EXPIRE)),
    ok = ?BACKEND:store(<<"ancient">>, ?HOST, 0),		% forever on example.com
    ?assertEqual({error, not_allowed}, register(<<"ancient">>)).

commands() ->
    ?assertEqual(notfound, ?BACKEND:delete(<<"nobody">>, ?HOST)),
    ok = ?BACKEND:store(<<"ann">>, ?HOST, 1793620800),
    ?assertEqual([{<<"ann">>, <<"2026-11-02T12:00:00Z">>}], mod_tombstones:list_tombstones(<<"Example.com">>)),
    ?assertEqual({error, not_allowed}, register(<<"ann">>)),
    ?assertEqual({ok, <<"Tombstone of ann@example.com removed">>}, mod_tombstones:remove_tombstone(<<"Ann">>, ?HOST)),
    ?assertEqual([], mod_tombstones:list_tombstones(?HOST)),
    ?assertEqual(ok, register(<<"ann">>)),
    ?assertEqual({error, not_found, 1, <<"No tombstone for ann@example.com">>},
		 mod_tombstones:remove_tombstone(<<"ann">>, ?HOST)),
    ?assertEqual({error, invalid_user, 1, <<"Malformed username">>}, mod_tombstones:remove_tombstone(<<"a@b">>, ?HOST)),
    ?assertEqual({error, invalid_host, 1, <<"mod_tombstones does not run on nosql.example">>},
		 mod_tombstones:list_tombstones(<<"nosql.example">>)),
    ?assertMatch({error, invalid_host, 1, _}, mod_tombstones:remove_tombstone(<<"ann">>, <<"bad host!">>)),
    %% parts beside the server (expire.example has the option): not by this alone
    ok = ?BACKEND:store(<<"ann">>, ?EXPIRE, erlang:system_time(second)),
    ?assertEqual({error, parts, 1, <<"Not freed: mux, tackygram may keep what was the old one's. On the host, with the deployment's domain: "
				     "scripts/free-name.sh <domain> ann@expire.example">>}, mod_tombstones:remove_tombstone(<<"ann">>, ?EXPIRE)),
    ?assertMatch([{<<"ann">>, _}], mod_tombstones:list_tombstones(?EXPIRE)),
    ?assertEqual({ok, <<"Tombstone of ann@expire.example removed">>}, mod_tombstones:remove_tombstone_parts_done(<<"ann">>, ?EXPIRE)),
    %% as ejabberdctl and the admin API run them
    ok = ejabberd_auth:remove_user(<<"ann">>, ?HOST),
    ?assertMatch([{<<"ann">>, _}], ejabberd_commands:execute_command2(list_tombstones, [?HOST], #{caller_module => ejabberd_ctl}, 1000000)),
    ?assertMatch({ok, _}, ejabberd_commands:execute_command2(remove_tombstone, [<<"ann">>, ?HOST], #{caller_module => ejabberd_ctl}, 1000000)).

no_sql() ->
    ?assertEqual({error, sql_type}, mod_tombstones:start(<<"nosql.example">>, #{db_type => sql})).
