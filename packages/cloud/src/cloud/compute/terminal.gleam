//// Run the a sequence of code in a terminal.
//// 
//// Terminals are attached to boxes.
//// Imports and file operations are resolved in the box.

import cloud/compute/execute
import eyg/analysis/inference/levels_j/contextual as infer
import eyg/interpreter/block
import eyg/ir/tree as ir
import gleam/option
import gleam/result
import overlay/agent
import touch_grass/source

/// Code that is checked, ready to run.
pub type Node =
  ir.Node(source.Location)

/// Code cannot refer to packages or files yet.
/// check within a root
/// check.check_module from the mfs package assumes all the files are loaded into memory already
pub fn check(code: String) -> Result(Node, String) {
  use source <- result.try(source.parse(code, source.Inline))
  case ir.list_references(source) {
    [] -> Ok(source)
    [_, ..] -> Error("code cannot refer to packages or files")
  }
}

// TODO use
pub fn type_check(source) {
  infer.pure()
  |> infer.check(source)
  |> check_loop(Nil, Nil)
}

fn check_loop(step, cached, root) {
  case step {
    infer.Done(analysis) -> #(analysis, cached, root)
    infer.Lookup(reference, resume) -> {
      let type_ = lookup_type(reference, cached, root)
      check_loop(resume(result.replace_error(type_, Nil)), cached, root)
    }
  }
}

// TODO implement caching
// TODO share this code with execute
fn lookup_type(reference, _cached, _root) {
  case reference {
    ir.Relative(location: _) -> {
      // resolve relative
      Error(Nil)
    }
    _ -> Error(Nil)
  }
}

/// Results and errors are returned as strings
/// TODO better errors
pub fn run(source: Node) -> Result(String, String) {
  case block.execute(source, []) {
    Ok(#(value, _scope)) ->
      Ok(value |> option.map(agent.inspect_result) |> option.unwrap(""))
    Error(debug) -> Error(execute.describe_debug(debug))
  }
}
