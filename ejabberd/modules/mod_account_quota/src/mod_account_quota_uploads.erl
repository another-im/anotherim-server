%%% mod_account_quota_uploads: the files an account sent (XEP-0363,
%%% mod_http_upload), counted and bounded.
%%%
%%% Counted is what is stored: the bytes of the account's directory under
%%% mod_http_upload's docroot, read from the disk, so files from before this
%%% module count and a deleted one no longer does. Beside it the slots given
%%% and not used yet, each at its full size for as long as it can be used
%%% (mod_http_upload's slot_timeout; five hours on an ejabberd without that
%%% option). A slot for a file that would go past the limit is refused, on
%%% mod_http_upload's hook, with XEP-0363's <resource-constraint/> (type
%%% wait) and a text; with a limit of 0 every slot is, <forbidden/>. Nothing
%%% is ever deleted here but by the operator's command.
%%%
%%% The directory is not read at each slot. A row in Mnesia, in RAM on every
%%% node, keeps what the account had when it was last read and adds each
%%% slot given since: never less than the truth, as nothing is added to an
%%% account but by a slot. Only when the row says that a file does not fit,
%%% or is an hour old, the directory is read again (at most once in
%%% ?PAUSE); so an account is refused on what the disk has. All of that is
%%% under a lock on the account across the cluster, whose nodes share the
%%% directory: two slots at once on two nodes are given one after the other.
%%%
%%% Which slots are used: the hook does not say what path a slot has, but a
%%% slot takes a file of exactly its size, and a file's own directory
%%% (docroot/<account>/<random>/) is made as its upload begins. So a file
%%% whose directory was made while the slot was good, and which has its
%%% size, is the slot's. While a file is being written, all slots not used
%%% yet stay counted, however long it takes, and what is there of it is not
%%% counted beside its slot. (A file deleted by hand within its slot's time
%%% counts until that time is over.)
%%%
%%% Files of others than this host's accounts (the gateways, for the files
%%% they bring) have no limit: whose directory it is gets written down, for
%%% the sum by gateway in the list.
%%%
%%% Copyright (C) 2026 Paavel A.
%%% SPDX-License-Identifier: MIT
-module(mod_account_quota_uploads).

-export([init/0, slot_request/6, delete_file/4, limit/2, used/2, ages/2, older/3, delete_older/3, others/1, remove_user/2]).

-include_lib("xmpp/include/xmpp.hrl").
-include_lib("kernel/include/file.hrl").
-include("logger.hrl").

-ifdef(TEST).
-export([outstanding/4, set_pause/1]).
-endif.

%% Milliseconds between two readings of a directory that refusals ask for,
%% and after how long a slot has it read again anyway.
-define(PAUSE, 10000).
-define(FRESH, 3600000).
%% Seconds since the last byte of a file that is still being written
%% (ejabberd_http gives up on a sender silent for 30, and deletes the file).
-define(WRITING, 60).

-record(account_quota_upload, {us :: {binary(), binary()},
			       used :: non_neg_integer(),   % the disk's then, and the slots
			       read :: integer(),           % when, in milliseconds
			       slots = [] :: [slot()]}).

%% A slot: when it was given (seconds), its size, its file once known.
-type slot() :: {integer(), non_neg_integer(), binary() | undefined}.
%% A file: its directory, when that was made, its size, its last byte.
-type upload() :: {binary(), integer(), non_neg_integer(), integer()}.

init() ->
    ejabberd_mnesia:create(?MODULE, account_quota_upload,
			   [{ram_copies, [node()]}, {attributes, record_info(fields, account_quota_upload)}]).

%%--------------------------------------------------------------------
%% A slot asked for
%%--------------------------------------------------------------------
-spec slot_request(allow | deny | stanza_error(), binary(), jid(), binary(), non_neg_integer(), binary()) ->
			  allow | deny | stanza_error().
