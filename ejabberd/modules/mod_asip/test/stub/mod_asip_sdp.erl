%%% A STAND-IN for worker A's mod_asip_sdp, for mod_asip's own suites only
%%% until the real one is in src/ (build-modules.sh compiles this one only
%%% when src/ has none). It speaks the interface DESIGN.md fixes, and does
%%% just enough of it for the call machine's tests: lines kept as they
%%% are, one session part and its m-sections.
-module(mod_asip_sdp).
-export([parse/1, encode/1, check/1, with_candidates/2, candidates/1, usable_address/1]).

parse(Bin) when is_binary(Bin) ->
    Lines = [L || L <- binary:split(Bin, [<<"\r\n">>, <<"\n">>], [global]), L /= <<>>],
    case Lines of
	[<<"v=", _/binary>> | _] -> {ok, split(Lines, [], [])};
	_ -> {error, <<"not an SDP">>}
    end.

split([<<"m=", _/binary>> = M | Rest], Session, Media) ->
    split(Rest, Session, [[M] | Media]);
split([L | Rest], Session, []) ->
    split(Rest, Session ++ [L], []);
split([L | Rest], Session, [Cur | Media]) ->
    split(Rest, Session, [Cur ++ [L] | Media]);
split([], Session, Media) ->
    #{session => Session, media => lists:reverse(Media)}.

encode(#{session := S, media := M}) ->
    iolist_to_binary([[L, "\r\n"] || L <- S ++ lists:append(M)]).

kind([<<"m=", Rest/binary>> | _]) -> hd(binary:split(Rest, <<" ">>)).

attr(Lines, Name) ->
    N = <<"a=", Name/binary, ":">>,
    case [binary:part(L, byte_size(N), byte_size(L) - byte_size(N)) || L <- Lines,
	  binary:longest_common_prefix([L, N]) == byte_size(N)] of
	[V | _] -> V;
	[] -> <<>>
    end.

check(#{media := []}) ->
    {error, <<"no media">>};
check(#{session := S, media := [M | _] = Ms}) ->
    case [kind(X) || X <- Ms] of
	[<<"audio">>] ->
	    case {attr(M, <<"ice-ufrag">>), attr(M ++ S, <<"fingerprint">>)} of
		{<<>>, _} -> {error, <<"no ICE">>};
		{_, <<>>} -> {error, <<"no DTLS fingerprint">>};
		_ -> ok
	    end;
	Kinds ->
	    case lists:member(<<"video">>, Kinds) of
		true -> {error, <<"video is not bridged">>};
		false -> {error, <<"one audio stream only">>}
	    end
    end.

usable_address(Ip) ->
    case inet:parse_strict_address(binary_to_list(Ip)) of
	{ok, {A, B, _, _}} -> not (A == 0 orelse A == 127 orelse A >= 224 orelse (A == 169 andalso B == 254));
	{ok, {0, 0, 0, 0, 0, 0, 0, _}} -> false;
	{ok, {G, _, _, _, _, _, _, _}} -> G < 16#ff00 andalso (G band 16#ffc0) /= 16#fe80;
	_ -> false
    end.

with_candidates(#{media := [M | Rest]} = S, Cands) ->
    Usable = [C || C <- Cands, usable_address(lists:nth(5, binary:split(C, <<" ">>, [global])))],
    case Usable of
	[] ->
	    {error, no_usable_candidate};
	[First | _] ->
	    W = binary:split(First, <<" ">>, [global]),
	    Addr = lists:nth(5, W),
	    Kept = [L || L <- M, binary:longest_common_prefix([L, <<"a=candidate:">>]) /= 12,
			 L /= <<"a=end-of-candidates">>, L /= <<"a=ice-options:trickle">>,
			 binary:longest_common_prefix([L, <<"c=">>]) /= 2],
	    [MLine | Attrs] = Kept,
	    {ok, S#{media := [[MLine, <<"c=IN IP4 ", Addr/binary>> | Attrs]
			      ++ [<<"a=candidate:", C/binary>> || C <- Usable]
			      ++ [<<"a=end-of-candidates">>] | Rest]}}
    end.

candidates(#{session := S, media := Ms}) ->
    [{case attr(M, <<"mid">>) of <<>> -> kind(M); Mid -> Mid end,
      case attr(M, <<"ice-ufrag">>) of <<>> -> attr(S, <<"ice-ufrag">>); U -> U end,
      case attr(M, <<"ice-pwd">>) of <<>> -> attr(S, <<"ice-pwd">>); P -> P end,
      C}
     || M <- Ms, <<"a=candidate:", C/binary>> <- M].
