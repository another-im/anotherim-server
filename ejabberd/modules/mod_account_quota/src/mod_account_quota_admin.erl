%%% mod_account_quota_admin: an account's limits read and changed from
%%% outside while ejabberd runs, by ejabberdctl or the admin API. The same
%%% words and the same JSON as anotherim-server's Prosody and Openfire:
%%%
%%%   account_quota_get USER HOST
%%%       {"account":"ann@example.com",
%%%        "files":{"limit":1073741824,"own":false,"used":52311},
%%%        "messages":{"limit":134217728,"own":false,"used":10480},
%%%        "uploads":{"limit":1073741824,"own":false,"used":52311}}
%%%   account_quota_set USER HOST files|messages LIMIT yes|no
%%%   account_quota_reset USER HOST files|messages|all yes|no
%%%   account_quota_list HOST
%%%       {"accounts":[{"account":"ann@example.com","files":5368709120,"uploads":5368709120}],
%%%        "gateways":[{"address":"telegram.example.com","files":3,"bytes":70000}]}
%%%   account_quota_files USER HOST
%%%       {"account":"ann@example.com",
%%%        "files":[{"older_than_days":0,"files":12,"bytes":52311},...]}
%%%   account_quota_files_delete USER HOST DAYS yes|no
%%%       {"account":"ann@example.com","older_than_days":90,"files":4,"bytes":20000,"deleted":false}
%%%
%%% With other programs that have files of the account, `files` has its parts
%%% behind `used`: "chats":52311,"cloud":70000 (mod_account_quota_board).
%%%
%%% `uploads` is what `files` was called in 202612.1 and .2: understood, and
%%% beside it in the JSON, until 2027.02.
%%%
%%% A limit of null is unlimited. The last word yes: a limit on messages
%%% below what the account keeps, which deletes its oldest messages within
%%% the hour, is set, and files are deleted; with no, the first is refused
%%% saying so and the second only counted.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_account_quota_admin).

-export([commands/0]).
-export([get/2, set/5, reset/4, list/1, files/2, files_delete/4]).

-include("ejabberd_commands.hrl").

commands() ->
    Json = {json, string},
    User = [{user, binary}, {host, binary}],
    [command(account_quota_get, get, "An account's limits and what it uses, as JSON", User, Json,
	     [<<"alice">>, <<"example.com">>]),
     command(account_quota_set, set, "Give an account a limit of its own (files or messages; 5G, unlimited)",
	     User ++ [{what, binary}, {limit, binary}, {confirm, binary}], Json,
	     [<<"alice">>, <<"example.com">>, <<"files">>, <<"5G">>, <<"no">>]),
     command(account_quota_reset, reset, "Give an account the default limit again (files, messages, or both: all)",
	     User ++ [{what, binary}, {confirm, binary}], Json,
	     [<<"alice">>, <<"example.com">>, <<"files">>, <<"no">>]),
     command(account_quota_list, list, "The accounts with limits of their own, and the gateways' files, as JSON",
	     [{host, binary}], Json, [<<"example.com">>]),
     command(account_quota_files, files, "An account's uploaded files by age, as JSON", User, Json,
	     [<<"alice">>, <<"example.com">>]),
     command(account_quota_files_delete, files_delete,
	     "Delete an account's uploaded files older than so many days (confirm: yes; no only counts them)",
	     User ++ [{days, integer}, {confirm, binary}], Json,
	     [<<"alice">>, <<"example.com">>, 90, <<"no">>])].

command(Name, Function, Desc, Args, Result, Example) ->
    #ejabberd_commands{name = Name, tags = [accounts], desc = Desc, module = ?MODULE, function = Function,
		       args = Args, args_example = Example, result = Result}.

get(User, Host) ->
    account(User, Host, fun(U, S) -> show(U, S) end).

%% Never a default in place of what the database does not say.
show(U, S) ->
    maybe
	{ok, FilesOwn} ?= is_own(uploads, U, S),
	{ok, MessagesOwn} ?= is_own(messages, U, S),
	{ok, Messages} ?= mod_account_quota:total(U, S),
	{_, Bytes} = mod_account_quota_uploads:used(U, S),
	Limit = mod_account_quota_uploads:limit(U, S),
	%% the other programs' (cloud: Nextcloud), when there are any
	Others = mod_account_quota_board:others(U, S),
	Parts = [{chats, Bytes} | [{binary_to_atom(P), N} || {P, N} <- Others]],
	Files = {[{limit, Limit}, {own, FilesOwn}, {used, lists:sum([N || {_, N} <- Parts])} | [Part || Others /= [], Part <- Parts]]},
	object([{account, address(U, S)},
		{files, Files},
		{messages, {[{limit, messages_limit(U, S)}, {own, MessagesOwn}, {used, Messages}]}},
		{uploads, {[{limit, Limit}, {own, FilesOwn}, {used, Bytes}]}}])
    else
	{error, Reason} -> failed(db_failure, "The account cannot be read: ~p", [Reason])
    end.

is_own(What, U, S) ->
    case mod_account_quota_limits:own(What, U, S) of
	{ok, _} -> {ok, true};
	none -> {ok, false};
	Err -> Err
    end.

%% None for whom the access rule leaves free, whatever is set.
messages_limit(U, S) ->
    case mod_account_quota:applies(U, S) of
	true -> mod_account_quota:limit(U, S);
	false -> infinity
    end.

set(User, Host, What0, Limit0, Confirm) ->
    account(User, Host,
	    fun(U, S) ->
		    maybe
			{ok, What} ?= what(What0),
			{ok, Limit} ?= parse(What, Limit0),
			ok ?= confirmed(What, U, S, Limit, Confirm),
			stored(mod_account_quota_limits:set(What, U, S, Limit), U, S)
		    end
	    end).

