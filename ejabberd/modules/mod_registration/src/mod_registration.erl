%%% mod_registration: who may make an account in an app (XEP-0077), as
%%% `make env` REGISTRATION says on every server.
%%%
%%% The accounts are made by mod_register and, with an invitation, by
%%% mod_invites. Their own options cannot say "by invitation only":
%%% mod_register's access and ip_access hold for the invited too. So this
%%% stands before both and looks at a stream without an invitation:
%%%
%%%   ways: [open]     everybody, by a name and a password
%%%   ways: [...]      by any of them; who has one is not asked for another
%%%     invite         who has none and no other way gets a sentence
%%%     captcha        mod_register's form with the proof of work
%%%     lan            from the networks `lan`: a name and a password
%%%
%%% (closed is `access: none` in mod_register and no way here.)
%%%
%%% Never lan: the loopback, a link-local address, the networks `not_lan` (the
%%% entry point's: those the container is connected to, from where everybody
%%% arrives whose address the engine hides, own-networks.sh; and the host's and
%%% its router's addresses), a stream over the WebSocket or BOSH, which are
%%% made for proxies.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_registration).
-behaviour(gen_mod).

-export([start/2, stop/1, reload/3, depends/2, mod_opt_type/1, mod_options/1, mod_doc/0]).
-export([c2s_unauthenticated_packet/2]).

-include_lib("xmpp/include/xmpp.hrl").
-include("logger.hrl").
-include("mod_invites.hrl").

-ifdef(TEST).
-compile([export_all, nowarn_export_all]).
-endif.

%% Never lan, whatever the options say.
-define(NEVER, [{{127, 0, 0, 0}, 8}, {{169, 254, 0, 0}, 16}, {{0, 0, 0, 0}, 8},
		{{16#fe80, 0, 0, 0, 0, 0, 0, 0}, 10},
		{{0, 0, 0, 0, 0, 0, 0, 1}, 128}, {{0, 0, 0, 0, 0, 0, 0, 0}, 128}]).

%%--------------------------------------------------------------------
%% gen_mod
%%--------------------------------------------------------------------
start(_Host, _Opts) ->
    %% after mod_tombstones (5), which notes the name; before mod_invites (10)
    {ok, [{hook, c2s_unauthenticated_packet, c2s_unauthenticated_packet, 9}]}.

stop(_Host) ->
    ok.

reload(_Host, _NewOpts, _OldOpts) ->
    ok.

depends(_Host, _Opts) ->
    [{mod_register, hard}].

mod_opt_type(ways) -> econf:list(econf:enum([open, invite, captcha, lan]));
mod_opt_type(lan) -> econf:list(econf:ip_mask());
mod_opt_type(not_lan) -> econf:list(econf:ip_mask()).

mod_options(_Host) ->
    [{ways, [invite]},
     {lan, []},
     {not_lan, []}].

mod_doc() ->
    #{desc => ["Says who may register an account in band: by invitation, behind the CAPTCHA, from one's "
	       "own network, or everybody (ejabberd/modules/mod_registration)."],
      opts => [{ways, #{value => "[open | invite | captcha | lan, ...]",
			desc => "Any of them lets a person in. An empty list lets in nobody. The default is [invite]."}},
	       {lan, #{value => "[Network, ...]",
		       desc => "The networks of the way lan. The default is an empty list."}},
	       {not_lan, #{value => "[Network, ...]",
			   desc => "Addresses that are not of lan all the same. The default is an empty list."}}]}.

