import touch_grass/wasi_call
import touch_grass/wasi_exec

/// Run the command in this process and wait for it to finish, however long that takes.
@external(javascript, "./wasi_ffi.mjs", "call")
pub fn call(input: wasi_call.Input) -> Result(wasi_call.Output, String)

/// Run the command as in `call`, with the files in a directory on the host.
@external(javascript, "./wasi_ffi.mjs", "exec")
pub fn exec(input: wasi_exec.Input) -> Result(wasi_call.Output, String)
