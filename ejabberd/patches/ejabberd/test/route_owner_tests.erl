%%% ../28-route-owner.patch in an ejabberd started in this node: which routes
%%% are deleted when nodes lose sight of each other. The other node is a name
%%% in a pid, and Mnesia's words are sent by the test; tests/cluster-parted.sh
%%% parts real ones.
-module(route_owner_tests).

-include_lib("eunit/include/eunit.hrl").
-include("ejabberd_router.hrl").

-define(HOST, <<"example.com">>).
-define(NAME, <<"component.example.com">>).
-define(NODE, 'other@example.invalid').

route_owner_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     [{"a lost connection alone deletes no route", fun lost_sight/0},
      {"a process that ended has none", fun ended/0},
      {"a node that is gone has none, the others keep theirs", fun gone/0},
      {"nor one that was gone before, found at the start", fun gone_before/0},
      {"the node of a living process puts back what another deleted", fun put_back/0},
      {"a numbered one too, on a place that is free", fun put_back_numbered/0},
      {"but not what it has deleted itself, nor a dead process's", fun not_put_back/0},
      {"the services for many addresses at once: the same", fun multicast/0}]}.

lost_sight() ->
    Pid = process(),
    ejabberd_router_mnesia:register_route(?NAME, ?HOST, undefined, undefined, Pid),
    tell(ejabberd_router_mnesia, {'DOWN', make_ref(), process, Pid, noconnection}),
    ?assertEqual([Pid], routes(?NAME)),
    exit(Pid, kill).

ended() ->
    Pid = process(),
    ejabberd_router_mnesia:register_route(?NAME, ?HOST, undefined, undefined, Pid),
    settled(ejabberd_router_mnesia),
    exit(Pid, kill),
    timer:sleep(100),
    settled(ejabberd_router_mnesia),
    ?assertEqual([], routes(?NAME)).

gone() ->
    Pid = process(), Other = foreign_pid(),
    %% (the place of a numbered one stays, without a process)
    [mnesia:dirty_write(R) || R <- [route(Pid, undefined), route(Other, undefined), route(Other, 1)]],
    tell(ejabberd_router_mnesia, {mnesia_system_event, {mnesia_down, 'third@example.invalid'}}),
    [mnesia:dirty_write(R) || R <- [route(Other, undefined), route(Other, 1)]],
    tell(ejabberd_router_mnesia, {mnesia_system_event, {mnesia_down, ?NODE}}),
    ?assertEqual(lists:sort([Pid, undefined]), lists:sort(routes(?NAME))),
    ?assert(ejabberd_router:is_my_host(?HOST)),
    exit(Pid, kill),
    mnesia:dirty_delete(route, ?NAME).

gone_before() ->
    Other = foreign_pid(),
    mnesia:dirty_write(route(Other, undefined)),
    tell(ejabberd_router_mnesia, {'DOWN', make_ref(), process, Other, noconnection}),
    ?assertEqual([], routes(?NAME)).

put_back() ->
    Pid = process(),
    tell(ejabberd_router_mnesia, deleted(route(Pid, undefined), foreign_pid())),
    ?assertEqual([Pid], routes(?NAME)),
    exit(Pid, kill),
    mnesia:dirty_delete(route, ?NAME).

put_back_numbered() ->
    Pid = process(),
    [mnesia:dirty_write(route(undefined, I)) || I <- [1, 2]],
    tell(ejabberd_router_mnesia, deleted(route(Pid, 2), foreign_pid())),
    ?assertMatch([_, _], routes(?NAME)),
    ?assertEqual([Pid], [P || P <- routes(?NAME), P /= undefined]),
    exit(Pid, kill),
    mnesia:dirty_delete(route, ?NAME).

not_put_back() ->
    Pid = process(),
    tell(ejabberd_router_mnesia, deleted(route(Pid, undefined), self())),
    ?assertEqual([], routes(?NAME)),
    exit(Pid, kill),
    timer:sleep(50),
    tell(ejabberd_router_mnesia, deleted(route(Pid, undefined), foreign_pid())),
    ?assertEqual([], routes(?NAME)).

multicast() ->
    Pid = process(), Other = foreign_pid(),
    M = ejabberd_router_multicast,
    Routes = fun() -> [P || {_, _, P} <- mnesia:dirty_read(route_multicast, ?NAME)] end,
    [mnesia:dirty_write({route_multicast, ?NAME, P}) || P <- [Pid, Other]],
    tell(M, {'DOWN', make_ref(), process, Pid, noconnection}),
    tell(M, {mnesia_system_event, {mnesia_down, ?NODE}}),
    ?assertEqual([Pid], Routes()),
    mnesia:dirty_delete(route_multicast, ?NAME),
    tell(M, {mnesia_table_event, {delete_object, {route_multicast, ?NAME, Pid}, {tid, 1, Other}}}),
    ?assertEqual([Pid], Routes()),
    exit(Pid, kill),
    timer:sleep(100),
    settled(M),
    ?assertEqual([], Routes()).

route(Pid, Hint) -> #route{domain = ?NAME, server_host = ?HOST, pid = Pid, local_hint = Hint}.
deleted(R, By) -> {mnesia_table_event, {delete_object, R, {tid, 1, By}}}.
routes(Domain) -> [P || #route{pid = P} <- mnesia:dirty_read(route, Domain)].
process() -> spawn(fun() -> receive stop -> ok end end).

tell(Server, Message) -> Server ! Message, settled(Server).
%% (what it writes itself comes back to it as an event)
settled(Server) -> _ = sys:get_state(Server), _ = sys:get_state(Server), ok.

%% a pid of ?NODE's (the external term format's NEW_PID_EXT)
foreign_pid() ->
    <<131, Node/binary>> = term_to_binary(?NODE),
    binary_to_term(<<131, 88, Node/binary, (erlang:unique_integer([positive])):32, 0:32, 1:32>>).
