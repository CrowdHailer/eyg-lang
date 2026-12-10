//// Run the a sequence of code in a terminal.
//// 
//// Terminals are attached to boxes.
//// Imports and file operations are resolved in the box.

import cloud/compute/execute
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
pub fn check(code: String) -> Result(Node, String) {
  use source <- result.try(source.parse(code, source.Inline))
  case ir.list_references(source) {
    [] -> Ok(source)
    [_, ..] -> Error("code cannot refer to packages or files")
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
