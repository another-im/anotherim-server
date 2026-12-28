%%% mod_account_quota: one storage quota per account (bare JID) over what
%%% the server keeps for it, and another for the files it sent by HTTP upload
%%% (mod_account_quota_uploads). Either limit is the option's, or the
%%% account's own (mod_account_quota_limits), which the commands of
%%% mod_account_quota_admin change while ejabberd runs. What follows is the
%%% first quota, `messages` in those commands.
%%%
%%% Counted, in bytes of serialised XML:
%%%
%%%   pep       every item of every node on the account's bare JID (the
%%%             avatar, OMEMO, bookmarks, the sync store, sticker packs,
%%%             saved GIFs and apps...)
%%%   vcard     its vCard (vcard-temp, with the avatar's PHOTO)
%%%   private   its private XML storage (XEP-0049)
%%%   offline   the messages in its offline spool
%%%   mam       its message archive (mod_mam on SQL: the xml column of its
%%%             rows, measured by the database)
%%%
%%% The policy is soft. Nothing a client does is refused for the archive:
%%% a cleanup (every cleanup_interval, and by ejabberdctl) deletes the
%%% oldest archived messages of every account past `limit` until it is
%%% within it again. Nothing else is ever deleted: PEP, the vCard, private
%%% storage and the spool stay as they are. What cannot be trimmed -- the
%%% "kept" part, PEP + vCard + private storage -- is bounded at the one
%%% write that grows without a natural bound, a PEP publish: one that
%%% would take the kept part past `limit` is refused, before mod_pubsub
%%% stores it, with <resource-constraint/> (type wait). The archive and the
%%% spool never cause a refusal (the archive is trimmed; the spool is
%%% mod_offline's, bounded by max_user_offline_messages, and written by
%%% others). A publish that does not grow the account always passes.
%%%
%%% The PEP side is the router's filter_packet hook (an IQ set to a local
%%% account's bare JID with a <publish/>, from its sessions or a component
%%% privileged for it, XEP-0356) and a ledger kept by mod_pubsub's hooks;
%%% ejabberd 26.09's mod_pubsub has no byte limit of its own (max_items_node
%%% counts items, a node's max_payload_size bounds one item, its
%%% pubsub_publish_item hook runs after the item is stored).
%%%
%%% The ledger is a cache, never the truth: an ordered_set in Mnesia,
%%% ram_copies (rows {{User, Server}, Node, ItemId} -> bytes, read as one
%%% account's range), rebuilt for an account from mod_pubsub's own storage
%%% (its node plugins, Mnesia or SQL) the first time the account publishes
%%% after a start, and again whenever a publish would be refused (at most
%%% once in ?REBUILD_PAUSE): what changed without a hook -- an item evicted
%%% by a node's max_items, a purge, an expired item -- only ever made the
%%% ledger larger than the truth, so a refusal is decided on the storage.
%%% The account's vCard and private storage are read at each rebuild (the
%%% rest of the kept part). The cleanup reads the storage, not the ledger.
%%%
%%% The archive's size is one aggregate query: per page of accounts in
%%% the cleanup (the archive's usernames in its index order, from the last
%%% one seen), per account in the commands; the oldest rows are found and
%%% deleted on the (server_host, username, timestamp) index
%%% (mod_account_quota_sql). The same run tells an account's person when
%%% 80 and 95 per cent of `limit` are used (mod_account_quota_told). In a cluster the timer's cleanup runs on one
%%% node (the least of the cluster's names); the commands run where asked.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_account_quota).
-behaviour(gen_mod).
-behaviour(gen_server).

-export([start/2, stop/1, reload/3, depends/2, mod_opt_type/1, mod_options/1, mod_doc/0]).
-export([filter_packet/1, pubsub_publish_item/6, pubsub_delete_item/5,
	 pubsub_delete_node/4, remove_user/2]).
-export([usage/2, total/2, cleanup_account/2, cleanup_host/1, limit/2, applies/2, with_account/3, leader/0, cmd_error/3]).
-export([account_quota_usage/2, account_quota_cleanup/0, account_quota_cleanup_account/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).
-include_lib("xmpp/include/xmpp.hrl").
-include("logger.hrl").
-include("pubsub.hrl").
-include("translate.hrl").
-include("ejabberd_commands.hrl").

-ifdef(TEST).
-export([payload_size/1, rebuild/2, node_rows/2, ledger/2, total/1, set_pause/1, leader/0, account/6]).
-endif.

%% the least time between two rebuilds of one account a refusal asks for,
%% in milliseconds (the tests make it 0)
-define(REBUILD_PAUSE, 10000).

-record(account_quota_item, {key :: {{binary(), binary()}, binary(), binary()},
			     size :: non_neg_integer()}).
-record(account_quota_account, {us :: {binary(), binary()},
				rebuilt :: integer(),
				kept = 0 :: non_neg_integer()}).

%%--------------------------------------------------------------------
%% gen_mod
%%--------------------------------------------------------------------
start(Host, Opts) ->
    ejabberd_mnesia:create(?MODULE, account_quota_item,
			   [{ram_copies, [node()]}, {type, ordered_set},
			    {attributes, record_info(fields, account_quota_item)}]),
    ejabberd_mnesia:create(?MODULE, account_quota_account,
			   [{ram_copies, [node()]},
			    {attributes, record_info(fields, account_quota_account)}]),
    %% (its error is logged: a quota does not keep ejabberd from starting)
    _ = mod_account_quota_limits:init(Host),
    _ = mod_account_quota_told:init(Host),
    mod_account_quota_uploads:init(),
    ok = mod_account_quota_board:start(Host, Opts),
    {ok, _} = gen_mod:start_child(?MODULE, Host, Opts),
    {ok, hooks()}.

hooks() ->
    [{commands, commands() ++ mod_account_quota_admin:commands()},
     {hook, filter_packet, filter_packet, 50, global},
     {hook, pubsub_publish_item, pubsub_publish_item, 50},
     {hook, pubsub_delete_item, pubsub_delete_item, 50},
     {hook, pubsub_delete_node, pubsub_delete_node, 50},
     {hook, http_upload_slot_request, mod_account_quota_uploads, slot_request, 50},
     {hook, http_upload_delete_file, mod_account_quota_uploads, delete_file, 50},
     {hook, register_user, mod_account_quota_uploads, register_user, 50},
     {hook, adhoc_local_commands, mod_account_quota_adhoc, adhoc_local_commands, 60},
     {hook, remove_user, remove_user, 50}].

stop(Host) ->
    _ = mod_account_quota_board:stop(Host),
    gen_mod:stop_child(?MODULE, Host).

reload(Host, _NewOpts, _OldOpts) ->
    gen_server:cast(gen_mod:get_module_proc(Host, ?MODULE), schedule).

depends(_Host, _Opts) ->
    [{mod_pubsub, soft}, {mod_mam, soft}, {mod_http_upload, soft}].

mod_opt_type(limit) -> econf:pos_int(infinity);
mod_opt_type(uploads_limit) -> econf:non_neg_int(infinity);
mod_opt_type(board) -> econf:binary();
mod_opt_type(access) -> econf:acl();
mod_opt_type(provider_access) -> econf:acl();
mod_opt_type(cleanup_interval) -> econf:timeout(second, infinity);
mod_opt_type(cleanup_batch) -> econf:pos_int();
mod_opt_type(delete_batch) -> econf:pos_int().

mod_options(_Host) ->
    [{limit, 134217728},
     {uploads_limit, infinity},
     {board, <<>>},
     {access, all},
     {provider_access, none},
     {cleanup_interval, timer:hours(1)},
     {cleanup_batch, 500},
     {delete_batch, 1000}].

mod_doc() ->
    #{desc => [?T("One storage quota per account over PEP, the vCard, private storage, "
		  "the offline spool and the message archive: the oldest archived messages "
		  "of an account past it are deleted by a periodic cleanup, and a PEP publish "
		  "that would take PEP, vCard and private storage past it is refused with "
		  "<resource-constraint/> (ejabberd/modules/mod_account_quota).")],
      opts => [{limit, #{value => "Bytes",
			 desc => ?T("The quota; the default is 128 MiB (134217728).")}},
	       {uploads_limit, #{value => "Bytes | infinity",
				 desc => ?T("The files an account may keep with mod_http_upload: a slot for "
					    "one past it is refused, 0 refuses all; the default is infinity.")}},
	       {board, #{value => "Path",
			 desc => ?T("Where the programs that keep files of the accounts tell each other how much "
				    "(mod_account_quota_board); not used when there is no such directory.")}},
	       {access, #{value => "AccessName",
			  desc => ?T("The accounts the quota holds for; the default is 'all'.")}},
	       {provider_access, #{value => "AccessName",
				   desc => ?T("The components that may set an account's own limits by an ad-hoc "
					      "command (one sign-on's connector); the default is 'none'.")}},
	       {cleanup_interval, #{value => "timeout() | infinity",
				    desc => ?T("How often the archives are trimmed; the default is 1 hour.")}},
	       {cleanup_batch, #{value => "Number",
				 desc => ?T("Accounts one query of the cleanup measures; the default is 500.")}},
	       {delete_batch, #{value => "Number",
				desc => ?T("Archived messages one query deletes at most; the default is 1000.")}}]}.

