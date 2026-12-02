import cloud/apex/server
import cloud/helpers
import gleam/dynamic/decode
import gleam/http
import gleam/http/request
import gleam/json
import howdy/testing as simulate

const password = "Long-enough-password-1"

fn credentials(path, system, email, password) {
  simulate.request(http.Post, path)
  |> simulate.json_body(
    json.object([
      #("email", json.string(email)),
      #("password", json.string(password)),
    ]),
  )
  |> simulate.send(server.app(system))
}

fn with_token(request, token, system) {
  request
  |> request.set_header("authorization", "Bearer " <> token)
  |> simulate.send(server.app(system))
}

fn field(response, name) {
  let assert Ok(value) =
    json.parse(simulate.text(response), decode.at([name], decode.string))
  value
}

pub fn sign_up_and_in_test() {
  let system = helpers.system()
  let email = helpers.unique("person") <> "@example.com"
  let response = credentials("/access/sign_up", system, email, password)
  assert 201 == response.status
  let token = field(response, "token")
  let user = field(response, "user")
  // A user signs up with an organisation of their own.
  assert user == field(response, "organisation")

  let me = with_token(simulate.request(http.Get, "/access/me"), token, system)
  assert 200 == me.status
  assert user == field(me, "user")

  // An email has one account, signing up again does not sign in to it.
  assert 409 == credentials("/access/sign_up", system, email, password).status
  assert 401 == credentials("/access/sign_in", system, email, "wrong").status
  let again = credentials("/access/sign_in", system, email, password)
  assert 200 == again.status
  assert user == field(again, "organisation")

  let out =
    with_token(simulate.request(http.Post, "/access/sign_out"), token, system)
  assert 204 == out.status
  assert 401
    == with_token(simulate.request(http.Get, "/access/me"), token, system).status
}

pub fn requests_need_a_token_test() {
  let system = helpers.system()
  let response =
    simulate.request(http.Get, "/access/me")
    |> simulate.send(server.app(system))
  assert 401 == response.status
  let response =
    simulate.request(http.Get, "/access/me")
    |> with_token("not-a-token", system)
  assert 401 == response.status
}

// A user reaches their own organisation, another organisation is not found.
pub fn only_members_reach_an_organisation_test() {
  let system = helpers.system()
  let sign_up = fn(name) {
    let email = helpers.unique(name) <> "@example.com"
    credentials("/access/sign_up", system, email, password)
  }
  let one = sign_up("one")
  let two = sign_up("two")
  let boxes = fn(organisation) {
    simulate.request(http.Get, "/organisations/" <> organisation <> "/boxes")
  }
  let token = field(one, "token")
  assert 200
    == with_token(boxes(field(one, "organisation")), token, system).status
  assert 404
    == with_token(boxes(field(two, "organisation")), token, system).status
  let response =
    boxes(field(one, "organisation")) |> simulate.send(server.app(system))
  assert 401 == response.status
}
