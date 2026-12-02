import cloud/compute
import cloud/helpers.{dispatch}
import gleam/dynamic/decode
import gleam/http
import gleam/json
import gleam/list
import gleam/option.{None}
import gleam/string
import howdy/testing as simulate

// The names are read first, a box is named after the version they were read at.
fn create(context, fields) {
  post(context, [
    #("version", json.nullable(version(context), json.int)),
    ..fields
  ])
}

fn post(context, fields) {
  simulate.request(http.Post, "/boxes")
  |> simulate.json_body(json.object(fields))
  |> dispatch(context)
}

fn version(context) {
  dispatch(simulate.request(http.Get, "/boxes"), context)
  |> field("version", decode.optional(decode.int))
}

fn write(context, path, contents) {
  simulate.request(http.Put, path)
  |> simulate.text_body(contents)
  |> dispatch(context)
}

fn field(response, name, decoder) {
  let assert Ok(value) =
    json.parse(simulate.text(response), decode.at([name], decoder))
  value
}

fn id(response) {
  field(response, "id", decode.string)
}

pub fn create_box_test() {
  let context = helpers.member()
  let response = create(context, [#("name", json.string("home"))])
  assert 201 == response.status
  let _ = field(response, "sequence", decode.int)
  let home = "/boxes/" <> id(response)

  let response = dispatch(simulate.request(http.Get, home), context)
  assert 200 == response.status
  assert "home" == field(response, "name", decode.string)

  let response = dispatch(simulate.request(http.Get, home <> "/files"), context)
  // A new box starts with no files.
  assert string.ends_with(simulate.text(response), "\"entries\":[]}")
}

pub fn list_named_boxes_test() {
  let context = helpers.member()
  let home = id(create(context, [#("name", json.string("home"))]))
  // A terminal without a box is in a box without a name, which is not listed.
  let assert Ok(terminal) = compute.start_terminal(context.compute.storage)
  let unnamed = terminal.box
  let away = id(create(context, [#("name", json.string("away"))]))

  let response = dispatch(simulate.request(http.Get, "/boxes"), context)
  let assert Ok(listed) =
    json.parse(
      simulate.text(response),
      decode.at(["boxes"], decode.list(decode.at(["id"], decode.string))),
    )
  assert [away, home] == listed
  assert !list.contains(listed, unnamed)
}

pub fn box_names_are_unique_test() {
  let context = helpers.member()
  assert 201 == create(context, [#("name", json.string("home"))]).status
  assert 409 == create(context, [#("name", json.string("home"))]).status
}

pub fn names_changed_since_they_were_read_test() {
  let context = helpers.member()
  assert None == version(context)
  assert 201 == post(context, [#("name", json.string("home"))]).status
  // The names were read before home was named.
  let response = post(context, [#("name", json.string("work"))])
  assert 409 == response.status
  assert 201 == create(context, [#("name", json.string("work"))]).status
}

// A request acts in the organisation of its token.
pub fn boxes_are_found_in_the_organisation_of_the_token_test() {
  let one = helpers.member()
  let two = helpers.member()
  let home = "/boxes/" <> id(create(one, [#("name", json.string("home"))]))
  assert 200 == dispatch(simulate.request(http.Get, home), one).status
  assert 404 == dispatch(simulate.request(http.Get, home), two).status
}

pub fn reject_box_name_test() {
  let context = helpers.member()
  assert 422 == create(context, [#("name", json.string("My Box"))]).status
}

pub fn missing_box_test() {
  let context = helpers.member()
  let response = dispatch(simulate.request(http.Get, "/boxes/gone"), context)
  assert 404 == response.status
}

pub fn write_and_read_files_test() {
  let context = helpers.member()
  let created = create(context, [#("name", json.string("home"))])
  let home = "/boxes/" <> id(created)

  let response = write(context, home <> "/files/notes/todo.txt", "milk")
  assert 200 == response.status
  let written = field(response, "sequence", decode.int)
  assert written > field(created, "sequence", decode.int)
  assert field(created, "root", decode.string)
    != field(response, "root", decode.string)

  let response =
    simulate.request(http.Get, home <> "/files/notes/todo.txt")
    |> dispatch(context)
  assert "milk" == simulate.text(response)

  let response =
    dispatch(simulate.request(http.Get, home <> "/files/notes"), context)
  assert string.ends_with(
    simulate.text(response),
    "\"entries\":[{\"name\":\"todo.txt\",\"type\":\"file\",\"size\":4}]}",
  )

  let response =
    simulate.request(http.Delete, home <> "/files/notes")
    |> dispatch(context)
  assert field(response, "sequence", decode.int) > written
  assert field(created, "root", decode.string)
    == field(response, "root", decode.string)
}

pub fn reject_invalid_module_test() {
  let context = helpers.member()
  let created = create(context, [#("name", json.string("home"))])
  let home = "/boxes/" <> id(created)
  assert 200 == write(context, home <> "/files/one.eyg", "1").status

  let response =
    write(context, home <> "/files/main.eyg", "import \"./two.eyg\"")
  assert 422 == response.status
  assert string.contains(field(response, "reason", decode.string), "/main.eyg")

  // Removing a module that is still imported is also rejected.
  let main = "!int_add(1, import \"./one.eyg\")"
  let written = write(context, home <> "/files/main.eyg", main)
  assert 200 == written.status
  let response =
    simulate.request(http.Delete, home <> "/files/one.eyg")
    |> dispatch(context)
  assert 422 == response.status

  let response = dispatch(simulate.request(http.Get, home), context)
  // The box is where the last accepted change left it.
  assert field(written, "sequence", decode.int)
    == field(response, "sequence", decode.int)
  assert field(created, "root", decode.string)
    != field(response, "root", decode.string)
}

pub fn clone_box_test() {
  let context = helpers.member()
  let home = id(create(context, [#("name", json.string("home"))]))
  let _ = write(context, "/boxes/" <> home <> "/files/a.txt", "a")

  let response =
    create(context, [
      #("name", json.string("copy")),
      #("from", json.string(home)),
    ])
  assert 201 == response.status
  let copy = id(response)

  // The boxes change independently.
  let _ = write(context, "/boxes/" <> copy <> "/files/a.txt", "b")
  let response =
    simulate.request(http.Get, "/boxes/" <> home <> "/files/a.txt")
    |> dispatch(context)
  assert "a" == simulate.text(response)
  let response =
    simulate.request(http.Get, "/boxes/" <> copy <> "/files/a.txt")
    |> dispatch(context)
  assert "b" == simulate.text(response)
}

pub fn organisation_secrets_test() {
  let context = helpers.member()
  let set = fn(name, value) {
    simulate.request(http.Put, "/secrets/" <> name)
    |> simulate.text_body(value)
    |> dispatch(context)
  }
  assert 204 == set("TOKEN", "abc").status
  assert 204 == set("A_KEY", "def").status
  assert 422 == set("lower", "x").status
  // Only names are listed.
  let response = dispatch(simulate.request(http.Get, "/secrets"), context)
  assert "[\"A_KEY\",\"TOKEN\"]" == simulate.text(response)

  let response =
    simulate.request(http.Delete, "/secrets/TOKEN")
    |> dispatch(context)
  assert 204 == response.status
  let response = dispatch(simulate.request(http.Get, "/secrets"), context)
  assert "[\"A_KEY\"]" == simulate.text(response)
}
