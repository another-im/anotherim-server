%%% mod_client_access: XEP-0494 Client Access Management (urn:xmpp:cam:0,
%%% version 0.1.0 of 2024-09-17) for the user's own account: what has
%%% access to it, and ending that access.
%%%
%%%   iq get <list xmlns='urn:xmpp:cam:0'/>   (to the account's bare JID)
%%%     -> <clients><client id type connected>
%%%          <first-seen/>? <last-seen/>? <auth>…</auth> <permission status/>
%%%          <user-agent><software/>?<device/>?<uri/>?</user-agent>?
%%%          <session xmlns='https://ns.another.im/client-access/0' resource ip? state since conn?/>*
%%%          <push xmlns='https://ns.another.im/client-access/0' service/>*
%%%        </client>…</clients>
%%%   iq set <revoke xmlns='urn:xmpp:cam:0' id='…'/>   -> empty result
%%%
%%% A client is, in order of what is known of it:
%%%   - a SASL2 (XEP-0388) user agent: its <user-agent id/> names one
%%%     installation, so its sessions, its FAST tokens (XEP-0484, the
%%%     release's mod_auth_fast, which keys them by the id's SHA-256) and
%%%     the push registrations its sessions made are one client, id
%%%     "c" + a hash of the account and the agent id's SHA-256;
%%%   - a session without a user agent (legacy SASL): only while it lives,
%%%     id "s" + a hash of its resource and its session's time;
%%%   - FAST tokens no session of this module has seen (issued before it
%%%     ran): their agent hash's "c" id;
%%%   - a push registration (XEP-0357, mod_push's, mod_apush's alike) no
%%%     listed client made: id "p" + a hash of the registration.
%%%
%%% A user agent's clients are remembered (db_type: one Mnesia record per
%%% account, replicated over a cluster, or one SQL row per client) for
%%% keep_for after they were last seen: the
%%% software and device names the agent gave, the caps node (XEP-0115) its
%%% first presence carried, first and last seen, how it signed in
%%% (password, grant), its push registrations, its last resource and, only
%%% with store_ip, its last address. A live session's address is
%%% ejabberd's own session record's and is always listed.
%%%
%%% Revoke deletes the client's FAST tokens, its push registrations and
%%% what is remembered of it, answers, and then ends its sessions: a live
%%% one gets a <policy-violation/> stream error, a hibernated one (XEP-0198,
%%% waiting for resumption) is ended without being resumable. So it can
%%% come back only by signing in with the password again. The XEP answers
%%% a client that signed in with the password `password-reset-required`
%%% instead (only a password change keeps it out); this module ends its
%%% session all the same and answers success, which is what an "End
%%% session" button means. The README says so.
%%%
%%% A new password (the hook set_password, run once it is stored) ends
%%% every other client of the account the same way, whoever changed it;
%%% the session that asked for it stays, with its push registration.
%%%
%%% Only the account's owner is answered: an iq from anyone else is
%%% refused forbidden. The account's disco#info, asked by the owner,
%%% lists urn:xmpp:cam:0.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_client_access).
-behaviour(gen_mod).
-protocol({xep, 494, '0.1.0', '26.09', "complete", "own account only"}).

-export([start/2, stop/1, reload/3, depends/2, mod_opt_type/1, mod_options/1, mod_doc/0]).
-export([process_iq/1, decode_iq_subel/1, disco_sm_features/5, remove_user/2,
	 set_password/2, password_changed/2]).
-export([c2s_stream_started/2, c2s_handle_sasl2_inline/1, c2s_handle_recv/3, c2s_auth_result/3, c2s_session_opened/1, c2s_copy_session/2,
	 c2s_session_resumed/1, c2s_session_pending/1, c2s_self_presence/1,
	 c2s_handle_cast/2, c2s_handle_info/2, c2s_terminated/2]).

-include_lib("xmpp/include/xmpp.hrl").
-include("logger.hrl").
-include("ejabberd_sql_pt.hrl").

-ifdef(TEST).
-compile([export_all, nowarn_export_all]).
-endif.

-define(NS, <<"urn:xmpp:cam:0">>).
%% Our extension of each <client/>, in https://ns.another.im/client-access/0
%% (libtacky 1.3 on; libtacky 1.2.x's urn:tacky:client-access:0, deprecated
%% since 2026-11-21, is no longer sent).
-define(NS_TACKY, <<"https://ns.another.im/client-access/0">>).
%% mod_auth_fast's key of a user agent per mechanism: the letter, then
%% the agent id's SHA-256 (its ua_hash/2).
-define(FAST_PREFIXES, [<<"N">>, <<"U">>, <<"E">>, <<"P">>]).

