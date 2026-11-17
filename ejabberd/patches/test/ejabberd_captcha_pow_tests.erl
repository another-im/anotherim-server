%%% The patched ejabberd_captcha (../ejabberd-captcha-pow-challenges.patch)
%%% on an ejabberd started in this node with captcha_pow and no captcha_cmd,
%%% as ejabberd.yml has it: the message challenge a captcha_protected room
%%% sends carries the XEP-0158 SHA-256 field, and the answer calls the room
%%% back through process_reply/1, as mod_muc_room's captcha IQ does.
-module(ejabberd_captcha_pow_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").

-define(ROOM, <<"room@conference.example.com">>).
-define(OCCUPANT, <<"room@conference.example.com/nick">>).
-define(USER, <<"user@example.com/res">>).

ejabberd_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 60, {Name, F}}
	      || {Name, F} <- [{"captcha_pow alone makes the feature available", fun available/0},
			       {"the challenge carries the proof of work, no image", fun challenge/0},
			       {"a solved challenge calls the room back", fun solved/0},
			       {"a wrong answer fails, once", fun wrong/0},
			       {"the registration form still gets the field", fun register_form/0}]]
     end}.

available() ->
    ?assertEqual(undefined, ejabberd_option:captcha_cmd()),
    ?assertEqual(4, ejabberd_option:captcha_pow()),
    ?assert(ejabberd_captcha:is_feature_available()).

%% What mod_muc_room does for a join: create_captcha(SID, RoomJID, To =
%% the occupant JID, Lang, Limiter, Args = the joining user's JID).
create() ->
    {ok, Id, Body, Els} = ejabberd_captcha:create_captcha(
			    <<"join-1">>, jid:decode(?ROOM), jid:decode(?OCCUPANT),
			    <<"en">>, {<<"user">>, <<"example.com">>}, jid:decode(?USER)),
    {Id, Body, Els}.

form(Els) ->
    [#xcaptcha{xdata = #xdata{type = form, fields = Fs}}] = [C || #xcaptcha{} = C <- Els],
    Fs.

field(Var, Fs) ->
    lists:keyfind(Var, #xdata_field.var, Fs).

challenge() ->
    {Id, [#text{data = Text}], Els} = create(),
    Fs = form(Els),
    ?assertMatch(#xdata_field{values = [?OCCUPANT]}, field(<<"from">>, Fs)),
    ?assertMatch(#xdata_field{values = [Id]}, field(<<"challenge">>, Fs)),
    ?assertMatch(#xdata_field{values = [<<"join-1">>]}, field(<<"sid">>, Fs)),
    #xdata_field{label = Label} = field(<<"SHA-256">>, Fs),
    ?assertEqual(4, byte_size(Label)),
    ?assertEqual(false, field(<<"ocr">>, Fs)),
    ?assertEqual([], [O || #oob_x{} = O <- Els]),
    ?assertEqual([], [B || #bob_data{} = B <- Els]),
    ?assertEqual(nomatch, binary:match(Text, <<"http">>)).

%% The counter the clients' solvers find: hex sha256(From ++ Counter) ends
%% with the label.
solve(Prefix, Label) -> solve(Prefix, Label, 0).
solve(Prefix, Label, N) ->
    S = <<Prefix/binary, (integer_to_binary(N))/binary>>,
    Hex = str:to_hexlist(crypto:hash(sha256, S)),
    case binary:part(Hex, byte_size(Hex) - byte_size(Label), byte_size(Label)) of
	Label -> S;
	_ -> solve(Prefix, Label, N + 1)
    end.

answer(Id, Solution) ->
    Fs = captcha_form:encode([{from, jid:decode(?OCCUPANT)}, {challenge, Id},
			      {sid, <<"join-1">>}, {'SHA-256', Solution}],
			     <<"en">>, [challenge]),
    #xcaptcha{xdata = #xdata{type = submit, fields = Fs}}.

callback() ->
    receive {Result, Args} -> {Result, Args} after 1000 -> timeout end.

solved() ->
    {Id, _, Els} = create(),
    #xdata_field{label = Label} = field(<<"SHA-256">>, form(Els)),
    ?assertEqual(ok, ejabberd_captcha:process_reply(answer(Id, solve(?OCCUPANT, Label)))),
    ?assertEqual({captcha_succeed, jid:decode(?USER)}, callback()),
    ?assertEqual({error, not_found},
		 ejabberd_captcha:process_reply(answer(Id, solve(?OCCUPANT, Label)))).

wrong() ->
    {Id, _, Els} = create(),
    #xdata_field{label = Label} = field(<<"SHA-256">>, form(Els)),
    %% a valid proof for another prefix (the room's bare JID) is refused
    ?assertEqual({error, bad_match}, ejabberd_captcha:process_reply(answer(Id, solve(?ROOM, Label)))),
    ?assertEqual({captcha_failed, jid:decode(?USER)}, callback()),
    ?assertEqual({error, not_found}, ejabberd_captcha:process_reply(answer(Id, <<"x">>))).

register_form() ->
    {ok, [#xdata{fields = Fs} | _]} =
	ejabberd_captcha:create_captcha_x(<<"r1">>, jid:decode(<<"example.com">>), <<"en">>,
					  undefined, #xdata{type = form, fields = []}),
    ?assertMatch(#xdata_field{values = [<<"example.com">>]}, field(<<"from">>, Fs)),
    ?assertMatch(#xdata_field{label = <<_:4/binary>>}, field(<<"SHA-256">>, Fs)).
