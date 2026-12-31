//// Run a WASI command against a box directory. The runner fetches UnixFS
//// blocks on demand and asks permission before each file operation. The
//// guest can handle a denial. Only a normal exit publishes approved changes.

import cloud/storage/blobs
import envoy
import eyg/interpreter/state
import eyg/interpreter/value as v
import gleam/bit_array
import gleam/bool
import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/set.{type Set}
import gleam/string
import multiformats/cid/v1
import simplifile
import touch_grass/file_system/delete_file
import touch_grass/file_system/make_directory
import touch_grass/file_system/read_directory
import touch_grass/file_system/read_file
import touch_grass/file_system/write_file
import touch_grass/policy
import touch_grass/wasi_exec
import unixfs
import unixfs/changes.{
  type FileEffect, DeleteFile, MakeDirectory, ReadDirectory, ReadFile, WriteFile,
}
import unixfs/mfs
import unixfs/wasi

/// A host failure if the native runner hangs. Guest work is bounded by fuel.
const host_timeout_ms = 60_000

/// Limit the blocks retained during policy checks, including directory metadata.
const max_staged_bytes = 67_108_864

/// Decide if the module may have a file effect.
/// `Ok(Error(reason))` denies the effect, an `Error` is a failure of the host.
pub type Check =
  fn(FileEffect) -> Result(Result(Nil, String), String)

/// Allow every file effect.
pub fn allow_all(_effect: FileEffect) -> Result(Result(Nil, String), String) {
  Ok(Ok(Nil))
}

/// Decide a file effect of a module with the policy's action for the effect EYG code would perform.
/// `action` gives that action for a label and input; a failed gate is an `Error`.
/// A module cannot be given a mocked answer or a changed input, so both deny the effect.
pub fn decide(
  effect: FileEffect,
  action: fn(String, state.Value(m)) -> Result(policy.Action(m, e), String),
) -> Result(Result(Nil, String), String) {
  let #(label, path, input) = request(effect)
  use action <- result.try(action(label, input))
  let denied = label <> " " <> path <> " is denied by policy"
  case action {
    policy.Perform(_, passed) if passed == input -> Ok(Ok(Nil))
    policy.Perform(_, _) -> Ok(Error(denied))
    policy.Resume(v.Tagged("Error", v.String(reason))) -> Ok(Error(reason))
    policy.Resume(_) -> Ok(Error(denied))
    policy.Unavailable -> Ok(Error(label <> " is not available"))
    policy.Failed(_) -> Error(label <> " policy failed")
  }
}

/// The label, path and input of the effect EYG code would perform to do the same as a module.
fn request(effect: FileEffect) -> #(String, String, state.Value(m)) {
  case effect {
    ReadFile(path:, size:) -> #(
      read_file.label,
      path,
      v.Record(
        dict.from_list([
          #("path", v.String(path)),
          #("offset", v.Integer(0)),
          #("limit", v.Integer(size)),
        ]),
      ),
    )
    WriteFile(path:, contents:) -> #(
      write_file.label,
      path,
      v.Record(
        dict.from_list([
          #("path", v.String(path)),
          #("contents", v.Binary(contents)),
        ]),
      ),
    )
    ReadDirectory(path) -> #(read_directory.label, path, v.String(path))
    DeleteFile(path) -> #(delete_file.label, path, v.String(path))
    MakeDirectory(path) -> #(make_directory.label, path, v.String(path))
  }
}

type Prepared {
  Prepared(path: List(mfs.Segment), directory: v1.Cid)
}

type Pending =
  dict.Dict(v1.Cid, mfs.Entry)

// Keep evidence of approved mutations without retaining every intermediate
// version of a file. The final tree must match the paths and bytes checked.
type Approval {
  Written(String, v1.Cid)
  CreatedDirectory(String)
  Deleted(String)
}

fn approval(effect: FileEffect) -> Option(Approval) {
  case effect {
    WriteFile(path, contents) ->
      Some(Written(path, mfs.identify(mfs.File(contents)).cid))
    MakeDirectory(path) -> Some(CreatedDirectory(path))
    DeleteFile(path) -> Some(Deleted(path))
    ReadFile(..) | ReadDirectory(_) -> None
  }
}

