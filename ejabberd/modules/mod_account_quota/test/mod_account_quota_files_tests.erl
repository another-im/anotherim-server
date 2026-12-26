%%% The guard, with mod_http_upload on a directory of its own: a hollow file is
%%% refused, whole ones of every size go out as mod_http_upload has it.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_account_quota_files_tests).

-include_lib("eunit/include/eunit.hrl").
-include("ejabberd_http.hrl").

-define(MARK, <<0, "hollow, in S3", 0, 1>>).

get(Dir, Name, Content) ->
    Path = filename:join(Dir, Name),
    ok = file:write_file(Path, Content),
    guard({200, [], {file, list_to_binary(Path), []}}).

%% guard/1 is exported with TEST
guard(Answer) -> mod_account_quota_files:guard(Answer).

files_test() ->
    Dir = filename:join("/tmp", "files-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Dir),
    P = binary:copy(<<"p">>, 4096),
    [?assertMatch({200, _, {file, _, _}}, get(Dir, "whole", C))
     || C <- [<<>>, <<"x">>, P, <<P/binary, 0>>, <<P/binary, 0, "hollow, in S3", 0>>, <<P/binary, 0, "hollow, in S3", 0, 2, "x">>,
	      <<?MARK/binary, P/binary, P/binary>>, <<P/binary, P/binary, ?MARK/binary>>]],
    [?assertMatch({503, _, _}, get(Dir, "hollow", C)) || C <- [<<P/binary, ?MARK/binary>>, <<P/binary, ?MARK/binary, 0:80000>>]],
    ?assertMatch({503, _, _}, guard({200, [], {file, list_to_binary(filename:join(Dir, "none")), []}})),
    ?assertMatch({503, _, _}, guard({200, [], {file, list_to_binary(Dir)}})),
    %% opens, and cannot be read at the mark's place: EIO
    ?assertMatch({503, _, _}, guard({200, [], {file, <<"/proc/self/mem">>, []}})),
    ?assertEqual({404, [], <<"no">>}, guard({404, [], <<"no">>})),
    ok = file:del_dir_r(Dir).

%% what came in: one with the mark goes, with its directory; one that cannot be read stays
received_test() ->
    Dir = filename:join("/tmp", "files-" ++ integer_to_list(erlang:unique_integer([positive]))),
    P = binary:copy(<<"p">>, 4096),
    Up = fun(Got) ->
		 mod_account_quota_files:upload(fun([], #request{method = 'PUT'}) -> {201, [], <<>>};
						   ([], #request{method = 'GET'}) -> Got
						end, [], #request{method = 'PUT'})
	 end,
    Put = fun(Content) ->
		  ok = file:make_dir(Dir),
		  Path = filename:join(Dir, "f"),
		  ok = file:write_file(Path, Content),
		  A = Up({200, [], {file, list_to_binary(Path), []}}),
		  {A, filelib:is_file(Dir)}
	  end,
    ?assertMatch({{403, _, _}, false}, Put(<<P/binary, ?MARK/binary, 0:80000>>)),
    ?assertMatch({{201, _, _}, true}, Put(<<P/binary, "content">>)),
    ok = file:del_dir_r(Dir),
    ?assertMatch({201, _, _}, Up({200, [], {file, <<"/proc/self/mem">>, []}})),
    ?assertMatch({201, _, _}, Up({404, [], <<>>})).

others_test() ->
    R = #request{method = 'POST', path = [<<"files">>, <<"a">>, <<"b">>, <<"c">>], host = <<"upload.test">>, ip = {{127, 0, 0, 1}, 1}},
    ?assertMatch({405, _, _}, mod_account_quota_files:process([], R)),
    ?assertMatch({404, _, _}, mod_account_quota_files:process([], R#request{method = 'GET'})),
    ?assertMatch({404, _, _}, mod_account_quota_files:process([], R#request{method = 'PUT'})).
