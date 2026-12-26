%%% ../20-caps-ask-again.patch and 21-caps-last-items.patch in an ejabberd
%%% started in this node: when mod_caps asks a client for the features
%%% behind its caps (XEP-0115), and what the client gets once they are known.
%%% The test's process is the client: its session, or a route to it.
-module(caps_question_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(HOST, <<"example.com">>).
-define(REMOTE, <<"example.net">>).
-define(NODE, <<"urn:test:node">>).

caps_question_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{"a question lost with its stream is asked again in the next session", fun lost_with_stream/0},
	      {"a session is asked once", fun once/0},
	      {"asked again after an error", fun after_error/0},
	      {"not after an answer whose hash is wrong", fun wrong_hash/0},
	      {"a client of another server is asked again after an error", fun remote/0},
	      {"features known are not asked for", fun known/0},
	      {"the last items come once the features are known", fun last_items/0},
	      {"and not to a client of another server by that way", fun last_items_remote/0}]
     end}.

lost_with_stream() ->
    Caps = caps(<<"lost">>),
    session(<<"lost">>, fun(S) -> presence(S, Caps), ?assertMatch(#iq{}, question()) end),
    session(<<"lost">>, fun(S) -> presence(S, Caps), ?assertMatch(#iq{}, question()) end).

once() ->
    Caps = caps(<<"once">>),
    session(<<"once">>,
	    fun(S) ->
		    presence(S, Caps),
		    ?assertMatch(#iq{}, question()),
		    presence(S, Caps),
		    ?assertEqual(none, question())
	    end).

after_error() ->
    Caps = caps(<<"error">>),
    session(<<"error">>,
	    fun(S) ->
		    presence(S, Caps),
		    refuse(question()),
		    presence(S, Caps),
		    ?assertMatch(#iq{}, question())
	    end).

wrong_hash() ->
    Caps = caps(<<"wrong">>),
    session(<<"wrong">>,
	    fun(S) ->
		    presence(S, Caps),
		    answer(question(), <<"another">>),
		    presence(S, Caps),
		    ?assertEqual(none, question())
	    end).

remote() ->
    ok = ejabberd_router:register_route(?REMOTE, ?HOST),
    From = jid:make(<<"bob">>, ?REMOTE, <<"r">>),
    To = jid:make(<<"ann">>, ?HOST),
    Pres = #presence{type = available, from = From, to = To, sub_els = [caps(<<"remote">>)]},
    See = fun() -> mod_caps:user_receive_packet({Pres, #{lserver => ?HOST, jid => To}}) end,
    try
	See(),
	Q = question(),
	See(),
	?assertEqual(none, question()),
	refuse(Q),
	See(),
	?assertMatch(#iq{}, question())
    after
	ejabberd_router:unregister_route(?REMOTE)
    end.

known() ->
    Caps = caps(<<"known">>),
    session(<<"known">>,
	    fun(S) ->
		    presence(S, Caps),
		    answer(question(), <<"known">>)
	    end),
    ?assertEqual(features(<<"known">>), mod_caps:get_features(?HOST, Caps)),
    session(<<"known2">>, fun(S) -> presence(S, Caps), ?assertEqual(none, question()) end).

last_items() ->
    publish(<<"kept">>),
    session(<<"items">>,
	    fun(S) ->
		    presence(S, caps(<<"items">>)),
		    ?assertEqual([], items()),
		    answer(question(), <<"items">>),
		    ?assertEqual([<<"kept">>], items())
	    end).

%% whether it may have them is for the session that has its presence to say
last_items_remote() ->
    publish(<<"kept">>),
    ok = ejabberd_router:register_route(?REMOTE, ?HOST),
    To = jid:make(<<"ann">>, ?HOST),
    Pres = #presence{type = available, from = jid:make(<<"bob">>, ?REMOTE, <<"r">>), to = To, sub_els = [caps(<<"far">>)]},
    try
	session(<<"far">>,
		fun(_) ->
			mod_caps:user_receive_packet({Pres, #{lserver => ?HOST, jid => To}}),
			answer(question(), <<"far">>),
			?assertEqual([], items())
		end),
	?assertEqual(features(<<"far">>), mod_caps:get_features(?HOST, caps(<<"far">>)))
    after
	ejabberd_router:unregister_route(?REMOTE)
    end.

publish(Id) ->
    Owner = jid:make(<<"ann">>, ?HOST),
    Item = [#xmlel{name = <<"x">>, attrs = [{<<"xmlns">>, <<"urn:test">>}]}],
    {result, _} = mod_pubsub:publish_item({<<"ann">>, ?HOST, <<>>}, ?HOST, ?NODE, Owner, Id, Item).

%% The items of ?NODE that ann's session is told to send its client
items() ->
    Feature = <<?NODE/binary, "+notify">>,
    receive
	{pep_message, Feature, #message{sub_els = Els}, {<<"ann">>, ?HOST, _}} ->
	    [Id || #ps_event{items = #ps_items{items = Items}} <- Els, #ps_item{id = Id} <- Items] ++ items()
    after 300 -> []
    end.

%% ann's session on RESOURCE, of this process, while FUN runs
session(Resource, Fun) ->
    JID = jid:make(<<"ann">>, ?HOST, Resource),
    SID = ejabberd_sm:make_sid(),
    ok = ejabberd_sm:open_session(SID, <<"ann">>, ?HOST, Resource, 0, [{conn, c2s_tls}]),
    try Fun(#{jid => JID, sid => SID})
    after ejabberd_sm:close_session(SID, <<"ann">>, ?HOST, Resource)
    end.

presence(#{jid := JID} = State, Caps) ->
    Pres = #presence{type = available, from = JID, to = jid:remove_resource(JID), sub_els = [Caps]},
    ?assertMatch({_, State}, mod_caps:user_send_packet({Pres, State})).

%% The question the client gets, or none
question() ->
    receive {route, #iq{type = get, sub_els = [#disco_info{}]} = IQ} -> IQ
    after 300 -> none
    end.

answer(IQ, Name) ->
    ejabberd_router:route(xmpp:make_iq_result(IQ, info(Name))),
    settled().

refuse(IQ) ->
    ejabberd_router:route(xmpp:make_error(IQ, xmpp:err_service_unavailable())),
    settled().

%% until the answer went through ejabberd_iq and mod_caps
settled() ->
    _ = sys:get_state(ejabberd_iq),
    _ = sys:get_state(gen_mod:get_module_proc(?HOST, mod_caps)),
    ok.

caps(Name) ->
    #caps{node = <<"urn:test:client">>, hash = <<"sha-1">>, version = mod_caps:compute_disco_hash(info(Name), sha)}.

info(Name) ->
    #disco_info{identities = [#identity{category = <<"client">>, type = <<"pc">>}], features = features(Name)}.

features(Name) ->
    [<<?NODE/binary, "+notify">>, <<"urn:test:", Name/binary>>].
