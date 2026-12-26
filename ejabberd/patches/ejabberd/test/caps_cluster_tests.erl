%%% ../25-caps-cache-cluster.patch in an ejabberd started in this node: the
%%% features of a version, once learnt, are cleared from the cache of every
%%% node, where they may stand as not known. There is this node alone here:
%%% which nodes are told is seen by tracing.
-module(caps_cluster_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(HOST, <<"example.com">>).

caps_cluster_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) -> [{"a version learnt here is no longer unknown there", fun learnt/0}] end}.

learnt() ->
    Info = #disco_info{identities = [#identity{category = <<"client">>, type = <<"pc">>}], features = [<<"urn:test">>]},
    Caps = #caps{node = <<"urn:test:client">>, hash = <<"sha-1">>, version = mod_caps:compute_disco_hash(Info, sha)},
    %% nobody knows it, and the cache keeps that
    ?assertEqual([], mod_caps:get_features(?HOST, Caps)),
    JID = jid:make(<<"ann">>, ?HOST, <<"r">>),
    SID = ejabberd_sm:make_sid(),
    ok = ejabberd_sm:open_session(SID, <<"ann">>, ?HOST, <<"r">>, 0, [{conn, c2s_tls}]),
    Pres = #presence{type = available, from = JID, to = jid:remove_resource(JID), sub_els = [Caps]},
    mod_caps:user_send_packet({Pres, #{jid => JID, sid => SID}}),
    IQ = receive {route, #iq{type = get} = Q} -> Q after 1000 -> none end,
    Proc = whereis(gen_mod:get_module_proc(?HOST, mod_caps)),
    erlang:trace_pattern({ets_cache, delete, 3}, true, []),
    erlang:trace(Proc, true, [call]),
    ejabberd_router:route(xmpp:make_iq_result(IQ, Info)),
    Nodes = receive {trace, Proc, call, {ets_cache, delete, [caps_features_cache, _, Ns]}} -> Ns after 1000 -> none end,
    erlang:trace(Proc, false, [call]),
    erlang:trace_pattern({ets_cache, delete, 3}, false, []),
    _ = sys:get_state(Proc),
    ejabberd_sm:close_session(SID, <<"ann">>, ?HOST, <<"r">>),
    ?assertEqual(ejabberd_cluster:get_nodes(), Nodes),
    ?assertEqual([<<"urn:test">>], mod_caps:get_features(?HOST, Caps)).
