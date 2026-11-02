%%% ejabberd_auth_asip: the auth backend of mod_asip's SIP-only accounts
%%% (auth_method: [asip, mnesia] or [asip, sql]; asip first, mod_asip.erl
%%% says why). It knows only the
%%% accounts mod_asip lists for the host and gives their passwords in
%%% plaintext, which is what mod_sip's digest check needs
%%% (ejabberd_auth:get_password_s/2) and what a SCRAM'ed store cannot give.
%%% Read-only: nothing registers, changes or removes an account here; the
%%% list is ejabberd.yml's. Nothing is cached, so a reload_config takes
%%% effect at once. mod_asip refuses these accounts' XMPP logins.
-module(ejabberd_auth_asip).
-behaviour(ejabberd_auth).

-export([start/1, stop/1, reload/1, plain_password_required/1, store_type/1,
	 use_cache/1, get_password/2, user_exists/2, check_password/4,
	 try_register/3, set_password/3, remove_user/2, get_users/2,
	 count_users/2]).

start(_Host) ->
    ok.

stop(_Host) ->
    ok.

reload(_Host) ->
    ok.

plain_password_required(_Host) ->
    false.

store_type(_Host) ->
    plain.

use_cache(_Host) ->
    false.

get_password(User, Server) ->
    {nocache, mod_asip:password(User, Server)}.

user_exists(User, Server) ->
    {nocache, mod_asip:password(User, Server) /= error}.

check_password(User, _AuthzId, Server, Password) ->
    {nocache, mod_asip:password(User, Server) == {ok, Password}}.

try_register(_User, _Server, _Password) ->
    {nocache, {error, not_allowed}}.

set_password(_User, _Server, _Password) ->
    {nocache, {error, not_allowed}}.

remove_user(_User, _Server) ->
    {error, not_allowed}.

get_users(Server, _Opts) ->
    maps:keys(mod_asip:accounts(Server)).

count_users(Server, _Opts) ->
    maps:size(mod_asip:accounts(Server)).
