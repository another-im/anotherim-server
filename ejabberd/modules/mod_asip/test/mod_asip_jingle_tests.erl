%%% mod_asip_jingle's tests: libtacky's tests/client/test_jinglesdp.tcl
%%% ported case by case, round trips both ways over the fixtures (Chrome's
%%% offer, FreeSWITCH 1.11's offer and answer) exact where jinglesdp.tcl's
%%% are, and every refusal of a value a peer may not put in a description.
-module(mod_asip_jingle_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("fast_xml/include/fxml.hrl").

-define(NS_JINGLE, <<"urn:xmpp:jingle:1">>).
-define(NS_RTP, <<"urn:xmpp:jingle:apps:rtp:1">>).
-define(NS_DTLS, <<"urn:xmpp:jingle:apps:dtls:0">>).
-define(NS_GROUPING, <<"urn:xmpp:jingle:apps:grouping:0">>).
-define(NS_ICE_UDP, <<"urn:xmpp:jingle:transports:ice-udp:1">>).
-define(NS_RTP_HDREXT, <<"urn:xmpp:jingle:apps:rtp:rtp-hdrext:0">>).
-define(NS_RTP_FEEDBACK, <<"urn:xmpp:jingle:apps:rtp:rtcp-fb:0">>).
-define(NS_RTP_SSMA, <<"urn:xmpp:jingle:apps:rtp:ssma:0">>).
-define(NS_ICE_OPTION, <<"http://gultsch.de/xmpp/drafts/jingle/transports/ice-udp/option">>).
-define(NS_DC, <<"urn:xmpp:jingle:transports:webrtc-datachannel:1">>).

-define(EVIL, <<"0\r\na=fingerprint:sha-256 EE:EE:EE">>).

%%% Helpers

fixture(Name) ->
    Dir = filename:join(filename:dirname(code:which(?MODULE)), "asip-fixtures"),
    {ok, B} = file:read_file(filename:join(Dir, Name)),
    B.

b(V) when is_binary(V) -> V;
b(V) when is_atom(V) -> atom_to_binary(V);
b(V) when is_integer(V) -> integer_to_binary(V);
b(V) when is_list(V) -> list_to_binary(V).

%% An element: attributes as {Key, Value} (body for its text), children.
x(Name, Attrs) -> x(Name, Attrs, []).
x(Name, Attrs, Kids) ->
    #xmlel{name = b(Name), attrs = [{b(K), b(V)} || {K, V} <- Attrs, K /= body],
	   children = Kids ++ [{xmlcdata, b(V)} || {body, V} <- Attrs]}.

fp() -> fp(<<"AA:BB">>).
fp(Body) -> x(fingerprint, [{xmlns, ?NS_DTLS}, {hash, 'sha-256'}, {setup, actpass}, {body, Body}]).

%% A session of one audio content: payload-types KIDS, a transport of ATTRS.
session(Kids) -> session(Kids, [{ufrag, abc}, {pwd, xyzxyzxyzxyz}]).
session(Kids, TAttrs) ->
    x(jingle, [{xmlns, ?NS_JINGLE}, {action, 'session-initiate'}, {sid, s1}],
      [x(content, [{creator, initiator}, {name, audio}],
	 [x(description, [{xmlns, ?NS_RTP}, {media, audio}], Kids),
	  x(transport, [{xmlns, ?NS_ICE_UDP} | TAttrs], [fp()])])]).

pcmu() -> x('payload-type', [{id, 0}, {name, 'PCMU'}, {clockrate, 8000}]).

sdp(J) -> sdp(J, true).
sdp(J, Init) ->
    {ok, S} = mod_asip_jingle:to_sdp(J, #{initiator => Init}),
    S.

err(J) -> mod_asip_jingle:to_sdp(J, []).

lines(S) -> [L || L <- binary:split(S, <<"\r\n">>, [global]), L /= <<>>].

grep(S, Prefix) ->
    N = byte_size(Prefix),
    [L || <<P:N/binary, _/binary>> = L <- lines(S), P == Prefix].

in(L, S) -> lists:member(b(L), lines(S)).

jingle(Sdp) -> jingle(Sdp, #{}).
jingle(Sdp, Opts) ->
    {ok, J} = mod_asip_jingle:from_sdp(Sdp, Opts),
    J.

kids(#xmlel{children = C}, Name) -> [K || #xmlel{name = N} = K <- C, N == b(Name)].

kid(El, []) -> El;
kid(El, [Name | Path]) -> kid(hd(kids(El, Name)), Path).

a(El, Name) -> fxml:get_tag_attr_s(b(Name), El).
has(El, Name) -> lists:keymember(b(Name), 1, El#xmlel.attrs).
text(El) -> fxml:get_tag_cdata(El).

%% A description of MLINE with ATTRS and ICE and DTLS (the Tcl's
%% jinglesdp_test_media).
media(MLine, Attrs) ->
    iolist_to_binary(["v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\n", MLine, "\r\nc=IN IP4 0.0.0.0\r\n",
		      [["a=", A, "\r\n"] || A <- Attrs],
		      "a=ice-ufrag:abc\r\na=ice-pwd:xyz\r\na=fingerprint:sha-256 AA:BB\r\na=setup:actpass\r\n"]).

%%% to_sdp

to_sdp_minimal_audio_test() ->
    S = sdp(x(jingle, [{xmlns, ?NS_JINGLE}],
	      [x(content, [{xmlns, ?NS_JINGLE}, {creator, initiator}, {name, audio}, {senders, both}],
		 [x(description, [{xmlns, ?NS_RTP}, {media, audio}],
		    [x('payload-type', [{id, 111}, {name, opus}, {clockrate, 48000}, {channels, 2}]), pcmu()]),
		  x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, abc}, {pwd, xyz}], [fp(<<"AA:BB:CC">>)])])])),
    ?assertEqual(<<"v=0">>, hd(lines(S))),
    [?assert(in(L, S)) || L <- ["a=msid-semantic: WMS my-media-stream", "m=audio 9 UDP/TLS/RTP/SAVPF 111 0",
				"c=IN IP4 0.0.0.0", "a=rtpmap:111 opus/48000/2", "a=rtpmap:0 PCMU/8000",
				"a=ice-ufrag:abc", "a=ice-pwd:xyz", "a=fingerprint:sha-256 AA:BB:CC",
				"a=setup:actpass", "a=mid:audio", "a=sendrecv"]].

to_sdp_fmtp_and_rtcp_fb_test() ->
    S = sdp(x(jingle, [{xmlns, ?NS_JINGLE}],
	      [x(content, [{creator, initiator}, {name, video}],
		 [x(description, [{xmlns, ?NS_RTP}, {media, video}],
		    [x('payload-type', [{id, 96}, {name, 'VP8'}, {clockrate, 90000}],
		       [x(parameter, [{name, 'max-fr'}, {value, 60}]),
			x('rtcp-fb', [{xmlns, ?NS_RTP_FEEDBACK}, {type, nack}]),
			x('rtcp-fb', [{xmlns, ?NS_RTP_FEEDBACK}, {type, nack}, {subtype, pli}])]),
		     x('payload-type', [{id, 97}, {name, rtx}, {clockrate, 90000}],
		       [x(parameter, [{name, apt}, {value, 96}]), x(parameter, [{name, 'rtx-time'}, {value, 3000}])]),
		     x('rtcp-fb', [{xmlns, ?NS_RTP_FEEDBACK}, {type, 'goog-remb'}])]),
		  x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, abc}, {pwd, xyz}], [fp(<<"AA">>)])])])),
    [?assert(in(L, S)) || L <- ["a=fmtp:96 max-fr=60", "a=fmtp:97 apt=96;rtx-time=3000", "a=rtcp-fb:96 nack",
				"a=rtcp-fb:96 nack pli", "a=rtcp-fb:* goog-remb"]].

