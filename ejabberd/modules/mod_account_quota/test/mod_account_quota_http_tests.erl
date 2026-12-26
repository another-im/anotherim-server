%%% GET is refused here, whatever is asked for; the rest is mod_http_upload's.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_account_quota_http_tests).

-include_lib("eunit/include/eunit.hrl").
-include("ejabberd_http.hrl").

request(Method) ->
    #request{method = Method, path = [<<"files">>, <<"a">>, <<"b">>, <<"c">>], host = <<"upload.test">>, ip = {{127, 0, 0, 1}, 1}}.

get_test() ->
    ?assertMatch({503, _, _}, mod_account_quota_http:process([], request('GET'))).

put_test() ->
    ?assertMatch({404, _, _}, mod_account_quota_http:process([], request('PUT'))).

others_test() ->
    ?assertMatch({405, _, _}, mod_account_quota_http:process([], request('POST'))).