%%--------------------------------------------------------------------
%% The timer: one process per host
%%--------------------------------------------------------------------
init([Host, _Opts]) ->
    {ok, schedule({Host, undefined})}.

handle_call(_Request, _From, State) ->
    {reply, ok, State}.

handle_cast(schedule, State) ->
    {noreply, schedule(State)};
handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info({timeout, TRef, cleanup}, {Host, TRef} = State) ->
    _ = mod_account_quota_limits:ready(Host),
    _ = leader() andalso cleanup_host(Host),
    {noreply, schedule(State)};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

schedule({Host, TRef}) ->
    misc:cancel_timer(TRef),
    case gen_mod:get_module_opt(Host, ?MODULE, cleanup_interval) of
	infinity -> {Host, undefined};
	Ms -> {Host, erlang:start_timer(Ms, self(), cleanup)}
    end.

%% Whether this node runs the timer's cleanups: one node of a cluster.
leader() ->
    lists:min(ejabberd_cluster:get_nodes()) == node().

%%--------------------------------------------------------------------
%% Usage and the cleanup
%%--------------------------------------------------------------------

%% What the server keeps for the account, by part, in bytes.
-spec usage(binary(), binary()) -> [{atom(), non_neg_integer()}].
usage(U, S) ->
    Mam = case mod_account_quota_sql:available(S) andalso mod_account_quota_sql:mam_bytes(S, U) of
	      {ok, N} -> N;
	      _ -> 0
	  end,
    Parts = [{pep, pep_stored({U, S})}, {vcard, vcard_bytes(U, S)}, {private, private_bytes(U, S)},
	     {offline, offline_bytes(U, S)}, {mam, Mam}],
    Parts ++ [{total, lists:sum([B || {_, B} <- Parts])},
	      {limit, case limit(U, S) of infinity -> 0; Limit -> Limit end}].