%%--------------------------------------------------------------------
%% The hook
%%--------------------------------------------------------------------
c2s_unauthenticated_packet(#{lserver := Host} = State, #iq{type = Type} = IQ) when Type == get; Type == set ->
    try {xmpp:try_subtag(IQ, #register{}), xmpp:try_subtag(IQ, #preauth{})} of
	{#register{} = R, _} ->
	    %% ejabberd goes on without a hook that crashed, and mod_register
	    %% might let in whom this would not
	    try
		case invited(Host, State) of
		    #{invite := _} = State1 -> State1;	% mod_invites' to judge
		    State1 -> registration(way(Host, State1), Host, State1, IQ, R)
		end
	    catch
		Class:Reason:Stack ->
		    ?ERROR_MSG("A registration is refused, whether it may be cannot be told: ~p",
			       [{Class, Reason, [setelement(3, F, arity(F)) || F <- Stack]}]),
		    refuse(State, Host, IQ, xmpp:err_internal_server_error())
	    end;
	{false, #preauth{}} when Type == set ->
	    case invites_count(Host) of
		true -> State;
		false ->
		    Text = <<"Invitations make no accounts on this server">>,
		    Err = xmpp:err_not_allowed(Text, IQ#iq.lang),
		    answer(State, Host, xmpp:make_error(xmpp:remove_subtag(IQ, #preauth{}), Err))
	    end;
	_ -> State
    catch
	_:{xmpp_codec, _} -> State	% mod_register answers it with an error
    end;
c2s_unauthenticated_packet(State, _Pkt) ->
    State.

%% (a stack's first line may have the arguments, a password among them)
arity(Frame) ->
    case element(3, Frame) of As when is_list(As) -> length(As); N -> N end.

registration(pass, _Host, State, _IQ, _R) ->
    State;
registration(plain, Host, State, #iq{type = get} = IQ, R) ->
    %% mod_register's form as for an invitation, which spares the CAPTCHA
    IQ1 = xmpp:set_from_to(xmpp:set_els(IQ, [R]), jid:make(<<>>), jid:make(Host)),
    Meta = (xmpp:get_meta(IQ1))#{pre_auth => true, pre_auth_captcha => false},
    answer(State, Host, mod_register:process_iq(xmpp:set_meta(IQ1, Meta)));
registration(plain, Host, #{ip := {Address, _}} = State, #iq{lang = Lang} = IQ,
	     #register{username = U, password = P, remove = false}) when is_binary(U), is_binary(P) ->
    case kept(Host, U) of
	true ->
	    refuse(State, Host, IQ, xmpp:err_not_allowed());
	false ->
	    case mod_register:try_register(U, Host, P, Address, mod_register, Lang) of
		ok -> answer(State, Host, xmpp:make_iq_result(IQ));
		{error, Err} -> refuse(State, Host, IQ, Err)
	    end
    end;
registration(plain, Host, State, IQ, _R) ->
    refuse(State, Host, IQ, xmpp:err_bad_request());
registration({refused, Text}, Host, State, #iq{lang = Lang} = IQ, _R) ->
    refuse(State, Host, IQ, xmpp:err_not_allowed(Text, Lang)).

refuse(State, Host, IQ, Err) ->
    answer(State, Host, xmpp:make_error(xmpp:remove_subtag(IQ, #register{}), Err)).

answer(State, Host, IQ) ->
    {stop, ejabberd_c2s:send(State, xmpp:set_from_to(IQ, jid:make(Host), undefined))}.

%% Whether an invitation keeps the name for somebody else.
kept(Host, User) ->
    gen_mod:is_loaded(Host, mod_invites) andalso mod_invites:is_reserved(Host, <<>>, User).

%%--------------------------------------------------------------------
%% Invitations
%%--------------------------------------------------------------------
invites_count(Host) ->
    Ways = gen_mod:get_module_opt(Host, ?MODULE, ways),
    lists:member(invite, Ways) orelse lists:member(open, Ways).

%% mod_invites asks whether an invitation counts when the stream shows it.
%% Asked again here, at the form and at its answer: one that does not any
%% more (used, or its inviter has made his number meanwhile) is taken off the
%% stream, which then goes the way of everybody without one.
invited(Host, #{invite := Invite} = State) ->
    case counts(Host, Invite) of
	true -> State;
	false -> maps:remove(invite, State)
    end;
invited(_Host, State) ->
    State.

counts(Host, #invite_token{token = Token, type = Type, inviter = {User, _}}) ->
    try mod_invites:is_token_valid(Host, Token) andalso
	     (User == <<>> orelse Type == reset_token orelse
		  (mod_invites:create_account_allowed(Host, jid:make(User, Host)) == ok andalso
		   (Type /= roster_only orelse mod_invites:is_not_max_invites_exceeded(User, Host))))
    catch
	_:not_found -> false
    end.

%%--------------------------------------------------------------------
%% Who comes in how
%%--------------------------------------------------------------------
way(Host, State) ->
    Ways = gen_mod:get_module_opt(Host, ?MODULE, ways),
    case lists:member(open, Ways) of
	true ->
	    pass;	% mod_register asks for no CAPTCHA then
	false ->
	    case lists:member(lan, Ways) andalso from_lan(Host, State) of
		true -> plain;
		false ->
		    case lists:member(captcha, Ways) of
			true -> pass;
			false -> {refused, refusal(Ways)}
		    end
	    end
    end.

refusal([]) ->
    <<"Registration is closed on this server">>;
refusal(Ways) ->
    case {lists:member(invite, Ways), lists:member(lan, Ways)} of
	{true, true} -> <<"Registration on this server is by invitation, or from its own network">>;
	{true, false} -> <<"Registration on this server is by invitation only">>;
	{false, _} -> <<"Registration on this server is from its own network only">>
    end.

from_lan(Host, #{ip := {Address, _}} = State) ->
    IP = unmapped(Address),
    direct(State)
	andalso within(IP, gen_mod:get_module_opt(Host, ?MODULE, lan))
	andalso not within(IP, ?NEVER ++ gen_mod:get_module_opt(Host, ?MODULE, not_lan)).

direct(State) ->
    lists:member(xmpp_stream_in:get_transport(State), [tcp, tls, tcp_zlib, tls_zlib]).

within(IP, Networks) ->
    lists:any(fun({Net, Mask}) -> misc:match_ip_mask(IP, Net, Mask) end, Networks).

%% An IPv4 address written as an IPv6 one is that address.
unmapped({0, 0, 0, 0, 0, 16#ffff, A, B}) ->
    {A bsr 8, A band 255, B bsr 8, B band 255};
unmapped(IP) ->
    IP.
