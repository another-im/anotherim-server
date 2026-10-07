%%% mod_s3_upload: HTTP File Upload (XEP-0363) into an S3 bucket.
%%%
%%% A slot is two URLs and no bytes through ejabberd: a PUT URL presigned
%%% (AWS Signature Version 4, query string) for exactly the size the client
%%% asked for, and the GET URL the object will have. The bucket's store
%%% (RustFS, Garage, anything speaking S3) checks the signature, the expiry
%%% and the size; the bucket's own policy makes objects readable to anyone
%%% with the URL, its lifecycle rule expires them, its CORS rule lets a
%%% browser in (README.md, ejabberd/store-init.sh).
%%%
%%% Derived from ejabberd-contrib's mod_s3_upload (Roman Hargrave, 2022;
%%% GPL-2.0-or-later, as this file is). What differs, each a failure of
%%% the original against a real store or a leak:
%%%
%%%   - the signed host carries the endpoint's port; without it every
%%%     signature for an endpoint on a port of its own was refused
%%%   - the query is RFC 3986 encoded as SigV4 wants (%20, not "+")
%%%   - Content-Length is a signed header, so the store refuses a PUT of
%%%     any other size: max_size holds, where it was the client's word
%%%   - the object's key is random and the file's name only, not the hash
%%%     of the uploader's JID, which tied every upload to its account for
%%%     anyone who could guess the JID
%%%   - a name's "/" and control characters are replaced, an empty one is
%%%     "file", a long one is cut; bucket_url gets its trailing "/"
%%%   - no x-amz-acl, no Content-Type in the URL (neither was enforced)
%%%
%%% This file is free software; you can redistribute it and/or modify it
%%% under the terms of the GNU General Public License as published by the
%%% Free Software Foundation; either version 2 of the License, or (at your
%%% option) any later version. It is distributed WITHOUT ANY WARRANTY; see
%%% the GNU General Public License for more details.
-module(mod_s3_upload).
-behaviour(gen_mod).
-behaviour(gen_server).

-protocol({xep, 363, '1.1.0'}).

