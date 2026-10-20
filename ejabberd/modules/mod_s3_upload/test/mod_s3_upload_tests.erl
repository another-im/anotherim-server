%%% mod_s3_upload's tests: the signature against AWS's own example, the
%%% names and URLs, then the service on an ejabberd started in this node,
%%% asked as a client would ask it. That a store takes what it signs is
%%% tests/upload.sh, against RustFS.
-module(mod_s3_upload_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(HOST, <<"example.com">>).
-define(SERVICE, <<"upload.example.com">>).
-define(ANN, <<"ann@example.com/phone">>).
-define(EVE, <<"eve@example.net/x">>).
-define(BUCKET, <<"https://files.example.com/upload/">>).

-record(state, {server_host, jids, name, access, max_size, bucket_url, get_url,
		region, key_id, secret, ttl}).

j(S) -> jid:decode(S).

state() ->
    #state{server_host = ?HOST, jids = [?SERVICE], name = <<"File upload">>, access = all,
	   max_size = 1000, bucket_url = ?BUCKET, get_url = ?BUCKET, region = <<"us-east-1">>,
	   key_id = <<"key">>, secret = <<"secret">>, ttl = 600}.

query_params(URL) ->
    #{query := Q} = uri_string:parse(URL),
    maps:from_list(uri_string:dissect_query(Q)).

%%--------------------------------------------------------------------
%% Signing
%%--------------------------------------------------------------------
%% The presigned GET in AWS's documentation of the query-string form
%% (sigv4-query-string-auth.html, "An example"): the same key, time and
%% URL must give its signature.
aws_example_test() ->
    State = (state())#state{key_id = <<"AKIAIOSFODNN7EXAMPLE">>,
			    secret = <<"wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY">>, ttl = 86400},
    Now = calendar:datetime_to_gregorian_seconds({{2013, 5, 24}, {0, 0, 0}})
	- calendar:datetime_to_gregorian_seconds({{1970, 1, 1}, {0, 0, 0}}),
    URL = mod_s3_upload:presign(<<"GET">>, <<"https://examplebucket.s3.amazonaws.com/test.txt">>, [], State, Now),
    ?assertEqual(<<"https://examplebucket.s3.amazonaws.com/test.txt"
		   "?X-Amz-Algorithm=AWS4-HMAC-SHA256"
		   "&X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20130524%2Fus-east-1%2Fs3%2Faws4_request"
		   "&X-Amz-Date=20130524T000000Z&X-Amz-Expires=86400&X-Amz-SignedHeaders=host"
		   "&X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404">>,
		 URL).

host_test() ->
    H = fun(URL) -> mod_s3_upload:host(uri_string:parse(URL)) end,
    ?assertEqual(<<"s3.example.com">>, H(<<"https://s3.example.com/b/">>)),
    ?assertEqual(<<"s3.example.com">>, H(<<"https://s3.example.com:443/b/">>)),
    ?assertEqual(<<"s3.example.com">>, H(<<"http://s3.example.com:80/b/">>)),
    ?assertEqual(<<"127.0.0.1:9000">>, H(<<"http://127.0.0.1:9000/b/">>)),
    ?assertEqual(<<"s3.example.com:8443">>, H(<<"https://s3.example.com:8443/b/">>)).

encode_test() ->
    ?assertEqual(<<"a-b.c_d~e%20f%2Bg%2Fh">>, mod_s3_upload:encode(<<"a-b.c_d~e f+g/h">>, query)),
    ?assertEqual(<<"a/b%3D%26">>, mod_s3_upload:encode(<<"a/b=&">>, path)),
    ?assertEqual(<<"%D1%84">>, mod_s3_upload:encode(<<"ф"/utf8>>, path)).

