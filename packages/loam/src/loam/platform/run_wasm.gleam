//// The `RunWasm` effect on a computer.
////
//// Modules are referenced by the CID of their bytes, as in a cloud box.
//// A computer has no block store, so modules are kept in a directory of files named by their CID,
//// `<data directory>/eyg/wasm/`, added with `eyg wasm add <file>`.
//// A module's bytes are checked against its CID each time it is run.
////
//// The directory is read into memory, the module runs against that copy,
//// and if it exits its changes are written back with the same file effects EYG code would use.
//// Writing back is not atomic, a failure part way leaves the changes made so far.

import filepath
import gleam/dict
import gleam/list
import gleam/result
import loam/os
import loam/source as source_io
import loam/system
import loam/wasm
import midas/effect as host_effect
import multiformats/cid/v1
import multiformats/hashes
import simplifile
import touch_grass/run_wasm
import touch_grass/source

const raw_code = 0x55

pub fn run(
  origin: source.Origin,
  input: run_wasm.Input,
  limits: wasm.Limits,
) -> system.Effect(Result(run_wasm.Output, String)) {
  let run_wasm.Input(module:, arguments:, directory:, stdin:) = input
  use cid <- system.try(parse_module(module))
  use store <- system.then(store_directory())
  use store <- system.try(store)
  use bytes <- system.then(load_module(store, cid))
  use bytes <- system.try(bytes)
  use path <- system.then(source_io.resolve_filepath(origin, directory))
  use path <- system.try(path)
  use tree <- system.then(read_tree(path))
  use tree <- system.try(tree)
  // The program name is the module reference, nothing about the computer.
  let job =
    wasm.Job(
      module: bytes,
      arguments: [module, ..arguments],
      stdin:,
      directory: tree,
      limits:,
    )
  use finished <- system.then(system.run_wasm(job))
  use wasm.Finished(exit:, stdout:, stderr:, directory: after) <- system.try(
    finished,
  )
  use written <- system.map(apply(wasm.changes(path, tree, after)))
  result.replace(written, run_wasm.Output(exit:, stdout:, stderr:))
}

fn parse_module(module: String) -> Result(v1.Cid, String) {
  case v1.from_string(module) {
    Ok(#(cid, _)) if cid.content_type == raw_code -> Ok(cid)
    Ok(_) -> Error("module must be the CID of a raw block")
    Error(_) -> Error("invalid module CID: " <> module)
  }
}

/// The directory modules are kept in, named by their CID.
pub fn store_directory() -> system.Effect(Result(String, String)) {
  use directories <- system.map(os.directories())
  case directories {
    Ok(os.Directories(data_dir:, ..)) -> Ok(filepath.join(data_dir, "eyg/wasm"))
    Error(Nil) -> Error("could not find the data directory to keep modules in")
  }
}

/// The CID a module is referenced by.
pub fn identify(bytes: BitArray) -> system.Effect(String) {
  use digest <- system.map(system.hash(host_effect.Sha256, bytes))
  v1.Cid(raw_code, hashes.Multihash(hashes.Sha256, digest)) |> v1.to_string
}

/// Copy a module into the store and return its CID.
pub fn add(bytes: BitArray) -> system.Effect(Result(String, String)) {
  use store <- system.then(store_directory())
  use store <- system.try(store)
  use cid <- system.then(identify(bytes))
  use created <- system.then(system.create_directory(store))
  use Nil <- system.try(created)
  use written <- system.map(system.write_file_bits(
    filepath.join(store, cid),
    bytes,
  ))
  written
  |> result.map_error(simplifile.describe_error)
  |> result.replace(cid)
}

fn load_module(store, cid) -> system.Effect(Result(BitArray, String)) {
  let name = v1.to_string(cid)
  use bytes <- system.then(read_whole(filepath.join(store, name)))
  use bytes <- system.try(result.replace_error(
    bytes,
    "no module " <> name <> " in " <> store <> ", add it with `eyg wasm add`",
  ))
  use digest <- system.map(system.hash(host_effect.Sha256, bytes))
  case cid.content == hashes.Multihash(hashes.Sha256, digest) {
    True -> Ok(bytes)
    False -> Error("module " <> name <> " does not match its CID")
  }
}

fn read_whole(path) -> system.Effect(Result(BitArray, Nil)) {
  use info <- system.then(system.file_info(path))
  case info {
    Ok(system.Metadata(simplifile.File, size)) -> {
      use bytes <- system.map(system.read_file_range(path, 0, size))
      result.replace_error(bytes, Nil)
    }
    _ -> system.Done(Error(Nil))
  }
}

/// The files and directories under a directory, other kinds of entry are left out.
fn read_tree(
  path,
) -> system.Effect(Result(dict.Dict(String, wasm.Node), String)) {
  use info <- system.then(system.file_info(path))
  case info {
    Ok(system.Metadata(simplifile.Directory, _)) -> read_entries(path)
    _ -> system.Done(Error("invalid directory: " <> path))
  }
}

fn read_entries(path) {
  use names <- system.then(system.read_directory(path))
  use names <- system.try(
    result.map_error(names, fn(reason) {
      "could not read " <> path <> ": " <> simplifile.describe_error(reason)
    }),
  )
  use entries <- system.map(
    system.traverse(names, fn(name) {
      let child = filepath.join(path, name)
      use info <- system.then(system.file_info(child))
      case info {
        Ok(system.Metadata(simplifile.File, size)) -> {
          use bytes <- system.map(system.read_file_range(child, 0, size))
          case bytes {
            Ok(bytes) -> Ok([#(name, wasm.File(bytes))])
            Error(reason) -> Error(read_error(child, reason))
          }
        }
        Ok(system.Metadata(simplifile.Directory, _)) -> {
          use entries <- system.map(read_entries(child))
          result.map(entries, fn(entries) { [#(name, wasm.Directory(entries))] })
        }
        _ -> system.Done(Ok([]))
      }
    }),
  )
  entries
  |> result.all
  |> result.map(fn(entries) { list.flatten(entries) |> dict.from_list })
}

fn read_error(path, reason) {
  "could not read " <> path <> ": " <> simplifile.describe_error(reason)
}

fn apply(changes: List(wasm.Change)) -> system.Effect(Result(Nil, String)) {
  case changes {
    [] -> system.Done(Ok(Nil))
    [change, ..rest] -> {
      use result <- system.then(case change {
        wasm.WriteFile(path:, contents:) ->
          system.write_file_bits(path, contents)
          |> system.map(result.map_error(_, describe(path)))
        wasm.DeleteFile(path:) ->
          system.delete_file(path)
          |> system.map(result.map_error(_, describe(path)))
        wasm.MakeDirectory(path:) -> system.create_directory(path)
      })
      use Nil <- system.try(result)
      apply(rest)
    }
  }
}

fn describe(path) {
  fn(reason) {
    "could not change " <> path <> ": " <> simplifile.describe_error(reason)
  }
}
