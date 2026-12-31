-module(cloud_browser_ffi).
-behaviour(gen_server).
-export([start/1, send/2, close/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-define(COMMAND_MS, 25000).
-define(IDLE_MS, 120000).

%% Keep both ports with the session owner so a blocked evaluator can be cancelled.
-record(session, {port, dir, evaluator, browser, display, pending = idle, timer}).

start(Display) ->
    {ok, Pid} = gen_server:start(?MODULE, {self(), Display}, []),
    Pid.

send(Pid, Request) ->
    try gen_server:call(Pid, Request, ?COMMAND_MS + 1000)
    catch
        exit:{timeout, _} ->
            close(Pid),
            {error, <<"Browser command timed out">>};
        exit:_ -> {error, <<"Browser session closed">>}
    end.

close(Pid) ->
    %% Ensure profile cleanup finishes before a short-lived VM can exit.
    try gen_server:stop(Pid, normal, 3500) catch exit:_ -> ok end,
    nil.

init({Owner, Display}) ->
    process_flag(trap_exit, true),
    monitor(process, Owner),
    {ok, {ready, Display}}.

%% A local process-owned lock per slot is released even on a crash.
claim(0) -> false;
claim(N) ->
    Lock = {{?MODULE, N}, self()},
    global:set_lock(Lock, [node()], 0) orelse claim(N - 1).

limit() ->
    case string:to_integer(os:getenv("EYG_BROWSER_LIMIT", "2")) of
        {N, []} when N >= 0, N =< 128 -> N;
        _ -> 0
    end.

handle_call(Request, From, {ready, Display} = Ready) ->
    case claim(limit()) of
        false ->
            {stop, normal, {error, <<"Browser capacity reached">>}, Ready};
        true ->
            try open_host() of
                {Port, Dir} ->
                    Parent = self(),
                    Worker = spawn_link(fun() -> initialize(Parent, Dir, Display) end),
                    handle_call(Request, From, #session{port = Port, dir = Dir, display = Display, evaluator = Worker})
            catch error:_ ->
                {stop, normal, {error, unavailable()}, Ready}
            end
    end;
handle_call({launch, Args}, {Worker, _},
            #session{browser = undefined, dir = Dir, display = Display, evaluator = Worker} = State) ->
    try cloud_chromium_ffi:open(Dir, Args, Display) of
        Browser -> {reply, Browser, State#session{browser = Browser}}
    catch error:_ -> stop(unavailable(), State)
    end;
handle_call(Request, From, #session{pending = idle, evaluator = Worker} = State) ->
    Worker ! {command, Request},
    {noreply, arm(State#session{pending = From}, ?COMMAND_MS)};
handle_call(_, _, State) ->
    {reply, {error, <<"Browser is busy">>}, State}.

handle_cast(close, State) -> {stop, normal, State}.

handle_info({'DOWN', _, process, _, _}, State) ->
    {stop, normal, State};
handle_info({timeout, Ref, browser}, #session{timer = Ref, pending = idle} = State) ->
    {stop, normal, State};
handle_info({timeout, Ref, browser}, #session{timer = Ref} = State) ->
    stop(<<"Browser command timed out">>, State);
handle_info({Browser, {data, _}} = Data, #session{browser = Browser, evaluator = Worker} = State) ->
    Worker ! Data,
    {noreply, State};
handle_info({Browser, {exit_status, _}}, #session{browser = Browser} = State) ->
    stop(<<"Chromium exited">>, State#session{browser = undefined});
handle_info({Port, {data, {eol, Config}}}, #session{port = Port, evaluator = Worker} = State) ->
    Worker ! {config, Config},
    {noreply, State};
handle_info({Port, _}, #session{port = Port} = State) ->
    %% Includes exit_status and an overlong configuration line.
    stop(unavailable(), State);
handle_info({Worker, {ok, Answer}}, #session{evaluator = Worker, pending = From} = State) ->
    gen_server:reply(From, {ok, Answer}),
    {noreply, arm(State#session{pending = idle}, ?IDLE_MS)};
handle_info({Worker, {error, Reason}}, #session{evaluator = Worker} = State) ->
    stop(Reason, State);
handle_info({'EXIT', Child, _}, #session{port = Port, evaluator = Worker} = State)
  when Child == Port; Child == Worker ->
    stop(unavailable(), State);
handle_info(_, State) -> {noreply, State}.

arm(#session{timer = Timer} = State, Ms) ->
    case Timer of
        undefined -> ok;
        _ -> erlang:cancel_timer(Timer)
    end,
    State#session{timer = erlang:start_timer(Ms, self(), browser)}.

stop(Reason, #session{pending = Pending} = State) ->
    case Pending of
        idle -> ok;
        From -> gen_server:reply(From, {error, Reason})
    end,
    {stop, normal, State}.

terminate(_, {ready, _}) -> ok;
terminate(_, #session{port = Port, dir = Dir, evaluator = Worker, browser = Browser}) ->
    Ref = monitor(process, Worker),
    exit(Worker, kill),
    receive {'DOWN', Ref, process, Worker, _} -> ok end,
    cloud_chromium_ffi:close(Browser),
    try port_close(Port) catch error:badarg -> ok end,
    cleanup(Dir, 10).

cleanup(Dir, N) ->
    case file:del_dir_r(Dir) of
        ok -> ok;
        {error, enoent} -> ok;
        _ when N > 0 -> timer:sleep(50), cleanup(Dir, N - 1);
        _ -> logger:warning("Browser profile cleanup failed")
    end.

%% Selective receive leaves the first command queued until the host is ready.
initialize(Parent, Dir, Display) ->
    put(?MODULE, Parent),
    receive
        {config, Config} ->
            try 'cloud@beam@driver_session':start(root(), Dir, Config, Display) of
                {ok, State} -> evaluate(Parent, State);
                {error, _} = Error -> Parent ! {self(), Error}
            catch _:_ -> Parent ! {self(), {error, unavailable()}}
            end
    end.

evaluate(Parent, State) ->
    receive
        {command, Request} ->
            try 'cloud@beam@driver_session':step(State, Request) of
                {ok, {Next, Answer}} ->
                    Parent ! {self(), {ok, Answer}},
                    evaluate(Parent, Next);
                {error, _} = Error -> Parent ! {self(), Error}
            catch _:_ -> Parent ! {self(), {error, <<"Browser command failed">>}}
            end
    end.

unavailable() ->
    <<"Browser unavailable. Check eyg-egress and Chromium.">>.

root() ->
    {ok, Cwd} = file:get_cwd(),
    Default = filename:dirname(filename:dirname(Cwd)),
    unicode:characters_to_binary(os:getenv("EYG_BROWSER_ROOT", Default)).

open_host() ->
    Prefix = filename:absname(os:getenv("TMPDIR", "/tmp")),
    Name = <<"eyg-browser-", (binary:encode_hex(crypto:strong_rand_bytes(16)))/binary>>,
    Dir = filename:join(unicode:characters_to_binary(Prefix), Name),
    ok = file:make_dir(Dir),
    try
        ok = file:change_mode(Dir, 8#700),
        ok = file:make_dir(filename:join(Dir, "uploads")),
        ok = file:make_dir(filename:join(Dir, "downloads")),
        Program = os:find_executable(os:getenv("EYG_EGRESS", "eyg-egress")),
        Unset = [{K, false} || {K, _} <- os:env(), K =/= "EYG_BROWSER_PROXY"],
        Port = open_port({spawn_executable, Program},
                         [binary, {line, 128}, exit_status, {env, Unset}]),
        {Port, Dir}
    catch error:Reason ->
        cleanup(Dir, 0),
        error(Reason)
    end.
