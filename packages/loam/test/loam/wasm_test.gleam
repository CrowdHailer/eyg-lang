//// The fixtures are compiled from the `.wat` file beside each, for example with `wasm-tools parse x.wat -o x.wasm`.
//// They are copies of the cloud's fixtures, so the same modules are tested in both runtimes.

import gleam/dict
import gleam/javascript/promise
import gleam/string
import loam/platform/run_wasm
import loam/sandbox
import loam/sandbox/fs
import loam/system
import loam/wasm
import simplifile
import touch_grass/run_wasm as effect
import touch_grass/source

const origin = source.Host("/project/entry.eyg")

fn fixture(name) {
  let assert Ok(bytes) = simplifile.read_bits("test/fixtures/" <> name)
  bytes
}

/// A computer with a data directory, a project and the module stored under its CID.
fn computer(module: BitArray) -> #(sandbox.Sandbox(Nil), String) {
  let sandbox =
    sandbox.sandbox()
    |> sandbox.with_env("HOME", "/home")
    |> sandbox.with_env("XDG_DATA_HOME", "/data")
    |> sandbox.with_file("/project/in.txt", "hello")
    |> sandbox.with_file("/project/src/main.txt", "main")
  let assert #(sandbox.Returned(Ok(cid)), sandbox) =
    sandbox.run(run_wasm.add(module), sandbox)
  #(sandbox, cid)
}

fn input(module, stdin) {
  effect.Input(module:, arguments: [], directory: "/project", stdin:)
}

fn run(sandbox, input) {
  let assert #(sandbox.Returned(result), sandbox) =
    sandbox.run(run_wasm.run(origin, input, wasm.default_limits), sandbox)
  #(result, sandbox)
}

fn read(sandbox: sandbox.Sandbox(_), path) {
  fs.read_bits(sandbox.file_system, path)
}

pub fn modules_are_kept_in_the_data_directory_by_cid_test() {
  let module = fixture("echo.wasm")
  let #(sandbox, cid) = computer(module)
  assert string.starts_with(cid, "bafkrei")
  assert read(sandbox, "/data/eyg/wasm/" <> cid) == Ok(module)
  let assert #(sandbox.Returned(same), _) =
    sandbox.run(run_wasm.identify(module), sandbox)
  assert same == cid
}

pub fn echo_writes_back_to_the_directory_test() {
  let #(sandbox, cid) = computer(fixture("echo.wasm"))
  let #(result, after) = run(sandbox, input(cid, <<"hi">>))
  let assert Ok(effect.Output(exit: 3, stdout: <<"hi">>, stderr: <<>>)) = result
  assert read(after, "/project/out.txt") == Ok(<<"written by wasm">>)
  assert read(after, "/project/in.txt") == Ok(<<"hello">>)
  assert read(after, "/project/src/main.txt") == Ok(<<"main">>)
}

pub fn nothing_about_the_computer_is_observable_test() {
  let #(sandbox, cid) = computer(fixture("observe.wasm"))
  let #(result, after) = run(sandbox, input(cid, <<>>))
  let assert Ok(effect.Output(exit: 0, stdout:, ..)) = result
  // Reading the directory changes nothing.
  assert after.file_system == sandbox.file_system
  let assert <<
    clock:bytes-size(8),
    random:bytes-size(8),
    _dev:64,
    ino:bytes-size(8),
    _filestat:bytes-size(32),
    mtime:bytes-size(8),
    _ctime:64,
    listing:bits,
  >> = stdout
  assert clock == <<0:64>>
  // The same bytes as the cloud's runner, see `random_bytes_are_fixed` in `packages/wasi_runner`.
  assert random == <<73, 86, 90, 98, 58, 142, 124, 218>>
  assert ino == <<1, 0:56>>
  assert mtime == <<0:64>>
  // Entries are listed in name order.
  let assert <<
    _:bytes-size(24),
    ".",
    _:bytes-size(24),
    "..",
    _:bytes-size(24),
    "in.txt",
    _:bytes-size(24),
    "src",
  >> = listing
  let #(again, _) = run(sandbox, input(cid, <<>>))
  assert again == result
}

pub fn read_files_and_directories_test() {
  let #(sandbox, cid) = computer(fixture("read.wasm"))
  let #(result, _) = run(sandbox, input(cid, <<>>))
  let assert Ok(effect.Output(exit: 0, stdout: <<0, 0, "hello">>, ..)) = result
}

pub fn a_trap_changes_nothing_test() {
  let #(sandbox, cid) = computer(fixture("trap.wasm"))
  let #(result, after) = run(sandbox, input(cid, <<>>))
  let assert Error(reason) = result
  assert string.starts_with(reason, "trap: ")
  assert after.file_system == sandbox.file_system
}

pub fn invalid_module_test() {
  let #(sandbox, cid) = computer(<<"not wasm">>)
  let #(result, _) = run(sandbox, input(cid, <<>>))
  let assert Error("invalid WebAssembly module: " <> _) = result
}

pub fn missing_module_test() {
  let #(sandbox, _) = computer(fixture("echo.wasm"))
  let assert #(sandbox.Returned(other), _) =
    sandbox.run(run_wasm.identify(fixture("spin.wasm")), sandbox)
  let #(result, _) = run(sandbox, input(other, <<>>))
  let assert Error(reason) = result
  assert string.contains(reason, "eyg wasm add")
}

