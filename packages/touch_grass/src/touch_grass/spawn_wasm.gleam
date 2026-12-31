//// A long-running guest has the same module and directory contract as
//// WasiExec, with stdin supplied by ProcessWrite and a scoped process handle.

import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/cast
import gleam/result
import touch_grass/interface
import touch_grass/wasi_exec

pub fn interface() -> interface.Interface(wasi_exec.Input, meta) {
  interface.Interface(
    "SpawnWasm",
    t.record([
      #("module", t.Binary),
      #("arguments", t.List(t.String)),
      #("directory", t.String),
    ]),
    t.result(t.String, t.String),
    decode,
  )
}

pub fn window() -> interface.Interface(wasi_exec.Input, meta) {
  interface.Interface(..interface(), name: "SpawnWindow")
}

fn decode(value) {
  use module <- result.try(cast.field("module", cast.as_binary, value))
  use arguments <- result.try(cast.field(
    "arguments",
    cast.as_list_of(_, cast.as_string),
    value,
  ))
  use directory <- result.try(cast.field("directory", cast.as_string, value))
  Ok(wasi_exec.Input(module, arguments, directory, <<>>))
}
