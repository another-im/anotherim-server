%%% mod_asip_sdp: the SDP the gateway hands the PBX and takes from it.
%%%
%%% A port of tackysip's component/sdp.tcl (v0.2.0), with the parser that
%%% file did not need (Tcl kept SDP as text): Jingle trickles candidates
%%% (XEP-0176 transport-info) and the PBX does not, so the device's
%%% description goes out with the candidates collected for it written in
%%% (with_candidates: the default destination of RFC 8445 5.1.3 / RFC 8839
%%% 4.2.1.1 set from them, those the PBX may not be sent to dropped), and
%%% the PBX's comes back as a description whose candidates go to the device
%%% one by one (candidates/1). check/1 refuses what the gateway does not
%%% bridge. Pure: no process, no state, no logging.
%%%
%%%   parse(Bin)                -> {ok, sdp()} | {error, Why}
%%%   encode(sdp())             -> binary(): CRLF lines, as sdp.tcl's Join
%%%   check(sdp())              -> ok | {error, Why}: one audio m-section, no
%%%                                video, ICE credentials, a DTLS fingerprint,
%%%                                at most 32 payload types, 32 candidates and
%%%                                16 KiB (calls.tcl's MAX_*)
%%%   with_candidates(sdp(), [Cand])
%%%                             -> {ok, sdp()} | {error, no_usable_candidate}
%%%   candidates(sdp())         -> [{Mid, Ufrag, Pwd, Cand}]
%%%   usable_address(Addr)      -> ok | {error, Why}
%%%   usable_candidate(Cand)    -> ok | {error, Why}
%%%   default_of([Cand])        -> {Addr, Port} | none
%%%   lacks_candidates(sdp())   -> boolean()
%%%   ice_credentials(sdp())    -> {Ufrag, Pwd} of the first m-section
%%%   with_mid(sdp(), Mid)      -> sdp() whose audio m-section's mid is Mid
%%%   attr(Name, Lines)         -> the first a=Name: value, <<>> when none
%%%
%%% Cand is an a=candidate value without "candidate:". Every Why is the
%%% text sdp.tcl answers, as a binary.
-module(mod_asip_sdp).

-export([parse/1, encode/1, check/1, with_candidates/2, candidates/1,
	 usable_address/1, usable_candidate/1, usable_candidate/2, default_of/1,
	 lacks_candidates/1, ice_credentials/1, with_mid/2, attr/2]).

-ifdef(TEST).
-export([parse_ip/1]).
-endif.

-export_type([sdp/0, section/0, line/0]).

%% A line without its end: its type letter and what follows the '='.
-type line() :: {char(), binary()}.
%% An m-section: its m= line's words and the lines after it.
-type section() :: #{media := binary(), port := binary(), proto := binary(),
		     fmts := [binary()], lines := [line()]}.
-type sdp() :: #{session := [line()], media := [section()]}.

%% calls.tcl: the most candidates of a device's taken into one description,
%% the largest description passed and the most payload types in it.
-define(MAX_CANDS, 32).
-define(MAX_SDP, 16384).
-define(MAX_PAYLOADS, 32).

%%% Parsing and writing

