%%%----------------------------------------------------------------------
%%% mod_asip_registrar: the SIP registrar of mod_asip, for its one peer
%%% (the PBX) per virtual host.
%%%
%%% Forked from ejabberd 26.09's mod_sip_registrar (Copyright (C) 2014-2026
%%% ProcessOne, GPL-2.0-or-later, as ejabberd and this module): the
%%% bindings, their expiry, 423, RFC 5626 flows with their keepalive and the
%%% monitor of a flow's connection are its code. What differs:
%%%
%%%   - one account may register per host: mod_asip's `peer`, with the
%%%     digest of mod_asip's `peer_password` (a plaintext secret in the
%%%     configuration, as a component's); ejabberd_auth is never asked, so
%%%     the XMPP passwords may stay SCRAM'ed and no XMPP account can
%%%     register;
%%%   - nonces prove themselves (upstream.patch beside this module):
%%%     "<unix time>.<random>.<HMAC-SHA256(shared key, realm, time,
%%%     random)>", refused when not minted here for the realm, challenged
%%%     again with stale=true when older than `nonce_ttl` (the digest
%%%     otherwise right);
%%%   - a digest is taken once: the registrar remembers, for nonce_ttl,
%%%     the highest nonce count each nonce was used with by the peer, and
%%%     refuses one not higher (a REGISTER replayed, RFC 2617 3.2.2), and
%%%     a REGISTER whose CSeq is not higher than its Call-ID's last (RFC
%%%     3261 10.3 step 7);
%%%   - its own Mnesia table (asip_session) and process, so it never meets
%%%     mod_sip's.
%%%
%%% This program is free software; you can redistribute it and/or
%%% modify it under the terms of the GNU General Public License as
%%% published by the Free Software Foundation; either version 2 of the
%%% License, or (at your option) any later version.
%%%----------------------------------------------------------------------
-module(mod_asip_registrar).
-behaviour(gen_server).

%% API
-export([start_link/0, request/2, find_sockets/1, find_sockets/2,
	 is_peer_socket/2, ping/1, check_auth/2, challenge/2,
	 make_nonce/2, check_nonce/2]).

%% gen_server callbacks
-export([init/1, handle_call/3, handle_cast/2, handle_info/2,
	 terminate/2, code_change/3]).

-include("logger.hrl").
-include_lib("esip/include/esip.hrl").

-define(CALL_TIMEOUT, timer:seconds(30)).
-define(DEFAULT_EXPIRES, 3600).
-define(MIN_EXPIRES, 60).
%% RFC 5626 flow keepalive, as mod_sip's defaults (flow_timeout_tcp/udp).
-define(FLOW_TIMEOUT_TCP, 120).
-define(FLOW_TIMEOUT_UDP, 29).

