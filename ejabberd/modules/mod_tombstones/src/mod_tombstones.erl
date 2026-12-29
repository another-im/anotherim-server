%%% mod_tombstones: a deleted account's username cannot be registered again.
%%%
%%% Whoever registers a name that was deleted inherits what the name still
%%% owns elsewhere: a gateway's link made while it was another's, MUC
%%% affiliations, entries in other people's rosters, bookmarks, OMEMO trust.
%%% So when an account is removed (the remove_user hook, which every path
%%% runs: XEP-0077 <remove/>, ejabberdctl unregister, the admin API,
%%% mod_admin_extra's delete_old_users) the module keeps a tombstone for
%%% user@host with the time, and ejabberd_auth:try_register, which every
%%% registration goes through (in-band XEP-0077, invitations, the web
%%% forms, ejabberdctl register, the admin API), is refused for that name by
%%% the check_register_user hook. ejabberd turns that refusal into
%%% not_allowed; on a client's stream (in-band registration, with or
%%% without an invitation) the module makes the answer an XEP-0077
%%% <conflict/> saying why: check_register_user marks the c2s process,
%%% which sends the error right after (c2s_filter_send), and the mark is
%%% gone with that send. An invitation's registration on SQL runs in an
%%% SQL worker (mod_invites_sql's transaction), not in the c2s process: the
%%% refusal is noted by name for a few seconds there, and the c2s process,
%%% which noted the name it asked for, finds it.
%%%
%%% A tombstone is kept for `expire` (infinity by default: the name never
%%% comes back); past it the name is free and the tombstone is dropped
%%% when it is next met. The operator lists tombstones and frees a name by
%%% hand with two commands (ejabberdctl or the admin API):
%%%
%%%   list_tombstones HOST          the names, with when each was deleted
%%%   remove_tombstone USER HOST    the name may be registered again. Refused
%%%                                 with `parts`: the server's free-name.sh
%%%   remove_tombstone_parts_done USER HOST   the same once those are done
%%%
%%% The module, which sees every registration on a client's stream, also
%%% keeps that stream alive under a ping (XEP-0199): once the client has
%%% asked for the registration form, its ping to the server is answered,
%%% where ejabberd ends an unauthenticated stream for it. The form's proof
%%% of work (captcha_pow) can take a user of the web page longer than a
%%% client waits before it pings (Gajim, some 29 s). Any other stanza still
%%% ends the stream, and so does ejabberd's negotiation_timeout (120 s from
%%% the connection), which a ping does not move.
%%%
%%% The store is the backend's: mod_tombstones_mnesia (default_db's
%%% default) or mod_tombstones_sql (SQLite or PostgreSQL).
%%%
%%% `access` (an access rule, `all` by default) says whose removal leaves a
%%% tombstone: on a host that takes anonymous logins too (mod_guests) it is
%%% the rule for the accounts, since a guest is removed at every logout and
%%% by the sweep, and a row per guest login would never stop growing.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_tombstones).
-behaviour(gen_mod).

-export([start/2, stop/1, reload/3, depends/2, mod_opt_type/1, mod_options/1, mod_doc/0]).
-export([remove_user/2, remove_user_prepare/3, remove_user_failed/2, remove_user_finish/3, check_register_user/4, c2s_unauthenticated_packet/2, c2s_filter_send/1]).
-export([list_tombstones/1, remove_tombstone/2, remove_tombstone_parts_done/2]).

-include_lib("xmpp/include/xmpp.hrl").
-include("logger.hrl").
-include("ejabberd_commands.hrl").

-ifdef(TEST).
-compile([export_all, nowarn_export_all]).
-endif.

-define(TEXT, <<"This username was used before and cannot be registered again">>).
%% The c2s process's mark: its registration was refused for a tombstone.
-define(MARK, mod_tombstones_refused).
%% The name a c2s process's stream asked to register, and the names refused
%% for a tombstone in another process, with the time (ms).
-define(PENDING, mod_tombstones_pending).
-define(REFUSED, mod_tombstones_refused_names).
-define(REFUSED_FOR, 10000).

