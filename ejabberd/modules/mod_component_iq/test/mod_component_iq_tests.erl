%%% mod_component_iq's tests, on an ejabberd started in this node with
%%% mod_privilege as ejabberd.yml has it: the hook the component's stream
%%% runs on what the gateway sends (ejabberd_service runs
%%% component_send_packet and routes what comes out of it).
-module(mod_component_iq_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(HOST, <<"example.com">>).
-define(GATEWAY, <<"telegram.example.com">>).

j(S) -> jid:decode(S).

ejabberd_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 30, {Name, F}}
	      || {Name, F} <- [{"the module's options", fun options/0},
			       {"mod_privilege alone drops a plain iq to pubsub", fun privilege_drops/0},
			       {"a plain iq to the domain's services goes as it is", fun plain_iqs/0},
			       {"a wrapped iq is mod_privilege's", fun privileged/0},
			       {"what the module leaves alone", fun left_alone/0},
			       {"stopped, the hook goes; started, it comes back", fun restart/0}]]
     end}.

%% What the component's stream does with STANZA: the hook's fold.
send(Stanza) ->
    ejabberd_hooks:run_fold(component_send_packet, {Stanza, state}, []).

create(From, To) ->
    #iq{type = set, id = <<"c1">>, from = j(From), to = j(To),
	sub_els = [#xmlel{name = <<"pubsub">>,
			  attrs = [{<<"xmlns">>, ?NS_PUBSUB}],
			  children = [#xmlel{name = <<"create">>,
					     attrs = [{<<"node">>, <<"urn:xmpp:stickers:0">>}]}]}]}.

options() ->
    ?assertMatch(#{desc := [_]}, mod_component_iq:mod_doc()),
    ?assertEqual([], mod_component_iq:mod_options(?HOST)),
    ?assertEqual([], mod_component_iq:depends(?HOST, [])),
    ?assertEqual(ok, mod_component_iq:reload(?HOST, #{}, #{})),
    ?assert(gen_mod:is_loaded(?HOST, mod_privilege)),
    ?assert(gen_mod:is_loaded(?HOST, mod_component_iq)).

%% The bug itself (processone/ejabberd#4472): mod_privilege's hook alone
%% drops the gateway's create on pubsub.<domain>.
privilege_drops() ->
    ?assertMatch({drop, state},
		 mod_privilege:component_send_packet({create(?GATEWAY, <<"pubsub.example.com">>), state})).

%% The sticker catalogue's create and publish on pubsub.<domain>, a slot
%% asked of upload.<domain> as a peer's JID, a disco#info of the domain:
%% each comes out of the hooks as it went in.
plain_iqs() ->
    Create = create(?GATEWAY, <<"pubsub.example.com">>),
    ?assertEqual({Create, state}, send(Create)),
    Slot = #iq{type = get, id = <<"s1">>, from = j(<<"1001@telegram.example.com">>),
	       to = j(<<"upload.example.com">>),
	       sub_els = [#upload_request_0{filename = <<"sticker.webp">>, size = 1,
					    xmlns = ?NS_HTTP_UPLOAD_0}]},
    ?assertEqual({Slot, state}, send(Slot)),
    Disco = #iq{type = get, id = <<"d1">>, from = j(?GATEWAY), to = j(?HOST),
		sub_els = [#disco_info{}]},
    ?assertEqual({Disco, state}, send(Disco)).

%% An iq wrapped in <privileged_iq/> still goes through mod_privilege,
%% which drops one it has granted nothing for.
privileged() ->
    Inner = #xmlel{name = <<"iq">>,
		   attrs = [{<<"xmlns">>, <<"jabber:client">>}, {<<"type">>, <<"get">>},
			    {<<"id">>, <<"x">>}, {<<"to">>, <<"ann@example.com">>}],
		   children = [#xmlel{name = <<"query">>, attrs = [{<<"xmlns">>, <<"jabber:iq:roster">>}]}]},
    Wrapped = #iq{type = get, id = <<"p1">>, from = j(?GATEWAY), to = j(?HOST),
		  sub_els = [#xmlel{name = <<"privileged_iq">>,
				    attrs = [{<<"xmlns">>, <<"urn:xmpp:privilege:2">>}],
				    children = [Inner]}]},
    ?assertMatch({drop, state}, send(Wrapped)).

left_alone() ->
    Err = #iq{type = error, id = <<"e1">>, from = j(?GATEWAY), to = j(<<"pubsub.example.com">>),
	      sub_els = [xmpp:err_bad_request()]},
    ?assertEqual({Err, state}, mod_component_iq:component_send_packet({Err, state})),
    Full = #iq{type = get, id = <<"f1">>, from = j(?GATEWAY), to = j(<<"ann@example.com/phone">>),
	       sub_els = [#ping{}]},
    ?assertEqual({Full, state}, mod_component_iq:component_send_packet({Full, state})),
    Msg = #message{from = j(?GATEWAY), to = j(<<"ann@example.com">>)},
    ?assertEqual({Msg, state}, mod_component_iq:component_send_packet({Msg, state})).

restart() ->
    Create = create(?GATEWAY, <<"pubsub.example.com">>),
    ok = mod_component_iq:stop(?HOST),
    ?assertMatch({drop, state}, send(Create)),
    ok = mod_component_iq:start(?HOST, #{}),
    ?assertEqual({Create, state}, send(Create)),
    %% another host still running the module keeps the hook
    elsewhere().

%% gen_mod:is_loaded_elsewhere/2 reads the module table (ejabberd_modules,
%% keyed {Module, Host}): a copy of this host's entry for a second host
%% keeps the hook when this host stops the module.
elsewhere() ->
    Other = <<"other.example.com">>,
    [Entry] = ets:lookup(ejabberd_modules, {mod_component_iq, ?HOST}),
    true = ets:insert(ejabberd_modules, setelement(2, Entry, {mod_component_iq, Other})),
    ok = mod_component_iq:stop(?HOST),
    Create = create(?GATEWAY, <<"pubsub.example.com">>),
    ?assertEqual({Create, state}, send(Create)),
    true = ets:delete(ejabberd_modules, {mod_component_iq, Other}).
