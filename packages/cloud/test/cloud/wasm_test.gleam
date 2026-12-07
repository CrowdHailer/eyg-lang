import cloud/compute
import cloud/compute/execute
import cloud/file_system
import cloud/helpers
import cloud/storage
import cloud/wasm
import eyg/hub/cache
import gleam/dict
import gleam/list
import gleam/option.{Some}
import gleam/string
import multiformats/cid/v1
import multiformats/hashes
import ogre/origin
import simplifile
import touch_grass/run_wasm
import touch_grass/source
import unixfs
import unixfs/mfs

// Echoes stdin, writes /out.txt and exits with status 3.
fn fixture() {
  let assert Ok(bytes) = simplifile.read_bits("test/fixtures/echo.wat")
  bytes
}

/// A box with the module stored at /bin/echo.wat and a project directory.
fn setup(context: storage.Context) {
  let module = fixture()
  let files = fn(effect) {
    let assert Ok(Ok(root)) = compute.files(context, effect)
    root
  }
  let assert Ok(root) = compute.files(context, file_system.empty())
  let root = files(file_system.make_directory(root, "/bin"))
  let root = files(file_system.write(root, "/bin/echo.wat", module))
  let root = files(file_system.make_directory(root, "/project"))
  let root = files(file_system.write(root, "/project/in.txt", <<"input">>))
  let root = files(file_system.write(root, "/notes.txt", <<"untouched">>))
  // Writing a file is all it takes to make its contents referenceable by hash.
  let cid = v1.to_string(mfs.identify(mfs.File(module)).cid)
  #(root, cid)
}

fn read(context, root, path) {
  let assert Ok(result) = compute.files(context, file_system.read(root, path))
  result
}

fn input(module, directory, stdin) {
  run_wasm.Input(module:, arguments: [], directory:, stdin:)
}

/// Write a fixture to the box and return the new root and its reference.
fn add_module(context, root, name) {
  let assert Ok(bytes) = simplifile.read_bits("test/fixtures/" <> name)
  let assert Ok(Ok(root)) =
    compute.files(context, file_system.write(root, "/bin/" <> name, bytes))
  #(root, v1.to_string(mfs.identify(mfs.File(bytes)).cid))
}

