%%% mod_matrix_gw_ns: the gateway's namespaces under both of their names
%%% (since 2026-11-21 https://ns.another.im/..., libtacky 1.2.x's
%%% urn:tacky:... alike), as the router's filter_packet sees stanzas to
%%% and from the gateway.
-module(mod_matrix_gw_ns_tests).

-export([once/1]).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(NS, mod_matrix_gw_ns).
%% since megolm-0 the one pair left is matrix-rtc/0's: the renaming is
%% checked on it under both macros
-define(E2E, <<"https://ns.another.im/matrix-rtc/0">>).
-define(E2E_OLD, <<"urn:tacky:matrix-rtc:0">>).
-define(MEGOLM, <<"https://ns.another.im/megolm/0">>).
-define(RETIRED, <<"https://ns.another.im/matrix-e2e/0">>).
-define(RETIRED_OLD, <<"urn:tacky:matrix-e2e:0">>).
-define(RTC, <<"https://ns.another.im/matrix-rtc/0">>).
-define(RTC_OLD, <<"urn:tacky:matrix-rtc:0">>).
-define(GW, <<"matrix.example.com">>).
-define(USER, <<"kim@example.com/phone">>).

j(S) -> jid:decode(S).

el(Name, NS, Attrs, Children) ->
    #xmlel{name = Name, attrs = [{<<"xmlns">>, NS} | Attrs], children = Children}.

eme(NS) -> el(<<"encryption">>, <<"urn:xmpp:eme:0">>, [{<<"namespace">>, NS}, {<<"name">>, <<"Matrix">>}], []).

xmlns(El) -> fxml:get_tag_attr_s(<<"xmlns">>, El).

with_gateway(F) ->
    persistent_term:put({?NS, domains}, [?GW]),
    try F() after persistent_term:erase({?NS, domains}) end.

names_test_() ->
    [%% megolm/0 has one name; matrix-e2e/0's two are renamed to nothing
     ?_assertEqual(?MEGOLM, ?NS:to_old(?MEGOLM)),
     ?_assertEqual(?RETIRED, ?NS:to_new(?RETIRED_OLD) =:= ?RETIRED_OLD andalso ?RETIRED),
     ?_assertEqual(?RETIRED, ?NS:to_old(?RETIRED)),
     ?_assertEqual([?MEGOLM, <<?MEGOLM/binary, "#claim">>], ?NS:features([?MEGOLM, <<?MEGOLM/binary, "#claim">>])),
?_assertEqual(?E2E, ?NS:to_new(?E2E_OLD)),
     ?_assertEqual(?RTC, ?NS:to_new(?RTC_OLD)),
     ?_assertEqual(?E2E_OLD, ?NS:to_old(?E2E)),
     ?_assertEqual(?RTC_OLD, ?NS:to_old(?RTC)),
     ?_assertEqual(<<"urn:xmpp:x">>, ?NS:to_old(<<"urn:xmpp:x">>)),
     ?_assertEqual(<<"urn:xmpp:x">>, ?NS:to_new(<<"urn:xmpp:x">>)),
     %% every feature under both names, a #fragment kept
     ?_assertEqual([?E2E, ?E2E_OLD, <<?E2E/binary, "#calls">>, <<?E2E_OLD/binary, "#calls">>,
                    <<"http://jabber.org/protocol/muc">>],
                   ?NS:features([?E2E, <<?E2E/binary, "#calls">>, <<"http://jabber.org/protocol/muc">>])),
     ?_assert(?NS:is_legacy_only(?E2E, [?E2E_OLD, <<"x">>])),
     ?_assertNot(?NS:is_legacy_only(?E2E, [?E2E_OLD, ?E2E])),
     ?_assertNot(?NS:is_legacy_only(?E2E, [?E2E])),
     ?_assertNot(?NS:is_legacy_only(?E2E, []))].

