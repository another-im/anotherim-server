%%% ../26-roster-name.patch in an ejabberd started in this node: subscription
%%% stanzas with a nick (XEP-0172) to a user who has the contact in the
%%% roster, and what the user's devices are sent. Each test with the roster
%%% in Mnesia (example.com) and in SQL (sql.example, SQLite).
-module(roster_name_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("mod_roster.hrl").

-define(CONTACT, {<<"bob">>, <<"example.net">>, <<>>}).

roster_name_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 30, {binary_to_list(Host) ++ ": " ++ Title, fun() -> on(Host, Test) end}}
	      || Host <- [<<"example.com">>, <<"sql.example">>],
		 {Title, Test} <- [{"a request from somebody the user is subscribed to", fun request/1},
				   {"a mutual contact unsubscribes", fun unsubscribe/1},
				   {"an item without a name takes the nick, once", fun unnamed/1},
				   {"a stranger's request, accepted", fun stranger/1}]]
     end}.

on(Host, Test) ->
    ok = ejabberd_auth:try_register(<<"ann">>, Host, <<"secret">>),
    try Test(Host)
    after ejabberd_auth:remove_user(<<"ann">>, Host)
    end.

request(Host) ->
    item(Host, <<"Bob">>, to),
    ?assertEqual([<<"Bob">>], comes(Host, subscribe)),
    ?assertMatch(#roster{name = <<"Bob">>, subscription = to, ask = in}, item(Host)).

unsubscribe(Host) ->
    item(Host, <<"Bob">>, both),
    ?assertEqual([<<"Bob">>], comes(Host, unsubscribe)),
    ?assertMatch(#roster{name = <<"Bob">>, subscription = to}, item(Host)).

unnamed(Host) ->
    item(Host, <<>>, both),
    ?assertEqual([<<"Mom">>], comes(Host, unsubscribe)),
    ?assertEqual([<<"Mom">>], comes(Host, subscribe, <<"Dad">>)),
    ?assertMatch(#roster{name = <<"Mom">>}, item(Host)).

%% the request alone is not shown to the user
stranger(Host) ->
    ?assertEqual([], comes(Host, subscribe, <<"Mom">>, 500)),
    ?assertMatch(#roster{name = <<"Mom">>, subscription = none, ask = in}, item(Host)),
    mod_roster:out_subscription(#presence{type = subscribed, from = jid:make(<<"ann">>, Host), to = jid:make(?CONTACT)}),
    ?assertMatch(#roster{name = <<"Mom">>, subscription = from}, item(Host)).

item(Host, Name, Subscription) ->
    {atomic, _} = mod_roster:set_roster(
		    #roster{usj = {<<"ann">>, Host, ?CONTACT}, us = {<<"ann">>, Host}, jid = ?CONTACT,
			    name = Name, subscription = Subscription, groups = [<<"Work">>]}).

item(Host) ->
    [Item] = mod_roster:get_roster(<<"ann">>, Host),
    Item.

comes(Host, Type) -> comes(Host, Type, <<"Mom">>).

comes(Host, Type, Nick) -> comes(Host, Type, Nick, 5000).

%% The contact's stanza with a nick, while two of ann's devices are online:
%% the names their roster pushes say, the same on both. The first push is
%% waited for FIRST milliseconds, another one half a second.
comes(Host, Type, Nick, First) ->
    Devices = [device(Host, R, First) || R <- [<<"phone">>, <<"laptop">>]],
    ejabberd_router:route(#presence{type = Type, from = jid:make(?CONTACT), to = jid:make(<<"ann">>, Host),
				    sub_els = [#nick{name = Nick}]}),
    [Names, Names] = [names(D) || D <- Devices],
    Names.

device(Host, Resource, First) ->
    Self = self(),
    Pid = spawn_link(
	    fun() ->
		    SID = ejabberd_sm:make_sid(),
		    ok = ejabberd_sm:open_session(SID, <<"ann">>, Host, Resource, 0, [{conn, c2s_tls}]),
		    Self ! {self(), online},
		    Names = pushed([], First),
		    ejabberd_sm:close_session(SID, <<"ann">>, Host, Resource),
		    Self ! {self(), Names}
	    end),
    receive {Pid, online} -> Pid end.

names(Pid) -> receive {Pid, Names} -> Names end.

pushed(Names, Wait) ->
    receive
	{route, #iq{type = set, sub_els = [#roster_query{items = [#roster_item{name = Name}]}]}} ->
	    pushed(Names ++ [Name], 500);
	_ -> pushed(Names, Wait)
    after Wait -> Names
    end.
