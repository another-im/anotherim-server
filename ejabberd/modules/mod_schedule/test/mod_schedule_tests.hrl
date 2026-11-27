%%% mod_schedule's tests, shared by mod_schedule_tests (the Mnesia backend,
%%% the default) and mod_schedule_sql_tests (db_type sql, SQLite), each on an
%%% ejabberd started in this node with its own configuration (carbons, MAM on
%%% SQLite, blocking, offline storage, MUC): the requests as a client's iq
%%% reaches the module, the release as the vhost's process makes it, every
%%% session of the test being this process (what is routed to ann or bob
%%% arrives here as {route, Pkt}). The st_* helpers read and change the
%%% backend's store directly.
-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("../src/mod_schedule_mnesia.hrl").

-define(HOST, <<"example.com">>).
-define(ANN, <<"ann@example.com">>).
-define(PHONE, <<"ann@example.com/phone">>).
-define(LAPTOP, <<"ann@example.com/laptop">>).
-define(BOB, <<"bob@example.com">>).
-define(BOB_HOME, <<"bob@example.com/home">>).
-define(CAROL, <<"carol@example.com">>).
-define(GUEST, <<"guest-0123456789abcdef">>).
-define(NS, <<"urn:tacky:schedule:0">>).		% libtacky 1.2.x's, most tests'
-define(NS_NEW, <<"https://ns.another.im/schedule/0">>).
-define(LANG, <<"en">>).

%%--------------------------------------------------------------------
%% Building stanzas
%%--------------------------------------------------------------------
j(S) -> jid:decode(S).

el(Name, NS, Attrs, Children) ->
    #xmlel{name = Name, attrs = [{<<"xmlns">>, NS} | Attrs], children = Children}.

sel(Name, Attrs, Children) -> el(Name, ?NS, Attrs, Children).

uid() -> <<"m-", (integer_to_binary(erlang:unique_integer([positive])))/binary>>.

origin(Id) -> el(<<"origin-id">>, ?NS_SID_0, [{<<"id">>, Id}], []).
body(Text) -> #xmlel{name = <<"body">>, children = [{xmlcdata, Text}]}.
silent() -> el(<<"silent">>, <<"urn:tacky:silent:0">>, [], []).

%% A chat message to To with Body (none for <<>>) and Extra children.
message(To, Body) -> message(To, Body, []).
message(To, Body, Extra) ->
    Id = uid(),
    el(<<"message">>, ?NS_CLIENT, [{<<"to">>, To}, {<<"type">>, <<"chat">>}, {<<"id">>, Id}],
       [origin(Id)] ++ [body(Body) || Body /= <<>>] ++ Extra).

forwarded(Msgs) -> el(<<"forwarded">>, ?NS_FORWARD, [], Msgs).

now_us() -> erlang:system_time(microsecond).

at(Seconds) -> xmpp_util:encode_timestamp(misc:usec_to_now(now_us() + Seconds * 1000000)).

schedule(Secs, Msg) ->
    sel(<<"schedule">>, [{<<"at">>, at(Secs)}], [forwarded([Msg])]).

%% A request, and the process done with what it was told (a submit or a
%% change has it look again), so that a test changing the table after it
%% does not race it.
ask(Type, El) -> ask(?PHONE, Type, El).
ask(From, Type, El) ->
    R = mod_schedule:process_iq(#iq{type = Type, id = <<"q">>, from = j(From), to = j(?HOST),
				    lang = ?LANG, sub_els = [El]}),
    settle(),
    R.

settle() ->
    sys:get_state(mod_schedule:proc(?HOST)),
    ok.

submit(To, Secs, Body) -> submit(To, Secs, Body, []).
submit(To, Secs, Body, Extra) -> ask(set, schedule(Secs, message(To, Body, Extra))).