%%--------------------------------------------------------------------
%% Slots
%%--------------------------------------------------------------------
slot_test() ->
    {Put, Get} = mod_s3_upload:slot(<<"my photo (1).jpg">>, 123, state(), 1700000000),
    %% the key: 32 hex digits of randomness, then the name, encoded
    {match, [Rand]} = re:run(Get, "^https://files.example.com/upload/([0-9a-f]{32})/my%20photo%20%281%29.jpg$",
			     [{capture, all_but_first, binary}]),
    ?assertMatch(<<"https://files.example.com/upload/", Rand:32/binary, "/my%20photo%20%281%29.jpg?", _/binary>>, Put),
    Q = query_params(Put),
    ?assertEqual(<<"content-length;host">>, maps:get(<<"X-Amz-SignedHeaders">>, Q)),
    ?assertEqual(<<"key/20231114/us-east-1/s3/aws4_request">>, maps:get(<<"X-Amz-Credential">>, Q)),
    ?assertEqual(<<"20231114T221320Z">>, maps:get(<<"X-Amz-Date">>, Q)),
    ?assertEqual(<<"600">>, maps:get(<<"X-Amz-Expires">>, Q)),
    ?assertEqual(64, byte_size(maps:get(<<"X-Amz-Signature">>, Q))),
    %% nothing in the URL names the uploader, and no two slots share a key
    {_, Get2} = mod_s3_upload:slot(<<"my photo (1).jpg">>, 123, state(), 1700000000),
    ?assertNotEqual(Get, Get2),
    %% the size is signed: another size, another signature
    {Put3, _} = mod_s3_upload:slot(<<"a">>, 124, state(), 1700000000),
    {Put4, _} = mod_s3_upload:slot(<<"a">>, 125, state(), 1700000000),
    ?assertNotEqual(maps:get(<<"X-Amz-Signature">>, query_params(Put3)),
		    maps:get(<<"X-Amz-Signature">>, query_params(Put4))),
    %% downloads from elsewhere
    {_, Get5} = mod_s3_upload:slot(<<"a">>, 1, (state())#state{get_url = <<"https://cdn.example.com/">>}, 0),
    ?assertMatch(<<"https://cdn.example.com/", _:32/binary, "/a">>, Get5).

safe_name_test() ->
    S = fun mod_s3_upload:safe_name/1,
    ?assertEqual(<<"photo.jpg">>, S(<<"photo.jpg">>)),
    ?assertEqual(<<".._etc_passwd">>, S(<<"../etc/passwd">>)),
    ?assertEqual(<<"a_b_c_d">>, S(<<"a\\b\nc", 127, "d">>)),
    ?assertEqual(<<"file">>, S(<<>>)),
    ?assertEqual(<<"file">>, S(<<".">>)),
    ?assertEqual(<<"file">>, S(<<"..">>)),
    ?assertEqual(<<"фото.jpg"/utf8>>, S(<<"фото.jpg"/utf8>>)),
    Long = S(binary:copy(<<"я"/utf8>>, 300)),
    ?assertEqual(100, string:length(Long)),
    ?assertEqual(Long, unicode:characters_to_binary(Long)).

slash_test() ->
    ?assertEqual(<<"https://a/b/">>, mod_s3_upload:slash(<<"https://a/b">>)),
    ?assertEqual(<<"https://a/b/">>, mod_s3_upload:slash(<<"https://a/b/">>)).

%%--------------------------------------------------------------------
%% On a running ejabberd
%%--------------------------------------------------------------------
ejabberd_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 30, {Name, F}}
	      || {Name, F} <- [{"the module's options", fun options/0},
			       {"the service in the domain's disco#items", fun discovered/0},
			       {"disco#info: the namespace and the size limit", fun disco_info/0},
			       {"a slot", fun slot/0},
			       {"too large", fun too_large/0},
			       {"not a local user", fun forbidden/0},
			       {"the Telegram gateway's JIDs", fun gateway/0},
			       {"what is not a slot request", fun other_requests/0},
			       {"reload moves the service", fun reload/0}]]
     end}.

