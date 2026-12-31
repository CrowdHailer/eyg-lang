%% The owner is the terminal or direct invocation, not the short-lived task
%% making a call. Only trusted child processes receive display credentials.
-module(cloud_session_ffi).
-behaviour(gen_server).
-export([start/0, start_box/2, close/1, screen/2, browser/2, with_session/1, spawn_guest/6, io/3]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-record(state, {key, port, dir, display, browser, pending, guests = #{}, remaining = 200}).
-define(IDLE, 120000).

start() -> new(undefined).
start_box(Org, Box) -> new({Org, Box}).

new(Key) ->
    {ok, Pid} = gen_server:start(?MODULE, {self(), Key}, []),
    Pid.

close(Pid) ->
    try gen_server:stop(Pid, normal, 4000) catch exit:_ -> ok end,
    nil.

with_session(Run) ->
    Pid = start(),
    try Run(Pid)
    after close(Pid)
    end.

browser(Pid, Command) ->
    case call(Pid, browser) of
        {ok, Browser} -> cloud_browser_ffi:send(Browser, Command);
        Error -> Error
    end.

%% Keep the session responsive while the guest is starting or a read blocks.
spawn_guest(Session, Exe, Args, Module, Window, Respond) ->
    case call(Session, {guest, Exe, Args, Module, Window, Respond}) of
        {ok, {Id, Pid}} ->
            case cloud_guest_ffi:await_ready(Pid) of
                {ok, nil} -> {ok, {text, Id}};
                Error ->
                    call(Session, {guest_handle, Id, true}),
                    Error
            end;
        Error -> Error
    end.

io(Session, Id, Request) ->
    case call(Session, {guest_handle, Id, element(1, Request) =:= stop}) of
        {ok, Pid} -> cloud_guest_ffi:perform(Pid, Request);
        Error -> Error
    end.

screen(Pid, Line) -> call(Pid, {screen, Line}).

call(Pid, Request) ->
    try gen_server:call(Pid, Request, 15000)
    catch
        exit:{timeout, _} -> close(Pid), {error, <<"Box session timed out">>};
        exit:_ -> {error, <<"Box session closed">>}
    end.

init({Owner, Key}) ->
    process_flag(trap_exit, true),
    monitor(process, Owner),
    {ok, #state{key = Key}, ?IDLE}.

%% The server owns both locks, so crashes also release them.
reserve(undefined) -> claim(limit());
reserve(Key) ->
    Lock = {{?MODULE, box, Key}, self()},
    case global:set_lock(Lock, [node()], 0) of
        false -> false;
        true ->
            %% Capacity refusals must not close unrelated headless guests
            %% or keep a box locked while the caller handles the error.
            case claim(limit()) of
                true -> true;
                false -> global:del_lock(Lock, [node()]), false
            end
    end.

claim(0) -> false;
claim(N) ->
    global:set_lock({{?MODULE, display, N}, self()}, [node()], 0) orelse claim(N - 1).

limit() ->
    case string:to_integer(os:getenv("EYG_DISPLAY_LIMIT", "2")) of
        {N, []} when N >= 0, N =< 128 -> N;
        _ -> 0
    end.

display_enabled() -> grants() =/= [] orelse os:getenv("EYG_WINDOW") =:= "1".

grants() ->
    [Arg || {Setting, Arg} <- [{"EYG_SCREEN_CAPTURE", "capture"}, {"EYG_SCREEN_INPUT", "input"}],
            os:getenv(Setting) =:= "1"].

handle_call(_, _, #state{pending = Pending} = State) when Pending =/= undefined ->
    {reply, {error, <<"Display busy">>}, State, 12000};
handle_call({guest, _, _, _, _, _}, _, #state{guests = Guests} = State) when map_size(Guests) >= 4 ->
    {reply, {error, <<"WASI process limit reached">>}, State, ?IDLE};
handle_call({guest, Exe, Args, Module, false, Respond}, _, State) ->
    start_guest(Exe, Args, [], Module, Respond, State);
handle_call({guest, Exe, Args, Module, true, Respond} = Request, From, State) ->
    case {os:getenv("EYG_WINDOW"), State#state.port} of
        {"1", undefined} -> allocate(Request, From, State);
        {"1", _} ->
            %% Only the trusted window adapter gets X credentials. No WASI
            %% environment, socket or display-wide operations are provided.
            Env = [{"DISPLAY", State#state.display},
                   {"XAUTHORITY", filename:join(State#state.dir, "Xauthority")},
                   {"EYG_SCREEN", os:find_executable(os:getenv("EYG_SCREEN", "eyg-screen"))}],
            start_guest(Exe, [<<"--window">> | Args], Env, Module, Respond, State);
        _ -> {reply, {error, <<"Window denied">>}, State, ?IDLE}
    end;
handle_call({guest_handle, Id, Remove}, _, #state{guests = Guests} = State) ->
    case maps:find(Id, Guests) of
        {ok, Pid} ->
            Next = case Remove of true -> maps:remove(Id, Guests); false -> Guests end,
            {reply, {ok, Pid}, State#state{guests = Next}, ?IDLE};
        error -> {reply, {error, <<"Unknown WASI process">>}, State, ?IDLE}
    end;
handle_call(browser, _, #state{browser = Browser} = State) when is_pid(Browser) ->
    {reply, {ok, Browser}, State, ?IDLE};
handle_call(browser, From, #state{port = undefined} = State) ->
    case display_enabled() of
        false -> start_browser({<<>>, <<>>}, State);
        _ -> allocate(browser, From, State)
    end;
handle_call(browser, _, #state{display = Name, dir = Dir} = State) ->
    start_browser({Name, filename:join(Dir, "Xauthority")}, State);
handle_call(Request, From, #state{port = undefined} = State) ->
    allocate(Request, From, State);
handle_call({screen, _}, _, #state{remaining = 0} = State) ->
    {reply, {error, <<"Screen action limit reached">>}, State, ?IDLE};
handle_call({screen, Line}, From, #state{port = Port, remaining = N} = State) ->
    true = port_command(Port, [Line, <<"\n">>]),
    {noreply, State#state{pending = From, remaining = N - 1}, 12000}.

start_guest(Exe, Args, Env, Module, Respond, #state{guests = Guests} = State) ->
    Id = binary:encode_hex(crypto:strong_rand_bytes(16)),
    Pid = cloud_guest_ffi:start(Exe, [<<"--interactive">> | Args], Env, Module, Respond),
    {reply, {ok, {Id, Pid}}, State#state{guests = Guests#{Id => Pid}}, ?IDLE}.

start_browser(Display, State) ->
    Browser = cloud_browser_ffi:start(Display),
    {reply, {ok, Browser}, State#state{browser = Browser}, ?IDLE}.

allocate(Request, From, #state{key = Key} = State) ->
    case display_enabled() andalso reserve(Key) of
        false -> {reply, {error, <<"Display unavailable">>}, State, ?IDLE};
        true ->
            try open_display() of
                {Port, Dir} ->
                    {noreply, State#state{port = Port, dir = Dir, pending = {Request, From}}, 10000}
            catch error:_ ->
                {stop, normal, {error, <<"Cannot start eyg-screen">>}, State}
            end
    end.

handle_cast(_, State) -> {noreply, State, ?IDLE}.

handle_info({Port, {data, {eol, Name}}},
            #state{port = Port, display = undefined, pending = {Request, From}} = State) ->
    case re:run(Name, "^:[0-9]{1,5}$", [{capture, none}]) of
        match ->
            Ready = State#state{display = Name, pending = undefined},
            case handle_call(Request, From, Ready) of
                {reply, Reply, Next, Timeout} ->
                    gen_server:reply(From, Reply),
                    {noreply, Next, Timeout};
                Waiting -> Waiting
            end;
        nomatch ->
            gen_server:reply(From, {error, <<"Cannot start virtual display">>}),
            {stop, normal, State}
    end;
handle_info({Port, {data, {eol, Line}}}, #state{port = Port, pending = From} = State) ->
    gen_server:reply(From, {ok, Line}),
    {noreply, State#state{pending = undefined}, ?IDLE};
handle_info({Port, _}, #state{port = Port} = State) -> {stop, normal, State};
handle_info({'EXIT', Port, _}, #state{port = Port} = State) -> {stop, normal, State};
handle_info({'DOWN', _, process, _, _}, State) -> {stop, normal, State};
handle_info(timeout, State) -> {stop, normal, State};
handle_info(_, State) -> {noreply, State, ?IDLE}.

terminate(_, #state{port = Port, dir = Dir, browser = Browser, guests = Guests}) ->
    maps:foreach(fun(_, Pid) -> cloud_guest_ffi:close(Pid) end, Guests),
    case Browser of
        undefined -> ok;
        _ -> cloud_browser_ffi:close(Browser)
    end,
    case Port of
        undefined -> ok;
        _ ->
            catch port_close(Port),
            file:del_dir_r(Dir)
    end.

open_display() ->
    Base = filename:absname(os:getenv("TMPDIR", "/tmp")),
    Name = <<"eyg-display-", (binary:encode_hex(crypto:strong_rand_bytes(16)))/binary>>,
    Dir = filename:join(unicode:characters_to_binary(Base), Name),
    ok = file:make_dir(Dir),
    try
        ok = file:change_mode(Dir, 8#700),
        Program = os:find_executable(os:getenv("EYG_SCREEN", "eyg-screen")),
        Unset = [{K, false} || {K, _} <- os:env(), K =/= "PATH"],
        Port = open_port({spawn_executable, Program},
                         [binary, {line, 6291456}, exit_status, {cd, Dir}, {env, Unset},
                          {args, ["virtual" | grants()]}]),
        {Port, Dir}
    catch error:Reason -> file:del_dir_r(Dir), error(Reason)
    end.