to_sdp_candidates_test() ->
    S = sdp(x(jingle, [{xmlns, ?NS_JINGLE}],
	      [x(content, [{creator, initiator}, {name, audio}],
		 [x(description, [{xmlns, ?NS_RTP}, {media, audio}], [pcmu()]),
		  x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, abc}, {pwd, xyz}],
		    [fp(<<"AA">>),
		     x(candidate, [{foundation, 1}, {component, 1}, {protocol, udp}, {priority, 2122260223},
				   {ip, "192.0.2.1"}, {port, 54321}, {type, host}, {generation, 0}]),
		     x(candidate, [{foundation, 2}, {component, 1}, {protocol, 'UDP'}, {priority, 1686052607},
				   {ip, "198.51.100.1"}, {port, 56789}, {type, srflx}, {'rel-addr', "10.0.0.1"},
				   {'rel-port', 54321}, {generation, 0}])])])])),
    ?assert(in("a=candidate:1 1 udp 2122260223 192.0.2.1 54321 typ host generation 0", S)),
    ?assert(in("a=candidate:2 1 udp 1686052607 198.51.100.1 56789 typ srflx raddr 10.0.0.1 rport 54321 generation 0", S)).

to_sdp_bundle_and_extmap_test() ->
    S = sdp(x(jingle, [{xmlns, ?NS_JINGLE}],
	      [x(group, [{xmlns, ?NS_GROUPING}, {semantics, 'BUNDLE'}],
		 [x(content, [{name, audio}]), x(content, [{name, video}])]),
	       x(content, [{creator, initiator}, {name, audio}],
		 [x(description, [{xmlns, ?NS_RTP}, {media, audio}],
		    [x('payload-type', [{id, 111}, {name, opus}, {clockrate, 48000}, {channels, 2}]),
		     x('rtp-hdrext', [{xmlns, ?NS_RTP_HDREXT}, {id, 1}, {uri, "urn:ietf:params:rtp-hdrext:ssrc-audio-level"}]),
		     x('extmap-allow-mixed', [{xmlns, ?NS_RTP_HDREXT}]),
		     x('rtcp-mux', [{xmlns, ?NS_RTP}])]),
		  x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, a}, {pwd, b}], [fp(<<"AA">>)])])])),
    [?assert(in(L, S)) || L <- ["a=group:BUNDLE audio", "a=extmap:1 urn:ietf:params:rtp-hdrext:ssrc-audio-level",
				"a=extmap-allow-mixed", "a=rtcp-mux"]].

to_sdp_sources_test() ->
    S = sdp(x(jingle, [{xmlns, ?NS_JINGLE}],
	      [x(content, [{creator, initiator}, {name, video}],
		 [x(description, [{xmlns, ?NS_RTP}, {media, video}],
		    [x('payload-type', [{id, 96}, {name, 'VP8'}, {clockrate, 90000}]),
		     x('ssrc-group', [{xmlns, ?NS_RTP_SSMA}, {semantics, 'FID'}],
		       [x(source, [{ssrc, 1111}]), x(source, [{ssrc, 2222}])]),
		     x(source, [{xmlns, ?NS_RTP_SSMA}, {ssrc, 1111}],
		       [x(parameter, [{name, cname}, {value, alice}]),
			x(parameter, [{name, msid}, {value, "stream-id track-id"}]),
			x(parameter, [{name, flag}])])]),
		  x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, a}, {pwd, b}], [fp(<<"AA">>)])])])),
    [?assert(in(L, S)) || L <- ["a=ssrc-group:FID 1111 2222", "a=ssrc:1111 cname:alice",
				"a=ssrc:1111 msid:stream-id track-id", "a=ssrc:1111 flag"]].

to_sdp_senders_test() ->
    J = fun(Senders) ->
		x(jingle, [{xmlns, ?NS_JINGLE}],
		  [x(content, [{xmlns, ?NS_JINGLE}, {creator, initiator}, {name, audio}, {senders, Senders}],
		     [x(description, [{xmlns, ?NS_RTP}, {media, audio}], [pcmu()]),
		      x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, a}, {pwd, b}], [fp(<<"AA">>)])])])
	end,
    [?assert(in(["a=", atom_to_list(Want)], sdp(J(Senders), Init)))
     || {Senders, Init, Want} <- [{both, true, sendrecv}, {none, true, inactive}, {initiator, true, sendonly},
				  {initiator, false, recvonly}, {responder, true, recvonly},
				  {responder, false, sendonly}, {bogus, true, sendrecv}]].

%%% from_sdp

from_sdp_minimal_test() ->
    J = jingle(<<"v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111 0\r\nc=IN IP4 0.0.0.0\r\n"
		 "a=rtpmap:111 opus/48000/2\r\na=rtpmap:0 PCMU/8000\r\na=ice-ufrag:abc\r\na=ice-pwd:xyz\r\n"
		 "a=fingerprint:sha-256 AA:BB:CC\r\na=setup:actpass\r\na=mid:audio\r\na=sendrecv\r\na=rtcp-mux\r\n">>),
    C = kid(J, [content]),
    D = kid(C, [description]),
    T = kid(C, [transport]),
    Pt = kid(D, ['payload-type']),
    Fp = kid(T, [fingerprint]),
    ?assertEqual(?NS_JINGLE, a(J, xmlns)),
    ?assertEqual([<<"audio">>, <<"initiator">>], [a(C, name), a(C, creator)]),
    ?assertEqual([?NS_RTP, ?NS_ICE_UDP, ?NS_DTLS], [a(D, xmlns), a(T, xmlns), a(Fp, xmlns)]),
    ?assertEqual([<<"111">>, <<"opus">>, <<"48000">>, <<"2">>],
		 [a(Pt, id), a(Pt, name), a(Pt, clockrate), a(Pt, channels)]),
    ?assertEqual([<<"abc">>, <<"xyz">>], [a(T, ufrag), a(T, pwd)]),
    ?assertEqual([<<"sha-256">>, <<"actpass">>, <<"AA:BB:CC">>], [a(Fp, hash), a(Fp, setup), text(Fp)]),
    ?assertMatch([_], kids(D, 'rtcp-mux')).

from_sdp_bundle_test() ->
    J = jingle(<<"v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\na=group:BUNDLE audio video\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"
		 "c=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\na=fingerprint:sha-256 AA\r\n"
		 "a=setup:actpass\r\na=mid:audio\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:96 VP8/90000\r\n"
		 "a=ice-ufrag:a\r\na=ice-pwd:b\r\na=fingerprint:sha-256 AA\r\na=setup:actpass\r\na=mid:video\r\n">>),
    G = kid(J, [group]),
    ?assertEqual([?NS_GROUPING, <<"BUNDLE">>], [a(G, xmlns), a(G, semantics)]),
    ?assertEqual([<<"audio">>, <<"video">>], [a(C, name) || C <- kids(G, content)]),
    ?assertEqual([<<"audio">>, <<"video">>], [a(C, name) || C <- kids(J, content)]).

from_sdp_sources_test() ->
    J = jingle(<<"v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\n"
		 "a=rtpmap:96 VP8/90000\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\na=fingerprint:sha-256 AA\r\na=setup:actpass\r\n"
		 "a=mid:video\r\na=ssrc-group:FID 1111 2222\r\na=ssrc:1111 cname:alice\r\na=ssrc:1111 msid:tacky v\r\n"
		 "a=ssrc:2222 cname:alice\r\n">>),
    D = kid(J, [content, description]),
    [S1, S2] = kids(D, source),
    ?assertEqual([?NS_RTP_SSMA, <<"1111">>, <<"2222">>], [a(S1, xmlns), a(S1, ssrc), a(S2, ssrc)]),
    ?assertEqual([{<<"cname">>, <<"alice">>}, {<<"msid">>, <<"tacky v">>}],
		 [{a(P, name), a(P, value)} || P <- kids(S1, parameter)]).

from_sdp_candidate_test() ->
    J = jingle(<<"v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 0\r\nc=IN IP4 0.0.0.0\r\n"
		 "a=rtpmap:0 PCMU/8000\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\na=fingerprint:sha-256 AA\r\na=setup:actpass\r\n"
		 "a=mid:audio\r\na=candidate:1 1 udp 2122260223 192.0.2.1 54321 typ host generation 0\r\n"
		 "a=candidate:2 1 udp 1686052607 198.51.100.1 56789 typ srflx raddr 10.0.0.1 rport 54321 generation 0\r\n">>),
    [C0, C1] = kids(kid(J, [content, transport]), candidate),
    ?assertEqual([<<"1">>, <<"udp">>, <<"192.0.2.1">>, <<"host">>, <<"cand1">>],
		 [a(C0, foundation), a(C0, protocol), a(C0, ip), a(C0, type), a(C0, id)]),
    ?assertEqual([<<"srflx">>, <<"10.0.0.1">>, <<"54321">>, <<"cand2">>],
		 [a(C1, type), a(C1, 'rel-addr'), a(C1, 'rel-port'), a(C1, id)]).

