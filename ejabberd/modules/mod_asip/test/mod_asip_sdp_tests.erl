%%% mod_asip_sdp's tests: tackysip's tests/unit/test_sdp.tcl ported (a
%%% browser's offer as a device's Jingle reaches the gateway, through
%%% mod_asip_jingle, and the PBX's descriptions, FreeSWITCH 1.11.3's real
%%% ones among them), and the parser, the writer and the size caps the Tcl
%%% did not have.
-module(mod_asip_sdp_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("fast_xml/include/fxml.hrl").

-define(CANDS, [<<"842163049 1 udp 1677729535 203.0.113.5 50000 typ srflx raddr 10.0.0.2 rport 50000 generation 0">>,
		<<"1467250027 1 udp 2122260223 10.0.0.2 50000 typ host generation 0">>,
		<<"1 1 udp 2122194687 7f3c9b2e-1d.local 50001 typ host generation 0">>]).

%%% Helpers

fixture(Name) ->
    Dir = filename:join(filename:dirname(code:which(?MODULE)), "asip-fixtures"),
    {ok, B} = file:read_file(filename:join(Dir, Name)),
    B.

p(Bin) ->
    {ok, S} = mod_asip_sdp:parse(Bin),
    S.

lines(#{} = Sdp) -> lines(mod_asip_sdp:encode(Sdp));
lines(Bin) -> [L || L <- binary:split(Bin, [<<"\r\n">>, <<"\n">>], [global]), L /= <<>>].

%% The lines starting with PREFIX.
grep(Sdp, Prefix) ->
    N = byte_size(Prefix),
    [L || <<P:N/binary, _/binary>> = L <- lines(Sdp), P == Prefix].

has(Sdp, Part) -> [L || L <- lines(Sdp), binary:match(L, Part) /= nomatch].

%% What the gateway converts a device's session-initiate to: the browser's
%% offer as Jingle (no candidates yet), back to SDP.
device_offer() ->
    {ok, J} = mod_asip_jingle:from_sdp(fixture("chrome-offer.sdp"), #{initiator => true}),
    {ok, S} = mod_asip_jingle:to_sdp(J, #{initiator => true}),
    p(S).

with(Sdp, Cands) ->
    {ok, S} = mod_asip_sdp:with_candidates(Sdp, Cands),
    S.

nth(N, L) -> lists:nth(N, L).

%%% Candidates in

with_1_test() ->
    S = with(device_offer(), ?CANDS),
    ?assertEqual([<<"m=audio 50000 UDP/TLS/RTP/SAVPF 111 63 9 0 8 13 110 126">>], grep(S, <<"m=audio">>)),
    ?assertEqual([<<"c=IN IP4 203.0.113.5">>], grep(S, <<"c=">>)),
    ?assertEqual([<<"a=rtcp:50000 IN IP4 203.0.113.5">>], grep(S, <<"a=rtcp:">>)),
    ?assertEqual([<<"a=candidate:", (nth(1, ?CANDS))/binary>>, <<"a=candidate:", (nth(2, ?CANDS))/binary>>],
		 grep(S, <<"a=candidate:">>)),
    ?assertEqual([<<"a=end-of-candidates">>], grep(S, <<"a=end-of-candidates">>)),
    ?assertEqual([], has(S, <<"trickle">>)),
    E = mod_asip_sdp:encode(S),
    ?assertEqual(<<"\r\n">>, binary:part(E, byte_size(E) - 2, 2)),
    ?assertEqual(<<"a=end-of-candidates">>, lists:last(lines(S))).

with_2_test() ->
    S = with(device_offer(), ?CANDS),
    ?assertEqual([<<"a=ice-ufrag:Cm7q">>], grep(S, <<"a=ice-ufrag:">>)),
    ?assertEqual([<<"a=fingerprint:sha-256 4C:0E:7B:5A:41:6E:2F:E1:73:7F:CD:EA:4B:71:20:04:51:9F:4F:F1:12:C3:4B:2F:2B:50:A2:B0:9D:C1:94:86">>],
		 grep(S, <<"a=fingerprint:">>)),
    ?assertEqual([<<"a=setup:actpass">>], grep(S, <<"a=setup:">>)),
    ?assertEqual([<<"a=mid:0">>], grep(S, <<"a=mid:">>)),
    ?assertEqual([<<"a=rtpmap:111 opus/48000/2">>], grep(S, <<"a=rtpmap:111">>)),
    ?assertEqual([<<"a=rtcp-mux">>], grep(S, <<"a=rtcp-mux">>)).

%% host alone; an mDNS name is never the default; with no usable candidate
%% an ICE offer is refused (tackysip wrote it out with 9 and 0.0.0.0 and
%% refused it later, lacksCandidates), one without ICE keeps 9 and 0.0.0.0
with_3_test() ->
    A = with(device_offer(), lists:sublist(?CANDS, 2, 2)),
    ?assertEqual([<<"c=IN IP4 10.0.0.2">>], grep(A, <<"c=">>)),
    ?assertEqual({error, no_usable_candidate}, mod_asip_sdp:with_candidates(device_offer(), [nth(3, ?CANDS)])),
    ?assertEqual({error, no_usable_candidate}, mod_asip_sdp:with_candidates(device_offer(), [])),
    C = with(p(<<"v=0\r\nm=audio 9 RTP/AVP 0\r\nc=IN IP4 0.0.0.0\r\n">>), []),
    ?assertEqual([<<"v=0">>, <<"m=audio 9 RTP/AVP 0">>, <<"c=IN IP4 0.0.0.0">>, <<"a=end-of-candidates">>], lines(C)).

with_4_test() ->
    A = with(device_offer(), [<<"9 1 udp 1 2001:db8::5 40000 typ host generation 0">>]),
    B = with(device_offer(), [<<"8 2 udp 1 192.0.2.9 1 typ host">>,
			      <<"7 1 udp 1 198.51.100.1 3478 typ relay raddr 0.0.0.0 rport 0">>]),
    D = with(device_offer(), [nth(2, ?CANDS), nth(2, ?CANDS)]),
    ?assertEqual([<<"c=IN IP6 2001:db8::5">>], grep(A, <<"c=">>)),
    ?assertEqual([<<"a=rtcp:40000 IN IP6 2001:db8::5">>], grep(A, <<"a=rtcp:">>)),
    ?assertEqual([<<"c=IN IP4 198.51.100.1">>], grep(B, <<"c=">>)),
    ?assertEqual(1, length(grep(D, <<"a=candidate:">>))).

%% old candidates go; another ICE option stays; a missing c= is added; the
%% other m-sections untouched
with_5_test() ->
    S = p(<<"v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\na=ice-options:trickle renomination\r\n"
	    "m=audio 9 UDP/TLS/RTP/SAVPF 0\r\na=ice-options:trickle\r\na=candidate:1 1 udp 1 192.0.2.1 9 typ host\r\n"
	    "a=end-of-candidates\r\nm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\na=ice-options:trickle\r\n">>),
    ?assertEqual([<<"v=0">>, <<"o=- 1 1 IN IP4 0.0.0.0">>, <<"s=-">>, <<"t=0 0">>, <<"a=ice-options:renomination">>,
		  <<"m=audio 50000 UDP/TLS/RTP/SAVPF 0">>, <<"c=IN IP4 10.0.0.2">>,
		  <<"a=candidate:1467250027 1 udp 2122260223 10.0.0.2 50000 typ host generation 0">>,
		  <<"a=end-of-candidates">>, <<"m=application 9 UDP/DTLS/SCTP webrtc-datachannel">>,
		  <<"a=ice-options:trickle">>],
		 lines(with(S, [nth(2, ?CANDS)]))).

%% candidates at loopback, multicast, unspecified, broadcast, link-local or
%% a name are dropped, never the default
with_6_test() ->
    Bad = [<<"1 1 udp 2122260223 ", Ip/binary, " 5060 typ host generation 0">>
	   || Ip <- [<<"127.0.0.1">>, <<"224.0.0.1">>, <<"0.0.0.0">>, <<"255.255.255.255">>,
		     <<"169.254.1.1">>, <<"::1">>, <<"::">>, <<"ff02::1">>, <<"fe80::1">>,
		     <<"::ffff:127.0.0.1">>, <<"pbx.internal">>, <<"10.0.0.256">>]],
    S = with(device_offer(), Bad ++ [<<"2 1 udp 1 192.0.2.7 40000 typ host generation 0">>]),
    ?assertEqual([<<"c=IN IP4 192.0.2.7">>], grep(S, <<"c=">>)),
    ?assertEqual([<<"m=audio 40000 UDP/TLS/RTP/SAVPF 111 63 9 0 8 13 110 126">>], grep(S, <<"m=audio">>)),
    ?assertEqual([<<"a=candidate:2 1 udp 1 192.0.2.7 40000 typ host generation 0">>], grep(S, <<"a=candidate:">>)),
    ?assertEqual({error, no_usable_candidate}, mod_asip_sdp:with_candidates(device_offer(), Bad)),
    ?assertNot(mod_asip_sdp:lacks_candidates(S)).

%% no more than 32, and none with a control character in it
with_cap_test() ->
    Cands = [<<"1 1 udp 1 192.0.2.", (integer_to_binary(I))/binary, " 9 typ host">> || I <- lists:seq(1, 40)],
    S = with(device_offer(), [<<"9 1 udp 1 192.0.2.99 9 typ host generation 0\r">> | Cands]),
    Got = grep(S, <<"a=candidate:">>),
    ?assertEqual(32, length(Got)),
    ?assertEqual(<<"a=candidate:1 1 udp 1 192.0.2.1 9 typ host">>, hd(Got)),
    ?assertEqual(S, p(mod_asip_sdp:encode(S))).

%% the first audio m-section takes them, whatever stands before it; with
%% none, the description goes as it is
with_first_audio_test() ->
    S = with(p(<<"v=0\r\nm=video 9 X 96\r\nc=IN IP4 0.0.0.0\r\nm=audio 9 X 0\r\nm=audio 9 X 8\r\n">>), [nth(2, ?CANDS)]),
    ?assertEqual([<<"v=0">>, <<"m=video 9 X 96">>, <<"c=IN IP4 0.0.0.0">>, <<"m=audio 50000 X 0">>,
		  <<"c=IN IP4 10.0.0.2">>, <<"a=candidate:", (nth(2, ?CANDS))/binary>>, <<"a=end-of-candidates">>,
		  <<"m=audio 9 X 8">>], lines(S)),
    V = p(<<"v=0\r\nm=video 9 X 96\r\n">>),
    ?assertEqual(V, with(V, [nth(2, ?CANDS)])).

unusable_1_test() ->
    ?assertEqual([ok, ok, ok, ok, {error, <<"loopback">>}, {error, <<"unspecified">>},
		  {error, <<"multicast">>}, {error, <<"reserved or broadcast">>}, {error, <<"link-local">>},
		  {error, <<"loopback">>}, {error, <<"unspecified">>}, {error, <<"multicast">>},
		  {error, <<"link-local">>}, {error, <<"multicast">>}, {error, <<"not an IP address">>},
		  {error, <<"not an IP address">>}],
		 [mod_asip_sdp:usable_candidate(<<"1 1 udp 1 ", Ip/binary, " 9 typ host">>)
		  || Ip <- [<<"10.0.0.2">>, <<"192.168.1.5">>, <<"203.0.113.5">>, <<"2001:db8::5">>,
			    <<"127.0.0.2">>, <<"0.1.2.3">>, <<"239.255.255.250">>, <<"240.0.0.1">>,
			    <<"169.254.9.9">>, <<"::1">>, <<"::">>, <<"ff05::2">>, <<"febf::1">>,
			    <<"::ffff:224.0.0.1">>, <<"x.local">>, <<"1.2.3">>]]).

unusable_2_test() ->
    ?assertEqual({error, <<"malformed">>}, mod_asip_sdp:usable_candidate(<<"1 1 udp 1 10.0.0.2 9">>)),
    ?assertEqual({error, <<"malformed">>}, mod_asip_sdp:usable_candidate(<<"1 1 udp 1 10.0.0.2 9 host x">>)),
    ?assertEqual(ok, mod_asip_sdp:usable_address(<<"[2001:db8::1]">>)).

%% Not at the gateway's own address nor the PBX's (D11): a device would
%% aim the PBX's checks at them; the operator's private network is fine.
own_addresses_test() ->
    C = fun(Ip) -> <<"1 1 udp 1 ", Ip/binary, " 9 typ host">> end,
    Own = [{192,0,2,5}, {16#2001,16#db8,0,0,0,0,0,1}, {0,0,0,0,0,16#ffff,16#c633,16#6407}],
    Refused = {error, <<"the gateway's or the PBX's own address">>},
    ?assertEqual([Refused, Refused, Refused, Refused, ok, ok, {error, <<"loopback">>}],
		 [mod_asip_sdp:usable_candidate(C(Ip), Own)
		  || Ip <- [<<"192.0.2.5">>, <<"2001:db8::1">>, <<"198.51.100.7">>, <<"::ffff:192.0.2.5">>,
			    <<"10.0.0.2">>, <<"2001:db8::2">>, <<"127.0.0.1">>]]),
    ?assertEqual(ok, mod_asip_sdp:usable_candidate(C(<<"192.0.2.5">>), [])).

%% sip.tcl's parseIp: the spellings it takes and those it does not
parse_ip_test() ->
    P = fun mod_asip_sdp:parse_ip/1,
    ?assertEqual({4, [192, 0, 2, 1]}, P(<<" 192.0.2.1 ">>)),
    ?assertEqual(error, P(<<"010.0.0.1">>)),
    ?assertEqual({6, [16#fe80, 0, 0, 0, 0, 0, 0, 1]}, P(<<"[fe80::1%eth0]">>)),
    ?assertEqual({4, [127, 0, 0, 1]}, P(<<"::ffff:7f00:1">>)),
    ?assertEqual({4, [1, 2, 3, 4]}, P(<<"::FFFF:1.2.3.4">>)),
    ?assertEqual({6, [0, 0, 0, 0, 0, 0, 16#0102, 16#0304]}, P(<<"::1.2.3.4">>)),
    ?assertEqual({6, [1, 2, 3, 4, 5, 6, 16#0102, 16#0304]}, P(<<"1:2:3:4:5:6:1.2.3.4">>)),
    ?assertEqual({6, [1, 2, 3, 4, 5, 6, 7, 8]}, P(<<"1:2:3:4:5:6:7:8">>)),
    ?assertEqual({6, [1, 0, 0, 0, 0, 0, 0, 0]}, P(<<"1::">>)),
    [?assertEqual(error, P(Bad))
     || Bad <- [<<"::ffff:010.0.0.1">>, <<"::ffff:1.2.3.999">>, <<"1:2:3:4:5:6:7">>,
		<<"1:2:3:4:5:6:7:8:9">>, <<"1::2::3">>, <<":::">>, <<"1:2:3:4:5:6:7:8::">>,
		<<"12345::">>, <<"g::1">>, <<"1.2.3">>, <<"::1.2.3">>, <<":1:2:3:4:5:6:7">>,
		<<"host">>, <<>>]].

lacks_1_test() ->
    ?assert(mod_asip_sdp:lacks_candidates(device_offer())),
    ?assertNot(mod_asip_sdp:lacks_candidates(with(device_offer(), [nth(2, ?CANDS)]))),
    ?assertNot(mod_asip_sdp:lacks_candidates(p(<<"v=0\r\nm=audio 1 RTP/AVP 0\r\n">>))),
    ?assertNot(mod_asip_sdp:lacks_candidates(p(<<"v=0\r\n">>))).

default_1_test() ->
    D = fun mod_asip_sdp:default_of/1,
    ?assertEqual({<<"203.0.113.5">>, <<"50000">>}, D(?CANDS)),
    ?assertEqual({<<"10.0.0.2">>, <<"50000">>}, D(tl(?CANDS))),
    ?assertEqual(none, D([])),
    ?assertEqual(none, D([<<"short">>])),
    ?assertEqual({<<"192.0.2.7">>, <<"7">>}, D([<<"1 1 udp 1 192.0.2.7 7 typ prflx generation 0">>])),
    ?assertEqual(none, D([<<"1 1 tcp 1 192.0.2.7 7 typ host tcptype passive">>])),
    ?assertEqual(none, D([<<"1 1 udp 1 x.LOCAL 7 typ host generation 0">>])),
    ?assertEqual({<<"192.0.2.8">>, <<"8">>}, D([<<"1 1 udp 1 192.0.2.8 8 generation 0 x typ">>])).

%%% Candidates out

cands_1_test() ->
    U = <<"fsUfrag7bQ2">>,
    W = <<"fsPwd0123456789abcdefgh">>,
    ?assertEqual([{<<"audio">>, U, W, <<"3456734322 1 udp 2130706431 192.0.2.50 24970 typ host generation 0">>},
		  {<<"audio">>, U, W, <<"3456734322 2 udp 2130706430 192.0.2.50 24970 typ host generation 0">>}],
		 mod_asip_sdp:candidates(p(fixture("freeswitch-answer.sdp")))).

cands_2_test() ->
    ?assertEqual([{<<"a1">>, <<"sess">>, <<"sessionpasswordsessionpw">>, <<"1 1 udp 1 192.0.2.1 1 typ host">>},
		  {<<"audio">>, <<"own">>, <<"ownpasswordownpasswordow">>, <<"2 1 udp 1 192.0.2.2 1 typ host">>}],
		 mod_asip_sdp:candidates(
		   p(<<"v=0\r\na=ice-ufrag:sess\r\na=ice-pwd:sessionpasswordsessionpw\r\nm=audio 1 RTP/AVP 0\r\n"
		       "a=mid:a1\r\na=candidate:1 1 udp 1 192.0.2.1 1 typ host\r\nm=audio 2 RTP/AVP 0\r\n"
		       "a=ice-ufrag:own\r\na=ice-pwd:ownpasswordownpasswordow\r\nm=audio 3 RTP/AVP 0\r\n"
		       "a=ice-ufrag:own\r\na=ice-pwd:ownpasswordownpasswordow\r\na=candidate:2 1 udp 1 192.0.2.2 1 typ host\r\n">>))).

ice_1_test() ->
    ?assertEqual({<<"fsUfrag7bQ2">>, <<"fsPwd0123456789abcdefgh">>},
		 mod_asip_sdp:ice_credentials(p(fixture("freeswitch-answer.sdp")))),
    ?assertEqual({<<"s">>, <<"p">>},
		 mod_asip_sdp:ice_credentials(p(<<"v=0\r\na=ice-ufrag:s\r\na=ice-pwd:p\r\nm=audio 1 RTP/AVP 0\r\n">>))),
    ?assertEqual({<<>>, <<>>}, mod_asip_sdp:ice_credentials(p(<<>>))).

%%% The checks

check_1_test() ->
    Fp = <<"a=fingerprint:sha-256 AA:BB">>,
    Ice = <<"a=ice-ufrag:u\r\na=ice-pwd:p">>,
    C = fun(S) -> mod_asip_sdp:check(p(S)) end,
    ?assertEqual(ok, C(fixture("freeswitch-answer.sdp"))),
    ?assertEqual(ok, C(fixture("freeswitch-offer.sdp"))),
    ?assertEqual(ok, mod_asip_sdp:check(device_offer())),
    ?assertEqual({error, <<"no media">>}, C(<<>>)),
    ?assertEqual({error, <<"video is not bridged">>},
		 C(<<"v=0\r\nm=audio 1 X 0\r\n", Ice/binary, "\r\n", Fp/binary, "\r\nm=video 1 X 96\r\n">>)),
    ?assertEqual({error, <<"one audio stream only">>}, C(<<"v=0\r\nm=audio 1 X 0\r\nm=audio 2 X 0\r\n">>)),
    ?assertEqual({error, <<"only audio is bridged">>}, C(<<"v=0\r\nm=application 1 X 0\r\n">>)),
    ?assertEqual({error, <<"no ICE (the profile must offer WebRTC media)">>},
		 C(<<"v=0\r\nm=audio 1 RTP/AVP 0\r\nc=IN IP4 192.0.2.1\r\n">>)),
    ?assertEqual({error, <<"no ICE (the profile must offer WebRTC media)">>},
		 C(<<"v=0\r\nm=audio 1 RTP/AVP 0\r\na=ice-ufrag:u\r\n">>)),
    ?assertEqual({error, <<"no DTLS fingerprint (the profile must offer DTLS-SRTP)">>},
		 C(<<"v=0\r\nm=audio 1 RTP/SAVPF 0\r\n", Ice/binary, "\r\n">>)),
    ?assertEqual(ok, C(<<"v=0\r\n", Fp/binary, "\r\nm=audio 1 RTP/SAVPF 0\r\n", Ice/binary, "\r\n">>)).

%% calls.tcl's caps: 32 payload types, 16 KiB, 32 candidates
check_caps_test() ->
    Ok = <<"v=0\r\na=fingerprint:sha-256 AA:BB\r\nm=audio 1 RTP/SAVPF ">>,
    Ice = <<"\r\na=ice-ufrag:u\r\na=ice-pwd:p\r\n">>,
    Fmts = fun(N) -> iolist_to_binary(lists:join(" ", [integer_to_list(I) || I <- lists:seq(1, N)])) end,
    C = fun(S) -> mod_asip_sdp:check(p(S)) end,
    ?assertEqual(ok, C(<<Ok/binary, (Fmts(32))/binary, Ice/binary>>)),
    ?assertEqual({error, <<"33 payload types (at most 32)">>}, C(<<Ok/binary, (Fmts(33))/binary, Ice/binary>>)),
    Long = <<"a=x:", (binary:copy(<<"y">>, 16384))/binary, "\r\n">>,
    {error, <<"a description of ", _/binary>>} = C(<<Ok/binary, "0", Ice/binary, Long/binary>>),
    Cands = iolist_to_binary([["a=candidate:", integer_to_list(I), " 1 udp 1 192.0.2.1 9 typ host\r\n"]
			      || I <- lists:seq(1, 33)]),
    ?assertEqual({error, <<"33 candidates (at most 32)">>}, C(<<Ok/binary, "0", Ice/binary, Cands/binary>>)).

%%% The mid

mid_1_test() ->
    A = mod_asip_sdp:with_mid(p(fixture("freeswitch-answer.sdp")), <<"0">>),
    B = mod_asip_sdp:with_mid(p(<<"v=0\r\na=group:BUNDLE audio\r\nm=audio 1 X 0\r\na=mid:audio\r\nm=video 0 X 0\r\na=mid:v\r\n">>), <<"0">>),
    ?assertEqual([<<"a=mid:0">>], grep(A, <<"a=mid:">>)),
    ?assertEqual(<<"a=mid:0">>, lists:last(lines(A))),
    ?assertEqual([<<"v=0">>, <<"a=group:BUNDLE 0">>, <<"m=audio 1 X 0">>, <<"a=mid:0">>, <<"m=video 0 X 0">>, <<"a=mid:v">>],
		 lines(B)),
    %% the same mid, or none before: the groups as they were; no audio: as it was
    S = p(<<"v=0\r\na=group:BUNDLE a\r\nm=video 0 X 0\r\nm=audio 1 X 0\r\na=x\r\na=mid:a\r\na=y\r\n">>),
    ?assertEqual(S, mod_asip_sdp:with_mid(S, <<"a">>)),
    ?assertEqual([<<"a=group:BUNDLE a">>], grep(mod_asip_sdp:with_mid(p(<<"a=group:BUNDLE a\r\nm=audio 1 X 0\r\n">>), <<"b">>), <<"a=group">>)),
    V = p(<<"v=0\r\nm=video 0 X 0\r\n">>),
    ?assertEqual(V, mod_asip_sdp:with_mid(V, <<"a">>)).

%%% With Jingle (mod_asip_jingle) as the gateway does

kids(#xmlel{children = C}, Name) -> [K || #xmlel{name = N} = K <- C, N == Name].

kid(El, []) -> El;
kid(El, [Name | Path]) -> kid(hd(kids(El, Name)), Path).

a(El, Name) -> fxml:get_tag_attr_s(Name, El).

jingle(Sdp, Opts) ->
    {ok, J} = mod_asip_jingle:from_sdp(Sdp, Opts),
    J.

pt_names(J) -> [a(P, <<"name">>) || P <- kids(kid(J, [<<"content">>, <<"description">>]), <<"payload-type">>)].

%% the PBX's answer as Jingle without candidates: the credentials and
%% fingerprint stay
jingle_1_test() ->
    J = mod_asip_jingle:without_candidates(
	  jingle(mod_asip_sdp:with_mid(p(fixture("freeswitch-answer.sdp")), <<"0">>),
		 #{creator => initiator, initiator => false})),
    T = kid(J, [<<"content">>, <<"transport">>]),
    ?assertEqual(<<"0">>, a(kid(J, [<<"content">>]), <<"name">>)),
    ?assertEqual({<<"fsUfrag7bQ2">>, <<"fsPwd0123456789abcdefgh">>}, {a(T, <<"ufrag">>), a(T, <<"pwd">>)}),
    Fp = kid(T, [<<"fingerprint">>]),
    ?assertEqual({<<"sha-256">>, <<"active">>}, {a(Fp, <<"hash">>), a(Fp, <<"setup">>)}),
    ?assertEqual([], kids(T, <<"candidate">>)),
    ?assertEqual([<<"opus">>, <<"telephone-event">>], pt_names(J)).

%% the PBX's offer as a session-initiate: candidates out, all else in
jingle_2_test() ->
    J = jingle(fixture("freeswitch-offer.sdp"), [{creator, <<"initiator">>}, {initiator, true}]),
    K = mod_asip_jingle:without_candidates(J),
    ?assertEqual(2, length(kids(kid(J, [<<"content">>, <<"transport">>]), <<"candidate">>))),
    ?assertEqual(0, length(kids(kid(K, [<<"content">>, <<"transport">>]), <<"candidate">>))),
    ?assertEqual(<<"audio">>, a(kid(K, [<<"content">>]), <<"name">>)),
    ?assertEqual(<<"actpass">>, a(kid(K, [<<"content">>, <<"transport">>, <<"fingerprint">>]), <<"setup">>)),
    ?assertEqual(<<"opus">>, hd(pt_names(K))).

%% a device's answer back to SDP for the PBX, as the 200 carries it (a
%% browser's answer: active, mid as offered)
roundtrip_1_test() ->
    Ans = binary:replace(mod_asip_sdp:encode(mod_asip_sdp:with_mid(p(fixture("chrome-offer.sdp")), <<"audio">>)),
			 <<"a=setup:actpass">>, <<"a=setup:active">>),
    {ok, Sdp} = mod_asip_jingle:to_sdp(jingle(Ans, #{initiator => false}), #{initiator => false}),
    S = with(p(Sdp), lists:sublist(?CANDS, 2)),
    ?assertEqual(ok, mod_asip_sdp:check(S)),
    ?assertEqual([<<"a=setup:active">>], grep(S, <<"a=setup:">>)),
    ?assertEqual([<<"c=IN IP4 203.0.113.5">>], grep(S, <<"c=">>)),
    ?assertEqual(2, length(grep(S, <<"a=candidate:">>))),
    ?assertEqual([], has(S, <<"trickle">>)).

%%% What a real FreeSWITCH 1.11.3 wrote (tackysip's tests/freeswitch)

%% its answer to the device's offer: taken, one candidate, its credentials
real_1_test() ->
    A = p(fixture("freeswitch-1.11-answer.sdp")),
    ?assertEqual(ok, mod_asip_sdp:check(A)),
    [{Mid, Ufrag, _, _}] = mod_asip_sdp:candidates(A),
    ?assertEqual({<<"audio">>, 16}, {Mid, byte_size(Ufrag)}).

%% as Jingle: the offer's content name, setup active, opus first, no
%% candidates, opus's parameters as FreeSWITCH spaced them
real_2_test() ->
    J = mod_asip_jingle:without_candidates(
	  jingle(mod_asip_sdp:with_mid(p(fixture("freeswitch-1.11-answer.sdp")), <<"0">>), #{initiator => false})),
    ?assertEqual(<<"0">>, a(kid(J, [<<"content">>]), <<"name">>)),
    ?assertEqual(<<"active">>, a(kid(J, [<<"content">>, <<"transport">>, <<"fingerprint">>]), <<"setup">>)),
    ?assertEqual(<<"opus">>, hd(pt_names(J))),
    ?assertEqual([], kids(kid(J, [<<"content">>, <<"transport">>]), <<"candidate">>)),
    Opus = kid(J, [<<"content">>, <<"description">>, <<"payload-type">>]),
    ?assertEqual([<<"useinbandfec">>, <<"cbr">>, <<"minptime">>], [a(P, <<"name">>) || P <- kids(Opus, <<"parameter">>)]).

%% its offer (RTP/SAVPF, candidates of both components): taken; as a
%% session-initiate
real_3_test() ->
    O = p(fixture("freeswitch-1.11-offer.sdp")),
    J = mod_asip_jingle:without_candidates(jingle(O, #{})),
    ?assertEqual(ok, mod_asip_sdp:check(O)),
    ?assertEqual(2, length(mod_asip_sdp:candidates(O))),
    ?assertEqual(<<"audio">>, a(kid(J, [<<"content">>]), <<"name">>)),
    ?assertEqual(<<"actpass">>, a(kid(J, [<<"content">>, <<"transport">>, <<"fingerprint">>]), <<"setup">>)),
    ?assertEqual(<<"opus">>, hd(pt_names(J))),
    ?assertMatch([_], kids(kid(J, [<<"content">>, <<"description">>]), <<"rtcp-mux">>)).

%% a device's answer to it, as the 200 carries it: UDP/TLS/RTP/SAVPF,
%% active, candidates in
real_4_test() ->
    Ans = lists:foldl(fun({F, T}, B) -> binary:replace(B, F, T) end, fixture("chrome-offer.sdp"),
		      [{<<"a=setup:actpass">>, <<"a=setup:active">>}, {<<"a=mid:0">>, <<"a=mid:audio">>},
		       {<<"a=group:BUNDLE 0">>, <<"a=group:BUNDLE audio">>}]),
    {ok, Sdp} = mod_asip_jingle:to_sdp(jingle(Ans, #{initiator => false}), #{initiator => false}),
    S = with(p(Sdp), [nth(2, ?CANDS)]),
    ?assertEqual(ok, mod_asip_sdp:check(S)),
    ?assertEqual(<<"m=audio 50000 UDP/TLS/RTP/SAVPF 111 63 9 0 8 13 110 126">>, hd(grep(S, <<"m=audio">>))),
    ?assertEqual([<<"a=setup:active">>], grep(S, <<"a=setup:">>)),
    ?assertEqual([<<"a=mid:audio">>], grep(S, <<"a=mid:">>)).

%%% The parser and the writer

%% every fixture back byte for byte; LF ends written as CRLF, CRs before
%% them and empty lines dropped
parse_roundtrip_test() ->
    [?assertEqual(fixture(F), mod_asip_sdp:encode(p(fixture(F))))
     || F <- ["chrome-offer.sdp", "freeswitch-1.11-answer.sdp", "freeswitch-1.11-offer.sdp",
	      "freeswitch-answer.sdp", "freeswitch-offer.sdp"]],
    ?assertEqual(<<"v=0\r\nm=audio 9  X 0 \r\na=x\r\n">>,
		 mod_asip_sdp:encode(p(<<"v=0\n\nm=audio 9  X 0 \r\r\n\r\na=x">>))),
    ?assertEqual(<<"\r\n">>, mod_asip_sdp:encode(p(<<"\r\n\n">>))),
    ?assertMatch({ok, #{session := [{$v, <<"0">>}],
			media := [#{media := <<"audio">>, port := <<"9">>, proto := <<"RTP/AVP">>,
				    fmts := [<<"0">>, <<"8">>], lines := [{$a, <<"tab\there">>}]}]}},
		 mod_asip_sdp:parse(<<"v=0\r\nm=audio 9 RTP/AVP 0 8\r\na=tab\there\r\n">>)).

parse_errors_test() ->
    ?assertEqual({error, <<"a line is not type=value">>}, mod_asip_sdp:parse(<<"v=0\r\nnot sdp\r\n">>)),
    ?assertEqual({error, <<"a line is not type=value">>}, mod_asip_sdp:parse(<<"V=0\r\n">>)),
    ?assertEqual({error, <<"a line carries a control character">>}, mod_asip_sdp:parse(<<"v=0\r\na=x\ry\r\n">>)),
    ?assertEqual({error, <<"a line carries a control character">>}, mod_asip_sdp:parse(<<"a=x\0\n">>)),
    ?assertEqual({error, <<"a line carries a control character">>}, mod_asip_sdp:parse(<<"a=x\177\n">>)),
    ?assertEqual({error, <<"a media line without a format">>}, mod_asip_sdp:parse(<<"v=0\r\nm=audio 9 RTP/AVP\r\n">>)).

attr_test() ->
    Ls = [{$a, <<"rtcp-mux">>}, {$a, <<"mid:">>}, {$a, <<"mid:x">>}, {$b, <<"mid:y">>}],
    ?assertEqual(<<>>, mod_asip_sdp:attr(<<"rtcp-mux">>, Ls)),
    ?assertEqual(<<>>, mod_asip_sdp:attr(<<"mid">>, Ls)),
    ?assertEqual(<<"x">>, mod_asip_sdp:attr(<<"mid">>, tl(tl(Ls)))),
    ?assertEqual(<<>>, mod_asip_sdp:attr(<<"setup">>, Ls)).
