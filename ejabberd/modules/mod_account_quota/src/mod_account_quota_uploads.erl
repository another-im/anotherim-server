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
%%% ?PAUSE, and a hundredth of the time); so an account is refused on what
%%% the disk has. A file it deletes itself is taken off the row. All of that is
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
%%% With more domains on the server an account may ask the upload service of
%%% any of them, each with a docroot of its own: it has the limit of its own
%%% domain, and what it has at all of them is one sum.
%%%
%%% Where other programs keep files of the accounts too, what they have
%%% counts with it (mod_account_quota_board): a slot is told them first, and
%%% then what they have is looked at once more, so that of a slot and an
%%% upload elsewhere at the same moment one at least sees the other.
%%%
%%% An account has at most ?OPEN slots not used yet: each reading compares
%%% them with its files, inside mod_http_upload's one process.
%%%
%%% Files of others than the server's accounts (the gateways, for the files
%%% they bring) have no limit: whose directory it is gets written down, for
%%% the sum by gateway in the list.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_account_quota_uploads).

-export([init/0, slot_request/6, delete_file/4, limit/2, used/2, ages/2, older/3, delete_older/3, others/1, remove_user/2, register_user/2, refresh/2, open/1]).

-include_lib("xmpp/include/xmpp.hrl").
-include_lib("kernel/include/file.hrl").
-include("logger.hrl").

-ifdef(TEST).
-export([outstanding/4, set_pause/1, told/3, refusal/2]).
-endif.

%% Milliseconds between two readings of a directory that refusals ask for,
%% and after how long a slot has it read again anyway.
-define(PAUSE, 10000).
-define(FRESH, 3600000).
%% Seconds since the last byte of a file that is still being written
%% (ejabberd_http gives up on a sender silent for 30, and deletes the file).
-define(WRITING, 60).
-define(OPEN, 200).

-record(account_quota_upload, {us :: {binary(), binary()},
			       used :: non_neg_integer(),   % the disk's then, and the slots
			       read :: integer(),           % when, in milliseconds
			       took = 0 :: integer(),       % and how long that was
			       slots = [] :: [slot()]}).

%% A slot: when it was given (seconds), its size, its file once known.
-type slot() :: {integer(), non_neg_integer(), binary() | undefined}.
%% A file: its own directory's path, when that was made, its size, its last byte.
-type upload() :: {binary(), integer(), non_neg_integer(), integer()}.

init() ->
    ejabberd_mnesia:create(?MODULE, account_quota_upload,
			   [{ram_copies, [node()]}, {attributes, record_info(fields, account_quota_upload)}]).

%%--------------------------------------------------------------------
%% A slot asked for
%%--------------------------------------------------------------------
-spec slot_request(allow | deny | stanza_error(), binary(), jid(), binary(), non_neg_integer(), binary()) ->
			  allow | deny | stanza_error().
