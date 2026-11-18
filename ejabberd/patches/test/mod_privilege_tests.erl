%%% The patched mod_privilege (../ejabberd-mod-privilege.patch,
%%% processone/ejabberd#4651) in component_send_packet/1, the hook a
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
%%%    namespace or from a component granted nothing is still dropped.
-module(mod_privilege_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(HOST, <<"example.com">>).
-define(COMP, <<"gateway.example.com">>).
-define(BARE, <<"stranger.example.com">>).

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
	      {"an IQ to a full JID is not looked at", fun full_jid/0}]
     end}.

%% The table mod_privilege keeps ({ServerHost, #{Component => Access}});
%% ours when no ejabberd of an earlier suite left the module's.
setup() ->
    Own = ets:info(mod_privilege) == undefined,
    Own andalso ets:new(mod_privilege, [named_table, public]),
    true = ets:insert(mod_privilege,
		      {?HOST, #{?COMP => [{iq, [#privilege_namespace{ns = ?NS_ROSTER, type = both}]}]}}),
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
