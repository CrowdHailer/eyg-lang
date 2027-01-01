//// Read source inputs and resolve paths using the local computer.

import eyg/ir/tree as ir
import filepath
import gleam/option.{None, Some}
import gleam/result
import loam/system
import touch_grass/file_system
import touch_grass/source

/// Read and parse a program.
/// Returned with the working directory that a relative file path was resolved against.
/// No longer used
pub fn load(
  input: source.Input,
) -> system.Effect(Result(#(ir.Node(source.Location), String), String)) {
  use cwd <- system.then(system.cwd())
  use cwd <- system.try(cwd)
  use loaded <- system.map(load_from(input, cwd))
  result.map(loaded, fn(source) { #(source, cwd) })
}

/// Read a program relative to an already resolved working directory.
pub fn load_from(
  input: source.Input,
  cwd: String,
) -> system.Effect(Result(ir.Node(source.Location), String)) {
  use input <- system.try(source.normalize_input(cwd, input))
  use code <- system.map(case input {
    source.File(path:) -> system.read_file(path)
    source.Code(code:) -> system.Done(Ok(code))
    source.Stdin -> system.stdin()
  })
  use code <- result.try(code)
  source.parse_input(code, input)
}

/// Resolve a source-relative path, requesting CWD only for interactive origins.
pub fn resolve_filepath(
  origin: source.Origin,
  path: String,
) -> system.Effect(Result(String, String)) {
  use base <- system.map(case filepath.is_absolute(path), origin {
    True, _ -> system.Done(Ok(None))
    False, source.Host(path) ->
      system.Done(Ok(Some(filepath.directory_name(path))))
    False, source.Inline -> {
      use cwd <- system.map(system.cwd())
      result.map(cwd, Some)
    }
    False, source.Content(_) | False, source.Release(..) ->
      system.Done(Ok(None))
  })
  use base <- result.try(base)
  file_system.resolve_path(base, path)
  |> result.replace_error("invalid relative path outside filesystem")
}
