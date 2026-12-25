%%% mod_message_bounds: a limit on the size and structure of a message.
%%%
%%% A <message/> from a client, another server or a component is refused
%%% when it is larger than max_size bytes, holds more than max_elements
%%% elements or is nested deeper than max_depth levels. Its sender gets
%%% <not-acceptable/> (type modify) with nothing of the message in it; a
%%% message of type error is dropped without an answer. The stream stays: a
%%% listener's own max_stanza_size, which ends it, is a limit apart.
%%%
%%% It is looked at where it comes in (user_send_packet, s2s_receive_packet,
%%% component_send_packet), before the archive, the offline store, carbons,
%%% push and the rooms. What the server makes itself (an account's archive
%%% results, carbons, PEP's events) is not looked at.
%%%
%%% Counted: every element, the <message/> too, which is level 1. The size is
%%% the stanza's as XML, with the from the server stamps, whatever wraps the
%%% message; but
%%%
%%%   - a pubsub event is held to the elements and the depth alone where it is
%%%     the content: no <body/> and no <encrypted/> beside it;
%%%   - MUC/Sub's event and a carbon are judged by the message inside;
%%%   - in these the rest, what is beside the content, is held to max_size too;
%%%   - an archive's <result/> (XEP-0313) from another server or a component
%%%     is not looked at when it comes from an address without a resource, as
%%%     an archive's does, with no <body/> and no <encrypted/> beside it.
-module(mod_message_bounds).
-behaviour(gen_mod).

-export([start/2, stop/1, reload/3, depends/2, mod_opt_type/1, mod_options/1, mod_doc/0]).
-export([user_send_packet/1, s2s_receive_packet/1, component_send_packet/1]).

-include_lib("xmpp/include/xmpp.hrl").
-include("logger.hrl").

-ifdef(TEST).
-compile([export_all, nowarn_export_all]).
-endif.

-define(TEXT, <<"The message is too large">>).

%%--------------------------------------------------------------------
%% gen_mod
%%--------------------------------------------------------------------
start(_Host, _Opts) ->
    {ok, [{hook, user_send_packet, user_send_packet, 1},	% after mod_guests' fence (0)
	  {hook, s2s_receive_packet, s2s_receive_packet, 1},
	  {hook, component_send_packet, component_send_packet, 1, global}]}.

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
				desc => "The most elements in a message; 0 is no limit. The default is 4096."}},
	       {max_depth, #{value => "Number",
			     desc => "The most levels of nesting; 0 is no limit. The default is 64."}}]}.

%%--------------------------------------------------------------------
%% The hooks
%%--------------------------------------------------------------------
user_send_packet({#message{} = Msg, #{lserver := Host} = State} = Acc) ->
    case refused(Host, client, Msg) of
	false -> Acc;
	true -> {stop, {drop, answer(Msg, fun(Err) -> ejabberd_c2s:send(State, Err) end, State)}}
    end;
user_send_packet(Acc) ->
    Acc.

s2s_receive_packet({#message{to = To} = Msg, State} = Acc) ->
    case refused(host(To), server, Msg) of
	false -> Acc;
	true -> {stop, {drop, answer(Msg, fun(Err) -> ejabberd_router:route(Err), State end, State)}}
    end;
s2s_receive_packet(Acc) ->
    Acc.

component_send_packet({#message{from = From} = Msg, State} = Acc) ->
    case refused(host(From), component, Msg) of
	false -> Acc;
	true -> {stop, {drop, answer(Msg, fun(Err) -> ejabberd_router:route(Err), State end, State)}}
    end;
component_send_packet(Acc) ->
    Acc.

%% The host whose settings hold for an address of this server's or of a component's.
host(#jid{lserver = Domain}) ->
    try ejabberd_router:host_of_route(Domain)
    catch _:_ -> ejabberd_config:get_myname()
    end.

%% None on a host without the module (component_send_packet is every host's).
refused(Host, Source, Msg) ->
    gen_mod:is_loaded(Host, ?MODULE) andalso
	begin
	    Opts = gen_mod:get_module_opts(Host, ?MODULE),
	    [Size, Elements, Depth] = [bound(gen_mod:get_opt(O, Opts)) || O <- [max_size, max_elements, max_depth]],
	    El = xmpp:encode(Msg),
	    Why = case is_archive_result(Source, Msg, El) of
		      true -> ok;
		      false -> check(El, Size, Elements, Depth)
		  end,
	    Why /= ok andalso
		begin
		    ?INFO_MSG("Message from ~ts to ~ts refused: ~ts",
			      [jid:encode(Msg#message.from), to(Msg), Why]),
		    true
		end
	end.

to(#message{to = undefined}) -> <<"itself">>;
to(#message{to = To}) -> jid:encode(To).

%% 0 is no limit; an atom is greater than any number.
bound(0) -> infinity;
bound(N) -> N.

%% No answer to an error; else one with nothing of the message but its id.
answer(#message{type = error}, _Send, State) ->
    State;
answer(#message{id = Id, from = From, to = To, lang = Lang}, Send, _State) ->
    Sender = case To of undefined -> jid:remove_resource(From); _ -> To end,
    Send(#message{type = error, id = Id, from = Sender, to = From,
		  sub_els = [xmpp:err_not_acceptable(?TEXT, Lang)]}).

%%--------------------------------------------------------------------
%% The bounds
%%--------------------------------------------------------------------
%% ok, or which bound the message is past. One pass over the elements, which
%% ends at the bound.
check(El, Size, Elements, Depth) ->
    try count([El], 1, 0, Elements, Depth) of
	_ ->
	    case Size == infinity orelse fits(El, Size) of
		true -> ok;
		false -> <<"too large">>
	    end
    catch throw:Why -> Why
    end.

count([#xmlel{children = Els} | T], Level, N, Elements, Depth) ->
    if Level > Depth -> throw(<<"nested too deeply">>);
       N >= Elements -> throw(<<"too many elements">>);
       true -> count(T, Level, count(Els, Level + 1, N + 1, Elements, Depth), Elements, Depth)
    end;
count([_ | T], Level, N, Elements, Depth) ->
    count(T, Level, N, Elements, Depth);
count([], _Level, N, _Elements, _Depth) ->
    N.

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

%% A client has no archive to answer from.
is_archive_result(client, _Msg, _El) ->
    false;
is_archive_result(_Source, #message{from = #jid{lresource = <<>>}}, El) ->
    fxml:get_subtag_with_xmlns(El, <<"result">>, ?NS_MAM_2) /= false andalso not is_plain(El);
is_archive_result(_Source, _Msg, _El) ->
    false.
