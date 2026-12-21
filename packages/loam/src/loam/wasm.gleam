//// Run WebAssembly (WASI) commands on this computer, the CLI's `RunWasm` effect.
////
//// The module sees the same machine as in a cloud box: clocks read zero, random bytes come from a fixed seed,
//// argv0 is the module's CID, there is no environment, and the only file system is the directory it was given.
//// The WASI imports are a JavaScript port of `packages/wasi_runner`, in `wasm_ffi.mjs`.
////
//// The directory is read into memory before the run, the module changes that copy,
//// and when it exits the changes are written back as the file effects EYG code would perform.
//// A run that does not exit, it traps or is stopped, changes nothing.
////
//// Unlike a cloud box there is no fuel. JavaScript engines cannot meter instructions,
//// so the run is in a Worker that is stopped after `timeout` milliseconds.
//// Where it stops therefore depends on the computer, a timeout is a failure and not an answer.

import filepath
import gleam/dict.{type Dict}
import gleam/javascript/promise.{type Promise}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string

/// Bounds on a run.
/// Memory is checked when the module calls a WASI function, not on each `memory.grow`.
pub type Limits {
  Limits(timeout: Int, max_memory: Int, max_output: Int, max_write: Int)
}

/// The same bounds as a cloud box, with a timeout in place of fuel.
pub const default_limits =
  Limits(
    timeout: 60_000,
    max_memory: 1_073_741_824,
    max_output: 10_485_760,
    max_write: 1_073_741_824,
  )

/// A file or directory, directories are maps from name to entry.
pub type Node {
  File(contents: BitArray)
  Directory(entries: Dict(String, Node))
}

pub type Job {
  /// `arguments` is the whole argv, starting with the program name.
  Job(
    module: BitArray,
    arguments: List(String),
    stdin: BitArray,
    directory: Dict(String, Node),
    limits: Limits,
  )
}

pub type Finished {
  Finished(
    exit: Int,
    stdout: BitArray,
    stderr: BitArray,
    directory: Dict(String, Node),
  )
}

/// Run in this thread with no time limit, used by the sandbox where a module must finish.
pub fn run_here(job: Job) -> Result(Finished, String) {
  let Job(module:, arguments:, stdin:, directory:, limits:) = job
  let #(directories, files) = flatten(directory)
  run_here_ffi(
    module,
    arguments,
    stdin,
    directories,
    files,
    limits.max_memory,
    limits.max_output,
    limits.max_write,
  )
  |> finished
}

/// Run in a Worker that is stopped after the timeout.
pub fn run_in_worker(job: Job) -> Promise(Result(Finished, String)) {
  let Job(module:, arguments:, stdin:, directory:, limits:) = job
  let #(directories, files) = flatten(directory)
  run_in_worker_ffi(
    module,
    arguments,
    stdin,
    directories,
    files,
    limits.max_memory,
    limits.max_output,
    limits.max_write,
    limits.timeout,
  )
  |> promise.map(finished)
}

type Outcome =
  Result(
    #(Int, BitArray, BitArray, List(String), List(#(String, BitArray))),
    String,
  )

@external(javascript, "./wasm_ffi.mjs", "runHere")
fn run_here_ffi(
  module: BitArray,
  arguments: List(String),
  stdin: BitArray,
  directories: List(String),
  files: List(#(String, BitArray)),
  max_memory: Int,
  max_output: Int,
  max_write: Int,
) -> Outcome

@external(javascript, "./wasm_ffi.mjs", "runInWorker")
fn run_in_worker_ffi(
  module: BitArray,
  arguments: List(String),
  stdin: BitArray,
  directories: List(String),
  files: List(#(String, BitArray)),
  max_memory: Int,
  max_output: Int,
  max_write: Int,
  timeout: Int,
) -> Promise(Outcome)

fn finished(outcome: Outcome) -> Result(Finished, String) {
  case outcome {
    Ok(#(exit, stdout, stderr, directories, files)) ->
      Ok(Finished(
        exit:,
        stdout:,
        stderr:,
        directory: unflatten(directories, files),
      ))
    Error(reason) -> Error(reason)
  }
}

/// Every directory, parents first, and every file, by their paths from the root.
pub fn flatten(
  directory: Dict(String, Node),
) -> #(List(String), List(#(String, BitArray))) {
  let #(directories, files) = do_flatten(directory, "", [], [])
  #(list.reverse(directories), list.reverse(files))
}

fn do_flatten(directory, prefix, directories, files) {
  dict.to_list(directory)
  |> list.sort(fn(a, b) { string.compare(a.0, b.0) })
  |> list.fold(#(directories, files), fn(acc, entry) {
    let #(directories, files) = acc
    let #(name, node) = entry
    let path = prefix <> name
    case node {
      File(contents) -> #(directories, [#(path, contents), ..files])
      Directory(entries) ->
        do_flatten(entries, path <> "/", [path, ..directories], files)
    }
  })
}

pub fn unflatten(
  directories: List(String),
  files: List(#(String, BitArray)),
) -> Dict(String, Node) {
  let root =
    list.fold(directories, dict.new(), fn(root, path) {
      insert(root, string.split(path, "/"), Directory(dict.new()))
    })
  list.fold(files, root, fn(root, file) {
    insert(root, string.split(file.0, "/"), File(file.1))
  })
}

fn insert(directory, path, node) {
  case path {
    [] -> directory
    [name] -> dict.insert(directory, name, node)
    [name, ..rest] -> {
      let entries = case dict.get(directory, name) {
        Ok(Directory(entries)) -> entries
        _ -> dict.new()
      }
      dict.insert(directory, name, Directory(insert(entries, rest, node)))
    }
  }
}

/// A file effect that turns one directory into another, with an absolute path.
pub type Change {
  WriteFile(path: String, contents: BitArray)
  DeleteFile(path: String)
  MakeDirectory(path: String)
}

/// The writes, deletes and new directories that turn `old` into `new`, for the directory at `path`.
/// They are in the order a cloud box lists them: by name, parents before children,
/// and a file replaced by a directory, or the reverse, is deleted first.
pub fn changes(
  path: String,
  old: Dict(String, Node),
  new: Dict(String, Node),
) -> List(Change) {
  children(path, old, new, []) |> list.reverse
}

fn change(path, old: Option(Node), new: Option(Node), changes) {
  case old, new {
    Some(old), Some(new) if old == new -> changes
    None, None -> changes
    Some(_), None -> [DeleteFile(path), ..changes]
    Some(Directory(_)), Some(File(contents)) -> [
      WriteFile(path, contents),
      DeleteFile(path),
      ..changes
    ]
    _, Some(File(contents)) -> [WriteFile(path, contents), ..changes]
    Some(Directory(old)), Some(Directory(new)) ->
      children(path, old, new, changes)
    Some(File(_)), Some(Directory(new)) ->
      children(path, dict.new(), new, [
        MakeDirectory(path),
        DeleteFile(path),
        ..changes
      ])
    None, Some(Directory(new)) ->
      children(path, dict.new(), new, [MakeDirectory(path), ..changes])
  }
}

fn children(path, old, new, changes) {
  list.append(dict.keys(old), dict.keys(new))
  |> list.unique
  |> list.sort(string.compare)
  |> list.fold(changes, fn(changes, name) {
    let old = dict.get(old, name) |> option.from_result
    let new = dict.get(new, name) |> option.from_result
    change(filepath.join(path, name), old, new, changes)
  })
}
