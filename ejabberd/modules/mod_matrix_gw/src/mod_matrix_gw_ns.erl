%%%-------------------------------------------------------------------
%%% File    : mod_matrix_gw_ns.erl
%%% Purpose : The gateway's namespaces under both of their names
%%%
%%% The fork's own file (anotherim-server, ejabberd/modules/mod_matrix_gw).
%%% Since 2026-11-21 another.im's namespaces are https://ns.another.im/...
%%% (libtacky 1.3 on); libtacky 1.2.x, the 0.8 apps and the Swift app speak
%%% their first names, urn:tacky:.... The gateway itself speaks the new
%%% ones only (each module's ?NS_E2E and ?NS); this module, on the
%%% router's filter_packet hook, makes the old ones work at its edge:
%%%
%%%   to the gateway     a stanza carrying an element (or an EME
%%%                      namespace) in an old name is renamed to the new
%%%                      one before the gateway sees it, and marked
%%%                      (meta matrix_legacy_ns) when it is an iq or a
%%%                      message, so that what answers it is old too
%%%   from the gateway   an iq result or error, or an error message,
%%%                      answering a marked request: renamed back to the
%%%                      old names. A message the gateway sends of its own
%%%                      (a Matrix event, <sent/>, an RTC <state/>, a
%%%                      bounce of an unmarked request): each element of
%%%                      ours twice, the new and the old name, each client
%%%                      reading its own (a message may reach every
%%%                      resource and the archive; who reads it is not
%%%                      known). An iq the gateway asks (the to-device
%%%                      courier) is named by the module that sends it, for
%%%                      the device it is for (mod_matrix_gw_todevice)
%%%
%%% The disco features are listed under both names (features/1). The
%%% filter costs one persistent_term read for a stanza neither to nor from
%%% a gateway.
%%%-------------------------------------------------------------------
-module(mod_matrix_gw_ns).

-export([register_domain/1, unregister_domain/1, filter_packet/1,
         features/1, is_legacy_only/2, normalize/1, legacy/1, both/1,
         to_old/1, to_new/1]).

-include_lib("xmpp/include/xmpp.hrl").

%% {New, Old} of each namespace the gateway speaks
-define(PAIRS, [{<<"https://ns.another.im/matrix-e2e/0">>, <<"urn:tacky:matrix-e2e:0">>},
                {<<"https://ns.another.im/matrix-rtc/0">>, <<"urn:tacky:matrix-rtc:0">>}]).
-define(NS_EME, <<"urn:xmpp:eme:0">>).
-define(META, matrix_legacy_ns).
-define(DOMAINS, {?MODULE, domains}).

%%--------------------------------------------------------------------
%% The gateways' domains, and the hook
%%--------------------------------------------------------------------

%% A gateway's domain served from now on; the hook added with the first.
-spec register_domain(binary()) -> ok.
register_domain(Domain) ->
    Domains = domains(),
    Domains == [] andalso ejabberd_hooks:add(filter_packet, ?MODULE, filter_packet, 50),
    persistent_term:put(?DOMAINS, lists:usort([Domain | Domains])),
    ok.

%% A gateway's domain served no more; the hook deleted with the last.
-spec unregister_domain(binary()) -> ok.
unregister_domain(Domain) ->
    case domains() -- [Domain] of
        [] ->
            persistent_term:erase(?DOMAINS),
            ejabberd_hooks:delete(filter_packet, ?MODULE, filter_packet, 50);
        Rest ->
            persistent_term:put(?DOMAINS, Rest)
    end,
    ok.

domains() ->
    persistent_term:get(?DOMAINS, []).

-spec filter_packet(stanza() | drop) -> stanza() | drop.
filter_packet(drop) ->
    drop;
filter_packet(Pkt) ->
    Domains = domains(),
    To = xmpp:get_to(Pkt),
    From = xmpp:get_from(Pkt),
    case {is_gateway(To, Domains), is_gateway(From, Domains)} of
        {true, _} -> normalize(Pkt);
        {_, true} -> outbound(Pkt);
        _ -> Pkt
    end.

is_gateway(#jid{lserver = S}, Domains) -> lists:member(S, Domains);
is_gateway(_, _) -> false.

outbound(#iq{type = T} = IQ) when T == result; T == error ->
    case xmpp:get_meta(IQ, ?META, false) of
        true -> legacy(IQ);
        false -> IQ
    end;
outbound(#message{type = error} = Msg) ->
    case xmpp:get_meta(Msg, ?META, false) of
        true -> legacy(Msg);
        false -> both(Msg)
    end;
outbound(#message{} = Msg) ->
    both(Msg);
outbound(Pkt) ->
    Pkt.

%%--------------------------------------------------------------------
%% Renaming
%%--------------------------------------------------------------------

%% The stanza with every old name of ours the new one; marked when there
%% was one, an iq or a message.
-spec normalize(stanza()) -> stanza().
normalize(Pkt) when is_record(Pkt, iq); is_record(Pkt, message) ->
    Els = xmpp:get_els(Pkt),
    case [rename(E, fun to_new/1) || E <- Els] of
        Els -> Pkt;
        New -> xmpp:put_meta(xmpp:set_els(Pkt, New), ?META, true)
    end;
normalize(Pkt) ->
    Pkt.

%% The stanza with every new name of ours the old one (an error's
%% application condition too).
-spec legacy(stanza()) -> stanza().
legacy(Pkt) ->
    xmpp:set_els(Pkt, [rename(E, fun to_old/1) || E <- xmpp:get_els(Pkt)]).

%% The message with each element of ours (and each EME naming one of our
%% namespaces) followed by its copy under the old name.
-spec both(stanza()) -> stanza().
both(Pkt) ->
    xmpp:set_els(Pkt, lists:flatmap(fun both_el/1, xmpp:get_els(Pkt))).

both_el(#xmlel{} = El) ->
    case rename(El, fun to_old/1) of
        El -> [El];
        Old -> [El, Old]
    end;
both_el(#stanza_error{sub_els = Els} = Err) ->
    [Err#stanza_error{sub_els = lists:flatmap(fun both_el/1, Els)}];
both_el(Other) ->
    [Other].

%% El renamed by Map (a name -> the other generation's, or itself):
%% its xmlns and its children's, and an EME's namespace attribute.
rename(#xmlel{attrs = Attrs, children = Children} = El, Map) ->
    Attrs1 = case fxml:get_attr(<<"xmlns">>, Attrs) of
                 {value, ?NS_EME} -> keyset(<<"namespace">>, Attrs, Map);
                 {value, _} -> keyset(<<"xmlns">>, Attrs, Map);
                 false -> Attrs
             end,
    El#xmlel{attrs = Attrs1, children = [rename(C, Map) || C <- Children]};
rename(#stanza_error{sub_els = Els} = Err, Map) ->
    Err#stanza_error{sub_els = [rename(E, Map) || E <- Els]};
rename(Other, _) ->
    Other.

keyset(Key, Attrs, Map) ->
    case lists:keyfind(Key, 1, Attrs) of
        {_, V} -> lists:keyreplace(Key, 1, Attrs, {Key, Map(V)});
        false -> Attrs
    end.

-spec to_new(binary()) -> binary().
to_new(NS) ->
    case lists:keyfind(NS, 2, ?PAIRS) of
        {New, _} -> New;
        false -> NS
    end.

-spec to_old(binary()) -> binary().
to_old(NS) ->
    case lists:keyfind(NS, 1, ?PAIRS) of
        {_, Old} -> Old;
        false -> NS
    end.

%%--------------------------------------------------------------------
%% Discovery and caps
%%--------------------------------------------------------------------

%% Each feature (a namespace of ours, or one with a #fragment) under both
%% of its names.
-spec features([binary()]) -> [binary()].
features(Features) ->
    lists:flatmap(fun(F) ->
                          case old_feature(F) of
                              F -> [F];
                              Old -> [F, Old]
                          end
                  end, Features).

old_feature(F) ->
    case binary:split(F, <<"#">>) of
        [NS, Frag] -> <<(to_old(NS))/binary, "#", Frag/binary>>;
        [NS] -> to_old(NS)
    end.

%% Whether caps Features name NS (a new name of ours) under its old name
%% only: a libtacky 1.2.x client.
-spec is_legacy_only(binary(), [binary()]) -> boolean().
is_legacy_only(NS, Features) ->
    not lists:member(NS, Features) andalso lists:member(to_old(NS), Features).