-record(client_access, {us = {<<>>, <<>>} :: {binary(), binary()},
			clients = #{} :: #{binary() => map()}}).
%% When this node heard that the account's password was changed (ms).
-record(cam_password_changed, {us = {<<>>, <<>>} :: {binary(), binary()}, at = 0 :: integer()}).

%%--------------------------------------------------------------------
%% gen_mod
%%--------------------------------------------------------------------
start(Host, Opts) ->
    init_store(Host, gen_mod:get_opt(db_type, Opts)),
    ejabberd_mnesia:create(?MODULE, cam_password_changed,
			   [{ram_copies, [node()]}, {local_content, true},
			    {attributes, record_info(fields, cam_password_changed)}]),
    {ok, [{iq_handler, ejabberd_sm, ?NS, process_iq},
	  {hook, disco_sm_features, disco_sm_features, 50},
	  {hook, c2s_stream_started, c2s_stream_started, 50},
	  %% after mod_auth_fast's (10), which gives the token
	  {hook, c2s_handle_sasl2_inline, c2s_handle_sasl2_inline, 90},
	  {hook, c2s_handle_recv, c2s_handle_recv, 50},
	  {hook, c2s_auth_result, c2s_auth_result, 50},
	  {hook, c2s_session_opened, c2s_session_opened, 50},
	  {hook, c2s_copy_session, c2s_copy_session, 50},
	  {hook, c2s_session_resumed, c2s_session_resumed, 50},
	  {hook, c2s_session_pending, c2s_session_pending, 50},
	  {hook, c2s_self_presence, c2s_self_presence, 50},
	  %% before mod_push's (50), which ends the chain for its enable
	  {hook, c2s_handle_cast, c2s_handle_cast, 40},
	  {hook, c2s_handle_info, c2s_handle_info, 50},
	  {hook, c2s_terminated, c2s_terminated, 50},
	  {hook, remove_user, remove_user, 50},
	  %% after mod_auth_fast's (50): no token brings an ended session back
	  {hook, set_password, set_password, 60}]}.

stop(_Host) ->
    ok.

reload(_Host, _NewOpts, _OldOpts) ->
    ok.

depends(_Host, _Opts) ->
    [{mod_auth_fast, soft}, {mod_push, soft}].

mod_opt_type(keep_for) -> econf:either(econf:int(0, 0), econf:timeout(second));
mod_opt_type(store_ip) -> econf:bool();
mod_opt_type(db_type) -> econf:enum([mnesia, sql]).

mod_options(Host) ->
    [{keep_for, 30 * 86400 * 1000}, {store_ip, false}, {db_type, ejabberd_option:default_db(Host)}].

mod_doc() ->
    #{desc => ["XEP-0494 Client Access Management for the user's own account: "
	       "sessions, FAST tokens and push registrations listed and revoked "
	       "(ejabberd/modules/mod_client_access)."],
      opts => [{keep_for, #{value => "timeout()",
			    desc => "How long a client is remembered after it was last seen. "
				    "The default is 30 days, mod_auth_fast's token lifetime; 0 remembers nothing."}},
	       {store_ip, #{value => "true | false",
			    desc => "Whether a remembered client keeps the address it last came from. "
				    "A live session's is listed either way. The default is false."}},
	       {db_type, #{value => "mnesia | sql",
			   desc => "Where the clients are remembered. The default is 'default_db'."}}]}.

keep_for(Host) ->
    gen_mod:get_module_opt(Host, ?MODULE, keep_for) div 1000.

store_ip(Host) ->
    gen_mod:get_module_opt(Host, ?MODULE, store_ip).

%%--------------------------------------------------------------------
%% The account's disco#info, for its owner
%%--------------------------------------------------------------------
disco_sm_features({error, _} = Acc, _From, _To, _Node, _Lang) ->
    Acc;
