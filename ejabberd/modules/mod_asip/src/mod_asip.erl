%%%----------------------------------------------------------------------
%%% mod_asip: the XMPP-to-SIP phone gateway inside ejabberd.
%%%
%%% The users of the virtual host call phone numbers as <number>@sip.<vhost>
%%% from any Jingle client, and the PBX (FreeSWITCH) calls them: the PBX
%%% registers with ejabberd as a SIP account of the host (`peer`, its digest
%%% the `peer_password` option; mod_asip_registrar) over the ejabberd_sip
%%% listener, gets ordinary SIP INVITEs down that connection with the
%%% device's own WebRTC description, and sends its own INVITEs up it. Media
%%% runs between the device and the PBX; ejabberd carries signalling only.
%%% Each call is a mod_asip_call process. tackysip (the Tcl component, its
%%% gateway.tcl and calls.tcl) is the behavioural specification.
%%%
%%% esip hands every SIP message of the node to ONE callback module, so
%%% this module is that module, and the release's mod_sip is not loaded
%%% beside it (an error is logged when it is).
%%%
%%% On the XMPP side the module is the route of sip.<vhost> (option `host`):
%%%   - iq: urn:xmpp:jingle:1 set (a call's session), disco#info and
%%%     disco#items of the service and of each number (identity client/phone
%%%     and the Jingle features, so clients show a call button), jabber:iq:
%%%     gateway (XEP-0100 6: a typed number -> its JID);
%%%   - message: XEP-0353 Jingle Message Initiation; anything else is
%%%     bounced (feature-not-implemented);
%%%   - presence: the subscription handshake of the service and of the
%%%     numbers, each number available as <number>@sip.<vhost>/sip with
%%%     XEP-0115 caps.
%%% Who may use it: the host's own users that the access rule `access`
%%% (default local) lets through, on the sender's bare JID; nobody else gets
%%% anything but errors, disco and jabber:iq:gateway included.
%%%
%%% One node: the calls, the PBX's bindings and the numbers seen are this
%%% node's own tables, so the gateway runs on a single ejabberd node (in a
%%% cluster the device's session and the call may be on different nodes).
%%%----------------------------------------------------------------------
-module(mod_asip).
-behaviour(gen_mod).
-behaviour(gen_server).

%% gen_mod
-export([start/2, stop/1, reload/3, depends/2, mod_opt_type/1, mod_options/1, mod_doc/0]).
%% gen_server
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).
%% esip callbacks
-export([data_in/2, data_out/2, message_in/2, message_out/2, request/2, request/3,
	 response/2, locate/1]).
%% the route of sip.<vhost>
-export([route/1]).
%% helpers of mod_asip_call's
-export([is_phone_number/1, sip_escape/1, sip_unescape/1, log_text/1, xml_safe/1,
	 caller_of/1, normal_number/1, caps_ver/0]).

-ifdef(TEST).
-export([remember/3, seen_tabs/1]).
-endif.

-include("logger.hrl").
-include("translate.hrl").
-include_lib("xmpp/include/xmpp.hrl").
-include_lib("esip/include/esip.hrl").

-define(NS_JMI, <<"urn:xmpp:jingle-message:0">>).
-define(NS_JINGLE, <<"urn:xmpp:jingle:1">>).
-define(NS_RTP, <<"urn:xmpp:jingle:apps:rtp:1">>).
-define(NS_GATEWAY, <<"jabber:iq:gateway">>).
-define(RESOURCE, <<"sip">>).
-define(CAPS_NODE, <<"https://dev.another.im/another-im/anotherim-server/mod_asip">>).
-define(PEER_FEATURES, [?NS_DISCO_INFO, ?NS_JINGLE, ?NS_RTP, <<"urn:xmpp:jingle:apps:rtp:audio">>,
			<<"urn:xmpp:jingle:transports:ice-udp:1">>, <<"urn:xmpp:jingle:apps:dtls:0">>,
			?NS_JMI]).
%% The {user, number} pairs remembered for the numbers' presence.
-define(SEEN_MAX, 4096).
%% The longest ring_timeout: esip's server transaction lives 5 minutes.
-define(RING_MAX, 120000).
-define(JMI_ACTIONS, [<<"propose">>, <<"proceed">>, <<"ringing">>, <<"reject">>, <<"retract">>,
		      <<"finish">>, <<"accept">>]).

-record(state, {server_host :: binary(), host :: binary()}).

%%%===================================================================
%%% gen_mod
%%%===================================================================
start(Host, Opts) ->
    ejabberd:start_app(esip),
    esip:set_config_value(max_server_transactions, 10000),
    esip:set_config_value(max_client_transactions, 10000),
    esip:set_config_value(software, <<"ejabberd ", (ejabberd_option:version())/binary, " mod_asip">>),
    esip:set_config_value(module, ?MODULE),
    lists:foreach(
      fun(Spec) ->
	      case supervisor:start_child(ejabberd_gen_mod_sup, Spec) of
		  {ok, _} -> ok;
		  {error, {already_started, _}} -> ok;
		  {error, already_present} ->
		      supervisor:restart_child(ejabberd_gen_mod_sup, maps:get(id, Spec))
	      end
      end,
      [#{id => mod_asip_registrar, start => {mod_asip_registrar, start_link, []},
	 restart => transient, shutdown => 2000, type => worker, modules => [mod_asip_registrar]},
       #{id => mod_asip_call_sup, start => {mod_asip_call, start_sup, []},
	 restart => permanent, shutdown => infinity, type => supervisor, modules => [mod_asip_call]}]),
    check_setup(Host),
    gen_mod:start_child(?MODULE, Host, Opts).

