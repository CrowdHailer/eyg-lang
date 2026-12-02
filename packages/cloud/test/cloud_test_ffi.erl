-module(cloud_test_ffi).

-export([put/2, get/1]).

put(Key, Value) ->
    persistent_term:put({cloud_test, Key}, Value).

get(Key) ->
    case persistent_term:get({cloud_test, Key}, undefined) of
        undefined -> {error, nil};
        Value -> {ok, Value}
    end.
