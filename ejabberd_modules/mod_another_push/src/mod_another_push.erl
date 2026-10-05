%%%----------------------------------------------------------------------
%%% File    : mod_another_push.erl
%%% Author  : Holger Weiss <holger@zedat.fu-berlin.de>
%%% Purpose : AnotherIM push notifications (XEP-0357)
%%% Created : 15 Jul 2017 by Holger Weiss <holger@zedat.fu-berlin.de>
%%%
%%%
%%% ejabberd, Copyright (C) 2017-2026 ProcessOne
%%%
%%% This program is free software; you can redistribute it and/or
%%% modify it under the terms of the GNU General Public License as
%%% published by the Free Software Foundation; either version 2 of the
%%% License, or (at your option) any later version.
%%%
%%% This program is distributed in the hope that it will be useful,
%%% but WITHOUT ANY WARRANTY; without even the implied warranty of
%%% MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
%%% General Public License for more details.
%%%
%%% You should have received a copy of the GNU General Public License along
%%% with this program; if not, write to the Free Software Foundation, Inc.,
%%% 51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
%%%
%%%----------------------------------------------------------------------

-module(mod_another_push).
-author('holger@zedat.fu-berlin.de').
-protocol({xep, 357, '0.4.1', '17.08', "complete", ""}).

-behaviour(gen_mod).

%% gen_mod callbacks.
-export([start/2, stop/1, reload/3, mod_opt_type/1, mod_options/1, depends/2]).
-export([mod_doc/0]).
%% ejabberd_hooks callbacks.
-export([disco_sm_features/5, c2s_session_pending/1, c2s_copy_session/2,
	 c2s_session_resumed/1, c2s_handle_cast/2, c2s_stanza/3, mam_message/8,
	 offline_message/1, remove_user/2, user_send_packet/1]).

%% gen_iq_handler callback.
-export([process_iq/1]).

%% ejabberd command.
-export([get_commands_spec/0, delete_old_sessions/1]).

%% API (used by mod_another_push_keepalive).
-export([notify/3, notify/5, notify/7, notify/8, is_incoming_chat_msg/1,
	 wakes_device/2, wake_predicate/1]).

%% For IQ callbacks
-export([delete_session/3]).
%% for the tests (test/mod_another_push_tests.erl)
-export([maybe_encrypt_summary/2, encrypted_summary/1, notification_form/4,
	 get_direction/1, pending_counts/1, bump_count/2, reset_counts/1,
	 seed_counts/3, device_key/3, sanitize_registration/2, push_filter/4,
	 forwarded_options/1, grace_clients/4, is_activity/1]).

-include("ejabberd_commands.hrl").
-include("logger.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("translate.hrl").

-define(PUSH_CACHE, fpush_cache).
%% The grace period's table: {LUser, LServer} -> {When, Resource, PushID}.
-define(GRACE_CACHE, fpush_grace).
-define(MAX_ENCRYPTED_PAYLOAD_BYTES, 2048).
%% The registration's mute lists (publish-options, see push_filter/4): the
%% chats muted entirely, optionally until a time, and the rooms where only
%% a mention of our nick may wake the device. Bounded at enable so that a
%% registration stays small: at most this many values per list, each at
%% most a JID's length (3 x 1023 + 2), and at most this many bytes in all.
-define(MUTED_FIELD, <<"fpushMuted">>).
-define(MENTIONS_FIELD, <<"fpushMentionsOnly">>).
-define(MAX_FILTER_ENTRIES, 1000).
-define(MAX_FILTER_VALUE_BYTES, 3071).
-define(MAX_FILTER_FIELD_BYTES, 131072).
-define(NS_REFERENCE, <<"urn:xmpp:reference:0">>).

-type c2s_state() :: ejabberd_c2s:state().
-type fpush_session_id() :: erlang:timestamp().
-type fpush_session() :: {fpush_session_id(), ljid(), binary(), xdata()}.
-type err_reason() :: notfound | db_failure.
-type direction() :: send | recv | undefined.
%% What a stanza wakes the device for: an incoming message with a body or an
%% OMEMO payload, an incoming call (a JMI <propose/>), or nothing at all.
-type wake_reason() :: message | call | skip.
%% count: messages from this message's sender pushed to the device since
%% it last had a live session, this one included; total: from anyone.
%% Both default to 1. now: the time the mute lists are read at (unix
%% seconds; the clock's by default). include_body and notify_on are read
%% and ignored.
-type form_opts() :: #{include_sender := boolean(),
		       count => pos_integer(),
		       total => pos_integer(),
		       now => integer(),
		       include_body => boolean() | binary(),
		       notify_on => messages | all}.
-type device_key() :: {binary(), ljid(), binary()}.
%% What a registration's mute lists say about a message (push_filter/4).
-type filter_verdict() :: push | muted | not_mentioned.

-define(NS_JMI, <<"urn:xmpp:jingle-message:0">>).
-define(NS_OMEMO_LEGACY, <<"eu.siacs.conversations.axolotl">>).
-define(NS_OMEMO_2, <<"urn:xmpp:omemo:2">>).
-define(NS_CHAT_MARKERS, <<"urn:xmpp:chat-markers:0">>).
%% XEP-0490 Message Displayed Synchronization: the PEP node a client
%% publishes its read position to.
-define(NS_MDS, <<"urn:xmpp:mds:displayed:0">>).
%% The sealed summary's own field: what the push is for (message | call).
-define(KIND_FIELD, <<"kind">>).

-callback init(binary(), gen_mod:opts())
	  -> any().
-callback store_session(binary(), binary(), fpush_session_id(), jid(), binary(),
			xdata())
	  -> {ok, fpush_session()} | {error, err_reason()}.
-callback lookup_session(binary(), binary(), jid(), binary())
	  -> {ok, fpush_session()} | {error, err_reason()}.
-callback lookup_session(binary(), binary(), fpush_session_id())
	  -> {ok, fpush_session()} | {error, err_reason()}.
-callback lookup_sessions(binary(), binary(), jid())
	  -> {ok, [fpush_session()]} | {error, err_reason()}.
-callback lookup_sessions(binary(), binary())
	  -> {ok, [fpush_session()]} | {error, err_reason()}.
-callback lookup_sessions(binary())
	  -> {ok, [fpush_session()]} | {error, err_reason()}.
-callback delete_session(binary(), binary(), fpush_session_id())
	  -> ok | {error, err_reason()}.
-callback delete_old_sessions(binary() | global, erlang:timestamp())
	  -> ok | {error, err_reason()}.
-callback use_cache(binary())
	  -> boolean().
%% The message counts (counts, below): cluster-wide, in the same backend.
-callback bump_count(device_key(), binary(), erlang:timestamp())
	  -> {ok, {pos_integer(), pos_integer()}} | {error, err_reason()}.
-callback reset_counts(device_key())
	  -> ok | {error, err_reason()}.
-callback seed_counts(device_key(), [{binary(), pos_integer()}])
	  -> ok | {error, err_reason()}.
-callback delete_old_counts(binary() | global, erlang:timestamp())
	  -> ok | {error, err_reason()}.
-callback cache_nodes(binary())
	  -> [node()].

-optional_callbacks([use_cache/1, cache_nodes/1]).

%%--------------------------------------------------------------------
%% gen_mod callbacks.
%%--------------------------------------------------------------------
-spec start(binary(), gen_mod:opts()) -> {ok, [gen_mod:registration()]}.
start(Host, Opts) ->
    Mod = gen_mod:db_mod(Opts, ?MODULE),
    Mod:init(Host, Opts),
    init_cache(Mod, Host, Opts),
    init_grace(Host, Opts),
    warn_include_body(Opts),
    {ok, [{commands, get_commands_spec()},
          {iq_handler, ejabberd_sm,  ?NS_PUSH_0, process_iq},
          {hook, disco_sm_features, disco_sm_features, 50},
          {hook, c2s_session_pending, c2s_session_pending, 50},
          {hook, c2s_copy_session, c2s_copy_session, 50},
          {hook, c2s_session_resumed, c2s_session_resumed, 50},
          {hook, c2s_handle_cast, c2s_handle_cast, 50},
          {hook, c2s_handle_send, c2s_stanza, 50},
          {hook, store_mam_message, mam_message, 50},
          {hook, offline_message_hook, offline_message, 55},
          {hook, user_send_packet, user_send_packet, 50},
          {hook, remove_user, remove_user, 50}]}.


-spec stop(binary()) -> ok.
stop(Host) ->
    %% the grace table is shared by the hosts: the last one takes it along
    case gen_mod:is_loaded_elsewhere(Host, ?MODULE) of
	true -> ok;
	false -> ets_cache:delete(?GRACE_CACHE)
    end,
    ok.

-spec reload(binary(), gen_mod:opts(), gen_mod:opts()) -> ok.
reload(Host, NewOpts, OldOpts) ->
    NewMod = gen_mod:db_mod(NewOpts, ?MODULE),
    OldMod = gen_mod:db_mod(OldOpts, ?MODULE),
    if NewMod /= OldMod ->
	    NewMod:init(Host, NewOpts);
       true ->
	    ok
    end,
    init_cache(NewMod, Host, NewOpts),
    init_grace(Host, NewOpts),
    warn_include_body(NewOpts),
    ok.

-spec depends(binary(), gen_mod:opts()) -> [{module(), hard | soft}].
depends(_Host, _Opts) ->
    [].

-spec mod_opt_type(atom()) -> econf:validator().
mod_opt_type(notify_on) ->
    econf:enum([messages, all]);
mod_opt_type(include_sender) ->
    econf:bool();
mod_opt_type(include_body) ->
    econf:either(
      econf:bool(),
      econf:binary());
mod_opt_type(grace_period) ->
    econf:non_neg_int();
mod_opt_type(voip_push_modules) ->
    econf:list(econf:binary(), [unique]);
mod_opt_type(shared_push_modules) ->
    econf:list(econf:binary(), [unique]);
mod_opt_type(db_type) ->
    econf:db_type(?MODULE);
mod_opt_type(use_cache) ->
    econf:bool();
mod_opt_type(cache_size) ->
    econf:pos_int(infinity);
mod_opt_type(cache_missed) ->
    econf:bool();
mod_opt_type(cache_life_time) ->
    econf:timeout(second, infinity).

-spec mod_options(binary()) -> [{atom(), any()}].
mod_options(Host) ->
    [{notify_on, all},
     {include_sender, true},
     {include_body, false},
     {grace_period, 120},
     {voip_push_modules, []},
     {shared_push_modules, []},
     {db_type, ejabberd_config:default_db(Host, ?MODULE)},
     {use_cache, ejabberd_option:use_cache(Host)},
     {cache_size, ejabberd_option:cache_size(Host)},
     {cache_missed, ejabberd_option:cache_missed(Host)},
     {cache_life_time, ejabberd_option:cache_life_time(Host)}].

mod_doc() ->
    #{desc =>
          ?T("This module implements the XMPP server's part of "
             "the push notification solution specified in "
             "https://xmpp.org/extensions/xep-0357.html"
             "[XEP-0357: Push Notifications]. It does not generate, "
             "for example, APNS or FCM notifications directly. "
             "Instead, it's designed to work with so-called "
             "\"app servers\" operated by third-party vendors of "
             "mobile apps. Those app servers will usually trigger "
             "notification delivery to the user's mobile device using "
             "platform-dependent backend services such as FCM or APNS."),
      opts =>
          [{notify_on,
            #{value => "messages | all",
              note => "no effect in mod_another_push; kept so configurations "
                      "written for mod_push still load",
              desc =>
                  ?T("Accepted for compatibility and ignored: whatever its "
                     "value, a device is woken only for an incoming message "
                     "with a body text or an OMEMO payload (0.3 or 2), and "
                     "for an incoming call (a XEP-0353 <propose/>). Sent "
                     "carbons and the account's own messages, receipts, chat "
                     "markers and states, a reaction or retraction without a "
                     "body, an OMEMO key transport, error messages, presence "
                     "and IQs wake nothing. 'all' no longer means any stanza, "
                     "and 'messages' does not hold back calls.")}},
           {include_sender,
            #{value => "true | false",
              desc =>
                  ?T("If this option is set to 'true', the sender's bare "
                     "JID (the caller's for a call, the room's for a "
                     "groupchat message) is included in the summary sealed "
                     "to a registration's fpushEncryptionPublicKey. It is "
                     "never sent in the clear: a registration without a key "
                     "gets the message count and the kind only. "
                     "The default value is 'true'.")}},
           {include_body,
            #{value => "true | false | Text",
              note => "no effect in mod_another_push; kept so configurations "
                      "written for mod_push still load",
              desc =>
                  ?T("Accepted for compatibility and ignored: a push never "
                     "carries a message's text, a static text or a body "
                     "field of any kind, sealed or not. A value other than "
                     "'false' is logged once as ignored. The summary "
                     "carries the message count, the kind (message or "
                     "call) and, sealed, the sender.")}},
           {grace_period,
            #{value => "non_neg_integer()",
              desc =>
                  ?T("Seconds during which a message is not pushed to the "
                     "account's other devices after the user was active on "
                     "one of them, as Conversations does: active means "
                     "sending a chat or groupchat message with a body or an "
                     "OMEMO payload, or a XEP-0333 <displayed/> marker, "
                     "or publishing its read position (XEP-0490), "
                     "from any resource. Within the period an incoming "
                     "message wakes only the registration of the session "
                     "that was active last (none, when that session has no "
                     "push registration, e.g. a desktop client); a call "
                     "always rings, and the keepalive's wake-up before a "
                     "session times out goes as before. A message held back "
                     "is not counted in the summary's message-count. The "
                     "activity is kept in memory on the node that served "
                     "the active session and is not shared in a cluster: a "
                     "push sent from another node does not see it. "
                     "'0' disables the grace period. The default value is "
                     "'120'.")}},
           {db_type,
            #{value => "mnesia | sql",
              desc =>
                  ?T("Same as top-level _`default_db`_ option, but applied to this module only.")}},
           {use_cache,
            #{value => "true | false",
              desc =>
                  ?T("Same as top-level _`use_cache`_ option, but applied to this module only.")}},
           {cache_size,
            #{value => "pos_integer() | infinity",
              desc =>
                  ?T("Same as top-level _`cache_size`_ option, but applied to this module only.")}},
           {cache_missed,
            #{value => "true | false",
              desc =>
                  ?T("Same as top-level _`cache_missed`_ option, but applied to this module only.")}},
           {cache_life_time,
            #{value => "timeout()",
              desc =>
                  ?T("Same as top-level _`cache_life_time`_ option, but applied to this module only.")}}]}.

