%%% mod_megolm: the server's side of https://ns.another.im/megolm/0
%%% (libtacky's docs/protocol/megolm-0.md), which needs no Matrix gateway.
%%%
%%% The devices keep their public keys in their account's PEP: the node
%%% https://ns.another.im/megolm/0 (one item per device, its Matrix
%%% DeviceKeys and fallback key as published JSON; one item
%%% `cross-signing`) and the pool of one-time keys, the node
%%% https://ns.another.im/megolm/0#otk (one item per key, id
%%% `<device>.<key id>`). PEP has no atomic "take one", so the server
%%% hands the pool out (§4.1):
%%%
%%%   <iq type='get' to='bob@example.net'>
%%%     <claim xmlns='https://ns.another.im/megolm/0'><key device='DEV'/>...</claim>
%%%   </iq>
%%%   -> <claim><key device='DEV' id='signed_curve25519:X' fallback='0'>JSON</key>
%%%             <missing device='OTHER'/></claim>
%%%
%%% from anyone, to an account's bare JID: one item of the device's pool,
%%% retracted and answered (its JSON exactly as published), one claim at a
%%% time per account (a global lock, so across a cluster too); with the
%%% pool empty, or one of the pool's budgets spent, the device's fallback
%%% key (fallback='1'); with no such device <missing/>. A claimer past its
%%% keys of the minute gets each device's fallback key (fallback='1') and
%%% no pool key is taken (the supervisor's ruling D2). The feature
%%% https://ns.another.im/megolm/0#claim is in the disco#info of the server
%%% and of every account's bare JID.
%%%
%%% The budgets (FR13 S1: a stranger must not empty a pool, which its device
%%% refills only at its next connect): a claimer is a local account's bare
%%% JID, or a remote server's domain (all its accounts, and a Matrix
%%% server's /keys/claim, count as one); it gets claims_per_minute keys a
%%% minute across all targets (a remote domain ten times as many). A pool
%%% key of one device goes to one claimer at most keys_per_claimer times an
%%% hour, and to all claimers together at most keys_per_hour times an hour
%%% (half the fifty a device keeps) and keys_per_minute times a minute per
%%% account. Past any of them the fallback key, which works the same.
%%% The counters are this node's (an ETS table): in a cluster each node
%%% gives its own budgets (FR13 S8, accepted: the account's lock is global,
%%% so a key is still handed out once).
%%%
%%% What the module reads and changes of the users' PEP, and nothing else:
%%% the items of those two nodes of a local account (mod_pubsub's own
%%% functions, in the server: no XEP-0356 grant is involved), and the one
%%% item of the #otk node it hands out, retracted as its owner would. It
%%% keeps no key and no device: what it knows of a device is its PEP item
%%% at the moment it is asked.
%%%
%%% For the Matrix gateway (mod_matrix_gw, which depends on this module)
%%% the same functions answer the federation's /user/keys/claim and read
%%% the devices for /user/keys/query; a change of a local account's node
%%% runs the hook megolm_node_changed(Host, LUser, {published | retracted,
%%% ItemId}). And the pure rules of the document: the user id of §1.1 and
%%% the device id of §1.2.
-module(mod_megolm).
-behaviour(gen_mod).
-behaviour(gen_server).

-export([start/2, stop/1, reload/3, depends/2, mod_opt_type/1, mod_options/1, mod_doc/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2,
         code_change/3]).
-export([process_iq/1, decode_iq_subel/1, disco_local_features/5, disco_sm_features/5,
         pubsub_publish_item/6, pubsub_delete_item/5]).
%% §1.1, §1.2
-export([enc/1, dec/1, ace/1, user_id/2, device_id/3]).
%% the PEP items and the claim, for the gateway too
-export([devices/2, device/3, device_of/3, cross_signing/2, parse_device/3,
         parse_cross_signing/2, claim/4, rate/4]).

-ifdef(TEST).
-export([punycode/1, base32_80/1, parse_pool_item/2, pool/3, purge/2]).
-endif.

-include_lib("xmpp/include/xmpp.hrl").
-include("logger.hrl").
-include("pubsub.hrl").
-include("translate.hrl").

-define(NS, <<"https://ns.another.im/megolm/0">>).
-define(NODE, <<"https://ns.another.im/megolm/0">>).
-define(NODE_OTK, <<"https://ns.another.im/megolm/0#otk">>).
-define(FEATURE_CLAIM, <<"https://ns.another.im/megolm/0#claim">>).
-define(OTK_ALG, <<"signed_curve25519">>).
-define(XSIGN_ITEM, <<"cross-signing">>).
-define(DEVICE_TAG, <<"another.im megolm 0 device">>).
%% the keys one <claim/> may name
-define(MAX_KEYS, 20).
%% a claimer's domain may claim this many times a claimer's keys a minute
-define(DOMAIN_FACTOR, 10).
-define(MINUTE, 60000).
-define(HOUR, 3600000).

%%--------------------------------------------------------------------
%% gen_mod
%%--------------------------------------------------------------------

start(Host, _Opts) ->
    case gen_mod:start_child(?MODULE, Host, []) of
        {ok, _} ->
            {ok, [{iq_handler, ejabberd_sm, ?NS, process_iq},
                  {hook, disco_local_features, disco_local_features, 50},
                  {hook, disco_sm_features, disco_sm_features, 50},
                  {hook, pubsub_publish_item, pubsub_publish_item, 50},
                  {hook, pubsub_delete_item, pubsub_delete_item, 50}]};
        Err ->
            Err
    end.

stop(Host) ->
    gen_mod:stop_child(?MODULE, Host).

reload(_Host, _NewOpts, _OldOpts) ->
    ok.

%% PEP is mod_pubsub's; without it every account has no device and the
%% claim answers <missing/>.
depends(_Host, _Opts) ->
    [{mod_pubsub, soft}].

mod_opt_type(claims_per_minute) ->
    econf:pos_int();
mod_opt_type(keys_per_minute) ->
    econf:pos_int();
mod_opt_type(keys_per_hour) ->
    econf:pos_int();
mod_opt_type(keys_per_claimer) ->
    econf:pos_int().

mod_options(_Host) ->
    [{claims_per_minute, 60},
     {keys_per_minute, 20},
     {keys_per_hour, 25},
     {keys_per_claimer, 3}].

mod_doc() ->
    #{desc =>
          [?T("The server's side of https://ns.another.im/megolm/0: "
              "the one-time-key claim of its accounts' devices, "
              "from their PEP pool (megolm-0.md §4.1).")],
      opts =>
          [{claims_per_minute,
            #{value => ?T("Number"),
              desc => ?T("Keys one local account may claim a minute, of all accounts "
                         "together (a remote server, all its accounts as one, and its "
                         "domain ten times as many); past it each device's fallback key "
                         "is answered. The default is 60.")}},
           {keys_per_minute,
            #{value => ?T("Number"),
              desc => ?T("One-time keys of one account handed out a minute; past it the "
                         "device's fallback key is answered. The default is 20.")}},
           {keys_per_hour,
            #{value => ?T("Number"),
              desc => ?T("One-time keys of one device handed out an hour, to all claimers "
                         "together; past it the fallback key. Below the fifty a device "
                         "keeps, so no one empties a pool between its device's connects. "
                         "The default is 25.")}},
           {keys_per_claimer,
            #{value => ?T("Number"),
              desc => ?T("One-time keys of one device handed out to one claimer an hour; "
                         "past it the fallback key. The default is 3.")}}]}.

