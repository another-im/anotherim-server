%%% ../ejabberd-http-upload-delete.patch in an ejabberd started in this
%%% node: who uploaded a file deletes it by its GET URL, from any client,
%%% its hook run before; another's is forbidden; once more, and a file that
%%% never was: not found; no or a malformed URL; nothing outside the asker's own
%%% directory is reached; announced only where it is on and works, and off
%%% unless it is turned on.
-module(http_upload_delete_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("ejabberd_http.hrl").

-export([hook/4]).

-define(HOST, <<"example.com">>).
-define(NS, <<"urn:xmpp:http:upload:delete:0">>).
-define(FORBIDDEN, {'forbidden', auth}).
-define(NONE, {'item-not-found', cancel}).

http_upload_delete_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{"by its uploader, from another client", fun own/0},
	      {"by nobody else", fun others/0},
	      {"what is no file's URL", fun urls/0},
	      {"a name in any script, however the URL is written", fun names/0},
	      {"announced where it works", fun announced/0}]
     end}.

%% From's IQ to its host's upload service, and the answer.
ask(#jid{luser = U, lserver = S, lresource = R} = From, Type, El) ->
    SID = {erlang:timestamp(), self()},
    ejabberd_sm:open_session(SID, U, S, R, 0, []),
    ejabberd_router:route(#iq{type = Type, id = <<"i">>, from = From, to = jid:make(<<"upload.", S/binary>>), sub_els = [El]}),
    receive
	{route, #iq{id = <<"i">>} = Answer} ->
	    ejabberd_sm:close_session(SID, U, S, R),
	    Answer
    after 3000 -> error(no_answer)
    end.

jid(U) -> jid:make(U, ?HOST, <<"phone">>).

%% A file of U's stored: its GET URL and its path on the disk.
stored(U, Name) ->
    #iq{type = result, sub_els = [El]} =
	ask(jid(U), get, #upload_request_0{filename = Name, size = 5, 'content-type' = <<"text/plain">>, xmlns = ?NS_HTTP_UPLOAD_0}),
    #upload_slot_0{put = Put, get = Get} = xmpp:decode(El),
    <<"https://example.com:5443/", Rest/binary>> = Put,
    Path = binary:split(Rest, <<"/">>, [global]),
    {201, _, _} = mod_http_upload:process(Path, #request{method = 'PUT', host = ?HOST, path = Path, ip = {{127, 0, 0, 1}, 4000},
							length = 5, data = <<"hello">>, headers = [], q = [], raw_path = <<>>}),
    {Get, filename:join([mod_http_upload_opt:docroot(?HOST) | tl(Path)])}.

delete(From, URL) ->
    outcome(ask(From, set, #xmlel{name = <<"delete">>, attrs = [{<<"xmlns">>, ?NS} | [{<<"url">>, URL} || URL /= none]]})).

outcome(#iq{type = result, sub_els = []}) -> ok;
outcome(#iq{type = error} = IQ) ->
    #stanza_error{reason = Reason, type = Type} = xmpp:get_error(IQ),
    {Reason, Type}.

hook(Host, #jid{luser = U}, UserDir, Rand) ->
    persistent_term:put(?MODULE, {Host, U, filelib:is_dir(filename:join(UserDir, Rand))}).

own() ->
    {URL, File} = stored(<<"ann">>, <<"a.txt">>),
    ?assertMatch(<<"https://get.example.com/files/", _/binary>>, URL),
    ejabberd_hooks:add(http_upload_delete_file, ?HOST, ?MODULE, hook, 50),
    ?assertEqual(ok, delete(jid:make(<<"ann">>, ?HOST, <<"laptop">>), URL)),
    ejabberd_hooks:delete(http_upload_delete_file, ?HOST, ?MODULE, hook, 50),
    ?assertEqual({?HOST, <<"ann">>, true}, persistent_term:get(?MODULE)),
    ?assertNot(filelib:is_file(filename:dirname(File))),
    ?assertEqual(?NONE, delete(jid(<<"ann">>), URL)).

others() ->
    {URL, File} = stored(<<"ann">>, <<"a.txt">>),
    ?assertEqual(?FORBIDDEN, delete(jid(<<"eve">>), URL)),
    ?assertEqual(?NONE, delete(jid(<<"eve">>), <<URL/binary, "x">>)),
    ?assert(filelib:is_file(File)).

urls() ->
    {URL, File} = stored(<<"ann">>, <<"a.txt">>),
    Ann = jid(<<"ann">>),
    [?assertEqual({'bad-request', modify}, delete(Ann, U)) || U <- [none, <<>>, <<"a.txt">>, <<"https://get.example.com/files/%zz/b/c">>]],
    Base = filename:dirname(filename:dirname(URL)),
    [?assertEqual(?NONE, delete(Ann, U))
     || U <- [<<"https://elsewhere.example/a/b/c">>, <<"http://get.example.com/files/a/b/c">>, filename:dirname(URL), Base,
	      <<Base/binary, "/../a.txt">>, <<Base/binary, "/./a.txt">>, <<Base/binary, "/%2e%2e/a.txt">>, <<Base/binary, "/x%2f../a.txt">>,
	      <<URL/binary, "/">>, <<URL/binary, "%00">>, <<URL/binary, "?x">>]],
    ?assert(filelib:is_file(File)),
    %% another request to the service is as before
    ?assertEqual({'service-unavailable', cancel}, outcome(ask(Ann, set, #xmlel{name = <<"delete">>, attrs = [{<<"xmlns">>, <<"urn:other">>}]}))),
    ?assertEqual({'service-unavailable', cancel}, outcome(ask(Ann, set, #xmlel{name = <<"other">>, attrs = [{<<"xmlns">>, ?NS}]}))).

names() ->
    {URL, _} = stored(<<"ann">>, <<"кот 1.jpg"/utf8>>),
    ?assertEqual(ok, delete(jid(<<"ann">>), URL)),
    {URL2, _} = stored(<<"ann">>, <<"кот 1.jpg"/utf8>>),
    ?assertEqual(ok, delete(jid(<<"ann">>), <<(filename:dirname(URL2))/binary, "/", (uri_string:quote(filename:basename(URL2)))/binary>>)).

announced() ->
    F = fun(Host) ->
		#iq{type = result, sub_els = [El]} = ask(jid:make(<<"ann">>, Host, <<"r">>), get, #disco_info{}),
		#disco_info{features = Fs} = xmpp:decode(El),
		lists:member(?NS, Fs)
	end,
    ?assertEqual([true, false, false, false], [F(H) || H <- [?HOST, <<"node.example">>, <<"ext.example">>, <<"off.example">>]]),
    %% elsewhere the answer is that to any request the service does not know
    [begin
	 Del = #xmlel{name = <<"delete">>, attrs = [{<<"xmlns">>, ?NS}, {<<"url">>, <<"https://", H/binary, "/up/ann/b/c">>}]},
	 ?assertEqual({'service-unavailable', cancel}, outcome(ask(jid:make(<<"ann">>, H, <<"r">>), set, Del)))
     end || H <- [<<"node.example">>, <<"ext.example">>, <<"off.example">>]].
