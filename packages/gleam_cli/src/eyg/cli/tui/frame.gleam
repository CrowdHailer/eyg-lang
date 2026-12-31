//// Present one screen of plain text and wait for the next terminal event.
//// Only the structural shell owns a terminal event loop to handle this effect.

import etui/backend
import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/cast
import eyg/interpreter/value as v
import gleam/dict
import gleam/option.{None, Some}

pub const label = "TerminalFrame"

pub fn lift() {
  t.List(t.String)
}

pub fn lower() {
  t.union([
    #("Key", t.String),
    #("Paste", t.String),
    #("Resize", t.record([#("width", t.Integer), #("height", t.Integer)])),
  ])
}

pub fn decode(rows) {
  cast.as_list_of(rows, cast.as_string)
}

pub fn event(input: backend.InputEvent) {
  case input {
    backend.KeyPress(key) -> Some(v.Tagged("Key", v.String(key)))
    backend.Paste(text) -> Some(v.Tagged("Paste", v.String(text)))
    backend.Resize(width, height) -> {
      let size =
        dict.from_list([
          #("width", v.Integer(width)),
          #("height", v.Integer(height)),
        ])
        |> v.Record
      Some(v.Tagged("Resize", size))
    }
    _ -> None
  }
}