slot_request(allow, Host, #jid{luser = U, lserver = S} = JID, Dir, Size, Lang) ->
    case is_account(U, S) andalso limit(U, S, Host) of
	false ->
	    mod_account_quota_limits:owner(Host, filename:basename(Dir), jid:encode(jid:remove_resource(JID))),
	    allow;
	infinity ->
	    %% what is stored meanwhile is not followed: read again when a
	    %% limit comes, and for the other programs each hour
	    forget({U, S}),
	    allow;
	0 ->
	    xmpp:err_forbidden(<<"This account cannot send files on this server">>, Lang);
	Limit ->
	    case locked({U, S}, fun() -> take({U, S}, Size, Limit) end) of
		true ->
		    allow;
		Why ->
		    ?INFO_MSG("An upload slot of ~B bytes for ~ts refused (~ts): ~B bytes are its limit",
			      [Size, jid:encode(jid:remove_resource(JID)), case Why of many -> many; _ -> full end, Limit]),
		    xmpp:err_resource_constraint(refusal(Why, Limit), Lang)
	    end
    end;
slot_request(Acc, _, _, _, _, _) ->
    Acc.

%% {full, What it has here, what others have}: the parts are named when there are more than one.
refusal({full, Used, Others}, Limit) ->
    Human = fun mod_account_quota_limits:human/1,
    Parts = [[", ", program(P), " ", Human(N)] || {P, N} <- Others, N > 0],
    iolist_to_binary(["Your storage for files on this server is full (", Human(Limit),
		      [[": chats ", Human(Used), Parts] || Parts /= []], ")"]);
refusal(many, _) ->
    <<"Too many files are announced and not sent yet, try again in some minutes">>.

program(<<"cloud">>) -> <<"Nextcloud">>;
program(Name) -> Name.

%% An account of any domain of this server, not a gateway or a stranger.
is_account(U, S) ->
    U /= <<>> andalso ejabberd_router:is_my_host(S).

%% The account's limit: its own, else the option's (also when the database
%% cannot say).
-spec limit(binary(), binary()) -> mod_account_quota_limits:limit().
limit(U, S) ->
    limit(U, S, S).

%% ... asked at Host's upload service, whose option it is when the quota does
%% not run on the account's own domain.
limit(U, S, Host) ->
    Of = case gen_mod:is_loaded(S, mod_account_quota) of true -> S; false -> Host end,
    case Of == S andalso mod_account_quota_limits:own(uploads, U, S) of
	{ok, Limit} -> Limit;
	_ -> gen_mod:get_module_opt(Of, mod_account_quota, uploads_limit)
    end.

locked(US, F) ->
    global:trans({{?MODULE, US}, self()}, F, ejabberd_cluster:get_nodes()).

%% Whether a slot of Size is given, and then counted; else why not.
take({U, S} = US, Size, Limit) ->
    Others = mod_account_quota_board:others(U, S),
    case take_here(US, Size, Limit - sum_of(Others)) of
	true when Others /= [] -> told(US, Size, Limit);
	full -> {full, used_by(US), Others};
	Res -> Res
    end.

sum_of(Others) -> lists:sum([N || {_, N} <- Others]).

used_by(US) ->
    [#account_quota_upload{used = Used}] = mnesia:dirty_read(account_quota_upload, US),
    Used.

%% A slot of Size was given: the others are told, and if one of them has
%% taken the room meanwhile it is taken back.
told({U, S} = US, Size, Limit) ->
    [#account_quota_upload{used = Used, slots = Slots} = R] = mnesia:dirty_read(account_quota_upload, US),
    mod_account_quota_board:publish(U, S, Used),
    Others = mod_account_quota_board:others(U, S),
    case Used + sum_of(Others) > Limit of
	true ->
	    mnesia:dirty_write(R#account_quota_upload{used = Used - Size, slots = lists:droplast(Slots)}),
	    mod_account_quota_board:publish(U, S, Used - Size),
	    {full, Used - Size, Others};
	false ->
	    true
    end.

%% The other programs are told what the account has here, by the disk.
-spec refresh(binary(), binary()) -> ok.
refresh(U, S) ->
    mod_account_quota_board:others(U, S) == [] orelse
    locked({U, S},
	   fun() ->
		   #account_quota_upload{used = Used} = R = read({U, S}, mnesia:dirty_read(account_quota_upload, {U, S})),
		   mnesia:dirty_write(R),
		   mod_account_quota_board:publish(U, S, Used)
	   end),
    ok.

%% An account is made: its name may have been another's.
-spec register_user(binary(), binary()) -> ok.
register_user(U, S) ->
    mod_account_quota_board:made(U, S),
    refresh(U, S).

%% The accounts of S with slots not used yet when they were last looked at.
-spec open(binary()) -> [binary()].
open(S) ->
    [U || {U, Slots} <- mnesia:dirty_select(account_quota_upload, [{#account_quota_upload{us = {'$1', S}, slots = '$2', _ = '_'},
								    [{'/=', '$2', []}], [{{'$1', '$2'}}]}]),
	  lists:any(fun({_, _, File}) -> File == undefined end, Slots)].

take_here(US, Size, Limit) ->
    Now = now_ms(),
    Known = case mnesia:dirty_read(account_quota_upload, US) of
		[#account_quota_upload{read = T} = R] when Now - T < ?FRESH -> R;
		Old -> read(US, Old)
	    end,
    #account_quota_upload{read = Read, took = Took} = Known,
    case give(Known, Size, Limit) of
	true -> true;
	Why ->
	    %% not again at once, and a hundredth of the time at most: it is
	    %% mod_http_upload's one process
	    case Now - Read >= max(pause(), 100 * Took * min(pause(), 1)) of
		true -> give(read(US, [Known]), Size, Limit);
		false -> Why
	    end
    end.

give(#account_quota_upload{used = Used, slots = Slots} = R, Size, Limit) ->
    {New, Res} = if Used + Size > Limit -> {R, full};
		    true ->
			case length([open || {_, _, undefined} <- Slots]) >= ?OPEN of
			    true -> {R, many};
			    false -> {R#account_quota_upload{used = Used + Size,
							     slots = Slots ++ [{erlang:system_time(second), Size, undefined}]}, true}
			end
		 end,
    mnesia:dirty_write(New),
    Res.

%% The account as the disk has it, and the slots not used yet.
read({U, S} = US, Old) ->
    T = now_ms(),
    Slots = lists:append([Sl || #account_quota_upload{slots = Sl} <- Old]),
    {Used, Left} = outstanding(account_files(U, S), Slots, slot_life(S), T div 1000),
    #account_quota_upload{us = US, used = Used, read = T, took = now_ms() - T, slots = Left}.

now_ms() ->
    erlang:system_time(millisecond).

%% {Bytes, Slots}: the files' bytes with those of the slots that can still
%% be used, and the slots to remember.
-spec outstanding([upload()], [slot()], pos_integer(), integer()) -> {non_neg_integer(), [slot()]}.
outstanding(Files, Slots0, Life, Now) ->
    Known = maps:from_keys([Dir || {_, _, Dir} <- Slots0, Dir /= undefined], used),
    Free0 = [F || {Dir, _, _, _} = F <- Files, not is_map_key(Dir, Known)],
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

%% Files of the account, by their directories, are about to be deleted: what
%% they took is free at once, without a look at all the others. A slot of
%% a file's size it may have used goes with it.
release({U, S} = US, Dirs) ->
    case mnesia:dirty_read(account_quota_upload, US) of
	[#account_quota_upload{used = Used, slots = Slots} = R] ->
	    Gone = lists:append([files_in(D) || D <- Dirs]),
	    Left = lists:foldl(
		     fun({Dir, Made, Size, _}, Acc) ->
			     case lists:search(fun({_, _, D}) when D /= undefined -> D == Dir;
						  ({T, Sz, _}) -> Sz == Size andalso T =< Made end, Acc) of
				 {value, Slot} -> lists:delete(Slot, Acc);
				 false -> Acc
			     end
		     end, Slots, Gone),
	    Now = max(Used - bytes(Gone), 0),
	    mnesia:dirty_write(R#account_quota_upload{used = Now, slots = Left}),
	    mod_account_quota_board:publish(U, S, Now);
	[] ->
	    ok
    end.

%% mod_http_upload's hook: the account deletes one itself
%% (16-http-upload-delete.patch).
-spec delete_file(binary(), jid(), binary(), binary()) -> ok.
delete_file(_Host, #jid{luser = U, lserver = S}, Dir, File) ->
    case is_account(U, S) of
	true -> locked({U, S}, fun() -> release({U, S}, [filename:join(Dir, File)]) end);
	false -> ok
    end.

%% How long a slot can be used, in seconds: mod_http_upload's option, or
%% what it had for a constant before there was one; the longest of the
%% services the account may ask.
slot_life(S) ->
    lists:max([maps:get(slot_timeout, gen_mod:get_module_opts(H, mod_http_upload), timer:hours(5))
	       || H <- services(S)] ++ [0]) div 1000.

forget(US) ->
    case mnesia:dirty_read(account_quota_upload, US) of
	[] -> ok;
	_ -> mnesia:dirty_delete(account_quota_upload, US)
    end.

%% Its files at its own domain's service go with it by mod_http_upload; those
%% it has at the others' go here, where that is mod_http_upload's rule too.
remove_user(U, S) ->
    forget({U, S}),
    Own = [dir(U, S, S) || gen_mod:is_loaded(S, mod_http_upload)],
    [delete(Dir) || H <- services(S), H /= S, mod_http_upload_opt:rm_on_unregister(H),
		    Dir <- [dir(U, S, H)] -- Own, filelib:is_dir(Dir)],
    locked({U, S}, fun() -> mod_account_quota_board:gone(U, S) end).

%%--------------------------------------------------------------------
%% The disk
%%--------------------------------------------------------------------

%% The domains whose upload services keep files of an account of S by its
%% address: its own, and the others that name the directories by a digest.
services(S) ->
    [H || H <- ejabberd_option:hosts(), gen_mod:is_loaded(H, mod_http_upload),
	  H == S orelse mod_http_upload_opt:jid_in_url(H) == sha1].

%% The files of a directory of mod_http_upload's: <random>/<name> each.
-spec files(file:filename_all()) -> [upload()].
files(Dir) ->
    lists:append([files_in(join([Dir, D])) || D <- names(Dir)]).

files_in(Dir) ->
    [{Dir, Made, Size, Last}
     || {ok, #file_info{type = directory, mtime = Made}} <- [info([Dir])],
	F <- names(Dir),
	{ok, #file_info{type = regular, size = Size, mtime = Last}} <- [info([Dir, F])]].

names(Path) ->
    case file:list_dir_all(join(Path)) of
	{ok, Names} -> [case N of _ when is_binary(N) -> N; _ -> unicode:characters_to_binary(N) end || N <- Names];
	{error, _} -> []
    end.

info(Path) ->
    file:read_file_info(join(Path), [raw, {time, posix}]).

join([A | _] = Parts) when is_binary(A) -> filename:join(Parts);
join(Dir) -> Dir.

%% Where Host's mod_http_upload keeps the account's files, by its own rule.
dir(U, S, Host) ->
    filename:join(root(Host), case mod_http_upload_opt:jid_in_url(Host) of
				  sha1 -> digest(U, S);
				  node -> re:replace(U, <<"[^\\p{Xan}_.-]">>, <<$_>>, [unicode, global, {return, binary}])
			      end).

digest(U, S) ->
    str:sha(<<U/binary, $@, S/binary>>).

root(S) ->
    mod_http_upload:expand_host(
      mod_http_upload:expand_home(str:strip(mod_http_upload_opt:docroot(S), right, $/)), S).

account_files(U, S) ->
    lists:append([files(Dir) || Dir <- lists:usort([dir(U, S, H) || H <- services(S)])]).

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

%% Those deleted: {Files, Bytes} gone. Not where the directory is named by
%% the user alone, which other names and other domains' accounts may share.
-spec delete_older(binary(), binary(), pos_integer()) -> {non_neg_integer(), non_neg_integer()} | {error, shared}.
delete_older(U, S, Days) ->
    case gen_mod:is_loaded(S, mod_http_upload) andalso mod_http_upload_opt:jid_in_url(S) == node of
	true ->
	    {error, shared};
	false ->
	    locked({U, S},
		   fun() ->
			   Old = past(account_files(U, S), Days),
			   Old == [] orelse release({U, S}, [D || {D, _, _, _} <- Old]),
			   sum([F || {D, _, _, _} = F <- Old, delete(D)])
		   end)
    end.

%% A file's own directory, with the one file in it.
delete(Dir) ->
    case misc:delete_dir(Dir) of
	ok -> true;
	{error, Reason} ->
	    ?WARNING_MSG("Cannot delete ~ts: ~ts", [Dir, file:format_error(Reason)]),
	    false
    end.

%% The files that are no account's of this server, summed by who sent them, a domain (a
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
		       sha1 -> sets:from_list([digest(U, H) || H <- ejabberd_option:hosts(), {U, _} <- ejabberd_auth:get_users(H)],
						     [{version, 2}]);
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