%% Their sum, or an error when the archive cannot be measured: what decides
%% whether something is deleted.
-spec total(binary(), binary()) -> {ok, non_neg_integer()} | {error, any()}.
total(U, S) ->
    case not mod_account_quota_sql:available(S) orelse mod_account_quota_sql:mam_bytes(S, U) of
	true -> {ok, rest(U, S)};
	{ok, Mam} -> {ok, Mam + rest(U, S)};
	Err -> Err
    end.

rest(U, S) ->
    pep_stored({U, S}) + vcard_bytes(U, S) + private_bytes(U, S) + offline_bytes(U, S).

%% The account's archive trimmed to the quota: {ok, Rows, Bytes} deleted.
-spec cleanup_account(binary(), binary()) -> {ok, non_neg_integer(), non_neg_integer()} | {error, any()}.
cleanup_account(U, S) ->
    case applies(U, S) andalso mod_account_quota_sql:available(S)
	andalso mod_account_quota_sql:mam_bytes(S, U) of
	{ok, Mam} ->
	    %% an own limit that cannot be read deletes nothing
	    case mod_account_quota_limits:own(messages, U, S) of
		{ok, Limit} -> trim(U, S, Mam, Limit);
		none -> trim(U, S, Mam, limit(S));
		Err -> Err
	    end;
	false -> {ok, 0, 0};
	Err -> Err
    end.

