import cloud/storage
import cloud/storage/data/terminals
import eyg/interpreter/state
import eyg/interpreter/value as v
import gleam/crypto
import gleam/list
import gleam/option.{None}
import gleam/result
import gleam/string
import simplifile
import touch_grass/cryptography/create_key
import touch_grass/cryptography/hash
import touch_grass/cryptography/sign
import touch_grass/decode_json
import touch_grass/env
import touch_grass/eyg_parse
import touch_grass/file_system/append_file
import touch_grass/file_system/delete_file
import touch_grass/file_system/read_directory
import touch_grass/file_system/read_file
import touch_grass/file_system/write_file
import touch_grass/flip
import touch_grass/harness/computer
import touch_grass/now
import touch_grass/random
import touch_grass/source
import touch_grass/standard_error
import touch_grass/standard_in
import touch_grass/standard_out
import unixfs
import unixfs/mfs

pub type Effect {
  Resume(value: state.Value(source.Location))
  ResumeWithRoot(value: state.Value(source.Location), root: mfs.Entry)
  Wait(terminals.Action)
  Unimplemented
}

// TODO add in history inline effects
pub fn perform(effect: computer.Effect, from, root, context) {
  case effect {
    computer.AppendFile(input) -> append_file(input, from, root, context)
    computer.CreateKey(_) ->
      Resume(create_key.encode(Error("key creation unavailable")))
    computer.Cwd -> cwd()
    computer.DecodeJson(bytes) -> decode_json(bytes)
    computer.DeleteFile(path:) -> delete_file(path, from, root, context)
    computer.Env(name: _) -> Resume(env.encode(None))
    // Should this terminal have an exit code?
    computer.Exit(status: _) -> Unimplemented
    computer.EygParse(source:) -> eyg_parse(source)
    computer.Fetch(request) -> Wait(terminals.Fetch(request))
    computer.Flip -> flip()
    computer.Hash(input) -> hash(input)
    computer.MakeDirectory(path:) -> make_directory(path, from, root, context)
    computer.Now -> now()
    computer.Random(input) -> random(input)
    computer.ReadDirectory(path:) -> read_directory(path, from, root, context)
    computer.ReadFile(input) -> read_file(input, from, root, context)
    computer.Sign(_) -> Resume(sign.encode(Error("sign is unavaliable")))
    computer.Sleep(milliseconds) -> Wait(terminals.Sleep(milliseconds))
    // Note the standard error and out are ignored
    // A separate log effect might be added or they might be made available in the UI in the future.
    computer.StandardError(_) -> Resume(standard_error.encode(Nil))
    computer.StandardIn ->
      Resume(standard_in.encode(Error("standard in is unavailable")))
    computer.StandardOut(_) -> Resume(standard_out.encode(Nil))
    computer.WriteFile(input) -> write_file(input, from, root, context)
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

fn now() {
  Resume(now.encode(now.sync()))
}

fn random(max) {
  Resume(random.encode(random.sync(max)))
}

/// All the file operations are read or mutate, that may be an abstraction to simplify all these file operations
fn append_file(
  input: append_file.Input,
  from: source.Origin,
  root: mfs.Entry,
  context: storage.Context,
) -> Effect {
  let append_file.Input(path:, contents:) = input
  let append = {
    use path <- mfs.try(resolve_from(from, path))
    mfs.append(root, path, contents)
  }
  case storage.run(context, append) {
    Ok(Ok(root)) -> ResumeWithRoot(append_file.encode(Ok(Nil)), root)
    // In error resume without root as no change to root.
    // A single resume with root is probably simpler
    Ok(Error(reason)) ->
      Resume(append_file.encode(Error(simplifile.describe_error(reason))))
    Error(_) -> panic as "blob store failing"
  }
}

fn delete_file(
  path: String,
  from: source.Origin,
  root: mfs.Entry,
  context: storage.Context,
) -> Effect {
  let append = {
    use path <- mfs.try(resolve_from(from, path))
    mfs.delete(root, path)
  }
  case storage.run(context, append) {
    Ok(Ok(root)) -> ResumeWithRoot(delete_file.encode(Ok(Nil)), root)
    // In error resume without root as no change to root.
    // A single resume with root is probably simpler
    Ok(Error(reason)) ->
      Resume(delete_file.encode(Error(simplifile.describe_error(reason))))
    Error(_) -> panic as "blob store failing"
  }
}

fn make_directory(
  path: String,
  from: source.Origin,
  root: mfs.Entry,
  context: storage.Context,
) -> Effect {
  let append = {
    use path <- mfs.try(resolve_from(from, path))
    mfs.make_directory_all(root, path)
  }
  case storage.run(context, append) {
    Ok(Ok(root)) -> ResumeWithRoot(delete_file.encode(Ok(Nil)), root)
    // In error resume without root as no change to root.
    // A single resume with root is probably simpler
    Ok(Error(reason)) ->
      Resume(delete_file.encode(Error(simplifile.describe_error(reason))))
    Error(_) -> panic as "blob store failing"
  }
}

fn read_directory(
  path: String,
  from: source.Origin,
  root: mfs.Entry,
  context: storage.Context,
) -> Effect {
  let read = {
    use path <- mfs.try(resolve_from(from, path))
    mfs.read_directory(root, path)
  }
  case storage.run(context, read) {
    Ok(outcome) -> {
      let outcome = result.map_error(outcome, simplifile.describe_error)
      Resume(encode_directory(outcome))
    }
    Error(_) -> panic as "blob store failing"
  }
}

/// Encode UnixFS links as a ReadDirectory result sorted by entry name.
pub fn encode_directory(outcome: Result(List(unixfs.Link), String)) {
  outcome
  |> result.map(fn(links) {
    links
    |> list.map(fn(link) {
      let metadata = case link.cid.content_type == unixfs.raw_code {
        True -> read_directory.File(link.size)
        False -> read_directory.Directory
      }
      #(unixfs.segment_to_string(link.name), metadata)
    })
    |> list.sort(fn(a, b) { string.compare(a.0, b.0) })
  })
  |> read_directory.encode
}

fn read_file(
  input: read_file.Input,
  from: source.Origin,
  root: mfs.Entry,
  context: storage.Context,
) -> Effect {
  let read_file.Input(path:, offset:, limit:) = input
  let read = {
    use path <- mfs.try(resolve_from(from, path))
    mfs.read_range(root, path, offset, limit)
  }
  case storage.run(context, read) {
    Ok(Ok(bytes)) -> ResumeWithRoot(read_file.encode(Ok(bytes)), root)
    // In error resume without root as no change to root.
    // A single resume with root is probably simpler
    Ok(Error(reason)) ->
      Resume(read_file.encode(Error(simplifile.describe_error(reason))))
    Error(_) -> panic as "blob store failing"
  }
}

/// All file operations take an mfs.Entry, not Option.
/// The caller is expected to check if any changes occurs,
/// therefore returning an empty directory for a box which has never had a file operation won't write file system events.
fn write_file(input, from, root: mfs.Entry, context: storage.Context) {
  let write_file.Input(path:, contents:) = input
  let write = {
    use path <- mfs.try(resolve_from(from, path))
    mfs.write(root, path, contents)
  }
  case storage.run(context, write) {
    Ok(Ok(root)) -> ResumeWithRoot(write_file.encode(Ok(Nil)), root)
    // In error resume without root as no change to root.
    // A single resume with root is probably simpler
    Ok(Error(reason)) ->
      Resume(write_file.encode(Error(simplifile.describe_error(reason))))
    Error(_) -> panic as "blob store failing"
  }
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
