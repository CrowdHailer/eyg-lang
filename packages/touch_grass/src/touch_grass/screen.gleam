//// Screen addresses the display selected by the host. A program cannot name
//// a display or obtain the credentials needed to connect to it.

import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/cast
import eyg/interpreter/value as v
import gleam/bit_array
import gleam/dict
import gleam/int
import gleam/result.{try}
import gleam/string
import touch_grass/interface

pub const label = "Screen"

pub type Command {
  Capture
  Click(x: Int, y: Int)
  Move(x: Int, y: Int)
  Type(text: String)
  Press(key: String)
}

pub type Frame {
  Frame(width: Int, height: Int, content: BitArray)
}

/// Input acknowledges success without returning pixels or display metadata.
pub const empty = Frame(0, 0, <<>>)

pub fn is_capture(command: Command) {
  command == Capture
}

pub fn interface() -> interface.Interface(Command, meta) {
  let point = t.record([#("x", t.Integer), #("y", t.Integer)])
  let frame =
    t.record([
      #("width", t.Integer),
      #("height", t.Integer),
      #("content", t.Binary),
    ])
  interface.Interface(
    label,
    t.union([
      #("Capture", t.unit),
      #("Click", point),
      #("Move", point),
      #("Type", t.String),
      #("Press", t.String),
    ]),
    t.result(frame, t.String),
    decode,
  )
}

fn point(input, build) {
  use x <- try(cast.field("x", cast.as_integer, input))
  use y <- try(cast.field("y", cast.as_integer, input))
  Ok(build(x, y))
}

pub fn decode(input) {
  cast.as_variant(input, [
    #("Capture", cast.as_unit(_, Capture)),
    #("Click", point(_, Click)),
    #("Move", point(_, Move)),
    #("Type", cast.map(cast.as_string, Type)),
    #("Press", cast.map(cast.as_string, Press)),
  ])
}

pub fn encode(result: Result(Frame, String)) {
  case result {
    Ok(Frame(width, height, content)) ->
      v.ok(
        v.Record(
          dict.from_list([
            #("width", v.Integer(width)),
            #("height", v.Integer(height)),
            #("content", v.Binary(content)),
          ]),
        ),
      )
    Error(reason) -> v.error(v.String(reason))
  }
}

fn printable(bytes) {
  case bytes {
    <<>> -> True
    <<c, rest:bytes>> if c >= 32 && c <= 126 -> printable(rest)
    _ -> False
  }
}

/// A request is exactly one line. Reject control characters before writing
/// anything, even if the display helper would also reject them.
pub fn request(command: Command) -> Result(String, String) {
  case command {
    Capture -> Ok("capture")
    Click(x, y) | Move(x, y) if x < 0 || y < 0 || x > 32_767 || y > 32_767 ->
      Error("Screen coordinates outside display")
    Click(x, y) -> Ok("click " <> int.to_string(x) <> " " <> int.to_string(y))
    Move(x, y) -> Ok("move " <> int.to_string(x) <> " " <> int.to_string(y))
    Press(key) -> {
      case key {
        "Enter"
        | "Tab"
        | "Backspace"
        | "Delete"
        | "Escape"
        | "Space"
        | "Home"
        | "End"
        | "PageUp"
        | "PageDown"
        | "Left"
        | "Right"
        | "Up"
        | "Down" -> Ok("press " <> key)
        _ ->
          case bit_array.from_string(key) {
            <<c>> if c >= 32 && c <= 126 -> Ok("press " <> key)
            _ -> Error("Expected a single screen key")
          }
      }
    }
    Type(text) -> {
      let bytes = bit_array.from_string(text)
      case
        bit_array.byte_size(bytes) > 1024 || text == "" || !printable(bytes)
      {
        True -> Error("Expected 1 to 1024 printable ASCII characters")
        False -> Ok("type " <> text)
      }
    }
  }
}

pub fn reply(command: Command, line: String) -> Result(Frame, String) {
  case command, line {
    _, "error " <> reason -> Error(reason)
    Capture, "png " <> data -> frame(data)
    Capture, _ -> Error("Expected a screen capture")
    _, "ok" -> Ok(empty)
    _, _ -> Error("Unexpected screen response")
  }
}

fn frame(data) {
  let invalid = "Invalid screen image"
  use #(width, rest) <- try(
    string.split_once(data, " ") |> result.replace_error(invalid),
  )
  use #(height, encoded) <- try(
    string.split_once(rest, " ") |> result.replace_error(invalid),
  )
  use bytes <- try(
    bit_array.base64_decode(encoded) |> result.replace_error(invalid),
  )
  case bytes, int.parse(width), int.parse(height), bit_array.byte_size(bytes) {
    <<137, 80, 78, 71, 13, 10, 26, 10, 13:32, "IHDR", w:32, h:32, _:bytes>>,
      Ok(x),
      Ok(y),
      size
      if x == w && y == h && w > 0 && h > 0 && size <= 4_194_304
    -> Ok(Frame(w, h, bytes))
    _, _, _, _ -> Error(invalid)
  }
}