stop(Host) ->
    gen_mod:stop_child(?MODULE, Host),
    case gen_mod:is_loaded_elsewhere(Host, ?MODULE) of
	true ->
	    ok;
	false ->
	    lists:foreach(fun(Id) ->
				  supervisor:terminate_child(ejabberd_gen_mod_sup, Id),
				  supervisor:delete_child(ejabberd_gen_mod_sup, Id)
			  end, [mod_asip_call_sup, mod_asip_registrar])
    end,
    ok.

reload(Host, NewOpts, OldOpts) ->
    check_setup(Host),
    gen_server:cast(gen_mod:get_module_proc(Host, ?MODULE), {reload, NewOpts, OldOpts}).

depends(_Host, _Opts) ->
    [].

%% What the gateway needs that is not its own: an ejabberd_sip listener,
%% and the release's mod_sip absent (esip has one callback module); and
%% what it warns of: a listener that is not TLS (the PBX's digest and every
%% call's signalling in the clear, a REGISTER replayable), and one open on
%% every address (only the PBX should reach it; esip caps neither the
%% connections nor how long one may idle).
check_setup(Host) ->
    case [H || H <- ejabberd_option:hosts(), gen_mod:is_loaded(H, mod_sip)] of
	[] -> ok;
	Hs -> ?ERROR_MSG("mod_asip at ~ts: mod_sip is loaded (~ts): esip takes one module, and "
			 "mod_sip's start would take the SIP side from mod_asip; remove mod_sip",
			 [Host, lists:join(<<", ">>, Hs)])
    end,
    case [L || {_, ejabberd_sip, _} = L <- ejabberd_option:listen()] of
	[] -> ?ERROR_MSG("mod_asip at ~ts: no ejabberd_sip listener: the PBX cannot register", [Host]);
	Ls -> lists:foreach(fun(L) -> check_listener(Host, L) end, Ls)
    end.

check_listener(Host, {{Port, IP, Transport}, _, Opts}) ->
    case Transport == tcp andalso maps:get(tls, Opts, false) == true of
	true -> ok;
	false -> ?WARNING_MSG("mod_asip at ~ts: the ejabberd_sip listener on port ~B (~ts) is not TLS: the "
			      "PBX's digest and the calls' signalling cross the network readable, a "
			      "REGISTER may be replayed~ts; give the PBX a listener with tls: true",
			      [Host, Port, Transport,
			       case Transport of
				   udp -> ", a source address forged (refused unless allow_udp)";
				   tcp -> ""
			       end])
    end,
    case IP == {0,0,0,0} orelse IP == {0,0,0,0,0,0,0,0} of
	true -> ?WARNING_MSG("mod_asip at ~ts: the ejabberd_sip listener on port ~B listens on every "
			     "address: firewall the port to the PBX's address, or bind it (ip:) to a "
			     "private one", [Host, Port]);
	false -> ok
    end.

mod_opt_type(access) -> econf:acl();
mod_opt_type(allow_udp) -> econf:bool();
mod_opt_type(contact) ->
    %% (esip reads chat.example:5061 as a URI of the scheme chat.example)
    econf:and_then(econf:sip_uri(),
		   fun(#uri{scheme = <<"sip">>} = U) -> U;
		      (U) -> econf:fail({bad_sip_uri, iolist_to_binary(esip:encode_uri(U))})
		   end);
mod_opt_type(gather_ms) -> econf:pos_int();
mod_opt_type(host) -> econf:host();
mod_opt_type(name) -> econf:binary();
mod_opt_type(nonce_ttl) -> econf:timeout(second);
mod_opt_type(peer) -> econf:user();
mod_opt_type(peer_password) -> econf:non_empty(econf:binary());
mod_opt_type(ring_timeout) ->
    %% esip ends a server transaction after 5 minutes: our final answer to
    %% the PBX's INVITE must come well before
    econf:and_then(econf:timeout(second),
		   fun(T) when T =< ?RING_MAX -> T;
		      (_) -> econf:fail({invalid_syntax, "ring_timeout is at most 120 seconds"})
		   end).

mod_options(Host) ->
    [{access, local},
     {allow_udp, false},
     {contact, undefined},
     {gather_ms, 1500},
     {host, <<"sip.", Host/binary>>},
     {name, <<"Phone">>},
     {nonce_ttl, timer:seconds(300)},
     {peer, <<"pbx">>},
     peer_password,
     {ring_timeout, timer:seconds(60)}].

mod_doc() ->
    #{desc =>
	  [?T("The XMPP-to-SIP phone gateway: users call phone numbers as "
	      "<number>@sip.<host> from any Jingle client, and the PBX, "
	      "registered with ejabberd as the SIP account 'peer', calls them "
	      "(every device rings, XEP-0353). Needs an 'ejabberd_sip' "
	      "listener with TLS, firewalled to the PBX; replaces 'mod_sip', "
	      "which must not be loaded. One node: the calls and the PBX's "
	      "registrations are the node's own, so the gateway runs on a "
	      "single ejabberd node, not a cluster. The configuration holds "
	      "'peer_password' in the clear, and so may a crash report of "
	      "the module: keep both as private as a component's secret.")],
      opts =>
	  [{access, #{value => ?T("AccessName"),
		      desc => ?T("Who of the host's users may call and be called; users of "
				       "other hosts never may. The default is 'local'.")}},
	   {allow_udp, #{value => "true | false",
			 desc => ?T("Whether requests over an 'ejabberd_sip' UDP listener are "
				    "taken: a datagram's source address can be forged, so they "
				    "are refused (403) unless this is 'true'. The default is "
				    "'false'.")}},
	   {contact, #{value => ?T("SIP URI"),
		       desc => ?T("Where the PBX sends its requests within a call: the "
				  "host, port and transport of the gateway's Contact and "
				  "Via. The default is the host's name with the port and "
				  "transport the PBX registered over.")}},
	   {gather_ms, #{value => "pos_integer()",
			 desc => ?T("How long a device's candidates are collected, in "
				    "milliseconds, before its description goes to the PBX. "
				    "The default is '1500'.")}},
	   {host, #{value => ?T("Host"),
		    desc => ?T("The gateway's domain. The default is 'sip.@HOST@'.")}},
	   {name, #{value => ?T("Name"),
		    desc => ?T("The gateway's name in service discovery. The default is 'Phone'.")}},
	   {nonce_ttl, #{value => "timeout()",
			 desc => ?T("How long a digest nonce is good for. The default is '5' minutes.")}},
	   {peer, #{value => ?T("User"),
		    desc => ?T("The SIP account the PBX registers as, '<peer>@<host>'. "
			       "The default is 'pbx'.")}},
	   {peer_password, #{value => ?T("Password"),
			     desc => ?T("The PBX's SIP password (required).")}},
	   {ring_timeout, #{value => "timeout()",
			    desc => ?T("How long a call may ring: a call from the PBX is "
				       "answered (or refused) within it, the description of the "
				       "device that took it included; a call out waits that "
				       "long for the device's description. At most '120' "
				       "seconds; the default is '60' seconds.")}}],
      example =>
	  ["listen:",
	   "  -",
	   "    port: 5061",
	   "    module: ejabberd_sip",
	   "    tls: true",
	   "modules:",
	   "  mod_asip:",
	   "    peer: pbx",
	   "    peer_password: \"a long random secret\""]}.

