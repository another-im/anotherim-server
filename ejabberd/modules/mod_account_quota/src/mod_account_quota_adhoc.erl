%%% mod_account_quota_adhoc: account_quota_set for another program of the
%%% deployment, as an ad-hoc command (XEP-0050). One sign-on's connector gives
%%% an account the limits its provider says (docs/sso.md).
%%%
%%% The command's name is the one mod_adhoc_api, ejabberd's own, gives it. That
%%% module is not used for it: it lists its commands' node to everybody and
%%% shows the form to who may not run it. Here whoever the option
%%% `provider_access` does not name, a user, an administrator, another server,
%%% gets the answer of a server without this command, and no list has it.
%%% Whom it names is a component: a bare domain. A name that is a component's
%%% is spoken for by its secret on its own listener.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_account_quota_adhoc).

-export([adhoc_local_commands/4]).

-include_lib("xmpp/include/xmpp.hrl").
-include("logger.hrl").

-define(NODE, <<"api-commands/account_quota_set">>).
-define(FIELDS, [<<"user">>, <<"what">>, <<"limit">>, <<"confirm">>]).

adhoc_local_commands(Acc, From, #jid{lserver = S}, #adhoc_command{node = ?NODE} = Request) ->
    case may(From, S) of
	true -> command(S, Request);
	false -> Acc
    end;
adhoc_local_commands(Acc, _From, _To, _Request) ->
    Acc.

may(#jid{luser = <<>>, lresource = <<>>} = From, S) ->
    acl:match_rule(S, gen_mod:get_module_opt(S, mod_account_quota, provider_access), From) == allow;
may(_, _) ->
    false.

command(_S, #adhoc_command{action = cancel} = Request) ->
    xmpp_util:make_adhoc_response(Request, #adhoc_command{status = canceled});
command(_S, #adhoc_command{xdata = undefined} = Request) ->
    Form = #xdata{type = form, fields = [#xdata_field{var = V, type = 'text-single'} || V <- ?FIELDS]},
    xmpp_util:make_adhoc_response(Request, #adhoc_command{status = executing, xdata = Form});
command(S, #adhoc_command{xdata = X} = Request) ->
    case [xmpp_util:get_xdata_values(V, X) || V <- ?FIELDS] of
	[[User], [What], [Limit], [Confirm]] ->
	    case mod_account_quota_admin:set(User, S, What, Limit, Confirm) of
		{error, Kind, _, Text} ->
		    {error, refused(Kind, Text)};
		_ ->
		    ?INFO_MSG("~ts@~ts: ~ts is ~ts, by the provider", [User, S, What, Limit]),
		    xmpp_util:make_adhoc_response(Request, #adhoc_command{status = completed})
	    end;
	_ ->
	    {error, xmpp:err_bad_request()}
    end.

refused(conflict, Text) -> xmpp:err_conflict(Text, <<"en">>);
refused(not_exists, Text) -> xmpp:err_item_not_found(Text, <<"en">>);
refused(db_failure, Text) -> xmpp:err_internal_server_error(Text, <<"en">>);
refused(_, Text) -> xmpp:err_bad_request(Text, <<"en">>).
