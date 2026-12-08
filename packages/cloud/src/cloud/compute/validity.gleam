//// Check a UnixFS snapshot, loading published dependencies from the hub on demand.

import cloud/compute/execute
import cloud/storage
import eyg/analysis/inference/levels_j/contextual as infer
import eyg/analysis/type_/binding/debug
import eyg/hub/cache
import eyg/parser
import gleam/dict
import gleam/list
import gleam/result
import gleam/string
import multiformats/cid/v1
import ogre/origin
import simplifile
import unixfs/check as checker
import unixfs/mfs

/// Returns a description of every invalid module, so no errors is a valid file system.
pub fn check(
  context: storage.Context,
  root: v1.Cid,
  hub: origin.Origin,
) -> Result(List(String), String) {
  let load = mfs.Get(root, checker.load_files)
  use files <- result.map(storage.run(context, load))
  checker.files(files)
  |> loop(hub, cache.ready())
  |> dict.to_list
  |> list.filter_map(fn(entry) {
    let #(path, outcome) = entry
    case outcome {
      Ok(_) -> Error(Nil)
      Error(problem) -> Ok(render_path(path) <> ": " <> describe(problem))
    }
  })
  |> list.sort(string.compare)
}

fn loop(step, hub, packages) {
  case step {
    infer.Done(results) -> results
    infer.Lookup(reference, resume) -> {
      let #(type_, packages) = execute.resolve_type(reference, hub, packages)
      loop(resume(result.replace_error(type_, Nil)), hub, packages)
    }
  }
}

fn render_path(path) {
  "/" <> string.join(path, "/")
}

fn describe(problem) {
  case problem {
    checker.MissingModule -> simplifile.describe_error(simplifile.Enoent)
    checker.NotUtf8 -> "is not text"
    checker.InvalidSource(reason, source) -> parser.format_error(reason, source)
    checker.CircularImport(paths) ->
      "circular import: " <> string.join(list.map(paths, render_path), " -> ")
    checker.TypeErrors(errors) ->
      errors
      |> list.map(fn(error) { debug.render_reason(error.1) })
      |> string.join("\n")
  }
}