%%%===================================================================
%%% gen_server: the route of sip.<vhost>, and the numbers seen
%%%===================================================================
init([Host, Opts]) ->
    process_flag(trap_exit, true),
    Service = mod_asip_opt:host(Opts),
    seen_init(Host),
    ejabberd_router:register_route(Service, Host, {apply, ?MODULE, route}),
    {ok, #state{server_host = Host, host = Service}}.

handle_call(Request, From, State) ->
    ?WARNING_MSG("Unexpected call from ~p: ~p", [From, Request]),
    {noreply, State}.

handle_cast({reload, NewOpts, _OldOpts}, #state{server_host = Host, host = Old} = State) ->
    case mod_asip_opt:host(NewOpts) of
	Old ->
	    {noreply, State};
	New ->
	    ejabberd_router:unregister_route(Old),
	    ejabberd_router:register_route(New, Host, {apply, ?MODULE, route}),
	    %% The numbers the users see moved: the old ones go, the new ones
	    %% come.
	    seen_foreach(Host, fun(User, Number) ->
				       send_presence(jid:make(Number, Old, ?RESOURCE), User, unavailable),
				       send_number_presence(Number, New, User)
			       end),
	    {noreply, State#state{host = New}}
    end;
handle_cast({remember, Key}, #state{server_host = Host} = State) ->
    seen_put(Host, Key),
    {noreply, State};
handle_cast({forget, Key}, #state{server_host = Host} = State) ->
    seen_delete(Host, Key),
    {noreply, State};
handle_cast(Msg, State) ->
    ?WARNING_MSG("Unexpected cast: ~p", [Msg]),
    {noreply, State}.

handle_info(Info, State) ->
    ?WARNING_MSG("Unexpected info: ~p", [Info]),
    {noreply, State}.

terminate(_Reason, #state{server_host = Host, host = Service}) ->
    ejabberd_router:unregister_route(Service),
    mod_asip_call:stop_host(Host).

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

%%%===================================================================
%%% XMPP
%%%===================================================================
route(Pkt) ->
    try do_route(Pkt)
    catch Class:Reason:St ->
	    ?ERROR_MSG("mod_asip: failed to route~n~ts~n** ~ts",
		       [xmpp:pp(Pkt), misc:format_exception(2, Class, Reason, St)])
    end.

do_route(#iq{type = T}) when T == result; T == error ->
    ok;
do_route(#iq{to = To, lang = Lang} = IQ) ->
    Host = ejabberd_router:host_of_route(To#jid.lserver),
    case IQ#iq.sub_els of
	[El0] ->
	    El = case El0 of
		     #xmlel{} -> El0;
		     _ -> xmpp:encode(El0)
		 end,
	    route_iq(IQ#iq.type, xmpp:get_ns(El), IQ, El, Host);
	_ ->
	    iq_error(IQ, xmpp:err_bad_request(?T("One child element is expected"), Lang))
    end;
do_route(#message{type = error}) ->
    ok;
do_route(#message{from = From, to = To} = Msg) ->
    Host = ejabberd_router:host_of_route(To#jid.lserver),
    case allowed(Host, From) of
	false ->
	    bounce(Msg, xmpp:err_forbidden(?T("Only users of this server may use this gateway"),
					   Msg#message.lang));
	true ->
	    case jmi_child(Msg) of
		false -> bounce(Msg, xmpp:err_feature_not_implemented(?T("Calls only"), Msg#message.lang));
		El -> on_jmi(Host, Msg, El)
	    end
    end;
do_route(#presence{from = From, to = To} = Pres) ->
    Host = ejabberd_router:host_of_route(To#jid.lserver),
    case allowed(Host, From) of
	true -> on_presence(Host, Pres);
	false -> ok
    end.

route_iq(get, NS, #iq{from = From} = IQ, El, Host) ->
    %% Disco and the gateway's prompt too only to whom may use it (and to
    %% the host itself, as mod_caps asks); the rest learn nothing of it.
    case allowed(Host, From) orelse {From#jid.luser, From#jid.lserver} == {<<>>, Host} of
	true -> route_get(NS, IQ, El);
	false -> no_service(IQ)
    end;
route_iq(set, NS, #iq{from = From, to = To, lang = Lang} = IQ, El, Host)
  when NS == ?NS_GATEWAY; NS == ?NS_JINGLE ->
    case allowed(Host, From) of
	false ->
	    iq_error(IQ, xmpp:err_forbidden(?T("Only users of this server may use this gateway"), Lang));
	true when NS == ?NS_GATEWAY ->
	    case normal_number(fxml:get_path_s(El, [{elem, <<"prompt">>}, cdata])) of
		<<>> ->
		    iq_error(IQ, xmpp:err_not_acceptable(<<"Not a phone number">>, Lang));
		Number ->
		    J = <<Number/binary, "@", (To#jid.lserver)/binary>>,
		    %% XEP-0100 6.3 names the result <jid/>; older clients read <prompt/>.
		    reply(IQ, #xmlel{name = <<"query">>, attrs = [{<<"xmlns">>, ?NS_GATEWAY}],
				     children = [#xmlel{name = <<"jid">>, children = [{xmlcdata, J}]},
						 #xmlel{name = <<"prompt">>, children = [{xmlcdata, J}]}]})
	    end;
	true ->
	    on_jingle(IQ, El)
    end;
route_iq(_, _, IQ, _El, _Host) ->
    no_service(IQ).

no_service(#iq{lang = Lang} = IQ) ->
    iq_error(IQ, xmpp:err_service_unavailable(?T("No module is handling this query"), Lang)).

route_get(?NS_DISCO_INFO, IQ, El) ->
    disco_info(IQ, El);
route_get(?NS_DISCO_ITEMS, #iq{to = To} = IQ, El) ->
    Node = fxml:get_tag_attr_s(<<"node">>, El),
    case {To#jid.luser, Node} of
	{<<>>, <<>>} -> reply(IQ, #disco_items{});
	{U, <<>>} -> case is_phone_number(U) of
			 true -> reply(IQ, #disco_items{});
			 false -> iq_error(IQ, xmpp:err_item_not_found())
		     end;
	_ -> iq_error(IQ, xmpp:err_item_not_found())
    end;
route_get(?NS_GATEWAY, IQ, _El) ->
    reply(IQ, #xmlel{name = <<"query">>, attrs = [{<<"xmlns">>, ?NS_GATEWAY}],
		     children = [#xmlel{name = <<"desc">>,
					children = [{xmlcdata, <<"Enter the phone number to call: digits, "
								 "with + for an international number.">>}]},
				 #xmlel{name = <<"prompt">>, children = [{xmlcdata, <<"Phone number">>}]}]});
route_get(_, IQ, _El) ->
    no_service(IQ).

%% iq set urn:xmpp:jingle:1 from an allowed user.
on_jingle(#iq{from = From, to = To} = IQ, El) ->
    Action = fxml:get_tag_attr_s(<<"action">>, El),
    Sid = fxml:get_tag_attr_s(<<"sid">>, El),
    %% Another element of the namespace is no <jingle/>.
    case El of
	#xmlel{name = <<"jingle">>} when Action /= <<>>, From#jid.lresource /= <<>> ->
	    case id_ok(Sid) of
		true -> mod_asip_call:jingle(From, Sid, From, To#jid.luser, IQ, El);
		false -> iq_error(IQ, xmpp:err_bad_request())
	    end;
	_ ->
	    iq_error(IQ, xmpp:err_bad_request())
    end.

%% disco#info of the service, of a number (also by its caps node#ver).
disco_info(#iq{to = To, lang = Lang} = IQ, El) ->
    Node = fxml:get_tag_attr_s(<<"node">>, El),
    Host = ejabberd_router:host_of_route(To#jid.lserver),
    case To#jid.luser of
	<<>> when Node == <<>> ->
	    reply(IQ, #disco_info{identities = [#identity{category = <<"gateway">>, type = <<"sip">>,
							  name = mod_asip_opt:name(Host)}],
				  features = [?NS_DISCO_INFO, ?NS_DISCO_ITEMS, ?NS_GATEWAY]});
	U ->
	    case is_phone_number(U) andalso (Node == <<>> orelse Node == caps_node()) of
		true ->
		    reply(IQ, #disco_info{node = Node, identities = [peer_identity()],
					  features = ?PEER_FEATURES});
		false ->
		    iq_error(IQ, xmpp:err_item_not_found(?T("No such node"), Lang))
	    end
    end.

peer_identity() ->
    #identity{category = <<"client">>, type = <<"phone">>}.

caps_node() ->
    <<?CAPS_NODE/binary, "#", (caps_ver())/binary>>.

%% XEP-0115 5.1: category/type/lang/name of the identity, then each
%% feature, sorted, each followed by '<'; SHA-1, base64.
caps_ver() ->
    S = [<<"client/phone//<">> | [[F, $<] || F <- lists:usort(?PEER_FEATURES)]],
    base64:encode(crypto:hash(sha, S)).

%%% --- JMI ------------------------------------------------------------------

jmi_child(#message{sub_els = Els}) ->
    case [E || #xmlel{name = N} = E <- Els, lists:member(N, ?JMI_ACTIONS),
	       fxml:get_tag_attr_s(<<"xmlns">>, E) == ?NS_JMI] of
	[E | _] -> E;
	[] -> false
    end.

on_jmi(Host, #message{from = From, to = To}, #xmlel{name = Action} = El) ->
    Peer = To#jid.luser,
    Sid = fxml:get_tag_attr_s(<<"id">>, El),
    case Peer /= <<>> andalso id_ok(Sid) andalso From#jid.lresource /= <<>> of
	false ->
	    ok;
	true when Action == <<"propose">> ->
	    propose(Host, From, To, Sid, El);
	true ->
	    mod_asip_call:jmi(From, Sid, From, Peer, Action, El)
    end.

%% The user's device calls a number.
propose(Host, From, To, Sid, El) ->
    Peer = To#jid.luser,
    Video = [M || #xmlel{name = <<"description">>} = D <- El#xmlel.children,
		  fxml:get_tag_attr_s(<<"xmlns">>, D) == ?NS_RTP,
		  M <- [fxml:get_tag_attr_s(<<"media">>, D)], M == <<"video">>],
    case {mod_asip_call:lookup(From, Sid), is_phone_number(Peer)} of
	{{ok, _}, _} ->
	    ok;
	{none, false} ->
	    reject(From, To, Sid, <<"unsupported-applications">>, <<"Not a phone number">>);
	{none, true} when Video /= [] ->
	    reject(From, To, Sid, <<"unsupported-applications">>, <<"The gateway bridges audio calls only.">>);
	{none, true} ->
	    case mod_asip_call:start_out(Host, From, Peer, Sid, From) of
		{ok, _} -> ok;
		{error, busy} -> reject(From, To, Sid, <<"busy">>, <<>>)
	    end
    end.

reject(From, To, Sid, Cond, Text) ->
    Reason = #xmlel{name = <<"reason">>, attrs = [{<<"xmlns">>, ?NS_JINGLE}],
		    children = [#xmlel{name = Cond}]
		    ++ [#xmlel{name = <<"text">>, children = [{xmlcdata, Text}]} || Text /= <<>>]},
    ejabberd_router:route(
      #message{type = chat, from = jid:replace_resource(jid:remove_resource(To), ?RESOURCE), to = From,
	       id = p1_rand:get_string(),
	       sub_els = [#xmlel{name = <<"reject">>, attrs = [{<<"xmlns">>, ?NS_JMI}, {<<"id">>, Sid}],
				 children = [Reason]},
			  #hint{type = store}]}).

%%% --- presence (XEP-0100 4.1, RFC 6121) -------------------------------------

on_presence(Host, #presence{type = Type, from = From, to = To}) ->
    User = jid:remove_resource(From),
    Service = To#jid.lserver,
    ServiceJID = jid:make(Service),
    case To#jid.luser of
	<<>> ->
	    case Type of
		subscribe ->
		    send_presence(ServiceJID, User, subscribed),
		    send_presence(ServiceJID, User, subscribe),
		    send_presence(ServiceJID, User, available);
		unsubscribe -> send_presence(ServiceJID, User, unsubscribed);
		probe -> send_presence(ServiceJID, User, available);
		available -> send_presence(ServiceJID, From, available);
		_ -> ok
	    end;
	Number ->
	    NumberJID = jid:make(Number, Service),
	    case {is_phone_number(Number), Type} of
		{false, subscribe} ->
		    %% Not a number: there is nobody to subscribe to.
		    send_presence(NumberJID, User, unsubscribed);
		{false, _} ->
		    ok;
		{true, subscribe} ->
		    send_presence(NumberJID, User, subscribed),
		    send_presence(NumberJID, User, subscribe),
		    send_number_presence(Number, Service, User),
		    remember(Host, User, Number);
		{true, subscribed} ->
		    send_number_presence(Number, Service, User),
		    remember(Host, User, Number);
		{true, unsubscribe} ->
		    send_presence(NumberJID, User, unsubscribed),
		    send_presence(jid:replace_resource(NumberJID, ?RESOURCE), User, unavailable),
		    forget(Host, User, Number);
		{true, probe} ->
		    send_number_presence(Number, Service, From),
		    remember(Host, User, Number);
		{true, available} ->
		    %% A device come online sends its presence to the contacts
		    %% it is subscribed from; the number answers that device.
		    send_number_presence(Number, Service, From);
		_ ->
		    ok
	    end
    end.

send_presence(From, To, Type) ->
    ejabberd_router:route(#presence{type = Type, from = From, to = To}).

%% The number's presence: available, with the caps.
send_number_presence(Number, Service, To) ->
    ejabberd_router:route(#presence{from = jid:make(Number, Service, ?RESOURCE), to = To,
				    sub_els = [#caps{hash = <<"sha-1">>, node = ?CAPS_NODE,
						     version = caps_ver()}]}).

%%% The numbers each user subscribed to or probed, the oldest first,
%%% SEEN_MAX pairs in all: their presence follows the gateway's domain
%%% when it changes (a reload with another `host`). The module's process
%%% owns the two tables and alone writes them (the routers cast), so the
%%% two never disagree.

seen_tabs(Host) ->
    {gen_mod:get_module_proc(Host, mod_asip_seen), gen_mod:get_module_proc(Host, mod_asip_seen_order)}.

seen_init(Host) ->
    {Seen, Order} = seen_tabs(Host),
    ets:new(Seen, [named_table, protected, set]),
    ets:new(Order, [named_table, protected, ordered_set]).

remember(Host, User, Number) ->
    gen_server:cast(gen_mod:get_module_proc(Host, ?MODULE), {remember, seen_key(User, Number)}).

forget(Host, User, Number) ->
    gen_server:cast(gen_mod:get_module_proc(Host, ?MODULE), {forget, seen_key(User, Number)}).

seen_key(User, Number) ->
    {jid:remove_resource(jid:tolower(User)), Number}.

seen_put(Host, Key) ->
    {Seen, Order} = seen_tabs(Host),
    seen_delete(Host, Key),
    Seq = erlang:unique_integer([monotonic]),
    ets:insert(Seen, {Key, Seq}),
    ets:insert(Order, {Seq, Key}),
    case ets:info(Seen, size) > ?SEEN_MAX of
	true ->
	    {Old, OldKey} = hd(ets:lookup(Order, ets:first(Order))),
	    ets:delete(Order, Old),
	    ets:delete(Seen, OldKey);
	false ->
	    ok
    end.

seen_delete(Host, Key) ->
    {Seen, Order} = seen_tabs(Host),
    case ets:lookup(Seen, Key) of
	[{_, Seq}] -> ets:delete(Order, Seq), ets:delete(Seen, Key);
	[] -> ok
    end.

seen_foreach(Host, F) ->
    {Seen, _} = seen_tabs(Host),
    [F(jid:make(U, S), Number) || {{{U, S, _}, Number}, _} <- ets:tab2list(Seen)],
    ok.

%%% --- small XMPP things -----------------------------------------------------

%% Only the host's own users may use its gateway, and of them those the
%% access rule lets through: a user of another server or of another virtual
%% host of this one never, whatever the rule (the default `local` matches
%% every vhost's users).
allowed(Host, #jid{luser = U, lserver = Host} = From) when U /= <<>> ->
    acl:match_rule(Host, mod_asip_opt:access(Host), jid:remove_resource(From)) == allow;
allowed(_, _) ->
    false.

%% A message not taken is answered with an error when it is a chat or
%% normal one from a user; a server speaking for itself, a headline or a
%% groupchat message gets nothing.
bounce(#message{type = T, from = #jid{luser = U}} = Msg, Err) when (T == chat orelse T == normal),
								   U /= <<>> ->
    ejabberd_router:route(xmpp:make_error(Msg, Err));
bounce(_, _) ->
    ok.

reply(IQ, El) ->
    ejabberd_router:route(xmpp:make_iq_result(IQ, El)).

iq_error(IQ, Err) ->
    ejabberd_router:route(xmpp:make_error(IQ, Err)).

%% An id a peer chose (a JMI or Jingle sid): it goes into the log and back
%% in every stanza of the call, so a short one without controls.
id_ok(Id) ->
    re:run(Id, <<"^[^\\x{00}-\\x{1F}\\x{7F}-\\x{9F}]{1,128}$">>, [unicode]) /= nomatch.

%%%===================================================================
%%% Numbers and addresses
%%%===================================================================
is_phone_number(Text) ->
    re:run(Text, <<"^\\+?[0-9*#]{2,32}$">>) /= nomatch.

%% A typed phone number as the localpart: spaces, dashes, dots and
%% brackets between the digits dropped; <<>> for anything that is no
%% number then.
normal_number(Text) ->
    N = re:replace(string:trim(Text), <<"[ ().-]">>, <<>>, [global, {return, binary}]),
    case is_phone_number(N) of
	true -> N;
	false -> <<>>
    end.

%% RFC 3261 25.1: what a user part carries unescaped (unreserved and
%% user-unreserved); everything else, UTF-8 encoded, as %XX (*21# is
%% *21%23).
sip_escape(Text) ->
    << <<(case is_user_char(C) of
	      true -> <<C>>;
	      false -> list_to_binary(io_lib:format("%~2.16.0B", [C]))
	  end)/binary>> || <<C>> <= Text >>.

is_user_char(C) when C >= $a, C =< $z; C >= $A, C =< $Z; C >= $0, C =< $9 -> true;
is_user_char(C) -> lists:member(C, "_.!~*'()&=+$,;?/-").

%% The inverse: %XX decoded, the bytes read as UTF-8; <<>> for a
%% malformed escape or bytes that are not UTF-8.
sip_unescape(Text) ->
    try
	Bytes = unescape(Text),
	case unicode:characters_to_binary(Bytes, utf8, utf8) of
	    B when is_binary(B) -> B;
	    _ -> <<>>
	end
    catch _:_ ->
	    <<>>
    end.

unescape(<<$%, H, L, Rest/binary>>) ->
    <<(binary_to_integer(<<H, L>>, 16)), (unescape(Rest))/binary>>;
unescape(<<$%, _/binary>>) ->
    error(badarg);
unescape(<<C, Rest/binary>>) ->
    <<C, (unescape(Rest))/binary>>;
unescape(<<>>) ->
    <<>>.

%% The caller of the PBX's INVITE: the user part the PBX asserts
%% (P-Asserted-Identity, else Remote-Party-ID: the From is the PBX's own
%% account), else the From's, when it is a number; else unknown.
caller_of(#sip{hdrs = Hdrs}) ->
    Asserted = [U || H <- [<<"p-asserted-identity">>, <<"remote-party-id">>],
		     V <- [esip:get_hdr(H, Hdrs)], is_binary(V),
		     [{_, #uri{user = U}, _} | _] <- [catch esip:decode_uri_field(V)]],
    {_, #uri{user = FromUser}, _} = esip:get_hdr('from', Hdrs),
    case [N || U <- Asserted ++ [FromUser], N <- [sip_unescape(U)], is_phone_number(N)] of
	[N | _] -> N;
	[] -> <<"unknown">>
    end.

%% A log line's text as one line: peer text may hold line ends or terminal
%% escapes, so the C0 and C1 controls are written as \n, \r, \t or \xHH.
log_text(Text) ->
    unicode:characters_to_binary(
      [case C of
	   $\n -> "\\n";
	   $\r -> "\\r";
	   $\t -> "\\t";
	   _ when C < 16#20; C >= 16#7F, C =< 16#9F -> io_lib:format("\\x~2.16.0B", [C]);
	   _ -> C
       end || C <- unicode:characters_to_list(Text)]).

%% Text from the PBX made fit for XML 1.0.
xml_safe(Text) ->
    unicode:characters_to_binary(
      [C || C <- unicode:characters_to_list(Text),
	    C == $\t orelse C == $\n orelse C == $\r orelse (C >= 16#20 andalso C =< 16#D7FF)
		orelse (C >= 16#E000 andalso C =< 16#FFFD) orelse C >= 16#10000]).

%%%===================================================================
%%% SIP: the esip callbacks
%%%===================================================================
data_in(Data, #sip_socket{type = Transport, addr = {MyIP, MyPort}, peer = {PeerIP, PeerPort}}) ->
    ?DEBUG("SIP [~p/in] ~ts:~p -> ~ts:~p:~n~ts",
	   [Transport, inet_parse:ntoa(PeerIP), PeerPort, inet_parse:ntoa(MyIP), MyPort, Data]).

data_out(Data, #sip_socket{type = Transport, addr = {MyIP, MyPort}, peer = {PeerIP, PeerPort}}) ->
    ?DEBUG("SIP [~p/out] ~ts:~p -> ~ts:~p:~n~ts",
	   [Transport, inet_parse:ntoa(MyIP), MyPort, inet_parse:ntoa(PeerIP), PeerPort, Data]).

message_in(ping, SIPSock) ->
    mod_asip_registrar:ping(SIPSock);
message_in(_, _) ->
    ok.

message_out(_, _) ->
    ok.

%% A response no transaction took: a 2xx of our INVITE again after its
%% transaction ended.
response(#sip{hdrs = Hdrs} = Resp, SIPSock) ->
    mod_asip_call:sip_response(esip:get_hdr('call-id', Hdrs), Resp, SIPSock).

locate(_SIPMsg) ->
    ok.

%% An ACK no transaction and no dialog took (a dialog esip could not open:
%% an INVITE without Contact), or a CANCEL of nothing (481).
request(#sip{method = <<"ACK">>, hdrs = Hdrs} = Req, SIPSock) ->
    mod_asip_call:sip_request(esip:get_hdr('call-id', Hdrs), Req, SIPSock, undefined),
    ok;
request(_Req, _SIPSock) ->
    ok.

%% A request that is no dialog's: a REGISTER, an OPTIONS, the PBX's
%% INVITE; anything else from anyone but the registered PBX is 403.
request(#sip{hdrs = Hdrs, method = Method, uri = URI} = Req, SIPSock, TrID) ->
    %% A request within a dialog has the PBX's idea of our Contact as its
    %% Request-URI: its host is the To's.
    {_, #uri{host = ToHost}, ToParams} = esip:get_hdr('to', Hdrs),
    Host = case esip:has_param(<<"tag">>, ToParams) of
	       true -> nameprep(ToHost);
	       false -> nameprep(URI#uri.host)
	   end,
    Unsupported = esip:get_hdrs('require', Hdrs) -- [<<"path">>, <<"outbound">>],
    UdpRefused = SIPSock#sip_socket.type == udp
	andalso not (is_my_host(Host) andalso mod_asip_opt:allow_udp(Host)),
    case {Method, is_my_host(Host)} of
	{_, _} when UdpRefused ->
	    %% A datagram's source address proves nothing: the PBX's
	    %% connection is TLS (or allow_udp says otherwise).
	    make_response(Req, 403, []);
	{_, _} when Unsupported /= [] ->
	    make_response(Req, 420, [{'unsupported', Unsupported}]);
	{_, _} when Method /= <<"OPTIONS">> ->
	    case esip:get_hdr('max-forwards', Hdrs) of
		0 -> make_response(Req, 483, []);
		_ -> request(Req, SIPSock, TrID, Method, Host)
	    end;
	_ ->
	    request(Req, SIPSock, TrID, Method, Host)
    end.

request(#sip{uri = URI} = Req, SIPSock, TrID, Method, Host) ->
    case {Method, is_my_host(Host)} of
	{<<"REGISTER">>, true} when URI#uri.user == <<>> ->
	    register(Req, SIPSock, Host);
	{<<"OPTIONS">>, _} ->
	    make_response(Req, 200, [{'allow', allow()}, {'accept', [{<<"application/sdp">>, []}]},
				     {'supported', [<<"path">>, <<"outbound">>, <<"timer">>]}]);
	{_, true} ->
	    from_peer(Req, SIPSock, TrID, Host);
	{_, false} ->
	    make_response(Req, 403, [])
    end.

register(#sip{hdrs = Hdrs} = Req, SIPSock, Host) ->
    {_, #uri{user = User, host = ToHost}, _} = esip:get_hdr('to', Hdrs),
    case nameprep(ToHost) == Host andalso jid:nodeprep(User) == mod_asip_opt:peer(Host) of
	false ->
	    make_response(Req, 403, []);
	true ->
	    case mod_asip_registrar:check_auth(Req, Host) of
		true ->
		    mod_asip_registrar:request(Req, SIPSock);
		Res ->
		    make_response(Req, 401, [{'www-authenticate',
					      mod_asip_registrar:challenge(Host, Res == stale)}])
	    end
    end.

%% A request to one of our hosts, not a REGISTER: only the PBX's, on a
%% connection it registered over, From its account.
from_peer(#sip{hdrs = Hdrs, method = Method} = Req, SIPSock, TrID, Host) ->
    Peer = mod_asip_opt:peer(Host),
    {_, #uri{user = FUser, host = FHost}, FParams} = esip:get_hdr('from', Hdrs),
    {_, _, ToParams} = esip:get_hdr('to', Hdrs),
    %% Within a dialog the From is the PBX's side of it (on our call out,
    %% the number), so the connection alone tells.
    InDialog = esip:has_param(<<"tag">>, ToParams),
    IsPeer = (InDialog orelse (jid:nodeprep(FUser) == Peer andalso nameprep(FHost) == Host))
	andalso mod_asip_registrar:is_peer_socket(SIPSock, {Peer, Host}),
    CallID = esip:get_hdr('call-id', Hdrs),
    %% (A CANCEL never comes here: esip answers one of nothing 481.)
    if not IsPeer ->
	    make_response(Req, 403, []);
       Method /= <<"INVITE">> ->
	    case esip:has_param(<<"tag">>, ToParams) of
		true -> mod_asip_call:sip_request(CallID, Req, SIPSock, TrID);
		false -> make_response(Req, 501, [{'allow', allow()}])
	    end;
       true ->
	    case esip:has_param(<<"tag">>, ToParams) of
		true ->
		    mod_asip_call:sip_request(CallID, Req, SIPSock, TrID);
		false ->
		    case esip:get_param(<<"tag">>, FParams) of
			<<>> -> make_response(Req, 400, []);
			_ -> invite(Req, SIPSock, TrID, Host)
		    end
	    end
    end.

%% The PBX calls a user: the Request-URI's, or X-XMPP-To's.
invite(#sip{hdrs = Hdrs, body = Body} = Req, SIPSock, TrID, Host) ->
    CallID = esip:get_hdr('call-id', Hdrs),
    ContentType = case esip:get_hdr('content-type', Hdrs) of
		      {T, _} -> esip:to_lower(T);
		      _ -> <<>>
		  end,
    if Body /= <<>>, ContentType /= <<"application/sdp">> ->
	    make_response(Req, 415, [{'accept', [{<<"application/sdp">>, []}]}]);
       true ->
	    %% A second INVITE of a call we have (not a retransmission: esip
	    %% takes those): a loop.
	    case ets:member(mod_asip_callids, CallID) of
		true -> make_response(Req, 482, []);
		false -> invite(Req, SIPSock, TrID, Host, callee(Req, Host))
	    end
    end.

invite(Req, SIPSock, TrID, Host, Callee) ->
    case Callee of
	{error, Status} ->
	    ?INFO_MSG("mod_asip: INVITE for ~ts refused (~B)",
		      [log_text(iolist_to_binary(esip:encode_uri(Req#sip.uri))), Status]),
	    make_response(Req, Status, []);
	{ok, JID} ->
	    case mod_asip_call:start_in(Host, Req, SIPSock, TrID, JID, caller_of(Req)) of
		{ok, TU} -> TU;
		{error, Status} -> make_response(Req, Status, [])
	    end
    end.

%% The callee: X-XMPP-To when there is one (a bare JID of the host, or a
%% user of it), else the Request-URI's user; a user of the host the access
%% rule lets be called (403), and an account of it (404).
callee(#sip{hdrs = Hdrs, uri = #uri{user = RUser}}, Host) ->
    Name = case esip:get_hdr(<<"x-xmpp-to">>, Hdrs) of
	       V when is_binary(V), V /= <<>> -> sip_unescape(V);
	       _ -> sip_unescape(RUser)
	   end,
    Full = case binary:match(Name, <<"@">>) of
	       nomatch -> <<Name/binary, "@", Host/binary>>;
	       _ -> Name
	   end,
    case Name /= <<>> andalso catch jid:decode(Full) of
	#jid{luser = U, lserver = Host, lresource = <<>>} = JID when U /= <<>> ->
	    case allowed(Host, JID) of
		false -> {error, 403};
		true ->
		    case ejabberd_auth:user_exists(U, Host) of
			true -> {ok, JID};
			false -> {error, 404}
		    end
	    end;
	_ ->
	    {error, 403}
    end.

make_response(Req, Status, Hdrs) ->
    esip:make_response(Req, #sip{type = response, status = Status, hdrs = Hdrs}, esip:make_tag()).

allow() ->
    [<<"INVITE">>, <<"ACK">>, <<"CANCEL">>, <<"BYE">>, <<"OPTIONS">>, <<"INFO">>, <<"UPDATE">>,
     <<"REGISTER">>].

is_my_host(Host) ->
    gen_mod:is_loaded(Host, ?MODULE).

nameprep(Host) ->
    jid:nameprep(Host).
