import envoy
import gleam/string
import loam/internal/wasm
import simplifile
import touch_grass/wasi_exec

fn fixture(name) {
  let assert Ok(bytes) =
    simplifile.read_bits("../wasi_runner/fixtures/" <> name <> ".wasm")
  bytes
}

@external(javascript, "./wasm_test_ffi.mjs", "withDirectory")
fn with_directory(callback: fn(String) -> Nil) -> Nil

fn in_directory(callback) {
  case envoy.get("EYG_WASI_RUN") {
    Error(_) -> Nil
    Ok(_) -> with_directory(callback)
  }
}

fn run(directory, name) {
  let module = fixture(name)
  let input =
    wasi_exec.Input(module, ["--fuel", "0"], directory, <<
      0,
      255,
      1,
    >>)
  wasm.run(input)
}

pub fn missing_mount_is_reported_test() {
  use directory <- in_directory
  let mount = directory <> "/missing"
  let assert Error(reason) = run(mount, "echo")
  assert string.starts_with(reason, "Cannot mount WASI directory: " <> mount)
}

pub fn recover_from_a_denied_link_test() {
  use directory <- in_directory
  let target = directory <> "/outside"
  let mount = directory <> "/mount"
  let assert Ok(Nil) = simplifile.write(target, "private")
  let assert Ok(Nil) = simplifile.create_directory(mount)
  let assert Ok(Nil) = simplifile.create_symlink(target, mount <> "/denied.txt")
  assert run(mount, "recover") == Ok(wasi_exec.Output(0, <<2>>, <<>>))
  assert simplifile.read(target) == Ok("private")
  assert simplifile.read(mount <> "/allowed.txt") == Ok("ok")
}

pub fn writes_survive_traps_test() {
  use directory <- in_directory
  let assert Error("trap: " <> _) = run(directory, "write_trap")
  assert simplifile.read(directory <> "/trap.txt") == Ok("ok")
}

pub fn open_file_follows_rename_test() {
  use directory <- in_directory
  assert run(directory, "rename") == Ok(wasi_exec.Output(0, <<>>, <<>>))
  assert simplifile.read(directory <> "/first.txt") == Error(simplifile.Enoent)
  assert simplifile.read(directory <> "/second.txt") == Ok("ab")
}

pub fn invalid_module_bytes_test() {
  use directory <- in_directory
  let input = wasi_exec.Input(<<255, 0>>, [], directory, <<>>)
  let assert Error("invalid WebAssembly module" <> _) = wasm.run(input)
  Nil
}

pub fn runner_test() {
  use directory <- in_directory
  let assert Ok(Nil) = simplifile.write(directory <> "/in.txt", "hello")
  assert run(directory, "echo") == Ok(wasi_exec.Output(3, <<0, 255, 1>>, <<>>))
  assert simplifile.read(directory <> "/out.txt") == Ok("written by wasm")
  assert run(directory, "read")
    == Ok(wasi_exec.Output(0, <<0, 0, "hello">>, <<>>))
  let assert Error("trap: " <> _) = run(directory, "trap")
  Nil
}