%%--------------------------------------------------------------------
%% gen_mod
%%--------------------------------------------------------------------
%% With db_type sql and no SQLite or PostgreSQL the module does not start
%% (and ejabberd, starting, stops): a server asked to keep tombstones that
%% keeps none would let every deleted name be taken again unnoticed.
start(Host, Opts) ->
    Mod = gen_mod:db_mod(Opts, ?MODULE),
    case Mod /= mod_tombstones_sql orelse lists:member(ejabberd_option:sql_type(Host), [sqlite, pgsql]) of
	true ->
	    case Mod:init(Host, Opts) of
		ok ->
		    _ = code:ensure_loaded(ejabberd_auth),
		    says_which(Host, erlang:function_exported(ejabberd_auth, remove_user_then, 3)),
		    catch ets:new(?REFUSED, [named_table, public, set, {heir, erlang:group_leader(), none}]),
		    {ok, [{commands, commands()},
			  {hook, remove_user_prepare, remove_user_prepare, 50},
			  {hook, remove_user, remove_user, 50},
			  {hook, remove_user_failed, remove_user_failed, 50},
			  {hook, remove_user_finish, remove_user_finish, 50},
			  {hook, check_register_user, check_register_user, 50},
			  {hook, c2s_unauthenticated_packet, c2s_unauthenticated_packet, 5},
			  {hook, c2s_filter_send, c2s_filter_send, 50}]};
		Err ->
		    Err
	    end;
	false ->
	    ?ERROR_MSG("mod_tombstones with db_type sql needs sql_type sqlite or pgsql on ~ts (it is ~p)",
		       [Host, ejabberd_option:sql_type(Host)]),
	    {error, sql_type}
    end.

%% remove_user_prepare, remove_user_failed and remove_user_finish are hooks of
%% anotherim-server's ejabberd (ejabberd/patches/ejabberd/36), and so is this
%% function; elsewhere remove_user keeps the tombstone.
says_which(_Host, true) ->
    ok;
says_which(Host, false) ->
    ?INFO_MSG("mod_tombstones on ~ts: this ejabberd has no hooks before and after an account's removal, "
	      "so a name is kept during it and what the account leaves behind is not looked at "
	      "(ejabberd/modules/mod_tombstones/README.md)", [Host]).

stop(_Host) ->
    ok.

reload(_Host, _NewOpts, _OldOpts) ->
    ok.

depends(_Host, _Opts) ->
    [].

mod_opt_type(expire) -> econf:timeout(second, infinity);
mod_opt_type(access) -> econf:acl();
mod_opt_type(parts) -> econf:list(econf:binary());
mod_opt_type(db_type) -> econf:db_type(?MODULE).

mod_options(Host) ->
    [{expire, infinity},
     {access, all},
     {parts, []},
     {db_type, ejabberd_config:default_db(Host, ?MODULE)}].

mod_doc() ->
    #{desc => ["Keeps a tombstone for every account removed, and refuses to register "
	       "its username again (ejabberd/modules/mod_tombstones)."],
      opts => [{expire, #{value => "timeout() | infinity",
			  desc => "How long a deleted username stays taken. The default is 'infinity'."}},
	       {access, #{value => "AccessName",
			  desc => "Whose removal leaves a tombstone: the accounts alone on a host with anonymous logins. The default is 'all'."}},
	       {parts, #{value => "[Name, ...]",
			 desc => "Programs beside the server that keep things by an address and do not all hear of a deletion. "
				 "With any, 'remove_tombstone' is refused, and 'remove_tombstone_parts_done' frees a name. The default is '[]'."}},
	       {db_type, #{value => "mnesia | sql",
			   desc => "Where the tombstones are kept: Mnesia or SQL (SQLite or PostgreSQL). "
				   "The default is default_db's."}}]}.

mod(Host) ->
    gen_mod:db_mod(Host, ?MODULE).

%%--------------------------------------------------------------------
%% The hooks
%%--------------------------------------------------------------------
%% Before an account is removed (ejabberd/patches/ejabberd/36): its
%% tombstone. Where it cannot be kept the account is not removed.
remove_user_prepare(ok, LUser, LServer) ->
    case leaves_one(LUser, LServer) of
	true ->
	    case begins(LUser, LServer) andalso (mod(LServer)):store(LUser, LServer, now_s()) of
		ok ->
		    ok;
		false ->
		    ?ERROR_MSG("~ts@~ts is being deleted already", [LUser, LServer]),
		    {error, db_failure};
		Err ->
		    ends(LUser, LServer),
		    ?ERROR_MSG("~ts@~ts is not deleted, its tombstone cannot be kept: ~p", [LUser, LServer, Err]),
		    {error, db_failure}
	    end;
	false ->
	    ok
    end;
