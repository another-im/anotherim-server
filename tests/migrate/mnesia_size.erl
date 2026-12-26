%% A made-up Mnesia with a large archive (tests/migrate-size.sh): MESSAGES
%% messages of 2000 accounts in the table a real mod_mam makes, and its
%% backup, in /big; run apart from any ejabberd.
-module(mnesia_size).
-export([make/1]).

make(N) ->
    application:load(mnesia),
    application:set_env(mnesia, dir, "/big/spool"),
    application:set_env(mnesia, dump_log_write_threshold, 50000),
    ok = mnesia:create_schema([node()]),
    ok = mnesia:start(),
    {atomic, ok} = mnesia:create_table(archive_msg, [{disc_only_copies, [node()]}, {type, bag},
        {attributes, [us, id, timestamp, peer, bare_peer, packet, nick, type, origin_id]}]),
    {atomic, ok} = mnesia:create_table(passwd, [{disc_only_copies, [node()]}, {attributes, [us, password]}]),
    D = <<"big.example">>,
    U = fun(I) -> <<"user", (integer_to_binary(I rem 2000))/binary>> end,
    [ok = mnesia:dirty_write({passwd, {U(I), D}, <<"pw">>}) || I <- lists:seq(0, 1999)],
    Text = binary:copy(<<"words of an ordinary message, ">>, 8),
    [begin
         T = 1600000000000000 + I * 1000000, At = {T div 1000000000000, T div 1000000 rem 1000000, 0}, P = {<<"peer">>, D, <<"phone">>},
         ok = mnesia:dirty_write({archive_msg, {U(I), D}, integer_to_binary(T), At, P, {<<"peer">>, D, <<>>},
             {xmlel, <<"message">>, [{<<"xmlns">>, <<"jabber:client">>}, {<<"type">>, <<"chat">>}, {<<"id">>, integer_to_binary(I)}, {<<"from">>, <<"peer@big.example/phone">>},
                                     {<<"to">>, <<(U(I))/binary, "@big.example">>}], [{xmlel, <<"body">>, [], [{xmlcdata, <<Text/binary, (integer_to_binary(I))/binary>>}]}]},
             <<>>, chat, <<>>})
     end || I <- lists:seq(1, N)],
    ok = mnesia:backup("/big/mnesia.backup"),
    stopped = mnesia:stop().
