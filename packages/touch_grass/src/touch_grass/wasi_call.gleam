//// Run a WebAssembly (WASI Preview 1) command as a pure function.
////
//// This is for command line programs that read stdin and write stdout, such as formatters and converters.
//// Many languages can already compile their programs to WASI, so they run without changes.
//// `Exec` can also run those, but it depends on what is installed on the host and can do anything the user can.
////
//// The module is given as bytes so that the result depends only on the input to the effect.
//// A command can read its arguments and stdin, and write stdout and stderr.
//// There are no files, network or environment variables. The time is always zero and random bytes are always the same.
//// So every host can offer this effect and it needs no policy.
////
//// A command that runs reports its exit status, even when it is not 0.
//// `Error` means that the module is not a valid command or that it trapped.
//// There is no time limit, a command that does not finish will block the host.

import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/cast
import eyg/interpreter/value as v
import gleam/dict
import gleam/result.{try}

pub const label = "WasiCall"

pub type Input {
  /// Arguments do not include the name of the program.
  Input(module: BitArray, arguments: List(String), stdin: BitArray)
}

pub type Output {
  Output(exit: Int, stdout: BitArray, stderr: BitArray)
}

pub fn lift() {
  t.record([
    #("module", t.Binary),
    #("arguments", t.List(t.String)),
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

pub fn decode(lift) {
  use module <- try(cast.field("module", cast.as_binary, lift))
  use arguments <- try(cast.field(
    "arguments",
    cast.as_list_of(_, cast.as_string),
    lift,
  ))
  use stdin <- try(cast.field("stdin", cast.as_binary, lift))
  Ok(Input(module:, arguments:, stdin:))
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
