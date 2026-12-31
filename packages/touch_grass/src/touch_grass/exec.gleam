//// Run a program on the host, as a subprocess.
////
//// The program is given its arguments directly, there is no shell, so nothing is parsed or expanded.
//// It runs in `directory` and inherits the CLI's environment. Entries in `environment` override inherited values.
//// The host looks up program names on the resulting `PATH`. Relative paths are resolved from `directory`.
////
//// Standard output and standard error are captured together as `output`.
//// A program that runs reports its exit status, even when it is not 0.
//// A program that cannot be started, or a directory that does not exist, is an `Error`.
////
//// Only the CLI implements it.

import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/cast
import eyg/interpreter/value as v
import gleam/dict
import gleam/result.{try}

pub const label = "Exec"

pub type Input {
  Input(
    program: String,
    arguments: List(String),
    directory: String,
    environment: List(#(String, String)),
  )
}

pub type Output {
  Output(exit: Int, output: String)
}

pub fn lift() {
  t.Record(fields())
}

pub fn fields() {
  t.rows([
    #("program", t.String),
    #("arguments", t.List(t.String)),
    #("directory", t.String),
    #(
      "environment",
      t.List(t.record([#("key", t.String), #("value", t.String)])),
    ),
  ])
}

pub fn lower() {
  t.result(t.record([#("exit", t.Integer), #("output", t.String)]), t.String)
}

pub fn decode(input) {
  use program <- try(cast.field("program", cast.as_string, input))
  use arguments <- try(cast.field(
    "arguments",
    cast.as_list_of(_, cast.as_string),
    input,
  ))
  use directory <- try(cast.field("directory", cast.as_string, input))
  use environment <- try(cast.field(
    "environment",
    cast.as_list_of(_, decode_variable),
    input,
  ))
  Ok(Input(program:, arguments:, directory:, environment:))
}

fn decode_variable(variable) {
  use key <- try(cast.field("key", cast.as_string, variable))
  use value <- try(cast.field("value", cast.as_string, variable))
  Ok(#(key, value))
}

pub fn encode(result: Result(Output, String)) {
  case result {
    Ok(Output(exit:, output:)) ->
      v.ok(
        v.Record(
          dict.from_list([
            #("exit", v.Integer(exit)),
            #("output", v.String(output)),
          ]),
        ),
      )
    Error(reason) -> v.error(v.String(reason))
  }
}
