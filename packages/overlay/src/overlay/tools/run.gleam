//// The main tool available to an Overlay agent.
//// Behaviour matches the run CLI command, top level effects are executed.

import castor
import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/list
import gleam/option.{Some}
import gleam/string
import oas/generator/utils
import overlay/llm/tool

pub const name: String = "run"

pub const description: String =
  "Execute EYG source directly and return the final value or error."

pub fn parameters() -> List(#(String, castor.Ref(castor.Schema), Bool)) {
  let assert castor.String(..) as schema = castor.string()
  [
    castor.field(
      "code",
      castor.String(
        ..schema,
        description: Some("Raw EYG source only, e.g. !int_add(2, 3)."),
      ),
    ),
  ]
}

pub fn spec() -> tool.Tool {
  tool.Tool(name, description, parameters())
}

pub fn cast(
  arguments: Dict(String, utils.Any),
) -> Result(String, List(decode.DecodeError)) {
  let arguments = utils.fields_to_dynamic(arguments)
  let decoder = {
    decode.field("code", decode.string, decode.success)
  }
  decode.run(arguments, decoder)
}

/// The text returned to the agent, everything printed before the final result of the program.
/// Output is held newest first.
pub fn report(output: List(String), result: String) -> String {
  case list.reverse(output) {
    [] -> result
    printed -> "Output:\n" <> string.concat(printed) <> "\nResult:\n" <> result
  }
}
