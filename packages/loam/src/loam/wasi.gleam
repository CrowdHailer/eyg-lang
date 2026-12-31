import touch_grass/wasi_call

/// Run the command in this process and wait for it to finish, however long that takes.
@external(javascript, "./wasi_ffi.mjs", "call")
pub fn call(input: wasi_call.Input) -> Result(wasi_call.Output, String)
