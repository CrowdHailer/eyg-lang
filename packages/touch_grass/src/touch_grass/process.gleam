//// A process may outlive an individual effect. Only hosts implementing scoped
//// cleanup should add these capabilities to their execution harness.

import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/cast
import eyg/interpreter/value as v
import gleam/result.{try}
import touch_grass/exec
import touch_grass/interface.{Interface}

pub type Pipe {
  Pipe(fd: Int, read: Bool)
}

pub type Request {
  Spawn(command: exec.Input, inherit_environment: Bool, pipes: List(Pipe))
  Read(process: String, fd: Int, until: Int, timeout: Int, limit: Int)
  Write(process: String, fd: Int, content: BitArray)
  Stop(process: String)
  TemporaryDirectory
  DiscardTemporaryDirectory(path: String)
}

pub type Response {
  Text(String)
  Bytes(BitArray)
  Success
}

pub fn effects() -> interface.Harness(Request, meta) {
  let pipe = t.record([#("fd", t.Integer), #("read", t.boolean)])
  let spawn =
    t.Record(t.do_rows(
      [
        #("inherit_environment", t.boolean),
        #("pipes", t.List(pipe)),
      ],
      exec.fields(),
    ))
  let descriptor = [#("process", t.String), #("fd", t.Integer)]
  let read =
    t.record([
      #("until", t.Integer),
      #("timeout", t.Integer),
      #("limit", t.Integer),
      ..descriptor
    ])
  let write = t.record([#("content", t.Binary), ..descriptor])
  [
    Interface("Spawn", spawn, t.result(t.String, t.String), decode_spawn),
    Interface("ProcessRead", read, t.result(t.Binary, t.String), decode_read),
    Interface("ProcessWrite", write, t.result(t.unit, t.String), decode_write),
    Interface(
      "ProcessStop",
      t.String,
      t.result(t.unit, t.String),
      cast.map(cast.as_string, Stop),
    ),
    Interface(
      "DiscardTemporaryDirectory",
      t.String,
      t.result(t.unit, t.String),
      cast.map(cast.as_string, DiscardTemporaryDirectory),
    ),
    Interface(
      "TemporaryDirectory",
      t.unit,
      t.result(t.String, t.String),
      cast.as_unit(_, TemporaryDirectory),
    ),
  ]
}

fn boolean(value) {
  cast.as_variant(value, [
    #("True", cast.as_unit(_, True)),
    #("False", cast.as_unit(_, False)),
  ])
}

fn decode_pipe(input) {
  use fd <- try(cast.field("fd", cast.as_integer, input))
  use read <- try(cast.field("read", boolean, input))
  Ok(Pipe(fd:, read:))
}

fn decode_spawn(input) {
  use command <- try(exec.decode(input))
  use inherit <- try(cast.field("inherit_environment", boolean, input))
  use pipes <- try(cast.field("pipes", cast.as_list_of(_, decode_pipe), input))
  Ok(Spawn(command, inherit, pipes))
}

fn decode_read(input) {
  use process <- try(cast.field("process", cast.as_string, input))
  use fd <- try(cast.field("fd", cast.as_integer, input))
  use until <- try(cast.field("until", cast.as_integer, input))
  use timeout <- try(cast.field("timeout", cast.as_integer, input))
  use limit <- try(cast.field("limit", cast.as_integer, input))
  Ok(Read(process:, fd:, until:, timeout:, limit:))
}

fn decode_write(input) {
  use process <- try(cast.field("process", cast.as_string, input))
  use fd <- try(cast.field("fd", cast.as_integer, input))
  use content <- try(cast.field("content", cast.as_binary, input))
  Ok(Write(process:, fd:, content:))
}

pub fn encode(result: Result(Response, String)) {
  case result {
    Ok(Text(text)) -> v.ok(v.String(text))
    Ok(Bytes(bytes)) -> v.ok(v.Binary(bytes))
    Ok(Success) -> v.ok(v.unit())
    Error(reason) -> v.error(v.String(reason))
  }
}
