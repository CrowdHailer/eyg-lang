import gleam/javascript/promise.{type Promise}
import touch_grass/wasm_call

/// How long a call can run for, in milliseconds.
pub const timeout = 30_000

/// Call the function in a child process, so that one which does not return can be stopped.
@external(javascript, "./wasm_ffi.mjs", "call")
pub fn call(
  input: wasm_call.Input,
  timeout: Int,
) -> Promise(Result(BitArray, String))