from_sdp_fmtp_and_fb_test() ->
    J = jingle(<<"v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96 97\r\nc=IN IP4 0.0.0.0\r\n"
		 "a=rtpmap:96 VP8/90000\r\na=rtpmap:97 rtx/90000\r\na=fmtp:96 max-fr=60\r\na=fmtp:97 apt=96;rtx-time=3000\r\n"
		 "a=rtcp-fb:96 nack\r\na=rtcp-fb:96 nack pli\r\na=rtcp-fb:* goog-remb\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\n"
		 "a=fingerprint:sha-256 AA\r\na=setup:actpass\r\na=mid:video\r\n">>),
    D = kid(J, [content, description]),
    [Pt96, Pt97] = kids(D, 'payload-type'),
    ?assertEqual([<<"goog-remb">>], [a(F, type) || F <- kids(D, 'rtcp-fb')]),
    ?assertEqual([{<<"nack">>, <<>>}, {<<"nack">>, <<"pli">>}], [{a(F, type), a(F, subtype)} || F <- kids(Pt96, 'rtcp-fb')]),
    ?assertEqual([{<<"max-fr">>, <<"60">>}], [{a(P, name), a(P, value)} || P <- kids(Pt96, parameter)]),
    ?assertEqual([{<<"apt">>, <<"96">>}, {<<"rtx-time">>, <<"3000">>}], [{a(P, name), a(P, value)} || P <- kids(Pt97, parameter)]).

from_sdp_senders_test() ->
    Make = fun(Dir) ->
		   <<"v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 0\r\nc=IN IP4 0.0.0.0\r\n"
		     "a=rtpmap:0 PCMU/8000\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\na=fingerprint:sha-256 AA\r\na=setup:actpass\r\n"
		     "a=mid:audio\r\na=", Dir/binary, "\r\n">>
	   end,
    ?assertEqual([<<>>, <<"none">>, <<"initiator">>, <<"responder">>, <<"responder">>, <<"initiator">>, <<>>],
		 [a(kid(jingle(Make(Dir), #{initiator => Init}), [content]), senders)
		  || {Dir, Init} <- [{<<"sendrecv">>, true}, {<<"inactive">>, true}, {<<"sendonly">>, true},
				     {<<"sendonly">>, false}, {<<"recvonly">>, true}, {<<"recvonly">>, false},
				     {<<"x-other">>, true}]]).

from_sdp_garbage_test() ->
    J = jingle(<<"not an sdp at all\r\nrandom junk\r\n">>),
    ?assertEqual({<<"jingle">>, []}, {J#xmlel.name, kids(J, content)}).

%%% Candidates

%% a candidate from_sdp cannot build (tcp, too short) is left out, and the
%% ids count those it builds
from_sdp_candidates_skipped_test() ->
    J = jingle(media("m=audio 9 X 0", ["rtpmap:0 PCMU/8000", "candidate:1 1 tcp 1 192.0.2.1 9 typ host tcptype active",
				       "candidate:2 1 udp 1 192.0.2.1", "candidate:3 1 udp 1 192.0.2.1 9 typ host"])),
    ?assertEqual([{<<"3">>, <<"cand1">>}], [{a(C, foundation), a(C, id)} || C <- kids(kid(J, [content, transport]), candidate)]).

build_candidate_incomplete_test() ->
    ?assertEqual(error, mod_asip_jingle:candidate_from_sdp(<<>>)),
    ?assertEqual(error, mod_asip_jingle:candidate_from_sdp(<<"1 1 udp 2122260223 192.0.2.1">>)),
    ?assertEqual(error, mod_asip_jingle:candidate_from_sdp(<<"1 1 udp 2122260223 192.0.2.1">>, <<"u">>, <<"p">>)).

candidate_to_sdp_non_udp_test() ->
    C = x(candidate, [{foundation, 1}, {component, 1}, {protocol, tcp}, {priority, 2122260223},
		      {ip, "192.0.2.1"}, {port, 9}, {type, host}]),
    ?assertEqual(error, mod_asip_jingle:candidate_to_sdp(C)),
    ?assertThrow({jsdp, <<"'tcp' is not a supported protocol">>}, mod_asip_jingle:candidate_value(C)).

candidate_to_sdp_missing_field_test() ->
    Base = [{foundation, 1}, {component, 1}, {protocol, udp}, {priority, 2122260223}, {ip, "192.0.2.1"}, {port, 9}],
    [?assertEqual({jsdp, <<"candidate missing ", (b(K))/binary>>},
		  catch mod_asip_jingle:candidate_value(x(candidate, lists:keydelete(K, 1, Base))))
     || {K, _} <- Base],
    %% with no extension the value ends in a space, as jinglesdp.tcl's
    ?assertEqual({ok, <<"1 1 udp 2122260223 192.0.2.1 9 ">>}, mod_asip_jingle:candidate_to_sdp(x(candidate, Base))).

candidate_roundtrip_test() ->
    V = <<"1 1 udp 1686052607 198.51.100.1 56789 typ srflx raddr 10.0.0.1 rport 54321 generation 0">>,
    ?assertEqual({ok, V}, mod_asip_jingle:candidate_to_sdp(mod_asip_jingle:candidate_from_sdp(V))).

%% a candidate whose generation carries a line and a second fingerprint is
%% dropped, and the SDP holds the sealed fingerprint alone
to_sdp_candidate_line_break_test() ->
    S = sdp(x(jingle, [{xmlns, ?NS_JINGLE}],
	      [x(content, [{creator, initiator}, {name, audio}],
		 [x(description, [{xmlns, ?NS_RTP}, {media, audio}], [pcmu()]),
		  x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, abc}, {pwd, xyz}],
		    [fp(), x(candidate, [{foundation, 1}, {component, 1}, {protocol, udp}, {priority, 1},
					 {ip, "192.0.2.1"}, {port, 9}, {type, host}, {generation, ?EVIL}])])])])),
    ?assertEqual([<<"a=fingerprint:sha-256 AA:BB">>], grep(S, <<"a=fingerprint:">>)),
    ?assertEqual([], grep(S, <<"a=candidate:">>)).

candidate_field_grammar_test() ->
    Base = [{foundation, 1}, {component, 1}, {protocol, udp}, {priority, 1}, {ip, "192.0.2.1"}, {port, 9}, {type, host}],
    Bad = [{foundation, "1 2", "candidate foundation is not ice-chars"},
	   {component, 0, "candidate component is not 1-256"},
	   {component, x, "candidate component is not 1-256"},
	   {priority, -1, "candidate priority is not a 32-bit number"},
	   {priority, 4294967296, "candidate priority is not a 32-bit number"},
	   {ip, "192.0.2.1 9", "candidate ip is not an address"},
	   {port, 65536, "candidate port is not a port"},
	   {type, "host\r\na=x", "candidate type 'host\r\na=x' is not known"},
	   {type, bogus, "candidate type 'bogus' is not known"},
	   {'rel-addr', "10.0.0.1\n", "candidate rel-addr is not an address"},
	   {'rel-port', "1e3", "candidate rel-port is not a port"},
	   {generation, ?EVIL, "candidate generation is not a number"}],
    [?assertThrow({jsdp, Why}, mod_asip_jingle:candidate_value(x(candidate, lists:keystore(K, 1, Base, {K, V}))))
     || {K, V, Why0} <- Bad, Why <- [b(Why0)]].

%% XEP-0176 candidates we build: generation and network 0 when the value
%% has none, kept when it has; a tcp one not built; the order of the
%% extensions kept, a repeated one in its place with the last value
build_candidate_network_and_generation_test() ->
    A = mod_asip_jingle:candidate_from_sdp(<<"1 1 udp 2122260223 192.0.2.1 54321 typ host">>),
    B = mod_asip_jingle:candidate_from_sdp(<<"1 1 udp 2122260223 192.0.2.1 54321 typ host generation 2 network-id 3">>),
    ?assertEqual([<<"0">>, <<"0">>, <<"2">>, <<"3">>], [a(A, generation), a(A, network), a(B, generation), a(B, network)]),
    ?assertEqual(error, mod_asip_jingle:candidate_from_sdp(<<"1 1 tcp 1518280447 192.0.2.1 9 typ host tcptype active">>)),
    C = mod_asip_jingle:candidate_from_sdp(<<"F 2 UDP 7 192.0.2.1 9 rport 1 typ relay x y raddr 10.0.0.1 typ srflx odd">>),
    ?assertMatch(#xmlel{name = <<"candidate">>,
			attrs = [{<<"xmlns">>, ?NS_ICE_UDP}, {<<"foundation">>, <<"F">>}, {<<"component">>, <<"2">>},
				 {<<"protocol">>, <<"udp">>}, {<<"priority">>, <<"7">>}, {<<"ip">>, <<"192.0.2.1">>},
				 {<<"port">>, <<"9">>}, {<<"id">>, <<"cand-", _/binary>>}, {<<"rel-port">>, <<"1">>},
				 {<<"type">>, <<"srflx">>}, {<<"rel-addr">>, <<"10.0.0.1">>},
				 {<<"generation">>, <<"0">>}, {<<"network">>, <<"0">>}]}, C),
    %% the same value, the same id
    ?assertEqual(C, mod_asip_jingle:candidate_from_sdp(<<"F 2 UDP 7 192.0.2.1 9 rport 1 typ relay x y raddr 10.0.0.1 typ srflx odd">>)).

%% a transport-info's transport: the credentials when there are some
candidate_in_transport_test() ->
    V = <<"1 1 udp 1 192.0.2.1 9 typ host generation 0">>,
    T = mod_asip_jingle:candidate_from_sdp(V, <<"u">>, <<"p">>),
    ?assertEqual([?NS_ICE_UDP, <<"u">>, <<"p">>], [a(T, xmlns), a(T, ufrag), a(T, pwd)]),
    [C] = kids(T, candidate),
    ?assertNot(has(C, xmlns)),
    ?assertEqual({ok, V}, mod_asip_jingle:candidate_to_sdp(C)),
    T2 = mod_asip_jingle:candidate_from_sdp(V, <<>>, <<>>),
    ?assertEqual([{<<"xmlns">>, ?NS_ICE_UDP}], T2#xmlel.attrs).

%%% What a peer may not put in a description

to_sdp_channels_not_a_number_test() ->
    ?assertEqual({error, <<"payload-type 111 channels is not a count">>},
		 err(session([x('payload-type', [{id, 111}, {name, opus}, {clockrate, 48000}, {channels, stereo}])]))),
    ?assertEqual({error, <<"payload-type 111 channels is not a count">>},
		 err(session([x('payload-type', [{id, 111}, {name, opus}, {clockrate, 48000}, {channels, 0}])]))).

to_sdp_clockrate_not_a_number_test() ->
    ?assertEqual({error, <<"payload-type 111 clockrate is not a number">>},
		 err(session([x('payload-type', [{id, 111}, {name, opus}, {clockrate, fast}])]))).

to_sdp_no_payload_types_test() ->
    ?assertEqual({error, <<"description audio has no payload-type">>}, err(session([]))).

to_sdp_no_usable_content_test() ->
    ?assertEqual({error, <<"no content carries both an RTP description and an ice-udp transport">>},
		 err(x(jingle, [{xmlns, ?NS_JINGLE}],
		       [x(content, [{creator, initiator}, {name, audio}],
			  [x(description, [{xmlns, ?NS_RTP}, {media, audio}], [pcmu()])])]))).

to_sdp_transport_without_ufrag_test() ->
    ?assertEqual({error, <<"transport missing ufrag">>}, err(session([pcmu()], []))),
    ?assertEqual({error, <<"transport missing pwd">>}, err(session([pcmu()], [{ufrag, a}]))).

to_sdp_ufrag_line_break_test() ->
    ?assertEqual({error, <<"transport ufrag is not ice-chars">>},
		 err(session([pcmu()], [{ufrag, "abc\r\na=fingerprint:sha-256 EE"}, {pwd, xyz}]))),
    ?assertEqual({error, <<"transport pwd is not ice-chars">>}, err(session([pcmu()], [{ufrag, abc}, {pwd, "x y"}]))).

to_sdp_fingerprint_grammar_test() ->
    J = fun(Hash, Setup, Body) ->
		x(jingle, [{xmlns, ?NS_JINGLE}],
		  [x(content, [{creator, initiator}, {name, audio}],
		     [x(description, [{xmlns, ?NS_RTP}, {media, audio}], [pcmu()]),
		      x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, abc}, {pwd, xyz}],
			[x(fingerprint, [{xmlns, ?NS_DTLS}, {hash, Hash}, {setup, Setup}, {body, Body}])])])])
	end,
    ?assertEqual({error, <<"DTLS-SRTP fingerprint is not colon-separated hex">>}, err(J('sha-256', actpass, "AA:BB\r\na=x"))),
    ?assertEqual({error, <<"DTLS-SRTP hash is not a token">>}, err(J("sha-256 x", actpass, "AA:BB"))),
    ?assertEqual({error, <<"DTLS-SRTP setup 'actpass\r\na=x' is not a role">>}, err(J('sha-256', "actpass\r\na=x", "AA:BB"))),
    ?assertEqual({error, <<"DTLS-SRTP missing hash">>}, err(J(<<>>, actpass, "AA:BB"))),
    ?assertEqual({error, <<"DTLS-SRTP missing hash">>}, err(J('sha-256', actpass, <<>>))),
    %% a fingerprint with no setup goes out without a=setup
    S = sdp(J('sha-256', <<>>, "aa:bb")),
    ?assertEqual({[<<"a=fingerprint:sha-256 aa:bb">>], []}, {grep(S, <<"a=fingerprint">>), grep(S, <<"a=setup">>)}).

