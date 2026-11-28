%%% The patched mod_muc_room (../ejabberd-muc-membersonly.patch) in real
%%% rooms of an ejabberd started in this node. The users are on a domain
%%% this test process is the route for, so everything a room sends them
%%% arrives here. A room made members-only holds no session of a JID that
%%% is no member of it:
%%%  - a role the moderated room remembered per bare JID (visitor, set when
%%%    the user's affiliation was taken away while the room was open) does
%%%    not admit the user once the room is members-only (the release
%%%    admitted it as a visitor with affiliation none);
%%%  - every session of a non-member in the room when it becomes
%%%    members-only is removed with status 322, and a new session of the
%%%    same account under the same nick is refused;
%%%  - a non-member's MUC/Sub subscription ends with it (the release kept
%%%    it: a subscriber counts as a member of a members-only room, so it
%%%    went on receiving the room and any new session of it was let in as
%%%    a member);
%%%  - a member still joins (and keeps its remembered role).
-module(muc_membersonly_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("mod_muc_room.hrl").

-define(MUC, <<"conference.example.com">>).
-define(CLIENTS, <<"client.test">>).

membersonly_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 60, {Name, F}}
	      || {Name, F} <- [{"a remembered role does not admit a non-member to a members-only room",
				fun remembered_role/0},
			       {"every session of a non-member leaves with 322; a new session is refused",
				fun all_sessions/0},
			       {"a non-member's MUC/Sub subscription ends when the room becomes members-only",
				fun subscription/0},
			       {"a member joins a members-only moderated room with its remembered role",
				fun member_joins/0}]]
     end}.

%% ---- helpers

room(Name, Opts) ->
    ok = mod_muc:create_room(?MUC, Name, [{persistent, true} | Opts]),
    {ok, Pid} = mod_muc:find_online_room(Name, ?MUC),
    {jid:make(Name, ?MUC), Pid}.

with_route(F) ->
    ok = ejabberd_router:register_route(?CLIENTS, <<"example.com">>, undefined, self()),
    try F() after ejabberd_router:unregister_route(?CLIENTS, self()), flush() end.

flush() ->
    receive {route, _} -> flush() after 0 -> ok end.

user(Name, Res) -> jid:make(Name, ?CLIENTS, Res).

recv(To, Pred) ->
    receive
	{route, Pkt} ->
	    case xmpp:get_to(Pkt) == To andalso Pred(Pkt) of
		true -> Pkt;
		false -> recv(To, Pred)
	    end
    after 3000 -> timeout
    end.

