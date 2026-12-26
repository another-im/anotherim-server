%% What the rig's ejabberd on Mnesia (tests/migrate.sh) gets beside what
%% clients make, as fill-ejabberd.sql does for one on SQL: old rows, a large
%% archive, awkward text, a table nobody knows, an entry that is damaged.
%% Evaluated in the source's node: fill_mnesia:run(Domain, Big, Archive, Others).
-module(fill_mnesia).
-export([run/4]).

run(D, Big, Archive, Others) ->
    At = fun(N) -> {N div 1000000000000, N div 1000000 rem 1000000, N rem 1000000} end,
    Size = tuple_size_of(archive_msg),
    Msg = fun(U, N, Peer, Xml, Origin) ->
                  R = {archive_msg, {U, D}, integer_to_binary(N), At(N), Peer, setelement(3, Peer, <<>>), fxml_stream:parse_element(Xml), <<>>, chat, Origin},
                  ok = mnesia:dirty_write(case Size of 9 -> erlang:delete_element(10, R); _ -> R end)
          end,
    Archive andalso begin
        [Msg(<<"idle">>, 1690000000000000 + I * 5000000, {<<"ann">>, D, <<"phone">>},
             iolist_to_binary(io_lib:format("<message xmlns='jabber:client' type='chat' id='b~b' from='ann@~ts/phone' to='idle@~ts'><body>message ~b</body></message>", [I, D, D, I])), <<>>)
         || I <- lists:seq(1, Big)],
        [begin
             Xml = fun(A, B) -> iolist_to_binary(["<message xmlns='jabber:client' type='chat' from='ann@", A, "/phone' to='bob@", B, "'><body>before the move, to ", B, "</body></message>"]) end,
             Msg(<<"ann">>, 1690000000000010 + N, {<<"bob">>, O, <<>>}, Xml(D, O), <<>>),
             Msg(<<"bob">>, 1690000000000010 + N, {<<"ann">>, O, <<"phone">>}, Xml(O, D), <<>>)
         end || {N, O} <- lists:zip(lists:seq(1, length(Others)), Others)],
        Msg(<<"ann">>, 1690000000000001, {<<"bob">>, D, <<>>},
            unicode:characters_to_binary(["<message xmlns='jabber:client' type='chat' from='bob@", D, "/pc' to='ann@", D, "'><body>",
                                          [1089, 1090, 1088, 1086, 1082, 1072], "\n", [1089], " &quot;",
                                          [1082, 1072, 1074, 1099, 1095, 1082, 1072, 1084, 1080], "&quot; \\ \t", [16#1F600], "</body></message>"]), <<"o-1">>)
    end,
    ok = mnesia:dirty_write({push_session, {<<"ann">>, D}, At(1690000000000003), {<<>>, <<"push.far.example">>, <<>>}, <<"n1">>, undefined}),
    ok = mnesia:dirty_write({last_activity, {<<"ann">>, D}, 1690000100, <<>>}),
    ok = mnesia:dirty_write(case tuple_size_of(roster) of
                                10 -> {roster, {<<"banned">>, D, broken}, {<<"banned">>, D}, broken, <<>>, both, none, [], <<>>, []};
                                _ -> {roster, {<<"banned">>, D, broken}, {<<"banned">>, D}, broken, <<>>, both, false, none, [], <<>>, []}
                            end),
    {atomic, ok} = mnesia:create_table(old_module, [{disc_copies, [node()]}, {attributes, [name, thing]}]),
    ok = mnesia:dirty_write({old_module, <<"ann">>, 1}),
    ok = mnesia:dirty_write({old_module, <<"bob">>, 2}),
    %% (what a table in memory alone holds is gone with the server)
    {atomic, ok} = mnesia:create_table(old_memory, [{ram_copies, [node()]}, {attributes, [name, thing]}]),
    ok = mnesia:dirty_write({old_memory, <<"ann">>, 1}).

tuple_size_of(T) -> try mnesia:table_info(T, arity) catch _:_ -> 0 end.