to_sdp_content_name_line_break_test() ->
    ?assertEqual({error, <<"content name is not a token">>},
		 err(x(jingle, [{xmlns, ?NS_JINGLE}],
		       [x(content, [{creator, initiator}, {name, "audio\r\na=fingerprint:sha-256 EE"}],
			  [x(description, [{xmlns, ?NS_RTP}, {media, audio}], [pcmu()]),
			   x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, abc}, {pwd, xyz}])])]))).

%% a line break in any other value (a payload name, an fmtp value, an
%% extmap uri) refuses the description
to_sdp_any_value_line_break_test() ->
    Why = {error, <<"a value carries a control character">>},
    ?assertEqual(Why, err(session([x('payload-type', [{id, 0}, {name, "PCMU/8000\r\na=fingerprint:sha-256 EE"}, {clockrate, 8000}])]))),
    ?assertEqual(Why, err(session([x('payload-type', [{id, 0}, {name, 'PCMU'}, {clockrate, 8000}],
				     [x(parameter, [{name, a}, {value, "1\na=x"}])])]))),
    ?assertEqual(Why, err(session([pcmu(), x('rtp-hdrext', [{xmlns, ?NS_RTP_HDREXT}, {id, 1}, {uri, "urn:x\r\na=x"}])]))),
    ?assertEqual(Why, err(session([pcmu(), x('rtp-hdrext', [{xmlns, ?NS_RTP_HDREXT}, {id, 1}, {uri, "urn:x\x7f"}])]))).

%% a data channel's candidate carrying a second fingerprint is dropped as well
to_sdp_datachannel_line_break_test() ->
    Inner = x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, abc}, {pwd, xyz}],
	      [fp(), x(candidate, [{foundation, 1}, {component, 1}, {protocol, udp}, {priority, 1},
				   {ip, "192.0.2.1"}, {port, 9}, {type, host}, {generation, ?EVIL}])]),
    S = sdp(x(jingle, [{xmlns, ?NS_JINGLE}],
	      [x(content, [{creator, initiator}, {name, 0}],
		 [mod_asip_jingle:wrap_transport(Inner, <<"5000">>, <<>>)])])),
    ?assertEqual([<<"a=fingerprint:sha-256 AA:BB">>], grep(S, <<"a=fingerprint:">>)).

%%% fmtp that is not a list of pairs, and values holding '='

from_sdp_fmtp_nameless_test() ->
    J = jingle(media("m=audio 9 UDP/TLS/RTP/SAVPF 111 63 101",
		     ["mid:audio", "rtpmap:111 opus/48000/2", "rtpmap:63 red/48000/2", "rtpmap:101 telephone-event/8000",
		      "fmtp:63 111/111", "fmtp:101 0-16"])),
    ?assertEqual([{<<"63">>, false, <<"111/111">>}, {<<"101">>, false, <<"0-16">>}],
		 [{a(Pt, id), has(P, name), a(P, value)}
		  || Pt <- kids(kid(J, [content, description]), 'payload-type'), P <- kids(Pt, parameter)]),
    S = sdp(J),
    ?assert(in("a=fmtp:63 111/111", S)),
    ?assert(in("a=fmtp:101 0-16", S)).

