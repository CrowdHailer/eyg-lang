-module(cloud_wasm_ffi).

-export([open/2, send/2, receive_message/2, close/1, find_executable/1]).

%% The runner speaks in frames, each prefixed with a 4 byte big endian length.
open(Executable, Arguments) ->
    try
        {ok, open_port({spawn_executable, Executable},
                       [{args, Arguments}, {packet, 4}, binary, exit_status, use_stdio, hide])}
    catch
        error:Reason -> {error, unicode:characters_to_binary(io_lib:format("~p", [Reason]))}
    end.

send(Port, Data) ->
    catch port_command(Port, Data),
    nil.

receive_message(Port, Timeout) ->
    receive
        {Port, {data, Data}} -> {data, Data};
        {Port, {exit_status, Status}} -> {stopping, Status}
    after Timeout ->
        timed_out
    end.

close(Port) ->
    catch port_close(Port),
    nil.

find_executable(Name) ->
    case os:find_executable(unicode:characters_to_list(Name)) of
        false -> {error, nil};
        Path -> {ok, unicode:characters_to_binary(Path)}
    end.