remove_user_prepare(Acc, _LUser, _LServer) ->
    Acc.

%% From its first step to its last a deletion is alone with the name, in the
%% whole cluster. (The process that asks holds it: it goes with the process,
%% and with its node.)
begins(LUser, LServer) ->
    global:set_lock({{?MODULE, LUser, LServer}, self()}, [node() | nodes()], 0).

ends(LUser, LServer) ->
    global:del_lock({{?MODULE, LUser, LServer}, self()}, [node() | nodes()]).

remove_user_failed(LUser, LServer) ->
    ends(LUser, LServer),
    ok.

%% After the modules: what the database has of the name, with an answer for
%% each table.
remove_user_finish(ok, LUser, LServer) ->
    Cleared = leaves_one(LUser, LServer) andalso mod_tombstones_clear:clear(LUser, LServer),
    ends(LUser, LServer),
    case Cleared of
	{error, Where} ->
	    ?ERROR_MSG("~ts@~ts is deleted, but not all that belonged to it: ~ts. Its name stays shut", [LUser, LServer, Where]),
	    {error, {leftovers, Where}};
	_ ->
	    ok
    end;
remove_user_finish(Acc, _LUser, _LServer) ->
    Acc.

leaves_one(LUser, LServer) ->
    acl:match_rule(LServer, gen_mod:get_module_opt(LServer, ?MODULE, access), jid:make(LUser, LServer)) == allow.

%% An account removed: its tombstone, with the time (a name freed by hand
%% and taken and deleted again gets a new one); none for a user `access`
%% denies (a guest).
remove_user(LUser, LServer) ->
    case leaves_one(LUser, LServer) of
	true ->
	    case (mod(LServer)):store(LUser, LServer, now_s()) of
		ok ->
		    ?INFO_MSG("Tombstone kept for ~ts@~ts", [LUser, LServer]);
		Err ->
		    ?ERROR_MSG("Tombstone for ~ts@~ts not kept: ~p", [LUser, LServer, Err])
	    end;
	false ->
	    ok
    end,
    ok.

%% A registration: refused when the name has a live tombstone, and when
%% the store cannot say (a deleted name must not slip through).
check_register_user(false, _User, _Server, _Password) ->
    false;
check_register_user(true, User, Server, _Password) ->
    LUser = jid:nodeprep(User),
    LServer = jid:nameprep(Server),
    case lookup(LUser, LServer) of
	none ->
	    true;
	{ok, Time} ->
	    ?INFO_MSG("Registration of ~ts@~ts refused: deleted at ~ts",
		      [LUser, LServer, encode_time(Time)]),
	    put(?MARK, true),
	    catch ets:insert(?REFUSED, {{LUser, LServer}, erlang:monotonic_time(millisecond)}),
	    {stop, false};
	{error, Reason} ->
	    ?ERROR_MSG("Registration of ~ts@~ts refused: the tombstones cannot be read: ~p",
		       [LUser, LServer, Reason]),
	    {stop, false}
    end.

