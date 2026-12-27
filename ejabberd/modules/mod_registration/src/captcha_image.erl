%%% Copyright (c) 2026 Another Foundation MTÜ
%%% SPDX-License-Identifier: MPL-2.0
%%%
%%% The picture of ejabberd's CAPTCHA (captcha_cmd: captcha_image, with
%%% CAPTCHA_ENABLED=image): what /usr/local/bin/captcha-image (captcha/)
%%% writes, a line with the text and the PNG. The program chooses the text, so
%%% that it stands in no argument; the one ejabberd offers is not used.
-module(captcha_image).
-export([create_image/1]).

-define(TIMEOUT, 5000).
-define(MAX, 64 * 1024).

-spec create_image(binary()) -> {ok, binary(), binary(), binary()} | {error, efbig | timeout | malformed_image}.
create_image(_Key) ->
    Program = os:getenv("CAPTCHA_IMAGE", "/usr/local/bin/captcha-image"),
    try open_port({spawn_executable, Program}, [stream, eof, binary, {args, []}]) of
	Port ->
	    Timer = erlang:start_timer(?TIMEOUT, self(), captcha_image),
	    Result = receive_all(Port, Timer, <<>>),
	    _ = misc:cancel_timer(Timer),
	    catch port_close(Port),
	    picture(Result)
    catch
	error:_ -> {error, malformed_image}
    end.

receive_all(Port, Timer, Got) ->
    receive
	{Port, {data, More}} when byte_size(Got) + byte_size(More) > ?MAX -> {error, efbig};
	{Port, {data, More}} -> receive_all(Port, Timer, <<Got/binary, More/binary>>);
	{Port, eof} -> Got;
	{timeout, Timer, _} -> {error, timeout}
    end.

picture(<<Text:6/binary, "\n", 137, "PNG\r\n", 26, "\n", _/binary>> = All) ->
    {ok, <<"image/png">>, Text, binary:part(All, 7, byte_size(All) - 7)};
picture({error, _} = Error) -> Error;
picture(_) -> {error, malformed_image}.
