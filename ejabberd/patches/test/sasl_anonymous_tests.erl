%%% ../ejabberd-sasl-anonymous.patch in an ejabberd started in this node
%%% with the accounts' mnesia and SASL ANONYMOUS on one host. A session
%%% logged in by SASL ANONYMOUS is recorded by ejabberd_c2s with
%%% auth_module `anonymous' (xmpp_sasl_anonymous's own name), which the
%%% release's ejabberd_auth_anonymous did not take for an anonymous one:
%%%  - such a session's user exists while it is connected, and its data
%%%    (here a roster item and private storage) is removed when its last
%%%    session ends; no last-activity row is left after that (mod_last);
%%%  - a registered user's session (auth_module ejabberd_auth_mnesia) keeps
%%%    its data at logout and its last activity is stored;
%%%  - a password change is refused from an anonymous session (mod_register,
%%%    as from a FAST token's), allowed from a password session;
%%%  - with anonymous_username unset (../ejabberd-anonymous-username.patch),
%%%    a SASL ANONYMOUS login gets the release's name, digits alone.
-module(sasl_anonymous_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(HOST, <<"example.com">>).

anonymous_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{"what an anonymous session is", fun sessions/0},
	      {"an anonymous user exists while connected, its data goes with its last session",
	       fun anonymous_purged/0},
	      {"a registered user keeps its data and its last activity", fun registered_kept/0},
	      {"no password change from an anonymous session", fun password_change/0},
	      {"without anonymous_username, the release's name: digits alone", fun digits/0}]
     end}.

%% is_anonymous_session/1 is the 26.09 patch's export; upstream's master
%% (processone/ejabberd#4667) keeps its own internal, which
%% anonymous_purged/0 checks by what it does.
sessions() ->
    {module, _} = code:ensure_loaded(ejabberd_auth_anonymous),
    case erlang:function_exported(ejabberd_auth_anonymous, is_anonymous_session, 1) of
	true ->
	    ?assert(ejabberd_auth_anonymous:is_anonymous_session([{auth_module, anonymous}])),
	    ?assert(ejabberd_auth_anonymous:is_anonymous_session([{auth_module, ejabberd_auth_anonymous}])),
	    ?assertNot(ejabberd_auth_anonymous:is_anonymous_session([{auth_module, ejabberd_auth_mnesia}])),
	    ?assertNot(ejabberd_auth_anonymous:is_anonymous_session([{auth_module, mod_auth_fast}])),
	    ?assertNot(ejabberd_auth_anonymous:is_anonymous_session([]));
	false ->
	    ok
    end,
    ?assert(ejabberd_auth_anonymous:is_anonymous_auth_module(anonymous)),
    ?assertNot(ejabberd_auth_anonymous:is_anonymous_auth_module(unknown)).

open(User, Res, AuthModule) ->
    SID = {erlang:timestamp(), self()},
    ejabberd_sm:open_session(SID, User, ?HOST, Res, 0, [{auth_module, AuthModule}]),
    SID.

close(SID, User, Res) ->
    ejabberd_sm:close_session_unset_presence(SID, User, ?HOST, Res, <<"bye">>).

leave_data(User) ->
    mod_roster:set_item_and_notify_clients(
      jid:make(User, ?HOST), #roster_item{jid = jid:make(<<"ann">>, ?HOST), name = <<"Ann">>}, false),
    ok = mod_private:set_data(jid:make(User, ?HOST),
			      [{<<"guest:note">>, #xmlel{name = <<"note">>, attrs = [{<<"xmlns">>, <<"guest:note">>}]}}]).

roster(User) ->
    mod_roster:get_roster(User, ?HOST).

private(User) ->
    mod_private:get_data(User, ?HOST).

anonymous_purged() ->
    User = <<"8212741926571043721334">>,
    ?assertNot(ejabberd_auth:user_exists(User, ?HOST)),
    S1 = open(User, <<"a">>, anonymous),
    S2 = open(User, <<"b">>, anonymous),
    ?assert(ejabberd_auth:user_exists(User, ?HOST)),
    leave_data(User),
    ?assertMatch([_], roster(User)),
    ?assertMatch([_], private(User)),
    close(S1, User, <<"a">>),
    %% another session is still there: nothing removed yet
    ?assertMatch([_], roster(User)),
    close(S2, User, <<"b">>),
    ?assertNot(ejabberd_auth:user_exists(User, ?HOST)),
    ?assertEqual([], roster(User)),
    ?assertEqual([], private(User)),
    ?assertEqual(not_found, mod_last:get_last_info(User, ?HOST)).

registered_kept() ->
    %% a name of its own: mnesia stays from an earlier suite's ejabberd
    User = <<"anonymous-tests-bob">>,
    ok = ejabberd_auth:try_register(User, ?HOST, <<"secret-bob">>),
    S = open(User, <<"r">>, ejabberd_auth_mnesia),
    leave_data(User),
    close(S, User, <<"r">>),
    ?assert(ejabberd_auth:user_exists(User, ?HOST)),
    ?assertMatch([_], roster(User)),
    ?assertMatch([_], private(User)),
    ?assertMatch({ok, _, <<"bye">>}, mod_last:get_last_info(User, ?HOST)).

password_change() ->
    Change = fun(AuthModule) ->
		     IQ = #iq{type = set, id = <<"pw">>, from = jid:make(<<"u">>, ?HOST, <<"r">>),
			      to = jid:make(?HOST), sub_els = [#register{username = <<"u">>, password = <<"x">>}]},
		     {IQ1, _} = mod_register:user_send_packet({IQ, #{auth_module => AuthModule}}),
		     xmpp:get_meta(IQ1, disable_password_change, false)
	     end,
    ?assert(Change(anonymous)),
    ?assert(Change(mod_auth_fast)),
    ?assertNot(Change(ejabberd_auth_mnesia)).

%% (anonymous_username is the 26.09 patch's option; upstream's master has
%% none, its names are always digits)
digits() ->
    {module, _} = code:ensure_loaded(ejabberd_option),
    erlang:function_exported(ejabberd_option, anonymous_username, 0) andalso
	?assertEqual(undefined, ejabberd_option:anonymous_username()),
    F = fun(_) -> {false, undefined} end,
    State = xmpp_sasl:server_new(?HOST, F, fun(_, _, _) -> false end,
				 fun(_, _, _, _, _) -> false end, undefined),
    {ok, Props} = xmpp_sasl:server_start(State, <<"ANONYMOUS">>, <<>>, none, true, [], undefined),
    ?assertMatch(match, re:run(proplists:get_value(username, Props), "^[0-9]+$", [{capture, none}])).
