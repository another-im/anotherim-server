%% Random dets files, copied while they are open, as a killed server leaves them: what migrate_mnesia:active/5
%% counts in the copy, and what Erlang's repair finds, against what the table had. For tests/migrate-mnesia.sh.
-module(mnesia_fuzz).
-export([run/2]).
run(Seed, Rounds) ->
    rand:seed(exsss, {Seed, Seed * 7, 3}),
    R = [one(I) || I <- lists:seq(1, Rounds)],
    Bad = [X || {bad, _} = X <- R], Clean = length([1 || clean <- R]),
    io:format("seed ~p: ~p files, ~p closed anyway, ~p wrong~n", [Seed, Rounds, Clean, length(Bad)]),
    [io:format("  ~p~n", [B]) || B <- lists:sublist(Bad, 6)],
    halt(min(1, length(Bad))).
one(I) ->
    F = "/tmp/f" ++ os:getpid(), C = "/tmp/c" ++ os:getpid(), Type = lists:nth(1 + I rem 3, [set, bag, duplicate_bag]), Kp = 1 + rand:uniform(2) rem 2 + 1,
    file:delete(F),
    lists:foreach(fun(_) -> {ok, t} = dets:open_file(t, [{file, F}, {type, Type}, {keypos, Kp}, {auto_save, infinity}]), ops(rand:uniform(400), Kp), ok = dets:close(t) end, lists:seq(1, rand:uniform(3))),
    {ok, t} = dets:open_file(t, [{file, F}, {type, Type}, {keypos, Kp}, {auto_save, infinity}]),
    [begin ops(rand:uniform(600), Kp), dets:foldl(fun(_, N) -> N + 1 end, 0, t) end || _ <- lists:seq(1, rand:uniform(4))],
    All = dets:foldl(fun(O, A) -> [O | A] end, [], t), Truth = length(All), Distinct = case Type of duplicate_bag -> length(lists:usort(All)); _ -> Truth end,
    {ok, _} = file:copy(F, C), ok = dets:close(t),
    {ok, In} = file:open(C, [read, raw, binary]),
    {ok, <<_:32, 16#0abcdef:32, Closed:32, Ty:32, _:96, Kp:32>>} = file:pread(In, 0, 32),
    S = ets:new(s, [set]), ok = migrate_mnesia:active(In, 1336, Ty, Kp, S), Held = ets:info(S, size), file:close(In),
    {ok, r} = dets:open_file(r, [{file, C}, {type, Type}, {keypos, Kp}]), Rep = dets:info(r, size), dets:close(r),
    if Closed =/= 0 -> clean; Held == Distinct, Rep == Truth -> ok; true -> {bad, {Type, Kp, truth, Truth, distinct, Distinct, held, Held, repaired, Rep}} end.
ops(0, _) -> ok;
ops(N, Kp) ->
    K = case rand:uniform(3) of 1 -> hot; 2 -> rand:uniform(20); 3 -> {<<"u">>, rand:uniform(5000)} end,
    V = binary:copy(<<(rand:uniform(255))>>, case rand:uniform(12) of 1 -> rand:uniform(30000); N1 when N1 < 6 -> max(0, (1 bsl (4 + rand:uniform(6))) - 20 - rand:uniform(40)); _ -> rand:uniform(400) end),
    O = case Kp of 1 -> {K, rand:uniform(300), V}; 2 -> {t, K, V}; _ -> {t, rand:uniform(9), K, V} end,
    case rand:uniform(20) of
        1 -> dets:delete(t, K);
        2 -> case dets:lookup(t, K) of [X | _] -> dets:delete_object(t, X); _ -> ok end;
        _ -> dets:insert(t, O) end,
    ops(N - 1, Kp).
