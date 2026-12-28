%%% mod_account_quota with mod_pubsub and mod_mam on SQL (SQLite):
%%% mod_account_quota_tests.hrl's tests, the rebuild reading the SQL node
%%% plugins, and the archive measured and trimmed (mod_account_quota_sql)
%%% on rows written into mod_mam_sql's table as it writes them.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_account_quota_sql_tests).

-include("mod_account_quota_tests.hrl").

-define(SQL, mod_account_quota_sql).

sql(Q) ->
    ejabberd_sql:sql_query(?HOST, [iolist_to_binary(Q)]).

%% The pubsub tables gone for a moment: the rebuild cannot read the
%% account's nodes and says so; the ledger is left as it was.
store_down() ->
    U = <<"ivy">>,
    ?assertEqual(result, publish(U, <<"n1">>, <<"a">>, el(100))),
    Before = ?M:ledger(U, ?HOST),
    {updated, _} = sql(<<"alter table pubsub_node rename to pubsub_node_away">>),
    try
	?assertEqual(error, ?M:rebuild({U, ?HOST}, 0))
    after
	{updated, _} = sql(<<"alter table pubsub_node_away rename to pubsub_node">>)
    end,
    ?assertEqual(Before, ?M:ledger(U, ?HOST)).

%% An archived message of U at TS whose xml is N bytes.
archive(U, TS, N) ->
    {updated, 1} = sql(["insert into archive (username, server_host, timestamp, peer, bare_peer, xml, txt, kind,"
			" nick, origin_id) values ('", U, "', '", ?HOST, "', ", integer_to_binary(TS),
			", 'p@example.com', 'p@example.com', '", binary:copy(<<"x">>, N), "', '', 'chat', '', '')"]),
    ok.

archive(U, Rows) ->
    [archive(U, TS, N) || {TS, N} <- Rows],
    ok.

mam_bytes(U) ->
    {ok, B} = ?SQL:mam_bytes(?HOST, U),
    B.

stamps(U) ->
    {ok, Rows} = ?SQL:oldest(?HOST, U, 100),
    [TS || {TS, _} <- Rows].

