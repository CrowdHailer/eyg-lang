//// Run a WebAssembly (WASI Preview 1) command with access to a directory.
////
//// This is for command line programs that work on a project, such as compilers.
//// Use `WasiCall` for commands that need only stdin and stdout, it is a pure function.
//// `Exec` can also run these programs, but it depends on what is installed on the host and can do anything the user can.
////
//// The command sees the directory as `/` and works on the real files, so changes remain when it fails.
//// It can read and write everything in the directory and nothing outside of it.
//// Symbolic links that leave the directory cannot be followed and new symbolic links cannot be made.
//// The time and random bytes are real. There is no network and there are no environment variables.
////
//// A command that runs reports its exit status, even when it is not 0.
//// `Error` means that the directory cannot be used, the module is not a valid command or that it trapped.
//// There is no time limit, a command that does not finish will block the host.

import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/cast
import gleam/result.{try}
import touch_grass/wasi_call

pub const label = "WasiExec"

pub type Input {
  /// Arguments do not include the name of the program.
  Input(
    module: BitArray,
    arguments: List(String),
    directory: String,
    stdin: BitArray,
  )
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
  wasi_call.lower()
}

pub fn decode(lift) {
  use wasi_call.Input(module:, arguments:, stdin:) <- try(wasi_call.decode(lift))
  use directory <- try(cast.field("directory", cast.as_string, lift))
  Ok(Input(module:, arguments:, directory:, stdin:))
}

pub fn encode(result: Result(wasi_call.Output, String)) {
  wasi_call.encode(result)
}
