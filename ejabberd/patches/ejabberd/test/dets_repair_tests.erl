%%% Erlang's own repair of a dets file that was not closed (OTP-20527, mended
%%% in 28.5.0.9): what had grown past the largest object of the file's last
%%% orderly close was thrown away as damaged. Mnesia keeps a table of the type
%%% disc_only_copies in such a file: ejabberd's archive, where it is in Mnesia,
%%% has one key for each person. No patch of ours belongs to it; it is here so
%%% that no image is built on an Erlang without the mend.
-module(dets_repair_tests).

-include_lib("eunit/include/eunit.hrl").

repair_test_() ->
    [{atom_to_list(Type) ++ ", " ++ atom_to_list(What), {timeout, 60, fun() -> grown(Type, What) end}}
     || {Type, What} <- [{bag, one_key}, {bag, many_keys}, {duplicate_bag, one_key}, {set, one_large}]].

grown(Type, What) ->
    File = "/tmp/dets_repair_" ++ os:getpid(),
    Copy = File ++ ".copy",
    Open = fun(F, More) -> {ok, t} = dets:open_file(t, [{file, F}, {type, Type} | More]) end,
    _ = file:delete(File),
    Open(File, []),
    ok = dets:insert(t, {first, 0, <<>>}),
    ok = dets:close(t),
    %% used again, and copied as a killed server leaves it
    Open(File, [{auto_save, infinity}]),
    [ok = dets:insert(t, O) || O <- objects(What)],
    %% (to read all of it writes what still waits, and does not mark the file as closed, as dets:sync/1 would)
    Count = fun() -> dets:foldl(fun(_, N) -> N + 1 end, 0, t) end,
    All = 1 + length(objects(What)),
    ?assertEqual(All, Count()),
    {ok, _} = file:copy(File, Copy),
    ok = dets:close(t),
    ?assertMatch({error, {needs_repair, _}}, dets:open_file(t, [{file, Copy}, {type, Type}, {repair, false}])),
    Open(Copy, []),
    There = Count(),
    ok = dets:close(t),
    [ok = file:delete(F) || F <- [File, Copy]],
    ?assertEqual(All, There).

objects(one_key) -> [{ann, N, binary:copy(<<"x">>, 300)} || N <- lists:seq(1, 2000)];
objects(many_keys) -> [{N rem 50, N, binary:copy(<<"x">>, 300)} || N <- lists:seq(1, 2000)];
objects(one_large) -> [{ann, 1, binary:copy(<<"x">>, 200000)}].
