//// Type check a program, its imports and the packages it references.

import eyg/analysis/inference/levels_j/contextual as infer
import eyg/analysis/type_/binding
import eyg/analysis/type_/binding/debug
import eyg/analysis/type_/binding/error
import eyg/hub/cache
import eyg/ir/tree as ir
import eyg/parser
import eyg/parser/diagnostic
import eyg/sdk/type_error.{Available}
import filepath
import gleam/list
import gleam/option.{Some}
import gleam/string
import loam/execute
import loam/system
import touch_grass/file_system
import touch_grass/source

/// This type checks input within a location
/// 
/// The source location is taken from the top level meta data.
/// TODO extract the source location metadata to something outside the tree
/// TODO move this loop to touch grass
pub fn check_from(
  source: ir.Node(source.Location),
  cwd: String,
  context: infer.Context,
  state: execute.State,
) -> system.Effect(
  #(binding.Poly, binding.Mono, List(#(source.Location, error.Reason)), _),
) {
  let #(dir, path) = case source.1.origin {
    source.Host(path:) -> #(filepath.directory_name(path), path)
    // source without a file resolves imports against the working directory.
    source.Inline -> #(cwd, "")
    source.Content(..) -> #(cwd, "")
    source.Release(..) -> #(cwd, "")
  }

  let step = infer.check(context, source)
  // Imported modules evaluate in an empty scope without top-level effects.
  let dependency_context = infer.pure()
  check_loop(step, dependency_context, dir, state, [], [path])
}

pub fn render_error(error) {
  let #(location, reason) = error
  parser.render_error(
    debug.render_reason(reason),
    debug.hint(reason),
    source.code(location),
    source.span(location),
  )
}

/// Explain all errors of a program together.
///
/// Names that are missing are looked for in the standard library when it is in the cache.
pub fn render_errors(
  errors: List(#(source.Location, error.Reason)),
  analysis: infer.Analysis(source.Location),
  context: infer.Context,
  state: execute.State,
) -> String {
  // The errors of imported modules are first and are not a part of this analysis.
  let own = infer.all_errors(analysis)
  let imported = list.take(errors, list.length(errors) - list.length(own))
  let #(_, location) = analysis.original
  let own = case location.source, own {
    _, [] -> []
    source.Json, _ -> list.map(own, render_error)
    source.Text(code:, ..), _ -> {
      let effects = type_error.effects(context)
      let available = Available(modules: standard_modules(state), effects:)
      let diagnostics = type_error.explain(analysis, code, available)
      [diagnostic.render(diagnostics, code)]
    }
  }
  list.append(list.map(imported, render_error), own)
  |> string.join("\n\n")
}

fn standard_modules(state: execute.State) {
  let module = case cache.package(state.cache, "standard") {
    Ok(entry) -> cache.module(state.cache, entry.module)
    Error(Nil) -> cache.Unknown
  }
  case module {
    cache.Available(module) -> type_error.modules(module.type_)
    _ -> []
  }
}

fn check_loop(
  step: infer.Step(infer.Analysis(source.Location)),
  context: infer.Context,
  directory: String,
  state: execute.State,
  errors: List(#(source.Location, error.Reason)),
  visited: List(String),
) -> system.Effect(#(binding.Poly, binding.Mono, _, _)) {
  case step {
    infer.Done(analysis) ->
      // TODO would it be simpler to just return analysis, need to think about multiple errors
      system.Done(#(
        infer.poly_type(analysis),
        infer.type_(analysis),
        list.append(errors, infer.all_errors(analysis)),
        analysis,
      ))
    infer.Lookup(reference:, resume:) -> {
      use #(type_, state, errors) <- system.then(case reference {
        ir.Content(cid:) ->
          execute.take_type(execute.lookup_reference(cid, state), errors)
        ir.Package(package:) ->
          execute.take_type(execute.lookup_package(package, state), errors)
        ir.Version(package:, version:) ->
          execute.take_type(
            execute.lookup_version(package, version, state),
            errors,
          )
        ir.Pinned(release:) ->
          execute.take_type(execute.lookup_pinned(release, state), errors)
        ir.Relative(location:) ->
          case file_system.resolve_path(Some(directory), location) {
            Ok(path) ->
              case cycle_check(visited, path) {
                Ok(Nil) -> {
                  use code <- system.then(system.read_file(path))
                  case code {
                    Ok(code) ->
                      case source.parse_input(code, source.File(location)) {
                        Ok(dependency) -> {
                          let check =
                            check_loop(
                              infer.check(context, dependency),
                              context,
                              filepath.directory_name(path),
                              state,
                              errors,
                              [path, ..visited],
                            )
                          use #(poly, _type_, errors, _) <- system.map(check)
                          #(Ok(poly), state, errors)
                        }
                        Error(_reason) ->
                          system.Done(#(Error(Nil), state, errors))
                      }
                    Error(_reason) -> system.Done(#(Error(Nil), state, errors))
                  }
                }
                Error(_cycle) -> system.Done(#(Error(Nil), state, errors))
              }

            Error(_reason) -> system.Done(#(Error(Nil), state, errors))
          }
      })
      type_
      |> resume()
      |> check_loop(context, directory, state, errors, visited)
    }
  }
}

pub fn cycle_check(visited, path) {
  do_cycle_check(visited, path, [])
}

fn do_cycle_check(visited, path, acc) {
  case visited {
    [] -> Ok(Nil)
    [parent, ..] if parent == path -> Error([path, ..acc])
    [parent, ..rest] -> do_cycle_check(rest, path, [parent, ..acc])
  }
}
