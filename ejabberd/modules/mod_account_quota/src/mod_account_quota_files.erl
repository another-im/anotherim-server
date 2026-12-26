%%% mod_http_upload's web address with a guard: a file whose content went to
%%% a store (UPLOAD_STORE=s3, docs/uploads.md) lies in the uploads' directory
%%% hollow, zeros but for its first page and a mark behind it, and is never
%%% given out for content, whatever the settings of this node say. Nobody can
%%% send such a one either. In
%%% ejabberd.yml it stands in mod_http_upload's place:
%%%
%%%   request_handlers:
%%%     /files: mod_account_quota_files
%%%
%%% mod_http_upload answers everything, and names the file ejabberd_http then
%%% sends by itself (sendfile): the mark is looked for in that very file.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_account_quota_files).

-export([process/2, upload/2]).
-ifdef(TEST).
-export([guard/1, upload/3]).
-endif.

-include("ejabberd_http.hrl").

%% Where the mark lies and how it begins: components/s3uploads/proxy/files.go.
-define(PAGE, 4096).
-define(MARK, <<0, "hollow, in S3", 0, 1>>).

-spec process([binary()], #request{}) -> term().
process(LocalPath, #request{method = 'GET'} = Request) ->
    guard(mod_http_upload:process(LocalPath, Request));
process(LocalPath, #request{method = 'PUT'} = Request) ->
    upload(LocalPath, Request);
process(LocalPath, Request) ->
    mod_http_upload:process(LocalPath, Request).

%% An upload that has the mark is not kept: nobody could be given it. Where it
%% lies mod_http_upload says, asked for it.
-spec upload([binary()], #request{}) -> term().
upload(LocalPath, Request) ->
    upload(fun mod_http_upload:process/2, LocalPath, Request).

upload(Process, LocalPath, Request) ->
    case Process(LocalPath, Request) of
	Answer when element(1, Answer) == 201 ->
	    received(Answer, Process(LocalPath, Request#request{method = 'GET'}));
	Answer ->
	    Answer
    end.

received(Answer, {_, _, Body}) when element(1, Body) == file ->
    Path = element(2, Body),
    case look(Path) of
	hollow ->
	    _ = file:delete(Path),
	    _ = file:del_dir(filename:dirname(Path)),
	    {403, [{<<"Content-Type">>, <<"text/plain">>}, {<<"Access-Control-Allow-Origin">>, <<"*">>}],
	     <<"This file has the mark of one whose content is elsewhere\n">>};
	_ -> Answer
    end;
received(Answer, _) ->
    Answer.

guard({_, _, Body} = Answer) when element(1, Body) == file ->
    case look(element(2, Body)) of
	content -> Answer;
	_ -> mod_account_quota_http:away()
    end;
guard(Answer) ->
    Answer.

look(Path) ->
    case file:open(Path, [read, raw, binary]) of
	{ok, Fd} ->
	    Read = file:pread(Fd, ?PAGE, byte_size(?MARK)),
	    _ = file:close(Fd),
	    case Read of
		{ok, ?MARK} -> hollow;
		{ok, _} -> content;
		eof -> content;
		{error, _} -> unknown
	    end;
	{error, _} ->
	    unknown
    end.
