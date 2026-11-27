%%% ../ejabberd-blocking-error.patch and ../ejabberd-blocked-not-archived.patch
%%% in an ejabberd started in this node, with mod_privacy, mod_blocking and
%%% mod_mam (default: always):
%%%  - mod_blocking:is_blocked/2 finds a JID in the user's blocklist (the
%%%    blocking items of the default privacy list) as XEP-0191 section 6
%%%    matches: full JID, bare JID, domain/resource, domain; not a JID
%%%    blocked nowhere, nor one denied by a list item that blocks only
%%%    messages (no blocking item), nor anything without a default list or
%%%    when the list cannot be read (mod_privacy's {error, _}: its SQL
%%%    table gone);
%%%  - mod_mam's user_send_packet archives a chat message to a JID that is
%%%    not blocked and leaves one to a blocked JID alone (ejabberd_c2s
%%%    bounces it after the hook), and a state that is no c2s session's
%%%    (mod_admin_extra's, mod_privilege's #{jid => JID}) is not checked.
%%% The <blocked/> in ejabberd_c2s's error and mod_carboncopy's copy are
%%% checked live by tests/module-deb.sh (xmpp-client.py blocked).
-module(blocking_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("mod_privacy.hrl").

-define(HOST, <<"example.com">>).

blocking_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{"is_blocked matches the blocklist as XEP-0191 does", fun is_blocked/0},
	      {"a message-only deny item is no blocking item", fun message_only/0},
	      {"no default list, nothing blocked", fun no_list/0},
	      {"a message to a blocked JID is not archived", fun not_archived/0},
	      {"a state that is no c2s session's is not checked", fun other_state/0},
	      {"a list that cannot be read blocks nothing", fun db_failure/0}]
     end}.

block(User, LJIDs) ->
    Items = [#listitem{type = jid, value = LJID, action = deny, order = 0, match_all = true}
	     || LJID <- LJIDs],
    ok = mod_privacy:set_list(User, ?HOST, <<"Blocked contacts">>, Items),
    ok = mod_privacy:set_default_list(User, ?HOST, <<"Blocked contacts">>).

me(User) -> jid:make(User, ?HOST, <<"phone">>).

is_blocked() ->
    block(<<"ann">>, [{<<"eve">>, <<"evil.example">>, <<>>},
		      {<<"mal">>, <<"example.net">>, <<"laptop">>},
		      {<<>>, <<"spam.example">>, <<>>},
		      {<<>>, <<"example.org">>, <<"bot">>}]),
    Me = me(<<"ann">>),
    Is = fun(J) -> mod_blocking:is_blocked(Me, jid:decode(J)) end,
    ?assert(Is(<<"eve@evil.example">>)),
    ?assert(Is(<<"eve@evil.example/any">>)),
    ?assert(Is(<<"mal@example.net/laptop">>)),
    ?assertNot(Is(<<"mal@example.net">>)),
    ?assertNot(Is(<<"mal@example.net/phone">>)),
    ?assert(Is(<<"spam.example">>)),
    ?assert(Is(<<"anyone@spam.example/res">>)),
    ?assert(Is(<<"x@example.org/bot">>)),
    ?assertNot(Is(<<"x@example.org/human">>)),
    ?assertNot(Is(<<"bob@example.com">>)).

message_only() ->
    Item = #listitem{type = jid, value = {<<"eve">>, <<"evil.example">>, <<>>}, action = deny,
		     order = 0, match_message = true},
    ok = mod_privacy:set_list(<<"cat">>, ?HOST, <<"quiet">>, [Item]),
    ok = mod_privacy:set_default_list(<<"cat">>, ?HOST, <<"quiet">>),
    ?assertNot(mod_blocking:is_blocked(me(<<"cat">>), jid:decode(<<"eve@evil.example">>))).

no_list() ->
    ?assertNot(mod_blocking:is_blocked(me(<<"dan">>), jid:decode(<<"eve@evil.example">>))).

send(User, To, State) ->
    Msg = #message{id = p1_rand:get_string(), type = chat, from = me(User),
		   to = jid:decode(To), body = xmpp:mk_text(<<"hi">>)},
    {Out, _} = mod_mam:user_send_packet({Msg, State}),
    xmpp:get_meta(Out, mam_archived, false).

c2s(User) -> #{jid => me(User), lserver => ?HOST, user => User, server => ?HOST}.

not_archived() ->
    block(<<"fay">>, [{<<"eve">>, <<"evil.example">>, <<>>}]),
    ?assert(send(<<"fay">>, <<"bob@example.com">>, c2s(<<"fay">>))),
    ?assertNot(send(<<"fay">>, <<"eve@evil.example">>, c2s(<<"fay">>))),
    ?assertNot(send(<<"fay">>, <<"eve@evil.example/phone">>, c2s(<<"fay">>))).

other_state() ->
    block(<<"gil">>, [{<<"eve">>, <<"evil.example">>, <<>>}]),
    ?assert(send(<<"gil">>, <<"eve@evil.example">>, #{jid => me(<<"gil">>)})).

db_failure() ->
    Sql = <<"sql.example">>,
    Me = jid:make(<<"hal">>, Sql, <<"phone">>),
    Eve = jid:decode(<<"eve@evil.example">>),
    ?assertNot(mod_blocking:is_blocked(Me, Eve)),
    {updated, _} = ejabberd_sql:sql_query(Sql, [<<"drop table privacy_default_list">>]),
    ?assertMatch({error, _}, mod_privacy:get_user_list(<<"hal">>, Sql, default)),
    ?assertNot(mod_blocking:is_blocked(Me, Eve)).