join(Room, User, Nick) ->
    ejabberd_router:route(#presence{id = <<"join-", Nick/binary>>, from = User,
				    to = jid:replace_resource(Room, Nick), sub_els = [#muc{}]}),
    recv(User, fun(#presence{type = error}) -> true;
		  (#presence{type = available} = P) -> is_self(P);
		  (_) -> false
	       end).

is_self(P) ->
    case xmpp:get_subtag(P, #muc_user{}) of
	#muc_user{status_codes = Codes} -> lists:member(110, Codes);
	false -> false
    end.

%% What a join came to: {joined, Role, Affiliation} or {error, Reason}.
outcome(#presence{type = error} = P) ->
    #stanza_error{reason = R} = xmpp:get_error(P),
    {error, R};
outcome(#presence{type = available} = P) ->
    #muc_user{items = [#muc_item{role = Role, affiliation = Aff} | _]} = xmpp:get_subtag(P, #muc_user{}),
    {joined, Role, Aff};
outcome(timeout) ->
    timeout.

%% The sessions of Users the room sent a 322 removal presence to within
%% a second.
removed(Users) -> removed(Users, []).
removed(Users, Got) ->
    receive
	{route, #presence{type = unavailable} = P} ->
	    To = xmpp:get_to(P),
	    Is322 = case xmpp:get_subtag(P, #muc_user{}) of
			#muc_user{status_codes = Codes} -> lists:member(322, Codes);
			false -> false
		    end,
	    case Is322 andalso lists:member(To, Users) of
		true -> removed(Users, lists:usort([To | Got]));
		false -> removed(Users, Got)
	    end;
	{route, _} -> removed(Users, Got)
    after 1000 -> Got
    end.

members_only(Pid) ->
    {ok, Config} = mod_muc_room:get_config(Pid),
    {ok, _} = mod_muc_room:set_config(Pid, Config#config{members_only = true}).

online(Pid) ->
    {ok, #state{users = Users}} = mod_muc_room:get_state(Pid),
    lists:sort(maps:keys(Users)).

destroy(Pid) ->
    Ref = monitor(process, Pid),
    mod_muc_room:destroy(Pid),
    receive {'DOWN', Ref, _, _, _} -> ok after 5000 -> ok end.

%% ---- the cases

%% interop #64's sequence in short (its steps 1-3, 6, 7): a moderated open
%% room; the user a member, then none (the room remembers it as a visitor);
%% the room made members-only; the user's join is refused.
remembered_role() ->
    with_route(
      fun() ->
	      {Room, Pid} = room(<<"remembered">>, [{moderated, true}, {members_by_default, true}]),
	      U = user(<<"slix">>, <<"a">>),
	      ?assertMatch({joined, participant, none}, outcome(join(Room, U, <<"slix">>))),
	      {ok, _} = mod_muc_room:change_item(Pid, jid:remove_resource(U), affiliation, member, <<>>),
	      ejabberd_router:route(#presence{type = unavailable, from = U,
					      to = jid:replace_resource(Room, <<"slix">>)}),
	      timer:sleep(100),
	      {ok, _} = mod_muc_room:change_item(Pid, jid:remove_resource(U), affiliation, none, <<>>),
	      members_only(Pid),
	      flush(),
	      ?assertEqual({error, 'registration-required'},
			   outcome(join(Room, user(<<"slix">>, <<"b">>), <<"slix">>))),
	      ?assertEqual([], online(Pid)),
	      destroy(Pid)
      end).

%% Two sessions of a non-member (a phone's that lingers for its resume
%% time, a desktop's) are in an open room; made members-only, both are
%% removed with 322, and a new session under the same nick is refused.
all_sessions() ->
    with_route(
      fun() ->
	      {Room, Pid} = room(<<"sessions">>, [{moderated, true}, {members_by_default, true}]),
	      Phone = user(<<"rita">>, <<"phone">>),
	      Desk = user(<<"rita">>, <<"desk">>),
	      ?assertMatch({joined, _, none}, outcome(join(Room, Phone, <<"rita">>))),
	      ?assertMatch({joined, _, none}, outcome(join(Room, Desk, <<"rita">>))),
	      ?assertEqual(2, length(online(Pid))),
	      flush(),
	      members_only(Pid),
	      ?assertEqual(lists:sort([Phone, Desk]), removed([Phone, Desk])),
	      ?assertEqual([], online(Pid)),
	      ?assertEqual({error, 'registration-required'},
			   outcome(join(Room, user(<<"rita">>, <<"tablet">>), <<"rita">>))),
	      destroy(Pid)
      end).

subscription() ->
    with_route(
      fun() ->
	      {Room, Pid} = room(<<"subscribed">>, [{allow_subscription, true}]),
	      U = user(<<"sub">>, <<"r">>),
	      ejabberd_router:route(#iq{type = set, id = <<"s1">>, from = U, to = Room,
					sub_els = [#muc_subscribe{nick = <<"sub">>,
								  events = [?NS_MUCSUB_NODES_MESSAGES]}]}),
	      ?assertMatch(#iq{type = result}, recv(U, fun(#iq{id = I}) -> I == <<"s1">>; (_) -> false end)),
	      ?assertEqual({ok, true}, is_subscribed(Pid, U)),
	      members_only(Pid),
	      ?assertEqual({ok, false}, is_subscribed(Pid, U)),
	      %% and no session of it is let in as a member for the subscription
	      flush(),
	      ?assertEqual({error, 'registration-required'},
			   outcome(join(Room, user(<<"sub">>, <<"phone">>), <<"sub">>))),
	      destroy(Pid)
      end).

is_subscribed(Pid, U) ->
    {ok, #state{muc_subscribers = #muc_subscribers{subscribers = Subs}}} = mod_muc_room:get_state(Pid),
    {ok, maps:is_key(jid:tolower(jid:remove_resource(U)), Subs)}.

member_joins() ->
    with_route(
      fun() ->
	      {Room, Pid} = room(<<"members">>, [{moderated, true}, {members_by_default, true}]),
	      U = user(<<"mia">>, <<"a">>),
	      {ok, _} = mod_muc_room:change_item(Pid, jid:remove_resource(U), affiliation, member, <<>>),
	      members_only(Pid),
	      ?assertMatch({joined, participant, member}, outcome(join(Room, U, <<"mia">>))),
	      %% made a visitor while in, rejoining from another session: kept
	      {ok, _} = mod_muc_room:change_item(Pid, U, role, visitor, <<>>),
	      ejabberd_router:route(#presence{type = unavailable, from = U,
					      to = jid:replace_resource(Room, <<"mia">>)}),
	      timer:sleep(100),
	      flush(),
	      ?assertMatch({joined, visitor, member},
			   outcome(join(Room, user(<<"mia">>, <<"b">>), <<"mia">>))),
	      destroy(Pid)
      end).
