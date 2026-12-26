%%% mod_message_bounds: a limit on the size and structure of a message.
%%%
%%% A <message/> from a client, another server or a component is refused
%%% when it is larger than max_size bytes, holds more than max_elements
%%% elements, or as many attributes, or is nested deeper than max_depth
%%% levels. Its sender gets <policy-violation/> (type modify) with nothing of
%%% the message in it; a message of type error is dropped without an answer.
%%% The stream stays: a listener's own max_stanza_size, which ends it, is a
%%% limit apart. The same holds for
%%%
%%%   - a <presence/>, which is dropped without an answer;
%%%   - an iq that publishes to a node (XEP-0060, a component's as the user by
%%%     XEP-0356 too), which becomes a message to others: its depth and
%%%     twice the elements and attributes (a sticker pack), not its size;
%%%   - any other iq: its depth alone. None is answered but a get or a set.
%%%
%%% It is looked at where it comes in (user_send_packet, s2s_receive_packet,
%%% component_send_packet), before the archive, the offline store, carbons,
%%% push, the roster and the rooms. What the server makes itself (an
%%% account's archive results, carbons, PEP's events) is not looked at.
%%% Another server and a component have a margin over a client (?MORE_*): a
%%% room there adds its own to a member's message.
%%%
%%% Counted: every element, the stanza too, which is level 1. The size is
%%% the stanza's as XML, with the from the server stamps, whatever wraps the
%%% message; but
%%%
%%%   - a pubsub event is held to what is published where it is the content:
%%%     no <body/> and no <encrypted/> beside it; what else is beside it, to
%%%     no more elements than any message;
%%%   - the size of MUC/Sub's event and of a carbon is that of the message
%%%     inside;
%%%   - in these the rest, what is beside the content, is held to max_size too.
%%%
%%% What an archive sends to who asked it (XEP-0313, from another server or a
%%% component) is not refused: a <result/>, alone or with hints not to keep
%%% it, from an address without a resource to a session that is there, or to
%%% one of another server. Past a bound it is passed on with <no-store/> and
%%% <no-copy/> (XEP-0334), so that it is kept nowhere and copied to nobody.
%%% Its depth is held to the bound all the same.
%%%
%%% These hooks come before every other one, since another module's refusal
%%% may repeat the stanza. A stanza that cannot be decoded, or comes before
%%% the session, reaches none of them, and ejabberd may answer it with all
%%% that is in it: nested too deeply it ends the stream instead, with
%%% <policy-violation/> (c2s_handle_recv, s2s_in_handle_recv,
%%% s2s_out_handle_recv; a component's stream has no such hook).
%%%
%%% What comes in by another way than a stream, an account from a file, is
%%% asked about: within/3, check/3.
%%%
%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
-module(mod_message_bounds).
-behaviour(gen_mod).

-export([start/2, stop/1, reload/3, depends/2, mod_opt_type/1, mod_options/1, mod_doc/0]).
-export([user_send_packet/1, s2s_receive_packet/1, component_send_packet/1]).
-export([c2s_handle_recv/3, s2s_in_handle_recv/3, s2s_out_handle_recv/3]).
-export([within/3, check/3]).

-include_lib("xmpp/include/xmpp.hrl").
-include("logger.hrl").

-ifdef(TEST).
-compile([export_all, nowarn_export_all]).
-endif.

-define(TEXT, <<"The message is too large">>).
-define(TOO_DEEP, <<"nested too deeply">>).
%% The margin of another server and of a component.
-define(MORE_SIZE, 4096).
-define(MORE_ELEMENTS, 64).
-define(MORE_DEPTH, 8).
%% The most lines a minute in the log.
-define(LINES, 5).

%%--------------------------------------------------------------------
%% gen_mod
%%--------------------------------------------------------------------
start(_Host, _Opts) ->
    persistent_term:get(?MODULE, none) /= none orelse persistent_term:put(?MODULE, counters:new(2, [])),
    {ok, [{hook, user_send_packet, user_send_packet, -1},	% before mod_guests' fence (0)
	  {hook, s2s_receive_packet, s2s_receive_packet, -1},
	  {hook, component_send_packet, component_send_packet, -1, global},
	  {hook, c2s_handle_recv, c2s_handle_recv, -1},
	  {hook, s2s_in_handle_recv, s2s_in_handle_recv, -1},
	  {hook, s2s_out_handle_recv, s2s_out_handle_recv, -1}]}.

stop(_Host) ->
    ok.

reload(_Host, _NewOpts, _OldOpts) ->
    ok.

depends(_Host, _Opts) ->
    [].

mod_opt_type(max_size) -> econf:non_neg_int();
mod_opt_type(max_elements) -> econf:non_neg_int();
mod_opt_type(max_depth) -> econf:non_neg_int().

mod_options(_Host) ->
    [{max_size, 262144},
     {max_elements, 4096},
     {max_depth, 64}].

mod_doc() ->
    #{desc => ["Refuses a message that is too large or has too many or too deeply nested elements "
	       "(ejabberd/modules/mod_message_bounds)."],
      opts => [{max_size, #{value => "Bytes",
			    desc => "The most bytes of a message as XML; 0 is no limit. The default is 262144."}},
	       {max_elements, #{value => "Number",
				desc => "The most elements in a message, and the most attributes; 0 is no limit. The default is 4096."}},
	       {max_depth, #{value => "Number",
			     desc => "The most levels of nesting; 0 is no limit. The default is 64."}}]}.

