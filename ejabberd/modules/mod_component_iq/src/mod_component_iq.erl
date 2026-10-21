%%% mod_component_iq: a component's own iqs reach the services of the
%%% domain while mod_privilege runs.
%%%
%%% ejabberd 26.09's mod_privilege looks at every iq a component sends to
%%% a bare JID (component_send_packet, priority 50) for a XEP-0356
%%% <privileged_iq/>, and drops the iq whenever the JID's server has no
%%% privileges recorded, before it tells a wrapped iq from a plain one:
%%% so an iq the Telegram gateway sends to pubsub.<domain> (the sticker
%%% catalogue) or upload.<domain> (a slot for a sticker) is dropped, with
%%% "IQ not forwarded: Component seems disconnected" at info and no
%%% answer, while one to the domain itself goes through
%%% (processone/ejabberd#4472, open). This module runs first (priority
%%% 40) and lets an iq that wraps no <privileged_iq/> go as it is, which
%%% is what mod_privilege means to do with it; a wrapped one, an error, an
%%% iq to a full JID and any other stanza are left to mod_privilege.
%%%
%%% The hook is global, as mod_privilege's is: added by the first host
%%% that starts the module, deleted by the last that stops it.
-module(mod_component_iq).
-behaviour(gen_mod).

-export([start/2, stop/1, reload/3, depends/2, mod_options/1, mod_doc/0]).
-export([component_send_packet/1]).

-include_lib("xmpp/include/xmpp.hrl").

-define(NS_PRIVILEGE_IQ, <<"urn:xmpp:privilege:2">>).
-define(PRIORITY, 40).

start(_Host, _Opts) ->
    ejabberd_hooks:add(component_send_packet, ?MODULE, component_send_packet, ?PRIORITY).

stop(Host) ->
    case gen_mod:is_loaded_elsewhere(Host, ?MODULE) of
	true -> ok;
	false -> ejabberd_hooks:delete(component_send_packet, ?MODULE, component_send_packet, ?PRIORITY)
    end.

reload(_Host, _NewOpts, _OldOpts) ->
    ok.

depends(_Host, _Opts) ->
    [].

mod_options(_Host) ->
    [].

mod_doc() ->
    #{desc => ["A component's iqs to the domain's services (pubsub, upload) are not "
	       "dropped by mod_privilege (processone/ejabberd#4472; "
	       "ejabberd/modules/mod_component_iq)."]}.

-spec component_send_packet({stanza(), term()}) -> {stanza(), term()} | {stop, {stanza(), term()}}.
component_send_packet({#iq{type = Type, to = #jid{lresource = <<"">>}} = IQ, _State} = Acc)
  when Type /= error ->
    case lists:any(fun(El) -> xmpp:get_ns(El) == ?NS_PRIVILEGE_IQ end, xmpp:get_els(IQ)) of
	true -> Acc;
	false -> {stop, Acc}
    end;
component_send_packet(Acc) ->
    Acc.
