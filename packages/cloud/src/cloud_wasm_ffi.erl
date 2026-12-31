-module(cloud_wasm_ffi).

-export([with_port/4, send/2, receive_message/1, find_executable/1]).

%% The runner speaks in frames, each prefixed with a 4 byte big endian length.
with_port(Executable, Arguments, Timeout, Run) ->
    Env = [{Name, false} || {Name, _} <- os:env()],
    Opts = [{args, Arguments}, {env, Env}, {packet, 4}, binary, exit_status, use_stdio, hide],
    try open_port({spawn_executable, Executable}, Opts) of
        Port ->
            try Run({Port, erlang:monotonic_time(millisecond) + Timeout})
            after catch port_close(Port)
            end
    catch
        error:Reason -> {error, unicode:characters_to_binary(io_lib:format("~p", [Reason]))}
    end.

send({Port, _}, Data) ->
    catch port_command(Port, Data),
    nil.

receive_message({Port, Deadline}) ->
    case Deadline - erlang:monotonic_time(millisecond) of
        Time when Time > 0 ->
            receive
                {Port, {data, Data}} -> {data, Data};
                {Port, {exit_status, Status}} -> {stopping, Status}
            after Time ->
                timed_out
            end;
        _ -> timed_out
    end.

find_executable(Name) ->
    case os:find_executable(unicode:characters_to_list(Name)) of
        false -> {error, nil};
        Path -> {ok, unicode:characters_to_binary(Path)}
    end.
