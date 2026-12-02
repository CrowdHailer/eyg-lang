import cloud/assistance/context.{type Context}
import cloud/helpers.{dispatch}
import cloud/server
import cloud/storage/data
import cloud/terminal_helpers
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/http
import gleam/json
import gleam/list
import gleam/string
import howdy/testing as simulate

fn field(response, name, decoder) {
  let assert Ok(value) =
    json.parse(simulate.text(response), decode.at([name], decoder))
  value
}

// The id of a new box.
fn box(context: Context, name) {
  helpers.box(context.compute.storage, name).pointer.id
}

fn terminal(context, box) {
  let response =
    simulate.request(http.Post, "/boxes/" <> box <> "/terminals")
    |> dispatch(context)
  assert 201 == response.status
  field(response, "id", decode.string)
}

fn turn(context, terminal, code) {
  let response =
    simulate.request(http.Post, "/terminals/" <> terminal <> "/submissions")
    |> simulate.json_body(json.object([#("code", json.string(code))]))
    |> dispatch(context)
  assert 200 == response.status
  response
}

pub fn terminals_belong_to_a_box_test() {
  let context = helpers.member()
  let home = box(context, "home")
  let other = box(context, "other")
  let id = terminal(context, home)

  let response =
    simulate.request(http.Get, "/boxes/" <> home <> "/terminals")
    |> dispatch(context)
  let assert Ok([found]) =
    json.parse(
      simulate.text(response),
      decode.list(decode.at(["id"], decode.string)),
    )
  assert id == found
  let response =
    simulate.request(http.Get, "/boxes/" <> other <> "/terminals")
    |> dispatch(context)
  assert "[]" == simulate.text(response)

  let response =
    simulate.request(http.Post, "/boxes/gone/terminals")
    |> dispatch(context)
  assert 404 == response.status
}

pub fn turns_are_recorded_test() {
  let context = helpers.member()
  let home = box(context, "home")
  let id = terminal(context, home)

  let response = turn(context, id, "let _ = perform StandardOut(\"hi\")\n1")
  assert "1" == field(response, "value", decode.string)
  assert ["hi"] == field(response, "output", decode.list(decode.string))
  let response = turn(context, id, "!int_add(1, \"two\")")
  let _ = field(response, "error", decode.string)

  let response =
    dispatch(simulate.request(http.Get, "/terminals/" <> id), context)
  assert home == field(response, "box", decode.string)
  let assert [first, second] =
    field(response, "turns", decode.list(decode.dynamic))
  assert Ok("1") == decode.run(first, decode.at(["value"], decode.string))
  assert Ok(["hi"])
    == decode.run(first, decode.at(["output"], decode.list(decode.string)))
  let assert Ok(_) = decode.run(second, decode.at(["error"], decode.string))
}

pub fn control_a_terminal_test() {
  let context = helpers.member()
  // A terminal without a box is started in a new box.
  let response =
    simulate.request(http.Post, "/terminals")
    |> dispatch(context)
  assert 201 == response.status
  let id = field(response, "id", decode.string)
  let _ = turn(context, id, "let x = 1")

  let response =
    simulate.request(http.Post, "/terminals/" <> id <> "/fork")
    |> dispatch(context)
  assert 201 == response.status
  assert id != field(response, "id", decode.string)

  let post = fn(action) {
    simulate.request(http.Post, "/terminals/" <> id <> "/" <> action)
    |> dispatch(context)
  }
  assert 204 == post("clear").status
  assert 204 == post("halt").status
  let _ = field(turn(context, id, "x"), "error", decode.string)
  assert 404
    == simulate.request(http.Post, "/terminals/gone/clear")
    |> dispatch(context)
    |> fn(response) { response.status }
}

fn export(context, terminal: data.Terminal) {
  simulate.request(http.Get, "/terminals/" <> terminal.id <> "/events")
  |> dispatch(context)
  |> simulate.text
}

const write_a =
  "perform WriteFile({path: \"/a.txt\", contents: !string_to_binary(\"a\")})"

const read_a = "perform ReadFile({path: \"/a.txt\", offset: 0, limit: 10})"

fn turns(context, terminal: data.Terminal) {
  simulate.request(http.Get, "/terminals/" <> terminal.id)
  |> dispatch(context)
  |> simulate.text
  |> json.parse(decode.at(["turns"], decode.dynamic))
}

pub fn export_every_entry_test() {
  let context = helpers.member()
  let terminal = terminal_helpers.terminal(context.compute)
  let server = server.start(process.new_subject())
  let _ =
    terminal_helpers.run(
      context.compute,
      terminal,
      "let _ = " <> write_a <> "\nperform Random(100)",
    )
  let _ =
    terminal_helpers.run(
      context.compute,
      terminal,
      "let _ = perform Flip({})\n" <> server.fetch(server, "GET", "/hello"),
    )
  let _ =
    terminal_helpers.run(context.compute, terminal, "!int_add(1, \"two\")")
  let _ = terminal_helpers.run(context.compute, terminal, read_a)
  let log = export(context, terminal)
  assert 4 == list.length(string.split(log, "\"trigger\":\"started\"")) - 1
  let lines = string.split(string.trim(log), "\n")
  assert list.length(terminal_helpers.entries(context.compute, terminal))
    == list.length(lines)
  let assert Ok(turns) = turns(context, terminal)
  let assert Ok(turns) = decode.run(turns, decode.list(decode.dynamic))
  assert 4 == list.length(turns)
}
