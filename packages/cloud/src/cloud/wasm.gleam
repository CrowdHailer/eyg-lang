//// Run WebAssembly (WASI) commands against a directory in a box.
////
//// Modules are referenced by the CID of their bytes, a raw block in the organisation's blob store.
//// Any file written to a box is therefore usable as a module, by the hash of its contents.
////
//// A run is a function of its inputs: the module, arguments, stdin, the directory and the limits.
//// So, like reading a file, its answer is known from the code and the file system,
//// and code that runs a module can be replayed by running it again.
////
//// The runner, `eyg-wasi-run`, implements WASI over the box's own blocks.
//// It asks for each block by CID as the module reads it, so only what is used is fetched,
//// and sends the blocks of everything the module changed with the CID of the directory it left.
//// Nothing is copied to the host's file system and the module cannot observe the host:
//// clocks read zero, randomness is seeded, inode numbers come from the order files are seen,
//// and directories list in name order. Work is bounded by fuel rather than time.
////
//// Files the module reads and writes have the same checks as files read and written by EYG code.
//// Each file read or directory listed is checked as it happens, a denial is an error for the module.
//// Changes are checked when the module exits as the writes, deletes and new directories
//// that would turn the original directory into the one left behind, a denial discards them all.
////
//// The host must have `eyg-wasi-run` on the PATH, or set `EYG_WASI_RUN` to its path.

import cloud/storage/blobs
import envoy
import gleam/bit_array
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/set.{type Set}
import gleam/string
import multiformats/cid/v1
import simplifile
import touch_grass/file_system as filesystem_request
import touch_grass/run_wasm
import unixfs
import unixfs/mfs

/// Bounds on a run, part of its inputs because they change where it stops.
pub type Limits {
  Limits(fuel: Int, max_memory: Int, max_output: Int, max_write: Int)
}

/// Enough fuel to compile a small Gleam project thousands of times over.
pub const default_limits =
  Limits(
    fuel: 10_000_000_000,
    max_memory: 1_073_741_824,
    max_output: 10_485_760,
    max_write: 1_073_741_824,
  )

/// Time the host waits for the runner, a failure of the host not an answer to the code.
const host_timeout_ms = 600_000

/// A file effect of a module, with an absolute path in the box.
/// Each is checked as the effect EYG code would perform to do the same.
pub type FileEffect {
  /// A read of the whole file, `ReadFile` with offset 0 and the file's size as the limit.
  ReadFile(path: String, size: Int)
  ReadDirectory(path: String)
  WriteFile(path: String, contents: BitArray)
  DeleteFile(path: String)
  MakeDirectory(path: String)
}

/// Decide if the module may have a file effect.
/// `Ok(Error(reason))` denies the effect, an `Error` is a failure of the host.
pub type Check =
  fn(FileEffect) -> Result(Result(Nil, String), String)

/// Allow every file effect.
pub fn allow_all(_effect: FileEffect) -> Result(Result(Nil, String), String) {
  Ok(Ok(Nil))
}

pub type Prepared {
  Prepared(module: v1.Cid, path: List(String), directory: v1.Cid)
}

/// What a run came to. Exiting is an answer for the code, with the directory it left.
/// Running out of fuel, trapping or invalid module bytes are also answers, the changes are discarded.
pub type Ran {
  Exited(output: run_wasm.Output, directory: v1.Cid)
  Stopped(reason: String)
}