pub fn run_module_against_directory_test() {
  let context = helpers.context()
  let #(root, cid) = setup(context)
  let input = input(cid, "/project", <<"hi">>)
  let assert Ok(#(Ok(output), new_root)) =
    wasm.run(context.blobs, root, input, wasm.default_limits)
  assert output == run_wasm.Output(exit: 3, stdout: <<"hi">>, stderr: <<>>)
  assert read(context, new_root, "/project/out.txt")
    == Ok(<<"written by wasm">>)
  assert read(context, new_root, "/project/in.txt") == Ok(<<"input">>)
  assert read(context, new_root, "/notes.txt") == Ok(<<"untouched">>)
  // The original revision is immutable.
  assert read(context, root, "/project/out.txt") == Error(simplifile.Enoent)
}

pub fn nothing_about_the_host_is_observable_test() {
  // Separate organisations, so nothing is shared between the runs.
  let run = fn() {
    let context = helpers.context()
    let #(root, _) = setup(context)
    let #(root, cid) = add_module(context, root, "observe.wat")
    let assert Ok(#(Ok(output), after)) =
      wasm.run(
        context.blobs,
        root,
        input(cid, "/project", <<>>),
        wasm.default_limits,
      )
    // Reading a directory does not change it, it is stored again as the same block.
    assert after == root
    output.stdout
  }
  let first = run()
  assert first == run()
  let assert <<
    clock:64,
    _random:bytes-size(8),
    _dev:64,
    ino:little-64,
    _filestat:bytes-size(32),
    mtime:64,
    _ctime:64,
    listing:bits,
  >> = first
  assert clock == 0
  assert ino == 1
  assert mtime == 0
  // Entries are listed in name order.
  let assert <<
    _:bytes-size(24),
    ".",
    _:bytes-size(24),
    "..",
    _:bytes-size(24),
    "in.txt",
  >> = listing
}

pub fn only_blocks_that_are_used_are_read_test() {
  let context = helpers.context()
  let #(root, cid) = setup(context)
  // A directory whose block is not in the store, the module never looks inside it.
  let missing =
    v1.Cid(unixfs.dag_pb_code, hashes.Multihash(hashes.Sha256, <<0:256>>))
  let assert Ok(Ok(project)) =
    compute.files(context, mfs.read_directory(root, ["project"]))
  let assert Ok(Ok(root)) =
    compute.files(context, {
      use entry <- mfs.Get(root)
      use entry <- mfs.then(
        mfs.replace_directory(Some(entry), ["project"], [
          unixfs.Link(missing, "elsewhere", 1),
          ..project
        ]),
      )
      use entry <- mfs.try(entry)
      use stored <- mfs.Put(entry)
      mfs.Done(Ok(stored.cid))
    })
  let assert Ok(#(Ok(output), new_root)) =
    wasm.run(
      context.blobs,
      root,
      input(cid, "/project", <<"hi">>),
      wasm.default_limits,
    )
  assert output.exit == 3
  assert read(context, new_root, "/project/out.txt")
    == Ok(<<"written by wasm">>)
  let assert Ok(Ok(links)) =
    compute.files(context, mfs.read_directory(new_root, ["project"]))
  let assert Ok(link) = list.find(links, fn(link) { link.name == "elsewhere" })
  assert link.cid == missing
}

pub fn out_of_fuel_test() {
  let context = helpers.context()
  let #(root, _) = setup(context)
  let #(root, cid) = add_module(context, root, "spin.wat")
  let limits = wasm.Limits(..wasm.default_limits, fuel: 1_000_000)
  let assert Ok(#(Error(reason), same)) =
    wasm.run(context.blobs, root, input(cid, "/project", <<>>), limits)
  assert reason == "out of fuel"
  assert same == root
}

pub fn trap_test() {
  let context = helpers.context()
  let #(root, _) = setup(context)
  let module = <<"(module (func (export \"_start\") unreachable))">>
  let assert Ok(Ok(root)) =
    compute.files(context, file_system.write(root, "/bin/trap.wat", module))
  let cid = v1.to_string(mfs.identify(mfs.File(module)).cid)
  let assert Ok(#(Error(reason), same)) =
    wasm.run(
      context.blobs,
      root,
      input(cid, "/project", <<>>),
      wasm.default_limits,
    )
  assert string.starts_with(reason, "trap: ")
  assert same == root
}

pub fn invalid_module_reference_test() {
  let context = helpers.context()
  let #(root, _cid) = setup(context)
  let assert Ok(#(Error(reason), same)) =
    wasm.run(
      context.blobs,
      root,
      input("not a cid", "/project", <<>>),
      wasm.default_limits,
    )
  assert same == root
  assert reason == "invalid module CID: not a cid"

  // A directory is not a module, even if it is referenced by hash.
  let assert Ok(#(Error(reason), _)) =
    wasm.run(
      context.blobs,
      root,
      input(v1.to_string(root), "/project", <<>>),
      wasm.default_limits,
    )
  assert reason == "module must be the CID of a raw block"
}

pub fn directory_must_exist_test() {
  let context = helpers.context()
  let #(root, cid) = setup(context)
  let assert Ok(#(Error(reason), same)) =
    wasm.run(
      context.blobs,
      root,
      input(cid, "/notes.txt", <<>>),
      wasm.default_limits,
    )
  assert reason == "/notes.txt is not a directory"
  assert same == root
  let assert Ok(#(Error(reason), _)) =
    wasm.run(
      context.blobs,
      root,
      input(cid, "/missing", <<>>),
      wasm.default_limits,
    )
  assert reason == "/missing is not a directory"
}

pub fn invalid_module_bytes_test() {
  let context = helpers.context()
  let #(root, _cid) = setup(context)
  let assert Ok(Ok(root)) =
    compute.files(context, file_system.write(root, "/bin/junk", <<"junk">>))
  let cid = v1.to_string(mfs.identify(mfs.File(<<"junk">>)).cid)
  let assert Ok(#(Error(reason), same)) =
    wasm.run(
      context.blobs,
      root,
      input(cid, "/project", <<>>),
      wasm.default_limits,
    )
  assert string.starts_with(reason, "invalid WebAssembly module")
  assert same == root
}

pub fn missing_module_is_a_failure_of_the_store_test() {
  let context = helpers.context()
  let #(root, _cid) = setup(context)
  // Never written, so the block is not in this organisation's store.
  let cid = v1.to_string(mfs.identify(mfs.File(<<"elsewhere">>)).cid)
  let assert Error(_) =
    wasm.run(
      context.blobs,
      root,
      input(cid, "/project", <<>>),
      wasm.default_limits,
    )
}

fn state(context: storage.Context) {
  execute.State(
    origin: origin.http("localhost"),
    cache: cache.ready(),
    secrets: dict.new(),
    blobs: context.blobs,
  )
}

fn policy(state) {
  let assert Ok(code) = simplifile.read("policy.eyg")
  let #(policy, state) =
    execute.load_policy(
      code,
      source.Host("policy.eyg"),
      state,
      execute.template(),
    )
  let assert Ok(policy) = policy
  #(policy, state)
}

pub fn run_from_eyg_test() {
  let context = helpers.context()
  let #(root, cid) = setup(context)
  let state = state(context)
  let #(policy, state) = policy(state)
  let code = "match perform RunWasm({
  module: \"" <> cid <> "\",
  arguments: [],
  directory: \"/project\",
  stdin: !string_to_binary(\"from eyg\")
}) {
  Ok(output) -> { output.exit }
  Error(reason) -> { reason }
}"
  let #(outcome, _state, new_root, _output) =
    execute.run(code, state, policy, root, fn(_) { Nil })
  assert outcome == Ok("3")
  assert read(context, new_root, "/project/out.txt")
    == Ok(<<"written by wasm">>)
}

pub fn policy_denies_root_directory_test() {
  let context = helpers.context()
  let #(root, cid) = setup(context)
  let state = state(context)
  let #(policy, state) = policy(state)
  let code = "match perform RunWasm({
  module: \"" <> cid <> "\",
  arguments: [],
  directory: \"/\",
  stdin: !string_to_binary(\"\")
}) {
  Ok(output) -> { \"ran\" }
  Error(reason) -> { reason }
}"
  let #(outcome, _state, same, _output) =
    execute.run(code, state, policy, root, fn(_) { Nil })
  assert outcome == Ok("Running WebAssembly in / is denied by policy")
  assert same == root
}
