%%% The files' quota and the accounts' own limits, on an ejabberd started in
%%% this node with mod_http_upload (a limit of 1000 bytes, slots good for
%%% two seconds) and mod_account_quota: slots asked as a client asks them,
%%% files put with them, the refusal and its text, what counts and what no
%%% longer does, own limits up and down, the commands. Included by
%%% mod_account_quota_uploads_tests (Mnesia) and ..._uploads_sql_tests (the
%%% limits and the archive on SQL), which add store_down/0 and trimmed/0.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0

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
			       {"the board: names and numbers", fun board_files/0},
			       {"the board: one limit with another program", fun board/0},
			       {"the board: its rounds", fun rounds/0},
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
    ?assertEqual(<<"{\"account\":\"mia@example.com\",\"files\":{\"limit\":1000,\"own\":false,\"used\":0},"
		   "\"messages\":{\"limit\":2000,\"own\":false,\"used\":0},"
		   "\"uploads\":{\"limit\":1000,\"own\":false,\"used\":0}}">>, ?A:get(<<"mia">>, ?HOST)),
    _ = send(<<"mia">>, 10),
    %% uploads: what files was called before, until 2027.02
    [?assertMatch(#{<<"files">> := #{<<"limit">> := 5368709120, <<"own">> := true, <<"used">> := 10} = Same, <<"uploads">> := Same},
		  text(?A:set(<<"Mia">>, ?HOST, Word, <<"5G">>, <<"no">>))) || Word <- [<<"uploads">>, <<"files">>]],
    ?assertMatch(#{<<"messages">> := #{<<"limit">> := null, <<"own">> := true}},
		 text(?A:set(<<"mia">>, ?HOST, <<"messages">>, <<"unlimited">>, <<"no">>))),
    ?assertMatch(#{<<"accounts">> := [#{<<"account">> := <<"mia@example.com">>, <<"files">> := 5368709120, <<"messages">> := null,
				      <<"uploads">> := 5368709120}],
		   <<"gateways">> := [#{<<"address">> := null, <<"files">> := 1, <<"bytes">> := 3},
				      #{<<"address">> := ?GW, <<"files">> := 3, <<"bytes">> := 4500}]},
		 text(?A:list(?HOST))),
    ?assertMatch(#{<<"files">> := #{<<"limit">> := 1000, <<"own">> := false}},
		 text(?A:reset(<<"mia">>, ?HOST, <<"files">>, <<"no">>))),
    ?assertMatch(#{<<"messages">> := #{<<"limit">> := 2000, <<"own">> := false}},
		 text(?A:reset(<<"mia">>, ?HOST, <<"messages">>, <<"no">>))),
    ?assertMatch({error, not_exists, 1, _}, ?A:set(<<"nobody">>, ?HOST, <<"uploads">>, <<"5G">>, <<"no">>)),
    ?assertMatch({error, not_exists, 1, _}, ?A:get(<<"nobody">>, ?HOST)),
    ?assertMatch({error, invalid_what, 1, _}, ?A:set(<<"mia">>, ?HOST, <<"total">>, <<"5G">>, <<"no">>)),
    ?assertMatch({error, invalid_what, 1, _}, ?A:set(<<"mia">>, ?HOST, <<"all">>, <<"5G">>, <<"no">>)),
    ?assertMatch({error, invalid_what, 1, _}, ?A:reset(<<"mia">>, ?HOST, <<"total">>, <<"no">>)),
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
    %% nor both at once: then neither goes
    ok = ?L:set(uploads, U, ?HOST, 7000),
    ?assertMatch({error, conflict, 1, _}, ?A:reset(U, ?HOST, <<"all">>, <<"no">>)),
    ?assertEqual({ok, 7000}, ?L:own(uploads, U, ?HOST)),
    ?assertEqual(9000, ?M:limit(U, ?HOST)),
    ?assertMatch(#{<<"files">> := #{<<"own">> := false}, <<"messages">> := #{<<"own">> := false}},
		 text(?A:reset(U, ?HOST, <<"all">>, <<"yes">>))),
    ?assertEqual({ok, #{}}, ?L:all(?HOST)),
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

%%--------------------------------------------------------------------
%% The board
%%--------------------------------------------------------------------
-define(B, mod_account_quota_board).

board_dir() -> gen_mod:get_module_opt(?HOST, ?M, board).
on_board(P, Name) -> filename:join([board_dir(), <<"used">>, P, Name]).
at_limit(Name) -> filename:join([board_dir(), <<"limit">>, Name]).
says(File) -> case file:read_link(File) of {ok, L} -> list_to_binary(L); {error, enoent} -> missing end.
say(File, Text) -> _ = file:delete(File), ok = file:make_symlink(Text, File).
cloud(U, Text) -> say(on_board(<<"cloud">>, ?B:name(U, ?HOST)), Text).

%% (it is there before ejabberd starts, but for this one)
board_begin() ->
    ok = ?B:start(?HOST, gen_mod:get_module_opts(?HOST, ?M)),
    ?assertEqual([], ?B:others(<<"ann">>, ?HOST)),
    [ok = filelib:ensure_path(D) || D <- [on_board(<<"chat">>, <<>>), on_board(<<"cloud">>, <<>>), at_limit(<<>>)]],
    ok = ?B:start(?HOST, gen_mod:get_module_opts(?HOST, ?M)).

%% One of ours stopped, so that a test makes its own rounds.
quiet() -> ok = supervisor:terminate_child(ejabberd_gen_mod_sup, gen_mod:get_module_proc(?HOST, ?B)).

board_files() ->
    H = ?HOST,
    N = <<"616e6e406578616d706c652e636f6d">>,
    ?assertEqual(N, ?B:name(<<"ann">>, H)),
    [?assertEqual({ok, U}, ?B:account(?B:name(U, H), H)) || U <- [<<"ann">>, <<"a.b_c-d">>, <<"йод"/utf8>>]],
    %% another domain's, spelt otherwise, no address, no hex, not in small digits
    Hex = fun(A) -> binary:encode_hex(A, lowercase) end,
    [?assertEqual(error, ?B:account(W, H))
     || W <- [?B:name(<<"ann">>, <<"names.example">>), Hex(<<"Ann@example.com">>), Hex(<<"ann@Example.com">>), Hex(<<"@example.com">>), Hex(<<"a/../b@example.com">>),
	      Hex(<<"ann">>), Hex(<<"ann@b@example.com">>), Hex(<<"ann@example.com\n">>), Hex(<<255, "@example.com">>), <<>>, <<"round">>,
	      <<"../", N/binary>>, <<$., N/binary>>, <<N/binary, "6">>, <<N/binary, "\n">>, string:uppercase(N)]],
    Dir = list_to_binary("/tmp/board-" ++ os:getpid()),
    ok = filelib:ensure_path(Dir),
    F = filename:join(Dir, <<"f">>),
    ?assertEqual(missing, ?B:number(F)),
    [begin say(F, T), ?assertEqual({T, R}, {T, ?B:number(F)}) end
     || {T, R} <- [{<<"0">>, 0}, {<<"700">>, 700}, {<<"9007199254740992">>, 1 bsl 53}, {<<"9007199254740993">>, unknown},
		   {<<"700\n">>, unknown}, {<<"/etc/passwd">>, unknown}, {<<"йод"/utf8>>, unknown},  {<<"none">>, unknown}, {<<"-1">>, unknown}, {<<"1 ">>, unknown}, {<<"1\n\n">>, unknown}, {<<"1e3">>, unknown},
		   {<<"0x1">>, unknown}, {<<"12345678901234567">>, unknown}, {binary:copy(<<"1">>, 1000), unknown}]],
    %% nothing is opened: neither a file nor a pipe, which would wait
    ok = file:delete(F),
    ok = file:write_file(F, <<"5">>),
    ?assertEqual(unknown, ?B:number(F)),
    L = filename:join(Dir, <<"p">>),
    [] = os:cmd("mkfifo " ++ binary_to_list(L)),
    ?assertEqual(unknown, ?B:number(L)),
    ?assertEqual([], ?B:others(binary:copy(<<"a">>, 200), H)),
    ?assertEqual(unknown, ?B:number(Dir)),
    ?assertEqual(unknown, ?B:number(<<F/binary, "/g">>)),
    %% a target that is no text
    _ = os:cmd("ln -s \"$(printf '\\377')\" " ++ binary_to_list(filename:join(Dir, <<"b">>))),
    ?assertEqual(unknown, ?B:number(filename:join(Dir, <<"b">>))),
    ok = file:del_dir_r(Dir).

board() ->
    board_begin(),
    quiet(),
    U = <<"kim">>,
    Name = ?B:name(U, ?HOST),
    Chat = on_board(<<"chat">>, Name),
    timer:sleep(3100),
    {_, Has} = used(U),
    %% whom no other program has is not on it
    _ = send(U, 10),
    ?assertEqual(missing, says(Chat)),
    %% nothing known is nothing counted, and it is told all the same
    cloud(U, <<"a lot">>),
    _ = send(U, 10),
    ?assertEqual(integer_to_binary(Has + 20), says(Chat)),
    ?assertEqual(missing, says(at_limit(Name))),
    cloud(U, integer_to_binary(900 - Has)),
    _ = send(U, 80),
    Full = {'resource-constraint', wait, iolist_to_binary(io_lib:format("Your storage for files on this server is full (1000 bytes: chats ~B bytes, "
									"Nextcloud ~B bytes)", [Has + 100, 900 - Has]))},
    ?assertEqual(Full, slot(U, 1)),
    ?assertEqual(integer_to_binary(Has + 100), says(Chat)),
    %% a program nobody here has heard of joins by its directory
    Voice = on_board(<<"voicemail">>, <<>>),
    ok = filelib:ensure_path(Voice),
    cloud(U, integer_to_binary(800 - Has)),
    say(on_board(<<"voicemail">>, Name), <<"100">>),
    {_, _, Three} = slot(U, 1),
    ?assertMatch({_, _}, binary:match(Three, <<"bytes, voicemail 100 bytes)">>)),
    ok = file:del_dir_r(Voice),
    %% room is there as soon as the other has less
    cloud(U, <<"0">>),
    ?assertMatch([_ | _], slot(U, 1)),
    %% the other took the room between the two looks: the slot is taken back
    cloud(U, integer_to_binary(1000 - Has - 101)),
    ?assertMatch({full, _, [{<<"cloud">>, _}]}, ?U:told({U, ?HOST}, 1, 999)),
    ?assertEqual(integer_to_binary(Has + 100), says(Chat)),
    %% own limits, as they are set
    cloud(U, <<"70">>),
    timer:sleep(3100),
    #{<<"files">> := Files, <<"uploads">> := Uploads} = text(?A:set(U, ?HOST, <<"files">>, <<"5000">>, <<"no">>)),
    Chats = Has + 100,
    Both = Chats + 70,
    ?assertEqual(#{<<"limit">> => 5000, <<"own">> => true, <<"used">> => Both, <<"chats">> => Chats, <<"cloud">> => 70}, Files),
    ?assertEqual(#{<<"limit">> => 5000, <<"own">> => true, <<"used">> => Chats}, Uploads),
    ?assertEqual(<<"5000">>, says(at_limit(Name))),
    _ = ?A:set(U, ?HOST, <<"files">>, <<"unlimited">>, <<"no">>),
    ?assertEqual(<<"none">>, says(at_limit(Name))),
    _ = ?A:reset(U, ?HOST, <<"files">>, <<"no">>),
    ?assertEqual(missing, says(at_limit(Name))),
    %% what is deleted here makes room there
    F = hd(filelib:wildcard(binary_to_list(root()) ++ "/" ++ binary_to_list(str:sha(<<"kim@example.com">>)) ++ "/*/*")),
    Size = filelib:file_size(F),
    ok = ?U:delete_file(?HOST, jid:make(U, ?HOST), filename:dirname(filename:dirname(list_to_binary(F))), filename:basename(filename:dirname(list_to_binary(F)))),
    ok = file:delete(F),
    ?assertEqual(integer_to_binary(Chats - Size), says(Chat)),
    %% a number that cannot be written is said, and nobody waits for it
    ok = file:delete(Chat),
    ok = filelib:ensure_path(Chat),
    ?assertEqual(ok, ?B:publish(U, ?HOST, 5)),
    ok = file:del_dir(Chat).

rounds() ->
    H = ?HOST,
    State = {state, H, board_dir(), 0, [], true},
    Now = erlang:system_time(second),
    [ok = file:delete(on_board(<<"cloud">>, N)) || N <- [?B:name(<<"kim">>, H)]],
    _ = ejabberd_auth:try_register(<<"lea">>, H, <<"secret">>),
    cloud(<<"lea">>, <<"5">>),
    cloud(<<"nobody">>, <<"6">>),
    {_, Mia} = used(<<"mia">>),
    cloud(<<"mia">>, <<"7">>),
    Chat = fun(U) -> says(on_board(<<"chat">>, ?B:name(U, H))) end,
    Limit = fun(U) -> says(at_limit(?B:name(U, H))) end,
    ok = ?L:set(uploads, <<"mia">>, H, 800),
    S1 = ?B:tick(State, Now),
    ?assertEqual({<<"0">>, missing}, {Chat(<<"lea">>), Limit(<<"lea">>)}),
    ?assertEqual({integer_to_binary(Mia), <<"800">>}, {Chat(<<"mia">>), Limit(<<"mia">>)}),
    %% no such account: nothing may be stored for it
    ?assertEqual({<<"0">>, <<"0">>}, {Chat(<<"nobody">>), Limit(<<"nobody">>)}),
    ?assert(filelib:is_regular(on_board(<<"chat">>, <<"round">>))),
    %% within the hour: who is new and who is gone, no more
    say(on_board(<<"chat">>, ?B:name(<<"mia">>, H)), <<"wrong">>),
    ok = file:delete(on_board(<<"cloud">>, ?B:name(<<"nobody">>, H))),
    cloud(<<"joe">>, <<"1">>),
    S2 = ?B:tick(S1, Now + 60),
    ?assertEqual(<<"wrong">>, Chat(<<"mia">>)),
    ?assertEqual({missing, missing}, {Chat(<<"nobody">>), Limit(<<"nobody">>)}),
    ?assertEqual(<<"1400">>, Chat(<<"joe">>)),
    %% after it all is right again, a limit left behind too; and what came
    %% without a limit is counted
    ok = ?L:reset(uploads, <<"mia">>, H),
    ok = ?L:set(uploads, <<"joe">>, H, infinity),
    _ = send(<<"joe">>, 25),
    S3 = ?B:tick(S2, Now + 3600),
    ?assertEqual({integer_to_binary(Mia), missing}, {Chat(<<"mia">>), Limit(<<"mia">>)}),
    ?assertEqual({<<"1425">>, <<"none">>}, {Chat(<<"joe">>), Limit(<<"joe">>)}),
    ok = ?L:reset(uploads, <<"joe">>, H),
    %% the others' names cannot be read, or are far too many: nobody goes, nobody comes, and whom we have is told of
    Mias = on_board(<<"chat">>, ?B:name(<<"mia">>, H)),
    Cloud = filename:join([board_dir(), <<"used">>, <<"cloud">>]),
    Flood = [on_board(<<"cloud">>, integer_to_binary(I)) || I <- lists:seq(1, 13)],
    [begin
	 Spoil(),
	 say(Mias, <<"wrong">>),
	 S5 = ?B:tick(S3, Now + 7300),
	 ?assertEqual({Then, missing}, {Chat(<<"mia">>), Chat(<<"zed">>)}),
	 ?assertEqual(<<"0">>, Chat(<<"lea">>)),
	 ?assertEqual(false, element(6, S5)),
	 Mend(),
	 ?assertEqual(true, element(6, ?B:tick(S5, Now + 10900))),
	 ?assertEqual(integer_to_binary(Mia), Chat(<<"mia">>))
     end || {Then, Spoil, Mend} <- [{integer_to_binary(Mia), fun() -> cloud(<<"zed">>, <<"1">>), [say(F, <<"1">>) || F <- Flood] end,
			       fun() -> [ok = file:delete(F) || F <- [on_board(<<"cloud">>, ?B:name(<<"zed">>, H)) | Flood]] end},
			      %% (nobody there to tell anything: as it was, and not deleted)
			      {<<"wrong">>, fun() -> ok = file:rename(Cloud, <<Cloud/binary, "-away">>) end,
			       fun() -> ok = file:rename(<<Cloud/binary, "-away">>, Cloud) end}]],
    Used = filename:join(board_dir(), <<"used">>),
    ok = file:rename(Used, <<Used/binary, "-away">>),
    _ = ?B:tick(S3, Now + 3660),
    ok = file:rename(<<Used/binary, "-away">>, Used),
    ?assertEqual(integer_to_binary(Mia), Chat(<<"mia">>)),
    %% another program silent for a day is said, once
    ?assertEqual([], element(5, S3)),
    %% a slot that ran out, within the minute; and a file taken away by hand, within the hour
    _ = slot(<<"mia">>, 5),
    ?assertEqual(integer_to_binary(Mia + 5), Chat(<<"mia">>)),
    timer:sleep(3100),
    S3a = ?B:tick(S3, Now + 3660),
    ?assertEqual(integer_to_binary(Mia), Chat(<<"mia">>)),
    [ok = file:delete(F) || F <- filelib:wildcard(binary_to_list(root()) ++ "/" ++ binary_to_list(str:sha(<<"joe@example.com">>)) ++ "/*/*")],
    _ = ?B:tick(S3a, Now + 7200),
    ?assertEqual(<<"0">>, Chat(<<"joe">>)),
    S4 = ?B:tick(S3, Now + 90000),
    ?assertEqual([<<"cloud">>], element(5, S4)),
    ok = file:write_file(on_board(<<"cloud">>, <<"round">>), <<>>),
    ok = file:change_time(on_board(<<"cloud">>, <<"round">>), calendar:system_time_to_local_time(Now + 90000, second)),
    ?assertEqual([], element(5, ?B:tick(S4, Now + 94000))),
    %% an account removed while the other program has its files
    ok = ejabberd_auth:remove_user(<<"lea">>, H),
    ?assertEqual({<<"0">>, <<"0">>}, {Chat(<<"lea">>), Limit(<<"lea">>)}),
    %% ... and its name taken anew
    ok = ejabberd_auth:try_register(<<"lea">>, H, <<"secret">>),
    ?assertEqual({<<"0">>, missing}, {Chat(<<"lea">>), Limit(<<"lea">>)}),
    %% ... also when the other program has let go of it and nobody has looked since: it may have the new one's a moment later
    ok = ejabberd_auth:remove_user(<<"lea">>, H),
    ?assertEqual({<<"0">>, <<"0">>}, {Chat(<<"lea">>), Limit(<<"lea">>)}),
    ok = file:delete(on_board(<<"cloud">>, ?B:name(<<"lea">>, H))),
    ok = ejabberd_auth:try_register(<<"lea">>, H, <<"secret">>),
    ?assertEqual({missing, missing}, {Chat(<<"lea">>), Limit(<<"lea">>)}),
    cloud(<<"lea">>, <<"5">>),
    _ = ?B:tick(S4, Now + 90060),
    ?assertEqual({<<"0">>, missing}, {Chat(<<"lea">>), Limit(<<"lea">>)}),
    %% ... but with the others' directories away for a moment nothing goes
    ok = file:rename(Cloud, <<Cloud/binary, "-away">>),
    ok = ?U:register_user(<<"lea">>, H),
    ok = file:rename(<<Cloud/binary, "-away">>, Cloud),
    ?assertEqual({<<"0">>, missing}, {Chat(<<"lea">>), Limit(<<"lea">>)}),
    %% the process itself: begins with a round, a moment after its start, and takes what is not its own
    say(on_board(<<"chat">>, ?B:name(<<"mia">>, H)), <<"wrong">>),
    Proc = gen_mod:get_module_proc(H, ?B),
    {ok, _} = supervisor:restart_child(ejabberd_gen_mod_sup, Proc),
    ok = gen_server:cast(Proc, hello),
    Proc ! hello,
    ok = gen_server:call(Proc, hello),
    ?assertEqual(<<"wrong">>, Chat(<<"mia">>)),
    timer:sleep(1500),
    ok = gen_server:call(Proc, hello),
    ?assertEqual(integer_to_binary(Mia), Chat(<<"mia">>)),
    ?assertEqual({ok, state}, ?B:code_change(1, state, [])),
    ?assertEqual(ok, ?B:terminate(shutdown, state)),
    board_down(),
    %% no directory to look into: nobody is there
    ok = file:rename(board_dir(), <<(board_dir())/binary, "-away">>),
    ?assertEqual([], ?B:others(<<"mia">>, H)),
    ok = file:rename(<<(board_dir())/binary, "-away">>, board_dir()),
    ok = ?B:stop(H),
    ?assertEqual([], ?B:others(<<"mia">>, H)),
    ok = file:del_dir_r(board_dir()).

no_uploads() ->
    ?assertEqual({0, 0}, ?U:used(<<"ann">>, <<"nouploads.example">>)),
    ?assertEqual({ok, []}, ?U:others(<<"nouploads.example">>)),
    ?assertEqual({0, 0}, ?U:delete_older(<<"ann">>, <<"nouploads.example">>, 1)).
