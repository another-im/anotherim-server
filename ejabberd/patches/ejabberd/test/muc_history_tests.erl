%%% The history of a room (../33-muc-history.patch), in real rooms of an
%%% ejabberd started in this node. The users are on a domain this test
%%% process is the route for.
-module(muc_history_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("mod_muc_room.hrl").

-define(MUC, <<"conference.example.com">>).
-define(CLIENTS, <<"client.test">>).

history_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 60, {Name, F}}
	      || {Name, F} <- [{"to who joins, in the archive, to the administrator", fun given/0},
			       {"what a person wrote stays", fun own_words/0},
			       {"after a change of the room", fun after_a_change/0}]]
     end}.

%% ---- helpers

room(Name, Anonymous) ->
    ok = mod_muc:create_room(?MUC, Name, [{persistent, true}, {anonymous, Anonymous}, {mam, false}]),
    {ok, Pid} = mod_muc:find_online_room(Name, ?MUC),
    {jid:make(Name, ?MUC), Pid}.

anonymous(Pid, Is) ->
    {ok, Config} = mod_muc_room:get_config(Pid),
    {ok, _} = mod_muc_room:set_config(Pid, Config#config{anonymous = Is}).

with_route(F) ->
    ok = ejabberd_router:register_route(?CLIENTS, <<"example.com">>, undefined, self()),
    try F() after ejabberd_router:unregister_route(?CLIENTS, self()), flush() end.

flush() ->
    receive {route, _} -> flush() after 0 -> ok end.

user(Name) -> jid:make(Name, ?CLIENTS, <<"r">>).

%% Joins; the lines of the history.
join(Room, User) ->
    flush(),
    ejabberd_router:route(#presence{from = User, to = jid:replace_resource(Room, User#jid.user), sub_els = [#muc{}]}),
    lines(User, []).

lines(User, Got) ->
    receive
	{route, #message{type = groupchat, body = [_ | _]} = M} ->
	    case xmpp:get_to(M) of
		User -> lines(User, [line(M) | Got]);
		_ -> lines(User, Got)
	    end;
	{route, _} -> lines(User, Got)
    after 700 -> lists:reverse(Got)
    end.

line(M) ->
    {xmpp:get_text(M#message.body),
     case xmpp:get_subtag(M, #addresses{}) of
	 #addresses{list = L} -> [{T, jid:encode(J)} || #address{type = T, jid = J} <- L];
	 false -> []
     end}.

leave(Room, User) ->
    ejabberd_router:route(#presence{type = unavailable, from = User, to = jid:replace_resource(Room, User#jid.user)}).

write(Room, User, Text) -> write(Room, User, Text, []).
write(Room, User, Text, Els) ->
    ejabberd_router:route(#message{type = groupchat, from = User, to = Room, body = xmpp:mk_text(Text), sub_els = Els}),
    _ = lines(User, []).

%% The archive of a room without one of its own.
archive(Pid, Room, User) ->
    {ok, State} = mod_muc_room:get_state(Pid),
    Role = mod_muc_room:get_role(User, State),
    {Msgs, _, _} = mod_mam:select(<<"example.com">>, User, Room, [], undefined, {groupchat, Role, State}, all),
    [line(M) || {_, _, #forwarded{sub_els = [M]}} <- Msgs].

admin(Room) ->
    [binary:match(iolist_to_binary(Xml), <<"bob@client.test">>) /= nomatch
     || {_, Xml} <- mod_muc_admin:get_room_history(Room#jid.user, ?MUC)].

%% ---- the cases

-define(BOBS, [{ofrom, <<"bob@client.test/r">>}]).

given() ->
    with_route(
      fun() ->
	      {Room, Pid} = room(<<"glass">>, false),
	      {Ann, Bob, Eve} = {user(<<"ann">>), user(<<"bob">>), user(<<"eve">>)},
	      {ok, _} = mod_muc_room:change_item(Pid, jid:remove_resource(Ann), affiliation, owner, <<>>),
	      join(Room, Bob),
	      write(Room, Bob, <<"one">>),
	      ?assertEqual([{<<"one">>, ?BOBS}], join(Room, Eve)),
	      ?assertEqual([{<<"one">>, ?BOBS}], archive(Pid, Room, Eve)),
	      leave(Room, Eve),
	      anonymous(Pid, true),
	      ?assertEqual([{<<"one">>, []}], join(Room, Eve)),
	      ?assertEqual([{<<"one">>, []}], archive(Pid, Room, Eve)),
	      ?assertEqual([{<<"one">>, ?BOBS}], join(Room, Ann)),
	      ?assertEqual([{<<"one">>, ?BOBS}], archive(Pid, Room, Ann)),
	      ?assertEqual([true], admin(Room)),
	      leave(Room, Eve),
	      anonymous(Pid, false),
	      ?assertEqual([{<<"one">>, ?BOBS}], join(Room, Eve)),
	      mod_muc_room:destroy(Pid)
      end).

own_words() ->
    with_route(
      fun() ->
	      {Room, Pid} = room(<<"own">>, false),
	      {Bob, Eve} = {user(<<"bob">>), user(<<"eve">>)},
	      join(Room, Bob),
	      write(Room, Bob, <<"see">>, [#addresses{list = [#address{type = to, jid = jid:make(<<"x">>, <<"y.test">>)}]}]),
	      anonymous(Pid, true),
	      ?assertEqual([{<<"see">>, [{to, <<"x@y.test">>}]}], join(Room, Eve)),
	      mod_muc_room:destroy(Pid)
      end).

after_a_change() ->
    with_route(
      fun() ->
	      {Room, Pid} = room(<<"shut">>, true),
	      {Bob, Eve} = {user(<<"bob">>), user(<<"eve">>)},
	      join(Room, Bob),
	      write(Room, Bob, <<"one">>),
	      anonymous(Pid, false),
	      write(Room, Bob, <<"two">>),
	      ?assertEqual([{<<"one">>, []}, {<<"two">>, ?BOBS}], join(Room, Eve)),
	      mod_muc_room:destroy(Pid)
      end).