-export([start/2, stop/1, reload/3, depends/2, mod_opt_type/1, mod_options/1, mod_doc/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-include_lib("xmpp/include/xmpp.hrl").
-include("logger.hrl").
-include("translate.hrl").

-ifdef(TEST).
-compile([export_all, nowarn_export_all]).
-endif.

%% The longest file name kept in a key, in characters.
-define(MAX_NAME, 100).

-record(state, {server_host :: binary(),
		jids        :: [binary()],
		name        :: binary(),
		access      :: atom(),
		max_size    :: pos_integer(),
		bucket_url  :: binary(),
		get_url     :: binary(),
		region      :: binary(),
		key_id      :: binary(),
		secret      :: binary(),
		ttl         :: pos_integer()}).

%%--------------------------------------------------------------------
%% gen_mod
%%--------------------------------------------------------------------
start(ServerHost, Opts) ->
    gen_mod:start_child(?MODULE, ServerHost, Opts).

stop(ServerHost) ->
    gen_mod:stop_child(?MODULE, ServerHost).

reload(ServerHost, NewOpts, _OldOpts) ->
    gen_server:cast(gen_mod:get_module_proc(ServerHost, ?MODULE), {reload, NewOpts}).

depends(_Host, _Opts) ->
    [].

mod_opt_type(bucket_url) -> econf:url([http, https]);
mod_opt_type(download_url) -> econf:url([http, https]);
mod_opt_type(region) -> econf:binary();
mod_opt_type(access_key_id) -> econf:binary();
mod_opt_type(access_key_secret) -> econf:binary();
mod_opt_type(max_size) -> econf:pos_int();
mod_opt_type(put_ttl) -> econf:int(1, 604800);
mod_opt_type(name) -> econf:binary();
mod_opt_type(access) -> econf:acl();
mod_opt_type(hosts) -> econf:hosts().

mod_options(Host) ->
    [{bucket_url, undefined},
     {download_url, undefined},
     {region, <<"us-east-1">>},
     {access_key_id, undefined},
     {access_key_secret, undefined},
     {max_size, 104857600},
     {put_ttl, 600},
     {name, <<"File upload">>},
     {access, local},
     {hosts, [<<"upload.", Host/binary>>]}].

mod_doc() ->
    #{desc => ["HTTP File Upload (XEP-0363) into an S3 bucket: presigned PUT "
	       "URLs, no bytes through ejabberd (ejabberd/modules/mod_s3_upload)."],
      opts => [{bucket_url, #{value => "URL", desc => "The bucket, path style: 'https://files.example.org/upload/'."}},
	       {download_url, #{value => "URL", desc => "Where the objects are read, when not at bucket_url."}},
	       {region, #{value => "Region", desc => "The store's region; the default is 'us-east-1'."}},
	       {access_key_id, #{value => "Id", desc => "The access key."}},
	       {access_key_secret, #{value => "Secret", desc => "Its secret."}},
	       {max_size, #{value => "Bytes", desc => "The largest file; the default is 100 MiB."}},
	       {put_ttl, #{value => "Seconds", desc => "How long a PUT URL is good for; the default is '600'."}},
	       {name, #{value => "Name", desc => "The service's name in disco#info."}},
	       {access, #{value => "AccessName", desc => "Who may ask for a slot; the default is 'local'."}},
	       {hosts, #{value => "[Host]", desc => "The service's JIDs; the default is 'upload.@HOST@'."}}]}.

%%--------------------------------------------------------------------
%% gen_server: the process that holds the routes
%%--------------------------------------------------------------------
init([ServerHost, Opts]) ->
    State = state(ServerHost, Opts),
    route(ServerHost, [], State#state.jids),
    {ok, State}.

handle_call(_Request, _From, State) ->
    {reply, {error, badarg}, State}.

handle_cast({reload, Opts}, #state{server_host = ServerHost, jids = Old}) ->
    State = state(ServerHost, Opts),
    route(ServerHost, Old, State#state.jids),
    {noreply, State};
handle_cast(_Request, State) ->
    {noreply, State}.

handle_info({route, #iq{type = T} = IQ}, State) when T == get; T == set ->
    try xmpp:decode_els(IQ) of
	Decoded -> ejabberd_router:route(answer(Decoded, State))
    catch _:{xmpp_codec, Why} ->
	    ejabberd_router:route_error(IQ, xmpp:err_bad_request(xmpp:io_format_error(Why), IQ#iq.lang))
    end,
    {noreply, State};
handle_info(_Info, State) ->
    {noreply, State}.

state(ServerHost, Opts) ->
    Get = fun(Opt) -> gen_mod:get_opt(Opt, Opts) end,
    Bucket = slash(Get(bucket_url)),
    #state{server_host = ServerHost,
	   jids = [misc:expand_keyword(<<"@HOST@">>, J, ServerHost) || J <- Get(hosts)],
	   name = Get(name), access = Get(access), max_size = Get(max_size),
	   bucket_url = Bucket,
	   get_url = case Get(download_url) of undefined -> Bucket; D -> slash(D) end,
	   region = Get(region), key_id = Get(access_key_id), secret = Get(access_key_secret),
	   ttl = Get(put_ttl)}.

slash(URL) ->
    case binary:last(URL) of $/ -> URL; _ -> <<URL/binary, $/>> end.

route(ServerHost, Old, New) ->
    [ejabberd_router:register_route(J, ServerHost) || J <- New],
    [ejabberd_router:unregister_route(J) || J <- Old -- New],
    ok.

%%--------------------------------------------------------------------
%% The service
%%--------------------------------------------------------------------
answer(#iq{type = get, sub_els = [#disco_info{node = <<>>}]} = IQ, State) ->
    xmpp:make_iq_result(IQ, disco_info(IQ#iq.lang, State));
answer(#iq{type = get, sub_els = [#disco_items{node = <<>>}]} = IQ, _State) ->
    xmpp:make_iq_result(IQ, #disco_items{});
answer(#iq{type = get, from = From, lang = Lang,
	   sub_els = [#upload_request_0{filename = Name, size = Size}]} = IQ,
       #state{server_host = ServerHost, access = Access, max_size = Max} = State) ->
    case acl:match_rule(ServerHost, Access, From) of
	deny ->
	    xmpp:make_error(IQ, xmpp:err_forbidden(?T("Access denied by service policy"), Lang));
	allow when Size > Max ->
	    Error = xmpp:err_not_acceptable({?T("File larger than ~B bytes"), [Max]}, Lang),
	    TooLarge = #upload_file_too_large{'max-file-size' = Max, xmlns = ?NS_HTTP_UPLOAD_0},
	    xmpp:make_error(IQ, xmpp:set_els(Error, [TooLarge | xmpp:get_els(Error)]));
	allow ->
	    {Put, Get} = slot(Name, Size, State, erlang:system_time(second)),
	    ?INFO_MSG("Upload slot for ~ts: ~B bytes", [jid:encode(From), Size]),
	    xmpp:make_iq_result(IQ, #upload_slot_0{put = Put, get = Get, xmlns = ?NS_HTTP_UPLOAD_0})
    end;
answer(#iq{type = set, lang = Lang} = IQ, _State) ->
    xmpp:make_error(IQ, xmpp:err_not_allowed(?T("Value 'set' of 'type' attribute is not allowed"), Lang));
answer(#iq{lang = Lang} = IQ, _State) ->
    xmpp:make_error(IQ, xmpp:err_service_unavailable(?T("No module is handling this query"), Lang)).

disco_info(Lang, #state{name = Name, max_size = Max}) ->
    #disco_info{identities = [#identity{category = <<"store">>, type = <<"file">>,
					name = translate:translate(Lang, Name)}],
		features = [?NS_HTTP_UPLOAD_0, ?NS_DISCO_INFO, ?NS_DISCO_ITEMS],
		xdata = [#xdata{type = result,
				fields = http_upload:encode([{'max-file-size', Max}],
							    ?NS_HTTP_UPLOAD_0, Lang)}]}.

%% {PUT URL, GET URL} for a file of Size bytes named Name, at Now (seconds).
slot(Name, Size, #state{bucket_url = Bucket, get_url = GetBase} = State, Now) ->
    Key = <<(random_segment())/binary, $/, (encode(safe_name(Name), path))/binary>>,
    {presign_put(<<Bucket/binary, Key/binary>>, Size, State, Now), <<GetBase/binary, Key/binary>>}.

%% 128 random bits.
random_segment() ->
    hex(crypto:strong_rand_bytes(16)).

%% The last segment of the key: the name as the client gave it, minus
%% what would make it a path or an unprintable one.
safe_name(Name) ->
    Clean = re:replace(Name, "[/\\\\\\x00-\\x1f\\x7f]", "_", [global, unicode, {return, binary}]),
    case unicode:characters_to_binary(string:slice(Clean, 0, ?MAX_NAME)) of
	Short when Short == <<>>; Short == <<".">>; Short == <<"..">> -> <<"file">>;
	Short -> Short
    end.

%%--------------------------------------------------------------------
%% AWS Signature Version 4, the query-string form
%% (docs.aws.amazon.com/AmazonS3/latest/API/sigv4-query-string-auth.html)
%%--------------------------------------------------------------------
presign_put(URL, Size, State, Now) ->
    presign(<<"PUT">>, URL, [{<<"content-length">>, integer_to_binary(Size)}], State, Now).

%% URL's path must be encoded already (encode/2, path); Headers are the
%% ones signed besides host, names in lower case.
presign(Method, URL, Headers, #state{region = Region, key_id = KeyId, secret = Secret, ttl = TTL}, Now) ->
    #{path := Path} = Parsed = uri_string:parse(URL),
    {{Y, Mo, D}, {H, Mi, S}} = calendar:system_time_to_universal_time(Now, second),
    Date = iolist_to_binary(io_lib:format("~4..0B~2..0B~2..0B", [Y, Mo, D])),
    Time = iolist_to_binary(io_lib:format("~sT~2..0B~2..0B~2..0BZ", [Date, H, Mi, S])),
    Scope = <<Date/binary, $/, Region/binary, "/s3/aws4_request">>,
    Signed = lists:keysort(1, [{<<"host">>, host(Parsed)} | Headers]),
    SignedNames = lists:join(<<";">>, [N || {N, _} <- Signed]),
    Query = query([{<<"X-Amz-Algorithm">>, <<"AWS4-HMAC-SHA256">>},
		   {<<"X-Amz-Credential">>, <<KeyId/binary, $/, Scope/binary>>},
		   {<<"X-Amz-Date">>, Time},
		   {<<"X-Amz-Expires">>, integer_to_binary(TTL)},
		   {<<"X-Amz-SignedHeaders">>, iolist_to_binary(SignedNames)}]),
    Canonical = [Method, $\n, Path, $\n, Query, $\n,
		 [[N, $:, V, $\n] || {N, V} <- Signed], $\n,
		 SignedNames, $\n, <<"UNSIGNED-PAYLOAD">>],
    ToSign = [<<"AWS4-HMAC-SHA256\n">>, Time, $\n, Scope, $\n, hex(crypto:hash(sha256, Canonical))],
    Key = lists:foldl(fun(Part, K) -> hmac(K, Part) end, <<"AWS4", Secret/binary>>,
		      [Date, Region, <<"s3">>, <<"aws4_request">>]),
    Signature = hex(hmac(Key, ToSign)),
    iolist_to_binary(uri_string:recompose(Parsed#{query => <<Query/binary, "&X-Amz-Signature=", Signature/binary>>})).

%% The Host header a client sends: the port only when it is not the
%% scheme's own.
host(#{scheme := Scheme, host := Host} = URL) ->
    case {Scheme, maps:get(port, URL, undefined)} of
	{_, undefined} -> Host;
	{<<"https">>, 443} -> Host;
	{<<"http">>, 80} -> Host;
	{_, Port} -> <<Host/binary, $:, (integer_to_binary(Port))/binary>>
    end.

query(Params) ->
    iolist_to_binary(lists:join($&, [[encode(K, query), $=, encode(V, query)]
				     || {K, V} <- lists:keysort(1, Params)])).

%% RFC 3986 percent-encoding as SigV4 has it: unreserved characters stay,
%% and "/" in a path.
encode(Bin, Where) ->
    << <<(encode_byte(C, Where))/binary>> || <<C>> <= Bin >>.

encode_byte(C, _) when C >= $A, C =< $Z; C >= $a, C =< $z; C >= $0, C =< $9;
		       C == $-; C == $.; C == $_; C == $~ ->
    <<C>>;
encode_byte($/, path) ->
    <<$/>>;
encode_byte(C, _) ->
    iolist_to_binary(io_lib:format("%~2.16.0B", [C])).

hmac(Key, Data) ->
    crypto:mac(hmac, sha256, Key, Data).

hex(Bin) ->
    binary:encode_hex(Bin, lowercase).
