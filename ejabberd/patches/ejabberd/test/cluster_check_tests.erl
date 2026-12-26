%%% ../29-cluster-check.patch in an ejabberd started in this node: what it says
%%% of itself when the route to its own domain is gone. Nodes that serve apart:
%%% tests/cluster-parted.sh.
-module(cluster_check_tests).

-include_lib("eunit/include/eunit.hrl").

-define(HOST, <<"example.com">>).

cluster_check_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     [{"a node that serves its domain is well", fun well/0},
      {"one without a route to its domain is not, from the second look on, and says why", fun no_route/0},
      {"a route to another node's is none of its own", fun other/0},
      {"a parted node that does not answer is parted still, one not reached is not judged", fun silent/0}]}.

well() ->
    look(), look(),
    ?assertEqual([], ejabberd_cluster_check:problems()),
    ?assertMatch({ok, _}, ejabberd_admin:status()),
    ?assertEqual(0, ejabberd_ctl:process(["status"])).

no_route() ->
    Routes = mnesia:dirty_read(route, ?HOST),
    ?assertMatch([_], Routes),
    mnesia:dirty_delete(route, ?HOST),
    look(),
    ?assertMatch({ok, _}, ejabberd_admin:status()),
    look(),
    {Code, Text} = ejabberd_admin:status(),
    ?assertNotEqual(ok, Code),
    %% `ejabberdctl status' does not go through ejabberd_admin
    ?assertNotEqual(0, ejabberd_ctl:process(["status"])),
    %% `ejabberdctl started' asks only whether it runs
    ?assertEqual(0, ejabberd_ctl:process(["status", "running"])),
    ?assertMatch({match, _}, re:run(Text, "is running in that node\n.*no route to its own domain example.com")),
    [mnesia:dirty_write(R) || R <- Routes],
    look(),
    ?assertMatch({ok, _}, ejabberd_admin:status()).

other() ->
    [R] = mnesia:dirty_read(route, ?HOST),
    <<131, Node/binary>> = term_to_binary('other@example.invalid'),
    Other = binary_to_term(<<131, 88, Node/binary, 1:32, 0:32, 1:32>>),
    mnesia:dirty_delete(route, ?HOST),
    mnesia:dirty_write(setelement(4, R, Other)),
    look(), look(),
    ?assertMatch([_], ejabberd_cluster_check:problems()),
    mnesia:dirty_delete(route, ?HOST),
    mnesia:dirty_write(R),
    look().

silent() ->
    Node = 'other@example.invalid',
    [seen({[{parted, Node}], [], []}) || _ <- [1, 2]],
    ?assertMatch([_], ejabberd_cluster_check:problems()),
    seen({[], [Node], []}),
    ?assertMatch([_], ejabberd_cluster_check:problems()),
    seen({[], [], [Node]}),
    ?assertEqual([], ejabberd_cluster_check:problems()).

%% what a look has found
seen(Found) ->
    ejabberd_cluster_check ! {'DOWN', make_ref(), process, self(), {looked, Found}},
    _ = sys:get_state(ejabberd_cluster_check),
    ok.

%% (the look itself is another process's)
look() ->
    ejabberd_cluster_check ! check,
    timer:sleep(200),
    _ = sys:get_state(ejabberd_cluster_check),
    ok.
