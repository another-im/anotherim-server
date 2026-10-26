%%% mod_schedule: a message sent later, held by the user's own server
%%% (urn:tacky:schedule:0, libtacky's docs/protocol/schedule-0.md).
%%%
%%% A local user submits a <message/> with the time it is to go; the server
%%% keeps it in SQL (the server's SQLite beside the archive, or whatever
%%% sql_type says) and at that time sends it as the user: `from` the user's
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
%%% One process per vhost keeps a timer for the earliest item (at most ten
%%% minutes ahead, when it also forgets the released items past the error
%%% window) and releases what is due in `at` order, at its start too, so
%%% what fell due while the server was down goes late, at once. One node
%%% per vhost: on a cluster each node's process would release the same
%%% items, the claim (an update from scheduled to released) keeping each
%%% to one send.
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
-include("ejabberd_sql_pt.hrl").

-ifdef(TEST).
-compile([export_all, nowarn_export_all]).
-endif.

-define(NS, <<"urn:tacky:schedule:0">>).
-define(NS_SILENT, <<"urn:tacky:silent:0">>).
-define(NS_OMEMO, [<<"eu.siacs.conversations.axolotl">>, <<"urn:xmpp:omemo:2">>]).
-define(NS_OPENPGP, <<"urn:xmpp:openpgp:0">>).
-define(NS_SFS, <<"urn:xmpp:sfs:0">>).

%% Less than this ahead (or past) is sent at once.
-define(NEAR_US, 10000000).
%% An error for a message released this long ago or less makes it failed.
-define(FAIL_WINDOW_US, 600000000).
%% The timer wakes at least this often (and forgets released items then).
-define(MAX_WAIT_MS, 600000).
%% Released per query when many are due at once.
-define(BATCH, 100).

%%--------------------------------------------------------------------
%% gen_mod
%%--------------------------------------------------------------------
%% Without SQLite or PostgreSQL (sql_type unset is odbc, whose connection
%% would block ejabberd's start while it retries) the module does nothing:
%% no disco feature, so no client offers scheduling, and an error in the
%% log saying what to configure.
start(Host, Opts) ->
    case lists:member(ejabberd_option:sql_type(Host), [sqlite, pgsql]) of
	true ->
	    start_store(Host, Opts);
	false ->
	    ?ERROR_MSG("mod_schedule needs sql_type sqlite or pgsql on ~ts (it is ~p): "
		       "it does nothing until then", [Host, ejabberd_option:sql_type(Host)]),
	    {ok, []}
    end.

start_store(Host, Opts) ->
    init_store(Host),
    ejabberd_hooks:add(ejabberd_started, ?MODULE, ejabberd_started, 50),
    {ok, _} = gen_mod:start_child(?MODULE, Host, Opts),
    {ok, [{iq_handler, ejabberd_local, ?NS, process_iq},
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

mod_opt_type(max_horizon) -> econf:pos_int();
mod_opt_type(max_per_chat) -> econf:pos_int();
mod_opt_type(max_total) -> econf:pos_int();
mod_opt_type(max_bytes) -> econf:pos_int();
mod_opt_type(pass_through) -> econf:list(econf:domain()).

mod_options(_Host) ->
    [{max_horizon, 365 * 86400}, {max_per_chat, 100}, {max_total, 500},
     {max_bytes, 262144}, {pass_through, []}].

mod_doc() ->
    #{desc => ["Holds a user's message and sends it later as the user "
	       "(urn:tacky:schedule:0; ejabberd/modules/mod_schedule). SQL only."],
      opts => [{max_horizon, #{value => "Seconds", desc => "How far ahead a message may be scheduled. The default is 365 days."}},
	       {max_per_chat, #{value => "Number", desc => "Items a user may hold for one chat. The default is '100'."}},
	       {max_total, #{value => "Number", desc => "Items a user may hold in all. The default is '500'."}},
	       {max_bytes, #{value => "Bytes", desc => "The largest message, serialised. The default is '262144'."}},
	       {pass_through, #{value => "[Domain]", desc => "Gateways that schedule themselves: a message for one "
				"is answered 'redirect' to it. The default is none."}}]}.

opt(Host, Opt) ->
    gen_mod:get_module_opt(Host, ?MODULE, Opt).

%% The table, made when it is not there. Not ejabberd_sql_schema's
%% update_schema: with sql_schema_multihost and an authentication other
%% than SQL (here: mnesia) it creates nothing, the stock tables coming from
%% the database's schema file instead. SQLite and PostgreSQL; the
%% server_host column is there with either schema (empty with the
%% single-host one, whose queries never name it).
init_store(Host) ->
    case ejabberd_sql:sql_query(
	   Host, fun(DBType, _Version) ->
			 [ejabberd_sql:sql_query_t(Q) || Q <- ddl(DBType)],
			 DBType
		 end) of
	DBType when DBType == sqlite; DBType == pgsql ->
	    ok;
	Other ->
	    ?ERROR_MSG("mod_schedule needs SQLite or PostgreSQL on ~ts: ~p", [Host, Other]),
	    error
    end.

ddl(DBType) when DBType == sqlite; DBType == pgsql ->
    [<<"CREATE TABLE IF NOT EXISTS schedule ("
       " id text NOT NULL,"
       " username text NOT NULL,"
       " server_host text NOT NULL DEFAULT '',"
       " peer text NOT NULL,"
       " msgid text NOT NULL,"
       " at_us bigint NOT NULL,"
       " silent integer NOT NULL DEFAULT 0,"
       " status text NOT NULL,"
       " fail_reason text NOT NULL DEFAULT '',"
       " fail_text text NOT NULL DEFAULT '',"
       " released_us bigint NOT NULL DEFAULT 0,"
       " xml text NOT NULL,"
       " created_us bigint NOT NULL)">>,
     <<"CREATE UNIQUE INDEX IF NOT EXISTS i_schedule_sh_username_id ON schedule (server_host, username, id)">>,
     <<"CREATE INDEX IF NOT EXISTS i_schedule_sh_username_peer ON schedule (server_host, username, peer)">>,
     <<"CREATE INDEX IF NOT EXISTS i_schedule_sh_at ON schedule (server_host, at_us)">>];
ddl(_) ->
    [].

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
    {result, [?NS | Features]};
disco_features(Acc, _From, _To, _Node, _Lang) ->
    Acc.

%% mod_disco runs this hook for the server's disco#info and for a user's
%% bare JID alike: the form is on both, as mod_disco's own server_info is.
disco_info(Acc, Host, mod_disco, <<>>, _Lang) ->
    Field = fun(Var, Opt) -> #xdata_field{var = Var, values = [integer_to_binary(opt(Host, Opt))]} end,
    Acc ++ [#xdata{type = result,
		   fields = [#xdata_field{var = <<"FORM_TYPE">>, type = hidden, values = [?NS]},
			     Field(<<"max-horizon">>, max_horizon),
			     Field(<<"max-per-chat">>, max_per_chat),
			     Field(<<"max-total">>, max_total),
			     Field(<<"max-bytes">>, max_bytes)]}];
disco_info(Acc, _Host, _Module, _Node, _Lang) ->
    Acc.

%%--------------------------------------------------------------------
%% The requests
%%--------------------------------------------------------------------
%% gen_iq_handler decodes the request with this: the xmpp codec knows none
%% of urn:tacky:schedule:0, and would answer bad-request itself.
decode_iq_subel(El) ->
    El.

process_iq(#iq{from = #jid{luser = U, lserver = S}, to = #jid{lserver = S},
	       type = Type, sub_els = Els, lang = Lang} = IQ) when U /= <<>> ->
    try
	case {Type, Els} of
	    {set, [#xmlel{name = <<"schedule">>} = El]} -> submit(IQ, El);
	    {get, [#xmlel{name = <<"list">>} = El]} -> list(IQ, El);
	    {set, [#xmlel{name = <<"replace">>} = El]} -> replace(IQ, El);
	    {set, [#xmlel{name = <<"cancel">>} = El]} -> cancel(IQ, El);
	    {set, [#xmlel{name = <<"release">>} = El]} -> release_now(IQ, El);
	    _ -> throw({error, xmpp:err_bad_request(<<"Unknown request">>, Lang)})
	end
    catch throw:{error, Err} ->
	    xmpp:make_error(IQ, Err)
    end;
process_iq(#iq{lang = Lang} = IQ) ->
    xmpp:make_error(IQ, xmpp:err_forbidden(<<"This server schedules for its own users only">>, Lang)).

submit(#iq{from = From, to = #jid{lserver = Host}, lang = Lang} = IQ, El) ->
    #jid{luser = LUser} = From,
    At = parse_at(fxml:get_tag_attr_s(<<"at">>, El), Lang),
    #{peer := Peer, to_domain := Domain, type := Type} = M = message(El, Lang),
    pass_through(Host, Domain, Lang),
    Type == <<"groupchat">> andalso room_ok(LUser, Host, jid:decode(Peer), Lang),
    Now = now_us(),
    check(Host, M, At, Now, Lang),
    count_ok(count(LUser, Host, Peer), max_per_chat, Host, Lang),
    count_ok(count(LUser, Host, all), max_total, Host, Lang),
    Id = new_id(),
    When = effective(At, Now),
    insert(Host, Id, LUser, Peer, M, When, Now),
    changed(Host, LUser, Peer, Id, <<"added">>, []),
    poke(Host),
    xmpp:make_iq_result(IQ, el(<<"scheduled">>, [{<<"id">>, Id}, {<<"at">>, encode_at(When)}], [])).

insert(LServer, Id, LUser, Peer, #{msgid := MsgId, silent := Silent, xml := Xml}, At, Now) ->
    S = bool_int(Silent),
    Status = <<"scheduled">>,
    Empty = <<>>,
    Zero = 0,
    case ejabberd_sql:sql_query(
	   LServer,
	   ?SQL_INSERT("schedule",
		       ["id=%(Id)s",
			"username=%(LUser)s",
			"server_host=%(LServer)s",
			"peer=%(Peer)s",
			"msgid=%(MsgId)s",
			"at_us=%(At)d",
			"silent=%(S)d",
			"status=%(Status)s",
			"fail_reason=%(Empty)s",
			"fail_text=%(Empty)s",
			"released_us=%(Zero)d",
			"xml=%(Xml)s",
			"created_us=%(Now)d"])) of
	{updated, 1} ->
	    ok;
	Err ->
	    ?ERROR_MSG("Cannot store a scheduled message of ~ts@~ts: ~p", [LUser, LServer, Err]),
	    throw({error, xmpp:err_internal_server_error()})
    end.

list(#iq{from = #jid{luser = LUser}, to = #jid{lserver = Host}, lang = Lang} = IQ, El) ->
    With = case fxml:get_tag_attr(<<"with">>, El) of
	       false -> all;
	       {value, W} -> bare(W, Lang)
	   end,
    Bare = jid:make(LUser, Host),
    Items = [item(Row, With /= all, Bare) || Row <- rows(LUser, Host, With)],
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
    #{msgid := MsgId, silent := Silent, xml := Xml} = M,
    S = bool_int(Silent),
    written(ejabberd_sql:sql_query(
	   Host,
	   ?SQL("update schedule set msgid=%(MsgId)s, silent=%(S)d, xml=%(Xml)s, at_us=%(When)d, "
		"status='scheduled', fail_reason='', fail_text='' "
		"where username=%(LUser)s and %(Host)H and id=%(Id)s and status<>'released'")), Lang),
    changed(Host, LUser, Peer, Id, <<"changed">>, []),
    poke(Host),
    xmpp:make_iq_result(IQ).

cancel(#iq{from = #jid{luser = LUser}, to = #jid{lserver = Host}, lang = Lang} = IQ, El) ->
    Id = id(El, Lang),
    #{peer := Peer} = find(LUser, Host, Id, Lang),
    written(ejabberd_sql:sql_query(
	      Host,
	      ?SQL("delete from schedule where username=%(LUser)s and %(Host)H "
		   "and id=%(Id)s and status<>'released'")), Lang),
    changed(Host, LUser, Peer, Id, <<"cancelled">>, []),
    xmpp:make_iq_result(IQ).

release_now(#iq{from = #jid{luser = LUser}, to = #jid{lserver = Host}, lang = Lang} = IQ, El) ->
    Id = id(El, Lang),
    find(LUser, Host, Id, Lang),
    Now = now_us(),
    written(ejabberd_sql:sql_query(
	      Host,
	      ?SQL("update schedule set at_us=%(Now)d, status='scheduled', fail_reason='', fail_text='' "
		   "where username=%(LUser)s and %(Host)H and id=%(Id)s and status<>'released'")), Lang),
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

%% The marker of urn:tacky:silent:0, or XEP-0334's proposed <no-notify/>.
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

%% One row changed, or the item went meanwhile (released or cancelled).
written({updated, 1}, _Lang) -> ok;
written(_, Lang) -> throw({error, not_found(Lang)}).

not_found(Lang) ->
    xmpp:err_item_not_found(<<"No such scheduled message">>, Lang).

%%--------------------------------------------------------------------
%% The store
%%--------------------------------------------------------------------
%% The user's items that are not released, all or one chat's, in at order.
rows(LUser, LServer, all) ->
    select(ejabberd_sql:sql_query(
	     LServer,
	     ?SQL("select @(id)s, @(peer)s, @(at_us)d, @(silent)d, @(status)s, @(fail_reason)s, "
		  "@(fail_text)s, @(xml)s from schedule where username=%(LUser)s and %(LServer)H "
		  "and status<>'released' order by at_us")));
rows(LUser, LServer, Peer) ->
    select(ejabberd_sql:sql_query(
	     LServer,
	     ?SQL("select @(id)s, @(peer)s, @(at_us)d, @(silent)d, @(status)s, @(fail_reason)s, "
		  "@(fail_text)s, @(xml)s from schedule where username=%(LUser)s and %(LServer)H "
		  "and peer=%(Peer)s and status<>'released' order by at_us"))).

select({selected, Rows}) ->
    [#{id => Id, peer => Peer, at => At, silent => Silent == 1, status => Status,
       reason => Reason, text => Text, xml => Xml}
     || {Id, Peer, At, Silent, Status, Reason, Text, Xml} <- Rows];
select(Err) ->
    ?ERROR_MSG("Cannot read scheduled messages: ~p", [Err]),
    throw({error, xmpp:err_internal_server_error()}).

%% One item of the user's that is not released yet, or item-not-found.
find(LUser, LServer, Id, Lang) ->
    case select(ejabberd_sql:sql_query(
		  LServer,
		  ?SQL("select @(id)s, @(peer)s, @(at_us)d, @(silent)d, @(status)s, @(fail_reason)s, "
		       "@(fail_text)s, @(xml)s from schedule where username=%(LUser)s and %(LServer)H "
		       "and id=%(Id)s and status<>'released'"))) of
	[#{xml := Xml} = Row] ->
	    Row#{msgid => fxml:get_tag_attr_s(<<"id">>, parse_xml(Xml))};
	[] ->
	    throw({error, not_found(Lang)})
    end.

count(LUser, LServer, all) ->
    count(ejabberd_sql:sql_query(
	    LServer,
	    ?SQL("select @(count(*))d from schedule where username=%(LUser)s and %(LServer)H "
		 "and status<>'released'")));
count(LUser, LServer, Peer) ->
    count(ejabberd_sql:sql_query(
	    LServer,
	    ?SQL("select @(count(*))d from schedule where username=%(LUser)s and %(LServer)H "
		 "and peer=%(Peer)s and status<>'released'"))).

count({selected, [{N}]}) ->
    N;
count(Err) ->
    ?ERROR_MSG("Cannot count scheduled messages: ~p", [Err]),
    throw({error, xmpp:err_internal_server_error()}).

remove_user(LUser, LServer) ->
    ejabberd_sql:sql_query(
      LServer,
      ?SQL("delete from schedule where username=%(LUser)s and %(LServer)H")),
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
    ejabberd_router:route(#message{type = headline, from = jid:make(Host),
				   to = jid:make(LUser, Host), sub_els = [El]}).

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
    case ejabberd_sql:sql_query(
	   LServer,
	   ?SQL("select @(id)s, @(peer)s from schedule where username=%(LUser)s and %(LServer)H "
		"and msgid=%(Id)s and status='released' and released_us>=%(Since)d")) of
	{selected, Rows} ->
	    case [{SId, Peer} || {SId, Peer} <- Rows, is_from_chat(From, Peer)] of
		[{SId, Peer} | _] ->
		    {Reason, Text} = error_of(Pkt),
		    fail(LServer, LUser, SId, Peer, Reason, Text, <<"released">>);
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

%% The item failed: kept in the list as such, and told.
fail(LServer, LUser, Id, Peer, Reason, Text, From) ->
    case ejabberd_sql:sql_query(
	   LServer,
	   ?SQL("update schedule set status='failed', fail_reason=%(Reason)s, fail_text=%(Text)s "
		"where username=%(LUser)s and %(LServer)H and id=%(Id)s and status=%(From)s")) of
	{updated, 1} ->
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
    case ejabberd_sql:sql_query(
	   Host,
	   ?SQL("select @(at_us)d from schedule where %(Host)H and status='scheduled' "
		"order by at_us limit 1")) of
	{selected, [{At}]} ->
	    max(0, min(?MAX_WAIT_MS, ceil_ms(At - now_us())));
	_ ->
	    ?MAX_WAIT_MS
    end.

ceil_ms(Us) when Us =< 0 -> 0;
ceil_ms(Us) -> (Us + 999) div 1000.

%% Everything due, in at order, a batch at a time.
release_due(Host) ->
    Now = now_us(),
    Limit = ?BATCH,
    case ejabberd_sql:sql_query(
	   Host,
	   ?SQL("select @(id)s, @(username)s, @(peer)s, @(xml)s from schedule "
		"where %(Host)H and status='scheduled' and at_us<=%(Now)d "
		"order by at_us limit %(Limit)d")) of
	{selected, Rows} ->
	    [safe_release(Host, LUser, Id, Peer, Xml) || {Id, LUser, Peer, Xml} <- Rows],
	    length(Rows) == Limit andalso release_due(Host),
	    ok;
	Err ->
	    ?ERROR_MSG("Cannot read due scheduled messages on ~ts: ~p", [Host, Err])
    end.

%% One item that cannot be sent (its stored stanza unreadable, a hook
%% failing) is failed, and the others still go.
safe_release(Host, LUser, Id, Peer, Xml) ->
    try release(Host, LUser, Id, Peer, Xml)
    catch Class:Reason:Stack ->
	    ?ERROR_MSG("Cannot release scheduled message ~ts of ~ts@~ts: ~ts",
		       [Id, LUser, Host, misc:format_exception(2, Class, Reason, Stack)]),
	    fail(Host, LUser, Id, Peer, <<"internal-server-error">>, <<>>, <<"released">>)
    end.

%% The release of one item, claimed first so it goes once: from the user's
%% bare JID, unless the user blocked the recipient meanwhile, through the
%% user_send_packet hooks (mod_mam, mod_carboncopy, ...) and routed.
release(Host, LUser, Id, Peer, Xml) ->
    Now = now_us(),
    case ejabberd_sql:sql_query(
	   Host,
	   ?SQL("update schedule set status='released', released_us=%(Now)d "
		"where username=%(LUser)s and %(Host)H and id=%(Id)s and status='scheduled'")) of
	{updated, 1} ->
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
			    ejabberd_router:route(Out);
			_ ->
			    fail(Host, LUser, Id, Peer, <<"not-acceptable">>, <<>>, <<"released">>)
		    end;
		_ ->
		    fail(Host, LUser, Id, Peer, <<"blocked">>, <<>>, <<"released">>)
	    end;
	_ ->
	    ok
    end.

%% Released items past the error window are forgotten.
sweep(Host) ->
    Before = now_us() - ?FAIL_WINDOW_US,
    ejabberd_sql:sql_query(
      Host,
      ?SQL("delete from schedule where %(Host)H and status='released' and released_us<%(Before)d")).

%%--------------------------------------------------------------------
%% Small things
%%--------------------------------------------------------------------
now_us() ->
    erlang:system_time(microsecond).

bool_int(true) -> 1;
bool_int(false) -> 0.

el(Name, Attrs, Children) ->
    #xmlel{name = Name, attrs = [{<<"xmlns">>, ?NS} | Attrs], children = Children}.

xmlns(El) ->
    fxml:get_tag_attr_s(<<"xmlns">>, El).

is_el(#xmlel{name = Name} = El, Name, NS) -> xmlns(El) == NS;
is_el(_, _, _) -> false.
