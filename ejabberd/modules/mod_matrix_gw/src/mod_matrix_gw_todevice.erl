%%%-------------------------------------------------------------------
%%% File    : mod_matrix_gw_todevice.erl
%%% Purpose : Matrix to-device messages as XMPP messages, both ways
%%%
%%% The fork's own file (anotherim-server, ejabberd/modules/mod_matrix_gw;
%%% libtacky's docs/protocol/megolm-0.md §3, §10). What Matrix sends "to
%%% device" is a <message/> between bare JIDs naming the devices inside;
%%% the gateway keeps no queue and knows no device:
%%%
%%%   to Matrix     <message to='u%srv@G'><to-device xmlns='…megolm/0'
%%%                 type txn><device id>JSON</device>…</to-device></message>
%%%                 from a local user: one m.direct_to_device EDU through
%%%                 the s2s EDU queue, each content unchanged; a (sender,
%%%                 recipient, txn) seen in the last five minutes is not
%%%                 sent again
%%%   from Matrix   m.direct_to_device in a /send (inbound_edu/3): for each
%%%                 local user it names, the same <to-device/> from the
%%%                 sender's JID u%srv@G to her BARE JID, with <store/>, so
%%%                 the server delivers it to her online resources and keeps
%%%                 it in her archive for the offline ones; at most 40000
%%%                 bytes of JSON a stanza, more devices more stanzas
%%%
%%% The process (one per host, a child of mod_matrix_gw_sup) owns the
%%% memory of txns seen and of the users written to (an ets table).
%%%-------------------------------------------------------------------
-module(mod_matrix_gw_todevice).

-behaviour(gen_server).

%% the fork: a /send's rows for a user who shares no room with the sender
%% yet, tried again after the transaction's PDUs
-export([collect_refused/0, retry_refused/0]).
-export([start_link/1, procname/1, route_message/1, inbound_edu/2, inbound_edu/3]).
%% the fork (cluster): asked by the other nodes
-export([peer_here/3]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2,
         code_change/3]).

-ifdef(TEST).
-export([to_device_parse/1, seen/3, mem/1, stanzas/5, message_id/2]).
-endif.

-include_lib("xmpp/include/xmpp.hrl").
-include("logger.hrl").

-define(NS, <<"https://ns.another.im/megolm/0">>).
-define(MAX_JSON, 65536).
-define(STANZA_JSON, 40000).
-define(TXN_TTL, 300000).
-define(PURGE_EVERY, 60000).
%% the fork (AUDIT2 S6, S7): inbound to-device rows and bytes a minute, from
%% one origin and for the whole gateway; how long a to-device message a
%% local user sent opens the way back without a shared room
-define(ORIGIN_ROWS, 1000).
-define(ORIGIN_BYTES, 1048576).
-define(ALL_ROWS, 20000).
-define(ALL_BYTES, 16777216).
-define(PEER_TTL, 86400000).
%% the fork: the process dictionary key of a /send's refused rows
-define(REFUSED, matrix_todevice_refused).

%%--------------------------------------------------------------------
%% To Matrix: a local user's <message><to-device/></message>
%%--------------------------------------------------------------------

