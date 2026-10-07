%%% Runs the modules' eunit suites under cover and fails below the line
%%% coverage asked for: the Dockerfile's test step.
-module(apush_test_runner).
-export([run/2]).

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