%%--------------------------------------------------------------------
%% The process: it owns the counters of the rate limits
%%--------------------------------------------------------------------

table(Host) ->
    gen_mod:get_module_proc(Host, megolm_rates).

init([Host | _]) ->
    ets:new(table(Host), [named_table, public, set, {write_concurrency, true}]),
    erlang:send_after(?MINUTE, self(), purge),
    {ok, Host}.

handle_call(_Request, _From, Host) ->
    {reply, {error, badarg}, Host}.

handle_cast(_Msg, Host) ->
    {noreply, Host}.

handle_info(purge, Host) ->
    purge(Host, erlang:system_time(millisecond)),
    erlang:send_after(?MINUTE, self(), purge),
    {noreply, Host};
handle_info(_Info, Host) ->
    {noreply, Host}.

terminate(_Reason, _Host) ->
    ok.

code_change(_OldVsn, Host, _Extra) ->
    {ok, Host}.

%% The windows before the last two gone: a minute's {Key, W}, a longer
%% window's {Key, {Window, W}}.
purge(Host, Now) ->
    W = Now div ?MINUTE,
    catch ets:select_delete(table(Host), [{{{'_', '$1'}, '_'}, [{is_integer, '$1'}, {'<', '$1', W - 1}], [true]},
                                          {{{'_', {'$1', '$2'}}, '_'},
                                           [{'<', '$2', {'-', {'div', Now, '$1'}, 1}}], [true]}]),
    ok.

