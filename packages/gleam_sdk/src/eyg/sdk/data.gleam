//// EYG values as JSON, for hosts that are not written in Gleam.
////
//// | EYG              | JSON                                   |
//// |------------------|----------------------------------------|
//// | Integer, String  | number, string                         |
//// | List             | array                                  |
//// | record           | object                                 |
//// | tag `Ok(1)`      | `{"$tag": "Ok", "value": 1}`           |
//// | Binary           | `{"$binary": "<base64>"}`              |
//// | function         | `{"$function": 1}`                     |
////
//// A label can not start with `$` so a record is never mistaken for another value.
//// Functions stay with the host that encoded them and are found again by their number.

import eyg/interpreter/value as v
import eyg/sdk.{type Value}
import gleam/bit_array
import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/json.{type Json}
import gleam/list
import gleam/string

pub type Functions =
  Dict(Int, Value)

/// Functions in the value are added to those already known.
pub fn encode(value: Value, functions: Functions) -> #(Json, Functions) {
  case value {
    v.Integer(value) -> #(json.int(value), functions)
    v.String(value) -> #(json.string(value), functions)
    v.Binary(value) -> {
      let encoded = json.string(bit_array.base64_encode(value, True))
      #(json.object([#("$binary", encoded)]), functions)
    }
    v.LinkedList(items) -> {
      let #(functions, items) =
        list.map_fold(items, functions, fn(functions, item) {
          let #(item, functions) = encode(item, functions)
          #(functions, item)
        })
      #(json.preprocessed_array(items), functions)
    }
    v.Record(fields) -> {
      let #(functions, fields) =
        dict.to_list(fields)
        |> list.map_fold(functions, fn(functions, field) {
          let #(value, functions) = encode(field.1, functions)
          #(functions, #(field.0, value))
        })
      #(json.object(fields), functions)
    }
    v.Tagged(label, value) -> {
      let #(value, functions) = encode(value, functions)
      let tagged =
        json.object([#("$tag", json.string(label)), #("value", value)])
      #(tagged, functions)
    }
    v.Closure(..) | v.Partial(..) -> {
      let id = dict.size(functions) + 1
      let functions = dict.insert(functions, id, value)
      #(json.object([#("$function", json.int(id))]), functions)
    }
  }
}

pub fn decoder(functions: Functions) -> decode.Decoder(Value) {
  use <- decode.recursive
  decode.one_of(decode.map(decode.int, v.Integer), [
    decode.map(decode.string, v.String),
    decode.map(decode.list(decoder(functions)), v.LinkedList),
    object(functions),
  ])
}

fn object(functions) {
  use fields <- decode.then(decode.dict(decode.string, decode.dynamic))
  let special =
    dict.filter(fields, fn(label, _) { string.starts_with(label, "$") })
  case dict.keys(special) {
    [] -> decode.dict(decode.string, decoder(functions)) |> decode.map(v.Record)
    ["$tag"] -> {
      // A missing value must not be decoded, the decoder would look for a value in that.
      case dict.has_key(fields, "value") {
        True -> tagged(functions)
        False -> decode.failure(v.unit(), "a tag with a value")
      }
    }
    ["$binary"] -> binary()
    ["$function"] -> function(functions)
    _ -> decode.failure(v.unit(), "labels that do not start with $")
  }
}

fn tagged(functions) {
  use label <- decode.field("$tag", decode.string)
  use value <- decode.field("value", decoder(functions))
  decode.success(v.Tagged(label, value))
}

fn binary() {
  use encoded <- decode.field("$binary", decode.string)
  case bit_array.base64_decode(encoded) {
    Ok(value) -> decode.success(v.Binary(value))
    Error(Nil) -> decode.failure(v.unit(), "base64")
  }
}

fn function(functions) {
  use id <- decode.field("$function", decode.int)
  case dict.get(functions, id) {
    Ok(value) -> decode.success(value)
    Error(Nil) -> decode.failure(v.unit(), "a known function")
  }
}
