import touch_grass/exec

/// Run a host program in the resolved directory and wait for it to finish.
@external(javascript, "./exec_ffi.mjs", "run")
pub fn run(input: exec.Input) -> Result(exec.Output, String)

/// Private helpers take binary input and keep the two output streams separate.
@external(javascript, "./exec_ffi.mjs", "runBinary")
pub fn run_binary(
  input: exec.Input,
  stdin: BitArray,
  max_buffer: Int,
  timeout_ms: Int,
) -> Result(#(Int, BitArray, BitArray), String)
