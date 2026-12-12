%%%-------------------------------------------------------------------
%%% File    : mod_matrix_gw_store.erl
%%% Purpose : What the gateway keeps, in SQL
%%%
%%% The fork's own file (anotherim-server, ejabberd/modules/mod_matrix_gw).
%%% Upstream's gateway keeps everything in its room processes and in
%%% ram_copies tables, so a restart forgets every room and every direct
%%% chat. Here every durable thing of the gateway is a row of one SQL
%%% table, matrix_gw, made at start (as mod_tombstones_sql makes its own;
%%% ejabberd/sql/modules.sql has the same DDL):
%%%
%%%   tab  the record's name (matrix_room_meta, matrix_room_event, ...)
%%%   k    its key; grp and idx what it is listed and found by, ord what
%%%        it is ordered, trimmed or expired by, or a counter (attrs/1);
%%%        k, grp and idx as Erlang terms in text (misc:term_to_expr)
%%%   val  the record, term_to_binary in base64
%%%
%%% The gateway's names (room ids, Matrix servers) are no vhost's, so its
%%% rows are those of the first host that starts the module (server_host
%%% with sql_schema_multihost). The records stay their modules'; this one
%%% stores, finds and forgets them. A room (mod_matrix_gw_room decides
%%% what to save) keeps
%%%
%%%   matrix_room_meta   the room version, what the room is to the gateway
%%%                      (a direct chat between a local and a remote user,
%%%                      or a multi-user room) and its forward extremities
%%%   matrix_room_event  the events a room process needs to go on from
%%%                      there: every state event it has stored (which
%%%                      holds every auth chain) and the forward
%%%                      extremities with their state maps
%%%
%%% Message events are not kept once they stop being extremities: history
%%% after a restart is the XMPP archive's (direct chats) or a backfill
%%% (rooms).
%%%
%%% The live room processes (matrix_room) and federation connections
%%% (matrix_s2s) are registries in Mnesia RAM (ram_copies on every node of
%%% a cluster): one process per name cluster-wide (register/3).
%%%
%%% A node that kept the tables in Mnesia before has them copied in at
%%% its first start, and deleted there (migrate/0).
%%%-------------------------------------------------------------------
-module(mod_matrix_gw_store).

-export([create_db/1, save_meta/4, save_events/3, delete_events/2,
         load/1, rooms/0, delete/1]).
-export([read/2, write/1, delete/2, take/3, index_read/2, group/2, delete_group/2,
         delete_index/2, count/1, trim/3, trim_group/3, delete_below/2, all/1,
         counter/2, incr/2]).
-export([register/3, lookup/2, alive/1]).

-ifdef(TEST).
-export([clear/1]).
-endif.

-include("logger.hrl").
-include("ejabberd_sql_pt.hrl").

-record(matrix_room_meta,
        {room_id :: binary(),
         version :: binary(),
         kind :: kind(),
         latest = [] :: [binary()]}).

-record(matrix_room_event,
        {key :: {binary(), binary()},
         json :: map(),
         state_map :: map() | undefined}).

-type kind() :: {direct, {binary(), binary()}, binary(), atom()} | multi.
-export_type([kind/0]).

