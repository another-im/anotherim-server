%%% mod_tombstones' Mnesia backend, the default (db_type mnesia).
%%%
%%% One table, tombstone, made by ejabberd_mnesia as ejabberd's own modules
%%% make theirs: disc_copies on every node that runs the module, so every
%%% node of a cluster refuses a deleted name. A tombstone is
%%% {{LUser, LServer}, Time}, the time in seconds.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_tombstones_mnesia).

-export([init/2, store/3, lookup/2, delete/2, list/1]).

-record(tombstone, {us :: {binary(), binary()}, time :: integer()}).

init(_Host, _Opts) ->
    ejabberd_mnesia:create(?MODULE, tombstone,
			   [{disc_copies, [node()]},
			    {attributes, record_info(fields, tombstone)}]),
    ok.

store(LUser, LServer, Time) ->
    mnesia:dirty_write(#tombstone{us = {LUser, LServer}, time = Time}).

lookup(LUser, LServer) ->
    case mnesia:dirty_read(tombstone, {LUser, LServer}) of
	[#tombstone{time = Time}] -> {ok, Time};
	[] -> none
    end.

delete(LUser, LServer) ->
    case mnesia:dirty_read(tombstone, {LUser, LServer}) of
	[_] -> mnesia:dirty_delete(tombstone, {LUser, LServer});
	[] -> notfound
    end.

list(LServer) ->
    {ok, mnesia:dirty_select(tombstone, [{#tombstone{us = {'$1', LServer}, time = '$2'}, [], [{{'$1', '$2'}}]}])}.
