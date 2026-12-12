%%% mod_guests's tests, on an ejabberd started in this node
%%% (mod_guests_tests.yml). The c2s hooks are run with a state map shaped
%%% like ejabberd_c2s's, this module standing in for ejabberd_c2s as the
%%% state's `mod' (what the module sends lands in the state's `sent'); a
%%% guest's session is this test process's, opened in ejabberd_sm, so the
%%% errors the fence routes back arrive here.
-module(mod_guests_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-export([send/2]).

-define(M, mod_guests).
-define(HOST, <<"example.com">>).
-define(GUEST, <<"18446744073709551615123">>).

ejabberd_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 30, {Name, F}}
	      || {Name, F} <- [{"the module's options", fun options/0},
			       {"what an anonymous session is", fun anonymous/0},
			       {"the fence lets a guest write to itself, the domain and the rooms", fun fence_allows/0},
			       {"and refuses everyone and everything else", fun fence_refuses/0},
			       {"no room relays a guest's invite, decline or subscription to another JID", fun fence_muc_relay/0},
			       {"the accounts' services on the domain are refused a guest", fun fence_accounts_only/0},
			       {"an account is not fenced", fun accounts/0},
			       {"no account of a guest's name, by any path", fun register/0},
			       {"auto is a registration's difficulty: seconds for a client", fun pow_auto/0},
			       {"the proof of work is offered and checked", fun pow/0},
			       {"a wrong, missing, used or late proof is refused", fun pow_refused/0},
			       {"over SASL2 the same", fun pow_sasl2/0},
			       {"no proof asked: none offered, a trace ignored", fun no_pow/0},
			       {"three logins per address in a window, an IPv6 /64 as one", fun rate/0},
			       {"the window's counts go", fun prune/0},
			       {"five guests at once", fun cap/0},
			       {"the sweep removes what a crash left of a guest", fun sweep/0},
			       {"and finds guests in mod_last's SQL store", fun sweep_sql/0},
			       {"the process", fun process/0}]]
     end}.

%% ejabberd_c2s's send, for the refusals
send(State, Pkt) -> State#{sent => Pkt}.

j(S) -> jid:decode(S).

guest_jid() -> jid:make(?GUEST, ?HOST, <<"web">>).

state(Host, AuthModule) ->
    #{lserver => Host, jid => jid:make(?GUEST, Host, <<"web">>), auth_module => AuthModule,
      lang => <<"en">>, mod => ?MODULE, ip => {{192, 0, 2, 1}, 5222},
      stream_authenticated => false}.
state() -> state(?HOST, anonymous).

