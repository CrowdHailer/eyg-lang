%% One scoped WASI guest. The runner's port carries private host messages.
%% ProcessRead and ProcessWrite can address only its virtual streams.
-module(cloud_guest_ffi).
-behaviour(gen_server).
-export([start/5, await_ready/1, perform/2, close/1]).
-export([init/1, handle_continue/2, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-define(TIMEOUT, 12000).
-define(CAPACITY, 8388608).
-define(CLOSED, <<"Process pipe closed">>).

-record(guest, {port, ready = false, startup, respond, worker, stdin = <<>>,
                eof = false, wanted = false, pipes = #{1 => <<>>, 2 => <<>>}, reader}).

start(Executable, Args, Env, Module, Respond) ->
    {ok, Pid} = gen_server:start(?MODULE, {self(), Executable, Args, Env, Module, Respond}, []),
    Pid.

await_ready(Pid) ->
    case call(Pid, ready, ?TIMEOUT, <<"Process startup timed out">>) of
        {ok, nil} = Ok -> Ok;
        Error -> close(Pid), Error
    end.

perform(Pid, {stop, _}) ->
    close(Pid),
    {ok, success};
perform(Pid, Request) ->
    call(Pid, Request, ?TIMEOUT + 500, <<"WASI process timed out">>).

call(Pid, Request, Ms, Timeout) ->
    try gen_server:call(Pid, Request, Ms)
    catch
        exit:{timeout, _} -> close(Pid), {error, Timeout};
        exit:_ -> {error, ?CLOSED}
    end.

close(Pid) ->
    try gen_server:stop(Pid, normal, 1000)
    catch exit:timeout -> exit(Pid, kill);
          exit:{timeout, _} -> exit(Pid, kill);
          exit:_ -> ok
    end,
    nil.

init({Owner, Executable, Args, Env, Module, Respond}) ->
    process_flag(trap_exit, true),
    monitor(process, Owner),
    {ok, #guest{respond = Respond}, {continue, {Executable, Args, Env, Module}}}.

handle_continue({Executable, Args, Env, Module}, State) ->
    Set = [{unicode:characters_to_list(Key), unicode:characters_to_list(Value)} || {Key, Value} <- Env],
    Unset = [{K, false} || {K, _} <- os:env(), not lists:keymember(K, 1, Set)],
    Options = [{args, Args}, {env, Set ++ Unset}, {packet, 4}, binary, exit_status, use_stdio, hide],
    try open_port({spawn_executable, Executable}, Options) of
        Port ->
            true = port_command(Port, <<"I">>),
            send([<<"M">>, Module], State#guest{port = Port})
    catch error:_ -> ended(<<"Cannot start eyg-wasi-run">>, State)
    end.

handle_call(ready, From, #guest{ready = false} = State) ->
    {noreply, State#guest{startup = From}};
handle_call(ready, _, #guest{ready = Reply} = State) ->
    {reply, Reply, State};
handle_call({write, _, Fd, _}, _, State) when Fd =/= 0 ->
    {reply, {error, <<"Invalid write descriptor">>}, State};
handle_call({write, _, 0, Bytes}, _, #guest{port = Port, stdin = In, eof = Eof} = State) ->
    if
        Port == undefined orelse Eof -> {reply, {error, ?CLOSED}, State};
        byte_size(In) + byte_size(Bytes) > ?CAPACITY ->
            {reply, {error, <<"Process pipe buffer exceeded">>}, State};
        true ->
            {noreply, Next} = feed(State#guest{stdin = <<In/binary, Bytes/binary>>, eof = Bytes == <<>>}),
            case Next#guest.port of
                undefined -> {reply, {error, ?CLOSED}, Next};
                _ -> {reply, {ok, success}, Next}
            end
    end;
handle_call({read, _, Fd, _, _, _}, _, State) when Fd =/= 1, Fd =/= 2 ->
    {reply, {error, <<"Invalid read descriptor">>}, State};
handle_call({read, _, _, _, Ms, _}, _, State) when Ms > ?TIMEOUT ->
    {reply, {error, <<"Cloud process reads are limited to 12000 ms">>}, State};
handle_call({read, _, _, Until, Ms, Limit}, _, State)
  when Until < 0; Until > 255; Ms < 0; Limit < 0; Limit > ?CAPACITY ->
    {reply, {error, <<"Invalid process read bounds">>}, State};
handle_call({read, _, Fd, Until, Ms, Limit}, From, #guest{reader = undefined} = State) ->
    Timer = erlang:start_timer(Ms, self(), read),
    read(State#guest{reader = {From, Timer, Fd, Until, Limit}}, 0);
handle_call(_, _, State) ->
    {reply, {error, <<"Invalid or concurrent process request">>}, State}.

handle_cast(_, State) -> {noreply, State}.

handle_info({'DOWN', _, process, _, _}, State) -> {stop, normal, State};
handle_info({Port, {data, Packet}}, #guest{port = Port} = State) ->
    packet(Packet, State);
handle_info({Port, {exit_status, _}}, #guest{port = Port} = State) -> ended(?CLOSED, State);
handle_info({'EXIT', Port, _}, #guest{port = Port} = State) -> ended(?CLOSED, State);
handle_info({Worker, {ok, {Reply, {access, Next}}}}, #guest{worker = Worker} = State)
  when byte_size(Reply) =< 67108864, is_function(Next, 1) ->
    send(Reply, State#guest{worker = undefined, respond = Next});
handle_info({Worker, {error, Reason}}, #guest{worker = Worker} = State) ->
    ended(Reason, State#guest{worker = undefined});
handle_info({'EXIT', Worker, _}, #guest{worker = Worker} = State) ->
    ended(<<"WASI file request failed">>, State#guest{worker = undefined});
handle_info({timeout, Timer, read}, #guest{reader = {_, Timer, _, _, _}} = State) ->
    answer({error, <<"Process read timed out">>}, State);
handle_info(_, State) -> {noreply, State}.

packet(<<"Y">>, #guest{ready = false} = State) ->
    {noreply, started({ok, nil}, State)};
packet(<<"S">>, State) ->
    feed(State#guest{wanted = true});
packet(<<"O", Bytes/binary>>, State) -> append(1, Bytes, State);
packet(<<"E", Bytes/binary>>, State) -> append(2, Bytes, State);
packet(<<Tag, _/binary>> = Request, #guest{worker = undefined, respond = Respond} = State)
  when Tag == $G; Tag == $C ->
    %% A blob lookup must never block cancellation or a pending pipe read.
    Parent = self(),
    Worker = spawn_link(fun() ->
        Result = try Respond(Request) catch _:_ -> {error, <<"WASI file request failed">>} end,
        Parent ! {self(), Result}
    end),
    {noreply, State#guest{worker = Worker}};
%% Spawned guests work on a private snapshot. Only WasiExec publishes writes.
packet(<<Tag, _/binary>>, State) when Tag == $P; Tag == $D -> {noreply, State};
packet(<<"Rexit ", _/binary>>, State) -> ended(?CLOSED, State);
packet(<<"R", Reason/binary>>, State) -> ended(Reason, State);
packet(_, State) -> ended(<<"Invalid WASI response">>, State).

started(Reply, #guest{startup = From} = State) ->
    case From of
        undefined -> ok;
        _ -> gen_server:reply(From, Reply)
    end,
    State#guest{ready = Reply, startup = undefined}.

feed(#guest{wanted = true, stdin = In, eof = Eof} = State) when In =/= <<>>; Eof ->
    send([<<"I">>, In], State#guest{stdin = <<>>, wanted = false});
feed(State) -> {noreply, State}.

send(Body, #guest{port = Port} = State) ->
    try port_command(Port, Body, [nosuspend]) of
        true -> {noreply, State};
        false -> ended(<<"WASI runner busy">>, State)
    catch error:badarg -> ended(?CLOSED, State)
    end.

append(Fd, Bytes, #guest{pipes = Pipes, reader = Reader} = State) ->
    In = maps:get(Fd, Pipes),
    case byte_size(In) + byte_size(Bytes) > ?CAPACITY of
        true -> ended(<<"Process pipe buffer exceeded">>, State);
        false ->
            Next = State#guest{pipes = Pipes#{Fd := <<In/binary, Bytes/binary>>}},
            case Reader of
                {_, _, Fd, _, _} -> read(Next, byte_size(In));
                _ -> {noreply, Next}
            end
    end.

%% Search only the new bytes on each wake. Keep partial frames across timeouts
%% and any bytes following the delimiter for subsequent reads, even after exit.
read(#guest{reader = undefined} = State, _) -> {noreply, State};
read(#guest{reader = {_, _, Fd, Until, Limit}, pipes = Pipes, port = Port} = State, Offset) ->
    Bytes = maps:get(Fd, Pipes),
    case binary:match(Bytes, <<Until>>, [{scope, {Offset, byte_size(Bytes) - Offset}}]) of
        {N, 1} when N =< Limit ->
            <<Frame:N/binary, _, Rest/binary>> = Bytes,
            answer({ok, {bytes, Frame}}, State#guest{pipes = Pipes#{Fd := Rest}});
        _ when byte_size(Bytes) > Limit -> answer({error, <<"Process frame too large">>}, State);
        _ when Port == undefined -> answer({error, ?CLOSED}, State);
        _ -> {noreply, State}
    end.

answer(Reply, #guest{reader = {From, Timer, _, _, _}} = State) ->
    erlang:cancel_timer(Timer),
    gen_server:reply(From, Reply),
    {noreply, State#guest{reader = undefined}}.

ended(Reason, #guest{ready = Ready} = State) ->
    cleanup(State),
    Closed = State#guest{port = undefined, worker = undefined, respond = undefined, stdin = <<>>},
    case Ready of
        false -> {noreply, started({error, Reason}, Closed)};
        _ -> read(Closed, 0)
    end.

terminate(_, State) -> cleanup(State).

cleanup(#guest{port = Port, worker = Worker}) ->
    case Worker of undefined -> ok; _ -> exit(Worker, kill) end,
    case Port of undefined -> ok; _ -> catch port_close(Port) end.
