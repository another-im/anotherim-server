%%% mod_account_quota_board: one limit on a person's files over several
%%% programs (docs/accounts.md, "The quotas"). Each program that keeps files
%%% of the accounts publishes how many bytes it has, a small entry a person,
%%% and each refuses at its own door by the same sum:
%%%
%%%   room = the person's limit - what the others published - what one has
%%%
%%%   <board>/limit/<name>         the person's own limit in bytes, or `none`;
%%%                                no file: the deployment's (QUOTA_FILES)
%%%   <board>/used/chat/<name>     ours: files, and slots given and not used
%%%   <board>/used/<other>/<name>  another program's (cloud: Nextcloud)
%%%
%%% The board is there when the option `board` names a directory that has
%%% used/chat, which make env makes when there is another program. limit/
%%% and used/chat are written here alone, the rest is only read, and none of
%%% it believed: <name> is the address, spelt as this server spells it, its
%%% bytes in small hex digits. An entry is a symbolic link whose target is the
%%% number, 1 to 16 digits, to 2^53. Nobody follows it: reading where a link
%%% leads opens nothing, so that whoever has another program in hand cannot
%%% make this one wait at a pipe or read without end. Anything else is not
%%% known, and what is not known counts nothing: it refuses nobody.
%%%
%%% Published are those alone whom another program has. A number is written
%%% as it changes (mod_account_quota_uploads); and here, at the start and
%%% every hour, all of them are put right from the files there are, so that a
%%% lost or a wrong one, or a backup of one side alone, does not last. Within
%%% a minute it is seen whom another program has anew, and that a slot has run
%%% out.
%%%
%%% When not every name of the others could be read, an error or far too many
%%% of them, or no other program is there, nobody is taken for gone and nobody for new: whom we have told
%%% of is told of again, and no more, until it can be read.
%%%
%%% The nodes of a cluster have one board, in the directory their uploads
%%% share. An account's number is written under the account's lock, which is
%%% the cluster's, from what all nodes know of it; the rounds are made by one
%%% node.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_account_quota_board).
-behaviour(gen_server).

