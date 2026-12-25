%%% The files' quota and the accounts' own limits, on an ejabberd started in
%%% this node with mod_http_upload (a limit of 1000 bytes, slots good for
%%% two seconds) and mod_account_quota: slots asked as a client asks them,
%%% files put with them, the refusal and its text, what counts and what no
%%% longer does, own limits up and down, the commands. Included by
%%% mod_account_quota_uploads_tests (Mnesia) and ..._uploads_sql_tests (the
%%% limits and the archive on SQL), which add store_down/0 and trimmed/0.

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("ejabberd_http.hrl").
-include("ejabberd_commands.hrl").

-define(HOST, <<"example.com">>).
-define(GW, <<"telegram.example.com">>).
-define(M, mod_account_quota).
-define(U, mod_account_quota_uploads).
-define(L, mod_account_quota_limits).
-define(A, mod_account_quota_admin).
-define(ACCOUNTS, [<<"ann">>, <<"bob">>, <<"eve">>, <<"joe">>, <<"kim">>, <<"lea">>, <<"mia">>, <<"zed">>]).
-define(PASSED, {'resource-constraint', wait, <<"Your storage for files on this server is full (1000 bytes)">>}).

%%--------------------------------------------------------------------
%% Without a server
%%--------------------------------------------------------------------
words_test() ->
    P = fun ?L:parse/2,
    ?assertEqual({ok, 5 bsl 30}, P(uploads, <<"5G">>)),
    ?assertEqual({ok, 500 bsl 20}, P(messages, <<"500M">>)),
    ?assertEqual({ok, 1 bsl 40}, P(uploads, <<"1T">>)),
    ?assertEqual({ok, 64 bsl 10}, P(uploads, <<"64K">>)),
    ?assertEqual({ok, 12}, P(uploads, <<"12">>)),
    ?assertEqual({ok, 0}, P(uploads, <<"0">>)),
    ?assertEqual({ok, infinity}, P(uploads, <<"unlimited">>)),
    ?assertEqual({ok, infinity}, P(messages, <<"unlimited">>)),
    [?assertMatch({error, _}, P(uploads, W))
     || W <- [<<>>, <<"-1">>, <<"5g">>, <<"5 G">>, <<"5G\n">>, <<"05">>, <<"1.5G">>, <<"lots">>, <<"9999999999T">>]],
    %% a limit on messages deletes: 0 and a forgotten unit are slips
    [?assertMatch({error, _}, P(messages, W)) || W <- [<<"0">>, <<"128">>, <<"1000K">>]],
    ?assertEqual({ok, 1 bsl 20}, P(messages, <<"1M">>)).

human_test() ->
    [?assertEqual(T, ?L:human(B))
     || {T, B} <- [{<<"0 bytes">>, 0}, {<<"1000 bytes">>, 1000}, {<<"1 KiB">>, 1024}, {<<"1.5 KiB">>, 1536},
		   {<<"100 MiB">>, 100 bsl 20}, {<<"1 GiB">>, 1 bsl 30}, {<<"2 TiB">>, 2 bsl 40}]].