mam() ->
    ?assert(?SQL:available(?HOST)),
    ?assertEqual(<<"octet_length(xml)">>, ?SQL:len(pgsql)),
    ?assertEqual(<<"octet_length(xml)">>, ?SQL:len(mysql)),
    ?assertEqual(0, mam_bytes(<<"nobody">>)),
    %% mia: the archive alone, 10 x 150 = 1500, 500 over: its 4 oldest go
    %% (delete_batch 2: three pages)
    archive(<<"mia">>, [{TS, 150} || TS <- lists:seq(1, 10)]),
    %% nat: 900 of PEP and 5 x 100 archived, 400 over: 4 go
    ?assertEqual(result, publish(<<"nat">>, <<"n1">>, <<"a">>, el(900))),
    archive(<<"nat">>, [{TS, 100} || TS <- lists:seq(1, 5)]),
    %% oli: a vCard past the limit alone: the whole archive goes and the
    %% account stays over; its PEP may not grow
    set_vcard(<<"oli">>, 1200),
    archive(<<"oli">>, [{TS, 100} || TS <- lists:seq(1, 3)]),
    %% a room's archive, an account the access rule leaves free, one
    %% within the quota: untouched
    archive(<<"room@conference.example.com">>, [{1, 2000}]),
    archive(<<"freddy">>, [{1, 2000}]),
    archive(<<"pat">>, [{1, 300}, {2, 300}]),
    Pep = ?M:usage(<<"nat">>, ?HOST),
    ?assertEqual(1400, proplists:get_value(total, Pep)),
    %% the timer's cleanup (cleanup_batch 2: pages of two accounts)
    ?assertEqual({ok, 3, 4 + 4 + 3, 600 + 400 + 300}, ?M:cleanup_host(?HOST)),
    ?assertEqual(lists:seq(5, 10), stamps(<<"mia">>)),
    ?assertEqual([5], stamps(<<"nat">>)),
    ?assertEqual([], stamps(<<"oli">>)),
    ?assertEqual(2000, mam_bytes(<<"room@conference.example.com">>)),
    ?assertEqual(2000, mam_bytes(<<"freddy">>)),
    ?assertEqual(600, mam_bytes(<<"pat">>)),
    ?assertEqual(1000, proplists:get_value(total, ?M:usage(<<"nat">>, ?HOST))),
    %% the PEP and the vCard kept; oli still over, its archive empty
    ?assertEqual([<<"a">>], items(<<"nat">>, <<"n1">>)),
    ?assertMatch([{pep, 0}, {vcard, 1200} | _], ?M:usage(<<"oli">>, ?HOST)),
    ?assertEqual(full(), publish(<<"oli">>, <<"n1">>, <<"a">>, el(20))),
    %% once more: nothing to do
    ?assertEqual({ok, 0, 0, 0}, ?M:cleanup_host(?HOST)),
    ?assertEqual({ok, 0, 0}, ?M:cleanup_account(<<"mia">>, ?HOST)),
    ?assertEqual({ok, 0, 0}, ?M:cleanup_account(<<"freddy">>, ?HOST)),
    %% by the command, for one account and for all
    archive(<<"mia">>, [{11, 400}]),
    ?assertEqual({ok, <<"mia@example.com: 2 archived messages (300 bytes) deleted">>},
		 ?M:account_quota_cleanup_account(<<"mia">>, ?HOST)),
    archive(<<"mia">>, [{12, 200}]),
    ?assertEqual({ok, <<"1 accounts trimmed: 2 archived messages (300 bytes) deleted">>},
		 ?M:account_quota_cleanup()),
    ?assertEqual(lists:seq(9, 12), stamps(<<"mia">>)),
    %% the account removed: its archive with it (mod_mam's), its ledger too
    ok = ejabberd_auth:try_register(<<"mia">>, ?HOST, <<"secret">>),
    ok = ejabberd_auth:remove_user(<<"mia">>, ?HOST),
    ?assertEqual(0, mam_bytes(<<"mia">>)),
    told().

%% What a run tells sue, of 1000 bytes, or of a limit of her own.
told() ->
    T = mod_account_quota_told, L = mod_account_quota_limits,
    [?assertEqual({New, Old, P}, {T:mark(Old, P * 10, 1000), Old, P})
     || {Old, P, New} <- [{0, 0, 0}, {0, 79, 0}, {0, 80, 80}, {0, 94, 80}, {0, 95, 95}, {0, 200, 95},
			  {80, 75, 80}, {80, 74, 0}, {80, 94, 80}, {80, 95, 95},
			  {95, 90, 95}, {95, 89, 80}, {95, 75, 80}, {95, 74, 0}]],
    ?assertEqual(0, T:mark(95, 1 bsl 60, infinity)),
    Me = self(),
    Catch = fun(#message{type = chat, from = #jid{luser = <<>>, lserver = ?HOST}, to = #jid{luser = U, lresource = <<>>}, body = [#text{data = B}]}) ->
		    Me ! {told, U, B}, drop;
	       (P) -> P
	    end,
    ejabberd_hooks:add(filter_packet, Catch, 1),
    Sue = <<"sue">>,
    Said = fun F() -> receive {told, Sue, B} -> [B | F()]; {told, U, _} -> [U | F()] after 0 -> [] end end,
    Mark = fun() -> {ok, Told} = T:all(?HOST), maps:get(Sue, Told, 0) end,
    Run = fun() -> {ok, _, _, _} = ?M:cleanup_host(?HOST), Said() end,
    %% her archive as so many bytes
    Has = fun(N) ->
		  {updated, _} = sql([<<"delete from archive where username = 'sue'">>]),
		  [archive(Sue, [{TS, 10} || TS <- lists:seq(1, N div 10)]) || N > 0]
	  end,
    Full = <<" When it is full, your oldest messages are deleted from your history on the server; new ones still arrive.">>,
    try
	Has(990),
	?assertEqual([], Run()),              %% (nobody of that name)
	ok = ejabberd_auth:try_register(Sue, ?HOST, <<"secret">>),
	_ = Run(),
	Has(0), ?assertEqual([], Run()),      %% no archive: the mark is given up
	?assertEqual(0, Mark()),
	Has(790), ?assertEqual([], Run()),
	Has(800),
	?assertEqual([<<"80 % of your space for messages and personal data on example.com is used (800 bytes of 1000 bytes).", Full/binary>>], Run()),
	?assertEqual([], Run()),
	%% around the mark: nothing, until it is five points below
	[begin Has(N), ?assertEqual({N, []}, {N, Run()}) end || N <- [790, 810, 750, 800, 940]],
	Has(740), ?assertEqual([], Run()),
	Has(810), ?assertMatch([<<"81 %", _/binary>>], Run()),
	Has(950), ?assertMatch([<<"95 %", _/binary>>], Run()),
	[begin Has(N), ?assertEqual({N, []}, {N, Run()}) end || N <- [940, 960, 900, 1000]],
	%% trimmed at each run
	[begin Has(N), ?assertEqual({N, []}, {N, Run()}), ?assertEqual(1000, mam_bytes(Sue)) end || N <- [1200, 1100, 1300]],
	Has(890), ?assertEqual([], Run()),
	Has(950), ?assertMatch([<<"95 %", _/binary>>], Run()),
	%% from nothing past the limit: one word, and it is so
	Has(100), ?assertEqual([], Run()),
	Has(1500),
	?assertEqual([<<"Your space for messages and personal data on example.com is full (1000 bytes)."
			" Your oldest messages are deleted from your history on the server; new ones still arrive.">>], Run()),
	%% her own limit counts, a larger one, none, a smaller one
	ok = L:set(messages, Sue, ?HOST, 10000),
	Has(1500), ?assertEqual([], Run()),
	Has(8000), ?assertMatch([<<"80 %", _/binary>>], Run()),
	ok = L:set(messages, Sue, ?HOST, infinity),
	Has(20000), ?assertEqual([], Run()),
	?assertEqual(0, Mark()),
	ok = L:set(messages, Sue, ?HOST, 500),
	Has(400), ?assertMatch([<<"80 %", _/binary>>], Run()),
	%% one of her own that came while a run was going on: in the next
	ok = L:set(messages, Sue, ?HOST, 100000),
	{0, 0, 0} = ?M:account(?HOST, Sue, 960, false, 80, {0, 0, 0}),
	?assertEqual([], Said()),
	ok = L:reset(messages, Sue, ?HOST),
	%% one on files alone says nothing of messages
	ok = L:set(uploads, Sue, ?HOST, 5),
	Has(950), ?assertMatch([<<"95 %", _/binary>>], Run()),
	Has(890), ?assertEqual([], Run()),
	%% of two nodes one tells her
	?assertEqual([true, false], [T:change(Sue, ?HOST, 80, 95) || _ <- [1, 2]]),
	ok = ejabberd_auth:remove_user(Sue, ?HOST),
	?assertEqual(0, Mark()),
	?assertEqual([], Said()),
	%% a mark that cannot be written: an error, and nobody is told
	{atomic, ok} = mnesia:change_table_access_mode(quota_told, read_only),
	?assertMatch({error, _}, T:change(Sue, ?HOST, 0, 80)),
	{atomic, ok} = mnesia:change_table_access_mode(quota_told, read_write),
	?assertEqual(0, Mark())
    after
	ejabberd_hooks:delete(filter_packet, Catch, 1)
    end.

%% The archive's table gone, then its deletes refused: errors, nothing lost.
mam_down() ->
    archive(<<"quin">>, [{TS, 300} || TS <- lists:seq(1, 5)]),
    {updated, _} = sql(<<"alter table archive rename to archive_away">>),
    try
	?assertMatch({error, _}, ?SQL:mam_bytes(?HOST, <<"quin">>)),
	?assertMatch({error, _}, ?SQL:delete_upto(?HOST, <<"quin">>, 1)),
	?assertMatch({error, _}, ?SQL:trim(?HOST, <<"quin">>, 100, 10)),
	?assertMatch({error, _}, ?M:cleanup_host(?HOST)),
	?assertMatch({error, _}, ?M:cleanup_account(<<"quin">>, ?HOST)),
	?assertMatch({error, db_failure, 1, _}, ?M:account_quota_cleanup()),
	?assertMatch({error, db_failure, 1, _}, ?M:account_quota_cleanup_account(<<"quin">>, ?HOST)),
	?assertEqual(0, proplists:get_value(mam, ?M:usage(<<"quin">>, ?HOST)))
    after
	{updated, _} = sql(<<"alter table archive_away rename to archive">>)
    end,
    {updated, _} = sql(<<"create trigger no_delete before delete on archive begin select raise(abort, 'no'); end">>),
    try
	?assertMatch({error, _}, ?M:cleanup_account(<<"quin">>, ?HOST))
    after
	{updated, _} = sql(<<"drop trigger no_delete">>)
    end,
    ?assertEqual(1500, mam_bytes(<<"quin">>)),
    ?assertEqual({ok, 2, 600}, ?M:cleanup_account(<<"quin">>, ?HOST)).
