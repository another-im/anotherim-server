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
			       {"the patched mod_privilege alone lets a plain iq to pubsub pass", fun privilege_passes/0},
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

%% The bug itself (processone/ejabberd#4472): the release's mod_privilege
%% hook alone dropped the gateway's create on pubsub.<domain>. The image's
%% is patched (ejabberd/patches/ejabberd-mod-privilege.patch, #4651) and
%% lets it pass as this module does, which is now redundant beside it.
privilege_passes() ->
    Create = create(?GATEWAY, <<"pubsub.example.com">>),
    ?assertEqual({Create, state}, mod_privilege:component_send_packet({Create, state})).

%% Whether the module's handler is on the (global) hook: what stopping and
%% starting it are seen by, since the patched mod_privilege lets the same
%% iqs through and the fold's result is the same either way.
hooked() ->
    [{_, Handlers, _}] = ets:lookup(hooks, {component_send_packet, global}),
    lists:any(fun(H) -> lists:member(mod_component_iq, tuple_to_list(H)) end, Handlers).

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
    ?assert(hooked()),
    ok = mod_component_iq:stop(?HOST),
    ?assertNot(hooked()),
    ok = mod_component_iq:start(?HOST, #{}),
    ?assert(hooked()),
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
    ?assert(hooked()),
    true = ets:delete(ejabberd_modules, {mod_component_iq, Other}).
