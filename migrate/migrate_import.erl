%%% The import of a dump (docs/migrate.md, "The dump": XEP-0227) into
%%% a running node of the target, by ejabberd's own functions: accounts,
%%% rosters, vCards, private storage, block lists, offline messages, archive
%%% preferences, push registrations, PEP and pubsub, rooms. Not the archives:
%%% those are migrate.sql's. migrate.sh copies this file and the dump's into
%%% the node, compiles it there and calls
%%%
%%%   migrate_import:run(Dir, write | check)
%%%
%%% write writes every record; check reads what the server holds and says what
%%% differs, which is the report. Dir has the dump without its archives and
%%% given (the addresses that come from it, one a line) and rooms (where its
%%% rooms may be), and gets
%%% result.jsonl. The deployment is empty before: nobody's data is here but
%%% what this wrote (migrate.sh sees to it).
%%% No message, password or key is printed or logged.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(migrate_import).
-export([run/2]).  % the dump itself is in Dir/dump, what migrate.sh says in Dir

-include_lib("xmpp/include/xmpp.hrl").
-include_lib("xmpp/include/scram.hrl").
-include("mod_roster.hrl").
-include("mod_offline.hrl").
-include("mod_privacy.hrl").
-include("mod_mam.hrl").
-include("pubsub.hrl").
-include("ejabberd_sql_pt.hrl").

-define(LONG, {left, "a name longer than the database takes"}).
-define(NS_POSITIONS, <<"urn:xmpp:mds:displayed:0">>).
-define(KINDS, ["accounts", "roster", "vcard", "private", "blocklist", "offline", "prefs", "last", "push", "pubsub"]).

