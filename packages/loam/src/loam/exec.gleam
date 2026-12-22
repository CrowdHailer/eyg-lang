import touch_grass/exec

/// Run a host program in the resolved directory and wait for it to finish.
@external(javascript, "./exec_ffi.mjs", "run")
pub fn run(input: exec.Input) -> Result(exec.Output, String)
