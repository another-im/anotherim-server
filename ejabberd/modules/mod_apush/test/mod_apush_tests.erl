%%% mod_apush's tests: the rules on their own first, then the whole path on
%%% an ejabberd started in this node (stock mod_push, mod_roster and
%%% mod_pubsub, with mod_apush hooked in), each push caught where apushd
%%% would get it.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_apush_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("mod_roster.hrl").
-include("mod_muc_room.hrl").
-export([log/2]).    % the logger calls it (whole/1)

-define(CRASHES, apush_tests_crashes).
-define(HOST, <<"example.com">>).
-define(NOGRACE, <<"nograce.example">>).
-define(THROTTLE, <<"throttle.example">>).
-define(T_PHONE, <<"ann@throttle.example/phone">>).
-define(PUSH, <<"push.example.com">>).
-define(THEIRS, <<"push.elsewhere.example">>).   % another client's own App Server
-define(ANN, <<"ann@example.com">>).
-define(PHONE, <<"ann@example.com/phone">>).
-define(LAPTOP, <<"ann@example.com/laptop">>).
-define(CAROL, <<"carol@example.com/x">>).
-define(BOB, <<"bob@example.com/home">>).
-define(ROOM, <<"room@conference.example.com">>).
-define(ROOM_CAROL, <<"room@conference.example.com/carol">>).
-define(NOW, 1700000000).
%% The notification hints (https://ns.another.im/hints/0) and their old
%% names, read for one release (remove these and their cases then).
-define(HINTS, <<"https://ns.another.im/hints/0">>).
-define(SEALED, <<"https://ns.another.im/hints/0#sealed-signals">>).

%%--------------------------------------------------------------------
%% Building stanzas
%%--------------------------------------------------------------------
j(S) -> jid:decode(S).

el(Name, NS, Attrs, Children) ->
    #xmlel{name = Name, attrs = [{<<"xmlns">>, NS} | Attrs], children = Children}.

msg(From, Body) -> msg(From, ?PHONE, chat, Body, []).

msg(From, To, Type, Body, Els) ->
    #message{id = <<"m-", (integer_to_binary(erlang:unique_integer([positive])))/binary>>,
	     type = Type, from = j(From), to = j(To),
	     body = [#text{data = Body} || Body /= <<>>], sub_els = Els}.

groupchat(Nick, Body, Els) ->
    msg(<<?ROOM/binary, "/", Nick/binary>>, ?PHONE, groupchat, Body, Els).

omemo(WithPayload) ->
    el(<<"encrypted">>, <<"eu.siacs.conversations.axolotl">>, [],
       [el(<<"header">>, <<"eu.siacs.conversations.axolotl">>, [], [])] ++
	   [el(<<"payload">>, <<"eu.siacs.conversations.axolotl">>, [], [{xmlcdata, <<"x">>}]) || WithPayload]).

%% An OMEMO 2 envelope (XEP-0384 0.9, urn:xmpp:omemo:2), its payload holding
%% a XEP-0420 <content/> the server cannot read.
omemo2(WithPayload) ->
    el(<<"encrypted">>, <<"urn:xmpp:omemo:2">>, [],
       [el(<<"header">>, <<"urn:xmpp:omemo:2">>, [{<<"sid">>, <<"1156">>}], [])] ++
	   [el(<<"payload">>, <<"urn:xmpp:omemo:2">>, [], [{xmlcdata, <<"x">>}]) || WithPayload]).

eme2() -> el(<<"encryption">>, <<"urn:xmpp:eme:0">>, [{<<"namespace">>, <<"urn:xmpp:omemo:2">>}], []).
store() -> el(<<"store">>, <<"urn:xmpp:hints">>, [], []).
origin_id() -> el(<<"origin-id">>, <<"urn:xmpp:sid:0">>, [{<<"id">>, <<"o1">>}], []).

%% A message under OMEMO 2 as the clients send one (Kaidan 0.16's in the
%% interop runs, libtacky's): XEP-0384's fallback <body/> beside the
%% envelope, Kaidan's with XEP-0428's <fallback/> for urn:xmpp:omemo:2.
omemo2_message(From, To) ->
    msg(From, To, chat, <<"This message is encrypted with OMEMO 2 but could not be decrypted">>,
	[origin_id(), eme2(), omemo2(true),
	 el(<<"fallback">>, <<"urn:xmpp:fallback:0">>, [{<<"for">>, <<"urn:xmpp:omemo:2">>}],
	    [el(<<"body">>, <<"urn:xmpp:fallback:0">>, [], [])])]).

%% A signal sealed in an OMEMO 2 envelope, no body beside it: libtacky's
%% receipt, marker or reaction (the origin-id, the XEP-0380 marker and
%% the <store/> hint beside it), Kaidan's receipt or chat state (a
%% <store/> or nothing).
sealed_signal(From, To) ->
    msg(From, To, chat, <<>>, [origin_id(), omemo2(true), eme2(), store()]).

propose(From) ->
    msg(From, ?PHONE, chat, <<>>,
	[el(<<"propose">>, <<"urn:xmpp:jingle-message:0">>, [{<<"id">>, <<"call-1">>}],
	    [el(<<"description">>, <<"urn:xmpp:jingle:apps:rtp:1">>, [{<<"media">>, M}], [])
	     || M <- [<<"video">>, <<"audio">>, <<"audio">>]])]).

muc_user() -> el(<<"x">>, <<"http://jabber.org/protocol/muc#user">>, [], []).

%% A XEP-0513 mention: Attrs as {Name, Value}, Modifiers the child names.
mention(Attrs) -> mention(Attrs, []).
mention(Attrs, Modifiers) ->
    el(<<"mention">>, <<"urn:xmpp:mentions:0">>, Attrs,
       [#xmlel{name = M, attrs = [], children = []} || M <- Modifiers]).

channel() -> mention([{<<"mentions">>, <<"urn:xmpp:mentions:0#channel">>}]).

reference(Uri) -> reference(Uri, <<"mention">>).
reference(Uri, Type) ->
    el(<<"reference">>, <<"urn:xmpp:reference:0">>, [{<<"type">>, Type}, {<<"uri">>, Uri}], []).

%% A carbon of Inner, as the user's own server wraps it.
carbon(Dir, #message{} = Inner) ->
    Wrapped = xmpp:encode(Inner, ?NS_CLIENT),
    #message{type = chat, from = j(?ANN), to = j(?PHONE), meta = #{carbon_copy => true},
	     sub_els = [el(Dir, <<"urn:xmpp:carbons:2">>, [],
			   [el(<<"forwarded">>, <<"urn:xmpp:forward:0">>, [], [Wrapped])])]}.

%% A MucSub event wrapping Inner, as mod_muc routes it (records, not XML).
mucsub(#message{} = Inner) ->
    #message{type = normal, from = j(?ROOM), to = j(?PHONE),
	     sub_els = [#ps_event{items = #ps_items{node = <<"urn:xmpp:mucsub:nodes:messages">>,
						    items = [#ps_item{id = <<"1">>, sub_els = [Inner]}]}}]}.

%% What another server's room, or a component's (MUX), sends a member with
%% no session there, as it arrives: XML, decoded as ejabberd decodes a
%% stanza it receives (the item's payload stays XML). Inner is the room's
%% message, Extra more children of the wrapper (a push hint).
-define(MUX_ROOM, <<"proj@mux.elsewhere.example">>).
xml_mucsub(#message{} = Inner, Extra) ->
    xml_mucsub(<<"urn:xmpp:mucsub:nodes:messages">>, Inner, Extra).
xml_mucsub(Node, #message{} = Inner, Extra) ->
    arrived(?MUX_ROOM, [ps_event(Node, [xmpp:encode(Inner, ?NS_CLIENT)]) | Extra]).

ps_event(Node, Payload) ->
    el(<<"event">>, <<"http://jabber.org/protocol/pubsub#event">>, [],
       [el(<<"items">>, <<"http://jabber.org/protocol/pubsub#event">>, [{<<"node">>, Node}],
	   [#xmlel{name = <<"item">>, attrs = [{<<"id">>, <<"s1">>}], children = Payload} || Payload /= none])]).

%% XEP-0452's notification of Inner, a message that mentions the member.
mmn(#message{} = Inner, Extra) ->
    mmn(?MUX_ROOM, Inner, Extra).
mmn(Room, #message{} = Inner, Extra) ->
    mmn_el(Room, xmpp:encode(Inner, ?NS_CLIENT), Extra).
mmn_el(Room, #xmlel{} = Inner, Extra) ->
    arrived(Room, [el(<<"mentions">>, <<"urn:xmpp:mmn:0">>, [],
		       [el(<<"forwarded">>, <<"urn:xmpp:forward:0">>, [],
			   [el(<<"delay">>, <<"urn:xmpp:delay">>, [{<<"stamp">>, <<"2026-11-21T10:00:00Z">>}], []),
			    Inner])])
		    | Extra]).

arrived(Room, Children) ->
    xmpp:decode(#xmlel{name = <<"message">>,
		       attrs = [{<<"xmlns">>, ?NS_CLIENT}, {<<"from">>, Room}, {<<"to">>, ?PHONE}, {<<"id">>, <<"w1">>}],
		       children = Children}, ?NS_CLIENT, [ignore_els]).

%% The room's message inside: from an occupant of Room, to the room.
in_room_msg(Room, Nick, Body, Els) ->
    msg(<<Room/binary, "/", Nick/binary>>, Room, groupchat, Body, Els).

own_copy() -> own_copy(?HINTS).
own_copy(NS) -> el(<<"no-push">>, NS, [{<<"kind">>, <<"own">>}], []).

form(Fields) ->
    #xdata{type = submit, fields = [#xdata_field{var = V, values = Vs} || {V, Vs} <- Fields]}.

%% A registration as mod_apush stores it for ann's phone.
reg(Fields) -> reg(?PHONE, Fields).
reg(From, Fields) ->
    {ok, #push_enable{xdata = X}} =
	mod_apush:bind(#push_enable{jid = j(?PUSH), node = <<"tok">>, xdata = form(Fields)}, j(From)),
    X.

keypair() ->
    crypto:generate_key(ecdh, x25519).

key_field(Pub) -> {<<"apushEncryptionPublicKey">>, [base64:encode(Pub)]}.

%% The device's side: open an envelope.
open(B64, Priv) ->
    <<1, Eph:32/binary, Nonce:12/binary, Tag:16/binary, Cipher/binary>> = base64:decode(B64),
    Secret = crypto:compute_key(ecdh, Eph, Priv, x25519),
    Prk = crypto:mac(hmac, sha256, <<0:256>>, Secret),
    <<Key:32/binary, _/binary>> = crypto:mac(hmac, sha256, Prk, <<"apush-v2", 1>>),
    Plain = crypto:crypto_one_time_aead(aes_256_gcm, Key, Nonce, Cipher, <<"apush-v2">>, Tag, false),
    json:decode(Plain).

%% What apushd would read from a push: the notification's fields.
notified(#iq{sub_els = [#pubsub{publish = #ps_publish{items = [#ps_item{sub_els = [N]}]}}]}) ->
    #push_notification{xdata = #xdata{fields = Fields}} = N,
    maps:from_list([{V, Vs} || #xdata_field{var = V, values = Vs} <- Fields]).

options(#iq{sub_els = [#pubsub{publish_options = #xdata{fields = Fields}}]}) ->
    [V || #xdata_field{var = V} <- Fields].

summary(IQ, Priv) ->
    #{<<"apushEncrypted">> := [Sealed]} = notified(IQ),
    open(Sealed, Priv).

%%--------------------------------------------------------------------
%% The rules
%%--------------------------------------------------------------------
%% JIDs need stringprep's NIF, which the xmpp application loads.
rules_test_() ->
    {setup, fun() -> {ok, _} = application:ensure_all_started(xmpp) end,
     [fun bind/0, fun bind_refuses/0, fun pushed_order/0, fun list_limits/0, fun parse/0, fun event/0,
      fun quiet_kinds/0, fun no_push_hint/0, fun filter/0, fun captions/0, fun mentions/0,
      fun nick_in_text/0, fun markup_mentions/0, fun quiet_chats/0, fun notification/0, fun collapse/0, fun small_things/0,
      fun read_rules/0, fun new_namespaces_only/0, fun forged_carbons/0, fun occupant_id_forms/0]}.

%% Both of mod_muc_room's occupant ids, whichever this release computes
%% (the running room's is checked against it in occupant_mentions/0), and
%% the salt as master stores it, base64, or as 26.09 does, raw.
occupant_id_forms() ->
    Salt = <<"0123456789abcdef">>,
    Room = <<"talk@conference.example.com">>,
    ?assertEqual(base64:encode(crypto:hash(sha256, <<Salt/binary, 0, "ann@example.com">>)),
		 mod_apush_muc:occupant_id(true, Room, Salt, <<"ann@example.com">>)),
    ?assertEqual(misc:term_to_base64(crypto:hash(sha256, <<Salt/binary, ":", Room/binary, ":ann@example.com">>)),
		 mod_apush_muc:occupant_id(false, Room, Salt, <<"ann@example.com">>)),
    ?assertEqual(Salt, mod_apush_muc:stored(true, base64:encode(Salt))),
    ?assertEqual(<<"not base64!">>, mod_apush_muc:stored(true, <<"not base64!">>)),
    ?assertEqual(Salt, mod_apush_muc:stored(false, Salt)).

%% A carbon is the account's own server's: one from anyone else is not
%% opened (ejabberd does not drop it), so what it holds pushes nothing.
forged_carbons() ->
    Me = ?ANN,
    Forged = fun(Inner) -> (carbon(<<"received">>, Inner))#message{from = j(<<"evil@evil.example">>)} end,
    ?assertMatch({message, _}, mod_apush:event(carbon(<<"received">>, msg(?BOB, ?LAPTOP, chat, <<"hi">>, [])), Me)),
    ?assertMatch({skip, _}, mod_apush:event(Forged(msg(?BOB, ?LAPTOP, chat, <<"hi">>, [])), Me)),
    ?assertMatch({skip, _}, mod_apush:event(Forged(groupchat(<<"carol">>, <<"Ann!">>, [channel()])), Me)),
    ?assertMatch({skip, _}, mod_apush:event(Forged(mucsub(groupchat(<<"carol">>, <<"hi">>, []))), Me)),
    ?assertMatch({skip, _}, mod_apush:event(Forged(propose(?BOB)), Me)),
    %% nor a stanza with no sender
    NoFrom = (carbon(<<"received">>, msg(?BOB, ?LAPTOP, chat, <<"hi">>, [])))#message{from = undefined},
    ?assertEqual(NoFrom, mod_apush:own_carbon(NoFrom, Me)),
    %% with no ejabberd to ask which services are this server's, no room
    ?assertNot(mod_apush:is_room_sender(j(<<"proj@mux.elsewhere.example">>))),
    %% from another account's bare JID on this server neither
    ?assertMatch({skip, _}, mod_apush:event((carbon(<<"received">>, msg(?BOB, ?LAPTOP, chat, <<"hi">>, [])))#message{from = j(<<"bob@example.com">>)}, Me)).

%% A MUC/Sub wrapper that came as XML (another server's room, MUX's): its
%% room's message is the one pushed, to the wrapper's recipient; one whose
%% message is not the room's is none, nor the sender's own copy (the push
%% hint of kind own on the wrapper, under either name).
room_wrappers_as_xml() ->
    Me = ?ANN,
    Inner = in_room_msg(?MUX_ROOM, <<"carol">>, <<"hi">>, []),
    Enc = xmpp:encode(Inner, ?NS_CLIENT),
    {message, Got} = mod_apush:event(xml_mucsub(Inner, []), Me),
    ?assertMatch(#message{type = groupchat, body = [#text{data = <<"hi">>}]}, Got),
    ?assertEqual(j(?PHONE), Got#message.to),
    ?assertEqual(<<"proj@mux.elsewhere.example/carol">>, jid:encode(Got#message.from)),
    %% the wrapper as mod_muc builds it, as before
    ?assertMatch({message, #message{type = groupchat}}, mod_apush:event(mucsub(groupchat(<<"carol">>, <<"hi">>, [])), Me)),
    %% a subject too; a wrapper with no message, or one another sent, is nothing
    ?assertMatch({message, #message{type = groupchat}},
		 mod_apush:event(xml_mucsub(<<"urn:xmpp:mucsub:nodes:subject">>, Inner, []), Me)),
    ?assertMatch({skip, _}, mod_apush:event(xml_mucsub(in_room_msg(<<"other@mux.elsewhere.example">>, <<"eve">>, <<"hi">>, []), []), Me)),
    ?assertMatch({skip, _}, mod_apush:event(xml_mucsub(msg(?BOB, ?PHONE, chat, <<"hi">>, []), []), Me)),
    ?assertMatch({skip, _}, mod_apush:event(arrived(?MUX_ROOM, [ps_event(<<"urn:xmpp:mucsub:nodes:messages">>, none)]), Me)),
    ?assertMatch({skip, _}, mod_apush:event(arrived(?MUX_ROOM, [ps_event(<<"urn:xmpp:mucsub:nodes:messages">>, [{xmlcdata, <<"x">>}])]), Me)),
    %% a message with no sender, or one that is no message (a bad JID)
    Bare = fun(Attrs) -> #xmlel{name = <<"message">>, attrs = [{<<"xmlns">>, ?NS_CLIENT} | Attrs],
				children = [el(<<"body">>, ?NS_CLIENT, [], [{xmlcdata, <<"hi">>}])]} end,
    ?assertMatch({skip, _}, mod_apush:event(arrived(?MUX_ROOM, [ps_event(<<"urn:xmpp:mucsub:nodes:messages">>,
									    [Bare([{<<"type">>, <<"groupchat">>}])])]), Me)),
    ?assertMatch({skip, _}, mod_apush:event(arrived(?MUX_ROOM, [ps_event(<<"urn:xmpp:mucsub:nodes:messages">>,
									    [Bare([{<<"from">>, <<"@@">>}])])]), Me)),
    %% another node's events (affiliations) push nothing
    ?assertMatch({skip, _}, mod_apush:event(arrived(?MUX_ROOM, [ps_event(<<"urn:xmpp:mucsub:nodes:affiliations">>, [Enc])]), Me)),
    %% the inner message must be a groupchat one
    ?assertMatch({skip, _}, mod_apush:event(xml_mucsub(msg(<<?MUX_ROOM/binary, "/carol">>, ?MUX_ROOM, chat, <<"hi">>, []), []), Me)),
    %% a sender with no node part, one of this server's pubsub services
    %% (whose items any account may write), or an account of this server
    %% (its PEP): no room
    [?assertMatch({skip, _}, mod_apush:event(arrived(Sender, [ps_event(<<"urn:xmpp:mucsub:nodes:messages">>,
								       [xmpp:encode(in_room_msg(Sender, <<"Support">>, <<"hi">>, []), ?NS_CLIENT)])]), Me))
     || Sender <- [<<"mux.elsewhere.example">>, <<"pubsub.example.com">>, <<"x@pubsub.example.com">>, <<"bob@example.com">>]],
    [?assertMatch({skip, _}, mod_apush:event(mmn(Sender, in_room_msg(Sender, <<"Support">>, <<"look">>, []), []), Me))
     || Sender <- [<<"mux.elsewhere.example">>, <<"pubsub.example.com">>, <<"bob@example.com">>]],
    %% from a full JID: no room's wrapper
    ?assertMatch({skip, _}, mod_apush:event(arrived(<<"bob@example.com/home">>,
						     [ps_event(<<"urn:xmpp:mucsub:nodes:messages">>,
							       [xmpp:encode(in_room_msg(<<"bob@example.com">>, <<"x">>, <<"hi">>, []), ?NS_CLIENT)])]), Me)),
    %% the sender's own copy: no push; another hint on
    %% the wrapper is not that, nor the hint inside the room's message
    [begin
	 ?assertMatch({skip, _}, mod_apush:event(xml_mucsub(Inner, [own_copy(NS)]), Me)),
	 ?assertMatch({skip, _}, mod_apush:event(xml_mucsub(Inner, [no_push(NS, <<"own">>)]), Me)),
	 ?assertMatch({skip, _}, mod_apush:event(mmn(in_room_msg(?MUX_ROOM, <<"Ann">>, <<"@Ann">>, []), [own_copy(NS)]), Me)),
	 ?assertMatch({message, _}, mod_apush:event(xml_mucsub(Inner, [no_push(NS, <<"caption">>)]), Me)),
	 ?assertMatch({message, _}, mod_apush:event(xml_mucsub(in_room_msg(?MUX_ROOM, <<"carol">>, <<"hi">>, [own_copy(NS)]), []), Me))
     end || NS <- [?HINTS]],
    %% a room on every message: pushed, no mention
    ?assertEqual(push, mod_apush:filter(reg([]), Got, ?NOW)),
    %% a room this server's mod_muc does not run: no salt asked, no id, not own
    ?assertEqual(undefined, mod_apush:occupant_id(?MUX_ROOM, Got, Me)),
    ?assertNot(mod_apush:is_own(Got#message{sub_els = [#occupant_id{id = <<"x">>}]}, ?MUX_ROOM, Me)).

%% XEP-0452: the room's message forwarded to a mentioned member is a
%% mention, in a mentions-only room too, whatever the room's own ids say;
%% only a groupchat message from an occupant of the sending room is one.
forwarded_mentions() ->
    Me = ?ANN,
    Inner = in_room_msg(?MUX_ROOM, <<"carol">>, <<"look">>, []),
    {message, Got} = mod_apush:event(mmn(Inner, []), Me),
    ?assertMatch(#message{type = groupchat, body = [#text{data = <<"look">>}], meta = #{apush_mention := true}}, Got),
    ?assertEqual(j(?PHONE), Got#message.to),
    Only = reg([{<<"apushMentionsOnly">>, [<<?MUX_ROOM/binary, " Ann">>]}]),
    ?assertEqual(mention, mod_apush:filter(Only, Got, ?NOW)),
    %% prosody-modules' mod_muc_mention_notifications: the message names no namespace
    El = xmpp:encode(Inner, ?NS_CLIENT),
    {message, Bare} = mod_apush:event(mmn_el(?MUX_ROOM, El#xmlel{attrs = lists:keydelete(<<"xmlns">>, 1, El#xmlel.attrs)}, []), Me),
    ?assertMatch(#message{type = groupchat, body = [#text{data = <<"look">>}], meta = #{apush_mention := true}}, Bare),
    ?assertEqual(mention, mod_apush:filter(Only, Bare, ?NOW)),
    %% a room the user neither bookmarked nor listed: a room's message as
    %% any, its mentions found as ever
    ?assertEqual(push, mod_apush:filter(reg([]), Got, ?NOW)),
    {message, Named} = mod_apush:event(mmn(in_room_msg(?MUX_ROOM, <<"carol">>, <<"look">>, [mention([{<<"jid">>, ?ANN}])]), []), Me),
    ?assertEqual(mention, mod_apush:filter(reg([]), Named, ?NOW)),
    %% the plain wrapper of the same message in that room: no mention
    {message, Plain} = mod_apush:event(xml_mucsub(Inner, []), Me),
    ?assertEqual(<<"a mentions-only room, and no mention">>, mod_apush:filter(Only, Plain, ?NOW)),
    %% a muted room stays muted
    ?assertEqual(<<"the chat is muted">>, mod_apush:filter(reg([{<<"apushMuted">>, [?MUX_ROOM]}]), Got, ?NOW)),
    %% an encrypted message: the marker still is the mention
    {message, Sealed} = mod_apush:event(mmn(in_room_msg(?MUX_ROOM, <<"carol">>, <<"x">>, [omemo(true)]), []), Me),
    ?assertEqual(mention, mod_apush:filter(Only, Sealed, ?NOW)),
    %% not the room's, not a groupchat message, not an occupant's, nothing inside
    ?assertMatch({skip, _}, mod_apush:event(mmn(in_room_msg(<<"other@mux.elsewhere.example">>, <<"eve">>, <<"x">>, []), []), Me)),
    ?assertMatch({skip, _}, mod_apush:event(mmn(msg(<<?MUX_ROOM/binary, "/carol">>, ?PHONE, chat, <<"x">>, []), []), Me)),
    ?assertMatch({skip, _}, mod_apush:event(mmn(msg(?MUX_ROOM, ?PHONE, groupchat, <<"x">>, []), []), Me)),
    ?assertMatch({skip, _}, mod_apush:event(arrived(?MUX_ROOM, [el(<<"mentions">>, <<"urn:xmpp:mmn:0">>, [], [])]), Me)),
    ?assertMatch({skip, _}, mod_apush:event(arrived(?MUX_ROOM, [el(<<"mentions">>, <<"urn:example">>, [],
								      [el(<<"forwarded">>, <<"urn:xmpp:forward:0">>, [],
									  [xmpp:encode(Inner, ?NS_CLIENT)])])]), Me)),
    %% from a full JID it is no room's
    ?assertMatch({skip, _}, mod_apush:event(mmn(<<"bob@example.com/home">>, in_room_msg(<<"bob@example.com">>, <<"x">>, <<"x">>, []), []), Me)),
    %% an error is none
    ?assertMatch({skip, _}, mod_apush:event((mmn(Inner, []))#message{type = error}, Me)).

%% Our namespaces are https://ns.another.im/... (libtacky 1.3 on) and only
%% those: libtacky 1.2.x's urn:tacky:... names are not read, nor the hints'
%% first ones, silent/0 and push-hint/0 (read up to 202612.1). Nor is libtacky's own
%% poll/0 (urn:fluux:poll:0 since libtacky 1.2.0), dropped on 2026-12-12:
%% its <vote/> is a message again and its close by correction is quiet as
%% any correction.
new_namespaces_only() ->
    Me = ?ANN,
    E = fun(Body, Els) -> element(1, mod_apush:event(msg(?BOB, ?PHONE, chat, Body, Els), Me)) end,
    ?assertEqual(skip, E(<<"x">>, [el(<<"no-push">>, ?HINTS, [{<<"kind">>, <<"vote">>}], [])])),
    ?assert(mod_apush:is_no_push(msg(?BOB, ?PHONE, chat, <<"x">>, [el(<<"no-push">>, ?HINTS, [], [])]))),
    ?assert(mod_apush:is_silent(msg(?BOB, ?PHONE, chat, <<"x">>, [el(<<"silent">>, ?HINTS, [], [])]))),
    %% the retired names are not it
    [begin
	 ?assertEqual(message, E(<<"x">>, [el(<<"no-push">>, Old, [{<<"kind">>, <<"vote">>}], [])])),
	 ?assertNot(mod_apush:is_no_push(msg(?BOB, ?PHONE, chat, <<"x">>, [el(<<"no-push">>, Old, [], [])]))),
	 ?assertNot(mod_apush:is_silent(msg(?BOB, ?PHONE, chat, <<"x">>, [el(<<"silent">>, Old, [], [])])))
     end || Old <- [<<"https://ns.another.im/push-hint/0">>, <<"https://ns.another.im/silent/0">>,
		    <<"urn:tacky:push-hint:0">>, <<"urn:tacky:silent:0">>]],
    %% poll/0, dropped
    Poll = <<"https://ns.another.im/poll/0">>,
    ?assertEqual(message, E(<<"voted">>, [el(<<"vote">>, Poll, [{<<"poll">>, <<"P">>}], [])])),
    ?assertEqual(skip, E(<<"Lunch? (closed)">>, [replace(<<"P">>), el(<<"poll">>, Poll, [], [])])),
    %% nor a near miss
    ?assertNot(mod_apush:is_silent(msg(?BOB, ?PHONE, chat, <<"x">>, [el(<<"silent">>, <<"https://ns.another.im/silent">>, [], [])]))).

%% Who takes a read push, and what it says: apushRead "1" (or "true") on
%% an apush registration that is not PushKit's; the summary the chat and
%% the account, nothing else; in the clear its kind, and no collapse tag.
%% The messages pushed for a chat, in order (ML1, ML2): which a read
%% position or a marker names, and whether that one is behind the newest.
pushed_order() ->
    L = lists:foldl(fun mod_apush:pushed_add/2, [],
		    [{<<"r-1">>, <<"m-1">>, 10}, {<<"r-2">>, <<"m-2">>, 20}, {undefined, <<"m-3">>, 30}]),
    ?assertEqual({stale, 10}, mod_apush:position({sid, <<"r-1">>}, L)),
    ?assertEqual({stale, 20}, mod_apush:position({marker, <<"m-2">>}, L)),
    ?assertEqual({stale, 20}, mod_apush:position({marker, <<"r-2">>}, L)),
    ?assertEqual(read, mod_apush:position({marker, <<"m-3">>}, L)),
    ?assertEqual(read, mod_apush:position({sid, <<"unknown">>}, L)),
    ?assertEqual(read, mod_apush:position({marker, <<"unknown">>}, L)),
    %% ejabberd's own ids are numbers: compared as numbers
    N = lists:foldl(fun mod_apush:pushed_add/2, [], [{<<"100">>, <<"m-1">>, 10}, {<<"200">>, <<"m-2">>, 20}]),
    ?assertEqual({stale, undefined}, mod_apush:position({sid, <<"50">>}, N)),
    ?assertEqual({stale, 10}, mod_apush:position({sid, <<"150">>}, N)),
    ?assertEqual(read, mod_apush:position({sid, <<"200">>}, N)),
    ?assertEqual(read, mod_apush:position({sid, <<"300">>}, N)),
    ?assertEqual(read, mod_apush:position({sid, <<"1">>}, [])),
    %% an id a sender uses again names its newest message
    Same = [{<<"a-1">>, <<"m">>, 10}, {<<"a-2">>, <<"m">>, 20}],
    ?assertEqual(read, mod_apush:position({marker, <<"m">>}, Same)),
    ?assertEqual({stale, 20}, mod_apush:position({marker, <<"m">>}, Same ++ [{<<"a-3">>, <<"n">>, 30}])),
    %% at most 16 remembered
    Long = lists:foldl(fun(I, A) -> mod_apush:pushed_add({integer_to_binary(I), undefined, I}, A) end, [], lists:seq(1, 100)),
    ?assertEqual(16, length(Long)),
    %% the value an older module kept: one archive id
    ?assertEqual([{<<"9">>, undefined, undefined}], mod_apush:pushed_list({ok, <<"9">>})),
    ?assertEqual([], mod_apush:pushed_list(error)),
    %% a marker naming no id reads the chat, as before
    Marker = msg(?LAPTOP, ?BOB, chat, <<>>, [el(<<"displayed">>, <<"urn:xmpp:chat-markers:0">>, [], [])]),
    ?assertEqual([<<"bob@example.com">>], mod_apush:read_or_written(Marker)),
    ?assertEqual([{<<"bob@example.com">>, {marker, <<"x">>}}],
		 mod_apush:read_or_written(msg(?LAPTOP, ?BOB, chat, <<>>,
					       [el(<<"displayed">>, <<"urn:xmpp:chat-markers:0">>, [{<<"id">>, <<"x">>}], [])]))),
    %% a name that is no UTF-8 is left out; none stays none
    ?assertEqual(undefined, mod_apush:capped(<<255, 254>>)),
    ?assertEqual(undefined, mod_apush:capped(undefined)).

read_rules() ->
    {Pub, Priv} = keypair(),
    Reads = reg([key_field(Pub), {<<"apushRead">>, [<<"1">>]}]),
    ?assert(mod_apush:wants_read(Reads)),
    ?assert(mod_apush:wants_read(reg([key_field(Pub), {<<"apushRead">>, [<<"true">>]}]))),
    ?assertNot(mod_apush:wants_read(reg([key_field(Pub)]))),
    ?assertNot(mod_apush:wants_read(reg([key_field(Pub), {<<"apushRead">>, [<<"0">>]}]))),
    ?assertNot(mod_apush:wants_read(reg([key_field(Pub), {<<"apushRead">>, [<<"1">>]}, {<<"apushCalls">>, [<<"only">>]}]))),
    ?assert(mod_apush:wants_read(reg([key_field(Pub), {<<"apushRead">>, [<<"1">>]}, {<<"apushCalls">>, [<<"also">>]}]))),
    %% another client's registration (no apush field) never
    ?assertNot(mod_apush:wants_read(form([{<<"apushRead">>, [<<"1">>]}]))),
    T = ?NOW * 1000,
    ?assertEqual({drop, <<"the registration names no account">>}, mod_apush:read_verdict(undefined, Reads, {<<"c@x">>, T})),
    ?assertMatch({drop, _}, mod_apush:read_verdict(?ANN, reg([key_field(Pub)]), {<<"c@x">>, T})),
    {push, Summary} = mod_apush:read_verdict(?ANN, Reads, {<<"carol@example.com">>, T}),
    ?assertEqual(#{v => 2, kind => read, account => ?ANN, chat => <<"carol@example.com">>, t => T}, Summary),
    N = mod_apush:notification(Reads, Summary),
    [Env] = mod_apush:values(<<"apushEncrypted">>, N),
    ?assertEqual(#{<<"v">> => 2, <<"kind">> => <<"read">>, <<"account">> => ?ANN,
		   <<"chat">> => <<"carol@example.com">>, <<"t">> => T}, open(Env, Priv)),
    ?assertEqual([<<"read">>], mod_apush:values(<<"apushKind">>, N)),
    ?assertEqual([], mod_apush:values(<<"apushCollapse">>, N)),
    %% apushd never sees apushRead
    ?assertNot(lists:member(<<"apushRead">>, [V || #xdata_field{var = V} <- (mod_apush:public(Reads))#xdata.fields])),
    ?assertEqual(false, mod_apush:read_push_on(<<"not-a-host.example">>)),
    %% a session with no JID is not marked
    ?assertEqual(#{}, mod_apush:mark_away(#{})),
    ?assertEqual(#{}, mod_apush:answered(#{})).

bind() ->
    {Pub, _} = keypair(),
    X = reg([{<<"FORM_TYPE">>, [<<"http://jabber.org/protocol/pubsub#publish-options">>]},
	     {<<"pushModule">>, [<<"anotherimIOS">>]}, key_field(Pub),
	     %% what the client says about who it is, ignored
	     {<<"apushAccount">>, [<<"eve@example.com">>]}, {<<"apushResource">>, [<<"x">>]},
	     {<<"apushMuted">>, [<<"Bob@Example.COM">>, <<"carol@example.com 99">>, <<"bad@">>]},
	     {<<"apushMentionsOnly">>, [<<"Room@Conference.example.com Ann">>]}]),
    ?assertEqual(?ANN, mod_apush:field(<<"apushAccount">>, X)),
    ?assertEqual(<<"phone">>, mod_apush:field(<<"apushResource">>, X)),
    ?assertEqual([<<"bob@example.com">>, <<"carol@example.com 99">>], mod_apush:values(<<"apushMuted">>, X)),
    ?assertEqual([<<"room@conference.example.com Ann">>], mod_apush:values(<<"apushMentionsOnly">>, X)),
    ?assertEqual(<<"anotherimIOS">>, mod_apush:field(<<"pushModule">>, X)),
    %% one account field, the server's
    ?assertEqual([?ANN], mod_apush:values(<<"apushAccount">>, X)),
    %% what makes a registration apush: a field only an apush client sets
    [?assert(mod_apush:is_apush(form([F]))) || F <- [key_field(Pub), {<<"apushCalls">>, [<<"also">>]},
						     {<<"apushMuted">>, []}, {<<"apushMentionsOnly">>, []}]],
    [?assertNot(mod_apush:is_apush(F)) || F <- [undefined, form([]), form([{<<"secret">>, [<<"s">>]}]),
						form([{<<"pushModule">>, [<<"monalProdiOS">>]}]),
						form([{<<"apushAccount">>, [?ANN]}, {<<"apushResource">>, [<<"r">>]}])]].

bind_refuses() ->
    Bind = fun(Fields) -> mod_apush:bind(#push_enable{jid = j(?PUSH), node = <<"t">>, xdata = form(Fields)}, j(?PHONE)) end,
    ?assertMatch({error, _}, Bind([{<<"apushEncryptionPublicKey">>, [<<"not base64!">>]}])),
    ?assertMatch({error, _}, Bind([{<<"apushEncryptionPublicKey">>, [base64:encode(<<1, 2, 3>>)]}])),
    ?assertMatch({error, _}, Bind([{<<"apushCalls">>, [<<"sometimes">>]}])),
    ?assertMatch({ok, _}, Bind([{<<"apushCalls">>, [<<"only">>]}])),
    ?assertMatch({ok, _}, Bind([{<<"apushCalls">>, [<<"also">>]}])).

list_limits() ->
    Many = [<<"u", (integer_to_binary(N))/binary, "@example.com">> || N <- lists:seq(1, 1100)],
    ?assertEqual(1000, length(mod_apush:values(<<"apushMuted">>, reg([{<<"apushMuted">>, Many}])))),
    Long = <<(binary:copy(<<"a">>, 3100))/binary, "@example.com">>,
    ?assertEqual([], mod_apush:values(<<"apushMuted">>, reg([{<<"apushMuted">>, [Long]}]))),
    %% 128 KiB per list: about 140 values of 920 bytes fit, not 160
    Big = [<<(binary:copy(<<"b">>, 900))/binary, (integer_to_binary(N))/binary, "@example.com">> || N <- lists:seq(1, 160)],
    Kept = mod_apush:values(<<"apushMuted">>, reg([{<<"apushMuted">>, Big}])),
    ?assert(length(Kept) < 160 andalso length(Kept) > 130),
    %% a list with nothing valid is not kept
    X = reg([{<<"apushMuted">>, [<<"@">>]}]),
    ?assertEqual(false, lists:keymember(<<"apushMuted">>, #xdata_field.var, X#xdata.fields)).

parse() ->
    ?assertEqual({ok, <<"bob@example.com">>}, mod_apush:parse_muted(<<"Bob@Example.com">>)),
    ?assertEqual({ok, <<"example.com">>}, mod_apush:parse_muted(<<"example.com">>)),
    ?assertEqual({ok, <<"x@xn--mnchen-3ya.de">>}, mod_apush:parse_muted(<<"x@münchen.de"/utf8>>)),
    ?assertEqual({ok, <<"bob@example.com 42">>}, mod_apush:parse_muted(<<"bob@example.com 42">>)),
    [?assertEqual(error, mod_apush:parse_muted(V))
     || V <- [<<"bob@example.com/res">>, <<"@example.com">>, <<"bob@">>, <<"bob@example.com soon">>,
	      <<"bob@example.com ">>, <<"bob@example.com 123456789012345678901">>, <<"a b c">>]],
    ?assertEqual({ok, <<"room@c.example.com Ann Smith">>}, mod_apush:parse_mentions(<<"room@c.example.com Ann Smith">>)),
    [?assertEqual(error, mod_apush:parse_mentions(V))
     || V <- [<<"room@c.example.com">>, <<"room@c.example.com ">>, <<"room@c/x Ann">>,
	      <<"room@c.example.com ", 16#7F/utf8>>]].

event() ->
    Me = ?ANN,
    ?assertMatch({message, _}, mod_apush:event(msg(?BOB, <<"hi">>), Me)),
    ?assertMatch({message, _}, mod_apush:event(msg(?BOB, ?PHONE, chat, <<>>, [omemo(true)]), Me)),
    ?assertMatch({skip, _}, mod_apush:event(msg(?BOB, ?PHONE, chat, <<>>, [omemo(false)]), Me)),
    %% OMEMO 2: a message carries XEP-0384's fallback body; a payload with
    %% no body beside it is a sealed signal (https://ns.another.im/hints/0#sealed-signals)
    ?assertMatch({message, _}, mod_apush:event(omemo2_message(?BOB, ?PHONE), Me)),
    ?assertMatch({skip, _}, mod_apush:event(sealed_signal(?BOB, ?PHONE), Me)),
    ?assertMatch({skip, _}, mod_apush:event(msg(?BOB, ?PHONE, chat, <<>>, [store(), omemo2(true)]), Me)),
    ?assertMatch({skip, _}, mod_apush:event(msg(?BOB, ?PHONE, chat, <<>>, [omemo2(true)]), Me)),
    ?assertMatch({skip, _}, mod_apush:event(msg(?BOB, ?PHONE, chat, <<>>, [omemo2(false), eme2()]), Me)),
    ?assertMatch({skip, _}, mod_apush:event(msg(?BOB, <<>>), Me)),
    ?assertMatch({call, _}, mod_apush:event(propose(?BOB), Me)),
    ?assertMatch({call, _}, mod_apush:event(carbon(<<"received">>, propose(?BOB)), Me)),
    %% a Matrix call's invite is no call here: a message by its body, or nothing
    MxCall = fun(Body) -> msg(<<"bob%example.org@matrix.example.com">>, ?PHONE, chat, Body,
			      [el(<<"event">>, <<"https://ns.another.im/megolm/0">>, [{<<"type">>, <<"m.call.invite">>}], [])]) end,
    ?assertMatch({message, _}, mod_apush:event(MxCall(<<"Call">>), Me)),
    ?assertMatch({skip, _}, mod_apush:event(MxCall(<<>>), Me)),
    ?assertMatch({skip, _}, mod_apush:event((msg(?BOB, <<"x">>))#message{type = error}, Me)),
    %% what the account sent: from another of its devices, a sent carbon
    ?assertMatch({skip, _}, mod_apush:event(msg(?LAPTOP, <<"note to self">>), Me)),
    ?assertMatch({skip, _}, mod_apush:event(carbon(<<"sent">>, msg(?LAPTOP, ?BOB, chat, <<"hi">>, [])), Me)),
    ?assertMatch({message, #message{from = #jid{luser = <<"bob">>}}},
		 mod_apush:event(carbon(<<"received">>, msg(?BOB, ?LAPTOP, chat, <<"hi">>, [])), Me)),
    ?assertMatch({message, #message{type = groupchat}}, mod_apush:event(mucsub(groupchat(<<"carol">>, <<"hi">>, [])), Me)),
    ?assertMatch({message, #message{type = normal}}, mod_apush:event((msg(?BOB, <<"hi">>))#message{type = normal}, Me)),
    ?assertMatch({wake, none}, mod_apush:event(none, Me)),
    ?assertMatch({skip, _}, mod_apush:event(#presence{}, Me)).

%% Album announcements, sources and captions (XEP-0447 in the desktop's
%% form), poll votes and results, live-location moves.
sfs_share(Id) ->
    el(<<"file-sharing">>, <<"urn:xmpp:sfs:0">>, [{<<"id">>, Id}],
       [el(<<"file">>, <<"urn:xmpp:file:metadata:0">>, [], [])]).
attach_to(Id) -> el(<<"attach-to">>, <<"urn:xmpp:message-attaching:1">>, [{<<"id">>, Id}], []).
sources(Id) -> el(<<"sources">>, <<"urn:xmpp:sfs:0">>, [{<<"id">>, Id}], []).
sfs_fallback() ->
    el(<<"fallback">>, <<"urn:xmpp:fallback:0">>, [{<<"for">>, <<"urn:xmpp:sfs:0">>}],
       [#xmlel{name = <<"body">>, attrs = [], children = []}]).
oob(Url) -> el(<<"x">>, <<"jabber:x:oob">>, [], [#xmlel{name = <<"url">>, attrs = [], children = [{xmlcdata, Url}]}]).
replace(Id) -> el(<<"replace">>, <<"urn:xmpp:message-correct:0">>, [{<<"id">>, Id}], []).
%% A poll as Fluux and libtacky send it (urn:fluux:poll:0); its votes are
%% XEP-0444 reactions.
poll() ->
    el(<<"poll">>, <<"urn:fluux:poll:0">>, [{<<"id">>, <<"P">>}],
       [#xmlel{name = <<"title">>, attrs = [], children = [{xmlcdata, <<"Lunch?">>}]}]).
geoloc() -> el(<<"geoloc">>, <<"http://jabber.org/protocol/geoloc">>, [], []).
live(Attrs) -> el(<<"live">>, <<"https://ns.another.im/live-location/0">>, Attrs, []).
no_push(Kind) -> no_push(?HINTS, Kind).
no_push(NS, Kind) -> el(<<"no-push">>, NS, [{<<"kind">>, Kind}], []).
reply(To) -> el(<<"reply">>, <<"urn:xmpp:reply:0">>, [{<<"to">>, To}, {<<"id">>, <<"r1">>}], []).
retract(NS) -> el(<<"retract">>, NS, [{<<"id">>, <<"X">>}], []).
fallback_for(NS) -> el(<<"fallback">>, <<"urn:xmpp:fallback:0">>, [{<<"for">>, NS}], []).
reactions() ->
    el(<<"reactions">>, <<"urn:xmpp:reactions:0">>, [{<<"id">>, <<"X">>}],
       [#xmlel{name = <<"reaction">>, attrs = [], children = [{xmlcdata, <<"\360\237\221\215"/utf8>>}]}]).

%% The sender's no-push hint, any kind, in the clear or beside OMEMO: no
%% push, but a reply to the account still is one, and a room's message
%% goes on to the filter (a mention, a reply to our nick).
no_push_hint() ->
    no_push_hint(?HINTS).

no_push_hint(NS) ->
    Me = ?ANN,
    E = fun(Body, Els) -> element(1, mod_apush:event(msg(?BOB, ?PHONE, chat, Body, Els), Me)) end,
    ?assertEqual(skip, E(<<>>, [omemo(true), no_push(NS, <<"vote">>)])),
    ?assertEqual(skip, E(<<"x">>, [no_push(NS, <<"anything">>)])),
    ?assertEqual(skip, E(<<"x">>, [el(<<"no-push">>, NS, [], [])])),
    ?assertEqual(skip, E(<<"x">>, [no_push(NS, <<"caption">>), reply(<<"carol@example.com">>)])),
    ?assertEqual(message, E(<<"x">>, [no_push(NS, <<"caption">>), reply(?ANN)])),
    ?assertEqual(message, E(<<"x">>, [no_push(NS, <<"caption">>), reply(?LAPTOP)])),
    ?assertEqual(message, E(<<"x">>, [el(<<"no-push">>, <<"urn:example">>, [], [])])),
    ?assertMatch({message, _}, mod_apush:event(groupchat(<<"carol">>, <<>>, [omemo(true), no_push(NS, <<"vote">>)]), Me)),
    ?assertMatch({message, _}, mod_apush:event(msg(?ROOM_CAROL, ?PHONE, chat, <<"x">>, [muc_user(), no_push(NS, <<"vote">>)]), Me)),
    %% the filter: a room's hinted message only as a mention or a reply to us
    Hint = no_push(NS, <<"caption">>),
    F = fun(Reg, M) -> mod_apush:filter(Reg, M, ?NOW) end,
    Rooms = reg([{<<"apushMentionsOnly">>, [<<?ROOM/binary, " Ann">>]}]),
    ?assertNotEqual(push, F(reg([]), groupchat(<<"carol">>, <<"x">>, [Hint]))),
    ?assertEqual(mention, F(reg([]), groupchat(<<"carol">>, <<"x">>, [Hint, reference(<<"xmpp:", ?ANN/binary>>)]))),
    ?assertNotEqual(push, F(Rooms, groupchat(<<"carol">>, <<"Ann, look">>, [Hint]))),
    Legacy = reg([{<<"apushMentionsOnly">>, [<<?ROOM/binary, " Ann">>]}, {<<"apushNickMentions">>, [<<"1">>]}]),
    ?assertEqual(mention, F(Legacy, groupchat(<<"carol">>, <<"Ann, look">>, [Hint]))),
    ?assertEqual(mention, F(reg([]), groupchat(<<"carol">>, <<"x">>, [Hint, reply(?ANN)]))),
    ?assertNotEqual(push, F(reg([]), groupchat(<<"carol">>, <<"x">>, [Hint, reply(<<?ROOM/binary, "/Ann">>)]))),
    %% a private message of the mentions-only room, replying to our nick there
    Pm = fun(Els) -> msg(?ROOM_CAROL, ?PHONE, chat, <<"x">>, [muc_user(), Hint | Els]) end,
    ?assertEqual(push, F(Rooms, Pm([reply(<<?ROOM/binary, "/Ann">>)]))),
    ?assertNotEqual(push, F(Rooms, Pm([reply(<<?ROOM/binary, "/Bob">>)]))),
    ?assertNotEqual(push, F(Rooms, Pm([]))),
    %% a caption replying to us
    ?assertEqual(push, F(reg([]), msg(?BOB, ?PHONE, chat, <<"x">>, [attach_to(<<"A">>), sfs_fallback(), reply(?ANN)]))),
    %% a bad reply is none
    ?assertEqual([], mod_apush:reply_to(msg(?BOB, ?PHONE, chat, <<"x">>, [reply(<<"@@">>)]))),
    ?assertNotEqual(push, F(reg([]), msg(?BOB, ?PHONE, chat, <<"x">>, [Hint]))).

quiet_kinds() ->
    Me = ?ANN,
    E = fun(Body, Els) -> element(1, mod_apush:event(msg(?BOB, ?PHONE, chat, Body, Els), Me)) end,
    Url = <<"https://up.example.com/a.jpg">>,
    %% an album: the body-less announcement is its push, the sources are not
    ?assertEqual(message, E(<<>>, [sfs_share(<<"F1">>), sfs_share(<<"F2">>)])),
    ?assertEqual(skip, E(Url, [oob(Url), attach_to(<<"A">>), sources(<<"F1">>)])),
    ?assertEqual(skip, E(Url, [oob(Url), attach_to(<<"A">>), sources(<<"F1">>), sfs_fallback()])),
    %% late sources in a room, as a MucSub event
    ?assertMatch({skip, _}, mod_apush:event(mucsub(groupchat(<<"carol">>, Url, [attach_to(<<"A">>), sources(<<"F1">>)])), Me)),
    %% only both together: a single file with inline sources, a sources without attach-to
    ?assertEqual(message, E(Url, [oob(Url), sfs_share(<<"F">>), sfs_fallback()])),
    ?assertEqual(message, E(Url, [sources(<<"F1">>)])),
    %% a poll is pushed, a vote (a reaction) not
    ?assertEqual(message, E(<<"Lunch?">>, [poll()])),
    ?assertEqual(skip, E(<<>>, [reactions()])),
    %% a live location: the first message pushed, its moves and its stop not
    Until = {<<"until">>, <<"2026-10-26T18:00:00Z">>},
    ?assertEqual(message, E(<<"geo:1,2">>, [geoloc(), live([Until])])),
    ?assertEqual(skip, E(<<"geo:1.1,2">>, [replace(<<"L">>), geoloc(), live([Until])])),
    ?assertEqual(skip, E(<<"geo:1.1,2">>, [replace(<<"L">>), geoloc()])),
    ?assertEqual(skip, E(<<"geo:1.1,2">>, [replace(<<"L">>), live([Until, {<<"stopped">>, <<"1">>}])])),
    %% what changes a message already there (the user, 2026-11-06: "dora ·
    %% garden club -- 72 new messages", the last message not dora's):
    %% a correction, a retraction or a moderation with their fallback
    %% bodies, the older forms in XEP-0422's apply-to, a reaction, with a
    %% body or none -- in a 1:1, in a room, as a MucSub event
    ?assertEqual(skip, E(<<"fixed">>, [replace(<<"X">>)])),
    ?assertEqual(skip, E(<<"x">>, [replace(<<"X">>), el(<<"live">>, <<"urn:example">>, [], [])])),
    ?assertEqual(skip, E(<<"This message was retracted.">>, [retract(<<"urn:xmpp:message-retract:1">>), fallback_for(<<"urn:xmpp:message-retract:1">>)])),
    ?assertEqual(skip, E(<<"retracted">>, [retract(<<"urn:xmpp:message-retract:0">>)])),
    ?assertEqual(skip, E(<<"retracted">>, [el(<<"apply-to">>, <<"urn:xmpp:fasten:0">>, [{<<"id">>, <<"X">>}],
					       [retract(<<"urn:xmpp:message-retract:0">>)])])),
    ?assertEqual(skip, E(<<"moderated">>, [el(<<"apply-to">>, <<"urn:xmpp:fasten:0">>, [{<<"id">>, <<"X">>}],
					      [el(<<"moderated">>, <<"urn:xmpp:message-moderate:0">>, [], [])])])),
    ?assertEqual(skip, E(<<"moderated">>, [el(<<"moderated">>, <<"urn:xmpp:message-moderate:1">>, [], [])])),
    ?assertEqual(skip, E(<<"\360\237\221\215"/utf8>>, [reactions()])),
    ?assertEqual(skip, E(<<>>, [reactions()])),
    ?assertMatch({skip, _}, mod_apush:event(groupchat(<<"dora">>, <<"fixed">>, [replace(<<"X">>)]), Me)),
    ?assertMatch({skip, _}, mod_apush:event(groupchat(<<"dora">>, <<"This message was retracted.">>,
						    [retract(<<"urn:xmpp:message-retract:1">>)]), Me)),
    ?assertMatch({skip, _}, mod_apush:event(mucsub(groupchat(<<"dora">>, <<>>, [reactions()])), Me)),
    %% the elements in another namespace are nothing; an apply-to fastening
    %% anything else is a message
    ?assertEqual(message, E(<<"x">>, [el(<<"vote">>, <<"urn:example">>, [], [])])),
    ?assertEqual(message, E(<<"x">>, [el(<<"retract">>, <<"urn:example">>, [], []), el(<<"reactions">>, <<"urn:example">>, [], [])])),
    ?assertEqual(message, E(<<"x">>, [el(<<"apply-to">>, <<"urn:xmpp:fasten:0">>, [{<<"id">>, <<"X">>}],
					  [el(<<"external">>, <<"urn:xmpp:fasten:0">>, [], [])])])),
    ?assertEqual(message, E(<<"x">>, [el(<<"apply-to">>, <<"urn:example">>, [], [retract(<<"urn:xmpp:message-retract:0">>)])])),
    %% OMEMO: what the payload carries is not seen; a reaction beside it is
    ?assertEqual(message, E(<<>>, [omemo(true)])),
    ?assertEqual(skip, E(<<>>, [omemo(true), reactions()])).

%% A caption (attach-to with the whole-body sfs fallback) is no push of its
%% own: its album or file was pushed. A mention in it still is.
captions() ->
    Caption = [attach_to(<<"A">>), sfs_fallback()],
    ?assertNotEqual(push, mod_apush:filter(reg([]), msg(?BOB, ?PHONE, chat, <<"Holidays">>, Caption), ?NOW)),
    ?assertEqual(push, mod_apush:filter(reg([]), msg(?BOB, ?PHONE, chat, <<"Holidays">>, [attach_to(<<"A">>)]), ?NOW)),
    ?assertNotEqual(push, mod_apush:filter(reg([]), groupchat(<<"carol">>, <<"Holidays">>, Caption), ?NOW)),
    Rooms = reg([{<<"apushMentionsOnly">>, [<<?ROOM/binary, " Ann">>]}]),
    ?assertNotEqual(push, mod_apush:filter(Rooms, groupchat(<<"carol">>, <<"Ann, look">>, Caption), ?NOW)),
    Legacy = reg([{<<"apushMentionsOnly">>, [<<?ROOM/binary, " Ann">>]}, {<<"apushNickMentions">>, [<<"1">>]}]),
    ?assertEqual(mention, mod_apush:filter(Legacy, groupchat(<<"carol">>, <<"Ann, look">>, Caption), ?NOW)),
    ?assertEqual(mention, mod_apush:filter(reg([]), groupchat(<<"carol">>, <<"x">>, [reference(<<"xmpp:ann@example.com">>) | Caption]), ?NOW)).

filter() ->
    Reg = reg([{<<"apushMuted">>, [<<"bob@example.com">>, <<"carol@example.com 1800000000">>,
				   <<"dave@example.com 1600000000">>, ?ROOM]}]),
    F = fun(M) -> mod_apush:filter(Reg, M, ?NOW) end,
    ?assertNotEqual(push, F(msg(?BOB, <<"hi">>))),
    ?assertNotEqual(push, F(msg(<<"carol@example.com/x">>, <<"hi">>))),	% until ahead
    ?assertEqual(push, F(msg(<<"dave@example.com/x">>, <<"hi">>))),	% until passed
    ?assertEqual(push, F(msg(<<"erin@example.com/x">>, <<"hi">>))),
    ?assertNotEqual(push, F(groupchat(<<"carol">>, <<"hi">>, []))),
    %% a private message from the muted room is its own chat
    ?assertEqual(push, F(msg(?ROOM_CAROL, ?PHONE, chat, <<"psst">>, [muc_user()]))).

mentions() ->
    Reg = reg([{<<"apushMentionsOnly">>, [<<?ROOM/binary, " Ann">>]}]),
    F = fun(M) -> mod_apush:filter(Reg, M, ?NOW) end,
    %% our nick in the body alone is none (libtacky#55; nick_in_text/0)
    ?assertNotEqual(push, F(groupchat(<<"carol">>, <<"hey @ann: look">>, []))),
    ?assertNotEqual(push, F(groupchat(<<"carol">>, <<"Ann, hi">>, []))),
    ?assertNotEqual(push, F(groupchat(<<"carol">>, <<"annabel is here">>, []))),
    ?assertNotEqual(push, F(groupchat(<<"carol">>, <<"nothing for you">>, []))),
    %% our own message coming back from the room
    ?assertNotEqual(push, F(groupchat(<<"Ann">>, <<"Ann was here">>, []))),
    %% references: to room/nick (encoded, with a query), to the account
    ?assertEqual(mention, F(groupchat(<<"carol">>, <<"look">>, [reference(<<"xmpp:", ?ROOM/binary, "/%41nn?message">>)]))),
    ?assertEqual(mention, F(groupchat(<<"carol">>, <<"look">>, [reference(<<?ROOM/binary, "/Ann">>)]))),
    ?assertEqual(mention, F(groupchat(<<"carol">>, <<"look">>, [reference(<<"xmpp:", ?ANN/binary>>)]))),
    ?assertNotEqual(push, F(groupchat(<<"carol">>, <<"look">>, [reference(<<"xmpp:", ?ROOM/binary, "/Bob">>)]))),
    ?assertNotEqual(push, F(groupchat(<<"carol">>, <<"look">>, [reference(<<"xmpp:bob@example.com">>)]))),
    ?assertNotEqual(push, F(groupchat(<<"carol">>, <<"look">>, [reference(<<"xmpp:", ?ROOM/binary, "/Ann">>, <<"data">>)]))),
    %% an encrypted message: its fallback body says nothing, a reference does
    ?assertNotEqual(push, F(groupchat(<<"carol">>, <<"Ann: encrypted">>, [omemo(true)]))),
    ?assertEqual(mention, F(groupchat(<<"carol">>, <<"x">>, [omemo(true), reference(<<?ROOM/binary, "/Ann">>)]))),
    ?assertNotEqual(push, F(groupchat(<<"carol">>, <<"Ann">>, [el(<<"openpgp">>, <<"urn:xmpp:openpgp:0">>, [], [])]))),
    ?assertNotEqual(push, F(groupchat(<<"carol">>, <<"Ann">>, [el(<<"x">>, <<"jabber:x:encrypted">>, [], [])]))),
    %% XEP-0513: our JID (bare or full), the whole room; not another's,
    %% not a role's group, not with <noping/> or <active/>
    ?assertEqual(mention, F(groupchat(<<"carol">>, <<"look">>, [mention([{<<"jid">>, ?ANN}])]))),
    ?assertEqual(mention, F(groupchat(<<"carol">>, <<"look">>, [mention([{<<"jid">>, ?LAPTOP}])]))),
    ?assertEqual(mention, F(groupchat(<<"carol">>, <<"all">>, [channel()]))),
    ?assertNotEqual(mention, F(groupchat(<<"carol">>, <<"look">>, [mention([{<<"jid">>, <<"bob@example.com">>}])]))),
    ?assertNotEqual(mention, F(groupchat(<<"carol">>, <<"look">>, [mention([{<<"jid">>, <<"@@">>}])]))),
    ?assertNotEqual(mention, F(groupchat(<<"carol">>, <<"mods">>, [mention([{<<"mentions">>, <<"urn:xmpp:mentions:0#moderators">>}])]))),
    ?assertNotEqual(mention, F(groupchat(<<"carol">>, <<"look">>, [mention([{<<"jid">>, ?ANN}], [<<"noping">>])]))),
    ?assertNotEqual(mention, F(groupchat(<<"carol">>, <<"here">>, [mention([{<<"mentions">>, <<"urn:xmpp:mentions:0#channel">>}], [<<"active">>])]))),
    ?assertEqual(mention, F(groupchat(<<"carol">>, <<"all">>, [mention([{<<"mentions">>, <<"urn:xmpp:mentions:0#channel">>}], [<<"other">>])]))),
    %% an occupant id, with no room to ask: no match
    ?assertNotEqual(mention, F(groupchat(<<"carol">>, <<"look">>, [mention([{<<"occupantid">>, <<"abc">>}])]))),
    ?assertEqual(undefined, mod_apush:occupant_id(?ROOM, #message{}, ?ANN)),
    %% an OMEMO room: the body says nothing, an explicit mention does
    ?assertEqual(mention, F(groupchat(<<"carol">>, <<"Ann">>, [omemo(true), mention([{<<"jid">>, ?ANN}])]))),
    ?assertEqual(mention, F(groupchat(<<"carol">>, <<"x">>, [omemo(true), channel()]))),
    %% our own @all is no mention
    ?assertNotEqual(mention, F(groupchat(<<"Ann">>, <<"all">>, [channel()]))),
    %% another room is not filtered, and its mentions are found too
    ?assertEqual(push, F(msg(<<"other@conference.example.com/z">>, ?PHONE, groupchat, <<"x">>, []))),
    ?assertEqual(mention, F(msg(<<"other@conference.example.com/z">>, ?PHONE, groupchat, <<"x">>, [channel()]))),
    ?assertEqual(mention, F(msg(<<"other@conference.example.com/z">>, ?PHONE, groupchat, <<"x">>,
				[reference(<<"xmpp:", ?ANN/binary>>)]))),
    %% a reply to our message (its author room/nick, or the account), even
    %% encrypted; not one to another's, nor our own reply to ourselves
    ?assertEqual(mention, F(groupchat(<<"carol">>, <<"right">>, [reply(<<?ROOM/binary, "/Ann">>)]))),
    ?assertEqual(mention, F(groupchat(<<"carol">>, <<"right">>, [reply(?ANN)]))),
    ?assertEqual(mention, F(groupchat(<<"carol">>, <<"x">>, [omemo(true), reply(<<?ROOM/binary, "/Ann">>)]))),
    ?assertNotEqual(push, F(groupchat(<<"carol">>, <<"right">>, [reply(<<?ROOM/binary, "/Bob">>)]))),
    ?assertNotEqual(push, F(groupchat(<<"carol">>, <<"right">>, [reply(<<>>)]))),
    ?assertNotEqual(push, F(groupchat(<<"Ann">>, <<"and also">>, [reply(<<?ROOM/binary, "/Ann">>)]))),
    %% a chat is never a mention
    ?assertEqual(push, F(msg(?BOB, ?PHONE, chat, <<"x">>, [channel()]))).

%% libtacky#55: our nick in the text alone is no mention; only a
%% registration with apushNickMentions "1" (libtacky's muc_legacy_mentions)
%% counts it, as a whole word anywhere, marked or not, never in a link or
%% a code span; an unreadable body only by its markers.
nick_in_text() ->
    Default = reg([{<<"apushMentionsOnly">>, [<<?ROOM/binary, " Max">>]}]),
    D = fun(Body, Els) -> mod_apush:filter(Default, groupchat(<<"carol">>, Body, Els), ?NOW) end,
    [?assertNotEqual(mention, D(B, [])) || B <- [<<"Privet, Max">>, <<"@Max hi">>, <<"Max: hi">>, <<"max, look">>]],
    ?assertEqual(mention, D(<<"Max: hi">>, [reference(<<"xmpp:", ?ROOM/binary, "/Max">>)])),
    ?assertEqual(mention, D(<<"hi">>, [mention([{<<"jid">>, ?ANN}])])),
    ?assertEqual(mention, D(<<"right">>, [reply(<<?ROOM/binary, "/Max">>)])),
    %% the field is kept by bind and never goes to apushd
    Reg = reg([{<<"apushMentionsOnly">>, [<<?ROOM/binary, " Max">>]}, {<<"apushNickMentions">>, [<<"1">>]}]),
    ?assertEqual(<<"1">>, mod_apush:field(<<"apushNickMentions">>, Reg)),
    ?assertNot(lists:member(<<"apushNickMentions">>, [V || #xdata_field{var = V} <- (mod_apush:public(Reg))#xdata.fields])),
    ?assert(mod_apush:wants_nick_mentions(reg([{<<"apushNickMentions">>, [<<"true">>]}]))),
    ?assertNot(mod_apush:wants_nick_mentions(reg([{<<"apushNickMentions">>, [<<"0">>]}]))),
    ?assertNot(mod_apush:wants_nick_mentions(Default)),
    F = fun(Body, Els) -> mod_apush:filter(Reg, groupchat(<<"carol">>, Body, Els), ?NOW) end,
    [?assertEqual(mention, F(B, [])) || B <- [<<"Privet, Max">>, <<"@max look">>, <<"  Max: look">>, <<"max, look">>,
					      <<"hi MAX!">>, <<"ну, Max?"/utf8>>, <<"`code` and max">>]],
    [?assertNotEqual(mention, F(B, [])) || B <- [<<"see https://example.com/max-bridge">>,
						 <<"see https://social.example/@max">>, <<"www.max.example">>,
						 <<"xmpp:max@example.com">>, <<"mailto:max@example.com">>,
						 <<"run `max`">>, <<"run ``max -v``">>,
						 <<"```\nmax\n```\nok">>, <<"```sh\nmax --help">>,
						 <<"Maximum">>, <<"Maxi">>, <<"Maximilian: no">>]],
    %% marked or not: our nick counts beside another's mark
    ?assertEqual(mention, F(<<"@max and @bob">>, [reference(<<"xmpp:", ?ROOM/binary, "/bob">>)])),
    ?assertEqual(mention, F(<<"@max">>, [mention([{<<"jid">>, <<"bob@example.com">>}])])),
    %% OMEMO: the body is not read, only the markers count
    ?assertNotEqual(mention, F(<<"Max">>, [omemo(true)])),
    ?assertEqual(mention, F(<<"x">>, [omemo(true), reference(<<?ROOM/binary, "/Max">>)])),
    %% a longer nick at the "@": a room whose occupants are not known here
    %% (this one is not running) ends ours at no "." or "-" before a letter
    Ann = reg([{<<"apushMentionsOnly">>, [<<?ROOM/binary, " ann">>]}, {<<"apushNickMentions">>, [<<"1">>]}]),
    G = fun(Body) -> mod_apush:filter(Ann, groupchat(<<"carol">>, Body, []), ?NOW) end,
    ?assertNotEqual(mention, G(<<"@ann.bee look">>)),
    ?assertNotEqual(mention, G(<<"@Ann-Marie look">>)),
    ?assertEqual(mention, G(<<"@Ann Bee look">>)),		% the client asks the occupants
    ?assertEqual(mention, G(<<"@ann, hi">>)),
    ?assertEqual(mention, G(<<"ann: hi">>)),
    ?assertEqual(mention, G(<<"@ann. ok">>)),
    ?assertEqual(mention, G(<<"look, @ann-">>)),
    ?assertEqual(mention, G(<<"@ann.bee or @ann">>)),
    ?assertNotEqual(mention, G(<<"ask ann.bee">>)),
    ?assertEqual(mention, G(<<"hi ann">>)),
    %% with the occupants known, a longer present nick written whole is theirs
    Present = fun(Nicks) -> fun() -> {ok, Nicks} end end,
    Them = Present([<<"ann">>, <<"Ann Bee">>, <<"ann.bee">>, <<"Ann-Marie">>, <<"carol">>, <<"a">>]),
    [?assertNot(mod_apush:text_mentions(B, <<"ann">>, Them))
     || B <- [<<"@ann.bee look">>, <<"@Ann-Marie look">>, <<"@Ann Bee look">>, <<"@ANN BEE">>, <<"hi Ann Bee">>,
	      <<"ann.bee: x">>]],
    [?assert(mod_apush:text_mentions(B, <<"ann">>, Them))
     || B <- [<<"@ann look">>, <<"@ann, hi">>, <<"ann: hi">>, <<"@Ann Beer">>, <<"@ann.bee and @ann">>, <<"hi ann">>]],
    %% a longer nick with ours inside it, not at its start
    ?assertNot(mod_apush:text_mentions(<<"hi Lee Ann">>, <<"ann">>, Present([<<"Lee Ann">>]))),
    ?assert(mod_apush:text_mentions(<<"Lee Ann and ann">>, <<"ann">>, Present([<<"Lee Ann">>]))),
    ?assert(mod_apush:text_mentions(<<"@ann.bee">>, <<"ann">>, Present([]))),	% ann.bee is gone
    ?assertNot(mod_apush:text_mentions(<<"hi annabel">>, <<"ann">>, fun() -> error(asked) end)),
    %% a nick is matched as written, never as a pattern
    ?assert(mod_apush:text_mentions(<<"@a.(b\\E* hi">>, <<"a.(b\\E*">>, Present([<<"a.(b\\E*x">>]))),
    ?assertNot(mod_apush:text_mentions(<<"@aX(b">>, <<"a.(b">>, Present([]))),
    ?assertNot(mod_apush:text_mentions(<<"@a.(b) x">>, <<"a.(b">>, Present([<<"a.(b)">>, <<"[">>]))).

%% XEP-0513 0.1.1: a <mention/> in a XEP-0394 <span/>, the whole room
%% (#channel) or our occupant id (#occupant, the room asked for it); one
%% marked active is none; it counts as marking the message's mentions.
markup_mentions() ->
    Reg = reg([{<<"apushMentionsOnly">>, [<<?ROOM/binary, " Ann">>]}]),
    F = fun(Body, Els) -> mod_apush:filter(Reg, groupchat(<<"carol">>, Body, Els), ?NOW) end,
    Span = fun(Attrs) ->
		   el(<<"markup">>, <<"urn:xmpp:markup:0">>, [],
		      [#xmlel{name = <<"span">>, attrs = [{<<"start">>, <<"0">>}, {<<"end">>, <<"4">>}],
			      children = [el(<<"mention">>, <<"urn:xmpp:mentions:0">>, Attrs, [])]}])
	   end,
    ?assertEqual(mention, F(<<"@all look">>, [Span([{<<"type">>, <<"urn:xmpp:mentions:0#channel">>}])])),
    ?assertNotEqual(mention, F(<<"@all look">>, [Span([{<<"type">>, <<"urn:xmpp:mentions:0#channel">>},
						       {<<"active">>, <<"true">>}])])),
    %% an occupant id, with no room to ask: no match, and the nick in the
    %% text does not count beside it
    ?assertNotEqual(mention, F(<<"Ann: x">>, [Span([{<<"type">>, <<"urn:xmpp:mentions:0#occupant">>},
						    {<<"target">>, <<"abc">>}])])),
    ?assertNotEqual(mention, F(<<"look">>, [Span([{<<"type">>, <<"urn:xmpp:mentions:0#moderators">>}])])).

%% libtacky#57: a chat on apushQuiet is pushed flagged quiet, a room's
%% mention there (by the nick it names) rings as a mention; a room's
%% private message is its own chat.
quiet_chats() ->
    Reg = reg([{<<"apushQuiet">>, [<<"bob@example.com">>, <<?ROOM/binary, " Ann">>, <<"@@">>]}]),
    ?assertEqual([<<"bob@example.com">>, <<?ROOM/binary, " Ann">>], mod_apush:values(<<"apushQuiet">>, Reg)),
    F = fun(M) -> mod_apush:filter(Reg, M, ?NOW) end,
    ?assertEqual(quiet, F(msg(?BOB, <<"hi">>))),
    ?assertEqual(push, F(msg(<<"erin@example.com/x">>, <<"hi">>))),
    ?assertEqual(quiet, F(groupchat(<<"carol">>, <<"hi all">>, []))),
    ?assertEqual(quiet, F(groupchat(<<"carol">>, <<"@Ann look">>, []))),
    ?assertEqual(mention, F(groupchat(<<"carol">>, <<"look">>, [reference(<<"xmpp:", ?ROOM/binary, "/Ann">>)]))),
    Legacy = reg([{<<"apushQuiet">>, [<<?ROOM/binary, " Ann">>]}, {<<"apushNickMentions">>, [<<"1">>]}]),
    ?assertEqual(mention, mod_apush:filter(Legacy, groupchat(<<"carol">>, <<"@Ann look">>, []), ?NOW)),
    ?assertEqual(push, F(msg(?ROOM_CAROL, ?PHONE, chat, <<"psst">>, [muc_user()]))),
    %% muted wins over quiet
    Both = reg([{<<"apushQuiet">>, [<<"bob@example.com">>]}, {<<"apushMuted">>, [<<"bob@example.com">>]}]),
    ?assertNotEqual(quiet, mod_apush:filter(Both, msg(?BOB, <<"hi">>), ?NOW)).

notification() ->
    {Pub, Priv} = keypair(),
    Sealed = reg([key_field(Pub)]),
    Summary = #{v => 2, kind => message, account => ?ANN, chat => <<"bob@example.com">>,
		name => <<"Bøb"/utf8>>},
    N = mod_apush:notification(Sealed, Summary),
    [<<"urn:xmpp:push:summary">>] = mod_apush:values(<<"FORM_TYPE">>, N),
    [Env] = mod_apush:values(<<"apushEncrypted">>, N),
    ?assertMatch(#{<<"kind">> := <<"message">>, <<"name">> := <<"Bøb"/utf8>>}, open(Env, Priv)),
    ?assertEqual([], mod_apush:values(<<"apushKind">>, N)),
    %% the chat's collapse tag: 16 bytes, base64url, stable for the chat
    [Tag] = mod_apush:values(<<"apushCollapse">>, N),
    ?assertEqual(22, byte_size(Tag)),
    ?assertEqual(16, byte_size(base64:decode(Tag, #{mode => urlsafe, padding => false}))),
    ?assertEqual([Tag], mod_apush:values(<<"apushCollapse">>, mod_apush:notification(reg([]), Summary))),
    ?assertEqual(Tag, mod_apush:collapse(?ANN, <<"bob@example.com">>)),
    Call = mod_apush:notification(Sealed, Summary#{kind => call}),
    ?assertEqual([<<"voip">>], mod_apush:values(<<"apushKind">>, Call)),
    ?assertEqual([], mod_apush:values(<<"apushCollapse">>, Call)),
    Clear = mod_apush:notification(reg([]), Summary#{kind => wake}),
    ?assertEqual([], mod_apush:values(<<"apushEncrypted">>, Clear)),
    ?assertEqual([<<"wake">>], mod_apush:values(<<"apushKind">>, Clear)),
    ?assertEqual([], mod_apush:values(<<"apushCollapse">>, Clear)),
    %% apushd gets none of the registration's apush* fields but the tag,
    %% which its public path signs into the secret
    ?assertEqual([<<"pushModule">>], [V || #xdata_field{var = V} <- (mod_apush:public(reg([{<<"pushModule">>, [<<"m">>]}, key_field(Pub)])))#xdata.fields]),
    ?assertEqual([<<"pushModule">>, <<"secret">>, <<"apushTag">>],
		 [V || #xdata_field{var = V} <- (mod_apush:public(reg(at_public(Pub))))#xdata.fields]).

%% What libtacky registers at a public App Server, another server's apushd
%% (its public path's secret and tag), where the account's disco#info names
%% https://ns.another.im/push/apush/0.
at_public(Pub) ->
    [{<<"pushModule">>, [<<"m">>]}, {<<"secret">>, [<<"1.s">>]}, {<<"apushTag">>, [<<"tag-1">>]},
     key_field(Pub), {<<"apushCalls">>, [<<"also">>]}, {<<"apushMuted">>, [<<"dave@example.com">>]}].

%% Such a registration's pushes: sealed as at our own apushd, the
%% publish-options the secret, the tag and the module and nothing else of
%% ours; a message with mod_push's stand-in body, by which a public path
%% knows a message from a wake-up when it passes no envelope on, and so a
%% call without a key. A plain registration there is mod_push's as it is:
%% the stand-in body for a message, no form for a receipt. At our own
%% push.<host> no body is added.
public_service() ->
    {Pub, Priv} = keypair(),
    Public = <<"push.public.example">>,
    ok = ejabberd_router:register_route(Public, ?HOST),
    At = fun(Full, Fields) ->
		 session(Full),
		 IQ = #iq{type = set, id = <<"e1">>, from = j(Full), to = jid:remove_resource(j(Full)),
			  sub_els = [xmpp:encode(#push_enable{jid = j(Public), node = Full, xdata = form(Fields)})]},
		 {Bound, _} = mod_apush:user_send_packet({IQ, #{jid => j(Full)}}),
		 #iq{type = result} = mod_push:process_iq(xmpp:decode_els(Bound)),
		 {ok, Clients} = mod_push_mnesia:lookup_sessions(<<"ann">>, ?HOST),
		 lists:keyfind(Full, 3, Clients)
	 end,
    Options = fun(#iq{sub_els = [#pubsub{publish_options = #xdata{fields = Fs}}]}) -> [{V, Vs} || #xdata_field{var = V, values = Vs} <- Fs] end,
    Form = fun(#iq{sub_els = [#pubsub{publish = #ps_publish{items = [#ps_item{sub_els = [#push_notification{xdata = X}]}]}}]}) -> X end,
    Body = fun(IQ) -> mod_apush:values(<<"last-message-body">>, Form(IQ)) end,
    Ours = At(<<"ann@example.com/pub-ours">>, at_public(Pub)),
    Eve = fun(Text) -> msg(<<"eve@example.com/x">>, Text) end,
    [M] = pushes([Ours], Eve(<<"secret words">>)),
    ?assertEqual([{<<"pushModule">>, [<<"m">>]}, {<<"secret">>, [<<"1.s">>]}, {<<"apushTag">>, [<<"tag-1">>]}], Options(M)),
    ?assertMatch(#{<<"kind">> := <<"message">>, <<"chat">> := <<"eve@example.com">>}, summary(M, Priv)),
    ?assertEqual([<<"New message">>], Body(M)),
    [C] = pushes([Ours], call(<<"pub-call">>)),
    ?assertMatch(#{<<"kind">> := <<"call">>, <<"id">> := <<"pub-call">>}, summary(C, Priv)),
    ?assertEqual([], Body(C)),
    ?assertEqual([], pushes([Ours], msg(<<"dave@example.com/x">>, <<"muted">>))),
    NoKey = At(<<"ann@example.com/pub-nokey">>, [{<<"secret">>, [<<"1.s">>]}, {<<"apushTag">>, [<<"t">>]}, {<<"apushCalls">>, [<<"also">>]}]),
    [C1] = pushes([NoKey], call(<<"pub-call-2">>)),
    ?assertEqual([<<"New message">>], Body(C1)),
    Plain = At(<<"ann@example.com/pub-plain">>, [{<<"secret">>, [<<"p">>]}]),
    mod_push:notify(<<"ann">>, ?HOST, [Plain], Eve(<<"hi">>), recv),
    [P] = collect(),
    ?assertEqual([{<<"secret">>, [<<"p">>]}], Options(P)),
    ?assertEqual([{<<"FORM_TYPE">>, [<<"urn:xmpp:push:summary">>]}, {<<"last-message-body">>, [<<"New message">>]}],
		 lists:sort([{V, Vs} || #xdata_field{var = V, values = Vs} <- (Form(P))#xdata.fields])),
    mod_push:notify(<<"ann">>, ?HOST, [Plain], Eve(<<>>), recv),
    [R] = collect(),
    ?assertEqual(undefined, Form(R)),
    ejabberd_router:unregister_route(Public),
    %% at our own apushd: the form as it was
    [Own] = pushes([enable(<<"ann@example.com/pub-own">>, [key_field(Pub)])], Eve(<<"hi">>)),
    ?assertEqual([], Body(Own)).

%% The tag differs between chats and accounts and is HMAC-SHA256 under
%% the node's secret, cut to 16 bytes: nothing of the chat in it.
collapse() ->
    Tag = mod_apush:collapse(?ANN, <<"bob@example.com">>),
    ?assertEqual(Tag, mod_apush:collapse(?ANN, <<"bob@example.com">>)),
    Others = [mod_apush:collapse(?ANN, <<"carol@example.com">>),
	      mod_apush:collapse(?ANN, ?ROOM),
	      mod_apush:collapse(?ANN, ?ROOM_CAROL),
	      mod_apush:collapse(<<"eve@example.com">>, <<"bob@example.com">>),
	      %% the 0 between the two: no other split gives the same tag
	      mod_apush:collapse(<<"ann@example.combob">>, <<"@example.com">>)],
    ?assertEqual(length(Others) + 1, length(lists:usort([Tag | Others]))),
    Secret = persistent_term:get({mod_apush, collapse_secret}),
    ?assertEqual(32, byte_size(Secret)),
    ?assertEqual(Secret, mod_apush:collapse_secret()),
    <<Expected:16/binary, _/binary>> = crypto:mac(hmac, sha256, Secret, <<?ANN/binary, 0, "bob@example.com">>),
    ?assertEqual(Expected, base64:decode(Tag, #{mode => urlsafe, padding => false})).

small_things() ->
    ?assertEqual(#{a => 1}, mod_apush:with(b, <<>>, mod_apush:with(c, undefined, #{a => 1}))),
    M = msg(?BOB, <<"x">>),
    ?assertEqual({jid:tolower(j(?BOB)), M#message.id}, mod_apush:message_key(M)),
    NoId = M#message{id = <<>>},
    ?assertEqual(erlang:phash2(NoId), mod_apush:message_key(NoId)),
    ?assertEqual(<<"bob@example.com">>, mod_apush:chat(M)),
    ?assertEqual(?ROOM_CAROL, mod_apush:chat(msg(?ROOM_CAROL, ?PHONE, chat, <<"x">>, [muc_user()]))),
    ?assertEqual(false, mod_apush:is_muc_private(msg(?ROOM, ?PHONE, chat, <<"x">>, [muc_user()]))),
    ?assertEqual(false, mod_apush:is_el({xmlcdata, <<>>}, <<"x">>, <<"y">>)),
    ?assertEqual(undefined, mod_apush:field(<<"nope">>, form([]))).

%%--------------------------------------------------------------------
%% On a running ejabberd
%%--------------------------------------------------------------------
ejabberd_test_() ->
    {setup, fun start_ejabberd/0, fun stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 30, {Name, fun() -> whole(F) end}}
	      || {Name, F} <- [{"the module's options and life", fun lifecycle/0},
			       {"enable, bound and stored by mod_push", fun enable_flow/0},
			       {"a message, named from the roster, counted", fun message_flow/0},
			       {"names: the roster, the sender's nick, none", fun names/0},
			       {"a room: its bookmark's name and the nick", fun room_names/0},
			       {"XEP-0513 mentions by the room's occupant id", fun occupant_mentions/0},
			       {"our nick, or a longer one of the room's occupants", fun present_nicks/0},
			       {"a room's message as XML: MUC/Sub from any host, XEP-0452", fun xml_room_pushes/0},
			       {"a room's wrapper as XML: from a room's JID, the room's message", fun room_wrappers_as_xml/0},
			       {"XEP-0452: a mention from a room the user knows", fun forwarded_mentions/0},
			       {"calls, and which registrations take them", fun calls/0},
			       {"a silent message: pushed, flagged silent", fun silent/0},
			       {"an album, a poll, a live location: one push each", fun quiet_flow/0},
			       {"sealed signals: no push, no count; MDS reads", fun sealed_signals/0},
			       {"the sealed-signals feature on the server's disco#info", fun sealed_signals_feature/0},
			       {"the grace period", fun grace/0},
			       {"busy on another device: typing, CSI, each resource's own time", fun busy_elsewhere/0},
			       {"the grace period is per chat; a stale deferred push is dropped", fun grace_per_chat/0},
			       {"no grace period on nograce.example", fun no_grace/0},
			       {"reading a chat starts its count over", fun read_position/0},
			       {"a pending queue: the call in it, or nothing", fun pending/0},
			       {"presences and iqs beside messages: every hook of a session takes them", fun any_stanza/0},
			       {"a bookmark is remembered, none is not", fun bookmark_memory/0},
			       {"a stanza not acknowledged: pushed", fun unacked/0},
			       {"not acknowledged, push never enabled: the account's", fun unacked_free/0},
			       {"a public App Server: the secret, the tag and the sealed summary; a plain registration there", fun public_service/0},
			       {"the account's disco#info names the module", fun account_feature/0},
			       {"a push service not connected: dropped, the registration kept", fun away/0},
			       {"turned off: the stock push, and no registration lost", fun turned_off/0},
			       {"a push service not connected: held, sent on reconnect", fun away_held/0},
			       {"held: read, muted, ended or the app open meanwhile, not sent", fun away_decided_again/0},
			       {"held: too old, or another push of the chat gone first", fun away_overtaken/0},
			       {"held: many go paced, a call without waiting", fun away_paced/0},
			       {"held: a window's trailing push coming due", fun away_window/0},
			       {"held: what the pending queue's pick is", fun away_queue/0},
			       {"long ids, names and nicks: capped or left out, the summary fits", fun capped_fields/0},
			       {"the keepalive's wake-up", fun keepalive/0},
			       {"a registration from before mod_apush", fun old_registration/0},
			       {"a new token from the same install replaces the old", fun replace/0},
			       {"no apush fields at push.<domain>: refused, dropped", fun legacy/0},
			       {"the sweep of stale registrations", fun stale/0},
			       {"another client's registration: mod_push's own", fun third_party/0},
			       {"another client's registration: no window", fun third_party_window/0},
			       {"what is not an enable or an activity", fun other_stanzas/0},
			       {"no window on example.com", fun no_window/0},
			       {"a window: the first now, the latest at its end", fun window/0},
			       {"a window per registration and chat", fun window_per_chat/0},
			       {"a mention is never held", fun window_mention/0},
			       {"reading the chat cancels the trailing push", fun window_read/0},
			       {"the grace period at the window's end: deferred", fun window_grace/0},
			       {"the grace period: the busy device still there, the push deferred", fun grace_deferred/0},
			       {"calls are never held", fun window_calls/0},
			       {"a trailing push refused: the registration dropped", fun window_refused/0},
			       {"the window's process", fun window_process/0},
			       {"one session's two registrations: each push to its own", fun one_session/0},
			       {"one session's second registration: its window, its refusal", fun one_session_window/0},
			       {"the read push: a chat read elsewhere withdraws the notice", fun read_push/0},
			       {"the read push: a session not answering, then answering", fun read_push_unacked/0},
			       {"the read push: one session's second registration", fun read_push_sibling/0},
			       {"the read push: a read position behind the message pushed is no read", fun read_push_stale/0},
			       {"the read push: another server's room's ids, by the pushes' order", fun read_push_foreign_ids/0},
			       {"the read push: a marker for an older message reads up to it", fun displayed_older/0},
			       {"the read push turned off", fun read_push_off/0},
			       {"a late push for a message read since: none", fun late_push_after_read/0},
			       {"the account's own read position past the CSI queue", fun mds_past_csi/0},
			       {"the call-end push: answered or declined elsewhere", fun call_end_answered/0},
			       {"the call-end push: the caller retracted", fun call_end_retracted/0},
			       {"the call-end push: one session's second registration", fun call_end_sibling/0},
			       {"the call-end push: PushKit, its session down", fun call_end_pushkit/0},
			       {"a subscription request: pushed once, to a device not active", fun subscribe_request/0},
			       {"a subscription request: who is not pushed", fun subscribe_rules/0},
			       {"a subscription request: one session's second registration", fun subscribe_sibling/0},
			       {"a subscription request: a transport's user is not pushed", fun subscribe_transport/0},
			       {"a subscription request: marked pushed only once a push went", fun subscribe_asked/0},
			       {"the sealed wake: what counts", fun sealed_cases/0},
			       {"the sealed wake: what goes out, signed or not", fun sealed_form/0},
			       {"the sealed wake: one window for all rooms", fun sealed_window/0},
			       {"the sealed wake: read, the phone connected, the app in use", fun sealed_seen/0},
			       {"the sealed wake: the grace period", fun sealed_grace/0},
			       {"the sealed wake: ten in a row, then ten minutes", fun sealed_row/0},
			       {"the sealed wake: ten signed ones, then the brake", fun sealed_brake/0},
			       {"the sealed wake: a pending queue's pick", fun sealed_pending/0},
			       {"the sealed wake: the push service away, two accounts, a sibling", fun sealed_away/0},
			       {"the sealed wake: beside a push that is only deferred", fun sealed_beside/0},
			       {"the sealed wake: one room does not wait for another's grace period", fun sealed_rooms_apart/0},
			       {"the sealed wake: a queue's lines, one of a room held", fun sealed_queue/0},
			       {"the sealed wake: any order of lines, reads and queues", fun sealed_orders/0},
			       {"the sealed wake: a registration that did not ask, not acknowledged", fun sealed_not_asked/0},
			       {"the sealed wake: a read takes what is held, by no cache nor clock", fun sealed_read/0},
			       {"the sealed wake: an account's share, a registration switched off", fun sealed_share/0},
			       {"the sealed wake: held for apushd an hour, for no name else", fun sealed_away_end/0},
			       {"the sealed wake: no answer of the database; a line put back", fun sealed_again/0},
			       {"a sleeping session is not shortened by what makes no loud push", fun session_kept/0},
			       {"a room's line with a desktop in the room: told to the phone with no session", fun room_line/0},
			       {"a room's line: what never rings", fun room_line_never/0},
			       {"a room's line: told once, whichever way it comes", fun room_line_once/0},
			       {"a room's line: the desktop used, read, dropped", fun room_line_used/0},
			       {"a room's line: a desktop outside the room, wrappers", fun room_line_outside/0},
			       {"a room's line: kept while nobody was online, no news in the morning", fun room_line_kept/0},
			       {"a room's history not acknowledged is no news", fun room_history_unacked/0},
			       {"a room's line: our own, to our sleeping phone in the room", fun room_line_own_asleep/0},
			       {"a room's line: any order of lines, desktops, reads", fun room_orders/0},
			       {"the sealed wake: turned off", fun sealed_off/0},
			       {"the siblings' store: SQL or Mnesia, swept, copied from Mnesia", fun sibling_store/0},
			       {"the account's node: one per account, asked over erpc", fun owner_node/0},
			       {"the account's node starting: not ready, what it is told comes back", fun owner_not_ready/0},
			       {"ready again after each reload_config, and for a host added later", fun ready_reloaded/0},
			       {"a node that cannot be asked: one line a minute", fun owner_warning/0},
			       {"the collapse tag's secret: the cluster's cookie's", fun collapse_secret/0}]]
     end}.

start_ejabberd() ->
    test_runner:start_ejabberd(?MODULE).

%% The database outlives this suite in the build's one node, and the next
%% counts what a user keeps: no PEP node is left, whatever a test did.
stop_ejabberd(Dir) ->
    [{result, _} = mod_pubsub:delete_node(PEP, Node, jid:make(PEP)) || {{_, _, _} = PEP, Node} <- mnesia:dirty_all_keys(pubsub_node)],
    [] = [Key || {{_, _, _}, _} = Key <- mnesia:dirty_all_keys(pubsub_node)],
    test_runner:stop_ejabberd(Dir).

%% A test, and no hook crashed in it: ejabberd_hooks logs a crash and goes on
%% without the hook, so a test may be green with it.
whole(F) ->
    fresh(),
    persistent_term:put(?CRASHES, []),
    _ = logger:remove_handler(?CRASHES),
    ok = logger:add_handler(?CRASHES, ?MODULE, #{level => error}),
    try F() after logger:remove_handler(?CRASHES) end,
    ?assertEqual([], persistent_term:get(?CRASHES)).

%% The logger's handler of whole/1: which hook, whose, and why.
log(#{msg := {"Hook " ++ _, [Hook, Module, Function, _Arity, Why | _]}}, _) ->
    persistent_term:put(?CRASHES, [{Hook, Module, Function, iolist_to_binary(io_lib:format("~ts", [Why]))} | persistent_term:get(?CRASHES)]);
log(_, _) ->
    ok.

%% Each test from no activity and no counts, as if the user had not been
%% seen: what one test's user wrote must not hold the next test's pushes.
fresh() ->
    [begin
	 Proc = mod_apush:proc(H),
	 [gen_server:cast(Proc, {read, A, C}) || {{A, C, _, _}, _, _, _} <- ets:tab2list(Proc)],
	 sys:get_state(Proc)
     end || H <- [?HOST, ?NOGRACE, ?THROTTLE]],
    ets_cache:clear(apush_brake),
    ets_cache:clear(apush_told),
    ets_cache:clear(apush_sent),
    ets_cache:clear(apush_bookmarks),
    ets_cache:clear(apush_grace),
    ets_cache:clear(apush_counts),
    ets_cache:clear(apush_rooms),
    ets_cache:clear(apush_noticed),
    ets_cache:clear(apush_reads),
    ets_cache:clear(apush_pushed_id),
    ets_cache:clear(apush_read_at).

%% A session for the full JID, as ejabberd_c2s would open it; its id.
session(Full) ->
    #jid{luser = U, lserver = S, lresource = R} = j(Full),
    ID = erlang:timestamp(),
    ejabberd_sm:open_session({ID, self()}, U, S, R, 0, []),
    ID.

%% Enables push for Full with Fields through mod_apush and mod_push, as a
%% client's IQ goes; returns the stored registration's id.
enable(Full, Fields) ->
    enable(Full, <<"tok-", Full/binary>>, Fields).

enable(Full, Node, Fields) ->
    session(Full),
    #jid{lserver = S} = From = j(Full),
    PushJID = j(<<"push.", S/binary>>),
    IQ = #iq{type = set, id = <<"e1">>, from = From, to = jid:remove_resource(From),
	     sub_els = [xmpp:encode(#push_enable{jid = PushJID, node = Node, xdata = form(Fields)})]},
    {Bound, _} = mod_apush:user_send_packet({IQ, #{jid => From}}),
    #iq{type = result} = mod_push:process_iq(xmpp:decode_els(Bound)),
    {ok, Clients} = mod_push_mnesia:lookup_sessions(From#jid.luser, S),
    [Client] = [C || {_, P, N, _} = C <- Clients, N == Node, P == jid:tolower(PushJID)],
    Client.

%% What mod_push sends to apushd for Pkt, through every registration of
%% Clients: one IQ per push, nothing when all were dropped.
pushes([{_, _, _, X} | _] = Clients, Pkt) ->
    #jid{luser = U, lserver = S} = j(mod_apush:field(<<"apushAccount">>, X)),
    notify(U, S, Clients, Pkt).

%% mod_push:notify/5 with this process standing in for apushd: each test
%% runs in a process of its own, so the route is this one's for the call.
notify(U, S, Clients, Pkt) ->
    Push = <<"push.", S/binary>>,
    ok = ejabberd_router:register_route(Push, S),
    ok = ejabberd_router:register_route(?THEIRS, S),
    mod_push:notify(U, S, Clients, Pkt, recv),
    Got = collect(),
    ejabberd_router:unregister_route(Push),
    ejabberd_router:unregister_route(?THEIRS),
    Got.

collect() ->
    receive
	{route, #iq{type = set} = IQ} -> [IQ | collect()]
    after 300 -> []
    end.

lifecycle() ->
    ?assertMatch(#{desc := _, opts := [{enabled, _}, {grace_period, _}, {deferred_max, _}, {push_window, _}, {sealed_window, _}, {unacked_message, _},
				       {unacked_call, _}, {stale_after, _}, {read_push, _}, {db_type, _}]},
		 mod_apush:mod_doc()),
    ?assert(is_function(mod_apush:mod_opt_type(enabled))),
    ?assertEqual([{enabled, true}, {grace_period, 120}, {deferred_max, 120}, {push_window, 20}, {sealed_window, 60}, {unacked_message, 5}, {unacked_call, 2},
		  {stale_after, 30}, {read_push, true}, {db_type, mnesia}],
		 mod_apush:mod_options(?HOST)),
    ?assert(is_function(mod_apush:mod_opt_type(read_push))),
    ?assert(is_function(mod_apush:mod_opt_type(db_type))),
    ?assert(mod_apush:read_push_on(?HOST)),
    ?assertNot(mod_apush:read_push_on(?NOGRACE)),
    ?assert(is_function(mod_apush:mod_opt_type(stale_after))),
    ?assert(is_function(mod_apush:mod_opt_type(unacked_message))),
    ?assert(is_function(mod_apush:mod_opt_type(unacked_call))),
    ?assert(is_function(mod_apush:mod_opt_type(grace_period))),
    ?assert(is_function(mod_apush:mod_opt_type(push_window))),
    ?assertEqual(0, mod_apush:window_ms(?HOST)),
    ?assertEqual(20000, mod_apush:window_ms(?NOGRACE)),
    ?assertEqual(1000, mod_apush:window_ms(?THROTTLE)),
    ?assertEqual([{mod_push, hard}], mod_apush:depends(?HOST, [])),
    ?assertEqual(ok, mod_apush:reload(?HOST, #{grace_period => 120}, #{grace_period => 120})),
    ?assertEqual(ok, mod_apush:stop(<<"elsewhere">>)),
    ?assertEqual(0, mod_apush:grace_ms(<<"not-a-host.example">>)),
    ?assertEqual(120000, mod_apush:grace_ms(?HOST)).

enable_flow() ->
    {Pub, _} = keypair(),
    {_, _, _, X} = enable(?PHONE, [{<<"pushModule">>, [<<"m">>]}, key_field(Pub),
				   {<<"apushAccount">>, [<<"eve@example.com">>]}]),
    ?assertEqual(?ANN, mod_apush:field(<<"apushAccount">>, X)),
    %% a bad key: refused with an error to the client, nothing stored
    From = j(<<"ann@example.com/tablet">>),
    Bad = #iq{type = set, id = <<"e2">>, from = From, to = j(?ANN),
	      sub_els = [xmpp:encode(#push_enable{jid = j(?PUSH), node = <<"t">>,
						  xdata = form([{<<"apushEncryptionPublicKey">>, [<<"AAAA">>]}])})]},
    ?assertMatch({drop, _}, mod_apush:user_send_packet({Bad, #{jid => From}})).

message_flow() ->
    {Pub, Priv} = keypair(),
    Phone = enable(?PHONE, [{<<"pushModule">>, [<<"anotherimIOS">>]}, key_field(Pub)]),
    mod_roster:set_roster(#roster{usj = {<<"ann">>, ?HOST, {<<"bob">>, ?HOST, <<>>}}, us = {<<"ann">>, ?HOST},
				  jid = {<<"bob">>, ?HOST, <<>>}, name = <<"Bob">>, subscription = both}),
    M1 = (msg(?BOB, <<"hi">>))#message{sub_els = [#stanza_id{by = j(?ANN), id = <<"arch-1">>}]},
    Before = erlang:system_time(millisecond),
    [IQ] = pushes([Phone], M1),
    %% apushd gets the push module and nothing of ours
    ?assertEqual([<<"pushModule">>], options(IQ)),
    S1 = summary(IQ, Priv),
    %% t: the server's time the summary was made, unix ms (S2)
    #{<<"t">> := T1} = S1,
    ?assert(T1 >= Before andalso T1 =< erlang:system_time(millisecond)),
    ?assertMatch(#{<<"v">> := 2, <<"kind">> := <<"message">>, <<"account">> := ?ANN,
		   <<"chat">> := <<"bob@example.com">>, <<"name">> := <<"Bob">>, <<"count">> := 1,
		   <<"archive_id">> := <<"arch-1">>}, S1),
    ?assertEqual(M1#message.id, maps:get(<<"id">>, S1)),
    %% the same message again (another path, another device) counts once
    [Again] = pushes([Phone], M1),
    ?assertMatch(#{<<"count">> := 1}, summary(Again, Priv)),
    [IQ2] = pushes([Phone], msg(?BOB, <<"and again">>)),
    ?assertMatch(#{<<"count">> := 2}, summary(IQ2, Priv)),
    %% ann writes to bob from the phone: bob's count starts over
    mod_apush:user_send_packet({msg(?PHONE, ?BOB, chat, <<"yes">>, []), #{jid => j(?PHONE)}}),
    [IQ3] = pushes([Phone], msg(?BOB, <<"great">>)),
    ?assertMatch(#{<<"count">> := 1}, summary(IQ3, Priv)),
    %% a key transport, a receipt: no push
    ?assertEqual([], pushes([Phone], msg(?BOB, ?PHONE, chat, <<>>, [omemo(false)]))),
    %% bob muted on this device: no push
    Muted = enable(?PHONE, [key_field(Pub), {<<"apushMuted">>, [<<"bob@example.com">>]}]),
    ?assertEqual([], pushes([Muted], msg(?BOB, <<"shh">>))).

names() ->
    {Pub, Priv} = keypair(),
    Phone = enable(?PHONE, [key_field(Pub)]),
    [Stranger] = pushes([Phone], msg(<<"zed@example.net/x">>, ?PHONE, chat, <<"hi">>,
				     [el(<<"nick">>, <<"http://jabber.org/protocol/nick">>, [], [{xmlcdata, <<"Zed">>}])])),
    ?assertMatch(#{<<"name">> := <<"zed@example.net">>, <<"claimed">> := <<"Zed">>}, summary(Stranger, Priv)),
    [Nameless] = pushes([Phone], msg(<<"another.im\\20security@example.net/x">>, <<"hi">>)),
    #{<<"name">> := <<"another.im\\20security@example.net">>} = NoNick = summary(Nameless, Priv),
    ?assertNot(maps:is_key(<<"claimed">>, NoNick)),
    %% a contact with a name: the roster's alone, whatever they claim
    Item = fun(Name, Sub, Ask) ->
		   mod_roster:set_roster(#roster{usj = {<<"ann">>, ?HOST, {<<"zed">>, <<"example.net">>, <<>>}},
						 us = {<<"ann">>, ?HOST}, jid = {<<"zed">>, <<"example.net">>, <<>>},
						 name = Name, subscription = Sub, ask = Ask})
	   end,
    Mom = el(<<"nick">>, <<"http://jabber.org/protocol/nick">>, [], [{xmlcdata, <<"Mom">>}]),
    Said = fun() ->
		   [IQ] = pushes([Phone], msg(<<"zed@example.net/x">>, ?PHONE, chat, <<"hi">>, [Mom])),
		   maps:with([<<"name">>, <<"claimed">>], summary(IQ, Priv))
	   end,
    Item(<<"Zed of work">>, both, none),
    ?assertEqual(#{<<"name">> => <<"Zed of work">>}, Said()),
    %% one without a name, one whose name shows nothing, and the item of a
    %% request ann has not answered, which holds the request's own nick
    Unnamed = #{<<"name">> => <<"zed@example.net">>, <<"claimed">> => <<"Mom">>},
    [begin Item(N, Sub, Ask), ?assertEqual(Unnamed, Said()) end
     || {N, Sub, Ask} <- [{<<>>, both, none}, {<<"\x{202E} \n"/utf8>>, both, none}, {<<"Mom">>, none, in}]],
    mod_roster:del_roster(<<"ann">>, ?HOST, {<<"zed">>, <<"example.net">>, <<>>}),
    %% a call from a stranger: the same
    #message{sub_els = CallEls} = Ring = call(<<"c-mom">>),
    Calls = enable(?PHONE, reads(Pub)),
    [Rung] = pushes([Calls], Ring#message{from = j(<<"zed@example.net/x">>), sub_els = CallEls ++ [Mom]}),
    ?assertEqual(Unnamed#{<<"kind">> => <<"call">>}, maps:with([<<"name">>, <<"claimed">>, <<"kind">>], summary(Rung, Priv))),
    %% without a key, nothing but the kind and the chat's collapse tag
    Plain = enable(<<"ann@example.com/old">>, [{<<"apushCalls">>, [<<"also">>]}]),
    [Clear] = pushes([Plain], msg(?BOB, <<"hi">>)),
    ?assertEqual([<<"FORM_TYPE">>, <<"apushCollapse">>], lists:sort(maps:keys(notified(Clear)))).

room_names() ->
    {Pub, Priv} = keypair(),
    Phone = enable(?PHONE, [key_field(Pub)]),
    Conference = el(<<"conference">>, <<"urn:xmpp:bookmarks:1">>, [{<<"name">>, <<"The Room">>}], []),
    {result, _} = mod_pubsub:publish_item({<<"ann">>, ?HOST, <<>>}, ?HOST, <<"urn:xmpp:bookmarks:1">>,
					   j(?ANN), ?ROOM, [Conference]),
    [Group] = pushes([Phone], groupchat(<<"carol">>, <<"hi all">>, [])),
    ?assertMatch(#{<<"chat">> := ?ROOM, <<"name">> := <<"The Room">>, <<"nick">> := <<"carol">>},
		 summary(Group, Priv)),
    [Private] = pushes([Phone], msg(?ROOM_CAROL, ?PHONE, chat, <<"psst">>, [muc_user()])),
    ?assertMatch(#{<<"chat">> := ?ROOM_CAROL, <<"name">> := <<"The Room">>},
		 summary(Private, Priv)),
    %% a room with no bookmark: the nick only
    [Unknown] = pushes([Phone], msg(<<"other@conference.example.com/dan">>, ?PHONE, groupchat, <<"x">>, [])),
    ?assertNot(maps:is_key(<<"name">>, summary(Unknown, Priv))),
    ets_cache:clear(apush_bookmarks),	% "The Room" is remembered
    %% bookmarks on a host without pubsub: no name, no crash
    ?assertEqual(undefined, mod_apush:bookmark_name(?ANN, <<"no-such-host.example">>, j(?ROOM))).

%% A room on mod_muc that ann joins: the occupant id the room gave her is
%% the one mod_apush computes, and a mention by it is flagged in the
%% summary, pushed from a mentions-only room even when encrypted.
occupant_mentions() ->
    {Pub, Priv} = keypair(),
    Phone = enable(?PHONE, [key_field(Pub)]),
    Laptop = enable(?LAPTOP, [key_field(Pub), {<<"apushMentionsOnly">>, [<<"talk@conference.example.com Ann">>]}]),
    Room = <<"talk@conference.example.com">>,
    ejabberd_router:route(#presence{from = j(?PHONE), to = j(<<Room/binary, "/Ann">>), sub_els = [#muc{}]}),
    Id = room_occupant_id(<<"talk">>, ?PHONE, 500),
    %% unlocked as an instant room, so that others may join
    ejabberd_router:route(#iq{type = set, id = <<"instant">>, from = j(?PHONE), to = j(Room),
			      sub_els = [#muc_owner{config = #xdata{type = submit}}]}),
    ?assertNotEqual(<<>>, Id),
    ?assertEqual(Id, mod_apush:occupant_id(Room, #message{to = j(?PHONE)}, ?ANN)),
    ?assertEqual(Id, mod_apush:occupant_id(Room, #message{to = j(?LAPTOP)}, ?ANN)),	% cached, per bare JID
    {ok, {RoomJID, Salt}} = mod_apush_muc:room_salt(Room),
    ?assertEqual(Id, mod_apush_muc:occupant_id(RoomJID, Salt, ?ANN)),
    ?assertEqual(error, mod_apush_muc:room_salt(<<"nope@conference.example.com">>)),
    %% a room on another node: the stored salt, the room not asked while it
    %% waits for us; asked when it has none stored (a temporary one)
    ?assertEqual({ok, {RoomJID, Salt}}, mod_apush_muc:room_salt(Room, 'another@node')),
    Talk = mod_muc_admin:get_room_pid(<<"talk">>, <<"conference.example.com">>),
    ok = sys:suspend(Talk),
    ?assertEqual({ok, {RoomJID, Salt}}, mod_apush_muc:room_salt(Room, 'another@node')),
    ok = sys:resume(Talk),
    %% inside the room's process: the salt stored with the room
    Pid = mod_muc_admin:get_room_pid(<<"talk">>, <<"conference.example.com">>),
    ?assertEqual({ok, {RoomJID, Salt}}, in_room(Pid, fun() -> mod_apush_muc:room_salt(Room) end)),
    ?assertEqual(error, in_room(Pid, fun() -> mod_apush_muc:stored_salt(<<"nope">>, <<"conference.example.com">>) end)),
    In = fun(To, Els) -> msg(<<Room/binary, "/carol">>, To, groupchat, <<"x">>, Els) end,
    Ours = mention([{<<"occupantid">>, Id}]),
    Theirs = mention([{<<"occupantid">>, <<"someone-else">>}]),
    %% a room on every message: pushed either way, the mention flagged
    [Flagged] = pushes([Phone], In(?PHONE, [Ours])),
    ?assertMatch(#{<<"mention">> := true, <<"chat">> := Room}, summary(Flagged, Priv)),
    [Plain] = pushes([Phone], In(?PHONE, [Theirs])),
    ?assertNot(maps:is_key(<<"mention">>, summary(Plain, Priv))),
    [Silent] = pushes([Phone], In(?PHONE, [mention([{<<"occupantid">>, Id}], [<<"noping">>])])),
    ?assertNot(maps:is_key(<<"mention">>, summary(Silent, Priv))),
    %% our own @all, stamped with our occupant id by the room
    [Own] = pushes([Phone], msg(<<Room/binary, "/Ann2">>, ?PHONE, groupchat, <<"all">>,
				[#occupant_id{id = Id}, channel()])),
    ?assertNot(maps:is_key(<<"mention">>, summary(Own, Priv))),
    [Other] = pushes([Phone], msg(<<Room/binary, "/carol">>, ?PHONE, groupchat, <<"all">>,
				  [channel(), #occupant_id{id = <<"carol's">>}])),
    ?assertMatch(#{<<"mention">> := true}, summary(Other, Priv)),
    %% the mentions-only room, OMEMO: only the explicit mention counts
    [Encrypted] = pushes([Laptop], In(?LAPTOP, [omemo(true), Ours])),
    ?assertMatch(#{<<"mention">> := true}, summary(Encrypted, Priv)),
    ?assertEqual([], pushes([Laptop], In(?LAPTOP, [omemo(true)]))),
    ?assertEqual([], pushes([Laptop], In(?LAPTOP, [omemo(true), Theirs]))),
    %% woken for what the server cannot read there, but not for our own
    %% message, known by our occupant id whatever its nick
    Wakes = enable(<<"ann@example.com/wakes">>, [key_field(Pub), {<<"apushSealed">>, [<<"1">>]},
						 {<<"apushMentionsOnly">>, [<<Room/binary, " Ann">>]}]),
    ?assertEqual([], pushes([Wakes], In(?PHONE, [omemo(true), #occupant_id{id = Id}]))),
    ?assertEqual(1, length(pushes([Wakes], In(?PHONE, [omemo(true), #occupant_id{id = <<"carol's">>}])))),
    %% a chat's push has no mention field
    [Chat] = pushes([Phone], msg(?BOB, <<"hi">>)),
    ?assertNot(maps:is_key(<<"mention">>, summary(Chat, Priv))),
    %% dan, a MucSub subscriber gone offline on mentions-only: the room
    %% decides his push in its own process, from the stored salt
    Dan = <<"dan@example.com/phone">>,
    ok = ejabberd_auth:try_register(<<"dan">>, ?HOST, <<"secret">>),	% else what is sent to him bounces
    DanReg = enable(Dan, [key_field(Pub), {<<"apushMentionsOnly">>, [<<Room/binary, " Dan">>]}]),
    {ok, _} = mod_muc_room:subscribe(Pid, j(Dan), <<"Dan">>, [<<"urn:xmpp:mucsub:nodes:messages">>]),
    ok = ejabberd_sm:close_session(ejabberd_sm:get_session_sid(<<"dan">>, ?HOST, <<"phone">>), <<"dan">>, ?HOST, <<"phone">>),
    session(?BOB),	% else the room's presence to bob bounces, and he is out
    ejabberd_router:route(#presence{from = j(?BOB), to = j(<<Room/binary, "/bob">>), sub_els = [#muc{}]}),
    DanId = mod_apush_muc:occupant_id(RoomJID, Salt, <<"dan@example.com">>),
    ets_cache:clear(apush_rooms),	% the salt is looked up in the room's process
    ok = ejabberd_router:register_route(?PUSH, ?HOST),
    ToRoom = fun(Els) -> ejabberd_router:route(#message{type = groupchat, id = <<"r", (integer_to_binary(erlang:unique_integer([positive])))/binary>>,
							 from = j(?BOB), to = j(Room), body = [#text{data = <<"x">>}], sub_els = Els}),
			  collect() end,
    First = ToRoom([]),
    ?assertEqual([], [IQ || IQ <- First, is_for(IQ, DanReg)]),
    [ForDan] = [IQ || IQ <- ToRoom([mention([{<<"occupantid">>, DanId}])]), is_for(IQ, DanReg)],
    ejabberd_router:unregister_route(?PUSH),
    ?assertMatch(#{<<"mention">> := true, <<"chat">> := Room, <<"account">> := <<"dan@example.com">>}, summary(ForDan, Priv)),
    %% nothing stored of the room: a room on another node is asked
    _ = mod_muc:forget_room(?HOST, <<"conference.example.com">>, <<"talk">>),
    ?assertEqual(error, mod_apush_muc:stored_salt(<<"talk">>, <<"conference.example.com">>)),
    ?assertEqual({ok, {RoomJID, Salt}}, mod_apush_muc:room_salt(Room, 'another@node')),
    %% a room this server does not have, or another server's: no id
    ?assertEqual(undefined, mod_apush:occupant_id(<<"nope@conference.example.com">>, #message{to = j(?PHONE)}, ?ANN)),
    ?assertEqual(undefined, mod_apush:occupant_id(<<"x@conference.example.net">>, #message{to = j(?PHONE)}, ?ANN)).

%% A room on mod_muc: "@ann.bee", "@Ann-Marie" and "@Ann Bee" name those
%% occupants while they are here, not Ann; once one has left, its "@" is
%% Ann's again, as libtacky reads it.
present_nicks() ->
    Room = <<"names@conference.example.com">>,
    Join = fun(Full, Nick) ->
		   session(Full),
		   ejabberd_router:route(#presence{from = j(Full), to = j(<<Room/binary, "/", Nick/binary>>), sub_els = [#muc{}]})
	   end,
    Join(?PHONE, <<"Ann">>),
    _ = room_occupant_id(<<"names">>, ?PHONE, 500),
    ejabberd_router:route(#iq{type = set, id = <<"instant">>, from = j(?PHONE), to = j(Room),
			      sub_els = [#muc_owner{config = #xdata{type = submit}}]}),
    Others = [{<<"bea@example.com/x">>, <<"ann.bee">>}, {<<"mar@example.com/x">>, <<"Ann-Marie">>},
	      {<<"bee@example.com/x">>, <<"Ann Bee">>}],
    [Join(Full, Nick) || {Full, Nick} <- Others],
    All = lists:sort([<<"Ann">> | [N || {_, N} <- Others]]),
    ?assertEqual({ok, All}, nicks_when(Room, All, 50)),
    Reg = reg([{<<"apushMentionsOnly">>, [<<Room/binary, " Ann">>]}, {<<"apushNickMentions">>, [<<"1">>]}]),
    F = fun(Body) -> mod_apush:filter(Reg, msg(<<Room/binary, "/carol">>, ?PHONE, groupchat, Body, []), ?NOW) end,
    [?assertNotEqual(mention, F(B)) || B <- [<<"@ann.bee look">>, <<"@Ann-Marie look">>, <<"@Ann Bee look">>,
					      <<"hi Ann Bee">>, <<"ann.bee, look">>]],
    [?assertEqual(mention, F(B)) || B <- [<<"@ann look">>, <<"@ann, hi">>, <<"ann: hi">>, <<"@Ann Bee and @Ann">>,
					   <<"Privet, Ann">>, <<"Ann Bee and Ann">>]],
    %% Ann Bee has left: "@Ann Bee" is Ann
    ejabberd_router:route(#presence{type = unavailable, from = j(<<"bee@example.com/x">>),
				    to = j(<<Room/binary, "/Ann Bee">>)}),
    Left = All -- [<<"Ann Bee">>],
    ?assertEqual({ok, Left}, nicks_when(Room, Left, 50)),
    ?assertEqual(mention, F(<<"@Ann Bee look">>)),
    ?assertNotEqual(mention, F(<<"@ann.bee look">>)),
    %% the room's own process, another room, another service, no JID: none known
    Pid = mod_muc_admin:get_room_pid(<<"names">>, <<"conference.example.com">>),
    ?assertEqual(error, in_room(Pid, fun() -> mod_apush_muc:present_nicks(Room) end)),
    ?assertEqual(error, mod_apush_muc:present_nicks(Room, 'another@node')),
    ?assertEqual(error, mod_apush_muc:present_nicks(<<"nope@conference.example.com">>)),
    ?assertEqual(error, mod_apush:present_nicks(<<"nope@conference.example.com">>)),
    ?assertEqual(error, mod_apush:present_nicks(?MUX_ROOM)),
    ?assertEqual(error, mod_apush:present_nicks(<<"@">>)).

%% The room's present nicks, sorted, once they are Want.
nicks_when(Room, Want, Tries) ->
    case mod_apush_muc:present_nicks(Room) of
	{ok, Nicks} when Tries == 0; length(Nicks) == length(Want) -> {ok, lists:sort(Nicks)};
	_ -> timer:sleep(20), nicks_when(Room, Want, Tries - 1)
    end.

%% A MUC/Sub wrapper from a room this server does not run (MUX's, or
%% another server's) pushes its message, named for the room; its XEP-0452
%% notification pushes from a mentions-only room, flagged a mention; the
%% sender's own copy pushes nothing. Only mod_muc's own services are asked
%% for a room's salt.
xml_room_pushes() ->
    {Pub, Priv} = keypair(),
    Phone = enable(?PHONE, [key_field(Pub)]),
    Only = enable(?LAPTOP, [key_field(Pub), {<<"apushMentionsOnly">>, [<<?MUX_ROOM/binary, " Ann">>]}]),
    Inner = in_room_msg(?MUX_ROOM, <<"carol">>, <<"hi">>, []),
    [Pushed] = pushes([Phone], xml_mucsub(Inner, [])),
    Sum = summary(Pushed, Priv),
    ?assertMatch(#{<<"kind">> := <<"message">>, <<"chat">> := ?MUX_ROOM}, Sum),
    ?assertNot(maps:is_key(<<"mention">>, Sum)),
    ?assertEqual([], pushes([Only], xml_mucsub(Inner, []))),
    [Mention] = pushes([Only], mmn(in_room_msg(?MUX_ROOM, <<"carol">>, <<"look">>, []), [])),
    ?assertMatch(#{<<"mention">> := true, <<"chat">> := ?MUX_ROOM}, summary(Mention, Priv)),
    ?assertEqual([], pushes([Phone], xml_mucsub(in_room_msg(?MUX_ROOM, <<"Ann">>, <<"mine">>, []), [own_copy()]))),
    %% a room on every message: its forward is a mention once bookmarked
    KnownRoom = <<"known@mux.elsewhere.example">>,
    [NotYet] = pushes([Phone], mmn(KnownRoom, in_room_msg(KnownRoom, <<"carol">>, <<"psst">>, []), [])),
    ?assertNot(maps:is_key(<<"mention">>, summary(NotYet, Priv))),
    {result, _} = mod_pubsub:publish_item({<<"ann">>, ?HOST, <<>>}, ?HOST, <<"urn:xmpp:bookmarks:1">>, j(?ANN), KnownRoom,
					   [el(<<"conference">>, <<"urn:xmpp:bookmarks:1">>, [], [])]),
    [Known] = pushes([Phone], mmn(KnownRoom, in_room_msg(KnownRoom, <<"carol">>, <<"psst">>, []), [])),
    ?assert(mod_apush:is_bookmarked(j(?PHONE), KnownRoom)),
    ?assertNot(mod_apush:is_bookmarked(j(<<"ann@no-such-host.example">>), KnownRoom)),
    ?assertMatch(#{<<"mention">> := true}, summary(Known, Priv)),
    ?assert(mod_apush:is_muc_room(<<"talk@conference.example.com">>)),
    ?assertNot(mod_apush:is_muc_room(?MUX_ROOM)),
    ?assertNot(mod_apush:is_muc_room(<<"proj@mux.example.com">>)),
    ?assertEqual(error, mod_apush:room_salt(<<"proj@mux.example.com">>)).

%% Runs F in the room's process (as a hook run there does) and returns
%% what it gave.
in_room(Pid, F) ->
    Self = self(),
    sys:replace_state(Pid, fun(S) -> Self ! {in_room, F()}, S end),
    receive {in_room, R} -> R after 5000 -> error(in_room) end.

%% Whether a push went to the registration Reg (its node).
is_for(#iq{sub_els = [#pubsub{publish = #ps_publish{node = Node}}]}, {_, _, Node, _}) -> true;
is_for(_, _) -> false.

%% The occupant id the room itself gave Full, as soon as it has joined
%% (Tries of 20 ms: ten seconds, for a loaded machine). Asked for among the
%% running rooms only: mod_muc_admin:get_room_pid/2 starts a stored room that
%% is not running, and a room being created is stored before it is
%% registered, so asked just then it starts a second one, without Full.
room_occupant_id(_Name, _Full, 0) ->
    error(no_occupant);
room_occupant_id(Name, Full, Tries) ->
    case mod_muc:find_online_room(Name, <<"conference.example.com">>) of
	{ok, Pid} ->
	    {ok, #state{users = Users}} = mod_muc_room:get_state(Pid),
	    case maps:find(jid:tolower(j(Full)), Users) of
		{ok, #user{occupant_id = Id}} -> Id;
		error -> timer:sleep(20), room_occupant_id(Name, Full, Tries - 1)
	    end;
	_ ->
	    timer:sleep(20),
	    room_occupant_id(Name, Full, Tries - 1)
    end.

calls() ->
    {Pub, Priv} = keypair(),
    Alert = enable(?PHONE, [key_field(Pub)]),
    PushKit = enable(<<"ann@example.com/voip">>, [key_field(Pub), {<<"apushCalls">>, [<<"only">>]}]),
    Shared = enable(<<"ann@example.com/android">>, [key_field(Pub), {<<"apushCalls">>, [<<"also">>]}]),
    Ring = pushes([Alert, PushKit, Shared], propose(?BOB)),
    ?assertEqual(2, length(Ring)),
    [Call | _] = Ring,
    ?assertMatch(#{<<"kind">> := <<"call">>, <<"id">> := <<"call-1">>, <<"name">> := <<"Bob">>,
		   <<"media">> := [<<"audio">>, <<"video">>]}, untimed(Call, Priv)),
    ?assertMatch(#{<<"apushKind">> := [<<"voip">>]}, notified(Call)),
    ?assertNot(maps:is_key(<<"apushCollapse">>, notified(Call))),
    %% a message: the alert and the shared registration, not PushKit
    ?assertEqual(2, length(pushes([Alert, PushKit, Shared], msg(?BOB, <<"hi">>)))).

grace() ->
    {Pub, _} = keypair(),
    Phone = enable(?PHONE, [key_field(Pub)]),
    Laptop = enable(?LAPTOP, [key_field(Pub)]),
    %% ann reads on the laptop (a <displayed/> marker to bob)
    Displayed = msg(?LAPTOP, ?BOB, chat, <<>>, [el(<<"displayed">>, <<"urn:xmpp:chat-markers:0">>, [{<<"id">>, <<"m">>}], [])]),
    mod_apush:user_send_packet({Displayed, #{jid => j(?LAPTOP)}}),
    %% the phone is held, the laptop's own registration is not; a call rings
    ?assertEqual(1, length(pushes([Phone, Laptop], msg(?BOB, <<"hi">>)))),
    Shared = enable(?PHONE, [key_field(Pub), {<<"apushCalls">>, [<<"also">>]}]),
    ?assertEqual(1, length(pushes([Shared], propose(?BOB)))),
    %% <inactive/> or <gone/> is no activity (a client sends them by
    %% itself), nor a headline
    Tablet = <<"ann@example.com/tablet">>,
    [mod_apush:user_send_packet({msg(Tablet, ?BOB, chat, <<>>, [chatstate(State)]), #{jid => j(Tablet)}})
     || State <- [<<"inactive">>, <<"gone">>]],
    mod_apush:user_send_packet({msg(Tablet, ?BOB, headline, <<"news">>, []), #{jid => j(Tablet)}}),
    ?assertEqual(1, length(pushes([Phone, Laptop], msg(?BOB, <<"hi">>)))),
    %% what a gateway sends in ann's name (XEP-0356, mod_privilege's state:
    %% her bare JID alone) is read, and holds nobody: whether she is still
    %% in the other network's app is not known here
    fresh(),
    BobBare = <<"bob@example.com">>,
    Marker = el(<<"displayed">>, <<"urn:xmpp:chat-markers:0">>, [{<<"id">>, <<"m">>}], []),
    Reaction = el(<<"reactions">>, <<"urn:xmpp:reactions:0">>, [{<<"id">>, <<"m">>}], []),
    [begin
	 pushes([Phone], msg(?BOB, <<"counted">>)),
	 timer:sleep(1),    % (a push for what came in the millisecond of the read is none)
	 Said = msg(?ANN, BobBare, chat, Text, Els),
	 ?assertMatch({Said, _}, mod_apush:user_send_packet({Said, #{jid => j(?ANN)}})),
	 ?assertEqual({Els, Counted}, {Els, ets_cache:lookup(apush_counts, {?ANN, BobBare}) /= error}),
	 ?assertEqual(2, length(pushes([Phone, Laptop], msg(?BOB, <<"hi">>)))),
	 fresh()
     end || {Text, Els, Counted} <- [{<<"hi">>, [], false}, {<<>>, [Marker], false}, {<<>>, [Reaction], true}]].

%% A XEP-0085 chat state.
chatstate(Name) ->
    el(Name, <<"http://jabber.org/protocol/chatstates">>, [], []).

%% The owner, 2026-12-03: the chat open on the laptop, typing, sending,
%% and the phone buzzed for the peer's answer anyway. What says the user
%% is busy on another device holds the phone: typing, XEP-0352 active
%% after inactive (not a sealed signal: push review S4); each resource keeps its own time, so
%% the phone's own app (woken by a push, reading) does not wipe out the
%% laptop's. What a client sends by itself holds nothing.
busy_elsewhere() ->
    {Pub, _} = keypair(),
    Phone = enable(?PHONE, [key_field(Pub)]),
    Bob = <<"bob@example.com">>,
    Laptop = j(?LAPTOP),
    Send = fun(Pkt, State) -> mod_apush:user_send_packet({Pkt, State#{jid => xmpp:get_from(Pkt)}}) end,
    %% ann writes on the laptop, then the phone's own app reads the chat:
    %% the laptop's time stands (one slot for the account lost it)
    Send(msg(?LAPTOP, Bob, chat, <<"hi">>, []), #{}),
    Send(displayed(?PHONE, Bob), #{}),
    ?assertEqual([], pushes([Phone], msg(?BOB, <<"1">>))),
    %% typing on the laptop
    fresh(),
    Send(msg(?LAPTOP, Bob, chat, <<>>, [chatstate(<<"composing">>)]), #{}),
    ?assertEqual([], pushes([Phone], msg(?BOB, <<"2">>))),
    fresh(),
    Send(msg(?LAPTOP, Bob, chat, <<>>, [chatstate(<<"paused">>)]), #{}),
    ?assertEqual([], pushes([Phone], msg(?BOB, <<"3">>))),
    %% a reaction
    fresh(),
    Send(msg(?LAPTOP, Bob, chat, <<"+1">>, [el(<<"reactions">>, <<"urn:xmpp:reactions:0">>, [{<<"id">>, <<"m">>}], [])]), #{}),
    ?assertEqual([], pushes([Phone], msg(?BOB, <<"4">>))),
    %% what a client sends by itself: a receipt, <inactive/>, <gone/>, a
    %% sealed signal (push review S4: from a session in use too, as
    %% libtacky seals the receipt of each incoming message)
    fresh(),
    Receipt = msg(?LAPTOP, Bob, chat, <<>>, [el(<<"received">>, <<"urn:xmpp:receipts">>, [{<<"id">>, <<"m">>}], [])]),
    [Send(P, St) || P <- [Receipt, msg(?LAPTOP, Bob, chat, <<>>, [chatstate(<<"inactive">>)]),
			  msg(?LAPTOP, Bob, chat, <<>>, [chatstate(<<"gone">>)]),
			  sealed_signal(?LAPTOP, Bob)],
		    St <- [#{csi_state => inactive}, #{csi_state => active}, #{}]],
    ?assertEqual(1, length(pushes([Phone], msg(?BOB, <<"5">>)))),
    ?assertEqual(1, length(pushes([Phone], msg(?BOB, <<"6">>)))),
    %% XEP-0352 (push review S3): the laptop's first <active/>, or one said
    %% again (as after every resumption), is nothing; inactive is nothing;
    %% inactive -> active is the user back at it
    %% (the owner, 2026-12-14) for the chat the session was last in only:
    %% a session in no chat yet holds nothing
    fresh(),
    ?assertEqual(#{jid => Laptop, apush_csi => active},
		 mod_apush:csi_activity(mod_apush:csi_activity(#{jid => Laptop}, inactive), active)),
    ?assertEqual(1, length(pushes([Phone], msg(?BOB, <<"6a">>)))),
    {_, InBob} = Send(msg(?LAPTOP, Bob, chat, <<>>, [chatstate(<<"composing">>)]), #{}),
    ?assertEqual(Bob, maps:get(apush_chat, InBob)),
    fresh(),
    L = #{jid => Laptop, apush_chat => Bob},
    S0 = mod_apush:csi_activity(L, active),
    ?assertEqual(L#{apush_csi => active}, S0),
    S1 = mod_apush:csi_activity(S0, active),
    ?assertEqual(1, length(pushes([Phone], msg(?BOB, <<"7">>)))),
    S2 = mod_apush:csi_activity(S1, inactive),
    ?assertEqual(L#{apush_csi => inactive}, S2),
    ?assertEqual(1, length(pushes([Phone], msg(?BOB, <<"7a">>)))),
    S3 = mod_apush:csi_activity(S2, active),
    ?assertEqual([], pushes([Phone], msg(?BOB, <<"8">>))),
    %% the word survives a resumption: <active/> said again there is nothing,
    %% after <inactive/> it is the user
    fresh(),
    Resumed = mod_apush:c2s_copy_session(#{jid => Laptop}, S3),
    ?assertEqual(active, maps:get(apush_csi, Resumed)),
    mod_apush:csi_activity(Resumed, active),
    ?assertEqual(1, length(pushes([Phone], msg(?BOB, <<"8a">>)))),
    Back = mod_apush:csi_activity(mod_apush:c2s_copy_session(#{jid => Laptop}, S2), active),
    ?assertEqual(active, maps:get(apush_csi, Back)),
    ?assertEqual([], pushes([Phone], msg(?BOB, <<"8b">>))),
    ?assertEqual(Bob, maps:get(apush_chat, Back)),
    ?assertEqual(#{jid => Laptop}, mod_apush:c2s_copy_session(#{jid => Laptop}, #{})),
    ?assertEqual(#{}, mod_apush:csi_activity(#{}, active)),
    %% the phone's own activity holds nothing of its own
    fresh(),
    mod_apush:csi_activity(#{jid => j(?PHONE), apush_csi => inactive}, active),
    Send(msg(?PHONE, Bob, chat, <<>>, [chatstate(<<"composing">>)]), #{}),
    ?assertEqual(1, length(pushes([Phone], msg(?BOB, <<"9">>)))),
    %% a resource seen longer ago than the grace period goes when another
    %% is seen
    fresh(),
    Old = erlang:monotonic_time(millisecond) - 121000,
    ets_cache:update(apush_grace, {?ANN, Bob}, {ok, #{<<"old">> => Old}}, fun() -> ok end),
    Send(msg(?PHONE, Bob, chat, <<>>, [chatstate(<<"composing">>)]), #{}),
    ?assertMatch({ok, #{<<"phone">> := _}}, ets_cache:lookup(apush_grace, {?ANN, Bob})),
    ?assertNotMatch({ok, #{<<"old">> := _}}, ets_cache:lookup(apush_grace, {?ANN, Bob})),
    ?assertEqual(1, length(pushes([Phone], msg(?BOB, <<"10">>)))).

%% A message sent quietly (https://ns.another.im/hints/0, or XEP-0334's proposed
%% <no-notify/>) is pushed as any, its summary saying "silent": true; a
%% mention in a room stays a mention and is silent too. Nothing in the
%% clear says so.
silent() ->
    {Pub, Priv} = keypair(),
    Phone = enable(?PHONE, [key_field(Pub)]),
    Silent = el(<<"silent">>, ?HINTS, [], []),
    NoNotify = el(<<"no-notify">>, <<"urn:xmpp:hints">>, [], []),
    [Quiet] = pushes([Phone], msg(?BOB, ?PHONE, chat, <<"night">>, [Silent])),
    ?assertMatch(#{<<"kind">> := <<"message">>, <<"silent">> := true}, summary(Quiet, Priv)),
    ?assertEqual([<<"FORM_TYPE">>, <<"apushCollapse">>, <<"apushEncrypted">>],
		 lists:sort(maps:keys(notified(Quiet)))),
    [Hint] = pushes([Phone], msg(?BOB, ?PHONE, chat, <<"night">>, [NoNotify])),
    ?assertMatch(#{<<"silent">> := true}, summary(Hint, Priv)),
    %% OMEMO: the marker beside the <encrypted/>
    [Enc] = pushes([Phone], msg(?BOB, ?PHONE, chat, <<>>, [omemo(true), Silent])),
    ?assertMatch(#{<<"silent">> := true}, summary(Enc, Priv)),
    [Loud] = pushes([Phone], msg(?BOB, <<"day">>)),
    ?assertNot(maps:is_key(<<"silent">>, summary(Loud, Priv))),
    %% the marker in another namespace, or inside something, is not it
    [Other] = pushes([Phone], msg(?BOB, ?PHONE, chat, <<"x">>, [el(<<"silent">>, <<"urn:example">>, [], [])])),
    ?assertNot(maps:is_key(<<"silent">>, summary(Other, Priv))),
    %% a room's mention, sent quietly: both flags
    Room = enable(<<"ann@example.com/rooms">>, [key_field(Pub), {<<"apushMentionsOnly">>, [<<?ROOM/binary, " Ann">>]},
						{<<"apushNickMentions">>, [<<"1">>]}]),
    [Mention] = pushes([Room], groupchat(<<"carol">>, <<"Ann, tomorrow">>, [Silent])),
    ?assertMatch(#{<<"mention">> := true, <<"silent">> := true}, summary(Mention, Priv)),
    %% a quiet chat (libtacky#57): pushed, silent and quiet; its mention rings
    QuietReg = enable(<<"ann@example.com/quiet">>, [key_field(Pub),
						    {<<"apushQuiet">>, [<<"bob@example.com">>, <<?ROOM/binary, " Ann">>]}]),
    [Q1] = pushes([QuietReg], msg(?BOB, <<"later">>)),
    ?assertMatch(#{<<"quiet">> := true, <<"silent">> := true}, summary(Q1, Priv)),
    [Q2] = pushes([QuietReg], groupchat(<<"carol">>, <<"@Ann now">>, [reference(<<?ROOM/binary, "/Ann">>)])),
    ?assertMatch(#{<<"mention">> := true}, summary(Q2, Priv)),
    ?assertNot(maps:is_key(<<"silent">>, summary(Q2, Priv))),
    %% a muted chat stays muted
    Muted = enable(<<"ann@example.com/muted">>, [key_field(Pub), {<<"apushMuted">>, [<<"bob@example.com">>]}]),
    ?assertEqual([], pushes([Muted], msg(?BOB, ?PHONE, chat, <<"night">>, [Silent]))).

%% The whole path: an album is one push (its announcement), counted once;
%% its sources and caption, a poll's votes and results and a live
%% location's moves are none and leave the count as it is.
quiet_flow() ->
    {Pub, Priv} = keypair(),
    Phone = enable(?PHONE, [key_field(Pub)]),
    Url = <<"https://up.example.com/a.jpg">>,
    [Album] = pushes([Phone], msg(?BOB, ?PHONE, chat, <<>>, [sfs_share(<<"F1">>), sfs_share(<<"F2">>)])),
    ?assertMatch(#{<<"kind">> := <<"message">>, <<"count">> := 1}, summary(Album, Priv)),
    ?assertEqual([], pushes([Phone], msg(?BOB, ?PHONE, chat, Url, [oob(Url), attach_to(<<"A">>), sources(<<"F1">>)]))),
    ?assertEqual([], pushes([Phone], msg(?BOB, ?PHONE, chat, Url, [oob(Url), attach_to(<<"A">>), sources(<<"F2">>)]))),
    ?assertEqual([], pushes([Phone], msg(?BOB, ?PHONE, chat, <<"Holidays">>, [attach_to(<<"A">>), sfs_fallback()]))),
    [Poll] = pushes([Phone], msg(?BOB, ?PHONE, chat, <<"Lunch?">>, [poll()])),
    ?assertMatch(#{<<"count">> := 2}, summary(Poll, Priv)),
    ?assertEqual([], pushes([Phone], msg(?BOB, ?PHONE, chat, <<>>, [reactions()]))),
    [Geo] = pushes([Phone], msg(?BOB, ?PHONE, chat, <<"geo:1,2">>, [geoloc(), live([])])),
    ?assertMatch(#{<<"count">> := 3}, summary(Geo, Priv)),
    ?assertEqual([], pushes([Phone], msg(?BOB, ?PHONE, chat, <<"geo:1.1,2">>, [replace(<<"L">>), geoloc(), live([])]))),
    %% the hint: an OMEMO vote none, a hinted reply to her one
    ?assertEqual([], pushes([Phone], msg(?BOB, ?PHONE, chat, <<>>, [omemo(true), no_push(<<"vote">>)]))),
    [Reply] = pushes([Phone], msg(?BOB, ?PHONE, chat, <<>>, [omemo(true), no_push(<<"caption">>), reply(?ANN)])),
    ?assertMatch(#{<<"count">> := 4}, summary(Reply, Priv)),
    [Text] = pushes([Phone], msg(?BOB, <<"and you?">>)),
    ?assertMatch(#{<<"count">> := 5}, summary(Text, Priv)).

%% interop#9 S15, the user's ruling of 2026-11-09: in an OMEMO 2 chat
%% libtacky seals receipts, markers and reactions in the envelope when
%% both servers name https://ns.another.im/hints/0#sealed-signals. Such a signal (no
%% body beside the envelope) is no push and no count, from libtacky or
%% from Kaidan, whose messages carry a fallback body and are pushed and
%% counted as before; OMEMO 0.3 is as it was. Our own sealed <displayed/>
%% is not seen as a read (nor as a write): the XEP-0490 read position the
%% same read publishes starts the count over.
sealed_signals() ->
    {Pub, Priv} = keypair(),
    Me = <<"ann@example.com/sealer">>,
    Dave = <<"dave@example.com/kaidan">>,
    Phone = enable(Me, [key_field(Pub)]),
    [One] = pushes([Phone], omemo2_message(Dave, Me)),
    ?assertMatch(#{<<"kind">> := <<"message">>, <<"count">> := 1}, summary(One, Priv)),
    ?assertEqual([], pushes([Phone], sealed_signal(Dave, Me))),
    ?assertEqual([], pushes([Phone], msg(Dave, Me, chat, <<>>, [store(), omemo2(true)]))),
    [Two] = pushes([Phone], omemo2_message(Dave, Me)),
    ?assertMatch(#{<<"count">> := 2}, summary(Two, Priv)),
    %% OMEMO 0.3 with no body: pushed and counted as before
    [Three] = pushes([Phone], msg(Dave, Me, chat, <<>>, [omemo(true)])),
    ?assertMatch(#{<<"count">> := 3}, summary(Three, Priv)),
    %% ann's own sealed marker to dave: no read, the count goes on
    Acc = {sealed_signal(Me, <<"dave@example.com">>), #{jid => j(Me)}},
    ?assertEqual(Acc, mod_apush:user_send_packet(Acc)),
    [Four] = pushes([Phone], omemo2_message(Dave, Me)),
    ?assertMatch(#{<<"count">> := 4}, summary(Four, Priv)),
    %% the read position beside it starts it over
    MdsAcc = {mds(Me, <<"dave@example.com">>), #{jid => j(Me)}},
    ?assertEqual({element(1, MdsAcc), #{jid => j(Me), apush_chat => <<"dave@example.com">>}},
		 mod_apush:user_send_packet(MdsAcc)),
    timer:sleep(5),
    [Fresh] = pushes([Phone], omemo2_message(Dave, Me)),
    ?assertMatch(#{<<"count">> := 1}, summary(Fresh, Priv)).

%% The server's disco#info names the feature libtacky goes by before it
%% seals a signal; a node's does not, nor an error.
sealed_signals_feature() ->
    From = j(?PHONE),
    Host = j(?HOST),
    {result, Features} = ejabberd_hooks:run_fold(disco_local_features, ?HOST, empty,
						 [From, Host, <<>>, <<"en">>]),
    ?assert(lists:member(?SEALED, Features)),
    ?assertNot(lists:member(<<"https://ns.another.im/push/sealed-signals/0">>, Features)),
    ?assertEqual({result, [?SEALED, <<"x">>]},
		 mod_apush:disco_features({result, [<<"x">>]}, From, Host, <<>>, <<"en">>)),
    ?assertEqual({result, [?SEALED]},
		 mod_apush:disco_features(empty, From, Host, <<>>, <<"en">>)),
    ?assertEqual({result, [<<"x">>]},
		 mod_apush:disco_features({result, [<<"x">>]}, From, Host, <<"node">>, <<"en">>)),
    Error = {error, xmpp:err_item_not_found()},
    ?assertEqual(Error, mod_apush:disco_features(Error, From, Host, <<>>, <<"en">>)).

%% The account's own disco#info names what libtacky goes by before it
%% gives its server the key and the lists for a public App Server; nobody
%% else's look at the account does, nor a node's.
account_feature() ->
    Feature = <<"https://ns.another.im/push/apush/0">>,
    Ask = fun(From, Node) -> ejabberd_hooks:run_fold(disco_sm_features, ?HOST, empty, [j(From), j(?ANN), Node, <<"en">>]) end,
    Named = fun({result, Fs}) -> lists:member(Feature, Fs); (_) -> false end,
    ?assert(Named(Ask(?PHONE, <<>>))),
    ?assertNot(Named(Ask(?BOB, <<>>))),
    ?assertNot(Named(Ask(?PHONE, <<"node">>))),
    %% never the server's domain: a client lists every push feature of ours there
    ?assertNot(Named(ejabberd_hooks:run_fold(disco_local_features, ?HOST, empty, [j(?PHONE), j(?HOST), <<>>, <<"en">>]))),
    ?assertEqual({result, [Feature, <<"https://ns.another.im/push/sealed/0">>, <<"x">>]},
		 mod_apush:disco_account_features({result, [<<"x">>]}, j(?PHONE), j(?ANN), <<>>, <<"en">>)),
    Error = {error, xmpp:err_item_not_found()},
    ?assertEqual(Error, mod_apush:disco_account_features(Error, j(?PHONE), j(?ANN), <<>>, <<"en">>)).

no_grace() ->
    Phone = enable(<<"ann@nograce.example/phone">>, [{<<"apushCalls">>, [<<"also">>]}]),
    mod_apush:user_send_packet({msg(<<"ann@nograce.example/laptop">>, ?BOB, chat, <<"hi">>, []),
				#{jid => j(<<"ann@nograce.example/laptop">>)}}),
    ?assertEqual(1, length(pushes([Phone], msg(?BOB, <<"ann@nograce.example/phone">>, chat, <<"hi">>, [])))).

read_position() ->
    {Pub, Priv} = keypair(),
    Phone = enable(<<"ann@example.com/reader">>, [key_field(Pub)]),
    Carol = <<"carol@example.com/x">>,
    [_] = pushes([Phone], msg(Carol, <<"1">>)),
    [Two] = pushes([Phone], msg(Carol, <<"2">>)),
    ?assertMatch(#{<<"count">> := 2}, summary(Two, Priv)),
    %% a XEP-0490 read position for carol, published from another device
    Reader = j(<<"ann@example.com/reader">>),
    Mds = #iq{type = set, id = <<"r">>, from = Reader, to = j(?ANN),
	      sub_els = [#xmlel{name = <<"pubsub">>, attrs = [{<<"xmlns">>, ?NS_PUBSUB}],
				children = [el(<<"publish">>, ?NS_PUBSUB, [{<<"node">>, <<"urn:xmpp:mds:displayed:0">>}],
					       [el(<<"item">>, ?NS_PUBSUB, [{<<"id">>, <<"carol@example.com">>}], [])])]}]},
    ?assertEqual({Mds, #{jid => Reader, apush_chat => <<"carol@example.com">>}},
		 mod_apush:user_send_packet({Mds, #{jid => Reader}})),
    timer:sleep(5),
    [Fresh] = pushes([Phone], msg(Carol, <<"3">>)),
    ?assertMatch(#{<<"count">> := 1}, summary(Fresh, Priv)),
    %% a room: its messages counted, an edit, a retraction and a reaction
    %% neither pushed nor counted, and the read position another device
    %% publishes for it -- the item the room's bare JID, as libtacky
    %% publishes it -- starts its count over
    [_] = pushes([Phone], groupchat(<<"carol">>, <<"one">>, [])),
    ?assertEqual([], pushes([Phone], groupchat(<<"dora">>, <<"fixed">>, [replace(<<"X">>)]))),
    ?assertEqual([], pushes([Phone], groupchat(<<"dora">>, <<"This message was retracted.">>,
					       [retract(<<"urn:xmpp:message-retract:1">>)]))),
    ?assertEqual([], pushes([Phone], groupchat(<<"dora">>, <<>>, [reactions()]))),
    [RoomTwo] = pushes([Phone], groupchat(<<"carol">>, <<"two">>, [])),
    ?assertMatch(#{<<"count">> := 2, <<"nick">> := <<"carol">>}, summary(RoomTwo, Priv)),
    RoomRead = #iq{type = set, id = <<"rr">>, from = Reader, to = j(?ANN),
		   sub_els = [#xmlel{name = <<"pubsub">>, attrs = [{<<"xmlns">>, ?NS_PUBSUB}],
				     children = [el(<<"publish">>, ?NS_PUBSUB, [{<<"node">>, <<"urn:xmpp:mds:displayed:0">>}],
						    [el(<<"item">>, ?NS_PUBSUB, [{<<"id">>, ?ROOM}],
							[el(<<"displayed">>, <<"urn:xmpp:mds:displayed:0">>, [],
							    [el(<<"stanza-id">>, <<"urn:xmpp:sid:0">>,
								[{<<"id">>, <<"s2">>}, {<<"by">>, ?ROOM}], [])])])]),
						 el(<<"publish-options">>, ?NS_PUBSUB, [],
						    [xmpp:encode(form([{<<"FORM_TYPE">>, [<<"http://jabber.org/protocol/pubsub#publish-options">>]},
							   {<<"pubsub#persist_items">>, [<<"true">>]},
							   {<<"pubsub#access_model">>, [<<"whitelist">>]}]))])]}]},
    RoomAcc = {RoomRead, #{jid => Reader}},
    ?assertMatch({RoomRead, #{apush_chat := _}}, mod_apush:user_send_packet(RoomAcc)),
    timer:sleep(5),
    [RoomThree] = pushes([Phone], groupchat(<<"carol">>, <<"three">>, [])),
    ?assertMatch(#{<<"count">> := 1}, summary(RoomThree, Priv)).

%% A session going pending, as ejabberd_c2s runs the hook: what is pushed
%% is the call in the queue, else its message, else nothing.
pending() ->
    {Pub, Priv} = keypair(),
    {ID, _, _, _} = Shared = enable(<<"ann@example.com/pending">>, [key_field(Pub), {<<"apushCalls">>, [<<"also">>]}]),
    Receipt = msg(?BOB, ?PHONE, chat, <<>>, [el(<<"received">>, <<"urn:xmpp:receipts">>, [], [])]),
    Run = fun(Stanzas) ->
		  Q = lists:foldl(fun({N, P}, Acc) -> p1_queue:in({N, erlang:timestamp(), P}, Acc) end,
				  p1_queue:new(), lists:enumerate(Stanzas)),
		  Id = case get(apush_test_id) of
			   undefined -> ID;
			   Other -> Other
		       end,
		  State0 = #{push_enabled => true, push_session_id => Id, mgmt_queue => Q,
			     push_resume_timeout => undefined, push_wake_on_timeout => false,
			     jid => j(<<"ann@example.com/pending">>), lserver => ?HOST},
		  State = case get(apush_test_done) of
			      undefined -> State0;
			      Done -> State0#{apush_pushed => Done}
			  end,
		  ok = ejabberd_router:register_route(?PUSH, ?HOST),
		  ejabberd_hooks:run_fold(c2s_session_pending, ?HOST, State, []),
		  ?assertEqual(undefined, get(apush_queued)),
		  Got = collect(),
		  ejabberd_router:unregister_route(?PUSH),
		  Got
	  end,
    [Call] = Run([Receipt, msg(?BOB, <<"first">>), propose(?BOB)]),
    ?assertMatch(#{<<"kind">> := <<"call">>}, summary(Call, Priv)),
    [Message] = Run([Receipt, msg(?BOB, ?PHONE, chat, <<>>, [omemo(true)])]),
    ?assertMatch(#{<<"kind">> := <<"message">>}, summary(Message, Priv)),
    ?assertEqual([], Run([Receipt])),
    %% signals sealed in OMEMO 2 envelopes wake nothing
    ?assertEqual([], Run([sealed_signal(?BOB, ?PHONE), sealed_signal(?BOB, ?PHONE)])),
    %% a room's hinted message only when nothing else is there: the other
    %% is pushed; alone it is picked, and dropped by the filter
    Hinted = groupchat(<<"carol">>, <<>>, [omemo(true), no_push(<<"vote">>)]),
    [Later] = Run([Hinted, msg(?BOB, <<"later">>)]),
    ?assertMatch(#{<<"chat">> := <<"bob@example.com">>}, summary(Later, Priv)),
    ?assertEqual([], Run([Receipt, Hinted])),
    %% what was pushed already (marked by a later mod_push, or not
    %% acknowledged and pushed here) is not again
    Pushed = xmpp:put_meta(msg(?BOB, <<"seen">>), mod_push_notified, true),
    ?assertEqual([], Run([Receipt, Pushed])),
    put(apush_test_done, 2),
    ?assertEqual([], Run([Receipt, msg(?BOB, <<"unacked">>)])),
    erase(apush_test_done),
    %% a session without push is left alone
    ?assertEqual(#{}, mod_apush:c2s_session_pending(#{})),
    _ = Shared,
    pending_muted(Pub, Priv, Run).

%% A session's queue holds presences and iqs beside messages. Found live by
%% the app's emulator (2026-12-25): one of them there, and c2s_session_pending
%% crashed; ejabberd_hooks logs a crash and goes on without it, so the phone
%% was not pushed, nor its session marked away or held. So the hooks are
%% called here themselves, not through ejabberd_hooks.
any_stanza() ->
    {Pub, Priv} = keypair(),
    Full = <<"ann@example.com/anystanza">>,
    Fields = [key_field(Pub), {<<"apushCalls">>, [<<"also">>]}, {<<"apushSealed">>, [<<"1">>]}, {<<"apushMentionsOnly">>, [<<?ROOM/binary, " Ann">>]}],
    {ID, _, _, _} = Phone = enable(Full, Fields),
    Presence = #presence{from = j(?BOB), to = j(Full)},
    InRoom = #presence{from = j(?ROOM_CAROL), to = j(Full), sub_els = [#muc_user{items = [#muc_item{role = participant}]}]},
    Gone = #presence{type = unavailable, from = j(?ROOM_CAROL), to = j(Full), sub_els = [#muc_user{}]},
    Iq = #iq{type = get, id = <<"p">>, from = j(?HOST), to = j(Full), sub_els = [#ping{}]},
    Result = #iq{type = result, id = <<"r">>, from = j(?ANN), to = j(Full), sub_els = [el(<<"query">>, <<"urn:x">>, [], [])]},
    Others = [Presence, InRoom, Gone, Iq, Result],
    Queue = fun(Pkts) -> lists:foldl(fun({N, P}, A) -> p1_queue:in({N, erlang:timestamp(), P}, A) end, p1_queue:new(), lists:enumerate(Pkts)) end,
    Base = #{jid => j(Full), user => <<"ann">>, server => ?HOST, resource => <<"anystanza">>, lserver => ?HOST, lang => <<"en">>,
	     push_enabled => true, push_session_id => ID, apush_session => true, mgmt_state => pending,
	     mgmt_timeout => 300000, push_resume_timeout => 86400000, push_resume_timeout_orig => 300000, push_wake_on_timeout => false},
    Msg = (msg(?BOB, <<"hi">>))#message{to = j(Full)},
    Call = (propose(?BOB))#message{to = j(Full)},
    Line = (groupchat(<<"carol">>, <<"[e]">>, [omemo2(true), any(<<"1">>)]))#message{to = j(Full)},
    %% asleep with each beside them, in any place
    Asleep = fun(Pkts) ->
		     fresh(),
		     ejabberd_sm:del_user_info(<<"ann">>, ?HOST, <<"anystanza">>, apush_away),
		     St0 = Base#{mgmt_queue => Queue(Pkts)},
		     with_apushd(?HOST, fun() ->
			 St1 = mod_apush:c2s_session_pending(St0),
			 ?assertMatch(#{apush_away := true}, St1),
			 St2 = mod_push:c2s_session_pending(St1),
			 _ = mod_apush:c2s_session_pending_done(St2),
			 [maps:get(<<"id">>, summary(IQ, Priv)) || IQ <- collect()]
		     end)
	     end,
    ?assertEqual([], Asleep(Others)),
    ?assertEqual([Msg#message.id], Asleep(Others ++ [Msg])),
    ?assertEqual([Msg#message.id], Asleep([Msg | Others])),
    ?assertEqual([<<"call-1">>], Asleep([Presence, Iq, Msg, Call, InRoom])),
    ?assertEqual([Line#message.id], Asleep([Presence, Line, Iq])),
    %% each coming to it asleep, awake and held; resumed; not acknowledged;
    %% its session's end
    Every = Others ++ [Msg, Line, Call],
    with_apushd(?HOST, fun() ->
	[begin
	     St = Base#{mgmt_state => MgmtState, mgmt_queue => Queue([P]), mgmt_stanzas_out => 1},
	     {P1, St1} = mod_apush:user_receive_packet({P, St}),
	     {P2, St2} = mod_push:user_receive_packet({P1, St1}),
	     St3 = mod_apush:keep_session(St2, P2, ok),
	     St4 = mod_apush:kept_session(St3, P2, ok),
	     ?assertMatch(#{push_resume_timeout_orig := 300000}, St4),
	     St5 = mod_apush:c2s_handle_send(St4, P2, ok),
	     ?assertMatch({_, #{}}, mod_apush:c2s_filter_send({P2, St5})),
	     ?assertMatch(#{}, mod_apush:unacked(St5, 1)),
	     ?assertMatch(#{}, mod_apush:c2s_copy_session(#{jid => j(Full)}, St5)),
	     ?assertMatch(ok, mod_apush:session_closed(ID, j(Full), []))
	 end || P <- Every, MgmtState <- [pending, active]],
	collect()
    end),
    %% what the user sends, too
    [?assertMatch({_, #{}}, mod_apush:user_send_packet({P, #{jid => j(Full), lserver => ?HOST}}))
     || P <- [#presence{from = j(Full), to = j(?ANN)}, #presence{type = unavailable, from = j(Full), to = j(?ROOM_CAROL)},
	      #presence{from = j(Full), to = j(?ROOM_CAROL), sub_els = [#muc{}]}, Result, Msg]],
    _ = Phone.

%% A bookmark is remembered, that there is none is not (tests/push.sh,
%% 2026-12-25: a room bookmarked right after a line of it stayed silent for a
%% minute). Set anew or taken away it is forgotten, one user's alone.
bookmark_memory() ->
    Room = <<"fresh@conference.example.com">>,
    Node = <<"urn:xmpp:bookmarks:1">>,
    PEP = fun(U) -> {U, ?HOST, <<>>} end,
    Set = fun(U, Name) ->
		  {result, _} = mod_pubsub:publish_item(PEP(U), ?HOST, Node, jid:make(U, ?HOST), Room,
							[el(<<"conference">>, Node, [{<<"name">>, Name}], [])])
	  end,
    Name = fun(U) -> mod_apush:bookmark_name(<<U/binary, "@example.com">>, ?HOST, j(Room)) end,
    Known = fun(U) -> mod_apush:is_bookmarked(jid:make(U, ?HOST), Room) end,
    Kept = fun() -> lists:sort([A || {{A, R}, _, _} <- ets:tab2list(apush_bookmarks), R == Room]) end,
    ?assertNot(Known(<<"ann">>)),
    ?assertEqual([], Kept()),
    Set(<<"ann">>, <<"One">>),
    ?assert(Known(<<"ann">>)),
    ?assertEqual(<<"One">>, Name(<<"ann">>)),
    Set(<<"bob">>, <<"Bob's">>),
    ?assertEqual(<<"Bob's">>, Name(<<"bob">>)),
    ?assertEqual([<<"ann@example.com">>, <<"bob@example.com">>], Kept()),
    Set(<<"ann">>, <<"Two">>),
    ?assertEqual([<<"bob@example.com">>], Kept()),
    ?assertEqual(<<"Two">>, Name(<<"ann">>)),
    {result, _} = mod_pubsub:delete_item(PEP(<<"ann">>), Node, j(?ANN), Room, true),
    ?assertNot(Known(<<"ann">>)),
    ?assertEqual([<<"bob@example.com">>], Kept()),
    %% another node's item of that id is none of it
    {result, _} = mod_pubsub:publish_item(PEP(<<"bob">>), ?HOST, <<"urn:x:other">>, j(?BOB), Room, [el(<<"x">>, <<"urn:x">>, [], [])]),
    ?assertEqual([<<"bob@example.com">>], Kept()),
    ok = mod_apush:bookmark_gone(?HOST, Node, none, j(?BOB), Room),
    ?assertEqual([], Kept()),
    %% mod_account_quota's suite counts what bob keeps, in the same storage
    [{result, _} = mod_pubsub:delete_node(PEP(<<"bob">>), N, j(?BOB)) || N <- [Node, <<"urn:x:other">>]].

%% The pick follows the session's own mute lists: a muted chat's message,
%% or a mentions-only room's without a mention, does not stand for the
%% queue when one worth a push is behind it (S5); alone it is still picked
%% and dropped.
pending_muted(Pub, Priv, Run0) ->
    {ID, _, _, _} = enable(<<"ann@example.com/pending">>, <<"tok-muted">>,
			   [key_field(Pub), {<<"apushMuted">>, [<<"bob@example.com">>]},
			    {<<"apushMentionsOnly">>, [<<?ROOM/binary, " ann">>]}]),
    Run = fun(Stanzas) -> put(apush_test_id, ID), Run0(Stanzas) end,
    Real = msg(<<"dave@example.com/x">>, <<"real">>),
    [One] = Run([msg(?BOB, <<"muted">>), Real]),
    ?assertMatch(#{<<"chat">> := <<"dave@example.com">>}, summary(One, Priv)),
    [Two] = Run([groupchat(<<"carol">>, <<"chatter">>, []), Real]),
    ?assertMatch(#{<<"chat">> := <<"dave@example.com">>}, summary(Two, Priv)),
    [Three] = Run([msg(?BOB, <<"muted">>), groupchat(<<"carol">>, <<"look">>, [reference(<<"xmpp:", ?ANN/binary>>)])]),
    ?assertMatch(#{<<"chat">> := ?ROOM, <<"mention">> := true}, summary(Three, Priv)),
    ?assertEqual([], Run([msg(?BOB, <<"muted">>), groupchat(<<"carol">>, <<"chatter">>, [])])),
    erase(apush_test_id).

%% A message or call to a session with stream management, not
%% acknowledged when the check comes: pushed, once; acknowledged, or not
%% worth a push, nothing. The check is run here by hand, its timer
%% cancelled.
unacked() ->
    {Pub, Priv} = keypair(),
    Full = <<"ann@example.com/sm">>,
    {ID, _, _, _} = enable(Full, [key_field(Pub), {<<"apushCalls">>, [<<"also">>]}]),
    To = fun(M) -> M#message{to = j(Full)} end,
    Base = #{mgmt_state => active, mgmt_stanzas_out => 0, mgmt_queue => p1_queue:new(),
	     jid => j(Full), lserver => ?HOST, push_session_id => ID},
    %% what mod_stream_mgmt does before this hook: number and queue it
    Send = fun(St, Pkt) ->
		   N = maps:get(mgmt_stanzas_out, St) + 1,
		   St1 = St#{mgmt_stanzas_out => N,
			     mgmt_queue => p1_queue:in({N, erlang:timestamp(), Pkt}, maps:get(mgmt_queue, St))},
		   mod_apush:c2s_handle_send(St1, Pkt, ok)
	   end,
    Check = fun(St) ->
		    {N, _, TRef} = maps:get(apush_ack, St),
		    erlang:cancel_timer(TRef),
		    ok = ejabberd_router:register_route(?PUSH, ?HOST),
		    {stop, St1} = mod_apush:c2s_handle_info(St, {timeout, TRef, apush_ack}),
		    Got = collect(),
		    ejabberd_router:unregister_route(?PUSH),
		    ?assertNot(maps:is_key(apush_ack, St1)),
		    {N, St1, Got}
	    end,
    Hi = To(msg(?BOB, <<"hi">>)),
    S1 = Send(Base, Hi),
    {1, _, TRef1} = maps:get(apush_ack, S1),
    Left = erlang:read_timer(TRef1),
    ?assert(Left > 4000 andalso Left =< 5000),
    {1, S2, [IQ]} = Check(S1),
    ?assertMatch(#{<<"kind">> := <<"message">>, <<"chat">> := <<"bob@example.com">>}, summary(IQ, Priv)),
    ?assertEqual(Hi#message.id, maps:get(<<"id">>, summary(IQ, Priv))),
    ?assertEqual(1, maps:get(apush_pushed, S2)),
    %% a second message: only it is pushed, the first was
    S3 = Send(S2, To(msg(?BOB, <<"two">>))),
    {2, S4, [IQ2]} = Check(S3),
    ?assertMatch(#{<<"count">> := 2}, summary(IQ2, Priv)),
    %% acknowledged (mod_stream_mgmt dropped it from the queue): nothing
    S5 = Send(S4#{mgmt_queue => p1_queue:new()}, To(msg(?BOB, <<"three">>))),
    {3, S6, []} = Check(S5#{mgmt_queue => p1_queue:new()}),
    %% a call is checked sooner: the armed message check is moved up
    S7 = Send(S6, To(msg(?BOB, <<"four">>))),
    {_, Due7, TRef7} = maps:get(apush_ack, S7),
    S8 = Send(S7, To(propose(?BOB))),
    {5, Due8, TRef8} = maps:get(apush_ack, S8),
    ?assert(Due8 < Due7),
    ?assertEqual(false, erlang:read_timer(TRef7)),
    ?assert(erlang:read_timer(TRef8) =< 2000),
    %% and a message after it keeps the call's earlier check, covering both
    S9 = Send(S8, To(msg(?BOB, <<"five">>))),
    ?assertMatch({6, Due8, TRef8}, maps:get(apush_ack, S9)),
    {6, S10, Got} = Check(S9),
    ?assertEqual([<<"message">>, <<"call">>, <<"message">>],
		 [maps:get(<<"kind">>, summary(G, Priv)) || G <- Got]),
    %% not checked: a receipt, our own message, carbons, a room's echo of
    %% ours, a failed send, a held session, a session without stream
    %% management, a presence
    Receipt = To(msg(?BOB, ?PHONE, chat, <<>>, [el(<<"received">>, <<"urn:xmpp:receipts">>, [], [])])),
    Echo = (To(groupchat(<<"ann">>, <<"mine">>, [])))#message{meta = #{muc_sender_real_jid => j(?LAPTOP)}},
    [?assertNot(maps:is_key(apush_ack, Send(S10, P)))
     || P <- [Receipt, To(msg(?LAPTOP, <<"note to self">>)), Echo,
	      carbon(<<"sent">>, msg(?LAPTOP, ?BOB, chat, <<"x">>, [])),
	      carbon(<<"received">>, msg(?BOB, ?LAPTOP, chat, <<"x">>, []))]],
    ?assertEqual(S10, mod_apush:c2s_handle_send(S10, Hi, {error, closed})),
    ?assertEqual(S10#{mgmt_state => pending}, mod_apush:c2s_handle_send(S10#{mgmt_state => pending}, Hi, ok)),
    ?assertEqual(#{}, mod_apush:c2s_handle_send(#{}, Hi, ok)),
    ?assertEqual(S10, mod_apush:c2s_handle_send(S10, #presence{}, ok)),
    %% a room's message from another occupant is, with a presence and an
    %% iq result before it in the queue (mod_stream_mgmt queues every
    %% stanza sent) passed over
    Carol = (To(groupchat(<<"carol">>, <<"hello">>, [])))#message{meta = #{muc_sender_real_jid => j(<<"carol@example.com/x">>)}},
    S10b = Send(Send(S10, #presence{from = j(?BOB), to = j(Full)}),
		#iq{type = result, id = <<"185">>, from = j(?BOB), to = j(Full)}),
    ?assertNot(maps:is_key(apush_ack, S10b)),
    {9, S11, [_]} = Check(Send(S10b, Carol)),
    %% the check held for resumption by then: mod_push's, nothing here
    S12 = Send(S11, To(msg(?BOB, <<"six">>))),
    {10, _, []} = Check(S12#{mgmt_state => pending}),
    %% a late or foreign timer, other messages
    ?assertEqual({stop, S11}, mod_apush:c2s_handle_info(S11, {timeout, make_ref(), apush_ack})),
    ?assertEqual(S11, mod_apush:c2s_handle_info(S11, something)),
    %% a host without the module checks nothing
    ?assertEqual(0, mod_apush:unacked_ms(<<"not-a-host.example">>, message)),
    ?assertEqual(0, mod_apush:unacked_ms(?HOST, none)),
    %% the session's registration gone, or another client's: nothing
    {10, _, []} = Check(Send(S11#{push_session_id => {0, 0, 0}}, To(msg(?BOB, <<"seven">>)))),
    {TID, _, _, _} = third_party_enable(<<"ann@example.com/sm-other">>, form([{<<"secret">>, [<<"s">>]}])),
    {10, _, []} = Check(Send(S11#{push_session_id => TID}, To(msg(?BOB, <<"seven">>)))).

%% A session that never enabled push: the account's registrations that no
%% online session made, except for a chat message mod_mam archived (its
%% archive hook pushed them already).
unacked_free() ->
    {Pub, Priv} = keypair(),
    Full = <<"ann@nograce.example/calls">>,
    Bob = <<"bob@nograce.example/home">>,
    Push = <<"push.nograce.example">>,
    {ok, Old} = mod_push_mnesia:lookup_sessions(<<"ann">>, ?NOGRACE),
    [ok = mod_push_mnesia:delete_session(<<"ann">>, ?NOGRACE, I) || {I, _, _, _} <- Old],
    X = reg(<<"ann@nograce.example/messages">>, [key_field(Pub)]),
    {ok, _} = mod_push_mnesia:store_session(<<"ann">>, ?NOGRACE, erlang:timestamp(), j(Push), <<"free">>, X),
    State = #{mgmt_state => active, mgmt_stanzas_out => 1, jid => j(Full), lserver => ?NOGRACE},
    Run = fun(Pkt) ->
		  Q = p1_queue:in({1, erlang:timestamp(), Pkt}, p1_queue:new()),
		  ok = ejabberd_router:register_route(Push, ?NOGRACE),
		  mod_apush:unacked(State#{mgmt_queue => Q}, 1),
		  Got = collect(),
		  ejabberd_router:unregister_route(Push),
		  Got
	  end,
    M = msg(Bob, Full, chat, <<"hi">>, []),
    [IQ] = Run(M),
    ?assertMatch(#{<<"account">> := <<"ann@nograce.example">>}, summary(IQ, Priv)),
    ?assertEqual([], Run(xmpp:put_meta(M, mam_archived, true))),
    ?assertMatch([_], Run(xmpp:put_meta(msg(<<"room@conference.nograce.example/bob">>, Full, groupchat, <<"hi">>, []),
					mam_archived, true))),
    %% a registration whose session is online is that session's
    {_, _, _, _} = enable(<<"ann@nograce.example/online">>, [key_field(Pub)]),
    ?assertMatch([_], Run(msg(<<"carol@nograce.example/x">>, Full, chat, <<"again">>, []))).

%% push.<host> not connected (apushd restarting): the push is dropped, an
%% apush registration's and another client's alike, and both are kept; a
%% service elsewhere (over s2s) is not this module's to judge.
away() ->
    {Pub, _} = keypair(),
    {ID, _, _, _} = Alert = enable(<<"ann@example.com/away">>, [key_field(Pub)]),
    {ok, {TID, _, _, _} = Theirs} = mod_push_mnesia:store_session(<<"ann">>, ?HOST, erlang:timestamp(), j(?PUSH),
							   <<"away-other">>, form([{<<"secret">>, [<<"s">>]}])),
    mod_push:notify(<<"ann">>, ?HOST, [Alert, Theirs], msg(?BOB, <<"hi">>), recv),
    ?assertEqual([], collect()),
    timer:sleep(200),
    {ok, Left} = mod_push_mnesia:lookup_sessions(<<"ann">>, ?HOST),
    ?assert(lists:keymember(ID, 1, Left)),
    ?assert(lists:keymember(TID, 1, Left)),
    ?assert(mod_apush:is_away(?PUSH)),
    ?assertNot(mod_apush:is_away(?HOST)),
    ?assertNot(mod_apush:is_away(<<"p2.siacs.eu">>)),
    ?assertNot(mod_apush:is_away(<<"pushexample.com">>)),
    ok = ejabberd_router:register_route(?PUSH, ?HOST),
    ?assertNot(mod_apush:is_away(?PUSH)),
    ejabberd_router:unregister_route(?PUSH),
    ?assertEqual(drop, mod_apush:push_send_notification(
			 #iq{type = set, to = j(?PUSH), sub_els = [#pubsub{publish_options = undefined}]}, none)).

%% enabled: false on off.example. Another client's push goes out as mod_push
%% made it, through push.<host> too; ours goes to a foreign App Server that
%% way and not to push.<host>, where another server's may be; while
%% push.<host> is not connected nothing goes. Every registration is kept,
%% and nothing of ours is announced or decided.
turned_off() ->
    Host = <<"off.example">>, Push = <<"push.off.example">>,
    {Pub, _} = keypair(),
    Store = fun(N, Service, Node, Xdata) ->
		    {ok, R} = mod_push_mnesia:store_session(<<"ann">>, Host, misc:usec_to_now(1000000 * N), j(Service), Node, Xdata),
		    R
	    end,
    Other = form([{<<"secret">>, [<<"s">>]}]),
    Ours = form([key_field(Pub), {<<"apushAccount">>, [<<"ann@off.example">>]}, {<<"apushMuted">>, [<<"bob@example.com">>]},
		 {<<"pushModule">>, [<<"m">>]}, {<<"secret">>, [<<"s">>]}, {<<"apushTag">>, [<<"t">>]}]),
    Regs = [Store(1, Push, <<"other-here">>, Other), Store(2, <<"p2.siacs.eu">>, <<"other-there">>, Other),
	    Store(3, Push, <<"ours-here">>, Ours), Store(4, <<"p2.siacs.eu">>, <<"ours-there">>, Ours)],
    Ask = fun(Service, Xdata) ->
		  IQ = #iq{type = set, to = j(Service), sub_els = [#pubsub{publish_options = Xdata}]},
		  case ejabberd_hooks:run_fold(push_send_notification, Host, IQ, [none]) of
		      IQ -> as_it_was;
		      R -> R
		  end
	  end,
    ?assertEqual([drop, as_it_was, drop],
		 [Ask(S, X) || {S, X} <- [{Push, Other}, {<<"p2.siacs.eu">>, Other}, {Push, Ours}]]),
    %% ours at a foreign one: without what is this module's alone to know
    #iq{sub_els = [#pubsub{publish_options = #xdata{fields = Told}}]} = Ask(<<"p2.siacs.eu">>, Ours),
    ?assertEqual([<<"apushTag">>, <<"pushModule">>, <<"secret">>],
		 lists:sort([V || #xdata_field{var = V} <- Told, V /= <<"FORM_TYPE">>])),
    %% what another hook dropped stays dropped
    ?assertEqual(drop, mod_apush:push_send_notification_off(drop, none)),
    ok = ejabberd_router:register_route(Push, Host),
    ?assertEqual([as_it_was, drop, as_it_was], [Ask(S, X) || {S, X} <- [{Push, Other}, {Push, Ours}, {Push, undefined}]]),
    ejabberd_router:unregister_route(Push),
    mod_push:notify(<<"ann">>, Host, [R || {_, #jid{lserver = S}, _, _} = R <- Regs, S == Push], msg(?BOB, <<"hi">>), recv),
    ?assertEqual([], collect()),
    timer:sleep(200),
    {ok, Left} = mod_push_mnesia:lookup_sessions(<<"ann">>, Host),
    ?assertEqual(4, length(Left)),
    ?assertEqual(undefined, whereis(mod_apush:proc(Host))),
    Hooked = [H || H <- [user_send_packet, offline_message_hook, c2s_handle_send, disco_local_features, c2s_filter_send],
		   lists:any(fun(Fold) -> lists:member(mod_apush, tuple_to_list(Fold)) end,
			     [list_to_tuple(tuple_to_list(E)) || E <- try ets:lookup_element(hooks, {H, Host}, 2) catch _:_ -> [] end])],
    ?assertEqual([], Hooked).

-define(A_PHONE, <<"ann@example.com/aphone">>).
-define(A_LAPTOP, <<"ann@example.com/alaptop">>).

%% The same, but an apush registration's message or call is held (review
%% 2026-12-22 M4: an apushd restart lost every push of its window) and
%% sent once push.<host> is connected again: of the messages the latest per
%% chat, one the registration drops taking nobody's place; no wake-up.
away_held() ->
    {Pub, Priv} = keypair(),
    {_, _, Tok, _} = Phone = away_phone([{<<"apushMuted">>, [<<"dave@example.com">>]} | reads(Pub)]),
    calls_fresh(),
    Second = msg(?BOB, <<"second">>),
    [away_push(Phone, P) || P <- [msg(?BOB, <<"first">>), call(<<"held">>), Second, msg(?CAROL, <<"hi">>),
				  msg(<<"dave@example.com/x">>, <<"muted">>), none]],
    ?assertEqual([], collect()),
    %% a poll while still away keeps them
    timer:sleep(1300),
    Got = back(?HOST),
    ?assertEqual([Tok, Tok, Tok], tokens(Got)),
    Sent = [summary(IQ, Priv) || IQ <- Got],
    ?assertMatch([_], [S || #{<<"kind">> := <<"call">>, <<"id">> := <<"held">>} = S <- Sent]),
    ?assertEqual([{<<"bob@example.com">>, 2}, {<<"carol@example.com">>, 1}],
		 lists:sort([{C, N} || #{<<"kind">> := <<"message">>, <<"chat">> := C, <<"count">> := N} <- Sent])),
    ?assert(lists:member(Second#message.id, [maps:get(<<"id">>, S) || S <- Sent])),
    %% sent: nothing is held any more, and the call's end is told as ever
    ?assertEqual([], back(?HOST)),
    [End] = sends(?A_LAPTOP, jmi(<<"reject">>, ?A_LAPTOP, ?BOB, <<"held">>)),
    ?assertEqual(callend(<<"held">>, <<"elsewhere">>), untimed(End, Priv)).

%% A phone with no session answering, its registration.
away_phone(Fields) -> away_phone(?A_PHONE, Fields).
away_phone(Full, Fields) ->
    {ID, _, _, _} = Phone = enable(Full, Fields),
    pend(Full, ID),
    Phone.

%% A push of Pkt made while push.<host> is not connected.
away_push({_, _, _, X} = Client, Pkt) ->
    #jid{luser = U, lserver = S} = j(mod_apush:field(<<"apushAccount">>, X)),
    mod_push:notify(U, S, [Client], Pkt, recv).

%% push.Host is connected again: what reaches it in the next 1.7 s.
back(Host) ->
    with_apushd(Host, fun() -> timer:sleep(1400), collect() end).

%% What is held is decided again when it goes: not sent when the chat was
%% read or answered on another device, the chat muted, the call answered
%% or given up, or the phone's app opened meanwhile.
away_decided_again() ->
    {Pub, _} = keypair(),
    Phone = away_phone(reads(Pub)),
    session(?A_LAPTOP),
    calls_fresh(),
    Says = fun(Pkt) -> mod_apush:user_send_packet({Pkt, #{jid => j(?A_LAPTOP)}}), ets_cache:clear(apush_grace) end,
    %% answered on the laptop; and by a push still on its way then
    away_push(Phone, msg(?BOB, <<"x">>)),
    Says(msg(?A_LAPTOP, ?BOB, chat, <<"my answer">>, [])),
    Late = msg(?CAROL, <<"x">>),
    Says(mds(?A_LAPTOP, <<"carol@example.com">>)),
    away_push(Phone, Late#message{meta = #{apush_at => erlang:system_time(millisecond) - 1000}}),
    ?assertEqual([], back(?HOST)),
    %% calls: declined on the laptop, given up by the caller, ringing yet
    [away_push(Phone, call(Id)) || Id <- [<<"a1">>, <<"a2">>, <<"a3">>]],
    Says(jmi(<<"reject">>, ?A_LAPTOP, ?BOB, <<"a1">>)),
    ejabberd_hooks:run_fold(offline_message_hook, ?HOST, {bounce, jmi(<<"retract">>, ?BOB, ?ANN, <<"a2">>)}, []),
    %% another's word ends no call
    ejabberd_hooks:run_fold(offline_message_hook, ?HOST, {bounce, jmi(<<"retract">>, ?CAROL, ?ANN, <<"a3">>)}, []),
    ?assertMatch([_], back(?HOST)),
    %% muted meanwhile (the client enables again with the list, then goes)
    away_push(Phone, msg(?BOB, <<"y">>)),
    Muted = away_phone([{<<"apushMuted">>, [<<"bob@example.com">>]} | reads(Pub)]),
    ?assertEqual([], back(?HOST)),
    %% the app opened meanwhile: it has the message and the call itself
    away_push(Muted, msg(?CAROL, <<"z">>)),
    away_push(Muted, call(<<"a4">>)),
    enable(?A_PHONE, reads(Pub)),
    ?assertEqual([], back(?HOST)).

%% A call held past a minute and a message past deferred_max are dropped,
%% away still or not; a newer message pushed when the service is back
%% takes the held one's place.
away_overtaken() ->
    {Pub, Priv} = keypair(),
    Phone = away_phone(reads(Pub)),
    calls_fresh(),
    Aged = fun(#message{} = M, S) -> M#message{meta = #{apush_at => erlang:system_time(millisecond) - S * 1000}} end,
    away_push(Phone, Aged(call(<<"old">>), 59)),
    away_push(Phone, Aged(msg(?BOB, <<"old">>), 119)),
    timer:sleep(2300),
    ?assertEqual([], ets:tab2list(mod_apush:proc(?HOST))),
    ?assertEqual([], back(?HOST)),
    [begin
	 #jid{luser = U, lserver = S} = j(Full),
	 Client = away_phone(Full, reads(Pub)),
	 Old = msg(<<"bob@", S/binary, "/x">>, Full, chat, <<"1">>, []),
	 New = msg(<<"bob@", S/binary, "/x">>, Full, chat, <<"2">>, []),
	 away_push(Client, Old),
	 Got = with_apushd(S, fun() -> mod_push:notify(U, S, [Client], New, recv), timer:sleep(2400), collect() end),
	 ?assertEqual([New#message.id], [maps:get(<<"id">>, summary(IQ, Priv)) || IQ <- Got]),
	 ?assertEqual(read, mod_apush:position({marker, New#message.id},
					       mod_apush:pushed(<<U/binary, "@", S/binary>>, <<"bob@", S/binary>>)))
     end || Full <- [?A_PHONE, <<"ann@throttle.example/aphone">>]].

%% Many messages held go one after another, some 200 a second, when the
%% service is back; a call does not wait for them.
away_paced() ->
    {Pub, _} = keypair(),
    Phone = away_phone(reads(Pub)),
    calls_fresh(),
    [away_push(Phone, msg(<<"from", (integer_to_binary(N))/binary, "@example.net/x">>, <<"hi">>)) || N <- lists:seq(1, 400)],
    away_push(Phone, call(<<"p1">>)),
    ?assertEqual(1000, mod_apush:away_ms(?HOST, {call, <<"p1">>})),
    Waits = [mod_apush:away_ms(?HOST, <<"bob@example.com">>) || _ <- lists:seq(1, 500)],
    ?assert(lists:min(Waits) >= 1000),
    ?assert(lists:max(Waits) > 2000),
    ?assert(lists:max(Waits) =< 1000 + 401 * 5),
    with_apushd(?HOST, fun() ->
	timer:sleep(1200),
	Early = collect(0),
	?assertMatch([_], [IQ || IQ <- Early, maps:get(<<"apushKind">>, notified(IQ), none) == [<<"voip">>]]),
	?assert(length(Early) < 401),
	timer:sleep(2300),
	?assertEqual(401, length(Early) + length(collect()))
    end).

%% A window closing while the service is away: its trailing push waits.
away_window() ->
    {Pub, Priv} = keypair(),
    Phone = away_phone(<<"ann@throttle.example/aphone">>, reads(Pub)),
    M = fun(T) -> msg(<<"bob@throttle.example/x">>, <<"ann@throttle.example/aphone">>, chat, T, []) end,
    [_] = pushes([Phone], M(<<"1">>)),
    Second = M(<<"2">>),
    ?assertEqual([], pushes([Phone], Second)),
    timer:sleep(1500),
    [Got] = back(?THROTTLE),
    ?assertEqual(Second#message.id, maps:get(<<"id">>, summary(Got, Priv))).

%% A session going pending while the service is away: the queue's pick is
%% held (the call), not mod_push's; nothing when all was pushed before.
away_queue() ->
    {Pub, Priv} = keypair(),
    {ID, _, _, _} = enable(?A_PHONE, reads(Pub)),
    calls_fresh(),
    Pend = fun(Pkts, More) ->
		   Q = lists:foldl(fun({N, P}, A) -> p1_queue:in({N, erlang:timestamp(), P}, A) end,
				   p1_queue:new(), lists:enumerate(Pkts)),
		   ejabberd_hooks:run_fold(c2s_session_pending, ?HOST,
					   More#{jid => j(?A_PHONE), lserver => ?HOST, push_enabled => true,
						 push_session_id => ID, mgmt_queue => Q,
						 push_resume_timeout => undefined, push_wake_on_timeout => false}, []),
		   back(?HOST)
	   end,
    [Got] = Pend([msg(?BOB, <<"a">>), call(<<"q1">>)], #{}),
    ?assertMatch(#{<<"kind">> := <<"call">>, <<"id">> := <<"q1">>}, summary(Got, Priv)),
    ?assertEqual([], Pend([msg(?BOB, <<"b">>)], #{apush_pushed => 1})).

%% What a sender sets decides no push's shape (review 2026-12-22 M3):
%% apushd drops an envelope past 3072 characters and pushes without it,
%% so a name or a nick is cut to 128 characters and an id longer than
%% 128 bytes is left out.
capped_fields() ->
    {Pub, Priv} = keypair(),
    Phone = enable(?PHONE, [key_field(Pub)]),
    LongId = binary:copy(<<"i">>, 3000),
    Nick = el(<<"nick">>, <<"http://jabber.org/protocol/nick">>, [], [{xmlcdata, binary:copy(<<"Zé"/utf8>>, 300)}]),
    Stranger = (msg(<<"zed@example.net/x">>, ?PHONE, chat, <<"hi">>, [Nick, #stanza_id{by = j(?ANN), id = binary:copy(<<"7">>, 200)}]))#message{id = LongId},
    [P] = pushes([Phone], Stranger),
    S = summary(P, Priv),
    ?assertEqual(binary:copy(<<"Zé"/utf8>>, 64), maps:get(<<"claimed">>, S)),
    %% one line, nothing in it that turns the text or is not seen; joiners stay
    ?assertEqual(<<"Mom (work)">>, mod_apush:capped(<<"\x{200F} Mom\n\x{202E}(wo\x{200B}rk)\x{2069}\x{85}"/utf8>>)),
    ?assertEqual(<<"👩\x{200D}💻"/utf8>>, mod_apush:capped(<<"👩\x{200D}💻"/utf8>>)),
    ?assertEqual(<<>>, mod_apush:capped(<<"\x{2066}\t\x{2028}"/utf8>>)),
    ?assertEqual(undefined, mod_apush:capped(<<255>>)),
    %% a long address keeps its domain
    ?assertEqual(<<"zed@example.net">>, mod_apush:address(<<"zed@example.net">>)),
    ?assertEqual(<<(binary:copy(<<"z">>, 115))/binary, "…@example.net"/utf8>>,
		 mod_apush:address(<<(binary:copy(<<"z">>, 200))/binary, "@example.net">>)),
    ?assertEqual(<<"moc@example.net">>, mod_apush:address(<<"\x{2067}moc\x{2069}@example.net"/utf8>>)),
    LongHost = <<(binary:copy(<<"d">>, 200))/binary, ".example">>,
    ?assertEqual(<<"…@"/utf8, LongHost/binary>>, mod_apush:address(<<"z@", LongHost/binary>>)),
    ?assertEqual(LongHost, mod_apush:address(LongHost)),
    ?assertNot(maps:is_key(<<"id">>, S)),
    ?assertNot(maps:is_key(<<"archive_id">>, S)),
    [Room] = pushes([Phone], groupchat(binary:copy(<<"c">>, 300), <<"hi all">>, [])),
    ?assertEqual(binary:copy(<<"c">>, 128), maps:get(<<"nick">>, summary(Room, Priv))),
    %% a call's id, left empty; a room's nick in its private chat's address
    Calls = enable(?PHONE, reads(Pub)),
    [Call] = pushes([Calls], call(LongId)),
    ?assertMatch(#{<<"kind">> := <<"call">>, <<"id">> := <<>>}, summary(Call, Priv)),
    ?assertEqual([], pushes([Calls], msg(<<"room@conference.evil.example/", (binary:copy(<<"\\">>, 1000))/binary>>,
					 ?PHONE, chat, <<"x">>, [muc_user()]))),
    %% every field at its longest still fits: names and nicks of 128
    %% four-byte characters, one in a room's private chat's address too
    Emoji = binary:copy(<<"😀"/utf8>>, 200),
    Long = mod_apush:capped(Emoji),
    ?assertEqual(512, byte_size(Long)),
    Id = binary:copy(<<"i">>, 128),
    Most = #{v => 2, account => <<"a.rather.long.account.name@another.example">>,
	     chat => <<"a.long.room.name@conference.example.net/", Long/binary>>,
	     name => Long, id => Id, t => erlang:system_time(millisecond)},
    [begin
	 ?assertEqual({push, Sum}, mod_apush:sized({push, Sum})),
	 [Env] = mod_apush:values(<<"apushEncrypted">>, mod_apush:notification(reg([key_field(Pub)]), Sum)),
	 ?assert(byte_size(Env) =< 3072)
     end || Sum <- [Most#{kind => message, nick => Long, archive_id => Id, count => 100000,
			  mention => true, silent => true, quiet => true},
		    Most#{kind => call, chat => <<"zed@example.net">>, claimed => Long,
			  media => [<<"audio">>, <<"video">>]},
		    Most#{kind => subscribe, chat => <<"zed@example.net">>, name => <<"zed@example.net">>,
			  claimed => Long, status => binary:part(Emoji, 0, 800)}]],
    %% at the limit to the byte, and one past it
    Pad = fun(N) -> #{kind => message, account => <<"a">>, chat => <<"c">>, id => binary:copy(<<"p">>, N)} end,
    Fit = 2243 - iolist_size(json:encode(Pad(0))),
    ?assertEqual({push, Pad(Fit)}, mod_apush:sized({push, Pad(Fit)})),
    ?assertEqual(3072, byte_size(hd(mod_apush:values(<<"apushEncrypted">>,
						     mod_apush:notification(reg([key_field(Pub)]), Pad(Fit)))))),
    ?assertMatch({drop, _}, mod_apush:sized({push, Pad(Fit + 1)})),
    %% a claimed name goes before the push does
    ?assertEqual({push, Pad(Fit)}, mod_apush:sized({push, (Pad(Fit))#{claimed => <<"Mom">>}})),
    %% a real call from a caller with such a name
    BigNick = el(<<"nick">>, <<"http://jabber.org/protocol/nick">>, [], [{xmlcdata, Emoji}]),
    #message{sub_els = CallEls} = Ring = call(Id),
    [Rung] = pushes([Calls], Ring#message{from = j(<<"zed@example.net/x">>), sub_els = CallEls ++ [BigNick]}),
    ?assertMatch(#{<<"id">> := Id, <<"name">> := <<"zed@example.net">>, <<"claimed">> := Long}, summary(Rung, Priv)),
    %% an ordinary id stays
    [Plain] = pushes([Phone], msg(?BOB, <<"hi">>)),
    ?assertMatch(#{<<"id">> := <<"m-", _/binary>>}, summary(Plain, Priv)).

keepalive() ->
    {Pub, Priv} = keypair(),
    Alert = enable(?PHONE, [key_field(Pub)]),
    PushKit = enable(<<"ann@example.com/voip">>, [key_field(Pub), {<<"apushCalls">>, [<<"only">>]}]),
    [Wake] = pushes([Alert, PushKit], none),
    ?assertMatch(#{<<"kind">> := <<"wake">>}, summary(Wake, Priv)),
    ?assertMatch(#{<<"apushKind">> := [<<"wake">>]}, notified(Wake)),
    ?assertNot(maps:is_key(<<"apushCollapse">>, notified(Wake))).

%%--------------------------------------------------------------------
%% The sealed wake
%%--------------------------------------------------------------------
-define(T_ROOM, <<"room@conference.throttle.example">>).
-define(T_ROOM2, <<"other@conference.throttle.example">>).

%% The sender's sign: <mention any=''/> of the hints' namespace.
any(Value) -> el(<<"mention">>, ?HINTS, [{<<"any">>, Value}], []).

megolm() ->
    el(<<"event">>, <<"https://ns.another.im/megolm/0">>, [{<<"type">>, <<"m.room.encrypted">>}], [{xmlcdata, <<"{}">>}]).

sealed_fields(Pub) ->
    [key_field(Pub), {<<"apushSealed">>, [<<"1">>]}, {<<"apushCalls">>, [<<"also">>]},
     {<<"apushMentionsOnly">>, [<<R/binary, " Ann">> || R <- [?ROOM, ?MUX_ROOM, ?T_ROOM, ?T_ROOM2]]}].

%% A phone on throttle.example (a window of a second), its app gone.
sealed_phone(Pub) -> sealed_phone(?T_PHONE, Pub).
sealed_phone(Full, Pub) ->
    Phone = enable(Full, sealed_fields(Pub)),
    app_gone(Full),
    Phone.

app_gone(Full) ->
    #jid{luser = U, lserver = S, lresource = R} = j(Full),
    ejabberd_sm:set_user_info(U, S, R, apush_away, true).

%% An encrypted line of carol's in Room, Els beside the envelope.
line(Room, Els) -> msg(<<Room/binary, "/carol">>, ?T_PHONE, groupchat, <<"[encrypted]">>, [omemo2(true) | Els]).

ids(IQs, Priv) -> [maps:get(<<"id">>, summary(IQ, Priv)) || IQ <- IQs].

windows() -> ets:tab2list(mod_apush:proc(?THROTTLE)).

%% The time of the window of the messages signed (Any) or not has come.
close_window(Any) ->
    [{Key, Ref, _, _}] = [W || {{_, {sealed, A}, _, _}, _, _, _} = W <- windows(), A == Any],
    whereis(mod_apush:proc(?THROTTLE)) ! {close, Key, Ref}.

%% The case list, which the other servers' modules share: unknown, a wake by
%% the window; signed, at once; loud, a message's push as ever; none.
sealed_cases() ->
    {Pub, Priv} = keypair(),
    Phone = enable(?PHONE, sealed_fields(Pub)),
    %% (the push is there when notify is back: no wait, there are many)
    Got = fun(Client, Pkt) ->
		  fresh(),
		  mod_push:notify(<<"ann">>, ?HOST, [Client], Pkt, recv),
		  case collect(0) of
		      [] -> none;
		      [IQ] ->
			  case summary(IQ, Priv) of
			      #{<<"kind">> := <<"sealed">>, <<"any">> := true} -> signed;
			      #{<<"kind">> := <<"sealed">>, <<"any">> := false} -> unknown;
			      #{<<"kind">> := <<"message">>} -> loud
			  end
		  end
	  end,
    B = <<"[encrypted]">>,
    Room = fun(Body, Els) -> groupchat(<<"carol">>, Body, Els) end,
    MentionsMe = reference(<<"xmpp:ann@example.com">>),
    Others = <<"all@conference.example.com/carol">>,
    Rows =
	[%% the encryption
	 {unknown, Room(B, [omemo2(true)])},
	 {none, Room(<<>>, [omemo2(true)])},
	 {none, Room(<<>>, [omemo2(true), any(<<"1">>)])},
	 {unknown, Room(B, [omemo(true)])},
	 {unknown, Room(<<>>, [omemo(true)])},
	 {none, Room(<<>>, [omemo(false)])},
	 {none, Room(B, [omemo(false)])},
	 {unknown, Room(B, [omemo2(true), omemo(true)])},
	 {unknown, Room(B, [megolm()])},
	 {none, Room(<<>>, [megolm()])},
	 {none, Room(B, [el(<<"openpgp">>, <<"urn:xmpp:openpgp:0">>, [], [])])},
	 {none, Room(<<"plain">>, [])},
	 {none, Room(<<"plain">>, [any(<<"1">>)])},
	 %% the sign
	 {signed, Room(B, [omemo2(true), any(<<"1">>), store()])},
	 {signed, Room(<<>>, [omemo(true), any(<<"1">>)])},
	 {signed, Room(B, [megolm(), any(<<"1">>)])},
	 {none, Room(B, [omemo2(true), any(<<"0">>)])},
	 {unknown, Room(B, [omemo2(true), any(<<"2">>)])},
	 {unknown, Room(B, [omemo2(true), any(<<>>)])},
	 {unknown, Room(B, [omemo2(true), el(<<"mention">>, ?HINTS, [], [])])},
	 {unknown, Room(B, [omemo2(true), el(<<"mention">>, <<"urn:x">>, [{<<"any">>, <<"1">>}], [])])},
	 %% what is no push otherwise
	 {none, Room(B, [omemo2(true), replace(<<"X">>)])},
	 {signed, Room(B, [omemo2(true), replace(<<"X">>), any(<<"1">>)])},
	 {none, Room(B, [omemo2(true), replace(<<"X">>), any(<<"0">>)])},
	 {none, Room(B, [omemo2(true), reactions()])},
	 {none, Room(B, [omemo2(true), retract(<<"urn:xmpp:message-retract:1">>)])},
	 {none, Room(B, [omemo2(true), no_push(<<"vote">>)])},
	 {signed, Room(B, [omemo2(true), no_push(<<"caption">>), any(<<"1">>)])},
	 {none, Room(B, [omemo2(true), attach_to(<<"A">>), sfs_fallback()])},
	 {none, Room(<<>>, [el(<<"received">>, <<"urn:xmpp:receipts">>, [], [])])},
	 {none, (Room(B, [omemo2(true)]))#message{type = error}},
	 %% our own, from another device
	 {none, groupchat(<<"Ann">>, B, [omemo2(true)])},
	 {none, groupchat(<<"Ann">>, B, [omemo2(true), any(<<"1">>)])},
	 %% a mention the server can read
	 {loud, Room(B, [omemo2(true), MentionsMe])},
	 {loud, Room(B, [omemo2(true), MentionsMe, any(<<"0">>)])},
	 {loud, Room(<<"Ann!">>, [MentionsMe])},
	 %% wrappers
	 {unknown, mucsub(Room(B, [omemo2(true)]))},
	 {signed, mucsub(Room(B, [omemo2(true), any(<<"1">>)]))},
	 {unknown, xml_mucsub(in_room_msg(?MUX_ROOM, <<"carol">>, B, [omemo2(true)]), [])},
	 {signed, xml_mucsub(in_room_msg(?MUX_ROOM, <<"carol">>, B, [megolm(), any(<<"1">>)]), [])},
	 {none, xml_mucsub(in_room_msg(?MUX_ROOM, <<"carol">>, B, [omemo2(true), any(<<"1">>)]), [own_copy()])},
	 {loud, mmn(in_room_msg(?MUX_ROOM, <<"carol">>, B, [omemo2(true)]), [])},
	 %% other chats: as ever
	 {loud, msg(Others, ?PHONE, groupchat, B, [omemo2(true), any(<<"1">>)])},
	 {loud, msg(Others, ?PHONE, groupchat, B, [omemo2(true), any(<<"0">>)])},
	 {none, msg(Others, ?PHONE, groupchat, B, [omemo2(true), replace(<<"X">>), any(<<"1">>)])},
	 {loud, omemo2_message(?BOB, ?PHONE)},
	 {loud, msg(?ROOM_CAROL, ?PHONE, chat, B, [omemo2(true), muc_user()])}],
    %% the rows that went otherwise: {row, wanted, got}
    Wrong = fun(Client, Wanted) ->
		    [T || {N, {Want0, Pkt}} <- lists:enumerate(Rows), Want <- [Wanted(Want0)],
			  {_, _, G} = T <- [{N, Want, Got(Client, Pkt)}], G /= Want]
	    end,
    ok = ejabberd_router:register_route(?PUSH, ?HOST),
    ?assertEqual([], Wrong(Phone, fun(Want) -> Want end)),
    %% who did not ask: as before, never the new kind
    Without = fun(Name) -> [F || {N, _} = F <- sealed_fields(Pub), N /= Name] end,
    Before = fun(loud) -> loud; (_) -> none end,
    ?assertEqual([], Wrong(enable(<<"ann@example.com/plain">>, Without(<<"apushSealed">>)), Before)),
    ?assertEqual([], Wrong(enable(<<"ann@example.com/zero">>, [{<<"apushSealed">>, [<<"0">>]} | Without(<<"apushSealed">>)]), Before)),
    %% a muted room, no key: nothing
    Signed = Room(B, [omemo2(true), any(<<"1">>)]),
    Muted = enable(<<"ann@example.com/muted">>, [{<<"apushMuted">>, [?ROOM]} | sealed_fields(Pub)]),
    ?assertEqual(none, Got(Muted, Signed)),
    ejabberd_router:unregister_route(?PUSH),
    NoKey = enable(<<"ann@example.com/nokey">>, Without(<<"apushEncryptionPublicKey">>)),
    fresh(),
    ?assertEqual([], pushes([NoKey], Signed)).

%% What goes out: the wake-up's kind and one field more, and the summary;
%% the keepalive's wake-up to the same registration as it was.
sealed_form() ->
    {Pub, Priv} = keypair(),
    Phone = enable(?PHONE, sealed_fields(Pub)),
    B = <<"[encrypted]">>,
    %% no bookmark, whatever a test before left
    _ = mod_pubsub:delete_node({<<"ann">>, ?HOST, <<>>}, <<"urn:xmpp:bookmarks:1">>, j(?ANN)),
    Signed = groupchat(<<"carol">>, B, [omemo2(true), any(<<"1">>)]),
    [S] = pushes([Phone], Signed),
    #{<<"t">> := T} = Summary = summary(S, Priv),
    ?assert(is_integer(T) andalso abs(T - erlang:system_time(millisecond)) < 60000),
    ?assertEqual(#{<<"v">> => 2, <<"kind">> => <<"sealed">>, <<"account">> => ?ANN, <<"id">> => Signed#message.id,
		   <<"any">> => true, <<"chat">> => ?ROOM, <<"t">> => T}, Summary),
    ?assertEqual(#{<<"FORM_TYPE">> => [<<"urn:xmpp:push:summary">>], <<"apushKind">> => [<<"wake">>],
		   <<"apushSealed">> => [<<"any">>]}, maps:remove(<<"apushEncrypted">>, notified(S))),
    ?assertNot(lists:member(<<"apushSealed">>, options(S))),
    %% the room's name in the user's bookmarks
    Conference = el(<<"conference">>, <<"urn:xmpp:bookmarks:1">>, [{<<"name">>, <<"Team">>}], []),
    {result, _} = mod_pubsub:publish_item({<<"ann">>, ?HOST, <<>>}, ?HOST, <<"urn:xmpp:bookmarks:1">>,
					   j(?ANN), ?ROOM, [Conference]),
    [N] = pushes([Phone], groupchat(<<"carol">>, B, [omemo2(true), any(<<"1">>)])),
    ?assertMatch(#{<<"name">> := <<"Team">>}, summary(N, Priv)),
    Unknown = groupchat(<<"carol">>, B, [omemo2(true)]),
    [U] = pushes([Phone], Unknown),
    ?assertEqual(#{<<"v">> => 2, <<"kind">> => <<"sealed">>, <<"account">> => ?ANN, <<"id">> => Unknown#message.id,
		   <<"any">> => false}, maps:remove(<<"t">>, summary(U, Priv))),
    ?assertEqual(#{<<"FORM_TYPE">> => [<<"urn:xmpp:push:summary">>], <<"apushKind">> => [<<"wake">>],
		   <<"apushSealed">> => [<<"1">>]}, maps:remove(<<"apushEncrypted">>, notified(U))),
    %% one length, signed or not, however long the names: 1024 bytes and the
    %% box's 61
    Size = fun(IQ) -> #{<<"apushEncrypted">> := [Env]} = notified(IQ), byte_size(base64:decode(Env)) end,
    Long = fun(Name, Id, To) ->
		   {result, _} = mod_pubsub:publish_item({<<"ann">>, ?HOST, <<>>}, ?HOST, <<"urn:xmpp:bookmarks:1">>, j(?ANN), ?ROOM,
							 [el(<<"conference">>, <<"urn:xmpp:bookmarks:1">>, [{<<"name">>, Name}], [])]),
		   [IQ] = pushes([Phone], (groupchat(<<"carol">>, B, [omemo2(true), any(<<"1">>)]))#message{id = Id, to = To}),
		   IQ
	   end,
    Quotes = binary:copy(<<"\"">>, 128),
    Emoji = binary:copy(<<"🦊"/utf8>>, 200),
    Longest = Long(Emoji, Quotes, j(?PHONE)),
    ?assertEqual([1085, 1085, 1085, 1085], [Size(IQ) || IQ <- [S, N, U, Longest]]),
    ?assertMatch(#{<<"id">> := Quotes, <<"chat">> := ?ROOM}, summary(Longest, Priv)),
    #{<<"name">> := Cut} = summary(Longest, Priv),
    ?assertMatch({0, _}, binary:match(Emoji, Cut)),
    ?assertEqual(0, byte_size(Cut) rem 4),
    %% a name cut on a character's boundary; the room left out when it is that
    Fit = fun(M) -> mod_apush:fitting(maps:merge(#{v => 2, kind => sealed, account => ?ANN}, M)) end,
    Tight = Fit(#{chat => binary:copy(<<"r">>, 800), name => Emoji}),
    ?assert(iolist_size(json:encode(Tight)) =< 1024),
    ?assertEqual(0, byte_size(maps:get(name, Tight)) rem 4),
    ?assertEqual([account, kind, v], lists:sort(maps:keys(Fit(#{chat => binary:copy(<<"r">>, 1100), name => Emoji})))),
    ?assertMatch({drop, _}, mod_apush:sized({push, #{kind => sealed, account => binary:copy(<<"a">>, 1100)}})),
    %% the keepalive's, and any other's, no longer than it is
    %% (the tests after this one count what ann stores)
    {result, _} = mod_pubsub:delete_node({<<"ann">>, ?HOST, <<>>}, <<"urn:xmpp:bookmarks:1">>, j(?ANN)),
    [W] = pushes([Phone], none),
    ?assertEqual(61 + iolist_size(json:encode(#{v => 2, kind => wake, account => ?ANN})), Size(W)),
    ?assertEqual(#{<<"v">> => 2, <<"kind">> => <<"wake">>, <<"account">> => ?ANN}, summary(W, Priv)),
    ?assertEqual(#{<<"FORM_TYPE">> => [<<"urn:xmpp:push:summary">>], <<"apushKind">> => [<<"wake">>]},
		 maps:remove(<<"apushEncrypted">>, notified(W))).

%% One wake for all rooms, at once; what comes in the window is one more at
%% its end, naming the newest; a window that ends empty is over.
sealed_window() ->
    {Pub, Priv} = keypair(),
    Phone = sealed_phone(Pub),
    with_apushd(?THROTTLE, fun() ->
	First = line(?T_ROOM, []),
	?assertEqual([First#message.id], ids(push_now([Phone], First), Priv)),
	?assertEqual([], push_now([Phone], line(?T_ROOM, []))),
	Newest = line(?T_ROOM2, []),
	%% a signed one does not wait for the window
	[Signed] = push_now([Phone], line(?T_ROOM, [any(<<"1">>)])),
	?assertMatch(#{<<"any">> := true}, summary(Signed, Priv)),
	mod_push:notify(<<"ann">>, ?THROTTLE, [Phone], Newest, recv),
	[Trailing] = window_end(),
	?assertEqual([Newest#message.id], ids([Trailing], Priv)),
	?assertMatch(#{<<"any">> := false}, summary(Trailing, Priv)),
	?assertEqual([], window_end()),
	?assertEqual([], windows()),
	?assertEqual(1, length(push_now([Phone], line(?T_ROOM, []))))
    end).

%% What is held goes with the read of its room on any device, with the
%% phone's connection (an enable, a resumption) and with its session active
%% at the window's end; the app in use ends the window too.
sealed_seen() ->
    {Pub, Priv} = keypair(),
    Phone = sealed_phone(Pub),
    Proc = mod_apush:proc(?THROTTLE),
    Laptop = <<"ann@throttle.example/laptop">>,
    Line = fun(Room) -> M = line(Room, []), mod_push:notify(<<"ann">>, ?THROTTLE, [Phone], M, recv), M#message.id end,
    %% a wake just gone, a line of T_ROOM held
    Again = fun() -> fresh(), First = Line(?T_ROOM), _ = Line(?T_ROOM), ?assertEqual([First], ids(collect(100), Priv)) end,
    Read = fun() -> mod_apush:user_send_packet({displayed(Laptop, ?T_ROOM), #{jid => j(Laptop)}}) end,
    with_apushd(?THROTTLE, fun() ->
	Again(),
	Read(),
	?assertEqual([], window_end()),
	?assertEqual([], windows()),
	%% another room's line still wakes
	Again(),
	Other = Line(?T_ROOM2),
	timer:sleep(5),
	Read(),
	?assertEqual([Other], ids(window_end(), Priv)),
	%% resumed: held no more, the window as it was
	Again(),
	mod_apush:c2s_copy_session(#{}, #{jid => j(?T_PHONE)}),
	sys:get_state(Proc),
	?assertMatch([{_, _, H, {sealed, 1, <<"phone">>}}] when H == #{}, windows()),
	?assertEqual([], window_end()),
	%% another device's connection changes nothing
	Again(),
	mod_apush:c2s_copy_session(#{}, #{jid => j(Laptop)}),
	?assertEqual(1, length(window_end())),
	%% the app in use: no window
	Again(),
	mod_apush:csi_activity(#{jid => j(?T_PHONE)}, inactive),
	?assertEqual(1, length(windows())),
	mod_apush:csi_activity(#{jid => j(?T_PHONE)}, active),
	sys:get_state(Proc),
	?assertEqual([], windows()),
	%% enabled anew, its session active from here on
	Again(),
	result = enable_in(?T_PHONE, <<"tok-", ?T_PHONE/binary>>, sealed_fields(Pub)),
	sys:get_state(Proc),
	?assertMatch([{_, _, H, _}] when H == #{}, windows()),
	ejabberd_sm:del_user_info(<<"ann">>, ?THROTTLE, <<"phone">>, apush_away),
	_ = Line(?T_ROOM),
	?assertEqual([], window_end()),
	?assertEqual([], windows()),
	%% the registration gone meanwhile
	app_gone(?T_PHONE),
	Again(),
	disabled = case disable_in(?T_PHONE, <<"tok-", ?T_PHONE/binary>>) of result -> disabled end,
	?assertEqual([], window_end())
    end).

%% The user in the room on another device: nothing at once, signed or not;
%% held on while they are there, sent when they are not.
sealed_grace() ->
    {Pub, Priv} = keypair(),
    Phone = sealed_phone(Pub),
    Laptop = <<"ann@throttle.example/laptop">>,
    session(Laptop),
    with_apushd(?THROTTLE, fun() ->
	mod_apush:user_send_packet({msg(Laptop, ?T_ROOM, groupchat, <<>>, [chatstate(<<"composing">>)]), #{jid => j(Laptop)}}),
	Unknown = line(?T_ROOM, []),
	?assertEqual([], push_now([Phone], Unknown)),
	Signed = line(?T_ROOM, [any(<<"1">>)]),
	?assertEqual([], push_now([Phone], Signed)),
	Held = fun() -> sys:get_state(mod_apush:proc(?THROTTLE)),
			lists:sort([{Any, maps:keys(H), Row} || {{_, {sealed, Any}, _, _}, _, H, {sealed, Row, _}} <- windows()]) end,
	?assertEqual([{false, [?T_ROOM], 0}, {true, [?T_ROOM], 0}], Held()),
	%% the laptop still there when the time comes: held on, no wake counted
	close_window(false),
	close_window(true),
	?assertEqual([], collect(300)),
	?assertEqual([{false, [?T_ROOM], 0}, {true, [?T_ROOM], 0}], Held()),
	%% and gone: looked at at once, no time waited for
	mod_apush:mark_away(#{jid => j(Laptop)}),
	?assertEqual(lists:sort([Unknown#message.id, Signed#message.id]), lists:sort(ids(collect(500), Priv)))
    end).

%% Ten wakes in a row, then a window of ten minutes.
sealed_row() ->
    ?assertEqual(60000, mod_apush:sealed_length(9, 60000)),
    ?assertEqual(600000, mod_apush:sealed_length(10, 60000)),
    ?assertEqual(900000, mod_apush:sealed_length(10, 900000)),
    {Pub, _} = keypair(),
    Phone = sealed_phone(Pub),
    Proc = mod_apush:proc(?THROTTLE),
    with_apushd(?THROTTLE, fun() ->
	?assertEqual(1, length(push_now([Phone], line(?T_ROOM, [])))),
	mod_push:notify(<<"ann">>, ?THROTTLE, [Phone], line(?T_ROOM, []), recv),
	%% as after nine
	sys:replace_state(Proc, fun({_, Tab} = State) ->
	    [{Key, Ref, Held, {sealed, 1, R}}] = ets:tab2list(Tab),
	    ets:insert(Tab, {Key, Ref, Held, {sealed, 9, R}}),
	    State
	end),
	?assertEqual(1, length(window_end())),
	?assertMatch([{_, _, _, {sealed, 10, _}}], windows()),
	?assertEqual([], push_now([Phone], line(?T_ROOM, []))),
	?assertEqual([], window_end())
    end),
    %% a full table: no window, no wake
    Tab = ets:new(full, [ordered_set]),
    ets:insert(Tab, [{{N}, ref, none, window} || N <- lists:seq(1, 10000)]),
    ?assertMatch({reply, hold, _},
		 mod_apush:handle_call({sealed, {a, {sealed, false}, {<<>>, ?THEIRS, <<>>}, n}, <<"r">>, {c, pkt}, now, 1000}, from, {?THROTTLE, Tab})),
    ets:delete(Tab),
    %% a window that is not there any more
    gen_server:cast(Proc, {unsent, nokey, noref}),
    ?assertMatch({_, _}, sys:get_state(Proc)),
    %% the process gone: no wake
    ?assertEqual(hold, mod_apush:sealed(<<"nowhere.example">>, {?ANN, {sealed, false}, p, n}, <<"r">>, line(?T_ROOM, []), now, 1000)).

%% Ten signed at once; the next are held until one is back (six minutes),
%% the newest then sent. Those with no sign draw from the same ten and leave
%% the last five; what they may not take is held too, not lost. At another
%% server's App Server five and two, and twelve minutes.
sealed_brake() ->
    {Pub, Priv} = keypair(),
    Phone = sealed_phone(Pub),
    Service = jid:tolower(j(<<"push.throttle.example">>)),
    {Account, Node} = {<<"ann@throttle.example">>, <<"tok-", ?T_PHONE/binary>>},
    Signed = fun() -> line(?T_ROOM, [any(<<"1">>)]) end,
    Wait = fun(Any) -> mod_apush:brake({Account, {sealed, Any}, Service, Node}) end,
    %% as if N wakes had gone just now
    Gone = fun(N) -> ets_cache:update(apush_brake, {Account, Service, Node}, {ok, mod_apush:now_ms() + N * 365000}, fun() -> ok end) end,
    with_apushd(?THROTTLE, fun() ->
	?assertEqual(10, length(lists:append([push_now([Phone], Signed()) || _ <- lists:seq(1, 10)]))),
	?assert(Wait(true) > 350000 andalso Wait(true) =< 365000),
	?assertEqual([], push_now([Phone], Signed())),
	Newest = Signed(),
	?assertEqual([], push_now([Phone], Newest)),
	Unknown = line(?T_ROOM, []),
	?assertEqual([], push_now([Phone], Unknown)),
	%% still no wake when the time was wrong: held on
	close_window(true),
	close_window(false),
	?assertEqual([], collect(300)),
	?assertEqual(2, length(windows())),
	%% one is back: the signed one's, none for the other
	Gone(9),
	close_window(true),
	close_window(false),
	?assertEqual([Newest#message.id], ids(collect(500), Priv)),
	%% five are back
	Gone(5),
	close_window(false),
	?assertEqual([], collect(300)),
	Gone(4),
	close_window(false),
	?assertEqual([Unknown#message.id], ids(collect(500), Priv)),
	?assert(Wait(false) > 0),
	?assertEqual(0, Wait(true)),
	%% at once too, only while more than five are there
	fresh(),
	Gone(5),
	?assertEqual([], push_now([Phone], line(?T_ROOM, []))),
	?assertEqual(1, length(push_now([Phone], Signed())))
    end),
    ?assertEqual({10, 365000}, mod_apush:brake_measure(<<"push.throttle.example">>)),
    ?assertEqual({5, 725000}, mod_apush:brake_measure(?THEIRS)),
    Theirs = fun(Any) -> {Account, {sealed, Any}, {<<>>, ?THEIRS, <<>>}, Node} end,
    [mod_apush:brake_take(Theirs(true)) || _ <- [1, 2]],
    ?assertEqual({0, true}, {mod_apush:brake(Theirs(true)), mod_apush:brake(Theirs(false)) > 0}),
    [mod_apush:brake_take(Theirs(true)) || _ <- [3, 4, 5]],
    ?assert(mod_apush:brake(Theirs(true)) > 700000).

%% A session going pending: a push the user hears of goes first, then a
%% signed line, then one with no sign.
sealed_pending() ->
    {Pub, Priv} = keypair(),
    {ID, _, _, _} = enable(?PHONE, sealed_fields(Pub)),
    Pend = fun(Pkts) ->
		   fresh(),
		   Q = lists:foldl(fun({N, P}, A) -> p1_queue:in({N, erlang:timestamp(), P}, A) end,
				   p1_queue:new(), lists:enumerate(Pkts)),
		   with_apushd(?HOST, fun() ->
		       ejabberd_hooks:run_fold(c2s_session_pending, ?HOST,
					       #{jid => j(?PHONE), lserver => ?HOST, push_enabled => true,
						 push_session_id => ID, mgmt_queue => Q,
						 push_resume_timeout => undefined, push_wake_on_timeout => false}, []),
		       ids(collect(), Priv)
		   end)
	   end,
    L = fun(Els) -> groupchat(<<"carol">>, <<"[encrypted]">>, [omemo2(true) | Els]) end,
    Nobody = L([any(<<"0">>)]),
    Unknown = L([]),
    Signed = L([any(<<"1">>), replace(<<"X">>)]),
    Bob = msg(?BOB, <<"hi">>),
    ?assertEqual([Bob#message.id], Pend([Nobody, Unknown, Signed, Bob])),
    ?assertEqual([Signed#message.id], Pend([Nobody, Unknown, Signed])),
    ?assertEqual([Unknown#message.id], Pend([Nobody, Unknown])),
    ?assertEqual([], Pend([Nobody])).

%% The push service away: held, one wake when it is back. Two accounts have
%% two windows. A session's second registration is woken by its own flag.
sealed_away() ->
    {Pub, Priv} = keypair(),
    Phone = sealed_phone(Pub),
    Host = ?THROTTLE,
    Notify = fun(M) -> mod_push:notify(<<"ann">>, Host, [Phone], M, recv) end,
    Notify(line(?T_ROOM, [])),
    timer:sleep(5),
    Last = line(?T_ROOM, []),
    Notify(Last),
    timer:sleep(1300),
    ?assertMatch([{_, _, #{?T_ROOM := _}, {sealed, _, _}}], windows()),
    with_apushd(Host, fun() -> ?assertEqual([Last#message.id], ids(collect(2500), Priv)) end),
    fresh(),
    EveFull = <<"eve@throttle.example/phone">>,
    Eve = sealed_phone(EveFull, Pub),
    with_apushd(Host, fun() ->
	?assertEqual(1, length(push_now([Phone], line(?T_ROOM, [])))),
	?assertEqual(1, length(push_now([Eve], (line(?T_ROOM, []))#message{to = j(EveFull)})))
    end),
    fresh(),
    Full = <<"ann@throttle.example/two">>,
    {ID, _, _, _} = enable(Full, <<"one">>, [key_field(Pub), {<<"apushMuted">>, [?T_ROOM]}]),
    result = enable_in(Full, <<"two">>, sealed_fields(Pub)),
    app_gone(Full),
    ?assertEqual([<<"two">>], tokens(to_offline(Full, ID, line(?T_ROOM, [])))),
    ?assertEqual([], to_offline(Full, ID, line(?T_ROOM, []))),
    with_apushd(Host, fun() -> ?assertEqual([<<"two">>], tokens(window_end())) end).

%% (review F of Prosody's, 1) A session goes pending with a contact's message
%% and a signed line. The message is the pick, and only deferred, the user
%% being in that chat on the laptop; read there, it never goes. The line's
%% wake goes by itself, at once. The same when the chat's window holds it.
sealed_beside() ->
    {Pub, Priv} = keypair(),
    {ID, _, _, _} = Client = enable(?T_PHONE, sealed_fields(Pub)),
    app_gone(?T_PHONE),
    Laptop = <<"ann@throttle.example/laptop">>,
    session(Laptop),
    Bob = <<"bob@throttle.example/home">>,
    Pend = fun(Pkts) ->
		   Q = lists:foldl(fun({N, P}, A) -> p1_queue:in({N, erlang:timestamp(), P}, A) end,
				   p1_queue:new(), lists:enumerate(Pkts)),
		   ejabberd_hooks:run_fold(c2s_session_pending, ?THROTTLE,
					   #{jid => j(?T_PHONE), lserver => ?THROTTLE, push_enabled => true,
					     push_session_id => ID, mgmt_queue => Q,
						 push_resume_timeout => undefined, push_wake_on_timeout => false}, []),
		   ?assertEqual(undefined, get(apush_beside)),
		   ids(collect(), Priv)
	   end,
    with_apushd(?THROTTLE, fun() ->
	mod_apush:user_send_packet({msg(Laptop, Bob, chat, <<>>, [chatstate(<<"composing">>)]), #{jid => j(Laptop)}}),
	timer:sleep(5),
	Line = line(?T_ROOM, [any(<<"1">>)]),
	?assertEqual([Line#message.id], Pend([t_msg(Bob, <<"deferred">>), Line])),
	mod_apush:user_send_packet({displayed(Laptop, <<"bob@throttle.example">>), #{jid => j(Laptop)}}),
	?assertEqual([], window_end()),
	%% a window open for bob's chat
	fresh(),
	[_] = push_now([Client], t_msg(Bob, <<"first">>)),
	timer:sleep(5),
	Unknown = line(?T_ROOM, []),
	?assertEqual([Unknown#message.id], Pend([Unknown, t_msg(Bob, <<"second">>)])),
	%% it goes: one push, as ever
	fresh(),
	timer:sleep(5),
	Loud = t_msg(Bob, <<"now">>),
	?assertEqual([Loud#message.id], Pend([line(?T_ROOM, [any(<<"1">>)]), Loud])),
	?assertEqual([], window_end())
    end).

%% (review F, 2) A line held because the user is in its room on another
%% device holds no other room's: a signed one goes at once, and so does the
%% first with no sign, which opens the window.
sealed_rooms_apart() ->
    {Pub, Priv} = keypair(),
    Phone = sealed_phone(Pub),
    Laptop = <<"ann@throttle.example/laptop">>,
    session(Laptop),
    with_apushd(?THROTTLE, fun() ->
	mod_apush:user_send_packet({msg(Laptop, ?T_ROOM, groupchat, <<>>, [chatstate(<<"composing">>)]), #{jid => j(Laptop)}}),
	[begin
	     ?assertEqual([], push_now([Phone], line(?T_ROOM, Els))),
	     Other = line(?T_ROOM2, Els),
	     ?assertEqual([Other#message.id], ids(push_now([Phone], Other), Priv))
	 end || Els <- [[any(<<"1">>)], []]],
	%% what waited waits on, and the window is one now
	?assertEqual([{false, [?T_ROOM], 1}, {true, [?T_ROOM], 0}],
		     lists:sort([{Any, maps:keys(H), Row} || {{_, {sealed, Any}, _, _}, _, H, {sealed, Row, _}} <- windows()])),
	?assertEqual([], push_now([Phone], line(?T_ROOM2, [])))
    end).

%% A session of ann's phone goes pending with Pkts in its queue.
queued(ID, Pkts) ->
    Q = lists:foldl(fun({N, P}, A) -> p1_queue:in({N, erlang:timestamp(), P}, A) end, p1_queue:new(), lists:enumerate(Pkts)),
    ejabberd_hooks:run_fold(c2s_session_pending, ?THROTTLE,
			    #{jid => j(?T_PHONE), lserver => ?THROTTLE, push_enabled => true, push_session_id => ID, mgmt_queue => Q,
						 push_resume_timeout => undefined, push_wake_on_timeout => false}, []).

%% (review F, A to C) One queue, a line of a room where nobody is and then
%% one of a room the user is in on the laptop: the second is only held, the
%% first goes. A newer line of a room, gone at once, leaves no older one of it
%% held. A window that opened with no wake lets another room's line through,
%% and the row of ten goes on.
sealed_queue() ->
    {Pub, Priv} = keypair(),
    {ID, _, _, _} = Phone = sealed_phone(Pub),
    Laptop = <<"ann@throttle.example/laptop">>,
    Busy = fun() ->
		   session(Laptop),
		   mod_apush:user_send_packet({msg(Laptop, ?T_ROOM, groupchat, <<>>, [chatstate(<<"composing">>)]), #{jid => j(Laptop)}}),
		   timer:sleep(5)
	   end,
    with_apushd(?THROTTLE, fun() ->
	[begin
	     fresh(),
	     Busy(),
	     Free = line(?T_ROOM2, Els),
	     queued(ID, Order([Free, line(?T_ROOM, Els)])),
	     ?assertEqual([Free#message.id], ids(collect(), Priv))
	 end || Els <- [[any(<<"1">>)], []], Order <- [fun(L) -> L end, fun lists:reverse/1]],
	%% held by the brake, or the push service away: whichever is first in
	%% the queue, its room read, the other is still told
	Service = {<<>>, <<"push.throttle.example">>, <<>>},
	[begin
	     fresh(),
	     [A, B] = [line(R, [any(<<"1">>)]) || R <- [?T_ROOM, ?T_ROOM2]],
	     case Why of
		 brake -> ets_cache:update(apush_brake, {<<"ann@throttle.example">>, Service, <<"tok-", ?T_PHONE/binary>>},
					   {ok, mod_apush:now_ms() + 3600000}, fun() -> ok end);
		 away -> ejabberd_router:unregister_route(<<"push.throttle.example">>)
	     end,
	     queued(ID, Order([A, B])),
	     ?assertEqual([], collect(50)),
	     mod_apush:user_send_packet({displayed(Laptop, Read), #{jid => j(Laptop)}}),
	     ets_cache:clear(apush_brake),
	     Why == away andalso ejabberd_router:register_route(<<"push.throttle.example">>, ?THROTTLE),
	     sys:get_state(mod_apush:proc(?THROTTLE)),
	     close_window(true),
	     Told = case Read of ?T_ROOM -> B; _ -> A end,
	     ?assertEqual([Told#message.id], ids(collect(300), Priv))
	 end || Why <- [brake, away], Order <- [fun(L) -> L end, fun lists:reverse/1], Read <- [?T_ROOM, ?T_ROOM2]],
	fresh(),
	Busy(),
	?assertEqual([], push_now([Phone], line(?T_ROOM, [any(<<"1">>)]))),
	app_gone(Laptop),	% (without a word: what is held stays)
	Newer = line(?T_ROOM, [any(<<"1">>)]),
	?assertEqual([Newer#message.id], ids(push_now([Phone], Newer), Priv)),
	close_window(true),
	?assertEqual([], collect(300)),
	fresh(),
	Busy(),
	?assertEqual([], push_now([Phone], line(?T_ROOM, []))),
	sys:replace_state(mod_apush:proc(?THROTTLE), fun({_, Tab} = State) ->
	    [{Key, Ref, Held, {sealed, 0, R}}] = ets:tab2list(Tab),
	    ets:insert(Tab, {Key, Ref, Held, {sealed, 10, R}}),
	    State
	end),
	close_window(false),
	?assertEqual([], collect(300)),
	?assertMatch([{_, _, _, {sealed, -10, _}}], windows()),
	Other = line(?T_ROOM2, []),
	?assertEqual([Other#message.id], ids(push_now([Phone], Other), Priv)),
	?assertMatch([{_, _, #{?T_ROOM := _}, {sealed, 11, _}}], windows())
    end).

%% Any order of what can happen, three rules: every line that wants a wake and
%% whose room was not read after it has one at last, its own or a later one;
%% no line has two, and none has one after its room was read. Among it: the brake on, the push service away.
sealed_orders() ->
    {Pub, Priv} = keypair(),
    {ID, _, _, _} = Phone = sealed_phone(Pub),
    Laptop = <<"ann@throttle.example/laptop">>,
    session(Laptop),
    Proc = mod_apush:proc(?THROTTLE),
    Rooms = [?T_ROOM, ?T_ROOM2],
    Any = fun(L) -> lists:nth(rand:uniform(length(L)), L) end,
    Line = fun() -> {Any(Rooms), Any([[any(<<"1">>)], [any(<<"1">>)], []])} end,
    Step = fun() -> case rand:uniform(13) of
			N when N =< 2 -> {line, Line()};
			N when N =< 6 -> {queue, [Line() || _ <- lists:seq(1, rand:uniform(4))]};
			7 -> {busy, Any(Rooms)};
			8 -> {read, Any(Rooms)};
			9 -> Any([gone, back]);
			10 -> close;
			11 -> braked;
			12 -> Any([away, here]);
			13 -> Any([away, free])
		    end
	   end,
    Laptops = fun(To, Els) -> mod_apush:user_send_packet({msg(Laptop, To, groupchat, <<>>, Els), #{jid => j(Laptop)}}) end,
    Push = <<"push.throttle.example">>,
    Here = fun() -> mod_apush:is_away(Push) andalso (ok = ejabberd_router:register_route(Push, ?THROTTLE)) end,
    Brake = fun(To) -> ets_cache:update(apush_brake, {<<"ann@throttle.example">>, {<<>>, Push, <<>>}, <<"tok-", ?T_PHONE/binary>>},
					To, fun() -> ok end) end,
    Close = fun() -> [whereis(Proc) ! {close, K, Ref} || {K, Ref, _, _} <- windows()] end,
    Settle = fun(Ms) -> sys:get_state(Proc), timer:sleep(10), sys:get_state(Proc), ids(collect(Ms), Priv) end,
    %% what a step does: the lines it brings, [{Room, Id}]
    Do = fun(M, {line, {Room, Els}}) ->
		 P = M(Room, Els), mod_push:notify(<<"ann">>, ?THROTTLE, [Phone], P, recv), [{Room, P#message.id}];
	    (M, {queue, Ls}) ->
		 Ps = [{Room, M(Room, Els)} || {Room, Els} <- Ls],
		 queued(ID, [P || {_, P} <- Ps]), [{Room, P#message.id} || {Room, P} <- Ps];
	    (_, {busy, Room}) -> Laptops(Room, [chatstate(<<"composing">>)]), [];
	    (_, {read, Room}) -> Laptops(Room, [el(<<"displayed">>, <<"urn:xmpp:chat-markers:0">>, [{<<"id">>, <<"m">>}], [])]), [];
	    (_, gone) -> mod_apush:mark_away(#{jid => j(Laptop)}), [];
	    (_, back) -> ejabberd_sm:del_user_info(<<"ann">>, ?THROTTLE, <<"laptop">>, apush_away), [];
	    (_, close) -> Close(), [];
	    (_, braked) -> Brake({ok, mod_apush:now_ms() + 3600000}), [];
	    (_, free) -> ets_cache:clear(apush_brake), [];
	    (_, away) -> ejabberd_router:unregister_route(Push), [];
	    (_, here) -> Here(), []
	 end,
    with_apushd(?THROTTLE, fun() ->
	[begin
	     rand:seed(exsss, {Run, 12, 25}),
	     fresh(),
	     app_gone(?T_PHONE),
	     Steps = [Step() || _ <- lists:seq(1, 5)],
	     Happened = [begin
			     timer:sleep(2),
			     Lines = Do(fun line/2, S),
			     {N, S, Lines, Settle(5)}
			 end || {N, S} <- lists:enumerate(Steps)],
	     %% the end: nobody anywhere, time enough for every hold
	     app_gone(Laptop),
	     Here(),
	     Last = lists:append([begin
				      ets_cache:clear(apush_brake),
				      Close(),
				      Settle(50)	% (a push made aside, on a busy machine)
				  end || _ <- [1, 2, 3]]),
	     Wakes = [{N, Id} || {N, _, _, Ids} <- Happened ++ [{99, 'end', [], Last}], Id <- Ids],
	     Untold = [{N, Id} || {N, _, Lines, _} <- Happened, {Room, Id} <- Lines,
				  not lists:any(fun({M, _}) -> M >= N end, Wakes),
				  not lists:any(fun({M, S, _, _}) -> M > N andalso S == {read, Room} end, Happened)],
	     Told = [Id || {_, Id} <- Wakes],
	     Late = [{M, Id} || {M, Id} <- Wakes, {N, _, Lines, _} <- Happened, {Room, I} <- Lines, I == Id,
				lists:any(fun({K, S, _, _}) -> K > N andalso K < M andalso S == {read, Room} end, Happened)],
	     ?assertEqual({Run, [], [], []}, {Run, Untold, Told -- lists:usort(Told), Late})
	 end || Run <- lists:seq(1, 40)]
    end).

%% (review F, 3; G, 1 and 8) Signed corrections to a session that does not
%% acknowledge: no registration is asked for as they are sent; at the check
%% one that is woken for them gets one wake for all, the newest line's, and
%% one that did not ask is as before: no push, its session not marked away.
sealed_not_asked() ->
    {Pub, Priv} = keypair(),
    Edit = fun(Room) -> msg(<<Room/binary, "/carol">>, ?PHONE, groupchat, <<"[encrypted]">>,
			    [omemo2(true), replace(<<"X">>), any(<<"1">>)]) end,
    Sent = fun(Full, Fields, Pkts) ->
		   {ID, _, _, _} = enable(Full, Fields),
		   erlang:trace_pattern({mod_push_mnesia, '_', '_'}, true, [call_count]),
		   St = lists:foldl(
			  fun(Pkt0, #{mgmt_stanzas_out := N, mgmt_queue := Q} = St0) ->
				  Pkt = Pkt0#message{to = j(Full)},
				  mod_apush:c2s_handle_send(St0#{mgmt_stanzas_out => N + 1,
								 mgmt_queue => p1_queue:in({N + 1, erlang:timestamp(), Pkt}, Q)}, Pkt, ok)
			  end, #{mgmt_state => active, mgmt_stanzas_out => 0, jid => j(Full), lserver => ?HOST,
				 mgmt_queue => p1_queue:new(), push_session_id => ID}, Pkts),
		   ?assertEqual([{call_count, 0}], [erlang:trace_info({mod_push_mnesia, F, A}, call_count) || {F, A} <- [{lookup_session, 3}]]),
		   {call_count, 0} = erlang:trace_info({mod_push_mnesia, lookup_sessions, 2}, call_count),
		   erlang:trace_pattern({mod_push_mnesia, '_', '_'}, false, [call_count]),
		   {_, _, TRef} = maps:get(apush_ack, St),
		   erlang:cancel_timer(TRef),
		   with_apushd(?HOST, fun() ->
		       {stop, St1} = mod_apush:c2s_handle_info(St, {timeout, TRef, apush_ack}),
		       {maps:get(apush_away, St1, false), ids(collect(), Priv)}
		   end)
	   end,
    Edits = [Edit(R) || R <- [?ROOM, ?ROOM, ?MUX_ROOM, ?ROOM, ?ROOM]],
    Unasked = lists:keydelete(<<"apushSealed">>, 1, sealed_fields(Pub)),
    ?assertEqual({true, [(lists:last(Edits))#message.id]}, Sent(<<"ann@example.com/asked">>, sealed_fields(Pub), Edits)),
    ?assertEqual({false, []}, Sent(<<"ann@example.com/notasked">>, Unasked, Edits)),
    %% beside another message: that one's push, for either
    fresh(),
    Hi = msg(?BOB, <<"hi">>),
    ?assertEqual({true, [Hi#message.id]}, Sent(<<"ann@example.com/asked">>, sealed_fields(Pub), [Hi | Edits])),
    fresh(),
    ?assertEqual({true, [Hi#message.id]}, Sent(<<"ann@example.com/notasked">>, Unasked, [Hi | Edits])).

%% (review F, 4 and 5) A room read on another device takes its line out of
%% what is held at once: neither a read forgotten since (the cache is full)
%% nor a line that seems newer than the read (the clock was set back) lets a
%% wake go. The brake's own time is monotonic.
sealed_read() ->
    {Pub, Priv} = keypair(),
    Phone = sealed_phone(Pub),
    Laptop = <<"ann@throttle.example/laptop">>,
    Ahead = fun(#message{meta = Meta} = M) -> M#message{meta = Meta#{apush_at => erlang:system_time(millisecond) + 3600000}} end,
    with_apushd(?THROTTLE, fun() ->
	[_] = push_now([Phone], line(?T_ROOM, [])),
	?assertEqual([], push_now([Phone], Ahead(line(?T_ROOM, [])))),
	Other = line(?T_ROOM2, []),
	mod_push:notify(<<"ann">>, ?THROTTLE, [Phone], Other, recv),
	mod_apush:user_send_packet({displayed(Laptop, ?T_ROOM), #{jid => j(Laptop)}}),
	sys:get_state(mod_apush:proc(?THROTTLE)),
	?assertMatch([{_, _, #{?T_ROOM2 := _} = H, _}] when map_size(H) == 1, windows()),
	ets_cache:clear(apush_read_at),
	?assertEqual([Other#message.id], ids(window_end(), Priv))
    end).

%% (review F, 6) An account has at most 20 windows open; past them a line
%% that would need one wakes nobody, a signed one still does. A registration
%% switched off leaves none.
sealed_share() ->
    {Pub, _} = keypair(),
    Tab = ets:new(share, [ordered_set]),
    Service = {<<>>, <<"push.throttle.example">>, <<>>},
    Ask = fun(Account, Any, N) ->
		  {reply, Reply, _} = mod_apush:handle_call({sealed, {Account, {sealed, Any}, Service, N}, <<"r">>, {?T_ROOM, pkt}, now, 100000},
							    from, {?THROTTLE, Tab}),
		  Reply
	  end,
    ?assertEqual(lists:duplicate(20, send) ++ [hold, hold], [Ask(<<"a@throttle.example">>, false, N) || N <- lists:seq(1, 22)]),
    ?assertEqual(20, ets:info(Tab, size)),
    ?assertMatch({reply, hold, _}, mod_apush:handle_call({sealed, {<<"a@throttle.example">>, {sealed, true}, Service, 24}, <<"r">>, {?T_ROOM, pkt}, {hold, 1000}, 100000},
							 from, {?THROTTLE, Tab})),
    ?assertEqual(20, ets:info(Tab, size)),
    ?assertEqual(send, Ask(<<"a@throttle.example">>, true, 23)),
    ?assertEqual(send, Ask(<<"b@throttle.example">>, false, 1)),
    ets:delete(Tab),
    Phone = sealed_phone(Pub),
    Tablet = sealed_phone(<<"ann@throttle.example/tablet2">>, Pub),
    Line = line(?T_ROOM, []),
    with_apushd(?THROTTLE, fun() ->
	[_, _] = push_now([Phone, Tablet], Line),
	?assertEqual([], push_now([Phone, Tablet], line(?T_ROOM, []))),
	?assertEqual(2, length(windows())),
	result = disable_in(?T_PHONE, <<"tok-", ?T_PHONE/binary>>),
	sys:get_state(mod_apush:proc(?THROTTLE)),
	?assertMatch([{{_, _, _, <<"tok-ann@throttle.example/tablet2">>}, _, _, _}], windows()),
	%% all of an App Server's, no node named
	mod_apush:disabled_here(?THROTTLE, <<"ann@throttle.example">>, Service, <<>>),
	sys:get_state(mod_apush:proc(?THROTTLE)),
	?assertEqual([], windows()),
	?assertEqual([], window_end())
    end).

%% (review G, 3) Held for this server's own push service, an hour at most,
%% and for no other name under its domain; and sealed wakes' windows leave
%% half of the host's table to the ordinary pushes.
sealed_away_end() ->
    {Pub, _} = keypair(),
    Tab = ets:new(away, [ordered_set]),
    At = fun(Ago) -> #message{meta = Meta} = M = line(?T_ROOM, []), M#message{meta = Meta#{apush_at => erlang:system_time(millisecond) - Ago}} end,
    Closed = fun(Service, Held) ->
		     Key = {<<"ann@throttle.example">>, {sealed, true}, {<<>>, Service, <<>>}, <<"n">>},
		     ets:insert(Tab, {Key, ref, Held, {sealed, 0, <<"phone">>}}),
		     {noreply, _} = mod_apush:handle_info({close, Key, ref}, {?THROTTLE, Tab}),
		     Left = [maps:keys(H) || {_, _, H, _} <- ets:tab2list(Tab)],
		     ets:delete_all_objects(Tab),
		     Left
	     end,
    Ours = <<"push.throttle.example">>,
    ?assertEqual([[?T_ROOM]], Closed(Ours, #{?T_ROOM => At(0), ?T_ROOM2 => At(3700000)})),
    ?assertEqual([], Closed(Ours, #{?T_ROOM => At(3700000)})),
    ?assertEqual([], Closed(<<"x.throttle.example">>, #{?T_ROOM => At(0)})),
    Ask = fun() -> element(2, mod_apush:handle_call({sealed, {<<"a@throttle.example">>, {sealed, false}, {<<>>, Ours, <<>>}, n}, <<"r">>,
						     {?T_ROOM, pkt}, now, 100000}, from, {?THROTTLE, Tab})) end,
    ets:insert(Tab, [{{N}, ref, none, window} || N <- lists:seq(1, 5000)]),
    ?assertEqual(hold, Ask()),
    ets:delete(Tab, {1}),
    ?assertEqual(send, Ask()),
    ets:delete(Tab),
    %% registered at a name nothing serves: nothing held
    Full = <<"ann@throttle.example/unserved">>,
    session(Full),
    X = reg(Full, sealed_fields(Pub)),
    mod_push:notify(<<"ann">>, ?THROTTLE, [{erlang:timestamp(), {<<>>, <<"x.throttle.example">>, <<>>}, <<"n">>, X}],
		    line(?T_ROOM, [any(<<"1">>)]), recv),
    ?assertEqual([], windows()).

%% (review G, 4 and 5) The database fails at the window's end: what was held
%% is held again, and goes later. A line put back does not take the place of
%% one that came after it.
sealed_again() ->
    {Pub, Priv} = keypair(),
    Full = <<"ann@example.com/again">>,
    Phone = sealed_phone(Full, Pub),
    Proc = mod_apush:proc(?HOST),
    Close = fun() -> [Proc ! {close, K, Ref} || {{_, {sealed, _}, _, _} = K, Ref, _, _} <- ets:tab2list(Proc)] end,
    Sql = fun(Q) -> {updated, _} = ejabberd_sql:sql_query(?HOST, Q) end,
    First = groupchat(<<"carol">>, <<"[encrypted]">>, [omemo2(true)]),
    Second = groupchat(<<"carol">>, <<"[encrypted]">>, [omemo2(true)]),
    with_apushd(?HOST, fun() ->
	?assertEqual([First#message.id], ids(push_now([Phone], First), Priv)),
	?assertEqual([], push_now([Phone], Second)),
	Sql(<<"ALTER TABLE apush_sibling RENAME TO apush_sibling_gone">>),
	Close(),
	?assertEqual([], collect(300)),
	Sql(<<"ALTER TABLE apush_sibling_gone RENAME TO apush_sibling">>),
	?assertMatch([{_, _, #{?ROOM := _}, {sealed, -1, _}}], ets:tab2list(Proc)),
	Close(),
	?assertEqual([Second#message.id], ids(collect(500), Priv))
    end),
    [{Key, _, _, _}] = ets:tab2list(Proc),
    At = fun(M, T) -> M#message{meta = #{apush_at => T}} end,
    Put = fun(M) -> hold = mod_apush:sealed(?HOST, Key, <<"again">>, M, {hold, 60000}, 60000) end,
    Now = erlang:system_time(millisecond),
    Put(At(Second, Now)),
    Put(At(First, Now - 1000)),
    Id = Second#message.id,
    ?assertMatch([{_, _, #{?ROOM := #message{id = Id}}, _}], ets:tab2list(Proc)).

%% (review G, a limit) mod_push_keepalive gives a sleeping session five
%% minutes instead of its day at the first message with a body. For a
%% session of ours only a loud push does; the day is not begun anew. Another
%% client's session as ever.
session_kept() ->
    {Pub, Priv} = keypair(),
    {ID, _, _, _} = Phone = enable(?T_PHONE, sealed_fields(Pub)),
    app_gone(?T_PHONE),
    Day = 86400000,
    Base = #{jid => j(?T_PHONE), lserver => ?THROTTLE, push_enabled => true, push_session_id => ID, apush_session => true,
	     push_resume_timeout => Day, push_wake_on_timeout => true, mgmt_timeout => 300000, mgmt_state => pending},
    Asleep = fun(State, Pkts) ->
		     Q = lists:foldl(fun({N, P}, A) -> p1_queue:in({N, erlang:timestamp(), P}, A) end,
				     p1_queue:new(), lists:enumerate(Pkts)),
		     TRef = erlang:start_timer(300000, self(), pending_timeout),
		     St = ejabberd_hooks:run_fold(c2s_session_pending, ?THROTTLE, State#{mgmt_queue => Q, mgmt_pending_timer => TRef}, []),
		     ?assertEqual(length(Pkts), p1_queue:len(maps:get(mgmt_queue, St))),
		     St
	     end,
    Gets = fun(State, Pkt) ->
		   {Pkt1, State1} = ejabberd_hooks:run_fold(user_receive_packet, ?THROTTLE, {Pkt, State}, []),
		   St = ejabberd_hooks:run_fold(c2s_handle_send, ?THROTTLE, State1, [Pkt1, ok]),
		   ?assertNot(maps:is_key(apush_kept, St)),
		   St
	   end,
    Held = fun(#{mgmt_timeout := T}) -> T end,
    Timer = fun(#{mgmt_pending_timer := TRef}) -> TRef end,
    Nobody = line(?T_ROOM, [any(<<"0">>)]),
    Loud = t_msg(<<"bob@throttle.example/x">>, <<"hi">>),
    with_apushd(?THROTTLE, fun() ->
	St0 = Asleep(Base, []),
	?assertEqual(Day, Held(St0)),
	%% nobody, a signed one (woken, silently), our own line: the day, its end where it was
	St1 = lists:foldl(fun(P, St) -> Gets(St, P) end, St0,
			  [Nobody, line(?T_ROOM, [any(<<"1">>)]), msg(<<?T_ROOM/binary, "/Ann">>, ?T_PHONE, groupchat, <<"mine">>, [])]),
	?assertEqual({Day, Timer(St0)}, {Held(St1), Timer(St1)}),
	%% a message the user hears of: five minutes, as ever
	?assertEqual(300000, Held(Gets(St1, Loud))),
	%% ... with a presence mod_client_state kept back sent just before it
	fresh(),
	{Loud1, St2} = ejabberd_hooks:run_fold(user_receive_packet, ?THROTTLE, {Loud, St1}, []),
	St3 = ejabberd_hooks:run_fold(c2s_handle_send, ?THROTTLE, St2, [#presence{from = j(<<"bob@throttle.example/x">>), to = j(?T_PHONE)}, ok]),
	?assertEqual(Day, Held(St3)),
	?assertEqual(300000, Held(ejabberd_hooks:run_fold(c2s_handle_send, ?THROTTLE, St3, [Loud1, ok]))),
	collect(100),
	%% (review G, second look, A) grown big it has five minutes, whoever's app: by its length
	Long = fun(N) -> lists:foldl(fun(I, A) -> p1_queue:in({I, erlang:timestamp(), Nobody}, A) end, p1_queue:new(), lists:seq(1, N)) end,
	?assertEqual(Day, Held(Gets(St0#{mgmt_queue => Long(1199)}, Nobody))),
	?assertEqual(300000, Held(Gets(St0#{mgmt_queue => Long(1200)}, Nobody))),
	?assertEqual([], collect(100)),
	?assertEqual(300000, Held(Asleep(Base, [Nobody || _ <- lists:seq(1, 1200)]))),
	%% ... or its memory, and then the phone is woken
	Big = lists:seq(1, 3000000),
	?assertEqual(300000, Held(Gets(St0, Nobody))),
	?assertEqual([#{<<"kind">> => <<"sealed">>, <<"account">> => <<"ann@throttle.example">>, <<"any">> => false}],
		     [maps:without([<<"t">>, <<"v">>], summary(IQ, Priv)) || IQ <- collect(100)]),
	?assertEqual(3000000, length(Big)),
	garbage_collect(),
	%% asleep with such a line in its queue
	fresh(),
	?assertEqual(Day, Held(Asleep(Base, [Nobody]))),
	?assertEqual(Day, Held(Asleep(Base, [line(?T_ROOM, [any(<<"1">>)])]))),
	fresh(),
	?assertEqual(300000, Held(Asleep(Base, [Nobody, Loud]))),
	%% another client's session
	Theirs = maps:remove(apush_session, Base),
	?assertEqual(300000, Held(Gets(Asleep(Theirs, []), Nobody))),
	?assertEqual(300000, Held(Asleep(Theirs, [Nobody]))),
	collect(100)
    end),
    %% its queue at a thousand: a wake with no line's id; one that did not ask none
    Full = fun(N, State) ->
		   Q = lists:foldl(fun(I, A) -> p1_queue:in({I, erlang:timestamp(), Nobody}, A) end, p1_queue:new(), lists:seq(1, N)),
		   mod_apush:c2s_handle_send(State#{mgmt_queue => Q}, Nobody, ok),
		   ?assertEqual(undefined, get(apush_full)),
		   [maps:without([<<"t">>, <<"v">>], summary(IQ, Priv)) || IQ <- collect(100)]
	   end,
    with_apushd(?THROTTLE, fun() ->
	?assertEqual([], Full(999, Base)),
	?assertEqual([#{<<"kind">> => <<"sealed">>, <<"account">> => <<"ann@throttle.example">>, <<"any">> => false}], Full(1000, Base)),
	?assertEqual([], Full(1001, Base)),
	%% counted by the brake as a line with no sign: the first five of ten
	?assertEqual([1, 1, 1, 1, 0], [length(Full(1000, Base)) || _ <- lists:seq(1, 5)]),
	ets_cache:clear(apush_brake),
	?assertEqual([], Full(1000, maps:remove(apush_session, Base))),
	{PlainID, _, _, _} = enable(<<"ann@throttle.example/plain">>, lists:keydelete(<<"apushSealed">>, 1, sealed_fields(Pub))),
	?assertEqual([], Full(1000, Base#{push_session_id => PlainID})),
	?assertEqual([], Full(1000, Base#{push_session_id => erlang:timestamp()}))
    end),
    ?assertEqual([], Full(1000, Base)),	% the push service away: lost
    with_apushd(?THROTTLE, fun() ->		% nor when the module's process is not there
	Proc = mod_apush:proc(?THROTTLE),
	Pid = whereis(Proc),
	unregister(Proc),
	try ?assertEqual([], Full(1000, Base)) after register(Proc, Pid) end
    end),
    %% whose a session is, by its last enable, and after a resumption
    Enable = fun(Fields, St) ->
		     IQ = #iq{type = set, id = <<"e">>, from = j(?T_PHONE), to = jid:remove_resource(j(?T_PHONE)),
			      sub_els = [xmpp:encode(#push_enable{jid = j(?THEIRS), node = <<"n">>, xdata = form(Fields)})]},
		     {_, St2} = mod_apush:user_send_packet({IQ, St}),
		     St2
	     end,
    Ours = Enable(sealed_fields(Pub), #{jid => j(?T_PHONE)}),
    ?assertMatch(#{apush_session := true}, Ours),
    ?assertMatch(#{apush_session := true}, mod_apush:c2s_copy_session(#{}, Ours)),
    ?assertNot(maps:is_key(apush_session, Enable([{<<"secret">>, [<<"s">>]}], Ours))),
    _ = Phone.

%%--------------------------------------------------------------------
%% A room's line and a phone without a session (CASES.md, 8)
%%--------------------------------------------------------------------
-define(DESK, <<"ann@example.com/desk">>).

%% ann's phone with Fields, its session ended; her only registration.
gone_phone(Full, Fields) ->
    {ok, Old} = mod_push_mnesia:lookup_sessions(<<"ann">>, ?HOST),
    [mod_push:delete_session(<<"ann">>, ?HOST, I) || {I, _, _, _} <- Old],
    {ID, _, _, _} = Phone = enable(Full, Fields),
    close(Full, ID),
    Phone.

%% The desktop's session, in Room under Nick as it entered: the state a
%% session has after the room's self-presence.
desk(Room, Nick) -> desk(?DESK, Room, Nick).
desk(Full, Room, Nick) ->
    session(Full),
    Self = #presence{from = j(<<Room/binary, "/", Nick/binary>>), to = j(Full),
		     sub_els = [#muc_user{items = [#muc_item{role = participant}], status_codes = [110]},
				#occupant_id{id = <<"annid">>}]},
    {_, State} = mod_apush:user_receive_packet({Self, enters(#{jid => j(Full), lserver => (j(Full))#jid.lserver}, Room, Nick)}),
    {_, In} = mod_apush:user_receive_packet({subject(Room, Full), State}),
    In.

%% The session of State sends its presence into Room.
enters(#{jid := JID} = State, Room, Nick) ->
    {_, State1} = mod_apush:user_send_packet({#presence{from = JID, to = j(<<Room/binary, "/", Nick/binary>>), sub_els = [#muc{}]}, State}),
    State1.

subject(Room, Full) ->
    #message{type = groupchat, from = j(Room), to = j(Full), subject = [#text{data = <<"news">>}]}.

%% Pkt reaches the session: what was pushed.
reaches(#{jid := JID} = State, Pkt) ->
    {_, _} = mod_apush:user_receive_packet({Pkt#message{to = JID}, State}),
    collect(200).

%% A line of Room's, stamped with the room's archive id.
stamped_line(Room, Nick, Body, Els) ->
    Id = integer_to_binary(erlang:unique_integer([positive])),
    msg(<<Room/binary, "/", Nick/binary>>, ?DESK, groupchat, Body, [#stanza_id{by = j(Room), id = Id} | Els]).

bookmark(Room) ->
    {result, _} = mod_pubsub:publish_item({<<"ann">>, ?HOST, <<>>}, ?HOST, <<"urn:xmpp:bookmarks:1">>, j(?ANN), Room,
					  [el(<<"conference">>, <<"urn:xmpp:bookmarks:1">>, [{<<"name">>, <<"Team">>}], [])]).

no_bookmarks() ->
    _ = mod_pubsub:delete_node({<<"ann">>, ?HOST, <<>>}, <<"urn:xmpp:bookmarks:1">>, j(?ANN)).

%% By level, with a desktop that merely stands in the room.
room_line() ->
    {Pub, Priv} = keypair(),
    no_bookmarks(),
    bookmark(?ROOM),
    Full = <<"ann@example.com/roomline">>,
    MentionsMe = reference(<<"xmpp:ann@example.com">>),
    Lines = [{<<"plain">>, []}, {<<"plain">>, [MentionsMe]}, {<<"[e]">>, [omemo2(true), any(<<"1">>)]},
	     {<<"[e]">>, [omemo2(true), any(<<"0">>)]}, {<<"[e]">>, [omemo2(true)]}],
    Got = fun(Fields) ->
		  gone_phone(Full, Fields),
		  Desk = desk(?ROOM, <<"Ann">>),
		  [begin
		       fresh(),
		       case [summary(IQ, Priv) || IQ <- reaches(Desk, stamped_line(?ROOM, <<"carol">>, B, Els))] of
			   [] -> none;
			   [#{<<"kind">> := <<"sealed">>, <<"any">> := Any}] -> {sealed, Any};
			   [#{<<"kind">> := <<"message">>, <<"chat">> := ?ROOM} = S] -> maps:get(<<"mention">>, S, loud)
		       end
		   end || {B, Els} <- Lines]
	  end,
    with_apushd(?HOST, fun() ->
	?assertEqual([loud, true, loud, loud, loud], Got([key_field(Pub)])),
	?assertEqual([none, true, {sealed, true}, none, {sealed, false}], Got(sealed_fields(Pub))),
	?assertEqual([none, true, none, none, none], Got(lists:keydelete(<<"apushSealed">>, 1, sealed_fields(Pub)))),
	?assertEqual([none, none, none, none, none], Got([key_field(Pub), {<<"apushMuted">>, [?ROOM]}])),
	%% another client's registration, one with a session: nothing of this rule's
	{ID, _, _, _} = enable(Full, [key_field(Pub)]),
	Desk = desk(?ROOM, <<"Ann">>),
	?assertEqual([], reaches(Desk, stamped_line(?ROOM, <<"carol">>, <<"x">>, []))),
	close(Full, ID),
	?assertEqual(1, length(reaches(Desk, stamped_line(?ROOM, <<"carol">>, <<"x">>, []))))
    end),
    no_bookmarks().

%% Our own line from any device, the room's history, what is no message, and
%% a room the phone's app does not know.
room_line_never() ->
    {Pub, _} = keypair(),
    no_bookmarks(),
    bookmark(?ROOM),
    gone_phone(<<"ann@example.com/roomnever">>, [key_field(Pub)]),
    Desk = desk(?ROOM, <<"Ann">>),
    Line = fun(Nick, Els) -> stamped_line(?ROOM, Nick, <<"x">>, Els) end,
    Delay = fun(From) -> #delay{from = j(From), stamp = {{2026, 12, 25}, {6, 0, 0}}} end,
    with_apushd(?HOST, fun() ->
	None = fun(Pkt) -> fresh(), ?assertEqual([], reaches(Desk, Pkt)) end,
	One = fun(Pkt) -> fresh(), ?assertEqual(1, length(reaches(Desk, Pkt))) end,
	One(Line(<<"carol">>, [])),
	%% ours: by the nick we entered under, the occupant id, the real address, the id we sent
	None(Line(<<"Ann">>, [])),
	None(Line(<<"Ann2">>, [#occupant_id{id = <<"annid">>}])),
	One(Line(<<"carol">>, [#occupant_id{id = <<"carolid">>}])),
	None((Line(<<"Ann2">>, []))#message{meta = #{muc_sender_real_jid => j(?LAPTOP)}}),
	fresh(),
	Sent = (Line(<<"Ann2">>, []))#message{id = <<"sent-1">>},
	mod_apush:user_send_packet({#message{type = groupchat, id = <<"sent-1">>, from = j(?LAPTOP), to = j(?ROOM), body = [#text{data = <<"x">>}]},
				    #{jid => j(?LAPTOP)}}),
	?assertEqual([], reaches(Desk, Sent)),
	%% history by the room's own delay; anybody else's says nothing
	None(Line(<<"carol">>, [Delay(?ROOM)])),
	%% as the session enters any delay is the history's, till the subject
	{_, New} = mod_apush:user_receive_packet({#presence{from = j(<<?ROOM/binary, "/Ann">>), to = j(?DESK), sub_els = [#muc_user{status_codes = [110]}]},
						  enters(#{jid => j(?DESK), lserver => ?HOST}, ?ROOM, <<"Ann">>)}),
	Old = Line(<<"carol">>, [Delay(?CAROL)]),
	fresh(),
	?assertEqual([], reaches(New, Old)),
	?assertEqual(1, length(reaches(New, Line(<<"carol">>, [])))),
	{_, Entered} = mod_apush:user_receive_packet({subject(?ROOM, ?DESK), New}),
	fresh(),
	?assertEqual(1, length(reaches(Entered, Old))),
	%% a new role is no new entering
	{_, Role} = mod_apush:user_receive_packet({#presence{from = j(<<?ROOM/binary, "/Ann">>), to = j(?DESK), sub_els = [#muc_user{status_codes = [110]}]}, Entered}),
	fresh(),
	?assertEqual(1, length(reaches(Role, Old))),
	%% a new nick (303, then the new one's presence) is ours at once, the old
	%% one no more, and no new entering; a refused one never
	Renamed = lists:foldl(fun(P, St) -> element(2, mod_apush:user_receive_packet({P, St})) end, Entered,
			      [#presence{type = unavailable, from = j(<<?ROOM/binary, "/Ann">>), to = j(?DESK),
					 sub_els = [#muc_user{items = [#muc_item{nick = <<"Anna">>}], status_codes = [110, 303]}]},
			       #presence{from = j(<<?ROOM/binary, "/Anna">>), to = j(?DESK), sub_els = [#muc_user{status_codes = [110]}]},
			       #presence{type = error, from = j(<<?ROOM/binary, "/carol">>), to = j(?DESK),
					 sub_els = [#muc{}, #stanza_error{type = cancel, reason = conflict}]}]),
	fresh(),
	?assertEqual([0, 1, 1, 1], [length(reaches(Renamed, stamped_line(?ROOM, N, <<"x">>, E)))
				    || {N, E} <- [{<<"Anna">>, []}, {<<"Ann">>, []}, {<<"carol">>, []}, {<<"carol">>, [Delay(?CAROL)]}]]),
	%% entering once more (the room restarted, no word that we left): history again
	fresh(),
	?assertEqual([], reaches(enters(Entered, ?ROOM, <<"Ann">>), Old)),
	%% a presence that only says away asks for none
	{_, Away} = mod_apush:user_send_packet({#presence{from = j(?DESK), to = j(<<?ROOM/binary, "/Ann">>), show = away}, Entered}),
	?assertEqual(Entered, Away),
	%% a place in a room is the session's to begin: nobody else adds one; no
	%% more than 500, no long id
	Stranger = #presence{from = j(<<"x@stranger.example/n">>), to = j(?DESK), sub_els = [#muc_user{status_codes = [110]}]},
	?assertEqual({Stranger, Entered}, mod_apush:user_receive_packet({Stranger, Entered})),
	Many = lists:foldl(fun(I, St) -> enters(St, <<"r", (integer_to_binary(I))/binary, "@conference.example.com">>, <<"n">>) end, Entered, lists:seq(1, 510)),
	?assertEqual(500, map_size(maps:get(apush_rooms, Many))),
	{_, #{apush_rooms := #{?ROOM := Place}}} =
	    mod_apush:user_receive_packet({#presence{from = j(<<?ROOM/binary, "/Ann">>), to = j(?DESK),
						     sub_els = [#muc_user{status_codes = [110]}, #occupant_id{id = binary:copy(<<"i">>, 129)}]}, Entered}),
	?assertMatch({<<"Ann">>, <<>>, _}, Place),
	%% presences of others, and no room's
	Others = [#presence{from = j(?ROOM_CAROL), sub_els = [#muc_user{}]}, #presence{from = j(?BOB)}],
	[?assertEqual({P, Entered}, mod_apush:user_receive_packet({P, Entered})) || P <- Others],
	One(Line(<<"carol">>, [Delay(<<"gateway.example.com">>)])),
	One(Line(<<"carol">>, [Delay(?ROOM_CAROL)])),
	%% no message, an error, a private message (its own way)
	None(stamped_line(?ROOM, <<"carol">>, <<>>, [])),
	None((Line(<<"carol">>, []))#message{type = error}),
	None(msg(?ROOM_CAROL, ?DESK, chat, <<"psst">>, [muc_user()])),
	%% a room neither bookmarked nor on a list
	Unknown = <<"large@conference.example.com">>,
	None(stamped_line(Unknown, <<"carol">>, <<"x">>, [])),
	None(stamped_line(Unknown, <<"carol">>, <<"x">>, [reference(<<"xmpp:ann@example.com">>)])),
	bookmark(Unknown),
	One(stamped_line(Unknown, <<"carol">>, <<"x">>, [])),
	%% left: its nick is ours no more
	Left = #presence{type = unavailable, from = j(<<?ROOM/binary, "/Ann">>), to = j(?DESK), sub_els = [#muc_user{status_codes = [110]}]},
	{_, Out} = mod_apush:user_receive_packet({Left, Desk}),
	bookmark(?ROOM),	% (the test's node keeps one item)
	fresh(),
	?assertEqual(1, length(reaches(Out, Line(<<"Ann">>, [])))),
	?assertMatch(#{apush_rooms := _}, mod_apush:c2s_copy_session(#{}, Desk))
    end),
    no_bookmarks().

%% Once per registration and line: two desktops, a wrapper beside; by the
%% room's own stanza-id, nobody else's; without one by sender and id.
room_line_once() ->
    {Pub, _} = keypair(),
    no_bookmarks(),
    bookmark(?ROOM),
    Phone = gone_phone(<<"ann@example.com/roomonce">>, [key_field(Pub)]),
    Desk = desk(?ROOM, <<"Ann">>),
    Lap = desk(?LAPTOP, ?ROOM, <<"Ann">>),
    with_apushd(?HOST, fun() ->
	fresh(),
	L = stamped_line(?ROOM, <<"carol">>, <<"x">>, []),
	?assertEqual([1, 0, 0], [length(reaches(S, L)) || S <- [Desk, Lap, Desk]]),
	?assertEqual([], push_now([Phone], mucsub(L))),
	L2 = stamped_line(?ROOM, <<"carol">>, <<"y">>, []),
	?assertEqual(1, length(push_now([Phone], mucsub(L2)))),
	?assertEqual([], reaches(Desk, L2)),
	%% a sender's own stanza-id in every line of his
	Same = fun(N) -> msg(?ROOM_CAROL, ?DESK, groupchat, <<"z">>, [#stanza_id{by = j(?ROOM_CAROL), id = <<"same">>}, el(<<"n">>, <<"urn:x">>, [{<<"n">>, N}], [])]) end,
	?assertEqual([1, 1], [length(reaches(Desk, Same(N))) || N <- [<<"1">>, <<"2">>]]),
	%% no id of the room's: sender and id
	Bare = msg(?ROOM_CAROL, ?DESK, groupchat, <<"z">>, []),
	?assertEqual([1, 0], [length(reaches(S, Bare)) || S <- [Desk, Lap]]),
	%% nor an id of the sender's: what is in it
	NoId = fun(B) -> (msg(?ROOM_CAROL, ?DESK, groupchat, B, []))#message{id = <<>>} end,
	?assertEqual([1, 0, 1, 0], [length(reaches(S, NoId(B))) || {S, B} <- [{Desk, <<"a">>}, {Lap, <<"a">>}, {Desk, <<"b">>}, {Lap, <<"b">>}]]),
	%% (a line that waited the grace period's full length is not too old)
	Age = fun(Ms) -> #message{meta = #{apush_at => erlang:system_time(millisecond) - Ms}} end,
	Key = {?ANN, ?ROOM, x, x},
	?assertEqual([false, true], [mod_apush:is_stale(?HOST, Key, Age(Ms)) || Ms <- [120500, 122000]])
    end),
    no_bookmarks().

%% The desktop used: held, then told if unread; read: nothing; its
%% connection dropped: at once.
room_line_used() ->
    {Pub, Priv} = keypair(),
    no_bookmarks(),
    bookmark(?ROOM),
    gone_phone(<<"ann@example.com/roomused">>, [key_field(Pub)]),
    Desk = desk(?ROOM, <<"Ann">>),
    Does = fun(Els) -> mod_apush:user_send_packet({msg(?DESK, ?ROOM, groupchat, <<>>, Els), #{jid => j(?DESK)}}) end,
    Line = fun() -> stamped_line(?ROOM, <<"carol">>, <<"x">>, []) end,
    with_apushd(?HOST, fun() ->
	fresh(),
	Does([chatstate(<<"composing">>)]),
	L = Line(),
	?assertEqual([], reaches(Desk, L)),
	mod_apush:mark_away(#{jid => j(?DESK)}),	% its connection drops
	?assertEqual([L#message.id], ids(collect(500), Priv)),
	?assertEqual(1, length(reaches(Desk, Line()))),
	ejabberd_sm:del_user_info(<<"ann">>, ?HOST, <<"desk">>, apush_away),
	fresh(),
	Does([chatstate(<<"composing">>)]),
	?assertEqual([], reaches(Desk, Line())),
	timer:sleep(5),
	Does([el(<<"displayed">>, <<"urn:xmpp:chat-markers:0">>, [{<<"id">>, <<"m">>}], [])]),
	mod_apush:mark_away(#{jid => j(?DESK)}),
	?assertEqual([], collect(500)),
	%% ... whatever time its sender writes into it, in our name too
	ejabberd_sm:del_user_info(<<"ann">>, ?HOST, <<"desk">>, apush_away),
	fresh(),
	Does([chatstate(<<"composing">>)]),
	Future = #delay{from = j(?ANN), stamp = {{2030, 1, 1}, {0, 0, 0}}},
	?assertEqual([], reaches(Desk, stamped_line(?ROOM, <<"carol">>, <<"x">>, [Future]))),
	timer:sleep(5),
	Does([el(<<"displayed">>, <<"urn:xmpp:chat-markers:0">>, [{<<"id">>, <<"m">>}], [])]),
	mod_apush:mark_away(#{jid => j(?DESK)}),
	?assertEqual([], collect(500)),
	ejabberd_sm:del_user_info(<<"ann">>, ?HOST, <<"desk">>, apush_away)
    end),
    no_bookmarks().

%% A desktop online outside the room gets the wrapper: decided for the phone
%% too, a room the phone need not know by a bookmark; its own-copy hint none.
%% The registrations not in mod_push's cache: looked up aside, not by the session.
room_line_outside() ->
    {Pub, Priv} = keypair(),
    no_bookmarks(),
    gone_phone(<<"ann@example.com/roomout">>, [key_field(Pub)]),
    session(?DESK),
    Desk = #{jid => j(?DESK), lserver => ?HOST},
    In = fun(Els) -> in_room_msg(?MUX_ROOM, <<"carol">>, <<"x">>, Els) end,
    with_apushd(?HOST, fun() ->
	fresh(),
	L = In([]),
	?assertEqual([L#message.id], ids(reaches(Desk, xml_mucsub(L, [])), Priv)),
	?assertEqual([], reaches(Desk, xml_mucsub(In([]), [own_copy()]))),
	fresh(),
	M = In([]),
	?assertEqual([M#message.id], ids(reaches(Desk, mucsub(M#message{from = j(?ROOM_CAROL)})), Priv)),
	%% (review G, 1) a stock client signs in: what mod_offline kept is old,
	%% by the delay the server put on the wrapper; anybody else's delay there is not
	Kept = fun(By) -> #message{sub_els = Els} = W = xml_mucsub(In([]), []), W#message{sub_els = [#delay{from = j(By), stamp = erlang:timestamp()} | Els]} end,
	?assertEqual([0, 1], [length(reaches(Desk, Kept(By))) || By <- [?HOST, ?MUX_ROOM]]),
	%% (review G, 3) the phone's session is there, its enable not yet
	session(<<"ann@example.com/roomout">>),
	fresh(),
	?assertEqual([], reaches(Desk, xml_mucsub(In([]), []))),
	%% (review G, 5) no table: told, twice rather than never
	ejabberd_sm:close_session(ejabberd_sm:get_session_sid(<<"ann">>, ?HOST, <<"roomout">>), <<"ann">>, ?HOST, <<"roomout">>),
	Twice = xml_mucsub(In([]), []),
	ets_cache:delete(apush_told),
	?assertEqual([1, 1], [length(reaches(Desk, Twice)) || _ <- [1, 2]]),
	ets_cache:new(apush_told, [{max_size, 100000}, {life_time, 600000}, {cache_missed, false}]),
	%% (what was looked up is in mod_push's cache now)
	?assertMatch({ok, [_ | _]}, ets_cache:lookup(push_cache, {<<"ann">>, ?HOST})),
	%% an account with none
	?assertEqual([], reaches(#{jid => j(?CAROL), lserver => ?HOST}, xml_mucsub(In([]), [])))
    end).

%% The same through mod_offline itself: a wrapper comes with nobody online,
%% the phone is told and mod_offline keeps it; a client without Bind 2 signs
%% in, is sent it, and the phone is told nothing more.
room_line_kept() ->
    {Pub, Priv} = keypair(),
    Olga = <<"olga@example.com">>,
    ok = ejabberd_auth:try_register(<<"olga">>, ?HOST, <<"secret">>),
    Full = <<"olga@example.com/phone">>,
    {ID, _, _, _} = enable(Full, [key_field(Pub)]),
    close(Full, ID),
    Line = in_room_msg(?MUX_ROOM, <<"carol">>, <<"late at night">>, []),
    with_apushd(?HOST, fun() ->
	ejabberd_router:route((xml_mucsub(Line, []))#message{to = j(Olga)}),
	?assertEqual([Line#message.id], ids(collect(500), Priv)),
	fresh(),	% (the night is over)
	Desk = <<"olga@example.com/desk">>,
	session(Desk),
	State = #{jid => j(Desk), user => <<"olga">>, server => ?HOST, resource => <<"desk">>, lserver => ?HOST, lang => <<"en">>},
	ejabberd_hooks:run_fold(c2s_self_presence, ?HOST, {#presence{from = j(Desk), to = j(Olga)}, State}, []),
	Sent = receive {route, #message{to = #jid{luser = <<"olga">>}} = M} -> M after 2000 -> none end,
	?assertMatch([#delay{from = #jid{lserver = ?HOST}}], xmpp:get_subtags(Sent, #delay{})),
	?assertEqual([], reaches(State, Sent)),
	%% one that comes now is told
	New = in_room_msg(?MUX_ROOM, <<"carol">>, <<"good morning">>, []),
	?assertEqual([New#message.id], ids(reaches(State, xml_mucsub(New, [])), Priv))
    end).

%% A room's history, sent as a session enters, not acknowledged in time or in
%% the queue of a session falling asleep: no new line (the app's emulator,
%% 2026-12-25: the desktop signed in, and the phone was woken for a mention
%% twenty minutes old). Plain, signed and encrypted; a new line behind it is
%% pushed alone. What the server kept is no news by another's session, and
%% is by the phone's own, which may never have been told.
room_history_unacked() ->
    {Pub, Priv} = keypair(),
    no_bookmarks(),
    bookmark(?ROOM),
    Fields = [key_field(Pub), {<<"apushSealed">>, [<<"1">>]}, {<<"apushMentionsOnly">>, [<<?ROOM/binary, " Ann">>, ?MUX_ROOM]}],
    Own = <<"ann@example.com/histown">>,
    gone_phone(<<"ann@example.com/histphone">>, Fields),
    By = fun(Who) -> #delay{from = j(Who), stamp = misc:usec_to_now(erlang:system_time(microsecond) - 20 * 60000000)} end,
    Line = fun(Body, Els) -> stamped_line(?ROOM, <<"carol">>, Body, Els) end,
    Signed = [omemo2(true), any(<<"1">>)],
    History = [Line(<<"Ann: look">>, [By(?ROOM)]), Line(<<"[e]">>, [By(?ROOM) | Signed]),
	       Line(<<"[e]">>, [By(?CAROL) | Signed])],	% (some rooms name the author)
    New = Line(<<"[e]">>, Signed),
    Late = in_room_msg(?MUX_ROOM, <<"carol">>, <<"[e]">>, Signed),
    Kept = begin #message{sub_els = Els} = W = xml_mucsub(Late, []), W#message{sub_els = [By(?HOST) | Els]} end,
    %% what the session is handed, numbered and queued as mod_stream_mgmt does
    Send = fun(Pkt0, St0) ->
		   {Pkt, St} = mod_apush:user_receive_packet({Pkt0#message{to = maps:get(jid, St0)}, St0}),
		   N = maps:get(mgmt_stanzas_out, St) + 1,
		   mod_apush:c2s_handle_send(St#{mgmt_stanzas_out => N,
						 mgmt_queue => p1_queue:in({N, erlang:timestamp(), Pkt}, maps:get(mgmt_queue, St))}, Pkt, ok)
	   end,
    Enters = fun(Jid, More) ->
		     St = enters(maps:merge(#{jid => j(Jid), lserver => ?HOST, mgmt_state => active, mgmt_stanzas_out => 0,
					      mgmt_queue => p1_queue:new()}, More), ?ROOM, <<"Ann">>),
		     lists:foldl(Send, St, History ++ [subject(?ROOM, Jid)])
	     end,
    Unacked = fun(St) ->
		      collect(),	% (what it was told of as it came)
		      fresh(),
		      mod_apush:unacked(St, maps:get(mgmt_stanzas_out, St)),
		      ids(collect(), Priv)
	      end,
    Sleeps = fun(St) ->
		     collect(),
		     fresh(),
		     ejabberd_hooks:run_fold(c2s_session_pending, ?HOST, St#{mgmt_state => pending}, []),
		     ids(collect(), Priv)
	     end,
    with_apushd(?HOST, fun() ->
	Desk = Enters(?DESK, #{}),
	?assertEqual([], Unacked(Desk)),
	?assertNot(maps:is_key(apush_ack, Desk)),
	?assertEqual([], Unacked(Send(Kept, Desk))),
	?assertEqual([New#message.id], Unacked(Send(New, Desk))),
	{ID, _, _, _} = enable(Own, Fields),
	Phone = Enters(Own, #{push_session_id => ID, push_enabled => true, apush_session => true, lang => <<"en">>,
			      push_resume_timeout => undefined, push_wake_on_timeout => false}),
	?assertEqual([], Unacked(Phone)),
	?assertEqual([], Sleeps(Phone)),
	?assertEqual([New#message.id], Sleeps(Send(New, Phone))),
	?assertEqual([Late#message.id], Sleeps(Send(Kept, Phone))),
	?assertEqual([Late#message.id], Unacked(Send(Kept, Phone))),
	%% and history that reaches it asleep
	fresh(),
	Asleep = enters(Phone#{mgmt_state => pending}, ?ROOM, <<"Ann">>),
	[ejabberd_hooks:run_fold(user_receive_packet, ?HOST, {H#message{to = j(Own)}, Asleep}, []) || H <- History],
	?assertEqual([], ids(collect(), Priv)),
	%% a phone that takes every line of the room, a plain one last
	gone_phone(<<"ann@example.com/histall">>, [key_field(Pub)]),
	Said = Line(<<"nobody in particular">>, []),
	All = Send(Said#message{sub_els = [By(?ROOM) | Said#message.sub_els]}, enters(Desk, ?ROOM, <<"Ann">>)),
	?assertEqual([], Unacked(All)),
	Next = Line(<<"and now">>, []),
	?assertEqual([Next#message.id], Unacked(Send(Next, All)))
    end).

%% The phone asleep in a room on "all" (its session held), a room that does
%% not say the sender's address: what the desktop writes there comes back to
%% the phone too, and must not ring it, nor stand for somebody else's line in
%% the queue.
room_line_own_asleep() ->
    {Pub, Priv} = keypair(),
    {ID, _, _, _} = Phone = enable(?PHONE, [key_field(Pub)]),
    Own = fun() ->
		  Id = <<"own-", (integer_to_binary(erlang:unique_integer([positive])))/binary>>,
		  mod_apush:user_send_packet({#message{type = groupchat, id = Id, from = j(?DESK), to = j(?MUX_ROOM), body = [#text{data = <<"mine">>}]},
					      #{jid => j(?DESK)}}),
		  (in_room_msg(?MUX_ROOM, <<"Ann">>, <<"mine">>, []))#message{id = Id, to = j(?PHONE)}
	  end,
    Asleep = fun(Pkts, More) ->
		     Q = lists:foldl(fun({N, P}, A) -> p1_queue:in({N, erlang:timestamp(), P}, A) end, p1_queue:new(), lists:enumerate(Pkts)),
		     with_apushd(?HOST, fun() ->
			 ejabberd_hooks:run_fold(c2s_session_pending, ?HOST,
						 More#{jid => j(?PHONE), lserver => ?HOST, push_enabled => true,
						       push_session_id => ID, mgmt_queue => Q,
						 push_resume_timeout => undefined, push_wake_on_timeout => false}, []),
			 ids(collect(), Priv)
		     end)
	     end,
    %% a line under our nick that no session of ours sent (a gateway's), as it
    %% comes to the phone asleep: known by the place, others' are pushed
    Sleeping = #{jid => j(?PHONE), lserver => ?HOST, push_enabled => true, apush_session => true, push_session_id => ID, mgmt_state => pending,
		 apush_rooms => #{?MUX_ROOM => {<<"Ann">>, <<>>, false}}},
    Comes = fun(Nick) ->
		    with_apushd(?HOST, fun() ->
			ejabberd_hooks:run_fold(user_receive_packet, ?HOST, {(in_room_msg(?MUX_ROOM, Nick, <<"x">>, []))#message{to = j(?PHONE)}, Sleeping}, []),
			length(collect(200))
		    end)
	    end,
    fresh(),
    ?assertEqual([0, 1], [Comes(<<"Ann">>), Comes(<<"carol">>)]),
    %% and to one that does not acknowledge
    Unacked = fun(Nick) ->
		      St = Sleeping#{mgmt_state => active, mgmt_queue =>
					 p1_queue:in({1, erlang:timestamp(), (in_room_msg(?MUX_ROOM, Nick, <<"x">>, []))#message{to = j(?PHONE)}}, p1_queue:new())},
		      with_apushd(?HOST, fun() -> _ = mod_apush:unacked(St, 1), length(collect(200)) end)
	      end,
    ?assertEqual([0, 1], [Unacked(<<"Ann">>), Unacked(<<"carol">>)]),
    ejabberd_sm:del_user_info(<<"ann">>, ?HOST, <<"phone">>, apush_away),
    session(?DESK),
    fresh(),
    ?assertEqual([], pushes([Phone], Own())),
    mod_apush:mark_away(#{jid => j(?DESK)}),	% (held by the grace period it would go now)
    ?assertEqual([], with_apushd(?HOST, fun() -> collect(300) end)),
    fresh(),
    Other = msg(?BOB, <<"hi">>),
    ?assertEqual([Other#message.id], Asleep([Own(), Other], #{})),
    %% written longer ago than is remembered: known by the nick it entered under
    fresh(),
    Mine = Own(),
    ets_cache:clear(apush_sent),
    ?assertEqual([Other#message.id], Asleep([Mine, Other], #{apush_rooms => #{?MUX_ROOM => {<<"Ann">>, <<>>, false}}})).

%% Any order, with a phone that has no session and two desktops that enter
%% and leave a room on "all" and one on mentions only: a line reaches those in
%% the room, or a wrapper the account's address. Every line that wants a push
%% has one at last, its own or a later one's, unless its room was read; none
%% has two, none one after its room was read, and our own never one.
room_orders() ->
    {Pub, Priv} = keypair(),
    Full = <<"ann@throttle.example/roomorders">>,
    {ID, _, _, _} = Phone = enable(Full, [key_field(Pub), {<<"apushSealed">>, [<<"1">>]}, {<<"apushMentionsOnly">>, [<<?T_ROOM2/binary, " Ann">>]}]),
    close(Full, ID),
    {result, _} = mod_pubsub:publish_item({<<"ann">>, ?THROTTLE, <<>>}, ?THROTTLE, <<"urn:xmpp:bookmarks:1">>, j(<<"ann@throttle.example">>), ?T_ROOM,
					  [el(<<"conference">>, <<"urn:xmpp:bookmarks:1">>, [], [])]),
    Desks = [<<"ann@throttle.example/desk1">>, <<"ann@throttle.example/desk2">>],
    [session(D) || D <- Desks],
    Proc = mod_apush:proc(?THROTTLE),
    Rooms = [?T_ROOM, ?T_ROOM2],
    Any = fun(L) -> lists:nth(rand:uniform(length(L)), L) end,
    Step = fun() -> case rand:uniform(12) of
			N when N =< 5 -> {line, Any(Rooms), Any([<<"carol">>, <<"carol">>, <<"Ann">>])};
			N when N =< 7 -> {enter, Any(Desks), Any(Rooms)};
			8 -> {leave, Any(Desks), Any(Rooms)};
			9 -> {busy, Any(Desks), Any(Rooms)};
			10 -> {read, Any(Desks), Any(Rooms)};
			11 -> {Any([gone, back]), Any(Desks)};
			12 -> close
		    end
	   end,
    Says = fun(D, To, Els) -> mod_apush:user_send_packet({msg(D, To, groupchat, <<>>, Els), #{jid => j(D)}}) end,
    State = fun(D) -> lists:foldl(fun(R, S) -> enters(S, R, <<"Ann">>) end, #{jid => j(D), lserver => ?THROTTLE}, Rooms) end,
    Self = fun(D, Room, Type) -> #presence{type = Type, from = j(<<Room/binary, "/Ann">>), to = j(D), sub_els = [#muc_user{status_codes = [110]}]} end,
    Close = fun() -> [whereis(Proc) ! {close, K, Ref} || {K, Ref, _, _} <- windows()] end,
    Settle = fun(Ms) -> sys:get_state(Proc), timer:sleep(10), sys:get_state(Proc), ids(collect(Ms), Priv) end,
    Do = fun({line, Room, Nick}, In) ->
		 L = msg(<<Room/binary, "/", Nick/binary>>, ?T_PHONE, groupchat, <<"[e]">>,
			 [#stanza_id{by = j(Room), id = integer_to_binary(erlang:unique_integer([positive]))}, omemo2(true), any(<<"1">>)]),
		 case [D || {D, S} <- maps:to_list(In), element(1, maps:get(Room, maps:get(apush_rooms, S, #{}), {none})) /= none] of
		     [] when Nick == <<"Ann">> -> ok;	% (a room gives its sender no wrapper without the hint)
		     [] -> mod_push:notify(<<"ann">>, ?THROTTLE, [Phone], mucsub(L), recv);
		     Ds -> [mod_apush:user_receive_packet({L#message{to = j(D)}, maps:get(D, In)}) || D <- Ds]
		 end,
		 {[{Room, Nick, L#message.id}], In};
	    ({enter, D, Room}, In) ->
		 {_, S} = mod_apush:user_receive_packet({Self(D, Room, available), enters(maps:get(D, In), Room, <<"Ann">>)}), {[], In#{D => S}};
	    ({leave, D, Room}, In) ->
		 {_, S} = mod_apush:user_receive_packet({Self(D, Room, unavailable), maps:get(D, In)}), {[], In#{D => S}};
	    ({busy, D, Room}, In) -> Says(D, Room, [chatstate(<<"composing">>)]), {[], In};
	    ({read, D, Room}, In) -> Says(D, Room, [el(<<"displayed">>, <<"urn:xmpp:chat-markers:0">>, [{<<"id">>, <<"m">>}], [])]), {[], In};
	    ({gone, D}, In) -> mod_apush:mark_away(#{jid => j(D)}), {[], In};
	    ({back, D}, In) -> ejabberd_sm:del_user_info(<<"ann">>, ?THROTTLE, (j(D))#jid.lresource, apush_away), {[], In};
	    (close, In) -> Close(), {[], In}
	 end,
    with_apushd(?THROTTLE, fun() ->
	%% (into mod_push's cache first: later lines are decided at once)
	mod_apush:user_receive_packet({line(?T_ROOM, []), State(hd(Desks))}),
	collect(300),
	[begin
	     rand:seed(exsss, {Run, 8, 25}),
	     fresh(),
	     [ejabberd_sm:del_user_info(<<"ann">>, ?THROTTLE, (j(D))#jid.lresource, apush_away) || D <- Desks],
	     Steps = lists:enumerate([Step() || _ <- lists:seq(1, 8)]),
	     {Happened, _} = lists:mapfoldl(fun({N, S}, In) ->
						    timer:sleep(2),
						    {Lines, In1} = Do(S, In),
						    {{N, S, Lines, Settle(5)}, In1}
					    end, lists:foldl(fun(S, In) -> element(2, Do(S, In)) end, maps:from_list([{D, State(D)} || D <- Desks]),
							     [{enter, D, Room} || D <- Desks, Room <- Rooms, rand:uniform(2) == 1]),
					    Steps),
	     [app_gone(D) || D <- Desks],
	     Last = lists:append([begin ets_cache:clear(apush_brake), Close(), Settle(50) end || _ <- [1, 2, 3]]),
	     Pushes = [{N, Id} || {N, _, _, Ids} <- Happened ++ [{99, 'end', [], Last}], Id <- Ids],
	     Read = fun(Room, From, To) -> lists:any(fun({K, {read, _, R}, _, _}) -> R == Room andalso K > From andalso K < To; (_) -> false end, Happened) end,
	     Lines = [{N, Room, Nick, Id} || {N, _, Ls, _} <- Happened, {Room, Nick, Id} <- Ls],
	     Untold = [Id || {N, Room, <<"carol">>, Id} <- Lines, not lists:any(fun({M, _}) -> M >= N end, Pushes), not Read(Room, N, 99)],
	     Told = [Id || {_, Id} <- Pushes],
	     Late = [Id || {M, Id} <- Pushes, {N, Room, _, I} <- Lines, I == Id, Read(Room, N, M)],
	     Own = [Id || {_, _, <<"Ann">>, Id} <- Lines, lists:member(Id, Told)],
	     ?assertEqual({Run, [], [], [], []}, {Run, Untold, Told -- lists:usort(Told), Late, Own})
	 end || Run <- lists:seq(1, 35)]
    end).

%% sealed_window 0: no feature and no wake, whatever is asked.
sealed_off() ->
    {Pub, _} = keypair(),
    Full = <<"ann@nograce.example/phone">>,
    Phone = enable(Full, sealed_fields(Pub)),
    ?assertEqual([], pushes([Phone], msg(?ROOM_CAROL, Full, groupchat, <<"x">>, [omemo2(true), any(<<"1">>)]))),
    Named = fun(Host) ->
		    Me = <<"ann@", Host/binary>>,
		    {result, Fs} = ejabberd_hooks:run_fold(disco_sm_features, Host, empty, [j(<<Me/binary, "/x">>), j(Me), <<>>, <<"en">>]),
		    [lists:member(F, Fs) || F <- [<<"https://ns.another.im/push/apush/0">>, <<"https://ns.another.im/push/sealed/0">>]]
	    end,
    ?assertEqual([true, true], Named(?HOST)),
    ?assertEqual([true, false], Named(?NOGRACE)).

%% An apush registration stored before mod_apush bound it names no
%% account: nothing is pushed to it.
old_registration() ->
    {Pub, _} = keypair(),
    {ok, Old} = mod_push_mnesia:store_session(<<"ann">>, ?HOST, erlang:timestamp(), j(?PUSH), <<"old-node">>,
					      form([key_field(Pub)])),
    ?assertEqual([], notify(<<"ann">>, ?HOST, [Old], msg(?BOB, <<"hi">>))).

%% An apush enable replaces the same install's earlier registration at
%% the App Server: the account's with the same resource and module under
%% another node. Another module (PushKit beside APNs), another device, no
%% module, or another client's at its own App Server: left.
replace() ->
    {Pub, _} = keypair(),
    Phone = <<"ann@example.com/replace-phone">>,
    Laptop = <<"ann@example.com/replace-laptop">>,
    M = {<<"pushModule">>, [<<"anotherimAndroid">>]},
    All = fun() -> {ok, Cs} = mod_push_mnesia:lookup_sessions(<<"ann">>, ?HOST), Cs end,
    Nodes = fun() -> lists:sort([N || {_, _, <<"rep-", _/binary>> = N, _} <- All()]) end,
    enable(Phone, <<"rep-1">>, [M, key_field(Pub)]),
    enable(Phone, <<"rep-2">>, [M, key_field(Pub)]),
    ?assertEqual([<<"rep-2">>], Nodes()),
    %% the same node again: mod_push's own replacement
    enable(Phone, <<"rep-2">>, [M, key_field(Pub)]),
    ?assertEqual([<<"rep-2">>], Nodes()),
    enable(Phone, <<"rep-3">>, [{<<"pushModule">>, [<<"anotherimIOSVoip">>]}, key_field(Pub),
			       {<<"apushCalls">>, [<<"only">>]}]),
    enable(Laptop, <<"rep-4">>, [M, key_field(Pub)]),
    enable(Phone, <<"rep-5">>, [key_field(Pub)]),
    enable(Phone, <<"rep-6">>, [key_field(Pub)]),
    ?assertEqual([<<"rep-2">>, <<"rep-3">>, <<"rep-4">>, <<"rep-5">>, <<"rep-6">>], Nodes()),
    {TID, _, _, _} = third_party_enable(Phone, form([{<<"secret">>, [<<"s">>]}])),
    enable(Phone, <<"rep-7">>, [M, key_field(Pub)]),
    ?assertEqual([<<"rep-3">>, <<"rep-4">>, <<"rep-5">>, <<"rep-6">>, <<"rep-7">>], Nodes()),
    ?assert(lists:keymember(TID, 1, All())).

%% At this server's own push service a registration without apush fields
%% is refused at enable (a client from before the fields; apushd could do
%% nothing with it but wake the device for every stanza), and one stored
%% before this is pushed nothing and kept for the sweep. At another App
%% Server, a component of this server's too, such an enable is another
%% client's business (third_party).
legacy() ->
    Full = <<"ann@example.com/legacy">>,
    session(Full),
    From = j(Full),
    Secret = form([{<<"secret">>, [<<"s">>]}]),
    IQ = #iq{type = set, id = <<"e4">>, from = From, to = j(?ANN),
	     sub_els = [xmpp:encode(#push_enable{jid = j(?PUSH), node = <<"legacy">>, xdata = Secret})]},
    ?assertMatch({drop, _}, mod_apush:user_send_packet({IQ, #{jid => From}})),
    receive
	{route, #iq{type = error, id = <<"e4">>} = Err} ->
	    ?assertMatch(#stanza_error{reason = 'bad-request'}, xmpp:get_error(Err))
    after 1000 ->
	    ?assert(false)
    end,
    NoForm = IQ#iq{id = <<"e5">>, sub_els = [xmpp:encode(#push_enable{jid = j(?PUSH), node = <<"legacy">>})]},
    ?assertMatch({drop, _}, mod_apush:user_send_packet({NoForm, #{jid => From}})),
    {ok, {ID, _, _, _} = Old} = mod_push_mnesia:store_session(<<"ann">>, ?HOST, erlang:timestamp(), j(?PUSH),
							<<"legacy-old">>, Secret),
    ?assertEqual([], notify(<<"ann">>, ?HOST, [Old], msg(?BOB, <<"hi">>))),
    ?assertEqual([], notify(<<"ann">>, ?HOST, [Old], propose(?BOB))),
    ?assertEqual([], notify(<<"ann">>, ?HOST, [Old], none)),
    {ok, Left} = mod_push_mnesia:lookup_sessions(<<"ann">>, ?HOST),
    ?assert(lists:keymember(ID, 1, Left)),
    ?assert(mod_apush:is_push_service(j(?PUSH))),
    ?assert(mod_apush:is_push_service(?PUSH)),
    ?assertNot(mod_apush:is_push_service(?HOST)),
    ?assertNot(mod_apush:is_push_service(<<"p2.example.com">>)),
    ?assertNot(mod_apush:is_push_service(?THEIRS)),
    ?assertNot(mod_apush:is_push_service(<<"pushexample.com">>)),
    ?assertNot(mod_apush:is_push_service(undefined)).

%% Once a day, every registration no session has enabled for stale_after
%% days goes: any client's, every host's (as delete_old_push_sessions);
%% a host with 0 (throttle.example) sweeps nothing itself.
stale() ->
    {Pub, _} = keypair(),
    Old = fun(Host, Node) ->
		  TS = misc:usec_to_now(erlang:system_time(microsecond) - 31 * 24 * 60 * 60 * 1000000),
		  {ok, {ID, _, _, _}} = mod_push_mnesia:store_session(<<"ann">>, Host, TS, j(<<"push.", Host/binary>>),
								     Node, form([key_field(Pub)])),
		  ID
	  end,
    Has = fun(Host, ID) ->
		  {ok, Cs} = mod_push_mnesia:lookup_sessions(<<"ann">>, Host),
		  lists:keymember(ID, 1, Cs)
	  end,
    {FID, _, _, _} = enable(<<"ann@example.com/stale">>, [key_field(Pub)]),
    O1 = Old(?HOST, <<"stale-1">>),
    O2 = Old(?THROTTLE, <<"stale-2">>),
    ?assertEqual(0, mod_apush:stale_days(?THROTTLE)),
    ?assertEqual(ok, mod_apush:sweep(?THROTTLE)),
    ?assert(Has(?HOST, O1)),
    ?assert(Has(?THROTTLE, O2)),
    ?assertEqual(30, mod_apush:stale_days(?HOST)),
    ?assertEqual(ok, mod_apush:sweep(?HOST)),
    ?assertNot(Has(?HOST, O1)),
    ?assertNot(Has(?THROTTLE, O2)),
    ?assert(Has(?HOST, FID)),
    %% the host process's daily timer
    O3 = Old(?HOST, <<"stale-3">>),
    Proc = gen_mod:get_module_proc(?HOST, mod_apush),
    Proc ! sweep,
    sys:get_state(Proc),
    ?assertNot(Has(?HOST, O3)),
    ?assert(Has(?HOST, FID)),
    ?assertEqual(0, mod_apush:stale_days(<<"not-a-host.example">>)),
    ?assertEqual(ok, mod_apush:sweep(<<"not-a-host.example">>)).

%% Another client's registration (Conversations: a `secret` only; one with
%% no form at all; Monal: its own pushModule) is mod_push's alone: stored
%% as sent, and every push as mod_push makes it, the call and the
%% keepalive's wake-up too, with no grace period, mute or window. mod_push
%% here has its defaults: notify_on all, a summary with the body "New
%% message" and no sender.
third_party() ->
    Secret = form([{<<"FORM_TYPE">>, [<<"http://jabber.org/protocol/pubsub#publish-options">>]},
		   {<<"secret">>, [<<"s3cr3t">>]}]),
    Conversations = third_party_enable(<<"ann@example.com/conversations">>, Secret),
    ?assertMatch({_, _, _, Secret}, Conversations),
    NoForm = third_party_enable(<<"ann@example.com/noform">>, undefined),
    ?assertMatch({_, _, _, undefined}, NoForm),
    Module = form([{<<"pushModule">>, [<<"monalProdiOS">>]}, {<<"apushAccount">>, [<<"eve@example.com">>]}]),
    Monal = third_party_enable(<<"ann@example.com/monal">>, Module),
    ?assertMatch({_, _, _, Module}, Monal),
    Theirs = [Conversations, NoForm, Monal],
    %% a call: each rings, an empty notification, the publish-options as sent
    Ring = notify(<<"ann">>, ?HOST, Theirs, propose(?BOB)),
    ?assertEqual(3, length(Ring)),
    [?assertMatch(#iq{sub_els = [#pubsub{publish = #ps_publish{items = [#ps_item{sub_els = [#push_notification{xdata = undefined}]}]}}]}, IQ)
     || IQ <- Ring],
    ?assertEqual(lists:sort([Secret, undefined, Module]),
		 lists:sort([X || #iq{sub_els = [#pubsub{publish_options = X}]} <- Ring])),
    %% a message: the standard summary, nothing of ours
    Hi = notify(<<"ann">>, ?HOST, Theirs, msg(?BOB, <<"hi">>)),
    ?assertEqual(3, length(Hi)),
    [?assertEqual(#{<<"FORM_TYPE">> => [<<"urn:xmpp:push:summary">>],
		    <<"last-message-body">> => [<<"New message">>]}, notified(IQ)) || IQ <- Hi],
    %% the grace period is apush's: not here
    mod_apush:user_send_packet({msg(?LAPTOP, ?BOB, chat, <<"hi">>, []), #{jid => j(?LAPTOP)}}),
    ?assertEqual(3, length(notify(<<"ann">>, ?HOST, Theirs, msg(?BOB, <<"again">>)))),
    %% the keepalive's wake-up, as mod_push sends it
    ?assertEqual(3, length(notify(<<"ann">>, ?HOST, Theirs, none))),
    %% beside them an apush registration is decided as before
    {Pub, Priv} = keypair(),
    Alert = enable(?PHONE, [key_field(Pub)]),
    Pushed = notify(<<"ann">>, ?HOST, [Alert | Theirs], propose(?BOB)),
    ?assertEqual(3, length(Pushed)),
    ?assertNot(lists:any(fun(IQ) -> is_for(IQ, Alert) end, Pushed)),	% the alert takes no calls
    ets_cache:clear(apush_grace),
    [Sealed] = [IQ || IQ <- notify(<<"ann">>, ?HOST, [Alert | Theirs], msg(?BOB, <<"hi">>)), is_for(IQ, Alert)],
    ?assertMatch(#{<<"kind">> := <<"message">>}, summary(Sealed, Priv)).

%% throttle.example's window is apush's: every message to another client's
%% registration is pushed.
third_party_window() ->
    Theirs = third_party_enable(?T_PHONE, form([{<<"secret">>, [<<"s">>]}])),
    Bob = <<"bob@throttle.example/home">>,
    with_apushd(?THROTTLE, fun() ->
	Pushed = [begin mod_push:notify(<<"ann">>, ?THROTTLE, [Theirs], t_msg(Bob, B), recv), collect() end
		  || B <- [<<"1">>, <<"2">>, <<"3">>]],
	?assertEqual(3, length(lists:append(Pushed))),
	?assertEqual([], window_end())
    end).

%% enable/2 with the form as given (undefined: none) at the client's own
%% App Server, which mod_apush leaves as the client sent it.
third_party_enable(Full, XData) ->
    session(Full),
    #jid{lserver = S} = From = j(Full),
    Node = <<"tok-", Full/binary>>,
    IQ = #iq{type = set, id = <<"e3">>, from = From, to = jid:remove_resource(From),
	     sub_els = [xmpp:encode(#push_enable{jid = j(?THEIRS), node = Node, xdata = XData})]},
    Acc = {IQ, #{jid => From}},
    ?assertEqual(Acc, mod_apush:user_send_packet(Acc)),
    #iq{type = result} = mod_push:process_iq(xmpp:decode_els(IQ)),
    {ok, Clients} = mod_push_mnesia:lookup_sessions(From#jid.luser, S),
    [Client] = [C || {_, P, N, _} = C <- Clients, N == Node, P == jid:tolower(j(?THEIRS))],
    Client.

other_stanzas() ->
    From = j(?PHONE),
    Get = #iq{type = get, id = <<"g">>, from = From, to = j(?ANN), sub_els = []},
    ?assertEqual({Get, #{jid => From}}, mod_apush:user_send_packet({Get, #{jid => From}})),
    Ping = #iq{type = set, id = <<"s">>, from = From, to = j(?ANN), sub_els = [#ping{}]},
    ?assertEqual({Ping, #{jid => From}}, mod_apush:user_send_packet({Ping, #{jid => From}})),
    %% a malformed enable and a malformed publish go on to whoever answers them
    BadEnable = Ping#iq{sub_els = [el(<<"enable">>, <<"urn:xmpp:push:0">>, [{<<"jid">>, <<"@@">>}], [])]},
    ?assertMatch({#iq{}, _}, mod_apush:user_send_packet({BadEnable, #{jid => From}})),
    BadPublish = Ping#iq{sub_els = [el(<<"pubsub">>, ?NS_PUBSUB, [], [el(<<"publish">>, ?NS_PUBSUB, [], [])])]},
    ?assertMatch({#iq{}, _}, mod_apush:user_send_packet({BadPublish, #{jid => From}})),
    Presence = #presence{from = From},
    ?assertEqual({Presence, #{}}, mod_apush:user_send_packet({Presence, #{}})),
    %% a push mod_push did not make, or one another hook dropped: as it came
    ?assertEqual(#iq{sub_els = []}, mod_apush:push_send_notification(#iq{sub_els = []}, none)),
    ?assertEqual(drop, mod_apush:push_send_notification(drop, none)).

%%--------------------------------------------------------------------
%% The push window (throttle.example: a second)
%%--------------------------------------------------------------------
%% Runs F with this process standing in for apushd on Host for all of it,
%% so that a trailing push, sent from elsewhere later, reaches it too.
with_apushd(Host, F) ->
    Push = <<"push.", Host/binary>>,
    ok = ejabberd_router:register_route(Push, Host),
    ok = ejabberd_router:register_route(?THEIRS, Host),
    try F() after
	ejabberd_router:unregister_route(Push),
	ejabberd_router:unregister_route(?THEIRS)
    end.

%% mod_push's notify for one stanza; what reached apushd at once.
push_now([{_, _, _, X} | _] = Clients, Pkt) ->
    #jid{luser = U, lserver = S} = j(mod_apush:field(<<"apushAccount">>, X)),
    mod_push:notify(U, S, Clients, Pkt, recv),
    collect().

%% What reaches apushd until the windows opened so far have closed.
window_end() ->
    collect(1500).

collect(Ms) ->
    receive
	{route, #iq{type = set} = IQ} -> [IQ | collect(Ms)]
    after Ms -> []
    end.

t_msg(From, Body) -> msg(From, ?T_PHONE, chat, Body, []).

counts(IQs, Priv) ->
    [maps:get(<<"count">>, summary(IQ, Priv)) || IQ <- IQs].

no_window() ->
    Phone = enable(?PHONE, [{<<"apushCalls">>, [<<"also">>]}]),
    ?assertEqual(3, length(lists:append([pushes([Phone], msg(?BOB, B)) || B <- [<<"1">>, <<"2">>, <<"3">>]]))).

window() ->
    {Pub, Priv} = keypair(),
    Phone = enable(?T_PHONE, [key_field(Pub)]),
    Bob = <<"bob@throttle.example/home">>,
    with_apushd(?THROTTLE, fun() ->
	%% the first at once, the next two held
	[First] = push_now([Phone], t_msg(Bob, <<"1">>)),
	?assertEqual([1], counts([First], Priv)),
	?assertEqual([], push_now([Phone], t_msg(Bob, <<"2">>))),
	Third = t_msg(Bob, <<"3">>),
	?assertEqual([], push_now([Phone], Third)),
	%% the window's end: the latest, with the count it has now
	[Trailing] = window_end(),
	?assertMatch(#{<<"count">> := 3, <<"chat">> := <<"bob@throttle.example">>},
		     summary(Trailing, Priv)),
	?assertEqual(Third#message.id, maps:get(<<"id">>, summary(Trailing, Priv))),
	?assertEqual([<<"FORM_TYPE">>, <<"apushCollapse">>, <<"apushEncrypted">>],
		     lists:sort(maps:keys(notified(Trailing)))),
	%% the trailing push replaces the first one's notification
	?assertEqual(maps:get(<<"apushCollapse">>, notified(First)), maps:get(<<"apushCollapse">>, notified(Trailing))),
	%% the window ended with it: the next is at once again, and alone
	[Fourth] = push_now([Phone], t_msg(Bob, <<"4">>)),
	?assertEqual([4], counts([Fourth], Priv)),
	?assertEqual([], window_end())
    end).

window_per_chat() ->
    {Pub, Priv} = keypair(),
    Phone = enable(?T_PHONE, [key_field(Pub)]),
    Tablet = enable(<<"ann@throttle.example/tablet">>, [key_field(Pub)]),
    Bob = <<"bob@throttle.example/home">>,
    Carol = <<"carol@throttle.example/x">>,
    with_apushd(?THROTTLE, fun() ->
	%% each registration has its own window
	?assertEqual(2, length(push_now([Phone, Tablet], t_msg(Bob, <<"1">>)))),
	%% and each chat
	?assertEqual([1], counts(push_now([Phone], t_msg(Carol, <<"1">>)), Priv)),
	?assertEqual([], push_now([Phone, Tablet], t_msg(Bob, <<"2">>))),
	%% one trailing push per registration with something held
	?assertEqual([2, 2], counts(window_end(), Priv))
    end).

%% A room's mention goes out at once in an open window, flagged, and
%% stands for what was held before it; what comes after it is held, and
%% the trailing push is the latest message's, with no mention.
window_mention() ->
    {Pub, Priv} = keypair(),
    Phone = enable(?T_PHONE, [key_field(Pub)]),
    Room = <<"room@conference.throttle.example">>,
    In = fun(Body, Els) -> msg(<<Room/binary, "/carol">>, ?T_PHONE, groupchat, Body, Els) end,
    Mention = fun(IQ) -> maps:get(<<"mention">>, summary(IQ, Priv), absent) end,
    with_apushd(?THROTTLE, fun() ->
	%% held, then a mention at once that counts it: nothing trails
	[First] = push_now([Phone], In(<<"1">>, [])),
	?assertEqual(absent, Mention(First)),
	?assertEqual([], push_now([Phone], In(<<"2">>, []))),
	[Flagged] = push_now([Phone], In(<<"3">>, [channel()])),
	?assertMatch(#{<<"mention">> := true, <<"count">> := 3}, summary(Flagged, Priv)),
	?assertEqual([], window_end()),
	%% a mention opens the window as the first push does; another in it
	%% is sent too; the plain one after them trails, the latest
	[Opening] = push_now([Phone], In(<<"4">>, [mention([{<<"jid">>, <<"ann@throttle.example">>}])])),
	?assertEqual(true, Mention(Opening)),
	[Again] = push_now([Phone], In(<<"5">>, [channel()])),
	?assertEqual(true, Mention(Again)),
	Sixth = In(<<"6">>, []),
	?assertEqual([], push_now([Phone], Sixth)),
	[Trailing] = window_end(),
	?assertMatch(#{<<"count">> := 6}, summary(Trailing, Priv)),
	?assertEqual(Sixth#message.id, maps:get(<<"id">>, summary(Trailing, Priv))),
	?assertEqual(absent, Mention(Trailing))
    end).

window_read() ->
    {Pub, Priv} = keypair(),
    Phone = enable(?T_PHONE, [key_field(Pub)]),
    Bob = <<"bob@throttle.example/home">>,
    with_apushd(?THROTTLE, fun() ->
	[_] = push_now([Phone], t_msg(Bob, <<"1">>)),
	?assertEqual([], push_now([Phone], t_msg(Bob, <<"2">>))),
	%% ann writes to bob from the phone: nothing more of the window
	mod_apush:user_send_packet({msg(?T_PHONE, <<"bob@throttle.example">>, chat, <<"yes">>, []),
				    #{jid => j(?T_PHONE)}}),
	timer:sleep(20),
	%% a message after it opens a window of its own, counting from one
	?assertEqual([1], counts(push_now([Phone], t_msg(Bob, <<"3">>)), Priv)),
	?assertEqual([], window_end())
    end).

%% Push review S1: the trailing push the grace period holds is deferred,
%% not dropped; so is a push held while the window is open, and one held
%% while one is parked takes its place. The laptop away (not answering),
%% the latest goes out at once.
window_grace() ->
    {Pub, Priv} = keypair(),
    Phone = enable(?T_PHONE, [key_field(Pub)]),
    Bob = <<"bob@throttle.example/home">>,
    Laptop = <<"ann@throttle.example/laptop">>,
    session(Laptop),
    %% the phone's app not answering (its session would be active else)
    ejabberd_sm:set_user_info(<<"ann">>, ?THROTTLE, <<"phone">>, apush_away, true),
    Proc = mod_apush:proc(?THROTTLE),
    Parked = fun() -> ets:match_object(Proc, {'_', '_', '_', grace}) end,
    with_apushd(?THROTTLE, fun() ->
	[_] = push_now([Phone], t_msg(Bob, <<"1">>)),
	?assertEqual([], push_now([Phone], t_msg(Bob, <<"2">>))),
	%% ann types to bob on the laptop: bob's chat's grace period (typing
	%% cancels no window)
	mod_apush:user_send_packet({msg(Laptop, <<"bob@throttle.example">>, chat, <<>>, [chatstate(<<"composing">>)]),
				    #{jid => j(Laptop)}}),
	%% held in the open window by the grace period: it is the trailing
	%% push now, and at the window's end deferred again, parked
	Third = t_msg(Bob, <<"3">>),
	?assertEqual([], push_now([Phone], Third)),
	?assertEqual([], window_end()),
	?assertMatch([_], Parked()),
	%% a later one held takes its place
	Fourth = t_msg(Bob, <<"4">>),
	?assertEqual([], push_now([Phone], Fourth)),
	%% (parked with when it came in its meta)
	Id4 = Fourth#message.id,
	?assertMatch([{_, _, #message{id = Id4}, grace}], Parked()),
	%% the laptop stops answering: the latest goes now, with the count
	mod_apush:mark_away(#{jid => j(Laptop)}),
	[Late] = collect(500),
	?assertEqual(Fourth#message.id, maps:get(<<"id">>, summary(Late, Priv))),
	?assertMatch(#{<<"count">> := 4}, summary(Late, Priv)),
	?assertEqual([], Parked()),
	?assertEqual([], window_end())
    end).

%% Push review S1: the grace period holds a device only while the busy
%% one is still there (online, not pending, answering), and what it holds
%% is deferred: sent when the busy device goes away or its session
%% closes, or when the grace period ends; never when the chat was read
%% meanwhile, nor to a registration whose own session is active by then.
grace_deferred() ->
    {Pub, Priv} = keypair(),
    Phone = enable(?PHONE, [key_field(Pub)]),
    %% the phone's app not answering (its session would be active else)
    PhoneAway = fun(true) -> ejabberd_sm:set_user_info(<<"ann">>, ?HOST, <<"phone">>, apush_away, true);
		   (false) -> ejabberd_sm:del_user_info(<<"ann">>, ?HOST, <<"phone">>, apush_away)
		end,
    PhoneAway(true),
    Bob = <<"bob@example.com">>,
    #jid{luser = U, lserver = S, lresource = R} = Laptop = j(?LAPTOP),
    Proc = mod_apush:proc(?HOST),
    Parked = fun() -> ets:match_object(Proc, {'_', '_', '_', grace}) end,
    Write = fun() -> mod_apush:user_send_packet({msg(?LAPTOP, Bob, chat, <<"hi">>, []), #{jid => Laptop}}) end,
    Away = fun() -> with_apushd(?HOST, fun() -> mod_apush:mark_away(#{jid => Laptop}), collect() end) end,
    Back = fun() -> ejabberd_sm:del_user_info(U, S, R, apush_away) end,
    %% no session on the laptop: its activity holds nothing
    ejabberd_sm:get_user_info(U, S, R) /= offline andalso
	[ejabberd_sm:close_session(SID, U, S, R) || SID <- ejabberd_sm:get_session_sids(U, S, R)],
    Write(),
    ?assertEqual(1, length(pushes([Phone], msg(?BOB, <<"1">>)))),
    %% online: deferred; marked away: sent at once
    Sid = session(?LAPTOP),
    Write(),
    M2 = msg(?BOB, <<"2">>),
    ?assertEqual([], pushes([Phone], M2)),
    ?assertMatch([_], Parked()),
    [Sent] = Away(),
    ?assertEqual(M2#message.id, maps:get(<<"id">>, summary(Sent, Priv))),
    ?assertMatch(#{<<"t">> := _}, summary(Sent, Priv)),
    %% while away it holds nothing
    ?assertEqual(1, length(pushes([Phone], msg(?BOB, <<"3">>)))),
    %% answering again, then its session closes: sent at once
    Back(),
    Write(),
    ?assertEqual([], pushes([Phone], msg(?BOB, <<"4">>))),
    [_] = with_apushd(?HOST, fun() -> ejabberd_sm:close_session({Sid, self()}, U, S, R), collect() end),
    %% read meanwhile (a <displayed/> on the laptop): nothing is sent
    session(?LAPTOP),
    Write(),
    ?assertEqual([], pushes([Phone], msg(?BOB, <<"5">>))),
    mod_apush:user_send_packet({displayed(?LAPTOP, Bob), #{jid => Laptop}}),
    timer:sleep(20),
    ?assertEqual([], Parked()),
    ?assertEqual([], Away()),
    %% the phone's own session active by then: not sent
    Back(),
    Write(),
    ?assertEqual([], pushes([Phone], msg(?BOB, <<"6">>))),
    PhoneAway(false),
    try ?assertEqual([], Away())
    after PhoneAway(true)
    end,
    %% the grace period's end: the push looked at again (here at once, the
    %% laptop still busy: deferred again)
    Back(),
    Write(),
    M7 = msg(?BOB, <<"7">>),
    ?assertEqual([], pushes([Phone], M7)),
    Id7 = M7#message.id,
    [{Key, _, #message{id = Id7}, grace}] = Parked(),
    ok = gen_server:call(Proc, {park, Key, M7, 0}),
    ?assertEqual([], with_apushd(?HOST, fun() -> Proc ! {close, Key, element(2, hd(Parked()))}, collect(500) end)),
    ?assertMatch([{Key, _, #message{id = Id7}, grace}], Parked()),
    %% a push the grace period does not hold for the key goes at once and
    %% takes the parked one's place
    ejabberd_sm:set_user_info(U, S, R, apush_away, true),
    [Now] = pushes([Phone], msg(?BOB, <<"8">>)),
    ?assertMatch(#{<<"count">> := _}, summary(Now, Priv)),
    sys:get_state(Proc),
    ?assertEqual([], Parked()),
    %% nothing parked: a session marked away or closed asks nothing
    ?assertEqual(ok, mod_apush:recheck(?HOST, ?ANN)),
    ?assertEqual(ok, mod_apush:session_closed(sid, Laptop, [])),
    Back().

%% The owner, 2026-12-14: the grace period is per chat. Writing to carol
%% on the laptop holds carol's pushes to the phone only; bob's goes at
%% once. Carol's deferred push goes at the grace period's end while its
%% message is fresh, and is dropped when older than deferred_max.
grace_per_chat() ->
    {Pub, Priv} = keypair(),
    Phone = enable(?PHONE, [key_field(Pub)]),
    ejabberd_sm:set_user_info(<<"ann">>, ?HOST, <<"phone">>, apush_away, true),
    Carol = <<"carol@example.com/x">>,
    Proc = mod_apush:proc(?HOST),
    Parked = fun() -> ets:match_object(Proc, {'_', '_', '_', grace}) end,
    session(?LAPTOP),
    try
	mod_apush:user_send_packet({msg(?LAPTOP, <<"carol@example.com">>, chat, <<"hi">>, []),
				    #{jid => j(?LAPTOP)}}),
	%% bob's chat: at once
	[Bob1] = pushes([Phone], msg(?BOB, <<"1">>)),
	?assertMatch(#{<<"chat">> := <<"bob@example.com">>}, summary(Bob1, Priv)),
	?assertEqual([], Parked()),
	%% carol's: deferred
	C1 = msg(Carol, <<"c1">>),
	?assertEqual([], pushes([Phone], C1)),
	[{Key, Ref, _, grace}] = Parked(),
	%% the grace period over, the message fresh: sent
	ets_cache:clear(apush_grace),
	[Sent] = with_apushd(?HOST, fun() -> Proc ! {close, Key, Ref}, collect(500) end),
	?assertEqual(C1#message.id, maps:get(<<"id">>, summary(Sent, Priv))),
	%% stale by the grace period's end: dropped
	mod_apush:user_send_packet({msg(?LAPTOP, <<"carol@example.com">>, chat, <<"again">>, []),
				    #{jid => j(?LAPTOP)}}),
	?assertEqual([], pushes([Phone], msg(Carol, <<"c2">>))),
	[{Key, Ref2, _, grace}] = Parked(),
	Old = (msg(Carol, <<"c3">>))#message{meta = #{apush_at => erlang:system_time(millisecond) - 121000}},
	ok = gen_server:call(Proc, {park, Key, Old, 60000}),
	ets_cache:clear(apush_grace),
	?assertEqual([], with_apushd(?HOST, fun() -> Proc ! {close, Key, Ref2}, collect(500) end)),
	?assertEqual([], Parked())
    after
	fresh()
    end.

window_calls() ->
    {Pub, Priv} = keypair(),
    Shared = enable(?T_PHONE, [key_field(Pub), {<<"apushCalls">>, [<<"also">>]}]),
    Bob = <<"bob@throttle.example/home">>,
    with_apushd(?THROTTLE, fun() ->
	%% a call opens no window: the message after it goes out at once
	[Call] = push_now([Shared], propose(Bob)),
	?assertMatch(#{<<"kind">> := <<"call">>}, summary(Call, Priv)),
	[_] = push_now([Shared], t_msg(Bob, <<"1">>)),
	%% in the message's window a call still rings at once
	[Ring] = push_now([Shared], propose(Bob)),
	?assertMatch(#{<<"kind">> := <<"call">>}, summary(Ring, Priv)),
	%% and a wake-up
	[Wake] = push_now([Shared], none),
	?assertMatch(#{<<"kind">> := <<"wake">>}, summary(Wake, Priv)),
	?assertEqual([], window_end())
    end).

%% apushd refuses the trailing push: mod_push drops the registration, as
%% for any push.
window_refused() ->
    {ID, _, _, _} = Phone = enable(<<"ann@throttle.example/refused">>, [{<<"apushCalls">>, [<<"also">>]}]),
    Bob = <<"bob@throttle.example/home">>,
    with_apushd(?THROTTLE, fun() ->
	[_] = push_now([Phone], msg(Bob, <<"ann@throttle.example/refused">>, chat, <<"1">>, [])),
	?assertEqual([], push_now([Phone], msg(Bob, <<"ann@throttle.example/refused">>, chat, <<"2">>, []))),
	[Trailing] = window_end(),
	ejabberd_router:route(xmpp:make_error(Trailing, xmpp:err_item_not_found())),
	timer:sleep(200),
	{ok, Left} = mod_push_mnesia:lookup_sessions(<<"ann">>, ?THROTTLE),
	?assertNot(lists:keymember(ID, 1, Left)),
	%% a window held for a registration gone by its end: nothing sent
	{_, _, _, _} = Again = enable(<<"ann@throttle.example/gone">>, [{<<"apushCalls">>, [<<"also">>]}]),
	[_] = push_now([Again], msg(Bob, <<"ann@throttle.example/gone">>, chat, <<"1">>, [])),
	?assertEqual([], push_now([Again], msg(Bob, <<"ann@throttle.example/gone">>, chat, <<"2">>, []))),
	{GoneID, _, _, _} = Again,
	ok = mod_push:delete_session(<<"ann">>, ?THROTTLE, GoneID),
	?assertEqual([], window_end())
    end).

%% The process on its own: what it is not asked, its limit, and a hook
%% that cannot reach it.
window_process() ->
    Proc = mod_apush:proc(?THROTTLE),
    ?assertEqual({error, badarg}, gen_server:call(Proc, nonsense)),
    gen_server:cast(Proc, nonsense),
    Proc ! nonsense,
    ?assert(is_process_alive(whereis(Proc))),
    ?assertEqual(ok, mod_apush:terminate(normal, state)),
    ?assertEqual({ok, state}, mod_apush:code_change(old, state, extra)),
    %% a full table: sent, and no window opened
    Tab = ets:new(full, [ordered_set]),
    ets:insert(Tab, [{{N}, ref, none, window} || N <- lists:seq(1, 10000)]),
    ?assertMatch({reply, send, _}, mod_apush:handle_call({message, key, pkt, 1000}, from, {?THROTTLE, Tab})),
    %% nor a push deferred
    ?assertMatch({reply, full, _}, mod_apush:handle_call({park, key, pkt, 1000}, from, {?THROTTLE, Tab})),
    ?assertEqual(10000, ets:info(Tab, size)),
    ets:delete(Tab),
    %% the process gone: sent
    Pid = whereis(Proc),
    unregister(Proc),
    try
	%% a push deferred: lost, with a warning
	?assertEqual(ok, mod_apush:park(?THROTTLE, #iq{to = j(<<"push.throttle.example">>),
						       sub_els = [#pubsub{publish = #ps_publish{node = <<"n">>}}]},
					?ANN, <<"bob@throttle.example">>, pkt, 1000)),
	{Pub, _} = keypair(),
	Phone = enable(?T_PHONE, [key_field(Pub)]),
	with_apushd(?THROTTLE, fun() ->
	    ?assertEqual(2, length(push_now([Phone], t_msg(<<"zed@throttle.example/z">>, <<"1">>))
				   ++ push_now([Phone], t_msg(<<"zed@throttle.example/z">>, <<"2">>))))
	end)
    after
	register(Proc, Pid)
    end.

%%--------------------------------------------------------------------
%% Two registrations of one session
%%--------------------------------------------------------------------
%% An enable or a disable from Full's session as it is, the way the iOS
%% app sends its two (libtacky enables every target of a device in one
%% session): through mod_apush, then mod_push unless mod_apush answered
%% it. The answer's type.
push_iq(Full, El) ->
    From = j(Full),
    IQ = #iq{type = set, id = <<"s1">>, from = From, to = jid:remove_resource(From),
	     sub_els = [xmpp:encode(El)]},
    case mod_apush:user_send_packet({IQ, #{jid => From}}) of
	{drop, _} ->
	    receive {route, #iq{id = <<"s1">>, type = T}} -> T
	    after 1000 -> timeout
	    end;
	{Passed, _} ->
	    (mod_push:process_iq(xmpp:decode_els(Passed)))#iq.type
    end.

enable_in(Full, Node, Fields) ->
    #jid{lserver = S} = j(Full),
    push_iq(Full, #push_enable{jid = j(<<"push.", S/binary>>), node = Node, xdata = form(Fields)}).

disable_in(Full, Node) ->
    #jid{lserver = S} = j(Full),
    push_iq(Full, #push_disable{jid = j(<<"push.", S/binary>>), node = Node}).

%% A stanza to Full's session while it is pending, as ejabberd_c2s hands
%% it on to mod_push, which pushes through the session's own registration
%% (by its push id): what reached apushd.
to_pending(Full, ID, Pkt) ->
    #jid{lserver = S} = From = j(Full),
    State = #{jid => From, push_enabled => true, push_session_id => ID, mgmt_state => pending},
    with_apushd(S, fun() ->
	to_session(S, State, Pkt),
	collect()
    end).

%% Pkt handed to the session of State (pending) as ejabberd_c2s hands it
%% on to mod_push: 26.09's pushes from the c2s_handle_send hook, upstream's
%% master (after 26.09) from user_receive_packet, before the send.
to_session(S, State, Pkt) ->
    {module, mod_push} = code:ensure_loaded(mod_push),
    case erlang:function_exported(mod_push, user_receive_packet, 1) of
	true -> ejabberd_hooks:run_fold(user_receive_packet, S, {Pkt, State#{lserver => S}}, []);
	false -> ejabberd_hooks:run_fold(c2s_handle_send, S, State, [Pkt, ok])
    end.

%% The same, with no session: mod_push's archive and offline paths, which
%% push through every registration of the account; here those of session ID.
to_offline(Full, ID, Pkt) ->
    #jid{luser = U, lserver = S} = j(Full),
    {ok, Clients} = mod_push_mnesia:lookup_sessions(U, S),
    with_apushd(S, fun() ->
	mod_push:notify(U, S, [C || {T, _, _, _} = C <- Clients, T == ID], Pkt, recv),
	collect()
    end).

tokens(IQs) ->
    lists:sort([N || #iq{sub_els = [#pubsub{publish = #ps_publish{node = N}}]} <- IQs]).

%% The iOS app's two registrations, the alert token's and PushKit's, from
%% one session. mod_push keeps one registration a session, by the
%% session's id, through which a pending session is pushed: the second is
%% mod_apush's, beside the first, and whatever goes to the first goes to
%% it too, each taking what it takes.
one_session() ->
    {Pub, Priv} = keypair(),
    Full = <<"ann@example.com/iphone">>,
    Alert = [{<<"pushModule">>, [<<"alert">>]}, key_field(Pub)],
    PushKit = [{<<"pushModule">>, [<<"voip">>]}, key_field(Pub), {<<"apushCalls">>, [<<"only">>]}],
    Hi = msg(?BOB, Full, chat, <<"hi">>, []),
    ID = session(Full),
    ?assertEqual(result, enable_in(Full, <<"alert">>, Alert)),
    ?assertEqual(result, enable_in(Full, <<"pushkit">>, PushKit)),
    ?assertEqual([<<"alert">>], tokens(to_pending(Full, ID, Hi))),
    [Call] = to_pending(Full, ID, propose(?BOB)),
    ?assertEqual([<<"pushkit">>], tokens([Call])),
    ?assertMatch(#{<<"kind">> := <<"call">>}, summary(Call, Priv)),
    ?assertEqual([<<"voip">>], options_value(<<"pushModule">>, Call)),
    %% mod_push's cache gone (an hour on, a restart): the same
    ets_cache:clear(push_cache),
    ?assertEqual([<<"alert">>], tokens(to_pending(Full, ID, Hi))),
    ?assertEqual([<<"pushkit">>], tokens(to_pending(Full, ID, propose(?BOB)))),
    %% the archive's and the offline path: one push each, no more
    ?assertEqual([<<"alert">>], tokens(to_offline(Full, ID, Hi))),
    ?assertEqual([<<"pushkit">>], tokens(to_offline(Full, ID, propose(?BOB)))),
    %% each enabled again (the mute lists changed, a new launch): both kept
    ?assertEqual(result, enable_in(Full, <<"alert">>, [{<<"apushMuted">>, [<<"carol@example.com">>]} | Alert])),
    ?assertEqual([<<"pushkit">>], tokens(to_pending(Full, ID, propose(?BOB)))),
    ?assertEqual(result, enable_in(Full, <<"pushkit">>, PushKit)),
    ?assertEqual([<<"alert">>], tokens(to_pending(Full, ID, Hi))),
    ?assertEqual([<<"pushkit">>], tokens(to_pending(Full, ID, propose(?BOB)))),
    %% PushKit's token disabled: the alert's stays
    ?assertEqual(result, disable_in(Full, <<"pushkit">>)),
    ?assertEqual([], to_pending(Full, ID, propose(?BOB))),
    ?assertEqual([<<"alert">>], tokens(to_pending(Full, ID, Hi))),
    %% a fresh session, PushKit's first this time: the alert's the second,
    %% and nothing left of the session before
    ID2 = session(Full),
    ?assertEqual(result, enable_in(Full, <<"pushkit">>, PushKit)),
    ?assertEqual(result, enable_in(Full, <<"alert">>, Alert)),
    ?assertEqual([<<"alert">>], tokens(to_pending(Full, ID2, Hi))),
    ?assertEqual([<<"pushkit">>], tokens(to_pending(Full, ID2, propose(?BOB)))),
    ?assertEqual([], to_offline(Full, ID, Hi)),
    ?assertEqual([<<"alert">>], tokens(to_offline(Full, ID2, Hi))),
    %% what is not kept here is mod_push's: a node it does not know, an
    %% enable with no session
    ?assertEqual(error, disable_in(Full, <<"unknown">>)),
    ?assertEqual(error, enable_in(<<"ann@example.com/gone">>, <<"gone">>, Alert)),
    %% the account removed: all of it
    ejabberd_hooks:run(remove_user, ?HOST, [<<"ann">>, ?HOST]),
    ?assertEqual([], to_pending(Full, ID2, Hi)),
    ?assertEqual([], mod_apush:siblings(<<"ann">>, ?HOST)).

options_value(Var, #iq{sub_els = [#pubsub{publish_options = X}]}) ->
    mod_apush:values(Var, X).

%% The second registration has a window of its own (throttle.example: a
%% second), its trailing push sent to it; refused by apushd, it is
%% dropped, and the first kept.
one_session_window() ->
    {Pub, _} = keypair(),
    Full = <<"ann@throttle.example/iphone">>,
    Bob = <<"bob@throttle.example/home">>,
    ID = session(Full),
    ?assertEqual(result, enable_in(Full, <<"pushkit">>, [key_field(Pub), {<<"apushCalls">>, [<<"only">>]}])),
    ?assertEqual(result, enable_in(Full, <<"alert">>, [key_field(Pub)])),
    with_apushd(?THROTTLE, fun() ->
	State = #{jid => j(Full), push_enabled => true, push_session_id => ID, mgmt_state => pending},
	Send = fun(Pkt) -> to_session(?THROTTLE, State, Pkt), collect() end,
	?assertEqual([<<"alert">>], tokens(Send(msg(Bob, Full, chat, <<"1">>, [])))),
	?assertEqual([], Send(msg(Bob, Full, chat, <<"2">>, []))),
	[Trailing] = window_end(),
	?assertEqual([<<"alert">>], tokens([Trailing])),
	ejabberd_router:route(xmpp:make_error(Trailing, xmpp:err_item_not_found())),
	timer:sleep(200),
	?assertEqual([], mod_apush:siblings(<<"ann">>, ?THROTTLE)),
	?assertEqual([], Send(msg(Bob, Full, chat, <<"3">>, []))),
	{ok, Left} = mod_push_mnesia:lookup_sessions(<<"ann">>, ?THROTTLE),
	?assertEqual([<<"pushkit">>], [N || {T, _, N, _} <- Left, T == ID]),
	%% refused for a while (wait): kept
	?assertEqual(result, enable_in(Full, <<"alert">>, [key_field(Pub)])),
	[First] = Send(msg(Bob, Full, chat, <<"4">>, [])),
	ejabberd_router:route(xmpp:make_error(First, xmpp:err_resource_constraint())),
	timer:sleep(200),
	?assertMatch([_], mod_apush:siblings(<<"ann">>, ?THROTTLE)),
	%% taken: kept
	[Taken] = Send(msg(<<"zed@throttle.example/z">>, Full, chat, <<"5">>, [])),
	ejabberd_router:route(xmpp:make_iq_result(Taken)),
	timer:sleep(200),
	?assertMatch([_], mod_apush:siblings(<<"ann">>, ?THROTTLE)),
	%% the App Server in trouble, whatever the error's type, or an error that says nothing: kept
	[begin
	     [IQ] = Send(msg(<<Who/binary, "@throttle.example/z">>, Full, chat, <<"6">>, [])),
	     ejabberd_router:route(Answer(IQ)),
	     timer:sleep(200),
	     ?assertMatch([_], mod_apush:siblings(<<"ann">>, ?THROTTLE))
	 end || {Who, Answer} <- [{<<"y1">>, fun(IQ) -> xmpp:make_error(IQ, (xmpp:err_internal_server_error())#stanza_error{type = cancel}) end},
				  {<<"y2">>, fun(IQ) -> xmpp:make_error(IQ, xmpp:err_service_unavailable()) end},
				  {<<"y3">>, fun(IQ) -> xmpp:make_error(IQ, xmpp:err_bad_request()) end},
				  {<<"y4">>, fun(IQ) -> (xmpp:make_iq_result(IQ))#iq{type = error} end},
				  {<<"y5">>, fun(IQ) -> xmpp:make_error(IQ, (xmpp:err_policy_violation())#stanza_error{type = wait}) end}]],
	?assertEqual([], window_end())
    end).

%%--------------------------------------------------------------------
%% The read push
%%--------------------------------------------------------------------

-define(R_PHONE, <<"ann@example.com/rphone">>).
-define(R_LAPTOP, <<"ann@example.com/rlaptop">>).

reads(Pub) ->
    [key_field(Pub), {<<"apushRead">>, [<<"1">>]}, {<<"apushCalls">>, [<<"also">>]}].

%% Full's session goes pending (its app frozen, the connection gone), as
%% ejabberd_c2s runs the hook in the session's process.
pend(Full, ID) ->
    #jid{lserver = S} = From = j(Full),
    ejabberd_hooks:run_fold(c2s_session_pending, S,
			    #{jid => From, lserver => S, push_enabled => true, push_resume_timeout => undefined, push_session_id => ID,
			      mgmt_queue => p1_queue:new()}, []),
    ok.

%% Full (another device of hers) sends Pkt: what reached apushd.
sends(Full, Pkt) ->
    #jid{lserver = S} = From = j(Full),
    with_apushd(S, fun() -> mod_apush:user_send_packet({Pkt, #{jid => From}}), collect() end).

%% A <displayed/> marker from Full to the chat To.
displayed(Full, To) ->
    msg(Full, To, chat, <<>>, [el(<<"displayed">>, <<"urn:xmpp:chat-markers:0">>, [{<<"id">>, <<"m">>}], [])]).

%% A XEP-0490 read position for Item, published from Full.
mds(Full, Item) ->
    From = j(Full),
    #iq{type = set, id = <<"mds">>, from = From, to = jid:remove_resource(From),
	sub_els = [#xmlel{name = <<"pubsub">>, attrs = [{<<"xmlns">>, ?NS_PUBSUB}],
			  children = [el(<<"publish">>, ?NS_PUBSUB, [{<<"node">>, <<"urn:xmpp:mds:displayed:0">>}],
					 [el(<<"item">>, ?NS_PUBSUB, [{<<"id">>, Item}], [])])]}]}.

%% An XEP-0490 item naming a stanza-id.
mds(Full, Item, Sid) ->
    From = j(Full),
    Displayed = el(<<"displayed">>, <<"urn:xmpp:mds:displayed:0">>, [],
		   [el(<<"stanza-id">>, <<"urn:xmpp:sid:0">>, [{<<"by">>, ?ANN}, {<<"id">>, Sid}], [])]),
    #iq{type = set, id = <<"mds">>, from = From, to = jid:remove_resource(From),
	sub_els = [#xmlel{name = <<"pubsub">>, attrs = [{<<"xmlns">>, ?NS_PUBSUB}],
			  children = [el(<<"publish">>, ?NS_PUBSUB, [{<<"node">>, <<"urn:xmpp:mds:displayed:0">>}],
					 [el(<<"item">>, ?NS_PUBSUB, [{<<"id">>, Item}], [Displayed])])]}]}.

%% The owner, 2026-12-14: the laptop's session published a read position
%% it held already, behind three messages pushed to the phone, and the
%% read push withdrew the phone's notice of messages nobody had read. A
%% position behind the newest message pushed for the chat (ejabberd's
%% archive ids, microseconds) reads nothing: no read push, and the chat's
%% count and pending pushes stay; one at or past it, or one whose ids are
%% no numbers, is a read as before.
read_push_stale() ->
    {Pub, _Priv} = keypair(),
    {PhoneID, _, PhoneTok, _} = Phone = enable(?R_PHONE, reads(Pub)),
    _Laptop = enable(?R_LAPTOP, reads(Pub)),
    pend(?R_PHONE, PhoneID),
    Archived = fun(Id) -> (msg(?CAROL, <<"x">>))#message{sub_els = [#stanza_id{by = j(?ANN), id = Id}]} end,
    [_] = pushes([Phone], Archived(<<"1765724900000000">>)),
    %% the laptop republishes an older position: nothing
    ?assertEqual([], sends(?R_LAPTOP, mds(?R_LAPTOP, <<"carol@example.com">>, <<"1765720000000000">>))),
    %% the position of the message pushed: the read push
    ets_cache:clear(apush_grace),
    ?assertEqual([PhoneTok], tokens(sends(?R_LAPTOP, mds(?R_LAPTOP, <<"carol@example.com">>, <<"1765724900000000">>)))),
    %% ids that are no numbers are not compared: a read
    ets_cache:clear(apush_grace),
    ets_cache:clear(apush_reads),
    [_] = pushes([Phone], Archived(<<"arch-b">>)),
    ?assertEqual([PhoneTok], tokens(sends(?R_LAPTOP, mds(?R_LAPTOP, <<"carol@example.com">>, <<"arch-a">>)))),
    %% an item naming no stanza-id: a read, as before
    ets_cache:clear(apush_grace),
    ets_cache:clear(apush_reads),
    [_] = pushes([Phone], Archived(<<"1765725000000000">>)),
    ?assertEqual([PhoneTok], tokens(sends(?R_LAPTOP, mds(?R_LAPTOP, <<"carol@example.com">>)))).

%% Another server's room numbers its archive as it likes (review
%% 2026-12-22 ML1): a read position naming a message pushed before the
%% newest one reads nothing, whatever its ids look like; one naming the
%% newest, or one this server never pushed, is a read as before.
read_push_foreign_ids() ->
    {Pub, _Priv} = keypair(),
    {PhoneID, _, PhoneTok, _} = Phone = enable(?R_PHONE, reads(Pub)),
    _Laptop = enable(?R_LAPTOP, reads(Pub)),
    pend(?R_PHONE, PhoneID),
    Archived = fun(Id) -> (msg(?CAROL, <<"x">>))#message{sub_els = [#stanza_id{by = j(?ANN), id = Id}]} end,
    [_] = pushes([Phone], Archived(<<"f-older">>)),
    [_] = pushes([Phone], Archived(<<"f-newer">>)),
    ?assertEqual([], sends(?R_LAPTOP, mds(?R_LAPTOP, <<"carol@example.com">>, <<"f-older">>))),
    ets_cache:clear(apush_grace),
    ?assertEqual([PhoneTok], tokens(sends(?R_LAPTOP, mds(?R_LAPTOP, <<"carol@example.com">>, <<"f-newer">>)))).

%% A <displayed/> marker names the message it was sent for (review
%% 2026-12-22 ML2): one for a message older than the newest pushed reads
%% the chat up to that message, so the newer one's notice stays.
displayed_older() ->
    {Pub, _Priv} = keypair(),
    {PhoneID, _, PhoneTok, _} = Phone = enable(?R_PHONE, reads(Pub)),
    _Laptop = enable(?R_LAPTOP, reads(Pub)),
    pend(?R_PHONE, PhoneID),
    One = msg(?CAROL, <<"one">>),
    Two = msg(?CAROL, <<"two">>),
    [_] = pushes([Phone], One),
    [_] = pushes([Phone], Two),
    Marker = fun(Id) -> msg(?R_LAPTOP, <<"carol@example.com">>, chat, <<>>,
			    [el(<<"displayed">>, <<"urn:xmpp:chat-markers:0">>, [{<<"id">>, Id}], [])]) end,
    ?assertEqual([], sends(?R_LAPTOP, Marker(One#message.id))),
    %% read up to the first message: a late push for it is none
    ?assert(mod_apush:read_since(?ANN, <<"carol@example.com">>, 0)),
    %% an older point keeps the later one
    mod_apush:read_up_to(?ANN, <<"carol@example.com">>, 1),
    ?assert(mod_apush:read_since(?ANN, <<"carol@example.com">>, 1)),
    ets_cache:clear(apush_grace),
    ?assertEqual([PhoneTok], tokens(sends(?R_LAPTOP, Marker(Two#message.id)))).

%% The user, 2026-11-06: a push notice on a phone whose app is frozen or
%% killed stays though the chat was read on the desktop. A read there
%% sends the phone one push of kind read for the chat; not to a
%% registration that did not ask, nor to the reader's own, nor to one
%% whose session is active, nor twice in the read window, nor for a chat
%% nothing was pushed for.
read_push() ->
    {Pub, Priv} = keypair(),
    {PhoneID, _, PhoneTok, _} = Phone = enable(?R_PHONE, reads(Pub)),
    Quiet = enable(<<"ann@example.com/rquiet">>, [key_field(Pub)]),
    Laptop = enable(?R_LAPTOP, reads(Pub)),
    {QuietID, _, _, _} = Quiet,
    pend(?R_PHONE, PhoneID),
    pend(<<"ann@example.com/rquiet">>, QuietID),
    %% carol writes: each device is pushed (mod_push's archive path)
    ?assertEqual(3, length(pushes([Phone, Quiet, Laptop], msg(?CAROL, <<"1">>)))),
    %% ann reads on the laptop: the phone alone gets a read push, t the
    %% read's server time (S2)
    Before = erlang:system_time(millisecond),
    [Read] = sends(?R_LAPTOP, displayed(?R_LAPTOP, <<"carol@example.com">>)),
    ?assertEqual([PhoneTok], tokens([Read])),
    #{<<"t">> := ReadT} = ReadSummary = summary(Read, Priv),
    ?assert(ReadT >= Before andalso ReadT =< erlang:system_time(millisecond)),
    ?assertEqual(#{<<"v">> => 2, <<"kind">> => <<"read">>, <<"account">> => ?ANN,
		   <<"chat">> => <<"carol@example.com">>, <<"t">> => ReadT}, ReadSummary),
    ?assertEqual([<<"FORM_TYPE">>, <<"apushEncrypted">>, <<"apushKind">>], lists:sort(maps:keys(notified(Read)))),
    ?assertEqual([<<"read">>], maps:get(<<"apushKind">>, notified(Read))),
    ?assertNot(lists:member(<<"apushRead">>, options(Read))),
    %% read again: nothing was pushed since
    ?assertEqual([], sends(?R_LAPTOP, displayed(?R_LAPTOP, <<"carol@example.com">>))),
    %% pushed again and read again at once: the read push again, with no
    %% time window (prod 2026-12-03: the notice of a message pushed after
    %% a read push stayed until the next read 94 s later)
    ets_cache:clear(apush_grace),
    [_] = pushes([Phone], msg(?CAROL, <<"2">>)),
    ?assertEqual([PhoneTok], tokens(sends(?R_LAPTOP, displayed(?R_LAPTOP, <<"carol@example.com">>)))),
    %% the window over: the read push for what is still noticed, here on a
    %% message she writes (writing is reading)
    ets_cache:clear(apush_grace),
    ets_cache:clear(apush_reads),
    [_] = pushes([Phone], msg(?CAROL, <<"3">>)),
    ?assertEqual([PhoneTok], tokens(sends(?R_LAPTOP, msg(?R_LAPTOP, <<"carol@example.com">>, chat, <<"ok">>, [])))),
    %% a chat nothing was pushed to the phone for: none
    ets_cache:clear(apush_grace),
    [_] = pushes([Quiet], msg(?BOB, <<"hi">>)),
    ?assertEqual([], sends(?R_LAPTOP, displayed(?R_LAPTOP, <<"bob@example.com">>))),
    %% a room, read by its XEP-0490 position
    ets_cache:clear(apush_grace),
    ets_cache:clear(apush_reads),
    [_] = pushes([Phone], groupchat(<<"carol">>, <<"team">>, [])),
    [RoomRead] = sends(?R_LAPTOP, mds(?R_LAPTOP, ?ROOM)),
    ?assertMatch(#{<<"kind">> := <<"read">>, <<"chat">> := ?ROOM}, summary(RoomRead, Priv)),
    %% the phone back (the session resumed: active): none
    #jid{luser = U, lserver = S, lresource = R} = j(?R_PHONE),
    ejabberd_sm:del_user_info(U, S, R, apush_away),
    ets_cache:clear(apush_grace),
    ets_cache:clear(apush_reads),
    [_] = pushes([Phone], msg(?CAROL, <<"4">>)),
    ?assertEqual([], sends(?R_LAPTOP, displayed(?R_LAPTOP, <<"carol@example.com">>))),
    %% the phone's app killed (no session): the read push again
    ejabberd_sm:close_session({PhoneID, self()}, U, S, R),
    ets_cache:clear(apush_grace),
    [_] = pushes([Phone], msg(?CAROL, <<"5">>)),
    ?assertEqual([PhoneTok], tokens(sends(?R_LAPTOP, displayed(?R_LAPTOP, <<"carol@example.com">>)))),
    %% read on the phone's own resource: nothing to itself
    ets_cache:clear(apush_grace),
    ets_cache:clear(apush_reads),
    [_] = pushes([Phone], msg(?CAROL, <<"6">>)),
    ?assertEqual([], sends(?R_PHONE, displayed(?R_PHONE, <<"carol@example.com">>))).

%% A session with stream management that does not acknowledge what was
%% pushed for it (a frozen app, its connection looking open) is not
%% active: a read elsewhere gets it the read push. Once the client has
%% acknowledged, it is active again.
read_push_unacked() ->
    {Pub, Priv} = keypair(),
    Full = <<"ann@example.com/rsm">>,
    {ID, _, Tok, _} = enable(Full, reads(Pub)),
    #jid{luser = U, lserver = S, lresource = R} = j(Full),
    Base = #{mgmt_state => active, mgmt_stanzas_out => 0, mgmt_queue => p1_queue:new(),
	     jid => j(Full), lserver => ?HOST, push_session_id => ID},
    Send = fun(St, Pkt) ->
		   N = maps:get(mgmt_stanzas_out, St) + 1,
		   St1 = St#{mgmt_stanzas_out => N,
			     mgmt_queue => p1_queue:in({N, erlang:timestamp(), Pkt}, maps:get(mgmt_queue, St))},
		   mod_apush:c2s_handle_send(St1, Pkt, ok)
	   end,
    S1 = Send(Base, msg(?CAROL, Full, chat, <<"hi">>, [])),
    {_, _, TRef} = maps:get(apush_ack, S1),
    erlang:cancel_timer(TRef),
    {stop, S2} = with_apushd(?HOST, fun() ->
	Stop = mod_apush:c2s_handle_info(S1, {timeout, TRef, apush_ack}),
	[_] = collect(),
	Stop
    end),
    ?assertEqual(true, maps:get(apush_away, S2)),
    ?assert(proplists:get_bool(apush_away, ejabberd_sm:get_user_info(U, S, R))),
    [Read] = sends(?LAPTOP, displayed(?LAPTOP, <<"carol@example.com">>)),
    ?assertEqual([Tok], tokens([Read])),
    ?assertMatch(#{<<"kind">> := <<"read">>}, summary(Read, Priv)),
    %% not acknowledged yet: still away
    S3 = Send(S2, msg(?CAROL, Full, chat, <<>>, [el(<<"received">>, <<"urn:xmpp:receipts">>, [], [])])),
    ?assertEqual(true, maps:get(apush_away, S3)),
    %% acknowledged (mod_stream_mgmt emptied the queue): active again
    S4 = Send(S3#{mgmt_queue => p1_queue:new()}, msg(?CAROL, Full, chat, <<>>, [el(<<"received">>, <<"urn:xmpp:receipts">>, [], [])])),
    ?assertNot(maps:is_key(apush_away, S4)),
    ?assertNot(proplists:get_bool(apush_away, ejabberd_sm:get_user_info(U, S, R))),
    ets_cache:clear(apush_grace),
    ets_cache:clear(apush_reads),
    [_] = to_offline(Full, ID, msg(?CAROL, Full, chat, <<"again">>, [])),
    ?assertEqual([], sends(?LAPTOP, displayed(?LAPTOP, <<"carol@example.com">>))).

%% The owner, 2026-12-08: a reply read on the laptop at once, and the
%% phone, staying connected but not answering, was pushed it two minutes
%% later, at the grace period's end -- a notice for a chat read already,
%% which no read push took down (none had a message pushed to answer).
%% A push that goes late for a message the user read or wrote in the chat
%% since, on any device: none, whichever way it is late (not
%% acknowledged, picked as a session goes pending, deferred by the grace
%% period); a message that came after the read goes as before.
late_push_after_read() ->
    {Pub, Priv} = keypair(),
    Full = <<"ann@example.com/lphone">>,
    Laptop = <<"ann@example.com/llaptop">>,
    Carol = <<"carol@example.com">>,
    {ID, _, Tok, _} = enable(Full, reads(Pub)),
    session(Laptop),
    Proc = mod_apush:proc(?HOST),
    Parked = fun() -> ets:match_object(Proc, {'_', '_', '_', grace}) end,
    Base = #{mgmt_state => active, mgmt_stanzas_out => 0, mgmt_queue => p1_queue:new(),
	     jid => j(Full), lserver => ?HOST, push_session_id => ID},
    Send = fun(St, Pkt) ->
		   N = maps:get(mgmt_stanzas_out, St) + 1,
		   St1 = St#{mgmt_stanzas_out => N,
			     mgmt_queue => p1_queue:in({N, erlang:timestamp(), Pkt}, maps:get(mgmt_queue, St))},
		   mod_apush:c2s_handle_send(St1, Pkt, ok)
	   end,
    Check = fun(St) ->
		    {_, _, TRef} = maps:get(apush_ack, St),
		    erlang:cancel_timer(TRef),
		    with_apushd(?HOST, fun() ->
			{stop, St1} = mod_apush:c2s_handle_info(St, {timeout, TRef, apush_ack}),
			{St1, collect()}
		    end)
	    end,
    %% carol writes; the phone does not acknowledge; ann reads on the
    %% laptop at once: no read push, nothing was pushed
    Hi = msg(?CAROL, Full, chat, <<"hi">>, []),
    S1 = Send(Base, Hi),
    timer:sleep(5),
    ?assertEqual([], sends(Laptop, displayed(Laptop, Carol))),
    %% the check: not pushed, nor deferred to the grace period's end (the
    %% laptop reading is busy): it was read
    {S2, Unacked} = Check(S1),
    ?assertEqual([], Unacked),
    ?assertEqual([], Parked()),
    ?assertEqual(true, maps:get(apush_away, S2)),
    %% the laptop goes, the grace period with it: nothing left to send
    ?assertEqual([], with_apushd(?HOST, fun() -> mod_apush:mark_away(#{jid => j(Laptop)}), collect() end)),
    %% carol's next message came after the read: pushed
    timer:sleep(5),
    Again = msg(?CAROL, Full, chat, <<"again">>, []),
    {_, [Pushed]} = Check(Send(S2, Again)),
    ?assertEqual([Tok], tokens([Pushed])),
    ?assertEqual(Again#message.id, maps:get(<<"id">>, summary(Pushed, Priv))),
    %% and its read push follows a read on the laptop
    ?assertEqual([Tok], tokens(sends(Laptop, displayed(Laptop, Carol)))),
    %% the session going pending with what was read still in its queue:
    %% nothing; with a message that came after: that one
    Old = msg(?CAROL, Full, chat, <<"old">>, []),
    Before = erlang:timestamp(),
    timer:sleep(5),
    ?assertEqual([], sends(Laptop, msg(Laptop, Carol, chat, <<"seen it">>, []))),
    Pending = fun(Stanzas) ->
		      Q = lists:foldl(fun({N, {T, P}}, Acc) -> p1_queue:in({N, T, P}, Acc) end,
				      p1_queue:new(), lists:enumerate(Stanzas)),
		      with_apushd(?HOST, fun() ->
			  ejabberd_hooks:run_fold(c2s_session_pending, ?HOST,
						  #{push_enabled => true, push_resume_timeout => undefined, push_session_id => ID, mgmt_queue => Q,
						    jid => j(Full), lserver => ?HOST}, []),
			  collect()
		      end)
	      end,
    ?assertEqual([], Pending([{Before, Old}])),
    New = msg(?CAROL, Full, chat, <<"new">>, []),
    [Picked] = Pending([{Before, Old}, {erlang:timestamp(), New}]),
    ?assertEqual(New#message.id, maps:get(<<"id">>, summary(Picked, Priv))),
    %% a room's private message: read as the room is
    timer:sleep(5),
    Pm = msg(?ROOM_CAROL, Full, chat, <<"psst">>, [el(<<"x">>, <<"http://jabber.org/protocol/muc#user">>, [], [])]),
    Then = erlang:timestamp(),
    timer:sleep(5),
    ?assertEqual([], sends(Laptop, mds(Laptop, ?ROOM))),
    ?assertEqual([], Pending([{Then, Pm}])),
    ?assert(mod_apush:read_since(?ANN, ?ROOM_CAROL, 0)),
    ?assertNot(mod_apush:read_since(?ANN, <<"dave@example.com">>, 0)),
    ?assertNot(mod_apush:read_since(?ANN, ?ROOM, erlang:system_time(millisecond) + 1000)),
    %% what is not a message keeps no time: a presence in the queue, the
    %% keepalive's wake-up held for later
    Pres = #presence{from = j(?BOB), to = j(Full)},
    ?assertEqual(Pres, mod_apush:queued({1, erlang:timestamp(), Pres})),
    ?assertEqual(none, mod_apush:stamped(none)),
    Stamped = mod_apush:stamped(Old),
    ?assertEqual(Stamped, mod_apush:stamped(Stamped)).

%% Prod 2026-12-08: a room read on the laptop stayed on the phone that
%% keeps its session. That phone (online, answering: no read push for it)
%% hears a read elsewhere by the account's XEP-0490 read position, a PEP
%% event of its own, which mod_client_state queues while the phone says
%% it is not in use, until it says <active/>: for a room nothing else
%% tells of the read. mod_apush sends it on: marked as mod_client_state
%% marks what it resends, which its filters let through.
mds_past_csi() ->
    Phone = j(?PHONE),
    Event = fun(From, Node) ->
		    #message{from = j(From), to = Phone,
			     sub_els = [#ps_event{items = #ps_items{node = Node,
								    items = [#ps_item{id = <<"carol@example.com">>}]}}]}
	    end,
    Mds = Event(?ANN, <<"urn:xmpp:mds:displayed:0">>),
    Started = mod_client_state:c2s_stream_started(#{jid => Phone, lserver => ?HOST}, #stream_start{}),
    Inactive = Started#{csi_state => inactive},
    %% mod_client_state alone queues it
    ?assertMatch({stop, {drop, _}}, mod_client_state:filter_pep({Mds, Inactive})),
    %% through mod_apush first: sent now
    {Out, Inactive} = mod_apush:c2s_filter_send({Mds, Inactive}),
    ?assert(xmpp:get_meta(Out, csi_resend, false)),
    ?assertEqual(Mds#message.sub_els, Out#message.sub_els),
    ?assertMatch({#message{}, _}, mod_client_state:filter_pep({Out, Inactive})),
    ?assertMatch({#message{}, _}, mod_client_state:filter_other({Out, Inactive})),
    %% not: the session in use, another node of ours, someone else's
    %% event, a full JID, not an event
    [?assertEqual(Acc, mod_apush:c2s_filter_send(Acc))
     || Acc <- [{Mds, Inactive#{csi_state => active}},
		{Event(?ANN, <<"urn:xmpp:avatar:metadata">>), Inactive},
		{Event(<<"bob@example.com">>, <<"urn:xmpp:mds:displayed:0">>), Inactive},
		{Event(?LAPTOP, <<"urn:xmpp:mds:displayed:0">>), Inactive},
		{msg(?BOB, <<"hi">>), Inactive},
		{#presence{from = j(?ANN), to = Phone}, Inactive},
		{drop, Inactive}]],
    %% mod_client_state not loaded (no CSI state): as it came
    ?assertEqual({Mds, #{jid => Phone}}, mod_apush:c2s_filter_send({Mds, #{jid => Phone}})).

%% One session's two registrations (the iOS app's): the read push goes to
%% the one that asked, never to PushKit's.
read_push_sibling() ->
    {Pub, Priv} = keypair(),
    Full = <<"ann@example.com/riphone">>,
    ID = session(Full),
    ?assertEqual(result, enable_in(Full, <<"rpushkit">>, [{<<"pushModule">>, [<<"voip">>]}, key_field(Pub),
						      {<<"apushCalls">>, [<<"only">>]}, {<<"apushRead">>, [<<"1">>]}])),
    ?assertEqual(result, enable_in(Full, <<"ralert">>, [{<<"pushModule">>, [<<"alert">>]}, key_field(Pub),
						    {<<"apushRead">>, [<<"1">>]}])),
    pend(Full, ID),
    ?assertEqual([<<"ralert">>], tokens(to_pending(Full, ID, msg(?CAROL, Full, chat, <<"hi">>, [])))),
    [Read] = sends(?LAPTOP, displayed(?LAPTOP, <<"carol@example.com">>)),
    ?assertEqual([<<"ralert">>], tokens([Read])),
    ?assertMatch(#{<<"kind">> := <<"read">>, <<"chat">> := <<"carol@example.com">>}, summary(Read, Priv)),
    ejabberd_hooks:run(remove_user, ?HOST, [<<"ann">>, ?HOST]).

%% read_push: false (nograce.example): no read push.
read_push_off() ->
    {Pub, _} = keypair(),
    Full = <<"ann@nograce.example/rphone">>,
    {ID, _, _, _} = Phone = enable(Full, reads(Pub)),
    pend(Full, ID),
    [_] = pushes([Phone], msg(?CAROL, Full, chat, <<"hi">>, [])),
    Laptop = <<"ann@nograce.example/laptop">>,
    ?assertEqual([], sends(Laptop, displayed(Laptop, <<"carol@example.com">>))).

%%--------------------------------------------------------------------
%% The call-end push
%%--------------------------------------------------------------------
-define(C_PHONE, <<"ann@example.com/cphone">>).
-define(C_TABLET, <<"ann@example.com/ctablet">>).
-define(C_VOIP, <<"ann@example.com/cvoip">>).

%% A XEP-0353 call to ann with this id, from bob.
call(Id) ->
    msg(?BOB, ?ANN, chat, <<>>,
	[el(<<"propose">>, <<"urn:xmpp:jingle-message:0">>, [{<<"id">>, Id}],
	    [el(<<"description">>, <<"urn:xmpp:jingle:apps:rtp:1">>, [{<<"media">>, <<"audio">>}], [])]),
	 store()]).

%% A JMI element Name (proceed, reject, retract, finish) of call Id.
jmi(Name, From, To, Id) ->
    msg(From, To, chat, <<>>, [el(Name, <<"urn:xmpp:jingle-message:0">>, [{<<"id">>, Id}], []), store()]).

calls_fresh() ->
    ets_cache:clear(apush_calls),
    ets_cache:clear(apush_calls_ended).

%% Ann's devices that take calls: the phone and the tablet (FCM, calls
%% also), and PushKit (calls only).
call_devices(Pub) ->
    Also = [key_field(Pub), {<<"apushCalls">>, [<<"also">>]}],
    {enable(?C_PHONE, Also), enable(?C_TABLET, Also),
     enable(?C_VOIP, [key_field(Pub), {<<"apushCalls">>, [<<"only">>]}])}.

%% A call or call-end summary with its `t` (the server's unix ms) checked and taken off.
untimed(Sent, Priv) ->
    #{<<"t">> := T} = S = summary(Sent, Priv),
    ?assert(is_integer(T) andalso T > 0),
    maps:remove(<<"t">>, S).

callend(Id, Reason) ->
    #{<<"v">> => 2, <<"kind">> => <<"callend">>, <<"account">> => ?ANN,
      <<"chat">> => <<"bob@example.com">>, <<"id">> => Id, <<"reason">> => Reason}.

%% r14: a call rang every device; answered on the laptop, the phone whose
%% app was frozen rang on. The laptop's proceed (or reject) sends each
%% device the call was pushed to one push of kind callend -- not the one
%% that answered, not PushKit while its session is up, once per call,
%% nothing for a call never pushed.
call_end_answered() ->
    calls_fresh(),
    {Pub, Priv} = keypair(),
    {{_, _, PhoneTok, _} = Phone, {_, _, TabletTok, _} = Tablet, PushKit} = call_devices(Pub),
    ?assertEqual(3, length(pushes([Phone, Tablet, PushKit], call(<<"c1">>)))),
    %% the laptop answers: the phone and the tablet are told
    Ends = sends(?LAPTOP, jmi(<<"proceed">>, ?LAPTOP, ?BOB, <<"c1">>)),
    ?assertEqual(lists:sort([PhoneTok, TabletTok]), tokens(Ends)),
    [?assertEqual(callend(<<"c1">>, <<"elsewhere">>), untimed(E, Priv)) || E <- Ends],
    [?assertEqual([<<"FORM_TYPE">>, <<"apushEncrypted">>, <<"apushKind">>], lists:sort(maps:keys(notified(E))))
     || E <- Ends],
    [?assertEqual([<<"callend">>], maps:get(<<"apushKind">>, notified(E))) || E <- Ends],
    %% answered again, or retracted after: nothing, the call is forgotten
    ?assertEqual([], sends(?LAPTOP, jmi(<<"proceed">>, ?LAPTOP, ?BOB, <<"c1">>))),
    ?assertEqual([], received(?LAPTOP, jmi(<<"retract">>, ?BOB, ?ANN, <<"c1">>))),
    %% a call never pushed: nothing
    ?assertEqual([], sends(?LAPTOP, jmi(<<"proceed">>, ?LAPTOP, ?BOB, <<"c-never">>))),
    %% declined on the laptop: the same push
    ?assertEqual(3, length(pushes([Phone, Tablet, PushKit], call(<<"c2">>)))),
    Rejects = sends(?LAPTOP, jmi(<<"reject">>, ?LAPTOP, ?BOB, <<"c2">>)),
    ?assertEqual(lists:sort([PhoneTok, TabletTok]), tokens(Rejects)),
    ?assertEqual(callend(<<"c2">>, <<"elsewhere">>), untimed(hd(Rejects), Priv)),
    %% answered on the phone itself: the tablet is told, the phone not
    ?assertEqual(3, length(pushes([Phone, Tablet, PushKit], call(<<"c3">>)))),
    ?assertEqual([TabletTok], tokens(sends(?C_PHONE, jmi(<<"proceed">>, ?C_PHONE, ?BOB, <<"c3">>)))),
    %% the call pushed again after it ended (a late push of the same
    %% propose): its end was sent, nothing more
    [_] = pushes([Phone], call(<<"c3">>)),
    ?assertEqual([], sends(?LAPTOP, jmi(<<"reject">>, ?LAPTOP, ?BOB, <<"c3">>))),
    %% pushed only to the phone, answered there: no one to tell
    calls_fresh(),
    [_] = pushes([Phone], call(<<"c6">>)),
    ?assertEqual([], sends(?C_PHONE, jmi(<<"proceed">>, ?C_PHONE, ?BOB, <<"c6">>))),
    %% the grace period holds no call-end push: the laptop was busy just now
    mod_apush:user_send_packet({msg(?LAPTOP, ?BOB, chat, <<"hi">>, []), #{jid => j(?LAPTOP)}}),
    ?assertEqual(3, length(pushes([Phone, Tablet, PushKit], call(<<"c4">>)))),
    ?assertEqual(2, length(sends(?LAPTOP, jmi(<<"accept">>, ?LAPTOP, ?ANN, <<"c4">>)))),
    %% an error or a room's message ends no call
    ?assertEqual(3, length(pushes([Phone, Tablet, PushKit], call(<<"c5">>)))),
    Err = jmi(<<"proceed">>, ?LAPTOP, ?BOB, <<"c5">>),
    ?assertEqual([], sends(?LAPTOP, Err#message{type = error})),
    ?assertEqual([], sends(?LAPTOP, Err#message{type = groupchat})),
    ?assertEqual([], sends(?LAPTOP, jmi(<<"proceed">>, ?LAPTOP, ?BOB, <<>>))),
    ?assertEqual({drop, <<"the registration names no account">>},
		 mod_apush:callend_verdict(undefined, form([]), #{})).

%% A stanza reaching Full's session as it is (State): what reached apushd.
received(Full, Pkt) -> received(Full, Pkt, #{}).
received(Full, Pkt, State) ->
    #jid{lserver = S} = JID = j(Full),
    with_apushd(S, fun() ->
	ejabberd_hooks:run_fold(user_receive_packet, S, {Pkt, State#{jid => JID, lserver => S}}, []),
	collect()
    end).

%% The caller gave up: bob's retract of a call pushed to the phone, seen
%% where it arrives -- the phone's pending session, the laptop's online
%% one when the phone has none, the offline path when ann has none at all
%% -- sends the phone one callend, reason retracted, once; a finish says
%% elsewhere; another's retract nothing.
call_end_retracted() ->
    calls_fresh(),
    {Pub, Priv} = keypair(),
    {{PhoneID, _, PhoneTok, _} = Phone, _, PushKit} = call_devices(Pub),
    Retract = fun(Id) -> jmi(<<"retract">>, ?BOB, ?ANN, Id) end,
    %% the phone's session pending: there (mod_push pushes the retract
    %% itself, which mod_apush drops), and once, the laptop seeing it too
    pend(?C_PHONE, PhoneID),
    ?assertEqual(2, length(pushes([Phone, PushKit], call(<<"r1">>)))),
    Pending = #{push_enabled => true, push_session_id => PhoneID, mgmt_state => pending},
    [End] = received(?C_PHONE, Retract(<<"r1">>), Pending),
    ?assertEqual([PhoneTok], tokens([End])),
    ?assertEqual(callend(<<"r1">>, <<"retracted">>), untimed(End, Priv)),
    ?assertEqual([], received(?LAPTOP, Retract(<<"r1">>))),
    %% the phone's app killed (no session), the laptop online: there
    #jid{luser = U, lserver = S, lresource = R} = j(?C_PHONE),
    ejabberd_sm:close_session({PhoneID, self()}, U, S, R),
    ?assertEqual(2, length(pushes([Phone, PushKit], call(<<"r2">>)))),
    [End2] = received(?LAPTOP, Retract(<<"r2">>)),
    ?assertEqual([PhoneTok], tokens([End2])),
    ?assertEqual(callend(<<"r2">>, <<"retracted">>), untimed(End2, Priv)),
    %% a carbon of it too
    ?assertEqual(2, length(pushes([Phone, PushKit], call(<<"r3">>)))),
    [_] = received(?LAPTOP, carbon(<<"received">>, Retract(<<"r3">>))),
    %% no session at all: the offline path
    ?assertEqual(2, length(pushes([Phone, PushKit], call(<<"r4">>)))),
    %% (mod_push pushes the retract itself, which mod_apush drops; what
    %% another App Server got of it is not this one's)
    Offline = with_apushd(S, fun() ->
	ejabberd_hooks:run_fold(offline_message_hook, S, {bounce, Retract(<<"r4">>)}, []),
	collect()
    end),
    [End4] = [IQ || #iq{to = #jid{lserver = ?PUSH}} = IQ <- Offline],
    ?assertEqual(callend(<<"r4">>, <<"retracted">>), untimed(End4, Priv)),
    ?assertEqual({bounce, ok}, mod_apush:offline_message({bounce, ok})),
    %% the caller's finish (the call taken elsewhere): reason elsewhere
    ?assertEqual(2, length(pushes([Phone, PushKit], call(<<"r5">>)))),
    [End5] = received(?LAPTOP, jmi(<<"finish">>, ?BOB, ?ANN, <<"r5">>)),
    ?assertEqual(callend(<<"r5">>, <<"elsewhere">>), untimed(End5, Priv)),
    %% someone else's retract of bob's call, or a proceed to ann: nothing
    ?assertEqual(2, length(pushes([Phone, PushKit], call(<<"r6">>)))),
    ?assertEqual([], received(?LAPTOP, jmi(<<"retract">>, ?CAROL, ?ANN, <<"r6">>))),
    ?assertEqual([], received(?LAPTOP, jmi(<<"proceed">>, ?BOB, ?ANN, <<"r6">>))),
    Presence = {#presence{from = j(?BOB), to = j(?ANN)}, #{jid => j(?LAPTOP)}},
    ?assertEqual(Presence, mod_apush:user_receive_packet(Presence)),
    [_] = received(?LAPTOP, Retract(<<"r6">>)).

%% r14 SC: an iPhone is pushed a call through PushKit only, and with its
%% app frozen or killed nothing else could stop the ring. So PushKit's
%% registration gets the callend too (apushd: a VoIP push) -- but only
%% while its session is not active: iOS wants every VoIP push reported as
%% a call, and an app whose session is up hears the end itself.
call_end_pushkit() ->
    calls_fresh(),
    {Pub, Priv} = keypair(),
    {{_, _, PhoneTok, _} = Phone, {_, _, TabletTok, _} = Tablet, {VoipID, _, VoipTok, _} = PushKit} = call_devices(Pub),
    %% the iPhone's session up: it hears the proceed carbon, no VoIP push
    ?assertEqual(3, length(pushes([Phone, Tablet, PushKit], call(<<"k1">>)))),
    ?assertEqual(lists:sort([PhoneTok, TabletTok]), tokens(sends(?LAPTOP, jmi(<<"proceed">>, ?LAPTOP, ?BOB, <<"k1">>)))),
    %% its session pending (the app frozen): PushKit is told
    pend(?C_VOIP, VoipID),
    ?assertEqual(3, length(pushes([Phone, Tablet, PushKit], call(<<"k2">>)))),
    Ends = sends(?LAPTOP, jmi(<<"proceed">>, ?LAPTOP, ?BOB, <<"k2">>)),
    ?assertEqual(lists:sort([PhoneTok, TabletTok, VoipTok]), tokens(Ends)),
    [VoipEnd] = [E || E <- Ends, tokens([E]) == [VoipTok]],
    ?assertEqual(callend(<<"k2">>, <<"elsewhere">>), untimed(VoipEnd, Priv)),
    ?assertEqual([<<"callend">>], maps:get(<<"apushKind">>, notified(VoipEnd))),
    %% declined on the laptop: the same
    ?assertEqual(3, length(pushes([Phone, Tablet, PushKit], call(<<"k3">>)))),
    ?assert(lists:member(VoipTok, tokens(sends(?LAPTOP, jmi(<<"reject">>, ?LAPTOP, ?BOB, <<"k3">>))))),
    %% the app killed (no session): the caller's retract reaches it too
    #jid{luser = U, lserver = S, lresource = R} = j(?C_VOIP),
    ejabberd_sm:close_session({VoipID, self()}, U, S, R),
    ?assertEqual(3, length(pushes([Phone, Tablet, PushKit], call(<<"k4">>)))),
    Retracts = received(?LAPTOP, jmi(<<"retract">>, ?BOB, ?ANN, <<"k4">>)),
    ?assert(lists:member(VoipTok, tokens(Retracts))),
    [?assertEqual(callend(<<"k4">>, <<"retracted">>), untimed(E, Priv)) || E <- Retracts],
    %% answered on the iPhone itself: everyone else, not it
    ?assertEqual(3, length(pushes([Phone, Tablet, PushKit], call(<<"k5">>)))),
    ?assertEqual(lists:sort([PhoneTok, TabletTok]), tokens(sends(?C_VOIP, jmi(<<"proceed">>, ?C_VOIP, ?BOB, <<"k5">>)))),
    ?assertEqual({push, #{kind => callend}}, mod_apush:callend_verdict(?ANN, form([{<<"apushCalls">>, [<<"only">>]}]), #{kind => callend})).

%% The iOS app's two registrations of one session: a call rings PushKit's,
%% the alert one takes no call, and PushKit gets no callend while its
%% session is active; an Android sibling taking calls is told.
call_end_sibling() ->
    calls_fresh(),
    {Pub, Priv} = keypair(),
    Full = <<"ann@example.com/csib">>,
    ID = session(Full),
    ?assertEqual(result, enable_in(Full, <<"cfirst">>, [{<<"pushModule">>, [<<"fcm">>]}, key_field(Pub),
						       {<<"apushCalls">>, [<<"also">>]}])),
    ?assertEqual(result, enable_in(Full, <<"csecond">>, [{<<"pushModule">>, [<<"fcm2">>]}, key_field(Pub),
							{<<"apushCalls">>, [<<"also">>]}])),
    ?assertEqual(result, enable_in(Full, <<"cvoip">>, [{<<"pushModule">>, [<<"voip">>]}, key_field(Pub),
						      {<<"apushCalls">>, [<<"only">>]}])),
    ?assertEqual([<<"cfirst">>, <<"csecond">>, <<"cvoip">>], tokens(to_pending(Full, ID, call(<<"s1">>)))),
    Ends = sends(?LAPTOP, jmi(<<"proceed">>, ?LAPTOP, ?BOB, <<"s1">>)),
    ?assertEqual([<<"cfirst">>, <<"csecond">>], tokens(Ends)),
    [?assertEqual(callend(<<"s1">>, <<"elsewhere">>), untimed(E, Priv)) || E <- Ends],
    ejabberd_hooks:run(remove_user, ?HOST, [<<"ann">>, ?HOST]).

%%--------------------------------------------------------------------
%% The subscription request
%%--------------------------------------------------------------------
-define(SUE, <<"sue@example.com">>).
-define(S_PHONE, <<"sue@example.com/phone">>).
-define(S_VOIP, <<"sue@example.com/voip">>).
-define(S_TABLET, <<"sue@example.com/tablet">>).
-define(S_LAPTOP, <<"sue@example.com/laptop">>).

%% A presence of Type from From's bare JID to sue, with a nick and a
%% status when given (<<>> for none).
presence(Type, From) -> presence(Type, From, <<>>, <<>>).
presence(Type, From, Nick, Status) ->
    #presence{type = Type, from = j(From), to = j(?SUE),
	      status = [#text{data = Status} || Status /= <<>>],
	      sub_els = [#nick{name = Nick} || Nick /= <<>>]}.

%% The presence routed to sue as a server delivers it (ejabberd_sm: the
%% privacy list, roster_in_subscription, her available sessions): what
%% reached apushd.
deliver(Pres) ->
    Got = with_apushd(?HOST, fun() -> ejabberd_sm:route(Pres), collect() end),
    [IQ || #iq{to = #jid{lserver = ?PUSH}} = IQ <- Got].

subscribe_fresh() ->
    fresh(),
    ets_cache:clear(apush_asked).

close(Full, ID) ->
    #jid{luser = U, lserver = S, lresource = R} = j(Full),
    ejabberd_sm:close_session({ID, self()}, U, S, R).

sub_summary(From, Name, Status) ->
    maps:from_list([{<<"v">>, 2}, {<<"kind">>, <<"subscribe">>}, {<<"account">>, ?SUE},
		    {<<"chat">>, From}]
		   ++ [{<<"name">>, From}] ++ [{<<"claimed">>, Name} || Name /= <<>>] ++ [{<<"status">>, Status} || Status /= <<>>]).

%% The user, 2026-11-18: a subscription request to a user whose app is
%% killed made no push. Now: one push of kind subscribe to each apush
%% registration whose session is not active (closed, or pending), the
%% requester as the chat, their nick and their status; not to PushKit's,
%% not to a device whose session is active; once per requester (a
%% request pending, asked again, cancelled and asked again: nothing),
%% again after the user answered; none from a contact who may see her
%% presence already, a pre-approved one, or one she blocks.
subscribe_request() ->
    subscribe_fresh(),
    _ = ejabberd_auth:try_register(<<"sue">>, ?HOST, <<"secret">>),
    {Pub, Priv} = keypair(),
    {PhoneID, _, PhoneTok, _} = enable(?S_PHONE, [{<<"pushModule">>, [<<"fcm">>]}, key_field(Pub),
						  {<<"apushCalls">>, [<<"also">>]}]),
    {VoipID, _, _, _} = enable(?S_VOIP, [key_field(Pub), {<<"apushCalls">>, [<<"only">>]}]),
    {TabletID, _, TabletTok, _} = enable(?S_TABLET, [key_field(Pub)]),
    %% the phone's and the iPhone's apps killed; the tablet online, active
    close(?S_PHONE, PhoneID),
    close(?S_VOIP, VoipID),
    [IQ] = deliver(presence(subscribe, <<"carol@example.com/x">>, <<"Carol">>, <<"Hi, it's Carol from work">>)),
    ?assertEqual([PhoneTok], tokens([IQ])),
    ?assertEqual(sub_summary(<<"carol@example.com">>, <<"Carol">>, <<"Hi, it's Carol from work">>),
		 summary(IQ, Priv)),
    %% nothing in the clear but the sealed summary: no kind, no collapse tag
    ?assertEqual([<<"FORM_TYPE">>, <<"apushEncrypted">>], lists:sort(maps:keys(notified(IQ)))),
    ?assertEqual([<<"pushModule">>], options(IQ)),
    %% asked again while pending: nothing (mod_roster lets it through once)
    ?assertEqual([], deliver(presence(subscribe, <<"carol@example.com/x">>))),
    %% cancelled and asked again: nothing either, for a day
    ?assertEqual([], deliver(presence(unsubscribe, <<"carol@example.com/x">>))),
    ?assertEqual([], deliver(presence(subscribe, <<"carol@example.com/x">>))),
    %% sue declines (her answer), carol asks once more: pushed again,
    %% with no nick or status: the address alone
    mod_apush:user_send_packet({#presence{type = unsubscribed, from = j(?S_LAPTOP), to = j(<<"carol@example.com">>)},
				#{jid => j(?S_LAPTOP)}}),
    ?assertEqual([], deliver(presence(unsubscribe, <<"carol@example.com/x">>))),
    [Again] = deliver(presence(subscribe, <<"carol@example.com/x">>)),
    ?assertEqual(sub_summary(<<"carol@example.com">>, <<>>, <<>>), summary(Again, Priv)),
    %% the tablet's app frozen (its session pending): it is pushed too
    pend(?S_TABLET, TabletID),
    Both = deliver(presence(subscribe, <<"frank@example.com">>, <<>>, binary:copy(<<"é"/utf8>>, 300))),
    ?assertEqual(lists:sort([PhoneTok, TabletTok]), tokens(Both)),
    %% the status cut to 200 characters
    ?assertEqual(binary:copy(<<"é"/utf8>>, 200), maps:get(<<"status">>, summary(hd(Both), Priv))),
    %% blocked: never pushed (nor stored)
    Block = #iq{type = set, id = <<"b1">>, from = j(?S_LAPTOP), to = j(?SUE),
		sub_els = [#block{items = [#block_item{jid = j(<<"dave@example.com">>)}]}]},
    #iq{type = result} = mod_blocking:process_iq(Block),
    ?assertEqual([], deliver(presence(subscribe, <<"dave@example.com/spam">>))),
    %% a contact who may see her presence (both): ejabberd answers itself
    mod_roster:set_roster(#roster{usj = {<<"sue">>, ?HOST, {<<"bob">>, ?HOST, <<>>}}, us = {<<"sue">>, ?HOST},
				  jid = {<<"bob">>, ?HOST, <<>>}, subscription = both}),
    ?assertEqual([], deliver(presence(subscribe, ?BOB))),
    %% pre-approved: ejabberd answers itself
    mod_roster:set_roster(#roster{usj = {<<"sue">>, ?HOST, {<<"erin">>, ?HOST, <<>>}}, us = {<<"sue">>, ?HOST},
				  jid = {<<"erin">>, ?HOST, <<>>}, subscription = none, approved = true}),
    ?assertEqual([], deliver(presence(subscribe, <<"erin@example.com">>))),
    %% the user asked first: her item at to (they accepted), or her ask
    %% pending out -- the request answers hers, the client accepts it
    mod_roster:set_roster(#roster{usj = {<<"sue">>, ?HOST, {<<"kim">>, ?HOST, <<>>}}, us = {<<"sue">>, ?HOST},
				  jid = {<<"kim">>, ?HOST, <<>>}, subscription = to}),
    ?assertEqual([], deliver(presence(subscribe, <<"kim@example.com">>))),
    mod_roster:set_roster(#roster{usj = {<<"sue">>, ?HOST, {<<"lou">>, ?HOST, <<>>}}, us = {<<"sue">>, ?HOST},
				  jid = {<<"lou">>, ?HOST, <<>>}, subscription = none, ask = out}),
    ?assertEqual([], deliver(presence(subscribe, <<"lou@example.com">>))),
    %% a stranger with an item at none and nothing asked: pushed
    mod_roster:set_roster(#roster{usj = {<<"sue">>, ?HOST, {<<"max">>, ?HOST, <<>>}}, us = {<<"sue">>, ?HOST},
				  jid = {<<"max">>, ?HOST, <<>>}, subscription = none}),
    ?assertEqual(2, length(deliver(presence(subscribe, <<"max@example.com">>)))),
    %% a subscribed, an unsubscribed: no request
    ?assertEqual([], deliver(presence(subscribed, <<"gina@example.com">>))),
    close(?S_TABLET, TabletID),
    ejabberd_auth:remove_user(<<"sue">>, ?HOST).

%% The rules on their own: the hook's verdict passed on as it came, the
%% account's own request, a registration naming no account, PushKit's,
%% a muted requester, the grace period; a push that fails is no crash.
subscribe_rules() ->
    subscribe_fresh(),
    Req = presence(subscribe, <<"carol@example.com/x">>),
    ?assertEqual(false, mod_apush:roster_in_subscription(false, Req)),
    ?assertEqual(true, mod_apush:roster_in_subscription(true, Req#presence{type = subscribed})),
    ?assertEqual(true, mod_apush:roster_in_subscription(true, Req#presence{from = j(?S_LAPTOP)})),
    ?assertEqual(error, ets_cache:lookup(apush_asked, {?SUE, ?SUE})),
    Now = erlang:system_time(second),
    ?assertEqual({drop, <<"the registration names no account">>},
		 mod_apush:subscribe_verdict(undefined, ?HOST, form([]), Req, [])),
    ?assertMatch({drop, <<"a subscription request, and the registration takes only calls">>},
		 mod_apush:subscribe_verdict(?SUE, ?HOST, reg(?S_PHONE, [{<<"apushCalls">>, [<<"only">>]}]), Req, [])),
    ?assertEqual({drop, <<"the requester is muted">>},
		 mod_apush:subscribe_verdict(?SUE, ?HOST, reg(?S_PHONE, [{<<"apushMuted">>, [<<"carol@example.com">>]}]), Req, [])),
    %% muted until a time past: pushed
    ?assertMatch({push, #{kind := subscribe, chat := <<"carol@example.com">>}},
		 mod_apush:subscribe_verdict(?SUE, ?HOST,
					     reg(?S_PHONE, [{<<"apushMuted">>, [<<"carol@example.com ", (integer_to_binary(Now - 5))/binary>>]}]),
					     Req, [])),
    %% a mentions-only list does not hold it: a request is no mention
    ?assertMatch({push, _},
		 mod_apush:subscribe_verdict(?SUE, ?HOST, reg(?S_PHONE, [{<<"apushMentionsOnly">>, [<<?ROOM/binary, " sue">>]}]), Req, [])),
    %% sue in bob's chat on the laptop just now: carol's request is
    %% another chat's, pushed; in carol's chat: held on the phone
    session(?S_LAPTOP),
    mod_apush:user_send_packet({msg(?S_LAPTOP, ?BOB, chat, <<"hi">>, []), #{jid => j(?S_LAPTOP)}}),
    ?assertMatch({push, _},
		 mod_apush:subscribe_verdict(?SUE, ?HOST, reg(?S_PHONE, [{<<"apushCalls">>, [<<"also">>]}]), Req, [])),
    mod_apush:user_send_packet({msg(?S_LAPTOP, <<"carol@example.com">>, chat, <<"hi">>, []), #{jid => j(?S_LAPTOP)}}),
    ?assertEqual({drop, <<"grace period: the user is in this chat on another device">>},
		 mod_apush:subscribe_verdict(?SUE, ?HOST, reg(?S_PHONE, [{<<"apushCalls">>, [<<"also">>]}]), Req, [])),
    ?assertMatch({push, _},
		 mod_apush:subscribe_verdict(?SUE, ?HOST, reg(?S_LAPTOP, [{<<"apushCalls">>, [<<"also">>]}]), Req, [])),
    %% the laptop not answering: it holds nothing (push review S1)
    ejabberd_sm:set_user_info(<<"sue">>, ?HOST, <<"laptop">>, apush_away, true),
    ?assertMatch({push, _},
		 mod_apush:subscribe_verdict(?SUE, ?HOST, reg(?S_PHONE, [{<<"apushCalls">>, [<<"also">>]}]), Req, [])),
    ejabberd_sm:del_user_info(<<"sue">>, ?HOST, <<"laptop">>, apush_away),
    %% a host that is none of the server's: warned, nothing sent
    ?assertEqual(0, mod_apush:subscribe_pushes(<<"x">>, <<"not-a-host.example">>, <<"x@not-a-host.example">>, Req, [])),
    ?assertEqual(undefined, get(apush_subscribe)),
    ?assertEqual(undefined, get(apush_subscribe_sent)),
    %% the name the user's roster gives the requester, the one read once
    Named = #roster{usj = {<<"sue">>, ?HOST, {<<"carol">>, ?HOST, <<>>}}, us = {<<"sue">>, ?HOST},
		    jid = {<<"carol">>, ?HOST, <<>>}, name = <<"Carol W.">>},
    ?assertMatch({push, #{name := <<"Carol W.">>}},
		 mod_apush:subscribe_verdict(?SUE, ?HOST, reg(?S_LAPTOP, []), Req, [Named])),
    %% a status that is not UTF-8 (no parser lets one through): none
    ?assertEqual(undefined, mod_apush:status_text(<<255, 254>>)),
    ?assertEqual(<<"ab">>, mod_apush:status_text(<<"ab">>)),
    %% a code point that is none: no tuple in the summary (it would not encode)
    ?assertEqual(undefined, mod_apush:status_text([$a, 16#D800])).

%% The iOS app's two registrations of one session, its app frozen: the
%% request goes to the alert one's sibling as to it -- but not to PushKit's.
subscribe_sibling() ->
    subscribe_fresh(),
    ejabberd_hooks:run(remove_user, ?HOST, [<<"sue">>, ?HOST]),
    _ = ejabberd_auth:try_register(<<"sue">>, ?HOST, <<"secret">>),
    {Pub, Priv} = keypair(),
    Full = <<"sue@example.com/iphone">>,
    ID = session(Full),
    ?assertEqual(result, enable_in(Full, <<"sfirst">>, [{<<"pushModule">>, [<<"alert">>]}, key_field(Pub)])),
    ?assertEqual(result, enable_in(Full, <<"ssecond">>, [{<<"pushModule">>, [<<"alert2">>]}, key_field(Pub)])),
    ?assertEqual(result, enable_in(Full, <<"svoip">>, [{<<"pushModule">>, [<<"voip">>]}, key_field(Pub),
						      {<<"apushCalls">>, [<<"only">>]}])),
    %% the session active: nothing
    ?assertEqual([], deliver(presence(subscribe, <<"hank@example.com">>))),
    pend(Full, ID),
    Pushes = deliver(presence(subscribe, <<"ivy@example.com">>, <<"Ivy">>, <<>>)),
    ?assertEqual([<<"sfirst">>, <<"ssecond">>], tokens(Pushes)),
    [?assertEqual(sub_summary(<<"ivy@example.com">>, <<"Ivy">>, <<>>), summary(P, Priv)) || P <- Pushes],
    %% mod_push's own push of the presence to the pending session (its
    %% user_receive_packet) is no second push: the presence is no message
    ?assertEqual([], received(Full, presence(subscribe, <<"ivy@example.com">>),
			      #{push_enabled => true, push_session_id => ID, mgmt_state => pending})),
    close(Full, ID),
    ejabberd_auth:remove_user(<<"sue">>, ?HOST).

%% Lane FS of r14 (FR-SV M1): a gateway (tackygram) asks for the
%% user's presence on each Telegram contact's behalf, and libtacky
%% approves those with no question (TransportAsks). Before: each one
%% pushed, hundreds at a link with the app killed. Now none, when the
%% requester's domain is in her roster at to or both and is a component
%% of this server; a federated server she is subscribed to, or one of the
%% server's hosts, is no transport: pushed as before.
subscribe_transport() ->
    subscribe_fresh(),
    _ = ejabberd_auth:try_register(<<"sue">>, ?HOST, <<"secret">>),
    {Pub, _Priv} = keypair(),
    {PhoneID, _, _, _} = enable(?S_PHONE, [{<<"pushModule">>, [<<"fcm">>]}, key_field(Pub)]),
    close(?S_PHONE, PhoneID),
    Gw = <<"telegram.example.com">>,
    ok = ejabberd_router:register_route(Gw, ?HOST),
    Item = fun(J, Sub) ->
		   {LU, LS, _} = jid:tolower(j(J)),
		   mod_roster:set_roster(#roster{usj = {<<"sue">>, ?HOST, {LU, LS, <<>>}}, us = {<<"sue">>, ?HOST},
						 jid = {LU, LS, <<>>}, subscription = Sub})
	   end,
    try
	%% the gateway at both: its users' requests are no question
	Item(Gw, both),
	?assertEqual([], deliver(presence(subscribe, <<"1002@telegram.example.com">>, <<"Ann">>, <<>>))),
	?assertEqual([], deliver(presence(subscribe, <<"1003@telegram.example.com/x">>))),
	?assertEqual(error, ets_cache:lookup(apush_asked, {?SUE, <<"1002@telegram.example.com">>})),
	%% at to as well
	Item(Gw, to),
	?assertEqual([], deliver(presence(subscribe, <<"1004@telegram.example.com">>))),
	%% the gateway not subscribed to (from): a question, pushed
	Item(Gw, from),
	?assertEqual(1, length(deliver(presence(subscribe, <<"1005@telegram.example.com">>)))),
	%% a federated server she is subscribed to: no transport
	Item(<<"other.example.net">>, both),
	?assertEqual(1, length(deliver(presence(subscribe, <<"nell@other.example.net">>)))),
	%% one of the server's hosts: no transport either
	Item(?HOST, both),
	?assertEqual(1, length(deliver(presence(subscribe, <<"olga@example.com">>)))),
	%% a domain itself asking is no transport's user
	?assertEqual(1, length(deliver(presence(subscribe, <<"third.example.net">>))))
    after
	ejabberd_router:unregister_route(Gw),
	ejabberd_auth:remove_user(<<"sue">>, ?HOST)
    end.

%% Lane FS of r14 (FR-SV M2): a request marked pushed although no push
%% went (every session active) held the next one from the same
%% requester off for a day, and a roster remove (an answer too) did not
%% clear the mark. Now: marked only once a push went, cleared by a
%% remove as by subscribed/unsubscribed.
subscribe_asked() ->
    subscribe_fresh(),
    _ = ejabberd_auth:try_register(<<"sue">>, ?HOST, <<"secret">>),
    {Pub, _Priv} = keypair(),
    {PhoneID, _, PhoneTok, _} = enable(?S_PHONE, [{<<"pushModule">>, [<<"fcm">>]}, key_field(Pub)]),
    Carol = <<"carol@example.com">>,
    %% the phone online, active: nothing pushed, nothing marked
    ?assertEqual([], deliver(presence(subscribe, Carol))),
    ?assertEqual(error, ets_cache:lookup(apush_asked, {?SUE, Carol})),
    %% the app killed; carol cancels and asks again: pushed, marked
    close(?S_PHONE, PhoneID),
    ?assertEqual([], deliver(presence(unsubscribe, Carol))),
    [IQ] = deliver(presence(subscribe, Carol)),
    ?assertEqual([PhoneTok], tokens([IQ])),
    ?assertMatch({ok, ok}, ets_cache:lookup(apush_asked, {?SUE, Carol})),
    %% she removes the item: the request answered
    Set = fun(El) -> {#iq{type = set, id = <<"r1">>, from = j(?S_LAPTOP), to = j(?SUE), sub_els = [El]},
		      #{jid => j(?S_LAPTOP)}}
	  end,
    mod_apush:user_send_packet(Set(#roster_query{items = [#roster_item{jid = j(Carol), subscription = remove}]})),
    ?assertEqual(error, ets_cache:lookup(apush_asked, {?SUE, Carol})),
    ?assertEqual([], deliver(presence(unsubscribe, Carol))),
    ?assertEqual(1, length(deliver(presence(subscribe, Carol)))),
    %% a roster set that removes nothing, another set, a query that does
    %% not decode: the mark kept, no crash
    mod_apush:user_send_packet(Set(#roster_query{items = [#roster_item{jid = j(Carol), subscription = none}]})),
    mod_apush:user_send_packet(Set(#block{items = [#block_item{jid = j(<<"x@example.net">>)}]})),
    Bad = #xmlel{name = <<"query">>, attrs = [{<<"xmlns">>, <<"jabber:iq:roster">>}],
		 children = [#xmlel{name = <<"item">>, attrs = [{<<"jid">>, <<"@@">>}, {<<"subscription">>, <<"remove">>}]}]},
    mod_apush:user_send_packet(Set(Bad)),
    ?assertMatch({ok, ok}, ets_cache:lookup(apush_asked, {?SUE, Carol})),
    %% the one device's verdict a drop (dan muted there): nothing went,
    %% nothing marked
    Dan = <<"dan@example.com">>,
    ejabberd_hooks:run(remove_user, ?HOST, [<<"sue">>, ?HOST]),
    _ = ejabberd_auth:try_register(<<"sue">>, ?HOST, <<"secret">>),
    {TabletID, _, _, _} = enable(?S_TABLET, [{<<"pushModule">>, [<<"fcm">>]}, key_field(Pub),
					     {<<"apushMuted">>, [Dan]}]),
    close(?S_TABLET, TabletID),
    ?assertEqual([], deliver(presence(subscribe, Dan))),
    ?assertEqual(error, ets_cache:lookup(apush_asked, {?SUE, Dan})),
    ejabberd_auth:remove_user(<<"sue">>, ?HOST).

%% The siblings' store: SQL on example.com, Mnesia on nograce.example. The
%% sweep takes those of a session older than stale_after days, a removed
%% account all. With SQL, an old Mnesia table's rows of the host are copied
%% in once and deleted there; the table goes with its last row when no
%% host keeps siblings in Mnesia.
sibling_store() ->
    {Pub, _} = keypair(),
    X = xmpp:decode(xmpp:encode(form([key_field(Pub), {<<"apushAccount">>, [?ANN]}]))),
    Old = misc:usec_to_now(erlang:system_time(microsecond) - 31 * 86400 * 1000000),
    Sib = fun(Host, Id, Node) ->
		  {apush_sibling, {<<"ann">>, Host}, Id, <<"primary">>, Node, {<<>>, <<"push.", Host/binary>>, <<>>}, X}
	  end,
    [begin
	 New = Sib(H, erlang:timestamp(), <<"new">>),
	 Stale = Sib(H, Old, <<"stale">>),
	 ?assert(mod_apush:update_siblings({<<"ann">>, H}, fun(_) -> true end, [New, Stale])),
	 ?assertEqual(lists:sort([New, Stale]), lists:sort(mod_apush:siblings(<<"ann">>, H))),
	 ?assertEqual(ok, mod_apush:sweep(H)),
	 ?assertEqual([New], mod_apush:siblings(<<"ann">>, H)),
	 ?assertEqual(ok, mod_apush:remove_user(<<"ann">>, H)),
	 ?assertEqual([], mod_apush:siblings(<<"ann">>, H))
     end || H <- [?HOST, ?NOGRACE]],
    From = Sib(?HOST, erlang:timestamp(), <<"from-mnesia">>),
    Stays = Sib(?NOGRACE, erlang:timestamp(), <<"stays">>),
    ok = mnesia:dirty_write(From),
    ok = mnesia:dirty_write(Stays),
    ?assertEqual(ok, mod_apush:init_siblings(?HOST, sql)),
    ?assertEqual([From], mod_apush:siblings(<<"ann">>, ?HOST)),
    ?assertEqual([], mnesia:dirty_read(apush_sibling, {<<"ann">>, ?HOST})),
    ?assertEqual([Stays], mnesia:dirty_read(apush_sibling, {<<"ann">>, ?NOGRACE})),
    %% copied again (another node did it first): still one
    ok = mnesia:dirty_write(From),
    ?assertEqual(ok, mod_apush:init_siblings(?HOST, sql)),
    ?assertEqual([From], mod_apush:siblings(<<"ann">>, ?HOST)),
    ?assertEqual(ok, mod_apush:drop_siblings_table([])),
    ok = mnesia:dirty_delete_object(Stays),
    ?assertEqual(ok, mod_apush:drop_siblings_table([?NOGRACE])),
    ?assert(lists:member(apush_sibling, mnesia:system_info(tables))),
    {atomic, ok} = mnesia:clear_table(apush_sibling),	% the other tests' siblings
    ?assertEqual(ok, mod_apush:drop_siblings_table([])),
    ?assertNot(lists:member(apush_sibling, mnesia:system_info(tables))),
    %% (the Mnesia hosts' table back)
    {atomic, ok} = mnesia:create_table(apush_sibling, [{disc_copies, [node()]}, {type, bag},
						       {attributes, [us, id, primary, node, service, xdata]}]),
    ok = mod_apush:remove_user(<<"ann">>, ?HOST).

%% One node per account, the same whatever order the nodes are listed in;
%% a node leaving moves only its own accounts. The call there carries the
%% push's marks and brings the subscription counter back; a node that
%% cannot be asked leaves the decision here. One that did not answer in
%% time (this node by another road, slower than the wait) is asked no more
%% for a while, and what it is only told is then done here; telling waits
%% for nobody.
owner_node() ->
    A = ?ANN,
    ?assertEqual(node(), mod_apush:owner(A, [])),
    ?assertEqual(n1, mod_apush:owner(A, [n1])),
    Nodes = [n1, n2, n3],
    ?assertEqual(mod_apush:owner(A, Nodes), mod_apush:owner(A, lists:reverse(Nodes))),
    Accounts = [<<"u", (integer_to_binary(I))/binary, "@example.com">> || I <- lists:seq(1, 300)],
    Before = [mod_apush:owner(Acc, Nodes) || Acc <- Accounts],
    After = [mod_apush:owner(Acc, [n1, n2]) || Acc <- Accounts],
    ?assertEqual(Nodes, lists:usort(Before)),
    ?assert(lists:all(fun({B, Af}) -> B == n3 orelse B == Af end, lists:zip(Before, After))),
    ?assertEqual(node(), mod_apush:owner(A, mod_apush:running_nodes())),
    put(apush_subscribe_sent, 2),
    try
	?assertEqual([false, false], mod_apush:on_owner(node(), A, reads, [A, [none, {<<"bob@example.com">>, 0}]])),
	?assertEqual(2, get(apush_subscribe_sent)),
	?assertEqual([false], mod_apush:on_owner('nowhere@nohost', A, reads, [A, [none]])),
	?assertNot(mod_apush:silent('nowhere@nohost')),		% gone, not silent
	?assertNot(mod_apush:silent(node())),
	?assertEqual(slept, mod_apush:ask_owner(node(), A, slow_for_test, [1300])),
	?assert(mod_apush:silent(node())),
	{Took, _} = timer:tc(fun() -> mod_apush:on_owner(node(), A, slow_for_test, [0]) end),
	?assert(Took < 500000),
	?assertEqual(slept, mod_apush:tell_node(node(), A, slow_for_test, [0])),	% done here
	persistent_term:put({mod_apush, silent, node()}, mod_apush:now_ms() - 30001),
	?assertNot(mod_apush:silent(node())),
	{Told, ok} = timer:tc(fun() -> mod_apush:tell_node(node(), A, slow_for_test, [1300]) end),
	?assert(Told < 500000),
	?assertEqual(ok, mod_apush:tell_owner(A, slow_for_test, [0])),
	put(apush_here, true),
	?assertEqual([false], mod_apush:on_owner(A, reads, [A, [none]]))
    after
	erase(apush_here),
	erase(apush_subscribe_sent),
	persistent_term:erase({mod_apush, silent, node()})
    end.

%% The account's node is this one by another road, its mod_roster not loaded:
%% it decides nothing. An asker decides here; what it is told comes back to
%% the teller. A node of before that does not say the host is answered.
owner_not_ready() ->
    A = ?ANN,
    Args = [A, [none]],
    Asked = fun(Context) -> erpc:call(node(), mod_apush, on_owner_here, [reads, Args, Context]) end,
    Named = [{apush_account_host, ?HOST}],
    ?assertMatch({[false], _}, Asked(Named)),
    ?assertNot(mod_apush:is_ready(<<"no.such.host">>)),
    Self = self(),
    without_roster(
      fun() ->
	      ?assertNot(mod_apush:is_ready(?HOST)),
	      ?assertError({exception, not_ready, _}, Asked(Named)),
	      ?assertMatch({[false], _}, Asked([])),
	      ?assertEqual([false], mod_apush:ask_owner(node(), A, reads, Args)),
	      ?assertNot(mod_apush:silent(node())),
	      ok = mod_apush:tell_node(node(), A, tell_for_test, [Self]),
	      ?assertEqual({told, true}, receive {told, _} = T -> T after 2000 -> none end)
      end),
    ?assert(mod_apush:is_ready(?HOST)),
    ok = mod_apush:tell_node(node(), A, tell_for_test, [Self]),
    ?assertEqual({told, true}, receive {told, _} = T -> T after 2000 -> none end).

%% FUN while ejabberd's table of loaded modules is without mod_roster
without_roster(Fun) ->
    [Row] = ets:lookup(ejabberd_modules, {mod_roster, ?HOST}),
    true = ets:delete(ejabberd_modules, {mod_roster, ?HOST}),
    try Fun() after ets:insert(ejabberd_modules, Row) end.

%% What is ready is read anew each time: a host added by reload_config, its
%% modules added, given other options and taken out, one of the four never
%% there; and the host gone.
ready_reloaded() ->
    Later = <<"later.example">>,
    File = os:getenv("EJABBERD_CONFIG_PATH"),
    {ok, Yml} = file:read_file(File),
    With = binary:replace(Yml, <<"  - off.example\n">>, <<"  - off.example\n  - later.example\n">>),
    Reload = fun(Modules) ->
		     ok = file:write_file(File, [With, "\n  later.example:\n    modules:\n",
						 [["      ", M, "\n"] || M <- Modules]]),
		     ?assertEqual(ok, ejabberd_config:reload()),
		     ?assert(mod_apush:is_ready(?HOST)),
		     {mod_apush:is_ready(Later), [M || M <- [mod_apush, mod_pubsub], gen_mod:is_loaded(Later, M)]}
	     end,
    Base = [[M, ": {}"] || M <- ["mod_roster", "mod_push", "mod_caps", "mod_disco"]],
    ?assertNot(mod_apush:is_ready(Later)),
    try
	?assertEqual({true, [mod_apush]}, Reload(Base ++ ["mod_apush: {}"])),
	?assertEqual({true, [mod_apush, mod_pubsub]},
		     Reload(Base ++ ["mod_apush: {push_window: 3}", "mod_pubsub: {plugins: [flat, pep]}"])),
	?assertEqual({true, [mod_apush]}, Reload(Base ++ ["mod_apush: {push_window: 3}"]))
    after
	ok = file:write_file(File, Yml),
	ok = ejabberd_config:reload()
    end,
    ?assertNot(mod_apush:is_ready(Later)),
    ?assert(mod_apush:is_ready(?HOST)).

owner_warning() ->
    Key = {mod_apush, warned, 'gone@nohost'},
    Stack = [{m, f, 0, []} || _ <- lists:seq(1, 100)],
    Warn = fun() -> mod_apush:warn('gone@nohost', ?ANN, error, {exception, not_ready, Stack}), persistent_term:get(Key) end,
    try
	First = Warn(),
	?assertEqual(First, Warn()),
	persistent_term:put(Key, First - 60001),
	?assert(Warn() >= First),
	mod_apush:warn('gone@nohost', ?ANN, error, {erpc, noconnection})
    after
	persistent_term:erase(Key)
    end.

collapse_secret() ->
    ?assertEqual(32, byte_size(mod_apush:collapse_secret(nocookie))),
    ?assertNotEqual(mod_apush:collapse_secret(nocookie), mod_apush:collapse_secret(nocookie)),
    ?assertEqual(mod_apush:collapse_secret(c1), mod_apush:collapse_secret(c1)),
    ?assertNotEqual(mod_apush:collapse_secret(c1), mod_apush:collapse_secret(c2)).
