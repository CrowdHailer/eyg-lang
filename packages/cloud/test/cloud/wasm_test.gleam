import cloud/access/policy as policies
import cloud/compute
import cloud/compute/execute
import cloud/helpers
import cloud/storage
import cloud/wasm
import cloud/wasm_fixture
import envoy
import eyg/hub/cache
import eyg/interpreter/value as v
import gleam/dict
import gleam/erlang/process
import gleam/list
import gleam/option.{Some}
import gleam/string
import multiformats/cid/v1
import multiformats/hashes
import ogre/origin
import simplifile
import touch_grass/source
import touch_grass/wasi_exec
import unixfs
import unixfs/changes
import unixfs/mfs

/// A box with a WASI command, a mounted project and an unrelated file.
fn setup(context: storage.Context, name: String) {
  let root =
    mfs.Directory([])
    |> write(context, _, "/project/in.txt", <<"input">>)
    |> write(context, _, "/notes.txt", <<"untouched">>)
  add_module(context, root, name)
}

fn path(text) {
  let assert Ok(path) = mfs.path(text)
  path
}

fn edit(context: storage.Context, root, effect) {
  let assert Ok(Ok(root)) = storage.run(context, effect(root))
  root
}

/// Write a file, creating its parent directories.
fn write(context, root, file, contents) {
  edit(context, root, compute.write(_, path(file), contents))
}

fn make_directory(context, root, directory) {
  edit(context, root, mfs.make_directory(_, path(directory)))
}

fn read(context: storage.Context, root, file) {
  let assert Ok(result) = storage.run(context, mfs.read(root, path(file)))
  result
}

/// Add a link to a directory that is not in the store to /project.
fn add_missing(context: storage.Context, root) {
  let missing =
    v1.Cid(unixfs.dag_pb_code, hashes.Multihash(hashes.Sha256, <<0:256>>))
  let assert Ok(name) = mfs.segment("elsewhere")
  let assert Ok(Ok(project)) =
    storage.run(context, mfs.read_directory(root, path("/project")))
  let root =
    edit(
      context,
      root,
      mfs.replace_directory(_, path("/project"), [
        unixfs.Link(missing, name, 1),
        ..project
      ]),
    )
  #(root, missing, name)
}

fn input(module, directory, stdin) {
  wasi_exec.Input(module:, arguments: [], directory:, stdin:)
}

/// Give EYG code access to a fixture as an ordinary file.
fn add_module(context, root, name) {
  let assert Ok(bytes) =
    simplifile.read_bits("../wasi_runner/fixtures/" <> name)
  let root = write(context, root, "/bin/" <> name, bytes)
  #(root, bytes)
}

fn run(context: storage.Context, root, module, check) {
  wasm.run(
    context.blobs,
    root,
    input(module, "/project", <<>>),
    wasi_exec.default_limits,
    check,
  )
}

