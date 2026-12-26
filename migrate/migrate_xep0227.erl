%%% A dump's archives as rows, for migrate.sh (docs/migrate.md), in a container
%%% of the image with no server running:
%%%
%%%   rows(Dir, List)   the archive parts List names (lines of host, owner, room, path, apart by
%%%                     tabs) as rows of COPY on standard output: the columns of migrate.sql's r
%%%   past(File)        of rows of a staging base in File (COPY's kind, key, XML): the kind, key and
%%%                     reason of those past this server's bounds, on standard output
%%%   terms(File)       the same of what the server reads as Erlang terms; too many atoms end it
%%%   forms(File)       whether this server can read a source's rooms (COPY's name, host, opts)
%%%
%%% What it reads may be hostile. The parser takes no DOCTYPE, so no entities;
%%% one element (an archived message) is at most ?ELEMENT bytes.
%%%   odd(File)         of the names in File (base64, one a line) those that are not written as an
%%%                     address has them (nodeprep), on standard output
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(migrate_xep0227).
-export([rows/2, past/1, terms/1, forms/1, odd/1, start/0, copy/1]).  % the last two for migrate_mnesia

-include_lib("xmpp/include/xmpp.hrl").

%% what the server takes from another server (mod_message_bounds, whose
%% numbers and margin these are): nothing larger comes by a dump
-define(BOUNDS, [262144 + 4096, {4096, 64}, 64 + 8]).

-define(ELEMENT, 256 bsl 20).
-define(ATOMS, 1000).

start() -> [{ok, _} = application:ensure_all_started(A) || A <- [fast_xml, stringprep, xmpp]], ok.

fail(F, A) -> throw({failed, unicode:characters_to_binary(io_lib:format(F, A))}).

%% stream(File, Fun, Acc): Fun({start, Name, Attrs} | {element, El} | {'end', Name}, Acc)
%% for the root of a document and each of its children, in their order
stream(File, Fun, Acc) ->
    {ok, F} = file:open(File, [read, raw, binary]),
    try feed(F, File, fxml_stream:new(self(), ?ELEMENT, [no_gen_server]), Fun, Acc, false)
    after file:close(F)
    end.

feed(F, File, S, Fun, Acc, Ended) ->
    case file:read(F, 65536) of
        {ok, B} ->
            S2 = fxml_stream:parse(S, B),
            Es = events(File),
            feed(F, File, S2, Fun, lists:foldl(Fun, Acc, Es), Ended orelse lists:keymember('end', 1, Es));
        eof ->
            fxml_stream:close(S),
            Ended orelse fail("~ts breaks off", [File]),
            Acc
    end.

%% What the parser has sent.
events(File) ->
    receive
        {xmlstreamstart, N, As} -> [{start, N, As} | events(File)];
        {xmlstreamelement, El} -> [{element, El} | events(File)];
        {xmlstreamend, N} -> [{'end', N} | events(File)];
        {xmlstreamcdata, _} -> events(File);
        {xmlstreamerror, Why} -> fail("~ts is not XML this can take: ~ts", [File, case Why of {_, T} -> T; T -> T end])
    after 0 -> []
    end.

