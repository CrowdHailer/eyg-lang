//// Call a function in a WebAssembly module, from a binary to a binary.
////
//// This is for pure functions that already exist in another language, such as a formatter or a codec.
//// `Exec` can also run those, but it depends on what is installed on the host and can do anything the user can.
//// A module that imports nothing can only compute, so every host can offer this effect and it needs no policy.
////
//// The module is given as bytes so that the result depends only on the input to the effect.
//// It must have no imports and it must export:
////
//// - `memory`
//// - `alloc: (length: i32) -> i32`, a pointer to where the host writes the input.
//// - the function, `(pointer: i32, length: i32) -> i64`. The high 32 bits of the result
////   are a pointer to the output and the low 32 bits are its length.
////
//// Each call is given a new instance, so no state is kept between calls and nothing needs to be freed.
////
//// `Error` means there was no output, because the module is invalid, it trapped or the host stopped it.
//// Functions that can fail should describe that in their output.

import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/cast
import eyg/interpreter/value as v
import gleam/result.{try}

pub const label = "WasmCall"

pub type Input {
  Input(module: BitArray, function: String, input: BitArray)
}

pub fn lift() {
  t.record([
    #("module", t.Binary),
    #("function", t.String),
    #("input", t.Binary),
  ])
}

pub fn lower() {
  t.result(t.Binary, t.String)
}

pub fn decode(lift) {
  use module <- try(cast.field("module", cast.as_binary, lift))
  use function <- try(cast.field("function", cast.as_string, lift))
  use input <- try(cast.field("input", cast.as_binary, lift))
  Ok(Input(module:, function:, input:))
}

pub fn encode(result: Result(BitArray, String)) {
  case result {
    Ok(output) -> v.ok(v.Binary(output))
    Error(reason) -> v.error(v.String(reason))
  }
}
