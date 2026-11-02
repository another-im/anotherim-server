%%% mod_asip: SIP-only accounts for the release's own mod_sip, the way
%%% mod_apush sits beside mod_push.
%%%
%%% ejabberd 26.09's mod_sip checks a SIP digest against
%%% ejabberd_auth:get_password_s/2, which needs a plaintext password; a
%%% server storing its passwords SCRAM'ed (auth_password_format: scram) has
%%% none, so no account can use SIP. This module lists the accounts that
%%% may (option accounts: "user@host" => their SIP password, in plaintext,
%%% as a component's secret is in ejabberd.yml), and the auth backend
%%% beside it, ejabberd_auth_asip (auth_method: [asip, mnesia]), gives
%%% mod_sip that password and nothing else any account. Every other account
%%% keeps failing mod_sip's digest, so the list is also who may use SIP.
%%%
%%% A listed account is for SIP only: an XMPP login of it (any mechanism)
%%% is refused with not-authorized (c2s_auth_result), and it cannot be
%%% registered through ejabberd_auth. asip comes FIRST in auth_method:
%%% ejabberd_auth asks the backends in that order and takes the first that
%%% knows the user, and a password set for any name (ejabberdctl
%%% change_password, an account created by hand) lands in the first backend
%%% that takes it, mnesia; with asip after mnesia such a row would hide the
%%% SIP password. start/2 logs an error for that order and for a listed name
%%% that another backend has (asip first, that XMPP account is hidden).
%%% ejabberd 26.09 has no hook on OAuth token issuance, and its password
%%% grant checks ejabberd_auth:check_password/4, which this backend answers
%%% from the same plaintext: start/2 logs an error for every listed account
%%% the host's oauth_access allows, with the fix (an acl sip_accounts and
%%% oauth_access: [deny: sip_accounts, allow: all]).
%%%
%%% It changes nothing in mod_sip, which is configured as usual, with the
%%% ejabberd_sip listener; start/2 logs an error for whatever of the three
%%% (mod_sip, the listener, asip first in auth_method) is missing.
-module(mod_asip).
-behaviour(gen_mod).

-export([start/2, stop/1, reload/3, depends/2, mod_opt_type/1, mod_options/1, mod_doc/0]).
-export([c2s_auth_result/3, password/2, accounts/1]).

-include_lib("xmpp/include/xmpp.hrl").
-include("logger.hrl").
-include("translate.hrl").

start(Host, Opts) ->
    check_setup(Host, Opts),
    ejabberd_hooks:add(c2s_auth_result, Host, ?MODULE, c2s_auth_result, 50).

stop(Host) ->
    ejabberd_hooks:delete(c2s_auth_result, Host, ?MODULE, c2s_auth_result, 50).

reload(Host, NewOpts, _OldOpts) ->
    check_setup(Host, NewOpts).

depends(_Host, _Opts) ->
    [{mod_sip, soft}].

