import cloud/compute/effects
import cloud/storage
import cloud/storage/data/terminals
import cloud/wasm
import eyg/interpreter/break
import eyg/interpreter/evaluation
import eyg/interpreter/simple_debug
import eyg/interpreter/state
import eyg/interpreter/value as v
import gleam/crypto
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import simplifile
import touch_grass/cryptography/create_key
import touch_grass/cryptography/hash
import touch_grass/cryptography/sign
import touch_grass/decode_json
import touch_grass/env
import touch_grass/exec
import touch_grass/eyg_parse
import touch_grass/file_system/append_file
import touch_grass/file_system/read_directory
import touch_grass/file_system/read_file
import touch_grass/file_system/write_file
import touch_grass/flip
import touch_grass/harness/computer
import touch_grass/now
import touch_grass/policy
import touch_grass/random
import touch_grass/source
import touch_grass/standard_error
import touch_grass/standard_in
import touch_grass/standard_out
import touch_grass/wasi_exec
import unixfs
import unixfs/mfs

pub type Effect {
  Resume(value: state.Value(source.Location))
  Mutate(fn(mfs.Entry) -> mfs.Effect(Result(mfs.Entry, simplifile.FileError)))
  FileSystem(
    fn(mfs.Entry) ->
      mfs.Effect(Result(state.Value(source.Location), simplifile.FileError)),
  )
  Wait(terminals.Action)
  // Read the organisation's secret, see `secret`.
  Secret(name: String)
  // Run a WebAssembly module against the box file system, see `cloud/wasm`.
  WasiExec(wasi_exec.Input)
  SpawnWasm(wasi_exec.Input, window: Bool)
  Unimplemented
}