run(Top, Mode) ->
    Dir = filename:join(Top, "dump"),
    Tab = ets:new(migrate, [public, {read_concurrency, true}]),
    try
        put(mode, Mode),
        %% (what is compared is the database's)
        forget(),
        Keep = given(Top), Rooms = given(Top, "rooms"),
        read(Dir, "owners.jsonl", fun(#{<<"host">> := H, <<"owner">> := O, <<"file">> := F}, _) ->
                                             match == re:run(F, "^[A-Za-z0-9._=-]+/[A-Za-z0-9._=-]+$", [{capture, none}]) orelse throw("a file of the dump is not where a dump has it"),
                                             ets:insert(Tab, {{"accounts", {H, O}}, filename:join(Dir, F)});
                                     (_, _) -> ok end),
        read(Dir, "extras.jsonl", fun(#{<<"host">> := H, <<"user">> := U}, Line) -> ets:insert(Tab, {{"extras", {H, U}}, Line}) end),
        read(Dir, "rooms.jsonl", fun(#{<<"host">> := H, <<"room">> := R}, Line) -> ets:insert(Tab, {{"rooms", {H, R}}, Line}) end),
        read(Dir, "pubsub.jsonl", fun(#{<<"host">> := H}, Line) -> ets:insert(Tab, {{"pubsub", {H, <<>>}}, Line}) end),
        %% nothing of a domain the dump does not say it has
        {ok, Man} = file:read_file(filename:join(Dir, "manifest.json")),
        Own = maps:get(<<"hosts">>, json:decode(Man)),
        [throw(["the dump has something of ", H, ", which is not among its domains"]) || {{_, {H, _}}, _} <- ets:tab2list(Tab), not is_map_key(H, Own)],
        %% each of its kind; and a service below one of the dump's own domains, or rooms where
        %% the operator has said so: else it is another's. (What stays behind is nobody's matter)
        Below = fun(H) -> lists:any(fun({D, <<"accounts">>}) -> lists:suffix("." ++ binary_to_list(D), binary_to_list(H)); (_) -> false end, maps:to_list(Own)) end,
        [case {Kind, maps:get(H, Own)} of
             {K, <<"accounts">>} when K == "accounts"; K == "extras" -> ok;
             {K, V} when {K, V} == {"rooms", <<"rooms">>}; {K, V} == {"pubsub", <<"pubsub">>} -> Below(H) orelse is_map_key(H, Rooms) orelse not needed(Tab, K, H, Keep) orelse throw(["the address ", H, " is below none of the dump's domains"]);
             _ -> throw(["the dump has something of ", H, ", which it says is something else"])
         end || [Kind, H] <- lists:usort(ets:match(Tab, {{'$1', {'$2', '_'}}, '_'}))],
        Hosts = hosts(Tab, Keep),
        [throw(["somebody is signed in at ", H, ": the import is for before the users come"])
         || Mode == write, H <- Hosts, lists:member(H, ejabberd_option:hosts()), ejabberd_sm:get_vh_session_list(H) /= []],
        %% its hourly clean-up may not meet an account half brought over; it
        %% runs again from the node's next start
        [gen_mod:stop_module(H, mod_account_quota) || Mode == write, H <- ejabberd_option:hosts(),
                                                      gen_mod:is_loaded(H, mod_account_quota)],
        Ids = archive_ids(Tab),
        pmap(fun(K) -> user(Tab, K, Keep, Ids) end, keys(Tab, "accounts")),
        pmap(fun(K) -> room(Tab, K, Keep) end, keys(Tab, "rooms")),
        [service(Tab, H, Ids) || [H] <- ets:match(Tab, {{"pubsub", {'$1', <<>>}}, '_'}), kept(H, Keep) orelse left_service(Tab, H)],
        forget(),
        result(Tab, Top)
    catch
        throw:Why -> {error, unicode:characters_to_binary(Why)}
    after
        ets:delete(Tab)
    end.

%% ejabberd's caches, on every node
forget() ->
    [ets_cache:clear(C, ejabberd_cluster:get_nodes()) || C <- ets_cache:all(), lists:suffix("_cache", atom_to_list(C))].

keys(Tab, Kind) -> lists:sort([K || [K] <- ets:match(Tab, {{Kind, '$1'}, '_'})]).

%% ---- the dump

given(Dir) -> given(Dir, "given").
given(Dir, Name) ->
    {ok, B} = file:read_file(filename:join(Dir, Name)),
    maps:from_keys(binary:split(B, <<"\n">>, [global, trim_all]), true).

kept(JID, Keep) -> is_map_key(JID, Keep).

read(Dir, Name, Fun) ->
    {ok, F} = file:open(filename:join(Dir, Name), [read, raw, binary, {read_ahead, 1 bsl 20}]),
    read_lines(F, Fun),
    file:close(F).

read_lines(F, Fun) ->
    case file:read_line(F) of
        {ok, Line} -> Fun(json:decode(Line), Line), read_lines(F, Fun);
        eof -> ok
    end.

%% a line of JSON, decoded when its turn comes
record(Tab, Kind, K) ->
    case ets:lookup(Tab, {Kind, K}) of
        [{_, Line}] -> json:decode(Line);
        [] -> #{}
    end.

%% an account's kinds, each with what its function below takes, #{} for nothing
%% (a file that is no XML is an account that cannot come, counted, and not the end of all)
account_of(Tab, {H, U} = K) ->
    try account_of1(Tab, K)
    catch _:_ ->
        note(Tab, H, "accounts", failed, 1),
        look(Tab, <<U/binary, "@", H/binary>>, "its file cannot be read: nothing of it came"),
        #{"accounts" => #{scram => [], password => <<>>, disabled => false}, "pubsub" => #{}, "roster" => #{}, "vcard" => #{}, "private" => #{},
          "blocklist" => #{}, "offline" => #{}, "prefs" => #{}, "last" => #{}, "push" => #{}}
    end.
account_of1(Tab, K) ->
    [{_, File}] = ets:lookup(Tab, {"accounts", K}),
    {ok, B} = file:read_file(File),
    #xmlel{name = <<"user">>, attrs = As, children = Cs} = parse(re:replace(B, "^<\\?xml[^>]*>\\s*", "", [{return, binary}])),
    X = record(Tab, "extras", K),
    Queries = fun(Ns) -> [E || #xmlel{name = <<"query">>, children = Es} = Q <- Cs, ns(Q) == Ns, #xmlel{} = E <- Es] end,
    #{"accounts" => #{scram => [S || #xmlel{name = <<"scram-credentials">>} = E <- Cs, S <- scram(E)], password => proplists:get_value(<<"password">>, As, <<>>),
                      disabled => maps:get(<<"disabled">>, X, false)},
      "roster" => some(#{items => Queries(?NS_ROSTER), pending => [attr(<<"from">>, P) || #xmlel{name = <<"presence">>} = P <- Cs]}),
      "vcard" => hd([#{xml => V} || #xmlel{name = <<"vCard">>} = V <- Cs] ++ [#{}]),
      "private" => some(#{items => Queries(?NS_PRIVATE)}),
      "blocklist" => privacy(Queries(?NS_PRIVACY)),
      "offline" => some(#{items => [M || #xmlel{name = <<"offline-messages">>, children = Ms} <- Cs, #xmlel{name = <<"message">>} = M <- Ms]}),
      "prefs" => maps:get(<<"prefs">>, X, #{}),
      "last" => case X of #{<<"last">> := T} -> #{time => T}; _ -> #{} end,
      "push" => some(#{items => maps:get(<<"push">>, X, [])}),
      "pubsub" => some(#{nodes => pubsub([P || #xmlel{name = <<"pubsub">>} = P <- Cs], maps:get(<<"times">>, X, #{}))})}.

some(M) -> case lists:all(fun(V) -> V == [] end, maps:values(M)) of true -> #{}; false -> M end.
attr(N, El) -> fxml:get_tag_attr_s(N, El).
ns(El) -> attr(<<"xmlns">>, El).

scram(El) ->
    Value = fun(N) -> base64:decode(fxml:get_subtag_cdata(El, N)) end,
    %% (the rounds are bounded: a client and this server compute them at a sign-in)
    [#scram{hash = Hash, storedkey = base64:encode(Stored), serverkey = base64:encode(Server), salt = base64:encode(Value(<<"salt">>)), iterationcount = N}
     || {Name, Hash, Size} <- [{<<"SCRAM-SHA-1">>, sha, 20}, {<<"SCRAM-SHA-256">>, sha256, 32}, {<<"SCRAM-SHA-512">>, sha512, 64}], Name == attr(<<"mechanism">>, El),
        N <- [binary_to_integer(fxml:get_subtag_cdata(El, <<"iter-count">>))], N >= 1, N =< 1000000,
        Stored <- [Value(<<"stored-key">>)], Server <- [Value(<<"server-key">>)], byte_size(Stored) == Size, byte_size(Server) == Size].

privacy([]) -> #{};
privacy(Els) ->
    Lists = [{attr(<<"name">>, L), [rule(I) || #xmlel{name = <<"item">>} = I <- Is]} || #xmlel{name = <<"list">>, children = Is} = L <- Els],
    #{default => hd([attr(<<"name">>, D) || #xmlel{name = <<"default">>} = D <- Els] ++ [none]),
      lists => [{N, [R || R <- Rs, R /= bad]} || {N, Rs} <- Lists],
      bad => length([bad || {_, Rs} <- Lists, bad <- Rs])}.

rule(#xmlel{children = Cs} = El) ->
    [Iq, Msg, In, Out] = Kinds = [lists:member(N, [C || #xmlel{name = C} <- Cs]) || N <- [<<"iq">>, <<"message">>, <<"presence-in">>, <<"presence-out">>]],
    Value = attr(<<"value">>, El),
    try
        {Type, V} = case attr(<<"type">>, El) of
                        <<>> -> {none, none};
                        <<"jid">> -> {jid, jid:tolower(jid:decode(Value))};
                        <<"group">> -> {group, Value};
                        <<"subscription">> -> {subscription, atom(Value, [none, both, from, to], bad)}
                    end,
        true = V /= bad,
        #listitem{type = Type, value = V, action = atom(attr(<<"action">>, El), [allow, deny], deny), order = binary_to_integer(attr(<<"order">>, El)),
                  match_all = not lists:member(true, Kinds), match_iq = Iq, match_message = Msg, match_presence_in = In, match_presence_out = Out}
    catch _:_ -> bad
    end.

%% nodes, of the two <pubsub/> and the items' times
pubsub(Els, Times) ->
    [Owner, Data] = [[C || #xmlel{children = Cs} = P <- Els, ns(P) == Ns, #xmlel{} = C <- Cs] || Ns <- [?NS_PUBSUB_OWNER, ?NS_PUBSUB]],
    Of = fun(What, L, Name) -> [C || #xmlel{name = W, children = Cs} = E <- L, W == What, attr(<<"node">>, E) == Name, #xmlel{} = C <- Cs] end,
    Names = lists:usort([attr(<<"node">>, E) || #xmlel{name = W} = E <- Owner ++ Data, W == <<"configure">> orelse W == <<"items">>]),
    [begin
         Items = Of(<<"items">>, Data, N),
         #{node => N,
           config => maps:from_list([{V, [fxml:get_tag_cdata(C) || #xmlel{name = <<"value">>} = C <- Cs]}
                                     || #xmlel{name = <<"x">>, children = Fs} <- Of(<<"configure">>, Owner, N), #xmlel{name = <<"field">>, children = Cs} = F <- Fs,
                                        <<"pubsub#", V/binary>> <- [attr(<<"var">>, F)]]),
           affiliations => [{attr(<<"jid">>, A), attr(<<"affiliation">>, A)} || A <- Of(<<"affiliations">>, Owner, N)],
           subscribers => [attr(<<"jid">>, S) || S <- Of(<<"subscriptions">>, Owner, N), attr(<<"subscription">>, S) == <<"subscribed">>],
           items => [#{id => attr(<<"id">>, I), publisher => attr(<<"publisher">>, I), time => T, payload => [P || #xmlel{} = P <- I#xmlel.children]}
                     || {I, T} <- lists:zip(Items, times(maps:get(N, Times, []), length(Items)))]}
     end || N <- Names].

%% (none given: a second each from the year 2000 on, which keeps their order)
times(Ts, N) when length(Ts) == N -> Ts;
times(_, N) -> [946684800000000 + I * 1000000 || I <- lists:seq(1, N)].

%% every host of the dump that has something must be served here
hosts(Tab, Keep) ->
    Hosts = [K || {Kind, H} = K <- lists:usort([{Kind, H} || [Kind, H] <- ets:match(Tab, {{'$1', {'$2', '_'}}, '_'})]), needed(Tab, Kind, H, Keep)],
    [case Kind of
         "rooms" ->
             S = server_of(H),
             gen_mod:is_loaded(S, mod_muc) andalso lists:member(H, gen_mod:get_module_opt_hosts(S, mod_muc))
                 orelse throw(["the target has no rooms at ", H]),
             %% their archives lie under the domain whose rooms they are
             rows(S, ?SQL("select @(1)d from migrate.owner where room and taken and host=%(H)s and server_host<>%(S)s limit 1")) == []
                 orelse throw(["the rooms of ", H, " are ", S, "'s here"]);
         "pubsub" -> server_of(H);
         _ -> lists:member(H, ejabberd_option:hosts()) orelse throw(["the target does not serve ", H])
     end || {Kind, H} <- Hosts],
    lists:usort([H || {_, H} <- Hosts]).

%% anything comes from there
needed(Tab, "rooms", H, Keep) -> lists:any(fun([R]) -> kept(<<R/binary, "@", H/binary>>, Keep) end, ets:match(Tab, {{"rooms", {H, '$1'}}, '_'}));
needed(_, "pubsub", H, Keep) -> kept(H, Keep);
needed(_, _, _, _) -> true.

server_of(H) ->
    try ejabberd_router:host_of_route(H)
    catch _:_ -> throw(["the target does not serve ", H])
    end.

%% ---- what became of each record: same, written (check: differs), {left, Why}, failed

note(_, _, _, _, 0) -> ok;
note(Tab, Host, Kind, {left, Why}, N) -> count(Tab, {note, Host, iolist_to_binary(Kind), {left, iolist_to_binary(Why)}}, N);
note(Tab, Host, Kind, What, N) -> count(Tab, {note, Host, iolist_to_binary(Kind), What}, N).

count(Tab, K, N) -> ets:update_counter(Tab, K, N, {K, 0}).

%% a JID the operator is to look at
look(Tab, JID, Why) -> ets:insert(Tab, {{look, JID, iolist_to_binary(Why)}, 1}).

%% sync(.., N, Same, Write): N records are the same here, or written
sync(Tab, Host, Kind, N, true, _) -> note(Tab, Host, Kind, same, N);
sync(Tab, Host, Kind, N, false, Write) ->
    case get(mode) of
        check -> note(Tab, Host, Kind, differs, max(N, 1));
        write -> Write(), note(Tab, Host, Kind, written, N)
    end.

result(Tab, Dir) ->
    Lines = [json:encode(maps:merge(#{host => H, kind => K, n => N},
                                    case W of {left, Why} -> #{what => left, why => Why}; _ -> #{what => W} end))
             || [H, K, W, N] <- lists:sort(ets:match(Tab, {{note, '$1', '$2', '$3'}, '$4'}))]
        ++ [json:encode(#{look => J, why => Why}) || [J, Why] <- lists:sort(ets:match(Tab, {{look, '$1', '$2'}, '_'}))],
    ok = file:write_file(filename:join(Dir, "result.jsonl"), [[L, $\n] || L <- Lines]),
    case ets:match(Tab, {{note, '$1', '$2', failed}, '_'}) of
        [] -> ok;
        _ -> {error, "some records failed: the node's log or the report says which"}
    end.

%% a few at a time
pmap(F, L) ->
    Mode = get(mode), Self = self(),
    Queue = spawn_link(fun() -> queue(L) end),
    Ws = [spawn_monitor(fun() -> put(mode, Mode), worker(F, Queue), Self ! {ok, self()} end) || _ <- lists:seq(1, 8)],
    [receive {'DOWN', M, _, P, normal} -> ok; {'DOWN', M, _, P, Why} -> exit(Why) end || {P, M} <- Ws],
    unlink(Queue),
    exit(Queue, kill).

queue([H | T]) -> receive {next, P} -> P ! {item, H}, queue(T) end;
queue([]) -> receive {next, P} -> P ! none, queue([]) end.

worker(F, Q) ->
    Q ! {next, self()},
    receive none -> ok; {item, I} -> F(I), worker(F, Q) end.

%% One that fails is counted and the others go on. The log says where it
%% failed, not on what data.
guard(Tab, Host, Kind, Who, F) ->
    try F()
    catch
        C:_:St ->
            error_logger:error_msg("migrate_import: ~ts of ~ts@~ts: ~p at ~p~n",
                                   [Kind, Who, Host, C, [{M, Fn, proplists:get_value(line, L)} || {M, Fn, _, L} <- lists:sublist(St, 4)]]),
            note(Tab, Host, Kind, failed, 1)
    end.

%% ---- an account and everything of it

user(Tab, {Host, User} = K, Keep, Ids) ->
    JID = <<User/binary, "@", Host/binary>>,
    LUser = jid:nodeprep(User),
    case kept(JID, Keep) of
        %% (a name that is another's written differently would be that other's)
        _ when LUser /= User; LUser == <<>> -> leave_user(Tab, Host, account_of(Tab, K), "a name that is not valid", ?KINDS);
        %% (its name is closed, or another source's: migrate.sh, tables)
        false -> leave_user(Tab, Host, account_of(Tab, K), "does not come from here", ?KINDS);
        true ->
            A = account_of(Tab, K),
            case guard(Tab, Host, "accounts", User, fun() -> account(Tab, LUser, Host, maps:get("accounts", A)) end) of
                %% nobody may register the name: its history and its place in others' lists are here
                refused -> leave_user(Tab, Host, A, "of an account that is not here", tl(?KINDS)), close(LUser, Host);
                _ ->
                    [guard(Tab, Host, Kind, User, fun() -> F(Tab, LUser, Host, maps:get(Kind, A)) end)
                     || {Kind, F} <- [{"roster", fun roster/4}, {"vcard", fun vcard/4}, {"private", fun private/4},
                                      {"blocklist", fun blocklist/4}, {"offline", fun offline/4}, {"prefs", fun prefs/4},
                                      {"last", fun last/4}, {"push", fun push/4}]],
                    guard(Tab, Host, "pubsub", User, fun() -> nodes(Tab, {LUser, Host, <<>>}, Host, maps:get("pubsub", A), Ids) end)
            end
    end.

leave_user(Tab, Host, A, Why, Kinds) ->
    [case {Kind, maps:get(Kind, A)} of
         {_, R} when R == #{} -> ok;
         {"accounts", #{scram := [], password := <<>>}} -> ok; % the export has counted it
         {"pubsub", #{nodes := Nodes}} ->
             note(Tab, Host, "pubsub_nodes", {left, Why}, length(Nodes)),
             note(Tab, Host, "pubsub_items", {left, Why}, lists:sum([length(maps:get(items, N)) || N <- Nodes]));
         {"roster", #{items := I, pending := P}} -> note(Tab, Host, Kind, {left, Why}, length(I) + length(P));
         {"blocklist", #{lists := Ls, bad := B}} -> note(Tab, Host, Kind, {left, Why}, B + lists:sum([length(L) || {_, L} <- Ls]));
         {_, #{items := L}} -> note(Tab, Host, Kind, {left, Why}, length(L));
         _ -> note(Tab, Host, Kind, {left, Why}, 1)
     end || Kind <- Kinds].

%% an account not moved: its name is never registered again, so that nobody
%% takes its place in others' rosters and rooms (mod_tombstones)
%% (but for the administrator's name, which the operator is to register himself)
close(LUser, Host) ->
    case get(mode) == write andalso acl:match_rule(global, configure, jid:make(LUser, Host)) /= allow andalso gen_mod:is_loaded(Host, mod_tombstones) andalso not ejabberd_auth:user_exists(LUser, Host) of
        true ->
            Now = erlang:system_time(second),
            sql(Host, ?SQL("insert into tombstones (username, server_host, deleted_at) values (%(LUser)s, %(Host)s, %(Now)d) on conflict do nothing")),
            sql(Host, ?SQL("insert into migrate.closed (username, host) values (%(LUser)s, %(Host)s) on conflict do nothing"));
        false -> ok
    end.

account(_, _, _, #{scram := [], password := <<>>}) -> refused; % nobody could sign in; the export has counted it
account(Tab, U, S, #{scram := Scram, password := Plain} = R) ->
    Want = case Scram of [] -> [Plain]; _ -> Scram end,
    JID = <<U/binary, "@", S/binary>>,
    More = fun() -> [ok = ejabberd_auth:set_password_instance(U, S, P) || P <- tl(Want)] end,
    %% (from the table: ejabberd_auth answers nothing a banned account could use)
    case ejabberd_auth_sql:get_password(U, S) of
        {_, error} ->
            case get(mode) of
                check -> note(Tab, S, "accounts", differs, 1);
                write ->
                    case ejabberd_auth:try_register(U, S, hd(Want)) of
                        ok -> mod_last:remove_user(U, S), More(), % (it was not here just now)
                              note(Tab, S, "accounts", written, 1), disabled(Tab, U, S, R);
                        {error, Why} ->
                            %% (not a loss to be read in a report: the operator drops it by his list, or it comes)
                            note(Tab, S, "accounts", failed, 1),
                            look(Tab, JID, io_lib:format("this server refuses the account: ~p", [Why])),
                            refused
                    end
            end;
        {_, {ok, Have}} ->
            Same = case Scram of [] -> ejabberd_auth:check_password(U, <<>>, S, Plain); _ -> Scram -- Have == [] end,
            sync(Tab, S, "accounts", 1, Same, fun() -> ok = ejabberd_auth:set_password(U, S, hd(Want)), More() end),
            disabled(Tab, U, S, R)
    end.

disabled(Tab, U, S, R) ->
    case {maps:get(disabled, R), mod_admin_extra:get_ban_details(U, S) /= [], get(mode)} of
        {true, false, write} -> mod_admin_extra:ban_account_v2(U, S, <<"Disabled on the server it came from">>);
        {Want, Have, check} when Want /= Have -> note(Tab, S, "accounts", differs, 1);
        _ -> ok
    end.

roster(Tab, U, S, R) ->
    Short = fun(J) -> indexed([U, S, J]) end,
    {Long1, All1} = lists:partition(fun({J, _}) -> not Short(J) end, [{attr(<<"jid">>, I), I} || I <- maps:get(items, R, [])]),
    {Long2, All2} = lists:partition(fun({J, _}) -> not Short(J) end, [{J, #{}} || J <- maps:get(pending, R, [])]),
    note(Tab, S, "roster", ?LONG, length(Long1) + length(Long2)),
    {Items, Bad} = jids(All1),
    {Pending, Bad2} = jids(All2),
    note(Tab, S, "roster", {left, "an address that is not valid"}, Bad + Bad2),
    In = maps:from_list(Pending),
    Want = maps:merge(
             maps:map(fun(_, _) -> {<<>>, none, in, false, []} end, In),
             maps:from_list([{J, {attr(<<"name">>, I), atom(attr(<<"subscription">>, I), [both, from, to], none),
                                  case {attr(<<"ask">>, I), is_map_key(J, In)} of
                                      {<<"subscribe">>, true} -> both; {<<"subscribe">>, _} -> out; {_, true} -> in; _ -> none end,
                                  lists:member(attr(<<"approved">>, I), [<<"true">>, <<"1">>]),
                                  lists:usort([fxml:get_tag_cdata(G) || #xmlel{name = <<"group">>} = G <- I#xmlel.children])}} || {J, I} <- Items])),
    Have = maps:from_list([{J, {N, Sub, Ask, A, lists:sort(G)}}
                           || #roster{jid = J, name = N, subscription = Sub, ask = Ask, approved = A, groups = G} <- mod_roster:get_roster(U, S)]),
    maps:foreach(fun(J, {N, Sub, Ask, A, G} = W) ->
                         sync(Tab, S, "roster", 1, maps:get(J, Have, none) == W,
                              fun() -> {atomic, _} = mod_roster:set_roster(#roster{usj = {U, S, J}, us = {U, S}, jid = J, name = N,
                                                                                   subscription = Sub, ask = Ask, approved = A, groups = G}) end)
                 end, Want),
    note(Tab, S, "roster", {left, "a request from a contact: one with the contact"}, length(Items) + length(Pending) - maps:size(Want)).

%% [{Address, X}] as {[{LJID, X}], how many addresses are none}
%% PostgreSQL's indexes take 2704 bytes a row, and one that is longer would
%% fail at every run: what the server has an index on is measured first.
indexed(Parts) -> lists:sum([byte_size(P) || P <- Parts]) =< 2600.

jids(L) ->
    lists:foldr(fun({J, X}, {Good, Bad}) ->
                        try jid:tolower(jid:decode(J)) of LJ -> {[{LJ, X} | Good], Bad} catch _:_ -> {Good, Bad + 1} end
                end, {[], 0}, L).

vcard(Tab, U, S, R) ->
    Have = case mod_vcard:get_vcard(U, S) of [El] -> norm(El); _ -> none end,
    case R of
        #{xml := Want} ->
            %% (mod_vcard keeps the fields it searches with an index each)
            Fits = fun Fits(#xmlel{name = <<"PHOTO">>}) -> true;
                       Fits(#xmlel{children = Cs} = El) -> indexed([S, fxml:get_tag_cdata(El)]) andalso lists:all(Fits, Cs);
                       Fits(_) -> true end,
            case Fits(Want) of
                true -> sync(Tab, S, "vcard", 1, Have == norm(Want), fun() -> ok = mod_vcard:set_vcard(U, S, Want) end);
                false -> note(Tab, S, "vcard", ?LONG, 1)
            end;
        _ -> ok
    end.

private(Tab, U, S, R) ->
    Mod = gen_mod:db_mod(S, mod_private),
    {Els, Long} = lists:partition(fun(El) -> indexed([U, S, ns(El)]) end, maps:get(items, R, [])),
    note(Tab, S, "private", ?LONG, length(Long)),
    Want = maps:from_list([{ns(El), El} || El <- Els]),
    note(Tab, S, "private", {left, "a namespace twice: the last counts"}, length(Els) - maps:size(Want)),
    Have = maps:from_list([{fxml:get_tag_attr_s(<<"xmlns">>, El), norm(El)} || El <- case Mod:get_all_data(U, S) of {ok, L} -> L; _ -> [] end]),
    maps:foreach(fun(NS, El) ->
                         sync(Tab, S, "private", 1, maps:get(NS, Have, none) == norm(El), fun() -> ok = Mod:set_data(U, S, [{NS, El}]) end)
                 end, Want).

%% (mod_blocking's list is a privacy list, the default one)
blocklist(Tab, U, S, R) ->
    note(Tab, S, "blocklist", {left, "a rule that is not valid"}, maps:get(bad, R, 0)),
    {Lists, Long} = lists:partition(fun({N, _}) -> indexed([U, S, N]) end, maps:get(lists, R, [])),
    note(Tab, S, "blocklist", ?LONG, lists:sum([length(L) || {_, L} <- Long])),
    Want = [{N, lists:sort(L)} || {N, L} <- lists:sort(Lists), L /= []],
    Default = case lists:keymember(maps:get(default, R, none), 1, Want) of true -> maps:get(default, R); false -> none end,
    Have = case mod_privacy:get_user_lists(U, S) of
               {ok, #privacy{default = D, lists = Ls}} -> {D, [{N, lists:sort(L)} || {N, L} <- lists:sort(Ls), L /= []]};
               error -> {none, []}
           end,
    sync(Tab, S, "blocklist", lists:sum([length(L) || {_, L} <- Want]), Have == {Default, Want},
         fun() ->
                 [ok = mod_privacy:set_list(U, S, N, L) || {N, L} <- Want],
                 Default == none orelse (ok = mod_privacy:set_default_list(U, S, Default))
         end).

offline(Tab, U, S, R) ->
    Mod = gen_mod:db_mod(S, mod_offline),
    All = maps:get(items, R, []),
    Items = [X || X <- All, mod_message_bounds:within(S, message, X)],
    note(Tab, S, "offline", {left, "past this server's bounds"}, length(All) - length(Items)),
    Msgs = [M || X <- Items, M <- message(X, U, S)],
    note(Tab, S, "offline", {left, "not a message"}, length(Items) - length(Msgs)),
    Want = [{I, xmpp:get_text(B)} || #message{id = I, body = B} <- Msgs],
    Have = [{I, xmpp:get_text(B)} || {X} <- rows(S, ?SQL("select @(xml)s from spool where username=%(U)s and server_host=%(S)s order by seq")),
                                     #message{id = I, body = B} <- message(parse(X), U, S)],
    sync(Tab, S, "offline", length(Want), Have == Want,
         fun() ->
                 [ok = Mod:store_message(#offline_msg{us = {U, S}, expire = never, from = From, to = To, packet = M,
                                                      timestamp = case xmpp:get_subtag(xmpp:decode_els(M), #delay{stamp = {0, 0, 0}}) of #delay{stamp = T} -> T; _ -> erlang:timestamp() end})
                  || #message{from = From, to = To} = M <- Msgs]
         end).

message(X, U, S) ->
    try xmpp:decode(X, ?NS_CLIENT, [ignore_els]) of
        #message{from = #jid{}, to = undefined} = M -> [M#message{to = jid:make(U, S)}];
        #message{from = #jid{}} = M -> [M]
    catch _:_ -> []
    end.

prefs(Tab, U, S, R) ->
    Mod = gen_mod:db_mod(S, mod_mam),
    Have = case Mod:get_prefs(U, S) of
               {ok, #archive_prefs{default = D, always = A, never = N}} -> {D, lists:sort(A), lists:sort(N)};
               _ -> none
           end,
    case R of
        #{<<"default">> := Def, <<"always">> := Al, <<"never">> := Ne} ->
            L = fun(Js) ->
                        {Good, Bad} = jids([{J, x} || J <- Js]),
                        note(Tab, S, "prefs addresses", {left, "an address that is not valid"}, Bad),
                        lists:usort([jid:remove_resource(J) || {J, _} <- Good])
                end,
            {WD, WA, WN} = Want = {binary_to_existing_atom(Def), L(Al), L(Ne)},
            sync(Tab, S, "prefs", 1, Have == Want,
                 fun() -> ok = Mod:write_prefs(U, S, #archive_prefs{us = {U, S}, default = WD, always = WA, never = WN}, S) end);
        _ -> ok
    end.

last(Tab, U, S, #{time := T}) ->
    sync(Tab, S, "last", 1, case mod_last:get_last_info(U, S) of {ok, T, _} -> true; _ -> false end,
         fun() -> mod_last:store_last_info(U, S, T, <<>>) end);
last(_, _, _, _) -> ok.

push(Tab, U, S, R) ->
    {Items, Long} = lists:partition(fun(#{<<"jid">> := J, <<"node">> := N}) -> indexed([U, S, J, N]) end, maps:get(items, R, [])),
    note(Tab, S, "push", ?LONG, length(Long)),
    case gen_mod:is_loaded(S, mod_push) of
        false -> note(Tab, S, "push", {left, "mod_push is off here"}, length(Items));
        true ->
            Mod = gen_mod:db_mod(S, mod_push),
            {ok, Rows} = Mod:lookup_sessions(U, S),
            Have = maps:from_list([{{Sv, N}, {TS, form(X)}} || {TS, Sv, N, X} <- Rows]),
            {Good, Bad} = jids([{maps:get(<<"jid">>, I), I} || I <- Items]),
            note(Tab, S, "push", {left, "an address that is not valid"}, Bad),
            Want = [{{J, maps:get(<<"node">>, I)}, maps:get(<<"time">>, I) * 1000000 + N,
                     case I of #{<<"form">> := F} -> xmpp:decode(parse(F)); _ -> undefined end}
                    || {N, {J, I}} <- lists:enumerate(Good)],
            [sync(Tab, S, "push", 1, case Have of #{K := {_, F}} -> F == form(X); _ -> false end,
                  fun() -> {ok, _} = Mod:store_session(U, S, misc:usec_to_now(T), jid:make(J), N, X) end) || {{J, N} = K, T, X} <- Want]
    end.

form(#xdata{fields = Fs}) -> lists:sort([{V, Vs} || #xdata_field{var = V, values = Vs} <- Fs]);
form(_) -> none.

%% ---- PEP and pubsub

left_service(Tab, Host) ->
    #{nodes := Ns} = service_nodes(Tab, Host),
    note(Tab, Host, "pubsub_nodes", {left, "does not come from here"}, length(Ns)),
    note(Tab, Host, "pubsub_items", {left, "does not come from here"}, lists:sum([length(maps:get(items, N)) || N <- Ns])),
    false.

service(Tab, Host, Ids) ->
    lists:member(Host, ejabberd_option:hosts()) orelse
        guard(Tab, Host, "pubsub", <<>>, fun() -> nodes(Tab, Host, Host, service_nodes(Tab, Host), Ids) end).

service_nodes(Tab, Host) ->
    #{<<"owner">> := O, <<"data">> := D, <<"times">> := T} = record(Tab, "pubsub", {Host, <<>>}),
    #{nodes => pubsub([parse(O), parse(D)], T)}.

%% Of: {User, Server, <<>>} for PEP, the service's name for a pubsub service
nodes(Tab, Of, Host, R, Ids) ->
    {Want, Long} = lists:partition(fun(#{node := N}) -> indexed([case Of of {U, S, _} -> <<U/binary, "@", S/binary>>; _ -> Of end, N]) end, maps:get(nodes, R, [])),
    note(Tab, Host, "pubsub_nodes", ?LONG, length(Long)),
    note(Tab, Host, "pubsub_items", ?LONG, lists:sum([length(I) || #{items := I} <- Long])),
    [node(Tab, Of, Host, N, Ids) || N <- Want].

node(Tab, Of, Host, #{node := Name, config := C, affiliations := Affs, subscribers := Subs, items := All0}, Ids) ->
    {All, Long} = lists:partition(fun(#{id := I}) -> indexed([I]) end, All0),
    note(Tab, Host, "pubsub_items", ?LONG, length(Long)),
    Items0 = [I || #{payload := Ps} = I <- All, lists:all(fun(P) -> mod_message_bounds:within(Host, publish, P) end, Ps)],
    note(Tab, Host, "pubsub_items", {left, "past this server's bounds"}, length(All) - length(Items0)),
    {GoodA, BadA} = jids(Affs),
    {GoodS, BadS} = jids([{J, x} || J <- Subs]),
    note(Tab, Host, "pubsub people", {left, "an address that is not valid"}, BadA + BadS),
    Affiliations = [{jid:remove_resource(J), affiliation(A)} || {J, A} <- GoodA],
    Owner = case Of of {_, _, _} -> Of; _ -> hd([J || {J, owner} <- Affiliations] ++ [none]) end,
    case Owner of
        none ->
            note(Tab, Host, "pubsub_nodes", {left, "a node without an owner"}, 1),
            note(Tab, Host, "pubsub_items", {left, "a node without an owner"}, length(Items0));
        _ ->
            {Server, Type} = case Of of {_, S, _} -> {S, <<"pep">>}; _ -> {server_of(Of), hd(mod_pubsub:plugins(Of))} end,
            Items = [{I, publisher(By, Owner), misc:usec_to_now(T), [payload(Name, P, Ids) || P <- Ps]} || #{id := I, publisher := By, time := T, payload := Ps} <- Items0],
            Options = options(C, length(Items), Name, Server),
            WantA = lists:usort([{Owner, owner} | [A || {J, _} = A <- Affiliations, J /= Owner]]),
            WantS = lists:usort([J || {J, _} <- GoodS]),
            Call = fun(F, A) -> {result, V} = mod_pubsub:node_action(Of, Type, F, A), V end,
            %% (what the plugins have for themselves, and mod_pubsub's call does not take)
            Store = fun(F, A) -> {atomic, _} = ejabberd_sql:sql_transaction(Server, fun() -> apply(node_flat_sql, F, A) end) end,
            Same = case find_node(Of, Name) of
                       #pubsub_node{id = Nidx, options = Old} ->
                           Options -- Old == []
                               andalso lists:usort([{jid:remove_resource(J), A} || {J, A} <- Call(get_node_affiliations, [Nidx]), A /= none]) == WantA
                               andalso lists:usort([J || {J, subscribed, _} <- Call(get_node_subscriptions, [Nidx])]) == WantS;
                       none -> false
                   end,
            sync(Tab, Host, "pubsub_nodes", 1, Same,
                 fun() -> N1 = set_node(Of, Server, Name, Type, Owner, Options),
                          [Call(set_affiliation, [N1, J, A]) || {J, A} <- WantA],
                          [Call(subscribe_node, [N1, jid:make(J), J, open, never, [], [], []]) || J <- WantS] end),
            case find_node(Of, Name) of
                none -> note(Tab, Host, "pubsub_items", differs, length(Items));
                #pubsub_node{id = N2} ->
                    {Here, _} = Call(get_items, [N2, jid:make(Server), undefined]),
                    Have = maps:from_list([{I, {T, [norm(P) || P <- Ps]}} || #pubsub_item{itemid = {I, _}, modification = {T, _}, payload = Ps} <- Here]),
                    [sync(Tab, Host, "pubsub_items", 1, maps:get(I, Have, none) == {T, [norm(P) || P <- Ps]},
                          fun() -> Store(set_item, [#pubsub_item{itemid = {I, N2}, nodeidx = N2, creation = {T, jid:remove_resource(By)},
                                                                modification = {T, By}, payload = Ps}]) end)
                     || {I, By, T, Ps} <- Items]
            end
    end.

find_node(Of, Name) ->
    case mod_pubsub:tree_action(Of, get_node, [Of, Name]) of
        #pubsub_node{} = N -> N;
        _ -> none
    end.

%% the node as the server itself would make it, the source's options over its own
set_node(Of, Server, Name, Type, Owner, Options) ->
    case find_node(Of, Name) of
        none -> {result, _} = mod_pubsub:create_node(Of, Server, Name, jid:make(Owner), Type, all, Options);
        #pubsub_node{options = Old} = N -> mod_pubsub:tree_action(Of, set_node, [N#pubsub_node{options = over(Options, Old)}])
    end,
    #pubsub_node{id = I} = find_node(Of, Name),
    I.

over(New, Old) -> New ++ [O || {K, _} = O <- Old, not lists:keymember(K, 1, New)].

%% An access model this server has not becomes the owner's alone, never wider.
%% What the server's configuration forces on a node stays (force_node_config).
options(C, N, Name, Server) ->
    One = fun(K) -> case C of #{K := [V | _]} -> V; _ -> <<>> end end,
    Max = try max(binary_to_integer(One(<<"max_items">>)), N) catch _:_ -> max end,
    Forced = lists:append([O || {RE, O} <- mod_pubsub_opt:force_node_config(Server), re:run(Name, RE) /= nomatch]),
    Want = [{access_model, atom(One(<<"access_model">>), [open, presence, roster, whitelist, authorize], whitelist)},
            {publish_model, atom(One(<<"publish_model">>), [publishers, subscribers, open], publishers)},
            {send_last_published_item, atom(One(<<"send_last_published_item">>), [never, on_sub, on_sub_and_presence], on_sub_and_presence)},
            {persist_items, not lists:member(One(<<"persist_items">>), [<<"0">>, <<"false">>])},
            {max_items, Max},
            {roster_groups_allowed, maps:get(<<"roster_groups_allowed">>, C, [])}
            | [{title, T} || T <- [One(<<"title">>)], T /= <<>>]],
    [O || {K, _} = O <- Want, not lists:keymember(K, 1, Forced)].

atom(B, Known, Default) ->
    case [A || A <- Known, atom_to_binary(A) == B] of [A] -> A; [] -> Default end.

affiliation(<<"publish-only">>) -> publish_only;
affiliation(A) -> atom(A, [owner, publisher, member, outcast], none).

publisher(J, Owner) -> try jid:tolower(jid:decode(J)) of {_, <<>>, _} -> Owner; L -> L catch _:_ -> Owner end.

%% XEP-0490: a read position names an archive id, which is a new one here
payload(?NS_POSITIONS, #xmlel{children = Cs} = El, Ids) ->
    El#xmlel{children = [case C of
                             #xmlel{name = <<"stanza-id">>, attrs = As} ->
                                 Id = proplists:get_value(<<"id">>, As, <<>>),
                                 C#xmlel{attrs = lists:keystore(<<"id">>, 1, As, {<<"id">>, maps:get({proplists:get_value(<<"by">>, As, <<>>), Id}, Ids, Id)})};
                             _ -> C
                         end || C <- Cs]};
payload(_, El, _) -> El.

%% the new ids of those the read positions name
archive_ids(Tab) ->
    %% (by whose archive it is: two sources may well have the same id)
    Old = lists:usort([{By, Id} || K <- keys(Tab, "accounts"), #{node := ?NS_POSITIONS, items := Is} <- maps:get(nodes, maps:get("pubsub", account_of(Tab, K)), []),
                             #{payload := Ps} <- Is, #xmlel{children = Cs} <- Ps, #xmlel{name = <<"stanza-id">>, attrs = As} <- Cs, {<<"id">>, Id} <- As, {<<"by">>, By} <- As]),
    case Old of
        [] -> #{};
        _ ->
            S = hd(ejabberd_option:hosts()),
            maps:from_list([{{By, I}, integer_to_binary(T)} || {By, I} <- Old, [U, H] <- [binary:split(By, <<"@">>)], {T} <- rows(S, ?SQL("select @(ts)d from migrate.ids where host=%(H)s and owner=%(U)s and id=%(I)s limit 1"))])
    end.

%% ---- rooms

room(Tab, {Host, Name} = K, Keep) ->
    JID = <<Name/binary, "@", Host/binary>>,
    LName = jid:nodeprep(Name),
    case kept(JID, Keep) of
        %% (a name that is another's written differently would be that other's)
        _ when LName /= Name; LName == <<>> -> note(Tab, Host, "rooms", {left, "a name that is not valid"}, 1);
        false -> note(Tab, Host, "rooms", {left, "does not come from here"}, 1);
        true -> guard(Tab, Host, "rooms", Name, fun() -> room(Tab, LName, Host, JID, record(Tab, "rooms", K)) end)
    end.

room(Tab, Name, Host, JID, #{<<"config">> := C, <<"affiliations">> := Affs, <<"reasons">> := Why, <<"nicks">> := Nicks} = R) ->
    Server = server_of(Host),
    {Good, Bad} = jids([{J, {atom(A, [owner, admin, member, outcast], none), maps:get(J, Why, <<>>)}} || {J, A} <- maps:to_list(Affs)]),
    note(Tab, Host, "room affiliations", {left, "an address that is not valid"}, Bad),
    Aff = lists:sort([{jid:remove_resource(J), case W of {A, <<>>} -> A; _ -> W end} || {J, {A0, _} = W} <- Good, A0 /= none]),
    Have = case mod_muc:restore_room(Server, Host, Name) of L when is_list(L) -> L; _ -> [] end,
    Is = fun(Key) -> maps:get(Key, C, false) == true end,
    Text = fun(Key) -> case maps:get(Key, C, <<>>) of V when is_binary(V) -> V; _ -> <<>> end end,
    Pass = Text(<<"password">>),
    %% (a room that says nothing had the old server's default, which the export wrote; unknown is off)
    Mam = maps:get(<<"archiving">>, C, false) == true,
    [note(Tab, Host, "history by default", case Mam of true -> same; false -> {left, "off, as on the old server or because it is not known"} end, 1)
     || maps:get(<<"archiving_default">>, R, not is_map_key(<<"archiving">>, C))],
    Want = [{title, Text(<<"name">>)}, {description, Text(<<"description">>)}, {persistent, true},
            {public, not Is(<<"hidden">>)}, {public_list, not Is(<<"hidden">>)},
            {members_only, Is(<<"members_only">>)}, {moderated, Is(<<"moderated">>)}, {members_by_default, not Is(<<"moderated">>)},
            {password_protected, Pass /= <<>>}, {password, Pass},
            {anonymous, Text(<<"whois">>) /= <<"anyone">>}, {allow_change_subj, Is(<<"changesubject">>)},
            {allow_user_invites, Is(<<"allow_member_invites">>)}, {allowpm, allowpm(Text(<<"allow_pm">>))},
            {mam, Mam}, {vcard, maps:get(<<"vcard">>, R, <<>>)}, {subject, Text(<<"subject">>)},
            {subject_author, {try jid:decode(Text(<<"subject_from">>)) of #jid{lresource = N} -> N catch _:_ -> <<>> end, #jid{}}}]
        ++ [{lang, Lang} || Lang <- [Text(<<"language">>)], Lang /= <<>>],
    Same = lists:all(fun({subject, S}) -> S == case proplists:get_value(subject, Have, <<>>) of [#text{data = D} | _] -> D; [] -> <<>>; D -> D end;
                        (O) -> lists:member(O, Have)
                     end, Want)
        %% (from 26.12 on a room that has run stores a record of each)
        andalso lists:sort([{J, case A of {affiliation, A1, <<>>, _, _} -> A1; {affiliation, A1, W1, _, _} -> {A1, W1}; _ -> A end}
                            || {J, A} <- proplists:get_value(affiliations, Have, [])]) == Aff,
    sync(Tab, Host, "rooms", 1, Same,
         fun() ->
                 Base = [O || O <- mod_muc_opt:default_room_options(Server), is_tuple(O)],
                 Salt = proplists:get_value(salt, Have, base64:encode(crypto:strong_rand_bytes(16))),
                 {atomic, _} = mod_muc:store_room(Server, Host, Name, over([{affiliations, Aff}, {salt, Salt} | Want], Base))
         end),
    Mod = gen_mod:db_mod(Server, mod_muc),
    {GoodN, BadN} = jids(maps:to_list(Nicks)),
    note(Tab, Host, "room nicks", {left, "an address that is not valid"}, BadN),
    note(Tab, Host, "room nicks", ?LONG, length([N || {_, N} <- GoodN, is_binary(N), not indexed([JID, N])])),
    [sync(Tab, Host, "room nicks", 1, Mod:get_nick(Server, JID, jid:make(J)) == N,
          fun() -> case Mod:set_nick(Server, JID, jid:make(J), N) of {atomic, ok} -> ok; _ -> look(Tab, JID, "a reserved nick was refused") end end)
     || {J, N} <- GoodN, is_binary(N), indexed([JID, N])],
    [look(Tab, JID, "no owner who can sign in here") || not lists:any(fun({J, A}) -> (A == owner orelse is_tuple(A) andalso element(1, A) == owner) andalso reachable(J) end, Aff)],
    [look(Tab, JID, "keeps no history: its archive is off") || not Mam],
    [note(Tab, Host, "room settings", {left, [Key, ": no such setting here"]}, 1)
     || Key <- [<<"history_length">>, <<"default_history_messages">>, <<"allow_modpm">>], is_map_key(Key, C)].

reachable({U, S, _}) -> not lists:member(S, ejabberd_option:hosts()) orelse ejabberd_auth:user_exists(U, S).

allowpm(<<"mod", _/binary>>) -> moderators;
allowpm(<<"part", _/binary>>) -> participants;
allowpm(<<"none">>) -> none;
allowpm(_) -> anyone.

%% ---- XML and SQL

parse(X) ->
    case fxml_stream:parse_element(X) of
        #xmlel{} = El -> El;
        _ -> error
    end.

%% an element as it means: the order of attributes says nothing
norm(#xmlel{name = N, attrs = As, children = Cs}) -> {N, lists:sort(As), [norm(C) || C <- Cs, C /= {xmlcdata, <<>>}]};
norm(C) -> C.

%% Q: ?SQL(...), whose values go to the server beside the text, never in it
sql(Server, Q) ->
    case ejabberd_sql:sql_query(Server, Q) of
        {error, _} -> error(sql);
        R -> R
    end.

rows(Server, Q) ->
    {selected, Rows} = sql(Server, Q),
    Rows.
