%%% mod_account_quota's tests, on an ejabberd started in this node with PEP
%%% and the quota at 1000 bytes (the suite's .yml): publishes routed as a
%%% client's IQs, through the router's filter_packet to mod_pubsub, and the
%%% ledger against what the storage keeps -- a publish, a replace, a
%%% retract, a purge, a node deleted, the refusal at the exact boundary
%%% (the items there still readable), a shrink of a full account, the
%%% rebuild, an item a node's max_items evicted, a node that keeps no item,
%%% an account the access rule leaves free, a removed account; the
%%% vCard and private storage in the kept part, usage by part, the
%%% commands and the timer. The archive's tests are the suites' own
%%% (mam/0, mam_down/0): MAM on SQL in mod_account_quota_sql_tests.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("pubsub.hrl").

-define(HOST, <<"example.com">>).
-define(M, mod_account_quota).
-define(LIMIT, 1000).

%%--------------------------------------------------------------------
%% Payloads of a size
%%--------------------------------------------------------------------

%% The overhead of el/1's element around its text.
overhead() ->
    ?M:payload_size([#xmlel{name = <<"x">>, attrs = [{<<"xmlns">>, <<"t">>}], children = [{xmlcdata, <<"a">>}]}]) - 1.

%% A payload of exactly N bytes as the quota counts them.
el(N) ->
    [#xmlel{name = <<"x">>, attrs = [{<<"xmlns">>, <<"t">>}],
	    children = [{xmlcdata, binary:copy(<<"a">>, N - overhead())}]}].

payload_size_test() ->
    ?assertEqual(0, ?M:payload_size([])),
    ?assertEqual(0, ?M:payload_size([{xmlcdata, <<"  ">>}])),
    ?assertEqual(byte_size(<<"<x xmlns='t'>abc</x>">>),
		 ?M:payload_size([#xmlel{name = <<"x">>, attrs = [{<<"xmlns">>, <<"t">>}],
					 children = [{xmlcdata, <<"abc">>}]}])),
    ?assertEqual(300, ?M:payload_size(el(300))),
    ?assertEqual(500, ?M:payload_size(el(200) ++ [{xmlcdata, <<"\n">>}] ++ el(300))).

%%--------------------------------------------------------------------
%% On a server
%%--------------------------------------------------------------------

server_test_() ->
    {setup,
     fun() ->
	     Dir = test_runner:start_ejabberd(?MODULE),
	     {atomic, ok} = mnesia:clear_table(account_quota_item),
	     {atomic, ok} = mnesia:clear_table(account_quota_account),
	     ?M:set_pause(0),
	     Dir
     end,
     fun(Dir) -> test_runner:stop_ejabberd(Dir) end,
     fun(_) ->
	     [{timeout, 60, {Name, F}}
	      || {Name, F} <- [{"publish, replace, retract: the ledger follows", fun ledger/0},
			       {"the exact boundary; the items there readable", fun boundary/0},
			       {"a full account may replace with no more", fun shrink/0},
			       {"a node deleted frees its items", fun delete_node/0},
			       {"a node that keeps no item", fun transient/0},
			       {"a purge (no hook) is found by the rebuild a refusal asks for", fun purge/0},
			       {"the rebuild pause: no second rebuild at once", fun pause/0},
			       {"the ledger rebuilt from the storage after a start", fun rebuild/0},
			       {"an item a node's max_items evicted", fun evicted/0},
			       {"max_items_node unlimited", fun unlimited/0},
			       {"an account the access rule leaves free", fun free/0},
			       {"a removed account", fun removed/0},
			       {"what is not a publish to an account passes", fun others/0},
			       {"no mod_pubsub: nothing to read, the ledger decides", fun no_pubsub/0},
			       {"the storage failing under the rebuild", fun store_down/0},
			       {"the vCard and private storage count in the kept part", fun kept/0},
			       {"usage by part", fun usage/0},
			       {"the commands", fun commands/0},
			       {"the timer", fun timer/0},
			       {"the archive: measured and trimmed", fun mam/0},
			       {"the archive's store failing", fun mam_down/0}]]
     end}.

jid(U) -> jid:make(U, ?HOST).
pep(U) -> {U, ?HOST, <<>>}.

%% A publish as a client sends it, to its own bare JID: result, or the
%% error's reason and type.
publish(U, Node, Id, Payload) ->
    publish(U, ?HOST, Node, Id, Payload).
publish(U, S, Node, Id, Payload) ->
    Pubsub = #pubsub{publish = #ps_publish{node = Node, items = [#ps_item{id = Id, sub_els = Payload}]}},
    iq(jid:make(U, S, <<"phone">>), jid:make(U, S), xmpp:encode(Pubsub)).

iq(From, To, El) ->
    ejabberd_router:route_iq(#iq{type = set, id = p1_rand:get_string(), from = From, to = To,
				 sub_els = [El]}, ctx, self(), 5000),
    receive
	{iq_reply, #iq{type = result}, ctx} -> result;
	{iq_reply, #iq{type = error} = R, ctx} ->
	    #stanza_error{reason = Reason, type = Type} = xmpp:get_error(R),
	    {Reason, Type};
	{iq_reply, timeout, ctx} -> timeout
    after 6000 -> error(no_reply)
    end.

%% A node with a configuration (direct, as the server's own code would).
node(U, Node, Config) ->
    {result, _} = mod_pubsub:create_node(pep(U), ?HOST, Node, jid(U), <<"pep">>, all, Config),
    ok.

retract(U, Node, Id) ->
    {result, _} = mod_pubsub:delete_item(pep(U), Node, jid(U), Id),
    ok.

items(U, Node) ->
    case mod_pubsub:get_items(pep(U), Node) of
	Items when is_list(Items) -> lists:sort([Id || #pubsub_item{itemid = {Id, _}} <- Items]);
	Err -> Err
    end.

full() -> {'resource-constraint', wait}.

ledger() ->
    U = <<"ann">>,
    ok = node(U, <<"n1">>, [{max_items, max}]),
    ?assertEqual(result, publish(U, <<"n1">>, <<"a">>, el(100))),
    ?assertEqual([{<<"n1">>, <<"a">>, 100}], ?M:ledger(U, ?HOST)),
    %% the id replaced: the old size freed
    ?assertEqual(result, publish(U, <<"n1">>, <<"a">>, el(250))),
    ?assertEqual(result, publish(U, <<"n1">>, <<"b">>, el(50))),
    ?assertEqual([{<<"n1">>, <<"a">>, 250}, {<<"n1">>, <<"b">>, 50}], ?M:ledger(U, ?HOST)),
    ?assertEqual(300, ?M:total({U, ?HOST})),
    ok = retract(U, <<"n1">>, <<"a">>),
    ?assertEqual([{<<"n1">>, <<"b">>, 50}], ?M:ledger(U, ?HOST)),
    %% an item with no id: the server names it, the ledger has it
    ?assertEqual(result, publish(U, <<"n1">>, <<>>, el(60))),
    ?assertEqual(110, ?M:total({U, ?HOST})).

boundary() ->
    U = <<"bob">>,
    ok = node(U, <<"n1">>, [{max_items, max}]),
    ok = node(U, <<"n2">>, [{max_items, max}]),
    ?assertEqual(result, publish(U, <<"n1">>, <<"a">>, el(600))),
    ?assertEqual(result, publish(U, <<"n2">>, <<"b">>, el(380))),
    %% one byte past: refused, type wait; nothing stored, nothing evicted
    ?assertEqual(full(), publish(U, <<"n2">>, <<"c">>, el(21))),
    ?assertEqual([<<"b">>], items(U, <<"n2">>)),
    ?assertEqual([<<"a">>], items(U, <<"n1">>)),
    %% to the very byte: taken
    ?assertEqual(result, publish(U, <<"n2">>, <<"c">>, el(20))),
    ?assertEqual(?LIMIT, ?M:total({U, ?HOST})),
    ?assertEqual(full(), publish(U, <<"n1">>, <<"d">>, el(20))),
    %% a new node is refused alike, and not made
    ?assertEqual(full(), publish(U, <<"n3">>, <<"e">>, el(50))),
    ?assertMatch({error, _}, items(U, <<"n3">>)),
    ?assertEqual([<<"b">>, <<"c">>], items(U, <<"n2">>)).

shrink() ->
    U = <<"bob">>,			% full from boundary/0
    ?assertEqual(?LIMIT, ?M:total({U, ?HOST})),
    ?assertEqual(result, publish(U, <<"n1">>, <<"a">>, el(600))),	% the same size
    ?assertEqual(full(), publish(U, <<"n2">>, <<"c">>, el(21))),
    ?assertEqual(result, publish(U, <<"n1">>, <<"a">>, el(500))),
    ?assertEqual(full(), publish(U, <<"n1">>, <<"a">>, el(601))),
    ?assertEqual(result, publish(U, <<"n1">>, <<"a">>, el(600))),
    ?assertEqual(?LIMIT, ?M:total({U, ?HOST})).

delete_node() ->
    U = <<"bob">>,
    ?assertEqual({result, undefined}, mod_pubsub:delete_node(pep(U), <<"n2">>, jid(U))),
    ?assertEqual([{<<"n1">>, <<"a">>, 600}], ?M:ledger(U, ?HOST)),
    ?assertEqual(result, publish(U, <<"n1">>, <<"z">>, el(400))).

purge() ->
    U = <<"cat">>,
    ok = node(U, <<"n1">>, [{max_items, max}]),
    ?assertEqual(result, publish(U, <<"n1">>, <<"a">>, el(900))),
    Purge = xmpp:encode(#pubsub_owner{purge = <<"n1">>}),
    ?assertEqual(result, iq(jid:make(U, ?HOST, <<"phone">>), jid(U), Purge)),
    %% no hook told the ledger; the refusal's rebuild finds the room
    ?assertEqual([{<<"n1">>, <<"a">>, 900}], ?M:ledger(U, ?HOST)),
    ?assertEqual(result, publish(U, <<"n1">>, <<"b">>, el(800))),
    ?assertEqual([{<<"n1">>, <<"b">>, 800}], ?M:ledger(U, ?HOST)).

pause() ->
    U = <<"cat">>,			% 800 in n1
    Purge = xmpp:encode(#pubsub_owner{purge = <<"n1">>}),
    ?assertEqual(result, iq(jid:make(U, ?HOST, <<"phone">>), jid(U), Purge)),
    ?M:set_pause(3600000),
    try
	%% the ledger was rebuilt a moment ago: refused on it alone
	?assertEqual(full(), publish(U, <<"n1">>, <<"c">>, el(300))),
	%% a rebuild long ago: done again
	[A] = mnesia:dirty_read(account_quota_account, {U, ?HOST}),
	mnesia:dirty_write(setelement(3, A, erlang:system_time(millisecond) - 3600000)),
	?assertEqual(result, publish(U, <<"n1">>, <<"c">>, el(300)))
    after
	?M:set_pause(0)
    end.

rebuild() ->
    U = <<"dan">>,
    ok = node(U, <<"n1">>, [{max_items, max}]),
    ok = node(U, <<"n2">>, [{max_items, max}]),
    ?assertEqual(result, publish(U, <<"n1">>, <<"a">>, el(400))),
    ?assertEqual(result, publish(U, <<"n2">>, <<"b">>, el(300))),
    Before = ?M:ledger(U, ?HOST),
    %% as after a start: the ledger empty
    {atomic, ok} = mnesia:clear_table(account_quota_item),
    {atomic, ok} = mnesia:clear_table(account_quota_account),
    ?assertEqual([], ?M:ledger(U, ?HOST)),
    ?assertEqual(full(), publish(U, <<"n2">>, <<"c">>, el(301))),
    ?assertEqual(Before, ?M:ledger(U, ?HOST)),
    ?assertEqual(ok, ?M:rebuild({U, ?HOST}, 0)),
    ?assertEqual(Before, ?M:ledger(U, ?HOST)),
    ?assertEqual(result, publish(U, <<"n2">>, <<"c">>, el(300))).

evicted() ->
    U = <<"eve">>,
    %% the avatar's way: max_items 1, every new item a new id
    ok = node(U, <<"av">>, [{max_items, 1}]),
    ?assertEqual(result, publish(U, <<"av">>, <<"a">>, el(600))),
    ?assertEqual(result, publish(U, <<"av">>, <<"b">>, el(600))),
    ?assertEqual([<<"b">>], items(U, <<"av">>)),
    ?assertEqual([{<<"av">>, <<"b">>, 600}], ?M:ledger(U, ?HOST)),
    %% PEP's default node (max_items 1)
    ?assertEqual(result, publish(U, <<"def">>, <<"a">>, el(100))),
    ?assertEqual(result, publish(U, <<"def">>, <<"b">>, el(100))),
    ?assertEqual([{<<"av">>, <<"b">>, 600}, {<<"def">>, <<"b">>, 100}], ?M:ledger(U, ?HOST)),
    %% a node of three: the fourth new id drops the oldest, which the
    %% check counts as freed (the ledger alone would refuse it)
    ok = node(U, <<"three">>, [{max_items, 3}]),
    [?assertEqual(result, publish(U, <<"three">>, Id, el(90))) || Id <- [<<"1">>, <<"2">>, <<"3">>]],
    ?assertEqual(970, ?M:total({U, ?HOST})),
    ?assertEqual(result, publish(U, <<"three">>, <<"4">>, el(120))),
    ?assertEqual([<<"2">>, <<"3">>, <<"4">>], items(U, <<"three">>)),
    ?assertEqual(1000, ?M:total({U, ?HOST})),
    %% a replace in it drops nothing: its own old size alone is freed
    ?assertEqual(full(), publish(U, <<"three">>, <<"2">>, el(91))),
    ?assertEqual(result, publish(U, <<"three">>, <<"2">>, el(90))),
    %% the avatar's node: a bigger new one, the old one dropped
    ?assertEqual(result, publish(U, <<"av">>, <<"c">>, el(600))),
    ?assertEqual(full(), publish(U, <<"av">>, <<"d">>, el(601))),
    ?assertEqual([<<"c">>], items(U, <<"av">>)).

unlimited() ->
    S = <<"unlimited.example">>,
    U = <<"fay">>,
    {result, _} = mod_pubsub:create_node({U, S, <<>>}, S, <<"n1">>, jid:make(U, S), <<"pep">>, all,
					 [{max_items, max}]),
    [?assertEqual(result, publish(U, S, <<"n1">>, integer_to_binary(I), el(100))) || I <- lists:seq(1, 10)],
    ?assertEqual(full(), publish(U, S, <<"n1">>, <<"11">>, el(100))),
    ?assertEqual(?LIMIT, ?M:total({U, S})).

transient() ->
    U = <<"bob">>,			% full again: n1 holds 600 + 400
    ?assertEqual(?LIMIT, ?M:total({U, ?HOST})),
    ok = node(U, <<"tr">>, [{persist_items, false}, {send_last_published_item, never}]),
    ?assertEqual(result, publish(U, <<"tr">>, <<"a">>, el(100))),
    ?assertEqual([], [R || {<<"tr">>, _, _} = R <- ?M:ledger(U, ?HOST)]),
    ?assertEqual(full(), publish(U, <<"n1">>, <<"x">>, el(100))),
    %% one that keeps its last item to send it: that one counts
    ok = node(U, <<"tr1">>, [{persist_items, false}]),
    ?assertEqual(full(), publish(U, <<"tr1">>, <<"a">>, el(100))).

free() ->
    U = <<"freddy">>,
    ok = node(U, <<"n1">>, [{max_items, max}]),
    ?assertEqual(result, publish(U, <<"n1">>, <<"a">>, el(900))),
    ?assertEqual(result, publish(U, <<"n1">>, <<"b">>, el(900))),
    ?assertEqual([<<"a">>, <<"b">>], items(U, <<"n1">>)).

removed() ->
    U = <<"gus">>,
    ok = ejabberd_auth:try_register(U, ?HOST, <<"secret">>),
    ?assertEqual(result, publish(U, <<"n1">>, <<"a">>, el(100))),
    ?assertNotEqual([], ?M:ledger(U, ?HOST)),
    ok = ejabberd_auth:remove_user(U, ?HOST),
    ?assertEqual([], ?M:ledger(U, ?HOST)),
    ?assertEqual([], mnesia:dirty_read(account_quota_account, {U, ?HOST})).

others() ->
    Ann = jid:make(<<"ann">>, ?HOST, <<"phone">>),
    %% not a publish, not a pubsub element, not decodable, not to an
    %% account, not a set: as they were
    Get = #iq{type = get, from = Ann, to = jid(<<"bob">>), sub_els = []},
    ?assertEqual(Get, ?M:filter_packet(Get)),
    Retract = #iq{type = set, from = Ann, to = jid(<<"ann">>),
		  sub_els = [xmpp:encode(#pubsub{retract = #ps_retract{node = <<"n1">>,
								       items = [#ps_item{id = <<"b">>}]}})]},
    ?assertEqual(Retract, ?M:filter_packet(Retract)),
    Other = Retract#iq{sub_els = [#xmlel{name = <<"query">>, attrs = [{<<"xmlns">>, <<"jabber:iq:version">>}]}]},
    ?assertEqual(Other, ?M:filter_packet(Other)),
    Bad = Retract#iq{sub_els = [#xmlel{name = <<"pubsub">>, attrs = [{<<"xmlns">>, ?NS_PUBSUB}],
				       children = [#xmlel{name = <<"publish">>}]}]},
    ?assertEqual(Bad, ?M:filter_packet(Bad)),
    Service = Retract#iq{to = jid:make(<<"pubsub.", ?HOST/binary>>)},
    ?assertEqual(Service, ?M:filter_packet(Service)),
    Remote = Retract#iq{to = jid:make(<<"ann">>, <<"elsewhere.example">>)},
    ?assertEqual(Remote, ?M:filter_packet(Remote)),
    Msg = #message{from = Ann, to = jid(<<"bob">>)},
    ?assertEqual(Msg, ?M:filter_packet(Msg)),
    ?assertEqual(drop, ?M:filter_packet(drop)),
    %% a service's node, not an account's: the hooks leave the ledger alone
    ?assertEqual(ok, ?M:pubsub_publish_item(?HOST, <<"n">>, jid(<<"ann">>), jid:make(<<"pubsub.", ?HOST/binary>>),
					    <<"i">>, el(100))),
    ?assertEqual(ok, ?M:pubsub_delete_item(?HOST, <<"n">>, jid(<<"ann">>), jid:make(<<"pubsub.", ?HOST/binary>>),
					   <<"i">>)),
    ?assertEqual(ok, ?M:pubsub_delete_node(?HOST, <<"pubsub.", ?HOST/binary>>, <<"n">>, 1)),
    %% the module's options and the rest of gen_mod
    ?assertEqual([{mod_pubsub, soft}, {mod_mam, soft}, {mod_http_upload, soft}], ?M:depends(?HOST, #{})),
    ?assertMatch(#{desc := _, opts := [_, _, _, _, _, _, _, _]}, ?M:mod_doc()).

no_pubsub() ->
    S = <<"nopubsub.example">>,
    U = <<"hal">>,
    %% the storage cannot be read: no rebuild; the ledger (empty) decides
    ?assertEqual(error, ?M:rebuild({U, S}, 0)),
    IQ = fun(N) ->
		 Pubsub = #pubsub{publish = #ps_publish{node = <<"n1">>,
							items = [#ps_item{id = <<"a">>, sub_els = el(N)}]}},
		 #iq{type = set, from = jid:make(U, S, <<"phone">>), to = jid:make(U, S),
		     sub_els = [xmpp:encode(Pubsub)]}
	 end,
    ?assertEqual(IQ(1000), ?M:filter_packet(IQ(1000))),
    ?assertEqual(drop, ?M:filter_packet(IQ(1001))),
    %% the publish hook of a node the tree does not have
    ?assertEqual(ok, ?M:pubsub_publish_item(S, <<"n1">>, jid:make(U, S), jid:make(U, S), <<"a">>, el(100))),
    ?assertEqual([{<<"n1">>, <<"a">>, 100}], ?M:ledger(U, S)),
    ?assertEqual([], ?M:node_rows({U, S}, #pubsub_node{nodeid = {{U, S, <<>>}, <<"n1">>}, id = 1,
							type = <<"pep">>})),
    ?assertEqual(ok, ?M:stop(S)).

%%--------------------------------------------------------------------
%% The kept part, usage, the commands, the timer
%%--------------------------------------------------------------------

vcard_el(N) ->
    %% a vCard of N bytes as stored: <vCard xmlns='vcard-temp'><FN>...</FN></vCard>
    Pad = N - byte_size(<<"<vCard xmlns='vcard-temp'><FN></FN></vCard>">>),
    #vcard_temp{fn = binary:copy(<<"v">>, Pad)}.

set_vcard(U, N) ->
    ok = mod_vcard:set_vcard(U, ?HOST, vcard_el(N)),
    ?assertEqual(N, ?M:payload_size(mod_vcard:get_vcard(U, ?HOST))).

%% private storage of N bytes under one namespace
private_el(N) ->
    Pad = N - byte_size(<<"<p xmlns='urn:test:private'></p>">>),
    #xmlel{name = <<"p">>, attrs = [{<<"xmlns">>, <<"urn:test:private">>}],
	   children = [{xmlcdata, binary:copy(<<"p">>, Pad)}]}.

set_private(U, N) ->
    ok = mod_private:set_data(jid(U), [{<<"urn:test:private">>, private_el(N)}]).

kept() ->
    U = <<"ken">>,
    set_vcard(U, 300),
    set_private(U, 200),
    ok = node(U, <<"n1">>, [{max_items, max}]),
    %% the first publish reads the account: 500 kept beside PEP
    ?assertEqual(full(), publish(U, <<"n1">>, <<"a">>, el(501))),
    ?assertEqual(result, publish(U, <<"n1">>, <<"a">>, el(500))),
    ?assertEqual(full(), publish(U, <<"n1">>, <<"b">>, el(20))),
    %% a smaller vCard: the refusal's rebuild reads it again
    set_vcard(U, 100),
    ?assertEqual(result, publish(U, <<"n1">>, <<"b">>, el(200))),
    ?assertEqual(full(), publish(U, <<"n1">>, <<"c">>, el(20))),
    Usage = ?M:usage(U, ?HOST),
    ?assertEqual(700, proplists:get_value(pep, Usage)),
    ?assertEqual(100, proplists:get_value(vcard, Usage)),
    ?assertEqual(200, proplists:get_value(private, Usage)).

usage() ->
    U = <<"lea">>,
    _ = ejabberd_auth:try_register(U, ?HOST, <<"secret">>),	% registered by the suite before, maybe
    set_vcard(U, 150),
    set_private(U, 120),
    ?assertEqual(result, publish(U, <<"n1">>, <<"a">>, el(90))),
    Msg = #message{id = <<"m1">>, type = chat, from = jid:make(<<"ann">>, ?HOST, <<"phone">>), to = jid(U),
		   body = [#text{data = <<"hello">>}]},
    ejabberd_router:route(Msg),
    Usage = wait_usage(U, fun(Us) -> proplists:get_value(offline, Us) > 0 end),
    ?assertMatch([{pep, 90}, {vcard, 150}, {private, 120}, {offline, _}, {mam, _}, {total, _}, {limit, ?LIMIT}],
		 Usage),
    ?assertEqual(lists:sum([B || {P, B} <- Usage, P /= total, P /= limit]), proplists:get_value(total, Usage)),
    %% no pubsub: PEP by the ledger
    S = <<"nopubsub.example">>,
    ?assertMatch([{pep, 100}, {vcard, 0}, {private, 0}, {offline, 0}, {mam, 0}, {total, 100}, {limit, ?LIMIT}],
		 ?M:usage(<<"hal">>, S)).

wait_usage(U, Ready) ->
    wait_usage(U, Ready, 50).
wait_usage(U, Ready, N) ->
    Us = ?M:usage(U, ?HOST),
    case Ready(Us) orelse N == 0 of
	true -> Us;
	false -> timer:sleep(100), wait_usage(U, Ready, N - 1)
    end.

commands() ->
    {ok, _} = ?M:account_quota_cleanup(),
    {ok, Text} = ?M:account_quota_cleanup_account(<<"lea">>, ?HOST),
    ?assertMatch({_, _}, binary:match(Text, <<"lea@example.com: ">>)),
    Usage = ?M:account_quota_usage(<<"Lea">>, ?HOST),
    ?assertMatch([{<<"pep">>, 90}, {<<"vcard">>, 150} | _], Usage),
    ?assertEqual({<<"limit">>, ?LIMIT}, lists:last(Usage)),
    ?assertMatch({error, invalid_user, 1, _}, ?M:account_quota_usage(<<"a@b">>, ?HOST)),
    ?assertMatch({error, invalid_user, 1, _}, ?M:account_quota_cleanup_account(<<>>, ?HOST)),
    ?assertMatch({error, invalid_host, 1, _}, ?M:account_quota_usage(<<"lea">>, <<"a", 0, "b">>)),
    ?assertMatch({error, invalid_host, 1, _}, ?M:account_quota_usage(<<"lea">>, <<"elsewhere.example">>)).

timer() ->
    Proc = gen_mod:get_module_proc(?HOST, ?M),
    {?HOST, TRef} = sys:get_state(Proc),
    ?assert(is_reference(TRef)),
    %% the timer's message: a cleanup, and the next one scheduled
    Proc ! {timeout, TRef, cleanup},
    {?HOST, TRef2} = sys:get_state(Proc),
    ?assert(is_reference(TRef2) andalso TRef2 /= TRef),
    %% a stale timer's message, anything else: nothing
    Proc ! {timeout, TRef, cleanup},
    Proc ! other,
    ?assertEqual(ok, gen_server:call(Proc, anything)),
    gen_server:cast(Proc, anything),
    ?assertEqual({?HOST, TRef2}, sys:get_state(Proc)),
    %% reload: scheduled again
    ok = ?M:reload(?HOST, #{}, #{}),
    {?HOST, TRef3} = sys:get_state(Proc),
    ?assert(TRef3 /= TRef2),
    %% cleanup_interval infinity: none
    ?assertEqual({<<"unlimited.example">>, undefined},
		 sys:get_state(gen_mod:get_module_proc(<<"unlimited.example">>, ?M))),
    ?assert(?M:leader()),
    ?assertEqual(ok, ?M:terminate(normal, x)),
    ?assertEqual({ok, x}, ?M:code_change(old, x, extra)).