/// Apply a policy before preparing a terminal effect. Read-only roots name
/// entries at the top of the box filesystem.
pub fn prepare_effect(
  policy: policy.Policy(effects.Effect, source.Location),
  label: String,
  input: state.Value(source.Location),
  location: source.Location,
  dispatch: fn(state.Value(source.Location)) ->
    Result(Effect, state.Reason(source.Location)),
) -> Result(Effect, state.Reason(source.Location)) {
  case policy.decide_host(policy, label, input, location, "/") {
    evaluation.Done(policy.Perform(_, input)) -> {
      use action <- result.map(dispatch(input))
      case action {
        SpawnWasm(guest, window) ->
          approved_spawn(policy, guest, window, location)
        _ -> action
      }
    }
    evaluation.Done(policy.Resume(value)) -> Ok(Resume(value))
    evaluation.Done(policy.Unavailable) ->
      Error(break.UnhandledEffect(label, input))
    evaluation.Done(policy.Failed(#(reason, _, _, _)))
    | evaluation.Conclude(#(reason, _, _, _), _) -> Error(reason)
  }
}

pub fn approved_spawn(gates, guest, window, location) {
  case effects.authorize_spawn(gates, guest, window, location) {
    Ok(Nil) -> SpawnWasm(guest, window)
    Error(reason) -> Resume(v.error(v.String(reason)))
  }
}

/// Check a file effect of a WebAssembly module with the gate EYG code performing it would pass.
/// Gates that perform effects fail, as they do in `prepare_effect`.
pub fn check_file(
  policy: policy.Policy(effects.Effect, source.Location),
  location: source.Location,
) -> wasm.Check {
  wasm.decide(_, fn(label, input) {
    case policy.decide(policy, label, input, location) {
      evaluation.Done(policy.Failed(#(reason, _, _, _)))
      | evaluation.Conclude(#(reason, _, _, _), _) ->
        Error(simple_debug.describe(reason))
      evaluation.Done(action) -> Ok(action)
    }
  })
}

// TODO add in history inline effects
pub fn perform(effect: effects.Effect, from) {
  case effect {
    // Handled by resources.dispatch.
    effects.Browser(_)
    | effects.Screen(_)
    | effects.Process(_)
    | effects.SpawnWasm(..) -> Unimplemented
    effects.WasiExec(input) ->
      case resolve_from(from, input.directory) {
        Ok(path) ->
          WasiExec(
            wasi_exec.Input(..input, directory: mfs.path_to_string(path)),
          )
        Error(_) -> Resume(wasi_exec.encode(Error("invalid directory")))
      }
    effects.Computer(effect) -> perform_computer(effect, from)
  }
}

fn perform_computer(effect: computer.Effect, from) {
  case effect {
    computer.AppendFile(input) -> append_file(input, from)
    computer.CreateKey(_) ->
      Resume(create_key.encode(Error("key creation unavailable")))
    computer.Cwd -> cwd()
    computer.DecodeJson(bytes) -> decode_json(bytes)
    computer.DeleteFile(path:) -> delete_file(path, from)
    computer.Env(name:) -> Secret(name)
    // Only the CLI can run programs.
    computer.Exec(_) -> Resume(exec.encode(Error("Exec is unavailable")))
    // Should this terminal have an exit code?
    computer.Exit(status: _) -> Unimplemented
    computer.EygParse(source:) -> eyg_parse(source)
    computer.Fetch(request) -> Wait(terminals.Fetch(request))
    computer.Flip -> flip()
    computer.Hash(input) -> hash(input)
    computer.MakeDirectory(path:) -> make_directory(path, from)
    computer.Now -> now()
    computer.Random(input) -> random(input)
    computer.ReadDirectory(path:) -> read_directory(path, from)
    computer.ReadFile(input) -> read_file(input, from)
    computer.Sign(_) -> Resume(sign.encode(Error("sign is unavaliable")))
    computer.Sleep(milliseconds) ->
      Wait(terminals.Sleep(int.max(0, milliseconds)))
    // Note the standard error and out are ignored
    // A separate log effect might be added or they might be made available in the UI in the future.
    computer.StandardError(_) -> Resume(standard_error.encode(Nil))
    computer.StandardIn ->
      Resume(standard_in.encode(Error("standard in is unavailable")))
    computer.StandardOut(_) -> Resume(standard_out.encode(Nil))
    computer.WriteFile(input) -> write_file(input, from)
  }
}

fn cwd() {
  Resume(v.ok(v.String("/")))
}

fn decode_json(bytes) {
  Resume(decode_json.sync(bytes))
}

fn eyg_parse(source) {
  Resume(eyg_parse.encode(source.parse(source, source.Inline)))
}

fn flip() {
  Resume(flip.encode(flip.sync()))
}

fn hash(input) {
  let hash.Input(algorithm: hash.Sha256, bytes:) = input
  Resume(hash.encode(crypto.hash(crypto.Sha256, bytes)))
}

/// The value of the organisation's secret for the Env effect.
/// 
/// A secret that cannot be opened is an error.
/// The Env effect returns none, a new Secret effect might have better diagnostics
pub fn secret(
  name: String,
  context: storage.Context,
) -> Result(state.Value(source.Location), String) {
  case storage.secrets(context) {
    Ok(secrets) ->
      case list.key_find(secrets, name) {
        Ok(Ok(value)) -> Ok(env.encode(Some(value)))
        Ok(Error(Nil)) ->
          Error("the secret " <> name <> " cannot be opened, set it again")
        Error(Nil) -> Ok(env.encode(None))
      }
    Error(reason) -> Error(string.inspect(reason))
  }
}

fn now() {
  Resume(now.encode(now.sync()))
}

fn random(max) {
  Resume(random.encode(random.sync(max)))
}

/// All the file operations are read or mutate, that may be an abstraction to simplify all these file operations
fn append_file(input, from) {
  let append_file.Input(path:, contents:) = input

  Mutate(fn(root) {
    use path <- mfs.try(resolve_from(from, path))
    mfs.append(root, path, contents)
  })
}

fn delete_file(path: String, from: source.Origin) -> Effect {
  Mutate(fn(root) {
    {
      use path <- mfs.try(resolve_from(from, path))
      mfs.delete(root, path)
    }
  })
}

fn make_directory(path: String, from: source.Origin) -> Effect {
  Mutate(fn(root) {
    {
      use path <- mfs.try(resolve_from(from, path))
      mfs.make_directory_all(root, path)
    }
  })
}

fn read_directory(path: String, from: source.Origin) -> Effect {
  FileSystem(fn(root) {
    use path <- mfs.try(resolve_from(from, path))
    use dir <- mfs.then(mfs.read_directory(root, path))
    use dir <- mfs.try(dir)
    mfs.Done(Ok(encode_directory(dir)))
  })
}

/// Encode UnixFS links as a ReadDirectory result sorted by entry name.
pub fn encode_directory(links: List(unixfs.Link)) {
  links
  |> list.map(fn(link) {
    let metadata = case link.cid.content_type == unixfs.raw_code {
      True -> read_directory.File(link.size)
      False -> read_directory.Directory
    }
    #(unixfs.segment_to_string(link.name), metadata)
  })
  |> list.sort(fn(a, b) { string.compare(a.0, b.0) })
  |> read_directory.encode_value
}

fn read_file(input: read_file.Input, from: source.Origin) -> Effect {
  let read_file.Input(path:, offset:, limit:) = input
  FileSystem(fn(root) {
    use path <- mfs.try(resolve_from(from, path))
    use result <- mfs.then(mfs.read_range(root, path, offset, limit))
    use bytes <- mfs.try(result)
    mfs.Done(Ok(v.Binary(bytes)))
  })
}

/// All file operations take an mfs.Entry, not Option.
/// The caller is expected to check if any changes occurs,
/// therefore returning an empty directory for a box which has never had a file operation won't write file system events.
fn write_file(input, from) {
  let write_file.Input(path:, contents:) = input
  Mutate(fn(root) {
    use path <- mfs.try(resolve_from(from, path))
    mfs.write(root, path, contents)
  })
}

// Inline code starts at the box root; imported code starts at its directory.
pub fn resolve_from(
  origin: source.Origin,
  path: String,
) -> Result(List(unixfs.Segment), simplifile.FileError) {
  use base <- result.try(case origin, path {
    _, "/" <> _ | source.Inline, _ -> Ok([])
    source.Host(file), _ ->
      mfs.path(file)
      |> result.map(mfs.parent)
      |> result.replace_error(simplifile.Einval)
    // Published code has no directory for relative paths.
    source.Content(_), _ | source.Release(..), _ -> Error(simplifile.Einval)
  })
  mfs.resolve_path(base, path) |> result.replace_error(simplifile.Einval)
}