%% Every account of the host with an archive, a page of them at a time:
%% {ok, Accounts trimmed, Rows, Bytes} deleted.
-spec cleanup_host(binary()) -> {ok, non_neg_integer(), non_neg_integer(), non_neg_integer()} | {error, any()}.
cleanup_host(S) ->
    case mod_account_quota_sql:available(S) of
	true ->
	    case mod_account_quota_limits:all(S) of
		{ok, Own} -> pages(S, Own, told(S), <<>>, {0, 0, 0});
		{error, Reason} = Err ->
		    ?WARNING_MSG("The accounts' own limits on ~ts cannot be read, no archive is trimmed: ~p", [S, Reason]),
		    Err
	    end;
	false -> {ok, 0, 0, 0}
    end.

%% The marks the accounts were told of; none when they cannot be read, and
%% then nobody is told of anything.
told(S) ->
    case mod_account_quota_told:all(S) of
	{ok, Told} ->
	    Told;
	{error, Reason} ->
	    ?WARNING_MSG("Nobody on ~ts is told how much of the quota is used: ~p", [S, Reason]),
	    none
    end.

pages(S, Own, Told, After, {A, R, B} = Acc) ->
    case mod_account_quota_sql:mam_page(S, After, gen_mod:get_module_opt(S, ?MODULE, cleanup_batch)) of
	{ok, []} ->
	    %% those who were told and have no archive any more
	    _ = [account(S, U, 0, maps:is_key(U, Own), Old, Acc) || is_map(Told), {U, Old} <- maps:to_list(Told)],
	    {ok, A, R, B};
	{ok, Page} ->
	    {Last, _} = lists:last(Page),
	    Acc1 = lists:foldl(fun({U, Mam}, Acc0) ->
				       account(S, U, Mam, maps:is_key(U, Own), mark(U, Told), Acc0)
			       end, Acc, Page),
	    pages(S, Own, seen(Page, Told), Last, Acc1);
	{error, Reason} = Err ->
	    ?WARNING_MSG("The archive of ~ts cannot be measured for the account quota: ~p", [S, Reason]),
	    Err
    end.

mark(_, none) -> none;
mark(U, Told) -> maps:get(U, Told, 0).

seen(_, none) -> none;
seen(Page, Told) -> maps:without([U || {U, _} <- Page], Told).

%% A room's archive is under its JID (name@service), not an account's.
account(S, U, Mam, HasOwn, Old, {A, R, B} = Acc) ->
    case binary:match(U, <<"@">>) == nomatch andalso limit(U, S, HasOwn) of
	false -> Acc;
	{error, _} -> Acc;
	infinity -> tell(U, S, HasOwn, Old, 0, infinity), Acc;
	Limit ->
	    Use = Mam + rest(U, S),
	    tell(U, S, HasOwn, Old, Use, Limit),
	    %% before anything is deleted its own limit is asked for: it may be
	    %% of later than the start of a long run
	    case Use > Limit andalso cleanup_account(U, S) of
		{ok, Rows, Bytes} when Rows > 0 -> {A + 1, R + Rows, B + Bytes};
		_ -> Acc
	    end
    end.

limit(U, S, HasOwn) ->
    case applies(U, S) of
	false -> infinity;
	true when not HasOwn -> limit(S);
	true ->
	    case mod_account_quota_limits:own(messages, U, S) of
		none -> limit(S);
		{ok, Limit} -> Limit;
		Err -> Err
	    end
    end.

%% Told by a limit of its own that is of later: in the next run.
tell(_, _, _, none, _, _) ->
    ok;
tell(U, S, HasOwn, Old, Use, Limit) ->
    case HasOwn orelse mod_account_quota_told:changes(Old, Use, Limit) == false
	orelse mod_account_quota_limits:own(messages, U, S) == none of
	true -> mod_account_quota_told:tell(U, S, Old, Use, Limit);
	false -> ok
    end.