/// A host failure stops evaluation. Guest errors resume the program without
/// publishing any changes to its original root.
fn attempt(outcome, original, next) {
  use value <- result.try(outcome)
  case value {
    Error(reason) -> Ok(#(Error(reason), original))
    Ok(value) -> next(value)
  }
}

/// Run a module against a box file system, returning the answer for the code and the new root.
/// An `Error` is a failure of the host, such as the blob store, and is not an answer.
pub fn run(
  store: blobs.Store,
  root: mfs.Entry,
  input: wasi_exec.Input,
  limits: wasi_exec.Limits,
  check: Check,
) -> Result(#(Result(wasi_exec.Output, String), mfs.Entry), String) {
  use prepared <- attempt(blobs.run(store, prepare(root, input)), root)
  use #(output, directory, pending, approved) <- attempt(
    execute(store, prepared, input, limits, check),
    root,
  )
  use <- bool.guard(prepared.directory == directory, Ok(#(Ok(output), root)))
  let diff =
    changes.between(
      mfs.path_to_string(prepared.path),
      prepared.directory,
      directory,
    )
  use effects <- result.try(staged_changes(store, pending, diff))
  let verified =
    list.all(effects, fn(effect) {
      case approval(effect) {
        Some(key) -> set.contains(approved, key)
        None -> False
      }
    })
  use <- bool.guard(
    !verified,
    Error("eyg-wasi-run returned an unapproved file change"),
  )
  use _ <- result.try(blobs.run(store, mfs.each(dict.values(pending), mfs.put)))
  use updated <- attempt(
    blobs.run(store, commit(root, prepared.path, directory)),
    root,
  )
  Ok(#(Ok(output), updated))
}

// Read the new tree from the runner's staged blocks, falling back to the
// original blob store for unchanged content and the previous tree.
fn staged_changes(store, pending, effect) {
  case effect {
    mfs.Done(edits) -> Ok(edits)
    mfs.Put(..) -> Error("unexpected write while checking WASI changes")
    mfs.Get(cid, resume) -> {
      use entry <- result.try(case dict.get(pending, cid) {
        Ok(entry) -> Ok(entry)
        Error(Nil) -> blobs.run(store, mfs.get(cid))
      })
      staged_changes(store, pending, resume(entry))
    }
  }
}

/// Check the input and find the directory the module will see as `/`.
fn prepare(
  root: mfs.Entry,
  input: wasi_exec.Input,
) -> mfs.Effect(Result(Prepared, String)) {
  use Nil <- mfs.try(wasi_exec.check_module(input.module))
  use path <- mfs.try(
    mfs.resolve_path([], input.directory)
    |> result.replace_error("invalid directory: " <> input.directory),
  )
  // Arguments are C strings inside the module.
  use <- bool.guard(
    list.any(input.arguments, string.contains(_, "\u{0}")),
    mfs.Done(Error("arguments cannot contain NUL")),
  )
  use entry <- mfs.then(mfs.read_entry(root, path))
  case entry {
    Ok(mfs.Directory(_) as directory) -> {
      // A terminal's latest root may still be in memory.
      use stored <- mfs.Put(directory)
      mfs.Done(Ok(Prepared(path:, directory: stored.cid)))
    }
    _ -> mfs.Done(Error(input.directory <> " is not a directory"))
  }
}

/// Replace the directory at path with a stored directory.
fn commit(
  root: mfs.Entry,
  path: List(mfs.Segment),
  directory: v1.Cid,
) -> mfs.Effect(Result(mfs.Entry, String)) {
  use entry <- mfs.Get(directory)
  use links <- mfs.try(case entry {
    mfs.Directory(links) -> Ok(links)
    mfs.File(_) -> Error("eyg-wasi-run left a file, not a directory")
  })
  use root <- mfs.then(mfs.replace_directory(root, path, links))
  mfs.Done(result.map_error(root, simplifile.describe_error))
}

// --- The runner ---

type Port

type Message {
  Data(BitArray)
  Stopping(status: Int)
  TimedOut
}

@external(erlang, "cloud_wasm_ffi", "with_port")
fn with_port(
  executable: String,
  arguments: List(String),
  timeout: Int,
  run: fn(Port) -> Result(a, String),
) -> Result(a, String)

@external(erlang, "cloud_wasm_ffi", "send")
fn send(port: Port, data: BitArray) -> Nil

@external(erlang, "cloud_wasm_ffi", "receive_message")
fn receive(port: Port) -> Message

@external(erlang, "cloud_wasm_ffi", "find_executable")
fn find_executable(name: String) -> Result(String, Nil)

fn runner() -> Result(String, String) {
  case envoy.get("EYG_WASI_RUN") {
    Ok(path) -> Ok(path)
    Error(Nil) ->
      find_executable("eyg-wasi-run")
      |> result.replace_error("eyg-wasi-run is not installed on this host")
  }
}

fn execute(
  store: blobs.Store,
  prepared: Prepared,
  input: wasi_exec.Input,
  limits: wasi_exec.Limits,
  check: Check,
) {
  use runner <- result.try(runner())
  let args = wasi_exec.arguments(prepared.directory, limits, input.arguments)
  use port <- with_port(runner, args, host_timeout_ms)
  send(port, <<"I", input.stdin:bits>>)
  send(port, <<"M", input.module:bits>>)
  let session =
    Session(
      known: set.from_list([prepared.directory]),
      pending: dict.new(),
      approved: set.new(),
      staged_bytes: 0,
      directory: None,
      stdout: <<>>,
      stderr: <<>>,
    )
  serve(port, store, prepared, check, session)
}

type Session {
  Session(
    // Only blocks reachable under the mounted directory.
    known: Set(v1.Cid),
    pending: Pending,
    approved: Set(Approval),
    staged_bytes: Int,
    directory: Option(v1.Cid),
    stdout: BitArray,
    stderr: BitArray,
  )
}

fn serve(
  port: Port,
  store: blobs.Store,
  prepared: Prepared,
  check: Check,
  session: Session,
) {
  let serve = fn(session) { serve(port, store, prepared, check, session) }
  use packet <- result.try(case receive(port) {
    TimedOut -> Error("eyg-wasi-run timed out")
    Stopping(status) ->
      Error("eyg-wasi-run stopped with status " <> int.to_string(status))
    Data(packet) -> Ok(packet)
  })
  use message <- result.try(wasi.decode(packet, prepared.path))
  case message {
    wasi.Get(_) | wasi.Check(_) -> {
      use #(reply, known, grant) <- result.try(access_block(
        store,
        check,
        session.known,
        message,
      ))
      send(port, reply)
      let approved = case grant {
        Some(key) -> set.insert(session.approved, key)
        None -> session.approved
      }
      serve(Session(..session, known:, approved:))
    }
    wasi.Put(entry) -> {
      let staged_bytes = session.staged_bytes + bit_array.byte_size(packet)
      use <- bool.guard(
        staged_bytes > max_staged_bytes,
        Error("WASI writes too large"),
      )
      let pending = dict.insert(session.pending, mfs.identify(entry).cid, entry)
      serve(Session(..session, pending:, staged_bytes:))
    }
    wasi.Directory(cid) -> {
      // The new root can reuse a directory already fetched from the mount,
      // for example after removing its only empty subdirectory.
      let available =
        set.contains(session.known, cid) || dict.has_key(session.pending, cid)
      use <- bool.guard(
        cid.content_type != unixfs.dag_pb_code || !available,
        Error("eyg-wasi-run left an unknown directory"),
      )
      serve(Session(..session, directory: Some(cid)))
    }
    wasi.Stdout(stdout) -> serve(Session(..session, stdout:))
    wasi.Stderr(stderr) -> serve(Session(..session, stderr:))
    wasi.Exit(_) | wasi.Stopped(_) -> {
      use <- bool.guard(
        receive(port) != Stopping(0),
        Error("eyg-wasi-run did not exit cleanly"),
      )
      case message, session.directory {
        wasi.Exit(exit), Some(directory) -> {
          let output = wasi_exec.Output(exit, session.stdout, session.stderr)
          Ok(Ok(#(output, directory, session.pending, session.approved)))
        }
        wasi.Stopped(reason), None -> Ok(Error(reason))
        _, _ -> Error("eyg-wasi-run sent an invalid outcome")
      }
    }
  }
}

// Share the same reachable-block and file checks for foreground and live
// commands. A spawned guest works on a snapshot. Only WasiExec publishes writes.
fn access_block(store, check, known, message) {
  case message {
    wasi.Get(cid) -> {
      use <- bool.guard(
        !set.contains(known, cid),
        Error("block outside WASI mount"),
      )
      use entry <- result.try(blobs.run(store, mfs.get(cid)))
      use <- bool.guard(
        mfs.identify(entry).cid != cid,
        Error("block " <> v1.to_string(cid) <> " does not match its hash"),
      )
      let known = case entry {
        mfs.Directory(links) ->
          list.fold(links, known, fn(known, link) {
            set.insert(known, link.cid)
          })
        mfs.File(_) -> known
      }
      Ok(#(<<"B", mfs.encode(entry):bits>>, known, None))
    }
    wasi.Check(effect) -> {
      use decision <- result.try(check(effect))
      case decision {
        Ok(Nil) -> Ok(#(<<"A">>, known, approval(effect)))
        Error(_) -> Ok(#(<<"X">>, known, None))
      }
    }
    _ -> Error("Unexpected WASI file request")
  }
}

pub opaque type Access {
  Access(respond: fn(BitArray) -> Result(#(BitArray, Access), String))
}

fn access(store, path, check, known) {
  Access(fn(packet) {
    use message <- result.try(wasi.decode(packet, path))
    use #(reply, known, _) <- result.try(access_block(
      store,
      check,
      known,
      message,
    ))
    Ok(#(reply, access(store, path, check, known)))
  })
}

pub fn interactive(store, root, input: wasi_exec.Input, check) {
  use prepared <- result.try(blobs.run(store, prepare(root, input)))
  use prepared <- result.try(prepared)
  use executable <- result.try(runner())
  let args =
    wasi_exec.arguments(
      prepared.directory,
      wasi_exec.default_limits,
      input.arguments,
    )
  let known = set.from_list([prepared.directory])
  let Access(respond) = access(store, prepared.path, check, known)
  Ok(#(executable, args, respond))
}