%% The tables an older gateway kept in Mnesia (disc), copied in by
%% migrate/0 (matrix_sent_log, matrix_sent's order, is its ord now).
-define(OLD, [matrix_room_meta, matrix_room_event, matrix_room_alias, matrix_media,
              matrix_media_remote, matrix_delayed, matrix_openid, matrix_sent,
              matrix_user_stream, matrix_remote_user, matrix_room_share,
              matrix_edu_retry, matrix_local_avatar, matrix_sent_log, matrix_sent_seq]).

-spec create_db(binary()) -> ok.
create_db(Host) ->
    case persistent_term:get({?MODULE, host}, undefined) of
        undefined -> persistent_term:put({?MODULE, host}, Host);
        _ -> ok
    end,
    case ejabberd_sql:sql_transaction(
           host(), fun() -> [ejabberd_sql:sql_query_t(Q) || Q <- sql_ddl()], ok end) of
        {atomic, ok} ->
            migrate();
        Err ->
            ?CRITICAL_MSG("Matrix gateway: its table matrix_gw is not there (~p): the gateway "
                          "keeps its rows in SQL (sql_type, sql_server, ...)", [Err]),
            erlang:error({matrix_gw_store, Err})
    end.

sql_ddl() ->
    [<<"CREATE TABLE IF NOT EXISTS matrix_gw ("
       " server_host text NOT NULL DEFAULT '',"
       " tab text NOT NULL,"
       " k text NOT NULL,"
       " grp text NOT NULL DEFAULT '',"
       " idx text NOT NULL DEFAULT '',"
       " ord bigint NOT NULL DEFAULT 0,"
       " val text NOT NULL DEFAULT '')">>,
     <<"CREATE UNIQUE INDEX IF NOT EXISTS i_matrix_gw_sh_tab_k ON matrix_gw (server_host, tab, k)">>,
     <<"CREATE INDEX IF NOT EXISTS i_matrix_gw_sh_tab_grp_ord ON matrix_gw (server_host, tab, grp, ord)">>,
     <<"CREATE INDEX IF NOT EXISTS i_matrix_gw_sh_tab_idx ON matrix_gw (server_host, tab, idx)">>,
     <<"CREATE INDEX IF NOT EXISTS i_matrix_gw_sh_tab_ord ON matrix_gw (server_host, tab, ord)">>].

host() ->
    persistent_term:get({?MODULE, host}).

%% What a record is listed by (grp), found by (idx) and ordered by (ord).
attrs({matrix_room_event, {Room, _}, _, _}) -> {Room, <<>>, 0};
attrs({matrix_room_alias, _, Room}) -> {<<>>, Room, 0};
attrs({matrix_media, _, URL, _, _, _, Created}) -> {<<>>, URL, Created};
attrs({matrix_media_remote, _, _, _, _, _, Fetched}) -> {<<>>, <<>>, Fetched};
attrs({matrix_delayed, _, US, _, _, _, _, _, _, Due, _}) -> {<<>>, US, Due};
attrs({matrix_openid, _, MXID, Expires}) -> {<<>>, MXID, Expires};
attrs({matrix_sent, {US, _}, EventID, _, Seq}) -> {US, EventID, Seq};
attrs({matrix_remote_user, _, _, _, _, _, _, _, UsedAt}) -> {<<>>, <<>>, UsedAt};
attrs({matrix_room_share, _, Room, MXID}) -> {Room, MXID, 0};
attrs({matrix_edu_retry, {Server, At, _}, _, _}) -> {Server, <<>>, At};
attrs(_) -> {<<>>, <<>>, 0}.

enc(T) -> misc:term_to_expr(T).
val(R) -> base64:encode(term_to_binary(R)).
dec(V) -> binary_to_term(base64:decode(V)).

%%--------------------------------------------------------------------
%% Rows
%%--------------------------------------------------------------------

-spec read(atom(), term()) -> [tuple()].
read(Tab, Key) ->
    T = atom_to_binary(Tab), K = enc(Key), H = host(),
    rows(sql(?SQL("select @(val)s from matrix_gw where tab=%(T)s and k=%(K)s and %(H)H"))).

%% Written whole (a row of that key replaced).
-spec write(tuple()) -> ok.
write(Rec) ->
    {Grp, Idx, Ord} = attrs(Rec),
    put_row(atom_to_binary(element(1, Rec)), enc(element(2, Rec)), enc(Grp), enc(Idx), Ord, val(Rec)).

put_row(T, K, G, I, Ord, V) ->
    H = host(),
    case ?SQL_UPSERT(H, "matrix_gw",
                     ["!server_host=%(H)s", "!tab=%(T)s", "!k=%(K)s",
                      "grp=%(G)s", "idx=%(I)s", "ord=%(Ord)d", "val=%(V)s"]) of
        ok -> ok;
        Err -> erlang:error({matrix_gw_store, T, Err})
    end.

-spec delete(atom(), term()) -> ok.
delete(Tab, Key) ->
    T = atom_to_binary(Tab), K = enc(Key), H = host(),
    _ = sql(?SQL("delete from matrix_gw where tab=%(T)s and k=%(K)s and %(H)H")),
    ok.

%% The row, deleted here, when its ord is at most Max: whoever deletes it
%% has it (one node of a cluster; the others get []).
-spec take(atom(), term(), integer()) -> [tuple()].
take(Tab, Key, Max) ->
    T = atom_to_binary(Tab), K = enc(Key), H = host(),
    case read(Tab, Key) of
        [Rec] ->
            case sql(?SQL("delete from matrix_gw where tab=%(T)s and k=%(K)s"
                          " and ord<=%(Max)d and %(H)H")) of
                {updated, 1} -> [Rec];
                _ -> []
            end;
        [] ->
            []
    end.

-spec index_read(atom(), term()) -> [tuple()].
index_read(Tab, Idx) ->
    T = atom_to_binary(Tab), I = enc(Idx), H = host(),
    rows(sql(?SQL("select @(val)s from matrix_gw where tab=%(T)s and idx=%(I)s and %(H)H"))).

%% A group's rows, by ord.
-spec group(atom(), term()) -> [tuple()].
group(Tab, Grp) ->
    T = atom_to_binary(Tab), G = enc(Grp), H = host(),
    rows(sql(?SQL("select @(val)s from matrix_gw where tab=%(T)s and grp=%(G)s and %(H)H"
                  " order by ord"))).

-spec delete_group(atom(), term()) -> ok.
delete_group(Tab, Grp) ->
    T = atom_to_binary(Tab), G = enc(Grp), H = host(),
    _ = sql(?SQL("delete from matrix_gw where tab=%(T)s and grp=%(G)s and %(H)H")),
    ok.

-spec delete_index(atom(), term()) -> ok.
delete_index(Tab, Idx) ->
    T = atom_to_binary(Tab), I = enc(Idx), H = host(),
    _ = sql(?SQL("delete from matrix_gw where tab=%(T)s and idx=%(I)s and %(H)H")),
    ok.

-spec all(atom()) -> [tuple()].
all(Tab) ->
    T = atom_to_binary(Tab), H = host(),
    rows(sql(?SQL("select @(val)s from matrix_gw where tab=%(T)s and %(H)H"))).

-spec count(atom()) -> non_neg_integer().
count(Tab) ->
    T = atom_to_binary(Tab), H = host(),
    case sql(?SQL("select @(count(*))d from matrix_gw where tab=%(T)s and %(H)H")) of
        {selected, [{N}]} -> N;
        _ -> 0
    end.

%% Tab kept at Max rows: above it, those of the lowest ord go, AtLeast of
%% them (so that the scan is not made at every insert).
-spec trim(atom(), non_neg_integer(), non_neg_integer()) -> ok.
trim(Tab, Max, AtLeast) ->
    case count(Tab) of
        N when N > Max ->
            drop_lowest(atom_to_binary(Tab), max(N - Max, AtLeast));
        _ ->
            ok
    end.

drop_lowest(T, Drop) ->
    H = host(),
    _ = sql(?SQL("delete from matrix_gw where tab=%(T)s and %(H)H and k in"
                 " (select k from matrix_gw where tab=%(T)s and %(H)H"
                 " order by ord limit %(Drop)d)")),
    ok.

%% A group kept at its Max rows of the highest ord.
-spec trim_group(atom(), term(), non_neg_integer()) -> ok.
trim_group(Tab, Grp, Max) ->
    T = atom_to_binary(Tab), G = enc(Grp), H = host(),
    case sql(?SQL("select @(count(*))d from matrix_gw where tab=%(T)s and grp=%(G)s and %(H)H")) of
        {selected, [{N}]} when N > Max ->
            Drop = N - Max,
            _ = sql(?SQL("delete from matrix_gw where tab=%(T)s and %(H)H and k in"
                         " (select k from matrix_gw where tab=%(T)s and grp=%(G)s and %(H)H"
                         " order by ord limit %(Drop)d)")),
            ok;
        _ ->
            ok
    end.

%% The rows whose ord is at most Ord (expired) go.
-spec delete_below(atom(), integer()) -> ok.
delete_below(Tab, Ord) ->
    T = atom_to_binary(Tab), H = host(),
    _ = sql(?SQL("delete from matrix_gw where tab=%(T)s and ord<=%(Ord)d and %(H)H")),
    ok.

%% A counter (the ord of a row with no record): its value, 0 when none.
-spec counter(atom(), term()) -> non_neg_integer().
counter(Tab, Key) ->
    T = atom_to_binary(Tab), K = enc(Key), H = host(),
    case sql(?SQL("select @(ord)d from matrix_gw where tab=%(T)s and k=%(K)s and %(H)H")) of
        {selected, [{N}]} -> N;
        _ -> 0
    end.

%% The counter one up, in a transaction: its new value.
-spec incr(atom(), term()) -> pos_integer().
incr(Tab, Key) ->
    T = atom_to_binary(Tab), K = enc(Key), H = host(), E = enc(<<>>), One = 1, V = <<>>,
    F = fun() ->
                case ejabberd_sql:sql_query_t(
                       ?SQL("update matrix_gw set ord=ord+1 where tab=%(T)s and k=%(K)s and %(H)H")) of
                    {updated, 1} ->
                        ok;
                    _ ->
                        ejabberd_sql:sql_query_t(
                          ?SQL_INSERT("matrix_gw", ["server_host=%(H)s", "tab=%(T)s", "k=%(K)s",
                                                    "grp=%(E)s", "idx=%(E)s", "ord=%(One)d",
                                                    "val=%(V)s"]))
                end,
                {selected, [{N}]} = ejabberd_sql:sql_query_t(
                                      ?SQL("select @(ord)d from matrix_gw where tab=%(T)s"
                                           " and k=%(K)s and %(H)H")),
                N
        end,
    {atomic, N} = ejabberd_sql:sql_transaction(H, F),
    N.

-ifdef(TEST).
clear(Tab) ->
    T = atom_to_binary(Tab), H = host(),
    _ = sql(?SQL("delete from matrix_gw where tab=%(T)s and %(H)H")),
    ok.
-endif.

sql(Q) ->
    case ejabberd_sql:sql_query(host(), Q) of
        {error, Why} = Err ->
            ?ERROR_MSG("Matrix gateway: a query of the store failed: ~p", [Why]),
            Err;
        Res ->
            Res
    end.

rows({selected, Rows}) -> [dec(V) || {V} <- Rows];
rows(_) -> [].

%%--------------------------------------------------------------------
%% Rooms
%%--------------------------------------------------------------------

%% The room's version, kind and forward extremities.
-spec save_meta(binary(), binary(), kind(), [binary()]) -> ok.
save_meta(RoomID, Version, Kind, Latest) ->
    write(#matrix_room_meta{room_id = RoomID, version = Version,
                            kind = Kind, latest = lists:sort(Latest)}).

