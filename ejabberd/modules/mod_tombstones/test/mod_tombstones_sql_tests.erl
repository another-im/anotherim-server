%%% mod_tombstones with db_type sql on SQLite: mod_tombstones_tests.hrl's
%%% tests, and the store failing under the module.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_tombstones_sql_tests).

-define(BACKEND, mod_tombstones_sql).
-include("mod_tombstones_tests.hrl").

backend_options() ->
    %% without server_host in the schema, the upsert's key is the username
    ?assertMatch([_, <<"CREATE UNIQUE INDEX IF NOT EXISTS i_tombstones_username ON tombstones (username)">>],
		 mod_tombstones_sql:ddl(false)),
    ?assertEqual(ok, mod_tombstones_sql:init(?HOST, #{})),		% again: nothing to do
    ?assertMatch({error, _}, mod_tombstones_sql:init(<<"nohost.example">>, #{})),
    ?assertMatch({error, _}, mod_tombstones:start(<<"nohost.example">>, #{db_type => sql})).

sql(Query) -> ejabberd_sql:sql_query(?HOST, [Query]).

%% The table gone for a moment: a removal keeps nothing (and says so), a
%% registration is refused (not as a tombstone), the commands fail.
store_down() ->
    ok = register(<<"ann">>),
    {updated, _} = sql(<<"alter table tombstones rename to tombstones_away">>),
    try
	?assertEqual({error, db_failure}, ejabberd_auth:remove_user(<<"ann">>, ?HOST)),
	?assertMatch({error, "The account is not deleted" ++ _}, unregister(<<"ann">>, ?HOST)),
	?assertEqual(true, ejabberd_auth:check_password(<<"ann">>, <<>>, ?HOST, <<"secret">>)),
	?assertMatch({error, _}, mod_tombstones_sql:delete(<<"ann">>, ?HOST)),
	?assertEqual({error, <<"the table tombstones">>}, mod_tombstones_clear:clear(<<"ann">>, ?HOST)),
	?assertEqual(ok, mod_tombstones:remove_user(<<"zed">>, ?HOST)),	% (its log says that it is not kept)
	?assertEqual({error, not_allowed}, register(<<"bob">>)),
	?assertEqual(undefined, get(mod_tombstones_refused)),
	?assertMatch({error, db_failure, 1, <<"The tombstones cannot be read: ", _/binary>>},
		     mod_tombstones:list_tombstones(?HOST)),
	?assertMatch({error, db_failure, 1, <<"The tombstones cannot be changed: ", _/binary>>},
		     mod_tombstones:remove_tombstone(<<"ann">>, ?HOST))
    after
	{updated, _} = sql(<<"alter table tombstones_away rename to tombstones">>)
    end,
    ?assertEqual([], names(?HOST)),
    ?assertEqual({ok, ""}, ejabberd_admin:unregister(<<"ann">>, ?HOST)),
    ?assertEqual([<<"ann">>], names(?HOST)),
    %% PostgreSQL's words, seen as text (SQLite has no such timeout, catalogue or literals)
    ?assertMatch({error, <<"the table tombstones">>}, mod_tombstones_clear:run(<<"ann">>, ?HOST, <<"DELETE FROM tombstones">>, pgsql, true)),
    ?assertEqual({error, <<"the database">>}, mod_tombstones_clear:run(<<"ann">>, ?HOST, <<>>, pgsql, false)),
    leftovers(),
    given_away(),
    not_deleted().

-define(IN, <<"insql.example">>).

%% A table that refuses is named, and the name stays shut.
leftovers() ->
    [{updated, _} = sql(Q)
     || Q <- [<<"drop table if exists archive">>, <<"drop table if exists muc_room_subscribers">>, <<"drop table if exists pubsub_state">>,
	      <<"drop table if exists vcard_search">>, <<"drop table if exists spool">>,
	      <<"create table archive (username text, server_host text)">>,
	      <<"create table vcard_search (username text, lusername text, server_host text)">>,
	      <<"create table muc_room_subscribers (jid text)">>,
	      <<"create table pubsub_state (jid text)">>,
	      <<"create table somebodys (username text, server_host text)">>,		% not ours: never touched
	      <<"insert into somebodys values ('kim', 'example.com')">>,
	      <<"insert into archive values ('kim', 'example.com'), ('kim', 'expire.example'), ('kimi', 'example.com')">>,
	      <<"insert into vcard_search values ('Kim', 'kim', 'example.com')">>,
	      <<"insert into muc_room_subscribers values ('kim@example.com'), ('kimi@example.com')">>,
	      <<"insert into pubsub_state values ('kim@example.com'), ('kim@example.com/x'), ('kim@example.community'), ('_im@example.com/x')">>,
	      <<"create trigger no before delete on muc_room_subscribers begin select raise(abort, 'no'); end">>]],
    Archive = fun() -> {selected, _, Rows} = sql(<<"select username || '@' || server_host from archive order by 1">>), lists:append(Rows) end,
    ok = register(<<"kim">>),
    ?assertEqual({error, {leftovers, <<"the table muc_room_subscribers">>}}, ejabberd_auth:remove_user(<<"kim">>, ?HOST)),
    ?assertMatch({error, "The account is deleted" ++ _}, unregister(<<"kim">>, ?HOST)),
    ?assertEqual(false, ejabberd_auth:user_exists(<<"kim">>, ?HOST)),
    {error, leftovers, 1, Text} = mod_tombstones:remove_tombstone(<<"kim">>, ?HOST),
    ?assertMatch({_, _}, binary:match(Text, <<"the table muc_room_subscribers">>)),
    ?assertEqual({error, not_allowed}, register(<<"kim">>)),
    ?assertEqual([<<"kim@example.com">>, <<"kim@expire.example">>, <<"kimi@example.com">>], Archive()),	% all or nothing
    %% an expired tombstone frees the name no sooner
    ok = mod_tombstones_sql:store(<<"kim">>, ?EXPIRE, 0),
    ?assertEqual({error, {leftovers, <<"the table muc_room_subscribers">>}}, begin sql(<<"insert into muc_room_subscribers values ('kim@expire.example')">>), mod_tombstones:lookup(<<"kim">>, ?EXPIRE) end),
    {updated, _} = sql(<<"drop trigger no">>),
    ?assertEqual(none, mod_tombstones:lookup(<<"kim">>, ?EXPIRE)),
    ?assertEqual({ok, <<"Tombstone of kim@example.com removed">>}, mod_tombstones:remove_tombstone(<<"kim">>, ?HOST)),
    ?assertEqual([<<"kimi@example.com">>], Archive()),
    ?assertMatch({selected, _, []}, sql(<<"select * from vcard_search">>)),
    ?assertMatch({selected, _, [[<<"kim">>]]}, sql(<<"select username from somebodys">>)),
    ?assertEqual({selected, [<<"jid">>], [[<<"kimi@example.com">>]]}, sql(<<"select jid from muc_room_subscribers">>)),
    ?assertEqual({selected, [<<"jid">>], [[<<"_im@example.com/x">>], [<<"kim@example.community">>]]},
		 sql(<<"select jid from pubsub_state order by jid">>)),
    %% nothing is cleared of a name that is free
    ?assertMatch({error, not_found, 1, _}, mod_tombstones:remove_tombstone(<<"kimi">>, ?HOST)),
    ?assertEqual([<<"kimi@example.com">>], Archive()).

%% ejabberdctl's
unregister(U, H) ->
    case ejabberd_admin:unregister(U, H) of
	{error, _, 1, Text} -> {error, binary_to_list(Text)};
	Res -> Res
    end.

%% Nothing is touched of a name without a tombstone.
given_away() ->
    ok = register(<<"lee">>),
    ok = ejabberd_auth:remove_user(<<"lee">>, ?HOST),
    {ok, _} = mod_tombstones:remove_tombstone(<<"lee">>, ?HOST),
    ok = register(<<"lee">>),
    {updated, _} = sql(<<"insert into archive values ('lee', 'example.com')">>),
    ?assertEqual(none, mod_tombstones_clear:clear(<<"lee">>, ?HOST)),
    ?assertEqual(none, mod_tombstones_clear:clear_and_free(<<"lee">>, ?HOST)),
    ?assertEqual(ok, mod_tombstones:remove_user_finish(ok, <<"lee">>, ?HOST)),
    ?assertEqual(notfound, mod_tombstones:free_shut(<<"lee">>, ?HOST)),
    %% nor is the name given away, or deleted once more, while a deletion goes on
    ok = mod_tombstones_sql:store(<<"mia">>, ?HOST, 1),
    ok = mod_tombstones_sql:store(<<"mia">>, ?EXPIRE, 1),
    Me = self(),
    Pid = spawn_link(fun() ->
			     true = mod_tombstones:begins(<<"mia">>, ?HOST), true = mod_tombstones:begins(<<"mia">>, ?EXPIRE),
			     Me ! ready, receive go -> ok end
		     end),
    receive ready -> ok end,
    ?assertMatch({error, busy, 1, <<"Not freed: the deletion of mia@example.com is still going on", _/binary>>},
		 mod_tombstones:remove_tombstone(<<"mia">>, ?HOST)),
    ?assertEqual({error, busy}, mod_tombstones:lookup(<<"mia">>, ?EXPIRE)),
    ?assertEqual({error, db_failure}, ejabberd_auth:remove_user(<<"mia">>, ?HOST)),
    Ref = monitor(process, Pid), Pid ! go, receive {'DOWN', Ref, _, _, _} -> ok end,
    ?assertEqual(ok, ejabberd_auth:remove_user(<<"mia">>, ?HOST)),
    ?assertMatch({ok, _}, mod_tombstones:remove_tombstone(<<"mia">>, ?HOST)),
    ?assertEqual(none, mod_tombstones:lookup(<<"mia">>, ?EXPIRE)),
    %% what another module says stands
    ?assertEqual({error, no}, mod_tombstones:remove_user_prepare({error, no}, <<"lee">>, ?HOST)),
    ?assertEqual({error, no}, mod_tombstones:remove_user_finish({error, no}, <<"lee">>, ?HOST)),
    ?assertMatch({selected, _, [_]}, sql(<<"select username from archive where username='lee'">>)).

%% The account's own row stays: what is said, and the same again.
not_deleted() ->
    Hers = fun() -> {selected, _, Rows} = sql(<<"select username from archive where username='ann'">>), length(Rows) end,
    {updated, _} = sql(<<"insert into archive values ('ann', 'insql.example')">>),
    ok = register(<<"ann">>, ?IN),
    Remove = fun(From, Reg) ->
		     mod_register:process_iq(
		       #iq{type = set, id = <<"x">>, lang = <<"en">>, from = jid:make(From, ?IN, <<"r">>), to = jid:make(?IN), sub_els = [Reg]})
	     end,
    {updated, _} = sql(<<"create trigger no before delete on users begin select raise(abort, 'no'); end">>),
    ?assertEqual({error, db_failure}, ejabberd_auth:remove_user(<<"ann">>, ?IN)),
    ?assertEqual({error, db_failure}, ejabberd_auth:remove_user(<<"ann">>, ?IN, <<"secret">>)),
    ?assertEqual({error, not_allowed}, ejabberd_auth:remove_user(<<"ann">>, ?IN, <<"wrong">>)),
    ?assertMatch({error, "The account is not deleted" ++ _}, unregister(<<"ann">>, ?IN)),
    [?assertMatch({'internal-server-error', _}, err(Remove(From, Reg)))
     || {From, Reg} <- [{<<"ann">>, #register{remove = true}}, {<<"ann">>, #register{remove = true, username = <<"ann">>}},
			{<<"bob">>, #register{remove = true, username = <<"ann">>, password = <<"secret">>}}]],
    ?assertEqual(true, ejabberd_auth:check_password(<<"ann">>, <<>>, ?IN, <<"secret">>)),
    ?assertEqual(1, Hers()),
    %% the name freed of an account that is there: the account keeps all
    ?assertMatch({ok, _}, mod_tombstones:remove_tombstone(<<"ann">>, ?IN)),
    ?assertEqual(1, Hers()),
    {updated, _} = sql(<<"drop trigger no">>),
    ?assertEqual(ignore, Remove(<<"ann">>, #register{remove = true})),
    ?assertEqual(false, mod_tombstones_clear:exists(<<"ann">>, ?IN)),
    ?assertEqual(0, Hers()),
    ?assertEqual([<<"ann">>], names(?IN)),
    %% whether there is such an account is not known: nothing is done
    {updated, _} = sql(<<"alter table users rename to users_away">>),
    ?assertMatch({error, leftovers, 1, _}, mod_tombstones:remove_tombstone(<<"ann">>, ?IN)),
    {updated, _} = sql(<<"alter table users_away rename to users">>),
    ?assertMatch({ok, _}, mod_tombstones:remove_tombstone(<<"ann">>, ?IN)).
