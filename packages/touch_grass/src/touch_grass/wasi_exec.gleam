//// Run a WebAssembly (WASI) command against a directory.
////
//// The caller supplies the WebAssembly bytes directly.
//// The module sees only the selected directory, mounted as `/`.
//// The CLI performs each file operation immediately. Completed writes survive a trap.
//// Cloud checks operations as they happen. The module can handle a denial as EACCES.
//// Cloud publishes approved changes on normal exit, including a nonzero exit.
//// The module has no network access and no environment variables.
//// Both the CLI and Cloud use the same fuel-metered WASI runner.

import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/cast
import eyg/interpreter/value as v
import gleam/bit_array
import gleam/dict
import gleam/int
import gleam/result.{try}
import multiformats/cid/v1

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

/// The same budgets are used on both hosts, including when replaying a box.
pub type Limits {
  Limits(fuel: Int, max_memory: Int, max_output: Int, max_write: Int)
}

pub const default_limits =
  Limits(
    fuel: 2_000_000_000,
    max_memory: 268_435_456,
    max_output: 8_388_608,
    max_write: 33_554_432,
  )

pub fn check_module(module: BitArray) -> Result(Nil, String) {
  case bit_array.byte_size(module) > 33_554_432 {
    True -> Error("Module exceeds 32 MiB")
    False -> Ok(Nil)
  }
}

/// A trusted CLI mount. The helper opens this directory before guest code runs.
pub fn local_arguments(directory, limits, args) {
  command("--directory", directory, limits, args)
}

pub fn arguments(root: v1.Cid, limits: Limits, args: List(String)) {
  command("--root", bit_array.base16_encode(v1.to_bytes(root)), limits, args)
}

/// Only arguments following `--` are under the guest's control.
fn command(flag: String, mount: String, limits: Limits, args: List(String)) {
  [
    flag,
    mount,
    "--fuel",
    int.to_string(limits.fuel),
    "--max-memory",
    int.to_string(limits.max_memory),
    "--max-output",
    int.to_string(limits.max_output),
    "--max-write",
    int.to_string(limits.max_write),
    "--",
    ..args
  ]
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