/// Run a module against a box file system, returning the answer for the code and the new root.
/// An `Error` is a failure of the host, such as the blob store, and is not an answer.
pub fn run(
  store: blobs.Store,
  root: v1.Cid,
  input: run_wasm.Input,
  limits: Limits,
  check: Check,
) -> Result(#(Result(run_wasm.Output, String), v1.Cid), String) {
  use prepared <- result.try(blobs.run(store, prepare(root, input)))
  case prepared {
    Error(reason) -> Ok(#(Error(reason), root))
    Ok(prepared) -> {
      use ran <- result.try(execute(store, prepared, input, limits, check))
      case ran {
        Stopped(reason) -> Ok(#(Error(reason), root))
        Exited(output, directory) -> {
          use effects <- result.try(blobs.run(
            store,
            changes(prepared, directory),
          ))
          use checked <- result.try(check_all(effects, check))
          case checked {
            Error(reason) -> Ok(#(Error(reason), root))
            Ok(Nil) -> {
              use committed <- result.try(blobs.run(
                store,
                commit(root, prepared.path, directory),
              ))
              case committed {
                Ok(root) -> Ok(#(Ok(output), root))
                Error(reason) -> Ok(#(Error(reason), root))
              }
            }
          }
        }
      }
    }
  }
}

fn check_all(effects, check: Check) {
  case effects {
    [] -> Ok(Ok(Nil))
    [effect, ..rest] ->
      case check(effect) {
        Ok(Ok(Nil)) -> check_all(rest, check)
        other -> other
      }
  }
}

/// The file effects that would turn the directory the module was given into the one it left,
/// in the order EYG code would perform them, with absolute paths in the box.
/// Subtrees with the same CID are unchanged and are not read.
pub fn changes(
  prepared: Prepared,
  directory: v1.Cid,
) -> mfs.Effect(List(FileEffect)) {
  let path = box_path(prepared.path)
  use effects <- mfs.then(
    change(path, Some(prepared.directory), Some(directory), []),
  )
  mfs.Done(list.reverse(effects))
}

fn change(
  path: String,
  old: Option(v1.Cid),
  new: Option(v1.Cid),
  effects: List(FileEffect),
) -> mfs.Effect(List(FileEffect)) {
  case old, new {
    Some(old), Some(new) if old == new -> mfs.Done(effects)
    None, None -> mfs.Done(effects)
    Some(_), None -> mfs.Done([DeleteFile(path), ..effects])
    _, Some(new) -> {
      let #(old_directory, old_file) = case old {
        Some(old) if old.content_type == unixfs.dag_pb_code -> #(
          Some(old),
          False,
        )
        Some(_) -> #(None, True)
        None -> #(None, False)
      }
      use entry <- mfs.Get(new)
      // Replacing a file with a directory, or the reverse, deletes it first.
      case entry, old_directory {
        mfs.File(contents), Some(_) ->
          mfs.Done([write(path, contents), DeleteFile(path), ..effects])
        mfs.File(contents), None -> mfs.Done([write(path, contents), ..effects])
        mfs.Directory(links), Some(old) -> {
          use old <- mfs.Get(old)
          let old = case old {
            mfs.Directory(links) -> links
            mfs.File(_) -> []
          }
          children(path, old, links, effects)
        }
        mfs.Directory(links), None -> {
          let effects = case old_file {
            True -> [DeleteFile(path), ..effects]
            False -> effects
          }
          children(path, [], links, [MakeDirectory(path), ..effects])
        }
      }
    }
  }
}

fn write(path, contents) {
  WriteFile(path:, contents:)
}

fn children(path, old: List(unixfs.Link), new: List(unixfs.Link), effects) {
  let names =
    list.append(old, new)
    |> list.map(fn(link) { link.name })
    |> list.unique
    |> list.sort(string.compare)
  let find = fn(links, name) {
    list.find(links, fn(link: unixfs.Link) { link.name == name })
    |> result.map(fn(link) { link.cid })
    |> option.from_result
  }
  list.fold(names, mfs.Done(effects), fn(effects, name) {
    use effects <- mfs.then(effects)
    change(join(path, name), find(old, name), find(new, name), effects)
  })
}

fn join(path, name) {
  case path {
    "/" -> "/" <> name
    _ -> path <> "/" <> name
  }
}

fn box_path(parts: List(String)) {
  "/" <> string.join(parts, "/")
}

/// A read the runner asks to check, with a path relative to the directory the module was given.
fn access(prepared: Prepared, request: BitArray) {
  let path = fn(path) {
    bit_array.to_string(path)
    |> result.map(fn(path) {
      box_path(list.append(
        prepared.path,
        string.split(path, "/") |> list.filter(fn(p) { p != "" }),
      ))
    })
    |> result.replace_error("eyg-wasi-run sent an invalid path")
  }
  case request {
    <<"r", size:64, file:bits>> -> {
      use path <- result.map(path(file))
      ReadFile(path:, size:)
    }
    <<"d", directory:bits>> -> result.map(path(directory), ReadDirectory)
    _ -> Error("eyg-wasi-run sent an invalid check")
  }
}

/// Check the input and find the directory the module will see as `/`.
pub fn prepare(
  root: v1.Cid,
  input: run_wasm.Input,
) -> mfs.Effect(Result(Prepared, String)) {
  use module <- mfs.try(parse_module(input.module))
  use path <- mfs.try(path_parts(input.directory))
  // Arguments are C strings inside the module.
  use <- guard(
    list.any(input.arguments, string.contains(_, "\u{0}")),
    "arguments cannot contain NUL",
  )
  use directory <- mfs.then(directory_cid(root, path))
  use directory <- mfs.try(
    directory
    |> result.replace_error(input.directory <> " is not a directory"),
  )
  mfs.Done(Ok(Prepared(module:, path:, directory:)))
}

fn guard(condition, reason, then) {
  case condition {
    True -> mfs.Done(Error(reason))
    False -> then()
  }
}

fn directory_cid(root, path) -> mfs.Effect(Result(v1.Cid, Nil)) {
  case list.reverse(path) {
    [] -> {
      use entry <- mfs.Get(root)
      case entry {
        mfs.Directory(_) -> mfs.Done(Ok(root))
        mfs.File(_) -> mfs.Done(Error(Nil))
      }
    }
    [name, ..parent] -> {
      use links <- mfs.then(mfs.read_directory(root, list.reverse(parent)))
      case
        result.replace_error(links, Nil)
        |> result.try(list.find(_, fn(link) { link.name == name }))
      {
        Ok(link) if link.cid.content_type == unixfs.dag_pb_code ->
          mfs.Done(Ok(link.cid))
        _ -> mfs.Done(Error(Nil))
      }
    }
  }
}

fn parse_module(module: String) -> Result(v1.Cid, String) {
  case v1.from_string(module) {
    Ok(#(cid, _)) if cid.content_type == unixfs.raw_code -> Ok(cid)
    Ok(_) -> Error("module must be the CID of a raw block")
    Error(_) -> Error("invalid module CID: " <> module)
  }
}

fn path_parts(path: String) -> Result(List(String), String) {
  case filesystem_request.resolve_path(Some("/"), path) {
    Ok(path) -> Ok(string.split(path, "/") |> list.filter(fn(p) { p != "" }))
    Error(Nil) -> Error("invalid directory: " <> path)
  }
}

/// Replace the directory at path with a stored directory.
pub fn commit(
  root: v1.Cid,
  path: List(String),
  directory: v1.Cid,
) -> mfs.Effect(Result(v1.Cid, String)) {
  use links <- mfs.then(mfs.read_directory(directory, []))
  use links <- mfs.try(result.map_error(links, simplifile.describe_error))
  use entry <- mfs.Get(root)
  use entry <- mfs.then(mfs.replace_directory(Some(entry), path, links))
  use entry <- mfs.try(result.map_error(entry, simplifile.describe_error))
  use stored <- mfs.Put(entry)
  mfs.Done(Ok(stored.cid))
}

// --- The runner ---

type Port

type Message {
  Data(BitArray)
  Stopping(status: Int)
  TimedOut
}

@external(erlang, "cloud_wasm_ffi", "open")
fn open(executable: String, arguments: List(String)) -> Result(Port, String)

@external(erlang, "cloud_wasm_ffi", "send")
fn send(port: Port, data: BitArray) -> Nil

@external(erlang, "cloud_wasm_ffi", "receive_message")
fn receive(port: Port, timeout: Int) -> Message

@external(erlang, "cloud_wasm_ffi", "close")
fn close(port: Port) -> Nil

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

fn hex(cid) {
  v1.to_bytes(cid) |> bit_array.base16_encode
}

/// Run a prepared module, serving the blocks it reads and storing the blocks it writes.
/// An `Error` is a failure of the host.
pub fn execute(
  store: blobs.Store,
  prepared: Prepared,
  input: run_wasm.Input,
  limits: Limits,
  check: Check,
) -> Result(Ran, String) {
  use runner <- result.try(runner())
  let Limits(fuel:, max_memory:, max_output:, max_write:) = limits
  let cache =
    envoy.get("TMPDIR") |> result.unwrap("/tmp") |> string.append("/eyg-wasm")
  let flags = [
    "--module",
    hex(prepared.module),
    "--root",
    hex(prepared.directory),
    "--fuel",
    int.to_string(fuel),
    "--max-memory",
    int.to_string(max_memory),
    "--max-output",
    int.to_string(max_output),
    "--max-write",
    int.to_string(max_write),
    // Compiled modules are cached by CID and engine settings.
    "--cache",
    cache,
    // The program name is the module reference, nothing about the host.
    "--argv0",
    v1.to_string(prepared.module),
    "--",
    ..input.arguments
  ]
  use port <- result.try(open(runner, flags))
  send(port, <<"I", input.stdin:bits>>)
  let session =
    Session(
      known: set.from_list([prepared.directory]),
      directory: None,
      stdout: <<>>,
      stderr: <<>>,
    )
  let outcome = serve(port, store, prepared, check, session)
  close(port)
  outcome
}

type Session {
  Session(
    // Blocks the runner may refer to: those it was sent and those it stored.
    known: Set(v1.Cid),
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
) -> Result(Ran, String) {
  let serve = fn(session) { serve(port, store, prepared, check, session) }
  case receive(port, host_timeout_ms) {
    TimedOut -> Error("eyg-wasi-run timed out")
    Stopping(status) ->
      Error("eyg-wasi-run stopped with status " <> int.to_string(status))
    Data(<<"G", cid:bits>>) -> {
      use cid <- result.try(parse_cid(cid))
      case blobs.run(store, mfs.Get(cid, mfs.Done)) {
        Ok(entry) -> {
          // The blob store is not trusted to return the content that was asked for.
          use <- bool_guard(
            mfs.identify(entry).cid != cid,
            "block " <> v1.to_string(cid) <> " does not match its hash",
          )
          send(port, <<"B", mfs.encode(entry):bits>>)
          let known = set.insert(session.known, cid)
          serve(Session(..session, known:))
        }
        Error(reason) -> {
          send(port, <<"N">>)
          Error(reason)
        }
      }
    }
    Data(<<"P", codec, block:bits>>) -> {
      use entry <- result.try(case codec {
        0x55 -> Ok(mfs.File(block))
        0x70 ->
          unixfs.decode_directory(block)
          |> result.map(mfs.Directory)
          |> result.replace_error("eyg-wasi-run sent an invalid directory")
        _ -> Error("eyg-wasi-run sent an unknown codec")
      })
      use stored <- result.try(blobs.run(store, mfs.Put(entry, mfs.Done)))
      let known = set.insert(session.known, stored.cid)
      serve(Session(..session, known:))
    }
    Data(<<"D", cid:bits>>) -> {
      use cid <- result.try(parse_cid(cid))
      // The CID is computed by the runner, it must match one the host computed or sent.
      use <- bool_guard(
        !set.contains(session.known, cid),
        "eyg-wasi-run left a directory the host did not store",
      )
      serve(Session(..session, directory: Some(cid)))
    }
    Data(<<"C", request:bits>>) -> {
      use effect <- result.try(access(prepared, request))
      use decision <- result.try(check(effect))
      send(port, case decision {
        Ok(Nil) -> <<"A">>
        Error(_) -> <<"X">>
      })
      serve(session)
    }
    Data(<<"O", stdout:bits>>) -> serve(Session(..session, stdout:))
    Data(<<"E", stderr:bits>>) -> serve(Session(..session, stderr:))
    Data(<<"R", line:bits>>) -> {
      // The runner exits after the outcome, take its exit so no message is left behind.
      let _ = receive(port, 5000)
      let line = bit_array.to_string(line) |> result.unwrap("")
      case line, session.directory {
        "exit " <> status, Some(directory) ->
          case int.parse(status) {
            Ok(exit) -> {
              let Session(stdout:, stderr:, ..) = session
              Ok(Exited(run_wasm.Output(exit:, stdout:, stderr:), directory))
            }
            Error(Nil) -> Error("invalid outcome: " <> line)
          }
        "out-of-fuel", None -> Ok(Stopped("out of fuel"))
        "trap " <> reason, None -> Ok(Stopped("trap: " <> reason))
        "invalid-module " <> reason, None ->
          Ok(Stopped("invalid WebAssembly module: " <> reason))
        _, _ -> Error("invalid outcome: " <> line)
      }
    }
    Data(_) -> Error("eyg-wasi-run sent an unknown frame")
  }
}

fn parse_cid(bytes) {
  case v1.from_bytes(bytes) {
    Ok(#(cid, <<>>)) -> Ok(cid)
    _ -> Error("eyg-wasi-run sent an invalid CID")
  }
}

fn bool_guard(condition, reason, then) {
  case condition {
    True -> Error(reason)
    False -> then()
  }
}
