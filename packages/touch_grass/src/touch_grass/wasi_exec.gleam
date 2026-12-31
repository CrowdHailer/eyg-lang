//// Run a WebAssembly (WASI) command against a directory.
////
//// The caller supplies the WebAssembly bytes directly.
//// The module sees only the selected directory, mounted as `/`.
//// The CLI performs each file operation immediately. Completed writes survive a trap.
//// The module has no network access and no environment variables.

import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/cast
import eyg/interpreter/value as v
import gleam/dict
import gleam/result.{try}

pub const label = "WasiExec"

pub type Input {
  Input(
    module: BitArray,
    arguments: List(String),
    directory: String,
    stdin: BitArray,
  )
}

pub type Output {
  Output(exit: Int, stdout: BitArray, stderr: BitArray)
}

pub fn lift() {
  t.record([
    #("module", t.Binary),
    #("arguments", t.List(t.String)),
    #("directory", t.String),
    #("stdin", t.Binary),
  ])
}

pub fn lower() {
  t.result(
    t.record([
      #("exit", t.Integer),
      #("stdout", t.Binary),
      #("stderr", t.Binary),
    ]),
    t.String,
  )
}

pub fn decode(input) {
  use module <- try(cast.field("module", cast.as_binary, input))
  use arguments <- try(cast.field(
    "arguments",
    cast.as_list_of(_, cast.as_string),
    input,
  ))
  use directory <- try(cast.field("directory", cast.as_string, input))
  use stdin <- try(cast.field("stdin", cast.as_binary, input))
  Ok(Input(module:, arguments:, directory:, stdin:))
}

pub fn encode(result: Result(Output, String)) {
  case result {
    Ok(Output(exit:, stdout:, stderr:)) ->
      v.ok(
        v.Record(
          dict.from_list([
            #("exit", v.Integer(exit)),
            #("stdout", v.Binary(stdout)),
            #("stderr", v.Binary(stderr)),
          ]),
        ),
      )
    Error(reason) -> v.error(v.String(reason))
  }
}
