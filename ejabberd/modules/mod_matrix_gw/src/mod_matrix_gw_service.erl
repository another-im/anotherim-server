%%%-------------------------------------------------------------------
%%% File    : mod_matrix_gw_service.erl
%%% Purpose : Service users: an XMPP service (a component) as one Matrix
%%%           user of ours
%%%
%%% The fork's own file (anotherim-server, ejabberd/modules/mod_matrix_gw).
%%% The option service_users lists {host, user, name}: every JID of host
%%% (mux.<domain>, any local part, any resource) is the Matrix user
%%% @user:<matrix_domain>, named name. Such a user joins a room by presence
%%% from a full JID of its own and gets the room's stanzas there, like any
%%% occupant resource; what the gateway would send to that user as a user
%%% (a direct chat, an invite) goes to the bare host. A c2s account of the
%%% same local part is refused by the gateway (reserved). A room whose
%%% creator is a service user is a service room: its local members'
%%% Matrix membership does not follow their XMPP sessions
%%% (mod_matrix_gw_room).
%%%
%%% Everything here is a function of the option (and its input).
%%%-------------------------------------------------------------------
-module(mod_matrix_gw_service).

-export([users/1, user_of/2, host_of/2, is_service_user/2, is_ours/2,
         is_reserved/2, name/2, normalize/1, opt_type/0]).

-include_lib("xmpp/include/xmpp.hrl").

-type svc() :: #{host := binary(), user := binary(), name := binary()}.
-export_type([svc/0]).

%% The configured service users, each as a map (the option's entries are
%% the validator's proplists).
-spec users(binary()) -> [svc()].
users(Host) ->
    try mod_matrix_gw_opt:service_users(Host) of
        L when is_list(L) -> normalize(L);
        _ -> []
    catch _:_ ->
            []
    end.

-spec normalize(list()) -> [svc()].
normalize(L) ->
    lists:flatmap(
      fun(E) ->
              M = if is_map(E) -> E;
                     is_list(E) -> maps:from_list(E);
                     true -> #{}
                  end,
              case {get(host, M), get(user, M)} of
                  {H, U} when is_binary(H), H /= <<>>, is_binary(U), U /= <<>> ->
                      LH = jid:nameprep(H),
                      LU = jid:nodeprep(U),
                      case is_binary(LH) andalso is_binary(LU) andalso LU /= <<>> of
                          true ->
                              Name = case get(name, M) of
                                         N when is_binary(N), N /= <<>> -> N;
                                         _ -> U
                                     end,
                              [#{host => LH, user => LU, name => Name}];
                          false ->
                              []
                      end;
                  _ ->
                      []
              end
      end, L).

get(K, M) ->
    case maps:find(K, M) of
        {ok, V} -> V;
        error -> maps:get(atom_to_binary(K), M, undefined)
    end.

%% The Matrix user a JID (or a server name) of a service host is.
-spec user_of(binary(), jid() | binary()) -> {ok, binary()} | false.
user_of(Host, #jid{lserver = S}) ->
    user_of(Host, S);
user_of(Host, Server) when is_binary(Server) ->
    case [U || #{host := H, user := U} <- users(Host), H == Server] of
        [U | _] -> {ok, mxid(Host, U)};
        [] -> false
    end.

%% The service host of a service user's Matrix id.
-spec host_of(binary(), binary()) -> {ok, binary()} | false.
host_of(Host, MXID) when is_binary(MXID) ->
    case [H || #{host := H, user := U} <- users(Host), mxid(Host, U) == MXID] of
        [H | _] -> {ok, H};
        [] -> false
    end;
host_of(_Host, _) ->
    false.

-spec is_service_user(binary(), binary()) -> boolean().
is_service_user(Host, MXID) ->
    host_of(Host, MXID) /= false.

%% A JID the gateway takes as one of its own users': a local user's or a
%% service host's.
-spec is_ours(binary(), jid()) -> boolean().
is_ours(Host, #jid{lserver = Host}) ->
    true;
is_ours(Host, #jid{} = JID) ->
    user_of(Host, JID) /= false.

%% A c2s account of the server whose local part is a service user's: the
%% gateway refuses it, it would speak as the service.
-spec is_reserved(binary(), jid()) -> boolean().
is_reserved(Host, #jid{lserver = Host, luser = LUser}) when LUser /= <<>> ->
    lists:any(fun(#{user := U}) -> U == LUser end, users(Host));
is_reserved(_Host, _) ->
    false.

%% The display name of a service user (by its local part), none for
%% another.
-spec name(binary(), binary()) -> {ok, binary()} | none.
name(Host, LUser) ->
    case [N || #{user := U, name := N} <- users(Host), U == LUser] of
        [N | _] -> {ok, N};
        [] -> none
    end.

mxid(Host, U) ->
    <<$@, U/binary, $:, (mod_matrix_gw_opt:matrix_domain(Host))/binary>>.

%% The option's validator: a list of {host, user, name}.
-spec opt_type() -> econf:validator().
opt_type() ->
    econf:list(econf:options(#{host => econf:domain(), user => econf:user(),
                               name => econf:binary()},
                             [{required, [host, user]}, unique])).