slot_request(allow, Host, #jid{luser = U, lserver = Host} = JID, Dir, Size, Lang) when U /= <<>> ->
    case limit(U, Host) of
	infinity ->
	    %% what is stored meanwhile is not followed: read again when a limit comes
	    forget({U, Host}),
	    allow;
	0 ->
	    xmpp:err_forbidden(<<"This account cannot send files on this server">>, Lang);
	Limit ->
	    case locked({U, Host}, fun() -> take({U, Host}, Dir, Size, Limit) end) of
		true ->
		    allow;
		false ->
		    ?INFO_MSG("An upload slot of ~B bytes for ~ts refused: ~B bytes are its limit",
			      [Size, jid:encode(jid:remove_resource(JID)), Limit]),
		    xmpp:err_resource_constraint(
		      <<"Your storage for files on this server is full (",
			(mod_account_quota_limits:human(Limit))/binary, ")">>, Lang)
	    end
    end;
slot_request(allow, Host, JID, Dir, _Size, _Lang) ->
    mod_account_quota_limits:owner(Host, filename:basename(Dir), jid:encode(jid:remove_resource(JID))),
    allow;
slot_request(Acc, _, _, _, _, _) ->
    Acc.

%% The account's limit: its own, else the option's (also when the database
%% cannot say).
-spec limit(binary(), binary()) -> mod_account_quota_limits:limit().
limit(U, S) ->
    case mod_account_quota_limits:own(uploads, U, S) of
	{ok, Limit} -> Limit;
	_ -> gen_mod:get_module_opt(S, mod_account_quota, uploads_limit)
    end.

locked(US, F) ->
    global:trans({{?MODULE, US}, self()}, F, ejabberd_cluster:get_nodes()).

%% Whether a slot of Size is given, and then counted.
take(US, Dir, Size, Limit) ->
    Now = erlang:system_time(millisecond),
    Known = case mnesia:dirty_read(account_quota_upload, US) of
		[#account_quota_upload{read = T} = R] when Now - T < ?FRESH -> R;
		Old -> read(US, Dir, Old, Now)
	    end,
    #account_quota_upload{read = Read} = Known,
    give(Known, Size, Limit, Now) orelse
	(Now - Read >= pause() andalso give(read(US, Dir, [Known], Now), Size, Limit, Now)).

give(#account_quota_upload{used = Used, slots = Slots} = R, Size, Limit, Now) when Used + Size =< Limit ->
    mnesia:dirty_write(R#account_quota_upload{used = Used + Size, slots = Slots ++ [{Now div 1000, Size, undefined}]}),
    true;
give(R, _, _, _) ->
    mnesia:dirty_write(R),
    false.

%% The account as the disk has it, and the slots not used yet.
read({_, S} = US, Dir, Old, Now) ->
    Slots = lists:append([Sl || #account_quota_upload{slots = Sl} <- Old]),
    {Used, Left} = outstanding(files(Dir), Slots, slot_life(S), Now div 1000),
    #account_quota_upload{us = US, used = Used, read = Now, slots = Left}.

%% {Bytes, Slots}: the files' bytes with those of the slots that can still
%% be used, and the slots to remember.
-spec outstanding([upload()], [slot()], pos_integer(), integer()) -> {non_neg_integer(), [slot()]}.
outstanding(Files, Slots0, Life, Now) ->
    Known = [Dir || {_, _, Dir} <- Slots0, Dir /= undefined],
    Free0 = [F || {Dir, _, _, _} = F <- Files, not lists:member(Dir, Known)],
    {Slots, Free} = pair(Slots0, Free0, Life, fun(Slot, {_, _, Size, _}) -> Size == Slot end),
    Open = [Sl || {_, _, undefined} = Sl <- Slots],
    {Begun, _} = pair(Open, Free, Life, fun(Slot, {_, _, Size, Last}) -> Size < Slot andalso Last >= Now - ?WRITING end),
    Writing = [Dir || {_, _, Dir} <- Begun, Dir /= undefined],
    Left = [Sl || {T, _, _} = Sl <- Open, Writing /= [] orelse T + Life >= Now],
    Bytes = bytes([F || {Dir, _, _, _} = F <- Files, not lists:member(Dir, Writing)]) + lists:sum([Size || {_, Size, _} <- Left]),
    %% a used slot is remembered while there is an open one its file could be taken for
    {Bytes, case Left of [] -> []; _ -> [Sl || {_, _, Dir} = Sl <- Slots, Dir /= undefined orelse lists:member(Sl, Left)] end}.

%% The slots, each open one with the directory of the first file of Files
%% that began while it was good and Is(SlotSize, File) holds for; and the
%% files left.
pair(Slots, Files, Life, Is) ->
    lists:mapfoldl(
      fun({T, Size, undefined}, Fs) ->
	      case lists:search(fun({_, Made, _, _} = F) -> Made >= T andalso Made =< T + Life andalso Is(Size, F) end, Fs) of
		  {value, {Dir, _, _, _} = F} -> {{T, Size, Dir}, lists:delete(F, Fs)};
		  false -> {{T, Size, undefined}, Fs}
	      end;
	 (Used, Fs) ->
	      {Used, Fs}
      end, Files, Slots).

bytes(Files) ->
    lists:sum([Size || {_, _, Size, _} <- Files]).

%% Files of the account are about to be deleted, by their directories: their
%% slots no longer count, others not used yet still do, and the disk is read
%% at the next slot.
release({_, S} = US, Dir, Gone) ->
    case mnesia:dirty_read(account_quota_upload, US) of
	[#account_quota_upload{slots = Slots0} = R] ->
	    Known = [D || {_, _, D} <- Slots0, D /= undefined],
	    {Slots, _} = pair(Slots0, [F || {D, _, _, _} = F <- files(Dir), not lists:member(D, Known)], slot_life(S),
			      fun(Slot, {_, _, Size, _}) -> Size == Slot end),
	    mnesia:dirty_write(R#account_quota_upload{read = 0, slots = [Sl || {_, _, D} = Sl <- Slots, not lists:member(D, Gone)]});
	[] ->
	    ok
    end.

%% mod_http_upload's hook: the account deletes one itself
%% (ejabberd-http-upload-delete.patch).
-spec delete_file(binary(), jid(), binary(), binary()) -> ok.
delete_file(Host, #jid{luser = U, lserver = Host}, Dir, File) when U /= <<>> ->
    locked({U, Host}, fun() -> release({U, Host}, Dir, [File]) end);
delete_file(_, _, _, _) ->
    ok.

%% How long a slot can be used, in seconds: mod_http_upload's option, or
%% what it had for a constant before there was one.
slot_life(S) ->
    maps:get(slot_timeout, gen_mod:get_module_opts(S, mod_http_upload), timer:hours(5)) div 1000.

forget(US) ->
    case mnesia:dirty_read(account_quota_upload, US) of
	[] -> ok;
	_ -> mnesia:dirty_delete(account_quota_upload, US)
    end.

remove_user(U, S) ->
    forget({U, S}).

%%--------------------------------------------------------------------
%% The disk
%%--------------------------------------------------------------------

%% The files of a directory of mod_http_upload's: <random>/<name> each.
-spec files(file:filename_all()) -> [upload()].
files(Dir) ->
    [{D, Made, Size, Last}
     || D <- names(Dir),
	{ok, #file_info{type = directory, mtime = Made}} <- [info([Dir, D])],
	F <- names([Dir, D]),
	{ok, #file_info{type = regular, size = Size, mtime = Last}} <- [info([Dir, D, F])]].

names(Path) ->
    case file:list_dir_all(join(Path)) of
	{ok, Names} -> [case N of _ when is_binary(N) -> N; _ -> unicode:characters_to_binary(N) end || N <- Names];
	{error, _} -> []
    end.

info(Path) ->
    file:read_file_info(join(Path), [raw, {time, posix}]).

join([A | _] = Parts) when is_binary(A) -> filename:join(Parts);
join(Dir) -> Dir.

%% Where mod_http_upload keeps the account's files, by its own rule.
dir(U, S) ->
    filename:join(root(S), case mod_http_upload_opt:jid_in_url(S) of
			       sha1 -> digest(U, S);
			       node -> re:replace(U, <<"[^\\p{Xan}_.-]">>, <<$_>>, [unicode, global, {return, binary}])
			   end).

digest(U, S) ->
    str:sha(<<U/binary, $@, S/binary>>).

root(S) ->
    mod_http_upload:expand_host(
      mod_http_upload:expand_home(str:strip(mod_http_upload_opt:docroot(S), right, $/)), S).

account_files(U, S) ->
    case gen_mod:is_loaded(S, mod_http_upload) of
	true -> files(dir(U, S));
	false -> []
    end.

%%--------------------------------------------------------------------
%% For the commands
%%--------------------------------------------------------------------

%% {Files, Bytes} stored.
-spec used(binary(), binary()) -> {non_neg_integer(), non_neg_integer()}.
used(U, S) ->
    sum(account_files(U, S)).

sum(Files) ->
    {length(Files), bytes(Files)}.

%% The same for the files older than 0, 30, 90 and 365 days.
-spec ages(binary(), binary()) -> [{non_neg_integer(), non_neg_integer(), non_neg_integer()}].
ages(U, S) ->
    Files = account_files(U, S),
    [begin {N, B} = sum(past(Files, Days)), {Days, N, B} end || Days <- [0, 30, 90, 365]].

past(Files, 0) ->
    Files;
past(Files, Days) ->
    Then = erlang:system_time(second) - Days * 86400,
    [F || {_, _, _, Last} = F <- Files, Last < Then].

-spec older(binary(), binary(), pos_integer()) -> {non_neg_integer(), non_neg_integer()}.
older(U, S, Days) ->
    sum(past(account_files(U, S), Days)).

%% Those deleted: {Files, Bytes} gone.
-spec delete_older(binary(), binary(), pos_integer()) -> {non_neg_integer(), non_neg_integer()}.
delete_older(U, S, Days) ->
    locked({U, S},
	   fun() ->
		   Old = past(account_files(U, S), Days),
		   Old == [] orelse release({U, S}, dir(U, S), [D || {D, _, _, _} <- Old]),
		   sum([F || {D, _, _, _} = F <- Old, delete(filename:join(dir(U, S), D))])
	   end).

%% A file's own directory, with the one file in it.
delete(Dir) ->
    case misc:delete_dir(Dir) of
	ok -> true;
	{error, Reason} ->
	    ?WARNING_MSG("Cannot delete ~ts: ~ts", [Dir, file:format_error(Reason)]),
	    false
    end.

%% The files that are not an account's, summed by who sent them, a domain (a
%% gateway's); unknown: sent before this module wrote that down.
-spec others(binary()) -> {ok, [{binary() | unknown, non_neg_integer(), non_neg_integer()}]} | {error, any()}.
others(S) ->
    case gen_mod:is_loaded(S, mod_http_upload) andalso mod_account_quota_limits:owners(S) of
	false ->
	    {ok, []};
	{ok, Owners} ->
	    Root = root(S),
	    Domains = maps:from_list([{Dir, (jid:decode(Owner))#jid.lserver} || {Dir, Owner} <- Owners]),
	    Ours = case mod_http_upload_opt:jid_in_url(S) of
		       sha1 -> sets:from_list([digest(U, S) || {U, _} <- ejabberd_auth:get_users(S)], [{version, 2}]);
		       node -> all
		   end,
	    Sums = lists:foldl(
		     fun(Dir, Acc) ->
			     case whose(Dir, Domains, Ours) of
				 account -> Acc;
				 Who ->
				     {N, B} = sum(files(filename:join(Root, Dir))),
				     maps:update_with(Who, fun({N0, B0}) -> {N0 + N, B0 + B} end, {N, B}, Acc)
			     end
		     end, #{}, names(Root)),
	    {ok, [{Who, N, B} || {Who, {N, B}} <- lists:sort(maps:to_list(Sums)), N > 0]};
	Err ->
	    Err
    end.

whose(Dir, Domains, _) when is_map_key(Dir, Domains) -> maps:get(Dir, Domains);
whose(Dir, _, Ours) when Ours /= all, byte_size(Dir) == 40 ->
    case sets:is_element(Dir, Ours) of
	true -> account;
	false -> unknown
    end;
whose(_, _, _) -> account.   % another domain's docroot, or names that cannot be told apart

-ifdef(TEST).
set_pause(Ms) -> persistent_term:put({?MODULE, pause}, Ms).
pause() -> persistent_term:get({?MODULE, pause}, ?PAUSE).
-else.
pause() -> ?PAUSE.
-endif.
