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
	?assertEqual(ok, ejabberd_auth:remove_user(<<"ann">>, ?HOST)),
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
    ?assertEqual(ok, register(<<"ann">>)).