from_sdp_fmtp_value_with_equals_test() ->
    F = "packetization-mode=1;sprop-parameter-sets=Z0IAH5WoFAFuQA==,aM48gA==;level-asymmetry-allowed",
    J = jingle(media("m=video 9 UDP/TLS/RTP/SAVPF 102", ["mid:video", "rtpmap:102 H264/90000", ["fmtp:102 ", F]])),
    Ps = kids(kid(J, [content, description, 'payload-type']), parameter),
    ?assertEqual([{<<"packetization-mode">>, <<"1">>}, {<<"sprop-parameter-sets">>, <<"Z0IAH5WoFAFuQA==,aM48gA==">>},
		  {<<"level-asymmetry-allowed">>, <<>>}], [{a(P, name), a(P, value)} || P <- Ps]),
    ?assertNot(has(lists:last(Ps), value)),
    ?assert(in(["a=fmtp:102 ", F], sdp(J))).

to_sdp_fmtp_separator_in_value_test() ->
    ?assertEqual({error, <<"fmtp parameter value is not one word">>},
		 err(session([x('payload-type', [{id, 111}, {name, opus}, {clockrate, 48000}],
				[x(parameter, [{name, minptime}, {value, "10;useinbandfec=0"}]),
				 x(parameter, [{name, stereo}, {value, 1}])])]))).

%% the forms of fmtp the Tcl tests did not reach
to_sdp_fmtp_forms_test() ->
    Pt = fun(Params) -> session([x('payload-type', [{id, 101}, {name, 'telephone-event'}, {clockrate, 8000}], Params)]) end,
    ?assertEqual({error, <<"fmtp parameter missing name and value">>}, err(Pt([x(parameter, [])]))),
    ?assertEqual({error, <<"fmtp value is not one word">>}, err(Pt([x(parameter, [{value, "0-16 x"}])]))),
    ?assertEqual({error, <<"fmtp parameter name is not a token">>},
		 err(Pt([x(parameter, [{name, "a b"}, {value, 1}]), x(parameter, [{name, c}])]))),
    ?assert(in("a=fmtp:101 flag", sdp(Pt([x(parameter, [{name, flag}])])))).

%% the fmtp lines from_sdp skips or trims
from_sdp_fmtp_skipped_test() ->
    J = jingle(media("m=audio 9 UDP/TLS/RTP/SAVPF 1 2 3",
		     ["rtpmap:1 a/8000", "rtpmap:2 b/8000", "rtpmap:3 c/8000", "fmtp:1", "fmtp:2 ", "fmtp:3 ;; =x ; k = v ;f"])),
    [P1, P2, P3] = kids(kid(J, [content, description]), 'payload-type'),
    ?assertEqual({[], []}, {kids(P1, parameter), kids(P2, parameter)}),
    ?assertEqual([{<<"k">>, <<"v">>}, {<<"f">>, <<>>}], [{a(P, name), a(P, value)} || P <- kids(P3, parameter)]).

%%% XEP-0294 header extensions