%%--------------------------------------------------------------------
%% ejabberd command callback.
%%--------------------------------------------------------------------
-spec get_commands_spec() -> [ejabberd_commands()].
get_commands_spec() ->
    [#ejabberd_commands{name = delete_old_fpush_sessions, tags = [purge],
			desc = "Remove push sessions older than DAYS",
			module = ?MODULE, function = delete_old_sessions,
			args = [{days, integer}],
			result = {res, rescode}}].

-spec delete_old_sessions(non_neg_integer()) -> ok | any().
delete_old_sessions(Days) ->
    CurrentTime = erlang:system_time(microsecond),
    Diff = Days * 24 * 60 * 60 * 1000000,
    TimeStamp = misc:usec_to_now(CurrentTime - Diff),
    DBTypes = lists:usort(
		lists:map(
		  fun(Host) ->
			  case mod_another_push_opt:db_type(Host) of
			      sql -> {sql, Host};
			      Other -> {Other, global}
			  end
		  end, ejabberd_option:hosts())),
    Results = lists:map(
		fun({DBType, Host}) ->
			Mod = gen_mod:db_mod(DBType, ?MODULE),
			case Mod:delete_old_sessions(Host, TimeStamp) of
			    ok -> Mod:delete_old_counts(Host, TimeStamp);
			    Err -> Err
			end
		end, DBTypes),
    ets_cache:clear(?PUSH_CACHE, ejabberd_cluster:get_nodes()),
    case lists:filter(fun(Res) -> Res /= ok end, Results) of
	[] ->
	    ?INFO_MSG("Deleted push sessions older than ~B days", [Days]),
	    ok;
	[{error, Reason} | _] ->
	    ?ERROR_MSG("Error while deleting old push sessions: ~p", [Reason]),
	    Reason
    end.

%%--------------------------------------------------------------------
%% Service discovery.
%%--------------------------------------------------------------------
-spec disco_sm_features(empty | {result, [binary()]} | {error, stanza_error()},
			jid(), jid(), binary(), binary())
      -> {result, [binary()]} | {error, stanza_error()}.
disco_sm_features(empty, From, To, Node, Lang) ->
    disco_sm_features({result, []}, From, To, Node, Lang);
disco_sm_features({result, OtherFeatures},
		  #jid{luser = U, lserver = S},
		  #jid{luser = U, lserver = S}, <<"">>, _Lang) ->
    {result, [?NS_PUSH_0 | OtherFeatures]};
disco_sm_features(Acc, _From, _To, _Node, _Lang) ->
    Acc.

%%--------------------------------------------------------------------
%% IQ handlers.
%%--------------------------------------------------------------------
-spec process_iq(iq()) -> iq().
process_iq(#iq{type = get, lang = Lang} = IQ) ->
    Txt = ?T("Value 'get' of 'type' attribute is not allowed"),
    xmpp:make_error(IQ, xmpp:err_not_allowed(Txt, Lang));
process_iq(#iq{lang = Lang, sub_els = [#push_enable{node = <<>>}]} = IQ) ->
    Txt = ?T("Enabling push without 'node' attribute is not supported"),
    xmpp:make_error(IQ, xmpp:err_feature_not_implemented(Txt, Lang));
process_iq(#iq{from = #jid{lserver = LServer} = JID,
	       to = #jid{lserver = LServer},
	       lang = Lang,
	       sub_els = [#push_enable{jid = PushJID,
				       node = Node,
				       xdata = XData}]} = IQ) ->
    case enable(JID, PushJID, Node, XData) of
	ok ->
	    xmpp:make_iq_result(IQ);
	{error, db_failure} ->
	    Txt = ?T("Database failure"),
	    xmpp:make_error(IQ, xmpp:err_internal_server_error(Txt, Lang));
	{error, notfound} ->
	    Txt = ?T("User session not found"),
	    xmpp:make_error(IQ, xmpp:err_item_not_found(Txt, Lang))
    end;
process_iq(#iq{from = #jid{lserver = LServer} = JID,
	       to = #jid{lserver = LServer},
	       lang = Lang,
	       sub_els = [#push_disable{jid = PushJID,
					node = Node}]} = IQ) ->
    case disable(JID, PushJID, Node) of
	ok ->
	    xmpp:make_iq_result(IQ);
	{error, db_failure} ->
	    Txt = ?T("Database failure"),
	    xmpp:make_error(IQ, xmpp:err_internal_server_error(Txt, Lang));
	{error, notfound} ->
	    Txt = ?T("Push record not found"),
	    xmpp:make_error(IQ, xmpp:err_item_not_found(Txt, Lang))
    end;
process_iq(IQ) ->
    xmpp:make_error(IQ, xmpp:err_not_allowed()).

-spec enable(jid(), jid(), binary(), xdata()) -> ok | {error, err_reason()}.
enable(#jid{luser = LUser, lserver = LServer, lresource = LResource} = JID,
       PushJID, Node, XData) ->
    case ejabberd_sm:get_session_sid(LUser, LServer, LResource) of
	{ID, PID} ->
	    reset_counts(device_key(LServer, jid:tolower(PushJID), Node)),
	    %% the latest enable's mute lists replace the stored ones
	    XData1 = sanitize_registration(JID, XData),
	    case store_session(LUser, LServer, ID, PushJID, Node, XData1) of
		{ok, _} ->
		    ?INFO_MSG("Enabling push notifications for ~ts",
			      [jid:encode(JID)]),
		    ejabberd_c2s:cast(PID, {push_enable, ID}),
		    ejabberd_sm:set_user_info(LUser, LServer, LResource,
					      push_id, ID);
		{error, _} = Err ->
		    ?ERROR_MSG("Cannot enable push for ~ts: database error",
			       [jid:encode(JID)]),
		    Err
	    end;
	none ->
	    ?WARNING_MSG("Cannot enable push for ~ts: session not found",
			 [jid:encode(JID)]),
	    {error, notfound}
    end.

