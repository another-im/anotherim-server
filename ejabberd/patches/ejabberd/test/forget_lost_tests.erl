%%% 35-local-cleanup.patch: a node forgets the rows of a node that is gone in
%%% its own copy of the tables alone, and only those of the life that ended.
-module(forget_lost_tests).

-include_lib("eunit/include/eunit.hrl").
-include("ejabberd_sm.hrl").
-include("ejabberd_router.hrl").
-include("mod_muc.hrl").

forget_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     [{"sessions of a node that is gone, and of an earlier life of one that is there; the indexes too",
       fun() ->
	       Index = index_size(session),
	       Gone = [session(I, pid('gone@nowhere.invalid', 7)) || I <- [1, 2]],
	       Earlier = session(3, pid(node(), erlang:system_info(creation) + 1)),
	       Living = session(4, self()),
	       [mnesia:dirty_write(S) || S <- [Earlier, Living | Gone]],
	       ?assertEqual([N + 4 || N <- Index], index_size(session)),
	       down(ejabberd_sm_mnesia),
	       ?assertEqual([Living], ets:tab2list(session)),
	       ?assertEqual([Living], mnesia:dirty_index_read(session, {<<"u">>, <<"example.com">>}, #session.us)),
	       ?assertEqual([N + 1 || N <- Index], index_size(session)),
	       mnesia:dirty_delete_object(Living),
	       ?assertEqual(Index, index_size(session))
       end},
      {"routes; the place of a balanced one stays, free",
       fun() ->
	       Routes = lists:sort(ets:tab2list(route)),
	       Gone = pid('gone@nowhere.invalid', 7),
	       R = #route{domain = <<"gone.example.com">>, server_host = <<"example.com">>, pid = Gone, local_hint = undefined},
	       B = R#route{domain = <<"many.example.com">>, local_hint = 2},
	       ets:insert(route, [R, B]),
	       down(ejabberd_router_mnesia),
	       ?assertEqual([B#route{pid = undefined}], lists:sort(ets:tab2list(route)) -- Routes),
	       ?assertEqual([], Routes -- ets:tab2list(route)),
	       ets:delete_object(route, B#route{pid = undefined})
       end},
      {"rooms, connections to other servers, multicast",
       fun() ->
	       Gone = pid('gone@nowhere.invalid', 7),
	       [begin
		    Before = lists:sort(ets:tab2list(Table)),
		    [mnesia:dirty_write(Row) || Row <- [Lost, Own]],
		    down(Process),
		    ?assertEqual({Table, [Own]}, {Table, lists:sort(ets:tab2list(Table)) -- Before}),
		    mnesia:dirty_delete_object(Own)
		end || {Table, Process, Lost, Own} <-
			   [{muc_online_room, gen_mod:get_module_proc(<<"example.com">>, mod_muc_mnesia),
			     #muc_online_room{name_host = {<<"a">>, <<"c">>}, pid = Gone},
			     #muc_online_room{name_host = {<<"b">>, <<"c">>}, pid = self()}},
			    {s2s, ejabberd_s2s, {s2s, {<<"example.com">>, <<"a">>}, Gone}, {s2s, {<<"example.com">>, <<"a">>}, self()}},
			    {route_multicast, ejabberd_router_multicast, {route_multicast, <<"a">>, Gone},
			     {route_multicast, <<"a">>, self()}}]]
       end}]}.

session(I, Pid) ->
    #session{sid = {{0, 0, I}, Pid}, usr = {<<"u">>, <<"example.com">>, integer_to_binary(I)},
	     us = {<<"u">>, <<"example.com">>}, priority = 0, info = []}.

%% as the external term format has it
pid(Node, Creation) ->
    binary_to_term(<<131, 88, (binary:part(term_to_binary(Node), 1, byte_size(term_to_binary(Node)) - 1))/binary,
		     1000:32, 0:32, Creation:32>>).

index_size(Table) ->
    {index, _, L} = mnesia_lib:val({Table, index_info}),
    [ets:info(T, size) || {_, {ram, T}} <- L].

down(Process) ->
    whereis(Process) ! {mnesia_system_event, {mnesia_down, 'gone@nowhere.invalid'}},
    _ = sys:get_state(Process),
    ok.
