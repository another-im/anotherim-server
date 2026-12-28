%%% Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
%%% patches/p1_pgsql/01-bound-silence: what the kernel is told of a connection
%%% to PostgreSQL. That it closes one whose host is gone: tests/db-away.sh.
-module(pgsql_silence_tests).

-include_lib("eunit/include/eunit.hrl").

tcp_test() ->
    {ok, L} = gen_tcp:listen(0, [{ip, {127, 0, 0, 1}}, {active, false}]),
    {ok, Port} = inet:port(L),
    {ok, {gen_tcp, S}} = pgsql_util:socket({"127.0.0.1", Port}, 1000),
    ?assertEqual({ok, [{keepalive, true}]}, inet:getopts(S, [keepalive])),
    %% idle 10 s, then asked every 5 s, three times; 15 s for what is sent
    ?assertEqual([{4, 10}, {5, 5}, {6, 3}, {18, 15000}],
                 [begin
                      {ok, [{raw, 6, O, <<V:32/native>>}]} = inet:getopts(S, [{raw, 6, O, 4}]),
                      {O, V}
                  end || O <- [4, 5, 6, 18]]),
    gen_tcp:close(S),
    gen_tcp:close(L).

%% a socket in the file system has no host that could go
unix_test() ->
    Path = "/tmp/pgsql_silence_" ++ os:getpid(),
    {ok, L} = gen_tcp:listen(0, [{ifaddr, {local, Path}}, {active, false}]),
    ?assertMatch({ok, {gen_tcp, _}}, pgsql_util:socket({"unix:" ++ Path, 0}, 1000)),
    gen_tcp:close(L),
    file:delete(Path).
