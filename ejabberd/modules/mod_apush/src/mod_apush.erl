%%% mod_apush: what another.im's devices are woken for, and what they are told.
%%%
%%% A plugin for ejabberd's own mod_push (XEP-0357), which keeps doing the
%%% protocol: enable and disable, storing registrations, publishing to the
%%% App Server (apushd) and dropping a registration the App Server refuses.
%%% It touches apush registrations only: an enable whose publish-options
%%% carry a field only another.im's clients set (apushEncryptionPublicKey,
%%% apushCalls, apushMuted or apushMentionsOnly; each of them sends a key
%%% or apushCalls). Any other registration -- Conversations', Monal's,
%%% Siskin's, Cheogram's, with only a `secret` or no form at all -- is
%%% mod_push's alone: stored as the client sent it and pushed as mod_push
%%% makes the push, with no rule of this module, no rewrite, no hold and no
%%% window. pushModule alone makes none apush: Monal sends it too. Except
%%% at this server's own push service (push.<domain>, apushd), which takes
%%% apush registrations only: an enable there without apush fields (a
%%% build from before them) is refused with bad-request, and one stored
%%% before that is pushed nothing -- apushd could only wake the device for
%%% every stanza, receipts and all, with nothing to show.
%%%
%%% Registrations pile up unless something removes them: a reinstall or a
%%% new token (FCM rotates them; a UnifiedPush endpoint is new per
%%% install) leaves the old one behind, a client that is gone never
%%% disables, and the App Server reports a token dead only when the push
%%% service says so. So an apush enable replaces the same install's earlier
%%% registration under another node (the account's, at the same App
%%% Server, with the same apushResource and pushModule), and once a day
%%% the host's process sweeps every registration no session has enabled
%%% for stale_after days, through mod_push's delete_old_push_sessions:
%%% mod_push stores a registration under the timestamp of the session
%%% enabling it, and the clients enable on every connect, so a
%%% registration older than that is one no device has refreshed since.
%%% This module hooks in at these places:
%%%
%%%   user_send_packet        an apush enable is bound to the account that sent it,
%%%                           and its lists checked, before mod_push stores
%%%                           it, the same install's earlier registration
%%%                           replaced; a non-apush enable at push.<domain>
%%%                           is refused; what the user reads or writes starts the
%%%                           chat's grace period and clears its count, and
%%%                           typing and the like start the chat's grace period,
%%%                           and sends the read push (below);
%%%                           a call answered or declined sends the
%%%                           call-end push (below)
%%%   user_receive_packet,    the caller's retract (or finish) of a call
%%%   offline_message_hook    pushed here: the call-end push, through any
%%%                           session of the account (a pending one too)
%%%                           or, with none, the offline path
%%%   c2s_handle_send,        a message or call sent to a session with stream
%%%   c2s_handle_info         management that the client has not acknowledged
%%%                           unacked_message (unacked_call) seconds later is
%%%                           pushed, the session marked away until the client
%%%                           acknowledges (it holds no other device in the
%%%                           grace period meanwhile), and left open: a phone's
%%%                           app the system froze or cut off keeps a
%%%                           connection that looks open until ack_timeout
%%%                           or mod_ping end it; the summary's id lets the
%%%                           app drop the notice when it showed the message
%%%   c2s_session_pending     the stanza in the queue worth a push (a call
%%%                           first), where mod_push would only find one
%%%                           with a body; and the session marked away for
%%%                           the read push
%%%   push_send_notification  each push, per registration: dropped, held
%%%                           for the chat's window, or rewritten to carry
%%%                           a summary sealed to the device's key and
%%%                           nothing else; and any registration's push
%%%                           (not only apush) to a service under one of
%%%                           this server's hosts that is not connected
%%%                           (apushd restarting) is dropped, kept: routed,
%%%                           it would come back as an error, on which
%%%                           mod_push deletes the registration; and a
%%%                           non-apush registration's push to such a
%%%                           service is dropped too (the sweep gets it)
%%%   roster_in_subscription  a new presence subscription request (after
%%%                           mod_roster's verdict, at 60): each apush
%%%                           registration whose session is not active is
%%%                           pushed one summary of kind subscribe (below);
%%%                           user_send_packet notes the user's answer
%%%   csi_activity,           a XEP-0352 <active/> after <inactive/> starts the
%%%   c2s_copy_session        grace period of the chat the session last read,
%%%                           wrote or typed in (none if it has not); the
%%%                           last word and chat are kept in the session's
%%%                           state and carried over to a resumed session,
%%%                           so an <active/> said again after a resumption
%%%                           is none
%%%   disco_local_features    the server's disco#info names
%%%                           https://ns.another.im/hints/0#sealed-signals (below)
%%%   disco_sm_features       the account's own names
%%%                           https://ns.another.im/push/apush/0: libtacky's
%%%                           cue to send its key and lists here with a
%%%                           registration at a public App Server
%%%   c2s_filter_send         the account's own XEP-0490 read position reaches
%%%                           a session that is XEP-0352 inactive at once
%%%                           (the read push, below)
%%%
%%% A burst in one chat is one push and, at most, one more: per
%%% registration and chat, the first message push goes out at once and
%%% opens a window of push_window seconds; the message pushes after it in
%%% the window are held, and when it closes, if any was held, the latest
%%% goes out with the count it has then (the trailing push), and the window
%%% ends. A room's mention of us is never held: it goes out at once, opens
%%% the window or keeps the open one, and stands for what was held so far. Reading or writing the chat (what clears its count) cancels the
%%% trailing push and the window; the grace period, checked again when the
%%% window closes, defers it. The grace period is per chat: reading,
%%% writing or typing in a chat on another device that is still connected
%%% holds that chat's message pushes only; any other chat's message is
%%% pushed at once, though it reached that device too (the owner,
%%% 2026-12-14). A message push the grace period holds is deferred, not
%%% dropped: the latest per registration and chat is parked in the same
%%% process until the chat's grace period ends (or a session of the
%%% account is marked away or closes) and is then sent as a trailing push,
%%% unless the user read or wrote the chat meanwhile, the registration's
%%% session is active again, or the message is older than deferred_max
%%% seconds by then: no burst of stale pushes (held_ms/4, trailing/4). Calls and wake-ups are never held and open no
%%% window. The windows are a process per host (an ets table it owns, at
%%% most ?MAX_WINDOWS, each gone when it closes), in memory on the
%%% account's node (a cluster, below) like the counts: a restart loses at
%%% most a window's trailing push. The
%%% trailing push is sent as mod_push sends any: the registration looked up
%%% again (gone, nothing is sent) and mod_push:notify/5, so it passes this
%%% hook once more (marked, so it is not held again) and mod_push handles
%%% the App Server's answer, dropping the registration on an error.
%%%
%%% mod_push keeps one registration a session: it is stored under the
%%% session's id, which a pending session pushes through (one, from a
%%% cache, and a lookup that fails on two), which the archive's path
%%% leaves out while the session is there, and by which an App Server's
%%% refusal or another enable of the node deletes it. The iOS app has two
%%% in one session, the alert token's and PushKit's (libtacky enables a
%%% device's targets together), so an apush enable in a session that
%%% already has an apush registration of another node with the same App
%%% Server is not mod_push's: this module keeps it (db_type: Mnesia or
%%% SQL, a sibling of the session's), answers it, and pushes it whenever mod_push pushes
%%% the session's own -- in all of mod_push's paths alike -- decided as a
%%% registration of its own (its window, its calls); refused by the App
%%% Server for good, it goes alone. A disable of its node is answered here
%%% too. Another enable of the session's own keeps them; the next session's
%%% enables make them again, whichever comes first.
%%%
%%% The read push. A notice a push put up on a phone whose app is frozen
%%% or killed stays until that app connects, though the user read the chat
%%% on the desktop meanwhile (the user, 2026-11-06: "dora · garden club
%%% -- 72 new messages" on the lock screen, the room read long before). So
%%% when a stanza from one of the account's resources reads or writes a
%%% chat (what starts its count over, above) and the chat has a count, each
%%% of the account's apush registrations that asked for it (apushRead) and
%%% was pushed a message of that chat since, made by another resource, is
%%% sent one push of kind `read` for the chat: the summary
%%% {"v":2,"kind":"read","account":...,"chat":...,"t":...}, t the server's
%%% time of the read or write in unix milliseconds, sealed as any, nothing
%%% else in it, `apushKind: read` in the clear (apushd: FCM at normal
%%% priority, data only; APNs a background push, never an alert, never
%%% PushKit; Web Push a body of kind read). Never a registration that takes
%%% calls only, never held by the window or the grace period. Not when the
%%% registration's session is active: online, not pending (held for
%%% resumption) and answering (a stanza pushed here for want of an ack
%%% marks it away until the client acknowledges it), since that app hears
%%% the read itself: a carbon of what was written or marked displayed
%%% there, or the account's XEP-0490 read position, which mod_client_state
%%% would hold back from a session that said it is not in use (its PEP
%%% queue, flushed only by the device's <active/>, a resumption or a
%%% stanza from the account itself) and is sent at once here
%%% (c2s_filter_send/1): a room read on the desktop says nothing else, and
%%% its notice stayed on a phone that keeps its session (the owner,
%%% 2026-12-08). At most one per message push to the registration:
%%% the next needs a message of the chat pushed there again. read_push: false turns it off. In memory on the account's node, as the
%%% counts.
%%%
%%% A message push that goes late -- for a message a session did not
%%% acknowledge (unacked_message), the message a session going pending
%%% picks, a push the grace period deferred -- is not sent when the user
%%% read or wrote the chat on any device after the message came: the read
%%% push for that read went before it (or none, nothing pushed yet), and
%%% the notice it put up stayed (the owner, 2026-12-08: the laptop read
%%% the reply at once, the phone, not answering, was pushed it two minutes
%%% later, at the grace period's end). When it came is the session's
%%% queue's time, or now for a push that goes as the message comes.
%%%
%%% The call-end push. A 1:1 call rings every device of the account; one
%%% whose app is frozen or killed was rung by a call push, and nothing told
%%% it the call was over when the user answered on the desktop or the
%%% caller gave up -- a <proceed/> carbon or a <retract/> is no push -- so
%%% it rang to its own deadline (r14). So each XEP-0353 call pushed to a
%%% registration (a <propose/>) is remembered for 120
%%% seconds: the account and the call's id, the caller, and every
%%% registration pushed (App Server, node, apushResource). Then, once per
%%% call, the first of
%%%   - a message the account sends from resource R (user_send_packet)
%%%     with a urn:xmpp:jingle-message:0 <proceed/>, <accept/> or <reject/>
%%%     of that id: answered or declined elsewhere, "reason":"elsewhere",
%%%     to each remembered registration not made by R;
%%%   - a <retract/> (or <finish/>) of that id from the caller's bare JID to
%%%     the account, seen in any of its sessions as it arrives (a pending
%%%     one too: user_receive_packet) or, with no session, on the offline
%%%     path (offline_message_hook): "reason":"retracted" ("elsewhere" for
%%%     a finish), to each remembered registration
%%% sends one push of kind `callend`: the summary {"v":2,"kind":"callend",
%%% "account":...,"chat":<caller>,"id":<call id>,"reason":...,"t":...}, sealed as
%%% any, `apushKind: callend` in the clear, no collapse tag (apushd: FCM
%%% at high priority, data only; APNs a background push, never an alert,
%%% and through a PushKit module a VoIP push; Web Push a body of kind
%%% callend). Through mod_push as the read push goes (a sibling's as a
%%% sibling's), never held by the window, the grace period or the read
%%% window, sent whether the registration's session looks active or not
%%% (a device ignores a callend for a call it is not ringing) -- but to a
%%% registration that takes calls only (iOS PushKit, the only one an
%%% iPhone is pushed a call through) only while its session is not active:
%%% iOS wants every VoIP push reported as a call, which an app holding no
%%% call any more can only do by reporting one and ending it at once, and
%%% an app whose session is up hears the end itself. The call is then
%%% forgotten; a second answer or a retract after it sends nothing. In
%%% memory on the account's node.
%%%
%%% The subscription request. A presence subscription request reaches the
%%% account's available sessions only: with none (the phone's app killed),
%%% ejabberd_sm routes it nowhere and stores nothing offline (a presence is
%%% no message), so mod_push never heard of it, and with a pending session
%%% mod_push pushed the presence, which this module's event/2 skipped. So
%%% on roster_in_subscription, after mod_roster's verdict -- true only for
%%% a new pending request: not one already pending (the requester asking
%%% again, or ejabberd sending it again at a login), not from a contact
%%% already let see the account's presence (from, both) and not
%%% pre-approved, which ejabberd answers itself, nor one answering the
%%% user's own request (the item at to or both, or an ask out: the client
%%% accepts it with no question), nor one a transport the user is
%%% subscribed to sends on a contact's behalf (the requester's domain in
%%% the roster at to or both, and a component of this server, not one of
%%% its hosts: the client approves it with no question); a sender the account
%%% blocks never gets this far (ejabberd_sm checks the privacy list
%%% first) -- each apush registration of the account whose session is not
%%% active (none online, pending, or not answering: as for the read push)
%%% is pushed one summary {"v":2,"kind":"subscribe","account":...,
%%% "chat":<requester's bare JID>,"name":...,"status":...}: name the user's
%%% roster name for the requester (mod_roster took the request's XEP-0172
%%% nick for it) or the nick, status the request's <status/> text, at most
%%% 200 characters, each absent when there is none. Sealed as any; nothing
%%% in the clear (apushd: an alert, as a message). Not to PushKit's (calls
%%% only), not when the requester is in apushMuted, not in the requester's
%%% chat's grace period; never held by the window, and a request is no mention, so a
%%% mentions-only list does not hold it. Once per requester: a request
%%% asked, cancelled and asked again is not pushed again for 24 hours
%%% after a push of it went (none went: the next one is pushed), unless
%%% the user answered (subscribed or unsubscribed, or removed the item)
%%% meanwhile. In memory on the account's node.
%%%
%%% The sealed wake. What an encrypted message says, and so whom it
%%% mentions, the server cannot read, and a mentions-only room was silent
%%% for a phone whose app is closed. A registration with apushSealed "1" (and
%%% a key) is woken for such a room's encrypted messages (OMEMO 0.3 with a
%%% payload, OMEMO 2, Megolm's https://ns.another.im/megolm/0 <event/>): the
%%% app connects, decrypts, and rings if it is named. The sender may say in
%%% the clear that somebody is mentioned, never whom: <mention
%%% xmlns='https://ns.another.im/hints/0' any='1'/>. Then the wake goes at
%%% once, also for what is no push otherwise: a
%%% correction, a caption, a message with <no-push/>. any='0': nothing. No
%%% sign, or another value: at once, and then one per sealed_window seconds
%%% for all such rooms together, after ten in a row one per ?SEALED_LONG,
%%% until a window ends with nothing in it or the app says XEP-0352
%%% <active/> (not merely connects: each wake makes it). A registration has
%%% ten wakes, and one more per 6 minutes (at another server's App Server
%%% five, and one per 12), as apushd lets through; those with no sign leave
%%% half of them to the signed. What is over it is held, and is one wake
%%% later. What is held is
%%% dropped when the user read the room, or the phone connected. Never for
%%% our own message, a muted room, or a message the server can read. Outside
%%% it is a wake-up with apushSealed beside it, "any" or "1". The account's
%%% disco#info names https://ns.another.im/push/sealed/0; sealed_window: 0
%%% turns it off and withdraws that. A plain wake-up is as it was.
%%%
%%% A cluster. A user's devices may sit on different nodes, and a push is
%%% made where the session is or where the stanza is routed. So what is
%%% kept in memory of an account lives on one node, the account's (a hash
%%% of the account over the running nodes), and every decision about the
%%% account is made there (on_owner/3); the siblings are in the database
%%% every node reads, and the collapse tag's secret is the same on every
%%% node.
%%%
%%% The registration's form (the client's publish-options, kept by
%%% mod_push) carries what the client asked for:
%%%
%%%   pushModule                for apushd: which push service
%%%   apushEncryptionPublicKey  the device's X25519 key, base64; without
%%%                             it a push says nothing but its kind
%%%   apushCalls                "only" (iOS PushKit: calls and nothing
%%%                             else), "also" (FCM, Web Push: messages and
%%%                             calls), or absent (messages only)
%%%   apushMuted                "<bare-jid>" or "<bare-jid> <unix-until>"
%%%   apushMentionsOnly         "<room-bare-jid> <our-nick>"
%%%   apushQuiet                "<bare-jid>" or "<room-bare-jid> <our-nick>":
%%%                             pushed flagged quiet (libtacky#57)
%%%   apushRead                 "1": the device withdraws a chat's notice on
%%%                             a read push, silently (the read push)
%%%   apushSealed               "1": woken for a mentions-only room's
%%%                             encrypted messages (the sealed wake)
%%%   apushNickMentions         "1": our nick written in a room's body is a
%%%                             mention too (libtacky's muc_legacy_mentions)
%%%
%%% (an apush registration is one with the key, apushCalls or a list) and what
%%% this module adds at enable, overwriting anything the client
%%% put there: apushAccount and apushResource, who registered. Every apush*
%%% field stays on the server but apushTag (the client's label for the
%%% account, signed into a public App Server's secret).
%%%
%%% A room's message is a mention of us only when it says so explicitly
%%% (libtacky#55): it carries a XEP-0372 mention reference to room/nick
%%% or to the account, or a XEP-0513 <mention/> (urn:xmpp:mentions:0) with
%%% our XEP-0421 occupant id in the room (ejabberd's own rooms only: the id
%%% is recomputed from the room's salt), our bare JID, or the group
%%% urn:xmpp:mentions:0#channel (everyone), in 0.1.0's form or 0.1.1's (a
%%% <mention type target/> in a XEP-0394 <span/>); a <mention/> with <noping/> or
%%% <active/> never counts (a push is for a user who is not active), nor
%%% do the role, affiliation, hats, space and server groups. A XEP-0461
%%% reply to a message of ours is one too, in every room (the user's ruling
%%% of 2026-10-26, as Telegram alerts a reply even in a muted chat): its
%%% <reply/> names the author room/nick, one of our nicks, or the account.
%%% A registration with apushNickMentions "1" (the legacy rule) also
%%% counts our nick as a whole word anywhere in a body the server can read,
%%% marked or not, never in a link or a code span, nor where a longer nick
%%% of the room's present occupants is written whole.
%%% Our own message is never a mention. A mentions-only room pushes
%%% mentions only; a room on every message pushes all, its mentions flagged.
%%% A room's message for a member with no session there comes in a MUC/Sub
%%% wrapper (mod_muc's, or as XML from another server's room or a
%%% component's, from a room's JID that is no host or pubsub service of
%%% this server's) or as a XEP-0452 notification (urn:xmpp:mmn:0), a
%%% mention when the room is bookmarked or mentions-only; the wrapper's
%%% push hint of kind own (https://ns.another.im/hints/0) marks our own
%%% message's copy, no push. A carbon is opened only from the account's
%%% own bare JID.
%%%
%%% Some messages are archived but wake no one, one push per thing the
%%% user sees: an album (XEP-0447 in the desktop's form) is pushed for its
%%% body-less announcement, never for its per-file source attachments
%%% (<sources/> with XEP-0367's <attach-to/>), and its caption, or a
%%% file's (<attach-to/> with XEP-0428's whole-body fallback for
%%% urn:xmpp:sfs:0), only when it mentions us; a correction moving a
%%% live location (https://ns.another.im/live-location/0
%%% <live/>, or a <geoloc/>) never are. Nor is what changes a message
%%% already there rather than bringing one, whose body is only a fallback
%%% or the same message again: a XEP-0308 correction,
%%% a XEP-0424 retraction, a XEP-0425 moderation (also in XEP-0422's
%%% <apply-to/>) and a XEP-0444 reaction -- each was a push and one more of
%%% the chat's count, named after whoever edited, retracted or reacted
%%% (the user, 2026-11-06: "dora · garden club -- 72 new messages",
%%% the room's last message not dora's); libtacky alerts for none of them
%%% either. All by elements in the clear: what
%%% only an OMEMO payload carries is pushed as any message, unless the
%%% sender says so (or, under OMEMO 2, it has no body beside it: below): a message with https://ns.another.im/hints/0's <no-push/> as a
%%% direct child (any kind; libtacky's docs/protocol/hints-0.md) is
%%% no push either, the same shapes' hint beside an OMEMO envelope. A
%%% caption or a hinted message still is one when it mentions us or is a
%%% XEP-0461 reply to us (to the account; in a room to our nick there,
%%% known for mentions-only rooms only); a pending queue's hinted message
%%% is picked only when no other message is there.
%%%
%%% Sealed signals (interop#9 S15; the user's ruling of 2026-11-09). An
%%% OMEMO 2 envelope (urn:xmpp:omemo:2) with no <body/> beside it is no
%%% message: no push, no count, no read or write of the chat when the user
%%% sends one. A client's OMEMO 2 message carries XEP-0384's fallback body
%%% (libtacky's; Kaidan's, with XEP-0428's <fallback/> for it), while a
%%% receipt, a marker, a reaction or a chat state sealed in the envelope
%%% (Kaidan seals its receipts and chat states) has none. The server's
%%% disco#info names https://ns.another.im/hints/0#sealed-signals for it, and libtacky
%%% seals its receipts, markers and reactions in an OMEMO 2 chat only when
%%% both servers of the chat name it. Our own sealed <displayed/> is not
%%% seen; the XEP-0490 read position the same read publishes starts the
%%% chat's count over. OMEMO 0.3 (eu.siacs.conversations.axolotl) seals a
%%% body's text alone, and a payload there is a message with a body or not.
%%%
%%% What apushd gets in the notification's form:
%%%
%%%   apushEncrypted  the sealed summary (below); absent without a key
%%%   apushKind       "voip" for a call, "wake" for a wake-up, "read" for a
%%%                   read push, "callend" for a call-end push; absent for
%%%                   a message and a subscription request
%%%   apushSealed     beside "wake", a sealed wake's: "any" or "1"
%%%   apushCollapse   a message's only: the chat's tag, so that the
%%%                   chat's notification replaces the one before it
%%%                   (APNs' apns-collapse-id): base64url, no padding, of
%%%                   the first 16 bytes of HMAC-SHA256(the node's secret,
%%%                   account || 0 || chat), the chat as in the summary.
%%%                   The secret is derived from the Erlang cookie, the same
%%%                   on every node of a cluster (32 random bytes on a node
%%%                   that is not distributed), so the tag names no chat;
%%%                   a new cookie only means one notification is not
%%%                   replaced
%%%
%%% The sealed summary is JSON, for example
%%%   {"v":2,"kind":"message","account":"ann@example.org",
%%%    "chat":"bob@example.org","name":"Bob","count":3,"id":"m1",
%%%    "t":1764979200000}
%%% and a sealed wake's
%%%   {"v":2,"kind":"sealed","account":"ann@example.org","id":"m1",
%%%    "any":false,"t":1764979200000}
%%% id the newest message's; any true when the sender said any='1', and then
%%% also chat, the room, and name, its bookmark's. Spaces after it bring every
%%% one to the same length.
%%% t the server's time in unix milliseconds when the summary was made
%%% (a message's, a mention's or a quiet one's; and the read push's, the
%%% time of the read): a device withdraws a notice on a read push only
%%% when the read's t is not older than the newest message push's t it
%%% showed for the chat, since a read push at normal priority can arrive
%%% after a later message's (push review S2; a summary without t is from
%%% a server before it). And a room's message that mentions us carries "mention":true, one sent
%%% quietly (https://ns.another.im/hints/0's <silent/>, or XEP-0334's proposed
%%% <no-notify/>) "silent":true, one from a chat on apushQuiet that does not
%%% mention us "quiet":true and "silent":true (each absent otherwise; the device posts a
%%% silent one with no sound and no banner, pushed all the same); sealed as: 1 || ephemeral X25519 key (32) || nonce (12) || AES-256-GCM
%%% tag (16) || ciphertext, the key HKDF-SHA256 of the shared secret with
%%% "apush-v2" as info and as associated data.
-module(mod_apush).
-behaviour(gen_mod).
-behaviour(gen_server).

-export([start/2, stop/1, reload/3, depends/2, mod_opt_type/1, mod_options/1, mod_doc/0]).
-export([user_send_packet/1, user_receive_packet/1, offline_message/1, c2s_handle_send/3, keep_session/3, kept_session/3, c2s_handle_info/2, c2s_session_pending/1,
	 c2s_session_pending_done/1, remove_user/2, push_send_notification/2, push_send_notification_off/2, roster_in_subscription/2]).
-export([sweep/1, disco_features/5, disco_account_features/5, csi_activity/2, c2s_copy_session/2, c2s_filter_send/1, session_closed/3,
	 bookmark_set/6, bookmark_gone/5]).
-export([on_owner_here/3, activity/2, busy_here/4, request_answered_here/2, subscription_request/1,
	 call_ended_here/6, recheck_here/2, seen_here/3, disabled_here/4, sent_here/3, apush_notification/2, reads/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-include_lib("xmpp/include/xmpp.hrl").
-include("logger.hrl").
-include("mod_roster.hrl").
-include("pubsub.hrl").
-include("ejabberd_sql_pt.hrl").

-ifdef(TEST).
-compile([export_all, nowarn_export_all]).
slow_for_test(Ms) -> timer:sleep(Ms), slept.
-endif.

%% Our own namespaces are https://ns.another.im/ names only (libtacky 1.3
%% on); libtacky 1.2.x's urn:tacky: ones, deprecated since 2026-11-21, are
%% neither read nor advertised (docs/components.md).
-define(NS_JMI, <<"urn:xmpp:jingle-message:0">>).
-define(NS_RTP, <<"urn:xmpp:jingle:apps:rtp:1">>).
-define(NS_OMEMO_LEGACY, <<"eu.siacs.conversations.axolotl">>).
-define(NS_APUSH, <<"https://ns.another.im/push/apush/0">>).
-define(NS_SEALED, <<"https://ns.another.im/push/sealed/0">>).
-define(NS_MEGOLM, <<"https://ns.another.im/megolm/0">>).
-define(NS_OMEMO2, <<"urn:xmpp:omemo:2">>).
%% The notification hints (libtacky's docs/protocol/hints-0.md): <silent/>,
%% <no-push/> and the server's #sealed-signals disco feature.
-define(NS_AIM_HINTS, <<"https://ns.another.im/hints/0">>).
-define(SEALED_SIGNALS, <<"https://ns.another.im/hints/0#sealed-signals">>).
%% Old names, read and advertised until the release after the next one;
%% remove them then (these three lines and their places in the lists).
-define(OLD_NS_SILENT, <<"https://ns.another.im/silent/0">>).
-define(OLD_NS_PUSH_HINT, <<"https://ns.another.im/push-hint/0">>).
-define(OLD_SEALED_SIGNALS, <<"https://ns.another.im/push/sealed-signals/0">>).
-define(NS_SILENT, [?NS_AIM_HINTS, ?OLD_NS_SILENT]).
-define(NS_PUSH_HINT, [?NS_AIM_HINTS, ?OLD_NS_PUSH_HINT]).
-define(SEALED_SIGNALS_FEATURES, [?SEALED_SIGNALS, ?OLD_SEALED_SIGNALS]).
-define(NS_MARKERS, <<"urn:xmpp:chat-markers:0">>).
-define(NS_MDS, <<"urn:xmpp:mds:displayed:0">>).
-define(NS_BOOKMARKS, <<"urn:xmpp:bookmarks:1">>).
-define(NS_REFERENCE, <<"urn:xmpp:reference:0">>).
-define(NS_MENTIONS, <<"urn:xmpp:mentions:0">>).
-define(NS_SFS, <<"urn:xmpp:sfs:0">>).
-define(NS_ATTACHING, <<"urn:xmpp:message-attaching:1">>).
-define(NS_FALLBACK, <<"urn:xmpp:fallback:0">>).
-define(NS_CORRECT, <<"urn:xmpp:message-correct:0">>).
-define(NS_RETRACT, [<<"urn:xmpp:message-retract:1">>, <<"urn:xmpp:message-retract:0">>]).
-define(NS_MODERATE, [<<"urn:xmpp:message-moderate:1">>, <<"urn:xmpp:message-moderate:0">>]).
-define(NS_FASTEN, <<"urn:xmpp:fasten:0">>).
-define(NS_REACTIONS, <<"urn:xmpp:reactions:0">>).
-define(NS_GEOLOC, <<"http://jabber.org/protocol/geoloc">>).
-define(NS_REPLY, <<"urn:xmpp:reply:0">>).
-define(NS_MMN, <<"urn:xmpp:mmn:0">>).
-define(INFO, <<"apush-v2">>).
%% The fields only an apush client sets: any of them makes a registration apush.
-define(CLIENT_FIELDS, [<<"apushEncryptionPublicKey">>, <<"apushCalls">>,
			<<"apushMuted">>, <<"apushMentionsOnly">>, <<"apushQuiet">>]).
-define(NS_MARKUP, <<"urn:xmpp:markup:0">>).
-define(SECRET, {?MODULE, collapse_secret}).

%% The limits on the two lists, per list.
-define(MAX_ENTRIES, 1000).
-define(MAX_VALUE, 3071).
-define(MAX_LIST, 128 * 1024).

%% In-memory tables, per node (ets_cache, so ejabberd owns them).
-define(GRACE, apush_grace).    % {account, chat} -> #{resource => when (ms)}
-define(TOLD, apush_told).      % {account, push LJID, node, room, line} -> ok: a room's line decided for it
-define(SENT, apush_sent).      % {account, room, message id} -> ok: a line of the account's own
-define(BOOKMARKS, apush_bookmarks). % {account, room} -> the bookmark bookmark/3 found
-define(OWN_LINE, apush_own_line). % process dictionary: the stanza this session is handed is the account's own line
-define(COUNTS, apush_counts).  % {account, chat} -> {count, last message}
-define(ROOMS, apush_rooms).    % room -> {its JID as the room encodes it, salt}
-define(QUEUED, apush_queued).  % process dictionary: the pending queue's pick
-define(FULL, apush_full).      % process dictionary: a wake because the session's queue grows
-define(BESIDE, apush_beside).  % process dictionary: the pending queue's other sealed lines, and by whose registration they go
-define(WENT, apush_went).      % process dictionary: the last push decided here went: loud or sealed
-define(TRAILING, apush_trailing). % process dictionary: sending a trailing push
-define(SIBLING, apush_sibling_push). % process dictionary: sending a sibling's push
-define(NOTICED, apush_noticed). % {account, chat, push LJID, node} -> ok: a message pushed there
-define(PUSHED_ID, apush_pushed_id). % {account, chat} -> the messages pushed, oldest first (pushed_add/2)
-define(READS, apush_reads).    % the same key -> when (ms) its last read push went
-define(READ, apush_read).      % process dictionary: sending the read push for this chat
-define(READ_AT, apush_read_at). % {account, chat} -> when (unix ms) the user last read or wrote there
-define(CALLS, apush_calls).    % {account, call id} -> {caller, [{push LJID, node, resource}]}
-define(CALLS_ENDED, apush_calls_ended). % {account, call id} -> ok: its call-end push went
-define(CALLEND, apush_callend). % process dictionary: sending this call-end summary
-define(ASKED, apush_asked).    % {account, requester} -> ok: its subscription request was pushed
-define(SUBSCRIBE, apush_subscribe). % process dictionary: pushing this subscription request, and the roster
-define(SUBSCRIBE_SENT, apush_subscribe_sent). % process dictionary: how many of its pushes went
%% How long a request pushed keeps another from the same requester from
%% being pushed, unless the user answers it first.
-define(ASKED_LIFE, timer:hours(24)).
%% The most of a request's <status/> the summary carries, in characters.
-define(STATUS_MAX, 200).
%% How long a call pushed is remembered for its call-end push.
-define(CALL_LIFE, timer:seconds(120)).
%% The session's info (ejabberd_sm) while it is pending or not answering.
-define(AWAY, apush_away).
%% While an App Server of this server's is not connected (apushd
%% restarting): how often it is looked for, how far apart the held
%% messages go when it is back (away_ms/2), and how long a call is held (a
%% message as long as deferred_max).
-define(AWAY_POLL, timer:seconds(1)).
-define(AWAY_PACE, 5).
-define(CALL_HOLD, timer:seconds(60)).

%% A registration of a session that has one of mod_push's already: kept
%% here, under the account ({LUser, LServer}), pushed with Primary's (the
%% session's own, by its node), Id the session's.
-record(apush_sibling, {us, id, primary, node, service, xdata}).

%% The sealed wake: this many in a row, then the long window; and how long a
%% registration's wakes (brake/1) are remembered.
-define(SEALED_ROW, 10).
-define(SEALED_LONG, timer:minutes(10)).
-define(BRAKE_LIFE, timer:hours(2)).
%% And when the database did not answer.
-define(SEALED_AGAIN, timer:minutes(1)).
%% A sleeping session is woken each time its queue has grown by this many.
-define(QUEUE_WAKE, 1000).
%% And has its day only while it is no bigger than this: stanzas queued, bytes.
-define(KEEP_QUEUE, 1200).
-define(KEEP_MEMORY, 32 * 1024 * 1024).
%% How long a sealed wake is held for apushd to come back.
-define(SEALED_AWAY, timer:hours(1)).
%% The most rooms a session's place is remembered in.
-define(MAX_ROOMS, 500).
%% The longest id kept or told, in bytes (short_id/1).
-define(ID_MAX, 128).
%% The most windows of sealed wakes an account has open at once.
-define(SEALED_SHARE, 20).
-define(BRAKE, apush_brake).    % {account, push LJID, node} -> when (ms) all its wakes are back

%% The most windows open at once per host; past it, pushes are not held.
-define(MAX_WINDOWS, 10000).
%% The sweep of stale registrations: an hour after the host's process
%% starts, then daily.
-define(SWEEP_FIRST, timer:hours(1)).
-define(SWEEP_EVERY, timer:hours(24)).

%%--------------------------------------------------------------------
%% gen_mod
%%--------------------------------------------------------------------
start(Host, Opts) ->
    init_tables(Host, Opts),
    init_siblings(Host, gen_mod:get_opt(db_type, Opts)),
    start(Host, Opts, gen_mod:get_opt(enabled, Opts)).

%% Off (enabled: false): push is the stock mod_push's, for whatever App
%% Server a client names. What stays is that no registration is lost by it
%% (push_send_notification_off/2), so that ours are there when it is on
%% again, and that a removed account leaves none behind.
start(_Host, _Opts, false) ->
    {ok, [{hook, push_send_notification, push_send_notification_off, 50},
	  {hook, remove_user, remove_user, 50}]};
start(Host, Opts, true) ->
    collapse_secret(),
    {ok, _} = gen_mod:start_child(?MODULE, Host, Opts),
    {ok, [{hook, user_send_packet, user_send_packet, 50},
	  {hook, user_receive_packet, user_receive_packet, 50},
	  {hook, offline_message_hook, offline_message, 50},
	  {hook, c2s_handle_send, keep_session, 45},                 % before mod_push_keepalive's 50
	  {hook, c2s_handle_send, kept_session, 55},                 % after it
	  {hook, c2s_handle_send, c2s_handle_send, 60},              % after mod_stream_mgmt counted it
	  {hook, c2s_handle_info, c2s_handle_info, 40},
	  {hook, c2s_session_pending, c2s_session_pending, 40},      % before mod_push's 50
	  {hook, c2s_session_pending, c2s_session_pending_done, 60}, % after it
	  {hook, push_send_notification, push_send_notification, 50},
	  {hook, roster_in_subscription, roster_in_subscription, 60}, % after mod_roster's verdict
	  {hook, disco_local_features, disco_features, 50},
	  {hook, disco_sm_features, disco_account_features, 50},
	  {hook, csi_activity, csi_activity, 60},                   % after mod_client_state's
	  {hook, c2s_copy_session, c2s_copy_session, 60},
	  {hook, c2s_filter_send, c2s_filter_send, 40},             % before mod_client_state's 50
	  {hook, sm_remove_connection_hook, session_closed, 50},
	  {hook, pubsub_publish_item, bookmark_set, 50},
	  {hook, pubsub_delete_item, bookmark_gone, 50},
	  {hook, remove_user, remove_user, 50}]}.

stop(Host) ->
    gen_mod:stop_child(?MODULE, Host),
    ok.

reload(Host, NewOpts, _OldOpts) ->
    init_tables(Host, NewOpts).

depends(_Host, _Opts) ->
    [{mod_push, hard}].

mod_opt_type(enabled) ->
    econf:bool();
mod_opt_type(grace_period) ->
    econf:non_neg_int();
mod_opt_type(push_window) ->
    econf:non_neg_int();
mod_opt_type(sealed_window) ->
    econf:non_neg_int();
mod_opt_type(deferred_max) ->
    econf:non_neg_int();
mod_opt_type(unacked_message) ->
    econf:non_neg_int();
mod_opt_type(unacked_call) ->
    econf:non_neg_int();
mod_opt_type(stale_after) ->
    econf:non_neg_int();
mod_opt_type(read_push) ->
    econf:bool();
mod_opt_type(db_type) ->
    econf:enum([mnesia, sql]).

mod_options(Host) ->
    [{enabled, true}, {grace_period, 120}, {deferred_max, 120}, {push_window, 20}, {sealed_window, 60}, {unacked_message, 5}, {unacked_call, 2},
     {stale_after, 30}, {read_push, true}, {db_type, ejabberd_option:default_db(Host)}].

mod_doc() ->
    #{desc => ["Decides what another.im's devices are woken for and seals what "
	       "they are told; a plugin for mod_push (ejabberd/modules/mod_apush)."],
      opts => [{enabled,
		#{value => "true | false",
		  desc => "'false' leaves push to 'mod_push' alone: nothing is "
			  "decided, sealed or announced here. Only a push that "
			  "would cost a registration is not sent: one to an App "
			  "Server under one of this server's own hosts that is not "
			  "connected, and one of another.im's own registrations "
			  "at 'push.<host>', where another App Server may be. "
			  "The default is 'true'."}},
	       {grace_period,
		#{value => "Seconds",
		  desc => "For this long after the user read, wrote or typed in a "
			  "chat on one of their devices, while that device stays "
			  "connected and answering, the others are not woken for that "
			  "chat's messages (other chats are pushed at once): the push "
			  "is deferred to the period's end (or until that device goes) "
			  "and dropped if the user read the chat meanwhile. "
			  "'0' turns it off. The default is '120'."}},
	       {deferred_max,
		#{value => "Seconds",
		  desc => "A push the grace period deferred is dropped, not sent, "
			  "when its message is older than this by the time it would "
			  "go. The default is '120'."}},
	       {push_window,
		#{value => "Seconds",
		  desc => "After a message push, the next ones from the same chat to "
			  "the same registration are held for this long, and the "
			  "latest of them is pushed when it ends, unless the user "
			  "read or wrote there meanwhile. Calls are never held. "
			  "'0' turns it off. The default is '20'."}},
	       {sealed_window,
		#{value => "Seconds",
		  desc => "A device that asked for it (apushSealed) is woken for "
			  "encrypted messages in its mentions-only rooms, whose "
			  "mentions the server cannot read: at once, then once per "
			  "this long for all these rooms together (after ten in a row "
			  "once per 10 minutes). A message whose sender says that "
			  "somebody is mentioned wakes it at once. '0' turns it "
			  "all off. The default is '60'."}},
	       {unacked_message,
		#{value => "Seconds",
		  desc => "A message sent to a session with stream management that "
			  "the client has not acknowledged this long after is pushed, "
			  "the session marked away until the client acknowledges it. '0' turns it off. The default is '5'."}},
	       {unacked_call,
		#{value => "Seconds",
		  desc => "The same for a call. The default is '2'."}},
	       {stale_after,
		#{value => "Days",
		  desc => "Once a day, every push registration (any client's, every "
			  "host's) that no session has enabled for this many days is "
			  "deleted, as 'delete_old_push_sessions' does: a registration "
			  "is stored under the session enabling it, and the clients "
			  "enable on every connect. '0' turns it off. The default is '30'."}},
	       {read_push,
		#{value => "true | false",
		  desc => "When the user reads or writes a chat on one device, each "
			  "other device that asked for it (apushRead), was pushed a "
			  "message of that chat and has no active session is sent one "
			  "push of kind 'read', so that the chat's notice goes. "
			  "The default is 'true'."}},
	       {db_type,
		#{value => "mnesia | sql",
		  desc => "Where the iOS app's second registrations of a session "
			  "(siblings) are kept. The default is 'default_db'."}}]}.