from_sdp_extmap_test() ->
    Sdp = media("m=audio 9 UDP/TLS/RTP/SAVPF 111",
		["mid:audio", "rtpmap:111 opus/48000/2", "extmap:1 urn:ietf:params:rtp-hdrext:ssrc-audio-level vad=on",
		 "extmap:2/recvonly urn:example:gps", "extmap:3/sendonly urn:example:toffset flag",
		 "extmap:5/sendrecv urn:example:both", "extmap:x urn:bad", "extmap:6"]),
    Got = fun(Init) ->
		  [{a(E, id), a(E, uri), a(E, senders), [{a(P, name), a(P, value)} || P <- kids(E, parameter)]}
		   || E <- kids(kid(jingle(Sdp, #{initiator => Init}), [content, description]), 'rtp-hdrext')]
	  end,
    U = <<"urn:ietf:params:rtp-hdrext:ssrc-audio-level">>,
    ?assertEqual([{<<"1">>, U, <<>>, [{<<"vad">>, <<"on">>}]}, {<<"2">>, <<"urn:example:gps">>, <<"initiator">>, []},
		  {<<"3">>, <<"urn:example:toffset">>, <<"responder">>, [{<<"flag">>, <<>>}]},
		  {<<"5">>, <<"urn:example:both">>, <<>>, []}], Got(false)),
    ?assertEqual([{<<"1">>, U, <<>>, [{<<"vad">>, <<"on">>}]}, {<<"2">>, <<"urn:example:gps">>, <<"responder">>, []},
		  {<<"3">>, <<"urn:example:toffset">>, <<"initiator">>, [{<<"flag">>, <<>>}]},
		  {<<"5">>, <<"urn:example:both">>, <<>>, []}], Got(true)).

to_sdp_extmap_test() ->
    J = session([x('payload-type', [{id, 111}, {name, opus}, {clockrate, 48000}, {channels, 2}]),
		 x('rtp-hdrext', [{xmlns, ?NS_RTP_HDREXT}, {id, 1}, {uri, "urn:example:level"}],
		   [x(parameter, [{name, vad}, {value, on}]), x(parameter, [{name, flag}])]),
		 x('rtp-hdrext', [{xmlns, ?NS_RTP_HDREXT}, {id, 2}, {uri, "urn:example:gps"}, {senders, initiator}]),
		 x('rtp-hdrext', [{xmlns, ?NS_RTP_HDREXT}, {id, 3}, {uri, "urn:example:both"}, {senders, both}])]),
    ?assertEqual([<<"a=extmap:1 urn:example:level vad=on flag">>, <<"a=extmap:2/sendonly urn:example:gps">>,
		  <<"a=extmap:3 urn:example:both">>], grep(sdp(J, true), <<"a=extmap:">>)),
    ?assertEqual([<<"a=extmap:1 urn:example:level vad=on flag">>, <<"a=extmap:2/recvonly urn:example:gps">>,
		  <<"a=extmap:3 urn:example:both">>], grep(sdp(J, false), <<"a=extmap:">>)).

to_sdp_extmap_id_not_a_number_test() ->
    [?assertEqual({error, <<"rtp-hdrext id is not an extension id">>},
		  err(session([pcmu(), x('rtp-hdrext', [{xmlns, ?NS_RTP_HDREXT}, {id, Id}, {uri, "urn:x"}])])))
     || Id <- [x, 0, 256, "1/sendonly", 4352]],
    ?assertMatch({ok, _}, err(session([pcmu(), x('rtp-hdrext', [{id, 4096}, {uri, "urn:x"}])]))).

to_sdp_extmap_refusals_test() ->
    E = fun(Attrs, Kids) -> err(session([pcmu(), x('rtp-hdrext', Attrs, Kids)])) end,
    ?assertEqual({error, <<"rtp-hdrext missing id or uri">>}, E([{uri, "urn:x"}], [])),
    ?assertEqual({error, <<"rtp-hdrext missing id or uri">>}, E([{id, 1}], [])),
    ?assertEqual({error, <<"rtp-hdrext uri is not one word">>}, E([{id, 1}, {uri, "urn:x y"}], [])),
    ?assertEqual({error, <<"rtp-hdrext senders 'all' is not known">>}, E([{id, 1}, {uri, "urn:x"}, {senders, all}], [])),
    [?assertEqual({error, <<"rtp-hdrext parameter is not one word">>}, E([{id, 1}, {uri, "urn:x"}], [x(parameter, P)]))
     || P <- [[], [{name, "a b"}], [{name, "a=b"}], [{name, a}, {value, "1 2"}]]].

from_sdp_extmap_allow_mixed_session_level_test() ->
    J = jingle(<<"v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\na=extmap-allow-mixed\r\na=group:BUNDLE a v\r\n"
		 "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:a\r\n"
		 "a=ice-pwd:b\r\na=mid:a\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:96 VP8/90000\r\n"
		 "a=ice-ufrag:a\r\na=ice-pwd:b\r\na=mid:v\r\n">>),
    ?assertEqual([[?NS_RTP_HDREXT], [?NS_RTP_HDREXT]],
		 [[a(M, xmlns) || M <- kids(kid(C, [description]), 'extmap-allow-mixed')] || C <- kids(J, content)]).

roundtrip_extmap_test() ->
    Sdp = media("m=audio 9 UDP/TLS/RTP/SAVPF 111",
		["mid:audio", "rtpmap:111 opus/48000/2", "extmap-allow-mixed", "extmap:1 urn:ietf:params:rtp-hdrext:sdes:mid",
		 "extmap:4/recvonly urn:example:x a=1 b"]),
    ?assertEqual([<<"a=extmap:1 urn:ietf:params:rtp-hdrext:sdes:mid">>, <<"a=extmap:4/recvonly urn:example:x a=1 b">>,
		  <<"a=extmap-allow-mixed">>], grep(sdp(jingle(Sdp, #{initiator => false}), false), <<"a=extmap">>)).

%%% XEP-0339 sources

from_sdp_source_parameters_namespace_test() ->
    D = kid(jingle(media("m=video 9 UDP/TLS/RTP/SAVPF 96",
			 ["mid:video", "rtpmap:96 VP8/90000", "ssrc-group:FID 1111 2222", "ssrc-group:FID 1111 x",
			  "ssrc-group:FID", "ssrc:1111 cname:alice", "ssrc:4294967296 cname:bob", "ssrc:-1 cname:eve",
			  "ssrc:2222 cname:alice", "ssrc:2222 :x", "ssrc:2222 flag:", "ssrc:2222 bare", "ssrc:3333"])),
	    [content, description]),
    Srcs = kids(D, source),
    ?assertEqual([<<"1111">>, <<"2222">>], [a(S, ssrc) || S <- Srcs]),
    %% the parameters inherit the ssma namespace of their source
    ?assertEqual({?NS_RTP_SSMA, [false]}, {a(hd(Srcs), xmlns), [has(P, xmlns) || P <- kids(hd(Srcs), parameter)]}),
    ?assertEqual([{<<"cname">>, <<"alice">>}, {<<"flag">>, <<>>}, {<<"bare">>, <<>>}],
		 [{a(P, name), a(P, value)} || P <- kids(lists:last(Srcs), parameter)]),
    ?assertEqual([false, false], [has(P, value) || P <- tl(kids(lists:last(Srcs), parameter))]),
    [G] = kids(D, 'ssrc-group'),
    ?assertEqual({?NS_RTP_SSMA, [<<"1111">>, <<"2222">>]}, {a(G, xmlns), [a(S, ssrc) || S <- kids(G, source)]}).

to_sdp_ssrc_not_a_number_test() ->
    Vp8 = x('payload-type', [{id, 96}, {name, 'VP8'}, {clockrate, 90000}]),
    E = fun(El) -> err(session([Vp8, El])) end,
    ?assertEqual({error, <<"source ssrc is not an ssrc">>},
		 E(x(source, [{xmlns, ?NS_RTP_SSMA}, {ssrc, "12x"}], [x(parameter, [{name, cname}, {value, a}])]))),
    ?assertEqual({error, <<"source ssrc is not an ssrc">>},
		 E(x(source, [{xmlns, ?NS_RTP_SSMA}, {ssrc, 4294967296}], [x(parameter, [{name, cname}, {value, a}])]))),
    ?assertEqual({error, <<"ssrc-group source is not an ssrc">>},
		 E(x('ssrc-group', [{xmlns, ?NS_RTP_SSMA}, {semantics, 'FID'}], [x(source, [{ssrc, 1}]), x(source, [{ssrc, "2 3"}])]))),
    ?assertEqual({error, <<"source parameter name is not a token">>},
		 E(x(source, [{xmlns, ?NS_RTP_SSMA}, {ssrc, 1}], [x(parameter, [{name, "cname x"}, {value, a}])]))),
    ?assertEqual({error, <<"ssrc-group semantics is not a token">>},
		 E(x('ssrc-group', [{xmlns, ?NS_RTP_SSMA}, {semantics, "F D"}], [x(source, [{ssrc, 1}])]))).

%%% XEP-0338 groups

two_contents(Groups) ->
    x(jingle, [{xmlns, ?NS_JINGLE}],
      Groups ++ [x(content, [{creator, initiator}, {name, Name}],
		   [x(description, [{xmlns, ?NS_RTP}, {media, Media}], [x('payload-type', [{id, 96}, {name, 'X'}, {clockrate, 90000}])])]
		   ++ [x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, abc}, {pwd, xyz}]) || Name == a])
		 || {Name, Media} <- [{a, audio}, {v, video}]]).

group(Sem, Names) -> x(group, [{xmlns, ?NS_GROUPING}, {semantics, Sem}], [x(content, [{name, N}]) || N <- Names]).

%% every group goes out, less the contents skipped for want of a
%% transport, and one left empty is dropped; a group grants rtcp-mux
to_sdp_every_group_pruned_test() ->
    S = sdp(two_contents([group('BUNDLE', [a, v]), group('LS', [a, a]), group('FID', [v])])),
    ?assertEqual([<<"a=group:BUNDLE a">>, <<"a=group:LS a">>], grep(S, <<"a=group:">>)),
    ?assertEqual([<<"a=rtcp-mux">>], grep(S, <<"a=rtcp-mux">>)).

to_sdp_group_names_unknown_content_test() ->
    ?assertEqual([<<"a=group:BUNDLE a">>], grep(sdp(two_contents([group('BUNDLE', [a, zz])])), <<"a=group:">>)),
    ?assertEqual({error, <<"group semantics is not a token">>}, err(two_contents([group("B U", [a])]))),
    %% a group of another namespace is none
    S = sdp(two_contents([x(group, [{semantics, 'BUNDLE'}], [x(content, [{name, a}])])])),
    ?assertEqual({[], []}, {grep(S, <<"a=group:">>), grep(S, <<"a=rtcp-mux">>)}).

from_sdp_every_group_test() ->
    J = jingle(<<"v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\na=group:BUNDLE a v\r\na=group:LS a ghost a\r\na=group:FID ghost\r\n"
		 "a=group:EMPTY\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\n"
		 "a=ice-ufrag:a\r\na=ice-pwd:b\r\na=mid:a\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\n"
		 "a=rtpmap:96 VP8/90000\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\na=mid:v\r\n">>),
    ?assertEqual([{<<"BUNDLE">>, [<<"a">>, <<"v">>]}, {<<"LS">>, [<<"a">>]}],
		 [{a(G, semantics), [a(C, name) || C <- kids(G, content)]} || G <- kids(J, group)]).

%%% XEP-0320 fingerprints

from_sdp_fingerprint_without_setup_test() ->
    Fp = kid(jingle(<<"v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\n"
		      "a=rtpmap:111 opus/48000/2\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\na=fingerprint:sha-256 AA:BB\r\na=mid:audio\r\n">>),
	     [content, transport, fingerprint]),
    ?assertEqual({<<"sha-256">>, <<"AA:BB">>, false}, {a(Fp, hash), text(Fp), has(Fp, setup)}).

%% the session's fingerprint and setup when the m-section has none; one
%% that is a single word is no fingerprint
from_sdp_session_fingerprint_test() ->
    Base = <<"m=audio 9 UDP/TLS/RTP/SAVPF 0\r\na=rtpmap:0 PCMU/8000\r\na=mid:audio\r\n">>,
    Fp = kid(jingle(<<"v=0\r\na=fingerprint:sha-256 AA:BB\r\na=setup:passive\r\n", Base/binary>>), [content, transport, fingerprint]),
    ?assertEqual({<<"sha-256">>, <<"passive">>, <<"AA:BB">>}, {a(Fp, hash), a(Fp, setup), text(Fp)}),
    ?assertEqual([], kids(kid(jingle(<<"v=0\r\na=fingerprint:sha-256\r\n", Base/binary>>), [content, transport]), fingerprint)),
    T = kid(jingle(Base), [content, transport]),
    ?assertEqual({[{<<"xmlns">>, ?NS_ICE_UDP}], []}, {T#xmlel.attrs, T#xmlel.children}).

%%% XEP-0167 ptime, maxptime and bandwidth

from_sdp_ptime_and_bandwidth_test() ->
    D = kid(jingle(<<"v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nb=AS:1\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111 0\r\nc=IN IP4 0.0.0.0\r\n"
		     "b=AS:64\r\nb=X:y\r\na=rtpmap:111 opus/48000/2\r\na=rtpmap:0 PCMU/8000\r\na=ptime:20\r\na=maxptime:120\r\n"
		     "a=ice-ufrag:a\r\na=ice-pwd:b\r\na=mid:audio\r\n">>), [content, description]),
    ?assertEqual([{<<"20">>, <<"120">>}, {<<"20">>, <<"120">>}], [{a(P, ptime), a(P, maxptime)} || P <- kids(D, 'payload-type')]),
    ?assertEqual([{<<"AS">>, <<"64">>}], [{a(B, type), text(B)} || B <- kids(D, bandwidth)]),
    D0 = kid(jingle(media("m=audio 9 X 0", ["rtpmap:0 PCMU/8000", "ptime:0", "maxptime:x"])), [content, description, 'payload-type']),
    ?assertEqual({false, false}, {has(D0, ptime), has(D0, maxptime)}).

to_sdp_ptime_and_bandwidth_test() ->
    Ls = lines(sdp(session([x('payload-type', [{id, 111}, {name, opus}, {clockrate, 48000}, {channels, 2}, {ptime, 20}, {maxptime, 60}]),
			    x('payload-type', [{id, 0}, {name, 'PCMU'}, {clockrate, 8000}, {ptime, 30}, {maxptime, 40}]),
			    x(bandwidth, [{type, 'AS'}, {body, " 64 "}])]))),
    ?assertEqual([<<"b=AS:64">>, <<"a=ptime:20">>, <<"a=maxptime:60">>],
		 [L || L <- Ls, re:run(L, "^(b=|a=ptime|a=maxptime)") /= nomatch]),
    {Before, [_ | _]} = lists:splitwith(fun(L) -> L /= <<"b=AS:64">> end, Ls),
    ?assertMatch(<<"c=", _/binary>>, lists:last(Before)).

to_sdp_ptime_and_bandwidth_grammar_test() ->
    ?assertEqual({error, <<"payload-type 0 ptime is not a duration">>},
		 err(session([x('payload-type', [{id, 0}, {name, 'PCMU'}, {clockrate, 8000}, {ptime, "2x"}])]))),
    ?assertEqual({error, <<"payload-type 0 maxptime is not a duration">>},
		 err(session([x('payload-type', [{id, 0}, {name, 'PCMU'}, {clockrate, 8000}, {maxptime, 0}])]))),
    ?assertEqual({error, <<"bandwidth is not a number">>}, err(session([pcmu(), x(bandwidth, [{type, 'AS'}, {body, "64 1"}])]))),
    ?assertEqual({error, <<"bandwidth type is not a token">>}, err(session([pcmu(), x(bandwidth, [{type, "A S"}, {body, 64}])]))).

%% a payload-type's own refusals the Tcl tests did not reach
to_sdp_payload_type_refusals_test() ->
    ?assertEqual({error, <<"payload-type missing id">>}, err(session([x('payload-type', [{name, x}])]))),
    ?assertEqual({error, <<"payload-type id is not a number">>}, err(session([x('payload-type', [{id, "-1"}, {name, x}])]))),
    ?assertEqual({error, <<"payload-type missing name">>}, err(session([x('payload-type', [{id, 0}])]))),
    ?assertEqual({error, <<"rtcp-fb missing type">>},
		 err(session([x('payload-type', [{id, 0}, {name, 'PCMU'}], [x('rtcp-fb', [{subtype, pli}])])]))),
    %% no clockrate, one channel: as they are
    S = sdp(session([x('payload-type', [{id, 0}, {name, 'PCMU'}, {channels, 1}])])),
    ?assert(in("a=rtpmap:0 PCMU/", S)).

%%% XEP-0293 trr-int, both ways

trr_int_both_ways_test() ->
    J = jingle(media("m=video 9 UDP/TLS/RTP/SAVPF 96",
		     ["mid:video", "rtpmap:96 VP8/90000", "rtcp-fb:96 trr-int 100", "rtcp-fb:* trr-int 250", "rtcp-fb:96 nack",
		      "rtcp-fb:96 trr-int", "rtcp-fb:96"])),
    D = kid(J, [content, description]),
    Pt = kid(D, ['payload-type']),
    ?assertEqual({?NS_RTP_FEEDBACK, <<"250">>}, {a(kid(D, ['rtcp-fb-trr-int']), xmlns), a(kid(D, ['rtcp-fb-trr-int']), value)}),
    ?assertEqual(<<"100">>, a(kid(Pt, ['rtcp-fb-trr-int']), value)),
    ?assertEqual([<<"nack">>, <<"trr-int">>], [a(F, type) || F <- kids(Pt, 'rtcp-fb')]),
    ?assertEqual([<<"a=rtcp-fb:96 nack">>, <<"a=rtcp-fb:96 trr-int">>, <<"a=rtcp-fb:96 trr-int 100">>,
		  <<"a=rtcp-fb:* trr-int 250">>], grep(sdp(J), <<"a=rtcp-fb:">>)).

%%% Transports

%% the ICE options a transport names, known ones only, trickle when none
ice_options_test() ->
    Opt = fun(N) -> x(N, [{xmlns, ?NS_ICE_OPTION}]) end,
    T = fun(Kids) ->
		x(jingle, [{xmlns, ?NS_JINGLE}],
		  [x(content, [{creator, initiator}, {name, audio}],
		     [x(description, [{xmlns, ?NS_RTP}, {media, audio}], [pcmu()]),
		      x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, a}, {pwd, b}], Kids)])])
	end,
    ?assertEqual([<<"a=ice-options:renomination trickle">>],
		 grep(sdp(T([Opt(renomination), Opt(unknown), Opt(trickle), x(renomination, [])])), <<"a=ice-options">>)),
    ?assertEqual([<<"a=ice-options:trickle">>], grep(sdp(T([Opt(other)])), <<"a=ice-options">>)),
    Back = jingle(media("m=audio 9 X 0", ["rtpmap:0 PCMU/8000", "ice-options:renomination other trickle"])),
    ?assertEqual([{<<"renomination">>, ?NS_ICE_OPTION}, {<<"trickle">>, ?NS_ICE_OPTION}],
		 [{N, a(E, xmlns)} || #xmlel{name = N} = E <- (kid(Back, [content, transport]))#xmlel.children,
				      N /= <<"fingerprint">>]).

%% contents without both halves are skipped, a description of another
%% namespace is none, and a content of whatever namespace is one
to_sdp_skipped_contents_test() ->
    Good = x(content, [{creator, initiator}, {name, b}],
	     [x(description, [{xmlns, ?NS_RTP}, {media, audio}], [pcmu()]),
	      x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, a}, {pwd, b}])]),
    S = sdp(x(jingle, [{xmlns, ?NS_JINGLE}],
	      [x(content, [{name, a}], [x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, a}, {pwd, b}])]),
	       x(content, [{name, c}], [x(description, [{xmlns, <<"urn:other">>}], [pcmu()]),
					x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, a}, {pwd, b}])]),
	       x(other, []), Good])),
    ?assertEqual([<<"a=mid:b">>], grep(S, <<"a=mid:">>)).

