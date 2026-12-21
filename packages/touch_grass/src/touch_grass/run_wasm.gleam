//// Run a WebAssembly (WASI) command against a directory.
////
//// The module is named by the content identifier (CID) of its bytes,
//// so a program always runs exactly the module it was written against.
//// The directory is mounted as `/` inside the module, it is the only file system the module can see.
//// Files changed by the module are written back to the directory.
//// The module has no network access and no environment variables.
//// Cloud boxes and the CLI implement it, cloud boxes bound work with fuel and the CLI with a timeout.

import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/cast
import eyg/interpreter/value as v
import gleam/dict
import gleam/result.{try}

pub const label = "RunWasm"

pub type Input {
  Input(
    module: String,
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
    #("module", t.String),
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
  use module <- try(cast.field("module", cast.as_string, input))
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
