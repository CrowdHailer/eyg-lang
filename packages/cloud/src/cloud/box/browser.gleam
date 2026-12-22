//// Construct the trusted driver's input from validated fields only. Discard
//// extra record fields, including any closures supplied by box code.

import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/break
import eyg/interpreter/cast
import eyg/interpreter/state
import eyg/interpreter/value as v
import gleam/dict
import gleam/list
import gleam/result
import touch_grass/interface
import touch_grass/source

pub type Value =
  state.Value(source.Location)

pub opaque type Command {
  Command(Value)
}

// Keep the advertised input types and their runtime casts together.
type Input(meta) {
  Input(
    shape: t.Type(Int),
    encode: fn(state.Value(meta)) -> Result(Value, state.Reason(meta)),
  )
}

pub fn interface() -> interface.Interface(Command, meta) {
  let text = Input(t.String, cast.map(cast.as_string, v.String))
  let number = Input(t.Integer, cast.map(cast.as_integer, v.Integer))
  let unit = Input(t.unit, cast.as_unit(_, v.unit()))
  let binary = Input(t.Binary, cast.map(cast.as_binary, v.Binary))
  let position = record([#("x", number), #("y", number)])
  let target =
    Input(t.union([#("Ref", t.String), #("Css", t.String)]), fn(value) {
      cast.as_variant(value, [
        #("Ref", cast.map(text.encode, v.Tagged("Ref", _))),
        #("Css", cast.map(text.encode, v.Tagged("Css", _))),
      ])
    })
  let modes = ["Full", "Interactive", "Changes"]
  let mode =
    Input(
      t.union(list.map(modes, fn(name) { #(name, t.unit) })),
      cast.as_variant(
        _,
        list.map(modes, fn(name) {
          #(name, cast.as_unit(_, v.Tagged(name, v.unit())))
        }),
      ),
    )
  let commands = [
    #("Navigate", text),
    #("PageInfo", unit),
    #("ReadTree", mode),
    #("Click", target),
    #("Fill", record([#("target", target), #("text", text)])),
    #("Select", record([#("target", target), #("value", text)])),
    #("WaitFor", target),
    #("Type", text),
    #("Press", text),
    #("Scroll", position),
    #("ClickAt", position),
    #("Screenshot", unit),
    #("Evaluate", text),
    #("NewTab", text),
    #("Tabs", unit),
    #("SwitchTab", number),
    #("CloseTab", number),
    #(
      "Upload",
      record([#("target", target), #("name", text), #("content", binary)]),
    ),
    #("Download", target),
  ]
  interface.Interface(
    name: "Browser",
    lift_type: t.union(shapes(commands)),
    lower_type: t.result(page_type(), t.String),
    decode: fn(value) {
      use #(name, input) <- result.try(cast.as_tagged(value))
      case list.key_find(commands, name) {
        Ok(command) ->
          result.map(command.encode(input), fn(input) {
            Command(v.Tagged(name, input))
          })
        Error(Nil) -> Error(break.IncorrectTerm("Browser command", value))
      }
    },
  )
}

fn shapes(fields: List(#(String, Input(meta)))) {
  list.map(fields, fn(field) { #(field.0, field.1.shape) })
}

fn record(fields: List(#(String, Input(meta)))) -> Input(meta) {
  Input(t.record(shapes(fields)), fn(value) {
    fields
    |> list.try_map(fn(field) {
      let #(key, input) = field
      use encoded <- result.map(cast.field(key, input.encode, value))
      #(key, encoded)
    })
    |> result.map(fn(fields) { v.Record(dict.from_list(fields)) })
  })
}

fn page_type() {
  let tab = [#("url", t.String), #("title", t.String), #("tab", t.Integer)]
  let ref =
    t.record([
      #("ref", t.String),
      #("role", t.String),
      #("name", t.String),
      #("description", t.String),
    ])
  t.record(
    list.append(tab, [
      #("text", t.String),
      #("refs", t.List(ref)),
      #("tabs", t.List(t.record(tab))),
      #("file", t.file),
    ]),
  )
}

@external(erlang, "erlang", "external_size")
fn external_size(value: Value) -> Int

pub fn request(command: Command) -> Result(Value, String) {
  let Command(input) = command
  case external_size(input) > 2 * 1024 * 1024 {
    True -> Error("Browser request exceeds 2 MiB")
    False -> Ok(input)
  }
}
