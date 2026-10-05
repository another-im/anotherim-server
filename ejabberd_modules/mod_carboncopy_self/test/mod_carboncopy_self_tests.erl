%% eunit for the fork's one rule: where a message stands in terms of the
%% sender's own account (self_target/2). The copies themselves need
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
