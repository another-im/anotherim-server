%%% The Matrix gateway fork's to-device messages (mod_matrix_gw_todevice,
%%% megolm-0.md §3): <to-device/>'s parsing, the stanzas and their 40000
%%% bytes, the EDU's message id, as functions of their input; then, on an
%%% ejabberd started with the gateway, a local user's message to a Matrix
%%% user's JID as the m.direct_to_device EDU (and its refusals), and an EDU
%%% from Matrix as messages to the user's bare JID (a session of ann's that
%%% is this process), with the sharing rule, the budgets and the /send's
%%% retry. The other modules are stood in for by this one (room_share/2 of
%%% mod_matrix_gw_e2e, queue_edu/3 of mod_matrix_gw_s2s).
-module(mod_matrix_gw_todevice_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-export([queue_edu/3, room_share/2]).

-define(HOST, <<"example.com">>).
-define(GW, <<"matrix.example.com">>).
-define(NS, <<"https://ns.another.im/megolm/0">>).
-define(M, mod_matrix_gw_todevice).
-define(BOB_JID, <<"bob%remote.example@matrix.example.com">>).

%%--------------------------------------------------------------------
%% The stand-ins
%%--------------------------------------------------------------------

%% who shares a room with MXID: ann, unless the {?MODULE, shares} map says
room_share(_Host, MXID) ->
    maps:get(MXID, persistent_term:get({?MODULE, shares}, #{}), [<<"ann">>]).

queue_edu(_Host, Server, EDU) ->
    persistent_term:get({?MODULE, pid}) ! {edu, Server, EDU},
    ok.

el(Name, Attrs, Children) ->
    #xmlel{name = Name, attrs = [{<<"xmlns">>, ?NS} | Attrs], children = Children}.

to_device_el(Type, Txn, Devices) ->
    el(<<"to-device">>, [{<<"type">>, Type}, {<<"txn">>, Txn}],
       [#xmlel{name = <<"device">>, attrs = [{<<"id">>, D}], children = [{xmlcdata, J}]} || {D, J} <- Devices]).

%%--------------------------------------------------------------------
%% On their own
%%--------------------------------------------------------------------

parse_test_() ->
    P = fun(Ds) -> ?M:to_device_parse(to_device_el(<<"m.room_key">>, <<"t">>, Ds)) end,
    [?_assertEqual({ok, [{<<"D1">>, #{<<"a">> => 1}}, {<<"*">>, #{}}]},
                   P([{<<"D1">>, <<"{\"a\":1}">>}, {<<"*">>, <<"{}">>}])),
     ?_assertEqual(error, P([])),
     ?_assertEqual(error, P([{<<>>, <<"{}">>}])),
     ?_assertEqual(error, P([{binary:copy(<<"D">>, 256), <<"{}">>}])),
     ?_assertEqual(error, P([{<<"D1">>, <<"[1]">>}])),
     ?_assertEqual(error, P([{<<"D1">>, <<"not json">>}])),
     ?_assertEqual(too_large, P([{<<"D1">>, binary:copy(<<"x">>, 70000)}]))].

stanzas_test_() ->
    %% (no stringprep before the server starts: the records by hand)
    From = #jid{user = <<"bob%remote.example">>, server = ?GW, resource = <<>>,
                luser = <<"bob%remote.example">>, lserver = ?GW, lresource = <<>>},
    To = #jid{user = <<"ann">>, server = ?HOST, resource = <<>>,
              luser = <<"ann">>, lserver = ?HOST, lresource = <<>>},
    Big = fun(N) -> binary:copy(<<"x">>, N) end,
    Count = fun(Rows) -> length(?M:stanzas(From, To, <<"m.room_key">>, <<"m1">>, Rows)) end,
    [M] = ?M:stanzas(From, To, <<"m.room_key">>, <<"m1">>, [{<<"D1">>, <<"{}">>}, {<<"*">>, <<"{\"a\":1}">>}]),
    #message{type = chat, from = From, to = To, sub_els = [TD, Store]} = M,
    [?_assertEqual(<<"to-device">>, TD#xmlel.name),
     ?_assertEqual([{<<"xmlns">>, ?NS}, {<<"type">>, <<"m.room_key">>}, {<<"txn">>, <<"m1">>}], TD#xmlel.attrs),
     ?_assertEqual([#xmlel{name = <<"device">>, attrs = [{<<"id">>, <<"D1">>}], children = [{xmlcdata, <<"{}">>}]},
                    #xmlel{name = <<"device">>, attrs = [{<<"id">>, <<"*">>}], children = [{xmlcdata, <<"{\"a\":1}">>}]}],
                   TD#xmlel.children),
     ?_assertEqual(#xmlel{name = <<"store">>, attrs = [{<<"xmlns">>, <<"urn:xmpp:hints">>}]}, Store),
     %% 40000 bytes of JSON a stanza at most; a row over it alone
     ?_assertEqual(1, Count([{<<"A">>, Big(20000)}, {<<"B">>, Big(19999)}])),
     ?_assertEqual(2, Count([{<<"A">>, Big(20000)}, {<<"B">>, Big(20001)}])),
     ?_assertEqual(3, Count([{<<"A">>, Big(30000)}, {<<"B">>, Big(50000)}, {<<"C">>, Big(30000)}])),
     ?_assertEqual(0, Count([]))].

message_id_test_() ->
    A = ?M:message_id(<<"t1">>, <<"@bob:remote.example">>),
    [?_assertEqual(A, ?M:message_id(<<"t1">>, <<"@bob:remote.example">>)),
     ?_assertNotEqual(A, ?M:message_id(<<"t1">>, <<"@carl:remote.example">>)),
     ?_assertNotEqual(A, ?M:message_id(<<"t2">>, <<"@bob:remote.example">>)),
     ?_assertEqual(<<"t1.">>, binary:part(A, 0, 3)),
     ?_assertEqual(3 + 16, byte_size(A))].

%%--------------------------------------------------------------------
%% On a server
%%--------------------------------------------------------------------

ejabberd_test_() ->
    {setup,
     fun() ->
             Dir = test_runner:start_ejabberd(?MODULE),
             %% (the suites share one mnesia: ann may be there from another)
             case ejabberd_auth:try_register(<<"ann">>, ?HOST, <<"secret">>) of
                 ok -> ok;
                 {error, exists} -> ok
             end,
             persistent_term:put({?M, e2e}, ?MODULE),
             persistent_term:put({?M, s2s}, ?MODULE),
             Dir
     end,
     fun(Dir) ->
             [persistent_term:erase({?M, K}) || K <- [e2e, s2s]],
             test_runner:stop_ejabberd(Dir)
     end,
     fun(_) ->
             [{timeout, 30, {Name, fun() -> fresh(), F() end}}
              || {Name, F} <- [{"the option, accepted and ignored", fun options/0},
                               {"<to-device/> to a Matrix user: the EDU", fun outbound/0},
                               {"<to-device/>: the refusals, the txn deduplicated", fun outbound_refused/0},
                               {"m.direct_to_device from Matrix: messages to the bare JID", fun inbound/0},
                               {"a room's first key beside its first state: tried again after the PDUs",
                                fun refused_retry/0},
                               {"S6: inbound rows only for who shares a room, or wrote first", fun s6_share/0},
                               {"S6: inbound rows and bytes within the origin's and the gateway's", fun s6_budget/0},
                               {"the process", fun process/0}]]
     end}.

fresh() ->
    persistent_term:put({?MODULE, pid}, self()),
    session(<<"r1">>),
    flush().

flush() ->
    receive _ -> flush() after 0 -> ok end.

j(B) -> jid:decode(B).

session(Res) ->
    case ejabberd_sm:get_session_sid(<<"ann">>, ?HOST, Res) of
        none -> ok;
        SID -> ejabberd_sm:close_session(SID, <<"ann">>, ?HOST, Res)
    end,
    ejabberd_sm:open_session({erlang:timestamp(), self()}, <<"ann">>, ?HOST, Res, 0, []).

%% The to-device messages that reached ann, [{From, Type, Txn, [{Dev, JSON}]}].
received() ->
    receive
        {route, #message{type = chat, from = F, sub_els = [#xmlel{name = <<"to-device">>} = TD | _]}} ->
            [{jid:encode(F), fxml:get_tag_attr_s(<<"type">>, TD), fxml:get_tag_attr_s(<<"txn">>, TD),
              [{fxml:get_tag_attr_s(<<"id">>, D), fxml:get_tag_cdata(D)} || D <- TD#xmlel.children]}
             | received()];
        {route, _} ->
            received()
    after 300 ->
            []
    end.

edus() ->
    receive {edu, S, E} -> [{S, E} | edus()] after 300 -> [] end.

%% ann/r1's <to-device/> to To, through the gateway's route.
send(To, El) ->
    mod_matrix_gw:route(#message{type = chat, id = p1_rand:get_string(), from = j(<<"ann@example.com/r1">>),
                                 to = j(To), sub_els = [El, #xmlel{name = <<"store">>,
                                                                   attrs = [{<<"xmlns">>, <<"urn:xmpp:hints">>}]}]}).

error_back() ->
    receive
        {route, #message{type = error} = E} -> xmpp:get_error(E)
    after 2000 -> none
    end.

options() ->
    ?assertEqual(10000, mod_matrix_gw_opt:todevice_max(?HOST)),
    ?assertEqual(3, (mod_matrix_gw:mod_opt_type(todevice_max))(3)).

outbound() ->
    send(?BOB_JID, to_device_el(<<"m.room.encrypted">>, <<"t1">>,
                                [{<<"BOBDEV">>, <<"{\"algorithm\":\"m.olm.v1.curve25519-aes-sha2\",\"ciphertext\":{}}">>},
                                 {<<"BOB2">>, <<"{}">>}])),
    [{<<"remote.example">>, #{<<"edu_type">> := <<"m.direct_to_device">>, <<"content">> := C}}] = edus(),
    ?assertEqual(#{<<"sender">> => <<"@ann:example.com">>, <<"type">> => <<"m.room.encrypted">>,
                   <<"message_id">> => ?M:message_id(<<"t1">>, <<"@bob:remote.example">>),
                   <<"messages">> => #{<<"@bob:remote.example">> =>
                                           #{<<"BOBDEV">> => #{<<"algorithm">> => <<"m.olm.v1.curve25519-aes-sha2">>,
                                                               <<"ciphertext">> => #{}},
                                             <<"BOB2">> => #{}}}}, C),
    %% the same txn again to bob: not sent again; to carl: his own EDU
    send(?BOB_JID, to_device_el(<<"m.room.encrypted">>, <<"t1">>, [{<<"BOBDEV">>, <<"{}">>}])),
    ?assertEqual([], edus()),
    send(<<"carl%remote.example@matrix.example.com">>, to_device_el(<<"m.room.encrypted">>, <<"t1">>, [{<<"C">>, <<"{}">>}])),
    [{<<"remote.example">>, #{<<"content">> := #{<<"messages">> := #{<<"@carl:remote.example">> := _}}}}] = edus(),
    %% `*`: every device, as Matrix has it
    send(?BOB_JID, to_device_el(<<"m.room_key_request">>, <<"t2">>, [{<<"*">>, <<"{}">>}])),
    [{_, #{<<"content">> := #{<<"messages">> := #{<<"@bob:remote.example">> := #{<<"*">> := #{}}}}}}] = edus(),
    ?assertEqual(none, error_back()),
    %% a message with no <to-device/> is the rooms' (a chat message)
    ?assertEqual(pass, ?M:route_message(#message{type = chat, from = j(<<"ann@example.com/r1">>), to = j(?BOB_JID)})),
    ?assertEqual(pass, ?M:route_message(#message{type = error, from = j(<<"ann@example.com/r1">>), to = j(?BOB_JID)})).

outbound_refused() ->
    Reason = fun() -> case error_back() of #stanza_error{reason = R} -> R; none -> none end end,
    %% no type, no txn
    send(?BOB_JID, el(<<"to-device">>, [{<<"txn">>, <<"x">>}], [])),
    ?assertEqual('bad-request', Reason()),
    send(?BOB_JID, el(<<"to-device">>, [{<<"type">>, <<"m.dummy">>}], [])),
    ?assertEqual('bad-request', Reason()),
    %% no device, a content that is no object
    send(?BOB_JID, to_device_el(<<"m.dummy">>, <<"r1">>, [])),
    ?assertEqual('bad-request', Reason()),
    send(?BOB_JID, to_device_el(<<"m.dummy">>, <<"r2">>, [{<<"D">>, <<"5">>}])),
    ?assertEqual('bad-request', Reason()),
    %% over 64 KiB
    send(?BOB_JID, to_device_el(<<"m.dummy">>, <<"r3">>, [{<<"D">>, <<"{\"p\":\"", (binary:copy(<<"x">>, 66000))/binary, "\"}">>}])),
    receive
        {route, #message{type = error} = E} ->
            #stanza_error{reason = 'not-acceptable', sub_els = [#xmlel{name = <<"too-large">>}]} = xmpp:get_error(E)
    after 2000 -> error(no_error)
    end,
    %% to a user of our own domain at the gateway, to the gateway itself
    send(<<"kim%example.com@matrix.example.com">>, to_device_el(<<"m.dummy">>, <<"r4">>, [{<<"D">>, <<"{}">>}])),
    ?assertEqual('item-not-found', Reason()),
    send(<<"nopercent@matrix.example.com">>, to_device_el(<<"m.dummy">>, <<"r5">>, [{<<"D">>, <<"{}">>}])),
    ?assertEqual('item-not-found', Reason()),
    %% from another server's user
    ?assertEqual(ok, ?M:route_message(#message{type = chat, from = j(<<"eve@evil.example/x">>), to = j(?BOB_JID),
                                               sub_els = [to_device_el(<<"m.dummy">>, <<"r6">>, [{<<"D">>, <<"{}">>}])]})),
    ?assertEqual([], edus()).

inbound() ->
    EDU = fun(Sender, ID, Msgs) ->
                  #{<<"edu_type">> => <<"m.direct_to_device">>,
                    <<"content">> => #{<<"sender">> => Sender, <<"type">> => <<"m.room_key_request">>,
                                       <<"message_id">> => ID, <<"messages">> => Msgs}}
          end,
    ok = ?M:inbound_edu(?HOST, <<"remote.example">>,
                        EDU(<<"@bob:remote.example">>, <<"m1">>,
                            #{<<"@ann:example.com">> => #{<<"*">> => #{<<"a">> => 1}, <<"DEV1">> => #{}},
                              <<"@nobody:example.com">> => #{<<"*">> => #{}},
                              <<"@Ann:example.com">> => #{<<"*">> => #{}},
                              <<"@x:elsewhere.example">> => #{<<"X">> => #{}},
                              <<"@ann:example.com/bad">> => 5})),
    %% one stanza from bob's JID, the devices as named (no device known here)
    ?assertEqual([{?BOB_JID, <<"m.room_key_request">>, <<"m1">>, [{<<"*">>, <<"{\"a\":1}">>}, {<<"DEV1">>, <<"{}">>}]}],
                 received()),
    %% the same message id again from that server: once
    ok = ?M:inbound_edu(?HOST, <<"remote.example">>,
                        EDU(<<"@bob:remote.example">>, <<"m1">>, #{<<"@ann:example.com">> => #{<<"*">> => #{}}})),
    ?assertEqual([], received()),
    %% a content that is no object, a device id that is none
    ok = ?M:inbound_edu(?HOST, <<"remote.example">>,
                        EDU(<<"@bob:remote.example">>, <<"m2">>,
                            #{<<"@ann:example.com">> => #{<<"DEV2">> => #{}, <<"DEV1">> => <<"no">>, <<>> => #{}}})),
    ?assertMatch([{_, _, <<"m2">>, [{<<"DEV2">>, <<"{}">>}]}], received()),
    %% nothing left: no stanza
    ok = ?M:inbound_edu(?HOST, <<"remote.example">>,
                        EDU(<<"@bob:remote.example">>, <<"m2b">>, #{<<"@ann:example.com">> => #{<<"DEV1">> => 1}})),
    ?assertEqual([], received()),
    %% a sender of another server than the transaction's: dropped
    ok = ?M:inbound_edu(?HOST, <<"remote.example">>,
                        EDU(<<"@eve:evil.example">>, <<"m3">>, #{<<"@ann:example.com">> => #{<<"*">> => #{}}})),
    ?assertEqual([], received()),
    %% the seam's arity two: not checked; no message id: no dedup
    ok = ?M:inbound_edu(?HOST, EDU(<<"@eve:evil.example">>, 7, #{<<"@ann:example.com">> => #{<<"DEV2">> => #{}}})),
    ok = ?M:inbound_edu(?HOST, EDU(<<"@eve:evil.example">>, 7, #{<<"@ann:example.com">> => #{<<"DEV2">> => #{}}})),
    ?assertEqual(2, length(received())),
    %% malformed
    ok = ?M:inbound_edu(?HOST, <<"remote.example">>, #{<<"content">> => #{}}),
    %% many devices: more stanzas, 40000 bytes of JSON each at most
    Pad = #{<<"p">> => binary:copy(<<"x">>, 15000)},
    ok = ?M:inbound_edu(?HOST, <<"remote.example">>,
                        EDU(<<"@bob:remote.example">>, <<"m4">>,
                            #{<<"@ann:example.com">> => maps:from_list([{<<"D", I>>, Pad} || I <- "12345"])})),
    Got = received(),
    ?assertEqual(3, length(Got)),
    ?assertEqual(5, length(lists:append([Ds || {_, _, _, Ds} <- Got]))).

%% A /send whose key comes before the PDUs that make ann share the room
%% with bob (MG-DV's find): kept while the /send collects, delivered by the
%% retry once the share is there; a stranger's still go nowhere, and with
%% no collecting there is nothing to retry.
refused_retry() ->
    EDU = fun(Sender, ID) ->
                  #{<<"edu_type">> => <<"m.direct_to_device">>,
                    <<"content">> => #{<<"sender">> => Sender, <<"type">> => <<"m.room_key">>,
                                       <<"message_id">> => ID,
                                       <<"messages">> => #{<<"@ann:example.com">> => #{<<"*">> => #{<<"k">> => 1}}}}}
          end,
    persistent_term:put({?MODULE, shares}, #{<<"@rob:remote.example">> => [],
                                             <<"@eve:remote.example">> => []}),
    try
        ok = ?M:collect_refused(),
        ok = ?M:inbound_edu(?HOST, <<"remote.example">>, EDU(<<"@rob:remote.example">>, <<"r1">>)),
        ok = ?M:inbound_edu(?HOST, <<"remote.example">>, EDU(<<"@eve:remote.example">>, <<"r2">>)),
        ?assertEqual([], received()),
        %% the PDUs: bob's room now shared with ann, eve's not
        persistent_term:put({?MODULE, shares}, #{<<"@rob:remote.example">> => [<<"ann">>],
                                                 <<"@eve:remote.example">> => []}),
        ok = ?M:retry_refused(),
        ?assertMatch([{<<"rob%remote.example@matrix.example.com">>, <<"m.room_key">>, <<"r1">>, _}], received()),
        %% retried once: nothing kept after it
        ok = ?M:retry_refused(),
        ?assertEqual([], received()),
        %% no /send collecting (an EDU outside one): dropped, no retry
        persistent_term:put({?MODULE, shares}, #{<<"@rob:remote.example">> => []}),
        ok = ?M:inbound_edu(?HOST, <<"remote.example">>, EDU(<<"@rob:remote.example">>, <<"r3">>)),
        persistent_term:put({?MODULE, shares}, #{<<"@rob:remote.example">> => [<<"ann">>]}),
        ok = ?M:retry_refused(),
        ?assertEqual([], received())
    after
        persistent_term:erase({?MODULE, shares})
    end.

s6_share() ->
    persistent_term:put({?MODULE, shares}, #{<<"@zed:far.example">> => []}),
    EDU = fun(ID) ->
                  #{<<"edu_type">> => <<"m.direct_to_device">>,
                    <<"content">> => #{<<"sender">> => <<"@zed:far.example">>, <<"type">> => <<"m.key.verification.request">>,
                                       <<"message_id">> => ID,
                                       <<"messages">> => #{<<"@ann:example.com">> => #{<<"*">> => #{<<"a">> => 1}}}}}
          end,
    try
        ok = ?M:inbound_edu(?HOST, <<"far.example">>, EDU(<<"s6-1">>)),
        ?assertEqual([], received()),
        %% ann writes to zed first: zed may answer
        send(<<"zed%far.example@matrix.example.com">>,
             to_device_el(<<"m.key.verification.request">>, <<"s6-txn">>, [{<<"Z1">>, <<"{\"x\":1}">>}])),
        ?assertEqual(1, length(edus())),
        ok = ?M:inbound_edu(?HOST, <<"far.example">>, EDU(<<"s6-2">>)),
        ?assertEqual(1, length(received()))
    after
        persistent_term:erase({?MODULE, shares}),
        ets:delete(?M:mem(?HOST), {peer, <<"ann">>, <<"@zed:far.example">>})
    end.

%% AUDIT2 S6/S7: rows and bytes a minute per origin and in all; a row over
%% 64 KiB dropped.
s6_budget() ->
    EDU = fun(ID, Devs) ->
                  #{<<"edu_type">> => <<"m.direct_to_device">>,
                    <<"content">> => #{<<"sender">> => <<"@bob:rows.example">>, <<"type">> => <<"m.dummy">>,
                                       <<"message_id">> => ID,
                                       <<"messages">> => #{<<"@ann:example.com">> => Devs}}}
          end,
    Two = fun(C) -> #{<<"DEV1">> => C, <<"DEV2">> => C} end,
    Limit = fun(Name, V) -> persistent_term:put({mod_matrix_gw_s2s, limit, Name}, V) end,
    Rate = fun(K) -> ets:delete(matrix_gw_rate, K) end,
    [Rate(K) || K <- [{todevice_rows, <<"rows.example">>}, {todevice_bytes, <<"rows.example">>},
                      todevice_rows_all, todevice_bytes_all]],
    Rows = fun() -> length(lists:append([Ds || {_, _, _, Ds} <- received()])) end,
    try
        %% three rows a minute: the first EDU (two rows) in, the second
        %% (two more) dropped whole
        Limit(todevice_rows, 3),
        ok = ?M:inbound_edu(?HOST, <<"rows.example">>, EDU(<<"b1">>, Two(#{}))),
        ok = ?M:inbound_edu(?HOST, <<"rows.example">>, EDU(<<"b2">>, Two(#{}))),
        ?assertEqual(2, Rows()),
        persistent_term:erase({mod_matrix_gw_s2s, limit, todevice_rows}),
        %% bytes: 2 x 30 bytes within 100, then over
        Limit(todevice_bytes, 100),
        Pad = #{<<"p">> => binary:copy(<<"x">>, 22)},
        ok = ?M:inbound_edu(?HOST, <<"rows.example">>, EDU(<<"b3">>, Two(Pad))),
        ok = ?M:inbound_edu(?HOST, <<"rows.example">>, EDU(<<"b4">>, Two(Pad))),
        ?assertEqual(2, Rows()),
        persistent_term:erase({mod_matrix_gw_s2s, limit, todevice_bytes}),
        %% the gateway's rows, whatever the origin
        Limit(todevice_rows_all, 1),
        Rate(todevice_rows_all),
        ok = ?M:inbound_edu(?HOST, <<"rows.example">>, EDU(<<"b5">>, Two(#{}))),
        ?assertEqual(0, Rows()),
        persistent_term:erase({mod_matrix_gw_s2s, limit, todevice_rows_all}),
        Rate(todevice_rows_all),
        %% a row over 64 KiB: dropped, the other kept
        Big = #{<<"p">> => binary:copy(<<"x">>, 70000)},
        ok = ?M:inbound_edu(?HOST, <<"rows.example">>, EDU(<<"b6">>, #{<<"DEV1">> => Big, <<"DEV2">> => #{}})),
        ?assertMatch([{_, _, <<"b6">>, [{<<"DEV2">>, _}]}], received())
    after
        [persistent_term:erase({mod_matrix_gw_s2s, limit, N})
         || N <- [todevice_rows, todevice_bytes, todevice_rows_all]]
    end.

process() ->
    Proc = ?M:procname(?HOST),
    ?assertEqual({error, badarg}, gen_server:call(Proc, what)),
    gen_server:cast(Proc, what),
    Proc ! what,
    %% a purge drops the old txns and peers, keeps the new
    Now = erlang:system_time(millisecond),
    ets:insert(?M:mem(?HOST), [{old_txn, Now - 400000, txn}, {new_txn, Now, txn},
                               {old_peer, Now - 90000000, peer}]),
    Proc ! purge,
    timer:sleep(100),
    ?assertEqual([], ets:lookup(?M:mem(?HOST), old_txn)),
    ?assertEqual([], ets:lookup(?M:mem(?HOST), old_peer)),
    ?assertMatch([_], ets:lookup(?M:mem(?HOST), new_txn)),
    ?assert(?M:seen(?HOST, {txn, x}, true) == false andalso ?M:seen(?HOST, {txn, x}, false)),
    ?assertEqual(ok, ?M:terminate(normal, #{})),
    ?assertEqual({ok, #{}}, ?M:code_change(old, #{}, x)).
