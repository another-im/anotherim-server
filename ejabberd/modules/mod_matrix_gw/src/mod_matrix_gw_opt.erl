%% Generated automatically
%% DO NOT EDIT: run `make options` instead

-module(mod_matrix_gw_opt).

-export([host/1]).
-export([key/1]).
-export([key_name/1]).
-export([leave_timeout/1]).
-export([matrix_domain/1]).
-export([matrix_id_as_jid/1]).
-export([notary_servers/1]).
-export([tls_cacertfile/1]).
-export([upload_url/1, media_max_bytes/1, media_max_entries/1]).
-export([todevice_max/1]).
-export([matrix_encrypt_dms/1]).
-export([rtc_transports/1, rtc_member_format/1, rtc_max_delay_ms/1,
         rtc_max_delayed_per_user/1]).
-export([service_users/1]).

-spec host(gen_mod:opts() | global | binary()) -> binary().
host(Opts) when is_map(Opts) ->
    gen_mod:get_opt(host, Opts);
host(Host) ->
    gen_mod:get_module_opt(Host, mod_matrix_gw, host).

-spec key(gen_mod:opts() | global | binary()) -> {binary(),binary()}.
key(Opts) when is_map(Opts) ->
    gen_mod:get_opt(key, Opts);
key(Host) ->
    gen_mod:get_module_opt(Host, mod_matrix_gw, key).

-spec key_name(gen_mod:opts() | global | binary()) -> binary().
key_name(Opts) when is_map(Opts) ->
    gen_mod:get_opt(key_name, Opts);
key_name(Host) ->
    gen_mod:get_module_opt(Host, mod_matrix_gw, key_name).

-spec leave_timeout(gen_mod:opts() | global | binary()) -> non_neg_integer().
leave_timeout(Opts) when is_map(Opts) ->
    gen_mod:get_opt(leave_timeout, Opts);
leave_timeout(Host) ->
    gen_mod:get_module_opt(Host, mod_matrix_gw, leave_timeout).

-spec matrix_domain(gen_mod:opts() | global | binary()) -> binary().
matrix_domain(Opts) when is_map(Opts) ->
    gen_mod:get_opt(matrix_domain, Opts);
matrix_domain(Host) ->
    gen_mod:get_module_opt(Host, mod_matrix_gw, matrix_domain).

-spec matrix_id_as_jid(gen_mod:opts() | global | binary()) -> boolean().
matrix_id_as_jid(Opts) when is_map(Opts) ->
    gen_mod:get_opt(matrix_id_as_jid, Opts);
matrix_id_as_jid(Host) ->
    gen_mod:get_module_opt(Host, mod_matrix_gw, matrix_id_as_jid).

-spec notary_servers(gen_mod:opts() | global | binary()) -> [binary()].
notary_servers(Opts) when is_map(Opts) ->
    gen_mod:get_opt(notary_servers, Opts);
notary_servers(Host) ->
    gen_mod:get_module_opt(Host, mod_matrix_gw, notary_servers).

-spec tls_cacertfile(gen_mod:opts() | global | binary()) -> binary() | undefined.
tls_cacertfile(Opts) when is_map(Opts) ->
    gen_mod:get_opt(tls_cacertfile, Opts);
tls_cacertfile(Host) ->
    gen_mod:get_module_opt(Host, mod_matrix_gw, tls_cacertfile).

%% The fork's media options (mod_matrix_gw_media): the store's base URL
%% (undefined: mod_http_upload's), the largest file carried, and how many of
%% our files the gateway names.
-spec upload_url(gen_mod:opts() | global | binary()) -> binary() | undefined.
upload_url(Opts) when is_map(Opts) ->
    gen_mod:get_opt(upload_url, Opts);
upload_url(Host) ->
    gen_mod:get_module_opt(Host, mod_matrix_gw, upload_url).

-spec media_max_bytes(gen_mod:opts() | global | binary()) -> pos_integer().
media_max_bytes(Opts) when is_map(Opts) ->
    gen_mod:get_opt(media_max_bytes, Opts);
media_max_bytes(Host) ->
    gen_mod:get_module_opt(Host, mod_matrix_gw, media_max_bytes).

-spec media_max_entries(gen_mod:opts() | global | binary()) -> pos_integer().
media_max_entries(Opts) when is_map(Opts) ->
    gen_mod:get_opt(media_max_entries, Opts);
media_max_entries(Host) ->
    gen_mod:get_module_opt(Host, mod_matrix_gw, media_max_entries).

-spec todevice_max(gen_mod:opts() | global | binary()) -> 'unlimited' | pos_integer().
todevice_max(Opts) when is_map(Opts) ->
    gen_mod:get_opt(todevice_max, Opts);
todevice_max(Host) ->
    gen_mod:get_module_opt(Host, mod_matrix_gw, todevice_max).
%% The fork's end-to-end option (mod_matrix_gw_event): a direct chat an
%% <event/> creates is encrypted.
-spec matrix_encrypt_dms(gen_mod:opts() | global | binary()) -> boolean().
matrix_encrypt_dms(Opts) when is_map(Opts) ->
    gen_mod:get_opt(matrix_encrypt_dms, Opts);
matrix_encrypt_dms(Host) ->
    gen_mod:get_module_opt(Host, mod_matrix_gw, matrix_encrypt_dms).

%% The fork's MatrixRTC options (mod_matrix_gw_rtc): the foci <transports/>
%% names, the member format it tells the devices to write, and the delayed
%% events' bounds.
-spec rtc_transports(gen_mod:opts() | global | binary()) -> [map() | [{binary(), binary()}]].
rtc_transports(Opts) when is_map(Opts) ->
    gen_mod:get_opt(rtc_transports, Opts);
rtc_transports(Host) ->
    gen_mod:get_module_opt(Host, mod_matrix_gw, rtc_transports).

-spec rtc_member_format(gen_mod:opts() | global | binary()) -> legacy | sticky | auto.
rtc_member_format(Opts) when is_map(Opts) ->
    gen_mod:get_opt(rtc_member_format, Opts);
rtc_member_format(Host) ->
    gen_mod:get_module_opt(Host, mod_matrix_gw, rtc_member_format).

-spec rtc_max_delay_ms(gen_mod:opts() | global | binary()) -> pos_integer().
rtc_max_delay_ms(Opts) when is_map(Opts) ->
    gen_mod:get_opt(rtc_max_delay_ms, Opts);
rtc_max_delay_ms(Host) ->
    gen_mod:get_module_opt(Host, mod_matrix_gw, rtc_max_delay_ms).

-spec rtc_max_delayed_per_user(gen_mod:opts() | global | binary()) -> pos_integer().
rtc_max_delayed_per_user(Opts) when is_map(Opts) ->
    gen_mod:get_opt(rtc_max_delayed_per_user, Opts);
rtc_max_delayed_per_user(Host) ->
    gen_mod:get_module_opt(Host, mod_matrix_gw, rtc_max_delayed_per_user).

%% The fork's service users (mod_matrix_gw_service): [{host, user, name}].
-spec service_users(gen_mod:opts() | global | binary()) -> list().
service_users(Opts) when is_map(Opts) ->
    gen_mod:get_opt(service_users, Opts);
service_users(Host) ->
    gen_mod:get_module_opt(Host, mod_matrix_gw, service_users).
