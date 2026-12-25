%%% ../ejabberd-push-final-errors.patch in an ejabberd started in this node:
%%% which answers of a push service to a publish delete the registration.
%%% The service is a route to the test's own process.
-module(push_final_errors_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(HOST, <<"example.com">>).
-define(SERVICE, <<"push.example.net">>).
%% (a user of its own: other suites leave registrations of theirs in the node)
-define(USER, <<"finalerrors">>).

push_final_errors_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{"a final error deletes the registration", fun final/0},
	      {"any other error keeps it, and the next message is pushed", fun transient/0},
	      {"a result keeps it", fun taken/0}]
     end}.

final() ->
    [?assertEqual({Error, []}, {Error, left_after(Error)})
     || Error <- [xmpp:err_item_not_found(), xmpp:err_policy_violation(), xmpp:err_forbidden(), xmpp:err_not_acceptable()]].

transient() ->
    [?assertMatch({_, [_]}, {Error, left_after(Error)})
     || Error <- [(xmpp:err_internal_server_error())#stanza_error{type = cancel}, xmpp:err_service_unavailable(), xmpp:err_bad_request(),
		  xmpp:err_recipient_unavailable(), xmpp:err_remote_server_not_found(), xmpp:err_remote_server_timeout(),
		  xmpp:err_resource_constraint(), none,
		  (xmpp:err_policy_violation())#stanza_error{type = wait},
		  (xmpp:err_item_not_found())#stanza_error{type = wait}]].

taken() ->
    ?assertMatch([_], left_after(taken)).

%% The registrations left after the service answered a publish so. When one
%% is, the next message is published for it.
left_after(Answer) ->
    ok = ejabberd_router:register_route(?SERVICE, ?HOST),
    try
	{ok, _} = mod_push_mnesia:store_session(?USER, ?HOST, erlang:timestamp(), jid:make(?SERVICE), <<"node">>, #xdata{type = submit}),
	IQ = publish(),
	ejabberd_router:route(case Answer of
				  taken -> xmpp:make_iq_result(IQ);
				  none -> (xmpp:make_iq_result(IQ))#iq{type = error};
				  _ -> xmpp:make_error(IQ, Answer)
			      end),
	timer:sleep(200),
	Left = sessions(),
	Left == [] orelse publish(),
	Left
    after
	ejabberd_router:unregister_route(?SERVICE),
	[mod_push_mnesia:delete_session(?USER, ?HOST, ID) || {ID, _, _, _} <- sessions()]
    end.

publish() ->
    Msg = #message{type = chat, from = jid:make(<<"bob">>, ?HOST), to = jid:make(?USER, ?HOST), body = [#text{data = <<"hi">>}]},
    mod_push:notify(?USER, ?HOST, sessions(), Msg, recv),
    receive {route, #iq{type = set} = IQ} -> IQ after 2000 -> error(not_pushed) end.

sessions() ->
    {ok, Sessions} = mod_push_mnesia:lookup_sessions(?USER, ?HOST),
    Sessions.
