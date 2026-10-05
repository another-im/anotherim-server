%% eunit for the fork's rules: where a message stands in terms of the
%% sender's own account (self_target/2), and whether a received one is from
%% the account's own server (from_own_server/2). The copies themselves need
%% ejabberd_sm and a running node, which is the rig's (test-xmpp-rig.sh,
%% and Tacky's message-int-self-message-arrives-once in
%% another-tacky/tests/taco_integration/test_message.tcl).

-module(mod_carboncopy_self_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

%% jid:make/3 (stringprep) rather than jid:decode/1, whose NIF wants the
%% xmpp application started.
j({U, S, R}) -> jid:make(U, S, R).

self_target_test() ->
    Ann = j({<<"ann">>, <<"example.com">>, <<"laptop">>}),
    ?assertEqual(bare, mod_carboncopy_self:self_target(Ann, j({<<"ann">>, <<"example.com">>, <<>>}))),
    ?assertEqual({full, <<"phone">>},
                 mod_carboncopy_self:self_target(Ann, j({<<"ann">>, <<"example.com">>, <<"phone">>}))),
    %% Its own full JID too: the router delivers it there, and the sender is
    %% never a <sent/> target anyway.
    ?assertEqual({full, <<"laptop">>},
                 mod_carboncopy_self:self_target(Ann, j({<<"ann">>, <<"example.com">>, <<"laptop">>}))),
    ?assertEqual(none, mod_carboncopy_self:self_target(Ann, j({<<"bob">>, <<"example.com">>, <<>>}))),
    ?assertEqual(none, mod_carboncopy_self:self_target(Ann, j({<<"bob">>, <<"example.com">>, <<"phone">>}))),
    %% Same local part on another domain is somebody else.
    ?assertEqual(none, mod_carboncopy_self:self_target(Ann, j({<<"ann">>, <<"other.example">>, <<>>}))),
    %% Case: JIDs are compared prepped (luser/lserver), as the router does.
    ?assertEqual(bare, mod_carboncopy_self:self_target(Ann, j({<<"Ann">>, <<"Example.COM">>, <<>>}))).

from_own_server_test() ->
    Ann = j({<<"ann">>, <<"example.com">>, <<"phone">>}),
    %% The server itself, as mod_announce sends: bare domain, or with a resource.
    ?assert(mod_carboncopy_self:from_own_server(Ann, j({<<>>, <<"example.com">>, <<>>}))),
    ?assert(mod_carboncopy_self:from_own_server(Ann, j({<<>>, <<"Example.COM">>, <<"announce">>}))),
    %% A contact on the same server, and a gateway's own domain: carbons as before.
    ?assertNot(mod_carboncopy_self:from_own_server(Ann, j({<<"bob">>, <<"example.com">>, <<>>}))),
    ?assertNot(mod_carboncopy_self:from_own_server(Ann, j({<<>>, <<"telegram.example.com">>, <<>>}))),
    ?assertNot(mod_carboncopy_self:from_own_server(Ann, j({<<>>, <<"other.example">>, <<>>}))),
    %% No from at all (the router fills it in; never seen here): carbons as before.
    ?assertNot(mod_carboncopy_self:from_own_server(Ann, undefined)).
