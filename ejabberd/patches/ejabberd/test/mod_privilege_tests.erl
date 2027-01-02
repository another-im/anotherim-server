%%% mod_privilege (processone/ejabberd#4651, ours, in 26.12) in component_send_packet/1, the hook a
%%% component's every stanza passes, with the permissions table filled as
%%% the module fills it when a component connects (the server's permissions
%%% by component): upstream's ejabberd_SUITE common tests for it are not
%%% run in the build stage, these stand for them.
%%%  - a payload-less result or error to a bare JID goes as it is (the
%%%    release's hook crashed with function_clause on every one, logged at
%%%    error: a push service's answer to each publish);
%%%  - a plain IQ goes as it is, to a service that is no host (upload.,
%%%    pubsub.) and from a component granted nothing (the release dropped
%%%    both, "Component seems disconnected", #4472);
%%%  - a privileged IQ in a granted namespace is forwarded, one in another
%%%    namespace or from a component granted nothing is still dropped;
%%%  - with permission for single pubsub nodes (17-privilege-nodes)
%%%    only items of those nodes of the user's own account pass, and no pubsub
%%%    notification in a message as a user: the cases of
%%%    openfire/modules/privilege's GrantTest and of prosody/patches/prosody-modules/test/test_privilege.lua;
%%%  - with permission for single pubsub#owner nodes only the configuration of
%%%    those nodes passes, and a raise of max_items or persist_items alone.
-module(mod_privilege_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(HOST, <<"example.com">>).
-define(COMP, <<"gateway.example.com">>).
-define(BARE, <<"stranger.example.com">>).
-define(NODES, <<"nodes.example.com">>).
-define(OWNER, <<"owner.example.com">>).
-define(USER, <<"ann@example.com">>).
-define(BOOKMARKS, <<"urn:xmpp:bookmarks:1">>).
-define(KEYS, <<"urn:xmpp:openpgp:0:public-keys">>).

privilege_test_() ->
    {setup, fun setup/0, fun cleanup/1,
     fun(_) ->
	     [{"a payload-less result to the host goes as it is", fun result_no_payload/0},
	      {"a payload-less error goes as it is", fun error_no_payload/0},
	      {"a result with a payload goes as it is", fun result_payload/0},
	      {"a plain get to a service that is no host passes", fun plain_to_service/0},
	      {"a plain set from a component granted nothing passes", fun plain_from_stranger/0},
	      {"a privileged get in a granted namespace is forwarded", fun privileged_granted/0},
	      {"a privileged get in another namespace is dropped", fun privileged_other_ns/0},
	      {"a privileged get from a component granted nothing is dropped", fun privileged_stranger/0},
	      {"an IQ to a full JID is not looked at", fun full_jid/0},
	      {"nodes: items of the granted ones pass", fun nodes_good/0},
	      {"nodes: anything else is dropped", fun nodes_bad/0},
	      {"nodes: by type", fun nodes_by_type/0},
	      {"nodes: bookmarks are private from the first", fun nodes_options/0},
	      {"nodes: one named by the beginning of its name", fun nodes_prefix/0},
	      {"nodes: the user's own account alone", fun nodes_own/0},
	      {"nodes: the whole namespace stays the whole namespace", fun nodes_whole/0},
	      {"nodes: the component's own requests are not looked at", fun nodes_plain/0},
	      {"nodes: no pubsub notification in a message as a user", fun notifications/0},
	      {"nodes: what the configuration may say", fun nodes_option/0},
	      {"owner nodes: the configuration of the granted ones passes", fun owner_good/0},
	      {"owner nodes: anything else is dropped", fun owner_bad/0},
	      {"owner nodes: the user's own account alone", fun owner_own/0},
	      {"owner nodes: the whole namespace stays the whole namespace", fun owner_whole/0},
	      {"owner nodes: the advertisement", fun owner_advertised/0}]
     end}.

%% The table mod_privilege keeps ({ServerHost, #{Component => Access}});
%% ours when no ejabberd of an earlier suite left the module's.
setup() ->
    Own = ets:info(mod_privilege) == undefined,
    Own andalso ets:new(mod_privilege, [named_table, public]),
    true = ets:insert(mod_privilege,
		      {?HOST, #{?COMP => [{message, outgoing}, {iq, [#privilege_namespace{ns = ?NS_ROSTER, type = both},
						#privilege_namespace{ns = ?NS_PUBSUB, type = both},
						#privilege_namespace{ns = ?NS_PUBSUB_OWNER, type = both}]}],
				?NODES => [{message, outgoing}, {iq, [#privilege_namespace{ns = ?NS_PUBSUB, type = none}]},
					   {iq_nodes, [{?BOOKMARKS, both}, {?KEYS, set},
						       {<<?KEYS/binary, ":*">>, set},
						       {<<"urn:x:read">>, get}]}],
				?OWNER => [{iq, [#privilege_namespace{ns = ?NS_PUBSUB_OWNER, type = none}]},
					   {iq_owner_nodes, [{?BOOKMARKS, both}, {<<"urn:x:read">>, get}]}]}}),
    Own.

cleanup(true) -> ets:delete(mod_privilege);
cleanup(false) -> ets:delete(mod_privilege, ?HOST).

hook(IQ) ->
    mod_privilege:component_send_packet({IQ, state}).

iq(Type, From, To, Els) ->
    #iq{type = Type, id = <<"i1">>, from = jid:make(From), to = jid:decode(To), sub_els = Els}.

%% As it comes off the wire: the payload not decoded.
privileged(Type, Ns) ->
    Inner = #iq{type = Type, id = <<"inner">>, from = jid:make(?HOST), to = jid:make(?HOST),
		sub_els = [xmpp:encode(#xmlel{name = <<"query">>, attrs = [{<<"xmlns">>, Ns}]})]},
    xmpp:encode(#privileged_iq{iq = Inner}).

passes(IQ) ->
    ?assertEqual({IQ, state}, hook(IQ)).

result_no_payload() ->
    passes(iq(result, ?COMP, ?HOST, [])),
    passes(iq(result, ?BARE, ?HOST, [])).

error_no_payload() ->
    passes(iq(error, ?COMP, ?HOST, [])).

result_payload() ->
    passes(iq(result, ?COMP, ?HOST, [#xmlel{name = <<"query">>, attrs = [{<<"xmlns">>, ?NS_DISCO_INFO}]}])).

plain_to_service() ->
    passes(iq(get, ?COMP, <<"upload.example.com">>,
	      [#xmlel{name = <<"request">>, attrs = [{<<"xmlns">>, ?NS_HTTP_UPLOAD_0}]}])),
    passes(iq(get, ?COMP, <<"pubsub.example.com">>,
	      [#xmlel{name = <<"query">>, attrs = [{<<"xmlns">>, ?NS_DISCO_INFO}]}])).

plain_from_stranger() ->
    passes(iq(set, ?BARE, ?HOST, [#xmlel{name = <<"query">>, attrs = [{<<"xmlns">>, ?NS_DISCO_INFO}]}])).

privileged_granted() ->
    {Fwd, state} = hook(iq(get, ?COMP, ?HOST, [privileged(get, ?NS_ROSTER)])),
    ?assertMatch(#iq{id = <<"inner">>, type = get}, Fwd),
    ?assertEqual(jid:make(?HOST), xmpp:get_from(Fwd)),
    ?assertEqual({<<"i1">>, ?COMP, jid:make(?HOST)}, xmpp:get_meta(Fwd, privilege_iq)).

privileged_other_ns() ->
    ?assertEqual({drop, state}, hook(iq(get, ?COMP, ?HOST, [privileged(get, ?NS_DISCO_INFO)]))).

privileged_stranger() ->
    ?assertEqual({drop, state}, hook(iq(get, ?BARE, ?HOST, [privileged(get, ?NS_ROSTER)]))).

full_jid() ->
    passes(iq(result, ?COMP, <<"ann@example.com/phone">>, [])),
    passes(iq(get, ?COMP, <<"ann@example.com/phone">>, [privileged(get, ?NS_DISCO_INFO)])).

%% A privileged pubsub request of the component Comp for ann, as it comes
%% off the wire (To none: without a to): does it pass?
pubsub(Comp, Type, To, Ns, Children) ->
    Payload = "<pubsub xmlns='" ++ Ns ++ "'>" ++ Children ++ "</pubsub>",
    ToAttr = case To of none -> ""; _ -> ["' to='", To] end,
    Priv = fxml_stream:parse_element(
	     iolist_to_binary(
	       ["<privileged_iq xmlns='urn:xmpp:privilege:2'><iq xmlns='jabber:client' id='inner' type='",
		atom_to_list(Type), "' from='", ?USER, ToAttr, "'>", Payload, "</iq></privileged_iq>"])),
    ?assertMatch(#xmlel{}, Priv),
    case hook(iq(Type, Comp, ?USER, [Priv])) of
	{#iq{id = <<"inner">>, type = Type} = Fwd, state} ->
	    ?assertEqual(jid:decode(?USER), xmpp:get_from(Fwd)),
	    ?assertNotEqual(undefined, xmpp:get_to(Fwd)),
	    true;
	{drop, state} ->
	    false
    end.

pep(Type, Children) ->
    pubsub(?NODES, Type, ?USER, "http://jabber.org/protocol/pubsub", Children).

nodes_good() ->
    [?assertEqual({C, true}, {C, pep(T, C)})
     || {T, C} <- [{get, "<items node='urn:xmpp:bookmarks:1'/>"},
		   {get, "<items node='urn:xmpp:bookmarks:1'><item id='r'/></items>"},
		   {set, "<retract node='urn:xmpp:bookmarks:1' notify='true'><item id='r'/></retract>"}]].

nodes_bad() ->
    [?assertEqual({C, false}, {C, pep(set, C)})
     || C <- ["", "<publish-options/>", "<items/>", "<publish><item/></publish>",
	      "<items node='urn:xmpp:omemo:2:devices'/>",
	      "<publish node='eu.siacs.conversations.axolotl.devicelist'><item/></publish>",
	      "<publish node='urn:xmpp:omemo:2:devices'><item/></publish>",
	      "<subscribe node='urn:xmpp:bookmarks:1' jid='a@b'/>",
	      "<create node='urn:xmpp:bookmarks:1'/>",
	      "<create node='urn:xmpp:bookmarks:1'/><configure/>",
	      "<items node='urn:xmpp:bookmarks:1'/><publish node='urn:xmpp:avatar:data'/>",
	      "<publish node='urn:xmpp:avatar:data'/><retract node='urn:xmpp:bookmarks:1'/>",
	      "<retract node='urn:xmpp:bookmarks:1'/><configure/>",
	      "<retract node='urn:xmpp:bookmarks:1'/><publish-options node='x' xmlns='urn:x'/>",
	      "<publish xmlns='http://jabber.org/protocol/pubsub#owner' node='urn:xmpp:bookmarks:1'/>",
	      "<retract node='urn:xmpp:bookmarks:1'/>"
	      "<delete xmlns='http://jabber.org/protocol/pubsub#owner' node='urn:xmpp:bookmarks:1'/>"]],
    Owner = "http://jabber.org/protocol/pubsub#owner",
    [?assertEqual({C, false}, {C, pubsub(?NODES, set, ?USER, Owner, C)})
     || C <- ["<delete node='urn:xmpp:bookmarks:1'/>", "<purge node='urn:xmpp:bookmarks:1'/>",
	      "<configure node='urn:xmpp:bookmarks:1'/>", "<affiliations node='urn:xmpp:bookmarks:1'/>"]].

nodes_options() ->
    Options = fun(Fields) ->
		      ["<publish-options><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE' type='hidden'>"
		       "<value>http://jabber.org/protocol/pubsub#publish-options</value></field>",
		       [["<field var='pubsub#", V, "'>", [["<value>", X, "</value>"] || X <- Xs], "</field>"] || {V, Xs} <- Fields],
		       "</x></publish-options>"]
	      end,
    Publish = fun(Node, Fields) ->
		      pep(set, lists:flatten(["<publish node='", Node, "'><item id='r'/></publish>", [Options(F) || F <- Fields]]))
	      end,
    Bookmarks = "urn:xmpp:bookmarks:1",
    Private = {"access_model", ["whitelist"]},
    ?assert(Publish(Bookmarks, [[{"persist_items", ["true"]}, Private]])),
    [?assertEqual({F, false}, {F, Publish(Bookmarks, F)})
     || F <- [[], [[]], [[{"max_items", ["max"]}]], [[{"access_model", ["open"]}]], [[{"access_model", ["presence"]}]], [[{"access_model", []}]],
	      [[Private, {"access_model", ["open"]}]], [[{"access_model", ["whitelist", "open"]}]],
	      [[Private, {"publish_model", ["open"]}]], [[Private], [{"access_model", ["open"]}]]]],
    ?assert(Publish("urn:xmpp:openpgp:0:public-keys:0123", [[{"access_model", ["open"]}]])),
    ?assert(Publish(Bookmarks, [[Private, {"publish_model", ["publishers"]}]])),
    %% the right field where mod_pubsub does not read it
    Field = "<field xmlns='jabber:x:data' var='pubsub#access_model'><value>whitelist</value></field>",
    Decoy = "<y xmlns='urn:y'>" ++ Field ++ "</y>",
    Item = "<publish node='urn:xmpp:bookmarks:1'><item id='r'/></publish>",
    Good = lists:flatten(Options([Private])),
    Other = lists:flatten(Options([{"max_items", ["max"]}])),
    Change = fun(In, From, To) ->
		     Out = lists:flatten(string:replace(In, From, To)),
		     ?assertNotEqual(In, Out),
		     Out
	     end,
    ?assert(pep(set, Item ++ Good)),
    [?assertEqual({C, false}, {C, pep(set, C)})
     || C <- [Change(Item, "<item id='r'/>", "<item id='r'>" ++ Field ++ "</item>"),
	      Change(Item, "<item id='r'/>", "<item id='r'>" ++ Field ++ "</item>") ++ Other,
	      Item ++ Change(Other, "</x>", Decoy ++ "</x>"),
	      Item ++ Change(Other, "</publish-options>", Decoy ++ "</publish-options>"),
	      Item ++ "<publish-options>" ++ Decoy ++ "</publish-options>",
	      Item ++ Good ++ "<publish-options/>", Item ++ "<publish-options/>" ++ Good,
	      Item ++ Change(Good, "</publish-options>", "<x xmlns='jabber:x:data' type='submit'/></publish-options>"),
	      Item ++ Change(Other, "</x>", Change(Field, "jabber:x:data", "urn:y") ++ "</x>"),
	      Item ++ Change(Good, "submit", "form"), Item ++ Change(Good, "jabber:x:data", "urn:y"),
	      Item ++ Change(Good, "publish-options</value>", "node_config</value>"),
	      Item ++ Change(Good, "FORM_TYPE", "x")]].

nodes_by_type() ->
    ?assert(pep(set, "<publish node='urn:xmpp:openpgp:0:public-keys'><item/></publish>")),
    ?assertNot(pep(get, "<items node='urn:xmpp:openpgp:0:public-keys'/>")),
    ?assert(pep(get, "<items node='urn:x:read'/>")),
    ?assertNot(pep(set, "<publish node='urn:x:read'><item/></publish>")).

nodes_prefix() ->
    Publish = fun(Node) -> pep(set, "<publish node='" ++ Node ++ "'><item/></publish>") end,
    ?assert(Publish("urn:xmpp:openpgp:0:public-keys:0123456789ABCDEF0123456789ABCDEF01234567")),
    [?assertEqual({N, false}, {N, Publish(N)})
     || N <- ["urn:xmpp:openpgp:0:public-keys:", "urn:xmpp:openpgp:0:public-keys2",
	      "urn:xmpp:openpgp:0:public-keysX:0123", "urn:xmpp:openpgp:0:secret-key",
	      "urn:xmpp:openpgp:0", "xurn:xmpp:openpgp:0:public-keys:0123",
	      "URN:XMPP:OPENPGP:0:PUBLIC-KEYS:0123", "urn:xmpp:bookmarks:1:x", ""]].

nodes_own() ->
    Ns = "http://jabber.org/protocol/pubsub",
    Items = "<items node='urn:xmpp:bookmarks:1'/>",
    ?assertNot(pubsub(?NODES, get, <<"bob@example.com">>, Ns, Items)),
    ?assertNot(pubsub(?NODES, get, <<"pubsub.example.com">>, Ns, Items)),
    ?assertNot(pubsub(?NODES, get, <<"ann@example.com/phone">>, Ns, Items)).

nodes_whole() ->
    Ns = "http://jabber.org/protocol/pubsub",
    ?assert(pubsub(?COMP, set, ?USER, Ns, "<publish node='urn:xmpp:omemo:2:devices'/>")),
    ?assert(pubsub(?COMP, get, <<"bob@example.com">>, Ns, "<items node='x'/>")).

%% A component's message as it comes off the wire, through the stream's
%% parser, with a prefix said in the stream's header: refused before it is
%% looked at as the user's? One that is not refused runs the user's hook.
notifications() ->
    Self = self(),
    Hook = fun(Acc) -> Self ! as_the_user, Acc end,
    HooksRun = whereis(ejabberd_hooks) /= undefined,
    HooksRun orelse ({ok, _} = ejabberd_hooks:start_link()),
    OptionsThere = ets:info(ejabberd_options) /= undefined,
    OptionsThere orelse (ejabberd_options = ets:new(ejabberd_options, [named_table, public])),
    OptionsThere orelse ets:insert(ejabberd_options, {{validate_stream, global}, false}),
    ejabberd_hooks:add(user_send_packet, ?HOST, Hook, 1),
    Passes = fun(Comp, Payload) ->
		     S0 = fxml_stream:new(self(), infinity),
		     S = fxml_stream:parse(
			   S0, <<"<stream:stream xmlns='jabber:component:accept' xmlns:stream='http://etherx.jabber.org/streams'"
				 " xmlns:q='http://jabber.org/protocol/pubsub#event'>">>),
		     S1 = fxml_stream:parse(
			    S, iolist_to_binary(
				 ["<message from='", Comp, "' to='", ?HOST, "'><privilege xmlns='urn:xmpp:privilege:2'>"
				  "<forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:client' from='", ?USER, "' to='", ?USER, "'>",
				  Payload, "</message></forwarded></privilege></message>"])),
		     El = receive {'$gen_event', {xmlstreamelement, E}} -> E after 2000 -> error(no_element) end,
		     fxml_stream:close(S1),
		     Msg = xmpp:decode(El, <<"jabber:component:accept">>, [ignore_els]),
		     ?assertEqual(stop, mod_privilege:process_message(Msg)),
		     receive as_the_user -> true after 0 -> false end
	     end,
    Ev = "http://jabber.org/protocol/pubsub#event",
    Event = "<event xmlns='" ++ Ev ++ "'><items node='urn:xmpp:omemo:2:devices'/></event>",
    try
	[?assertEqual({P, true}, {P, Passes(?NODES, P)})
	 || P <- ["<body>hi</body>", "<displayed xmlns='urn:xmpp:chat-markers:0' id='1'/>", "<event xmlns='urn:x'/>",
		  "<sent xmlns='urn:xmpp:carbons:2'><forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:client'>"
		  "<body>hi</body></message></forwarded></sent>"]],
	[?assertEqual({P, false}, {P, Passes(?NODES, P)})
	 || P <- [Event, "<body>hi</body>" ++ Event,
		  "<sent xmlns='urn:xmpp:carbons:2'><forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:client'>"
		  ++ Event ++ "</message></forwarded></sent>",
		  "<p:event xmlns:p='" ++ Ev ++ "'/>", "<x xmlns='urn:x' xmlns:p='" ++ Ev ++ "'><p:event/></x>",
		  "<q:event/>", "<x xmlns='" ++ Ev ++ "'><event/></x>"]],
	?assertEqual(true, Passes(?COMP, Event))
    after
	ejabberd_hooks:delete(user_send_packet, ?HOST, Hook, 1),
	OptionsThere orelse ets:delete(ejabberd_options),
	HooksRun orelse gen_server:stop(ejabberd_hooks)
    end.

nodes_plain() ->
    Items = fun(Node) ->
		    #xmlel{name = <<"pubsub">>, attrs = [{<<"xmlns">>, ?NS_PUBSUB}],
			   children = [#xmlel{name = <<"items">>, attrs = [{<<"node">>, Node}]}]}
	    end,
    passes(iq(get, ?NODES, ?USER, [Items(<<"urn:xmpp:avatar:metadata">>)])),
    passes(iq(get, ?NODES, <<"pubsub.example.com">>, [Items(<<"urn:xmpp:stickers:0">>)])).

nodes_option() ->
    Read = fun(Nodes) ->
		   try (mod_privilege:mod_opt_type(iq))(
			 [{?NS_PUBSUB, [{<<"nodes">>, [{N, [{<<"both">>, <<"all">>}]} || N <- Nodes]}]}]) of
		       [{?NS_PUBSUB, [{nodes, Read}]}] -> [N || {N, [{both, _}]} <- Read]
		   catch _:_ -> refused
		   end
	   end,
    Good = [?BOOKMARKS, ?KEYS, <<?KEYS/binary, ":*">>],
    ?assertEqual(Good, Read(Good)),
    [?assertEqual({N, refused}, {N, Read([N])}) || N <- [<<"*">>, <<":*">>, <<"urn:x*">>, <<"urn:*:y">>, <<>>]],
    %% the form without nodes
    ?assertMatch([{?NS_PUBSUB, [{both, _}]}],
		 (mod_privilege:mod_opt_type(iq))([{?NS_PUBSUB, [{<<"both">>, <<"all">>}]}])).

-define(OWNER_NS, "http://jabber.org/protocol/pubsub#owner").

owner(Type, Children) ->
    pubsub(?OWNER, Type, ?USER, ?OWNER_NS, Children).

%% A configure of the bookmarks with a submitted form of these fields
configure(Node, Fields) ->
    lists:flatten(
      ["<configure node='", Node, "'><x xmlns='jabber:x:data' type='submit'>",
       [["<field var='", V, "'>", [["<value>", X, "</value>"] || X <- Xs], "</field>"] || {V, Xs} <- Fields],
       "</x></configure>"]).

-define(FORM_TYPE, {"FORM_TYPE", ["http://jabber.org/protocol/pubsub#node_config"]}).

owner_good() ->
    Bookmarks = "urn:xmpp:bookmarks:1",
    ?assert(owner(get, "<configure node='urn:xmpp:bookmarks:1'/>")),
    ?assert(pubsub(?OWNER, get, none, ?OWNER_NS, "<configure node='urn:xmpp:bookmarks:1'/>")),
    ?assert(owner(get, "<configure node='urn:x:read'/>")),
    [?assertEqual({F, true}, {F, owner(set, configure(Bookmarks, F))})
     || F <- [[?FORM_TYPE, {"pubsub#max_items", ["max"]}],
	      [?FORM_TYPE, {"pubsub#persist_items", ["true"]}],
	      [?FORM_TYPE, {"pubsub#persist_items", ["1"]}],
	      [{"pubsub#persist_items", ["true"]}, ?FORM_TYPE, {"pubsub#max_items", ["max"]}]]],
    ?assert(pubsub(?OWNER, set, none, ?OWNER_NS, configure(Bookmarks, [?FORM_TYPE, {"pubsub#max_items", ["max"]}]))).

owner_bad() ->
    Bookmarks = "urn:xmpp:bookmarks:1",
    Max = {"pubsub#max_items", ["max"]},
    [?assertEqual({F, false}, {F, owner(set, configure(Bookmarks, F))})
     || F <- [[], [?FORM_TYPE], [Max], [?FORM_TYPE, {"pubsub#access_model", ["whitelist"]}],
	      [?FORM_TYPE, Max, {"pubsub#access_model", ["open"]}],
	      [?FORM_TYPE, {"pubsub#max_items", ["10"]}], [?FORM_TYPE, {"pubsub#max_items", ["max", "max"]}],
	      [?FORM_TYPE, {"pubsub#max_items", []}], [?FORM_TYPE, Max, Max],
	      [?FORM_TYPE, {"pubsub#persist_items", ["false"]}], [?FORM_TYPE, {"pubsub#persist_items", ["0"]}],
	      [?FORM_TYPE, ?FORM_TYPE, Max], [{"FORM_TYPE", ["http://jabber.org/protocol/pubsub#publish-options"]}, Max],
	      [?FORM_TYPE, Max, {"pubsub#notify_retract", ["true"]}]]],
    Good = configure(Bookmarks, [?FORM_TYPE, Max]),
    Change = fun(From, To) ->
		     Out = lists:flatten(string:replace(Good, From, To)),
		     ?assertNotEqual(Good, Out),
		     Out
	     end,
    [?assertEqual({C, false}, {C, owner(set, C)})
     || C <- [configure("urn:xmpp:omemo:2:devices", [?FORM_TYPE, Max]), configure("urn:xmpp:bookmarks:1:x", [?FORM_TYPE, Max]),
	      configure("urn:x:read", [?FORM_TYPE, Max]), Change("submit", "form"), Change("jabber:x:data", "urn:y"),
	      Change("<field var='pubsub#max_items'><value>max</value></field>",
		     "<y var='pubsub#max_items'><value>max</value></y>"),
	      Change("</x>", "<y xmlns='urn:y'/></x>"), Change("</x>", "</x><x xmlns='jabber:x:data' type='submit'/>"),
	      Change("<value>max</value>", "<value>max</value><desc/>"),
	      Change("<configure ", "<configure xmlns='urn:y' "),
	      Good ++ Good, Good ++ "<options node='urn:xmpp:bookmarks:1'/>",
	      "<configure node='urn:xmpp:bookmarks:1'/>", "<configure/>",
	      "<delete node='urn:xmpp:bookmarks:1'/>", "<purge node='urn:xmpp:bookmarks:1'/>",
	      "<subscriptions node='urn:xmpp:bookmarks:1'/>", "<affiliations node='urn:xmpp:bookmarks:1'/>",
	      "<default/>", ""]],
    [?assertEqual({C, false}, {C, owner(get, C)})
     || C <- ["<configure node='urn:xmpp:omemo:2:devices'/>", Good, "<configure node='urn:xmpp:bookmarks:1'><x/></configure>",
	      "<subscriptions node='urn:xmpp:bookmarks:1'/>", "<affiliations node='urn:xmpp:bookmarks:1'/>", "<default/>"]],
    %% in the namespace pubsub the nodes of pubsub#owner are nothing
    ?assertNot(pubsub(?OWNER, get, ?USER, "http://jabber.org/protocol/pubsub", "<items node='urn:xmpp:bookmarks:1'/>")),
    %% and the pubsub nodes nothing in pubsub#owner
    ?assertNot(pubsub(?NODES, get, ?USER, ?OWNER_NS, "<configure node='urn:xmpp:bookmarks:1'/>")).

owner_own() ->
    Get = "<configure node='urn:xmpp:bookmarks:1'/>",
    [?assertEqual({To, false}, {To, pubsub(?OWNER, get, To, ?OWNER_NS, Get)})
     || To <- [<<"bob@example.com">>, <<"pubsub.example.com">>, <<"ann@example.com/phone">>, <<"example.com">>]].

owner_whole() ->
    ?assert(pubsub(?COMP, set, ?USER, ?OWNER_NS, "<delete node='urn:xmpp:omemo:2:devices'/>")),
    ?assert(pubsub(?COMP, get, <<"bob@example.com">>, ?OWNER_NS, "<affiliations node='x'/>")).

owner_advertised() ->
    Pubsub = ?NS_PUBSUB, Owner = ?NS_PUBSUB_OWNER,
    Ns = fun(N, T) -> #privilege_namespace{ns = N, type = T} end,
    ?assertEqual([Ns(Pubsub, both), Ns(Owner, both), Ns(?NS_ROSTER, get)],
		 mod_privilege:advertised_namespaces(
		   [Ns(Pubsub, none), Ns(Owner, none), Ns(?NS_ROSTER, get)],
		   [{Pubsub, [{?BOOKMARKS, get}, {?KEYS, set}]}, {Owner, [{?BOOKMARKS, both}]}])),
    ?assertEqual([Ns(Pubsub, set), Ns(Owner, get)],
		 mod_privilege:advertised_namespaces(
		   [Ns(Pubsub, set), Ns(Owner, none)], [{Pubsub, []}, {Owner, [{?BOOKMARKS, get}]}])),
    ?assertEqual([Ns(Owner, both)],
		 mod_privilege:advertised_namespaces([Ns(Owner, set)], [{Owner, [{?BOOKMARKS, get}]}])),
    %% a whole namespace without nodes as it is
    ?assertEqual([Ns(Owner, get)], mod_privilege:advertised_namespaces([Ns(Owner, get)], [{Owner, []}])),
    %% and the configuration reads the nodes of pubsub#owner as those of pubsub
    ?assertMatch([{?NS_PUBSUB_OWNER, [{nodes, [{?BOOKMARKS, [{both, _}]}]}]}],
		 (mod_privilege:mod_opt_type(iq))(
		   [{?NS_PUBSUB_OWNER, [{<<"nodes">>, [{?BOOKMARKS, [{<<"both">>, <<"all">>}]}]}]}])).