%% To the gateway: the old names renamed, the stanza marked; the new ones
%% and no name of ours left as they are, unmarked.
inbound_test() ->
    with_gateway(
      fun() ->
              Old = #iq{type = get, id = <<"q">>, from = j(?USER), to = j(?GW),
                        sub_els = [el(<<"keys-query">>, ?E2E_OLD, [],
                                      [el(<<"inner">>, ?E2E_OLD, [], []), #xmlel{name = <<"user">>}])]},
              #iq{sub_els = [K]} = N = ?NS:filter_packet(Old),
              ?assertEqual(?E2E, xmlns(K)),
              ?assertEqual([?E2E, <<>>], [xmlns(C) || C <- K#xmlel.children]),
              ?assert(xmpp:get_meta(N, matrix_legacy_ns, false)),
              New = Old#iq{sub_els = [el(<<"keys-query">>, ?E2E, [], [])]},
              ?assertEqual(New, ?NS:filter_packet(New)),
              %% a message to a chat at the gateway: its <event/> and EME
              Msg = #message{type = chat, from = j(?USER), to = j(<<"bob%remote.test@", ?GW/binary>>),
                             sub_els = [eme(?E2E_OLD), el(<<"event">>, ?E2E_OLD, [{<<"type">>, <<"m.room.encrypted">>}],
                                                        [{xmlcdata, <<"{}">>}])]},
              #message{sub_els = [E, Ev]} = NM = ?NS:filter_packet(Msg),
              ?assertEqual(?E2E, fxml:get_tag_attr_s(<<"namespace">>, E)),
              ?assertEqual(?E2E, xmlns(Ev)),
              ?assertEqual([{xmlcdata, <<"{}">>}], Ev#xmlel.children),
              ?assert(xmpp:get_meta(NM, matrix_legacy_ns, false)),
              %% a presence is not renamed; drop stays drop
              Pres = #presence{from = j(?USER), to = j(<<"!r%remote.test@", ?GW/binary>>),
                               sub_els = [el(<<"x">>, ?RTC_OLD, [], [])]},
              ?assertEqual(Pres, ?NS:filter_packet(Pres)),
              ?assertEqual(drop, ?NS:filter_packet(drop))
      end).

%% From the gateway: an answer to a marked request in the old names, an
%% unmarked one as it is; a message of its own in both.
outbound_test() ->
    with_gateway(
      fun() ->
              Req = ?NS:normalize(#iq{type = set, id = <<"r">>, from = j(?USER), to = j(?GW),
                                      sub_els = [el(<<"resume">>, ?E2E_OLD, [], [])]}),
              Res = xmpp:make_iq_result(Req, el(<<"resume">>, ?E2E, [{<<"queued">>, <<"0">>}], [])),
              #iq{sub_els = [R]} = ?NS:filter_packet(Res),
              ?assertEqual({?E2E_OLD, <<"0">>}, {xmlns(R), fxml:get_tag_attr_s(<<"queued">>, R)}),
              %% an error: the echoed request and the condition, old
              Err0 = xmpp:err_not_acceptable(<<"no">>, <<"en">>),
              Err = xmpp:make_error(Req, Err0#stanza_error{sub_els = [el(<<"too-large">>, ?E2E, [], [])]}),
              #iq{sub_els = [Echo, #stanza_error{sub_els = [Cond]}]} = ?NS:filter_packet(Err),
              ?assertEqual({?E2E_OLD, ?E2E_OLD}, {xmlns(Echo), xmlns(Cond)}),
              %% a new client's answer is left alone
              NewReq = #iq{type = set, id = <<"r">>, from = j(?USER), to = j(?GW),
                           sub_els = [el(<<"resume">>, ?E2E, [], [])]},
              NewRes = xmpp:make_iq_result(NewReq, el(<<"resume">>, ?E2E, [], [])),
              ?assertEqual(NewRes, ?NS:filter_packet(NewRes)),
              %% an iq the gateway asks: the sender names it
              Ask = #iq{type = set, id = <<>>, from = j(?GW), to = j(?USER), sub_els = [el(<<"to-device">>, ?E2E, [], [])]},
              ?assertEqual(Ask, ?NS:filter_packet(Ask)),
              %% a Matrix event to the user: both, the EME too; others once
              Ev = el(<<"event">>, ?E2E, [{<<"type">>, <<"m.room.encrypted">>}], [{xmlcdata, <<"{}">>}]),
              Store = el(<<"store">>, <<"urn:xmpp:hints">>, [], []),
              Msg = #message{type = chat, from = j(<<"bob%remote.test@", ?GW/binary>>), to = j(<<"kim@example.com">>),
                             body = [#text{data = <<"Encrypted message (Matrix)">>}],
                             sub_els = [eme(?E2E), Ev, Store, #origin_id{id = <<"o">>}]},
              #message{sub_els = [E1, E2, Ev1, Ev2, Store, #origin_id{}]} = ?NS:filter_packet(Msg),
              ?assertEqual([?E2E, ?E2E_OLD], [fxml:get_tag_attr_s(<<"namespace">>, E) || E <- [E1, E2]]),
              ?assertEqual([?E2E, ?E2E_OLD], [xmlns(E) || E <- [Ev1, Ev2]]),
              ?assertEqual(Ev#xmlel.children, Ev2#xmlel.children),
              %% an RTC <state/> too
              St = #message{type = groupchat, from = j(<<"!r%remote.test@", ?GW/binary>>), to = j(?USER),
                            sub_els = [el(<<"state">>, ?RTC, [], [])]},
              #message{sub_els = [S1, S2]} = ?NS:filter_packet(St),
              ?assertEqual([?RTC, ?RTC_OLD], [xmlns(S) || S <- [S1, S2]]),
              %% an error message: of a marked message old, else both
              Sent = ?NS:normalize(#message{type = chat, id = <<"m">>, from = j(?USER),
                                            to = j(<<"bob%remote.test@", ?GW/binary>>),
                                            sub_els = [el(<<"event">>, ?E2E_OLD, [], [])]}),
              Bounce = xmpp:make_error(Sent, Err0#stanza_error{sub_els = [el(<<"not-encrypted">>, ?E2E, [], [])]}),
              #message{sub_els = [BEv, #stanza_error{sub_els = [BC]}]} = ?NS:filter_packet(Bounce),
              ?assertEqual({?E2E_OLD, ?E2E_OLD}, {xmlns(BEv), xmlns(BC)}),
              Fresh = #message{type = error, from = j(<<"bob%remote.test@", ?GW/binary>>), to = j(?USER),
                               sub_els = [Err0#stanza_error{sub_els = [el(<<"not-encrypted">>, ?E2E, [], [])]}]},
              #message{sub_els = [#stanza_error{sub_els = [C1, C2]}]} = ?NS:filter_packet(Fresh),
              ?assertEqual([?E2E, ?E2E_OLD], [xmlns(C) || C <- [C1, C2]]),
              %% a presence, and stanzas neither to nor from a gateway
              P = #presence{from = j(<<"!r%remote.test@", ?GW/binary>>), to = j(?USER), sub_els = [el(<<"x">>, ?E2E, [], [])]},
              ?assertEqual(P, ?NS:filter_packet(P)),
              Other = Msg#message{from = j(<<"bob@example.com">>)},
              ?assertEqual(Other, ?NS:filter_packet(Other))
      end).

%% No gateway served: nothing is touched.
no_gateway_test() ->
    persistent_term:erase({?NS, domains}),
    Old = #iq{type = get, id = <<"q">>, from = j(?USER), to = j(?GW),
              sub_els = [el(<<"keys-query">>, ?E2E_OLD, [], [])]},
    ?assertEqual(Old, ?NS:filter_packet(Old)).

%% For the other suites, which check what the gateway sends: a message
%% with each element's old-name twin checked (right after it, the same
%% but for the names) and taken out; anything else as it is.
once(#message{} = Msg) ->
    xmpp:set_els(Msg, untwin(xmpp:get_els(Msg)));
once(Pkt) ->
    Pkt.

untwin([#xmlel{} = El, #xmlel{} = Twin | Rest]) ->
    case ?NS:legacy(#message{sub_els = [El]}) of
        #message{sub_els = [Twin]} when Twin /= El -> [El | untwin(Rest)];
        _ -> [no_old(El) | untwin([Twin | Rest])]
    end;
untwin([#stanza_error{sub_els = Els} = Err | Rest]) ->
    [Err#stanza_error{sub_els = untwin(Els)} | untwin(Rest)];
untwin([El | Rest]) ->
    [no_old(El) | untwin(Rest)];
untwin([]) ->
    [].

%% An element of ours left in the old name alone is a bug.
no_old(#xmlel{} = El) ->
    ?assertEqual(#message{sub_els = [El]}, ?NS:normalize(#message{sub_els = [El]})),
    El;
no_old(El) ->
    El.

untwin_test() ->
    Ev = el(<<"event">>, ?E2E, [], []),
    Old = el(<<"event">>, ?E2E_OLD, [], []),
    X = el(<<"x">>, <<"p1:matrix">>, [], []),
    ?assertEqual(#message{sub_els = [Ev, X]}, once(#message{sub_els = [Ev, Old, X]})),
    ?assertEqual(#iq{}, once(#iq{})),
    ?assertError(_, once(#message{sub_els = [Old]})).
