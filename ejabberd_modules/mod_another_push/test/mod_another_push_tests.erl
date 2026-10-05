%% eunit for mod_another_push's pure parts: the domain rule of the enable and
%% disable IQs, the sealed envelope (mod_another_push_crypto) opened with the
%% recipient's own key, maybe_encrypt_summary's refusals, and what wakes a
%% device (notification_form/4: incoming messages and calls, nothing
%% else, whatever notify_on says), what the summary says (never a body,
%% whatever include_body says; the sender only sealed) and the message
%% counts per device and sender, and the grace period. Compiled and
%% run by rig/ejabberd/Dockerfile's build stage, so build-image.sh fails
%% on a red test. The routing itself (which sessions, which app-server
%% module) needs a running node and is the rig's (test-xmpp-rig.sh).

-module(mod_another_push_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

%% the grace tests' push_send_notification hook
-export([capture_push/2]).

-define(AAD, <<"anotherim-fpush-encrypted-v1">>).

%% ---------------------------------------------------------------- the IQs

%% jid:make/3 (stringprep) rather than jid:decode/1, whose NIF wants the
%% xmpp application started.
j({U, S, R}) -> jid:make(U, S, R).

iq(From, To, El) ->
    #iq{type = set, id = <<"p1">>, from = j(From), to = j(To), sub_els = [El]}.

push_jid() ->
    j({<<>>, <<"push.example.com">>, <<>>}).

enable() ->
    #push_enable{jid = push_jid(), node = <<"n1">>, xdata = undefined}.

%% An enable or disable is accepted for the user's own domain only: one
%% addressed to another domain, or from another domain, is not-allowed
%% before any store is touched.
domain_rule_test() ->
    Foreign = [{{<<"ann">>, <<"example.com">>, <<"r">>}, {<<"ann">>, <<"other.example">>, <<>>}},
               {{<<"ann">>, <<"other.example">>, <<"r">>}, {<<"ann">>, <<"example.com">>, <<>>}},
               {{<<"ann">>, <<"example.com">>, <<"r">>}, {<<>>, <<"push.example.com">>, <<>>}}],
    Own = {{<<"ann">>, <<"example.com">>, <<"r">>}, {<<"ann">>, <<"example.com">>, <<>>}},
    lists:foreach(
      fun({From, To}) ->
              R1 = mod_another_push:process_iq(iq(From, To, enable())),
              ?assertEqual(error, R1#iq.type),
              ?assertMatch(#stanza_error{reason = 'not-allowed'}, xmpp:get_error(R1)),
              R2 = mod_another_push:process_iq(iq(From, To, #push_disable{jid = push_jid(), node = <<"n1">>})),
              ?assertEqual(error, R2#iq.type),
              ?assertMatch(#stanza_error{reason = 'not-allowed'}, xmpp:get_error(R2))
      end, Foreign),
    %% a get is never an enable
    {OwnFrom, OwnTo} = Own,
    G = mod_another_push:process_iq((iq(OwnFrom, OwnTo, enable()))#iq{type = get}),
    ?assertMatch(#stanza_error{reason = 'not-allowed'}, xmpp:get_error(G)),
    %% an enable without a node is refused before the domain rule
    N = mod_another_push:process_iq(iq(OwnFrom, OwnTo, (enable())#push_enable{node = <<>>})),
    ?assertMatch(#stanza_error{reason = 'feature-not-implemented'}, xmpp:get_error(N)).

%% ---------------------------------------------------------------- the envelope

%% version(1) || ephemeral X25519 key(32) || nonce(12) || GCM tag(16) ||
%% ciphertext; opened with the recipient's private key through the same
%% HKDF (salt of zeros, the AAD as info, one block), a fresh key and nonce
%% each time.
open(Envelope, RecipientPriv) ->
    <<1, EphPub:32/binary, Nonce:12/binary, Tag:16/binary, Ct/binary>> = Envelope,
    Shared = crypto:compute_key(ecdh, EphPub, RecipientPriv, x25519),
    Prk = crypto:mac(hmac, sha256, <<0:256>>, Shared),
    Key = binary:part(crypto:mac(hmac, sha256, Prk, <<?AAD/binary, 1>>), 0, 32),
    crypto:crypto_one_time_aead(aes_256_gcm, Key, Nonce, Ct, ?AAD, Tag, false).

seal_test() ->
    {Pub, Priv} = crypto:generate_key(ecdh, x25519),
    Plain = <<"<x xmlns='jabber:x:data' type='submit'/>">>,
    Env = mod_another_push_crypto:seal(Pub, Plain),
    ?assertEqual(1 + 32 + 12 + 16 + byte_size(Plain), byte_size(Env)),
    ?assertEqual(Plain, open(Env, Priv)),
    %% fresh ephemeral key and nonce: no two envelopes alike
    Env2 = mod_another_push_crypto:seal(Pub, Plain),
    ?assertNotEqual(Env, Env2),
    ?assertNotEqual(binary:part(Env, 1, 32), binary:part(Env2, 1, 32)),
    ?assertNotEqual(binary:part(Env, 33, 12), binary:part(Env2, 33, 12)),
    ?assertEqual(Plain, open(Env2, Priv)),
    %% another key does not open it; a flipped byte does not verify
    {_, Priv2} = crypto:generate_key(ecdh, x25519),
    ?assertEqual(error, open(Env, Priv2)),
    <<H:61/binary, C, Rest/binary>> = Env,
    ?assertEqual(error, open(<<H/binary, (C bxor 1), Rest/binary>>, Priv)),
    %% only a 32-byte recipient key
    ?assertError(function_clause, mod_another_push_crypto:seal(<<1, 2, 3>>, Plain)),
    ?assertEqual(<<>>, open(mod_another_push_crypto:seal(Pub, <<>>), Priv)).

%% ---------------------------------------------------------------- the summary

registration(Fields) ->
    #xdata{type = submit, fields = [#xdata_field{var = V, values = [X]} || {V, X} <- Fields]}.

summary() ->
    #xdata{type = submit, fields = push_summary:encode([{'message-count', 7},
                                                        {'last-message-sender', j({<<"zed">>, <<"example.org">>, <<>>})}])}.

%% Without a key the summary goes as it is; with a 32-byte key it goes
%% sealed in the encrypted form, which the recipient's key opens back to
%% the summary; a key of another length, or one that is not base64, is a
%% refusal (the caller sends nothing rather than plaintext).
maybe_encrypt_summary_test() ->
    S = summary(),
    ?assertEqual({ok, undefined}, mod_another_push:maybe_encrypt_summary(registration([]), undefined)),
    ?assertEqual({ok, S}, mod_another_push:maybe_encrypt_summary(registration([{<<"token">>, <<"t">>}]), S)),
    {Pub, Priv} = crypto:generate_key(ecdh, x25519),
    Reg = registration([{<<"token">>, <<"t">>}, {<<"fpushEncryptionPublicKey">>, base64:encode(Pub)}]),
    {ok, #xdata{fields = Fields} = Enc} = mod_another_push:maybe_encrypt_summary(Reg, S),
    ?assertNotEqual(S, Enc),
    %% nothing of the summary in the clear
    Clear = fxml:element_to_binary(xmpp:encode(Enc)),
    ?assertEqual(nomatch, binary:match(Clear, <<"zed@example.org">>)),
    ?assertEqual(nomatch, binary:match(Clear, <<"message-count">>)),
    ?assertMatch([_], [1 || #xdata_field{var = <<"FORM_TYPE">>, values = [<<"urn:anotherim:fpush:encrypted:1">>]} <- Fields]),
    [Envelope64] = [V || #xdata_field{var = <<"fpushEncrypted">>, values = [V]} <- Fields],
    Opened = open(base64:decode(Envelope64), Priv),
    ?assertEqual(fxml:element_to_binary(xmpp:encode(S)), Opened),
    %% refusals
    Short = registration([{<<"fpushEncryptionPublicKey">>, base64:encode(binary:part(Pub, 0, 31))}]),
    ?assertEqual({error, <<"fpushEncryptionPublicKey must decode to 32 bytes">>}, mod_another_push:maybe_encrypt_summary(Short, S)),
    Long = registration([{<<"fpushEncryptionPublicKey">>, base64:encode(<<Pub/binary, 0>>)}]),
    ?assertEqual({error, <<"fpushEncryptionPublicKey must decode to 32 bytes">>}, mod_another_push:maybe_encrypt_summary(Long, S)),
    NotB64 = registration([{<<"fpushEncryptionPublicKey">>, <<"*not base64*">>}]),
    ?assertEqual({error, <<"fpushEncryptionPublicKey is not base64">>}, mod_another_push:maybe_encrypt_summary(NotB64, S)).

%% ---------------------------------------------------------------- what wakes a device

-define(ME, {<<"ann">>, <<"example.com">>, <<"phone">>}).
-define(PEER, {<<"bob">>, <<"example.org">>, <<"laptop">>}).

opts() -> opts(all).
opts(NotifyOn) ->
    #{include_sender => true, include_body => <<"New message">>, notify_on => NotifyOn}.

el(Name, NS) -> el(Name, NS, []).
el(Name, NS, Children) -> #xmlel{name = Name, attrs = [{<<"xmlns">>, NS}], children = Children}.
el(Name, NS, Attrs, Children) -> #xmlel{name = Name, attrs = [{<<"xmlns">>, NS} | Attrs], children = Children}.
txt(Name, Text) -> #xmlel{name = Name, children = [{xmlcdata, Text}]}.

%% A message from Peer to Me, its children xmlel as the router hands them
%% over (none of them is a namespace the xmpp library decodes).
msg(From, To, Body, Els) ->
    #message{id = <<"m1">>, type = chat, from = j(From), to = j(To),
             body = case Body of none -> []; _ -> [#text{data = Body}] end,
             sub_els = Els}.
incoming(Body, Els) -> msg(?PEER, ?ME, Body, Els).

%% A carbon, as mod_carboncopy routes it: from the account's bare JID to
%% the resource, the <sent/> or <received/> wrapping the original.
carbon(Dir, Inner) ->
    {U, S, _} = ?ME,
    Fwd = #forwarded{sub_els = [Inner]},
    El = case Dir of
             sent -> #carbons_sent{forwarded = Fwd};
             received -> #carbons_received{forwarded = Fwd}
         end,
    #message{type = chat, from = j({U, S, <<>>}), to = j(?ME), sub_els = [El],
             meta = #{carbon_copy => true}}.

omemo(NS, WithPayload) ->
    Header = el(<<"header">>, NS, [{<<"sid">>, <<"1">>}],
                [#xmlel{name = <<"key">>, attrs = [{<<"rid">>, <<"2">>}], children = [{xmlcdata, <<"a2V5">>}]}]),
    el(<<"encrypted">>, NS, [Header | [txt(<<"payload">>, <<"cGF5bG9hZA==">>) || WithPayload]]).

propose() ->
    el(<<"propose">>, <<"urn:xmpp:jingle-message:0">>, [{<<"id">>, <<"call1">>}],
       [el(<<"description">>, <<"urn:xmpp:jingle:apps:rtp:1">>, [{<<"media">>, <<"audio">>}], [])]).

%% The form, as the direction the session hook would give it.
form(Pkt) -> form(registration([]), Pkt, opts()).
form(Reg, Pkt, Opts) -> mod_another_push:notification_form(Reg, Pkt, mod_another_push:get_direction(Pkt), Opts).

field(Var, #xdata{fields = Fields}) ->
    case [V || #xdata_field{var = V0, values = [V]} <- Fields, V0 == Var] of
        [V] -> V;
        [] -> undefined
    end.

%% The summary inside a sealed form, opened with the device's key.
opened(#xdata{} = Form, Priv) ->
    Envelope = base64:decode(field(<<"fpushEncrypted">>, Form)),
    open(Envelope, Priv).

sealed_registration() ->
    {Pub, Priv} = crypto:generate_key(ecdh, x25519),
    {registration([{<<"pushModule">>, <<"anotherimIOS">>},
                   {<<"fpushEncryptionPublicKey">>, base64:encode(Pub)}]), Priv}.

%% A summary's fields, from the form itself or from the text of an opened
%% one: [{Var, Value}] in order.
fields(#xdata{fields = Fields}) ->
    [{V, X} || #xdata_field{var = V, values = [X]} <- Fields];
fields(Xml) when is_binary(Xml) ->
    {match, Ms} = re:run(Xml, <<"<field[^>]*var='([^']*)'[^>]*>\\s*<value>([^<]*)</value>">>,
                         [global, {capture, all_but_first, binary}]),
    [{V, X} || [V, X] <- Ms].

%% No form, clear or opened, ever has a body field or the message's text.
assert_no_body(Text, Form, Priv) ->
    Clear = fxml:element_to_binary(xmpp:encode(Form)),
    Opened = case field(<<"fpushEncrypted">>, Form) of
                 undefined -> <<>>;
                 _ -> opened(Form, Priv)
             end,
    [begin
         ?assertEqual(nomatch, binary:match(B, <<"last-message-body">>)),
         ?assertEqual(nomatch, binary:match(B, Text)),
         ?assertEqual(nomatch, binary:match(B, <<"New message">>)),
         ?assertEqual(nomatch, binary:match(B, <<"(encrypted)">>)),
         ?assertEqual(nomatch, binary:match(B, <<"Incoming call">>))
     end || B <- [Clear, Opened]].

%% An incoming chat message with a body: pushed. Without a key the
%% summary is the count and the kind, no sender; sealed, the sender too.
%% Never the text, nor a static one, whatever include_body says.
message_with_body_test() ->
    Msg = incoming(<<"hi there">>, []),
    {ok, Plain} = form(Msg),
    ?assertEqual([{<<"FORM_TYPE">>, <<"urn:xmpp:push:summary">>},
                  {<<"message-count">>, <<"1">>},
                  {<<"kind">>, <<"message">>}], fields(Plain)),
    ?assertEqual(undefined, field(<<"fpushKind">>, Plain)),
    {Reg, Priv} = sealed_registration(),
    {ok, Sealed} = form(Reg, Msg, opts()),
    Clear = fxml:element_to_binary(xmpp:encode(Sealed)),
    ?assertEqual(nomatch, binary:match(Clear, <<"bob@example.org">>)),
    ?assertEqual(nomatch, binary:match(Clear, <<"message-count">>)),
    ?assertEqual([{<<"FORM_TYPE">>, <<"urn:xmpp:push:summary">>},
                  {<<"message-count">>, <<"1">>},
                  {<<"last-message-sender">>, <<"bob@example.org">>},
                  {<<"kind">>, <<"message">>}], fields(opened(Sealed, Priv))),
    %% include_sender false: sealed without the sender
    {ok, NoSender} = form(Reg, Msg, (opts())#{include_sender => false}),
    ?assertEqual(undefined, proplists:get_value(<<"last-message-sender">>,
                                                fields(opened(NoSender, Priv)))).

%% No body, ever: each include_body value, sealed or not, a message, an
%% OMEMO message or a call.
no_body_ever_test() ->
    {Reg, Priv} = sealed_registration(),
    Stanzas = [incoming(<<"secret words">>, []),
               incoming(<<"secret words">>, [omemo(<<"urn:xmpp:omemo:2">>, true)]),
               incoming(none, [omemo(<<"eu.siacs.conversations.axolotl">>, true)]),
               incoming(none, [propose()]),
               carbon(received, incoming(<<"secret words">>, []))],
    [begin
         {ok, F} = form(R, P, (opts())#{include_body => IB}),
         assert_no_body(<<"secret words">>, F, Priv)
     end || P <- Stanzas, R <- [registration([]), Reg],
            IB <- [true, false, <<"New message">>, <<"Static">>]].

%% OMEMO 0.3 and 2 with a payload and no body: a message.
omemo_payload_test() ->
    lists:foreach(
      fun(NS) ->
              Msg = incoming(none, [omemo(NS, true)]),
              {ok, F} = form(registration([]), Msg, (opts())#{include_body => true}),
              ?assertEqual(<<"message">>, field(<<"kind">>, F)),
              ?assertEqual(<<"1">>, field(<<"message-count">>, F)),
              ?assertEqual(undefined, field(<<"last-message-sender">>, F))
      end, [<<"eu.siacs.conversations.axolotl">>, <<"urn:xmpp:omemo:2">>]).

%% An OMEMO element without a payload is a key transport (a new session's
%% key, a heartbeat): nothing to wake for, under either version.
omemo_key_transport_test() ->
    [?assertEqual(skip, form(incoming(none, [omemo(NS, false)])))
     || NS <- [<<"eu.siacs.conversations.axolotl">>, <<"urn:xmpp:omemo:2">>]].

%% The account's own message, sent from another of its devices: the sent
%% carbon, the copy archived as sent, a note to its own bare JID -- none.
own_messages_test() ->
    Out = msg(?ME, ?PEER, <<"from my laptop">>, []),
    ?assertEqual(send, mod_another_push:get_direction(carbon(sent, Out))),
    ?assertEqual(skip, form(carbon(sent, Out))),
    ?assertEqual(skip, mod_another_push:notification_form(registration([]), Out, send, opts())),
    {U, S, _} = ?ME,
    Note = msg({U, S, <<"laptop">>}, {U, S, <<>>}, <<"note to self">>, []),
    ?assertEqual(skip, form(Note)),
    %% an own call to someone else, carbon-copied, rings nothing here
    ?assertEqual(skip, form(carbon(sent, msg(?ME, ?PEER, none, [propose()])))).

%% A received carbon of an incoming message (sent to another of the
%% account's resources) is an incoming message, the peer its sender.
received_carbon_test() ->
    Carbon = carbon(received, msg(?PEER, {<<"ann">>, <<"example.com">>, <<"laptop">>}, <<"hello">>, [])),
    ?assertEqual(recv, mod_another_push:get_direction(Carbon)),
    {ok, F} = form(Carbon),
    ?assertEqual(<<"message">>, field(<<"kind">>, F)),
    {Reg, Priv} = sealed_registration(),
    {ok, Sealed} = form(Reg, Carbon, opts()),
    ?assertEqual(<<"bob@example.org">>,
                 proplists:get_value(<<"last-message-sender">>, fields(opened(Sealed, Priv)))).

%% Receipts, markers, chat states, a reaction or a retraction without a
%% body, a JMI retract or accept, an error: nothing, notify_on all or not.
no_body_no_push_test() ->
    Stanzas =
        [incoming(none, [el(<<"received">>, <<"urn:xmpp:receipts">>, [{<<"id">>, <<"x">>}], [])]),
         incoming(none, [el(<<"displayed">>, <<"urn:xmpp:chat-markers:0">>, [{<<"id">>, <<"x">>}], [])]),
         incoming(none, [el(<<"composing">>, <<"http://jabber.org/protocol/chatstates">>)]),
         incoming(none, [el(<<"reactions">>, <<"urn:xmpp:reactions:0">>, [{<<"id">>, <<"x">>}],
                            [txt(<<"reaction">>, <<"+1">>)])]),
         incoming(none, [el(<<"retract">>, <<"urn:xmpp:message-retract:1">>, [{<<"id">>, <<"x">>}], [])]),
         incoming(none, [el(<<"retract">>, <<"urn:xmpp:jingle-message:0">>, [{<<"id">>, <<"call1">>}], [])]),
         incoming(none, [el(<<"proceed">>, <<"urn:xmpp:jingle-message:0">>, [{<<"id">>, <<"call1">>}], [])]),
         (incoming(<<"bounced">>, []))#message{type = error},
         carbon(received, incoming(none, [el(<<"displayed">>, <<"urn:xmpp:chat-markers:0">>)]))],
    [?assertEqual(skip, form(registration([]), P, opts(NotifyOn)))
     || P <- Stanzas, NotifyOn <- [all, messages]],
    %% and nothing that is not a message
    ?assertEqual(skip, mod_another_push:notification_form(registration([]), #presence{from = j(?PEER), to = j(?ME)}, undefined, opts())),
    ?assertNot(mod_another_push:is_incoming_chat_msg(#presence{from = j(?PEER), to = j(?ME)})),
    [?assertNot(mod_another_push:is_incoming_chat_msg(P)) || P <- Stanzas].

%% A JMI <propose/>: a call, with fpushKind=voip in the clear for fpush;
%% the summary says kind=call, with no count; sealed, the caller too.
%% notify_on=messages does not hold it back.
call_test() ->
    Call = incoming(none, [propose(), el(<<"store">>, <<"urn:xmpp:hints">>)]),
    {ok, F} = form(Call),
    ?assertEqual(<<"voip">>, field(<<"fpushKind">>, F)),
    ?assertEqual(<<"call">>, field(<<"kind">>, F)),
    ?assertEqual(undefined, field(<<"last-message-sender">>, F)),
    ?assertEqual(undefined, field(<<"message-count">>, F)),
    ?assertEqual({ok, F}, form(registration([]), Call, opts(messages))),
    {Reg, Priv} = sealed_registration(),
    {ok, Sealed} = form(Reg, Call, opts(messages)),
    ?assertEqual(<<"voip">>, field(<<"fpushKind">>, Sealed)),
    ?assertEqual(undefined, field(<<"last-message-sender">>, Sealed)),
    ?assertEqual([{<<"FORM_TYPE">>, <<"urn:xmpp:push:summary">>},
                  {<<"last-message-sender">>, <<"bob@example.org">>},
                  {<<"kind">>, <<"call">>}], fields(opened(Sealed, Priv))),
    ?assertEqual(nomatch, binary:match(opened(Sealed, Priv), <<"fpushKind">>)),
    %% no sender wanted: the kind and the marker
    {ok, Bare} = form(registration([]), Call, (opts())#{include_sender => false, include_body => false}),
    ?assertEqual(<<"voip">>, field(<<"fpushKind">>, Bare)),
    ?assertEqual(undefined, field(<<"last-message-sender">>, Bare)),
    %% a propose that came by a received carbon rings too
    {ok, C} = form(carbon(received, msg(?PEER, {<<"ann">>, <<"example.com">>, <<"laptop">>}, none, [propose()]))),
    ?assertEqual(<<"voip">>, field(<<"fpushKind">>, C)),
    ?assert(mod_another_push:is_incoming_chat_msg(Call)).

%% The session queue and mod_another_push_keepalive ask is_incoming_chat_msg/1:
%% the same rule. A wake-up with no stanza (the keepalive's) still goes,
%% with no summary.
queue_and_keepalive_test() ->
    ?assert(mod_another_push:is_incoming_chat_msg(incoming(<<"hi">>, []))),
    ?assert(mod_another_push:is_incoming_chat_msg(incoming(none, [omemo(<<"urn:xmpp:omemo:2">>, true)]))),
    ?assertNot(mod_another_push:is_incoming_chat_msg(carbon(sent, msg(?ME, ?PEER, <<"x">>, [])))),
    ?assert(mod_another_push:is_incoming_chat_msg(carbon(received, incoming(<<"x">>, [])))),
    ?assertEqual({ok, undefined}, mod_another_push:notification_form(registration([]), none, undefined, opts())).

%% A groupchat message with a body pushes as before, the room its sender.
groupchat_test() ->
    Msg = (msg({<<"room">>, <<"conference.example.org">>, <<"bob">>}, ?ME, <<"hello all">>, []))#message{type = groupchat},
    {Reg, Priv} = sealed_registration(),
    {ok, F} = form(Reg, Msg, opts()),
    ?assertEqual(<<"room@conference.example.org">>,
                 proplists:get_value(<<"last-message-sender">>, fields(opened(F, Priv)))).

%% ---------------------------------------------------------------- mute lists
%%
%% A registration's fpushMuted ("<bare-jid>" or "<bare-jid> <until>") and
%% fpushMentionsOnly ("<room> <nick>"): what enable keeps of them, and what
%% they hold back. A call never; a message from a muted chat always; a
%% groupchat message from a mentions-only room unless it mentions the nick
%% or cannot be read.

-define(NOW, 1800000000).
-define(ROOM, {<<"room">>, <<"conference.example.org">>, <<"bob">>}).
-define(ROOM_BARE, <<"room@conference.example.org">>).

list_field(Var, Values) ->
    #xdata_field{var = Var, type = 'list-multi', values = Values}.

mute_registration(Muted, MentionsOnly) ->
    #xdata{type = submit,
           fields = [#xdata_field{var = <<"FORM_TYPE">>, type = hidden,
                                  values = [<<"http://jabber.org/protocol/pubsub#publish-options">>]},
                     #xdata_field{var = <<"pushModule">>, values = [<<"anotherimAndroid">>]}] ++
               [list_field(<<"fpushMuted">>, Muted) || Muted /= undefined] ++
               [list_field(<<"fpushMentionsOnly">>, MentionsOnly) || MentionsOnly /= undefined]}.

values(Var, #xdata{fields = Fields}) ->
    lists:append([Vs || #xdata_field{var = V, values = Vs} <- Fields, V == Var]).

sanitize(Reg) -> mod_another_push:sanitize_registration(j(?ME), Reg).

mute_opts() -> (opts())#{now => ?NOW}.
mform(Reg, Pkt) -> form(Reg, Pkt, mute_opts()).
verdict(Reg, Pkt) -> mod_another_push:push_filter(Reg, Pkt, mod_another_push:get_direction(Pkt), ?NOW).

groupchat(Body, Els) ->
    (msg(?ROOM, ?ME, Body, Els))#message{type = groupchat}.

%% enable keeps the valid values in normal form (lower case, the domain an
%% A-label, the until a plain integer, the nick resourceprep'd), drops the
%% malformed ones, merges a list given twice, leaves the other fields alone,
%% and stores no list that has no valid value.
sanitize_test() ->
    Reg = mute_registration(
            [<<"Bob@Example.ORG">>, <<"room@conference.example.org 1800000600">>,
             <<"carol@m", 16#c3, 16#bc, "nchen.de">>, <<"dave@example.org/phone">>,
             <<"eve@example.org soon">>, <<"eve@example.org -5">>, <<"eve@example.org 1 2">>,
             <<"@example.org">>, <<"">>, <<"a b@example.org">>, <<"example.net">>],
            [<<"Room@Conference.example.org Ann Smith">>, <<"room@conference.example.org">>,
             <<"other@conference.example.org ">>, <<"x@y/z ann">>]),
    S = sanitize(Reg),
    ?assertEqual([<<"bob@example.org">>, <<"room@conference.example.org 1800000600">>,
                  <<"carol@xn--mnchen-3ya.de">>, <<"example.net">>],
                 values(<<"fpushMuted">>, S)),
    ?assertEqual([<<"room@conference.example.org Ann Smith">>], values(<<"fpushMentionsOnly">>, S)),
    ?assertEqual(<<"anotherimAndroid">>, hd(values(<<"pushModule">>, S))),
    %% nothing valid: no list; no list given: none made; no form: none
    ?assertEqual([], [F || #xdata_field{var = <<"fpushMuted">>} = F
                               <- (sanitize(mute_registration([<<"/x">>], undefined)))#xdata.fields]),
    ?assertEqual(registration([{<<"token">>, <<"t">>}]), sanitize(registration([{<<"token">>, <<"t">>}]))),
    ?assertEqual(undefined, sanitize(undefined)),
    %% one list in two fields is one list
    Twice = #xdata{type = submit, fields = [list_field(<<"fpushMuted">>, [<<"a@example.org">>]),
                                            list_field(<<"fpushMuted">>, [<<"b@example.org">>])]},
    ?assertEqual([<<"a@example.org">>, <<"b@example.org">>], values(<<"fpushMuted">>, sanitize(Twice))).

%% At most 1000 values a list, each at most 3071 bytes, 128 KiB in all.
sanitize_limits_test() ->
    Many = [<<"u", (integer_to_binary(I))/binary, "@example.org">> || I <- lists:seq(1, 1200)],
    S = sanitize(mute_registration(Many, [<<"r@conference.example.org n", (integer_to_binary(I))/binary>>
                                          || I <- lists:seq(1, 1001)])),
    ?assertEqual(lists:sublist(Many, 1000), values(<<"fpushMuted">>, S)),
    ?assertEqual(1000, length(values(<<"fpushMentionsOnly">>, S))),
    Long = <<(binary:copy(<<"a">>, 3060))/binary, "@example.org">>,   % 3072 bytes
    ?assertEqual([<<"ok@example.org">>],
                 values(<<"fpushMuted">>, sanitize(mute_registration([Long, <<"ok@example.org">>], undefined)))),
    %% 996-byte values (a local part of 984): 131 fit in 128 KiB
    Big = [<<(binary:copy(<<"b">>, 980))/binary, (integer_to_binary(1000 + I))/binary, "@example.org">>
           || I <- lists:seq(1, 200)],
    Kept = values(<<"fpushMuted">>, sanitize(mute_registration(Big, undefined))),
    ?assertEqual(lists:sublist(Big, 131), Kept),
    ?assert(iolist_size(Kept) =< 131072).

%% A contact muted for good, or until a time still ahead: no push. Expired,
%% another contact, or a list without it: as before.
muted_contact_test() ->
    Msg = incoming(<<"hi">>, []),
    ?assertEqual(skip, mform(sanitize(mute_registration([<<"bob@example.org">>], undefined)), Msg)),
    ?assertEqual(muted, verdict(mute_registration([<<"bob@example.org">>], undefined), Msg)),
    ?assertEqual(skip, mform(mute_registration([<<"bob@example.org 1800000001">>], undefined), Msg)),
    ?assertMatch({ok, _}, mform(mute_registration([<<"bob@example.org 1800000000">>], undefined), Msg)),
    ?assertMatch({ok, _}, mform(mute_registration([<<"bob@example.org 1700000000">>], undefined), Msg)),
    ?assertMatch({ok, _}, mform(mute_registration([<<"alice@example.org">>], undefined), Msg)),
    ?assertMatch({ok, _}, mform(mute_registration([], []), Msg)),
    %% a malformed until counts for nothing; another entry for bob still does
    ?assertMatch({ok, _}, mform(mute_registration([<<"bob@example.org soon">>], undefined), Msg)),
    ?assertEqual(skip, mform(mute_registration([<<"bob@example.org soon">>, <<"bob@example.org">>], undefined), Msg)),
    %% the OMEMO message, the received carbon, sealed or not
    Reg = sanitize(mute_registration([<<"bob@example.org">>], undefined)),
    {Sealed, _} = sealed_registration(),
    SealedReg = Sealed#xdata{fields = Sealed#xdata.fields ++ [list_field(<<"fpushMuted">>, [<<"bob@example.org">>])]},
    [?assertEqual(skip, mform(R, P))
     || R <- [Reg, SealedReg],
        P <- [Msg, incoming(none, [omemo(<<"urn:xmpp:omemo:2">>, true)]),
              carbon(received, msg(?PEER, {<<"ann">>, <<"example.com">>, <<"laptop">>}, <<"x">>, []))]].

%% A call from a muted contact or room rings all the same.
calls_never_filtered_test() ->
    Call = incoming(none, [propose()]),
    Reg = mute_registration([<<"bob@example.org">>], [<<"bob@example.org bob">>]),
    {ok, F} = mform(Reg, Call),
    ?assertEqual(<<"voip">>, field(<<"fpushKind">>, F)),
    ?assertEqual(push, verdict(Reg, Call)).

%% A muted room: its groupchat messages, mention or not, none. A private
%% message from an occupant (the muc#user <x/> the room adds) is its own
%% chat, as libtacky keeps it (room@service/nick, never in the lists): it
%% pushes, relayed as a carbon or a MucSub event too; one without the
%% marker reads as the room's own message and is held.
muted_room_test() ->
    Reg = mute_registration([?ROOM_BARE], [<<?ROOM_BARE/binary, " ann">>]),
    ?assertEqual(skip, mform(Reg, groupchat(<<"ann: hi">>, []))),
    ?assertEqual(skip, mform(Reg, groupchat(none, [omemo(<<"urn:xmpp:omemo:2">>, true)]))),
    ?assertEqual(skip, mform(Reg, msg(?ROOM, ?ME, <<"psst">>, []))),
    Pm = msg(?ROOM, ?ME, <<"psst">>, [el(<<"x">>, <<"http://jabber.org/protocol/muc#user">>)]),
    ?assertMatch({ok, _}, mform(Reg, Pm)),
    ?assertMatch({ok, _}, mform(Reg, Pm#message{sub_els = [#muc_user{}]})),
    ?assertMatch({ok, _}, mform(Reg, carbon(received, Pm))),
    ?assertEqual(push, verdict(Reg, Pm)),
    %% the room's own (bare) message with the marker is the room's
    ?assertEqual(skip, mform(Reg, (msg({<<"room">>, <<"conference.example.org">>, <<>>}, ?ME, <<"x">>,
                                       [el(<<"x">>, <<"http://jabber.org/protocol/muc#user">>)])))),
    %% a contact the room's mute does not name
    ?assertMatch({ok, _}, mform(Reg, incoming(<<"hi">>, []))).

%% Mentions only: a groupchat message pushes when its body names the nick,
%% in any case, not inside a word; or when a XEP-0372 mention reference
%% points at room/nick; or when it is encrypted. Otherwise not.
mentions_only_test() ->
    Reg = sanitize(mute_registration(undefined, [<<?ROOM_BARE/binary, " ann">>])),
    Push = [<<"ann: hi">>, <<"hey Ann, look">>, <<"@ann">>, <<"ANN">>, <<"ping ann">>,
            <<"(ann)">>, <<"ann?">>, <<"hi\nann.">>, <<"«ann»"/utf8>>],
    NoPush = [<<"hi all">>, <<"annabel">>, <<"joanne">>, <<"ann_bot">>, <<"anna: hi">>, <<"ann2">>],
    [?assertMatch({{ok, _}, _}, {mform(Reg, groupchat(B, [])), B}) || B <- Push],
    [?assertEqual({skip, B}, {mform(Reg, groupchat(B, [])), B}) || B <- NoPush],
    ?assertEqual(not_mentioned, verdict(Reg, groupchat(<<"hi all">>, []))),
    %% another room, and a private message from this one: as before
    ?assertMatch({ok, _}, mform(Reg, (msg({<<"other">>, <<"conference.example.org">>, <<"x">>}, ?ME,
                                          <<"hi all">>, []))#message{type = groupchat})),
    ?assertMatch({ok, _}, mform(Reg, msg(?ROOM, ?ME, <<"psst">>, []))),
    %% OMEMO in the room: the mention cannot be seen, held (its fallback
    %% body, naming the nick or not, is not what was said); a mention
    %% reference in the clear still lets it through
    ?assertEqual(skip, mform(Reg, groupchat(<<"I sent you an OMEMO encrypted message">>,
                                            [omemo(<<"eu.siacs.conversations.axolotl">>, true)]))),
    ?assertEqual(skip, mform(Reg, groupchat(<<"ann: OMEMO">>, [omemo(<<"eu.siacs.conversations.axolotl">>, true)]))),
    ?assertEqual(not_mentioned, verdict(Reg, groupchat(none, [omemo(<<"urn:xmpp:omemo:2">>, true)]))),
    ?assertEqual(skip, mform(Reg, groupchat(none, [el(<<"openpgp">>, <<"urn:xmpp:openpgp:0">>)]))),
    ?assertMatch({ok, _}, mform(Reg, groupchat(none, [omemo(<<"urn:xmpp:omemo:2">>, true),
                                                      mention(<<"xmpp:room@conference.example.org/ann">>)]))),
    %% our own message's echo, from our nick, is no mention
    ?assertEqual(skip, mform(Reg, (msg({<<"room">>, <<"conference.example.org">>, <<"ann">>}, ?ME,
                                       <<"ann here">>, []))#message{type = groupchat})).

mention(Uri) ->
    el(<<"reference">>, <<"urn:xmpp:reference:0">>, [{<<"type">>, <<"mention">>}, {<<"uri">>, Uri}], []).

mention_reference_test() ->
    Reg = mute_registration(undefined, [<<?ROOM_BARE/binary, " Ann Smith">>]),
    ?assertMatch({ok, _}, mform(Reg, groupchat(<<"hi Ann Smith!">>, []))),
    ?assertMatch({ok, _}, mform(Reg, groupchat(<<"hi ann smith">>, []))),
    ?assertEqual(skip, mform(Reg, groupchat(<<"hi Ann">>, []))),
    [?assertMatch({{ok, _}, _}, {mform(Reg, groupchat(<<"hi you">>, [mention(U)])), U})
     || U <- [<<"xmpp:room@conference.example.org/Ann%20Smith">>,
              <<"xmpp:room@conference.example.org/Ann Smith">>,
              <<"room@conference.example.org/Ann Smith">>,
              <<"xmpp:Room@Conference.example.org/Ann%20Smith?message">>,
              %% the account itself, as libtacky counts a mention
              <<"xmpp:ann@example.com">>, <<"xmpp:Ann@Example.com?message">>]],
    [?assertEqual({skip, U}, {mform(Reg, groupchat(<<"hi you">>, [mention(U)])), U})
     || U <- [<<"xmpp:room@conference.example.org/Bob">>,
              <<"xmpp:ann@example.com/phone">>, <<"xmpp:bob@example.com">>,
              <<"xmpp:other@conference.example.org/Ann%20Smith">>,
              <<"xmpp:room@conference.example.org">>]],
    %% only a mention reference
    Other = el(<<"reference">>, <<"urn:xmpp:reference:0">>,
               [{<<"type">>, <<"data">>}, {<<"uri">>, <<"xmpp:room@conference.example.org/Ann%20Smith">>}], []),
    ?assertEqual(skip, mform(Reg, groupchat(<<"hi you">>, [Other]))),
    %% a nick with pattern characters is a literal
    Dots = mute_registration(undefined, [<<?ROOM_BARE/binary, " a.n*n">>]),
    ?assertMatch({ok, _}, mform(Dots, groupchat(<<"a.n*n: hi">>, []))),
    ?assertEqual(skip, mform(Dots, groupchat(<<"axnnn: hi">>, []))),
    %% a nick that is not ASCII, in another case
    Zoe = sanitize(mute_registration(undefined, [<<?ROOM_BARE/binary, " Zoë"/utf8>>])),
    ?assertMatch({ok, _}, mform(Zoe, groupchat(<<"ZOË: hi"/utf8>>, []))),
    ?assertEqual(skip, mform(Zoe, groupchat(<<"Zoëy: hi"/utf8>>, []))).

%% Without the lists, or with both empty, a registration pushes exactly as
%% before; the mute lists never go to the app server.
no_lists_as_before_test() ->
    Stanzas = [incoming(<<"hi">>, []), groupchat(<<"hi all">>, []), incoming(none, [propose()]),
               incoming(none, [omemo(<<"urn:xmpp:omemo:2">>, true)])],
    [?assertEqual(form(registration([]), P, mute_opts()), mform(mute_registration(L1, L2), P))
     || P <- Stanzas, {L1, L2} <- [{undefined, undefined}, {[], []}]],
    [?assertEqual(push, mod_another_push:push_filter(R, P, recv, ?NOW))
     || P <- Stanzas, R <- [undefined, registration([])]],
    Reg = mute_registration([<<"bob@example.org">>], [<<?ROOM_BARE/binary, " ann">>]),
    #xdata{fields = Fwd} = mod_another_push:forwarded_options(Reg),
    ?assertEqual([<<"FORM_TYPE">>, <<"pushModule">>], [V || #xdata_field{var = V} <- Fwd]),
    ?assertEqual(undefined, mod_another_push:forwarded_options(undefined)),
    %% no state: the plain rule
    ?assert((mod_another_push:wake_predicate(#{}))(incoming(<<"hi">>, []))).

%% ---------------------------------------------------------------- counts

-define(ALICE, {<<"alice">>, <<"example.org">>, <<"phone">>}).

%% An IQ of From's to its own PEP, publishing to (or getting) Node, as
%% the c2s hands it to user_send_packet: the <pubsub/> undecoded.
mds_iq(From, Type, Node) ->
    Child = case Type of set -> <<"publish">>; get -> <<"items">> end,
    #iq{type = Type, id = <<"mds1">>, from = j(From),
        sub_els = [el(<<"pubsub">>, <<"http://jabber.org/protocol/pubsub">>,
                      [#xmlel{name = Child, attrs = [{<<"node">>, Node}],
                              children = [#xmlel{name = <<"item">>}]}])]}.

%% What counts as the user at a session (is_activity/1), XEP-0490's read
%% position included: a set publishing to urn:xmpp:mds:displayed:0,
%% undecoded or decoded; not a publish to another node, a get, a
%% <pubsub/> in another namespace, or a presence.
activity_test() ->
    Mds = <<"urn:xmpp:mds:displayed:0">>,
    ?assert(mod_another_push:is_activity(msg(?ME, ?PEER, <<"hi">>, []))),
    ?assert(mod_another_push:is_activity(mds_iq(?ME, set, Mds))),
    ?assert(mod_another_push:is_activity(
              #iq{type = set, id = <<"mds2">>, from = j(?ME),
                  sub_els = [#pubsub{publish = #ps_publish{node = Mds}}]})),
    ?assertNot(mod_another_push:is_activity(mds_iq(?ME, set, <<"urn:xmpp:microblog:0">>))),
    ?assertNot(mod_another_push:is_activity(mds_iq(?ME, get, Mds))),
    ?assertNot(mod_another_push:is_activity(
                 #iq{type = set, id = <<"mds3">>, from = j(?ME),
                     sub_els = [el(<<"pubsub">>, <<"urn:example:not-pubsub">>,
                                   [#xmlel{name = <<"publish">>, attrs = [{<<"node">>, Mds}]}])]})),
    ?assertNot(mod_another_push:is_activity(#presence{from = j(?ME)})).

%% A queue of 3 messages from alice and 2 from bob, between receipts, a
%% call, a key transport and the account's own sent carbon: counted by
%% sender, the calls and the rest not at all.
pending_counts_test() ->
    A = msg(?ALICE, ?ME, <<"a">>, []),
    B = incoming(<<"b">>, []),
    Receipt = incoming(none, [el(<<"received">>, <<"urn:xmpp:receipts">>, [{<<"id">>, <<"x">>}], [])]),
    Queue = [Receipt, A, B, msg(?ALICE, ?ME, none, [omemo(<<"urn:xmpp:omemo:2">>, true)]),
             incoming(none, [propose()]), incoming(none, [omemo(<<"urn:xmpp:omemo:2">>, false)]),
             carbon(received, B), carbon(sent, msg(?ME, ?PEER, <<"x">>, [])), A,
             #presence{from = j(?PEER), to = j(?ME)}],
    ?assertEqual([{<<"alice@example.org">>, 3}, {<<"bob@example.org">>, 2}],
                 mod_another_push:pending_counts(Queue)),
    ?assertEqual([], mod_another_push:pending_counts([Receipt])).

%% ---------------------------------------------------------------- the counts' storage
%%
%% The counts live in the module's backend, cluster-wide: these run a real
%% ejabberd (the release's own, started from test/ejabberd_test.yml) with
%% mod_another_push on example.com (db_type mnesia) and on sql.example
%% (db_type sql, SQLite), named fpush_a@127.0.0.1 so that a second node can
%% join its Mnesia cluster.

-define(MNESIA_HOST, <<"example.com">>).
-define(SQL_HOST, <<"sql.example">>).
-define(PUSH, {<<>>, <<"push.example.com">>, <<>>}).

storage_test_() ->
    {setup, fun start_ejabberd/0, fun stop_ejabberd/1,
     fun(_) ->
             [{timeout, 60, {"counts in " ++ binary_to_list(H), fun() -> device_counts(H) end}}
              || H <- [?MNESIA_HOST, ?SQL_HOST]] ++
             [{timeout, 60, {"concurrent pushes in " ++ binary_to_list(H), fun() -> concurrent_counts(H) end}}
              || H <- [?MNESIA_HOST, ?SQL_HOST]] ++
             [{timeout, 60, {"expiry in " ++ binary_to_list(H), fun() -> expiry(H) end}}
              || H <- [?MNESIA_HOST, ?SQL_HOST]] ++
             [{timeout, 60, {"unregistering in " ++ binary_to_list(H), fun() -> unregister_resets(H) end}}
              || H <- [?MNESIA_HOST, ?SQL_HOST]] ++
             [{timeout, 60, {"muted pushes in " ++ binary_to_list(H), fun() -> muted_push_path(H) end}}
              || H <- [?MNESIA_HOST, ?SQL_HOST]] ++
             [{timeout, 60, {"a session's mute lists in " ++ binary_to_list(H),
                             fun() -> session_wake_predicate(H) end}}
              || H <- [?MNESIA_HOST, ?SQL_HOST]] ++
             [{timeout, 120, {"two Mnesia nodes", fun two_nodes/0}}] ++
             [{timeout, 30, {Name, F}}
              || {Name, F} <- [{"grace: the option", fun grace_option/0},
                               {"grace: a message held, a call not, counts kept", fun grace_holds_messages/0},
                               {"grace: over after the period", fun grace_expires/0},
                               {"grace: the active device's own registration", fun grace_active_device/0},
                               {"grace: an own displayed marker", fun grace_displayed_marker/0},
                               {"grace: an own XEP-0490 read position", fun grace_read_position/0},
                               {"grace: what does not start it", fun grace_not_started/0},
                               {"grace: grace_period 0", fun grace_disabled/0},
                               {"grace: a session going pending", fun grace_pending_session/0},
                               {"grace and mute lists together", fun grace_and_mute/0},
                               {"grace and mute lists in a pending queue", fun grace_and_mute_pending/0}]]
     end}.

start_ejabberd() ->
    Dir = "/tmp/fpush-test-" ++ integer_to_list(erlang:unique_integer([positive])),
    ok = filelib:ensure_path(Dir ++ "/mnesia"),
    Config = Dir ++ "/ejabberd.yml",
    {ok, Yml} = file:read_file(filename:join(filename:dirname(code:which(?MODULE)), "ejabberd_test.yml")),
    ok = file:write_file(Config, binary:replace(Yml, <<"@DIR@">>, list_to_binary(Dir), [global])),
    os:putenv("EJABBERD_CONFIG_PATH", Config),
    os:putenv("EJABBERD_LOG_PATH", Dir ++ "/ejabberd.log"),
    application:set_env(mnesia, dir, Dir ++ "/mnesia"),
    {ok, _} = net_kernel:start('fpush_a@127.0.0.1', #{name_domain => longnames}),
    {ok, _} = application:ensure_all_started(ejabberd),
    Dir.

stop_ejabberd(_Dir) ->
    application:stop(ejabberd),
    ok.

device(Host, Node) ->
    mod_another_push:device_key(Host, ?PUSH, Node).

-define(A, <<"alice@example.org">>).
-define(B, <<"bob@example.org">>).

%% A device's counts: seeded from the queue less the stanza being pushed,
%% one more per push, per sender and in total, separate per device, and
%% from zero again after a reset (enable, disable, resumed session). The
%% count goes into the summary: per sender sealed, the total in the clear.
device_counts(Host) ->
    Dev = device(Host, <<"node-1">>),
    Other = device(Host, <<"node-2">>),
    mod_another_push:reset_counts(Dev),
    mod_another_push:reset_counts(Other),
    A = msg(?ALICE, ?ME, <<"a">>, []),
    B = incoming(<<"b">>, []),
    %% the session went pending with 3 from alice and 2 from bob queued;
    %% the first of alice's is pushed (and counted by the push)
    ok = mod_another_push:seed_counts(Dev, mod_another_push:pending_counts([A, B, A, B, A]), A),
    ?assertEqual({3, 5}, mod_another_push:bump_count(Dev, ?A)),
    ?assertEqual({3, 6}, mod_another_push:bump_count(Dev, ?B)),
    ?assertEqual({1, 1}, mod_another_push:bump_count(Other, ?B)),
    ?assertEqual({4, 7}, mod_another_push:bump_count(Dev, ?A)),
    %% the summary with those counts
    {Reg, Priv} = sealed_registration(),
    {ok, Sealed} = form(Reg, A, (opts())#{count => 4, total => 7}),
    ?assertEqual(<<"4">>, proplists:get_value(<<"message-count">>, fields(opened(Sealed, Priv)))),
    {ok, Plain} = form(registration([]), A, (opts())#{count => 4, total => 7}),
    ?assertEqual(<<"7">>, field(<<"message-count">>, Plain)),
    %% the device is back: from zero; the other device keeps its own
    ok = mod_another_push:reset_counts(Dev),
    ?assertEqual({1, 1}, mod_another_push:bump_count(Dev, ?B)),
    ?assertEqual({2, 2}, mod_another_push:bump_count(Other, ?B)),
    %% a seed of a queue whose only message is the one pushed: from zero
    ok = mod_another_push:seed_counts(Dev, mod_another_push:pending_counts([A]), A),
    ?assertEqual({1, 1}, mod_another_push:bump_count(Dev, ?A)).

%% Pushes for one device at once, as from several c2s processes and
%% routers: every one counted, none lost to a read-modify-write race.
concurrent_counts(Host) ->
    Dev = device(Host, <<"node-concurrent">>),
    mod_another_push:reset_counts(Dev),
    Self = self(),
    Pids = [spawn_link(fun() ->
                               [mod_another_push:bump_count(Dev, S) || _ <- lists:seq(1, 10)],
                               Self ! {done, self()}
                       end) || S <- lists:append(lists:duplicate(4, [?A, ?B]))],
    [receive {done, P} -> ok after 50000 -> error(timeout) end || P <- Pids],
    ?assertEqual({41, 81}, mod_another_push:bump_count(Dev, ?A)),
    ?assertEqual({41, 82}, mod_another_push:bump_count(Dev, ?B)).

%% delete_old_fpush_sessions expires counts with the sessions: a count not
%% touched since the cut-off goes, a newer one stays.
expiry(Host) ->
    Mod = gen_mod:db_mod(Host, mod_another_push),
    Dev = device(Host, <<"node-expiry">>),
    mod_another_push:reset_counts(Dev),
    {1, 1} = mod_another_push:bump_count(Dev, ?A),
    Past = misc:usec_to_now(erlang:system_time(microsecond) - 3600000000),
    ok = Mod:delete_old_counts(Host, Past),
    ?assertEqual({2, 2}, mod_another_push:bump_count(Dev, ?A)),
    Future = misc:usec_to_now(erlang:system_time(microsecond) + 3600000000),
    ok = Mod:delete_old_counts(Host, Future),
    ?assertEqual({1, 1}, mod_another_push:bump_count(Dev, ?A)).

%% A registration removed (a push service's error, the user deleted) takes
%% its counts along.
unregister_resets(Host) ->
    Mod = gen_mod:db_mod(Host, mod_another_push),
    Node = <<"node-unregister">>,
    Dev = device(Host, Node),
    mod_another_push:reset_counts(Dev),
    ID = erlang:timestamp(),
    {ok, _} = Mod:store_session(<<"ann">>, Host, ID, jid:make(?PUSH), Node, undefined),
    {1, 1} = mod_another_push:bump_count(Dev, ?A),
    {2, 2} = mod_another_push:bump_count(Dev, ?A),
    ok = mod_another_push:delete_session(<<"ann">>, Host, ID),
    ?assertEqual({1, 1}, mod_another_push:bump_count(Dev, ?A)),
    mod_another_push:reset_counts(Dev).

%% Two cluster nodes, each with its RAM copy of fpush_count: pushes from
%% both at once for one device all count; the second node stopping loses
%% nothing, nor does this node losing its own copy (the other one's
%% restores it); a node coming back gets the counts from the cluster.
two_nodes() ->
    Dev = device(?MNESIA_HOST, <<"node-cluster">>),
    mod_another_push:reset_counts(Dev),
    Peer1 = start_peer(fpush_b),
    {Peer, PeerNode} = Peer1,
    Self = self(),
    Bump = fun(Where) ->
                   spawn_link(fun() ->
                                      [ok_count(erpc:call(Where, mod_another_push_mnesia, bump_count,
                                                          [Dev, S, erlang:timestamp()]))
                                       || _ <- lists:seq(1, 25), S <- [?A, ?B]],
                                      Self ! {done, self()}
                              end)
           end,
    Pids = [Bump(N) || N <- [node(), PeerNode, node(), PeerNode]],
    [receive {done, P} -> ok after 60000 -> error(timeout) end || P <- Pids],
    ?assertEqual({ok, {101, 201}}, erpc:call(PeerNode, mod_another_push_mnesia, bump_count,
                                             [Dev, ?A, erlang:timestamp()])),
    ?assertEqual({102, 202}, mod_another_push:bump_count(Dev, ?A)),
    %% the other node goes: nothing lost here
    peer:stop(Peer),
    ?assertEqual({101, 203}, mod_another_push:bump_count(Dev, ?B)),
    %% it comes back: the cluster's counts are its own again
    {Peer2, PeerNode2} = start_peer(fpush_b),
    ?assertEqual({ok, {103, 204}}, erpc:call(PeerNode2, mod_another_push_mnesia, bump_count,
                                             [Dev, ?A, erlang:timestamp()])),
    %% this node loses its own copy of the table; the peer's restores it
    {atomic, ok} = mnesia:del_table_copy(fpush_count, node()),
    {atomic, ok} = mnesia:add_table_copy(fpush_count, node(), ram_copies),
    ok = mnesia:wait_for_tables([fpush_count], 10000),
    ?assertEqual({104, 205}, mod_another_push:bump_count(Dev, ?A)),
    peer:stop(Peer2),
    mod_another_push:reset_counts(Dev).

ok_count({ok, {_, _}}) -> ok.

%% The mute lists in the push path, on a running ejabberd: a message from a
%% muted chat or an unmentioned one in a mentions-only room sends nothing
%% and is not counted; any other message is sent and counted, with the
%% registration's publish-options less the mute lists (the app server is
%% not told, and another-fpush refuses more than 5 options); a call from a
%% muted chat goes. The push_send_notification hook catches what would go.
muted_push_path(Host) ->
    Node = <<"node-muted">>,
    Dev = device(Host, Node),
    mod_another_push:reset_counts(Dev),
    Self = self(),
    Hook = fun(IQ, _Pkt) -> Self ! {pushed, IQ}, drop end,
    ejabberd_hooks:add(push_send_notification, Host, Hook, 10),
    try
        Reg = mod_another_push:sanitize_registration(
                undefined, mute_registration([<<"bob@example.org">>],
                                             [<<?ROOM_BARE/binary, " ann">>])),
        Notify = fun(Pkt) ->
                         mod_another_push:notify(Host, ?PUSH, Node, Reg, Pkt,
                                                  mod_another_push:get_direction(Pkt), normal,
                                                  fun(_) -> ok end)
                 end,
        Pushed = fun() -> receive {pushed, IQ} -> IQ after 2000 -> none end end,
        %% muted: nothing, nothing counted
        ok = Notify(incoming(<<"hi">>, [])),
        ok = Notify(groupchat(<<"hi all">>, [])),
        ?assertEqual(none, Pushed()),
        %% alice and a mention: sent, counted
        ok = Notify(msg(?ALICE, ?ME, <<"a">>, [])),
        #iq{sub_els = [#pubsub{publish_options = #xdata{fields = Opts}}]} = Pushed(),
        ?assertEqual([<<"FORM_TYPE">>, <<"pushModule">>], [V || #xdata_field{var = V} <- Opts]),
        ok = Notify(groupchat(<<"ann: hi">>, [])),
        ?assertNotEqual(none, Pushed()),
        %% bob's call goes all the same
        ok = Notify(incoming(none, [propose()])),
        ?assertNotEqual(none, Pushed()),
        ?assertEqual({2, 3}, mod_another_push:bump_count(Dev, ?A))
    after
        ejabberd_hooks:delete(push_send_notification, Host, Hook, 10),
        mod_another_push:reset_counts(Dev)
    end.

%% A session's view (the pending queue, mod_another_push_keepalive): its
%% registration looked up and its lists applied; a session without one
%% has the plain rule.
session_wake_predicate(Host) ->
    Mod = gen_mod:db_mod(Host, mod_another_push),
    ID = erlang:timestamp(),
    Reg = mod_another_push:sanitize_registration(
            undefined, mute_registration([<<"bob@example.org">>], undefined)),
    {ok, _} = Mod:store_session(<<"ann">>, Host, ID, jid:make(?PUSH), <<"node-pred">>, Reg),
    State = #{jid => jid:make(<<"ann">>, Host, <<"phone">>), fpush_session_id => ID},
    Wakes = mod_another_push:wake_predicate(State),
    ?assertNot(Wakes(incoming(<<"hi">>, []))),
    ?assert(Wakes(msg(?ALICE, ?ME, <<"a">>, []))),
    ?assert(Wakes(incoming(none, [propose()]))),
    ?assertNot(Wakes(incoming(none, [el(<<"composing">>, <<"http://jabber.org/protocol/chatstates">>)]))),
    ?assertNot(mod_another_push:wakes_device(State, incoming(<<"hi">>, []))),
    ?assert(mod_another_push:wakes_device(#{}, incoming(<<"hi">>, []))),
    ok = mod_another_push:delete_session(<<"ann">>, Host, ID).

%% A second Erlang node from the same release, joined to this node's
%% Mnesia with a RAM copy of fpush_count, as ejabberd_mnesia gives a node
%% that joins the cluster.
start_peer(Name) ->
    Root = code:root_dir(),
    [Erl | _] = filelib:wildcard(Root ++ "/erts-*/bin/erl"),
    [Boot | _] = filelib:wildcard(Root ++ "/releases/*/start_clean.boot"),
    Args = ["-boot", filename:rootname(Boot), "-boot_var", "RELEASE_LIB", Root ++ "/lib",
            "-pa" | code:get_path()],
    {ok, Peer, PeerNode} = peer:start(#{name => Name, host => "127.0.0.1", longnames => true,
                                        exec => Erl, args => Args}),
    ok = erpc:call(PeerNode, mnesia, start, []),
    {ok, [_]} = erpc:call(PeerNode, mnesia, change_config, [extra_db_nodes, [node()]]),
    case mnesia:add_table_copy(fpush_count, PeerNode, ram_copies) of
        {atomic, ok} -> ok;
        {aborted, {already_exists, _, _}} -> ok
    end,
    ok = erpc:call(PeerNode, mnesia, wait_for_tables, [[fpush_count], 10000]),
    {Peer, PeerNode}.

%% ---------------------------------------------------------------- the grace period
%%
%% While the user is busy on one device (sends a message or a displayed
%% marker from it), the account's other devices are not woken for
%% messages for grace_period seconds; a call still rings. These run in the
%% same ejabberd as the storage cases: the account's own stanzas go
%% through the user_send_packet hook as a c2s process would hand them
%% over, and the pushes notify/5 would send are caught by a
%% push_send_notification hook (which drops them) instead of routed.

-define(GRACE_MS, 120000).

%% Android's registration (a shared module: messages and calls).
phone(ID, Node) ->
    {ID, ?PUSH, Node, registration([{<<"pushModule">>, <<"anotherimAndroid">>}])}.
phone(Node) ->
    phone(session_id(), Node).

%% A c2s session's ID, as ejabberd_sm gives it: unique (two
%% erlang:timestamp() calls in a row can return the same value).
session_id() ->
    {1, erlang:unique_integer([positive, monotonic]), 0}.

%% The account's own stanza, sent from Resource (whose session's push
%% registration is PushID, or none), through the hook.
send(Host, U, Resource, PushID, Pkt) ->
    State0 = #{jid => jid:make(U, Host, Resource)},
    State = case PushID of
                undefined -> State0;
                _ -> State0#{fpush_session_id => PushID}
            end,
    {Pkt, State} = mod_another_push:user_send_packet({Pkt, State}),
    ok.

%% The account writes to bob from Resource.
writes(Host, U, Resource) ->
    send(Host, U, Resource, undefined, msg({U, Host, Resource}, ?PEER, <<"I am here">>, [])).

push_message(Host, U, Clients, Pkt) ->
    mod_another_push:notify(U, Host, Clients, Pkt, mod_another_push:get_direction(Pkt)).

capture_push(drop, _Pkt) ->
    drop;
capture_push(IQ, _Pkt) ->
    case whereis(fpush_capture) of
        undefined -> IQ;
        Pid -> Pid ! {push, IQ}, drop
    end.

capture(Host) ->
    register(fpush_capture, self()),
    ejabberd_hooks:add(push_send_notification, Host, ?MODULE, capture_push, 10).

uncapture(Host) ->
    ejabberd_hooks:delete(push_send_notification, Host, ?MODULE, capture_push, 10),
    unregister(fpush_capture),
    pushes(),
    ok.

%% The forms of the pushes sent so far (notify/5 runs in the caller).
pushes() ->
    receive
        {push, #iq{sub_els = [#pubsub{publish = #ps_publish{items = [#ps_item{sub_els = [#push_notification{xdata = F}]}]}}]}} ->
            [F | pushes()]
    after 0 ->
            []
    end.

%% The option: 120 seconds unless set, 0 where the host turns it off; a
%% negative number is refused.
grace_option() ->
    ?assertEqual(120, mod_another_push_opt:grace_period(?MNESIA_HOST)),
    ?assertEqual(120, mod_another_push_opt:grace_period(?SQL_HOST)),
    ?assertEqual(0, mod_another_push_opt:grace_period(<<"nograce.example">>)),
    ?assertEqual(120, proplists:get_value(grace_period, mod_another_push:mod_options(?MNESIA_HOST))),
    V = mod_another_push:mod_opt_type(grace_period),
    ?assertEqual(0, V(0)),
    ?assertEqual(300, V(300)),
    ?assertMatch({'EXIT', _}, catch V(-1)).

%% Not active anywhere: the message is pushed. The user writes from the
%% desktop (no push registration there): the next messages, with a body
%% or OMEMO, wake nothing and are not counted; a call rings all the same.
grace_holds_messages() ->
    H = ?MNESIA_HOST, U = <<"grace1">>, Node = <<"grace1-phone">>,
    Phone = phone(Node),
    Dev = device(H, Node),
    mod_another_push:reset_counts(Dev),
    capture(H),
    try
        ok = push_message(H, U, [Phone], incoming(<<"one">>, [])),
        [F1] = pushes(),
        ?assertEqual(<<"1">>, field(<<"message-count">>, F1)),
        ok = writes(H, U, <<"desktop">>),
        ok = push_message(H, U, [Phone], incoming(<<"two">>, [])),
        ok = push_message(H, U, [Phone], incoming(none, [omemo(<<"urn:xmpp:omemo:2">>, true)])),
        ok = push_message(H, U, [Phone], carbon(received, incoming(<<"three">>, []))),
        ?assertEqual([], pushes()),
        %% a call is never held
        ok = push_message(H, U, [Phone], incoming(none, [propose()])),
        [Call] = pushes(),
        ?assertEqual(<<"voip">>, field(<<"fpushKind">>, Call)),
        ?assertEqual(<<"call">>, field(<<"kind">>, Call)),
        %% the keepalive's wake-up (no stanza) is not a message: it goes
        ok = push_message(H, U, [Phone], none),
        ?assertEqual([undefined], pushes()),
        %% the three held messages were not counted: one so far
        ?assertEqual({2, 2}, mod_another_push:bump_count(Dev, ?B))
    after
        uncapture(H),
        mod_another_push:reset_counts(Dev)
    end.

%% The period runs out: grace_period after the last activity a message
%% goes again; just before, it is still held.
grace_expires() ->
    H = ?MNESIA_HOST, U = <<"grace2">>,
    Phone = phone(<<"grace2-phone">>),
    ok = writes(H, U, <<"desktop">>),
    Now = erlang:monotonic_time(millisecond),
    ?assertEqual([], mod_another_push:grace_clients(U, H, [Phone], Now)),
    ?assertEqual([], mod_another_push:grace_clients(U, H, [Phone], Now + ?GRACE_MS - 1000)),
    ?assertEqual([Phone], mod_another_push:grace_clients(U, H, [Phone], Now + ?GRACE_MS + 1)),
    %% another write starts it over
    ok = writes(H, U, <<"desktop">>),
    ?assertEqual([], mod_another_push:grace_clients(U, H, [Phone], erlang:monotonic_time(millisecond))).

%% The device the user is busy on keeps its own registration (it is online
%% anyway, or just went to sleep); the others are held. The last active
%% session is the one that counts.
grace_active_device() ->
    H = ?MNESIA_HOST, U = <<"grace3">>,
    PhoneID = session_id(),
    Phone = phone(PhoneID, <<"grace3-phone">>),
    Tablet = phone(<<"grace3-tablet">>),
    ok = send(H, U, <<"phone">>, PhoneID, msg({U, H, <<"phone">>}, ?PEER, <<"from the phone">>, [])),
    Now = erlang:monotonic_time(millisecond),
    ?assertEqual([Phone], mod_another_push:grace_clients(U, H, [Phone, Tablet], Now)),
    %% the user moves to the desktop: the phone is held too
    ok = writes(H, U, <<"desktop">>),
    ?assertEqual([], mod_another_push:grace_clients(U, H, [Phone, Tablet], erlang:monotonic_time(millisecond))).

%% Reading on another device: our own XEP-0333 <displayed/> marker, with
%% no body, in a chat or a room, starts the period too.
grace_displayed_marker() ->
    H = ?MNESIA_HOST,
    Marker = el(<<"displayed">>, <<"urn:xmpp:chat-markers:0">>, [{<<"id">>, <<"m1">>}], []),
    lists:foreach(
      fun({U, Type}) ->
              Phone = phone(<<U/binary, "-phone">>),
              Now0 = erlang:monotonic_time(millisecond),
              ?assertEqual([Phone], mod_another_push:grace_clients(U, H, [Phone], Now0)),
              Pkt = (msg({U, H, <<"desktop">>}, ?PEER, none, [Marker]))#message{type = Type},
              ?assert(mod_another_push:is_activity(Pkt)),
              ok = send(H, U, <<"desktop">>, undefined, Pkt),
              ?assertEqual([], mod_another_push:grace_clients(U, H, [Phone], erlang:monotonic_time(millisecond)))
      end, [{<<"grace4">>, chat}, {<<"grace4g">>, groupchat}]),
    %% a groupchat message of ours with a body too
    U = <<"grace4m">>, Phone = phone(<<"grace4m-phone">>),
    ok = send(H, U, <<"desktop">>, undefined,
              (msg({U, H, <<"desktop">>}, {<<"room">>, <<"conference.example.org">>, <<>>}, <<"hi all">>, []))#message{type = groupchat}),
    ?assertEqual([], mod_another_push:grace_clients(U, H, [Phone], erlang:monotonic_time(millisecond))).

%% Reading on another device as XEP-0490 says it: our own publish of the
%% read position to urn:xmpp:mds:displayed:0, through the hook as the c2s
%% hands it over (the <pubsub/> undecoded), starts the period.
grace_read_position() ->
    H = ?MNESIA_HOST, U = <<"grace4r">>,
    Phone = phone(<<"grace4r-phone">>),
    ?assertEqual([Phone], mod_another_push:grace_clients(U, H, [Phone], erlang:monotonic_time(millisecond))),
    %% a publish to another node, and a get of the read position, do not
    ok = send(H, U, <<"desktop">>, undefined, mds_iq({U, H, <<"desktop">>}, set, <<"urn:xmpp:microblog:0">>)),
    ok = send(H, U, <<"desktop">>, undefined, mds_iq({U, H, <<"desktop">>}, get, <<"urn:xmpp:mds:displayed:0">>)),
    ?assertEqual([Phone], mod_another_push:grace_clients(U, H, [Phone], erlang:monotonic_time(millisecond))),
    ok = send(H, U, <<"desktop">>, undefined, mds_iq({U, H, <<"desktop">>}, set, <<"urn:xmpp:mds:displayed:0">>)),
    ?assertEqual([], mod_another_push:grace_clients(U, H, [Phone], erlang:monotonic_time(millisecond))).

%% What does not start it: a message from another user (to us, or by
%% another account of the server), and our own stanzas with nothing read
%% or written -- a receipt, a chat state, an OMEMO key transport, an
%% error, a presence; nor an incoming message being pushed.
grace_not_started() ->
    H = ?MNESIA_HOST, U = <<"grace5">>,
    Phone = phone(<<"grace5-phone">>),
    capture(H),
    try
        %% another account of this server writes, to us
        ok = send(H, <<"bob">>, <<"laptop">>, undefined, msg({<<"bob">>, H, <<"laptop">>}, {U, H, <<>>}, <<"hello">>, [])),
        %% our own stanzas that are not reading or writing
        Own = [msg({U, H, <<"desktop">>}, ?PEER, none, [el(<<"received">>, <<"urn:xmpp:receipts">>, [{<<"id">>, <<"x">>}], [])]),
               msg({U, H, <<"desktop">>}, ?PEER, none, [el(<<"composing">>, <<"http://jabber.org/protocol/chatstates">>)]),
               msg({U, H, <<"desktop">>}, ?PEER, none, [omemo(<<"urn:xmpp:omemo:2">>, false)]),
               (msg({U, H, <<"desktop">>}, ?PEER, <<"bounced">>, []))#message{type = error},
               (msg({U, H, <<"desktop">>}, ?PEER, <<"headline">>, []))#message{type = headline}],
        [begin
             ?assertNot(mod_another_push:is_activity(P)),
             ok = send(H, U, <<"desktop">>, undefined, P)
         end || P <- Own],
        Presence = #presence{from = j({U, H, <<"desktop">>})},
        {Presence, _} = mod_another_push:user_send_packet({Presence, #{jid => j({U, H, <<"desktop">>})}}),
        %% an incoming message is pushed and does not hold the next
        ok = push_message(H, U, [Phone], incoming(<<"one">>, [])),
        ok = push_message(H, U, [Phone], incoming(<<"two">>, [])),
        ?assertMatch([_, _], pushes()),
        ?assertEqual([Phone], mod_another_push:grace_clients(U, H, [Phone], erlang:monotonic_time(millisecond)))
    after
        uncapture(H),
        mod_another_push:reset_counts(device(H, <<"grace5-phone">>))
    end.

%% grace_period: 0 -- the user writes from the desktop and the phone is
%% woken for every message all the same.
grace_disabled() ->
    H = <<"nograce.example">>, U = <<"grace6">>,
    Phone = phone(<<"grace6-phone">>),
    capture(H),
    try
        ok = writes(H, U, <<"desktop">>),
        ?assertEqual([Phone], mod_another_push:grace_clients(U, H, [Phone], erlang:monotonic_time(millisecond))),
        ok = push_message(H, U, [Phone], incoming(<<"one">>, [])),
        ?assertMatch([#xdata{}], pushes())
    after
        uncapture(H),
        mod_another_push:reset_counts(device(H, <<"grace6-phone">>))
    end.

%% The phone's session goes pending (stream management) while the user
%% writes on the desktop: its queued messages wake nothing and seed no
%% count, a queued call rings. Without the activity the same queue is
%% pushed, counted from the queue.
grace_pending_session() ->
    H = ?MNESIA_HOST,
    Mod = gen_mod:db_mod(H, mod_another_push),
    Pending = fun(U, Node, Stanzas) ->
                      ID = session_id(),
                      {ok, _} = Mod:store_session(U, H, ID, jid:make(?PUSH), Node,
                                                  registration([{<<"pushModule">>, <<"anotherimAndroid">>}])),
                      Queue = lists:foldl(fun({N, P}, Q) -> p1_queue:in({N, erlang:timestamp(), P}, Q) end,
                                          p1_queue:new(), lists:zip(lists:seq(1, length(Stanzas)), Stanzas)),
                      #{jid => jid:make(U, H, <<"phone">>), push_enabled => true, mgmt_state => pending,
                        mgmt_queue => Queue, fpush_session_id => ID}
              end,
    capture(H),
    try
        %% busy on the desktop
        U = <<"grace7">>, Node = <<"grace7-phone">>,
        Dev = device(H, Node),
        mod_another_push:reset_counts(Dev),
        ok = writes(H, U, <<"desktop">>),
        S1 = Pending(U, Node, [incoming(<<"one">>, []), incoming(<<"two">>, [])]),
        S1 = mod_another_push:c2s_session_pending(S1),
        ?assertEqual([], pushes()),
        ?assertEqual({1, 1}, mod_another_push:bump_count(Dev, ?B)),
        mod_another_push:reset_counts(Dev),
        S2 = Pending(U, Node, [incoming(<<"one">>, []), incoming(none, [propose()])]),
        S2 = mod_another_push:c2s_session_pending(S2),
        [Call] = pushes(),
        ?assertEqual(<<"voip">>, field(<<"fpushKind">>, Call)),
        mod_another_push:reset_counts(Dev),
        %% nobody busy: pushed, the queue counted
        U2 = <<"grace8">>, Node2 = <<"grace8-phone">>,
        mod_another_push:reset_counts(device(H, Node2)),
        S3 = Pending(U2, Node2, [incoming(<<"one">>, []), incoming(<<"two">>, [])]),
        S3 = mod_another_push:c2s_session_pending(S3),
        [F] = pushes(),
        ?assertEqual(<<"2">>, field(<<"message-count">>, F)),
        mod_another_push:reset_counts(device(H, Node2))
    after
        uncapture(H)
    end.

%% The mute lists and the grace period together: a message is held when
%% either says so, a call by neither; what is held is not counted.
grace_and_mute() ->
    H = ?MNESIA_HOST, U = <<"gracemute1">>, Node = <<"gracemute1-phone">>,
    Reg = mod_another_push:sanitize_registration(
            undefined, mute_registration([<<"bob@example.org">>], [<<?ROOM_BARE/binary, " ann">>])),
    Phone = {session_id(), ?PUSH, Node, Reg},
    Dev = device(H, Node),
    mod_another_push:reset_counts(Dev),
    capture(H),
    try
        %% nobody busy: the mute lists alone
        ok = push_message(H, U, [Phone], incoming(<<"muted bob">>, [])),
        ok = push_message(H, U, [Phone], groupchat(<<"hi all">>, [])),
        ?assertEqual([], pushes()),
        ok = push_message(H, U, [Phone], msg(?ALICE, ?ME, <<"a">>, [])),
        ok = push_message(H, U, [Phone], groupchat(<<"ann: hi">>, [])),
        ?assertMatch([_, _], pushes()),
        %% busy on the desktop: alice and the mention held as well
        ok = writes(H, U, <<"desktop">>),
        ok = push_message(H, U, [Phone], msg(?ALICE, ?ME, <<"b">>, [])),
        ok = push_message(H, U, [Phone], groupchat(<<"ann: again">>, [])),
        ok = push_message(H, U, [Phone], incoming(<<"muted bob">>, [])),
        ?assertEqual([], pushes()),
        %% the muted contact's call rings through both
        ok = push_message(H, U, [Phone], incoming(none, [propose()])),
        [Call] = pushes(),
        ?assertEqual(<<"voip">>, field(<<"fpushKind">>, Call)),
        %% alice once, the room once: nothing held was counted
        ?assertEqual({2, 3}, mod_another_push:bump_count(Dev, ?A))
    after
        uncapture(H),
        mod_another_push:reset_counts(Dev)
    end.

%% A session going pending with the mute lists: busy elsewhere, only a
%% queued call rings; nobody busy, the first message the lists let through
%% is pushed and only such messages seed the count.
grace_and_mute_pending() ->
    H = ?MNESIA_HOST,
    Mod = gen_mod:db_mod(H, mod_another_push),
    Reg = mod_another_push:sanitize_registration(
            undefined, mute_registration([<<"bob@example.org">>], undefined)),
    Pending = fun(U, Node, Stanzas) ->
                      ID = session_id(),
                      {ok, _} = Mod:store_session(U, H, ID, jid:make(?PUSH), Node, Reg),
                      Queue = lists:foldl(fun({N, P}, Q) -> p1_queue:in({N, erlang:timestamp(), P}, Q) end,
                                          p1_queue:new(), lists:zip(lists:seq(1, length(Stanzas)), Stanzas)),
                      #{jid => jid:make(U, H, <<"phone">>), push_enabled => true, mgmt_state => pending,
                        mgmt_queue => Queue, fpush_session_id => ID}
              end,
    Queue = [incoming(<<"muted">>, []), msg(?ALICE, ?ME, <<"a1">>, []), incoming(<<"muted">>, []),
             msg(?ALICE, ?ME, <<"a2">>, [])],
    capture(H),
    try
        U = <<"gracemute2">>, Node = <<"gracemute2-phone">>,
        Dev = device(H, Node),
        mod_another_push:reset_counts(Dev),
        ok = writes(H, U, <<"desktop">>),
        S1 = Pending(U, Node, Queue),
        S1 = mod_another_push:c2s_session_pending(S1),
        ?assertEqual([], pushes()),
        S2 = Pending(U, Node, Queue ++ [incoming(none, [propose()])]),
        S2 = mod_another_push:c2s_session_pending(S2),
        [Call] = pushes(),
        ?assertEqual(<<"voip">>, field(<<"fpushKind">>, Call)),
        ?assertEqual({1, 1}, mod_another_push:bump_count(Dev, ?A)),
        mod_another_push:reset_counts(Dev),
        %% nobody busy: alice's first pushed, her two counted, bob's not
        U2 = <<"gracemute3">>, Node2 = <<"gracemute3-phone">>,
        Dev2 = device(H, Node2),
        mod_another_push:reset_counts(Dev2),
        S3 = Pending(U2, Node2, Queue),
        S3 = mod_another_push:c2s_session_pending(S3),
        [F] = pushes(),
        ?assertEqual(<<"2">>, field(<<"message-count">>, F)),
        %% bob: none of his; the total: alice's two, and this one
        ?assertEqual({1, 3}, mod_another_push:bump_count(Dev2, ?B)),
        mod_another_push:reset_counts(Dev2)
    after
        uncapture(H)
    end.