%% Whether Cost more of Key fit within Max a minute (a fixed window), counted
%% when they do. Without the module's table (not started on Host) nothing is
%% limited.
-spec rate(binary(), term(), pos_integer(), non_neg_integer()) -> boolean().
rate(Host, Key, Max, Cost) ->
    case fits(Host, [{Key, Max, ?MINUTE}], Cost) of
        true -> count(Host, [{Key, Max, ?MINUTE}], Cost), true;
        false -> false
    end.

window_key(Key, ?MINUTE, Now) -> {Key, Now div ?MINUTE};
window_key(Key, Window, Now) -> {Key, {Window, Now div Window}}.

%% Whether Cost more fit in each {Key, Max, Window} (fixed windows of Window
%% ms), nothing counted; true without the module's table.
fits(Host, Budgets, Cost) ->
    Now = erlang:system_time(millisecond),
    try
        lists:all(fun({Key, Max, Window}) ->
                          K = window_key(Key, Window, Now),
                          ets:update_counter(table(Host), K, {2, 0}, {K, 0}) + Cost =< Max
                  end, Budgets)
    catch error:badarg ->
            true
    end.

%% Cost counted in each budget.
count(Host, Budgets, Cost) ->
    Now = erlang:system_time(millisecond),
    try
        [ets:update_counter(table(Host), K, {2, Cost}, {K, 0})
         || {Key, _, Window} <- Budgets, K <- [window_key(Key, Window, Now)]],
        ok
    catch error:badarg ->
            ok
    end.

opt(Host, Name) ->
    try mod_megolm_opt(Host, Name)
    catch _:_ -> proplists:get_value(Name, mod_options(Host))
    end.

mod_megolm_opt(Host, Name) ->
    gen_mod:get_module_opt(Host, ?MODULE, Name).

%%--------------------------------------------------------------------
%% §1.1 The user id
%%--------------------------------------------------------------------

%% L's UTF-8 with every byte but a-z 0-9 . _ - / + as =xx.
-spec enc(binary()) -> binary().
enc(L) ->
    << <<(enc_byte(B))/binary>> || <<B>> <= L >>.

enc_byte(B) when B >= $a, B =< $z; B >= $0, B =< $9;
                 B == $.; B == $_; B == $-; B == $/; B == $+ ->
    <<B>>;
enc_byte(B) ->
    <<$=, (hex(B bsr 4)), (hex(B band 15))>>.

hex(N) when N < 10 -> $0 + N;
hex(N) -> $a + N - 10.

%% The local part whose enc/1 is E, only when E is that very form (so
%% that one user id is one account).
-spec dec(binary()) -> {ok, binary()} | error.
dec(E) ->
    try
        L = dec(E, <<>>),
        case enc(L) of
            E -> {ok, L};
            _ -> error
        end
    catch throw:bad -> error
    end.

dec(<<>>, Acc) ->
    Acc;
dec(<<$=, A, B, Rest/binary>>, Acc) ->
    dec(Rest, <<Acc/binary, (unhex(A) * 16 + unhex(B))>>);
dec(<<$=, _/binary>>, _) ->
    throw(bad);
dec(<<C, Rest/binary>>, Acc) ->
    dec(Rest, <<Acc/binary, C>>).

unhex(C) when C >= $0, C =< $9 -> C - $0;
unhex(C) when C >= $a, C =< $f -> C - $a + 10;
unhex(_) -> throw(bad).

