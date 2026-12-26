%%% ../23-auth-db-failure.patch and 24-fast-db-failure.patch in an ejabberd
%%% started in this node: what a client is told when the database cannot say
%%% whether its password is right. A table renamed away is the database that
%%% does not answer.
-module(auth_db_failure_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/scram.hrl").

-define(HOST, <<"example.com">>).
-define(TWO, <<"two.example">>).
-define(LATER, 'temporary-auth-failure').

auth_db_failure_test_() ->
    {setup, fun start/0, fun test_runner:stop_ejabberd/1,
     [{"SCRAM: a client is told to come later, and signs in when the database is back", fun scram/0},
      {"PLAIN too", fun plain/0},
      {"FAST tokens too", fun fast/0},
      {"MQTT clients: the server is unavailable", fun mqtt/0},
      {"when it cannot say whether the account is banned too", fun ban/0},
      {"no user and a wrong password are refused as ever", fun refused/0},
      {"with a second method its users sign in, and the others are told to come later", fun two/0},
      {"it is no failed login of the address", fun not_counted/0},
      {"the functions that give a password or say whether a user exists do not fail", fun others/0}]}.

start() ->
    Dir = test_runner:start_ejabberd(?MODULE),
    ok = ejabberd_auth:try_register(<<"ann">>, ?HOST, <<"right">>),
    ok = ejabberd_auth:try_register(<<"ann">>, ?TWO, <<"right">>),
    %% bea is in the second alone
    without(?TWO, "users", fun() -> _ = ejabberd_auth:try_register(<<"bea">>, ?TWO, <<"right">>) end),
    Dir.

scram() ->
    ?assertEqual(ok, scram(<<"ann">>, ?HOST)),
    ?assertEqual(?LATER, without("users", fun() -> scram(<<"ann">>, ?HOST) end)),
    ?assertEqual(ok, scram(<<"ann">>, ?HOST)).

plain() ->
    ?assertEqual(ok, plain(<<"ann">>, <<"right">>, ?HOST)),
    ?assertEqual(?LATER, without("users", fun() -> plain(<<"ann">>, <<"right">>, ?HOST) end)),
    ?assertEqual(?LATER, without("users", fun() -> plain(<<"ann">>, <<"wrong">>, ?HOST) end)).

fast() ->
    Expires = erlang:system_time(second) + 1000,
    UA = <<"N", (crypto:hash(sha256, <<"phone">>))/binary>>,
    ok = mod_auth_fast_sql:set_token(?HOST, <<"ann">>, UA, current, <<"token">>, Expires),
    ?assertEqual(ok, token(<<"token">>)),
    ?assertEqual('not-authorized', token(<<"another">>)),
    ?assertEqual(?LATER, without("auth_fast_tokens", fun() -> token(<<"token">>) end)),
    ?assertEqual(ok, token(<<"token">>)).

%% The codes of a CONNACK: 0 accepted, 3 server unavailable, 5 not authorized
mqtt() ->
    ?assertEqual(0, connack(<<"right">>)),
    ?assertEqual(5, connack(<<"wrong">>)),
    ?assertEqual(3, without("users", fun() -> connack(<<"right">>) end)),
    ok = mod_admin_extra:ban_account_v2(<<"ann">>, ?HOST, <<"spam">>),
    ?assertEqual(5, connack(<<"right">>)),
    ok = mod_admin_extra:unban_account(<<"ann">>, ?HOST),
    ?assertEqual(0, connack(<<"right">>)).

connack(Password) ->
    {ok, Socket} = gen_tcp:connect({127, 0, 0, 1}, 18830, [binary, {active, false}]),
    Str = fun(B) -> [<<(byte_size(B)):16>>, B] end,
    Body = iolist_to_binary([Str(<<"MQTT">>), 4, 16#C2, <<60:16>>, Str(<<"client">>), Str(<<"ann@example.com">>), Str(Password)]),
    ok = gen_tcp:send(Socket, [16#10, byte_size(Body), Body]),
    Answer = gen_tcp:recv(Socket, 4, 5000),
    gen_tcp:close(Socket),
    {ok, <<16#20, 2, _, Code>>} = Answer,
    Code.

ban() ->
    without("private_storage",
	    fun() ->
		    ?assertEqual(?LATER, scram(<<"ann">>, ?HOST)),
		    ?assertEqual(?LATER, plain(<<"ann">>, <<"right">>, ?HOST))
	    end).

refused() ->
    ?assertEqual('not-authorized', scram(<<"nobody">>, ?HOST)),
    ?assertEqual('not-authorized', plain(<<"nobody">>, <<"right">>, ?HOST)),
    ?assertEqual('not-authorized', plain(<<"ann">>, <<"wrong">>, ?HOST)).

two() ->
    ?assertEqual(ok, scram(<<"bea">>, ?TWO)),
    without(?TWO, "users",
	    fun() ->
		    ?assertEqual(ok, scram(<<"bea">>, ?TWO)),
		    ?assertEqual(ok, plain(<<"bea">>, <<"right">>, ?TWO)),
		    ?assertEqual(?LATER, scram(<<"ann">>, ?TWO)),
		    ?assertEqual(?LATER, plain(<<"ann">>, <<"right">>, ?TWO))
	    end),
    ?assertEqual('not-authorized', scram(<<"nobody">>, ?TWO)).

not_counted() ->
    Addr = {10, 0, 0, 1},
    State = #{lserver => ?HOST, ip => {Addr, 1}, sasl_mech => <<"PLAIN">>,
	      socket => xmpp_socket:new(ejabberd_http_ws, {http_ws, self(), {Addr, 1}}, [])},
    {_, Text} = without("users", fun() -> condition(<<"PLAIN">>, try_plain(<<"ann">>, <<"right">>, ?HOST)) end),
    ?assertEqual(State, ejabberd_c2s:handle_auth_failure(<<"ann">>, <<"PLAIN">>, Text, State)),
    ?assertEqual([], ets:lookup(failed_auth, Addr)),
    {_, Wrong} = condition(<<"PLAIN">>, try_plain(<<"ann">>, <<"wrong">>, ?HOST)),
    ejabberd_c2s:handle_auth_failure(<<"ann">>, <<"PLAIN">>, Wrong, State),
    ?assertMatch([{Addr, 1, _, _}], ets:lookup(failed_auth, Addr)).

others() ->
    ?assertMatch([#scram{}], ejabberd_auth:get_password(<<"ann">>, ?HOST)),
    without("users",
	    fun() ->
		    ?assertEqual(false, ejabberd_auth:get_password(<<"ann">>, ?HOST)),
		    ?assertEqual(<<"">>, ejabberd_auth:get_password_s(<<"ann">>, ?HOST)),
		    ?assertEqual(false, ejabberd_auth:check_password(<<"ann">>, <<"">>, ?HOST, <<"right">>)),
		    ?assertEqual(false, ejabberd_auth:user_exists(<<"ann">>, ?HOST))
	    end).

%% ok, or the condition the client is told
scram(User, Host) -> told(<<"SCRAM-SHA-256">>, start(<<"SCRAM-SHA-256">>, <<"n,,n=", User/binary, ",r=abc">>, Host)).
plain(User, Password, Host) -> told(<<"PLAIN">>, try_plain(User, Password, Host)).
try_plain(User, Password, Host) -> start(<<"PLAIN">>, <<0, User/binary, 0, Password/binary>>, Host).
token(Token) ->
    Mech = <<"HT-SHA-256-NONE">>,
    told(Mech, start(Mech, <<"ann", 0, (crypto:mac(hmac, sha256, Token, <<"Initiator">>))/binary>>, ?HOST)).

told(Mech, Result) ->
    case condition(Mech, Result) of
	{Condition, _} -> Condition;
	ok -> ok
    end.

condition(Mech, {error, Reason, _User}) -> xmpp_sasl:format_error(Mech, Reason);
condition(_, _) -> ok.

%% as xmpp_stream_in does it, with ejabberd_c2s's functions
start(Mech, ClientIn, Host) ->
    State = #{lserver => Host},
    SASL = xmpp_sasl:server_new(Host, ejabberd_c2s:get_password_fun(Mech, State), ejabberd_c2s:check_password_fun(Mech, State),
				ejabberd_c2s:check_password_digest_fun(Mech, State), ejabberd_c2s:get_fast_tokens_fun(Mech, State)),
    xmpp_sasl:server_start(SASL, Mech, ClientIn, not_available, false, undefined, <<"phone">>).

without(Table, Fun) -> without(?HOST, Table, Fun).
without(Host, Table, Fun) ->
    rename(Host, Table, Table ++ "_away"),
    try Fun() after rename(Host, Table ++ "_away", Table) end.
rename(Host, From, To) ->
    {updated, _} = ejabberd_sql:sql_query(Host, [iolist_to_binary(["alter table ", From, " rename to ", To])]).