%% Lines split at LF (CRLF taken), each without the CRs that end it, empty
%% ones skipped (sdp.tcl's Split); a line is a lower-case type letter, '='
%% and a value with no control character but tab, and an m= line has a
%% media, a port, a protocol and at least one format.
-spec parse(binary()) -> {ok, sdp()} | {error, binary()}.
parse(Bin) when is_binary(Bin) ->
    Raw = binary:split(Bin, <<"\n">>, [global]),
    Lines = [L || L <- [trim_cr(R) || R <- Raw], L /= <<>>],
    try
	{ok, split_sections([parse_line(L) || L <- Lines], [], [])}
    catch throw:{sdp, Why} -> {error, Why}
    end.

trim_cr(L) ->
    case binary:last(<<0, L/binary>>) of
	$\r -> trim_cr(binary:part(L, 0, byte_size(L) - 1));
	_ -> L
    end.

parse_line(<<T, $=, V/binary>> = L) when T >= $a, T =< $z ->
    case controls(L) of
	true -> throw({sdp, <<"a line carries a control character">>});
	false -> {T, V}
    end;
parse_line(_) ->
    throw({sdp, <<"a line is not type=value">>}).

controls(B) ->
    lists:any(fun(C) -> (C < 32 andalso C /= $\t) orelse C == 127 end,
	      binary_to_list(B)).

split_sections([], Session, Media) ->
    #{session => lists:reverse(Session), media => lists:reverse(Media)};
split_sections([{$m, V} | Rest], Session, Media) ->
    {Lines, Rest1} = lists:splitwith(fun({T, _}) -> T /= $m end, Rest),
    split_sections(Rest1, Session, [section(V, Lines) | Media]);
split_sections([L | Rest], Session, []) ->
    split_sections(Rest, [L | Session], []).

section(V, Lines) ->
    case binary:split(V, <<" ">>, [global]) of
	[Media, Port, Proto | [_ | _] = Fmts] ->
	    #{media => Media, port => Port, proto => Proto, fmts => Fmts,
	      lines => Lines};
	_ ->
	    throw({sdp, <<"a media line without a format">>})
    end.

