%%% mod_schedule: a message sent later, held by the user's own server
%%% (https://ns.another.im/schedule/0; urn:tacky:schedule:0 too, libtacky's docs/protocol/schedule-0.md).
%%%
%%% A local user submits a <message/> with the time it is to go; the server
%%% keeps it (Mnesia by default, replicated over a cluster; SQL with
%%% db_type sql) and at that time sends it as the user: `from` the user's
%%% bare JID, through the user_send_packet hooks a client's own send runs
%%% (so mod_mam archives it with a stanza-id and mod_carboncopy gives every
%%% resource a sent carbon) and then routed. The user lists, changes,
%%% cancels or sends now what is held, and every change is told to the
%%% user's online resources by a headline <changed/>.
%%%
%%%   iq set <schedule at='…'><forwarded><message/></forwarded></schedule>
%%%                         -> <scheduled id='S' at='…'/>
%%%   iq get <list with='bare-jid'?/>
%%%                         -> <list><item id to type at origin-id? silent?
%%%                              status='failed'? error? text?>
%%%                              <forwarded/>?</item>…</list>
%%%   iq set <replace id at?><forwarded/>?</replace>, <cancel id/>, <release id/>
%%%   headline <changed with id what='added|changed|cancelled|released|failed'
%%%                     reason?/>
%%%
%%% The hooks: disco_local_features and disco_info (the feature and the
%%% limits' form on the vhost), sm_receive_packet (an error returned to the
%%% user's bare JID for a message released in the last ten minutes makes
%%% the item `failed`), remove_user (an account's items go with it).
%%%
%%% One process per vhost on each node keeps a timer for the earliest item
%%% (at most a minute ahead, when it also forgets the released items past
%%% the error window) and releases what is due in `at` order, once ejabberd
%%% has started too, so what fell due while the server (or the whole
%%% cluster) was down goes late, at once. On a cluster every node's process
%%% looks; each item is claimed in the store first (scheduled to releasing,
%%% atomically), so one node sends it. A node that dies while it sends
%%% leaves it releasing; after ?RECLAIM_US another node takes it again. The
%%% store is the backend's: mod_schedule_mnesia (the default) or
%%% mod_schedule_sql.
%%%
%%% A recipient at a domain in pass_through (the Telegram gateway, which
%%% schedules in Telegram itself) is never held here: the submit is
%%% answered `redirect` naming that entity.
-module(mod_schedule).
-behaviour(gen_mod).
-behaviour(gen_server).

-export([start/2, stop/1, reload/3, depends/2, mod_opt_type/1, mod_options/1, mod_doc/0]).
-export([ejabberd_started/0]).
-export([process_iq/1, decode_iq_subel/1, disco_features/5, disco_info/5, sm_receive_packet/1, remove_user/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-include_lib("xmpp/include/xmpp.hrl").
-include("logger.hrl").


-ifdef(TEST).
-compile([export_all, nowarn_export_all]).
-endif.

%% Since 2026-11-21 the namespace is https://ns.another.im/schedule/0
%% (libtacky 1.3 on); libtacky 1.2.x's urn:tacky:schedule:0 is served
%% alike: both handled and advertised (the feature, the limits' form), a
%% request answered in the namespace it came in (legacy/2), and the
%% <changed/> headline, which no request precedes, sent in both.
-define(NS, <<"https://ns.another.im/schedule/0">>).
-define(NS_OLD, <<"urn:tacky:schedule:0">>).
-define(NS_ALL, [?NS, ?NS_OLD]).
-define(NS_SILENT, [<<"https://ns.another.im/silent/0">>, <<"urn:tacky:silent:0">>]).
-define(NS_OMEMO, [<<"eu.siacs.conversations.axolotl">>, <<"urn:xmpp:omemo:2">>]).
-define(NS_OPENPGP, <<"urn:xmpp:openpgp:0">>).
-define(NS_SFS, <<"urn:xmpp:sfs:0">>).

%% Less than this ahead (or past) is sent at once.
-define(NEAR_US, 10000000).
%% An error for a message released this long ago or less makes it failed.
-define(FAIL_WINDOW_US, 600000000).
%% The timer wakes at least this often (and forgets released items then):
%% on a cluster, how late an item may go when the node that was to send it
%% at its time is gone.
-define(MAX_WAIT_MS, 60000).
%% An item claimed (releasing) this long ago by a node that did not finish
%% is taken again.
-define(RECLAIM_US, 60000000).
%% Released per query when many are due at once.
-define(BATCH, 100).

%%--------------------------------------------------------------------
%% gen_mod
%%--------------------------------------------------------------------
%% With db_type sql and no SQLite or PostgreSQL (sql_type unset is odbc,
%% whose connection would block ejabberd's start while it retries) the
%% module does nothing: no disco feature, so no client offers scheduling,
%% and an error in the log saying what to configure.
start(Host, Opts) ->
    Mod = gen_mod:db_mod(Opts, ?MODULE),
    case Mod /= mod_schedule_sql orelse lists:member(ejabberd_option:sql_type(Host), [sqlite, pgsql]) of
	true ->
	    start_store(Mod, Host, Opts);
	false ->
	    ?ERROR_MSG("mod_schedule with db_type sql needs sql_type sqlite or pgsql on ~ts (it is ~p): "
		       "it does nothing until then", [Host, ejabberd_option:sql_type(Host)]),
	    {ok, []}
    end.

start_store(Mod, Host, Opts) ->
    Mod:init(Host, Opts),
    ejabberd_hooks:add(ejabberd_started, ?MODULE, ejabberd_started, 50),
    {ok, _} = gen_mod:start_child(?MODULE, Host, Opts),
    {ok, [{iq_handler, ejabberd_local, ?NS, process_iq},
	  {iq_handler, ejabberd_local, ?NS_OLD, process_iq},
	  {hook, disco_local_features, disco_features, 50},
	  {hook, disco_info, disco_info, 110},		% after mod_disco's, which drops what came before
	  {hook, sm_receive_packet, sm_receive_packet, 50},
	  {hook, remove_user, remove_user, 50}]}.

stop(Host) ->
    gen_mod:stop_child(?MODULE, Host),
    ok.

reload(_Host, _NewOpts, _OldOpts) ->
    ok.

%% Not needed, but started first when they are there: a release at the
%% start (what fell due while the server was down) must find the archive,
%% the carbons, offline storage and the privacy lists already hooked in.
depends(_Host, _Opts) ->
    [{mod_mam, soft}, {mod_carboncopy, soft}, {mod_offline, soft}, {mod_privacy, soft}].

mod_opt_type(access) -> econf:acl();
mod_opt_type(max_horizon) -> econf:pos_int();
mod_opt_type(max_per_chat) -> econf:pos_int();
mod_opt_type(max_total) -> econf:pos_int();
mod_opt_type(max_bytes) -> econf:pos_int();
mod_opt_type(pass_through) -> econf:list(econf:domain());
mod_opt_type(db_type) -> econf:db_type(?MODULE).

mod_options(Host) ->
    [{access, accounts}, {max_horizon, 365 * 86400}, {max_per_chat, 100}, {max_total, 500},
     {max_bytes, 262144}, {pass_through, []},
     {db_type, ejabberd_config:default_db(Host, ?MODULE)}].

mod_doc() ->
    #{desc => ["Holds a user's message and sends it later as the user "
	       "(https://ns.another.im/schedule/0, and libtacky 1.2.x's urn:tacky:schedule:0; "
	       "ejabberd/modules/mod_schedule)."],
      opts => [{access, #{value => "AccessName", desc => "Whose messages are held and sent: checked at a submit, "
			   "a change, a send now and the release. The default is the access rule accounts where it is "
			   "defined (this server's users but its guests), else local."}},
	       {max_horizon, #{value => "Seconds", desc => "How far ahead a message may be scheduled. The default is 365 days."}},
	       {max_per_chat, #{value => "Number", desc => "Items a user may hold for one chat. The default is '100'."}},
	       {max_total, #{value => "Number", desc => "Items a user may hold in all. The default is '500'."}},
	       {max_bytes, #{value => "Bytes", desc => "The largest message, serialised. The default is '262144'."}},
	       {pass_through, #{value => "[Domain]", desc => "Gateways that schedule themselves: a message for one "
				"is answered 'redirect' to it. The default is none."}},
	       {db_type, #{value => "mnesia | sql", desc => "Where the items are kept: Mnesia (replicated "
			   "over a cluster) or SQL (SQLite or PostgreSQL). The default is default_db's."}}]}.

opt(Host, Opt) ->
    gen_mod:get_module_opt(Host, ?MODULE, Opt).

mod(Host) ->
    gen_mod:db_mod(Host, ?MODULE).

%% The access option; its default `accounts` is `local` where no rule of
%% that name is defined.
access(Host) ->
    Rule = opt(Host, access),
    case Rule == accounts andalso not lists:keymember(accounts, 1, ejabberd_option:access_rules(Host)) of
	true -> local;
	false -> Rule
    end.

allowed(Host, LUser) ->
    acl:match_rule(Host, access(Host), jid:make(LUser, Host)) == allow.

may_schedule(#iq{from = #jid{luser = LUser}, to = #jid{lserver = Host}, lang = Lang}) ->
    allowed(Host, LUser) orelse
	throw({error, xmpp:err_forbidden(<<"This account may not schedule messages">>, Lang)}).

%%--------------------------------------------------------------------
%% Disco: the feature and the limits on the vhost
%%--------------------------------------------------------------------
disco_features({error, _} = Acc, _From, _To, _Node, _Lang) ->
    Acc;
disco_features(Acc, _From, _To, <<>>, _Lang) ->
    Features = case Acc of
		   {result, Fs} -> Fs;
		   empty -> []
	       end,
    {result, ?NS_ALL ++ Features};
disco_features(Acc, _From, _To, _Node, _Lang) ->
    Acc.

%% mod_disco runs this hook for the server's disco#info and for a user's
%% bare JID alike: the form is on both, as mod_disco's own server_info is.
disco_info(Acc, Host, mod_disco, <<>>, _Lang) ->
    Field = fun(Var, Opt) -> #xdata_field{var = Var, values = [integer_to_binary(opt(Host, Opt))]} end,
    Acc ++ [#xdata{type = result,
		   fields = [#xdata_field{var = <<"FORM_TYPE">>, type = hidden, values = [NS]},
			     Field(<<"max-horizon">>, max_horizon),
			     Field(<<"max-per-chat">>, max_per_chat),
			     Field(<<"max-total">>, max_total),
			     Field(<<"max-bytes">>, max_bytes)]} || NS <- ?NS_ALL];
disco_info(Acc, _Host, _Module, _Node, _Lang) ->
    Acc.

%%--------------------------------------------------------------------
%% The requests
%%--------------------------------------------------------------------
%% gen_iq_handler decodes the request with this: the xmpp codec knows none
%% of https://ns.another.im/schedule/0, and would answer bad-request itself.
decode_iq_subel(El) ->
    El.

process_iq(#iq{sub_els = [#xmlel{} = El]} = IQ) ->
    legacy(xmlns(El), handle_iq(IQ));
process_iq(IQ) ->
    handle_iq(IQ).

handle_iq(#iq{from = #jid{luser = U, lserver = S}, to = #jid{lserver = S},
	       type = Type, sub_els = Els, lang = Lang} = IQ) when U /= <<>> ->
    try
	case {Type, Els} of
	    {set, [#xmlel{name = <<"schedule">>} = El]} -> may_schedule(IQ), submit(IQ, El);
	    {get, [#xmlel{name = <<"list">>} = El]} -> list(IQ, El);
	    {set, [#xmlel{name = <<"replace">>} = El]} -> may_schedule(IQ), replace(IQ, El);
	    {set, [#xmlel{name = <<"cancel">>} = El]} -> cancel(IQ, El);
	    {set, [#xmlel{name = <<"release">>} = El]} -> may_schedule(IQ), release_now(IQ, El);
	    _ -> throw({error, xmpp:err_bad_request(<<"Unknown request">>, Lang)})
	end
    catch throw:{error, Err} ->
	    xmpp:make_error(IQ, Err)
    end;
handle_iq(#iq{lang = Lang} = IQ) ->
    xmpp:make_error(IQ, xmpp:err_forbidden(<<"This server schedules for its own users only">>, Lang)).

%% The answer to a request in libtacky 1.2.x's namespace, in that one:
%% our elements (the answer's, an error's application condition, and the
%% request's echoed in an error) renamed, what they carry of other
%% namespaces (a held message) as it is.
legacy(?NS_OLD, #iq{sub_els = Els} = IQ) ->
    IQ#iq{sub_els = [legacy_el(E) || E <- Els]};
legacy(_, IQ) ->
    IQ.

legacy_el(#stanza_error{sub_els = Els} = Err) ->
    Err#stanza_error{sub_els = [legacy_el(E) || E <- Els]};
legacy_el(#xmlel{attrs = Attrs, children = Children} = El) ->
    case fxml:get_attr(<<"xmlns">>, Attrs) of
	{value, ?NS} ->
	    El#xmlel{attrs = lists:keystore(<<"xmlns">>, 1, Attrs, {<<"xmlns">>, ?NS_OLD}),
		     children = [legacy_el(C) || C <- Children]};
	false ->
	    El#xmlel{children = [legacy_el(C) || C <- Children]};
	_ ->
	    El
    end;
legacy_el(Other) ->
    Other.

submit(#iq{from = From, to = #jid{lserver = Host}, lang = Lang} = IQ, El) ->
    #jid{luser = LUser} = From,
    At = parse_at(fxml:get_tag_attr_s(<<"at">>, El), Lang),
    #{peer := Peer, to_domain := Domain, type := Type} = M = message(El, Lang),
    pass_through(Host, Domain, Lang),
    Type == <<"groupchat">> andalso room_ok(LUser, Host, jid:decode(Peer), Lang),
    Now = now_us(),
    check(Host, M, At, Now, Lang),
    count_ok(store((mod(Host)):count(LUser, Host, Peer)), max_per_chat, Host, Lang),
    count_ok(store((mod(Host)):count(LUser, Host, all)), max_total, Host, Lang),
    Id = new_id(),
    When = effective(At, Now),
    #{msgid := MsgId, silent := Silent, xml := Xml} = M,
    store((mod(Host)):insert(Host, #{id => Id, user => LUser, peer => Peer, msgid => MsgId, at => When,
				     silent => Silent, xml => Xml, created => Now})),
    changed(Host, LUser, Peer, Id, <<"added">>, []),
    poke(Host),
    xmpp:make_iq_result(IQ, el(<<"scheduled">>, [{<<"id">>, Id}, {<<"at">>, encode_at(When)}], [])).

list(#iq{from = #jid{luser = LUser}, to = #jid{lserver = Host}, lang = Lang} = IQ, El) ->
    With = case fxml:get_tag_attr(<<"with">>, El) of
	       false -> all;
	       {value, W} -> bare(W, Lang)
	   end,
    Bare = jid:make(LUser, Host),
    Items = [item(Row, With /= all, Bare) || Row <- store((mod(Host)):items(LUser, Host, With))],
    xmpp:make_iq_result(IQ, el(<<"list">>, [], Items)).

replace(#iq{from = #jid{luser = LUser}, to = #jid{lserver = Host}, lang = Lang} = IQ, El) ->
    Id = id(El, Lang),
    #{peer := Peer, xml := OldXml} = Old = find(LUser, Host, Id, Lang),
    HasForwarded = lists:any(fun(C) -> is_el(C, <<"forwarded">>, ?NS_FORWARD) end, El#xmlel.children),
    At0 = fxml:get_tag_attr_s(<<"at">>, El),
    if At0 == <<>>, not HasForwarded ->
	    throw({error, xmpp:err_bad_request(<<"Nothing to change: give at, a message or both">>, Lang)});
       true -> ok
    end,
    Now = now_us(),
    At = case At0 of
	     <<>> -> maps:get(at, Old);
	     _ -> parse_at(At0, Lang)
	 end,
    M = case HasForwarded of
	    true ->
		New = message(El, Lang),
		{_, OldType} = to_and_type(parse_xml(OldXml)),
		case New of
		    #{peer := Peer, type := OldType} -> New;
		    _ -> throw({error, xmpp:err_bad_request(<<"The message must keep its to and type">>, Lang)})
		end;
	    false ->
		maps:with([msgid, silent, xml], Old)
	end,
    check(Host, M, At, Now, Lang),
    When = effective(At, Now),
    written((mod(Host)):change(LUser, Host, Id, (maps:with([msgid, silent, xml], M))#{at => When}), Lang),
    changed(Host, LUser, Peer, Id, <<"changed">>, []),
    poke(Host),
    xmpp:make_iq_result(IQ).

cancel(#iq{from = #jid{luser = LUser}, to = #jid{lserver = Host}, lang = Lang} = IQ, El) ->
    Id = id(El, Lang),
    #{peer := Peer} = find(LUser, Host, Id, Lang),
    written((mod(Host)):delete(LUser, Host, Id), Lang),
    changed(Host, LUser, Peer, Id, <<"cancelled">>, []),
    xmpp:make_iq_result(IQ).

release_now(#iq{from = #jid{luser = LUser}, to = #jid{lserver = Host}, lang = Lang} = IQ, El) ->
    Id = id(El, Lang),
    find(LUser, Host, Id, Lang),
    Now = now_us(),
    written((mod(Host)):change(LUser, Host, Id, #{at => Now}), Lang),
    poke(Host),
    xmpp:make_iq_result(IQ).

%%--------------------------------------------------------------------
%% The submitted message
%%--------------------------------------------------------------------
%% The <forwarded/>'s one <message/>, checked and as it will be stored: no
%% `from`, in jabber:client, with an id (the origin-id's when it had none).
message(#xmlel{children = Children}, Lang) ->
    Bad = fun(Text) -> throw({error, xmpp:err_bad_request(Text, Lang)}) end,
    Msg0 = case [C || C <- Children, is_el(C, <<"forwarded">>, ?NS_FORWARD)] of
	       [#xmlel{children = Inner}] ->
		   case [C || #xmlel{name = <<"message">>} = C <- Inner] of
		       [#xmlel{} = M] -> M;
		       _ -> Bad(<<"The forwarded element must hold exactly one message">>)
		   end;
	       _ ->
		   Bad(<<"Exactly one forwarded element expected">>)
	   end,
    case fxml:get_tag_attr_s(<<"xmlns">>, Msg0) of
	NS when NS == <<>>; NS == ?NS_CLIENT -> ok;
	_ -> Bad(<<"The message must be in jabber:client">>)
    end,
    OriginId = case [fxml:get_tag_attr_s(<<"id">>, C) || C <- Msg0#xmlel.children,
							 is_el(C, <<"origin-id">>, ?NS_SID_0)] of
		   [O | _] when O /= <<>> -> O;
		   _ -> Bad(<<"The message must carry an origin-id">>)
	       end,
    Attrs0 = [{K, V} || {K, V} <- Msg0#xmlel.attrs, K /= <<"from">>, K /= <<"xmlns">>],
    Attrs = case lists:keyfind(<<"id">>, 1, Attrs0) of
		{_, Id} when Id /= <<>> -> Attrs0;
		_ -> [{<<"id">>, OriginId} | lists:keydelete(<<"id">>, 1, Attrs0)]
	    end,
    Msg = Msg0#xmlel{attrs = [{<<"xmlns">>, ?NS_CLIENT} | Attrs]},
    {To, Type} = try to_and_type(Msg) catch _:_ -> Bad(<<"The message's to is not a JID">>) end,
    case To of
	undefined -> Bad(<<"The message must have a to">>);
	_ -> ok
    end,
    case lists:member(Type, [<<"chat">>, <<"normal">>, <<"groupchat">>]) of
	true -> ok;
	false -> Bad(<<"The message's type must be chat, normal or groupchat">>)
    end,
    case Type == <<"groupchat">> andalso To#jid.lresource /= <<>> of
	true -> Bad(<<"A groupchat message goes to the room's bare JID">>);
	false -> ok
    end,
    case has_payload(Msg) of
	true -> ok;
	false -> Bad(<<"The message has no body, encrypted payload or attachment">>)
    end,
    try xmpp:decode(Msg, ?NS_CLIENT, []) of
	#message{} -> ok
    catch _:{xmpp_codec, Why} ->
	    Bad(xmpp:io_format_error(Why))
    end,
    {_, MsgId} = lists:keyfind(<<"id">>, 1, Attrs),
    #{peer => jid:encode(jid:tolower(jid:remove_resource(To))),
      to_domain => To#jid.lserver,
      type => Type,
      msgid => MsgId,
      silent => is_silent(Msg),
      xml => fxml:element_to_binary(Msg)}.

to_and_type(#xmlel{} = Msg) ->
    To = case fxml:get_tag_attr_s(<<"to">>, Msg) of
	     <<>> -> undefined;
	     T -> jid:decode(T)
	 end,
    Type = case fxml:get_tag_attr_s(<<"type">>, Msg) of
	       <<>> -> <<"normal">>;
	       Ty -> Ty
	   end,
    {To, Type}.

%% A body with text, an encrypted payload (OMEMO, OpenPGP), or an
%% attachment (XEP-0066, XEP-0447).
has_payload(#xmlel{children = Children}) ->
    lists:any(fun(#xmlel{name = <<"body">>} = El) -> fxml:get_tag_cdata(El) /= <<>>;
		 (#xmlel{name = <<"encrypted">>} = El) -> lists:member(xmlns(El), ?NS_OMEMO);
		 (El) -> is_el(El, <<"openpgp">>, ?NS_OPENPGP)
			     orelse is_el(El, <<"x">>, ?NS_OOB)
			     orelse is_el(El, <<"file-sharing">>, ?NS_SFS)
	      end, Children).

%% The marker of https://ns.another.im/silent/0, or XEP-0334's proposed <no-notify/>.
is_silent(#xmlel{children = Children}) ->
    lists:any(fun(El) -> is_el(El, <<"silent">>, ?NS_SILENT) orelse
			     is_el(El, <<"no-notify">>, ?NS_HINTS)
	      end, Children).

pass_through(Host, Domain, Lang) ->
    case lists:member(Domain, opt(Host, pass_through)) of
	true ->
	    throw({error, xmpp:err_redirect(<<"xmpp:", Domain/binary>>,
					    <<"This gateway schedules its own messages">>, Lang)});
	false ->
	    ok
    end.

%% A room of this server's MUC takes the release, a groupchat message from
%% the user's bare JID, only from a MUC/Sub subscriber (mod_muc_room's
%% is_subscriber), so a submit for one where the user is not is refused
%% now rather than failing at its time. Another server's room cannot be
%% asked: its error comes back at the release and the item fails.
room_ok(LUser, Host, #jid{luser = Name, lserver = Service}, Lang) ->
    Subscribers = case local_muc(Service) of
		      false ->
			  any;
		      ServerHost ->
			  case mod_muc:unhibernate_room(ServerHost, Service, Name) of
			      {ok, Pid} ->
				  case mod_muc_room:get_subscribers(Pid) of
				      {ok, JIDs} -> [jid:tolower(jid:remove_resource(J)) || J <- JIDs];
				      _ -> []
				  end;
			      _ ->
				  []
			  end
		  end,
    case Subscribers == any orelse lists:member({LUser, Host, <<>>}, Subscribers) of
	true ->
	    true;
	false ->
	    throw({error, xmpp:err_not_allowed(<<"Only a MUC/Sub subscriber of the room may schedule there">>, Lang)})
    end.

%% The vhost whose mod_muc serves Service, or false.
local_muc(Service) ->
    try ejabberd_router:host_of_route(Service) of
	ServerHost ->
	    gen_mod:is_loaded(ServerHost, mod_muc)
		andalso lists:member(Service, gen_mod:get_module_opt_hosts(ServerHost, mod_muc))
		andalso ServerHost
    catch _:_ ->
	    false
    end.

%% The size and the horizon.
check(Host, #{xml := Xml}, At, Now, Lang) ->
    case byte_size(Xml) > opt(Host, max_bytes) of
	true ->
	    throw({error, (xmpp:err_policy_violation(<<"The message is too large">>, Lang))
		   #stanza_error{sub_els = [el(<<"too-large">>, [], [])]}});
	false ->
	    ok
    end,
    case At > Now + opt(Host, max_horizon) * 1000000 of
	true ->
	    throw({error, (xmpp:err_not_acceptable(<<"Too far ahead">>, Lang))
		   #stanza_error{sub_els = [el(<<"too-far">>, [], [])]}});
	false ->
	    ok
    end.

count_ok(N, Opt, Host, Lang) ->
    case N >= opt(Host, Opt) of
	true ->
	    throw({error, (xmpp:err_resource_constraint(<<"Too many scheduled messages">>, Lang))
		   #stanza_error{sub_els = [el(<<"too-many">>, [], [])]}});
	false ->
	    ok
    end.

effective(At, Now) when At < Now + ?NEAR_US -> Now;
effective(At, _Now) -> At.

parse_at(Bin, Lang) ->
    try misc:now_to_usec(xmpp_util:decode_timestamp(Bin))
    catch _:_ -> throw({error, xmpp:err_bad_request(<<"at is not an XEP-0082 DateTime">>, Lang)})
    end.

encode_at(Us) ->
    xmpp_util:encode_timestamp(misc:usec_to_now(Us)).

bare(J, Lang) ->
    try jid:decode(J) of
	#jid{lresource = <<>>} = JID -> jid:encode(jid:tolower(JID));
	_ -> throw({error, xmpp:err_bad_request(<<"with must be a bare JID">>, Lang)})
    catch _:{bad_jid, _} ->
	    throw({error, xmpp:err_bad_request(<<"with is not a JID">>, Lang)})
    end.

id(El, Lang) ->
    case fxml:get_tag_attr_s(<<"id">>, El) of
	<<>> -> throw({error, xmpp:err_bad_request(<<"No id">>, Lang)});
	Id -> Id
    end.

new_id() ->
    str:to_hexlist(crypto:strong_rand_bytes(12)).

%% One item changed, or it went meanwhile (released or cancelled).
written(ok, _Lang) -> ok;
written(notfound, Lang) -> throw({error, not_found(Lang)});
written(Err, _Lang) -> store(Err).

%% What the store answered, or internal-server-error.
store(ok) -> ok;
store({ok, Value}) -> Value;
store({error, Reason}) ->
    ?ERROR_MSG("mod_schedule's store failed: ~p", [Reason]),
    throw({error, xmpp:err_internal_server_error()}).

not_found(Lang) ->
    xmpp:err_item_not_found(<<"No such scheduled message">>, Lang).

%%--------------------------------------------------------------------
%% The store
%%--------------------------------------------------------------------
%% One item of the user's waiting (scheduled or failed), or item-not-found.
find(LUser, LServer, Id, Lang) ->
    case (mod(LServer)):get(LUser, LServer, Id) of
	{ok, #{xml := Xml} = Row} ->
	    Row#{msgid => fxml:get_tag_attr_s(<<"id">>, parse_xml(Xml))};
	notfound ->
	    throw({error, not_found(Lang)});
	Err ->
	    store(Err)
    end.

remove_user(LUser, LServer) ->
    (mod(LServer)):remove_user(LUser, LServer),
    ok.

item(#{id := Id, peer := Peer, at := At, silent := Silent, status := Status,
       reason := Reason, text := Text, xml := Xml}, WithPayload, Bare) ->
    Msg = parse_xml(Xml),
    {_, Type} = to_and_type(Msg),
    Origin = [fxml:get_tag_attr_s(<<"id">>, C) || C <- Msg#xmlel.children,
						  is_el(C, <<"origin-id">>, ?NS_SID_0)],
    Attrs = [{<<"id">>, Id}, {<<"to">>, Peer}, {<<"type">>, Type}, {<<"at">>, encode_at(At)}]
	++ [{<<"origin-id">>, O} || [O | _] <- [Origin]]
	++ [{<<"silent">>, <<"true">>} || Silent]
	++ case Status of
	       <<"failed">> -> [{<<"status">>, Status}, {<<"error">>, Reason}]
				   ++ [{<<"text">>, Text} || Text /= <<>>];
	       _ -> []
	   end,
    Payload = [#xmlel{name = <<"forwarded">>, attrs = [{<<"xmlns">>, ?NS_FORWARD}],
		      children = [as_sent(Msg, Bare)]} || WithPayload],
    #xmlel{name = <<"item">>, attrs = Attrs, children = Payload}.

%% The message as it will go: from the user's bare JID.
as_sent(#xmlel{attrs = Attrs} = Msg, Bare) ->
    Msg#xmlel{attrs = [{<<"from">>, jid:encode(Bare)} | lists:keydelete(<<"from">>, 1, Attrs)]}.

parse_xml(Xml) ->
    #xmlel{} = fxml_stream:parse_element(Xml).

%%--------------------------------------------------------------------
%% Told to the user's resources
%%--------------------------------------------------------------------
changed(Host, LUser, Peer, Id, What, Extra) ->
    El = el(<<"changed">>, [{<<"with">>, Peer}, {<<"id">>, Id}, {<<"what">>, What} | Extra], []),
    %% no request to answer: in both namespaces, each client reads its own
    ejabberd_router:route(#message{type = headline, from = jid:make(Host),
				   to = jid:make(LUser, Host), sub_els = [El, legacy_el(El)]}).

%%--------------------------------------------------------------------
%% Errors for what was released
%%--------------------------------------------------------------------
%% An error to the user's bare JID, from the chat it was released to (its
%% bare JID or its domain), with the id of a message released in the last
%% ten minutes: the item is back in the list as failed.
sm_receive_packet(#message{type = error, id = Id, from = #jid{} = From,
			   to = #jid{luser = LUser, lserver = LServer, lresource = <<>>}} = Pkt)
  when LUser /= <<>>, Id /= <<>> ->
    Since = now_us() - ?FAIL_WINDOW_US,
    case catch (mod(LServer)):released(LUser, LServer, Id, Since) of
	{ok, Rows} ->
	    case [{SId, Peer} || {SId, Peer} <- Rows, is_from_chat(From, Peer)] of
		[{SId, Peer} | _] ->
		    {Reason, Text} = error_of(Pkt),
		    fail(LServer, LUser, SId, Peer, Reason, Text, [<<"releasing">>, <<"released">>]);
		[] ->
		    ok
	    end;
	_ ->
	    ok
    end,
    Pkt;
sm_receive_packet(Pkt) ->
    Pkt.

%% The chat's bare JID (a room's occupant too), or its domain.
is_from_chat(#jid{luser = <<>>, lserver = Domain}, Peer) ->
    (jid:decode(Peer))#jid.lserver == Domain;
is_from_chat(From, Peer) ->
    jid:encode(jid:tolower(jid:remove_resource(From))) == Peer.

error_of(Pkt) ->
    case xmpp:get_error(Pkt) of
	#stanza_error{reason = R} = Err ->
	    Reason = case R of
			 #redirect{} -> <<"redirect">>;
			 #gone{} -> <<"gone">>;
			 A when is_atom(A), A /= undefined -> atom_to_binary(A);
			 _ -> <<"undefined-condition">>
		     end,
	    {Reason, xmpp:get_text(Err#stanza_error.text)};
	undefined ->
	    {<<"undefined-condition">>, <<>>}
    end.

%% The item failed: kept in the list as such, and told. From: the
%% statuses it may fail from (releasing, released).
fail(LServer, LUser, Id, Peer, Reason, Text, From) ->
    case (mod(LServer)):set_status(LUser, LServer, Id, From, <<"failed">>, Reason, Text) of
	ok ->
	    changed(LServer, LUser, Peer, Id, <<"failed">>, [{<<"reason">>, Reason}]);
	_ ->
	    ok
    end.

%%--------------------------------------------------------------------
%% The vhost's process: the timer and the release
%%--------------------------------------------------------------------
proc(Host) ->
    gen_mod:get_module_proc(Host, ?MODULE).

%% The process looks again: it sends what is due and sets its timer for
%% the earliest item, which a submit or a change may just have made.
poke(Host) ->
    gen_server:cast(proc(Host), fire).

%% What fell due while the server was down goes out late, at once -- but
%% only once ejabberd has started: during its start the modules after
%% this one (and this one's own hooks, which catch the errors) are not in
%% place yet, and a release then could be routed past them. So at boot the
%% process waits for the ejabberd_started hook (or a minute), and a module
%% started on a running server looks at once.
init([Host, _Opts]) ->
    self() ! startup,
    {ok, {Host, undefined}}.

ejabberd_started() ->
    [poke(Host) || Host <- ejabberd_option:hosts(), gen_mod:is_loaded(Host, ?MODULE)],
    ok.

startup(true, State) ->
    fire(State);
startup(false, {Host, _}) ->
    {Host, erlang:send_after(60000, self(), fire)}.

%% ejabberd has started (asked while it starts, the answer may wait for it).
is_running() ->
    try lists:keymember(ejabberd, 1, application:which_applications(1000))
    catch _:_ -> false
    end.

handle_call(Request, _From, State) ->
    ?WARNING_MSG("Unexpected call: ~p", [Request]),
    {reply, {error, badarg}, State}.

handle_cast(fire, State) ->
    {noreply, fire(State)};
handle_cast(Msg, State) ->
    ?WARNING_MSG("Unexpected cast: ~p", [Msg]),
    {noreply, State}.

handle_info(startup, State) ->
    {noreply, startup(is_running(), State)};
handle_info(fire, State) ->
    {noreply, fire(State)};
handle_info(Info, State) ->
    ?WARNING_MSG("Unexpected info: ~p", [Info]),
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

fire({Host, Timer}) ->
    Timer /= undefined andalso erlang:cancel_timer(Timer),
    release_due(Host),
    sweep(Host),
    {Host, erlang:send_after(wait_ms(Host), self(), fire)}.

wait_ms(Host) ->
    case (mod(Host)):next_wake(Host, ?RECLAIM_US) of
	{ok, At} -> max(0, min(?MAX_WAIT_MS, ceil_ms(At - now_us())));
	none -> ?MAX_WAIT_MS
    end.

ceil_ms(Us) when Us =< 0 -> 0;
ceil_ms(Us) -> (Us + 999) div 1000.

%% Everything due, in at order, a batch at a time.
release_due(Host) ->
    Now = now_us(),
    release_rows(Host, (mod(Host)):due(Host, Now, Now - ?RECLAIM_US, ?BATCH)).

release_rows(Host, {ok, Rows}) ->
    [safe_release(Host, LUser, Id, Peer, Xml) || {Id, LUser, Peer, Xml} <- Rows],
    length(Rows) == ?BATCH andalso release_due(Host),
    ok;
release_rows(Host, Err) ->
    ?ERROR_MSG("Cannot read due scheduled messages on ~ts: ~p", [Host, Err]).

%% One item that cannot be sent (its stored stanza unreadable, a hook
%% failing) is failed, and the others still go.
safe_release(Host, LUser, Id, Peer, Xml) ->
    try release(Host, LUser, Id, Peer, Xml)
    catch Class:Reason:Stack ->
	    ?ERROR_MSG("Cannot release scheduled message ~ts of ~ts@~ts: ~ts",
		       [Id, LUser, Host, misc:format_exception(2, Class, Reason, Stack)]),
	    fail(Host, LUser, Id, Peer, <<"internal-server-error">>, <<>>, [<<"releasing">>])
    end.

%% The release of one item, claimed first so it goes once (on a cluster,
%% whichever node claims it): from the user's bare JID, unless the access
%% option no longer lets the user (a guest's name) or the user blocked the
%% recipient meanwhile, through the user_send_packet hooks
%% (mod_mam, mod_carboncopy, ...) and routed, ejabberd_router taking it to
%% the recipient's session on whatever node; then released.
release(Host, LUser, Id, Peer, Xml) ->
    Now = now_us(),
    case (mod(Host)):claim(LUser, Host, Id, Now, Now - ?RECLAIM_US) of
	true ->
	    case allowed(Host, LUser) of
		true -> send_item(Host, LUser, Id, Peer, Xml);
		false -> fail(Host, LUser, Id, Peer, <<"forbidden">>, <<>>, [<<"releasing">>])
	    end;
	false ->
	    ok
    end.

send_item(Host, LUser, Id, Peer, Xml) ->
    Bare = jid:make(LUser, Host),
    State = #{jid => Bare, lserver => Host, tacky_scheduled => true},
    Msg = (xmpp:decode(parse_xml(Xml), ?NS_CLIENT, []))#message{from = Bare},
    case ejabberd_hooks:run_fold(privacy_check_packet, Host, allow, [State, Msg, out]) of
	allow ->
	    case ejabberd_hooks:run_fold(user_send_packet, Host, {Msg, State}, []) of
		{#message{} = Out, _} ->
		    %% told first: an error the route brings back at
		    %% once is told as failed after it
		    changed(Host, LUser, Peer, Id, <<"released">>, []),
		    ejabberd_router:route(Out),
		    %% failed meanwhile (an error came back at once): stays so
		    (mod(Host)):set_status(LUser, Host, Id, [<<"releasing">>], <<"released">>, <<>>, <<>>),
		    ok;
		_ ->
		    fail(Host, LUser, Id, Peer, <<"not-acceptable">>, <<>>, [<<"releasing">>])
	    end;
	_ ->
	    fail(Host, LUser, Id, Peer, <<"blocked">>, <<>>, [<<"releasing">>])
    end.

%% Released items past the error window are forgotten.
sweep(Host) ->
    (mod(Host)):sweep(Host, now_us() - ?FAIL_WINDOW_US).

%%--------------------------------------------------------------------
%% Small things
%%--------------------------------------------------------------------
now_us() ->
    erlang:system_time(microsecond).



el(Name, Attrs, Children) ->
    #xmlel{name = Name, attrs = [{<<"xmlns">>, ?NS} | Attrs], children = Children}.

xmlns(El) ->
    fxml:get_tag_attr_s(<<"xmlns">>, El).

is_el(#xmlel{name = Name} = El, Name, NSs) when is_list(NSs) -> lists:member(xmlns(El), NSs);
is_el(#xmlel{name = Name} = El, Name, NS) -> xmlns(El) == NS;
is_el(_, _, _) -> false.
