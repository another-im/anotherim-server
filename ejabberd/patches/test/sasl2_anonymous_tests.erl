%%% ../ejabberd-sasl2-anonymous.patch, the hooks alone (no ejabberd
%%% started): with xmpp-sasl2-anonymous.patch a stream that names no user
%%% is offered SASL2 with the mechanisms of SASL, ANONYMOUS among them
%%% (its state's sasl2_stream_from is undefined), and an anonymous session (auth_module anonymous, SASL
%%% ANONYMOUS, or ejabberd_auth_anonymous, login_anon) may ask inline for
%%% a FAST token or a SCRAM upgrade:
%%%  - mod_auth_fast offers no FAST to such a stream and gives no token to
%%%    an anonymous session;
%%%  - mod_scram_upgrade offers no upgrade where there is no stored
%%%    password (the release crashed in lists:filtermap/2 on false and on
%%%    {false, Reason, Text}) and does none for an anonymous session, nor
%%%    anything for a session that asks none.
-module(sasl2_anonymous_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(ACC, {[sasl], [bind], [extra]}).

fast_features_test() ->
    ?assertEqual(?ACC, mod_auth_fast:c2s_inline_features(?ACC, <<"example.com">>,
							  #{sasl2_stream_from => undefined})).

fast_token_test_() ->
    Els = [#fast_request_token{mech = <<"HT-SHA-256-NONE">>}],
    [?_assertEqual({St, Els, []}, mod_auth_fast:c2s_handle_sasl2_inline({St, Els, []}))
     || AuthModule <- [anonymous, ejabberd_auth_anonymous],
	St <- [#{auth_module => AuthModule, server => <<"example.com">>, user => <<"guest-0123456789abcdef">>,
		 sasl2_ua_id => <<"ua">>, sasl_mech => <<"ANONYMOUS">>, sasl2_axtra_auth_info => undefined}]].

scram_features_no_password_test_() ->
    [?_assertEqual(?ACC, mod_scram_upgrade:c2s_inline_features(
			   ?ACC, <<"example.com">>, #{sasl2_password_fun => fun(_) -> Res end}))
     || Res <- [{false, undefined}, {{false, disabled, <<"Disabled">>}, undefined}, {false, ejabberd_auth_mnesia}]].

scram_upgrade_anonymous_test_() ->
    Els = [#sasl_upgrade{cdata = <<"UPGR-SCRAM-SHA-256">>}],
    [?_assertEqual({St, Els, []}, mod_scram_upgrade:c2s_handle_sasl2_inline({St, Els, []}))
     || AuthModule <- [anonymous, ejabberd_auth_anonymous],
	St <- [#{auth_module => AuthModule, server => <<"example.com">>, user => <<"guest-0123456789abcdef">>}]].

scram_upgrade_nothing_asked_test() ->
    St = #{auth_module => ejabberd_auth_mnesia},
    ?assertEqual({St, [], []}, mod_scram_upgrade:c2s_handle_sasl2_inline({St, [], []})).
