%%% mod_carboncopy_self: two messages ejabberd's mod_carboncopy (XEP-0280)
%%% should not copy to the account's other sessions.
%%%
%%% A plugin for the release's own mod_carboncopy, which keeps doing the
%%% protocol. mod_carboncopy makes no carbon of a message that carries
%%% <private xmlns='urn:xmpp:carbons:2'/>; this module puts that marker on
%%% two kinds of message before mod_carboncopy sees them (its hooks run at
%%% 89, ours at 80) and takes it off again afterwards, so neither the
%%% recipient nor the archive ever sees it:
%%%
%%%   user_send_packet     a message the account sends to its own bare JID
%%%                        (a note to self). The router delivers it to the
%%%                        account's sessions anyway, so a <sent/> carbon
%%%                        gave each of them the same stanza twice; Dino
%%%                        showed both, and under OMEMO the second one it
%%%                        could no longer decrypt (2026-09-28).
%%%   user_receive_packet  a message from the account's own server domain,
%%%                        an announcement: announce/online sends one to
%%%                        every session, so <received/> carbons gave N
%%%                        sessions N copies each, and a hibernated session
%%%                        pushed every one (2026-10-05). A component's
%%%                        domain, a gateway's, keeps its carbons.
%%%
%%% The marker is taken off at user_send_packet and user_receive_packet 95,
%%% after mod_carboncopy, and at store_mam_message, which mod_mam runs at 88
%%% in between. A note to self thus reaches the account's sessions without
%%% it, and a session below the top priority, which the router skips, still
%%% gets its <received/> carbon from the ones that did receive it.
%%%
%%% Not done, unlike the fork of mod_carboncopy this module replaced: a
%%% message to one of the account's own full JIDs still gets its <sent/>
%%% carbon to that resource too, which therefore holds it twice. The marker
%%% can only switch all carbons of a message off; our apps drop the second
%%% copy by its id.
-module(mod_carboncopy_self).
-behaviour(gen_mod).

-export([start/2, stop/1, reload/3, depends/2, mod_options/1, mod_doc/0]).
-export([user_send_packet/1, user_receive_packet/1, unmark/1, store_mam_message/8]).

-include_lib("xmpp/include/xmpp.hrl").

-ifdef(TEST).
-compile([export_all, nowarn_export_all]).
-endif.

start(_Host, _Opts) ->
    {ok, [{hook, user_send_packet, user_send_packet, 80},       % before mod_carboncopy's 89
	  {hook, user_receive_packet, user_receive_packet, 80},
	  {hook, user_send_packet, unmark, 95},                  % after it
	  {hook, user_receive_packet, unmark, 95},
	  {hook, store_mam_message, store_mam_message, 50}]}.    % before mod_mam stores, at 100

stop(_Host) ->
    ok.

reload(_Host, _NewOpts, _OldOpts) ->
    ok.

depends(_Host, _Opts) ->
    [{mod_carboncopy, hard}].

mod_options(_Host) ->
    [].

mod_doc() ->
    #{desc => ["No carbon copy of a message the account sends to its own bare JID, "
	       "nor of one from its own server's domain (an announcement); a plugin "
	       "for mod_carboncopy (ejabberd_modules/mod_carboncopy_self)."]}.

%%--------------------------------------------------------------------
%% The hooks
%%--------------------------------------------------------------------
user_send_packet({#message{from = From, to = To} = Msg, State}) ->
    {mark_if(note_to_self(From, To), Msg), State};
user_send_packet(Acc) ->
    Acc.

user_receive_packet({#message{from = From} = Msg, #{jid := JID} = State}) ->
    {mark_if(from_own_server(JID, From), Msg), State};
user_receive_packet(Acc) ->
    Acc.

unmark({#message{} = Msg, State}) ->
    {strip(Msg), State};
unmark(Acc) ->
    Acc.

store_mam_message(#message{} = Msg, _U, _S, _Peer, _Nick, _Type, _Dir, _InMucMam) ->
    strip(Msg);
store_mam_message(Acc, _U, _S, _Peer, _Nick, _Type, _Dir, _InMucMam) ->
    Acc.

%%--------------------------------------------------------------------
%% The rules
%%--------------------------------------------------------------------
%% A message to the sender's own bare JID. JIDs compare prepped, as the
%% router does.
note_to_self(#jid{luser = U, lserver = S}, #jid{luser = U, lserver = S, lresource = <<>>}) ->
    true;
note_to_self(_From, _To) ->
    false.

%% A message from the account's own server domain (no local part, any
%% resource): an announcement. Another domain, a component's, is not.
from_own_server(#jid{lserver = S}, #jid{luser = <<>>, lserver = S}) ->
    true;
from_own_server(_JID, _From) ->
    false.

%% The marker, and a note in the message's meta that it is ours: a
%% <private/> the client put there itself stays.
mark_if(true, Msg) ->
    case xmpp:has_subtag(Msg, #carbons_private{}) of
	true -> Msg;
	false -> xmpp:put_meta(xmpp:append_subtags(Msg, [#carbons_private{}]), carboncopy_self, true)
    end;
mark_if(false, Msg) ->
    Msg.

strip(#message{meta = #{carboncopy_self := true}} = Msg) ->
    xmpp:del_meta(xmpp:remove_subtag(Msg, #carbons_private{}), carboncopy_self);
strip(Msg) ->
    Msg.
