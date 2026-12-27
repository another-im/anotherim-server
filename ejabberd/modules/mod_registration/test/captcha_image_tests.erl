%%% captcha_image and the patched ejabberd_captcha (patch 34) on an ejabberd
%%% started in this node with captcha_cmd: captcha_image and the program of
%%% the image itself: the form of a registration, its answer, the web page and
%%% its picture, a room's challenge, the bounds.
-module(captcha_image_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("ejabberd_http.hrl").

-define(HOST, <<"example.com">>).
-define(URL, "https://example.com:5443/captcha/").
-define(ROOM, <<"room@conference.example.com">>).

ejabberd_test_() ->
    {setup,
     fun() ->
	     Dir = test_runner:start_ejabberd(?MODULE),
	     ejabberd_hooks:add(c2s_filter_send, ?HOST, fun caught/1, 1),
	     Dir
     end,
     fun stop/1,
     fun(_) ->
	     [{timeout, 60, {Name, F}}
	      || {Name, F} <- [{"the form has the picture, as Conversations reads it", fun form/0},
			       {"the text registers, in small letters and with spaces too", fun right/0},
			       {"a wrong one does not, and a picture is good for one answer", fun wrong/0},
			       {"no answer, too long a one, none of this form", fun odd/0},
			       {"a registration's page shows the picture and takes nothing", fun page/0},
			       {"a room's page takes the answer", fun room_page/0},
			       {"a room's answer in the client", fun room_client/0},
			       {"five minutes, then it is gone", fun late/0},
			       {"so many a minute for an address, an IPv6 /64 is one", fun many/0},
			       {"a program that does not work", fun broken/0}]]
     end}.

%% (the suites after this one have the same Mnesia)
stop(Dir) ->
    [ejabberd_auth:remove_user(U, ?HOST) || U <- [<<"ann">>, <<"bob">>, <<"dora">>, <<"gus">>]],
    test_runner:stop_ejabberd(Dir).

caught({Pkt, State}) ->
    self() ! {sent, Pkt},
    {stop, {drop, State}}.

send(N, Type, El) ->
    IP = case N of {_, _, _, _, _, _, _, _} -> N; _ -> {192, 0, 2, N} end,
    State = #{server => ?HOST, lserver => ?HOST, lang => <<"en">>, ip => {IP, 40000}},
    _ = ejabberd_hooks:run_fold(c2s_unauthenticated_packet, ?HOST, State,
				[#iq{type = Type, id = <<"i">>, lang = <<"en">>, sub_els = [El]}]),
    receive {sent, #iq{} = IQ} -> IQ after 5000 -> none end.

reason(#iq{type = error} = IQ) -> (xmpp:get_error(IQ))#stanza_error.reason;
reason(#iq{type = result}) -> result.

%% a form asked for from the address N: its fields, its pictures
ask(N) ->
    #iq{type = result, sub_els = [#register{sub_els = Els}]} = send(N, get, #register{}),
    [#xdata{fields = Fields}] = [X || #xdata{} = X <- Els],
    {Fields, [B || #bob_data{} = B <- Els]}.

value(Var, Fields) ->
    case lists:keyfind(Var, #xdata_field.var, Fields) of
	#xdata_field{values = [V | _]} -> V;
	_ -> undefined
    end.

%% what only a person who looks at it knows: the record's fourth element
text(Id) -> element(4, hd(ets:lookup(captcha, Id))).

answer(N, User, Id, Ocr) ->
    F = fun(Var, V) -> #xdata_field{var = Var, values = [V]} end,
    X = #xdata{type = submit, fields = [F(<<"FORM_TYPE">>, ?NS_REGISTER), F(<<"username">>, User),
					F(<<"password">>, <<"secret-1">>), F(<<"challenge">>, Id)
					| [F(<<"ocr">>, Ocr) || Ocr /= none]]},
    reason(send(N, set, #register{xdata = X})).

http(Method, Id, More, Q) ->
    ejabberd_captcha:process([], #request{method = Method, path = [<<"captcha">>, Id | More], q = Q,
					  ip = {{192, 0, 2, 7}, 40000}}).

form() ->
    {Fields, [#bob_data{cid = Cid, type = <<"image/png">>, data = Png}]} = ask(1),
    #xdata_field{sub_els = [_]} = Ocr = lists:keyfind(<<"ocr">>, #xdata_field.var, Fields),
    ?assertMatch(#media{uri = [#media_uri{type = <<"image/png">>, uri = <<"cid:", Cid/binary>>}]},
		 xmpp:get_subtag(Ocr, #media{})),
    ?assertMatch(<<137, "PNG\r\n", 26, "\n", _/binary>>, Png),
    Id = value(<<"challenge">>, Fields),
    ?assertEqual(<<?URL, Id/binary, "/image">>, value(<<"captcha-fallback-url">>, Fields)),
    ?assertEqual(false, lists:keyfind(<<"SHA-256">>, #xdata_field.var, Fields)),
    Text = text(Id),
    ?assertEqual({match, [{0, 6}]}, re:run(Text, "^[ACEFHJKMNPRTWXY379]{6}$")),
    ?assertEqual(nomatch, binary:match(term_to_binary({Fields, Png}), Text)),
    %% the same picture at its address, as often as it is asked for
    {200, Headers, Png} = http('GET', Id, [<<"image">>], []),
    {200, _, Png} = http('GET', Id, [<<"image">>], []),
    ?assertEqual(<<"no-store">>, proplists:get_value(<<"Cache-Control">>, Headers)),
    ?assertEqual(Text, text(Id)).

right() ->
    {F1, _} = ask(2),
    Id = value(<<"challenge">>, F1),
    ?assertEqual(result, answer(2, <<"ann">>, Id, text(Id))),
    ?assert(ejabberd_auth:user_exists(<<"ann">>, ?HOST)),
    {F2, _} = ask(2),
    Id2 = value(<<"challenge">>, F2),
    Small = string:lowercase(text(Id2)),
    ?assertEqual(result, answer(2, <<"bob">>, Id2, <<" ", Small/binary, " ">>)).

wrong() ->
    {F, _} = ask(3),
    Id = value(<<"challenge">>, F), Text = text(Id),
    ?assertEqual('not-allowed', answer(3, <<"carl">>, Id, <<"AAAAA3">>)),
    ?assertEqual('not-allowed', answer(3, <<"carl">>, Id, Text)),
    {F2, _} = ask(3),
    Id2 = value(<<"challenge">>, F2), Text2 = text(Id2),
    ?assertEqual(result, answer(3, <<"dora">>, Id2, Text2)),
    ?assertEqual('not-allowed', answer(3, <<"erin">>, Id2, Text2)),
    ?assertNot(ejabberd_auth:user_exists(<<"carl">>, ?HOST)),
    ?assertNot(ejabberd_auth:user_exists(<<"erin">>, ?HOST)).

odd() ->
    {F, _} = ask(4),
    Id = value(<<"challenge">>, F), Text = text(Id),
    ?assertEqual('bad-request', answer(4, <<"fay">>, Id, none)),
    Long = <<Text/binary, (binary:copy(<<" ">>, 100))/binary>>,
    ?assertEqual('not-allowed', answer(4, <<"fay">>, Id, Long)),
    ?assertEqual('not-allowed', reason(send(4, set, #register{username = <<"fay">>, password = <<"x">>}))),
    ?assertNot(ejabberd_auth:user_exists(<<"fay">>, ?HOST)).

page() ->
    {F, _} = ask(5),
    Id = value(<<"challenge">>, F),
    {200, Headers, Page} = http('GET', Id, [], []),
    Html = fxml:element_to_binary(Page),
    ?assertNotEqual(nomatch, binary:match(Html, <<?URL, Id/binary, "/image">>)),
    ?assertEqual(nomatch, binary:match(Html, <<"<form">>)),
    ?assertEqual(nomatch, binary:match(Html, text(Id))),
    Csp = proplists:get_value(<<"Content-Security-Policy">>, Headers),
    ?assertNotEqual(nomatch, binary:match(Csp, <<"default-src 'none'">>)),
    %% looked at, it is still good
    ?assertEqual(result, answer(5, <<"gus">>, Id, text(Id))),
    ?assertMatch({404, _, _}, http('GET', Id, [], [])),
    ?assertMatch({404, _, _}, http('GET', Id, [<<"image">>], [])).

%% as mod_muc_room does for a join
challenge(User) ->
    {ok, Id, Body, Els} =
	ejabberd_captcha:create_captcha(<<"j">>, jid:decode(?ROOM), jid:decode(<<?ROOM/binary, "/nick">>),
					<<"en">>, {User, ?HOST}, User),
    {Id, Body, Els}.

told() -> receive {captcha_succeed, A} -> {yes, A}; {captcha_failed, A} -> {no, A} after 1000 -> nothing end.

room_page() ->
    {Id, [#text{data = Body}], Els} = challenge(<<"u1">>),
    ?assertNotEqual(nomatch, binary:match(Body, <<?URL, Id/binary>>)),
    ?assertMatch([_], [B || #bob_data{} = B <- Els]),
    {200, _, Page} = http('GET', Id, [], []),
    ?assertNotEqual(nomatch, binary:match(fxml:element_to_binary(Page), <<"<form">>)),
    Text = text(Id),
    _ = http('POST', Id, [], [{<<"id">>, Id}, {<<"key">>, Text}]),
    ?assertEqual({yes, <<"u1">>}, told()),
    ?assertMatch({404, _, _}, http('POST', Id, [], [{<<"id">>, Id}, {<<"key">>, Text}])),
    {Id2, _, _} = challenge(<<"u1">>),
    %% a page's answer without a text is a wrong one
    ?assertMatch({401, _, _}, http('POST', Id2, [], [{<<"id">>, Id2}])),
    ?assertEqual({no, <<"u1">>}, told()).

room_client() ->
    F = fun(Var, V) -> #xdata_field{var = Var, values = [V]} end,
    Reply = fun(Id, Text) ->
		    X = #xdata{type = submit, fields = [F(<<"FORM_TYPE">>, ?NS_CAPTCHA), F(<<"challenge">>, Id), F(<<"ocr">>, Text)]},
		    reason(ejabberd_captcha:process_iq(#iq{type = set, id = <<"a">>, lang = <<"en">>, from = jid:make(<<"u">>, ?HOST),
							   to = jid:decode(?ROOM), sub_els = [#xcaptcha{xdata = X}]}))
	    end,
    {Id, _, _} = challenge(<<"u2">>),
    ?assertEqual(result, Reply(Id, text(Id))),
    ?assertEqual({yes, <<"u2">>}, told()),
    {Id2, _, _} = challenge(<<"u2">>),
    ?assertEqual('not-allowed', Reply(Id2, <<"no">>)),
    ?assertEqual({no, <<"u2">>}, told()).

late() ->
    {Id, _, _} = challenge(<<"u3">>),
    [C] = ets:lookup(captcha, Id),
    [Timer] = [T || T <- tuple_to_list(C), is_reference(T)],
    Left = erlang:read_timer(Timer),
    ?assert(Left > 290000 andalso Left =< 300000),
    ejabberd_captcha ! {remove_id, Id},
    ?assertEqual({no, <<"u3">>}, told()),
    ?assertMatch({404, _, _}, http('GET', Id, [], [])).

%% (captcha_limit: 8 in captcha_image_tests.yml)
many() ->
    [ask({16#2001, 16#db8, 0, 1, 0, 0, 0, N}) || N <- lists:seq(1, 8)],
    ?assertEqual('resource-constraint', reason(send({16#2001, 16#db8, 0, 1, 9, 9, 9, 9}, get, #register{}))),
    ask({16#2001, 16#db8, 0, 2, 0, 0, 0, 1}),
    %% IPv4 on a listener for both kinds: each address by itself
    [ask({0, 0, 0, 0, 0, 16#ffff, 16#c633, 16#6401}) || _ <- lists:seq(1, 8)],
    ?assertEqual('resource-constraint', reason(send({0, 0, 0, 0, 0, 16#ffff, 16#c633, 16#6401}, get, #register{}))),
    ask({0, 0, 0, 0, 0, 16#ffff, 16#c633, 16#6402}).

broken() ->
    Try = fun(Program) ->
		  os:putenv("CAPTCHA_IMAGE", Program),
		  R = captcha_image:create_image(<<"123456">>),
		  os:unsetenv("CAPTCHA_IMAGE"),
		  R
	  end,
    Script = fun(Text) ->
		     File = "/tmp/captcha_image_tests.sh",
		     ok = file:write_file(File, ["#!/bin/sh\n", Text, "\n"]),
		     ok = file:change_mode(File, 8#755),
		     File
	     end,
    ?assertEqual({error, malformed_image}, Try("/nowhere/captcha-image")),
    ?assertEqual({error, malformed_image}, Try(Script("exit 1"))),
    ?assertEqual({error, malformed_image}, Try(Script("echo ABCDEF; echo no picture"))),
    ?assertEqual({error, efbig}, Try(Script("head -c 70000 /dev/zero"))),
    ?assertEqual({error, timeout}, Try(Script("sleep 7"))),
    {ok, <<"image/png">>, One, _} = captcha_image:create_image(<<"123456">>),
    {ok, <<"image/png">>, Two, _} = captcha_image:create_image(<<"123456">>),
    ?assertNotEqual(One, Two).