%% Which slots are used and which count (a slot's life 10).
outstanding_test() ->
    O = fun(Files, Slots) -> ?U:outstanding(Files, Slots, 10, 100) end,
    F = fun(D, Made, Size) -> {D, Made, Size, Made} end,
    ?assertEqual({0, []}, O([], [])),
    ?assertEqual({7, []}, O([F(<<"a">>, 1, 3), F(<<"b">>, 2, 4)], [])),
    %% not used: counts while it can be used
    ?assertEqual({5, [{90, 5, undefined}]}, O([], [{90, 5, undefined}])),
    ?assertEqual({0, []}, O([], [{89, 5, undefined}])),
    %% used: the file alone counts; two alike are two
    ?assertEqual({5, []}, O([F(<<"a">>, 95, 5)], [{94, 5, undefined}])),
    ?assertEqual({10, []}, O([F(<<"a">>, 95, 5), F(<<"b">>, 95, 5)], [{94, 5, undefined}, {94, 5, undefined}])),
    ?assertEqual({10, [{94, 5, <<"a">>}, {94, 5, undefined}]}, O([F(<<"a">>, 95, 5)], [{94, 5, undefined}, {94, 5, undefined}])),
    %% a file known for one slot is not taken for a later one
    ?assertEqual({10, [{94, 5, <<"a">>}, {95, 5, undefined}]}, O([F(<<"a">>, 95, 5)], [{94, 5, <<"a">>}, {95, 5, undefined}])),
    %% one from before the slot, or of another size, is not the slot's
    ?assertEqual({10, [{95, 5, undefined}]}, O([F(<<"a">>, 94, 5)], [{95, 5, undefined}])),
    ?assertEqual({11, [{95, 5, undefined}]}, O([{<<"a">>, 96, 6, 30}], [{95, 5, undefined}])),
    %% a long upload: the slot counts whole, past its time too, and what is there does not beside it
    ?assertEqual({50, [{20, 50, undefined}]}, O([{<<"a">>, 25, 7, 99}], [{20, 50, undefined}])),
    %% a whole file larger than any slot is not one being written
    ?assertEqual({12, [{95, 5, undefined}]}, O([{<<"a">>, 96, 7, 99}], [{95, 5, undefined}])),
    %% given up long ago: what is there
    ?assertEqual({7, []}, O([{<<"a">>, 25, 7, 30}], [{20, 50, undefined}])).

%%--------------------------------------------------------------------
%% On a server
%%--------------------------------------------------------------------
server_test_() ->
    {setup,
     fun() ->
	     Dir = test_runner:start_ejabberd(?MODULE),
	     ?U:set_pause(0),
	     ets_cache:clear(account_limit_cache),
	     %% (Mnesia, with the accounts, is that of the suites before and after)
	     [begin _ = ejabberd_auth:remove_user(U, ?HOST), ok = ejabberd_auth:try_register(U, ?HOST, <<"secret">>) end || U <- ?ACCOUNTS],
	     Dir
     end,
     fun(Dir) ->
	     [ejabberd_auth:remove_user(U, ?HOST) || U <- ?ACCOUNTS],
	     test_runner:stop_ejabberd(Dir)
     end,
     fun(_) ->
	     [{timeout, 60, {Name, F}}
	      || {Name, F} <- [{"to the limit, past it, room again", fun boundary/0},
			       {"many slots at once do not pass it", fun many/0},
			       {"slots not used stop counting", fun unused/0},
			       {"a file its uploader deletes makes room at once", fun deleted/0},
			       {"files of before are counted; past the limit nothing goes", fun before/0},
			       {"a long upload counts whole and is not cut", fun long/0},
			       {"the pause between two readings", fun pause/0},
			       {"own limits, up and down", fun own/0},
			       {"a gateway's files", fun gateways/0},
			       {"the commands on limits", fun commands/0},
			       {"the commands on files", fun files/0},
			       {"messages: an own limit", fun messages/0},
			       {"messages: the archive to an own limit", fun trimmed/0},
			       {"a removed account", fun removed/0},
			       {"the database failing", fun store_down/0},
			       {"directories by the account's name", fun names/0},
			       {"no more than 200 slots open", fun open/0},
			       {"more domains: one limit and one sum at all their services", fun domains/0},
			       {"no mod_http_upload", fun no_uploads/0}]]
     end}.

%% A slot for Size bytes, asked by From: the path of its URL, or the error.
slot(U, Size) when is_binary(U) ->
    slot(jid:make(U, ?HOST, <<"r">>), Size);
slot(From, Size) ->
    slot(From, ?HOST, Size).
slot(#jid{luser = U, lserver = S, lresource = R} = From, Host, Size) ->
    SID = {erlang:timestamp(), self()},
    S /= ?GW andalso ejabberd_sm:open_session(SID, U, S, R, 0, []),
    ejabberd_router:route(#iq{type = get, id = <<"s1">>, from = From, to = jid:make(<<"upload.", Host/binary>>),
			      sub_els = [#upload_request_0{filename = <<"a.txt">>, size = Size,
							   'content-type' = <<"text/plain">>, xmlns = ?NS_HTTP_UPLOAD_0}]}),
    Res = receive
	      {route, #iq{type = result, sub_els = [El]}} ->
		  #upload_slot_0{put = Put} = xmpp:decode(El),
		  #{path := Path} = uri_string:parse(Put),
		  tl(binary:split(Path, <<"/">>, [global]));
	      {route, #iq{type = error} = E} ->
		  #stanza_error{reason = Reason, type = Type} = Err = xmpp:get_error(E),
		  {Reason, Type, xmpp:get_text(Err#stanza_error.text)}
	  after 3000 -> error(no_answer)
	  end,
    S /= ?GW andalso ejabberd_sm:close_session(SID, U, S, R),
    Res.

put_file(Path, Size) ->
    put_file(Path, ?HOST, Size).
put_file([_ | _] = Path, Host, Size) ->
    {Code, _, _} = mod_http_upload:process(
		     Path, #request{method = 'PUT', host = Host, path = Path, ip = {{127, 0, 0, 1}, 4000}, length = Size,
				    data = binary:copy(<<"x">>, Size), headers = [], q = [], raw_path = <<>>}),
    Code.

%% A file sent: its path on the disk.
send(U, Size) ->
    [_, Dir, Rand, Name] = Path = slot(U, Size),
    201 = put_file(Path, Size),
    filename:join([root(), Dir, Rand, Name]).

root() -> mod_http_upload_opt:docroot(?HOST).

used(U) -> ?U:used(U, ?HOST).

age_file(File, Days) ->
    Then = calendar:system_time_to_local_time(erlang:system_time(second) - Days * 86400 - 60, second),
    ok = file:change_time(File, Then).

boundary() ->
    U = <<"ann">>,
    F = send(U, 600),
    ?assertEqual({1, 600}, used(U)),
    ?assertEqual(?PASSED, slot(U, 401)),
    _ = send(U, 400),
    ?assertEqual({2, 1000}, used(U)),
    ?assertEqual(?PASSED, slot(U, 1)),
    %% a file deleted by hand no longer counts
    ok = file:delete(F),
    ?assertEqual(?PASSED, slot(U, 601)),
    _ = send(U, 600),
    ?assertEqual({2, 1000}, used(U)).

many() ->
    U = <<"bob">>,
    Self = self(),
    Dir = <<(root())/binary, "/", (str:sha(<<"bob@example.com">>))/binary>>,
    [spawn_link(fun() -> Self ! {given, ?U:slot_request(allow, ?HOST, jid:make(U, ?HOST), Dir, 300, <<"en">>)} end)
     || _ <- lists:seq(1, 20)],
    Given = [receive {given, G} -> G end || _ <- lists:seq(1, 20)],
    ?assertEqual(3, length([allow || allow <- Given])),
    %% what another module refused stays refused, and is not counted
    ?assertEqual(deny, ?U:slot_request(deny, ?HOST, jid:make(U, ?HOST), Dir, 1, <<"en">>)),
    %% a slot is no file
    ?assertEqual({0, 0}, used(U)).

unused() ->
    U = <<"eve">>,
    Path = slot(U, 1000),
    ?assertEqual(?PASSED, slot(U, 1000)),
    timer:sleep(3100),
    ?assertEqual(403, put_file(Path, 1000)),
    ?assertMatch([_ | _], slot(U, 1000)).

%% Without a wait: its slot is seconds old, and the disk was read just now.
deleted() ->
    U = <<"kim">>,
    ?U:set_pause(3600000),
    try
	F = send(U, 600),
	_Open = slot(U, 300),
	?assertEqual(?PASSED, slot(U, 101)),
	Rand = filename:basename(filename:dirname(F)),
	Dir = filename:dirname(filename:dirname(F)),
	ejabberd_hooks:run(http_upload_delete_file, ?HOST, [?HOST, jid:make(U, ?HOST, <<"r">>), Dir, Rand]),
	ok = file:del_dir_r(filename:dirname(F)),
	%% ... for its own bytes: the slot not used yet still counts; and by no
	%% second look at the disk, which this file would be seen at
	Unseen = filename:join([Dir, <<"unseen">>, <<"f">>]),
	ok = filelib:ensure_dir(Unseen),
	ok = file:write_file(Unseen, <<"123">>),
	?assertEqual(?PASSED, slot(U, 701)),
	?assertMatch([_ | _], slot(U, 700)),
	?assertEqual(?PASSED, slot(U, 1)),
	%% another host's, and an account never seen: nothing to do
	?assertEqual(ok, ?U:delete_file(?HOST, jid:make(<<"1">>, ?GW), Dir, Rand)),
	?assertEqual(ok, ?U:delete_file(?HOST, jid:make(<<"nobody">>, ?HOST), Dir, Rand)),
	ok = file:del_dir_r(filename:dirname(Unseen))
    after
	?U:set_pause(0)
    end,
    timer:sleep(3100).

before() ->
    U = <<"joe">>,
    Dir = filename:join(root(), str:sha(<<"joe@example.com">>)),
    [begin
	 ok = filelib:ensure_dir(filename:join([Dir, R, <<"f">>])),
	 ok = file:write_file(filename:join([Dir, R, <<"f">>]), binary:copy(<<"y">>, 700))
     end || R <- [<<"r1">>, <<"r2">>]],
    ?assertEqual(?PASSED, slot(U, 1)),
    ?assertEqual({2, 1400}, used(U)),
    %% a file beside the directories is none of an account's
    ok = file:write_file(filename:join(Dir, <<"stray">>), <<"z">>),
    ?assertEqual({2, 1400}, used(U)).

%% A sender slower than the slot's two seconds: stored whole; meanwhile it
%% counts whole, and once.
long() ->
    U = <<"kim">>,
    Path = slot(U, 600),
    {ok, L} = gen_tcp:listen(0, [binary, {active, false}, {ip, {127, 0, 0, 1}}]),
    {ok, Port} = inet:port(L),
    Self = self(),
    spawn_link(fun() ->
		       {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary]),
		       [begin ok = gen_tcp:send(S, binary:copy(<<"x">>, 100)), timer:sleep(1000) end || _ <- lists:seq(1, 6)],
		       receive stop -> ok end
	       end),
    {ok, S} = gen_tcp:accept(L),
    Pid = spawn_link(fun() ->
			     receive go -> ok end,
			     Self ! {put, mod_http_upload:process(
					    Path, #request{method = 'PUT', host = ?HOST, path = Path, ip = {{127, 0, 0, 1}, 4000},
							   length = 600, data = <<>>, sockmod = gen_tcp, socket = S,
							   headers = [], q = [], raw_path = <<>>})}
		     end),
    ok = gen_tcp:controlling_process(S, Pid),
    Pid ! go,
    timer:sleep(4000),
    ?assertEqual(?PASSED, slot(U, 401)),
    ?assertMatch([_ | _], slot(U, 399)),
    receive {put, {Code, _, _}} -> ?assertEqual(201, Code) after 10000 -> error(no_put) end,
    ?assertEqual({1, 600}, used(U)).

pause() ->
    U = <<"zed">>,
    F = send(U, 1000),
    ?assertEqual(?PASSED, slot(U, 1)),
    ?U:set_pause(3600000),
    try
	ok = file:delete(F),
	?assertEqual(?PASSED, slot(U, 1))
    after
	?U:set_pause(0)
    end,
    ?assertMatch([_ | _], slot(U, 1)).

own() ->
    U = <<"lea">>,
    ?assertEqual(none, ?L:own(uploads, U, ?HOST)),
    ok = ?L:set(uploads, U, ?HOST, 3000),
    ?assertEqual({ok, 3000}, ?L:own(uploads, U, ?HOST)),
    ?assertEqual(none, ?L:own(messages, U, ?HOST)),
    _ = send(U, 2500),
    %% down, under what is there: nothing goes, nothing comes
    ok = ?L:set(uploads, U, ?HOST, 2000),
    ?assertMatch({'resource-constraint', wait, <<"Your storage for files on this server is full (1.9 KiB)">>}, slot(U, 1)),
    ?assertEqual({1, 2500}, used(U)),
    %% unlimited, and what was sent meanwhile counts afterwards
    ok = ?L:set(uploads, U, ?HOST, infinity),
    _ = send(U, 5000),
    ok = ?L:set(uploads, U, ?HOST, 8000),
    ?assertMatch({'resource-constraint', _, _}, slot(U, 501)),
    ?assertMatch([_ | _], slot(U, 500)),
    %% none at all
    ok = ?L:set(uploads, U, ?HOST, 0),
    ?assertEqual({forbidden, auth, <<"This account cannot send files on this server">>}, slot(U, 1)),
    ok = ?L:reset(uploads, U, ?HOST),
    ?assertEqual(none, ?L:own(uploads, U, ?HOST)),
    ?assertEqual(?PASSED, slot(U, 1)),
    %% two of one account, one taken back
    ok = ?L:set(uploads, U, ?HOST, 1),
    ok = ?L:set(messages, U, ?HOST, 5000),
    ?assertEqual({ok, #{<<"lea">> => #{uploads => 1, messages => 5000}}}, ?L:all(?HOST)),
    ok = ?L:reset(uploads, U, ?HOST),
    ?assertEqual({ok, #{<<"lea">> => #{messages => 5000}}}, ?L:all(?HOST)),
    ok = ?L:reset(messages, U, ?HOST),
    ?assertEqual({ok, #{}}, ?L:all(?HOST)).

gateways() ->
    Gw = fun(N) -> jid:make(N, ?GW) end,
    ?assertEqual({ok, []}, ?U:others(?HOST)),
    ejabberd_router:register_route(?GW, ?HOST),
    [201 = put_file(slot(Gw(N), 1500), 1500) || N <- [<<"1">>, <<"1">>, <<"2">>]],
    ejabberd_router:unregister_route(?GW),
    ?assertEqual({ok, [{?GW, 3, 4500}]}, ?U:others(?HOST)),
    %% files nobody wrote down whose, a directory of no uploads
    Lost = filename:join([root(), str:sha(<<"3@telegram.example.com">>), <<"r">>, <<"f">>]),
    ok = filelib:ensure_dir(Lost),
    ok = file:write_file(Lost, <<"abc">>),
    ok = filelib:ensure_dir(filename:join([root(), <<"b.example">>, <<"x">>, <<"r">>, <<"f">>])),
    ?assertEqual({ok, [{unknown, 1, 3}, {?GW, 3, 4500}]}, ?U:others(?HOST)).

text(B) -> misc:json_decode(B).

commands() ->
    ?assertEqual(<<"{\"account\":\"mia@example.com\",\"uploads\":{\"limit\":1000,\"own\":false,\"used\":0},"
		   "\"messages\":{\"limit\":2000,\"own\":false,\"used\":0}}">>, ?A:get(<<"mia">>, ?HOST)),
    _ = send(<<"mia">>, 10),
    ?assertMatch(#{<<"uploads">> := #{<<"limit">> := 5368709120, <<"own">> := true, <<"used">> := 10}},
		 text(?A:set(<<"Mia">>, ?HOST, <<"uploads">>, <<"5G">>, <<"no">>))),
    ?assertMatch(#{<<"messages">> := #{<<"limit">> := null, <<"own">> := true}},
		 text(?A:set(<<"mia">>, ?HOST, <<"messages">>, <<"unlimited">>, <<"no">>))),
    ?assertMatch(#{<<"accounts">> := [#{<<"account">> := <<"mia@example.com">>, <<"uploads">> := 5368709120, <<"messages">> := null}],
		   <<"gateways">> := [#{<<"address">> := null, <<"files">> := 1, <<"bytes">> := 3},
				      #{<<"address">> := ?GW, <<"files">> := 3, <<"bytes">> := 4500}]},
		 text(?A:list(?HOST))),
    ?assertMatch(#{<<"uploads">> := #{<<"limit">> := 1000, <<"own">> := false}},
		 text(?A:reset(<<"mia">>, ?HOST, <<"uploads">>, <<"no">>))),
    ?assertMatch(#{<<"messages">> := #{<<"limit">> := 2000, <<"own">> := false}},
		 text(?A:reset(<<"mia">>, ?HOST, <<"messages">>, <<"no">>))),
    ?assertMatch({error, not_exists, 1, _}, ?A:set(<<"nobody">>, ?HOST, <<"uploads">>, <<"5G">>, <<"no">>)),
    ?assertMatch({error, not_exists, 1, _}, ?A:get(<<"nobody">>, ?HOST)),
    ?assertMatch({error, invalid_what, 1, _}, ?A:set(<<"mia">>, ?HOST, <<"files">>, <<"5G">>, <<"no">>)),
    ?assertMatch({error, invalid_limit, 1, _}, ?A:set(<<"mia">>, ?HOST, <<"uploads">>, <<"lots">>, <<"no">>)),
    ?assertMatch({error, invalid_limit, 1, _}, ?A:set(<<"mia">>, ?HOST, <<"messages">>, <<"0">>, <<"yes">>)),
    ?assertMatch({error, invalid_host, 1, _}, ?A:list(<<"elsewhere.example">>)),
    ?assertEqual({ok, #{}}, ?L:all(?HOST)),
    %% every command is registered with a function there is
    [?assert(erlang:function_exported(element(#ejabberd_commands.module, C), element(#ejabberd_commands.function, C),
				      length(element(#ejabberd_commands.args, C)))) || C <- ?A:commands()].

files() ->
    U = <<"mia">>,
    [F1, F2] = [send(U, N) || N <- [20, 30]],
    age_file(F1, 100),
    age_file(F2, 400),
    ?assertEqual(<<"{\"account\":\"mia@example.com\",\"files\":[{\"older_than_days\":0,\"files\":3,\"bytes\":60},"
		   "{\"older_than_days\":30,\"files\":2,\"bytes\":50},{\"older_than_days\":90,\"files\":2,\"bytes\":50},"
		   "{\"older_than_days\":365,\"files\":1,\"bytes\":30}]}">>, ?A:files(U, ?HOST)),
    ?assertEqual(<<"{\"account\":\"mia@example.com\",\"older_than_days\":365,\"files\":1,\"bytes\":30,\"deleted\":false}">>,
		 ?A:files_delete(U, ?HOST, 365, <<"no">>)),
    ?assertEqual({3, 60}, used(U)),
    %% a word that is not yes deletes nothing
    ?assertMatch(#{<<"deleted">> := false}, text(?A:files_delete(U, ?HOST, 365, <<"YES">>))),
    ?assertMatch(#{<<"files">> := 1, <<"bytes">> := 30, <<"deleted">> := true}, text(?A:files_delete(U, ?HOST, 365, <<"yes">>))),
    ?assertNot(filelib:is_file(F2)),
    ?assert(filelib:is_file(F1)),
    ?assertEqual({2, 30}, used(U)),
    ?assertMatch({error, invalid_days, 1, _}, ?A:files_delete(U, ?HOST, 0, <<"yes">>)),
    %% what cannot be deleted whole is not said to be gone
    Dir = filename:dirname(F1),
    Away = <<(root())/binary, "/away">>,
    ok = file:rename(Dir, Away),
    ok = file:make_symlink(Away, Dir),
    ?assertMatch(#{<<"files">> := 0, <<"deleted">> := true}, text(?A:files_delete(U, ?HOST, 90, <<"yes">>))),
    ok = file:delete(Dir).

vcard(U, N) ->
    mod_vcard:set_vcard(U, ?HOST, #xmlel{name = <<"vCard">>, attrs = [{<<"xmlns">>, <<"vcard-temp">>}],
					      children = [#xmlel{name = <<"NOTE">>, children = [{xmlcdata, binary:copy(<<"n">>, N)}]}]}).

%% The option's 2000, an own one over it; a lower one than what is there
%% asks for yes, since it deletes; an exempt account has none.
messages() ->
    U = <<"mia">>,
    ?assertEqual(2000, ?M:limit(U, ?HOST)),
    ok = ?L:set(messages, U, ?HOST, 9000),
    ?assertEqual(9000, ?M:limit(U, ?HOST)),
    ?assertEqual({<<"limit">>, 9000}, lists:last(?M:account_quota_usage(U, ?HOST))),
    vcard(U, 3000),
    ?assertMatch({error, conflict, 1, _}, ?A:reset(U, ?HOST, <<"messages">>, <<"no">>)),
    ?assertEqual(9000, ?M:limit(U, ?HOST)),
    ?assertMatch(#{<<"messages">> := #{<<"limit">> := 1048576}}, text(?A:set(U, ?HOST, <<"messages">>, <<"1M">>, <<"no">>))),
    ?assertMatch(#{<<"messages">> := #{<<"limit">> := 2000}}, text(?A:reset(U, ?HOST, <<"messages">>, <<"yes">>))),
    ok = ?L:set(messages, U, ?HOST, infinity),
    ?assertEqual({<<"limit">>, 0}, lists:last(?M:account_quota_usage(U, ?HOST))),
    ok = ?L:reset(messages, U, ?HOST),
    ?assertMatch(#{<<"messages">> := #{<<"limit">> := null}}, text(?A:get(<<"zed">>, ?HOST))).

removed() ->
    U = <<"lea">>,
    ok = ?L:set(uploads, U, ?HOST, 5),
    ok = ejabberd_auth:remove_user(U, ?HOST),
    ?assertEqual({ok, #{}}, ?L:all(?HOST)),
    ?assertEqual({0, 0}, used(U)).

%% mod_http_upload's jid_in_url: node.
names() ->
    H = <<"names.example">>,
    F = filename:join([mod_http_upload_opt:docroot(H), <<"a_b">>, <<"r">>, <<"f">>]),
    ok = filelib:ensure_dir(F),
    ok = file:write_file(F, <<"abc">>),
    ?assertEqual({1, 3}, ?U:used(<<"a+b">>, H)),
    %% which another name may share: none of it is deleted by one's own
    ok = ejabberd_auth:try_register(<<"a_b">>, H, <<"secret">>),
    age_file(F, 9),
    ?assertMatch({error, conflict, 1, _}, ?A:files_delete(<<"a_b">>, H, 1, <<"yes">>)),
    ?assertMatch(#{<<"files">> := 1, <<"deleted">> := false}, text(?A:files_delete(<<"a_b">>, H, 1, <<"no">>))),
    ?assert(filelib:is_file(F)),
    ok = ejabberd_auth:remove_user(<<"a_b">>, H),
    ?assertEqual({ok, []}, ?U:others(H)).

%% Slots of a byte: the 201st is refused, whatever room there is, until some
%% are used or their time is over.
open() ->
    U = <<"zed">>,
    timer:sleep(3100),
    Ask = fun() -> ?U:slot_request(allow, ?HOST, jid:make(U, ?HOST), <<>>, 1, <<"en">>) end,
    ok = ?L:set(uploads, U, ?HOST, 1 bsl 30),
    ?assertEqual([allow], lists:usort([Ask() || _ <- lists:seq(1, 200)])),
    #stanza_error{reason = 'resource-constraint', type = wait, text = Text} = Ask(),
    ?assertMatch(<<"Too many files", _/binary>>, xmpp:get_text(Text)),
    timer:sleep(3100),
    ?assertEqual(allow, Ask()),
    %% used ones are none of them, though one stays open beside them
    [201 = put_file(slot(U, 1), 1) || _ <- lists:seq(1, 201)],
    _ = slot(U, 1 bsl 30),
    ?assertEqual(allow, Ask()),
    ok = ?L:reset(uploads, U, ?HOST).

%% sue@second.example (500 bytes an account there) at both upload services.
domains() ->
    H = <<"second.example">>,
    Sue = jid:make(<<"sue">>, H, <<"r">>),
    _ = ejabberd_auth:remove_user(<<"sue">>, H),
    ok = ejabberd_auth:try_register(<<"sue">>, H, <<"secret">>),
    201 = put_file(slot(Sue, H, 200), H, 200),
    201 = put_file(slot(Sue, ?HOST, 200), 200),
    Full = {'resource-constraint', wait, <<"Your storage for files on this server is full (500 bytes)">>},
    [?assertEqual(Full, slot(Sue, At, 101)) || At <- [H, ?HOST]],
    ?assertEqual({2, 400}, ?U:used(<<"sue">>, H)),
    %% she is no gateway of either
    [begin {ok, L} = ?U:others(At), ?assertEqual([], [W || {W, _, _} <- L, W == H]) end || At <- [H, ?HOST]],
    ok = ?L:set(uploads, <<"sue">>, H, 0),
    ?assertMatch({forbidden, _, _}, slot(Sue, ?HOST, 1)),
    ok = ?L:set(uploads, <<"sue">>, H, 1000),
    201 = put_file(slot(Sue, ?HOST, 600), 600),
    %% by age, and deleted, at both
    [age_file(F, 9) || At <- ["/", "/second/"],
		       F <- filelib:wildcard(binary_to_list(root()) ++ At ++ binary_to_list(str:sha(<<"sue@second.example">>)) ++ "/*/*")],
    ?assertEqual({3, 1000}, ?U:older(<<"sue">>, H, 1)),
    ?assertMatch(#{<<"files">> := 3, <<"deleted">> := true}, text(?A:files_delete(<<"sue">>, H, 1, <<"yes">>))),
    ?assertEqual({0, 0}, ?U:used(<<"sue">>, H)),
    %% and gone with her
    201 = put_file(slot(Sue, ?HOST, 600), 600),
    201 = put_file(slot(Sue, H, 400), H, 400),
    ok = ejabberd_auth:remove_user(<<"sue">>, H),
    ?assertEqual({0, 0}, ?U:used(<<"sue">>, H)),
    %% a domain with no quota of its own: the service's
    Tom = jid:make(<<"tom">>, <<"nouploads.example">>, <<"r">>),
    ok = gen_mod:stop_module(<<"nouploads.example">>, ?M),
    ?assertMatch({'resource-constraint', _, _}, slot(Tom, ?HOST, 1001)),
    ?assertMatch([_ | _], slot(Tom, ?HOST, 1000)).

no_uploads() ->
    ?assertEqual({0, 0}, ?U:used(<<"ann">>, <<"nouploads.example">>)),
    ?assertEqual({ok, []}, ?U:others(<<"nouploads.example">>)),
    ?assertEqual({0, 0}, ?U:delete_older(<<"ann">>, <<"nouploads.example">>, 1)).
