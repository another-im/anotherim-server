%%% mod_pep_quota: a byte quota on what an account keeps in its PEP.
%%%
%%% Everything on the account's bare JID counts: every node, every item,
%%% as the serialised XML of its payload (the sync store's tiers, shared
%%% items, bookmarks, OMEMO, the avatar...). A publish that would take the
%%% account past `limit` is refused before mod_pubsub sees it, with
%%% <resource-constraint/> (type wait): nothing is stored, nothing evicted,
%%% nothing else changed. A publish that does not grow the account (an
%%% item replaced by one no larger) always passes, so a full account can
%%% still shrink.
%%%
%%% ejabberd 26.09's mod_pubsub has no such limit: max_items_node counts
%%% items per node, a node's max_payload_size bounds one item, and its
%%% pubsub_publish_item hook runs after the item is stored. So:
%%%
%%%   filter_packet           (the router's, global) an IQ set to a local
%%%                           account's bare JID with a <publish/>, from
%%%                           the account's own sessions or a component
%%%                           privileged for it (XEP-0356), is checked
%%%                           here, before ejabberd_sm hands it to
%%%                           mod_pubsub; the refusal is routed back and
%%%                           the IQ dropped
%%%   pubsub_publish_item     the ledger follows what was stored: the
%%%   pubsub_delete_item      item's size (a replaced id frees the old
%%%   pubsub_delete_node      one), a retracted item, a deleted node, a
%%%   remove_user             removed account
%%%
%%% The ledger is a cache, never the truth: an ordered_set in Mnesia,
%%% ram_copies (rows {{User, Server}, Node, ItemId} -> bytes, read as one
%%% account's range, never the whole table), rebuilt for an account from
%%% mod_pubsub's own storage (whatever its db_type: the release's node
%%% plugins are asked) the first time the account publishes after a start,
%%% and again whenever a publish would be refused (at most once in
%%% ?REBUILD_PAUSE): what changed without a hook -- an item evicted by a
%%% node's max_items, a purge, an item expired by item_expire -- only ever
%%% made the ledger larger than the truth, so the refusal is always
%%% decided on the storage itself. An item evicted at publish is also
%%% caught at once: when a node holds more of the account's items in the
%%% ledger than its max_items, that node is read again.
%%%
%%% In a cluster every node holds the ledger (Mnesia replicates it) and the
%%% storage the rebuild reads is the cluster's own. Two publishes of one
%%% account at the same moment are each checked against the total before
%%% the other: together they may pass the limit by at most one item each
%%% (an item is at most the node's max_payload_size, 250000 by default).
%%%
%%% This file is free software; you can redistribute it and/or modify it
%%% under the terms of the GNU General Public License as published by the
%%% Free Software Foundation; either version 2 of the License, or (at your
%%% option) any later version. It is distributed WITHOUT ANY WARRANTY; see
%%% the GNU General Public License for more details.
-module(mod_pep_quota).
-behaviour(gen_mod).

-export([start/2, stop/1, reload/3, depends/2, mod_opt_type/1, mod_options/1, mod_doc/0]).
-export([filter_packet/1, pubsub_publish_item/6, pubsub_delete_item/5,
	 pubsub_delete_node/4, remove_user/2]).
-include_lib("xmpp/include/xmpp.hrl").
-include("logger.hrl").
-include("pubsub.hrl").
-include("translate.hrl").

-ifdef(TEST).
-export([payload_size/1, rebuild/2, node_rows/2, ledger/2, total/1, set_pause/1]).
-endif.

%% the least time between two rebuilds of one account a refusal asks for,
%% in milliseconds (the tests make it 0)
-define(REBUILD_PAUSE, 10000).

-record(pep_quota_item, {key :: {{binary(), binary()}, binary(), binary()},
			 size :: non_neg_integer()}).
-record(pep_quota_account, {us :: {binary(), binary()},
			    rebuilt :: integer()}).

%%--------------------------------------------------------------------
%% gen_mod
%%--------------------------------------------------------------------
start(_Host, _Opts) ->
    ejabberd_mnesia:create(?MODULE, pep_quota_item,
			   [{ram_copies, [node()]}, {type, ordered_set},
			    {attributes, record_info(fields, pep_quota_item)}]),
    ejabberd_mnesia:create(?MODULE, pep_quota_account,
			   [{ram_copies, [node()]},
			    {attributes, record_info(fields, pep_quota_account)}]),
    {ok, [{hook, filter_packet, filter_packet, 50, global},
	  {hook, pubsub_publish_item, pubsub_publish_item, 50},
	  {hook, pubsub_delete_item, pubsub_delete_item, 50},
	  {hook, pubsub_delete_node, pubsub_delete_node, 50},
	  {hook, remove_user, remove_user, 50}]}.

stop(_Host) ->
    ok.

reload(_Host, _NewOpts, _OldOpts) ->
    ok.

depends(_Host, _Opts) ->
    [{mod_pubsub, soft}].

mod_opt_type(limit) -> econf:pos_int();
mod_opt_type(access) -> econf:acl().

mod_options(_Host) ->
    [{limit, 10485760},
     {access, all}].

mod_doc() ->
    #{desc => [?T("A byte quota on everything an account keeps in its PEP: "
		  "a publish past it is refused with <resource-constraint/>, "
		  "nothing is evicted (ejabberd/modules/mod_pep_quota).")],
      opts => [{limit, #{value => "Bytes",
			 desc => ?T("The quota, the payloads' serialised XML on all the "
				    "account's nodes; the default is 10 MiB (10485760).")}},
	       {access, #{value => "AccessName",
			  desc => ?T("The accounts the quota holds for; the default is 'all'.")}}]}.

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
		    Txt = ?T("The account's PEP storage is full"),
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
    case acl:match_rule(S, gen_mod:get_module_opt(S, ?MODULE, access), jid:make(U, S)) of
	deny ->
	    true;
	allow ->
	    Limit = gen_mod:get_module_opt(S, ?MODULE, limit),
	    case mnesia:dirty_read(pep_quota_account, US) of
		[] -> rebuild(US, now_ms());
		_ -> ok
	    end,
	    fits(US, Node, Items, Limit) orelse
		(rebuild_due(US) andalso rebuild(US, now_ms()) == ok andalso fits(US, Node, Items, Limit))
		orelse fits_evicting(US, Node, Items, Limit)
    end.

