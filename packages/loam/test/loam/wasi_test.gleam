import loam/sandbox
import loam/system
import loam/wasi
import simplifile
import touch_grass/wasi_call.{Input, Output}

fn call(arguments, stdin) {
  let assert Ok(module) = simplifile.read_bits("test/fixtures/command.wasm")
  wasi.call(Input(module:, arguments:, stdin:))
}

pub fn stdin_stdout_stderr_and_exit_status_test() {
  assert call(["echo"], <<0, 255, "more than one read">>)
    == Ok(Output(3, <<0, 255, "more than one read">>, <<"problem">>))
  assert call(["echo"], <<>>) == Ok(Output(3, <<>>, <<"problem">>))
}

pub fn stdin_can_be_a_slice_test() {
  let assert <<_:size(3), stdin:bytes-size(2), _:bits>> = <<1:3, "ab", 0:5>>
  assert call(["echo"], stdin) == Ok(Output(3, <<"ab">>, <<"problem">>))
}

pub fn arguments_follow_the_program_name_test() {
  assert call(["args", "", "é --x"], <<>>)
    == Ok(Output(0, <<"main", 0, "args", 0, 0, "é --x", 0>>, <<>>))
  assert call(["args\u{0}"], <<>>) == Error("arguments cannot contain NUL")
}

pub fn random_bytes_and_time_are_fixed_test() {
  let assert Ok(Output(0, <<random:bytes-size(8), time:bytes>>, <<>>)) as first =
    call(["host"], <<>>)
  assert random != <<0:64>>
  assert time == <<0:64>>
  assert call(["host"], <<>>) == first
}

pub fn there_are_no_files_test() {
  // ENOSYS and EBADF
  assert call(["files"], <<>>) == Ok(Output(52, <<>>, <<>>))
  assert call(["directories"], <<>>) == Ok(Output(8, <<>>, <<>>))
}

pub fn traps_are_errors_test() {
  assert call(["panic"], <<>>) == Error("command trapped: problem")
  assert call(["outside"], <<>>) == Error("command trapped")
}

pub fn invalid_modules_test() {
  assert wasi.call(Input(<<"text">>, [], <<>>))
    == Error("invalid WebAssembly module")
  assert wasi.call(Input(<<0, "asm", 1:little-32>>, [], <<>>))
    == Error("module is not a WASI command, it must export memory and _start")
}

pub fn only_wasi_can_be_imported_test() {
  // (module
  //   (import "env" "now" (func))
  //   (memory (export "memory") 0)
  //   (export "_start" (func 0)))
  let module = <<
    0, "asm", 1:little-32, 1, 4, 1, 0x60, 0, 0, 2, 11, 1, 3, "env", 3, "now", 0,
    0, 5, 3, 1, 0, 0, 7, 19, 2, 6, "memory", 2, 0, 6, "_start", 0, 0,
  >>
  assert wasi.call(Input(module, [], <<>>))
    == Error("module can only import WASI functions, found env.now")
}

pub fn sandbox_runs_the_command_test() {
  let assert Ok(module) = simplifile.read_bits("test/fixtures/command.wasm")
  let workflow = system.wasi_call(Input(module, ["echo"], <<"hi">>))
  let #(outcome, _) = sandbox.run(workflow, sandbox.sandbox())
  assert outcome == sandbox.Returned(Ok(Output(3, <<"hi">>, <<"problem">>)))
}
