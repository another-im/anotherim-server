%%% An ejabberd's Mnesia as rows for its staging database (docs/migrate.md),
%%% for migrate.sh, in a container of the image with no server and no network:
%%%
%%%   rows(Dir)        Dir is the dump export-ejabberd.sh made. On standard output a script for
%%%                    psql: COPY for each table (migrate-stage.sql made them) of what the source's
%%%                    configuration keeps in Mnesia; into left_out what is there and is not taken
%%%   passwords()      rows of users with a password in the clear, as COPY writes them (username,
%%%                    server_host, password), on standard input; their SCRAM rows on standard output
%%%
%%% mnesia.backup is read in pieces, never as a whole. mnesia.tar, a stopped
%%% server's files, is opened by a Mnesia of the same node name in this
%%% container, which makes a backup of it first (the directory of the dump
%%% stays as it is).
%%%
%%% Both are Erlang terms of the source. They are looked at as data: nothing
%%% in them is called, and what they could do is make atoms without end, which
%%% ends this container's VM and nothing else.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(migrate_mnesia).
-export([rows/1, passwords/0, backup/1, records/1]).  % the last two for the test

-include_lib("xmpp/include/xmpp.hrl").
-include_lib("xmpp/include/scram.hrl").

-define(ITERATIONS, 4096).
%% made anew by themselves, or gone with the server
-define(FLEETING, [schema, log_header, pubsub_index, pubsub_orphan, pubsub_last_item, caps_features, s2s, session, session_counter, route, route_multicast,
                   temporarily_blocked, captcha, reg_users_counter, config, local_config, muc_online_room, muc_online_users, mod_register_ip, bytestream,
                   bosh, iq_response, sasl2_session, carboncopy, mqtt_sub, mqtt_session, http_bind, http_poll, irc_custom, acl, access, last_item,
                   apush_unacked, privacy_default, oauth_token, oauth_client]).

