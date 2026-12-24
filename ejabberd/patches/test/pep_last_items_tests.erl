%%% A contact's last PEP items (XEP-0163 section 4.3.4) for a local user
%%% coming online: upstream's c1119a136, in the image's pinned master and in
%%% ../ejabberd-pubsub-pep-last-items.patch (issue #7). The user's probe
%%% reaches the contact's session before the user's presence, which tells it
%%% the user's caps; the last items went with the probe and those the session
%%% took up before the presence were dropped. Here the test process is the
%%% contact's session: it runs that session's hooks on the probe, the
%%% presence and its own mailbox in the order given, so the race has no
%%% chance in it.
%%%  - the item is delivered once, whether the session handles its mailbox
%%%    between the probe and the presence or after both;
%%%  - the same presence again delivers nothing more;
%%%  - nothing goes to a resource that did not ask for the node (+notify),
%%%    nor to one without a subscription to the contact's presence.
-module(pep_last_items_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("mod_roster.hrl").

-define(HOST, <<"example.com">>).
-define(NODE, <<"urn:xmpp:avatar:metadata">>).
-define(DORA, jid:make(<<"dora">>, ?HOST, <<"desk">>)).

last_items_test_() ->
    {setup, fun setup/0, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{"the item is not lost when the probe is handled first", fun probe_first/0},
	      {"nor sent twice when the presence is there already", fun presence_queued/0},
	      {"a second presence with the same caps sends nothing", fun presence_again/0},
	      {"a resource without +notify gets nothing", fun not_asked/0},
	      {"a user without a subscription gets nothing", fun not_subscribed/0}]
     end}.

setup() ->
    Dir = test_runner:start_ejabberd(?MODULE),
    [caps_known(Ver, Features) || {Ver, Features} <- [{<<"asks">>, [<<?NODE/binary, "+notify">>]},
						      {<<"asks-not">>, [?NODE]}]],
    [subscription(User, Sub) || {User, Sub} <- [{<<"eli">>, both}, {<<"mal">>, to}]],
    {result, _} = mod_pubsub:publish_item({<<"dora">>, ?HOST, <<>>}, ?HOST, ?NODE, ?DORA, <<"a1">>,
					  [#xmlel{name = <<"metadata">>, attrs = [{<<"xmlns">>, ?NODE}]}]),
    Dir.

%% As after the server's disco#info of a client with these (legacy) caps.
caps_known(Ver, Features) ->
    ok = (gen_mod:db_mod(?HOST, mod_caps)):caps_write(?HOST, {<<"https://client.example">>, <<"legacy-", Ver/binary>>}, Features).

subscription(User, Sub) ->
    LJID = {User, ?HOST, <<>>},
    US = {<<"dora">>, ?HOST},
    {atomic, _} = mod_roster:set_roster(#roster{usj = {<<"dora">>, ?HOST, LJID}, us = US, jid = LJID,
						subscription = Sub}).

probe_first() ->
    ?assertEqual([<<"a1">>], online(<<"eli">>, <<"asks">>, [probe, mailbox, presence, mailbox])).

presence_queued() ->
    ?assertEqual([<<"a1">>], online(<<"eli">>, <<"asks">>, [probe, presence, mailbox])).

presence_again() ->
    ?assertEqual([<<"a1">>], online(<<"eli">>, <<"asks">>, [probe, presence, mailbox, presence, mailbox])).

not_asked() ->
    ?assertEqual([], online(<<"eli">>, <<"asks-not">>, [probe, mailbox, presence, mailbox])).

not_subscribed() ->
    ?assertEqual([], online(<<"mal">>, <<"asks">>, [presence, mailbox])).

%% The items User's new resource is sent as dora's session goes through Steps.
online(User, Ver, Steps) ->
    Me = jid:make(User, ?HOST, <<"phone">>),
    Dora = ?DORA,
    SIDs = [begin
		SID = ejabberd_sm:make_sid(),
		ok = ejabberd_sm:open_session(SID, U, ?HOST, R, 0, []),
		{SID, U, R}
	    end || #jid{luser = U, lresource = R} <- [Dora, Me]],
    Presence = #presence{from = Me, to = jid:remove_resource(Dora),
			 sub_els = [#caps{node = <<"https://client.example">>, version = Ver}]},
    State = #{jid => Dora, lserver => ?HOST, user => <<"dora">>, server => ?HOST,
	      resource => <<"desk">>, pres_last => #presence{from = Dora}},
    lists:foldl(fun(probe, S) ->
			ejabberd_hooks:run(presence_probe_hook, ?HOST, [Me, jid:remove_resource(Dora), self()]),
			S;
		   (presence, S) ->
			ejabberd_hooks:run_fold(c2s_presence_in, ?HOST, S, [Presence]);
		   (mailbox, S) ->
			mailbox(S)
		end, State, Steps),
    Sent = delivered(Me),
    [ejabberd_sm:close_session(SID, U, ?HOST, R) || {SID, U, R} <- SIDs],
    Sent.

%% dora's session takes up what waits in its mailbox.
mailbox(State) ->
    receive
	Info when element(1, Info) == pep_message ->
	    mailbox(ejabberd_hooks:run_fold(c2s_handle_info, ?HOST, State, [Info]))
    after 0 -> State
    end.

delivered(#jid{luser = User} = Me) ->
    receive
	{route, #message{to = #jid{luser = User}, from = From} = Msg} ->
	    ?assertEqual(jid:make(<<"dora">>, ?HOST), From),
	    #ps_event{items = #ps_items{node = ?NODE, items = Items}} = xmpp:get_subtag(Msg, #ps_event{}),
	    [Id || #ps_item{id = Id} <- Items] ++ delivered(Me)
    after 0 -> []
    end.