%% Ann's session is this process: what the service answers her comes here.
ask(From, Query) ->
    #jid{luser = U, lserver = S, lresource = R} = j(From),
    ejabberd_sm:open_session({erlang:timestamp(), self()}, U, S, R, 0, []),
    ejabberd_router:route(#iq{type = get, id = <<"q1">>, from = j(From), to = j(?SERVICE),
			      sub_els = [Query]}),
    receive
	{route, #iq{id = <<"q1">>, type = result} = IQ} -> xmpp:decode_els(IQ);
	{route, #iq{id = <<"q1">>} = IQ} -> IQ
    after 2000 -> timeout
    end.

options() ->
    ?assertMatch(#{desc := _, opts := [_ | _]}, mod_s3_upload:mod_doc()),
    Opts = mod_s3_upload:mod_options(?HOST),
    ?assertEqual([<<"upload.example.com">>], proplists:get_value(hosts, Opts)),
    [?assert(is_function(mod_s3_upload:mod_opt_type(O))) || {O, _} <- Opts],
    ?assertEqual([], mod_s3_upload:depends(?HOST, [])),
    Proc = gen_mod:get_module_proc(?HOST, mod_s3_upload),
    ?assertEqual({error, badarg}, gen_server:call(Proc, anything)),
    gen_server:cast(Proc, anything),
    Proc ! anything,
    ?assert(is_process_alive(whereis(Proc))).

discovered() ->
    #iq{type = result, sub_els = [#disco_items{items = Items}]} =
	mod_disco:process_local_iq_items(#iq{type = get, from = j(?ANN), to = j(?HOST),
					     sub_els = [#disco_items{}]}),
    ?assert(lists:member(j(?SERVICE), [J || #disco_item{jid = J} <- Items])).

disco_info() ->
    #iq{type = result, sub_els = [#disco_info{identities = [Id], features = Fs, xdata = [X]}]} =
	ask(?ANN, #disco_info{}),
    ?assertMatch(#identity{category = <<"store">>, type = <<"file">>, name = <<"Uploads">>}, Id),
    ?assert(lists:member(?NS_HTTP_UPLOAD_0, Fs)),
    ?assertEqual([[?NS_HTTP_UPLOAD_0], [<<"1000">>]],
		 [Vs || #xdata_field{var = V, values = Vs} <- X#xdata.fields,
			V == <<"FORM_TYPE">> orelse V == <<"max-file-size">>]),
    ?assertMatch(#iq{type = result, sub_els = [#disco_items{items = []}]}, ask(?ANN, #disco_items{})).

slot() ->
    #iq{type = result, sub_els = [#upload_slot_0{put = Put, get = Get}]} =
	ask(?ANN, #upload_request_0{filename = <<"a b.txt">>, size = 1000, xmlns = ?NS_HTTP_UPLOAD_0}),
    ?assertMatch(<<"http://127.0.0.1:9000/upload/", _:32/binary, "/a%20b.txt">>, Get),
    ?assertMatch(<<Get:(byte_size(Get))/binary, "?", _/binary>>, Put),
    ?assertMatch(<<"key-id/", _/binary>>, maps:get(<<"X-Amz-Credential">>, query_params(Put))).

too_large() ->
    #iq{type = error} = IQ =
	ask(?ANN, #upload_request_0{filename = <<"a">>, size = 1001, xmlns = ?NS_HTTP_UPLOAD_0}),
    #stanza_error{reason = 'not-acceptable', sub_els = [TooLarge]} = xmpp:get_error(IQ),
    ?assertMatch(#upload_file_too_large{'max-file-size' = 1000}, xmpp:decode(TooLarge)).

forbidden() ->
    Eve = <<"example.net">>,
    ok = ejabberd_router:register_route(Eve, ?HOST),
    ejabberd_router:route(#iq{type = get, id = <<"q2">>, from = j(?EVE), to = j(?SERVICE),
			      sub_els = [#upload_request_0{filename = <<"a">>, size = 1,
							   xmlns = ?NS_HTTP_UPLOAD_0}]}),
    receive {route, #iq{id = <<"q2">>} = IQ} ->
	    ?assertMatch(#stanza_error{reason = 'forbidden'}, xmpp:get_error(IQ))
    after 2000 -> error(timeout)
    end,
    ejabberd_router:unregister_route(Eve).

%% The access rule ejabberd.yml gives the module lets the Telegram gateway
%% (the component telegram.<domain>) ask for a slot as one of its peers,
%% and no other component.
gateway() ->
    Request = #upload_request_0{filename = <<"sticker.webp">>, size = 999,
				'content-type' = <<"image/webp">>, xmlns = ?NS_HTTP_UPLOAD_0},
    Ask = fun(Domain, Id) ->
		  ok = ejabberd_router:register_route(Domain, ?HOST),
		  From = jid:make(<<"1001">>, Domain, <<>>),
		  ejabberd_router:route(#iq{type = get, id = Id, from = From, to = j(?SERVICE),
					    sub_els = [Request]}),
		  receive {route, #iq{id = Id} = IQ} ->
			  ejabberd_router:unregister_route(Domain),
			  IQ
		  after 2000 -> error(timeout)
		  end
	  end,
    #iq{type = result} = Slot = xmpp:decode_els(Ask(<<"telegram.example.com">>, <<"g1">>)),
    #iq{sub_els = [#upload_slot_0{get = Get}]} = Slot,
    ?assertMatch(<<"http://127.0.0.1:9000/upload/", _:32/binary, "/sticker.webp">>, Get),
    ?assertMatch(#stanza_error{reason = 'forbidden'},
		 xmpp:get_error(Ask(<<"irc.example.com">>, <<"g2">>))).

other_requests() ->
    Err = fun(#iq{type = error} = IQ) -> (xmpp:get_error(IQ))#stanza_error.reason end,
    ?assertEqual('service-unavailable', Err(ask(?ANN, #ping{}))),
    ?assertEqual('service-unavailable', Err(ask(?ANN, #disco_info{node = <<"x">>}))),
    %% a request the codec refuses: no filename
    ?assertEqual('bad-request',
		 Err(ask(?ANN, #xmlel{name = <<"request">>,
				      attrs = [{<<"xmlns">>, ?NS_HTTP_UPLOAD_0}, {<<"size">>, <<"1">>}]}))),
    %% a set, and an answer the service did not ask for
    #jid{luser = U, lserver = S, lresource = R} = j(?ANN),
    ejabberd_sm:open_session({erlang:timestamp(), self()}, U, S, R, 0, []),
    ejabberd_router:route(#iq{type = set, id = <<"q3">>, from = j(?ANN), to = j(?SERVICE),
			      sub_els = [#upload_request_0{filename = <<"a">>, size = 1,
							   xmlns = ?NS_HTTP_UPLOAD_0}]}),
    receive {route, #iq{id = <<"q3">>} = Set} -> ?assertEqual('not-allowed', Err(Set))
    after 2000 -> error(timeout)
    end,
    ejabberd_router:route(#iq{type = result, id = <<"q4">>, from = j(?ANN), to = j(?SERVICE)}),
    receive {route, #iq{id = <<"q4">>}} -> error(answered)
    after 300 -> ok
    end.

reload() ->
    Old = gen_mod:get_module_opts(?HOST, mod_s3_upload),
    New = Old#{hosts => [<<"files.@HOST@">>]},
    mod_s3_upload:reload(?HOST, New, Old),
    %% the cast is handled before this call returns
    _ = gen_server:call(gen_mod:get_module_proc(?HOST, mod_s3_upload), sync),
    ?assert(ejabberd_router:is_my_route(<<"files.example.com">>)),
    ?assertNot(ejabberd_router:is_my_route(?SERVICE)),
    mod_s3_upload:reload(?HOST, Old, New),
    _ = gen_server:call(gen_mod:get_module_proc(?HOST, mod_s3_upload), sync),
    ?assert(ejabberd_router:is_my_route(?SERVICE)).