reset(User, Host, What0, Confirm) ->
    account(User, Host,
	    fun(U, S) ->
		    maybe
			{ok, Whats} ?= whats(What0),
			ok ?= confirmed(lists:last(Whats), U, S, gen_mod:get_module_opt(S, mod_account_quota, limit), Confirm),
			stored(lists:foldl(fun(What, ok) -> mod_account_quota_limits:reset(What, U, S);
					      (_, Err) -> Err
					   end, ok, Whats), U, S)
		    end
	    end).

%% (messages last: they alone are confirmed)
whats(<<"all">>) -> {ok, [uploads, messages]};
whats(Word) ->
    case what(Word) of
	{ok, What} -> {ok, [What]};
	Err -> Err
    end.

what(<<"files">>) -> {ok, uploads};
what(<<"uploads">>) -> {ok, uploads};
what(<<"messages">>) -> {ok, messages};
what(Other) -> failed(invalid_what, "`files` or `messages`, not `~ts`", [Other]).

parse(What, Text) ->
    case mod_account_quota_limits:parse(What, Text) of
	{ok, Limit} -> {ok, Limit};
	{error, Why} -> failed(invalid_limit, "~ts, not `~ts`", [Why, Text])
    end.

%% A limit on messages under what is there deletes the oldest.
confirmed(messages, U, S, Limit, Confirm) when Limit /= infinity, Confirm /= <<"yes">> ->
    case mod_account_quota:applies(U, S) andalso mod_account_quota:total(U, S) of
	{error, Reason} ->
	    failed(db_failure, "What ~ts keeps cannot be measured, so nobody can say what this limit deletes. "
		   "Nothing is changed: ~p", [address(U, S), Reason]);
	{ok, Used} when Used > Limit ->
	    failed(conflict, "~ts keeps ~ts, and a limit of ~ts DELETES the oldest messages past it within the hour, "
		  "for good. Nothing is changed; to do it, end the command with yes (quota.sh: --yes)",
		  [address(U, S), mod_account_quota_limits:human(Used), mod_account_quota_limits:human(Limit)]);
	_ ->
	    ok
    end;
confirmed(_, _, _, _, _) ->
    ok.

stored(ok, U, S) ->
    mod_account_quota_uploads:refresh(U, S),
    show(U, S);
stored({error, Reason}, _, _) -> failed(db_failure, "The limit cannot be written: ~p", [Reason]).

list(Host) ->
    host(Host,
	 fun(S) ->
		 maybe
		     {ok, Own} ?= mod_account_quota_limits:all(S),
		     {ok, Others} ?= mod_account_quota_uploads:others(S),
		     object([{accounts, [{[{account, address(U, S)} | [{Name, maps:get(W, L)} || {Name, W} <- [{files, uploads}, {messages, messages}, {uploads, uploads}],
											       is_map_key(W, L)]]}
					 || {U, L} <- lists:sort(maps:to_list(Own))]},
			     {gateways, [{[{address, Who}, {files, N}, {bytes, B}]} || {Who, N, B} <- Others]}])
		 else
		     {error, Reason} -> failed(db_failure, "The limits cannot be read: ~p", [Reason])
		 end
	 end).

files(User, Host) ->
    account(User, Host,
	    fun(U, S) ->
		    object([{account, address(U, S)},
			    {files, [{[{older_than_days, D}, {files, N}, {bytes, B}]}
				     || {D, N, B} <- mod_account_quota_uploads:ages(U, S)]}])
	    end).

files_delete(User, Host, Days, Confirm) when is_integer(Days), Days > 0 ->
    account(User, Host,
	    fun(U, S) ->
		    Delete = Confirm == <<"yes">>,
		    case Delete andalso mod_account_quota_uploads:delete_older(U, S, Days) of
			false ->
			    {N, B} = mod_account_quota_uploads:older(U, S, Days),
			    deleted(U, S, Days, N, B, false);
			{error, shared} ->
			    failed(conflict, "With jid_in_url: node other accounts may have files in the same directory: "
				   "none is deleted", []);
			{N, B} ->
			    deleted(U, S, Days, N, B, true)
		    end
	    end);
files_delete(_, _, Days, _) ->
    failed(invalid_days, "A number of days, 1 or more, not ~p", [Days]).

deleted(U, S, Days, N, B, Deleted) ->
    object([{account, address(U, S)}, {older_than_days, Days}, {files, N}, {bytes, B}, {deleted, Deleted}]).

%% An account that exists.
account(User, Host, F) ->
    mod_account_quota:with_account(
      User, Host,
      fun(U, S) ->
	      case ejabberd_auth:user_exists(U, S) of
		  true -> F(U, S);
		  false -> failed(not_exists, "There is no account ~ts", [address(U, S)])
	      end
      end).

host(Host, F) ->
    mod_account_quota:with_account(<<"any">>, Host, fun(_, S) -> F(S) end).

failed(Kind, Format, Args) ->
    mod_account_quota:cmd_error(Kind, Format, Args).

address(U, S) ->
    jid:encode(jid:make(U, S)).

%% JSON with its members in the order given: {[{Name, Value}]} an object.
object(Members) ->
    iolist_to_binary(json({Members})).

json({Members}) ->
    [${, lists:join($,, [[$", atom_to_binary(K), $", $:, json(V)] || {K, V} <- Members]), $}];
json(L) when is_list(L) -> [$[, lists:join($,, [json(V) || V <- L]), $]];
json(B) when is_binary(B) -> misc:json_encode(B);
json(N) when is_integer(N) -> integer_to_binary(N);
json(Bool) when is_boolean(Bool) -> atom_to_binary(Bool);
json(None) when None == infinity; None == unknown -> <<"null">>.
