%%% anotherim-server: this is ejabberd 26.09's src/mod_sip.erl with these
%%% changes, which upstream.patch (beside src/) offers to ProcessOne:
%%%
%%%   sip_credentials  a SIP digest credential per account, independent of
%%%                    the XMPP password: "user@host" mapped to a plaintext
%%%                    password or "HA1:<32 hex>", MD5(user:realm:password)
%%%                    with the realm the host. check_auth consults it
%%%                    first; an account absent from it is authenticated as
%%%                    before, which needs a plaintext XMPP password and so
%%%                    fails under auth_password_format: scram.
%%%   access           an access rule (default all) an account must match to
%%%                    REGISTER or to send an authenticated request as a
%%%                    local sender; a refused one is answered 403.
%%%   in-dialog        a local sender's request within a dialog set up
%%%                    through this proxy, carrying the Record-Route it
%%%                    signed (mod_sip_proxy:is_signed_dialog_request/2),
%%%                    is let through without a Proxy-Authorization, as the
%%%                    ACK always was: a BYE, re-INVITE, UPDATE or INFO
%%%                    continues the dialog without a new challenge.
%%%   nonces           the digest nonce is no longer random and forgotten
%%%                    but "<unix time>.<HMAC-SHA256 of it and the realm
%%%                    under the cluster's shared key>": one this server did
%%%                    not mint is refused, one older than NONCE_LIFETIME is
%%%                    challenged again with stale=true, so a captured
%%%                    Authorization stops working after five minutes.
%%%
%%% Everything else is the release's own. The beams (this, mod_sip_opt and
%%% mod_sip_proxy) replace the release's (the image copies them over;
%%% module-deb.sh's package diverts the release's files), so they must be
%%% rebuilt from the sources of any other ejabberd release before they go
%%% beside one.
%%%-------------------------------------------------------------------
%%%-------------------------------------------------------------------
%%% File    : mod_sip.erl
%%% Author  : Evgeny Khramtsov <ekhramtsov@process-one.net>
%%% Purpose : SIP RFC-3261
%%% Created : 21 Apr 2014 by Evgeny Khramtsov <ekhramtsov@process-one.net>
%%%
%%%
%%% ejabberd, Copyright (C) 2014-2026   ProcessOne
%%%
%%% This program is free software; you can redistribute it and/or
%%% modify it under the terms of the GNU General Public License as
%%% published by the Free Software Foundation; either version 2 of the
%%% License, or (at your option) any later version.
%%%
%%% This program is distributed in the hope that it will be useful,
%%% but WITHOUT ANY WARRANTY; without even the implied warranty of
%%% MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
%%% General Public License for more details.
%%%
%%% You should have received a copy of the GNU General Public License along
%%% with this program; if not, write to the Free Software Foundation, Inc.,
%%% 51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
%%%
%%%-------------------------------------------------------------------

-module(mod_sip).
-protocol({rfc, 3261}).

-include("logger.hrl").
-include("translate.hrl").

-ifndef(SIP).
-export([start/2, stop/1, depends/2, mod_options/1, mod_doc/0]).
start(_, _) ->
    ?CRITICAL_MSG("ejabberd is not compiled with SIP support", []),
    {error, sip_not_compiled}.
stop(_) ->
    ok.
depends(_, _) ->
    [].
mod_options(_) ->
    [].
mod_doc() ->
    #{desc => [?T("SIP support has not been enabled.")]}.
-else.
-behaviour(gen_mod).
-behaviour(esip).

%% API
-export([start/2, stop/1, reload/3,
	 make_response/2, is_my_host/1, at_my_host/1]).

%% Exported for testing (GHSA-8j9p-hpfg-5cg3 security fixes)
-ifdef(TEST).
-export([action/2, action_route/4, check_auth/3, make_nonce/2]).
-endif.