%% What a client's stream sends: the error answering a registration
%% check_register_user refused in this process becomes a conflict that
%% says why (ejabberd's own is not-allowed, or with an invitation an
%% internal-server-error, mod_invites mapping the not-allowed again). The
%% mark goes with the next stanza sent, whatever it is.
c2s_filter_send({Pkt, State} = Acc) ->
    Marked = erase(?MARK) == true,
    Refused = refused(erase(?PENDING)),
    case {Marked orelse Refused, Pkt} of
	{true, #iq{type = error, lang = Lang}} ->
	    {Pkt#iq{sub_els = [xmpp:err_conflict(?TEXT, Lang)]}, State};
	_ ->
	    Acc
    end.

%% A registration on a client's stream before mod_register's and
%% mod_invites' (10): the name it asks for, which c2s_filter_send looks
%% for among the refused ones.
c2s_unauthenticated_packet(#{server := Server} = State, #iq{type = set} = IQ) ->
    case catch xmpp:get_subtag(IQ, #register{}) of
	#register{} = R ->
	    case reg_name(R) of
		U when is_binary(U) -> put(?PENDING, {jid:nodeprep(U), jid:nameprep(Server)});
		_ -> ok
	    end;
	_ ->
	    ok
    end,
    State;
%% The form asked for, and then a ping to the server (see the top).
c2s_unauthenticated_packet(State, #iq{type = get, to = To, sub_els = [_]} = IQ) ->
    case xmpp:has_subtag(IQ, #register{}) of
	true ->
	    State#{register_form => true};
	false ->
	    case maps:is_key(register_form, State) andalso xmpp:has_subtag(IQ, #ping{})
		andalso is_server(To, State) of
		true ->
		    Pong = xmpp:set_from_to(xmpp:make_iq_result(IQ), To, undefined),
		    {stop, ejabberd_c2s:send(State, Pong)};
		false ->
		    State
	    end
    end;
c2s_unauthenticated_packet(State, _Pkt) ->
    State.

is_server(undefined, _State) -> true;
is_server(#jid{luser = <<>>, lserver = Host, lresource = <<>>}, #{lserver := Host}) -> true;
is_server(_, _State) -> false.

reg_name(#register{username = U}) when is_binary(U) ->
    U;
reg_name(#register{xdata = #xdata{} = X}) ->
    hd(xmpp_util:get_xdata_values(<<"username">>, X) ++ [undefined]);
reg_name(_) ->
    undefined.

%% The name refused for a tombstone a moment ago (in an SQL worker).
refused(undefined) ->
    false;
refused(Key) ->
    case catch ets:take(?REFUSED, Key) of
	[{_, T}] -> erlang:monotonic_time(millisecond) - T < ?REFUSED_FOR;
	_ -> false
    end.

%% A live tombstone's time; an expired one is dropped and is none.
lookup(LUser, LServer) ->
    case (mod(LServer)):lookup(LUser, LServer) of
	{ok, Time} ->
	    case is_live(LServer, Time) of
		true ->
		    {ok, Time};
		false ->
		    %% (the name is free then)
		    case free(LUser, LServer) of
			{left, Where} -> {error, {leftovers, Where}};
			Res when Res == ok; Res == notfound -> none;
			Err -> {error, Err}
		    end
	    end;
	Other ->
	    Other
    end.

is_live(LServer, Time) ->
    case gen_mod:get_module_opt(LServer, ?MODULE, expire) of
	infinity -> true;
	Ms -> Time * 1000 + Ms > erlang:system_time(millisecond)
    end.

%%--------------------------------------------------------------------
%% The commands
%%--------------------------------------------------------------------
commands() ->
    [#ejabberd_commands{name = list_tombstones, tags = [accounts],
			desc = "List the deleted usernames that cannot be registered again",
			longdesc = "Each with the time its account was removed (UTC). "
				   "Expired tombstones are not listed.",
			module = ?MODULE, function = list_tombstones,
			args = [{host, binary}],
			args_desc = ["Server name"],
			args_example = [<<"example.com">>],
			result = {tombstones, {list, {tombstone, {tuple, [{user, string}, {deleted, string}]}}}},
			result_example = [{<<"alice">>, <<"2026-11-02T12:00:00Z">>}],
			result_desc = "The usernames and when they were deleted"},
     #ejabberd_commands{name = remove_tombstone, tags = [accounts],
			desc = "Let a deleted username be registered again",
			longdesc = "Refused while programs beside the server keep things by the address (the option parts).",
			module = ?MODULE, function = remove_tombstone,
			args = [{user, binary}, {host, binary}],
			args_desc = ["Username", "Server name"],
			args_example = [<<"alice">>, <<"example.com">>],
			result = {res, restuple},
			result_example = {ok, <<"Tombstone of alice@example.com removed">>}},
     #ejabberd_commands{name = remove_tombstone_parts_done, tags = [accounts],
			desc = "Let a deleted username be registered again, once the programs beside the server let go of it",
			module = ?MODULE, function = remove_tombstone_parts_done,
			args = [{user, binary}, {host, binary}],
			args_desc = ["Username", "Server name"],
			args_example = [<<"alice">>, <<"example.com">>],
			result = {res, restuple},
			result_example = {ok, <<"Tombstone of alice@example.com removed">>}}].

%% An error is ejabberd's extended one, {error, Kind, 1, Text}, which
%% ejabberdctl prints as "Error: Kind: Text" (exit status 1) and the admin
%% API answers with the text.
list_tombstones(Host) ->
    with_host(
      Host,
      fun(LServer) ->
	      case (mod(LServer)):list(LServer) of
		  {ok, Rows} ->
		      lists:sort([{LUser, encode_time(Time)}
				  || {LUser, Time} <- Rows, is_live(LServer, Time)]);
		  {error, Reason} ->
		      cmd_error(db_failure, "The tombstones cannot be read: ~p", [Reason])
	      end
      end).

remove_tombstone(User, Host) ->
    with_host(
      Host,
      fun(LServer) ->
	      case gen_mod:get_module_opt(LServer, ?MODULE, parts) of
		  [] -> remove_tombstone_parts_done(User, LServer);
		  Parts ->
		      cmd_error(parts, "Not freed: ~ts may keep what was the old one's. On the host, with the deployment's domain: "
				"scripts/free-name.sh <domain> ~ts@~ts", [lists:join(<<", ">>, Parts), User, LServer])
	      end
      end).

remove_tombstone_parts_done(User, Host) ->
    with_host(
      Host,
      fun(LServer) ->
	      case jid:nodeprep(User) of
		  error ->
		      cmd_error(invalid_user, "Malformed username", []);
		  LUser ->
		      Jid = <<LUser/binary, $@, LServer/binary>>,
		      case free(LUser, LServer) of
			  ok -> {ok, <<"Tombstone of ", Jid/binary, " removed">>};
			  notfound -> cmd_error(not_found, "No tombstone for ~ts", [Jid]);
			  {left, Where} ->
			      cmd_error(leftovers, "Not freed: ~ts may still have what was the old one's of ~ts, and it cannot be cleared now. "
					"The name stays shut. Give the command again", [Where, Jid]);
			  busy -> cmd_error(busy, "Not freed: the deletion of ~ts is still going on. Give the command again later", [Jid]);
			  {error, Reason} -> cmd_error(db_failure, "The tombstones cannot be changed: ~p", [Reason])
		      end
	      end
      end).

%% A name is freed once all is cleared. Where there is an account, only the
%% tombstone goes.
free(LUser, LServer) ->
    case begins(LUser, LServer) of
	true -> try free_alone(LUser, LServer) after ends(LUser, LServer) end;
	false -> busy
    end.

free_alone(LUser, LServer) ->
    Mod = mod(LServer),
    case Mod:lookup(LUser, LServer) of
	{ok, _} ->
	    case mod_tombstones_clear:exists(LUser, LServer) of
		true -> Mod:delete(LUser, LServer);
		false -> free_shut(LUser, LServer);
		{error, _} -> {left, <<"the database">>}
	    end;
	none ->
	    notfound;
	Err ->
	    Err
    end.

free_shut(LUser, LServer) ->
    case mod_tombstones_clear:clear_and_free(LUser, LServer) of
	ok ->
	    _ = (mod(LServer)):delete(LUser, LServer),		% (Mnesia's)
	    %% and what the nodes have in memory
	    _ = ejabberd_admin:clear_cache(),
	    ok;
	none ->
	    notfound;
	{error, Where} ->
	    {left, Where}
    end.

with_host(Host, F) ->
    LServer = jid:nameprep(Host),
    case is_binary(LServer) andalso gen_mod:is_loaded(LServer, ?MODULE) of
	true -> F(LServer);
	false -> cmd_error(invalid_host, "mod_tombstones does not run on ~ts", [Host])
    end.

cmd_error(Kind, Format, Args) ->
    {error, Kind, 1, iolist_to_binary(io_lib:format(Format, Args))}.

%%--------------------------------------------------------------------
now_s() ->
    erlang:system_time(second).

encode_time(Time) ->
    list_to_binary(calendar:system_time_to_rfc3339(Time, [{unit, second}, {offset, "Z"}])).