id_of(#iq{type = result, sub_els = [#xmlel{name = <<"scheduled">>} = El]}) ->
    fxml:get_tag_attr_s(<<"id">>, El).

%% {Condition, [the app-specific condition's name]} of an error answer.
err(#iq{type = error} = IQ) ->
    #stanza_error{reason = Reason, sub_els = Els} = xmpp:get_error(IQ),
    {Reason, [N || #xmlel{name = N} <- Els]}.

list() -> list(sel(<<"list">>, [], [])).
list(With) when is_binary(With) -> list(sel(<<"list">>, [{<<"with">>, With}], []));
list(El) ->
    #iq{type = result, sub_els = [#xmlel{name = <<"list">>, children = Items}]} = ask(get, El),
    Items.

attr(Name, El) -> fxml:get_tag_attr_s(Name, El).

%% The body of the item's forwarded message.
item_body(#xmlel{} = Item) ->
    [#xmlel{children = [Msg]}] = Item#xmlel.children,
    fxml:get_path_s(Msg, [{elem, <<"body">>}, cdata]).

%%--------------------------------------------------------------------
%% Sessions, and what reaches them
%%--------------------------------------------------------------------
session(Full) -> session(Full, false).
session(Full, Carbons) ->
    #jid{luser = U, lserver = S, lresource = R} = j(Full),
    ejabberd_sm:open_session({erlang:timestamp(), self()}, U, S, R, 0, []),
    Carbons andalso ejabberd_sm:set_user_info(U, S, R, carboncopy, ?NS_CARBONS_2).

collect() -> collect(400).
collect(Ms) ->
    receive
	{route, #message{} = M} -> [M | collect(Ms)];
	{route, _} -> collect(Ms)
    after Ms -> []
    end.

%% The <changed/> headlines among Msgs, as {to, what, with, id, reason}.
headlines(Msgs) ->
    [{jid:encode(To), attr(<<"what">>, C), attr(<<"with">>, C), attr(<<"id">>, C), attr(<<"reason">>, C)}
     || #message{type = headline, from = #jid{luser = <<>>, lserver = ?HOST}, to = To, sub_els = Els} <- Msgs,
	#xmlel{name = <<"changed">>} = C <- Els, attr(<<"xmlns">>, C) == ?NS].

whats(Msgs, To) -> [W || {T, W, _, _, _} <- headlines(Msgs), T == To].

%% The messages that reached bob's session.
to_bob(Msgs) ->
    [M || #message{type = T, to = #jid{luser = <<"bob">>}} = M <- Msgs, T /= headline, T /= error].

%% The sent carbons ann's resources got: {resource, inner message}.
carbons(Msgs) ->
    [{R, Inner} || #message{to = #jid{luser = <<"ann">>, lresource = R}, sub_els = Els} <- Msgs,
		   #carbons_sent{forwarded = #forwarded{sub_els = [Inner]}} <- [decode_carbon(E) || E <- Els]].

decode_carbon(#carbons_sent{} = C) -> C;
decode_carbon(#xmlel{} = E) ->
    try xmpp:decode(E) of
	#carbons_sent{forwarded = #forwarded{sub_els = [I]}} = C ->
	    C#carbons_sent{forwarded = #forwarded{sub_els = [xmpp:decode(I)]}};
	_ -> none
    catch _:_ -> none
    end;
decode_carbon(_) -> none.

sql(Query) -> ejabberd_sql:sql_query(?HOST, [Query]).

%%--------------------------------------------------------------------
%% The store, read and changed under the module
%%--------------------------------------------------------------------
-ifdef(SCHEDULE_SQL).
st_clear() ->
    {updated, _} = sql(<<"delete from schedule">>),
    ok.

%% [[Id, Status]] of every item.
st_rows() ->
    {selected, _, Rows} = sql(<<"select id, status from schedule">>),
    Rows.

%% Fields: at, released (microseconds), status, xml.
st_set(Id, Fields) ->
    Sets = [case K of
		at -> <<"at_us=", (integer_to_binary(V))/binary>>;
		released -> <<"released_us=", (integer_to_binary(V))/binary>>;
		status -> <<"status='", (atom_to_binary(V))/binary, "'">>;
		xml -> <<"xml='", V/binary, "'">>
	    end || {K, V} <- maps:to_list(Fields)],
    {updated, 1} = sql(<<"update schedule set ", (iolist_to_binary(lists:join(<<", ">>, Sets)))/binary,
			 " where id='", Id/binary, "'">>),
    ok.

st_status(Id) ->
    {selected, _, [[S, R]]} = sql(<<"select status, fail_reason from schedule where id='", Id/binary, "'">>),
    {S, R}.

st_msgid(Id) ->
    {selected, _, [[M]]} = sql(<<"select msgid from schedule where id='", Id/binary, "'">>),
    M.

st_delete(Id) ->
    sql(<<"delete from schedule where id='", Id/binary, "'">>).
-else.
st_clear() ->
    {atomic, ok} = mnesia:clear_table(schedule),
    ok.

st_all() ->
    mnesia:dirty_match_object(#schedule{_ = '_'}).

st_get(Id) ->
    [R] = [R || #schedule{key = {_, _, I}} = R <- st_all(), I == Id],
    R.

st_rows() ->
    [[Id, atom_to_binary(S)] || #schedule{key = {_, _, Id}, status = S} <- st_all()].

st_set(Id, Fields) ->
    R = st_get(Id),
    ok = mnesia:dirty_write(
	   R#schedule{at = maps:get(at, Fields, R#schedule.at),
		      released = maps:get(released, Fields, R#schedule.released),
		      status = maps:get(status, Fields, R#schedule.status),
		      xml = maps:get(xml, Fields, R#schedule.xml)}).

st_status(Id) ->
    #schedule{status = S, reason = R} = st_get(Id),
    {atom_to_binary(S), R}.

st_msgid(Id) ->
    (st_get(Id))#schedule.msgid.

st_delete(Id) ->
    mnesia:dirty_delete(schedule, (st_get(Id))#schedule.key).
-endif.

rows() ->
    lists:sort(st_rows()).

%%--------------------------------------------------------------------
%% The suite
%%--------------------------------------------------------------------
ejabberd_test_() ->
    {setup, fun start_ejabberd/0, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 30, {Name, fun() -> fresh(), F() end}}
	      || {Name, F} <- [{"the module's options", fun options/0},
			       {"disco: the feature and the limits", fun disco/0},
			       {"both namespaces, each answered in its own", fun namespaces/0},
			       {"submit and list", fun submit_and_list/0},
			       {"a release: bare JID, carbons, archive", fun release/0},
			       {"a silent message keeps its marker", fun silent_release/0},
			       {"replace", fun replace/0},
			       {"cancel and send now", fun cancel_and_release/0},
			       {"the limits", fun limits/0},
			       {"what a submit refuses", fun bad_requests/0},
			       {"who may ask, and what", fun requests/0},
			       {"a guest: refused, and its item never sent", fun guests/0},
			       {"rooms: MUC/Sub subscribers only", fun rooms/0},
			       {"an error after the release: failed", fun failure/0},
			       {"errors that are not the chat's", fun other_errors/0},
			       {"a blocked recipient: failed", fun blocked/0},
			       {"due while stopped: released at start", fun restart/0},
			       {"the timer", fun timer/0},
			       {"released items are forgotten", fun sweep/0},
			       {"an account removed", fun remove_user/0},
			       {"the store failing, a stored stanza unreadable", fun store_failures/0},
			       {"no SQLite or PostgreSQL: nothing", fun no_sql/0},
			       {"releases at start wait for ejabberd", fun startup/0},
			       {"claims: once, and again when stale", fun claims/0},
			       {"the process", fun process/0}]]
     end}.

start_ejabberd() ->
    Dir = test_runner:start_ejabberd(?MODULE),
    [ejabberd_auth:try_register(U, ?HOST, <<"secret">>) || U <- [<<"ann">>, <<"bob">>, <<"carol">>]],
    Dir.

%% Each test from no sessions, an empty schedule and archive, and nothing
%% in the mailbox.
fresh() ->
    [ejabberd_sm:close_session(ejabberd_sm:get_session_sid(U, ?HOST, R), U, ?HOST, R)
     || U <- [<<"ann">>, <<"bob">>], R <- ejabberd_sm:get_user_resources(U, ?HOST)],
    st_clear(),
    {updated, _} = sql(<<"delete from archive">>),
    collect(0).

%%--------------------------------------------------------------------
%% The tests
%%--------------------------------------------------------------------
options() ->
    ?assertMatch(#{desc := _, opts := [_, _, _, _, _, _, _]}, mod_schedule:mod_doc()),
    ?assertEqual([{access, accounts}, {max_horizon, 31536000}, {max_per_chat, 100}, {max_total, 500},
		  {max_bytes, 262144}, {pass_through, []}, {db_type, mnesia}], mod_schedule:mod_options(?HOST)),
    [?assert(is_function(mod_schedule:mod_opt_type(O)))
     || O <- [access, max_horizon, max_per_chat, max_total, max_bytes, pass_through, db_type]],
    %% the access rule: accounts where defined, else local
    ?assertEqual(accounts, mod_schedule:access(?HOST)),
    ?assertEqual(local, mod_schedule:access(<<"nosql.example">>)),
    ?assertEqual([{mod_mam, soft}, {mod_carboncopy, soft}, {mod_offline, soft}, {mod_privacy, soft}],
		 mod_schedule:depends(?HOST, [])),
    ?assertEqual(ok, mod_schedule:reload(?HOST, #{}, #{})),
    ?assertEqual(?BACKEND, mod_schedule:mod(?HOST)),
    backend_options(),
    ?assertEqual([<<"telegram.example.com">>], mod_schedule:opt(?HOST, pass_through)).

disco() ->
    IQ = #iq{type = get, id = <<"d">>, from = j(?PHONE), to = j(?HOST), sub_els = [#disco_info{}]},
    #iq{type = result, sub_els = [#disco_info{features = Features, xdata = Forms}]} =
	mod_disco:process_local_iq_info(IQ),
    ?assert(lists:member(?NS, Features)),
    [Form] = [F || #xdata{fields = Fs} = F <- Forms,
		   lists:member(#xdata_field{var = <<"FORM_TYPE">>, type = hidden, values = [?NS]}, Fs)],
    Values = maps:from_list([{V, Vs} || #xdata_field{var = V, values = Vs} <- Form#xdata.fields]),
    ?assertMatch(#{<<"max-horizon">> := [<<"86400">>], <<"max-per-chat">> := [<<"3">>],
		   <<"max-total">> := [<<"5">>], <<"max-bytes">> := [<<"2048">>]}, Values),
    %% mod_disco's own form is still there
    ?assertEqual(3, length(Forms)),
    %% and the same under the new name (2026-11-21)
    ?assert(lists:member(?NS_NEW, Features)),
    [NewForm] = [F || #xdata{fields = Fs} = F <- Forms,
		      lists:member(#xdata_field{var = <<"FORM_TYPE">>, type = hidden, values = [?NS_NEW]}, Fs)],
    NewValues = maps:from_list([{V, Vs} || #xdata_field{var = V, values = Vs} <- NewForm#xdata.fields]),
    ?assertEqual(Values#{<<"FORM_TYPE">> := [?NS_NEW]}, NewValues),
    %% a node, another module's info, an error: left alone
    ?assertEqual({result, [<<"x">>]}, mod_schedule:disco_features({result, [<<"x">>]}, j(?PHONE), j(?HOST), <<"node">>, ?LANG)),
    ?assertEqual({error, e}, mod_schedule:disco_features({error, e}, j(?PHONE), j(?HOST), <<>>, ?LANG)),
    ?assertEqual({result, [?NS_NEW, ?NS]}, mod_schedule:disco_features(empty, j(?PHONE), j(?HOST), <<>>, ?LANG)),
    ?assertEqual([], mod_schedule:disco_info([], ?HOST, mod_muc, <<>>, ?LANG)),
    ?assertEqual([], mod_schedule:disco_info([], ?HOST, mod_disco, <<"node">>, ?LANG)).

%% Since 2026-11-21 https://ns.another.im/schedule/0, and libtacky 1.2.x's
%% urn:tacky:schedule:0 alike: a request is answered in its namespace (the
%% answer, an error's condition, a list's items), a <changed/> headline
%% comes in both, and a silent marker of either name is kept.
namespaces() ->
    session(?PHONE),
    In = fun(NS, El) -> El#xmlel{attrs = lists:keystore(<<"xmlns">>, 1, El#xmlel.attrs, {<<"xmlns">>, NS})} end,
    lists:foreach(
      fun(NS) ->
	      R = ask(set, In(NS, schedule(3600, message(?BOB, <<"in ", NS/binary>>)))),
	      #iq{type = result, sub_els = [#xmlel{name = <<"scheduled">>} = S]} = R,
	      ?assertEqual(NS, attr(<<"xmlns">>, S)),
	      Id = attr(<<"id">>, S),
	      Msgs = collect(),
	      Changed = [C || #message{type = headline, sub_els = Els} <- Msgs,
			      #xmlel{name = <<"changed">>} = C <- Els, attr(<<"id">>, C) == Id],
	      ?assertEqual([?NS_NEW, ?NS], [attr(<<"xmlns">>, C) || C <- Changed]),
	      #iq{type = result, sub_els = [#xmlel{name = <<"list">>} = L]} = ask(get, sel_in(NS, <<"list">>)),
	      ?assertEqual(NS, attr(<<"xmlns">>, L)),
	      ?assert(lists:any(fun(#xmlel{name = <<"item">>} = I) -> attr(<<"id">>, I) == Id end, L#xmlel.children)),
	      %% an error's condition in the request's namespace
	      E = ask(set, In(NS, schedule(10 * 365 * 86400, message(?BOB, <<"far">>)))),
	      #stanza_error{sub_els = [Cond]} = xmpp:get_error(E),
	      ?assertEqual({<<"too-far">>, NS}, {Cond#xmlel.name, attr(<<"xmlns">>, Cond)}),
	      ?assertEqual(ok, cancel_in(NS, Id))
      end, [?NS_NEW, ?NS]),
    %% a silent marker under the new name is one too
    Id2 = id_of(submit(?BOB, 3600, <<"hush">>, [el(<<"silent">>, <<"https://ns.another.im/silent/0">>, [], [])])),
    [Item] = [I || #xmlel{name = <<"item">>} = I <- list(), attr(<<"id">>, I) == Id2],
    ?assertEqual(<<"true">>, attr(<<"silent">>, Item)),
    ?assertEqual(ok, cancel_in(?NS, Id2)).

sel_in(NS, Name) -> el(Name, NS, [], []).

cancel_in(NS, Id) ->
    case ask(set, el(<<"cancel">>, NS, [{<<"id">>, Id}], [])) of
	#iq{type = result} -> ok;
	Other -> Other
    end.

submit_and_list() ->
    session(?PHONE),
    session(?LAPTOP),
    R1 = submit(?BOB, 3600, <<"later">>),
    Id1 = id_of(R1),
    ?assert(byte_size(Id1) > 0 andalso byte_size(Id1) =< 256),
    #iq{sub_els = [Scheduled]} = R1,
    At1 = attr(<<"at">>, Scheduled),
    Id2 = id_of(submit(<<"Bob@Example.com/x">>, 1800, <<"sooner">>, [silent()])),
    Id3 = id_of(submit(?CAROL, 7200, <<"carol">>, [el(<<"no-notify">>, ?NS_HINTS, [], [])])),
    %% every resource is told, each time
    Got = collect(),
    ?assertEqual(6, length(headlines(Got))),
    ?assertEqual(lists:sort([{?ANN, <<"added">>, ?BOB, Id1, <<>>}, {?ANN, <<"added">>, ?BOB, Id2, <<>>},
			     {?ANN, <<"added">>, ?CAROL, Id3, <<>>}]),
		 lists:usort(headlines(Got))),
    %% one chat: with the messages, in at order, from ann's bare JID
    [I2, I1] = list(?BOB),
    ?assertEqual([Id2, Id1], [attr(<<"id">>, I) || I <- [I2, I1]]),
    ?assertEqual(At1, attr(<<"at">>, I1)),
    ?assertEqual({?BOB, <<"chat">>, <<"true">>, <<>>}, {attr(<<"to">>, I2), attr(<<"type">>, I2),
							   attr(<<"silent">>, I2), attr(<<"status">>, I2)}),
    ?assertEqual(<<>>, attr(<<"silent">>, I1)),
    ?assertEqual(<<"later">>, item_body(I1)),
    [#xmlel{children = [Sent]}] = I1#xmlel.children,
    ?assertEqual(?ANN, attr(<<"from">>, Sent)),
    ?assertEqual(attr(<<"id">>, Sent), attr(<<"origin-id">>, I1)),
    %% the whole account: no messages
    All = list(),
    ?assertEqual([Id2, Id1, Id3], [attr(<<"id">>, I) || I <- All]),
    ?assertEqual([[], [], []], [C || #xmlel{children = C} <- All]),
    [_, _, I3] = All,
    ?assertEqual(<<"true">>, attr(<<"silent">>, I3)),
    ?assertEqual([], list(<<"dave@example.com">>)),
    %% with is a bare JID
    ?assertEqual({'bad-request', []}, err(ask(get, sel(<<"list">>, [{<<"with">>, ?BOB_HOME}], [])))),
    ?assertEqual({'bad-request', []}, err(ask(get, sel(<<"list">>, [{<<"with">>, <<"@">>}], [])))),
    %% another user sees none of it
    ?assertMatch(#iq{type = result, sub_els = [#xmlel{children = []}]},
		 ask(<<"bob@example.com/home">>, get, sel(<<"list">>, [], []))).

release() ->
    session(?PHONE, true),
    session(?LAPTOP, true),
    session(?BOB_HOME),
    Msg = message(?BOB, <<"good morning">>, [el(<<"store">>, ?NS_HINTS, [], [])]),
    MsgId = attr(<<"id">>, Msg),
    %% from= of the client is overwritten
    R = ask(set, schedule(-5, Msg#xmlel{attrs = [{<<"from">>, <<"eve@example.com">>} | Msg#xmlel.attrs]})),
    Id = id_of(R),
    Got = collect(),
    %% bob gets it from ann's bare JID, as submitted
    [ToBob] = to_bob(Got),
    ?assertEqual(j(?ANN), ToBob#message.from),
    ?assertEqual(MsgId, ToBob#message.id),
    ?assertEqual(chat, ToBob#message.type),
    ?assertEqual(<<"good morning">>, xmpp:get_text(ToBob#message.body)),
    ?assertMatch(#origin_id{id = MsgId}, xmpp:get_subtag(ToBob, #origin_id{})),
    ?assertEqual(false, xmpp:get_subtag(ToBob, #delay{})),
    %% both of ann's resources get the sent carbon, the submitting one too
    Carbons = carbons(Got),
    ?assertEqual([<<"laptop">>, <<"phone">>], lists:sort([Res || {Res, _} <- Carbons])),
    [?assertMatch(#message{id = MsgId, from = #jid{luser = <<"ann">>, lresource = <<>>}}, Inner) || {_, Inner} <- Carbons],
    %% told: added, then released
    ?assertEqual([<<"added">>, <<"released">>], lists:usort(whats(Got, ?ANN))),
    ?assertEqual({?ANN, <<"released">>, ?BOB, Id, <<>>},
		 lists:keyfind(<<"released">>, 2, headlines(Got))),
    %% ann's archive keeps it, with a stanza-id on what bob got
    {selected, _, Archived} = sql(<<"select username, bare_peer, txt from archive where username='ann'">>),
    ?assertEqual([[<<"ann">>, ?BOB, <<"good morning">>]], Archived),
    %% gone from the list; kept a while as released, for an error
    ?assertEqual([], list()),
    ?assertEqual([[Id, <<"released">>]], rows()),
    ?assertEqual({'item-not-found', []}, err(ask(set, sel(<<"release">>, [{<<"id">>, Id}], [])))).

silent_release() ->
    session(?BOB_HOME),
    ask(set, schedule(0, message(?BOB, <<"shh">>, [silent()]))),
    [ToBob] = to_bob(collect()),
    ?assert(lists:any(fun(#xmlel{name = <<"silent">>} = E) -> attr(<<"xmlns">>, E) == <<"urn:tacky:silent:0">>;
			 (_) -> false
		      end, ToBob#message.sub_els)).

replace() ->
    session(?PHONE),
    session(?BOB_HOME),
    Msg = message(?BOB, <<"edit me">>),
    Id = id_of(ask(set, schedule(3600, Msg))),
    collect(),
    Replace = fun(Attrs, Children) -> ask(set, sel(<<"replace">>, [{<<"id">>, Id} | Attrs], Children)) end,
    %% the time
    NewAt = at(7200),
    ?assertMatch(#iq{type = result}, Replace([{<<"at">>, NewAt}], [])),
    ?assertEqual([<<"changed">>], whats(collect(), ?ANN)),
    [I1] = list(?BOB),
    ?assertEqual(NewAt, attr(<<"at">>, I1)),
    ?assertEqual(<<"edit me">>, item_body(I1)),
    %% the message, kept at its time
    Edited = Msg#xmlel{children = [origin(attr(<<"id">>, Msg)), body(<<"edited">>), silent()]},
    ?assertMatch(#iq{type = result}, Replace([], [forwarded([Edited])])),
    collect(),
    [I2] = list(?BOB),
    ?assertEqual({NewAt, <<"edited">>, <<"true">>}, {attr(<<"at">>, I2), item_body(I2), attr(<<"silent">>, I2)}),
    %% what it refuses
    ?assertEqual({'bad-request', []}, err(Replace([], []))),
    ?assertEqual({'bad-request', []}, err(Replace([{<<"at">>, <<"soon">>}], []))),
    ?assertEqual({'not-acceptable', [<<"too-far">>]}, err(Replace([{<<"at">>, at(90000)}], []))),
    ?assertEqual({'bad-request', []}, err(Replace([], [forwarded([message(?CAROL, <<"x">>)])]))),
    Normal = Edited#xmlel{attrs = lists:keystore(<<"type">>, 1, Edited#xmlel.attrs, {<<"type">>, <<"normal">>})},
    ?assertEqual({'bad-request', []}, err(Replace([], [forwarded([Normal])]))),
    ?assertEqual({'bad-request', []}, err(ask(set, sel(<<"replace">>, [], [])))),
    ?assertEqual({'item-not-found', []}, err(ask(set, sel(<<"replace">>, [{<<"id">>, <<"nope">>}, {<<"at">>, NewAt}], [])))),
    ?assertEqual({'item-not-found', []},
		 err(ask(<<"bob@example.com/home">>, set, sel(<<"replace">>, [{<<"id">>, Id}, {<<"at">>, NewAt}], [])))),
    %% a time now: sent at once
    ?assertMatch(#iq{type = result}, Replace([{<<"at">>, at(1)}], [])),
    Got = collect(),
    [ToBob] = to_bob(Got),
    ?assertEqual(<<"edited">>, xmpp:get_text(ToBob#message.body)),
    ?assertEqual([<<"changed">>, <<"released">>], whats(Got, ?ANN)),
    %% released: no more to change
    ?assertEqual({'item-not-found', []}, err(Replace([{<<"at">>, NewAt}], []))).

cancel_and_release() ->
    session(?PHONE),
    session(?BOB_HOME),
    Id = id_of(submit(?BOB, 3600, <<"never">>)),
    ?assertMatch(#iq{type = result}, ask(set, sel(<<"cancel">>, [{<<"id">>, Id}], []))),
    Got = collect(),
    ?assertEqual([<<"added">>, <<"cancelled">>], whats(Got, ?ANN)),
    ?assertEqual([], to_bob(Got)),
    ?assertEqual([], list()),
    ?assertEqual([], rows()),
    ?assertEqual({'item-not-found', []}, err(ask(set, sel(<<"cancel">>, [{<<"id">>, Id}], [])))),
    ?assertEqual({'bad-request', []}, err(ask(set, sel(<<"cancel">>, [], [])))),
    %% send now
    Id2 = id_of(submit(?BOB, 3600, <<"now please">>)),
    collect(),
    ?assertMatch(#iq{type = result}, ask(set, sel(<<"release">>, [{<<"id">>, Id2}], []))),
    Got2 = collect(),
    ?assertEqual([<<"now please">>], [xmpp:get_text(B) || #message{body = B} <- to_bob(Got2)]),
    ?assertEqual([<<"released">>], whats(Got2, ?ANN)),
    ?assertEqual({'item-not-found', []}, err(ask(set, sel(<<"release">>, [{<<"id">>, <<"nope">>}], [])))).

limits() ->
    [?assertMatch(#iq{type = result}, submit(?BOB, 3600, <<"b">>)) || _ <- [1, 2, 3]],
    ?assertEqual({'resource-constraint', [<<"too-many">>]}, err(submit(?BOB, 3600, <<"b4">>))),
    [?assertMatch(#iq{type = result}, submit(?CAROL, 3600, <<"c">>)) || _ <- [1, 2]],
    ?assertEqual({'resource-constraint', [<<"too-many">>]}, err(submit(<<"dave@example.com">>, 3600, <<"d">>))),
    fresh(),
    ?assertEqual({'policy-violation', [<<"too-large">>]}, err(submit(?BOB, 3600, binary:copy(<<"x">>, 2100)))),
    ?assertEqual({'not-acceptable', [<<"too-far">>]}, err(submit(?BOB, 86500, <<"next year">>))),
    ?assertMatch(#iq{type = result}, submit(?BOB, 86000, <<"tomorrow">>)),
    %% the Telegram gateway schedules its own
    Redirect = submit(<<"123@telegram.example.com">>, 3600, <<"tg">>),
    ?assertMatch({#redirect{uri = <<"xmpp:telegram.example.com">>}, []}, err(Redirect)),
    #stanza_error{type = modify} = xmpp:get_error(Redirect).

bad_requests() ->
    Bad = fun(El) -> ?assertEqual({'bad-request', []}, err(ask(set, El))) end,
    M = message(?BOB, <<"x">>),
    Sched = fun(Children) -> sel(<<"schedule">>, [{<<"at">>, at(60)}], Children) end,
    With = fun(Attrs) -> M#xmlel{attrs = Attrs} end,
    Without = fun(Name) -> M#xmlel{children = [C || #xmlel{name = N} = C <- M#xmlel.children, N /= Name]} end,
    Bad(sel(<<"schedule">>, [], [forwarded([M])])),			% no at
    Bad(sel(<<"schedule">>, [{<<"at">>, <<"tomorrow">>}], [forwarded([M])])),
    Bad(Sched([])),							% no forwarded
    Bad(Sched([forwarded([M]), forwarded([M])])),
    Bad(Sched([forwarded([])])),
    Bad(Sched([forwarded([M, M])])),
    Bad(Sched([forwarded([M#xmlel{attrs = lists:keystore(<<"xmlns">>, 1, M#xmlel.attrs, {<<"xmlns">>, <<"jabber:server">>})}])])),
    Bad(Sched([forwarded([Without(<<"origin-id">>)])])),
    Bad(Sched([forwarded([M#xmlel{children = [origin(<<>>), body(<<"x">>)]}])])),
    Bad(Sched([forwarded([Without(<<"body">>)])])),			% nothing to send
    Bad(Sched([forwarded([M#xmlel{children = [origin(<<"o">>), body(<<>>)]}])])),
    Bad(Sched([forwarded([With(lists:keydelete(<<"to">>, 1, M#xmlel.attrs))])])),
    Bad(Sched([forwarded([With(lists:keystore(<<"to">>, 1, M#xmlel.attrs, {<<"to">>, <<"@@">>}))])])),
    Bad(Sched([forwarded([With(lists:keystore(<<"type">>, 1, M#xmlel.attrs, {<<"type">>, <<"headline">>}))])])),
    Bad(Sched([forwarded([With(lists:keystore(<<"type">>, 1, M#xmlel.attrs, {<<"type">>, <<"error">>}))])])),
    GC = lists:keystore(<<"type">>, 1, M#xmlel.attrs, {<<"type">>, <<"groupchat">>}),
    Bad(Sched([forwarded([With(lists:keystore(<<"to">>, 1, GC, {<<"to">>, <<"room@conference.example.com/nick">>}))])])),
    %% a child the codec cannot read
    Bad(Sched([forwarded([M#xmlel{children = M#xmlel.children ++ [el(<<"delay">>, ?NS_DELAY, [], [])]}])])),
    ?assertEqual([], rows()),
    %% and what it takes: the payloads, no type (normal), no id (the origin-id's), a room
    Ok = fun(Msg) -> ?assertMatch(#iq{type = result}, ask(set, Sched([forwarded([Msg])]))) end,
    Payload = fun(El) -> M#xmlel{children = [origin(uid()), El]} end,
    Ok(Payload(el(<<"encrypted">>, <<"eu.siacs.conversations.axolotl">>, [], []))),
    Ok(Payload(el(<<"encrypted">>, <<"urn:xmpp:omemo:2">>, [], []))),
    Ok(Payload(el(<<"openpgp">>, <<"urn:xmpp:openpgp:0">>, [], [{xmlcdata, <<"x">>}]))),
    fresh(),
    Ok(Payload(el(<<"x">>, ?NS_OOB, [], [el(<<"url">>, ?NS_OOB, [], [{xmlcdata, <<"https://x/y">>}])]))),
    Ok(Payload(el(<<"file-sharing">>, <<"urn:xmpp:sfs:0">>, [], []))),
    Ok(With([{<<"to">>, ?CAROL}])),
    fresh(),
    ?assertEqual({'bad-request', []}, err(ask(set, Sched([forwarded([Payload(el(<<"encrypted">>, <<"urn:example">>, [], []))])])))),
    Room = With(lists:keystore(<<"to">>, 1, GC, {<<"to">>, <<"room@conference.example.net">>})),
    Ok(Room),
    [Item] = list(<<"room@conference.example.net">>),
    ?assertEqual(<<"groupchat">>, attr(<<"type">>, Item)),
    %% no type: normal; no id: the origin-id's
    Plain = #xmlel{name = <<"message">>, attrs = [{<<"to">>, ?BOB}], children = [origin(<<"o-1">>), body(<<"x">>)]},
    Ok(Plain),
    [PI] = list(?BOB),
    ?assertEqual(<<"normal">>, attr(<<"type">>, PI)),
    [#xmlel{children = [Sent]}] = PI#xmlel.children,
    ?assertEqual(<<"o-1">>, attr(<<"id">>, Sent)),
    ?assertEqual(?NS_CLIENT, attr(<<"xmlns">>, Sent)).

requests() ->
    El = sel(<<"list">>, [], []),
    Remote = mod_schedule:process_iq(#iq{type = get, id = <<"r">>, from = j(<<"eve@example.net/x">>),
					 to = j(?HOST), lang = ?LANG, sub_els = [El]}),
    ?assertEqual({forbidden, []}, err(Remote)),
    Server = mod_schedule:process_iq(#iq{type = get, id = <<"r">>, from = j(?HOST),
					 to = j(?HOST), lang = ?LANG, sub_els = [El]}),
    ?assertEqual({forbidden, []}, err(Server)),
    ?assertEqual({'bad-request', []}, err(ask(set, El))),			% list is a get
    ?assertEqual({'bad-request', []}, err(ask(get, sel(<<"schedule">>, [], [])))),
    ?assertEqual({'bad-request', []}, err(ask(set, sel(<<"frobnicate">>, [], [])))),
    Two = mod_schedule:process_iq(#iq{type = get, id = <<"r">>, from = j(?PHONE), to = j(?HOST),
				      lang = ?LANG, sub_els = [El, El]}),
    ?assertEqual({'bad-request', []}, err(Two)),
    %% the handler is registered: an iq routed to the domain reaches it
    session(<<"ann@example.com/probe">>),
    ejabberd_router:route(#iq{type = get, id = <<"routed">>, from = j(<<"ann@example.com/probe">>),
			      to = j(?HOST), sub_els = [El]}),
    Answer = receive {route, #iq{id = <<"routed">>} = A} -> A after 2000 -> none end,
    ?assertMatch(#iq{type = result, sub_els = [#xmlel{name = <<"list">>}]}, Answer),
    ?assertEqual(El, mod_schedule:decode_iq_subel(El)).

%% A guest (a name the ACL anonymous matches, which the accounts' rule
%% denies): its submit, change and send now refused forbidden, its list
%% and cancel answered; an item of its name already held (stored before
%% the access option) is failed forbidden at its time, never sent.
guests() ->
    session(?BOB_HOME),
    From = <<?GUEST/binary, "@example.com/web">>,
    Refused = fun(Type, El) ->
		      err(mod_schedule:process_iq(#iq{type = Type, id = <<"g">>, from = j(From), to = j(?HOST),
						      lang = ?LANG, sub_els = [El]}))
	      end,
    Spam = message(?BOB, <<"spam">>),
    ?assertEqual({forbidden, []}, Refused(set, schedule(-5, Spam))),
    ?assertEqual({forbidden, []}, Refused(set, (schedule(-5, Spam))#xmlel{attrs = [{<<"xmlns">>, ?NS_NEW},
										 {<<"at">>, at(-5)}]})),
    Held = <<"held-by-a-guest">>,
    ok = (mod_schedule:mod(?HOST)):insert(?HOST, #{id => Held, user => ?GUEST, peer => ?BOB,
						    msgid => attr(<<"id">>, Spam), at => now_us() + 3600000000,
						    silent => false, xml => fxml:element_to_binary(Spam),
						    created => now_us()}),
    ?assertEqual({forbidden, []}, Refused(set, sel(<<"replace">>, [{<<"id">>, Held}, {<<"at">>, at(-5)}], []))),
    ?assertEqual({forbidden, []}, Refused(set, sel(<<"release">>, [{<<"id">>, Held}], []))),
    ?assertMatch(#iq{type = result},
		 mod_schedule:process_iq(#iq{type = get, id = <<"g">>, from = j(From), to = j(?HOST),
					     lang = ?LANG, sub_els = [sel(<<"list">>, [], [])]})),
    ?assertEqual([], to_bob(collect())),
    %% due: failed, not sent
    ok = st_set(Held, #{at => now_us() - 1000000}),
    mod_schedule:poke(?HOST),
    settle(),
    ?assertEqual([], to_bob(collect())),
    ?assertEqual({<<"failed">>, <<"forbidden">>}, st_status(Held)),
    %% the accounts still schedule
    Id = id_of(submit(?BOB, -5, <<"from ann">>)),
    ?assert(is_binary(Id)),
    ?assertEqual([<<"from ann">>], [xmpp:get_text(B) || #message{body = B} <- to_bob(collect())]).

failure() ->
    session(?PHONE),
    %% nobody@ has no account: ejabberd answers service-unavailable to
    %% ann's bare JID, and the item is back, failed
    Msg = message(<<"nobody@example.com">>, <<"hello?">>),
    Id = id_of(ask(set, schedule(0, Msg))),
    Got = collect(),
    ?assertEqual([{?ANN, <<"failed">>, <<"nobody@example.com">>, Id, <<"service-unavailable">>}],
		 [H || {_, <<"failed">>, _, _, _} = H <- headlines(Got)]),
    [Item] = list(),
    ?assertEqual({Id, <<"failed">>, <<"service-unavailable">>},
		 {attr(<<"id">>, Item), attr(<<"status">>, Item), attr(<<"error">>, Item)}),
    %% sending it again fails again; replacing it puts it back
    ?assertMatch(#iq{type = result}, ask(set, sel(<<"release">>, [{<<"id">>, Id}], []))),
    ?assertEqual([<<"failed">>], [W || <<"failed">> = W <- whats(collect(), ?ANN)]),
    ?assertMatch(#iq{type = result}, ask(set, sel(<<"replace">>, [{<<"id">>, Id}, {<<"at">>, at(3600)}], []))),
    [Again] = list(),
    ?assertEqual(<<>>, attr(<<"status">>, Again)),
    %% the error's text is kept
    Id2 = id_of(ask(set, schedule(3600, message(?BOB, <<"x">>)))),
    ok = st_set(Id2, #{status => released, released => now_us()}),
    MsgId2 = st_msgid(Id2),
    Err = xmpp:make_error(#message{id = MsgId2, from = j(?ANN), to = j(?BOB_HOME), type = chat},
			  xmpp:err_recipient_unavailable(<<"Not now">>, ?LANG)),
    ejabberd_router:route(Err#message{to = j(?ANN)}),
    collect(),
    [F2] = list(?BOB),
    ?assertEqual({<<"failed">>, <<"recipient-unavailable">>, <<"Not now">>},
		 {attr(<<"status">>, F2), attr(<<"error">>, F2), attr(<<"text">>, F2)}).

%% A room of this server: scheduled only by a MUC/Sub subscriber, released
%% into the room (its archive, the subscribers' events, ann's devices
%% among them); one she left meanwhile refuses it and the item fails.
%% Another server's room is taken (rooms() in bad_requests/0).
rooms() ->
    session(?PHONE),
    session(?LAPTOP),
    Service = <<"conference.example.com">>,
    Room = <<"room@", Service/binary>>,
    [catch mod_muc_admin:destroy_room(N, Service) || N <- [<<"room">>, <<"other">>]],
    ok = mod_muc_admin:create_room(<<"room">>, Service, ?HOST),
    ok = mod_muc_admin:create_room(<<"other">>, Service, ?HOST),
    [_] = mod_muc_admin:subscribe_room(?ANN, <<"ann">>, Room, <<"urn:xmpp:mucsub:nodes:messages">>),
    [_] = mod_muc_admin:subscribe_room(?BOB, <<"bob">>, Room, <<"urn:xmpp:mucsub:nodes:messages">>),
    GC = fun(To, Body) ->
		 M = message(To, Body),
		 M#xmlel{attrs = lists:keystore(<<"type">>, 1, M#xmlel.attrs, {<<"type">>, <<"groupchat">>})}
	 end,
    collect(),
    %% not subscribed, no such room: refused at once
    ?assertEqual({'not-allowed', []}, err(ask(set, schedule(3600, GC(<<"other@", Service/binary>>, <<"x">>))))),
    ?assertEqual({'not-allowed', []}, err(ask(set, schedule(3600, GC(<<"nowhere@", Service/binary>>, <<"x">>))))),
    ?assertEqual({'not-allowed', []}, err(ask(<<"carol@example.com/x">>, set, schedule(3600, GC(Room, <<"x">>))))),
    %% subscribed: released into the room
    Id = id_of(ask(set, schedule(0, GC(Room, <<"to the room">>)))),
    Got = collect(),
    Wire = [fxml:element_to_binary(xmpp:encode(M)) || #message{from = #jid{luser = <<"room">>}} = M <- Got],
    %% the room's MucSub event, for each of ann's devices (bob is offline)
    ?assertEqual(2, length([W || W <- Wire, binary:match(W, <<"to the room">>) /= nomatch,
				 binary:match(W, <<"urn:xmpp:mucsub:nodes:messages">>) /= nomatch])),
    ?assertEqual([<<"added">>, <<"released">>], lists:usort(whats(Got, ?ANN))),
    ?assertEqual([], [H || {_, <<"failed">>, _, _, _} = H <- headlines(Got)]),
    {selected, _, InRoom} = sql(<<"select username, txt from archive where txt='to the room'">>),
    ?assertEqual([[Room, <<"to the room">>]], InRoom),
    ?assertEqual([[Id, <<"released">>]], rows()),
    %% she leaves the room before its time: the room refuses, the item fails
    Later = id_of(ask(set, schedule(3600, GC(Room, <<"too late">>)))),
    ok = mod_muc_admin:unsubscribe_room(?ANN, Room),
    collect(),
    ?assertMatch(#iq{type = result}, ask(set, sel(<<"release">>, [{<<"id">>, Later}], []))),
    Got2 = collect(),
    [{_, <<"failed">>, Room, Later, _Reason}] = lists:usort([H || {_, <<"failed">>, _, _, _} = H <- headlines(Got2)]),
    [Failed] = list(Room),
    ?assertEqual(<<"failed">>, attr(<<"status">>, Failed)),
    {selected, _, []} = sql(<<"select txt from archive where txt='too late'">>),
    [mod_muc_admin:destroy_room(N, Service) || N <- [<<"room">>, <<"other">>]].

%% An error is the chat's only from its bare JID or its domain, for an id
%% released in the last ten minutes.
other_errors() ->
    Released = fun(Ago) ->
		       Id = id_of(ask(set, schedule(3600, message(?BOB, <<"x">>)))),
		       ok = st_set(Id, #{status => released, released => now_us() - Ago}),
		       {Id, st_msgid(Id)}
	       end,
    Error = fun(From, MsgId, Reason) ->
		    #message{type = error, id = MsgId, from = j(From), to = j(?ANN),
			     sub_els = [#stanza_error{type = cancel, reason = Reason}]}
	    end,
    Status = fun(Id) ->
		     {S, R} = st_status(Id),
		     %% a failed item counts against the limits: gone once looked at
		     S == <<"failed">> andalso st_delete(Id),
		     {S, R}
	     end,
    {Id1, M1} = Released(0),
    %% from someone else, about the same id: nothing
    mod_schedule:sm_receive_packet(Error(<<"eve@example.com/x">>, M1, 'item-not-found')),
    mod_schedule:sm_receive_packet(Error(<<"other.example">>, M1, 'item-not-found')),
    ?assertEqual({<<"released">>, <<>>}, Status(Id1)),
    %% another id, or a full JID's, or not an error: nothing
    mod_schedule:sm_receive_packet(Error(?BOB, <<"other">>, 'item-not-found')),
    mod_schedule:sm_receive_packet((Error(?BOB, M1, 'item-not-found'))#message{to = j(?PHONE)}),
    Plain = #message{type = chat, id = M1, from = j(?BOB), to = j(?ANN)},
    ?assertEqual(Plain, mod_schedule:sm_receive_packet(Plain)),
    ?assertEqual(#presence{}, mod_schedule:sm_receive_packet(#presence{})),
    ?assertEqual({<<"released">>, <<>>}, Status(Id1)),
    %% from the chat's domain, a redirect
    Redirect = Error(<<"example.com">>, M1, #redirect{uri = <<"xmpp:x">>}),
    ?assertEqual(Redirect, mod_schedule:sm_receive_packet(Redirect)),
    ?assertEqual({<<"failed">>, <<"redirect">>}, Status(Id1)),
    %% from bob's full JID, gone
    {Id2, M2} = Released(0),
    mod_schedule:sm_receive_packet(Error(?BOB_HOME, M2, #gone{uri = <<"xmpp:x">>})),
    ?assertEqual({<<"failed">>, <<"gone">>}, Status(Id2)),
    %% an error with no condition, or none at all
    {Id3, M3} = Released(0),
    mod_schedule:sm_receive_packet(Error(?BOB, M3, undefined)),
    ?assertEqual({<<"failed">>, <<"undefined-condition">>}, Status(Id3)),
    {Id4, M4} = Released(0),
    mod_schedule:sm_receive_packet(#message{type = error, id = M4, from = j(?BOB), to = j(?ANN)}),
    ?assertEqual({<<"failed">>, <<"undefined-condition">>}, Status(Id4)),
    %% too late: released eleven minutes ago
    {Id5, M5} = Released(11 * 60 * 1000000),
    mod_schedule:sm_receive_packet(Error(?BOB, M5, 'item-not-found')),
    ?assertEqual({<<"released">>, <<>>}, Status(Id5)),
    %% a host without the store: the error passes
    Elsewhere = (Error(?BOB, M5, 'item-not-found'))#message{to = j(<<"ann@nohost.example">>)},
    ?assertEqual(Elsewhere, mod_schedule:sm_receive_packet(Elsewhere)).

blocked() ->
    session(?PHONE),
    session(?BOB_HOME),
    Block = fun(What) ->
		    #iq{type = result} = mod_blocking:process_iq(
					   #iq{type = set, id = <<"b">>, from = j(?PHONE), to = j(?ANN),
					       sub_els = [What]})
	    end,
    Block(#block{items = [#block_item{jid = j(?BOB)}]}),
    collect(),
    Id = id_of(submit(?BOB, 0, <<"you there?">>)),
    Got = collect(),
    ?assertEqual([], to_bob(Got)),
    ?assertEqual([{?ANN, <<"failed">>, ?BOB, Id, <<"blocked">>}],
		 [H || {_, <<"failed">>, _, _, _} = H <- headlines(Got)]),
    [Item] = list(?BOB),
    ?assertEqual({<<"failed">>, <<"blocked">>}, {attr(<<"status">>, Item), attr(<<"error">>, Item)}),
    %% unblocked, sent now
    Block(#unblock{items = [#block_item{jid = j(?BOB)}]}),
    collect(),
    ?assertMatch(#iq{type = result}, ask(set, sel(<<"release">>, [{<<"id">>, Id}], []))),
    ?assertEqual([<<"you there?">>], [xmpp:get_text(B) || #message{body = B} <- to_bob(collect())]).

%% Due while the module was stopped (the server down): sent when it starts.
restart() ->
    session(?BOB_HOME),
    Id = id_of(submit(?BOB, 3600, <<"while you slept">>)),
    ok = gen_mod:stop_module_keep_config(?HOST, mod_schedule),
    ok = st_set(Id, #{at => now_us() - 60000000}),
    collect(),
    ?assertEqual([], to_bob(collect(200))),
    ok = gen_mod:start_module(?HOST, mod_schedule),
    ?assertEqual([<<"while you slept">>], [xmpp:get_text(B) || #message{body = B} <- to_bob(collect())]).

timer() ->
    session(?BOB_HOME),
    ?assertEqual(60000, mod_schedule:wait_ms(?HOST)),
    Id = id_of(submit(?BOB, 3600, <<"on time">>)),
    ?assertEqual(60000, mod_schedule:wait_ms(?HOST)),
    collect(),
    Soon = now_us() + 500000,
    ok = st_set(Id, #{at => Soon}),
    Wait = mod_schedule:wait_ms(?HOST),
    ?assert(Wait > 0 andalso Wait =< 500),
    mod_schedule:poke(?HOST),	% the process sets its timer again
    ?assertEqual([], to_bob(collect(100))),
    [ToBob] = to_bob(collect(1000)),
    ?assert(now_us() >= Soon),
    ?assertEqual(<<"on time">>, xmpp:get_text(ToBob#message.body)),
    %% a submit sets the timer for its item when it is the earliest, and a
    %% change of time sets it again (the process may sleep ten minutes)
    Timer = fun() -> timer:sleep(50), {?HOST, Ref} = sys:get_state(mod_schedule:proc(?HOST)), erlang:read_timer(Ref) end,
    ?assert(Timer() > 55000),					% nothing held: a minute
    In20 = id_of(submit(?BOB, 20, <<"in twenty">>)),
    T20 = Timer(),
    ?assert(T20 > 19000 andalso T20 =< 20000),
    ?assertMatch(#iq{type = result}, ask(set, sel(<<"replace">>, [{<<"id">>, In20}, {<<"at">>, at(15)}], []))),
    T15 = Timer(),
    ?assert(T15 > 14000 andalso T15 =< 15000),
    %% a later one leaves it
    submit(?BOB, 60, <<"in a minute">>),
    ?assert(Timer() =< 15000),
    st_clear(),
    ?assertEqual(0, mod_schedule:ceil_ms(-5)),
    ?assertEqual(1, mod_schedule:ceil_ms(1)),
    %% many due at once: all go, in at order
    Ids = [id_of(submit(?BOB, 3600, integer_to_binary(N))) || N <- [1, 2, 3]],
    [ok = st_set(I, #{at => now_us() - 1000 * N}) || {N, I} <- lists:zip([3, 2, 1], Ids)],
    collect(),
    mod_schedule:poke(?HOST),
    ?assertEqual([<<"1">>, <<"2">>, <<"3">>], [xmpp:get_text(B) || #message{body = B} <- to_bob(collect())]).

sweep() ->
    Id = id_of(submit(?BOB, 0, <<"x">>)),
    collect(),
    ?assertEqual([[Id, <<"released">>]], rows()),
    mod_schedule:poke(?HOST),
    collect(100),
    ?assertEqual([[Id, <<"released">>]], rows()),
    ok = st_set(Id, #{released => now_us() - 601000000}),
    mod_schedule:poke(?HOST),
    collect(100),
    ?assertEqual([], rows()).

remove_user() ->
    submit(?BOB, 3600, <<"1">>),
    submit(?CAROL, 3600, <<"2">>),
    ask(<<"bob@example.com/home">>, set, schedule(3600, message(?ANN, <<"3">>))),
    ?assertEqual(3, length(rows())),
    ejabberd_hooks:run(remove_user, ?HOST, [<<"ann">>, ?HOST]),
    ?assertEqual([], list()),
    ?assertEqual(1, length(rows())).

store_failures() ->
    Lang = ?LANG,
    ?assertThrow({error, #stanza_error{reason = 'internal-server-error'}}, mod_schedule:store({error, broken})),
    ?assertThrow({error, #stanza_error{reason = 'item-not-found'}}, mod_schedule:written(notfound, Lang)),
    ?assertThrow({error, #stanza_error{reason = 'internal-server-error'}}, mod_schedule:written({error, broken}, Lang)),
    ?assertEqual(ok, mod_schedule:written(ok, Lang)),
    mod_schedule:release_rows(?HOST, {error, broken}),
    %% a stored stanza that cannot be read fails, and the next still goes
    session(?PHONE),
    session(?BOB_HOME),
    Bad = id_of(submit(?BOB, 3600, <<"broken">>)),
    Good = id_of(submit(?BOB, 3600, <<"fine">>)),
    Past = now_us() - 1000,
    ok = st_set(Bad, #{xml => <<"<message">>, at => Past}),
    ok = st_set(Good, #{at => Past}),
    collect(),
    mod_schedule:poke(?HOST),
    Got = collect(),
    ?assertEqual([<<"fine">>], [xmpp:get_text(B) || #message{body = B} <- to_bob(Got)]),
    ?assertEqual([{?ANN, <<"failed">>, ?BOB, Bad, <<"internal-server-error">>}],
		 [H || {_, <<"failed">>, _, _, _} = H <- headlines(Got)]),
    %% a hook that drops the message: failed
    Drop = fun({#message{}, State}) -> {stop, {drop, State}}; (Acc) -> Acc end,
    ejabberd_hooks:add(user_send_packet, ?HOST, Drop, 1),
    Dropped = id_of(submit(?BOB, 0, <<"dropped">>)),
    Got2 = collect(),
    ejabberd_hooks:delete(user_send_packet, ?HOST, Drop, 1),
    ?assertEqual([], to_bob(Got2)),
    ?assertEqual([{?ANN, <<"failed">>, ?BOB, Dropped, <<"not-acceptable">>}],
		 [H || {_, <<"failed">>, _, _, _} = H <- headlines(Got2)]),
    store_down().

%% nosql.example has sql_type odbc (ejabberd's default): with the Mnesia
%% backend the module works there all the same; with db_type sql it is
%% loaded and does nothing, no feature, no process, no table asked for.
no_sql() ->
    NoSQL = <<"nosql.example">>,
    ?assert(gen_mod:is_loaded(NoSQL, mod_schedule)),
    IQ = #iq{type = get, id = <<"d">>, from = j(<<"ann@nosql.example/x">>), to = j(NoSQL), sub_els = [#disco_info{}]},
    #iq{type = result, sub_els = [#disco_info{features = Features}]} = mod_disco:process_local_iq_info(IQ),
    case ?BACKEND of
	mod_schedule_mnesia ->
	    ?assert(lists:member(?NS, Features)),
	    ?assert(is_pid(whereis(mod_schedule:proc(NoSQL)))),
	    #iq{type = result} = mod_schedule:process_iq(
				   #iq{type = get, id = <<"l">>, from = j(<<"ann@nosql.example/x">>), to = j(NoSQL),
				       lang = ?LANG, sub_els = [sel(<<"list">>, [], [])]});
	mod_schedule_sql ->
	    ?assertNot(lists:member(?NS, Features)),
	    ?assertEqual(undefined, whereis(mod_schedule:proc(NoSQL))),
	    ?assertEqual({ok, []}, mod_schedule:start(NoSQL, #{db_type => sql})),
	    ?assertEqual(ok, mod_schedule:stop(NoSQL))
    end.

%% At boot the process waits for ejabberd_started (or a minute); on a
%% running server it looks at once.
startup() ->
    session(?BOB_HOME),
    Proc = mod_schedule:proc(?HOST),
    ?assert(mod_schedule:is_running()),
    Id = id_of(submit(?BOB, 3600, <<"at start">>)),
    ok = st_set(Id, #{at => now_us() - 1000}),
    collect(),
    %% the hook pokes every host that runs the module
    ?assertEqual(ok, mod_schedule:ejabberd_started()),
    ?assertEqual([<<"at start">>], [xmpp:get_text(B) || #message{body = B} <- to_bob(collect())]),
    %% (the boot's own branch, ejabberd not running yet, ran when the suite
    %% started ejabberd: the process waited for this hook)
    ?assert(is_process_alive(whereis(Proc))),
    {?HOST, Ref} = mod_schedule:startup(false, {?HOST, undefined}),
    Left = erlang:cancel_timer(Ref),
    ?assert(Left > 59000 andalso Left =< 60000).

%% The backend's claim, as several nodes' processes make it at once: one
%% wins; a releasing item is taken again only once stale; the statuses
%% move only from where they may.
claims() ->
    Mod = ?BACKEND,
    Id = id_of(submit(?BOB, 3600, <<"once">>)),
    Now = now_us(),
    ok = st_set(Id, #{at => Now - 1000}),
    Self = self(),
    [spawn(fun() -> Self ! {claimed, Mod:claim(<<"ann">>, ?HOST, Id, Now, Now - 60000000)} end)
     || _ <- lists:seq(1, 20)],
    Claims = [receive {claimed, C} -> C after 5000 -> timeout end || _ <- lists:seq(1, 20)],
    ?assertEqual(1, length([C || C <- Claims, C == true])),
    ?assertEqual(19, length([C || C <- Claims, C == false])),
    ?assertEqual({<<"releasing">>, <<>>}, st_status(Id)),
    %% releasing: not listed, not changed, but counted; its error is taken
    ?assertEqual([], list()),
    ?assertEqual({ok, 1}, Mod:count(<<"ann">>, ?HOST, all)),
    ?assertEqual(notfound, Mod:change(<<"ann">>, ?HOST, Id, #{at => Now})),
    ?assertEqual(notfound, Mod:delete(<<"ann">>, ?HOST, Id)),
    ?assertMatch({ok, [{Id, ?BOB}]}, Mod:released(<<"ann">>, ?HOST, st_msgid(Id), Now - 1)),
    %% its node gone: due again once older than the reclaim time, and the
    %% process wakes for that
    ?assertEqual({ok, []}, Mod:due(?HOST, Now, Now - 60000000, 10)),
    ?assertEqual({ok, Now + 60000000}, Mod:next_wake(?HOST, 60000000)),
    ?assertMatch({ok, [{Id, <<"ann">>, ?BOB, _}]}, Mod:due(?HOST, Now, Now + 1, 10)),
    ?assertEqual(false, Mod:claim(<<"ann">>, ?HOST, Id, Now, Now)),
    ?assert(Mod:claim(<<"ann">>, ?HOST, Id, Now + 2, Now + 1)),
    %% released, then not failed from releasing only
    ?assertEqual(ok, Mod:set_status(<<"ann">>, ?HOST, Id, [<<"releasing">>], <<"released">>, <<>>, <<>>)),
    ?assertEqual(notfound, Mod:set_status(<<"ann">>, ?HOST, Id, [<<"releasing">>], <<"failed">>, <<"x">>, <<>>)),
    ?assertEqual(ok, Mod:set_status(<<"ann">>, ?HOST, Id, [<<"releasing">>, <<"released">>], <<"failed">>, <<"x">>, <<>>)),
    ?assertEqual({<<"failed">>, <<"x">>}, st_status(Id)),
    ?assertEqual(notfound, Mod:set_status(<<"ann">>, ?HOST, <<"none">>, [<<"released">>], <<"failed">>, <<>>, <<>>)),
    ?assertEqual(false, Mod:claim(<<"ann">>, ?HOST, <<"none">>, Now, Now)),
    ?assertEqual(notfound, Mod:get(<<"ann">>, ?HOST, <<"none">>)),
    st_clear(),
    ?assertEqual(none, Mod:next_wake(?HOST, 1)).

process() ->
    Proc = mod_schedule:proc(?HOST),
    ?assertEqual({error, badarg}, gen_server:call(Proc, what)),
    gen_server:cast(Proc, what),
    Proc ! what,
    ?assert(is_process_alive(whereis(Proc))),
    ?assertEqual(ok, mod_schedule:terminate(normal, state)),
    ?assertEqual({ok, state}, mod_schedule:code_change(old, state, extra)),
    %% an item already gone: nothing to claim, nothing to fail
    ?assertEqual(ok, mod_schedule:release(?HOST, <<"ann">>, <<"gone">>, ?BOB, <<"<message/>">>)),
    ?assertEqual(ok, mod_schedule:fail(?HOST, <<"ann">>, <<"gone">>, ?BOB, <<"x">>, <<>>, [<<"released">>])).