-spec encode(sdp()) -> binary().
encode(#{session := Session, media := Media}) ->
    Lines = [line(L) || L <- Session]
	++ lists:append([[mline(S) | [line(L) || L <- Ls]]
			 || #{lines := Ls} = S <- Media]),
    iolist_to_binary([[L, "\r\n"] || L <- Lines] ++ ["\r\n" || Lines == []]).

line({T, V}) -> <<T, $=, V/binary>>.

mline(#{media := M, port := P, proto := Pr, fmts := F}) ->
    <<"m=", (join([M, P, Pr | F], <<" ">>))/binary>>.

join(Words, Sep) -> iolist_to_binary(lists:join(Sep, Words)).

%% The value of the first a=NAME: line of LINES, <<>> when none (sdp.tcl's
%% Attr: a bare a=NAME is not one).
-spec attr(binary(), [line()]) -> binary().
attr(Name, Lines) ->
    N = byte_size(Name),
    case [V || {$a, <<P:N/binary, $:, V/binary>>} <- Lines, P == Name] of
	[V | _] -> V;
	[] -> <<>>
    end.

%%% The checks

%% ok when SDP is a description the gateway bridges: one audio m-section,
%% no video, with ICE credentials and a DTLS fingerprint (what Jingle's
%% ICE-UDP and XEP-0320 need), of a size the PBX is given (calls.tcl's
%% TooLarge, here over the SDP itself, and its MAX_CANDS).
-spec check(sdp()) -> ok | {error, binary()}.
check(#{session := Session, media := Media} = Sdp) ->
    Payloads = length([F || #{fmts := Fs} <- Media, F <- Fs, F /= <<>>]),
    Size = byte_size(encode(Sdp)),
    Cands = length([C || #{lines := Ls} <- Media, {$a, <<"candidate:", C/binary>>} <- Ls]),
    Kinds = [M || #{media := M} <- Media],
    Audio = length([a || <<"audio">> <- Kinds]),
    Other = [M || M <- Kinds, M /= <<"audio">>],
    {Ufrag, Pwd} = ice_credentials(Sdp),
    if Payloads > ?MAX_PAYLOADS ->
	    fmt("~B payload types (at most ~B)", [Payloads, ?MAX_PAYLOADS]);
       Size > ?MAX_SDP ->
	    fmt("a description of ~B bytes (at most ~B)", [Size, ?MAX_SDP]);
       Cands > ?MAX_CANDS ->
	    fmt("~B candidates (at most ~B)", [Cands, ?MAX_CANDS]);
       Media == [] ->
	    {error, <<"no media">>};
       Other /= [] ->
	    case hd(Other) of
		<<"video">> -> {error, <<"video is not bridged">>};
		_ -> {error, <<"only audio is bridged">>}
	    end;
       Audio /= 1 ->
	    {error, <<"one audio stream only">>};
       Ufrag == <<>>; Pwd == <<>> ->
	    {error, <<"no ICE (the profile must offer WebRTC media)">>};
       true ->
	    #{lines := Ls} = hd(Media),
	    case {attr(<<"fingerprint">>, Ls), attr(<<"fingerprint">>, Session)} of
		{<<>>, <<>>} ->
		    {error, <<"no DTLS fingerprint (the profile must offer DTLS-SRTP)">>};
		_ ->
		    ok
	    end
    end.

fmt(F, A) -> {error, iolist_to_binary(io_lib:format(F, A))}.

%% The ICE credentials of the first m-section, else of the session.
-spec ice_credentials(sdp()) -> {binary(), binary()}.
ice_credentials(#{session := Session, media := Media}) ->
    Ls = case Media of
	     [#{lines := L} | _] -> L;
	     [] -> []
	 end,
    {first_of([attr(<<"ice-ufrag">>, Ls), attr(<<"ice-ufrag">>, Session)]),
     first_of([attr(<<"ice-pwd">>, Ls), attr(<<"ice-pwd">>, Session)])}.

first_of([<<>>, B]) -> B;
first_of([A, _]) -> A.

%% true when SDP's audio m-section is ICE (the first m-section or the
%% session has credentials) and carries no candidate: the PBX has nowhere
%% to send anything (FreeSWITCH answers 488).
-spec lacks_candidates(sdp()) -> boolean().
lacks_candidates(#{media := Media} = Sdp) ->
    case [Ls || #{media := <<"audio">>, lines := Ls} <- Media] of
	[] ->
	    false;
	[Ls | _] ->
	    case ice_credentials(Sdp) of
		{<<>>, _} -> false;
		_ -> [x || {$a, <<"candidate:", _/binary>>} <- Ls] == []
	    end
    end.

%%% Candidates in

%% SDP with CANDS written into its audio m-section as a=candidate lines and
%% a=end-of-candidates (the offer says it holds them all: RFC 8840 is no
%% business of a peer that does not trickle), the default destination set
%% from them, the trickle ICE option dropped; a candidate the PBX may not
%% be sent to, or one with a control character, left out, and no more than
%% 32 kept. {error, no_usable_candidate} when the result is ICE with no
%% candidate left (lacks_candidates/1).
-spec with_candidates(sdp(), [binary()]) -> {ok, sdp()} | {error, no_usable_candidate}.
with_candidates(#{session := Session, media := Media}, Cands0) ->
    Cands = lists:sublist(
	      dedup([C || C <- Cands0, usable_candidate(C) == ok, not controls(C)]),
	      ?MAX_CANDS),
    Dest = default_of(Cands),
    Session1 = drop_trickle(Session),
    Media1 = with_candidates_in(Media, Cands, Dest),
    Sdp = #{session => Session1, media => Media1},
    case lacks_candidates(Sdp) of
	true -> {error, no_usable_candidate};
	false -> {ok, Sdp}
    end.

dedup(L) -> dedup(L, []).
dedup([], Acc) -> lists:reverse(Acc);
dedup([X | T], Acc) ->
    case lists:member(X, Acc) of
	true -> dedup(T, Acc);
	false -> dedup(T, [X | Acc])
    end.

with_candidates_in([#{media := <<"audio">>, lines := Ls} = S | Rest], Cands, Dest) ->
    Kept = drop_trickle([L || L <- Ls, not candidate_line(L)]),
    {S1, Ls1} = case Dest of
		    none -> {S, Kept};
		    {Addr, Port} -> at_destination(S, Kept, Addr, Port)
		end,
    Out = Ls1 ++ [{$a, <<"candidate:", C/binary>>} || C <- Cands]
	++ [{$a, <<"end-of-candidates">>}],
    [S1#{lines => Out} | Rest];
with_candidates_in([S | Rest], Cands, Dest) ->
    [S | with_candidates_in(Rest, Cands, Dest)];
with_candidates_in([], _, _) ->
    [].

candidate_line({$a, <<"candidate:", _/binary>>}) -> true;
candidate_line({$a, <<"end-of-candidates">>}) -> true;
candidate_line(_) -> false.

%% The m-line's port, every c= and a=rtcp: naming the default destination,
%% and a c= after the m-line when there is none.
at_destination(S, Ls, Addr, Port) ->
    Net = net(Addr),
    C = {$c, <<"IN ", Net/binary, " ", Addr/binary>>},
    Ls1 = [case L of
	       {$c, _} -> C;
	       {$a, <<"rtcp:", _/binary>>} ->
		   {$a, <<"rtcp:", Port/binary, " IN ", Net/binary, " ", Addr/binary>>};
	       _ -> L
	   end || L <- Ls],
    Ls2 = case [x || {$c, _} <- Ls1] of
	      [] -> [C | Ls1];
	      _ -> Ls1
	  end,
    {S#{port => Port}, Ls2}.

net(Addr) ->
    case binary:match(Addr, <<":">>) of
	nomatch -> <<"IP4">>;
	_ -> <<"IP6">>
    end.

%% a=ice-options lines without trickle, and none when nothing is left.
drop_trickle(Lines) ->
    lists:filtermap(
      fun({$a, <<"ice-options:", Opts/binary>>}) ->
	      case [O || O <- binary:split(Opts, <<" ">>, [global]),
			 O /= <<"trickle">>, O /= <<>>] of
		  [] -> false;
		  Kept -> {true, {$a, <<"ice-options:", (join(Kept, <<" ">>))/binary>>}}
	      end;
	 (_) ->
	      true
      end, Lines).

%% The address and port the default destination names: the first srflx
%% candidate of component 1, else the first host one (an mDNS name is no
%% address for the PBX), else the first relay, else the first of another
%% type; none for none.
-spec default_of([binary()]) -> {binary(), binary()} | none.
default_of(Cands) ->
    Ranked = lists:filtermap(fun default_rank/1, Cands),
    case lists:keysort(1, Ranked) of
	[{_, Dest} | _] -> Dest;
	[] -> none
    end.

default_rank(C) ->
    W = binary:split(C, <<" ">>, [global]),
    case W of
	[_, <<"1">>, Proto, _, Ip, Port, _, _ | _] ->
	    Local = suffix(lower(Ip), <<".local">>),
	    case lower(Proto) == <<"udp">> andalso not Local of
		true -> {true, {rank(type_of(W)), {Ip, Port}}};
		false -> false
	    end;
	_ ->
	    false
    end.

%% The word after the first "typ", <<>> when none.
type_of([<<"typ">>, T | _]) -> T;
type_of([_ | Rest]) -> type_of(Rest);
type_of([]) -> <<>>.

rank(<<"srflx">>) -> 0;
rank(<<"host">>) -> 1;
rank(<<"relay">>) -> 2;
rank(_) -> 3.

suffix(B, S) ->
    N = byte_size(B) - byte_size(S),
    N >= 0 andalso binary:part(B, N, byte_size(S)) == S.

lower(B) -> << <<(case C >= $A andalso C =< $Z of true -> C + 32; false -> C end)>> || <<C>> <= B >>.

%% ok when the candidate value CAND names an address the PBX may send its
%% STUN, DTLS and RTP to; else why not.
-spec usable_candidate(binary()) -> ok | {error, binary()}.
usable_candidate(Cand) ->
    case binary:split(Cand, <<" ">>, [global]) of
	[_, _, _, _, Ip, _, <<"typ">>, _ | _] -> usable_address(Ip);
	_ -> {error, <<"malformed">>}
    end.

%% ... and not at one of Own (inet addresses: the gateway's and the
%% PBX's, which a device has no business aiming the PBX's checks at).
-spec usable_candidate(binary(), [inet:ip_address()]) -> ok | {error, binary()}.
usable_candidate(Cand, Own) ->
    case usable_candidate(Cand) of
	ok ->
	    [_, _, _, _, Ip | _] = binary:split(Cand, <<" ">>, [global]),
	    case lists:member(parse_ip(Ip), [parse_ip(list_to_binary(inet:ntoa(A))) || A <- Own]) of
		true -> {error, <<"the gateway's or the PBX's own address">>};
		false -> ok
	    end;
	Err ->
	    Err
    end.

%% A device chooses these, so the PBX's own loopback, the unspecified
%% address, multicast, broadcast and link-local are refused, and a name (an
%% mDNS .local, or any other) is no literal address the PBX could check.
-spec usable_address(binary()) -> ok | {error, binary()}.
usable_address(Addr) ->
    case parse_ip(Addr) of
	error -> {error, <<"not an IP address">>};
	{4, [0 | _]} -> {error, <<"unspecified">>};
	{4, [127 | _]} -> {error, <<"loopback">>};
	{4, [A | _]} when A >= 224, A =< 239 -> {error, <<"multicast">>};
	{4, [A | _]} when A >= 240 -> {error, <<"reserved or broadcast">>};
	{4, [169, 254 | _]} -> {error, <<"link-local">>};
	{4, _} -> ok;
	{6, [0, 0, 0, 0, 0, 0, 0, 0]} -> {error, <<"unspecified">>};
	{6, [0, 0, 0, 0, 0, 0, 0, 1]} -> {error, <<"loopback">>};
	{6, [G | _]} when G >= 16#ff00 -> {error, <<"multicast">>};
	{6, [G | _]} when G band 16#ffc0 == 16#fe80 -> {error, <<"link-local">>};
	{6, _} -> ok
    end.

%% sip.tcl's parseIp: {4, Octets} or {6, Groups} for a literal address (in
%% brackets or not, a zone dropped, an IPv4-mapped one as IPv4), error for
%% anything else; a dotted quad with a leading zero is none (010 is 8 to
%% inet_aton, 10 to the eye).
parse_ip(Text0) ->
    Text1 = string:trim(Text0),
    Text2 = case re:run(Text1, <<"^\\[(.*)\\]$">>, [dollar_endonly, {capture, [1], binary}]) of
		{match, [In]} -> In;
		nomatch -> Text1
	    end,
    Text = re:replace(Text2, <<"%[^%]+$">>, <<>>, [dollar_endonly, {return, binary}]),
    case re:run(Text, <<"^(0|[1-9][0-9]{0,2})\\.(0|[1-9][0-9]{0,2})\\.(0|[1-9][0-9]{0,2})\\.(0|[1-9][0-9]{0,2})$">>,
		[dollar_endonly, {capture, all_but_first, binary}]) of
	{match, Os} ->
	    Octets = [binary_to_integer(O) || O <- Os],
	    case lists:all(fun(O) -> O =< 255 end, Octets) of
		true -> {4, Octets};
		false -> error
	    end;
	nomatch ->
	    case binary:match(Text, <<":">>) /= nomatch andalso
		re:run(Text, <<"^[0-9A-Fa-f:.]+$">>, [dollar_endonly]) /= nomatch of
		true -> parse_ip6(Text);
		false -> error
	    end
    end.

parse_ip6(Text0) ->
    case re:run(Text0, <<"^(.*:)([0-9]+\\.[0-9.]+)$">>, [dollar_endonly, {capture, all_but_first, binary}]) of
	{match, [Head, Quad]} ->
	    case parse_ip(Quad) of
		{4, [A, B, C, D]} ->
		    Text = case suffix(Head, <<"::">>) of
			       true -> Head;
			       false -> binary:part(Head, 0, byte_size(Head) - 1)
			   end,
		    groups(Text, [A * 256 + B, C * 256 + D]);
		_ ->
		    error
	    end;
	nomatch ->
	    groups(Text0, [])
    end.

groups(Text, Tail4) ->
    Parts = binary:split(binary:replace(Text, <<"::">>, <<"|">>, [global]), <<"|">>, [global]),
    case length(Parts) > 2 orelse binary:match(Text, <<":::">>) /= nomatch of
	true ->
	    error;
	false ->
	    try
		Gs = [hex_groups(P) || P <- Parts],
		Want = 8 - length(Tail4),
		All = case Gs of
			  [G] when length(G) == Want -> G;
			  [_] -> throw(bad);
			  [H, T] ->
			      Fill = Want - length(H) - length(T),
			      Fill >= 1 orelse throw(bad),
			      H ++ lists:duplicate(Fill, 0) ++ T
		      end ++ Tail4,
		case All of
		    [0, 0, 0, 0, 0, 16#ffff, X, Y] ->
			{4, [X bsr 8, X band 255, Y bsr 8, Y band 255]};
		    _ ->
			{6, All}
		end
	    catch throw:bad -> error
	    end
    end.

hex_groups(<<>>) -> [];
hex_groups(P) ->
    [case re:run(H, <<"^[0-9A-Fa-f]{1,4}$">>, [dollar_endonly]) of
	 {match, _} -> binary_to_integer(H, 16);
	 nomatch -> throw(bad)
     end || H <- binary:split(P, <<":">>, [global])].

%%% Candidates out

%% Each m-section's candidates with its ICE credentials (the section's,
%% else the session's) and its mid (else its media): what goes to the
%% device as transport-info, one {Mid, Ufrag, Pwd, Cand} each.
-spec candidates(sdp()) -> [{binary(), binary(), binary(), binary()}].
candidates(#{session := Session, media := Media}) ->
    SUfrag = attr(<<"ice-ufrag">>, Session),
    SPwd = attr(<<"ice-pwd">>, Session),
    lists:append(
      [begin
	   Ufrag = first_of([attr(<<"ice-ufrag">>, Ls), SUfrag]),
	   Pwd = first_of([attr(<<"ice-pwd">>, Ls), SPwd]),
	   Mid = first_of([attr(<<"mid">>, Ls), M]),
	   [{Mid, Ufrag, Pwd, C} || {$a, <<"candidate:", C/binary>>} <- Ls]
       end || #{media := M, lines := Ls} <- Media]).

%%% The mid

%% SDP whose audio m-section is named MID (its first a=mid replaced, or one
%% added), and the session's a=group lines naming it so: a peer that does
%% not echo the offer's a=mid (or names it otherwise) is answered on the
%% offer's content.
-spec with_mid(sdp(), binary()) -> sdp().
with_mid(#{session := Session, media := Media} = Sdp, Mid) ->
    {Media1, Old} = with_mid_in(Media, Mid),
    Session1 = case Old /= <<>> andalso Old /= Mid of
		   true -> [regroup(L, Old, Mid) || L <- Session];
		   false -> Session
	       end,
    Sdp#{session => Session1, media => Media1}.

with_mid_in([#{media := <<"audio">>, lines := Ls} = S | Rest], Mid) ->
    case lists:splitwith(fun(L) -> not is_mid(L) end, Ls) of
	{Before, [{$a, <<"mid:", Old/binary>>} | After]} ->
	    {[S#{lines => Before ++ [{$a, <<"mid:", Mid/binary>>} | After]} | Rest], Old};
	{_, []} ->
	    {[S#{lines => Ls ++ [{$a, <<"mid:", Mid/binary>>}]} | Rest], <<>>}
    end;
with_mid_in([S | Rest], Mid) ->
    {Rest1, Old} = with_mid_in(Rest, Mid),
    {[S | Rest1], Old};
with_mid_in([], _) ->
    {[], <<>>}.

is_mid({$a, <<"mid:", _/binary>>}) -> true;
is_mid(_) -> false.

%% The words of "a=group:..." equal to OLD replaced by MID.
regroup({$a, <<"group:", _/binary>>} = L, Old, Mid) ->
    Words = [case W of Old -> Mid; _ -> W end
	     || W <- binary:split(line(L), <<" ">>, [global])],
    <<"a=", V/binary>> = join(Words, <<" ">>),
    {$a, V};
regroup(L, _, _) ->
    L.
