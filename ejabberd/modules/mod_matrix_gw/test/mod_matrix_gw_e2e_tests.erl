%%% The Matrix gateway fork's end-to-end keys as a translator
%%% (mod_matrix_gw_e2e, megolm-0.md §10), on an ejabberd started with PEP,
%%% mod_megolm and the gateway: a local user's devices published in her
%%% node as a device does, served to the federation (/user/devices,
%%% /user/keys/query: each signed object the same canonical JSON as
%%% published), her pool claimed through /user/keys/claim (also against the
%%% users' own iq at once: no key twice), each change of the node an EDU
%%% to the servers sharing a room with her; a Matrix user's keys as the
%%% items of her JID at the gateway, her claim, her server's device-list
%%% changes as the node's event to the local users sharing a room with her;
%%% who shares a room with whom. The federation is stood in for by a
%%% function (set_federation/1), what goes out caught by one (set_sink/1).
-module(mod_matrix_gw_e2e_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(HOST, <<"example.com">>).
-define(GW, <<"matrix.example.com">>).
-define(NS, <<"https://ns.another.im/megolm/0">>).
-define(NODE_OTK, <<"https://ns.another.im/megolm/0#otk">>).
-define(KIM, <<"@kim:example.com">>).
-define(BOB, <<"@bob:remote.test">>).
-define(BOB_JID, <<"bob%remote.test@matrix.example.com">>).
-define(SINK, mod_matrix_gw_e2e_tests_sink).
-define(FED, mod_matrix_gw_e2e_tests_fed).

-define(E2E, mod_matrix_gw_e2e).

%%--------------------------------------------------------------------
%% Keys as a device makes them
%%--------------------------------------------------------------------

keypair() ->
    crypto:generate_key(eddsa, ed25519).

b64(B) -> mod_matrix_gw:base64_encode(B).

sign(Obj, User, KeyID, Priv) ->
    Msg = mod_matrix_gw:encode_canonical_json(maps:without([<<"signatures">>, <<"unsigned">>], Obj)),
    Sig = b64(crypto:sign(eddsa, none, Msg, [Priv, ed25519])),
    Sigs = maps:get(<<"signatures">>, Obj, #{}),
    Obj#{<<"signatures">> => Sigs#{User => (maps:get(User, Sigs, #{}))#{KeyID => Sig}}}.

device_keys(User, Dev, {Pub, Priv}) ->
    sign(#{<<"user_id">> => User, <<"device_id">> => Dev,
           <<"algorithms">> => [<<"m.olm.v1.curve25519-aes-sha2">>, <<"m.megolm.v1.aes-sha2">>],
           <<"keys">> => #{<<"curve25519:", Dev/binary>> => b64(crypto:strong_rand_bytes(32)),
                           <<"ed25519:", Dev/binary>> => b64(Pub)},
           %% a field Matrix does not name, a string to escape, a number:
           %% all signed, all to cross as they are
           <<"org.example.extra">> => #{<<"s">> => <<"a\"b\\c/ü€😀\n"/utf8>>, <<"n">> => 12345678901}},
         User, <<"ed25519:", Dev/binary>>, Priv).

key_object(User, Dev, {_, Priv}, Fallback) ->
    O = #{<<"key">> => b64(crypto:strong_rand_bytes(32))},
    sign(case Fallback of true -> O#{<<"fallback">> => true}; false -> O end,
         User, <<"ed25519:", Dev/binary>>, Priv).

csk(User, Usage, Pub) ->
    #{<<"user_id">> => User, <<"usage">> => [Usage], <<"keys">> => #{<<"ed25519:", (b64(Pub))/binary>> => b64(Pub)}}.

%% The device's item as it publishes it (§2.1), the JSON texts as they go.
device_item(Dev, KeysText, FallbackText) ->
    [#xmlel{name = <<"device">>, attrs = [{<<"xmlns">>, ?NS}, {<<"id">>, Dev}],
            children = [#xmlel{name = <<"keys">>, children = [{xmlcdata, KeysText}]},
                        #xmlel{name = <<"fallback">>, children = [{xmlcdata, FallbackText}]},
                        #xmlel{name = <<"omemo">>, attrs = [{<<"device">>, <<"31415">>}, {<<"sig">>, <<"x">>}]}]}].

publish(U, Node, ItemID, Payload) ->
    {result, _} = mod_pubsub:publish_item({U, ?HOST, <<>>}, ?HOST, Node, jid:make(U, ?HOST), ItemID,
                                          Payload, [{max_items, 1000}, {access_model, open}], all),
    ok.

retract(U, Node, ItemID) ->
    {result, _} = mod_pubsub:delete_item({U, ?HOST, <<>>}, Node, jid:make(U, ?HOST), ItemID),
    ok.

%% A device of U published, with N pool keys: {DeviceKeys, KeysText, Ed}.
device(U, Dev, N) ->
    UID = mod_matrix_gw_room:local_user_id(U, ?HOST),
    Ed = keypair(),
    DK0 = device_keys(UID, Dev, Ed),
    DK = DK0#{<<"unsigned">> => #{<<"device_display_name">> => <<"Phone">>}},
    Text = misc:json_encode(DK),
    FB = misc:json_encode(#{<<"signed_curve25519:AAAAAQ">> => key_object(UID, Dev, Ed, true)}),
    publish(U, ?NS, Dev, device_item(Dev, Text, FB)),
    [begin
         KeyID = iolist_to_binary(io_lib:format("signed_curve25519:P~3..0B", [I])),
         publish(U, ?NODE_OTK, <<Dev/binary, $., KeyID/binary>>,
                 [#xmlel{name = <<"key">>, attrs = [{<<"xmlns">>, ?NS}, {<<"device">>, Dev}, {<<"id">>, KeyID}],
                         children = [{xmlcdata, misc:json_encode(key_object(UID, Dev, Ed, false))}]}]),
         timer:sleep(2)
     end || I <- lists:seq(1, N)],
    {DK, Text, Ed}.

cross_signing(U) ->
    UID = mod_matrix_gw_room:local_user_id(U, ?HOST),
    {MPub, MPriv} = keypair(),
    {SPub, _} = keypair(),
    {UPub, _} = keypair(),
    Master = csk(UID, <<"master">>, MPub),
    Self = sign(csk(UID, <<"self_signing">>, SPub), UID, <<"ed25519:", (b64(MPub))/binary>>, MPriv),
    User = sign(csk(UID, <<"user_signing">>, UPub), UID, <<"ed25519:", (b64(MPub))/binary>>, MPriv),
    publish(U, ?NS, <<"cross-signing">>,
            [#xmlel{name = <<"cross-signing">>, attrs = [{<<"xmlns">>, ?NS}],
                    children = [#xmlel{name = N, children = [{xmlcdata, misc:json_encode(O)}]}
                                || {N, O} <- [{<<"master">>, Master}, {<<"self-signing">>, Self},
                                              {<<"user-signing">>, User}]]}]),
    {Master, Self}.

canon(Obj) -> mod_matrix_gw:encode_canonical_json(Obj).

%%--------------------------------------------------------------------
%% On a server
%%--------------------------------------------------------------------

disco_test_() ->
    J = fun(U) -> #jid{luser = U, lserver = ?GW, lresource = <<>>} end,
    [?_assertEqual([?NS], ?E2E:disco_features(J(<<>>))),
     ?_assertEqual([?NS, <<?NS/binary, "#claim">>], ?E2E:disco_features(J(<<"bob%remote.test">>))),
     ?_assertEqual([], ?E2E:disco_features(J(<<"!r%remote.test">>))),
     ?_assertEqual([], ?E2E:disco_features(J(<<"#a%remote.test">>)))].

ejabberd_test_() ->
    {setup,
     fun() ->
             Holder = holder(),
             Dir = test_runner:start_ejabberd(?MODULE),
             [ok = reg(U) || U <- [<<"kim">>, <<"lee">>, <<"mia">>, <<"ned">>, <<"oli">>,
                                   <<"jürgen"/utf8>>]],
             ?E2E:set_sink(fun(X) -> ets:insert(?SINK, {erlang:unique_integer([monotonic]), X}) end),
             {Dir, Holder}
     end,
     fun({Dir, Holder}) ->
             persistent_term:erase({?E2E, sink}),
             persistent_term:erase({?E2E, federation}),
             persistent_term:erase({?E2E, remote_max}),
             exit(Holder, kill),
             test_runner:stop_ejabberd(Dir)
     end,
     fun(_) ->
             [{timeout, 60, {Name, F}}
              || {Name, F} <- [{"/user/devices and /user/keys/query from the node, as published", fun federation/0},
                               {"a local part escaped (§1.1): her id, her keys", fun escaped/0},
                               {"a change of the node: the EDUs, the stream", fun node_changes/0},
                               {"/user/keys/claim: the pool, the fallback, missing, the budget", fun keys_claim/0},
                               {"the federation's claim and the users' iq at once: no key twice", fun claim_race/0},
                               {"a Matrix user's keys as her node's items", fun remote_items/0},
                               {"remote keys: fetched, cached, stale, failed, bounded", fun remote/0},
                               {"remote keys: a failed fetch held, the local user's queries a minute", fun remote_held/0},
                               {"a Matrix user's claim", fun remote_claim/0},
                               {"the iqs to a Matrix user's JID: the refusals", fun remote_refused/0},
                               {"EDUs in: the origin, the stale copy, the node's event", fun edus_in/0},
                               {"membership: peer servers and who shares a room", fun membership/0},
                               {"a remote user newly shared: the copy stale, the event", fun newly_shared/0},
                               {"the last shared room gone: the copy stale, nobody told", fun unshared/0},
                               {"through mod_matrix_gw: disco, items, claim", fun through/0}]]
     end}.

reg(U) ->
    case ejabberd_auth:try_register(U, ?HOST, <<"secret">>) of
        ok -> ok;
        {error, exists} -> ok
    end.

%% Owns the suite's tables for the whole run.
holder() ->
    Parent = self(),
    Pid = spawn(fun() ->
                        ets:new(?SINK, [named_table, public, ordered_set]),
                        ets:new(?FED, [named_table, public, bag]),
                        Parent ! ready,
                        receive stop -> ok end
                end),
    receive ready -> Pid after 5000 -> error(no_holder) end.

%% What went out since the last call, in order.
sunk() ->
    L = [X || {_, X} <- ets:tab2list(?SINK)],
    ets:delete_all_objects(?SINK),
    L.

edus_sunk() -> [{S, E} || {edu, S, E} <- sunk()].

j(S) -> jid:decode(S).

session(Full) ->
    case get({session, Full}) of
        undefined ->
            put({session, Full}, true),
            #jid{luser = U, lserver = S, lresource = R} = j(Full),
            ejabberd_sm:open_session({erlang:timestamp(), self()}, U, S, R, 0, []);
        _ ->
            ok
    end.

%% An iq of Full's to To, its answer.
iq(Full, To, Type, El) ->
    session(Full),
    Id = p1_rand:get_string(),
    ejabberd_router:route(#iq{type = Type, id = Id, from = j(Full), to = j(To), sub_els = [El]}),
    receive
        {route, #iq{id = Id} = IQ} -> IQ
    after 15000 -> timeout
    end.

items_el(Node) ->
    #xmlel{name = <<"pubsub">>, attrs = [{<<"xmlns">>, ?NS_PUBSUB}],
           children = [#xmlel{name = <<"items">>, attrs = [{<<"node">>, Node}]}]}.

claim_el(Devs) ->
    #xmlel{name = <<"claim">>, attrs = [{<<"xmlns">>, ?NS}],
           children = [#xmlel{name = <<"key">>, attrs = [{<<"device">>, D}]} || D <- Devs]}.

%% The items of a result: [{ItemID, [{Name, JSONText}]}].
items(#iq{type = result, sub_els = [P]}) ->
    #xmlel{name = <<"items">>, children = Is} = fxml:get_subtag(P, <<"items">>),
    [{fxml:get_tag_attr_s(<<"id">>, I),
      [{N, fxml:get_tag_cdata(C)} || #xmlel{children = Cs} <- I#xmlel.children,
                                     #xmlel{name = N} = C <- Cs]}
     || #xmlel{name = <<"item">>} = I <- Is].

reason(#iq{type = error} = IQ) -> (xmpp:get_error(IQ))#stanza_error.reason;
reason(Other) -> Other.

federation() ->
    {DK, Text, _} = device(<<"kim">>, <<"KIMPHONE">>, 0),
    {DK2, _, _} = device(<<"kim">>, <<"KIMLAPTOP">>, 0),
    {Master, Self} = cross_signing(<<"kim">>),
    %% an item that is not a device's is not served
    publish(<<"kim">>, ?NS, <<"JUNK">>, [#xmlel{name = <<"device">>, attrs = [{<<"xmlns">>, ?NS}]}]),
    {200, #{<<"user_id">> := ?KIM, <<"stream_id">> := S, <<"devices">> := Ds} = UD} =
        ?E2E:user_devices(?HOST, ?KIM),
    ?assert(is_integer(S)),
    ?assertEqual([<<"KIMLAPTOP">>, <<"KIMPHONE">>], [D || #{<<"device_id">> := D} <- Ds]),
    [Phone] = [K || #{<<"device_id">> := <<"KIMPHONE">>, <<"keys">> := K} <- Ds],
    %% the signed object as published, byte for byte in canonical JSON, the
    %% device's name (unsigned) not over federation
    Published = misc:json_decode(Text),
    ?assertEqual(canon(maps:without([<<"unsigned">>], Published)), canon(Phone)),
    ?assertEqual(canon(maps:without([<<"unsigned">>], DK)), canon(Phone)),
    ?assertNot(maps:is_key(<<"unsigned">>, Phone)),
    ?assertEqual(canon(Master), canon(maps:get(<<"master_key">>, UD))),
    ?assertEqual(canon(Self), canon(maps:get(<<"self_signing_key">>, UD))),
    %% and what crossed verifies under the device's key, as Synapse checks
    #{<<"keys">> := #{<<"ed25519:KIMPHONE">> := Ed}} = Phone,
    #{<<"signatures">> := #{?KIM := #{<<"ed25519:KIMPHONE">> := Sig}}} = Phone,
    ?assert(crypto:verify(eddsa, none, canon(maps:without([<<"signatures">>, <<"unsigned">>],
                                                          misc:json_decode(misc:json_encode(Phone)))),
                          mod_matrix_gw:base64_decode(Sig), [mod_matrix_gw:base64_decode(Ed), ed25519])),
    %% /user/keys/query: all, or the devices named; no user_signing key
    {200, #{<<"device_keys">> := #{?KIM := All}, <<"master_keys">> := #{?KIM := M2},
            <<"self_signing_keys">> := #{?KIM := _}} = Q} =
        ?E2E:keys_query(?HOST, #{<<"device_keys">> => #{?KIM => []}}),
    ?assertEqual([<<"KIMLAPTOP">>, <<"KIMPHONE">>], lists:sort(maps:keys(All))),
    ?assertEqual(canon(maps:without([<<"unsigned">>], DK2)), canon(maps:get(<<"KIMLAPTOP">>, All))),
    ?assertEqual(canon(Master), canon(M2)),
    ?assertNot(maps:is_key(<<"user_signing_keys">>, Q)),
    {200, #{<<"device_keys">> := #{?KIM := One}}} =
        ?E2E:keys_query(?HOST, #{<<"device_keys">> => #{?KIM => [<<"KIMPHONE">>, 5]}}),
    ?assertEqual([<<"KIMPHONE">>], maps:keys(One)),
    %% a user of ours who is not here, and one with no devices: none
    {200, #{<<"device_keys">> := #{<<"@nobody:example.com">> := #{}, <<"@ned:example.com">> := #{}}}} =
        ?E2E:keys_query(?HOST, #{<<"device_keys">> => #{<<"@nobody:example.com">> => [],
                                                        <<"@ned:example.com">> => []}}),
    {200, #{<<"devices">> := []}} = ?E2E:user_devices(?HOST, <<"@nobody:example.com">>),
    {200, #{<<"devices">> := [], <<"stream_id">> := 0}} = ?E2E:user_devices(?HOST, <<"@ned:example.com">>),
    {404, _} = ?E2E:user_devices(?HOST, ?BOB),
    {400, _} = ?E2E:keys_query(?HOST, #{}),
    retract(<<"kim">>, ?NS, <<"JUNK">>),
    sunk().

%% A local part that is not Matrix's as it is: her id is §1.1's, her keys
%% are found under it, and the id goes back to her JID.
escaped() ->
    U = <<"jürgen"/utf8>>,
    UID = <<"@j=c3=bcrgen:example.com">>,
    ?assertEqual(UID, mod_matrix_gw_room:local_user_id(U, ?HOST)),
    ?assertEqual({ok, UID}, mod_matrix_gw_room:user_id_from_jid(jid:make(U, ?HOST), ?HOST)),
    ?assertEqual(jid:make(U, ?HOST), mod_matrix_gw_room:user_id_to_jid(UID, ?HOST)),
    %% not the form: no user here
    ?assertEqual(error, mod_matrix_gw_room:user_id_to_jid(<<"@J=C3=BCrgen:example.com">>, ?HOST)),
    ?assertEqual(error, mod_matrix_gw_room:user_id_to_jid(<<"@jürgen:example.com"/utf8>>, ?HOST)),
    device(U, <<"JDEV">>, 0),
    {200, #{<<"devices">> := [#{<<"device_id">> := <<"JDEV">>, <<"keys">> := #{<<"user_id">> := UID}}]}} =
        ?E2E:user_devices(?HOST, UID),
    sunk().

node_changes() ->
    %% lee shares a room with bob of remote.test: her changes go there
    ?E2E:membership(?HOST, <<"!nc:remote.test">>, <<"@lee:example.com">>, join),
    ?E2E:membership(?HOST, <<"!nc:remote.test">>, ?BOB, join),
    sunk(),
    {DK, _, _} = device(<<"lee">>, <<"LEEPHONE">>, 0),
    [{<<"remote.test">>, #{<<"edu_type">> := <<"m.device_list_update">>,
                           <<"content">> := #{<<"user_id">> := <<"@lee:example.com">>, <<"device_id">> := <<"LEEPHONE">>,
                                              <<"stream_id">> := S1, <<"prev_id">> := P1, <<"keys">> := K}}}] =
        edus_sunk(),
    ?assertEqual(canon(maps:without([<<"unsigned">>], DK)), canon(K)),
    %% the pool's items are none of the federation's business
    publish(<<"lee">>, ?NODE_OTK, <<"LEEPHONE.x">>, [#xmlel{name = <<"key">>, attrs = [{<<"xmlns">>, ?NS}]}]),
    ?assertEqual([], edus_sunk()),
    %% the cross-signing item: m.signing_key_update
    {Master, Self} = cross_signing(<<"lee">>),
    [{<<"remote.test">>, #{<<"edu_type">> := <<"m.signing_key_update">>,
                           <<"content">> := #{<<"user_id">> := <<"@lee:example.com">>,
                                              <<"master_key">> := M, <<"self_signing_key">> := SS} = C}}] = edus_sunk(),
    ?assertEqual({canon(Master), canon(Self)}, {canon(M), canon(SS)}),
    ?assertNot(maps:is_key(<<"user_signing_key">>, C)),
    %% retracted: deleted, the stream on; the cross-signing item's, nothing
    retract(<<"lee">>, ?NS, <<"LEEPHONE">>),
    [{<<"remote.test">>, #{<<"content">> := #{<<"device_id">> := <<"LEEPHONE">>, <<"deleted">> := true,
                                              <<"stream_id">> := S3, <<"prev_id">> := [S2]}}}] = edus_sunk(),
    ?assert(S2 > S1 andalso S3 == S2 + 1),
    ?assertEqual([S1 - 1 || S1 > 1], P1),
    retract(<<"lee">>, ?NS, <<"cross-signing">>),
    ?assertEqual([], edus_sunk()),
    %% the stream /user/devices names is the last one sent
    {200, #{<<"stream_id">> := S3}} = ?E2E:user_devices(?HOST, <<"@lee:example.com">>),
    %% a device item gone by the time the hook reads it, a cross-signing
    %% item with no self-signing key, nonsense: nothing
    ?assertEqual(ok, ?E2E:node_changed(?HOST, <<"lee">>, {published, <<"NOSUCH">>})),
    publish(<<"lee">>, ?NS, <<"cross-signing">>,
            [#xmlel{name = <<"cross-signing">>, attrs = [{<<"xmlns">>, ?NS}], children = []}]),
    ?assertEqual(ok, ?E2E:node_changed(?HOST, <<"lee">>, what)),
    ?assertEqual([], edus_sunk()),
    %% nobody shares a room with lee any more: nowhere to send
    ?E2E:membership(?HOST, <<"!nc:remote.test">>, <<"@lee:example.com">>, leave),
    device(<<"lee">>, <<"LEEOTHER">>, 0),
    ?assertEqual([], edus_sunk()),
    ?E2E:membership(?HOST, <<"!nc:remote.test">>, ?BOB, leave),
    sunk().

keys_claim() ->
    device(<<"mia">>, <<"MIAPHONE">>, 2),
    Claim = fun(Origin, Asked) -> ?E2E:keys_claim(?HOST, Origin, #{<<"one_time_keys">> => Asked}) end,
    MIA = <<"@mia:example.com">>,
    Ask = #{MIA => #{<<"MIAPHONE">> => <<"signed_curve25519">>}},
    Got = [begin
               {200, #{<<"one_time_keys">> := #{MIA := #{<<"MIAPHONE">> := K}}}} = Claim(<<"remote.test">>, Ask),
               [{KeyID, Obj}] = maps:to_list(K),
               {KeyID, maps:get(<<"fallback">>, Obj, false)}
           end || _ <- [1, 2, 3, 4]],
    %% the pool's two, oldest first, then the fallback key, again and again
    ?assertEqual([{<<"signed_curve25519:P001">>, false}, {<<"signed_curve25519:P002">>, false},
                  {<<"signed_curve25519:AAAAAQ">>, true}, {<<"signed_curve25519:AAAAAQ">>, true}], Got),
    %% another algorithm, a device not there, a user who is not here, a
    %% user of another server: nothing for them
    {200, #{<<"one_time_keys">> := OTKs}} =
        Claim(<<"remote.test">>, #{MIA => #{<<"MIAPHONE">> => <<"curve25519">>, <<"NOSUCH">> => <<"signed_curve25519">>},
                                   <<"@nobody:example.com">> => #{<<"X">> => <<"signed_curve25519">>},
                                   <<"@x:other.test">> => #{<<"X">> => <<"signed_curve25519">>},
                                   <<"bad">> => 5}),
    ?assertEqual(#{MIA => #{}, <<"@nobody:example.com">> => #{}}, OTKs),
    {400, _} = Claim(<<"remote.test">>, nope),
    {400, _} = ?E2E:keys_claim(?HOST, #{}),
    {200, _} = ?E2E:keys_claim(?HOST, #{<<"one_time_keys">> => Ask}),
    %% the origin's budget (AUDIT-A A6): past it nothing claimed, 429
    persistent_term:put({mod_matrix_gw_s2s, limit, claims}, 1),
    try
        {200, _} = Claim(<<"budget.test">>, Ask),
        {429, #{<<"errcode">> := <<"M_LIMIT_EXCEEDED">>}} = Claim(<<"budget.test">>, Ask)
    after
        persistent_term:erase({mod_matrix_gw_s2s, limit, claims})
    end,
    sunk().

claim_race() ->
    device(<<"ned">>, <<"NEDPHONE">>, 12),
    NED = <<"@ned:example.com">>,
    Self = self(),
    Fed = [spawn(fun() ->
                         {200, #{<<"one_time_keys">> := #{NED := #{<<"NEDPHONE">> := K}}}} =
                             ?E2E:keys_claim(?HOST, <<"race", (integer_to_binary(I))/binary, ".test">>,
                                             #{<<"one_time_keys">> => #{NED => #{<<"NEDPHONE">> => <<"signed_curve25519">>}}}),
                         [{KeyID, _}] = maps:to_list(K),
                         Self ! {got, KeyID}
                 end) || I <- lists:seq(1, 10)],
    IQs = [spawn(fun() ->
                         #iq{type = result, sub_els = [#xmlel{children = [Key]}]} =
                             mod_megolm:process_iq(#iq{type = get, id = <<"c">>,
                                                       from = jid:make(<<"c", (integer_to_binary(I))/binary>>, <<"xmpp.test">>, <<"r">>),
                                                       to = jid:make(<<"ned">>, ?HOST),
                                                       sub_els = [claim_el([<<"NEDPHONE">>])]}),
                         Self ! {got, fxml:get_tag_attr_s(<<"id">>, Key)}
                 end) || I <- lists:seq(1, 10)],
    Got = [receive {got, K} -> K after 10000 -> timeout end || _ <- Fed ++ IQs],
    OTKs = [K || K <- Got, K /= <<"signed_curve25519:AAAAAQ">>],
    ?assertEqual(12, length(OTKs)),
    ?assertEqual(12, length(lists:usort(OTKs))),
    ?assertEqual(8, length(Got) - length(OTKs)),
    sunk().

%% Owns the federation stand-in's answers.
fed(Res) ->
    ?E2E:set_federation(fun(Server, Path, JSON) ->
                                ets:insert(?FED, {call, {Server, Path, JSON}}),
                                case Res of
                                    F when is_function(F, 3) -> F(Server, Path, JSON);
                                    _ -> Res
                                end
                        end).

fed_calls() ->
    L = ets:lookup(?FED, call),
    ets:delete(?FED, call),
    [X || {call, X} <- L].

bob_keys() ->
    BobEd = keypair(),
    DK = device_keys(?BOB, <<"BOBDEV">>, BobEd),
    {MPub, MPriv} = keypair(),
    {SPub, _} = keypair(),
    Self = sign(csk(?BOB, <<"self_signing">>, SPub), ?BOB, <<"ed25519:", (b64(MPub))/binary>>, MPriv),
    #{<<"device_keys">> => #{?BOB => #{<<"BOBDEV">> => DK,
                                       %% an entry that names another device: dropped
                                       <<"LIAR">> => DK}},
      <<"master_keys">> => #{?BOB => csk(?BOB, <<"master">>, MPub)},
      <<"self_signing_keys">> => #{?BOB => Self}}.

remote_items() ->
    Answer = bob_keys(),
    fed({ok, Answer}),
    mod_matrix_gw_store:delete(matrix_remote_user, ?BOB),
    IQ = iq(<<"kim@example.com/phone">>, ?BOB_JID, get, items_el(?NS)),
    ?assertMatch([<<"BOBDEV">>, <<"cross-signing">>], [I || {I, _} <- items(IQ)]),
    [{_, [{<<"keys">>, KText}]}, {_, XS}] = items(IQ),
    #{<<"device_keys">> := #{?BOB := #{<<"BOBDEV">> := DK}}, <<"master_keys">> := #{?BOB := M},
      <<"self_signing_keys">> := #{?BOB := S}} = Answer,
    ?assertEqual(canon(DK), canon(misc:json_decode(KText))),
    ?assertEqual([{<<"master">>, canon(M)}, {<<"self-signing">>, canon(S)}],
                 [{N, canon(misc:json_decode(T))} || {N, T} <- XS]),
    ?assertEqual([{<<"remote.test">>, [<<"user">>, <<"keys">>, <<"query">>], #{<<"device_keys">> => #{?BOB => []}}}],
                 fed_calls()),
    %% within the hour: the copy, nobody asked; the items named picked
    IQ2 = iq(<<"kim@example.com/phone">>, ?BOB_JID, get,
             #xmlel{name = <<"pubsub">>, attrs = [{<<"xmlns">>, ?NS_PUBSUB}],
                    children = [#xmlel{name = <<"items">>, attrs = [{<<"node">>, ?NS}],
                                       children = [#xmlel{name = <<"item">>, attrs = [{<<"id">>, <<"BOBDEV">>}]}]}]}),
    ?assertMatch([{<<"BOBDEV">>, _}], items(IQ2)),
    ?assertEqual([], fed_calls()),
    %% a user with no master key and no device: no items
    fed({ok, #{<<"device_keys">> => #{}}}),
    ?assertEqual([], items(iq(<<"kim@example.com/phone">>, <<"cid%far.test@matrix.example.com">>, get, items_el(?NS)))),
    ?assertEqual([], ?E2E:remote_items(#{})),
    sunk().

remote() ->
    %% every fetch tried (a failed one not held: remote_held/0 has that)
    persistent_term:put({mod_matrix_gw_s2s, limit, keys_retry_ms}, 0),
    try remote1()
    after persistent_term:erase({mod_matrix_gw_s2s, limit, keys_retry_ms})
    end.

remote1() ->
    Answer = bob_keys(),
    fed({ok, Answer}),
    mod_matrix_gw_store:delete(matrix_remote_user, ?BOB),
    Count = fun() -> length([I || {I, _} <- items(iq(<<"kim@example.com/phone">>, ?BOB_JID, get, items_el(?NS)))]) end,
    ?assertEqual(2, Count()),
    fed_calls(),
    %% stale (an EDU said so), the server down: the copy
    ?assertEqual(ok, ?E2E:inbound_edu(?HOST, <<"remote.test">>,
                                      #{<<"edu_type">> => <<"m.device_list_update">>,
                                        <<"content">> => #{<<"user_id">> => ?BOB, <<"stream_id">> => 7}})),
    sunk(),
    fed(error),
    ?assertEqual(2, Count()),
    ?assertEqual(1, length(fed_calls())),
    [R] = mod_matrix_gw_store:read(matrix_remote_user, ?BOB),
    ?assertEqual(7, element(3, R)),
    %% a server that answers nonsense is down too; one that crashes
    fed({ok, #{<<"x">> => 1}}),
    ?assertEqual(2, Count()),
    fed(fun(_, _, _) -> error(crash) end),
    ?assertEqual(2, Count()),
    %% back: fresh again, the stream kept
    fed({ok, Answer}),
    ?assertEqual(2, Count()),
    [R2] = mod_matrix_gw_store:read(matrix_remote_user, ?BOB),
    ?assertEqual({7, false}, {element(3, R2), element(8, R2)}),
    %% never fetched and the server down: no items
    fed(error),
    ?assertEqual([], items(iq(<<"kim@example.com/phone">>, <<"dan%down.test@matrix.example.com">>, get, items_el(?NS)))),
    fed_calls(),
    %% the bound: the least recently served go first
    ?E2E:set_remote_max(3),
    try
        mod_matrix_gw_store:clear(matrix_remote_user),
        Now = erlang:system_time(millisecond),
        [begin
             timer:sleep(2),
             ?E2E:store_remote(?HOST, <<"@u", (integer_to_binary(I))/binary, ":lru.test">>, #{devices => #{}})
         end || I <- lists:seq(1, 3)],
        timer:sleep(2),
        ?assertEqual(3, mod_matrix_gw_store:count(matrix_remote_user)),
        ?assertMatch({ok, _, _}, ?E2E:remote_copy(<<"@u1:lru.test">>, Now + 100000)),
        ?E2E:store_remote(?HOST, <<"@u4:lru.test">>, #{devices => none, master => <<"no map">>}),
        ?assertEqual(3, mod_matrix_gw_store:count(matrix_remote_user)),
        ?assertMatch({ok, _, _}, ?E2E:remote_copy(<<"@u1:lru.test">>, Now)),
        ?assertEqual(error, ?E2E:remote_copy(<<"@u2:lru.test">>, Now)),
        ?assertMatch({ok, 0, #{<<"device_keys">> := #{}}}, ?E2E:remote_copy(<<"@u4:lru.test">>, Now))
    after
        ?E2E:set_remote_max(10000)
    end,
    sunk().

remote_held() ->
    K = <<"kim@example.com/phone">>,
    Eve = <<"eve%hold.test@matrix.example.com">>,
    %% a fetch that failed: asked again, by her or another user, the copy
    %% (none here) answers and nobody is asked
    fed(error),
    ?assertEqual([], items(iq(K, Eve, get, items_el(?NS)))),
    ?assertEqual(1, length(fed_calls())),
    ?assertEqual([], items(iq(K, Eve, get, items_el(?NS)))),
    ?assertEqual([], items(iq(<<"lee@example.com/pc">>, Eve, get, items_el(?NS)))),
    ?assertEqual([], fed_calls()),
    %% held for keys_retry_ms: once that is over her server is asked again
    persistent_term:put({mod_matrix_gw_s2s, limit, keys_retry_ms}, 200),
    try
        Fay = <<"fay%hold.test@matrix.example.com">>,
        ?assertEqual([], items(iq(K, Fay, get, items_el(?NS)))),
        ?assertEqual(1, length(fed_calls())),
        ?assertEqual([], items(iq(K, Fay, get, items_el(?NS)))),
        ?assertEqual([], fed_calls()),
        timer:sleep(300),
        ?assertEqual([], items(iq(K, Fay, get, items_el(?NS)))),
        ?assertEqual(1, length(fed_calls()))
    after
        persistent_term:erase({mod_matrix_gw_s2s, limit, keys_retry_ms})
    end,
    %% the local user's queries a minute (one window: not near its end)
    persistent_term:put({mod_matrix_gw_s2s, limit, local_items}, 2),
    try
        ets:delete(matrix_gw_rate, {items_local, <<"oli">>, ?HOST}),
        Left = 60000 - erlang:monotonic_time(millisecond) rem 60000,
        Left > 10000 orelse timer:sleep(Left + 10),
        O = <<"oli@example.com/phone">>,
        ?assertMatch(#iq{type = result}, iq(O, Eve, get, items_el(?NS))),
        ?assertMatch(#iq{type = result}, iq(O, Eve, get, items_el(?NS))),
        ?assertEqual('resource-constraint', reason(iq(O, Eve, get, items_el(?NS)))),
        %% another node is no query of keys; another user has her own
        ?assertEqual('item-not-found', reason(iq(O, Eve, get, items_el(<<"urn:x">>)))),
        ?assertMatch(#iq{type = result}, iq(<<"ned@example.com/phone">>, Eve, get, items_el(?NS)))
    after
        persistent_term:erase({mod_matrix_gw_s2s, limit, local_items})
    end,
    fed_calls(),
    sunk().

remote_claim() ->
    BobEd = keypair(),
    KO = key_object(?BOB, <<"BOBDEV">>, BobEd, false),
    FB = key_object(?BOB, <<"BOB2">>, BobEd, true),
    fed(fun(<<"remote.test">>, _, _) ->
                {ok, #{<<"one_time_keys">> => #{?BOB => #{<<"BOBDEV">> => #{<<"signed_curve25519:k1">> => KO},
                                                          <<"BOB2">> => #{<<"signed_curve25519:fb">> => FB},
                                                          <<"BOB3">> => #{<<"bad id">> => KO}}}}};
           (_, _, _) ->
                error
        end),
    #iq{type = result, sub_els = [#xmlel{name = <<"claim">>, children = Els}]} =
        iq(<<"kim@example.com/phone">>, ?BOB_JID, get, claim_el([<<"BOBDEV">>, <<"BOB2">>, <<"BOB3">>])),
    ?assertMatch([{<<"key">>, [{<<"device">>, <<"BOB2">>}, {<<"id">>, <<"signed_curve25519:fb">>}, {<<"fallback">>, <<"1">>}]},
                  {<<"missing">>, [{<<"device">>, <<"BOB3">>}]},
                  {<<"key">>, [{<<"device">>, <<"BOBDEV">>}, {<<"id">>, <<"signed_curve25519:k1">>}, {<<"fallback">>, <<"0">>}]}],
                 [{N, A} || #xmlel{name = N, attrs = A} <- Els]),
    [_, _, #xmlel{children = [{xmlcdata, KText}]}] = Els,
    ?assertEqual(canon(KO), canon(misc:json_decode(KText))),
    ?assertEqual([{<<"remote.test">>, [<<"user">>, <<"keys">>, <<"claim">>],
                   #{<<"one_time_keys">> => #{?BOB => #{<<"BOBDEV">> => <<"signed_curve25519">>,
                                                         <<"BOB2">> => <<"signed_curve25519">>,
                                                         <<"BOB3">> => <<"signed_curve25519">>}}}}],
                 fed_calls()),
    %% a server down: missing
    #iq{type = result, sub_els = [#xmlel{children = [#xmlel{name = <<"missing">>}]}]} =
        iq(<<"kim@example.com/phone">>, <<"carl%far.test@matrix.example.com">>, get, claim_el([<<"C">>])),
    %% the local user's keys a minute
    persistent_term:put({mod_matrix_gw_s2s, limit, local_claims}, 1),
    try
        ?assertEqual('resource-constraint',
                     reason(iq(<<"kim@example.com/phone">>, ?BOB_JID, get, claim_el([<<"BOBDEV">>, <<"BOB2">>]))))
    after
        persistent_term:erase({mod_matrix_gw_s2s, limit, local_claims})
    end,
    %% no key, too many, a key naming nothing
    ?assertEqual('bad-request', reason(iq(<<"kim@example.com/phone">>, ?BOB_JID, get, claim_el([])))),
    ?assertEqual('bad-request', reason(iq(<<"kim@example.com/phone">>, ?BOB_JID, get,
                                          claim_el([integer_to_binary(I) || I <- lists:seq(1, 21)])))),
    ?assertEqual('bad-request', reason(iq(<<"kim@example.com/phone">>, ?BOB_JID, get, claim_el([<<>>])))),
    sunk().

remote_refused() ->
    fed({ok, #{<<"device_keys">> => #{}}}),
    K = <<"kim@example.com/phone">>,
    %% another node, a publish, another namespace, no items asked
    ?assertEqual('item-not-found', reason(iq(K, ?BOB_JID, get, items_el(<<"urn:xmpp:omemo:2:devices">>)))),
    ?assertEqual('forbidden', reason(iq(K, ?BOB_JID, set, items_el(?NS)))),
    ?assertEqual('service-unavailable',
                 reason(iq(K, ?BOB_JID, get, #xmlel{name = <<"pubsub">>, attrs = [{<<"xmlns">>, <<"urn:x">>}]}))),
    ?assertEqual('service-unavailable',
                 reason(iq(K, ?BOB_JID, get, #xmlel{name = <<"claim">>, attrs = [{<<"xmlns">>, <<"urn:x">>}]}))),
    ?assertEqual('feature-not-implemented',
                 reason(iq(K, ?BOB_JID, get, #xmlel{name = <<"pubsub">>, attrs = [{<<"xmlns">>, ?NS_PUBSUB}]}))),
    %% a user of our own domain at the gateway, nonsense
    ?assertEqual('item-not-found', reason(iq(K, <<"mia%example.com@matrix.example.com">>, get, items_el(?NS)))),
    ?assertEqual('item-not-found', reason(iq(K, <<"nopercent@matrix.example.com">>, get, items_el(?NS)))),
    %% asked by someone not of this server
    session(<<"kim@example.com/phone">>),
    ?E2E:route_iq(#iq{type = get, id = <<"x">>, from = j(<<"eve@evil.test/r">>), to = j(?BOB_JID),
                      sub_els = [items_el(?NS)]}),
    %% (the error goes to evil.test, nowhere here)
    receive {route, #iq{id = <<"x">>}} -> error(answered) after 300 -> ok end,
    %% the record form, as another module may have decoded it
    ?assertMatch([], items(iq(K, ?BOB_JID, get, #pubsub{items = #ps_items{node = ?NS}}))),
    sunk().

edus_in() ->
    %% kim shares a room with bob
    ?E2E:membership(?HOST, <<"!ei:remote.test">>, ?KIM, join),
    ?E2E:membership(?HOST, <<"!ei:remote.test">>, ?BOB, join),
    Answer = bob_keys(),
    fed({ok, Answer}),
    ?E2E:store_remote(?HOST, ?BOB, #{devices => #{<<"OLDDEV">> => #{<<"user_id">> => ?BOB, <<"device_id">> => <<"OLDDEV">>}}}),
    sunk(),
    Edu = fun(Origin, Type, C) -> ?E2E:inbound_edu(?HOST, Origin, #{<<"edu_type">> => Type, <<"content">> => C}) end,
    ?assertEqual(ok, Edu(<<"remote.test">>, <<"m.device_list_update">>,
                         #{<<"user_id">> => ?BOB, <<"device_id">> => <<"B">>, <<"stream_id">> => 9})),
    %% kim gets bob's node's event: his items now, OLDDEV retracted
    [{route, #message{type = headline, from = From, to = To, sub_els = [Ev]}}] = sunk(),
    ?assertEqual({?BOB_JID, <<"kim@example.com">>}, {jid:encode(From), jid:encode(To)}),
    #xmlel{name = <<"event">>, children = [#xmlel{name = <<"items">>, attrs = [{<<"node">>, ?NS}], children = Is}]} = Ev,
    ?assertEqual([{<<"item">>, <<"BOBDEV">>}, {<<"item">>, <<"cross-signing">>}, {<<"retract">>, <<"OLDDEV">>}],
                 [{N, fxml:get_tag_attr_s(<<"id">>, I)} || #xmlel{name = N} = I <- Is]),
    %% the copy fresh now, its stream the EDU's
    [R] = mod_matrix_gw_store:read(matrix_remote_user, ?BOB),
    ?assertEqual({9, false}, {element(3, R), element(8, R)}),
    %% a signing key update: told too (within the user's events a minute)
    ?assertEqual(ok, Edu(<<"remote.test">>, <<"m.signing_key_update">>, #{<<"user_id">> => ?BOB})),
    ?assertMatch([{route, #message{}}], sunk()),
    %% past the user's events a minute: not told again
    persistent_term:put({mod_matrix_gw_s2s, limit, megolm_notify}, 0),
    try
        ?assertEqual(ok, Edu(<<"remote.test">>, <<"m.device_list_update">>, #{<<"user_id">> => ?BOB})),
        ?assertEqual([], sunk())
    after
        persistent_term:erase({mod_matrix_gw_s2s, limit, megolm_notify})
    end,
    %% the server down: nothing told
    fed(error),
    ets:delete(matrix_gw_rate, {megolm_notify, ?BOB}),
    ?assertEqual(ok, Edu(<<"remote.test">>, <<"m.device_list_update">>, #{<<"user_id">> => ?BOB})),
    ?assertEqual([], sunk()),
    %% an unknown user nobody shares a room with: nothing kept, nobody told
    ?assertEqual(ok, Edu(<<"remote.test">>, <<"m.device_list_update">>,
                         #{<<"user_id">> => <<"@zed:remote.test">>, <<"stream_id">> => 4})),
    ?assertEqual([], mod_matrix_gw_store:read(matrix_remote_user, <<"@zed:remote.test">>)),
    %% from another server than the user's: ignored
    ?assertEqual(ok, Edu(<<"evil.test">>, <<"m.device_list_update">>, #{<<"user_id">> => ?BOB, <<"stream_id">> => 1})),
    ?assertEqual([], sunk()),
    %% not ours
    ?assertEqual(pass, ?E2E:inbound_edu(?HOST, <<"remote.test">>, #{<<"edu_type">> => <<"m.typing">>,
                                                                    <<"content">> => #{}})),
    ?assertEqual(pass, ?E2E:inbound_edu(?HOST, <<"remote.test">>, #{<<"edu_type">> => <<"m.device_list_update">>,
                                                                    <<"content">> => #{}})),
    [?E2E:membership(?HOST, <<"!ei:remote.test">>, U, leave) || U <- [?KIM, ?BOB]],
    sunk().

membership() ->
    M = fun(R, U, Ms) -> ?E2E:membership(?HOST, R, U, Ms) end,
    fed(error),
    MIA = <<"@mia:example.com">>,
    ?assertEqual([], ?E2E:peer_servers(?HOST, <<"mia">>)),
    M(<<"!a:one.test">>, MIA, join),
    M(<<"!a:one.test">>, <<"@x:one.test">>, join),
    M(<<"!a:one.test">>, <<"@y:two.test">>, invite),
    M(<<"!b:one.test">>, MIA, join),
    M(<<"!b:one.test">>, <<"@y:two.test">>, join),
    M(<<"!b:one.test">>, ?KIM, join),
    ?assertEqual([<<"one.test">>, <<"two.test">>], ?E2E:peer_servers(?HOST, <<"mia">>)),
    ?assertEqual([<<"kim">>, <<"mia">>], ?E2E:room_share(?HOST, <<"@y:two.test">>)),
    ?assertEqual([<<"kim">>], ?E2E:room_share(?HOST, MIA)),
    %% y leaves one room: still in the other (a set per room, no counter)
    M(<<"!a:one.test">>, <<"@y:two.test">>, <<"leave">>),
    ?assertEqual([<<"one.test">>, <<"two.test">>], ?E2E:peer_servers(?HOST, <<"mia">>)),
    M(<<"!b:one.test">>, <<"@y:two.test">>, ban),
    ?assertEqual([<<"one.test">>], ?E2E:peer_servers(?HOST, <<"mia">>)),
    ?assertEqual([], ?E2E:room_share(?HOST, <<"@y:two.test">>)),
    %% a direct chat shares too (the rooms' own table)
    mnesia:dirty_write({matrix_direct, {{<<"mia">>, ?HOST}, <<"@d:three.test">>}, <<"!dm:example.com">>}),
    ?assertEqual([<<"one.test">>, <<"three.test">>], ?E2E:peer_servers(?HOST, <<"mia">>)),
    ?assertEqual([<<"mia">>], ?E2E:room_share(?HOST, <<"@d:three.test">>)),
    mnesia:dirty_delete(matrix_direct, {{<<"mia">>, ?HOST}, <<"@d:three.test">>}),
    %% nonsense is no member
    ?assertEqual(ok, M(undefined, MIA, join)),
    [M(R, U, leave) || R <- [<<"!a:one.test">>, <<"!b:one.test">>], U <- [MIA, ?KIM, <<"@x:one.test">>]],
    ?assertEqual([], ?E2E:peer_servers(?HOST, <<"mia">>)),
    sunk().

%% Matrix servers send m.device_list_update only to the servers already
%% sharing a room with the user: a copy taken before is stale once a room
%% is shared (the sandbox's mx2: a device made while no room was shared
%% never reached the gateway), and the local users are told.
newly_shared() ->
    M = fun(R, U, Ms) -> ?E2E:membership(?HOST, R, U, Ms) end,
    OLI = <<"@oli:example.com">>,
    ZOE = <<"@zoe:new.test">>,
    fed({ok, #{<<"device_keys">> => #{}}}),
    Stale = fun(U) -> [R] = mod_matrix_gw_store:read(matrix_remote_user, U), element(8, R) end,
    Told = fun() -> [jid:encode(T) || {route, #message{to = T}} <- sunk()] end,
    ?E2E:store_remote(?HOST, ZOE, #{devices => #{}}),
    ?assertEqual(false, Stale(ZOE)),
    sunk(),
    %% the room as a join's state brings it: zoe's row first, nobody local yet
    M(<<"!n1:new.test">>, ZOE, join),
    ?assertEqual(false, Stale(ZOE)),
    ?assertEqual([], Told()),
    %% then oli's: zoe newly shared; oli told (the copy fetched again)
    M(<<"!n1:new.test">>, OLI, join),
    ?assertEqual([<<"oli@example.com">>], Told()),
    ?assertEqual(false, Stale(ZOE)),
    %% the same state again (rows there) changes nothing
    M(<<"!n1:new.test">>, OLI, join),
    M(<<"!n1:new.test">>, ZOE, invite),
    ?assertEqual([], Told()),
    %% another room with her while one is shared: nothing
    M(<<"!n2:new.test">>, OLI, join),
    M(<<"!n2:new.test">>, ZOE, invite),
    ?assertEqual([], Told()),
    %% her invite taken up (a join on her row): told, as an EDU would
    M(<<"!n2:new.test">>, ZOE, join),
    ?assertEqual([<<"oli@example.com">>], Told()),
    %% the server down when told: the copy stays stale, nobody told
    fed(error),
    ets:delete(matrix_gw_rate, {megolm_notify, ZOE}),
    [M(R, ZOE, leave) || R <- [<<"!n1:new.test">>, <<"!n2:new.test">>]],
    ?assertEqual(true, Stale(ZOE)),
    M(<<"!n2:new.test">>, ZOE, invite),
    ?assertEqual(true, Stale(ZOE)),
    ?assertEqual([], Told()),
    %% local users' rows among themselves and nonsense: nothing
    M(<<"!n2:new.test">>, ?KIM, join),
    M(<<"!n2:new.test">>, <<"not an id">>, join),
    ?assertEqual([], Told()),
    [M(<<"!n2:new.test">>, U, leave) || U <- [ZOE, ?KIM, <<"not an id">>, OLI]],
    M(<<"!n1:new.test">>, OLI, leave),
    sunk().

%% The spec's other half: nobody here shares a room with the user any
%% more, so no EDU keeps the copy fresh.
unshared() ->
    M = fun(R, U, Ms) -> ?E2E:membership(?HOST, R, U, Ms) end,
    fed(error),
    OLI = <<"@oli:example.com">>,
    MIA = <<"@mia:example.com">>,
    ZOE = <<"@zoe:new.test">>,
    Stale = fun(U) -> [R] = mod_matrix_gw_store:read(matrix_remote_user, U), element(8, R) end,
    M(<<"!u1:new.test">>, OLI, join),
    M(<<"!u1:new.test">>, MIA, join),
    M(<<"!u1:new.test">>, ZOE, join),
    M(<<"!u2:new.test">>, MIA, join),
    M(<<"!u2:new.test">>, ZOE, join),
    ?E2E:store_remote(?HOST, ZOE, #{devices => #{}}),
    sunk(),
    M(<<"!u1:new.test">>, OLI, leave),
    ?assertEqual(false, Stale(ZOE)),
    M(<<"!u1:new.test">>, MIA, leave),
    ?assertEqual(false, Stale(ZOE)),
    M(<<"!u3:new.test">>, ZOE, leave),
    ?assertEqual(false, Stale(ZOE)),
    %% zoe leaves the last shared room (she stays in u1 with nobody local)
    M(<<"!u2:new.test">>, ZOE, leave),
    ?assertEqual(true, Stale(ZOE)),
    ?assertEqual([], sunk()),
    %% the local side going does the same
    M(<<"!u2:new.test">>, ZOE, join),
    ?E2E:store_remote(?HOST, ZOE, #{devices => #{}}),
    sunk(),
    M(<<"!u2:new.test">>, MIA, ban),
    ?assertEqual(true, Stale(ZOE)),
    ?assertEqual([], sunk()),
    %% a direct chat still shares: not stale
    M(<<"!u2:new.test">>, MIA, join),
    ?E2E:store_remote(?HOST, ZOE, #{devices => #{}}),
    mnesia:dirty_write({matrix_direct, {{<<"mia">>, ?HOST}, ZOE}, <<"!dm2:example.com">>}),
    M(<<"!u2:new.test">>, MIA, leave),
    ?assertEqual(false, Stale(ZOE)),
    mnesia:dirty_delete(matrix_direct, {{<<"mia">>, ?HOST}, ZOE}),
    [M(R, ZOE, leave) || R <- [<<"!u1:new.test">>, <<"!u2:new.test">>]],
    sunk().

through() ->
    %% the gateway's own disco#info
    #iq{type = result, sub_els = [#disco_info{features = Fs}]} =
        mod_matrix_gw:process_disco_info(#iq{type = get, id = <<"d">>, from = j(<<"kim@example.com/phone">>),
                                             to = j(?GW), sub_els = [#disco_info{node = <<>>}]}),
    ?assert(lists:member(?NS, Fs)),
    ?assertNot(lists:member(<<"https://ns.another.im/matrix-e2e/0">>, Fs)),
    ?assertNot(lists:member(<<"urn:tacky:matrix-e2e:0">>, Fs)),
    %% a Matrix user's JID, as a client asks
    session(<<"kim@example.com/phone">>),
    ejabberd_router:route(#iq{type = get, id = <<"d2">>, from = j(<<"kim@example.com/phone">>),
                              to = j(?BOB_JID), sub_els = [xmpp:encode(#disco_info{node = <<>>})]}),
    receive
        {route, #iq{id = <<"d2">>, type = result, sub_els = [El]}} ->
            #disco_info{features = UFs} = xmpp:decode(El),
            ?assert(lists:member(<<?NS/binary, "#claim">>, UFs))
    after 5000 -> error(timeout)
    end,
    %% the old device iqs are gone: no answer of theirs
    Old = #xmlel{name = <<"keys-query">>, attrs = [{<<"xmlns">>, <<"https://ns.another.im/matrix-e2e/0">>}]},
    ?assertMatch(#iq{type = error}, iq(<<"kim@example.com/phone">>, ?GW, get, Old)),
    ?assertMatch(#iq{type = error}, iq(<<"kim@example.com/phone">>, ?GW, set,
                                       #xmlel{name = <<"device">>, attrs = [{<<"xmlns">>, ?NS}]})),
    %% the server's own claim (mod_megolm) is in the server's disco#info
    {result, HFs} = ejabberd_hooks:run_fold(disco_local_features, ?HOST, empty,
                                            [j(<<"kim@example.com/phone">>), j(?HOST), <<>>, <<"en">>]),
    ?assert(lists:member(<<?NS/binary, "#claim">>, HFs)),
    sunk().