-export([data_in/2, data_out/2, message_in/2,
	 message_out/2, request/2, request/3, response/2,
	 locate/1, mod_opt_type/1, mod_options/1, depends/2,
         mod_doc/0]).

-include_lib("esip/include/esip.hrl").
-include_lib("xmpp/include/jid.hrl").

%% How long a digest nonce is good for, in seconds.
-define(NONCE_LIFETIME, 300).

%%%===================================================================
%%% API
%%%===================================================================
start(_Host, _Opts) ->
    ejabberd:start_app(esip),
    esip:set_config_value(max_server_transactions, 10000),
    esip:set_config_value(max_client_transactions, 10000),
    esip:set_config_value(
      software, <<"ejabberd ", (ejabberd_option:version())/binary>>),
    esip:set_config_value(module, ?MODULE),
    Spec = {mod_sip_registrar, {mod_sip_registrar, start_link, []},
	    transient, 2000, worker, [mod_sip_registrar]},
    TmpSupSpec = {mod_sip_proxy_sup,
		  {ejabberd_tmp_sup, start_link,
		   [mod_sip_proxy_sup, mod_sip_proxy]},
		  permanent, infinity, supervisor, [ejabberd_tmp_sup]},
    supervisor:start_child(ejabberd_gen_mod_sup, Spec),
    supervisor:start_child(ejabberd_gen_mod_sup, TmpSupSpec),
    ok.

stop(_Host) ->
    ok.

reload(_Host, _NewOpts, _OldOpts) ->
    ok.

depends(_Host, _Opts) ->
    [].

data_in(Data, #sip_socket{type = Transport,
                          addr = {MyIP, MyPort},
                          peer = {PeerIP, PeerPort}}) ->
    ?DEBUG(
       "SIP [~p/in] ~ts:~p -> ~ts:~p:~n~ts",
       [Transport, inet_parse:ntoa(PeerIP), PeerPort,
	inet_parse:ntoa(MyIP), MyPort, Data]).

data_out(Data, #sip_socket{type = Transport,
                           addr = {MyIP, MyPort},
                           peer = {PeerIP, PeerPort}}) ->
    ?DEBUG(
       "SIP [~p/out] ~ts:~p -> ~ts:~p:~n~ts",
       [Transport, inet_parse:ntoa(MyIP), MyPort,
	inet_parse:ntoa(PeerIP), PeerPort, Data]).

message_in(#sip{type = request, method = M} = Req, SIPSock)
  when M /= <<"ACK">>, M /= <<"CANCEL">> ->
    case action(Req, SIPSock) of
        {relay, _LServer} ->
            ok;
        Action ->
            request(Req, SIPSock, undefined, Action)
    end;
message_in(ping, SIPSock) ->
    mod_sip_registrar:ping(SIPSock);
message_in(_, _) ->
    ok.

message_out(_, _) ->
    ok.

response(_Resp, _SIPSock) ->
    ok.

request(#sip{method = <<"ACK">>} = Req, SIPSock) ->
    case action(Req, SIPSock) of
	{relay, LServer} ->
	    mod_sip_proxy:route(Req, LServer, [{authenticated, true}]);
	{proxy_auth, LServer} ->
	    mod_sip_proxy:route(Req, LServer, [{authenticated, false}]);
	{proxy_auth, LServer, stale} ->
	    mod_sip_proxy:route(Req, LServer, [{authenticated, false}]);
	_ ->
	    ok
    end;
request(_Req, _SIPSock) ->
    ok.

request(Req, SIPSock, TrID) ->
    request(Req, SIPSock, TrID, action(Req, SIPSock)).

request(Req, SIPSock, TrID, Action) ->
    case Action of
        to_me ->
            process(Req, SIPSock);
        register ->
            mod_sip_registrar:request(Req, SIPSock);
        loop ->
            make_response(Req, #sip{status = 483, type = response});
        {unsupported, Require} ->
            make_response(Req, #sip{status = 420,
                                    type = response,
                                    hdrs = [{'unsupported',
                                             Require}]});
        {relay, LServer} ->
            case mod_sip_proxy:start(LServer, []) of
                {ok, Pid} ->
                    mod_sip_proxy:route(Req, SIPSock, TrID, Pid),
                    {mod_sip_proxy, route, [Pid]};
                Err ->
		    ?WARNING_MSG("Failed to proxy request ~p: ~p", [Req, Err]),
                    Err
            end;
        {proxy_auth, LServer} ->
            make_response(
              Req,
              #sip{status = 407,
                   type = response,
                   hdrs = [{'proxy-authenticate',
                            make_auth_hdr(LServer, false)}]});
        {proxy_auth, LServer, stale} ->
            make_response(
              Req,
              #sip{status = 407,
                   type = response,
                   hdrs = [{'proxy-authenticate',
                            make_auth_hdr(LServer, true)}]});
        {auth, LServer} ->
            make_response(
              Req,
              #sip{status = 401,
                   type = response,
                   hdrs = [{'www-authenticate',
                            make_auth_hdr(LServer, false)}]});
        {auth, LServer, stale} ->
            make_response(
              Req,
              #sip{status = 401,
                   type = response,
                   hdrs = [{'www-authenticate',
                            make_auth_hdr(LServer, true)}]});
        deny ->
            make_response(Req, #sip{status = 403,
                                    type = response});
        not_found ->
            make_response(Req, #sip{status = 480,
                                    type = response});
        malformed ->
            make_response(Req, #sip{status = 400,
                                    type = response})
    end.