%% The oldest archived messages deleted until the account is within the
%% quota, or its archive is empty.
trim(U, S, Mam, Limit) ->
    Over = over(U, S, Mam, Limit),
    case Over > 0 andalso Mam > 0 of
	true ->
	    Jid = jid:encode(jid:make(U, S)),
	    case mod_account_quota_sql:trim(S, U, Over, gen_mod:get_module_opt(S, ?MODULE, delete_batch)) of
		{ok, Rows, Bytes} = Res ->
		    ?INFO_MSG("Account quota: ~B archived messages (~B bytes) of ~ts deleted, ~B bytes over",
			      [Rows, Bytes, Jid, Over]),
		    Res;
		{error, Reason} = Err ->
		    ?WARNING_MSG("Account quota: the archive of ~ts cannot be trimmed: ~p", [Jid, Reason]),
		    Err
	    end;
	false ->
	    {ok, 0, 0}
    end.

over(_, _, _, infinity) -> 0;
over(U, S, Mam, Limit) -> Mam + rest(U, S) - Limit.

applies(U, S) ->
    acl:match_rule(S, gen_mod:get_module_opt(S, ?MODULE, access), jid:make(U, S)) == allow.

limit(S) ->
    gen_mod:get_module_opt(S, ?MODULE, limit).

%% The account's: its own, else the option's.
-spec limit(binary(), binary()) -> mod_account_quota_limits:limit().
limit(U, S) ->
    case mod_account_quota_limits:own(messages, U, S) of
	{ok, Limit} -> Limit;
	_ -> limit(S)
    end.

%% PEP as the storage has it (the ledger's total if it cannot be read).
pep_stored({U, S} = US) ->
    Host = {U, S, <<>>},
    case catch mod_pubsub:tree_action(Host, get_nodes, [Host]) of
	Nodes when is_list(Nodes) ->
	    lists:sum([Size || N <- Nodes, #account_quota_item{size = Size} <- node_rows(US, N)]);
	_ ->
	    total(US)
    end.

vcard_bytes(U, S) ->
    case gen_mod:is_loaded(S, mod_vcard) andalso mod_vcard:get_vcard(U, S) of
	Els when is_list(Els) -> payload_size(Els);
	_ -> 0
    end.

private_bytes(U, S) ->
    case gen_mod:is_loaded(S, mod_private) andalso mod_private:get_data(U, S) of
	Els when is_list(Els) -> payload_size(Els);
	_ -> 0
    end.

offline_bytes(U, S) ->
    case gen_mod:is_loaded(S, mod_offline)
	andalso (gen_mod:db_mod(S, mod_offline)):read_message_headers(U, S) of
	Msgs when is_list(Msgs) -> payload_size([El || {_, _, _, _, El} <- Msgs]);
	_ -> 0
    end.

%%--------------------------------------------------------------------
%% The commands
%%--------------------------------------------------------------------
commands() ->
    [#ejabberd_commands{name = account_quota_usage, tags = [accounts],
			desc = "What the server keeps for an account, by part, in bytes",
			longdesc = "pep, vcard, private, offline and mam (the message archive), "
				   "their total and the account's limit, 0 for none (mod_account_quota).",
			module = ?MODULE, function = account_quota_usage,
			args = [{user, binary}, {host, binary}],
			args_desc = ["Username", "Server name"],
			args_example = [<<"alice">>, <<"example.com">>],
			result = {usage, {list, {part, {tuple, [{part, string}, {bytes, integer}]}}}},
			result_example = [{<<"pep">>, 52000}, {<<"mam">>, 1200000}],
			result_desc = "Each part and its bytes"},
     #ejabberd_commands{name = account_quota_cleanup, tags = [accounts],
			desc = "Trim the archives of all accounts past their quota, now",
			longdesc = "The oldest archived messages of each account past its limit are deleted "
				   "until it is within it (mod_account_quota), on every host.",
			module = ?MODULE, function = account_quota_cleanup,
			args = [], result = {res, restuple},
			result_example = {ok, <<"2 accounts trimmed: 1200 archived messages (130023424 bytes) deleted">>}},
     #ejabberd_commands{name = account_quota_cleanup_account, tags = [accounts],
			desc = "Trim one account's archive to its quota, now",
			module = ?MODULE, function = account_quota_cleanup_account,
			args = [{user, binary}, {host, binary}],
			args_desc = ["Username", "Server name"],
			args_example = [<<"alice">>, <<"example.com">>],
			result = {res, restuple},
			result_example = {ok, <<"alice@example.com: 600 archived messages (65011712 bytes) deleted">>}}].