-spec disable(jid(), jid(), binary() | undefined) -> ok | {error, err_reason()}.
disable(#jid{luser = LUser, lserver = LServer, lresource = LResource} = JID,
       PushJID, Node) ->
    case ejabberd_sm:get_session_pid(LUser, LServer, LResource) of
	PID when is_pid(PID) ->
	    ?INFO_MSG("Disabling push notifications for ~ts",
		      [jid:encode(JID)]),
	    ejabberd_sm:del_user_info(LUser, LServer, LResource, push_id),
	    ejabberd_c2s:cast(PID, push_disable);
	none ->
	    ?WARNING_MSG("Session not found while disabling push for ~ts",
			 [jid:encode(JID)])
    end,
    if Node /= <<>> ->
	   reset_counts(device_key(LServer, jid:tolower(PushJID), Node)),
	   delete_session(LUser, LServer, PushJID, Node);
       true ->
	   delete_sessions(LUser, LServer, PushJID)
    end.

%%--------------------------------------------------------------------
%% Hook callbacks.
%%--------------------------------------------------------------------
-spec c2s_stanza(c2s_state(), xmpp_element() | xmlel(), term()) -> c2s_state().
c2s_stanza(State, #stream_error{}, _SendResult) ->
    State;
c2s_stanza(#{push_enabled := true, mgmt_state := pending} = State,
	   Pkt, _SendResult) ->
    ?DEBUG("Notifying client of stanza", []),
    notify(State, Pkt, get_direction(Pkt)),
    State;
c2s_stanza(State, _Pkt, _SendResult) ->
    State.

-spec mam_message(message() | drop, binary(), binary(), jid(),
		  binary(), chat | groupchat, recv | send, boolean()) -> message().
mam_message(#message{} = Pkt, LUser, LServer, _Peer, _Nick, chat, Dir, _InMucMam) ->
    case lookup_sessions(LUser, LServer) of
	{ok, [_|_] = Clients} ->
	    case drop_online_sessions(LUser, LServer, Clients) of
		[_|_] = Clients1 ->
		    ?DEBUG("Notifying ~ts@~ts of MAM message", [LUser, LServer]),
		    notify(LUser, LServer, Clients1, Pkt, Dir);
		[] ->
		    ok
	    end;
	_ ->
	    ok
    end,
    Pkt;
mam_message(Pkt, _LUser, _LServer, _Peer, _Nick, _Type, _Dir, _InMucMam) ->
    Pkt.

-spec offline_message({any(), message()}) -> {any(), message()}.
offline_message({offlined, #message{meta = #{mam_archived := true}}} = Acc) ->
    Acc; % Push notification was triggered via MAM.
offline_message({offlined,
		 #message{to = #jid{luser = LUser,
				    lserver = LServer}} = Pkt} = Acc) ->
    case lookup_sessions(LUser, LServer) of
	{ok, [_|_] = Clients} ->
	    ?DEBUG("Notifying ~ts@~ts of offline message", [LUser, LServer]),
	    notify(LUser, LServer, Clients, Pkt, recv);
	_ ->
	    ok
    end,
    Acc;
offline_message(Acc) ->
    Acc.

-spec c2s_session_pending(c2s_state()) -> c2s_state().
c2s_session_pending(#{push_enabled := true, mgmt_queue := Queue} = State) ->
    case p1_queue:len(Queue) of
	Len when Len > 0 ->
	    %% Only a queued message or call wakes the device; a queue of
	    %% receipts, markers, presence and the like waits for the
	    %% client's own return (or mod_another_push_keepalive's wake-up).
	    %% A message from a chat the registration muted is not one.
	    Wakes = wake_predicate(State),
	    case mod_stream_mgmt:queue_find(Wakes, Queue) of
		none ->
		    ?DEBUG("No message or call among the unacknowledged "
			   "stanza(s), not notifying", []),
		    State;
		Pkt ->
		    case is_held_session(State, Pkt) of
			false ->
			    ?DEBUG("Notifying client of unacknowledged stanza(s)", []),
			    %% the device counts from here: what the queue holds,
			    %% less the stanza pushed now, which notify/8 counts
			    %% itself; muted messages are not counted
			    seed_session_counts(State,
						[P || P <- queue_stanzas(Queue), Wakes(P)],
						Pkt),
			    notify(State, Pkt, get_direction(Pkt)),
			    State;
			true ->
			    %% the user is active on another device: the queue's
			    %% messages wait (and are not counted), a call rings
			    case mod_stream_mgmt:queue_find(fun is_incoming_call/1, Queue) of
				none ->
				    ?DEBUG("Not notifying client of unacknowledged "
					   "message(s): grace period", []),
				    State;
				Call ->
				    notify(State, Call, get_direction(Call)),
				    State
			    end
		    end
	    end;
	0 ->
	    State
    end;
c2s_session_pending(State) ->
    State.

-spec c2s_copy_session(c2s_state(), c2s_state()) -> c2s_state().
c2s_copy_session(State, #{push_enabled := true,
			  fpush_session_id := ID}) ->
    State#{push_enabled => true,
	   fpush_session_id => ID};
c2s_copy_session(State, _) ->
    State.

-spec c2s_session_resumed(c2s_state()) -> c2s_state().
c2s_session_resumed(#{fpush_session_id := ID,
		      user := U, server := S, resource := R} = State) ->
    ejabberd_sm:set_user_info(U, S, R, push_id, ID),
    %% the device is live again and has what was pushed: count from zero
    case lookup_session(U, S, State) of
	{ok, {_, PushLJID, Node, _}} ->
	    reset_counts(device_key(S, PushLJID, Node));
	_ ->
	    ok
    end,
    State;
c2s_session_resumed(State) ->
    State.

-spec c2s_handle_cast(c2s_state(), any()) -> c2s_state() | {stop, c2s_state()}.
c2s_handle_cast(State, {push_enable, ID}) ->
    {stop, State#{push_enabled => true,
		  fpush_session_id => ID}};
c2s_handle_cast(State, push_disable) ->
    State1 = maps:remove(push_enabled, State),
    State2 = maps:remove(fpush_session_id, State1),
    {stop, State2};
c2s_handle_cast(State, _Msg) ->
    State.

-spec remove_user(binary(), binary()) -> ok | {error, err_reason()}.
remove_user(LUser, LServer) ->
    ?INFO_MSG("Removing any push sessions of ~ts@~ts", [LUser, LServer]),
    Mod = gen_mod:db_mod(LServer, ?MODULE),
    LookupFun = fun() -> Mod:lookup_sessions(LUser, LServer) end,
    delete_sessions(LUser, LServer, LookupFun, Mod).

%% The account's own outgoing stanzas, from any of its resources: a
%% message read or written there, or a XEP-0490 read position published,
%% starts the grace period (grace_period).
-spec user_send_packet({stanza(), c2s_state()}) -> {stanza(), c2s_state()}.
user_send_packet({Pkt,
		  #{jid := #jid{luser = LUser, lserver = LServer,
				lresource = LResource}} = State} = Acc) ->
    case grace_ms(LServer) > 0 andalso is_activity(Pkt) of
	true ->
	    note_activity(LUser, LServer, LResource,
			  maps:get(fpush_session_id, State, undefined));
	false ->
	    ok
    end,
    Acc;
user_send_packet(Acc) ->
    Acc.