mod_opt_type(accounts) ->
    econf:map(
      econf:and_then(
	econf:jid(),
	fun(#jid{luser = LUser, lserver = LServer, lresource = <<"">>})
	      when LUser /= <<"">> ->
		{LUser, LServer};
	   (JID) ->
		econf:fail({bad_jid, jid:encode(JID)})
	end),
      econf:non_empty(econf:binary()),
      [unique, {return, map}]).

mod_options(_Host) ->
    [{accounts, #{}}].

mod_doc() ->
    #{desc =>
	  [?T("SIP-only accounts for mod_sip on a server that stores "
	      "passwords SCRAM'ed: the accounts listed, each with its SIP "
	      "password, are given to mod_sip by the auth backend 'asip' "
	      "(auth_method: [asip, mnesia], asip first); no other account can pass "
	      "mod_sip's digest, and a listed account cannot log in to XMPP. "
	      "Use with mod_sip and the ejabberd_sip listener.")],
      opts =>
	  [{accounts,
	    #{value => "{JID: Password}",
	      desc =>
		  ?T("The SIP-only accounts of this host, each bare JID "
		     "'user@host' with its SIP password in plaintext "
		     "(mod_sip's digest needs it). Entries of other hosts "
		     "are ignored. The default is none.")}}],
      example =>
	  ["auth_method: [asip, mnesia]",
	   "modules:",
	   "  mod_sip: {}",
	   "  mod_asip:",
	   "    accounts:",
	   "      \"pbx@example.com\": \"a long random secret\""]}.

%% This host's accounts.
-spec accounts(binary()) -> #{{binary(), binary()} => binary()}.
accounts(Host) ->
    case gen_mod:is_loaded(Host, ?MODULE) of
	true ->
	    maps:filter(fun({_, S}, _) -> S == Host end,
			gen_mod:get_module_opt(Host, ?MODULE, accounts));
	false ->
	    #{}
    end.

%% The SIP password of LUser@LServer, if listed.
-spec password(binary(), binary()) -> {ok, binary()} | error.
password(LUser, LServer) ->
    maps:find({LUser, LServer}, accounts(LServer)).

%% A listed account's XMPP login, whatever its mechanism: refused.
c2s_auth_result(#{lserver := LServer} = State, true, User) ->
    case password(jid:nodeprep(User), LServer) of
	{ok, _} ->
	    ?WARNING_MSG("Refusing an XMPP login of ~ts@~ts, a SIP-only account (mod_asip)",
			 [User, LServer]),
	    {stop, ejabberd_c2s:send(State, xmpp:serr_not_authorized())};
	error ->
	    State
    end;
c2s_auth_result(State, _Result, _User) ->
    State.

check_setup(Host, Opts) ->
    Accounts = gen_mod:get_opt(accounts, Opts),
    [?WARNING_MSG("mod_asip at ~ts: ~ts@~ts is not of this host, ignored", [Host, U, S])
     || {U, S} <- maps:keys(Accounts), S /= Host],
    [?ERROR_MSG("mod_asip at ~ts: ~ts", [Host, Problem]) || Problem <- problems(Host)],
    [?ERROR_MSG("mod_asip at ~ts: ~ts@~ts is also an account of another auth backend: "
		"with asip first that account is hidden, after it the SIP password is", [Host, U, S])
     || {U, S} <- maps:keys(Accounts), S == Host, in_other_backend(U, S)],
    [?ERROR_MSG("mod_asip at ~ts: ~ts@~ts may get OAuth tokens with its SIP password "
		"(oauth_access allows it); list the SIP accounts in an acl, sip_accounts, "
		"and set oauth_access: [deny: sip_accounts, allow: all]", [Host, U, S])
     || {U, S} <- maps:keys(Accounts), S == Host,
	acl:match_rule(S, ejabberd_option:oauth_access(S), jid:make(U, S)) == allow],
    ok.

%% Whether another auth backend has U@S too; not known yet while ejabberd
%% starts (its tables may not be there).
in_other_backend(U, S) ->
    try ejabberd_auth:user_exists_in_other_modules(ejabberd_auth_asip, U, S) /= false
    catch _:_ -> false
    end.

problems(Host) ->
    [<<"mod_sip is not configured: nothing uses the SIP accounts">>
     || not gen_mod:is_loaded(Host, mod_sip)] ++
    [<<"no ejabberd_sip listener: mod_sip cannot be reached">>
     || not lists:any(fun({_, ejabberd_sip, _}) -> true; (_) -> false end,
		      ejabberd_option:listen())] ++
    case ejabberd_option:auth_method(Host) of
	[asip | _] -> [];
	Methods ->
	    case lists:member(asip, Methods) of
		true -> [<<"asip is not first in auth_method: an account of an earlier "
			   "backend with a listed name hides its SIP password">>];
		false -> [<<"auth_method has no asip: mod_sip cannot have the SIP passwords">>]
	    end
    end.
