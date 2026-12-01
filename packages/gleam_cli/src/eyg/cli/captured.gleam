//// Capture runtime context values without losing their source-relative imports.

import eyg/interpreter/capture
import eyg/interpreter/value
import eyg/ir/tree as ir
import filepath
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import touch_grass/file_system
import touch_grass/source

pub fn program(
  value: value.Value(source.Location, c),
  meta: source.Location,
  cwd: String,
) -> Result(ir.Node(source.Location), String) {
  case capture.is_capturable(value) {
    False -> Error("it holds a continuation, which cannot be type checked")
    True -> {
      let code = capture.capture(value, meta)
      let anchored =
        ir.rewrite_pure(code, fn(node) {
          let #(expression, error) = case node.0 {
            ir.Reference(ir.Relative(path)) ->
              case resolve(path, node.1, cwd) {
                Ok(path) -> #(ir.Reference(ir.Relative(path)), None)
                Error(reason) -> #(node.0, Some(reason))
              }
            expression -> #(expression, None)
          }
          #(expression, #(node.1, error))
        })
      let errors =
        ir.get_annotation(anchored)
        |> list.filter_map(fn(meta) { option.to_result(meta.1, Nil) })
      case errors {
        [] -> Ok(ir.map_annotation(anchored, fn(meta) { meta.0 }))
        _ -> Error(string.join(list.unique(errors), "\n"))
      }
    }
  }
}

fn resolve(path, meta: source.Location, cwd) {
  let base = source.base(meta.origin, cwd)
  case base, filepath.is_absolute(path) {
    None, False -> Error("context import has no filesystem origin: " <> path)
    _, _ ->
      file_system.resolve_path(base, path)
      |> result.replace_error("cannot resolve context import: " <> path)
  }
}
