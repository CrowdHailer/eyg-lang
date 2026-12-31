//// Decode JSON directly into Glam documents so edits can keep unknown fields.

import glam/doc.{type Document}
import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option
import gleam/string

pub fn fields() -> decode.Decoder(Dict(String, Document)) {
  decode.dict(decode.string, decode.recursive(value))
}

fn value() -> decode.Decoder(Document) {
  let primitive =
    decode.one_of(decode.map(decode.string, json.string), or: [
      decode.map(decode.int, json.int),
      decode.map(decode.float, json.float),
      decode.map(decode.bool, json.bool),
    ])
    |> decode.map(fn(value) { doc.from_string(json.to_string(value)) })
  decode.one_of(primitive, or: [
    decode.list(decode.recursive(value)) |> decode.map(collection(_, "[", "]")),
    fields() |> decode.map(object),
  ])
  |> decode.optional
  |> decode.map(option.unwrap(_, doc.from_string("null")))
}

pub fn string(value: String) -> Document {
  json.string(value) |> json.to_string |> doc.from_string
}

pub fn object(fields: Dict(String, Document)) -> Document {
  fields
  |> dict.to_list
  |> list.sort(fn(a, b) { string.compare(a.0, b.0) })
  |> list.map(fn(field) {
    let #(key, value) = field
    doc.concat([string(key), doc.from_string(": "), value])
  })
  |> collection("{", "}")
}

fn collection(items: List(Document), open: String, close: String) -> Document {
  case items {
    [] -> doc.from_string(open <> close)
    _ ->
      items
      |> doc.concat_join(with: [doc.from_string(","), doc.space])
      |> doc.prepend_docs([doc.from_string(open), doc.space])
      |> doc.nest(by: 2)
      |> doc.append_docs([doc.space, doc.from_string(close)])
      |> doc.group
  }
}