options() ->
    ?assertMatch(#{desc := [_], opts := [_ | _]}, ?M:mod_doc()),
    ?assertMatch([{mod_last, soft}], ?M:depends(?HOST, [])),
    ?assertEqual(ok, ?M:reload(?HOST, #{}, #{})),
    ?assertEqual([<<"conference.example.com">>], gen_mod:get_module_opt(?HOST, ?M, services)),
    ?assertEqual(2, ?M:pow_difficulty(?HOST)),
    ?assertEqual(0, ?M:pow_difficulty(<<"nopow.example">>)),
    ?assertEqual(0, ?M:auto_pow(false)),
    ?assertEqual(6, ?M:auto_pow(6)),
    ?assertEqual(<<"192.0.2.1">>, iolist_to_binary(?M:ip_text(state()))),
    ?assertEqual(<<"?">>, ?M:ip_text(#{})),
    ?assertEqual(60, gen_mod:get_module_opt(<<"plain.example">>, ?M, login_window)).

anonymous() ->
    ?assert(?M:is_anonymous(#{auth_module => anonymous})),
    ?assert(?M:is_anonymous([{auth_module, ejabberd_auth_anonymous}])),
    ?assertNot(?M:is_anonymous(#{auth_module => ejabberd_auth_mnesia})),
    ?assertNot(?M:is_anonymous(#{})),
    ?assertNot(?M:is_anonymous([{auth_module, mod_auth_fast}])),
    ?assertNot(?M:is_anonymous(undefined)).

msg(To) -> #message{type = chat, id = <<"m1">>, from = guest_jid(), to = j(To), body = [#text{data = <<"hi">>}]}.

hook(Pkt) -> hook(Pkt, state()).
hook(Pkt, State) -> ?M:user_send_packet({Pkt, State}).

passes(Pkt) -> ?assertEqual({Pkt, state()}, hook(Pkt)).

%% Refused: dropped, and the guest (this process's session) gets not-allowed.
refused(Pkt) ->
    with_session(fun() ->
			 ?assertMatch({stop, {drop, _}}, hook(Pkt)),
			 receive
			     {route, #message{type = error} = E} -> ok = check_not_allowed(E);
			     {route, #iq{type = error} = E} -> ok = check_not_allowed(E);
			     {route, #presence{type = error} = E} -> ok = check_not_allowed(E)
			 after 2000 -> error({no_error_back, Pkt})
			 end
		 end).

check_not_allowed(E) ->
    #stanza_error{reason = 'not-allowed'} = xmpp:get_error(E),
    ok.

with_session(F) ->
    SID = {erlang:timestamp(), self()},
    ejabberd_sm:open_session(SID, ?GUEST, ?HOST, <<"web">>, 0, [{auth_module, anonymous}]),
    try F() after ejabberd_sm:close_session(SID, ?GUEST, ?HOST, <<"web">>) end.

fence_allows() ->
    passes(msg(<<?GUEST/binary, "@example.com">>)),
    passes(msg(<<?GUEST/binary, "@example.com/other">>)),
    passes(#iq{type = get, id = <<"d">>, from = guest_jid(), to = j(?HOST), sub_els = [#disco_info{}]}),
    passes(#iq{type = get, id = <<"d">>, from = guest_jid(), to = j(<<"example.com/res">>), sub_els = [#ping{}]}),
    passes(msg(<<"lobby@conference.example.com">>)),
    passes(#presence{from = guest_jid(), to = j(<<"lobby@conference.example.com/guest">>)}),
    passes(msg(<<"lobby@conference.example.com/ann">>)),
    passes(#presence{from = guest_jid()}),
    passes(#iq{type = set, id = <<"r">>, from = guest_jid(), sub_els = [#roster_query{}]}).

fence_refuses() ->
    refused(msg(<<"ann@example.com">>)),
    refused(msg(<<"victim@example.org">>)),
    refused(msg(<<"bob%example.org@matrix.example.com">>)),
    refused(#iq{type = set, id = <<"t">>, from = guest_jid(), to = j(<<"telegram.example.com">>),
		sub_els = [#disco_info{}]}),
    refused(#iq{type = get, id = <<"p">>, from = guest_jid(), to = j(<<"up.example.com">>),
		sub_els = [#disco_info{}]}),
    refused(#presence{type = subscribe, from = guest_jid(), to = j(<<"ann@example.com">>)}),
    refused(#presence{type = subscribe, from = guest_jid(), to = j(<<"lobby@conference.example.com">>)}),
    refused(#presence{type = subscribed, from = guest_jid(), to = j(<<"ann@example.com">>)}),
    refused(#iq{type = set, id = <<"e">>, from = guest_jid(), to = j(<<?GUEST/binary, "@example.com">>),
		sub_els = [#push_enable{jid = j(<<"push.example.org">>), node = <<"n">>}]}),
    %% an error or a result is dropped without an answer
    with_session(fun() ->
			 Err = #message{type = error, id = <<"x">>, from = guest_jid(), to = j(<<"ann@example.com">>)},
			 ?assertMatch({stop, {drop, _}}, hook(Err)),
			 Res = #iq{type = result, id = <<"y">>, from = guest_jid(), to = j(<<"ann@example.com">>)},
			 ?assertMatch({stop, {drop, _}}, hook(Res)),
			 receive {route, Pkt} -> error({unexpected, Pkt}) after 300 -> ok end
		 end).

room_msg(Type, Els) ->
    #message{type = Type, id = <<"r1">>, from = guest_jid(), to = j(<<"lobby@conference.example.com">>),
	     body = [#text{data = <<"hi">>}], sub_els = Els}.

fence_muc_relay() ->
    Victim = j(<<"victim@example.org">>),
    %% as the c2s hands them (undecoded) and decoded
    Decline = #muc_user{decline = #muc_decline{to = Victim, reason = <<"buy now">>}},
    Invite = #muc_user{invites = [#muc_invite{to = Victim}]},
    refused(room_msg(normal, [xmpp:encode(Decline)])),
    refused(room_msg(normal, [Decline])),
    refused(room_msg(normal, [xmpp:encode(Invite)])),
    refused(room_msg(normal, [#xdata{type = submit}, Invite])),
    %% a muc#user the codec cannot read
    Bad = #xmlel{name = <<"x">>, attrs = [{<<"xmlns">>, ?NS_MUC_USER}],
		 children = [#xmlel{name = <<"decline">>, attrs = [{<<"to">>, <<"@@">>}]}]},
    refused(room_msg(normal, [Bad])),
    refused(room_msg(normal, [#xmlel{name = <<"invite">>, attrs = [{<<"xmlns">>, ?NS_MUC_USER}]}])),
    Sub = #iq{type = set, id = <<"s">>, from = guest_jid(), to = j(<<"lobby@conference.example.com">>),
	      sub_els = [#muc_subscribe{nick = <<"v">>, jid = Victim}]},
    refused(Sub),
    refused(Sub#iq{sub_els = [xmpp:encode(#muc_subscribe{nick = <<"v">>, jid = Victim})]}),
    %% still the guest's: its messages to a room, a bare muc#user in a PM, its own subscription
    passes(room_msg(groupchat, [])),
    passes(room_msg(normal, [])),
    passes(room_msg(chat, [xmpp:encode(#muc_user{})])),
    passes(room_msg(groupchat, [#xmlel{name = <<"active">>, attrs = [{<<"xmlns">>, ?NS_CHATSTATES}]}])),
    passes(Sub#iq{sub_els = [#muc_subscribe{nick = <<"g">>}]}).

fence_accounts_only() ->
    Ext = #iq{type = get, id = <<"s">>, from = guest_jid(), to = j(?HOST), sub_els = [#services{}]},
    refused(Ext),
    Cred = #iq{type = get, id = <<"c">>, from = guest_jid(), to = j(?HOST),
	       sub_els = [#credentials{}]},
    refused(Cred),
    Invite = fun(Node) -> #iq{type = set, id = <<"i">>, from = guest_jid(), to = j(?HOST),
			      sub_els = [#adhoc_command{node = Node, action = execute}]} end,
    refused(Invite(<<"urn:xmpp:invite#create-account">>)),
    %% a roster invitation (the guest's own, gone with it) and the
    %% server's vCard: through; any other command is not
    passes(Invite(<<"urn:xmpp:invite#invite">>)),
    refused(Invite(<<"http://jabber.org/protocol/admin#get-online-users">>)),
    passes(#iq{type = get, id = <<"v">>, from = guest_jid(), to = j(?HOST), sub_els = [#vcard_temp{}]}),
    passes(#iq{type = error, id = <<"z">>, from = guest_jid(), to = j(?HOST)}),
    passes(#iq{type = result, id = <<"z">>, from = guest_jid(), to = j(?HOST)}),
    %% of the bare domain only what a session needs: disco, ping, time,
    %% version, last; not registration, the archive there, nor what no
    %% module of the list serves
    [passes(#iq{type = get, id = <<"g">>, from = guest_jid(), to = j(?HOST), sub_els = [El]})
     || El <- [#disco_items{}, #ping{}, #time{}, #version{}, #last{}]],
    refused(#iq{type = set, id = <<"w">>, from = guest_jid(), to = j(?HOST),
		sub_els = [#register{username = ?GUEST, password = <<"pw">>}]}),
    refused(#iq{type = set, id = <<"q">>, from = guest_jid(), to = j(?HOST), sub_els = [#mam_query{xmlns = ?NS_MAM_2}]}),
    refused(#iq{type = get, id = <<"u">>, from = guest_jid(), to = j(?HOST),
		sub_els = [#xmlel{name = <<"q">>, attrs = [{<<"xmlns">>, <<"urn:example:unknown">>}]}]}),
    refused(#iq{type = get, id = <<"n">>, from = guest_jid(), to = j(?HOST), sub_els = []}),
    %% its own JID's services stay its own (roster, private storage, the archive)
    passes(#iq{type = set, id = <<"q">>, from = guest_jid(), to = j(<<?GUEST/binary, "@example.com">>),
	       sub_els = [#mam_query{xmlns = ?NS_MAM_2}]}),
    %% an account asks the same
    St = state(?HOST, ejabberd_auth_mnesia),
    ?assertEqual({Ext, St}, hook(Ext, St)),
    ?assertEqual({Cred, St}, hook(Cred, St)),
    Reg = #iq{type = set, id = <<"w">>, from = guest_jid(), to = j(?HOST),
	      sub_els = [#register{username = ?GUEST, password = <<"pw">>}]},
    ?assertEqual({Reg, St}, hook(Reg, St)).

register() ->
    Long = <<"1234567890123456">>,
    Named = <<"guest-7fa598d93c1e04b2">>,
    %% the anonymous_username option's shape (the 26.09 patch's, as
    %% production's ejabberd.yml sets it): any name that starts with guest-
    Opt = #{prefix => <<"guest-">>, hex => 16},
    ?assert(?M:guest_shaped(Named, Opt)),
    ?assert(?M:guest_shaped(<<"guest-">>, Opt)),
    ?assert(?M:guest_shaped(<<"guest-carol">>, Opt)),
    ?assertNot(?M:guest_shaped(<<"guest">>, Opt)),
    ?assertNot(?M:guest_shaped(<<"guestbook">>, Opt)),
    ?assertNot(?M:guest_shaped(<<"a-guest-7fa598d93c1e04b2">>, Opt)),
    %% without the option (upstream's master, which has none) a guest-
    %% name is any account's
    ?assertNot(?M:guest_shaped(Named)),
    %% and the release's, digits alone, 16 or more
    ?assert(?M:guest_shaped(Long)),
    ?assert(?M:guest_shaped(?GUEST)),
    ?assertNot(?M:guest_shaped(<<"123456789012345">>)),
    ?assertNot(?M:guest_shaped(<<"1234567890123456a">>)),
    ?assertNot(?M:guest_shaped(<<"carol">>)),
    %% an empty prefix: exactly that many hex characters; unset: none
    Bare = #{prefix => <<>>, hex => 8},
    ?assert(?M:guest_shaped(<<"7fa598d9">>, Bare)),
    ?assertNot(?M:guest_shaped(<<"7fa598d93">>, Bare)),
    ?assertNot(?M:guest_shaped(<<"7fa598dz">>, Bare)),
    ?assertNot(?M:guest_shaped(<<"carol">>, Bare)),
    ?assertNot(?M:guest_shaped(Named, undefined)),
    ?assertEqual(undefined, ?M:anonymous_username()),
    %% the hook, on a host with anonymous logins and one without
    ?assertEqual(true, ?M:check_register_user(true, Named, ?HOST, <<"pw">>)),
    ?assertEqual({stop, false}, ?M:check_register_user(true, Long, ?HOST, <<"pw">>)),
    ?assertEqual(true, ?M:check_register_user(true, <<"123456789012345">>, ?HOST, <<"pw">>)),
    ?assertEqual(true, ?M:check_register_user(true, <<"carol">>, ?HOST, <<"pw">>)),
    ?assertEqual(false, ?M:check_register_user(false, <<"carol">>, ?HOST, <<"pw">>)),
    ?assertEqual(true, ?M:check_register_user(true, Long, <<"plain.example">>, <<"pw">>)),
    %% every path goes through ejabberd_auth:try_register (ejabberdctl
    %% register and the admin API call it directly, mod_register and the
    %% invitations through mod_register:try_register)
    ?assertEqual({error, not_allowed}, ejabberd_auth:try_register(Long, ?HOST, <<"pw">>)),
    ?assertNot(ejabberd_auth:user_exists(Long, ?HOST)),
    ?assertEqual(ok, ejabberd_auth:try_register(Named, ?HOST, <<"pw">>)),
    ok = ejabberd_auth:remove_user(Named, ?HOST),
    ?assertEqual(ok, ejabberd_auth:try_register(<<"123456789012345">>, ?HOST, <<"pw">>)),
    ?assertEqual(ok, ejabberd_auth:try_register(Long, <<"plain.example">>, <<"pw">>)),
    ok = ejabberd_auth:remove_user(<<"123456789012345">>, ?HOST),
    ok = ejabberd_auth:remove_user(Long, <<"plain.example">>).

accounts() ->
    St = state(?HOST, ejabberd_auth_mnesia),
    Pkt = msg(<<"victim@example.org">>),
    ?assertEqual({Pkt, St}, hook(Pkt, St)),
    ?assertEqual({drop, St}, hook(drop, St)),
    ?assertEqual({drop, state()}, hook(drop, state())),
    %% a state with no JID yet (no session) is not looked at
    ?assertEqual({#presence{}, #{}}, ?M:user_send_packet({#presence{}, #{}})).

%% The challenge of a stream, solved as the clients solve the registration's.
challenge() ->
    St = ?M:c2s_stream_started(state(), #stream_start{}),
    [#xmlel{name = <<"pow">>, attrs = Attrs, children = [{xmlcdata, Label}]}] = ?M:c2s_pre_auth_features([], ?HOST),
    ?assertEqual(<<"https://ns.another.im/pow/0">>, proplists:get_value(<<"xmlns">>, Attrs)),
    ?assertEqual(<<"sha-256">>, proplists:get_value(<<"algo">>, Attrs)),
    ?assertEqual(2, byte_size(Label)),
    {St, proplists:get_value(<<"prefix">>, Attrs), Label}.

%% The default (captcha_pow 6, ejabberd.yml's POW_DIFFICULTY): a solve
%% takes a geometric number of tries, 16^D on average, so its median is
%% ln 2 * 16^D / rate and the chance it outlasts T is exp(-T * rate / 16^D).
%% At libtacky's native 4.8 M tries/s the median is between 1 and 3 s; a
%% client five times slower (a browser) outlasts libtacky's 90 s bound in
%% under 1 % of tries. With one digit more (the old auto, 7) the native
%% median is 39 s and a fifth of native solves time out, as interop #57 saw.
pow_auto() ->
    D = ?M:auto_pow(6),
    Tries = math:pow(16, D),
    Median = fun(Rate) -> math:log(2) * Tries / Rate end,
    Late = fun(Rate, T) -> math:exp(-T * Rate / Tries) end,
    ?assert(Median(4.8e6) >= 1.0 andalso Median(4.8e6) =< 3.0),
    ?assert(Late(4.8e6, 90) < 1.0e-10),
    ?assert(Late(4.8e6 / 5, 90) < 0.01),
    ?assert(math:log(2) * math:pow(16, D + 1) / 4.8e6 > 30),
    ?assert(math:exp(-90 * 4.8e6 / math:pow(16, D + 1)) > 0.15).

solve(Prefix, Label) -> solve(Prefix, Label, 0).
solve(Prefix, Label, N) ->
    C = integer_to_binary(N),
    case ?M:verify_pow(<<Prefix/binary, C/binary>>, Prefix, Label) of
	true -> C;
	false -> solve(Prefix, Label, N + 1)
    end.

auth(St) -> ?M:c2s_auth_result(St, true, ?GUEST).

pow() ->
    {St, Prefix, Label} = challenge(),
    Trace = <<"pow:", Prefix/binary, ":", Label/binary, ":", (solve(Prefix, Label))/binary>>,
    St1 = ?M:c2s_handle_recv(St, el, #sasl_auth{mechanism = <<"ANONYMOUS">>, text = Trace}),
    ?assertNot(maps:is_key(sent, St1)),
    St1a = St1#{ip => {{192, 0, 2, 50}, 1}},
    ?assertEqual(St1a, auth(St1a)),
    %% another mechanism is not looked at
    ?assertEqual(St, ?M:c2s_handle_recv(St, el, #sasl_auth{mechanism = <<"SCRAM-SHA-256">>, text = <<>>})),
    ?assertEqual(St, ?M:c2s_handle_recv(St, el, #iq{})),
    %% an authenticated stream's restart makes no challenge, an account's login is not looked at
    ?M:c2s_stream_started(St#{stream_authenticated => true}, #stream_start{}),
    Acc = state(?HOST, ejabberd_auth_mnesia),
    ?assertEqual(Acc, auth(Acc)),
    ?assertEqual(Acc, ?M:c2s_auth_result(Acc, {false, <<"bad">>}, ?GUEST)).

failure_text(#{sent := #sasl_failure{reason = R, text = [#text{data = T}]}}) -> {R, T};
failure_text(#{sent := #sasl2_failure{reason = R, text = T}}) -> {R, T};
failure_text(_) -> none.

-define(NO_POW, {'not-authorized', <<"proof of work required">>}).

pow_refused() ->
    Auth = fun(St, Trace) -> ?M:c2s_handle_recv(St, el, #sasl_auth{mechanism = <<"ANONYMOUS">>, text = Trace}) end,
    {St1, Prefix1, Label1} = challenge(),
    ?assertEqual(?NO_POW, failure_text(Auth(St1, <<"pow:", Prefix1/binary, ":", Label1/binary, ":x">>))),
    {St2, _, _} = challenge(),
    ?assertEqual(?NO_POW, failure_text(Auth(St2, <<>>))),
    {St3, Prefix3, Label3} = challenge(),
    Good = <<"pow:", Prefix3/binary, ":", Label3/binary, ":", (solve(Prefix3, Label3))/binary>>,
    ?assertNot(maps:is_key(sent, Auth(St3, Good))),
    %% used up: the same answer again, on the same stream
    ?assertEqual(?NO_POW, failure_text(Auth(St3, Good))),
    {St4, Prefix4, Label4} = challenge(),
    %% another stream's prefix, the right suffix and counter for it
    Other = <<"00112233">>,
    ?assertEqual(?NO_POW, failure_text(Auth(St4, <<"pow:", Other/binary, ":", Label4/binary, ":",
						    (solve(Other, Label4))/binary>>))),
    _ = Prefix4,
    ?assertEqual(?NO_POW, failure_text(Auth(St4, <<"pow:00:ffff:1">>))),
    ?assertEqual(?NO_POW, failure_text(Auth(St4, <<"pow::">>))),
    %% late: a challenge past its 120 seconds
    {St5, Prefix5, Label5} = challenge(),
    put({?M, pow}, {Prefix5, Label5, erlang:monotonic_time(millisecond) - 1}),
    ?assertEqual(?NO_POW, failure_text(Auth(St5, <<"pow:", Prefix5/binary, ":", Label5/binary, ":", (solve(Prefix5, Label5))/binary>>))),
    %% a login that never showed a proof (no ANONYMOUS auth seen) is refused at its result
    {St6, _, _} = challenge(),
    ?assertMatch({stop, _}, auth(St6)),
    {stop, St7} = auth(St6),
    ?assertEqual(?NO_POW, failure_text(St7)),
    %% the state's owner is this process: the stream is closed after the failure
    {St8, _, _} = challenge(),
    ?assertMatch(#{sent := _}, Auth(St8#{owner => self()}, <<>>)).

pow_sasl2() ->
    {St, Prefix, Label} = challenge(),
    Auth = fun(S, T) -> ?M:c2s_handle_recv(S, el, #sasl2_authenticate{mechanism = <<"ANONYMOUS">>, initial_response = T}) end,
    ?assertMatch(#{sent := #sasl2_failure{reason = 'not-authorized'}}, Auth(St, undefined)),
    {St1, Prefix1, Label1} = challenge(),
    _ = {Prefix, Label},
    Good = Auth(St1, <<"pow:", Prefix1/binary, ":", Label1/binary, ":", (solve(Prefix1, Label1))/binary>>),
    ?assertNot(maps:is_key(sent, Good)),
    Good1 = Good#{sasl2_inline_els => [], ip => {{192, 0, 2, 51}, 1}},
    ?assertEqual(Good1, auth(Good1)),
    {St2, _, _} = challenge(),
    {stop, St3} = auth(St2#{sasl2_inline_els => []}),
    ?assertEqual(?NO_POW, failure_text(St3)).

no_pow() ->
    St = ?M:c2s_stream_started(state(<<"nopow.example">>, anonymous), #stream_start{}),
    ?assertEqual([], ?M:c2s_pre_auth_features([], <<"nopow.example">>)),
    ?assertEqual(St, ?M:c2s_handle_recv(St, el, #sasl_auth{mechanism = <<"ANONYMOUS">>, text = <<"pow:00:00:1">>})),
    ?assertEqual(St, auth(St)),
    %% no anonymous login on the host: no proof either
    Plain = ?M:c2s_stream_started(state(<<"plain.example">>, anonymous), #stream_start{}),
    ?assertEqual([], ?M:c2s_pre_auth_features([], <<"plain.example">>)),
    ?assertEqual(Plain, ?M:c2s_handle_recv(Plain, el, #sasl_auth{mechanism = <<"ANONYMOUS">>, text = <<>>})).

%% A login on nopow.example (no proof), from IP.
login(IP) ->
    St = state(<<"nopow.example">>, anonymous),
    auth(St#{ip => {IP, 4000}}).

rate() ->
    IP = {192, 0, 2, 9},
    St = (state(<<"nopow.example">>, anonymous))#{ip => {IP, 4000}},
    [?assertEqual(St, login(IP)) || _ <- [1, 2, 3]],
    {stop, Refused} = login(IP),
    ?assertEqual({'temporary-auth-failure', <<"too many guests from this address, try again later">>},
		 failure_text(Refused)),
    ?assertMatch(#{}, login({192, 0, 2, 10})),
    V6a = {16#2001, 16#db8, 1, 2, 0, 0, 0, 1},
    V6b = {16#2001, 16#db8, 1, 2, 9, 9, 9, 9},
    ?assertMatch(#{}, login(V6a)),
    ?assertMatch(#{}, login(V6b)),
    ?assertMatch(#{}, login(V6a)),
    ?assertMatch({stop, _}, login(V6b)),
    ?assertMatch(#{}, login({16#2001, 16#db8, 1, 3, 0, 0, 0, 1})),
    %% IPv4 clients on a "::" listener come IPv4-mapped: each counts by its own address
    Mapped = fun(C) -> {0, 0, 0, 0, 0, 16#ffff, 16#c000, 16#0200 + C} end,
    ?assertEqual({192, 0, 2, 7}, ?M:ip_key(Mapped(7))),
    [?assertMatch(#{}, login(Mapped(7))) || _ <- [1, 2, 3]],
    ?assertMatch({stop, _}, login(Mapped(7))),
    ?assertMatch({stop, _}, login({192, 0, 2, 7})),
    ?assertMatch(#{}, login(Mapped(8))),
    ?assertEqual(<<"192.0.2.7">>, iolist_to_binary(?M:ip_text(#{ip => {Mapped(7), 1}}))),
    %% a state with no address is not counted
    ?assertEqual(ok, ?M:rate(#{}, <<"nopow.example">>)),
    %% no limits at all on sql.example (0 and 0): its proof shown, logins from one address pass
    SqlSt = (state(<<"sql.example">>, anonymous))#{ip => {IP, 1}},
    [begin put({?M, pow_ok}, true), ?assertEqual(SqlSt, auth(SqlSt)) end || _ <- lists:seq(1, 5)].

prune() ->
    Tab = ?M:logins_tab(?HOST),
    ets:insert(Tab, {{{198, 51, 100, 1}, 0}, 7}),
    gen_mod:get_module_proc(?HOST, ?M) ! prune,
    {error, badarg} = gen_server:call(gen_mod:get_module_proc(?HOST, ?M), sync),
    ?assertEqual([], ets:lookup(Tab, {{198, 51, 100, 1}, 0})).

cap() ->
    Host = <<"nopow.example">>,
    Sids = [{erlang:timestamp(), list_to_pid("<0.0." ++ integer_to_list(N) ++ ">")} || N <- lists:seq(1, 5)],
    [ok = ?M:register_connection(S, jid:make(<<"1">>, Host), [{auth_module, anonymous}]) || S <- Sids],
    ok = ?M:register_connection(x, jid:make(<<"a">>, Host), [{auth_module, ejabberd_auth_mnesia}]),
    St = (state(Host, anonymous))#{ip => {{203, 0, 113, 1}, 1}},
    {stop, Refused} = auth(St),
    ?assertEqual({'temporary-auth-failure', <<"too many guests, try again later">>}, failure_text(Refused)),
    ok = ?M:remove_connection(hd(Sids), jid:make(<<"1">>, Host), []),
    ?assertEqual(St, auth(St)),
    [?M:remove_connection(S, jid:make(<<"1">>, Host), []) || S <- Sids].

%% What a guest leaves on its host, with no session ever removing it.
leave(User, Host) ->
    J = jid:make(User, Host),
    mod_last:store_last_info(User, Host, 1, <<"gone">>),
    mod_roster:set_item_and_notify_clients(J, #roster_item{jid = jid:make(<<"ann">>, Host), name = <<"Ann">>}, false),
    ok = mod_private:set_data(J, [{<<"g:n">>, #xmlel{name = <<"n">>, attrs = [{<<"xmlns">>, <<"g:n">>}]}}]),
    ok.

left(User, Host) ->
    {mod_last:get_last_info(User, Host), mod_roster:get_roster(User, Host), mod_private:get_data(User, Host)}.

sweep() ->
    Guest = <<"4242424242424242424242">>,
    leave(Guest, ?HOST),
    Named = <<"guest-0123456789abcdef">>,
    leave(Named, ?HOST),
    %% an account of digits and a leftover with another name stay
    ok = ejabberd_auth:try_register(<<"5551234">>, ?HOST, <<"secret">>),
    leave(<<"5551234">>, ?HOST),
    leave(<<"ghost">>, ?HOST),
    ?assertMatch({{ok, 1, <<"gone">>}, [_], [_]}, left(Guest, ?HOST)),
    ?assert(?M:sweep(?HOST) >= 1),
    ?assertEqual({not_found, [], []}, left(Guest, ?HOST)),
    %% (a guest- leftover is an account's name here: no option, no shape)
    ?assertMatch({{ok, _, _}, [_], [_]}, left(Named, ?HOST)),
    ?assertMatch({{ok, _, _}, [_], [_]}, left(<<"5551234">>, ?HOST)),
    ?assertMatch({{ok, _, _}, [_], [_]}, left(<<"ghost">>, ?HOST)),
    ?assertEqual(0, ?M:sweep(?HOST)),
    %% a live guest is not swept
    Live = <<"7777777777777777777777">>,
    leave(Live, ?HOST),
    SID = {erlang:timestamp(), self()},
    ejabberd_sm:open_session(SID, Live, ?HOST, <<"r">>, 0, [{auth_module, anonymous}]),
    ?assertEqual(0, ?M:sweep(?HOST)),
    ejabberd_sm:close_session(SID, Live, ?HOST, <<"r">>),
    ?assertEqual(0, ?M:sweep(?HOST)),	% its session's end removed it
    ?assertEqual([], ?M:mnesia_users(no_such_table, ?HOST)),
    ?assertEqual({<<>>, <<>>}, ?M:user_of(other)),
    %% no mod_last on a host: no candidates from it
    ?assertEqual([], ?M:users(<<"no.such.host">>, mod_last, last_activity, <<"last">>)),
    %% a node starting beside another does not sweep
    leave(Guest, ?HOST),
    ?assertEqual(false, ?M:do_sweep(?HOST, [node(), 'other@node'])),
    ?assertMatch({{ok, 1, <<"gone">>}, [_], [_]}, left(Guest, ?HOST)),
    ?assert(?M:do_sweep(?HOST, [node()]) >= 1),
    ?assertEqual({not_found, [], []}, left(Guest, ?HOST)).

sweep_sql() ->
    Host = <<"sql.example">>,
    Guest = <<"3131313131313131313131">>,
    mod_last:store_last_info(Guest, Host, 1, <<"gone">>),
    ?assert(lists:member(Guest, ?M:users(Host, mod_last, last_activity, <<"last">>))),
    ?assertEqual(1, ?M:sweep(Host)),
    %% a host with no SQL of its own: nothing from it
    ?assertEqual([], catch ?M:sql_users(<<"plain.example">>, <<"last">>)),
    ?assertEqual(not_found, mod_last:get_last_info(Guest, Host)),
    %% the database gives only names of a guest's shape
    Names = [<<"ann">>, <<"g%x-7fa5">>, <<"gyx-7fa5">>, <<"7fa598d93c1e04b2">>, <<"12">>],
    [mod_last:store_last_info(U, Host, 1, <<>>) || U <- Names],
    ?assertEqual([<<"12">>], lists:sort(?M:users(Host, mod_last, last_activity, <<"last">>))),
    Shaped = fun(A) -> {selected, _, Rows} = ejabberd_sql:sql_query(Host, [<<"select username from last where ">>, ?M:shaped_sql(sqlite, A)]),
		       lists:sort([U || [U] <- Rows]) end,
    ?assertEqual([<<"g%x-7fa5">>], Shaped(#{prefix => <<"g%x-">>, hex => 16})),
    ?assertEqual([<<"7fa598d93c1e04b2">>], Shaped(#{prefix => <<>>, hex => 16})),
    ?assertEqual([<<"12">>], ?M:sql_users(Host, <<"last">>)),
    %% PostgreSQL's (the image's), and no filter elsewhere
    ?assertEqual(<<"(username ~ '^[0-9]+$' or username ~ '^[0-9a-f]{16}$')">>,
		 iolist_to_binary([<<"(">>, lists:join(<<" or ">>, ?M:leftover_sql(pgsql, #{prefix => <<>>, hex => 16})), <<")">>])),
    ?assertEqual([], ?M:leftover_sql(mysql, undefined)),
    [mod_last:remove_user(U, Host) || U <- Names].

process() ->
    Proc = gen_mod:get_module_proc(?HOST, ?M),
    Guest = <<"5656565656565656565656">>,
    leave(Guest, ?HOST),
    ok = ?M:ejabberd_started(),
    {error, badarg} = gen_server:call(Proc, sync),
    ?assertEqual({not_found, [], []}, left(Guest, ?HOST)),
    leave(Guest, ?HOST),
    Proc ! startup,
    {error, badarg} = gen_server:call(Proc, sync),
    ?assertEqual({not_found, [], []}, left(Guest, ?HOST)),
    gen_server:cast(Proc, other),
    Proc ! other,
    gen_mod:get_module_proc(<<"nopow.example">>, ?M) ! startup,
    {error, badarg} = gen_server:call(Proc, sync),
    ?assertEqual(ok, ?M:terminate(normal, ?HOST)),
    ?assertEqual({ok, ?HOST}, ?M:code_change(old, ?HOST, extra)),
    %% stopped and started again on a running server
    ok = gen_mod:stop_module(<<"nopow.example">>, ?M),
    _ = gen_mod:start_module(<<"nopow.example">>, ?M),
    ?assert(gen_mod:is_loaded(<<"nopow.example">>, ?M)).