%%--------------------------------------------------------------------
%% Generate push notifications.
%%--------------------------------------------------------------------
-spec notify(c2s_state(), xmpp_element() | xmlel() | none, direction()) -> ok.
notify(#{jid := #jid{luser = LUser, lserver = LServer}} = State, Pkt, Dir) ->
    case lookup_session(LUser, LServer, State) of
	{ok, Client} ->
	    notify(LUser, LServer, [Client], Pkt, Dir);
	_Err ->
	    ok
    end.

-spec notify(binary(), binary(), [fpush_session()],
	     xmpp_element() | xmlel() | none, direction()) -> ok.
notify(LUser, LServer, Clients, Pkt, Dir) ->
    case notification_event(Pkt, Dir) of
	skip ->
	    ?DEBUG("Not notifying ~ts@~ts: neither an incoming message nor "
		   "a call", [LUser, LServer]),
	    ok;
	Event ->
	    Routed = route_clients(LServer, Event, Clients),
	    notify(LUser, LServer, hold_for_grace(LUser, LServer, Event, Pkt, Routed),
		   Pkt, Dir, Event)
    end.

-spec notify(binary(), binary(), [fpush_session()],
	     xmpp_element() | xmlel() | none, direction(), normal | voip) -> ok.
notify(LUser, LServer, RoutedClients, Pkt, Dir, Event) ->
    lists:foreach(
      fun({ID, PushLJID, Node, XData}) ->
	      HandleResponse =
	          fun(#iq{type = result}) ->
			  ?DEBUG("~ts accepted notification for ~ts@~ts (~ts)",
				 [jid:encode(PushLJID), LUser, LServer, Node]);
		     (#iq{type = error} = IQ) ->
			  case inspect_error(IQ) of
			      {wait, Reason} ->
				  ?INFO_MSG("~ts rejected notification for "
					    "~ts@~ts (~ts) temporarily: ~ts",
					    [jid:encode(PushLJID), LUser,
					     LServer, Node, Reason]);
			      {Type, Reason} ->
				  spawn(?MODULE, delete_session,
					[LUser, LServer, ID]),
				  ?WARNING_MSG("~ts rejected notification for "
					       "~ts@~ts (~ts), disabling push: ~ts "
					       "(~ts)",
					       [jid:encode(PushLJID), LUser,
						LServer, Node, Reason, Type])
			  end;
		     (timeout) ->
			  ?WARNING_MSG("Timeout sending notification for ~ts@~ts (~ts) "
				       "to ~ts",
				       [LUser, LServer, Node, jid:encode(PushLJID)])
		  end,
	      notify(LServer, PushLJID, Node, XData, Pkt, Dir, Event, HandleResponse)
      end, RoutedClients).

%% The event a stanza is routed as: a call goes to the VoIP and shared
%% registrations, a message to the others. `none` is a wake-up with no
%% stanza behind it (mod_another_push_keepalive's, before the session times out).
-spec notification_event(xmpp_element() | xmlel() | none, direction())
      -> normal | voip | skip.
notification_event(none, _Dir) ->
    normal;
notification_event(Pkt, Dir) ->
    case wake_reason(Pkt, Dir) of
	message -> normal;
	call -> voip;
	skip -> skip
    end.

%% What a stanza, as the session or the archive saw it, wakes the device
%% for. Only something coming in: a sent carbon, a message archived as
%% sent, or the account's own message to itself (a note from another of
%% its devices) wakes nothing. Of what comes in, a XEP-0353 <propose/> is
%% a call and a message with a body or an OMEMO payload is a message;
%% the rest -- receipts, markers, chat states, a reaction or retraction
%% without a body, an OMEMO key transport, a JMI retract or accept, an
%% error -- is nothing to wake for.
-spec wake_reason(xmpp_element() | xmlel(), direction()) -> wake_reason().
wake_reason(#message{} = Pkt0, recv) ->
    case unwrap_message(Pkt0) of
	#message{type = error} ->
	    skip;
	#message{sub_els = Els} = Pkt ->
	    case is_own_message(Pkt) of
		true ->
		    skip;
		false ->
		    case lists:any(fun is_jmi_propose/1, Els) of
			true ->
			    call;
			false ->
			    case has_content(Pkt) of
				false -> skip;
				true -> message
			    end
		    end
	    end;
	_ ->
	    skip
    end;
wake_reason(_Pkt, _Dir) ->
    skip.

-spec is_own_message(message()) -> boolean().
is_own_message(#message{from = #jid{luser = U, lserver = S},
			to = #jid{luser = U, lserver = S}}) ->
    U /= <<>>;
is_own_message(_) ->
    false.

-spec is_jmi_propose(xmpp_element() | xmlel()) -> boolean().
is_jmi_propose(#xmlel{name = <<"propose">>, attrs = Attrs}) ->
    fxml:get_attr_s(<<"xmlns">>, Attrs) =:= ?NS_JMI;
is_jmi_propose(_) ->
    false.

-spec route_clients(binary(), normal | voip, [fpush_session()]) -> [fpush_session()].
route_clients(Host, Event, Clients) ->
    VoipModules = mod_another_push_opt:voip_push_modules(Host),
    SharedModules = mod_another_push_opt:shared_push_modules(Host),
    [Client || Client <- Clients,
		matches_event(Event, push_module(Client), VoipModules, SharedModules)].

-spec matches_event(normal | voip, binary() | undefined, [binary()], [binary()]) -> boolean().
matches_event(voip, Module, VoipModules, SharedModules) ->
    lists:member(Module, VoipModules) orelse lists:member(Module, SharedModules);
matches_event(normal, Module, VoipModules, _SharedModules) ->
    not lists:member(Module, VoipModules).

-spec push_module(fpush_session()) -> binary() | undefined.
push_module({_ID, _PushLJID, _Node, XData}) ->
    xdata_value(<<"pushModule">>, XData).

%% mod_another_push_keepalive's wake_all/1 (wake_on_start): one registration
%% woken with no stanza behind it. A VoIP-only registration is left alone,
%% as notify/5 leaves it for any wake that is not a call: PushKit wants a
%% call reported for every push it delivers.
-spec notify(binary(), ljid(), binary(), xdata(),
	     xmpp_element() | xmlel() | none, direction(),
	     fun((iq() | timeout) -> any())) -> ok.
notify(LServer, PushLJID, Node, XData, Pkt, Dir, HandleResponse) ->
    case notification_event(Pkt, Dir) of
	skip ->
	    ok;
	Event ->
	    case route_clients(LServer, Event, [{undefined, PushLJID, Node, XData}]) of
		[] -> ok;
		[_] -> notify(LServer, PushLJID, Node, XData, Pkt, Dir, Event,
			      HandleResponse)
	    end
    end.

-spec notify(binary(), ljid(), binary(), xdata(),
	     xmpp_element() | xmlel() | none, direction(), normal | voip,
	     fun((iq() | timeout) -> any())) -> ok.
notify(LServer, PushLJID, Node, XData, Pkt0, Dir, Event, HandleResponse) ->
    case Pkt0 =/= none andalso push_filter(XData, Pkt0, Dir, now_seconds()) of
	Verdict when Verdict == muted; Verdict == not_mentioned ->
	    %% the device is not woken, and the message is not counted
	    ?DEBUG("Not notifying ~ts (~ts): ~ts by the registration",
		   [jid:encode(PushLJID), Node, Verdict]),
	    ok;
	_ ->
	    send_notification(LServer, PushLJID, Node, XData, Pkt0, Dir, Event,
			      HandleResponse)
    end.

-spec send_notification(binary(), ljid(), binary(), xdata(),
			xmpp_element() | xmlel() | none, direction(), normal | voip,
			fun((iq() | timeout) -> any())) -> ok.
send_notification(LServer, PushLJID, Node, XData, Pkt0, Dir, _Event, HandleResponse) ->
    Pkt = unwrap_message(Pkt0),
    From = jid:make(LServer),
    Opts0 = #{include_sender => mod_another_push_opt:include_sender(LServer)},
    Opts = case Pkt0 =/= none andalso wake_reason(Pkt0, Dir) of
	       message ->
		   {Count, Total} = bump_count(device_key(LServer, PushLJID, Node),
					       sender_of(Pkt)),
		   Opts0#{count => Count, total => Total};
	       _ ->
		   Opts0
	   end,
    case notification_form(XData, Pkt0, Dir, Opts) of
	skip ->
	    ?DEBUG("Not notifying: neither an incoming message nor a call", []),
	    ok;
	{error, Reason} ->
	    ?WARNING_MSG("Suppressing push with invalid encryption registration: ~ts",
			 [Reason]),
	    ok;
	{ok, Form} ->
	    Item = #ps_item{sub_els = [#push_notification{xdata = Form}]},
	    %% the mute lists stay here: the app server is not told what the
	    %% user muted (and another-fpush refuses more than 5 options)
	    PubSub = #pubsub{publish = #ps_publish{node = Node, items = [Item]},
			     publish_options = forwarded_options(XData)},
	    IQ0 = #iq{type = set,
		      from = From,
		      to = jid:make(PushLJID),
		      id = p1_rand:get_string(),
		      sub_els = [PubSub]},
	    case ejabberd_hooks:run_fold(push_send_notification,
					 LServer, IQ0, [Pkt]) of
	      drop ->
		    ?DEBUG("Notification dropped by hook", []),
		    ok;
		IQ ->
		    ?DEBUG("Sending notification: ~n~ts", [xmpp:pp(IQ)]),
		    ejabberd_router:route_iq(IQ, HandleResponse)
	    end
    end.

%% The form one registration is sent for a stanza: `skip` when the stanza
%% wakes nothing (wake_reason/2), else the summary (make_summary/4) --
%% sealed to the registration's fpushEncryptionPublicKey when it has one --
%% with the `fpushKind=voip` marker in the clear for a call, which is what
%% fpush routes on. `none` is a wake-up without a stanza: no summary, as
%% ever. A message the registration's mute lists hold back (push_filter/4)
%% is `skip` too; a call never is. notify_on and include_body have no say
%% (mod_doc): no form ever carries a message's text.
-spec notification_form(xdata(), xmpp_element() | xmlel() | none, direction(),
			form_opts())
      -> skip | {ok, xdata() | undefined} | {error, binary()}.
notification_form(_Registration, none, _Dir, _Opts) ->
    {ok, undefined};
notification_form(Registration, Pkt0, Dir, Opts) ->
    Filter = push_filter(Registration, Pkt0, Dir,
			 maps:get(now, Opts, now_seconds())),
    case wake_reason(Pkt0, Dir) of
	skip ->
	    skip;
	message when Filter /= push ->
	    skip;
	Reason ->
	    Sealed = xdata_value(<<"fpushEncryptionPublicKey">>, Registration) /= undefined,
	    Summary = make_summary(Reason, unwrap_message(Pkt0), Opts, Sealed),
	    case maybe_encrypt_summary(Registration, Summary) of
		{ok, Summary1} ->
		    {ok, add_event_marker(Summary1, event_of(Reason))};
		{error, _} = Err ->
		    Err
	    end
    end.

-spec event_of(message | call) -> normal | voip.
event_of(call) -> voip;
event_of(message) -> normal.

-spec maybe_encrypt_summary(xdata(), xdata() | undefined) ->
	{ok, xdata() | undefined} | {error, binary()}.
maybe_encrypt_summary(_Registration, undefined) ->
    {ok, undefined};
maybe_encrypt_summary(Registration, Summary) ->
    case xdata_value(<<"fpushEncryptionPublicKey">>, Registration) of
	undefined ->
	    {ok, Summary};
	PublicKey64 ->
	try base64:decode(PublicKey64) of
		PublicKey when byte_size(PublicKey) =:= 32 ->
		    {ok, encrypt_summary(PublicKey, Summary)};
		_ ->
		    {error, <<"fpushEncryptionPublicKey must decode to 32 bytes">>}
	    catch error:badarg ->
		    {error, <<"fpushEncryptionPublicKey is not base64">>}
	    end
    end.

-spec encrypt_summary(binary(), xdata()) -> xdata().
encrypt_summary(PublicKey, #xdata{fields = Fields} = Summary) ->
    Plaintext = fxml:element_to_binary(xmpp:encode(Summary)),
    Envelope = base64:encode(mod_another_push_crypto:seal(PublicKey, Plaintext)),
    case byte_size(Envelope) =< ?MAX_ENCRYPTED_PAYLOAD_BYTES of
	true ->
	    encrypted_summary(Envelope);
	false ->
	    %% only a sender JID of absurd length gets here: drop it
	    ?WARNING_MSG("Encrypted push summary exceeds ~B bytes; sending it "
			 "without the sender", [?MAX_ENCRYPTED_PAYLOAD_BYTES]),
	    Minimal = Summary#xdata{fields = [F || #xdata_field{var = V} = F <- Fields,
						   V /= <<"last-message-sender">>]},
	    MinimalPlaintext = fxml:element_to_binary(xmpp:encode(Minimal)),
	    encrypted_summary(base64:encode(mod_another_push_crypto:seal(
						PublicKey, MinimalPlaintext)))
    end.

-spec xdata_value(binary(), xdata() | undefined) -> binary() | undefined.
xdata_value(Name, #xdata{fields = Fields}) ->
    case lists:keyfind(Name, #xdata_field.var, Fields) of
	#xdata_field{values = [Value | _]} -> Value;
	_ -> undefined
    end;
xdata_value(_Name, _NoForm) ->
    undefined.

-spec encrypted_summary(binary()) -> xdata().
encrypted_summary(Envelope) ->
    #xdata{type = submit,
	   fields = [#xdata_field{type = hidden,
				  var = <<"FORM_TYPE">>,
				  values = [<<"urn:anotherim:fpush:encrypted:1">>]},
		     #xdata_field{var = <<"fpushEncrypted">>, values = [Envelope]}]}.

-spec add_event_marker(xdata() | undefined, normal | voip) -> xdata() | undefined.
add_event_marker(Summary, normal) ->
    Summary;
add_event_marker(undefined, voip) ->
    %% neither sender nor body wanted: the marker alone, which fpush needs
    add_event_marker(#xdata{type = submit, fields = push_summary:encode([])}, voip);
add_event_marker(#xdata{fields = Fields} = Summary, voip) ->
    Summary#xdata{fields = Fields ++ [#xdata_field{var = <<"fpushKind">>,
						       values = [<<"voip">>]}]}.

%%--------------------------------------------------------------------
%% Miscellaneous.
%%--------------------------------------------------------------------
%% Whether a stanza wakes the device: an incoming message or call
%% (wake_reason/2). mod_another_push_keepalive asks it too, and the session queue
%% is searched with it when a session goes pending.
-spec is_incoming_chat_msg(stanza()) -> boolean().
is_incoming_chat_msg(#message{} = Msg) ->
    wake_reason(Msg, get_direction(Msg)) /= skip;
is_incoming_chat_msg(_Stanza) ->
    false.

%% Whether a stanza wakes this session's device: an incoming message or
%% call, and not a message its registration's mute lists hold back. The
%% registration is looked up only for a message or a call.
-spec wakes_device(c2s_state(), stanza()) -> boolean().
wakes_device(State, Pkt) ->
    is_incoming_chat_msg(Pkt) andalso (wake_predicate(State))(Pkt).

%% wakes_device/2 for many stanzas (a session's queue): the registration
%% looked up once.
-spec wake_predicate(c2s_state()) -> fun((stanza()) -> boolean()).
wake_predicate(#{jid := #jid{luser = LUser, lserver = LServer},
		 fpush_session_id := _} = State) ->
    Registration = case lookup_session(LUser, LServer, State) of
		       {ok, {_, _, _, XData}} -> XData;
		       _ -> undefined
		   end,
    Now = now_seconds(),
    fun(Pkt) ->
	    is_incoming_chat_msg(Pkt) andalso
		push_filter(Registration, Pkt, get_direction(Pkt), Now) == push
    end;
wake_predicate(_State) ->
    fun is_incoming_chat_msg/1.

%%--------------------------------------------------------------------
%% Internal functions.
%%--------------------------------------------------------------------
-spec store_session(binary(), binary(), fpush_session_id(), jid(), binary(),
		    xdata()) -> {ok, fpush_session()} | {error, err_reason()}.
store_session(LUser, LServer, ID, PushJID, Node, XData) ->
    Mod = gen_mod:db_mod(LServer, ?MODULE),
    delete_session(LUser, LServer, PushJID, Node),
    case use_cache(Mod, LServer) of
	true ->
	    ets_cache:delete(?PUSH_CACHE, {LUser, LServer},
			     cache_nodes(Mod, LServer)),
	    ets_cache:update(
		?PUSH_CACHE,
		{LUser, LServer, ID}, {ok, {ID, PushJID, Node, XData}},
		fun() ->
			Mod:store_session(LUser, LServer, ID, PushJID, Node,
					  XData)
		end, cache_nodes(Mod, LServer));
	false ->
	    Mod:store_session(LUser, LServer, ID, PushJID, Node, XData)
    end.

-spec lookup_session(binary(), binary(), c2s_state())
      -> {ok, fpush_session()} | error | {error, err_reason()}.
lookup_session(LUser, LServer, #{fpush_session_id := ID}) ->
    Mod = gen_mod:db_mod(LServer, ?MODULE),
    case use_cache(Mod, LServer) of
	true ->
	    ets_cache:lookup(
	      ?PUSH_CACHE, {LUser, LServer, ID},
	      fun() -> Mod:lookup_session(LUser, LServer, ID) end);
	false ->
	    Mod:lookup_session(LUser, LServer, ID)
    end.

-spec lookup_sessions(binary(), binary()) -> {ok, [fpush_session()]} | {error, err_reason()}.
lookup_sessions(LUser, LServer) ->
    Mod = gen_mod:db_mod(LServer, ?MODULE),
    case use_cache(Mod, LServer) of
	true ->
	    ets_cache:lookup(
	      ?PUSH_CACHE, {LUser, LServer},
	      fun() -> Mod:lookup_sessions(LUser, LServer) end);
	false ->
	    Mod:lookup_sessions(LUser, LServer)
    end.

-spec delete_session(binary(), binary(), fpush_session_id())
      -> ok | {error, db_failure}.
delete_session(LUser, LServer, ID) ->
    Mod = gen_mod:db_mod(LServer, ?MODULE),
    %% the registration goes, and its counts with it
    case Mod:lookup_session(LUser, LServer, ID) of
	{ok, {_, PushLJID, Node, _}} ->
	    reset_counts(device_key(LServer, PushLJID, Node));
	_ ->
	    ok
    end,
    case Mod:delete_session(LUser, LServer, ID) of
	ok ->
	    case use_cache(Mod, LServer) of
		true ->
		    ets_cache:delete(?PUSH_CACHE, {LUser, LServer},
				     cache_nodes(Mod, LServer)),
		    ets_cache:delete(?PUSH_CACHE, {LUser, LServer, ID},
				     cache_nodes(Mod, LServer));
		false ->
		    ok
	    end;
	{error, _} = Err ->
	    Err
    end.

-spec delete_session(binary(), binary(), jid(), binary()) -> ok | {error, err_reason()}.
delete_session(LUser, LServer, PushJID, Node) ->
    Mod = gen_mod:db_mod(LServer, ?MODULE),
    LookupFun = fun() ->
			case Mod:lookup_sessions(LUser, LServer, PushJID) of
			    {ok, Sessions} ->
				{ok, [Session || {_, _, N, _} = Session <- Sessions,
						 N == Node]};
			    {error, _} = Err ->
				Err
			end
		end,
    delete_sessions(LUser, LServer, LookupFun, Mod).

-spec delete_sessions(binary(), binary(), jid()) -> ok | {error, err_reason()}.
delete_sessions(LUser, LServer, PushJID) ->
    Mod = gen_mod:db_mod(LServer, ?MODULE),
    LookupFun = fun() -> Mod:lookup_sessions(LUser, LServer, PushJID) end,
    delete_sessions(LUser, LServer, LookupFun, Mod).

-spec delete_sessions(binary(), binary(), fun(() -> any()), module())
      -> ok | {error, err_reason()}.
delete_sessions(LUser, LServer, LookupFun, Mod) ->
    case LookupFun() of
	{ok, []} ->
	    {error, notfound};
	{ok, Clients} ->
	    case use_cache(Mod, LServer) of
		true ->
		    ets_cache:delete(?PUSH_CACHE, {LUser, LServer},
				     cache_nodes(Mod, LServer));
		false ->
		    ok
	    end,
	    lists:foreach(
	      fun({ID, PushLJID, Node, _}) ->
		      reset_counts(device_key(LServer, PushLJID, Node)),
		      ok = Mod:delete_session(LUser, LServer, ID),
		      case use_cache(Mod, LServer) of
			  true ->
			      ets_cache:delete(?PUSH_CACHE,
					       {LUser, LServer, ID},
					       cache_nodes(Mod, LServer));
			  false ->
			      ok
		      end
	      end, Clients);
	{error, _} = Err ->
	    Err
    end.

-spec drop_online_sessions(binary(), binary(), [fpush_session()])
      -> [fpush_session()].
drop_online_sessions(LUser, LServer, Clients) ->
    OnlineIDs = lists:filtermap(
		  fun({_, Info}) ->
			  case proplists:get_value(push_id, Info) of
			      OnlineID = {_, _, _} ->
				  {true, OnlineID};
			      undefined ->
				  false
			  end
		  end, ejabberd_sm:get_user_info(LUser, LServer)),
    [Client || {ID, _, _, _} = Client <- Clients,
	       not lists:member(ID, OnlineIDs)].

%% The summary of a message or call wake_reason/2 let through. Never a
%% body: no text of the message, no static text, whatever include_body
%% says. What it carries:
%%
%%   sealed (the registration has a key)   unsealed (no key)
%%   message-count: from this sender       message-count: from anyone
%%   last-message-sender (include_sender)  --
%%   kind: message | call                  kind: message | call
%%
%% A call has no message-count. The sender goes only where the device's
%% own key hides it: in the clear it would reach the app server and, past
%% it, Google's, Apple's or a browser vendor's push service.
-spec make_summary(message | call, message(), form_opts(), boolean()) -> xdata().
make_summary(Reason, #message{from = From0}, Opts, Sealed) ->
    Count = case {Reason, Sealed} of
		{call, _} -> [];
		{message, true} -> [{'message-count', maps:get(count, Opts, 1)}];
		{message, false} -> [{'message-count', maps:get(total, Opts,
								 maps:get(count, Opts, 1))}]
	    end,
    Sender = case Sealed andalso maps:get(include_sender, Opts, true) of
		 true -> [{'last-message-sender', jid:remove_resource(From0)}];
		 false -> []
	     end,
    Kind = #xdata_field{var = ?KIND_FIELD, values = [atom_to_binary(Reason)]},
    #xdata{type = submit, fields = push_summary:encode(Count ++ Sender) ++ [Kind]}.

%%--------------------------------------------------------------------
%% Message counts per device and sender.
%%--------------------------------------------------------------------
%% A device (one registration: the server, the app server's JID and the
%% node) counts the messages pushed to it from each sender since it last
%% had a live session: a session going pending seeds the counts from its
%% unacked queue, every message push adds one, and an enable, a disable, a
%% resumed session (the device is back and has them) or the registration's
%% removal starts over. The counts are kept by the module's backend
%% (db_type), cluster-wide: Mnesia in RAM on every node, or the SQL table
%% fpush_count; delete_old_fpush_sessions expires them with the sessions.
-spec device_key(binary(), ljid(), binary()) -> device_key().
device_key(LServer, PushLJID, Node) ->
    {LServer, PushLJID, Node}.

%% One more message from Sender: {from Sender, from anyone}. A backend
%% that fails counts this one alone rather than holding the push.
-spec bump_count(device_key(), binary()) -> {pos_integer(), pos_integer()}.
bump_count({LServer, _, _} = Device, Sender) ->
    case catch (gen_mod:db_mod(LServer, ?MODULE)):bump_count(Device, Sender,
							      erlang:timestamp()) of
	{ok, {Count, Total}} ->
	    {Count, max(Count, Total)};
	Err ->
	    ?WARNING_MSG("Cannot count a push: ~p", [Err]),
	    {1, 1}
    end.

-spec reset_counts(device_key()) -> ok.
reset_counts({LServer, _, _} = Device) ->
    catch (gen_mod:db_mod(LServer, ?MODULE)):reset_counts(Device),
    ok.

%% The device's counts start over from the senders' counts given, less
%% one for the stanza about to be pushed (notify/8 counts that one).
-spec seed_counts(device_key(), [{binary(), pos_integer()}], stanza() | none) -> ok.
seed_counts({LServer, _, _} = Device, Counts, Pushed) ->
    Less = case Pushed of
	       #message{} -> sender_of(unwrap_message(Pushed));
	       _ -> undefined
	   end,
    Counts1 = [{Sender, N} || {Sender, N0} <- Counts,
			      N <- [case Sender of Less -> N0 - 1; _ -> N0 end],
			      N > 0],
    catch (gen_mod:db_mod(LServer, ?MODULE)):seed_counts(Device, Counts1),
    ok.

%% The incoming messages among Stanzas (a session's queue), by sender, in
%% the order each sender first appears. A call is not a message.
-spec pending_counts([stanza()]) -> [{binary(), pos_integer()}].
pending_counts(Stanzas) ->
    lists:foldl(
      fun(#message{} = Pkt, Acc) ->
	      case wake_reason(Pkt, get_direction(Pkt)) of
		  message ->
		      Sender = sender_of(unwrap_message(Pkt)),
		      case lists:keyfind(Sender, 1, Acc) of
			  {_, N} -> lists:keyreplace(Sender, 1, Acc, {Sender, N + 1});
			  false -> Acc ++ [{Sender, 1}]
		      end;
		  _ ->
		      Acc
	      end;
	 (_, Acc) ->
	      Acc
      end, [], Stanzas).

-spec seed_session_counts(c2s_state(), [stanza()], stanza()) -> ok.
seed_session_counts(#{jid := #jid{luser = LUser, lserver = LServer}} = State,
		    Stanzas, Pushed) ->
    case lookup_session(LUser, LServer, State) of
	{ok, {_, PushLJID, Node, _}} ->
	    seed_counts(device_key(LServer, PushLJID, Node),
			pending_counts(Stanzas), Pushed);
	_ ->
	    ok
    end.

-spec queue_stanzas(p1_queue:queue()) -> [stanza()].
queue_stanzas(Queue) ->
    [Pkt || {_, _, Pkt} <- p1_queue:to_list(Queue)].

-spec sender_of(message()) -> binary().
sender_of(#message{from = #jid{} = From}) ->
    jid:encode(jid:remove_resource(From));
sender_of(_) ->
    <<>>.

%% include_body is ignored; say so once per node when it is set.
-spec warn_include_body(gen_mod:opts()) -> ok.
warn_include_body(Opts) ->
    case mod_another_push_opt:include_body(Opts) of
	false ->
	    ok;
	Value ->
	    case persistent_term:get({?MODULE, include_body_warned}, false) of
		true ->
		    ok;
		false ->
		    persistent_term:put({?MODULE, include_body_warned}, true),
		    ?WARNING_MSG("mod_another_push: include_body (~p) is ignored: "
				 "a push never carries a message's text or any "
				 "body; remove the option", [Value])
	    end
    end.

-spec unwrap_message(Stanza) -> Stanza when Stanza :: stanza() | none.
unwrap_message(#message{meta = #{carbon_copy := true}} = Msg) ->
    misc:unwrap_carbon(Msg);
unwrap_message(#message{type = normal} = Msg) ->
    case misc:unwrap_mucsub_message(Msg) of
	#message{} = InnerMsg ->
	    InnerMsg;
	false ->
	    Msg
    end;
unwrap_message(Stanza) ->
    Stanza.

%% A carbon comes from the account's bare JID either way: it is the
%% <sent/> or <received/> inside that says which way the message went
%% (the check of from and to alone took a received carbon for a sent one).
-spec get_direction(stanza()) -> direction().
get_direction(#message{meta = #{carbon_copy := true}} = Msg) ->
    case xmpp:has_subtag(Msg, #carbons_received{forwarded = #forwarded{}}) of
	true -> recv;
	false -> send
    end;
get_direction(#message{}) ->
    recv;
get_direction(_Stanza) ->
    undefined.

%% Whether a message has something to read: a body text or an OMEMO
%% payload. Only asked, never quoted: no push carries it.
-spec has_content(message()) -> boolean().
has_content(#message{body = Body} = Msg) ->
    byte_size(xmpp:get_text(Body)) > 0 orelse body_is_encrypted(Msg).

%% An OMEMO message, 0.3 (eu.siacs.conversations.axolotl) or 2
%% (urn:xmpp:omemo:2): an <encrypted/> with a <payload/>. One without is a
%% key transport (a session's first key, a heartbeat), not a message.
-spec body_is_encrypted(message()) -> boolean().
body_is_encrypted(#message{sub_els = MsgEls}) ->
    lists:any(
      fun(#xmlel{name = <<"encrypted">>, attrs = Attrs, children = EncEls}) ->
	      lists:member(fxml:get_attr_s(<<"xmlns">>, Attrs),
			   [?NS_OMEMO_LEGACY, ?NS_OMEMO_2])
		  andalso lists:keymember(<<"payload">>, #xmlel.name, EncEls);
	 (_) ->
	      false
      end, MsgEls).

-spec inspect_error(iq()) -> {atom(), binary()}.
inspect_error(IQ) ->
    case xmpp:get_error(IQ) of
	#stanza_error{type = Type} = Err ->
	    {Type, xmpp:format_stanza_error(Err)};
	undefined ->
	    {undefined, <<"unrecognized error">>}
    end.

%%--------------------------------------------------------------------
%% Mute lists.
%%--------------------------------------------------------------------
%% A registration's publish-options may carry two lists, re-sent by the
%% client with every change (an enable replaces the registration):
%%
%%   fpushMuted         "<bare-jid>" or "<bare-jid> <unix-until-seconds>":
%%                      a chat (contact or room) muted entirely, for good
%%                      or until then
%%   fpushMentionsOnly  "<room-bare-jid> <our-nick>": a room where only a
%%                      groupchat message mentioning the nick wakes
%%
%% Without them a registration pushes as it always did. A call is never
%% held back. Nothing of a message's text is logged.

-spec now_seconds() -> integer().
now_seconds() ->
    erlang:system_time(second).

%% The registration as stored at enable: the two lists cut down to their
%% valid values in normal form (a bare JID lower-cased, its domain as an
%% A-label; an until as a plain integer; a nick resourceprep'd), at most
%% ?MAX_FILTER_ENTRIES values of at most ?MAX_FILTER_VALUE_BYTES each and
%% ?MAX_FILTER_FIELD_BYTES in all per list. Malformed values and the ones
%% over the limits are dropped, and only their number is logged. A list
%% given in more than one field is one list; one with no valid value is
%% not stored at all.
-spec sanitize_registration(jid() | undefined, xdata() | undefined) -> xdata() | undefined.
sanitize_registration(_JID, undefined) ->
    undefined;
sanitize_registration(JID, #xdata{fields = Fields} = XData) ->
    Others = [F || #xdata_field{var = V} = F <- Fields,
		   V /= ?MUTED_FIELD, V /= ?MENTIONS_FIELD],
    Lists = lists:flatmap(
	      fun({Var, Parse}) ->
		      case [F || #xdata_field{var = V} = F <- Fields, V == Var] of
			  [] ->
			      [];
			  Given ->
			      Values = lists:append([Vs || #xdata_field{values = Vs} <- Given]),
			      {Kept, Dropped} = sanitize_values(Values, Parse),
			      if Dropped > 0 ->
				      ?DEBUG("Dropped ~B malformed or excess ~ts value(s) "
					     "in the push registration of ~ts",
					     [Dropped, Var, jid_text(JID)]);
				 true ->
				      ok
			      end,
			      [#xdata_field{var = Var, type = 'list-multi', values = Kept}
			       || Kept /= []]
		      end
	      end, [{?MUTED_FIELD, fun parse_muted/1},
		    {?MENTIONS_FIELD, fun parse_mentions_only/1}]),
    XData#xdata{fields = Others ++ Lists}.

-spec jid_text(jid() | undefined) -> binary().
jid_text(#jid{} = JID) -> jid:encode(JID);
jid_text(_) -> <<"?">>.

-spec sanitize_values([binary()], fun((binary()) -> {ok, binary()} | error))
      -> {[binary()], non_neg_integer()}.
sanitize_values(Values, Parse) ->
    {Kept, _N, _Bytes, Dropped} =
	lists:foldl(
	  fun(Value, {Acc, N, Bytes, Dropped}) ->
		  case N < ?MAX_FILTER_ENTRIES
		      andalso is_binary(Value)
		      andalso byte_size(Value) =< ?MAX_FILTER_VALUE_BYTES
		      andalso Parse(Value) of
		      {ok, V} when Bytes + byte_size(V) =< ?MAX_FILTER_FIELD_BYTES ->
			  {[V | Acc], N + 1, Bytes + byte_size(V), Dropped};
		      _ ->
			  {Acc, N, Bytes, Dropped + 1}
		  end
	  end, {[], 0, 0, 0}, Values),
    {lists:reverse(Kept), Dropped}.

%% "<bare-jid>" or "<bare-jid> <until>", the until unix seconds.
-spec parse_muted(binary()) -> {ok, binary()} | error.
parse_muted(Value) ->
    case string:lexemes(Value, " ") of
	[J] ->
	    bare_key(J);
	[J, Until] ->
	    case {bare_key(J), parse_until(Until)} of
		{{ok, Key}, {ok, U}} -> {ok, <<Key/binary, " ", (integer_to_binary(U))/binary>>};
		_ -> error
	    end;
	_ ->
	    error
    end.

-spec parse_until(binary()) -> {ok, non_neg_integer()} | error.
parse_until(Until) when byte_size(Until) > 0, byte_size(Until) =< 20 ->
    case lists:all(fun(C) -> C >= $0 andalso C =< $9 end, binary_to_list(Until)) of
	true -> {ok, binary_to_integer(Until)};
	false -> error
    end;
parse_until(_) ->
    error.

%% "<room-bare-jid> <our-nick>"; the nick, which may hold spaces, is all
%% after the first space.
-spec parse_mentions_only(binary()) -> {ok, binary()} | error.
parse_mentions_only(Value) ->
    case binary:split(Value, <<" ">>) of
	[Room, Nick0] when Nick0 /= <<>> ->
	    case {bare_key(Room), catch jid:resourceprep(Nick0)} of
		{{ok, Key}, Nick} when is_binary(Nick), Nick /= <<>> ->
		    {ok, <<Key/binary, " ", Nick/binary>>};
		_ ->
		    error
	    end;
	_ ->
	    error
    end.

%% A bare JID in the form the lists keep and a sender is compared in:
%% stringprep'd (lower case), the domain as an A-label, so that a contact
%% at münchen.de and one at xn--mnchen-3ya.de are one. A full JID is not
%% a bare one.
-spec bare_key(binary()) -> {ok, binary()} | error.
bare_key(J) ->
    case binary:match(J, <<"/">>) of
	nomatch ->
	    {U, S} = case binary:split(J, <<"@">>) of
			 [S0] -> {<<>>, S0};
			 [U0, S0] -> {U0, S0}
		     end,
	    case U /= <<>> orelse binary:match(J, <<"@">>) == nomatch of
		true ->
		    try jid:make(U, S, <<>>) of
			#jid{luser = LU, lserver = LS} when LS /= <<>> ->
			    case binary:match(LS, <<"@">>) of
				nomatch -> {ok, jid:encode({LU, ascii_domain(LS), <<>>})};
				_ -> error
			    end;
			_ ->
			    error
		    catch _:_ ->
			    error
		    end;
		false ->
		    error
	    end;
	_ ->
	    error
    end.

-spec sender_key(jid()) -> binary().
sender_key(#jid{luser = LU, lserver = LS}) ->
    jid:encode({LU, ascii_domain(LS), <<>>}).

%% A domain with non-ASCII labels as its A-label form (IDNA); as it is
%% when that fails or it is ASCII already.
-spec ascii_domain(binary()) -> binary().
ascii_domain(Domain) ->
    case lists:all(fun(C) -> C < 128 end, binary_to_list(Domain)) of
	true ->
	    Domain;
	false ->
	    try list_to_binary(idna:to_ascii(unicode:characters_to_list(Domain)))
	    catch _:_ -> Domain
	    end
    end.

%% What the registration's lists say about a stanza: `push` for anything
%% that is not an incoming message (a call above all), and for a message
%% from a chat neither list names; `muted` for a message from a chat in
%% fpushMuted with no until or one still ahead (the room's bare JID for a
%% groupchat message, the contact's for a 1:1, after unwrapping a carbon
%% or a MucSub event); `not_mentioned` for a groupchat message from a room
%% in fpushMentionsOnly that does not mention the nick. A room's private
%% message (a chat from room@service/nick carrying the muc#user <x/> the
%% room adds) is its own chat, as the client keeps it: a muted room's
%% private messages and a mentions-only room's push. A message whose text
%% the server cannot read (OMEMO, OpenPGP) in a mentions-only room is held
%% unless a XEP-0372 reference in the clear names us: the client would
%% alert on far fewer of them than all, and what is held is not lost, only
%% fetched at the device's next wake (another push, the keepalive's, the
%% user's own). Expired and malformed entries count for nothing.
-spec push_filter(xdata() | undefined, xmpp_element() | xmlel() | none,
		  direction(), integer()) -> filter_verdict().
push_filter(#xdata{} = Registration, #message{} = Pkt0, Dir, Now) ->
    case xdata_values(?MUTED_FIELD, Registration) ++
	 xdata_values(?MENTIONS_FIELD, Registration) of
	[] ->
	    push;
	_ ->
	    case wake_reason(Pkt0, Dir) of
		message ->
		    message_filter(Registration, unwrap_message(Pkt0), Now);
		_ ->
		    push
	    end
    end;
push_filter(_Registration, _Pkt, _Dir, _Now) ->
    push.

-spec message_filter(xdata(), message(), integer()) -> filter_verdict().
message_filter(Registration, #message{from = #jid{} = From, type = Type} = Msg, Now) ->
    Key = sender_key(From),
    case not is_muc_private(Msg)
	andalso is_muted(Key, xdata_values(?MUTED_FIELD, Registration), Now) of
	true ->
	    muted;
	false when Type == groupchat ->
	    case room_nicks(Key, xdata_values(?MENTIONS_FIELD, Registration)) of
		[] ->
		    push;
		Nicks ->
		    %% our own message's echo (from our nick) is no mention
		    case not lists:member(From#jid.lresource, Nicks)
			andalso mentions(Msg, Key, Nicks) of
			true -> push;
			false -> not_mentioned
		    end
	    end;
	false ->
	    push
    end;
message_filter(_Registration, _Msg, _Now) ->
    push.

-spec is_muted(binary(), [binary()], integer()) -> boolean().
is_muted(Key, Values, Now) ->
    lists:any(
      fun(Value) ->
	      case binary:split(Value, <<" ">>) of
		  [Key] ->
		      true;
		  [Key, Until] ->
		      case parse_until(Until) of
			  {ok, U} -> U > Now;
			  error -> false
		      end;
		  _ ->
		      false
	      end
      end, Values).

-spec room_nicks(binary(), [binary()]) -> [binary()].
room_nicks(Key, Values) ->
    [Nick || Value <- Values,
	     [K, Nick] <- [binary:split(Value, <<" ">>)],
	     K == Key, Nick /= <<>>].

-spec xdata_values(binary(), xdata()) -> [binary()].
xdata_values(Name, #xdata{fields = Fields}) ->
    lists:append([Vs || #xdata_field{var = V, values = Vs} <- Fields, V == Name]).

%% A body the server cannot read: OMEMO (any version), OpenPGP (XEP-0373
%% or XEP-0027). Its fallback <body/>, if any, says nothing.
-spec has_unreadable_body(message()) -> boolean().
has_unreadable_body(#message{sub_els = Els}) ->
    lists:any(
      fun(#xmlel{name = <<"encrypted">>}) -> true;
	 (#xmlel{name = <<"openpgp">>, attrs = Attrs}) ->
	      fxml:get_attr_s(<<"xmlns">>, Attrs) == <<"urn:xmpp:openpgp:0">>;
	 (#xmlel{name = <<"x">>, attrs = Attrs}) ->
	      fxml:get_attr_s(<<"xmlns">>, Attrs) == <<"jabber:x:encrypted">>;
	 (_) -> false
      end, Els).

%% A room's private message: not a groupchat, from an occupant
%% (room@service/nick), with the muc#user <x/> the room adds to it.
-spec is_muc_private(message()) -> boolean().
is_muc_private(#message{type = groupchat}) ->
    false;
is_muc_private(#message{from = #jid{lresource = R}}) when R == <<>> ->
    false;
is_muc_private(#message{sub_els = Els}) ->
    lists:any(
      fun(#muc_user{}) -> true;
	 (#xmlel{name = <<"x">>, attrs = Attrs}) ->
	      fxml:get_attr_s(<<"xmlns">>, Attrs) == ?NS_MUC_USER;
	 (_) -> false
      end, Els).

%% Whether a groupchat message mentions one of the nicks: in a body, the
%% nick (any case) not inside a word, i.e. neither preceded nor followed
%% by a letter, a digit or '_' ("@ann:", "ann, hi", "hi ann" but not
%% "annabel"); or a XEP-0372 mention reference whose uri is room/nick or
%% xmpp:room/nick, or the account's own bare JID (as the client counts
%% it). The body of an encrypted message is its fallback text, not what
%% was said: only its references are read. Only asked: nothing of the
%% text leaves this function.
-spec mentions(message(), binary(), [binary()]) -> boolean().
mentions(#message{body = Body, sub_els = Els, to = To} = Msg, Room, Nicks) ->
    Texts = case has_unreadable_body(Msg) of
		true -> [];
		false -> [Data || #text{data = Data} <- Body, Data /= <<>>]
	    end,
    Account = case To of
		  #jid{luser = LU} when LU /= <<>> -> [sender_key(To)];
		  _ -> []
	      end,
    lists:any(
      fun(Nick) ->
	      lists:any(fun(Text) -> text_mentions(Text, Nick) end, Texts)
		  orelse lists:any(fun(El) -> reference_mentions(El, Room, Nick) end, Els)
      end, Nicks)
	orelse lists:any(fun(El) -> reference_names_account(El, Account) end, Els).

-spec reference_names_account(xmpp_element() | xmlel(), [binary()]) -> boolean().
reference_names_account(_El, []) ->
    false;
reference_names_account(#xmlel{name = <<"reference">>, attrs = Attrs}, [Account]) ->
    case {fxml:get_attr_s(<<"xmlns">>, Attrs), fxml:get_attr_s(<<"type">>, Attrs),
	  fxml:get_attr_s(<<"uri">>, Attrs)} of
	{?NS_REFERENCE, <<"mention">>, <<"xmpp:", A/binary>>} ->
	    [Address | _] = binary:split(A, <<"?">>),
	    Decoded = case catch uri_string:percent_decode(Address) of
			  D when is_binary(D) -> D;
			  _ -> Address
		      end,
	    bare_key(Decoded) == {ok, Account};
	_ ->
	    false
    end;
reference_names_account(_El, _Account) ->
    false.

-spec text_mentions(binary(), binary()) -> boolean().
text_mentions(Text, Nick) ->
    try
	Pattern = <<"(?<![\\p{L}\\p{N}_])", (re_escape(Nick))/binary,
		    "(?![\\p{L}\\p{N}_])">>,
	re:run(Text, Pattern, [unicode, ucp, caseless, {capture, none}])
    of
	match -> true;
	nomatch -> false
    catch _:_ ->
	    %% not UTF-8: the client reads it, as an encrypted one
	    true
    end.

%% A nick as a literal in a pattern: each ASCII character that is not a
%% letter or a digit escaped; what is not ASCII stands for itself.
-spec re_escape(binary()) -> binary().
re_escape(Nick) ->
    << <<(if C < 128, not (C >= $a andalso C =< $z), not (C >= $A andalso C =< $Z),
	     not (C >= $0 andalso C =< $9) -> <<$\\, C>>;
	     true -> <<C/utf8>>
	  end)/binary>> || <<C/utf8>> <= Nick >>.

-spec reference_mentions(xmpp_element() | xmlel(), binary(), binary()) -> boolean().
reference_mentions(#xmlel{name = <<"reference">>, attrs = Attrs}, Room, Nick) ->
    case {fxml:get_attr_s(<<"xmlns">>, Attrs), fxml:get_attr_s(<<"type">>, Attrs),
	  fxml:get_attr_s(<<"uri">>, Attrs)} of
	{?NS_REFERENCE, <<"mention">>, Uri} when Uri /= <<>> ->
	    uri_names(Uri, Room, Nick);
	_ ->
	    false
    end;
reference_mentions(_El, _Room, _Nick) ->
    false.

%% room@service/nick or xmpp:room@service/nick (an XMPP URI, percent-encoded
%% or not, any ?query dropped).
-spec uri_names(binary(), binary(), binary()) -> boolean().
uri_names(Uri, Room, Nick) ->
    Address0 = case Uri of
		   <<"xmpp:", A/binary>> -> A;
		   _ -> Uri
	       end,
    [Address | _] = binary:split(Address0, <<"?">>),
    Decoded = case catch uri_string:percent_decode(Address) of
		  D when is_binary(D) -> [D];
		  _ -> []
	      end,
    lists:any(
      fun(A) ->
	      case binary:split(A, <<"/">>) of
		  [Bare, Res] when Res /= <<>> ->
		      bare_key(Bare) == {ok, Room} andalso
			  (Res == Nick orelse (catch jid:resourceprep(Res)) == Nick);
		  _ ->
		      false
	      end
      end, lists:usort([Address | Decoded])).

%% The publish-options the app server is sent: the registration's, less
%% the mute lists, which are the server's business only.
-spec forwarded_options(xdata() | undefined) -> xdata() | undefined.
forwarded_options(#xdata{fields = Fields} = XData) ->
    XData#xdata{fields = [F || #xdata_field{var = V} = F <- Fields,
			       V /= ?MUTED_FIELD, V /= ?MENTIONS_FIELD]};
forwarded_options(Other) ->
    Other.

%%--------------------------------------------------------------------
%% The grace period.
%%--------------------------------------------------------------------
%% While the user is busy on one device, the others are not woken for
%% messages, as Conversations does: an outgoing chat or groupchat message
%% with something to read, or a XEP-0333 <displayed/> marker, sent by any
%% of the account's resources, is noted (when, which resource, its push
%% registration's ID if it has one), and for grace_period seconds after it
%% a message push goes only to the registration of that session. A call
%% (voip) is never held, nor the keepalive's wake-up (no stanza). The
%% table is an ets_cache, so ejabberd's own process owns it, and is kept
%% on each node apart: in a cluster, a push from another node than the
%% active session's does not see the activity.
-spec init_grace(binary(), gen_mod:opts()) -> ok.
init_grace(Host, Opts) ->
    %% the hosts share the table: entries live as long as the longest
    %% period wants them (is_held/4 checks each host's own)
    Others = [grace_ms(H) || H <- ejabberd_option:hosts(), H /= Host,
			     gen_mod:is_loaded(H, ?MODULE)],
    LifeTime = lists:max([1000, mod_another_push_opt:grace_period(Opts) * 1000 | Others]),
    ets_cache:new(?GRACE_CACHE, [{max_size, infinity}, {life_time, LifeTime},
				 {cache_missed, false}]),
    ok.

-spec grace_ms(binary()) -> non_neg_integer().
grace_ms(LServer) ->
    try mod_another_push_opt:grace_period(LServer) * 1000
    catch _:_ -> 0
    end.

-spec now_ms() -> integer().
now_ms() ->
    erlang:monotonic_time(millisecond).

%% What starts the grace period: the user wrote or read a message there,
%% or published the read position (XEP-0490) from there.
-spec is_activity(stanza()) -> boolean().
is_activity(#message{type = Type} = Pkt) when Type == chat; Type == groupchat ->
    has_content(Pkt) orelse is_displayed_marker(Pkt);
is_activity(#iq{type = set} = IQ) ->
    is_mds_publish(IQ);
is_activity(_) ->
    false.

%% An IQ set publishing to the XEP-0490 node, decoded or (as the c2s
%% hands it over) its <pubsub/> still an xmlel.
-spec is_mds_publish(iq()) -> boolean().
is_mds_publish(#iq{sub_els = [#pubsub{publish = #ps_publish{node = ?NS_MDS}}]}) ->
    true;
is_mds_publish(#iq{sub_els = [#xmlel{name = <<"pubsub">>, attrs = Attrs,
				     children = Children}]}) ->
    fxml:get_attr_s(<<"xmlns">>, Attrs) =:= ?NS_PUBSUB andalso
	lists:any(fun(#xmlel{name = <<"publish">>} = P) ->
			  fxml:get_tag_attr_s(<<"node">>, P) =:= ?NS_MDS;
		     (_) ->
			  false
		  end, Children);
is_mds_publish(_) ->
    false.

-spec is_displayed_marker(message()) -> boolean().
is_displayed_marker(#message{sub_els = Els}) ->
    lists:any(fun(#xmlel{name = <<"displayed">>, attrs = Attrs}) ->
		      fxml:get_attr_s(<<"xmlns">>, Attrs) =:= ?NS_CHAT_MARKERS;
		 (_) ->
		      false
	      end, Els).

-spec note_activity(binary(), binary(), binary(), fpush_session_id() | undefined) -> ok.
note_activity(LUser, LServer, LResource, PushID) ->
    %% update/4, not insert/3: ets_cache's insert keeps an entry that is
    %% already there, and the last activity is the one that counts
    catch ets_cache:update(?GRACE_CACHE, {LUser, LServer},
			   {ok, {now_ms(), LResource, PushID}}, fun() -> ok end),
    ok.

%% Whether a message push to the registration ID is held at Now: the
%% account was active within its host's grace_period on a session other
%% than the one that registered ID. {held, Resource}: held, the active
%% session's resource.
-spec is_held(binary(), binary(), fpush_session_id() | undefined, integer())
      -> false | {held, binary()}.
is_held(LUser, LServer, ID, Now) ->
    case grace_ms(LServer) of
	0 ->
	    false;
	Grace ->
	    case catch ets_cache:lookup(?GRACE_CACHE, {LUser, LServer}) of
		{ok, {When, _Resource, ID}} when ID /= undefined, Now - When < Grace ->
		    false;	% the active session's own registration
		{ok, {When, Resource, _}} when Now - When < Grace ->
		    {held, Resource};
		_ ->
		    false
	    end
    end.

%% Of the registrations a message would be pushed to, those not held by
%% the grace period at Now.
-spec grace_clients(binary(), binary(), [fpush_session()], integer())
      -> [fpush_session()].
grace_clients(LUser, LServer, Clients, Now) ->
    lists:filter(
      fun({ID, PushLJID, Node, _}) ->
	      case is_held(LUser, LServer, ID, Now) of
		  false ->
		      true;
		  {held, Resource} ->
		      ?DEBUG("Not notifying ~ts@~ts (~ts at ~ts) of a message: "
			     "grace period, the user is active on ~ts",
			     [LUser, LServer, Node, jid:encode(PushLJID), Resource]),
		      false
	      end
      end, Clients).

-spec hold_for_grace(binary(), binary(), normal | voip,
		     xmpp_element() | xmlel() | none, [fpush_session()])
      -> [fpush_session()].
hold_for_grace(LUser, LServer, normal, Pkt, Clients) when Pkt /= none ->
    grace_clients(LUser, LServer, Clients, now_ms());
hold_for_grace(_LUser, _LServer, _Event, _Pkt, Clients) ->
    Clients.

%% A pending session's own registration, for a message: held?
-spec is_held_session(c2s_state(), stanza()) -> boolean().
is_held_session(#{jid := #jid{luser = LUser, lserver = LServer}} = State, Pkt) ->
    notification_event(Pkt, get_direction(Pkt)) =:= normal andalso
	is_held(LUser, LServer, maps:get(fpush_session_id, State, undefined),
		now_ms()) /= false.

-spec is_incoming_call(stanza()) -> boolean().
is_incoming_call(#message{} = Msg) ->
    wake_reason(Msg, get_direction(Msg)) =:= call;
is_incoming_call(_) ->
    false.

%%--------------------------------------------------------------------
%% Caching.
%%--------------------------------------------------------------------
-spec init_cache(module(), binary(), gen_mod:opts()) -> ok.
init_cache(Mod, Host, Opts) ->
    case use_cache(Mod, Host) of
	true ->
	    CacheOpts = cache_opts(Opts),
	    ets_cache:new(?PUSH_CACHE, CacheOpts);
	false ->
	    ets_cache:delete(?PUSH_CACHE)
    end.

-spec cache_opts(gen_mod:opts()) -> [proplists:property()].
cache_opts(Opts) ->
    MaxSize = mod_another_push_opt:cache_size(Opts),
    CacheMissed = mod_another_push_opt:cache_missed(Opts),
    LifeTime = mod_another_push_opt:cache_life_time(Opts),
    [{max_size, MaxSize}, {cache_missed, CacheMissed}, {life_time, LifeTime}].

-spec use_cache(module(), binary()) -> boolean().
use_cache(Mod, Host) ->
    case erlang:function_exported(Mod, use_cache, 1) of
	true -> Mod:use_cache(Host);
	false -> mod_another_push_opt:use_cache(Host)
    end.

-spec cache_nodes(module(), binary()) -> [node()].
cache_nodes(Mod, Host) ->
    case erlang:function_exported(Mod, cache_nodes, 1) of
	true -> Mod:cache_nodes(Host);
	false -> ejabberd_cluster:get_nodes()
    end.