%%--------------------------------------------------------------------
%% The hooks
%%--------------------------------------------------------------------
user_send_packet({Pkt, #{lserver := Host} = State} = Acc) when ?is_stanza(Pkt) ->
    judge(Host, client, Acc, fun(Err) -> ejabberd_c2s:send(State, Err) end);
user_send_packet(Acc) ->
    Acc.

s2s_receive_packet({Pkt, State} = Acc) when ?is_stanza(Pkt) ->
    judge(host(xmpp:get_to(Pkt)), server, Acc, fun(Err) -> ejabberd_router:route(Err), State end);
s2s_receive_packet(Acc) ->
    Acc.

component_send_packet({Pkt, State} = Acc) when ?is_stanza(Pkt) ->
    judge(host(xmpp:get_from(Pkt)), component, Acc, fun(Err) -> ejabberd_router:route(Err), State end);
component_send_packet(Acc) ->
    Acc.

c2s_handle_recv(#{lserver := Host} = State, El, Pkt) ->
    recv(Host, client, El, Pkt, State, fun(Err) -> ejabberd_c2s:send(State, Err) end).

s2s_in_handle_recv(#{server_host := Host} = State, El, Pkt) ->
    recv(Host, server, El, Pkt, State, fun(Err) -> ejabberd_s2s_in:send(State, Err) end).

s2s_out_handle_recv(#{server_host := Host} = State, El, Pkt) ->
    recv(Host, server, El, Pkt, State, fun(Err) -> ejabberd_s2s_out:send(State, Err) end).

recv(Host, Source, El, Pkt, State, Send) ->
    case is_tuple(Pkt) andalso element(1, Pkt) == error orelse maps:get(stream_state, State, undefined) /= established of
	true -> undecoded(Host, Source, El, State, Send);
	false -> State
    end.

undecoded(Host, Source, El, State, Send) ->
    case gen_mod:is_loaded(Host, ?MODULE) andalso xmpp:is_stanza(El) andalso too_deep(El, bounds(Host, Source)) of
	true -> {stop, Send(xmpp:serr_policy_violation(?TEXT, ejabberd_option:language(Host)))};
	false -> State
    end.

judge(Host, Source, {Pkt, State}, Send) ->
    case verdict(Host, Source, Pkt) of
	{pass, Pkt1} -> {Pkt1, State};
	refused -> {stop, {drop, answer(Pkt, Send, State)}}
    end.

%% The host whose settings hold for an address of this server's or of a component's.
host(#jid{lserver = Domain}) ->
    try ejabberd_router:host_of_route(Domain)
    catch _:_ -> ejabberd_config:get_myname()
    end.

%% Passed on, perhaps with a hint not to keep it, or refused; passed on on a
%% host without the module (component_send_packet is every host's).
verdict(Host, Source, Pkt) ->
    case gen_mod:is_loaded(Host, ?MODULE) andalso kind(Pkt) of
	false ->
	    {pass, Pkt};
	Kind ->
	    El = xmpp:encode(Pkt),
	    Bounds = bounds(Host, Source),
	    case check(Kind, El, Bounds) of
		ok ->
		    {pass, Pkt};
		Why ->
		    case Source /= client andalso is_archive_result(Pkt, El) andalso not too_deep(El, Bounds) of
			true -> {pass, not_kept(Pkt)};
			false -> log(Pkt, Why), refused
		    end
	    end
    end.

%% What a stanza is held to.
kind(#message{}) -> message;
kind(#presence{}) -> presence;
kind(#iq{type = set} = IQ) ->
    case publishes(xmpp:encode(IQ)) of
	true -> publish;
	false -> iq
    end;
kind(#iq{}) -> iq.

publishes(#xmlel{children = Els}) ->
    lists:any(fun(#xmlel{name = <<"pubsub">>, children = C}) -> lists:keymember(<<"publish">>, #xmlel.name, C);
		 (#xmlel{name = <<"privileged_iq">>, children = C}) -> lists:any(fun publishes/1, [E || #xmlel{} = E <- C]);
		 (_) -> false
	      end, Els).

bounds(Host, Source) ->
    Opts = gen_mod:get_module_opts(Host, ?MODULE),
    More = fun(_) when Source == client -> 0; (N) -> N end,
    Elements = case gen_mod:get_opt(max_elements, Opts) of 0 -> infinity; Most -> {Most, More(?MORE_ELEMENTS)} end,
    [bound(gen_mod:get_opt(max_size, Opts), More(?MORE_SIZE)), Elements,
     bound(gen_mod:get_opt(max_depth, Opts), More(?MORE_DEPTH))].

log(Pkt, Why) ->
    case log_line(erlang:system_time(second) div 60) of
	false ->
	    ok;
	{true, More} ->
	    More > 0 andalso ?INFO_MSG("~b more messages were refused, not in this log", [More]),
	    ?INFO_MSG("A ~ts from ~ts to ~ts is refused: ~ts",
		      [element(1, Pkt), jid:encode(xmpp:get_from(Pkt)), to(xmpp:get_to(Pkt)), Why])
    end.

%% ?LINES times {true, 0} in a MINUTE, then false; {true, N} at the first of a
%% later one, N the lines left out. Two processes at once may cost a line.
log_line(Minute) ->
    C = persistent_term:get(?MODULE),
    case counters:get(C, 1) of
	Minute ->
	    counters:add(C, 2, 1),
	    counters:get(C, 2) =< ?LINES andalso {true, 0};
	_ ->
	    More = max(0, counters:get(C, 2) - ?LINES),
	    counters:put(C, 1, Minute),
	    counters:put(C, 2, 1),
	    {true, More}
    end.

to(undefined) -> <<"itself">>;
to(To) -> jid:encode(To).

%% 0 is no limit; an atom is greater than any number.
bound(0, _More) -> infinity;
bound(N, More) -> N + More.

%% None to an error, to an iq's answer and to a presence; else one with nothing of the stanza
%% but its id.
answer(#message{type = error}, _Send, State) ->
    State;
answer(#presence{}, _Send, State) ->
    State;
answer(#iq{type = Type}, _Send, State) when Type == result; Type == error ->
    State;
answer(#message{id = Id, from = From, to = To, lang = Lang}, Send, _State) ->
    Send(#message{type = error, id = Id, from = answers(From, To), to = From, sub_els = error_els(Lang)});
answer(#iq{id = Id, from = From, to = To, lang = Lang}, Send, _State) ->
    Send(#iq{type = error, id = Id, from = answers(From, To), to = From, sub_els = error_els(Lang)}).

answers(From, undefined) -> jid:remove_resource(From);
answers(_From, To) -> To.

%% not <not-acceptable/>, which a room answers who is not in it (XEP-0045)
error_els(Lang) -> [xmpp:err_policy_violation(?TEXT, Lang)].

not_kept(#message{sub_els = Els} = Msg) ->
    There = [El || #xmlel{} = El <- (xmpp:encode(Msg))#xmlel.children],
    Msg#message{sub_els = Els ++ [#hint{type = Type} || Type <- ['no-store', 'no-copy'],
							 not lists:any(fun(El) -> is_hint(El, [atom_to_binary(Type)]) end, There)]}.

%%--------------------------------------------------------------------
%% The bounds
%%--------------------------------------------------------------------
%% Whether another server might have sent it: Kind is message, or publish for
%% an item of a node. Always, on a host without the module.
within(Host, Kind, El) ->
    not gen_mod:is_loaded(Host, ?MODULE) orelse check(Kind, El, bounds(Host, server)) == ok.

%% ok, or which bound the stanza is past. One pass over the elements, which
%% ends at the bound.
check(Kind, El, [Size, Elements, Depth]) ->
    try structure(Kind, El, Elements, Depth) of
	_ ->
	    case Size == infinity orelse Kind == publish orelse Kind == iq orelse size_of(El) =< Size
		orelse Kind == message andalso fits(El, Size) of
		true -> ok;
		false -> <<"too large">>
	    end
    catch throw:Why -> Why
    end.

structure(Kind, El, Elements, Depth) when Kind == iq; Elements == infinity ->
    count(El, infinity, Depth);
structure(publish, El, {Most, More}, Depth) ->
    count(El, 2 * Most + More, Depth);
structure(Kind, El, {Most, More}, Depth) ->
    try count(El, Most + More, Depth)
    catch throw:Why when Kind == message ->
	    case content(El) of
		{event, Event} ->
		    count(El#xmlel{children = lists:delete(Event, El#xmlel.children)}, Most + More, Depth),
		    count(El, 2 * Most + More, Depth);
		_ ->
		    throw(Why)
	    end
    end.

too_deep(El, [_, _, Depth]) ->
    try count(El, infinity, Depth) of _ -> false catch throw:?TOO_DEEP -> true end.

count(El, Elements, Depth) ->
    count([El], 1, {0, 0}, Elements, Depth).

count([#xmlel{attrs = Attrs, children = Els} | T], Level, {N, A}, Elements, Depth) ->
    A1 = A + length(Attrs),
    if Level > Depth -> throw(?TOO_DEEP);
       N >= Elements -> throw(<<"too many elements">>);
       A1 > Elements -> throw(<<"too many attributes">>);
       true -> count(T, Level, count(Els, Level + 1, {N + 1, A1}, Elements, Depth), Elements, Depth)
    end;
count([_ | T], Level, Counted, Elements, Depth) ->
    count(T, Level, Counted, Elements, Depth);
count([], _Level, Counted, _Elements, _Depth) ->
    Counted.

fits(El, Max) ->
    Size = size_of(El),
    Size =< Max orelse
	case content(El) of
	    {event, Event} -> Size - size_of(Event) =< Max;
	    {message, Inner} -> Size - size_of(Inner) =< Max andalso fits(Inner, Max);
	    none -> false
	end.

size_of(El) ->
    byte_size(fxml:element_to_binary(El)).

%% What a message is about, when it is not its own text: a pubsub event, or
%% the message a carbon or MUC/Sub's event holds.
content(El) ->
    case is_plain(El) of
	true ->
	    none;
	false ->
	    Event = fxml:get_subtag_with_xmlns(El, <<"event">>, ?NS_PUBSUB_EVENT),
	    Carbon = carbon(El),
	    if Carbon /= false -> {message, Carbon};
	       Event /= false ->
		    case [M || #xmlel{name = <<"items">>, children = Items} <- Event#xmlel.children,
			       #xmlel{name = <<"item">>, children = Item} <- Items,
			       #xmlel{name = <<"message">>} = M <- Item] of
			[M | _] -> {message, M};
			[] -> {event, Event}
		    end;
	       true -> none
	    end
    end.

carbon(El) ->
    case [M || Name <- [<<"received">>, <<"sent">>],
	       #xmlel{children = Els} <- [fxml:get_subtag_with_xmlns(El, Name, ?NS_CARBONS_2)],
	       #xmlel{name = <<"forwarded">>, children = Forwarded} <- Els,
	       #xmlel{name = <<"message">>} = M <- Forwarded] of
	[M | _] -> M;
	[] -> false
    end.

is_plain(#xmlel{children = Els}) ->
    lists:any(fun(#xmlel{name = Name}) -> Name == <<"body">> orelse Name == <<"encrypted">>;
		 (_) -> false
	      end, Els).

%% What an archive sends to who asked it, and nothing that only looks like it.
is_archive_result(#message{from = #jid{lresource = <<>>}, to = #jid{lresource = R} = To}, #xmlel{children = Els}) when R /= <<>> ->
    case [El || #xmlel{} = El <- Els, not is_hint(El, [<<"no-store">>, <<"no-copy">>, <<"no-permanent-store">>])] of
	[#xmlel{name = <<"result">>} = El] -> fxml:get_tag_attr_s(<<"xmlns">>, El) == ?NS_MAM_2 andalso may_have_asked(To);
	_ -> false
    end;
is_archive_result(_Pkt, _El) ->
    false.

%% A session of an account here, or an address elsewhere, of which its own
%% server knows. To a resource that is not there the message would go to the
%% account's others, to a room here to an occupant.
may_have_asked(#jid{luser = U, lserver = S, lresource = R}) ->
    case ejabberd_router:is_my_host(S) of
	true -> ejabberd_sm:get_session_pid(U, S, R) /= none;
	false -> not ejabberd_router:is_my_route(S)
    end.

is_hint(#xmlel{name = Name} = El, Names) ->
    lists:member(Name, Names) andalso fxml:get_tag_attr_s(<<"xmlns">>, El) == ?NS_HINTS.
