%% One trusted evaluator per browser. The port and any unread bytes are
%% process-local and never cross a submission boundary.
-module(cloud_chromium_ffi).
-export([perform/3, open/3, close/1]).

perform(Dir, Proxy, {spawn, {input, <<"chromium">>, Args, Dir, _}, false,
                     [{pipe, 3, false}, {pipe, 4, true}]}) ->
    undefined = get(?MODULE),
    true = lists:member(<<"--proxy-server=", Proxy/binary>>, Args),
    true = lists:member(<<"--proxy-bypass-list=<-loopback>">>, Args),
    true = lists:member(<<"--remote-debugging-pipe">>, Args),
    Port = gen_server:call(get(cloud_browser_ffi), {launch, Args}),
    put(?MODULE, {Port, <<>>}),
    {ok, {text, <<"cdp">>}};
perform(_, _, {write, <<"cdp">>, 3, Content}) ->
    {Port, _} = get(?MODULE),
    true = port_command(Port, Content),
    {ok, success};
perform(_, _, {read, <<"cdp">>, 4, 0, Timeout, Limit})
  when Timeout > 0, Timeout =< 12000, Limit > 0, Limit =< 6291456 ->
    {Port, Rest} = get(?MODULE),
    read(Port, Rest, [], Limit, erlang:monotonic_time(millisecond) + Timeout);
perform(_, _, {stop, <<"cdp">>}) ->
    erase(?MODULE),
    gen_server:cast(get(cloud_browser_ffi), close),
    {ok, success};
perform(_, _, _) -> {error, <<"Unsupported browser process operation">>}.

%% A port chunk can contain partial or multiple NUL-delimited CDP frames.
read(Port, Chunk, Acc, Left, Deadline) ->
    case binary:split(Chunk, <<0>>) of
        [Head, Tail] when byte_size(Head) =< Left ->
            put(?MODULE, {Port, Tail}),
            {ok, {bytes, iolist_to_binary(lists:reverse([Head | Acc]))}};
        [Part] when byte_size(Part) =< Left ->
            Timeout = max(0, Deadline - erlang:monotonic_time(millisecond)),
            receive
                {Port, {data, More}} ->
                    read(Port, More, [Part | Acc], Left - byte_size(Part), Deadline);
                {Port, {exit_status, _}} -> {error, <<"Chromium exited">>}
            after Timeout -> {error, <<"Chromium timed out">>}
            end;
        _ -> {error, <<"Chromium response too large">>}
    end.


%% The session manager owns the port so even a killed evaluator gets a
%% graceful shutdown. Only the evaluator can request this fixed executable.
open(Dir, Args, Display) ->
    Program = os:find_executable(os:getenv("EYG_CHROMIUM", "chromium")),
    Home = unicode:characters_to_list(Dir),
    %% Chromium adds a private subdirectory and SingletonSocket below
    %% TMPDIR. Keep its Unix socket path below the platform limit.
    Temp = case byte_size(Dir) > 55 of true -> "/tmp"; false -> Home end,
    X11 = case Display of
        {<<>>, <<>>} ->
            true = lists:member(<<"--headless">>, Args),
            [];
        {Name, Authority} ->
            true = lists:member(<<"--ozone-platform=x11">>, Args),
            [{"DISPLAY", binary_to_list(Name)}, {"XAUTHORITY", unicode:characters_to_list(Authority)}]
    end,
    Env = [{"HOME", Home}, {"TMPDIR", Temp}, {"PATH", os:getenv("PATH")} | X11],
    Unset = [{K, false} || {K, _} <- os:env(), not lists:keymember(K, 1, Env)],
    %% nouse_stdio connects the Erlang port directly to child fds 3 and 4.
    open_port({spawn_executable, Program},
                     [binary, nouse_stdio, exit_status, {cd, Home},
                      {args, Args}, {env, Env ++ Unset}]).

close(undefined) -> ok;
close(Port) ->
    try
        port_command(Port, [<<"{\"id\":0,\"method\":\"Browser.close\"}">>, 0], [nosuspend]),
        receive
            {Port, {exit_status, _}} -> ok
        after 2000 ->
            %% A hung browser also observes EOF on the debugging pipe.
            port_close(Port),
            timer:sleep(250)
        end
    catch error:badarg -> ok
    end.
