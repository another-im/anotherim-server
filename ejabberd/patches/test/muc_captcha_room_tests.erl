%%% The patched mod_muc_room (the grace period and the subscribe of
%%% processone/ejabberd#4659, #4660 and ../ejabberd-muc-captcha-subscribe-grace.patch) in a real room of an ejabberd
%%% started in this node with captcha_pow and no captcha_cmd, as
%%% ejabberd.yml has it. The users are on a domain this test process is the
%%% route for, so everything the room sends them arrives here:
%%%  - a stranger's MUC/Sub subscribe is challenged, solved, answered, and
%%%    the room lives on (the release's room died at its next event);
%%%  - then a join from another resource of that user is not challenged
%%%    (the solve was noted for captcha_grace_period, by bare JID);
%%%  - an occupant (who solved the join's CAPTCHA) that subscribes is not
%%%    challenged again, and the room lives on;
%%%  - a kicked occupant loses the pass and is challenged at its rejoin
%%%    (upstream's 715e21bc1);
%%%  - a leave in a room with no CAPTCHA stamps no pass
%%%    (../ejabberd-muc-captcha-pass-bound.patch);
%%%  - a join retried before the challenge it abandoned expires is not failed
%%%    at that challenge's deadline, and the retry's challenge lets it in
%%%    (../ejabberd-muc-captcha-retry.patch).
-module(muc_captcha_room_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("mod_muc_room.hrl").

-define(MUC, <<"conference.example.com">>).
-define(CLIENTS, <<"client.test">>).

muc_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 60, {Name, F}}
	      || {Name, F} <- [{"the grace period is an hour by default", fun default_grace/0},
			       {"a subscribe passes the CAPTCHA, is answered, the room lives; "
				"a rejoin on a new resource is not challenged", fun subscribe_then_rejoin/0},
			       {"an occupant's subscribe is not challenged", fun occupant_subscribes/0},
			       {"a kicked occupant is challenged again", fun kicked_is_challenged/0},
			       {"a leave in a room with no CAPTCHA stamps no pass", fun open_room_leave/0},
			       {"an abandoned challenge's deadline does not fail the retry",
				fun retry_outlives_abandoned/0}]]
     end}.

default_grace() ->
    ?assertEqual(3600000, mod_muc_opt:captcha_grace_period(<<"example.com">>)).

%% ---- helpers

%% A captcha_protected room open to MUC/Sub, and the room's pid; persistent,
%% or the room, empty while a joiner solves its challenge, would stop.
room(Name) ->
    ok = mod_muc:create_room(?MUC, Name, [{captcha_protected, true}, {allow_subscription, true},
					   {persistent, true}, {members_by_default, false}]),
    {ok, Pid} = mod_muc:find_online_room(Name, ?MUC),
    {jid:make(Name, ?MUC), Pid}.

with_route(F) ->
    ok = ejabberd_router:register_route(?CLIENTS, <<"example.com">>, undefined, self()),
    try F() after ejabberd_router:unregister_route(?CLIENTS, self()), flush() end.

flush() ->
    receive {route, _} -> flush() after 0 -> ok end.

user(Name, Res) -> jid:make(Name, ?CLIENTS, Res).

%% The next stanza the room sends To matching Pred, or timeout.
recv(To, Pred) ->
    receive
	{route, Pkt} ->
	    case xmpp:get_to(Pkt) == To andalso Pred(Pkt) of
		true -> Pkt;
		false -> recv(To, Pred)
	    end
    after 3000 -> timeout
    end.

is_challenge(#message{} = M) -> xmpp:get_subtag(M, #xcaptcha{xdata = #xdata{}}) /= false;
is_challenge(_) -> false.

%% Anything addressed to To in the next half second that is a challenge.
no_challenge(To) ->
    receive
	{route, Pkt} ->
	    case xmpp:get_to(Pkt) == To andalso is_challenge(Pkt) of
		true -> {challenged, Pkt};
		false -> no_challenge(To)
	    end
    after 500 -> none
    end.

%% An error the room sends To in the next half second.
no_error(To) ->
    receive
	{route, Pkt} ->
	    case xmpp:get_to(Pkt) == To andalso xmpp:get_type(Pkt) == error of
		true -> {error, Pkt};
		false -> no_error(To)
	    end
    after 500 -> none
    end.

field(Var, Fs) -> lists:keyfind(Var, #xdata_field.var, Fs).

solve(Prefix, Label) -> solve(Prefix, Label, 0).
solve(Prefix, Label, N) ->
    S = <<Prefix/binary, (integer_to_binary(N))/binary>>,
    Hex = str:to_hexlist(crypto:hash(sha256, S)),
    case binary:part(Hex, byte_size(Hex) - byte_size(Label), byte_size(Label)) of
	Label -> S;
	_ -> solve(Prefix, Label, N + 1)
    end.

%% Solves the challenge message as a client does and answers it to the room.
answer(Room, User, Challenge) ->
    #xcaptcha{xdata = #xdata{fields = Fs}} = xmpp:get_subtag(Challenge, #xcaptcha{xdata = #xdata{}}),
    #xdata_field{values = [From]} = field(<<"from">>, Fs),
    #xdata_field{values = [Id]} = field(<<"challenge">>, Fs),
    #xdata_field{values = [Sid]} = field(<<"sid">>, Fs),
    #xdata_field{label = Label} = field(<<"SHA-256">>, Fs),
    Answer = captcha_form:encode([{from, jid:decode(From)}, {challenge, Id}, {sid, Sid},
				  {'SHA-256', solve(From, Label)}], <<"en">>, [challenge]),
    ejabberd_router:route(#iq{type = set, id = <<"answer-", Id/binary>>, from = User, to = Room,
			      sub_els = [#xcaptcha{xdata = #xdata{type = submit, fields = Answer}}]}),
    recv(User, fun(#iq{id = I}) -> I == <<"answer-", Id/binary>>; (_) -> false end).

subscribe(Room, User, Nick, Id) ->
    ejabberd_router:route(#iq{type = set, id = Id, from = User, to = Room,
			      sub_els = [#muc_subscribe{nick = Nick, events = [?NS_MUCSUB_NODES_MESSAGES]}]}).

%% With an id, as a client sends it: the challenge's sid is the join's id.
join(Room, User, Nick) ->
    ejabberd_router:route(#presence{id = <<"join-", Nick/binary>>, from = User,
				    to = jid:replace_resource(Room, Nick), sub_els = [#muc{}]}).

%% The room destroyed while this process still routes its users' stanzas.
destroy(Pid) ->
    Ref = monitor(process, Pid),
    mod_muc_room:destroy(Pid),
    receive {'DOWN', Ref, _, _, _} -> ok after 5000 -> ok end.

is_iq(Id) -> fun(#iq{id = I}) -> I == Id; (_) -> false end.

self_presence(#presence{type = available} = P) ->
    case xmpp:get_subtag(P, #muc_user{}) of
	#muc_user{status_codes = Codes} -> lists:member(110, Codes);
	false -> false
    end;
self_presence(_) -> false.

subscribed(User, #state{muc_subscribers = #muc_subscribers{subscribers = Subs}}) ->
    maps:is_key(jid:tolower(jid:remove_resource(User)), Subs).

alive(Pid) ->
    is_process_alive(Pid) andalso element(1, mod_muc_room:get_state(Pid)) == ok.

%% ---- cases

subscribe_then_rejoin() ->
    with_route(
      fun() ->
	      {Room, Pid} = room(<<"subs">>),
	      Alice = user(<<"alice">>, <<"phone">>),
	      subscribe(Room, Alice, <<"alice">>, <<"sub-1">>),
	      Challenge = recv(Alice, fun is_challenge/1),
	      ?assertMatch(#message{from = Room}, Challenge),
	      ?assertMatch(#iq{type = result}, answer(Room, Alice, Challenge)),
	      ?assertMatch(#iq{type = result, sub_els = [#muc_subscribe{}]},
			   recv(Alice, is_iq(<<"sub-1">>))),
	      ?assert(alive(Pid)),
	      {ok, #state{captcha_passed = Passed} = S1} = mod_muc_room:get_state(Pid),
	      ?assert(maps:is_key({<<"alice">>, ?CLIENTS, <<>>}, Passed)),
	      ?assert(subscribed(Alice, S1)),
	      %% the room still answers: a disco#info
	      ejabberd_router:route(#iq{type = get, id = <<"info-1">>, from = Alice, to = Room,
					sub_els = [#disco_info{}]}),
	      ?assertMatch(#iq{type = result}, recv(Alice, is_iq(<<"info-1">>))),
	      %% another of alice's resources joins: in, with no new challenge
	      Desk = user(<<"alice">>, <<"desk">>),
	      join(Room, Desk, <<"alice-desk">>),
	      ?assertMatch(#presence{}, recv(Desk, fun self_presence/1)),
	      ?assertEqual(none, no_challenge(Desk)),
	      {ok, S2} = mod_muc_room:get_state(Pid),
	      ?assert(maps:is_key(jid:tolower(Desk), S2#state.users)),
	      %% a stranger is still challenged
	      Carl = user(<<"carl">>, <<"r">>),
	      join(Room, Carl, <<"carl">>),
	      ?assertMatch(#message{}, recv(Carl, fun is_challenge/1)),
	      ?assert(alive(Pid)),
	      destroy(Pid)
      end).

occupant_subscribes() ->
    with_route(
      fun() ->
	      {Room, Pid} = room(<<"occ">>),
	      Bob = user(<<"bob">>, <<"r1">>),
	      join(Room, Bob, <<"bob">>),
	      Challenge = recv(Bob, fun is_challenge/1),
	      ?assertMatch(#iq{type = result}, answer(Room, Bob, Challenge)),
	      ?assertMatch(#presence{}, recv(Bob, fun self_presence/1)),
	      %% the occupant subscribes: answered at once, no challenge
	      subscribe(Room, Bob, <<"bob">>, <<"sub-2">>),
	      ?assertMatch(#iq{type = result, sub_els = [#muc_subscribe{}]},
			   recv(Bob, is_iq(<<"sub-2">>))),
	      ?assertEqual(none, no_challenge(Bob)),
	      ?assert(alive(Pid)),
	      {ok, S} = mod_muc_room:get_state(Pid),
	      ?assert(subscribed(Bob, S)),
	      destroy(Pid)
      end).

kicked_is_challenged() ->
    with_route(
      fun() ->
	      Name = <<"kick">>,
	      Owner = user(<<"owner">>, <<"r">>),
	      ok = mod_muc:create_room(?MUC, Name, [{captcha_protected, true}, {persistent, true},
						    {members_by_default, false},
						    {affiliations, [{{<<"owner">>, ?CLIENTS, <<>>}, {owner, <<>>}}]}]),
	      {ok, Pid} = mod_muc:find_online_room(Name, ?MUC),
	      Room = jid:make(Name, ?MUC),
	      join(Room, Owner, <<"owner">>),
	      ?assertMatch(#presence{}, recv(Owner, fun self_presence/1)),
	      Dan = user(<<"dan">>, <<"r1">>),
	      join(Room, Dan, <<"dan">>),
	      Challenge = recv(Dan, fun is_challenge/1),
	      ?assertMatch(#iq{type = result}, answer(Room, Dan, Challenge)),
	      ?assertMatch(#presence{}, recv(Dan, fun self_presence/1)),
	      DanBare = {<<"dan">>, ?CLIENTS, <<>>},
	      {ok, #state{captcha_passed = P1}} = mod_muc_room:get_state(Pid),
	      ?assert(maps:is_key(DanBare, P1)),
	      %% the owner kicks dan: the pass goes with him
	      ejabberd_router:route(#iq{type = set, id = <<"kick-1">>, from = Owner, to = Room,
					sub_els = [#muc_admin{items = [#muc_item{nick = <<"dan">>, role = none}]}]}),
	      ?assertMatch(#iq{type = result}, recv(Owner, is_iq(<<"kick-1">>))),
	      {ok, #state{captcha_passed = P2} = S2} = mod_muc_room:get_state(Pid),
	      ?assertNot(maps:is_key(DanBare, P2)),
	      ?assertNot(maps:is_key(jid:tolower(Dan), S2#state.users)),
	      %% his rejoin, from another resource too, is challenged
	      Dan2 = user(<<"dan">>, <<"r2">>),
	      join(Room, Dan2, <<"dan">>),
	      ?assertMatch(#message{}, recv(Dan2, fun is_challenge/1)),
	      ?assert(alive(Pid)),
	      destroy(Pid)
      end).

open_room_leave() ->
    with_route(
      fun() ->
	      Name = <<"open">>,
	      ok = mod_muc:create_room(?MUC, Name, [{captcha_protected, false}, {persistent, true}]),
	      {ok, Pid} = mod_muc:find_online_room(Name, ?MUC),
	      Room = jid:make(Name, ?MUC),
	      Eve = user(<<"eve">>, <<"r">>),
	      join(Room, Eve, <<"eve">>),
	      ?assertMatch(#presence{}, recv(Eve, fun self_presence/1)),
	      ejabberd_router:route(#presence{type = unavailable, from = Eve,
					      to = jid:replace_resource(Room, <<"eve">>)}),
	      ?assertMatch(#presence{type = unavailable},
			   recv(Eve, fun(#presence{type = unavailable}) -> true; (_) -> false end)),
	      {ok, #state{captcha_passed = Passed} = S} = mod_muc_room:get_state(Pid),
	      ?assertNot(maps:is_key(jid:tolower(Eve), S#state.users)),
	      ?assertEqual(#{}, Passed),
	      destroy(Pid)
      end).

retry_outlives_abandoned() ->
    with_route(
      fun() ->
	      {Room, Pid} = room(<<"retry">>),
	      Fay = user(<<"fay">>, <<"r">>),
	      join(Room, Fay, <<"fay">>),
	      #message{id = Old} = recv(Fay, fun is_challenge/1),
	      %% fay leaves that challenge unanswered and joins again
	      join(Room, Fay, <<"fay">>),
	      #message{id = New} = Challenge = recv(Fay, fun is_challenge/1),
	      ?assertNotEqual(Old, New),
	      %% the abandoned challenge's deadline (its CAPTCHA_LIFETIME timer)
	      ejabberd_captcha ! {remove_id, Old},
	      ?assertEqual(none, no_error(Fay)),
	      ?assert(alive(Pid)),
	      ?assertMatch(#iq{type = result}, answer(Room, Fay, Challenge)),
	      ?assertMatch(#presence{}, recv(Fay, fun self_presence/1)),
	      {ok, S} = mod_muc_room:get_state(Pid),
	      ?assert(maps:is_key(jid:tolower(Fay), S#state.users)),
	      destroy(Pid)
      end).
