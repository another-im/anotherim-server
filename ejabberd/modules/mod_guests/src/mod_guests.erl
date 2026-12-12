%%% mod_guests: what an anonymous session (SASL ANONYMOUS, the group
%%% rooms' guests) may do on a host that takes them beside its accounts
%%% (auth_method: [mnesia, anonymous]). Keyed on the session's own
%%% auth_module, never on the user's name:
%%%
%%% * the fence (user_send_packet, first of all): a guest's stanza goes
%%%   only to its own JIDs (its roster, PEP, private storage, vCard,
%%%   archive), the bare domain and the services named in `services`
%%%   (conference.<domain> and the group rooms' component), a room's
%%%   occupants included. Anything else -- another user, any other
%%%   component (a gateway, push, upload, pubsub.), any
%%%   other server -- is refused not-allowed, as is any presence
%%%   subscription, enabling push (XEP-0357), a room invite or decline
%%%   (relayed to the JID it names) and subscribing another JID to a
%%%   room (MucSub), so a guest reaches nobody outside the rooms, opens
%%%   no s2s connection and is never held for a push's resumption. Of the
%%%   bare domain a guest may ask only disco, ping, time, version, last
%%%   activity, the server's vCard and a roster invitation (XEP-0401's
%%%   invite command): not TURN and the external services (XEP-0215), an
%%%   invitation that creates an account, in-band registration, the
%%%   other ad-hoc commands, the archive at the domain, nor any module's
%%%   iq that acts later or for the user beyond the session;
%%% * proof of work before the session (`anonymous_pow`): while ANONYMOUS
%%%   is offered, the stream's features carry
%%%   <pow xmlns='https://ns.another.im/pow/0' algo='sha-256'
%%%   prefix='PREFIX'>SUFFIX</pow>, SUFFIX the hex suffix of the
%%%   registration's captcha_pow (made as ejabberd_captcha makes it) and PREFIX
%%%   random for this stream, single-use, good for 120 seconds; the
%%%   <auth mechanism='ANONYMOUS'/> trace (RFC 4505) must be
%%%   pow:PREFIX:SUFFIX:COUNTER with SHA-256(PREFIX COUNTER) ending in SUFFIX
%%%   (checked as ejabberd_captcha checks the registration's), else <failure><not-authorized/>
%%%   <text>proof of work required</text></failure> and the stream ends;
%%% * at most `max_logins_per_ip` anonymous logins per address (an IPv6
%%%   address's /64) in each `login_window` seconds, and at most
%%%   `max_sessions` anonymous sessions on the node at once; past either,
%%%   temporary-auth-failure (both per node: N nodes take N times as many);
%%% * no account of a guest's name: on a host that takes anonymous logins
%%%   a registration of a name of the guests' shape, which the ACL
%%%   anonymous matches, is refused by whatever path it comes
%%%   (check_register_user: in band, an invitation, ejabberdctl register,
%%%   the admin API), so no account gets a guest's rights from that ACL.
%%%   The shape is the anonymous_username option's
%%%   (ejabberd-anonymous-username.patch): any name that starts with its
%%%   prefix (guest-), or with an empty prefix exactly `hex' lower-case hex
%%%   characters; and, the option set or not, the release's names, digits
%%%   alone, 16 or more (until no guest of that shape can be left);
%%% * at start (once ejabberd has started), the sweep: a user of that
%%%   shape (or of digits alone, any number of them) that does not exist
%%%   (no account, no session) but whose rows are still there -- a guest
%%%   whose server stopped or crashed under it, which ran no remove_user
%%%   hook -- is removed as
%%%   `ejabberdctl unregister` removes it (ejabberd_auth:remove_user/2).
%%%   A user connected to any node of a cluster exists (ejabberd_sm's
%%%   sessions are the cluster's), and only a node that starts alone
%%%   sweeps (do_sweep/2).
%%%   The users are found in mod_last's store (every session leaves its
%%%   row there) and, on Mnesia, in the roster, private storage and
%%%   vCard tables too.
-module(mod_guests).
-behaviour(gen_mod).
-behaviour(gen_server).

-export([start/2, stop/1, reload/3, depends/2, mod_opt_type/1, mod_options/1, mod_doc/0]).
-export([user_send_packet/1, check_register_user/4, c2s_stream_started/2, c2s_pre_auth_features/2,
	 c2s_handle_recv/3, c2s_auth_result/3, register_connection/3,
	 remove_connection/3, ejabberd_started/0]).
-export([is_anonymous/1, sweep/1, pow_difficulty/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-include_lib("xmpp/include/xmpp.hrl").
-include("logger.hrl").

-ifdef(TEST).
-compile([export_all, nowarn_export_all]).
-endif.

-define(NS_POW, <<"https://ns.another.im/pow/0">>).
-define(POW_LIFETIME_MS, 120000).
-define(FENCE_TEXT, <<"A guest may write only to this server's rooms">>).
%% What a guest may ask of the bare domain (domain_iq/1)
-define(DOMAIN_NS, [?NS_DISCO_INFO, ?NS_DISCO_ITEMS, ?NS_PING, ?NS_TIME, ?NS_VERSION,
		    ?NS_LAST, ?NS_VCARD]).

%%% ---- gen_mod

start(Host, Opts) ->
    ejabberd_hooks:add(ejabberd_started, ?MODULE, ejabberd_started, 50),
    {ok, _} = gen_mod:start_child(?MODULE, Host, Opts),
    {ok, [{hook, user_send_packet, user_send_packet, 0},
	  {hook, check_register_user, check_register_user, 40},
	  {hook, c2s_stream_started, c2s_stream_started, 50},
	  {hook, c2s_pre_auth_features, c2s_pre_auth_features, 50},
	  {hook, c2s_handle_recv, c2s_handle_recv, 50},
	  {hook, c2s_auth_result, c2s_auth_result, 50},
	  {hook, sm_register_connection_hook, register_connection, 50},
	  {hook, sm_remove_connection_hook, remove_connection, 50}]}.

stop(Host) ->
    gen_mod:stop_child(?MODULE, Host),
    case gen_mod:is_loaded_elsewhere(Host, ?MODULE) of
	true -> ok;
	false -> ejabberd_hooks:delete(ejabberd_started, ?MODULE, ejabberd_started, 50)
    end.

reload(_Host, _NewOpts, _OldOpts) ->
    ok.

depends(_Host, _Opts) ->
    [{mod_last, soft}].

mod_opt_type(services) -> econf:list(econf:domain());
mod_opt_type(max_logins_per_ip) -> econf:non_neg_int();
mod_opt_type(login_window) -> econf:pos_int();
mod_opt_type(max_sessions) -> econf:non_neg_int();
mod_opt_type(anonymous_pow) -> econf:either(econf:enum([auto]), econf:non_neg_int());
mod_opt_type(sweep) -> econf:bool().

mod_options(_Host) ->
    [{services, []}, {max_logins_per_ip, 20}, {login_window, 60},
     {max_sessions, 1000}, {anonymous_pow, auto}, {sweep, true}].

mod_doc() ->
    #{desc => ["What an anonymous session may do: write only to its own JIDs, the "
	       "domain and the services named; proof of work before it, a rate per "
	       "address and a cap; guests a restart left behind removed "
	       "(ejabberd/modules/mod_guests)."],
      opts => [{services, #{value => "[Domain]", desc => "Where a guest may write besides its own JIDs and the domain: the rooms. The default is none."}},
	       {max_logins_per_ip, #{value => "Number", desc => "Anonymous logins per address (an IPv6 /64) in each login_window; 0 is no limit. The default is '20'."}},
	       {login_window, #{value => "Seconds", desc => "The window of max_logins_per_ip. The default is '60'."}},
	       {max_sessions, #{value => "Number", desc => "Anonymous sessions on this node at once; 0 is no limit. The default is '1000'."}},
	       {anonymous_pow, #{value => "auto | Number", desc => "The proof of work's difficulty in hex digits, as captcha_pow's; 0 asks none; auto (the default) is captcha_pow's, none without captcha_pow."}},
	       {sweep, #{value => "true | false", desc => "Remove at start what guests a stop or crash left behind. The default is 'true'."}}]}.

%%% ---- what a session is

%% A session that logged in anonymously, by its c2s state's or its
%% ejabberd_sm info's auth_module: `anonymous' for SASL ANONYMOUS
%% (xmpp_sasl_anonymous), ejabberd_auth_anonymous for login_anon.
-spec is_anonymous(map() | list() | atom()) -> boolean().
is_anonymous(#{} = State) -> is_anonymous(maps:get(auth_module, State, undefined));
is_anonymous(Info) when is_list(Info) -> is_anonymous(proplists:get_value(auth_module, Info));
is_anonymous(anonymous) -> true;
is_anonymous(ejabberd_auth_anonymous) -> true;
is_anonymous(_) -> false.

%%% ---- the fence

user_send_packet({drop, _} = Acc) ->
    Acc;
user_send_packet({Pkt, #{lserver := Host, jid := JID} = State} = Acc) ->
    case is_anonymous(State) andalso not allowed(Pkt, JID, Host, opt(Host, services)) of
	true ->
	    refuse_stanza(Pkt, maps:get(lang, State, <<"en">>)),
	    {stop, {drop, State}};
	false ->
	    Acc
    end;
user_send_packet(Acc) ->
    Acc.

-spec allowed(stanza(), jid(), binary(), [binary()]) -> boolean().
allowed(#presence{type = T}, _, _, _) when T == subscribe; T == subscribed;
					    T == unsubscribe; T == unsubscribed ->
    false;
allowed(#iq{} = IQ, JID, Host, Services) ->
    To = xmpp:get_to(IQ),
    not accounts_only(IQ) andalso to_allowed(To, JID, Host, Services)
	andalso (not is_domain(To, Host) orelse domain_iq(IQ));
allowed(#message{} = Msg, JID, Host, Services) ->
    to_allowed(xmpp:get_to(Msg), JID, Host, Services) andalso not muc_relay(Msg);
allowed(Pkt, JID, Host, Services) ->
    to_allowed(xmpp:get_to(Pkt), JID, Host, Services).

%% A room relays a mediated invite or a decline to the JID it names,
%% anyone's; a muc#user the codec cannot read counts as one.
muc_relay(Msg) ->
    lists:any(fun(El) -> xmpp:get_ns(El) == ?NS_MUC_USER andalso muc_relay_el(El) end,
	      xmpp:get_els(Msg)).

muc_relay_el(#xmlel{} = El) ->
    try xmpp:decode(El) of
	D -> muc_relay_el(D)
    catch _:{xmpp_codec, _} -> true
    end;
muc_relay_el(#muc_user{decline = D, invites = I}) -> D /= undefined orelse I /= [];
muc_relay_el(_) -> true.

%% What the accounts alone get, refused to a guest here by how it logged
%% in (the ACL anonymous refuses them too, by name), wherever it is sent:
%% enabling push, TURN credentials and the external services
%% (XEP-0215, mod_stun_disco) and an invitation that creates an account
%% (XEP-0401, mod_invites; a roster invitation is the guest's own, gone at
%% logout).
accounts_only(#iq{type = set} = IQ) ->
    xmpp:get_subtag(IQ, #push_enable{}) /= false orelse create_account_command(IQ)
	orelse mucsub_other(IQ);
accounts_only(#iq{type = get} = IQ) ->
    xmpp:get_subtag(IQ, #services{}) /= false orelse xmpp:get_subtag(IQ, #credentials{}) /= false;
accounts_only(_) ->
    false.

%% A moderator subscribing another JID to a room (MucSub): the room then
%% sends that JID its messages.
mucsub_other(IQ) ->
    case xmpp:get_subtag(IQ, #muc_subscribe{}) of
	#muc_subscribe{jid = #jid{}} -> true;
	_ -> false
    end.

%% A get or set to the bare domain (any resource of it): only these
%% namespaces, one child, and of the ad-hoc commands the roster
%% invitation. A result or an error (to the server's ping, its disco of
%% the client) goes.
domain_iq(#iq{type = T, sub_els = [El]} = IQ) when T == get; T == set ->
    case xmpp:get_ns(El) of
	?NS_COMMANDS ->
	    case xmpp:get_subtag(IQ, #adhoc_command{}) of
		#adhoc_command{node = <<"urn:xmpp:invite#invite">>} -> true;
		_ -> false
	    end;
	NS ->
	    lists:member(NS, ?DOMAIN_NS)
    end;
domain_iq(#iq{type = T}) when T == get; T == set ->
    false;
domain_iq(_) ->
    true.

is_domain(#jid{luser = <<>>, lserver = Host}, Host) -> true;
is_domain(_, _) -> false.

create_account_command(IQ) ->
    case xmpp:get_subtag(IQ, #adhoc_command{}) of
	#adhoc_command{node = <<"urn:xmpp:invite#create-account">>} -> true;
	_ -> false
    end.

to_allowed(undefined, _, _, _) -> true;
to_allowed(#jid{luser = U, lserver = S}, #jid{luser = U, lserver = S}, _, _) -> true;
to_allowed(#jid{luser = <<>>, lserver = Host}, _, Host, _) -> true;
to_allowed(#jid{lserver = S}, _, _, Services) -> lists:member(S, Services).

%% An error to the guest, but never for an error or a result (no loops).
refuse_stanza(Pkt, Lang) ->
    case xmpp:get_type(Pkt) of
	error -> ok;
	result -> ok;
	_ -> ejabberd_router:route_error(Pkt, xmpp:err_not_allowed(?FENCE_TEXT, Lang))
    end.

%%% ---- no account of a guest's name

%% A registration on a host that takes anonymous logins, refused for a
%% name of the anonymous users' shape (the ACL anonymous); a shorter
%% number (a phone number's 15 digits) registers.
check_register_user(false, _User, _Server, _Password) ->
    false;
check_register_user(true, User, Server, _Password) ->
    LServer = jid:nameprep(Server),
    case guest_shaped(User) andalso anonymous_enabled(LServer) of
	true ->
	    ?INFO_MSG("Registration of ~ts@~ts refused: a guest's name", [User, LServer]),
	    {stop, false};
	false ->
	    true
    end.

%% A name xmpp_sasl_anonymous gives a guest: the anonymous_username
%% option's shape, or the release's (digits, 16 or more: a random 64-bit
%% number and a counter; fewer but about once in ten million logins).
-spec guest_shaped(binary()) -> boolean().
guest_shaped(User) ->
    guest_shaped(User, anonymous_username()) orelse match(User, "^[0-9]{16,}$").

-spec guest_shaped(binary(), undefined | #{prefix := binary(), hex := pos_integer()}) -> boolean().
guest_shaped(User, #{prefix := <<>>, hex := Hex}) ->
    match(User, "^[0-9a-f]{" ++ integer_to_list(Hex) ++ "}$");
guest_shaped(User, #{prefix := Prefix}) ->
    binary:longest_common_prefix([User, Prefix]) == byte_size(Prefix);
guest_shaped(_User, undefined) ->
    false.

%% What the sweep takes for a guest's leftover: that shape, or digits
%% alone of any length (the release's names, the rare shorter one too).
-spec leftover_shaped(binary()) -> boolean().
leftover_shaped(User) ->
    guest_shaped(User, anonymous_username()) orelse match(User, "^[0-9]+$").

match(User, Re) ->
    re:run(User, Re, [{capture, none}]) == match.

%% The anonymous_username option (global), undefined when it is unset or
%% the ejabberd has no such option (one without the patch).
anonymous_username() ->
    ejabberd_config:get_option({anonymous_username, global}, undefined).

anonymous_enabled(Host) ->
    ejabberd_auth_anonymous:is_sasl_anonymous_enabled(Host)
	orelse ejabberd_auth_anonymous:is_login_anonymous_enabled(Host).

%%% ---- proof of work

%% The difficulty in hex digits, 0 for none: the option, or with `auto'
%% captcha_pow's, a registration's (none without it). Each digit is 16
%% times the work: with the default 6 a native client's median solve is
%% some 2.4 s (16^6 tries, the median ln 2 of that, at libtacky's 4.8 M
%% tries/s), and a browser at a fifth of that speed outlasts libtacky's 90 s
%% bound in under 1 % of tries; 7 had native solves time out at 90 s
%% (interop #57).
-spec pow_difficulty(binary()) -> non_neg_integer().
pow_difficulty(Host) ->
    case opt(Host, anonymous_pow) of
	auto -> auto_pow(ejabberd_option:captcha_pow());
	N -> N
    end.

auto_pow(N) when is_integer(N) -> N;
auto_pow(_) -> 0.

pow_required(Host) ->
    pow_difficulty(Host) > 0 andalso ejabberd_auth_anonymous:is_sasl_anonymous_enabled(Host).

%% A stream (and each restart before it is authenticated, after STARTTLS)
%% gets a challenge of its own, kept in this c2s process.
c2s_stream_started(#{lserver := Host, stream_authenticated := false} = State, _StreamStart) ->
    erase({?MODULE, pow_ok}),
    case pow_required(Host) of
	true ->
	    Prefix = str:to_hexlist(crypto:strong_rand_bytes(12)),
	    Label = pow_label(pow_difficulty(Host)),
	    put({?MODULE, pow}, {Prefix, Label, erlang:monotonic_time(millisecond) + ?POW_LIFETIME_MS});
	false ->
	    erase({?MODULE, pow})
    end,
    State;
c2s_stream_started(State, _StreamStart) ->
    State.

c2s_pre_auth_features(Acc, _Host) ->
    case get({?MODULE, pow}) of
	{Prefix, Label, _} ->
	    [#xmlel{name = <<"pow">>,
		    attrs = [{<<"xmlns">>, ?NS_POW}, {<<"algo">>, <<"sha-256">>}, {<<"prefix">>, Prefix}],
		    children = [{xmlcdata, Label}]} | Acc];
	undefined ->
	    Acc
    end.

%% The ANONYMOUS authentication, before the mechanism runs: its trace
%% must solve this stream's challenge, which it uses up either way.
c2s_handle_recv(#{lserver := Host} = State, _El, #sasl_auth{mechanism = <<"ANONYMOUS">>, text = Trace}) ->
    check_pow(State, Host, Trace, sasl);
c2s_handle_recv(#{lserver := Host} = State, _El,
		#sasl2_authenticate{mechanism = <<"ANONYMOUS">>, initial_response = Trace}) ->
    check_pow(State, Host, Trace, sasl2);
c2s_handle_recv(State, _El, _Pkt) ->
    State.

check_pow(State, Host, Trace, Kind) ->
    case pow_required(Host) of
	false ->
	    State;
	true ->
	    Challenge = erase({?MODULE, pow}),
	    case solved(Challenge, Trace) of
		true ->
		    put({?MODULE, pow_ok}, true),
		    State;
		false ->
		    ?INFO_MSG("Refused an anonymous login from ~ts: no proof of work",
			      [ip_text(State)]),
		    refuse_login(State, Kind, 'not-authorized', <<"proof of work required">>)
	    end
    end.

-spec solved(undefined | {binary(), binary(), integer()}, undefined | binary()) -> boolean().
solved({Prefix, Label, Expires}, Trace) when is_binary(Trace) ->
    case binary:split(Trace, <<":">>, [global]) of
	[<<"pow">>, Prefix, Label, Counter] when Counter /= <<>> ->
	    erlang:monotonic_time(millisecond) < Expires
		andalso verify_pow(<<Prefix/binary, Counter/binary>>, Prefix, Label);
	_ ->
	    false
    end;
solved(_, _) ->
    false.

%% The registration's hashcash, as ejabberd_captcha has it (captcha_pow,
%% processone/ejabberd#4594; there only exported for its tests): a label
%% of N hex digits, the first 8 or more, and a solution that starts with
%% the prefix, is at most 256 bytes and whose SHA-256 in lowercase hex
%% ends with the label.
-spec pow_label(pos_integer()) -> binary().
pow_label(N) ->
    <<B0, Rest/binary>> = crypto:strong_rand_bytes((N + 1) div 2),
    Hex = str:to_hexlist(<<(B0 bor 16#80), Rest/binary>>),
    binary:part(Hex, 0, N).

-spec verify_pow(binary(), binary(), binary()) -> boolean().
verify_pow(Solution, Prefix, Label) ->
    PS = byte_size(Prefix),
    Digest = str:to_hexlist(crypto:hash(sha256, Solution)),
    LS = byte_size(Label),
    byte_size(Solution) =< 256 andalso byte_size(Solution) >= PS
	andalso binary:part(Solution, 0, PS) == Prefix
	andalso binary:part(Digest, byte_size(Digest) - LS, LS) == Label.

%%% ---- the login: proof seen, the address's rate, the cap

c2s_auth_result(#{lserver := Host} = State, true, _User) ->
    case is_anonymous(State) of
	false ->
	    State;
	true ->
	    Kind = case maps:is_key(sasl2_inline_els, State) of true -> sasl2; false -> sasl end,
	    case admit(State, Host) of
		ok ->
		    erase({?MODULE, pow_ok}),
		    State;
		{refuse, Reason, Text} ->
		    ?INFO_MSG("Refused an anonymous login from ~ts: ~ts", [ip_text(State), Text]),
		    {stop, refuse_login(State, Kind, Reason, Text)}
	    end
    end;
c2s_auth_result(State, _Result, _User) ->
    State.

admit(State, Host) ->
    PowOk = get({?MODULE, pow_ok}) == true orelse not pow_required(Host),
    MaxSessions = opt(Host, max_sessions),
    if not PowOk ->
	    {refuse, 'not-authorized', <<"proof of work required">>};
       MaxSessions > 0 ->
	    case ets:info(sessions_tab(Host), size) >= MaxSessions of
		true -> {refuse, 'temporary-auth-failure', <<"too many guests, try again later">>};
		false -> rate(State, Host)
	    end;
       true ->
	    rate(State, Host)
    end.

rate(#{ip := {IP, _}}, Host) ->
    case opt(Host, max_logins_per_ip) of
	0 ->
	    ok;
	Max ->
	    Key = {ip_key(IP), bucket(Host)},
	    case ets:update_counter(logins_tab(Host), Key, 1, {Key, 0}) > Max of
		true -> {refuse, 'temporary-auth-failure', <<"too many guests from this address, try again later">>};
		false -> ok
	    end
    end;
rate(_State, _Host) ->
    ok.

%% An IPv6 address counts by its /64, as one host has all of it; an
%% IPv4 client on a "::" listener (IPv4-mapped) by its IPv4 address.
ip_key(IP) ->
    case unmap(IP) of
	{A, B, C, D, _, _, _, _} -> {A, B, C, D, 0, 0, 0, 0};
	IP4 -> IP4
    end.

unmap({0, 0, 0, 0, 0, 16#ffff, AB, CD}) -> {AB bsr 8, AB band 255, CD bsr 8, CD band 255};
unmap(IP) -> IP.

bucket(Host) ->
    erlang:system_time(second) div opt(Host, login_window).

ip_text(#{ip := {IP, _}}) -> misc:ip_to_list(unmap(IP));
ip_text(_) -> <<"?">>.

%% The SASL failure, then the stream ends: no session was made.
refuse_login(State, Kind, Reason, Text) ->
    Failure = case Kind of
		  sasl -> #sasl_failure{reason = Reason, text = [#text{data = Text}]};
		  sasl2 -> #sasl2_failure{reason = Reason, text = Text}
	      end,
    Mod = maps:get(mod, State, ejabberd_c2s),
    State1 = Mod:send(State, Failure),
    case State1 of
	#{owner := Owner} when Owner == self() -> xmpp_stream_in:close(State1);
	_ -> State1
    end.

%%% ---- the anonymous sessions of this node, for the cap

register_connection(SID, #jid{lserver = Host}, Info) ->
    is_anonymous(Info) andalso ets:insert(sessions_tab(Host), {SID}),
    ok.

remove_connection(SID, #jid{lserver = Host}, _Info) ->
    ets:delete(sessions_tab(Host), SID),
    ok.

%%% ---- the sweep

%% Removes the guests a stop or crash left behind; returns how many.
-spec sweep(binary()) -> non_neg_integer().
sweep(Host) ->
    Users = lists:usort([U || U <- candidates(Host),
			      leftover_shaped(U),
			      not ejabberd_auth:user_exists(U, Host)]),
    lists:foreach(fun(U) -> ejabberd_auth:remove_user(U, Host) end, Users),
    Users /= [] andalso
	?INFO_MSG("Removed ~B guests of ~ts that a stop or crash left behind", [length(Users), Host]),
    length(Users).

candidates(Host) ->
    lists:append([users(Host, M, T, S) || {M, T, S} <- [{mod_last, last_activity, <<"last">>},
							{mod_roster, roster, <<"rosterusers">>},
							{mod_private, private_storage, <<"private_storage">>},
							{mod_vcard, vcard, <<"vcard">>}]]).

%% The users a module keeps rows of: its SQL table's or its mnesia table's.
users(Host, Mod, MnesiaTable, SqlTable) ->
    case gen_mod:is_loaded(Host, Mod) andalso lists:suffix("_sql", atom_to_list(gen_mod:db_mod(Host, Mod))) of
	true -> sql_users(Host, SqlTable);
	false -> mnesia_users(MnesiaTable, Host)
    end.

mnesia_users(Table, Host) ->
    case lists:member(Table, mnesia:system_info(tables)) of
	true -> [U || Key <- mnesia:dirty_all_keys(Table), {U, S} <- [user_of(Key)], S == Host];
	false -> []
    end.

user_of({U, S}) -> {U, S};
user_of({U, S, _}) -> {U, S};
user_of(_) -> {<<>>, <<>>}.

%% Only the names of a leftover's shape (leftover_shaped/1, which still
%% decides), filtered by the database: an account table of 100k names
%% gives the few guests', not every name. On a database other than
%% PostgreSQL and SQLite, every name.
sql_users(Host, Table) ->
    case ejabberd_sql:sql_query(
	   Host, fun(DBType, _) ->
			 Host1 = [[<<"server_host='">>, ejabberd_sql:escape(Host), <<"'">>] || ejabberd_sql:use_multihost_schema()],
			 Shape = [[<<"(">>, lists:join(<<" or ">>, S), <<")">>] || S <- [leftover_sql(DBType, anonymous_username())], S /= []],
			 Where = [[<<" where ">>, lists:join(<<" and ">>, Host1 ++ Shape)] || Host1 ++ Shape /= []],
			 ejabberd_sql:sql_query_t([<<"select distinct username from ">>, Table | Where])
		 end) of
	{selected, _, Rows} -> [U || [U] <- Rows];
	_ -> []
    end.

leftover_sql(pgsql, A) -> [<<"username ~ '^[0-9]+$'">> | shaped_sql(pgsql, A)];
leftover_sql(sqlite, A) -> [<<"(username <> '' and username not glob '*[^0-9]*')">> | shaped_sql(sqlite, A)];
leftover_sql(_, _) -> [].

shaped_sql(_, undefined) ->
    [];
shaped_sql(pgsql, #{prefix := <<>>, hex := Hex}) ->
    [[<<"username ~ '^[0-9a-f]{">>, integer_to_binary(Hex), <<"}$'">>]];
shaped_sql(sqlite, #{prefix := <<>>, hex := Hex}) ->
    [[<<"(length(username) = ">>, integer_to_binary(Hex), <<" and username not glob '*[^0-9a-f]*')">>]];
shaped_sql(_, #{prefix := Prefix}) ->
    Like = re:replace(ejabberd_sql:escape(Prefix), <<"[!%_]">>, <<"!&">>, [global, {return, binary}]),
    [[<<"username like '">>, Like, <<"%' escape '!'">>]].

%%% ---- the process: the tables' owner, the window's cleaner, the sweep

proc(Host) -> gen_mod:get_module_proc(Host, ?MODULE).
logins_tab(Host) -> gen_mod:get_module_proc(Host, mod_guests_logins).
sessions_tab(Host) -> gen_mod:get_module_proc(Host, mod_guests_sessions).

opt(Host, Name) -> gen_mod:get_module_opt(Host, ?MODULE, Name).

init([Host, _Opts]) ->
    ets:new(logins_tab(Host), [named_table, public, {write_concurrency, true}]),
    ets:new(sessions_tab(Host), [named_table, public]),
    erlang:send_after(opt(Host, login_window) * 1000, self(), prune),
    self() ! startup,
    {ok, Host}.

ejabberd_started() ->
    [gen_server:cast(proc(Host), sweep) || Host <- ejabberd_option:hosts(), gen_mod:is_loaded(Host, ?MODULE)],
    ok.

%% At boot the sweep waits for ejabberd_started (the modules whose rows
%% it removes are all started then); on a running server it runs at once.
handle_info(startup, Host) ->
    is_running() andalso do_sweep(Host),
    {noreply, Host};
handle_info(prune, Host) ->
    Current = bucket(Host),
    ets:select_delete(logins_tab(Host), [{{{'_', '$1'}, '_'}, [{'<', '$1', Current}], [true]}]),
    erlang:send_after(opt(Host, login_window) * 1000, self(), prune),
    {noreply, Host};
handle_info(_Info, Host) ->
    {noreply, Host}.

handle_cast(sweep, Host) ->
    do_sweep(Host),
    {noreply, Host};
handle_cast(_Msg, Host) ->
    {noreply, Host}.

handle_call(_Request, _From, Host) ->
    {reply, {error, badarg}, Host}.

%% In a cluster only a node that starts alone sweeps: the guests' rows are
%% in the database every node shares, and a node starting beside others
%% (or cut off from them) may not see all their sessions. A guest left by
%% a node that crashed is swept at the next start of a node alone.
do_sweep(Host) ->
    do_sweep(Host, try ejabberd_cluster:get_nodes() catch _:_ -> [node()] end).

do_sweep(Host, Nodes) ->
    case opt(Host, sweep) andalso Nodes -- [node()] of
	false -> false;
	[] -> sweep(Host);
	Others -> ?INFO_MSG("No sweep of ~ts's guests: ~p run(s) too", [Host, Others]), false
    end.

%% ejabberd has started (asked while it starts, the answer may wait for it).
is_running() ->
    lists:keymember(ejabberd, 1, try application:which_applications(1000) catch _:_ -> [] end).

terminate(_Reason, _Host) ->
    ok.

code_change(_OldVsn, Host, _Extra) ->
    {ok, Host}.
