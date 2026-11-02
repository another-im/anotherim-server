%% The option accessors of mod_asip, in the shape `make options` writes
%% for ejabberd's own modules (mod_sip_opt and the rest).

-module(mod_asip_opt).

-export([access/1]).
-export([allow_udp/1]).
-export([contact/1]).
-export([gather_ms/1]).
-export([host/1]).
-export([name/1]).
-export([nonce_ttl/1]).
-export([peer/1]).
-export([peer_password/1]).
-export([ring_timeout/1]).

-spec access(gen_mod:opts() | global | binary()) -> 'local' | acl:acl().
access(Opts) when is_map(Opts) ->
    gen_mod:get_opt(access, Opts);
access(Host) ->
    gen_mod:get_module_opt(Host, mod_asip, access).

-spec allow_udp(gen_mod:opts() | global | binary()) -> boolean().
allow_udp(Opts) when is_map(Opts) ->
    gen_mod:get_opt(allow_udp, Opts);
allow_udp(Host) ->
    gen_mod:get_module_opt(Host, mod_asip, allow_udp).

-spec contact(gen_mod:opts() | global | binary()) -> 'undefined' | esip:uri().
contact(Opts) when is_map(Opts) ->
    gen_mod:get_opt(contact, Opts);
contact(Host) ->
    gen_mod:get_module_opt(Host, mod_asip, contact).

-spec gather_ms(gen_mod:opts() | global | binary()) -> pos_integer().
gather_ms(Opts) when is_map(Opts) ->
    gen_mod:get_opt(gather_ms, Opts);
gather_ms(Host) ->
    gen_mod:get_module_opt(Host, mod_asip, gather_ms).

-spec host(gen_mod:opts() | global | binary()) -> binary().
host(Opts) when is_map(Opts) ->
    gen_mod:get_opt(host, Opts);
host(Host) ->
    gen_mod:get_module_opt(Host, mod_asip, host).

-spec name(gen_mod:opts() | global | binary()) -> binary().
name(Opts) when is_map(Opts) ->
    gen_mod:get_opt(name, Opts);
name(Host) ->
    gen_mod:get_module_opt(Host, mod_asip, name).

-spec nonce_ttl(gen_mod:opts() | global | binary()) -> pos_integer().
nonce_ttl(Opts) when is_map(Opts) ->
    gen_mod:get_opt(nonce_ttl, Opts);
nonce_ttl(Host) ->
    gen_mod:get_module_opt(Host, mod_asip, nonce_ttl).

-spec peer(gen_mod:opts() | global | binary()) -> binary().
peer(Opts) when is_map(Opts) ->
    gen_mod:get_opt(peer, Opts);
peer(Host) ->
    gen_mod:get_module_opt(Host, mod_asip, peer).

-spec peer_password(gen_mod:opts() | global | binary()) -> binary().
peer_password(Opts) when is_map(Opts) ->
    gen_mod:get_opt(peer_password, Opts);
peer_password(Host) ->
    gen_mod:get_module_opt(Host, mod_asip, peer_password).

-spec ring_timeout(gen_mod:opts() | global | binary()) -> pos_integer().
ring_timeout(Opts) when is_map(Opts) ->
    gen_mod:get_opt(ring_timeout, Opts);
ring_timeout(Host) ->
    gen_mod:get_module_opt(Host, mod_asip, ring_timeout).
