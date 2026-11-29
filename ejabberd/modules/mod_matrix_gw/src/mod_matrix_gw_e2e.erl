%%% The fork's end-to-end keys, translated (https://ns.another.im/megolm/0,
%%% libtacky's docs/protocol/megolm-0.md §10). The gateway holds no key
%%% and no device: a local user's devices are the items of her PEP node
%%% https://ns.another.im/megolm/0 (read through mod_megolm, in the
%%% server), their one-time keys her pool, which mod_megolm's claim hands
%%% out; a remote user's keys are fetched from her server and kept a while.
%%%
%%% The federation (mod_matrix_gw's process/2, after the signature check):
%%%   GET /user/devices/{userId}, POST /user/keys/query     the user's node,
%%%                                     each object as published
%%%   POST /user/keys/claim             mod_megolm's claim (§4.1)
%%%   m.device_list_update, m.signing_key_update out      a change of a
%%%                                     local user's node (the hook
%%%                                     megolm_node_changed, node_changed/3),
%%%                                     to the servers sharing a room with her
%%% The local users, to a Matrix user's JID u%srv@G:
%%%   <pubsub><items node='https://ns.another.im/megolm/0'/></pubsub>
%%%                                     her /user/keys/query as items of §2
%%%                                     (a device's <keys/>, the
%%%                                     `cross-signing` item; no fallback,
%%%                                     no <omemo/>)
%%%   <claim><key device/></claim>      her /user/keys/claim, answered as §4.1
%%%   a pubsub event of that node       when her server says her devices
%%%                                     changed (or the gateway can no
%%%                                     longer know them fresh), to the local
%%%                                     users sharing a room with her
%%%
%%% Tables (mnesia disc_copies): matrix_user_stream (a local user's
%%% device-list stream id, bumped by each change sent), matrix_remote_user
%%% (the remote users' keys, a cache of at most remote_max() rows, the least
%%% recently served dropped), matrix_room_share (who is in which room, fed by
%%% membership/4). Nothing here logs key material: ids and sizes only.
-module(mod_matrix_gw_e2e).

-export([create_db/0, route_iq/1, disco_features/1,
         user_devices/2, keys_query/2, keys_claim/2, keys_claim/3,
         inbound_edu/3, membership/4, node_changed/3,
         peer_servers/2, room_share/2]).

-ifdef(TEST).
-export([bump_stream/1, set_remote_max/1, set_sink/1, set_federation/1, store_remote/3,
         remote_copy/2, remote_items/1, local_keys/3]).
-endif.

-include_lib("xmpp/include/xmpp.hrl").
-include("logger.hrl").

-define(NS, <<"https://ns.another.im/megolm/0">>).
-define(NODE, <<"https://ns.another.im/megolm/0">>).
-define(FEATURE_CLAIM, <<"https://ns.another.im/megolm/0#claim">>).
-define(OTK_ALG, <<"signed_curve25519">>).
-define(XSIGN_ITEM, <<"cross-signing">>).
-define(FRESH_MS, 3600000).
-define(REMOTE_MAX, 10000).
-define(FED_TIMEOUT, 10000).
%% the fork (AUDIT-A A6, A16): one-time keys of our devices one server may
%% claim a minute, keys one <claim/> may name, and keys of remote devices
%% one local user may claim a minute
-define(CLAIMS_PER_MINUTE, 100).
-define(MAX_CLAIM, 20).
-define(LOCAL_CLAIMS_PER_MINUTE, 200).
%% the fork: a Matrix user's node's items one local user may ask for a
%% minute (each may ask her server), and how long a failed fetch of a
%% user's keys is not tried again (the copy, old or none, answers)
-define(LOCAL_ITEMS_PER_MINUTE, 60).
-define(KEYS_RETRY_MS, 60000).
%% the events of a remote user's changed devices sent a minute
-define(NOTIFY_PER_MINUTE, 10).

-type us() :: {binary(), binary()}.

%% The user's device-list stream: bumped by every device or signing change.
-record(matrix_user_stream,
        {us :: us(),
         stream_id = 0 :: non_neg_integer()}).

-record(matrix_remote_user,
        {mxid :: binary(),
         stream_id = 0 :: non_neg_integer(),
         devices = #{} :: map(),
         master = none :: none | map(),
         self_signing = none :: none | map(),
         fetched_at = 0 :: integer(),
         stale = false :: boolean(),
         used_at = 0 :: integer()}).

%% A member of a room (joined or invited), as membership/4 hears it.
-record(matrix_room_share,
        {room_mxid :: {binary(), binary()},
         room :: binary(),
         mxid :: binary()}).

%% The tables of matrix-e2e/0 (matrix_device, matrix_otk, matrix_xsign)
%% are no longer made nor read; a node upgraded from it keeps them on disk
%% until they are deleted by hand (README).
create_db() ->
    Tables = [{matrix_user_stream, record_info(fields, matrix_user_stream), []},
              {matrix_remote_user, record_info(fields, matrix_remote_user), []},
              {matrix_room_share, record_info(fields, matrix_room_share), [room, mxid]}],
    lists:foreach(
      fun({Name, Fields, Index}) ->
              ejabberd_mnesia:create(?MODULE, Name,
                                     [{disc_copies, [node()]}, {type, set},
                                      {index, Index}, {attributes, Fields}])
      end, Tables).