account_quota_usage(User, Host) ->
    with_account(User, Host,
		 fun(U, S) -> [{atom_to_binary(Part), Bytes} || {Part, Bytes} <- usage(U, S)] end).

account_quota_cleanup() ->
    Res = [cleanup_host(H) || H <- ejabberd_option:hosts(), gen_mod:is_loaded(H, ?MODULE)],
    case [Reason || {error, Reason} <- Res] of
	[] ->
	    {A, R, B} = lists:foldl(fun({ok, A0, R0, B0}, {A1, R1, B1}) -> {A0 + A1, R0 + R1, B0 + B1} end,
				    {0, 0, 0}, Res),
	    {ok, iolist_to_binary(io_lib:format("~B accounts trimmed: ~B archived messages (~B bytes) deleted",
						[A, R, B]))};
	[Reason | _] ->
	    cmd_error(db_failure, "The archive cannot be trimmed: ~p", [Reason])
    end.

account_quota_cleanup_account(User, Host) ->
    with_account(
      User, Host,
      fun(U, S) ->
	      case cleanup_account(U, S) of
		  {ok, R, B} ->
		      {ok, iolist_to_binary(io_lib:format("~ts: ~B archived messages (~B bytes) deleted",
							  [jid:encode(jid:make(U, S)), R, B]))};
		  {error, Reason} ->
		      cmd_error(db_failure, "The archive cannot be trimmed: ~p", [Reason])
	      end
      end).

with_account(User, Host, F) ->
    S = jid:nameprep(Host),
    U = jid:nodeprep(User),
    if S == error -> cmd_error(invalid_host, "Malformed server name", []);
       U == error; U == <<>> -> cmd_error(invalid_user, "Malformed username", []);
       true ->
	    case gen_mod:is_loaded(S, ?MODULE) of
		true -> F(U, S);
		false -> cmd_error(invalid_host, "mod_account_quota does not run on ~ts", [Host])
	    end
    end.

%% ejabberd's extended error, which ejabberdctl prints as "Error: Kind: Text".
cmd_error(Kind, Format, Args) ->
    {error, Kind, 1, iolist_to_binary(io_lib:format(Format, Args))}.