%% Events as {EventID, JSON, StateMap | undefined}.
-spec save_events(binary(), [{binary(), map(), map() | undefined}], [binary()]) -> ok.
save_events(RoomID, Events, Latest) ->
    lists:foreach(
      fun({EventID, JSON, StateMap}) ->
              write(#matrix_room_event{key = {RoomID, EventID}, json = JSON, state_map = StateMap})
      end, Events),
    case read(matrix_room_meta, RoomID) of
        [Meta] -> write(Meta#matrix_room_meta{latest = lists:sort(Latest)});
        [] -> ok
    end.

-spec delete_events(binary(), [binary()]) -> ok.
delete_events(RoomID, EventIDs) ->
    lists:foreach(fun(EventID) -> delete(matrix_room_event, {RoomID, EventID}) end, EventIDs).

%% Everything kept of a room, or error.
-spec load(binary()) -> {ok, #{version := binary(), kind := kind(), latest := [binary()],
                               events := [{binary(), map(), map() | undefined}]}} | error.
load(RoomID) ->
    case read(matrix_room_meta, RoomID) of
        [#matrix_room_meta{version = Version, kind = Kind, latest = Latest}] ->
            Events = [{EventID, JSON, SM}
                      || #matrix_room_event{key = {_, EventID}, json = JSON, state_map = SM}
                             <- group(matrix_room_event, RoomID)],
            {ok, #{version => Version, kind => Kind, latest => Latest, events => Events}};
        [] ->
            error
    end.

-spec rooms() -> [binary()].
rooms() ->
    [R || #matrix_room_meta{room_id = R} <- all(matrix_room_meta)].

%% Forgets the room: the gateway's users have left it.
-spec delete(binary()) -> ok.
delete(RoomID) ->
    delete(matrix_room_meta, RoomID),
    delete_group(matrix_room_event, RoomID).

%%--------------------------------------------------------------------
%% The registries: one process per name in the cluster
%%--------------------------------------------------------------------

%% Pid as Tab's process for Key ({Tab, Key, Pid}, Mnesia ram_copies on
%% every node), in a transaction, unless a live one is there: ok, or
%% {exists, Other}. Two nodes asked for the same room at once start it once.
-spec register(atom(), term(), pid()) -> ok | {exists, pid()}.
register(Tab, Key, Pid) ->
    F = fun() ->
                case mnesia:read(Tab, Key, write) of
                    [{_, _, Old}] when Old /= Pid ->
                        case alive(Old) of
                            true -> {exists, Old};
                            false -> mnesia:write({Tab, Key, Pid})
                        end;
                    _ ->
                        mnesia:write({Tab, Key, Pid})
                end
        end,
    case mnesia:transaction(F) of
        {atomic, ok} -> ok;
        {atomic, {exists, _} = E} -> E;
        {aborted, Why} -> erlang:error({register, Tab, Key, Why})
    end.

%% The live process of Key; the row of one gone (its node down) is none:
%% the next start takes its place.
-spec lookup(atom(), term()) -> {ok, pid()} | {error, not_found}.
lookup(Tab, Key) ->
    case mnesia:dirty_read(Tab, Key) of
        [{_, _, Pid}] when node(Pid) == node() ->
            case is_process_alive(Pid) of
                true -> {ok, Pid};
                false -> {error, not_found}
            end;
        [{_, _, Pid}] ->
            case lists:member(node(Pid), nodes()) of
                true -> {ok, Pid};
                false -> {error, not_found}
            end;
        [] ->
            {error, not_found}
    end.

-spec alive(pid()) -> boolean().
alive(Pid) when node(Pid) == node() ->
    is_process_alive(Pid);
alive(Pid) ->
    try erpc:call(node(Pid), erlang, is_process_alive, [Pid], 5000)
    catch _:_ -> false
    end.

%%--------------------------------------------------------------------
%% From Mnesia
%%--------------------------------------------------------------------

%% Each old table Mnesia still has: its rows written here, then the
%% table deleted.
migrate() ->
    Have = mnesia:system_info(tables),
    lists:foreach(
      fun(Tab) ->
              case lists:member(Tab, Have) of
                  true ->
                      ok = mnesia:wait_for_tables([Tab], timer:minutes(1)),
                      Rows = mnesia:dirty_select(Tab, [{'_', [], ['$_']}]),
                      lists:foreach(fun copy/1, Rows),
                      ?INFO_MSG("Matrix gateway: ~B row(s) of ~ts copied from Mnesia into SQL",
                                [length(Rows), Tab]),
                      {atomic, ok} = mnesia:delete_table(Tab);
                  false ->
                      ok
              end
      end, ?OLD).

copy({matrix_user_stream, US, Stream}) ->
    put_row(<<"matrix_user_stream">>, enc(US), enc(<<>>), enc(<<>>), Stream, <<>>);
copy({matrix_sent_log, _, _}) ->
    ok;
copy({matrix_sent_seq, US, _First, Next}) ->
    put_row(<<"matrix_sent_seq">>, enc(US), enc(<<>>), enc(<<>>), Next, <<>>);
copy(Rec) ->
    write(Rec).
