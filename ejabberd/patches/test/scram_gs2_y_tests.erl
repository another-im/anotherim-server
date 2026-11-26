%%% ../xmpp-scram-gs2-y.patch, the xmpp library's xmpp_sasl_scram alone:
%%% the client-first message of a mechanism without -PLUS with the gs2 flag
%%% 'y' (the client binds, it thinks the server cannot) is taken where the
%%% server has no channel binding to offer (the callers' `none', as over a
%%% WebSocket, an empty map, `not_available') and refused as a downgrade
%%% where it has one; 'n' is taken everywhere, and a -PLUS mechanism still
%%% needs 'p'.
-module(scram_gs2_y_tests).

-include_lib("eunit/include/eunit.hrl").

-define(FIRST(Flag), <<Flag/binary, ",,n=ann,r=clientnonce">>).

state(Mech, CB) ->
    GetPassword = fun(<<"ann">>) -> {<<"secret">>, internal} end,
    xmpp_sasl_scram:mech_new(Mech, CB, false, undefined, undefined, <<"example.com">>,
			     #{get_password => GetPassword}).

first(Mech, CB, Flag) ->
    case xmpp_sasl_scram:mech_step(state(Mech, CB), ?FIRST(Flag)) of
	{continue, _, _} -> taken;
	{error, Reason} -> Reason;
	{error, Reason, _} -> Reason
    end.

-define(BINDINGS, #{<<"tls-exporter">> => <<1,2,3>>, <<"tls-server-end-point">> => <<4,5,6>>}).

y_without_bindings_test_() ->
    [?_assertEqual(taken, first(<<"SCRAM-SHA-256">>, CB, <<"y">>))
     || CB <- [none, #{}, not_available]].

y_with_bindings_test() ->
    ?assertEqual(bad_channel_binding, first(<<"SCRAM-SHA-256">>, ?BINDINGS, <<"y">>)).

n_test_() ->
    [?_assertEqual(taken, first(<<"SCRAM-SHA-256">>, CB, <<"n">>))
     || CB <- [none, #{}, not_available, ?BINDINGS]].

plus_test_() ->
    [?_assertEqual(taken, first(<<"SCRAM-SHA-256-PLUS">>, ?BINDINGS, <<"p=tls-exporter">>)),
     ?_assertEqual(bad_channel_binding, first(<<"SCRAM-SHA-256-PLUS">>, ?BINDINGS, <<"y">>)),
     ?_assertEqual(bad_channel_binding, first(<<"SCRAM-SHA-256-PLUS">>, ?BINDINGS, <<"n">>))].
