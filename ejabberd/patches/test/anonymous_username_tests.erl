%%% ../ejabberd-anonymous-username.patch and ../xmpp-anonymous-username.patch
%%% in an ejabberd started in this node with anonymous_username set
%%% (anonymous_username_tests.yml):
%%%  - a SASL ANONYMOUS login (xmpp_sasl_anonymous, as ejabberd_c2s runs it)
%%%    gets the prefix and exactly `hex' random lower-case hex characters,
%%%    a new name each time;
%%%  - the option is validated: hex at least 8 (and at most 64), 16 when
%%%    only the prefix is given, the prefix a username's (nodeprep, may be
%%%    empty); a configuration with hex below 8 is refused at load and the
%%%    running one stays;
%%%  - a reload changes the names; unset, the name is the release's, digits
%%%    alone (sasl_anonymous_tests runs an ejabberd without the option).
-module(anonymous_username_tests).

-include_lib("eunit/include/eunit.hrl").

-define(HOST, <<"example.com">>).

anonymous_username_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(Dir) ->
	     [{"the option as configured, handed to the xmpp library", fun configured/0},
	      {"a SASL ANONYMOUS login gets the prefix and 16 hex characters", fun named/0},
	      {"the option's validation", fun validation/0},
	      {"hex below 8 is refused at load, the running configuration stays",
	       fun() -> refused_at_load(Dir) end},
	      {"a reload renames, and unset is the release's digits", fun() -> reloaded(Dir) end}]
     end}.

configured() ->
    ?assertEqual(#{prefix => <<"guest-">>, hex => 16}, ejabberd_option:anonymous_username()),
    ?assertEqual({ok, {<<"guest-">>, 16}}, xmpp_config:anonymous_username(global)),
    ?assertMatch({anonymous_username, {<<"guest-">>, 16}},
		 lists:keyfind(anonymous_username, 1, xmpp:get_config())).

%% The mechanism as ejabberd_c2s (xmpp_stream_in) runs it.
login() ->
    F = fun(_) -> {false, undefined} end,
    State = xmpp_sasl:server_new(?HOST, F, fun(_, _, _) -> false end,
				 fun(_, _, _, _, _) -> false end, undefined),
    {ok, Props} = xmpp_sasl:server_start(State, <<"ANONYMOUS">>, <<>>, none, true, [], undefined),
    ?assertEqual(anonymous, proplists:get_value(auth_module, Props)),
    User = proplists:get_value(username, Props),
    ?assertEqual(User, proplists:get_value(authzid, Props)),
    User.

matches(User, Re) ->
    re:run(User, Re, [{capture, none}]) == match.

named() ->
    Users = [login() || _ <- lists:seq(1, 50)],
    [?assert(matches(U, "^guest-[0-9a-f]{16}$")) || U <- Users],
    ?assertEqual(50, length(lists:usort(Users))),
    %% a username as it is (no nodeprep change), so the ACL's regexp sees it
    [?assertEqual(U, jid:nodeprep(U)) || U <- Users].

validate(Opts) ->
    case econf:validate(ejabberd_options:opt_type(anonymous_username), Opts) of
	{ok, Val} -> Val;
	Err -> Err
    end.

validation() ->
    ?assertEqual(#{prefix => <<"guest-">>, hex => 16},
		 validate([{<<"prefix">>, <<"guest-">>}, {<<"hex">>, 16}])),
    ?assertEqual(#{prefix => <<"guest-">>, hex => 16}, validate([{<<"prefix">>, <<"guest-">>}])),
    ?assertEqual(#{prefix => <<"">>, hex => 8}, validate([{<<"prefix">>, <<"">>}, {<<"hex">>, 8}])),
    ?assertEqual(#{prefix => <<"">>, hex => 16}, validate([])),
    ?assertEqual(#{prefix => <<"visitor-">>, hex => 64},
		 validate([{<<"prefix">>, <<"Visitor-">>}, {<<"hex">>, 64}])),
    ?assertMatch({error, _, _}, validate([{<<"prefix">>, <<"guest-">>}, {<<"hex">>, 7}])),
    ?assertMatch({error, _, _}, validate([{<<"hex">>, 0}])),
    ?assertMatch({error, _, _}, validate([{<<"hex">>, 65}])),
    ?assertMatch({error, _, _}, validate([{<<"prefix">>, <<"a@b">>}])),
    ?assertMatch({error, _, _}, validate([{<<"suffix">>, <<"x">>}])).

%% The suite's configuration with its anonymous_username lines replaced.
write_config(Dir, Name, Lines) ->
    {ok, Yml} = file:read_file(os:getenv("EJABBERD_CONFIG_PATH")),
    [Before, After] = binary:split(Yml, <<"anonymous_username:\n  prefix: guest-\n  hex: 16\n">>),
    Path = filename:join(Dir, Name),
    ok = file:write_file(Path, [Before, Lines, After]),
    Path.

reload_with(Path) ->
    Old = os:getenv("EJABBERD_CONFIG_PATH"),
    os:putenv("EJABBERD_CONFIG_PATH", Path),
    try ejabberd_config:reload()
    after os:putenv("EJABBERD_CONFIG_PATH", Old)
    end.

refused_at_load(Dir) ->
    Bad = write_config(Dir, "hex7.yml", <<"anonymous_username:\n  prefix: guest-\n  hex: 7\n">>),
    ?assertMatch({error, _, _}, reload_with(Bad)),
    ?assertEqual(#{prefix => <<"guest-">>, hex => 16}, ejabberd_option:anonymous_username()),
    ?assert(matches(login(), "^guest-[0-9a-f]{16}$")).

reloaded(Dir) ->
    Other = write_config(Dir, "visitor.yml", <<"anonymous_username:\n  prefix: visitor-\n  hex: 8\n">>),
    ?assertEqual(ok, reload_with(Other)),
    ?assertEqual({ok, {<<"visitor-">>, 8}}, xmpp_config:anonymous_username(global)),
    ?assert(matches(login(), "^visitor-[0-9a-f]{8}$")),
    Unset = write_config(Dir, "unset.yml", <<"">>),
    ?assertEqual(ok, reload_with(Unset)),
    ?assertEqual(undefined, ejabberd_option:anonymous_username()),
    ?assertEqual({ok, undefined}, xmpp_config:anonymous_username(global)),
    ?assert(matches(login(), "^[0-9]{16,}$")),
    ?assertEqual(ok, reload_with(os:getenv("EJABBERD_CONFIG_PATH"))),
    ?assert(matches(login(), "^guest-[0-9a-f]{16}$")).