%% The tables are shared by the hosts; entries live as long as the longest
%% grace period wants them (held_ms/4 checks the host's own).
init_tables(Host, Opts) ->
    Others = [grace_ms(H) || H <- ejabberd_option:hosts(), H /= Host,
			     gen_mod:is_loaded(H, ?MODULE)],
    Grace = lists:max([1000, gen_mod:get_opt(grace_period, Opts) * 1000 | Others]),
    ets_cache:new(?GRACE, [{max_size, infinity}, {life_time, Grace}, {cache_missed, false}]),
    ets_cache:new(?COUNTS, [{max_size, 100000}, {life_time, timer:hours(24 * 7)},
			    {cache_missed, false}]),
    ets_cache:new(?ROOMS, [{max_size, 10000}, {life_time, timer:minutes(10)},
			   {cache_missed, false}]),
    ets_cache:new(?NOTICED, [{max_size, 100000}, {life_time, timer:hours(24 * 7)},
			     {cache_missed, false}]),
    ets_cache:new(?READS, [{max_size, 100000}, {life_time, timer:hours(1)},
			   {cache_missed, false}]),
    ets_cache:new(?PUSHED_ID, [{max_size, 100000}, {life_time, timer:hours(24 * 7)},
			       {cache_missed, false}]),
    %% as long as a session's queue may hold a message for a push (a
    %% pending session's resume_timeout, a day on this deployment)
    ets_cache:new(?READ_AT, [{max_size, 100000}, {life_time, timer:hours(25)},
			     {cache_missed, false}]),
    ets_cache:new(?BRAKE, [{max_size, 100000}, {life_time, ?BRAKE_LIFE}, {cache_missed, false}]),
    ets_cache:new(?TOLD, [{max_size, 100000}, {life_time, timer:minutes(10)}, {cache_missed, false}]),
    ets_cache:new(?SENT, [{max_size, 100000}, {life_time, timer:minutes(10)}, {cache_missed, false}]),
    ets_cache:new(?BOOKMARKS, [{max_size, 100000}, {life_time, timer:minutes(1)}, {cache_missed, false}]),
    ets_cache:new(?CALLS, [{max_size, 10000}, {life_time, ?CALL_LIFE}, {cache_missed, false}]),
    ets_cache:new(?CALLS_ENDED, [{max_size, 10000}, {life_time, ?CALL_LIFE}, {cache_missed, false}]),
    ets_cache:new(?ASKED, [{max_size, 100000}, {life_time, ?ASKED_LIFE}, {cache_missed, false}]),
    ok.

grace_ms(Host) ->
    try mod_apush_opt(Host, grace_period) * 1000 catch _:_ -> 0 end.

deferred_max_ms(Host) ->
    try mod_apush_opt(Host, deferred_max) * 1000 catch _:_ -> 120000 end.

window_ms(Host) ->
    try mod_apush_opt(Host, push_window) * 1000 catch _:_ -> 0 end.

sealed_ms(Host) ->
    try mod_apush_opt(Host, sealed_window) * 1000 catch _:_ -> 0 end.

mod_apush_opt(Host, Opt) ->
    gen_mod:get_module_opt(Host, ?MODULE, Opt).

%%--------------------------------------------------------------------
%% What the user sends
%%--------------------------------------------------------------------
user_send_packet({#iq{type = set} = IQ, #{jid := JID} = State} = Acc) ->
    case push_request(IQ) of
	#push_enable{jid = PushJID, xdata = XData} = Enable ->
	    case {is_apush(XData), is_push_service(PushJID)} of
		{true, _} ->
		    bind_enable(IQ, Enable, JID, State);
		{false, true} ->
		    ?INFO_MSG("Refusing ~ts's push registration at ~ts: not an apush one",
			      [jid:encode(JID), jid:encode(PushJID)]),
		    refuse(IQ, State, <<"this push service takes apush registrations only">>);
		{false, false} ->
		    {IQ, maps:remove(apush_session, State)}
	    end;
	#push_disable{jid = PushJID, node = Node} = Disable ->
	    tell_owner(key(JID), disabled_here, [JID#jid.lserver, key(JID), jid:tolower(PushJID), Node]),
	    case disable_sibling(Disable, JID) of
		true -> answer(IQ, State);
		false -> Acc
	    end;
	false ->
	    roster_removed(IQ, JID),
	    {IQ, last_chat(note_activity(IQ, JID), State)}
    end;
user_send_packet({#message{} = Msg, #{jid := JID} = State}) ->
    call_answered(Msg, JID),
    [tell_owner(key(JID), sent_here, [key(JID), key(Room), Id])
     || #message{type = groupchat, id = Id, to = #jid{} = Room} <- [Msg], Id /= <<>>],
    Read = note_activity(Msg, JID),
    Busy = note_busy(Msg, State),
    {Msg, last_chat(Read ++ Busy, State)};
user_send_packet({#presence{type = T, to = #jid{} = To}, #{jid := JID}} = Acc)
  when T == subscribed; T == unsubscribed ->
    request_answered(JID, To),
    Acc;
user_send_packet({#presence{type = available, to = #jid{lresource = Nick} = To} = Pres, State}) when Nick /= <<>> ->
    {Pres, entering(key(To), xmpp:has_subtag(Pres, #muc{}), State)};
user_send_packet(Acc) ->
    Acc.

%% A roster item removed (RFC 6121 2.5.2: unsubscribe and unsubscribed
%% both ways) answers its subscription request too.
roster_removed(IQ, JID) ->
    try xmpp:try_subtag(IQ, #roster_query{}) of
	#roster_query{items = Items} ->
	    [request_answered(JID, J) || #roster_item{jid = J, subscription = remove} <- Items],
	    ok;
	false ->
	    ok
    catch _:_ ->
	    ok
    end.

push_request(IQ) ->
    try xmpp:try_subtag(IQ, #push_enable{}) of
	false -> xmpp:try_subtag(IQ, #push_disable{});
	Enable -> Enable
    catch _:_ ->
	    false
    end.

%% Whether a registration's form, as enabled or as mod_push stored it, is
%% apush's: it has a field only an apush client sets.
is_apush(#xdata{fields = Fields}) ->
    lists:any(fun(#xdata_field{var = V}) -> lists:member(V, ?CLIENT_FIELDS) end, Fields);
is_apush(_) ->
    false.

bind_enable(IQ, #push_enable{jid = PushJID, node = Node} = Enable, JID, State) ->
    case bind(Enable, JID) of
	{ok, #push_enable{xdata = Bound} = Enable1} ->
	    seen(JID, connected),
	    %% (the session's registration is ours: keep_session/3)
	    State1 = State#{apush_session => true},
	    replace(JID, PushJID, Node, field(<<"pushModule">>, Bound)),
	    case enable_sibling(Enable1, JID) of
		true -> answer(IQ, State1);
		false -> {IQ#iq{sub_els = [Enable1]}, State1}
	    end;
	{error, Text} ->
	    refuse(IQ, State, Text)
    end.

refuse(IQ, State, Text) ->
    ejabberd_router:route(xmpp:make_error(IQ, xmpp:err_bad_request(Text, IQ#iq.lang))),
    {drop, State}.

%% The same install's earlier registrations at the App Server go: the
%% account's apush ones with this resource and module under another node.
%% The client's token changed and it enabled the new one; the old would
%% stay until found dead or swept. Under the same node mod_push replaces
%% it itself. Nothing without a module: there is no telling the tokens apart.
replace(_JID, _PushJID, _Node, undefined) ->
    ok;
replace(#jid{luser = LUser, lserver = LServer, lresource = Resource} = JID, PushJID, Node, Module) ->
    Mod = gen_mod:db_mod(LServer, mod_push),
    case Mod:lookup_sessions(LUser, LServer, jid:tolower(PushJID)) of
	{ok, Clients} ->
	    lists:foreach(
	      fun({ID, _, N, X}) when N /= Node ->
		      case is_apush(X) andalso field(<<"apushResource">>, X) == Resource
			  andalso field(<<"pushModule">>, X) == Module of
			  true ->
			      ?INFO_MSG("Replacing ~ts's ~ts registration at ~ts: a new token",
					[jid:encode(JID), Module, jid:encode(PushJID)]),
			      mod_push:delete_session(LUser, LServer, ID);
			  false ->
			      ok
		      end;
		 (_) ->
		      ok
	      end, Clients);
	_ ->
	    ok
    end.

%% An apush enable as mod_push will store it: the account and resource
%% that sent it, the lists in normal form and within their limits, the key
%% and apushCalls checked.
bind(#push_enable{xdata = #xdata{fields = Fields0} = XData} = Enable, #jid{} = JID) ->
    Fields = [F || #xdata_field{var = V} = F <- Fields0,
		   V /= <<"apushAccount">>, V /= <<"apushResource">>,
		   V /= <<"apushMuted">>, V /= <<"apushMentionsOnly">>, V /= <<"apushQuiet">>],
    case {check_key(field(<<"apushEncryptionPublicKey">>, XData)),
	  lists:member(field(<<"apushCalls">>, XData), [undefined, <<"only">>, <<"also">>])} of
	{error, _} ->
	    {error, <<"apushEncryptionPublicKey must be 32 bytes in base64">>};
	{_, false} ->
	    {error, <<"apushCalls must be \"only\" or \"also\"">>};
	{ok, true} ->
	    Lists = [list_field(V, Parse, values(V, XData))
		     || {V, Parse} <- [{<<"apushMuted">>, fun parse_muted/1},
				       {<<"apushMentionsOnly">>, fun parse_mentions/1},
				       {<<"apushQuiet">>, fun parse_quiet/1}]],
	    Own = [text_field(<<"apushAccount">>, key(JID)),
		   text_field(<<"apushResource">>, JID#jid.lresource)],
	    {ok, Enable#push_enable{xdata = XData#xdata{fields = Fields ++ lists:append(Lists) ++ Own}}}
    end.

%% An enable or a disable done here: answered, and kept from mod_push.
answer(IQ, State) ->
    ejabberd_router:route(xmpp:make_iq_result(IQ)),
    {drop, State}.

%% An apush enable in a session that has an apush registration of another
%% node with this App Server is kept as its sibling (true), the node's
%% registrations of other sessions deleted, as mod_push deletes them for
%% its own. Any other is mod_push's (false). Either way what was kept of
%% the node goes, what was kept beside it in an earlier session, and the
%% same install's earlier token (this resource and module under another
%% node), as replace/4 drops it from mod_push's.
enable_sibling(#push_enable{jid = PushJID, node = Node, xdata = X},
	       #jid{luser = U, lserver = S, lresource = R}) ->
    Service = jid:tolower(PushJID),
    Rows = case (gen_mod:db_mod(S, mod_push)):lookup_sessions(U, S) of {ok, Rs} -> Rs; _ -> [] end,
    Own = case ejabberd_sm:get_session_sid(U, S, R) of
	      {Sid, _} -> [{N, Sid} || {T, P, N, RX} <- Rows, T == Sid, P == Service, is_apush(RX)];
	      none -> []
	  end,
    Module = field(<<"pushModule">>, X),
    Stale = fun(#apush_sibling{node = N, primary = P, id = I, xdata = SX}) ->
		    N == Node orelse (P == Node andalso not lists:keymember(I, 2, Own))
			orelse (Module /= undefined andalso field(<<"pushModule">>, SX) == Module
				andalso field(<<"apushResource">>, SX) == R)
	    end,
    case Own /= [] andalso not lists:keymember(Node, 1, Own) of
	true ->
	    [{Primary, ID} | _] = Own,
	    [mod_push:delete_session(U, S, T) || {T, _, N, _} <- Rows, N == Node],
	    update_siblings({U, S}, Stale, [#apush_sibling{us = {U, S}, id = ID, primary = Primary, node = Node,
							   service = Service, xdata = X}]);
	false ->
	    update_siblings({U, S}, Stale, []),
	    false
    end.

%% A disable of a sibling's node: forgotten (true). Any other is mod_push's.
disable_sibling(#push_disable{jid = PushJID, node = Node}, #jid{luser = U, lserver = S}) ->
    Service = jid:tolower(PushJID),
    Ours = fun(#apush_sibling{node = N, service = P}) -> N == Node andalso P == Service end,
    lists:any(Ours, siblings(U, S)) andalso update_siblings({U, S}, Ours, []).

%%--------------------------------------------------------------------
%% The siblings' store
%%--------------------------------------------------------------------
%% db_type mnesia: the apush_sibling table (a bag by account). db_type
%% sql: the apush_sibling table, made here when it is missing (as
%% mod_tombstones_sql makes its own; ejabberd/sql/modules.sql has the same
%% DDL), one row per sibling, push_id the session's id in microseconds.
%% An apush_sibling table Mnesia still has from before is copied in once:
%% the host's rows, deleted there, and the table with its last row when no
%% host keeps it in Mnesia.
init_siblings(_Host, mnesia) ->
    ejabberd_mnesia:create(?MODULE, apush_sibling,
			   [{disc_copies, [node()]}, {type, bag},
			    {attributes, record_info(fields, apush_sibling)}]);
init_siblings(Host, sql) ->
    {atomic, ok} = ejabberd_sql:sql_transaction(Host, fun() -> ejabberd_sql:sql_query_t(fun(DBType, _) -> [ejabberd_sql:sql_query_t(Q) || Q <- sql_lock(DBType) ++ sql_ddl()], ok end) end),
    case lists:member(apush_sibling, mnesia:system_info(tables)) of
	true -> migrate_siblings(Host);
	false -> ok
    end.

%% Nodes started at once on one PostgreSQL make the table one at a time (IF
%% NOT EXISTS alone races there: the later CREATE fails on pg_type), under
%% the lock ejabberd's own schema updates take (ejabberd-sql-schema-lock.patch).
sql_lock(DBType) -> [<<"SELECT pg_advisory_xact_lock(hashtext('ejabberd_sql_schema'))">> || DBType == pgsql].

sql_ddl() ->
    [<<"CREATE TABLE IF NOT EXISTS apush_sibling ("
       " username text NOT NULL,"
       " server_host text NOT NULL DEFAULT '',"
       " push_id bigint NOT NULL,"
       " prim text NOT NULL,"
       " node text NOT NULL,"
       " service text NOT NULL,"
       " xdata text NOT NULL)">>,
     <<"CREATE UNIQUE INDEX IF NOT EXISTS i_apush_sibling_sh_username_node_service"
       " ON apush_sibling (server_host, username, node, service)">>].

migrate_siblings(Host) ->
    ok = mnesia:wait_for_tables([apush_sibling], timer:minutes(1)),
    Rows = mnesia:dirty_match_object(#apush_sibling{us = {'_', Host}, _ = '_'}),
    {atomic, ok} = ejabberd_sql:sql_transaction(Host, fun() -> lists:foreach(fun sql_write/1, Rows) end),
    lists:foreach(fun mnesia:dirty_delete_object/1, Rows),
    ?INFO_MSG("~B push sibling(s) of ~ts copied from Mnesia into SQL", [length(Rows), Host]),
    drop_siblings_table([H || H <- ejabberd_option:hosts(), (catch mod_apush_opt(H, db_type)) == mnesia]).

%% Mnesia's table gone once it is empty and no host (Mnesia) keeps it.
drop_siblings_table(Mnesia) ->
    case Mnesia == [] andalso mnesia:table_info(apush_sibling, size) == 0 of
	true -> {atomic, ok} = mnesia:delete_table(apush_sibling), ok;
	false -> ok
    end.

db(Host) ->
    mod_apush_opt(Host, db_type).

siblings(LUser, LServer) ->
    siblings(db(LServer), LUser, LServer).

siblings(mnesia, LUser, LServer) ->
    mnesia:dirty_read(apush_sibling, {LUser, LServer});
siblings(sql, LUser, LServer) ->
    {selected, Rows} = ejabberd_sql:sql_query(LServer, sql_select(LUser, LServer)),
    sql_rows(LUser, LServer, Rows).

sql_select(LUser, LServer) ->
    ?SQL("select @(push_id)d, @(prim)s, @(node)s, @(service)s, @(xdata)s from apush_sibling"
	 " where username=%(LUser)s and %(LServer)H").

sql_rows(LUser, LServer, Rows) ->
    [#apush_sibling{us = {LUser, LServer}, id = misc:usec_to_now(Id), primary = Primary, node = Node,
		    service = jid:tolower(jid:decode(Service)),
		    xdata = xmpp:decode(fxml_stream:parse_element(X))}
     || {Id, Primary, Node, Service, X} <- Rows].

%% A sibling written in SQL, in a transaction: the one of its node and
%% App Server replaced.
sql_write(#apush_sibling{us = {LUser, LServer}, id = Id0, primary = Primary, node = Node,
			 service = Service0, xdata = X0}) ->
    Id = misc:now_to_usec(Id0),
    Service = jid:encode(Service0),
    X = fxml:element_to_binary(xmpp:encode(X0)),
    sql_delete(LUser, LServer, Node, Service),
    ejabberd_sql:sql_query_t(
      ?SQL_INSERT("apush_sibling",
		  ["username=%(LUser)s", "server_host=%(LServer)s", "push_id=%(Id)d",
		   "prim=%(Primary)s", "node=%(Node)s", "service=%(Service)s", "xdata=%(X)s"])).

sql_delete(LUser, LServer, Node, Service) ->
    ejabberd_sql:sql_query_t(
      ?SQL("delete from apush_sibling where username=%(LUser)s and node=%(Node)s"
	   " and service=%(Service)s and %(LServer)H")).

%% The account's siblings but those Drop picks, and New beside them: true.
update_siblings({_, LServer} = US, Drop, New) ->
    update_siblings(db(LServer), US, Drop, New).

update_siblings(mnesia, US, Drop, New) ->
    {atomic, ok} = mnesia:transaction(
		     fun() ->
			     [mnesia:delete_object(O) || O <- mnesia:read(apush_sibling, US), Drop(O)],
			     lists:foreach(fun mnesia:write/1, New)
		     end),
    true;
update_siblings(sql, {LUser, LServer}, Drop, New) ->
    {atomic, ok} = ejabberd_sql:sql_transaction(
		     LServer,
		     fun() ->
			     {selected, Rows} = ejabberd_sql:sql_query_t(sql_select(LUser, LServer)),
			     [sql_delete(LUser, LServer, N, jid:encode(P))
			      || #apush_sibling{node = N, service = P} = O <- sql_rows(LUser, LServer, Rows), Drop(O)],
			     lists:foreach(fun sql_write/1, New)
		     end),
    true.

remove_user(LUser, LServer) ->
    case db(LServer) of
	mnesia ->
	    mnesia:dirty_delete(apush_sibling, {LUser, LServer});
	sql ->
	    ejabberd_sql:sql_query(LServer, ?SQL("delete from apush_sibling where username=%(LUser)s and %(LServer)H")),
	    ok
    end.

%% The sweep's for siblings: those of a session older than Days go, as
%% mod_push's own registrations of it do (a sibling is made again by each
%% session's enables, under the session's id).
sweep_siblings(Host, Days) ->
    Cut = misc:now_to_usec(erlang:timestamp()) - Days * 86400 * 1000000,
    case db(Host) of
	mnesia ->
	    [mnesia:dirty_delete_object(O)
	     || #apush_sibling{id = Id} = O <- mnesia:dirty_match_object(#apush_sibling{us = {'_', Host}, _ = '_'}),
		misc:now_to_usec(Id) < Cut],
	    ok;
	sql ->
	    ejabberd_sql:sql_query(Host, ?SQL("delete from apush_sibling where push_id<%(Cut)d and %(Host)H")),
	    ok
    end.

%% The server's disco#info names https://ns.another.im/hints/0#sealed-signals: a signal
%% sealed in an OMEMO 2 envelope (no body beside it) is no push and no
%% count here (has_content/1), so libtacky may seal its receipts, markers
%% and reactions when both servers of a chat name it.
disco_features({error, _} = Acc, _From, _To, _Node, _Lang) ->
    Acc;
disco_features(Acc, _From, _To, <<>>, _Lang) ->
    Features = case Acc of
		   {result, Fs} -> Fs;
		   empty -> []
	       end,
    {result, ?SEALED_SIGNALS_FEATURES ++ Features};
disco_features(Acc, _From, _To, _Node, _Lang) ->
    Acc.

%% The account's disco#info, asked by the account itself, names
%% https://ns.another.im/push/apush/0 (as prosody/mod_apush does): what its
%% server does with an apush enable. A client whose App Server is a public
%% one, not this server's own, gives its key and lists only to a server
%% that names it: they stay here (public/1), and the summary goes sealed.
disco_account_features({error, _} = Acc, _From, _To, _Node, _Lang) ->
    Acc;
disco_account_features(Acc, #jid{luser = U, lserver = S}, #jid{luser = U, lserver = S}, <<>>, _Lang) ->
    Features = case Acc of
		   {result, Fs} -> Fs;
		   empty -> []
	       end,
    {result, [?NS_APUSH | [?NS_SEALED || sealed_ms(S) > 0]] ++ Features};
disco_account_features(Acc, _From, _To, _Node, _Lang) ->
    Acc.

check_key(undefined) ->
    ok;
check_key(B64) ->
    case catch base64:decode(B64) of
	<<_:32/binary>> -> ok;
	_ -> error
    end.

list_field(_Var, _Parse, []) ->
    [];
list_field(Var, Parse, Values) ->
    {Kept, _N, _Bytes} =
	lists:foldl(
	  fun(Value, {Acc, N, Bytes} = Same) ->
		  case N < ?MAX_ENTRIES andalso byte_size(Value) =< ?MAX_VALUE
		      andalso Parse(Value) of
		      {ok, V} when Bytes + byte_size(V) =< ?MAX_LIST ->
			  {[V | Acc], N + 1, Bytes + byte_size(V)};
		      _ ->
			  Same
		  end
	  end, {[], 0, 0}, Values),
    [#xdata_field{var = Var, type = 'list-multi', values = lists:reverse(Kept)} || Kept /= []].

text_field(Var, Value) ->
    #xdata_field{var = Var, values = [Value]}.

%% "<bare-jid>" or "<bare-jid> <until>", the until in unix seconds.
parse_muted(Value) ->
    case binary:split(Value, <<" ">>) of
	[J] ->
	    bare_key(J);
	[J, Until] ->
	    case {bare_key(J), parse_until(Until)} of
		{{ok, Key}, {ok, U}} -> {ok, <<Key/binary, " ", (integer_to_binary(U))/binary>>};
		_ -> error
	    end
    end.

parse_until(Until) when byte_size(Until) > 0, byte_size(Until) =< 20 ->
    case lists:all(fun(C) -> C >= $0 andalso C =< $9 end, binary_to_list(Until)) of
	true -> {ok, binary_to_integer(Until)};
	false -> error
    end;
parse_until(_) ->
    error.

%% "<room-bare-jid> <our-nick>"; the nick is all after the first space.
parse_mentions(Value) ->
    case binary:split(Value, <<" ">>) of
	[Room, Nick0] ->
	    case {bare_key(Room), catch jid:resourceprep(Nick0)} of
		{{ok, Key}, Nick} when is_binary(Nick), Nick /= <<>> ->
		    {ok, <<Key/binary, " ", Nick/binary>>};
		_ ->
		    error
	    end;
	_ ->
	    error
    end.

%% "<bare-jid>", or "<room-bare-jid> <our-nick>" for a room (apushQuiet):
%% a chat pushed quietly, the room's nick there to find a mention by.
parse_quiet(Value) ->
    case binary:split(Value, <<" ">>) of
	[_, _] -> parse_mentions(Value);
	[J] -> bare_key(J)
    end.

%% A bare JID as the lists keep it and a sender is compared: lower case,
%% the domain as an A-label, so that münchen.de and xn--mnchen-3ya.de are
%% one. A full JID is not a bare one.
bare_key(J) ->
    try jid:decode(J) of
	#jid{lresource = <<>>, lserver = S} = JID when S /= <<>> ->
	    {ok, key(JID)};
	_ ->
	    error
    catch _:_ ->
	    error
    end.

key(#jid{luser = U, lserver = S}) ->
    jid:encode({U, ascii(S), <<>>}).

ascii(Domain) ->
    case lists:all(fun(C) -> C < 128 end, binary_to_list(Domain)) of
	true -> Domain;
	false -> list_to_binary(idna:to_ascii(unicode:characters_to_list(Domain)))
    end.

%% Writing or reading a chat: the chat's grace period starts on this resource,
%% the chat's count starts over, the chat's notices elsewhere go (the
%% read push), for a chat that had a count, and its time is kept: a
%% message of the chat that came before it is pushed no more
%% (read_since/3). The chats, for last_chat/2.
note_activity(Pkt, JID) ->
    case read_or_written(Pkt) of
	[] -> [];
	Chats -> tell_owner(key(JID), activity, [JID, Chats]), Chats
    end.

%% The chat a session last read, wrote or typed in (apush_chat, carried
%% over to a resumed session): what its XEP-0352 <active/> holds
%% (csi_activity/2). A read position or a marker ({Key, Position}) names its chat.
last_chat([], State) -> State;
last_chat(Chats, State) ->
    Chat = case lists:last(Chats) of
	       {Key, _Sid} -> Key;
	       Key -> Key
	   end,
    State#{apush_chat => Chat}.

activity(#jid{lserver = LServer, lresource = Resource} = JID, Chats0) ->
    Account = key(JID),
    Moved = [moved(Account, C) || C <- Chats0],
    %% a position behind the newest message pushed reads up to the message
    %% it names, no further (read_up_to/3)
    [read_up_to(Account, Chat, At) || {stale, Chat, At} <- Moved, is_integer(At)],
    Chats = lists:usort([Chat || Chat <- Moved, is_binary(Chat)]),
    Counted = [Chat || Chat <- Chats, ets_cache:lookup(?COUNTS, {Account, Chat}) /= error],
    [ets_cache:delete(?COUNTS, {Account, Chat}) || Chat <- Chats],
    Now = erlang:system_time(millisecond),
    [ets_cache:update(?READ_AT, {Account, Chat}, {ok, Now}, fun() -> ok end) || Chat <- Chats],
    read_pushes(JID, Account, Counted),
    [cancel(LServer, Account, Chat) || Chat <- Chats],
    [busy(LServer, Account, Resource, Chat) || Chat <- Chats],
    ok.

%% A chat read_or_written/1 names: a chat's key, or {Key, Position} for
%% a XEP-0490 read position ({sid, StanzaId}) or a XEP-0333 <displayed/>
%% marker ({marker, Id}). One that names a message pushed before the
%% newest one pushed for the chat is stale (position/2): a device
%% publishing a read point it held already (a session's queue sent late,
%% a fresh stream republishing what the node had), or a marker for an
%% older message, read nothing since, and the notices of what came since
%% stay; the chat is read up to that message ({stale, Chat, At}).
moved(_Account, Chat) when is_binary(Chat) ->
    Chat;
moved(Account, {Chat, Position}) ->
    case position(Position, pushed(Account, Chat)) of
	read ->
	    Chat;
	{stale, At} ->
	    ?DEBUG("~ts's read position for ~ts (~p) is behind the message pushed: read up to it",
		   [Account, Chat, Position]),
	    {stale, Chat, At}
    end.

%% The messages pushed for the chat (pushed_add/2); a value kept by the
%% module before the list (one archive id) is that one.
pushed(Account, Chat) ->
    pushed_list(ets_cache:lookup(?PUSHED_ID, {Account, Chat})).

pushed_list({ok, L}) when is_list(L) -> L;
pushed_list({ok, Id}) when is_binary(Id) -> [{Id, undefined, undefined}];
pushed_list(_) -> [].

%% How many pushed messages a chat remembers (pushed_add/2).
-define(PUSHED_MAX, 16).

%% The messages pushed for a chat, oldest first, each {ArchiveId, Id, At}:
%% its archive's id, its own id and when it was pushed (unix ms).
pushed_add(Entry, Pushed) ->
    L = Pushed ++ [Entry],
    lists:nthtail(max(0, length(L) - ?PUSHED_MAX), L).

%% Whether a read position or a marker names a message older than the
%% newest one pushed ({stale, At}, At when that message was pushed, or
%% undefined when it is older than any remembered) or not (read). Archive
%% ids are compared as numbers when both are (ejabberd's own,
%% microseconds); otherwise (another server's room, a marker's message
%% id) by where the message stands among those pushed. A position that
%% names none of them is a read, as before. (XEP-0333 markers name only
%% messages that asked for one; the XEP-0490 position libtacky publishes
%% beside each marker names the newest of any.)
position(_Position, []) ->
    read;
position({sid, Sid}, Pushed) ->
    {Newest, _, _} = lists:last(Pushed),
    case {int(Sid), int(Newest)} of
	{S, N} when is_integer(S), is_integer(N) ->
	    case S < N of
		false -> read;
		true -> {stale, last_at([A || {Id, _, A} <- Pushed, (int(Id) /= undefined) andalso int(Id) =< S])}
	    end;
	_ ->
	    named(fun({Id, _, _}) -> Id == Sid end, Pushed)
    end;
position({marker, Id}, Pushed) ->
    named(fun({Aid, Mid, _}) -> Mid == Id orelse Aid == Id end, Pushed).

%% An id a sender used again names its newest message.
named(Names, Pushed) ->
    case lists:splitwith(fun(E) -> not Names(E) end, lists:reverse(Pushed)) of
	{_, []} -> read;
	{[], _} -> read;                         % the newest
	{_, [{_, _, At} | _]} -> {stale, At}
    end.

last_at([]) -> undefined;
last_at(Ats) -> lists:last(Ats).

int(B) when is_binary(B) ->
    try binary_to_integer(B) catch _:_ -> undefined end;
int(_) ->
    undefined.

%% A chat read up to a message pushed At: what came by then counts as read
%% (read_since/3), what came since does not.
read_up_to(Account, Chat, At) ->
    case ets_cache:lookup(?READ_AT, {Account, Chat}) of
	{ok, When} when When >= At -> ok;
	_ -> ets_cache:update(?READ_AT, {Account, Chat}, {ok, At}, fun() -> ok end)
    end.

%% The chats a stanza from the user reads or writes: a chat or groupchat
%% message with something in it or a <displayed/> marker, to its chat; a
%% XEP-0490 read position, to the chat its item names, with the stanza-id
%% it names ({Key, Id}; moved/2).
read_or_written(#message{type = T, to = #jid{} = To} = Msg) when T == chat; T == groupchat ->
    case {has_content(Msg), displayed_id(Msg)} of
	{true, _} -> [key(To)];
	{false, none} -> [];
	{false, <<>>} -> [key(To)];
	{false, Id} -> [{key(To), {marker, Id}}]
    end;
read_or_written(#iq{type = set} = IQ) ->
    try xmpp:try_subtag(IQ, #pubsub{}) of
	#pubsub{publish = #ps_publish{node = ?NS_MDS, items = Items}} ->
	    [case mds_id(Item) of
		 undefined -> K;
		 Sid -> {K, {sid, Sid}}
	     end || #ps_item{id = Id} = Item <- Items, {ok, K} <- [bare_key(Id)]];
	_ ->
	    []
    catch _:_ ->
	    []
    end;
read_or_written(_) ->
    [].

%% The stanza-id an XEP-0490 item names (<displayed><stanza-id id/>), or undefined.
mds_id(#ps_item{sub_els = Els0}) ->
    Els = [case E of #xmlel{} -> E; _ -> xmpp:encode(E) end || E <- Els0],
    case [Id || #xmlel{name = <<"displayed">>, children = Cs} = El <- Els, xmlns(El) == ?NS_MDS,
		#xmlel{name = <<"stanza-id">>} = S <- Cs,
		Id <- [fxml:get_tag_attr_s(<<"id">>, S)], Id /= <<>>] of
	[Id | _] -> Id;
	[] -> undefined
    end.

%% The id a XEP-0333 <displayed/> marker names (<<>> when none), or none.
displayed_id(Msg) ->
    case [El || #xmlel{name = <<"displayed">>} = El <- Msg#message.sub_els, xmlns(El) == ?NS_MARKERS] of
	[El | _] -> fxml:get_tag_attr_s(<<"id">>, El);
	[] -> none
    end.

%%--------------------------------------------------------------------
%% The read push
%%--------------------------------------------------------------------
%% The account read or wrote Chats on JID's resource: each registration
%% that asked for read pushes, made by another resource, whose session is
%% not active and that was pushed a message of the chat since its last
%% read push, gets one. Through
%% mod_push as any push (its answer handled as mod_push handles one), and
%% this module's hook, which seals the summary.
read_pushes(_JID, _Account, []) ->
    ok;
read_pushes(#jid{luser = U, lserver = S, lresource = R}, Account, Chats) ->
    case read_push_on(S) of
	false ->
	    ok;
	true ->
	    try
		Active = active_ids(U, S),
		Wants = fun(ID, X) -> wants_read(X) andalso field(<<"apushResource">>, X) /= R
					  andalso not lists:member(ID, Active)
			end,
		Regs = case (gen_mod:db_mod(S, mod_push)):lookup_sessions(U, S) of {ok, Cs} -> Cs; _ -> [] end,
		Own = [C || {ID, _, _, X} = C <- Regs, Wants(ID, X)],
		Sibs = [Sib || #apush_sibling{id = ID, xdata = X} = Sib <- siblings(U, S), Wants(ID, X)],
		%% the read's server time, the summary's t (S2)
		T = erlang:system_time(millisecond),
		lists:foreach(
		  fun(Chat) ->
			  [read_push({Chat, T}, fun() -> mod_push:notify(U, S, [C], none, recv) end)
			   || {_, P, N, _} = C <- Own, read_due({Account, Chat, P, N})],
			  [read_push({Chat, T}, fun() -> push_sibling(S, Sib, none) end)
			   || #apush_sibling{service = P, node = N} = Sib <- Sibs,
			      read_due({Account, Chat, P, N})]
		  end, Chats)
	    catch Class:Reason ->
		    ?WARNING_MSG("No read push for ~ts: ~p:~p", [Account, Class, Reason])
	    end
    end.

read_push(ChatT, Send) ->
    put(?READ, ChatT),
    try Send() after erase(?READ) end.

%% A registration that asked for read pushes: an apush one with apushRead,
%% and not PushKit's (calls only), which must never get anything else.
wants_read(X) ->
    is_apush(X) andalso lists:member(field(<<"apushRead">>, X), [<<"1">>, <<"true">>])
	andalso field(<<"apushCalls">>, X) /= <<"only">>.

%% Whether the registration (Key) gets a read push now: it was pushed a
%% message of the chat since its last read push. Taken, it is noted, and
%% the next needs another message pushed -- so at most one read push per
%% message push, and no time window: a window here held back the
%% withdrawal of a notice pushed after the last read push (prod
%% 2026-12-03: a read push at 20:12:43, a message push at 20:13:50 read
%% on the laptop at once, its read push only at 20:15:24, past the
%% 120 s window).
read_due(Key) ->
    case ets_cache:lookup(?NOTICED, Key) of
	error ->
	    false;
	_ ->
	    ets_cache:delete(?NOTICED, Key),
	    true
    end.

%% A message push sent to the registration (account, App Server, node) for
%% the chat: a read there may withdraw its notice.
note_pushed(#iq{to = To, sub_els = [#pubsub{publish = #ps_publish{node = Node}}]},
	    #{kind := message, account := Account, chat := Chat} = Summary) ->
    case {maps:get(archive_id, Summary, undefined), maps:get(id, Summary, undefined)} of
	{undefined, undefined} ->
	    ok;
	{Aid, Id} ->
	    Entry = {Aid, Id, maps:get(t, Summary, erlang:system_time(millisecond))},
	    Old = pushed(Account, Chat),
	    %% one message pushed to several devices is one entry
	    case (Aid /= undefined andalso lists:keymember(Aid, 1, Old))
		orelse (Aid == undefined andalso Id /= undefined andalso lists:keymember(Id, 2, Old)) of
		true -> ok;
		false -> ets_cache:update(?PUSHED_ID, {Account, Chat}, {ok, pushed_add(Entry, Old)}, fun() -> ok end)
	    end
    end,
    ets_cache:update(?NOTICED, {Account, Chat, jid:tolower(To), Node}, {ok, ok}, fun() -> ok end);
note_pushed(_IQ, #{kind := subscribe}) ->
    %% within subscribe_pushes/5, which put the counter; counted nowhere else
    case get(?SUBSCRIBE_SENT) of
	N when is_integer(N) -> put(?SUBSCRIBE_SENT, N + 1);
	undefined -> ok
    end;
note_pushed(_IQ, _Summary) ->
    ok.

%% The push ids of the account's active sessions: online, neither pending
%% nor marked away.
active_ids(U, S) ->
    [ID || {_, Info} <- ejabberd_sm:get_user_info(U, S), {push_id, ID} <- Info,
	   not proplists:get_bool(?AWAY, Info)].

read_push_on(Host) ->
    try mod_apush_opt(Host, read_push) catch _:_ -> false end.

%% The session (this process) is pending or does not answer: marked away
%% in its info, for the read push and the grace period (held_ms/4 counts no
%% activity of a session away); a resumed session is a new one. The
%% account's pushes the grace period deferred are looked at again: the
%% user may have been busy on this very session.
mark_away(#{jid := #jid{luser = U, lserver = S, lresource = R} = JID} = State) ->
    ejabberd_sm:set_user_info(U, S, R, ?AWAY, true),
    recheck(S, key(JID)),
    State#{?AWAY => true};
mark_away(State) ->
    State.

%% sm_remove_connection_hook: a session closed (gone, or replaced by its
%% resumption): the grace period's deferred pushes looked at again, as
%% for a session marked away.
session_closed(_SID, #jid{lserver = S} = JID, _Info) ->
    recheck(S, key(JID)).

%%--------------------------------------------------------------------
%% The call-end push
%%--------------------------------------------------------------------
%% A call pushed to a registration (the push about to go, IQ): the
%% account's call id remembered with the caller and the registration, for
%% the call-end push.
note_call(#iq{to = To, sub_els = [#pubsub{publish = #ps_publish{node = Node}}]}, Reg,
	  #{kind := call, account := Account, chat := Caller, id := Sid}) when Sid /= <<>> ->
    This = {jid:tolower(To), Node, field(<<"apushResource">>, Reg)},
    note_ring(Account, Caller, Sid, fun(Rs) -> [This | lists:delete(This, Rs)] end);
note_call(_IQ, _Reg, _Summary) ->
    ok.

%% The call remembered, its registrations changed by F.
note_ring(Account, Caller, Sid, F) ->
    Regs = case ets_cache:lookup(?CALLS, {Account, Sid}) of
	       {ok, {Caller, Rs}} -> F(Rs);
	       _ -> F([])
	   end,
    ets_cache:update(?CALLS, {Account, Sid}, {ok, {Caller, Regs}}, fun() -> ok end),
    ok.

%% The JMI element of a message that ends a call, and the call's id:
%% {Name, Id}, or false.
call_end_el(#message{type = T}) when T == error; T == groupchat ->
    false;
call_end_el(#message{sub_els = Els}) ->
    case [{N, fxml:get_tag_attr_s(<<"id">>, El)}
	  || #xmlel{name = N} = El <- top(Els), xmlns(El) == ?NS_JMI,
	     lists:member(N, [<<"proceed">>, <<"accept">>, <<"reject">>, <<"retract">>, <<"finish">>])] of
	[{_, Id} = End | _] when Id /= <<>> -> End;
	_ -> false
    end.

%% The account answered or declined a call on JID's resource: the call's
%% other registrations are told.
call_answered(Msg, #jid{lserver = LServer, lresource = R} = JID) ->
    case call_end_el(Msg) of
	{N, Sid} when N == <<"proceed">>; N == <<"accept">>; N == <<"reject">> ->
	    call_ended(LServer, key(JID), Sid, any, elsewhere, R);
	_ ->
	    ok
    end.

%% A stanza reaching one of the account's sessions (a pending one too).
user_receive_packet({#message{} = Pkt0, #{jid := JID} = State}) ->
    Pkt = mark_old(Pkt0, JID, State),
    call_retracted(Pkt, JID),
    room_line(Pkt, State),
    erase(?WENT),	% what mod_push makes of it next (keep_session/3)
    %% to a session asleep mod_push pushes it next: not our own line, nor history
    case State of
	#{mgmt_state := pending, apush_session := true} -> put(?OWN_LINE, is_history(Pkt) orelse is_own_line(Pkt, JID, State));
	_ -> erase(?OWN_LINE)
    end,
    {Pkt, entered(Pkt, State)};
user_receive_packet({#presence{type = T, from = #jid{lresource = Nick} = From} = Pres, State} = Acc)
  when Nick /= <<>>, (T == available orelse T == unavailable) ->
    case xmpp:get_subtag(Pres, #muc_user{}) of
	#muc_user{status_codes = Codes} ->
	    %% (303: a new nick, its presence comes next)
	    case lists:member(110, Codes) andalso not lists:member(303, Codes) of
		true -> {Pres, own_place(T, key(From), Nick, Pres, State)};
		false -> Acc
	    end;
	false ->
	    Acc
    end;
user_receive_packet(Acc) ->
    Acc.

%% The rooms this session enters: {our nick, our occupant id, whether the
%% room's history may still come}. Begun as the session sends its presence
%% there, with nothing known of us: nobody else can add one. A presence with
%% <x muc/> asks for the history (once more: the room was restarted, or gave
%% us up). No more than ?MAX_ROOMS.
entering(Room, Asks, State) ->
    case maps:get(apush_rooms, State, #{}) of
	#{Room := {Nick, Id, _}} = Rooms when Asks -> State#{apush_rooms => Rooms#{Room => {Nick, Id, true}}};
	#{Room := _} -> State;
	Rooms when map_size(Rooms) < ?MAX_ROOMS -> State#{apush_rooms => Rooms#{Room => {none, <<>>, true}}};
	_ -> State
    end.

%% Who we are there, by the room's own word (the self-presence, status 110).
own_place(available, Room, Nick, Pres, #{apush_rooms := Rooms} = State) when is_map_key(Room, Rooms) ->
    #{Room := {_, _, Entering}} = Rooms,
    Id = case xmpp:get_subtag(Pres, #occupant_id{}) of
	     #occupant_id{id = I} when byte_size(I) =< ?ID_MAX -> I;
	     _ -> <<>>
	 end,
    State#{apush_rooms => Rooms#{Room => {Nick, Id, Entering}}};
own_place(unavailable, Room, _Nick, _Pres, #{apush_rooms := Rooms} = State) ->
    State#{apush_rooms => maps:remove(Room, Rooms)};
own_place(_Type, _Room, _Nick, _Pres, State) ->
    State.

%% A room sends its history and then its subject as one enters (XEP-0045): with
%% the subject the session has entered.
entered(#message{type = groupchat, from = #jid{} = From, subject = [_ | _], body = []}, #{apush_rooms := Rooms} = State) ->
    Room = key(From),
    case Rooms of
	#{Room := {Nick, Id, true}} -> State#{apush_rooms => Rooms#{Room => {Nick, Id, false}}};
	_ -> State
    end;
entered(_Msg, State) ->
    State.

%% A room's line reached this session of the account: to it as an occupant,
%% or in a wrapper at the account's address (a room gives a member none
%% while any device of his is an occupant, and mod_push pushes a wrapper
%% only when nobody is online). It is decided for the account's phones with
%% no session too, as a direct message is: a desktop that merely stands in the
%% room, left on, made them silent. One that is used holds it, by the grace
%% period. Once per registration, whichever way and session comes first
%% (told/3). Not the history the room sends as one enters (a <delay/> of the
%% room's own; until the room has sent its subject any, since some name the
%% author in it; afterwards anybody may put one into his line), nor our own line.
%% Asked of the database only when mod_push's cache has nothing of the
%% account, and then not by this session, whose stanzas would wait.
room_line(#message{type = T} = Pkt, State) when T == groupchat; T == normal; T == headline ->
    #{jid := #jid{luser = LUser, lserver = LServer} = JID} = State,
    case catch ets_cache:lookup(push_cache, {LUser, LServer}) of
	{ok, []} -> ok;
	{ok, Found} -> room_line(Pkt, JID, State, Found);
	_ -> is_room_line(Pkt, JID, State) andalso room_line_aside(Pkt, JID, maps:with([apush_rooms], State))
    end;
room_line(_Pkt, _State) ->
    ok.

room_line(Pkt, #jid{luser = LUser, lserver = LServer} = JID, State, Found) ->
    case [C || {_, _, _, X} = C <- Found, is_apush(X)] of
	[] ->
	    ok;
	Ours ->
	    %% (by the resource too: a phone just come has not enabled yet)
	    Sessions = ejabberd_sm:get_user_info(LUser, LServer),
	    Online = [ID || {_, Info} <- Sessions, {push_id, ID} <- Info],
	    case [C || {ID, _, _, X} = C <- Ours, not lists:member(ID, Online),
		       not lists:keymember(field(<<"apushResource">>, X), 1, Sessions)] of
		[_ | _] = Free ->
		    [mod_push:notify(LUser, LServer, [C], Pkt, recv)
		     || is_room_line(Pkt, JID, State), {_, _, _, X} = C <- Free, knows_room(X, JID, Pkt)];
		[] ->
		    ok
	    end
    end.

%% The same in a process of its own, given what it needs of the session and
%% not its queue: the registrations into the cache, as mod_push itself would.
room_line_aside(Pkt, #jid{luser = LUser, lserver = LServer} = JID, Rooms) ->
    spawn(fun() ->
		  Mod = gen_mod:db_mod(LServer, mod_push),
		  case ets_cache:lookup(push_cache, {LUser, LServer}, fun() -> Mod:lookup_sessions(LUser, LServer) end) of
		      {ok, Found} -> room_line(Pkt, JID, Rooms, Found);
		      _ -> ok
		  end
	  end).

%% Whether it is a room's line, somebody else's and new.
is_room_line(Pkt, JID, State) ->
    case event(Pkt, key(JID)) of
	{Kind, #message{type = groupchat, from = From, meta = Meta} = Msg} when Kind == message; Kind == change ->
	    Place = maps:get(key(From), maps:get(apush_rooms, State, #{}), none),
	    not is_old(Pkt, Msg, Place) andalso not is_ours(Msg, From#jid.lresource, Meta, key(JID), Place);
	_ ->
	    false
    end.

%% Msg is the room's message Pkt is or holds.
is_old(Pkt, #message{from = From} = Msg, Place) ->
    Delays = [By || #delay{from = By} <- xmpp:get_subtags(Msg, #delay{})],
    case Place of
	{_, _, true} when Pkt#message.type == groupchat -> Delays /= [];
	_ -> lists:member(jid:remove_resource(From), Delays) orelse was_kept(Pkt)
    end.

%% A room's old line is marked as it reaches the session, which knows by then
%% whether it is entering: `history`, or `kept` by this server (was_kept/1).
%% The checks of what the client did not acknowledge (unacked/2,
%% c2s_session_pending/1) see it later, and took it for a new one
%% (2026-12-25: a desktop signed in, busy with its catch-up, and the phone
%% was woken for a mention twenty minutes old).
mark_old(Pkt, JID, State) ->
    case xmpp:has_subtag(Pkt, #delay{}) andalso unwrap(Pkt, key(JID)) of
	#message{type = groupchat, from = #jid{} = From} = Msg ->
	    case is_old(Pkt, Msg, maps:get(key(From), maps:get(apush_rooms, State, #{}), none)) of
		true when Pkt#message.type == groupchat -> xmpp:put_meta(Pkt, apush_old, history);
		true -> xmpp:put_meta(Pkt, apush_old, kept);
		false -> Pkt
	    end;
	_ ->
	    Pkt
    end.

is_history(#message{meta = #{apush_old := history}}) -> true;
is_history(_) -> false.

is_kept(#message{meta = #{apush_old := kept}}) -> true;
is_kept(_) -> false.

%% A wrapper this server kept for the account while nobody was online
%% (mod_offline, whose <delay/> is of the server itself): the phones were
%% told when it came.
was_kept(#message{type = groupchat}) ->
    false;
was_kept(Pkt) ->
    lists:any(fun(#delay{from = #jid{luser = <<>>, lserver = Host}}) -> lists:member(Host, ejabberd_option:hosts());
		 (_) -> false
	      end, xmpp:get_subtags(Pkt, #delay{})).

is_ours(_Msg, _Nick, #{muc_sender_real_jid := #jid{} = Sender}, Account, _Place) ->
    key(Sender) == Account;
is_ours(_Msg, _Nick, _Meta, _Account, none) ->
    false;
is_ours(_Msg, Nick, _Meta, _Account, {Nick, _, _}) ->
    true;
is_ours(Msg, _Nick, _Meta, _Account, {_, Id, _}) ->
    Id /= <<>> andalso case xmpp:get_subtag(Msg, #occupant_id{}) of
			   #occupant_id{id = Id} -> true;
			   _ -> false
		       end.

%% A room's line in a session's queue that the account wrote itself. The
%% queue holds presences and iqs too.
is_own_line(#message{} = Pkt, JID, State) ->
    case unwrap(Pkt, key(JID)) of
	#message{type = groupchat, from = #jid{lresource = Nick} = From, meta = Meta} = Msg ->
	    is_ours(Msg, Nick, Meta, key(JID), maps:get(key(From), maps:get(apush_rooms, State, #{}), none));
	_ ->
	    false
    end;
is_own_line(_Pkt, _JID, _State) ->
    false.

%% Whether the phone's app knows the room an occupant's line is from: on one
%% of the registration's lists, or bookmarked. Somebody looks into a large
%% room with another client, and the phone must not start to ring. A wrapper
%% comes for a member's sake: known.
knows_room(Reg, JID, #message{type = groupchat, from = From}) ->
    Room = key(From),
    lists:any(fun(Field) -> lists:any(fun(V) -> hd(binary:split(V, <<" ">>)) == Room end, values(Field, Reg)) end,
	      [<<"apushMuted">>, <<"apushMentionsOnly">>, <<"apushQuiet">>])
	orelse is_bookmarked(JID, Room);
knows_room(_Reg, _JID, _Pkt) ->
    true.

%% A line the account sent into a room, from any device: its echo is ours.
sent_here(Account, Room, Id) ->
    ets_cache:insert(?SENT, {Account, Room, Id}, ok, [node()]).

%% On the account's node: whether the registration was told of this room's
%% line already (or it is our own), and it is told now. The line by the
%% room's own stanza-id, else by its sender and id, or what is in it
%% (another's stanza-id could be the same in every line).
told(#iq{to = To, sub_els = [#pubsub{publish = #ps_publish{node = Node}}]}, Account, Pkt) ->
    case Pkt /= none andalso get(?TRAILING) /= true andalso event(Pkt, Account) of
	{_, #message{type = groupchat, from = From, id = Id} = Msg} ->
	    Room = key(From),
	    Line = case [I || #stanza_id{by = #jid{lresource = <<>>} = By, id = I} <- xmpp:get_subtags(Msg, #stanza_id{}), key(By) == Room] of
		       [I | _] -> I;
		       [] when Id /= <<>> -> {From#jid.lresource, Id};
		       [] -> {From#jid.lresource, erlang:phash2({Msg#message.body, top(Msg#message.sub_els)})}
		   end,
	    ets_cache:lookup(?SENT, {Account, Room, Id}) /= error
		%% (no table, the code loaded without a restart: not told)
		orelse ets:info(?TOLD, size) /= undefined andalso
		not ets_cache:insert_new(?TOLD, {Account, jid:tolower(To), Node, Room, Line}, ok, [node()]);
	_ ->
	    false
    end.

%% A stanza for the account with no session to take it.
offline_message({_, #message{to = #jid{} = To} = Pkt} = Acc) ->
    call_retracted(Pkt, To),
    Acc;
offline_message(Acc) ->
    Acc.

%% The caller's retract (or finish) of a call to the account (To), a
%% carbon of it too.
call_retracted(Pkt, #jid{lserver = LServer} = To) ->
    #message{from = From} = Msg = own_carbon(Pkt, key(To)),
    case {call_end_el(Msg), From} of
	{{<<"retract">>, Sid}, #jid{}} -> call_ended(LServer, key(To), Sid, key(From), retracted, none);
	{{<<"finish">>, Sid}, #jid{}} -> call_ended(LServer, key(To), Sid, key(From), elsewhere, none);
	_ -> ok
    end.

%% The account's call Sid is over: if it was pushed (and, for the caller's
%% word, From is its caller), its registrations but those of resource
%% Except get the call-end push, once: the first to take the call sends,
%% and it is forgotten.
call_ended(LServer, Account, Sid, From, Reason, Except) ->
    tell_owner(Account, call_ended_here, [LServer, Account, Sid, From, Reason, Except]).

call_ended_here(LServer, Account, Sid, From, Reason, Except) ->
    Key = {Account, Sid},
    case ets_cache:lookup(?CALLS, Key) of
	{ok, {Caller, Regs}} when From == any; From == Caller ->
	    case ets_cache:insert_new(?CALLS_ENDED, Key, ok, [node()]) of
		true ->
		    ets_cache:delete(?CALLS, Key),
		    Summary = #{v => 2, kind => callend, account => Account, chat => Caller,
				id => Sid, reason => Reason, t => erlang:system_time(millisecond)},
		    callend_pushes(LServer, Summary, [{P, N} || {P, N, R} <- Regs, R /= Except]);
		false ->
		    ok
	    end;
	_ ->
	    ok
    end.

%% The push to each of Regs ({App Server, node}) as it is stored now,
%% through mod_push (a sibling's as a sibling's) and this hook, marked.
%% PushKit's (calls only) not while its session is active: a VoIP push
%% must be reported as a call, and that app hears the end itself.
callend_pushes(_LServer, _Summary, []) ->
    ok;
callend_pushes(LServer, #{account := Account} = Summary, Regs) ->
    U = user(Account),
    put(?CALLEND, Summary),
    try
	Active = active_ids(U, LServer),
	Wants = fun(ID, P, N, X) ->
			lists:member({P, N}, Regs)
			    andalso not (field(<<"apushCalls">>, X) == <<"only">> andalso lists:member(ID, Active))
		end,
	{ok, Cs} = (gen_mod:db_mod(LServer, mod_push)):lookup_sessions(U, LServer),
	[mod_push:notify(U, LServer, [C], none, recv) || {ID, P, N, X} = C <- Cs, Wants(ID, P, N, X)],
	[push_sibling(LServer, Sib, none)
	 || #apush_sibling{id = ID, service = P, node = N, xdata = X} = Sib <- siblings(U, LServer),
	    Wants(ID, P, N, X)],
	ok
    catch Class:Reason ->
	    ?WARNING_MSG("No call-end push for ~ts: ~p:~p", [Account, Class, Reason])
    after
	erase(?CALLEND)
    end.

%% The call-end push's: the summary as made, for a registration that
%% names its account. PushKit's (calls only) too: the call was pushed
%% there, and the app ends the ring it holds (callend_pushes/3 leaves out
%% one whose session is active).
callend_verdict(undefined, _Reg, _Summary) ->
    {drop, <<"the registration names no account">>};
callend_verdict(_Account, _Reg, Summary) ->
    {push, Summary}.

%%--------------------------------------------------------------------
%% The subscription request
%%--------------------------------------------------------------------
%% A presence subscription request reaches the account's available
%% sessions only (ejabberd_sm routes it to those with a priority): with
%% none, nothing is routed, nothing goes offline (a presence is no
%% message) and mod_push hears of nothing; mod_roster keeps it pending and
%% sends it again at the next login. So here, after mod_roster's verdict
%% (true: a new pending request, not one already pending, not from a
%% contact the account lets see its presence already, not pre-approved,
%% which ejabberd answers itself; a blocked sender never gets this far,
%% ejabberd_sm checked the account's privacy list first), each apush
%% registration of the account whose session is not active (none online,
%% one pending, one not answering) is pushed one summary of kind
%% `subscribe`. Once per requester: another request from them (asked,
%% cancelled and asked again) is not pushed for ?ASKED_LIFE, unless the
%% user answered meanwhile. In memory on the account's node, as the counts.
roster_in_subscription(true, #presence{type = subscribe, from = #jid{}, to = #jid{} = To} = Pres) ->
    tell_owner(key(To), subscription_request, [Pres]),
    true;
roster_in_subscription(Acc, _Pres) ->
    Acc.

subscription_request(#presence{from = From, to = #jid{luser = U, lserver = S} = To} = Pres) ->
    Account = key(To),
    Requester = key(From),
    case Requester /= Account andalso ets_cache:lookup(?ASKED, {Account, Requester}) == error of
	true ->
	    Roster = mod_roster:get_roster(U, S),
	    case asked_first(Roster, From) orelse transport_user(Roster, From) of
		true -> ok;
		false -> asked(Account, Requester, subscribe_pushes(U, S, Account, Pres, Roster))
	    end;
	false ->
	    ok
    end.

%% A request is "pushed" once a push went: none sent (every session
%% active, or each registration's verdict a drop) leaves the next request
%% from them to be pushed.
asked(_Account, _Requester, 0) ->
    ok;
asked(Account, Requester, _Sent) ->
    ets_cache:insert(?ASKED, {Account, Requester}, ok, [node()]).

%% Whether the user asked From first: the roster item, as mod_roster just
%% left it, has subscription to (or both) or an ask out (pending out, or
%% both ways). The request answers the user's own, and the client accepts
%% it with no question (libtacky's ExpectsAsk), so there is nothing to
%% push.
asked_first(Roster, From) ->
    Bare = jid:tolower(jid:remove_resource(From)),
    lists:any(fun(#roster{jid = J, subscription = Sub, ask = Ask}) ->
		      J == Bare andalso (lists:member(Sub, [to, both]) orelse lists:member(Ask, [out, both]))
	      end, Roster).

%% Whether From is a user of a transport the user is subscribed to
%% (XEP-0100): a gateway asks for the user's presence on each of its
%% contacts' behalf, and the client approves those with no question
%% (libtacky's TransportAsks), so there is nothing to push. The
%% transport: From's domain in the roster at to or both, and a component
%% of this server, not one of its hosts -- the server's stand-in for
%% libtacky's disco identity check, so a federated server the user
%% happens to be subscribed to makes nobody there a transport's user.
transport_user(_Roster, #jid{luser = <<>>}) ->
    false;
transport_user(Roster, #jid{lserver = Domain}) ->
    lists:any(fun(#roster{jid = J, subscription = Sub}) ->
		      J == {<<>>, Domain, <<>>} andalso lists:member(Sub, [to, both])
	      end, Roster)
	andalso ejabberd_router:is_my_route(Domain)
	andalso not lists:member(Domain, ejabberd_option:hosts()).

%% The user answered From's request (subscribed or unsubscribed, or
%% removed the item): the next request from them is pushed again.
request_answered(JID, To) ->
    Account = key(JID),
    tell_owner(Account, request_answered_here, [Account, key(To)]).

request_answered_here(Account, Requester) ->
    ets_cache:delete(?ASKED, {Account, Requester}).

%% The push to each apush registration of the account whose session is
%% not active, through mod_push (a sibling's as a sibling's) and this
%% hook, marked: an active app shows the request itself. How many went.
subscribe_pushes(U, S, Account, Pres, Roster) ->
    put(?SUBSCRIBE, {Pres, Roster}),
    put(?SUBSCRIBE_SENT, 0),
    try
	Active = active_ids(U, S),
	Wants = fun(ID, X) -> is_apush(X) andalso not lists:member(ID, Active) end,
	Regs = case (gen_mod:db_mod(S, mod_push)):lookup_sessions(U, S) of {ok, Cs} -> Cs; _ -> [] end,
	[mod_push:notify(U, S, [C], Pres, recv) || {ID, _, _, X} = C <- Regs, Wants(ID, X)],
	[push_sibling(S, Sib, Pres) || #apush_sibling{id = ID, xdata = X} = Sib <- siblings(U, S), Wants(ID, X)],
	get(?SUBSCRIBE_SENT)
    catch Class:Reason ->
	    ?WARNING_MSG("No subscription request push for ~ts: ~p:~p", [Account, Class, Reason]),
	    get(?SUBSCRIBE_SENT)
    after
	erase(?SUBSCRIBE),
	erase(?SUBSCRIBE_SENT)
    end.

%% The request's push: not to PushKit's (calls only), not when the
%% requester is muted on the device, nor in the requester's chat's grace
%% period (the user is in that chat on another device, which shows the
%% request). Not held by the
%% window, nor a mention in a mentions-only room: one push per request.
subscribe_verdict(undefined, _LServer, _Reg, _Pres, _Roster) ->
    {drop, <<"the registration names no account">>};
subscribe_verdict(Account, LServer, Reg, #presence{from = From} = Pres, Roster) ->
    Requester = key(From),
    case field(<<"apushCalls">>, Reg) == <<"only">> of
	true ->
	    {drop, <<"a subscription request, and the registration takes only calls">>};
	false ->
	    case is_muted(Requester, values(<<"apushMuted">>, Reg), erlang:system_time(second)) of
		true ->
		    {drop, <<"the requester is muted">>};
		false ->
		    case held(Account, Requester, field(<<"apushResource">>, Reg), LServer) of
			true -> {drop, <<"grace period: the user is in this chat on another device">>};
			false -> {push, subscribe_summary(Account, Pres, Roster)}
		    end
	    end
    end.

%% The requester's bare JID as the chat, the name the user's roster gives
%% them (mod_roster took the request's XEP-0172 nick for it, if there was
%% one) or the nick, and the request's <status/> text, at most ?STATUS_MAX
%% characters; name and status absent when there is none. The roster
%% is the one roster_in_subscription read.
subscribe_summary(Account, #presence{from = From, status = Status} = Pres, Roster) ->
    with(status, status_text(xmpp:get_text(Status)),
	 with(name, capped(roster_name(Roster, From, Pres)),
	      #{v => 2, kind => subscribe, account => Account, chat => key(From)})).

%% The first ?STATUS_MAX characters of a request's <status/> text;
%% none if it is not UTF-8 (the parser lets none through): string:slice
%% refuses bytes that are not ({badarg, _}), characters_to_binary a code
%% point that is none ({error, ...}).
status_text(Text) ->
    try unicode:characters_to_binary(string:slice(Text, 0, ?STATUS_MAX)) of
	B when is_binary(B) -> B;
	_ -> undefined
    catch error:_ -> undefined
    end.

%%--------------------------------------------------------------------
%% A stanza not acknowledged
%%--------------------------------------------------------------------
%% A message or call sent to a session with stream management is checked
%% unacked_message (unacked_call) seconds later: if the client has not
%% acknowledged it by then (it is still in the session's queue), it is
%% pushed, the session marked away first (mark_away/1: what the user did
%% on it no longer holds the account's other devices, push review S1) and
%% otherwise left as it is. A phone's app the system froze or
%% cut off keeps a connection that looks open until ack_timeout or
%% mod_ping end it; a client that is fine acknowledges at once, and a push
%% it gets anyway is dropped by the app (the summary's id). One check per
%% session, armed at the earliest due and covering every stanza sent up to
%% the newest; the stanzas pushed are remembered by their number, so that
%% neither a later check nor the session's going pending pushes them
%% again. Pushed to the session's own registration when it enabled push,
%% else to the account's that no online session made (mod_push's archive
%% hook pushed those already for an archived chat message); apush
%% registrations only, under every rule of push_send_notification/2. Not
%% what the account sent itself, a carbon either way, nor a room's echo of
%% our own message. A session without stream management, or held for
%% resumption (mod_push's), is not checked.
c2s_handle_send(#{mgmt_state := active, mgmt_stanzas_out := N, jid := JID,
		  lserver := LServer} = State0, #message{} = Pkt, ok) ->
    State = answered(State0),
    case unacked_ms(LServer, ack_kind(Pkt, JID)) of
	0 -> State;
	Ms -> arm(State, N, Ms)
    end;
c2s_handle_send(#{mgmt_state := pending, push_enabled := true, apush_session := true, mgmt_queue := Queue} = State, _Pkt, _Result) ->
    case p1_queue:len(Queue) of
	N when N > 0, N rem ?QUEUE_WAKE == 0 -> queue_wake(State);
	_ -> ok
    end,
    State;
c2s_handle_send(State, _Pkt, _Result) ->
    State.

%% What makes no loud push leaves a sleeping session its day
%% (keep_session/3), and is queued for it meanwhile: some 24 MB for 1000
%% OMEMO lines of a room of 30 devices, and past 5000 stanzas
%% (max_ack_queue) mod_stream_mgmt ends the session, and the phone is out of
%% its rooms. A registration that is woken sealed is woken for it, once per
%% 1000: it connects and takes them. The brake counts it as a wake for a line
%% with no sign; with the brake on none goes, the phone was woken just before.
queue_wake(#{jid := #jid{luser = LUser, lserver = LServer}} = State) ->
    case registrations(State) of
	{own, [{_, _, _, X} = Client]} ->
	    put(?FULL, true),
	    try wants_sealed(X, LServer) andalso mod_push:notify(LUser, LServer, [Client], none, recv)
	    after erase(?FULL)
	    end;
	_ ->
	    ok
    end.

%% A session marked away for want of an ack (unacked/2) is active again
%% once the client has acknowledged all that was pushed.
answered(#{?AWAY := true, mgmt_queue := Queue, jid := #jid{luser = U, lserver = S, lresource = R}} = State) ->
    Done = maps:get(apush_pushed, State, -1),
    case lists:any(fun({Num, _, _}) -> Num =< Done end, p1_queue:to_list(Queue)) of
	true ->
	    State;
	false ->
	    ejabberd_sm:del_user_info(U, S, R, ?AWAY),
	    maps:remove(?AWAY, State)
    end;
answered(State) ->
    State.

c2s_handle_info(#{apush_ack := {N, _, TRef}} = State, {timeout, TRef, apush_ack}) ->
    {stop, unacked(maps:remove(apush_ack, State), N)};
c2s_handle_info(State, {timeout, _, apush_ack}) ->
    {stop, State};
c2s_handle_info(State, _Info) ->
    State.

%% `call`, `message` or `none`: what a stanza to the session is worth
%% checking for; a `change` counts only for a registration that is woken for
%% it, which unacked/2 looks at (no database is asked for a stanza sent).
%% A room's history is worth nothing.
ack_kind(#message{meta = #{apush_old := history}}, _JID) ->
    none;
ack_kind(#message{meta = Meta} = Pkt, JID) ->
    Account = key(JID),
    IsEcho = case Meta of
		 #{muc_sender_real_jid := Sender} -> key(Sender) == Account;
		 _ -> false
	     end,
    case not IsEcho andalso misc:unwrap_carbon(Pkt) == Pkt andalso event(Pkt, Account) of
	{Kind, _} when Kind == call; Kind == message; Kind == change -> Kind;
	_ -> none
    end;
%% the queue holds every stanza sent: iq results and presences too
ack_kind(_Pkt, _JID) ->
    none.

unacked_ms(_Host, none) -> 0;
unacked_ms(Host, call) -> opt_ms(Host, unacked_call);
unacked_ms(Host, _) -> opt_ms(Host, unacked_message).

opt_ms(Host, Opt) ->
    try mod_apush_opt(Host, Opt) * 1000 catch _:_ -> 0 end.

%% The check covers stanza N and those before it; due at the earliest of
%% the armed one's and this one's.
arm(State, N, Ms) ->
    Due = now_ms() + Ms,
    case State of
	#{apush_ack := {_, Armed, TRef}} when Armed =< Due ->
	    State#{apush_ack => {N, Armed, TRef}};
	#{apush_ack := {_, _, TRef}} ->
	    misc:cancel_timer(TRef),
	    State#{apush_ack => {N, Due, erlang:start_timer(Ms, self(), apush_ack)}};
	_ ->
	    State#{apush_ack => {N, Due, erlang:start_timer(Ms, self(), apush_ack)}}
    end.

%% The check: what is still unacknowledged up to N and worth a push, not
%% pushed before, in the order sent. A room's line the server had kept is
%% worth one to the session's own registration, which may not have been told
%% of it; the others were when it came.
unacked(#{mgmt_state := active, mgmt_queue := Queue, jid := JID} = State, N) ->
    Done = maps:get(apush_pushed, State, -1),
    case [{Kind, queued(E)} || {Num, _, P} = E <- p1_queue:to_list(Queue), Num =< N, Num > Done,
			       Kind <- [ack_kind(P, JID)], Kind /= none, not is_own_line(P, JID, State)] of
	[] ->
	    State;
	Late ->
	    #jid{luser = LUser, lserver = LServer} = JID,
	    {Whose, Clients} = case registrations(State) of [] -> {own, []}; Found -> Found end,
	    New = [E || {_, P} = E <- Late, Whose == own orelse not is_kept(P)],
	    Pkts = [P || {_, P} <- New],
	    Sealed = [{C, sealed_lines(X, JID, Pkts)} || {_, _, _, X} = C <- Clients],
	    case lists:any(fun({Kind, _}) -> Kind /= change end, New) orelse lists:any(fun({_, Lines}) -> Lines /= [] end, Sealed) of
		false ->
		    State;	% changes only, and nobody here is woken for one
		true ->
		    %% marked away first, whether it has a registration or not: what
		    %% the user did on this session no longer holds the account's
		    %% other devices (held/3), and these pushes are not held by it
		    State1 = mark_away(State),
		    ?DEBUG("~B stanza(s) to ~ts not acknowledged", [length(Pkts), jid:encode(JID)]),
		    [begin
			 erase(?WENT),
			 [mod_push:notify(LUser, LServer, clients({Whose, [C]}, P), P, recv)
			  || {Kind, P} <- New, Kind /= change, not lists:keymember(P, 3, Lines)],
			 %% one wake for all the sealed lines, none beside another push
			 erase(?WENT) /= undefined orelse one_wake(JID, C, newest(Lines))
		     end || {C, Lines} <- Sealed],
		    State1#{apush_pushed => N}
	    end
    end;
unacked(State, _N) ->
    State.

%% {own, [Client]} for a session that enabled push, else {free, Clients}:
%% the account's registrations no online session made. apush ones only.
registrations(#{jid := #jid{luser = LUser, lserver = LServer}} = State) ->
    Mod = gen_mod:db_mod(LServer, mod_push),
    Clients = case State of
		  #{push_session_id := ID} ->
		      case Mod:lookup_session(LUser, LServer, ID) of
			  {ok, Client} -> {own, [Client]};
			  _ -> {own, []}
		      end;
		  _ ->
		      Online = [ID || {_, Info} <- ejabberd_sm:get_user_info(LUser, LServer),
				      {push_id, ID} <- Info],
		      {free, [C || {ok, All} <- [Mod:lookup_sessions(LUser, LServer)],
				   {Id, _, _, _} = C <- All, not lists:member(Id, Online)]}
	      end,
    case Clients of
	{Whose, Cs} ->
	    case [C || {_, _, _, X} = C <- Cs, is_apush(X)] of
		[] -> [];
		Apush -> {Whose, Apush}
	    end
    end.

%% A chat message mod_mam archived was pushed to the free registrations
%% by mod_push's archive hook already.
clients({own, Cs}, _Pkt) -> Cs;
clients({free, _}, #message{type = chat, meta = #{mam_archived := true}}) -> [];
clients({free, Cs}, _Pkt) -> Cs.

%%--------------------------------------------------------------------
%% A session going pending
%%--------------------------------------------------------------------
%% mod_push pushes for the first message with a body in the queue, or
%% wakes the device with no stanza at all. What is picked here instead --
%% a call if there is one, else a message worth a push, else nothing --
%% is what push_send_notification/2 then sees. What was pushed already
%% (not acknowledged, above) is not picked again. A message the session's
%% own registration lets through (filter/3: not muted, a mention in a
%% mentions-only room) goes before one it would drop, so a muted chat's
%% message neither stands for the queue nor hides a real one behind it.
c2s_session_pending(#{push_enabled := true, mgmt_queue := Queue, jid := JID} = State) ->
    erase(?WENT),
    Account = key(JID),
    {Filter, Client} = case registrations(State) of
			   {own, [{_, _, _, Reg} = Own | _]} ->
			       Now = erlang:system_time(second),
			       {fun(M) -> filter(Reg, M, Now) end, Own};
			   _ ->
			       {fun(_) -> push end, none}
		       end,
    Done = maps:get(apush_pushed, State, -1),
    %% nor a message the user read or wrote the chat after (read_since/3)
    Queued = [queued(E) || {Num, _, P} = E <- p1_queue:to_list(Queue), Num > Done,
			   not xmpp:get_meta(P, mod_push_notified, false)],
    Read = on_owner(Account, reads, [Account, [read_key(Q, Account) || Q <- Queued]]),
    Left = [Q || {Q, false} <- lists:zip(Queued, Read), not is_history(Q), not is_own_line(Q, JID, State)],
    Find = fun(F) ->
		   case lists:search(F, Left) of
		       {value, P} -> P;
		       false -> none
		   end
	   end,
    Message = fun(Wanted) ->
		      Find(fun(P) -> case event(P, Account) of
					 {message, M} -> Wanted(M);
					 _ -> false
				     end
			   end)
	      end,
    Loud = case Find(fun(P) -> element(1, event(P, Account)) == call end) of
	       none -> Message(fun(M) -> lists:member(Filter(M), [push, mention, quiet]) end);
	       Call -> Call
	   end,
    Sealed = case Client of
		 none -> [];
		 {_, _, _, X} -> newest(sealed_lines(X, JID, Left))
	     end,
    {Pick, Others} = case {Loud, Sealed} of
			 {none, [One | More]} ->
			     {One, More};
			 {none, []} ->
			     %% one the registration drops; with the no-push hint (a
			     %% room's that may still mention us) only when there is
			     %% no other
			     case Message(fun(M) -> not is_no_push(M) end) of
				 none -> {Message(fun(_) -> true end), []};
				 Msg -> {Msg, []}
			     end;
			 _ ->
			     {Loud, Sealed}
		     end,
    Client == none orelse put(?BESIDE, {Others, Client}),
    put(?QUEUED, Pick),
    mark_away(State);
c2s_session_pending(State) ->
    mark_away(State).

%% The pick did not go: the grace period or a window holds it, and it may be
%% dropped yet, or the brake, or its App Server is away. The sealed lines
%% beside it are not told by it, so each goes by itself, held in its turn,
%% until one does go: that wakes the device for all.
c2s_session_pending_done(State) ->
    erase(?QUEUED),
    Went = erase(?WENT),
    case {Went, erase(?BESIDE), State} of
	{undefined, {Others, Client}, #{jid := JID}} -> one_wake(JID, Client, Others);
	_ -> ok
    end,
    case Went of
	loud -> State;
	_ -> hold_session(State)
    end.

%% mod_push_keepalive holds a session with push for a day (resume_timeout),
%% and gives it stream management's five minutes again at the first message
%% with a body, whether that is pushed or not. In a room the phone only
%% joined it is an occupant for as long as its session is held: one line
%% that mentions nobody, and the mention an hour later reached no one. So
%% for a session whose registration is ours only a push the user hears of
%% ends the day: a sealed wake, a muted chat's message, one a window holds
%% do not (as Prosody's module does). The day itself is not made longer.
%% The session going pending with such a message in its queue: held for the
%% day as mod_push_keepalive would with nothing in it.
hold_session(#{push_enabled := true, apush_session := true, push_resume_timeout := T, mgmt_queue := Queue} = State)
  when T /= undefined, not is_map_key(push_resume_timeout_orig, State) ->
    case is_big(State) of
	true -> State;
	false -> (mod_push_keepalive:c2s_session_pending(State#{mgmt_queue => p1_queue:new()}))#{mgmt_queue => Queue}
    end;
hold_session(State) ->
    State.

%% And a stanza to a pending session: what mod_push_keepalive would give it
%% five minutes by is out of its sight while it looks at the stanza. It
%% looks at messages with a body alone, so only at one is it asked what went
%% (mod_client_state sends what it kept back just before one). A session
%% grown big has the five minutes again: its queue is memory, and stands in
%% front of a call when the phone resumes. Its phone is woken then, if its
%% queue's length has not done it already.
keep_session(#{push_enabled := true, apush_session := true, mgmt_state := pending, push_resume_timeout_orig := T,
	       mgmt_queue := Queue} = State, Pkt, _Result) ->
    case mod_push:is_incoming_chat_msg(Pkt) andalso {erase(?WENT), is_big(State)} of
	false -> State;
	{loud, _} -> State;
	{_, true} -> p1_queue:len(Queue) >= ?QUEUE_WAKE orelse queue_wake(State), State;
	_ -> maps:remove(push_resume_timeout_orig, State#{apush_kept => T})
    end;
keep_session(State, _Pkt, _Result) ->
    State.

is_big(#{mgmt_queue := Queue}) ->
    {memory, Bytes} = process_info(self(), memory),
    p1_queue:len(Queue) >= ?KEEP_QUEUE orelse Bytes > ?KEEP_MEMORY.

kept_session(#{apush_kept := T} = State, _Pkt, _Result) ->
    maps:remove(apush_kept, State#{push_resume_timeout_orig => T});
kept_session(State, _Pkt, _Result) ->
    State.

%% The registration's device woken for one of Pkts: each goes by itself, held
%% in its turn, until one does go.
one_wake(#jid{luser = LUser, lserver = LServer}, Client, Pkts) ->
    lists:any(fun(Pkt) ->
		      mod_push:notify(LUser, LServer, [Client], Pkt, recv),
		      erase(?WENT) /= undefined
	      end, Pkts).

%% Of the stanzas those that wake the registration sealed, {Any, Chat,
%% Stanza} each; nothing is looked at for one that did not ask.
sealed_lines(Reg, #jid{lserver = LServer} = JID, Pkts) ->
    Account = key(JID),
    Now = erlang:system_time(second),
    [{Any, chat(Msg), P} || wants_sealed(Reg, LServer), P <- Pkts,
			    {Kind, Msg} <- [event(P, Account)], Kind == message orelse Kind == change,
			    {sealed, Any} <- [filter(Reg, Msg, Now)]].

%% The newest of each chat, the signed ones first, the newest first.
newest(Lines) ->
    [P || Any <- [true, false],
	  {_, P} <- lists:foldl(fun({A, Chat, P}, Seen) when A == Any -> [{Chat, P} | lists:keydelete(Chat, 1, Seen)];
				   (_, Seen) -> Seen
				end, [], Lines)].

%%--------------------------------------------------------------------
%% A push
%%--------------------------------------------------------------------
%% An apush registration's push is decided and rewritten here; any other
%% goes out as mod_push made it. No push goes to a service of this
%% server's that is not connected: routed, it is answered with an error,
%% and mod_push would delete the registration for it. An apush one is held
%% (hold_away/4), another dropped.
push_send_notification(#iq{to = #jid{lserver = Service}, sub_els = [#pubsub{publish_options = Reg}]} = IQ,
		       Pkt) ->
    case {is_apush(Reg), is_push_service(Service), is_away(Service)} of
	{true, _, _} when Pkt /= none ->
	    case get(?OWN_LINE) of
		true -> drop;
		_ -> push_decided(IQ, Reg, Pkt)
	    end;
	{true, _, _} ->
	    push_decided(IQ, Reg, Pkt);
	{false, _, true} ->
	    ?INFO_MSG("No push through ~ts: it is not connected (the registration is kept)", [Service]),
	    drop;
	{false, true, _} ->
	    ?DEBUG("No push through ~ts: not an apush registration", [Service]),
	    drop;
	{false, false, false} ->
	    IQ
    end;
push_send_notification(Acc, _Pkt) ->
    Acc.

%% The same with the module off: as mod_push made it, but for the two that
%% would cost the registration; and what our clients tell this module alone
%% (the account, the key, who is muted) is for no App Server, off or on.
push_send_notification_off(#iq{to = #jid{lserver = Service}, sub_els = [#pubsub{publish_options = Reg} = PubSub]} = IQ, _Pkt) ->
    case {is_away(Service), is_apush(Reg)} of
	{true, _} -> drop;
	{false, false} -> IQ;
	{false, true} ->
	    case is_push_service(Service) of
		true -> drop;
		false -> IQ#iq{sub_els = [PubSub#pubsub{publish_options = public(Reg)}]}
	    end
    end;
push_send_notification_off(Acc, _Pkt) ->
    Acc.

push_decided(IQ, Reg, Pkt) ->
    push_siblings(IQ, Pkt),
    Result = on_owner(field(<<"apushAccount">>, Reg), apush_notification, [IQ, Pkt]),
    went(Result),
    Result.

%% A push decided, and its App Server not connected (apushd restarting;
%% review 2026-12-22 M4): a message is parked as one the grace period
%% defers (park/6), so the latest per registration and chat, gone when the
%% chat is read or a newer message is pushed, and decided again when the
%% service is back (trailing/4), or dropped once older than deferred_max.
%% A call is parked by its id for ?CALL_HOLD, and remembered with no
%% registration it was pushed to: its end, seen on any node, marks it
%% ended (call_ended_here/6) and it is not sent (verdict/4). A sealed
%% wake's message joins the held ones. Only a call with
%% an id: the end of another is not known here, and it would ring late. Nor
%% is any other push held: a read push, a call-end push and a subscription
%% request's are lost.
hold_away(LServer, IQ, #{kind := message, account := Account, chat := Chat}, Pkt) ->
    park(LServer, IQ, Account, Chat, stamped(Pkt), away_ms(LServer, Chat));
hold_away(LServer, IQ, #{kind := call, account := Account, chat := Caller, id := Sid}, Pkt) when Sid /= <<>> ->
    note_ring(Account, Caller, Sid, fun(Rs) -> Rs end),
    park(LServer, IQ, Account, {call, Sid}, stamped(Pkt), away_ms(LServer, {call, Sid}));
hold_away(LServer, #iq{to = To} = IQ, #{kind := sealed} = Summary, #message{} = Pkt) ->
    %% for apushd alone: a name of this server's that nothing serves holds nothing
    case is_push_service(To) of
	true -> sealed(LServer, IQ, Summary, Pkt, {hold, away_ms(LServer, sealed)}), ok;
	false -> lost
    end;
hold_away(_LServer, _IQ, _Summary, _Pkt) ->
    lost.

%% How long until a held push is looked at again: a call every
%% ?AWAY_POLL, a message later by a random time that grows with how many
%% are held, so that they go some 200 a second when the service is back
%% (apushd answers `wait`, and the push is lost, past 512 at once).
away_ms(_Host, {call, _}) ->
    ?AWAY_POLL;
away_ms(Host, _Chat) ->
    N = case ets:info(proc(Host), size) of undefined -> 0; Size -> Size end,
    ?AWAY_POLL + rand:uniform(N * ?AWAY_PACE + 1) - 1.

%% The push just decided went, and whether the user hears of it: a sealed
%% wake says so in its form (notification/2).
went(#iq{sub_els = [#pubsub{publish = #ps_publish{items = [#ps_item{sub_els = [#push_notification{xdata = X}]}]}}]}) ->
    put(?WENT, case field(<<"apushKind">>, X) of
		   <<"wake">> -> sealed;
		   _ -> loud
	       end);
went(drop) ->
    ok.

%% A service under one of this server's hosts (push.<domain>, a component)
%% with no route now. A remote one goes over s2s and is left alone.
is_away(Service) ->
    is_our_service(Service) andalso not ejabberd_router:is_my_route(Service).

%% A service under one of this server's hosts.
is_our_service(Service) ->
    lists:any(fun(Host) -> Service == Host orelse is_subdomain(Service, Host) end,
	      ejabberd_option:hosts()).

%% This server's own push service, apushd: push.<domain> and nothing else,
%% so that another App Server run as a component here is left alone.
is_push_service(#jid{lserver = Service}) ->
    is_push_service(Service);
is_push_service(Service) when is_binary(Service) ->
    lists:any(fun(Host) -> Service == <<"push.", Host/binary>> end, ejabberd_option:hosts());
is_push_service(_) ->
    false.

is_subdomain(Service, Host) ->
    Size = byte_size(Service) - byte_size(Host) - 1,
    Size > 0 andalso binary:part(Service, Size, byte_size(Host) + 1) == <<$., Host/binary>>.

%% A push to a session's own registration goes to its siblings too, each
%% decided as a registration of its own; not a trailing push (each has its
%% window) and not a sibling's.
push_siblings(#iq{from = #jid{lserver = LServer}, to = To,
		  sub_els = [#pubsub{publish = #ps_publish{node = Node}, publish_options = Reg}]}, Pkt) ->
    case {get(?TRAILING), get(?SIBLING), get(?READ), get(?CALLEND), get(?SUBSCRIBE),
	  field(<<"apushAccount">>, Reg)} of
	{undefined, undefined, undefined, undefined, undefined, Account} when Account /= undefined ->
	    Service = jid:tolower(To),
	    [push_sibling(LServer, Sib, Pkt)
	     || #apush_sibling{primary = P, service = S} = Sib <- siblings(user(Account), LServer),
		P == Node, S == Service];
	_ ->
	    ok
    end.

%% A sibling's push, as mod_push sends one: through this hook (marked)
%% and to the App Server, whose refusal drops the sibling alone.
push_sibling(LServer, #apush_sibling{node = Node, service = Service, xdata = X} = Sib, Pkt) ->
    put(?SIBLING, true),
    try mod_push:notify(LServer, Service, Node, X, Pkt, recv, fun(Answer) -> sibling_answer(Sib, Answer) end)
    after erase(?SIBLING)
    end.

%% As mod_push takes an answer: an error but a wait drops the registration.
sibling_answer(#apush_sibling{us = {U, S}, node = Node} = Sib, #iq{type = error} = Answer) ->
    case xmpp:get_error(Answer) of
	#stanza_error{type = wait} ->
	    ok;
	_ ->
	    ?WARNING_MSG("~ts refused a push for ~ts@~ts (~ts), dropping the registration",
			 [jid:encode(Answer#iq.from), U, S, Node]),
	    update_siblings({U, S}, fun(O) -> O == Sib end, [])
    end;
sibling_answer(_Sib, _Answer) ->
    ok.

apush_notification(#iq{from = #jid{lserver = LServer}, to = #jid{lserver = Service},
		       sub_els = [#pubsub{publish = #ps_publish{items = [Item]} = Publish,
					  publish_options = Reg} = PubSub]} = IQ,
		   Pkt0) ->
    Account = field(<<"apushAccount">>, Reg),
    Pkt = case get(?QUEUED) of
	      undefined -> Pkt0;
	      Queued -> Queued
	  end,
    Verdict = case {get(?CALLEND), get(?READ), get(?SUBSCRIBE)} of
		  {#{} = End, _, _} -> callend_verdict(Account, Reg, End);
		  {_, undefined, {#presence{} = Request, Roster}} -> subscribe_verdict(Account, LServer, Reg, Request, Roster);
		  {_, undefined, _} ->
		      case told(IQ, Account, Pkt) of
			  true -> {drop, <<"a room's line it was told already, or our own">>};
			  false -> verdict(Account, LServer, Reg, Pkt)
		      end;
		  {_, ChatT, _} -> read_verdict(Account, Reg, ChatT)
	      end,
    case sized(Verdict) of
	{push, Summary} ->
	    case is_away(Service) orelse throttle(LServer, IQ, Summary, Pkt) of
		true ->
		    Held = hold_away(LServer, IQ, Summary, Pkt),
		    ?INFO_MSG("Push of a ~ts through ~ts ~ts: it is not connected (the registration is kept)",
			      [maps:get(kind, Summary), Service, case Held of ok -> "held"; _ -> "dropped" end]),
		    drop;
		hold ->
		    ?DEBUG("Push to ~ts (~ts) held: its window is open",
			   [Account, field(<<"pushModule">>, Reg)]),
		    drop;
		send ->
		    note_pushed(IQ, Summary),
		    note_call(IQ, Reg, Summary),
		    Form = stand_in(Service, notification(Reg, Summary), Summary),
		    Item1 = Item#ps_item{sub_els = [#push_notification{xdata = Form}]},
		    IQ#iq{sub_els = [PubSub#pubsub{publish = Publish#ps_publish{items = [Item1]},
						   publish_options = public(Reg)}]}
	    end;
	{hold, Summary, Ms} ->
	    sealed(LServer, IQ, Summary, Pkt, {hold, Ms}),
	    drop;
	{defer, Chat, Ms} ->
	    ?DEBUG("Push to ~ts (~ts) deferred ~B ms: the user is busy on another device",
		   [Account, field(<<"pushModule">>, Reg), Ms]),
	    park(LServer, IQ, Account, Chat, stamped(Pkt), Ms),
	    drop;
	{drop, Why} ->
	    ?DEBUG("No push to ~ts (~ts): ~ts", [Account, field(<<"pushModule">>, Reg), Why]),
	    drop
    end.

%% The read push's: the chat, the account and the read's server time
%% (t, unix ms), nothing else, for a registration that asked for it
%% (read_pushes/3 chose it; checked again).
read_verdict(undefined, _Reg, _ChatT) ->
    {drop, <<"the registration names no account">>};
read_verdict(Account, Reg, {Chat, T}) ->
    case wants_read(Reg) of
	true -> {push, #{v => 2, kind => read, account => Account, chat => Chat, t => T}};
	false -> {drop, <<"a read push, and the registration takes none">>}
    end.

%% Whether to push, and the summary if so. Account is the registration's
%% apushAccount (its domain as an A-label; none on an apush registration
%% stored before mod_apush ran), LServer the host pushing.
verdict(undefined, _LServer, _Reg, _Pkt) ->
    {drop, <<"the registration names no account">>};
verdict(Account, LServer, Reg, Pkt) ->
    Calls = field(<<"apushCalls">>, Reg),
    FromQueue = get(?QUEUED) /= undefined,
    case event(Pkt, Account) of
	{skip, _} ->
	    {drop, <<"nothing to wake for">>};
	{call, _} when Calls == undefined ->
	    {drop, <<"a call, and the registration takes no calls">>};
	{call, Msg} ->
	    #{id := Sid} = Summary = call_summary(Account, LServer, Msg),
	    %% held for an App Server away (hold_away/4), and over since
	    case get(?TRAILING) == true andalso ets_cache:lookup(?CALLS_ENDED, {Account, Sid}) /= error of
		true -> {drop, <<"the call ended while its push was held">>};
		false -> {push, Summary}
	    end;
	{_, _} when Calls == <<"only">> ->
	    {drop, <<"not a call, and the registration takes only calls">>};
	{wake, _} ->
	    case get(?FULL) of
		true -> {push, #{v => 2, kind => sealed, account => Account, any => false, t => erlang:system_time(millisecond)}};
		undefined when FromQueue -> {drop, <<"the queue holds nothing to wake for">>};
		undefined -> {push, #{v => 2, kind => wake, account => Account}}
	    end;
	{_, Msg} ->	% a message, or a change
	    case read_since(Account, chat(Msg), arrived(Pkt)) of
		true ->
		    %% a push that goes late (not acknowledged, a session
		    %% gone pending, the grace period's deferral) for what the
		    %% user has read or answered since on another device: its
		    %% read push went before it, so its notice would stay
		    {drop, <<"read or written on a device of the account since it came">>};
		false ->
		    message_verdict(Account, LServer, Reg, Msg)
	    end
    end.

%% A message's verdict: muted, a mention, held by the chat's grace period.
message_verdict(Account, LServer, Reg, Msg) ->
    case filter(Reg, Msg, erlang:system_time(second)) of
	Push when Push == push; Push == mention; Push == quiet ->
	    Chat = chat(Msg),
	    case held_ms(Account, Chat, field(<<"apushResource">>, Reg), LServer) of
		0 -> {push, message_summary(Account, LServer, Msg, Push)};
		Ms ->
		    %% counted now: the push that goes for it later
		    %% (or for a later one) tells of it
		    bump(Account, Chat, message_key(Msg)),
		    {defer, Chat, Ms}
	    end;
	{sealed, Any} ->
	    Summary = sealed_summary(Account, LServer, Msg, Any),
	    case held_ms(Account, chat(Msg), field(<<"apushResource">>, Reg), LServer) of
		0 -> {push, Summary};
		Ms -> {hold, Summary, Ms}
	    end;
	Why ->
	    {drop, Why}
    end.

%% When the message came, unix ms: what the session's queue noted
%% (queued/1), or what park/6 noted for a push held for later; else now,
%% as a push that goes when the message comes.
arrived(#message{meta = #{apush_at := At}}) -> At;
arrived(_) -> erlang:system_time(millisecond).

%% A stanza of the session's queue, its time in its meta (arrived/1).
queued({_Num, {Mega, Sec, Micro}, #message{meta = Meta} = Msg}) ->
    Msg#message{meta = Meta#{apush_at => (Mega * 1000000 + Sec) * 1000 + Micro div 1000}};
queued({_Num, _, Pkt}) ->
    Pkt.

%% A message's chat and when it came, for reads/2; none for another stanza.
read_key(Pkt, Account) ->
    case event(Pkt, Account) of
	{Kind, #message{type = groupchat, id = Id} = Msg} when Kind == message; Kind == change -> {chat(Msg), arrived(Pkt), Id};
	{Kind, Msg} when Kind == message; Kind == change -> {chat(Msg), arrived(Pkt)};
	_ -> none
    end.

%% For each of read_key/2's: whether the user read or wrote the chat
%% after it came, or a room's line is one the account sent.
reads(Account, Keys) ->
    [case Key of
	 none -> false;
	 {Chat, At} -> read_since(Account, Chat, At);
	 {Room, At, Id} -> read_since(Account, Room, At) orelse ets_cache:lookup(?SENT, {Account, Room, Id}) /= error
     end || Key <- Keys].

%% A message held for later keeps when it came (arrived/1).
stamped(#message{meta = #{apush_at := _}} = Msg) -> Msg;
stamped(#message{meta = Meta} = Msg) -> Msg#message{meta = Meta#{apush_at => erlang:system_time(millisecond)}};
stamped(Pkt) -> Pkt.

%% Whether the account read or wrote the chat (note_activity/2) after At:
%% a room's private chat is read as the room, as the read names it.
read_since(Account, Chat, At) ->
    Key = try key(jid:decode(Chat)) catch _:_ -> Chat end,
    case ets_cache:lookup(?READ_AT, {Account, Key}) of
	{ok, When} -> When > At;
	_ -> false
    end.

%% What a stanza wakes the device for: an incoming call (a XEP-0353
%% <propose/>), an incoming message with a body or an OMEMO 0.3 payload
%% (has_content/1), a `change` of a message (is_quiet_kind/1) whose sender
%% says that somebody is mentioned (only the sealed wake's), or nothing
%% (receipts, markers, chat states, key transports, errors, what
%% the account sent itself). `none`, no stanza, is the keepalive's wake.
event(none, _Account) ->
    {wake, none};
event(#message{} = Pkt, Account) ->
    case unwrap(Pkt, Account) of
	#message{type = error} = Msg ->
	    {skip, Msg};
	#message{from = #jid{} = From, sub_els = Els, meta = Meta} = Msg ->
	    IsOwn = key(From) == Account orelse maps:get(apush_own, Meta, false),
	    IsCall = lists:any(fun(El) -> is_el(El, <<"propose">>, ?NS_JMI) end, Els),
	    if IsOwn -> {skip, Msg};
	       IsCall -> {call, Msg};
	       true ->
		    case {has_content(Msg), is_quiet_kind(Msg)} of
			{true, false} ->
			    case not is_no_push(Msg) orelse may_concern(Msg, Account) of
				true -> {message, Msg};
				false -> {skip, Msg}
			    end;
			{true, true} ->
			    case is_signed(Msg) of
				true -> {change, Msg};
				false -> {skip, Msg}
			    end;
			_ -> {skip, Msg}
		    end
	    end
    end;
event(Pkt, _Account) ->
    {skip, Pkt}.

%% A carbon's message, and a room's message for a member with no session
%% there: a MUC/Sub wrapper (mod_muc's own, built in memory, or one that
%% came as XML: another server's room over s2s, a component's), or a
%% XEP-0452 notification (urn:xmpp:mmn:0) of a message that mentions the
%% member. A carbon is opened only when it comes from the account itself
%% (ejabberd lets a forged one from anyone through). What came as XML is
%% opened only when it comes from a room's JID (room@service, the service
%% neither one of this server's hosts nor a pubsub service of theirs, whose
%% items anyone may write) and holds a groupchat message of that room's;
%% the message's `to` is replaced by the wrapper's (MUX addresses a
%% XEP-0452 copy's message to the room). The room's message keeps what the
%% wrapper said in its meta: apush_mention (XEP-0452's; filter/3 takes it
%% for a room the user knows) and apush_own (the push hint of kind own on
%% the wrapper: the sender's own copy).
unwrap(#message{} = Msg, Account) ->
    Opened = own_carbon(Msg, Account),
    case Opened of
	#message{type = T} = Outer when T /= error, T /= groupchat ->
	    case unwrap_room(Outer) of
		{Mention, #message{meta = Meta} = Event} ->
		    Event#message{meta = Meta#{apush_mention => Mention, apush_own => is_own_copy(Outer)}};
		false ->
		    Outer
	    end;
	Inner ->
	    Inner
    end.

%% The message a carbon holds when the account's own server sent it, else
%% the stanza as it is.
own_carbon(#message{from = #jid{} = From} = Msg, Account) ->
    case key(From) == Account of
	true -> misc:unwrap_carbon(Msg);
	false -> Msg
    end;
own_carbon(Msg, _Account) ->
    Msg.

unwrap_room(#message{type = normal} = Outer) ->
    case misc:unwrap_mucsub_message(Outer) of
	#message{} = Event -> {false, Event};
	false -> unwrap_xml(Outer)
    end;
unwrap_room(Outer) ->
    unwrap_xml(Outer).

unwrap_xml(#message{from = From, type = Type} = Outer) ->
    case is_room_sender(From) of
	true ->
	    case xmpp:get_subtag(Outer, #ps_event{}) of
		#ps_event{items = #ps_items{node = Node, items = [#ps_item{sub_els = Els} | _]}}
		  when Type == normal, (Node == ?NS_MUCSUB_NODES_MESSAGES orelse Node == ?NS_MUCSUB_NODES_SUBJECT) ->
		    case room_message(Outer, Els) of
			#message{} = Event -> {false, Event};
			false -> false
		    end;
		_ ->
		    case [F || #xmlel{children = Cs} = El <- top(Outer#message.sub_els), is_el(El, <<"mentions">>, ?NS_MMN),
			       F <- Cs, is_el(F, <<"forwarded">>, ?NS_FORWARD)] of
			[#xmlel{children = Fs} | _] ->
			    case room_message(Outer, Fs) of
				#message{from = #jid{lresource = R}} = Event when R /= <<>> -> {true, Event};
				_ -> false
			    end;
			[] ->
			    false
		    end
	    end;
	false ->
	    false
    end.

%% A room's bare JID: a node part, and a service that is not one of this
%% server's hosts (their accounts' PEP) nor one of their mod_pubsub
%% services. Unknown (no ejabberd to ask) is no.
is_room_sender(#jid{luser = U, lserver = S, lresource = <<>>}) when U /= <<>> ->
    try
	Hosts = ejabberd_option:hosts(),
	not lists:member(S, Hosts) andalso
	    not lists:any(fun(Host) -> gen_mod:is_loaded(Host, mod_pubsub) andalso
					   lists:member(S, gen_mod:get_module_opt_hosts(Host, mod_pubsub))
			  end, Hosts)
    catch _:_ ->
	    false
    end;
is_room_sender(_) ->
    false.

%% The first <message/> among Els, decoded, when it is a groupchat message
%% the room Outer is from sent; its `to` replaced by Outer's.
room_message(#message{from = Room, to = To}, Els) ->
    case [El || #xmlel{name = <<"message">>} = El <- Els] of
	[El | _] ->
	    try xmpp:decode(El, ?NS_CLIENT, [ignore_els]) of
		#message{from = #jid{} = From, type = groupchat} = Event ->
		    case jid:remove_resource(jid:tolower(From)) == jid:tolower(Room) of
			true -> Event#message{to = To};
			false -> false
		    end;
		_ ->
		    false
	    catch _:_ ->
		    false
	    end;
	[] ->
	    false
    end.

%% A room's copy of the sender's own message, for its other resources:
%% the push hint of kind own on the wrapper (the MUX design's MUC/Sub
%% delivery).
is_own_copy(#message{sub_els = Els}) ->
    lists:any(fun(El) -> is_any_el(El, <<"no-push">>, ?NS_PUSH_HINT)
			     andalso fxml:get_tag_attr_s(<<"kind">>, El) == <<"own">>
	      end, top(Els)).

%% Under OMEMO 2 only a payload with a body beside it is one: a client's
%% message carries XEP-0384's fallback body (libtacky's, Kaidan's), and
%% one with none is a signal sealed in the envelope (a receipt, a marker,
%% a reaction, a chat state), the https://ns.another.im/hints/0#sealed-signals this
%% server names. Under OMEMO 0.3 any payload is, as ever: it seals a
%% body's text alone, and not every client puts a fallback beside it.
has_content(#message{body = Body, sub_els = Els}) ->
    xmpp:get_text(Body) /= <<>> orelse is_album(Els) orelse
	lists:any(fun(#xmlel{name = <<"encrypted">>, children = Children} = El) ->
			  xmlns(El) == ?NS_OMEMO_LEGACY andalso
			      lists:keymember(<<"payload">>, #xmlel.name, Children);
		     (_) ->
			  false
		  end, Els).

%% An album's announcement (XEP-0447 in the desktop's form): no body, the
%% files' <file-sharing/> without sources yet. It is the album's push.
is_album(Els) ->
    lists:any(fun(El) -> is_el(El, <<"file-sharing">>, ?NS_SFS) end, top(Els)).

%% What is archived but wakes no one, by its elements in the clear: an
%% album's per-file source attachment (XEP-0447 <sources/> with
%% XEP-0367's <attach-to/>; the announcement was pushed), a XEP-0308
%% correction (one that only moves a live location,
%% https://ns.another.im/live-location/0 <live/> or a new <geoloc/>, among
%% them), a retraction, a moderation, a fastened change and a reaction.
%% A poll (urn:fluux:poll:0) votes by reactions; libtacky's own
%% https://ns.another.im/poll/0 (<vote/>, a close by correction), which
%% libtacky 1.2.0 replaced, is no longer read.
is_quiet_kind(#message{sub_els = Els0}) ->
    Els = top(Els0),
    Has = fun(Name, NS) -> lists:any(fun(El) -> is_el(El, Name, NS) end, Els) end,
    HasAny = fun(Name, NSs) -> lists:any(fun(NS) -> Has(Name, NS) end, NSs) end,
    (Has(<<"attach-to">>, ?NS_ATTACHING) andalso Has(<<"sources">>, ?NS_SFS))
	orelse Has(<<"replace">>, ?NS_CORRECT)
	orelse HasAny(<<"retract">>, ?NS_RETRACT)
	orelse HasAny(<<"moderated">>, ?NS_MODERATE)
	orelse lists:any(fun is_fastened_change/1, Els)
	orelse Has(<<"reactions">>, ?NS_REACTIONS).

%% XEP-0422's <apply-to/> holding a retraction or a moderation (the
%% XEP-0424 and XEP-0425 forms before their own elements).
is_fastened_change(El) ->
    is_el(El, <<"apply-to">>, ?NS_FASTEN) andalso
	lists:any(fun(C) ->
			  lists:any(fun(NS) -> is_el(C, <<"retract">>, NS) orelse is_el(C, <<"moderated">>, NS) end,
				    ?NS_RETRACT ++ ?NS_MODERATE)
		  end, El#xmlel.children).

%% An album's or a file's caption: <attach-to/> with XEP-0428's fallback
%% for the whole body under urn:xmpp:sfs:0, and no sources. The album or
%% file it is attached to was pushed; a mention in it still is.
is_caption(#message{sub_els = Els0}) ->
    Els = top(Els0),
    lists:any(fun(El) -> is_el(El, <<"attach-to">>, ?NS_ATTACHING) end, Els) andalso
	lists:any(fun(El) -> is_el(El, <<"fallback">>, ?NS_FALLBACK) andalso
				 fxml:get_tag_attr_s(<<"for">>, El) == ?NS_SFS
		  end, Els).

%% The sender's hint that a message is no push (https://ns.another.im/hints/0's
%% <no-push/>, libtacky's docs/protocol/hints-0.md, any kind): a
%% direct child, outside any encryption.
is_no_push(#message{sub_els = Els}) ->
    lists:any(fun(El) -> is_any_el(El, <<"no-push">>, ?NS_PUSH_HINT) end, top(Els)).

%% What the sender of an encrypted group message says in the clear of its
%% mentions (https://ns.another.im/hints/0's <mention any=''/>): <<"1">>
%% somebody is mentioned, <<"0">> nobody; anything else is unknown.
any_sign(#message{sub_els = Els}) ->
    case [fxml:get_tag_attr_s(<<"any">>, El) || El <- top(Els), is_el(El, <<"mention">>, ?NS_AIM_HINTS)] of
	[Any | _] -> Any;
	[] -> <<>>
    end.

%% An encrypted group message whose sender says that somebody is mentioned.
is_signed(Msg) ->
    Msg#message.type == groupchat andalso any_sign(Msg) == <<"1">> andalso is_encrypted(Msg).

%% Whether a message with something in it (has_content/1) is one an app of
%% ours decrypts: OMEMO 0.3 with a payload, OMEMO 2, Megolm.
is_encrypted(#message{sub_els = Els}) ->
    lists:any(fun(#xmlel{children = Cs} = El) ->
		      (is_el(El, <<"encrypted">>, ?NS_OMEMO_LEGACY) andalso lists:keymember(<<"payload">>, #xmlel.name, Cs))
			  orelse is_el(El, <<"encrypted">>, ?NS_OMEMO2) orelse is_megolm(El);
		 (_) ->
		      false
	      end, top(Els)).

is_megolm(El) ->
    is_el(El, <<"event">>, ?NS_MEGOLM) andalso fxml:get_tag_attr_s(<<"type">>, El) == <<"m.room.encrypted">>.

%% Whether a message with the hint may still be for us: a room's (or its
%% private message), which may mention us or reply to us (the filter,
%% with the registration's nicks, decides), or a reply to the account.
may_concern(#message{type = groupchat}, _Account) ->
    true;
may_concern(Msg, Account) ->
    is_muc_private(Msg) orelse lists:member(Account, reply_to(Msg)).

%% The XEP-0461 <reply/>'s to: [bare JID, full JID], [] for none.
reply_to(#message{sub_els = Els}) ->
    case [fxml:get_tag_attr_s(<<"to">>, El) || El <- top(Els), is_el(El, <<"reply">>, ?NS_REPLY)] of
	[To | _] ->
	    try jid:decode(To) of
		#jid{} = J -> [key(J), jid:encode(jid:tolower(J))]
	    catch _:_ -> []
	    end;
	[] ->
	    []
    end.

%% The message's own children as XML, any a hook decoded encoded again.
top(Els) ->
    [case El of
	 #xmlel{} -> El;
	 _ -> try xmpp:encode(El) catch _:_ -> El end
     end || El <- Els].

%%--------------------------------------------------------------------
%% Muted chats and mentions-only rooms
%%--------------------------------------------------------------------
%% `push`, `mention` (a groupchat message that mentions us: pushed, and
%% flagged so), `quiet` (a message from a chat in apushQuiet that does not
%% mention us: pushed, flagged silent), or why not: a message from a chat in apushMuted (with no
%% until, or one still ahead), or a groupchat message from a room in
%% apushMentionsOnly that does not mention us. A room's private message
%% is its own chat, never muted with the room. In a message the server
%% cannot read (OMEMO, OpenPGP) only a mention in the clear counts. A room
%% on every message has no nick of ours here, so there only the mentions
%% that name the account or its occupant id are found. Our nick in the
%% body counts only for a registration with apushNickMentions (libtacky#55).
%% {sealed, Any}: a mentions-only room's message the server cannot read, to a
%% registration that is woken for one, Any whether the sender signed it. What
%% changes a message there (is_quiet_kind/1) comes this far signed only, and
%% is that or nothing.
filter(Reg, #message{from = From, type = Type, to = To} = Msg, Now) ->
    Chat = key(From),
    case not is_muc_private(Msg) andalso is_muted(Chat, values(<<"apushMuted">>, Reg), Now) of
	true ->
	    <<"the chat is muted">>;
	false when Type == groupchat ->
	    Nicks = room_nicks(<<"apushMentionsOnly">>, Chat, Reg),
	    Quiet = room_nicks(<<"apushQuiet">>, Chat, Reg),
	    Ours = Nicks ++ Quiet,
	    Legacy = wants_nick_mentions(Reg),
	    Change = is_quiet_kind(Msg),
	    case {not Change andalso
		      (is_forwarded_mention(Msg, Chat, Ours, To) orelse mentions(Msg, Chat, Ours, key(To), Legacy)), Nicks} of
		{true, _} -> mention;
		{false, []} when Change -> <<"a change of a message already there">>;
		{false, _} when Nicks == [] -> quietly(is_quiet(Chat, Reg), not_quiet(Msg, Chat, Ours, key(To)));
		{false, _} -> sealed_filter(Reg, Msg, Chat, Nicks)
	    end;
	false ->
	    {Room, Quiet} = case is_muc_private(Msg) of
				true -> {key(From), false};
				false -> {none, is_quiet(Chat, Reg)}
			    end,
	    Nicks = room_nicks(<<"apushMentionsOnly">>, Room, Reg),
	    quietly(Quiet, not_quiet(Msg, Room, Nicks, key(To)))
    end.

%% A mentions-only room's message with no mention the server can see.
sealed_filter(Reg, #message{from = #jid{lresource = Sender}, to = To} = Msg, Room, Nicks) ->
    Sign = any_sign(Msg),
    Signed = Sign == <<"1">>,
    %% (the room is asked for our occupant id last: a line that wakes nobody
    %% costs it nothing)
    case Sign /= <<"0">> andalso wants_sealed(Reg, To#jid.lserver) andalso is_encrypted(Msg)
	andalso (Signed orelse not (is_no_push(Msg) orelse is_caption(Msg)))
	andalso not lists:member(Sender, Nicks) andalso not is_own(Msg, Room, key(To)) of
	true -> {sealed, Signed};
	false -> <<"a mentions-only room, and no mention">>
    end.

%% A registration that asked to be woken for them (apushSealed), has a key,
%% and a server that does it (sealed_window).
wants_sealed(Reg, Host) ->
    lists:member(field(<<"apushSealed">>, Reg), [<<"1">>, <<"true">>])
	andalso field(<<"apushEncryptionPublicKey">>, Reg) /= undefined andalso sealed_ms(Host) > 0.

%% A registration that asked for the legacy rule: our nick written in the
%% body is a mention too (apushNickMentions "1", libtacky's
%% muc_legacy_mentions).
wants_nick_mentions(Reg) ->
    lists:member(field(<<"apushNickMentions">>, Reg), [<<"1">>, <<"true">>]).

%% Our nicks in a room by one of the lists of "<room> <nick>".
room_nicks(Field, Room, Reg) ->
    [Nick || V <- values(Field, Reg), [K, Nick] <- [binary:split(V, <<" ">>)], K == Room].

%% Whether the chat is on apushQuiet ("<jid>", or "<room> <nick>").
is_quiet(Chat, Reg) ->
    lists:any(fun(V) -> hd(binary:split(V, <<" ">>)) == Chat end, values(<<"apushQuiet">>, Reg)).

%% A push of a quiet chat goes out flagged quiet.
quietly(true, push) -> quiet;
quietly(_, Verdict) -> Verdict.

%% A caption, or a message with the no-push hint, is pushed only as a
%% reply to us: to the account, or in a room to one of our nicks there
%% (known for a mentions-only room only). A mention was found before.
not_quiet(Msg, Room, Nicks, Account) ->
    Hint = is_no_push(Msg),
    case Hint orelse is_caption(Msg) of
	false ->
	    push;
	true ->
	    Ours = [Account | [jid:encode(jid:tolower(jid:replace_resource(jid:decode(Room), N)))
			       || Room /= none, N <- Nicks]],
	    case lists:any(fun(J) -> lists:member(J, Ours) end, reply_to(Msg)) of
		true -> push;
		false when Hint -> <<"the sender's no-push hint">>;
		false -> <<"a caption: its album or file was pushed">>
	    end
    end.

is_muted(Chat, Values, Now) ->
    lists:any(fun(V) ->
		      case binary:split(V, <<" ">>) of
			  [Chat] -> true;
			  [Chat, Until] -> binary_to_integer(Until) > Now;
			  _ -> false
		      end
	      end, Values).

%% A room's private message: not a groupchat, from an occupant, with the
%% muc#user <x/> the room adds.
is_muc_private(#message{type = groupchat}) ->
    false;
is_muc_private(#message{from = #jid{lresource = <<>>}}) ->
    false;
is_muc_private(#message{sub_els = Els}) ->
    lists:any(fun(El) -> is_el(El, <<"x">>, ?NS_MUC_USER) end, Els).

%% A mention of us, marked explicitly: a XEP-0372 mention reference to
%% room/nick or to the account; a XEP-0513 <mention/>; or a XEP-0461 reply
%% whose author (its `to`) is room/nick or the account. With Legacy (the
%% registration's apushNickMentions) also one of our nicks as a whole word
%% in a body we can read ("hi ann", "@ann:", not "annabel"), marked or not.
%% Our own message coming back from the room is no mention: sent by one
%% of our nicks, or stamped with our occupant id.
mentions(#message{from = #jid{lresource = Sender}, body = Body, sub_els = Els} = Msg,
	 Room, Nicks, Account, Legacy) ->
    Text = case Legacy andalso not is_unreadable(Msg) of
	       true -> xmpp:get_text(Body);
	       false -> <<>>
	   end,
    Uris = [fxml:get_tag_attr_s(<<"uri">>, El)
	    || El <- Els, is_el(El, <<"reference">>, ?NS_REFERENCE),
	       fxml:get_tag_attr_s(<<"type">>, El) == <<"mention">>]
	++ [To || El <- Els, is_el(El, <<"reply">>, ?NS_REPLY),
		  To <- [fxml:get_tag_attr_s(<<"to">>, El)], To /= <<>>],
    not lists:member(Sender, Nicks) andalso
	(lists:any(fun(Nick) -> text_mentions(Text, Nick, fun() -> present_nicks(Room) end) end, Nicks)
	 orelse lists:any(fun(Uri) -> names_us(Uri, Room, Nicks, Account) end, Uris)
	 orelse lists:any(fun(El) -> explicit_mention(El, Msg, Room, Account) end, Els)
	 orelse lists:any(fun(El) -> marked_mention(El, Msg, Room, Account) end, markup_mentions(Els)))
	andalso not is_own(Msg, Room, Account).

%% XEP-0513 0.1.1's mentions: a <mention/> in a <span/> of XEP-0394's
%% <markup/>.
markup_mentions(Els) ->
    [M || #xmlel{children = Spans} = El <- Els, is_el(El, <<"markup">>, ?NS_MARKUP),
	  #xmlel{name = <<"span">>, children = Ms} <- Spans,
	  #xmlel{} = M <- Ms, is_el(M, <<"mention">>, ?NS_MENTIONS)].

%% A 0.1.1 mention of us: our occupant id in the room (#occupant), or the
%% whole room (#channel); one marked active never is (a push is for a
%% user who is not active).
marked_mention(El, Msg, Room, Account) ->
    Type = fxml:get_tag_attr_s(<<"type">>, El),
    Active = lists:member(fxml:get_tag_attr_s(<<"active">>, El), [<<"true">>, <<"1">>]),
    not Active andalso
	(Type == <<?NS_MENTIONS/binary, "#channel">>
	 orelse (Type == <<?NS_MENTIONS/binary, "#occupant">>
		 andalso fxml:get_tag_attr_s(<<"target">>, El) /= <<>>
		 andalso fxml:get_tag_attr_s(<<"target">>, El)
		     == occupant_id(Room, Msg, Account))).

%% The room said so: a XEP-0452 notification's message (unwrap/2), from a
%% room the user knows: on the registration's mentions-only list, or in
%% their bookmarks. Another's is a room's message as any.
is_forwarded_mention(#message{meta = Meta}, Room, Nicks, To) ->
    maps:get(apush_mention, Meta, false) == true andalso
	(Nicks /= [] orelse is_bookmarked(To, Room)).

is_bookmarked(#jid{lserver = LServer} = JID, Room) ->
    bookmark(key(JID), LServer, Room) /= none.

%% The room in the user's bookmarks (XEP-0402): its name there, or undefined,
%% or none when it is in none. A bookmark is
%% remembered a minute, as it is asked for every push of a room's line, and
%% forgotten on every node when it is set anew or taken away. That there is
%% none is not remembered: a room just joined on a desktop is bookmarked in
%% the same moment, and has to ring the phone.
bookmark(Account, LServer, Room) ->
    Find = fun() ->
		   case find_bookmark(user(Account), LServer, Room) of
		       none -> error;
		       Found -> {ok, Found}
		   end
	   end,
    case ets_cache:lookup(?BOOKMARKS, {Account, Room}, Find) of
	{ok, Bookmark} -> Bookmark;
	error -> none
    end.

bookmark_set(LServer, Node, Publisher, Owner, Room, _Payload) ->
    bookmark_gone(LServer, Node, Publisher, Owner, Room).

bookmark_gone(_LServer, ?NS_BOOKMARKS, _Publisher, #jid{} = Owner, Room) ->
    ets_cache:delete(?BOOKMARKS, {key(Owner), Room}, lists:usort([node() | running_nodes()]));
bookmark_gone(_LServer, _Node, _Publisher, _Owner, _Room) ->
    ok.

find_bookmark(LUser, LServer, Room) ->
    try mod_pubsub:get_item({LUser, LServer, <<>>}, ?NS_BOOKMARKS, Room) of
	#pubsub_item{payload = [#xmlel{} = Conference | _]} -> {name, fxml:get_tag_attr_s(<<"name">>, Conference)};
	#pubsub_item{} -> {name, undefined};
	_ -> none
    catch _:_ ->
	    none
    end.

is_unreadable(#message{sub_els = Els}) ->
    lists:any(fun(#xmlel{name = <<"encrypted">>}) -> true;
		 (El) -> is_megolm(El) orelse is_el(El, <<"openpgp">>, <<"urn:xmpp:openpgp:0">>) orelse
			     is_el(El, <<"x">>, <<"jabber:x:encrypted">>)
	      end, Els).

%% Our nick in a text, the legacy rule (apushNickMentions, libtacky's
%% muc_legacy_mentions, libtacky#55): the nick as a whole word anywhere,
%% caseless, with or without a leading "@" ("Privet, Max", "@max:", not
%% "Maximum"), never inside a link or a code span (XEP-0393/Markdown
%% `code` and ``` blocks). A spot where a longer nick of the room's present
%% occupants is written whole ("Ann Bee", "ann.bee" for "ann") names that
%% one. Occupants is asked for them only when the nick is found, and gives
%% `error` for a room whose occupants are not known here; there the nick
%% ends at no "." or "-" that a letter or digit follows ("ann.bee",
%% "Ann-Marie" are not ann, "Ann Bee" still is).
text_mentions(<<>>, _Nick, _Occupants) ->
    false;
text_mentions(Text0, Nick, Occupants) ->
    Opts = [unicode, ucp, caseless],
    Text = lists:foldl(fun(P, T) -> re:replace(T, P, <<" ">>, [global, unicode, ucp, caseless, {return, binary}]) end,
		       Text0,
		       [<<"(?ms)^```.*?(?:^```[^\\S\\n]*$|\\z)">>,
			<<"(`+)[^`\\n](?:.*?[^`\\n])?\\1(?!`)">>,
			<<"(?:[a-z][a-z0-9+.-]*://|www\\.|xmpp:|mailto:)\\S+">>]),
    Word = fun(N) -> <<"(?<![\\p{L}\\p{N}_])", (quote(N))/binary, "(?![\\p{L}\\p{N}_])">> end,
    case re:run(Text, Word(Nick), [global, {capture, first, index} | Opts]) of
	{match, Found} ->
	    Spots = [Pos || [{Pos, _}] <- Found],
	    case Occupants() of
		{ok, Present} ->
		    Theirs = lists:append(
			       [[{S, L} || [{S, L}] <- Ms]
				|| O <- Present, string:length(O) > string:length(Nick),
				   re:run(O, Word(Nick), [{capture, none} | Opts]) == match,
				   {match, Ms} <- [re:run(Text, Word(O), [global, {capture, first, index} | Opts])]]),
		    lists:any(fun(Pos) -> not lists:any(fun({S, L}) -> Pos >= S andalso Pos < S + L end, Theirs) end,
			      Spots);
		error ->
		    Near = <<(quote(Nick))/binary, "[.-][\\p{L}\\p{N}]">>,
		    lists:any(fun(Pos) -> re:run(Text, Near, [anchored, {offset, Pos}, {capture, none} | Opts]) /= match end,
			      Spots)
	    end;
	nomatch ->
	    false
    end.

%% A nick as a regular expression that matches it literally.
quote(Nick) ->
    re:replace(Nick, <<"[\\\\^$.|?*+()\\[\\]{}-]">>, <<"\\\\&">>, [global, unicode, {return, binary}]).

%% The nicks of a room's present occupants, for a room of this server's
%% mod_muc (mod_apush_muc); `error` for another, or one that cannot answer.
present_nicks(Room) ->
    try is_muc_room(Room) andalso mod_apush_muc:present_nicks(Room) of
	false -> error;
	Found -> Found
    catch _:_ -> error
    end.

%% A reference's uri, or a reply's author: room@service/nick or the
%% account's bare JID, with or without xmpp:, percent-encoded or not, a
%% ?query dropped.
names_us(Uri, Room, Nicks, Account) ->
    Address = case Uri of
		  <<"xmpp:", A/binary>> -> A;
		  _ -> Uri
	      end,
    [Plain | _] = binary:split(Address, <<"?">>),
    case binary:split(uri_string:percent_decode(Plain), <<"/">>) of
	[Bare, Res] -> bare_key(Bare) == {ok, Room} andalso lists:member(catch jid:resourceprep(Res), Nicks);
	[Bare] -> bare_key(Bare) == {ok, Account}
    end.

%% A XEP-0513 <mention/> of us: by our occupant id in the room, by our
%% bare JID, or the whole room (#channel). One with <noping/> (the sender
%% asks not to notify) or <active/> (only who is active now, and a push is
%% for a user who is not) never is; the groups by role, affiliation, hats,
%% space or server are not followed.
explicit_mention(#xmlel{children = Children} = El, Msg, Room, Account) ->
    Attr = fun(Name) -> fxml:get_tag_attr_s(Name, El) end,
    is_el(El, <<"mention">>, ?NS_MENTIONS)
	andalso not lists:any(fun is_modifier/1, Children)
	andalso (Attr(<<"mentions">>) == <<?NS_MENTIONS/binary, "#channel">>
		 orelse jid_key(Attr(<<"jid">>)) == {ok, Account}
		 orelse (Attr(<<"occupantid">>) /= <<>>
			 andalso Attr(<<"occupantid">>) == occupant_id(Room, Msg, Account)));
explicit_mention(_El, _Msg, _Room, _Account) ->
    false.

is_modifier(#xmlel{name = Name} = El) when Name == <<"noping">>; Name == <<"active">> ->
    lists:member(xmlns(El), [<<>>, ?NS_MENTIONS]);
is_modifier(_) ->
    false.

%% A JID's bare part as the lists keep it, a full JID too.
jid_key(J) ->
    try {ok, key(jid:decode(J))} catch _:_ -> error end.

%% The room stamped our own XEP-0421 occupant id on the message.
is_own(Msg, Room, Account) ->
    case xmpp:get_subtag(Msg, #occupant_id{}) of
	#occupant_id{id = Id} -> Id == occupant_id(Room, Msg, Account);
	false -> false
    end.

%% Our XEP-0421 occupant id in Room, as mod_muc_room computes it
%% (mod_apush_muc): the hash of the room's salt, its JID and our bare JID
%% (the one the room sends to), the same for an occupant, a pending
%% session and a MucSub subscriber. `undefined` for a room this server
%% does not run or cannot reach.
occupant_id(Room, #message{to = To}, Account) ->
    Bare = case To of
	       #jid{} -> jid:encode(jid:remove_resource(To));
	       _ -> Account
	   end,
    case room_salt(Room) of
	{ok, {RoomJID, Salt}} ->
	    mod_apush_muc:occupant_id(RoomJID, Salt, Bare);
	error ->
	    undefined
    end.

%% The room's JID and salt (mod_apush_muc), kept ten minutes; a room not
%% found is asked again next time. Only a room of this server's mod_muc
%% has one: another server's, or a component's, is not asked for it.
room_salt(Room) ->
    try is_muc_room(Room) andalso
	    ets_cache:lookup(?ROOMS, Room, fun() -> mod_apush_muc:room_salt(Room) end) of
	false -> error;
	Found -> Found
    catch _:_ -> error
    end.

%% A room under one of the services this server's mod_muc runs.
is_muc_room(Room) ->
    #jid{lserver = Service} = jid:decode(Room),
    lists:any(fun(Host) -> gen_mod:is_loaded(Host, mod_muc) andalso
			       lists:member(Service, gen_mod:get_module_opt_hosts(Host, mod_muc))
	      end, ejabberd_option:hosts()).

%%--------------------------------------------------------------------
%% The grace period
%%--------------------------------------------------------------------
%% While the user is in a chat on one device, their others are not woken
%% for that chat's messages: held when the account read, wrote or typed
%% in the chat (or said XEP-0352 <active/> with it last in hand) within
%% the grace period on a resource other than the one this registration is
%% from, and that resource is still there: a session online in
%% ejabberd_sm, not pending and not marked away for want of an ack (push
%% review S1: a laptop whose lid closed held the phone for the rest of the
%% grace period). Only that chat: a message of any other chat is pushed
%% at once, though it reached the busy device too (the owner, 2026-12-14:
%% an account-wide grace period kept the phone silent for 14 minutes while
%% he chatted on the laptop, then let out a burst of stale pushes). Each
%% resource keeps its own time, so the phone's own activity does not wipe
%% out the laptop's.
%%
%% A message push held is deferred, not dropped: parked in the host's
%% process (the window's table, below) until the chat's grace period
%% ends, the latest per registration and chat, then sent as a trailing
%% push is -- through this hook again, so held again if the user is still
%% in the chat, not at all if the user read or wrote the chat meanwhile
%% (that cancels it, as it cancels a window), or the registration's own
%% session is active by then (its app has the message), or the message is
%% older than deferred_max by then (trailing/4: no stale pushes). A
%% session of the account marked away or closed looks at the account's
%% parked pushes at once.
held(Account, Chat, Resource, LServer) ->
    held_ms(Account, Chat, Resource, LServer) > 0.

%% 0, or how long the chat's grace period holds the registration's pushes
%% yet: until the latest time a live resource other than Resource was in
%% the chat plus the grace period.
held_ms(Account, Chat, Resource, LServer) ->
    case {grace_ms(LServer), ets_cache:lookup(?GRACE, {Account, grace_chat(Chat)})} of
	{0, _} ->
	    0;
	{Grace, {ok, #{} = Seen}} ->
	    Now = now_ms(),
	    User = user(Account),
	    lists:max([0 | [When + Grace - Now || {R, When} <- maps:to_list(Seen),
						 R /= Resource, Now - When < Grace,
						 is_live(User, LServer, R)]]);
	_ ->
	    0
    end.

%% A room's private chat is in the grace period as the room, as a read
%% names it (read_since/3).
grace_chat(Chat) ->
    try key(jid:decode(Chat)) catch _:_ -> Chat end.

%% The resource has a session online that is neither pending nor marked
%% away (mark_away/1).
is_live(User, LServer, Resource) ->
    case ejabberd_sm:get_user_info(User, LServer, Resource) of
	offline -> false;
	Info -> not proplists:get_bool(?AWAY, Info)
    end.

%% The account was in Chat on Resource now: the chat's grace period
%% starts over.
busy(LServer, Account, Resource, Chat) ->
    tell_owner(Account, busy_here, [LServer, Account, Resource, grace_chat(Chat)]).

busy_here(LServer, Account, Resource, Chat) ->
    case grace_ms(LServer) of
	0 ->
	    ok;
	Grace ->
	    Now = now_ms(),
	    Key = {Account, Chat},
	    Seen = case ets_cache:lookup(?GRACE, Key) of
		       {ok, #{} = M} -> maps:filter(fun(_, When) -> Now - When < Grace end, M);
		       _ -> #{}
		   end,
	    ets_cache:update(?GRACE, Key, {ok, Seen#{Resource => Now}}, fun() -> ok end),
	    ok
    end.

%% What else a device sends that says the user is at it, beyond what
%% reads or writes a chat (note_activity/2): typing (XEP-0085 composing,
%% paused or active, in the clear), a reaction, a correction, a
%% retraction or a vote. Not what a client sends by itself: a receipt in
%% the clear, <inactive/> or <gone/>, nor a signal sealed in an OMEMO 2
%% envelope, whatever the session's CSI state (push review S4: libtacky
%% seals the receipt it sends for each incoming message, so a focused
%% desktop with nobody at it held the phone for every message after the
%% first). Activity only: the chat's count and its read push stay
%% note_activity/2's. The chat, for last_chat/2.
note_busy(#message{type = T, to = #jid{} = To} = Msg, #{jid := #jid{lserver = S, lresource = R} = JID})
  when T == chat; T == groupchat ->
    case is_typing(Msg) orelse is_quiet_kind(Msg) of
	true -> busy(S, key(JID), R, key(To)), [key(To)];
	false -> []
    end;
note_busy(_Msg, _State) ->
    [].

is_typing(#message{sub_els = Els}) ->
    lists:any(fun(El) -> lists:any(fun(Name) -> is_el(El, Name, ?NS_CHATSTATES) end,
				   [<<"composing">>, <<"paused">>, <<"active">>])
	      end, top(Els)).

%% XEP-0352: the client says it is in use (the desktop's window focused or
%% in view, the phone's app in front): the grace period starts on its
%% resource for the chat the session last read, wrote or typed in
%% (last_chat/2), none if it has not -- the app focused says nothing of
%% the other chats (the owner, 2026-12-14) -- and on a change from
%% inactive to active only (push review S3).
%% libtacky says its word again after every stream resumption, and a
%% focused desktop with nobody at it said <active/> on each reconnect or
%% wake from suspend. So the last word is kept in the session's state
%% (apush_csi; carried over to the resumed session, c2s_copy_session/2),
%% and an <active/> after <active/>, or as a session's first word, is no
%% activity.
csi_activity(#{jid := #jid{lserver = S, lresource = R} = JID} = State, Word)
  when Word == active; Word == inactive ->
    case {maps:get(apush_csi, State, undefined), Word, maps:get(apush_chat, State, none)} of
	{inactive, active, Chat} when Chat /= none -> busy(S, key(JID), R, Chat);
	_ -> ok
    end,
    [seen(JID, active) || Word == active],
    State#{apush_csi => Word};
csi_activity(State, _) ->
    State.

%% A session resumed (XEP-0198): the CSI word the old one said last, and
%% its last chat. The phone is connected again (seen/2).
c2s_copy_session(State, Old) ->
    [seen(JID, connected) || #{jid := JID} <- [Old]],
    maps:merge(State, maps:with([apush_csi, apush_chat, apush_session, apush_rooms], Old)).

%% The account's own XEP-0490 read position (a PEP event of its MDS node,
%% from its bare JID), to a session that said it is not in use (XEP-0352
%% inactive): sent now, past mod_client_state's queue, which would hold
%% it until the device says <active/>, resumes or is sent a stanza from
%% the account itself. It is what a device that keeps its session (an
%% Android app staying connected, its session online and answering, so
%% given no read push) hears a chat read elsewhere by: for a room, the
%% only word of it. As mod_client_state does not hold the account's own
%% chat states either: they keep its devices in step.
c2s_filter_send({#message{from = #jid{luser = U, lserver = S, lresource = <<>>}, meta = Meta} = Msg,
		 #{csi_state := inactive, jid := #jid{luser = U, lserver = S}} = State} = Acc) ->
    case xmpp:get_subtag(Msg, #ps_event{}) of
	#ps_event{items = #ps_items{node = ?NS_MDS}} ->
	    {Msg#message{meta = Meta#{csi_resend => true}}, State};
	_ ->
	    Acc
    end;
c2s_filter_send(Acc) ->
    Acc.

now_ms() ->
    erlang:monotonic_time(millisecond).

%%--------------------------------------------------------------------
%% The account's node
%%--------------------------------------------------------------------
%% In a cluster an account's devices may sit on different nodes, and a
%% push is made on any: the session's node for a session going pending,
%% the node routing the stanza for a device with no session. What this
%% module keeps of an account (its grace period, counts, read times, calls
%% pushed, requests pushed, windows and deferred pushes, all in memory) is
%% kept on one node, the account's, and every decision about the account
%% is made there: the first running node by a hash of the account and the
%% node, so a node joining or leaving moves only its share of the
%% accounts (and their state is lost, as in a restart). A node alone is
%% every account's. The call goes with the push's marks in the process
%% dictionary; when the account's node cannot be reached the decision is
%% made here, as a node alone would.
%% These run in the session of whoever writes, and a host gone without a
%% word (its power, its link) is a running node to the others until
%% Erlang's tick runs out, a minute. So what only tells the account's node
%% something is sent and not waited for (tell_owner/3), and a decision is
%% waited for OWNER_TIMEOUT at most, and not asked again of a node that
%% did not answer in that time for SILENT_FOR: made here meanwhile.
-define(CONTEXT, [?QUEUED, ?FULL, ?TRAILING, ?SIBLING, ?READ, ?CALLEND, ?SUBSCRIBE, ?SUBSCRIBE_SENT]).
-define(HERE, apush_here).	% process dictionary: on the account's node already
-define(OWNER_TIMEOUT, 1000).
-define(SILENT_FOR, 30000).

tell_owner(Account, F, Args) ->
    case get(?HERE) == true orelse owner(Account, running_nodes()) of
	Node when Node == node(); Node == true -> apply(?MODULE, F, Args);
	Node -> tell_node(Node, F, Args)
    end,
    ok.

tell_node(Node, F, Args) ->
    case silent(Node) of
	true -> apply(?MODULE, F, Args);
	false -> erpc:cast(Node, ?MODULE, on_owner_here, [F, Args, []])
    end.

%% Node did not answer in time, less than SILENT_FOR ago.
silent(Node) ->
    case persistent_term:get({?MODULE, silent, Node}, undefined) of
	undefined -> false;
	Since -> now_ms() - Since < ?SILENT_FOR
    end.

on_owner(Account, F, Args) ->
    case get(?HERE) == true orelse owner(Account, running_nodes()) of
	Node when Node == node(); Node == true -> apply(?MODULE, F, Args);
	Node -> on_owner(Node, Account, F, Args)
    end.

on_owner(Node, Account, F, Args) ->
    case silent(Node) of
	true -> apply(?MODULE, F, Args);
	false -> ask_owner(Node, Account, F, Args)
    end.

ask_owner(Node, Account, F, Args) ->
    try erpc:call(Node, ?MODULE, on_owner_here, [F, Args, [{K, get(K)} || K <- ?CONTEXT]], ?OWNER_TIMEOUT) of
	{Result, Sent} ->
	    [put(?SUBSCRIBE_SENT, Sent) || is_integer(Sent)],
	    Result
    catch Class:Reason ->
	    %% (a small integer: putting it anew costs the other processes nothing)
	    [persistent_term:put({?MODULE, silent, Node}, now_ms()) || Reason == {erpc, timeout}],
	    ?WARNING_MSG("~ts's node ~ts cannot be asked (~p:~p): deciding here", [Account, Node, Class, Reason]),
	    apply(?MODULE, F, Args)
    end.

%% On the account's node: F with the caller's marks.
on_owner_here(F, Args, Context) ->
    put(?HERE, true),
    [put(K, V) || {K, V} <- Context, V /= undefined],
    Result = apply(?MODULE, F, Args),
    {Result, get(?SUBSCRIBE_SENT)}.

owner(_Account, [Node]) ->
    Node;
owner(Account, [_, _ | _] = Nodes) ->
    element(2, lists:max([{erlang:phash2({Account, N}), N} || N <- Nodes]));
owner(_Account, []) ->
    node().

running_nodes() ->
    try ejabberd_cluster:get_nodes() catch _:_ -> [] end.

%%--------------------------------------------------------------------
%% The window
%%--------------------------------------------------------------------
%% `send` or `hold`: a message push, unless it is the trailing one, asks
%% the host's process; anything else, and everything when push_window is
%% 0 or the process cannot answer, is sent. The window is the
%% registration's (account, App Server, node) and the chat's. A mention
%% is never held: it is sent and opens the window, or, in an open one,
%% keeps it and takes the place of what was held (its push counts that
%% too), so the trailing push is still the latest message's and the
%% mention flag rides its own push.
throttle(LServer, #iq{to = To, sub_els = [#pubsub{publish = #ps_publish{node = Node}}]},
	 #{kind := message, account := Account, chat := Chat} = Summary, Pkt) ->
    Key = {Account, Chat, jid:tolower(To), Node},
    case {window_ms(LServer), get(?TRAILING)} of
	{0, undefined} ->
	    %% with no window, the process holds only pushes the grace
	    %% period deferred: this one stands for the key's
	    unpark(LServer, Key),
	    send;
	{_, true} ->
	    send;
	{Ms, undefined} ->
	    What = case Summary of
		       #{mention := true} -> mention;
		       _ -> message
		   end,
	    %% stamped: a trailing push the grace period defers keeps when
	    %% its message came (deferred_max)
	    try gen_server:call(proc(LServer), {What, Key, stamped(Pkt), Ms})
	    catch exit:_ -> send
	    end
    end;
throttle(LServer, #iq{to = To, sub_els = [#pubsub{publish = #ps_publish{node = Node}}]},
	 #{kind := sealed, account := Account}, none) ->
    %% queue_wake/1: no line to hold, so sent or not, by the brake as one with
    %% no sign (apushd counts it as one)
    try gen_server:call(proc(LServer), {queue_wake, {Account, {sealed, false}, jid:tolower(To), Node}})
    catch exit:_ -> hold
    end;
throttle(LServer, IQ, #{kind := sealed} = Summary, Pkt) ->
    sealed(LServer, IQ, Summary, Pkt, case get(?TRAILING) of true -> trailing; _ -> now end);
throttle(_LServer, _IQ, _Summary, _Pkt) ->
    send.

%% `send` or `hold`: a sealed wake for the message Pkt. The registration has
%% one window for the messages with no sign and one place for the signed ones
%% the brake holds, in the table below under {sealed, Any} instead of a chat;
%% each holds the newest message of each room. What: `now`, `trailing` (what
%% was held, going at its window's end) or {hold, Ms} (not now, whatever the
%% window: the grace period, an App Server away). Held when the process does
%% not answer: a room's every line must not wake the phone.
sealed(LServer, #iq{to = To, sub_els = [#pubsub{publish = #ps_publish{node = Node}, publish_options = Reg}]},
       #{account := Account, any := Any}, Pkt, What) ->
    sealed(LServer, {Account, {sealed, Any}, jid:tolower(To), Node}, field(<<"apushResource">>, Reg), Pkt, What, sealed_ms(LServer)).

sealed(LServer, {Account, _, _, _} = Key, Resource, Pkt, What, Window) ->
    Line = {chat(unwrap(Pkt, Account)), stamped(Pkt)},
    try gen_server:call(proc(LServer), {sealed, Key, Resource, Line, What, Window})
    catch exit:_ -> hold
    end.

%% The account's device (Resource) is connected: it fetches what its sealed
%% wakes were held for, so none goes for that; How `active`, the app in use
%% (XEP-0352), ends the windows too. Asked of the process only when it has one.
seen(#jid{lserver = LServer, lresource = Resource} = JID, How) ->
    tell_owner(key(JID), seen_here, [LServer, {key(JID), Resource}, How]).

seen_here(LServer, {Account, Resource}, How) ->
    Proc = proc(LServer),
    case catch ets:select_count(Proc, [{sealed_rows(Account, Resource), [], [true]}]) of
	N when is_integer(N), N > 0 -> gen_server:cast(Proc, {seen, Account, Resource, How});
	_ -> ok
    end.

%% The registration (all of the App Server's, with no node) switched off:
%% nothing is held for it.
disabled_here(LServer, Account, PushLJID, Node) ->
    gen_server:cast(proc(LServer), {disabled, Account, PushLJID, case Node of <<>> -> '_'; _ -> Node end}).

sealed_rows(Account, Resource) ->
    {{Account, {sealed, '_'}, '_', '_'}, '_', '_', {sealed, '_', Resource}}.

%% The user read or wrote the chat: its windows close with nothing sent, a
%% sealed wake is held no more for it,
%% and its pushes the grace period deferred go. Asked of the process only
%% when it has one.
cancel(LServer, Account, Chat) ->
    Proc = proc(LServer),
    case catch ets:select_count(Proc, [{{{Account, Chat, '_', '_'}, '_', '_', '_'}, [], [true]},
				       {sealed_rows(Account, '_'), [], [true]}]) of
	N when is_integer(N), N > 0 -> gen_server:cast(Proc, {read, Account, Chat});
	_ -> ok
    end.

%% A push the grace period holds (verdict/4), or one for an App Server
%% that is away (hold_away/4), parked in the process until
%% Ms from now: the latest per registration and chat. Lost, with a
%% warning, when the process cannot take it.
park(LServer, #iq{to = To, sub_els = [#pubsub{publish = #ps_publish{node = Node}}]},
     Account, Chat, Pkt, Ms) ->
    Key = {Account, Chat, jid:tolower(To), Node},
    case catch gen_server:call(proc(LServer), {park, Key, Pkt, Ms}) of
	ok -> ok;
	Err -> ?WARNING_MSG("A push to ~ts to be held is lost: ~p", [Account, Err])
    end.

%% A push sent for Key: the one the grace period deferred for it, older,
%% goes. Asked of the process only when it has one.
unpark(LServer, Key) ->
    Proc = proc(LServer),
    case catch ets:select_count(Proc, [{{Key, '_', '_', grace}, [], [true]}]) of
	N when is_integer(N), N > 0 -> gen_server:cast(Proc, {unpark, Key});
	_ -> ok
    end.

%% A session of the account is away or gone: its parked pushes are looked
%% at again now. Asked of the process only when it has one.
recheck(LServer, Account) ->
    tell_owner(Account, recheck_here, [LServer, Account]).

recheck_here(LServer, Account) ->
    Proc = proc(LServer),
    case catch ets:select_count(Proc, [{{{Account, '_', '_', '_'}, '_', '_', grace}, [], [true]},
				       {sealed_rows(Account, '_'), [], [true]}]) of
	N when is_integer(N), N > 0 -> gen_server:cast(Proc, {recheck, Account});
	_ -> ok
    end.

proc(Host) ->
    gen_mod:get_module_proc(Host, ?MODULE).

%% The host's process: an ordered set of {{Account, Chat, PushLJID, Node},
%% Ref, Held, Kind}, Held the latest message held (or none), Ref the
%% timer's, so that a closed window's timer does not close a newer one,
%% Kind `window` (the push window) or `grace` (a push the grace period
%% deferred, or one held for an App Server away: no window, a message push
%% for the key goes out at once and takes its place). A held call's Chat is
%% {call, Id}. A sealed wake's window has {sealed, Any} for the Chat, a map of
%% rooms to their newest messages for Held, and {sealed, Row, Resource} for
%% the Kind, Row the wakes in a row (sealed/5), 0 or below (that many) when
%% none opened this window: what is held only waits for its time. Nothing is sent while the key's App Server is not connected:
%% what comes due waits on.
init([Host, _Opts]) ->
    Tab = ets:new(proc(Host), [named_table, protected, ordered_set, {read_concurrency, true}]),
    erlang:send_after(?SWEEP_FIRST, self(), sweep),
    {ok, {Host, Tab}}.

handle_call({What, Key, Pkt, Ms}, _From, {_Host, Tab} = State) when What == message; What == mention ->
    Reply = case ets:lookup(Tab, Key) of
		[{Key, Ref, _, window}] when What == mention ->
		    ets:insert(Tab, {Key, Ref, none, window}),
		    send;
		[{Key, Ref, _, window}] ->
		    ets:insert(Tab, {Key, Ref, Pkt, window}),
		    hold;
		Found ->
		    %% none, or a deferred push this one stands for
		    open(Tab, Key, none, window, Ms, Found /= []),
		    send
	    end,
    {reply, Reply, State};
handle_call({park, Key, Pkt, Ms}, _From, {_Host, Tab} = State) ->
    Reply = case ets:lookup(Tab, Key) of
		[{Key, Ref, _, Kind}] ->
		    %% an open window's trailing push, or the deferred one,
		    %% is this one now, at its own time
		    ets:insert(Tab, {Key, Ref, Pkt, Kind}),
		    ok;
		[] ->
		    case open(Tab, Key, Pkt, grace, Ms, false) of
			true -> ok;
			false -> full
		    end
	    end,
    {reply, Reply, State};
handle_call({sealed, Key, Resource, {Chat, Pkt}, What, Window}, _From, {_Host, Tab} = State) ->
    {Account, {sealed, Any}, _, _} = Key,
    %% past an account's share of windows, or in a table half full (the other
    %% half is the ordinary pushes'): none, and so no wake that would need one
    Open = fun(Held, Row, Ms, Replaces) ->
		   (Replaces orelse ets:select_count(Tab, [{sealed_rows(Account, '_'), [], [true]}]) < ?SEALED_SHARE)
		       andalso (Replaces orelse ets:info(Tab, size) < ?MAX_WINDOWS div 2)
		       andalso open(Tab, Key, Held, {sealed, Row, Resource}, Ms, Replaces)
	   end,
    Keep = fun(Ms) ->
		   Open(#{Chat => Pkt}, 0, Ms, false) orelse
		       ?WARNING_MSG("A sealed wake to ~ts to be held is lost: too many are held", [Account]),
		   hold
	   end,
    %% the line that came later stays: an older one may be put back
    With = fun(#{Chat := Old} = Held) -> case arrived(Old) > arrived(Pkt) of true -> Held; false -> Held#{Chat => Pkt} end;
	      (Held) -> Held#{Chat => Pkt}
	   end,
    Reply = case {ets:lookup(Tab, Key), What} of
		{_, trailing} when not Any ->
		    send;	% its window is open anew already
		{[{Key, Ref, Held, {sealed, Row, _} = Kind}], now} when Any; Row =< 0 ->
		    %% what is held there waits for the grace period of its room
		    %% or for the brake: only the brake holds this one too. An
		    %% older line of this one's room needs no wake then
		    Rest = maps:remove(Chat, Held),
		    case brake(Key) of
			0 when Any -> ets:insert(Tab, {Key, Ref, Rest, Kind}), send;
			0 -> Open(Rest, 1 - Row, sealed_length(1 - Row, Window), true), send;
			_ -> ets:insert(Tab, {Key, Ref, With(Held), Kind}), hold
		    end;
		{[{Key, Ref, Held, Kind}], _} ->
		    ets:insert(Tab, {Key, Ref, With(Held), Kind}),
		    hold;
		{[], {hold, Ms}} ->
		    Keep(Ms);
		{[], _} ->
		    case brake(Key) of
			0 when Any -> send;
			0 -> case Open(#{}, 1, Window, false) of true -> send; false -> hold end;
			Ms -> Keep(Ms)
		    end
	    end,
    Reply == send andalso brake_take(Key),
    {reply, Reply, State};
handle_call({queue_wake, Key}, _From, State) ->
    case brake(Key) of
	0 -> brake_take(Key), {reply, send, State};
	_ -> {reply, hold, State}
    end;
handle_call(Request, _From, State) ->
    ?WARNING_MSG("Unexpected call: ~p", [Request]),
    {reply, {error, badarg}, State}.

handle_cast({read, Account, Chat}, {_Host, Tab} = State) ->
    ets:match_delete(Tab, {{Account, Chat, '_', '_'}, '_', '_', '_'}),
    [ets:insert(Tab, {Key, Ref, maps:remove(Chat, Held), Kind})
     || {Key, Ref, Held, Kind} <- ets:match_object(Tab, sealed_rows(Account, '_'))],
    {noreply, State};
handle_cast({unpark, Key}, {_Host, Tab} = State) ->
    ets:match_delete(Tab, {Key, '_', '_', grace}),
    {noreply, State};
handle_cast({recheck, Account}, {Host, Tab} = State) ->
    lists:foreach(fun({Key, _, Held, grace}) ->
			  ets:delete(Tab, Key),
			  spawn(fun() -> trailing(Host, Key, Held, grace) end)
		  end, ets:match_object(Tab, {{Account, '_', '_', '_'}, '_', '_', grace})),
    %% the sealed lines that only wait for their time, too
    [begin
	 ets:delete(Tab, Key),
	 Held == #{} orelse sealed_close(Host, Tab, Key, Held, Kind)
     end || {Key, _, Held, {sealed, Row, _} = Kind} <- ets:match_object(Tab, sealed_rows(Account, '_')), Row =< 0],
    {noreply, State};
handle_cast({seen, Account, Resource, How}, {_Host, Tab} = State) ->
    [case How of
	 active -> ets:delete(Tab, Key);
	 connected -> ets:insert(Tab, {Key, Ref, #{}, Kind})
     end || {Key, Ref, _, Kind} <- ets:match_object(Tab, sealed_rows(Account, Resource))],
    {noreply, State};
handle_cast({disabled, Account, PushLJID, Node}, {_Host, Tab} = State) ->
    ets:match_delete(Tab, {{Account, {sealed, '_'}, PushLJID, Node}, '_', '_', '_'}),
    {noreply, State};
handle_cast({unsent, Key, Ref}, {_Host, Tab} = State) ->
    %% no wake went at the window's end: with nothing held since it is over
    case ets:lookup(Tab, Key) of
	[{Key, Ref, Held, _}] when Held == #{} -> ets:delete(Tab, Key);
	[{Key, Ref, Held, {sealed, Row, Resource}}] -> ets:insert(Tab, {Key, Ref, Held, {sealed, 1 - Row, Resource}});
	_ -> ok
    end,
    {noreply, State};
handle_cast(Msg, State) ->
    ?WARNING_MSG("Unexpected cast: ~p", [Msg]),
    {noreply, State}.

handle_info({close, Key, Ref}, {Host, Tab} = State) ->
    case ets:lookup(Tab, Key) of
	[{Key, Ref, Held, {sealed, _, _} = Kind}] ->
	    ets:delete(Tab, Key),
	    Held == #{} orelse sealed_close(Host, Tab, Key, Held, Kind);
	[{Key, Ref, Held, Kind}] ->
	    ets:delete(Tab, Key),
	    {_, Chat, {_, Service, _}, _} = Key,
	    case Held /= none andalso is_away(Service) andalso not is_stale(Host, Key, Held) of
		true -> open(Tab, Key, Held, grace, away_ms(Host, Chat), true);
		false -> Held /= none andalso spawn(fun() -> trailing(Host, Key, Held, Kind) end)
	    end;
	_ ->
	    ok
    end,
    {noreply, State};
handle_info(sweep, {Host, _Tab} = State) ->
    sweep(Host),
    erlang:send_after(?SWEEP_EVERY, self(), sweep),
    {noreply, State};
handle_info(Info, State) ->
    ?WARNING_MSG("Unexpected info: ~p", [Info]),
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

%% A window or a deferred push for Key, closing in Ms; whether it was
%% opened: past ?MAX_WINDOWS, only in place of one there (Replaces).
open(Tab, Key, Held, Kind, Ms, Replaces) ->
    case Replaces orelse ets:info(Tab, size) < ?MAX_WINDOWS of
	true ->
	    Ref = make_ref(),
	    ets:insert(Tab, {Key, Ref, Held, Kind}),
	    erlang:send_after(Ms, self(), {close, Key, Ref}),
	    true;
	false ->
	    false
    end.

%% A sealed wake's window ends with messages held. Its App Server away, or
%% the brake on: they wait on. Else one wake for them, decided outside this process; the window
%% with no sign starts anew before it, so that what comes meanwhile is held.
sealed_close(Host, Tab, {_, {sealed, Any}, {_, Service, _}, _} = Key, Held, {sealed, Row, Resource} = Kind) ->
    case {is_away(Service), brake(Key)} of
	{true, _} ->
	    Oldest = erlang:system_time(millisecond) - ?SEALED_AWAY,
	    Young = maps:filter(fun(_, Pkt) -> arrived(Pkt) > Oldest end, Held),
	    Young == #{} orelse not is_push_service(Service)
		orelse open(Tab, Key, Young, Kind, away_ms(Host, sealed), true);
	{false, Ms} when Ms > 0 ->
	    open(Tab, Key, Held, Kind, Ms, true);
	_ ->
	    Next = abs(Row) + 1,
	    Any orelse open(Tab, Key, #{}, {sealed, Next, Resource}, sealed_length(Next, sealed_ms(Host)), true),
	    Ref = case ets:lookup(Tab, Key) of [{_, R, _, _}] -> R; [] -> none end,
	    spawn(fun() -> sealed_trailing(Host, Key, Resource, Ref, Held) end)
    end.

%% The window after the Row-th wake in a row.
sealed_length(Row, Window) when Row >= ?SEALED_ROW -> max(?SEALED_LONG, Window);
sealed_length(_Row, Window) -> Window.

%% The brake: 0, the registration has a wake for a message of Key's kind
%% (signed or not), or how long until it has. apushd drops without a word
%% what passes the limits of a device's token, so it is held here: ten, then
%% one per 6 minutes (its measure for FCM), and at an App Server that is not
%% this server's own, where all other servers share half of it, five, then
%% one per 12. A few seconds more each, so that a push that was quicker than
%% the one before does not come too early. Messages with no sign leave half
%% of them to the signed. Kept as one time: when all of them are back.
brake({_, {sealed, Any}, {_, Service, _}, _} = Key) ->
    {Burst, Every} = brake_measure(Service),
    Most = case Any of true -> Burst; false -> Burst div 2 end,
    max(0, brake_back(Key) - now_ms() - (Most - 1) * Every).

brake_take({Account, _, {_, Service, _} = PushLJID, Node} = Key) ->
    {_, Every} = brake_measure(Service),
    ets_cache:update(?BRAKE, {Account, PushLJID, Node}, {ok, brake_back(Key) + Every}, fun() -> ok end).

brake_back({Account, _, PushLJID, Node}) ->
    case ets_cache:lookup(?BRAKE, {Account, PushLJID, Node}) of
	{ok, When} -> max(When, now_ms());
	_ -> now_ms()
    end.

brake_measure(Service) ->
    case is_push_service(Service) of
	true -> {10, timer:seconds(365)};
	false -> {5, timer:seconds(725)}
    end.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

%% The sweep: every registration no session has enabled for stale_after
%% days goes, through mod_push's delete_old_push_sessions -- any client's,
%% every host's, as the command does; a host with 0 sweeps nothing.
sweep(Host) ->
    case stale_days(Host) of
	0 -> ok;
	Days -> mod_push:delete_old_sessions(Days),
		sweep_siblings(Host, Days)
    end.

stale_days(Host) ->
    try mod_apush_opt(Host, stale_after) catch _:_ -> 0 end.

%% The trailing push, as mod_push sends any: to the registration as it is
%% stored now (none if it was disabled or dropped meanwhile), through this
%% hook again -- marked, so it is sent and opens no window, but still
%% dropped if muted, and deferred again within the grace period -- and
%% mod_push's own handling of the answer. A push the grace period
%% deferred (Kind grace) is not sent to a registration whose session is
%% active by now: its app has the message; nor when the message is older
%% than deferred_max by now: no burst of stale pushes.
trailing(LServer, {Account, _, _, _} = Key, Pkt, Kind) ->
    case Kind == grace andalso is_stale(LServer, Key, Pkt) of
	true ->
	    ?INFO_MSG("No deferred push to ~ts: it is too old", [Account]);
	false ->
	    trailing_send(LServer, Key, Pkt, Kind)
    end.

%% Whether what is held came too long ago to be sent still: a call by
%% ?CALL_HOLD, a message by deferred_max.
is_stale(LServer, {_, Chat, _, _}, Pkt) ->
    Max = case Chat of
	      {call, _} -> ?CALL_HOLD;
	      %% (a second more: the grace period is as long, by default, and a
	      %% line that came the moment after the typing goes at its end)
	      _ -> deferred_max_ms(LServer) + 1000
	  end,
    erlang:system_time(millisecond) - arrived(Pkt) > Max.

trailing_send(LServer, {Account, _Chat, PushLJID, Node}, Pkt, Kind) ->
    LUser = user(Account),
    Mod = gen_mod:db_mod(LServer, mod_push),
    case Mod:lookup_sessions(LUser, LServer, PushLJID) of
	{ok, Sessions} ->
	    Active = case Kind of
			 grace -> active_ids(LUser, LServer);
			 window -> []
		     end,
	    put(?TRAILING, true),
	    mod_push:notify(LUser, LServer, [S || {ID, _, N, _} = S <- Sessions, N == Node,
						  not lists:member(ID, Active)], Pkt, recv),
	    [push_sibling(LServer, Sib, Pkt)
	     || #apush_sibling{id = ID, node = N, service = P} = Sib <- siblings(LUser, LServer),
		N == Node, P == PushLJID, not lists:member(ID, Active)];
	{error, _} = Err ->
	    ?WARNING_MSG("No trailing push to ~ts: ~p", [Account, Err])
    end.

%% One wake for the messages held (Held, by room), for the newest that still
%% wants one: by the registration as it is stored now, its own session not
%% active, the room not read since. A room in its grace period is held again.
%% No wake: the process is told (Ref its window).
sealed_trailing(LServer, {Account, {sealed, Any}, PushLJID, _} = Key, Resource, Ref, Held) ->
    LUser = user(Account),
    try
	{ok, Found} = (gen_mod:db_mod(LServer, mod_push)):lookup_sessions(LUser, LServer, PushLJID),
	{Found, siblings(LUser, LServer)}
    of
	{Sessions, Siblings} -> sealed_trailing(LServer, Key, Ref, Held, Any, Sessions, Siblings)
    catch Class:Reason ->
	    %% the database did not answer: later again
	    ?WARNING_MSG("No sealed wake for ~ts yet: ~p:~p", [Account, Class, Reason]),
	    [sealed(LServer, Key, Resource, Pkt, {hold, ?SEALED_AGAIN}, 0) || Pkt <- maps:values(Held)],
	    gen_server:cast(proc(LServer), {unsent, Key, Ref})
    end.

sealed_trailing(LServer, {Account, _, PushLJID, Node} = Key, Ref, Held, Any, Sessions, Siblings) ->
    LUser = user(Account),
    Active = active_ids(LUser, LServer),
    Regs = [{X, fun(Pkt) -> mod_push:notify(LUser, LServer, [S], Pkt, recv) end}
	    || {ID, _, N, X} = S <- Sessions, N == Node, not lists:member(ID, Active)]
	++ [{X, fun(Pkt) -> push_sibling(LServer, Sib, Pkt) end}
	    || #apush_sibling{id = ID, node = N, service = P, xdata = X} = Sib <- Siblings,
	       N == Node, P == PushLJID, not lists:member(ID, Active)],
    Newest = lists:sort(fun(A, B) -> arrived(A) >= arrived(B) end, maps:values(Held)),
    Verdicts = [{verdict(Account, LServer, X, Pkt), Pkt, X, Send} || {X, Send} <- Regs, Pkt <- Newest],
    case [{Send, Pkt} || {{push, #{kind := sealed, any := A}}, Pkt, _, Send} <- Verdicts, A == Any] of
	[{Send, Pkt} | _] ->
	    put(?TRAILING, true),
	    Send(Pkt);
	[] ->
	    [sealed(LServer, Key, field(<<"apushResource">>, X), Pkt, {hold, Ms}, 0) || {{hold, _, Ms}, Pkt, X, _} <- Verdicts],
	    gen_server:cast(proc(LServer), {unsent, Key, Ref})
    end.

%%--------------------------------------------------------------------
%% The summary
%%--------------------------------------------------------------------
%% A sealed wake's: the message that made it, and of a signed one the room,
%% which a phone that cannot decrypt it names.
sealed_summary(Account, LServer, #message{from = From} = Msg, Any) ->
    Base = with(id, short_id(Msg#message.id),
		#{v => 2, kind => sealed, account => Account, any => Any, t => erlang:system_time(millisecond)}),
    case Any of
	true -> fitting(with(name, capped(bookmark_name(Account, LServer, jid:remove_resource(From))), Base#{chat => chat(Msg)}));
	false -> Base
    end.

%% The length of every sealed wake's summary, signed or not, in bytes: spaces
%% follow the JSON (plain/1), since the box's own length would tell the push
%% service that somebody was mentioned.
-define(SEALED_SIZE, 1024).

%% The room's name is cut to fit it, the room left out if that is not enough.
fitting(Summary) ->
    case {iolist_size(json:encode(Summary)) > ?SEALED_SIZE, Summary} of
	{true, #{name := Name}} ->
	    fitting(with(name, string:slice(Name, 0, string:length(Name) - 1), maps:remove(name, Summary)));
	{true, #{chat := _}} ->
	    maps:remove(chat, Summary);
	_ ->
	    Summary
    end.

%% What is sealed: the summary's JSON.
plain(#{kind := sealed} = Summary) ->
    Json = iolist_to_binary(json:encode(Summary)),
    <<Json/binary, (binary:copy(<<" ">>, ?SEALED_SIZE - byte_size(Json)))/binary>>;
plain(Summary) ->
    iolist_to_binary(json:encode(Summary)).

message_summary(Account, LServer, #message{from = From, type = Type} = Msg, Verdict) ->
    Chat = chat(Msg),
    Base0 = #{v => 2, kind => message, account => Account, chat => Chat,
	      count => bump(Account, Chat, message_key(Msg)),
	      t => erlang:system_time(millisecond)},
    Base1 = case Verdict of
		mention -> Base0#{mention => true};
		%% a quiet chat's push: silent, as a message sent quietly is,
		%% and quiet to say why (libtacky#57)
		quiet -> Base0#{quiet => true, silent => true};
		_ -> Base0
	    end,
    Base = case is_silent(Msg) of
	       true -> Base1#{silent => true};
	       false -> Base1
	   end,
    Named = case Type == groupchat orelse is_muc_private(Msg) of
		true ->
		    with(nick, capped(From#jid.resource),
			 with(name, capped(bookmark_name(Account, LServer, jid:remove_resource(From))), Base));
		false ->
		    with(name, capped(contact_name(Account, LServer, From, Msg)), Base)
	    end,
    with(archive_id, short_id(archive_id(Msg, Account, Chat)), with(id, short_id(Msg#message.id), Named)).

%% What a sender chooses decides no push's shape (review 2026-12-22 M3):
%% apushd leaves out an envelope past 3072 characters and pushes without
%% it, sender and ids and all. A name or a nick is cut to ?NAME_MAX
%% characters (one that is no UTF-8 is left out); an id longer than
%% ?ID_MAX bytes is left out (one that long names no message a device
%% could match anyway; a call's is empty).
-define(NAME_MAX, 128).

capped(Name) when is_binary(Name) ->
    case unicode:characters_to_list(Name) of
	L when is_list(L), length(L) > ?NAME_MAX -> unicode:characters_to_binary(lists:sublist(L, ?NAME_MAX));
	L when is_list(L) -> Name;
	_ -> undefined
    end;
capped(Name) ->
    Name.

short_id(Id) when is_binary(Id), byte_size(Id) > ?ID_MAX -> undefined;
short_id(Id) -> Id.

%% apushd's limit on an envelope, 3072 characters of base64, as JSON: less
%% seal/2's 61 bytes.
-define(SUMMARY_MAX, 3072 div 4 * 3 - 61).

%% What passes it still is a sender's address no real one has (a room's
%% nick of a thousand characters, in its private message's chat): no push,
%% where apushd would make one with nothing in it.
sized({push, #{kind := Kind} = Summary}) ->
    Max = case Kind of sealed -> ?SEALED_SIZE; _ -> ?SUMMARY_MAX end,
    case iolist_size(json:encode(Summary)) > Max of
	true -> {drop, <<"the summary is past apushd's limit">>};
	false -> {push, Summary}
    end;
sized(Verdict) ->
    Verdict.

%% Sent quietly: the marker of https://ns.another.im/hints/0 (or XEP-0334's proposed
%% <no-notify/>) on the message itself, outside any encryption.
is_silent(#message{sub_els = Els}) ->
    lists:any(fun(El) -> is_any_el(El, <<"silent">>, ?NS_SILENT) orelse
			     is_el(El, <<"no-notify">>, ?NS_HINTS)
	      end, Els).

call_summary(Account, LServer, #message{from = From, sub_els = Els} = Msg) ->
    [Propose | _] = [El || El <- Els, is_el(El, <<"propose">>, ?NS_JMI)],
    Id = fxml:get_tag_attr_s(<<"id">>, Propose),
    Media = [M || #xmlel{name = <<"description">>} = D <- Propose#xmlel.children,
		  xmlns(D) == ?NS_RTP,
		  M <- [fxml:get_tag_attr_s(<<"media">>, D)], M /= <<>>],
    with(name, capped(contact_name(Account, LServer, From, Msg)),
	 #{v => 2, kind => call, account => Account, chat => key(From),
	   id => case short_id(Id) of undefined -> <<>>; _ -> Id end,
	   media => lists:usort(Media), t => erlang:system_time(millisecond)}).

with(_Key, Value, Map) when Value == <<>>; Value == undefined ->
    Map;
with(Key, Value, Map) ->
    Map#{Key => Value}.

%% A room's private message is its own chat, room@service/nick.
chat(#message{from = From} = Msg) ->
    case is_muc_private(Msg) of
	true -> jid:encode(From);
	false -> key(From)
    end.

%% The user's own name for the contact (their roster), else the name the
%% sender gave (XEP-0172) in the message.
contact_name(Account, LServer, From, Msg) ->
    roster_name(mod_roster:get_roster(user(Account), LServer), From, Msg).

roster_name(Roster, From, Msg) ->
    Bare = jid:tolower(jid:remove_resource(From)),
    case lists:keyfind(Bare, #roster.jid, Roster) of
	#roster{name = Name} when Name /= <<>> ->
	    Name;
	_ ->
	    case xmpp:get_subtag(Msg, #nick{}) of
		#nick{name = Nick} -> Nick;
		false -> undefined
	    end
    end.

%% The room's name in the user's bookmarks (XEP-0402).
bookmark_name(Account, LServer, Room) ->
    case bookmark(Account, LServer, jid:encode(Room)) of
	{name, Name} -> Name;
	none -> undefined
    end.

user(Account) ->
    (jid:decode(Account))#jid.luser.

%% The archive's id for the message: the <stanza-id/> our server (or the
%% room) added.
archive_id(Msg, Account, Chat) ->
    case [Id || #stanza_id{by = By, id = Id} <- xmpp:get_subtags(Msg, #stanza_id{}),
		key(By) == Account orelse key(By) == Chat] of
	[Id | _] -> Id;
	[] -> undefined
    end.

message_key(#message{id = <<>>} = Msg) -> erlang:phash2(Msg);
message_key(#message{from = From, id = Id}) -> {jid:tolower(From), Id}.

%% How many messages from the chat the user was told of since they last
%% read or wrote there. Each message counts once, however many devices it
%% is pushed to. Kept in memory on the account's node.
bump(Account, Chat, MsgKey) ->
    New = case ets_cache:lookup(?COUNTS, {Account, Chat}) of
	      {ok, {N, MsgKey}} -> {N, MsgKey};
	      {ok, {N, _}} -> {N + 1, MsgKey};
	      error -> {1, MsgKey}
	  end,
    ets_cache:update(?COUNTS, {Account, Chat}, {ok, New}, fun() -> ok end),
    element(1, New).

%% The notification apushd gets: the summary sealed to the device's key
%% (nothing without one), and in the clear only the kind it needs to
%% choose the push type, voip for a call, wake for a wake-up, read for a
%% read push, callend for a call-end push, and for a message the chat's
%% collapse tag.
notification(Reg, #{kind := Kind} = Summary) ->
    Sealed = case field(<<"apushEncryptionPublicKey">>, Reg) of
		 undefined -> [];
		 Key -> [text_field(<<"apushEncrypted">>,
				    base64:encode(seal(base64:decode(Key), plain(Summary))))]
	     end,
    Clear = case Kind of
		call -> [text_field(<<"apushKind">>, <<"voip">>)];
		wake -> [text_field(<<"apushKind">>, <<"wake">>)];
		sealed -> [text_field(<<"apushKind">>, <<"wake">>),
			   text_field(<<"apushSealed">>, case Summary of #{any := true} -> <<"any">>; _ -> <<"1">> end)];
		read -> [text_field(<<"apushKind">>, <<"read">>)];
		callend -> [text_field(<<"apushKind">>, <<"callend">>)];
		subscribe -> [];
		message -> [text_field(<<"apushCollapse">>,
				       collapse(maps:get(account, Summary), maps:get(chat, Summary)))]
	    end,
    #xdata{type = submit,
	   fields = [#xdata_field{var = <<"FORM_TYPE">>, type = hidden,
				  values = [<<"urn:xmpp:push:summary">>]} | Sealed ++ Clear]}.

%% At a public App Server, not this server's own apushd: mod_push's
%% stand-in body beside a message's summary, and a call's without a key. A
%% public path that passes no envelope on knows a message from a wake-up,
%% which shows nothing, by it.
stand_in(Service, #xdata{fields = Fields} = Form, #{kind := Kind}) ->
    Sealed = field(<<"apushEncrypted">>, Form) /= undefined,
    case (Kind == message orelse (Kind == call andalso not Sealed)) andalso not is_push_service(Service) of
	true -> Form#xdata{fields = Fields ++ [text_field(<<"last-message-body">>, <<"New message">>)]};
	false -> Form
    end.

%% The chat's collapse tag: the same for the account's chat as long as the
%% node runs, and saying nothing of either.
collapse(Account, Chat) ->
    <<Tag:16/binary, _/binary>> = crypto:mac(hmac, sha256, collapse_secret(),
					     <<Account/binary, 0, Chat/binary>>),
    base64:encode(Tag, #{mode => urlsafe, padding => false}).

collapse_secret() ->
    case persistent_term:get(?SECRET, undefined) of
	undefined ->
	    Secret = collapse_secret(erlang:get_cookie()),
	    persistent_term:put(?SECRET, Secret),
	    Secret;
	Secret ->
	    Secret
    end.

%% The same on every node of a cluster (they share the cookie), so that a
%% chat's pushes made on different nodes collapse; random on a node that
%% is not distributed.
collapse_secret(nocookie) ->
    crypto:strong_rand_bytes(32);
collapse_secret(Cookie) ->
    crypto:mac(hmac, sha256, atom_to_binary(Cookie), <<"apush collapse">>).

%% The publish-options apushd gets: the registration's, less every apush*
%% field but apushTag, the client's label for the account, which apushd's
%% public path signs into the secret and refuses a push without.
public(#xdata{fields = Fields} = Reg) ->
    Reg#xdata{fields = [F || #xdata_field{var = V} = F <- Fields, not is_ours(V)]}.

is_ours(<<"apushTag">>) -> false;
is_ours(<<"apush", _/binary>>) -> true;
is_ours(_) -> false.

seal(PublicKey, Plain) ->
    {EphemeralPublic, EphemeralPrivate} = crypto:generate_key(ecdh, x25519),
    Secret = crypto:compute_key(ecdh, PublicKey, EphemeralPrivate, x25519),
    Prk = crypto:mac(hmac, sha256, <<0:256>>, Secret),
    <<Key:32/binary, _/binary>> = crypto:mac(hmac, sha256, Prk, <<?INFO/binary, 1>>),
    Nonce = crypto:strong_rand_bytes(12),
    {Cipher, Tag} = crypto:crypto_one_time_aead(aes_256_gcm, Key, Nonce, Plain, ?INFO, true),
    <<1, EphemeralPublic/binary, Nonce/binary, Tag/binary, Cipher/binary>>.

%%--------------------------------------------------------------------
%% Small things
%%--------------------------------------------------------------------
field(Var, #xdata{} = X) ->
    case values(Var, X) of
	[V | _] -> V;
	[] -> undefined
    end.

values(Var, #xdata{fields = Fields}) ->
    lists:append([Vs || #xdata_field{var = V, values = Vs} <- Fields, V == Var]).

xmlns(El) ->
    fxml:get_tag_attr_s(<<"xmlns">>, El).

is_el(#xmlel{name = Name} = El, Name, NS) -> xmlns(El) == NS;
is_el(_, _, _) -> false.

is_any_el(El, Name, NSs) -> lists:any(fun(NS) -> is_el(El, Name, NS) end, NSs).
