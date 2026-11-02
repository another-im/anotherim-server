%%% A STAND-IN for worker A's mod_asip_jingle (the port of libtacky's
%%% jinglesdp), for mod_asip's own suites only until the real one is in
%%% src/ (build-modules.sh compiles this one only when src/ has none). The
%%% interface is DESIGN.md's; the conversion covers what the suites send:
%%% one content, its payload types, ICE credentials, the fingerprint and
%%% the candidates. Opts is a map: creator, initiator (true when the SDP's
%%% author is the session's initiator).
-module(mod_asip_jingle).
-export([to_sdp/2, from_sdp/2, candidate_to_sdp/1, candidate_from_sdp/3]).

-include_lib("xmpp/include/xmpp.hrl").

-define(NS_JINGLE, <<"urn:xmpp:jingle:1">>).
-define(NS_RTP, <<"urn:xmpp:jingle:apps:rtp:1">>).
-define(NS_ICE, <<"urn:xmpp:jingle:transports:ice-udp:1">>).
-define(NS_DTLS, <<"urn:xmpp:jingle:apps:dtls:0">>).
-define(NS_GROUP, <<"urn:xmpp:jingle:apps:grouping:0">>).

to_sdp(#xmlel{} = Jingle, _Opts) ->
    case [C || #xmlel{name = <<"content">>} = C <- Jingle#xmlel.children] of
	[] ->
	    {error, <<"no content">>};
	Contents ->
	    try
		Media = [media(C) || C <- Contents],
		{ok, iolist_to_binary(["v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\n" | Media])}
	    catch _:_ ->
		    {error, <<"does not convert">>}
	    end
    end.

media(Content) ->
    Name = fxml:get_tag_attr_s(<<"name">>, Content),
    Desc = fxml:get_subtag_with_xmlns(Content, <<"description">>, ?NS_RTP),
    Tr = fxml:get_subtag_with_xmlns(Content, <<"transport">>, ?NS_ICE),
    Kind = fxml:get_tag_attr_s(<<"media">>, Desc),
    <<_/binary>> = Kind,
    PTs = [P || #xmlel{name = <<"payload-type">>} = P <- Desc#xmlel.children],
    Ids = [fxml:get_tag_attr_s(<<"id">>, P) || P <- PTs],
    FP = fxml:get_subtag_with_xmlns(Tr, <<"fingerprint">>, ?NS_DTLS),
    ["m=", Kind, " 9 UDP/TLS/RTP/SAVPF ", lists:join(" ", Ids), "\r\n",
     "c=IN IP4 0.0.0.0\r\n",
     "a=mid:", Name, "\r\n",
     "a=ice-ufrag:", fxml:get_tag_attr_s(<<"ufrag">>, Tr), "\r\n",
     "a=ice-pwd:", fxml:get_tag_attr_s(<<"pwd">>, Tr), "\r\n",
     "a=ice-options:trickle\r\n",
     case FP of
	 false -> [];
	 _ -> ["a=fingerprint:", fxml:get_tag_attr_s(<<"hash">>, FP), " ", fxml:get_tag_cdata(FP), "\r\n",
	       "a=setup:", fxml:get_tag_attr_s(<<"setup">>, FP), "\r\n"]
     end,
     "a=sendrecv\r\na=rtcp-mux\r\n",
     [["a=rtpmap:", fxml:get_tag_attr_s(<<"id">>, P), " ", fxml:get_tag_attr_s(<<"name">>, P), "/",
       fxml:get_tag_attr_s(<<"clockrate">>, P),
       case fxml:get_tag_attr_s(<<"channels">>, P) of <<>> -> []; Ch -> ["/", Ch] end, "\r\n"] || P <- PTs],
     [["a=candidate:", L, "\r\n"] || #xmlel{name = <<"candidate">>} = C <- Tr#xmlel.children,
				    {ok, L} <- [candidate_to_sdp(C)]]].

from_sdp(Sdp, Opts) ->
    {ok, #{session := S, media := Ms}} = mod_asip_sdp:parse(Sdp),
    Creator = atom_to_binary(maps:get(creator, Opts, initiator)),
    Groups = [#xmlel{name = <<"group">>, attrs = [{<<"xmlns">>, ?NS_GROUP}, {<<"semantics">>, Sem}],
		     children = [#xmlel{name = <<"content">>, attrs = [{<<"name">>, N}]} || N <- Names]}
	      || <<"a=group:", G/binary>> <- S, [Sem | Names] <- [binary:split(G, <<" ">>, [global])]],
    {ok, #xmlel{name = <<"jingle">>, attrs = [{<<"xmlns">>, ?NS_JINGLE}],
		children = Groups ++ [content(M, S, Creator) || M <- Ms]}}.

content([<<"m=", MLine/binary>> | Attrs] = M, S, Creator) ->
    [Kind, _Port, _Proto | Ids] = binary:split(MLine, <<" ">>, [global]),
    Mid = case [V || <<"a=mid:", V/binary>> <- Attrs] of [V1 | _] -> V1; [] -> Kind end,
    Get = fun(N) -> case [V || L <- M ++ S, [<<"a=", K/binary>>, V] <- [binary:split(L, <<":">>)], K == N] of
			[V2 | _] -> V2; [] -> <<>> end end,
    Maps = [{Id, R} || <<"a=rtpmap:", X/binary>> <- Attrs, [Id, R] <- [binary:split(X, <<" ">>)]],
    PTs = [#xmlel{name = <<"payload-type">>,
		  attrs = [{<<"id">>, Id} | case lists:keyfind(Id, 1, Maps) of
						 {_, R} -> case binary:split(R, <<"/">>, [global]) of
							       [Nm, Cr] -> [{<<"name">>, Nm}, {<<"clockrate">>, Cr}];
							       [Nm, Cr, Ch | _] -> [{<<"name">>, Nm}, {<<"clockrate">>, Cr},
										    {<<"channels">>, Ch}]
							   end;
						 false -> []
					     end]} || Id <- Ids],
    [Hash, Fp] = case binary:split(Get(<<"fingerprint">>), <<" ">>) of [_, _] = HF -> HF; _ -> [<<>>, <<>>] end,
    Cands = [El || <<"a=candidate:", C/binary>> <- Attrs, #xmlel{children = [El]} <- [candidate_from_sdp(C, <<>>, <<>>)]],
    #xmlel{name = <<"content">>, attrs = [{<<"creator">>, Creator}, {<<"name">>, Mid}],
	   children = [#xmlel{name = <<"description">>, attrs = [{<<"xmlns">>, ?NS_RTP}, {<<"media">>, Kind}],
			      children = PTs},
		       #xmlel{name = <<"transport">>,
			      attrs = [{<<"xmlns">>, ?NS_ICE}, {<<"ufrag">>, Get(<<"ice-ufrag">>)},
				       {<<"pwd">>, Get(<<"ice-pwd">>)}],
			      children = [#xmlel{name = <<"fingerprint">>,
						 attrs = [{<<"xmlns">>, ?NS_DTLS}, {<<"hash">>, Hash},
							  {<<"setup">>, Get(<<"setup">>)}],
						 children = [{xmlcdata, Fp}]} | Cands]}]}.

candidate_to_sdp(#xmlel{name = <<"candidate">>} = C) ->
    A = fun(N) -> fxml:get_tag_attr_s(N, C) end,
    case [A(N) || N <- [<<"foundation">>, <<"component">>, <<"protocol">>, <<"priority">>, <<"ip">>, <<"port">>]] of
	[F, Co, P, Pr, Ip, Po] when F /= <<>>, Co /= <<>>, Pr /= <<>>, Ip /= <<>>, Po /= <<>>, P == <<"udp">> ->
	    {ok, iolist_to_binary([lists:join(" ", [F, Co, P, Pr, Ip, Po]),
				   case A(<<"type">>) of <<>> -> []; T -> [" typ ", T] end])};
	_ ->
	    error
    end.

candidate_from_sdp(Line, Ufrag, Pwd) ->
    case binary:split(Line, <<" ">>, [global]) of
	[F, Co, P, Pr, Ip, Po | Rest] ->
	    Type = case Rest of [<<"typ">>, T | _] -> [{<<"type">>, T}]; _ -> [] end,
	    #xmlel{name = <<"transport">>, attrs = [{<<"xmlns">>, ?NS_ICE}, {<<"ufrag">>, Ufrag}, {<<"pwd">>, Pwd}],
		   children = [#xmlel{name = <<"candidate">>,
				      attrs = [{<<"foundation">>, F}, {<<"component">>, Co}, {<<"protocol">>, P},
					       {<<"priority">>, Pr}, {<<"ip">>, Ip}, {<<"port">>, Po},
					       {<<"generation">>, <<"0">>}, {<<"id">>, <<"c", F/binary>>} | Type]}]};
	_ ->
	    error
    end.