%%--------------------------------------------------------------------
%% The check, before mod_pubsub
%%--------------------------------------------------------------------
-spec filter_packet(stanza() | drop) -> stanza() | drop.
filter_packet(#iq{type = set, to = #jid{luser = U, lserver = S, lresource = <<>>}} = IQ)
  when U /= <<>> ->
    case gen_mod:is_loaded(S, ?MODULE) andalso publish(IQ) of
	{Node, Items} ->
	    case allowed({U, S}, Node, Items) of
		true ->
		    IQ;
		false ->
		    ?INFO_MSG("PEP publish to ~ts of ~ts refused: the account's quota is full",
			      [Node, jid:encode(jid:make(U, S))]),
		    Txt = ?T("The account's storage is full"),
		    ejabberd_router:route_error(IQ, xmpp:err_resource_constraint(Txt, xmpp:get_lang(IQ))),
		    drop
	    end;
	false ->
	    IQ
    end;
filter_packet(Packet) ->
    Packet.

%% {Node, [#ps_item{}]} of a publish, else false.
publish(IQ) ->
    try xmpp:try_subtag(IQ, #pubsub{}) of
	#pubsub{publish = #ps_publish{node = Node, items = Items}} -> {Node, Items};
	_ -> false
    catch _:{xmpp_codec, _} -> false
    end.

allowed({U, S} = US, Node, Items) ->
    case applies(U, S) andalso limit(U, S) of
	None when None == false; None == infinity ->
	    true;
	Limit ->
	    case mnesia:dirty_read(account_quota_account, US) of
		[] -> rebuild(US, now_ms());
		_ -> ok
	    end,
	    fits(US, Node, Items, Limit) orelse
		(rebuild_due(US) andalso rebuild(US, now_ms()) == ok andalso fits(US, Node, Items, Limit))
		orelse fits_evicting(US, Node, Items, Limit)
    end.

%% Whether the publish leaves the kept part within Limit, by the ledger:
%% the items' new sizes in place of the sizes their ids have now.
fits(US, Node, Items, Limit) ->
    New = lists:sum([payload_size(Els) || #ps_item{sub_els = Els} <- Items]),
    Old = lists:sum([size_of(US, Node, Id) || #ps_item{id = Id} <- Items, Id /= <<>>]),
    New =< Old orelse kept(US) - Old + New =< Limit.

size_of(US, Node, Id) ->
    case mnesia:dirty_read(account_quota_item, {US, Node, Id}) of
	[#account_quota_item{size = Size}] -> Size;
	[] -> 0
    end.

%% The kept part by the ledger: PEP, and the vCard and private storage as
%% the last rebuild read them.
kept(US) ->
    total(US) + case mnesia:dirty_read(account_quota_account, US) of
		    [#account_quota_account{kept = K}] -> K;
		    [] -> 0
		end.

rebuild_due(US) ->
    case mnesia:dirty_read(account_quota_account, US) of
	[#account_quota_account{rebuilt = T}] -> now_ms() - T >= pause();
	[] -> true
    end.

%% Whether it fits with what the node itself will drop: its oldest items
%% past its max_items (an avatar's node keeps one: a new avatar replaces
%% the old under another id), or the new items themselves when the node
%% keeps none. Read from the storage, on the way to a refusal only.
fits_evicting({U, S} = US, Node, Items, Limit) ->
    Host = {U, S, <<>>},
    case catch mod_pubsub:tree_action(Host, get_node, [Host, Node]) of
	#pubsub_node{options = Options} = N ->
	    Stored = node_rows(US, N),
	    Ids = [Id || #account_quota_item{key = {_, _, Id}} <- Stored],
	    Fresh = [I || #ps_item{id = Id} = I <- Items, Id == <<>> orelse not lists:member(Id, Ids)],
	    Replaced = [Id || #ps_item{id = Id} <- Items, lists:member(Id, Ids)],
	    {New, Over} = case max_items(S, Options) of
			      0 -> {[], 0};
			      infinity -> {Items, 0};
			      Max -> {Items, length(Stored) + length(Fresh) - Max}
			  end,
	    Dropped = lists:sublist([R || #account_quota_item{key = {_, _, Id}} = R <- Stored,
					  not lists:member(Id, Replaced)], max(Over, 0)),
	    Freed = lists:sum([Size || #account_quota_item{size = Size} <- Dropped])
		+ lists:sum([size_of(US, Node, Id) || Id <- Replaced]),
	    kept(US) - Freed + lists:sum([payload_size(Els) || #ps_item{sub_els = Els} <- New]) =< Limit;
	_ ->
	    false
    end.

%% The bytes of a payload: its elements serialised.
-spec payload_size([xmlel() | any()]) -> non_neg_integer().
payload_size(Els) ->
    lists:sum([byte_size(fxml:element_to_binary(El)) || #xmlel{} = El <- Els]).

%% What the ledger says the account keeps in PEP, in bytes.
total(US) ->
    lists:sum(mnesia:dirty_select(account_quota_item,
				  [{#account_quota_item{key = {US, '_', '_'}, size = '$1'}, [], ['$1']}])).

%%--------------------------------------------------------------------
%% The ledger, after mod_pubsub
%%--------------------------------------------------------------------
pubsub_publish_item(ServerHost, Node, _Publisher, #jid{luser = U, lserver = S}, ItemId, Payload)
  when U /= <<>> ->
    US = {U, S},
    write([#account_quota_item{key = {US, Node, ItemId}, size = payload_size(Payload)}]),
    Host = {U, S, <<>>},
    case catch mod_pubsub:tree_action(Host, get_node, [Host, Node]) of
	#pubsub_node{options = Options} = N ->
	    case length(keys(US, Node)) > max_items(ServerHost, Options) of
		true -> refresh(US, N);
		false -> ok
	    end;
	_ ->
	    ok
    end;
pubsub_publish_item(_, _, _, _, _, _) ->
    ok.

pubsub_delete_item(_ServerHost, Node, _Publisher, #jid{luser = U, lserver = S}, ItemId)
  when U /= <<>> ->
    mnesia:dirty_delete(account_quota_item, {{U, S}, Node, ItemId});
pubsub_delete_item(_, _, _, _, _) ->
    ok.

pubsub_delete_node(_ServerHost, {U, S, _}, Node, _Nidx) ->
    [mnesia:dirty_delete(account_quota_item, K) || K <- keys({U, S}, Node)],
    ok;
pubsub_delete_node(_, _, _, _) ->
    ok.

remove_user(User, Server) ->
    {U, S} = US = {jid:nodeprep(User), jid:nameprep(Server)},
    mod_account_quota_uploads:remove_user(U, S),
    _ = mod_account_quota_limits:remove_user(U, S),
    _ = mod_account_quota_told:remove_user(U, S),
    [mnesia:dirty_delete(account_quota_item, K) || K <- keys(US, '_')],
    mnesia:dirty_delete(account_quota_account, US).

%% The items a node keeps at most, mod_pubsub's own rule (its
%% max_items/2): with persist_items false none, or the last one when the
%% node sends it and the last item cache does not hold it.
max_items(ServerHost, Options) ->
    case {proplists:get_value(persist_items, Options, true), proplists:get_value(max_items, Options)} of
	{false, _} ->
	    case proplists:get_value(send_last_published_item, Options) == never
		orelse mod_pubsub_opt:last_item_cache(ServerHost) of
		true -> 0;
		false -> 1
	    end;
	{_, I} when is_integer(I) -> max(I, 0);
	_ -> case mod_pubsub_opt:max_items_node(ServerHost) of
		 unlimited -> infinity;
		 I -> I
	     end
    end.

keys(US, Node) ->
    mnesia:dirty_select(account_quota_item, [{#account_quota_item{key = {US, Node, '_'}, _ = '_'},
					      [], [{element, 2, '$_'}]}]).

write(Rows) ->
    [mnesia:dirty_write(R) || R <- Rows],
    ok.

%% One node's items as the storage has them, in place of the ledger's.
refresh(US, #pubsub_node{nodeid = {_, Node}} = N) ->
    Rows = node_rows(US, N),
    [mnesia:dirty_delete(account_quota_item, K) || K <- keys(US, Node)],
    write(Rows).

%% The account's items as the storage has them, in place of the ledger's,
%% and its vCard and private storage read again.
-spec rebuild({binary(), binary()}, integer()) -> ok | error.
rebuild({U, S} = US, Now) ->
    Host = {U, S, <<>>},
    case catch mod_pubsub:tree_action(Host, get_nodes, [Host]) of
	Nodes when is_list(Nodes) ->
	    Rows = lists:append([node_rows(US, N) || N <- Nodes]),
	    [mnesia:dirty_delete(account_quota_item, K) || K <- keys(US, '_')],
	    write(Rows),
	    mnesia:dirty_write(#account_quota_account{us = US, rebuilt = Now,
						      kept = vcard_bytes(U, S) + private_bytes(U, S)});
	Err ->
	    ?WARNING_MSG("The PEP of ~ts cannot be read for its quota: ~p",
			 [jid:encode(jid:make(U, S)), Err]),
	    error
    end.

node_rows(US, #pubsub_node{nodeid = {Host, Node}, id = Nidx, type = Type}) ->
    case catch mod_pubsub:node_action(Host, Type, get_items, [Nidx, mod_pubsub:service_jid(Host), undefined]) of
	{result, {Items, _}} ->
	    [#account_quota_item{key = {US, Node, Id}, size = payload_size(Payload)}
	     || #pubsub_item{itemid = {Id, _}, payload = Payload} <- Items];
	_ ->
	    []
    end.

now_ms() ->
    erlang:system_time(millisecond).

-ifdef(TEST).
pause() -> persistent_term:get({?MODULE, pause}, ?REBUILD_PAUSE).
set_pause(Ms) -> persistent_term:put({?MODULE, pause}, Ms).
ledger(U, S) ->
    lists:sort([{N, I, Size} || #account_quota_item{key = {_, N, I}, size = Size}
				    <- mnesia:dirty_select(account_quota_item,
							   [{#account_quota_item{key = {{U, S}, '_', '_'}, _ = '_'}, [], ['$_']}])]).
-else.
pause() -> ?REBUILD_PAUSE.
-endif.