attr(N, As) -> proplists:get_value(N, As, <<>>).
elements(Cs) -> [C || #xmlel{} = C <- Cs].

%% ---- the archive's rows

rows(Dir, List) ->
    start(),
    {ok, Out} = file:open("/dev/stdout", [write, raw, binary, {delayed_write, 1 bsl 20, 1000}]),
    {ok, Lines} = file:read_file(List),
    [begin
         [Host, Owner, Room, Path] = binary:split(L, <<"\t">>, [global]),
         Self = jid:make(Owner, Host),
         stream(filename:join(Dir, Path),
                fun({element, #xmlel{name = <<"result">>} = El}, Last) ->
                        {Ts, Row} = row(El, Self, Room == <<"t">>, Last),
                        ok = file:write(Out, [lists:join($\t, [copy(C) || C <- [Host, Owner, Path, integer_to_binary(Ts) | Row]]), $\n]),
                        Ts;
                   (_, Last) -> Last
                end, 0)
     end || L <- binary:split(Lines, <<"\n">>, [global, trim_all])],
    ok = file:close(Out).

copy(null) -> <<"\\N">>;
copy(B) ->
    case binary:match(B, [<<"\\">>, <<"\t">>, <<"\n">>, <<"\r">>]) of
        nomatch -> B;
        _ -> << <<(case C of $\\ -> <<"\\\\">>; $\t -> <<"\\t">>; $\n -> <<"\\n">>; $\r -> <<"\\r">>; _ -> <<C>> end)/binary>> || <<C>> <= B >>
    end.

%% {Ts, [id, peer, bare, nick, xml, body, origin, refs, bad]}
row(#xmlel{attrs = As} = Result, Self, Room, Last) ->
    Id = attr(<<"id">>, As),
    {Ts, Msg} = message(Result, Last),
    try Msg /= none orelse throw("no message in it"),
        case mod_message_bounds:check(message, Msg, ?BOUNDS) of ok -> ok; Past -> throw("past this server's bounds: " ++ binary_to_list(Past)) end,
        #xmlel{attrs = MAs, children = Cs} = Msg,
        Addr = fun(N) -> case attr(N, MAs) of <<>> -> none; A -> try jid:decode(A) catch _:_ -> throw("an address that is not valid") end end end,
        {From, To} = {Addr(<<"from">>), Addr(<<"to">>)},
        {Peer, Nick, Xml} =
            case Room of
                true ->
                    From /= none orelse throw("no sender"),
                    %% a room that shows addresses kept the sender's in the message; ejabberd adds it itself
                    {Xs, Rest} = lists:partition(fun(#xmlel{name = <<"x">>, children = XCs} = X) ->
                                                         fxml:get_tag_attr_s(<<"xmlns">>, X) == ?NS_MUC_USER andalso lists:keymember(<<"item">>, #xmlel.name, elements(XCs));
                                                    (_) -> false end, Cs),
                    Real = [J || X <- Xs, #xmlel{name = <<"item">>, attrs = IAs} <- X#xmlel.children, J <- [try jid:decode(attr(<<"jid">>, IAs)) catch _:_ -> none end], J /= none],
                    %% (the last: the room adds its own after whatever the sender put there)
                    {lists:last([From | Real]), From#jid.resource, Msg#xmlel{children = Rest}};
                false ->
                    F = case From of none -> Self; _ -> From end,
                    T = case To of none -> Self; _ -> To end,
                    P = case {F#jid.luser, F#jid.lserver} == {Self#jid.luser, Self#jid.lserver} of true -> T; false -> F end,
                    {P, <<>>, Msg#xmlel{attrs = lists:keystore(<<"from">>, 1, lists:keystore(<<"to">>, 1, MAs, {<<"to">>, jid:encode(T)}), {<<"from">>, jid:encode(F)})}}
            end,
        L = jid:tolower(Peer),
        %% (the archive's indexes hold the names with the address: 2704 bytes)
        byte_size(jid:encode(L)) + byte_size(Self#jid.luser) + byte_size(Self#jid.lserver) =< 2600 orelse throw("an address longer than the database takes"),
        {Ts, [Id, jid:encode(L), jid:encode(jid:remove_resource(L)), Nick, fxml:element_to_binary(Xml), fxml:get_subtag_cdata(Xml, <<"body">>),
              case [attr(<<"id">>, OAs) || #xmlel{name = <<"origin-id">>, attrs = OAs} <- Cs] of [O | _] when byte_size(O) =< 1000 -> O; _ -> <<>> end, % (a longer one stays in the message alone)
              iolist_to_binary(lists:join(<<30>>, [R || #xmlel{name = N, attrs = RAs} <- Cs, names_another(N), {<<"id">>, R} <- RAs])),
              null]}
    catch throw:Why -> {Ts, [Id, null, null, null, null, null, null, null, list_to_binary(Why)]}
    end.

%% what may name another message of the archive by its id
names_another(N) ->
    lists:member(N, [<<"reply">>, <<"reactions">>, <<"retract">>, <<"moderated">>, <<"displayed">>, <<"apply-to">>, <<"attach-to">>]).

%% the message of a <result/> and its time in microseconds, which is its id
%% to be: one of the same moment as the one before gets the next
message(Result, Last) ->
    {Delay, Msg} = case fxml:get_subtag(Result, <<"forwarded">>) of
                       #xmlel{children = Cs} ->
                           {hd([D || #xmlel{name = <<"delay">>} = D <- Cs] ++ [none]), hd([M || #xmlel{name = <<"message">>} = M <- Cs] ++ [none])};
                       _ -> {none, none}
                   end,
    T = case Delay of
            none -> Last + 1;
            _ -> try xmpp_util:decode_timestamp(fxml:get_tag_attr_s(<<"stamp">>, Delay)) of
                     {M1, S, U} -> (M1 * 1000000 + S) * 1000000 + U
                 catch _:_ -> Last + 1
                 end
        end,
    {if T =< Last, Last - T < 1000000 -> Last + 1; true -> T end, Msg}.


%% ---- what an ejabberd's own tables have

past(File) ->
    start(),
    [case fxml_stream:parse_element(Xml) of
         #xmlel{} = El ->
             case mod_message_bounds:check(case Kind of <<"pubsub_item">> -> publish; _ -> message end, El, ?BOUNDS) of
                 ok -> ok;
                 _ -> io:format("~ts\t~ts\tpast~n", [Kind, Key])
             end;
         _ -> io:format("~ts\t~ts\tpast~n", [Kind, Key])
     end || L <- lines(File), [Kind, Key, Xml] <- [fields(L)]],
    ok.

%% terms(File): what the server reads as Erlang terms from its tables, or
%% makes an atom of (kind `atom`): an atom stays in the node for good, and
%% there is room for a million. All of them together may name ?ATOMS; what is no
%% term is told of, as past/1 does.
terms(File) ->
    start(),
    _ = lists:foldl(
          fun(L, Seen) ->
                  [Kind, Key, Text] = fields(L),
                  Seen2 = case Kind of
                              <<"atom">> -> Seen#{Text => true};
                              _ -> case term(Text) of
                                       {ok, Ts, _} -> atoms(Ts, Seen);
                                       error -> io:format("~ts\t~ts\tbad~n", [Kind, Key]), Seen
                                   end
                          end,
                  map_size(Seen2) =< ?ATOMS orelse fail("the table ~ts brings more names than ejabberd has options", [Kind]),
                  Seen2
          end, #{}, lines(File)),
    ok.

term(Text) ->
    try
        true = byte_size(Text) =< 16#1000000,
        {ok, Ts, _} = erl_scan:string(binary_to_list(Text) ++ "."),
        {ok, T} = erl_parse:parse_term(Ts),
        {ok, Ts, T}
    catch _:_ -> error
    end.
atoms(Ts, Seen) -> lists:foldl(fun({atom, _, A}, M) -> M#{atom_to_binary(A) => true}; (_, M) -> M end, Seen, Ts).

%% A room's options are Erlang terms, which the server reads itself later:
%% every one has to be a list of a size and with affiliations ejabberd writes,
%% and together they may not name more atoms than its options are (an atom
%% stays in the node for good).
forms(File) ->
    start(),
    _ = lists:foldl(
              fun(L, Seen) ->
                      [Name, Host, Opts] = fields(L),
                      Bad = fun(Why) -> fail("the room ~ts@~ts ~ts", [Name, Host, Why]) end,
                      {Ts, O} = case term(Opts) of {ok, Ts0, O0} when is_list(O0) -> {Ts0, O0}; _ -> Bad("has options that cannot be read") end,
                      Affs = proplists:get_value(affiliations, O, none),
                      is_list(Affs) andalso lists:all(fun affiliation/1, Affs) orelse Bad("has affiliations in a form this does not know"),
                      Seen2 = atoms(Ts, Seen),
                      map_size(Seen2) =< ?ATOMS orelse Bad("brings more names than ejabberd has options"),
                      Seen2
              end, #{}, lines(File)),
    ok.

%% (26.09 has the affiliation alone, or with a reason; 26.12 a record)
affiliation({{U, S, _}, A}) when is_binary(U), is_binary(S) ->
    case A of
        {affiliation, A1, Why, _, _} when is_binary(Why) -> known(A1);
        {A1, Why} when is_binary(Why); is_list(Why) -> known(A1);
        _ -> known(A)
    end;
affiliation(_) -> false.
known(A) -> lists:member(A, [owner, admin, member, outcast, none]).

lines(File) -> {ok, B} = file:read_file(File), binary:split(B, <<"\n">>, [global, trim_all]).
%% a line of COPY, its writing undone
fields(L) -> [case binary:match(X, <<"\\">>) of nomatch -> X; _ -> iolist_to_binary(plain(X)) end || X <- binary:split(L, <<"\t">>, [global])].
plain(<<$\\, C, R/binary>>) -> [case C of $n -> $\n; $t -> $\t; $r -> $\r; $b -> $\b; $f -> $\f; $v -> $\v; _ -> C end | plain(R)];
plain(<<C, R/binary>>) -> [C | plain(R)];
plain(<<>>) -> [].

odd(File) ->
    start(),
    {ok, B} = file:read_file(File),
    [io:put_chars([L, $\n]) || L <- binary:split(B, <<"\n">>, [global, trim_all]), N <- [base64:decode(L)], N == <<>> orelse jid:nodeprep(N) /= N],
    ok.
