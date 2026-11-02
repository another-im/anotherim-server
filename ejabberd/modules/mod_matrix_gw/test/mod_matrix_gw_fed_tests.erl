%%% The Matrix gateway fork's federation endpoints against a hostile server
%%% (the fixes of AUDIT-A A3, A4, A5, A6, A13, A24), on an ejabberd started
%%% with the gateway: requests signed as the suite's own servers, whose keys
%%% the suite puts into their connections (mod_matrix_gw_s2s), handed to
%%% mod_matrix_gw:process/2 as ejabberd_http would; a direct room of
%%% ann@example.com with @bob:far.test brought back from the store.
-module(mod_matrix_gw_fed_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("ejabberd_http.hrl").
-include("mod_matrix_gw.hrl").

-define(HOST, <<"example.com">>).
-define(S2S, mod_matrix_gw_s2s).
-define(ROOM, <<"!fedroom:example.com">>).
-define(ANN, <<"@ann:example.com">>).
-define(BOB, <<"@bob:far.test">>).
-define(KEYID, <<"ed25519:k">>).

%%--------------------------------------------------------------------
%% On their own
%%--------------------------------------------------------------------

server_name_test_() ->
    V = fun ?S2S:valid_server_name/1,
    [?_assert(V(<<"matrix.org">>)),
     ?_assert(V(<<"matrix.org:8448">>)),
     ?_assert(V(<<"127.0.0.1:1">>)),
     ?_assert(V(<<"[::1]:8448">>)),
     ?_assertNot(V(<<"bad name">>)),
     ?_assertNot(V(<<"evil.example/x">>)),
     ?_assertNot(V(<<"a:b:c">>)),
     ?_assertNot(V(<<>>)),
     ?_assertNot(V(binary:copy(<<"a">>, 256))),
     ?_assertNot(V(17))].

%%--------------------------------------------------------------------
%% On a running gateway
%%--------------------------------------------------------------------

ejabberd_test_() ->
    {setup,
     fun() ->
             Dir = test_runner:start_ejabberd(?MODULE),
             [ok = reg(U) || U <- [<<"ann">>, <<"cid">>]],
             Far = fake_server(<<"far.test">>),
             Other = fake_server(<<"other.test">>),
             persistent_term:put({?MODULE, servers}, {Far, Other}),
             room(Far),
             {Dir, Far}
     end,
     fun({Dir, _}) ->
             [persistent_term:erase({?S2S, limit, L}) || L <- [new_origins, invites, claims, idle_ms,
                                                                edu_retry_ms, edu_backoff_min]],
             persistent_term:erase({?S2S, edu_sender}),
             test_runner:stop_ejabberd(Dir)
     end,
     fun(_) ->
             [{timeout, 60, {Name, F}}
              || {Name, F} <- [{"rate/4: a window, its maximum, a cost over it", fun rate/0},
                               {"A3: a /send PDU whose content was changed is kept redacted", fun a3_content_hash/0},
                               {"A4: unauthenticated origins leave no connection", fun a4_unauthenticated/0},
                               {"A5: /v2/invite checks the event, the user, the room, the rate", fun a5_invite/0},
                               {"A5: a direct chat whose join fails ends its process", fun a5_failed_join/0},
                               {"A6: /user/keys/claim within the origin's claims", fun a6_claims/0},
                               {"A13: /event and /backfill only to a server in the room", fun a13_event/0},
                               {"A24: /user/devices of a user who is not here", fun a24_devices/0},
                               {"A4: an unused connection stops", fun a4_idle/0},
                               {"L1: a to-device EDU outlives its tries and a restart", fun l1_edus_held/0}]]
     end}.

reg(U) ->
    case ejabberd_auth:try_register(U, ?HOST, <<"secret">>) of
        ok -> ok;
        {error, exists} -> ok
    end.

servers() -> persistent_term:get({?MODULE, servers}).

b64(B) -> mod_matrix_gw:base64_encode(B).

%% A server the suite stands in for: its connection made, its key put in.
fake_server(Name) ->
    {Pub, Priv} = crypto:generate_key(eddsa, ed25519),
    {ok, Pid} = ?S2S:get_connection(?HOST, Name),
    Until = erlang:system_time(millisecond) + 3600000,
    sys:replace_state(Pid, fun({St, Data}) ->
                                   #{} = element(8, Data),
                                   {St, setelement(8, Data, #{?KEYID => {Pub, Until}})}
                           end, 30000),
    {Name, Priv}.

name({Name, _}) -> Name.

keyid({_, own}) -> <<"ed25519:test">>;
keyid(_) -> ?KEYID.

sign({_, own}, JSON) ->
    mod_matrix_gw:sign_json(?HOST, JSON);
sign({Name, Priv}, JSON) ->
    Sigs = maps:get(<<"signatures">>, JSON, #{}),
    Msg = mod_matrix_gw:encode_canonical_json(maps:without([<<"signatures">>, <<"unsigned">>], JSON)),
    Sig = b64(crypto:sign(eddsa, none, Msg, [Priv, ed25519])),
    JSON#{<<"signatures">> => Sigs#{Name => #{?KEYID => Sig}}}.

%% A request of Server's, signed, as ejabberd_http hands it over.
req(Server, Method, Path, Q, Body) ->
    URI = <<"/_matrix/", (str:join(Path, <<"/">>))/binary>>,
    Name = name(Server),
    Base = #{<<"method">> => atom_to_binary(Method), <<"uri">> => URI,
             <<"origin">> => Name, <<"destination">> => ?HOST},
    {Data, Signed} = case Body of
                         none -> {<<>>, Base};
                         _ -> {misc:json_encode(Body), Base#{<<"content">> => Body}}
                     end,
    KeyID = keyid(Server),
    #{<<"signatures">> := #{Name := #{KeyID := Sig}}} = sign(Server, Signed),
    Auth = <<"X-Matrix origin=", Name/binary, ",key=\"", KeyID/binary, "\",sig=\"", Sig/binary,
             "\",destination=\"", ?HOST/binary, "\"">>,
    #request{method = Method, path = Path, q = Q, headers = [{'Authorization', Auth}],
             raw_path = URI, length = byte_size(Data), data = Data, host = ?HOST,
             ip = {{127, 0, 0, 1}, 1}}.

call(Server, Method, Path, Q, Body) ->
    case mod_matrix_gw:process(Path, req(Server, Method, Path, Q, Body)) of
        %% a status ejabberd_http has no phrase of its own for brings one
        {Code, <<_, _/binary>>, _, <<"{", _/binary>> = B} -> {Code, misc:json_decode(B)};
        {Code, _, <<"{", _/binary>> = B} -> {Code, misc:json_decode(B)};
        {Code, _, B} -> {Code, B}
    end.

version() -> mod_matrix_gw_room:binary_to_room_version(<<"9">>).

%% An event of Server's, hashed and signed: {EventID, JSON}.
event(Server, Fields) ->
    V = version(),
    JSON0 = Fields#{<<"origin">> => name(Server)},
    JSON1 = JSON0#{<<"hashes">> => #{<<"sha256">> => b64(mod_matrix_gw:content_hash(JSON0))}},
    Pruned = maps:without([<<"age_ts">>, <<"unsigned">>], mod_matrix_gw:prune_event(JSON1, V)),
    JSON = JSON1#{<<"signatures">> => maps:get(<<"signatures">>, sign(Server, Pruned))},
    {mod_matrix_gw:get_event_id(JSON, V), JSON}.

%% The room: ann's, bob invited and joined, kept in the store and brought
%% back; its events' ids by name in the persistent term.
room(Far) ->
    Own = own(),
    Steps = [{create, Own, <<"m.room.create">>, <<>>, ?ANN, #{<<"creator">> => ?ANN, <<"room_version">> => <<"9">>}},
             {ann, Own, <<"m.room.member">>, ?ANN, ?ANN, #{<<"membership">> => <<"join">>}},
             {pl, Own, <<"m.room.power_levels">>, <<>>, ?ANN, #{<<"users">> => #{?ANN => 100}}},
             {jr, Own, <<"m.room.join_rules">>, <<>>, ?ANN, #{<<"join_rule">> => <<"invite">>}},
             {inv, Own, <<"m.room.member">>, ?BOB, ?ANN, #{<<"membership">> => <<"invite">>, <<"is_direct">> => true}},
             {bob, Far, <<"m.room.member">>, ?BOB, ?BOB, #{<<"membership">> => <<"join">>}}],
    {_, _, _, Events} =
        lists:foldl(
          fun({Tag, Server, Type, Key, Sender, Content}, {Prev, State, N, Acc}) ->
                  {ID, JSON} = event(Server, #{<<"type">> => Type, <<"state_key">> => Key,
                                               <<"content">> => Content, <<"sender">> => Sender,
                                               <<"room_id">> => ?ROOM,
                                               <<"origin_server_ts">> => 1700000000000 + N,
                                               <<"depth">> => N + 1, <<"prev_events">> => Prev,
                                               <<"auth_events">> => maps:values(State)}),
                  State2 = State#{{Type, Key} => ID},
                  persistent_term:put({?MODULE, id, Tag}, ID),
                  {[ID], State2, N + 1, [{ID, JSON, State2} | Acc]}
          end, {[], #{}, 0, []}, Steps),
    [{Last, _, _} | _] = Events,
    ok = mod_matrix_gw_store:save_meta(?ROOM, <<"9">>, {direct, {<<"ann">>, ?HOST}, ?BOB, established}, [Last]),
    ok = mod_matrix_gw_store:save_events(?ROOM, Events, [Last]),
    mod_matrix_gw_room:restore_rooms(?HOST),
    {ok, _} = mod_matrix_gw_room:get_room_pid(?HOST, ?ROOM),
    ok.

id(Tag) -> persistent_term:get({?MODULE, id, Tag}).

%% This server, signing with the configured key.
own() -> {?HOST, own}.

%% A message of bob's after his join.
message(Far, N, Body) ->
    event(Far, #{<<"type">> => <<"m.room.message">>, <<"sender">> => ?BOB, <<"room_id">> => ?ROOM,
                 <<"content">> => #{<<"msgtype">> => <<"m.text">>, <<"body">> => Body},
                 <<"origin_server_ts">> => 1700000001000 + N, <<"depth">> => 7,
                 <<"prev_events">> => [id(bob)],
                 <<"auth_events">> => [id(create), id(pl), id(bob)]}).

%%--------------------------------------------------------------------

rate() ->
    K = {?MODULE, erlang:unique_integer()},
    ?assert(?S2S:rate(K, 3, 60000, 2)),
    ?assert(?S2S:rate(K, 3, 60000, 1)),
    ?assertNot(?S2S:rate(K, 3, 60000, 1)),
    ?assertNot(?S2S:rate({?MODULE, x}, 3, 60000, 4)),
    ?assert(?S2S:rate({?MODULE, y}, 3, 60000, 0)),
    ?assertEqual(5, ?S2S:limit(nothing_set, 5)).

a3_content_hash() ->
    {Far, _} = servers(),
    %% an event of bob's, its content changed after it was signed: the id
    %% and the signature still verify, the hash does not
    {ID, JSON} = message(Far, 1, <<"the real words">>),
    Forged = JSON#{<<"content">> => #{<<"msgtype">> => <<"m.text">>, <<"body">> => <<"forged words">>}},
    ?assertEqual({ok, ID}, mod_matrix_gw_room:process_pdu(?HOST, <<"far.test">>, Forged)),
    {ok, Stored} = mod_matrix_gw_room:get_event(?HOST, ?ROOM, ID),
    ?assertEqual(#{}, maps:get(<<"content">>, Stored)),
    %% the genuine copy coming later changes nothing
    ?assertEqual({ok, ID}, mod_matrix_gw_room:process_pdu(?HOST, <<"far.test">>, JSON)),
    ?assertEqual({ok, Stored}, mod_matrix_gw_room:get_event(?HOST, ?ROOM, ID)),
    %% an event as signed keeps its content
    {ID2, JSON2} = message(Far, 2, <<"untouched">>),
    ?assertEqual({ok, ID2}, mod_matrix_gw_room:process_pdu(?HOST, <<"far.test">>, JSON2)),
    {ok, Stored2} = mod_matrix_gw_room:get_event(?HOST, ?ROOM, ID2),
    ?assertMatch(#{<<"body">> := <<"untouched">>}, maps:get(<<"content">>, Stored2)),
    %% and a signature that does not verify is still refused
    {_, JSON3} = message(Far, 3, <<"x">>),
    ?assertMatch({error, _}, mod_matrix_gw_room:process_pdu(
                               ?HOST, <<"far.test">>,
                               JSON3#{<<"depth">> => 8})).

s2s_rows() ->
    lists:sort(mnesia:dirty_all_keys(matrix_s2s)).

children() ->
    proplists:get_value(active, supervisor:count_children(?S2S:supervisor(?HOST))).

auth(Origin) ->
    #{<<"origin">> => Origin, <<"key">> => <<"ed25519:a">>, <<"sig">> => <<"x">>}.

check(Origin) ->
    Req = #request{method = 'GET', raw_path = <<"/_matrix/federation/v1/version">>, length = 0},
    ?S2S:check_auth(?HOST, Origin, auth(Origin), none, Req).

a4_unauthenticated() ->
    Rows = s2s_rows(),
    Children = children(),
    %% not a server name: refused before anything
    [?assertNot(check(O)) || O <- [<<"bad name">>, <<"evil.example/x">>, <<"a:b:c">>]],
    ?assertEqual(Rows, s2s_rows()),
    %% a new budget of two servers this minute
    ets:delete(matrix_gw_rate, new_origins),
    persistent_term:put({?S2S, limit, new_origins}, 2),
    Origins = [<<"127.0.0.1:", (integer_to_binary(P))/binary>> || P <- [1, 2, 3, 4]],
    [?assertNot(check(O)) || O <- Origins],
    %% a connection made for a request that did not verify is stopped,
    %% and the server is not tried again for a while
    timer:sleep(500),
    ?assertEqual(Rows, s2s_rows()),
    ?assertEqual(Children, children()),
    Negative = [O || O <- Origins, ets:lookup(matrix_gw_rate, {negative, O}) /= []],
    ?assert(length(Negative) >= 2),
    ?assert(length(Negative) < 4),
    ?assertNot(check(hd(Negative))),
    timer:sleep(200),
    ?assertEqual(Rows, s2s_rows()),
    persistent_term:erase({?S2S, limit, new_origins}),
    %% a known server with a bad signature: false, its connection kept
    {Far, _} = servers(),
    ?assertNot(check(name(Far))),
    ?assert(lists:member(name(Far), s2s_rows())),
    %% and a good one verifies (our own name with our own key too)
    ?assertMatch({200, _}, call(Far, 'GET', [<<"federation">>, <<"v1">>, <<"user">>, <<"devices">>, ?ANN], [], none)),
    ?assertMatch({200, _}, call(own(), 'GET', [<<"federation">>, <<"v1">>, <<"user">>, <<"devices">>, ?ANN], [], none)),
    ?assertMatch({401, _}, call({<<"far.test">>, element(2, crypto:generate_key(eddsa, ed25519))},
                                'GET', [<<"federation">>, <<"v1">>, <<"user">>, <<"devices">>, ?ANN], [], none)).

invite(Server, RoomID, Sender, UserID, Content) ->
    invite(Server, RoomID, Sender, UserID, Content, <<"m.room.member">>).

invite(Server, RoomID, Sender, UserID, Content, Type) ->
    {ID, JSON} = event(Server, #{<<"type">> => Type, <<"state_key">> => UserID, <<"sender">> => Sender,
                                 <<"room_id">> => RoomID, <<"content">> => Content,
                                 <<"origin_server_ts">> => erlang:system_time(millisecond),
                                 <<"depth">> => 5, <<"prev_events">> => [], <<"auth_events">> => []}),
    call(Server, 'PUT', [<<"federation">>, <<"v2">>, <<"invite">>, RoomID, ID], [],
         #{<<"event">> => JSON, <<"room_version">> => <<"9">>}).

a5_invite() ->
    {Far, _} = servers(),
    Inv = #{<<"membership">> => <<"invite">>},
    Direct = Inv#{<<"is_direct">> => true},
    Rooms = mnesia:dirty_all_keys(matrix_room),
    %% a user who is not here
    ?assertMatch({404, #{<<"errcode">> := <<"M_NOT_FOUND">>}},
                 invite(Far, <<"!a:far.test">>, <<"@mallory:far.test">>, <<"@nobody:example.com">>, Direct)),
    %% not a membership invite
    ?assertMatch({400, _}, invite(Far, <<"!a:far.test">>, <<"@mallory:far.test">>, ?ANN, Direct,
                                  <<"m.room.message">>)),
    ?assertMatch({400, _}, invite(Far, <<"!a:far.test">>, <<"@mallory:far.test">>, ?ANN,
                                  #{<<"membership">> => <<"join">>, <<"is_direct">> => true})),
    %% a sender of another server
    ?assertMatch({403, _}, invite(Far, <<"!a:far.test">>, <<"@mallory:other.test">>, ?ANN, Direct)),
    %% a direct invite naming a room the gateway has (ann's with bob)
    {ok, Pid} = mod_matrix_gw_room:get_room_pid(?HOST, ?ROOM),
    ?assertMatch({403, _}, invite(Far, ?ROOM, <<"@mallory:far.test">>, ?ANN, Direct)),
    ?assertEqual([{matrix_direct, {{<<"ann">>, ?HOST}, ?BOB}, ?ROOM}],
                 mnesia:dirty_read(matrix_direct, {{<<"ann">>, ?HOST}, ?BOB})),
    ?assertEqual([], mnesia:dirty_read(matrix_direct, {{<<"ann">>, ?HOST}, <<"@mallory:far.test">>})),
    ?assert(is_process_alive(Pid)),
    ?assertMatch(#room_version{}, gen_statem:call(Pid, get_room_version)),
    ?assertEqual(Rooms, mnesia:dirty_all_keys(matrix_room)),
    %% a room invite (no direct chat) is still taken: a mediated MUC invite
    ?assertMatch({200, #{<<"event">> := _}},
                 invite(Far, <<"!b:far.test">>, <<"@mallory:far.test">>, ?ANN, Inv)),
    %% at most so many invites a minute from one server
    ets:delete(matrix_gw_rate, {invite, <<"far.test">>}),
    persistent_term:put({?S2S, limit, invites}, 2),
    Codes = [element(1, invite(Far, <<"!c:far.test">>, <<"@mallory:far.test">>, ?ANN, Inv))
             || _ <- lists:seq(1, 5)],
    persistent_term:erase({?S2S, limit, invites}),
    ?assert(lists:member(429, Codes)),
    ?assertEqual([], [C || C <- Codes, C /= 200, C /= 429]).

a5_failed_join() ->
    {Far, _} = servers(),
    RoomID = <<"!lost:far.test">>,
    Sender = <<"@mallory:far.test">>,
    ?assertMatch({200, _}, invite(Far, RoomID, Sender, <<"@cid:example.com">>,
                                  #{<<"membership">> => <<"invite">>, <<"is_direct">> => true})),
    {ok, Pid} = mod_matrix_gw_room:get_room_pid(?HOST, RoomID),
    Ref = monitor(process, Pid),
    %% far.test answers no make_join: the room's process ends
    receive {'DOWN', Ref, _, _, _} -> ok after 40000 -> error(still_there) end,
    ?assertEqual([], mnesia:dirty_read(matrix_room, RoomID)),
    ?assertEqual([], mnesia:dirty_read(matrix_direct, {{<<"cid">>, ?HOST}, Sender})).

a6_claims() ->
    {Far, _} = servers(),
    Claim = fun(Devs) ->
                    call(Far, 'POST', [<<"federation">>, <<"v1">>, <<"user">>, <<"keys">>, <<"claim">>], [],
                         #{<<"one_time_keys">> => #{?ANN => maps:from_list([{D, <<"signed_curve25519">>}
                                                                             || D <- Devs])}})
            end,
    ?assertMatch({200, #{<<"one_time_keys">> := #{?ANN := #{}}}}, Claim([<<"A">>])),
    persistent_term:put({?S2S, limit, claims}, 1),
    ?assertMatch({429, #{<<"errcode">> := <<"M_LIMIT_EXCEEDED">>}}, Claim([<<"A">>, <<"B">>])),
    persistent_term:erase({?S2S, limit, claims}).

a13_event() ->
    {Far, Other} = servers(),
    ID = id(bob),
    Event = fun(S) -> call(S, 'GET', [<<"federation">>, <<"v1">>, <<"event">>, ID], [], none) end,
    Backfill = fun(S) ->
                       Path = [<<"federation">>, <<"v1">>, <<"backfill">>, ?ROOM],
                       call(S, 'GET', Path, [{<<"limit">>, <<"5">>}, {<<"v">>, ID}], none)
               end,
    %% far.test is in the room (bob joined), other.test is not
    ?assertMatch({200, #{<<"pdus">> := [#{<<"sender">> := ?BOB}]}}, Event(Far)),
    ?assertMatch({400, _}, Event(Other)),
    {200, #{<<"pdus">> := PDUs}} = Backfill(Far),
    ?assert(length(PDUs) >= 1),
    ?assertMatch({200, #{<<"pdus">> := []}}, Backfill(Other)),
    ?assertMatch({ok, _}, mod_matrix_gw_room:get_event(?HOST, <<"far.test">>, ?ROOM, ID)),
    ?assertEqual({error, not_allowed}, mod_matrix_gw_room:get_event(?HOST, <<"other.test">>, ?ROOM, ID)),
    ?assertEqual({error, event_not_found}, mod_matrix_gw_room:get_event(?HOST, <<"far.test">>, ?ROOM, <<"$none">>)),
    ?assertEqual({error, room_not_found}, mod_matrix_gw_room:get_event(?HOST, <<"far.test">>, <<"!none:x">>, ID)).

a24_devices() ->
    {Far, _} = servers(),
    Devices = fun(U) -> call(Far, 'GET', [<<"federation">>, <<"v1">>, <<"user">>, <<"devices">>, U], [], none) end,
    %% one who is not here looks like one with no devices
    ?assertMatch({200, #{<<"devices">> := [], <<"stream_id">> := 0, <<"user_id">> := <<"@nobody:example.com">>}},
                 Devices(<<"@nobody:example.com">>)),
    ?assertMatch({200, #{<<"devices">> := []}}, Devices(?ANN)),
    ?assertMatch({404, _}, Devices(<<"@x:elsewhere.test">>)).

a4_idle() ->
    persistent_term:put({?S2S, limit, idle_ms}, 300),
    try
        {ok, Pid} = ?S2S:get_connection(?HOST, <<"127.0.0.1:7">>),
        Ref = monitor(process, Pid),
        receive {'DOWN', Ref, _, _, normal} -> ok after 5000 -> error(not_stopped) end,
        ?assertEqual([], mnesia:dirty_read(matrix_s2s, <<"127.0.0.1:7">>)),
        %% one with an EDU queued is used: it stays while the EDU waits
        {ok, Pid2} = ?S2S:get_connection(?HOST, <<"127.0.0.1:8">>),
        ok = ?S2S:queue_edu(?HOST, <<"127.0.0.1:8">>, #{<<"edu_type">> => <<"m.typing">>, <<"content">> => #{}}),
        timer:sleep(1000),
        ?assert(is_process_alive(Pid2)),
        exit(Pid2, kill)
    after
        persistent_term:erase({?S2S, limit, idle_ms})
    end.

%% AUDIT2-L L1: the stand-in server fails Fails transactions, then takes
%% them; every body it is offered goes to the test process.
edu_sender(Fails) ->
    Self = self(),
    N = atomics:new(1, []),
    persistent_term:put({?S2S, edu_sender},
                        fun(Server, Body) ->
                                I = atomics:add_get(N, 1, 1),
                                Self ! {edu_body, Server, I, Body},
                                case I =< Fails of
                                    true -> {error, timeout};
                                    false -> {{"HTTP/1.1", 200, "OK"}, [], <<"{}">>}
                                end
                        end).

edu_bodies(Acc) ->
    receive {edu_body, _, I, Body} -> edu_bodies([{I, Body} | Acc])
    after 0 -> lists:reverse(Acc)
    end.

wait_edu(I) ->
    receive {edu_body, _, I, Body} -> Body after 10000 -> error({no_try, I}) end.

types(#{<<"edus">> := EDUs}) -> [T || #{<<"edu_type">> := T} <- EDUs].

l1_edus_held() ->
    Server = <<"l1.test">>,
    persistent_term:put({?S2S, limit, edu_retry_ms}, 20),
    persistent_term:put({?S2S, limit, edu_backoff_min}, 100),
    ToDevice = #{<<"edu_type">> => <<"m.direct_to_device">>,
                 <<"content">> => #{<<"sender">> => ?ANN, <<"type">> => <<"m.room.encrypted">>,
                                    <<"message_id">> => <<"k1">>, <<"messages">> => #{}}},
    Typing = #{<<"edu_type">> => <<"m.typing">>, <<"content">> => #{}},
    try
        %% five tries fail, the held one fails once more, then it goes
        edu_sender(6),
        {ok, Conn} = ?S2S:get_connection(?HOST, Server),
        sys:suspend(Conn),
        ok = ?S2S:queue_edu(?HOST, Server, ToDevice),
        ok = ?S2S:queue_edu(?HOST, Server, Typing),
        sys:resume(Conn),
        ?assertEqual([<<"m.direct_to_device">>], types(wait_edu(1))),
        [wait_edu(I) || I <- [2, 3, 4, 5]],
        %% out of tries: held, the connection kept; the typing behind it,
        %% sent while the server is known down, fails once and is dropped
        ?assertEqual([<<"m.typing">>], types(wait_edu(6))),
        timer:sleep(20),
        ?assertMatch([_], ?S2S:held_edus(Server)),
        ?assert(is_process_alive(Conn)),
        Sent = wait_edu(7),
        ?assertEqual([<<"m.direct_to_device">>], types(Sent)),
        timer:sleep(100),
        ?assertEqual([], ?S2S:held_edus(Server)),
        ?assertEqual([], edu_bodies([])),
        %% held over a restart of the connection: the next one sends it
        edu_sender(1000),
        ok = ?S2S:queue_edu(?HOST, Server, ToDevice),
        [wait_edu(I) || I <- [1, 2, 3, 4, 5]],
        timer:sleep(50),
        ?assertMatch([_], ?S2S:held_edus(Server)),
        [{_, _, Pid}] = mnesia:dirty_read(matrix_s2s, Server),
        Ref = monitor(process, Pid),
        exit(Pid, kill),
        receive {'DOWN', Ref, _, _, _} -> ok end,
        mnesia:dirty_delete(matrix_s2s, Server),
        ?assertMatch([_], ?S2S:held_edus(Server)),
        edu_bodies([]),
        edu_sender(0),
        {ok, _} = ?S2S:get_connection(?HOST, Server),
        ?assertEqual([<<"m.direct_to_device">>], types(wait_edu(1))),
        timer:sleep(100),
        ?assertEqual([], ?S2S:held_edus(Server))
    after
        persistent_term:erase({?S2S, edu_sender}),
        persistent_term:erase({?S2S, limit, edu_retry_ms}),
        persistent_term:erase({?S2S, limit, edu_backoff_min})
    end.

%% AUDIT2-L L16: /send hands on its to-device EDUs before its PDUs, the
%% rest after them.
edu_order_test() ->
    T = fun(Type) -> #{<<"edu_type">> => Type, <<"content">> => #{}} end,
    ?assertEqual({[T(<<"m.direct_to_device">>), T(<<"m.direct_to_device">>)],
                  [T(<<"m.typing">>), T(<<"m.receipt">>), #{}]},
                 mod_matrix_gw_xmpp:edu_order([T(<<"m.typing">>), T(<<"m.direct_to_device">>),
                                               T(<<"m.receipt">>), #{}, T(<<"m.direct_to_device">>)])),
    ?assertEqual({[], []}, mod_matrix_gw_xmpp:edu_order(<<"x">>)).
