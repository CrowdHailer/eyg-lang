import cloud/compute
import cloud/compute/execute
import cloud/file_system
import cloud/helpers
import cloud/storage
import cloud/wasm
import eyg/hub/cache
import gleam/dict
import gleam/erlang/process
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
    wasm.run(context.blobs, root, input, wasm.default_limits, wasm.allow_all)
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
        wasm.allow_all,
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
      wasm.allow_all,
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
    wasm.run(
      context.blobs,
      root,
      input(cid, "/project", <<>>),
      limits,
      wasm.allow_all,
    )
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
      wasm.allow_all,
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
      wasm.allow_all,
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
      wasm.allow_all,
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
      wasm.allow_all,
    )
  assert reason == "/notes.txt is not a directory"
  assert same == root
  let assert Ok(#(Error(reason), _)) =
    wasm.run(
      context.blobs,
      root,
      input(cid, "/missing", <<>>),
      wasm.default_limits,
      wasm.allow_all,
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
      wasm.allow_all,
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
      wasm.allow_all,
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

/// A check that allows everything and records what was checked.
fn recording() {
  let subject = process.new_subject()
  let check = fn(effect) {
    process.send(subject, effect)
    Ok(Ok(Nil))
  }
  #(check, fn() { received(subject, []) })
}

fn received(subject, effects) {
  case process.receive(subject, 0) {
    Ok(effect) -> received(subject, [effect, ..effects])
    Error(Nil) -> list.reverse(effects)
  }
}

pub fn reads_and_writes_are_checked_with_paths_in_the_box_test() {
  let context = helpers.context()
  let #(root, cid) = setup(context)
  let #(check, checked) = recording()
  let assert Ok(#(Ok(_), _)) =
    wasm.run(
      context.blobs,
      root,
      input(cid, "/project", <<>>),
      wasm.default_limits,
      check,
    )
  assert checked()
    == [wasm.WriteFile("/project/out.txt", <<"written by wasm">>)]

  let #(root, cid) = add_module(context, root, "read.wat")
  let assert Ok(#(Ok(output), _)) =
    wasm.run(
      context.blobs,
      root,
      input(cid, "/project", <<>>),
      wasm.default_limits,
      check,
    )
  assert output.stdout == <<0, 0, "input">>
  // A read of the whole file is checked, with the size of the file as the limit.
  assert checked()
    == [wasm.ReadFile("/project/in.txt", 5), wasm.ReadDirectory("/project")]
}

pub fn denied_reads_are_errors_for_the_module_test() {
  let context = helpers.context()
  let #(root, _) = setup(context)
  let #(root, cid) = add_module(context, root, "read.wat")
  let deny = fn(effect) {
    case effect {
      wasm.ReadFile(..) | wasm.ReadDirectory(..) -> Ok(Error("denied"))
      _ -> Ok(Ok(Nil))
    }
  }
  let assert Ok(#(Ok(output), same)) =
    wasm.run(
      context.blobs,
      root,
      input(cid, "/project", <<>>),
      wasm.default_limits,
      deny,
    )
  // Both fail with EACCES and nothing is read.
  assert output == run_wasm.Output(exit: 0, stdout: <<2, 2>>, stderr: <<>>)
  assert same == root
}

pub fn denied_writes_discard_the_run_test() {
  let context = helpers.context()
  let #(root, cid) = setup(context)
  let deny = fn(effect) {
    case effect {
      wasm.WriteFile(path: "/project/out.txt", ..) -> Ok(Error("no out.txt"))
      _ -> Ok(Ok(Nil))
    }
  }
  let assert Ok(#(Error(reason), same)) =
    wasm.run(
      context.blobs,
      root,
      input(cid, "/project", <<>>),
      wasm.default_limits,
      deny,
    )
  assert reason == "no out.txt"
  assert same == root
}

pub fn a_failed_check_is_a_failure_of_the_host_test() {
  let context = helpers.context()
  let #(root, _) = setup(context)
  let #(root, cid) = add_module(context, root, "read.wat")
  let assert Error("broken") =
    wasm.run(
      context.blobs,
      root,
      input(cid, "/project", <<>>),
      wasm.default_limits,
      fn(_) { Error("broken") },
    )
}

pub fn changes_are_the_effects_eyg_code_would_perform_test() {
  let context = helpers.context()
  let #(root, cid) = setup(context)
  let files = fn(root, effect) {
    let assert Ok(Ok(root)) = compute.files(context, effect(root))
    root
  }
  let root =
    root
    |> files(file_system.write(_, "/project/a.txt", <<"a">>))
    |> files(file_system.write(_, "/project/b.txt", <<"b">>))
    |> files(file_system.make_directory(_, "/project/d"))
    |> files(file_system.write(_, "/project/d/x.txt", <<"x">>))
    |> files(file_system.write(_, "/project/f", <<"f">>))
    |> files(file_system.make_directory(_, "/project/g"))
    |> files(file_system.write(_, "/project/g/y.txt", <<"y">>))
  // A directory not in the store, unchanged so it must not be read.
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
  let after =
    root
    |> files(file_system.write(_, "/project/a.txt", <<"A">>))
    |> files(file_system.delete(_, "/project/b.txt"))
    |> files(file_system.write(_, "/project/c.txt", <<"c">>))
    |> files(file_system.delete(_, "/project/d"))
    |> files(file_system.delete(_, "/project/f"))
    |> files(file_system.make_directory(_, "/project/f"))
    |> files(file_system.write(_, "/project/f/z.txt", <<"z">>))
    |> files(file_system.delete(_, "/project/g"))
    |> files(file_system.write(_, "/project/g", <<"g">>))
    |> files(file_system.make_directory(_, "/project/new"))
    |> files(file_system.make_directory(_, "/project/new/nested"))
    |> files(file_system.write(_, "/project/new/nested/n.txt", <<"n">>))
  let prepare = fn(root) {
    let assert Ok(Ok(prepared)) =
      compute.files(context, wasm.prepare(root, input(cid, "/project", <<>>)))
    prepared
  }
  let prepared = prepare(root)
  let assert Ok(changes) =
    compute.files(context, wasm.changes(prepared, prepare(after).directory))
  assert changes
    == [
      wasm.WriteFile("/project/a.txt", <<"A">>),
      wasm.DeleteFile("/project/b.txt"),
      wasm.WriteFile("/project/c.txt", <<"c">>),
      wasm.DeleteFile("/project/d"),
      wasm.DeleteFile("/project/f"),
      wasm.MakeDirectory("/project/f"),
      wasm.WriteFile("/project/f/z.txt", <<"z">>),
      wasm.DeleteFile("/project/g"),
      wasm.WriteFile("/project/g", <<"g">>),
      wasm.MakeDirectory("/project/new"),
      wasm.MakeDirectory("/project/new/nested"),
      wasm.WriteFile("/project/new/nested/n.txt", <<"n">>),
    ]
  let assert Ok([]) =
    compute.files(context, wasm.changes(prepared, prepared.directory))
}

pub fn policy_checks_files_written_by_a_module_test() {
  let context = helpers.context()
  let #(root, cid) = setup(context)
  let assert Ok(Ok(root)) =
    compute.files(context, file_system.make_directory(root, "/skills"))
  let state = state(context)
  let #(policy, state) = policy(state)
  let code = fn(directory) { "match perform RunWasm({
  module: \"" <> cid <> "\",
  arguments: [],
  directory: \"" <> directory <> "\",
  stdin: !string_to_binary(\"\")
}) {
  Ok(output) -> { \"ran\" }
  Error(reason) -> { reason }
}" }
  let #(outcome, state, same, _output) =
    execute.run(code("/skills"), state, policy, root, fn(_) { Nil })
  assert outcome == Ok("Writing to /skills is denied by policy")
  assert same == root

  // The whole box can be given to a module, its writes are checked the same.
  let #(outcome, _state, new_root, _output) =
    execute.run(code("/"), state, policy, root, fn(_) { Nil })
  assert outcome == Ok("ran")
  assert read(context, new_root, "/out.txt") == Ok(<<"written by wasm">>)
}

pub fn policy_checks_files_read_by_a_module_test() {
  let context = helpers.context()
  let #(root, _) = setup(context)
  let #(root, cid) = add_module(context, root, "read.wat")
  let state = state(context)
  let assert Ok(code) = simplifile.read("policy.eyg")
  let code =
    string.replace(
      code,
      "read_file: pass,",
      "read_file: (input) -> { Mock(Error(\"secret\")) },",
    )
  let #(policy, state) =
    execute.load_policy(
      code,
      source.Host("policy.eyg"),
      state,
      execute.template(),
    )
  let assert Ok(policy) = policy
  let check =
    execute.check_file(
      policy,
      state,
      source.Location(source.Inline, source.Json),
    )
  let assert Ok(#(Ok(output), _)) =
    wasm.run(
      context.blobs,
      root,
      input(cid, "/project", <<>>),
      wasm.default_limits,
      check,
    )
  // The read is denied, listing the directory is not.
  assert output.stdout == <<2, 0>>
}
