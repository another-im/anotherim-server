%%% mod_apush_muc: what mod_apush reads of one of this server's rooms.
%%%
%%% A room's XEP-0421 occupant ids are built into ejabberd's mod_muc, in
%%% mod_muc_room's calculate_occupant_id/2, which is not exported: 26.09's
%%% the base64 of SHA-256 over "<salt>:<room JID>:<bare JID>", upstream's
%%% master since b33f2cc64 (after 26.09) the base64 of SHA-256 over
%%% "<salt>\0<bare JID>"; the salt the room's own (made with it, kept with
%%% it; master's 16 random bytes, stored base64). This module reads the
%%% salt and the nicks of the present occupants from the room's process,
%%% and nothing else; it is the only one to include mod_muc_room.hrl (its
%%% #state{}), which cannot sit beside pubsub.hrl, since both define the
%%% type affiliation(). mod_apush keeps the salts in its cache; here
%%% nothing is kept.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_apush_muc).

-export([room_salt/1, occupant_id/3, present_nicks/1]).

-include_lib("xmpp/include/xmpp.hrl").
-include("mod_muc_room.hrl").

-ifdef(TEST).
-compile([export_all, nowarn_export_all]).
-endif.

%% Whether the release's mod_muc_room computes occupant ids as master's:
%% its #state{} has `mods` from the same commit (b33f2cc64) on.
-define(MASTER_MUC, lists:member(mods, record_info(fields, state))).

%% The room's JID as the room encodes it and its salt, from the room's
%% process (mod_muc_admin finds it, waking a hibernated room); `error` for
%% a room this server does not have, or another server's. A push for an
%% offline MucSub subscriber is decided in the room's own process, which
%% cannot ask itself: there the salt is the one stored with the room
%% (a persistent room's; a temporary room has none). So is that of a room on
%% another node: it may be waiting for this node's decision just now (a
%% push for its subscriber), and is asked only when it has none stored.
-spec room_salt(binary()) -> {ok, {binary(), binary()}} | error.
room_salt(Room) ->
    room_salt(Room, node()).

room_salt(Room, Here) ->
    #jid{luser = Name, lserver = Service} = jid:decode(Room),
    case mod_muc_admin:get_room_pid(Name, Service) of
	Self when Self == self() ->
	    stored_salt(Name, Service);
	Pid when node(Pid) /= Here ->
	    case stored_salt(Name, Service) of
		error -> asked_salt(Pid);
		Found -> Found
	    end;
	Pid ->
	    asked_salt(Pid)
    end.

asked_salt(Pid) ->
    case mod_muc_room:get_state(Pid) of
	{ok, #state{jid = RoomJID, salt = Salt}} -> {ok, {jid:encode(RoomJID), Salt}};
	{error, _} -> error
    end.

stored_salt(Name, Service) ->
    Opts = mod_muc:restore_room(ejabberd_router:host_of_route(Service), Service, Name),
    case is_list(Opts) andalso lists:keyfind(salt, 1, Opts) of
	{salt, Salt} when is_binary(Salt), Salt /= <<>> ->
	    {ok, {jid:encode(jid:make(Name, Service)), stored(?MASTER_MUC, Salt)}};
	_ -> error
    end.

%% The salt as the room keeps it in its process, from its stored options:
%% master stores it base64 (and decodes it as its set_opts does).
stored(true, Salt) ->
    try base64:decode(Salt)
    catch _:_ -> Salt
    end;
stored(false, Salt) ->
    Salt.

%% The occupant id of the bare JID User in the room room_salt/1 gave, as
%% mod_muc_room computes it.
-spec occupant_id(binary(), binary(), binary()) -> binary().
occupant_id(RoomJID, Salt, User) ->
    occupant_id(?MASTER_MUC, RoomJID, Salt, User).

occupant_id(true, _RoomJID, Salt, User) ->
    base64:encode(crypto:hash(sha256, <<Salt/binary, 0, User/binary>>));
occupant_id(false, RoomJID, Salt, User) ->
    misc:term_to_base64(crypto:hash(sha256, <<Salt/binary, ":", RoomJID/binary, ":", User/binary>>)).

%% The nicks of the room's present occupants, from the room's process;
%% `error` for a room this server does not have, when asked in the room's own
%% process (it cannot ask itself, and stores no occupants), or for a room on
%% another node, which may be waiting for this one (room_salt/1).
-spec present_nicks(binary()) -> {ok, [binary()]} | error.
present_nicks(Room) ->
    present_nicks(Room, node()).

present_nicks(Room, Here) ->
    #jid{luser = Name, lserver = Service} = jid:decode(Room),
    case mod_muc_admin:get_room_pid(Name, Service) of
	Pid when Pid == self(); node(Pid) /= Here ->
	    error;
	Pid ->
	    case mod_muc_room:get_state(Pid) of
		{ok, #state{nicks = Nicks}} -> {ok, maps:keys(Nicks)};
		{error, _} -> error
	    end
    end.
