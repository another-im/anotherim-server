%%% mod_http_upload's web address for a server whose files another program
%%% gives out (UPLOAD_STORE=s3, docs/uploads.md): everything goes on to
%%% mod_http_upload but GET. A file there may be hollow, its content in a
%%% store, and mod_http_upload would send zeros for it, on whatever port it is
%%% asked. In ejabberd.yml it stands in mod_http_upload's place:
%%%
%%%   request_handlers:
%%%     /files: mod_account_quota_http
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_account_quota_http).

-export([process/2, away/0]).

-include("ejabberd_http.hrl").

-spec process([binary()], #request{}) -> term().
process(_LocalPath, #request{method = 'GET'}) ->
    away();
process(LocalPath, #request{method = 'PUT'} = Request) ->
    mod_account_quota_files:upload(LocalPath, Request);
process(LocalPath, Request) ->
    mod_http_upload:process(LocalPath, Request).

-spec away() -> term().
away() ->
    {503, [{<<"Content-Type">>, <<"text/plain">>}, {<<"Retry-After">>, <<"60">>}, {<<"Access-Control-Allow-Origin">>, <<"*">>}],
     <<"Files are given out at the upload address alone\n">>}.