%%% The data channel

datachannel_test() ->
    Sdp = <<"v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\na=group:BUNDLE 1\r\nm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n"
	    "c=IN IP4 0.0.0.0\r\na=ice-ufrag:abc\r\na=ice-pwd:xyz\r\na=fingerprint:sha-256 AA:BB\r\na=setup:actpass\r\n"
	    "a=mid:1\r\na=sctp-port:5000\r\na=max-message-size:262144\r\n"
	    "a=candidate:1 1 udp 1 192.0.2.1 9 typ host generation 0\r\n">>,
    J = jingle(Sdp),
    C = kid(J, [content]),
    W = kid(C, [transport]),
    ?assertEqual([<<"1">>, ?NS_DC, <<"5000">>, <<"262144">>, false],
		 [a(C, name), a(W, xmlns), a(W, 'sctp-port'), a(W, 'max-message-size'), has(C, senders)]),
    T = kid(W, [transport]),
    ?assertEqual(T, mod_asip_jingle:unwrap_transport(W)),
    ?assertEqual(T, mod_asip_jingle:unwrap_transport(T)),
    Out = sdp(J),
    ?assertEqual([<<"m=application 9 UDP/DTLS/SCTP webrtc-datachannel">>, <<"c=IN IP4 0.0.0.0">>, <<"a=ice-ufrag:abc">>,
		  <<"a=ice-pwd:xyz">>, <<"a=ice-options:trickle">>, <<"a=fingerprint:sha-256 AA:BB">>, <<"a=setup:actpass">>,
		  <<"a=mid:1">>, <<"a=sctp-port:5000">>, <<"a=max-message-size:262144">>,
		  <<"a=candidate:1 1 udp 1 192.0.2.1 9 typ host generation 0">>],
		 lists:dropwhile(fun(L) -> binary:match(L, <<"m=">>) == nomatch end, lines(Out))),
    ?assertEqual(Out, sdp(jingle(Out))),
    %% no ports given: the default SCTP port and no size; a wrapper without
    %% an ice-udp transport refused
    Bare = x(jingle, [{xmlns, ?NS_JINGLE}],
	     [x(content, [{name, d}], [mod_asip_jingle:wrap_transport(x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, a}, {pwd, b}]))])]),
    ?assertEqual({[<<"a=sctp-port:5000">>], []}, {grep(sdp(Bare), <<"a=sctp-port">>), grep(sdp(Bare), <<"a=max-message-size">>)}),
    Odd = x(jingle, [{xmlns, ?NS_JINGLE}],
	    [x(content, [{name, d}], [mod_asip_jingle:wrap_transport(x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, a}, {pwd, b}]),
								      <<"x">>, <<"y">>)])]),
    ?assertEqual({[<<"a=sctp-port:5000">>], []}, {grep(sdp(Odd), <<"a=sctp-port">>), grep(sdp(Odd), <<"a=max-message-size">>)}),
    Empty = x(jingle, [{xmlns, ?NS_JINGLE}], [x(content, [{name, d}], [x(transport, [{xmlns, ?NS_DC}])])]),
    ?assertEqual({error, <<"webrtc-datachannel transport carries no ice-udp transport">>}, err(Empty)),
    ?assertEqual(none, mod_asip_jingle:unwrap_transport(x(transport, [{xmlns, ?NS_DC}]))),
    ?assertEqual(none, mod_asip_jingle:unwrap_transport(x(transport, [{xmlns, <<"urn:other">>}]))).

