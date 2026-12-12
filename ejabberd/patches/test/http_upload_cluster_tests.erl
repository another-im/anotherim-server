%%% ../ejabberd-http-upload-cluster-slot.patch in an ejabberd started in
%%% this node (mod_http_upload, its files in the test's directory): a PUT
%%% to a slot this node gave is stored (201), once; a PUT to a slot no node
%%% gave, after the others were asked (none here), is refused (403); a
%%% wrong size is refused (413). A slot another node gave is checked live
%%% by make test-cluster.
-module(http_upload_cluster_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("ejabberd_http.hrl").

-define(HOST, <<"example.com">>).

http_upload_cluster_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{"a slot of this node's: stored once", fun own_slot/0},
	      {"a slot no node gave: refused", fun no_slot/0},
	      {"a wrong size: refused", fun wrong_size/0}]
     end}.

%% A slot for Size bytes, asked as ann's client asks it: the PUT URL's path.
slot(Size) ->
    SID = {erlang:timestamp(), self()},
    ejabberd_sm:open_session(SID, <<"ann">>, ?HOST, <<"r">>, 0, []),
    IQ = #iq{type = get, id = <<"s1">>, from = jid:make(<<"ann">>, ?HOST, <<"r">>),
	     to = jid:make(<<"upload.", ?HOST/binary>>),
	     sub_els = [#upload_request_0{filename = <<"a.txt">>, size = Size,
					  'content-type' = <<"text/plain">>, xmlns = ?NS_HTTP_UPLOAD_0}]},
    ejabberd_router:route(IQ),
    receive
	{route, #iq{type = result, sub_els = [El]}} ->
	    #upload_slot_0{put = Put} = xmpp:decode(El),
	    ejabberd_sm:close_session(SID, <<"ann">>, ?HOST, <<"r">>),
	    #{path := Path} = uri_string:parse(Put),
	    tl(binary:split(Path, <<"/">>, [global]))
    after 3000 -> error(no_slot)
    end.

do_put(Path, Body) ->
    {Code, _, _} = mod_http_upload:process(Path, #request{method = 'PUT', host = ?HOST, path = Path,
							  ip = {{127, 0, 0, 1}, 4000}, length = byte_size(Body),
							  data = Body, headers = [], q = [], raw_path = <<>>}),
    Code.

own_slot() ->
    Path = slot(5),
    ?assertEqual(201, do_put(Path, <<"hello">>)),
    ?assertEqual(403, do_put(Path, <<"hello">>)).

no_slot() ->
    ?assertEqual(403, do_put([<<"upload">>, <<"x">>, <<"y">>, <<"a.txt">>], <<"hello">>)).

wrong_size() ->
    Path = slot(5),
    ?assertEqual(413, do_put(Path, <<"hello!">>)).
