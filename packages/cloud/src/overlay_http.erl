%% gleam_httpc buffers responses. Use OTP's asynchronous stream for model
%% requests, folding chunks in the request worker, never the session actor.
%% A generation can stream for a long time, so the only time limit is on
%% inactivity between chunks. httpc hands over a chunk of a chunked response
%% when the next one starts, so deltas can lag by one chunk.
-module(overlay_http).
-export([post/5]).

-define(INACTIVITY, 120000).

post(Url, Headers, Body, Initial, Fold) ->
    H = [{binary_to_list(K), binary_to_list(V)} || {K,V} <- Headers,
         string:lowercase(K) =/= <<"content-type">>],
    Request = {binary_to_list(Url), H, "application/json", Body},
    Options = [{connect_timeout, 10000}, {autoredirect, false},
               {ssl, httpc:ssl_verify_host_options(true)}],
    case httpc:request(post, Request, Options, [{sync, false}, {stream, self}]) of
        {ok, Ref} -> read(Ref, Initial, Fold);
        {error, _} -> {error, <<"Could not start model request">>}
    end.

read(Ref, Acc, Fold) ->
    receive
        {http, {Ref, stream_start, _}} -> read(Ref, Acc, Fold);
        {http, {Ref, stream, Data}} -> read(Ref, Fold(Acc, Data), Fold);
        {http, {Ref, stream_end, _}} -> {ok, Acc};
        {http, {Ref, {{_, Code, _}, _, _}}} ->
            {error, <<"Model returned HTTP ", (integer_to_binary(Code))/binary>>};
        {http, {Ref, {error, _}}} -> {error, <<"Model request failed">>}
    after ?INACTIVITY ->
        httpc:cancel_request(Ref),
        {error, <<"Model stopped responding">>}
    end.
