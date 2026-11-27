%%% mod_apush_muc: what mod_apush reads of one of this server's rooms.
%%%
%%% A room's XEP-0421 occupant ids are built into ejabberd 26.09's mod_muc:
%%% the base64 of SHA-256 over "<salt>:<room JID>:<bare JID>", the salt
%%% the room's own (made with it, kept with it), in mod_muc_room's
%%% calculate_occupant_id/2, which is not exported. This module reads the
%%% salt and the nicks of the present occupants from the room's process,
%%% and nothing else; it is the only one to include mod_muc_room.hrl (its
%%% #state{}), which cannot sit beside pubsub.hrl, since both define the
%%% type affiliation(). mod_apush keeps the salts in its cache; here
%%% nothing is kept.
-module(mod_apush_muc).

-export([room_salt/1, occupant_id/3, present_nicks/1]).

-include_lib("xmpp/include/xmpp.hrl").
-include("mod_muc_room.hrl").

-ifdef(TEST).
-compile([export_all, nowarn_export_all]).
-endif.

%% The room's JID as the room encodes it and its salt, from the room's
%% process (mod_muc_admin finds it, waking a hibernated room); `error` for
%% a room this server does not have, or another server's. A push for an
%% offline MucSub subscriber is decided in the room's own process, which
%% cannot ask itself: there the salt is the one stored with the room
%% (a persistent room's; a temporary room has none).
-spec room_salt(binary()) -> {ok, {binary(), binary()}} | error.
room_salt(Room) ->
    #jid{luser = Name, lserver = Service} = jid:decode(Room),
    case mod_muc_admin:get_room_pid(Name, Service) of
	Self when Self == self() ->
	    stored_salt(Name, Service);
	Pid ->
	    case mod_muc_room:get_state(Pid) of
		{ok, #state{jid = RoomJID, salt = Salt}} -> {ok, {jid:encode(RoomJID), Salt}};
		{error, _} -> error
	    end
    end.

stored_salt(Name, Service) ->
    Opts = mod_muc:restore_room(ejabberd_router:host_of_route(Service), Service, Name),
    case is_list(Opts) andalso lists:keyfind(salt, 1, Opts) of
	{salt, Salt} when is_binary(Salt), Salt /= <<>> -> {ok, {jid:encode(jid:make(Name, Service)), Salt}};
	_ -> error
    end.

%% The occupant id of the bare JID User in the room room_salt/1 gave, as
%% mod_muc_room computes it.
-spec occupant_id(binary(), binary(), binary()) -> binary().
occupant_id(RoomJID, Salt, User) ->
    misc:term_to_base64(crypto:hash(sha256, <<Salt/binary, ":", RoomJID/binary, ":", User/binary>>)).

%% The nicks of the room's present occupants, from the room's process;
%% `error` for a room this server does not have, or when asked in the
%% room's own process (it cannot ask itself, and stores no occupants).
-spec present_nicks(binary()) -> {ok, [binary()]} | error.
present_nicks(Room) ->
    #jid{luser = Name, lserver = Service} = jid:decode(Room),
    case mod_muc_admin:get_room_pid(Name, Service) of
	Self when Self == self() ->
	    error;
	Pid ->
	    case mod_muc_room:get_state(Pid) of
		{ok, #state{nicks = Nicks}} -> {ok, maps:keys(Nicks)};
		{error, _} -> error
	    end
    end.