-record(asip_session, {us = {<<"">>, <<"">>} :: {binary(), binary()},
		       socket = #sip_socket{} :: #sip_socket{},
		       call_id = <<"">> :: binary(),
		       cseq = 0 :: non_neg_integer(),
		       timestamp = erlang:timestamp() :: erlang:timestamp(),
		       contact :: {binary(), #uri{}, [{binary(), binary()}]},
		       flow_tref :: reference() | undefined,
		       reg_tref = make_ref() :: reference(),
		       conn_mref = make_ref() :: reference(),
		       expires = 0 :: non_neg_integer()}).

%% nonces: {{User, Server}, Nonce} => {highest nonce count, when it is
%% forgotten (monotonic ms)}.
-record(state, {nonces = #{} :: #{{{binary(), binary()}, binary()} => {non_neg_integer(), integer()}}}).

%%%===================================================================
%%% API
%%%===================================================================
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

%% A REGISTER of the peer's, its digest already checked.
request(#sip{hdrs = Hdrs} = Req, SIPSock) ->
    {_, #uri{user = U, host = S}, _} = esip:get_hdr('to', Hdrs),
    LUser = jid:nodeprep(U),
    LServer = jid:nameprep(S),
    {PeerIP, _} = SIPSock#sip_socket.peer,
    US = {LUser, LServer},
    CallID = esip:get_hdr('call-id', Hdrs),
    CSeq = esip:get_hdr('cseq', Hdrs),
    Expires = esip:get_hdr('expires', Hdrs, ?DEFAULT_EXPIRES),
    Supported = esip:get_hdrs('supported', Hdrs),
    IsOutboundSupported = lists:member(<<"outbound">>, Supported),
    case esip:get_hdrs('contact', Hdrs) of
        [<<"*">>] when Expires == 0 ->
            case unregister_session(US, CallID, CSeq) of
		{ok, ContactsWithExpires} ->
		    ?INFO_MSG("mod_asip: ~ts@~ts unregistered from ~ts",
			      [LUser, LServer, inet_parse:ntoa(PeerIP)]),
		    Cs = prepare_contacts_to_send(ContactsWithExpires),
		    response(Req, 200, [{'contact', Cs}]);
		{error, Why} ->
		    error_response(Req, Why)
	    end;
        [{_, _URI, _Params}|_] = Contacts ->
	    ContactsWithExpires = make_contacts_with_expires(Contacts, Expires),
	    Expires1 = lists:max([E || {_, E} <- ContactsWithExpires]),
	    if Expires1 > 0, Expires1 < ?MIN_EXPIRES ->
		    response(Req, 423, [{'min-expires', ?MIN_EXPIRES}]);
	       true ->
		    case contacts_have_many_reg_id(Contacts) of
			true ->
			    (response(Req, 400, []))#sip{reason = <<"Multiple 'reg-id' parameter">>};
			false ->
			    case register_session(US, SIPSock, CallID, CSeq,
						  IsOutboundSupported,
						  ContactsWithExpires) of
				{ok, Res} ->
				    ?INFO_MSG("mod_asip: ~ts@~ts ~ts from ~ts",
					      [LUser, LServer, Res,
					       inet_parse:ntoa(PeerIP)]),
				    Cs = prepare_contacts_to_send(ContactsWithExpires),
				    Require = case need_ob_hdrs(Contacts, IsOutboundSupported) of
						  true -> [{'require', [<<"outbound">>]},
							   {'flow-timer', flow_timeout(SIPSock)}];
						  false -> []
					      end,
				    response(Req, 200, [{'contact', Cs}|Require]);
				{error, Why} ->
				    error_response(Req, Why)
			    end
		    end
            end;
	[] ->
	    case mnesia:dirty_read(asip_session, US) of
		[_|_] = Sessions ->
		    ContactsWithExpires =
			[{Contact, Es} || #asip_session{contact = Contact, expires = Es} <- Sessions],
		    Cs = prepare_contacts_to_send(ContactsWithExpires),
		    response(Req, 200, [{'contact', Cs}]);
		[] ->
		    error_response(Req, notfound)
	    end;
        _ ->
            response(Req, 400, [])
    end.

%% The peer's live bindings: {Socket, Contact URI} each, those whose
%% connection is gone left out.
find_sockets({U, S}) ->
    find_sockets(U, S).

find_sockets(U, S) ->
    [{Socket, URI}
     || #asip_session{contact = {_, URI, _}, socket = Socket}
	    <- mnesia:dirty_read(asip_session, {U, S}),
	socket_alive(Socket)].

%% Whether SIPSock is a connection a binding of the peer {U, S} was
%% registered over.
is_peer_socket(#sip_socket{pid = Pid, peer = Peer}, US) ->
    lists:any(fun({#sip_socket{pid = P, peer = Pr}, _}) -> P == Pid andalso Pr == Peer end,
	      find_sockets(US)).

ping(SIPSocket) ->
    call({ping, SIPSocket}).

%% The digest of the request's Authorization for the peer of the host the
%% To names: true, false, or stale (right, but its nonce too old).
check_auth(#sip{method = Method, hdrs = Hdrs, body = Body}, LServer) ->
    {_, #uri{user = User}, _} = esip:get_hdr('to', Hdrs),
    LUser = jid:nodeprep(User),
    Peer = mod_asip_opt:peer(LServer),
    Matching = [A || {_, Params} = A <- esip:get_hdrs('authorization', Hdrs),
		     esip:unquote(esip:get_param(<<"username">>, Params)) == LUser,
		     esip:unquote(esip:get_param(<<"realm">>, Params)) == LServer],
    case Matching of
	[{_, Params} = Auth|_] when LUser == Peer ->
	    Nonce = esip:unquote(esip:get_param(<<"nonce">>, Params)),
	    case esip:check_auth(Auth, Method, Body, mod_asip_opt:peer_password(LServer))
		andalso check_nonce(Nonce, LServer) of
		true -> first_use({LUser, LServer}, Nonce, nonce_count(Params), LServer);
		Res -> Res
	    end;
	_ ->
	    false
    end.

%% The nonce count of a digest (8 hex digits; 0 without qop).
nonce_count(Params) ->
    try binary_to_integer(esip:unquote(esip:get_param(<<"nc">>, Params)), 16)
    catch _:_ -> 0
    end.

%% true when the peer has not used Nonce with this count or a higher one.
first_use(US, Nonce, NC, LServer) ->
    call({nonce, {US, Nonce}, NC, mod_asip_opt:nonce_ttl(LServer)}) == true.

%% A Digest challenge of the host's realm with a fresh nonce.
challenge(LServer, Stale) ->
    {<<"Digest">>, [{<<"realm">>, esip:quote(LServer)},
		    {<<"qop">>, esip:quote(<<"auth">>)},
		    {<<"nonce">>, esip:quote(make_nonce(LServer, erlang:system_time(second)))}
		    | [{<<"stale">>, <<"true">>} || Stale]]}.

%% A nonce that proves itself: when it was minted, and for which realm, by
%% this server (any node of its cluster).
make_nonce(LServer, Time) ->
    TS = integer_to_binary(Time),
    R = binary:encode_hex(crypto:strong_rand_bytes(8), lowercase),
    <<TS/binary, $., R/binary, $., (nonce_mac(LServer, TS, R))/binary>>.

nonce_mac(LServer, TS, R) ->
    esip:hex_encode(crypto:mac(hmac, sha256, ejabberd_config:get_shared_key(),
			       [<<"mod_asip nonce:">>, LServer, $:, TS, $:, R])).

%% true for a nonce minted here for LServer within nonce_ttl, stale for an
%% older one, false for any other.
check_nonce(Nonce, LServer) ->
    try
	[TS, R, MAC] = binary:split(Nonce, <<".">>, [global]),
	Expected = nonce_mac(LServer, TS, R),
	true = byte_size(MAC) == byte_size(Expected) andalso crypto:hash_equals(MAC, Expected),
	Age = erlang:system_time(second) - binary_to_integer(TS),
	TTL = mod_asip_opt:nonce_ttl(LServer) div 1000,
	if Age < 0 -> false;
	   Age > TTL -> stale;
	   true -> true
	end
    catch _:_ ->
	    false
    end.

%%%===================================================================
%%% gen_server callbacks
%%%===================================================================
init([]) ->
    process_flag(trap_exit, true),
    ejabberd_mnesia:create(?MODULE, asip_session,
			   [{ram_copies, [node()]},
			    {type, bag},
			    {attributes, record_info(fields, asip_session)},
			    {index, [conn_mref, socket]}]),
    {ok, #state{}}.

handle_call({write, Sessions, Supported}, _From, State) ->
    {reply, write_session(Sessions, Supported), State};
handle_call({delete, US, CallID, CSeq}, _From, State) ->
    {reply, delete_session(US, CallID, CSeq), State};
handle_call({ping, SIPSocket}, _From, State) ->
    {reply, process_ping(SIPSocket), State};
handle_call({nonce, Key, NC, TTL}, _From, #state{nonces = Nonces} = State) ->
    Now = erlang:monotonic_time(millisecond),
    Live = maps:filter(fun(_, {_, Until}) -> Until > Now end, Nonces),
    case maps:find(Key, Live) of
	{ok, {Seen, _}} when NC =< Seen ->
	    {reply, false, State#state{nonces = Live}};
	{ok, {_, Until}} ->
	    {reply, true, State#state{nonces = Live#{Key => {NC, Until}}}};
	error ->
	    {reply, true, State#state{nonces = Live#{Key => {NC, Now + TTL}}}}
    end;
handle_call(Request, From, State) ->
    ?WARNING_MSG("Unexpected call from ~p: ~p", [From, Request]),
    {noreply, State}.

handle_cast(Msg, State) ->
    ?WARNING_MSG("Unexpected cast: ~p", [Msg]),
    {noreply, State}.

handle_info({timeout, TRef, US}, State) ->
    delete_expired_session(US, TRef),
    {noreply, State};
handle_info({'DOWN', MRef, process, _Pid, _Reason}, State) ->
    case mnesia:dirty_index_read(asip_session, MRef, #asip_session.conn_mref) of
	[Session] ->
	    mnesia:dirty_delete_object(Session);
	_ ->
	    ok
    end,
    {noreply, State};
handle_info(Info, State) ->
    ?WARNING_MSG("Unexpected info: ~p", [Info]),
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

%%%===================================================================
%%% Internal functions
%%%===================================================================
response(Req, Status, Hdrs) ->
    esip:make_response(Req, #sip{type = response, status = Status, hdrs = Hdrs},
		       esip:make_tag()).

error_response(Req, Why) ->
    {Status, Reason} = make_status(Why),
    (response(Req, Status, []))#sip{reason = Reason}.

%% (The table is this node's own, so are the connections; a UDP binding's
%% process is the listener's.)
socket_alive(#sip_socket{pid = Pid}) ->
    is_process_alive(Pid).

register_session(US, SIPSocket, CallID, CSeq, IsOutboundSupported,
		 ContactsWithExpires) ->
    Sessions = [#asip_session{us = US,
			      socket = SIPSocket,
			      call_id = CallID,
			      cseq = CSeq,
			      timestamp = erlang:timestamp(),
			      contact = Contact,
			      expires = Expires}
		|| {Contact, Expires} <- ContactsWithExpires],
    call({write, Sessions, IsOutboundSupported}).

unregister_session(US, CallID, CSeq) ->
    call({delete, US, CallID, CSeq}).

write_session([#asip_session{us = {U, S} = US}|_] = NewSessions,
	      IsOutboundSupported) ->
    PrevSessions = mnesia:dirty_read(asip_session, US),
    Res = lists:foldl(
	    fun(_, {error, _} = Err) ->
		    Err;
	       (#asip_session{call_id = CallID,
			      expires = Expires,
			      cseq = CSeq} = Session, {Add, Del}) ->
		    case find_session(Session, PrevSessions, IsOutboundSupported) of
			{ok, _Type, #asip_session{call_id = CallID, cseq = PrevCSeq}}
			  when PrevCSeq >= CSeq ->
			    {error, cseq_out_of_order};
			{ok, _Type, PrevSession} when Expires == 0 ->
			    {Add, [PrevSession|Del]};
			{ok, _Type, PrevSession} ->
			    {[Session|Add], [PrevSession|Del]};
			{error, notfound} when Expires == 0 ->
			    {error, notfound};
			{error, notfound} ->
			    {[Session|Add], Del}
		    end
	    end, {[], []}, NewSessions),
    case Res of
	{error, Why} ->
	    {error, Why};
	{AddSessions, DelSessions} ->
	    MaxSessions = ejabberd_sm:get_max_user_sessions(U, S),
	    AllSessions = AddSessions ++ PrevSessions -- DelSessions,
	    if length(AllSessions) > MaxSessions ->
		    {error, too_many_sessions};
	       true ->
		    lists:foreach(fun delete_session/1, DelSessions),
		    lists:foreach(
		      fun(Session) ->
			      mnesia:dirty_write(set_monitor_and_timer(Session, IsOutboundSupported))
		      end, AddSessions),
		    case {AllSessions, AddSessions} of
			{[], _} -> {ok, unregister};
			{_, []} -> {ok, unregister};
			_ -> {ok, register}
		    end
	    end
    end.

delete_session(US, CallID, CSeq) ->
    case mnesia:dirty_read(asip_session, US) of
	[_|_] = Sessions ->
	    case lists:all(
		   fun(S) when S#asip_session.call_id == CallID,
			   S#asip_session.cseq >= CSeq ->
			   false;
		      (_) ->
			   true
		   end, Sessions) of
		true ->
		    {ok, [begin delete_session(Session), {Contact, 0} end
			  || #asip_session{contact = Contact} = Session <- Sessions]};
		false ->
		    {error, cseq_out_of_order}
	    end;
	[] ->
	    {error, notfound}
    end.

delete_expired_session(US, TRef) ->
    lists:foreach(
      fun(#asip_session{reg_tref = T1, flow_tref = T2} = Session)
	    when T1 == TRef; T2 == TRef ->
	      if T2 /= undefined -> close_socket(Session);
		 true -> ok
	      end,
	      delete_session(Session);
	 (_) ->
	      ok
      end, mnesia:dirty_read(asip_session, US)).

to_integer(Bin, Min, Max) ->
    case catch binary_to_integer(Bin) of
        N when is_integer(N), N >= Min, N =< Max -> {ok, N};
        _ -> error
    end.

call(Msg) ->
    case catch gen_server:call(?MODULE, Msg, ?CALL_TIMEOUT) of
	{'EXIT', Why} -> {error, Why};
	Reply -> Reply
    end.

make_contacts_with_expires(Contacts, Expires) ->
    lists:map(
      fun({Name, URI, Params}) ->
	      E1 = case to_integer(esip:get_param(<<"expires">>, Params), 0, (1 bsl 32)-1) of
		       {ok, E} -> E;
		       _ -> Expires
		   end,
	      {{Name, URI, lists:keydelete(<<"expires">>, 1, Params)}, E1}
      end, Contacts).

prepare_contacts_to_send(ContactsWithExpires) ->
    [{Name, URI, esip:set_param(<<"expires">>, integer_to_binary(Expires), Params)}
     || {{Name, URI, Params}, Expires} <- ContactsWithExpires].

contacts_have_many_reg_id(Contacts) ->
    length([P || {_, _, P} <- Contacts, get_ob_params(P) /= error]) > 1.

find_session(#asip_session{contact = {_, URI, Params}}, Sessions, IsOutboundSupported) ->
    case IsOutboundSupported andalso get_ob_params(Params) of
	{InstanceID, RegID} ->
	    find_session_by_ob({InstanceID, RegID}, Sessions);
	_ ->
	    find_session_by_uri(URI, Sessions)
    end.

find_session_by_ob(OB, [#asip_session{contact = {_, _, Params}} = Session|Sessions]) ->
    case get_ob_params(Params) of
	OB -> {ok, flow, Session};
	_ -> find_session_by_ob(OB, Sessions)
    end;
find_session_by_ob(_, []) ->
    {error, notfound}.

find_session_by_uri(URI1, [#asip_session{contact = {_, URI2, _}} = Session|Sessions]) ->
    case cmp_uri(URI1, URI2) of
	true -> {ok, normal, Session};
	false -> find_session_by_uri(URI1, Sessions)
    end;
find_session_by_uri(_, []) ->
    {error, notfound}.

cmp_uri(#uri{user = U, host = H, port = P}, #uri{user = U, host = H, port = P}) ->
    true;
cmp_uri(_, _) ->
    false.

make_status(notfound) -> {404, esip:reason(404)};
make_status(cseq_out_of_order) -> {500, <<"CSeq is Out of Order">>};
make_status(too_many_sessions) -> {503, <<"Too Many Registered Sessions">>};
make_status(_) -> {500, esip:reason(500)}.

get_ob_params(Params) ->
    case esip:get_param(<<"+sip.instance">>, Params) of
	<<>> ->
	    error;
	InstanceID ->
	    case to_integer(esip:get_param(<<"reg-id">>, Params), 0, (1 bsl 32)-1) of
		{ok, RegID} -> {InstanceID, RegID};
		error -> error
	    end
    end.

need_ob_hdrs(Contacts, IsOutboundSupported) ->
    IsOutboundSupported andalso
	lists:any(fun({_, _, Params}) -> get_ob_params(Params) /= error end, Contacts).

flow_timeout(#sip_socket{type = udp}) -> ?FLOW_TIMEOUT_UDP;
flow_timeout(_) -> ?FLOW_TIMEOUT_TCP.

set_monitor_and_timer(#asip_session{socket = #sip_socket{type = Type, pid = Pid} = SIPSock,
				    conn_mref = MRef,
				    expires = Expires,
				    contact = {_, _, Params}} = Session,
		      IsOutboundSupported) ->
    Session1 = Session#asip_session{reg_tref = set_timer(Session, Expires)},
    case IsOutboundSupported andalso get_ob_params(Params) of
	{_, _} ->
	    FlowTRef = set_timer(Session1, flow_timeout(SIPSock)),
	    NewMRef = if Type == udp -> MRef;
			 true -> erlang:monitor(process, Pid)
		      end,
	    Session1#asip_session{conn_mref = NewMRef, flow_tref = FlowTRef};
	_ ->
	    Session1
    end.

set_timer(#asip_session{us = US}, Timeout) ->
    erlang:start_timer(Timeout * 1000, self(), US).

close_socket(#asip_session{socket = #sip_socket{type = udp}}) ->
    ok;
close_socket(#asip_session{socket = SIPSocket}) ->
    esip_socket:close(SIPSocket).

delete_session(#asip_session{reg_tref = RegTRef, flow_tref = FlowTRef, conn_mref = MRef} = Session) ->
    misc:cancel_timer(RegTRef),
    misc:cancel_timer(FlowTRef),
    catch erlang:demonitor(MRef, [flush]),
    mnesia:dirty_delete_object(Session).

process_ping(SIPSocket) ->
    ErrResponse = if SIPSocket#sip_socket.type == udp -> pang;
		     true -> drop
		  end,
    lists:foldl(
      fun(#asip_session{flow_tref = TRef} = Session, _) when TRef /= undefined ->
	      erlang:cancel_timer(TRef),
	      mnesia:dirty_delete_object(Session),
	      NewTRef = set_timer(Session, flow_timeout(SIPSocket)),
	      mnesia:dirty_write(Session#asip_session{flow_tref = NewTRef}),
	      pong;
	 (_, Acc) ->
	      Acc
      end, ErrResponse,
      mnesia:dirty_index_read(asip_session, SIPSocket, #asip_session.socket)).