-export([start/2, stop/1, others/2, publish/3, gone/2, made/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-include_lib("kernel/include/file.hrl").
-include("logger.hrl").

-ifdef(TEST).
-export([name/2, account/2, number/1, tick/2, person/2]).
-endif.

-define(MINUTE, 60000).
-define(SOON, 1000).
-define(ROUND, 3600).    % seconds between two rounds over all
-define(SILENT, 86400).  % ... since another program's last round, until it is said
%% Names a directory may have, and its own size: one far larger is not even
%% listed, for that would fill the memory.
-ifdef(TEST).
-define(MOST, 12).
-define(LARGEST, 65536).
-else.
-define(MOST, 50000).
-define(LARGEST, 16777216).
-endif.
-define(LONGEST, 240).   % ... and how long one may be, as a file's

-record(state, {host :: binary(),
		dir :: binary(),
		last = 0 :: integer(),              % when the last round was, in seconds
		silent = [] :: [binary()],          % programs that is said of
		whole = true :: boolean()}).        % whether the others' names could be read

start(Host, Opts) ->
    Dir = gen_mod:get_opt(board, Opts),
    case Dir /= <<>> andalso filelib:is_dir(chat(Dir)) of
	true ->
	    persistent_term:put({?MODULE, Host}, Dir),
	    {ok, _} = gen_mod:start_child(?MODULE, Host, Opts),
	    ok;
	false ->
	    ok
    end.

stop(Host) ->
    case persistent_term:erase({?MODULE, Host}) of
	true -> gen_mod:stop_child(?MODULE, Host);
	false -> ok
    end.

%%--------------------------------------------------------------------
%% For mod_account_quota_uploads
%%--------------------------------------------------------------------

%% What other programs have of the account's; none: it is not on the board.
-spec others(binary(), binary()) -> [{binary(), non_neg_integer()}].
others(U, S) ->
    case persistent_term:get({?MODULE, S}, undefined) of
	undefined ->
	    [];
	Dir ->
	    Name = name(U, S),
	    [{P, case Number of _ when is_integer(Number) -> Number; _ -> 0 end}
	     || byte_size(Name) =< ?LONGEST, P <- programs(Dir),
		Number <- [number(filename:join([Dir, <<"used">>, P, Name]))], Number /= missing]
    end.

%% The account has Used bytes here. The caller holds its lock.
-spec publish(binary(), binary(), non_neg_integer()) -> ok.
publish(U, S, Used) ->
    case others(U, S) of
	[] ->
	    ok;
	_ ->
	    Dir = persistent_term:get({?MODULE, S}),
	    Name = name(U, S),
	    write(chat(Dir), Name, integer_to_binary(Used)),
	    case mod_account_quota_limits:own(uploads, U, S) of
		{ok, infinity} -> write(limits(Dir), Name, <<"none">>);
		{ok, Limit} -> write(limits(Dir), Name, integer_to_binary(Limit));
		none -> delete(limits(Dir), Name);
		{error, _} -> ok    % as it was
	    end
    end.

%% No such account any more: whatever is still signed in elsewhere stores
%% nothing, for as long as another program has files of it.
-spec gone(binary(), binary()) -> ok.
gone(U, S) ->
    case others(U, S) of
	[] ->
	    ok;
	_ ->
	    Dir = persistent_term:get({?MODULE, S}),
	    write(limits(Dir), name(U, S), <<"0">>),
	    write(chat(Dir), name(U, S), <<"0">>)
    end.

%% An account is made. When no other program has the name, what stands here
%% is of one that had it before; left there, it would look like this one's
%% as soon as another program has the name again. (No program at all is a
%% fault, and then nothing goes.)
-spec made(binary(), binary()) -> ok.
made(U, S) ->
    Dir = persistent_term:get({?MODULE, S}, undefined),
    case Dir /= undefined andalso others(U, S) == [] andalso programs(Dir) /= [] of
	true ->
	    delete(chat(Dir), name(U, S)),
	    delete(limits(Dir), name(U, S));
	false ->
	    ok
    end.

%%--------------------------------------------------------------------
%% The rounds
%%--------------------------------------------------------------------
init([Host, Opts]) ->
    %% (not at once: were each start's round to end in an error, the supervisor
    %% would soon give up, and all modules with it)
    erlang:send_after(?SOON, self(), tick),
    {ok, #state{host = Host, dir = gen_mod:get_opt(board, Opts)}}.

handle_call(_Request, _From, State) ->
    {reply, ok, State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(tick, State) ->
    Started = started(),
    erlang:send_after(case Started of true -> ?MINUTE; false -> ?SOON end, self(), tick),
    {noreply, case Started andalso mod_account_quota:leader() of
		  true -> tick(State, erlang:system_time(second));
		  false -> State
	      end};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

%% ejabberd starts its modules first and what knows the accounts after them:
%% asked while that makes its cache, it ends in an error.
started() ->
    lists:keymember(ejabberd, 1, application:which_applications()).

%% Who is new on the board, who no longer, and whose slots may have run out;
%% when an hour is over, all.
tick(#state{host = S, dir = Dir, last = Last, whole = Before} = State, Now) ->
    Ours = known(chat(Dir), S),
    {Whole, Theirs} = case theirs(Dir, S) of
			  {ok, All} -> {true, All};
			  incomplete -> {false, Ours}
		      end,
    Whole orelse not Before orelse
	?ERROR_MSG("Not every name in ~ts/used can be read, or there are more than ~B: until then nobody new is counted for the "
		   "other programs", [Dir, ?MOST]),
    [begin delete(chat(Dir), Name), delete(limits(Dir), Name) end
     || Whole, {Name, _} <- ordsets:subtract(ordsets:union(Ours, known(limits(Dir), S)), Theirs)],
    Round = Now - Last >= ?ROUND,
    Due = case Round of
	      true -> Theirs;
	      false ->
		  ordsets:union(ordsets:subtract(Theirs, Ours),
				ordsets:intersection(Theirs, ordsets:from_list([{name(U, S), U} || U <- mod_account_quota_uploads:open(S)])))
	  end,
    New = State#state{whole = Whole},
    case Due == [] orelse mod_account_quota_limits:all(S) of
	{error, Reason} ->
	    ?WARNING_MSG("What the accounts of ~ts keep is not put right for the other programs, the database does not answer: ~p",
			 [S, Reason]),
	    New;
	_ ->
	    [person(U, S) || {_, U} <- Due],
	    case Round of
		true ->
		    _ = file:write_file(filename:join(chat(Dir), <<"round">>), <<>>),
		    New#state{last = Now, silent = silent(State, Now)};
		false ->
		    New
	    end
    end.

%% {Name, User} of S's accounts that the other programs have.
theirs(Dir, S) ->
    Lists = [names(filename:join([Dir, <<"used">>, P])) || P <- programs(Dir)],
    %% (without any other program there would be no board: one that is gone is a fault)
    case Lists == [] orelse lists:member(incomplete, Lists) of
	true -> incomplete;
	false -> {ok, ordsets:from_list([Person || {ok, Names} <- Lists, Person <- people(Names, S)])}
    end.

%% ... that we have an entry for in Dir.
known(Dir, S) ->
    case names(Dir) of
	{ok, Names} -> ordsets:from_list(people(Names, S));
	incomplete -> []
    end.

person(U, S) ->
    %% an account that is not there: said twice, with a database between that
    %% answers (ejabberd says so too when its database does not)
    case ejabberd_auth:user_exists(U, S) orelse mod_account_quota_limits:all(S) of
	true -> mod_account_quota_uploads:refresh(U, S);
	{ok, _} -> ejabberd_auth:user_exists(U, S) orelse gone(U, S), ok;
	{error, _} -> ok
    end.

%% The programs whose last round is a day ago; each is said once.
silent(#state{dir = Dir, silent = Before}, Now) ->
    Silent = [P || P <- programs(Dir), Now - round_of(filename:join([Dir, <<"used">>, P])) > ?SILENT],
    [?WARNING_MSG("~ts has not counted its files for a day: the room people have here is by its last numbers", [P])
     || P <- Silent -- Before],
    Silent.

%% (before its first: when its directory was made)
round_of(Dir) ->
    case file:read_link_info(filename:join(Dir, <<"round">>), [raw, {time, posix}]) of
	{ok, #file_info{mtime = T}} ->
	    T;
	{error, _} ->
	    {ok, #file_info{mtime = T}} = file:read_link_info(Dir, [raw, {time, posix}]),
	    T
    end.

%%--------------------------------------------------------------------
%% The files
%%--------------------------------------------------------------------
chat(Dir) -> filename:join([Dir, <<"used">>, <<"chat">>]).
limits(Dir) -> filename:join(Dir, <<"limit">>).

programs(Dir) ->
    case names(filename:join(Dir, <<"used">>)) of
	{ok, Names} -> [P || P <- Names, P /= <<"chat">>, re:run(P, <<"^[a-z]+$">>, [dollar_endonly]) /= nomatch];
	incomplete -> []
    end.

%% All of a directory's names, or none of them.
names(Dir) ->
    maybe
	{ok, #file_info{size = Size}} ?= file:read_link_info(Dir, [raw]),
	true ?= Size =< ?LARGEST,
	{ok, Names} ?= file:list_dir_all(Dir),
	true ?= length(Names) =< ?MOST,
	{ok, lists:sort([N || N0 <- Names, N <- [unicode:characters_to_binary(N0)], is_binary(N)])}
    else
	_ -> incomplete
    end.

%% {Name, User} of each account of S among the names.
people(Names, S) ->
    [{Name, U} || Name <- Names, {ok, U} <- [account(Name, S)]].

name(U, S) ->
    binary:encode_hex(<<U/binary, $@, S/binary>>, lowercase).

%% The user a name says, if it is one of S, letter for letter as here.
account(Name, S) ->
    maybe
	match ?= re:run(Name, <<"^([0-9a-f]{2})+$">>, [dollar_endonly, {capture, none}]),
	[U, S] ?= binary:split(binary:decode_hex(Name), <<"@">>),
	true ?= U /= <<>> andalso jid:nodeprep(U) == U,
	{ok, U}
    else
	_ -> error
    end.

%% What an entry of a program says, `missing`, or `unknown`.
number(File) ->
    case content(File) of
	{ok, Text} ->
	    case re:run(Text, <<"^[0-9]{1,16}$">>, [dollar_endonly, {capture, none}]) == match andalso binary_to_integer(Text) of
		N when is_integer(N), N =< 1 bsl 53 -> N;
		_ -> unknown
	    end;
	{error, enoent} -> missing;
	{error, _} -> unknown
    end.

%% Where a link leads, which is not looked at. It may be no text at all.
content(File) ->
    maybe
	{ok, Target} ?= file:read_link_all(File),
	case unicode:characters_to_binary(Target) of Text when is_binary(Text) -> {ok, Text}; _ -> {error, einval} end
    end.

%% Whole or not at all, and only what changes.
write(Dir, Name, Text) ->
    File = filename:join(Dir, Name),
    case content(File) of
	{ok, Text} ->
	    ok;
	_ ->
	    New = filename:join(Dir, <<$., Name/binary>>),
	    _ = file:delete(New),
	    maybe
		ok ?= file:make_symlink(Text, New),
		ok ?= file:rename(New, File)
	    else
		{error, Reason} ->
		    ?ERROR_MSG("Cannot write ~ts, for the other programs that keep people's files: ~ts",
			       [File, file:format_error(Reason)])
	    end
    end,
    ok.

delete(Dir, Name) ->
    _ = file:delete(filename:join(Dir, Name)),
    ok.