%%% without_candidates

without_candidates_test() ->
    Cand = x(candidate, [{foundation, 1}]),
    Inner = x(transport, [{xmlns, ?NS_ICE_UDP}], [Cand]),
    J = x(jingle, [{xmlns, ?NS_JINGLE}],
	  [group('BUNDLE', [a]), {xmlcdata, <<" ">>},
	   x(content, [{name, a}],
	     [x(description, [{xmlns, ?NS_RTP}], [Cand]),
	      x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, u}], [fp(), Cand, {xmlcdata, <<" ">>}]),
	      x(transport, [{xmlns, ?NS_DC}], [Inner]),
	      x(transport, [], [Cand])])]),
    ?assertEqual(x(jingle, [{xmlns, ?NS_JINGLE}],
		   [group('BUNDLE', [a]), {xmlcdata, <<" ">>},
		    x(content, [{name, a}],
		      [x(description, [{xmlns, ?NS_RTP}], [Cand]),
		       x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, u}], [fp(), {xmlcdata, <<" ">>}]),
		       x(transport, [{xmlns, ?NS_DC}], [Inner]),
		       x(transport, [], [Cand])])]),
		 mod_asip_jingle:without_candidates(J)),
    %% a transport inheriting the ice-udp namespace is one
    K = x(jingle, [{xmlns, ?NS_ICE_UDP}], [x(content, [], [x(transport, [], [Cand])])]),
    ?assertEqual(x(jingle, [{xmlns, ?NS_ICE_UDP}], [x(content, [], [x(transport, [])])]), mod_asip_jingle:without_candidates(K)).

%%% Options and round trips

options_test() ->
    Sdp = media("m=audio 9 X 0", ["rtpmap:0 PCMU/8000", "sendonly"]),
    ?assertEqual(jingle(Sdp, [{creator, <<"responder">>}, {initiator, false}]),
		 jingle(Sdp, #{creator => responder, initiator => false})),
    ?assertEqual(<<"responder">>, a(kid(jingle(Sdp, #{creator => responder}), [content]), creator)),
    {ok, S} = mod_asip_sdp:parse(Sdp),
    ?assertEqual(jingle(Sdp), jingle(S, [])).

%% rtpmap lines from_sdp takes and those it skips; channels compared with 1
%% as Tcl's expr does
from_sdp_rtpmap_test() ->
    D = kid(jingle(media("m=audio 9 X 1 2 3 4 5 6",
			 ["rtpmap:1", "rtpmap:2 x", "rtpmap:3 a/8000/01", "rtpmap:4 b/8000/1.0", "rtpmap:5 c/8000/stereo",
			  "rtpmap:6 d/8000/"])), [content, description]),
    ?assertEqual([{<<"3">>, false, <<>>}, {<<"4">>, false, <<>>}, {<<"5">>, true, <<"stereo">>}, {<<"6">>, true, <<>>}],
		 [{a(P, id), has(P, channels), a(P, channels)} || P <- kids(D, 'payload-type')]).

%% from_sdp(to_sdp(J)) == J and to_sdp(from_sdp(S)) == S for what each
%% writes, over every fixture, either side the author
roundtrip_exact_test() ->
    [begin
	 S1 = sdp(jingle(fixture(F), #{initiator => Init}), Init),
	 J1 = jingle(S1, #{initiator => Init}),
	 ?assertEqual(S1, sdp(J1, Init)),
	 ?assertEqual(J1, jingle(sdp(J1, Init), #{initiator => Init}))
     end || F <- ["chrome-offer.sdp", "freeswitch-1.11-answer.sdp", "freeswitch-1.11-offer.sdp",
		  "freeswitch-answer.sdp", "freeswitch-offer.sdp"],
	    Init <- [true, false]],
    %% a session written by hand as from_sdp writes one, candidates in
    J = x(jingle, [{xmlns, ?NS_JINGLE}],
	  [group('BUNDLE', [audio]),
	   x(content, [{creator, initiator}, {name, audio}, {senders, initiator}],
	     [x(description, [{xmlns, ?NS_RTP}, {media, audio}],
		[x(bandwidth, [{type, 'AS'}, {body, 64}]),
		 x('rtcp-fb', [{xmlns, ?NS_RTP_FEEDBACK}, {type, 'goog-remb'}]),
		 x('payload-type', [{id, 111}, {name, opus}, {clockrate, 48000}, {channels, 2}, {ptime, 20}],
		   [x(parameter, [{name, minptime}, {value, 10}]), x(parameter, [{name, useinbandfec}, {value, 1}]),
		    x('rtcp-fb', [{xmlns, ?NS_RTP_FEEDBACK}, {type, 'transport-cc'}])]),
		 x('payload-type', [{id, 101}, {name, 'telephone-event'}, {clockrate, 8000}, {ptime, 20}],
		   [x(parameter, [{value, "0-16"}])]),
		 x('rtp-hdrext', [{xmlns, ?NS_RTP_HDREXT}, {id, 1}, {uri, "urn:ietf:params:rtp-hdrext:ssrc-audio-level"}]),
		 x('extmap-allow-mixed', [{xmlns, ?NS_RTP_HDREXT}]),
		 x(source, [{xmlns, ?NS_RTP_SSMA}, {ssrc, 1}], [x(parameter, [{name, cname}, {value, c}])]),
		 x('rtcp-mux', [])]),
	      x(transport, [{xmlns, ?NS_ICE_UDP}, {ufrag, u}, {pwd, p}],
		[fp(), x(trickle, [{xmlns, ?NS_ICE_OPTION}]),
		 x(candidate, [{foundation, 1}, {component, 1}, {protocol, udp}, {priority, 1}, {ip, "192.0.2.1"},
			       {port, 9}, {id, cand1}, {type, srflx}, {'rel-addr', "10.0.0.1"}, {'rel-port', 9},
			       {generation, 0}, {network, 0}]),
		 x(candidate, [{foundation, 2}, {component, 1}, {protocol, udp}, {priority, 2}, {ip, "192.0.2.2"},
			       {port, 9}, {id, cand2}, {type, host}, {generation, 1}, {network, 0}])])])]),
    ?assertEqual(J, jingle(sdp(J, false), #{initiator => false})).
