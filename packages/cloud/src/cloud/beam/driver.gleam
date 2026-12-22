//// Evaluate the trusted browser driver shipped with Cloud.
//// The root and module functions belong to the host. Only validated data
//// from a box can be passed to them. Never evaluate box code here.

import eyg/interpreter/break
import eyg/interpreter/expression
import eyg/interpreter/simple_debug
import eyg/interpreter/state
import eyg/interpreter/value as v
import eyg/ir/tree as ir
import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/result
import gleam/string
import midas/continuation
import simplifile
import touch_grass/decode_json
import touch_grass/now
import touch_grass/sleep
import touch_grass/source

pub type Value =
  state.Value(source.Location)

/// Resolve imports once, including those inside closures. The paths returned
/// by ir.locate are absolute within the driver's source tree. They double as
/// private binding names that cannot collide with EYG identifiers.
pub fn load(root: String) -> Result(Value, String) {
  use entry <- result.try(read(root, "/dark/browser/session.eyg"))
  use #(dependencies, entry) <- result.try(
    ir.locate(
      entry,
      "/dark/browser",
      fn(path) { continuation.return(read(root, path)) },
      fn(reason) { fn(_) { Error(dependency_error(reason)) } },
    )(Ok),
  )
  let program =
    list.fold(dependencies, entry, fn(body, dependency) {
      let #(path, definition) = dependency
      #(ir.Let(path, definition, body), definition.1)
    })
  use program <- result.try(
    ir.rewrite(program, fn(node) {
      case node.0 {
        ir.Reference(ir.Relative(path)) ->
          continuation.return(#(ir.Variable(path), node.1))
        ir.Reference(_) -> fn(_) {
          Error("Browser driver imports must be local")
        }
        _ -> continuation.return(node)
      }
    })(Ok),
  )
  expression.execute(program, [])
  |> result.map_error(fn(debug) { simple_debug.describe(debug.0) })
}

fn read(root, path) {
  case string.ends_with(path, ".eyg") {
    False -> Error("Expected an EYG module at " <> path)
    True -> {
      use code <- result.try(
        simplifile.read(root <> path)
        |> result.map_error(fn(error) {
          path <> ": " <> simplifile.describe_error(error)
        }),
      )
      source.parse(code, source.Host(path))
      |> result.map_error(fn(reason) { path <> ": " <> reason })
    }
  }
}

fn dependency_error(reason) {
  case reason {
    ir.InvalidPath(path) -> "Invalid driver import " <> path
    ir.BadReference(reason) -> reason
    ir.ReferenceCycle(paths) ->
      "Circular driver imports " <> string.join(paths, " -> ")
  }
}

/// Call a function from the trusted module. The caller supplies the narrowly
/// scoped effects specific to its browser session.
pub fn call(
  function: Value,
  args: List(Value),
  perform: fn(String, Value) -> Result(Value, String),
) -> Result(Value, String) {
  let location = source.Location(source.Inline, source.Json)
  args
  |> list.map(fn(value) { #(value, location) })
  |> expression.call(function, _)
  |> run(perform)
}

fn run(outcome, perform) {
  case outcome {
    Ok(value) -> Ok(value)
    Error(#(break.UnhandledEffect(label, input), _, env, k)) -> {
      use value <- result.try(dispatch(label, input, perform))
      expression.resume(value, env, k) |> run(perform)
    }
    Error(#(reason, _, _, _)) -> Error(simple_debug.describe(reason))
  }
}

fn dispatch(label, input, perform) {
  case label {
    "Abort" ->
      case input {
        v.String(reason) -> Error(reason)
        _ -> Error("Browser driver aborted")
      }
    "DecodeJSON" ->
      decode_json.decode(input)
      |> result.map_error(simple_debug.describe)
      |> result.map(decode_json.sync)
    "Now" -> Ok(now.encode(now.sync()))
    "Sleep" -> {
      use milliseconds <- result.map(
        sleep.decode(input) |> result.map_error(simple_debug.describe),
      )
      process.sleep(int.max(0, milliseconds))
      sleep.encode(Nil)
    }
    _ -> perform(label, input)
  }
}
