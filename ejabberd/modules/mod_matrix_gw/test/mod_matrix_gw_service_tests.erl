%%% mod_matrix_gw_service's tests (service users, service rooms), and what
%%% the gateway does with them (lane MG-SV, MG-DESIGN.md §3.1 N1-N4 and the
%%% self-ping): the option on its own, then on an ejabberd started in this
%%% node with mux.example.com as @mux:example.com, a route to this process:
%%% the service makes #svc%example.com from svc.chan@mux.example.com/mux
%%% (201, owner), sets the form's history visibility, turns encryption on,
%%% invites ann, who joins; ann's encrypted event reaches the service as
%%% its <event/>; a second resource of ann's gets it again as history
%%% (N4); the self-ping; ann's session ends and the leave timeout passes:
%%% she is still a member (N2), while in a plain room made by ben the same
%%% is a leave; the room's process restarted: ann and the service are
%%% still members, no timer runs, the self-ping fails until the service
%%% joins again (no new event); a kick by the service; a local account
%%% named mux is refused; the service's profile is its name.
-module(mod_matrix_gw_service_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(NS, <<"https://ns.another.im/matrix-e2e/0">>).
-define(HOST, <<"example.com">>).
-define(GW, <<"matrix.example.com">>).
-define(SVC, <<"mux.example.com">>).
-define(MUX, <<"svc.chan@mux.example.com/mux">>).
-define(MUX_ID, <<"@mux:example.com">>).
-define(ROOM, <<"#svc%example.com@matrix.example.com">>).
-define(PLAIN, <<"#plain%example.com@matrix.example.com">>).
-define(ANN, <<"ann@example.com/phone">>).
-define(ANN2, <<"ann@example.com/tablet">>).
-define(ANN_ID, <<"@ann:example.com">>).
-define(BEN, <<"ben@example.com/pc">>).
-define(BEN_ID, <<"@ben:example.com">>).
-define(CY, <<"cy@example.com/pc">>).
-define(MEGOLM, <<"m.megolm.v1.aes-sha2">>).
-define(HV, <<"{https://ns.another.im/matrix-e2e/0}history_visibility">>).

j(S) -> jid:decode(S).

%%--------------------------------------------------------------------
%% On their own
%%--------------------------------------------------------------------
pure_test_() ->
    {setup, fun() -> {ok, _} = application:ensure_all_started(xmpp) end,
     [fun normalize/0, fun validator/0]}.

normalize() ->
    N = fun mod_matrix_gw_service:normalize/1,
    ?assertEqual([#{host => <<"mux.x">>, user => <<"mux">>, name => <<"MUX">>}],
                 N([[{host, <<"Mux.X">>}, {user, <<"Mux">>}, {name, <<"MUX">>}]])),
    %% a map, binary keys, the name left out (the user's), junk
    ?assertEqual([#{host => <<"a.x">>, user => <<"a">>, name => <<"a">>},
                  #{host => <<"b.x">>, user => <<"b">>, name => <<"b">>}],
                 N([#{host => <<"a.x">>, user => <<"a">>},
                    #{<<"host">> => <<"b.x">>, <<"user">> => <<"b">>, <<"name">> => <<>>},
                    #{host => <<"c.x">>}, #{host => <<>>, user => <<"c">>},
                    [{host, <<"d.x">>}, {user, <<"a b@">>}], 42])).

validator() ->
    ?assert(is_function(mod_matrix_gw_service:opt_type())).

%%--------------------------------------------------------------------
%% On a running gateway
%%--------------------------------------------------------------------
ejabberd_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
             [{"the option and the mapping", fun mapping/0},
              {timeout, 60, {"a service room", fun service_room/0}},
              {timeout, 30, {"a plain room: a lost session is a leave", fun plain_room/0}},
              {timeout, 10, {"a local account named like the service", fun reserved/0}}]
     end}.

mapping() ->
    S = mod_matrix_gw_service,
    ?assertMatch([#{host := ?SVC, user := <<"mux">>, name := <<"MUX">>}], S:users(?HOST)),
    ?assertEqual({ok, ?MUX_ID}, S:user_of(?HOST, j(?MUX))),
    ?assertEqual({ok, ?MUX_ID}, S:user_of(?HOST, j(?SVC))),
    ?assertEqual(false, S:user_of(?HOST, j(?ANN))),
    ?assertEqual({ok, ?SVC}, S:host_of(?HOST, ?MUX_ID)),
    ?assertEqual(false, S:host_of(?HOST, ?ANN_ID)),
    ?assertEqual(false, S:host_of(?HOST, undefined)),
    ?assert(S:is_service_user(?HOST, ?MUX_ID)),
    ?assertNot(S:is_service_user(?HOST, <<"@mux:other.example">>)),
    ?assert(S:is_ours(?HOST, j(?ANN))),
    ?assert(S:is_ours(?HOST, j(?MUX))),
    ?assertNot(S:is_ours(?HOST, j(<<"x@other.example">>))),
    ?assert(S:is_reserved(?HOST, j(<<"mux@example.com/r">>))),
    ?assertNot(S:is_reserved(?HOST, j(?ANN))),
    ?assertNot(S:is_reserved(?HOST, j(?MUX))),
    ?assertNot(S:is_reserved(?HOST, j(?HOST))),
    ?assertEqual({ok, <<"MUX">>}, S:name(?HOST, <<"mux">>)),
    ?assertEqual(none, S:name(?HOST, <<"ann">>)),
    %% both ways through the room module's mapping
    ?assertEqual(j(?SVC), mod_matrix_gw_room:user_id_to_jid(?MUX_ID, ?HOST)),
    ?assertEqual({ok, ?MUX_ID}, mod_matrix_gw_room:user_id_from_jid(j(?MUX), ?HOST)),
    ?assertEqual({ok, <<"@bob:srv">>},
                 mod_matrix_gw_room:user_id_from_jid(j(<<"bob%srv@", ?GW/binary>>), ?HOST)),
    %% the profile: the service's name (query/profile, a member event)
    ?assertEqual(#{<<"displayname">> => <<"MUX">>},
                 mod_matrix_gw_profile:local_profile(<<"mux">>, ?HOST, block)),
    ?assertEqual({ok, <<"mux">>}, mod_matrix_gw:local_or_service_user(?HOST, ?MUX_ID)),
    ?assertEqual(error, mod_matrix_gw:local_or_service_user(?HOST, <<"@nobody:example.com">>)),
    ?assertMatch(#{<<"displayname">> := <<"MUX">>, <<"membership">> := <<"join">>},
                 mod_matrix_gw_profile:member_content(?HOST, ?MUX_ID, #{<<"membership">> => <<"join">>})).

session(Full) ->
    #jid{luser = U, lserver = S, lresource = R} = j(Full),
    ejabberd_sm:open_session({erlang:timestamp(), self()}, U, S, R, 0, []).

close(Full) ->
    #jid{luser = U, lserver = S, lresource = R} = j(Full),
    SID = ejabberd_sm:get_session_sid(U, S, R),
    ejabberd_sm:close_session(SID, U, S, R).

received() ->
    receive
        {route, Pkt} -> [Pkt | received()]
    after 500 -> []
    end.

for(To, Pkts) ->
    [P || P <- Pkts, jid:encode(xmpp:get_to(P)) == To].

route(Pkt) ->
    ok = mod_matrix_gw:route(Pkt),
    received().

occ(Room, Nick) -> j(<<Room/binary, "/", Nick/binary>>).

join(Full, Room, Nick, History) ->
    route(#presence{from = j(Full), to = occ(Room, Nick), type = available,
                    sub_els = [xmpp:encode(#muc{history = History})]}).

iq(Full, To, Type, El) ->
    Got = route(#iq{id = p1_rand:get_string(), type = Type, from = j(Full), to = j(To),
                    sub_els = [El]}),
    [IQ] = [I || #iq{} = I <- for(Full, Got)],
    IQ.

dec(#xmlel{} = El) -> xmpp:decode(El);
dec(El) -> El.

codes(P) ->
    (xmpp:get_subtag(P, #muc_user{}))#muc_user.status_codes.

item_of(#presence{} = P) ->
    #muc_user{items = [Item]} = xmpp:get_subtag(P, #muc_user{}),
    Item.

presences_from(Room, Nick, Pkts) ->
    From = occ(Room, Nick),
    [P || #presence{from = F} = P <- Pkts, jid:tolower(F) == jid:tolower(From)].

e2e(Name, Attrs) ->
    #xmlel{name = Name, attrs = [{<<"xmlns">>, ?NS} | Attrs]}.

ping(From, To) ->
    [R] = for(From, route(#iq{id = p1_rand:get_string(), type = get, from = j(From), to = j(To),
                              sub_els = [#xmlel{name = <<"ping">>,
                                                attrs = [{<<"xmlns">>, ?NS_PING}]}]})),
    R.

%% The room's members as <room-info/> says, asked by From.
members(From, Room) ->
    #iq{type = result, sub_els = [Info]} = iq(From, Room, get, e2e(<<"room-info">>, [])),
    [{fxml:get_tag_attr_s(<<"id">>, M), fxml:get_tag_attr_s(<<"membership">>, M)}
     || #xmlel{name = <<"member">>} = M <- Info#xmlel.children].

event_of(#message{sub_els = Els}) ->
    [Ev] = [E || #xmlel{name = <<"event">>} = E <- Els, fxml:get_tag_attr_s(<<"xmlns">>, E) == ?NS],
    Ev.

hv_of(#xdata{fields = Fields}) ->
    [V || #xdata_field{var = ?HV, values = Vs} <- Fields, V <- Vs].

room_pid(Room) ->
    {ok, RoomID} = mod_matrix_gw_muc:alias_lookup(Room),
    [{matrix_room, RoomID, Pid}] = mnesia:dirty_read(matrix_room, RoomID),
    {RoomID, Pid}.

service_room() ->
    ok = ejabberd_router:register_route(?SVC, ?HOST),
    session(?ANN), session(?ANN2), session(?CY),
    %% N1: the service makes the room by joining it from a JID of its host
    Got1 = join(?MUX, ?ROOM, <<"mux">>, undefined),
    [Self] = presences_from(?ROOM, <<"mux:example.com">>, for(?MUX, Got1)),
    ?assertEqual([110, 201, 210], lists:sort(codes(Self))),
    ?assertMatch(#muc_item{affiliation = owner, role = moderator}, item_of(Self)),
    ?assertEqual(j(?SVC), (item_of(Self))#muc_item.jid),
    %% its join carries its name
    ?assertMatch(#nick{name = <<"MUX">>}, xmpp:get_subtag(Self, #nick{})),
    %% the self-ping: joined
    ?assertMatch(#iq{type = result}, ping(?MUX, <<?ROOM/binary, "/mux">>)),
    %% another resource of the service host is not joined; a room that is
    %% not there, neither
    ?assertMatch(#stanza_error{reason = 'not-acceptable'},
                 xmpp:get_error(ping(<<"other.chan@mux.example.com/mux">>, <<?ROOM/binary, "/mux">>))),
    ?assertMatch(#stanza_error{reason = 'not-acceptable'},
                 xmpp:get_error(ping(?MUX, <<"#none%example.com@", ?GW/binary, "/mux">>))),
    ?assertMatch(#stanza_error{reason = 'not-acceptable'},
                 xmpp:get_error(ping(?MUX, <<"!x%example.com@", ?GW/binary, "/mux">>))),
    %% a ping of another namespace is no self-ping
    [NotPing] = for(?MUX, route(#iq{id = <<"np">>, type = get, from = j(?MUX),
                                    to = occ(?ROOM, <<"mux">>),
                                    sub_els = [#xmlel{name = <<"ping">>,
                                                      attrs = [{<<"xmlns">>, <<"urn:x:other">>}]}]})),
    ?assertMatch(#iq{type = error}, NotPing),
    %% N3: the form's history visibility, shared at first, then joined
    #iq{type = result, sub_els = [OwnerEl]} = iq(?MUX, ?ROOM, get, #muc_owner{}),
    #muc_owner{config = Form} = dec(OwnerEl),
    ?assertEqual([<<"shared">>], hv_of(Form)),
    Submit = fun(V) -> #muc_owner{config = #xdata{type = submit,
                                                  fields = [#xdata_field{var = ?HV, values = [V]},
                                                            #xdata_field{var = <<"muc#roomconfig_roomname">>,
                                                                         values = [<<"Svc">>]}]}}
             end,
    ?assertMatch(#iq{type = result}, iq(?MUX, ?ROOM, set, Submit(<<"joined">>))),
    #iq{type = result, sub_els = [OwnerEl2]} = iq(?MUX, ?ROOM, get, #muc_owner{}),
    ?assertEqual([<<"joined">>], hv_of((dec(OwnerEl2))#muc_owner.config)),
    #iq{type = error} = Bad = iq(?MUX, ?ROOM, set, Submit(<<"world_readable">>)),
    ?assertMatch(#stanza_error{reason = 'not-acceptable'}, xmpp:get_error(Bad)),
    %% the same again changes nothing and is fine
    ?assertMatch(#iq{type = result}, iq(?MUX, ?ROOM, set, Submit(<<"joined">>))),
    %% encryption on, by the service's <encryption/>
    #iq{type = result, sub_els = [Info]} =
        iq(?MUX, ?ROOM, set, e2e(<<"encryption">>, [{<<"algorithm">>, ?MEGOLM}])),
    ?assertEqual(?MEGOLM, fxml:get_tag_attr_s(<<"encryption">>, Info)),
    %% the service invites ann (mediated): the invite is from the room, by
    %% the service's host
    Got2 = route(#message{from = j(?MUX), to = j(?ROOM),
                          sub_els = [#muc_user{invites = [#muc_invite{to = j(<<"ann@example.com">>)}]}]}),
    [Inv | _] = [M || #message{} = M <- Got2, jid:remove_resource(xmpp:get_to(M)) == j(<<"ann@example.com">>)],
    #muc_user{invites = [#muc_invite{from = InvFrom}]} = xmpp:get_subtag(Inv, #muc_user{}),
    ?assertEqual(j(?SVC), InvFrom),
    %% she joins; the service sees her come in
    Got3 = join(?ANN, ?ROOM, <<"ann">>, undefined),
    ?assertMatch([_], presences_from(?ROOM, <<"ann:example.com">>, for(?ANN, Got3))),
    ?assertMatch([_], presences_from(?ROOM, <<"ann:example.com">>, for(?MUX, Got3))),
    ?assertEqual(<<"join">>, proplists:get_value(?ANN_ID, members(?MUX, ?ROOM))),
    %% ann's encrypted event reaches the service as its <event/>
    Megolm = #{<<"algorithm">> => ?MEGOLM, <<"sender_key">> => <<"sk">>, <<"device_id">> => <<"D">>,
               <<"session_id">> => <<"s">>, <<"ciphertext">> => <<"ct1">>},
    Got4 = route(#message{id = <<"e1">>, type = groupchat, from = j(?ANN), to = j(?ROOM),
                          sub_els = [#xmlel{name = <<"event">>,
                                            attrs = [{<<"xmlns">>, ?NS}, {<<"type">>, <<"m.room.encrypted">>}],
                                            children = [{xmlcdata, iolist_to_binary(json:encode(Megolm))}]}]}),
    [Live] = [M || #message{type = groupchat} = M <- for(?MUX, Got4)],
    LiveEv = event_of(Live),
    ?assertEqual(<<"m.room.encrypted">>, fxml:get_tag_attr_s(<<"type">>, LiveEv)),
    EventID = fxml:get_tag_attr_s(<<"id">>, LiveEv),
    %% N4: her second resource asks for the history: the same <event/>
    Got5 = join(?ANN2, ?ROOM, <<"ann">>, #muc_history{maxstanzas = 5}),
    [Hist] = [M || #message{type = groupchat, subject = []} = M <- for(?ANN2, Got5),
                   xmpp:get_subtag(M, #delay{}) /= false],
    HistEv = event_of(Hist),
    ?assertEqual(EventID, fxml:get_tag_attr_s(<<"id">>, HistEv)),
    ?assertEqual(<<"m.room.encrypted">>, fxml:get_tag_attr_s(<<"type">>, HistEv)),
    ?assertEqual(Megolm, json:decode(fxml:get_tag_cdata(HistEv))),
    ?assertMatch(#stanza_id{id = EventID}, xmpp:get_subtag(Hist, #stanza_id{})),
    ?assertEqual(occ(?ROOM, <<"ann:example.com">>), Hist#message.from),
    %% N2: ann's sessions end (unavailable after the session is gone, as
    %% c2s does) and the leave timeout passes: she is still a member
    [begin close(R), route(#presence{from = j(R), to = occ(?ROOM, <<"ann">>), type = unavailable}) end
     || R <- [?ANN, ?ANN2]],
    timer:sleep(1500),
    _ = received(),
    ?assertEqual(<<"join">>, proplists:get_value(?ANN_ID, members(?MUX, ?ROOM))),
    %% and back by presence, no new event, no invite needed
    session(?ANN),
    Got6 = join(?ANN, ?ROOM, <<"ann">>, #muc_history{maxstanzas = 0}),
    ?assertMatch([_], presences_from(?ROOM, <<"ann:example.com">>, for(?ANN, Got6))),
    ?assertEqual([], presences_from(?ROOM, <<"ann:example.com">>, for(?MUX, Got6))),
    %% her leave while her session goes on is no leave either
    route(#presence{from = j(?ANN), to = occ(?ROOM, <<"ann">>), type = unavailable}),
    timer:sleep(1200),
    ?assertEqual(<<"join">>, proplists:get_value(?ANN_ID, members(?MUX, ?ROOM))),
    %% the service's stream down: ejabberd bounces what the room sent its
    %% JID (an error presence, message, iq from it): no leave of it
    Bounce = #stanza_error{type = cancel, reason = 'remote-server-not-found'},
    _ = route(#presence{from = j(?MUX), to = occ(?ROOM, <<"mux">>), type = error,
                        sub_els = [Bounce]}),
    _ = route(#presence{from = j(?MUX), to = occ(?ROOM, <<"ann:example.com">>), type = error,
                        sub_els = [Bounce]}),
    _ = route(#message{from = j(?MUX), to = occ(?ROOM, <<"mux">>), type = error,
                       sub_els = [Bounce]}),
    _ = route(#message{from = j(?MUX), to = j(?ROOM), type = error, sub_els = [Bounce]}),
    _ = route(#iq{from = j(?MUX), to = j(?ROOM), type = error, id = <<"b">>, sub_els = [Bounce]}),
    timer:sleep(1200),
    ?assertEqual(<<"join">>, membership(element(1, room_pid(<<"#svc:example.com">>)), ?MUX_ID)),
    ?assertMatch(#iq{type = result}, ping(?MUX, <<?ROOM/binary, "/mux">>)),
    %% N2 (b): the room's process restarted (the gateway's restart): both
    %% members still, no timers; the service is no occupant until it joins
    %% again, then is one with no new event
    {RoomID, Pid} = room_pid(<<"#svc:example.com">>),
    Ref = monitor(process, Pid),
    exit(Pid, kill),
    receive {'DOWN', Ref, _, _, _} -> ok end,
    mnesia:dirty_delete(matrix_room, RoomID),
    mod_matrix_gw_room:restore_rooms(?HOST),
    {RoomID, Pid2} = room_pid(<<"#svc:example.com">>),
    ?assertNotEqual(Pid, Pid2),
    {_, Data} = sys:get_state(Pid2),
    {multi, Restored} = element(3, Data),
    ?assertMatch([{{<<>>, ?SVC}, {offline, _}}, {{<<"ann">>, ?HOST}, {offline, _}}],
                 lists:sort(maps:to_list(Restored))),
    %% the room lives on with nobody online (an iq makes it look)
    ?assertMatch(#iq{type = result}, iq(?CY, ?ROOM, get, #disco_info{})),
    ?assert(is_process_alive(Pid2)),
    ?assertMatch(#stanza_error{reason = 'not-acceptable'},
                 xmpp:get_error(ping(?MUX, <<?ROOM/binary, "/mux">>))),
    Got7 = join(?MUX, ?ROOM, <<"mux">>, #muc_history{since = {0, 0, 0}}),
    [Self2] = presences_from(?ROOM, <<"mux:example.com">>, for(?MUX, Got7)),
    ?assertEqual([110, 210], lists:sort(codes(Self2))),
    ?assertMatch(#iq{type = result}, ping(?MUX, <<?ROOM/binary, "/mux">>)),
    Members = members(?MUX, ?ROOM),
    ?assertEqual(<<"join">>, proplists:get_value(?ANN_ID, Members)),
    ?assertEqual(<<"join">>, proplists:get_value(?MUX_ID, Members)),
    %% the service kicks ann: she is out
    session(?ANN),
    _ = join(?ANN, ?ROOM, <<"ann">>, #muc_history{maxstanzas = 0}),
    Got8 = route(#iq{id = <<"k1">>, type = set, from = j(?MUX), to = j(?ROOM),
                     sub_els = [#muc_admin{items = [#muc_item{nick = <<"ann:example.com">>, role = none}]}]}),
    ?assertMatch([#iq{type = result}], [I || #iq{} = I <- for(?MUX, Got8)]),
    [Kicked] = presences_from(?ROOM, <<"ann:example.com">>, for(?ANN, Got8)),
    ?assertEqual([110, 307], codes(Kicked)),
    ?assertEqual(<<"leave">>, proplists:get_value(?ANN_ID, members(?MUX, ?ROOM))),
    %% cy, never invited, is refused; the service's leave (unavailable) is
    %% a Matrix leave at once
    ?assertMatch([#presence{type = error}], for(?CY, join(?CY, ?ROOM, <<"cy">>, undefined))),
    _ = route(#message{from = j(?MUX), to = j(?ROOM),
                       sub_els = [#muc_user{invites = [#muc_invite{to = j(<<"cy@example.com">>)}]}]}),
    _ = join(?CY, ?ROOM, <<"cy">>, undefined),
    ?assertEqual(<<"join">>, membership(RoomID, <<"@cy:example.com">>)),
    %% (well within the leave timeout, which a session's end would wait)
    Got9 = route(#presence{from = j(?MUX), to = occ(?ROOM, <<"mux">>), type = unavailable}),
    ?assertEqual(<<"leave">>, membership(RoomID, ?MUX_ID)),
    ?assertMatch([#presence{type = unavailable}],
                 presences_from(?ROOM, <<"mux:example.com">>, for(?CY, Got9))),
    ejabberd_router:unregister_route(?SVC).

%% A room ben makes himself is no service room: his lost session is his
%% leave once the leave timeout passed.
plain_room() ->
    session(?BEN),
    _ = join(?BEN, ?PLAIN, <<"ben">>, undefined),
    {RoomID, _} = room_pid(<<"#plain:example.com">>),
    ?assertEqual(<<"join">>, membership(RoomID, ?BEN_ID)),
    %% N3 on a plain room too; N4 a text message is history as before
    #iq{type = result, sub_els = [OwnerEl]} = iq(?BEN, ?PLAIN, get, #muc_owner{}),
    ?assertEqual([<<"shared">>], hv_of((dec(OwnerEl))#muc_owner.config)),
    close(?BEN),
    route(#presence{from = j(?BEN), to = occ(?PLAIN, <<"ben">>), type = unavailable}),
    timer:sleep(1500),
    %% the room's process is gone with its last local member
    ?assertEqual([], mnesia:dirty_read(matrix_room, RoomID)).

%% A local account named like the service user is refused, whatever it
%% sends the gateway; its errors and leaves get no answer.
reserved() ->
    Mux = <<"mux@example.com/r">>,
    session(Mux),
    [P] = for(Mux, join(Mux, <<"#taken%example.com@", ?GW/binary>>, <<"mux">>, undefined)),
    ?assertMatch(#stanza_error{reason = forbidden}, xmpp:get_error(P)),
    ?assertEqual(error, mod_matrix_gw_muc:alias_lookup(<<"#taken:example.com">>)),
    [M] = for(Mux, route(#message{from = j(Mux), to = j(<<"bob%srv.invalid@", ?GW/binary>>), type = chat,
                                  body = [#text{data = <<"hi">>}]})),
    ?assertMatch(#stanza_error{reason = forbidden}, xmpp:get_error(M)),
    ?assertMatch(#stanza_error{reason = forbidden},
                 xmpp:get_error(iq(Mux, ?GW, get, #disco_info{}))),
    ?assertEqual([], route(#presence{from = j(Mux), to = occ(?PLAIN, <<"mux">>), type = unavailable})),
    ?assertEqual([], route(#message{from = j(Mux), to = j(?GW), type = error})),
    ?assertEqual([], route(#iq{from = j(Mux), to = j(?GW), type = result, id = <<"r">>})).

%% UserID's membership in the room, as the room's state has it.
membership(RoomID, UserID) ->
    {ok, Pid} = mod_matrix_gw_room:get_room_pid(?HOST, RoomID),
    proplists:get_value(UserID, gen_statem:call(Pid, e2e_members)).
