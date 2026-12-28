%%% Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
%%% ../38-listener-reload.patch in an ejabberd started in this node, with one
%%% listener: at a reload a changed one is there again, also when its port is
%%% still in use for a moment; when somebody else has the port for good the
%%% reload ends without it, and the next one brings it.
-module(listener_reload_tests).

-include_lib("eunit/include/eunit.hrl").

-define(PORT, 15299).

listener_reload_test_() ->
    {setup,
     fun() -> test_runner:start_ejabberd(?MODULE) end,
     fun test_runner:stop_ejabberd/1,
     [{timeout, 120, {"changed again and again, with a connection open", fun changed/0}},
      {timeout, 60, {"the port in use for a second", fun in_use/0}},
      {timeout, 60, {"in use for good, and free at the next reload", fun taken/0}}]}.

listener() ->
    [{EndPoint, Module, Opts}] = ejabberd_option:listen(),
    {EndPoint, Module, Opts}.

answers() ->
    case gen_tcp:connect({127, 0, 0, 1}, ?PORT, [], 2000) of
	{ok, Socket} -> gen_tcp:close(Socket), true;
	{error, _} -> false
    end.

changed() ->
    {EndPoint, Module, Opts} = listener(),
    {ok, Open} = gen_tcp:connect({127, 0, 0, 1}, ?PORT, []),
    [begin
	 %% what ran until now had another option
	 ets:insert(ejabberd_listener, {EndPoint, Module, Opts#{backlog => N}}),
	 ejabberd_listener:config_reloaded(),
	 ?assertEqual({N, true}, {N, answers()}),
	 ?assertEqual([{EndPoint, Module, Opts}], ets:lookup(ejabberd_listener, EndPoint))
     end || N <- lists:seq(1, 300)],
    gen_tcp:close(Open).

%% somebody else's socket on the port, the listener gone
occupy() ->
    {EndPoint, _, _} = listener(),
    ok = supervisor:terminate_child(ejabberd_listener, EndPoint),
    ok = supervisor:delete_child(ejabberd_listener, EndPoint),
    ets:delete(ejabberd_listener, EndPoint),
    listen(100).

listen(N) ->
    case gen_tcp:listen(?PORT, [{ip, {127, 0, 0, 1}}, {reuseaddr, true}]) of
	{ok, Socket} -> Socket;
	{error, eaddrinuse} when N > 0 -> timer:sleep(20), listen(N - 1)
    end.

running() ->
    [E || {E, Pid, _, _} <- supervisor:which_children(ejabberd_listener), is_pid(Pid)].

in_use() ->
    {EndPoint, _, _} = listener(),
    Socket = occupy(),
    {Reload, Ref} = spawn_monitor(fun() -> ejabberd_listener:config_reloaded() end),
    timer:sleep(1000),
    ?assertEqual([], running()),
    gen_tcp:close(Socket),
    receive {'DOWN', Ref, process, Reload, Reason} -> ?assertEqual(normal, Reason) after 10000 -> error(reload_hangs) end,
    ?assertEqual([EndPoint], running()),
    ?assert(answers()).

taken() ->
    {EndPoint, _, _} = listener(),
    Socket = occupy(),
    {Time, _} = timer:tc(fun() -> ejabberd_listener:config_reloaded() end),
    ?assert(Time < 10000000),
    ?assertEqual([], running()),
    ?assertEqual([], ets:lookup(ejabberd_listener, EndPoint)),
    gen_tcp:close(Socket),
    ejabberd_listener:config_reloaded(),
    ?assertEqual([EndPoint], running()),
    ?assert(answers()).