disco_sm_features(Acc, #jid{luser = U, lserver = S}, #jid{luser = U, lserver = S}, <<>>, _Lang) ->
    Features = case Acc of
		   {result, Fs} -> Fs;
		   empty -> []
	       end,
    {result, [?NS | Features]};
disco_sm_features(Acc, _From, _To, _Node, _Lang) ->
    Acc.

%%--------------------------------------------------------------------
%% The requests
%%--------------------------------------------------------------------
%% The xmpp codec knows nothing of urn:xmpp:cam:0; gen_iq_handler would
%% answer bad-request itself.
decode_iq_subel(El) ->
    El.

process_iq(#iq{from = #jid{luser = U, lserver = S}, to = #jid{luser = U, lserver = S},
	       type = Type, sub_els = [El], lang = Lang} = IQ) when U /= <<>> ->
    case {Type, El} of
	{get, #xmlel{name = <<"list">>}} ->
	    xmpp:make_iq_result(IQ, render(clients(U, S)));
	{set, #xmlel{name = <<"revoke">>}} ->
	    case fxml:get_tag_attr_s(<<"id">>, El) of
		<<>> ->
		    xmpp:make_error(IQ, xmpp:err_bad_request(<<"The revoke names no client">>, Lang));
		Id ->
		    revoke(IQ, U, S, Id)
	    end;
	_ ->
	    xmpp:make_error(IQ, xmpp:err_bad_request(<<"Unknown request">>, Lang))
    end;
process_iq(#iq{lang = Lang} = IQ) ->
    xmpp:make_error(IQ, xmpp:err_forbidden(<<"Only the account's owner manages its clients">>, Lang)).

revoke(#iq{lang = Lang} = IQ, U, S, Id) ->
    case [C || #{id := I} = C <- clients(U, S), I == Id] of
	[] ->
	    xmpp:make_error(IQ, xmpp:err_item_not_found(<<"No such client">>, Lang));
	[#{ua := Sha, push := Push, sessions := Sessions}] ->
	    Sha /= undefined andalso del_fast(U, S, Sha),
	    [mod_push:delete_session(U, S, PushId) || {PushId, _} <- Push],
	    forget(U, S, Id),
	    ?INFO_MSG("~ts@~ts revoked client ~ts (~B session(s), ~B push registration(s))",
		      [U, S, Id, length(Sessions), length(Push)]),
	    %% the answer first: the asking session may be one of them
	    ejabberd_router:route(xmpp:make_iq_result(IQ)),
	    [ejabberd_cluster:send(Pid, {cam_revoke, Lang}) || #{pid := Pid} <- Sessions],
	    ignore
    end.

%%--------------------------------------------------------------------
%% A new password: every other client is out
%%--------------------------------------------------------------------
%% The hook runs in the process that changed the password: for a client's
%% own change (XEP-0077) its session's, which stays. Any other, such as an
%% administrator's or a link's, is no session of the account: all go.
%% mod_auth_fast has dropped the tokens. The sessions end even if the
%% registrations cannot be read.
%%
%% A client that was signing in with the old password or a token at that
%% moment has no session yet, and SASL2 reads the stored password as the
%% stream begins. So each node notes when it heard of the change, by its own
%% clock, and what signs in, is given a token, opens a session or takes one
%% over on a stream from before is sent away (stale/2): one with the new
%% password too, once, and it is in with its next stream.
set_password(User, Server) ->
    {U, S} = {jid:nodeprep(User), jid:nameprep(Server)},
    _ = ejabberd_cluster:multicall(?MODULE, password_changed, [U, S]),
    {Mine, Others} = lists:partition(fun(Info) -> proplists:get_value(pid, Info) == self() end,
				     [Info || {_, Info} <- ejabberd_sm:get_user_info(U, S)]),
    Ids = [Id || Info <- Mine, #{id := Id} <- [proplists:get_value(cam, Info)]],
    try
	%% again: one may have been given since mod_auth_fast dropped them
	Fast = fast_mod(S),
	Fast == undefined orelse Fast:del_tokens(S, U),
	Kept = maps:with(Ids, stored(U, S, now_s())),
	KeptPush = [proplists:get_value(push_id, Info) || Info <- Mine]
	    ++ lists:append([maps:get(push, C, []) || C <- maps:values(Kept)]),
	[mod_push:delete_session(U, S, PushId) || {PushId, _} <- pushes(U, S), not lists:member(PushId, KeptPush)],
	change(U, S, fun(Clients) -> maps:with(Ids, Clients) end)
    after
	?INFO_MSG("The password of ~ts@~ts was changed: ~B other session(s) end", [U, S, length(Others)]),
	[ejabberd_cluster:send(proplists:get_value(pid, Info), cam_password_changed) || Info <- Others]
    end,
    ok.

%% On every node.
password_changed(U, S) ->
    mnesia:dirty_write(#cam_password_changed{us = {U, S}, at = erlang:system_time(millisecond)}).

%% Whether this stream began before the account's password was changed.
stale(User, #{cam_stream := Began, lserver := S}) ->
    case mnesia:dirty_read(cam_password_changed, {jid:nodeprep(User), S}) of
	[#cam_password_changed{at = At}] -> Began =< At;
	[] -> false
    end;
stale(_User, _State) ->
    false.

end_stale(#{jid := #jid{luser = U}} = State) ->
    stale(U, State) andalso ejabberd_cluster:send(self(), cam_password_changed),
    State.

%%--------------------------------------------------------------------
%% What has access: the clients, as maps
%%--------------------------------------------------------------------
%% #{id, type, connected, first, last, auth, software, device, uri, ua,
%%   sessions => [#{resource, ip, state, since, conn, pid, push_id}],
%%   push => [{PushId, Service}], fast}
clients(U, S) ->
    Now = now_s(),
    Stored = stored(U, S, Now),
    Live = lists:foldl(fun(Session, Acc) -> add_session(U, S, Session, Stored, Acc) end,
		       [], ejabberd_sm:get_user_info(U, S)),
    LiveIds = [Id || #{id := Id} <- Live],
    Remembered = [entry(Id, C, []) || {Id, C} <- lists:keysort(1, maps:to_list(Stored)),
				       not lists:member(Id, LiveIds)],
    Known = Live ++ Remembered,
    WithFast = [C#{fast => Sha /= undefined andalso has_fast(U, S, Sha)} || #{ua := Sha} = C <- Known],
    KnownShas = [Sha || #{ua := Sha} <- Known, Sha /= undefined],
    Orphans = [(entry(client_id(U, S, Sha), #{ua => Sha, first => Created}, []))#{fast => true}
	       || {Sha, Created} <- fast_orphans(U, S, Now), not lists:member(Sha, KnownShas)],
    All = attach_push(pushes(U, S), WithFast ++ Orphans, U, S),
    [finish(C, Now) || C <- All].

%% One live session of ejabberd_sm:get_user_info/2.
add_session(U, S, {Resource, Info}, Stored, Acc) ->
    {Ts, Pid} = {proplists:get_value(ts, Info), proplists:get_value(pid, Info)},
    Cam = case proplists:get_value(cam, Info) of
	      #{id := _} = C -> C;
	      _ -> #{id => session_id(U, S, Resource, Ts), ua => undefined, auth => [],
		     since => ts_s(Ts)}
	  end,
    Session = #{resource => Resource,
		ip => proplists:get_value(ip, Info),
		conn => proplists:get_value(conn, Info),
		state => case proplists:get_value(cam_pending, Info) of
			     undefined -> online;
			     _ -> hibernated
			 end,
		pending => proplists:get_value(cam_pending, Info),
		since => maps:get(since, Cam),
		pid => Pid,
		push_id => proplists:get_value(push_id, Info)},
    Id = maps:get(id, Cam),
    case lists:partition(fun(#{id := I}) -> I == Id end, Acc) of
	{[Entry], Rest} ->
	    [Entry#{sessions => maps:get(sessions, Entry) ++ [Session]} | Rest];
	{[], _} ->
	    Known = maps:filter(fun(_, V) -> V /= undefined end, maps:with([ua, software, device, uri], Cam)),
	    Base = maps:merge(maps:get(Id, Stored, #{}), Known),
	    Auth = lists:usort(maps:get(auth, Base, []) ++ maps:get(auth, Cam, [])),
	    Acc ++ [entry(Id, Base#{auth => Auth, first => min_first(Base, Cam)}, [Session])]
    end.

min_first(Stored, #{since := Since}) ->
    min(maps:get(first, Stored, Since), Since).

entry(Id, C, Sessions) ->
    #{id => Id, ua => maps:get(ua, C, undefined),
      software => maps:get(software, C, undefined), device => maps:get(device, C, undefined),
      uri => maps:get(uri, C, undefined), auth => maps:get(auth, C, []),
      first => maps:get(first, C, undefined), last => maps:get(last, C, undefined),
      ip => maps:get(ip, C, undefined), push_ids => maps:get(push, C, []),
      sessions => Sessions, push => [], fast => false}.

%% Each registration to the client whose session made it (the session's
%% push_id, mod_push's), else to the remembered client that made it, else
%% a client of its own.
attach_push(Pushes, Clients, U, S) ->
    lists:foldl(
      fun({PushId, _} = P, Acc) ->
	      Owner = fun(#{sessions := Ss, push_ids := Ids}) ->
			      lists:any(fun(#{push_id := I}) -> I == PushId end, Ss)
				  orelse lists:member(PushId, Ids)
		      end,
	      case lists:splitwith(fun(C) -> not Owner(C) end, Acc) of
		  {Before, [C | After]} ->
		      Before ++ [C#{push => maps:get(push, C) ++ [P]} | After];
		  {_, []} ->
		      Acc ++ [(entry(push_id(U, S, PushId), #{first => ts_s(PushId)}, []))#{push => [P]}]
	      end
      end, Clients, Pushes).

%% type, connected, last, permission
finish(#{sessions := Sessions, auth := Auth, fast := Fast, push := Push} = C, Now) ->
    Connected = Sessions /= [],
    Last = case Sessions of
	       [] -> maps:get(last, C);
	       _ -> case lists:all(fun(#{state := St}) -> St == hibernated end, Sessions) of
			true -> lists:max([P || #{pending := P} <- Sessions]);
			false -> Now
		    end
	   end,
    Auth1 = [fast || Fast] ++ Auth,
    Permission = if Connected; Fast -> unrestricted;
		    Auth1 == [] andalso Push /= [] -> restricted;
		    true -> case lists:member(password, Auth1) of
				true -> unrestricted;
				false when Auth1 == [grant] -> normal;
				false -> unrestricted
			    end
		 end,
    C#{type => case Connected of true -> session; false -> access end,
       connected => Connected, last => Last, auth => Auth1, permission => Permission}.

%%--------------------------------------------------------------------
%% Rendering
%%--------------------------------------------------------------------
render(Clients) ->
    #xmlel{name = <<"clients">>, attrs = [{<<"xmlns">>, ?NS}],
	   children = [client_el(C) || C <- Clients]}.

client_el(#{id := Id, type := Type, connected := Connected, auth := Auth,
	    permission := Permission, sessions := Sessions, push := Push} = C) ->
    Time = fun(_, undefined) -> [];
	      (Name, T) -> [#xmlel{name = Name, children = [{xmlcdata, rfc3339(T)}]}]
	   end,
    Text = fun(_, undefined) -> [];
	      (Name, V) -> [#xmlel{name = Name, children = [{xmlcdata, V}]}]
	   end,
    Agent = Text(<<"software">>, maps:get(software, C)) ++ Text(<<"uri">>, maps:get(uri, C))
	++ Text(<<"device">>, maps:get(device, C)),
    #xmlel{name = <<"client">>,
	   attrs = [{<<"connected">>, atom_to_binary(Connected)}, {<<"id">>, Id},
		    {<<"type">>, atom_to_binary(Type)}],
	   children = Time(<<"first-seen">>, maps:get(first, C))
	   ++ Time(<<"last-seen">>, maps:get(last, C))
	   ++ [#xmlel{name = <<"auth">>, children = [#xmlel{name = atom_to_binary(A)} || A <- Auth]},
	       #xmlel{name = <<"permission">>, attrs = [{<<"status">>, atom_to_binary(Permission)}]}]
	   ++ [#xmlel{name = <<"user-agent">>, children = Agent} || Agent /= []]
	   ++ [session_el(Ss) || Ss <- Sessions]
	   ++ [#xmlel{name = <<"push">>, attrs = [{<<"xmlns">>, ?NS_TACKY}, {<<"service">>, Service}]}
	       || {_, Service} <- Push]
	   ++ [#xmlel{name = <<"last-address">>, attrs = [{<<"xmlns">>, ?NS_TACKY},
							   {<<"ip">>, maps:get(ip, C)}]}
	       || Sessions == [], maps:get(ip, C) /= undefined]}.

session_el(#{resource := R, ip := IP, state := State, since := Since, conn := Conn}) ->
    #xmlel{name = <<"session">>,
	   attrs = [{<<"xmlns">>, ?NS_TACKY}, {<<"resource">>, R}]
	   ++ [{<<"ip">>, ip(IP)} || ip(IP) /= undefined]
	   ++ [{<<"state">>, atom_to_binary(State)}, {<<"since">>, rfc3339(Since)}]
	   ++ [{<<"conn">>, atom_to_binary(Conn)} || is_atom(Conn), Conn /= undefined]}.

ip({{0, 0, 0, 0, 0, 16#ffff, AB, CD}, _}) ->
    ip({{AB bsr 8, AB band 255, CD bsr 8, CD band 255}, 0});
ip({Addr, _Port}) when is_tuple(Addr) ->
    list_to_binary(inet:ntoa(Addr));
ip(_) ->
    undefined.

rfc3339(Seconds) ->
    list_to_binary(calendar:system_time_to_rfc3339(Seconds, [{offset, "Z"}])).

%%--------------------------------------------------------------------
%% The session's side: what it is, told to ejabberd_sm's record
%%--------------------------------------------------------------------
%% When the stream it signs in on began, for stale/2.
c2s_stream_started(#{stream_authenticated := true} = State, _StreamStart) ->
    State;
c2s_stream_started(State, _StreamStart) ->
    State#{cam_stream => erlang:system_time(millisecond)}.

%% A SASL2 <authenticate/>'s user agent, before the authentication.
c2s_handle_recv(State, _El, #sasl2_authenticate{user_agent = #sasl2_user_agent{software = Sw, device = Dev}}) ->
    State#{cam_agent => {Sw, Dev}};
c2s_handle_recv(State, _El, _Pkt) ->
    State.

%% How it signed in, and the agent's id (both gone from the state after
%% SASL2's success).
c2s_auth_result(State, true, User) ->
    State1 = signed_in(State),
    case stale(User, State) of
	true -> end_session(State1, password_changed(State));
	false -> State1
    end;
c2s_auth_result(State, _Result, _User) ->
    State.

signed_in(State) ->
    State#{cam_auth => {auth_kind(maps:get(sasl_mech, State, <<>>)), maps:get(sasl2_ua_id, State, undefined)}}.

%% A token given on a stream from before the change.
c2s_handle_sasl2_inline({#{user := User, lserver := S, sasl2_ua_id := UA} = State, _, _} = Acc) when UA /= undefined ->
    stale(User, State) andalso del_fast(jid:nodeprep(User), S, crypto:hash(sha256, UA)),
    Acc;
c2s_handle_sasl2_inline(Acc) ->
    Acc.

%% FAST is shown from the tokens there are, never from history.
auth_kind(<<"HT-", _/binary>>) -> [];
auth_kind(<<"X-OAUTH2">>) -> [grant];
auth_kind(<<"OAUTHBEARER">>) -> [grant];
auth_kind(<<"EXTERNAL">>) -> [];
auth_kind(<<"ANONYMOUS">>) -> [];
auth_kind(<<>>) -> [];
auth_kind(_) -> [password].

c2s_session_opened(#{jid := #jid{luser = U, lserver = S, lresource = R}, sid := {Ts, _}} = State) ->
    {Auth, UA} = maps:get(cam_auth, State, {[], undefined}),
    {Sw, Dev} = maps:get(cam_agent, State, {undefined, undefined}),
    Sha = case UA of
	      undefined -> undefined;
	      _ -> crypto:hash(sha256, UA)
	  end,
    Id = case Sha of
	     undefined -> session_id(U, S, R, Ts);
	     _ -> client_id(U, S, Sha)
	 end,
    Cam = #{id => Id, ua => Sha, software => nonempty(Sw), device => nonempty(Dev),
	    uri => undefined, auth => Auth, since => now_s()},
    State1 = maps:without([cam_agent, cam_auth], State#{cam => Cam}),
    remember(State1, true),
    end_stale(publish(State1));
c2s_session_opened(State) ->
    State.

c2s_copy_session(State, #{cam := Cam} = OldState) ->
    maps:merge(State#{cam => Cam}, maps:with([cam_push], OldState));
c2s_copy_session(State, _OldState) ->
    State.

c2s_session_resumed(#{cam := _} = State) ->
    remember(State, false),
    end_stale(publish(State));
c2s_session_resumed(State) ->
    State.

c2s_session_pending(#{cam := _, jid := JID} = State) ->
    {U, S, R} = jid:tolower(JID),
    ejabberd_sm:set_user_info(U, S, R, cam_pending, now_s()),
    remember(State, false),
    State;
c2s_session_pending(State) ->
    State.

%% The caps node (XEP-0115) of its presence, when the agent named no software.
c2s_self_presence({Pres, #{cam := #{uri := undefined} = Cam} = State}) ->
    case xmpp:get_subtag(Pres, #caps{}) of
	#caps{node = Node} when Node /= <<>> ->
	    State1 = State#{cam => Cam#{uri => Node}},
	    remember(State1, false),
	    {Pres, publish(State1)};
	_ ->
	    {Pres, State}
    end;
c2s_self_presence(Acc) ->
    Acc.

%% mod_push's enable: the registration is this client's.
c2s_handle_cast(#{cam := #{id := Id, ua := Sha}, jid := #jid{luser = U, lserver = S}} = State, {push_enable, PushId}) ->
    Sha /= undefined
	andalso update(U, S, Id, fun(C) -> C#{push => lists:usort([PushId | maps:get(push, C, [])])} end),
    State#{cam_push => [PushId | maps:get(cam_push, State, [])]};
c2s_handle_cast(State, _Msg) ->
    State.

%% Revoked, or the password changed (<reset/>, as Prosody: the client
%% connects again and is asked for the new one).
c2s_handle_info(State, {cam_revoke, Lang}) ->
    {stop, end_session(State, xmpp:serr_policy_violation(<<"Access revoked by the account's owner">>, Lang))};
c2s_handle_info(State, cam_password_changed) ->
    {stop, end_session(State, password_changed(State))};
c2s_handle_info(State, _Info) ->
    State.

password_changed(State) ->
    xmpp:serr_reset(<<"Password changed">>, maps:get(lang, State, <<"en">>)).

%% A hibernated session ends as if its resumption had timed out
%% (mod_stream_mgmt's own way), a live one with a stream error, which
%% mod_stream_mgmt never turns into a hibernation. Its push registrations
%% go here too: one made while the end was on its way was not there yet for
%% whoever ended it.
end_session(#{cam := _, jid := #jid{luser = U, lserver = S}} = State, Err) ->
    [mod_push:delete_session(U, S, PushId) || PushId <- maps:get(cam_push, State, []) ++ enabled()],
    end_stream(State, Err);
end_session(State, Err) ->
    end_stream(State, Err).

%% mod_push's casts (c2s_handle_cast/2) still in this process's queue
enabled() ->
    receive {'$gen_cast', {push_enable, PushId}} -> [PushId | enabled()]
    after 0 -> []
    end.

end_stream(#{mgmt_state := pending, mod := Mod} = State, Err) ->
    Mod:stop_async(self()),
    State#{mgmt_state => timeout, stop_reason => {stream, {out, Err}}, cam_revoked => true};
end_stream(#{mod := Mod} = State, Err) ->
    Mod:send(State#{cam_revoked => true}, Err).

%% Last seen; not for the old process of a resumed session (the new one
%% goes on) nor for a revoked one (forgotten).
c2s_terminated(#{cam_revoked := true} = State, _Reason) ->
    State;
c2s_terminated(#{mgmt_state := resumed} = State, _Reason) ->
    State;
c2s_terminated(#{cam := _} = State, _Reason) ->
    remember(State, false),
    State;
c2s_terminated(State, _Reason) ->
    State.

publish(#{cam := Cam, jid := JID} = State) ->
    {U, S, R} = jid:tolower(JID),
    ejabberd_sm:set_user_info(U, S, R, cam, Cam),
    State.

nonempty(<<>>) -> undefined;
nonempty(V) -> V.

%%--------------------------------------------------------------------
%% What is remembered of user agents
%%--------------------------------------------------------------------
%% A session's client seen now: written (New) or only brought up to date
%% when it is still remembered.
remember(#{cam := #{ua := undefined}}, _New) ->
    ok;
remember(#{cam := #{id := Id} = Cam, jid := #jid{luser = U, lserver = S, lresource = R}} = State, New) ->
    Now = now_s(),
    IP = case store_ip(S) of
	     true -> ip(maps:get(ip, State, undefined));
	     false -> undefined
	 end,
    Fun = fun(C) ->
		  Known = maps:filter(fun(_, V) -> V /= undefined end,
				      maps:with([ua, software, device, uri], Cam)),
		  C1 = maps:merge(C, Known),
		  C1#{first => maps:get(first, C, Now), last => Now, resource => R,
		      auth => lists:usort(maps:get(auth, C, []) ++ maps:get(auth, Cam, [])),
		      ip => IP}
	  end,
    case New of
	true -> upsert(U, S, Id, Fun);
	false -> update(U, S, Id, Fun)
    end.

upsert(U, S, Id, Fun) ->
    change(U, S, fun(Clients) -> Clients#{Id => Fun(maps:get(Id, Clients, #{}))} end).

update(U, S, Id, Fun) ->
    change(U, S, fun(#{Id := C} = Clients) -> Clients#{Id => Fun(C)};
		    (Clients) -> Clients
		 end).

forget(U, S, Id) ->
    change(U, S, fun(Clients) -> maps:remove(Id, Clients) end).

%% Fun over the account's clients, those past keep_for dropped; nothing is
%% written with keep_for 0.
change(U, S, Fun) ->
    case keep_for(S) of
	0 -> ok;
	Keep ->
	    Oldest = now_s() - Keep,
	    Kept = fun(Clients) -> maps:filter(fun(_, C) -> maps:get(last, C, 0) >= Oldest end, Fun(Clients)) end,
	    case transaction(db(S), U, S, Kept) of
		{atomic, _} -> ok;
		{aborted, Reason} ->
		    ?ERROR_MSG("mod_client_access: cannot store ~ts@~ts's clients: ~p", [U, S, Reason]),
		    {error, Reason}
	    end
    end.

stored(U, S, Now) ->
    case keep_for(S) of
	0 -> #{};
	Keep -> maps:filter(fun(_, C) -> maps:get(last, C, 0) >= Now - Keep end, read(db(S), U, S))
    end.

remove_user(User, Server) ->
    U = jid:nodeprep(User),
    S = jid:nameprep(Server),
    mnesia:dirty_delete(cam_password_changed, {U, S}),
    case db(S) of
	mnesia -> mnesia:dirty_delete(client_access, {U, S});
	sql -> ejabberd_sql:sql_query(S, ?SQL("delete from client_access where username=%(U)s and %(S)H"))
    end,
    ok.

%%--------------------------------------------------------------------
%% The store
%%--------------------------------------------------------------------
%% db_type mnesia: the client_access table, a record per account. db_type
%% sql: the client_access table, made here when it is missing (as
%% mod_tombstones_sql makes its own; ejabberd/sql/modules.sql has the same
%% DDL), a row per client: its id, when it was last seen, and what is
%% remembered of it as an Erlang term. A change writes only the rows it
%% changed, so two sessions of an account on two nodes do not undo each
%% other's. A client_access table Mnesia still has from before is copied
%% in once: the host's records, deleted there, and the table with its last
%% record when no host keeps it in Mnesia.
db(S) ->
    gen_mod:get_module_opt(S, ?MODULE, db_type).

init_store(_Host, mnesia) ->
    ejabberd_mnesia:create(?MODULE, client_access,
			   [{disc_copies, [node()]},
			    {attributes, record_info(fields, client_access)}]);
init_store(Host, sql) ->
    {atomic, ok} = ejabberd_sql:sql_transaction(Host, fun() -> ejabberd_sql:sql_query_t(fun(DBType, _) -> [ejabberd_sql:sql_query_t(Q) || Q <- sql_lock(DBType) ++ sql_ddl()], ok end) end),
    case lists:member(client_access, mnesia:system_info(tables)) of
	true -> migrate(Host);
	false -> ok
    end.

%% Nodes started at once on one PostgreSQL make the table one at a time (IF
%% NOT EXISTS alone races there: the later CREATE fails on pg_type), under
%% the lock ejabberd's own schema updates take (12-sql-schema-lock.patch).
sql_lock(DBType) -> [<<"SELECT pg_advisory_xact_lock(hashtext('ejabberd_sql_schema'))">> || DBType == pgsql].

sql_ddl() ->
    [<<"CREATE TABLE IF NOT EXISTS client_access ("
       " username text NOT NULL,"
       " server_host text NOT NULL DEFAULT '',"
       " client_id text NOT NULL,"
       " last_seen bigint NOT NULL,"
       " data text NOT NULL)">>,
     <<"CREATE UNIQUE INDEX IF NOT EXISTS i_client_access_sh_username_client_id"
       " ON client_access (server_host, username, client_id)">>].

migrate(Host) ->
    ok = mnesia:wait_for_tables([client_access], timer:minutes(1)),
    Records = mnesia:dirty_match_object(#client_access{us = {'_', Host}, _ = '_'}),
    {atomic, ok} = ejabberd_sql:sql_transaction(
		     Host, fun() -> [sql_replace(U, Host, Cs) || #client_access{us = {U, _}, clients = Cs} <- Records], ok end),
    lists:foreach(fun mnesia:dirty_delete_object/1, Records),
    ?INFO_MSG("~B account(s)' clients of ~ts copied from Mnesia into SQL", [length(Records), Host]),
    drop_table([H || H <- ejabberd_option:hosts(), (catch db(H)) == mnesia]).

%% Mnesia's table gone once it is empty and no host (Mnesia) keeps it.
drop_table(Mnesia) ->
    case Mnesia == [] andalso mnesia:table_info(client_access, size) == 0 of
	true -> {atomic, ok} = mnesia:delete_table(client_access), ok;
	false -> ok
    end.

transaction(mnesia, U, S, Kept) ->
    mnesia:transaction(
      fun() ->
	      Clients = case mnesia:read(client_access, {U, S}, write) of
			    [#client_access{clients = Cs}] -> Cs;
			    [] -> #{}
			end,
	      New = Kept(Clients),
	      case map_size(New) of
		  0 -> mnesia:delete({client_access, {U, S}});
		  _ -> mnesia:write(#client_access{us = {U, S}, clients = New})
	      end
      end);
transaction(sql, U, S, Kept) ->
    ejabberd_sql:sql_transaction(
      S, fun() ->
		 {selected, Rows} = ejabberd_sql:sql_query_t(sql_select(U, S)),
		 Clients = sql_clients(Rows),
		 sql_diff(U, S, Clients, Kept(Clients))
	 end).

read(mnesia, U, S) ->
    case mnesia:dirty_read(client_access, {U, S}) of
	[#client_access{clients = Cs}] -> Cs;
	[] -> #{}
    end;
read(sql, U, S) ->
    {selected, Rows} = ejabberd_sql:sql_query(S, sql_select(U, S)),
    sql_clients(Rows).

sql_select(U, S) ->
    ?SQL("select @(client_id)s, @(data)s from client_access where username=%(U)s and %(S)H").

sql_clients(Rows) ->
    maps:from_list([{Id, binary_to_term(base64:decode(Data), [safe])} || {Id, Data} <- Rows]).

%% The account's rows all Clients' (copied again: the same).
sql_replace(U, S, Clients) ->
    ejabberd_sql:sql_query_t(?SQL("delete from client_access where username=%(U)s and %(S)H")),
    sql_diff(U, S, #{}, Clients).

%% The rows of Old that New changed or dropped, written.
sql_diff(U, S, Old, New) ->
    [ejabberd_sql:sql_query_t(?SQL("delete from client_access where username=%(U)s and client_id=%(Id)s and %(S)H"))
     || Id <- maps:keys(Old), maps:get(Id, New, undefined) /= maps:get(Id, Old)],
    [begin
	 Last = maps:get(last, C, 0),
	 Data = base64:encode(term_to_binary(C)),
	 ejabberd_sql:sql_query_t(
	   ?SQL_INSERT("client_access", ["username=%(U)s", "server_host=%(S)s", "client_id=%(Id)s",
					 "last_seen=%(Last)d", "data=%(Data)s"]))
     end || {Id, C} <- maps:to_list(New), maps:get(Id, Old, undefined) /= C],
    ok.

%%--------------------------------------------------------------------
%% FAST tokens (mod_auth_fast's store, whichever backend)
%%--------------------------------------------------------------------
fast_mod(S) ->
    case gen_mod:is_loaded(S, mod_auth_fast) of
	true -> gen_mod:db_mod(S, mod_auth_fast);
	false -> undefined
    end.

has_fast(U, S, Sha) ->
    case fast_mod(S) of
	undefined -> false;
	%% (a store that does not answer gives {error, _}: 24-fast-db-failure.patch)
	Mod -> lists:any(fun(P) -> is_list(T = Mod:get_tokens(S, U, <<P/binary, Sha/binary>>)) andalso T /= [] end, ?FAST_PREFIXES)
    end.

del_fast(U, S, Sha) ->
    case fast_mod(S) of
	undefined -> ok;
	Mod -> [Mod:del_token(S, U, <<P/binary, Sha/binary>>, T) || P <- ?FAST_PREFIXES, T <- [current, next]],
	       ok
    end.

%% Tokens of agents not known here, as {Sha, CreatedAt}, read by account
%% from mod_auth_fast's store (its backends have no call for it).
fast_orphans(U, S, Now) ->
    Found = [{Sha, Created} || {Sha, Created, Expires} <- fast_rows(fast_mod(S), U, S), Expires > Now],
    [{Sha, lists:min([C || {H, C} <- Found, H == Sha])} || Sha <- lists:usort([H || {H, _} <- Found])].

fast_rows(mod_auth_fast_mnesia, U, S) ->
    Rows = mnesia:dirty_select(mod_auth_fast, [{{mod_auth_fast, {S, U, '$1'}, '_', '$2', '$3'},
						 [], [{{'$1', '$2', '$3'}}]}]),
    [{Sha, Created, Expires} || {<<_, $:, _, Sha:32/binary>>, Created, Expires} <- Rows];
fast_rows(mod_auth_fast_sql, U, S) ->
    {selected, Rows} = ejabberd_sql:sql_query(
			 S, ?SQL("select @(ua)s, @(created_at)t, @(expires)t from auth_fast_tokens"
				 " where username=%(U)s and %(S)H")),
    [{Sha, datetime_s(Created), datetime_s(Expires)} || {UA, Created, Expires} <- Rows,
							 <<_, Sha:32/binary>> <- [base64:decode(UA)]];
fast_rows(_, _U, _S) ->
    [].

datetime_s(DateTime) ->
    calendar:datetime_to_gregorian_seconds(DateTime) - 719528 * 86400.

%%--------------------------------------------------------------------
%% Push registrations (mod_push's store, mod_apush's among them)
%%--------------------------------------------------------------------
pushes(U, S) ->
    case gen_mod:is_loaded(S, mod_push) of
	true ->
	    case (gen_mod:db_mod(S, mod_push)):lookup_sessions(U, S) of
		{ok, Sessions} ->
		    [{PushId, jid:encode(PushJID)} || {PushId, PushJID, _Node, _XData} <- lists:sort(Sessions)];
		_ -> []
	    end;
	false -> []
    end.

%%--------------------------------------------------------------------
%% Ids and times
%%--------------------------------------------------------------------
client_id(U, S, Sha) -> <<"c", (hash([U, 0, S, 0, Sha]))/binary>>.
session_id(U, S, R, Ts) -> <<"s", (hash([U, 0, S, 0, R, 0, term_to_binary(Ts)]))/binary>>.
push_id(U, S, PushId) -> <<"p", (hash([U, 0, S, 0, term_to_binary(PushId)]))/binary>>.

hash(Data) ->
    <<H:9/binary, _/binary>> = crypto:hash(sha256, Data),
    base64:encode(H, #{mode => urlsafe, padding => false}).

now_s() -> erlang:system_time(second).

ts_s({Mega, Sec, _}) -> Mega * 1000000 + Sec;
ts_s(_) -> now_s().