%%--------------------------------------------------------------------
%% Discovery
%%--------------------------------------------------------------------
%% The gateway's JID, and its Matrix users' (whose keys and claims it
%% answers); a room's is the rooms'.
-spec disco_features(jid()) -> [binary()].
disco_features(#jid{luser = <<C, _/binary>>}) when C == $!; C == $# -> [];
disco_features(#jid{luser = <<>>}) -> [?NS];
disco_features(#jid{}) -> [?NS, ?FEATURE_CLAIM].

%%--------------------------------------------------------------------
%% Rooms: who shares a room with whom
%%--------------------------------------------------------------------

%% Every m.room.member state change a room sees (mod_matrix_gw_room's
%% rooms call it): join and invite add MXID to the room, anything else
%% takes it out.
%%
%% The fork (device-list cache): A Matrix server tells a user's device
%% changes (m.device_list_update) only to the servers already sharing a
%% room with that user, so our copy of a remote user's keys taken while
%% nobody here shared a room with them may miss devices made since. When a
%% remote user comes to share a room with a local user here for the first
%% time (their own new row, or a local user's new row in a room they are
%% in), the copy is marked stale and the local users sharing a room with
%% them are told (the node's event, as inbound_edu/3 does); a remote
%% user's join on a row the room had (an invite taken up) is told the same
%% way. When the last room shared with them goes, nothing keeps the copy
%% fresh any more: it is marked stale too.
-spec membership(binary(), binary(), binary(), binary() | atom()) -> ok.
membership(Host, RoomID, MXID, Membership) when is_binary(RoomID), is_binary(MXID) ->
    Key = {RoomID, MXID},
    Had = mnesia:dirty_read(matrix_room_share, Key) /= [],
    case to_bin(Membership) of
        M when M == <<"join">>; M == <<"invite">> ->
            Before = unshared(Host, sharing_with(Host, RoomID, MXID, Had)),
            mnesia:dirty_write(#matrix_room_share{room_mxid = Key, room = RoomID, mxid = MXID}),
            Now = Before -- unshared(Host, Before),
            Took = case {Had, M, kind(Host, MXID)} of
                       {true, <<"join">>, remote} -> [MXID];
                       _ -> []
                   end,
            [devices_unknown(Host, X, true) || X <- lists:usort(Now ++ Took)];
        _ when Had ->
            Affected = sharing_with(Host, RoomID, MXID, false),
            mnesia:dirty_delete(matrix_room_share, Key),
            [devices_unknown(Host, X, false) || X <- unshared(Host, Affected)];
        _ ->
            ok
    end,
    ok;
membership(_, _, _, _) ->
    ok.

%% The remote users whose sharing MXID's row in RoomID may change, none
%% when the row was there already (Had; a leave passes false): MXID
%% itself when remote; for a local user's row, the room's remote members.
sharing_with(_Host, _RoomID, _MXID, true) ->
    [];
sharing_with(Host, RoomID, MXID, false) ->
    case kind(Host, MXID) of
        local -> [X || X <- members_of(RoomID), kind(Host, X) == remote];
        remote -> [MXID];
        error -> []
    end.

kind(Host, MXID) ->
    case parse(MXID) of
        {ok, _, S} ->
            case S == mod_matrix_gw_opt:matrix_domain(Host) of
                true -> local;
                false -> remote
            end;
        _ ->
            error
    end.

%% The remote users of Xs who share no room and no direct chat with a
%% local user (room_share/2 empty), each room looked at once.
unshared(Host, Xs) ->
    {Out, _} = lists:foldl(
                 fun(X, {Acc, Memo}) ->
                         {Shared, Memo2} = shared(Host, X, Memo),
                         {case Shared of true -> Acc; false -> [X | Acc] end, Memo2}
                 end, {[], #{}}, Xs),
    lists:reverse(Out).

shared(Host, X, Memo) ->
    case lists:foldl(
           fun(_, {true, M}) -> {true, M};
              (R, {false, M}) ->
                   case M of
                       #{R := B} -> {B, M};
                       _ ->
                           B = lists:any(fun(Y) -> kind(Host, Y) == local end, members_of(R)),
                           {B, M#{R => B}}
                   end
           end, {false, Memo}, rooms_of(X)) of
        {true, _} = Yes ->
            Yes;
        {false, Memo2} ->
            {[] /= [L || {matrix_direct, {{L, H}, _}, _} <- direct_rows({{'_', '_'}, X}), H == Host],
             Memo2}
    end.

%% Our copy of MXID's keys no longer known to be fresh: marked stale (the
%% next items request fetches it); Tell: the local users sharing a room
%% with MXID told its devices changed.
devices_unknown(Host, MXID, Tell) ->
    case mnesia:dirty_read(matrix_remote_user, MXID) of
        [#matrix_remote_user{} = R] -> mnesia:dirty_write(R#matrix_remote_user{stale = true});
        [] -> ok
    end,
    ?DEBUG("matrix e2e: the device list of ~s no longer known fresh (shared ~p)", [MXID, Tell]),
    case Tell of
        true -> notify(Host, MXID);
        false -> ok
    end.

to_bin(A) when is_atom(A) -> atom_to_binary(A, utf8);
to_bin(B) -> B.

rooms_of(MXID) ->
    [R || #matrix_room_share{room = R} <- mnesia:dirty_index_read(matrix_room_share, MXID,
                                                                  #matrix_room_share.mxid)].

members_of(RoomID) ->
    [M || #matrix_room_share{mxid = M} <- mnesia:dirty_index_read(matrix_room_share, RoomID,
                                                                  #matrix_room_share.room)].

%% The remote servers a local user shares a room or a direct chat with:
%% where its device-list changes go.
-spec peer_servers(binary(), binary()) -> [binary()].
peer_servers(Host, LUser) ->
    Domain = mod_matrix_gw_opt:matrix_domain(Host),
    Own = mxid(Host, LUser),
    InRooms = [M || R <- rooms_of(Own), M <- members_of(R)],
    Direct = [Remote || {matrix_direct, {{_, _}, Remote}, _}
                            <- direct_rows({{LUser, Host}, '_'})],
    lists:usort([S || M <- InRooms ++ Direct, {ok, _, S} <- [parse(M)], S /= Domain]).

%% The local users (local parts) who share a room or a direct chat with
%% MXID, MXID itself left out.
-spec room_share(binary(), binary()) -> [binary()].
room_share(Host, MXID) ->
    InRooms = [M || R <- rooms_of(MXID), M <- members_of(R), M /= MXID],
    Local = [L || M <- InRooms, {ok, L} <- [local_name(Host, M)]],
    Direct = [L || {matrix_direct, {{L, H}, _}, _} <- direct_rows({{'_', '_'}, MXID}), H == Host],
    lists:usort(Local ++ Direct).

direct_rows(Key) ->
    try mnesia:dirty_match_object({matrix_direct, Key, '_'})
    catch _:_ -> []
    end.

%%--------------------------------------------------------------------
%% A local user's node changed: the federation told
%%--------------------------------------------------------------------

%% megolm_node_changed (mod_megolm): an item of LUser's node published or
%% retracted. A device's item is an m.device_list_update (its keys as
%% published, or deleted), the cross-signing item an m.signing_key_update,
%% to every server sharing a room with her; the stream bumped.
-spec node_changed(binary(), binary(), {published | retracted, binary()}) -> ok.
node_changed(Host, LUser, {published, ?XSIGN_ITEM}) ->
    case mod_megolm:cross_signing(Host, LUser) of
        #{master := Master, self_signing := Self} ->
            {_, _New} = bump_stream({LUser, Host}),
            Content = #{<<"user_id">> => mxid(Host, LUser), <<"master_key">> => Master,
                        <<"self_signing_key">> => Self},
            send_edu(Host, LUser, #{<<"edu_type">> => <<"m.signing_key_update">>, <<"content">> => Content});
        _ ->
            ok
    end;
node_changed(_Host, _LUser, {retracted, ?XSIGN_ITEM}) ->
    %% Matrix has no removal of cross-signing keys
    ok;
node_changed(Host, LUser, {published, DeviceID}) ->
    case mod_megolm:device(Host, LUser, DeviceID) of
        {ok, #{keys := Keys}} -> device_changed(Host, LUser, DeviceID, strip(Keys));
        none -> ok
    end;
node_changed(Host, LUser, {retracted, DeviceID}) ->
    device_changed(Host, LUser, DeviceID, deleted);
node_changed(_Host, _LUser, _) ->
    ok.

device_changed(Host, LUser, DeviceID, Keys) ->
    {Prev, New} = bump_stream({LUser, Host}),
    Content0 = #{<<"user_id">> => mxid(Host, LUser), <<"device_id">> => DeviceID,
                 <<"stream_id">> => New, <<"prev_id">> => [Prev || Prev > 0]},
    Content = case Keys of
                  deleted -> Content0#{<<"deleted">> => true};
                  _ -> Content0#{<<"keys">> => Keys}
              end,
    send_edu(Host, LUser, #{<<"edu_type">> => <<"m.device_list_update">>, <<"content">> => Content}).

strip(Keys) -> maps:without([<<"unsigned">>], Keys).

stream(US) ->
    case mnesia:dirty_read(matrix_user_stream, US) of
        [#matrix_user_stream{stream_id = S}] -> S;
        [] -> 0
    end.

%% {Previous, New}
-spec bump_stream(us()) -> {non_neg_integer(), pos_integer()}.
bump_stream(US) ->
    New = mnesia:dirty_update_counter(matrix_user_stream, US, 1),
    {New - 1, New}.

send_edu(Host, LUser, EDU) ->
    Servers = peer_servers(Host, LUser),
    ?DEBUG("matrix e2e: ~s of ~s to ~p", [maps:get(<<"edu_type">>, EDU), LUser, Servers]),
    [case sink() of
         undefined -> catch mod_matrix_gw_s2s:queue_edu(Host, S, EDU);
         F -> F({edu, S, EDU})
     end || S <- Servers],
    ok.

%% What goes out (EDUs, the node's events) handed to a function of the
%% suite instead (set_sink/1); undefined outside the suite.
sink() ->
    persistent_term:get({?MODULE, sink}, undefined).

%%--------------------------------------------------------------------
%% Received EDUs
%%--------------------------------------------------------------------

%% m.device_list_update and m.signing_key_update from Origin about one of
%% its users: our copy of that user's keys is stale, and the local users
%% sharing a room with the user are told. ok when taken, pass otherwise.
-spec inbound_edu(binary(), binary(), map()) -> ok | pass.
inbound_edu(Host, Origin, #{<<"edu_type">> := Type, <<"content">> := #{<<"user_id">> := MXID} = C})
  when Type == <<"m.device_list_update">>; Type == <<"m.signing_key_update">> ->
    case parse(MXID) of
        {ok, _, Origin} ->
            Stream = case C of
                         #{<<"stream_id">> := S} when is_integer(S), S >= 0 -> S;
                         _ -> none
                     end,
            case mnesia:dirty_read(matrix_remote_user, MXID) of
                [#matrix_remote_user{} = R] ->
                    Stream2 = case Stream of none -> R#matrix_remote_user.stream_id; _ -> Stream end,
                    mnesia:dirty_write(R#matrix_remote_user{stale = true, stream_id = Stream2});
                [] ->
                    ok
            end,
            ?DEBUG("matrix e2e: ~s for ~s (stream ~p)", [Type, MXID, Stream]),
            notify(Host, MXID),
            ok;
        _ ->
            ?INFO_MSG("matrix e2e: ~s for ~s from ~s ignored: not its user", [Type, MXID, Origin]),
            ok
    end;
inbound_edu(_Host, _Origin, _EDU) ->
    pass.

%% The local users sharing a room with the remote user MXID get her node's
%% event (§2.3's +notify): her keys fetched again, every item, and a
%% <retract/> for each device the copy had that is gone. In a process of
%% its own (the federation is asked); at most ?NOTIFY_PER_MINUTE a minute
%% for one user.
notify(Host, MXID) ->
    case room_share(Host, MXID) of
        [] ->
            ok;
        Users ->
            case mod_matrix_gw_s2s:rate({megolm_notify, MXID},
                                        mod_matrix_gw_s2s:limit(megolm_notify, ?NOTIFY_PER_MINUTE),
                                        60000, 1) of
                true ->
                    Run = fun() -> notify(Host, MXID, Users) end,
                    case sink() of
                        undefined -> spawn(Run);
                        _ -> Run()
                    end,
                    ok;
                false ->
                    ?DEBUG("matrix e2e: the devices of ~s changed again: told already this minute", [MXID]),
                    ok
            end
    end.

notify(Host, MXID, Users) ->
    Before = case mnesia:dirty_read(matrix_remote_user, MXID) of
                 [#matrix_remote_user{devices = Ds}] -> maps:keys(Ds);
                 [] -> []
             end,
    case fetch_remote(Host, [MXID]) of
        [MXID] ->
            {ok, _, Obj} = remote_copy(MXID, erlang:system_time(millisecond)),
            Items = remote_items(Obj),
            Gone = Before -- maps:keys(maps:get(<<"device_keys">>, Obj)),
            Event = #xmlel{name = <<"event">>, attrs = [{<<"xmlns">>, ?NS_PUBSUB_EVENT}],
                           children = [#xmlel{name = <<"items">>, attrs = [{<<"node">>, ?NODE}],
                                              children = Items ++
                                                  [#xmlel{name = <<"retract">>, attrs = [{<<"id">>, D}]}
                                                   || D <- Gone]}]},
            case mod_matrix_gw_room:user_id_to_jid(MXID, Host) of
                #jid{} = From ->
                    [route(#message{id = p1_rand:get_string(), type = headline, from = From,
                                    to = jid:make(L, Host), sub_els = [Event]})
                     || L <- Users],
                    ok;
                _ ->
                    ok
            end;
        _ ->
            ?INFO_MSG("matrix e2e: the devices of ~s changed and could not be fetched", [MXID]),
            ok
    end.

route(Pkt) ->
    case sink() of
        undefined -> ejabberd_router:route(Pkt);
        F -> F({route, Pkt})
    end.

%%--------------------------------------------------------------------
%% The local users' iqs to a Matrix user's JID
%%--------------------------------------------------------------------

-spec route_iq(iq()) -> any().
route_iq(#iq{from = From, to = To, lang = Lang} = IQ) ->
    Host = ejabberd_config:get_myname(),
    case {local_user(From, Host), mod_matrix_gw_room:user_id_from_jid(To, Host)} of
        {error, _} ->
            route_error(IQ, xmpp:err_forbidden(<<"Only for the users of this server">>, Lang));
        {_, {ok, MXID}} ->
            case kind(Host, MXID) of
                remote ->
                    %% the federation is asked: a process of its own
                    spawn(fun() -> ejabberd_router:route(remote_iq(Host, From, MXID, IQ)) end),
                    ok;
                _ ->
                    route_error(IQ, xmpp:err_item_not_found())
            end;
        _ ->
            route_error(IQ, xmpp:err_item_not_found())
    end.

route_error(IQ, Err) ->
    ejabberd_router:route_error(IQ, Err).

%% A local user's bare JID.
local_user(#jid{luser = U, lserver = Host}, Host) when U /= <<>> ->
    case ejabberd_auth:user_exists(U, Host) of
        true -> {ok, U};
        false -> error
    end;
local_user(_, _) ->
    error.

remote_iq(Host, From, MXID, #iq{type = get, lang = Lang, sub_els = [El]} = IQ) ->
    case xml(El) of
        #xmlel{name = <<"pubsub">>} = P ->
            case xmlns(P) of
                ?NS_PUBSUB -> items_iq(Host, From, MXID, IQ, P);
                _ -> xmpp:make_error(IQ, xmpp:err_service_unavailable())
            end;
        #xmlel{name = <<"claim">>} = C ->
            case xmlns(C) of
                ?NS -> claim_iq(Host, From, MXID, IQ, C);
                _ -> xmpp:make_error(IQ, xmpp:err_service_unavailable())
            end;
        _ ->
            xmpp:make_error(IQ, xmpp:err_service_unavailable(<<"No such query">>, Lang))
    end;
remote_iq(_Host, _From, _MXID, #iq{type = set, lang = Lang} = IQ) ->
    xmpp:make_error(IQ, xmpp:err_forbidden(<<"A Matrix user's node is her server's">>, Lang));
remote_iq(_Host, _From, _MXID, #iq{lang = Lang} = IQ) ->
    xmpp:make_error(IQ, xmpp:err_bad_request(<<"One query">>, Lang)).

xml(#xmlel{} = El) -> El;
xml(El) -> try xmpp:encode(El) catch _:_ -> none end.

xmlns(El) -> fxml:get_tag_attr_s(<<"xmlns">>, El).

%% <items node='…megolm/0'/> (a list of <item id/> picks those), within
%% the local user's queries a minute.
items_iq(Host, #jid{luser = LUser}, MXID, #iq{lang = Lang} = IQ, Pubsub) ->
    case fxml:get_subtag(Pubsub, <<"items">>) of
        #xmlel{} = ItemsEl ->
            case fxml:get_tag_attr_s(<<"node">>, ItemsEl) of
                ?NODE ->
                    case mod_matrix_gw_s2s:rate({items_local, LUser, Host},
                                                mod_matrix_gw_s2s:limit(local_items, ?LOCAL_ITEMS_PER_MINUTE),
                                                60000, 1) of
                        true ->
                            items_result(Host, MXID, IQ, ItemsEl);
                        false ->
                            xmpp:make_error(IQ, xmpp:err_resource_constraint(<<"Too many key queries">>, Lang))
                    end;
                _ ->
                    xmpp:make_error(IQ, xmpp:err_item_not_found(<<"No such node">>, Lang))
            end;
        false ->
            xmpp:make_error(IQ, xmpp:err_feature_not_implemented(<<"Items only">>, Lang))
    end.

items_result(Host, MXID, IQ, ItemsEl) ->
    Want = [fxml:get_tag_attr_s(<<"id">>, I) || #xmlel{name = <<"item">>} = I <- ItemsEl#xmlel.children],
    {_, Obj} = remote_keys(Host, MXID),
    Items = [I || #xmlel{attrs = A} = I <- remote_items(Obj),
                  Want == [] orelse lists:member(proplists:get_value(<<"id">>, A), Want)],
    xmpp:make_iq_result(
      IQ, #xmlel{name = <<"pubsub">>, attrs = [{<<"xmlns">>, ?NS_PUBSUB}],
                 children = [#xmlel{name = <<"items">>, attrs = [{<<"node">>, ?NODE}],
                                    children = Items}]}).

%% A copy of keys, as items of §2: a device's <keys/>, and `cross-signing`
%% when the master key is there.
-spec remote_items(map()) -> [xmlel()].
remote_items(Obj) ->
    Devices = [#xmlel{name = <<"item">>, attrs = [{<<"id">>, D}],
                      children = [#xmlel{name = <<"device">>, attrs = [{<<"xmlns">>, ?NS}, {<<"id">>, D}],
                                         children = [text_el(<<"keys">>, K)]}]}
               || {D, K} <- lists:sort(maps:to_list(maps:get(<<"device_keys">>, Obj, #{})))],
    XSign = case Obj of
                #{<<"master_key">> := M} ->
                    [#xmlel{name = <<"item">>, attrs = [{<<"id">>, ?XSIGN_ITEM}],
                            children = [#xmlel{name = <<"cross-signing">>, attrs = [{<<"xmlns">>, ?NS}],
                                               children = [text_el(<<"master">>, M)] ++
                                                   [text_el(<<"self-signing">>, S)
                                                    || #{<<"self_signing_key">> := S} <- [Obj]]}]}];
                _ ->
                    []
            end,
    Devices ++ XSign.

text_el(Name, Obj) ->
    #xmlel{name = Name, children = [{xmlcdata, misc:json_encode(Obj)}]}.

%% <claim><key device/>…</claim> to a Matrix user: her server's
%% /user/keys/claim, within the local user's claims a minute.
claim_iq(Host, #jid{luser = LUser}, MXID, #iq{lang = Lang} = IQ, El) ->
    Devs = lists:usort([fxml:get_tag_attr_s(<<"device">>, K)
                        || #xmlel{name = <<"key">>} = K <- El#xmlel.children]),
    case Devs == [] orelse length(Devs) > ?MAX_CLAIM orelse lists:member(<<>>, Devs) of
        true ->
            xmpp:make_error(IQ, xmpp:err_bad_request(<<"One to twenty <key device/>">>, Lang));
        false ->
            case mod_matrix_gw_s2s:rate({claims_local, LUser, Host},
                                        mod_matrix_gw_s2s:limit(local_claims, ?LOCAL_CLAIMS_PER_MINUTE),
                                        60000, length(Devs)) of
                false ->
                    xmpp:make_error(IQ, xmpp:err_resource_constraint(<<"Too many keys claimed">>, Lang));
                true ->
                    Claimed = claim_remote(Host, [{MXID, D} || D <- Devs]),
                    xmpp:make_iq_result(
                      IQ, #xmlel{name = <<"claim">>, attrs = [{<<"xmlns">>, ?NS}],
                                 children = [case maps:find({MXID, D}, Claimed) of
                                                 {ok, {KeyID, Obj}} ->
                                                     #xmlel{name = <<"key">>,
                                                            attrs = [{<<"device">>, D}, {<<"id">>, KeyID},
                                                                     {<<"fallback">>, bool(maps:get(<<"fallback">>, Obj, false) == true)}],
                                                            children = [{xmlcdata, misc:json_encode(Obj)}]};
                                                 error ->
                                                     #xmlel{name = <<"missing">>, attrs = [{<<"device">>, D}]}
                                             end || D <- Devs]})
            end
    end.

bool(true) -> <<"1">>;
bool(false) -> <<"0">>.

%%--------------------------------------------------------------------
%% Keys of users: ours from their nodes, others' from their servers
%%--------------------------------------------------------------------

%% The keys of a local user from her node: {StreamID, #{device_keys,
%% master_key?, self_signing_key?}}; Devices [] for all of them. Each
%% object as the device published it, its `unsigned` (the device's name)
%% left out: not over federation (Synapse's default).
-spec local_keys(binary(), binary(), [binary()]) -> {non_neg_integer(), map()}.
local_keys(Host, LUser, Devices) ->
    DKs = maps:from_list(
            [{D, strip(K)} || #{id := D, keys := K} <- mod_megolm:devices(Host, LUser),
                              Devices == [] orelse lists:member(D, Devices)]),
    XS = mod_megolm:cross_signing(Host, LUser),
    X = maps:from_list([{<<"master_key">>, M} || #{master := M} <- [XS]] ++
                           [{<<"self_signing_key">>, S} || #{self_signing := S} <- [XS]]),
    {stream({LUser, Host}), X#{<<"device_keys">> => DKs}}.

%% A remote user's keys, fetched when the copy is stale or an hour old:
%% {Fresh, Obj}.
remote_keys(Host, MXID) ->
    Now = erlang:system_time(millisecond),
    Need = case mnesia:dirty_read(matrix_remote_user, MXID) of
               [#matrix_remote_user{stale = false, fetched_at = T}] -> Now - T > ?FRESH_MS;
               _ -> true
           end,
    Fetched = Need andalso fetch_user(Host, MXID),
    case remote_copy(MXID, Now) of
        {ok, _Stream, Obj} -> {Fetched orelse not Need, Obj};
        error -> {false, #{<<"device_keys">> => #{}}}
    end.

%% A user's keys fetched from her server, unless a fetch of hers failed
%% within keys_retry_ms: repeats are then answered from the copy (old, or
%% none) and ask nobody.
fetch_user(Host, MXID) ->
    Key = {keys_failed, MXID},
    case mod_matrix_gw_s2s:held(Key) of
        true ->
            false;
        false ->
            case fetch_remote(Host, [MXID]) == [MXID] of
                true ->
                    true;
                false ->
                    mod_matrix_gw_s2s:hold(Key, mod_matrix_gw_s2s:limit(keys_retry_ms, ?KEYS_RETRY_MS)),
                    false
            end
    end.

%% The cached copy, its use noted (the LRU).
-spec remote_copy(binary(), integer()) -> {ok, non_neg_integer(), map()} | error.
remote_copy(MXID, Now) ->
    case mnesia:dirty_read(matrix_remote_user, MXID) of
        [#matrix_remote_user{stream_id = S, devices = Ds, master = M, self_signing = SS} = R] ->
            mnesia:dirty_write(R#matrix_remote_user{used_at = Now}),
            Obj = maps:from_list([{<<"device_keys">>, Ds}] ++
                                     [{<<"master_key">>, M} || is_map(M)] ++
                                     [{<<"self_signing_key">>, SS} || is_map(SS)]),
            {ok, S, Obj};
        [] ->
            error
    end.

%% Users fetched from their servers, a /user/keys/query per server, the
%% servers asked side by side; the users whose copy was refreshed.
fetch_remote(_Host, []) ->
    [];
fetch_remote(Host, Users) ->
    ByServer = group(fun server_of/1, Users),
    Self = self(),
    Refs = [begin
                Ref = make_ref(),
                spawn(fun() ->
                              Self ! {Ref, catch fetch_server(Host, Server, Us)}
                      end),
                Ref
            end || {Server, Us} <- maps:to_list(ByServer)],
    lists:append([receive {Ref, L} when is_list(L) -> L; {Ref, _} -> []
                   after ?FED_TIMEOUT + 2000 -> []
                   end || Ref <- Refs]).

fetch_server(Host, Server, Users) ->
    Req = #{<<"device_keys">> => maps:from_list([{U, []} || U <- Users])},
    case federation(Host, Server, [<<"user">>, <<"keys">>, <<"query">>], Req) of
        {ok, #{<<"device_keys">> := #{} = DKs} = Res} ->
            Ms = maps:get(<<"master_keys">>, Res, #{}),
            SSs = maps:get(<<"self_signing_keys">>, Res, #{}),
            [U || U <- Users,
                  ok == store_remote(Host, U, #{devices => maps:get(U, DKs, #{}),
                                                master => maps:get(U, Ms, none),
                                                self_signing => maps:get(U, SSs, none)})];
        _ ->
            ?INFO_MSG("matrix e2e: the keys of ~B user(s) of ~s could not be fetched; the copy served",
                      [length(Users), Server]),
            []
    end.

%% A fetched copy kept: the devices whose object names that user and
%% device (the device checks the signatures); past remote_max() rows the
%% least recently served go.
-spec store_remote(binary(), binary(), map()) -> ok.
store_remote(_Host, MXID, #{devices := Ds} = Got) ->
    Now = erlang:system_time(millisecond),
    Devices = case Ds of
                  #{} -> maps:filter(fun(D, #{<<"user_id">> := U, <<"device_id">> := D2}) ->
                                             U == MXID andalso D2 == D;
                                        (_, _) -> false
                                     end, Ds);
                  _ -> #{}
              end,
    CSK = fun(K) -> case maps:get(K, Got, none) of #{} = M -> M; _ -> none end end,
    Stream = case mnesia:dirty_read(matrix_remote_user, MXID) of
                 [#matrix_remote_user{stream_id = S}] -> S;
                 [] -> 0
             end,
    mnesia:dirty_write(#matrix_remote_user{mxid = MXID, stream_id = Stream, devices = Devices,
                                           master = CSK(master), self_signing = CSK(self_signing),
                                           fetched_at = Now, used_at = Now}),
    trim(),
    ok.

trim() ->
    Max = remote_max(),
    case mnesia:table_info(matrix_remote_user, size) of
        N when N > Max ->
            Old = lists:sublist(
                    lists:sort(mnesia:dirty_select(
                                       matrix_remote_user,
                                       [{#matrix_remote_user{mxid = '$1', used_at = '$2', _ = '_'},
                                         [], [{{'$2', '$1'}}]}])),
                    N - Max),
            [mnesia:dirty_delete(matrix_remote_user, M) || {_, M} <- Old],
            ok;
        _ ->
            ok
    end.

remote_max() ->
    persistent_term:get({?MODULE, remote_max}, ?REMOTE_MAX).

%%--------------------------------------------------------------------
%% Claims of remote devices
%%--------------------------------------------------------------------

%% Remote devices' keys, a /user/keys/claim per server:
%% #{{MXID, Device} => {KeyID, KeyObject}}.
claim_remote(_Host, []) ->
    #{};
claim_remote(Host, Wanted) ->
    ByServer = group(fun({U, _}) -> server_of(U) end, Wanted),
    Self = self(),
    Refs = [begin
                Ref = make_ref(),
                spawn(fun() -> Self ! {Ref, catch claim_server(Host, Server, Ws)} end),
                Ref
            end || {Server, Ws} <- maps:to_list(ByServer)],
    lists:foldl(fun(Ref, Acc) ->
                        receive {Ref, #{} = M} -> maps:merge(Acc, M); {Ref, _} -> Acc
                        after ?FED_TIMEOUT + 2000 -> Acc
                        end
                end, #{}, Refs).

claim_server(Host, Server, Wanted) ->
    Req = #{<<"one_time_keys">> =>
                maps:map(fun(_, Ds) -> maps:from_list([{D, ?OTK_ALG} || D <- Ds]) end,
                         group(fun({U, _}) -> U end, fun({_, D}) -> D end, Wanted))},
    case federation(Host, Server, [<<"user">>, <<"keys">>, <<"claim">>], Req) of
        {ok, #{<<"one_time_keys">> := #{} = OTKs}} ->
            maps:from_list(
              [{{U, D}, {KeyID, Obj}}
               || {U, D} <- Wanted,
                  {KeyID, Obj} <- case OTKs of
                                      #{U := #{D := #{} = Ks}} -> lists:sublist(maps:to_list(Ks), 1);
                                      _ -> []
                                  end,
                  key_id_ok(KeyID), is_map(Obj)]);
        _ ->
            ?INFO_MSG("matrix e2e: no keys claimed from ~s", [Server]),
            #{}
    end.

key_id_ok(<<"signed_curve25519:", ID/binary>>) -> ID /= <<>>;
key_id_ok(_) -> false.

%%--------------------------------------------------------------------
%% The federation's endpoints (mod_matrix_gw's process/2 after the check)
%%--------------------------------------------------------------------

%% GET /user/devices/{userId}
-spec user_devices(binary(), binary()) -> {integer(), map()}.
user_devices(Host, MXID) ->
    case local_part(Host, MXID) of
        {ok, L} ->
            {Stream, Obj} = local_keys(Host, L, []),
            Devices = [#{<<"device_id">> => D, <<"keys">> => K}
                       || {D, K} <- lists:sort(maps:to_list(maps:get(<<"device_keys">>, Obj)))],
            {200, maps:merge(maps:with([<<"master_key">>, <<"self_signing_key">>], Obj),
                             #{<<"user_id">> => MXID, <<"stream_id">> => Stream,
                               <<"devices">> => Devices})};
        error ->
            %% the fork (AUDIT-A A24): a user of our domain who is not here
            %% looks like one without devices (no account enumeration)
            case server_of(MXID) == mod_matrix_gw_opt:matrix_domain(Host) of
                true ->
                    {200, #{<<"user_id">> => MXID, <<"stream_id">> => 0, <<"devices">> => []}};
                false ->
                    {404, #{<<"errcode">> => <<"M_NOT_FOUND">>, <<"error">> => <<"no such user">>}}
            end
    end.

%% POST /user/keys/query
-spec keys_query(binary(), term()) -> {integer(), map()}.
keys_query(Host, #{<<"device_keys">> := #{} = Asked}) ->
    Res = maps:fold(
            fun(MXID, Devs, {DK, M, S}) ->
                    case local_part(Host, MXID) of
                        {ok, L} ->
                            Ds = case Devs of L1 when is_list(L1) -> [D || D <- L1, is_binary(D)]; _ -> [] end,
                            {_, Obj} = local_keys(Host, L, Ds),
                            {DK#{MXID => maps:get(<<"device_keys">>, Obj)},
                             with_key(MXID, <<"master_key">>, Obj, M),
                             with_key(MXID, <<"self_signing_key">>, Obj, S)};
                        error ->
                            {DK#{MXID => #{}}, M, S}
                    end
            end, {#{}, #{}, #{}}, Asked),
    {DK, M, S} = Res,
    {200, #{<<"device_keys">> => DK, <<"master_keys">> => M, <<"self_signing_keys">> => S}};
keys_query(_Host, _) ->
    {400, #{<<"errcode">> => <<"M_BAD_JSON">>, <<"error">> => <<"device_keys missing">>}}.

with_key(MXID, K, Obj, Acc) ->
    case Obj of
        #{K := V} -> Acc#{MXID => V};
        _ -> Acc
    end.

%% POST /user/keys/claim
-spec keys_claim(binary(), term()) -> {integer(), map()}.
keys_claim(Host, JSON) ->
    keys_claim(Host, undefined, JSON).

%% The fork (AUDIT-A A6): Origin's claims within ?CLAIMS_PER_MINUTE keys of
%% our devices a minute (undefined: not counted), M_LIMIT_EXCEEDED past it
%% and nothing claimed; a user of our domain who is not here answered as
%% one without keys (AUDIT-A A24). Each key is mod_megolm's claim, the one
%% the users' iq takes, so the two never hand out one key twice.
-spec keys_claim(binary(), binary() | undefined, term()) -> {integer(), map()}.
keys_claim(Host, Origin, #{<<"one_time_keys">> := #{} = Asked}) ->
    Domain = mod_matrix_gw_opt:matrix_domain(Host),
    Cost = lists:sum([maps:size(Devs) || MXID := #{} = Devs <- Asked, server_of(MXID) == Domain]),
    Max = mod_matrix_gw_s2s:limit(claims, ?CLAIMS_PER_MINUTE),
    case Origin == undefined orelse mod_matrix_gw_s2s:rate({claims, Origin}, Max, 60000, Cost) of
        true ->
            {200, #{<<"one_time_keys">> => claim_asked(Host, Domain, Origin, Asked)}};
        false ->
            limited(Origin, Max)
    end;
keys_claim(_Host, _Origin, _) ->
    {400, #{<<"errcode">> => <<"M_BAD_JSON">>, <<"error">> => <<"one_time_keys missing">>}}.

limited(Origin, Max) ->
    ?INFO_MSG("matrix e2e: ~s claims over ~B keys a minute: refused", [Origin, Max]),
    {429, #{<<"errcode">> => <<"M_LIMIT_EXCEEDED">>,
            <<"error">> => <<"too many one-time key claims">>,
            <<"retry_after_ms">> => 60000}}.

claim_asked(Host, Domain, Origin, Asked) ->
    Claimer = {{server, Origin}, case Origin of undefined -> <<>>; _ -> Origin end},
    maps:fold(
             fun(MXID, #{} = Devs, Acc) ->
                     case local_part(Host, MXID) of
                         {ok, L} ->
                             Ds = lists:sort([D || {D, ?OTK_ALG} <- maps:to_list(Devs), is_binary(D)]),
                             Got = case Ds /= [] andalso mod_megolm:claim(Host, L, Ds, Claimer) of
                                       {ok, Res} ->
                                           maps:from_list([{D, #{KeyID => misc:json_decode(Text)}}
                                                           || {D, {key, KeyID, Text, _}} <- Res]);
                                       _ ->
                                           #{}
                                   end,
                             Acc#{MXID => Got};
                         error ->
                             case server_of(MXID) == Domain of
                                 true -> Acc#{MXID => #{}};
                                 false -> Acc
                             end
                     end;
                (_, _, Acc) ->
                     Acc
             end, #{}, Asked).

%%--------------------------------------------------------------------
%% Helpers
%%--------------------------------------------------------------------

%% A request to a Matrix server: {ok, JSON} or error. The suite stands the
%% federation in with set_federation/1.
federation(Host, Server, Path, JSON) ->
    case persistent_term:get({?MODULE, federation}, undefined) of
        F when is_function(F, 3) ->
            F(Server, Path, JSON);
        undefined ->
            case mod_matrix_gw:send_request(
                   Host, post, Server, [<<"_matrix">>, <<"federation">>, <<"v1">> | Path], [], JSON,
                   [{timeout, ?FED_TIMEOUT}], [{sync, true}, {body_format, binary}]) of
                {ok, {{_, 200, _}, _, Body}} ->
                    try misc:json_decode(Body) of
                        #{} = M -> {ok, M};
                        _ -> error
                    catch _:_ -> error
                    end;
                _ ->
                    error
            end
    end.

-ifdef(TEST).
set_federation(F) ->
    persistent_term:put({?MODULE, federation}, F).

set_sink(F) ->
    persistent_term:put({?MODULE, sink}, F).

set_remote_max(N) ->
    persistent_term:put({?MODULE, remote_max}, N).
-endif.

mxid(Host, LUser) ->
    mod_matrix_gw_room:local_user_id(LUser, Host).

parse(MXID) when is_binary(MXID) ->
    mod_matrix_gw_room:parse_user_id(MXID);
parse(_) ->
    error.

server_of(MXID) ->
    case parse(MXID) of
        {ok, _, S} -> S;
        error -> <<>>
    end.

%% The local part of a user id of this gateway's domain (megolm-0 §1.1's
%% form), whether the account exists or not.
local_name(Host, MXID) ->
    Domain = mod_matrix_gw_opt:matrix_domain(Host),
    case parse(MXID) of
        {ok, U, Domain} -> mod_matrix_gw_room:local_part(U);
        _ -> error
    end.

%% The local part of a user of this gateway's domain who exists here.
local_part(Host, MXID) ->
    case local_name(Host, MXID) of
        {ok, L} ->
            case ejabberd_auth:user_exists(L, Host) of
                true -> {ok, L};
                false -> error
            end;
        error ->
            error
    end.

group(KeyF, L) ->
    group(KeyF, fun(X) -> X end, L).

group(KeyF, ValF, L) ->
    lists:foldr(fun(X, Acc) -> maps:update_with(KeyF(X), fun(Vs) -> [ValF(X) | Vs] end, [ValF(X)], Acc) end,
                #{}, L).