rows(Dir) ->
    %% (standard output is the script's)
    ok = logger:remove_handler(default),
    ok = logger:add_handler(default, logger_std_h, #{level => error, config => #{type => standard_error}}),
    migrate_xep0227:start(),
    {ok, Out} = file:open("/dev/stdout", [write, raw, binary, {delayed_write, 1 bsl 20, 1000}]),
    put(out, Out),
    put(at, none),
    found(filename:join(Dir, "found")),
    File = backup(Dir),
    ok = file:write(Out, "BEGIN;\n"),
    each(File, fun record/1),
    close(),
    fewer(),
    %% (what a record gives beside its own table waited in files)
    [begin
         ok = file:close(F),
         header(T),
         {ok, In} = file:open(spill(T), [read, raw, binary]),
         through(In, Out),
         close()
     end || {{spill, T}, F} <- lists:sort(get()), is_tuple(F)],
    [left(T, "", N) || {{left, T}, N} <- lists:sort(get())],
    [left(T, "an entry that is not as this ejabberd or any before wrote it", N) || {{bad, T}, N} <- lists:sort(get())],
    [left(list_to_atom(T), "unclosed", N) || {{unclosed, T}, N} <- lists:sort(get())],
    [begin header(elsewhere), line(get(out), elsewhere, [atom_to_binary(T), N]), close() end || {{elsewhere, T}, N} <- lists:sort(get())],
    ok = file:write(Out, "COMMIT;\n"),
    ok = file:close(Out).

through(In, Out) -> case file:read(In, 1 bsl 20) of {ok, B} -> ok = file:write(Out, B), through(In, Out); eof -> file:close(In) end.
%% (as a row: a table's name is the source's text like any other)
left(T, Why, N) -> header(left_out), line(get(out), left_out, [atom_to_binary(T), list_to_binary(Why), N]), close().

%% what the running server counted (export-ejabberd.sh), and what was read here: fewer is said
fewer() ->
    %% (a table with rows of which it says nothing, though it counted others)
    Had0 = [T || {{had, T}, _} <- get()],
    [left(T, "uncounted", N) || Had0 =/= [], {{read, T}, N} <- lists:sort(get()), not lists:member(T, Had0), not lists:member(T, ?FLEETING)],
    [left(T, "had " ++ integer_to_list(Had), Read)
     || {{had, T}, Had} <- lists:sort(get()), not lists:member(T, ?FLEETING), Read <- [case get({read, T}) of undefined -> 0; N -> N end], Read < Had].

%% each(File, Fun): Fun for every record of a backup. (mnesia:traverse_backup
%% would call it in a process of its own.)
each(File, Fun) ->
    {ok, In} = mnesia_backup:open_read(File),
    each1(mnesia_backup:read(In), Fun).
each1({ok, In, []}, _) -> _ = mnesia_backup:close_read(In), ok;
each1({ok, In, Records}, Fun) -> lists:foreach(Fun, Records), each1(mnesia_backup:read(In), Fun);
each1({error, Why}, _) -> throw({failed, unicode:characters_to_binary(io_lib:format("Mnesia's backup is damaged: ~P", [Why, 10]))}).

records(File) ->
    each(File, fun(R) -> put(records, [R | case get(records) of undefined -> []; L -> L end]) end),
    lists:reverse(get(records)).

%% ---- a stopped server's files: the same Mnesia over a copy of them

backup(Dir) ->
    Sums = element(2, file:read_file(filename:join(Dir, "SHA256SUMS"))),
    case binary:match(Sums, <<"  mnesia.tar\n">>) of
        nomatch -> filename:join(Dir, "mnesia.backup");
        _ ->
            Copy = "/tmp/mnesia",
            %% (Mnesia's own files; what else lies beside them is not looked at)
            {ok, All} = erl_tar:table(filename:join(Dir, "mnesia.tar")),
            ok = erl_tar:extract(filename:join(Dir, "mnesia.tar"), [{cwd, Copy}, {files, [F || F <- All, lists:member(filename:extension(F), [".DAT", ".DCD", ".DCL", ".LOG"])]}]),
            Schema = case filelib:wildcard(Copy ++ "/schema.DAT") ++ filelib:wildcard(Copy ++ "/*/schema.DAT") of [S | _] -> S; [] -> throw({failed, <<"no schema.DAT among Mnesia's files">>}) end,
            [unclosed(F) || F <- lists:sort(filelib:wildcard(filename:dirname(Schema) ++ "/*.DAT")), filename:basename(F) =/= "schema.DAT"],
            {ok, D} = dets:open_file(schema, [{file, Schema}, {repair, false}, {keypos, 2}, {access, read}]),
            [{schema, schema, Props}] = dets:lookup(D, schema),
            ok = dets:close(D),
            Nodes = lists:append([proplists:get_value(K, Props, []) || K <- [disc_copies, disc_only_copies, ram_copies]]),
            [Node | _] = Nodes,
            [Name, Host] = string:split(atom_to_list(Node), "@"),
            os:cmd("epmd -daemon"),
            {ok, _} = net_kernel:start([list_to_atom(Name ++ "@" ++ Host), case lists:member($., Host) of true -> longnames; false -> shortnames end]),
            Node = node(),
            application:load(mnesia),
            application:set_env(mnesia, dir, filename:dirname(Schema)),
            ok = mnesia:start(),
            %% (of a cluster this is one node: it is not to wait for the others)
            ok = mnesia:set_master_nodes([Node]),
            Tables = mnesia:system_info(local_tables),
            [mnesia:force_load_table(T) || length(Nodes) > 1, T <- Tables],
            case mnesia:wait_for_tables(Tables, 3600000) of ok -> ok; W -> throw({failed, unicode:characters_to_binary(io_lib:format("Mnesia's tables do not load: ~P", [W, 20]))}) end,
            ok = mnesia:backup("/tmp/mnesia.backup"),
            stopped = mnesia:stop(),
            "/tmp/mnesia.backup"
    end.

%% A table on the disk alone is a dets file. One that was not closed (its server was killed) is repaired when
%% it is opened, and Erlang/OTP 21 to 28.5.0.8 lose rows by that (OTP-20527): what hangs under one key, once
%% it has grown past the largest there was at the last orderly close. So each such file is counted here by
%% itself, and the repair is tried on a copy: what does not find every row does not go on.
unclosed(File) ->
    {ok, In} = file:open(File, [read, raw, binary]),
    try file:pread(In, 0, 32) of
        {ok, <<_:32, 16#0abcdef:32, 0:32, Type:32, _:96, Kp:32>>} ->
            Seen = ets:new(seen, [set]),
            ok = active(In, 1336, Type, Kp, Seen),
            Held = ets:info(Seen, size),
            ets:delete(Seen),
            Try = File ++ ".try",
            {ok, _} = file:copy(File, Try),
            Rows = case dets:open_file(try_, [{file, Try}, {type, element(Type, {set, bag, duplicate_bag})}, {keypos, Kp}, {repair, true}]) of
                       {ok, _} -> N = dets:info(try_, size), _ = dets:close(try_), N;
                       {error, _} -> 0
                   end,
            _ = file:delete(Try),
            T = filename:basename(File, ".DAT"),
            Rows >= Held orelse
                throw({failed, unicode:characters_to_binary(io_lib:format("the old server did not close its table ~ts, which holds ~b rows, and the Erlang of this image finds ~b of them (OTP-20527). An image with Erlang/OTP 28.5.0.9 or later reads it", [T, Held, Rows]))}),
            Rows > 0 andalso put({unclosed, T}, Rows);
        _ -> ok
    after file:close(In)
    end.
%% (1336: the header, its reserve and the array of the segments' parts, dets_v9's BASE)
%% every collection of rows that is in use, from Pos on: its size, its mark, the rows; it has a place of a power of two
active(In, Pos, Type, Kp, Seen) ->
    case file:pread(In, Pos, 8) of
        {ok, <<Size:32, 16#12345678:32>>} when Size > 8 ->
            Next = try {ok, B} = file:pread(In, Pos + 8, Size - 8),
                       true = byte_size(B) == Size - 8,
                       _ = [ets:insert(Seen, {digest(case Type of 1 -> element(Kp, binary_to_term(R)); _ -> R end)}) || R <- collected(Type, B)],
                       place(Size, 16)
                   catch _:_ -> 16
                   end,
            active(In, Pos + Next, Type, Kp, Seen);
        {ok, <<_:64>>} -> active(In, Pos + 16, Type, Kp, Seen);
        _ -> ok
    end.
digest(R) when is_binary(R) -> <<D:8/binary, _/binary>> = erlang:md5(R), D;
digest(K) -> digest(<<0, (term_to_binary(K))/binary>>).
place(Size, P) when P >= Size -> P;
place(Size, P) -> place(Size, 2 * P).
collected(_, <<>>) -> [];
collected(1, <<N:32, B/binary>>) -> S = N - 4, <<R:S/binary, More/binary>> = B, [R | collected(1, More)];
collected(T, <<N:32, B/binary>>) -> S = N - 4, <<Rs:S/binary, More/binary>> = B, collected(1, Rs) ++ collected(T, More).

%% ---- what the configuration keeps there

found(File) ->
    {ok, B} = file:read_file(File),
    Lines = [binary:split(L, <<"\t">>, [global]) || L <- binary:split(B, <<"\n">>, [global, trim_all])],
    put(hosts, [H || [<<"host">>, H | _] <- Lines]),
    [put({had, binary_to_atom(T)}, binary_to_integer(N)) || [<<"count">>, <<"-">>, T, N] <- Lines],
    [put({mnesia, <<"ejabberd_auth">>, H}, true) || [<<"auth">>, H, <<"mnesia">> | _] <- Lines],
    [put({mnesia, M, H}, true) || [<<"store">>, H, M, <<"mnesia">> | _] <- Lines],
    [put({service, M, S}, H) || [<<"service">>, H, M, S | _] <- Lines].
%% kept(Module, Domain): the module of that domain has its data in Mnesia
kept(M, H) -> get({mnesia, M, H}) == true.
%% whose a service's address is
served(M, S) -> case get({service, M, S}) of undefined -> <<>>; H -> H end.

%% ---- the output

record({schema, _, _}) -> ok;
record({schema, _}) -> ok;
record(R) when is_tuple(R) ->
    T = element(1, R),
    add({read, T}),
    try case rows_of(R) of Rs when is_list(Rs) -> [{Q, cells(Q, Cs)} || {Q, Cs} <- Rs]; No -> No end of
        [] -> ok;
        [{Table, _} | _] = Rows ->
            header(Table),
            [ok = file:write(case Q of Table -> get(out); _ -> spilled(Q) end, L) || {Q, L} <- Rows];
        left -> lists:member(T, ?FLEETING) orelse add({left, T});
        elsewhere -> add({elsewhere, T})
    catch _:_ -> add({bad, T})
    end;
record(_) -> ok.
add(K) -> put(K, case get(K) of undefined -> 1; N -> N + 1 end).

header(T) ->
    get(at) == T orelse begin
        close(),
        put(at, T),
        ok = file:write(get(out), ["COPY ", atom_to_binary(T), " (", columns(T), ") FROM STDIN;\n"])
    end.
close() -> get(at) == none orelse (ok = file:write(get(out), "\\.\n")), put(at, none).
line(F, T, Cs) -> ok = file:write(F, cells(T, Cs)).
cells(T, Cs) ->
    length(Cs) == length(string:split(columns(T), ",", all)) orelse error(T),
    iolist_to_binary([lists:join($\t, [cell(C) || C <- Cs]), $\n]).
spill(T) -> "/tmp/rows." ++ atom_to_list(T).
spilled(T) ->
    case get({spill, T}) of
        undefined -> {ok, F} = file:open(spill(T), [write, raw, binary, {delayed_write, 1 bsl 18, 1000}]), put({spill, T}, F), F;
        F -> F
    end.
cell(null) -> <<"\\N">>;
cell(true) -> <<"t">>;
cell(false) -> <<"f">>;
cell(N) when is_integer(N) -> integer_to_binary(N);
%% (no text of PostgreSQL's holds a NUL, or what is not UTF-8)
cell(B) when is_binary(B) -> true = is_list(unicode:characters_to_list(B)), migrate_xep0227:copy(binary:replace(B, <<0>>, <<>>, [global]));
cell({{_, _, _}, {_, _, _}} = T) -> list_to_binary(io_lib:format("~4..0b-~2..0b-~2..0b ~2..0b:~2..0b:~2..0b", tuple_to_list(element(1, T)) ++ tuple_to_list(element(2, T)))).

columns(left_out) -> "name, why, n";
columns(no_password) -> "username, server_host";
columns(elsewhere) -> "name, n";
columns(users) -> "username, server_host, type, password, serverkey, salt, iterationcount";
columns(rosterusers) -> "username, server_host, jid, nick, subscription, approved, ask, askmessage, server, subscribe, type";
columns(rostergroups) -> "username, server_host, jid, grp";
columns(roster_version) -> "username, server_host, version";
columns(privacy_default_list) -> "username, server_host, name";
columns(privacy_list) -> "username, server_host, name, id";
columns(privacy_list_data) -> "id, t, value, action, ord, match_all, match_iq, match_message, match_presence_in, match_presence_out";
columns(spool) -> "username, server_host, xml, seq";
columns(last) -> "username, server_host, seconds, state";
columns(private_storage) -> "username, server_host, namespace, data";
columns(vcard) -> "username, server_host, vcard";
columns(vcard_search) -> "username, lusername, server_host, fn, lfn, family, lfamily, given, lgiven, middle, lmiddle, nickname, lnickname, bday, lbday, "
                             "ctry, lctry, locality, llocality, email, lemail, orgname, lorgname, orgunit, lorgunit";
columns(muc_room) -> "name, host, server_host, opts";
columns(muc_room_subscribers) -> "room, host, jid, nick, nodes";
columns(muc_registered) -> "jid, host, server_host, nick";
columns(push_session) -> "username, server_host, timestamp, service, node, xml";
columns(motd) -> "username, server_host, xml";
columns(sr_group) -> "name, server_host, opts";
columns(sr_user) -> "jid, server_host, grp";
columns(archive) -> "username, server_host, timestamp, peer, bare_peer, xml, txt, kind, nick, origin_id, id, created_at";
columns(archive_prefs) -> "username, server_host, def, always, never";
columns(pubsub_node) -> "host, node, parent, plugin, nodeid";
columns(pubsub_node_option) -> "nodeid, name, val";
columns(pubsub_state) -> "nodeid, jid, affiliation, subscriptions";
columns(pubsub_item) -> "nodeid, itemid, publisher, creation, modification, payload";
columns(auth_fast_tokens) -> "username, server_host, ua, type, token, created_at, expires";
columns(invite_token) -> "token, username, server_host, invitee, created_at, expires, type, account_name";
columns(tombstones) -> "username, server_host, deleted_at";
columns(apush_sibling) -> "username, server_host, push_id, prim, node, service, xdata";
columns(client_access) -> "username, server_host, client_id, last_seen, data".

%% ---- a record: the rows it is in SQL, `left` when it is of no module we
%% know, `elsewhere` when its module keeps that domain's data in the database,
%% is off, or the domain does not move. (The record's own table comes first.)

rows_of({passwd, Key, P}) ->
    {U, S} = {element(1, Key), element(2, Key)},
    if_kept(<<"ejabberd_auth">>, S, fun() -> case password(P) of [] -> [{no_password, [U, S]}]; Cs -> [{users, [U, S | C]} || C <- Cs] end end);
rows_of({roster, _, {U, S}, Jid, Name, Sub, Ask, Groups, AskMessage, _}) ->
    rows_of({roster, x, {U, S}, Jid, Name, Sub, false, Ask, Groups, AskMessage, x});
rows_of({roster, _, {U, S}, Jid, Name, Sub, Approved, Ask, Groups, AskMessage, _}) ->
    J = jid:encode(jid:tolower(Jid)),
    if_kept(<<"mod_roster">>, S, fun() ->
        [{rosterusers, [U, S, J, Name, maps:get(Sub, #{both => <<"B">>, to => <<"T">>, from => <<"F">>, none => <<"N">>}), Approved == true,
                        maps:get(Ask, #{subscribe => <<"S">>, unsubscribe => <<"U">>, both => <<"B">>, out => <<"O">>, in => <<"I">>, none => <<"N">>}),
                        iolist_to_binary(AskMessage), <<"N">>, <<>>, <<"item">>]}
         | [{rostergroups, [U, S, J, G]} || G <- Groups]]
    end);
rows_of({roster_version, {U, S}, V}) -> if_kept(<<"mod_roster">>, S, fun() -> [{roster_version, [U, S, V]}] end);
rows_of({privacy, {U, S}, Default, Lists}) ->
    if_kept(<<"mod_privacy">>, S, fun() ->
        Ls = [begin
                  Id = case get(list) of undefined -> 1; N -> N + 1 end, put(list, Id),
                  [{privacy_list, [U, S, Name, Id]} | [{privacy_list_data, [Id | tuple_to_list(mod_privacy_sql:item_to_raw(I))]} || I <- Items]]
              end || {Name, Items} <- Lists],
        lists:append(Ls) ++ [{privacy_default_list, [U, S, Default]} || is_binary(Default)]
    end);
rows_of({offline_msg, {U, S}, Ts, _Expire, From, To, El}) ->
    if_kept(<<"mod_offline">>, S, fun() ->
        P = xmpp:set_from_to(xmpp:decode(xmlel(El), ?NS_CLIENT, [ignore_els]), From, To),
        P1 = case is_tuple(Ts) of true -> misc:add_delay_info(P, jid:make(S), Ts, <<"Offline Storage">>); false -> P end,
        [{spool, [U, S, fxml:element_to_binary(xmpp:encode(P1)), case is_tuple(Ts) of true -> misc:now_to_usec(Ts); false -> 0 end]}]
    end);
rows_of({last_activity, {U, S}, Ts, Status}) -> if_kept(<<"mod_last">>, S, fun() -> [{last, [U, S, integer_to_binary(Ts), iolist_to_binary(Status)]}] end);
rows_of({private_storage, {U, S, Ns}, El}) -> if_kept(<<"mod_private">>, S, fun() -> [{private_storage, [U, S, Ns, fxml:element_to_binary(El)]}] end);
rows_of({vcard, {U, S}, El}) -> if_kept(<<"mod_vcard">>, S, fun() -> [{vcard, [U, S, fxml:element_to_binary(El)]}] end);
rows_of(R) when element(1, R) == vcard_search, tuple_size(R) == 26 ->
    [_, _, {U, S}, Lu | Fields] = tuple_to_list(R),
    if_kept(<<"mod_vcard">>, S, fun() -> [{vcard_search, [U, Lu, S | [case F of undefined -> <<>>; _ -> iolist_to_binary(F) end || F <- Fields]]}] end);
rows_of({muc_room, {Name, Host}, Opts}) ->
    S = served(<<"mod_muc">>, Host),
    if_kept(<<"mod_muc">>, S, fun() ->
        Subs = case lists:keyfind(subscribers, 1, Opts) of {_, L} when is_list(L) -> L; _ -> [] end,
        [{muc_room, [Name, Host, S, misc:term_to_expr(lists:keydelete(subscribers, 1, Opts))]}
         | [{muc_room_subscribers, [Name, Host, jid:encode(jid:remove_resource(case J of #jid{} -> J; _ -> jid:make(J) end)), Nick, misc:term_to_expr(Nodes)]} || {J, Nick, Nodes} <- Subs]]
    end);
rows_of({muc_registered, {{U, S0}, Host}, Nick}) ->
    %% (a nick for one room has the room's address there)
    S = served(<<"mod_muc">>, lists:last(binary:split(Host, <<"@">>))),
    if_kept(<<"mod_muc">>, S, fun() -> [{muc_registered, [jid:encode({U, S0, <<>>}), Host, S, Nick]}] end);
rows_of({push_session, {U, S}, Ts, Service, Node, X}) ->
    if_kept(<<"mod_push">>, S, fun() -> [{push_session, [U, S, misc:now_to_usec(Ts), jid:encode(Service), Node, xml(X)]}] end);
rows_of({motd, S, El}) -> if_kept(<<"mod_announce">>, S, fun() -> [{motd, [<<>>, S, fxml:element_to_binary(El)]}] end);
rows_of({motd_users, {<<>>, _}, _}) -> [];
rows_of({motd_users, {U, S}, _}) -> if_kept(<<"mod_announce">>, S, fun() -> [{motd, [U, S, <<>>]}] end);
rows_of({sr_group, {G, S}, Opts}) -> if_kept(<<"mod_shared_roster">>, S, fun() -> [{sr_group, [G, S, misc:term_to_expr(Opts)]}] end);
rows_of({sr_user, {U, S0}, {G, S}}) -> if_kept(<<"mod_shared_roster">>, S, fun() -> [{sr_user, [jid:encode({U, S0, <<>>}), S, G]}] end);
rows_of({archive_msg, Us, Id, Ts, Peer, Bare, Packet, Nick, Type}) -> rows_of({archive_msg, Us, Id, Ts, Peer, Bare, Packet, Nick, Type, <<>>});
rows_of({archive_msg, {U, S0}, _Id, Ts, Peer, _Bare, Packet, Nick, Type, Origin}) ->
    S = case Type of groupchat -> served(<<"mod_muc">>, S0); chat -> S0 end,
    if_kept(<<"mod_mam">>, S, fun() ->
        El = xmlel(Packet),
        [{archive, [case Type of groupchat -> jid:encode({U, S0, <<>>}); chat -> U end, S, misc:now_to_usec(Ts), jid:encode(jid:tolower(Peer)),
                    jid:encode(jid:tolower(jid:remove_resource(Peer))), fxml:element_to_binary(El), fxml:get_subtag_cdata(El, <<"body">>),
                    atom_to_binary(Type), Nick, Origin, 0, calendar:now_to_datetime(Ts)]}]
    end);
rows_of({archive_prefs, {U, S}, Default, Always, Never}) ->
    if_kept(<<"mod_mam">>, S, fun() -> [{archive_prefs, [U, S, atom_to_binary(Default), misc:term_to_expr(Always), misc:term_to_expr(Never)]}] end);
rows_of({pubsub_node, {Host, Node}, Id, Parents, Type, _Owners, Options}) ->
    S = case Host of {_, S0, _} -> S0; _ -> served(<<"mod_pubsub">>, Host) end,
    if_kept(<<"mod_pubsub">>, S, fun() ->
        [{pubsub_node, [node_flat_sql:encode_host(Host), Node, case Parents of [P | _] -> P; _ -> <<>> end, Type, Id]}
         | [{pubsub_node_option, [Id, atom_to_binary(K), misc:term_to_expr(V)]} || {K, V} <- Options]]
    end);
%% (whose these two are the node says: migrate-stage.sql takes out those of none)
rows_of({pubsub_state, {Jid, Id}, _, _, Aff, Subs}) ->
    [{pubsub_state, [Id, jid:encode(Jid), node_flat_sql:encode_affiliation(Aff), node_flat_sql:encode_subscriptions(Subs)]} || kept_somewhere(<<"mod_pubsub">>)];
rows_of({pubsub_item, {Item, Id}, _, {C, _}, {M, Jid}, Payload}) ->
    [{pubsub_item, [Id, Item, jid:encode(Jid), pubsub_time(C), pubsub_time(M), iolist_to_binary([fxml:element_to_binary(X) || X <- Payload])]} || kept_somewhere(<<"mod_pubsub">>)];
rows_of({mod_auth_fast, {S, U, <<T, ":", Ua/binary>>}, Token, Created, Expires}) ->
    if_kept(<<"mod_auth_fast">>, S, fun() -> [{auth_fast_tokens, [U, S, base64:encode(Ua), <<T>>, Token, seconds(Created), seconds(Expires)]}] end);
rows_of({invite_token, Token, {U, S}, Invitee, Created, Expires, Type, Account}) ->
    if_kept(<<"mod_invites">>, S, fun() ->
        [{invite_token, [Token, U, S, Invitee, Created, Expires, maps:get(Type, #{roster_only => <<"R">>, account_subscription => <<"S">>, account_only => <<"A">>, reset_token => <<"T">>}), Account]}]
    end);
rows_of({tombstone, {U, S}, Time}) -> if_kept(<<"mod_tombstones">>, S, fun() -> [{tombstones, [U, S, Time]}] end);
rows_of({apush_sibling, {U, S}, Id, Primary, Node, Service, X}) ->
    if_kept(<<"mod_apush">>, S, fun() ->
        [{apush_sibling, [U, S, case is_tuple(Id) of true -> misc:now_to_usec(Id); false -> Id end, Primary, Node, case is_tuple(Service) of true -> jid:encode(Service); false -> Service end, xml(X)]}]
    end);
rows_of({client_access, {U, S}, Clients}) ->
    if_kept(<<"mod_client_access">>, S, fun() -> [{client_access, [U, S, Id, maps:get(last, C, 0), base64:encode(term_to_binary(C))]} || {Id, C} <- maps:to_list(Clients)] end);
rows_of(_) -> left.

if_kept(M, S, Fun) -> case kept(M, S) of true -> Fun(); false -> elsewhere end.
kept_somewhere(M) -> lists:any(fun(H) -> kept(M, H) end, get(hosts)).
xmlel(#xmlel{} = El) -> El;
xmlel(P) -> xmpp:encode(P, ?NS_CLIENT).
xml(undefined) -> <<>>;
xml(B) when is_binary(B) -> B;
xml(X) -> fxml:element_to_binary(xmlel(X)).
seconds(N) -> calendar:gregorian_seconds_to_datetime(N + 62167219200).
%% as node_flat_sql writes it
pubsub_time({A, B, C}) -> list_to_binary(io_lib:format("~6..0b:~6..0b:~6..0b", [A, B, C])).

%% ---- passwords: the columns of users from type on

%% (an empty one lets nobody in at the source; keys made of it would let everybody in)
password(<<>>) -> [];
password(P) when is_binary(P) -> scram(P);
password({scram, Stored, Server, Salt, Iterations}) -> [[2, Stored, Server, Salt, Iterations]];
password(#scram{storedkey = Stored, serverkey = Server, salt = Salt, hash = Hash, iterationcount = N}) ->
    [[maps:get(Hash, #{sha => 2, sha256 => 3, sha512 => 4}), Stored, Server, Salt, N]].
%% one that is there in the clear gets all three hashes, and is not written
scram(P) ->
    [begin
         Salt = crypto:strong_rand_bytes(16),
         Salted = scram:salted_password(Hash, P, Salt, ?ITERATIONS),
         [Type, base64:encode(scram:stored_key(Hash, scram:client_key(Hash, Salted))), base64:encode(scram:server_key(Hash, Salted)), base64:encode(Salt), ?ITERATIONS]
     end || {Type, Hash} <- [{2, sha}, {3, sha256}, {4, sha512}]].

passwords() ->
    migrate_xep0227:start(),
    io:setopts([binary, {encoding, latin1}]),
    {ok, Out} = file:open("/dev/stdout", [write, raw, binary, {delayed_write, 1 bsl 20, 1000}]),
    lines(Out),
    ok = file:close(Out).
lines(Out) ->
    case file:read_line(standard_io) of
        eof -> ok;
        {ok, L} ->
            [U, S, P] = binary:split(string:trim(L, trailing, "\n"), <<"\t">>, [global]),
            [line(Out, users, [plain(U), plain(S) | C]) || C <- scram(plain(P))],
            lines(Out)
    end.
%% COPY's own writing undone
plain(B) -> plain(B, <<>>).
plain(<<"\\", C, R/binary>>, A) -> plain(R, <<A/binary, (case C of $t -> $\t; $n -> $\n; $r -> $\r; $b -> $\b; $f -> $\f; $v -> $\v; _ -> C end)>>);
plain(<<C, R/binary>>, A) -> plain(R, <<A/binary, C>>);
plain(<<>>, A) -> A.
