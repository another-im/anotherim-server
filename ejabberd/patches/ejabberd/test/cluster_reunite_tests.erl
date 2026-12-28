%%% ../31-cluster-reunite.patch: which node restarts when nodes serve apart,
%%% how often, and that others wait for it. The other nodes are names; real
%%% ones: tests/cluster-parted.sh and tests/cluster-reunite.sh.
-module(cluster_reunite_tests).

-include_lib("eunit/include/eunit.hrl").

decide_test_() ->
    [{"the smaller side goes",
      ?_assertEqual([stay, stay, {restart, [a, b]}], all(#{a => [c], b => [c], c => [a, b]}))},
     {"also when it has the first node",
      ?_assertEqual([{restart, [b, c]}, stay, stay], all(#{a => [b, c], b => [a], c => [a]}))},
     {"each alone: the first stays, the others go one after the other",
      ?_assertEqual([stay, {restart, [a]}, wait], all(#{a => [b, c], b => [a, c], c => [a, b]}))},
     {"of two the second",
      ?_assertEqual([stay, {restart, [a]}], all(#{a => [b], b => [a]}))},
     {"of two that see it differently the second too",
      ?_assertEqual([[stay, {restart, [a]}], [stay, {restart, [a]}]], [all(#{a => [b], b => []}), all(#{a => [], b => [a]})])},
     {"two and two: the side of the first node stays",
      ?_assertEqual([stay, stay, {restart, [a, b]}, wait],
		    all(#{a => [c, d], b => [c, d], c => [a, b], d => [a, b]}))},
     {"one that does not know all, though a third does: it goes",
      ?_assertEqual([stay, {restart, [a, c]}, stay], all(#{a => [], b => [a], c => []}))},
     {"a node that does not answer: nobody goes",
      ?_assertEqual(unknown, ejabberd_cluster_check:decide(a, unknown))},
     {"a database that does not answer, wherever: nobody goes",
      ?_assertEqual([[wait, wait], [wait, wait]],
		    [all(#{a => [b], b => [a]}, N, #{database => false}) || N <- [a, b]])},
     {"a side that has no route to its domain: nobody goes for it",
      ?_assertEqual([wait, wait], all(#{a => [b], b => [a]}, a, #{routes => false}))},
     {"but it may go itself",
      ?_assertEqual([stay, {restart, [a]}], all(#{a => [b], b => [a]}, b, #{routes => false}))},
     {"one that has restarted too often is passed over",
      ?_assertEqual([stay, wait, {restart, [a]}],
		    all(#{a => [b, c], b => [a, c], c => [a, b]}, b, #{may_go => false}))},
     {"whoever is asked, and whatever they see, never do all go",
      fun() ->
	      Subsets = fun(Of) -> [[N || {N, true} <- lists:zip(Of, Bs)] || Bs <- bools(length(Of))] end,
	      [begin
		   Goes = [N || {N, {restart, _}} <- lists:zip([a, b, c], all(#{a => A, b => B, c => C}))],
		   ?assert(length(Goes) =< 1)
	       end || A <- Subsets([b, c]), B <- Subsets([a, c]), C <- Subsets([a, b])]
      end}].

bools(0) -> [[]];
bools(N) -> [[B | Bs] || B <- [true, false], Bs <- bools(N - 1)].

all(Apart) -> all(Apart, none, #{}).
all(Apart, Node, But) ->
    Votes = maps:map(fun(N, A) ->
			     Vote = #{apart => A, may_go => true, database => true, routes => true},
			     case N of Node -> maps:merge(Vote, But); _ -> Vote end
		     end, Apart),
    [ejabberd_cluster_check:decide(N, Votes) || N <- lists:sort(maps:keys(Votes))].

%% the first look after the start is over
ready() ->
    ejabberd_cluster_check ! check,
    ready(50).

ready(N) when N > 0 ->
    case ejabberd_cluster_check:lock(ready) of
	true -> ejabberd_cluster_check:unlock(ready);
	false -> timer:sleep(100), case ejabberd_cluster_check:leave() of undefined -> ready(N - 1); _ -> ok end
    end.

may_go_test_() ->
    May = fun(Ago) -> ejabberd_cluster_check:may_go(1000000, [1000000 - A || A <- Ago]) end,
    [{"one that never did may restart", ?_assert(May([]))},
     {"not twice in ten minutes", ?_assertEqual([false, false, true], [May([5]), May([599]), May([600])])},
     {"three times in six hours", ?_assertEqual([true, false, true], [May([700, 1400]), May([700, 1400, 21599]), May([700, 1400, 21600])])},
     {"when the clock was set back, not either", ?_assertNot(May([-50]))},
     {"when what was written down cannot be read, it does not", ?_assertNot(ejabberd_cluster_check:may_go(1000000, unknown))}].

server_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     [{"none before it knows what leave the others have given",
       fun() ->
	       ?assertNot(ejabberd_cluster_check:lock(a)),
	       ready()
       end},
      {"leave is given to one node at a time",
       fun() ->
	       ?assert(ejabberd_cluster_check:lock(a)),
	       ?assertNot(ejabberd_cluster_check:lock(b)),
	       ?assert(ejabberd_cluster_check:lock(a)),
	       ejabberd_cluster_check:unlock(b),
	       ?assertNot(ejabberd_cluster_check:lock(b)),
	       ejabberd_cluster_check:unlock(a),
	       ?assert(ejabberd_cluster_check:lock(b)),
	       ejabberd_cluster_check:unlock(b)
       end},
      {"it holds when the process that gave it has died",
       fun() ->
	       ?assertEqual(undefined, ejabberd_cluster_check:leave()),
	       ?assert(ejabberd_cluster_check:lock(a)),
	       Pid = whereis(ejabberd_cluster_check),
	       Ref = monitor(process, Pid),
	       exit(Pid, kill),
	       receive {'DOWN', Ref, _, _, _} -> ok end,
	       timer:sleep(500),
	       ready(),
	       ?assertMatch({a, _}, ejabberd_cluster_check:leave()),
	       ?assertNot(ejabberd_cluster_check:lock(b)),
	       ejabberd_cluster_check:unlock(a),
	       ?assert(ejabberd_cluster_check:lock(b)),
	       ejabberd_cluster_check:unlock(b)
       end},
      {"what a node says of itself, and what it has written down",
       fun() ->
	       ?assertEqual(#{apart => [], may_go => true, database => true, routes => true}, ejabberd_cluster_check:vote()),
	       May = fun(Text) ->
			     ok = file:write_file(file(), Text),
			     #{may_go := M} = ejabberd_cluster_check:vote(),
			     M
		     end,
	       Now = integer_to_list(erlang:system_time(second)),
	       ?assertEqual([false, true, false, false, false],
			    [May(["[", Now, "].\n"]), May("[5].\n"), May("[5"), May(""), May("[x].\n")]),
	       ok = file:delete(file())
       end},
      {"it answers while it judges, as when two ask each other at once",
       fun() ->
	       [ejabberd_cluster_check ! {'DOWN', make_ref(), process, self(), {looked, {[{parted, 'x@nowhere.invalid'}], [], []}}} || _ <- [1, 2]],
	       ?assertMatch(#{apart := ['x@nowhere.invalid']}, ejabberd_cluster_check:vote())
       end},
      {"a node that is alone does not restart",
       fun() ->
	       [begin ejabberd_cluster_check ! check, timer:sleep(200) end || _ <- [1, 2, 3, 4, 5]],
	       ?assertNot(filelib:is_regular(file())),
	       ?assertMatch({ok, _}, ejabberd_admin:status())
       end}]}.

file() -> filename:join(mnesia:system_info(directory), "cluster_check.restarts").