locate(_SIPMsg) ->
    ok.

find(#uri{user = User, host = Host}) ->
    LUser = jid:nodeprep(User),
    LServer = jid:nameprep(Host),
    if LUser == <<"">> ->
	    to_me;
       true ->
	    case mod_sip_registrar:find_sockets(LUser, LServer) of
		[] ->
		    not_found;
		[_|_] ->
		    {relay, LServer}
	    end
    end.

%%%===================================================================
%%% Internal functions
%%%===================================================================
action(#sip{method = <<"REGISTER">>, type = request, hdrs = Hdrs,
            uri = #uri{user = <<"">>} = URI} = Req, SIPSock) ->
    case at_my_host(URI) of
	true ->
	    Require = esip:get_hdrs('require', Hdrs) -- supported(),
	    case Require of
		[_|_] ->
		    {unsupported, Require};
		_ ->
		    {_, ToURI, _} = esip:get_hdr('to', Hdrs),
		    case at_my_host(ToURI) of
			true ->
			    case check_auth(Req, 'authorization', SIPSock) of
				true ->
				    case is_allowed(ToURI) of
					true -> register;
					false -> deny
				    end;
				false ->
				    {auth, jid:nameprep(ToURI#uri.host)};
				stale ->
				    {auth, jid:nameprep(ToURI#uri.host), stale}
			    end;
			false ->
			    deny
		    end
	    end;
	false ->
	    deny
    end;
action(#sip{method = Method, hdrs = Hdrs, type = request} = Req, SIPSock) ->
    case esip:get_hdr('max-forwards', Hdrs) of
        0 when Method == <<"OPTIONS">> ->
            to_me;
        0 ->
            loop;
        _ ->
	    Require = esip:get_hdrs('proxy-require', Hdrs) -- supported(),
            case Require of
                [_|_] ->
                    {unsupported, Require};
                _ ->
                    %% RFC 3261 Section 8.1.1.3/8.1.1.4: There MUST be
                    %% exactly one From and one To header field value
                    case {esip:get_hdrs('from', Hdrs), esip:get_hdrs('to', Hdrs)} of
                        {[{_, FromURI, _}], [{_, ToURI, _}]} ->
                            action_route(FromURI, ToURI, Req, SIPSock);
                        _ ->
                            malformed
                    end
            end
    end.

action_route(FromURI, ToURI, Req, SIPSock) ->
    case at_my_host(FromURI) of
        true ->
            %% Local sender: require proxy-authorization, or, within a
            %% dialog set up through this proxy, its signed Route
            LServer = jid:nameprep(FromURI#uri.host),
            case check_auth(Req, 'proxy-authorization', SIPSock) of
                true ->
                    route_local(FromURI, ToURI, LServer);
                Res ->
                    case mod_sip_proxy:is_signed_dialog_request(Req, LServer) of
                        true ->
                            route_local(FromURI, ToURI, LServer);
                        false ->
                            challenge(proxy_auth, FromURI#uri.host, Res)
                    end
            end;
        false ->
            case at_my_host(ToURI) of
                true ->
                    %% External sender to local recipient: require authentication
                    %% to prevent caller-ID spoofing (GHSA-8j9p-hpfg-5cg3)
                    case check_auth(Req, 'proxy-authorization', SIPSock) of
                        true ->
                            find(ToURI);
                        Res ->
                            challenge(proxy_auth, ToURI#uri.host, Res)
                    end;
                false ->
                    deny
            end
    end.

route_local(FromURI, ToURI, LServer) ->
    case {is_allowed(FromURI), at_my_host(ToURI)} of
	{false, _} ->
	    deny;
	{true, true} ->
	    find(ToURI);
	{true, false} ->
	    {relay, LServer}
    end.

challenge(Type, Host, false) ->
    {Type, Host};
challenge(Type, Host, stale) ->
    {Type, Host, stale}.

%% true, false, or stale: the digest right but its nonce too old.
check_auth(#sip{method = <<"CANCEL">>}, _, _SIPSock) ->
    true;
check_auth(#sip{method = Method, hdrs = Hdrs, body = Body}, AuthHdr, _SIPSock) ->
    Issuer = case AuthHdr of
                 'authorization' ->
                     to;
                 'proxy-authorization' ->
                     from
             end,
    {_, #uri{user = User, host = Host}, _} = esip:get_hdr(Issuer, Hdrs),
    LUser = jid:nodeprep(User),
    LServer = jid:nameprep(Host),
    case lists:filter(
           fun({_, Params}) ->
                   Username = esip:get_param(<<"username">>, Params),
                   Realm = esip:get_param(<<"realm">>, Params),
                   (LUser == esip:unquote(Username))
                       and (LServer == esip:unquote(Realm))
           end, esip:get_hdrs(AuthHdr, Hdrs)) of
        [{_, Params} = Auth|_] ->
	    Digest = case sip_credential(LUser, LServer) of
			 {password, Password} ->
			     esip:check_auth(Auth, Method, Body, Password);
			 {ha1, HA1} ->
			     check_auth_ha1(Auth, Method, Body, HA1);
			 none ->
			     check_auth_xmpp(Auth, Method, Body, LUser, LServer)
		     end,
	    Digest andalso
		check_nonce(esip:unquote(esip:get_param(<<"nonce">>, Params)), LServer);
        [] ->
            false
    end.

%% The account's own SIP credential (sip_credentials), when it has one.
sip_credential(LUser, LServer) ->
    case is_my_host(LServer) of
	true ->
	    maps:get({LUser, LServer}, mod_sip_opt:sip_credentials(LServer), none);
	false ->
	    none
    end.

%% Without one, the XMPP password, which must be stored in plaintext.
check_auth_xmpp(Auth, Method, Body, LUser, LServer) ->
    case ejabberd_auth:get_password_s(LUser, LServer) of
	<<"">> ->
	    false;
	Password when is_binary(Password) ->
	    esip:check_auth(Auth, Method, Body, Password);
	_ScramedPassword ->
	    ?ERROR_MSG("Unable to authenticate ~ts@~ts against SCRAM'ed "
		       "password", [LUser, LServer]),
	    false
    end.

%% esip:check_auth/4 (RFC 2617 digest, MD5 and MD5-sess, qop auth and
%% auth-int) from H(A1) = MD5(username:realm:password) instead of the
%% password.
check_auth_ha1({Type, Params}, Method, Body, HA1) ->
    Get = fun(Name) -> esip:unquote(esip:get_param(Name, Params)) end,
    Nonce = Get(<<"nonce">>),
    CNonce = Get(<<"cnonce">>),
    A1 = case {str:to_lower(Type), str:to_lower(Get(<<"algorithm">>))} of
	     {<<"digest">>, <<"">>} -> HA1;
	     {<<"digest">>, <<"md5">>} -> HA1;
	     {<<"digest">>, <<"md5-sess">>} -> md5_hex([HA1, $:, Nonce, $:, CNonce]);
	     _ -> unsupported
	 end,
    NewMethod = case Method of
		    <<"ACK">> -> <<"INVITE">>;
		    _ -> Method
		end,
    QOP = Get(<<"qop">>),
    A2 = case str:to_lower(QOP) of
	     <<"auth-int">> -> [NewMethod, $:, Get(<<"uri">>), $:, md5_hex(Body)];
	     _ -> [NewMethod, $:, Get(<<"uri">>)]
	 end,
    Response = str:to_lower(Get(<<"response">>)),
    case {A1, QOP} of
	{unsupported, _} ->
	    false;
	{_, <<"">>} ->
	    Response == md5_hex([A1, $:, Nonce, $:, md5_hex(A2)]);
	_ ->
	    Response == md5_hex([A1, $:, Nonce, $:, Get(<<"nc">>), $:, CNonce,
				 $:, QOP, $:, md5_hex(A2)])
    end.

md5_hex(Data) ->
    esip:hex_encode(erlang:md5(Data)).

%% Whether the account of URI, a local one, may use SIP (access).
is_allowed(#uri{user = User, host = Host}) ->
    LServer = jid:nameprep(Host),
    case jid:make(User, LServer) of
	error ->
	    false;
	JID ->
	    acl:match_rule(LServer, mod_sip_opt:access(LServer), JID) == allow
    end.

allow() ->
    [<<"OPTIONS">>, <<"REGISTER">>].

supported() ->
    [<<"path">>, <<"outbound">>].

process(#sip{method = <<"OPTIONS">>} = Req, _) ->
    make_response(Req, #sip{type = response, status = 200,
                            hdrs = [{'allow', allow()},
				    {'supported', supported()}]});
process(#sip{method = <<"REGISTER">>} = Req, _) ->
    make_response(Req, #sip{type = response, status = 400});
process(Req, _) ->
    make_response(Req, #sip{type = response, status = 405,
			    hdrs = [{'allow', allow()}]}).

make_auth_hdr(LServer, Stale) ->
    {<<"Digest">>, [{<<"realm">>, esip:quote(LServer)},
                    {<<"qop">>, esip:quote(<<"auth">>)},
                    {<<"nonce">>, esip:quote(make_nonce(LServer, erlang:system_time(second)))}
		    | [{<<"stale">>, <<"true">>} || Stale]]}.

%% A nonce that proves itself: when it was minted, and for which realm, by
%% this server (any node of its cluster).
make_nonce(LServer, Time) ->
    TS = integer_to_binary(Time),
    <<TS/binary, $., (nonce_mac(LServer, TS))/binary>>.

nonce_mac(LServer, TS) ->
    esip:hex_encode(crypto:mac(hmac, sha256, ejabberd_config:get_shared_key(),
			       [<<"mod_sip nonce:">>, LServer, $:, TS])).

%% true for a nonce minted here for LServer within NONCE_LIFETIME, stale
%% for an older one, false for any other.
check_nonce(Nonce, LServer) ->
    try
	[TS, MAC] = binary:split(Nonce, <<".">>),
	Expected = nonce_mac(LServer, TS),
	true = byte_size(MAC) == byte_size(Expected) andalso
	    crypto:hash_equals(MAC, Expected),
	Age = erlang:system_time(second) - binary_to_integer(TS),
	if Age < 0 -> false;
	   Age > ?NONCE_LIFETIME -> stale;
	   true -> true
	end
    catch _:_ ->
	    false
    end.

make_response(Req, Resp) ->
    esip:make_response(Req, Resp, esip:make_tag()).

at_my_host(#uri{host = Host}) ->
    is_my_host(jid:nameprep(Host)).

is_my_host(LServer) ->
    gen_mod:is_loaded(LServer, ?MODULE).

mod_opt_type(access) ->
    econf:acl();
mod_opt_type(always_record_route) ->
    econf:bool();
mod_opt_type(flow_timeout_tcp) ->
    econf:timeout(second);
mod_opt_type(flow_timeout_udp) ->
    econf:timeout(second);
mod_opt_type(record_route) ->
    econf:sip_uri();
mod_opt_type(routes) ->
    econf:list(econf:sip_uri());
mod_opt_type(sip_credentials) ->
    econf:map(
      econf:and_then(
	econf:jid(),
	fun(#jid{luser = LUser, lserver = LServer, lresource = <<"">>})
	      when LUser /= <<"">> ->
		{LUser, LServer};
	   (JID) ->
		econf:fail({bad_jid, jid:encode(JID)})
	end),
      econf:and_then(
	econf:non_empty(econf:binary()),
	fun(<<"HA1:", _/binary>> = Val) ->
		<<"HA1:", HA1/binary>> =
		    (econf:binary("^HA1:[0-9a-fA-F]{32}$"))(Val),
		{ha1, str:to_lower(HA1)};
	   (Password) ->
		{password, Password}
	end),
      [unique, {return, map}]);
mod_opt_type(via) ->
    econf:list(
      fun(L) when is_list(L) ->
              (econf:and_then(
                 econf:options(
                   #{type => econf:enum([tcp, tls, udp]),
                     host => econf:domain(),
                     port => econf:port()},
                   [{required, [type, host]}]),
                 fun(Opts) ->
                         Type = proplists:get_value(type, Opts),
                         Host = proplists:get_value(host, Opts),
                         Port = proplists:get_value(port, Opts),
                         {Type, {Host, Port}}
                 end))(L);
         (U) ->
              (econf:and_then(
                 econf:url([tls, tcp, udp]),
                 fun(URI) ->
                         {ok, Type, _UserInfo, Host, Port, _, _} =
                            misc:uri_parse(URI),
                         {list_to_atom(Type), {unicode:characters_to_binary(Host), Port}}
                 end))(U)
      end, [unique]).

-spec mod_options(binary()) -> [{via, [{tcp | tls | udp, {binary(), 1..65535}}]} |
				{sip_credentials, #{{binary(), binary()} =>
							{password | ha1, binary()}}} |
				{atom(), term()}].
mod_options(Host) ->
    Route = #uri{scheme = <<"sip">>,
		 host = Host,
		 params = [{<<"lr">>, <<>>}]},
    [{access, all},
     {always_record_route, true},
     {flow_timeout_tcp, timer:seconds(120)},
     {flow_timeout_udp, timer:seconds(29)},
     {record_route, Route},
     {routes, [Route]},
     {sip_credentials, #{}},
     {via, []}].

mod_doc() ->
    #{desc =>
          [?T("This module adds SIP proxy/registrar support "
              "for the corresponding virtual host."), "",
           ?T("NOTE: It is not enough to just load this module. "
              "You should also configure listeners and DNS records "
              "properly. For details see the section about the "
              "_`listen.md#ejabberd_sip|ejabberd_sip`_ listen module "
              "in the ejabberd Documentation.")],
      opts =>
          [{access,
            #{value => ?T("AccessName"),
              desc =>
                  ?T("The access rule an account must match to register "
                     "with the SIP registrar or to send an authenticated "
                     "request as a local sender through the proxy; a "
                     "refused account is answered '403'. "
                     "The default value is 'all'.")}},
           {always_record_route,
            #{value => "true | false",
              desc =>
                  ?T("Always insert \"Record-Route\" header into "
                     "SIP messages. With this approach it is possible to bypass "
                     "NATs/firewalls a bit more easily. "
                     "The default value is 'true'.")}},
           {flow_timeout_tcp,
            #{value => "timeout()",
              desc =>
                  ?T("The option sets a keep-alive timer for "
                     "https://tools.ietf.org/html/rfc5626[SIP outbound] "
                     "TCP connections. The default value is '2' minutes.")}},
           {flow_timeout_udp,
            #{value => "timeout()",
              desc =>
                  ?T("The options sets a keep-alive timer for "
                     "https://tools.ietf.org/html/rfc5626[SIP outbound] "
                     "UDP connections. The default value is '29' seconds.")}},
           {record_route,
            #{value => ?T("URI"),
              desc =>
                  ?T("When the option 'always_record_route' is set to "
                     "'true' or when https://tools.ietf.org/html/rfc5626"
                     "[SIP outbound] is utilized, ejabberd inserts "
                     "\"Record-Route\" header field with this 'URI' into "
                     "a SIP message. The default is a SIP URI constructed "
                     "from the virtual host on which the module is loaded.")}},
           {routes,
            #{value => "[URI, ...]",
              desc =>
                  ?T("You can set a list of SIP URIs of routes pointing "
                     "to this SIP proxy server. The default is a list containing "
                     "a single SIP URI constructed from the virtual host "
                     "on which the module is loaded.")}},
           {sip_credentials,
            #{value => "{JID: Password | HA1}",
              desc =>
                  ?T("SIP digest credentials independent of the accounts' "
                     "XMPP passwords, for servers that store those "
                     "SCRAM-hashed. Each key is an account's bare JID "
                     "'user@host', each value the account's SIP password "
                     "in plaintext or \"HA1:\" followed by the 32 hex "
                     "digits of MD5(\"user:realm:password\"), so that the "
                     "configuration need not hold the password; the realm "
                     "is the host. An account listed here is authenticated "
                     "against this credential only; an account not listed "
                     "is authenticated against its XMPP password, which "
                     "must then be stored in plaintext. Only the entries "
                     "of the host the module is loaded on are consulted. "
                     "The default is none.")}},
           {via,
            #{value => "[URI, ...]",
              desc =>
                  ?T("A list to construct \"Via\" headers for "
                     "inserting them into outgoing SIP messages. "
                     "This is useful if you're running your SIP proxy "
                     "in a non-standard network topology. Every 'URI' "
                     "element in the list must be in the form of "
                     "\"scheme://host:port\", where \"transport\" "
                     "must be 'tls', 'tcp', or 'udp', \"host\" must "
                     "be a domain name or an IP address and \"port\" "
                     "must be an internet port number. Note that all "
                     "parts of the 'URI' are mandatory (e.g. you "
                     "cannot omit \"port\" or \"scheme\").")}}],
      example =>
          ["modules:",
           "  mod_sip:",
           "    access: sip_users",
           "    sip_credentials:",
           "      \"alice@example.com\": \"HA1:5d41402abc4b2a76b9719d911017c592\"",
           "      \"bob@example.com\": \"secret\"",
           "    always_record_route: false",
           "    record_route: \"sip:example.com;lr\"",
           "    routes:",
           "      - \"sip:example.com;lr\"",
           "      - \"sip:sip.example.com;lr\"",
           "    flow_timeout_udp: 30 sec",
           "    flow_timeout_tcp: 1 min",
           "    via:",
           "      - tls://sip-tls.example.com:5061",
           "      - tcp://sip-tcp.example.com:5060",
           "      - udp://sip-udp.example.com:5060"]}.

-endif.
