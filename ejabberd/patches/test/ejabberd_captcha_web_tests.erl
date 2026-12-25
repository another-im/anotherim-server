%%% The patched ejabberd_captcha and mod_register_web
%%% (../ejabberd-captcha-pow-web.patch) on an ejabberd started in this node
%%% with captcha_pow, no captcha_cmd and captcha_url set: the challenge's web
%%% page solves the proof of work in the browser and sends the counter, which
%%% completes the challenge as the in-band answer does (a room's join, a
%%% stranger's subscription request) and registers an account on
%%% mod_register_web's page; a wrong counter, an expired challenge and a
%%% replay are refused.
-module(ejabberd_captcha_web_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include("ejabberd_http.hrl").

-define(URL, <<"https://example.com:5443/captcha">>).
-define(ROOM, <<"room@conference.example.com">>).
-define(OCCUPANT, <<"room@conference.example.com/nick">>).
-define(USER, <<"user@example.com/res">>).
-define(IP, {{192, 0, 2, 7}, 40000}).

ejabberd_test_() ->
    {setup, fun() -> test_runner:start_ejabberd(?MODULE) end, fun test_runner:stop_ejabberd/1,
     fun(_) ->
	     [{timeout, 60, {Name, F}}
	      || {Name, F} <- [{"the challenge names its web page", fun challenge_url/0},
			       {"the page carries the proof of work and its solver", fun page/0},
			       {"the page's counter calls the room back, once", fun solved/0},
			       {"a wrong counter fails, once", fun wrong/0},
			       {"an expired challenge has no page and takes no counter", fun expired/0},
			       {"a stranger's subscription goes on once solved", fun stranger/0},
			       {"the registration form names the page, which only shows the answer",
				fun register_form/0},
			       {"a page without the proof of work is unchanged", fun plain_output/0},
			       {"mod_register_web asks for the proof of work", fun register_page/0},
			       {"mod_register_web registers with the counter only", fun register/0},
			       {"mod_register_web refuses no counter, a wrong one, a replay",
				fun register_refused/0},
			       {"mod_register_web asked for by a name that is no virtual host",
				fun register_other_name/0}]]
     end}.

%% What mod_muc_room does for a join (as in ejabberd_captcha_pow_tests).
create() ->
    {ok, Id, Body, Els} = ejabberd_captcha:create_captcha(
			    <<"join-1">>, jid:decode(?ROOM), jid:decode(?OCCUPANT),
			    <<"en">>, {<<"user">>, <<"example.com">>}, jid:decode(?USER)),
    {Id, Body, Els}.

label(Els) ->
    [#xcaptcha{xdata = #xdata{fields = Fs}}] = [C || #xcaptcha{} = C <- Els],
    #xdata_field{label = Label} = lists:keyfind(<<"SHA-256">>, #xdata_field.var, Fs),
    Label.

%% The counter the page's script finds: hex sha256(Prefix ++ Counter) ends
%% with the label.
counter(Prefix, Label) -> counter(Prefix, Label, 0).
counter(Prefix, Label, N) ->
    C = integer_to_binary(N),
    Hex = str:to_hexlist(crypto:hash(sha256, <<Prefix/binary, C/binary>>)),
    case binary:part(Hex, byte_size(Hex) - byte_size(Label), byte_size(Label)) of
	Label -> C;
	_ -> counter(Prefix, Label, N + 1)
    end.

get_page(Id) ->
    ejabberd_captcha:process([], #request{method = 'GET', path = [<<"captcha">>, Id],
					  ip = ?IP}).

post(Id, Q) ->
    ejabberd_captcha:process([], #request{method = 'POST', path = [<<"captcha">>, Id],
					  q = Q, ip = ?IP}).

callback() ->
    receive {Result, Args} -> {Result, Args} after 1000 -> timeout end.

challenge_url() ->
    {Id, [#text{data = Text}], Els} = create(),
    URL = <<?URL/binary, "/", Id/binary>>,
    ?assertEqual([#oob_x{url = URL}], [O || #oob_x{} = O <- Els]),
    ?assertNotEqual(nomatch, binary:match(Text, URL)),
    ?assertEqual([], [B || #bob_data{} = B <- Els]),
    ?assertEqual(4, byte_size(label(Els))),
    %% and in the form's instructions, for a client that shows the form alone
    [#xcaptcha{xdata = #xdata{instructions = [Instr]}}] = [C || #xcaptcha{} = C <- Els],
    ?assertNotEqual(nomatch, binary:match(Instr, URL)).

page() ->
    {Id, _, Els} = create(),
    Label = label(Els),
    {200, Headers, Html} = get_page(Id),
    ?assertEqual(<<"text/html; charset=utf-8">>, proplists:get_value(<<"Content-Type">>, Headers)),
    ?assertEqual(<<"no-store">>, proplists:get_value(<<"Cache-Control">>, Headers)),
    ?assertEqual(<<"no-referrer">>, proplists:get_value(<<"Referrer-Policy">>, Headers)),
    CSP = proplists:get_value(<<"Content-Security-Policy">>, Headers),
    ?assertMatch(<<"<!DOCTYPE html>\n", _/binary>>, Html),
    %% the script in the page is the one the policy names, nothing else runs
    [_, Rest] = binary:split(Html, <<"<script>">>),
    [Script, _] = binary:split(Rest, <<"</script>">>),
    Hash = base64:encode(crypto:hash(sha256, Script)),
    ?assertNotEqual(nomatch, binary:match(CSP, <<"script-src 'sha256-", Hash/binary, "';">>)),
    ?assertNotEqual(nomatch, binary:match(CSP, <<"default-src 'none'">>)),
    ?assertNotEqual(nomatch, binary:match(CSP, <<"form-action 'self' https://example.com:5443">>)),
    ?assertEqual(nomatch, binary:match(CSP, <<"unsafe-eval">>)),
    ?assertEqual(1, length(binary:matches(Html, <<"<script">>))),
    ?assertEqual(nomatch, binary:match(Html, <<"/*pow*/">>)),
    ?assertNotEqual(nomatch, binary:match(Script, <<"crypto.subtle">>)),
    %% the binding and the label as the in-band form has them
    ?assertNotEqual(nomatch, binary:match(Html, <<"data-prefix='", ?OCCUPANT/binary, "'">>)),
    ?assertNotEqual(nomatch, binary:match(Html, <<"data-label='", Label/binary, "'">>)),
    ?assertNotEqual(nomatch, binary:match(Html, <<"data-submit='show'">>)),
    %% the answer shown to be copied, and sent from the page for the room
    ?assertNotEqual(nomatch, binary:match(Html, <<"id='pow-answer'">>)),
    ?assertNotEqual(nomatch, binary:match(Html, <<"id='pow-copy'">>)),
    ?assertNotEqual(nomatch, binary:match(Html, <<"id='pow-send'">>)),
    ?assertNotEqual(nomatch, binary:match(Html, <<"action='", Id/binary, "'">>)),
    ?assertNotEqual(nomatch, binary:match(Html, <<"<progress id='pow-progress'></progress>">>)),
    ?assertNotEqual(nomatch, binary:match(Html, <<"name='viewport'">>)),
    %% no image without captcha_cmd
    ?assertEqual(nomatch, binary:match(Html, <<"<img">>)),
    ?assertMatch({404, _, _},
		 ejabberd_captcha:process([], #request{method = 'GET', ip = ?IP,
						       path = [<<"captcha">>, Id, <<"image">>]})),
    post(Id, [{<<"counter">>, counter(?OCCUPANT, Label)}]),
    ?assertEqual({captcha_succeed, jid:decode(?USER)}, callback()).

solved() ->
    {Id, _, Els} = create(),
    C = counter(?OCCUPANT, label(Els)),
    #xmlel{} = Page = post(Id, [{<<"id">>, Id}, {<<"counter">>, C}]),
    ?assertNotEqual(nomatch, binary:match(fxml:element_to_binary(Page), <<"The CAPTCHA is valid.">>)),
    ?assertEqual({captcha_succeed, jid:decode(?USER)}, callback()),
    %% a replay: the challenge is gone
    ?assertMatch({404, _, _}, post(Id, [{<<"counter">>, C}])),
    ?assertMatch({404, _, _}, get_page(Id)),
    ?assertEqual(timeout, callback()).

wrong() ->
    {Id, _, Els} = create(),
    Label = label(Els),
    %% a counter for another binding (the room's bare JID) is wrong here
    ?assertMatch({401, _, _}, post(Id, [{<<"counter">>, counter(?ROOM, Label)}])),
    ?assertEqual({captcha_failed, jid:decode(?USER)}, callback()),
    ?assertMatch({404, _, _}, post(Id, [{<<"counter">>, counter(?OCCUPANT, Label)}])),
    ?assertEqual(timeout, callback()),
    ?assertMatch({404, _, _}, post(<<"no-such-id">>, [{<<"counter">>, <<"1">>}])).

expired() ->
    {Id, _, Els} = create(),
    C = counter(?OCCUPANT, label(Els)),
    %% what the challenge's timer sends at the end of its lifetime
    ejabberd_captcha ! {remove_id, Id},
    ?assertEqual({captcha_failed, jid:decode(?USER)}, callback()),
    ?assertMatch({404, _, _}, get_page(Id)),
    ?assertMatch({404, _, _}, post(Id, [{<<"counter">>, C}])),
    ?assertEqual(timeout, callback()).

%% What mod_block_strangers does for a stranger's subscription request:
%% create_captcha(SID, the user's bare JID, the stranger's, ..., a fun).
stranger() ->
    Self = self(),
    Stranger = <<"stranger@example.net">>,
    {ok, Id, [#text{data = Text}], Els} =
	ejabberd_captcha:create_captcha(
	  <<"sub-1">>, jid:decode(<<"user@example.com">>), jid:decode(Stranger), <<"en">>,
	  {<<"stranger">>, <<"example.net">>}, fun(Res) -> Self ! {stranger, Res} end),
    ?assertNotEqual(nomatch, binary:match(Text, <<?URL/binary, "/", Id/binary>>)),
    {200, _, Html} = get_page(Id),
    ?assertNotEqual(nomatch, binary:match(Html, <<"id='pow-send'">>)),
    ?assertMatch(#xmlel{}, post(Id, [{<<"counter">>, counter(Stranger, label(Els))}])),
    ?assertEqual({stranger, captcha_succeed}, receive {stranger, R} -> {stranger, R} after 1000 -> timeout end).

%% The in-band registration form (mod_register's create_captcha_x/5): its
%% instructions name the page, whose answer the client's own submit carries;
%% the page sends nothing itself (the challenge calls nothing back).
register_form() ->
    {ok, [#xdata{fields = Fs, instructions = Instr} | _]} =
	ejabberd_captcha:create_captcha_x(<<"r1">>, jid:decode(<<"example.com">>), <<"en">>,
					  undefined, #xdata{type = form, fields = [],
							    instructions = [<<"Choose">>]}),
    #xdata_field{values = [Id]} = lists:keyfind(<<"challenge">>, #xdata_field.var, Fs),
    %% the page first: a client that shows one <instructions/> shows that one
    ?assertMatch([_, <<"Choose">>], Instr),
    ?assertNotEqual(nomatch, binary:match(hd(Instr), <<?URL/binary, "/", Id/binary>>)),
    {200, _, Html} = get_page(Id),
    ?assertNotEqual(nomatch, binary:match(Html, <<"id='pow-answer'">>)),
    ?assertEqual(nomatch, binary:match(Html, <<"id='pow-send'">>)),
    ?assertNotEqual(nomatch, binary:match(Html, <<"data-prefix='example.com'">>)).

plain_output() ->
    El = ejabberd_web:make_xhtml([#xmlel{name = <<"p">>, children = [{xmlcdata, <<"x">>}]}]),
    ?assertEqual({200, [{<<"Server">>, <<"ejabberd">>}], El},
		 ejabberd_captcha:html_output(200, [{<<"Server">>, <<"ejabberd">>}], El)).

register_req(Method, Q) ->
    register_req(Method, Q, <<"example.com">>).
register_req(Method, Q, Host) ->
    mod_register_web:process([<<"new">>],
			     #request{method = Method, path = [<<"register">>, <<"new">>],
				      raw_path = <<"/register/new/">>, q = Q, ip = ?IP,
				      host = Host, lang = <<"en">>}).

%% The register page's proof of work: its challenge id and label.
register_page() ->
    {200, Headers, Html} = register_req('GET', []),
    ?assertNotEqual(undefined, proplists:get_value(<<"Content-Security-Policy">>, Headers)),
    ?assertNotEqual(nomatch, binary:match(Html, <<"data-submit='wait'">>)),
    ?assertNotEqual(nomatch, binary:match(Html, <<"name='counter'">>)),
    ?assertNotEqual(nomatch, binary:match(Html, <<"name='username'">>)),
    ?assertEqual(nomatch, binary:match(Html, <<"<img">>)),
    ?assertEqual(nomatch, binary:match(Html, <<"name='key'">>)).

register_challenge() ->
    {200, _, Html} = register_req('GET', []),
    {match, [Id]} = re:run(Html, <<"name='id' value='([A-Za-z0-9]+)'">>,
			   [{capture, all_but_first, binary}]),
    {match, [Prefix]} = re:run(Html, <<"data-prefix='([^']+)'">>, [{capture, all_but_first, binary}]),
    {match, [Label]} = re:run(Html, <<"data-label='([0-9a-f]+)'">>, [{capture, all_but_first, binary}]),
    {Id, counter(Prefix, Label)}.

form(User, Id, Counter) ->
    [{<<"username">>, User}, {<<"host">>, <<"example.com">>},
     {<<"password">>, <<"secret-pw-1">>}, {<<"password2">>, <<"secret-pw-1">>}]
	++ [{<<"id">>, Id} || Id /= false] ++ [{<<"counter">>, Counter} || Counter /= false].

register() ->
    {Id, C} = register_challenge(),
    ?assertMatch({200, _, _}, register_req('POST', form(<<"webuser">>, Id, C))),
    ?assert(ejabberd_auth:user_exists(<<"webuser">>, <<"example.com">>)).

%% (../ejabberd-register-web-host.patch: 26.12 crashed on both)
register_other_name() ->
    {200, _, Html} = register_req('GET', [], <<"www.example.org">>),
    ?assertNotEqual(nomatch, binary:match(Html, <<"name='counter'">>)),
    Form = lists:keyreplace(<<"host">>, 1, form(<<"nohost">>, false, false), {<<"host">>, <<"www.example.org">>}),
    ?assertMatch({404, _, _}, register_req('POST', Form, <<"www.example.org">>)).

register_refused() ->
    %% no answer at all: with captcha_pow the form is not enough
    ?assertMatch({404, _, _}, register_req('POST', form(<<"nopow">>, false, false))),
    ?assertNot(ejabberd_auth:user_exists(<<"nopow">>, <<"example.com">>)),
    %% a wrong counter
    {Id, C} = register_challenge(),
    Wrong = integer_to_binary(binary_to_integer(C) + 1),
    ?assertMatch({404, _, _}, register_req('POST', form(<<"wrongpow">>, Id, Wrong))),
    ?assertNot(ejabberd_auth:user_exists(<<"wrongpow">>, <<"example.com">>)),
    %% the right one once the challenge failed: it is gone
    ?assertMatch({404, _, _}, register_req('POST', form(<<"wrongpow">>, Id, C))),
    ?assertNot(ejabberd_auth:user_exists(<<"wrongpow">>, <<"example.com">>)),
    %% a replay of a used one
    {Id2, C2} = register_challenge(),
    ?assertMatch({200, _, _}, register_req('POST', form(<<"once">>, Id2, C2))),
    ?assertMatch({404, _, _}, register_req('POST', form(<<"twice">>, Id2, C2))),
    ?assertNot(ejabberd_auth:user_exists(<<"twice">>, <<"example.com">>)),
    %% mismatched passwords use the challenge up
    {Id3, C3} = register_challenge(),
    Q = lists:keyreplace(<<"password2">>, 1, form(<<"mismatch">>, Id3, C3),
			 {<<"password2">>, <<"other">>}),
    ?assertMatch({404, _, _}, register_req('POST', Q)),
    ?assertMatch({404, _, _}, register_req('POST', form(<<"mismatch">>, Id3, C3))).
