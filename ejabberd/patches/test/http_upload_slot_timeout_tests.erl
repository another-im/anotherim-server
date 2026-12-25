%%% ../ejabberd-http-upload-slot-timeout.patch in an ejabberd started in
%%% this node: with slot_timeout 1s a slot not used within a second is
%%% refused (403), and an upload that began within it is stored however
%%% long it takes (201). Without the option a slot is good for five hours.
-module(http_upload_slot_timeout_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("ejabberd_http.hrl").

-define(HOST, <<"example.com">>).

default_test() ->
    ?assertEqual(timer:hours(5), proplists:get_value(slot_timeout, mod_http_upload:mod_options(?HOST))).

slot_timeout_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{"a slot not used in time: refused", {timeout, 20, fun unused/0}},
	      {"a slow upload is not cut", {timeout, 20, fun slow/0}}]
     end}.

slot(Size) ->
    SID = {erlang:timestamp(), self()},
    ejabberd_sm:open_session(SID, <<"ann">>, ?HOST, <<"r">>, 0, []),
    ejabberd_router:route(
      #iq{type = get, id = <<"s1">>, from = jid:make(<<"ann">>, ?HOST, <<"r">>),
	  to = jid:make(<<"upload.", ?HOST/binary>>),
	  sub_els = [#upload_request_0{filename = <<"a.txt">>, size = Size,
				       'content-type' = <<"text/plain">>, xmlns = ?NS_HTTP_UPLOAD_0}]}),
    receive
	{route, #iq{type = result, sub_els = [El]}} ->
	    #upload_slot_0{put = Put} = xmpp:decode(El),
	    ejabberd_sm:close_session(SID, <<"ann">>, ?HOST, <<"r">>),
	    #{path := Path} = uri_string:parse(Put),
	    tl(binary:split(Path, <<"/">>, [global]))
    after 3000 -> error(no_slot)
    end.

do_put(Path, Request) ->
    {Code, _, _} = mod_http_upload:process(
		     Path, Request#request{method = 'PUT', host = ?HOST, path = Path, ip = {{127, 0, 0, 1}, 4000},
					   length = 5, headers = [], q = [], raw_path = <<>>}),
    Code.

unused() ->
    Path = slot(5),
    timer:sleep(1500),
    ?assertEqual(403, do_put(Path, #request{data = <<"hello">>})).

slow() ->
    Path = slot(5),
    {ok, L} = gen_tcp:listen(0, [binary, {active, false}, {ip, {127, 0, 0, 1}}]),
    {ok, Port} = inet:port(L),
    spawn_link(fun() ->
		       {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary]),
		       [begin timer:sleep(700), ok = gen_tcp:send(S, C) end || C <- [<<"e">>, <<"l">>, <<"l">>, <<"o">>]],
		       timer:sleep(3000)
	       end),
    {ok, S} = gen_tcp:accept(L),
    ?assertEqual(201, do_put(Path, #request{data = <<"h">>, sockmod = gen_tcp, socket = S})).