%% The domain with each label in its A-label form (RFC 5891, the label
%% already prepared: lower case); error for an IP literal or a port.
-spec ace(binary()) -> {ok, binary()} | error.
ace(D) ->
    S = binary_to_list(D),
    case D == <<>> orelse lists:member($:, S) orelse lists:member($[, S)
        orelse inet:parse_address(S) /= {error, einval} of
        true ->
            error;
        false ->
            try
                Labels = binary:split(D, <<".">>, [global]),
                {ok, iolist_to_binary(lists:join(".", [label(L) || L <- Labels]))}
            catch _:_ -> error
            end
    end.

label(L) ->
    case unicode:characters_to_list(L) of
        CPs when is_list(CPs) ->
            case lists:all(fun(C) -> C < 128 end, CPs) of
                true -> string:lowercase(L);
                false -> ["xn--", punycode(CPs)]
            end
    end.

%% RFC 3492's encoding of the code points CPs.
-spec punycode([non_neg_integer()]) -> string().
punycode(CPs) ->
    Basic = [C || C <- CPs, C < 128],
    B = length(Basic),
    Out = case B of
              0 -> [];
              _ -> lists:reverse(Basic ++ "-")
          end,
    puny(CPs, 128, 0, 72, B, B, length(CPs), Out).

puny(CPs, N, Delta, Bias, H, B, Len, Acc) when H < Len ->
    M = lists:min([C || C <- CPs, C >= N]),
    Delta1 = Delta + (M - N) * (H + 1),
    {Delta2, Bias2, H2, Acc2} =
        lists:foldl(
          fun(C, {D, Bi, Hh, A}) when C < M ->
                  {D + 1, Bi, Hh, A};
             (C, {D, Bi, Hh, A}) when C == M ->
                  {0, adapt(D, Hh + 1, Hh == B), Hh + 1, puny_q(D, Bi, 36, A)};
             (_, Acc0) ->
                  Acc0
          end, {Delta1, Bias, H, Acc}, CPs),
    puny(CPs, M + 1, Delta2 + 1, Bias2, H2, B, Len, Acc2);
puny(_, _, _, _, _, _, _, Acc) ->
    lists:reverse(Acc).

puny_q(Q, Bias, K, Acc) ->
    T = if K =< Bias -> 1;
           K >= Bias + 26 -> 26;
           true -> K - Bias
        end,
    case Q < T of
        true -> [digit(Q) | Acc];
        false -> puny_q((Q - T) div (36 - T), Bias, K + 36, [digit(T + (Q - T) rem (36 - T)) | Acc])
    end.

adapt(Delta, NumPoints, First) ->
    D1 = case First of
             true -> Delta div 700;
             false -> Delta div 2
         end,
    adapt_k(D1 + D1 div NumPoints, 0).

adapt_k(D, K) when D > (35 * 26) div 2 -> adapt_k(D div 35, K + 36);
adapt_k(D, K) -> K + (36 * D) div (D + 38).

digit(D) when D < 26 -> $a + D;
digit(D) -> $0 + D - 26.

%% "@" enc(L) ":" ace(D), for the account L@D (both prepared); error when
%% D has none or the id is over 255 bytes.
-spec user_id(binary(), binary()) -> {ok, binary()} | error.
user_id(LUser, Domain) ->
    case ace(Domain) of
        {ok, D} ->
            case <<$@, (enc(LUser))/binary, $:, D/binary>> of
                ID when byte_size(ID) =< 255 -> {ok, ID};
                _ -> error
            end;
        error ->
            error
    end.

%%--------------------------------------------------------------------
%% §1.2 The device id
%%--------------------------------------------------------------------

%% base32(SHA-256("another.im megolm 0 device" 0 bareJID 0 resource 0
%% ed25519))[0..15]; Ed25519 the 32 raw bytes.
-spec device_id(binary(), binary(), binary()) -> binary().
device_id(BareJID, Resource, Ed25519) ->
    Hash = crypto:hash(sha256, [?DEVICE_TAG, 0, BareJID, 0, Resource, 0, Ed25519]),
    base32_80(Hash).

%% RFC 4648 base32 (upper case) of the first 80 bits: sixteen characters.
base32_80(<<First:10/binary, _/binary>>) ->
    << <<(b32(X))>> || <<X:5>> <= First >>.

b32(X) when X < 26 -> $A + X;
b32(X) -> $2 + X - 26.

%%--------------------------------------------------------------------
%% §2 The items
%%--------------------------------------------------------------------

%% The devices of the account LUser@Host, as its node has them now: each
%% #{id, keys (the DeviceKeys object), ed25519 (raw), fallback ({KeyID,
%% Object} or none)}; [] for an account with no user id.
-spec devices(binary(), binary()) -> [map()].
devices(Host, LUser) ->
    case user_id(LUser, Host) of
        {ok, UserID} ->
            lists:filtermap(
              fun(#pubsub_item{itemid = {ItemID, _}, payload = Payload}) ->
                      case parse_device(UserID, ItemID, Payload) of
                          {ok, D} -> {true, D};
                          error -> false
                      end
              end, items(Host, LUser, ?NODE));
        error ->
            []
    end.

-spec device(binary(), binary(), binary()) -> {ok, map()} | none.
device(Host, LUser, DeviceID) ->
    case [D || #{id := ID} = D <- devices(Host, LUser), ID == DeviceID] of
        [D | _] -> {ok, D};
        [] -> none
    end.

%% The device id of the session LUser@Host/LRes (§1.2: the item whose id is
%% that of its Ed25519 key under this resource), or none.
-spec device_of(binary(), binary(), binary()) -> binary() | none.
device_of(Host, LUser, LRes) ->
    Bare = <<LUser/binary, $@, Host/binary>>,
    case [ID || #{id := ID, ed25519 := Ed} <- devices(Host, LUser),
                device_id(Bare, LRes, Ed) == ID] of
        [ID | _] -> ID;
        [] -> none
    end.

%% The cross-signing item: #{master, self_signing, user_signing} (those
%% present), each the CrossSigningKey object naming the account's user id.
-spec cross_signing(binary(), binary()) -> map().
cross_signing(Host, LUser) ->
    case user_id(LUser, Host) of
        {ok, UserID} ->
            case [P || #pubsub_item{itemid = {?XSIGN_ITEM, _}, payload = P} <- items(Host, LUser, ?NODE)] of
                [Payload | _] -> parse_cross_signing(UserID, Payload);
                [] -> #{}
            end;
        error ->
            #{}
    end.

%% A device's item (§2.1): its id, the id attribute and device_id one
%% string, user_id the account's; the Ed25519 key 32 bytes. Nothing is
%% verified here: the signatures are the reader's.
-spec parse_device(binary(), binary(), [xmlel() | term()]) -> {ok, map()} | error.
parse_device(UserID, ItemID, Payload) ->
    case [E || #xmlel{name = <<"device">>} = E <- Payload, xmlns(E) == ?NS] of
        [El | _] ->
            try
                ItemID = fxml:get_tag_attr_s(<<"id">>, El),
                #{<<"device_id">> := ItemID, <<"user_id">> := UserID,
                  <<"keys">> := #{} = KM} = Keys = json(child_text(El, <<"keys">>)),
                #{<<"ed25519:", ItemID/binary>> := EdB64} = KM,
                <<_:32/binary>> = Ed = b64_decode(EdB64),
                {ok, #{id => ItemID, keys => Keys, ed25519 => Ed,
                       fallback => fallback(child_text(El, <<"fallback">>))}}
            catch _:_ ->
                    error
            end;
        [] ->
            error
    end.

%% {KeyID, Object} of the one signed_curve25519 key in a <fallback/>.
fallback(none) ->
    none;
fallback(Text) ->
    try json(Text) of
        #{} = M ->
            case maps:to_list(M) of
                [{<<"signed_curve25519:", _/binary>> = KeyID, #{<<"key">> := K} = Obj}] when is_binary(K) ->
                    {KeyID, Obj};
                _ ->
                    none
            end;
        _ ->
            none
    catch _:_ ->
            none
    end.

%% §2.2's objects that name the account's user id.
-spec parse_cross_signing(binary(), [xmlel() | term()]) -> map().
parse_cross_signing(UserID, Payload) ->
    case [E || #xmlel{name = <<"cross-signing">>} = E <- Payload, xmlns(E) == ?NS] of
        [El | _] ->
            maps:from_list(
              [{K, O} || {K, Name} <- [{master, <<"master">>}, {self_signing, <<"self-signing">>},
                                      {user_signing, <<"user-signing">>}],
                         O <- [catch json(child_text(El, Name))],
                         is_map(O), maps:get(<<"user_id">>, O, none) == UserID]);
        [] ->
            #{}
    end.

%% A pool item (§4.1) of device Dev: {KeyID, JSON as published} or error.
-spec parse_pool_item(binary(), #pubsub_item{}) -> {ok, binary(), binary()} | error.
parse_pool_item(Dev, #pubsub_item{itemid = {ItemID, _}, payload = Payload}) ->
    Prefix = <<Dev/binary, $.>>,
    case binary:longest_common_prefix([ItemID, Prefix]) == byte_size(Prefix) of
        true ->
            case [E || #xmlel{name = <<"key">>} = E <- Payload, xmlns(E) == ?NS] of
                [El | _] ->
                    KeyID = fxml:get_tag_attr_s(<<"id">>, El),
                    Text = fxml:get_tag_cdata(El),
                    case fxml:get_tag_attr_s(<<"device">>, El) == Dev andalso
                        binary:longest_common_prefix([KeyID, <<?OTK_ALG/binary, $:>>]) == 18
                        andalso byte_size(KeyID) > 18 andalso valid_key(Text) of
                        true -> {ok, KeyID, Text};
                        false -> error
                    end;
                [] ->
                    error
            end;
        false ->
            error
    end.

valid_key(Text) ->
    try json(Text) of
        #{<<"key">> := K} when is_binary(K) -> true;
        _ -> false
    catch _:_ -> false
    end.

%% The node's items, when its access model is open (§2, §4.1 ask for it):
%% mod_pubsub:get_items/2 applies none, and a node a client left at PEP's
%% default (presence) is not for strangers nor the federation (FR13 S6).
items(Host, LUser, Node) ->
    PH = {LUser, Host, <<>>},
    try mod_pubsub:tree_action(PH, get_node, [PH, Node]) of
        #pubsub_node{options = Opts} ->
            case proplists:get_value(access_model, Opts) of
                open ->
                    case mod_pubsub:get_items(PH, Node) of
                        L when is_list(L) -> L;
                        _ -> []
                    end;
                _ ->
                    []
            end;
        _ ->
            []
    catch _:_ ->
            []
    end.

xmlns(El) ->
    fxml:get_tag_attr_s(<<"xmlns">>, El).

child_text(El, Name) ->
    case fxml:get_subtag(El, Name) of
        #xmlel{} = C -> fxml:get_tag_cdata(C);
        false -> none
    end.

json(none) ->
    throw(none);
json(Text) ->
    misc:json_decode(Text).

b64_decode(B) ->
    base64:decode(binary:replace(B, <<"=">>, <<>>, [global]), #{padding => false}).

%%--------------------------------------------------------------------
%% §4.1 The claim
%%--------------------------------------------------------------------

%% Keys of the devices Devs of LUser@Host for Claimer (any term: a local
%% bare JID's {LUser, LServer, <<>>}, {server, Domain} for a remote server's
%% accounts and for the federation): within the claimer's keys a minute (and
%% its domain's, ClaimerDomain), each {Dev, {key, KeyID, JSON, Fallback}} or
%% {Dev, missing}; past them each device's fallback key, no pool key taken.
%% A pool key only within the device's budgets (keys_per_claimer,
%% keys_per_hour, the account's keys_per_minute), else the fallback.
-spec claim(binary(), binary(), [binary()], {term(), binary()}) ->
          {ok, [{binary(), {key, binary(), binary(), boolean()} | missing}]}.
claim(Host, LUser, Devs, {Claimer, ClaimerDomain}) ->
    Max = opt(Host, claims_per_minute),
    N = length(Devs),
    %% a server (the federation's claims) counts as a domain
    Own = case Claimer of
              {server, _} -> Max * ?DOMAIN_FACTOR;
              _ -> Max
          end,
    case rate(Host, {claimer, Claimer}, Own, N) andalso
        rate(Host, {domain, ClaimerDomain}, Max * ?DOMAIN_FACTOR, N) of
        true ->
            Lock = {{?MODULE, LUser, Host}, self()},
            case global:trans(Lock, fun() -> [{D, take(Host, LUser, D, Claimer)} || D <- Devs] end,
                              [node() | nodes()], lock_retries()) of
                L when is_list(L) ->
                    {ok, L};
                aborted ->
                    %% the account's lock not had: what the limit answers, the
                    %% fallback keys (a <missing/> would read "no such device")
                    ?INFO_MSG("megolm: the claim lock of ~ts not had: fallback keys only", [LUser]),
                    {ok, [{D, fallback_of(Host, LUser, D)} || D <- Devs]}
            end;
        false ->
            ?INFO_MSG("megolm: ~p past its claims a minute (~B): fallback keys only", [Claimer, Max]),
            {ok, [{D, fallback_of(Host, LUser, D)} || D <- Devs]}
    end.

-ifdef(TEST).
lock_retries() -> persistent_term:get({?MODULE, lock_retries}, 50).
-else.
lock_retries() -> 50.
-endif.

fallback_of(Host, LUser, Dev) ->
    case device(Host, LUser, Dev) of
        {ok, #{fallback := {KeyID, Obj}}} -> {key, KeyID, misc:json_encode(Obj), true};
        _ -> missing
    end.

%% Under the account's lock: a key of its pool (retracted) within the
%% device's budgets, or the fallback key, of a device the node has. The
%% budgets count only keys handed out, and the lock makes check and count
%% one step for this account.
take(Host, LUser, Dev, Claimer) ->
    case device(Host, LUser, Dev) of
        {ok, #{fallback := Fallback}} ->
            Budgets = [{{pair, Claimer, LUser, Dev}, opt(Host, keys_per_claimer), ?HOUR},
                       {{device, LUser, Dev}, opt(Host, keys_per_hour), ?HOUR},
                       {{account, LUser}, opt(Host, keys_per_minute), ?MINUTE}],
            case fits(Host, Budgets, 1) andalso take_pool(Host, LUser, pool(Host, LUser, Dev)) of
                {ok, KeyID, Text} ->
                    count(Host, Budgets, 1),
                    {key, KeyID, Text, false};
                _ ->
                    case Fallback of
                        {KeyID, Obj} -> {key, KeyID, misc:json_encode(Obj), true};
                        none -> missing
                    end
            end;
        none ->
            missing
    end.

%% The device's pool items, oldest first: [{ItemID, KeyID, JSON}].
pool(Host, LUser, Dev) ->
    Items = lists:sort(fun(#pubsub_item{creation = {A, _}}, #pubsub_item{creation = {B, _}}) -> A =< B end,
                       items(Host, LUser, ?NODE_OTK)),
    [{ItemID, KeyID, Text} || #pubsub_item{itemid = {ItemID, _}} = I <- Items,
                              {ok, KeyID, Text} <- [parse_pool_item(Dev, I)]].

%% The first item of the list its owner can retract; none.
take_pool(_Host, _LUser, []) ->
    none;
take_pool(Host, LUser, [{ItemID, KeyID, Text} | Rest]) ->
    case catch mod_pubsub:delete_item({LUser, Host, <<>>}, ?NODE_OTK, jid:make(LUser, Host), ItemID) of
        {result, _} ->
            {ok, KeyID, Text};
        Other ->
            ?DEBUG("megolm: pool item ~ts of ~ts not retracted: ~p", [ItemID, LUser, Other]),
            take_pool(Host, LUser, Rest)
    end.

%%--------------------------------------------------------------------
%% The iq
%%--------------------------------------------------------------------

%% gen_iq_handler decodes the request with this: the xmpp codec knows
%% nothing of the namespace, and the element is read as it came.
-spec decode_iq_subel(xmlel()) -> xmlel().
decode_iq_subel(El) ->
    El.

-spec process_iq(iq()) -> iq().
process_iq(#iq{type = get, from = From, to = #jid{luser = LUser, lserver = Host},
               lang = Lang, sub_els = [#xmlel{name = <<"claim">>} = El]} = IQ) when LUser /= <<>> ->
    Devs = lists:usort([fxml:get_tag_attr_s(<<"device">>, K)
                        || #xmlel{name = <<"key">>} = K <- El#xmlel.children]),
    case Devs of
        _ when Devs == []; length(Devs) > ?MAX_KEYS ->
            xmpp:make_error(IQ, xmpp:err_bad_request(<<"One to twenty <key device/>">>, Lang));
        _ ->
            case lists:member(<<>>, Devs) of
                true ->
                    xmpp:make_error(IQ, xmpp:err_bad_request(<<"A <key/> names no device">>, Lang));
                false ->
                    Claimer = claimer(From),
                    {ok, Got} = claim(Host, LUser, Devs, Claimer),
                    xmpp:make_iq_result(IQ, claim_el(Got))
            end
    end;
process_iq(#iq{lang = Lang} = IQ) ->
    xmpp:make_error(IQ, xmpp:err_bad_request(<<"A get with <claim/> to an account">>, Lang)).

%% A local account by its bare JID; a remote server's accounts as the
%% server (FR13 S1: fresh local parts there cost nothing), as the
%% federation's claims are.
claimer(#jid{lserver = LServer} = From) ->
    case ejabberd_router:is_my_host(LServer) of
        true -> {jid:remove_resource(jid:tolower(From)), LServer};
        false -> {{server, LServer}, LServer}
    end.

-spec claim_el([{binary(), {key, binary(), binary(), boolean()} | missing}]) -> xmlel().
claim_el(Got) ->
    #xmlel{name = <<"claim">>, attrs = [{<<"xmlns">>, ?NS}],
           children = [key_el(D, R) || {D, R} <- Got]}.

key_el(Dev, {key, KeyID, Text, Fallback}) ->
    #xmlel{name = <<"key">>,
           attrs = [{<<"device">>, Dev}, {<<"id">>, KeyID},
                    {<<"fallback">>, case Fallback of true -> <<"1">>; false -> <<"0">> end}],
           children = [{xmlcdata, Text}]};
key_el(Dev, missing) ->
    #xmlel{name = <<"missing">>, attrs = [{<<"device">>, Dev}]}.

%%--------------------------------------------------------------------
%% Discovery
%%--------------------------------------------------------------------

disco_local_features(Acc, _From, #jid{luser = <<>>, lresource = <<>>}, <<>>, _Lang) ->
    add_feature(Acc);
disco_local_features(Acc, _From, _To, _Node, _Lang) ->
    Acc.

disco_sm_features(Acc, _From, #jid{luser = U, lresource = <<>>}, <<>>, _Lang) when U /= <<>> ->
    add_feature(Acc);
disco_sm_features(Acc, _From, _To, _Node, _Lang) ->
    Acc.

add_feature({error, _} = Acc) -> Acc;
add_feature({result, Features}) -> {result, [?FEATURE_CLAIM | Features]};
add_feature(empty) -> {result, [?FEATURE_CLAIM]}.

%%--------------------------------------------------------------------
%% Changes of a node, for the gateway
%%--------------------------------------------------------------------

pubsub_publish_item(ServerHost, ?NODE, _Publisher, #jid{luser = U, lserver = S}, ItemID, _Payload)
  when U /= <<>>, S == ServerHost ->
    changed(ServerHost, U, {published, ItemID});
pubsub_publish_item(_, _, _, _, _, _) ->
    ok.

pubsub_delete_item(ServerHost, ?NODE, _Publisher, #jid{luser = U, lserver = S}, ItemID)
  when U /= <<>>, S == ServerHost ->
    changed(ServerHost, U, {retracted, ItemID});
pubsub_delete_item(_, _, _, _, _) ->
    ok.

changed(Host, LUser, What) ->
    ejabberd_hooks:run(megolm_node_changed, Host, [Host, LUser, What]).
