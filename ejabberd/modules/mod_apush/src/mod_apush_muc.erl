%%% mod_apush_muc: what mod_apush reads of one of this server's rooms.
%%%
%%% A room's XEP-0421 occupant ids are built into ejabberd 26.09's mod_muc:
%%% the base64 of SHA-256 over "<salt>:<room JID>:<bare JID>", the salt
%%% the room's own (made with it, kept with it), in mod_muc_room's
%%% calculate_occupant_id/2, which is not exported. This module reads the
%%% salt from the room's process and nothing else; it is the only one to
%%% include mod_muc_room.hrl (its #state{}), which cannot sit beside
%%% pubsub.hrl, since both define the type affiliation(). mod_apush keeps
%%% the salts in its cache; here nothing is kept.
-module(mod_apush_muc).

-export([room_salt/1, occupant_id/3]).

-include_lib("xmpp/include/xmpp.hrl").
-include("mod_muc_room.hrl").

%% The room's JID as the room encodes it and its salt, from the room's
%% process (mod_muc_admin finds it, waking a hibernated room); `error` for
%% a room this server does not have, or another server's.
-spec room_salt(binary()) -> {ok, {binary(), binary()}} | error.
room_salt(Room) ->
    #jid{luser = Name, lserver = Service} = jid:decode(Room),
    case mod_muc_room:get_state(mod_muc_admin:get_room_pid(Name, Service)) of
	{ok, #state{jid = RoomJID, salt = Salt}} -> {ok, {jid:encode(RoomJID), Salt}};
	{error, _} -> error
    end.

%% The occupant id of the bare JID User in the room room_salt/1 gave, as
%% mod_muc_room computes it.
-spec occupant_id(binary(), binary(), binary()) -> binary().
occupant_id(RoomJID, Salt, User) ->
    misc:term_to_base64(crypto:hash(sha256, <<Salt/binary, ":", RoomJID/binary, ":", User/binary>>)).
