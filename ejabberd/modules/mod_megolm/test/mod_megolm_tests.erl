%%% mod_megolm: the rules of megolm-0.md §1 as functions of their input
%%% (the user id's escaping, the A-label, the device id), the PEP items as
%%% the module reads them; then, on an ejabberd started with PEP and the
%%% module, the claim (§4.1) of keys a device published: the pool item
%%% retracted, the fallback key, <missing/>, concurrent claimers each
%%% getting a key of their own, the rate limits, the disco features and the
%%% hook a node's change runs.
-module(mod_megolm_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("pubsub.hrl").

-export([node_changed/3]).

-define(HOST, <<"example.com">>).
-define(NS, <<"https://ns.another.im/megolm/0">>).
-define(NODE_OTK, <<"https://ns.another.im/megolm/0#otk">>).
-define(M, mod_megolm).

%%--------------------------------------------------------------------
%% §1.1
%%--------------------------------------------------------------------

enc_test_() ->
    E = fun ?M:enc/1,
    [?_assertEqual(<<"ann">>, E(<<"ann">>)),
     ?_assertEqual(<<"a.b_c-d/e+f09">>, E(<<"a.b_c-d/e+f09">>)),
     %% "=" itself is escaped, so the form is injective
     ?_assertEqual(<<"a=3db">>, E(<<"a=b">>)),
     ?_assertEqual(<<"=20=21=23=25=3a=40">>, E(<<" !#%:@">>)),
     %% UTF-8 bytes, lower-case hex
     ?_assertEqual(<<"j=c3=bcrgen">>, E(<<"jürgen"/utf8>>)),
     ?_assertEqual(<<"=e4=bd=a0=e5=a5=bd">>, E(<<"你好"/utf8>>)),
     %% a capital never comes from a prepared JID; were it there, escaped
     ?_assertEqual(<<"=41">>, E(<<"A">>)),
     ?_assertEqual(<<>>, E(<<>>))].

dec_test_() ->
    D = fun ?M:dec/1,
    [?_assertEqual({ok, <<"ann">>}, D(<<"ann">>)),
     ?_assertEqual({ok, <<"a=b">>}, D(<<"a=3db">>)),
     ?_assertEqual({ok, <<"jürgen"/utf8>>}, D(<<"j=c3=bcrgen">>)),
     %% only the very form enc/1 writes
     ?_assertEqual(error, D(<<"=61">>)),
     ?_assertEqual(error, D(<<"=C3=BC">>)),
     ?_assertEqual(error, D(<<"Ann">>)),
     ?_assertEqual(error, D(<<"a b">>)),
     ?_assertEqual(error, D(<<"a=6">>)),
     ?_assertEqual(error, D(<<"a=">>)),
     ?_assertEqual(error, D(<<"a=zz">>)),
     ?_assertEqual({ok, <<"_x">>}, D(<<"_x">>)),
     %% the round trip of every byte
     ?_assertEqual({ok, list_to_binary(lists:seq(0, 255))}, D(?M:enc(list_to_binary(lists:seq(0, 255)))))].

ace_test_() ->
    A = fun ?M:ace/1,
    [?_assertEqual({ok, <<"example.org">>}, A(<<"example.org">>)),
     ?_assertEqual({ok, <<"xn--bcher-kva.example">>}, A(<<"bücher.example"/utf8>>)),
     ?_assertEqual({ok, <<"xn--mnchen-3ya.de">>}, A(<<"münchen.de"/utf8>>)),
     %% RFC 3492 §7.1's samples (A: Arabic, J: Japanese) and a mixed label
     ?_assertEqual("egbpdaj6bu4bxfgehfvwxn", ?M:punycode([16#0644, 16#064A, 16#0647, 16#0645, 16#0627,
                                                         16#0628, 16#062A, 16#0643, 16#0644, 16#0645,
                                                         16#0648, 16#0634, 16#0639, 16#0631, 16#0628,
                                                         16#064A, 16#061F])),
     ?_assertEqual("3B-ww4c5e180e575a65lsy2b", ?M:punycode([16#0033, 16#5E74, 16#0042, 16#7D44, 16#91D1,
                                                          16#516B, 16#5148, 16#751F])),
     %% the same as the release's idna library
     [?_assertEqual({ok, list_to_binary(idna:utf8_to_ascii(binary_to_list(D)))}, A(D))
      || D <- [<<"παράδειγμα.δοκιμή"/utf8>>, <<"пример.рф"/utf8>>, <<"例え.テスト"/utf8>>,
               <<"straße.example"/utf8>>]],
     ?_assertEqual(error, A(<<"127.0.0.1">>)),
     ?_assertEqual(error, A(<<"[::1]">>)),
     ?_assertEqual(error, A(<<"::1">>)),
     ?_assertEqual(error, A(<<"example.org:8448">>)),
     ?_assertEqual(error, A(<<>>))].

user_id_test_() ->
    U = fun ?M:user_id/2,
    [?_assertEqual({ok, <<"@ann:example.org">>}, U(<<"ann">>, <<"example.org">>)),
     ?_assertEqual({ok, <<"@j=c3=bcrgen:xn--bcher-kva.example">>}, U(<<"jürgen"/utf8>>, <<"bücher.example"/utf8>>)),
     ?_assertEqual(error, U(<<"ann">>, <<"192.0.2.7">>)),
     %% 255 bytes at most
     ?_assertMatch({ok, _}, U(binary:copy(<<"a">>, 255 - 13), <<"example.org">>)),
     ?_assertEqual(error, U(binary:copy(<<"a">>, 256 - 13), <<"example.org">>)),
     ?_assertEqual(error, U(binary:copy(<<"ü"/utf8>>, 50), <<"example.org">>))].

%%--------------------------------------------------------------------
%% §1.2
%%--------------------------------------------------------------------

device_id_test_() ->
    Ed = list_to_binary(lists:seq(1, 32)),
    ID = ?M:device_id(<<"ann@example.org">>, <<"phone">>, Ed),
    [?_assertEqual(16, byte_size(ID)),
     ?_assert(lists:all(fun(C) -> (C >= $A andalso C =< $Z) orelse (C >= $2 andalso C =< $7) end,
                        binary_to_list(ID))),
     %% the vector for the supervisor's implementation
     ?_assertEqual(base32_ref(crypto:hash(sha256, [<<"another.im megolm 0 device">>, 0,
                                                    <<"ann@example.org">>, 0, <<"phone">>, 0, Ed])), ID),
     ?_assertNotEqual(ID, ?M:device_id(<<"ann@example.org">>, <<"laptop">>, Ed)),
     ?_assertNotEqual(ID, ?M:device_id(<<"bob@example.org">>, <<"phone">>, Ed)),
     ?_assertNotEqual(ID, ?M:device_id(<<"ann@example.org">>, <<"phone">>, binary:copy(<<0>>, 32))),
     %% RFC 4648 §10: "fooba" is MZXW6YTB
     ?_assertEqual(<<"MZXW6YTBMZXW6YTB">>, ?M:base32_80(<<"foobafooba">>)),
     ?_assertEqual(<<"AAAAAAAAAAAAAAAA">>, ?M:base32_80(<<0:80>>)),
     ?_assertEqual(<<"7777777777777777">>, ?M:base32_80(<<-1:80>>))].

%% base32 by the table, independent of the module's
base32_ref(<<B:10/binary, _/binary>>) ->
    Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567",
    list_to_binary([lists:nth(X + 1, Alphabet) || <<X:5>> <= B]).

%%--------------------------------------------------------------------
%% §2: the items
%%--------------------------------------------------------------------

keypair() -> crypto:generate_key(eddsa, ed25519).

b64(B) -> base64:encode(B, #{padding => false}).

%% A device item's payload as a device publishes it; Ed25519 public key Pub.
device_payload(UserID, Dev, Pub) ->
    device_payload(UserID, Dev, Pub, fallback_json()).

device_payload(UserID, Dev, Pub, Fallback) ->
    Keys = #{<<"algorithms">> => [<<"m.olm.v1.curve25519-aes-sha2">>, <<"m.megolm.v1.aes-sha2">>],
             <<"device_id">> => Dev, <<"user_id">> => UserID,
             <<"keys">> => #{<<"curve25519:", Dev/binary>> => b64(crypto:strong_rand_bytes(32)),
                             <<"ed25519:", Dev/binary>> => b64(Pub)},
             <<"signatures">> => #{UserID => #{<<"ed25519:", Dev/binary>> => b64(crypto:strong_rand_bytes(64))}}},
    [#xmlel{name = <<"device">>, attrs = [{<<"xmlns">>, ?NS}, {<<"id">>, Dev}],
            children = [#xmlel{name = <<"keys">>, children = [{xmlcdata, misc:json_encode(Keys)}]}] ++
                [#xmlel{name = <<"fallback">>, children = [{xmlcdata, Fallback}]} || Fallback /= none] ++
                [#xmlel{name = <<"omemo">>, attrs = [{<<"device">>, <<"31415">>}]}]}].

fallback_json() ->
    misc:json_encode(#{<<"signed_curve25519:AAAAAQ">> =>
                           #{<<"key">> => b64(crypto:strong_rand_bytes(32)), <<"fallback">> => true,
                             <<"signatures">> => #{}}}).

key_payload(Dev, KeyID, Text) ->
    [#xmlel{name = <<"key">>, attrs = [{<<"xmlns">>, ?NS}, {<<"device">>, Dev}, {<<"id">>, KeyID}],
            children = [{xmlcdata, Text}]}].

parse_device_test_() ->
    {Pub, _} = keypair(),
    U = <<"@ann:example.com">>,
    P = device_payload(U, <<"DEVA">>, Pub),
    Swap = fun(Name, Text) ->
                   [#xmlel{children = Cs} = D] = P,
                   [D#xmlel{children = [case C of
                                            #xmlel{name = Name} -> C#xmlel{children = [{xmlcdata, Text}]};
                                            _ -> C
                                        end || C <- Cs]}]
           end,
    [?_assertMatch({ok, #{id := <<"DEVA">>, ed25519 := Pub,
                          fallback := {<<"signed_curve25519:AAAAAQ">>, #{<<"fallback">> := true}}}},
                   ?M:parse_device(U, <<"DEVA">>, P)),
     %% the item id, the id attribute and device_id one string
     ?_assertEqual(error, ?M:parse_device(U, <<"DEVB">>, P)),
     %% user_id the account's
     ?_assertEqual(error, ?M:parse_device(<<"@bob:example.com">>, <<"DEVA">>, P)),
     %% the Ed25519 key 32 bytes
     ?_assertEqual(error, ?M:parse_device(U, <<"DEVA">>, device_payload(U, <<"DEVA">>, <<1, 2, 3>>))),
     ?_assertEqual(error, ?M:parse_device(U, <<"DEVA">>, Swap(<<"keys">>, <<"not json">>))),
     ?_assertEqual(error, ?M:parse_device(U, <<"DEVA">>, [#xmlel{name = <<"device">>,
                                                                 attrs = [{<<"xmlns">>, <<"other">>}]}])),
     ?_assertEqual(error, ?M:parse_device(U, <<"DEVA">>, [])),
     %% no keys element
     ?_assertEqual(error, ?M:parse_device(U, <<"DEVA">>, [#xmlel{name = <<"device">>,
                                                                 attrs = [{<<"xmlns">>, ?NS},
                                                                          {<<"id">>, <<"DEVA">>}]}])),
     %% a fallback key that is none
     ?_assertMatch({ok, #{fallback := none}}, ?M:parse_device(U, <<"DEVA">>, device_payload(U, <<"DEVA">>, Pub, none))),
     ?_assertMatch({ok, #{fallback := none}}, ?M:parse_device(U, <<"DEVA">>, Swap(<<"fallback">>, <<"[1]">>))),
     ?_assertMatch({ok, #{fallback := none}}, ?M:parse_device(U, <<"DEVA">>, Swap(<<"fallback">>, <<"{">>))),
     ?_assertMatch({ok, #{fallback := none}},
                   ?M:parse_device(U, <<"DEVA">>, Swap(<<"fallback">>, misc:json_encode(#{<<"curve25519:X">> => #{<<"key">> => <<"k">>}})))),
     ?_assertMatch({ok, #{fallback := none}},
                   ?M:parse_device(U, <<"DEVA">>, Swap(<<"fallback">>, misc:json_encode(#{<<"signed_curve25519:A">> => #{<<"key">> => <<"k">>},
                                                                                         <<"signed_curve25519:B">> => #{<<"key">> => <<"k">>}}))))].

parse_cross_signing_test_() ->
    U = <<"@ann:example.com">>,
    Obj = fun(Usage) -> misc:json_encode(#{<<"user_id">> => U, <<"usage">> => [Usage], <<"keys">> => #{}}) end,
    P = [#xmlel{name = <<"cross-signing">>, attrs = [{<<"xmlns">>, ?NS}],
                children = [#xmlel{name = <<"master">>, children = [{xmlcdata, Obj(<<"master">>)}]},
                            #xmlel{name = <<"self-signing">>, children = [{xmlcdata, Obj(<<"self_signing">>)}]},
                            #xmlel{name = <<"user-signing">>, children = [{xmlcdata, <<"{]">>}]}]}],
    [?_assertMatch(#{master := #{<<"usage">> := [<<"master">>]},
                     self_signing := #{<<"usage">> := [<<"self_signing">>]}}, ?M:parse_cross_signing(U, P)),
     ?_assertEqual(false, maps:is_key(user_signing, ?M:parse_cross_signing(U, P))),
     ?_assertEqual(#{}, ?M:parse_cross_signing(<<"@bob:example.com">>, P)),
     ?_assertEqual(#{}, ?M:parse_cross_signing(U, []))].

parse_pool_item_test_() ->
    I = fun(ID, P) -> #pubsub_item{itemid = {ID, 1}, payload = P} end,
    K = <<"{\"key\":\"abc\",\"signatures\":{}}">>,
    [?_assertEqual({ok, <<"signed_curve25519:AAAAHg">>, K},
                   ?M:parse_pool_item(<<"DEVA">>, I(<<"DEVA.signed_curve25519:AAAAHg">>,
                                                    key_payload(<<"DEVA">>, <<"signed_curve25519:AAAAHg">>, K)))),
     ?_assertEqual({ok, <<"signed_curve25519:AAAAHg">>, K},
                   ?M:parse_pool_item(<<"DEVA">>, I(<<"DEVA.AAAAHg">>,
                                                    key_payload(<<"DEVA">>, <<"signed_curve25519:AAAAHg">>, K)))),
     %% another device's, by the id or by the payload
     ?_assertEqual(error, ?M:parse_pool_item(<<"DEVA">>, I(<<"DEVB.AAAAHg">>,
                                                          key_payload(<<"DEVA">>, <<"signed_curve25519:AAAAHg">>, K)))),
     ?_assertEqual(error, ?M:parse_pool_item(<<"DEVA">>, I(<<"DEVA.AAAAHg">>,
                                                          key_payload(<<"DEVB">>, <<"signed_curve25519:AAAAHg">>, K)))),
     ?_assertEqual(error, ?M:parse_pool_item(<<"DEV">>, I(<<"DEVA.AAAAHg">>,
                                                         key_payload(<<"DEV">>, <<"signed_curve25519:AAAAHg">>, K)))),
     %% another algorithm, no key id, no key
     ?_assertEqual(error, ?M:parse_pool_item(<<"DEVA">>, I(<<"DEVA.X">>, key_payload(<<"DEVA">>, <<"curve25519:X">>, K)))),
     ?_assertEqual(error, ?M:parse_pool_item(<<"DEVA">>, I(<<"DEVA.X">>, key_payload(<<"DEVA">>, <<"signed_curve25519:">>, K)))),
     ?_assertEqual(error, ?M:parse_pool_item(<<"DEVA">>, I(<<"DEVA.X">>, key_payload(<<"DEVA">>, <<"signed_curve25519:X">>, <<"{}">>)))),
     ?_assertEqual(error, ?M:parse_pool_item(<<"DEVA">>, I(<<"DEVA.X">>, key_payload(<<"DEVA">>, <<"signed_curve25519:X">>, <<"nope">>)))),
     ?_assertEqual(error, ?M:parse_pool_item(<<"DEVA">>, I(<<"DEVA.X">>, [])))].

%%--------------------------------------------------------------------
%% On a server
%%--------------------------------------------------------------------

server_test_() ->
    {setup,
     fun() ->
             Dir = test_runner:start_ejabberd(?MODULE),
             [ok = reg(U) || U <- [<<"mgann">>, <<"mgbob">>, <<"mgcat">>, <<"mgdan">>, <<"mgeve">>, <<"mgfay">>]],
             Dir
     end,
     fun(Dir) -> test_runner:stop_ejabberd(Dir) end,
     fun(_) ->
             [{timeout, 60, {Name, F}}
              || {Name, F} <- [{"the devices and cross-signing keys of a node", fun read/0},
                               {"a claim: the pool, oldest first, then the fallback", fun claim/0},
                               {"a claim of a device not there, of no account", fun missing/0},
                               {"the iq: answers and refusals", fun iq/0},
                               {"concurrent claimers each get a key of their own", fun concurrent/0},
                               {"the claimer's keys a minute; the account's", fun rates/0},
                               {"a device's pool keys an hour: per claimer, all claimers", fun budgets/0},
                               {"nodes not open are not read", fun not_open/0},
                               {"the account's lock not had: the fallback keys", fun lock_held/0},
                               {"the device of a session (§1.2)", fun device_of/0},
                               {"disco#info of the server and of an account", fun disco/0},
                               {"a change of the node runs megolm_node_changed", fun hook/0},
                               {"the process: purge and other calls", fun process/0}]]
     end}.

reg(U) ->
    case ejabberd_auth:try_register(U, ?HOST, <<"secret">>) of
        ok -> ok;
        {error, exists} -> ok
    end.

uid(U) -> {ok, ID} = ?M:user_id(U, ?HOST), ID.

publish(U, Node, ItemID, Payload) ->
    {result, _} = mod_pubsub:publish_item({U, ?HOST, <<>>}, ?HOST, Node, jid:make(U, ?HOST), ItemID,
                                          Payload, [{max_items, 1000}, {access_model, open}], all),
    ok.

retract(U, Node, ItemID) ->
    mod_pubsub:delete_item({U, ?HOST, <<>>}, Node, jid:make(U, ?HOST), ItemID).

%% Dev of U published with N pool keys: the pool's JSON texts, oldest first.
device(U, Dev, N) ->
    {Pub, _} = keypair(),
    publish(U, ?NS, Dev, device_payload(uid(U), Dev, Pub)),
    pool_keys(U, Dev, 1, N),
    Pub.

pool_keys(U, Dev, From, To) ->
    [begin
         KeyID = iolist_to_binary(io_lib:format("signed_curve25519:K~4..0B", [I])),
         Text = misc:json_encode(#{<<"key">> => b64(crypto:strong_rand_bytes(32)),
                                   <<"signatures">> => #{uid(U) => #{<<"ed25519:", Dev/binary>> => <<"sig">>}}}),
         publish(U, ?NODE_OTK, <<Dev/binary, $., KeyID/binary>>, key_payload(Dev, KeyID, Text)),
         timer:sleep(2),
         {KeyID, Text}
     end || I <- lists:seq(From, To)].

claimer(N) -> {{N, <<"claimer.test">>, <<>>}, <<"claimer.test">>}.

read() ->
    Pub = device(<<"mgann">>, <<"ANNPHONE">>, 0),
    %% an item that is not a device's, and one of another user id
    publish(<<"mgann">>, ?NS, <<"JUNK">>, [#xmlel{name = <<"device">>, attrs = [{<<"xmlns">>, ?NS}]}]),
    {Other, _} = keypair(),
    publish(<<"mgann">>, ?NS, <<"FOREIGN">>, device_payload(<<"@bob:example.com">>, <<"FOREIGN">>, Other)),
    XS = misc:json_encode(#{<<"user_id">> => uid(<<"mgann">>), <<"usage">> => [<<"master">>],
                            <<"keys">> => #{}}),
    publish(<<"mgann">>, ?NS, <<"cross-signing">>,
            [#xmlel{name = <<"cross-signing">>, attrs = [{<<"xmlns">>, ?NS}],
                    children = [#xmlel{name = <<"master">>, children = [{xmlcdata, XS}]}]}]),
    ?assertMatch([#{id := <<"ANNPHONE">>, ed25519 := Pub}], ?M:devices(?HOST, <<"mgann">>)),
    ?assertMatch({ok, #{id := <<"ANNPHONE">>}}, ?M:device(?HOST, <<"mgann">>, <<"ANNPHONE">>)),
    ?assertEqual(none, ?M:device(?HOST, <<"mgann">>, <<"FOREIGN">>)),
    ?assertMatch(#{master := #{<<"usage">> := [<<"master">>]}}, ?M:cross_signing(?HOST, <<"mgann">>)),
    %% an account with no node, or none at all
    ?assertEqual([], ?M:devices(?HOST, <<"mgdan">>)),
    ?assertEqual(#{}, ?M:cross_signing(?HOST, <<"mgdan">>)),
    ?assertEqual([], ?M:devices(?HOST, <<"nobody">>)),
    ?assertEqual([], ?M:devices(<<"192.0.2.1">>, <<"mgann">>)),
    ?assertEqual(#{}, ?M:cross_signing(<<"192.0.2.1">>, <<"mgann">>)).

claim() ->
    device(<<"mgbob">>, <<"BOBPHONE">>, 0),
    Keys = pool_keys(<<"mgbob">>, <<"BOBPHONE">>, 1, 3),
    %% another device's key in the same node is never handed out for this one
    device(<<"mgbob">>, <<"BOBLAPTOP">>, 1),
    ?assertEqual(4, length(?M:pool(?HOST, <<"mgbob">>, <<"BOBPHONE">>) ++ ?M:pool(?HOST, <<"mgbob">>, <<"BOBLAPTOP">>))),
    Got = [begin
               {ok, [{<<"BOBPHONE">>, R}]} = ?M:claim(?HOST, <<"mgbob">>, [<<"BOBPHONE">>], claimer(I)),
               R
           end || I <- [1, 2, 3, 4, 5]],
    %% the three keys, oldest first, exactly as published; then the fallback
    ?assertEqual([{key, K, T, false} || {K, T} <- Keys], lists:sublist(Got, 3)),
    [{key, <<"signed_curve25519:AAAAAQ">>, FB, true}, {key, _, FB, true}] = lists:nthtail(3, Got),
    ?assertMatch(#{<<"fallback">> := true, <<"key">> := _}, misc:json_decode(FB)),
    %% the items are gone from the pool, the laptop's is not
    ?assertEqual([], ?M:pool(?HOST, <<"mgbob">>, <<"BOBPHONE">>)),
    ?assertEqual(1, length(?M:pool(?HOST, <<"mgbob">>, <<"BOBLAPTOP">>))),
    %% a device with no fallback key and an empty pool
    {Pub, _} = keypair(),
    publish(<<"mgbob">>, ?NS, <<"BOBOLD">>, device_payload(uid(<<"mgbob">>), <<"BOBOLD">>, Pub, none)),
    ?assertEqual({ok, [{<<"BOBOLD">>, missing}]}, ?M:claim(?HOST, <<"mgbob">>, [<<"BOBOLD">>], claimer(9))).

missing() ->
    %% a pool item of a device whose own item is gone is not handed out
    device(<<"mgcat">>, <<"CATGONE">>, 2),
    {result, _} = retract(<<"mgcat">>, ?NS, <<"CATGONE">>),
    ?assertEqual({ok, [{<<"CATGONE">>, missing}]}, ?M:claim(?HOST, <<"mgcat">>, [<<"CATGONE">>], claimer(1))),
    ?assertEqual(2, length(?M:pool(?HOST, <<"mgcat">>, <<"CATGONE">>))),
    ?assertEqual({ok, [{<<"X">>, missing}]}, ?M:claim(?HOST, <<"nobody">>, [<<"X">>], claimer(1))).

iq() ->
    device(<<"mgdan">>, <<"DANPHONE">>, 1),
    [{KeyID, Text}] = [{K, T} || {_, K, T} <- ?M:pool(?HOST, <<"mgdan">>, <<"DANPHONE">>)],
    From = jid:make(<<"zed">>, <<"remote.test">>, <<"r">>),
    To = jid:make(<<"mgdan">>, ?HOST),
    Claim = fun(Keys) ->
                    #iq{type = get, id = <<"c1">>, from = From, to = To,
                        sub_els = [#xmlel{name = <<"claim">>, attrs = [{<<"xmlns">>, ?NS}],
                                          children = [#xmlel{name = <<"key">>, attrs = [{<<"device">>, D}]}
                                                      || D <- Keys]}]}
            end,
    #iq{type = result, sub_els = [#xmlel{name = <<"claim">>, children = Els}]} =
        ?M:process_iq(Claim([<<"DANPHONE">>, <<"NOSUCH">>])),
    ?assertEqual(
       [#xmlel{name = <<"key">>, attrs = [{<<"device">>, <<"DANPHONE">>}, {<<"id">>, KeyID},
                                          {<<"fallback">>, <<"0">>}],
               children = [{xmlcdata, Text}]},
        #xmlel{name = <<"missing">>, attrs = [{<<"device">>, <<"NOSUCH">>}]}], Els),
    %% now the fallback
    #iq{type = result, sub_els = [#xmlel{children = [#xmlel{name = <<"key">>} = K2]}]} =
        ?M:process_iq(Claim([<<"DANPHONE">>])),
    ?assertEqual(<<"1">>, fxml:get_tag_attr_s(<<"fallback">>, K2)),
    %% refusals: no key, too many, a key naming nothing, a set, the server's JID
    Bad = fun(IQ) -> #iq{type = error} = R = ?M:process_iq(IQ), (xmpp:get_error(R))#stanza_error.reason end,
    ?assertEqual('bad-request', Bad(Claim([]))),
    ?assertEqual('bad-request', Bad(Claim([integer_to_binary(I) || I <- lists:seq(1, 21)]))),
    ?assertEqual('bad-request', Bad(Claim([<<>>]))),
    ?assertEqual('bad-request', Bad((Claim([<<"DANPHONE">>]))#iq{type = set})),
    ?assertEqual('bad-request', Bad((Claim([<<"DANPHONE">>]))#iq{to = jid:make(?HOST)})),
    %% through the router, as a client's iq to a bare JID is
    Self = self(),
    ejabberd_router:route_iq(Claim([<<"DANPHONE">>]), fun(R) -> Self ! R end),
    receive
        #iq{type = result, sub_els = [#xmlel{name = <<"claim">>}]} -> ok;
        Other -> ?assertEqual(result, Other)
    after 5000 -> ?assert(false)
    end.

concurrent() ->
    device(<<"mgeve">>, <<"EVEPHONE">>, 10),
    Self = self(),
    Pids = [spawn(fun() ->
                          Self ! {got, ?M:claim(?HOST, <<"mgeve">>, [<<"EVEPHONE">>], claimer(100 + I))}
                  end) || I <- lists:seq(1, 25)],
    Got = [receive {got, {ok, [{_, R}]}} -> R after 10000 -> timeout end || _ <- Pids],
    OTKs = [K || {key, K, _, false} <- Got],
    FBs = [K || {key, K, _, true} <- Got],
    %% ten one-time keys, each to one claimer; the other fifteen the fallback
    ?assertEqual(10, length(OTKs)),
    ?assertEqual(10, length(lists:usort(OTKs))),
    ?assertEqual(15, length(FBs)),
    ?assertEqual([], ?M:pool(?HOST, <<"mgeve">>, <<"EVEPHONE">>)).

rates() ->
    %% the module's counter on its own
    Key = {test, erlang:unique_integer()},
    ?assert(?M:rate(?HOST, Key, 3, 2)),
    ?assert(?M:rate(?HOST, Key, 3, 1)),
    ?assertNot(?M:rate(?HOST, Key, 3, 1)),
    %% a host without the module limits nothing
    ?assert(?M:rate(<<"nowhere.test">>, Key, 0, 5)),
    %% a claimer past its 1000 keys: the fallback key (ruling D2), the pool kept
    device(<<"mgann">>, <<"ANNTAB">>, 1),
    C = claimer(5000),
    ?assert(?M:rate(?HOST, {claimer, element(1, C)}, 1000, 1000)),
    ?assertMatch({ok, [{<<"ANNTAB">>, {key, <<"signed_curve25519:AAAAAQ">>, _, true}}, {<<"NOSUCH">>, missing}]},
                 ?M:claim(?HOST, <<"mgann">>, [<<"ANNTAB">>, <<"NOSUCH">>], C)),
    ?assertEqual(1, length(?M:pool(?HOST, <<"mgann">>, <<"ANNTAB">>))),
    %% so is the iq
    From = jid:make(<<"lim">>, <<"limited.test">>, <<"r">>),
    ?assert(?M:rate(?HOST, {domain, <<"limited.test">>}, 10000, 10000)),
    #iq{type = result, sub_els = [#xmlel{children = [K]}]} =
        ?M:process_iq(#iq{type = get, from = From, to = jid:make(<<"mgann">>, ?HOST),
                          sub_els = [#xmlel{name = <<"claim">>, attrs = [{<<"xmlns">>, ?NS}],
                                            children = [#xmlel{name = <<"key">>, attrs = [{<<"device">>, <<"ANNTAB">>}]}]}]}),
    ?assertEqual(<<"1">>, fxml:get_tag_attr_s(<<"fallback">>, K)),
    ?assertEqual(1, length(?M:pool(?HOST, <<"mgann">>, <<"ANNTAB">>))),
    %% the account's one-time keys of the minute spent: the fallback
    ?assert(?M:rate(?HOST, {account, <<"mgann">>}, 1000, 1000)),
    ?assertMatch({ok, [{_, {key, _, _, true}}]}, ?M:claim(?HOST, <<"mgann">>, [<<"ANNTAB">>], claimer(5001))),
    ?assertEqual(1, length(?M:pool(?HOST, <<"mgann">>, <<"ANNTAB">>))).

%% FR13 S1: no claimer, nor all of them, empties a pool between its device's
%% connects. keys_per_claimer and keys_per_hour at their defaults (3, 25).
budgets() ->
    ?assertEqual(3, proplists:get_value(keys_per_claimer, ?M:mod_options(?HOST))),
    ?assertEqual(25, proplists:get_value(keys_per_hour, ?M:mod_options(?HOST))),
    ?assertEqual(20, proplists:get_value(keys_per_minute, ?M:mod_options(?HOST))),
    device(<<"mgfay">>, <<"FAYPHONE">>, 30),
    Kind = fun({ok, [{_, {key, _, _, false}}]}) -> pool;
              ({ok, [{_, {key, _, _, true}}]}) -> fallback
           end,
    Claim = fun(C) -> Kind(?M:claim(?HOST, <<"mgfay">>, [<<"FAYPHONE">>], C)) end,
    %% one claimer: three pool keys an hour, then the fallback
    One = claimer(9000),
    ?assertEqual([pool, pool, pool, fallback, fallback], [Claim(One) || _ <- lists:seq(1, 5)]),
    ?assertEqual(27, length(?M:pool(?HOST, <<"mgfay">>, <<"FAYPHONE">>))),
    %% all claimers: twenty-five of the device's an hour; the fallback is not counted
    ?assertEqual(lists:duplicate(22, pool) ++ [fallback, fallback],
                 [Claim(claimer(9100 + I)) || I <- lists:seq(1, 24)]),
    ?assertEqual(5, length(?M:pool(?HOST, <<"mgfay">>, <<"FAYPHONE">>))),
    %% another device of the account has its own
    device(<<"mgfay">>, <<"FAYDESK">>, 5),
    ?assertMatch({ok, [{_, {key, _, _, false}}]}, ?M:claim(?HOST, <<"mgfay">>, [<<"FAYDESK">>], One)),
    %% a remote server's accounts are one claimer: fresh local parts get nothing more
    device(<<"mgfay">>, <<"FAYTAB">>, 10),
    To = jid:make(<<"mgfay">>, ?HOST),
    IQ = fun(From) ->
                 #iq{type = result, sub_els = [#xmlel{children = [K]}]} =
                     ?M:process_iq(#iq{type = get, from = From, to = To,
                                       sub_els = [#xmlel{name = <<"claim">>, attrs = [{<<"xmlns">>, ?NS}],
                                                         children = [#xmlel{name = <<"key">>,
                                                                            attrs = [{<<"device">>, <<"FAYTAB">>}]}]}]}),
                 fxml:get_tag_attr_s(<<"fallback">>, K)
         end,
    ?assertEqual([<<"0">>, <<"0">>, <<"0">>, <<"1">>, <<"1">>],
                 [IQ(jid:make(<<"spam", (integer_to_binary(I))/binary>>, <<"evil.test">>, <<"r">>))
                  || I <- lists:seq(1, 5)]),
    ?assertEqual(7, length(?M:pool(?HOST, <<"mgfay">>, <<"FAYTAB">>))),
    %% a local account is its own claimer, whatever the others took
    ?assertEqual([<<"0">>, <<"0">>, <<"0">>, <<"1">>],
                 [IQ(jid:make(<<"mgann">>, ?HOST, R)) || R <- [<<"a">>, <<"b">>, <<"c">>, <<"d">>]]),
    ?assertEqual(<<"0">>, IQ(jid:make(<<"mgbob">>, ?HOST, <<"a">>))),
    ?assertEqual(3, length(?M:pool(?HOST, <<"mgfay">>, <<"FAYTAB">>))).

%% FR13 S6: a node left at PEP's default access model (presence) is
%% answered as none: no device, no cross-signing, no pool key.
not_open() ->
    U = <<"mggus">>,
    ok = reg(U),
    {Pub, _} = keypair(),
    Dev = <<"GUSPHONE">>,
    Opts = [{max_items, 1000}, {access_model, presence}],
    {result, _} = mod_pubsub:publish_item({U, ?HOST, <<>>}, ?HOST, ?NS, jid:make(U, ?HOST), Dev,
                                          device_payload(uid(U), Dev, Pub), Opts, all),
    {result, _} = mod_pubsub:publish_item({U, ?HOST, <<>>}, ?HOST, ?NODE_OTK, jid:make(U, ?HOST),
                                          <<Dev/binary, ".signed_curve25519:K1">>,
                                          key_payload(Dev, <<"signed_curve25519:K1">>,
                                                      misc:json_encode(#{<<"key">> => <<"k">>})),
                                          Opts, all),
    ?assertEqual([], ?M:devices(?HOST, U)),
    ?assertEqual(#{}, ?M:cross_signing(?HOST, U)),
    ?assertEqual([], ?M:pool(?HOST, U, Dev)),
    ?assertEqual({ok, [{Dev, missing}]}, ?M:claim(?HOST, U, [Dev], claimer(9900))),
    %% the device's node open, its pool not: the fallback, the pool untouched
    {result, _} = mod_pubsub:set_configure({U, ?HOST, <<>>}, ?NS, jid:make(U, ?HOST), [{access_model, open}], <<"en">>),
    ?assertMatch([#{id := Dev}], ?M:devices(?HOST, U)),
    ?assertMatch({ok, [{Dev, {key, _, _, true}}]}, ?M:claim(?HOST, U, [Dev], claimer(9901))).

lock_held() ->
    device(<<"mgbob">>, <<"LOCKFB">>, 2),
    {Pub, _} = keypair(),
    publish(<<"mgbob">>, ?NS, <<"LOCKNOFB">>, device_payload(uid(<<"mgbob">>), <<"LOCKNOFB">>, Pub, none)),
    Self = self(),
    Holder = spawn(fun() ->
                           global:trans({{mod_megolm, <<"mgbob">>, ?HOST}, self()},
                                        fun() -> Self ! held, receive release -> ok end end, [node()])
                   end),
    receive held -> ok after 5000 -> error(no_lock) end,
    persistent_term:put({mod_megolm, lock_retries}, 1),
    try
        ?assertMatch({ok, [{<<"LOCKFB">>, {key, <<"signed_curve25519:AAAAAQ">>, _, true}},
                           {<<"LOCKNOFB">>, missing}]},
                     ?M:claim(?HOST, <<"mgbob">>, [<<"LOCKFB">>, <<"LOCKNOFB">>], claimer(7000))),
        %% nothing taken from the pool
        ?assertEqual(2, length(?M:pool(?HOST, <<"mgbob">>, <<"LOCKFB">>)))
    after
        persistent_term:erase({mod_megolm, lock_retries}),
        Holder ! release
    end,
    %% the lock free again: the pool's key
    ?assertMatch({ok, [{_, {key, _, _, false}}]}, ?M:claim(?HOST, <<"mgbob">>, [<<"LOCKFB">>], claimer(7001))).

device_of() ->
    {Pub, _} = keypair(),
    Dev = ?M:device_id(<<"mgcat@example.com">>, <<"desk">>, Pub),
    publish(<<"mgcat">>, ?NS, Dev, device_payload(uid(<<"mgcat">>), Dev, Pub)),
    ?assertEqual(Dev, ?M:device_of(?HOST, <<"mgcat">>, <<"desk">>)),
    ?assertEqual(none, ?M:device_of(?HOST, <<"mgcat">>, <<"other">>)),
    ?assertEqual(none, ?M:device_of(?HOST, <<"mgdan">>, <<"desk">>)).

disco() ->
    F = <<"https://ns.another.im/megolm/0#claim">>,
    Host = jid:make(?HOST),
    Ann = jid:make(<<"mgann">>, ?HOST),
    ?assertEqual({result, [F]}, ?M:disco_local_features(empty, Ann, Host, <<>>, <<"en">>)),
    ?assertEqual({result, [F, <<"x">>]}, ?M:disco_local_features({result, [<<"x">>]}, Ann, Host, <<>>, <<"en">>)),
    ?assertEqual(empty, ?M:disco_local_features(empty, Ann, Host, <<"node">>, <<"en">>)),
    ?assertEqual({error, x}, ?M:disco_local_features({error, x}, Ann, Host, <<>>, <<"en">>)),
    ?assertEqual({result, [F]}, ?M:disco_sm_features(empty, Host, Ann, <<>>, <<"en">>)),
    ?assertEqual(empty, ?M:disco_sm_features(empty, Host, jid:replace_resource(Ann, <<"r">>), <<>>, <<"en">>)),
    ?assertEqual(empty, ?M:disco_sm_features(empty, Host, Host, <<>>, <<"en">>)),
    %% through the hooks, as mod_disco asks
    {result, Fs} = ejabberd_hooks:run_fold(disco_local_features, ?HOST, empty, [Ann, Host, <<>>, <<"en">>]),
    ?assert(lists:member(F, Fs)),
    {result, Fs2} = ejabberd_hooks:run_fold(disco_sm_features, ?HOST, empty, [Host, Ann, <<>>, <<"en">>]),
    ?assert(lists:member(F, Fs2)).

hook() ->
    Self = self(),
    Tab = mod_megolm_tests_hook,
    ets:new(Tab, [named_table, public]),
    ets:insert(Tab, {pid, Self}),
    ejabberd_hooks:add(megolm_node_changed, ?HOST, ?MODULE, node_changed, 50),
    try
        {Pub, _} = keypair(),
        publish(<<"mgdan">>, ?NS, <<"DANNEW">>, device_payload(uid(<<"mgdan">>), <<"DANNEW">>, Pub)),
        ?assertEqual({?HOST, <<"mgdan">>, {published, <<"DANNEW">>}}, wait_changed()),
        {result, _} = retract(<<"mgdan">>, ?NS, <<"DANNEW">>),
        ?assertEqual({?HOST, <<"mgdan">>, {retracted, <<"DANNEW">>}}, wait_changed()),
        %% the pool's changes are not the devices'
        pool_keys(<<"mgdan">>, <<"DANPHONE">>, 50, 50),
        receive {changed, _} = M -> ?assertEqual(none, M) after 300 -> ok end,
        %% nor another node's
        publish(<<"mgdan">>, <<"urn:other">>, <<"i">>, [#xmlel{name = <<"x">>, attrs = [{<<"xmlns">>, <<"urn:other">>}]}]),
        {result, _} = retract(<<"mgdan">>, <<"urn:other">>, <<"i">>),
        receive {changed, _} = M2 -> ?assertEqual(none, M2) after 300 -> ok end,
        ?assertEqual(ok, ?M:pubsub_publish_item(?HOST, ?NS, Pub, jid:make(?HOST), <<"i">>, [])),
        ?assertEqual(ok, ?M:pubsub_delete_item(?HOST, ?NS, Pub, jid:make(<<"x">>, <<"other.test">>), <<"i">>))
    after
        ejabberd_hooks:delete(megolm_node_changed, ?HOST, ?MODULE, node_changed, 50),
        ets:delete(Tab)
    end.

node_changed(Host, LUser, What) ->
    [{pid, Pid}] = ets:lookup(mod_megolm_tests_hook, pid),
    Pid ! {changed, {Host, LUser, What}},
    ok.

wait_changed() ->
    receive {changed, X} -> X after 5000 -> timeout end.

process() ->
    Proc = gen_mod:get_module_proc(?HOST, mod_megolm),
    ?assertEqual({error, badarg}, gen_server:call(Proc, what)),
    gen_server:cast(Proc, what),
    Proc ! what,
    Proc ! purge,
    %% a window two minutes old goes at a purge, the current one stays
    Tab = gen_mod:get_module_proc(?HOST, megolm_rates),
    Now = erlang:system_time(millisecond),
    ets:insert(Tab, {{old, Now div 60000 - 2}, 1}),
    ets:insert(Tab, {{new, Now div 60000}, 1}),
    ?M:purge(?HOST, Now),
    ?assertEqual([], ets:lookup(Tab, {old, Now div 60000 - 2})),
    ?assertEqual(1, length(ets:lookup(Tab, {new, Now div 60000}))),
    %% and an hour's window two hours old, the current hour's stays
    ets:insert(Tab, {{oldh, {3600000, Now div 3600000 - 2}}, 1}),
    ets:insert(Tab, {{newh, {3600000, Now div 3600000}}, 1}),
    ?M:purge(?HOST, Now),
    ?assertEqual([], ets:lookup(Tab, {oldh, {3600000, Now div 3600000 - 2}})),
    ?assertEqual(1, length(ets:lookup(Tab, {newh, {3600000, Now div 3600000}}))),
    ?assertEqual(ok, ?M:reload(?HOST, [], [])),
    ?assertMatch(#{desc := _}, ?M:mod_doc()),
    ?assert(is_pid(whereis(Proc))),
    ?assertEqual({ok, ?HOST}, ?M:code_change(old, ?HOST, x)),
    ?assertEqual(ok, ?M:terminate(normal, ?HOST)).
