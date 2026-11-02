%%% mod_asip_jingle: Jingle <-> SDP, as the gateway's devices speak it.
%%%
%%% A port of libtacky's tacky/xmpp/modules/jinglesdp.tcl (XEP-0167 RTP with
%%% XEP-0293 rtcp-fb, XEP-0294 rtp-hdrext and XEP-0339 sources, XEP-0176
%%% ICE-UDP, XEP-0320 DTLS fingerprints, XEP-0338 groups, and the
%%% webrtc-datachannel wrapper Conversations speaks), which mirrors
%%% Conversations' SessionDescription: the clients that call through the
%%% gateway build and read exactly this. Jingle is #xmlel{} (fxml), since
%%% ejabberd's xmpp codec has no Jingle; a child's namespace is its xmlns
%%% or, without one, its parent's, as on the wire. Pure: no process, no
%%% state.
%%%
%%%   to_sdp(Jingle, Opts)      -> {ok, Sdp} | {error, Why}; Opts initiator
%%%                                (true: the description is the initiator's)
%%%   from_sdp(Sdp, Opts)       -> {ok, Jingle} with no action or sid (the
%%%                                caller's); Opts creator (<<"initiator">>)
%%%                                and initiator (true: the SDP's author is the
%%%                                initiator); Sdp a binary or mod_asip_sdp:sdp()
%%%   candidate_to_sdp(Cand)    -> {ok, Value} | error: an a=candidate value
%%%   candidate_from_sdp(Value) -> <candidate xmlns=ice-udp/> | error
%%%   candidate_from_sdp(Value, Ufrag, Pwd)
%%%                             -> <transport xmlns=ice-udp ufrag pwd> around
%%%                                it (what a transport-info carries) | error
%%%   without_candidates(Jingle)-> the <jingle/> with its ice-udp transports'
%%%                                candidates dropped (sdp.tcl's)
%%%   wrap_transport(T[, SctpPort, MaxMessageSize]) / unwrap_transport(T)
%%%
%%% Opts is a map or a proplist. Every Why is jinglesdp.tcl's error text,
%%% as a binary.
-module(mod_asip_jingle).

-include_lib("fast_xml/include/fxml.hrl").

-export([to_sdp/2, from_sdp/2, candidate_to_sdp/1, candidate_from_sdp/1,
	 candidate_from_sdp/3, without_candidates/1, wrap_transport/1,
	 wrap_transport/3, unwrap_transport/1]).

-ifdef(TEST).
-export([candidate_value/1]).
-endif.

-define(NS_JINGLE, <<"urn:xmpp:jingle:1">>).
-define(NS_RTP, <<"urn:xmpp:jingle:apps:rtp:1">>).
-define(NS_DTLS, <<"urn:xmpp:jingle:apps:dtls:0">>).
-define(NS_GROUPING, <<"urn:xmpp:jingle:apps:grouping:0">>).
-define(NS_ICE_UDP, <<"urn:xmpp:jingle:transports:ice-udp:1">>).
-define(NS_RTP_HDREXT, <<"urn:xmpp:jingle:apps:rtp:rtp-hdrext:0">>).
-define(NS_RTP_FEEDBACK, <<"urn:xmpp:jingle:apps:rtp:rtcp-fb:0">>).
-define(NS_RTP_SSMA, <<"urn:xmpp:jingle:apps:rtp:ssma:0">>).
-define(NS_ICE_OPTION, <<"http://gultsch.de/xmpp/drafts/jingle/transports/ice-udp/option">>).
-define(NS_DATACHANNEL, <<"urn:xmpp:jingle:transports:webrtc-datachannel:1">>).

-define(ORIGIN, <<"- 8770656990916039506 2 IN IP4 127.0.0.1">>).
-define(PROTOCOL, <<"UDP/TLS/RTP/SAVPF">>).
-define(PORT, <<"9">>).
-define(CONNECTION, <<"IN IP4 0.0.0.0">>).
-define(DC_PROTOCOL, <<"UDP/DTLS/SCTP">>).
-define(DC_FORMAT, <<"webrtc-datachannel">>).
-define(DC_SCTP_PORT, <<"5000">>).
-define(ICE_OPTIONS_KNOWN, [<<"trickle">>, <<"renomination">>]).

-define(MAX32, 4294967295).

%%% Nodes: an #xmlel{} with the namespace it is in

attr(Name, {#xmlel{attrs = A}, _}) -> attr(Name, A);
attr(Name, #xmlel{attrs = A}) -> attr(Name, A);
attr(Name, A) when is_list(A) ->
    case lists:keyfind(Name, 1, A) of
	{_, V} -> V;
	false -> <<>>
    end.

body({#xmlel{children = C}, _}) -> iolist_to_binary([D || {xmlcdata, D} <- C]).

node(#xmlel{} = El, ParentNs) ->
    case attr(<<"xmlns">>, El) of
	<<>> -> {El, ParentNs};
	Ns -> {El, Ns}
    end.

%% The children of NODE named NAME ('*' for any), in namespace NS (any for
%% whichever), as nodes.
kids({#xmlel{children = C}, Ns}, Name, Want) ->
    [K || #xmlel{name = N} = El <- C, Name == '*' orelse N == Name,
	  {_, KNs} = K <- [node(El, Ns)], Want == any orelse KNs == Want].

first(Node, Name, Want) ->
    case kids(Node, Name, Want) of
	[K | _] -> K;
	[] -> none
    end.

el(Name, Attrs, Children) ->
    #xmlel{name = Name, attrs = [{K, V} || {K, V} <- Attrs, V /= undefined],
	   children = Children}.

opt(Key, Opts, Default) when is_map(Opts) -> maps:get(Key, Opts, Default);
opt(Key, Opts, Default) when is_list(Opts) -> proplists:get_value(Key, Opts, Default).

fail(Why) -> throw({jsdp, iolist_to_binary(Why)}).

%%% Grammar

%% A decimal number from 0 to MAX, digits only (no sign, space or 0x).
is_uint(V, Max) ->
    byte_size(V) >= 1 andalso byte_size(V) =< 10 andalso all(V, fun digit/1)
	andalso binary_to_integer(V) =< Max.

all(B, F) -> lists:all(F, binary_to_list(B)).

digit(C) -> C >= $0 andalso C =< $9.
alnum(C) -> digit(C) orelse (C >= $a andalso C =< $z) orelse (C >= $A andalso C =< $Z).

%% An SDP token (RFC 8866 9) of 1 to MAX characters.
is_token(V, Max) ->
    sized(V, 1, Max) andalso
	all(V, fun(C) -> alnum(C) orelse lists:member(C, "!#$%&'*+.^_`{|}~-") end).

%% ice-chars (RFC 8839 5.4): ALPHA / DIGIT / "+" / "/".
is_ice(V, Max) -> sized(V, 1, Max) andalso all(V, fun(C) -> alnum(C) orelse C == $+ orelse C == $/ end).

%% An IPv4 or IPv6 address, or a host name (an mDNS .local one among them):
%% the characters those are made of, and nothing that could end a word or
%% a line.
is_address(V) ->
    sized(V, 1, 255) andalso all(V, fun(C) -> alnum(C) orelse lists:member(C, ".:_%-") end).

sized(V, Min, Max) -> byte_size(V) >= Min andalso byte_size(V) =< Max.

has_any(V, Chars) -> lists:any(fun(C) -> lists:member(C, Chars) end, binary_to_list(V)).

words(B) -> binary:split(B, <<" ">>, [global]).

join(Words) -> iolist_to_binary(lists:join(<<" ">>, Words)).

trim(B) -> string:trim(B, both, " \t\r\n\v\f\0").

%%% Senders

%% A content's senders as the SDP direction attribute of its author.
senders_to_sdp(<<"none">>, _) -> <<"inactive">>;
senders_to_sdp(<<"initiator">>, true) -> <<"sendonly">>;
senders_to_sdp(<<"initiator">>, false) -> <<"recvonly">>;
senders_to_sdp(<<"responder">>, true) -> <<"recvonly">>;
senders_to_sdp(<<"responder">>, false) -> <<"sendonly">>;
senders_to_sdp(_, _) -> <<"sendrecv">>.

%% The senders an m-section's attributes say, its author the initiator or not.
senders_from_mm(MM, Initiator) ->
    Has = fun(K) -> lists:keymember(K, 1, MM) end,
    case {Has(<<"sendrecv">>), Has(<<"inactive">>), Has(<<"sendonly">>), Has(<<"recvonly">>)} of
	{true, _, _, _} -> <<"both">>;
	{_, true, _, _} -> <<"none">>;
	{_, _, true, _} when Initiator -> <<"initiator">>;
	{_, _, true, _} -> <<"responder">>;
	{_, _, _, true} when Initiator -> <<"responder">>;
	{_, _, _, true} -> <<"initiator">>;
	_ -> <<"both">>
    end.

%%% to_sdp: <jingle/> -> SDP

-spec to_sdp(#xmlel{}, map() | list()) -> {ok, binary()} | {error, binary()}.
to_sdp(#xmlel{} = Jingle, Opts) ->
    Initiator = opt(initiator, Opts, true),
    try {ok, to_sdp1(node(Jingle, <<>>), Initiator)}
    catch throw:{jsdp, Why} -> {error, Why}
    end.

to_sdp1(Jingle, Initiator) ->
    %% Every XEP-0338 group, not only the first; each checked against the
    %% contents once they are known, below.
    Groups = kids(Jingle, <<"group">>, ?NS_GROUPING),
    {Blocks, Used} =
	lists:foldl(
	  fun(Content, {Bs, Us}) ->
		  case content_block(Content, Groups /= [], Initiator) of
		      skip -> {Bs, Us};
		      {Block, Name} -> {Bs ++ [Block], Us ++ [Name]}
		  end
	  end, {[], []}, kids(Jingle, <<"content">>, any)),
    %% A session with no content left has nothing to hand a peer
    %% connection: the caller answers the stanza rather than apply it.
    Blocks /= [] orelse
	fail("no content carries both an RTP description and an ice-udp transport"),
    %% A group may only name contents of this session (XEP-0338 3) and the
    %% SDP only m-sections it has: a name that is not a content here, or
    %% names one skipped above, is left out (libwebrtc refuses an SDP whose
    %% BUNDLE names a mid it does not have), and a group left empty goes.
    SessionAttrs = lists:append([group_attr(G, Used) || G <- Groups])
	++ [{<<"msid-semantic">>, <<" WMS my-media-stream">>}],
    Lines = [<<"v=0">>, <<"o=", ?ORIGIN/binary>>, <<"s=-">>, <<"t=0 0">>]
	++ sdp_attrs(SessionAttrs)
	++ lists:append(
	     [[<<"m=", (join([M, ?PORT, P | F]))/binary>>, <<"c=", ?CONNECTION/binary>>]
	      ++ [<<"b=", B/binary>> || B <- Bw]
	      ++ sdp_attrs(A)
	      || #{media := M, protocol := P, formats := F, bandwidth := Bw, attrs := A} <- Blocks]),
    %% Every value above is the peer's XML, and an attribute keeps a
    %% character reference like &#13;&#10; through attribute-value
    %% normalisation (XML 1.0 3.3.3): one such value would start a line of
    %% the peer's own, a second a=fingerprint the DTLS layer takes over the
    %% sealed one. No SDP line holds a control character, so any line that
    %% does refuses the whole description.
    lists:any(fun(L) -> has_any(L, lists:seq(0, 31) ++ [127]) end, Lines) andalso
	fail("a value carries a control character"),
    iolist_to_binary([[L, "\r\n"] || L <- Lines]).

group_attr(G, Used) ->
    Semantics = attr(<<"semantics">>, G),
    is_token(Semantics, 64) orelse fail("group semantics is not a token"),
    Tags = dedup([T || C <- kids(G, <<"content">>, any),
		       T <- [attr(<<"name">>, C)], lists:member(T, Used)]),
    case Tags of
	[] -> [];
	_ -> [{<<"group">>, join([Semantics | Tags])}]
    end.

dedup(L) ->
    lists:reverse(lists:foldl(fun(X, Acc) ->
				      case lists:member(X, Acc) of
					  true -> Acc;
					  false -> [X | Acc]
				      end
			      end, [], L)).

sdp_attrs(MM) ->
    [case V of
	 <<>> -> <<"a=", K/binary>>;
	 _ -> <<"a=", K/binary, $:, V/binary>>
     end || {K, V} <- MM].

%% One content's m-section and its name, or skip for a content without an
%% RTP description or an ice-udp transport.
content_block(Content, Grouped, Initiator) ->
    Name = attr(<<"name">>, Content),
    %% The name is the m-section's mid and a word of the BUNDLE group: an
    %% SDP token (RFC 8866 9).
    is_token(Name, 64) orelse fail("content name is not a token"),
    case first(Content, <<"transport">>, ?NS_DATACHANNEL) of
	none ->
	    Description = first(Content, <<"description">>, ?NS_RTP),
	    Transport = first(Content, <<"transport">>, ?NS_ICE_UDP),
	    case Description == none orelse Transport == none of
		true -> skip;
		false -> {rtp_block(Name, attr(<<"senders">>, Content), Description,
				    Transport, Grouped, Initiator), Name}
	    end;
	Wrapped ->
	    {datachannel_block(Name, Wrapped), Name}
    end.

rtp_block(Name, Senders, Description, Transport, Grouped, Initiator) ->
    TAttrs = transport_attrs(Transport),
    %% XEP-0167 carries ptime and maxptime per payload-type, SDP per
    %% m-section (RFC 4566 6): the first payload-type that has one speaks
    %% for the section.
    {Formats, PtAttrs, Ptime, Maxptime} =
	lists:foldl(fun(Pt, Acc) -> payload_type(Pt, Acc) end,
		    {[], [], <<>>, <<>>}, kids(Description, <<"payload-type">>, any)),
    %% An m= line with no format is not an offer of anything.
    Formats /= [] orelse fail(["description ", Name, " has no payload-type"]),
    Ptimes = [{<<"ptime">>, Ptime} || Ptime /= <<>>] ++ [{<<"maxptime">>, Maxptime} || Maxptime /= <<>>],
    %% XEP-0167 <bandwidth type='AS'>128</bandwidth> is b=AS:128.
    Bandwidth = [bandwidth(B) || B <- kids(Description, <<"bandwidth">>, any)],
    Fbs = [{<<"rtcp-fb">>, fb_to_sdp(<<"*">>, Fb)} || Fb <- kids(Description, <<"rtcp-fb">>, any)]
	++ [{<<"rtcp-fb">>, <<"* trr-int ", (attr(<<"value">>, Fb))/binary>>}
	    || Fb <- kids(Description, <<"rtcp-fb-trr-int">>, any)],
    Exts = [{<<"extmap">>, hdrext_to_sdp(E, Initiator)} || E <- kids(Description, <<"rtp-hdrext">>, any)]
	++ [{<<"extmap-allow-mixed">>, <<>>} || kids(Description, <<"extmap-allow-mixed">>, any) /= []],
    SsrcGroups = [ssrc_group(G) || G <- kids(Description, <<"ssrc-group">>, any)],
    Ssrcs = SsrcGroups ++ lists:append([source(S) || S <- kids(Description, <<"source">>, any)]),
    Mux = [{<<"rtcp-mux">>, <<>>} || kids(Description, <<"rtcp-mux">>, ?NS_RTP) /= [] orelse Grouped],
    %% A candidate SDP cannot express (not udp, a field missing or out of
    %% its grammar) is dropped, not fatal: the usable ones still get through.
    Cands = candidates_of(Transport),
    #{media => attr(<<"media">>, Description), protocol => ?PROTOCOL,
      formats => Formats, bandwidth => Bandwidth,
      attrs => TAttrs ++ PtAttrs ++ Ptimes ++ Fbs ++ Exts ++ Ssrcs
	  ++ [{<<"mid">>, Name}, {senders_to_sdp(Senders, Initiator), <<>>}]
	  ++ Mux ++ [{<<"rtcp">>, <<"9 IN IP4 0.0.0.0">>}] ++ Cands}.

candidates_of(Transport) ->
    lists:filtermap(fun({C, _}) ->
			    case candidate_to_sdp(C) of
				{ok, V} -> {true, {<<"candidate">>, V}};
				error -> false
			    end
		    end, kids(Transport, <<"candidate">>, any)).

payload_type(Pt, {Formats, Attrs, Ptime, Maxptime}) ->
    Id = attr(<<"id">>, Pt),
    Id /= <<>> orelse fail("payload-type missing id"),
    is_uint(Id, ?MAX32) orelse fail("payload-type id is not a number"),
    Ptime1 = duration(Pt, Id, <<"ptime">>, Ptime),
    Maxptime1 = duration(Pt, Id, <<"maxptime">>, Maxptime),
    Rtpmap = {<<"rtpmap">>, payload_type_to_sdp(Pt, Id)},
    Fmtp = case kids(Pt, <<"parameter">>, any) of
	       [] -> [];
	       Params -> [{<<"fmtp">>, params_to_fmtp(Id, Params)}]
	   end,
    Fbs = [{<<"rtcp-fb">>, fb_to_sdp(Id, Fb)} || Fb <- kids(Pt, <<"rtcp-fb">>, any)]
	++ [{<<"rtcp-fb">>, <<Id/binary, " trr-int ", (attr(<<"value">>, Fb))/binary>>}
	    || Fb <- kids(Pt, <<"rtcp-fb-trr-int">>, any)],
    {Formats ++ [Id], Attrs ++ [Rtpmap | Fmtp] ++ Fbs, Ptime1, Maxptime1}.

duration(Pt, Id, Name, Have) ->
    case attr(Name, Pt) of
	<<>> ->
	    Have;
	V ->
	    (is_uint(V, 65535) andalso binary_to_integer(V) /= 0)
		orelse fail(["payload-type ", Id, " ", Name, " is not a duration"]),
	    case Have of
		<<>> -> V;
		_ -> Have
	    end
    end.

payload_type_to_sdp(Pt, Id) ->
    Name = attr(<<"name">>, Pt),
    Clock = attr(<<"clockrate">>, Pt),
    Channels = attr(<<"channels">>, Pt),
    Name /= <<>> orelse fail("payload-type missing name"),
    %% The peer's numbers are checked before they are compared.
    (Clock == <<>> orelse is_uint(Clock, ?MAX32))
	orelse fail(["payload-type ", Id, " clockrate is not a number"]),
    (Channels == <<>> orelse (is_uint(Channels, ?MAX32) andalso binary_to_integer(Channels) >= 1))
	orelse fail(["payload-type ", Id, " channels is not a count"]),
    case Channels == <<>> orelse binary_to_integer(Channels) == 1 of
	true -> <<Id/binary, " ", Name/binary, "/", Clock/binary>>;
	false -> <<Id/binary, " ", Name/binary, "/", Clock/binary, "/", Channels/binary>>
    end.

fb_to_sdp(Id, Fb) ->
    case {attr(<<"type">>, Fb), attr(<<"subtype">>, Fb)} of
	{<<>>, _} -> fail("rtcp-fb missing type");
	{Type, <<>>} -> <<Id/binary, " ", Type/binary>>;
	{Type, Sub} -> <<Id/binary, " ", Type/binary, " ", Sub/binary>>
    end.

%% The <parameter/>s of a payload-type as an fmtp value. A parameter with no
%% name is a format-specific value that is not a list of pairs (RFC 4733's
%% telephone-event 0-16, RFC 2198's RED 111/111), as Conversations maps it,
%% and is the whole fmtp; a named one with no value is a bare flag.
params_to_fmtp(Id, [P]) ->
    case attr(<<"name">>, P) of
	<<>> ->
	    Value = attr(<<"value">>, P),
	    Value /= <<>> orelse fail("fmtp parameter missing name and value"),
	    has_any(Value, "; ") andalso fail("fmtp value is not one word"),
	    <<Id/binary, " ", Value/binary>>;
	_ ->
	    params_to_fmtp1(Id, [P])
    end;
params_to_fmtp(Id, Params) ->
    params_to_fmtp1(Id, Params).

params_to_fmtp1(Id, Params) ->
    Parts = [begin
		 Name = attr(<<"name">>, P),
		 Value = attr(<<"value">>, P),
		 %% A pair list: a name that is not a token, or a value with
		 %% the separator in it, would change which pairs the peer reads.
		 is_token(Name, 64) orelse fail("fmtp parameter name is not a token"),
		 has_any(Value, "; ") andalso fail("fmtp parameter value is not one word"),
		 case Value of
		     <<>> -> Name;
		     _ -> <<Name/binary, "=", Value/binary>>
		 end
	     end || P <- Params],
    iolist_to_binary([Id, " " | lists:join(<<";">>, Parts)]).

bandwidth(B) ->
    Type = attr(<<"type">>, B),
    Value = trim(body(B)),
    is_token(Type, 32) orelse fail("bandwidth type is not a token"),
    is_uint(Value, ?MAX32) orelse fail("bandwidth is not a number"),
    <<Type/binary, ":", Value/binary>>.

%% One <rtp-hdrext/> (XEP-0294) as an a=extmap value (RFC 8285 7):
%% id[/direction] uri[ attributes]. The direction is the senders attribute
%% seen from the SDP's author, as a content's is; the extension attributes
%% are the <parameter/>s, a=b pairs or bare names.
hdrext_to_sdp(Ext, Initiator) ->
    Id = attr(<<"id">>, Ext),
    Uri = attr(<<"uri">>, Ext),
    (Id == <<>> orelse Uri == <<>>) andalso fail("rtp-hdrext missing id or uri"),
    %% 1-14 one-byte, up to 255 two-byte (RFC 8285 4), and 4096-4351 for
    %% the answerer to pick from (RFC 8285 5).
    (is_uint(Id, 4351) andalso
     (fun(N) -> N >= 1 andalso (N =< 255 orelse N >= 4096) end)(binary_to_integer(Id)))
	orelse fail("rtp-hdrext id is not an extension id"),
    %% A space would add words; a line break is the control-character
    %% net's to refuse, at the end of to_sdp.
    has_any(Uri, " \t") andalso fail("rtp-hdrext uri is not one word"),
    Senders = attr(<<"senders">>, Ext),
    lists:member(Senders, [<<>>, <<"both">>, <<"initiator">>, <<"responder">>, <<"none">>])
	orelse fail(["rtp-hdrext senders '", Senders, "' is not known"]),
    Head = case Senders of
	       <<>> -> Id;
	       <<"both">> -> Id;
	       _ -> <<Id/binary, "/", (senders_to_sdp(Senders, Initiator))/binary>>
	   end,
    Params = [begin
		  Pn = attr(<<"name">>, P),
		  Pv = attr(<<"value">>, P),
		  (Pn == <<>> orelse has_any(Pn, " \t=") orelse has_any(Pv, " \t"))
		      andalso fail("rtp-hdrext parameter is not one word"),
		  case Pv of
		      <<>> -> Pn;
		      _ -> <<Pn/binary, "=", Pv/binary>>
		  end
	      end || P <- kids(Ext, <<"parameter">>, any)],
    join([Head, Uri | Params]).

%% XEP-0339: each ssrc a 32-bit number (RFC 3550), each semantics and
%% parameter name a token (RFC 5576 4, 5).
ssrc_group(G) ->
    Semantics = attr(<<"semantics">>, G),
    is_token(Semantics, 64) orelse fail("ssrc-group semantics is not a token"),
    Ssrcs = [attr(<<"ssrc">>, S) || S <- kids(G, <<"source">>, any)],
    lists:all(fun(S) -> is_uint(S, ?MAX32) end, Ssrcs)
	orelse fail("ssrc-group source is not an ssrc"),
    {<<"ssrc-group">>, join([Semantics | Ssrcs])}.

source(S) ->
    Ssrc = attr(<<"ssrc">>, S),
    is_uint(Ssrc, ?MAX32) orelse fail("source ssrc is not an ssrc"),
    [begin
	 Pn = attr(<<"name">>, P),
	 is_token(Pn, 64) orelse fail("source parameter name is not a token"),
	 case attr(<<"value">>, P) of
	     <<>> -> {<<"ssrc">>, <<Ssrc/binary, " ", Pn/binary>>};
	     Pv -> {<<"ssrc">>, <<Ssrc/binary, " ", Pn/binary, ":", Pv/binary>>}
	 end
     end || P <- kids(S, <<"parameter">>, any)].

%% The ICE credentials and options and the DTLS fingerprint of a transport.
transport_attrs(Transport) ->
    Ufrag = attr(<<"ufrag">>, Transport),
    Pwd = attr(<<"pwd">>, Transport),
    Ufrag /= <<>> orelse fail("transport missing ufrag"),
    Pwd /= <<>> orelse fail("transport missing pwd"),
    is_ice(Ufrag, 255) orelse fail("transport ufrag is not ice-chars"),
    is_ice(Pwd, 255) orelse fail("transport pwd is not ice-chars"),
    Options = case [N || {#xmlel{name = N}, _} <- kids(Transport, '*', ?NS_ICE_OPTION),
			 lists:member(N, ?ICE_OPTIONS_KNOWN)] of
		  [] -> [<<"trickle">>];
		  Os -> Os
	      end,
    [{<<"ice-ufrag">>, Ufrag}, {<<"ice-pwd">>, Pwd}, {<<"ice-options">>, join(Options)}]
	++ case first(Transport, <<"fingerprint">>, ?NS_DTLS) of
	       none -> [];
	       Fp -> fingerprint(Fp)
	   end.

fingerprint(Fp) ->
    Hash = attr(<<"hash">>, Fp),
    Body = body(Fp),
    (Hash == <<>> orelse Body == <<>>) andalso fail("DTLS-SRTP missing hash"),
    %% RFC 8122 5: a hash-function token and hex pairs joined by colons
    %% (either case taken).
    (sized(Hash, 1, 32) andalso all(Hash, fun(C) -> alnum(C) orelse C == $- end))
	orelse fail("DTLS-SRTP hash is not a token"),
    re:run(Body, <<"^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2})*$">>, [dollar_endonly]) /= nomatch
	orelse fail("DTLS-SRTP fingerprint is not colon-separated hex"),
    [{<<"fingerprint">>, <<Hash/binary, " ", Body/binary>>}]
	++ case attr(<<"setup">>, Fp) of
	       <<>> -> [];
	       Setup ->
		   lists:member(Setup, [<<"active">>, <<"passive">>, <<"actpass">>, <<"holdconn">>])
		       orelse fail(["DTLS-SRTP setup '", Setup, "' is not a role"]),
		   [{<<"setup">>, Setup}]
	   end.

%% The m-section of a data channel content, from its wrapped transport.
datachannel_block(Name, Wrapped) ->
    Transport = case unwrap(Wrapped) of
		    none -> fail("webrtc-datachannel transport carries no ice-udp transport");
		    T -> T
		end,
    Port = case attr(<<"sctp-port">>, Wrapped) of
	       <<>> -> ?DC_SCTP_PORT;
	       P -> case is_uint(P, ?MAX32) of
			true -> P;
			false -> ?DC_SCTP_PORT
		    end
	   end,
    MaxSize = attr(<<"max-message-size">>, Wrapped),
    #{media => <<"application">>, protocol => ?DC_PROTOCOL, formats => [?DC_FORMAT],
      bandwidth => [],
      attrs => transport_attrs(Transport) ++ [{<<"mid">>, Name}, {<<"sctp-port">>, Port}]
	  ++ [{<<"max-message-size">>, MaxSize} || is_uint(MaxSize, ?MAX32)]
	  ++ candidates_of(Transport)}.

unwrap({_, ?NS_ICE_UDP} = T) -> T;
unwrap({_, ?NS_DATACHANNEL} = W) -> first(W, <<"transport">>, ?NS_ICE_UDP);
unwrap(_) -> none.

%% The ice-udp transport inside a webrtc-datachannel wrapper; an ice-udp
%% transport handed in is returned as it is, anything else is none.
-spec unwrap_transport(#xmlel{}) -> #xmlel{} | none.
unwrap_transport(#xmlel{} = T) ->
    case unwrap(node(T, <<>>)) of
	{El, _} -> El;
	none -> none
    end.

%% An ice-udp transport (with or without candidates) in the wrapper.
-spec wrap_transport(#xmlel{}) -> #xmlel{}.
wrap_transport(T) -> wrap_transport(T, <<>>, <<>>).

-spec wrap_transport(#xmlel{}, binary(), binary()) -> #xmlel{}.
wrap_transport(T, SctpPort, MaxMessageSize) ->
    el(<<"transport">>, [{<<"xmlns">>, ?NS_DATACHANNEL},
			 {<<"sctp-port">>, nonempty(SctpPort)},
			 {<<"max-message-size">>, nonempty(MaxMessageSize)}], [T]).

nonempty(<<>>) -> undefined;
nonempty(V) -> V.

%%% Candidates

%% A XEP-0176 <candidate/> as an a=candidate value, or error for one SDP
%% cannot carry: not udp, a field missing, or one out of the grammar of its
%% word (RFC 8839 5.1), since a value with a space or a line break in it
%% would add words or lines of the peer's choosing.
-spec candidate_to_sdp(#xmlel{}) -> {ok, binary()} | error.
candidate_to_sdp(#xmlel{} = Cand) ->
    try {ok, candidate_value(Cand)}
    catch throw:{jsdp, _} -> error
    end.

candidate_value(Cand) ->
    Get = fun(N) -> attr(N, Cand) end,
    [F, C, P0, Pr, Ip, Port] = Fields =
	[Get(N) || N <- [<<"foundation">>, <<"component">>, <<"protocol">>,
			 <<"priority">>, <<"ip">>, <<"port">>]],
    lists:foreach(fun({<<>>, N}) -> fail(["candidate missing ", N]);
		     (_) -> ok
		  end, lists:zip(Fields, [<<"foundation">>, <<"component">>, <<"protocol">>,
					  <<"priority">>, <<"ip">>, <<"port">>])),
    P = lower(P0),
    P == <<"udp">> orelse fail(["'", P, "' is not a supported protocol"]),
    is_ice(F, 32) orelse fail("candidate foundation is not ice-chars"),
    (is_uint(C, 256) andalso binary_to_integer(C) >= 1)
	orelse fail("candidate component is not 1-256"),
    is_uint(Pr, ?MAX32) orelse fail("candidate priority is not a 32-bit number"),
    is_address(Ip) orelse fail("candidate ip is not an address"),
    is_uint(Port, 65535) orelse fail("candidate port is not a port"),
    Type = case Get(<<"type">>) of
	       <<>> -> [];
	       T ->
		   lists:member(T, [<<"host">>, <<"srflx">>, <<"prflx">>, <<"relay">>])
		       orelse fail(["candidate type '", T, "' is not known"]),
		   [<<"typ">>, T]
	   end,
    RelAddr = case Get(<<"rel-addr">>) of
		  <<>> -> [];
		  RA ->
		      is_address(RA) orelse fail("candidate rel-addr is not an address"),
		      [<<"raddr">>, RA]
	      end,
    RelPort = case Get(<<"rel-port">>) of
		  <<>> -> [];
		  RP ->
		      is_uint(RP, 65535) orelse fail("candidate rel-port is not a port"),
		      [<<"rport">>, RP]
	      end,
    Generation = case Get(<<"generation">>) of
		     <<>> -> [];
		     G ->
			 is_uint(G, ?MAX32) orelse fail("candidate generation is not a number"),
			 [<<"generation">>, G]
		 end,
    Extra = Type ++ RelAddr ++ RelPort ++ Generation,
    %% (with no extra word the value ends in a space, as jinglesdp.tcl's)
    join([F, C, P, Pr, Ip, Port, join(Extra)]).

lower(B) -> << <<(case C >= $A andalso C =< $Z of true -> C + 32; false -> C end)>> || <<C>> <= B >>.

%% One a=candidate value (without "candidate:") as a XEP-0176 <candidate/>,
%% or error for one that is not usable there: XEP-0176 defines only udp,
%% and an ICE-TCP candidate (RFC 6544) needs a tcptype the element has no
%% attribute for. generation and network are required attributes: 0 each,
%% the first generation and the first interface, when the value has no
%% generation or network-id extension. The id is the value's hash, the
%% same for the same candidate.
-spec candidate_from_sdp(binary()) -> #xmlel{} | error.
candidate_from_sdp(Value) ->
    Id = <<"cand-", (integer_to_binary(erlang:phash2(Value, 1 bsl 32), 36))/binary>>,
    case build_candidate(Value, Id) of
	error -> error;
	#xmlel{attrs = A} = El -> El#xmlel{attrs = [{<<"xmlns">>, ?NS_ICE_UDP} | A]}
    end.

%% The same in an ice-udp transport with the ICE credentials it goes with
%% (none when Ufrag is <<>>): a transport-info's content, XEP-0176 5.3.
-spec candidate_from_sdp(binary(), binary(), binary()) -> #xmlel{} | error.
candidate_from_sdp(Value, Ufrag, Pwd) ->
    case candidate_from_sdp(Value) of
	error ->
	    error;
	#xmlel{attrs = [_ | A]} = El ->
	    Creds = case Ufrag of
			<<>> -> [];
			_ -> [{<<"ufrag">>, Ufrag}, {<<"pwd">>, Pwd}]
		    end,
	    el(<<"transport">>, [{<<"xmlns">>, ?NS_ICE_UDP} | Creds], [El#xmlel{attrs = A}])
    end.

build_candidate(Value, Id) ->
    case words(Value) of
	[F, C, P, Pr, Ip, Port | Extra] ->
	    case lower(P) of
		<<"udp">> ->
		    Ext = candidate_extensions(Extra, [], <<"0">>, <<"0">>),
		    el(<<"candidate">>,
		       [{<<"foundation">>, F}, {<<"component">>, C}, {<<"protocol">>, <<"udp">>},
			{<<"priority">>, Pr}, {<<"ip">>, Ip}, {<<"port">>, Port},
			{<<"id">>, Id} | Ext], []);
		_ ->
		    error
	    end;
	_ ->
	    error
    end.

%% The extension pairs after the port: typ, raddr and rport in the order
%% given (a repeated one keeps its place and takes the last value), then
%% generation and network.
candidate_extensions([K, V | Rest], Acc, Gen, Net) ->
    case K of
	<<"typ">> -> candidate_extensions(Rest, set(<<"type">>, V, Acc), Gen, Net);
	<<"raddr">> -> candidate_extensions(Rest, set(<<"rel-addr">>, V, Acc), Gen, Net);
	<<"rport">> -> candidate_extensions(Rest, set(<<"rel-port">>, V, Acc), Gen, Net);
	<<"generation">> -> candidate_extensions(Rest, Acc, V, Net);
	<<"network-id">> -> candidate_extensions(Rest, Acc, Gen, V);
	_ -> candidate_extensions(Rest, Acc, Gen, Net)
    end;
candidate_extensions(_, Acc, Gen, Net) ->
    Acc ++ [{<<"generation">>, Gen}, {<<"network">>, Net}].

set(K, V, Acc) ->
    case lists:keymember(K, 1, Acc) of
	true -> lists:keyreplace(K, 1, Acc, {K, V});
	false -> Acc ++ [{K, V}]
    end.

%% The <jingle/> with its contents' ice-udp transports' candidates dropped.
-spec without_candidates(#xmlel{}) -> #xmlel{}.
without_candidates(#xmlel{children = Cs} = Jingle) ->
    {_, Ns} = node(Jingle, <<>>),
    Jingle#xmlel{children = [strip_content(C, Ns) || C <- Cs]}.

strip_content(#xmlel{name = <<"content">>, children = Cs} = C, ParentNs) ->
    {_, Ns} = node(C, ParentNs),
    C#xmlel{children = [strip_transport(T, Ns) || T <- Cs]};
strip_content(C, _) ->
    C.

strip_transport(#xmlel{name = <<"transport">>, children = Cs} = T, ParentNs) ->
    case node(T, ParentNs) of
	{_, ?NS_ICE_UDP} ->
	    T#xmlel{children = [X || X <- Cs, not is_candidate(X)]};
	_ ->
	    T
    end;
strip_transport(T, _) ->
    T.

is_candidate(#xmlel{name = <<"candidate">>}) -> true;
is_candidate(_) -> false.

%%% from_sdp: SDP -> <jingle/>

-spec from_sdp(binary() | mod_asip_sdp:sdp(), map() | list()) -> {ok, #xmlel{}}.
from_sdp(#{session := _, media := _} = Sdp, Opts) ->
    from_sdp(mod_asip_sdp:encode(Sdp), Opts);
from_sdp(Sdp, Opts) when is_binary(Sdp) ->
    Creator = case opt(creator, Opts, <<"initiator">>) of
		  C when is_atom(C) -> atom_to_binary(C);
		  C -> C
	      end,
    Initiator = opt(initiator, Opts, true),
    {Session, Media} = parse_sdp(Sdp),
    %% Every a=group line (RFC 5888 allows several: BUNDLE beside LS), each
    %% naming only the mids this SDP has.
    Mids = [mm_first(<<"mid">>, A, M) || #{media := M, attrs := A} <- Media],
    Groups = lists:filtermap(
	       fun(V) ->
		       case [W || W <- binary:split(V, [<<" ">>, <<"\t">>, <<"\r">>, <<"\n">>, <<"\v">>, <<"\f">>],
						    [global, trim_all])] of
			   [Sem, _ | _] = Ws ->
			       case dedup([T || T <- tl(Ws), lists:member(T, Mids)]) of
				   [] -> false;
				   Tags ->
				       {true, el(<<"group">>, [{<<"xmlns">>, ?NS_GROUPING}, {<<"semantics">>, Sem}],
						 [el(<<"content">>, [{<<"name">>, T}], []) || T <- Tags])}
			       end;
			   _ ->
			       false
		       end
	       end, mm_all(<<"group">>, Session)),
    {Contents, _} = lists:mapfoldl(
		      fun(M, N) -> build_content(M, Session, Creator, Initiator, N) end,
		      1, Media),
    {ok, el(<<"jingle">>, [{<<"xmlns">>, ?NS_JINGLE}], Groups ++ Contents)}.

%% The session's a= attributes and the m-sections, each its media, its b=
%% values and its a= attributes as {Key, Value} in order (a flag's value
%% <<>>); a line that is not x=... is skipped, as are those of any other
%% type.
parse_sdp(Sdp) ->
    Lines = [trim_cr(L) || L <- binary:split(Sdp, <<"\n">>, [global])],
    {Session, Media} =
	lists:foldl(
	  fun(<<"m=", V/binary>>, {S, Ms}) ->
		  {S, [#{media => hd(words(V)), bandwidth => [], attrs => []} | Ms]};
	     (<<"b=", V/binary>>, {S, [M = #{bandwidth := B} | Ms]}) ->
		  {S, [M#{bandwidth => B ++ [V]} | Ms]};
	     (<<"a=", V/binary>>, {S, Ms}) ->
		  KV = case binary:split(V, <<":">>) of
			   [K, Rest] -> {K, Rest};
			   [K] -> {K, <<>>}
		       end,
		  case Ms of
		      [] -> {S ++ [KV], Ms};
		      [M = #{attrs := A} | Rest1] -> {S, [M#{attrs => A ++ [KV]} | Rest1]}
		  end;
	     (_, Acc) ->
		  Acc
	  end, {[], []}, Lines),
    {Session, lists:reverse(Media)}.

trim_cr(L) ->
    case binary:last(<<0, L/binary>>) of
	$\r -> trim_cr(binary:part(L, 0, byte_size(L) - 1));
	_ -> L
    end.

mm_all(K, MM) -> [V || {K1, V} <- MM, K1 == K].

mm_first(K, MM, Default) ->
    case mm_all(K, MM) of
	[V | _] -> V;
	[] -> Default
    end.

mm_has(K, MM) -> lists:keymember(K, 1, MM).

build_content(#{media := <<"application">>, attrs := A} = Media, Session, Creator, _, N) ->
    %% A data channel m-line: the wrapped transport and no description (the
    %% caller's XEP-0234 description goes beside it); senders is the
    %% caller's too, since the SDP does not say who sends a file.
    {Transport, N1} = build_transport(Media, Session, N),
    Wrapped = wrap_transport(Transport, mm_first(<<"sctp-port">>, A, <<>>),
			     mm_first(<<"max-message-size">>, A, <<>>)),
    {el(<<"content">>, [{<<"creator">>, Creator}, {<<"name">>, mm_first(<<"mid">>, A, <<"application">>)}],
	[Wrapped]), N1};
build_content(#{media := M, attrs := A} = Media, Session, Creator, Initiator, N) ->
    Senders = case senders_from_mm(A, Initiator) of
		  <<"both">> -> undefined;
		  S -> S
	      end,
    {Transport, N1} = build_transport(Media, Session, N),
    {el(<<"content">>, [{<<"creator">>, Creator}, {<<"name">>, mm_first(<<"mid">>, A, M)},
			{<<"senders">>, Senders}],
	[build_description(Media, Session, Initiator), Transport]), N1}.

%% The <description xmlns=rtp/>; INITIATOR is the SDP's author being the
%% initiator, as for the content's senders.
build_description(#{media := M, attrs := A, bandwidth := Bw}, Session, Initiator) ->
    Fbs = lists:filtermap(
	    fun(V) ->
		    case words(V) of
			[Id, <<"trr-int">>, Sub | _] when Sub /= <<>> ->
			    {true, {Id, el(<<"rtcp-fb-trr-int">>, [{<<"xmlns">>, ?NS_RTP_FEEDBACK},
								 {<<"value">>, Sub}], [])}};
			[Id, Type | Rest] ->
			    Sub = case Rest of
				      [S | _] when S /= <<>> -> S;
				      _ -> undefined
				  end,
			    {true, {Id, el(<<"rtcp-fb">>, [{<<"xmlns">>, ?NS_RTP_FEEDBACK},
							  {<<"type">>, Type}, {<<"subtype">>, Sub}], [])}};
			_ ->
			    false
		    end
	    end, mm_all(<<"rtcp-fb">>, A)),
    FbsOf = fun(Id) -> [Fb || {I, Fb} <- Fbs, I == Id] end,
    Fmtps = lists:foldl(
	      fun(V, Map) ->
		      case words(V) of
			  [Id | [_ | _] = Rest] -> Map#{Id => fmtp_to_params(join(Rest))};
			  _ -> Map
		      end
	      end, #{}, mm_all(<<"fmtp">>, A)),
    Ptimes = [{K, V} || K <- [<<"ptime">>, <<"maxptime">>],
			V <- [mm_first(K, A, <<>>)],
			is_uint(V, 65535) andalso binary_to_integer(V) > 0],
    Bandwidth = lists:filtermap(
		  fun(B) ->
			  case re:run(B, <<"^([A-Za-z0-9-]+):([0-9]+)$">>,
				      [dollar_endonly, {capture, all_but_first, binary}]) of
			      {match, [T, V]} -> {true, el(<<"bandwidth">>, [{<<"type">>, T}], [{xmlcdata, V}])};
			      nomatch -> false
			  end
		  end, Bw),
    PayloadTypes = lists:filtermap(
		     fun(V) ->
			     case words(V) of
				 [Id, Map | _] ->
				     case binary:split(Map, <<"/">>, [global]) of
					 [Name, Clock | Ch] ->
					     Channels = case Ch of
							    [C | _] -> C;
							    [] -> <<"1">>
							end,
					     {true, el(<<"payload-type">>,
						       [{<<"id">>, Id}, {<<"name">>, Name}, {<<"clockrate">>, Clock},
							{<<"channels">>, case is_one(Channels) of
									     true -> undefined;
									     false -> Channels
									 end} | Ptimes],
						       maps:get(Id, Fmtps, []) ++ FbsOf(Id))};
					 _ ->
					     false
				     end;
				 _ ->
				     false
			     end
		     end, mm_all(<<"rtpmap">>, A)),
    HdrExts = lists:filtermap(fun(V) -> sdp_to_hdrext(V, Initiator) end, mm_all(<<"extmap">>, A)),
    %% RFC 8285 6 lets extmap-allow-mixed stand at the session level, where
    %% it holds for every m-section; XEP-0294 has it per description only.
    Mixed = [el(<<"extmap-allow-mixed">>, [{<<"xmlns">>, ?NS_RTP_HDREXT}], [])
	     || mm_has(<<"extmap-allow-mixed">>, A) orelse mm_has(<<"extmap-allow-mixed">>, Session)],
    SsrcGroups = lists:filtermap(
		   fun(V) ->
			   case words(V) of
			       [Sem | [_ | _] = Ssrcs] ->
				   case lists:all(fun(S) -> is_uint(S, ?MAX32) end, Ssrcs) of
				       true ->
					   {true, el(<<"ssrc-group">>, [{<<"xmlns">>, ?NS_RTP_SSMA}, {<<"semantics">>, Sem}],
						     [el(<<"source">>, [{<<"ssrc">>, S}], []) || S <- Ssrcs])};
				       false ->
					   false
				   end;
			       _ ->
				   false
			   end
		   end, mm_all(<<"ssrc-group">>, A)),
    Mux = [el(<<"rtcp-mux">>, [], []) || mm_has(<<"rtcp-mux">>, A)],
    el(<<"description">>, [{<<"xmlns">>, ?NS_RTP}, {<<"media">>, M}],
       Bandwidth ++ FbsOf(<<"*">>) ++ PayloadTypes ++ HdrExts ++ Mixed ++ SsrcGroups
       ++ sources(mm_all(<<"ssrc">>, A)) ++ Mux).

%% jinglesdp.tcl compares the channel count with 1 as Tcl's expr does: as
%% a number when it is one, else as a string.
is_one(C) ->
    case {catch binary_to_integer(C), catch binary_to_float(C)} of
	{1, _} -> true;
	{_, F} when F == 1.0 -> true;
	_ -> false
    end.

%% The inverse of params_to_fmtp: a value with no '=' and no ';' is one
%% nameless parameter; otherwise ';' separated pairs, each split at its
%% first '=' only, so a value that holds one (H.264's base64
%% sprop-parameter-sets) survives whole.
fmtp_to_params(Rest0) ->
    Rest = trim(Rest0),
    case Rest of
	<<>> ->
	    [];
	_ ->
	    case binary:match(Rest, [<<"=">>, <<";">>]) of
		nomatch ->
		    [el(<<"parameter">>, [{<<"value">>, Rest}], [])];
		_ ->
		    lists:filtermap(
		      fun(Pair0) ->
			      case binary:split(trim(Pair0), <<"=">>) of
				  [<<>>] -> false;
				  [Name] -> {true, el(<<"parameter">>, [{<<"name">>, Name}], [])};
				  [Name, Value] ->
				      case trim(Name) of
					  <<>> -> false;
					  N -> {true, el(<<"parameter">>, [{<<"name">>, N}, {<<"value">>, trim(Value)}], [])}
				      end
			      end
		      end, binary:split(Rest, <<";">>, [global]))
	    end
    end.

%% An a=extmap value as an <rtp-hdrext/>, false for one that is not: the
%% direction form becomes senders, and every word after the URI a
%% <parameter/>.
sdp_to_hdrext(V, Initiator) ->
    case binary:split(V, [<<" ">>, <<"\t">>, <<"\r">>, <<"\n">>, <<"\v">>, <<"\f">>], [global, trim_all]) of
	[Head, Uri | Words] ->
	    case re:run(Head, <<"^([0-9]+)(?:/(sendrecv|sendonly|recvonly|inactive))?$">>,
			[dollar_endonly, {capture, all_but_first, binary}]) of
		{match, [Id | Dir]} ->
		    Senders = case Dir of
				  [D] -> case senders_from_mm([{D, <<>>}], Initiator) of
					     <<"both">> -> undefined;
					     S -> S
					 end;
				  [] -> undefined
			      end,
		    {true, el(<<"rtp-hdrext">>,
			      [{<<"xmlns">>, ?NS_RTP_HDREXT}, {<<"id">>, Id}, {<<"uri">>, Uri},
			       {<<"senders">>, Senders}],
			      [case binary:split(W, <<"=">>) of
				   [N] -> el(<<"parameter">>, [{<<"name">>, N}], []);
				   [N, Pv] -> el(<<"parameter">>, [{<<"name">>, N}, {<<"value">>, Pv}], [])
			       end || W <- Words])};
		nomatch ->
		    false
	    end;
	_ ->
	    false
    end.

%% XEP-0339 sources, in the order their ssrcs first appear, each with its
%% parameters; a line whose ssrc is not a 32-bit number (RFC 3550)
%% describes no source.
sources(Values) ->
    Params = lists:filtermap(
	       fun(V) ->
		       case words(V) of
			   [Ssrc | [_ | _] = Rest] ->
			       case is_uint(Ssrc, ?MAX32) of
				   true ->
				       case binary:split(join(Rest), <<":">>) of
					   [<<>> | _] -> false;
					   [Pn] -> {true, {Ssrc, el(<<"parameter">>, [{<<"name">>, Pn}], [])}};
					   [Pn, <<>>] -> {true, {Ssrc, el(<<"parameter">>, [{<<"name">>, Pn}], [])}};
					   [Pn, Pv] -> {true, {Ssrc, el(<<"parameter">>, [{<<"name">>, Pn},
											   {<<"value">>, Pv}], [])}}
				       end;
				   false ->
				       false
			       end;
			   _ ->
			       false
		       end
	       end, Values),
    [el(<<"source">>, [{<<"xmlns">>, ?NS_RTP_SSMA}, {<<"ssrc">>, S}], [P || {S1, P} <- Params, S1 == S])
     || S <- dedup([S || {S, _} <- Params])].

%% The <transport xmlns=ice-udp/> of an m-section: its own ICE credentials
%% and options, its fingerprint and setup (else the session's: XEP-0320,
%% and an SDP without a=setup, RFC 8842 5, still has the fingerprint, which
%% goes out with no setup rather than not at all), its candidates, numbered
%% from N.
build_transport(#{attrs := A}, Session, N) ->
    Ufrag = mm_first(<<"ice-ufrag">>, A, <<>>),
    Pwd = mm_first(<<"ice-pwd">>, A, <<>>),
    Fp = mm_first(<<"fingerprint">>, A, mm_first(<<"fingerprint">>, Session, <<>>)),
    Setup = mm_first(<<"setup">>, A, mm_first(<<"setup">>, Session, <<>>)),
    Options = mm_first(<<"ice-options">>, A, <<>>),
    FpEl = case words(Fp) of
	       [Hash, _ | _] = Ws when Fp /= <<>> ->
		   [el(<<"fingerprint">>, [{<<"xmlns">>, ?NS_DTLS}, {<<"hash">>, Hash},
					   {<<"setup">>, nonempty(Setup)}],
		       [{xmlcdata, join(tl(Ws))}])];
	       _ ->
		   []
	   end,
    OptEls = [el(O, [{<<"xmlns">>, ?NS_ICE_OPTION}], [])
	      || Options /= <<>>, O <- words(Options), lists:member(O, ?ICE_OPTIONS_KNOWN)],
    {Cands, N1} = lists:foldl(
		    fun(V, {Acc, I}) ->
			    case build_candidate(V, <<"cand", (integer_to_binary(I))/binary>>) of
				error -> {Acc, I};
				El -> {Acc ++ [El], I + 1}
			    end
		    end, {[], N}, mm_all(<<"candidate">>, A)),
    {el(<<"transport">>, [{<<"xmlns">>, ?NS_ICE_UDP}, {<<"ufrag">>, nonempty(Ufrag)},
			  {<<"pwd">>, nonempty(Pwd)}], FpEl ++ OptEls ++ Cands), N1}.
