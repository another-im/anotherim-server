%%% Runs the modules' eunit suites under cover and fails below the line
%%% coverage asked for: build-modules.sh's test step. And the ejabberd the
%%% suites start in the test node, each with its own configuration.
-module(test_runner).
-export([run/2, start_ejabberd/1, stop_ejabberd/1]).

%% Suites: the eunit modules. Covered: {Module, MinimumPercent} for each
%% module whose coverage is checked (its beam must have debug_info).
run(Suites, Covered) ->
    [{ok, M} = cover:compile_beam(M) || {M, _} <- Covered],
    Passed = eunit:test(Suites, [verbose]) == ok,
    Enough = lists:all(fun check/1, Covered),
    halt(case Passed andalso Enough of true -> 0; false -> 1 end).

check({Module, Minimum}) ->
    {ok, Lines} = cover:analyse(Module, coverage, line),
    Missed = [Line || {{_, Line}, {0, 1}} <- Lines],
    Total = length(Lines),
    Percent = 100 * (Total - length(Missed)) / Total,
    io:format("~s: ~.1f % of ~B lines covered~s~n",
	      [Module, Percent, Total,
	       [io_lib:format(", not line ~B", [L]) || L <- Missed]]),
    Percent >= Minimum.

%% Starts ejabberd with <Suite>.yml, found beside the suite's beam; @DIR@ in
%% it is a fresh directory of the test's own. Mnesia, once started by the
%% first suite, stays in that suite's directory for the next.
start_ejabberd(Suite) ->
    Dir = "/tmp/" ++ atom_to_list(Suite) ++ "-" ++ integer_to_list(erlang:unique_integer([positive])),
    ok = filelib:ensure_path(Dir ++ "/mnesia"),
    Config = Dir ++ "/ejabberd.yml",
    Template = filename:join(filename:dirname(code:which(Suite)), atom_to_list(Suite) ++ ".yml"),
    {ok, Yml} = file:read_file(Template),
    ok = file:write_file(Config, binary:replace(Yml, <<"@DIR@">>, list_to_binary(Dir), [global])),
    os:putenv("EJABBERD_CONFIG_PATH", Config),
    os:putenv("EJABBERD_LOG_PATH", Dir ++ "/ejabberd.log"),
    application:set_env(mnesia, dir, Dir ++ "/mnesia"),
    {ok, _} = application:ensure_all_started(ejabberd),
    Dir.

stop_ejabberd(_Dir) ->
    application:stop(ejabberd).