%% Whether the publish leaves the account within Limit, by the ledger:
%% the items' new sizes in place of the sizes their ids have now.
fits(US, Node, Items, Limit) ->
    New = lists:sum([payload_size(Els) || #ps_item{sub_els = Els} <- Items]),
    Old = lists:sum([size_of(US, Node, Id) || #ps_item{id = Id} <- Items, Id /= <<>>]),
    New =< Old orelse total(US) - Old + New =< Limit.

size_of(US, Node, Id) ->
    case mnesia:dirty_read(pep_quota_item, {US, Node, Id}) of
	[#pep_quota_item{size = Size}] -> Size;
	[] -> 0
    end.

rebuild_due(US) ->
    case mnesia:dirty_read(pep_quota_account, US) of
	[#pep_quota_account{rebuilt = T}] -> now_ms() - T >= pause();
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
	    Ids = [Id || #pep_quota_item{key = {_, _, Id}} <- Stored],
	    Fresh = [I || #ps_item{id = Id} = I <- Items, Id == <<>> orelse not lists:member(Id, Ids)],
	    Replaced = [Id || #ps_item{id = Id} <- Items, lists:member(Id, Ids)],
	    {New, Over} = case max_items(S, Options) of
			      0 -> {[], 0};
			      infinity -> {Items, 0};
			      Max -> {Items, length(Stored) + length(Fresh) - Max}
			  end,
	    Dropped = lists:sublist([R || #pep_quota_item{key = {_, _, Id}} = R <- Stored,
					  not lists:member(Id, Replaced)], max(Over, 0)),
	    Freed = lists:sum([Size || #pep_quota_item{size = Size} <- Dropped])
		+ lists:sum([size_of(US, Node, Id) || Id <- Replaced]),
	    total(US) - Freed + lists:sum([payload_size(Els) || #ps_item{sub_els = Els} <- New]) =< Limit;
	_ ->
	    false
    end.

%% The bytes of an item's payload: its elements serialised.
-spec payload_size([xmlel() | any()]) -> non_neg_integer().
payload_size(Els) ->
    lists:sum([byte_size(fxml:element_to_binary(El)) || #xmlel{} = El <- Els]).

%% What the ledger says the account keeps, in bytes.
total(US) ->
    lists:sum(mnesia:dirty_select(pep_quota_item,
				  [{#pep_quota_item{key = {US, '_', '_'}, size = '$1'}, [], ['$1']}])).

%%--------------------------------------------------------------------
%% The ledger, after mod_pubsub
%%--------------------------------------------------------------------
pubsub_publish_item(ServerHost, Node, _Publisher, #jid{luser = U, lserver = S}, ItemId, Payload)
  when U /= <<>> ->
    US = {U, S},
    write([#pep_quota_item{key = {US, Node, ItemId}, size = payload_size(Payload)}]),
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
    mnesia:dirty_delete(pep_quota_item, {{U, S}, Node, ItemId});
pubsub_delete_item(_, _, _, _, _) ->
    ok.

pubsub_delete_node(_ServerHost, {U, S, _}, Node, _Nidx) ->
    [mnesia:dirty_delete(pep_quota_item, K) || K <- keys({U, S}, Node)],
    ok;
pubsub_delete_node(_, _, _, _) ->
    ok.

remove_user(User, Server) ->
    US = {jid:nodeprep(User), jid:nameprep(Server)},
    [mnesia:dirty_delete(pep_quota_item, K) || K <- keys(US, '_')],
    mnesia:dirty_delete(pep_quota_account, US).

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
    mnesia:dirty_select(pep_quota_item, [{#pep_quota_item{key = {US, Node, '_'}, _ = '_'},
					  [], [{element, 2, '$_'}]}]).

write(Rows) ->
    [mnesia:dirty_write(R) || R <- Rows],
    ok.

%% One node's items as the storage has them, in place of the ledger's.
refresh(US, #pubsub_node{nodeid = {_, Node}} = N) ->
    Rows = node_rows(US, N),
    [mnesia:dirty_delete(pep_quota_item, K) || K <- keys(US, Node)],
    write(Rows).

%% The account's items as the storage has them, in place of the ledger's.
-spec rebuild({binary(), binary()}, integer()) -> ok | error.
rebuild({U, S} = US, Now) ->
    Host = {U, S, <<>>},
    case catch mod_pubsub:tree_action(Host, get_nodes, [Host]) of
	Nodes when is_list(Nodes) ->
	    Rows = lists:append([node_rows(US, N) || N <- Nodes]),
	    [mnesia:dirty_delete(pep_quota_item, K) || K <- keys(US, '_')],
	    write(Rows),
	    mnesia:dirty_write(#pep_quota_account{us = US, rebuilt = Now});
	{'EXIT', {Reason, _}} ->
	    ?WARNING_MSG("The PEP of ~ts cannot be read for its quota: ~p",
			 [jid:encode(jid:make(U, S)), Reason]),
	    error;
	Err ->
	    ?WARNING_MSG("The PEP of ~ts cannot be read for its quota: ~p",
			 [jid:encode(jid:make(U, S)), Err]),
	    error
    end.

node_rows(US, #pubsub_node{nodeid = {Host, Node}, id = Nidx, type = Type}) ->
    case catch mod_pubsub:node_action(Host, Type, get_items, [Nidx, mod_pubsub:service_jid(Host), undefined]) of
	{result, {Items, _}} ->
	    [#pep_quota_item{key = {US, Node, Id}, size = payload_size(Payload)}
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
    lists:sort([{N, I, Size} || #pep_quota_item{key = {_, N, I}, size = Size}
				    <- mnesia:dirty_select(pep_quota_item,
							   [{#pep_quota_item{key = {{U, S}, '_', '_'}, _ = '_'}, [], ['$_']}])]).
-else.
pause() -> ?REBUILD_PAUSE.
-endif.