%% A message to a Matrix user's JID carrying <to-device/>: the EDU, or an
%% error to the sender; anything else is not this module's (pass).
-spec route_message(message()) -> ok | pass.
route_message(#message{type = error}) ->
    pass;
route_message(#message{from = From, to = To} = Pkt) ->
    case [El || #xmlel{name = <<"to-device">>} = El <- xmpp:get_els(Pkt),
                fxml:get_tag_attr_s(<<"xmlns">>, El) == ?NS] of
        [] ->
            pass;
        [El | _] ->
            Host = ejabberd_config:get_myname(),
            case outbound(Host, From, To, El) of
                ok ->
                    ok;
                {error, Err} ->
                    ejabberd_router:route_error(Pkt, Err),
                    ok
            end
    end.

outbound(Host, #jid{luser = U, lserver = Host}, To, El) when U /= <<>> ->
    Type = fxml:get_tag_attr_s(<<"type">>, El),
    Txn = fxml:get_tag_attr_s(<<"txn">>, El),
    case {mod_matrix_gw_room:user_id_from_jid(To, Host), to_device_parse(El)} of
        _ when Type == <<>>; Txn == <<>> ->
            {error, xmpp:err_bad_request(<<"type and txn are required">>, <<"en">>)};
        {_, too_large} ->
            {error, (xmpp:err_not_acceptable(<<"Over 64 KiB of JSON">>, <<"en">>))
                 #stanza_error{sub_els = [#xmlel{name = <<"too-large">>, attrs = [{<<"xmlns">>, ?NS}]}]}};
        {_, error} ->
            {error, xmpp:err_bad_request(<<"A device id or a content is not valid">>, <<"en">>)};
        {{ok, MXID}, {ok, Devices}} ->
            Domain = mod_matrix_gw_opt:matrix_domain(Host),
            case mod_matrix_gw_room:parse_user_id(MXID) of
                {ok, _, Domain} ->
                    {error, xmpp:err_item_not_found()};
                {ok, _, Server} ->
                    Sender = mod_matrix_gw_room:local_user_id(U, Host),
                    case seen(Host, {txn, Sender, MXID, Txn}, true) of
                        true ->
                            ok;
                        false ->
                            mark_peer(Host, U, MXID),
                            (s2s()):queue_edu(
                              Host, Server,
                              #{<<"edu_type">> => <<"m.direct_to_device">>,
                                <<"content">> => #{<<"sender">> => Sender,
                                                   <<"type">> => Type,
                                                   <<"message_id">> => message_id(Txn, MXID),
                                                   <<"messages">> => #{MXID => maps:from_list(Devices)}}}),
                            ok
                    end;
                error ->
                    {error, xmpp:err_item_not_found()}
            end;
        _ ->
            {error, xmpp:err_item_not_found()}
    end;
outbound(_Host, _From, _To, _El) ->
    {error, xmpp:err_forbidden(<<"Only for the users of this server">>, <<"en">>)}.

%% Matrix servers tell a to-device message by (sender, message_id); a
%% device writes one txn for all the users it sends one type to, one
%% stanza each: the recipient makes the id the EDU's own.
-spec message_id(binary(), binary()) -> binary().
message_id(Txn, MXID) ->
    <<Txn/binary, $., (binary:part(str:to_hexlist(crypto:hash(sha256, MXID)), 0, 16))/binary>>.

%% <device id>JSON</device>…: [{DevID, Content}], or too_large (over 64
%% KiB of JSON in all), or error.
-spec to_device_parse(xmlel()) -> {ok, [{binary(), map()}]} | too_large | error.
to_device_parse(El) ->
    Ds = [{fxml:get_tag_attr_s(<<"id">>, D), fxml:get_tag_cdata(D)}
          || #xmlel{name = <<"device">>} = D <- El#xmlel.children],
    Size = lists:sum([byte_size(J) || {_, J} <- Ds]),
    if Ds == [] ->
            error;
       Size > ?MAX_JSON ->
            too_large;
       true ->
            try {ok, [{device_id(D), content(J)} || {D, J} <- Ds]}
            catch throw:invalid -> error
            end
    end.

device_id(<<>>) -> throw(invalid);
device_id(D) when byte_size(D) > 255 -> throw(invalid);
device_id(D) -> D.

content(JSON) ->
    try misc:json_decode(JSON) of
        M when is_map(M) -> M;
        _ -> throw(invalid)
    catch _:_ -> throw(invalid)
    end.

%% Whether Key was seen in the last five minutes; Mark: it is now.
-spec seen(binary(), term(), boolean()) -> boolean().
seen(Host, Key, Mark) ->
    Now = now_ms(),
    Seen = case catch ets:lookup(mem(Host), Key) of
               [{_, T, txn}] -> Now - T < ?TXN_TTL;
               _ -> false
           end,
    [catch ets:insert(mem(Host), {Key, Now, txn}) || Mark, not Seen],
    Seen.

%%--------------------------------------------------------------------
%% From Matrix: m.direct_to_device in a /send
%%--------------------------------------------------------------------

-spec inbound_edu(binary(), map()) -> ok.
inbound_edu(Host, EDU) ->
    inbound_edu(Host, undefined, EDU).

%% Origin: the server the transaction came from, which must be the
%% sender's (undefined: not checked).
-spec inbound_edu(binary(), binary() | undefined, map()) -> ok.
inbound_edu(Host, Origin, #{<<"content">> := #{<<"sender">> := Sender, <<"type">> := Type,
                                              <<"messages">> := Msgs} = C})
  when is_binary(Sender), is_binary(Type), is_map(Msgs) ->
    MsgID = case maps:get(<<"message_id">>, C, <<>>) of
                B when is_binary(B) -> B;
                _ -> <<>>
            end,
    case mod_matrix_gw_room:parse_user_id(Sender) of
        {ok, _, S} when Origin == undefined; S == Origin ->
            case MsgID /= <<>> andalso seen(Host, {in, S, Sender, MsgID}, true) of
                true -> ok;
                false -> deliver_inbound(Host, Origin, Sender, Type, MsgID, Msgs)
            end;
        _ ->
            ?INFO_MSG("Matrix gateway: an m.direct_to_device from ~ts names the sender ~ts: dropped",
                      [Origin, Sender])
    end;
inbound_edu(_Host, Origin, _EDU) ->
    ?DEBUG("Matrix gateway: a malformed m.direct_to_device from ~ts", [Origin]),
    ok.

%% The fork (AUDIT2 S6): the rows an EDU makes, each counted, within the
%% origin's rows and bytes a minute and the gateway's (S7), each row at most
%% ?MAX_JSON bytes; and only for a local user who shares a room or a direct
%% chat with the sender (the e2e module's room_share/2) or who sent the
%% sender a to-device message in the last ?PEER_TTL (a verification or a key
%% request across no room). Past a budget the whole EDU is dropped, logged
%% once a minute per origin. The rows of one user are her stanzas.
deliver_inbound(Host, Origin, Sender, Type, MsgID, Msgs) ->
    Domain = mod_matrix_gw_opt:matrix_domain(Host),
    Sharing = sharing(Host, Sender),
    Users =
        lists:flatmap(
          fun({MXID, Devs}) when is_map(Devs) ->
                  case mod_matrix_gw_room:parse_user_id(MXID) of
                      {ok, U, Domain} ->
                          case mod_matrix_gw_room:local_part(U) of
                              {ok, LU} ->
                                  case lists:member(LU, Sharing) orelse peer(Host, LU, Sender) of
                                      true ->
                                          case rows(MXID, Devs) of
                                              [] -> [];
                                              Rows -> [{LU, Rows}]
                                          end;
                                      false ->
                                          ?DEBUG("Matrix to-device from ~ts for ~ts, who shares no room with it",
                                                 [Sender, MXID]),
                                          refused({Host, Origin, Sender, Type, MsgID, MXID, Devs}),
                                          []
                                  end;
                              error ->
                                  []
                          end;
                      _ ->
                          ?DEBUG("Matrix to-device for ~ts, not a user of ours", [MXID]),
                          []
                  end;
             (_) ->
                  []
          end, maps:to_list(Msgs)),
    NRows = lists:sum([length(R) || {_, R} <- Users]),
    Bytes = lists:sum([byte_size(J) || {_, R} <- Users, {_, J} <- R]),
    case inbound_budget(Origin, NRows, Bytes) of
        ok ->
            case Users /= [] andalso mod_matrix_gw_room:user_id_to_jid(Sender, Host) of
                #jid{} = From ->
                    [ejabberd_router:route(M) || {LU, Rows} <- Users,
                                                 M <- stanzas(From, jid:make(LU, Host), Type, MsgID, Rows)],
                    ok;
                _ ->
                    ok
            end;
        {over, What} ->
            Key = case Origin of undefined -> Sender; _ -> Origin end,
            case mod_matrix_gw_s2s:rate({todevice_logged, Key}, 1, 60000, 1) of
                true ->
                    ?WARNING_MSG("Matrix gateway: m.direct_to_device from ~ts over ~ts "
                                 "(~B rows, ~B bytes): dropped", [Key, What, NRows, Bytes]);
                false ->
                    ok
            end
    end.

%% The messages carrying Rows ([{DeviceID, JSON}]) from From to the bare
%% JID To, each at most ?STANZA_JSON bytes of JSON (a row over it alone in
%% its own).
-spec stanzas(jid(), jid(), binary(), binary(), [{binary(), binary()}]) -> [message()].
stanzas(From, To, Type, MsgID, Rows) ->
    [#message{id = p1_rand:get_string(), type = chat, from = From, to = To,
              sub_els = [#xmlel{name = <<"to-device">>,
                                attrs = [{<<"xmlns">>, ?NS}, {<<"type">>, Type}, {<<"txn">>, MsgID}],
                                children = [#xmlel{name = <<"device">>, attrs = [{<<"id">>, D}],
                                                   children = [{xmlcdata, J}]} || {D, J} <- Chunk]},
                         #xmlel{name = <<"store">>, attrs = [{<<"xmlns">>, ?NS_HINTS}]}]}
     || Chunk <- chunks(Rows, 0, [], [])].

chunks([], _, [], Acc) ->
    lists:reverse(Acc);
chunks([], _, Cur, Acc) ->
    lists:reverse([lists:reverse(Cur) | Acc]);
chunks([{_, J} = R | Rest], Size, Cur, Acc) when Cur /= [], Size + byte_size(J) > ?STANZA_JSON ->
    chunks(Rest, byte_size(J), [R], [lists:reverse(Cur) | Acc]);
chunks([{_, J} = R | Rest], Size, Cur, Acc) ->
    chunks(Rest, Size + byte_size(J), [R | Cur], Acc).

%% The fork: a /send's to-device EDUs go before its PDUs (the keys before
%% the events they open, AUDIT2-L L16), so a key of a room whose first
%% state comes in the same transaction finds its recipient sharing no room
%% with the sender yet. While collect_refused/0 is on (the /send's
%% process), such rows are kept and retry_refused/0, after the PDUs, tries
%% them once again, under the same rule: a stranger's still go nowhere.
-spec collect_refused() -> ok.
collect_refused() ->
    put(?REFUSED, []),
    ok.

-spec retry_refused() -> ok.
retry_refused() ->
    case erase(?REFUSED) of
        L when is_list(L) ->
            lists:foreach(
              fun({Host, Origin, Sender, Type, MsgID, MXID, Devs}) ->
                      deliver_inbound(Host, Origin, Sender, Type, MsgID, #{MXID => Devs})
              end, lists:reverse(L));
        _ ->
            ok
    end.

refused(Row) ->
    case get(?REFUSED) of
        L when is_list(L), length(L) < ?ORIGIN_ROWS -> put(?REFUSED, [Row | L]);
        _ -> ok
    end.

%% A user's rows of Devs (a device id or `*` to a content), the content
%% as JSON, one of over ?MAX_JSON bytes left out.
rows(MXID, Devs) ->
    lists:flatmap(
      fun({D, Content}) when is_map(Content), is_binary(D), D /= <<>>, byte_size(D) =< 255 ->
              J = misc:json_encode(Content),
              case byte_size(J) > ?MAX_JSON of
                  true ->
                      ?DEBUG("Matrix to-device for ~ts's ~ts over ~B bytes: dropped", [MXID, D, ?MAX_JSON]),
                      [];
                  false ->
                      [{D, J}]
              end;
         (_) ->
              []
      end, lists:sort(maps:to_list(Devs))).

%% The local users who share a room or a direct chat with Sender.
sharing(Host, Sender) ->
    try (e2e()):room_share(Host, Sender)
    catch _:_ -> []
    end.

%% Whether LU sent Sender a to-device message lately: on this node, or
%% (a cluster) on the others, where her sessions sent it.
peer(Host, LU, Sender) ->
    peer_here(Host, LU, Sender) orelse
        lists:any(fun({ok, true}) -> true; (_) -> false end,
                  erpc:multicall(ejabberd_cluster:get_nodes() -- [node()],
                                 ?MODULE, peer_here, [Host, LU, Sender], 5000)).

peer_here(Host, LU, Sender) ->
    Now = now_ms(),
    case catch ets:lookup(mem(Host), {peer, LU, Sender}) of
        [{_, T, peer}] -> Now - T < ?PEER_TTL;
        _ -> false
    end.

mark_peer(Host, LU, MXID) ->
    catch ets:insert(mem(Host), {{peer, LU, MXID}, now_ms(), peer}),
    ok.

inbound_budget(Origin, Rows, Bytes) ->
    L = fun(Name, Default) -> mod_matrix_gw_s2s:limit(Name, Default) end,
    Per = case Origin of
              undefined -> [];
              _ -> [{{todevice_rows, Origin}, L(todevice_rows, ?ORIGIN_ROWS), Rows, "the origin's rows a minute"},
                    {{todevice_bytes, Origin}, L(todevice_bytes, ?ORIGIN_BYTES), Bytes, "the origin's bytes a minute"}]
          end,
    All = [{todevice_rows_all, L(todevice_rows_all, ?ALL_ROWS), Rows, "the gateway's rows a minute"},
           {todevice_bytes_all, L(todevice_bytes_all, ?ALL_BYTES), Bytes, "the gateway's bytes a minute"}],
    budget(Per ++ All).

%% Each bucket in turn; the first one over stops (what the earlier ones
%% counted stays counted: the EDU was sent).
budget([]) ->
    ok;
budget([{Key, Max, Cost, What} | Rest]) ->
    case mod_matrix_gw_s2s:rate(Key, Max, 60000, Cost) of
        true -> budget(Rest);
        false -> {over, What}
    end.

%% The suite stands in for the other modules.
-ifdef(TEST).
s2s() -> persistent_term:get({?MODULE, s2s}, mod_matrix_gw_s2s).
e2e() -> persistent_term:get({?MODULE, e2e}, mod_matrix_gw_e2e).
-else.
s2s() -> mod_matrix_gw_s2s.
e2e() -> mod_matrix_gw_e2e.
-endif.

%%--------------------------------------------------------------------
%% The process
%%--------------------------------------------------------------------

procname(Host) ->
    gen_mod:get_module_proc(Host, ?MODULE).

%% The memory: txns seen, the users written to (an ets table it owns).
mem(Host) ->
    gen_mod:get_module_proc(Host, matrix_todevice_mem).

start_link(Host) ->
    gen_server:start_link({local, procname(Host)}, ?MODULE, [Host], []).

init([Host]) ->
    ets:new(mem(Host), [named_table, public, set]),
    erlang:send_after(?PURGE_EVERY, self(), purge),
    {ok, #{host => Host}}.

handle_call(_Request, _From, State) ->
    {reply, {error, badarg}, State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(purge, #{host := Host} = State) ->
    Now = now_ms(),
    ets:select_delete(mem(Host), [{{'_', '$1', txn}, [{'<', '$1', Now - ?TXN_TTL}], [true]},
                                  {{'_', '$1', peer}, [{'<', '$1', Now - ?PEER_TTL}], [true]}]),
    erlang:send_after(?PURGE_EVERY, self(), purge),
    {noreply, State};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

now_ms() ->
    erlang:system_time(millisecond).