fn rejected(context: storage.Context, root, module, directory) {
  let assert Ok(#(Error(reason), same)) =
    wasm.run(
      context.blobs,
      root,
      input(module, directory, <<>>),
      wasi_exec.default_limits,
      wasm.allow_all,
    )
  assert same == root
  reason
}

pub fn run_module_against_directory_test() {
  let context = helpers.context()
  let root = write(context, mfs.Directory([]), "/project/in.txt", <<"input">>)
  let root = write(context, root, "/notes.txt", <<"untouched">>)
  let assert Ok(module) =
    simplifile.read_bits("../wasi_runner/fixtures/echo.wasm")
  // The command itself was never stored in the box.
  let input = input(module, "/project", <<"hi">>)
  let assert Ok(#(Ok(output), new_root)) =
    wasm.run(
      context.blobs,
      root,
      input,
      wasi_exec.default_limits,
      wasm.allow_all,
    )
  assert output == wasi_exec.Output(exit: 3, stdout: <<"hi">>, stderr: <<>>)
  assert read(context, new_root, "/project/out.txt")
    == Ok(<<"written by wasm">>)
  assert read(context, new_root, "/project/in.txt") == Ok(<<"input">>)
  assert read(context, new_root, "/notes.txt") == Ok(<<"untouched">>)
  // The original revision is immutable.
  assert read(context, root, "/project/out.txt") == Error(simplifile.Enoent)
}

pub fn nothing_about_the_host_is_observable_test() {
  // Separate organisations, so nothing is shared between the runs.
  let observe = fn() {
    let context = helpers.context()
    let #(root, module) = setup(context, "observe.wasm")
    let assert Ok(#(Ok(output), after)) =
      run(context, root, module, wasm.allow_all)
    // Reading a directory does not change it, it is stored again as the same block.
    assert after == root
    output.stdout
  }
  let first = observe()
  assert first == observe()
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
  let #(root, module) = setup(context, "echo.wasm")
  // A directory whose block is not in the store, the module never looks inside it.
  let #(root, missing, name) = add_missing(context, root)
  let assert Ok(#(Ok(output), new_root)) =
    wasm.run(
      context.blobs,
      root,
      input(module, "/project", <<"hi">>),
      wasi_exec.default_limits,
      wasm.allow_all,
    )
  assert output.exit == 3
  assert read(context, new_root, "/project/out.txt")
    == Ok(<<"written by wasm">>)
  let assert Ok(Ok(links)) =
    storage.run(context, mfs.read_directory(new_root, path("/project")))
  let assert Ok(link) = list.find(links, fn(link) { link.name == name })
  assert link.cid == missing
}

pub fn out_of_fuel_test() {
  let context = helpers.context()
  let #(root, module) = setup(context, "spin.wasm")
  let limits = wasi_exec.Limits(..wasi_exec.default_limits, fuel: 1_000_000)
  let assert Ok(#(Error(reason), same)) =
    wasm.run(
      context.blobs,
      root,
      input(module, "/project", <<>>),
      limits,
      wasm.allow_all,
    )
  assert reason == "out of fuel"
  assert same == root
}

pub fn trap_test() {
  let context = helpers.context()
  let #(root, module) = setup(context, "write_trap.wasm")
  let #(check, checked) = recording()
  let assert Ok(#(Error(reason), same)) = run(context, root, module, check)
  assert string.starts_with(reason, "trap: ")
  assert checked()
    == [
      changes.WriteFile("/project/trap.txt", <<>>),
      changes.WriteFile("/project/trap.txt", <<"ok">>),
    ]
  assert same == root
}

pub fn directory_must_exist_test() {
  let context = helpers.context()
  let #(root, module) = setup(context, "echo.wasm")
  assert rejected(context, root, module, "/notes.txt")
    == "/notes.txt is not a directory"
  assert rejected(context, root, module, "/missing")
    == "/missing is not a directory"
}

pub fn invalid_module_bytes_test() {
  let context = helpers.context()
  assert string.starts_with(
    rejected(context, mfs.Directory([]), <<"junk">>, "/"),
    "invalid WebAssembly module",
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

pub fn run_from_eyg_test() {
  let context = helpers.context()
  let #(root, _) = setup(context, "echo.wasm")
  let state = state(context)
  let assert Ok(#(policy, state)) = execute.default_policy(state)
  let code =
    "let result = " <> wasm_fixture.run_echo("/project", "from eyg") <> "
match result {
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
  let #(root, module) = setup(context, "echo.wasm")
  let #(check, checked) = recording()
  let assert Ok(#(Ok(_), _)) = run(context, root, module, check)
  // Opening with CREAT|TRUNC and writing each have their own gate.
  // Publishing the final tree must not call either gate again.
  assert checked()
    == [
      changes.WriteFile("/project/out.txt", <<>>),
      changes.WriteFile("/project/out.txt", <<"written by wasm">>),
    ]

  let #(root, module) = add_module(context, root, "read.wasm")
  let assert Ok(#(Ok(output), _)) = run(context, root, module, check)
  assert output.stdout == <<0, 0, "input">>
  // A read of the whole file is checked, with the size of the file as the limit.
  assert checked()
    == [
      changes.ReadFile("/project/in.txt", 5),
      changes.ReadDirectory("/project"),
    ]
}

pub fn denied_reads_are_errors_for_the_module_test() {
  let context = helpers.context()
  let #(root, module) = setup(context, "read.wasm")
  let deny = fn(effect) {
    case effect {
      changes.ReadFile(..) | changes.ReadDirectory(..) -> Ok(Error("denied"))
      _ -> Ok(Ok(Nil))
    }
  }
  let assert Ok(#(Ok(output), same)) = run(context, root, module, deny)
  // Both fail with EACCES and nothing is read.
  assert output == wasi_exec.Output(exit: 0, stdout: <<2, 2>>, stderr: <<>>)
  assert same == root
}

pub fn denied_create_can_be_handled_by_the_guest_test() {
  let context = helpers.context()
  let #(root, module) = setup(context, "recover.wasm")
  let deny = fn(effect) {
    case effect {
      changes.WriteFile("/project/denied.txt", _) -> Ok(Error("denied"))
      _ -> Ok(Ok(Nil))
    }
  }
  let assert Ok(#(Ok(output), updated)) = run(context, root, module, deny)
  assert output == wasi_exec.Output(exit: 0, stdout: <<2>>, stderr: <<>>)
  assert read(context, updated, "/project/denied.txt")
    == Error(simplifile.Enoent)
  assert read(context, updated, "/project/allowed.txt") == Ok(<<"ok">>)
}

pub fn denied_write_preserves_the_approved_empty_file_test() {
  let context = helpers.context()
  let #(root, module) = setup(context, "echo.wasm")
  let deny = fn(effect) {
    case effect {
      changes.WriteFile("/project/out.txt", <<"written by wasm">>) ->
        Ok(Error("denied"))
      _ -> Ok(Ok(Nil))
    }
  }
  // The echo command ignores the failed write and exits normally with 3.
  let assert Ok(#(Ok(output), updated)) = run(context, root, module, deny)
  assert output.exit == 3
  assert read(context, updated, "/project/out.txt") == Ok(<<>>)
  let written = mfs.identify(mfs.File(<<"written by wasm">>))
  assert storage.run(context, mfs.get(written.cid)) == Error("not found")
}

pub fn removing_the_only_empty_directory_reuses_its_block_test() {
  let context = helpers.context()
  let empty = make_directory(context, mfs.Directory([]), "/project")
  let #(empty, module) = add_module(context, empty, "rmdir.wasm")
  let root = make_directory(context, empty, "/project/child")
  let deny = fn(effect) {
    case effect {
      changes.DeleteFile("/project/child") -> Ok(Error("denied"))
      _ -> Ok(Ok(Nil))
    }
  }
  let assert Ok(#(Ok(output), same)) = run(context, root, module, deny)
  assert output.exit == 2
  assert same == root

  let #(check, checked) = recording()
  let assert Ok(#(Ok(output), updated)) = run(context, root, module, check)
  assert output.exit == 0
  assert checked() == [changes.DeleteFile("/project/child")]
  assert updated == empty
}

pub fn rename_checks_the_destination_and_subsequent_descriptor_write_test() {
  let context = helpers.context()
  let #(root, module) = setup(context, "rename.wasm")
  let #(check, checked) = recording()
  let assert Ok(#(Ok(_), updated)) = run(context, root, module, check)
  let operations = checked()
  // The original name does not appear in the final diff.
  assert list.contains(operations, changes.DeleteFile("/project/first.txt"))
  let dest = "/project/second.txt"
  assert list.contains(operations, changes.WriteFile(dest, <<"a">>))
  assert list.contains(operations, changes.WriteFile(dest, <<"ab">>))
  assert read(context, updated, dest) == Ok(<<"ab">>)
}

pub fn a_failed_check_is_a_failure_of_the_host_test() {
  let context = helpers.context()
  let #(root, module) = setup(context, "read.wasm")
  let assert Error("broken") =
    run(context, root, module, fn(_) { Error("broken") })
}

pub fn policy_checks_files_written_by_a_module_test() {
  let context = helpers.context()
  let #(root, _) = setup(context, "echo.wasm")
  let root = make_directory(context, root, "/skills")
  let state = state(context)
  let assert Ok(#(policy, state)) = execute.default_policy(state)
  let code = fn(directory) {
    "let result = " <> wasm_fixture.run_echo(directory, "") <> "
match result {
  Ok(output) -> { output.exit }
  Error(reason) -> { reason }
}"
  }
  let #(outcome, state, same, _output) =
    execute.run(code("/skills"), state, policy, root, fn(_) { Nil })
  // The echo command ignores the failed open. No revision is published.
  assert outcome == Ok("3")
  assert same == root

  // The whole box can be given to a module, its writes are checked the same.
  let #(outcome, _state, new_root, _output) =
    execute.run(code("/"), state, policy, root, fn(_) { Nil })
  assert outcome == Ok("3")
  assert read(context, new_root, "/out.txt") == Ok(<<"written by wasm">>)
}

pub fn policy_checks_files_read_by_a_module_test() {
  let context = helpers.context()
  let #(root, module) = setup(context, "read.wasm")
  let state = state(context)
  let assert Ok(code) = simplifile.read("policy.eyg")
  let code =
    string.replace(
      code,
      "read_file: pass,",
      "read_file: (input) -> { Mock(Error(\"secret\")) },",
    )
  let #(policy, state) =
    execute.load_policy(code, source.Host("policy.eyg"), state)
  let assert Ok(policy) = policy
  let check =
    execute.check_file(
      policy,
      state,
      source.Location(source.Inline, source.Json),
    )
  let assert Ok(#(Ok(output), _)) = run(context, root, module, check)
  // The read is denied, listing the directory is not.
  assert output.stdout == <<2, 0>>
}

pub fn older_named_policies_keep_their_original_effects_test() {
  let context = helpers.context()
  let assert Ok(code) = simplifile.read("policy.eyg")
  let old = string.replace(code, "wasi_exec: pass,", "")
  let root =
    mfs.Directory([])
    |> write(context, _, "/_box/policies/old", <<old:utf8>>)
    |> write(context, _, "/_box/policies/current", <<code:utf8>>)
  let assert Ok(stored) = storage.run(context, mfs.put(root))
  let assert Ok(box) =
    compute.create_unnamed_box(context, helpers.hub(), stored.cid)
  let assert Ok(previous) = policies.load_policy(context, box.entity_id, "old")
  let assert Ok(current) =
    policies.load_policy(context, box.entity_id, "current")
  assert dict.has_key(previous, "ReadFile")
  assert !dict.has_key(previous, wasi_exec.label)
  assert dict.has_key(current, wasi_exec.label)
}

pub fn guest_process_test() {
  let context = helpers.context()
  let #(root, _) = setup(context, "interactive.wasm")
  let state = state(context)
  let assert Ok(#(policy, state)) = execute.default_policy(state)
  let spawn =
    wasm_fixture.load(
      "interactive.wasm",
      "perform SpawnWasm({module, arguments: [], directory: \"/project\"})",
    )
  let code = "
  let check = match {
    Ok(value) -> { value }
    Error(reason) -> { !never(perform Abort(reason)) }
  }
  handle Abort((reason, _) -> { reason }, (_) -> {
    let process = check(" <> spawn <> ")
    let write = (s) -> { check(perform ProcessWrite({process, fd: 0, content: !string_to_binary(s)})) }
    let read = (_) -> { check(perform ProcessRead({process, fd: 1, until: 10, timeout: 5000, limit: 64})) }
    let _ = write(\"hello\\n\")
    let first = read({})
    let _ = write(\"there\\n\")
    let next = read({})
    let _ = write(\"\")
    let _ = check(perform ProcessStop(process))
    match perform ProcessStop(process) {
      Error(_) -> { match !string_from_binary(!binary_concat(first, next)) {
        Ok(s) -> { s }
        Error(_) -> { \"bad encoding\" }
      } }
      Ok(_) -> { \"handle reused\" }
    }
  })"
  let #(outcome, _, unchanged, _) =
    execute.run(code, state, policy, root, fn(_) { Nil })
  assert outcome == Ok("hellothere")
  assert unchanged == root
  let #(result, _, _, _) =
    execute.run(
      "match " <> spawn <> " { Ok(id) -> { id } Error(_) -> { \"\" } }",
      state,
      policy,
      root,
      fn(_) { Nil },
    )
  let assert Ok(id) = result
  assert string.length(id) == 32
  let #(stale, _, _, _) =
    execute.run(
      "perform ProcessStop(\"" <> id <> "\")",
      state,
      policy,
      root,
      fn(_) { Nil },
    )
  assert stale == Ok("Error(\"Unknown WASI process\")")
}

pub fn spawning_cannot_bypass_wasi_exec_test() {
  let assert Ok(code) = simplifile.read("policy.eyg")
  let denied =
    string.replace(
      code,
      "wasi_exec: pass",
      "wasi_exec: (_) -> { Mock(Error(\"denied\")) }",
    )
  let assert #(Ok(policy), state) =
    execute.load_policy(
      denied,
      source.Host("policy.eyg"),
      state(helpers.context()),
    )
  let #(answer, _, _, _) =
    execute.run_tool(
      "perform SpawnWasm({module: !string_to_binary(\"\"), arguments: [], directory: \"/\"})",
      state,
      policy,
      mfs.Directory([]),
      fn(_) { Nil },
      fn(_) { panic as "Denied spawn reached host" },
    )
  let assert Ok(Some(v.Tagged(
    "Error",
    v.String("WasiExec policy denied spawning this module"),
  ))) = answer
}

pub fn window_permissions_test() {
  let context = helpers.context()
  let #(root, _) = setup(context, "window.wasm")
  let assert Ok(default) = simplifile.read("policy.eyg")
  let deny = fn(policy, gate) {
    string.replace(
      policy,
      gate <> ": pass",
      gate <> ": (_) -> { Mock(Error(\"denied\")) }",
    )
  }
  let run = fn(policy, program) {
    let assert #(Ok(gates), state) =
      execute.load_policy(policy, source.Host("policy.eyg"), state(context))
    execute.run(program, state, gates, root, fn(_) { Nil }).0
  }
  let request = fn(effect) {
    wasm_fixture.load(
      "window.wasm",
      "perform "
        <> effect
        <> "({module, arguments: [\"--window\"], directory: \"/project\"})",
    )
  }
  let spawn = request("SpawnWindow")
  // Guest arguments cannot turn an ordinary SpawnWasm into a GUI process.
  let assert Ok(trap) = run(default, request("SpawnWasm"))
  assert string.contains(trap, "eyg_window")
  assert run(deny(default, "window"), spawn) == Ok("Error(\"denied\")")
  assert run(deny(default, "wasi_exec"), spawn)
    == Ok("Error(\"WasiExec policy denied spawning this module\")")
  case envoy.get("EYG_WINDOW") {
    Ok("1") -> {
      assert run(deny(default, "spawn_wasm"), spawn)
        == Ok("Error(\"SpawnWasm policy denied spawning this module\")")
      let restricted =
        default
        |> deny("browser")
        |> deny("screen_capture")
        |> deny("screen_input")
      let code = "
        let check = match {
          Ok(v) -> { v }
          Error(reason) -> { !never(perform Abort(reason)) }
        }
        handle Abort((reason, _) -> { reason }, (_) -> {
          let process = check(" <> spawn <> ")
          let ready = check(perform ProcessRead({process, fd: 1, until: 10, timeout: 12000, limit: 64}))
          let _ = check(perform ProcessStop(process))
          match !string_from_binary(ready) {
            Ok(text) -> { text }
            Error(_) -> { \"bad encoding\" }
          }
        })"
      assert run(restricted, code) == Ok("ready")
    }
    _ -> {
      assert run(default, spawn) == Ok("Error(\"Window denied\")")
    }
  }
}
