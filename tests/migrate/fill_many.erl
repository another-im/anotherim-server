%% Thousands of entries in every table an ejabberd keeps in Mnesia, large ones among them, for
%% tests/migrate-mnesia.sh. Evaluated in the source's node: fill_many:run(Domain, N, Archive); then
%% fill_many:count() says how many there are, a line a table.
-module(fill_many).
-export([run/3, count/0]).

run(D, N, Archive) ->
    At = fun(I) -> {1690, I div 1000000, I rem 1000000} end,
    U = fun(I) -> <<"many", (integer_to_binary(I))/binary>> end,
    %% (a picture of 12 KB: more than the 8 KB up to which any repair finds a row)
    Big = binary:copy(<<"QUJD">>, 3000),
    El = fun(Name, Ns, Text) -> {xmlel, Name, [{<<"xmlns">>, Ns}], [{xmlcdata, Text}]} end,
    Jid = fun(L) -> {jid, L, D, <<>>, L, D, <<>>} end,
    W = fun(R) -> ok = mnesia:dirty_write(R) end,
    Extra = case mnesia:table_info(roster, arity) of 10 -> []; _ -> [false] end,
    [begin
         W({passwd, {U(I), D}, <<"pw">>}),
         W(list_to_tuple([roster, {U(I), D, {U(I + 1), D, <<>>}}, {U(I), D}, {U(I + 1), D, <<>>}, <<"next">>, both] ++ Extra ++ [none, [<<"friends">>], <<>>, []])),
         W({last_activity, {U(I), D}, 1690000000 + I, <<"gone">>}),
         W({push_session, {U(I), D}, At(I), {<<>>, <<"push.far.example">>, <<>>}, <<"n", (U(I))/binary>>, undefined}),
         W({archive_prefs, {U(I), D}, always, [], []})
     end || I <- lists:seq(1, N)],
    %% many under one key: messages that wait for one person, the archive of another
    [W({offline_msg, {U(1), D}, At(I), never, Jid(U(2)), Jid(U(1)),
        {xmlel, <<"message">>, [{<<"type">>, <<"chat">>}, {<<"from">>, <<(U(2))/binary, "@", D/binary>>}, {<<"to">>, <<(U(1))/binary, "@", D/binary>>}],
         [{xmlel, <<"body">>, [], [{xmlcdata, <<"waiting ", (integer_to_binary(I))/binary>>}]}]}}) || I <- lists:seq(1, N div 10)],
    Size = mnesia:table_info(archive_msg, arity),
    [W(list_to_tuple(lists:sublist([archive_msg, {U(1), D}, integer_to_binary(1690000000000000 + I * 1000), At(I * 1000), {U(2), D, <<"p">>}, {U(2), D, <<>>},
        {xmlel, <<"message">>, [{<<"type">>, <<"chat">>}, {<<"from">>, <<(U(2))/binary, "@", D/binary, "/p">>}, {<<"to">>, <<(U(1))/binary, "@", D/binary>>}],
         [{xmlel, <<"body">>, [], [{xmlcdata, <<"message ", (integer_to_binary(I))/binary>>}]}]}, <<>>, chat, <<>>], Size))) || I <- lists:seq(1, Archive)],
    %% large ones
    [begin
         W({vcard, {U(I), D}, {xmlel, <<"vCard">>, [{<<"xmlns">>, <<"vcard-temp">>}], [{xmlel, <<"PHOTO">>, [], [{xmlel, <<"BINVAL">>, [], [{xmlcdata, Big}]}]}]}}),
         W({private_storage, {U(I), D, <<"urn:example:large">>}, El(<<"large">>, <<"urn:example:large">>, Big)}),
         W({privacy, {U(I), D}, none, [{<<"list">>, [{listitem, jid, {<<"spam", (integer_to_binary(K))/binary>>, D, <<>>}, deny, K, true, false, false, false, false} || K <- lists:seq(1, 100)]}]}),
         {result, _} = mod_pubsub:publish_item({U(I), D, <<>>}, D, <<"urn:xmpp:avatar:data">>, Jid(U(I)), <<"picture">>, [El(<<"data">>, <<"urn:xmpp:avatar:data">>, Big)])
     end || I <- lists:seq(1, N div 10)],
    ok.

count() -> [{T, mnesia:table_info(T, size)} || T <- [archive_msg, archive_prefs, last_activity, offline_msg, passwd, privacy, private_storage, pubsub_item, pubsub_node, push_session, roster, vcard]].
