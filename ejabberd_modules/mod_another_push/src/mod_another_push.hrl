%%%----------------------------------------------------------------------
%%% ejabberd, Copyright (C) 2017-2026 ProcessOne
%%%
%%% This program is free software; you can redistribute it and/or
%%% modify it under the terms of the GNU General Public License as
%%% published by the Free Software Foundation; either version 2 of the
%%% License, or (at your option) any later version.
%%%
%%% This program is distributed in the hope that it will be useful,
%%% but WITHOUT ANY WARRANTY; without even the implied warranty of
%%% MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
%%% General Public License for more details.
%%%
%%% You should have received a copy of the GNU General Public License along
%%% with this program; if not, write to the Free Software Foundation, Inc.,
%%% 51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
%%%
%%%----------------------------------------------------------------------
-record(push_session,
        {us = {<<"">>, <<"">>}                  :: {binary(), binary()},
         timestamp = erlang:timestamp()         :: erlang:timestamp(),
         service = {<<"">>, <<"">>, <<"">>}     :: ljid(),
         node = <<"">>                          :: binary(),
         xml                                    :: undefined | xmlel()}).

%% Messages from one sender pushed to one device (a registration: the
%% server, the app server's JID, the node) since it last had a live
%% session; a bag keyed by the device, one record per sender, kept in RAM
%% on every cluster node (mod_another_push_mnesia).
-record(fpush_count,
        {device                                 :: {binary(), ljid(), binary()},
         sender = <<"">>                        :: binary(),
         count = 0                              :: non_neg_integer(),
         updated = erlang:timestamp()           :: erlang:timestamp()}).