pub fn module_must_match_its_cid_test() {
  let #(sandbox, cid) = computer(fixture("echo.wasm"))
  let sandbox =
    sandbox.with_file_bits(sandbox, "/data/eyg/wasm/" <> cid, <<"changed">>)
  let #(result, _) = run(sandbox, input(cid, <<>>))
  assert result == Error("module " <> cid <> " does not match its CID")
}

pub fn module_reference_must_be_a_raw_cid_test() {
  let #(sandbox, _) = computer(fixture("echo.wasm"))
  let #(result, _) = run(sandbox, input("nonsense", <<>>))
  assert result == Error("invalid module CID: nonsense")
  // The empty UnixFS directory, a dag-pb block.
  let directory = "bafybeiczsscdsbs7ffqz55asqdf3smv6klcw3gofszvwlyarci47bgf354"
  let #(result, _) = run(sandbox, input(directory, <<>>))
  assert result == Error("module must be the CID of a raw block")
}

pub fn directory_must_exist_test() {
  let #(sandbox, cid) = computer(fixture("echo.wasm"))
  let #(result, _) =
    run(sandbox, effect.Input(..input(cid, <<>>), directory: "/missing"))
  assert result == Error("invalid directory: /missing")
}

pub fn directory_is_relative_to_the_source_test() {
  let #(sandbox, cid) = computer(fixture("echo.wasm"))
  let sandbox = sandbox.with_directory(sandbox, "/project/sub")
  let #(result, after) =
    run(sandbox, effect.Input(..input(cid, <<>>), directory: "sub"))
  let assert Ok(effect.Output(exit: 3, ..)) = result
  assert read(after, "/project/sub/out.txt") == Ok(<<"written by wasm">>)
}

pub fn changes_are_listed_as_a_cloud_box_lists_them_test() {
  let old =
    dict.from_list([
      #("same", wasm.File(<<"a">>)),
      #("edit", wasm.File(<<"a">>)),
      #("gone", wasm.Directory(dict.from_list([#("x", wasm.File(<<>>))]))),
      #("file_to_dir", wasm.File(<<>>)),
      #("dir_to_file", wasm.Directory(dict.new())),
    ])
  let new =
    dict.from_list([
      #("same", wasm.File(<<"a">>)),
      #("edit", wasm.File(<<"b">>)),
      #(
        "file_to_dir",
        wasm.Directory(dict.from_list([#("y", wasm.File(<<>>))])),
      ),
      #("dir_to_file", wasm.File(<<"z">>)),
      #("new", wasm.Directory(dict.new())),
    ])
  assert wasm.changes("/p", old, new)
    == [
      wasm.DeleteFile("/p/dir_to_file"),
      wasm.WriteFile("/p/dir_to_file", <<"z">>),
      wasm.WriteFile("/p/edit", <<"b">>),
      wasm.DeleteFile("/p/file_to_dir"),
      wasm.MakeDirectory("/p/file_to_dir"),
      wasm.WriteFile("/p/file_to_dir/y", <<>>),
      wasm.DeleteFile("/p/gone"),
      wasm.MakeDirectory("/p/new"),
    ]
  assert wasm.changes("/p", old, old) == []
}

pub fn flatten_and_unflatten_test() {
  let tree =
    dict.from_list([
      #("a", wasm.Directory(dict.from_list([#("b", wasm.File(<<1>>))]))),
      #("empty", wasm.Directory(dict.new())),
      #("c", wasm.File(<<2>>)),
    ])
  let #(directories, files) = wasm.flatten(tree)
  assert directories == ["a", "empty"]
  assert files == [#("a/b", <<1>>), #("c", <<2>>)]
  assert wasm.unflatten(directories, files) == tree
}

fn job(module, limits) {
  wasm.Job(
    module:,
    arguments: ["main"],
    stdin: <<"hi">>,
    directory: dict.new(),
    limits:,
  )
}

pub fn a_worker_runs_the_same_module_test() {
  let module = fixture("echo.wasm")
  use result <- promise.map(
    wasm.run_in_worker(job(module, wasm.default_limits)),
  )
  assert result == wasm.run_here(job(module, wasm.default_limits))
  let assert Ok(wasm.Finished(exit: 3, stdout: <<"hi">>, ..)) = result
}

pub fn a_worker_is_stopped_after_the_timeout_test() {
  let limits = wasm.Limits(..wasm.default_limits, timeout: 200)
  use result <- promise.map(
    wasm.run_in_worker(job(fixture("spin.wasm"), limits)),
  )
  assert result == Error("timed out after 200ms")
}

pub fn the_system_runs_modules_in_a_worker_test() {
  use result <- promise.map(
    system.run(system.run_wasm(job(fixture("echo.wasm"), wasm.default_limits))),
  )
  let assert Ok(wasm.Finished(exit: 3, ..)) = result
}

pub fn output_is_limited_test() {
  let limits = wasm.Limits(..wasm.default_limits, max_output: 1)
  let assert Ok(wasm.Finished(stdout: <<"h">>, ..)) =
    wasm.run_here(job(fixture("echo.wasm"), limits))
}

pub fn writes_are_limited_test() {
  // The module is told the disk is full, its write fails and it still exits.
  let limits = wasm.Limits(..wasm.default_limits, max_write: 3)
  let assert Ok(wasm.Finished(exit: 3, directory:, ..)) =
    wasm.run_here(job(fixture("echo.wasm"), limits))
  assert dict.get(directory, "out.txt") == Ok(wasm.File(<<>>))
}
